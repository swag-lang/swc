using Core, Core.Errors

impl Voice
{
    mtd verifySource(source: *const ByteSource) fail
    {
        if not .sourceVersion.sameVersion(try source.fileVersion())
        {
            fail SourceChangedError{}
        }
    }

    mtd openSource() fail
    {
        if .stream.isOpen()
        {
            return
        }

        let file              = unwrap .file
        let versioned         = .sourceVersion.sameFile(.sourceVersion)
        let share             = versioned ? (File.FileShare.Read | .Delete) : File.FileShare.Read
        let context           = Swag.getContext()
        let previousAllocator = context.allocator
        if versioned
        {
            context.allocator = .allocationAllocator
        }

        defer context.allocator = previousAllocator
        var source = try file.openSource(share)
        if versioned
        {
            try .verifySource(ref source)
        }

        .stream = #move source
    }

    mtd decodedBytesPerFrame()->u64
    {
        var bytesPerSample = 2_u64
        switch .requestedEncoding
        {
        case .Pcm8:  bytesPerSample = 1
        case .Pcm16: bytesPerSample = 2
        case .Pcm24: bytesPerSample = 3
        case .Pcm32, .Float32: bytesPerSample = 4
        default:     break
        }

        return bytesPerSample * .file!.channelCount
    }

    // Returns the capacity of one decoded buffer: the streaming size, or the largest packet of the
    // source when one decodes to more than that, since a packet is never split across buffers.
    mtd decodedBufferCapacity()->u64
    {
        if .decodedCapacity
        {
            return .decodedCapacity
        }

        let file = unwrap .file
        var largestPacketFrames = 0_u64
        if file.usesPacketCodec()
        {
            for packet in file.packets
            {
                largestPacketFrames = Math.max(largestPacketFrames, cast(u64, packet.sampleFrameCount))
            }
        }

        // The streaming size is one for PCM16. Wider samples last as long.
        let sampleBytes = .decodedBytesPerFrame() / file.channelCount
        .decodedCapacity = Math.max(DecodedBufferSize * Math.max(sampleBytes, 2) / 2, largestPacketFrames * .decodedBytesPerFrame())
        return .decodedCapacity
    }

    // Keeps one submitted buffer near 100 ms. With the backend maintaining two queued buffers,
    // this is enough scheduling margin without letting decoded audio run far ahead of transport
    // commands or the picture clock.
    mtd decodedFillSize()->u64
    {
        let file        = unwrap .file
        var targetBytes = Math.max(cast(u64, file.sampleRate) / 10 * .decodedBytesPerFrame(), 1)
        if file.usesPacketCodec()
        {
            let firstPacket = file.packets[Math.min(.streamPacketIdx, file.packets.count - 1)]
            targetBytes = Math.max(targetBytes, cast(u64, firstPacket.sampleFrameCount) * .decodedBytesPerFrame())
        }

        return Math.min(targetBytes, .decodedBufferCapacity())
    }

    // Reports whether decoding reaches the end of the range that repeats.
    mtd const isBeforeLoopEnd()->bool => .readFrame < .loopEnd

    // Returns the next decoded buffer of the playback, empty once nothing remains to play.
    mtd readBuffer()->{ buffer: maybe [*] void, size: u64 } fail
        where ends .codec
        where ends .packetCodec
    {
        if .isBeforeLoopEnd()
        {
            return try .readLoopBuffer()
        }

        let result = try .readSourceBuffer()
        .readFrame += result.size / .decodedBytesPerFrame()
        return result
    }

    // Decodes up to the end of the range that repeats, and on from its start, into one buffer.
    //
    // A range can last less than a buffer. It then repeats inside of it, because buffers of a few
    // frames would end before the driver had time to queue others.
    private mtd readLoopBuffer()->{ buffer: maybe [*] void, size: u64 } fail
    {
        let bytesPerFrame = .decodedBytesPerFrame()
        let wantedBytes   = Math.max(.decodedFillSize() / bytesPerFrame, 1) * bytesPerFrame

        // The last part starts before the wanted size, and is one packet or one repetition at most.
        let destination = ref .decodedBuffers[.decodedBufferIdx]
        let capacity    = wantedBytes + .decodedBufferCapacity()
        if destination.count < capacity
        {
            destination.resize(capacity)
        }

        let destBuffer   = cast([*] u8, destination.storage())
        var writtenBytes = 0_u64
        var passStart    = Swag.U64.Max     // Where a repetition that this buffer holds whole starts.
        while writtenBytes < wantedBytes
        {
            if .readFrame == .loopStart
            {
                passStart = writtenBytes
            }

            let loopBytes = (.loopEnd - .readFrame) * bytesPerFrame
            let decoded   = try .decodeNext(destBuffer + writtenBytes, Math.min(wantedBytes - writtenBytes, loopBytes))
            if not decoded
            {
                break
            }

            let keptBytes = Math.min(decoded, loopBytes)
            writtenBytes += keptBytes
            .readFrame   += keptBytes / bytesPerFrame
            if .readFrame < .loopEnd
            {
                continue
            }

            if passStart != Swag.U64.Max
            {
                let passBytes = writtenBytes - passStart
                while writtenBytes < wantedBytes
                {
                    Memory.copy(destBuffer + writtenBytes, destBuffer + passStart, passBytes)
                    writtenBytes += passBytes
                }
            }

            .moveSource(.loopStart)
        }

        .decodedBufferIdx = (.decodedBufferIdx + 1) % NumDecodedBuffers
        return {buffer: destBuffer, size: writtenBytes}
    }

    // Decodes the frames that follow into `destination`, whose room is `length` bytes. A packet is
    // decoded whole, and can take more.
    private mtd decodeNext(destination: [*] void, length: u64)->u64 fail
    {
        return .file!.usesPacketCodec() ? try .decodePacketData(destination, length) : try .decodeData(destination, length)
    }

    // Moves decoding to the frame `target` of the source.
    mtd moveSource(target: u64)
        where ends .codec
        where ends .packetCodec
    {
        let file = unwrap .file
        .destroyCodec()
        .streamCurSeek     = 0
        .streamPacketIdx   = 0
        .seekDiscardFrames = 0
        .readFrame         = target
        if not file.usesPacketCodec()
        {
            let bytesPerFrame = cast(u64, file.channelCount) * cast(u64, (file.bitsPerSample / 8))
            .streamCurSeek = Math.min(target * bytesPerFrame, file.dataSize)
            return
        }

        // Each recording of a chained file has its own decoder.
        if not file.linkTable.isEmpty()
        {
            .destroyPacketCodec()
        }

        .packetCodec?.reset()
        if target >= file.frameCount
        {
            .streamPacketIdx = file.packets.count
            return
        }

        // Transform codecs overlap adjacent blocks. Decode the packets before and discard them
        // so a random seek has the same samples as uninterrupted playback.
        let decodedTarget = target + file.leadingTrim
        let preroll       = file.prerollPacket(file.packetAtDecodedFrame(decodedTarget))
        .streamPacketIdx   = preroll
        .seekDiscardFrames = cast(u32, (decodedTarget - file.packetStarts[preroll]))
    }

    // Returns the packet of the source that the next buffer starts in.
    mtd const nextPacket()->u64
    {
        let file = unwrap .file
        if file.usesPacketCodec()
        {
            return .streamPacketIdx
        }

        let bytesPerFrame = cast(u64, file.channelCount) * cast(u64, (file.bitsPerSample / 8))
        return .streamCurSeek < file.dataSize ? file.packetAtDecodedFrame(.streamCurSeek / bytesPerFrame) : file.packets.count
    }

    // Moves decoding to `next`, which indexes other packets of the same stored sound, and keeps the decoder.
    //
    // `heard` is the frame that the output plays. Returns its number in `next`. The caller holds `dataMutex`.
    mtd continueSource(next: *const SoundFile, heard: u64)->u64 fail
    {
        let file = unwrap .file
        if not file.hasSameStream(next) or .requestedEncoding != next.voiceEncoding()
        {
            fail BadParameterError{"the sound is not another part of the one that the voice plays"}
        }

        // A source read to its end continues behind its last packet.
        let wanted = .nextPacket()
        let isRead = wanted == file.packets.count
        let shared = isRead ? wanted - 1 : wanted
        if isRead and file.trailingTrim
        {
            fail BadParameterError{"the voice has played its sound to the end"}
        }

        let found = file.findPacket(shared, next)
        if found == next.packets.count
        {
            fail BadParameterError{"the sound does not hold what the voice plays next"}
        }

        let advance = cast(s64, next.packetStarts[found]) - cast(s64, file.packetStarts[shared])
        let shift   = advance - cast(s64, next.leadingTrim) + cast(s64, file.leadingTrim)
        if cast(s64, heard) + shift < 0
        {
            fail BadParameterError{"the sound does not hold what the voice plays now"}
        }

        if file.usesPacketCodec()
        {
            .streamPacketIdx = found + cast(u64, isRead)
            .packetCodecEnd  = next.packets.count
        }
        else
        {
            let bytesPerFrame = cast(s64, file.channelCount) * cast(s64, (file.bitsPerSample / 8))
            .streamCurSeek = cast(u64, (cast(s64, .streamCurSeek) + advance * bytesPerFrame))
        }

        // The opened stream can present its bytes through the sound that goes away.
        .stream.close()
        .file            = next
        .readFrame       = cast(u64, (cast(s64, .readFrame) + shift))
        .decodedCapacity = 0
        return cast(u64, (cast(s64, heard) + shift))
    }

    private mtd readSourceBuffer()->{ buffer: maybe [*] void, size: u64 } fail
    {
        let file = unwrap .file

        if file.usesPacketCodec()
        {
            if .streamPacketIdx >= file.packets.count
            {
                if not .playFlags.has(.Loop)
                {
                    return {buffer: null, size: 0}
                }

                .rewindData()
            }

            if .decodedBuffers[.decodedBufferIdx].count < .decodedBufferCapacity()
            {
                .decodedBuffers[.decodedBufferIdx].resize(.decodedBufferCapacity())
            }

            let destBuffer   = .decodedBuffers[.decodedBufferIdx].storage()
            let decodedBytes = try .decodePacketData(destBuffer, .decodedFillSize())
            .decodedBufferIdx = (.decodedBufferIdx + 1) % NumDecodedBuffers
            return {buffer: destBuffer, size: decodedBytes}
        }

        // At the end of the source, return no buffer unless looping is enabled. A loop rewinds
        // the source before filling the next buffer.
        if .streamCurSeek >= file.dataSize
        {
            if not .playFlags.has(.Loop)
            {
                return {buffer: null, size: 0}
            }

            .rewindData()
        }

        // If the file is prefetched and in a driver requested format, just submit the
        // prefetched data
        if .streamCurSeek < file.data.count and file.encoding == .requestedEncoding
        {
            let prefetchedOffset = .streamCurSeek
            let readBytes        = (file.data.count - .streamCurSeek)
            .streamCurSeek = file.data.count
            let dataBuffer = file.data.storage()
            return {buffer: dataBuffer + prefetchedOffset, size: readBytes}
        }

        // Otherwise decode into a temporary buffer.
        if not .decodedBuffers[.decodedBufferIdx].buffer
        {
            .decodedBuffers[.decodedBufferIdx].resize(.decodedBufferCapacity())
        }

        let destBuffer   = .decodedBuffers[.decodedBufferIdx].storage()
        let decodedBytes = try .decodeData(destBuffer, .decodedFillSize())

        .decodedBufferIdx = (.decodedBufferIdx + 1) % NumDecodedBuffers
        return {buffer: destBuffer, size: decodedBytes}
    }

    mtd closeBuffer()
        where ends .codec
        where ends .packetCodec
        where ends .stream
    {
        closeData(me)
        .destroyCodec()
        .destroyPacketCodec()
    }

    mtd createCodec() fail
    {
        let file       = unwrap .file
        let descriptor = findCodec(.requestedEncoding, file.encoding)
        if not descriptor
        {
            fail UnsupportedFormatError{"unsupported encoding"}
        }

        let allocator   = .handle ? .allocationAllocator : unwrap Swag.getContext().allocator
        let decoderData = Memory.new(descriptor.type, allocator)
        let decoder     = cast(*Codec, decoderData)
        decoder.configure(file.encoding, .requestedEncoding, descriptor.type, allocator)
        .codec = Swag.makeInterface(decoder, descriptor.type, ICodec)
    }

    mtd destroyCodec()
        where ends .codec
    {
        if not .codec
        {
            return
        }

        cast(*Codec, (.codec).buffer).destroy()
        .codec = null
    }

    mtd createPacketCodec() fail
    {
        let file       = unwrap .file
        let descriptor = try file.resolvePacketCodec()
        let allocator  = .handle ? .allocationAllocator : unwrap Swag.getContext().allocator
        .packetCodec = descriptor.create(file.encoding, allocator, .requestedEncoding == .Float32 ? .Float32 : .Pcm16)
        defer #fail .destroyPacketCodec()
        try .packetCodec.initialize(file.packetConfig(.streamPacketIdx), file.sampleRate, file.channelCount)
        .packetCodecEnd = file.packets.count
        for link in file.linkTable where link.firstPacket > .streamPacketIdx
        {
            .packetCodecEnd = link.firstPacket
            break
        }
    }

    mtd destroyPacketCodec()
        where ends .packetCodec
    {
        if not .packetCodec
        {
            return
        }

        cast(*Codec, (.packetCodec).buffer).destroy()
        .packetCodec = null
    }

    // Decodes whole access units until the backend buffer is full. Payload reads use the
    // container offsets directly, so sparse MP4 chunks and multi-gigabyte media never become
    // one artificial contiguous allocation.
    mtd decodePacketData(destination: [*] void, destinationSize: u64)->u64 fail
    {
        let file          = unwrap .file
        let bytesPerFrame = .decodedBytesPerFrame()
        var writtenBytes  = 0_u64
        while .streamPacketIdx < file.packets.count
        {
            let packet    = file.packets[.streamPacketIdx]
            let packetDecodedBytes = cast(u64, packet.sampleFrameCount) * bytesPerFrame
            let trimBytes = .streamPacketIdx + 1 == file.packets.count ?
                            file.trailingTrim * bytesPerFrame : 0
            let keptPacketBytes = packetDecodedBytes - trimBytes

            // The buffer holds the largest packet, whatever its fill size. A seek can discard whole
            // packets, and returning nothing after them would end the playback.
            if writtenBytes and keptPacketBytes > destinationSize - Math.min(writtenBytes, destinationSize)
            {
                break
            }

            // A packet without payload is a gap in the stream: it plays as silence, of which a
            // seek discards the part before its target.
            if not packet.byteSize
            {
                let discardFrames = Math.min(.seekDiscardFrames, packet.sampleFrameCount)
                let audibleFrames = keptPacketBytes / bytesPerFrame
                let keptBytes     = (audibleFrames - Math.min(cast(u64, discardFrames), audibleFrames)) * bytesPerFrame
                Memory.clear(cast([*] u8, destination) + writtenBytes, keptBytes)
                writtenBytes       += keptBytes
                .seekDiscardFrames -= discardFrames
                .streamPacketIdx   += 1
                continue
            }

            // Each recording of a chained file has its own decoder.
            if .streamPacketIdx >= .packetCodecEnd
            {
                .destroyPacketCodec()
            }

            if not .packetCodec
            {
                try .createPacketCodec()
            }

            if .packetBuffer.count != packet.byteSize
            {
                .packetBuffer.resize(packet.byteSize)
            }

            try .openSource()

            try .stream.seek(packet.sourceOffset)
            if try .stream.read(.packetBuffer.toSlice()) != packet.byteSize
            {
                fail InvalidFormatError{"compressed sound packet is truncated"}
            }

            if .seekDiscardFrames
            {
                if .packetScratch.count != packetDecodedBytes
                {
                    .packetScratch.resize(packetDecodedBytes)
                }

                // A codec restarted by a seek may lack the history the first packets of the run need
                // and produce fewer frames than the index states. Those frames are the leading ones,
                // and the seek discards that region anyway, so the shortfall counts as discarded.
                let producedBytes = try packet.decode(unwrap .packetCodec,
                                                      .packetBuffer.toSlice(),
                                                      bytesPerFrame,
                                                      ref .packetWhole,
                                                      .packetScratch.storage())
                if producedBytes > packetDecodedBytes
                {
                    fail InvalidFormatError{"compressed sound packet decoded to an unexpected size"}
                }

                let missingBytes  = packetDecodedBytes - producedBytes
                let discardFrames = Math.min(.seekDiscardFrames, packet.sampleFrameCount)
                let discardBytes  = cast(u64, discardFrames) * bytesPerFrame
                if discardBytes < missingBytes
                {
                    fail InvalidFormatError{"compressed sound packet decoded fewer frames than its index states"}
                }

                let availableDiscardBytes = discardBytes - missingBytes
                if trimBytes > producedBytes - availableDiscardBytes
                {
                    fail InvalidFormatError{"compressed sound packet ends before its audible frames"}
                }

                let keptBytes = producedBytes - availableDiscardBytes - trimBytes
                if keptBytes
                {
                    Memory.copy(cast([*] u8, destination) + writtenBytes,
                                .packetScratch.storage() + availableDiscardBytes,
                                keptBytes)
                    writtenBytes += keptBytes
                }

                .seekDiscardFrames -= discardFrames
            }
            else
            {
                var output = cast([*] u8, destination) + writtenBytes
                if trimBytes
                {
                    if .packetScratch.count != packetDecodedBytes
                    {
                        .packetScratch.resize(packetDecodedBytes)
                    }

                    output = .packetScratch.storage()
                }

                let producedBytes = try packet.decode(unwrap .packetCodec,
                                                      .packetBuffer.toSlice(),
                                                      bytesPerFrame,
                                                      ref .packetWhole,
                                                      output)
                if producedBytes != packetDecodedBytes
                {
                    fail InvalidFormatError{"compressed sound packet decoded to an unexpected size"}
                }

                if trimBytes
                {
                    Memory.copy(cast([*] u8, destination) + writtenBytes, output, keptPacketBytes)
                }

                writtenBytes += keptPacketBytes
            }

            .streamPacketIdx += 1
            .streamCurSeek   += packet.byteSize
        }

        return writtenBytes
    }

    mtd decodeData(destBuffer: [*] void, length: u64)->u64 fail
    {
        let file = unwrap .file

        // If the file contains data in the encoding requested by the driver, no need
        // to decode, we can directly read in the destination buffer
        if file.encoding == .requestedEncoding
        {
            let readStart = .streamCurSeek
            let bytesRead = try .readData(destBuffer, length)
            .streamCurSeek = readStart + bytesRead
            return bytesRead
        }

        // Otherwise we need a codec
        if not .codec
        {
            expect .createCodec()
            .streamBuffer.reserve(StreamBufferSize)
            let readStart    = .streamCurSeek
            let streamBuffer = .streamBuffer.storage()
            let codec        = unwrap .codec
            .streamBuffer.resizeUninitialized(try .readData(streamBuffer, StreamBufferSize))
            .streamCurSeek = readStart + (try codec.initialize(streamBuffer, .streamBuffer.count))
        }

        let readStart    = .streamCurSeek
        let streamBuffer = .streamBuffer.storage()
        let codec        = .codec
        .streamBuffer.resizeUninitialized(try .readData(streamBuffer, StreamBufferSize))
        let progress = try codec.decode(destBuffer, length, streamBuffer, .streamBuffer.count)
        .streamCurSeek = readStart + progress.bytesRead
        return progress.bytesWritten
    }

    mtd readData(destBuffer: [*] void, length: u64)->u64 fail
    {
        let file = unwrap .file

        // End of the audio payload.
        if .streamCurSeek >= file.dataSize
        {
            return 0
        }

        if file.sampleSource
        {
            return .readSampleSource(destBuffer, length)
        }

        var wantedBytes = length

        if not file.packets.isEmpty()
        {
            return try .readPacketBytes(destBuffer, wantedBytes)
        }

        // First take from the prefetched buffer if there's something there, instead of reading
        // from the file.
        if .streamCurSeek < file.data.count
        {
            let prefetchedBytes = Math.min(file.data.count - .streamCurSeek, length)
            let dataBuffer      = file.data.storage()
            Memory.copy(destBuffer, dataBuffer + .streamCurSeek, prefetchedBytes)
            .streamCurSeek += prefetchedBytes
            if .streamCurSeek >= file.dataSize
            {
                return prefetchedBytes
            }

            wantedBytes -= prefetchedBytes
            if not wantedBytes
            {
                return prefetchedBytes
            }
        }

        // Open file for streaming
        try .openSource()

        // Read exactly the indexed payload range. A file shortened after it was loaded is
        // malformed input, not a shorter sound.
        let fileOffset = file.dataOffset + .streamCurSeek
        if fileOffset >= .stream.size()
        {
            fail InvalidFormatError{"sound payload is truncated"}
        }

        try .stream.seek(fileOffset)
        wantedBytes = Math.min(wantedBytes, file.dataSize - .streamCurSeek)
        try .stream.readExact(Swag.makeSlice(cast([*] u8, destBuffer), wantedBytes))
        return wantedBytes
    }

    // Asks the source of a computed sound for the whole frames that fit in `length` bytes.
    mtd readSampleSource(destBuffer: [*] void, length: u64)->u64
    {
        let file          = unwrap .file
        let bytesPerFrame = cast(u64, file.channelCount) * #sizeof(f32)
        let frames        = Math.min(length, file.dataSize - .streamCurSeek) / bytesPerFrame
        let samples       = Swag.makeSlice(cast([*] f32, destBuffer), frames * file.channelCount)
        file.sampleSource!.readFrames(.streamCurSeek / bytesPerFrame, samples)
        return frames * bytesPerFrame
    }

    // Reads a logical byte range from PCM chunks that are scattered through a container.
    mtd readPacketBytes(destBuffer: [*] void, length: u64)->u64 fail
    {
        let file              = unwrap .file
        let bytesPerFrame     = cast(u64, file.channelCount) * cast(u64, (file.bitsPerSample / 8))
        var writtenBytes      = 0_u64
        var logicalByteOffset = .streamCurSeek
        var low               = 0_u64
        var high              = file.packetStarts.count

        // Locate the packet containing the logical playback position.
        let targetFrame = logicalByteOffset / bytesPerFrame
        while low + 1 < high
        {
            let middle = low + (high - low) / 2
            if file.packetStarts[middle] <= targetFrame
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        var packetIndex = low

        try .openSource()

        while writtenBytes < length and packetIndex < file.packets.count
        {
            let packet          = file.packets[packetIndex]
            let packetStartByte = file.packetStarts[packetIndex] * bytesPerFrame
            let packetEndByte   = packetStartByte + packet.sampleFrameCount * bytesPerFrame
            if logicalByteOffset >= packetEndByte
            {
                packetIndex += 1
                continue
            }

            let packetSkipBytes = logicalByteOffset - packetStartByte
            let readBytes       = Math.min(packetEndByte - logicalByteOffset, length - writtenBytes)
            let part            = Swag.makeSlice(cast([*] u8, destBuffer) + writtenBytes, readBytes)
            if packet.byteSize
            {
                try .stream.seek(packet.sourceOffset + packetSkipBytes)
                if try .stream.read(part) != readBytes
                {
                    fail InvalidFormatError{"PCM source chunk is truncated"}
                }
            }
            else
            {
                Memory.set(cast([*] u8, destBuffer) + writtenBytes, pcmSilence(file.encoding), readBytes)
            }

            writtenBytes      += readBytes
            logicalByteOffset += readBytes
            if logicalByteOffset == packetEndByte
            {
                packetIndex += 1
            }
        }

        return writtenBytes
    }

    mtd rewindData()
        where ends .codec
        where ends .packetCodec
    {
        .readFrame         = 0
        .streamCurSeek     = 0
        .streamPacketIdx   = 0
        .seekDiscardFrames = .file ? cast(u32, .file.leadingTrim) : 0
        .destroyCodec()
        if .file and not .file.linkTable.isEmpty()
        {
            .destroyPacketCodec()
        }

        .packetCodec?.reset()
    }

    mtd closeData(releaseSource = true)
        where ends .stream
    {
        .readFrame         = 0
        .streamCurSeek     = 0
        .streamPacketIdx   = 0
        .seekDiscardFrames = 0
        if releaseSource
        {
            .stream.close()
        }
    }
}

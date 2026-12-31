#global #[Swag.StrictSafety]

using Core, Core.Errors

impl Voice
{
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
            for packet in file.packets.toSlice()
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
        let bytesPerFrame = .decodedBytesPerFrame()
        var targetBytes   = Math.max(cast(u64, file.sampleRate) / 10 * bytesPerFrame, 1)
        if file.usesPacketCodec()
        {
            let firstPacket = file.packets[Math.min(.streamPacketIdx, file.packets.count - 1)]
            targetBytes = Math.max(targetBytes, cast(u64, firstPacket.sampleFrameCount) * bytesPerFrame)
        }

        return Math.min(targetBytes, .decodedBufferCapacity())
    }

    // Clears source offsets and sets the audible frame and leading discard.
    mtd resetSourceCursor(frame: u64, discardFrames = 0_u32)
    {
        .streamCurSeek     = 0
        .streamPacketIdx   = 0
        .seekDiscardFrames = discardFrames
        .readFrame         = frame
    }

    // Selects the first packet to read after a seek and the leading frames to discard.
    mtd seekPacketCursor(file: *const SoundFile, target: u64)
    {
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

    // Checks the new index, moves the decode cursor and returns the shift between the two frame origins.
    mtd continuePacketIndex(next: *const SoundFile, heard: u64)->s64 fail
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

        return shift
    }

    // Copies the audible suffix of a packet decoded while discarding frames for a seek.
    mtd copySeekPacket(destination: [..] u8, packetFrames: u32,
                       writtenBytes, producedBytes, packetDecodedBytes, bytesPerFrame, trimBytes: u64)->u64 fail
    {
        if producedBytes > packetDecodedBytes
        {
            fail InvalidFormatError{"compressed sound packet decoded to an unexpected size"}
        }

        let missingBytes  = packetDecodedBytes - producedBytes
        let discardFrames = Math.min(.seekDiscardFrames, packetFrames)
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
            Slice.copy(destination[writtenBytes until writtenBytes + keptBytes],
                       .packetScratch.toSlice()[availableDiscardBytes until availableDiscardBytes + keptBytes])
        }

        .seekDiscardFrames -= discardFrames
        return keptBytes
    }

    // Asks the source of a computed sound for the whole frames that fit in `destBuffer`.
    mtd readSampleSource(destBuffer: [..] u8)->u64
    {
        let file          = unwrap .file
        let bytesPerFrame = cast(u64, file.channelCount) * #sizeof(f32)
        let frames        = Math.min(destBuffer.count, file.dataSize - .streamCurSeek) / bytesPerFrame
        let samples       = samplesOf!{f32}(destBuffer)[until frames * file.channelCount]
        file.sampleSource!.readFrames(.streamCurSeek / bytesPerFrame, samples)
        return frames * bytesPerFrame
    }
}

// Reads the remaining PCM bytes of successive packets from their indexed source positions.
internal func readVoicePcmChunks(file: *const SoundFile, source: *ByteSource, destBuffer: [..] u8,
                                byteOffset, firstPacket, bytesPerFrame: u64)->u64 fail
    where ends source.window
{
    var packetIndex       = firstPacket
    var logicalByteOffset = byteOffset
    var writtenBytes: u64
    while writtenBytes < destBuffer.count and packetIndex < file.packets.count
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
        let readBytes       = Math.min(packetEndByte - logicalByteOffset, destBuffer.count - writtenBytes)
        let part            = destBuffer[writtenBytes until writtenBytes + readBytes]
        if packet.byteSize
        {
            try source.seek(packet.sourceOffset + packetSkipBytes)
            if try source.read(part) != readBytes
            {
                fail InvalidFormatError{"PCM source chunk is truncated"}
            }
        }
        else
        {
            Slice.fill(part, pcmSilence(file.encoding))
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

// Copies the whole pass ending at `writtenBytes` until the wanted size is reached.
internal func repeatVoiceLoopPass(destination: [..] u8, passStart, writtenBytes, wantedBytes: u64)->u64
{
    var next = writtenBytes
    while next < wantedBytes
    {
        let pass = destination[passStart until writtenBytes]
        Slice.copy(destination[next until next + pass.count], pass)
        next += pass.count
    }

    return next
}

// Takes as much prefetched PCM as fits in the destination.
internal func readVoicePrefetchedPcm(prefetched: [..] const u8, destination: [..] u8, offset: u64)->u64
{
    let count = Math.min(prefetched.count - offset, destination.count)
    Slice.copy(destination[until count], prefetched[offset until offset + count])
    return count
}

// Reads the indexed PCM range after the source has been opened.
internal func readVoiceStoredPcm(source: *ByteSource, destination: [..] u8, fileOffset, availableBytes, wantedBytes: u64)->u64 fail
    where ends source.window
{
    if fileOffset >= source.size()
    {
        fail InvalidFormatError{"sound payload is truncated"}
    }

    try source.seek(fileOffset)
    let count = Math.min(wantedBytes, availableBytes)
    try source.readExact(destination[until count])
    return count
}

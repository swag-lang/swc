#global #[Swag.StrictSafety]
//! Format: Sequential sound-file decoding.
//! Supported: PCM16 decoding in bounded input windows and sample-frame ranges, with direct positioning for fixed-width sources and selected packet codecs.
//! Not supported: Channel remixing, sample-rate conversion, and retaining callback slices.
//! Role: This file owns device-independent decoding for analysis and export consumers.
//
#global public

using Core, Core.Errors

internal const SoundDecodeReadSize = 256 * 1024_u64
private const SoundDecodePcm24DirectReadSize = 2 * 1024 * 1024_u64

private func pcm16SampleBytes(encoding: SoundFileEncoding)->u64 fail
{
    let bits = pcmSampleBits(encoding)
    if not bits
    {
        fail UnsupportedFormatError{"unsupported sound encoding"}
    }

    return bits / 8
}

// Receives one borrowed chunk of interleaved PCM16 samples.
//
// The slice remains valid only for the duration of the call. Fixed-width sources are read in complete
// sample frames with a 256 KiB input window, enlarged when one frame is larger. Packet codecs
// deliver one decoded packet per call. Return `true` to continue or `false` to stop successfully.
alias SoundPcm16Consumer = func||([..] const s16)->bool

impl SoundFile
{
    // Decodes this sound sequentially to interleaved PCM16 chunks.
    //
    // Compressed packets are decoded in playback order with codec priming and padding omitted.
    // The delivered frame count matches [[Audio.SoundFile.sampleFrameCount]]. Fixed-width sources are converted
    // without requiring an audio engine; their input reads target 256 KiB and contain whole frames,
    // except that a frame larger than the window is read in full. Packet-codec callback sizes follow
    // the decoded packet size. `consumer` borrows each chunk only until it returns; returning `false`
    // cancels the remaining work without failure.
    mtd const decodePcm16(consumer: SoundPcm16Consumer)->void fail
        where lends me
        => try .decodePcm16(0, .frameCount, consumer)

    // Decodes a selected audible sample-frame range to interleaved PCM16 chunks.
    //
    // `firstFrame` and `frameCount` exclude codec priming and padding and must fit
    // [[Audio.SoundFile.sampleFrameCount]]. An empty range makes no callback. Fixed-width samples seek directly.
    // Built-in FLAC starts at the containing packet, and indexed AAC and Layer II start one packet
    // earlier for transform preroll, or at an HE-AAC packet that describes the ones after it. Other packet codecs decode preceding history as needed.
    // No audio engine is needed.
    //
    // ```swag
    // try sound.decodePcm16(48_000, 96_000, func(part: [..] const s16)->bool
    // {
    //     Core.Console.println(part.count)
    //     return true
    // })
    // ```
    mtd const decodePcm16(firstFrame, frameCount: u64, consumer: SoundPcm16Consumer) fail
        where lends me
    {
        try .checkDecodeRange(firstFrame, frameCount)
        if not frameCount
        {
            return
        }

        if .usesPacketCodec()
        {
            try .decodePackets!{s16}(firstFrame, frameCount, consumer)
            return
        }

        if .encoding == .Pcm16 and .packets.isEmpty() and not .isDataPreloaded()
        {
            try .decodeFilePcm16(firstFrame, frameCount, consumer)
            return
        }

        let bytesPerSample = try pcm16SampleBytes(.encoding)

        var codec: CodecPcmToPcm16
        codec.configure(.encoding, .Pcm16, #typeof(CodecPcmToPcm16), unwrap Swag.getContext().allocator)
        let decoder: ICodec = ref codec
        discard try decoder.initialize([])

        let bytesPerFrame = bytesPerSample * .channelCount
        var byteOffset    = firstFrame * bytesPerFrame
        let byteEnd       = byteOffset + frameCount * bytesPerFrame

        let contiguous = .packets.isEmpty()
        let direct     = contiguous and .encoding == .Pcm16
        let preloaded  = contiguous and .isDataPreloaded()
        let readSize   = Math.max(SoundDecodeReadSize, bytesPerFrame)
        var stream: File.FileStream
        var window: Array!{u8}
        if contiguous and not preloaded
        {
            stream = try File.open(.path.toString(), .Open, .Read, .ReadWrite)
            try stream.seek(.Begin, .dataOffset + byteOffset)
            window.resize(Math.min(readSize, byteEnd - byteOffset))
        }

        var decoded: Array!{s16}
        while byteOffset < byteEnd
        {
            // Keep reads bounded, except when one complete interleaved frame is larger than
            // the window. A non-empty range always has at least one full frame remaining.
            var wantedBytes = Math.min(readSize, byteEnd - byteOffset)
            wantedBytes -= wantedBytes % bytesPerFrame
            if not wantedBytes
            {
                break
            }

            var payload: Array!{u8}
            var input:   [..] const u8
            if contiguous
            {
                if byteOffset >= .dataSize or wantedBytes > .dataSize - byteOffset
                {
                    fail InvalidFormatError{"sound payload is truncated"}
                }

                if preloaded
                {
                    input = .data.toSlice()[byteOffset until byteOffset + wantedBytes]
                }
                else
                {
                    let read = window.toSlice()[until wantedBytes]
                    if not (try stream.readExact(read))
                    {
                        fail InvalidFormatError{"sound payload is truncated"}
                    }

                    input = read
                }
            }
            else
            {
                payload = try .readPayload(byteOffset, wantedBytes)
                input   = payload.toSlice()
                if input.count != wantedBytes
                {
                    fail InvalidFormatError{"sound payload is truncated"}
                }
            }

            if direct
            {
                if not consumer(storedPcm16(input))
                {
                    return
                }
            }
            else
            {
                decoded.resize(input.count / bytesPerSample)
                let output   = Slice.asMutableBytes(decoded.toSlice())
                let progress = try decoder.decode(output, input)
                if progress.bytesRead != input.count or progress.bytesWritten != output.count
                {
                    fail InvalidFormatError{"sound payload decoded to an unexpected size"}
                }

                if not consumer(decoded.toSlice())
                {
                    return
                }
            }

            byteOffset += wantedBytes
        }
    }

    // Decodes a selected range to a caller-owned buffer of interleaved PCM16 samples.
    //
    // The length of `destination` must be a multiple of [[Audio.SoundFile.numChannels]] and
    // selects the number of audible sample frames starting at `firstFrame`. The range must fit
    // [[Audio.SoundFile.sampleFrameCount]]. An empty slice writes nothing. A decode failure may
    // leave part of `destination` written.
    mtd const decodePcm16(firstFrame: u64, destination: [..] s16) fail
        where lends me
    {
        if not .channelCount or destination.count % .channelCount
        {
            fail BadParameterError{"PCM16 destination must contain complete sample frames"}
        }

        let frameCount = destination.count / .channelCount
        if .encoding != .Pcm16 and .packets.isEmpty()
        {
            try .decodeFixedPcm16To(firstFrame, destination)
            return
        }

        if not .packets.isEmpty()
        {
            var remaining = destination
            try .decodePcm16(firstFrame, frameCount, func|ref remaining|(part)
            {
                Slice.copy(remaining[until part.count], part)
                remaining = remaining[part.count to]
                return true
            })
            return
        }

        try .checkDecodeRange(firstFrame, frameCount)
        if not frameCount
        {
            return
        }

        let offset = firstFrame * .channelCount * #sizeof(s16)
        let output = Slice.asMutableBytes(destination)
        let bytes  = output.count
        if offset >= .dataSize or bytes > .dataSize - offset
        {
            fail InvalidFormatError{"sound payload is truncated"}
        }

        if .isDataPreloaded()
        {
            Slice.copy(output, .data.toSlice()[offset until offset + bytes])
            return
        }

        var stream = try File.open(.path.toString(), .Open, .Read, .ReadWrite)
        try stream.seek(.Begin, .dataOffset + offset)
        if not (try stream.readExact(output))
        {
            fail InvalidFormatError{"sound payload is truncated"}
        }
    }

    private mtd const decodeFixedPcm16To(firstFrame: u64, destination: [..] s16) fail
    {
        let frameCount = destination.count / .channelCount
        try .checkDecodeRange(firstFrame, frameCount)
        if not frameCount
        {
            return
        }

        let bytesPerSample = try pcm16SampleBytes(.encoding)

        var codec: CodecPcmToPcm16
        codec.configure(.encoding, .Pcm16, #typeof(CodecPcmToPcm16), unwrap Swag.getContext().allocator)
        let decoder: ICodec = ref codec
        discard try decoder.initialize([])

        let bytesPerFrame = bytesPerSample * .channelCount
        var byteOffset    = firstFrame * bytesPerFrame
        let byteEnd       = byteOffset + frameCount * bytesPerFrame
        let contiguous    = .packets.isEmpty()
        let preloaded     = contiguous and .isDataPreloaded()
        let readSize      = Math.max(.encoding == .Pcm24 ? SoundDecodePcm24DirectReadSize : SoundDecodeReadSize, bytesPerFrame)
        var destinationSampleOffset = 0_u64
        var stream: File.FileStream
        var window: Array!{u8}
        if contiguous and not preloaded
        {
            stream = try File.open(.path.toString(), .Open, .Read, .ReadWrite)
            try stream.seek(.Begin, .dataOffset + byteOffset)
            window.resize(Math.min(readSize, byteEnd - byteOffset))
        }

        while byteOffset < byteEnd
        {
            var wantedBytes = Math.min(readSize, byteEnd - byteOffset)
            wantedBytes -= wantedBytes % bytesPerFrame
            if not wantedBytes
            {
                break
            }

            var input: [..] const u8
            if preloaded
            {
                if byteOffset >= .dataSize or wantedBytes > .dataSize - byteOffset
                {
                    fail InvalidFormatError{"sound payload is truncated"}
                }

                input = .data.toSlice()[byteOffset until byteOffset + wantedBytes]
            }
            else
            {
                let read = window.toSlice()[until wantedBytes]
                if not (try stream.readExact(read))
                {
                    fail InvalidFormatError{"sound payload is truncated"}
                }

                input = read
            }

            let samples  = input.count / bytesPerSample
            let output   = Slice.asMutableBytes(destination[destinationSampleOffset until destinationSampleOffset + samples])
            let progress = try decoder.decode(output, input)
            if progress.bytesRead != input.count or progress.bytesWritten != output.count
            {
                fail InvalidFormatError{"sound payload decoded to an unexpected size"}
            }

            byteOffset += wantedBytes
            destinationSampleOffset += samples
        }
    }

    internal mtd const checkDecodeRange(firstFrame, frameCount: u64) fail
    {
        if not .availableFields.has(.Data) or not .channelCount
        {
            fail BadParameterError{"sound file has no audio data"}
        }

        if firstFrame > .frameCount or frameCount > .frameCount - firstFrame
        {
            fail BadParameterError{"sound decode range is outside its audible sample frames"}
        }
    }

    #[Swag.NoInline]
    private mtd const decodeFilePcm16(firstFrame, frameCount: u64, consumer: SoundPcm16Consumer) fail
    {
        let bytesPerFrame = .channelCount * #sizeof(s16)
        let chunkFrames   = Math.max(1_u64, SoundDecodeReadSize / bytesPerFrame)
        var remaining     = frameCount
        var offset        = firstFrame * bytesPerFrame
        var stream        = try File.open(.path.toString(), .Open, .Read, .ReadWrite)
        try stream.seek(.Begin, .dataOffset + offset)

        var pcm: Array!{s16}
        pcm.resize(Math.min(frameCount, chunkFrames) * .channelCount)
        while remaining
        {
            let frames = Math.min(remaining, chunkFrames)
            let bytes  = frames * bytesPerFrame
            let part   = pcm.toSlice()[until frames * .channelCount]
            if offset >= .dataSize or
               bytes > .dataSize - offset or
               not (try stream.readExact(Slice.asMutableBytes(part)))
            {
                fail InvalidFormatError{"sound payload is truncated"}
            }

            if not consumer(part)
            {
                return
            }

            remaining -= frames
            offset    += bytes
        }
    }
}

// Returns the samples that stored PCM16 bytes hold, on a system that keeps them in the order of the file.
private func storedPcm16(bytes: [..] const u8)->[..] const s16
{
    #[Swag.Trusted("The slice has the bytes of this count of samples, and any bytes make a valid number")]
    {
        return Swag.makeSlice(cast([*] const s16, bytes.buffer), bytes.count / #sizeof(s16))
    }
}

private const SoundDecodeBatchBytes = 2 * 1024 * 1024_u64

internal struct SampleRange
{
    skipFrames: u64
    framesLeft: u64
}

internal impl SampleRange
{
    // Returns the frames of the next packet to leave out, and the ones to deliver after them.
    #[Swag.Inline]
    mtd take(packetFrames: u64)->struct {skipped: u64, delivered: u64}
    {
        let skipped   = Math.min(.skipFrames, packetFrames)
        let delivered = Math.min(.framesLeft, packetFrames - skipped)
        .skipFrames -= skipped
        .framesLeft -= delivered
        return {skipped, delivered}
    }

    #[Swag.Inline]
    mtd publish!{T}(samples: [..] const T, channels: u32, consumer: func||([..] const T)->bool)->bool
    {
        let {skipped, delivered} = .take(samples.count / channels)
        if not delivered
        {
            return true
        }

        let accepted = consumer(samples[skipped * channels until (skipped + delivered) * channels])
        return accepted and .framesLeft != 0
    }
}

private alias AacPacketBytes = [..] const u8

// Decodes the packets of a span of the source, which starts with the first one.
private func decodeAacPackets!{T}(codec: IPacketCodec, bytes: [..] const u8, packets: [..] const SoundPacket, samples: [..] T, lanes: u64) fail
{
    let start = packets[0].sourceOffset
    var units: Array!{AacPacketBytes}
    units.reserve(packets.count)
    for packet in packets
    {
        let offset = packet.sourceOffset - start
        units.add(bytes[offset until offset + packet.byteSize])
    }

    try Aac.decodePacketBatch!{T}(codec, units.toSlice(), samples, lanes)
}

private const AacBatchPacketFrames    = 1024_u64
private const SoundAacMinBatchPackets = 32_u64

// What the tasks that decode FLAC packets read of a sound.
private struct FlacDecodeInput
{
    #[Swag.View]
    file: *const SoundFile     // Each task opens its own source through the layout of this sound.
    #[Swag.View]
    path: string
    #[Swag.View]
    packets: [..] const SoundPacket
    #[Swag.View]
    config:     [..] const u8
    sampleRate: u32
    channels:   u32
}

// A run of FLAC packets that one task decodes, with the samples of its own.
private struct FlacDecodeJob!{T}
{
    firstPacket: u64
    nextPacket:  u64
    endPacket:   u64
    error:       Swag.Error
    pcm:         Array!{T}     // Only grows, so that the batches share it.
}

private impl FlacDecodeJob
{
    // Decodes the packets, and keeps the error that stops them.
    mtd run(input: FlacDecodeInput)
    {
        catch .decode(input) as e
        {
            .error.capture(e)
        }
    }

    mtd decode(input: FlacDecodeInput) fail
    {
        let channels = input.channels
        let packets  = input.packets

        var codec: Flac.Codec
        codec.configure(.Flac, #typeof(T) == f32 ? .Float32 : .Pcm16, #typeof(Flac.Codec), unwrap Swag.getContext().allocator)
        let packetCodec: IPacketCodec = ref codec
        try packetCodec.initialize(input.config, input.sampleRate, channels)

        var source = try ByteSource.openFile(input.path, .ReadWrite, input.file.sourceLayout())
        var offset = 0_u64
        while .nextPacket < .endPacket
        {
            let packet  = packets[.nextPacket]
            let count   = cast(u64, packet.sampleFrameCount) * channels
            let part    = .pcm.toSlice()[offset until offset + count]
            let payload = packet.byteSize ? try packetPayload(ref source, packet) : []
            try decodePayload(packetCodec, packet, payload, channels * #sizeof(T), Slice.asMutableBytes(part))
            offset      += count
            .nextPacket += 1
        }
    }
}

// Returns the stored bytes of `packet`.
internal func packetPayload(source: *ByteSource, packet: SoundPacket)->[..] const u8 fail
    where ends source.window
{
    try source.seek(packet.sourceOffset)
    let window = try source.peek(packet.byteSize)
    return window[until packet.byteSize]
}

// Decodes `packet` from its `payload`. The output takes `bytesPerFrame` for each sample frame, and fills `destination`.
internal func decodePayload(codec: IPacketCodec, packet: SoundPacket, payload: [..] const u8, bytesPerFrame: u64, destination: [..] u8) fail
    where ends codec
{
    // A packet without payload is a gap in the stream, delivered as silence.
    if not packet.byteSize
    {
        Slice.clear(destination)
        return
    }

    var whole: Array!{u8}
    let produced = try packet.decode(codec, payload, bytesPerFrame, ref whole, destination)
    if produced != destination.count
    {
        fail InvalidFormatError{"compressed sound packet decoded to an unexpected size"}
    }
}

private func publishAc3Batch!{T}(batch: *Dolby.Ac3DecodeBatch!{T}, range: *SampleRange, channels: u32, consumer: func||([..] const T)->bool)->bool
{
    let samples = channels * Dolby.Ac3PipelineFrames
    let pcm     = batch.pcm.toSlice()
    for packet in batch.count
    {
        if not range.publish(pcm[packet * samples until (packet + 1) * samples], channels, consumer)
        {
            return false
        }
    }

    batch.count = 0
    return true
}

// Packets that one decoder decodes, and the audible frames wanted of them.
internal struct PacketRun
{
    beginPacket: u64
    endPacket:   u64
    firstFrame:  u64
    frameCount:  u64
}

internal impl SoundFile
{
    // Splits a range of a chained file, whose recordings each start from a new decoder.
    mtd const linkRuns(firstFrame, frameCount: u64)->Array!{PacketRun}
    {
        var result: #returntype
        let endFrame = firstFrame + frameCount
        for link, index in .linkTable
        {
            let begin = Math.max(firstFrame, link.firstFrame)
            let end   = Math.min(endFrame, link.firstFrame + link.frameCount)
            if begin < end
            {
                let last = index + 1 == .linkTable.count
                result.add({link.firstPacket, last ? .packets.count : .linkTable[index + 1].firstPacket, begin, end - begin})
            }
        }

        return result
    }

    // Returns the packet to start from so that the frame `firstFrame` is right.
    mtd const firstDecodedPacket(descriptor: *const PacketCodecDesc, beginPacket, firstFrame: u64)->u64
    {
        let target = .leadingTrim + firstFrame
        if .encoding == .AacLc or .encoding == .AacLatm or .encoding == .Mp2
        {
            return .prerollPacket(.packetAtDecodedFrame(target))
        }

        if not firstFrame or not descriptor.independentFrames
        {
            return beginPacket
        }

        let packet = .packetAtDecodedFrame(target)
        return .encoding == .Ape ? .prerollPacket(packet) : packet
    }
}

private impl SoundFile
{
    // Decodes a range of a sound whose codec writes samples of type `T`.
    mtd const decodePackets!{T}(firstFrame, frameCount: u64, consumer: func||([..] const T)->bool) fail
    {
        if .linkTable.isEmpty()
        {
            try .decodePacketRun!{T}({0, .packets.count, firstFrame, frameCount}, consumer)
            return
        }

        for run in .linkRuns(firstFrame, frameCount)
        {
            var accepted = true
            try .decodePacketRun!{T}(run, func|ref consumer, ref accepted|(part)
            {
                accepted = consumer(part)
                return accepted
            })

            if not accepted
            {
                return
            }
        }
    }

    // Decodes a run of packets with one decoder, or with several for the codecs that can share the work.
    mtd const decodePacketRun!{T}(run: PacketRun, consumer: func||([..] const T)->bool) fail
    {
        let {beginPacket, endPacket, firstFrame, frameCount} = run
        let descriptor = try .resolvePacketCodec()

        if descriptor.type == #typeof(Mp3.Codec) and
           not Swag.jit() and
           (try Mp3.decodeParallel!{T}(me, firstFrame, frameCount, consumer))
        {
            return
        }

        if .encoding == .Ac3 and
           frameCount >= 6 * Dolby.Ac3PipelineFrames and
           not Swag.jit() and
           Swag.workerCount() > 1 and
           Dolby.isNativeAc3Codec(unwrap descriptor.type)
        {
            let decoded = .channelCount == 2 ? try .decodeAc3Pipeline!{T, 2}(firstFrame, frameCount, consumer) :
                          try .decodeAc3Pipeline!{T, 0}(firstFrame, frameCount, consumer)
            if decoded
            {
                return
            }
        }

        // FLAC frames can be decoded out of order once the container has indexed them.
        if descriptor.type == #typeof(Flac.Codec) and
           frameCount >= SoundDecodeReadSize / (.channelCount * #sizeof(s16)) and
           not Swag.jit() and
           Swag.workerCount() > 1
        {
            try .decodeFlac!{T}(firstFrame, frameCount, Swag.workerCount(), consumer)
            return
        }

        let allocator   = unwrap Swag.getContext().allocator
        let packetCodec = descriptor.create(.encoding, allocator, #typeof(T) == f32 ? .Float32 : .Pcm16)
        defer destroyCodec(packetCodec)

        let config = .packetConfig(beginPacket)
        try packetCodec.initialize(config, .sampleRate, .channelCount)
        if descriptor.hasPageBatches and
           .channelCount >= 6 and
           not Swag.jit() and
           Swag.workerCount() > 1
        {
            try Vorbis.enablePageBatches(packetCodec, config)
        }

        var source        = try .openSource(.ReadWrite)
        var decoded:      Array!{T}
        let firstPacket   = .firstDecodedPacket(ref descriptor, beginPacket, firstFrame)
        let decodedTarget = .leadingTrim + firstFrame
        var range         = SampleRange{decodedTarget - .packetStarts[firstPacket], frameCount}
        var aacLanes      = 0_u64
        var aacEnd        = 0_u64
        var batchSamples: Array!{T}
        if .encoding == .AacLc and
           frameCount >= SoundAacMinBatchPackets * AacBatchPacketFrames and
           not Swag.jit() and
           Aac.canDecodePacketBatch(packetCodec)
        {
            let workers = Swag.workerCount()
            if workers > 1
            {
                aacLanes = Math.min(Aac.MaxPacketBatchLanes, cast(u64, workers) + 1)
                aacEnd   = .packetAtDecodedFrame(decodedTarget + frameCount - 1) + 1
            }
        }

        var index = firstPacket
        while index < endPacket
        {
            if aacLanes and index != firstPacket and index < aacEnd
            {
                var deferred: Swag.Error
                let batch = .measureAacBatch(index, aacEnd, #sizeof(T))
                if batch.packets
                {
                    catch {
                        batchSamples.resize(batch.packets * AacBatchPacketFrames * .channelCount)
                        try source.seek(.packets[index].sourceOffset)

                        // Borrow one bounded compressed span. Each access unit may leave gaps between
                        // payloads, but all slices remain valid until the batch joins.
                        let bytes = try source.peek(batch.length)
                        let spans = .packets.toSlice()[index until index + batch.packets]
                        try decodeAacPackets(packetCodec, bytes, spans, batchSamples.toSlice(), aacLanes)
                    } as e
                    {
                        deferred.capture(e)
                    }
                }

                if not deferred.isEmpty()
                {
                    // Preparation and synthesis leave the decoder unchanged on failure.
                    // Revisit the same packets normally so callbacks can cancel first.
                    aacLanes = 0
                }
                else if batch.packets
                {
                    let samplesPerPacket = AacBatchPacketFrames * .channelCount
                    let samples = batchSamples.toSlice()
                    for packetIndex in batch.packets
                    {
                        let offset = packetIndex * samplesPerPacket
                        if not range.publish(samples[offset until offset + samplesPerPacket], .channelCount, consumer)
                        {
                            return
                        }
                    }

                    index += batch.packets
                    continue
                }
            }

            let packet = .packets[index]
            decoded.resize(cast(u64, packet.sampleFrameCount) * .channelCount)
            let payload = packet.byteSize ? try packetPayload(ref source, packet) : []
            try decodePayload(packetCodec, packet, payload, .channelCount * #sizeof(T), Slice.asMutableBytes(decoded.toSlice()))
            if not range.publish(decoded.toSlice(), .channelCount, consumer)
            {
                return
            }

            index += 1
        }
    }

    #[Swag.NoInline]
    mtd const decodeAc3Pipeline!{T, FixedChannels: u32}(firstFrame, frameCount: u64, consumer: func||([..] const T)->bool)->bool fail
    {
        const PacketFrames        = Dolby.Ac3PipelineFrames
        const FirstPacketChannels = FixedChannels ? FixedChannels : 6
        let channels      = FixedChannels ? FixedChannels : .channelCount
        let packetSamples = PacketFrames * channels
        let target        = .leadingTrim + firstFrame
        let end           = .packetAtDecodedFrame(target + frameCount - 1) + 1
        for packet in .packets.toSlice()[until end]
        {
            // Caller-supplied packet maps may contain silence or different packet durations.
            if not packet.byteSize or
               packet.byteSize > ByteSource.WindowSize or
               packet.sampleFrameCount != PacketFrames or
               packet.isTrimmed()
            {
                return false
            }
        }

        var pipeline: Dolby.Ac3DecodePipeline
        pipeline.initialize(.sampleRate, channels)
        var source  = try .openSource(.ReadWrite)
        var range   = SampleRange{target, frameCount}
        var first: [FirstPacketChannels * PacketFrames] T
        let packet0 = .packets[0]
        try source.seek(packet0.sourceOffset)
        let window = try source.peek(packet0.byteSize)
        try pipeline.decode(window[until packet0.byteSize], first)
        if not range.publish(first[until packetSamples], channels, consumer)
        {
            return true
        }

        // The caller reads the packets of one batch while a task synthesizes the one before.
        var loading: Dolby.Ac3DecodeBatch!{T}
        var lane:    Dolby.Ac3SynthesisLane!{T}
        loading.initialize(channels)
        lane.batch.initialize(channels)
        pipeline.copySynthesis(ref lane)
        var index = 1_u64
        var tasks: Swag.TaskGroup
        while index < end
        {
            let stop = Math.min(end, index + loading.capacity())
            var error: Swag.Error
            catch {
                while index < stop
                {
                    let packet = .packets[index]
                    try source.seek(packet.sourceOffset)
                    let compressed = try source.peek(packet.byteSize)
                    try pipeline.prepare(ref loading, compressed[until packet.byteSize])
                    index += 1
                }
            } as e
            {
                error.capture(e)
            }

            try tasks.join()
            if not publishAc3Batch(ref lane.batch, ref range, channels, consumer)
            {
                return true
            }

            swap(ref loading, ref lane.batch)
            if not error.isEmpty()
            {
                lane.synthesize()
                if not publishAc3Batch(ref lane.batch, ref range, channels, consumer)
                {
                    return true
                }

                try error.raise()
            }

            if lane.batch.count
            {
                tasks.spawn(func|ref lane|() { lane.synthesize() })
            }
        }

        try tasks.join()
        discard publishAc3Batch(ref lane.batch, ref range, channels, consumer)
        return true
    }

    // Returns the packets from `begin` that one batch can decode, with the length of the span that holds them. No packet when they are too few.
    #[Swag.NoInline]
    mtd const measureAacBatch(begin, end, sampleBytes: u64)->struct {packets: u64, length: u64}
    {
        let start            = .packets[begin].sourceOffset
        let samplesPerPacket = AacBatchPacketFrames * .channelCount
        let pcmLimit         = SoundDecodeBatchBytes / (samplesPerPacket * sampleBytes)
        let maxCount         = Math.min(end - begin, Aac.MaxPacketBatchSize, pcmLimit)
        var count            = 0_u64
        var length           = 0_u64
        while count < maxCount
        {
            let entry = .packets[begin + count]
            if not entry.byteSize or
               entry.sampleFrameCount != AacBatchPacketFrames or
               entry.isTrimmed() or
               entry.sourceOffset < start
            {
                break
            }

            let endByte = entry.sourceOffset - start + entry.byteSize
            if endByte > SoundDecodeBatchBytes
            {
                break
            }

            length = Math.max(length, endByte)
            count  += 1
        }

        if count < SoundAacMinBatchPackets
        {
            return {0, 0}
        }

        return {count, length}
    }

    // The range lies inside one recording of a chained file.
    mtd const decodeFlac!{T}(firstFrame, frameCount: u64, workers: u32, consumer: func||([..] const T)->bool) fail
    {
        let decodedTarget = .leadingTrim + firstFrame
        let firstPacket   = firstFrame ? .packetAtDecodedFrame(decodedTarget) : 0
        let packetEnd     = .packetAtDecodedFrame(decodedTarget + frameCount - 1) + 1
        let bytesPerFrame = .channelCount * #sizeof(T)
        let config        = .packetConfig(firstPacket)
        let nativeFrames  = config.count >= 4 and config[until 4] == cast([..] const u8, "fLaC")
        let lanes         = cast(u64, workers) + (nativeFrames ? 1_u64 : 0)
        var range         = SampleRange{decodedTarget - .packetStarts[firstPacket], frameCount}
        var jobs: Array!{FlacDecodeJob!{T}}
        jobs.resize(lanes)
        let input = FlacDecodeInput{me, .path.toString(), .packets.toSlice(), config, .sampleRate, .channelCount}

        var batchFirst = firstPacket
        while batchFirst < packetEnd
        {
            // Bound both the output and the amount of compressed data read ahead. A packet
            // larger than the budget remains one serial job with the usual packet allocation.
            // Publish the first packet before starting read-ahead so an early cancellation
            // needs only one decode.
            let batchLimit      = batchFirst == firstPacket ? firstPacket + 1 : packetEnd
            var batchEnd        = batchFirst
            var batchFrames     = 0_u64
            var compressedBytes = 0_u64
            while batchEnd < batchLimit
            {
                let packet = .packets[batchEnd]
                if batchEnd != batchFirst and
                   ((batchFrames + packet.sampleFrameCount) * bytesPerFrame > SoundDecodeBatchBytes or
                    compressedBytes + packet.byteSize > SoundDecodeBatchBytes)
                {
                    break
                }

                batchFrames     += packet.sampleFrameCount
                compressedBytes += packet.byteSize
                batchEnd        += 1
            }

            let batchFrame = .packetStarts[batchFirst]
            let jobCount   = Math.min(lanes, batchEnd - batchFirst, Math.max(1_u64, batchFrames * bytesPerFrame / SoundDecodeReadSize))
            var first      = batchFirst
            for index in jobCount
            {
                var end = batchEnd
                if index + 1 < jobCount
                {
                    let splitFrame = batchFrame + batchFrames * (index + 1) / jobCount
                    end = Math.clamp(.packetAtDecodedFrame(splitFrame), first + 1, batchEnd - (jobCount - index - 1))
                }

                let job = ref jobs[index]
                job.firstPacket = first
                job.nextPacket  = first
                job.endPacket   = end
                job.error       = {}

                let last    = .packets[end - 1]
                let samples = (.packetStarts[end - 1] - .packetStarts[first] + last.sampleFrameCount) * .channelCount
                if job.pcm.count < samples
                {
                    job.pcm.clear()
                    #[Swag.Trusted("'decode' writes the samples of a packet before 'nextPacket' counts it, and nothing reads the samples of another")]
                    {
                        job.pcm.resizeUninitialized(samples)
                    }
                }

                first = end
            }

            if jobCount == 1
            {
                jobs[0].run(input)
            }
            else
            {
                parallel for |ref jobs, const input| index in jobCount
                {
                    jobs[index].run(input)
                }
            }

            // Publish on the caller in packet order. A cancelled range never exposes an
            // error from read-ahead that the sequential consumer would not have reached.
            for ref job in jobs.toSlice()[until jobCount]
            {
                var offset = 0_u64
                for packet in input.packets[job.firstPacket until job.nextPacket]
                {
                    let length = cast(u64, packet.sampleFrameCount) * .channelCount
                    if not range.publish(job.pcm.toSlice()[offset until offset + length], .channelCount, consumer)
                    {
                        return
                    }

                    offset += length
                }

                try job.error.raise()
            }

            batchFirst = batchEnd
        }
    }
}

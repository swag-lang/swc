//! Format: Interleaved Float32 samples of any sound.
//! Supported: Whole and ranged decoding with up to 24 bits of the source kept, and the precision a source states.
//! Not supported: Resampling, channel remixing, and the lowest bits of integer samples wider than 24 bits.
//! Role: This file owns the output that keeps the precision of its source, beside the PCM16 one.
//
#global public

using Core, Core.Errors

// Receives one borrowed chunk of interleaved Float32 samples.
//
// The slice remains valid only for the duration of the call, and holds complete sample frames. Return `true`
// to continue or `false` to stop successfully.
alias SoundFloat32Consumer = func||([..] const f32)->bool

impl SoundFile
{
    // Returns the smallest output that keeps the precision of this sound: PCM16 or Float32.
    //
    // The result is [[Audio.SoundFileEncoding.Pcm16]] when [[Audio.SoundFile.decodePcm16]] gives all there is, and
    // [[Audio.SoundFileEncoding.Float32]] when [[Audio.SoundFile.decodeFloat32]] gives more: for floating-point
    // samples, for integer ones of more than 16 bits, and for a lossy codec, which works in a higher precision
    // whatever it was made from. Voices play the sound in this precision.
    mtd const preciseEncoding()->SoundFileEncoding
    {
        if not .usesPacketCodec()
        {
            return pcmSampleBits(.encoding) > 16 ? .Float32 : .Pcm16
        }

        let descriptor = catch .resolvePacketCodec() orelse {}
        if not descriptor.canWriteFloat32
        {
            return .Pcm16
        }

        switch .encoding
        {
        case .Flac, .Alac, .WavPack, .Ape, .PcmDvd: return .validBitsPerSample > 16 ? .Float32 : .Pcm16
        default: return .Float32
        }
    }

    // Decodes this sound sequentially to interleaved Float32 chunks.
    //
    // Full scale is 1. Integer samples of up to 24 bits are exact: multiply them by two to the power of their width
    // less one to get them back. Wider ones are rounded to the 24 bits that Float32 has. Floating-point samples
    // keep their value, also beyond full scale, and one that is infinite or not a number is silence. A lossy codec
    // can go beyond full scale too, where [[Audio.SoundFile.decodePcm16]] saturates.
    //
    // The frames are the same as those of [[Audio.SoundFile.decodePcm16]], which is faster on long sounds because
    // it can share the work between threads. `consumer` borrows each chunk only until it returns; returning
    // `false` cancels the remaining work without failure.
    mtd const decodeFloat32(consumer: SoundFloat32Consumer)->void fail
        => try .decodeFloat32(0, .frameCount, consumer)

    // Decodes a selected audible sample-frame range to interleaved Float32 chunks.
    //
    // The range follows the rules of [[Audio.SoundFile.decodePcm16]].
    //
    // ```swag
    // var peak: f32
    // try sound.decodeFloat32(48_000, 96_000, func|ref peak|(part: [..] const f32)->bool
    // {
    //     for sample in part
    //     {
    //         peak = Core.Math.max(peak, Core.Math.abs(sample))
    //     }
    //
    //     return true
    // })
    // ```
    mtd const decodeFloat32(firstFrame, frameCount: u64, consumer: SoundFloat32Consumer) fail
    {
        try .checkDecodeRange(firstFrame, frameCount)
        if not frameCount
        {
            return
        }

        if not .usesPacketCodec()
        {
            try .decodeFixedFloat32(firstFrame, frameCount, consumer)
            return
        }

        if .linkTable.isEmpty()
        {
            discard try .decodeFloat32Run({0, .packets.count, firstFrame, frameCount}, consumer)
            return
        }

        for run in .linkRuns(firstFrame, frameCount)
        {
            if not (try .decodeFloat32Run(run, consumer))
            {
                return
            }
        }
    }

    // Decodes a selected range to a caller-owned buffer of interleaved Float32 samples.
    //
    // The length of `destination` must be a multiple of [[Audio.SoundFile.numChannels]] and selects the number of
    // audible sample frames starting at `firstFrame`. A decode failure may leave part of it written.
    mtd const decodeFloat32(firstFrame: u64, destination: [..] f32) fail
    {
        if not .channelCount or destination.count % .channelCount
        {
            fail BadParameterError{"Float32 destination must contain complete sample frames"}
        }

        var remaining = destination
        try .decodeFloat32(firstFrame, destination.count / .channelCount, func|ref remaining|(part)
        {
            Memory.copy(remaining.buffer, part.buffer, part.count * #sizeof(f32))
            remaining = remaining[part.count to]
            return true
        })
    }

    private mtd const decodeFixedFloat32(firstFrame, frameCount: u64, consumer: SoundFloat32Consumer) fail
    {
        let sampleBytes = cast(u64, pcmSampleBits(.encoding) / 8)
        if not sampleBytes
        {
            fail UnsupportedFormatError{"unsupported sound encoding"}
        }

        var codec: CodecPcmToFloat32
        codec.configure(.encoding, .Float32, #typeof(CodecPcmToFloat32), unwrap Swag.getContext().allocator)
        let decoder: ICodec = ref codec
        let bytesPerFrame   = sampleBytes * .channelCount
        let windowBytes     = Math.max(SoundDecodeReadSize / bytesPerFrame, 1) * bytesPerFrame
        let isPreloaded     = .packets.isEmpty() and .isDataPreloaded()
        var offset          = firstFrame * bytesPerFrame
        let end             = offset + frameCount * bytesPerFrame
        var samples: Array!{f32}
        while offset < end
        {
            let wanted = Math.min(windowBytes, end - offset)
            var payload: Array!{u8}
            if offset >= .dataSize or wanted > .dataSize - offset
            {
                fail InvalidFormatError{"sound payload is truncated"}
            }

            if not isPreloaded
            {
                payload = try .readPayload(offset, wanted)
                if payload.count != wanted
                {
                    fail InvalidFormatError{"sound payload is truncated"}
                }
            }

            let source = isPreloaded ? .data.storage() + offset : payload.storage()
            let count  = wanted / sampleBytes
            samples.reserve(count)
            discard try decoder.decode(samples.storage(), count * #sizeof(f32), source, wanted)
            if not consumer(Swag.makeSlice(samples.storage(), count))
            {
                return
            }

            offset += wanted
        }
    }

    // Decodes the packets of one decoder. Returns false once `consumer` stops.
    private mtd const decodeFloat32Run(run: PacketRun, consumer: SoundFloat32Consumer)->bool fail
    {
        let descriptor  = try .resolvePacketCodec()
        let isNative    = descriptor.canWriteFloat32
        let codec       = descriptor.create(.encoding, unwrap Swag.getContext().allocator, isNative ? .Float32 : .Pcm16)
        let sampleBytes = isNative ? #sizeof(f32) : #sizeof(s16)
        defer cast(*Codec, codec.buffer).destroy()
        try codec.initialize(.packetConfig(run.beginPacket), .sampleRate, .channelCount)

        var source = try .openSource(.ReadWrite)
        let first  = .firstDecodedPacket(ref descriptor, run.beginPacket, run.firstFrame)
        var range  = SampleRange{.leadingTrim + run.firstFrame - .packetStarts[first], run.frameCount}
        var packetBytes: Array!{u8}
        var narrow:      Array!{s16}
        var samples:     Array!{f32}
        for packet in .packets.toSlice()[first until run.endPacket]
        {
            let count = cast(u64, packet.sampleFrameCount) * .channelCount
            samples.reserve(count)
            var output = cast([*] u8, samples.storage())
            if not isNative
            {
                narrow.reserve(count)
                output = cast([*] u8, narrow.storage())
            }

            try readPacketSamples(codec, ref source, ref packetBytes, packet, .channelCount * sampleBytes, output, count * sampleBytes)
            let {skipped, delivered} = range.take(packet.sampleFrameCount)
            if not delivered
            {
                continue
            }

            if not isNative
            {
                widenPcm16(samples.storage(), Swag.makeSlice(narrow.storage(), count))
            }

            if not consumer(Swag.makeSlice(samples.storage() + skipped * .channelCount, delivered * .channelCount))
            {
                return false
            }

            if not range.framesLeft
            {
                break
            }
        }

        return true
    }
}

// Returns the width of the samples that lossless packets were made from, or 16 for any other packets.
//
// What cannot be read here fails when the packets are decoded.
internal func codedSampleBits(encoding: SoundFileEncoding, config: [..] const u8, source: *ByteSource, packets: [..] const SoundPacket)->u32
{
    switch encoding
    {
    case .Flac:    return catch Flac.sampleBits(config) orelse 16
    case .Alac:    return (catch Alac.readConfig(config) orelse {sampleBits: 16}).sampleBits
    case .Ape:     return (catch Ape.StreamConfig.read(config) orelse {sampleBits: 16}).sampleBits
    case .PcmDvd:  return (catch dvdPcmFormat(config[0]) orelse {bitsPerSample: 16}).bitsPerSample
    case .WavPack: return catch WavPack.sampleBits(config, source, packets) orelse 16
    default:       return 16
    }
}

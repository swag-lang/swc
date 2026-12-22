using Core, Core.Errors

// Compares a decode against libopus's, the reference implementation of the format. The SILK layer
// is integer arithmetic and matches it exactly; the CELT layer is floating point, where two correct
// decoders differ in the last bits, so the measure is the root mean square of the difference across
// the whole stream, against the full scale.
private func opusAssertCloseTo(name: string, channels: u32, tolerance: f64, maximumDifference: s32 = -1)
{
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.opus", name).toString()).toString())
    Swag.require(sound.sampleEncoding() == .Opus)
    Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == channels)
    Swag.require(sound.isPacketStream() and not sound.isDataPreloaded())

    let decoded = expect audioDecodeSoundPcm16(ref sound)
    let wanted  = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("%.pcm", name).toString()).toString())
    Swag.require(decoded.count == sound.sampleFrameCount() * channels)
    Swag.require(decoded.count * #sizeof(s16) == wanted.count)

    let wantedAt = cast([*] const s16, wanted.storage())
    var energy   = 0.0_f64
    var worst    = 0.0_f64
    var worstAt  = 0_u64
    for index in decoded.count
    {
        let difference = cast(f64, decoded[index]) - cast(f64, wantedAt[index])
        energy += difference * difference
        if Math.abs(difference) > worst
        {
            worst   = Math.abs(difference)
            worstAt = index
        }
    }

    let rms = Math.sqrt(energy / cast(f64, decoded.count)) / 32768.0_f64
    if name == "opus-mono-silk-plus6db"
    {
        Swag.require(worst <= 1.0_f64)
    }

    if maximumDifference >= 0
    {
        Swag.require(worst <= cast(f64, maximumDifference))
    }

    if rms > tolerance
    {
        Swag.print("opus ", name, ": rms ", rms, " over ", decoded.count, " samples, worst ", worst, " at ", worstAt, "\n")
    }

    Swag.require(rms <= tolerance)
}

// Opus maps the SILK 60 ms duration to 2880 samples; every frame mode fits one decoder buffer.
#test
{
    const SilkTocs: [12] u8 = [0x00, 0x08, 0x10, 0x18,
                               0x20, 0x28, 0x30, 0x38,
                               0x40, 0x48, 0x50, 0x58]
    const SilkFrames: [12] u64 = [480, 960, 1_920, 2_880,
                                  480, 960, 1_920, 2_880,
                                  480, 960, 1_920, 2_880]
    for toc, index in SilkTocs
    {
        var packet: [1] u8 = [toc]
        Swag.require(Opus.packetFrames(Swag.makeSlice(ref packet[0], packet.count)) == SilkFrames[index])
    }

    const HybridTocs:   [4] u8  = [0x60, 0x68, 0x70, 0x78]
    const HybridFrames: [4] u64 = [480, 960, 480, 960]
    for toc, index in HybridTocs
    {
        var packet: [1] u8 = [toc]
        Swag.require(Opus.packetFrames(Swag.makeSlice(ref packet[0], packet.count)) == HybridFrames[index])
    }

    const CeltTocs: [16] u8 = [0x80, 0x88, 0x90, 0x98,
                               0xA0, 0xA8, 0xB0, 0xB8,
                               0xC0, 0xC8, 0xD0, 0xD8,
                               0xE0, 0xE8, 0xF0, 0xF8]
    const CeltFrames: [16] u64 = [120, 240, 480, 960,
                                  120, 240, 480, 960,
                                  120, 240, 480, 960,
                                  120, 240, 480, 960]
    for toc, index in CeltTocs
    {
        var packet: [1] u8 = [toc]
        Swag.require(Opus.packetFrames(Swag.makeSlice(ref packet[0], packet.count)) == CeltFrames[index])
    }

    var maximumPacket: [2] u8 = [0x1B, 0x02]
    Swag.require(Opus.packetFrames(Swag.makeSlice(ref maximumPacket[0], maximumPacket.count)) == 5_760)
    maximumPacket[1] = 0x03
    Swag.require(not Opus.packetFrames(Swag.makeSlice(ref maximumPacket[0], maximumPacket.count)))
}

// The public packet-duration query reads the Opus TOC and rejects a truncated multi-frame header.
#test
{
    var packet: [2] u8 = [0x98, 0]
    Swag.require(expect packetFrameCount(.Opus, Swag.makeSlice(ref packet[0], packet.count)) == 960)

    packet[0] = 0x0B
    packet[1] = 2
    Swag.require(expect packetFrameCount(.Opus, Swag.makeSlice(ref packet[0], packet.count)) == 1_920)

    var truncated: [1] u8 = [0x0B]
    var outcome:   Swag.Error
    discard catch packetFrameCount(.Opus, Swag.makeSlice(ref truncated[0], truncated.count)) into outcome
    Swag.require(outcome.value() is Errors.InvalidFormatError)
}

// Stereo tones in 20 ms CELT frames: the transform layer, its allocation, spreading, and stereo
// coding, at the fullband the music application selects.
#test
{
    opusAssertCloseTo("opus-stereo-48000", 2, 0.00001_f64)
}

// A mono tone at a voice bitrate: SILK alone, in its integer arithmetic, through the resampler.
#test
{
    opusAssertCloseTo("opus-mono-silk", 1, 0.0_f64)
}

// Mono CELT uses the single-channel spectral path and has its own comparison with libopus.
#test
{
    const Name = "opus-mono-celt-48000"
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.opus", Name).toString()).toString())
    Swag.require(sound.numChannels() == 1 and sound.sampleRateHz() == 48_000)
    Swag.require(sound.sampleFrameCount() == 480_000)
    opusAssertCloseTo(Name, 1, 0.00001_f64, 1)
}

// OpusHead's Q8 output gain is applied to the decoded SILK samples.
#test
{
    opusAssertCloseTo("opus-mono-silk-plus6db", 1, 0.000031_f64)
}

// The Opus S16 decoder reference applies soft clipping after the OpusHead gain.
#test
{
    opusAssertCloseTo("opus-voip-16k-mono-plus6db", 1, 0.0_f64)
}

// Stereo voice at a middle bitrate: hybrid frames, the mid/side coding of SILK, the CELT bands
// above it, and the switches to CELT and back with their redundant frames.
#test
{
    opusAssertCloseTo("opus-stereo-hybrid", 2, 0.00001_f64)
}

// Clicks over noise in 10 ms frames, which make the encoder use short blocks and transient
// shaping.
#test
{
    opusAssertCloseTo("opus-transient-48000", 2, 0.00001_f64)
}

// The reader indexes runs of pages, the header's pre-skip becomes the leading trim, and the last
// page's granule position sets the audible length.
#test
{
    var sound = expect SoundFile.load(audioGetTestFixturePath("opus-stereo-48000.opus").toString())
    Swag.require(sound.sampleFrameCount() == 48_000)
    Swag.require(sound.leadingTrim == 312)
    Swag.require(sound.speakerChannelMask() == 0x0003)
    var total = 0_u64
    for index in sound.packetCount()
    {
        total += (expect sound.packet(index)).sampleFrameCount
    }

    Swag.require(total == 48_000 + 312)
}

// All four RFC 6716 frame-packing codes accept empty DTX frames and preserve their sample counts.
#test
{
    let configSound = expect SoundFile.load(audioGetTestFixturePath("opus-mono-silk.opus").toString())
    let path        = audioTempPath("opus-frame-codes", "bin")
    defer discard catch File.delete(path.toString())

    var bytes:   Array!{u8}
    var packets: Array!{SoundPacket}
    const Frames: [4] u32    = [960, 1920, 1920, 1920]
    const Codes:  [4] [2] u8 = [[0x08, 0], [0x09, 0], [0x0A, 0], [0x0B, 2]]
    const Sizes:  [4] u32    = [1, 1, 2, 2]
    for index in Frames.count
    {
        let offset = bytes.count
        bytes.add(Swag.makeSlice(ref Codes[index][0], Sizes[index]))
        packets.add(SoundPacket{offset, Sizes[index], Frames[index]})
    }

    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    const TotalFrames = 6_720_u64
    let sound = expect SoundFile.openPacketStream(path.toString(), .Opus, 48_000, 1, TotalFrames, packets.toSlice(), configSound.decoderConfig.toSlice())
    var decoded: Array!{s16}
    expect sound.decodePcm16(func|decoded = ref decoded|(part: [..] const s16)->bool
    {
        decoded.add(part)
        return true
    })
    Swag.require(decoded.count == TotalFrames)
    for sample in decoded
    {
        Swag.require(sample == 0)
    }
}

// A one-byte DTX frame keeps CELT's overlap history available to the following mode change.
#test
{
    let sourcePath = audioGetTestFixturePath("opus-stereo-hybrid.opus")
    let source     = expect SoundFile.load(sourcePath)
    let path       = audioTempPath("opus-dtx-transition", "bin")
    defer discard catch File.delete(path.toString())

    let raw           = expect File.readAllBytes(sourcePath)
    var bytes:   Array!{u8}
    var packets: Array!{SoundPacket}
    var current: Array!{u8}
    var offset        = 0_u64
    var packetIndex   = 0_u64
    var headerPackets = 2_u32
    var frameCount    = 0_u64
    while offset < raw.count
    {
        let segmentCount = cast(u64, raw[offset + 26])
        var at = offset + 27 + segmentCount
        for segment in segmentCount
        {
            let size = cast(u64, raw[offset + 27 + segment])
            current.add(raw[at until at + size])
            at += size
            if size < 255
            {
                if headerPackets
                {
                    headerPackets -= 1
                }
                else
                {
                    if packetIndex == 20
                    {
                        packets.add(SoundPacket{bytes.count, 1, 960})
                        bytes.add(0x7C)
                        frameCount += 960
                    }

                    let frames = Opus.packetFrames(current.toSlice())
                    packets.add(SoundPacket{bytes.count, cast(u32, current.count), cast(u32, frames)})
                    bytes.add(current.toSlice())
                    frameCount  += frames
                    packetIndex += 1
                }

                current.clear()
            }
        }

        offset = at
    }

    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    let sound = expect SoundFile.openPacketStream(path.toString(),
                                                  .Opus,
                                                  source.sampleRateHz(),
                                                  source.numChannels(),
                                                  frameCount,
                                                  packets.toSlice(),
                                                  source.decoderConfig.toSlice(),
                                                  PacketStreamOptions{leadingTrimFrames: source.leadingTrim,
                                                                      trailingTrimFrames: source.trailingTrim})
    var decoded: Array!{s16}
    expect sound.decodePcm16(func|decoded = ref decoded|(samples: [..] const s16)->bool
    {
        decoded.add(samples)
        return true
    })

    // libopus decodes the first CELT packet after DTX to these samples. The silence packet is
    // between the final hybrid packet and that mode transition.
    const Reference: [8] s16 = [5122, -5867, 5271, -5887, 5402, -5862, 5518, -5794]
    const FirstFrame         = 21 * 960 - 312
    for sample, index in Reference
    {
        Swag.require(Math.abs(cast(s32, decoded[FirstFrame * 2 + index]) - cast(s32, sample)) <= 2)
    }
}

// A voice restarts on the run before the target and discards up to it, so the samples heard after
// a seek are the ones a decode from the start reaches at that position.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var sound  = expect SoundFile.load(audioGetTestFixturePath("opus-transient-48000.opus").toString())
    let wanted = expect audioDecodeSoundPcm16(ref sound)
    let voice  = expect Voice.create(ref sound)
    defer voice.destroy()

    const Target = 30_000_u64
    expect voice.seekSampleFrame(Target)
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.buffer != null and decoded.size >= 32 * 2 * #sizeof(s16))
    let samples = cast([*] const s16, decoded.buffer)
    for index in 32 * 2
    {
        Swag.require(samples[index] == wanted[Target * 2 + index])
    }
}

// A stream whose header announces a channel mapping the decoder does not implement fails on its
// own terms rather than being decoded into noise.
#test
{
    let path = audioTempPath("opus", "opus")
    defer discard catch File.delete(path.toString())

    var bytes = expect File.readAllBytes(audioGetTestFixturePath("opus-mono-silk.opus").toString())

    // The mapping family lives at byte 18 of OpusHead, which the first page carries after its
    // 28-byte header; the page checksum must follow the change for the reader to reach it.
    Swag.require(bytes[28 + 18] == 0)
    bytes[28 + 18] = 2
    let firstPage = expect Ogg.readPageHeader(bytes.toSlice(), 0)
    let checksum  = Ogg.pageChecksum(bytes.toSlice()[0 until firstPage.totalBytes()])
    for i in 4
    {
        bytes[22 + i] = cast(u8, ((checksum >> cast(u32, (8 * i))) & 0xFF))
    }

    expect File.writeAllBytes(path.toString(), bytes.toSlice())
    var errOutcome: Swag.Error
    discard catch SoundFile.load(path.toString()) into errOutcome
    let err = errOutcome.value()
    Swag.require((err is Errors.UnsupportedFormatError))
}

// A six-channel stream codes two stereo pairs and two single channels in every packet. The channels
// come out in WAVE order, as libopus decodes them through FFmpeg.
#test
{
    let path  = audioGetTestFixturePath("opus-5.1-mapping-family1.opus")
    let bytes = expect File.readAllBytes(path.toString())

    // The first page carries OpusHead at byte 28: six channels, family 1, four streams,
    // two coupled streams, and the standard 5.1 mapping table.
    const HeadOffset = 28_u64
    Swag.require(bytes[HeadOffset + 9] == 6)
    Swag.require(bytes[HeadOffset + 18] == 1)
    Swag.require(bytes[HeadOffset + 19] == 4 and bytes[HeadOffset + 20] == 2)
    const Mapping: [6] u8 = [0, 4, 1, 2, 3, 5]
    for channel, index in Mapping
    {
        Swag.require(bytes[HeadOffset + 21 + index] == channel)
    }

    let sound = expect SoundFile.load(path)
    Swag.require(sound.numChannels() == 6 and
                 sound.speakerChannelMask() == 0x003F and
                 sound.sampleFrameCount() == 48_000)
    let wanted = expect File.readAllBytes(audioGetTestFixturePath("opus-5.1-mapping-family1-8000.pcm"))
    var decoded: Array!{s16}
    decoded.resize(8_000 * 6)
    expect sound.decodePcm16(0, decoded.toSlice())
    Swag.require(wanted.count == decoded.count * #sizeof(s16))
    let wantedAt = cast([*] const s16, wanted.storage())
    var worst    = 0_s32
    for sample, index in decoded
    {
        worst = Math.max(worst, Math.abs(cast(s32, sample) - cast(s32, wantedAt[index])))
    }

    Swag.require(worst <= 1)
}

// A channel mapping is checked before any packet is decoded, and a packet that ends before its last
// stream fails.
#test
{
    const Head: [27] u8 = ['O', 'p', 'u', 's', 'H', 'e', 'a', 'd', 1, 6, 0, 0, 0x80, 0xBB, 0, 0, 0, 0, 1, 4, 2, 0, 4, 1, 2, 3, 5]
    let refuse = func(at: u64, value: u8, count = 27_u64)->bool
    {
        var head = Head
        head[at] = value
        var outcome: Swag.Error
        discard catch Opus.readChannelMapping(Swag.makeSlice(ref head[0], count)) into outcome
        return not outcome.isEmpty()
    }

    Swag.require(not refuse(9, 6) and not refuse(18, 255) and not refuse(26, 255))
    Swag.require(refuse(9, 6, 26))     // Truncated table.
    Swag.require(refuse(9, 9))         // Too many channels.
    Swag.require(refuse(18, 2))        // Ambisonics.
    Swag.require(refuse(19, 0))        // No stream.
    Swag.require(refuse(20, 5))        // More pairs than streams.
    Swag.require(refuse(26, 6))        // Missing stream channel.

    let codec   = findPacketCodec(.Opus)
    let decoder = codec.create(.Opus, unwrap Swag.getContext().allocator)
    defer Memory.delete(cast(*Codec, decoder.buffer))
    expect decoder.initialize(Head, 48_000, 6)
    var samples: [6 * 960] s16

    // Three self-delimited packets of one empty 20 ms frame, then the last stream's packet.
    const Packet: [7] u8 = [0xFC, 0, 0xFC, 0, 0xF8, 0, 0xF8]
    Swag.require((expect decoder.decodePacket(ref samples[0], #sizeof(samples), Packet)) == #sizeof(samples))
    for count in 1_u64 until Packet.count
    {
        var outcome: Swag.Error
        discard catch decoder.decodePacket(ref samples[0], #sizeof(samples), Packet[until count]) into outcome
        Swag.require(outcome.value() is Errors.InvalidFormatError)
    }
}

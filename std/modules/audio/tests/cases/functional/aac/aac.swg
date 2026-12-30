using Core, Core.Errors

private func aacTestPackets(path: string)->Array!{SoundPacket} fail
{
    let bytes  = try File.readAllBytes(path)
    var result: #returntype
    var offset = 0_u64
    while offset < bytes.count
    {
        if bytes.count - offset < 7 or bytes[offset] != 0xFF or bytes[offset + 1] & 0xF6 != 0xF0
        {
            fail InvalidFormatError{"AAC test fixture has an invalid ADTS header"}
        }

        let frameSize = (cast(u32, (bytes[offset + 3] & 3)) << 11) |
                        (cast(u32, bytes[offset + 4]) << 3) |
                        (cast(u32, bytes[offset + 5]) >> 5)
        if frameSize < 7 or frameSize > bytes.count - offset
        {
            fail InvalidFormatError{"AAC test fixture has a truncated ADTS frame"}
        }

        result.add(SoundPacket{offset + 7, frameSize - 7, 1024})
        offset += frameSize
    }

    return result
}

private func aacTestSound()->SoundFile fail
{
    const Config: [2] u8 = [0x12, 0x10]
    let path    = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let packets = try aacTestPackets(path)
    return try SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1024, packets.toSlice(), Config)
}

private func aacTestSound51()->SoundFile fail
{
    const Config: [2] u8 = [0x11, 0xB0]
    let path    = audioGetTestFixturePath("aac-lc-5.1-48000.aac")
    let packets = try aacTestPackets(path)
    return try SoundFile.openPacketStream(path, .AacLc, 48_000, 6, packets.count * 1024, packets.toSlice(), Config)
}

// A packet without payload is a gap in the stream: it decodes to silence, and the sound around it
// decodes exactly as it does without the gap, whether the whole sound is decoded or streamed.
#test
{
    const Config:    [2] u8 = [0x12, 0x10]
    const GapAt:     u64    = 10
    const GapFrames: u32    = 2048
    let path    = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let packets = expect aacTestPackets(path)
    var gapped: Array!{SoundPacket}
    for packet, index in packets
    {
        if index == GapAt
        {
            gapped.add({0, 0, GapFrames})
        }

        gapped.add(packet)
    }

    var plain  = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1024, packets.toSlice(), Config)
    var sparse = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1024 + GapFrames, gapped.toSlice(), Config)
    Swag.require(sparse.sampleFrameCount() == plain.sampleFrameCount() + GapFrames)

    var plainSamples, sparseSamples: Array!{s16}
    expect plain.decodePcm16(func|plainSamples = ref plainSamples|(samples: [..] const s16)->bool
    {
        plainSamples.add(samples)
        return true
    })
    expect sparse.decodePcm16(func|sparseSamples = ref sparseSamples|(samples: [..] const s16)->bool
    {
        sparseSamples.add(samples)
        return true
    })

    let gapStart = GapAt * 1024 * 2
    let gapCount = cast(u64, GapFrames) * 2
    let after    = plainSamples.count - gapStart
    Swag.require(sparseSamples.count == plainSamples.count + gapCount)
    for index in gapCount
    {
        Swag.require(sparseSamples[gapStart + index] == 0)
    }

    Swag.require(Memory.compare(unwrap sparseSamples.buffer, unwrap plainSamples.buffer, gapStart * #sizeof(s16)) == 0)
    Swag.require(Memory.compare(sparseSamples.buffer + gapStart + gapCount, plainSamples.buffer + gapStart, after * #sizeof(s16)) == 0)

    // A streaming voice plays the same samples, including after a seek into the gap.
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sparse)
    defer voice.destroy()
    var streamed: Array!{s16}
    for
    {
        let chunk = expect voice.readBuffer()
        if not chunk.size
        {
            break
        }

        streamed.add(cast([*] const s16, unwrap chunk.buffer)[0 until chunk.size / #sizeof(s16)])
    }

    Swag.require(streamed.count == sparseSamples.count)
    Swag.require(Memory.compare(unwrap streamed.buffer, sparseSamples.buffer, streamed.count * #sizeof(s16)) == 0)

    const IntoGap = GapAt * 1024 + 1000
    discard expect voice.seekSampleFrame(IntoGap)
    let resumed = expect voice.readBuffer()
    let first   = cast([*] const s16, unwrap resumed.buffer)
    Swag.require(resumed.size >= gapCount * #sizeof(s16))
    Swag.require(Memory.compare(first, sparseSamples.buffer + IntoGap * 2, resumed.size) == 0)
}

// A short final AAC packet still decodes its full transform block, but only the
// unpadded source frames reach sequential consumers and a seeked voice.
#test
{
    const Config: [2] u8 = [0x12, 0x10]
    const Lead = 1_024_u64
    const Tail = 37_u64
    let path          = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let packets       = expect aacTestPackets(path)
    let decodedFrames = packets.count * 1_024
    var full          = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, decodedFrames, packets.toSlice(), Config)
    var trimmed       = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, decodedFrames, packets.toSlice(), Config, {leadingTrimFrames: Lead,
                                                                                                                              trailingTrimFrames: Tail})
    Swag.require(trimmed.sampleFrameCount() == decodedFrames - Lead - Tail)
    requireError(try SoundFile.openPacketStream(path, .AacLc, 44_100, 2, decodedFrames, packets.toSlice(), Config, {trailingTrimFrames: 1_024}), BadParameterError)
    var withTerminal: Array!{SoundPacket}
    withTerminal.add(packets.toSlice())
    withTerminal.add({0, 1, 0})
    let untrimmed = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, decodedFrames, withTerminal.toSlice(), Config)
    Swag.require(untrimmed.sampleFrameCount() == decodedFrames)
    var all: Array!{s16}
    expect full.decodePcm16(func|all = ref all|(part: [..] const s16)->bool
    {
        all.add(part)
        return true
    })
    var audible: Array!{s16}
    expect trimmed.decodePcm16(func|audible = ref audible|(part: [..] const s16)->bool
    {
        audible.add(part)
        return true
    })
    Swag.require(audible.count == trimmed.sampleFrameCount() * 2)
    Swag.require(Slice.equals(audible.toSlice(), all[Lead * 2 until all.count - Tail * 2]))

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref trimmed)
    defer voice.destroy()
    var played: Array!{s16}
    for
    {
        let part = expect voice.readBuffer()
        if not part.buffer
        {
            break
        }

        let samples = cast([*] const s16, part.buffer)
        played.add(samples[until part.size / #sizeof(s16)])
    }

    Swag.require(Slice.equals(played.toSlice(), audible.toSlice()))

    let lastStart = trimmed.sampleFrameCount() - 23
    discard expect voice.seekSampleFrame(lastStart)
    let finalPart = expect voice.readBuffer()
    Swag.require(finalPart.size == 23 * 2 * #sizeof(s16))
    let finalSamples = cast([*] const s16, unwrap finalPart.buffer)
    Swag.require(Slice.equals(finalSamples[until 23 * 2], audible[lastStart * 2 until audible.count]))
}

// The final indexed packet may be a silent gap. Its padding must remain excluded
// even when a voice seeks into its last audible samples.
#test
{
    const Config: [2] u8 = [0x12, 0x10]
    let path    = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    var packets = expect aacTestPackets(path)
    packets.add({0, 0, 1_024})
    var sound = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1_024, packets.toSlice(), Config, {trailingTrimFrames: 37})
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    discard expect voice.seekSampleFrame(sound.sampleFrameCount() - 23)
    let finalPart = expect voice.readBuffer()
    Swag.require(finalPart.size == 23 * 2 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap finalPart.buffer)
    for index in 23 * 2
    {
        Swag.require(samples[index] == 0)
    }

    Swag.require((expect voice.readBuffer()).size == 0)
}

#test
{
    var sound = expect aacTestSound()
    Swag.require(sound.sampleEncoding() == .AacLc)
    Swag.require(sound.sampleRateHz() == 44_100 and sound.numChannels() == 2)
    Swag.require(sound.packetCount() > 40 and not sound.isDataPreloaded())

    // Logical payload reads cross the ADTS headers between sparse access units instead of
    // treating their file offsets as a contiguous byte stream.
    let source = expect File.readAllBytes(audioGetTestFixturePath("aac-lc-stereo-44100.aac"))
    let first  = expect sound.packet(0)
    let second = expect sound.packet(1)
    let joined = expect sound.readPayload(first.byteSize - 3, 6)
    Swag.require(joined[0] == source[first.sourceOffset + first.byteSize - 3])
    Swag.require(joined[2] == source[first.sourceOffset + first.byteSize - 1])
    Swag.require(joined[3] == source[second.sourceOffset])
    Swag.require(joined[5] == source[second.sourceOffset + 2])

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice   = expect audioCreatePcm16Voice(ref sound)
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.size == 4 * 1024 * 2 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap decoded.buffer)
    var peak    = 0_s32
    for index in decoded.size / #sizeof(s16)
    {
        peak = Math.max(peak, Math.abs(cast(s32, samples[index])))
    }

    Swag.require(peak > 1_000)
    Swag.require(audioTonePower(samples, 2_048, 2_048, 2, 0, 440, 44_100) > 10.0 * audioTonePower(samples, 2_048, 2_048, 2, 0, 660, 44_100))
    Swag.require(audioTonePower(samples, 2_048, 2_048, 2, 1, 660, 44_100) > 10.0 * audioTonePower(samples, 2_048, 2_048, 2, 1, 440, 44_100))

    discard expect voice.seekSampleFrame(5 * 1024 + 256)
    let afterSeek = expect voice.readBuffer()
    Swag.require(afterSeek.size == (4 * 1024 - 256) * 2 * #sizeof(s16))
    Swag.require(voice.streamPacketIdx == 9)
    voice.destroy()
}

// AAC channel configuration 6 arrives as C, L, R, SL, SR, LFE. The packet codec emits the WAVE
// 5.1 order L, R, C, LFE, SL, SR that the backend speaker mask describes.
#test
{
    var sound = expect aacTestSound51()
    Swag.require(sound.numChannels() == 6 and sound.speakerChannelMask() == 0x3F)
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()

    let decoded = expect voice.readBuffer()
    Swag.require(decoded.size == 4 * 1024 * 6 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap decoded.buffer)
    const Frequencies: [6] f64 = [300, 400, 500, 600, 700, 800]
    for channel in 6
    {
        // The AAC encoder deliberately low-passes LFE; its 600 Hz probe is almost entirely
        // removed, so channel 3 is checked for decoded activity rather than tone dominance.
        if channel == 3
        {
            continue
        }

        let wanted = audioTonePower(samples, 2_048, 2_048, 6, channel, Frequencies[channel], 48_000)
        let other  = audioTonePower(samples, 2_048, 2_048, 6, channel, Frequencies[(channel + 1) % 6], 48_000)
        Swag.require(wanted > 8.0 * other)
    }

    var lfePeak = 0_s32
    for frame in 4 * 1024
    {
        lfePeak = Math.max(lfePeak, Math.abs(cast(s32, samples[frame * 6 + 3])))
    }

    Swag.require(lfePeak > 100)
}

// Codec priming is part of the decoded timeline, but not of the audible one. Opening a stream
// with leading trim must therefore produce exactly the same first samples as seeking an otherwise
// identical stream to that decoded position, including the AAC overlap pre-roll.
#test
{
    const Trim = 1280_u64
    const Config: [2] u8 = [0x12, 0x10]
    let path    = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let packets = expect aacTestPackets(path)
    var full    = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1024, packets.toSlice(), Config)
    var trimmed = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1024, packets.toSlice(), Config, {leadingTrimFrames: Trim})
    Swag.require(trimmed.sampleFrameCount() == full.sampleFrameCount() - Trim)
    Swag.require(full.timelineStartSeconds() == 0)

    var window = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1024, packets.toSlice(), Config, {timelineStartSeconds: 125.5, displayName: "Commentary", language: "eng"})
    Swag.require(window.timelineStartSeconds() == 125.5 and window.sampleFrameCount() == full.sampleFrameCount())
    Swag.require(window.displayName() == "Commentary" and window.language() == "eng")
    requireError(try SoundFile.openPacketStream(path, .AacLc, 44_100, 2, packets.count * 1024, packets.toSlice(), Config, {timelineStartSeconds: -1}), BadParameterError)

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let fullVoice = expect audioCreatePcm16Voice(ref full)
    defer fullVoice.destroy()
    let trimmedVoice = expect audioCreatePcm16Voice(ref trimmed)
    defer trimmedVoice.destroy()
    discard expect fullVoice.seekSampleFrame(Trim)
    let expected = expect fullVoice.readBuffer()
    let actual   = expect trimmedVoice.readBuffer()
    Swag.require(actual.size == expected.size)
    Swag.require(Memory.compare(unwrap actual.buffer, unwrap expected.buffer, actual.size) == 0)
    var firstRead: Array!{u8}
    firstRead.resize(actual.size)
    Memory.copy(unwrap firstRead.buffer, actual.buffer, actual.size)

    discard expect trimmedVoice.seekSampleFrame(0)
    let rewound = expect trimmedVoice.readBuffer()
    Swag.require(rewound.size == actual.size)
    Swag.require(Memory.compare(unwrap rewound.buffer, firstRead.buffer, actual.size) == 0)
}

#test
{
    var sound = expect aacTestSound()
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect Voice.create(ref sound)
    discard expect voice.play()
    discard expect voice.updateNative()
    Swag.require(voice.playbackSampleFrame() == sound.sampleFrameCount())
    Swag.require(not cast(*NoSoundVoice, unwrap voice.handle).isPlaying)
    voice.destroy()
}

// A seek performed while paused discards the queued buffers, so playing again has to fill them.
// Leaving the voice marked as primed made the next play start the backend on an empty queue: it
// reported itself playing and stayed silent for good, which is what a player hears after its
// first seek.
#test
{
    var sound = expect aacTestSound()
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()

    discard expect voice.play()
    Swag.require(voice.hasState(.PlayedOnce))

    discard expect voice.pause()
    discard expect voice.seekSampleFrame(2 * 1024)
    Swag.require(not voice.hasState(.PlayedOnce))

    discard expect voice.play()
    Swag.require(voice.hasState(.PlayedOnce))
    discard expect voice.updateNative()
    Swag.require(voice.playbackSampleFrame() > 2 * 1024)
}

// An `.aac` file opens on its own, and the index it builds is the one this suite builds by hand.
//
// The hand-built stream is what every other test here decodes, so proving the reader agrees with
// it proves the reader without decoding anything twice.
#test
{
    let path   = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let wanted = expect aacTestPackets(path)
    var sound  = expect SoundFile.load(path.toString())

    Swag.require(sound.sampleEncoding() == .AacLc)
    Swag.require(sound.sampleRateHz() == 44_100 and sound.numChannels() == 2)
    Swag.require(sound.packetCount() == wanted.count)
    Swag.require(sound.sampleFrameCount() == wanted.count * 1024)
    Swag.require(sound.decoderConfig.count == 2 and
                 sound.decoderConfig[0] == 0x12 and
                 sound.decoderConfig[1] == 0x10)
    for index in wanted.count
    {
        let got = expect sound.packet(index)
        Swag.require(got.sourceOffset == wanted[index].sourceOffset)
        Swag.require(got.byteSize == wanted[index].byteSize)
        Swag.require(got.sampleFrameCount == wanted[index].sampleFrameCount)
    }
}

// A six-channel stream states its own configuration in every frame, and the reader turns that
// into the two bytes a codec expects.
#test
{
    let path  = audioGetTestFixturePath("aac-lc-5.1-48000.aac")
    var sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 6)
    Swag.require(sound.speakerChannelMask() == 0x3F)
    Swag.require(sound.decoderConfig.count == 2 and
                 sound.decoderConfig[0] == 0x11 and
                 sound.decoderConfig[1] == 0xB0)
}

// An incomplete trailing header or frame is ignored; all complete AAC packets remain indexed.
#test
{
    let sourcePath      = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let source          = expect File.readAllBytes(sourcePath)
    let reference       = expect SoundFile.load(sourcePath)
    let last            = expect reference.packet(reference.packetCount() - 1)
    let shortHeaderPath = audioTempPath("aac-short-tail", "aac")
    defer discard catch File.delete(shortHeaderPath)
    let shortFramePath = audioTempPath("aac-short-frame", "aac")
    defer discard catch File.delete(shortFramePath)

    var shortHeader = source
    shortHeader.add([0xFF_u8, 0xF1, 0x50, 0x80, 0, 0])
    expect File.writeAllBytes(shortHeaderPath, shortHeader.toSlice())
    let headerSound = expect SoundFile.load(shortHeaderPath.toString())
    Swag.require(headerSound.packetCount() == reference.packetCount())
    Swag.require(headerSound.sampleFrameCount() == reference.sampleFrameCount())

    var shortFrame = source
    shortFrame.resize(shortFrame.count - 1)
    expect File.writeAllBytes(shortFramePath, shortFrame.toSlice())
    let frameSound = expect SoundFile.load(shortFramePath.toString())
    Swag.require(frameSound.packetCount() == reference.packetCount() - 1)
    Swag.require(frameSound.sampleFrameCount() == reference.sampleFrameCount() - last.sampleFrameCount)
}

// The reader rejects ADTS packets with multiple raw data blocks, which the packet decoder cannot decode.
#test
{
    var bytes = expect File.readAllBytes(audioGetTestFixturePath("aac-lc-stereo-44100.aac"))
    bytes[6] = (bytes[6] & 0xFC) | 1
    let temporary = audioTempPath("aac-multiblock", "aac")
    defer discard catch File.delete(temporary)
    discard expect File.writeAllBytes(temporary, bytes.toSlice())

    requireError(try SoundFile.load(temporary), Errors.UnsupportedFormatError)
}

// The reader rejects frames that leave their channels to a program that no packet has.
#test
{
    var bytes = expect File.readAllBytes(audioGetTestFixturePath("aac-lc-stereo-44100.aac"))
    bytes[2] = bytes[2] & 0xFE
    bytes[3] = bytes[3] & 0x3F
    let temporary = audioTempPath("aac-channel-config", "aac")
    defer discard catch File.delete(temporary)
    discard expect File.writeAllBytes(temporary, bytes.toSlice())

    requireError(try SoundFile.load(temporary), Errors.InvalidFormatError)
}

// Long offline ranges deliver the serial PCM in order, including after a failed speculative batch.
#test
{
    const Config: [2] u8 = [0x12, 0x10]
    const PacketCount    = 560_u64
    const Damaged        = 530_u64
    let path    = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let fixture = expect aacTestPackets(path)
    var packets: Array!{SoundPacket}
    for _ in PacketCount
    {
        packets.add(fixture[10])
    }

    var sound = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, PacketCount * 1024, packets.toSlice(), Config)
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    var serial: Array!{s16}
    for
    {
        let chunk = expect voice.readBuffer()
        if not chunk.size
        {
            break
        }

        serial.add(cast([*] const s16, unwrap chunk.buffer)[until chunk.size / #sizeof(s16)])
    }

    Swag.require(serial.count == PacketCount * 2048)
    let expected  = serial.storage()
    let context   = Swag.getContext()
    var delivered = 0_u64
    expect sound.decodePcm16(func|expected, context, delivered = ref delivered|(samples: [..] const s16)->bool
    {
        Swag.require(Swag.getContext() == context)
        Swag.require(samples.count == 2048)
        let start = deref delivered * 2048
        Swag.require(Slice.equals(samples, expected[start until start + 2048]))
        deref delivered += 1
        return true
    })

    Swag.require(delivered == PacketCount)
    packets[Damaged].byteSize = 1
    let damaged = expect SoundFile.openPacketStream(path, .AacLc, 44_100, 2, PacketCount * 1024, packets.toSlice(), Config)
    delivered = 0
    expect damaged.decodePcm16(func|delivered = ref delivered|(_: [..] const s16)->bool
    {
        deref delivered += 1
        return deref delivered < Damaged - 1
    })
    Swag.require(delivered == Damaged - 1)

    delivered = 0
    var error: Swag.Error
    catch damaged.decodePcm16(func|expected, delivered = ref delivered|(samples: [..] const s16)->bool
    {
        let start = deref delivered * 2048
        Swag.require(Slice.equals(samples, expected[start until start + 2048]))
        deref delivered += 1
        return true
    }) into error
    Swag.require(error.value() is InvalidFormatError)
    Swag.require(delivered == Damaged)
}

// Eight channels come out in WAVE order, the back pair before the side one. Configuration 12 names the same
// channels as the 7 of the file, and a configuration with more channels than its packets fails.
#test
{
    const Frequencies: [8] f64 = [300, 400, 500, 60, 700, 800, 900, 1100]
    const Amplitudes:  [8] f64 = [0.1, 0.2, 0.3, 0.3, 0.1, 0.2, 0.3, 0.15]
    let source = expect SoundFile.load(audioGetTestFixturePath("aac-7.1-48000.aac"))
    Swag.require(source.numChannels() == 8 and source.speakerChannelMask() == 0x063F)
    Swag.require(source.decoderConfig.toSlice() == [0x11_u8, 0xB8])
    let samples = expect audioDecodeSoundPcm16(ref source)
    for channel in 8
    {
        // The encoder changed the levels by up to 11 percent, which a reference decoder shows too.
        audioRequireTone(samples.toSlice(), 2048, 8, channel, Frequencies[channel], Amplitudes[channel], 0.12)
    }

    let named = expect SoundFile.openPacketStream(source.path, .AacLc, 48_000, 8, source.sampleFrameCount(), source.packets.toSlice(), [0x11_u8, 0xE0])
    Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref named)).toSlice(), samples.toSlice()))

    let fewer = expect SoundFile.openPacketStream(source.path, .AacLc, 48_000, 7, source.sampleFrameCount(), source.packets.toSlice(), [0x11_u8, 0xD8])
    requireError(try audioDecodeSoundPcm16(ref fewer), Errors.UnsupportedFormatError)
}

// Samples of any size keep their sign, by lanes and one at a time. A damaged packet decodes to such samples.
#test
{
    using Core.Math
    const Samples:  [16] f32 = [0, 0.4, 0.5, 1.5, -0.4, -0.5, -1.5, 32766.4, 32766.5, 32767.6, -32767.5, -32768.6, 3e9, -3e9, Swag.F32.Inf, -Swag.F32.Inf]
    const Expected: [16] s16 = [0, 0, 1, 2, 0, -1, -2, 32766, 32767, 32767, -32768, -32768, 32767, -32768, 32767, -32768]
    for index in Samples.count
    {
        Swag.require(Aac.roundPcm16(Samples[index]) == Expected[index])
        let pair = Aac.packPcm16Pair(Simd.splat(Samples[index]), Simd.splat(-Samples[index]))
        Swag.require(pair[0] == Expected[index] and pair[6] == Expected[index])
        Swag.require(pair[1] == Aac.roundPcm16(-Samples[index]))
    }

    let undefined = Simd.splat(Swag.F32.NaN)
    Swag.require(Aac.roundPcm16(Swag.F32.NaN) == Swag.S16.Min and Aac.packPcm16Pair(undefined, undefined)[0] == Swag.S16.Min)
}

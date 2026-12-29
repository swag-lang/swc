using Core, Core.Errors

private struct DtsTestBits
{
    bytes:    Array!{u8}
    bitCount: u64
}

private impl DtsTestBits
{
    mtd add(value: u64, count: u32)
    {
        for index in count
        {
            if not (.bitCount & 7)
            {
                .bytes.add(0)
            }

            let source = count - 1 - index
            let target = cast(u32, (7 - (.bitCount & 7)))
            .bytes[.bitCount >> 3] |= cast(u8, (((value >> source) & 1) << target))
            .bitCount += 1
        }
    }
}

// Builds one mono, 256-frame Core packet whose first active high-frequency subband uses vector
// address 1. The payload is synthetic and contains no recording.
private func dtsVqPacket()->Array!{u8}
{
    var bits: DtsTestBits
    bits.add(0x7FFE8001, 32)
    bits.add(0, 1)       // Normal frame.
    bits.add(31, 5)      // No deficit samples.
    bits.add(0, 1)       // No CRC.
    bits.add(7, 7)       // Eight PCM blocks, or 256 sample frames.
    bits.add(31, 14)     // Fixed 32-byte packet.
    bits.add(0, 6)       // Mono.
    bits.add(13, 4)      // 48 kHz.
    bits.add(0, 5)       // 32 kbit/s rate index.
    bits.add(0, 5)       // Downmix, dynamic range, timestamp, auxiliary data, and HDCD.
    bits.add(0, 3)       // No extension-audio descriptor.
    bits.add(0, 1)       // No extension audio.
    bits.add(0, 1)       // Sync only at the end of the subsubframe.
    bits.add(0, 2)       // No LFE.
    bits.add(0, 1)       // No predictor history.
    bits.add(0, 1)       // Non-perfect synthesis filter.
    bits.add(0, 6)       // Encoder revision and copy history.
    bits.add(0, 3)       // 16-bit source PCM.
    bits.add(0, 1)       // No front sum/difference coding.
    bits.add(0, 1)       // No surround sum/difference coding.
    bits.add(0, 4)       // Dialog normalization and reserved bits.

    bits.add(0, 4)     // One subframe.
    bits.add(0, 3)     // One primary channel.
    bits.add(0, 5)     // Two active subbands.
    bits.add(0, 5)     // VQ begins at subband 1.
    bits.add(0, 3)     // No joint intensity.
    bits.add(0, 2)     // Transition selector.
    bits.add(6, 3)     // Direct seven-bit scale factors.
    bits.add(6, 3)     // Direct five-bit allocation indices.
    bits.add(1, 1)
    for _ in 1_u32 until 5
    {
        bits.add(3, 2)
    }

    for _ in 5_u32 until 10
    {
        bits.add(7, 3)
    }

    bits.add(0, 2)       // One subsubframe.
    bits.add(0, 3)       // No partial subsubframe.
    bits.add(0, 2)       // No prediction in either active subband.
    bits.add(0, 5)       // No scalar data in subband 0.
    bits.add(120, 7)     // High-frequency VQ scale.
    bits.add(1, 10)      // The first non-zero vector.
    bits.add(0xFFFF, 16)
    Swag.require(bits.bitCount <= 32 * 8)
    bits.bytes.resize(32)
    return bits.bytes
}

// Builds one mono Core packet with an impulse in its first scalar subband. A wide
// residual exercises dequantizer saturation. The ordinary packet uses predictor vector zero.
private func dtsScalarPacket(huffman = false, frameBytes = 32_u32, predictorHistory = false, wideResidual = 0_s32, dynamicRange = false)->Array!{u8}
{
    var bits: DtsTestBits
    bits.add(0x7FFE8001, 32)
    bits.add(0, 1)
    bits.add(31, 5)
    bits.add(0, 1)
    bits.add(7, 7)
    bits.add(frameBytes - 1, 14)
    bits.add(0, 6)
    bits.add(13, 4)
    bits.add(0, 5)     // Transmission rate.
    bits.add(0, 1)     // Reserved.
    bits.add(dynamicRange ? 1 : 0, 1)
    bits.add(0, 3)     // Timestamp, auxiliary data, HDCD.
    bits.add(0, 3)
    bits.add(0, 1)
    bits.add(0, 1)
    bits.add(0, 2)
    bits.add(predictorHistory ? 1 : 0, 1)
    bits.add(0, 1)
    bits.add(0, 6)
    bits.add(0, 3)
    bits.add(0, 1)
    bits.add(0, 1)
    bits.add(0, 4)

    bits.add(0, 4)     // One subframe.
    bits.add(0, 3)     // One primary channel.
    bits.add(0, 5)     // Two active subbands.
    bits.add(1, 5)     // Both subbands use scalar coding.
    bits.add(0, 3)     // No joint intensity.
    bits.add(0, 2)     // Transition selector.
    bits.add(6, 3)     // Direct seven-bit scale factors.
    bits.add(6, 3)     // Direct five-bit allocation indices.
    bits.add(huffman ? 0 : 1, 1)
    for _ in 1_u32 until 5
    {
        bits.add(3, 2)
    }

    for _ in 5_u32 until 10
    {
        bits.add(7, 3)
    }

    if huffman
    {
        bits.add(0, 2)
    }     // Use the Huffman codebook without a scale adjustment.

    bits.add(0, 2)     // One subsubframe.
    bits.add(0, 3)
    bits.add(not wideResidual ? 1 : 0, 1)
    bits.add(0, 1)
    if not wideResidual
    {
        bits.add(0, 12)     // Predictor vector zero.
    }

    bits.add(wideResidual ? 26 : huffman ? 1 : 8, 5)
    bits.add(0, 5)
    bits.add(wideResidual ? 124 : huffman ? 104 : 64, 7)
    if dynamicRange
    {
        bits.add(0xA7, 8)
    }

    if wideResidual
    {
        bits.add(cast #bit(u32, wideResidual) & 0x7F_FFFF, 23)
        for _ in 7
        {
            bits.add(0, 23)
        }
    }
    else if huffman
    {
        bits.add(0b10, 2)     // Symbol +1 in the three-level codebook.
        for _ in 7
        {
            bits.add(0, 1)
        }     // Symbol 0.
    }
    else
    {
        bits.add(1, 5)     // A directly coded impulse and seven zero residuals.
        for _ in 7
        {
            bits.add(0, 5)
        }
    }

    bits.add(0xFFFF, 16)
    let packetBytes = Math.max(frameBytes, 32)
    Swag.require(bits.bitCount <= packetBytes * 8)
    bits.bytes.resize(packetBytes)
    return bits.bytes
}

private func dtsToneRms(samples: [*] const s16, firstFrame, frameCount, channels, channel: u64)->f64
{
    var power: f64
    for frame in frameCount
    {
        let value = cast(f64, samples[(firstFrame + frame) * channels + channel])
        power += value * value
    }

    return Math.sqrt(power / cast(f64, frameCount))
}

private func dtsAssertNativeStream(fileName: string, packetBytes: u32)
{
    let path  = audioGetTestFixturePath(fileName)
    var sound = expect SoundFile.load(path.toString())

    Swag.require(sound.sampleEncoding() == .Dts)
    Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 6)
    Swag.require(sound.speakerChannelMask() == 0x3F)
    Swag.require(sound.packetCount() == 47 and sound.sampleFrameCount() == 47 * 512)
    let first = expect sound.packet(0)
    Swag.require(first.sourceOffset == 0 and first.byteSize == packetBytes and first.sampleFrameCount == 512)

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    let decoded = expect voice.readBuffer()

    // The streaming buffer targets 100 ms. Nine complete 512-frame core packets fit.
    Swag.require(decoded.size == 9 * 512 * 6 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap decoded.buffer)
    const Frequencies: [6] f64 = [300, 400, 500, 60, 700, 800]
    for channel in 6
    {
        let wanted = audioTonePower(samples, 2048, 2048, 6, channel, Frequencies[channel])
        let other  = audioTonePower(samples, 2048, 2048, 6, channel, Frequencies[(channel + 1) % 6])
        Swag.require(wanted > 8.0 * other)
    }

    // The frequency check above also passes a synthesis written on the 24-bit scale, where every
    // tone clips into a square wave. The level check pins the 16-bit output: the primary tones
    // decode near 8,500 RMS and the LFE tone near 6,090 RMS, as a reference decoder produces.
    for channel in 6
    {
        let rms = dtsToneRms(samples, 2048, 2048, 6, channel)
        if channel == 3
        {
            Swag.require(rms > 5_800.0 and rms < 6_400.0)
        }
        else
        {
            Swag.require(rms > 8_100.0 and rms < 8_900.0)
        }
    }
}

// Every basis vector exercises the mirrored output order and the transform's scale.
#test
{
    const Stride       = 2
    const PairedStride = 2 * Stride
    var bands:        [32 * Stride] f64
    var pairedBands:  [32 * PairedStride] f64
    var transformed:  [32] f64
    var pairedOutput: [32] Math.Simd.F64x2
    for band in 32
    {
        bands[band * Stride]                 = 1.0
        pairedBands[band * PairedStride]     = 1.0
        pairedBands[band * PairedStride + 1] = -2.0
        Dts.synthesisDct(bands, Stride, ref transformed)
        Dts.synthesisDct(pairedBands, PairedStride, ref pairedOutput)
        for output in 32
        {
            let angle    = Math.ConstF64.Pi * (cast(f64, band) + 0.5) * (cast(f64, output) + 0.5) / 32.0
            let expected = Math.cos(angle) * 0.25
            Swag.require(Math.abs(transformed[output] - expected) < 1e-12)
            Swag.require(Math.abs(pairedOutput[output][0] - expected) < 1e-12)
            Swag.require(Math.abs(pairedOutput[output][1] + 2.0 * expected) < 1e-12)
        }

        bands[band * Stride]                 = 0.0
        pairedBands[band * PairedStride]     = 0.0
        pairedBands[band * PairedStride + 1] = 0.0
    }
}

// A native DTS Core stream is indexed from its frame headers, decoded through the packet-codec
// registry, and exposed in WAVE FL,FR,FC,LFE,BL,BR speaker order.
#test
{
    dtsAssertNativeStream("dts-5.1-48000.dts", 2012)
}

// The same coded frames survive 14-bit big-endian transport packing without changing their
// public track shape or channel content.
#test
{
    dtsAssertNativeStream("dts-5.1-48000-14be.dts", 2300)
}

// DTS-HD access units retain a complete core before their extension substream. A core decoder
// consumes only that prefix and produces exactly the same PCM as the standalone core frame.
#test
{
    let source = expect File.readAllBytes(audioGetTestFixturePath("dts-5.1-48000.dts").toString())
    let info   = expect Dts.frameInfo(source.toSlice())

    var bytes: Array!{u8}
    bytes.add(source.toSlice()[0 until info.frameBytes])
    let extendedOffset = bytes.count
    bytes.add(source.toSlice()[0 until info.frameBytes])
    bytes.resize(bytes.count + 60)
    Memory.set(bytes.storage() + bytes.count - 60, 0xA5, 60)

    let path = audioTempPath("dts-extension", "bin")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    let corePackets:     [1] SoundPacket = [SoundPacket{0, cast(u32, info.frameBytes), info.frames}]
    let extendedPackets: [1] SoundPacket = [SoundPacket{extendedOffset, cast(u32, info.frameBytes) + 60, info.frames}]
    var config:          Array!{u8}
    let options                          = PacketStreamOptions{speakerMask: info.speakerMask}
    var core                             = expect SoundFile.openPacketStream(path, .Dts, info.sampleRate, info.channels, info.frames, corePackets, config.toSlice(), options)
    var extended                         = expect SoundFile.openPacketStream(path, .Dts, info.sampleRate, info.channels, info.frames, extendedPackets, config.toSlice(), options)

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let coreVoice = expect audioCreatePcm16Voice(ref core)
    defer coreVoice.destroy()
    let extendedVoice = expect audioCreatePcm16Voice(ref extended)
    defer extendedVoice.destroy()
    let coreDecoded     = expect coreVoice.readBuffer()
    let extendedDecoded = expect extendedVoice.readBuffer()

    Swag.require(coreDecoded.size == cast(u64, info.frames) * info.channels * #sizeof(s16))
    Swag.require(extendedDecoded.size == coreDecoded.size)
    Swag.require(Slice.equals(Swag.makeSlice(cast([*] const u8, unwrap coreDecoded.buffer), coreDecoded.size), Swag.makeSlice(cast([*] const u8, unwrap extendedDecoded.buffer), extendedDecoded.size)))
}

// The packet may carry extensions, but a truncated core header cannot borrow from them.
#test
{
    let bytes = dtsScalarPacket(frameBytes: 12)
    let info  = expect Dts.frameInfo(bytes.toSlice())
    let path  = audioTempPath("dts-truncated-core", "bin")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())

    let packets = [SoundPacket{0, cast(u32, bytes.count), info.frames}]
    let sound   = expect SoundFile.openPacketStream(path, .Dts, info.sampleRate, info.channels, info.frames, packets, [], {speakerMask: info.speakerMask})
    var error: Swag.Error
    catch sound.decodePcm16(func(_)
    {
        Swag.require(false)
        return false
    }) into error
    Swag.require(error.value() is InvalidFormatError)
}

// A high-frequency VQ address is consumed and its band omitted instead of making the otherwise
// valid packet unsupported.
#test
{
    let bytes = dtsVqPacket()
    let info  = expect Dts.frameInfo(bytes.toSlice())
    let path  = audioTempPath("dts-vq", "bin")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    let packets: [1] SoundPacket = [SoundPacket{0, cast(u32, bytes.count), info.frames}]
    var config:  Array!{u8}
    var sound = expect SoundFile.openPacketStream(path, .Dts, info.sampleRate, info.channels, info.frames, packets, config.toSlice(), {speakerMask: info.speakerMask})
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.size == cast(u64, info.frames) * #sizeof(s16))
}

// Both direct and Huffman-coded residuals feed ADPCM prediction and produce audible PCM.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for huffman in [false, true]
    {
        let bytes = dtsScalarPacket(huffman)
        let info  = expect Dts.frameInfo(bytes.toSlice())
        let path  = audioTempPath("dts-prediction", "bin")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, bytes.toSlice())

        let packets = [SoundPacket{0, cast(u32, bytes.count), info.frames}]
        let sound   = expect SoundFile.openPacketStream(path, .Dts, info.sampleRate, info.channels, info.frames, packets, [], {speakerMask: info.speakerMask})
        let voice   = expect audioCreatePcm16Voice(ref sound)
        defer voice.destroy()
        let decoded = expect voice.readBuffer()
        let samples = Swag.makeSlice(cast([*] const s16, unwrap decoded.buffer), decoded.size / #sizeof(s16))
        var nonZero: u64
        for sample in samples where sample
        {
            nonZero += 1
        }

        Swag.require(decoded.size == cast(u64, info.frames) * #sizeof(s16) and nonZero > 8)
    }
}

// Packet framing accepts both byte orders of the 14- and 16-bit representations and rejects a
// truncated header.
#test
{
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("dts-5.1-48000.dts").toString())
    let info  = expect Dts.frameInfo(bytes.toSlice())
    Swag.require(info.frameBytes == 2012 and info.frames == 512)

    var bigEndian: Array!{u8}
    bigEndian.add(bytes.toSlice()[0 until info.frameBytes])
    var index = 0_u64
    while index < bigEndian.count
    {
        let first = bigEndian[index]
        bigEndian[index]     = bigEndian[index + 1]
        bigEndian[index + 1] = first
        index += 2
    }

    let swapped = expect Dts.frameInfo(bigEndian.toSlice())
    Swag.require(swapped.frameBytes == info.frameBytes and swapped.speakerMask == info.speakerMask)

    let packedBytes = expect File.readAllBytes(audioGetTestFixturePath("dts-5.1-48000-14be.dts").toString())
    let packedInfo  = expect Dts.frameInfo(packedBytes.toSlice())
    Swag.require(packedInfo.frameBytes == 2300 and packedInfo.frames == info.frames)
    var littleEndian14: Array!{u8}
    littleEndian14.add(packedBytes.toSlice()[0 until packedInfo.frameBytes])
    index = 0
    while index < littleEndian14.count
    {
        let first = littleEndian14[index]
        littleEndian14[index]     = littleEndian14[index + 1]
        littleEndian14[index + 1] = first
        index += 2
    }

    let swapped14 = expect Dts.frameInfo(littleEndian14.toSlice())
    Swag.require(swapped14.frameBytes == packedInfo.frameBytes and swapped14.speakerMask == packedInfo.speakerMask)

    requireError(try Dts.frameInfo(bytes.toSlice()[0 until 8]))
}

private func dtsDecodePcm(path: string)->Array!{s16}
{
    let sound = expect SoundFile.load(path, preloadData: false)
    var result: #returntype
    expect sound.decodePcm16(func|ref result|(part)
    {
        result.add(part)
        return true
    })

    return result
}

// A two-tone 44.1 kHz Core stream pins stereo metadata, WAVE FL/FR order, and reference PCM.
#test
{
    const SampleRate = 44_100.0_f64
    const Channels   = 2_u64
    const Frames     = 22_528_u64
    let path   = audioGetTestFixturePath("dts-stereo-44100.dts")
    let source = expect File.readAllBytes(path.toString())
    let info   = expect Dts.frameInfo(source.toSlice())
    var sound  = expect SoundFile.load(path.toString(), preloadData: false)

    Swag.require(info.sampleRate == 44_100 and info.channels == Channels and info.speakerMask == 0x3)
    Swag.require(info.frames == 512 and sound.packetCount() == 44)
    Swag.require(sound.sampleEncoding() == .Dts)
    Swag.require(sound.sampleRateHz() == 44_100 and sound.numChannels() == Channels)
    Swag.require(sound.speakerChannelMask() == 0x3 and sound.sampleFrameCount() == Frames)
    let first = expect sound.packet(0)
    Swag.require(first.sourceOffset == 0 and first.byteSize == info.frameBytes and first.sampleFrameCount == 512)

    let decoded   = dtsDecodePcm(path.toString())
    let reference = expect File.readAllBytes(audioGetTestFixturePath("dts-stereo-44100.pcm").toString())
    Swag.require(decoded.count == Frames * Channels)
    Swag.require(reference.count == decoded.count * #sizeof(s16))
    let wanted = cast([*] const s16, reference.storage())
    for index in decoded.count
    {
        Swag.require(Math.abs(cast(s32, decoded[index]) - cast(s32, wanted[index])) <= 1)
    }

    // Analyze the center of the file so priming and end padding do not affect channel isolation.
    let samples    = decoded.storage()
    let leftTone   = audioTonePower(samples, 4_000, 8_192, Channels, 0, 440.0, SampleRate)
    let leftOther  = audioTonePower(samples, 4_000, 8_192, Channels, 0, 660.0, SampleRate)
    let rightTone  = audioTonePower(samples, 4_000, 8_192, Channels, 1, 660.0, SampleRate)
    let rightOther = audioTonePower(samples, 4_000, 8_192, Channels, 1, 440.0, SampleRate)
    Swag.require(leftTone > 1_000.0 * leftOther and rightTone > 1_000.0 * rightOther)
}

// A five-channel reduced-rate Core stream pins WAVE channel order and per-channel separation.
#test
{
    const SampleRate = 24_000.0_f64
    const Channels   = 5_u64
    const Frames     = 12_288_u64
    const Frequencies: [5] f64 = [311, 421, 523, 647, 809]
    let path   = audioGetTestFixturePath("dts-5.0-24000.dts")
    let source = expect File.readAllBytes(path.toString())
    let info   = expect Dts.frameInfo(source.toSlice())
    var sound  = expect SoundFile.load(path.toString(), preloadData: false)

    Swag.require(info.sampleRate == 24_000 and info.channels == Channels and info.speakerMask == 0x37)
    Swag.require(info.frames == 512 and sound.packetCount() == 24)
    Swag.require(sound.sampleEncoding() == .Dts)
    Swag.require(sound.sampleRateHz() == 24_000 and sound.numChannels() == Channels)
    Swag.require(sound.speakerChannelMask() == 0x37 and sound.sampleFrameCount() == Frames)
    let first = expect sound.packet(0)
    Swag.require(first.sourceOffset == 0 and first.byteSize == info.frameBytes and first.sampleFrameCount == 512)

    let decoded   = dtsDecodePcm(path.toString())
    let reference = expect File.readAllBytes(audioGetTestFixturePath("dts-5.0-24000.pcm").toString())
    Swag.require(decoded.count == Frames * Channels)
    Swag.require(reference.count == decoded.count * #sizeof(s16))
    let wanted = cast([*] const s16, reference.storage())
    var maximumDelta: s32
    for index in decoded.count
    {
        maximumDelta = Math.max(maximumDelta, Math.abs(cast(s32, decoded[index]) - cast(s32, wanted[index])))
    }

    Swag.require(maximumDelta <= 1)

    // Analyze the center after priming to verify the WAVE-order channel-to-tone mapping.
    let samples = decoded.storage()
    for channel in Channels
    {
        let wantedPower = audioTonePower(samples, 2_048, 8_192, Channels, channel, Frequencies[channel], SampleRate)
        var otherPower: f64
        for other in Channels where other != channel
        {
            otherPower = Math.max(otherPower, audioTonePower(samples, 2_048, 8_192, Channels, channel, Frequencies[other], SampleRate))
        }

        Swag.require(wantedPower > 1_000.0 * otherPower)
    }
}

// The history flag selects the preceding band's last four reconstructed samples.
#test
{
    let first = dtsScalarPacket()
    var decoded: [2] Array!{s16}
    for useHistory, index in [false, true]
    {
        let second = dtsScalarPacket(predictorHistory: useHistory)
        var packets: Array!{u8}
        packets.add(first.toSlice())
        packets.add(second.toSlice())
        let path = audioTempPath("dts-prediction-history", "dts")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, packets.toSlice())
        decoded[index] = dtsDecodePcm(path)
    }

    const PacketSamples = 256
    let reset     = decoded[0].toSlice()
    let continued = decoded[1].toSlice()
    Swag.require(reset.count == 2 * PacketSamples and continued.count == reset.count)
    Swag.require(Slice.equals(reset[until PacketSamples], continued[until PacketSamples]))
    Swag.require(not Slice.equals(reset[PacketSamples until], continued[PacketSamples until]))
}

// Each 23-bit impulse below exceeds the dequantizer's signed 24-bit range.
#test
{
    func decodeImpulse(residual: s32)->Array!{s16}
    {
        let packet = dtsScalarPacket(frameBytes: 64, wideResidual: residual)
        let path   = audioTempPath("dts-clip", "dts")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, packet.toSlice())
        return dtsDecodePcm(path)
    }

    for polarity in [1_s32, -1]
    {
        let first  = decodeImpulse(polarity * 250_000)
        let second = decodeImpulse(polarity * 320_000)
        Swag.require(first.count == 256 and second.count == first.count)
        Swag.require(Slice.equals(first.toSlice(), second.toSlice()))

        var nonZero: u64
        for sample in first.toSlice() where sample
        {
            nonZero += 1
        }

        Swag.require(nonZero > 8)
    }
}

// Advisory dynamic range metadata preserves the decoded subframe samples.
#test
{
    func decodeSubframe(dynamicRange: bool)->Array!{s16}
    {
        let packet = dtsScalarPacket(frameBytes: 96, dynamicRange: dynamicRange)
        let path   = audioTempPath("dts-dynamic-range", "dts")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, packet.toSlice())
        return dtsDecodePcm(path)
    }

    let ordinary = decodeSubframe(false)
    let withGain = decodeSubframe(true)
    Swag.require(ordinary.count == 256 and withGain.count == ordinary.count)
    Swag.require(Slice.equals(ordinary.toSlice(), withGain.toSlice()))
}

// Word order and transport packing preserve every decoded sample, including across packets.
#test
{
    let reference = dtsDecodePcm(audioGetTestFixturePath("dts-5.1-48000.dts").toString())
    Swag.require(reference.count == 47 * 512 * 6)

    for fileName in ["dts-5.1-48000.dts", "dts-5.1-48000-14be.dts"]
    {
        var bytes = expect File.readAllBytes(audioGetTestFixturePath(fileName).toString())
        Swag.require(not (bytes.count & 1))
        for word in bytes.count / 2
        {
            let index = 2 * word
            let first = bytes[index]
            bytes[index]     = bytes[index + 1]
            bytes[index + 1] = first
        }

        let path = audioTempPath("dts-little-endian", "dts")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, bytes.toSlice())

        let decoded = dtsDecodePcm(path)
        Swag.require(Slice.equals(decoded.toSlice(), reference.toSlice()))
    }
}

// A valid DTS header whose declared frame is one byte longer than the file is rejected on load.
#test
{
    let source = expect File.readAllBytes(audioGetTestFixturePath("dts-5.1-48000.dts").toString())
    let info   = expect Dts.frameInfo(source.toSlice())
    Swag.require(info.frameBytes > 1 and info.frameBytes <= source.count)

    var bytes: Array!{u8}
    bytes.add(source.toSlice()[until info.frameBytes - 1])
    let path = audioTempPath("dts-truncated-frame", "dts")
    defer discard catch File.delete(path.toString())
    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    requireError(try SoundFile.load(path.toString()), InvalidFormatError)
}

// The packed LFE filter preserves the scalar tap sum, clipping, and interleaved channel gaps.
#test
{
    func compareLfe!{Factor: u32, Taps: u32}(coefficients: [..] const f64)
    {
        const SampleCount = 3
        const Stride      = 2
        let history: [8 + SampleCount] f64 = [
            1_900_000.0, -7_040_000.0, 131_000.0, 4_700_000.0,
            -13_000_000.0, 25_700_000.0, 2_100_000.0, -37_000_000.0,
            -36_000_000.0, 30_000_000.0, 21_000_000.0]
        var result: [Factor * SampleCount * Stride] s16
        Dts.synthesisLfe!{Factor, Taps}(result[1 to], Stride, history, SampleCount)
        for sample in SampleCount
        {
            for phase in Factor / 2
            {
                var first, second: f64
                for tap in Taps
                {
                    let value = history[8 + sample - tap]
                    first  += coefficients[phase * Taps + tap] * value
                    second += coefficients[255 - phase * Taps - tap] * value
                }

                let firstSample  = cast(s16, Math.clamp(Math.round(first / 256.0), -32_768.0, 32_767.0))
                let secondSample = cast(s16, Math.clamp(Math.round(second / 256.0), -32_768.0, 32_767.0))
                let start        = (sample * Factor + phase) * Stride
                Swag.require(result[start] == 0 and result[start + 1] == firstSample)
                Swag.require(result[start + Factor] == 0 and result[start + Factor + 1] == secondSample)
            }
        }
    }

    compareLfe!{64, 8}(Dts.LfeFir64)
    compareLfe!{128, 4}(Dts.LfeFir128)
}

private func requireDtsReference(sound: *const SoundFile, fixture: string)
{
    let samples   = expect audioDecodeSoundPcm16(sound)
    let reference = expect File.readAllBytes(audioGetTestFixturePath(fixture))
    Swag.require(reference.count == samples.count * #sizeof(s16))
    let wanted = cast([*] const s16, reference.storage())
    for sample, index in samples
    {
        Swag.require(Math.abs(cast(s32, sample) - cast(s32, wanted[index])) <= 1)
    }
}

// A joint channel plays the upper bands of an earlier one with its own gains.
#test
{
    let sound = expect SoundFile.load(audioGetTestFixturePath("dts-joint-48000.dts"))
    Swag.require(sound.numChannels() == 2 and sound.packetCount() == 3)
    requireDtsReference(ref sound, "dts-joint-48000.pcm")
}

// DTS-ES: the XCh extension of the core frames adds the center surround channel, whose sound leaves the side
// pair. Damaged data leaves it silent, and the core as it is.
#test
{
    const Channels = 7
    let path  = audioGetTestFixturePath("dts-6.1-48000.dts")
    let sound = expect SoundFile.load(path)
    Swag.require(sound.numChannels() == Channels and sound.speakerChannelMask() == 0x070F)
    Swag.require(sound.packetCount() == 8 and sound.sampleFrameCount() == 8 * 512)
    requireDtsReference(ref sound, "dts-6.1-48000.pcm")

    // A container can count the channels of the core.
    let named = expect SoundFile.openPacketStream(path, .Dts, 48_000, 6, 8 * 512, sound.packets.toSlice(), [], {speakerMask: 0x3F})
    Swag.require(named.numChannels() == Channels and named.speakerChannelMask() == 0x070F)

    var bytes  = expect File.readAllBytes(path)
    let broken = audioTempPath("dts-surround", "dts")
    defer discard catch File.delete(broken)
    let first = expect sound.packet(0)
    let last  = expect sound.packet(7)
    Memory.clear(bytes.storage() + last.sourceOffset + 1024, 4)
    Swag.require(first.byteSize > 1024)
    expect File.writeAllBytes(broken, bytes.toSlice())
    let damaged = expect SoundFile.load(broken)
    let actual  = expect audioDecodeSoundPcm16(ref damaged)
    let samples = expect audioDecodeSoundPcm16(ref sound)
    const Changed = 7 * 512 * Channels
    Swag.require(Slice.equals(actual.toSlice()[until Changed], samples.toSlice()[until Changed]))
    for frame in 512
    {
        for channel in 4
        {
            Swag.require(actual[Changed + frame * Channels + channel] == samples[Changed + frame * Channels + channel])
        }
    }

    // The filter still holds the channel at the start of the frame. Nothing of it is left at the end.
    Swag.require(not actual[actual.count - Channels + 4])
}

// A `.dtshd` file holds the stream in one of its chunks, with extension substreams between the core frames.
#test
{
    let source = expect SoundFile.load(audioGetTestFixturePath("dts-stereo-44100.dts"))
    let coded  = expect File.readAllBytes(source.path)
    var stream: Array!{u8}
    for packet in source.packets
    {
        stream.add(coded.toSlice()[packet.sourceOffset until packet.sourceOffset + packet.byteSize])

        // Sizes of eight and sixteen bits, then of twelve and twenty.
        let isWide = packet.sourceOffset != 0
        let fields = isWide ? (1_u64 << 37) | (15_u64 << 25) | (23_u64 << 5) : (15_u64 << 29) | (23_u64 << 13)
        stream.add([0x64_u8, 0x58, 0x20, 0x25])
        for index in 6
        {
            stream.add(Math.byteAt(fields, 5 - index))
        }

        stream.resize(stream.count + 14)
    }

    let path = audioTempPath("dts-chunks", "dtshd")
    defer discard catch File.delete(path)
    for cut in [0_u64, 100]
    {
        var bytes: Array!{u8}
        bytes.add(cast([..] const u8, "DTSHDHDR"))
        bytes.add([0_u8, 0, 0, 0, 0, 0, 0, 4, 1, 2, 3, 4])
        bytes.add(cast([..] const u8, "STRMDATA"))
        bytes.add([0_u8, 0, 0, 0, 0, Math.byteAt(stream.count, 2), Math.byteAt(stream.count, 1), Math.byteAt(stream.count, 0)])
        bytes.add(stream.toSlice()[until stream.count - cut])
        if not cut
        {
            bytes.add(cast([..] const u8, "BLACKOUT"))
            bytes.add([0_u8, 0, 0, 0, 0, 0, 0, 1, 7])
        }

        expect File.writeAllBytes(path, bytes.toSlice())
        let sound = expect SoundFile.load(path)
        Swag.require(sound.isIncomplete() == (cut != 0))
        Swag.require(sound.packetCount() == source.packetCount() - (cut ? 1 : 0))
        let samples = expect audioDecodeSoundPcm16(ref sound)
        let wanted  = expect audioDecodeSoundPcm16(ref source)
        Swag.require(Slice.equals(samples.toSlice(), wanted.toSlice()[until samples.count]))
    }

    // Only extension substreams, which say nothing of their sound.
    expect File.writeAllBytes(path, stream.toSlice()[(expect source.packet(0)).byteSize until])
    requireError(try SoundFile.load(path), InvalidFormatError)
}

private func requireLosslessReference(sound: *const SoundFile, fixture: string, skipped: u32)
{
    let samples   = expect audioDecodeSoundPcm16(sound)
    let reference = expect File.readAllBytes(audioGetTestFixturePath(fixture))
    let wanted    = cast([*] const s16, reference.storage())[until reference.count / #sizeof(s16)]
    let first     = cast(u64, skipped) * sound.numChannels()
    Swag.require(samples.count == wanted.count)
    Swag.require(Slice.equals(samples.toSlice()[first until], wanted[first until]))
}

// The lossless sound of DTS-HD is exact: alone, over a core, at twice its rate, and with channels mixed into others.
#test
{
    struct Case
    {
        name:       string
        channels:   u32
        sampleRate: u32
        mask:       u32
        frames:     u32     // Of one packet.
        skipped:    u32     // Sample frames that the reference does not have.
    }

    const Cases: [5] Case = [
        {"dts-hd-5.1-48000",     6, 48_000, 0x003F, 512,  0},
        {"dts-hd-7.1-48000",     8, 48_000, 0x063F, 512,  512},
        {"dts-hd-stereo-96000",  2, 96_000, 0x0003, 1024, 0},
        {"dts-hd-stereo-192000", 2, 96_000, 0x0003, 1024, 0},
        {"dts-hd-smooth-48000",  2, 48_000, 0x0003, 512,  0}]
    for ref item in Cases
    {
        let sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.dts", item.name)))
        Swag.require(sound.numChannels() == item.channels and sound.sampleRateHz() == item.sampleRate)
        Swag.require(sound.speakerChannelMask() == item.mask)
        Swag.require(sound.sampleFrameCount() == cast(u64, sound.packetCount()) * item.frames)
        requireLosslessReference(ref sound, Format.toString("%.pcm", item.name), item.skipped)
    }
}

// A container describes the core. The packets have more channels, or a higher rate.
#test
{
    let whole = expect SoundFile.load(audioGetTestFixturePath("dts-hd-7.1-48000.dts"))
    let named = expect SoundFile.openPacketStream(whole.path, .Dts, 48_000, 6, 3 * 512, whole.packets.toSlice(), [], {speakerMask: 0x3F})
    Swag.require(named.numChannels() == 8 and named.speakerChannelMask() == 0x063F)
    requireLosslessReference(ref named, "dts-hd-7.1-48000.pcm", 512)

    let fast = expect SoundFile.load(audioGetTestFixturePath("dts-hd-stereo-96000.dts"))
    var packets: Array!{SoundPacket}
    for packet in fast.packets
    {
        packets.add({packet.sourceOffset, packet.byteSize, 512})
    }

    let doubled = expect SoundFile.openPacketStream(fast.path, .Dts, 48_000, 2, 3 * 512, packets.toSlice(), [], {})
    Swag.require(doubled.sampleRateHz() == 96_000 and doubled.sampleFrameCount() == 3 * 1024)
    requireLosslessReference(ref doubled, "dts-hd-stereo-96000.pcm", 0)
}

// Matroska and MP4 files give the whole access units, whatever they say of the channels and the rate.
#test
{
    struct Case
    {
        file:      string
        reference: string
        skipped:   u32
    }

    const Cases: [5] Case = [
        {"dts-hd-7.1-48000.mka",     "dts-hd-7.1-48000.pcm",     512},
        {"dts-hd-7.1-48000.m4a",     "dts-hd-7.1-48000.pcm",     512},
        {"dts-hd-stereo-96000.mka",  "dts-hd-stereo-96000.pcm",  0},
        {"dts-hd-stereo-96000.m4a",  "dts-hd-stereo-96000.pcm",  0},
        {"dts-hd-stereo-192000.mka", "dts-hd-stereo-192000.pcm", 0}]
    for ref item in Cases
    {
        let sound = expect SoundFile.load(audioGetTestFixturePath(item.file))
        requireLosslessReference(ref sound, item.reference, item.skipped)
    }
}

// Damage to a lossless frame leaves the core of its access unit, and silence where there is no core.
#test
{
    let whole = expect SoundFile.load(audioGetTestFixturePath("dts-hd-7.1-48000.dts"))
    var bytes = expect File.readAllBytes(whole.path)
    let path  = audioTempPath("dts-hd-damage", "dts")
    defer discard catch File.delete(path)
    let last = expect whole.packet(2)
    let at   = last.sourceOffset + last.byteSize - 1000
    bytes[at] ^= 0x55
    expect File.writeAllBytes(path, bytes.toSlice())
    let sound   = expect SoundFile.load(path)
    let samples = expect audioDecodeSoundPcm16(ref sound)
    let wanted  = expect audioDecodeSoundPcm16(ref whole)
    const Kept = 2 * 512 * 8
    Swag.require(samples.count == wanted.count and Slice.equals(samples.toSlice()[until Kept], wanted.toSlice()[until Kept]))
    var isHeard: bool
    for frame in 512
    {
        let row = samples.toSlice()[Kept + frame * 8 until Kept + frame * 8 + 8]
        isHeard = isHeard or row[0] != 0
        Swag.require(not row[4] and not row[5])
    }

    Swag.require(isHeard)
}

// A substream is part of the frame before it when it completes a core, and a frame of its own without one.
#test
{
    for name in ["dts-hd-stereo-96000.dts", "dts-hd-stereo-192000.dts"]
    {
        let bytes  = expect File.readAllBytes(audioGetTestFixturePath(name))
        let isCore = bytes[0] == 0x7F
        let first  = expect elementaryFrame(.Dts, bytes.toSlice())
        if isCore
        {
            Swag.require(first.sampleRate == 48_000 and first.sampleFrames == 512)
            let second = expect elementaryFrame(.Dts, bytes.toSlice()[first.byteSize until])
            Swag.require(second.isExtension and second.sampleFrames == 0 and second.byteSize != 0)
        }
        else
        {
            Swag.require(not first.isExtension and first.sampleFrames == 1024)
            Swag.require(first.sampleRate == 96_000 and first.channels == 2 and first.speakerMask == 3)
        }
    }
}

// The lossy extensions of a core add channels, finer samples, and the bands above the ones of the core.
#test
{
    struct Case
    {
        name:       string
        channels:   u32
        sampleRate: u32
        mask:       u32
        frames:     u64
    }

    const Cases: [3] Case = [
        {"dts-hd-hra-7.1-48000",    8, 48_000, 0x063F, 3 * 512},
        {"dts-hd-hra-stereo-96000", 2, 96_000, 0x0003, 3 * 1024},
        {"dts-96-24-stereo-96000",  2, 96_000, 0x0003, 3 * 1024}]
    for ref item in Cases
    {
        let sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.dts", item.name)))
        Swag.require(sound.numChannels() == item.channels and sound.sampleRateHz() == item.sampleRate)
        Swag.require(sound.speakerChannelMask() == item.mask and sound.sampleFrameCount() == item.frames)
        let samples   = expect audioDecodeSoundPcm16(ref sound)
        let reference = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("%.pcm", item.name)))
        let wanted    = cast([*] const s16, reference.storage())[until reference.count / #sizeof(s16)]
        Swag.require(samples.count == wanted.count)
        for sample, index in samples
        {
            Swag.require(Math.abs(cast(s32, sample) - wanted[index]) <= 2)
        }
    }
}

// A damaged extension leaves the sound of the core, at the rate and the channels of the stream.
#test
{
    for name in ["dts-hd-hra-7.1-48000", "dts-hd-hra-stereo-96000"]
    {
        let whole = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.dts", name)))
        var bytes = expect File.readAllBytes(whole.path)
        let path  = audioTempPath("dts-hra-damage", "dts")
        defer discard catch File.delete(path)
        let last = expect whole.packet(2)
        let core = expect elementaryFrame(.Dts, bytes.toSlice()[last.sourceOffset until])
        let from = last.sourceOffset + core.byteSize + 100
        for at in from until last.sourceOffset + last.byteSize
        {
            bytes[at] = 0
        }

        expect File.writeAllBytes(path, bytes.toSlice())
        let sound   = expect SoundFile.load(path)
        let samples = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(sound.numChannels() == whole.numChannels() and sound.sampleRateHz() == whole.sampleRateHz())
        let kept = samples.count / 3 * 2
        Swag.require(Slice.equals(samples.toSlice()[until kept], (expect audioDecodeSoundPcm16(ref whole)).toSlice()[until kept]))
        var isHeard: bool
        for sample in samples.toSlice()[kept until]
        {
            isHeard = isHeard or sample != 0
        }

        Swag.require(isHeard)
    }
}

// The low bit-rate coder has no decoder, and says so when the sound opens.
#test
{
    const Substream: [60] u8 = [
        0x64, 0x58, 0x20, 0x25, 0x00, 0x20, 0x36, 0x00, 0x07, 0x79, 0x80, 0x80, 0x80, 0x00, 0x7C, 0x12,
        0x05, 0xF0, 0x07, 0xC0, 0x00, 0x81, 0x00, 0x3E, 0x00, 0x00, 0x5A, 0x73, 0x0A, 0x80, 0x19, 0x21,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    let path = audioTempPath("dts-express", "dts")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, Substream)
    requireError(try SoundFile.load(path), UnsupportedFormatError)
}

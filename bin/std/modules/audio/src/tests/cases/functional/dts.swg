#global if #command == Swag.CompilerCommand.Test

using Core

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
    for 1_u32 until 5
    {
        bits.add(3, 2)
    }

    for 5_u32 until 10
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
    for 1_u32 until 5
    {
        bits.add(3, 2)
    }

    for 5_u32 until 10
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
        for 7
        {
            bits.add(0, 23)
        }
    }
    else if huffman
    {
        bits.add(0b10, 2)     // Symbol +1 in the three-level codebook.
        for 7
        {
            bits.add(0, 1)
        }     // Symbol 0.
    }
    else
    {
        bits.add(1, 5)     // A directly coded impulse and seven zero residuals.
        for 7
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

private func dtsTonePower(samples: [*] const s16, firstFrame, frameCount, channels, channel: u64, frequency: f64)->f64
{
    var real, imaginary: f64
    for frame in frameCount
    {
        let angle = 2.0 * Math.ConstF64.Pi * frequency * cast(f64, frame) / 48_000.0
        let value = cast(f64, samples[(firstFrame + frame) * channels + channel])
        real      += value * Math.cos(angle)
        imaginary -= value * Math.sin(angle)
    }

    return real * real + imaginary * imaginary
}

private func dtsTonePowerAtRate(samples: [*] const s16, firstFrame, frameCount, channels, channel: u64, frequency, sampleRate: f64)->f64
{
    var real, imaginary: f64
    for frame in frameCount
    {
        let angle = 2.0 * Math.ConstF64.Pi * frequency * cast(f64, frame) / sampleRate
        let value = cast(f64, samples[(firstFrame + frame) * channels + channel])
        real      += value * Math.cos(angle)
        imaginary -= value * Math.sin(angle)
    }

    return real * real + imaginary * imaginary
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
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    let decoded = expect voice.readBuffer()

    // The streaming buffer targets 100 ms. Nine complete 512-frame core packets fit.
    Swag.require(decoded.size == 9 * 512 * 6 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap decoded.buffer)
    const Frequencies: [6] f64 = [300, 400, 500, 60, 700, 800]
    for channel in 6
    {
        let wanted = dtsTonePower(samples, 2048, 2048, 6, channel, Frequencies[channel])
        let other  = dtsTonePower(samples, 2048, 2048, 6, channel, Frequencies[(channel + 1) % 6])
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
    const Stride = 2
    var bands:        [32 * Stride] f64
    var pairedBands:  [32 * Stride] Math.Simd.F64x2
    var transformed:  [32] f64
    var pairedOutput: [32] Math.Simd.F64x2
    for band in 32
    {
        bands[band * Stride]       = 1.0
        pairedBands[band * Stride] = cast(Math.Simd.F64x2, [1.0_f64, -2.0])
        Dts.synthesisDct(cast([*] const f64, ref bands[0]), Stride, ref transformed)
        Dts.synthesisDct(cast([*] const Math.Simd.F64x2, ref pairedBands[0]), Stride, ref pairedOutput)
        for output in 32
        {
            let angle    = Math.ConstF64.Pi * (cast(f64, band) + 0.5) * (cast(f64, output) + 0.5) / 32.0
            let expected = Math.cos(angle) * 0.25
            Swag.require(Math.abs(transformed[output] - expected) < 1e-12)
            Swag.require(Math.abs(pairedOutput[output][0] - expected) < 1e-12)
            Swag.require(Math.abs(pairedOutput[output][1] + 2.0 * expected) < 1e-12)
        }

        bands[band * Stride]       = 0.0
        pairedBands[band * Stride] = Math.Simd.splat(0.0_f64)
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

    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("audio-dts-extension-%.bin", Guid64.random()).toString())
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
    let coreVoice = expect Voice.create(ref core)
    defer coreVoice.destroy()
    let extendedVoice = expect Voice.create(ref extended)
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
    let path  = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                             Format.toString("audio-dts-truncated-core-%.bin", Guid64.random()).toString())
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
    let path  = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("audio-dts-vq-%.bin", Guid64.random()).toString())
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    let packets: [1] SoundPacket = [SoundPacket{0, cast(u32, bytes.count), info.frames}]
    var config:  Array!{u8}
    var sound = expect SoundFile.openPacketStream(path, .Dts, info.sampleRate, info.channels, info.frames, packets, config.toSlice(), {speakerMask: info.speakerMask})
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect Voice.create(ref sound)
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
        let path  = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("audio-dts-prediction-%.bin", Guid64.random()).toString())
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, bytes.toSlice())

        let packets = [SoundPacket{0, cast(u32, bytes.count), info.frames}]
        let sound   = expect SoundFile.openPacketStream(path, .Dts, info.sampleRate, info.channels, info.frames, packets, [], {speakerMask: info.speakerMask})
        let voice   = expect Voice.create(ref sound)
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

    var errOutcome: Swag.Error
    discard catch Dts.frameInfo(bytes.toSlice()[0 until 8]) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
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
    let leftTone   = dtsTonePowerAtRate(samples, 4_000, 8_192, Channels, 0, 440.0, SampleRate)
    let leftOther  = dtsTonePowerAtRate(samples, 4_000, 8_192, Channels, 0, 660.0, SampleRate)
    let rightTone  = dtsTonePowerAtRate(samples, 4_000, 8_192, Channels, 1, 660.0, SampleRate)
    let rightOther = dtsTonePowerAtRate(samples, 4_000, 8_192, Channels, 1, 440.0, SampleRate)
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
        let wantedPower = dtsTonePowerAtRate(samples, 2_048, 8_192, Channels, channel, Frequencies[channel], SampleRate)
        var otherPower: f64
        for other in Channels where other != channel
        {
            otherPower = Math.max(otherPower, dtsTonePowerAtRate(samples, 2_048, 8_192, Channels, channel, Frequencies[other], SampleRate))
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
        let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                                Format.toString("audio-dts-prediction-history-%.dts", Guid64.random()).toString())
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
        let path   = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                                  Format.toString("audio-dts-clip-%.dts", Guid64.random()).toString())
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
        let path   = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                                  Format.toString("audio-dts-dynamic-range-%.dts", Guid64.random()).toString())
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

        let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                                Format.toString("audio-dts-little-endian-%.dts", Guid64.random()).toString())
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
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                            Format.toString("audio-dts-truncated-frame-%.dts", Guid64.random()).toString())
    defer discard catch File.delete(path.toString())
    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    var error: Swag.Error
    discard catch SoundFile.load(path.toString()) into error
    Swag.require(error.value() is InvalidFormatError)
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
        Dts.synthesisLfe!{Factor, Taps}(ref result[1], Stride, ref history[0], SampleCount)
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

#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors

// Decodes a sound to interleaved PCM16 through the device-independent path.
private func adpcmDecodeAll(sound: *const SoundFile)->Array!{s16} fail
{
    var result: #returntype
    try sound.decodePcm16(func|result = ref result|(samples: [..] const s16)->bool
    {
        result.add(samples)
        return true
    })

    return result
}

// ADPCM is integer arithmetic with no rounding freedom, so the only acceptable result is the
// exact stream FFmpeg decodes from the same file, block padding included.
private func adpcmAssertExact(name: string, encoding: SoundFileEncoding, sampleRate, channels: u32, blockFrames: u32)
{
    let path  = audioGetTestFixturePath(Format.toString("%.wav", name).toString())
    var sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleEncoding() == encoding)
    Swag.require(sound.sampleRateHz() == sampleRate and sound.numChannels() == channels)
    Swag.require(sound.isPacketStream() and not sound.isDataPreloaded())
    Swag.require((expect sound.packet(0)).byteSize == 1024 and (expect sound.packet(0)).sampleFrameCount == blockFrames)

    let decoded = expect adpcmDecodeAll(ref sound)
    let wanted  = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("%.pcm", name).toString()).toString())
    Swag.require(decoded.count == sound.sampleFrameCount() * channels)
    Swag.require(decoded.count * #sizeof(s16) == wanted.count)

    let wantedAt   = cast([*] const s16, wanted.storage())
    var mismatches = 0_u64
    for index in decoded.count where decoded[index] != wantedAt[index]
    {
        mismatches += 1
    }

    if mismatches
    {
        Swag.print("adpcm ", name, ": ", mismatches, " of ", decoded.count, " samples differ\n")
    }

    Swag.require(mismatches == 0)
}

// Microsoft ADPCM, stereo: every byte carries one nibble for each channel.
#test
{
    adpcmAssertExact("adpcm-ms-stereo-22050", .AdpcmMs, 22_050, 2, 1012)
}

// Microsoft ADPCM, mono: every byte carries two consecutive samples.
#test
{
    adpcmAssertExact("adpcm-ms-mono-8000", .AdpcmMs, 8_000, 1, 2036)
}

// IMA ADPCM, stereo: nibbles come in four-byte groups that alternate between the channels.
#test
{
    adpcmAssertExact("adpcm-ima-stereo-44100", .AdpcmIma, 44_100, 2, 1017)
}

// IMA ADPCM, mono.
#test
{
    adpcmAssertExact("adpcm-ima-mono-11025", .AdpcmIma, 11_025, 1, 2041)
}

// Custom 8.8 coefficients and full-scale negative seeds can overflow an s32 predictor sum.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp),
                            Format.toString("audio-adpcm-predictor-%.wav", Guid64.random()).toString())
    defer discard catch File.delete(path.toString())

    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "RIFF"))
    writer.writeLittleEndian(54_u32)     // File size minus the RIFF marker and size.
    writer.writeBytes(cast([..] const u8, "WAVEfmt "))
    writer.writeLittleEndian(26_u32)
    writer.writeLittleEndian(2_u16)     // Microsoft ADPCM.
    writer.writeLittleEndian(1_u16)     // Mono.
    writer.writeLittleEndian(8_000_u32)
    writer.writeLittleEndian(16_000_u32)
    writer.writeLittleEndian(8_u16)     // Block alignment.
    writer.writeLittleEndian(4_u16)     // Bits per sample.
    writer.writeLittleEndian(8_u16)     // Extension bytes.
    writer.writeLittleEndian(4_u16)     // Samples per block.
    writer.writeLittleEndian(1_u16)     // One custom predictor.
    writer.writeLittleEndian(-32_768_s16)
    writer.writeLittleEndian(-32_768_s16)
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(0_u8)     // Predictor index.
    writer.writeLittleEndian(16_s16)
    writer.writeLittleEndian(-32_768_s16)     // Previous sample.
    writer.writeLittleEndian(-32_768_s16)     // Older sample.
    writer.writeLittleEndian(0_u8)            // First decoded nibble is zero.
    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    var sound   = expect SoundFile.load(path.toString())
    let decoded = expect adpcmDecodeAll(ref sound)
    Swag.require(decoded.count == 4)
    Swag.require(decoded[2] == Swag.S16.Max)
}

// A WAVE ADPCM fmt chunk cannot declare bytes beyond its chunk payload.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp),
                            Format.toString("audio-adpcm-truncated-coefficients-%.wav", Guid64.random()).toString())
    defer discard catch File.delete(path.toString())

    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "RIFF"))
    writer.writeLittleEndian(50_u32)     // File size minus the RIFF marker and size.
    writer.writeBytes(cast([..] const u8, "WAVEfmt "))
    writer.writeLittleEndian(22_u32)     // Stops before the declared predictor coefficients.
    writer.writeLittleEndian(2_u16)      // Microsoft ADPCM.
    writer.writeLittleEndian(1_u16)      // Mono.
    writer.writeLittleEndian(8_000_u32)
    writer.writeLittleEndian(16_000_u32)
    writer.writeLittleEndian(8_u16)     // Block alignment.
    writer.writeLittleEndian(4_u16)     // Bits per sample.
    writer.writeLittleEndian(8_u16)     // Extension bytes claim eight, but only four follow.
    writer.writeLittleEndian(4_u16)     // Samples per block.
    writer.writeLittleEndian(1_u16)     // One custom predictor.
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(0_u8)
    writer.writeLittleEndian(16_s16)
    writer.writeLittleEndian(-32_768_s16)
    writer.writeLittleEndian(-32_768_s16)
    writer.writeLittleEndian(0_u8)
    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    var errOutcome: Swag.Error
    discard catch SoundFile.load(path.toString()) into errOutcome
    Swag.require(errOutcome.value() is Errors.InvalidFormatError)
}

// A voice seeks to the block holding the target frame and discards the frames before it, so the
// samples heard after a seek are the same ones a decode from the start reaches.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var sound  = expect SoundFile.load(audioGetTestFixturePath("adpcm-ms-stereo-22050.wav").toString())
    let wanted = expect adpcmDecodeAll(ref sound)
    let voice  = expect Voice.create(ref sound)
    defer voice.destroy()

    const Target = 1500_u64
    expect voice.seekSampleFrame(Target)
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.buffer != null and decoded.size >= 512 * 2 * #sizeof(s16))
    let samples = cast([*] const s16, decoded.buffer)
    for index in 512 * 2
    {
        Swag.require(samples[index] == wanted[Target * 2 + index])
    }
}

// A `fmt ` chunk that declares ADPCM without a block alignment cannot be indexed.
#test
{
    var errOutcome: Swag.Error
    discard catch SoundFile.load(audioGetTestFixturePath("malformed-adpcm.wav")) into errOutcome
    let err = errOutcome.value()
    Swag.require((err is Errors.InvalidFormatError))
}

// IMA ADPCM step indices must address the decoder's step table; packet decoding checks this lazily.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp),
                            Format.toString("audio-adpcm-step-index-%.wav", Guid64.random()).toString())
    defer discard catch File.delete(path.toString())

    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "RIFF"))
    writer.writeLittleEndian(48_u32)     // File size minus the RIFF marker and size.
    writer.writeBytes(cast([..] const u8, "WAVEfmt "))
    writer.writeLittleEndian(20_u32)
    writer.writeLittleEndian(0x11_u16)     // IMA ADPCM.
    writer.writeLittleEndian(1_u16)        // Mono.
    writer.writeLittleEndian(8_000_u32)
    writer.writeLittleEndian(7_111_u32)
    writer.writeLittleEndian(8_u16)     // Block alignment.
    writer.writeLittleEndian(4_u16)     // Bits per sample.
    writer.writeLittleEndian(2_u16)     // Extension bytes.
    writer.writeLittleEndian(9_u16)     // Samples per block.
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(0_s16)     // Predictor seed.
    writer.writeLittleEndian(89_u8)     // Outside the valid IMA step-index range 0-88.
    writer.writeLittleEndian(0_u8)      // Reserved byte.
    for 4
    {
        writer.writeLittleEndian(0_u8)
    }

    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    var sound = expect SoundFile.load(path.toString())
    Swag.require(sound.isPacketStream() and sound.sampleFrameCount() == 9)

    var errOutcome: Swag.Error
    discard catch adpcmDecodeAll(ref sound) into errOutcome
    Swag.require(errOutcome.value() is Errors.InvalidFormatError)
}

// A shortened mono IMA block still carries both samples in each remaining payload byte.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp),
                            Format.toString("audio-adpcm-partial-mono-%.wav", Guid64.random()).toString())
    defer discard catch File.delete(path.toString())

    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "RIFF"))
    writer.writeLittleEndian(46_u32)     // File size minus the RIFF marker and size.
    writer.writeBytes(cast([..] const u8, "WAVEfmt "))
    writer.writeLittleEndian(20_u32)
    writer.writeLittleEndian(0x11_u16)     // IMA ADPCM.
    writer.writeLittleEndian(1_u16)        // Mono.
    writer.writeLittleEndian(8_000_u32)
    writer.writeLittleEndian(4_000_u32)
    writer.writeLittleEndian(5_u16)     // Four-byte header and one payload byte.
    writer.writeLittleEndian(4_u16)     // Four bits per sample.
    writer.writeLittleEndian(2_u16)     // Extension bytes.
    writer.writeLittleEndian(3_u16)     // One seed sample and two nibble samples.
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(5_u32)
    writer.writeLittleEndian(0_s16)       // Seed predictor.
    writer.writeLittleEndian(0_u8)        // Initial step index.
    writer.writeLittleEndian(0_u8)        // Reserved byte.
    writer.writeLittleEndian(0x21_u8)     // Low nibble decodes to 1, high nibble to 4.
    writer.writeLittleEndian(0_u8)        // RIFF padding for the odd-sized data chunk.
    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    var sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleFrameCount() == 3)

    let decoded = expect adpcmDecodeAll(ref sound)
    Swag.require(decoded.count == 3)
    Swag.require(decoded[0] == 0 and decoded[1] == 1 and decoded[2] == 4)
}

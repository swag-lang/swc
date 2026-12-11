#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors

// Decodes a sound to interleaved PCM16 through the device-independent path.
private func vorbisDecodeAll(sound: *const SoundFile)->Array!{s16} fail
{
    var result: #returntype
    try sound.decodePcm16(func|result = ref result|(samples: [..] const s16)->bool
    {
        result.add(samples)
        return true
    })

    return result
}

// Compares a decode against libvorbis's, the reference implementation of the format. Two correct
// decoders differ in the last bit of their floating-point paths, while a defect produces a burst,
// so the measure is the root mean square of the difference across the whole stream, against the
// full scale, with a threshold a few last bits wide.
private func vorbisAssertCloseTo(name: string, sampleRate, channels: u32)
{
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.ogg", name).toString()).toString())
    Swag.require(sound.sampleEncoding() == .Vorbis)
    Swag.require(sound.sampleRateHz() == sampleRate and sound.numChannels() == channels)
    Swag.require(sound.isPacketStream() and not sound.isDataPreloaded())

    let decoded = expect vorbisDecodeAll(ref sound)
    let wanted  = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("%.pcm", name).toString()).toString())
    Swag.require(decoded.count == sound.sampleFrameCount() * channels)
    Swag.require(decoded.count * #sizeof(s16) == wanted.count)

    let wantedAt = cast([*] const s16, wanted.storage())
    var energy   = 0.0_f64
    var worst    = 0.0_f64
    for index in decoded.count
    {
        let difference = cast(f64, decoded[index]) - cast(f64, wantedAt[index])
        energy += difference * difference
        worst  = Math.max(worst, Math.abs(difference))
    }

    let rms = Math.sqrt(energy / cast(f64, decoded.count)) / 32768.0_f64
    if rms > 0.0001_f64
    {
        Swag.print("vorbis ", name, ": rms ", rms, " over ", decoded.count, " samples, worst ", worst, "\n")
    }

    Swag.require(rms <= 0.0001_f64)
}

// Stereo tones at 44.1 kHz: floor 1, residue 2 with coupling, and long blocks throughout.
#test
{
    vorbisAssertCloseTo("vorbis-stereo-44100", 44_100, 2)
}

// Six distinct speaker tones verify Vorbis-to-WAVE channel placement across a 5.1 stream.
#test
{
    var sound = expect SoundFile.load(audioGetTestFixturePath("vorbis-5.1-48000.ogg").toString())
    Swag.require(sound.numChannels() == 6 and sound.speakerChannelMask() == 0x003F)
    vorbisAssertCloseTo("vorbis-5.1-48000", 48_000, 6)
}

// Five distinct tones check FL, FC, FR, BL, BR Vorbis order against WAVE FL, FR, FC, BL, BR.
#test
{
    const Name = "vorbis-5ch-remap-48000"
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.ogg", Name).toString()))
    Swag.require(sound.numChannels() == 5 and sound.speakerChannelMask() == 0x0037)
    Swag.require(sound.sampleFrameCount() == 16_003)
    vorbisAssertCloseTo(Name, 48_000, 5)
}

// Four distinct tones validate the dedicated Vorbis quad interleave and WAVE speaker order.
#test
{
    const Name = "vorbis-quad-48000"
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.ogg", Name).toString()))
    Swag.require(sound.numChannels() == 4 and sound.speakerChannelMask() == 0x0033)
    Swag.require(sound.sampleFrameCount() == 16_003)
    vorbisAssertCloseTo(Name, 48_000, 4)
}

// Three-channel Vorbis stores FL, FC, FR; the sound API exposes WAVE order FL, FR, FC.
// Independent tones plus short noise bursts make a channel swap visible in the FFmpeg reference.
#test
{
    const Name = "vorbis-3ch-remap-48000"
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.ogg", Name).toString()))
    Swag.require(sound.numChannels() == 3 and sound.speakerChannelMask() == 0x0007)
    Swag.require(sound.sampleFrameCount() == 16_003)
    vorbisAssertCloseTo(Name, 48_000, 3)
}

// Seven distinct speaker tones cross a continued Ogg packet, short/long windows and an EOS cut.
#test
{
    const Name     = "vorbis-6.1-continued-48000"
    const Channels = 7_u64
    let sound = expect SoundFile.load(audioGetTestFixturePath("vorbis-6.1-continued-48000.ogg"))
    Swag.require(sound.numChannels() == Channels and sound.speakerChannelMask() == 0x070F)
    Swag.require(sound.sampleFrameCount() == 16_003)
    Swag.require((expect sound.packet(0)).sampleFrameCount == 256)
    vorbisAssertCloseTo(Name, 48_000, 7)

    let reference = expect File.readAllBytes(audioGetTestFixturePath("vorbis-6.1-continued-48000.pcm"))
    let samples   = cast([*] const s16, reference.storage())
    const Ranges = [(128_u64, 289_u64), (1_171_u64, 773_u64), (15_929_u64, 74_u64)]
    for range in Ranges
    {
        let (first, frames) = range
        var offset = first * Channels
        expect sound.decodePcm16(first, frames, func|samples, ref offset|(part)
        {
            for value in part
            {
                Swag.require(Math.abs(cast(s32, value) - cast(s32, samples[offset])) <= 2)
                offset += 1
            }

            return true
        })

        Swag.require(offset == (first + frames) * Channels)
    }
}

// Floor 0 uses decibel amplitudes and reconstructs both odd and even LSP orders.
#test
{
    vorbisAssertCloseTo("vorbis-floor0-5.1-48000", 48_000, 6)
}

// Mono Vorbis uses a center speaker mask even though its lone channel needs no reordering.
#test
{
    var sound = expect SoundFile.load(audioGetTestFixturePath("vorbis-mono-48000.ogg").toString())
    Swag.require(sound.numChannels() == 1 and sound.speakerChannelMask() == 0x0004)
    vorbisAssertCloseTo("vorbis-mono-48000", 48_000, 1)
}

// Eight channels reach the format's maximum and exercise every position in the WAVE remapping.
#test
{
    var sound = expect SoundFile.load(audioGetTestFixturePath("vorbis-8ch-48000.ogg").toString())
    Swag.require(sound.numChannels() == 8 and sound.speakerChannelMask() == 0x063F)
    vorbisAssertCloseTo("vorbis-8ch-48000", 48_000, 8)
}

// Clicks over noise, which make the encoder switch between long and short blocks and exercise
// every window shape.
#test
{
    vorbisAssertCloseTo("vorbis-transient-44100", 44_100, 2)
}

// The reader indexes runs of pages and states the samples each one completes; the last page's
// granule position trims the stream to the length the encoder was given.
#test
{
    var sound = expect SoundFile.load(audioGetTestFixturePath("vorbis-stereo-44100.ogg").toString())
    Swag.require(sound.packetCount() == 2)
    Swag.require((expect sound.packet(0)).sampleFrameCount == 44_032)
    Swag.require(sound.sampleFrameCount() == 44_160)
    Swag.require(sound.speakerChannelMask() == 0x0003)
    Swag.require(sound.leadingTrim == 0)
}

// A voice restarts on the run before the target and discards up to it, so the samples heard after
// a seek are the ones a decode from the start reaches at that position.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var sound  = expect SoundFile.load(audioGetTestFixturePath("vorbis-transient-44100.ogg").toString())
    let wanted = expect vorbisDecodeAll(ref sound)
    let voice  = expect Voice.create(ref sound)
    defer voice.destroy()

    const Target = 44_100_u64
    expect voice.seekSampleFrame(Target)
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.buffer != null and decoded.size >= 32 * 2 * #sizeof(s16))
    let samples = cast([*] const s16, decoded.buffer)
    for index in 32 * 2
    {
        Swag.require(samples[index] == wanted[Target * 2 + index])
    }
}

// A file that is not Ogg fails on its own terms rather than being decoded into noise.
#test
{
    let directory = Env.getSpecialDirectory(.Temp)
    let path      = Path.combine(directory.toString(), Format.toString("audio-ogg-%.ogg", Guid64.random()).toString())
    defer discard catch File.delete(path.toString())

    var bytes: Array!{u8}
    bytes.add("not an ogg stream, not even close")
    expect File.writeAllBytes(path.toString(), bytes.toSlice())
    var errOutcome: Swag.Error
    discard catch SoundFile.load(path.toString()) into errOutcome
    let err = errOutcome.value()
    Swag.require((err is Errors.InvalidFormatError))
}

// A raw Vorbis header packet is rejected when a packet stream presents it as audio.
#test
{
    let template = expect SoundFile.load(audioGetTestFixturePath("vorbis-stereo-44100.ogg").toString())
    let path     = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                                Format.toString("audio-vorbis-header-as-audio-%.ogg", Guid64.random()).toString())
    defer discard catch File.delete(path.toString())
    expect File.writeAllBytes(path.toString(), [1_u8])

    const Packets: [1] SoundPacket = [SoundPacket{0, 1, 1}]
    var sound = expect SoundFile.openPacketStream(path.toString(), .Vorbis, template.sampleRateHz(), template.numChannels(), 1, Packets, template.decoderConfig.toSlice())
    var rejected: Swag.Error
    discard catch vorbisDecodeAll(ref sound) into rejected
    Swag.require(rejected.value() is Errors.InvalidFormatError)
}

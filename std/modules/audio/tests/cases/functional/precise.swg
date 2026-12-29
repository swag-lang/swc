#global private

using Swag, Core, Core.Errors

// Lossless sounds, the width of their samples, and the checksum of the Float32 ones that another decoder gives.
const Lossless: [..] const struct {name: string, bits: u32, crc: u32} = [
    {name: "flac-mono-4bit-11025.flac",        bits: 4,  crc: 0x058C_0B15},
    {name: "flac-stereo-8bit-12345.flac",      bits: 8,  crc: 0x57EA_8110},
    {name: "flac-3ch-12bit-192000.flac",       bits: 12, crc: 0x29CD_15B9},
    {name: "flac-stereo-44100.flac",           bits: 16, crc: 0x57D4_B07C},
    {name: "flac-5.1-48000.flac",              bits: 16, crc: 0xEBF2_B799},
    {name: "flac-quad-20bit-250000.flac",      bits: 20, crc: 0xA913_ADBE},
    {name: "flac-6.1-31bit-44100.flac",        bits: 31, crc: 0x5D41_648D},
    {name: "flac-7.1-32bit-48000.flac",        bits: 32, crc: 0x5DC2_156C},
    {name: "flac-mid-side-32bit-48000.flac",   bits: 32, crc: 0xAAEC_6BEC},
    {name: "flac-quad-20bit-250000.oga",       bits: 20, crc: 0xA913_ADBE},
    {name: "flac-stereo24-96000.oga",          bits: 24, crc: 0x3399_316C},
    {name: "alac-stereo-44100.m4a",            bits: 16, crc: 0x9288_B363},
    {name: "alac-stereo24-96000.m4a",          bits: 24, crc: 0x3399_316C},
    {name: "wavpack-mono8-22050.wv",           bits: 8,  crc: 0x9C78_BD37},
    {name: "wavpack-stereo-44100.wv",          bits: 16, crc: 0x85A6_5930},
    {name: "wavpack-false-stereo-48000.wv",    bits: 16, crc: 0x3E80_3738},
    {name: "wavpack-stereo24-96000.wv",        bits: 32, crc: 0xD750_B23F},
    {name: "wavpack-stereo32-48000.wv",        bits: 32, crc: 0xDF2D_30E9},
    {name: "wavpack-float-48000.wv",           bits: 32, crc: 0x9817_8502},
    {name: "fate-hybrid-4.0-32bit.wv",         bits: 32, crc: 0x20CB_AB59},
    {name: "fate-hybrid-float.wv",             bits: 32, crc: 0x36B2_B0AB},
    {name: "ape-extra-high-stereo8-22050.ape", bits: 8,  crc: 0xB548_771F},
    {name: "ape-normal-stereo-44100.ape",      bits: 16, crc: 0x85A6_5930},
    {name: "fate-24bit-mono-fast.ape",         bits: 24, crc: 0x271C_05B7},
    {name: "fate-24bit-mono-older.ape",        bits: 24, crc: 0x9C2B_E678},
    {name: "fate-24bit-stereo.ape",            bits: 24, crc: 0xD25C_69E8},
    {name: "dts-hd-stereo-96000.m4a",          bits: 16, crc: 0xD7B1_D3DE},
    {name: "dts-hd-7.1-48000.m4a",             bits: 24, crc: 0xFA2A_6E5C},
    {name: "dts-hd-stereo-192000.mka",         bits: 24, crc: 0x6BC3_9258}]

func checksum(samples: [..] const f32)->u32
{
    return Hash.Crc32.compute(Swag.makeSlice(cast([*] const u8, samples.buffer), samples.count * #sizeof(f32)))
}

// Lossless sound has every bit of its source, and states how many there are.
#test
{
    for item in Lossless
    {
        let sound   = expect SoundFile.load(audioGetTestFixturePath(item.name), preloadData: false)
        let samples = expect audioDecodeSoundFloat32(sound)
        Swag.require(samples.count == sound.sampleFrameCount() * sound.numChannels(), item.name)
        Swag.require(sound.sampleValidBits() == item.bits, Format.toString("%: % bits", item.name, sound.sampleValidBits()))
        Swag.require(sound.sampleStorageBits() == (item.bits + 7) / 8 * 8, item.name)
        Swag.require(checksum(samples.toSlice()) == item.crc, Format.toString("%: %", item.name, checksum(samples.toSlice())))
        if sound.sampleEncoding() != .Dts
        {
            Swag.require(sound.preciseEncoding() == (item.bits > 16 ? .Float32 : .Pcm16), item.name)
        }
    }
}

// Sounds of every kind of packet, each with the frame that a range starts from.
const Packets: [..] const string = [
    "flac-stereo-44100.flac", "flac-stereo24-96000.oga", "alac-stereo24-96000.m4a", "wavpack-stereo32-48000.wv", "wavpack-float-48000.wv",
    "fate-24bit-stereo.ape", "dts-hd-7.1-48000.m4a", "dts-hd-smooth-48000.dts", "dts-5.1-48000.dts", "dts-6.1-48000.dts", "dts-stereo-44100.dts",
    "adpcm-ima-stereo-44100.wav"]

// Sounds whose decoder computes finer samples than 16 bits.
const Lossy: [..] const string = [
    "mp3-stereo-44100.mp3", "mp3-mpeg25-gapless-11025.mp3", "mp2-joint-48000.mp2", "mp2-mono-32000.mp2",
    "vorbis-mono-48000.ogg", "vorbis-stereo-44100.ogg", "vorbis-transient-44100.ogg", "vorbis-3ch-remap-48000.ogg", "vorbis-5.1-48000.ogg",
    "vorbis-6.1-continued-48000.ogg", "vorbis-8ch-48000.ogg", "opus-mono-celt-48000.opus", "opus-stereo-48000.opus", "opus-stereo-hybrid.opus",
    "opus-5.1-mapping-family1.opus", "aac-lc-mono-44100-fdk.aac", "aac-lc-stereo-44100.aac", "aac-lc-5.1-48000.aac", "aac-7.1-48000.aac",
    "he-aac-v1-stereo-44100.aac", "he-aac-v2-34-48000.aac", "aac-program-7.1-48000.aac", "aac-960-stereo-44100.latm",
    "he-aac-960-v1-48000.latm", "aac-main-stereo-48000.aac", "aac-ltp-stereo-44100.aac", "aac-lc-stereo-7350.aac",
    "ac3-mono-24000.ac3", "ac3-stereo-22050.ac3", "ac3-3.0-48000.ac3", "ac3-quad-48000.ac3", "ac3-5.0-48000.ac3", "ac3-5.1-48000.ac3",
    "ac3-switched-48000.ac3", "eac3-mono-24000.eac3", "eac3-stereo-48000.eac3", "eac3-5.0-48000.eac3", "eac3-5.1-48000.eac3",
    "eac3-7.1-48000.eac3", "eac3-spectral-48000.eac3"]

// Both outputs hold the same sound: PCM16 cuts or rounds what Float32 has, and saturates beyond full scale.
func requireSameSound(names: [..] const string, tolerance: f64, isFiner: bool)
{
    for name in names
    {
        let sound   = expect SoundFile.load(audioGetTestFixturePath(name), preloadData: false)
        let precise = expect audioDecodeSoundFloat32(sound)
        let plain   = expect audioDecodeSoundPcm16(sound)
        Swag.require(precise.count == plain.count, name)
        var finer = 0_u64
        for sample, index in precise
        {
            finer += sample * 32_768 != Math.round(sample * 32_768) ? 1 : 0
            let scaled = Math.clamp(cast(f64, sample) * 32_768, -32_768.0, 32_767.0)
            Swag.require(Math.abs(scaled - plain[index]) <= tolerance, Format.toString("%: sample %, % and %", name, index, scaled, plain[index]))
        }

        // A decoder that widened its PCM16 samples would give whole ones only.
        Swag.require(not isFiner or finer > precise.count / 4, name)
        let channels = cast(u64, sound.numChannels())
        let first    = sound.sampleFrameCount() / 3
        var part: Array!{f32}
        part.resize(sound.sampleFrameCount() / 2 * channels)
        expect sound.decodeFloat32(first, part.toSlice())
        Swag.require(Slice.equals(part.toSlice(), precise.toSlice()[first * channels until first * channels + part.count]), name)
    }
}

#test
{
    requireSameSound(Packets, 1, isFiner: false)

    // A lossy sound at full scale is 32,767 in PCM16, and one in Float32.
    requireSameSound(Lossy, 2, isFiner: true)
}

struct WidthCase
{
    encoding: SoundFileEncoding
    count:    u64
    value:    [8] u8
    expected: f32
}

// The bytes of one sample in every fixed-width encoding.
const Widths: [16] WidthCase = [
    {encoding: .Pcm8,       count: 1, value: [0x01, 0, 0, 0, 0, 0, 0, 0],          expected: -127.0 / 128},
    {encoding: .Pcm8Signed, count: 1, value: [0x81, 0, 0, 0, 0, 0, 0, 0],          expected: -127.0 / 128},
    {encoding: .ALaw,       count: 1, value: [0xD5, 0, 0, 0, 0, 0, 0, 0],          expected: 8.0 / 32_768},
    {encoding: .MuLaw,      count: 1, value: [0x00, 0, 0, 0, 0, 0, 0, 0],          expected: -32_124.0 / 32_768},
    {encoding: .Pcm16,      count: 2, value: [0x01, 0x80, 0, 0, 0, 0, 0, 0],       expected: -32_767.0 / 32_768},
    {encoding: .Pcm16Be,    count: 2, value: [0x80, 0x01, 0, 0, 0, 0, 0, 0],       expected: -32_767.0 / 32_768},
    {encoding: .Pcm24,      count: 3, value: [0x01, 0x00, 0x80, 0, 0, 0, 0, 0],    expected: -8_388_607.0 / 8_388_608},
    {encoding: .Pcm24Be,    count: 3, value: [0x7F, 0xFF, 0xFF, 0, 0, 0, 0, 0],    expected: 8_388_607.0 / 8_388_608},
    {encoding: .Pcm32,      count: 4, value: [0x00, 0x01, 0x00, 0x80, 0, 0, 0, 0], expected: -8_388_607.0 / 8_388_608},
    {encoding: .Pcm32Be,    count: 4, value: [0x40, 0x00, 0x00, 0x00, 0, 0, 0, 0], expected: 0.5},
    {encoding: .Float32,    count: 4, value: [0x00, 0x00, 0x20, 0xC0, 0, 0, 0, 0], expected: -2.5},
    {encoding: .Float32,    count: 4, value: [0x00, 0x00, 0xC0, 0x7F, 0, 0, 0, 0], expected: 0},
    {encoding: .Float32Be,  count: 4, value: [0xC0, 0x20, 0x00, 0x00, 0, 0, 0, 0], expected: -2.5},
    {encoding: .Float64,    count: 8, value: [0, 0, 0, 0, 0, 0, 0x04, 0xC0],       expected: -2.5},
    {encoding: .Float64,    count: 8, value: [0, 0, 0, 0, 0, 0, 0xF0, 0x7F],       expected: 0},
    {encoding: .Float64Be,  count: 8, value: [0xC0, 0x04, 0, 0, 0, 0, 0, 0],       expected: -2.5}]

// Every fixed width gives its exact values.
#test
{
    for item in Widths
    {
        var codec: CodecPcmToFloat32
        codec.configure(item.encoding, .Float32, #typeof(CodecPcmToFloat32), unwrap Swag.getContext().allocator)
        let decoder: ICodec = ref codec
        var sample          = [9.0_f32]
        let progress        = expect decoder.decode(Slice.asMutableBytes(sample), item.value[until item.count])
        Swag.require(progress.bytesWritten == 4 and progress.bytesRead == item.count)
        Swag.require(sample[0] == item.expected, Format.toString("%: %", item.encoding, sample[0]))
    }
}

// A file and scattered chunks of fixed-width samples decode from any frame, with silence where a chunk is missing.
#test
{
    let path = audioGetTestFixturePath("pcm24-extensible-stereo.wav")
    const Expected: [4] f32 = [-1, 0, 8_388_607.0 / 8_388_608, 4_660.0 / 8_388_608]
    for preload in [false, true]
    {
        let sound = expect SoundFile.load(path, preloadData: preload)
        Swag.require(sound.preciseEncoding() == .Float32)
        Swag.require(Slice.equals((expect audioDecodeSoundFloat32(sound)).toSlice(), Expected))
        var second: [2] f32
        expect sound.decodeFloat32(1, second)
        Swag.require(second[0] == Expected[2] and second[1] == Expected[3])
        requireError(try sound.decodeFloat32(2, second), BadParameterError)
        var broken: [3] f32
        requireError(try sound.decodeFloat32(0, broken), BadParameterError)
    }

    let file    = expect SoundFile.load(path)
    let chunks: [3] SoundPacket = [{file.dataOffset + 6, 6, 1}, {0, 0, 1}, {file.dataOffset, 6, 1}]
    let track   = expect SoundFile.openPcmPacketStream(path, .Pcm24, 48_000, 2, chunks)
    let samples = expect audioDecodeSoundFloat32(track)
    Swag.require(Slice.equals(samples.toSlice(), [Expected[2], Expected[3], 0, 0, Expected[0], Expected[1]]))
}

struct DvdCase
{
    config:  u8
    bytes:   u32
    low:     [4] u8
    samples: [4] s32
}

// Four mono frames of 20 and 24 bits after the same high parts.
const DeepDvd: [2] DvdCase = [
    {config: 0x40, bytes: 10, low: [0xAB, 0xCD, 0, 0], samples: [0x1234_A0, 0x0001_B0, -0x8000_00 + 0xC0, 0x7FFF_D0]},
    {config: 0x80, bytes: 12, low: [1, 2, 3, 0xFF],    samples: [0x1234_01, 0x0001_02, -0x8000_00 + 3, 0x7FFF_FF]}]

// The low bits of deep DVD samples follow the four samples they complete.
#test
{
    let path = audioTempPath("precise-dvd", "bin")
    defer discard catch File.delete(path)
    for item in DeepDvd
    {
        var packet: Array!{u8}
        packet.add([0x12_u8, 0x34, 0x00, 0x01, 0x80, 0x00, 0x7F, 0xFF])
        packet.add(item.low)
        expect File.writeAllBytes(path, packet.toSlice())
        let index: [1] SoundPacket = [{0, item.bytes, 4}]
        let sound = expect SoundFile.openPacketStream(path, .PcmDvd, 48_000, 1, 4, index, [item.config])
        Swag.require(sound.sampleValidBits() == item.bytes * 2 and sound.preciseEncoding() == .Float32)
        var samples: [4] f32
        expect sound.decodeFloat32(0, samples)
        for sample, at in samples
        {
            Swag.require(sample * 8_388_608 == cast(f32, item.samples[at]), Format.toString("%: %", at, sample * 8_388_608))
        }
    }
}

struct VoiceCase
{
    name:     string
    encoding: SoundFileEncoding
}

const Voices: [..] const VoiceCase = [
    {name: "flac-stereo-44100.flac",     encoding: .Pcm16},
    {name: "flac-stereo24-96000.oga",    encoding: .Float32},
    {name: "alac-stereo24-96000.m4a",    encoding: .Float32},
    {name: "wavpack-stereo32-48000.wv",  encoding: .Float32},
    {name: "fate-24bit-stereo.ape",      encoding: .Float32},
    {name: "dts-hd-7.1-48000.m4a",       encoding: .Float32},
    {name: "adpcm-ima-stereo-44100.wav", encoding: .Pcm16},
    {name: "wav-float64.wav",            encoding: .Float32},
    {name: "wav-g711-alaw.wav",          encoding: .Pcm16},
    {name: "vorbis-5.1-48000.ogg",       encoding: .Float32},
    {name: "mp3-stereo-44100.mp3",       encoding: .Float32}]

// A voice plays the precision of its source, from any frame.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for item in Voices
    {
        var sound = expect SoundFile.load(audioGetTestFixturePath(item.name), preloadData: false)
        let whole = expect audioDecodeSoundFloat32(sound)
        let first = sound.sampleFrameCount() / 3
        let voice = expect Voice.create(ref sound)
        defer voice.destroy()
        Swag.require(voice.requestedEncoding == item.encoding, item.name)
        expect voice.seekSampleFrame(first)
        var played: Array!{f32}
        for
        {
            let {buffer, size} = expect voice.readBuffer()
            if not size
            {
                break
            }

            played.add(audioVoiceSamples(voice, buffer, size).toSlice())
        }

        Swag.require(Slice.equals(played.toSlice(), whole.toSlice()[first * sound.numChannels() until]), item.name)
    }
}

// Elementary streams that the file decoder shares between threads when they are long.
const Shared: [..] const struct {name: string, copies: u32} = [
    {name: "ac3-phase-48000.ac3",     copies: 60},
    {name: "ac3-5.1-48000.ac3",       copies: 8},
    {name: "mp3-stereo-44100.mp3",    copies: 8},
    {name: "aac-lc-stereo-44100.aac", copies: 6},
    {name: "aac-lc-5.1-48000.aac",    copies: 20}]

// Several threads give the samples that a voice decodes one packet after the other.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for item in Shared
    {
        let path = audioTempPath("precise-shared", (unwrap Path.extension(item.name))[1 to])
        defer discard catch File.delete(path)
        let part = expect File.readAllBytes(audioGetTestFixturePath(item.name))
        var bytes: Array!{u8}
        for _ in item.copies
        {
            bytes.add(part.toSlice())
        }

        expect File.writeAllBytes(path, bytes.toSlice())
        var sound = expect SoundFile.load(path.toString(), preloadData: false)
        let voice = expect Voice.create(ref sound)
        defer voice.destroy()
        var played: Array!{f32}
        for
        {
            let {buffer, size} = expect voice.readBuffer()
            if not size
            {
                break
            }

            played.add(audioVoiceSamples(voice, buffer, size).toSlice())
        }

        let channels = cast(u64, sound.numChannels())
        let whole    = expect audioDecodeSoundFloat32(sound)
        Swag.require(whole.count == sound.sampleFrameCount() * channels and whole.count / channels > 100_000, item.name)
        Swag.require(Slice.equals(whole.toSlice(), played.toSlice()), item.name)

        let first = sound.sampleFrameCount() / 5
        var middle: Array!{f32}
        middle.resize((sound.sampleFrameCount() / 2) * channels)
        expect sound.decodeFloat32(first, middle.toSlice())
        Swag.require(Slice.equals(middle.toSlice(), whole.toSlice()[first * channels until first * channels + middle.count]), item.name)

        var parts = 0_u32
        expect sound.decodeFloat32(func|ref parts|(_)
        {
            parts += 1
            return parts < 3
        })
        Swag.require(parts == 3, item.name)
    }
}

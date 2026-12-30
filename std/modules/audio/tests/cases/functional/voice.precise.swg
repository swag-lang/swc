#global private

using Swag, Core, Core.Errors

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

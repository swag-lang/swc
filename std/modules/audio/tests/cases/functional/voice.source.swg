#global private

using Swag, Core

const Rate = 44_100_u32

// A voice plays a computed sound to its end, seeks in it, and has no payload to read apart.
#test
{
    expect createNoSoundEngine()
    defer destroyEngine()
    var player = audioTestMidiSequence()
    let sound  = expect player.sound()
    Swag.require(sound.sampleFrameCount() == 5 * Rate and sound.durationInSeconds() == 5)
    Swag.require(sound.numChannels() == 2 and sound.sampleEncoding() == .Float32 and not sound.isDataPreloaded())

    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    expect voice.seekSampleFrame(4 * Rate)
    expect voice.play()
    discard expect voice.updateNative()
    Swag.require(voice.playbackSampleFrame() == 5 * Rate and player.position == 5 * Rate)

    requireError(try sound.readPayload(0, 16), Errors.UnsupportedFormatError)
    requireError(try SoundFile.fromSource(ref player, 0, 2, 100), Errors.BadParameterError)
    requireError(try SoundFile.fromSource(ref player, Rate, 9, 100), Errors.BadParameterError)
}

// Gives samples under one step of 16 bits, and one beyond full scale at the start of each second.
struct QuietSource {}

func quietSample(at: u64)->f32 => at % 48_000 ? cast(f32, at % 255) / 8_388_608 : 1.5

impl ISampleSource for QuietSource
{
    mtd impl readFrames(firstFrame: u64, samples: [..] f32)
    {
        for index in samples.count
        {
            samples[index] = quietSample(firstFrame + index)
        }
    }
}

// A voice plays the samples of a source as they are.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    var source: QuietSource
    var sound = expect SoundFile.fromSource(ref source, 48_000, 1, 100_000)
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    expect voice.seekSampleFrame(10_000)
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

    Swag.require(played.count == 90_000)
    for sample, index in played
    {
        Swag.require(sample == quietSample(10_000 + index))
    }
}

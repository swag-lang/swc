using Core

// A voice restarts on the run before the target and discards up to it, so the samples heard after
// a seek are the ones a decode from the start reaches at that position.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var sound  = expect SoundFile.load(audioGetTestFixturePath("vorbis-transient-44100.ogg").toString())
    let wanted = expect audioDecodeSoundPcm16(ref sound)
    let voice  = expect audioCreatePcm16Voice(ref sound)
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

using Core, Core.Errors

// The codec is reachable through the registry a container uses, and what a voice plays back is
// the start of the same reference stream.
#test
{
    var sound = expect SoundFile.load(audioGetTestFixturePath("flac-5.1-48000.flac").toString())

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.size != 0)

    let wanted = expect File.readAllBytes(audioGetTestFixturePath("flac-5.1-48000.pcm").toString())
    let bytes  = cast([*] const u8, unwrap decoded.buffer)
    let count  = Math.min(cast(u64, decoded.size), wanted.count)
    for index in count
    {
        Swag.require(bytes[index] == wanted[index])
    }
}

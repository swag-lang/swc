#global private

using Swag, Core

// Playback reads the requested frame position and converts the big-endian source before submission.
#test
{
    let path = audioTempPath("aiff-voice", "aif")
    defer discard catch File.delete(path)
    let bytes = aiffFixture(24)
    expect File.writeAllBytes(path, bytes.toSlice())
    let sound = expect SoundFile.load(path, preloadData: false)

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    discard expect voice.seekSampleFrame(1)
    let decoded = expect voice.readBuffer()
    audioAssertBufferBytes(decoded.buffer, decoded.size, [0xFE_u8, 0x7F, 0xFE, 0xFF])
    Swag.require(voice.streamCurSeek == sound.payloadSize())
}

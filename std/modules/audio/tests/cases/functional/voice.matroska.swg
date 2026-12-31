#global private

using Core

private func openCopy(bytes: [..] const u8)->SoundFile fail
{
    let path = audioRunTempPath("matroska", "mka")
    try File.writeAllBytes(path, bytes)
    return try SoundFile.load(path, preloadData: false)
}

private func removeCopy()
{
    discard catch File.delete(audioRunTempPath("matroska", "mka"))
}

// Packets without the bytes they all start with, and packets compressed with zlib, play the samples
// of whole ones from any place, on every path that reads them.
#test
{
    defer removeCopy()
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let plain    = expect openCopy((expect dolbyInMatroska(.Plain)).toSlice())
    let expected = expect audioDecodeSoundPcm16(ref plain)
    let payload  = expect plain.readPayload(1000, 5000)
    let native   = expect SoundFile.load(audioGetTestFixturePath("ac3-5.1-48000.ac3"))
    Swag.require(plain.packetCount() > native.packetCount() and plain.sampleFrameCount() == native.sampleFrameCount() + 24_000)
    for storage in [PacketStorage.Stripped, .Deflated]
    {
        let sound = expect openCopy((expect dolbyInMatroska(storage)).toSlice())
        Swag.require(sound.numChannels() == 6 and sound.speakerChannelMask() == plain.speakerChannelMask())
        Swag.require(sound.packetCount() == plain.packetCount() and sound.payloadSize() == plain.payloadSize())
        Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref sound)).toSlice(), expected.toSlice()))
        Swag.require(Slice.equals((expect sound.readPayload(1000, 5000)).toSlice(), payload.toSlice()))

        var part: [6 * 700] s16
        expect sound.decodePcm16(9000, part)
        Swag.require(Slice.equals(part, expected.toSlice()[9000 * 6 until 9700 * 6]))

        // A sound that moves takes its restoration with it.
        let copy  = sound
        let voice = expect audioCreatePcm16Voice(ref copy)
        defer voice.destroy()
        let buffer = expect voice.readBuffer()
        Swag.require(buffer.size >= 1536 * 6 * #sizeof(s16))
        let played = Swag.makeSlice(cast([*] const s16, unwrap buffer.buffer), buffer.size / #sizeof(s16))
        Swag.require(Slice.equals(played, expected.toSlice()[until played.count]))
    }
}

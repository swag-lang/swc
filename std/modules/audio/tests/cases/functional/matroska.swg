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

private func requireSamePcm(value, reference: *const SoundFile)
{
    Swag.require(value.sampleEncoding() == reference.sampleEncoding())
    Swag.require(value.sampleRateHz() == reference.sampleRateHz() and value.numChannels() == reference.numChannels())
    Swag.require(value.sampleFrameCount() == reference.sampleFrameCount())
    Swag.require(value.timelineStartSeconds() == 0 and not value.isIncomplete())

    let pcm      = expect audioDecodeSoundPcm16(value)
    let expected = expect audioDecodeSoundPcm16(reference)
    Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()))
}

// A Matroska file of the packets of a native file plays the same samples.
#test
{
    let value     = expect SoundFile.load(audioGetTestFixturePath("flac-stereo-44100.mka"))
    let reference = expect SoundFile.load(audioGetTestFixturePath("flac-stereo-44100.flac"))
    requireSamePcm(ref value, ref reference)
}

// A block of E-AC-3 can hold several short frames, each with its dependent one, compressed or not.
#test
{
    let reference = expect SoundFile.load(audioGetTestFixturePath("eac3-7.1-48000.eac3"))
    for name in ["eac3-7.1-short-frames-48000.mka", "eac3-7.1-zlib-48000.mka"]
    {
        let value = expect SoundFile.load(audioGetTestFixturePath(name))
        Swag.require(value.packetCount() == 3 and value.sampleFrameCount() == 4_608)
        requireSamePcm(ref value, ref reference)
    }
}

// The default track plays, not the first, from its own first sample.
#test
{
    let value     = expect SoundFile.load(audioGetTestFixturePath("mp3-and-default-dts.mka"))
    let reference = expect SoundFile.load(audioGetTestFixturePath("dts-stereo-44100.dts"))
    requireSamePcm(ref value, ref reference)
}

// The codec delay of the container is left out, as the pre-skip of an Ogg file is.
#test
{
    let value     = expect SoundFile.load(audioGetTestFixturePath("opus-stereo-48000.mka"))
    let reference = expect SoundFile.load(audioGetTestFixturePath("opus-stereo-48000.opus"))
    requireSamePcm(ref value, ref reference)
}

// A cut file plays the packets before the cut.
#test
{
    defer removeCopy()
    let path  = audioGetTestFixturePath("flac-stereo-44100.mka")
    let bytes = expect File.readAllBytes(path)
    let whole = expect SoundFile.load(path)
    let cut   = expect openCopy(bytes[until bytes.count / 2])
    Swag.require(cut.isIncomplete() and
                 cut.sampleFrameCount() > 0 and
                 cut.sampleFrameCount() < whole.sampleFrameCount())

    let pcm      = expect audioDecodeSoundPcm16(ref cut)
    let expected = expect audioDecodeSoundPcm16(ref whole)
    Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()[until pcm.count]))

    let first = expect whole.packet(0)
    requireError(try openCopy(bytes[until 40]), Errors.InvalidFormatError)
    requireError(try openCopy(bytes[until first.sourceOffset - 8]), Errors.InvalidFormatError)
}

// A codec without a decoder is refused by its name, and a file with a picture is not a sound file.
#test
{
    defer removeCopy()
    const Codec = "A_FLAC"
    const TrackType: [3] u8 = [0x83, 0x81, 2]
    var bytes  = expect File.readAllBytes(audioGetTestFixturePath("flac-stereo-44100.mka"))
    var format = ""
    Swag.require(SoundFile.tryDetectFormat(bytes.toSlice(), ref format) and format == ".mka")

    let type = Slice.findSubslice(bytes.toSlice(), TrackType)
    Swag.require(type != Swag.U64.Max)
    bytes[type + 2] = 1
    Swag.require(not SoundFile.tryDetectFormat(bytes.toSlice()))
    bytes[type + 2] = 2

    let codec = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, Codec))
    Swag.require(codec != Swag.U64.Max)
    bytes[codec + 2] = 'X'
    Swag.require(not SoundFile.tryDetectFormat(bytes.toSlice()))
    var refusal: Swag.Error
    discard catch openCopy(bytes.toSlice()) into refusal orelse {}
    Swag.require(refusal.value() is Errors.UnsupportedFormatError and Errors.message(refusal.value()) == "audio decoder does not support Matroska codec 'A_XLAC'")
}

private enum PacketStorage
{
    Plain
    Stripped
    Deflated
}

private func addElement(target: *Array!{u8}, id: [..] const u8, content: [..] const u8)
{
    target.add(id)
    var size: [8] u8
    Math.writeBigEndian(ref size[0], cast(u64, content.count) | 0x0100_0000_0000_0000)
    target.add(size)
    target.add(content)
}

// Returns the AC-3 fixture as a Matroska file, with half a second of silence after its third packet.
private func dolbyInMatroska(storage: PacketStorage)->Array!{u8} fail
{
    const FrameMilliseconds = 32_u64
    let path   = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let bytes  = try File.readAllBytes(path)
    let native = try SoundFile.load(path)

    var info, setup, audio, track, tracks, segment, header, result: Array!{u8}
    addElement(ref info, [0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40])
    addElement(ref segment, [0x15, 0x49, 0xA9, 0x66], info.toSlice())

    addElement(ref track, [0xD7], [1])
    addElement(ref track, [0x73, 0xC5], [1])
    addElement(ref track, [0x83], [2])
    addElement(ref track, [0x86], cast([..] const u8, "A_AC3"))
    addElement(ref audio, [0xB5], [0x47, 0x3B, 0x80, 0x00])
    addElement(ref audio, [0x9F], [6])
    addElement(ref track, [0xE1], audio.toSlice())
    if storage != .Plain
    {
        addElement(ref setup, [0x42, 0x54], [storage == .Stripped ? 3_u8 : 0])
        if storage == .Stripped
        {
            addElement(ref setup, [0x42, 0x55], [0x0B, 0x77])
        }

        var compression, encoding: Array!{u8}
        addElement(ref compression, [0x50, 0x34], setup.toSlice())
        addElement(ref encoding, [0x62, 0x40], compression.toSlice())
        addElement(ref track, [0x6D, 0x80], encoding.toSlice())
    }

    addElement(ref tracks, [0xAE], track.toSlice())
    addElement(ref segment, [0x16, 0x54, 0xAE, 0x6B], tracks.toSlice())

    var cluster: Array!{u8}
    addElement(ref cluster, [0xE7], [0])
    for index in native.packetCount()
    {
        let packet  = try native.packet(index)
        let payload = bytes.toSlice()[packet.sourceOffset until packet.sourceOffset + packet.byteSize]
        let time    = cast(u16, index * FrameMilliseconds + (index > 2 ? 500_u64 : 0))
        var block: Array!{u8}
        block.add([0x81_u8, cast(u8, time >> 8), cast(u8, time & 0xFF), 0x80])
        switch #complete storage
        {
        case .Plain:
            block.add(payload)

        case .Stripped:
            block.add(payload[2 to])

        case .Deflated:
            var codec: Compress.ZLib
            block.add((try codec.compress(payload)).toSlice())
        }

        addElement(ref cluster, [0xA3], block.toSlice())
    }

    addElement(ref segment, [0x1F, 0x43, 0xB6, 0x75], cluster.toSlice())
    addElement(ref header, [0x42, 0x82], cast([..] const u8, "matroska"))
    addElement(ref result, [0x1A, 0x45, 0xDF, 0xA3], header.toSlice())
    addElement(ref result, [0x18, 0x53, 0x80, 0x67], segment.toSlice())
    return result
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

// A compressed packet that does not inflate is refused.
#test
{
    defer removeCopy()
    var bytes = expect dolbyInMatroska(.Deflated)
    bytes[bytes.count - 1] ^= 0xFF
    requireError(try openCopy(bytes.toSlice()), Errors.InvalidFormatError)
}

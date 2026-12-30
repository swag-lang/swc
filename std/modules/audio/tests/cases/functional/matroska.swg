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

// Returns a Matroska file of one track entry and one cluster, with times in milliseconds.
private func matroskaOf(track, cluster: [..] const u8)->Array!{u8}
{
    var info, tracks, segment, header, result: Array!{u8}
    addElement(ref info, [0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40])
    addElement(ref segment, [0x15, 0x49, 0xA9, 0x66], info.toSlice())
    addElement(ref tracks, [0xAE], track)
    addElement(ref segment, [0x16, 0x54, 0xAE, 0x6B], tracks.toSlice())
    addElement(ref segment, [0x1F, 0x43, 0xB6, 0x75], cluster)
    addElement(ref header, [0x42, 0x82], cast([..] const u8, "matroska"))
    addElement(ref result, [0x1A, 0x45, 0xDF, 0xA3], header.toSlice())
    addElement(ref result, [0x18, 0x53, 0x80, 0x67], segment.toSlice())
    return result
}

// Returns the AC-3 fixture as a Matroska file, with half a second of silence after its third packet.
private func dolbyInMatroska(storage: PacketStorage)->Array!{u8} fail
{
    const FrameMilliseconds = 32_u64
    let path   = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let bytes  = try File.readAllBytes(path)
    let native = try SoundFile.load(path)

    var setup, audio, track: Array!{u8}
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

    return matroskaOf(track.toSlice(), cluster.toSlice())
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

// The first Vorbis packet decodes to nothing. Whether or not the track calls it a codec delay, the
// sound starts with the packet after it, and none of its samples is left out.
#test
{
    const PrimingMilliseconds = 23_u64
    defer removeCopy()
    let path     = audioGetTestFixturePath("vorbis-stereo-44100.m4a")
    let bytes    = expect File.readAllBytes(path)
    let native   = expect SoundFile.load(path)
    let expected = expect audioDecodeSoundPcm16(ref native)
    for statesDelay in [false, true]
    {
        var audio, track, cluster: Array!{u8}
        addElement(ref track, [0xD7], [1])
        addElement(ref track, [0x73, 0xC5], [1])
        addElement(ref track, [0x83], [2])
        addElement(ref track, [0x86], cast([..] const u8, "A_VORBIS"))
        addElement(ref track, [0x63, 0xA2], native.decoderConfig.toSlice())
        if statesDelay
        {
            // 1,024 sample frames, in nanoseconds.
            addElement(ref track, [0x56, 0xAA], [0x01, 0x62, 0x4E, 0xF7])
        }

        addElement(ref audio, [0xB5], [0x47, 0x2C, 0x44, 0x00])
        addElement(ref audio, [0x9F], [2])
        addElement(ref track, [0xE1], audio.toSlice())

        addElement(ref cluster, [0xE7], [0])
        var frames: u64
        for index in native.packetCount()
        {
            let packet = expect native.packet(index)
            let time   = index ? cast(u16, PrimingMilliseconds + frames * 1000 / native.sampleRateHz()) : 0
            var block: Array!{u8}
            block.add([0x81_u8, cast(u8, time >> 8), cast(u8, time & 0xFF), 0x80])
            block.add(bytes[packet.sourceOffset until packet.sourceOffset + packet.byteSize])
            addElement(ref cluster, [0xA3], block.toSlice())
            frames += packet.sampleFrameCount
        }

        let sound = expect openCopy(matroskaOf(track.toSlice(), cluster.toSlice()).toSlice())
        let pcm   = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(pcm.count == sound.sampleFrameCount() * 2 and pcm.count >= expected.count)
        Swag.require(Slice.equals(pcm[until expected.count], expected.toSlice()))
    }
}

// A track that starts over from another place gives its first Vorbis packet no duration, because the
// decoder that starts there has nothing to overlap it with.
#test
{
    let path   = audioGetTestFixturePath("vorbis-stereo-44100.m4a")
    let bytes  = expect File.readAllBytes(path)
    let native = expect SoundFile.load(path)
    var track: Matroska.Track
    track.codecId      = "A_VORBIS"
    track.codecPrivate = native.decoderConfig
    track.sampleRate   = 44_100
    track.channels     = 2
    for start in [0_u64, 5]
    {
        track.clearSound()
        for index in start until start + 3
        {
            let packet = expect native.packet(index)
            expect track.addSoundBlock(bytes.toSlice(), packet.sourceOffset, [cast(u64, packet.byteSize)], cast(s64, index) * 23_219_955, 0)
        }

        Swag.require(track.audioPackets[0].sampleFrameCount == 0 and track.audioPackets[1].sampleFrameCount == 1024)
        Swag.require(track.audioStart == cast(s64, start + 1) * 23_219_955)
    }
}

// Returns a Matroska file of stereo samples at 8 kHz, cut into blocks of 25 milliseconds. The third block comes
// 200 milliseconds late, and the last one leaves out its last 5 milliseconds.
private func samplesInMatroska(codecId: string, bits: u8, samples: [..] const u8)->Array!{u8}
{
    const BlockFrames = 200_u64
    var audio, track, cluster: Array!{u8}
    addElement(ref track, [0xD7], [1])
    addElement(ref track, [0x73, 0xC5], [1])
    addElement(ref track, [0x83], [2])
    addElement(ref track, [0x86], cast([..] const u8, codecId))
    addElement(ref audio, [0xB5], [0x45, 0xFA, 0x00, 0x00])
    addElement(ref audio, [0x9F], [2])
    addElement(ref audio, [0x62, 0x64], [bits])
    addElement(ref track, [0xE1], audio.toSlice())
    addElement(ref cluster, [0xE7], [0])
    let blockBytes = BlockFrames * 2 * bits / 8
    for index in samples.count / blockBytes
    {
        let time = index * 25 + (index >= 2 ? 200_u64 : 0)
        var group, block: Array!{u8}
        block.add([0x81_u8, cast(u8, time >> 8), cast(u8, time & 0xFF), 0])
        block.add(samples[index * blockBytes until (index + 1) * blockBytes])
        addElement(ref group, [0xA1], block.toSlice())
        if (index + 1) * blockBytes == samples.count
        {
            addElement(ref group, [0x75, 0xA2], [0x4C, 0x4B, 0x40])
        }

        addElement(ref cluster, [0xA0], group.toSlice())
    }

    return matroskaOf(track.toSlice(), cluster.toSlice())
}

// The samples of an uncompressed track play as they are stored, on the timestamps of their blocks.
#test
{
    struct Case
    {
        codecId:  string
        bits:     u8
        encoding: SoundFileEncoding
    }

    const Cases = [Case{"A_PCM/INT/LIT", 8, .Pcm8}, {"A_PCM/INT/LIT", 16, .Pcm16}, {"A_PCM/INT/LIT", 24, .Pcm24},
                   {"A_PCM/INT/BIG", 16, .Pcm16Be}, {"A_PCM/INT/BIG", 24, .Pcm24Be}, {"A_PCM/FLOAT/IEEE", 32, .Float32},
                   {"A_PCM/FLOAT/IEEE", 64, .Float64}]
    const BlockFrames = 200_u64
    const LeftOut     = 40_u64
    const Silence     = 1600_u64
    for entry in Cases
    {
        let frameBytes = 2_u64 * entry.bits / 8
        var samples: Array!{u8}
        for index in 4 * BlockFrames * frameBytes
        {
            samples.add(cast(u8, (index * 37 + index / 7) & 0x3F))
        }

        defer removeCopy()
        let sound = expect openCopy(samplesInMatroska(entry.codecId, entry.bits, samples.toSlice()).toSlice())
        Swag.require(sound.sampleEncoding() == entry.encoding and
                     sound.sampleRateHz() == 8_000 and
                     sound.numChannels() == 2)
        Swag.require(sound.sampleFrameCount() == 4 * BlockFrames + Silence - LeftOut)

        let gap   = 2 * BlockFrames * frameBytes
        let bytes = expect sound.readPayload(0, sound.payloadSize())
        Swag.require(bytes.toSlice()[until gap] == samples.toSlice()[until gap])
        Swag.require(bytes.toSlice()[gap + Silence * frameBytes to ] == samples.toSlice()[gap until samples.count - LeftOut * frameBytes])
    }

    // A width that no encoding has leaves the track without a decoder.
    defer removeCopy()
    var samples: [4000] u8
    requireError(try openCopy(samplesInMatroska("A_PCM/INT/LIT", 20, samples).toSlice()), Errors.UnsupportedFormatError)
}

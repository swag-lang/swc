#global #[Swag.StrictSafety]

#global private

using Core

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
    let valuePath     = audioGetTestFixturePath("flac-stereo-44100.mka")
    let value         = expect SoundFile.load(valuePath)
    let referencePath = audioGetTestFixturePath("flac-stereo-44100.flac")
    let reference     = expect SoundFile.load(referencePath)
    requireSamePcm(ref value, ref reference)
}

// A block of E-AC-3 can hold several short frames, each with its dependent one, compressed or not.
#test
{
    let referencePath = audioGetTestFixturePath("eac3-7.1-48000.eac3")
    let reference     = expect SoundFile.load(referencePath)
    for name in ["eac3-7.1-short-frames-48000.mka", "eac3-7.1-zlib-48000.mka"]
    {
        let valuePath = audioGetTestFixturePath(name)
        let value     = expect SoundFile.load(valuePath)
        Swag.require(value.packetCount() == 3 and value.sampleFrameCount() == 4_608)
        requireSamePcm(ref value, ref reference)
    }
}

// The default track plays, not the first, from its own first sample.
#test
{
    let valuePath     = audioGetTestFixturePath("mp3-and-default-dts.mka")
    let value         = expect SoundFile.load(valuePath)
    let referencePath = audioGetTestFixturePath("dts-stereo-44100.dts")
    let reference     = expect SoundFile.load(referencePath)
    requireSamePcm(ref value, ref reference)
}

// The codec delay of the container is left out, as the pre-skip of an Ogg file is.
#test
{
    let valuePath     = audioGetTestFixturePath("opus-stereo-48000.mka")
    let value         = expect SoundFile.load(valuePath)
    let referencePath = audioGetTestFixturePath("opus-stereo-48000.opus")
    let reference     = expect SoundFile.load(referencePath)
    requireSamePcm(ref value, ref reference)
}

// A cut file plays the packets before the cut.
#test
{
    let copyPath = audioRunTempPath("matroska", "mka")
    defer discard catch File.delete(copyPath)
    let path  = audioGetTestFixturePath("flac-stereo-44100.mka")
    let bytes = expect File.readAllBytes(path)
    let whole = expect SoundFile.load(path)
    expect File.writeAllBytes(copyPath, bytes[until bytes.count / 2])
    let cut = expect SoundFile.load(copyPath, preloadData: false)
    Swag.require(cut.isIncomplete() and
                 cut.sampleFrameCount() > 0 and
                 cut.sampleFrameCount() < whole.sampleFrameCount())

    let pcm      = expect audioDecodeSoundPcm16(ref cut)
    let expected = expect audioDecodeSoundPcm16(ref whole)
    Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()[until pcm.count]))

    let first = expect whole.packet(0)
    expect File.writeAllBytes(copyPath, bytes[until 40])
    requireError(try SoundFile.load(copyPath, preloadData: false), Errors.InvalidFormatError)
    expect File.writeAllBytes(copyPath, bytes[until first.sourceOffset - 8])
    requireError(try SoundFile.load(copyPath, preloadData: false), Errors.InvalidFormatError)
}

// A codec without a decoder is refused by its name, and a file with a picture is not a sound file.
#test
{
    let copyPath = audioRunTempPath("matroska", "mka")
    defer discard catch File.delete(copyPath)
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
    expect File.writeAllBytes(copyPath, bytes.toSlice())
    discard catch SoundFile.load(copyPath, preloadData: false) into refusal orelse {}
    Swag.require(refusal.value() is Errors.UnsupportedFormatError and Errors.message(refusal.value()) == "audio decoder does not support Matroska codec 'A_XLAC'")
}

// A compressed packet that does not inflate is refused.
#test
{
    let copyPath = audioRunTempPath("matroska", "mka")
    defer discard catch File.delete(copyPath)
    var bytes = expect dolbyInMatroska(.Deflated)
    bytes[bytes.count - 1] ^= 0xFF
    expect File.writeAllBytes(copyPath, bytes.toSlice())
    requireError(try SoundFile.load(copyPath, preloadData: false), Errors.InvalidFormatError)
}

// The first Vorbis packet decodes to nothing. Whether or not the track calls it a codec delay, the
// sound starts with the packet after it, and none of its samples is left out.
#test
{
    const PrimingMilliseconds = 23_u64
    let copyPath = audioRunTempPath("matroska", "mka")
    defer discard catch File.delete(copyPath)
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

        expect File.writeAllBytes(copyPath, matroskaOf(track.toSlice(), cluster.toSlice()).toSlice())
        let sound = expect SoundFile.load(copyPath, preloadData: false)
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

        let copyPath = audioRunTempPath("matroska", "mka")
        defer discard catch File.delete(copyPath)
        expect File.writeAllBytes(copyPath, samplesInMatroska(entry.codecId, entry.bits, samples.toSlice()).toSlice())
        let sound = expect SoundFile.load(copyPath, preloadData: false)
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
    let copyPath = audioRunTempPath("matroska", "mka")
    defer discard catch File.delete(copyPath)
    var samples: [4000] u8
    expect File.writeAllBytes(copyPath, samplesInMatroska("A_PCM/INT/LIT", 20, samples).toSlice())
    requireError(try SoundFile.load(copyPath, preloadData: false), Errors.UnsupportedFormatError)
}

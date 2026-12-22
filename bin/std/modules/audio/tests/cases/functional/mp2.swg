using Core, Core.Errors

private func mp2Load(name: string)->SoundFile
    => expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.mp2", name).toString()))

// Every table of the format, with the shared subbands of joint stereo, against FFmpeg's decoder.
// FFmpeg scales by 32768 and rounds, while the packet codecs scale by 32767 and truncate.
#test
{
    const Names = ["mp2-joint-48000", "mp2-stereo-44100", "mp2-mono-32000", "mp2-mono-48000", "mp2-stereo-24000", "mp2-joint-22050"]
    for name in Names
    {
        let sound     = mp2Load(name)
        let reference = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("%.pcm", name).toString()))
        let expected  = cast([*] const s16, reference.storage())
        let samples   = sound.sampleFrameCount() * sound.numChannels()
        Swag.require(samples * #sizeof(s16) == reference.count)

        var actual: Array!{s16}
        actual.resize(samples)
        expect sound.decodePcm16(0, actual.toSlice())
        for index in samples
        {
            Swag.require(Math.abs(cast(s32, actual[index]) - expected[index]) <= 2)
        }

        // The filter bank remembers less than one packet, so a range decodes to the same samples.
        let start = 3 * 1152_u64 + 17
        var range: Array!{s16}
        range.resize(1500 * cast(u64, sound.numChannels()))
        expect sound.decodePcm16(start, range.toSlice())
        let from = start * sound.numChannels()
        Swag.require(Slice.equals(range.toSlice(), actual.toSlice()[from until from + range.count]))
    }
}

// The file format shows in the first frames, whatever the name says.
#test
{
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("mp2-stereo-44100.mp2"))
    let path  = audioTempPath("layer2", "unknown")
    defer discard catch File.delete(path)
    var file: Array!{u8}
    file.add(bytes.toSlice())

    // An ID3v1 trailer is not sound.
    file.add(cast([..] const u8, "TAG"))
    file.resize(bytes.count + 128)
    expect File.writeAllBytes(path, file.toSlice())
    let sound = expect SoundFile.load(path)
    Swag.require(sound.encoding == .Mp2 and
                 sound.sampleRateHz() == 44_100 and
                 sound.numChannels() == 2 and
                 sound.packetCount() == mp2Load("mp2-stereo-44100").packetCount())
}

// The two layers of MPEG audio are told apart by their header, and refuse each other's frames.
#test
{
    let layer2 = expect File.readAllBytes(audioGetTestFixturePath("mp2-mono-48000.mp2"))
    let layer3 = expect File.readAllBytes(audioGetTestFixturePath("mp3-mono-48000.mp3"))
    Swag.require(mpegAudioEncoding(layer2.toSlice()) == .Mp2)
    Swag.require(mpegAudioEncoding(layer3.toSlice()) == .Mp3)
    Swag.require(mpegAudioEncoding([0xFF]) == .Mp3)

    let frame = expect elementaryFrame(.Mp2, layer2.toSlice())
    Swag.require(frame.byteSize == 144 and
                 frame.sampleFrames == 1152 and
                 frame.sampleRate == 48_000 and
                 frame.channels == 1 and
                 not frame.headerSize)
    Swag.require((expect packetFrameCount(.Mp2, layer2.toSlice())) == 1152)

    var error: Swag.Error
    discard catch elementaryFrame(.Mp2, layer3.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
    discard catch elementaryFrame(.Mp3, layer2.toSlice()) into error
    Swag.require(error.value() is UnsupportedFormatError)
    for header in [[0xFF_u8, 0xFD, 0x0C, 0], [0xFF_u8, 0xFD, 0xF0, 0]]
    {
        discard catch elementaryFrame(.Mp2, header) into error
        Swag.require(error.value() is InvalidFormatError)
    }

    discard catch elementaryFrame(.Mp2, [0xFF, 0xFD, 0, 0]) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

// Damaged samples still decode to a whole packet, and a packet that is cut is refused.
#test
{
    let sound  = mp2Load("mp2-joint-48000")
    let bytes  = expect File.readAllBytes(sound.sourcePath())
    let packet = expect sound.packet(0)
    var frame: Array!{u8}
    frame.add(bytes.toSlice()[until packet.byteSize])
    for index in 4_u64 until frame.count
    {
        frame[index] = 0xFF
    }

    var codec: Mp2.Codec
    let itf:   IPacketCodec = ref codec
    expect itf.initialize([], 48_000, 2)
    var pcm: [2304] s16
    let output = cast([*] void, ref pcm[0])
    Swag.require((expect itf.decodePacket(output, #sizeof(pcm), frame.toSlice())) == #sizeof(pcm))

    var error: Swag.Error
    discard catch itf.decodePacket(output, #sizeof(pcm), frame.toSlice()[until frame.count - 1]) into error
    Swag.require(error.value() is InvalidFormatError)
    discard catch itf.decodePacket(output, #sizeof(pcm) - 2, frame.toSlice()) into error
    Swag.require(error.value() is BadParameterError)
}

#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

// First sample frame of the FFmpeg reference windows, and how far rounding may put a sample from it.
const WindowStart = 8192_u64
const Tolerance   = 2

// Collects the bits of a hand-made multiplex element.
struct BitList
{
    bytes: Array!{u8}
    count: u64
}

impl BitList
{
    mtd add(value: u32, bits: s32)
    {
        for index in bits
        {
            if .count % 8 == 0
            {
                .bytes.add(0)
            }

            let bit = cast(u8, (value >> cast(u32, bits - 1 - index)) & 1)
            .bytes[.count / 8] |= bit << cast(u32, 7 - .count % 8)
            .count += 1
        }
    }
}

func requireMatchesReference(fileName, referenceName: string, sampleRate: u32, frameCount: u64)
{
    let soundPath = audioGetTestFixturePath(fileName)
    let sound = expect SoundFile.load(soundPath)
    Swag.require(sound.encoding == .AacLatm and sound.numChannels() == 2)
    Swag.require(sound.sampleRateHz() == sampleRate and sound.sampleFrameCount() == frameCount)

    let bytes     = expect File.readAllBytes(audioGetTestFixturePath(referenceName))
    let reference = audioPcm16Samples(bytes.toSlice())
    let whole     = expect audioDecodeSoundPcm16(ref sound)
    var window: Array!{s16}
    window.resize(reference.count)
    expect sound.decodePcm16(WindowStart, window.toSlice())
    for sample, index in reference
    {
        let played = whole[WindowStart * 2 + index]
        Swag.require(window[index] == played)
        Swag.require(Math.abs(cast(s32, played) - cast(s32, sample)) <= Tolerance)
    }
}

// FFmpeg states the configuration in one element out of eight, and a broadcast in every one.
#test
{
    requireMatchesReference("ffmpeg-latm-stereo-32000.latm", "ffmpeg-latm-stereo-32000.pcm", 32_000, 33 * 1024)
    requireMatchesReference("fate-latm-stereo-48000.latm", "fate-latm-stereo-48000.pcm", 48_000, 30 * 1024)
}

// A cut stream starts between two configurations and ends inside an element.
#test
{
    let bytes    = expect File.readAllBytes(audioGetTestFixturePath("ffmpeg-latm-stereo-32000.latm"))
    let second   = (expect elementaryFrame(.AacLatm, bytes.toSlice())).byteSize
    let follower = expect elementaryFrame(.AacLatm, bytes.toSlice()[second until])
    Swag.require(follower.byteSize > 0 and follower.sampleRate == 0 and follower.channels == 0)

    var error: Swag.Error
    discard catch elementaryDecoderConfig(.AacLatm, bytes.toSlice()[second until]) into error
    Swag.require(error.value() is InvalidFormatError)

    let path = audioTempPath("latm-cut", "loas")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice()[second until bytes.count - 5])
    let sound = expect SoundFile.load(path)
    Swag.require(sound.sampleFrameCount() == (33 - 1 - 1) * 1024)

    // Without any configuration there is nothing to decode with.
    expect File.writeAllBytes(path, bytes.toSlice()[second until second + follower.byteSize])
    discard catch SoundFile.load(path) into error
    Swag.require(error.value() is InvalidFormatError)
}

// Version 1 of the multiplex gives lengths, which lets extensions follow the audio configuration.
#test
{
    let bytes  = expect File.readAllBytes(audioGetTestFixturePath("ffmpeg-latm-stereo-32000.latm"))
    let frame  = expect elementaryFrame(.AacLatm, bytes.toSlice())
    let stream = Aac.AudioConfig{rateIndex: 5, channelIndex: 2}
    let unit   = expect Aac.readLatmAccessUnit(bytes[3 until frame.byteSize], ref stream)

    var element: BitList
    element.add(0, 1)             // The configuration follows.
    element.add(0b10, 2)          // Version 1.
    element.add(0, 2 + 8)         // Buffer fullness, in one byte.
    element.add(1, 1)             // Same framing.
    element.add(0, 6 + 4 + 3)     // One access unit, program, and layer.
    element.add(0, 2)             // The audio configuration takes 40 bits.
    element.add(40, 8)
    element.add(0x1290, 16)
    element.add(0x56E5_00, 24)
    element.add(0, 3 + 8)
    element.add(1, 1)     // Three bits of other data follow the access unit.
    element.add(0, 2)
    element.add(3, 8)
    element.add(1, 1)     // Checksum.
    element.add(0xA5, 8)
    var left = unit.count
    while left >= 0xFF
    {
        element.add(0xFF, 8)
        left -= 0xFF
    }

    element.add(cast(u32, left), 8)
    for value in unit
    {
        element.add(value, 8)
    }

    element.add(0b101, 3)
    let copy = expect Aac.readLatmAccessUnit(element.bytes.toSlice(), ref stream)
    Swag.require(Slice.equals(copy.toSlice(), unit.toSlice()))
}

// Every unsupported or damaged configuration is refused with the reason.
#test
{
    let source = expect File.readAllBytes(audioGetTestFixturePath("ffmpeg-latm-stereo-32000.latm"))
    let cases: [..] const struct {at: u64, value: u8, message: string} = [
        {at: 0, value: 0x57, message: "LATM element has no sync word"},
        {at: 2, value: 0x00, message: "LATM element carries no audio"},
        {at: 3, value: 0x60, message: "LATM multiplex uses a reserved version"},
        {at: 3, value: 0x00, message: "LATM reader supports one AAC access unit of one layer in each element"},
        {at: 4, value: 0x01, message: "LATM reader supports one AAC access unit of one layer in each element"},
        {at: 5, value: 0x32, message: "audio decoder reads AAC Low Complexity, Main, LTP, and HE-AAC only"},
        {at: 5, value: 0xBA, message: "AAC Low Delay (AAC-LD) is not supported"},
        {at: 5, value: 0x16, message: "AAC configuration states no sample rate"},
        {at: 6, value: 0xC0, message: "audio decoder supports AAC channel configurations 0 through 7, 11, and 12"},
        {at: 6, value: 0x92, message: "AAC core-coder dependencies and extension flags are not supported"}]
    for item in cases
    {
        var bytes: Array!{u8}
        bytes.add(source[until 200])
        bytes[item.at] = item.value
        if item.at == 2
        {
            bytes[1] = 0xE0
        }

        var error: Swag.Error
        discard catch elementaryFrame(.AacLatm, bytes.toSlice()) into error
        Swag.require(error.value() is InvalidFormatError or error.value() is UnsupportedFormatError)
        Swag.require(Core.Errors.message(error.value()) == item.message)
    }

    // An access unit cannot pass the end of its element.
    let frame  = expect elementaryFrame(.AacLatm, source.toSlice())
    let stream = Aac.AudioConfig{rateIndex: 5, channelIndex: 2}
    let other  = Aac.AudioConfig{rateIndex: 4, channelIndex: 2}
    var error: Swag.Error
    discard catch Aac.readLatmAccessUnit(source[3 until frame.byteSize - 1], ref stream) into error
    Swag.require(error.value() is InvalidFormatError and Core.Errors.message(error.value()) == "LATM access unit is truncated")
    discard catch Aac.readLatmAccessUnit(source[3 until frame.byteSize], ref other) into error
    Swag.require(Core.Errors.message(error.value()) == "LATM stream changes its audio configuration")
}

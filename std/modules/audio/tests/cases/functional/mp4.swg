#global #[Swag.StrictSafety]
#global private

using Core

// An MP4 file and the native file that its packets come from.
struct Mp4SoundCase
{
    copy:      string
    reference: string
    missing:   u64     // Sample frames that the MP4 file leaves out at the end.
}

private func openCopy(bytes: [..] const u8)->SoundFile fail
{
    let path = audioRunTempPath("mp4", "m4a")
    try File.writeAllBytes(path, bytes)
    return try SoundFile.load(path, preloadData: false)
}

private func removeCopy()
{
    discard catch File.delete(audioRunTempPath("mp4", "m4a"))
}

// Returns the message of the refusal, which has to be of an unsupported format.
private func unsupportedMessage(bytes: [..] const u8)->String
{
    var refusal: Swag.Error
    discard catch openCopy(bytes) into refusal orelse {}
    Swag.require(refusal.value() is Errors.UnsupportedFormatError)
    return String.from(Errors.message(refusal.value()))
}

// An MP4 file of the packets of a native file plays the same samples, in tables and in fragments, and
// from any position.
#test
{
    const Cases = [Mp4SoundCase{"flac-stereo-44100.m4a", "flac-stereo-44100.flac", 0},
                   Mp4SoundCase{"opus-stereo-48000.m4a", "opus-stereo-48000.opus", 0},
                   Mp4SoundCase{"eac3-mixed-blocks-48000.m4a", "eac3-mixed-blocks-48000.eac3", 0},
                   Mp4SoundCase{"eac3-7.1-fragments-48000.m4a", "eac3-7.1-48000.eac3", 0},
                   Mp4SoundCase{"dts-stereo-44100.m4a", "dts-stereo-44100.dts", 0},
                   Mp4SoundCase{"he-aac-v1-stereo-44100.m4a", "he-aac-v1-stereo-44100.aac", 0},
                   Mp4SoundCase{"disabled-eac3-and-he-aac.m4a", "he-aac-v1-stereo-44100.aac", 0},
                   Mp4SoundCase{"vorbis-stereo-44100.m4a", "vorbis-stereo-44100.ogg", 15},
                   Mp4SoundCase{"alac-stereo-44100.m4a", "flac-stereo-44100.flac", 35_100}]
    for entry in Cases
    {
        let valuePath = audioGetTestFixturePath(entry.copy)
        let value     = expect SoundFile.load(valuePath)
        let referencePath = audioGetTestFixturePath(entry.reference)
        let reference = expect SoundFile.load(referencePath)
        Swag.require(value.sampleRateHz() == reference.sampleRateHz() and value.numChannels() == reference.numChannels(), entry.copy)
        Swag.require(value.sampleFrameCount() + entry.missing == reference.sampleFrameCount(), entry.copy)
        Swag.require(value.timelineStartSeconds() == 0 and not value.isIncomplete(), entry.copy)

        let pcm      = expect audioDecodeSoundPcm16(ref value)
        let expected = expect audioDecodeSoundPcm16(ref reference)
        Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()[until pcm.count]), entry.copy)
    }
}

// QuickTime files name Vorbis in two ways, and keep its headers in two places.
#test
{
    const BoxHeaderSize = 8_u64
    defer removeCopy()
    let path   = audioGetTestFixturePath("vorbis-stereo-44100.m4a")
    let known  = expect SoundFile.load(path)
    let whole  = expect audioDecodeSoundPcm16(ref known)
    let source = expect File.readAllBytes(path)
    let bytes  = source.toSlice()
    let entry  = Slice.findSubslice(bytes, cast([..] const u8, "mp4a"))
    let box    = Slice.findSubslice(bytes, cast([..] const u8, "esds")) - 4
    let end    = box + Math.make32(bytes[box], bytes[box + 1], bytes[box + 2], bytes[box + 3])

    // The headers follow their two sizes. The descriptor behind them stays in the box, and changes nothing.
    let headers = Slice.findSubslice(bytes, [0x01_u8, 'v', 'o', 'r', 'b', 'i', 's'])
    var first   = headers - 2
    while bytes[first] != 2 or first < box
    {
        first -= 1
    }

    let start = first - BoxHeaderSize
    for spelling in [{codec: "vorb", holder: "wave"}, {codec: "msVo", holder: "glbl"}]
    {
        func putHeader(copy: *Array!{u8}, at, size: u64, kind: string)
        {
            for shift in 4_u32
            {
                copy[at + shift]     = cast(u8, (size >> (24 - 8 * shift)) & 255)
                copy[at + 4 + shift] = kind[shift]
            }
        }

        var copy = source
        for letter, index in cast([..] const u8, spelling.codec)
        {
            copy[entry + index] = letter
        }

        putHeader(ref copy, box, start - box, "free")
        putHeader(ref copy, start, end - start, spelling.holder)
        let sound = expect openCopy(copy.toSlice())
        Swag.require(sound.sampleEncoding() == .Vorbis and sound.sampleRateHz() == 44_100)
        Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref sound)).toSlice(), whole.toSlice()))
    }
}

// A cut file plays the packets before the cut, and one cut before its first packet is refused.
#test
{
    defer removeCopy()
    let path  = audioGetTestFixturePath("eac3-7.1-fragments-48000.m4a")
    let bytes = expect File.readAllBytes(path)
    let whole = expect SoundFile.load(path)
    let last  = expect whole.packet(whole.packetCount() - 1)
    let cut   = expect openCopy(bytes[until last.sourceOffset + 100])
    Swag.require(cut.isIncomplete() and cut.sampleFrameCount() + last.sampleFrameCount == whole.sampleFrameCount())

    let first = expect whole.packet(0)
    requireError(try openCopy(bytes[until first.sourceOffset - 8]), Errors.InvalidFormatError)
    requireError(try openCopy(bytes[until 40]), Errors.InvalidFormatError)
}

// The time that fragments leave out is silence, in packets that each fit a small buffer.
#test
{
    const GapSeconds = 100_u32
    defer removeCopy()
    let path  = audioGetTestFixturePath("eac3-7.1-fragments-48000.m4a")
    var bytes = expect File.readAllBytes(path)
    let whole = expect SoundFile.load(path)
    var last  = 0_u64
    for at in bytes.count - 4 where cast(string, bytes[at until at + 4]) == "tfdt"
    {
        last = at
    }

    // The decode time ends the box, in the 48,000 ticks of the track.
    let end  = last - 4 + Math.readBigEndian!{u32}(bytes.toSlice(), last - 4)
    let time = Math.readBigEndian!{u32}(bytes.toSlice(), end - 4) + GapSeconds * 48_000
    for index in 4_u32
    {
        bytes[end - 4 + index] = Math.byteAt(time, 3 - index)
    }

    let sound = expect openCopy(bytes.toSlice())
    Swag.require(sound.sampleFrameCount() == whole.sampleFrameCount() + GapSeconds * 48_000)
    var silence = 0_u64
    for packet in sound.packets
    {
        Swag.require(packet.sampleFrameCount <= 4096)
        silence += packet.byteSize ? 0 : packet.sampleFrameCount
    }

    Swag.require(silence == GapSeconds * 48_000)
}

// Damage anywhere in the boxes is an error or another sound, and never reads outside of the file.
#test
{
    defer removeCopy()
    for name in ["eac3-7.1-fragments-48000.m4a", "vorbis-stereo-44100.m4a"]
    {
        var bytes = expect File.readAllBytes(audioGetTestFixturePath(name))
        let boxes = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, "moov"))
        for index in 240_u32
        {
            let at    = (boxes + index * 3) % bytes.count
            let saved = bytes[at]
            bytes[at] = saved ^ 0xFF
            discard catch openCopy(bytes.toSlice()) orelse {}
            bytes[at] = saved
        }
    }
}

// A codec without a decoder is refused by its name, and another brand is not claimed as a sound file.
#test
{
    defer removeCopy()
    var bytes = expect File.readAllBytes(audioGetTestFixturePath("flac-stereo-44100.m4a"))
    let entry = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, "fLaC"))
    bytes[entry + 1] = 'X'
    Swag.require(unsupportedMessage(bytes.toSlice()) == "audio decoder does not support MP4 codec 'fXaC'")
    bytes[entry + 1] = 'L'

    // Without its configuration, the codec has no decoder either.
    let config = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, "dfLa"))
    bytes[config] = 'X'
    Swag.require(unsupportedMessage(bytes.toSlice()) == "audio decoder does not support MP4 codec 'fLaC'")
}

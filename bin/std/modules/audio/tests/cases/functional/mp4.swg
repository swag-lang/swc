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
        let value     = expect SoundFile.load(audioGetTestFixturePath(entry.copy))
        let reference = expect SoundFile.load(audioGetTestFixturePath(entry.reference))
        Swag.require(value.sampleRateHz() == reference.sampleRateHz() and value.numChannels() == reference.numChannels(), entry.copy)
        Swag.require(value.sampleFrameCount() + entry.missing == reference.sampleFrameCount(), entry.copy)
        Swag.require(value.timelineStartSeconds() == 0 and not value.isIncomplete(), entry.copy)

        let pcm      = expect audioDecodeSoundPcm16(ref value)
        let expected = expect audioDecodeSoundPcm16(ref reference)
        Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()[until pcm.count]), entry.copy)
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

// Damage anywhere in the boxes is an error or another sound, and never reads outside of the file.
#test
{
    defer removeCopy()
    for name in ["eac3-7.1-fragments-48000.m4a", "vorbis-stereo-44100.m4a"]
    {
        var bytes = expect File.readAllBytes(audioGetTestFixturePath(name))
        let boxes = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, "moov"))
        for index in 240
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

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

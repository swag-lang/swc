#global private
#global #[Swag.StrictSafety]

using Core, Audio

func requireNear(value, expected: f64) => Swag.require(Math.abs(value - expected) < 1e-6)

func requireAlignment(reader: *const Reader)
{
    requireNear(reader.frameTimestamp(0), 0)
    Swag.require(reader.subtitleTrackCount() == 1)
    let text = unwrap reader.subtitleTrack(0)
    Swag.require(text.cueCount() == 1 and text.cueContent(0) == "while")
    requireNear(text.cueStartTime(0), 0.22)
    requireNear(text.cueEndTime(0), 0.28)

    Swag.require(reader.chapterCount() == 2)
    let first  = unwrap reader.chapter(0)
    let second = unwrap reader.chapter(1)
    requireNear(first.startSeconds, 0)
    requireNear(first.endSeconds, 0.12)
    requireNear(second.startSeconds, 0.12)
    requireNear(second.endSeconds, 0.32)
}

// The first picture comes 0.48 second after the sound. The timeline starts with it: earlier sound
// and text are left out, and what follows stays beside the pictures it was recorded with.
#test
{
    let path   = videoFixturePath("ffmpeg-h264-late-picture.mkv")
    var reader = expect Reader.open(path)
    waitForMatroskaAudio(ref reader, 1)
    requireAlignment(reader)

    let sound    = unwrap reader.audioTrack(0)
    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-late-picture.pcm"))
    requireNear(sound.timelineStartSeconds(), 0)
    Swag.require(sound.sampleFrameCount() == expected.count / #sizeof(s16))
    var actual: Array!{s16}
    actual.resize(sound.sampleFrameCount())
    expect sound.decodePcm16(0, actual.toSlice())
    Swag.require(Slice.equals(Slice.asBytes(actual.toSlice()), expected.toSlice()))

    let bytes  = expect File.readAllBytes(path)
    let memory = expect Reader.openMemory("late.mkv", bytes.toSlice())
    requireAlignment(memory)
}

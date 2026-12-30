#global private
#global #[Swag.StrictSafety]

using Core, Core.Errors

struct Mp4ExpectedCue
{
    start, end: f64
    text:       string
}

// Returns the position of the next box named `tag` at or after `from`.
func mp4BoxAfter(bytes: [..] const u8, from: u64, tag: string)->u64
{
    let offset = Utf8.indexOf(bytes, tag, from)
    Swag.require(offset != Swag.U64.Max)
    return offset
}

func mp4AssertCues(track: *const Subtitle.Track, expected: [..] const Mp4ExpectedCue)
{
    // One tick of the movie clock, which is what places an edit.
    const Tolerance = 0.0011
    Swag.require(track.cueCount() == expected.count)
    for value, index in expected
    {
        let cue = unwrap track.cue(index)
        Swag.require(Math.abs(cue.startTime() - value.start) < Tolerance)
        Swag.require(Math.abs(cue.endTime() - value.end) < Tolerance)
        Swag.require(track.cueContent(index) == value.text)
    }
}

// Text tracks of a file ffmpeg writes keep their language, title and times, the default one first.
// The text is plain: what looks like markup elsewhere stays, and the pictures are unaffected.
#test
{
    const English = [
        Mp4ExpectedCue{0.2, 0.9, "First {caption} line."},
        Mp4ExpectedCue{1.0, 1.6, "Déjà vu\nsecond line"},
        Mp4ExpectedCue{2.1, 2.7, "Last bold line."}]

    let path   = videoFixturePath("ffmpeg-h264-timed-text.mp4")
    let bytes  = expect File.readAllBytes(path.toString())
    var file   = expect Reader.open(path)
    var memory = expect Reader.openMemory("clip.mp4", bytes.toSlice())
    for reader in [ref file, ref memory]
    {
        Swag.require(reader.subtitleTrackCount() == 2 and reader.subtitleTrack(2) == null)
        let french  = unwrap reader.subtitleTrack(0)
        let english = unwrap reader.subtitleTrack(1)
        Swag.require(french.languageTag() == "fra" and french.displayName() == "Sous-titres")
        Swag.require(french.sourceFormat() == .TimedText and french.cueContent(0) == "Premier {caption} line.")
        Swag.require(english.languageTag() == "eng" and english.displayName() == "")
        mp4AssertCues(english, English)

        Swag.require(reader.frameCount() == 30 and reader.frameAtTime(1.0) == 10)
        Swag.require((expect reader.decodeFrame(29)).isValid())
        Swag.require(english.presentationAt(reader.frameTimestamp(12)).text == "Déjà vu\nsecond line")
    }

    var pictures = expect Reader.openMemory("clip.mp4", bytes.toSlice(), pictureOnly: true)
    Swag.require(pictures.subtitleTrackCount() == 0 and pictures.frameCount() == 30)

    var direct = expect Mp4.openReader(path)
    Swag.require(direct.subtitleTrackCount() == 2)
    var directPictures = expect Mp4.openReader(path, pictureOnly: true)
    Swag.require(directPictures.subtitleTrackCount() == 0)
}

// A stream cut without coding it again keeps its first group of pictures and trims it with an
// edit. The reader leaves those pictures out, so text stays on the pictures it was written for, whether
// or not the text track is trimmed the same way.
#test
{
    let path   = videoFixturePath("h264-text-trimmed.mp4")
    var reader = expect Reader.open(path.toString())
    Swag.require(reader.subtitleTrackCount() == 2 and reader.frameCount() == 19)

    // The cut falls between two pictures, and the timeline starts with the second one.
    const LeadSeconds = 0.05
    mp4AssertCues(unwrap reader.subtitleTrack(0), [Mp4ExpectedCue{0.3 - LeadSeconds, 0.8 - LeadSeconds, "Placed on the movie"}])
    mp4AssertCues(unwrap reader.subtitleTrack(1), [Mp4ExpectedCue{0, 0.55 - LeadSeconds, "Trimmed with the pictures"}])

    // Without that edit, the movie starts before the first picture, which waits for its reordering.
    const ReorderSeconds = 0.2
    var bytes = expect File.readAllBytes(videoFixturePath("h264-text-trimmed.mp4").toString())
    bytes[mp4BoxAfter(bytes.toSlice(), 0, "edts")] = 'x'
    var unedited = expect Reader.openMemory("clip.mp4", bytes.toSlice())
    mp4AssertCues(unwrap unedited.subtitleTrack(0), [Mp4ExpectedCue{0.3 - ReorderSeconds, 0.8 - ReorderSeconds, "Placed on the movie"}])
}

// WebVTT samples give back the cues they were split from, placed by an edit list that starts late
// and leaves out both ends. Two kinds of chapter tracks lie beside them and are not subtitles.
#test
{
    let path   = videoFixturePath("h264-text-tracks.mp4")
    var reader = expect Reader.open(path.toString())
    Swag.require(reader.subtitleTrackCount() == 2)

    let captions = unwrap reader.subtitleTrack(0)
    Swag.require(captions.sourceFormat() == .WebVtt and
                 captions.languageTag() == "en-GB" and
                 captions.displayName() == "Captions")
    mp4AssertCues(captions, [
        Mp4ExpectedCue{0.7, 1.3, "Hello & welcome"},
        Mp4ExpectedCue{1.0, 1.6, "Hi"},
        Mp4ExpectedCue{1.7, 2.0, "Same"}])
    Swag.require(captions.cueIdentifier(0) == "intro" and captions.cueTimingSettings(0) == "align:start line:0")
    Swag.require(captions.cueVoice(0, 0) == "Ann" and captions.cueVoice(1, 0) == "Bob")
    Swag.require(captions.presentationAt(1.1).text == "Hello & welcome\nHi")

    // Style boxes are skipped, marked UTF-16 is converted, and a damaged sample is one lost cue.
    let german = unwrap reader.subtitleTrack(1)
    Swag.require(german.languageTag() == "deu" and german.discardedCueCount() == 1)
    mp4AssertCues(german, [
        Mp4ExpectedCue{0.5, 1.0, "Grüße\naus {Köln}"},
        Mp4ExpectedCue{1.0, 1.5, "Größe"},
        Mp4ExpectedCue{1.5, 2.0, "Straße"}])
}

// Text whose tables are damaged is left out, and the pictures beside it still play.
#test
{
    let original = expect File.readAllBytes(videoFixturePath("h264-text-tracks.mp4").toString())
    let captions = mp4BoxAfter(original.toSlice(), 0, "wvtt")

    // Each edit names a table after the sample entry, and what its big-endian field becomes.
    struct Damage
    {
        tag:    string
        offset: u64     // From the tag to the last byte of the field.
        value:  u8
    }

    const Damages = [
        Damage{"stts", 11, 1},        // Fewer timing entries than samples.
        Damage{"stsc", 23, 9},        // A sample entry that does not exist.
        Damage{"stsz", 8, 0x7F},      // One size for all, larger than the file.
        Damage{"stsz", 12, 0x7F},     // More samples than the table holds.
        Damage{"stco", 8, 0x7F},      // More chunks than the table holds.
        Damage{"stco", 12, 0x7F}]     // A chunk past the end of the file.
    for damage in Damages
    {
        var bytes = original
        let table = mp4BoxAfter(original.toSlice(), captions, damage.tag)
        bytes[table + damage.offset] = damage.value
        var reader = expect Reader.openMemory("clip.mp4", bytes.toSlice())
        Swag.require(reader.subtitleTrackCount() == 1 and reader.subtitleTrack(0)!.languageTag() == "deu")
        Swag.require((expect reader.decodeFrame(0)).isValid())
    }

    // An edit at another speed than the movie would show cues at the wrong time.
    var bytes = original
    let video = mp4BoxAfter(original.toSlice(), 0, "tref")
    bytes[mp4BoxAfter(original.toSlice(), video, "elst") + 33] = 2
    var reader = expect Reader.openMemory("clip.mp4", bytes.toSlice())
    Swag.require(reader.subtitleTrackCount() == 1)
}

// Media headers pack three letters, or hold a Macintosh code in files that follow QuickTime.
#test
{
    const Codes: [?] u32 = [0x15C7, 0x55C4, 0x7FFF, 0, 1, 14, 94, 95, 127, 128, 138, 139, 0x400, 0x7C1F]
    const Names = ["eng", "", "", "eng", "fra", "ell", "epo", "", "", "cym", "jav", "", "", ""]
    for code, index in Codes
    {
        Swag.require(Mp4.mediaLanguage(code) == Names[index])
    }
}

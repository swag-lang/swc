#global private

using Core, Core.Errors

struct ExpectedChapter
{
    id:         u64
    edition:    u32
    depth:      u32
    start, end: f64
    title:      string
    isHidden:   bool
}

func assertChapters(reader: *const Reader, expected: [..] const ExpectedChapter)
{
    const Tolerance = 0.0011
    Swag.require(reader.chapterCount() == expected.count and reader.chapter(cast(u32, expected.count)) == null)
    for value, index in expected
    {
        let chapter = unwrap reader.chapter(cast(u32, index))
        Swag.require(chapter.id == value.id and chapter.edition == value.edition and chapter.depth == value.depth)
        Swag.require(Math.abs(chapter.startSeconds - value.start) < Tolerance)
        Swag.require(Math.abs(chapter.endSeconds - value.end) < Tolerance)
        Swag.require(chapter.title == value.title and chapter.isHidden == value.isHidden)
    }
}

// Overwrites a fourCC or an element so a reader takes it for one it does not know.
func hideTag(bytes: *Array!{u8}, tag: [..] const u8)
{
    var from = 0_u64
    while true
    {
        let offset = Utf8.indexOf(bytes.toSlice(), cast(string, tag), from)
        if offset == Swag.U64.Max
        {
            Swag.require(from != 0)
            return
        }

        bytes[offset + tag.count - 1] ^= 1
        from = offset + tag.count
    }
}

const NestedChapters = [
    ExpectedChapter{2, 0, 0, 0.0, 1.0, "Première", false},
    ExpectedChapter{21, 0, 1, 0.0, 0.4, "Scene one", false},
    ExpectedChapter{22, 0, 1, 0.4, 1.0, "Scene two", true},
    ExpectedChapter{3, 0, 0, 1.0, 2.0, "Middle", false},
    ExpectedChapter{4, 0, 0, 2.0, 2.0, "Elsewhere", false},
    ExpectedChapter{5, 0, 0, 2.0, 3.0, "Last", false},
    ExpectedChapter{51, 0, 1, 2.5, 3.0, "Credits", false},
    ExpectedChapter{900, 1, 0, 0.0, 3.0, "Other cut", false}]

// A Matroska file keeps its lists behind the media, one of them named by a second seek table. The
// default edition comes first, chapters without an end get one, and a chapter that belongs to
// another file is listed without a duration.
#test
{
    let path   = videoFixturePath("h264-chapters-attachments.mkv")
    let bytes  = expect File.readAllBytes(path.toString())
    var file   = expect Reader.open(path)
    var memory = expect Reader.openMemory("clip.mkv", bytes.toSlice())
    for reader in [ref file, ref memory]
    {
        assertChapters(reader, NestedChapters)
        Swag.require(reader.chapter(0)!.language == "fre")
        Swag.require(reader.chapter(3)!.isEnabled and not reader.chapter(5)!.isEnabled)
        Swag.require(reader.chapter(4)!.isElsewhere and not reader.chapter(3)!.isElsewhere)

        Swag.require(reader.trackCount() == 3 and reader.track(3) == null)
        let picture = unwrap reader.track(0)
        let english = unwrap reader.track(1)
        let french  = unwrap reader.track(2)
        Swag.require(picture.kind == .Picture and picture.codecId == "V_MPEG4/ISO/AVC" and picture.id != 0)
        Swag.require(english.kind == .Subtitle and english.language == "eng")
        Swag.require(english.isForced and not english.isDefault)
        Swag.require(french.language == "fra" and french.isDefault and not french.isForced)
        Swag.require(french.id != 0 and french.id != english.id)
        Swag.require(reader.audioTrackInfo(0) == null)

        Swag.require(reader.attachmentCount() == 2 and reader.attachment(2) == null)
        let font = unwrap reader.attachment(0)
        Swag.require(font.id == 77 and font.name == "police é.ttf" and font.mediaType == "font/ttf")
        Swag.require(font.description == "A font" and font.sizeBytes == 512)

        var buffer: [300] u8
        Swag.require((expect reader.readAttachment(0, 0, buffer)) == 300 and buffer[0] == 0 and buffer[299] == 43)
        Swag.require((expect reader.readAttachment(0, 300, buffer)) == 212 and
                     buffer[0] == 44 and
                     buffer[211] == 255)
        Swag.require((expect reader.readAttachment(0, 512, buffer)) == 0)
        Swag.require((expect reader.readAttachment(0, Swag.U64.Max, buffer)) == 0)
        Swag.require((expect reader.readAttachment(1, 0, buffer)) == 0 and reader.attachment(1)!.name == "empty.txt")
        requireError(try reader.readAttachment(2, 0, buffer), BadParameterError)

        Swag.require((expect reader.decodeFrame(reader.frameAtTime(1.0))).isValid())
        Swag.require((expect reader.readAttachment(0, 1, buffer[until 1])) == 1 and buffer[0] == 1)
    }

    // The memory reader has every subtitle track at once, the default one first.
    Swag.require(memory.subtitleTrackCount() == 2 and memory.subtitleTrackInfo(2) == null)
    Swag.require(memory.subtitleTrackInfo(0) == memory.track(2) and memory.subtitleTrackInfo(1) == memory.track(1))

    file.close()
    Swag.require(file.trackCount() == 0 and file.chapter(0) == null and file.attachmentCount() == 0)

    var pictures = expect Reader.open(path, pictureOnly: true)
    Swag.require(pictures.trackCount() == 0 and pictures.chapterCount() == 0)
}

// Without a seek table, nothing announces the lists behind the media. The index of the whole file finds
// them, and the reader lists them from then on.
#test
{
    const SeekHead = [0x11_u8, 0x4D, 0x9B, 0x74]
    let path  = videoFixturePath("h264-chapters-attachments.mkv")
    var bytes = expect File.readAllBytes(path.toString())
    hideTag(ref bytes, SeekHead)
    let copy = videoTempPath("late-lists", "mkv")
    expect File.writeAllBytes(copy, bytes.toSlice())
    defer discard catch File.delete(copy)

    scope
    {
        var file   = expect Reader.open(copy)
        var memory = expect Reader.openMemory("clip.mkv", bytes.toSlice())
        for 10_000 where not file.chapterCount()
        {
            Threading.Thread.sleep(1_ms)
        }

        for reader in [ref file, ref memory]
        {
            assertChapters(reader, NestedChapters)
            Swag.require(reader.trackCount() == 3 and reader.attachmentCount() == 2)
            var buffer: [300] u8
            Swag.require((expect reader.readAttachment(0, 0, buffer)) == 300 and buffer[299] == 43)
        }
    }
}

// The same with pictures alone, which cannot hold captions: nothing else reads the whole file.
#test
{
    const Chapters    = [0x10_u8, 0x43, 0xA7, 0x70]
    const SegmentSize = 44_u64     // A size of eight bytes, and what it counts.
    const SegmentData = 52_u64
    let from  = expect File.readAllBytes(videoFixturePath("h264-chapters-attachments.mkv").toString())
    let entry = Utf8.indexOf(from.toSlice(), cast(string, Chapters), 0)     // The seek table names the element first.
    let start = Utf8.indexOf(from.toSlice(), cast(string, Chapters), entry + 1)
    let size  = Math.make32(from[start + 4] & 15, from[start + 5], from[start + 6], from[start + 7])
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-prores-422.mkv").toString())
    bytes.add(from.toSlice()[start until start + 8 + size])
    let stored = bytes.count - SegmentData
    bytes[SegmentSize + 5] = cast(u8, (stored >> 16) & 255)
    bytes[SegmentSize + 6] = cast(u8, (stored >> 8) & 255)
    bytes[SegmentSize + 7] = cast(u8, stored & 255)
    let copy = videoTempPath("late-chapters", "mkv")
    expect File.writeAllBytes(copy, bytes.toSlice())
    defer discard catch File.delete(copy)

    scope
    {
        var reader = expect Reader.open(copy)
        Swag.require(reader.subtitleTrackCount() == 0 and reader.audioTrackCount() == 0)
        for 10_000 where not reader.chapterCount()
        {
            Threading.Thread.sleep(1_ms)
        }

        Swag.require(reader.chapterCount() == NestedChapters.count)
        Swag.require((unwrap reader.chapter(0)).title == NestedChapters[0].title)
        Swag.require((expect reader.decodeFrame(0)).isValid())
    }
}

// The chapters of an ordered edition say so.
#test
{
    const DefaultFlag = [0x45_u8, 0xDB, 0x10, 0x00, 0x00, 0x01, 1]
    var bytes = expect File.readAllBytes(videoFixturePath("h264-chapters-attachments.mkv").toString())
    let flag  = Utf8.indexOf(bytes.toSlice(), cast(string, DefaultFlag), 0)
    Swag.require(flag != Swag.U64.Max)
    bytes[flag + 1] = 0xDD
    var reader  = expect Reader.openMemory("clip.mkv", bytes.toSlice())
    var ordered = 0_u32
    for index in reader.chapterCount()
    {
        let chapter = unwrap reader.chapter(index)
        Swag.require(chapter.isOrdered == (chapter.id != 900))
        ordered += cast(u32, chapter.isOrdered)
    }

    Swag.require(ordered == NestedChapters.count - 1)
}

// A damaged list is left out alone: the other one, the tracks and the pictures remain.
#test
{
    const LastStart    = [0x73_u8, 0xC4, 0x10, 0x00, 0x00, 0x01, 5, 0x91]
    const FontIdentity = [0x46_u8, 0xAE, 0x10, 0x00, 0x00, 0x01, 77]
    let original = expect File.readAllBytes(videoFixturePath("h264-chapters-attachments.mkv").toString())

    // The chapter loses its start time.
    var chapters = original
    hideTag(ref chapters, LastStart)
    var reader = expect Reader.openMemory("clip.mkv", chapters.toSlice())
    Swag.require(reader.chapterCount() == 0 and reader.attachmentCount() == 2 and reader.trackCount() == 3)
    Swag.require((expect reader.decodeFrame(0)).isValid())

    // The identity of the attachment runs past the file it belongs to.
    var attachments = original
    attachments[Utf8.indexOf(original.toSlice(), cast(string, FontIdentity), 0) + 3] = 0x7F
    reader = expect Reader.openMemory("clip.mkv", attachments.toSlice())
    Swag.require(reader.attachmentCount() == 0 and reader.chapterCount() == NestedChapters.count)
    Swag.require((expect reader.decodeFrame(0)).isValid())
}

// A movie lists its chapters twice. The chapter track is preferred since it states where chapters
// end, and the list of the movie header gives the same ones when that track is not there.
#test
{
    const Expected = [
        ExpectedChapter{0, 0, 0, 0.0, 1.0, "Opening", false},
        ExpectedChapter{0, 0, 0, 1.0, 2.2, "Déjà vu", false},
        ExpectedChapter{0, 0, 0, 2.2, 3.0, "Ende", false}]

    let path   = videoFixturePath("ffmpeg-h264-chapters.mp4")
    let bytes  = expect File.readAllBytes(path.toString())
    var file   = expect Reader.open(path)
    var direct = expect Mp4.openReader(path)
    for reader in [ref file, ref direct]
    {
        assertChapters(reader, Expected)
        Swag.require(reader.trackCount() == 4 and reader.attachmentCount() == 0)
        Swag.require(reader.track(0)!.kind == .Picture and
                     reader.track(0)!.codecId == "avc1" and
                     reader.track(0)!.id == 1)
        Swag.require(reader.track(1)!.isForced and
                     not reader.track(1)!.isDefault and
                     reader.track(1)!.language == "eng")
        Swag.require(reader.track(2)!.isDefault and not reader.track(2)!.isForced)
        Swag.require(reader.track(3)!.kind == .Other and reader.track(3)!.id == 4)
        Swag.require(reader.subtitleTrackCount() == 2)
        Swag.require(reader.subtitleTrackInfo(0) == reader.track(2) and reader.subtitleTrackInfo(1) == reader.track(1))
    }

    var headerOnly = bytes
    hideTag(ref headerOnly, "chap")
    var reader = expect Reader.openMemory("clip.mp4", headerOnly.toSlice())
    assertChapters(ref reader, Expected)

    // A list that announces more entries than it holds is not half read.
    let list = Utf8.indexOf(headerOnly.toSlice(), "chpl", 0)
    headerOnly[list + 12] = 4
    reader = expect Reader.openMemory("clip.mp4", headerOnly.toSlice())
    Swag.require(reader.chapterCount() == 0 and reader.trackCount() == 4)
    Swag.require((expect reader.decodeFrame(0)).isValid())
}

// Each chapter track is a list of its own, whatever kind of text it stores.
#test
{
    var reader = expect Reader.open(videoFixturePath("h264-text-tracks.mp4"))
    assertChapters(ref reader, [
        ExpectedChapter{0, 0, 0, 0.0, 1.0, "Chapter one", false},
        ExpectedChapter{0, 0, 0, 1.0, 3.0, "Chapter two", false},
        ExpectedChapter{0, 1, 0, 0.0, 1.0, "Kapitel eins", false},
        ExpectedChapter{0, 1, 0, 1.0, 3.0, "Kapitel zwei", false}])
}

// Playable sound leads to the description of its track, once a Matroska reader has indexed it.
#test
{
    struct SoundCase
    {
        name:  string
        count: u32
    }

    const Cases = [SoundCase{"ffmpeg-h264-two-aac.mkv", 2}, SoundCase{"audio-only-aac.mp4", 1}, SoundCase{"ffmpeg-mjpeg-mp3.avi", 0}]
    for item in Cases
    {
        var reader = expect Reader.open(videoFixturePath(item.name))
        for 1000 where reader.audioTrackCount() < item.count
        {
            Threading.Thread.sleep(1_ms)
        }

        Swag.require(reader.audioTrackInfo(item.count) == null)
        for index in item.count
        {
            let info = unwrap reader.audioTrackInfo(index)
            Swag.require(info.kind == .Sound and info.id != 0)
            Swag.require(info.language == reader.audioTrack(index)!.language())
            Swag.require(not index or info != reader.audioTrackInfo(0))
        }
    }
}

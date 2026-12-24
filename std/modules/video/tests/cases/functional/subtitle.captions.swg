#global private

using Core, Core.Errors

// One frame of the fixtures, which hold 99.
const FrameSeconds = 1001.0 / 30_000.0

struct ExpectedCue
{
    first: u32     // First frame that shows it, and the first that does not.
    end:   u32
    text:  string
}

func requireCues(track: *const Subtitle.Track, name: string, expected: [..] const ExpectedCue)
{
    Swag.require(track.name == name and track.format == .ClosedCaption and track.cues.count == expected.count)
    for value, index in expected
    {
        let cue = ref track.cues[index]
        Swag.require(track.cueContent(index) == value.text, track.cueContent(index))
        Swag.require(Math.abs(cue.startSeconds - value.first * FrameSeconds) < 0.0015, value.text)
        Swag.require(Math.abs(cue.endSeconds - value.end * FrameSeconds) < 0.0015, value.text)
    }
}

// The scan that finds the captions of a Matroska film runs beside its pictures.
func waitForCaptions(reader: *Reader)
{
    for 10_000 where not reader.subtitleTrackCount()
    {
        Threading.Thread.sleep(1_ms)
    }
}

// Captions lie in the pictures, which are stored in another order than they are shown in. A pop-on channel,
// a roll-up one and two digital services share them.
#test
{
    for name in ["generated-ts-captions-avc.ts", "generated-ts-captions-hevc.ts", "generated-ts-captions-mpeg2.ts", "generated-ts-captions-vc1.ts", "generated-captions.m2v", "generated-captions.h264", "generated-captions.hevc", "ffmpeg-captions-avc.mp4", "ffmpeg-captions-hevc.mp4", "ffmpeg-captions-mpeg2.mp4", "ffmpeg-captions-avc.mkv", "ffmpeg-captions-hevc.mkv", "ffmpeg-captions-mpeg2.mkv"]
    {
        var reader = expect Reader.open(videoFixturePath(name))
        waitForCaptions(ref reader)

        // A Matroska film counts its pictures while it plays.
        Swag.require(reader.frameCount() == (Utf8.endsWith(name, ".mkv") ? 0 : 99) and reader.pictureSubtitleTrackCount() == 0, name)
        Swag.require(reader.subtitleTrackCount() == 4 and reader.subtitleTrack(4) == null, name)
        requireCues(unwrap reader.subtitleTrack(0), "CC1", [
            ExpectedCue{15, 50, "Hello"},
            ExpectedCue{50, 80, "CAFÉ\ntwo ♪"}])
        requireCues(unwrap reader.subtitleTrack(1), "CC3", [
            ExpectedCue{11, 35, "ROW ONE"},
            ExpectedCue{35, 65, "ROW ONE\nROW TWO"},
            ExpectedCue{65, 99, "ROW TWO\nROW 3"}])
        requireCues(unwrap reader.subtitleTrack(2), "DTVCC 1", [
            ExpectedCue{3, 45, "Digital ™\nlineé"},
            ExpectedCue{45, 70, "lineé\nthird"}])
        requireCues(unwrap reader.subtitleTrack(3), "DTVCC 9", [ExpectedCue{30, 99, "Hidden first"}])

        let pictures = expect Reader.open(videoFixturePath(name), pictureOnly: true)
        Swag.require(pictures.subtitleTrackCount() == 0)
    }
}

// A track of captions gives a list of cues for each channel, and says that it plays.
#test
{
    let path   = videoFixturePath("ffmpeg-c608.mov")
    let reader = expect Reader.open(path)
    Swag.require(reader.subtitleTrackCount() == 1 and reader.trackCount() == 2)
    requireCues(unwrap reader.subtitleTrack(0), "CC1", [
        ExpectedCue{15, 50, "Hello"},
        ExpectedCue{50, 80, "CAFÉ\ntwo ♪"}])
    let track = unwrap reader.track(1)
    Swag.require(track.kind == .Subtitle and track.codecId == "c608" and track.isPlayable)

    // Captions read from memory are those of the file.
    for name in ["ffmpeg-captions-avc.mkv", "ffmpeg-captions-mpeg2.mp4"]
    {
        let bytes  = expect File.readAllBytes(videoFixturePath(name))
        let stored = expect Reader.openMemory(name, bytes.toSlice())
        Swag.require(stored.subtitleTrackCount() == 4 and stored.subtitleTrack(0)!.cues.count == 2)
    }
}

// Gives a byte of line 21 its odd parity.
func withParity(value: u8)->u8 => Math.countOnes(value) & 1 ? value : value | 0x80

// Decodes the pairs of the first field, one for each frame.
func decodeLine(bytes: [..] const u8)->Array!{Subtitle.Track}
{
    var data:  Subtitle.CaptionData
    var times: Array!{f64}
    for index in bytes.count / 2
    {
        data.picture = cast(u32, index)
        times.add(index * FrameSeconds)
        data.addUserData([0x47_u8, 0x41, 0x39, 0x34, 3, 0xC1, 0xFF, 0xFC, withParity(bytes[index * 2]), withParity(bytes[index * 2 + 1])])
    }

    return data.decode(times.toSlice(), bytes.count / 2 * FrameSeconds)
}

// Text painted on the screen is one cue until the next caption starts. A code sent once counts, and the same
// code sent twice in a row counts once.
#test
{
    let tracks = decodeLine([
        0x14_u8, 0x29, 0x14, 0x29, 0x14, 0x50, 0x14, 0x50, 0x41, 0x42, 0x43, 0x58, 0x14, 0x21, 0x14, 0x21, 0x11, 0x2E, 0x44, 0,
        0x14, 0x29, 0x14, 0x29, 0x14, 0x70, 0x45, 0x46, 0x14, 0x2C, 0x47, 0x48])
    Swag.require(tracks.count == 1)
    requireCues(tracks.frontPtr(), "CC1", [
        ExpectedCue{4, 10, "ABC D"},
        ExpectedCue{10, 14, "ABC D\nEF"},
        ExpectedCue{15, 16, "GH"}])
}

// The pairs of a DVD group belong to the frames that follow it, and those of SCTE 20 to their own picture.
#test
{
    const Pairs = [0x14_u8, 0x20, 0x14, 0x20, 0x14, 0x70, 0x44, 0x56, 0x44, 0, 0x14, 0x2F, 0, 0, 0x14, 0x2C]
    var group: Array!{u8}
    group.add([0x43_u8, 0x43, 1, 0xF8, 0x90])
    for index in Pairs.count / 2
    {
        group.add([0xFF_u8, withParity(Pairs[index * 2]), withParity(Pairs[index * 2 + 1]), 0xFE, 0x80, 0x80])
    }

    var disc: Subtitle.CaptionData
    disc.addUserData(group.toSlice())
    let fromDisc = disc.decode([0.0], 1)
    Swag.require(fromDisc.count == 1)
    requireCues(fromDisc.frontPtr(), "CC1", [ExpectedCue{5, 7, "DVD"}])

    var cable: Subtitle.CaptionData
    var times: Array!{f64}
    for index in Pairs.count / 2
    {
        // One pair of the first field: five bits of count, then priority, field, line, two reversed bytes and a marker.
        let first  = Math.reverse(withParity(Pairs[index * 2]))
        let second = Math.reverse(withParity(Pairs[index * 2 + 1]))
        let bits   = 1_u64 << 26 |
                     1_u64 << 22 |
                     10_u64 << 17 |
                     cast(u64, first) << 9 |
                     cast(u64, second) << 1 |
                     1
        cable.picture = cast(u32, index)
        times.add(index * FrameSeconds)
        cable.addUserData([3_u8, 0x81, cast(u8, bits >> 23 & 0xFF), cast(u8, bits >> 15 & 0xFF), cast(u8, bits >> 7 & 0xFF), cast(u8, bits << 1 & 0xFF)])
    }

    let fromCable = cable.decode(times.toSlice(), 1)
    Swag.require(fromCable.count == 1)
    requireCues(fromCable.frontPtr(), "CC1", [ExpectedCue{5, 7, "DVD"}])
}

// Damaged captions give wrong text at worst.
#test
{
    var seed = 1_u32
    var data:  Subtitle.CaptionData
    var times: Array!{f64}
    for index in 60_000
    {
        var bytes: [40] u8
        for ref byte in bytes
        {
            seed       = (seed * #wrap 1_103_515_245) + #wrap 12_345
            deref byte = cast(u8, seed >> 16 & 0xFF)
        }

        // Every other picture holds well-formed pairs of control codes.
        bytes[0] = 0x47
        bytes[1] = 0x41
        bytes[2] = 0x39
        bytes[3] = 0x34
        bytes[4] = 3
        bytes[5] = 0xCA
        for pair in 10
        {
            let at = 7 + pair * 3
            bytes[at] = 0xFC | bytes[at] & 3
            if index & 1
            {
                bytes[at + 1] = withParity(0x10 | bytes[at + 1] & 0x0F)
                bytes[at + 2] = withParity(bytes[at + 2] & 0x7F)
            }
        }

        data.picture = cast(u32, index)
        times.add(index * FrameSeconds)
        data.addUserData(bytes)
        data.addMessages(bytes)
    }

    for ref track in data.decode(times.toSlice(), 60_000 * FrameSeconds)
    {
        var last = 0.0_f64
        for ref cue in track.cues
        {
            Swag.require(cue.startSeconds >= last and cue.endSeconds > cue.startSeconds)
            last = cue.endSeconds
        }
    }
}

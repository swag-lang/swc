#global private

using Core

struct PageCue
{
    start: f64
    end:   f64
    text:  string
}

func requirePage(track: *const Subtitle.Track, name, language: string, expected: [..] const PageCue)
{
    Swag.require(track.name == name and track.language == language and track.format == .Teletext)
    Swag.require(track.cues.count == expected.count, Format.toString("% cues", track.cues.count))
    for value, index in expected
    {
        let cue = ref track.cues[index]
        Swag.require(track.cueContent(index) == value.text, track.cueContent(index))
        Swag.require(Math.abs(cue.startSeconds - value.start) < 0.001 and Math.abs(cue.endSeconds - value.end) < 0.001, Format.toString("% to %", cue.startSeconds, cue.endSeconds))
    }
}

// Two pages of one stream hold subtitles, each with its own character set. A page sent again shows once.
#test
{
    let path   = videoFixturePath("generated-ts-teletext.ts")
    let reader = expect Reader.open(path)
    Swag.require(reader.subtitleTrackCount() == 2 and reader.pictureSubtitleTrackCount() == 0)
    requirePage(unwrap reader.subtitleTrack(0), "Teletext 888", "eng", [
        PageCue{0.4, 2.0, "Hello\ntwo lines"},
        PageCue{2.0, 3.0, "Ä š æ@*\nońe bit wrong"},
        PageCue{3.6, 4.2, "red text"},
        PageCue{4.2, 4.8, "#ńąƵŚŁćóężśłź"},
        PageCue{4.8, 5.4, "αβγ"},
        PageCue{5.4, 5.8, "open"},
        PageCue{5.8, 7.0, "open\nuntil the end"}])
    requirePage(unwrap reader.subtitleTrack(1), "Teletext 199", "fra", [PageCue{0.4, 3.0, "dâjè ëtâ étû garôon"}])

    let pictures = expect Reader.open(path, pictureOnly: true)
    Swag.require(pictures.subtitleTrackCount() == 0)
}

// The rows of Hebrew and Arabic pages hold their characters from the left of the screen, and the text has them as they
// are read: words and numbers of other scripts keep their own order, and brackets still open and close.
#test
{
    let reader = expect Reader.open(videoFixturePath("generated-ts-teletext-right.ts"))
    requirePage(unwrap reader.subtitleTrack(0), "Teletext 888", "eng", [
        PageCue{0.4, 2.0, "שלום עולם!\nבשעה 12:30 (ערוץ BBC 2)\n50% הנחה, 7 ימים"},
        PageCue{2.0, 3.0, "مرحبا، سلام\nفي 2024؟\nالناس"},
        PageCue{3.6, 4.2, "red text"},
        PageCue{4.2, 4.8, "أ*٣٢ @"},
        PageCue{4.8, 5.8, "open"},
        PageCue{5.8, 7.0, "open\nuntil the end"}])
}

// Damaged lines lose text at most.
#test
{
    let stored = expect File.readAllBytes(videoFixturePath("generated-ts-teletext.ts"))
    for step in 24_u64
    {
        var bytes = stored
        var at    = 5 * 188 + step * 7
        while at < bytes.count
        {
            // Only the packets of teletext are damaged, and their heads stay whole.
            let packet = at - at % 188
            if (bytes[packet + 1] & 0x1F) == 1 and bytes[packet + 2] == 2 and at - packet >= 32
            {
                bytes[at] ^= cast(u8, 1 + (at * 37 + step) % 255)
            }

            at += 11
        }

        let reader = expect Reader.openMemory("a.ts", bytes.toSlice())
        for index in reader.subtitleTrackCount()
        {
            let track = unwrap reader.subtitleTrack(index)
            for cue in track.cues
            {
                Swag.require(cue.startSeconds >= 0 and cue.endSeconds > cue.startSeconds and cue.endSeconds < 7.1)
            }
        }
    }
}

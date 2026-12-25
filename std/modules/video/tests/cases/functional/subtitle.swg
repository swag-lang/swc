using Core, Video, Core.Errors

private func subtitleFixturePath()->String => videoFixturePath("subtitle-sample.srt")

// SubRip keeps explicit lines, strips presentation markup, and represents overlapping cues.
#test
{
    let track = expect Subtitle.Track.load(subtitleFixturePath().toString())
    Swag.require(track.format == .SubRip and track.cues.count == 3)
    Swag.require(track.cueContent(0) == "First caption.")
    Swag.require(Math.isEqualEpsilon(track.cues[2].startSeconds, 62.25, 0.0001))

    let overlap = track.presentationAt(1.75)
    Swag.require(overlap.text == "First caption.\nOverlapping caption.")
    Swag.require(Math.isEqualEpsilon(overlap.nextChangeSeconds, 2, 0.0001))
    Swag.require(track.presentationAt(4).text.isEmpty())
}

// Cue starts are inclusive and cue ends are exclusive; a finished track has no next transition.
#test
{
    let track = expect Subtitle.Track.decode("boundary.srt",
                                             "1\n00:00:01,000 --> 00:00:02,000\nOnly cue\n")

    let before = track.presentationAt(0.999)
    Swag.require(before.text.isEmpty())
    Swag.require(Math.isEqualEpsilon(before.nextChangeSeconds, 1, 0.0001))

    let start = track.presentationAt(1)
    Swag.require(start.text == "Only cue")
    Swag.require(Math.isEqualEpsilon(start.nextChangeSeconds, 2, 0.0001))

    let end = track.presentationAt(2)
    Swag.require(end.text.isEmpty())
    Swag.require(end.nextChangeSeconds == Swag.F64.Inf)
}

// Track duration includes an earlier cue that extends past the last cue by start time.
#test
{
    const Source = "1\n00:00:01,000 --> 00:00:10,000\nLong cue\n\n2\n00:00:02,000 --> 00:00:03,000\nShort cue\n"
    let track = expect Subtitle.Track.decode("overlap.srt", Source)
    Swag.require(track.durationInSeconds() == 10)
}

// Subtitle decoding rejects malformed timing and unknown document formats.
#test
{
    var rejected: Swag.Error
    discard catch Subtitle.Track.decode("reversed.srt",
                                        "1\n00:00:02,000 --> 00:00:01,000\nInvalid cue\n") into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    discard catch Subtitle.Track.decode("nonfinite.srt",
                                        "1\nnan:00 --> 00:00:01\nInvalid cue\n") into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    discard catch Subtitle.Track.decode("unknown.caption", "plain text") into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}

// Timestamps accept both decimal separators, any number of decimals and an empty hour.
#test
{
    let times = [
        {text: "00:01:02,345",               seconds: 62.345_f64},
        {text: "01:02.5",                    seconds: 62.5_f64},
        {text: "1:00:00",                    seconds: 3600_f64},
        {text: ":01:02,25",                  seconds: 62.25_f64},
        {text: "00:00:07.",                  seconds: 7_f64},
        {text: "00:00:01,12345678901234567", seconds: 1.12345678901234567_f64}]
    for time in times
    {
        let track = expect Subtitle.Track.decode("cues.srt", Format.toString("% --> 09:00:00,000\nWords", time.text).toString())
        Swag.require(track.cueCount() == 1 and track.cueStartTime(0) == time.seconds, time.text)
    }

    for text in ["1", "0:1:2:3", "1::", "00:60:00,000", "00:00:1.2.3", "00:00:-1", "00:00:0x1"]
    {
        let source = Format.toString("% --> 09:00:00,000\nLost\n\n00:00:01,000 --> 00:00:02,000\nKept", text)
        let track  = expect Subtitle.Track.decode("cues.srt", source.toString())
        Swag.require(track.cueCount() == 1 and track.discardedCueCount() == 1 and track.cueContent(0) == "Kept", text)
    }
}

// Markup, escapes and references are read alike among plain words and accented ones.
#test
{
    let source = "00:00:01,000 --> 00:00:02,000\n <i>\u00C9t\u00E9</i> {\\an8}a\\Nb\\hc \\d 5 > 4 &amp; &lt;5&gt; "
    let track  = expect Subtitle.Track.decode("cues.srt", source)
    Swag.require(track.cueContent(0) == "\u00C9t\u00E9 a\nb c \\d 5 > 4 & <5>", track.cueContent(0))
}

// Container-provided cues reject times that cannot be ordered on the media timeline.
#test
{
    var track = Subtitle.Track.create()
    track.addCue(Swag.F64.NaN, 1, "NaN start")
    track.addCue(0, Swag.F64.Inf, "Infinite end")
    Swag.require(track.cueCount() == 0 and track.discardedCueCount() == 2)
}

// Module-owned tracks expose their text through caller-owned output storage.
#test
{
    let track = expect Subtitle.Track.loadOwned(subtitleFixturePath().toString())
    #assert(#typeof(track) == *Subtitle.Track)
    defer Subtitle.Track.destroy(track)
    var text: String
    track.copyCueContent(0, ref text)
    Swag.require(text == "First caption.")
}

// WebVTT keeps authored metadata separate from cue and presentation text.
#test
{
    const Source = "WEBVTT\n\nSTYLE\n::cue {\ncolor: lime;\n}\n\nREGION\nid:main\nwidth:80%\n\nNOTE ignored comment\nnot a cue\n\nintro\n00:00.100 --> 00:02.500 align:start position:10%\n<v Narrator>Hello &amp; <b>welcome</b></v>\n"
    let track = expect Subtitle.Track.decode("sample.vtt", Source)
    Swag.require(track.format == .WebVtt and track.cues.count == 1 and track.discardedCueCount() == 0)
    Swag.require(track.cueContent(0) == "Hello & welcome")
    Swag.require(track.cueVoiceCount(0) == 1 and track.cueVoice(0, 0) == "Narrator")
    Swag.require(track.cueIdentifier(0) == "intro")
    Swag.require(track.cueTimingSettings(0) == "align:start position:10%")
    Swag.require(track.presentationAt(1).text == "Hello & welcome")
    Swag.require(track.cueSourceBlock(0) == "" and track.cueSourceLine(0) == 0)
}

// Sorting moves each cue with its metadata, including classed and repeated voices.
#test
{
    const Late  = "late-scene\r\n00:04.000 --> 00:05.000 align:middle\tline:79% unknown:keep  \r\n<v.audio.description   Audio\t Descriptions>Later</v>"
    const Early = "early-scene\n00:01.000 --> 00:02.000\n<v.voice Éva &amp; Jo>First</v> <v Ren>Second</v> <v Ren>Third</v> <v >Fourth</v> <voice Other>Fifth</voice>"
    let source = Format.toString("WEBVTT\r\n\r\n%\r\n\r\n%\n", Late, Early)
    var track  = expect Subtitle.Track.decode("voices.vtt", source, withWebVttSource: true)
    Swag.require(track.cueContent(0) == "First Second Third Fourth Fifth" and track.cueContent(1) == "Later")
    Swag.require(track.cueVoiceCount(0) == 3 and
                 track.cueVoice(0, 0) == "Éva & Jo" and
                 track.cueVoice(0, 1) == "Ren" and
                 track.cueVoice(0, 2) == "Ren")
    Swag.require(track.cueVoiceCount(1) == 1 and track.cueVoice(1, 0) == "Audio Descriptions")
    Swag.require(track.cueVoiceCount(2) == 0 and track.cueVoice(2, 0) == "" and track.cueVoice(0, 3) == "")
    Swag.require(track.cueIdentifier(0) == "early-scene" and track.cueTimingSettings(0) == "")
    Swag.require(track.cueIdentifier(1) == "late-scene" and track.cueTimingSettings(1) == "align:middle\tline:79% unknown:keep")
    Swag.require(track.cueIdentifier(2) == "" and track.cueTimingSettings(2) == "")
    Swag.require(track.cueSourceBlock(0) == Early and track.cueSourceLine(0) == 7)
    Swag.require(track.cueSourceBlock(1) == Late and track.cueSourceLine(1) == 3)
    Swag.require(track.cueSourceBlock(2) == "" and track.cueSourceLine(2) == 0)

    expect Subtitle.Track.decodeInto(ref track, "sample.srt", "00:00:01,000 --> 00:00:02,000\n<v Reader>Only text</v>\n", withWebVttSource: true)
    Swag.require(track.cueContent(0) == "Only text" and track.cueVoiceCount(0) == 0)
    Swag.require(track.cueIdentifier(0) == "" and track.cueTimingSettings(0) == "")
    Swag.require(track.cueSourceBlock(0) == "" and track.cueSourceLine(0) == 0)
}

// Text decoders retain valid cues and count malformed or empty cue blocks they skip.
#test
{
    const Source = "1\n00:00:01,000 --> 00:00:02,000\nOne\n\n2\n00:00:xx,000 --> 00:00:03,000\nBroken\n\n3\n00:00:03,000 --> 00:00:04,000\n<i></i>\n\n4\n00:00:05,000 --> 00:00:06,000\nLast\n"
    let track = expect Subtitle.Track.decode("tolerant.srt", Source)
    Swag.require(track.cueCount() == 2 and track.discardedCueCount() == 2)
    Swag.require(track.cueContent(0) == "One" and track.cueContent(1) == "Last")
}

#test
{
    const Source = "WEBVTT\n\nbroken-id\n00:00:xx.000 --> 00:00:03.000\nBroken\n\ngood-id\n00:00:04.000 --> 00:00:05.000\nGood\n"
    let track = expect Subtitle.Track.decode("tolerant.vtt", Source)
    Swag.require(track.cueCount() == 1 and track.discardedCueCount() == 1)
    Swag.require(track.cueContent(0) == "Good")
}

// Legacy text decoders count malformed cue records they skip while preserving later valid cues.
#test
{
    const Ass = "[Events]\nFormat: Start, End, Text\nDialogue: 0:00:01.00,0:00:02.00,First\nDialogue: broken,0:00:03.00,Malformed\nDialogue: 0:00:04.00,0:00:05.00,Last\n"
    let ass = expect Subtitle.Track.decode("tolerant.ass", Ass)
    Swag.require(ass.cueCount() == 2 and ass.discardedCueCount() == 1)
    Swag.require(ass.cueContent(1) == "Last")

    let lrc = expect Subtitle.Track.decode("tolerant.lrc", "[00:xx.00]Broken\n[00:02.00]Good\n")
    Swag.require(lrc.cueCount() == 1 and lrc.discardedCueCount() == 1)
    Swag.require(lrc.cueContent(0) == "Good")

    let micro = expect Subtitle.Track.decode("tolerant.sub", "{bad}{40}Broken\n{20}{60}Good\n")
    Swag.require(micro.cueCount() == 1 and micro.discardedCueCount() == 1)
    Swag.require(micro.cueContent(0) == "Good")
}

// ASS reads the declared event-field order and removes override commands without losing lines.
#test
{
    const Source = "[Script Info]\nTitle: Sample\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.50,Default,,0,0,0,,{\\i1}Hello{\\i0}\\Nworld\n"
    let track = expect Subtitle.Track.decode("sample.ass", Source)
    Swag.require(track.format == .SubStationAlpha and track.cues.count == 1)
    Swag.require(track.cueContent(0) == "Hello\nworld")
}

// SSA event formats may put Text before the timestamp fields.
#test
{
    const Source = "[Events]\nFormat: Text, Start, End\nDialogue: First,0:00:01.00,0:00:02.00\n"
    let track = expect Subtitle.Track.decode("text-first.ass", Source)
    Swag.require(track.cueCount() == 1 and track.cueContent(0) == "First")
}

// LRC closes an open lyric at the next timestamp and MicroDVD honors its declared frame rate.
#test
{
    let lyric = expect Subtitle.Track.decode("sample.lrc", "[00:01.00]One\n[00:03.50]Two\n")
    Swag.require(lyric.cues.count == 2)
    Swag.require(Math.isEqualEpsilon(lyric.cues[0].endSeconds, 3.5, 0.0001))

    let micro = expect Subtitle.Track.decode("sample.sub", "{1}{1}20.0\n{20}{60}First|second\n")
    Swag.require(micro.cues.count == 1 and micro.cueContent(0) == "First\nsecond")
    Swag.require(Math.isEqualEpsilon(micro.cues[0].startSeconds, 1, 0.0001))
    Swag.require(Math.isEqualEpsilon(micro.cues[0].endSeconds, 3, 0.0001))
}

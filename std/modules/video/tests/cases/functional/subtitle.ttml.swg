#global private
#global #[Swag.StrictSafety]

using Core, Core.Errors

struct MarkupCue
{
    start: f64
    end:   f64
    text:  string
}

func requireMarkup(document: string, expected: [..] const MarkupCue)
{
    let cues = expect Subtitle.readTtml(document)
    Swag.require(cues.count == expected.count, Format.toString("% cues", cues.count))
    for value, index in expected
    {
        let cue = ref cues[index]
        Swag.require(cue.text == value.text, cue.text.toString())
        Swag.require(Math.abs(cue.start - value.start) < 0.000001 and Math.abs(cue.end - value.end) < 0.000001, Format.toString("% to %", cue.start, cue.end))
    }
}

func requireTrack(reader: *const Reader, language: string, expected: [..] const MarkupCue)
{
    Swag.require(reader.subtitleTrackCount() == 1)
    let track = unwrap reader.subtitleTrack(0)
    Swag.require(track.format == .Ttml and track.language == language and track.discardedCueCount() == 0)
    Swag.require(track.cues.count == expected.count, Format.toString("% cues", track.cues.count))
    for value, index in expected
    {
        let cue = ref track.cues[index]
        Swag.require(track.cueContent(index) == value.text, track.cueContent(index))
        Swag.require(Math.abs(cue.startSeconds - value.start) < 0.0011 and Math.abs(cue.endSeconds - value.end) < 0.0011, Format.toString("% to %", cue.startSeconds, cue.endSeconds))
    }
}

// Ruby text follows its base. The delimiters of the document set it apart, and else parentheses do.
#test
{
    const Cases = [
        {ruby: "<span tts:ruby=\"container\"><span tts:ruby=\"base\">漢字</span><span tts:ruby=\"text\">かんじ</span></span>です",
         text: "漢字(かんじ)です"},
        {ruby: "<span tts:ruby=\"container\"><span style=\"b\">東</span><span style=\"x t\">とう</span></span>",
         text: "東(とう)"},
        {ruby: "<span tts:ruby=\"baseContainer\">東京</span><span tts:ruby=\"textContainer\"><span tts:ruby=\"text\">とう</span><span tts:ruby=\"text\">きょう</span></span>",
         text: "東京(とうきょう)"},
        {ruby: "京<span tts:ruby=\"delimiter\">[</span><span tts:ruby=\"text\">きょう</span><span tts:ruby=\"delimiter\">]</span>",
         text: "京[きょう]"}]
    const Styles = "<style xml:id=\"b\" tts:ruby=\"base\"/><style xml:id=\"t\" tts:ruby=\"text\"/>"
    for value in Cases
    {
        let document = Format.toString("<tt><head><styling>%</styling></head><body><div><p end=\"1s\">%</p></div></body></tt>", Styles, value.ruby)
        requireMarkup(document, [MarkupCue{0, 1, value.text}])
    }
}

// FFmpeg stores the whole subtitle file as one document.
#test
{
    let path   = videoFixturePath("ffmpeg-ttml.mp4")
    let reader = expect Reader.open(path.toString())
    requireTrack(ref reader, "fra", [
        MarkupCue{0.4, 1.2, "First line\nA & B < C"},
        MarkupCue{1.0, 2.0, "Overlap"},
        MarkupCue{3.1, 4.6, "Déjà vu {x}"}])
}

// A cue that goes on in the next sample is stored in both, and shows once.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("generated-ttml.mp4"))
    let track = expect Reader.openMemory("a.mp4", bytes.toSlice())
    requireTrack(ref track, "fra", [
        MarkupCue{0.4, 1.2, "Première ligne\na & b < c"},
        MarkupCue{1.0, 2.8, "Across\ntwo samples"},
        MarkupCue{3.5, 3.8, "one two <three>"},
        MarkupCue{3.8, 4.6, "one <three>"}])

    // The times of the Smooth Streaming form count from the sample.
    let entry = Utf8.indexOf(bytes.toSlice(), "stpp")
    Swag.require(entry != Swag.U64.Max)
    Slice.copy(bytes.toSlice()[entry until entry + 4], cast([..] const u8, "dfxp"))
    let relative = expect Reader.openMemory("a.mp4", bytes.toSlice())
    requireTrack(ref relative, "fra", [
        MarkupCue{0.4, 1.2, "Première ligne\na & b < c"},
        MarkupCue{1.0, 1.5, "Across\ntwo samples"},
        MarkupCue{2.5, 3.0, "Across\ntwo samples"}])
}

// Times nest: children count from their parent, or from the sibling before them in a sequence.
#test
{
    var nested = String.from("<tt xmlns='http://www.w3.org/ns/ttml'><body begin='10s'><div begin='1m' dur='20s'><p begin='1s' end='500ms'>none</p>")
    nested += "<p begin='2s' dur='3s'>a<span begin='1s'>b</span></p><p end='1h'> </p><p begin='15s'>late</p></div>"
    nested += "<div timeContainer='seq'><p dur='2s'>one</p><p begin='1s' dur='2s'>two</p><p>never</p></div></body></tt>"
    requireMarkup(nested.toString(), [
        MarkupCue{72, 73, "a"},
        MarkupCue{73, 75, "ab"},
        MarkupCue{85, 90, "late"},
        MarkupCue{10, 12, "one"},
        MarkupCue{13, 15, "two"}])

    // A frame rate also gives the length of a tick. Older documents use a colon in the factor.
    const Root = "<tt xmlns:p='http://www.w3.org/ns/ttml#parameter' p:frameRate='30' p:frameRateMultiplier='%'><body>"
    const Body = "<p begin='00:00:01:15' end='60f'>frames</p><p begin='30t' end='0.5h'>ticks</p></body></tt>"
    for factor in ["1000 1001", "1000:1001"]
    {
        var timed = Format.toString(Root, factor)
        timed += Body
        requireMarkup(timed.toString(), [MarkupCue{1.5005, 2.002, "frames"}, MarkupCue{1, 1800, "ticks"}])
    }
}

// White space is collapsed, unless the document keeps it.
#test
{
    var spaced = String.from("<?xml version='1.0'?>\n<tt><body><div><p end='1s'>\n  a \t b&#32;<!-- - -->\n c <br/> &#xE9;&#8482;</p>")
    spaced += "<p end='2s' xml:space='preserve'>a  b<span xml:space='default'>  c</span></p></div></body></tt>trailing"
    requireMarkup(spaced.toString(), [
        MarkupCue{0, 1, "a b c\né™"},
        MarkupCue{0, 2, "a  b c"}])
}

// A damaged document gives no cue.
#test
{
    const Damaged = [
        "",
        "<svg></svg>",
        "<tt><body><p>open</body></tt>",
        "<tt><body><p>cut",
        "<tt><body><p>a &nbsp; b</p></body></tt>",
        "<tt><body><p>a &#xD800;</p></body></tt>",
        "<tt><body><p>a &#0;</p></body></tt>",
        "<tt><body><p begin='1'>a</p></body></tt>",
        "<tt><body><p begin='-1s'>a</p></body></tt>",
        "<tt><body><p begin='1:2'>a</p></body></tt>",
        "<tt frameRate='0'><body><p>a</p></body></tt>",
        "<tt frameRate='30' frameRateMultiplier='1 0'><body><p>a</p></body></tt>",
        "<tt a='<body>"]
    for document in Damaged
    {
        requireError(try Subtitle.readTtml(document), InvalidFormatError)
    }

    requireError(try Subtitle.readTtml("<!DOCTYPE tt [<!ENTITY a 'b'>]><tt/>"), UnsupportedFormatError)

    var deep = String.from("<tt>")
    for _ in 200
    {
        deep += "<a>"
    }

    requireError(try Subtitle.readTtml(deep.toSlice()), UnsupportedFormatError)

    // Many overlapping parts of a long paragraph ask for more text than a document can give.
    var large = String.from("<tt><body><p>")
    for index in 1000_u64
    {
        large += Format.toString("<span begin='%s'>", index)
        for _ in 100
        {
            large += "0123456789"
        }

        large += "</span>"
    }

    large += "</p></body></tt>"
    requireError(try Subtitle.readTtml(large.toSlice()), UnsupportedFormatError)
}

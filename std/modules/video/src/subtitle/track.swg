#global #[Swag.StrictSafety]
#global public
#global namespace Subtitle

using Core, Core.Errors, Swag

// Text subtitle syntax decoded into timed cues.
enum Format
{
    SubRip              // SubRip `.srt` timestamps and cue blocks.
    WebVtt              // WebVTT `.vtt` cues and inline markup.
    SubStationAlpha     // SubStation Alpha `.ssa` and Advanced SubStation Alpha `.ass` events.
    Lyric               // LRC timestamped lyric lines.
    MicroDvd            // MicroDVD `.sub` frame ranges.
    MatroskaText        // Text carried by a Matroska subtitle track.
    TimedText           // 3GPP timed text (`tx3g`) carried by an MP4 subtitle track.
    Ttml                // Timed Text Markup Language documents carried by an MP4 subtitle track.
    ClosedCaption       // CEA-608 or CEA-708 captions carried inside coded pictures.
    Teletext            // Subtitle page of the teletext in a transport stream.
}

// One subtitle cue on the media timeline.
struct Cue
{
    public readonly
    {
        startSeconds: f64     // Inclusive presentation time in seconds.
        endSeconds:   f64     // Exclusive presentation time in seconds.
    }

    textOffset: u64
    textLength: u64
    firstVoice: u64
    voiceCount: u64

    // The identifier, timing settings and optional source block follow the cue text.
    identifierLength:     u64
    timingSettingsLength: u64
    sourceLength:         u64
    sourceLine:           u64
}

private struct VoiceAnnotation
{
    offset: u64
    length: u64
}

impl Cue
{
    // Returns the inclusive cue start.
    mtd const startTime()->f64 => .startSeconds

    // Returns the exclusive cue end.
    mtd const endTime()->f64 => .endSeconds
}

// Text and next transition visible at one media position.
struct Presentation
{
    public readonly
    {
        text: String     // Active cues joined in timeline order.
        nextChangeSeconds: f64     // Next cue start or end, or positive infinity past the last cue.
    }
}

impl Presentation
{
    // Borrows the active cue text.
    #[Swag.NoInline]
    mtd const content()->string => .text.toString()

    // Returns the next cue start or end, or positive infinity after the track.
    mtd const nextChange()->f64 => .nextChangeSeconds
}

// Owns one ordered subtitle track.
//
// A track stores plain UTF-8 cue text separately from authored WebVTT metadata and annotations.
struct Track
{
    public readonly
    {
        name:     String          // Display name supplied by the file or container.
        language: String          // BCP 47 or container language tag, or empty when unspecified.
        format:   Format          // Syntax from which the cues were decoded.
        cues:     Array!{Cue}     // Cues ordered by start time, then end time.
    }

    internal
    {
        textStorage:         String
        voiceAnnotations:    Array!{VoiceAnnotation}
        allocationAllocator: maybe IAllocator
        discardedCues:       u64
    }
}

private func compareCues(a, b: Cue)->s32 => a.startSeconds != b.startSeconds ? a.startSeconds <=> b.startSeconds : a.endSeconds <=> b.endSeconds

// Reads one component of a timestamp, whose decimal separator can be a comma.
private func timestampNumber(text: string)->f64 fail
{
    let trimmed = Latin1.trim(text)
    if not trimmed.count
    {
        fail InvalidFormatError{"subtitle timestamp has an empty component"}
    }

    // Nearly every component is a few digits, with at most a few decimals. Both integers are then
    // exact, and their quotient is the closest number to what is written.
    var value   = 0_u64
    var scale   = 1_u64
    var decimal = false
    var plain   = trimmed.count <= 15 and Latin1.isDigit(trimmed[0]) and Latin1.isDigit(trimmed[trimmed.count - 1])
    for c in trimmed where plain
    {
        if Latin1.isDigit(c)
        {
            value = value * 10 + (c - '0'_u8)
            scale = decimal ? scale * 10 : 1
        }
        else
        {
            plain   = not decimal and (c == '.' or c == ',')
            decimal = true
        }
    }

    if plain
    {
        return cast(f64, value) / cast(f64, scale)
    }

    var normalized = String.from(trimmed)
    normalized.replace(','_rune, ".")
    return try StrConv.toF64(normalized.toString())
}

// Reads `h:mm:ss.mmm`, `mm:ss.mmm`, and the comma-decimal forms used by SubRip.
private func parseTimestamp(text: string)->f64 fail
{
    // An empty component does not count, so `:01:02.5` has no hour.
    let trimmed = Latin1.trim(text)
    var parts: [3] string = ["", "", ""]
    var count: u64
    var start: u64
    for index in trimmed.count + 1 where index == trimmed.count or trimmed[index] == ':'
    {
        if index != start
        {
            if count < parts.count
            {
                parts[count] = trimmed[start until index]
            }

            count += 1
        }

        start = index + 1
    }

    if count < 2 or count > 3
    {
        fail InvalidFormatError{"subtitle timestamp needs minutes, seconds, and an optional hour"}
    }

    let seconds = try timestampNumber(parts[count - 1])
    let minutes = try timestampNumber(parts[count - 2])
    let hours   = count == 3 ? try timestampNumber(parts[0]) : 0
    if not Math.isFinite(hours) or
       not Math.isFinite(minutes) or
       not Math.isFinite(seconds) or
       hours < 0 or
       minutes < 0 or
       minutes >= 60 or
       seconds < 0 or
       seconds >= 60
    {
        fail InvalidFormatError{"subtitle timestamp component is outside its accepted range"}
    }

    return hours * 3_600 + minutes * 60 + seconds
}

private func webVttTagSpace(value: u8)->bool => value <= ' ' and Latin1.isSpace(value)

private func webVttVoiceAnnotation(tag: string)->String
{
    var result: #returntype
    if tag.count < 2 or tag[0] != 'v'
    {
        return result
    }

    // A voice tag may carry classes before its annotation, as in <v.narration Narrator>.
    var at = 1_u64
    if tag[at] == '.'
    {
        while at < tag.count and not webVttTagSpace(tag[at])
        {
            at += 1
        }
    }

    if at == tag.count or not webVttTagSpace(tag[at])
    {
        return result
    }

    var space = false
    for value in tag[at to]
    {
        if webVttTagSpace(value)
        {
            space = not result.isEmpty()
            continue
        }

        if space
        {
            result.append(' '_u8)
            space = false
        }

        result.append(value)
    }

    // Decode the common references once, with ampersand last. Unknown references stay readable.
    result.replace("&lt;", "<")
    result.replace("&gt;", ">")
    result.replace("&nbsp;", "\u00A0")
    result.replace("&lrm;", "\u200E")
    result.replace("&rlm;", "\u200F")
    result.replace("&quot;", "\"")
    result.replace("&apos;", "'")
    result.replace("&amp;", "&")
    return result
}

// Whether a byte outside markup stands for itself.
private func isPlainText(value: u8)->bool => value < 0x80 and value != '<' and value != '{' and value != '\\'

private func stripSubtitleMarkup(result: *String, text: string, voices: maybe *Array!{String} = null)
{
    result.clear()
    var insideTag, insideOverride: bool
    var tagStart = 0_u64
    var index    = 0_u64
    while index < text.count
    {
        if text[index] == '<'
        {
            if voices and not insideTag
            {
                tagStart = index + 1
            }

            insideTag = true
            index     += 1
            continue
        }

        if insideTag
        {
            if text[index] == '>'
            {
                if voices and not insideOverride
                {
                    var annotation = webVttVoiceAnnotation(text[tagStart until index])
                    if not annotation.isEmpty()
                    {
                        voices.add(#move annotation)
                    }
                }

                insideTag = false
            }

            index += 1
            continue
        }

        if text[index] == '{'
        {
            insideOverride = true
            index += 1
            continue
        }

        if insideOverride
        {
            if text[index] == '}'
            {
                insideOverride = false
            }

            index += 1
            continue
        }

        let first = index
        while index < text.count and isPlainText(text[index])
        {
            index += 1
        }

        if index != first
        {
            deref result += text[first until index]
            continue
        }

        if text[index] == '\\' and index + 1 < text.count
        {
            let escaped = text[index + 1]
            if escaped == 'N' or escaped == 'n'
            {
                result.append('\n'_rune)
                index += 2
                continue
            }

            if escaped == 'h'
            {
                result.append(' '_rune)
                index += 2
                continue
            }
        }

        let {c, eat} = Utf8.decodeRune(text[index to])
        if not eat
        {
            break
        }

        result.append(c)
        index += eat
    }

    if Utf8.indexOf(result.toString(), '&'_rune) != Swag.U64.Max
    {
        result.replace("&nbsp;", " ")
        result.replace("&amp;", "&")
        result.replace("&lt;", "<")
        result.replace("&gt;", ">")
    }

    result.trim()
}

private func subtitleExtension(fileName: string)->String
{
    var result = String.from(Path.extension(fileName) orelse "")
    return result.toLower()
}

private func inferFormat(fileName, source: string)->Format fail
{
    let extension = subtitleExtension(fileName)
    switch extension.toString()
    {
    case ".srt":         return .SubRip
    case ".vtt":         return .WebVtt
    case ".ass", ".ssa": return .SubStationAlpha
    case ".lrc":         return .Lyric
    case ".sub":         return .MicroDvd
    }

    let head = Latin1.trim(source)
    if Utf8.startsWith(head, "WEBVTT")
    {
        return .WebVtt
    }

    if Utf8.startsWith(head, "[Script Info]") or Utf8.indexOf(head, "[Events]", 0, .Latin1NoCase) != Swag.U64.Max
    {
        return .SubStationAlpha
    }

    if head.count and head[0] == '['
    {
        return .Lyric
    }

    if head.count and head[0] == '{'
    {
        return .MicroDvd
    }

    if Utf8.indexOf(head, "-->") != Swag.U64.Max
    {
        return .SubRip
    }

    fail UnsupportedFormatError{"subtitle decoder does not recognize this text format"}
}

private func cueTimeLine(line: string)->struct {startSeconds, endSeconds: f64, settings: string} fail
{
    let arrow = Utf8.indexOf(line, "-->")
    if arrow == Swag.U64.Max
    {
        fail InvalidFormatError{"subtitle cue has no timestamp arrow"}
    }

    let start = try parseTimestamp(line[0 until arrow])
    let rest  = Latin1.trim(line[arrow + 3 to])
    var endAt = 0_u64
    while endAt < rest.count and not Latin1.isSpace(rest[endAt])
    {
        endAt += 1
    }

    let end = try parseTimestamp(rest[0 until endAt])
    if end <= start
    {
        fail InvalidFormatError{"subtitle cue end does not follow its start"}
    }

    return {startSeconds: start, endSeconds: end, settings: Latin1.trim(rest[endAt to])}
}

private func joinCueLines(result: *String, lines: [..] const string, first, last: u64, voices: maybe *Array!{String} = null)
{
    if last == first + 1
    {
        stripSubtitleMarkup(result, lines[first], voices)
        return
    }

    result.clear()
    var joined: String
    for index in first until last
    {
        if not joined.isEmpty()
        {
            joined.append('\n'_rune)
        }

        joined += lines[index]
    }

    stripSubtitleMarkup(result, joined.toString(), voices)
}

private func decodeSubRip(track: *Track, source: string) fail
{
    let lines = Tokenize.splitLines(source)
    var index = 0_u64
    var text: String
    while index < lines.count
    {
        while index < lines.count and not (Latin1.trim(lines[index])).count
        {
            index += 1
        }

        if index >= lines.count
        {
            break
        }

        let blockFirst = index
        var blockEnd   = index
        while blockEnd < lines.count and (Latin1.trim(lines[blockEnd])).count
        {
            blockEnd += 1
        }

        var timeAt = blockFirst
        if Utf8.indexOf(lines[timeAt], "-->") == Swag.U64.Max
        {
            timeAt += 1
        }     // Optional cue identifier or sequence number.
        if timeAt >= blockEnd or Utf8.indexOf(lines[timeAt], "-->") == Swag.U64.Max
        {
            track.noteDiscardedCue()
            index = blockEnd
            continue
        }

        let times = catch cueTimeLine(lines[timeAt])
        {
            track.noteDiscardedCue()
            index = blockEnd
            continue
        }

        joinCueLines(ref text, lines.toSlice(), timeAt + 1, blockEnd)
        if text.length
        {
            track.addCue(times.startSeconds, times.endSeconds, text.toString())
        }
        else
        {
            track.noteDiscardedCue()
        }

        index = blockEnd
    }
}

private func decodeWebVtt(track: *Track, source: string, withCueSource: bool) fail
{
    let lines = Tokenize.splitLines(source)
    var index = 0_u64
    if lines.count and Utf8.startsWith(Latin1.trim(lines[0]), "WEBVTT")
    {
        index = 1
    }

    while index < lines.count
    {
        while index < lines.count and not (Latin1.trim(lines[index])).count
        {
            index += 1
        }

        if index >= lines.count
        {
            break
        }

        let block = Latin1.trim(lines[index])
        if block == "STYLE" or
           block == "REGION" or
           block == "NOTE" or
           Utf8.startsWith(block, "NOTE ") or
           Utf8.startsWith(block, "NOTE\t")
        {
            while index < lines.count and (Latin1.trim(lines[index])).count
            {
                index += 1
            }

            continue
        }

        let blockFirst = index
        var blockEnd   = index
        while blockEnd < lines.count and (Latin1.trim(lines[blockEnd])).count
        {
            blockEnd += 1
        }

        var timeAt = blockFirst
        if Utf8.indexOf(lines[timeAt], "-->") == Swag.U64.Max
        {
            timeAt += 1
        }     // Optional WebVTT cue identifier.
        if timeAt >= blockEnd or Utf8.indexOf(lines[timeAt], "-->") == Swag.U64.Max
        {
            track.noteDiscardedCue()
            index = blockEnd
            continue
        }

        let times = catch cueTimeLine(lines[timeAt])
        {
            track.noteDiscardedCue()
            index = blockEnd
            continue
        }

        var text:   String
        var voices: Array!{String}
        joinCueLines(ref text, lines.toSlice(), timeAt + 1, blockEnd, ref voices)
        if text.length
        {
            let identifier  = timeAt != blockFirst ? lines[blockFirst] : ""
            var sourceBlock = ""
            var sourceLine  = 0_u64
            if withCueSource
            {
                // The line views borrow `source`. Use their bounds so the separators between
                // lines and all leading or trailing spaces in the cue remain intact.
                let first  = lines[blockFirst]
                let last   = lines[blockEnd - 1]
                let offset = cast(u64, first.buffer - source.buffer)
                let end    = cast(u64, last.buffer - source.buffer) + last.count
                sourceBlock = source[offset until end]
                sourceLine  = blockFirst + 1
            }

            track.appendCue(times.startSeconds, times.endSeconds, text.toString(), voices.toSlice(), identifier, times.settings, sourceBlock, sourceLine)
        }
        else
        {
            track.noteDiscardedCue()
        }

        index = blockEnd
    }
}

private func commaField(line: string, field: u32)->string
{
    var start   = 0_u64
    var current = 0_u32
    for index in line.count
    {
        if line[index] != ','
        {
            continue
        }

        if current == field
        {
            return line[start until index]
        }

        current += 1
        start   = index + 1
    }

    return current == field ? line[start to] : ""
}

private func commaTail(line: string, field: u32)->string
{
    var current = 0_u32
    for index in line.count where line[index] == ','
    {
        if current == field
        {
            return line[index + 1 to]
        }

        current += 1
    }

    return ""
}

private func decodeSubStationAlpha(track: *Track, source: string) fail
{
    let lines      = Tokenize.splitLines(source)
    var inEvents: bool
    var startField = 1_u32
    var endField   = 2_u32
    var textField  = 9_u32
    for raw in lines
    {
        let line = Latin1.trim(raw)
        if line.count and line[0] == '['
        {
            inEvents = Latin1.compare(line, "[Events]", ignoreCase: true) == 0
            continue
        }

        if not inEvents
        {
            continue
        }

        if Utf8.startsWith(line, "Format:", .Latin1NoCase)
        {
            let fields = Tokenize.split(line[7 to], ','_u8)
            for field, index in fields
            {
                let name = Latin1.trim(field)
                if Latin1.compare(name, "Start", ignoreCase: true) == 0
                {
                    startField = cast(u32, index)
                }
                else if Latin1.compare(name, "End", ignoreCase: true) == 0
                {
                    endField = cast(u32, index)
                }
                else if Latin1.compare(name, "Text", ignoreCase: true) == 0
                {
                    textField = cast(u32, index)
                }
            }

            continue
        }

        if not Utf8.startsWith(line, "Dialogue:", .Latin1NoCase)
        {
            continue
        }

        let event = Latin1.trim(line[9 to])
        let start = catch parseTimestamp(commaField(event, startField))
        {
            track.noteDiscardedCue()
            continue
        }

        let end = catch parseTimestamp(commaField(event, endField))
        {
            track.noteDiscardedCue()
            continue
        }

        if end <= start
        {
            track.noteDiscardedCue()
            continue
        }

        var text: String
        stripSubtitleMarkup(ref text, textField ? commaTail(event, textField - 1) : commaField(event, 0))
        if text.length
        {
            track.addCue(start, end, text.toString())
        }
        else
        {
            track.noteDiscardedCue()
        }
    }
}

private func parseLrcTimestamp(text: string)->f64 fail => try parseTimestamp(text)

private func decodeLyric(track: *Track, source: string) fail
{
    let lines = Tokenize.splitLines(source)
    for raw in lines
    {
        var line = Latin1.trim(raw)
        var times: Array!{f64}
        while line.count and line[0] == '['
        {
            let close = Utf8.indexOf(line, "]")
            if close == Swag.U64.Max
            {
                if Utf8.indexOf(line, ":") != Swag.U64.Max
                {
                    track.noteDiscardedCue()
                }

                break
            }

            let stamp = line[1 until close]
            if Utf8.indexOf(stamp, ":") == Swag.U64.Max
            {
                break
            }

            let seconds = catch parseLrcTimestamp(stamp)
            {
                track.noteDiscardedCue()
                line = line[close + 1 to]
                continue
            }

            times.add(seconds)
            line = line[close + 1 to]
        }

        var text: String
        stripSubtitleMarkup(ref text, Latin1.trim(line))
        if text.length
        {
            for start in times
            {
                track.addCue(start, start + 5, text.toString())
            }
        }
        else
        {
            var discarded = times.count
            while discarded
            {
                track.noteDiscardedCue()
                discarded -= 1
            }
        }
    }

    track.sortCues()
    track.closeLyricCues()
}

private func decodeMicroDvd(track: *Track, source: string) fail
{
    var framesPerSecond = 25.0_f64
    let lines = Tokenize.splitLines(source)
    for raw in lines
    {
        let line = Latin1.trim(raw)
        if not line.count or line[0] != '{'
        {
            continue
        }

        if line.count < 6
        {
            track.noteDiscardedCue()
            continue
        }

        let firstClose = Utf8.indexOf(line, "}")
        if firstClose == Swag.U64.Max or firstClose + 1 >= line.count or line[firstClose + 1] != '{'
        {
            track.noteDiscardedCue()
            continue
        }

        let secondClose = Utf8.indexOf(line, "}", firstClose + 2)
        if secondClose == Swag.U64.Max
        {
            track.noteDiscardedCue()
            continue
        }

        let first = catch StrConv.toU64(line[1 until firstClose])
        {
            track.noteDiscardedCue()
            continue
        }

        let last = catch StrConv.toU64(line[firstClose + 2 until secondClose])
        {
            track.noteDiscardedCue()
            continue
        }

        if firstClose == 2 and first == 1 and last == 1
        {
            let declared = catch StrConv.toF64(Latin1.trim(line[secondClose + 1 to])) orelse 0
            if declared > 0
            {
                framesPerSecond = declared
            }

            continue
        }

        if last <= first
        {
            track.noteDiscardedCue()
            continue
        }

        var text = String.from(line[secondClose + 1 to])
        text.replace('|'_rune, "\n")
        var clean: String
        stripSubtitleMarkup(ref clean, text.toString())
        if clean.length
        {
            track.addCue(cast(f64, first) / framesPerSecond, cast(f64, last) / framesPerSecond, clean.toString())
        }
        else
        {
            track.noteDiscardedCue()
        }
    }
}

impl Track
{
    // Borrows the container or file display name.
    #[Swag.NoInline]
    mtd const displayName()->string => .name.toString()

    // Borrows the BCP 47 or container language tag.
    #[Swag.NoInline]
    mtd const languageTag()->string => .language.toString()

    // Copies the display name into caller-owned storage.
    #[Swag.NoInline]
    mtd const copyDisplayName(result: *String)
        where ends result
    {
        result.clear()
        deref result += .name.toString()
    }

    // Copies the language tag into caller-owned storage.
    #[Swag.NoInline]
    mtd const copyLanguageTag(result: *String)
        where ends result
    {
        result.clear()
        deref result += .language.toString()
    }

    // Returns the decoded source syntax.
    #[Swag.NoInline]
    mtd const sourceFormat()->Format => .format

    // Returns the number of timed cues.
    #[Swag.NoInline]
    mtd const cueCount()->u64 => .cues.count

    // Returns the number of malformed or empty cue records the decoder could isolate.
    #[Swag.NoInline]
    mtd const discardedCueCount()->u64 => .discardedCues

    // Records one recognized cue block that cannot be represented in the decoded track.
    internal mtd noteDiscardedCue()
    {
        .discardedCues += 1
    }

    // Borrows one cue, or returns null when `index` is outside the track.
    mtd const cue(index: u64)->maybe *const Cue => index < .cues.count ? ref .cues[index] : null

    // Borrows one cue's text, or returns an empty view when `index` is outside the track.
    #[Swag.NoInline]
    mtd const cueContent(index: u64)->string
    {
        if index >= .cues.count
        {
            return ""
        }

        let cue = .cues[index]
        return .textStorage.toString()[cue.textOffset until cue.textOffset + cue.textLength]
    }

    // Borrows the authored WebVTT identifier line of a cue, excluding the line break.
    //
    // Returns an empty view for a missing identifier or an index outside the track.
    // The view remains valid until the track is modified or destroyed.
    mtd const cueIdentifier(index: u64)->string
    {
        if index >= .cues.count
        {
            return ""
        }

        let cue   = .cues[index]
        let start = cue.textOffset + cue.textLength
        return .textStorage.toString()[start until start + cue.identifierLength]
    }

    // Borrows the authored WebVTT settings after the end timestamp of a cue.
    //
    // Surrounding whitespace is trimmed. Internal spacing, token order and unsupported tokens
    // are preserved. Returns an empty view for missing settings or an index outside the track.
    // The view remains valid until the track is modified or destroyed.
    mtd const cueTimingSettings(index: u64)->string
    {
        if index >= .cues.count
        {
            return ""
        }

        let cue   = .cues[index]
        let start = cue.textOffset + cue.textLength + cue.identifierLength
        return .textStorage.toString()[start until start + cue.timingSettingsLength]
    }

    // Borrows the authored WebVTT cue block from a track opened with `withWebVttSource`.
    //
    // The block contains the optional identifier, timing line and marked-up payload as UTF-8.
    // It preserves whitespace and internal line separators, excluding the final separator.
    // The view remains valid until the track is modified or destroyed. Returns an empty view
    // if the source block was not retained or the index is outside the track.
    mtd const cueSourceBlock(index: u64)->string
    {
        if index >= .cues.count
        {
            return ""
        }

        let cue   = .cues[index]
        let start = cue.textOffset + cue.textLength + cue.identifierLength + cue.timingSettingsLength
        return .textStorage.toString()[start until start + cue.sourceLength]
    }

    // Returns the one-based line of the retained WebVTT cue block, or zero when unavailable.
    mtd const cueSourceLine(index: u64)->u64 => index < .cues.count ? .cues[index].sourceLine : 0

    // Returns the number of WebVTT voice annotations on one cue, in source order.
    //
    // Each non-empty voice start tag contributes an entry, including repeated names. Returns
    // zero for cues without voice annotations and for indices outside the track.
    #[Swag.NoInline]
    mtd const cueVoiceCount(index: u64)->u64 => index < .cues.count ? .cues[index].voiceCount : 0

    // Borrows the UTF-8 annotation of one WebVTT voice start tag.
    //
    // The returned view remains valid until the track is modified or destroyed. Outside the
    // cue or annotation range, returns an empty view. Use [[Video.Subtitle.Track.cueVoiceCount]]
    // to enumerate annotations separately from the cue's plain text.
    #[Swag.NoInline]
    mtd const cueVoice(index, voiceIndex: u64)->string
    {
        if index >= .cues.count or voiceIndex >= .cues[index].voiceCount
        {
            return ""
        }

        let annotation = .voiceAnnotations[.cues[index].firstVoice + voiceIndex]
        return .textStorage.toString()[annotation.offset until annotation.offset + annotation.length]
    }

    // Copies one cue's text into caller-owned storage.
    #[Swag.NoInline]
    mtd const copyCueContent(index: u64, result: *String)
        where ends result
    {
        result.clear()
        if index < .cues.count
        {
            deref result += .cueContent(index)
        }
    }

    // Returns the inclusive start of one cue, or zero outside the track.
    #[Swag.NoInline]
    mtd const cueStartTime(index: u64)->f64 => index < .cues.count ? .cues[index].startSeconds : 0

    // Returns the exclusive end of one cue, or zero outside the track.
    #[Swag.NoInline]
    mtd const cueEndTime(index: u64)->f64 => index < .cues.count ? .cues[index].endSeconds : 0

    // Borrows the UTF-8 bytes for one cue, or returns null outside the track. They remain valid while the track is alive.
    #[Swag.NoInline]
    mtd const cueTextData(index: u64)->maybe [..] const u8
    {
        if index >= .cues.count
        {
            return null
        }

        let cue  = ref .cues[index]
        let text = Slice.asBytes(.textStorage.toSlice())
        return text[cue.textOffset until cue.textOffset + cue.textLength]
    }

    // Returns the UTF-8 byte count for one cue, or zero outside the track.
    #[Swag.NoInline]
    mtd const cueTextLength(index: u64)->u64 => index < .cues.count ? .cues[index].textLength : 0

    // Borrows the display-name bytes. Use [[Video.Subtitle.Track.displayNameLength]] for the size.
    #[Swag.NoInline]
    mtd const displayNameData()->maybe [*] const u8 => .name.buffer

    // Returns the display-name byte count.
    #[Swag.NoInline]
    mtd const displayNameLength()->u64 => .name.length

    // Borrows the language-tag bytes. Use [[Video.Subtitle.Track.languageTagLength]] for the size.
    #[Swag.NoInline]
    mtd const languageTagData()->maybe [*] const u8 => .language.buffer

    // Returns the language-tag byte count.
    #[Swag.NoInline]
    mtd const languageTagLength()->u64 => .language.length

    // Returns the greatest cue end, or zero for an empty track.
    mtd const durationInSeconds()->f64
    {
        var result = 0.0_f64
        for cue in .cues
        {
            result = Math.max(result, cue.endSeconds)
        }

        return result
    }

    private mtd closeLyricCues()
    {
        if .cues.count < 2
        {
            return
        }

        for index in .cues.count - 1 where .cues[index].endSeconds > .cues[index + 1].startSeconds
        {
            .cues[index].endSeconds = .cues[index + 1].startSeconds
        }
    }

    // Creates an empty track for a container decoder.
    func create(name: string = "", language: string = "", format = Format.MatroskaText)->Track
        where result from nothing
    {
        with var result: #returntype
        {
            .name.reserve(17)
            .name += name
            .language.reserve(17)
            .language += language
            .textStorage.reserve(17)
            .format = format
        }

        return result
    }

    // Decodes a subtitle document held in UTF-8 text.
    //
    // `fileName` selects the syntax by extension, with a content fallback for unnamed input.
    // `withWebVttSource` retains the decoded WebVTT cue blocks and their source lines.
    func decode(fileName, source: string, withWebVttSource = false)->Track fail
        where result from nothing
    {
        var result: #returntype
        try Track.decodeInto(ref result, fileName, source, withWebVttSource)
        return result
    }

    // Decodes into caller-owned storage, including across a shared-module boundary.
    //
    // Accepts the source retention option of [[Video.Subtitle.Track.decode]].
    func decodeInto(result: *Track, fileName, source: string, withWebVttSource = false) fail
        where ends result.cues
        where ends result.voiceAnnotations
        where ends result.textStorage
    {
        result.name.clear()
        result.language.clear()
        result.cues.clear()
        result.textStorage.clear()
        result.voiceAnnotations.clear()
        result.discardedCues = 0
        result.textStorage.reserve(17)
        result.format = try inferFormat(fileName, source)
        switch result.format
        {
        case .SubRip:
            try decodeSubRip(result, source)

        case .WebVtt:
            try decodeWebVtt(result, source, withWebVttSource)

        case .SubStationAlpha:
            try decodeSubStationAlpha(result, source)

        case .Lyric:
            try decodeLyric(result, source)

        case .MicroDvd:
            try decodeMicroDvd(result, source)

        case .MatroskaText, .TimedText, .Ttml, .ClosedCaption, .Teletext:
            scope {}
        }

        result.sortCues()
        if result.cues.isEmpty()
        {
            fail InvalidFormatError{"subtitle document has no timed cues"}
        }
    }

    // Loads and decodes a subtitle file.
    //
    // UTF-8, UTF-16, UTF-32, and Windows-1252 are detected from the file bytes. The returned
    // track owns every cue and remains independent of the source file.
    // Accepts the source retention option of [[Video.Subtitle.Track.decode]].
    func load(fileName: string, withWebVttSource = false)->Track fail
    {
        var result: #returntype
        try Track.loadInto(ref result, fileName, withWebVttSource)
        return result
    }

    // Loads into caller-owned storage, avoiding an owning aggregate return at module boundaries.
    //
    // Accepts the source retention option of [[Video.Subtitle.Track.load]].
    func loadInto(result: *Track, fileName: string, withWebVttSource = false) fail
        where ends result.cues
        where ends result.voiceAnnotations
        where ends result.name
        where ends result.textStorage
    {
        let bytes    = try File.readAllBytes(fileName)
        let encoding = Text.detectEncoding(bytes.toSlice())
        let start    = Text.hasBom(bytes.toSlice(), encoding) ? Text.bomLength(encoding) : 0
        if not Text.looksLikeText(bytes.toSlice()[start to], encoding)
        {
            fail InvalidFormatError{"subtitle file does not contain readable text"}
        }

        let source = Text.decode(bytes.toSlice()[start to], encoding)
        try Track.decodeInto(result, fileName, source.toString(), withWebVttSource)
        result.name.clear()
        result.name.reserve(17)
        result.name += Path.fileNameWithoutExtension(fileName) orelse ""
    }

    // Loads a track whose lifetime remains owned by the video module.
    //
    // A successful call returns a non-null pointer. Call [[Video.Subtitle.Track.destroy]] when the
    // track is no longer needed. Accepts the source retention option of [[Video.Subtitle.Track.load]].
    #[Swag.NoInline]
    func loadOwned(fileName: string, withWebVttSource = false)->*Track fail
    {
        let allocator   = unwrap (Swag.getContext().defaultAllocator orelse Swag.getContext().allocator)
        with let result = Memory.new!{Track}(allocator)
        {
            .allocationAllocator = allocator
            .name.setAllocator(allocator)
            .language.setAllocator(allocator)
            .cues.setAllocator(allocator)
            .textStorage.setAllocator(allocator)
            .voiceAnnotations.setAllocator(allocator)
        }

        defer #fail Memory.delete(result, allocator)
        try Track.loadInto(result, fileName, withWebVttSource)
        return result
    }

    // Releases a track returned by [[Video.Subtitle.Track.loadOwned]].
    #[Swag.NoInline]
    func destroy(track: *Track)
        where ends track
        where drops Track
    {
        let allocator = track.allocationAllocator
        if allocator
        {
            Memory.delete(track, allocator)
        }
        else
        {
            Memory.delete(track)
        }
    }

    // Appends one decoded cue.
    //
    // Empty text, non-finite times, and non-positive ranges are ignored. Call
    // [[Video.Subtitle.Track.sortCues]] after appending container cues that are not already ordered.
    mtd addCue(startSeconds, endSeconds: f64, text: string)
        where ends .cues
        where ends .voiceAnnotations
        where ends .textStorage
    {
        let noVoices = Array!{String}{}
        .appendCue(startSeconds, endSeconds, text, noVoices.toSlice())
    }

    // Appends what a screen showed, or extends the last cue when it goes on with the same text.
    internal mtd addShownCue(startSeconds, endSeconds: f64, text: string)
        where ends .cues
        where ends .voiceAnnotations
        where ends .textStorage
    {
        if not .cues.isEmpty() and
           .cues.back().endSeconds == startSeconds and
           .cueContent(.cues.count - 1) == text
        {
            .cues.backPtr().endSeconds = endSeconds
            return
        }

        .addCue(startSeconds, endSeconds, text)
    }

    // Names the track and its syntax once it is known to hold something.
    internal mtd describe(name: string, format: Format)
        where ends .name
    {
        .name   = name
        .format = format
    }

    private mtd appendCue(startSeconds, endSeconds: f64, text: string, voices: [..] const String, identifier: string = "", timingSettings: string = "", sourceBlock: string = "", sourceLine = 0_u64)
    {
        if not text.count or
           not Math.isFinite(startSeconds) or
           not Math.isFinite(endSeconds) or
           startSeconds < 0 or
           endSeconds <= startSeconds
        {
            .noteDiscardedCue()
            return
        }

        var cue: Cue
        cue.startSeconds         = startSeconds
        cue.endSeconds           = endSeconds
        cue.textOffset           = .textStorage.length
        cue.textLength           = text.count
        cue.identifierLength     = identifier.count
        cue.timingSettingsLength = timingSettings.count
        cue.sourceLength         = sourceBlock.count
        cue.sourceLine           = sourceLine
        cue.firstVoice           = .voiceAnnotations.count
        cue.voiceCount           = voices.count
        .cues.add(cue)
        .textStorage += text
        .textStorage += identifier
        .textStorage += timingSettings
        .textStorage += sourceBlock
        for ref voice in voices
        {
            .voiceAnnotations.add(VoiceAnnotation{.textStorage.length, voice.length})
            .textStorage += voice.toString()
        }
    }

    // Appends one UTF-8 cue payload supplied by a container.
    //
    // ASS and SSA containers prepend event fields which are not presentation text; this method
    // removes those fields together with inline markup before retaining the cue.
    mtd addEncodedCue(startSeconds, endSeconds: f64, text: string)
        where ends .cues
        where ends .voiceAnnotations
        where ends .textStorage
    {
        let content = .format == .SubStationAlpha ? commaTail(text, 7) : text
        var clean: String
        stripSubtitleMarkup(ref clean, content)
        if not clean.isEmpty()
        {
            .addCue(startSeconds, endSeconds, clean.toString())
        }
        else
        {
            .noteDiscardedCue()
        }
    }

    // Appends one WebVTT cue whose identifier and settings a container stores apart from its payload.
    internal mtd addWebVttCue(startSeconds, endSeconds: f64, payload, identifier, timingSettings: string)
        where ends .cues
        where ends .voiceAnnotations
        where ends .textStorage
    {
        var text:   String
        var voices: Array!{String}
        stripSubtitleMarkup(ref text, payload, ref voices)
        .appendCue(startSeconds, endSeconds, text.toString(), voices.toSlice(), identifier, Latin1.trim(timingSettings))
    }

    // Orders cues by start time and then by end time.
    mtd sortCues()
    {
        // Most tracks are written in order.
        for index in .cues.count
        {
            if index and compareCues(.cues[index - 1], .cues[index]) > 0
            {
                .cues.sort(ref compareCues)
                return
            }
        }
    }

    // Returns the visible text and the next point at which it can change.
    mtd const presentationAt(seconds: f64)->Presentation
    {
        var result: #returntype
        result.nextChangeSeconds = .copyPresentationAt(seconds, ref result.text)
        return result
    }

    // Copies the active cue text into caller-owned storage and returns the next transition.
    #[Swag.NoInline]
    mtd const copyPresentationAt(seconds: f64, result: *String)->f64
        where ends result
    {
        result.clear()
        result.reserve(17)
        var nextChange = Swag.F64.Inf
        for cue, index in .cues
        {
            if cue.startSeconds > seconds
            {
                nextChange = Math.min(nextChange, cue.startSeconds)
                break
            }

            if cue.endSeconds <= seconds
            {
                continue
            }

            if not result.isEmpty()
            {
                result.append('\n'_rune)
            }

            deref result += .cueContent(index)
            nextChange   = Math.min(nextChange, cue.endSeconds)
        }

        return nextChange
    }
}

//! Format: Timed Text Markup Language documents, W3C TTML 1 and 2, and the IMSC and EBU-TT-D profiles of it.
//! Supported: The text and the times of paragraphs and spans, nested, in parallel or in sequence, in clock, offset, frame and tick expressions. White space is collapsed unless `xml:space` keeps it. Ruby text follows its base in parentheses.
//! Not supported: Other styles, regions and their own times, animation, images, and documents with a document type declaration.
//! Role: This file turns one document into plain text cues. The container places them on its timeline.
//
#global internal
#global #[Swag.StrictSafety]
#global namespace Subtitle

using Core, Core.Errors

private const MaxTtmlDepth    = 64_u64
private const MaxTtmlCues     = 64 * 1024_u64
private const MaxTtmlStyles   = 256_u64
private const MaxTtmlRuns     = 1024_u64     // Of one paragraph.
private const MaxTtmlText     = 16 * 1024 * 1024_u64     // A long run can show in many cues of its paragraph.
private const MaxTtmlEntity   = 12_u64
private const CollapsibleByte = 1_u8     // Stands for white space to collapse. XML has no such character.

// One cue of a document, in seconds on its own timeline.
struct TtmlCue
{
    start, end: f64
    text:       String
}

private enum TtmlElement
{
    Skipped     // Its content is not shown.
    Root
    Body
    Division
    Paragraph
    Span
    Break
}

// The part of an element in a ruby annotation, which `tts:ruby` states.
private enum TtmlRuby
{
    None
    Container
    TextContainer
    Text
    Delimiter     // Its content sets the text apart where ruby cannot be placed, as here.
}

private func rubyOf(value: string)->TtmlRuby
{
    switch value
    {
    case "container":     return .Container
    case "textContainer": return .TextContainer
    case "text":          return .Text
    case "delimiter":     return .Delimiter
    }

    return .None
}

// A style that states a part of a ruby annotation.
private struct TtmlStyle
{
    id:   String
    ruby: TtmlRuby
}

// What the root element states about time expressions.
private struct TtmlClock
{
    frameRate: f64 = 30
    tickRate:  f64 = 1
}

private impl TtmlClock
{
    // Reads a non-negative decimal number.
    func number(text: string)->f64 fail
    {
        const MaxDigits = 32_u64
        var points: u64
        for value in text
        {
            points += value == '.' ? 1_u64 : 0
            if value != '.' and not Latin1.isDigit(value)
            {
                fail InvalidFormatError{"TTML time expression is not a number"}
            }
        }

        if not text.count or
           text.count > MaxDigits or
           points > 1 or
           text[0] == '.' or
           text[text.count - 1] == '.'
        {
            fail InvalidFormatError{"TTML time expression is not a number"}
        }

        return try StrConv.toF64(text)
    }

    // Reads `hh:mm:ss`, with a fraction or a frame number, or a number followed by its unit.
    mtd const seconds(expression: string)->f64 fail
    {
        let text  = Latin1.trim(expression)
        let parts = Tokenize.split(text, ':'_u8)
        if parts.count == 3 or parts.count == 4
        {
            let whole = try number(parts[0]) * 3600 + try number(parts[1]) * 60 + try number(parts[2])
            return parts.count == 3 ? whole : whole + try number(parts[3]) / .frameRate
        }

        const Units = [
            {name: "ms", seconds: 0.001},
            {name: "h",  seconds: 3600.0},
            {name: "m",  seconds: 60.0},
            {name: "s",  seconds: 1.0}]
        for unit in Units where Utf8.endsWith(text, unit.name)
        {
            return try number(text[until text.count - unit.name.count]) * unit.seconds
        }

        if Utf8.endsWith(text, "f")
        {
            return try number(text[until text.count - 1]) / .frameRate
        }

        if Utf8.endsWith(text, "t")
        {
            return try number(text[until text.count - 1]) / .tickRate
        }

        fail InvalidFormatError{"TTML time expression has no known unit"}
    }

    // Takes the parameters of the root element.
    func create(tag: TtmlTag)->TtmlClock fail
    {
        var result: #returntype
        let frames = tag.attribute("frameRate")
        let ticks  = tag.attribute("tickRate")
        if frames.count
        {
            result.frameRate = try number(Latin1.trim(frames))
            result.tickRate  = result.frameRate
        }

        // The factor is `numerator denominator`, with a colon in the first edition.
        let factor = Latin1.trim(tag.attribute("frameRateMultiplier"))
        if factor.count
        {
            var terms = [1.0_f64, 1]
            var count: u64
            for term in Tokenize.splitAny(factor, [' '_rune, ':'_rune])
            {
                if count == terms.count
                {
                    fail InvalidFormatError{"TTML frame rate factor is invalid"}
                }

                terms[count] = try number(term)
                count        += 1
            }

            if not terms[1]
            {
                fail InvalidFormatError{"TTML frame rate factor is invalid"}
            }

            result.frameRate *= terms[0] / terms[1]
        }

        if ticks.count
        {
            result.tickRate = try number(Latin1.trim(ticks))
        }

        if not result.frameRate or not result.tickRate
        {
            fail InvalidFormatError{"TTML document states a zero clock rate"}
        }

        return result
    }
}

// Returns `name` without its namespace prefix.
private func localName(name: string)->string
{
    let colon = Utf8.indexOf(name, ":")
    return colon == Swag.U64.Max ? name : name[colon + 1 to]
}

private func isXmlSpace(value: u8)->bool => value == ' ' or value == '\t' or value == '\n' or value == '\r'

// A tag of the document, which borrows its text.
private struct TtmlTag
{
    name:       string     // With its prefix.
    attributes: string
    isEnd:      bool
    isEmpty:    bool     // It closes itself.
}

private impl TtmlTag
{
    // Returns the undecoded value of the attribute with this local name, or an empty string.
    mtd const attribute(name: string)->string
        where result from .attributes
    {
        var rest = .attributes
        for
        {
            let equal = Utf8.indexOf(rest, "=")
            if equal == Swag.U64.Max
            {
                return ""
            }

            let key   = Latin1.trim(rest[until equal])
            let value = Latin1.trim(rest[equal + 1 to])
            if not value.count
            {
                return ""
            }

            let closing = Utf8.indexOf(value[1 to], value[0] == '\'' ? "'" : "\"")
            if closing == Swag.U64.Max
            {
                return ""
            }

            if localName(key) == name
            {
                return value[1 until 1 + closing]
            }

            rest = value[closing + 2 to]
        }

        return ""
    }
}

// Shows a piece of the text of one paragraph from `start` until `end`.
private struct TtmlRun
{
    start, end:    f64
    offset, count: u64
}

private struct TtmlScope
{
    name:         String
    element:      TtmlElement
    start, end:   f64
    childStart:   f64      // Where the times of the next child count from.
    inSequence:   bool     // Children follow each other.
    keepsSpace:   bool
    ruby:         TtmlRuby
    hasDelimiter: bool     // The document sets the ruby text of this element apart itself.
    isBracketed:  bool     // A parenthesis is open.
}

// Reads one document.
private struct TtmlReader
{
    source: String
    at:     u64
    clock:  TtmlClock
    scopes: Array!{TtmlScope}
    styles: Array!{TtmlStyle}
    text:   String     // Decoded text of the open paragraph.
    runs:   Array!{TtmlRun}
    cues:   Array!{TtmlCue}
    shown:  u64     // Bytes read for all the cues.
}

private impl TtmlReader
{
    // Moves past `mark`, and returns what precedes it.
    mtd takeUntil(mark: string)->string fail
        where result from .source
    {
        let source = .source.toString()
        let found  = Utf8.indexOf(source[.at to], mark)
        if found == Swag.U64.Max
        {
            fail InvalidFormatError{"TTML document is truncated"}
        }

        let result = source[.at until .at + found]
        .at += found + mark.count
        return result
    }

    // Reads a tag, whose opening bracket has been read.
    mtd readTag()->TtmlTag fail
        where result from .source
    {
        let begin = .at
        var quote: u8
        while .at < .source.length and (quote or .source[.at] != '>')
        {
            let value = .source[.at]
            if quote
            {
                quote = value == quote ? 0_u8 : quote
            }
            else if value == '"' or value == '\''
            {
                quote = value
            }

            .at += 1
        }

        if .at == .source.length
        {
            fail InvalidFormatError{"TTML document is truncated"}
        }

        var content = .source.toString()[begin until .at]
        var result  = TtmlTag{name: "", attributes: ""}
        .at += 1
        if Utf8.startsWith(content, "/")
        {
            result.isEnd = true
            content      = content[1 to]
        }
        else if Utf8.endsWith(content, "/")
        {
            result.isEmpty = true
            content        = content[until content.count - 1]
        }

        var length: u64
        while length < content.count and not isXmlSpace(content[length])
        {
            length += 1
        }

        if not length
        {
            fail InvalidFormatError{"TTML tag has no name"}
        }

        result.name       = content[until length]
        result.attributes = content[length to]
        return result
    }

    // Adds one character to the open paragraph.
    mtd addRune(c: rune)
        where ends .text
    {
        let level = .scopes.backPtr()
        if level.element != .Paragraph and level.element != .Span
        {
            return
        }

        if not level.keepsSpace and c < 128 and isXmlSpace(cast(u8, c))
        {
            .text.append(CollapsibleByte)
        }
        else if c >= ' ' or c == '\n' or c == '\t'
        {
            .text.append(c)
        }
    }

    // Reads what an ampersand starts.
    mtd readReference()->rune fail
    {
        let source = .source.toString()
        let limit  = Math.min(.at + MaxTtmlEntity, .source.length)
        let end    = Utf8.indexOf(source[.at until limit], ";")
        if end == Swag.U64.Max
        {
            fail InvalidFormatError{"TTML character reference is not closed"}
        }

        let name = source[.at until .at + end]
        .at += end + 1
        switch name
        {
        case "amp":  return '&'
        case "lt":   return '<'
        case "gt":   return '>'
        case "quot": return '"'
        case "apos": return '\''
        }

        if name.count < 2 or name[0] != '#'
        {
            fail InvalidFormatError{"TTML document uses an unknown entity"}
        }

        let isHex  = name[1] == 'x'
        let digits = name[isHex ? 2 : 1 to]
        var code: u32
        for digit in digits
        {
            let value = Latin1.isDigit(digit) ? cast(u32, digit) - '0' :
                        isHex and digit >= 'a' and digit <= 'f' ? cast(u32, digit) - 'a' + 10 :
                        isHex and digit >= 'A' and digit <= 'F' ? cast(u32, digit) - 'A' + 10 : 99
            if value == 99 or code > 0x10FFFF
            {
                fail InvalidFormatError{"TTML character reference is not a number"}
            }

            code = code * (isHex ? 16_u32 : 10) + value
        }

        if not digits.count or not code or code > 0x10FFFF or code >= 0xD800 and code < 0xE000
        {
            fail InvalidFormatError{"TTML character reference names no character"}
        }

        return cast(rune, code)
    }

    // Adds text without references to the open paragraph.
    mtd addText(literal: string) fail
        where ends .runs
        where ends .text
    {
        let begin = .text.length
        var index: u64
        while index < literal.count
        {
            let {c, eat} = Utf8.decodeRune(literal[index to])
            if not eat
            {
                fail InvalidFormatError{"TTML document is truncated"}
            }

            .addRune(c)
            index += eat
        }

        try .addRun(begin)
    }

    // Adds the text up to the next tag to the open paragraph.
    mtd readText() fail
        where ends .runs
        where ends .text
    {
        let begin = .text.length
        while .at < .source.length and .source[.at] != '<'
        {
            if .source[.at] == '&'
            {
                .at += 1
                .addRune(try .readReference())
                continue
            }

            let {c, eat} = Utf8.decodeRune(.source.toString()[.at to])
            if not eat
            {
                fail InvalidFormatError{"TTML document is truncated"}
            }

            .addRune(c)
            .at += eat
        }

        try .addRun(begin)
    }

    // Shows the text added since `begin` as long as the innermost element.
    mtd addRun(begin: u64) fail
        where ends .runs
    {
        let level = .scopes.backPtr()
        if .text.length == begin or level.end <= level.start
        {
            return
        }

        if .runs.count == MaxTtmlRuns
        {
            fail UnsupportedFormatError{"TTML paragraph has too many parts"}
        }

        .runs.add({level.start, level.end, begin, .text.length - begin})
    }

    // Returns what the paragraph shows at one time.
    mtd const textAt(seconds: f64)->String
    {
        var result: #returntype
        var spaced: bool
        for run in .runs where run.start <= seconds and seconds < run.end
        {
            for value in .text.toString()[run.offset until run.offset + run.count]
            {
                if value == CollapsibleByte
                {
                    spaced = true
                    continue
                }

                let last = result.isEmpty() ? '\n'_u8 : result[result.length - 1]
                if spaced and value != '\n' and last != '\n' and last != ' '
                {
                    result.append(' '_u8)
                }

                spaced = false
                result.append(value)
            }
        }

        return result
    }

    // Turns the paragraph into cues, one for each time its text changes.
    mtd closeParagraph() fail
        where ends .cues
        where ends .runs
        where ends .text
    {
        var changes: Array!{f64}
        for run in .runs
        {
            changes.add([run.start, run.end])
        }

        changes.sort()
        var last: maybe *TtmlCue
        for index in 1_u64 until changes.count where changes[index] > changes[index - 1]
        {
            .shown += .text.length
            if .cues.count == MaxTtmlCues or .shown > MaxTtmlText
            {
                fail UnsupportedFormatError{"TTML document holds too much text"}
            }

            var shown = .textAt(changes[index - 1])
            if not Latin1.trim(shown.toString()).count
            {
                continue
            }

            if last and last.end == changes[index - 1] and last.text == shown
            {
                last.end = changes[index]
                continue
            }

            .cues.add({changes[index - 1], changes[index], #move shown})
            last = .cues.backPtr()
        }

        .runs.clear()
        .text.clear()
    }

    // Tells what an element stands for inside the innermost one.
    mtd const elementOf(name: string)->TtmlElement fail
    {
        if .scopes.isEmpty()
        {
            if name != "tt"
            {
                fail InvalidFormatError{"TTML document has another root element"}
            }

            return .Root
        }

        let parent = .scopes.back().element
        switch name
        {
        case "body": return parent == .Root ? .Body : .Skipped
        case "div":  return parent == .Body or parent == .Division ? .Division : .Skipped
        case "p":    return parent == .Body or parent == .Division ? .Paragraph : .Skipped
        case "span": return parent == .Paragraph or parent == .Span ? .Span : .Skipped
        case "br":   return parent == .Paragraph or parent == .Span ? .Break : .Skipped
        }

        return .Skipped
    }

    // Tells the part that a tag, or a style it names, gives to its element in a ruby annotation.
    mtd const rubyPart(tag: TtmlTag)->TtmlRuby
    {
        let stated = tag.attribute("ruby")
        if stated.count
        {
            return rubyOf(stated)
        }

        // The last name wins.
        var result: #returntype
        var rest = tag.attribute("style")
        while rest.count
        {
            let space = Utf8.indexOf(rest, " ")
            let name  = rest[until Math.min(space, rest.count)]
            for style in .styles where style.id == name
            {
                result = style.ruby
            }

            rest = space == Swag.U64.Max ? "" : rest[space + 1 to]
        }

        return result
    }

    // Adds one punctuation or line-break byte to the innermost timed run.
    mtd addByteRun(value: u8) fail
        where ends .runs
        where ends .text
    {
        let begin = .text.length
        .text.append(value)
        try .addRun(begin)
    }

    // Sets the ruby text of the innermost element apart from its base, unless delimiters do.
    mtd openRuby() fail
        where ends .runs
        where ends .text
    {
        if .scopes.count < 2
        {
            return
        }

        let parent = ref .scopes[.scopes.count - 2]
        let level  = .scopes.backPtr()
        if level.element != .Span
        {
            return
        }

        if level.ruby == .Delimiter
        {
            parent.hasDelimiter = true
        }
        else if level.ruby == .Text and not parent.hasDelimiter and not parent.isBracketed
        {
            // The texts of one container share the parentheses.
            let holder = parent.ruby == .TextContainer ? parent : level
            holder.isBracketed = true
            try .addByteRun('(')
        }
    }

    mtd open(tag: TtmlTag) fail
        where ends .runs
        where ends .scopes
        where ends .styles
        where ends .text
    {
        if .scopes.count == MaxTtmlDepth
        {
            fail UnsupportedFormatError{"TTML document nests too many elements"}
        }

        var level = TtmlScope{name: String.from(tag.name), element: try .elementOf(localName(tag.name)), end: Swag.F64.Inf}
        if level.element == .Root
        {
            .clock = try TtmlClock.create(tag)
        }

        if not .scopes.isEmpty()
        {
            let parent = .scopes.backPtr()
            level.keepsSpace = parent.keepsSpace
            if level.element != .Skipped
            {
                let begin = tag.attribute("begin")
                let end   = tag.attribute("end")
                let span  = tag.attribute("dur")
                level.start = parent.childStart + (begin.count ? try .clock.seconds(begin) : 0.0)
                level.end   = parent.end

                // Without a duration, an element of a sequence does not last.
                if parent.inSequence and not end.count and not span.count
                {
                    level.end = level.start
                }

                if end.count
                {
                    level.end = Math.min(level.end, parent.childStart + try .clock.seconds(end))
                }

                if span.count
                {
                    level.end = Math.min(level.end, level.start + try .clock.seconds(span))
                }
            }
        }

        let space = tag.attribute("space")
        level.keepsSpace = space.count ? space == "preserve" : level.keepsSpace
        level.childStart = level.start
        level.inSequence = tag.attribute("timeContainer") == "seq"
        level.ruby       = .rubyPart(tag)
        if localName(tag.name) == "style" and level.ruby != .None and .styles.count < MaxTtmlStyles
        {
            .styles.add({String.from(tag.attribute("id")), level.ruby})
        }

        let isBreak = level.element == .Break
        .scopes.add(#move level)
        try .openRuby()
        if isBreak
        {
            try .addByteRun('\n'_u8)
        }
    }

    mtd close(name: string) fail
        where ends .cues
        where ends .runs
        where ends .scopes
        where ends .text
    {
        if .scopes.isEmpty() or .scopes.back().name != name
        {
            fail InvalidFormatError{"TTML document closes an element that is not open"}
        }

        let element = .scopes.back().element
        let end     = .scopes.back().end
        if .scopes.back().isBracketed
        {
            try .addByteRun(')')
        }

        .scopes.removeBack()
        if element == .Paragraph
        {
            try .closeParagraph()
        }

        if not .scopes.isEmpty() and element != .Skipped
        {
            let parent = .scopes.backPtr()
            if parent.inSequence
            {
                parent.childStart = end
            }
        }
    }

    // Reads the document up to the end of its root element. Images can follow it in a container.
    mtd read() fail
    {
        for
        {
            if .scopes.isEmpty()
            {
                discard try .takeUntil("<")
            }
            else
            {
                try .readText()
                if .at == .source.length
                {
                    fail InvalidFormatError{"TTML document is truncated"}
                }

                .at += 1
            }

            let rest = .source.toString()[.at to]
            if Utf8.startsWith(rest, "?")
            {
                discard try .takeUntil("?>")
                continue
            }

            if Utf8.startsWith(rest, "!--")
            {
                discard try .takeUntil("-->")
                continue
            }

            if Utf8.startsWith(rest, "![CDATA[") and not .scopes.isEmpty()
            {
                .at += "![CDATA[".count
                try .addText(try .takeUntil("]]>"))
                continue
            }

            if Utf8.startsWith(rest, "!")
            {
                fail UnsupportedFormatError{"TTML document has a document type declaration"}
            }

            let tag = try .readTag()
            if not tag.isEnd
            {
                try .open(tag)
            }

            if tag.isEnd or tag.isEmpty
            {
                try .close(tag.name)
                if .scopes.isEmpty()
                {
                    return
                }
            }
        }
    }
}

// Reads the cues of the document that `bytes` start with, in the order it lists their paragraphs.
func readTtml(bytes: [..] const u8)->Array!{TtmlCue} fail
{
    var encoding = Text.Encoding.Utf8
    for candidate in [Text.Encoding.Utf16Be, .Utf16Le] where Text.hasBom(bytes, candidate)
    {
        encoding = candidate
    }

    let mark     = Text.hasBom(bytes, encoding) ? Text.bomLength(encoding) : 0
    var document = Text.decode(bytes[mark to], encoding)
    var reader   = TtmlReader{source: #move document}
    try reader.read()
    return #move reader.cues
}

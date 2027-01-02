#global internal
#global namespace Viewers.Notebook

using Core

private func readControlTag(scan: *Package.Scanner, token: *Package.Token, kind: Package.TokenKind, name: string)->bool
{
    while scan.next(token)
    {
        if token.kind == .Text and not Latin1.trim(token.text).count
        {
            continue
        }

        return token.kind == kind and token.name == name and not token.empty
    }

    return false
}

// Jupyter's classic toolbar examples use an empty icon inside a button. Only whole class names
// from that toolbar select a fixed label. The original element and its attributes stay inert.
private func toolbarControl(source: string)->struct {label: string, length: u64}
{
    const ControlLimit = 1024_u64
    const Close        = "</button>"
    if not Utf8.startsWith(source, "<button")
    {
        return {label: "", length: 0}
    }

    let end = Utf8.indexOf(source[until Math.min(source.count, ControlLimit)], Close)
    if end == Swag.U64.Max
    {
        return {label: "", length: 0}
    }

    let length = end + Close.count
    var scan   = Package.Scanner.create(source[until length])
    var token: Package.Token
    if not readControlTag(ref scan, ref token, .Start, "button") or
       not readControlTag(ref scan, ref token, .Start, "i")
    {
        return {label: "", length: 0}
    }

    var label: string = ""
    let labels        = texts()
    let classes       = Tokenize.splitAny(token.attribute("class") orelse "", [' '_rune, '\t'_rune, '\r'_rune, '\n'_rune, '\f'_rune])
    for name in classes
    {
        switch name
        {
        case "fa-play", "icon-step-forward": label = labels.ui_InlineRun
        case "fa-stop", "icon-stop":         label = labels.ui_InlineStop
        case "fa-repeat", "icon-repeat":     label = labels.ui_InlineRestart
        }
    }

    if not label.count or
       not readControlTag(ref scan, ref token, .End, "i") or
       not readControlTag(ref scan, ref token, .End, "button") or
       scan.offset != length
    {
        return {label: "", length: 0}
    }

    return {label, length}
}

private func markerEnd(source: string, start: u64)->u64
{
    let marker = source[start]
    var end    = start + 1
    while end < source.count and source[end] == marker
    {
        end += 1
    }

    return end
}

// The direct Markdown image form is resolved against its own cell's attachment dictionary.
private func attachmentImage(source: string)->struct {alt: string, name: string, length: u64}
{
    let result: #returntype = {alt: "", name: "", length: 0}
    const Destination = "](attachment:"
    if not Utf8.startsWith(source, "![")
    {
        return result
    }

    let close = Utf8.indexOf(source, ']'_rune, 2)
    if close == Swag.U64.Max or not Utf8.startsWith(source[close to], Destination)
    {
        return result
    }

    let alt = source[2 until close]
    for character in alt where character == '[' or character == '\\' or character == '<' or character == '>'
    {
        return result
    }

    let start = close + Destination.count
    let end   = Utf8.indexOf(source, ')'_rune, start)
    if end == Swag.U64.Max or end == start or end - start > 512
    {
        return result
    }

    return {alt: alt, name: source[start until end], length: end + 1}
}

private func openAttachments(reader: *Serialization.Read.Json, source: string)->bool fail
{
    if not source.count or source[0] != '{'
    {
        return false
    }

    try reader.startRead(source)
    try reader.beginSection(.Unordered)
    return true
}

// The position past the run that closes the code span opened at `start`, or zero when none does.
private func codeSpanEnd(line: string, start: u64)->u64
{
    let open  = markerEnd(line, start)
    var index = open
    while index < line.count
    {
        if line[index] != '`'
        {
            index += 1
            continue
        }

        let end = markerEnd(line, index)
        if end - index == open - start
        {
            return end
        }

        index = end
    }

    return 0
}

// The reader keeps a code span literal only when no construct opened before it can consume one of
// its backticks. Otherwise the rest of the span would be read as prose, so it stays escaped.
private func isLiteralSpan(line: string, start, end: u64, openers: string)->bool
{
    let content = line[start until end]
    for value in openers
    {
        if Utf8.contains(content, value)
        {
            return false
        }
    }

    // A table splits its cells without regard for backticks, which leaves the parts of a span as prose.
    if Utf8.contains(content, '|'_rune) and (Utf8.contains(content, '<'_rune) or Utf8.contains(content, '['_rune))
    {
        return false
    }

    // A bare address runs up to the next space, backticks included.
    var token = start
    while token and not Latin1.isSpace(line[token - 1])
    {
        token -= 1
    }

    if Utf8.contains(line[token until start], "http")
    {
        return false
    }

    // A heading drops its closing hashes and identifier before reading its text.
    return not Utf8.startsWith(Latin1.trim(line), "#") or
           not Utf8.contains(content, '#'_rune) and not Utf8.contains(content, '{'_rune)
}

func markdownSafe(source, attachments: string, rasters: *SavedRasterBudget)->String
{
    // Code reaches the reader byte for byte, since nothing there is interpreted. The remaining
    // source bytes take inert Markdown escapes, and a leading quote marker keeps its role.
    var reader:      Serialization.Read.Json
    let hasAttachments     = catch openAttachments(ref reader, attachments) orelse false
    var attachmentAttempts = 32_u32
    var omittedAttachment  = false
    var result:      #returntype
    var previousEnd, fenceLength: u64
    var fenceMarker: u8
    var mathClose:   string = ""

    // What the current paragraph left open: emphasis and math openers, and an unpaired backtick.
    var openers:  String
    var unpaired: bool
    for line in Tokenize.splitLines(source)
    {
        let lineStart = cast(u64, line.buffer - source.buffer)
        result      += source[previousEnd until lineStart]
        previousEnd = lineStart + line.count

        let trimmed = Latin1.trim(line)
        let length  = trimmed.count and (trimmed[0] == '`' or trimmed[0] == '~') ? markerEnd(trimmed, 0) : 0
        if fenceLength
        {
            if length >= fenceLength and trimmed[0] == fenceMarker and not Latin1.trim(trimmed[length to]).count
            {
                fenceLength = 0
            }

            result += line
            continue
        }

        var inMath = mathClose.count != 0
        if inMath
        {
            if Utf8.contains(trimmed, mathClose)
            {
                mathClose = ""
            }
        }
        else if length >= 3
        {
            fenceMarker = trimmed[0]
            fenceLength = length
            result      += line
            continue
        }
        else if Utf8.startsWith(trimmed, "$$") or Utf8.startsWith(trimmed, "\\[")
        {
            inMath = true
            let close = trimmed[0] == '$' ? "$$" : "\\]"
            if not Utf8.contains(trimmed[2 to], close)
            {
                mathClose = close
            }
        }

        if not trimmed.count
        {
            openers.clear()
            unpaired = false
        }

        var quoteEnd = 0_u64
        while quoteEnd < line.count and (line[quoteEnd] == '>' or Latin1.isSpace(line[quoteEnd]))
        {
            quoteEnd += 1
        }

        result += line[until quoteEnd]
        var index = quoteEnd
        var escapedSpanEnd: u64
        var escaped = false
        while index < line.count
        {
            let value = line[index]
            if value == '`' and not escaped and index >= escapedSpanEnd
            {
                let open = markerEnd(line, index)
                let end  = codeSpanEnd(line, index)
                if not end
                {
                    unpaired = true
                }
                else if not inMath and not unpaired and isLiteralSpan(line, index, end, openers.toString())
                {
                    // The cells of a split span pair their backticks differently from this line.
                    unpaired = unpaired or Utf8.contains(line[index until end], '|'_rune)
                    result   += line[index until end]
                    index    = end
                    continue
                }
                else
                {
                    unpaired       = unpaired or Utf8.contains(line[index until end], '|'_rune)
                    escapedSpanEnd = end
                }

                result += line[index until open]
                index  = open
                continue
            }

            if not escaped and index >= escapedSpanEnd
            {
                switch value
                {
                case '*', '~', '^', '$':
                    openers += value
                case '_':
                    if not index or not Latin1.isLetterOrDigit(line[index - 1])
                    {
                        openers += value
                    }
                case '=':
                    if Utf8.startsWith(line[index to], "==")
                    {
                        openers += value
                    }
                }

                if value == '<'
                {
                    let control = toolbarControl(line[index to])
                    if control.length
                    {
                        result += Format.toString("“%”", control.label)
                        index  += control.length
                        continue
                    }
                }
                else if value == '!'
                {
                    let image = attachmentImage(line[index to])
                    if image.length
                    {
                        if hasAttachments and attachmentAttempts
                        {
                            attachmentAttempts -= 1
                            if let bundle = catch reader.objectPropertySource(image.name) orelse null
                            {
                                let markup = rasters.renderAttachment(bundle, image.alt)
                                if not markup.isEmpty()
                                {
                                    result += markup
                                    index  += image.length
                                    continue
                                }
                            }
                        }

                        omittedAttachment = true
                    }
                }
            }

            switch value
            {
            case '<': result += "&lt;"
            case '>': result += "&gt;"
            // A bracket written as an entity cannot open a link, nor display math at a line start.
            case '[': result += escaped ? "[" : "&#91;"
            case ']': result += "\\]"
            case '!': result += "\\!"
            default:  result += value
            }

            if value == '\\' and not escaped and Utf8.startsWith(line[index to], "\\(")
            {
                openers += ")"
            }

            escaped = value == '\\' and not escaped
            index   += 1
        }
    }

    result += source[previousEnd to]

    // A block left open would take the next cell with it, and change what is code there.
    if fenceLength
    {
        result += "\n"
        for _ in fenceLength
        {
            result += fenceMarker
        }
    }
    else if mathClose.count
    {
        result += "\n"
        result += mathClose
    }

    if omittedAttachment
    {
        result += Format.toString("\n\n*%*", texts().ui_AttachmentOmitted)
    }

    return result
}

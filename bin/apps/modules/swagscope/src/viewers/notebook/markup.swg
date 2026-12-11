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
private func toolbarControl(source: string)->{label: string, length: u64}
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

func markdownSafe(source: string)->String
{
    // Keep literal code out of the substitution pass. All source bytes then take the same
    // inert Markdown escapes as ordinary notebook prose.
    var result:      #returntype
    var previousEnd, fenceLength, inlineLength: u64
    var fenceMarker: u8
    for line in Tokenize.splitLines(source)
    {
        let lineStart = cast(u64, line.buffer - source.buffer)
        result      += source[previousEnd until lineStart]
        previousEnd = lineStart + line.count

        var trimmed = Latin1.trim(line)
        while Utf8.startsWith(trimmed, ">")
        {
            trimmed = Latin1.trim(trimmed[1 to])
        }

        var literal = fenceLength != 0
        if not trimmed.count
        {
            inlineLength = 0
        }
        else if trimmed[0] == '`' or trimmed[0] == '~'
        {
            let length = markerEnd(trimmed, 0)
            if length >= 3 and not fenceLength
            {
                fenceMarker  = trimmed[0]
                fenceLength  = length
                inlineLength = 0
                literal      = true
            }
            else if fenceLength and
                    trimmed[0] == fenceMarker and
                    length >= fenceLength and
                    not Latin1.trim(trimmed[length to]).count
            {
                fenceLength = 0
            }
        }

        var index   = 0_u64
        var escaped = false
        while index < line.count
        {
            let value = line[index]
            if not literal and value == '`' and (not escaped or inlineLength)
            {
                let end    = markerEnd(line, index)
                let length = end - index
                if not inlineLength
                {
                    inlineLength = length
                }
                else if length == inlineLength
                {
                    inlineLength = 0
                }

                result  += line[index until end]
                index   = end
                escaped = false
                continue
            }

            if not literal and not inlineLength and not escaped and value == '<'
            {
                let control = toolbarControl(line[index to])
                if control.length
                {
                    result += Format.toString("“%”", control.label)
                    index  += control.length
                    continue
                }
            }

            switch value
            {
            case '<': result += "&lt;"
            case '>': result += "&gt;"
            case '[': result += "\\["
            case ']': result += "\\]"
            case '!': result += "\\!"
            default:  result += value
            }

            escaped = value == '\\' and not escaped
            index   += 1
        }
    }

    result += source[previousEnd to]
    return result
}

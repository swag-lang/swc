#global internal
#global namespace Doc

using Core

private enum ClosingKind: u8
{
    Reference       // `]]`
    Bracket         // `]`
    Parenthesis     // `)`
    BoldItalic      // `***`
    Bold            // `**`
    Strike          // `~~`
    Code            // Backquote
    Quote           // Apostrophe
    Star            // `*`
}

// Remembers where a mark is found next, so that a text of openings that nothing closes is still read once.
private struct Closing
{
    from: u64 = Swag.U64.Max     // Position the search started at
    at:   u64     // First mark from there, or [[Swag.U64.Max]]
}

// Writes the text of a paragraph with its links, its emphasis and its code.
struct InlineWriter
{
    html:             *String
    links:            *const LinkScope
    text:             string
    private plain:    u64     // First byte that is not written yet
    private closings: [ClosingKind.count] Closing
}

impl InlineWriter
{
    mtd run()
    {
        var at = 0_u64
        while at < .text.count
        {
            // The other characters start nothing.
            switch .text[at]
            {
            case 'h':       at = .writeAddress(at)
            case '[', '!':  at = .writeLink(at)
            case '*', '~':  at = .writeEmphasis(at)
            case '`', '\'': at = .writeCode(at)
            case '\\':      at = .writeEscape(at)
            default:        at += 1
            }
        }

        .flush(at)
    }
}

// Each method writes what a character starts, and returns where the text goes on.
private impl InlineWriter
{
    // Writes the plain text that ends at `at`.
    mtd flush(at: u64)
    {
        if at > .plain
        {
            appendEscaped(.html, cut(.text, .plain, at))
        }
    }

    // Writes a plain address as a link, without the punctuation of the sentence that ends with it.
    mtd writeAddress(at: u64)->u64
    {
        let text = .text
        if not hasAt(text, at, "http://") and not hasAt(text, at, "https://")
        {
            return at + 1
        }

        var stop = at
        while stop < text.count and
              not isSpace(text[stop]) and
              text[stop] != '<' and
              text[stop] != '"' and
              text[stop] != ')'
        {
            stop += 1
        }

        while stop > at and Slice.contains(cast([..] const u8, ".,;:!?"), text[stop - 1])
        {
            stop -= 1
        }

        if stop - at <= 8
        {
            return at + 1
        }

        .flush(at)
        let address = cut(text, at, stop)
        .appendAddress(address, address)
        .plain = stop
        return stop
    }

    // Writes `[[Name]]`, `[text](address)` or `![text](address)`.
    mtd writeLink(at: u64)->u64
    {
        let text    = .text
        let isImage = text[at] == '!'
        if isImage and not hasAt(text, at, "![")
        {
            return at + 1
        }

        if hasAt(text, at, "[[")
        {
            let stop = .closing(.Reference, "]]", at + 2)
            if stop != Swag.U64.Max
            {
                let length = .html.length
                .flush(at)
                if .links.appendLink(.html, cut(text, at + 2, stop))
                {
                    .plain = stop + 2
                    return .plain
                }

                .html.removeBack(.html.length - length)
            }
        }

        let first    = at + (isImage ? 2 : 1)
        let nameStop = .closing(.Bracket, "]", first)
        if nameStop == Swag.U64.Max or not hasAt(text, nameStop, "](")
        {
            return at + 1
        }

        let stop = .closing(.Parenthesis, ")", nameStop + 2)
        if stop == Swag.U64.Max
        {
            return at + 1
        }

        .flush(at)
        let name    = cut(text, first, nameStop)
        let address = cut(text, nameStop + 2, stop)
        if isImage
        {
            .html.append("<img src=\"")
            appendAttribute(.html, address)
            .html.append("\" alt=\"")
            appendAttribute(.html, name)
            .html.append("\">")
        }
        else
        {
            .appendAddress(address, name)
        }

        .plain = stop + 1
        return .plain
    }

    mtd appendAddress(address, label: string)
    {
        .html.append("<a href=\"")
        appendAttribute(.html, address)
        .html.append("\">")
        appendEscaped(.html, label)
        .html.append("</a>")
    }

    // Writes the text between two marks of emphasis. A longer mark comes before those it starts with.
    mtd writeEmphasis(at: u64)->u64
    {
        struct Mark { text, open, close: string, kind: ClosingKind }

        const Marks: [?] Mark = [
            {"***", "<b><i>",                              "</i></b>", .BoldItalic},
            {"**",  "<b>",                                 "</b>",     .Bold},
            {"~~",  "<span class=\"strikethrough-text\">", "</span>",  .Strike},
            {"*",   "<i>",                                 "</i>",     .Star}]

        for ref mark in Marks where hasAt(.text, at, mark.text)
        {
            // A star that touches another one is a longer mark that nothing closes.
            let first = at + mark.text.count
            if mark.kind == .Star and hasAt(.text, first, "*")
            {
                continue
            }

            let stop = .closing(mark.kind, mark.text, first)
            if stop == Swag.U64.Max
            {
                continue
            }

            .flush(at)
            .html.append(mark.open)
            var inside = InlineWriter{html: .html, links: .links, text: cut(.text, first, stop)}
            inside.run()
            .html.append(mark.close)
            .plain = stop + mark.text.count
            return .plain
        }

        return at + 1
    }

    // Writes a word of code: any text between backquotes, or one without blanks between apostrophes.
    mtd writeCode(at: u64)->u64
    {
        let isQuote = .text[at] == '\''
        let stop    = isQuote ? .closing(.Quote, "'", at + 1) : .closing(.Code, "`", at + 1)
        if stop == Swag.U64.Max
        {
            return at + 1
        }

        let code = cut(.text, at + 1, stop)
        if isQuote and (code.count == 0 or hasBlank(code))
        {
            return at + 1
        }

        .flush(at)
        .html.append("<span class=\"code-inline\">")
        appendEscaped(.html, code)
        .html.append("</span>")
        .plain = stop + 1
        return .plain
    }

    // Drops a backslash, and keeps the next character as it is.
    mtd writeEscape(at: u64)->u64
    {
        if at + 1 < .text.count
        {
            .flush(at)
            .plain = at + 1
        }

        return Math.min(at + 2, .text.count)
    }

    // Returns the position of the first `mark` from `from`, or [[Swag.U64.Max]].
    mtd closing(kind: ClosingKind, mark: string, from: u64)->u64
    {
        let known = ref .closings[cast(u64, kind)]
        if known.from > from or known.at < from
        {
            known.from = from
            known.at   = find(.text, mark, from)
        }

        return known.at
    }
}

private func hasBlank(code: string)->bool
{
    for c in code
    {
        if c == ' ' or c == '\t' or c == '\r' or c == '\n'
        {
            return true
        }
    }

    return false
}

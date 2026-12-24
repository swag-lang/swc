#global internal
#global namespace Viewers.Package

using Core

// Ordinary names and values borrow the source. Only entity expansion owns text.
struct Attribute
{
    name:       string = ""
    raw:        string = ""
    decoded:    String
    nameStart:  u64     // Source byte offset of the name.
    valueStart: u64     // Source byte offset immediately after the opening quote.
    valueEnd:   u64     // Source byte offset of the closing quote.
}

impl Attribute
{
    mtd const value()->string => .raw.count ? .raw : .decoded.toString()
}

enum TokenKind
{
    Start
    End
    Text
}

// A bounded XML token. Empty elements have no separate end token. Names borrow the scanner's source.
struct Token
{
    kind:      TokenKind
    name:      string = ""
    localName: string = ""     // `name` without its namespace prefix.
    nameStart: u64             // Source byte offset for the name of an opening or closing tag.
    text:      String
    empty:     bool

    attributes: Array!{Attribute}
}

impl Token
{
    private mtd clear()
    {
        .kind      = .Start
        .name      = ""
        .localName = ""
        .nameStart = 0
        .text.clear()
        .empty = false
        .attributes.clear()
    }

    // Matches a qualified element name by its local part.
    #[Swag.Inline]
    mtd const isElement(name: string)->bool => .localName == name

    // Returns one attribute by its qualified or local name. The view borrows the token or
    // its scanner's source.
    mtd const attribute(name: string)->maybe string
    {
        for ref item in .attributes
        {
            if item.name == name
            {
                return item.value()
            }
        }

        for ref item in .attributes
        {
            let source = item.name
            var start  = 0_u64
            for value, index in source where value == ':'_u8
            {
                start = index + 1
            }

            if source[start to ] == name
            {
                return item.value()
            }
        }

        return null
    }
}

// Scans XML without DTDs, external entities, or an object tree. The caller owns `source`.
struct Scanner
{
    source:            string
    offset:            u64
    damaged:           bool
    allowDocumentType: bool     // Skips one DOCTYPE without an internal subset; external identifiers are never read.
    private quotes:    ScannerQuotes     // Whether `skipToTag` can jump over content.
}

private enum ScannerQuotes
{
    Unknown
    Absent
    Present     // A comment or a CDATA section can quote a tag.
}

private func localNameOf(name: string)->string
{
    var start = 0_u64
    for value, index in cast([..] const u8, name) where value == ':'_u8
    {
        start = index + 1
    }

    return start < name.count ? name[start to] : ""
}

private impl Scanner
{
    mtd space(value: u8)->bool => value == ' '_u8 or value == '\t'_u8 or value == '\r'_u8 or value == '\n'_u8

    mtd skipSpace()
    {
        while .offset < .source.count and .space(.source[.offset])
        {
            .offset += 1
        }
    }

    mtd nameEnd()->u64
    {
        let start = .offset
        while .offset < .source.count
        {
            let value = .source[.offset]
            if .space(value) or
               value == '/'_u8 or
               value == '>'_u8 or
               value == '='_u8 or
               value == '?'_u8
            {
                break
            }

            .offset += 1
        }

        if .offset == start
        {
            .damaged = true
        }

        return .offset
    }

    mtd decode(source: string)->String
    {
        var at = Slice.findLinear(cast([..] const u8, source), '&'_u8)
        if at == Swag.U64.Max
        {
            return String.from(source)
        }

        var result: #returntype = source[until at]
        while at < source.count
        {
            let start = at + 1
            var end   = start
            while end < source.count and end - start <= 12 and source[end] != ';'_u8
            {
                end += 1
            }

            if end >= source.count or source[end] != ';'_u8
            {
                .damaged = true
                return {}
            }

            let entity = source[start until end]
            switch entity
            {
            case "amp":
                result += '&'_u8

            case "lt":
                result += '<'_u8

            case "gt":
                result += '>'_u8

            case "quot":
                result += '"'_u8

            case "apos":
                result += '\''_u8

            default:
                if entity.count < 2 or entity[0] != '#'_u8
                {
                    .damaged = true
                    return {}
                }

                let hex    = entity.count > 2 and (entity[1] == 'x'_u8 or entity[1] == 'X'_u8)
                let digits = hex ? entity[2 to] : entity[1 to]
                if not digits.count
                {
                    .damaged = true
                    return {}
                }

                var code = 0_u32
                for digit in digits
                {
                    var value: u32
                    if digit >= '0'_u8 and digit <= '9'_u8
                    {
                        value = digit - '0'_u8
                    }
                    else if hex and digit >= 'a'_u8 and digit <= 'f'_u8
                    {
                        value = digit - 'a'_u8 + 10
                    }
                    else if hex and digit >= 'A'_u8 and digit <= 'F'_u8
                    {
                        value = digit - 'A'_u8 + 10
                    }
                    else
                    {
                        .damaged = true
                        return {}
                    }

                    let base = hex ? 16_u32 : 10_u32
                    if code > (0x10FFFF_u32 - value) / base
                    {
                        .damaged = true
                        return {}
                    }

                    code = code * base + value
                }

                if not code or code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF)
                {
                    .damaged = true
                    return {}
                }

                result += cast(rune, code)
            }

            let plain = end + 1
            let next  = Slice.findLinear(cast([..] const u8, source[plain to]), '&'_u8)
            at     = next == Swag.U64.Max ? source.count : plain + next
            result += source[plain until at]
        }

        return result
    }

    mtd skipUntil(marker: string)->bool
    {
        while .offset + marker.count <= .source.count
        {
            if .source[.offset until .offset + marker.count] == marker
            {
                .offset += marker.count
                return true
            }

            .offset += 1
        }

        .damaged = true
        return false
    }
}

impl Scanner
{
    // Starts at the beginning of a valid UTF-8 XML fragment or document.
    func create(source: string)->Scanner
    {
        var result: #returntype = {source: source}
        result.damaged = not Utf8.isValid(cast([..] const u8, source))
        return result
    }

    // Moves over content that holds no tag with `name` in it, so that the next token is at or before the next such
    // tag. A pass that looks for a few elements of a long, already validated part reads the others at the speed of
    // a text search. A source with comments or CDATA sections is left where it is.
    mtd skipToTag(name: string)
    {
        if .quotes == .Unknown
        {
            .quotes = Utf8.contains(.source, "<!") ? .Present : .Absent
        }

        if .quotes == .Present or .offset >= .source.count
        {
            return
        }

        var at = Utf8.indexOf(.source, name, .offset)
        if at == Swag.U64.Max
        {
            .offset = .source.count
            return
        }

        while at > .offset and .source[at] != '<'_u8
        {
            at -= 1
        }

        .offset = at
    }

    // Reads the next token; false means EOF or malformed input, distinguished by `damaged`.
    mtd next(token: *Token)->bool
        where token.localName keeps me
        where token.name keeps me
        where ends token.attributes
    {
        if .damaged
        {
            return false
        }

        while .offset < .source.count
        {
            token.clear()
            if .source[.offset] != '<'_u8
            {
                let start = .offset
                while .offset < .source.count and .source[.offset] != '<'_u8
                {
                    .offset += 1
                }

                token.kind = .Text
                token.text = .decode(.source[start until .offset])
                return not .damaged
            }

            if .offset + 4 <= .source.count and .source[.offset until .offset + 4] == "<!--"
            {
                .offset += 4
                if not .skipUntil("-->")
                {
                    return false
                }

                continue
            }

            if .offset + 9 <= .source.count and .source[.offset until .offset + 9] == "<![CDATA["
            {
                .offset += 9
                let start = .offset
                if not .skipUntil("]]>")
                {
                    return false
                }

                token.kind = .Text
                token.text = .source[start until .offset - 3]
                return true
            }

            if .offset + 2 <= .source.count and .source[.offset + 1] == '?'_u8
            {
                .offset += 2
                if not .skipUntil("?>")
                {
                    return false
                }

                continue
            }

            if .allowDocumentType and
               .offset + 10 <= .source.count and
               .source[.offset until .offset + 9] == "<!DOCTYPE" and
               .space(.source[.offset + 9])
            {
                .allowDocumentType = false
                .offset += 9
                var quote  = 0_u8
                var closed = false
                while .offset < .source.count
                {
                    let value = .source[.offset]
                    .offset += 1
                    if quote
                    {
                        if value == quote
                        {
                            quote = 0
                        }
                    }
                    else if value == '\''_u8 or value == '"'_u8
                    {
                        quote = value
                    }
                    else if value == '['_u8
                    {
                        break
                    }
                    else if value == '>'_u8
                    {
                        closed = true
                        break
                    }
                }

                if closed
                {
                    continue
                }

                .damaged = true
                return false
            }

            if .offset + 2 <= .source.count and .source[.offset + 1] == '!'_u8
            {
                .damaged = true
                return false
            }

            .offset += 1
            if .offset < .source.count and .source[.offset] == '/'_u8
            {
                token.kind = .End
                .offset    += 1
            }
            else
            {
                token.kind = .Start
            }

            let start = .offset
            let end   = .nameEnd()
            if .damaged
            {
                return false
            }

            token.name      = .source[start until end]
            token.localName = localNameOf(token.name)
            token.nameStart = start

            while .offset < .source.count
            {
                .skipSpace()
                if .offset >= .source.count
                {
                    break
                }

                if .source[.offset] == '>'_u8
                {
                    .offset += 1
                    return true
                }

                if token.kind == .Start and
                   .source[.offset] == '/'_u8 and
                   .offset + 1 < .source.count and
                   .source[.offset + 1] == '>'_u8
                {
                    token.empty = true
                    .offset     += 2
                    return true
                }

                if token.kind == .End
                {
                    break
                }

                let attrStart = .offset
                let attrEnd   = .nameEnd()
                if .damaged
                {
                    return false
                }

                .skipSpace()
                if .offset >= .source.count or .source[.offset] != '='_u8
                {
                    break
                }

                .offset += 1
                .skipSpace()
                if .offset >= .source.count or (.source[.offset] != '"'_u8 and .source[.offset] != '\''_u8)
                {
                    break
                }

                let quote = .source[.offset]
                .offset += 1
                let valueStart = .offset
                while .offset < .source.count and .source[.offset] != quote
                {
                    .offset += 1
                }

                if .offset >= .source.count
                {
                    break
                }

                let value = .source[valueStart until .offset]
                var attribute: Attribute
                attribute.name       = .source[attrStart until attrEnd]
                attribute.nameStart  = attrStart
                attribute.valueStart = valueStart
                attribute.valueEnd   = .offset
                if Slice.findLinear(cast([..] const u8, value), '&'_u8) != Swag.U64.Max
                {
                    attribute.decoded = .decode(value)
                    if .damaged
                    {
                        return false
                    }
                }
                else
                {
                    attribute.raw = value
                }

                token.attributes.add(#move attribute)
                .offset += 1
            }

            .damaged = true
            return false
        }

        return false
    }
}

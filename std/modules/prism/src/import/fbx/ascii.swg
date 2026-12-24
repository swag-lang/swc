#global namespace Fbx

using Core, Core.Math

private const CommentPrefix = "; FBX "
private const MaxNameBytes  = 255_u64

// Reports whether `head` starts with the comment every ASCII exporter writes, as in
// `; FBX 7.4.0 project file`.
func isAscii(head: [..] const u8)->bool => Utf8.startsWith(head[leadingBytes(head) to], CommentPrefix)

// Returns how many bytes a byte-order mark and blank lines take before the text.
private func leadingBytes(head: [..] const u8)->u64
{
    var result = head.count >= 3 and head[0] == 0xEF and head[1] == 0xBB and head[2] == 0xBF ? 3_u64 : 0
    while result < head.count and Latin1.isSpace(head[result])
    {
        result += 1
    }

    return result
}

private struct AsciiReader
{
    bytes:    [..] const u8
    offset:   u64
    line:     u64 = 1
    document: *Document
}

func parseAscii(bytes: [..] const u8, document: *Document) fail
    where ends document.elements
    where ends document.values
{
    document.ascii = true
    discard try document.addElement(Missing, Missing, "")
    var reader = AsciiReader{bytes: bytes, offset: leadingBytes(bytes), document: document}
    for c in bytes[until reader.offset] where c == '\n'
    {
        reader.line += 1
    }

    // The comment refuses an old file before its much looser syntax is read.
    let stated = commentVersion(bytes[reader.offset to])
    if stated
    {
        try checkVersion(stated)
    }

    try reader.readChildren(0, 0)
    let header  = document.child(0, "FBXHeaderExtension")
    let version = document.integer(document.child(header, "FBXVersion"), fallback: stated)
    if version <= 0 or version > Swag.U32.Max
    {
        fail invalidError("ASCII FBX document states no version")
    }

    document.version = cast(u32, version)
    try checkVersion(document.version)
}

// Returns 7400 for `; FBX 7.4.0 project file`, and zero without such a comment.
private func commentVersion(text: [..] const u8)->u32
{
    let start = CommentPrefix.count
    if not Utf8.startsWith(text, CommentPrefix) or
       text.count < start + 5 or
       not Latin1.isDigit(text[start]) or
       text[start + 1] != '.' or
       not Latin1.isDigit(text[start + 2]) or
       text[start + 3] != '.' or
       not Latin1.isDigit(text[start + 4])
    {
        return 0
    }

    return cast(u32, text[start] - '0') * 1000 +
           cast(u32, text[start + 2] - '0') * 100 +
           cast(u32, text[start + 4] - '0') * 10
}

private impl AsciiReader
{
    mtd const peek()->u8 => .offset < .bytes.count ? .bytes[.offset] : 0

    // Skips blanks, and also line ends and comments when `lines` is set.
    mtd skip(lines: bool)
    {
        while .offset < .bytes.count
        {
            switch .bytes[.offset]
            {
            case ' ', '\t', '\r':
                .offset += 1

            case '\n':
                if not lines
                {
                    return
                }

                .line   += 1
                .offset += 1

            case ';':
                while .offset < .bytes.count and .bytes[.offset] != '\n'
                {
                    .offset += 1
                }

            default:
                return
            }
        }
    }

    // Moves to the next `stop`, or to the end of the file, and counts the lines on the way.
    mtd skipTo(stop: u8)
    {
        const BlockBytes = 32_u64
        while .bytes.count - .offset >= BlockBytes
        {
            let block = Simd.loadWide(.bytes.buffer + .offset)
            let stops = Simd.bitmask(block == Simd.splatWide(stop))
            let lines = Simd.bitmask(block == Simd.splatWide('\n'_u8))
            if stops
            {
                let distance = Math.trailingZeros(stops)
                .line   += Math.countOnes(lines & ((1_u32 << distance) - 1))
                .offset += distance
                return
            }

            .line   += Math.countOnes(lines)
            .offset += BlockBytes
        }

        while .offset < .bytes.count and .bytes[.offset] != stop
        {
            if .bytes[.offset] == '\n'
            {
                .line += 1
            }

            .offset += 1
        }
    }

    // Moves back to the comment that holds the current character, and returns whether there is one from
    // `first` on.
    mtd backToComment(first: u64)->bool
    {
        var start = .offset
        while start > first and .bytes[start - 1] != '\n'
        {
            start -= 1
        }

        while start < .offset and .bytes[start] != ';'
        {
            start += 1
        }

        if start == .offset
        {
            return false
        }

        .offset = start
        return true
    }

    // Reads elements up to the end of the file, or the brace that closes `parent`.
    mtd readChildren(parent, depth: u32) fail
    {
        if depth > MaxElementDepth
        {
            fail limitError("FBX elements are nested deeper than the limit of %", MaxElementDepth)
        }

        var previous = Missing
        while true
        {
            .skip(lines: true)
            if .offset == .bytes.count
            {
                if depth
                {
                    fail invalidError("FBX document ends inside \"%\"", .document.elements[parent].name)
                }

                return
            }

            if depth and .peek() == '}'
            {
                .offset += 1
                return
            }

            let element = try .document.addElement(parent, previous, try .readName())
            previous = element
            try .readValues(element)
            if .peek() == '{'
            {
                .offset += 1
                try .readChildren(element, depth + 1)
            }
        }
    }

    // Reads an element name, which can be quoted, and the colon after it.
    mtd readName()->string fail
    {
        let isQuoted = .peek() == '"'
        if isQuoted
        {
            .offset += 1
        }

        let start = .offset
        while .offset < .bytes.count and
              .offset - start <= MaxNameBytes and
              ((isQuoted and .bytes[.offset] != '"' and .bytes[.offset] != '\n') or
               Latin1.isWord(.bytes[.offset]) or
               .bytes[.offset] == '|' or
               .bytes[.offset] == '-')
        {
            .offset += 1
        }

        let end = .offset
        if isQuoted and .peek() == '"'
        {
            .offset += 1
        }

        .skip(lines: false)
        if start == end or .peek() != ':'
        {
            fail invalidError("FBX line % does not start with a named element", .line)
        }

        .offset += 1
        return cast(string, .bytes[start until end])
    }

    // Reads the values after a name, up to the end of the line or the brace that opens a block.
    // A comma continues the list on the next line. Some old exporters also start it there.
    mtd readValues(element: u32) fail
    {
        discard .skipToNext(func(c) => c == '"' or c == '-' or Latin1.isDigit(c))
        while .offset < .bytes.count
        {
            let c = .peek()
            if c == '\n' or c == '{' or c == '}'
            {
                return
            }

            if c != ','
            {
                try .readValue(element)
                if not .skipToNext(func(c) => c == ',')
                {
                    return
                }
            }

            .offset += 1
            .skip(lines: true)
        }
    }

    // Moves to the next character when it goes on with the current list, which old files can do
    // on another line. Else stops at the end of the line.
    mtd skipToNext(continues: func(u8)->bool)->bool
    {
        .skip(lines: false)
        let offset = .offset
        let line   = .line
        if .peek() == '\n'
        {
            .skip(lines: true)
        }

        if .offset < .bytes.count and continues(.peek())
        {
            return true
        }

        .offset = offset
        .line   = line
        return false
    }

    mtd readValue(element: u32) fail
    {
        let c = .peek()
        if c == '"'
        {
            .offset += 1
            let start = .offset
            .skipTo('"')

            if .offset == .bytes.count
            {
                fail invalidError("FBX document ends inside a quoted value")
            }

            try .document.addValue(element, {kind: .Text, data: .bytes[start until .offset]})
            .offset += 1
            return
        }

        if c == '*'
        {
            .offset += 1
            try .readArray(element)
            return
        }

        let start = .offset
        while .offset < .bytes.count and
              .bytes[.offset] != ',' and
              .bytes[.offset] != '{' and
              .bytes[.offset] != '}' and
              not Latin1.isSpace(.bytes[.offset])
        {
            .offset += 1
        }

        // A bare word is a flag, such as `Shading: T`.
        let token = cast(string, .bytes[start until .offset])
        if Latin1.isLetter(c) and not isNotFinite(token)
        {
            try .document.addValue(element, {kind: .Text, data: token})
        }
        else
        {
            try .document.addValue(element, try .numberAt(token))
        }
    }

    mtd numberAt(token: string)->Value fail
    {
        return catch parseNumber(token) as e
        {
            fail invalidError("line %: %", .line, Errors.message(e))
        }
    }

    // Records an array such as `*3 { a: 0,1,2 }`, whose numbers are read on demand.
    mtd readArray(element: u32) fail
    {
        let start = .offset
        while .offset < .bytes.count and Latin1.isDigit(.bytes[.offset])
        {
            .offset += 1
        }

        let count = try .numberAt(cast(string, .bytes[start until .offset]))
        .skip(lines: true)
        if count.kind != .Integer or .peek() != '{'
        {
            fail invalidError("FBX line % declares an array without its numbers", .line)
        }

        .offset += 1
        .skip(lines: true)
        if .peek() != '}' and try .readName() != "a"
        {
            fail invalidError("FBX line % declares an array without its numbers", .line)
        }

        let first = .offset
        .skipTo('}')
        while .offset < .bytes.count and .backToComment(first)
        {
            .skip(lines: true)
            .skipTo('}')
        }

        if .offset == .bytes.count
        {
            fail invalidError("FBX document ends inside an array")
        }

        try .document.addValue(element, {kind: .Array, count: cast(u64, count.integer), data: .bytes[first until .offset]})
        .offset += 1
    }
}

private func isNotFinite(token: string)->bool
{
    return Utf8.compare(token, "nan", .Latin1NoCase) == 0 or
           Utf8.compare(token, "inf", .Latin1NoCase) == 0
}

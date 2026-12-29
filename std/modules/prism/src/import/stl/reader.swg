#global #[Swag.StrictSafety]
#global namespace Stl

using Core

// The words of a text STL. Their case does not matter.
enum Keyword
{
    None     // The end of the file, a number, or an unknown word.
    Solid
    Facet
    Normal
    Outer
    Loop
    Vertex
    EndLoop
    EndFacet
    EndSolid
}

// Splits a text STL into words separated by any white space, so that a statement can span lines
// and a line can hold several. Lines end with a line feed, a carriage return, or both.
struct Reader
{
    token: string = ""     // Current word, empty at the end of the file.
    line:  u64    = 1      // One-based line of the current word.

    private
    {
        bytes:  string = ""
        offset: u64     // Byte after the current word.
    }
}

impl Reader
{
    // Returns a reader on the first word of `bytes`, after a UTF-8 byte order mark if there is one.
    func open(bytes: [..] const u8)->Reader
    {
        var result: #returntype
        result.bytes  = cast(string, bytes)
        result.offset = Utf8.startsWith(bytes, "\uFEFF") ? 3 : 0
        result.advance()
        return result
    }

    // Moves to the next word. Control characters count as white space.
    mtd advance()
        where .token keeps .bytes
    {
        let bytes  = .bytes
        var offset = .offset
        while offset < bytes.count and bytes[offset] <= ' '
        {
            // A carriage return before a line feed belongs to the same line end.
            let c = bytes[offset]
            offset += 1
            if c == '\n' or (c == '\r' and (offset == bytes.count or bytes[offset] != '\n'))
            {
                .line += 1
            }
        }

        let start = offset
        while offset < bytes.count and bytes[offset] > ' '
        {
            offset += 1
        }

        .token  = bytes[start until offset]
        .offset = offset
    }

    // Leaves the rest of the line of the current word unread.
    mtd skipLine()
    {
        while .offset < .bytes.count and not isLineEnd(.bytes[.offset])
        {
            .offset += 1
        }
    }

    // Reads the name that follows the current `solid` or `endsolid`: the rest of its line, spaces
    // included. In a file written on a single line, the name stops before the next statement.
    mtd takeName()->string
    {
        let isEnd = .keyword() == .EndSolid
        let start = .offset
        var end   = start
        while end < .bytes.count and not isLineEnd(.bytes[end])
        {
            end += 1
        }

        // Look for the statement in the words of that line only.
        var words      = Reader{bytes: .bytes[until end], offset: start}
        var facetStart = Swag.U64.Max
        words.advance()
        while words.token.count
        {
            let wordStart = words.offset - words.token.count
            let keyword   = words.keyword()
            if (keyword == .Normal or keyword == .Outer) and facetStart != Swag.U64.Max
            {
                end = facetStart
                break
            }

            // The word `solid` can be part of the name of a solid.
            if keyword == .EndSolid or (keyword == .Solid and isEnd)
            {
                end = wordStart
                break
            }

            facetStart = keyword == .Facet ? wordStart : Swag.U64.Max
            words.advance()
        }

        .offset = end
        return Latin1.trim(.bytes[start until end])
    }

    // Returns the keyword the current word spells.
    mtd const keyword()->Keyword
    {
        switch .token.count
        {
        case 4:
            if .spells("loop")
            {
                return .Loop
            }

        case 5:
            if .spells("facet")
            {
                return .Facet
            }

            if .spells("outer")
            {
                return .Outer
            }

            if .spells("solid")
            {
                return .Solid
            }

        case 6:
            if .spells("vertex")
            {
                return .Vertex
            }

            if .spells("normal")
            {
                return .Normal
            }

        case 7:
            if .spells("endloop")
            {
                return .EndLoop
            }

        case 8:
            if .spells("endfacet")
            {
                return .EndFacet
            }

            if .spells("endsolid")
            {
                return .EndSolid
            }
        }

        return .None
    }

    // Compares the current word with a lowercase word of the same length.
    private mtd const spells(word: string)->bool
    {
        for c, index in word where .token[index] | 0x20 != c
        {
            return false
        }

        return true
    }
}

private func isLineEnd(c: u8)->bool => c == '\n' or c == '\r'

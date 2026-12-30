#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

impl Model
{
    // Forms the editable pieces from tokens and the trivia between them.
    mtd splitPieces(tokens: *const TokenList)
        where ends .gaps
        where ends .pieces
        where ends .tokenToPiece
    {
        let count = tokens.items.count
        .tokenToPiece.clear()
        .tokenToPiece.growResize(count)
        .pieces.reserve(count)
        .gaps.reserve(count + 1)

        // The mark is three bytes when there is one, since the source was accepted.
        .prefixLength = .sourceLength >= 3 and .text[0] == 0xEF and .text[1] == 0xBB and .text[2] == 0xBF ? 3 : 0
        var at = .prefixLength
        for ref token, i in tokens.items
        {
            at = .splitTrivia(at, token.start)
            if token.kind == .EndOfFile
            {
                .tokenToPiece[i] = NoPiece
                break
            }

            let length = tokens.lengthOf(cast(u32, i))
            .tokenToPiece[i] = .count()
            .pieces.add(Piece{text: {token.start, length}, kind: token.kind})
            at = token.start + length
        }
    }

    // Adds the comments between two tokens and the gaps around them. Returns the end.
    private mtd splitTrivia(first, end: u32)->u32
        where ends .gaps
        where ends .pieces
    {
        var at       = first
        var gap      = first
        var newlines = 0_u32
        while at < end
        {
            let c = .text[at]
            if c == '/' and at + 1 < end
            {
                .addGap(gap, at, newlines)
                let isLine = .text[at + 1] == '/'
                let stop   = isLine ? .endOfLineComment(at, end) : .endOfBlockComment(at, end)
                .pieces.add(Piece{text: {at, stop - at}, kind: .Invalid, comment: isLine ? CommentKind.Line : CommentKind.Block})
                at       = stop
                gap      = stop
                newlines = 0
                continue
            }

            if c == '\n' or (c == '\r' and (at + 1 == end or .text[at + 1] != '\n'))
            {
                newlines += 1
            }

            at += 1
        }

        .addGap(gap, end, newlines)
        return end
    }

    private mtd addGap(first, end, newlines: u32)
        where ends .gaps
    {
        .gaps.add(Gap{source: {first, end - first}, newlines: newlines, wasBreak: newlines != 0})
    }

    private mtd const endOfLineComment(first, end: u32)->u32
    {
        var at = first
        while at < end and not isEolByte(.text[at])
        {
            at += 1
        }

        return at
    }

    private mtd const endOfBlockComment(first, end: u32)->u32
    {
        var at    = first + 2
        var depth = 1_u32
        while at + 1 < end
        {
            if .text[at] == '/' and .text[at + 1] == '*'
            {
                depth += 1
                at    += 2
            }
            else if .text[at] == '*' and .text[at + 1] == '/'
            {
                depth -= 1
                at    += 2
                if depth == 0
                {
                    return at
                }
            }
            else
            {
                at += 1
            }
        }

        return end
    }

    // Preserves the source inside regions selected by `off` and `on` comments.
    mtd markFrozenRegions(off, on: string)
    {
        .hasFrozen = false
        if off.count == 0
        {
            return
        }

        var enabled = true
        for ref piece, i in .pieces
        {
            if enabled
            {
                if piece.comment != .None and Utf8.contains(.view(piece.text), off)
                {
                    enabled = false
                }

                continue
            }

            // The gap before the last comment of the region keeps its source; the comment does not.
            .hasFrozen      = true
            .gaps[i].frozen = true
            if piece.comment != .None and on.count != 0 and Utf8.contains(.view(piece.text), on)
            {
                enabled = true
                continue
            }

            piece.frozen = true
        }

        if not enabled
        {
            .hasFrozen = true
            .gaps.backPtr().frozen = true
        }
    }
}

#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Writes the text again.
impl Model
{
    // Replaces `output` with the text that the pieces and the gaps give.
    mtd const render(output: *Array!{u8})
        where ends output
    {
        output.clear()
        output.reserve(.sourceLength + .sourceLength / 8 + 64)
        if .prefixLength != 0 and .options.preserveBom != .No
        {
            .write(output, {0, .prefixLength})
        }

        for ref piece, i in .pieces where not piece.removed
        {
            .renderGap(output, cast(u32, i))
            .renderPiece(output, piece)
        }

        .renderGap(output, cast(u32, .gaps.count) - 1)
        if .options.insertFinalNewline == .Yes and (output.count == 0 or not isEolByte(output.back()))
        {
            .writeFinalEol(output)
        }
    }

    private mtd const write(output: *Array!{u8}, span: TextSpan)
        where ends output
    {
        output.add(cast([..] const u8, .view(span)))
    }

    private mtd const renderGap(output: *Array!{u8}, index: u32)
        where ends output
    {
        let gap = ref .gaps[index]
        if gap.frozen
        {
            .write(output, gap.source)
        }
        else if not gap.modified
        {
            .renderSourceGap(output, index)
        }
        else if gap.newlines == 0
        {
            for _ in gap.spaces
            {
                output.add(' ')
            }
        }
        else
        {
            for _ in Math.min(gap.newlines, .limitOf(index))
            {
                .writeEol(output)
            }

            .writeIndent(output, .view(gap.indent))
        }
    }

    private mtd const renderSourceGap(output: *Array!{u8}, index: u32)
        where ends output
    {
        let gap = ref .gaps[index]
        if gap.source.length == 0
        {
            return
        }

        let rewriteIndent = .options.indentStyle != .Preserve
        let rewriteEol    = .options.endOfLineStyle != .Preserve
        let trim          = .options.preserveTrailingWhitespace == .No
        let limit         = .limitOf(index)
        if not rewriteIndent and not rewriteEol and not trim and gap.newlines <= limit
        {
            .write(output, gap.source)
            return
        }

        let text        = .view(gap.source)
        let isLast      = index + 1 == .gaps.count
        var atLineStart = output.count == 0 or output.back() == '\n'
        var emitted     = 0_u32
        var i           = 0_u64
        while i < text.count
        {
            let c = text[i]
            if isEolByte(c)
            {
                let size = c == '\r' and i + 1 < text.count and text[i + 1] == '\n' ? 2_u64 : 1_u64
                if emitted < limit
                {
                    if rewriteEol
                    {
                        .writeEol(output)
                    }
                    else
                    {
                        output.add(cast([..] const u8, text[i until i + size]))
                    }

                    emitted     += 1
                    atLineStart = true
                }

                i += size
                continue
            }

            if c != ' ' and c != '\t'
            {
                output.add(c)
                atLineStart = false
                i += 1
                continue
            }

            let first = i
            while i < text.count and (text[i] == ' ' or text[i] == '\t')
            {
                i += 1
            }

            // Blanks that end a line go when asked, or when the line goes.
            let endsLine = i < text.count and isEolByte(text[i])
            if (trim and (endsLine or (i == text.count and isLast))) or (endsLine and emitted >= limit)
            {
                continue
            }

            let run = text[first until i]
            if atLineStart and rewriteIndent
            {
                .writeIndent(output, run)
            }
            else
            {
                output.add(cast([..] const u8, run))
            }

            atLineStart = false
        }
    }

    private mtd const renderPiece(output: *Array!{u8}, piece: *const Piece)
        where ends output
    {
        if not piece.frozen
        {
            if piece.comment != .None and .options.endOfLineStyle != .Preserve
            {
                return .renderLines(output, .view(piece.text))
            }

            if piece.kind >= .NumberHex and piece.kind <= .NumberFloat
            {
                return .renderNumber(output, piece)
            }
        }

        .write(output, piece.text)
    }

    // Writes a text with the line endings of the options.
    private mtd const renderLines(output: *Array!{u8}, text: string)
        where ends output
    {
        var i = 0_u64
        while i < text.count
        {
            let c = text[i]
            i += 1
            if not isEolByte(c)
            {
                output.add(c)
                continue
            }

            .writeEol(output)
            if c == '\r' and i < text.count and text[i] == '\n'
            {
                i += 1
            }
        }
    }

    private mtd const renderNumber(output: *Array!{u8}, piece: *const Piece)
        where ends output
    {
        let options    = .options
        let regroup    = options.normalizeDigitSeparators == .Yes
        let decimals   = options.decimalDigitSeparatorGroupSize
        var text       = .view(piece.text)
        let isPrefixed = piece.kind == .NumberHex or piece.kind == .NumberBin
        if isPrefixed and text.count >= 2 and text[0] == '0'
        {
            output.add('0')
            output.add(text[1])
            text = text[2 until text.count]
        }

        if isPrefixed
        {
            let letters = piece.kind == .NumberHex ? options.hexLiteralCase : LiteralCase.Preserve
            writeDigits(output, text, regroup, options.hexDigitSeparatorGroupSize, letters)
            return
        }

        if piece.kind == .NumberInteger
        {
            writeDigits(output, text, regroup, decimals)
            return
        }

        var exponent = 0_u64
        while exponent < text.count and text[exponent] != 'e' and text[exponent] != 'E'
        {
            exponent += 1
        }

        let mantissa = text[0 until exponent]
        let dot      = Utf8.indexOf(mantissa, '.'_u8)
        if dot == Swag.U64.Max
        {
            writeDigits(output, mantissa, regroup, decimals)
        }
        else
        {
            writeDigits(output, mantissa[0 until dot], regroup, decimals)
            output.add('.')
            writeDigits(output, mantissa[dot + 1 until mantissa.count], regroup, decimals, fromStart: true)
        }

        if exponent == text.count
        {
            return
        }

        output.add('e')
        var digits = exponent + 1
        if digits < text.count and (text[digits] == '+' or text[digits] == '-')
        {
            output.add(text[digits])
            digits += 1
        }

        writeDigits(output, text[digits until text.count], regroup, decimals)
    }

    private mtd const writeIndent(output: *Array!{u8}, text: string)
        where ends output
    {
        if .options.indentStyle == .Preserve
        {
            output.add(cast([..] const u8, text))
            return
        }

        let width   = Math.max(.options.indentWidth, 1)
        var columns = 0_u32
        for i in text.count
        {
            columns += text[i] == '\t' ? width : text[i] == ' ' ? 1 : 0
        }

        if .options.indentStyle == .Tabs
        {
            for _ in columns / width
            {
                output.add('\t')
            }

            columns %= width
        }

        for _ in columns
        {
            output.add(' ')
        }
    }

    private mtd const writeEol(output: *Array!{u8})
        where ends output
    {
        let style = .options.endOfLineStyle
        let cr    = style == .Crlf or (style == .Preserve and .eol[0] == '\r')
        let lf    = style != .Preserve or .eol[.eol.count - 1] == '\n'
        if cr
        {
            output.add('\r')
        }

        if lf
        {
            output.add('\n')
        }
    }

    private mtd const writeFinalEol(output: *Array!{u8})
        where ends output
    {
        // The last line ending already written decides, rather than the first one of the source.
        if .options.endOfLineStyle == .Preserve
        {
            var i = output.count
            while i != 0 and not isEolByte(output[i - 1])
            {
                i -= 1
            }

            if i == 0 or output[i - 1] == '\r'
            {
                output.add(i == 0 ? '\n'_u8 : '\r'_u8)
                return
            }

            if i >= 2 and output[i - 2] == '\r'
            {
                output.add('\r')
            }

            output.add('\n')
            return
        }

        .writeEol(output)
    }
}

private func withCase(c: u8, mode: LiteralCase)->u8
{
    if mode == .Upper and c >= 'a' and c <= 'z'
    {
        return c - 32
    }

    return mode == .Lower and c >= 'A' and c <= 'Z' ? c + 32 : c
}

// Writes digits as they are, or in groups counted from the last digit or from the first one.
private func writeDigits(output: *Array!{u8}, digits: string, regroup: bool, groupSize: u32, letters = LiteralCase.Preserve, fromStart = false)
    where ends output
{
    var count = 0_u64
    for i in digits.count where digits[i] != '_'
    {
        count += 1
    }

    var written = 0_u64
    for i in digits.count
    {
        let c = digits[i]
        if c == '_' and regroup
        {
            continue
        }

        if regroup and groupSize != 0 and written != 0
        {
            let distance = fromStart ? written : count - written
            if distance % groupSize == 0
            {
                output.add('_')
            }
        }

        output.add(withCase(c, letters))
        written += 1
    }
}

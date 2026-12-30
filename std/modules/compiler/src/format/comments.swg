#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Normalizes the `//` comments and flows their text again when asked.
func arrangeComments(model: *Model, off, on: string)
    where ends model.lineStarts
    where ends model.text
    where model.text apart from off
    where model.text apart from on
{
    let options       = ref model.options
    let fixPrefix     = options.spaceAfterLineCommentPrefix == .Yes or options.commentReflow != .Preserve
    let fixSeparators = options.normalizeSectionSeparators == .Yes and options.sectionSeparatorWidth >= 8
    if fixPrefix or fixSeparators
    {
        for i in model.count() where model.pieces[i].comment == .Line and model.canEditPiece(i)
        {
            if fixPrefix
            {
                addSpaceAfterPrefix(model, i, off, on)
            }

            if fixSeparators
            {
                resizeSeparator(model, i)
            }
        }
    }

    if options.commentReflow == .Reflow and options.columnLimit != 0
    {
        reflowComments(model, off, on)
    }
}

private func isSeparatorByte(c: u8)->bool => c == '-' or c == '=' or c == '#' or c == '*' or c == '~' or c == '_'

// Returns the byte that a separator such as `// ------` repeats, zero for another comment.
private func separatorOf(text: string)->u8
{
    var first = 2_u64
    while first < text.count and (text[first] == ' ' or text[first] == '/')
    {
        first += 1
    }

    if first + 4 > text.count or not isSeparatorByte(text[first])
    {
        return 0
    }

    for i in first until text.count where text[i] != text[first]
    {
        return 0
    }

    return text[first]
}

// Returns whether a comment turns the formatter on or off.
private func isMarker(text, off, on: string)->bool
{
    return (off.count != 0 and Utf8.contains(text, off)) or (on.count != 0 and Utf8.contains(text, on))
}

private func addSpaceAfterPrefix(model: *Model, piece: u32, off, on: string)
    where ends model.text
    where model.text apart from off
    where model.text apart from on
{
    let text = model.textOf(piece)
    let c    = text.count > 2 ? text[2] : ' '_u8

    // The other prefixes are these of documentation, banners and directives.
    if c == ' ' or c == '\t' or c == '/' or c == '!' or isSeparatorByte(c) or isMarker(text, off, on)
    {
        return
    }

    let source = model.pieces[piece].text
    let start  = model.textEnd()
    discard model.addText("// ")
    model.appendSpan({source.start + 2, source.length - 2})
    model.pieces[piece].text = model.textSince(start)
}

private func resizeSeparator(model: *Model, piece: u32)
{
    let text = model.textOf(piece)
    let byte = separatorOf(text)
    if byte == 0
    {
        return
    }

    let used  = text[2] == ' ' ? 3_u32 : 2_u32
    let start = model.textEnd()
    discard model.addText(used == 3 ? "// " : "//")
    for _ in Math.max(model.options.sectionSeparatorWidth, used + 1) - used
    {
        model.addByte(byte)
    }

    model.pieces[piece].text = model.textSince(start)
}

// Flows the text of each run of `// ` lines again to fit the column limit.
private func reflowComments(model: *Model, off, on: string)
    where ends model.lineStarts
    where ends model.text
    where model.text apart from off
    where model.text apart from on
{
    var run:   Array!{u32}
    var lines: Array!{TextSpan}
    model.collectLineStarts()
    for line in model.lineStarts
    {
        let next    = model.next(line)
        let isAlone = model.pieces[line].comment == .Line and (next == NoPiece or model.hasBreak(next))
        let text    = model.textOf(line)
        let isText  = isAlone and
                      model.canEditGap(line) and
                      Utf8.startsWith(text, "// ") and
                      separatorOf(text) == 0 and
                      not isMarker(text, off, on)
        if not isText or (run.count != 0 and model.breaksBefore(line) > 1)
        {
            // The line that ends a run is in none, even when it is text.
            reflowRun(model, run.toSlice(), ref lines)
            run.clear()
            continue
        }

        run.add(line)
    }

    reflowRun(model, run.toSlice(), ref lines)
}

private func reflowRun(model: *Model, run: [..] const u32, lines: *Array!{TextSpan})
{
    if run.count < 2
    {
        return
    }

    let indent = model.indentOf(run[0])
    let column = model.columnsOf(model.view(indent))
    let limit  = model.options.columnLimit
    splitWords(model, run, limit > column + 8 ? limit - column : 8_u32, lines)
    if lines.count == 0 or isUnchanged(model, run, lines.toSlice())
    {
        return
    }

    // The last comment takes the lines in excess, and the comments in excess go.
    for piece, i in run
    {
        if i >= lines.count
        {
            model.pieces[piece].removed = true
            continue
        }

        if i + 1 < run.count or lines.count <= run.count
        {
            model.pieces[piece].text = lines[i]
            continue
        }

        let start = model.textEnd()
        for j in i until lines.count
        {
            if j != i
            {
                discard model.addText(model.lineEnding())
                model.appendSpan(indent)
            }

            model.appendSpan(lines[j])
        }

        model.pieces[piece].text = model.textSince(start)
    }
}

// Makes the lines that hold the words of a run within `limit` columns.
private func splitWords(model: *Model, run: [..] const u32, limit: u32, lines: *Array!{TextSpan})
{
    lines.clear()
    var start  = NoPiece
    var column = 0_u32
    for piece in run
    {
        let source = model.pieces[piece].text
        var at     = 3_u32
        for
        {
            while at < source.length and isBlankByte(model.byteAt(source, at))
            {
                at += 1
            }

            if at == source.length
            {
                break
            }

            let first = at
            while at < source.length and not isBlankByte(model.byteAt(source, at))
            {
                at += 1
            }

            let word = TextSpan{source.start + first, at - first}
            let size = model.columnsOf(model.view(word))
            if start != NoPiece and column > 3 and column + 1 + size > limit
            {
                lines.add(model.textSince(start))
                start = NoPiece
            }

            if start == NoPiece
            {
                start  = model.textEnd()
                column = 3
                discard model.addText("// ")
            }
            else
            {
                model.addByte(' ')
                column += 1
            }

            model.appendSpan(word)
            column += size
        }
    }

    if start != NoPiece
    {
        lines.add(model.textSince(start))
    }
}

private func isUnchanged(model: *const Model, run: [..] const u32, lines: [..] const TextSpan)->bool
{
    if run.count != lines.count
    {
        return false
    }

    for piece, i in run where model.textOf(piece) != model.view(lines[i])
    {
        return false
    }

    return true
}

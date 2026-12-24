#global internal
#global namespace Doc

using Core

// Writes the documentation Markdown of Swag as HTML.
//
// The lines are views of the source, and the lines that a list or a quote makes for its own content are pushed
// after them, so a text costs no allocation for each of its lines.
struct Markdown
{
    html:         *String     // Where to write
    settings:     *const Swag.Build.GenDoc
    links:        LinkScope          // What `[[Name]]` and the words of samples refer to
    anchorPrefix: String             // Start of the anchor of each heading, to keep them unique in the page
    lines:        Array!{string}     // Lines being written, those of the innermost block last
    joined:       String             // Text that several lines give: a paragraph or a sample
    depth:        u32                // Blocks around the one being written
}

// Deepest block that is still read. A text nested deeper is written as plain paragraphs, to bound the stack.
private const MaxDepth = 64_u32

// Describes the first line of an item of a list.
private struct ListMarker
{
    indent:        u64     // Columns before the marker
    contentIndent: u64     // Columns before the text of the item
    contentOffset: u64     // Bytes before that text
    isOrdered:     bool
}

private enum TableAlign: u8
{
    Default
    Left
    Center
    Right
}

impl Markdown
{
    // Writes a text. `headingOffset` moves its headings down.
    mtd write(text: string, headingOffset: u32 = 0)
        where ends .lines
    {
        let first = .lines.count
        appendLines(ref .lines, text)
        .writeAdded(first, headingOffset)
    }

    // Writes lines that are already cut.
    mtd write(lines: [..] const string, headingOffset: u32 = 0)
        where ends .lines
    {
        let first = .lines.count
        .lines.add(lines)
        .writeAdded(first, headingOffset)
    }

    // Writes lines that are already pushed, and keeps them.
    mtd writeRange(first, last: u64, headingOffset: u32)
        where ends .lines
    {
        .depth += 1
        .writeBlocks(first, last, headingOffset)
        .depth -= 1
    }
}

private impl Markdown
{
    // Writes the lines from `first`, then removes them.
    mtd writeAdded(first: u64, headingOffset: u32)
    {
        .writeRange(first, .lines.count, headingOffset)
        .lines.remove(first, .lines.count - first)
    }

    mtd writeBlocks(first, last: u64, headingOffset: u32)
    {
        var index = first
        while index < last
        {
            let raw  = .lines[index]
            let line = trim(raw)
            var marker: ListMarker
            if line.count == 0
            {
                index += 1
            }
            else if .depth >= MaxDepth
            {
                .writeParagraph(ref index, last)
            }
            else if hasAt(line, 0, "<html>")
            {
                .writeHtml(ref index, last)
            }
            else if hasAt(line, 0, "```")
            {
                .writeFence(ref index, last)
            }
            else if isIndented(raw)
            {
                .writeIndentedCode(ref index, last)
            }
            else if line == "---"
            {
                .html.append("<hr>\n")
                index += 1
            }
            else if line[0] == '#' and .writeHeading(line, headingOffset)
            {
                index += 1
            }
            else if line[0] == '>'
            {
                .writeQuote(ref index, last, headingOffset)
            }
            else if line[0] == '|'
            {
                .writeTable(ref index, last)
            }
            else if readListMarker(raw, ref marker)
            {
                .writeList(ref index, last, marker, headingOffset)
            }
            else if hasAt(line, 0, "+ ")
            {
                .writeDescriptions(ref index, last, headingOffset)
            }
            else
            {
                .writeParagraph(ref index, last)
            }
        }
    }

    // Copies the lines up to `</html>` as they are.
    mtd writeHtml(index: *u64, last: u64)
    {
        let line = trim(.lines[deref index])
        if line.count > 6
        {
            .html.append(cut(line, 6))
            .html.append("\n")
        }

        deref index += 1
        while deref index < last
        {
            let raw  = .lines[deref index]
            let stop = find(raw, "</html>")
            deref index += 1
            .html.append(stop == Swag.U64.Max ? raw : cut(raw, 0, stop))
            .html.append("\n")
            if stop != Swag.U64.Max
            {
                break
            }
        }
    }

    mtd writeFence(index: *u64, last: u64)
    {
        let isSwag = trim(.lines[deref index]) == "```swag"
        deref index += 1
        .joined.clear()
        while deref index < last and not hasAt(trim(.lines[deref index]), 0, "```")
        {
            .joined.append(.lines[deref index])
            .joined.append("\n")
            deref index += 1
        }

        deref index += deref index < last ? 1 : 0
        if isSwag
        {
            appendCodeBlock(.html, .joined, ref .links)
        }
        else
        {
            appendPlainBlock(.html, .joined)
        }
    }

    mtd writeIndentedCode(index: *u64, last: u64)
    {
        .joined.clear()
        while deref index < last and isIndented(.lines[deref index])
        {
            .joined.append(withoutIndent(.lines[deref index]))
            .joined.append("\n")
            deref index += 1
        }

        appendPlainBlock(.html, .joined)
    }

    // Writes a line of `#` characters, a space and a title. Returns whether it is one.
    mtd writeHeading(line: string, headingOffset: u32)->bool
    {
        var level = 0_u64
        while level < line.count and line[level] == '#'
        {
            level += 1
        }

        if level == line.count or line[level] != ' '
        {
            return false
        }

        let title = trim(cut(line, level + 1))
        let digit = ['0'_u8 + cast(u8, Math.min(level + headingOffset, 6))]
        let tag   = Swag.makeString(ref digit[0], 1)
        .html.append("<h")
        .html.append(tag)
        .html.append(" id=\"")
        if .anchorPrefix.count
        {
            .html.append(.anchorPrefix)
            .html.append("_")
        }

        appendAnchor(.html, title)
        .html.append("\">")
        .writeInline(title)
        .html.append("</h")
        .html.append(tag)
        .html.append(">\n")
        return true
    }

    mtd writeQuote(index: *u64, last: u64, headingOffset: u32)
    {
        let first = .lines.count
        while deref index < last
        {
            let line = trim(.lines[deref index])
            if line.count == 0 or line[0] != '>'
            {
                break
            }

            .lines.add(cut(line, line.count > 1 and line[1] == ' ' ? 2 : 1))
            deref index += 1
        }

        .writeQuoteTitle(first)
        .writeAdded(first, headingOffset)
        .html.append("</div>\n")
    }

    // Opens a quote. Its first line can name a kind, which is then removed from it.
    mtd writeQuoteTitle(first: u64)
    {
        struct Kind { marker, css, title: string, icon, ownTitle: maybe string }

        let settings        = .settings
        let kinds: [?] Kind = [
            {"NOTE:",      "note",      "Note",      settings.quoteIconNote,      settings.quoteTitleNote},
            {"TIP:",       "tip",       "Tip",       settings.quoteIconTip,       settings.quoteTitleTip},
            {"WARNING:",   "warning",   "Warning",   settings.quoteIconWarning,   settings.quoteTitleWarning},
            {"ATTENTION:", "attention", "Attention", settings.quoteIconAttention, settings.quoteTitleAttention},
            {"EXAMPLE:",   "example",   "Example",   settings.quoteIconExample,   settings.quoteTitleExample}]

        let line = trim(.lines[first])
        for ref kind in kinds where hasAt(line, 0, kind.marker)
        {
            .lines[first] = trim(cut(line, kind.marker.count))
            .html.append("<div class=\"blockquote blockquote-")
            .html.append(kind.css)
            .html.append("\">\n<div class=\"blockquote-title-block\">")
            if kind.icon.count
            {
                .html.append(kind.icon)
                .html.append(" ")
            }

            .html.append("<span class=\"blockquote-title\">")
            appendEscaped(.html, kind.ownTitle.count ? unwrap kind.ownTitle : kind.title)
            .html.append("</span></div>\n")
            return
        }

        .html.append("<div class=\"blockquote blockquote-default\">\n")
    }

    // Writes the lines that start with `|`. The second one can give a header and the alignment of the columns.
    mtd writeTable(index: *u64, last: u64)
    {
        let first       = deref index
        var aligns: Array!{TableAlign}
        var cells:  Array!{string}
        var columnCount = 0_u64
        while deref index < last
        {
            let line = trim(.lines[deref index])
            if line.count == 0 or line[0] != '|'
            {
                break
            }

            cells.clear()
            appendCells(ref cells, line)
            columnCount = Math.max(columnCount, cells.count)
            deref index += 1
        }

        let hasHeader = deref index - first > 1 and .readAlignments(ref aligns, ref cells, first)
        if not hasHeader
        {
            aligns.clear()
        }

        aligns.resize(columnCount)
        .html.append("<table class=\"table-markdown\">\n")
        if hasHeader
        {
            .html.append("<thead>\n")
            .writeRow(ref cells, first, ref aligns, "th")
            .html.append("</thead>\n")
        }

        .html.append("<tbody>\n")
        for row in first + (hasHeader ? 2 : 0) until deref index
        {
            .writeRow(ref cells, row, ref aligns, "td")
        }

        .html.append("</tbody>\n</table>\n")
    }

    // Reads the second row of a table, and returns whether it separates a header from the rows.
    mtd readAlignments(aligns: *Array!{TableAlign}, cells: *Array!{string}, first: u64)->bool
    {
        cells.clear()
        appendCells(cells, .lines[first])
        let headerCount = cells.count
        cells.clear()
        appendCells(cells, .lines[first + 1])
        if cells.count != headerCount
        {
            return false
        }

        for cell in deref cells
        {
            let isLeft  = cell.count > 0 and cell[0] == ':'
            var dashes  = cut(cell, isLeft ? 1 : 0)
            let isRight = cell.count > 0 and cell[cell.count - 1] == ':'
            if isRight and dashes.count
            {
                dashes = cut(dashes, 0, dashes.count - 1)
            }

            if dashes.count < 3 or not isRepeated(dashes, '-')
            {
                return false
            }

            aligns.add(isLeft and isRight ? TableAlign.Center : isRight ? TableAlign.Right : isLeft ? TableAlign.Left : TableAlign.Default)
        }

        return true
    }

    mtd writeRow(cells: *Array!{string}, row: u64, aligns: *const Array!{TableAlign}, tag: string)
    {
        const Classes = ["", " class=\"align-left\"", " class=\"align-center\"", " class=\"align-right\""]

        cells.clear()
        appendCells(cells, .lines[row])
        .html.append("<tr>")
        for align, column in deref aligns
        {
            .html.append("<")
            .html.append(tag)
            .html.append(Classes[cast(u64, align)])
            .html.append(">")
            if column < cells.count and find(cells[column], "\\|") != Swag.U64.Max
            {
                .writeInline(withoutBarEscapes(cells[column]))
            }
            else if column < cells.count
            {
                .writeInline(cells[column])
            }

            .html.append("</")
            .html.append(tag)
            .html.append(">")
        }

        .html.append("</tr>\n")
    }

    mtd writeList(index: *u64, last: u64, firstMarker: ListMarker, headingOffset: u32)
    {
        .html.append(firstMarker.isOrdered ? "<ol>\n" : "<ul>\n")
        while deref index < last
        {
            var marker: ListMarker
            let isItem = readListMarker(.lines[deref index], ref marker)
            if not isItem or
               marker.indent != firstMarker.indent or
               marker.isOrdered != firstMarker.isOrdered
            {
                break
            }

            let first = .lines.count
            .lines.add(trim(cut(.lines[deref index], marker.contentOffset)))
            deref index += 1
            .addItemLines(index, last, marker)

            .html.append("<li>")
            let start = .html.length
            .writeAdded(first, headingOffset)
            .openParagraph(start)
            .html.append("</li>\n")
        }

        .html.append(firstMarker.isOrdered ? "</ol>\n" : "</ul>\n")
    }

    // Pushes the lines that continue an item, without their indentation.
    mtd addItemLines(index: *u64, last: u64, marker: ListMarker)
    {
        var followsBlank = false
        while deref index < last
        {
            let raw  = .lines[deref index]
            let line = trim(raw)
            if line.count == 0
            {
                .lines.add("")
                followsBlank = true
                deref index  += 1
                continue
            }

            var next: ListMarker
            let isItem = readListMarker(raw, ref next)
            if isItem and next.indent <= marker.indent
            {
                break
            }

            if (followsBlank or isItem or isIndented(raw) or startsBlock(line)) and indentOf(raw) <= marker.indent
            {
                break
            }

            .lines.add(isItem or startsBlock(line) ? withoutIndent(raw, marker.contentIndent) : line)
            followsBlank = false
            deref index  += 1
        }
    }

    // Removes the tags of the paragraph that starts an item, whose text was written from `start`.
    mtd openParagraph(start: u64)
    {
        if not hasAt(deref .html, start, "<p>")
        {
            return
        }

        .html.remove(start, 3)
        let stop = find(deref .html, "</p>\n", start)
        if stop != Swag.U64.Max
        {
            .html.remove(stop, stop + 5 == .html.length ? 5 : 4)
        }
    }

    mtd writeDescriptions(index: *u64, last: u64, headingOffset: u32)
    {
        while deref index < last and hasAt(trim(.lines[deref index]), 0, "+ ")
        {
            .html.append("<div class=\"description-list-title\"><p>")
            .writeInline(cut(trim(.lines[deref index]), 2))
            .html.append("</p></div>\n")
            deref index += 1

            let first = .lines.count
            while deref index < last
            {
                let raw = .lines[deref index]
                if not isIndented(raw) and trim(raw).count
                {
                    break
                }

                .lines.add(withoutIndent(raw))
                deref index += 1
            }

            .html.append("<div class=\"description-list-block\">\n")
            .writeAdded(first, headingOffset)
            .html.append("</div>\n")
        }
    }

    // Writes the lines up to a blank one or to the start of another block.
    mtd writeParagraph(index: *u64, last: u64)
    {
        let first = deref index
        .joined.clear()
        while deref index < last
        {
            let raw  = .lines[deref index]
            let line = trim(raw)
            var marker: ListMarker
            if line.count == 0
            {
                break
            }

            if deref index > first and (startsBlock(line) or isIndented(raw) or readListMarker(raw, ref marker))
            {
                break
            }

            if deref index > first
            {
                .joined.append(" ")
            }

            .joined.append(line)
            deref index += 1
        }

        .html.append("<p>")
        .writeInline(.joined)
        .html.append("</p>\n")
    }

    // Writes the text of a line with its links, its emphasis and its code.
    mtd writeInline(text: string)
    {
        var writer = InlineWriter{html: .html, links: ref .links, text: text}
        writer.run()
    }
}

// Reads the marker of an item, and returns whether the line has one.
private func readListMarker(line: string, marker: *ListMarker)->bool
{
    var at     = 0_u64
    var indent = 0_u64
    while at < line.count and (line[at] == ' ' or line[at] == '\t')
    {
        indent += line[at] == '\t' ? 4 : 1
        at     += 1
    }

    if hasAt(line, at, "* ") or hasAt(line, at, "- ")
    {
        deref marker = {indent, indent + 2, at + 2, false}
        return true
    }

    let digits = at
    while at < line.count and isDigit(line[at])
    {
        at += 1
    }

    if at == digits or not hasAt(line, at, ". ")
    {
        return false
    }

    deref marker = {indent, indent + at - digits + 2, at + 2, true}
    return true
}

private func isIndented(line: string)->bool => hasAt(line, 0, "    ") or hasAt(line, 0, "\t")

private func isRepeated(text: string, what: u8)->bool
{
    for c in text
    {
        if c != what
        {
            return false
        }
    }

    return true
}

// Returns whether a line without its blanks starts another block than a paragraph.
private func startsBlock(line: string)->bool
{
    switch line[0]
    {
    case '|', '>': return true
    case '-':      return line == "---"
    case '`':      return hasAt(line, 0, "```")
    case '+':      return hasAt(line, 0, "+ ")
    case '<':      return hasAt(line, 0, "<html>")
    case '#':      break
    default:       return false
    }

    var level = 0_u64
    while level < line.count and line[level] == '#'
    {
        level += 1
    }

    return level <= 6 and level < line.count and line[level] == ' '
}

private func indentOf(line: string)->u64
{
    var result = 0_u64
    for c in line
    {
        if c != ' ' and c != '\t'
        {
            break
        }

        result += c == '\t' ? 4 : 1
    }

    return result
}

// Removes up to `indent` columns from the start of a line.
private func withoutIndent(line: string, indent: u64)->string
{
    var at      = 0_u64
    var removed = 0_u64
    while at < line.count and removed < indent and (line[at] == ' ' or line[at] == '\t')
    {
        removed += line[at] == '\t' ? 4 : 1
        at      += 1
    }

    return cut(line, at)
}

// Removes one level of indentation: four spaces, or a tab.
private func withoutIndent(line: string)->string => cut(line, hasAt(line, 0, "    ") ? 4 : hasAt(line, 0, "\t") ? 1 : 0)

// Appends the texts between the bars of a line. A backslash makes a bar a part of the text.
private func appendCells(cells: *Array!{string}, line: string)
{
    let row   = trim(line)
    var start = row.count and row[0] == '|' ? 1_u64 : 0_u64
    var at    = start
    while at < row.count
    {
        if row[at] == '|'
        {
            cells.add(trim(cut(row, start, at)))
            start = at + 1
        }

        at += hasAt(row, at, "\\|") ? 2 : 1
    }

    // The last bar closes the line.
    if start < row.count or start < 2
    {
        cells.add(trim(cut(row, start)))
    }
}

private func withoutBarEscapes(cell: string)->String
{
    var result: #returntype
    for c, i in cell where not hasAt(cell, i, "\\|")
    {
        result.append(c)
    }

    return result
}

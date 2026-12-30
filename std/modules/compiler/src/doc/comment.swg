#global #[Swag.StrictSafety]
#global internal
#global namespace Doc

using Core

// Appends the lines of the comments written between `start` and `stop`, right before a declaration.
//
// A blank line separates a comment from what follows it, and a comment behind some code belongs to that code.
func appendLeadingComment(lines: *Array!{string}, text: string, start, stop: u64)
    where lines keeps text
    where ends lines
{
    let first = lines.count
    var at    = start
    while at < stop
    {
        if isSpace(text[at])
        {
            var breaks = 0_u32
            while at < stop and isSpace(text[at])
            {
                breaks += text[at] == '\n' or (text[at] == '\r' and not hasAt(text, at, "\r\n")) ? 1 : 0
                at     += 1
            }

            if breaks >= 2
            {
                lines.remove(first, lines.count - first)
            }

            continue
        }

        let next = endOfComment(text, at, stop)
        if startsLine(text, at)
        {
            appendComment(lines, cut(text, at, next), first)
        }
        else
        {
            lines.remove(first, lines.count - first)
        }

        at = next
    }
}

// Appends the comment that follows `offset` on its line, if there is one.
func appendTrailingComment(lines: *Array!{string}, text: string, offset: u64)
    where lines keeps text
    where ends lines
{
    var at = offset
    while at < text.count and text[at] != '\r' and text[at] != '\n'
    {
        if hasAt(text, at, "//") or hasAt(text, at, "/*")
        {
            var stop = at
            while stop < text.count and text[stop] != '\r' and text[stop] != '\n'
            {
                stop += 1
            }

            appendComment(lines, cut(text, at, stop), lines.count)
            return
        }

        at += 1
    }
}

// Returns the end of what starts at `at` between two tokens: a comment, or one byte that nothing explains.
func endOfComment(text: string, at, stop: u64)->u64
{
    var next = at + 1
    if hasAt(text, at, "//")
    {
        while next < stop and text[next] != '\n' and text[next] != '\r'
        {
            next += 1
        }

        return next
    }

    if not hasAt(text, at, "/*")
    {
        return next
    }

    var depth = 1_u32
    next += 1
    while next < stop and depth
    {
        let isOpen  = hasAt(text, next, "/*")
        let isClose = hasAt(text, next, "*/")
        depth += isOpen ? 1 : 0
        depth -= isClose ? 1 : 0
        next  += isOpen or isClose ? 2 : 1
    }

    return Math.min(next, stop)
}

private func startsLine(text: string, at: u64)->bool
{
    for i in reversed(at)
    {
        if text[i] == '\n' or text[i] == '\r'
        {
            return true
        }

        if not isSpace(text[i])
        {
            return false
        }
    }

    return true
}

// Appends the lines of a comment without its marks and its margin.
//
// The texts about the file or its license are not part of the documentation of what follows them. `first` is the
// first line of the documentation, which a block comment cleans of its blank ends.
func appendComment(lines: *Array!{string}, comment: string, first: u64)
    where lines keeps comment
    where ends lines
{
    const Ignored = ["//!", "// @LICENCE:", "// @LICENSE:", "// @ORIGIN:", "// @MODIFIED:", "// @NOTICE:"]

    for mark in Ignored where hasAt(comment, 0, mark)
    {
        return
    }

    if hasAt(comment, 0, "//")
    {
        lines.add(cut(comment, hasAt(comment, 2, " ") ? 3 : 2))
        return
    }

    var content = cut(comment, hasAt(comment, 0, "/*") ? 2 : 0)
    if content.count >= 2 and hasAt(content, content.count - 2, "*/")
    {
        content = cut(content, 0, content.count - 2)
    }

    let added = lines.count
    appendLines(lines, content)

    // The star that opens a documentation comment is a boundary, not a line without margin.
    var margin = Swag.U64.Max
    for i in added until lines.count
    {
        let line   = lines[i]
        let indent = countBlanks(line)
        if indent < line.count and trim(line) != "*"
        {
            margin = Math.min(margin, indent)
        }
    }

    margin = margin == Swag.U64.Max ? 0 : margin
    for i in added until lines.count
    {
        let line = cut(lines[i], Math.min(margin, lines[i].count))
        lines[i] = hasAt(line, 0, "* ") ? cut(line, 2) : hasAt(line, 0, "*") ? cut(line, 1) : line
    }

    var blanks = 0_u64
    while first + blanks < lines.count and trim(lines[first + blanks]).count == 0
    {
        blanks += 1
    }

    lines.remove(first, blanks)
    while lines.count > first and trim(lines[lines.count - 1]).count == 0
    {
        lines.removeBack()
    }
}

private func countBlanks(line: string)->u64
{
    for c, i in line
    {
        if c != ' ' and c != '\t'
        {
            return i
        }
    }

    return line.count
}

// Appends the lines of a file that document it as a whole, those that start with `//!`.
//
// Two groups of such lines are two paragraphs.
func appendFileComment(lines: *Array!{string}, text: string)
    where lines keeps text
    where ends lines
{
    var all: Array!{string}
    appendLines(ref all, text)
    let first       = lines.count
    var isContinued = false
    for line in all
    {
        let content = trim(line)
        if not hasAt(content, 0, "//!")
        {
            isContinued = false
            continue
        }

        if lines.count > first and not isContinued
        {
            lines.add("")
        }

        lines.add(cut(content, hasAt(content, 3, " ") ? 4 : 3))
        isContinued = true
    }
}

// Appends the comment that starts a file: the introduction of its module.
func appendHeaderComment(lines: *Array!{string}, text: string)
    where lines keeps text
    where ends lines
{
    let content = trim(text)
    if hasAt(content, 0, "/*")
    {
        let stop = find(content, "*/", 2)
        if stop != Swag.U64.Max
        {
            appendComment(lines, cut(content, 0, stop + 2), lines.count)
        }

        return
    }

    var all: Array!{string}
    appendLines(ref all, content)
    for line in all
    {
        let shown = trim(line)
        if not hasAt(shown, 0, "//")
        {
            break
        }

        appendComment(lines, shown, lines.count)
    }
}

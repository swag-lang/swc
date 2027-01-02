#global internal

using Core, Gui

// Smallest amount of source parsed at once. It sets the granularity of the reading, not a limit
// on the document.
private const MinHeadingSegment = 64 * 1024_u64

// What the lines read so far leave open. Nothing inside it can be a heading.
private enum HeadingSkip
{
    Nothing
    Fence
    Comment
    Preformatted
}

// Reads the run of backticks or tildes that opens or closes fenced code, as the view does; the
// length is zero on another line. `bare` tells that nothing follows the run, as on a closing fence.
private func fenceRun(trimmed: string)->struct {marker: u8, length: u32, bare: bool}
{
    if trimmed.count < 3 or (trimmed[0] != '`' and trimmed[0] != '~')
    {
        return {0, 0, false}
    }

    var run = 1_u64
    while run < trimmed.count and trimmed[run] == trimmed[0]
    {
        run += 1
    }

    if run < 3
    {
        return {0, 0, false}
    }

    return {trimmed[0], cast(u32, run), not Latin1.trim(trimmed[run to]).count}
}

// Builds the heading index of a document from consecutive segments, without keeping its source.
//
// Segments are cut at a blank line or before an ATX heading, and hold neither fenced code nor an
// HTML comment or preformatted block, which are dropped as they are read. A heading whose text
// holds a bracket is parsed again at the end, with the reference definitions of the whole file.
private struct HeadingIndex
{
    result:      Array!{DocumentHeading}
    references:  String
    suspects:    Array!{u64}        // Headings that may name a reference.
    sources:     Array!{String}     // Their source lines.
    segment:     String
    segmentAt:   u64     // Offset of the segment in the file.
    consumed:    u64     // Offset of the next line in the file.
    segmentSize: u64
    skip:        HeadingSkip
    marker:      u8      // Marker of the open fence.
    markers:     u32     // Length of the open fence.
    metadata:    bool    // Whether the front matter at the head of the file is still open.
}

private impl HeadingIndex
{
    // Parses the segment read so far and starts the next one at `next`.
    mtd flush(next: u64)
    {
        if not .segment.isEmpty()
        {
            // A front matter opens a file only; a blank line in front keeps a later `---` a break.
            let lead = .segmentAt ? 1_u64 : 0_u64
            var source: String
            if lead
            {
                source = "\n"
            }

            source += .segment
            var headings = Markdown.parseHeadings(source)
            for ref heading in headings
            {
                let local = heading.sourceOffset - lead
                heading.sourceOffset = .segmentAt + local

                let rest = .segment.toString()[local to]
                var end  = Utf8.indexOf(rest, '\n'_rune, 0)
                if end != Swag.U64.Max
                {
                    let second = Utf8.indexOf(rest, '\n'_rune, end + 1)
                    end = second == Swag.U64.Max ? rest.count : second
                }

                let spelled = rest[until Math.min(end, rest.count)]
                if Utf8.contains(spelled, "[")
                {
                    .suspects.add(.result.count)
                    .sources.add(String.from(spelled))
                }

                .result.add(heading)
            }
        }

        .segment.clear()
        .segmentAt = next
    }

    // Takes the next line, with its terminator.
    mtd add(line: string)
    {
        let start   = .consumed
        .consumed  += line.count
        let trimmed = Latin1.trim(line)

        switch .skip
        {
        case .Fence:
            let close = fenceRun(trimmed)
            if close.length >= .markers and close.marker == .marker and close.bare
            {
                .skip      = .Nothing
                .segmentAt = .consumed
            }

            return

        case .Comment:
            if Utf8.contains(trimmed, "-->")
            {
                .skip      = .Nothing
                .segmentAt = .consumed
            }

            return

        case .Preformatted:
            if Utf8.contains(trimmed, "</pre>")
            {
                .skip      = .Nothing
                .segmentAt = .consumed
            }

            return

        case .Nothing:
            break
        }

        if .metadata
        {
            .segment += line
            if start and (trimmed == "---" or trimmed == "...")
            {
                .metadata = false
            }

            return
        }

        let fence = fenceRun(trimmed)
        if fence.length
        {
            .flush(.consumed)
            .skip    = .Fence
            .marker  = fence.marker
            .markers = fence.length
            return
        }

        if Utf8.startsWith(trimmed, "<!--") and not Utf8.contains(trimmed, "-->")
        {
            .flush(.consumed)
            .skip = .Comment
            return
        }

        if Utf8.startsWith(trimmed, "<pre") and not Utf8.contains(trimmed, "</pre>")
        {
            .flush(.consumed)
            .skip = .Preformatted
            return
        }

        if trimmed.count and trimmed[0] == '[' and Utf8.contains(trimmed, "]:")
        {
            .references += trimmed
            .references += "\n"
        }

        if .segment.length >= .segmentSize and trimmed.count and trimmed[0] == '#'
        {
            .flush(start)
        }

        .segment += line

        // A document with neither blank line nor heading still has to be cut.
        if .segment.length >= .segmentSize and (not trimmed.count or .segment.length >= Math.max(.segmentSize, MinHeadingSegment) * 4)
        {
            .flush(.consumed)
        }
    }

    mtd resolveReferences()
    {
        if .references.isEmpty()
        {
            return
        }

        for index, at in .suspects
        {
            let parsed = Markdown.parseHeadings(Format.toString("\n%\n\n%", .sources[at], .references))
            if parsed.count
            {
                .result[index].title = parsed[0].title
            }
        }
    }
}

// Returns the headings of the Markdown file `fileName`, reading it one segment at a time.
func loadMarkdownHeadings(fileName: string)->Array!{DocumentHeading} fail => try indexMarkdownHeadings(fileName, MinHeadingSegment)

// Same, cutting the source into segments of about `segmentSize` bytes.
func indexMarkdownHeadings(fileName: string, segmentSize: u64)->Array!{DocumentHeading} fail
{
    var stream = try File.openReadLive(fileName)
    var index:  HeadingIndex
    index.segmentSize = Math.max(segmentSize, 1)

    var bytes: Array!{u8}
    bytes.resize(Math.max(segmentSize, 4))
    var pending: String
    var first = true
    for
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let count = try stream.read(bytes.toSlice())
        if not count
        {
            break
        }

        pending += cast(string, bytes.toSlice()[until count])
        if first and pending.length >= 4
        {
            let head = pending.toString()
            index.metadata = Utf8.startsWith(head, "---") or Utf8.startsWith(head, "\uFEFF---")
            first          = false
        }

        let text  = pending.toString()
        var start = 0_u64
        for
        {
            let feed = Utf8.indexOf(text, '\n'_rune, start)
            if feed == Swag.U64.Max
            {
                break
            }

            index.add(text[start until feed + 1])
            start = feed + 1
        }

        var rest = String.from(text[start to])
        pending = #move rest
    }

    if not pending.isEmpty()
    {
        index.add(pending)
    }

    index.flush(index.consumed)
    index.resolveReferences()
    return #move index.result
}

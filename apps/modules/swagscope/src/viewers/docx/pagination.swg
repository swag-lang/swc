#global internal
#global namespace Viewers.Docx

using Core, Gui

const MaxFootnoteBodyBlocks     = 2048
private const MaxMeasureBytes   = 2 * 1024 * 1024
private const MeasureBlockStart = "<div style=\"padding-top:0.01px;padding-bottom:0.01px;\">"

struct PageFootnote
{
    id:   String
    html: String
}

struct FootnotePart
{
    note:   u64
    start:  u64
    end:    u64
    reopen: String
    close:  String
}

struct FootnotePage
{
    bodyStart: u64
    bodyEnd:   u64
    noteStart: u64
    noteEnd:   u64
}

struct FootnotePagePlan
{
    pages:     Array!{FootnotePage}
    parts:     Array!{FootnotePart}
    heights:   Array!{f32}
    rules:     [2] f32
    oversized: bool
}

// Pending lines retain their original source slices and the measures of the authored section.
struct FootnoteContinuation
{
    notes:   Array!{PageFootnote}
    parts:   Array!{FootnotePart}
    heights: Array!{f32}
    rules:   [2] f32
    layout:  PageLayout
    paper:   bool
}

impl FootnoteContinuation
{
    mtd const matches(layout: *const PageLayout, paper: bool)->bool
    {
        return .layout.width - .layout.marginLeft - .layout.marginRight == layout.width - layout.marginLeft - layout.marginRight and
               .layout.height - .layout.marginTop - .layout.marginBottom == layout.height - layout.marginTop - layout.marginBottom and
               .layout.linePitch == layout.linePitch and
               .paper == paper
    }

    mtd const drain()->FootnotePagePlan
    {
        var plan = FootnotePagePlan{parts: .parts, heights: .heights, rules: .rules}
        fillFootnotePages(ref plan, [], [], [], .parts.count, cast(f32, .layout.height - .layout.marginTop - .layout.marginBottom) / 15, false)
        return plan
    }
}

private struct FootnoteMarkupTag
{
    name: string
    html: string
}

private struct FootnoteMarkupCursor
{
    offset: u64
    tags:   Array!{FootnoteMarkupTag}
}

private impl FootnoteMarkupCursor
{
    mtd readTo(markup: string, limit: u64)->bool
    {
        while .offset < limit
        {
            let open = Utf8.indexOf(markup, '<', .offset)
            if open >= limit
            {
                .offset = limit
                return true
            }

            if Utf8.startsWith(markup[open to], "<!--")
            {
                let close = Utf8.indexOf(markup, "-->", open + 4)
                if close == Swag.U64.Max or close + 3 > limit
                {
                    return false
                }

                .offset = close + 3
                continue
            }

            let close = Utf8.indexOf(markup, '>', open + 1)
            if close >= limit
            {
                return false
            }

            .offset = close + 1
            let closing = markup[open + 1] == '/'_u8
            let start   = open + (closing ? 2 : 1)
            var end     = start
            while end < close and not Latin1.isSpace(markup[end])
            {
                end += 1
            }

            let name = markup[start until end]
            if closing
            {
                if .tags.isEmpty() or .tags.back().name != name
                {
                    return false
                }

                .tags.removeAt(.tags.count - 1)
            }
            else if name != "br"
            {
                .tags.add({name, markup[open until close + 1]})
            }
        }

        return true
    }

    mtd const reopen()->String
    {
        var result: #returntype
        for tag in .tags
        {
            if tag.name == "p" and
               Utf8.contains(tag.html, "text-indent:") and
               Utf8.endsWith(tag.html, "\">")
            {
                result += tag.html[0 until tag.html.count - 2]
                result += "text-indent:0;\">"
            }
            else
            {
                result += tag.html
            }
        }

        return result
    }

    mtd const close()->String
    {
        var result: #returntype
        var index = .tags.count
        while index
        {
            index  -= 1
            result += Format.toString("</%>", .tags[index].name)
        }

        return result
    }
}

private func splitMeasuredNoteParts(parts: *Array!{FootnotePart},
                                    limits: *Array!{u64},
                                    notes: [..] const PageFootnote,
                                    starts: [..] const u64,
                                    lines: [..] const HtmlMeasuredLine,
                                    heights: [..] const f32,
                                    firstBlock: u64,
                                    room: f32)->Array!{f32}
{
    var result: #returntype
    var split:  Array!{FootnotePart}
    var counts: Array!{u64}
    counts.add(0)
    var lineIndex = 0_u64
    for ref part, index in deref parts
    {
        let block = firstBlock + index
        while lineIndex < lines.count and lines[lineIndex].block < block
        {
            lineIndex += 1
        }

        let height = heights[index]
        var start  = part.start
        var top    = 0.0_f32
        var reopen: String
        if height > room
        {
            let note   = notes[part.note].html.toString()
            var cursor = FootnoteMarkupCursor{offset: start}
            while lineIndex < lines.count and
                  lines[lineIndex].block == block and
                  split.count < MaxFootnoteBodyBlocks
            {
                let line = lines[lineIndex]
                lineIndex += 1
                if line.offset <= starts[index] or line.top <= top or line.top >= height
                {
                    continue
                }

                let cut = part.start + line.offset - starts[index]
                if cut <= start or cut >= part.end or not cursor.readTo(note, cut)
                {
                    break
                }

                split.add({part.note, start, cut, #move reopen, cursor.close()})
                result.add(line.top - top)
                reopen = cursor.reopen()
                start  = cut
                top    = line.top
            }
        }

        split.add({part.note, start, part.end, #move reopen})
        result.add(height - top)
        counts.add(split.count)
    }

    for ref limit in deref limits
    {
        deref limit = counts[deref limit]
    }

    deref parts = #move split
    return result
}

private func appendMeasuredBlock(output: *String, markup: string)
{
    // Keep a child's outer margins inside the box queried by the layout engine.
    deref output += MeasureBlockStart
    deref output += markup
    deref output += "</div>"
}

private func footnoteReferenceOffsets(body: string)->HashTable!{string, u64}
{
    const Prefix = "href=\"#docx-footnote-"
    var result: #returntype
    var offset = 0_u64
    while offset < body.count
    {
        let link = Utf8.indexOf(body, Prefix, offset)
        if link == Swag.U64.Max
        {
            break
        }

        let start = link + Prefix.count
        let end   = Utf8.indexOf(body, '"', start)
        if end == Swag.U64.Max
        {
            break
        }

        let id = body[start until end]
        if not result.tryFind(id)
        {
            result.add(id, link)
        }

        offset = end + 1
    }

    return result
}

func renderPageFootnotes(notes: [..] const PageFootnote, parts: [..] const FootnotePart, separator: string)->String
{
    var result: #returntype
    if not parts.count
    {
        return result
    }

    result += "<aside class=\"docx-footnotes\">"
    result += parts[0].start ? separator : "<hr>"
    var activeNote = Swag.U64.Max
    for ref part, index in parts
    {
        let note = ref notes[part.note]
        if part.note != activeNote
        {
            if activeNote != Swag.U64.Max
            {
                result += "</div>"
            }

            if part.start == 0
            {
                result += Format.toString("<div id=\"docx-footnote-%\">", note.id)
            }
            else
            {
                result += "<div class=\"docx-footnote-continuation\">"
            }

            activeNote = part.note
        }

        if not index
        {
            result += part.reopen
        }

        result += note.html[part.start until part.end]
        if index + 1 == parts.count
        {
            result += part.close
        }
    }

    result += "</div></aside>"
    return result
}

func planFootnotePages(body: string, bodyEnds: [..] const u64, notes: [..] const PageFootnote, layout: *const PageLayout, paper: bool, separator: string, carried: *const FootnoteContinuation, carryPastBreak: bool)->FootnotePagePlan
{
    var result: #returntype
    if not notes.count or layout.width <= 0 or layout.height <= 0
    {
        return result
    }

    let width  = cast(f32, layout.width - layout.marginLeft - layout.marginRight) / 15
    let height = cast(f32, layout.height - layout.marginTop - layout.marginBottom) / 15
    if width <= 0 or
       height <= 0 or
       body.count > MaxMeasureBytes or
       (bodyEnds.count ? bodyEnds[bodyEnds.count - 1] != body.count : body.count != 0)
    {
        return result
    }

    var source = paper ?
                 String.from("<style>p,h1,h2,h3,h4,h5,h6{margin:0;font-size:inherit;font-weight:normal}td{padding:0 7.2px}</style>") :
                 String.from("<style>td{padding:0 7.2px}</style>")
    source += layout.linePitch > 0 ? Format.toString("<body style=\"margin:0;line-height:%px\">", cast(f32, layout.linePitch) / 15) : String.from("<body style=\"margin:0\">")
    var bodyStart = 0_u64
    for end in bodyEnds
    {
        appendMeasuredBlock(ref source, body[bodyStart until end])
        bodyStart = end
    }

    appendMeasuredBlock(ref source, "<hr>")
    appendMeasuredBlock(ref source, separator)
    let firstNoteBlock = bodyEnds.count + 2

    var noteLimits:    Array!{u64}
    var measureStarts: Array!{u64}
    noteLimits.resize(bodyEnds.count)
    let references = footnoteReferenceOffsets(body)
    var bodyIndex  = 0_u64
    for noteIndex in carried.notes.count until notes.count
    {
        let note      = ref notes[noteIndex]
        let reference = references.tryFind(note.id.toString())
        if not reference
        {
            return result
        }

        while bodyIndex < bodyEnds.count and bodyEnds[bodyIndex] <= reference.value
        {
            bodyIndex += 1
        }

        if bodyIndex == bodyEnds.count
        {
            return result
        }

        var start = 0_u64
        while start < note.html.count
        {
            let close = Utf8.indexOf(note.html[start to], "</p>")
            let end   = close == Swag.U64.Max ? note.html.count : start + close + 4
            result.parts.add({noteIndex, start, end})
            measureStarts.add(source.count + MeasureBlockStart.count)
            appendMeasuredBlock(ref source, note.html[start until end])
            if source.count > MaxMeasureBytes or result.parts.count > MaxFootnoteBodyBlocks
            {
                return result
            }

            start = end
        }

        noteLimits[bodyIndex] = result.parts.count
    }

    var lines: Array!{HtmlMeasuredLine}
    let measuredBlocks = catch HtmlView.measureBodyBlocks(source, {width, height}, ref lines, firstNoteBlock) orelse {}
    let measures       = measuredBlocks.toSlice()
    if measures.count != firstNoteBlock + result.parts.count
    {
        return result
    }

    var completeHeight = 0.0_f32
    for measured, index in measures where index != bodyEnds.count + 1
    {
        completeHeight += measured
    }

    if carried.parts.isEmpty() and completeHeight <= height
    {
        return result
    }

    result.rules = [measures[bodyEnds.count], measures[bodyEnds.count + 1]]
    let newHeights = splitMeasuredNoteParts(ref result.parts,
                                            ref noteLimits,
                                            notes,
                                            measureStarts.toSlice(),
                                            lines.toSlice(),
                                            measures[firstNoteBlock until measures.count],
                                            firstNoteBlock,
                                            height - Math.max(result.rules[0], result.rules[1]))
    let carriedCount = carried.parts.count
    if carriedCount + result.parts.count > MaxFootnoteBodyBlocks * 2
    {
        return result
    }

    if carriedCount
    {
        var combined = carried.parts
        for ref part in result.parts
        {
            combined.add(#move deref part)
        }

        result.parts = #move combined
    }

    result.heights = carried.heights
    for height in newHeights
    {
        result.heights.add(height)
    }

    fillFootnotePages(ref result, bodyEnds, measures[0 until bodyEnds.count], noteLimits.toSlice(), carriedCount, height, carryPastBreak)
    return result
}

private func fillFootnotePages(plan: *FootnotePagePlan,
                               bodyEnds: [..] const u64,
                               bodyHeights: [..] const f32,
                               noteLimits: [..] const u64,
                               carriedCount: u64,
                               height: f32,
                               carryPastBreak: bool)
{
    let noteHeights = plan.heights.toSlice()
    var bodyIndex   = 0_u64
    var noteIndex   = 0_u64
    var noteLimit   = carriedCount
    var bodyStart   = 0_u64
    while bodyIndex < bodyEnds.count or noteIndex < plan.parts.count
    {
        let firstBody       = bodyIndex
        let firstNote       = noteIndex
        var used            = 0.0_f32
        let continuation    = noteIndex < plan.parts.count and plan.parts[noteIndex].start != 0
        let separatorHeight = plan.rules[continuation ? 1 : 0]

        // A continuation has priority, while still leaving room for the first two available
        // body blocks. Newly referenced notes queue in reading order behind that continuation.
        if noteIndex < noteLimit
        {
            var bodyReserve = 0.0_f32
            for block in bodyIndex until Math.min(bodyIndex + 2, bodyEnds.count)
            {
                bodyReserve += bodyHeights[block]
            }

            var noteHeight = separatorHeight
            if bodyIndex < bodyEnds.count and noteHeight + noteHeights[noteIndex] + bodyReserve > height
            {
                bodyReserve = bodyHeights[bodyIndex]
            }

            while noteIndex < noteLimit and noteHeight + noteHeights[noteIndex] + bodyReserve <= height
            {
                noteHeight += noteHeights[noteIndex]
                noteIndex  += 1
            }

            if noteIndex > firstNote
            {
                used = noteHeight
            }
        }

        var needsFirstNote = false
        while bodyIndex < bodyEnds.count
        {
            let nextLimit = Math.max(noteLimit, carriedCount + noteLimits[bodyIndex])
            let firstNew  = noteIndex == noteLimit and nextLimit > noteLimit
            var reserve   = firstNew or needsFirstNote ? noteHeights[noteIndex] : 0
            if (firstNew or needsFirstNote) and noteIndex == firstNote
            {
                reserve += separatorHeight
            }

            let next = used + bodyHeights[bodyIndex]
            if next + reserve > height and (bodyIndex > firstBody or noteIndex > firstNote)
            {
                break
            }

            used           = next
            noteLimit      = nextLimit
            needsFirstNote = needsFirstNote or firstNew
            bodyIndex      += 1
        }

        if noteIndex == firstNote and noteIndex < noteLimit
        {
            used += separatorHeight
        }

        while noteIndex < noteLimit
        {
            let next = used + noteHeights[noteIndex]
            if next > height and (bodyIndex > firstBody or noteIndex > firstNote)
            {
                break
            }

            plan.oversized = plan.oversized or next > height
            used           = next
            noteIndex      += 1
        }

        let bodyEnd = bodyIndex > firstBody ? bodyEnds[bodyIndex - 1] : bodyStart
        plan.pages.add({bodyStart, bodyEnd, firstNote, noteIndex})
        bodyStart = bodyEnd
        if carryPastBreak and bodyIndex == bodyEnds.count
        {
            break
        }
    }
}

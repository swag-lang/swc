#global internal
#global namespace Viewers.Docx

using Core, Gui

const MaxFootnoteBodyBlocks   = 2048
private const MaxMeasureBytes = 2 * 1024 * 1024

struct PageFootnote
{
    id:   String
    html: String
}

struct FootnotePart
{
    note:  u64
    start: u64
    end:   u64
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
    oversized: bool
}

private func appendMeasuredBlock(output: *String, markup: string)
{
    // Keep a child's outer margins inside the box queried by the layout engine.
    deref output += "<div style=\"padding-top:0.01px;padding-bottom:0.01px;\">"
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

func renderPageFootnotes(notes: [..] const PageFootnote, parts: [..] const FootnotePart)->String
{
    var result: #returntype
    if not parts.count
    {
        return result
    }

    result += "<aside class=\"docx-footnotes\"><hr>"
    var activeNote = Swag.U64.Max
    for part in parts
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

        result += note.html[part.start until part.end]
    }

    result += "</div></aside>"
    return result
}

func planFootnotePages(body: string, bodyEnds: [..] const u64, notes: [..] const PageFootnote, layout: *const PageLayout, paper: bool)->FootnotePagePlan
{
    var result: #returntype
    if not notes.count or layout.width <= 0 or layout.height <= 0 or not bodyEnds.count
    {
        return result
    }

    let width  = cast(f32, layout.width - layout.marginLeft - layout.marginRight) / 15
    let height = cast(f32, layout.height - layout.marginTop - layout.marginBottom) / 15
    if width <= 0 or
       height <= 0 or
       body.count > MaxMeasureBytes or
       bodyEnds[bodyEnds.count - 1] != body.count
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

    var noteLimits: Array!{u64}
    noteLimits.resize(bodyEnds.count)
    let references = footnoteReferenceOffsets(body)
    var bodyIndex  = 0_u64
    for ref note, noteIndex in notes
    {
        let reference = references.tryFind(note.id.toString())
        if not reference
        {
            return result
        }

        while bodyEnds[bodyIndex] <= reference.value
        {
            bodyIndex += 1
        }

        var start = 0_u64
        while start < note.html.count
        {
            let close = Utf8.indexOf(note.html[start to], "</p>")
            let end   = close == Swag.U64.Max ? note.html.count : start + close + 4
            result.parts.add({noteIndex, start, end})
            appendMeasuredBlock(ref source, note.html[start until end])
            if source.count > MaxMeasureBytes or result.parts.count > MaxFootnoteBodyBlocks
            {
                return result
            }

            start = end
        }

        noteLimits[bodyIndex] = result.parts.count
    }

    let measures = catch HtmlView.measureBodyBlocks(source, {width, height}) orelse {}
    if measures.count != bodyEnds.count + 1 + result.parts.count
    {
        return result
    }

    var completeHeight = 0.0_f32
    for measured in measures
    {
        completeHeight += measured
    }

    if completeHeight <= height
    {
        return result
    }

    let bodyHeights = measures[0 until bodyEnds.count]
    let ruleHeight  = measures[bodyEnds.count]
    let noteHeights = measures[bodyEnds.count + 1 to]
    bodyIndex = 0
    var noteIndex = 0_u64
    var noteLimit = 0_u64
    bodyStart = 0
    while bodyIndex < bodyEnds.count or noteIndex < result.parts.count
    {
        let firstBody = bodyIndex
        let firstNote = noteIndex
        var used      = 0.0_f32

        // A continuation has priority, while still leaving room for the first two available
        // body blocks. Newly referenced notes queue in reading order behind that continuation.
        if noteIndex < noteLimit
        {
            var bodyReserve = 0.0_f32
            for block in bodyIndex until Math.min(bodyIndex + 2, bodyEnds.count)
            {
                bodyReserve += bodyHeights[block]
            }

            var noteHeight = ruleHeight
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
            let nextLimit = Math.max(noteLimit, noteLimits[bodyIndex])
            let firstNew  = noteIndex == noteLimit and nextLimit > noteLimit
            var reserve   = firstNew or needsFirstNote ? noteHeights[noteIndex] : 0
            if (firstNew or needsFirstNote) and noteIndex == firstNote
            {
                reserve += ruleHeight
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
            used += ruleHeight
        }

        while noteIndex < noteLimit
        {
            let next = used + noteHeights[noteIndex]
            if next > height and (bodyIndex > firstBody or noteIndex > firstNote)
            {
                break
            }

            result.oversized = result.oversized or next > height
            used      = next
            noteIndex += 1
        }

        let bodyEnd = bodyIndex > firstBody ? bodyEnds[bodyIndex - 1] : bodyStart
        result.pages.add({bodyStart, bodyEnd, firstNote, noteIndex})
        bodyStart        = bodyEnd
    }

    return result
}

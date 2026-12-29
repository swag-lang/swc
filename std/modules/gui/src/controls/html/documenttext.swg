#global #[Swag.StrictSafety]
#global public

using Core

// One stretch of a page's text, and the part of a text node it was read from.
private struct HtmlTextRun
{
    start:       u64     // Where the stretch begins in the page's text.
    count:       u64     // Its length there.
    node:        u32
    sourceStart: u64     // Where it begins in the decoded text of its node.
    sourceCount: u64     // Its length there. A collapsed space can stand for several bytes.
}

// A place in one text node of a document.
internal struct HtmlTextPlace
{
    node = HtmlNoNode
    offset: u64
}

// The text of an HTML page as it is read, for finding words in it.
//
// White space is collapsed the way a browser lays it out, except inside preformatted elements.
// Inline markup leaves no trace, so a phrase stays whole across a link or an emphasis, and a line
// feed separates blocks, table cells and forced line breaks, so a phrase never runs from one into
// the next. A no-break space reads as a space and a soft hyphen is left out.
//
// Offsets in [[Gui.HtmlDocumentText.text]] name a passage for [[Gui.HtmlView.revealText]]. They
// depend only on the markup: a page parsed here and the same page in a view share them, whatever
// its width and its style sheets.
struct HtmlDocumentText
{
    public
    {
        text: String     // The page's text in document order, encoded in UTF-8.
    }

    internal
    {
        runs: Array!{HtmlTextRun}
    }
}

impl HtmlDocumentText
{
    // Reads the text of a complete HTML source without creating a view.
    //
    // No linked resource is opened, so text a style sheet hides is included. Memory use grows with
    // the source; callers choose its bound.
    func parse(source: string)->HtmlDocumentText
        where ends any HtmlDocument.nodes
    {
        var document = HtmlDocument.create()
        var parser: HtmlParser
        document.reserveForSource(source.count)
        parser.start(ref document)
        parser.feed(source)
        parser.finish()
        return HtmlDocumentText.read(ref document)
    }

    // Walks a tree in document order. The walk keeps no stack, so its depth is not bounded here.
    internal func read(document: *const HtmlDocument)->HtmlDocumentText
    {
        var result:  #returntype
        var node      = 0_u32
        var space:   bool     // White space was read and the next word has not been.
        var spaceAt: HtmlTextRun
        var preserved = HtmlNoNode
        for
        {
            let current = document.constNode(node)
            var descend = current.kind != .Text
            if current.kind == .Text
            {
                result.addNode(document.textOf(node), node, preserved != HtmlNoNode, ref space, ref spaceAt)
            }
            else if current.kind == .Element
            {
                if HtmlDocumentText.isUnread(current.tag)
                {
                    descend = false
                }
                else if not HtmlDocumentText.isInline(current.tag)
                {
                    result.breakLine(ref space)
                }

                if descend and
                   preserved == HtmlNoNode and
                   (current.tag == .Pre or current.tag == .TextArea)
                {
                    preserved = node
                }
            }

            if descend and current.firstChild != HtmlNoNode
            {
                node = current.firstChild
                continue
            }

            // Climb until a node has a next sibling, closing each element on the way.
            for
            {
                let done = document.constNode(node)
                if done.kind == .Element and
                   not HtmlDocumentText.isInline(done.tag) and
                   not HtmlDocumentText.isUnread(done.tag)
                {
                    result.breakLine(ref space)
                }

                if preserved == node
                {
                    preserved = HtmlNoNode
                }

                if done.nextSibling != HtmlNoNode
                {
                    node = done.nextSibling
                    break
                }

                if done.parent == HtmlNoNode
                {
                    return result
                }

                node = done.parent
            }
        }
    }

    // Reports whether an element holds nothing a reader sees as text.
    private func isUnread(tag: HtmlTag)->bool => HtmlDocument.isSkippedTag(tag) or tag == .Head or tag == .Style

    // Reports white space as HTML defines it. The bytes of a longer UTF-8 character are never space,
    // which `Latin1.isSpace` would take 0x85 and 0xA0 for.
    private func isBlank(byte: u8)->bool => byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r' or byte == '\f'

    // Reports whether an element continues the line it stands on. An unknown element does.
    private func isInline(tag: HtmlTag)->bool
    {
        switch tag
        {
        case .Unknown, .A, .Abbr, .B, .Cite, .Code, .Del, .Dfn, .Em, .Embed, .I, .Img, .Ins,
             .Kbd, .Label, .Mark, .Output, .Picture, .Progress, .Q, .Rp, .Rt, .Ruby, .S,
             .Samp, .Small, .Source, .Span, .Strong, .Sub, .Sup, .Time, .Track, .U, .Var, .Wbr:
            return true

        default: return false
        }
    }

    // Ends the current line, dropping the white space before it.
    private mtd breakLine(space: *bool)
    {
        deref space = false
        if .text.length and .text[.text.length - 1] != '\n'
        {
            .text += "\n"
        }
    }

    // Records a stretch, continuing the previous one when both follow the bytes of one node: a run for
    // each word would weigh more than the text of a long document.
    private mtd addRun(run: HtmlTextRun)
    {
        if not .runs.isEmpty()
        {
            let last = ref .runs[.runs.count - 1]
            if last.node == run.node and
               last.count == last.sourceCount and
               run.count == run.sourceCount and
               last.start + last.count == run.start and
               last.sourceStart + last.sourceCount == run.sourceStart
            {
                last.count       += run.count
                last.sourceCount += run.count
                return
            }
        }

        .runs.add(run)
    }

    private mtd addNode(source: string, node: u32, preserved: bool, space: *bool, spaceAt: *HtmlTextRun)
    {
        var index: u64
        while index < source.count
        {
            let character = source[index]
            let blank     = HtmlDocumentText.isBlank(character)
            if blank and not preserved
            {
                let first = index
                while index < source.count and HtmlDocumentText.isBlank(source[index])
                {
                    index += 1
                }

                // The first node to offer white space keeps it, as it does on screen.
                if not deref space and .text.length and .text[.text.length - 1] != '\n'
                {
                    deref space   = true
                    deref spaceAt = {0, 1, node, first, index - first}
                }

                continue
            }

            if deref space
            {
                deref space   = false
                spaceAt.start = .text.length
                .text         += " "
                .addRun(deref spaceAt)
            }

            // A no-break space and a soft hyphen are both two bytes opening with 0xC2.
            if character == 0xC2 and
               index + 1 < source.count and
               (source[index + 1] == 0xA0 or source[index + 1] == 0xAD)
            {
                if source[index + 1] == 0xA0
                {
                    .addRun({.text.length, 1, node, index, 2})
                    .text += " "
                }

                index += 2
                continue
            }

            let first = index
            while index < source.count and
                  (preserved or not HtmlDocumentText.isBlank(source[index])) and
                  not (source[index] == 0xC2 and
                       index + 1 < source.count and
                       (source[index + 1] == 0xA0 or source[index + 1] == 0xAD))
            {
                index += 1
            }

            .addRun({.text.length, index - first, node, first, index - first})
            .text += source[first until index]
        }
    }

    // Returns the index of the run holding a byte of the text, or the last one starting before it.
    private mtd const runAt(offset: u64)->u64
    {
        var first = 0_u64
        var end   = .runs.count
        while first < end
        {
            let middle = first + (end - first) / 2
            if .runs[middle].start <= offset
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        return first ? first - 1 : 0
    }

    // Returns where a non-empty passage begins and ends in the tree. A passage outside the text, or
    // one made of separators alone, has no place.
    internal mtd const locate(offset, length: u64)->struct { first: HtmlTextPlace, last: HtmlTextPlace }
    {
        var result: #returntype
        if not length or offset >= .text.length or length > .text.length - offset
        {
            return result
        }

        // A separator belongs to no node, so the ends move inwards past them.
        let end = offset + length
        for index in .runAt(offset) until .runs.count
        {
            let run = ref .runs[index]
            if run.start >= end
            {
                break
            }

            if run.start + run.count <= offset
            {
                continue
            }

            if result.first.node == HtmlNoNode
            {
                let into = offset > run.start ? offset - run.start : 0
                result.first = {run.node, run.sourceStart + into}
            }

            let full = end >= run.start + run.count
            result.last = {run.node, full ? run.sourceStart + run.sourceCount : run.sourceStart + end - run.start}
        }

        return result
    }

    // Returns the first byte of the text at or after a place in the tree, or its length.
    internal mtd const offsetAfter(place: HtmlTextPlace)->u64
    {
        for run in .runs where run.node > place.node or run.node == place.node and run.sourceStart + run.sourceCount > place.offset
        {
            let into = run.node == place.node and place.offset > run.sourceStart ? place.offset - run.sourceStart : 0
            return run.start + Math.min(into, run.count)
        }

        return .text.length
    }

    // Blanks the text of the nodes a view does not show. The offsets of the rest do not move.
    internal mtd blank(run: HtmlTextRun)
    {
        for index in run.start until run.start + run.count
        {
            .text[index] = '\n'
        }
    }
}

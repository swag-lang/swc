#global #[Swag.StrictSafety]
#global public

using Core

// An owned logical text location in an unchanged HTML source.
//
// Capture with [[Gui.HtmlView.readingPosition]] and restore after changing typography or width
// with [[Gui.HtmlView.restoreReadingPosition]]. It contains no view or text pointers and may
// outlive the view. It is valid only for the same unchanged, decoded document source; it is not
// a persistent serialization format. A default value has no location.
#[Swag.Opaque]
struct HtmlReadingPosition
{
    internal
    {
        sourceOffset: u64
        textOffset:   u64
        lineFraction: f32
        hasValue:     bool
        atStart:      bool
    }
}

impl HtmlReadingPosition
{
    // Reports whether this value contains a captured text location.
    mtd const isValid()->bool => .hasValue

    // Returns the source byte offset for the captured text node, or `U64.Max` when absent.
    mtd const sourceByteOffset()->u64 => .hasValue ? .sourceOffset : Swag.U64.Max

    // Returns the decoded document text offset within the captured source node.
    mtd const decodedTextOffset()->u64 => .hasValue ? .textOffset : Swag.U64.Max

    // Returns the viewport's fractional position within the captured line, from 0 to 1.
    mtd const fractionWithinLine()->f32 => .hasValue ? .lineFraction : 0

    // Reports whether the captured location is at the document start.
    mtd const isAtStart()->bool => .hasValue and .atStart
}

// The most an inline item reaches past the line that holds it, whose height an author can set
// smaller than the text.
private const HtmlLineOverhang = 400.0_f32

impl HtmlView
{
    // Returns the current local source path, or an empty string for in-memory content.
    //
    // The returned string is borrowed until this view changes its file or is destroyed.
    public mtd const sourceFileName()->string => .fileName.toString()

    mtd const isRootReadingBox(index: u32)->bool
    {
        var current = index
        while current != HtmlNoNode
        {
            let box   = .layout.constBox(current)
            let style = .layout.constStyle(box.style)
            if box.scrollable or style.position == .Fixed or style.position == .Sticky
            {
                return false
            }

            current = box.parent
        }

        return true
    }

    // Captures the first text line reaching below `line`, a document coordinate inside the view.
    private mtd const firstTextBelow(line: f32)->HtmlReadingPosition
    {
        if .virtualSource
        {
            return {}
        }

        let bottom = .horizontalPagination and not .layout.pages.isEmpty() ? .layout.pages[.pageIndex].bottom : .scroll.scrollPosition().y + .scroll.view.paddedClientRect().height
        return .firstTextBetween(line, bottom)
    }

    // Captures the first text line between two coordinates of the layout.
    mtd const firstTextBetween(line, bottom: f32)->HtmlReadingPosition
    {
        var result: HtmlReadingPosition
        var best = Swag.F32.Inf
        var left = Swag.F32.Inf
        for ref box, index in .layout.boxes
        {
            // Lines are in order, so most boxes of a long document are out of view at a glance.
            if box.lines.isEmpty() or
               box.lines[0].top - HtmlLineOverhang >= bottom or
               box.lines[box.lines.count - 1].top + box.lines[box.lines.count - 1].height + HtmlLineOverhang <= line or
               not .isRootReadingBox(cast(u32, index))
            {
                continue
            }

            for ref item in box.items
            {
                if item.kind != .Text or
                   not item.visible or
                   item.node == HtmlNoNode or
                   item.sourceStart >= item.sourceEnd
                {
                    continue
                }

                let node = .document.constNode(item.node)
                if node.kind != .Text or not .layout.constStyle(item.style).visible
                {
                    continue
                }

                let height = Math.max(item.ascent + item.descent, 1)
                if item.y + height <= line or item.y >= bottom
                {
                    continue
                }

                if item.y > best or (item.y == best and item.x >= left)
                {
                    continue
                }

                best                = item.y
                left                = item.x
                result.sourceOffset = node.sourceOffset
                result.textOffset   = item.sourceStart
                result.lineFraction = Math.clamp((line - item.y) / height, 0, 1)
                result.hasValue     = true
                result.atStart      = line <= 0
            }
        }

        return result
    }

    // Captures the first visible text passage independently of its current pixel position.
    //
    // The result owns no resources. Empty/image-only documents and virtual source windows return
    // an invalid position. Fixed/sticky content and independent scroll regions are excluded.
    // Streaming documents can capture text that has already been laid out.
    // The document origin is retained exactly, including leading margins.
    mtd const readingPageTop()->f32 => .horizontalPagination and not .layout.pages.isEmpty() ? .layout.pages[.pageIndex].top : .scroll.scrollPosition().y

    private mtd const pageAtPosition(position: HtmlReadingPosition)->u64
    {
        if position.atStart
        {
            return 0
        }

        for ref box in .layout.boxes
        {
            for ref item in box.items where item.kind == .Text and
                                            item.node != HtmlNoNode and
                                            item.sourceStart <= position.textOffset and
                                            item.sourceEnd > position.textOffset and
                                            .document.constNode(item.node).sourceOffset == position.sourceOffset
            {
                return .layout.pageAt(item.y)
            }
        }

        return .pageIndex
    }

    mtd const readingPosition()->HtmlReadingPosition => .firstTextBelow(.readingPageTop())

    // Returns the source byte offset of the text being read, or `U64.Max` when there is none.
    //
    // It is the first text below the air a reveal keeps above its destination, so the heading
    // [[Gui.HtmlView.revealFileOffset]] or a fragment brought into view is the one being read:
    // the last one of [[Gui.HtmlView.headings]] at or before the offset. The offset addresses the
    // current source like a heading's. When no text reaches below that air, the first visible
    // text answers; the offset is unavailable wherever [[Gui.HtmlView.readingPosition]] is invalid.
    mtd const readingOffset()->u64
    {
        let top     = .readingPageTop()
        var reading = .firstTextBelow(top + HtmlRevealClearance)
        if not reading.hasValue
        {
            reading = .firstTextBelow(top)
        }

        return reading.hasValue ? reading.sourceOffset : Swag.U64.Max
    }

    // Returns the share of the document above the top of the view, from 0 at the top to 1 once
    // the end is on screen, as a reading progress shows it.
    //
    // A scroll position is a whole pixel while the extent is not, so a view scrolled as far as it
    // goes can stop half a pixel short of the extent: it is at the end all the same.
    mtd const readingProgress()->f32
    {
        if .horizontalPagination
        {
            return .layout.pages.count <= 1 ? 1 : cast(f32, .pageIndex) / cast(f32, .layout.pages.count - 1)
        }

        let extent   = .scroll.scrollSize.y - .scroll.clientRect().height
        let position = .scroll.scrollPosition().y
        return extent > 0 and extent - position > 0.5 ? Math.clamp(position / extent, 0, 1) : 1
    }

    // Restores a captured text passage in the currently laid-out, unchanged HTML source.
    //
    // Returns false without scrolling when the position is invalid, its text is not laid out
    // yet, or the view uses a virtual source window. While streaming, retry after
    // [[Gui.HtmlView.sigDocumentChanged]]. A successful restore preserves the position within
    // the text line at the viewport top, subject to the document's scroll bounds. It does not
    // change selection, search, keyboard focus or independently scrolled elements.
    //
    // ```swag
    // let passage = view.readingPosition()
    // view.setDocumentStyle(style)
    // discard view.restoreReadingPosition(passage)
    // ```
    mtd restoreReadingPosition(position: HtmlReadingPosition)->bool
    {
        if not position.hasValue or .virtualSource
        {
            return false
        }

        // A layout still being worked out is about to replace this one.
        if .preparation and not .preparation.disposing
        {
            .pendingPosition = position
            return true
        }

        if position.atStart
        {
            if .horizontalPagination
            {
                return .showPage(0)
            }

            .scroll.setScrollPos(.scroll.scrollPosition().x, 0)
            return true
        }

        var node = HtmlNoNode
        for index in .document.nodes.count
        {
            let candidate = .document.constNode(cast(u32, index))
            if candidate.kind == .Text and candidate.sourceOffset == position.sourceOffset
            {
                node = cast(u32, index)
                break
            }
        }

        if node == HtmlNoNode
        {
            return false
        }

        for ref box, index in .layout.boxes
        {
            if not box.items.count or not .isRootReadingBox(cast(u32, index))
            {
                continue
            }

            for ref item in box.items where item.node == node and
                                            item.kind == .Text and
                                            item.visible and
                                            item.sourceStart <= position.textOffset and
                                            item.sourceEnd > position.textOffset
            {
                if not .layout.constStyle(item.style).visible
                {
                    continue
                }

                let height = Math.max(item.ascent + item.descent, 1)
                if .horizontalPagination
                {
                    return .showPage(.layout.pageAt(item.y + height * position.lineFraction))
                }

                .scroll.setScrollPos(.scroll.scrollPosition().x, Math.max(item.y + height * position.lineFraction, 0))
                .canvas.invalidate()
                return true
            }
        }

        return false
    }

    // Restores a durable logical location without serializing [[Gui.HtmlReadingPosition]].
    // The source offsets must address the same unchanged decoded document, and `lineFraction`
    // must be finite and between 0 and 1. Returns false when the location is invalid or not laid out.
    public mtd restoreReadingPosition(sourceOffset, textOffset: u64, lineFraction: f32, atStart = false)->bool
    {
        if not atStart and (sourceOffset == Swag.U64.Max or textOffset == Swag.U64.Max)
        {
            return false
        }

        if not Math.isFinite(lineFraction) or lineFraction < 0 or lineFraction > 1
        {
            return false
        }

        var position: HtmlReadingPosition
        position.sourceOffset = sourceOffset
        position.textOffset   = textOffset
        position.lineFraction = lineFraction
        position.hasValue     = true
        position.atStart      = atStart
        return .restoreReadingPosition(position)
    }
}

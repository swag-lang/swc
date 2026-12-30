#global internal

using Core

// One resident window of a source too large to be laid out whole, in bytes of the file.
struct HtmlVirtualWindow
{
    requested: u64     // The offset the window was asked for.
    start:     u64
    end:       u64
}

// A passage on screen, kept in place while another window replaces the resident one.
struct HtmlVirtualAnchor
{
    offset: u64     // Where the passage is in the file.
    lead:   f32     // How far below the top of its line the viewport starts.
    found:  bool
}

impl HtmlView
{
    // Reads the window of the file around an offset, with the shell that styles it.
    private mtd readVirtualWindow(requestedOffset: u64, source: *String)->HtmlVirtualWindow
    {
        var result: #returntype
        result.requested = Math.clamp(requestedOffset, .virtualContentStart, .fileSize)
        let wanted = result.requested > .virtualContentStart + HtmlVirtualLookBehind ? result.requested - HtmlVirtualLookBehind : .virtualContentStart

        .stream = catch File.openReadLive(.fileName.toString()) { return result }
        defer .stream.close()
        let actual = Math.min(wanted, .fileSize)
        discard catch .stream.seek(.Begin, actual)
        var bytes: Array!{u8}
        bytes.resize(Math.min(HtmlVirtualWindowSize + HtmlVirtualLookBehind * 2, .fileSize - actual))
        let count = catch .stream.read(bytes.toSlice()) { return result }
        bytes.resize(count)
        let chunk = Text.decode(bytes.toSlice(), .Utf8)

        var begin = 0_u64
        if actual != .virtualContentStart
        {
            // The seek begins inside an arbitrary source line. Drop only that incomplete line;
            // keeping the rest of the look-behind makes the requested point land near the middle
            // of the resident window instead of immediately scheduling the same seek again.
            let anchor = .virtualPreformatted ? Utf8.indexOf(chunk.toString(), "\n<a ", 0, .Latin1NoCase) : Swag.U64.Max
            if anchor != Swag.U64.Max
            {
                begin = anchor + 1
            }
            else
            {
                let line = Utf8.indexOf(chunk.toString(), '\n'_rune)
                if line != Swag.U64.Max
                {
                    begin = line + 1
                }
            }
        }

        var end = Math.min(begin + HtmlVirtualWindowSize, chunk.length)
        if end < chunk.length
        {
            let boundary = Utf8.indexOf(chunk.toString(), "\n<a ", end, .Latin1NoCase)
            if boundary != Swag.U64.Max
            {
                end = boundary + 1
            }
        }

        if end > begin
        {
            result.start = actual + begin
            result.end   = actual + end
            deref source = String.from(.virtualPrefix.toString())
            source.append(chunk.toString()[begin until end])
            source.append(.virtualSuffix.toString())
        }

        return result
    }

    // Materializes one deterministic byte window of a generated source page at once. Replacing the
    // window releases the previous document's text, nodes, styles and boxes before parsing the
    // next one, so memory depends on this constant window rather than on file size.
    mtd loadVirtualWindow(requestedOffset: u64, requestedY = -1.0_f32)->bool
    {
        .virtualRepositioning = true
        defer .virtualRepositioning = false
        var source: String
        let window = .readVirtualWindow(requestedOffset, ref source)
        if window.end <= window.start
        {
            return false
        }

        .releasePreparation()
        let anchor = requestedY >= 0 ? .virtualAnchor() : HtmlVirtualAnchor{}
        .document.clear()
        .document.expectPage(.fileName.toString())
        .styles.clear()
        .parser.start(ref .document)
        .layout.boxes.clear()
        .layout.root = HtmlNoNode
        .images.clear()
        .images.basePath = Path.directoryName(.fileName.toString()) orelse ""
        .enterVirtualWindow(ref window)
        .parser.feed(source.toString())
        .parser.finish()
        .sourceDone = true
        .rebuild()
        .placeVirtualWindow(anchor, window.requested, requestedY)
        .resolvePending()
        .canvas.invalidate()
        return true
    }

    // Forgets what named nodes of the previous window, and records the new one.
    mtd enterVirtualWindow(window: *const HtmlVirtualWindow)
    {
        .searchNode         = HtmlNoNode
        .searchEndNode      = HtmlNoNode
        .hovered            = HtmlNoNode
        .focusedLink        = HtmlNoNode
        .fragmentTarget     = HtmlNoNode
        .virtualWindowStart = window.start
        .virtualWindowEnd   = window.end
        .bytesRead          = window.end
        .clearSelection()
    }

    // Prepares the window the reader is heading to on a worker, or loads it when it is on screen.
    mtd advanceVirtualWindow()
    {
        .virtualPendingSeek = false
        if .leavesVirtualWindow(.scroll.scrollPosition().y)
        {
            discard .loadVirtualWindow(.virtualPendingOffset, .virtualPendingY)
            return
        }

        var source: String
        let window = .readVirtualWindow(.virtualPendingOffset, ref source)
        if window.end > window.start and (window.start != .virtualWindowStart or window.end != .virtualWindowEnd)
        {
            .startPreparation(.Window, source.toString(), window)
        }
    }

    // Requests another window before the viewport reaches the end of the resident one.
    mtd followVirtualScroll(oldY, newY: f32)
        where ends any Application.timers
    {
        if not .virtualSource or .virtualHeight <= 0 or .fileSize <= .virtualContentStart
        {
            return
        }

        // Prefetch in rendered screens. Byte margins cannot cover a tall viewport or
        // account for CSS that gives neighboring source ranges very different heights.
        let viewport = .scroll.view.paddedClientRect()
        let margin   = Math.min(viewport.height * HtmlStreamLookAhead, .layout.documentHeight / 4)
        let end      = .virtualOrigin + .layout.documentHeight
        let before   = .virtualWindowStart > .virtualContentStart and
                       newY < oldY and
                       newY < .virtualOrigin + margin
        let after   = .virtualWindowEnd < .fileSize and newY > oldY and newY + viewport.height + margin > end
        let outside = .leavesVirtualWindow(newY)
        if not before and not after and not outside
        {
            .virtualPendingSeek = false
            return
        }

        let step   = Math.abs(newY - oldY)
        let nearby = step <= viewport.height

        // A step within the look-ahead is still measured from the text on screen: the estimate of
        // the whole height can be far enough off to name a passage read long ago.
        .virtualPendingOffset = .virtualOffsetAt(newY, step <= viewport.height * HtmlStreamLookAhead or not outside)
        .virtualPendingY      = newY
        .virtualPendingSeek   = true
        if outside and nearby
        {
            // Complete a delayed window replacement before the next paint.
            .virtualPendingSeek = false
            discard .loadVirtualWindow(.virtualPendingOffset, newY)
        }

        .scheduleMore()
    }

    // Reports whether the viewport at `y` shows more than the resident window holds.
    mtd const leavesVirtualWindow(y: f32)->bool
    {
        let bottom = y + .scroll.view.paddedClientRect().height
        return y < .virtualOrigin or bottom > .virtualOrigin + .layout.documentHeight
    }

    // Returns the file offset shown at `y`: read from the resident window around it, and in
    // proportion of the whole file elsewhere.
    private mtd const virtualOffsetAt(y: f32, resident: bool)->u64
    {
        if resident and .layout.documentHeight > 0
        {
            let ratio  = (y - .virtualOrigin) / .layout.documentHeight
            let offset = cast(f64, .virtualWindowStart) + cast(f64, ratio) * cast(f64, .virtualWindowEnd - .virtualWindowStart)
            return cast(u64, Math.clamp(offset, cast(f64, .virtualContentStart), cast(f64, .fileSize)))
        }

        let ratio = Math.clamp(y / .virtualHeight, 0, 1)
        return .virtualContentStart + cast(u64, ratio * cast(f32, .fileSize - .virtualContentStart))
    }

    // Captures the first line on screen by its place in the file.
    mtd const virtualAnchor()->HtmlVirtualAnchor
    {
        let top     = .scroll.scrollPosition().y - .virtualOrigin
        let passage = .firstTextBetween(top, top + .scroll.view.paddedClientRect().height)
        let node    = passage.hasValue ? .nodeAtSourceOffset(passage.sourceOffset) : HtmlNoNode
        let shell   = .virtualPrefix.length
        if node == HtmlNoNode or passage.sourceOffset < shell
        {
            return {}
        }

        let offset = .virtualWindowStart + passage.sourceOffset - shell + passage.textOffset
        let line   = .virtualLineAt(offset)
        return line == Swag.F32.Inf ? HtmlVirtualAnchor{} : HtmlVirtualAnchor{offset, top - line, true}
    }

    // Returns where the text at a file offset is laid out, or infinity when it is not resident.
    mtd const virtualLineAt(offset: u64)->f32
    {
        if offset < .virtualWindowStart or offset >= .virtualWindowEnd
        {
            return Swag.F32.Inf
        }

        let source = offset - .virtualWindowStart + .virtualPrefix.length
        var node   = HtmlNoNode
        for index in .document.nodes.count
        {
            let candidate = .document.constNode(cast(u32, index))
            if candidate.kind == .Text and
               candidate.sourceOffset <= source and
               (node == HtmlNoNode or candidate.sourceOffset >= .document.constNode(node).sourceOffset)
            {
                node = cast(u32, index)
            }
        }

        if node == HtmlNoNode
        {
            return Swag.F32.Inf
        }

        let text = source - .document.constNode(node).sourceOffset
        for ref box, index in .layout.boxes where box.items.count and .isRootReadingBox(cast(u32, index))
        {
            for ref item in box.items where item.node == node and
                                            item.kind == .Text and
                                            item.visible and
                                            item.sourceStart <= text and
                                            item.sourceEnd > text
            {
                return item.y
            }
        }

        return Swag.F32.Inf
    }

    // Reports whether a window finished by the worker still holds what is on screen.
    mtd const holdsVirtualWindow(window: *const HtmlVirtualWindow)->bool
    {
        let y        = .scroll.scrollPosition().y
        let viewport = .scroll.view.paddedClientRect().height
        return not .leavesVirtualWindow(y) and
               .virtualOffsetAt(y, true) >= window.start and
               .virtualOffsetAt(y + viewport, true) <= window.end
    }

    // Estimates the height of the whole file from its resident window, laid out.
    mtd const estimatedVirtualHeight(viewportHeight: f32)->f32
    {
        let contentBytes = Math.max(.fileSize - .virtualContentStart, 1)
        let windowBytes  = Math.max(.virtualWindowEnd - .virtualWindowStart, 1)
        let measured     = Math.max(.layout.documentHeight, viewportHeight)
        return Math.max(measured * cast(f32, contentBytes) / cast(f32, windowBytes), viewportHeight)
    }

    // Places the resident window in the scroll range. The passage on screen stays where it is; a
    // window that replaced a distant one goes where its share of the file puts it.
    mtd placeVirtualWindow(anchor: HtmlVirtualAnchor, requested: u64, requestedY: f32)
    {
        let contentBytes = Math.max(.fileSize - .virtualContentStart, 1)
        let windowBytes  = Math.max(.virtualWindowEnd - .virtualWindowStart, 1)
        let viewport     = .viewportSize()
        let height       = .layout.documentHeight
        if .virtualHeight <= 0
        {
            .virtualHeight = .estimatedVirtualHeight(viewport.y)
        }

        let first = .virtualWindowStart <= .virtualContentStart
        let last  = .virtualWindowEnd >= .fileSize
        let line  = anchor.found ? .virtualLineAt(anchor.offset) : Swag.F32.Inf
        if line != Swag.F32.Inf
        {
            // The rest of the file keeps its estimated height on both sides of what is measured.
            let shown      = line + anchor.lead
            let byteHeight = .virtualHeight / cast(f32, contentBytes)
            let position   = .scroll.scrollPosition().y
            .virtualOrigin = first ? 0 : position - shown
            .virtualHeight = Math.max(.virtualOrigin + height + byteHeight * cast(f32, .fileSize - Math.min(.virtualWindowEnd, .fileSize)), viewport.y)
            let shift = first ? shown - position : 0
            if shift < 0
            {
                .scroll.shiftScroll({0, shift})
            }

            .scroll.setScrollSize(Math.max(.layout.documentWidth, viewport.x), .virtualHeight)
            if shift > 0
            {
                .scroll.shiftScroll({0, shift})
            }

            return
        }

        let localRatio  = cast(f32, requested - .virtualWindowStart) / cast(f32, windowBytes)
        let globalRatio = cast(f32, requested - .virtualContentStart) / cast(f32, contentBytes)
        let localY      = Math.clamp(localRatio, 0, 1) * height
        var targetY     = requestedY >= 0 ? Math.clamp(requestedY, 0, .virtualHeight) : Math.clamp(globalRatio, 0, 1) * .virtualHeight
        .virtualOrigin = targetY - localY

        // Both ends of the file meet the ends of the scroll range, unless the estimate is so far
        // off that the viewport would miss the window.
        if first or last
        {
            let origin = first ? 0 : .virtualHeight - height
            if requestedY < 0
            {
                .virtualOrigin = Math.max(origin, 0)
                targetY        = .virtualOrigin + localY
            }
            else if origin >= 0 and
                    targetY >= origin and
                    Math.min(targetY + viewport.y, .virtualHeight) <= origin + height
            {
                .virtualOrigin = origin
            }
            else if last
            {
                .virtualHeight = .virtualOrigin + height
            }
        }

        // The window is already laid out. Only its virtual extent and origin changed;
        // neither needs a second text layout or a restart of the current scroll animation.
        .scroll.setScrollSize(Math.max(.layout.documentWidth, viewport.x), .virtualHeight)
        if requestedY < 0 or .scroll.scrollPosition().y != Math.round(targetY)
        {
            .scroll.setScrollPos(.scroll.scrollPosition().x, targetY)
        }
    }
}

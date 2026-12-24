#global public

using Core, Pixel

// Configures splitter orientation and divider painting.
#[Swag.EnumFlags]
enum SplitterFlags
{
    None = 0         // Arranges panes horizontally and paints dividers.
    Vertical         // Arranges panes vertically.
    HideDividers     // Hides idle dividers while preserving drag interaction.
}

// Configures one pane managed by a [[Gui.SplitterCtrl]].
struct SplitterItem
{
    public
    {
        late view:    *Wnd             // Pane content window.
        size:         f32              // Current size along the splitting axis.
        minimumSize:  f32 = 5          // Minimum size along the splitting axis.
        maximumSize:  f32 = 0          // Maximum size, or zero for no upper bound.
        label:        maybe *Label     // Optional pane title managed by the splitter.
        preserveSize: bool             // Whether other panes absorb resize changes first.
    }

    visible = true     // Whether the pane participates in layout.

    // Color animation of the bar that follows this pane.
    aniBar: BlendColor
}

// Arranges resizable panes separated by draggable dividers.
struct SplitterCtrl
{
    public
    {
        using frameWnd: FrameWnd       // Embedded frame behavior and presentation.
        flags = SplitterFlags.None     // Orientation and divider options.
        titleSize:      f32 = 30       // Title extent along the splitting axis.

        // The panes the splitter manages, in order. Add them through the methods so the bars and
        // the layout follow.
        readonly items: ArrayPtr!{SplitterItem}
    }

    // Hover and drag state of one gesture over a bar, and the pane count the layout derived.
    correctMoving:   f32      // Grab offset inside the bar, kept for the drag.
    hotIdx = Swag.U32.Max     // Bar under the mouse.
    moving:          bool     // Whether a bar drag is in progress.
    numVisiblePanes: s32      // Panes the last layout actually placed.
}

impl IWnd for SplitterCtrl
{
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        evt.accepted = true
        let local = .surfaceToLocal(evt.surfacePos)

        switch evt.kind
        {
        case .Leave:
            if .hotIdx != Swag.U32.Max
            {
                .hotIdx = Swag.U32.Max
                .invalidate()
            }

        case .Move:
            if .moving
            {
                let rect = .barRectAt(.hotIdx)
                if .isVertical()
                {
                    let diff = local.y - (rect.y + .correctMoving)
                    .setPaneSize(.hotIdx, .items[.hotIdx]!.size + diff)
                }
                else
                {
                    let diff = local.x - (rect.x + .correctMoving)
                    .setPaneSize(.hotIdx, .items[.hotIdx]!.size + diff)
                }

                .invalidate()
            }
            else
            {
                let newHot = .hitTest(evt.surfacePos)
                if newHot != .hotIdx
                {
                    .invalidate()
                }

                .hotIdx = newHot
            }

        case .Pressed:
            if evt.button == .Left and .hotIdx != Swag.U32.Max
            {
                let rect = .barRectAt(.hotIdx)
                .moving = true
                .surface!.app.captureMouse(me)
                if .isVertical()
                {
                    .correctMoving = local.y - rect.y
                }
                else
                {
                    .correctMoving = local.x - rect.x
                }
            }

        case .Released:
            if .moving
            {
                .moving = false
                .surface!.app.releaseMouse()
            }

        default:
            break
        }

        if .hotIdx != Swag.U32.Max
        {
            .cursor = .isVertical() ? Cursor.from(CursorShape.ResizeVertical) : Cursor.from(CursorShape.ResizeHorizontal)
        }
        else
        {
            .cursor.clear()
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .computeLayout()

        let client  = .paddedClientRect()
        var x       = client.x
        var y       = client.y
        let barSize = .themeMetrics().splitView_BarSize

        for item in .items
        {
            let it = unwrap item
            if not it.visible
            {
                continue
            }

            if .isVertical()
            {
                var paneRect = Math.Rectangle{client.x, y, client.width, it.size}
                paneRect.applyPadding(it.view.margin)

                if it.label
                {
                    var labelRect = paneRect
                    labelRect.height = Math.clamp(.titleSize, 0, paneRect.height)
                    it.label.setPosition(labelRect)

                    paneRect.y      += labelRect.height
                    paneRect.height -= labelRect.height
                }

                it.view.setPosition(paneRect)
                y += it.size + barSize
            }
            else
            {
                var paneRect = Math.Rectangle{x, client.y, it.size, client.height}
                paneRect.applyPadding(it.view.margin)

                if it.label
                {
                    var labelRect = paneRect
                    labelRect.width = Math.clamp(.titleSize, 0, paneRect.width)
                    it.label.setPosition(labelRect)

                    paneRect.x     += labelRect.width
                    paneRect.width -= labelRect.width
                }

                it.view.setPosition(paneRect)
                x += it.size + barSize
            }
        }
    }

    mtd impl onAfterPaint(evt: *PaintEvent)
    {
        if not .items.count
        {
            return
        }

        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let metrics = .themeMetrics()

        var visibleIndex = 0
        for item, idx in .items
        {
            let it = unwrap item
            if not it.visible
            {
                continue
            }

            visibleIndex += 1
            if visibleIndex == .numVisiblePanes
            {
                break
            }

            let rect  = .barRectAt(cast(u32, idx))
            let isHot = .hotIdx == idx
            if isHot or not .flags.has(.HideDividers)
            {
                let colorBar = isHot ? colors.splitView_BarHot : colors.splitView_Bar
                it.aniBar.apply(me, colorBar)

                // The band is the grip; what is drawn in it is a hairline on its middle line,
                // which the hand turns into a firmer Arc rule. Filling the band drew a slab
                // between the panes, where the charter separates them by air and one rule.
                let thickness = isHot ? metrics.splitView_HotRule : metrics.separator_HairlineSize
                var rule      = rect
                if rect.width < rect.height
                {
                    rule.x     = Math.round(rect.horzCenter() - thickness * 0.5)
                    rule.width = thickness
                }
                else
                {
                    rule.y      = Math.round(rect.vertCenter() - thickness * 0.5)
                    rule.height = thickness
                }

                painter.fillRect(rule, it.aniBar.cur())
            }
        }

        .frameWnd.IWnd.onAfterPaint(evt)
    }
}

private impl SplitterCtrl
{
    mtd computeLayout()
    {
        let rect = .paddedClientRect()
        if .numVisiblePanes <= 0
        {
            return
        }

        let available = .isVertical() ? rect.height : rect.width
        if available <= .numVisiblePanes
        {
            return
        }

        let barSize = .themeMetrics().splitView_BarSize

        var dispatch: f32
        if not .items.isEmpty()
        {
            // Compute the current total sizes of panes
            var countNotPreserve, countPreserve = 0
            var totalSize = 0_f32
            for item in .items
            {
                let it = unwrap item
                if not it.visible
                {
                    continue
                }

                totalSize        += it.size
                countPreserve    += it.preserveSize ? 1 : 0
                countNotPreserve += it.preserveSize ? 0 : 1
            }

            totalSize += cast(f32, ((.numVisiblePanes - 1) * barSize))

            // Compute the size to adapt
            if .isVertical()
            {
                dispatch = cast(f32, (rect.height - totalSize))
            }
            else
            {
                dispatch = cast(f32, (rect.width - totalSize))
            }

            // Dispatch the size change first to all panes not marked as 'tryPreserveSize'
            if countNotPreserve
            {
                let diff = cast(f32, Math.round(dispatch / countNotPreserve))
                for item in .items
                {
                    let it = unwrap item
                    if it.preserveSize
                    {
                        continue
                    }

                    if not it.visible
                    {
                        continue
                    }

                    countNotPreserve -= 1

                    var realDiff = countNotPreserve ? diff : dispatch
                    if it.maximumSize > 0 and realDiff > 0 and it.size + realDiff > it.maximumSize
                    {
                        realDiff = it.maximumSize - it.size
                    }
                    else if realDiff < 0 and it.size + realDiff < it.minimumSize
                    {
                        realDiff = it.minimumSize - it.size
                    }

                    it.size  += realDiff
                    dispatch -= realDiff
                }
            }

            // Dispatch the rest between panes that try to preserved their size
            if countPreserve
            {
                let diff = cast(f32, Math.round(dispatch / countPreserve))
                for item in .items
                {
                    let it = unwrap item
                    if not it.preserveSize
                    {
                        continue
                    }

                    if not it.visible
                    {
                        continue
                    }

                    countPreserve -= 1

                    var realDiff = countPreserve ? diff : dispatch
                    if it.maximumSize > 0 and realDiff > 0 and it.size + realDiff > it.maximumSize
                    {
                        realDiff = it.maximumSize - it.size
                    }
                    else if realDiff < 0 and it.size + realDiff < it.minimumSize
                    {
                        realDiff = it.minimumSize - it.size
                    }

                    it.size  += realDiff
                    dispatch -= realDiff
                }
            }
        }

        for item, idx in .items
        {
            let it = unwrap item
            if not it.visible
            {
                continue
            }

            .setPaneSizePrivate(cast(u32, idx), it.size)
        }
    }

    mtd hitTest(surfacePos: Math.Point)->u32
    {
        let client = .paddedClientRect()
        let local  = .surfaceToLocal(surfacePos)

        var x       = client.x
        var y       = client.y
        let barSize = .themeMetrics().splitView_BarSize

        var visibleIndex = 0
        for item, idx in .items
        {
            let it = unwrap item
            if not it.visible
            {
                continue
            }

            visibleIndex += 1
            if visibleIndex == .numVisiblePanes
            {
                break
            }

            var rect = client
            if .isVertical()
            {
                rect.y      = y + it.size
                rect.height = barSize
                if rect.contains(local)
                {
                    return cast(u32, idx)
                }

                y = rect.bottom()
            }
            else
            {
                rect.x     = x + it.size
                rect.width = barSize
                if rect.contains(local)
                {
                    return cast(u32, idx)
                }

                x = rect.right()
            }
        }

        return Swag.U32.Max
    }

    mtd barRectAt(idx: u32)->Math.Rectangle
    {
        var result: #returntype = .paddedClientRect()

        let barSize = .themeMetrics().splitView_BarSize
        for item, i in .items
        {
            let pane = unwrap item
            if not pane.visible
            {
                continue
            }

            if .isVertical()
            {
                result.y      += pane.size
                result.height = barSize
            }
            else
            {
                result.x     += pane.size
                result.width = barSize
            }

            if i == idx
            {
                return result
            }

            if .isVertical()
            {
                result.y += barSize
            }
            else
            {
                result.x += barSize
            }
        }

        Swag.assert(false, "splitter pane index is not visible")
        return result
    }

    mtd setPaneSizePrivate(idx: u32, newSize: f32)
    {
        let curPane = unwrap .items[idx]
        Swag.assert(curPane.visible)

        var reqSize = Math.max(curPane.minimumSize, newSize)
        if curPane.maximumSize > 0
        {
            reqSize = Math.min(curPane.maximumSize, reqSize)
        }

        let requestedChange = reqSize - curPane.size
        if .numVisiblePanes == 1
        {
            curPane.size = reqSize
            return
        }

        var hasVisibleRight = false
        var scan = cast(u64, idx) + 1
        while scan < .items.count
        {
            if .items[scan]!.visible
            {
                hasVisibleRight = true
                break
            }

            scan += 1
        }

        let direction = hasVisibleRight ? 1 : -1
        var i         = cast(s32, idx)
        var remaining = requestedChange

        for
        {
            i += direction
            if i < 0 or cast(u64, i) >= .items.count
            {
                break
            }

            let otherPane = unwrap .items[i]
            if not otherPane.visible
            {
                continue
            }

            var transfer = remaining
            if transfer > 0
            {
                transfer = Math.min(transfer, Math.max(otherPane.size - otherPane.minimumSize, 0))
            }
            else if transfer < 0 and otherPane.maximumSize > 0
            {
                transfer = Math.max(transfer, otherPane.size - otherPane.maximumSize)
            }

            otherPane.size -= transfer
            remaining      -= transfer
            if Math.abs(remaining) <= 0.001
            {
                break
            }
        }

        curPane.size += requestedChange - remaining
    }
}

impl SplitterCtrl
{
    // Creates an empty horizontal or vertical splitter.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, vertical = false, id: maybe WndId = null)->*SplitterCtrl
        where result from nothing
        where ends parent.children
    {
        Swag.assert(parent != null)

        let res = Wnd.create!{SplitterCtrl}(parent, null, position, id)
        res.wndFlags |= .AfterChildrenPaint

        // A splitter handles pointer drags across its panes, so a sheet must not treat them as a drag of its own ground.
        res.focusPolicy = .Click
        if vertical
        {
            res.flags.add(.Vertical)
        }

        return res
    }

    // Reports whether panes are stacked vertically.
    #[Swag.Inline]
    mtd const isVertical() => .flags.has(.Vertical)

    // Adds `pane` and optionally creates a title label for it.
    //
    // Before the splitter has an extent, `paneSize` supplies the initial size for layout.
    // Once sized, a sole pane fills the splitter and a new pane takes room from its neighbours.
    #[Swag.Discardable]
    mtd addPane(pane: *Wnd, paneSize: f32 = 100, showTitle = false)->*SplitterItem
        where .children keeps pane
        where pane.parent keeps me
        where ends .children
        where ends .items
        where ends any Theme
        where ends any ThemeStyleRef
    {
        pane.setParent(me)
        .numVisiblePanes += 1

        let item = .items.allocate()
        item.view = pane
        if showTitle
        {
            with let label = Label.create(me, "")
            {
                .backgroundStyle = .Window
                .style.addStyleSheetColors("wnd_Bk $splitView_TitleBk")
            }

            item.label = label
        }

        .items.add(item)

        let rect      = .paddedClientRect()
        let available = .isVertical() ? rect.height : rect.width
        if available <= 0
        {
            item.size = Math.max(item.minimumSize, paneSize)
        }
        else if .items.count == 1
        {
            item.size = available
        }
        else
        {
            // A new divider consumes room before the new pane borrows from its neighbour.
            // Otherwise layout has to shrink the explicitly requested pane again.
            for index in reversed(.items.count - 1)
            {
                let previous = unwrap .items[index]
                if previous.visible
                {
                    previous.size -= .themeMetrics().splitView_BarSize
                    break
                }
            }

            .setPaneSize(cast(u32, .items.count) - 1, paneSize)
        }

        return item
    }

    // Sets a pane size while respecting its limits and resizing adjacent visible panes.
    mtd setPaneSize(idx: u32, newSize: f32)
    {
        Swag.assert(idx < .items.count)
        .setPaneSizePrivate(idx, newSize)
        .sendResizeEvent()
    }

    // Shows or hides a pane and its optional title.
    mtd setPaneVisible(idx: u32, visible: bool)
    {
        Swag.assert(idx < .items.count)
        let pane = unwrap .items[idx]

        if pane.visible == visible
        {
            return
        }

        .numVisiblePanes += visible ? 1 : -1
        pane.visible     = visible
        if pane.view != null
        {
            pane.view.show(visible)
        }

        pane.label?.show(visible)

        if visible
        {
            let mem = pane.size
            pane.size = 0
            .setPaneSize(idx, mem)
        }

        .sendResizeEvent()
    }

    // Reports whether a pane participates in layout.
    mtd const isPaneVisible(idx: u32)->bool
    {
        Swag.assert(idx < .items.count)
        return .items[idx]!.visible
    }
}

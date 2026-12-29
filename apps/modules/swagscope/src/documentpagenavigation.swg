#global internal

using Core, Gui, Pixel

struct PageGallery
{
    using wnd:  Wnd
    late panel: *DocumentPageNavigation
    columns:    u64        = 1
    cell:       Math.Point = {120, 160}
    previous:   u64        = Swag.U64.Max
    blend:      f32        = 1
    hovered:    u64        = Swag.U64.Max
}

// Both navigation modes occupy the same integrated outline lane and use its existing toggle.
struct DocumentPageNavigation
{
    late
    {
        outlinePanel:    *DocumentOutline
        navigationMode:  *ComboBox
        thumbnailScroll: *ScrollWnd
        gallery:         *PageGallery
        selectPage:      func||(u64)
        preparePreviews: func||()
        paintPreview:    func||(*PaintContext, u64, Math.Rectangle)
        previewAspect:   func||(u64)->f32
    }

    labelOf:       maybe func||(u64)->string
    pageCount:     u64
    currentPage:   u64
    slideAspect:   f32
    pagesSelected: bool
}

impl DocumentPageNavigation
{
    mtd createPageNavigation(outline: *DocumentOutline, pages, headings: string)
    {
        .outlinePanel = outline
        let parent = unwrap outline.parent
        let height = themeCompactButtonSize(parent.themeMetrics())
        with .navigationMode = ComboBox.create(parent, {0, 0, 0, height}, flags: .Segmented)
        {
            .dockStyle = .Top
            .margin    = {0, 8, 8, 8}
            .sendToBack()
            .sigChanged += func|panel = me|(_, index) { panel.setNavigationMode(index == 0) }
        }

        with .thumbnailScroll = Wnd.create!{ScrollWnd}(parent)
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .updateFlags(.DisableHorizontal | .TransparentBars)
        }

        with .gallery = .thumbnailScroll.createView!{PageGallery}()
        {
            .panel           = me
            .focusPolicy     = .Tab
            .backgroundStyle = .Transparent
        }

        .translateNavigation(pages, headings)
        .setNavigationMode(true)
        outline.toggle.sigCheckedChanged += func|panel = me|(button)
        {
            if button.isChecked and panel.pagesSelected
            {
                panel.gallery.revealCurrentPage()
            }
        }
    }

    mtd translateNavigation(pages, headings: string)
        where ends any Application
        where ends any ComboBox.items
    {
        .navigationMode.clear()
        .navigationMode.addItem(pages)
        .navigationMode.addItem(headings)
        .navigationMode.setSelectedIndex(.pagesSelected ? 0 : 1, notify: false)
    }

    mtd setNavigationMode(pages: bool)
    {
        .pagesSelected = pages or .outlinePanel.headings.isEmpty()
        .navigationMode.setSelectedIndex(.pagesSelected ? 0 : 1, notify: false)
        .navigationMode.show(not .outlinePanel.headings.isEmpty())
        .outlinePanel.section.hide()
        .outlinePanel.show(not .pagesSelected)
        .thumbnailScroll.show(.pagesSelected)
        let lane = unwrap .outlinePanel.parent
        if lane.parent is ViewerSidePanelHost as side
        {
            side.setDocumentAlignment(.outlinePanel.headings.isEmpty())
        }

        lane.applyLayout()
        if .pagesSelected and .thumbnailScroll.isVisible()
        {
            .gallery.revealCurrentPage()
        }
    }

    mtd openPages()
    {
        .setNavigationMode(true)
        let toggle = .outlinePanel.toggle
        if not toggle.isChecked
        {
            toggle.setChecked(true)
            toggle.sigCheckedChanged.call(toggle)
        }
    }
}

impl PageGallery
{
    mtd refreshLayout()
    {
        if .panel == null
        {
            return
        }

        // Keep the page being browsed in view even when reflow changes its row.
        let topRow     = .scrollPos.y / .cell.y
        let anchor     = cast(u64, topRow) * .columns
        let fraction   = topRow - Math.floor(topRow)
        let oldColumns = .columns
        let oldHeight  = .cell.y
        let width      = Math.max(.position.width, 1)
        .columns = Math.max(cast(u64, width / 118), 1)
        .cell.x  = width / cast(f32, .columns)
        let height = .panel.slideAspect > 0 ? (.cell.x - 20) / .panel.slideAspect + 36 : .cell.x * 1.35
        .cell.y = Math.clamp(Math.min(height, .position.height * 0.55), 72, 192)
        let rows = (.panel.pageCount + .columns - 1) / .columns
        .panel.thumbnailScroll.setScrollSize(0, cast(f32, rows) * .cell.y)
        if oldColumns != .columns or oldHeight != .cell.y
        {
            .panel.thumbnailScroll.setScrollPos(0, (cast(f32, anchor / .columns) + fraction) * .cell.y)
        }

        .invalidate()
    }

    mtd visibleRange()->struct {first: u64, end: u64}
    {
        let count = .panel.pageCount
        let first = cast(u64, Math.max(0.0, .scrollPos.y) / .cell.y) * .columns
        let end   = cast(u64, Math.ceil((.scrollPos.y + .position.height) / .cell.y)) * .columns
        return {Math.min(first, count), Math.min(end, count)}
    }

    mtd cellRect(index: u64)->Math.Rectangle
        =>
    {cast(f32, index % .columns) * .cell.x, cast(f32, index / .columns) * .cell.y, .cell.x, .cell.y}

    mtd revealCurrentPage()
    {
        .refreshLayout()
        let tile = .cellRect(.panel.currentPage)
        let scroll = .panel.thumbnailScroll
        let target = Math.clamp(scroll.scrollTarget().y, Math.min(tile.y, tile.bottom() - .position.height), tile.y)
        if Math.abs(target - .scrollPos.y) > .position.height
        {
            scroll.setScrollPos(0, target)
        }
        else if target != scroll.scrollTarget().y
        {
            scroll.smoothScrollTo({0, target})
        }

        .panel.preparePreviews()
    }

    mtd choose(index: u64)
    {
        if index >= .panel.pageCount
        {
            return
        }

        if index == .panel.currentPage
        {
            .revealCurrentPage()
            return
        }

        .panel.selectPage(index)
    }

    mtd paintPage(context: *PaintContext, index: u64)
        where ends any Painter
    {
        let painter = context.painter
        let tile    = .cellRect(index)
        let colors  = .themeColors()
        let font    = unwrap .font().regular
        let label   = .panel.labelOf ? .panel.labelOf(index) : ""
        let text    = label.count ? String.from(label) : Format.toString("%", index + 1)
        let size    = Painter.measureString(text, font)
        let space   = Math.Point{Math.max(1.0, tile.width - 20), Math.max(1.0, tile.height - size.height - 20)}
        let aspect  = .panel.previewAspect(index)
        let width   = Math.min(space.x, space.y * aspect)
        let height  = width / aspect
        let paper   = Math.Rectangle{tile.horzCenter() - width / 2, tile.y + 8 + (space.y - height) / 2, width, height}
        .panel.paintPreview(context, index, paper)
        let selected = index == .panel.currentPage
        let hover    = index == .hovered ? .blend : (index == .previous ? 1 - .blend : 0)
        let edge     = selected ? colors.arc : colors.faintText.withAlphaF32(0.22 + 0.58 * hover)
        painter.drawRect(paper, edge, selected ? 2 : 1)
        if selected and .hasVisibleFocus()
        {
            var focus = paper
            focus.inflate(3)
            painter.drawRect(focus, colors.arc)
        }

        painter.pushClippingRect(tile)
        painter.drawString(Math.max(tile.x + 4, tile.horzCenter() - size.width / 2),
                           font.opticalLineTop(tile.bottom() - size.height / 2 - 5),
                           text,
                           font,
                           selected ? colors.arc : colors.softText)
        painter.popClippingRect()
    }
}

impl IWnd for PageGallery
{
    mtd impl onResizeEvent(_: *ResizeEvent) => .refreshLayout()

    mtd impl onPaint(evt: *PaintEvent)
    {
        .panel.preparePreviews()
        let range = .visibleRange()
        for index in range.first until range.end
        {
            .paintPage(evt.paintContext, index)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let pos   = .surfaceToLocal(evt.surfacePos) + .scrollPos
        let index = pos.x >= 0 and pos.x < .position.width and pos.y >= 0 ?
                    cast(u64, pos.y / .cell.y) * .columns + cast(u64, pos.x / .cell.x) : Swag.U64.Max
        switch evt.kind
        {
        case .Move, .Enter, .Leave:
            let hovered = evt.kind == .Leave ? Swag.U64.Max : index
            if .hovered != hovered
            {
                .previous = .hovered
                .hovered  = hovered
                var options: AnimationOptions
                options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
                options.easing   = .EaseOut
                discard .app().animator.animateF32(me, AnimationChannel.from("Scope.Gallery.Hover"), 0, 1, func(view, value) { view.blend = value }, options)
                .invalidate()
            }

        case .Pressed where evt.button == .Left:
            .setFocus()
            .choose(index)

        default:
            evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        let count = .panel.pageCount
        if evt.kind != .Pressed or evt.modifiers != .None or not count
        {
            evt.accepted = false
            return
        }

        let index = .panel.currentPage
        let step  = Math.max(cast(u64, .position.height / .cell.y), 1) * .columns
        switch evt.key
        {
        case .Left:     .choose(index - Math.min(index, 1))
        case .Right:    .choose(Math.min(index + 1, count - 1))
        case .Up:       .choose(index - Math.min(index, .columns))
        case .Down:     .choose(Math.min(index + .columns, count - 1))
        case .PageUp:   .choose(index - Math.min(index, step))
        case .PageDown: .choose(Math.min(index + step, count - 1))
        case .Home:     .choose(0)
        case .End:      .choose(count - 1)
        default:        evt.accepted = false
        }
    }
}

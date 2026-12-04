#global internal

using Core, Gui, Pixel

// A scene in the strip: its tab, or the chip that lists the scenes left out.
struct SceneTabItem
{
    rect:  Math.Rectangle
    scene: u64 = Swag.U64.Max     // The scene the tab opens; `Swag.U64.Max` for the chip of the rest.
}

// The scenes of a workspace, set in the strip between the commands and the actions.
//
// The active scene is a raised chip with its name in label ink and its cross, the same chip a
// window on its own names its file with. The others are bare names in faint ink; a cross shows
// on the one under the pointer. Scenes that no longer fit go into a last chip, `+N`, or `k / n`
// when only the active one is left, which lists them.
struct SceneTabs
{
    using wnd:      Wnd
    late workspace: *ViewerWorkspace
    items:          Array!{SceneTabItem}
    hidden:         Array!{u64}
    moreText:       String
    pickIds:        Array!{String}
    hovered:        u64 = Swag.U64.Max
    closeHot:       bool
}

impl SceneTabs
{
    const Gap        = 2.0      // Air between two tabs.
    const Leading    = 10.0     // Air before a name, and after it on a tab without its cross.
    const CloseSize  = ViewerFileCaption.CloseSize
    const CloseGap   = ViewerFileCaption.CloseGap
    const GlyphSize  = 12.0     // The grid glyph before the name of a scene of several views.
    const GlyphGap   = 6.0
    const LabelLimit = 180.0     // Widest name an inactive tab shows.
    const MinWidth   = 84.0      // Narrowest an inactive tab gets before the rest go in the chip.
    const PickPrefix = "scope.scene.tabs.pick"

    func create(workspace: *ViewerWorkspace)->*SceneTabs
    {
        let result = Wnd.create!{SceneTabs}(unwrap workspace.surface?.wnd, "scope.scene.tabs")
        result.workspace       = workspace
        result.backgroundStyle = .Transparent
        result.focusPolicy     = .Click
        result.wndFlags.add(.TopMost)
        result.hide()
        return result
    }

    mtd font()->*Font => .theme().createDefaultFont(.themeMetrics().wnd_TitleFontSize)

    // The air after the cross equals the air above and under it.
    mtd closeTrailing()->f32 => (ViewerWorkspace.ViewTitleHeight - CloseSize) * 0.5

    mtd hasGlyph(scene: u64)->bool
    {
        let value = unwrap .workspace.scenes[scene]
        return value.views.count > 2 or (value.views.isEmpty() and value.layout != .Single)
    }

    mtd label(scene: u64)->String => .workspace.sceneName(unwrap .workspace.scenes[scene])

    private mtd moreLabel()->String
    {
        if .items.count > 1
        {
            return Format.toString("+%", .hidden.count)
        }

        return Format.toString("% / %", .workspace.active + 1, .workspace.scenes.count)
    }

    // Width a tab wants for its name, glyph and cross. Every tab keeps the room of its cross, shown
    // or not, so that neither the pointer nor the choice of a tab moves anything in the strip.
    private mtd naturalWidth(scene: u64, font: *Font, active: bool)->f32
    {
        let text  = Math.ceil(Painter.measureStringSnapped(.label(scene), font, deviceScale: .deviceScale()))
        let glyph = .hasGlyph(scene) ? GlyphSize + GlyphGap : 0
        let name  = active ? text : Math.min(text, LabelLimit)
        return Leading + glyph + name + CloseGap + CloseSize + .closeTrailing()
    }

    private mtd moreWidth(label: string, font: *Font)->f32
    {
        return Leading + Math.ceil(Painter.measureStringSnapped(label, font, deviceScale: .deviceScale())) + GlyphGap + GlyphSize + Leading
    }

    mtd layoutTabs()
    {
        let caption = unwrap .surface?.wnd
        let room    = caption.captionContentRect()
        let count   = .workspace.scenes.count
        .items.clear()
        .hidden.clear()
        .show(.workspace.showsSceneTabs() and room.width > 0 and room.height > 0 and count > 0)
        if not .isLocallyVisible()
        {
            .hovered = Swag.U64.Max
            return
        }

        let font   = .font()
        let active = Math.min(.workspace.active, count - 1)
        var widths: Array!{f32}
        var total:  f32
        for i in count
        {
            widths.add(.naturalWidth(i, font, i == active))
            total += widths[i]
        }

        total += Gap * cast(f32, count - 1)
        widths[active] = Math.min(widths[active], room.width)

        // Too wide: the inactive tabs close up together, down to their narrowest.
        if total > room.width and count > 1
        {
            var inactive = total - widths[active] - Gap * cast(f32, count - 1)
            let free     = room.width - widths[active] - Gap * cast(f32, count - 1)
            var cap      = Math.max(free / cast(f32, count - 1), MinWidth)
            for 4
            {
                // Tabs already narrower than the share give the rest of it to the others.
                var narrow: f32
                var wide:   u64
                for i in count where i != active
                {
                    if widths[i] <= cap
                    {
                        narrow += widths[i]
                    }
                    else
                    {
                        wide += 1
                    }
                }

                if wide == 0
                {
                    break
                }

                cap = Math.max((free - narrow) / cast(f32, wide), MinWidth)
            }

            inactive = 0
            for i in count where i != active
            {
                widths[i] = Math.min(widths[i], cap)
                inactive  += widths[i]
            }

            total = widths[active] + inactive + Gap * cast(f32, count - 1)
        }

        // Still too wide: keep the active tab and its nearest neighbours, and list the rest in a
        // last chip.
        var shown: Array!{bool}
        for count
        {
            shown.add(true)
        }

        if total > room.width
        {
            for i in count
            {
                shown[i] = i == active
            }

            let probe     = .moreWidth(Format.toString("+%", count), font)
            var used      = widths[active] + Gap + probe
            var step: u64 = 1
            while step < count
            {
                var added = false
                for side in 2
                {
                    let index = side == 0 ? active + step : active - step
                    if (side == 1 and step > active) or index >= count
                    {
                        continue
                    }

                    if used + widths[index] + Gap <= room.width
                    {
                        shown[index] = true
                        used         += widths[index] + Gap
                        added        = true
                    }
                }

                if not added
                {
                    break
                }

                step += 1
            }
        }

        var width: f32
        for i in count
        {
            if shown[i]
            {
                .items.add({rect: {0, 0, widths[i], ViewerWorkspace.ViewTitleHeight}, scene: i})
                width += widths[i] + Gap
            }
            else
            {
                .hidden.add(i)
            }
        }

        if .hidden.count
        {
            .moreText = .moreLabel()
            let span = Math.min(.moreWidth(.moreText, font), Math.max(room.width - width, 0))
            .items.add({rect: {0, 0, span, ViewerWorkspace.ViewTitleHeight}})
            width += span + Gap
        }

        width = Math.max(width - Gap, 0)
        var x = 0.0
        for &item in .items
        {
            item.rect.x = x
            x += item.rect.width + Gap
        }

        // Centred on the window, as the title and a single file's chip are, within the room left.
        let left = Math.clamp(caption.clientRect().horzCenter() - width * 0.5, room.x, Math.max(room.x, room.right() - width))
        let top  = room.vertCenter() - ViewerWorkspace.ViewTitleHeight * 0.5
        .setPosition({Math.round(left), Math.round(top), width, ViewerWorkspace.ViewTitleHeight}, computeLayout: false)
        if .hovered >= .items.count
        {
            .hovered = Swag.U64.Max
        }

        .invalidate()
    }

    // Returns the index in `items` of the tab of `scene`, or `Swag.U64.Max` when it is listed in
    // the chip.
    mtd itemOf(scene: u64)->u64
    {
        for item, index in .items where item.scene == scene
        {
            return index
        }

        return Swag.U64.Max
    }

    mtd closeRect(item: Math.Rectangle)->Math.Rectangle =>
    {item.right() - .closeTrailing() - CloseSize, item.vertCenter() - CloseSize * 0.5, CloseSize, CloseSize}

    // Lists the scenes the strip has no room for, and opens the one chosen.
    // Lists the scenes the strip has no room for, and opens the one chosen.
    private mtd showHiddenMenu(position: Math.Point)
    {
        // The menu keeps the identifiers it is given; they live here until it closes.
        .pickIds.clear()
        for scene in .hidden
        {
            .pickIds.add(Format.toString("%.%", PickPrefix, scene))
        }

        let menu = MenuCtrl.createPopup(me, owner: .workspace.activeDocument())
        for scene, index in .hidden
        {
            let icon = .hasGlyph(scene) ? .theme().icon(.Grid, GlyphSize) : Icon{}
            discard menu.addItem(.label(scene), .pickIds[index], icon: icon)
        }

        let chosen = menu.doModal(position, autoDestroy: true, dispatchCommand: false) orelse ""
        for scene, index in .hidden where chosen == .pickIds[index]
        {
            .workspace.selectScene(scene)
            break
        }
    }

    private mtd showTabMenu(index: u64, position: Math.Point)
    {
        let owner = .workspace.activeDocument()
        let menu  = MenuCtrl.createPopup(me, owner: owner)
        let scene = unwrap .workspace.scenes[index]
        var path, location: String
        if scene.views.count == 1 and not scene.views[0].path.isEmpty()
        {
            let view = &scene.views[0]
            path     = view.path
            location = path
            let document  = view.document
            let explorer  = document?.explorer
            let folderTab = document ? document.isExploring() and not document.explorerTransition :
                            not view.explorerState.path.isEmpty()
            if folderTab
            {
                let member  = explorer ? explorer.requestedFolder.toString() : view.explorerState.folder.toString()
                let archive = (explorer?.listing.isArchive orelse view.explorerArchive) or member.count != 0
                if member.count
                {
                    location = Format.toString("%/%", path, member)
                }

                owner.addLocationActions(menu, directory: not archive, archive: archive)
            }
            else
            {
                owner.addFileActions(menu)
            }

            menu.addSeparator()
        }

        menu.addItems([TabCommands.New, TabCommands.NewGrid, TabCommands.OpenFile, TabCommands.OpenFolder])
        menu.addSeparator()
        menu.addItems([TabCommands.Close, TabCommands.CloseOthers, TabCommands.CloseAll])
        let chosen = menu.doModal(position, autoDestroy: true, dispatchCommand: false) orelse ""
        switch chosen
        {
        case TabCommands.Close:
            .workspace.closeScene(index)

        case TabCommands.CloseOthers:
            .workspace.closeTabs(keep: index)

        case "":
            return

        default:
            if isPathMenuAction(chosen)
            {
                owner.runFileAction(chosen, chosen == ViewerCommands.CopyLocation ? location : path)
            }
            else
            {
                discard owner.runCommand(chosen)
            }
        }
    }

    // Reports whether the tab at `index` in `items` shows its cross: the active one always, any
    // other under the pointer.
    mtd showsClose(index: u64)->bool
    {
        if index >= .items.count or .items[index].scene == Swag.U64.Max
        {
            return false
        }

        return .items[index].scene == .workspace.active or index == .hovered
    }

    mtd hit(position: Math.Point)->u64
    {
        for item, index in .items where item.rect.contains(position)
        {
            return index
        }

        return Swag.U64.Max
    }
}

impl IWnd for SceneTabs
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let font    = .font()
        let colors  = .themeColors()
        let corner  = .themeMetrics().corner_Chip
        let scale   = .deviceScale()
        painter.setAntialiased(true)
        for item, index in .items
        {
            let rect    = item.rect
            let more    = item.scene == Swag.U64.Max
            let active  = not more and item.scene == .workspace.active
            let hovered = index == .hovered
            if active or hovered
            {
                painter.fillRoundRect(rect, corner, corner, colors.raised)
            }

            let ink   = active or hovered ? colors.text : colors.faintText
            var x     = rect.x + Leading
            var right = more ? rect.right() - Leading : .closeRect(rect).x - CloseGap
            if .showsClose(index)
            {
                let close = .closeRect(rect)
                if hovered and .closeHot
                {
                    painter.fillRoundRect(close, corner, corner, colors.pressed)
                }

                let icon = .theme().icon(.WndClose, .themeMetrics().chevron_Size)
                icon.paint(painter, Math.round(close.horzCenter() - icon.sizeX * 0.5), Math.round(close.vertCenter() - icon.sizeY * 0.5), colors.softText)
            }

            if more
            {
                let chevron = .theme().icon(.ChevronDown, GlyphSize)
                right -= GlyphSize
                chevron.paint(painter, Math.round(right + GlyphGap), Math.round(rect.vertCenter() - chevron.sizeY * 0.5), ink)
                painter.drawString(x, font.opticalLineTop(rect.vertCenter()), Painter.elideString(.moreText, font, right - x, scale), font, ink)
                continue
            }

            if .hasGlyph(item.scene)
            {
                let glyph = .theme().icon(.Grid, GlyphSize)
                glyph.paint(painter, Math.round(x), Math.round(rect.vertCenter() - glyph.sizeY * 0.5), ink)
                x += GlyphSize + GlyphGap
            }

            let text = Painter.elideString(.label(item.scene), font, Math.max(right - x, 0), scale)
            painter.drawString(x, font.opticalLineTop(rect.vertCenter()), text, font, ink)
        }
    }

    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        evt.accepted = .workspace.dropFiles(evt, onTabs: true)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let point = .surfaceToLocal(evt.surfacePos)
        let index = .hit(point)
        switch evt.kind
        {
        case .Accept:
            evt.accepted = index < .items.count

        case .Move, .Enter, .Leave:
            let hovered  = evt.kind == .Leave ? Swag.U64.Max : index
            let closeHot = hovered < .items.count and
                           .showsClose(hovered) and
                           .closeRect(.items[hovered].rect).contains(point)
            if hovered != .hovered or closeHot != .closeHot
            {
                .hovered  = hovered
                .closeHot = closeHot
                .invalidate()
            }

        case .Pressed where index < .items.count:
            let item = .items[index]
            if item.scene == Swag.U64.Max
            {
                return
            }

            let close = .closeRect(item.rect)
            if evt.button == .Middle or evt.button == .Left and .showsClose(index) and close.contains(point)
            {
                .workspace.closeScene(item.scene)
            }
            else if evt.button == .Left and item.scene == .workspace.active
            {
                // The active tab stands for its whole scene, as the strip around it does.
                .workspace.releaseCellFocus()
            }
            else if evt.button == .Left
            {
                .workspace.selectScene(item.scene)
            }
            else if evt.button == .Right
            {
                .showTabMenu(item.scene, evt.surfacePos)
            }

        // The chip lists the rest once the press is over, so the release does not close it.
        case .Released where evt.button == .Left and index < .items.count and .items[index].scene == Swag.U64.Max:
            let rect = .items[index].rect
            .showHiddenMenu(.localToSurface(Math.Point{rect.x, rect.bottom()}))

        default:
            evt.accepted = false
        }
    }
}

const CaptionActionCount = 12

struct CaptionActionLayout
{
    late action: *CaptionButton
    layoutX:     f32
    drawnX:      f32
    visible:     bool
}

impl ViewerWorkspace
{
    private mtd captionActions()->[CaptionActionCount] (*CaptionButton)
    {
        let primary = .primary
        return [primary.returnExplorerCaptionButton, primary.backCaptionButton,
                primary.forwardCaptionButton, primary.upCaptionButton,
                primary.refreshCaptionButton, primary.outlineCaptionButton,
                primary.informationCaptionButton, primary.viewerCaptionButton,
                .mediaPlayPause, .mediaTransport, .mediaLinks, .newTabButton]
    }

    mtd captureCaptionLayout()->[CaptionActionCount] CaptionActionLayout
    {
        var result: #returntype
        for action, index in .captionActions()
        {
            result[index] = {action, action.position.x, action.presentationRect().x, action.isLocallyVisible()}
        }

        return result
    }

    mtd animateCaptionLayout(before: const [..] CaptionActionLayout)
    {
        for slot in before where slot.visible != slot.action.isLocallyVisible()
        {
            .surface!.wnd.sendResizeEvent()
            break
        }

        let animator = &.app().animator
        let metrics  = .themeMetrics()
        let center   = .surface!.wnd.clientRect().horzCenter()
        let duration = Time.Duration.fromSeconds(metrics.motion_PanelSeconds)
        let fade     = Time.Duration.fromSeconds(metrics.motion_QuickSeconds)
        let channel  = AnimationChannel.from("Scope.Caption.Layout")
        for slot, index in before
        {
            let action = slot.action
            if not action.isLocallyVisible() or (slot.visible and action.position.x == slot.layoutX)
            {
                continue
            }

            var travel = slot.drawnX - action.position.x
            if not slot.visible
            {
                discard animator.fadeIn(action, fade)
                if action.presentationOpacity == 0
                {
                    travel = action.position.horzCenter() < center ? -metrics.motion_AnchorTravel : metrics.motion_AnchorTravel
                }
            }

            // A running offset is relative to its old slot. Replace it with the offset from the new slot.
            animator.cancel(.captionMoves[index])
            let offset = Math.Point{travel, 0}
            action.setPresentationOffset(offset)
            .captionMoves[index] = animator.animatePoint(action, channel, offset, {}, func(wnd, value) { wnd.setPresentationOffset(value) }, {duration: duration, easing: .EaseOut})
        }
    }

    private mtd bindSceneCaptionInput()
    {
        let holdInput: HookEvent = func|workspace = me|(control, evt)
        {
            if not workspace.sceneCaptionPending
            {
                return false
            }

            if evt is MouseEvent as mouse
            {
                if mouse.kind == .Pressed
                {
                    return true
                }

                if mouse.kind == .Released and control.mouseCapture() == control
                {
                    // Let the button release its capture without activating the old action.
                    var leave = mouse[]
                    leave.kind = .Leave
                    control.sendEvent(&leave)
                }
            }

            return false
        }

        for button in .captionActions() where button != .newTabButton
        {
            button.hookOnEvent = holdInput
        }
    }

    mtd finishSceneCaption()
    {
        if not .sceneCaptionPending
        {
            return
        }

        if let scene = .scene()
        {
            for view in scene.views
            {
                let document = view.document
                if not document or
                   not document.pendingFile.isEmpty() or
                   not document.pendingEmpty.isEmpty()
                {
                    return
                }
            }
        }

        .sceneCaptionPending = false
        let document = .activeDocument()
        document.refreshReadingAppearance()
        document.refreshTitle()
        .updateMedia()
    }

    mtd dividerRect(columns = true, track = 1_u64)->Math.Rectangle
    {
        let scene = .scene()
        if not scene or not .isTiled() or scene.compared
        {
            return {}
        }

        let grid = scene.dimensions()
        if track >= cast(u64, columns ? grid.x : grid.y)
        {
            return {}
        }

        let body   = .gridBody()
        let band   = .themeMetrics().splitView_BarSize
        let offset = (.gridGap() - band) * 0.5
        if columns
        {
            let cell = .gridCellRect(scene, track - 1)
            return {cell.right() + offset, body.y, band, body.height}
        }

        let cell = .gridCellRect(scene, (track - 1) * cast(u64, grid.x))
        return {body.x, cell.bottom() + offset, body.width, band}
    }

    mtd stopDividerDrags()
    {
        for index in .columnDividers.count
        {
            .columnDividers[index]!.stopDrag()
            .rowDividers[index]!.stopDrag()
        }
    }

    mtd cellRect(scene: const *ViewerScene, index: u64)->Math.Rectangle
    {
        let top  = .gridBody().y
        let body = .clientRect()
        if .comparisonVisible()
        {
            let half       = body.width * 0.5
            let comparison = .comparison!.position
            let height     = Math.max(0, comparison.height - SceneComparison.FooterHeight)
            return {body.x + cast(f32, index) * half, comparison.y, half, height}
        }

        var rect = .viewRect(scene, index)
        rect.intersect({0, top, body.width, Math.max(0, body.bottom() - top)})
        return rect
    }

    mtd dropRect(scene: const *ViewerScene, index: u64)->Math.Rectangle
    {
        var rect    = .cellRect(scene, index)
        let compare = .comparison
        if not compare or not compare.isLocallyVisible() or not compare.isPicture()
        {
            return rect
        }

        if compare.mode == .Flip
        {
            if (index != 0) != compare.shownRight
            {
                return {}
            }

            rect.x     = 0
            rect.width = .clientRect().width
            return rect
        }

        if compare.mode != .Curtain
        {
            return rect
        }

        let split = Math.round(.clientRect().width * compare.separator)
        if index == 0
        {
            rect.width = split
        }
        else
        {
            rect.width = rect.right() - split
            rect.x     = split
        }

        return rect
    }

    mtd paintDropHighlight(painter: *Painter, scene: const *ViewerScene)
    {
        let index = .dropView
        if index == Swag.U64.Max
        {
            return
        }

        let metrics = .themeMetrics()
        let view    = scene.viewInCell(index)
        var rect    = view == Swag.U64.Max ? .gridCellRect(scene, index) : .dropRect(scene, view)
        rect.inflate(-metrics.wnd_CaptionButtonMargin)
        if rect.width <= 0 or rect.height <= 0
        {
            return
        }

        var pen = Pen.createDash(.Dash, .themeColors().arc, metrics.focusRing_Size)
        pen.borderPos = .Inside
        painter.drawRoundRect(rect, metrics.corner_Control, metrics.corner_Control, pen)
    }

    // Reports whether `document` is the cell the keyboard works in, which a grid marks in Arc:
    // a rule along the cell's own top edge and its name in the reading line.
    mtd marksActiveCell(document: *ViewerWindow)->bool
        => .isTiled() and .usesCellCaptions() and not .focusOnGrid and .activeDocument() == document

    // The Arc rule along the top edge of the active cell. It lies on the cell's own gutter, flush
    // with its document, so it belongs to that cell rather than to the strip or the seam above it,
    // and never covers what the cell shows.
    mtd activeCellRule(content: Math.Rectangle)->Math.Rectangle
    {
        if content.isEmpty()
        {
            return {}
        }

        let size = .themeMetrics().tabItem_RailSize
        return {content.x, content.y - size, content.width, size}
    }

    mtd paneFocusRect(content: Math.Rectangle)->Math.Rectangle
    {
        if content.isEmpty()
        {
            return {}
        }

        let inset  = Math.min(.themeMetrics().floating_Inset * 0.5, content.width * 0.25)
        let height = .themeMetrics().splitView_HotRule
        let y      = Math.round(content.y - (.paneFocusGutter() + height) * 0.5)
        return {content.x + inset, y, content.width - 2 * inset, height}
    }

    // The seams belong to the ground between cells, including vacant ones. The shared
    // title strip and any panels that open over the workspace keep their own ground.
    mtd paintGridDividers(painter: *Painter, scene: const *ViewerScene)
    {
        let grid = scene.dimensions()
        let cols = cast(u64, grid.x)
        let rows = cast(u64, grid.y)
        let body = .gridBody()
        let top  = body.y
        let ink  = .themeColors().line
        for col in 1 until cols
        {
            let x = .gridCellRect(scene, col - 1).right()
            painter.fillRect(x, top, 1, body.bottom() - top, ink)
        }

        for row in 1 until rows
        {
            let y = .gridCellRect(scene, (row - 1) * cols).bottom()
            painter.fillRect(body.x, y, body.width, 1, ink)
        }
    }

    mtd paintSceneChrome(painter: *Painter)
    {
        let scene = .scene()
        if not scene or .activeDocument().lens.isOpen()
        {
            return
        }

        let colors = .themeColors()
        if .usesCellCaptions()
        {
            let metrics = .themeMetrics()
            let inset   = metrics.floating_Inset
            if .marksActiveCell(.activeDocument())
            {
                let rect = .vacancy ? .vacancy.position : .viewRect(scene, scene.active)
                painter.fillRect(.activeCellRule(rect), colors.arc)
            }

            if scene.maximized
            {
                let area   = .clientRect()
                let size   = 5.0
                let grid   = scene.dimensions(useMaximized: false)
                let cols   = cast(u64, grid.x)
                let left   = area.right() - 20 - grid.x * (size + 2)
                let bottom = .maximizedWorkBottom() - inset - grid.y * (size + 2)
                for index in cast(u64, grid.x * grid.y)
                {
                    let x   = left + cast(f32, index % cols) * (size + 2)
                    let y   = bottom + cast(f32, index / cols) * (size + 2)
                    let ink = index == scene.cellOf(scene.active) ? colors.arc : (scene.viewInCell(index) != Swag.U64.Max ? colors.strongLine : colors.line)
                    painter.fillRect(x, y, size, size, ink)
                }
            }
        }

        if .comparisonVisible() and not .focusOnGrid
        {
            let compare = unwrap .comparison
            if not compare.isPicture() or compare.mode != .Flip
            {
                var caption = compare.captionArea(scene.active)
                caption.x += compare.position.x
                caption.y += compare.position.y
                painter.fillRect(.paneFocusRect(caption), colors.arc)
            }
        }

        .paintDropHighlight(painter, scene)
    }
}

struct SceneDivider
{
    using wnd:      Wnd
    late workspace: *ViewerWorkspace
    track:          u64
    columns:        bool
    hot:            bool
    dragging:       bool
    grabOffset:     f32
}

impl SceneDivider
{
    func create(workspace: *ViewerWorkspace, track: u64, columns: bool)->*SceneDivider
    {
        let result = Wnd.create!{SceneDivider}(workspace, "scope.scene.divider")
        result.workspace       = workspace
        result.track           = track
        result.columns         = columns
        result.cursor          = Cursor.from(columns ? CursorShape.ResizeHorizontal : CursorShape.ResizeVertical)
        result.backgroundStyle = .Transparent
        result.wndFlags.add(.TopMost)
        result.hide()
        return result
    }

    mtd place(bounds: Math.Rectangle)
    {
        if bounds.isEmpty()
        {
            .stopDrag()
            .hot = false
            .hide()
            return
        }

        .setPosition(bounds, computeLayout: false)
        .show()
    }

    mtd stopDrag()
    {
        if not .dragging
        {
            return
        }

        .dragging = false
        if .mouseCapture() == me
        {
            .releaseMouse()
        }

        .invalidate()
    }
}

impl IWnd for SceneDivider
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        if not .hot and not .dragging
        {
            return
        }

        let area = .clientRect()
        let size = .themeMetrics().splitView_HotRule
        let line = .columns ? Math.Rectangle{Math.floor(area.horzCenter() - size * 0.5), 0, size, area.height} :
                   Math.Rectangle{0, Math.floor(area.vertCenter() - size * 0.5), area.width, size}
        evt.paintContext.painter.fillRect(line, .themeColors().arc)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let scene = .workspace.scene()
        let point = .workspace.surfaceToLocal(evt.surfacePos)
        let hit   = scene and .isLocallyVisible() and .position.contains(point)
        switch evt.kind
        {
        case .Accept:
            evt.accepted = hit or .dragging and .mouseCapture() == me

        case .Enter, .Leave:
            .hot = evt.kind == .Enter
            .invalidate()

        case .Pressed where hit and evt.button == .Left:
            .dragging   = true
            .grabOffset = .columns ? point.x - .position.horzCenter() : point.y - .position.vertCenter()
            .captureMouse()
            .invalidate()

        case .Released where .dragging and evt.button == .Left:
            .stopDrag()
            catch .workspace.primary.saveState()

        case .DoubleClick where hit and evt.button == .Left:
            let grid  = scene!.dimensions()
            let count = cast(u64, .columns ? grid.x : grid.y)
            if grid.x == 1 or grid.y == 1
            {
                scene.split = 0.5
            }
            else if .columns
            {
                scene.columnCuts.clear(count)
            }
            else
            {
                scene.rowCuts.clear(count)
            }

            .workspace.layoutScene()
            catch .workspace.primary.saveState()

        case .Move where .dragging:
            if not scene or .mouseCapture() != me
            {
                .stopDrag()
                evt.accepted = false
                return
            }

            let grid  = scene.dimensions()
            let count = cast(u64, .columns ? grid.x : grid.y)
            let area  = .workspace.gridBody()
            let span  = .columns ? area.width : area.height
            let gap   = .workspace.gridGap()
            let at    = (.columns ? point.x - area.x : point.y - area.y) - .grabOffset
            let ratio = (at - (cast(f32, .track) - 0.5) * gap) / Math.max(span - cast(f32, count - 1) * gap, 1)
            if grid.x == 1 or grid.y == 1
            {
                scene.split = Math.clamp(ratio, 0.18, 0.82)
            }
            else if .columns
            {
                scene.columnCuts.resize(.track, count, ratio)
            }
            else
            {
                scene.rowCuts.resize(.track, count, ratio)
            }

            .workspace.layoutScene()

        default:
            evt.accepted = false
        }
    }
}

impl ViewerWorkspace
{
    mtd trackViewHover(evt: *MouseEvent)
    {
        let position = evt.surfacePos
        let moved    = not .pointerKnown or position != .pointerPosition
        let document = .documentAtPointer(position)
        .updateHoveredDocument(document)
        if evt.kind == .Leave
        {
            return
        }

        .pointerKnown    = true
        .pointerPosition = position
        if moved and document and document.usesTimedViewerBar()
        {
            document.notePointer(position, moved: true)
        }
    }

    mtd documentAtPointer(position: Math.Point)->*ViewerWindow?
    {
        let scene = .scene()
        if scene
        {
            let point = .surfaceToLocal(position)
            for view, index in scene.views where view.document and view.document.isLocallyVisible()
            {
                if .cellRect(scene, index).contains(point)
                {
                    return view.document
                }
            }
        }

        return null
    }

    mtd updateHoveredDocument(document: *ViewerWindow?)
    {
        if document == .hoveredDocument
        {
            return
        }

        let previous = .hoveredDocument
        .hoveredDocument = document
        if previous and .usesCellCaptions() and previous.usesTimedViewerBar()
        {
            previous.concealViewerBar()
        }
    }

    mtd isHoveredDocument(document: *ViewerWindow?)->bool => .hoveredDocument == document

    private mtd maximizedWorkBottom()->f32
    {
        let document = .activeDocument()
        var bottom   = document.documentArea().bottom()
        if document.currentCommands
        {
            bottom = Math.min(bottom, document.viewerBar.position.y)
        }

        return .surfaceToLocal(document.localToSurface(Math.Point{0, bottom})).y
    }

    mtd layoutMaximizedHint()
    {
        if .maxHint and (.scene()?.maximized orelse false)
        {
            .maxHint.margin.w = Math.max(0, .clientRect().bottom() - .maximizedWorkBottom())
            .maxHint.itf.onLayout()
        }
    }

    mtd showMaximizedHint(show: bool)
    {
        if not show
        {
            if .maxHint
            {
                discard .app().animator.leave(.maxHint)
            }

            .stopTimer(&.maxHintTimer)
            return
        }

        if not .maxHint
        {
            .maxHint = HintLine.create(me, "scope.scene.maximized.hint")
        }

        let hint = .maxHint
        let text = appStrings()
        hint.clearHints()
        hint.addHint(Input.formatKeyShortcut(.None, .Escape), text.scene_HintReturn)
        hint.addHint(Input.formatKeyShortcut(.Alt, .Left), text.scene_HintNavigate)
        hint.addHint(Input.formatKeyShortcut(.Control, .Space), text.ui_HintLens)
        hint.setGrounded(true)
        .layoutMaximizedHint()
        hint.bringToFront()
        discard .app().animator.arrive(hint)
        .stopTimer(&.maxHintTimer)
        .maxHintTimer = .addTimer(ViewerWindow.ViewerBarLinger)
    }

    mtd clearDropHighlight()
    {
        if .dropView != Swag.U64.Max
        {
            .dropView = Swag.U64.Max
            .invalidate()
            .refreshComparison()
        }

        .primary.dropHighlight.hide()
    }

    mtd vacantCellAt(scene: const *ViewerScene, point: Math.Point)->u64
    {
        if (.isTiled() or scene.views.isEmpty()) and not .comparisonVisible()
        {
            for cell in scene.cellCount() where scene.viewInCell(cell) == Swag.U64.Max and .gridCellRect(scene, cell).contains(point)
            {
                return cell
            }
        }

        return Swag.U64.Max
    }

    mtd dropFiles(evt: *DragDropEvent, onTabs = false)->bool
    {
        if evt.kind == .Leave
        {
            .clearDropHighlight()
            return true
        }

        let effect = pickDropEffect(evt.allowed & (DropEffect.Copy | DropEffect.Link), evt.modifiers)
        if not evt.data.hasFiles() or evt.data.files.count > MaxViews or effect == .None
        {
            .clearDropHighlight()
            return false
        }

        .closeSwitcher(choose: false)

        let scene = .scene()
        let one   = evt.data.files.count == 1
        var index = Swag.U64.Max
        if scene and one and not onTabs
        {
            let point = .surfaceToLocal(evt.surfacePos)
            for view, i in scene.views where (view.document?.isLocallyVisible() orelse false)
            {
                let rect = .dropRect(scene, i)
                if not rect.isEmpty() and rect.contains(point)
                {
                    index = scene.cellOf(i)
                    break
                }
            }

            if index == Swag.U64.Max
            {
                index = .vacantCellAt(scene, point)
            }

            if index == Swag.U64.Max
            {
                .clearDropHighlight()
                return true
            }
        }

        if evt.kind == .Drop
        {
            .clearDropHighlight()
            if not one
            {
                let paths = evt.data.files.toSlice()
                let start = scene ? .vacantCellAt(scene, .surfaceToLocal(evt.surfacePos)) : Swag.U64.Max
                if onTabs or not .fillGrid(paths, start)
                {
                    .openScene(paths, .Auto)
                }
            }
            else if index != Swag.U64.Max
            {
                let view = scene!.viewInCell(index)
                if view == Swag.U64.Max
                {
                    .focusVacancy(index)
                    .activeDocument().queueFile(evt.data.files[0])
                }
                else
                {
                    .dismissVacancy()
                    .replaceDocument(view, evt.data.files[0])
                }
            }
            else
            {
                .openDocument(evt.data.files[0])
            }
        }
        else if index == Swag.U64.Max
        {
            .clearDropHighlight()
            if not scene
            {
                .primary.dropHighlight.showTarget(false)
            }
        }
        else if .dropView != index
        {
            .dropView = index
            .invalidate()
        }

        evt.effect = effect
        return true
    }

    private mtd fillGrid(paths: const [..] String, start: u64)->bool
    {
        let scene = .scene()
        if not scene or
           not scene.manual or
           not .isTiled() or
           scene.compared or
           paths.count > scene.cellCount() - scene.views.count
        {
            return false
        }

        .dismissVacancy()
        let first = start == Swag.U64.Max ? 0 : start
        var next: u64
        for offset in scene.cellCount()
        {
            let cell = (first + offset) % scene.cellCount()
            if scene.viewInCell(cell) != Swag.U64.Max
            {
                continue
            }

            scene.views.add({path: paths[next], cellPlusOne: cell + 1})
            if next == 0
            {
                scene.active = scene.views.count - 1
            }

            let view = scene.views.backPtr()
            ViewerWorkspace.attachDocument(me, view, remember: true)
            next += 1
            if next == paths.count
            {
                break
            }
        }

        .showScene()
        catch .primary.saveState()
        return true
    }

    mtd routeSceneKey(evt: *KeyEvent, source: *Wnd)->bool
    {
        if evt.kind == .Released and
           (evt.key == .Control or evt.key == .LControl or evt.key == .RControl) and
           .switcher
        {
            .closeSwitcher(choose: true)
            return true
        }

        if evt.kind == .Released and
           .mediaPlayKeyDown and
           (evt.key == .Space or evt.key == .MediaPlayPause)
        {
            .mediaPlayKeyDown = false
            return true
        }

        if evt.kind != .Pressed
        {
            return false
        }

        let cycle    = evt.key == .Tab and (evt.modifiers == .Control or evt.modifiers == .CtrlShift)
        let document = .activeDocument()
        if document.lens.isOpen()
        {
            return cycle or (evt.modifiers != .None and document.keyShortcut(evt.modifiers, evt.key) == ViewerCommands.Close)
        }

        if cycle and .scenes.count > 1
        {
            .cycleSwitcher(evt.modifiers.has(.Shift))
            return true
        }

        if .switcher
        {
            if evt.key == .Escape
            {
                .closeSwitcher(choose: false)
            }

            return true
        }

        if .focusOnGrid and evt.key == .Tab and (evt.modifiers == .None or evt.modifiers == .Shift)
        {
            .selectView(.scene()!.active)
            return true
        }

        let shortcut = document.keyShortcut(evt.modifiers, evt.key) orelse ""
        if shortcut == TabCommands.New
        {
            return document.runCommand(shortcut)
        }

        let swap = Slice.findLinear(SceneCommands.SwapDirections, shortcut) != Swag.U64.Max
        if source is EditBox or .focusedWindow() is EditBox
        {
            if document.searchComparison and
               document.searchBox.hasFocus() and
               .routeComparisonKey(evt, source)
            {
                return true
            }

            return shortcut == SceneCommands.Maximize or swap
        }

        if .vacancy and evt.modifiers == .None and evt.key == .Return
        {
            .vacancy.chooseFile()
            return true
        }

        if swap
        {
            return document.runCommand(shortcut)
        }

        if evt.modifiers == .Alt and .moveView(evt.key, swap: false)
        {
            return true
        }

        if .routeComparisonKey(evt, source) or .routeSceneMediaKey(evt, source)
        {
            return true
        }

        if (document.informationOpen() or (.scene()?.maximized orelse false)) and
           shortcut == ViewerCommands.Dismiss
        {
            return document.runCommand(ViewerCommands.Dismiss)
        }

        return false
    }
}

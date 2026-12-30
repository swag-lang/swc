#global internal

using Core, Gui, Pixel

// A scene in the strip: its tab, or the chip that lists the scenes left out.
struct SceneTabItem
{
    rect:  Math.Rectangle
    scene: u64 = Swag.U64.Max     // The scene the tab opens; `Swag.U64.Max` for the chip of the rest.
    tabId: u64     // Stable across index changes. Zero denotes the overflow chip.
}

// The scenes of a workspace, set in the strip between the commands and the actions.
//
// The active scene uses the selected button's ground and outline. Labels and file-kind hues
// stay the same across states. Inactive tabs show their chip and close glyph under the pointer.
// A final chip lists the tabs outside the strip as `+N`, or `k / n` when only the active tab fits.
struct SceneTabs
{
    using wnd:         Wnd
    late workspace:    *ViewerWorkspace
    late presentation: *SceneTabsPresentation
    items:             Array!{SceneTabItem}
    hidden:            Array!{u64}
    moreText:          String
    hovered:           u64 = Swag.U64.Max
    closeHot:          bool
    hoverPoint:        Math.Point
    nextTabId:         u64 = 1
    dragTab:           u64     // One more than the tab under a press that may become a drag.
    dragFrom:          u64     // Tab on screen when it was pressed.
    dragOrigin:        Math.Point
}

impl SceneTabs
{
    const Gap       = 2.0      // Air between two tabs.
    const Leading   = 10.0     // Air before a name, and after it on a tab without its cross.
    const CloseSize = ViewerFileCaption.CloseSize
    const CloseGap  = ViewerFileCaption.CloseGap
    const GlyphSize = 12.0     // The layout glyph before the name of a scene that is not a single view.
    const GlyphGap  = 6.0
    const MinWidth  = 84.0     // Narrowest an inactive tab gets before the rest go in the chip.

    func create(workspace: *ViewerWorkspace)->*SceneTabs
        where ends any SurfaceWnd
        where ends workspace
    {
        let result = Wnd.create!{SceneTabs}(unwrap workspace.surface?.wnd, "scope.scene.tabs")
        result.workspace       = workspace
        result.backgroundStyle = .Transparent
        result.focusPolicy     = .Click
        result.wndFlags.add(.TopMost)
        result.presentation = SceneTabsPresentation.create(result)
        result.hide()
        return result
    }

    mtd font()->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches => .theme().createDefaultFont(.themeMetrics().wnd_TitleFontSize)

    // The air after the cross equals the air above and under it.
    mtd closeTrailing()->f32 => (ViewerWorkspace.ViewTitleHeight - CloseSize) * 0.5

    mtd hasGlyph(scene: u64)->bool
    {
        let value = unwrap .workspace.scenes[scene]
        return value.explorerPaneIndex() != Swag.U64.Max or
               value.layout != .Single or
               value.views.count == 1 and
               (not value.views[0].path.isEmpty() or value.views[0].showsPlaces())
    }

    mtd isExplorerTab(scene: u64)->bool
    {
        let value = unwrap .workspace.scenes[scene]
        if value.views.count != 1
        {
            return false
        }

        let view     = ref value.views[0]
        let document = view.document
        return document ? document.isExploring() and not document.explorerTransition :
               not view.explorerState.path.isEmpty() or view.showsPlaces()
    }

    mtd glyphLayout(scene: u64)->SceneLayout => .workspace.scenes[scene]!.layout

    // A tab named after the folder it browses shows that folder; other grids show their layout, and
    // a single view its file kind or its Explorer folder.
    mtd glyph(scene: u64)->Icon
    {
        let value   = unwrap .workspace.scenes[scene]
        let browsed = value.explorerPaneIndex()
        if browsed != Swag.U64.Max
        {
            return .workspace.activeDocument().directoryGlyph(value.views[browsed].path.toString(), GlyphSize)
        }

        if value.layout != .Single
        {
            return .workspace.activeDocument().sceneLayoutGlyph(.glyphLayout(scene), GlyphSize)
        }

        let view      = ref value.views[0]
        let path      = view.path.toString()
        let directory = .isExplorerTab(scene) or
                        not view.location.paths.isEmpty() or
                        (view.document?.isLocationViewer() orelse false)
        if directory
        {
            return .workspace.activeDocument().directoryGlyph(path, GlyphSize)
        }

        var glyph = .workspace.activeDocument().fileNameIcon(path, GlyphSize)
        glyph.color = .theme().fileGlyph(path, false, GlyphSize).color
        return glyph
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
    private mtd naturalWidth(scene: u64, font: *Font)->f32
    {
        let name  = Math.ceil(Tab.measureLabel(me, .label(scene), font))
        let glyph = .hasGlyph(scene) ? GlyphSize + GlyphGap : 0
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
        let addSize = Math.min(ViewerWorkspace.ViewTitleHeight, room.width)
        defer
        {
            if .hovered < Swag.U64.Max
            {
                let point = .surfaceToLocal(.hoverPoint)
                .updateHover(.hit(point), point)
            }

            .presentation.layoutChanged(room, count)
        }

        for scene in .workspace.scenes where scene!.tabId == 0
        {
            scene.tabId = .nextTabId
            .nextTabId  += 1
        }

        .items.clear()
        .hidden.clear()
        .show(.workspace.showsSceneTabs() and room.width > 0 and room.height > 0 and count > 0)
        if not .isLocallyVisible()
        {
            .hovered = Swag.U64.Max
            let top = room.vertCenter() - ViewerWorkspace.ViewTitleHeight * 0.5
            .workspace.newTabButton.setPosition({room.x, top, addSize, ViewerWorkspace.ViewTitleHeight}, computeLayout: false)
            return
        }

        let tabsWidth = Math.max(room.width - addSize - Gap, 0)
        let font      = .font()
        let active    = Math.min(.workspace.active, count - 1)
        var widths: Array!{f32}
        var total:  f32
        for i in count
        {
            widths.add(.naturalWidth(i, font))
            total += widths[i]
        }

        total += Gap * cast(f32, count - 1)
        widths[active] = Math.min(widths[active], tabsWidth)

        // Too wide: the inactive tabs close up together, down to their narrowest.
        if total > tabsWidth and count > 1
        {
            var inactive = total - widths[active] - Gap * cast(f32, count - 1)
            let free     = tabsWidth - widths[active] - Gap * cast(f32, count - 1)
            var cap      = Math.max(free / cast(f32, count - 1), MinWidth)
            for _ in 4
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
        for _ in count
        {
            shown.add(true)
        }

        if total > tabsWidth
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
                    if side == 1 and step > active
                    {
                        continue
                    }

                    let index = side == 0 ? active + step : active - step
                    if index >= count
                    {
                        continue
                    }

                    if used + widths[index] + Gap <= tabsWidth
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
                .items.add({rect: {0, 0, widths[i], ViewerWorkspace.ViewTitleHeight}, scene: i, tabId: .workspace.scenes[i]!.tabId})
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
            let span = Math.min(.moreWidth(.moreText, font), Math.max(tabsWidth - width, 0))
            .items.add({rect: {0, 0, span, ViewerWorkspace.ViewTitleHeight}})
            width += span + Gap
        }

        width = Math.max(width - Gap, 0)
        var x = 0.0
        for ref item in .items
        {
            item.rect.x = x
            x += item.rect.width + Gap
        }

        // Keep the new-tab action with the strip and center the complete group in the caption room.
        let groupWidth = width + Gap + addSize
        let left       = Math.clamp(caption.clientRect().horzCenter() - groupWidth * 0.5, room.x, Math.max(room.x, room.right() - groupWidth))
        let top        = room.vertCenter() - ViewerWorkspace.ViewTitleHeight * 0.5
        .setPosition({Math.round(left), Math.round(top), width, ViewerWorkspace.ViewTitleHeight}, computeLayout: false)
        .workspace.newTabButton.setPosition({Math.round(left + width + Gap), Math.round(top), addSize, ViewerWorkspace.ViewTitleHeight}, computeLayout: false)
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

    // Lists the scenes the strip has no room for.
    private mtd showHiddenMenu(position: Math.Point)
    {
        let owner = .workspace.activeDocument()
        let sheet = OptionSheet.View.create(me, func|tabs = me, owner|(page)
        {
            for scene in tabs.hidden
            {
                let icon = tabs.hasGlyph(scene) ? tabs.glyph(scene) : Icon{}
                page.addChoice(tabs.label(scene), scene == tabs.workspace.active, func|owner, scene|()
                {
                    owner.sendCommand!{TabOptions}(TabCommands.Select, {tab: scene + 1})
                }, icon: icon)
            }
        }, owner: owner)
        sheet.afterChoice = .Close
        sheet.doModal(position, autoDestroy: true)
    }

    private mtd showTabMenu(index: u64, position: Math.Point)
    {
        let owner = .workspace.activeDocument()
        let menu  = MenuCtrl.createPopup(me, owner: owner)
        let scene = unwrap .workspace.scenes[index]
        if scene.views.count == 1 and
           not scene.views[0].path.isEmpty() and
           not scene.views[0].showsPlaces()
        {
            let view = ref scene.views[0]
            let path      = view.path
            let document  = view.document
            let explorer  = document?.explorer
            let folderTab = .isExplorerTab(index)
            if folderTab
            {
                let member  = explorer ? explorer.requestedFolder.toString() : view.explorerState.folder.toString()
                let archive = (explorer?.listing.isArchive orelse view.explorerArchive) or member.count != 0
                let location = member.count ? Format.toString("%/%", path, member) : String.from(path)
                owner.addLocationActions(menu, directory: not archive, archive: archive)
                setPathMenuArguments(menu, path, location: location)
            }
            else
            {
                let file = MenuCtrl.createPopup(menu, owner: owner)
                owner.addFileActions(file, path)
                setPathMenuArguments(file, path)
                menu.addPopup(appStrings().lens_File, file, icon: .theme().icon(.File, themeRowIconSize(.themeMetrics())))
            }

            menu.addSeparator()
        }

        menu.addItems([TabCommands.New, TabCommands.NewGrid, TabCommands.OpenFile, TabCommands.OpenFolder])
        menu.addSeparator()
        let tab = Format.toString("tab: %", index + 1)
        for id in [TabCommands.Close, TabCommands.CloseOthers]
        {
            let state = owner.sendComputeCommandStateEvent(id)
            menu.addItem(state.name, id, state.icon).setArguments([tab.toString()])
        }

        menu.addItem(TabCommands.CloseAll)
        discard menu.doModal(position, .AnchorBottomCenter, autoDestroy: true)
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

    mtd updateHover(hovered: u64, point: Math.Point)
    {
        let closeHot = hovered < .items.count and
                       .items[hovered].scene != Swag.U64.Max and
                       .closeRect(.items[hovered].rect).contains(point)
        if hovered != .hovered or closeHot != .closeHot
        {
            if hovered != .hovered and hovered < .items.count
            {
                var options: AnimationOptions
                options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
                options.easing   = .EaseOut
                discard .app().animator.animateF32(.presentation, AnimationChannel.from("Scope.SceneTabs.Hover"), 0, 1, func(view, value) { view.hoverOpacity = value }, options)
            }

            .hovered  = hovered
            .closeHot = closeHot
            .invalidate()
        }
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

impl SceneTabs
{
    private mtd pressTab(scene: u64, at: Math.Point)
    {
        .dragTab    = scene + 1
        .dragFrom   = .workspace.active
        .dragOrigin = at
        .captureMouse()
    }

    private mtd endTabPress()
    {
        .dragTab = 0
        if .mouseCapture() == me
        {
            .releaseMouse()
        }
    }

    // A tab pulled out of the strip carries what its panes show. The tab the reader was looking
    // at comes back, so the drop can land in it.
    private mtd dragOutOfStrip(evt: *MouseEvent)
    {
        if not .app().mouse.isButtonPressed(.Left)
        {
            .endTabPress()
            return
        }

        if .surfaceRect().contains(evt.surfacePos) or not .exceedsDragThreshold(.dragOrigin, evt.surfacePos)
        {
            return
        }

        let index     = .dragTab - 1
        let workspace = .workspace
        .endTabPress()
        if index >= workspace.scenes.count
        {
            return
        }

        var data:  DragData
        var count: u64
        for ref view in workspace.scenes[index]!.views where count < ViewerWorkspace.MaxViews
        {
            var path: String
            if let document = view.document
            {
                path = document.isExploring() ? document.paneFolder() : document.paneFile()
            }
            else
            {
                path = view.path.isEmpty() ? view.explorerState.path : view.path
            }

            if not path.isEmpty()
            {
                data.addFile(path)
                count += 1
            }
        }

        if .dragFrom != index and .dragFrom < workspace.scenes.count
        {
            workspace.activeDocument().sendCommand!{TabOptions}(TabCommands.Select, {tab: .dragFrom + 1})
        }

        if count
        {
            discard .startDrag(ref data, .Copy)
        }
    }
}

impl IWnd for SceneTabs
{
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

        case .Move where .dragTab != 0:
            .dragOutOfStrip(evt)

        case .Released where .dragTab != 0:
            .endTabPress()

        case .Move, .Enter, .Leave:
            .hoverPoint = evt.surfacePos
            .updateHover(evt.kind == .Leave ? Swag.U64.Max : index, point)

        case .Pressed where index < .items.count:
            let item = .items[index]
            if item.scene == Swag.U64.Max
            {
                return
            }

            let close = .closeRect(item.rect)
            if evt.button == .Middle or evt.button == .Left and .showsClose(index) and close.contains(point)
            {
                .workspace.activeDocument().sendCommand!{TabOptions}(TabCommands.Close, {tab: item.scene + 1})
            }
            else if evt.button == .Left and item.scene == .workspace.active
            {
                .pressTab(item.scene, evt.surfacePos)

                // The active tab stands for its whole scene, as the strip around it does.
                .workspace.releaseCellFocus()
            }
            else if evt.button == .Left
            {
                .pressTab(item.scene, evt.surfacePos)
                .workspace.activeDocument().sendCommand!{TabOptions}(TabCommands.Select, {tab: item.scene + 1})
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

impl ViewerWorkspace
{
    // The name of a grid cell offers what the tab of a single file offers: the actions of its
    // file, then what closes it, here the cell rather than the tab. The cell becomes the active
    // one first, so every entry acts on the file the reader pointed at.
    mtd showCellCaptionMenu(child: *Wnd, position: Math.Point)->bool
    {
        let scene = .scene()
        if not scene or not .usesCellCaptions()
        {
            return false
        }

        for view, index in scene.views where view.document
        {
            let document = view.document
            if child != document.paneBar
            {
                continue
            }

            let path = view.path
            if path.isEmpty()
            {
                return false
            }

            .selectView(index)
            let menu = MenuCtrl.createPopup(document, owner: document)
            document.addFileActions(menu, path)
            menu.addSeparator()
            menu.addItems([SceneCommands.Maximize, ViewerCommands.Close])
            setPathMenuArguments(menu, path)
            discard menu.doModal(position, autoDestroy: true)
            return true
        }

        return false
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
                    var leave = deref mouse
                    leave.kind = .Leave
                    control.sendEvent(ref leave)
                }
            }

            return false
        }

        .primary.windowMenuCaptionButton.hookOnEvent = holdInput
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
                   document.hasFileRequest() or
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

    mtd cellRect(scene: *const ViewerScene, index: u64)->Math.Rectangle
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

    mtd dropRect(scene: *const ViewerScene, index: u64)->Math.Rectangle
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

    // Reports whether `document` is the cell the keyboard works in, which a grid marks by
    // outlining the chip of its name at the start of its foot.
    mtd marksActiveCell(document: *ViewerWindow)->bool
        => .isTiled() and .usesCellCaptions() and not .focusOnGrid and .activeDocument() == document

    mtd paneFocusRect(content: Math.Rectangle)->Math.Rectangle
    {
        if content.isEmpty()
        {
            return {}
        }

        let metrics = .themeMetrics()
        let inset   = Math.min(metrics.floating_Inset * 0.5, content.width * 0.25)
        let height  = metrics.splitView_HotRule
        let y       = Math.round(content.y - (.paneFocusGutter() + height) * 0.5)
        return {content.x + inset, y, content.width - 2 * inset, height}
    }

    // The seams belong to the ground between cells, including vacant ones. The shared
    // title strip and any panels that open over the workspace keep their own ground.
    mtd paintGridDividers(painter: *Painter, scene: *const ViewerScene)
        where ends painter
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
        where ends painter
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
    }
}

struct SceneDivider
{
    using wnd:      Wnd
    late workspace: *ViewerWorkspace
    track:          u64
    columns:        bool
    hoverOpacity:   f32
    hot:            bool
    dragging:       bool
    grabOffset:     f32
}

impl SceneDivider
{
    func create(workspace: *ViewerWorkspace, track: u64, columns: bool)->*SceneDivider
        where ends workspace.children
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
            .hoverOpacity = 0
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
        if .hoverOpacity == 0 and not .dragging
        {
            return
        }

        let area = .clientRect()
        let size = .themeMetrics().splitView_HotRule
        let line = .columns ? Math.Rectangle{Math.floor(area.horzCenter() - size * 0.5), 0, size, area.height} :
                   Math.Rectangle{0, Math.floor(area.vertCenter() - size * 0.5), area.width, size}
        evt.paintContext.painter.fillRect(line, .themeColors().arc.withAlphaF32(.dragging ? 1 : .hoverOpacity))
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
            var options: AnimationOptions
            options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
            options.easing   = .EaseOut
            discard .app().animator.animateF32(me, AnimationChannel.from("Scope.Divider.Hover"), .hoverOpacity, .hot ? 1 : 0, func(divider, value) { divider.hoverOpacity = value }, options)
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
            if scene.usesSplit()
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
            if scene.usesSplit()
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
        where me keeps evt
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

    mtd documentAtPointer(position: Math.Point)->maybe *ViewerWindow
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

    mtd updateHoveredDocument(document: maybe *ViewerWindow)
        where .hoveredDocument keeps document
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

    mtd isHoveredDocument(document: maybe *ViewerWindow)->bool => .hoveredDocument == document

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

            .stopTimer(ref .maxHintTimer)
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
        .stopTimer(ref .maxHintTimer)
        .maxHintTimer = .addTimer(ViewerWindow.ViewerBarLinger)
    }

    mtd clearDropHighlight()
    {
        .dropView = Swag.U64.Max
        .stopTimer(ref .dropLeaveTimer)
        .forgetDropEdge()
        .dropZones?.leave()
        discard .app().animator.leave(.primary.dropHighlight)
        .hideDropFrame()
    }

    private mtd hideDropFrame()
    {
        if .dropHighlight
        {
            discard .app().animator.leave(.dropHighlight)
        }
    }

    mtd vacantCellAt(scene: *const ViewerScene, point: Math.Point)->u64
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
        .stopTimer(ref .dropLeaveTimer)
        if evt.kind == .Leave
        {
            // Passing from one control to another inside the window changes nothing on screen,
            // unless the next one keeps the drag for itself.
            if evt.nextTarget and (evt.nextTarget == me or .isOwnerOf(evt.nextTarget))
            {
                .dropLeaveTimer = .addTimer(50_ms)
            }
            else
            {
                .clearDropHighlight()
            }

            return true
        }

        if not onTabs and evt.data.hasContents() and .dropContainerContent(evt)
        {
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

        // Over a pane, the zones say what releasing does.
        var zone = PaneDropZone.Refused
        let view = scene and index != Swag.U64.Max ? scene.viewInCell(index) : Swag.U64.Max
        if view != Swag.U64.Max
        {
            // The whole pane is the source, whatever control of it is under the pointer.
            let document = scene!.views[view].document
            let own      = document == .activeDocument() and (document?.explorer?.draggingFile orelse false)
            zone = .hoverDropZones(view, evt.data.files[0], .surfaceToLocal(evt.surfacePos), own)
            if zone == .Refused
            {
                // The desktop only delivers a drop that the last position accepted, and the edge
                // may be chosen without another move.
                if .isDropEdgePending() and evt.kind != .Drop
                {
                    evt.effect = effect
                }
                else
                {
                    .clearDropHighlight()
                }

                return true
            }
        }

        if evt.kind == .Drop
        {
            .clearDropHighlight()
            if zone != .Refused and zone != .Centre
            {
                discard .dropOnZone(view, zone, evt.data.files[0])
            }
            else if not one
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
                if .dropLinkedExplorerFile(unwrap scene, index, evt.data.files[0])
                {
                    evt.effect = effect
                    return true
                }

                if view == Swag.U64.Max
                {
                    .focusVacancy(index)
                    .activeDocument().queueFile(evt.data.files[0])
                    let opened = scene.viewInCell(index)
                    if .dragSource and opened != Swag.U64.Max
                    {
                        .linkOpenedPane(scene, .dragSource, opened)
                        .showScene()
                    }
                }
                else
                {
                    discard .dropOnZone(view, .Centre, evt.data.files[0])
                }
            }
            else
            {
                .openDocument(evt.data.files[0])
            }
        }
        else if index == Swag.U64.Max
        {
            .dropView = Swag.U64.Max
            .forgetDropEdge()
            .dropZones?.leave()
            if onTabs
            {
                .dropHighlight?.showTargetIn(.tabs.position)
            }
            else
            {
                .dropHighlight?.showTarget(false)
            }
        }
        else
        {
            .dropView = index
            .hideDropFrame()
            if view == Swag.U64.Max
            {
                .aimDropCell(.gridCellRect(unwrap scene, index))
            }
        }

        evt.effect = effect
        return true
    }

    private mtd fillGrid(paths: [..] const String, start: u64)->bool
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

        // A document with a place to return to answers before the neighbouring view does.
        let step = Viewer.historyKeyDirection(evt)
        if step and not .focusOnGrid and not .vacancy and document.canStepReading(step)
        {
            document.stepReading(step)
            return true
        }

        if evt.modifiers == .Alt and .moveView(evt.key, swap: false)
        {
            return true
        }

        if .routeComparisonKey(evt, source) or .routeSceneMediaKey(evt, source)
        {
            return true
        }

        if (document.informationFloats() or (.scene()?.maximized orelse false)) and
           shortcut == ViewerCommands.Dismiss
        {
            return document.runCommand(ViewerCommands.Dismiss)
        }

        return false
    }
}

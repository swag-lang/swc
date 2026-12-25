#global internal

using Core, Gui, Pixel

// The places a drop can go to over a pane: onto it, or into a new pane beside it.
enum PaneDropZone
{
    Refused     // Nothing under the pointer takes the drop.
    Centre
    Left
    Right
    Below
}

// The zones of the hovered pane, each named after what releasing there does.
struct PaneDropZones
{
    using wnd: Wnd
    areas:     [5] Math.Rectangle     // Indexed by zone; an empty one is not offered.
    labels:    [5] String
    hot:       PaneDropZone
}

impl PaneDropZones
{
    func create(parent: *Wnd)->*PaneDropZones
    {
        let zones = Wnd.create!{PaneDropZones}(parent, "scope.pane.dropZones")
        zones.backgroundStyle = .Transparent
        zones.wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
        zones.hide()
        return zones
    }

    mtd present(bounds: Math.Rectangle, hot: PaneDropZone)
    {
        .hot = hot
        .setPosition(bounds, computeLayout: false)
        .show()
        .bringToFront()
        .invalidate()
    }
}

impl IWnd for PaneDropZones
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let corner  = metrics.corner_Control
        let font    = .theme().createDefaultFontFs(14)

        // The pane recedes under its zones, so their names read over any content.
        painter.fillRect(.clientRect(), colors.surface.withAlphaF32(0.86))
        for index in 5
        {
            var area = .areas[index]
            if area.isEmpty()
            {
                continue
            }

            let hot = cast(u32, .hot) == cast(u32, index)
            area.inflate(-4)
            var pen = Pen.createSolid(hot ? Voltage : colors.faintText.withAlphaF32(0.4), hot ? metrics.focusRing_Size : painter.hairline(metrics.wnd_BorderSize))
            pen.borderPos = .Inside
            if hot
            {
                painter.fillRoundRect(area, corner, corner, Voltage.withAlphaF32(0.12))
            }

            painter.drawRoundRect(area, corner, corner, pen)
            painter.drawStringCenter(area.horzCenter(), area.vertCenter(), .labels[index], font, hot ? colors.text : colors.softText)
        }
    }
}

impl ViewerWorkspace
{
    // The zone of `rect` under `point`. A narrow or low pane only takes what is dropped onto it.
    private mtd dropZonesFor(rect: Math.Rectangle, edges, below: bool)->[5] Math.Rectangle
    {
        var areas: [5] Math.Rectangle
        var centre = rect
        if edges and rect.width >= 360
        {
            let side = Math.round(Math.clamp(rect.width * 0.22, 80, 200))
            areas[2]     = {rect.x, rect.y, side, rect.height}
            areas[3]     = {rect.right() - side, rect.y, side, rect.height}
            centre.x     += side
            centre.width -= 2 * side
        }

        if below and rect.height >= 320
        {
            let low = Math.round(Math.clamp(rect.height * 0.22, 64, 160))
            areas[4]      = {centre.x, rect.bottom() - low, centre.width, low}
            centre.height -= low
        }

        areas[1] = centre
        return areas
    }

    // What releasing `path` onto the pane of `document` does, in words.
    private mtd dropCentreName(document: *ViewerWindow, path: string)->String
    {
        let text   = appStrings()
        let folder = Directory.exists(path)
        switch document.paneForm()
        {
        case .Tree:
            return String.from(folder ? text.drop_TreeRoot : text.drop_ShowInTree)

        case .Folder:
            if folder
            {
                return String.from(text.scene_PaneListFolder)
            }

            return String.from(.isArchivePath(document, path) ? text.drop_ListContents : text.drop_ShowInFolder)

        case .File:
            return String.from(folder ? text.scene_PaneListFolder : text.drop_OpenFile)
        }
    }

    private mtd isArchivePath(document: *ViewerWindow, path: string)->bool
    {
        let choices = document.index.choices(path)
        return choices.count != 0 and choices[0].key == "archive"
    }

    // Shows the zones of the pane in view `view` and returns the one under `point`, or nothing
    // where the pane takes nothing.
    mtd hoverDropZones(view: u64, path: string, point: Math.Point, ownPane: bool)->PaneDropZone
    {
        let scene    = unwrap .scene()
        let document = unwrap scene.views[view].document
        let rect     = .dropRect(scene, view)
        let edges    = .canAddPane() and not .comparisonVisible()
        let areas    = .dropZonesFor(rect, edges, edges and scene.views.count == 1)

        var zone = PaneDropZone.Refused
        for index in 5 where not areas[index].isEmpty() and areas[index].contains(point)
        {
            const Zones = [PaneDropZone.Refused, .Centre, .Left, .Right, .Below]
            zone = Zones[index]
            break
        }

        // A pane never takes back onto itself what was dragged out of it.
        if zone == .Refused or ownPane and zone == .Centre
        {
            return .Refused
        }

        if not .dropZones
        {
            .dropZones = PaneDropZones.create(me)
        }

        let zones = .dropZones
        let text  = appStrings()
        for index in 5
        {
            var area = areas[index]
            if not area.isEmpty()
            {
                area.x -= rect.x
                area.y -= rect.y
            }

            zones.areas[index] = area
        }

        zones.labels[1] = ownPane ? String{} : .dropCentreName(document, path)
        if ownPane
        {
            zones.areas[1] = {}
        }

        zones.labels[2] = String.from(text.drop_NewLeft)
        zones.labels[3] = String.from(text.drop_NewRight)
        zones.labels[4] = String.from(text.drop_NewBelow)
        zones.present(rect, zone)
        return zone
    }

    // Releases `path` on the zone of the pane in view `view`.
    mtd dropOnZone(view: u64, zone: PaneDropZone, path: string)->bool
    {
        let scene = .scene()
        if not scene or view >= scene.views.count
        {
            return false
        }

        .dismissVacancy()
        if zone != .Centre
        {
            let placement: PanePlacement = zone == .Left ? .Left : zone == .Right ? .Right : .Below
            .selectView(view)
            let active = scene.views[scene.active].document
            active!.sendCommand!{PaneOpenOptions}(PaneCommands.Open, {path: String.from(path), placement: placement})
            return true
        }

        // Dropping onto a following pane cuts its link: the reader chose for this pane.
        discard scene.follow(view, Swag.U64.Max)
        let document = unwrap scene.views[view].document
        let folder   = Directory.exists(path)
        let form     = document.paneForm()
        if form == .Tree
        {
            .selectView(view)
            let explorer = unwrap document.explorer
            if folder
            {
                explorer.navigate(path)
            }
            else
            {
                explorer.treeFile = String.from(path)
                explorer.showFile(path)
            }

            explorer.refreshFolderTreeSelection()
        }
        else if form == .Folder and not folder and not .isArchivePath(document, path)
        {
            .selectView(view)
            (unwrap document.explorer).showFile(path)
        }
        else
        {
            .replaceDocument(view, path)
        }

        catch .primary.saveState()
        return true
    }
}

impl ViewerWindow
{
    // Lets a level of a breadcrumb be dragged, as a row of a listing is, to open its folder
    // elsewhere. A plain click still navigates.
    mtd dragPathLevel(bar: *PathBar, evt: *MouseEvent)->bool
    {
        let breadcrumb = bar.breadcrumb
        if evt.kind == .Pressed and evt.button == .Left
        {
            let at = breadcrumb.surfaceToLocal(evt.surfacePos) + breadcrumb.scrollPos
            .pathDragPath.clear()
            for item in breadcrumb.items where not item.bodyRect.isEmpty() and item.bodyRect.contains(at)
            {
                .pathDragPath   = item.tag
                .pathDragOrigin = evt.surfacePos
                break
            }

            return false
        }

        if evt.kind == .Released
        {
            .pathDragPath.clear()
            return false
        }

        if evt.kind != .Move or
           .pathDragPath.isEmpty() or
           not .app().mouse.isButtonPressed(.Left) or
           not breadcrumb.exceedsDragThreshold(.pathDragOrigin, evt.surfacePos)
        {
            return false
        }

        let path = #move .pathDragPath
        if not Directory.exists(path) and not File.exists(path)
        {
            return false
        }

        if breadcrumb.mouseCapture() == breadcrumb
        {
            breadcrumb.releaseMouse()
        }

        var data: DragData
        data.addFile(path)
        discard breadcrumb.startDrag(ref data, .Copy)
        return true
    }
}

impl Explorer
{
    // Moves through the history of this pane and up its folders.
    mtd addNavigationItems(menu: *MenuCtrl)
    {
        menu.addItem(ViewerCommands.Back)
        menu.addItem(ViewerCommands.Forward)
        menu.addItem(ViewerCommands.Up)
    }

    // What a header too narrow for the selector or the add button offers in the menu of the path.
    mtd addPaneMenuItems(menu: *MenuCtrl)
    {
        if not .window.workspace
        {
            return
        }

        let text  = appStrings()
        let names = [text.scene_FormTree, text.scene_FormFolder, text.scene_FormFile]
        if not .moreButton.isLocallyVisible()
        {
            menu.addSeparator()
            .addNavigationItems(menu)
            menu.addItem(ViewerCommands.PinFolder)
            if .treeMode
            {
                menu.addItem(ViewerCommands.TreeFiles)
            }
        }

        if not .paneForm.isLocallyVisible()
        {
            menu.addSeparator()
            for form, index in PaneSelector.Forms where form != .window.paneForm()
            {
                let item = menu.addItem(names[index], PaneCommands.SetKind, .window.paneFormIcon(form, .themeMetrics().menuPopup_IconSize))
                setMenuArguments!{PaneKindOptions}(item, {kind: form})
            }
        }

        if not .moreButton.isLocallyVisible() and .window.workspace.canAddPane()
        {
            menu.addSeparator()
            menu.addPopup(text.scene_PaneAdd, .window.createAddPaneMenu(), .theme().icon(.Plus, .themeMetrics().menuPopup_IconSize))
        }
    }
}

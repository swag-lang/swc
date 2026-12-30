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
    centreIcon: ThemeIcons = .File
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
        let font    = .theme().createDefaultFont(metrics.defaultFontSize)
        let gap     = Explorer.HeaderGap

        // Keep the destination visible. Only the area under the pointer gets a ground.
        painter.fillRect(.clientRect(), colors.surface.withAlphaF32(0.90))
        for index in 5
        {
            var area = .areas[index]
            area.inflate(-gap * 0.5)
            if area.isEmpty()
            {
                continue
            }

            let hot = cast(u32, .hot) == cast(u32, index)
            if hot
            {
                painter.fillRoundRect(area, corner, corner, colors.selection)
            }

            let side   = index == 2 or index == 3
            let size   = metrics.menuPopup_IconSize
            let height = side ? PaneArtSize.y : size
            if area.width < (side ? PaneArtSize.x : size) or area.height < height
            {
                continue
            }

            // The split picture also identifies its side when the translation is too wide.
            let label = .labels[index].toString()
            var width = Painter.measureString(label, font).width
            if side
            {
                let other = .labels[index == 2 ? 3 : 2].toString()
                width = Math.max(width, Painter.measureString(other, font).width)
            }

            let fits  = width + 2 * gap <= area.width and height + gap + font.height <= area.height
            let x     = Math.round(area.horzCenter())
            let y     = Math.round(area.vertCenter() - (height + (fits ? gap + font.height : 0)) * 0.5)
            if side
            {
                paintAddPaneArt(me, painter, {Math.round(x - PaneArtSize.x * 0.5), y, PaneArtSize.x, PaneArtSize.y}, index == 2)
            }
            else
            {
                let icon = .theme().icon(index == 4 ? .ChevronDown : .centreIcon, size)
                icon.paint(painter, Math.round(x - size * 0.5), y, hot ? colors.arc : colors.softText)
            }

            if fits
            {
                painter.drawStringCenter(x, y + height + gap + font.height * 0.5, label, font, hot ? colors.text : colors.softText)
            }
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
    private mtd dropCentreName(document: *ViewerWindow, path: string, folder: bool)->String
    {
        let text = appStrings()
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

        let folder = not ownPane and Directory.exists(path)
        zones.labels[1] = ownPane ? String{} : .dropCentreName(document, path, folder)
        zones.centreIcon = document.paneForm() == .Tree ? .Outline :
                           document.paneForm() == .Folder or folder ? .Folder : .File
        if ownPane
        {
            zones.areas[1] = {}
        }

        let font = zones.theme().createDefaultFont(zones.themeMetrics().defaultFontSize)
        let full = Math.max(Painter.measureString(text.drop_NewLeft, font).width, Painter.measureString(text.drop_NewRight, font).width)
        let compact = full + 3 * Explorer.HeaderGap > areas[2].width
        zones.labels[2] = String.from(compact ? text.scene_AddLeft : text.drop_NewLeft)
        zones.labels[3] = String.from(compact ? text.scene_AddRight : text.drop_NewRight)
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
            let from   = .dragSource ? scene.viewIndex(.dragSource) : Swag.U64.Max
            let source = from == Swag.U64.Max ? 0 : scene.cellOf(from) + 1
            active!.sendCommand!{PaneOpenOptions}(PaneCommands.Open, {path: String.from(path), placement: placement, source: source})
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
    // Drags `data` out of this pane. A pane opened by the drop is linked with this one.
    mtd startPaneDrag(source: *Wnd, data: *DragData)
    {
        let workspace = .workspace
        if workspace
        {
            workspace.dragSource = me
        }

        defer if workspace
        {
            workspace.dragSource = null
        }

        discard source.startDrag(data, .Copy)
    }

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
        .startPaneDrag(breadcrumb, ref data)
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

        if not .paneForm.button.isLocallyVisible()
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

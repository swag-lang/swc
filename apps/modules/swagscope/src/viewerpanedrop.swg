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

// Shows where releasing a drag puts the file, as one light picture over the panes.
//
// The picture glides from one place of a pane to another and fades from one pane to the next. The
// content stays readable under it. The edges that take a new pane only show a short mark.
struct PaneDropZones
{
    using wnd: Wnd
    hot:       PaneDropZone       // What releasing does now.
    target:    Math.Rectangle     // Where the picture goes; empty when releasing does nothing.
    pending:   PaneDropZone       // The edge the pointer has reached and not chosen yet.
    pane:      Math.Rectangle     // The hovered pane.
    offered:   [5] bool           // The edges marked at rest, indexed by zone.
    label:     String
    icon:      ThemeIcons = .File

    shown:        Math.Rectangle     // The picture on screen.
    shownAlpha:   f32
    ghost:        Math.Rectangle     // The picture that leaves the previous pane.
    ghostAlpha:   f32
    labelAlpha:   f32 = 1
    pendingAlpha: f32
}

impl PaneDropZones
{
    const EdgeMark = Math.Point{3, 40}

    func create(parent: *Wnd)->*PaneDropZones
    {
        let zones = Wnd.create!{PaneDropZones}(parent, "scope.pane.dropZones")
        zones.backgroundStyle = .Transparent
        zones.wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
        zones.hide()
        return zones
    }

    // Moves the picture to `target`, in the coordinates of the parent, from what is on screen.
    mtd aim(pane, target: Math.Rectangle, zone: PaneDropZone, label: string = "", icon = ThemeIcons.File)
    {
        let animator = ref .app().animator
        let metrics  = .themeMetrics()
        let quick    = AnimationOptions{duration: Time.Duration.fromSeconds(metrics.motion_QuickSeconds), easing: .EaseOut}
        let glide    = AnimationOptions{duration: Time.Duration.fromSeconds(metrics.motion_PageSeconds), easing: .EaseOut}
        let visible  = .isLocallyVisible()
        let leaving  = not visible and animator.isActive(me, AnimationChannel.from("Gui.Float.Opacity"))
        if not visible
        {
            .setPosition(.parent!.clientRect(), computeLayout: false)
            discard animator.fadeIn(me, glide.duration)
            .bringToFront()
        }

        let newPane   = .pane != pane
        let newTarget = .target != target
        .hot  = zone
        .icon = icon
        .pane = pane
        if .label != label
        {
            .label = String.from(label)
            if visible
            {
                discard animator.animateF32(me, AnimationChannel.from("scope.drop.label"), 0, 1, func(wnd, value) { wnd.labelAlpha = value }, glide)
            }
        }

        if not visible and not leaving
        {
            .ghostAlpha = 0
            .labelAlpha = 1
            .shown      = target
            .shownAlpha = target.isEmpty() ? 0 : 1
            .target     = target
            .invalidate()
            return
        }

        if not newTarget and not newPane
        {
            return
        }

        .target = target
        let shape   = AnimationChannel.from("scope.drop.shape")
        let opacity = AnimationChannel.from("scope.drop.opacity")
        if target.isEmpty()
        {
            discard animator.animateF32(me, opacity, .shownAlpha, 0, func(wnd, value) { wnd.shownAlpha = value }, quick)
            return
        }

        if newPane
        {
            // Another pane: nothing travels across the window.
            .ghost      = .shown
            .shown      = target
            discard animator.animateRectangle(me, shape, target, target, func(wnd, value) { wnd.shown = value }, quick)
            .ghostAlpha = .shownAlpha
            .shownAlpha = 0
            discard animator.animateF32(me, AnimationChannel.from("scope.drop.ghost"), .ghostAlpha, 0, func(wnd, value) { wnd.ghostAlpha = value }, quick)
        }
        else
        {
            // A new pane grows from the edge it stands against.
            if .shownAlpha == 0
            {
                .shown = .markRect(zone)
            }

            discard animator.animateRectangle(me, shape, .shown, target, func(wnd, value) { wnd.shown = value }, glide)
        }

        discard animator.animateF32(me, opacity, .shownAlpha, 1, func(wnd, value) { wnd.shownAlpha = value }, glide)
    }

    // Lights the mark of the edge that the pointer has reached.
    mtd setPending(edge: PaneDropZone)
    {
        if .pending == edge
        {
            return
        }

        .pending      = edge
        .pendingAlpha = 0
        .invalidate()
        if edge != .Refused
        {
            let options = AnimationOptions{duration: Time.Duration.fromSeconds(.themeMetrics().motion_PageSeconds), easing: .EaseOut}
            discard .app().animator.animateF32(me, AnimationChannel.from("scope.drop.pending"), 0, 1, func(wnd, value) { wnd.pendingAlpha = value }, options)
        }
    }

    // The short mark of an edge of the pane.
    mtd const markRect(edge: PaneDropZone)->Math.Rectangle
    {
        let rect  = .pane
        let inset = 9.0
        let mark  = EdgeMark
        switch edge
        {
        case .Left:  return {rect.x + inset, Math.round(rect.vertCenter() - mark.y * 0.5), mark.x, mark.y}
        case .Right: return {rect.right() - inset - mark.x, Math.round(rect.vertCenter() - mark.y * 0.5), mark.x, mark.y}
        case .Below: return {Math.round(rect.horzCenter() - mark.y * 0.5), rect.bottom() - inset - mark.x, mark.y, mark.x}
        default:     return {}
        }
    }

    mtd leave()
    {
        discard .app().animator.leave(me)
    }

    private mtd paintPlace(painter: *Painter, bounds: Math.Rectangle, alpha: f32)
    {
        var area = bounds
        area.inflate(-Math.min(Explorer.HeaderGap * 0.5, Math.min(area.width, area.height) * 0.25))
        if alpha <= 0 or area.isEmpty()
        {
            return
        }

        let colors = .themeColors()
        let corner = .themeMetrics().corner_Control
        painter.fillRoundRect(area, corner, corner, colors.arc.withAlphaF32(0.14 * alpha))
        var pen = Pen.createSolid(colors.arc.withAlphaF32(0.45 * alpha), painter.hairline(1))
        pen.borderPos = .Inside
        painter.drawRoundRect(area, corner, corner, pen)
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
        let gap     = Explorer.HeaderGap

        .paintPlace(painter, .ghost, .ghostAlpha)
        .paintPlace(painter, .shown, .shownAlpha)

        // The marks say that an edge takes a pane, without asking for the eye.
        for edge in [PaneDropZone.Left, .Right, .Below]
        {
            let mark = .markRect(edge)
            if .offered[cast(u32, edge)] and .hot == .Centre
            {
                painter.fillRoundRect(mark, 1.5, 1.5, colors.faintText)
            }

            if .pending == edge and .pendingAlpha > 0
            {
                painter.fillRoundRect(mark, 1.5, 1.5, colors.arc.withAlphaF32(.pendingAlpha))
            }
        }

        let alpha = .shownAlpha * .labelAlpha
        if .label.isEmpty() or alpha <= 0
        {
            return
        }

        // The words keep a ground of their own, so the content never has to be hidden.
        let font   = .theme().createDefaultFont(metrics.defaultFontSize)
        let size   = metrics.menuPopup_IconSize
        let height = Explorer.ControlSize
        let room   = .target.width - 2 * gap
        let words  = Math.ceil(Painter.measureString(.label.toString(), font).width)
        let full   = size + 3 * gap + words
        let fits   = full <= room
        let width  = fits ? full : size + 2 * gap
        if width > room or height > .shown.height
        {
            return
        }

        let x    = Math.round(.shown.horzCenter() - width * 0.5)
        let y    = Math.round(.shown.vertCenter() - height * 0.5)
        let chip = Math.Rectangle{x, y, width, height}
        painter.fillRoundRect(chip, corner, corner, colors.menuPopup_Bk.withAlphaF32(alpha))
        var line = Pen.createSolid(colors.menuPopup_Border.withAlphaF32(alpha * cast(f32, colors.menuPopup_Border.a) / 255), painter.hairline(1))
        line.borderPos = .Inside
        painter.drawRoundRect(chip, corner, corner, line)
        .theme().icon(.icon, size).paint(painter, x + gap, Math.round(chip.vertCenter() - size * 0.5), colors.arc.withAlphaF32(alpha))
        if fits
        {
            painter.drawStringCenter(x + size + 2 * gap + words * 0.5, chip.vertCenter(), .label.toString(), font, colors.text.withAlphaF32(alpha))
        }
    }
}

// Decides when an edge of a pane takes the drop.
//
// An edge is chosen by stopping on it. A drag that only crosses it, or that starts on it, changes
// nothing.
struct PaneDropEdge
{
    starting: bool                         // The drag has not reported its first position yet.
    left:     PaneDropZone                 // The edge the drag started on, until the pointer leaves it.
    zone:     PaneDropZone                 // The edge under the pointer.
    view:     u64 = Swag.U64.Max
    chosen:   bool
    anchor:   Math.Point                   // Where the pointer began to slow down.
    point:    Math.Point
    path:     String
    ownPane:  bool
    timer:    maybe *Timer
}

impl ViewerWorkspace
{
    const DropEdgeRest: Time.Duration = 220_ms     // How long the pointer rests on an edge to choose it.
    const DropEdgeSlack = 12.0       // How far a resting pointer may still move.
    const DropEdgeHold  = 28.0       // How far past a chosen edge the pointer goes before it is given up.

    // The zones of `rect`. A narrow or low pane only takes what is dropped onto it.
    private mtd dropZonesFor(rect: Math.Rectangle, edges, below: bool)->[5] Math.Rectangle
    {
        var areas: [5] Math.Rectangle
        var centre = rect
        if edges and rect.width >= 360
        {
            let side = Math.round(Math.clamp(rect.width * 0.18, 64, 140))
            areas[2]     = {rect.x, rect.y, side, rect.height}
            areas[3]     = {rect.right() - side, rect.y, side, rect.height}
            centre.x     += side
            centre.width -= 2 * side
        }

        if below and rect.height >= 320
        {
            let low = Math.round(Math.clamp(rect.height * 0.18, 56, 120))
            areas[4]      = {centre.x, rect.bottom() - low, centre.width, low}
            centre.height -= low
        }

        areas[1] = centre
        return areas
    }

    // The half of `rect` that a new pane takes.
    private mtd dropPlace(rect: Math.Rectangle, zone: PaneDropZone)->Math.Rectangle
    {
        let width  = Math.round(rect.width * 0.5)
        let height = Math.round(rect.height * 0.5)
        switch zone
        {
        case .Refused: return {}
        case .Centre:  return rect
        case .Left:    return {rect.x, rect.y, width, rect.height}
        case .Right:   return {rect.right() - width, rect.y, width, rect.height}
        case .Below:   return {rect.x, rect.bottom() - height, rect.width, height}
        }
    }

    mtd forgetDropEdge()
    {
        .stopTimer(ref .dropEdge.timer)
        .dropEdge.zone   = .Refused
        .dropEdge.view   = Swag.U64.Max
        .dropEdge.chosen = false
    }

    // Reports whether the pointer is on an edge it has not chosen yet.
    mtd const isDropEdgePending()->bool => .dropEdge.zone != .Refused and not .dropEdge.chosen

    // Follows the pointer over the edges of view `view` and returns the edge it has chosen.
    private mtd followDropEdge(view: u64, areas: [5] Math.Rectangle, zone: PaneDropZone, point: Math.Point, ownPane: bool)->PaneDropZone
    {
        let edge = ref .dropEdge
        var next = zone == .Centre ? PaneDropZone.Refused : zone
        if edge.starting
        {
            edge.starting = false
            edge.left     = ownPane ? next : .Refused
        }

        if edge.left != .Refused
        {
            if ownPane and next == edge.left
            {
                .forgetDropEdge()
                return .Refused
            }

            edge.left = .Refused
        }

        // A chosen edge holds a little past its limit, so a hand that shakes does not flicker.
        if edge.chosen and edge.view == view and next == .Refused
        {
            var held = areas[cast(u32, edge.zone)]
            held.inflate(DropEdgeHold)
            if held.contains(point)
            {
                next = edge.zone
            }
        }

        if next == .Refused
        {
            .forgetDropEdge()
            return .Refused
        }

        if edge.view != view or edge.zone != next
        {
            .forgetDropEdge()
            edge.view   = view
            edge.zone   = next
            edge.anchor = point
            edge.timer  = .addTimer(DropEdgeRest)
        }
        else if not edge.chosen and (Math.abs(point.x - edge.anchor.x) > DropEdgeSlack or Math.abs(point.y - edge.anchor.y) > DropEdgeSlack)
        {
            edge.anchor = point
            .stopTimer(ref edge.timer)
            edge.timer = .addTimer(DropEdgeRest)
        }

        return edge.chosen ? next : .Refused
    }

    // Chooses the edge the pointer has rested on.
    mtd chooseDropEdge()
    {
        let edge = ref .dropEdge
        .stopTimer(ref edge.timer)
        let scene = .scene()
        if not scene or edge.view >= scene.views.count or edge.zone == .Refused
        {
            return
        }

        edge.chosen = true
        let path = edge.path
        discard .hoverDropZones(edge.view, path.toString(), edge.point, edge.ownPane)
    }

    // The layer that shows where a drop goes.
    mtd dropLayer()->*PaneDropZones
    {
        if not .dropZones
        {
            .dropZones = PaneDropZones.create(me)
        }

        return .dropZones
    }

    // Shows that `cell`, an empty place or a pane that takes the whole file, receives the drop.
    mtd aimDropCell(cell: Math.Rectangle)
    {
        .forgetDropEdge()
        let zones = .dropLayer()
        zones.offered = [false, false, false, false, false]
        zones.setPending(.Refused)
        zones.aim(cell, cell, .Centre)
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

    // Shows where a release over view `view` puts the file and returns that zone. The result is
    // `Refused` where a release does nothing, which includes an edge of its own pane that the
    // pointer has not chosen yet.
    mtd hoverDropZones(view: u64, path: string, point: Math.Point, ownPane: bool)->PaneDropZone
    {
        let scene    = unwrap .scene()
        let document = unwrap scene.views[view].document
        let rect     = .dropRect(scene, view)
        let edges    = .canAddPane() and not .comparisonVisible()
        let areas    = .dropZonesFor(rect, edges, edges and scene.views.count == 1)

        var under = PaneDropZone.Refused
        for index in 5 where not areas[index].isEmpty() and areas[index].contains(point)
        {
            const Zones = [PaneDropZone.Refused, .Centre, .Left, .Right, .Below]
            under = Zones[index]
            break
        }

        if under == .Refused
        {
            return .Refused
        }

        .dropEdge.point   = point
        .dropEdge.ownPane = ownPane
        if .dropEdge.path != path
        {
            .dropEdge.path = String.from(path)
        }

        // Until an edge is chosen, the pane takes the file whole. A pane never takes back onto
        // itself what was dragged out of it.
        var zone = .followDropEdge(view, areas, under, point, ownPane)
        if zone == .Refused and not ownPane
        {
            zone = .Centre
        }

        let pending = .isDropEdgePending()
        if zone == .Refused and not pending
        {
            return .Refused
        }

        let zones = .dropLayer()
        let text  = appStrings()
        var label: String
        var icon  = ThemeIcons.Plus
        switch zone
        {
        case .Refused: break
        case .Centre:
            let folder = Directory.exists(path)
            label = .dropCentreName(document, path, folder)
            icon  = document.paneForm() == .Tree ? .Outline : document.paneForm() == .Folder or folder ? .Folder : .File
        case .Left:    label = String.from(text.drop_NewLeft)
        case .Right:   label = String.from(text.drop_NewRight)
        case .Below:   label = String.from(text.drop_NewBelow)
        }

        for index in 5
        {
            zones.offered[index] = index >= 2 and not ownPane and not areas[index].isEmpty()
        }

        zones.aim(rect, .dropPlace(rect, zone), zone, label.toString(), icon)
        zones.setPending(pending ? .dropEdge.zone : .Refused)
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
            workspace.dragSource        = me
            workspace.dropEdge.starting = true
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

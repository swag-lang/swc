#global internal

using Core, Gui, Pixel

struct SavedSceneView
{
    cellPlusOne: u64
    path:        String
    reading:     ViewerReadingState
    readState:   bool
    offset:      f64
    playMode:    Viewer.PlayMode
    explorer:    ExplorerFolderState
    history:     NavigationHistory
    location:    LocationViewRequest
    places:      bool
    tree:        bool     // Older sessions used the same flag for the left pane and tree mode.
    leftPane:    bool
    treeMode:    bool
    openFolders: Array!{String}     // Open branches of the tree.
    treeFiles:   TreeFilesChoice
    card:        String     // Folder whose card the pane shows.
    follows:     u64        // One more than the index of the followed view, or zero.
}

struct SavedScene
{
    views:        Array!{SavedSceneView}
    layout:       SceneLayout
    active:       u64
    recent:       u64
    split:        f32 = 0.5
    columnCuts:   SceneTrackCuts
    rowCuts:      SceneTrackCuts
    manual:       bool
    maximized:    bool
    compared:     bool
    linked:       bool
    links:        SceneLinks
    savedEndMode: bool
    savedLinks:   bool     // Whether the links of the panes were written, even when there are none.
    comparison:   SceneComparisonState
}

impl SavedScene
{
    mtd const supportsExplorerPair()->bool
    {
        if not .linked or not .links.explorer or .compared
        {
            return false
        }

        if .layout == .Columns3 and .views.count == 3
        {
            for view in .views where view.leftPane or view.tree
            {
                return true
            }
        }

        return .layout == .SideBySide and .views.count <= 2
    }

    // Older sessions only recorded paths. The startup scan identifies the Explorer's directory.
    mtd const explorerPaneIndex(scan: *const ViewerPrivacyScan)->u64
    {
        if not .supportsExplorerPair()
        {
            return Swag.U64.Max
        }

        var explorer = Swag.U64.Max
        for ref view, index in .views where not view.leftPane and
                                            not view.tree and
                                            (view.places or not view.explorer.path.isEmpty() or scan.isDirectory(view.path))
        {
            if explorer != Swag.U64.Max
            {
                return Swag.U64.Max
            }

            explorer = index
        }

        return explorer
    }
}

impl ViewerWorkspace
{
    mtd storeComparisonState()
    {
        let scene = .scene()
        if scene and scene == .comparisonScene and .comparison
        {
            scene.comparisonState = .comparison.state
        }
    }

    mtd serializeScenes(serializer: *Serialization.Serializer, handoff = false)
    {
        if serializer.isReading()
        {
            catch serializer.serialize("Scope.Scenes", ref .restored)
            catch serializer.serialize("Scope.ActiveScene", ref .restoredTab)
            return
        }

        .storeComparisonState()
        var saved:    Array!{SavedScene}
        var selected: u64
        for sceneValue, index in .scenes
        {
            let scene    = unwrap sceneValue
            let explorer = scene.explorerPaneIndex()
            if explorer != Swag.U64.Max
            {
                let folder = ref scene.views[explorer]
                let owner  = folder.document orelse .primary
                if not folder.sessionShowsPlaces() and not owner.privacy.mayRemember(folder.explorerFolder())
                {
                    continue
                }
            }

            var record: SavedScene
            record.layout       = scene.layout
            record.recent       = scene.recent
            record.split        = scene.split
            record.columnCuts   = scene.columnCuts
            record.rowCuts      = scene.rowCuts
            record.manual       = scene.manual
            record.maximized    = scene.maximized
            record.compared     = scene.compared
            record.linked       = scene.linked
            record.links        = scene.links
            record.savedEndMode = true
            record.savedLinks   = true
            record.links.leader = Swag.U64.Max
            record.links.solo   = Swag.U64.Max
            record.comparison   = scene.comparisonState
            var savedFrom: Array!{u64}     // The view each saved one came from.
            for ref view, viewIndex in scene.views
            {
                defer if savedFrom.count < record.views.count
                {
                    savedFrom.add(viewIndex)
                }

                let owner  = view.document orelse .primary
                let places = view.sessionShowsPlaces()
                if not places and
                   (handoff or explorer == Swag.U64.Max or view.leftPane) and
                   not owner.privacy.mayRemember(view.path)
                {
                    if handoff
                    {
                        record.views.add({cellPlusOne: scene.cellOf(viewIndex) + 1})
                    }

                    continue
                }

                if viewIndex == scene.active
                {
                    record.active = record.views.count
                }

                if viewIndex == scene.links.leader
                {
                    record.links.leader = record.views.count
                }

                if viewIndex == scene.links.solo
                {
                    record.links.solo = record.views.count
                }

                let cell = scene.cellOf(viewIndex) + 1
                .captureView(view)
                var history: NavigationHistory
                if handoff
                {
                    history = restartNavigationHistory(ref view.explorerHistory, ref owner.privacy)
                }

                if places
                {
                    record.views.add({places: true, leftPane: view.leftPane, treeMode: view.treeMode, treeFiles: view.treeFiles,
                                      openFolders: rememberedFolders(view, ref owner.privacy),
                                      cellPlusOne: cell, history: #move history})
                }
                else if viewIndex == explorer or ((view.leftPane or view.treeMode) and not view.explorerState.path.isEmpty())
                {
                    var state = view.explorerState
                    if not state.selected.isEmpty() and not owner.privacy.mayRemember(state.selected)
                    {
                        state.selected.clear()
                    }

                    record.views.add({path: view.path, explorer: #move state, leftPane: view.leftPane, treeMode: view.treeMode, treeFiles: view.treeFiles,
                                      openFolders: rememberedFolders(view, ref owner.privacy),
                                      cellPlusOne: cell, history: #move history})
                }
                else if handoff and not view.card.isEmpty() and owner.privacy.mayRemember(view.card)
                {
                    record.views.add({cellPlusOne: cell, card: view.card})
                }
                else if handoff and not view.location.key.isEmpty()
                {
                    var permitted = true
                    for path in view.location.paths where not owner.privacy.mayRemember(deref path)
                    {
                        permitted = false
                        break
                    }

                    record.views.add({cellPlusOne: cell, location: permitted ? view.location : LocationViewRequest{}})
                }
                else if handoff or explorer == Swag.U64.Max
                {
                    record.views.add({path: view.path, reading: view.reading, readState: view.readState, offset: view.offset, playMode: view.playMode, cellPlusOne: cell})
                }
                else
                {
                    // The linked reader is empty after a restart. Its cell stays in the layout.
                    record.views.add({cellPlusOne: cell})
                }
            }

            // Links are written as indices of the saved views; one to a view left out is dropped.
            for ref view, index in record.views
            {
                let source = scene.sourceOf(savedFrom[index])
                for from, saved in savedFrom where from == source
                {
                    view.follows = saved + 1
                }
            }

            if record.views.isEmpty() and (not scene.manual or not scene.views.isEmpty())
            {
                continue
            }

            if record.views.count != scene.views.count
            {
                for ref view in record.views
                {
                    view.cellPlusOne = 0
                }
            }

            if index == .active
            {
                selected = saved.count
            }

            saved.add(#move record)
        }

        catch serializer.serialize("Scope.Scenes", ref saved)
        catch serializer.serialize("Scope.ActiveScene", ref selected)
    }

    // Resolving an alias can block inside the filesystem. A share is not asked anything, so that
    // the tabs of a reader whose drive is off come back at once: only sessions written before a
    // tab kept its folder need to know what a path is.
    mtd scanSavedScenes()
        where ends .restoreScan
    {
        for ref record in .restored
        {
            .activation = Math.max(.activation, record.recent)
            for ref view in record.views where not view.places
            {
                .restoreScan.addPath(view.path,
                                     checkFolder: record.supportsExplorerPair() and
                                                  view.explorer.path.isEmpty() and
                                                  not .indexRestartSession.active and
                                                  not Directory.isRemote(view.path))
                for path in view.location.paths
                {
                    .restoreScan.addPath(deref path)
                }
            }
        }

        .restoreScan.start(me)
    }

    mtd finishSceneRestore(resume = true)
    {
        if not .restoreScan.started
        {
            return
        }

        .restoreScan.wait()
        for ref source in .restoreScan.sources
        {
            .primary.privacy.track(source.path, source.policy)
        }

        defer .restoreScan.sources.clear()
        .restoreScenes(resume)
    }

    mtd restoreScenes(resume = true)
    {
        // Keep any view the reader has opened since the first frame selected.
        let liveCount = .scenes.count
        var restoredCount: u64
        defer .restored.clear()
        for ref record in .restored
        {
            if .scenes.count >= MaxScenes
            {
                break
            }

            var scene: ViewerScene
            if cast(u32, record.layout) <= cast(u32, SceneLayout.Columns3)
            {
                scene.layout = record.layout
            }

            scene.split      = Math.clamp(record.split, 0.18, 0.82)
            scene.columnCuts = record.columnCuts
            scene.rowCuts    = record.rowCuts
            scene.columnCuts.validate()
            scene.rowCuts.validate()
            let explorer = record.explorerPaneIndex(ref .restoreScan)
            if explorer != Swag.U64.Max and
               not record.views[explorer].places and
               not .primary.privacy.mayRemember(record.views[explorer].path)
            {
                continue
            }

            var restoredFrom: Array!{u64}     // The saved view each restored one came from.
            var savedFollows: Array!{u64}
            for ref view, index in record.views
            {
                savedFollows.add(view.follows)
                if scene.views.count >= MaxViews
                {
                    break
                }

                defer if restoredFrom.count < scene.views.count
                {
                    restoredFrom.add(index)
                }

                if view.places
                {
                    let restored = scene.views.emplaceInitAddress()
                    restored.cellPlusOne = view.cellPlusOne
                    restored.leftPane    = view.leftPane or view.tree
                    restored.treeMode    = view.treeMode or view.tree
                    restored.openFolders = #move view.openFolders
                    restored.treeFiles   = view.treeFiles
                    if .indexRestartSession.active
                    {
                        restored.explorerHistory = restartNavigationHistory(ref view.history, ref .primary.privacy)
                    }

                    if restored.explorerHistory.entries.isEmpty()
                    {
                        restored.explorerHistory.push("")
                    }
                }
                else if index == explorer or not view.explorer.path.isEmpty()
                {
                    if not .primary.privacy.mayRemember(view.path)
                    {
                        continue
                    }

                    var state = #move view.explorer
                    if state.path.isEmpty()
                    {
                        let savedFolder = .primary.privacy.folderView(view.path, "")
                        state = savedFolder ? deref savedFolder : ExplorerFolderState{path: view.path}
                    }

                    let history = .indexRestartSession.active ? restartNavigationHistory(ref view.history, ref .primary.privacy) : NavigationHistory{}
                    scene.views.add({path: #move view.path, explorerState: #move state, leftPane: view.leftPane,
                                     treeMode: view.treeMode, openFolders: #move view.openFolders,
                                     treeFiles: view.treeFiles, cellPlusOne: view.cellPlusOne, explorerHistory: history})
                }
                else if .indexRestartSession.active and
                        not view.card.isEmpty() and
                        .primary.privacy.mayRemember(view.card)
                {
                    scene.views.add({cellPlusOne: view.cellPlusOne, card: #move view.card})
                }
                else if .indexRestartSession.active and not view.location.key.isEmpty()
                {
                    var permitted = true
                    for path in view.location.paths where not .primary.privacy.mayRemember(deref path)
                    {
                        permitted = false
                        break
                    }

                    scene.views.add({cellPlusOne: view.cellPlusOne, location: permitted ? #move view.location : LocationViewRequest{}})
                }
                else if explorer != Swag.U64.Max and not .indexRestartSession.active
                {
                    scene.views.add({cellPlusOne: view.cellPlusOne})
                }
                else if not view.path.isEmpty() and .primary.privacy.mayRemember(view.path)
                {
                    scene.views.add({path: #move view.path, reading: #move view.reading, readState: view.readState, offset: view.offset, playMode: view.playMode, cellPlusOne: view.cellPlusOne})
                }
                else if .indexRestartSession.active or (view.path.isEmpty() and view.follows)
                {
                    scene.views.add({cellPlusOne: view.cellPlusOne})
                }
            }

            for saved, index in restoredFrom where savedFollows[saved]
            {
                for from, source in restoredFrom where from + 1 == savedFollows[saved]
                {
                    discard scene.follow(index, source)
                }
            }

            if scene.views.isEmpty() and (not record.manual or not record.views.isEmpty())
            {
                continue
            }

            scene.manual = record.manual
            for _, index in scene.views where scene.cellOf(index) >= scene.cellCount() or scene.viewInCell(scene.cellOf(index)) != index
            {
                scene.packCells()
                break
            }

            if explorer != Swag.U64.Max and not .indexRestartSession.active
            {
                scene.active = explorer
            }
            else if not scene.views.isEmpty()
            {
                scene.active = Math.min(record.active, scene.views.count - 1)
            }

            scene.maximized = explorer == Swag.U64.Max and record.maximized and scene.views.count > 1
            if scene.layout == .Single and scene.views.count > 1
            {
                scene.layout    = .Auto
                scene.maximized = true
            }

            scene.recent   = record.recent
            scene.compared = record.compared and scene.views.count == 2
            scene.linked   = record.linked and (scene.views.count > 1 or record.links.explorer and scene.cellCount() > 1)
            scene.links    = record.links

            // Sessions written before panes named their source linked neighbouring cells.
            if scene.linked and scene.links.explorer and not record.savedLinks and not scene.hasLinks()
            {
                scene.deriveFollows()
            }

            // Older sessions stored Stop with Shortest as their default.
            if not record.savedEndMode and scene.links.end == .Shortest
            {
                scene.links.end = .Independent
            }

            scene.comparisonState = record.comparison
            .activation           = Math.max(.activation, scene.recent)
            deref .scenes.insertNew(restoredCount) = #move scene
            restoredCount         += 1
        }

        if not restoredCount
        {
            return
        }

        if liveCount
        {
            .active += restoredCount
            for ref index in .switchOrder
            {
                deref index += restoredCount
            }

            return
        }

        .active = Math.min(.restoredTab, restoredCount - 1)
        if resume
        {
            .resumeScene(false)
        }
    }
}

// Returns the open branches of `view` that may be written. Asking `mayRemember` could wait for a
// drive that does not answer; each branch was already asked about by the worker that listed it,
// and one still to restore was allowed when it was written.
private func rememberedFolders(view: *const SceneView, privacy: *ViewerPrivacy)->Array!{String}
{
    var result: #returntype
    discard privacy.refresh()
    for path in view.openFolders
    {
        var permitted = true
        var folder    = path.toString()
        while folder.count and permitted
        {
            permitted = not privacy.hiddenRecentPath(folder)
            folder    = Path.directoryName(folder) orelse ""
        }

        if permitted
        {
            result.add(deref path)
        }
    }

    return result
}

private func restartNavigationHistory(history: *const NavigationHistory, privacy: *ViewerPrivacy)->NavigationHistory
{
    if history.index >= history.entries.count
    {
        return {}
    }

    for path in history.entries where path.count and not privacy.mayRemember(deref path)
    {
        return {}
    }

    return deref history
}

struct SceneSwitcherList
{
    using wnd:      Wnd
    late workspace: *ViewerWorkspace
}

impl IWnd for SceneSwitcherList
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let workspace = .workspace
        let painter   = evt.paintContext.painter
        let area      = .clientRect()
        let colors    = .themeColors()
        let heading   = .theme().createDefaultFont(11)
        let title     = .theme().createDefaultFont(14)
        let detail    = .theme().createDefaultFont(12)
        let text      = appStrings()
        painter.drawString(14, 8, Format.toString(text.scene_Scenes, workspace.scenes.count), heading, colors.faintText)
        let visible = .rows()
        let offset  = .firstRow()
        for slot in visible
        {
            let row   = slot + offset
            let index = workspace.switchOrder[row]
            let scene = unwrap workspace.scenes[index]
            let rect  = Math.Rectangle{0, 28 + cast(f32, slot) * 56, area.width, 54}
            if row == workspace.switchCursor
            {
                painter.fillRoundRect(rect, 8, 8, colors.selection)
            }

            let preview = Math.Rectangle{12, rect.y + 7, 64, 40}
            painter.fillRoundRect(preview, 5, 5, colors.raised)
            let size = scene.dimensions()
            if scene.preview.isValid()
            {
                painter.drawTexture(preview, scene.preview)
            }
            else if scene.views.count == 1
            {
                let icon = .theme().fileGlyph(scene.views[0].path, false, 24)
                icon.paint(painter, preview.horzCenter() - 12, preview.vertCenter() - 12, colors.softText)
            }
            else
            {
                let cols   = cast(u64, size.x)
                let width  = preview.width / size.x
                let height = preview.height / size.y
                for view, index in scene.views
                {
                    let cell = scene.cellOf(index)
                    let x    = preview.x + cast(f32, cell % cols) * width
                    let y    = preview.y + cast(f32, cell / cols) * height
                    if y + height <= preview.bottom()
                    {
                        let glyph = .theme().fileGlyph(view.path, false)
                        painter.fillRect(x + 1, y + 1, width - 2, height - 2, glyph.color.withAlphaF32(0.23))
                    }
                }
            }

            let name = workspace.sceneName(scene)
            painter.drawString(90, rect.y + 10, Painter.elideString(name, title, rect.width - 104, .deviceScale()), title, colors.text)
            let description = scene.views.count == 1 ? Path.lowercaseExtension(scene.views[0].path) :
                              String.from(sceneLayoutTitle(scene.layout))
            let caption = index == workspace.active ? Format.toString("% · %", description, text.scene_Current) : description
            painter.drawString(90, rect.y + 28, Painter.elideString(caption, detail, rect.width - 104, .deviceScale()), detail, colors.faintText)
        }

        painter.fillRect(0, area.height - 35, area.width, 1, colors.line)
        let hints: [3] HintLineItem = [
            {Input.formatKeyShortcut(.Control, .Tab),   text.scene_SwitchNext},
            {Input.formatKeyShortcut(.CtrlShift, .Tab), text.scene_SwitchPrevious},
            {"",                                        text.scene_SwitchOpen}]
        HintLabel.paint(me, painter, {12, area.height - 34, area.width - 24, 34}, hints)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let point = .surfaceToLocal(evt.surfacePos)
        let row   = cast(u64, Math.max(point.y - 28, 0) / 56)
        if evt.kind == .Pressed and evt.button == .Left and point.y >= 28 and row < .rows()
        {
            .workspace.switchCursor = .firstRow() + row
            .workspace.closeSwitcher(choose: true)
            return
        }

        evt.accepted = evt.kind == .Accept
    }
}

impl SceneSwitcherList
{
    mtd rows()->u64 => Math.min(.workspace.switchOrder.count, cast(u64, Math.max(.clientRect().height - 63, 0) / 56))

    mtd firstRow()->u64
    {
        let rows   = .rows()
        let cursor = .workspace.switchCursor
        return cursor < rows ? 0 : cursor - rows + 1
    }
}

impl ViewerWorkspace
{
    mtd captureScenePreview()
    {
        let scene   = .scene()
        let surface = .surface
        if not scene or
           scene.recent != .paintedScene or
           not surface or
           not surface.rt.colorBuffer.isValid() or
           .switcher or
           .activeDocument().lens.isOpen() or
           not .activeDocument().recentKey.isEmpty()
        {
            return
        }

        let rect   = .surfaceRect()
        let scale  = .deviceScale()
        let room   = surface.rt.colorBuffer
        let inset  = .gridBody().y
        let x      = Math.clamp(cast(s32, rect.x * scale), 0, room.width - 1)
        let y      = Math.clamp(cast(s32, (rect.y + inset) * scale), 0, room.height - 1)
        let width  = Math.min(cast(s32, rect.width * scale), room.width - x)
        let height = Math.min(cast(s32, (rect.height - inset) * scale), room.height - y)
        if width < 64 or height < 40
        {
            return
        }

        let cropWidth  = Math.min(width, height * 64 / 40)
        let cropHeight = Math.min(height, width * 40 / 64)
        let renderer   = .app().renderer
        var image      = surface.captureFrame(x + (width - cropWidth) / 2, y + (height - cropHeight) / 2, cropWidth, cropHeight)
        if image.pixels.isEmpty()
        {
            return
        }

        image.resize(64, 40, .Bilinear)
        renderer.removeTexture(ref scene.preview)
        scene.preview = renderer.addImage(image)
    }

    mtd cycleSwitcher(backward: bool)
    {
        if .scenes.count < 2
        {
            return
        }

        if not .switcher
        {
            .captureScenePreview()
            .switchOrder.clear()
            for index in .scenes.count
            {
                .switchOrder.add(index)
            }

            let workspace = me
            .switchOrder.sort(func|workspace|(first, second)->s32
            {
                let a = workspace.scenes[first]!.recent
                let b = workspace.scenes[second]!.recent
                return a == b ? 0 : (a > b ? -1 : 1)
            })
            .switchCursor = 0

            let area     = .clientRect()
            let width    = Math.min(460, area.width - 32)
            let rows     = Math.min(.switchOrder.count, cast(u64, Math.max(area.height - 150, 112.0) / 56))
            let height   = 79 + cast(f32, rows) * 56
            let backdrop = Wnd.create!{Wnd}(me, area, "scope.scene.switcher.backdrop")
            backdrop.backgroundStyle = .Transparent
            backdrop.hookOnEvent     = func|workspace|(wnd, evt)
            {
                if evt is MouseEvent as mouse where mouse.target == wnd
                {
                    if mouse.kind == .Pressed
                    {
                        workspace.closeSwitcher(choose: false)
                    }

                    mouse.accepted = mouse.kind == .Accept or mouse.kind == .Pressed
                    return mouse.accepted
                }

                return false
            }

            backdrop.wndFlags.add(.TopMost)
            backdrop.bringToFront()
            .switchBackdrop = backdrop
            .switcher       = FloatingPanel.create(backdrop,
                                                   {area.horzCenter() - width / 2, Math.max(.stripInset() + 8, area.height * 0.19), width, height},
                                                   "scope.scene.switcher")
            let metrics = .themeMetrics()
            backdrop.backdrop = {algorithm: .Gaussian, radius: metrics.lens_BlurRadius * 3,
                                 saturation: metrics.lens_Saturation,
                                 tint: .themeColors().floating_Shadow.withAlphaF32(metrics.lens_TintOpacity)}
            let list = Wnd.create!{SceneSwitcherList}(.switcher)
            list.workspace       = me
            list.backgroundStyle = .Transparent
            list.dockStyle       = .Center
            .switcher.applyLayout()
            discard .app().animator.arrive(.switcher)
        }

        let count = .switchOrder.count
        .switchCursor = backward ? (.switchCursor + count - 1) % count : (.switchCursor + 1) % count
        .switcher.invalidate()
    }

    mtd closeSwitcher(choose: bool)
    {
        if not .switcher
        {
            return
        }

        let index = .switchOrder[.switchCursor]
        .switchBackdrop?.destroy()
        .switchBackdrop = null
        .switcher       = null
        if choose
        {
            .selectScene(index, capturePreview: false)
        }
    }
}

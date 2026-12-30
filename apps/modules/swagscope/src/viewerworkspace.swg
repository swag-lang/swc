#global internal

using Core, Gui, Pixel

enum SceneLayout
{
    Single
    SideBySide
    Stacked
    Grid2
    Grid3
    Grid4
    Auto
    Columns3     // Appended last: the stored value of every earlier layout stays valid.
}

struct SceneView
{
    path:            String
    document:        maybe *ViewerWindow
    reading:         ViewerReadingState
    linkHistory:     Viewer.History!{LinkVisit}
    readState:       bool
    explorerState:   ExplorerFolderState
    explorerHistory: NavigationHistory
    explorerArchive: bool
    leftPane:        bool
    treeMode:        bool
    openFolders:     Array!{String}      // Open branches of the tree while its document is away.
    treeFiles:       TreeFilesChoice     // Whether the reader chose to list the files of the tree.
    card:            String              // Folder whose card a pane reading files shows.
    location:        LocationViewRequest
    exploredFolder:  String     // Open Explorer folder retained while this tab is suspended.
    playMode:        Viewer.PlayMode
    offset:          f64
    behind:          bool
    cellPlusOne:     u64     // Zero follows document order. A file placed in a hole keeps its chosen cell.
    paneId:          u64     // Given when another pane first refers to this one; zero until then.
    follows:         u64     // Identity of the pane whose choices this one shows, or zero.
}

impl SceneView
{
    mtd const showsPlaces()->bool
    {
        if .document
        {
            return .document.isExploring() and .document.explorer!.showingPlaces()
        }

        return explorerHistoryShowsPlaces(ref .explorerHistory)
    }

    // Tells whether the pane browses places rather than reading a file, loaded or not.
    mtd const isBrowsing()->bool
    {
        if .document
        {
            return .document.isExploring()
        }

        return .treeMode or not .explorerState.path.isEmpty() or not .explorerHistory.entries.isEmpty()
    }

    mtd const showsTree()->bool
    {
        if .document
        {
            return .document.isExploring() and .document.explorer!.treeMode
        }

        return .treeMode
    }

    mtd const sessionExplorer()->maybe *Explorer
    {
        let document = .document
        if not document or not document.explorerActive or document.explorerTransition
        {
            return null
        }

        let explorer = document.explorer

        // The application saves the session after the window tree begins closing.
        return explorer and (explorer.isLocallyVisible() or document.isLocationViewer() or explorer.isPendingDestroy and document.currentFile.isEmpty()) ? explorer : null
    }

    mtd const sessionShowsPlaces()->bool
    {
        if .document
        {
            let explorer = .sessionExplorer()
            return explorer != null and explorerHistoryShowsPlaces(ref explorer.history)
        }

        return .showsPlaces()
    }

    mtd const explorerFolder()->string
    {
        if .document
        {
            if let explorer = .sessionExplorer() where not .document.linkedFileSource
            {
                return explorer.requested
            }

            return ""
        }

        return .explorerArchive ? "" : .explorerState.path.toString()
    }
}

// Fractional cuts for each square grid, with zero entries denoting equal tracks.
struct SceneTrackCuts
{
    cuts: [3][3] f32
}

impl SceneTrackCuts
{
    mtd const fraction(track, count: u64)->f32
    {
        if track == 0
        {
            return 0
        }

        if track == count
        {
            return 1
        }

        let cut = .cuts[count - 2][track - 1]
        return cut == 0 ? cast(f32, track) / cast(f32, count) : cut
    }

    mtd resize(track, count: u64, fraction: f32)
    {
        let minimum = 0.5 / cast(f32, count)
        let lower   = .fraction(track - 1, count) + minimum
        let upper   = .fraction(track + 1, count) - minimum
        .cuts[count - 2][track - 1] = Math.clamp(fraction, lower, Math.max(lower, upper))
    }

    mtd clear(count: u64)
    {
        if count >= 2
        {
            .cuts[count - 2] = [0_f32, 0, 0]
        }
    }

    mtd validate()
    {
        for count in 2 to 4
        {
            var previous: f32
            for track in 1 to count
            {
                let next = .fraction(track, count)
                if next < previous + 0.49 / cast(f32, count) or next > 1
                {
                    .clear(count)
                    break
                }

                previous = next
            }
        }
    }
}

struct ViewerScene
{
    views:              Array!{SceneView}
    layout:             SceneLayout = .Auto
    active:             u64
    recent:             u64
    tabId:              u64     // Survives index changes while the scene belongs to the strip.
    lastPaneId:         u64     // The identity given to the latest pane another one referred to.
    split:              f32         = 0.5
    columnCuts:         SceneTrackCuts
    rowCuts:            SceneTrackCuts
    manual:             bool
    maximized:          bool
    compared:           bool
    linked:             bool
    playbackWasRunning: bool
    links:              SceneLinks
    comparisonState:    SceneComparisonState
    preview:            Texture
}

impl ViewerScene
{
    mtd const cellOf(index: u64)->u64 => .views[index].cellPlusOne ? .views[index].cellPlusOne - 1 : index

    mtd const viewIndex(document: *ViewerWindow)->u64
    {
        for view, index in .views where view.document == document
        {
            return index
        }

        return Swag.U64.Max
    }

    mtd const folderTreeIndex()->u64
    {
        for view, index in .views where view.leftPane
        {
            return index
        }

        return Swag.U64.Max
    }

    mtd const hasFolderTreeLayout()->bool
    {
        let tree = .folderTreeIndex()
        return .linked and
               .links.explorer and
               (.layout == .SideBySide or .layout == .Columns3) and
               tree != Swag.U64.Max and
               .cellOf(tree) == 0
    }

    // The Folder / File layout names its listing, even when the panes are swapped.
    mtd const explorerPaneIndex()->u64
    {
        if not .linked or
           not .links.explorer or
           .compared or
           (not .hasFolderTreeLayout() and (.layout != .SideBySide or .views.count > 2))
        {
            return Swag.U64.Max
        }

        var explorer = Swag.U64.Max
        for ref view, index in .views where not view.leftPane and (view.sessionShowsPlaces() or view.explorerFolder().count)
        {
            if explorer != Swag.U64.Max
            {
                return Swag.U64.Max
            }

            explorer = index
        }

        return explorer
    }

    mtd const viewInCell(cell: u64)->u64
    {
        for _, index in .views where .cellOf(index) == cell
        {
            return index
        }

        return Swag.U64.Max
    }

    mtd const cellCount()->u64
    {
        let size = .dimensions()
        return cast(u64, size.x * size.y)
    }

    // A vacant cell has no document to remove. Choose a smaller supported board
    // only when it can keep every document. Preserve a column when the files line up.
    mtd const reducedLayout()->SceneLayout
    {
        let count = .views.count
        if count <= 1
        {
            return .Single
        }

        if count <= 3
        {
            let columns = cast(u64, .dimensions().x)
            for _, index in .views where .cellOf(index) % columns != .cellOf(0) % columns
            {
                return count == 2 ? .SideBySide : .Columns3
            }

            return .Stacked
        }

        return count <= 4 ? .Grid2 : count <= 9 ? .Grid3 : .Grid4
    }

    mtd const canReduce()->bool
    {
        let cells = .cellCount()
        let count = .views.count
        if count <= 3
        {
            return cells > Math.max(count, 1)
        }

        return cells > (count <= 4 ? 4 : count <= 9 ? 9 : 16)
    }

    // Pack by visible position, leaving indices, focus and follower references alone.
    mtd reduce()
    {
        let layout = .reducedLayout()
        var order: Array!{u64}
        for cell in .cellCount()
        {
            let index = .viewInCell(cell)
            if index != Swag.U64.Max
            {
                order.add(index)
            }
        }

        for index, cell in order
        {
            .views[index].cellPlusOne = cell + 1
        }

        .layout = layout
    }

    mtd packCells()
    {
        for ref view in .views
        {
            view.cellPlusOne = 0
        }
    }

    mtd removeView(index: u64)
        where ends .views
    {
        if .hasFolderTreeLayout()
        {
            let removed  = .cellOf(index) + 1
            let leftPane = .views[index].leftPane
            for ref view, i in .views
            {
                view.cellPlusOne = .cellOf(i) + 1
            }

            .views.removeAtOrdered(index)
            for ref view in .views where view.cellPlusOne > removed
            {
                view.cellPlusOne -= 1
            }

            .layout = .views.count < 2 ? .Single : .SideBySide
            if not leftPane
            {
                .split = 0.30
            }

            return
        }

        var sparse = false
        for _, i in .views where .cellOf(i) != i
        {
            sparse = true
            break
        }

        if sparse
        {
            for ref view, i in .views
            {
                view.cellPlusOne = .cellOf(i) + 1
            }
        }

        .views.removeAtOrdered(index)
        if sparse and .views.count > 1
        {
            let dims  = .dimensions(useMaximized: false)
            let cells = cast(u64, dims.x * dims.y)
            for _, i in .views where .cellOf(i) >= cells
            {
                .packCells()
                return
            }
        }
        else
        {
            .packCells()
        }
    }

    mtd const visibleLayout()->SceneLayout => .maximized ? .Single : .layout

    mtd const dimensions(useMaximized = true)->Math.Point
    {
        if useMaximized and (.layout == .Single or .maximized)
        {
            return {1, 1}
        }

        switch .layout
        {
        case .SideBySide where .views.count <= 2: return {2, 1}
        case .SideBySide where .views.count == 3: return {3, 1}
        case .Columns3 where .views.count <= 3:   return {3, 1}
        case .Stacked where .views.count <= 2:    return {1, 2}
        case .Stacked where .views.count == 3:    return {1, 3}
        case .Grid4:                              return {4, 4}
        case .Grid3 where .views.count <= 9:      return {3, 3}
        case .Grid2 where .views.count <= 4:      return {2, 2}
        default:                                  break
        }

        if .views.count <= 1
        {
            return {1, 1}
        }

        if .views.count == 2
        {
            return {2, 1}
        }

        if .views.count <= 4
        {
            return {2, 2}
        }

        if .views.count <= 9
        {
            return {3, 3}
        }

        return {4, 4}
    }

    // Two cells in one row or column share the single split. Longer rows and every grid keep one cut per track.
    mtd const usesSplit()->bool
    {
        let size = .dimensions()
        return size.x * size.y == 2
    }

    mtd const supportsLayout(layout: SceneLayout)->bool
    {
        switch #complete layout
        {
        case .SideBySide, .Stacked,
             .Columns3:
            return .views.count <= 3

        case .Grid2: return .views.count <= 4
        case .Grid3: return .views.count <= 9
        case .Single, .Grid4, .Auto: return true
        }
    }

    mtd swapViews(first, second: u64)
    {
        var view = #move .views[first]
        .views[first]  = #move .views[second]
        .views[second] = #move view
        swap(ref .views[first].cellPlusOne, ref .views[second].cellPlusOne)
        .links.leader = remapSwappedView(.links.leader, first, second)
        .links.solo   = remapSwappedView(.links.solo, first, second)
    }
}

private func remapSwappedView(index, first, second: u64)->u64 => index == first ? second : (index == second ? first : index)

private func remapClosedView(index, removed: u64)->u64
{
    if index == Swag.U64.Max or index == removed
    {
        return Swag.U64.Max
    }

    return index > removed ? index - 1 : index
}

#[Swag.ReflectPublic]
struct ViewerWorkspace
{
    using wnd: Wnd

    late primary:        *ViewerWindow
    late inspector:      *Wnd
    layingScene:         bool
    late tabs:           *SceneTabs
    late newTabButton:   *IconButton
    dropZones:           maybe *PaneDropZones
    dropEdge:            PaneDropEdge
    dropLeaveTimer:      maybe *Timer
    columnDividers:      [3] maybe *SceneDivider
    rowDividers:         [3] maybe *SceneDivider
    late mediaTransport: *CaptionButton

    scenes:              ArrayPtr!{ViewerScene}
    active:              u64
    activation:          u64
    paintedScene:        u64
    sceneCaptionPending: bool
    retiring:            Array!{*ViewerWindow}
    retireTimer:         maybe *Timer
    restored:            Array!{SavedScene}
    restoredTab:         u64
    restoreScan:         ViewerPrivacyScan
    modelPreviews:       Viewers.Model.ThumbnailWorker
    saveAfterRestore:    bool
    indexRestart:        IndexRestart
    driverCacheNotice:   DriverCacheNotice
    indexRestartSession: IndexRestartSession
    startupFiles:        Array!{String}
    automation:          bool
    startupWindow:       Math.Rectangle
    startupLayout:       SceneLayout
    switchOrder:         Array!{u64}
    switchCursor:        u64
    switcher:            maybe *FloatingPanel
    switchBackdrop:      maybe *Wnd
    focusOnGrid:         bool     // The title strip has released the cell while the scene keeps its playback leader.
    hoveredDocument:     maybe *ViewerWindow
    pointerKnown:        bool
    pointerPosition:     Math.Point
    maxHint:             maybe *HintLine
    maxHintTimer:        maybe *Timer
    comparison:          maybe *SceneComparison
    comparisonScene:     maybe *ViewerScene
    comparisonSheet:     maybe *ComparisonSheet
    mediaTimer:          maybe *Timer
    mediaPlayKeyDown:    bool
    alignSound:          SceneSoundAlignment
    dropView:            u64 = Swag.U64.Max
    dragSource:          maybe *ViewerWindow     // The pane the running drag left from.
    vacancy:             maybe *ViewerWindow
    vacantCell:          u64
    emptyPanes:          [16] maybe *EmptyPane
    readingLinksBusy:    bool
}

impl ViewerWorkspace
{
    const MaxViews        = 16
    const MaxScenes       = 32
    const ViewTitleHeight = 26.0

    func create(parent: *Wnd, index: #move ViewerPluginRegistry)->*ViewerWorkspace
    {
        let result = Wnd.create!{ViewerWorkspace}(parent, "scope.workspace")
        result.focusPolicy     = .Click
        result.backgroundStyle = .Application
        result.wndFlags.add(.AfterChildrenPaint)
        result.surface!.setView(result)
        result.surface.wnd.sigCaptionPressed += func(frame)
        {
            if frame.view is ViewerWorkspace as workspace
            {
                workspace.releaseCellFocus()
            }
        }

        result.primary                   = ViewerWindow.create(result, #move index, result)
        result.primary.focusPolicy       = .Click
        result.inspector                 = Wnd.create!{Wnd}(result, "scope.workspace.inspector")
        result.inspector.backgroundStyle = .Transparent
        result.inspector.hide()
        result.tabs = SceneTabs.create(result)
        for slot in result.columnDividers.count
        {
            result.columnDividers[slot] = SceneDivider.create(result, slot + 1, columns: true)
            result.rowDividers[slot]    = SceneDivider.create(result, slot + 1, columns: false)
        }

        result.createMediaControls()
        with result.newTabButton = IconButton.create(result.surface.wnd, result.surface.app.theme.icon(.Plus, result.surface.app.theme.metrics.wnd_CaptionButtonGlyph), id: TabCommands.New, flags: .IconOnly)
        {
            .setForm(.RoundedRectangle)
            .focusPolicy = .None
            .sigPressed  += func|workspace = result|(_) { workspace.newTab() }
        }

        result.bindSceneCaptionInput()
        result.hookOnChildEvent = func|workspace = result|(_, evt)
        {
            switch evt
            {
            case KeyEvent as key:
                let reader = workspace.activeDocument()
                if reader.sharedFind() and
                   key.target and
                   reader.searchBar.isOwnerOf(key.target) and
                   reader.routeSearchNavigationKey(key)
                {
                    return true
                }

                return key.target != null and workspace.routeSceneKey(key, key.target)

            case DragDropEvent as drag where drag.data.hasFiles() or drag.data.hasContents():

                // A cell owns its file drops. Over its own pane, an explorer only offers the edges
                // that open a new one.
                let explorer = workspace.activeDocument().explorer
                let own      = explorer and explorer.draggingFile and explorer.isOwnerOf(drag.target)
                if not workspace.isTiled() and workspace.documentCount() <= 1 and not own
                {
                    return false
                }

                if not own or drag.data.hasFiles()
                {
                    let onTabs = drag.target == workspace.tabs or workspace.tabs.isAncestorOf(drag.target)
                    return workspace.dropFiles(drag, onTabs: onTabs)
                }

            case MouseEvent as pointer where pointer.kind == .Move or pointer.kind == .Enter or pointer.kind == .Leave:
                workspace.trackViewHover(pointer)

            case MouseEvent as pointer where pointer.kind == .Pressed or pointer.kind == .DoubleClick:
                if pointer.target
                {
                    return workspace.activateFromPointer(pointer.target, pointer)
                }

            case MouseEvent as pointer where pointer.kind == .Released and pointer.button == .Right:
                if pointer.target
                {
                    return workspace.showCellCaptionMenu(pointer.target, pointer.surfacePos)
                }
            }

            return false
        }

        result.layoutScene()
        return result
    }

    mtd scene()->maybe *ViewerScene
    {
        if .active >= .scenes.count
        {
            return null
        }

        return .scenes[.active]
    }

    mtd sceneForDocument(document: *ViewerWindow)->maybe *ViewerScene
    {
        for scene in .scenes where scene!.viewIndex(document) != Swag.U64.Max
        {
            return scene
        }

        return null
    }

    mtd activeDocument()->*ViewerWindow
    {
        if .vacancy
        {
            return .vacancy
        }

        let scene = .scene()
        if not scene or scene.active >= scene.views.count
        {
            return .primary
        }

        return scene.views[scene.active].document orelse .primary
    }

    mtd sceneName(scene: *const ViewerScene)->String
    {
        if scene.views.isEmpty()
        {
            return scene.layout == .Single ? appStrings().tab_New : sceneLayoutTitle(scene.layout)
        }

        let explorer = scene.explorerPaneIndex()
        if explorer != Swag.U64.Max
        {
            let view = ref scene.views[explorer]
            return view.showsPlaces() ? appStrings().home_Places : (Path.fileName(view.path) orelse view.path.toString())
        }

        for ref view in scene.views where view.path.isEmpty() and not view.showsPlaces()
        {
            return scene.layout == .Single ? appStrings().tab_New : sceneLayoutTitle(scene.layout)
        }

        if scene.views.count == 1
        {
            return sceneViewName(ref scene.views[0])
        }

        if scene.views.count == 2
        {
            let firstIndex = scene.cellOf(0) <= scene.cellOf(1) ? 0_u64 : 1
            return Format.toString("% ↔ %", sceneViewName(ref scene.views[firstIndex]), sceneViewName(ref scene.views[1 - firstIndex]))
        }

        for view in scene.views where .scenePlaybackKind(view) != .Film
        {
            return Format.toString(appStrings().scene_Files, scene.views.count)
        }

        return Format.toString(appStrings().scene_Videos, scene.views.count)
    }

    private func sceneViewName(view: *const SceneView)->string
    {
        if view.showsPlaces()
        {
            return appStrings().home_Places
        }

        let member = view.document?.committedMember.toString() orelse ""
        let path   = member.count ? member : view.path.toString()
        return Path.fileName(path) orelse path
    }

    mtd documentCount()->u64 => .scene()?.views.count orelse 0

    mtd canSetLayout()->bool => .scene() != null or .primary.isExploring()

    mtd isTiled()->bool
    {
        let scene = .scene()
        return scene and scene.cellCount() > 1
    }

    mtd usesCellCaptions()->bool => (.isTiled() or .documentCount() > 1) and not .comparisonVisible()

    func attachDocument(workspace: *ViewerWorkspace, view: *SceneView, remember: bool, viewerVisit = false)
    {
        let document = ViewerWindow.create(workspace, createViewerPluginRegistry(), workspace)
        view.document            = document
        document.focusPolicy     = .Click
        document.playMode        = view.playMode
        document.onlineMovies    = workspace.primary.onlineMovies
        document.onlineMusic     = workspace.primary.onlineMusic
        document.showHiddenItems = workspace.primary.showHiddenItems
        document.applyFullScreenPresentation(workspace.primary.fullScreen)
        if view.readState
        {
            document.readingState = view.reading
            document.readingState.useSavedViewer = true
        }

        if not view.explorerState.path.isEmpty() or not view.explorerHistory.entries.isEmpty()
        {
            let history = view.explorerHistory.entries.isEmpty() ? null : ref view.explorerHistory
            document.openExplorer(view.explorerState.path, restore: ref view.explorerState, history: history, tree: view.treeMode)
            document.explorer?.folderTree?.restoreFolders(view.openFolders.toSlice())
            document.explorer?.setTreeFiles(view.treeFiles)
            if not view.location.key.isEmpty()
            {
                discard document.openLocationViewer(view.location.key, view.location.paths.toSlice())
            }

            return
        }

        if not view.card.isEmpty()
        {
            discard document.showFolderCard(view.card)
            return
        }

        if not view.location.key.isEmpty()
        {
            discard document.openLocationViewer(view.location.key, view.location.paths.toSlice())
        }
        else if not view.path.isEmpty()
        {
            document.queueFile(view.path, remember, preserveReading: view.readState, viewerVisit: viewerVisit)
            document.linkHistory = view.linkHistory
        }
        else
        {
            document.home.refresh()
        }
    }

    mtd adoptPrimary(path: string)
    {
        if .sceneForDocument(.primary)
        {
            return
        }

        if .scenes.isEmpty()
        {
            let scene = .scenes.addNew()
            scene.layout = .Single
            .activation  += 1
            scene.recent = .activation
            .active      = 0
        }

        let scene = .scene()
        if not scene or not scene.views.isEmpty()
        {
            return
        }

        .dismissVacancy()
        scene.views.add({path: String.from(path), document: .primary})
        .showScene()
    }

    mtd newTab(layout = SceneLayout.Single)
    {
        .adoptExplorerTab()
        if .scenes.count >= MaxScenes
        {
            Toast.create(me).show(appStrings().scene_TabLimit, tone: .Failure)
            return
        }

        .suspendScene()
        let scene = .scenes.addNew()
        scene.manual = true
        scene.layout = layout
        .active      = .scenes.count - 1
        .resumeScene(false)
        catch .primary.saveState()
    }

    private mtd adoptExplorerTab()
    {
        if .scenes.isEmpty() and .primary.isExploring()
        {
            let explorer = unwrap .primary.explorer
            .adoptPrimary(explorer.sourceArchivePath(explorer.requested))
        }
    }

    mtd openDocument(path: string, remember = true, newTab = false, viewerVisit = false)
    {
        if not newTab and .vacancy and (.scene()?.views.isEmpty() orelse false)
        {
            .vacancy.queueFile(path, remember, viewerVisit: viewerVisit)
            return
        }

        var paths: Array!{String}
        paths.add(path)
        .openScene(paths.toSlice(), .Single, remember: remember, manual: newTab, viewerVisit: viewerVisit)
    }

    mtd openScene(paths: [..] const String, layout: SceneLayout, compare = false, remember = true, manual = false, viewerVisit = false)
    {
        if not paths.count
        {
            return
        }

        .adoptExplorerTab()
        if paths.count > MaxViews or .scenes.count >= MaxScenes
        {
            Toast.create(me).show(paths.count > MaxViews ? appStrings().scene_ViewLimit : appStrings().scene_TabLimit, tone: .Failure)
            return
        }

        .suspendScene()
        var next: ViewerScene
        next.manual    = manual
        next.maximized = layout == .Single and paths.count > 1
        next.layout    = next.maximized ? .Auto : layout
        next.compared  = compare and paths.count == 2
        for path in paths
        {
            next.views.add({path: deref path})
        }

        next.linked = next.compared or paths.count > 1 and layout != .SideBySide and .allMedia(ref next)
        deref .scenes.addNew() = #move next
        .active     = .scenes.count - 1

        if .active == 0 and
           .primary.currentFile.isEmpty() and
           .primary.pendingFile.isEmpty() and
           not .primary.isExploring()
        {
            let view = ref .scenes[0]!.views[0]
            view.document = .primary
            .primary.queueFile(view.path, remember, viewerVisit: viewerVisit)
        }

        .resumeScene(remember, viewerVisit)
    }

    mtd replaceGridDocument(document: *ViewerWindow, path: string)->bool
    {
        let scene = .scene()
        if not scene or .focusOnGrid or (not scene.maximized and not .isTiled())
        {
            return false
        }

        for view, index in scene.views where view.document == document
        {
            .replaceDocument(index, path)
            return true
        }

        return false
    }

    mtd replaceDocument(index: u64, path: string, select = true)
    {
        let scene = .scene()
        if not scene or index >= scene.views.count
        {
            return
        }

        let view     = ref scene.views[index]
        let document = view.document
        if not document
        {
            return
        }

        view.path = path
        .resetViewContent(scene, index)
        document.queueFile(path)
        if not select
        {
            .layoutScene()
            .activeDocument().refreshTitle()
        }
        else if scene.active == index and not .focusOnGrid
        {
            .showScene()
        }
        else
        {
            .selectView(index)
        }
    }

    // Forgets what the view at `index` showed, keeping its cell and its links.
    private mtd resetViewContent(scene: *ViewerScene, index: u64)
    {
        with ref scene.views[index]
        {
            .reading       = {}
            .readState     = false
            .explorerState = {}
            .explorerHistory.clear()
            .explorerArchive = false
            .treeMode        = false
            .openFolders.clear()
            .location = {}
            .offset   = 0
            .behind   = false
        }

        if scene.links.leader == index
        {
            scene.links.leader = Swag.U64.Max
        }

        if scene.links.solo == index
        {
            scene.links.solo = Swag.U64.Max
        }
    }

    mtd openBeside(path: string)
    {
        let scene = .scene()
        if not scene or scene.views.count >= MaxViews
        {
            return
        }

        .dismissVacancy()
        scene.packCells()
        let index = scene.active + 1
        if scene.links.leader >= index and scene.links.leader < scene.views.count
        {
            scene.links.leader += 1
        }

        if scene.links.solo >= index and scene.links.solo < scene.views.count
        {
            scene.links.solo += 1
        }

        scene.views.insertAt(index, SceneView{path: String.from(path)})
        scene.active = index

        // Two views sit side by side. A third joins a row or a column the reader already chose.
        if scene.views.count == 2
        {
            scene.layout = .SideBySide
        }
        else if scene.views.count != 3 or (scene.layout != .SideBySide and scene.layout != .Stacked)
        {
            scene.layout = .Auto
        }

        scene.maximized = false
        scene.compared  = false
        scene.linked    = scene.keepsPaneLinks()
        ViewerWorkspace.attachDocument(me, ref scene.views[index], remember: true)
        .showScene()
    }

    mtd updateDocumentPath(document: *ViewerWindow, path: string)
    {
        let scene = .sceneForDocument(document)
        if not scene
        {
            return
        }

        let view = ref scene.views[scene.viewIndex(document)]
        if view.path == path
        {
            return
        }

        view.path      = path
        view.readState = false
        .tabs.layoutTabs()
        let active = .activeDocument()
        if active != document and scene == .scene()
        {
            active.refreshTitle()
        }
    }

    mtd suspendScene(capturePreview = true, closing = false)
    {
        discard .primary.endPdfPresentation()

        // Retiring viewers briefly report an empty document. Keep that state out of the caption.
        .sceneCaptionPending = .scene() != null
        .focusOnGrid         = false
        .dismissVacancy()
        .clearDropHighlight()
        .hoveredDocument  = null
        .mediaPlayKeyDown = false
        .showMaximizedHint(false)
        .stopDividerDrags()
        .closeSwitcher(choose: false)
        let scene = .scene()
        if not scene
        {
            return
        }

        if capturePreview
        {
            .captureScenePreview()
        }

        .activeDocument().hideViewerRecent()
        .storeComparisonState()
        .comparisonScene = null
        .closeComparisonSheet()
        var keepViews = not closing and scene.explorerPaneIndex() != Swag.U64.Max
        if not closing and not keepViews
        {
            for ref view in scene.views where view.document and
                                              (not view.document.committedMember.isEmpty() or
                                               (view.sessionExplorer()?.listing.isArchive orelse false))
            {
                keepViews = true
                break
            }
        }

        for ref view in scene.views
        {
            let document = view.document
            if not document
            {
                continue
            }

            .captureView(view)
            if capturePreview
            {
                .primary.privacy.track(view.path, document.privacy.policy(view.path))
            }
            else
            {
                document.privacy.shareKnownPolicy(view.path, ref .primary.privacy)
            }

            if not view.exploredFolder.isEmpty()
            {
                document.privacy.shareKnownPolicy(view.exploredFolder, ref .primary.privacy)
            }

            if keepViews
            {
                document.lens.close()
                document.sceneAutoPlay = false
                ScenePlayer.from(document).setPlaying(false)
                document.stopSlide()
                document.hide(keepActivities: true)
            }
        }

        if not keepViews
        {
            .retireSceneViews(scene)
        }
    }

    private mtd retireSceneViews(scene: *ViewerScene)
    {
        for ref view in scene.views
        {
            if let document = view.document
            {
                view.document = null
                .retireDocument(document, rememberExplorer: false)
            }
        }
    }

    mtd captureView(view: *SceneView)
    {
        let document = view.document
        if not document
        {
            return
        }

        view.playMode    = document.playMode
        view.linkHistory = document.linkHistory
        view.exploredFolder.clear()
        view.openFolders.clear()
        view.location = document.isLocationViewer() ? document.locationRequest : LocationViewRequest{}

        if let explorer = view.sessionExplorer()
        {
            view.exploredFolder = explorer.recentFolder()
            if explorer.restoringView
            {
                view.explorerState = explorer.restoredView
            }
            else if Path.equals(explorer.listing.path, explorer.requested) and explorer.folder == explorer.requestedFolder
            {
                view.explorerState = ExplorerFolderState.capture(explorer)
            }
            else
            {
                view.explorerState = {path: explorer.requested, folder: explorer.requestedFolder}
            }

            view.explorerHistory = explorer.history
            view.treeMode        = explorer.treeMode
            view.treeFiles       = explorer.treeFiles
            view.card.clear()
            if explorer.treeMode
            {
                view.openFolders = explorer.folderTree!.openFolders()
                for path in view.openFolders where document != .primary
                {
                    document.privacy.shareKnownPolicy(deref path, ref .primary.privacy)
                }
            }

            view.explorerArchive = explorer.listing.isArchive and Path.equals(explorer.listing.path, explorer.requested)
            return
        }

        view.explorerState = {}
        view.explorerHistory.clear()
        view.explorerArchive = false
        view.treeMode        = false
        view.card            = document.cardFolder
        if not view.card.isEmpty()
        {
            view.path.clear()
            return
        }

        if document.currentFile != view.path or
           document.activeChoiceIndex >= document.instances.count
        {
            return
        }

        let session = ref document.instances[document.activeChoiceIndex]
        if not session.view or document.readingState.restoring
        {
            return
        }

        view.reading.capture(session, document.choices[document.activeChoiceIndex].key, document.searchBox.text())
        view.reading.captureSearchSettings(document)
        view.readState = true
    }

    mtd resumeScene(remember: bool, viewerVisit = false)
    {
        let scene = .scene()
        if scene
        {
            .activation  += 1
            scene.recent = .activation
            for ref view in scene.views
            {
                if let document = view.document
                {
                    document.applyFullScreenPresentation(.primary.fullScreen)
                }
                else
                {
                    ViewerWorkspace.attachDocument(me, view, remember, viewerVisit)
                }
            }
        }

        .showScene()
    }

    mtd selectScene(index: u64, capturePreview = true)
    {
        if index >= .scenes.count or index == .active
        {
            return
        }

        .suspendScene(capturePreview)
        .active = index
        .resumeScene(false)
        catch .primary.saveState()
    }

    mtd releaseCellFocus()
    {
        if not .isTiled() or .focusOnGrid or .documentCount() == 0
        {
            return
        }

        let previous = .activeDocument()
        previous.hideSearch()
        previous.closeInformation()
        .dismissVacancy()
        .focusOnGrid = true
        .showScene()
    }

    mtd selectView(index: u64)
    {
        let scene = .scene()
        if not scene or
           index >= scene.views.count or
           (index == scene.active and not .vacancy and not .focusOnGrid)
        {
            return
        }

        let previous   = .activeDocument()
        let followFind = previous.sharedFind()
        if previous != scene.views[index].document
        {
            previous.explorer?.address.hide()
            previous.hideViewerRecent()
            previous.hideSearch()
            previous.closeInformation()
            previous.concealViewerBar()
        }

        .dismissVacancy()
        .focusOnGrid = false
        scene.active = index
        .showScene()
        let next = .activeDocument()
        if followFind and
           next.searchBox.isEnabled() and
           not next.isExploring() and
           not next.traceSearchNavigation()
        {
            next.showSearch()
            next.setFocus()
        }
    }

    // A selected hole borrows a window for its ordinary open commands. It becomes a scene
    // document only once a file or folder is chosen, so traversal never changes the session.
    mtd focusVacancy(cell: u64)
    {
        let scene = .scene()
        if not scene or
           (not .isTiled() and not scene.views.isEmpty()) or
           cell >= scene.cellCount() or
           scene.viewInCell(cell) != Swag.U64.Max
        {
            return
        }

        .focusOnGrid = false
        if not .vacancy
        {
            let previous = .activeDocument()
            previous.explorer?.address.hide()
            previous.hideViewerRecent()
            previous.hideSearch()
            previous.closeInformation()
            previous.concealViewerBar()
            .vacancy = ViewerWindow.create(me, createViewerPluginRegistry(), me)
            .vacancy.focusPolicy     = .Click
            .vacancy.onlineMovies    = .primary.onlineMovies
            .vacancy.onlineMusic     = .primary.onlineMusic
            .vacancy.showHiddenItems = .primary.showHiddenItems
            .vacancy.applyFullScreenPresentation(.primary.fullScreen)
            .vacancy.home.show()
            .vacancy.home.refresh()
        }

        .vacantCell = cell
        .showScene()
    }

    mtd dismissVacancy()
    {
        let document = .vacancy
        if not document
        {
            return
        }

        .vacancy = null
        .retireDocument(document)
    }

    mtd fillVacancy(document: *ViewerWindow, path: string)
    {
        if .vacancy != document
        {
            return
        }

        let scene  = unwrap .scene()
        let source = path.count ? .emptyCellSource(scene, .vacantCell, path) : Swag.U64.Max
        scene.views.add({path: String.from(path), document: document, cellPlusOne: .vacantCell + 1})
        if source != Swag.U64.Max
        {
            discard scene.follow(scene.views.count - 1, source)
        }

        scene.active = scene.views.count - 1
        .vacancy     = null
        .layoutScene()
    }

    // Reports whether the view of `document` holds nothing, so that only the view is left to close.
    mtd isEmptyView(document: *ViewerWindow)->bool
    {
        if document == .vacancy
        {
            return true
        }

        let scene = .scene()
        let index = scene ? scene.viewIndex(document) : Swag.U64.Max
        return index != Swag.U64.Max and
               scene!.views[index].path.isEmpty() and
               document.home.isLocallyVisible() and
               document.home.isVacant()
    }

    // Closes what a view of a grid shows and leaves the view in place, or closes the view once it
    // is empty. Outside a grid, the tab closes with its only content.
    mtd closeDocument(document: *ViewerWindow)
    {
        if document == .vacancy
        {
            .closeView()
            return
        }

        let scene = .scene()
        if not scene
        {
            return
        }

        let index = scene.viewIndex(document)
        if index == Swag.U64.Max
        {
            return
        }

        let grid = scene.dimensions(useMaximized: false)
        if scene.compared or grid.x * grid.y <= 1
        {
            .closeView(index, removePane: true)
        }
        else if not .isEmptyView(document)
        {
            .clearView(scene, index)
        }
        else if scene.views.count == 1 and scene.canReduce()
        {
            .reduceEmptyCells()
        }
        else
        {
            .closeView(index, removePane: true)
        }
    }

    // Empties a view. It keeps its cell and its links, ready for the next file or folder.
    private mtd clearView(scene: *ViewerScene, index: u64)
    {
        let document = unwrap scene.views[index].document
        .clearDropHighlight()
        scene.maximized = false
        scene.views[index].leftPane = false
        .updateDocumentPath(document, "")
        .resetViewContent(scene, index)
        document.closeFile()
        document.explorer?.setTreeMode(false)
        .refreshLinkedMarks()
        .showScene()
        .showMaximizedHint(false)
        catch .primary.saveState()
    }

    mtd closeView(index = Swag.U64.Max, removePane = false)
    {
        let scene = .scene()
        if not scene
        {
            if index == Swag.U64.Max
            {
                .primary.closeFile()
            }

            return
        }

        if .vacancy and index == Swag.U64.Max and scene.canReduce()
        {
            .reduceEmptyCells()
            return
        }

        if scene.views.isEmpty()
        {
            .closeScene(.active)
            return
        }

        if .vacancy
        {
            .dismissVacancy()
            if index == Swag.U64.Max
            {
                .showScene()
                return
            }
        }

        let closing = index == Swag.U64.Max ? scene.active : index
        if closing >= scene.views.count
        {
            return
        }

        if scene.views.count == 1 and (removePane or not scene.manual or not .isTiled())
        {
            .closeScene(.active)
            return
        }

        .clearDropHighlight()
        let document = unwrap scene.views[closing].document
        let empty    = document.home.isLocallyVisible() and document.home.isVacant()
        .retireDocument(document)
        scene.releaseFollowers(closing)
        scene.removeView(closing)
        if (empty or removePane) and scene.canReduce()
        {
            scene.reduce()
        }

        scene.links.leader = remapClosedView(scene.links.leader, closing)
        scene.links.solo   = remapClosedView(scene.links.solo, closing)
        if scene.views.isEmpty()
        {
            scene.active = 0
        }
        else if scene.active == closing
        {
            scene.active = Math.min(closing, scene.views.count - 1)
        }
        else
        {
            scene.active = remapClosedView(scene.active, closing)
        }

        scene.compared  = false
        scene.maximized = false
        if scene.views.isEmpty()
        {
            scene.linked = false
        }
        else if scene.views.count == 1 and not (scene.links.explorer and (scene.views[0].document?.isExploring() orelse false))
        {
            if not scene.manual
            {
                scene.layout = .Single
            }

            scene.linked = false
        }

        .showScene()
        .showMaximizedHint(false)
        catch .primary.saveState()
    }

    // Records the last folder from each Explorer in a closing tab.
    private mtd rememberClosedFolders(scene: *ViewerScene)
    {
        for ref view in scene.views
        {
            if view.document
            {
                view.document.explorer?.rememberRecentFolder()
            }
            else if not view.exploredFolder.isEmpty()
            {
                .primary.rememberExplored(view.exploredFolder, listed: true)
            }
        }
    }

    mtd rememberFoldersOnExit()
    {
        for scene, index in .scenes where index != .active
        {
            .rememberClosedFolders(unwrap scene)
        }

        if let scene = .scene()
        {
            .rememberClosedFolders(scene)
        }
        else
        {
            .primary.explorer?.rememberRecentFolder()
        }
    }

    mtd closeScene(index: u64)
    {
        if index >= .scenes.count
        {
            return
        }

        .closeSwitcher(choose: false)
        let selected = index == .active
        if selected
        {
            .suspendScene(capturePreview: false, closing: true)
        }

        let scene = unwrap .scenes[index]
        .rememberClosedFolders(scene)
        .retireSceneViews(scene)
        .app().renderer.removeTexture(ref scene.preview)
        .scenes.deleteAt(index)
        if selected
        {
            .active = Math.min(index, .scenes.isEmpty() ? 0 : .scenes.count - 1)
            .resumeScene(false)
        }
        else if index < .active
        {
            .active -= 1
        }

        .layoutScene()
        catch .primary.saveState()
    }

    mtd closeTabs(keep = Swag.U64.Max)
    {
        if .scenes.isEmpty() or (keep < .scenes.count and .scenes.count == 1)
        {
            return
        }

        .closeSwitcher(choose: false)
        let keepTab    = keep < .scenes.count
        let keepActive = keepTab and keep == .active
        if not keepActive
        {
            .suspendScene(capturePreview: false, closing: true)
        }

        for index in reversed(.scenes.count) where not keepTab or index != keep
        {
            let scene = unwrap .scenes[index]
            .rememberClosedFolders(scene)
            .retireSceneViews(scene)
            .app().renderer.removeTexture(ref scene.preview)
            .scenes.deleteAt(index)
        }

        .active = 0
        if keepActive
        {
            .showScene()
        }
        else
        {
            .resumeScene(false)
        }

        catch .primary.saveState()
    }

    // Tells whether the document has been retired and is waiting to be destroyed.
    mtd const isRetiring(document: *ViewerWindow)->bool => .retiring.contains(document)

    mtd retireDocument(document: *ViewerWindow, rememberExplorer = true)
    {
        if .isHoveredDocument(document)
        {
            .hoveredDocument = null
        }

        document.lens.close()
        if document.searchBar.parent != document
        {
            document.hideSearch()
        }

        document.closeInformation()
        if document != .primary
        {
            document.home.cancelForRetirement()
            document.explorer?.cancelForRetirement()
            document.privacy.scan.task.cancel()
            document.historyCleanup.task.cancel()
        }

        document.closeFile(rememberExplorer: rememberExplorer or document.explorerTransition)
        document.stopTimer(ref document.startupTimer)

        // The primary window becomes the home again and still owns its activities.
        document.hide(keepActivities: document == .primary)
        .retiring.add(document)
        if not .retireTimer
        {
            .retireTimer = .addTimer(20_ms)
        }
    }

    mtd setLayout(layout: SceneLayout)
    {
        if layout != .Single
        {
            .adoptExplorerTab()
        }

        let scene = .scene()
        if not scene or not scene.supportsLayout(layout)
        {
            return
        }

        .dismissVacancy()
        .stopDividerDrags()
        if layout != scene.layout and layout != .Single
        {
            scene.packCells()
        }

        if layout == .Single and scene.views.count > 1
        {
            if not scene.maximized
            {
                .toggleMaximized()
            }

            return
        }

        if scene.compared and layout != .SideBySide
        {
            .storeComparisonState()
            scene.compared = false
            .closeComparisonSheet()
        }

        scene.layout    = layout
        scene.maximized = false
        .showScene()
        .showMaximizedHint(false)
        catch .primary.saveState()
    }

    mtd toggleMaximized()
    {
        let scene = .scene()
        if not scene or scene.views.count < 2 or .vacancy or .focusOnGrid
        {
            return
        }

        scene.maximized = not scene.maximized
        if scene.maximized
        {
            .closeComparisonSheet()
        }

        .layoutScene()
        .showMaximizedHint(scene.maximized)
        catch .primary.saveState()
    }

    mtd showScene()
    {
        if not .vacancy and (.scene()?.views.isEmpty() orelse false)
        {
            .focusVacancy(0)
            return
        }

        .layoutScene()
        .refreshLinkedMarks()
        let document = .activeDocument()
        if .sceneCaptionPending
        {
            .finishSceneCaption()
        }
        else
        {
            document.refreshTitle()
            document.refreshReadingAppearance()
        }

        document.restoreInformation()
        .tabs.invalidate()
        let focused = document.focusedWindow()
        if .focusOnGrid
        {
            .setFocus()
        }
        else if focused != document and not document.isAncestorOf(focused)
        {
            document.setFocus()
        }
    }

    mtd layoutScene()
    {
        if .mediaTransport == null or .layingScene
        {
            return
        }

        .layingScene = true
        defer .layingScene = false
        let reader = .activeDocument()
        reader.placeInformation()
        reader.layoutSearchBar()
        .placeInspector(reader)
        let area  = .sceneArea()
        let scene = .scene()
        if not .isTiled()
        {
            .focusOnGrid = false
        }

        var primaryShown = not scene
        if scene
        {
            for ref view, index in scene.views where view.document
            {
                let visible = not (scene.maximized or scene.layout == .Single) or index == scene.active
                let player  = ScenePlayer.from(view.document)
                if player.film
                {
                    player.film.keepPlayingHidden = scene.maximized or scene.layout == .Single
                }

                if player.sound
                {
                    player.sound.keepPlayingHidden = scene.maximized or scene.layout == .Single
                }

                if visible
                {
                    view.document.show()
                }
                else
                {
                    view.document.hide(keepActivities: true)
                }

                if view.document == .primary
                {
                    primaryShown = visible
                }

                if visible
                {
                    view.document.setPosition(.viewRect(scene, index))
                    view.document.layoutFileInfo()
                    view.document.applyLayout()
                }

                .updateMediaViewport(view.document)
                view.document.refreshPaneChrome()
                view.document.paneBar.form.invalidate()
            }
        }
        else
        {
            .primary.setPosition(area)
            .primary.applyLayout()
        }

        if primaryShown and .retiring.contains(.primary) and not .primary.pendingEmpty.isEmpty()
        {
            .primary.continueStartup()
        }

        if primaryShown
        {
            .primary.show()
        }
        else
        {
            .primary.hide(keepActivities: true)
        }

        if .vacancy
        {
            .vacancy.setPosition(.gridPaneRect(unwrap scene, .vacantCell))
            .vacancy.applyLayout()
            .vacancy.home.invalidate()
        }

        .focusDelegate = .focusOnGrid ? null : .activeDocument()
        .updateMedia()
        .refreshTabs()
        .invalidate()
        for index in .columnDividers.count
        {
            .columnDividers[index]!.place(.dividerRect(columns: true, track: index + 1))
            .rowDividers[index]!.place(.dividerRect(columns: false, track: index + 1))
        }

        .layoutEmptyPanes()
        .switchBackdrop?.setPosition(area, computeLayout: false)
        .refreshComparison()
        if .pointerKnown
        {
            .updateHoveredDocument(.documentAtPointer(.pointerPosition))
        }

        .comparisonSheet?.refresh()
        if .inspector.isLocallyVisible()
        {
            .inspector.bringToFront()
        }

        if reader.sharedFind()
        {
            reader.searchBar.bringToFront()
        }
    }

    // A narrow grid keeps its columns and lets the inspector slide over the right edge.
    mtd inspectorLane()->f32
    {
        let scene = .scene()
        if not scene or .inspector == null or not .inspector.isLocallyVisible()
        {
            return 0
        }

        // Preserve the compact file header in every column and a readable inspector.
        let width = .clientRect().width
        let room  = width - scene.dimensions().x * 260
        let ideal = Math.clamp(Math.floor(width / 3), 240, .themeMetrics().infoSheet_Width)
        return room >= 240 ? Math.min(room, ideal) : 0
    }

    mtd findRow()->f32
    {
        let reader = .activeDocument()
        return reader.sharedFind() ? reader.searchBar.position.height + ViewerWindow.SearchGroupSpacing : 0
    }

    private mtd placeInspector(reader: *ViewerWindow)
    {
        let shown = reader.sharedInformation()
        .inspector.show(shown)
        if shown
        {
            let area  = .clientRect()
            let top   = .stripInset() + .findRow()
            let lane  = .inspectorLane()
            let width = lane > 0 ? lane : Math.min(360, Math.floor(area.width * 0.5))
            .inspector.setPosition({area.right() - width, top, width, Math.max(0, area.bottom() - top)})
            reader.infoSheet.itf.onLayout()
        }
    }

    mtd reduceEmptyCells()
    {
        let scene = .scene()
        if scene and scene.canReduce()
        {
            .clearDropHighlight()
            .stopDividerDrags()
            .dismissVacancy()
            scene.reduce()
            .showScene()
            catch .primary.saveState()
        }
    }

    // Unselected holes have no ViewerWindow. They show the same empty pane as the chosen one,
    // which borrows a document only once the reader acts on it.
    private mtd layoutEmptyPanes()
    {
        let scene   = .scene()
        let visible = scene and .isTiled() and not .comparisonVisible()
        for slot, cell in .emptyPanes
        {
            if not scene or
               not visible or
               cell >= scene.cellCount() or
               scene.viewInCell(cell) != Swag.U64.Max or
               (.vacancy and cell == .vacantCell)
            {
                slot?.hide()
                continue
            }

            let pane = slot orelse EmptyPane.create(me, me, null, cell)
            .emptyPanes[cell] = pane
            pane.setPosition(.gridPaneRect(scene, cell))
            pane.refresh()
            pane.show()
        }
    }

    // Tells whether a pane that browses could drive a cell that holds nothing yet.
    mtd canLinkEmptyCell()->bool
    {
        let scene = .scene()
        if not scene or scene.compared or scene.views.count >= MaxViews
        {
            return false
        }

        for view in scene.views where view.isBrowsing()
        {
            return true
        }

        return false
    }

    private mtd refreshTabs()
    {
        if .newTabButton != null
        {
            .newTabButton.enable(.scenes.count < MaxScenes)
            .newTabButton.setToolTip(appStrings().tab_New, .activeDocument().keyShortcutName(TabCommands.New))
        }

        .tabs.layoutTabs()
    }

    mtd viewRect(scene: *const ViewerScene, index: u64)->Math.Rectangle
        => .gridPaneRect(scene, index < scene.views.count ? scene.cellOf(index) : index)

    private mtd gridPaneRect(scene: *const ViewerScene, cell: u64)->Math.Rectangle
    {
        let slot = .gridCellRect(scene, cell)
        return scene.cellCount() > 1 ? .paneContentRect(slot) : slot
    }

    mtd paneFocusGutter()->f32 => 2 * .themeMetrics().splitView_BarSize

    // Keep the gutter fixed as focus moves so none of the panes change size or cover their readings.
    mtd paneContentRect(slot: Math.Rectangle)->Math.Rectangle
    {
        var content = slot
        content.moveTop(Math.min(.paneFocusGutter(), content.height))
        return content
    }

    // Reports whether the scenes are named by their tabs in the strip, where the title would
    // otherwise be. One scene is one tab, drawn and handled as any other. The tabs take no room
    // of their own: the scene keeps the whole window under the strip whatever their number.
    mtd showsSceneTabs()->bool => not .scenes.isEmpty() and .stripInset() > 0

    // The grid and its dividers share the same space beside the inspector or comparison.
    mtd sceneArea()->Math.Rectangle
    {
        var area = .clientRect()
        area.width -= .comparisonLane() + .inspectorLane()
        return area
    }

    mtd gridBody()->Math.Rectangle
    {
        var body  = .sceneArea()
        let strip = .stripInset() + .findRow()
        body.y      += strip
        body.height = Math.max(body.height - strip, 0)
        return body
    }

    mtd gridGap()->f32 => .isMediaScene() ? 2.0 : 1.0

    mtd gridCellRect(scene: *const ViewerScene, index: u64)->Math.Rectangle
    {
        if scene.cellCount() == 1 and scene.views.count <= 1
        {
            return .sceneArea()
        }

        let body = .gridBody()
        if scene.maximized or scene.layout == .Single
        {
            return body
        }

        let grid = scene.dimensions()
        let cols = cast(u64, grid.x)
        let rows = cast(u64, grid.y)
        let col  = index % cols
        let row  = index / cols
        let gap  = .gridGap()

        func trackSpan(cuts: *const SceneTrackCuts, span, split, gap: f32, i, count: u64)->Math.Point
        {
            if count == 1
            {
                return {0, span}
            }

            let room   = Math.max(0, span - cast(f32, count - 1) * gap)
            let offset = cast(f32, i) * gap
            let first  = split ? (i == 0 ? 0 : split) : cuts.fraction(i, count)
            let last   = split ? (i == 0 ? split : 1) : cuts.fraction(i + 1, count)
            return {Math.round(first * room + offset), Math.round(last * room + offset)}
        }

        let split = scene.usesSplit() ? scene.split : 0
        let x     = trackSpan(ref scene.columnCuts, body.width, rows == 1 ? split : 0, gap, col, cols)
        let y     = trackSpan(ref scene.rowCuts, body.height, cols == 1 ? split : 0, gap, row, rows)
        return {body.x + x.x, body.y + y.x, x.y - x.x, y.y - y.x}
    }

    mtd activateFromPointer(child: *Wnd, evt: *MouseEvent)->bool
    {
        let scene = .scene()
        if not scene or (scene.views.count < 2 and not .isTiled()) or evt.button != .Left
        {
            return false
        }

        if .vacancy and evt.kind == .DoubleClick and not (child is Button) and (child == .vacancy or .vacancy.isOwnerOf(child))
        {
            .vacancy.chooseFile()
            return true
        }

        // A cell nobody chose becomes the chosen one; its buttons act on their own.
        for pane, cell in .emptyPanes where pane and pane.isLocallyVisible() and (pane == child or pane.isOwnerOf(child))
        {
            if child is Button
            {
                return false
            }

            .focusVacancy(cell)
            return true
        }

        for view, index in scene.views where view.document and (view.document == child or view.document.isOwnerOf(child))
        {
            let document = view.document

            // A cross closes its pane without first making it the one the keys act on.
            if child == document.paneBar.close or child == cast(maybe *Wnd, document.home.empty?.closePane) or document.explorer != null and child == document.explorer.closeButton
            {
                return false
            }

            .selectView(index)
            if evt.kind != .DoubleClick
            {
                return false
            }

            let content = document.currentView
            let caption = child == document.paneBar
            let frame   = ScenePlayer.from(document).film?.imageView == child
            if child == document or child == content or caption or frame
            {
                .toggleMaximized()
                return true
            }

            break
        }

        return false
    }

    mtd neighbourCell(key: Input.Key)->u64
    {
        let scene = .scene()
        if not scene or (scene.views.count < 2 and not .isTiled())
        {
            return Swag.U64.Max
        }

        let single = scene.maximized or scene.layout == .Single
        let cols   = cast(s64, scene.dimensions().x)
        let index  = cast(s64, single ? scene.active : (.vacancy ? .vacantCell : scene.cellOf(scene.active)))
        var target = index
        switch key
        {
        case .Left where single or cols == 1 or index % cols > 0:         target -= 1
        case .Right where single or cols == 1 or index % cols < cols - 1: target += 1
        case .Up:                                                         target -= cols
        case .Down:                                                       target += cols
        default:                                                          return Swag.U64.Max
        }

        let count = single ? scene.views.count : scene.cellCount()
        return target >= 0 and target < cast(s64, count) ? cast(u64, target) : Swag.U64.Max
    }

    mtd moveView(key: Input.Key, swap: bool)->bool
    {
        let scene = .scene()
        if not scene or
           (scene.views.count < 2 and not .isTiled()) or
           (key != .Left and key != .Right and key != .Up and key != .Down)
        {
            return false
        }

        if .focusOnGrid
        {
            if not swap
            {
                .selectView(scene.active)
            }

            return true
        }

        let cell = .neighbourCell(key)
        if cell == Swag.U64.Max
        {
            return true
        }

        let view = scene.maximized or scene.layout == .Single ? cell : scene.viewInCell(cell)
        if view == Swag.U64.Max
        {
            if swap and not .vacancy
            {
                scene.views[scene.active].cellPlusOne = cell + 1
                .showScene()
                catch .primary.saveState()
            }
            else if not swap
            {
                .focusVacancy(cell)
            }

            return true
        }

        if swap and .vacancy
        {
            scene.views[view].cellPlusOne = .vacantCell + 1
            .focusVacancy(cell)
        }
        else
        {
            if swap
            {
                .swapSceneViews(scene.active, view)
            }

            .selectView(view)
        }

        if swap
        {
            catch .primary.saveState()
        }

        return true
    }
}

impl IWnd for ViewerWorkspace
{
    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged and .tabs != null
        {
            .updateMedia()
            .refreshTabs()
            .comparisonSheet?.refresh()
            .invalidate()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind != .Init or evt.target != me
        {
            evt.accepted = false
            return
        }

        .primary.sendStateEvent(.Init)
        .noticeSlowDriverCache()
        if .indexRestartSession.active
        {
            .restoreIndexRestart()
            return
        }

        let files = #move .startupFiles
        if not .automation and not .primary.smokeRunning and .scenes.isEmpty()
        {
            .scanSavedScenes()
            if not .restoreScan.started
            {
                .restoreScenes(resume: files.isEmpty())
            }
        }

        if not files.isEmpty()
        {
            let selected = .scene()
            .openScene(files.toSlice(), .startupLayout)
            if selected and selected == .scene()
            {
                .resumeScene(false)
            }
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .layoutScene()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let scene = .scene()
        .paintedScene = scene?.recent orelse 0
        if scene and .isTiled() and not .comparisonVisible()
        {
            .paintGridDividers(evt.paintContext.painter, scene)
        }
    }

    mtd impl onAfterPaint(evt: *PaintEvent)
    {
        .paintSceneChrome(evt.paintContext.painter)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if .driverCacheNotice.timer and evt.timer == .driverCacheNotice.timer
        {
            .stopTimer(ref .driverCacheNotice.timer)
            .showDriverCacheNotice()
            return
        }

        if .indexRestart.timer and evt.timer == .indexRestart.timer
        {
            .pollIndexRestart()
            return
        }

        if evt.timer == .mediaTimer
        {
            .synchronizeMedia()
            if .comparisonVisible()
            {
                .comparison!.invalidate()
            }

            return
        }

        if evt.timer == .dropLeaveTimer
        {
            .clearDropHighlight()
            return
        }

        if evt.timer == .dropEdge.timer
        {
            .chooseDropEdge()
            return
        }

        if evt.timer == .maxHintTimer
        {
            .showMaximizedHint(false)
            return
        }

        if evt.timer != .retireTimer
        {
            evt.accepted = false
            return
        }

        for index in reversed(.retiring.count)
        {
            let document = .retiring[index]
            if document.choiceLoad.started and not document.choiceLoad.isDone()
            {
                continue
            }

            if not document.pendingEmpty.isEmpty()
            {
                document.continueStartup()
            }

            if document.choiceLoad.started or not document.pendingEmpty.isEmpty()
            {
                continue
            }

            if document != .primary
            {
                // The closed view can own filesystem calls still running on a worker.
                if document.home.hasPendingWork() or
                   document.information.hasPendingWork() or
                   (document.explorer?.hasPendingWork() orelse false) or
                   (document.privacy.scan.started and not document.privacy.scan.isDone()) or
                   (document.historyCleanup.started and not document.historyCleanup.isDone())
                {
                    continue
                }

                // Closing the file can still refresh the lens until the viewer has retired.
                document.lens.destroy()
                document.destroy()
            }

            .retiring.removeAtOrdered(index)
        }

        if .retiring.isEmpty()
        {
            .stopTimer(ref .retireTimer)
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if .routeSceneKey(evt, me)
        {
            return
        }

        let document = .activeDocument()
        let focused  = .focusedWindow()
        if evt.kind == .Pressed and
           not document.lens.isOpen() and
           focused != document and
           not document.isAncestorOf(focused)
        {
            if let id = document.keyShortcut(evt.modifiers, evt.key)
            {
                document.sendCommandEvent(id)
                return
            }
        }

        evt.accepted = false
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Pressed and evt.button == .Left and .isTiled()
        {
            let scene = unwrap .scene()
            let cell  = .vacantCellAt(scene, .surfaceToLocal(evt.surfacePos))
            if cell != Swag.U64.Max
            {
                .focusVacancy(cell)
                return
            }
        }

        if evt.kind == .Move or evt.kind == .Enter or evt.kind == .Leave
        {
            .trackViewHover(evt)
        }

        evt.accepted = false
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .restoreScan.claim(evt)
        {
            .adoptExplorerTab()
            .finishSceneRestore()
            .layoutScene()
            if .saveAfterRestore
            {
                .saveAfterRestore = false
                catch .primary.saveState()
            }

            return
        }

        evt.accepted = .finishSoundAlignment(evt)
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .indexRestart.clear()
        .alignSound.task.cancel()
        .alignSound.wait()
        for scene in .scenes
        {
            .app().renderer.removeTexture(ref scene!.preview)
        }
    }

    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        evt.accepted = .dropFiles(evt)
    }
}

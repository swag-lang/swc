#global internal
#global namespace Viewers.DiskUsage

using Core, Gui, Pixel

private namespace Action
{
    const Refresh     = "scope.diskUsage.refreshDiskUsage"
    const Pause       = "scope.diskUsage.pauseDiskScan"
    const Stop        = "scope.diskUsage.stopDiskScan"
    const Overview    = "scope.diskUsage.showDiskOverview"
    const Tree        = "scope.diskUsage.showDiskTree"
    const Largest     = "scope.diskUsage.showLargestDiskFiles"
    const Metric      = "scope.diskUsage.changeDiskSize"
    const MapMenu     = "scope.diskUsage.chooseDiskChart"
    const Treemap     = "scope.diskUsage.showDiskTreemap"
    const Sunburst    = "scope.diskUsage.showDiskSunburst"
    const Flame       = "scope.diskUsage.showDiskFlameGraph"
    const Search      = "scope.diskUsage.searchDiskUsage"
    const CloseSearch = "scope.diskUsage.closeDiskSearch"
    const ClearType   = "scope.diskUsage.clearDiskTypeFilter"
    const Duplicates  = "scope.diskUsage.findDiskDuplicates"
    const Export      = "scope.diskUsage.exportDiskReport"
    const Open        = "scope.diskUsage.openDiskSelection"
    const Locate      = "scope.diskUsage.revealDiskSelection"
    const CopyPath    = "scope.diskUsage.copyDiskPath"
}

enum ScanState
{
    Running
    Paused
    Stopped
    Complete
}

struct ListPane
{
    using wnd:  Wnd
    late panel: *Panel
}

struct Panel
{
    using wnd: Wnd

    paths:     Array!{String}
    worker:    Worker
    work:      Viewer.BackgroundLoad!{WorkResult}
    request:   WorkRequest
    projected: Projection
    discarded: Projection
    cleanup:   Swag.Task!{bool}
    executor:  Swag.Executor
    cleaning:  bool

    query:                   Query
    toggles:                 Array!{FolderToggle}
    selected:                DisplayEntry
    hasSelection:            bool
    awaitingFirstProjection: bool
    state:                   ScanState
    cached:                  bool
    restoring:               bool
    upgradePending:          bool
    preview:                 FileIndex.SnapshotInfo
    volumeMetadata:          bool
    folderScan:              bool
    resetPending:            bool
    projectPending:          bool
    resultsPending:          bool
    exportPending:           String
    revealPending:           String
    revealDirectory:         bool
    live:                    LiveState
    livePending:             bool
    liveTimer:               maybe *Timer
    nextPath:                String
    updating:                bool
    requestRevision:         u64
    displayRevision:         u64

    late
    {
        scopeBar:      *Wnd
        sourceLabel:   *Label
        summary:       *Label
        spinner:       *Spinner
        status:        *Label
        selectedPath:  *Label
        filter:        *EditBox
        pause:         *IconButton
        stop:          *IconButton
        refreshButton: *IconButton
        metric:        *ComboBox
        resultsMode:   *Tab
        filesList:     *ListCtrl
        typesList:     *ListCtrl
        clearType:     *IconButton
        map:           *Map
        mapButton:     *IconButton
    }
}

func locationPlugin()->Viewer.LocationPlugin
{
    return {key: "diskusage",
            name: func()->string => texts().ui_Name,
            openName: func()->string => texts().ui_Open,
            chooseName: func()->string => texts().ui_Choose,
            icon: .Histogram,
            attach: ref registerTexts,
            create: ref createLocationView}
}

private func createLocationView(parent: *Wnd, paths: [..] const String)->Viewer.LocationView
{
    let panel = Panel.create(parent, paths)
    return {view: panel,
            retire: func|panel|()->bool => panel.retire(),
            lensSource: func|panel|(entries) { panel.describeActions(entries) },
            commandSource: func|panel|(catalog, label) fail { try panel.registerUsageCommands(catalog, label) },
            refresh: func|panel|() { panel.refresh() }}
}

impl Panel
{
    func create(parent: *Wnd, paths: [..] const String)->*Panel
    {
        with let panel = Wnd.create!{Panel}(parent, "scope.diskUsage")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .padding         = {24, 12, 24, 12}
            .paths.add(paths)
            .worker.paths.add(paths)
        }

        panel.executor.start("Scope Disk Scan", .Background)
        panel.createReadings()
        panel.createScopeBar()
        panel.createStatus()
        panel.createResults()
        panel.focusDelegate = panel.filesList
        panel.refresh()
        return panel
    }

    private mtd createScopeBar()
    {
        .scopeBar = stripFor(me, 32)
        discard addButton(.scopeBar, texts().ui_Overview, Action.Overview, form: .Normal)
        .sourceLabel = addLabel(.scopeBar, "", dock: .Center)
        .sourceLabel.padding.x = 12
        .scopeBar.hide()
    }

    private mtd createReadings()
    {
        let bar = stripFor(me, 56)
        discard addHeaderAction(bar, .Export, texts().ui_Export, Action.Export)
        .refreshButton = addHeaderAction(bar, .Update, texts().ui_Refresh, Action.Refresh)
        .stop          = addHeaderAction(bar, .Stop, texts().ui_Stop, Action.Stop)
        .pause         = addHeaderAction(bar, .Pause, texts().ui_Pause, Action.Pause)
        with .metric = ComboBox.create(bar, {0, 0, 144, 32}, "scope.diskUsage.sizeMetric")
        {
            .dockStyle = .Right
            .margin.z  = 12
            .maxSize.y = 32
            .addItem(texts().ui_Logical)
            .addItem(texts().ui_Allocated)
            .setSelectedIndex(0, notify: false)
            .sigChanged += func|panel = me|(_, index)
            {
                if panel.query.allocated != (index == 1)
                {
                    panel.sendCommandEvent(Action.Metric)
                }
            }
        }

        .summary = addLabel(bar, "", dock: .Center)
        .summary.updateFlags(remove: .SecondaryText)
        .summary.style.setFont(.theme().createDefaultFont(30, .Light), .Regular)
    }

    private mtd createStatus()
    {
        let statusBar = stripFor(me, .themeMetrics().hintLine_Height, .Bottom)
        with .spinner = Spinner.create(statusBar)
        {
            .dockStyle       = .Left
            .backgroundStyle = .Transparent
            .hide()
        }

        .status = addLabel(statusBar, "", dock: .Center, fixed: true)
    }

    private mtd createResults()
    {
        let lanes = SplitterCtrl.create(me)
        lanes.dockStyle = .Center
        let split = SplitterCtrl.create(lanes, vertical: true)
        split.padding.z = 16
        let filePane = Wnd.create!{ListPane}(split)
        filePane.panel = me
        let typePane = Wnd.create!{ListPane}(lanes)
        typePane.panel     = me
        typePane.padding.x = 16
        lanes.addPane(split, 600).minimumSize = 260
        with let types = lanes.addPane(typePane, 302)
        {
            .minimumSize  = 174
            .preserveSize = true
        }

        let mapPane = Wnd.create!{Wnd}(split)
        split.addPane(filePane, 240).minimumSize = 108
        split.addPane(mapPane, 330).minimumSize  = 92
        .createResultToolbar(filePane)
        .createFileList(filePane)
        .createMapPane(mapPane)
        .createTypesPane(typePane)
        .registerKeyShortcut(.Control, .F, Action.Search)
    }

    private mtd createResultToolbar(parent: *Wnd)
    {
        let bar         = stripFor(parent, 40)
        with let search = Viewer.createReadingButton(bar, .Search)
        {
            .dockStyle  = .Right
            .toolTip    = texts().ui_Search
            .sigPressed += func|panel = me|(_) { panel.sendCommandEvent(Action.Search) }
        }

        with .filter = EditBox.create(bar, "", {0, 0, 160, 32}, "scope.diskUsage.searchField")
        {
            .dockStyle = .Right
            .maxSize.y = 32
            .margin.z  = 4
            .setPlaceholder(texts().ui_Search)
            .sigTextChanged += func|panel = me|(_) { panel.changeFilter() }
            .registerKeyShortcut(.None, .Escape, Action.CloseSearch)
            .hide()
        }

        with .resultsMode = Tab.create(bar, id: "scope.diskUsage.resultViews")
        {
            .dockStyle = .Center
            .setForms(.Transparent, .Flat, .None)
            discard .addItem(texts().ui_Tree)
            discard .addItem(texts().ui_Largest)
            discard .addItem(texts().ui_Duplicates)
            .setSelectedIndex(0)
            .sigSelectionChanged += func|panel = me|(_)
            {
                let modes = [ResultMode.Tree, .Largest, .Duplicates]
                let index = panel.resultsMode.selectedIndex
                if index >= modes.count
                {
                    return
                }

                let mode = modes[index]
                if mode != panel.query.mode
                {
                    let commands = [Action.Tree, Action.Largest, Action.Duplicates]
                    panel.sendCommandEvent(commands[index])
                }
            }
        }
    }

    private mtd createMapPane(parent: *Wnd)
    {
        parent.padding.y = 12
        let tools = stripFor(parent, 36)
        with .mapButton = IconButton.createQuiet(tools, Action.MapMenu)
        {
            // The control measures its glyph with its words, so the glyph comes first.
            .dockStyle = .Right
            .maxSize.y = .themeMetrics().quiet_Height
            .setIcon(.theme().icon(.Grid, themeRowIconSize(.themeMetrics())))
            .setQuietText(texts().ui_Treemap)
        }

        addSectionTitle(tools, texts().ui_Map)
        let selection = stripFor(parent, 28, .Bottom)
        selection.margin.y = 8
        .selectedPath      = addLabel(selection, "", dock: .Center, fixed: true)
        .map = Map.create(parent, me)
    }

    private mtd createTypesPane(parent: *ListPane)
    {
        let tools = stripFor(parent, 40)
        with .clearType = IconButton.createQuiet(tools, Action.ClearType, menu: false)
        {
            .dockStyle = .Right
            .maxSize.y = .themeMetrics().quiet_Height
            .setIcon(.theme().icon(.Filter, themeRowIconSize(.themeMetrics())))
            .setQuietText(texts().ui_ClearType)
            .hide()
        }

        addSectionTitle(tools, texts().ui_FileTypes)
        .createTypeList(parent)
    }

    private mtd createFileList(parent: *ListPane)
    {
        with .filesList = ListCtrl.createMultiColumns(parent, {}, "scope.diskUsage.entries")
        {
            .dockStyle = .Center
            .updateFlags(.HotTrack | .Ellipsis | .StretchFirstColumn)
            .setSelectionMode(.Single)
            .setIndentWidth(14)
            .header.form = .Transparent
            .addColumn(texts().ui_NameColumn, 244)
            .header.addColumn(texts().ui_Size, 102, {}, .Right)
            .header.addColumn(texts().ui_Share, 61, {}, .Right)
            .onFillVirtualLine       = ref fillFileRow
            .header.sigColumnClicked += func|panel = me|(_, column)
            {
                panel.sort(column)
            }

            .sigSelectionChanged += func|panel = me|(list)
            {
                if not panel.updating
                {
                    let row = list.focusIndex
                    if row < panel.projected.rows.count
                    {
                        panel.selectEntry(panel.projected.rows[row].entry.id, fromList: true)
                    }
                }
            }

            .sigLeftDoubleClicked += func|panel = me|(_, _)
            {
                panel.activateSelection()
            }

            .sigExpanded += func|panel = me|(_, line)
            {
                panel.toggleRow(line.index)
            }

            .sigCollapsed += func|panel = me|(_, line)
            {
                panel.toggleRow(line.index)
            }

            .sigRightClicked += func|panel = me|(_, point)
            {
                let row = panel.filesList.focusIndex
                if row < panel.projected.rows.count
                {
                    panel.selectEntry(panel.projected.rows[row].entry.id, fromList: true)
                    panel.showSelectionMenu(panel.filesList.listView.localToSurface(point))
                }
            }
        }

        .filesList.sigKeyPressed += func|panel = me|(_, evt)
        {
            if evt.key == .Return
            {
                panel.activateSelection()
                evt.accepted = true
            }
        }
    }

    private mtd createTypeList(parent: *ListPane)
    {
        with .typesList = ListCtrl.createMultiColumns(parent, {}, "scope.diskUsage.types")
        {
            .dockStyle = .Center
            .updateFlags(.HotTrack | .Ellipsis)
            .setSelectionMode(.Single)
            .header.form = .Transparent
            .addColumn(texts().ui_Extension, 84)
            .header.addColumn(texts().ui_Size, 76, {}, .Right)
            .header.addColumn(texts().ui_Files, 72, {}, .Right)
            .onFillVirtualLine       = ref fillTypeRow
            .header.sigColumnClicked += func|panel = me|(_, column)
            {
                let columns = ["Extension", "Size", "Files"]
                if column < columns.count
                {
                    let option = Format.toString("--column=%", columns[column])
                    panel.sendCommandEvent(TypeSortAction, [option.toString()])
                }
            }

            .sigSelectionChanged += func|panel = me|(list)
            {
                let index = list.focusIndex
                if not panel.updating and
                   index < panel.projected.types.count and
                   list.isLineSelected(index)
                {
                    let option = Format.toString("--extension=%", panel.projected.types[index].name)
                    panel.sendCommandEvent(FilterTypeAction, [option.toString()])
                }
            }
        }
    }

    mtd refresh()
    {
        .stopTimer(ref .liveTimer)
        .live                    = .Unavailable
        .livePending             = false
        .cached                  = false
        .restoring               = false
        .upgradePending          = false
        .preview                 = {}
        .volumeMetadata          = false
        .folderScan              = false
        .resetPending            = true
        .awaitingFirstProjection = true
        .query.visibleRoot       = 0
        .resultsPending          = false
        .query.mode              = .Tree
        .toggles.clear()
        .state = .Running
        .clearSelection()
        .filesList.setVirtualCount(0)
        if .work.started
        {
            .work.task.cancel()
        }

        .requestProjection()
        .refreshReadings()
    }

    mtd requestProjection()
    {
        .displayRevision += 1
        .projectPending  = true
        .schedule()
    }

    private mtd schedule()
    {
        if .work.started or .cleaning
        {
            return
        }

        let scan   = .state == .Running
        let follow = .livePending and .state == .Complete
        if not scan and
           not follow and
           not .projectPending and
           not .resultsPending and
           .exportPending.isEmpty() and
           .revealPending.isEmpty()
        {
            return
        }

        .request = {query: .query,
                    reset: .resetPending,
                    scan: scan,
                    live: follow,
                    project: .projectPending,
                    exportPath: #move .exportPending,
                    revealPath: #move .revealPending,
                    revealDirectory: .revealDirectory,
                    toggles: #move .toggles}
        .requestRevision = .displayRevision
        .query.reveal    = false
        .resetPending    = false
        .projectPending  = false
        .livePending     = false
        let panel = me
        .work.start(func|panel|()->WorkResult fail
        {
            // Publish by ownership transfer. Release the previous projection here as it can
            // contain one row for every file matched by the reader's last query.
            panel.discarded = {}
            return try panel.worker.run(ref panel.request)
        }, me, executor: ref .executor)
    }

    private mtd togglePause()
    {
        if .state == .Running
        {
            .state = .Paused
        }
        else if .state == .Paused
        {
            .state = .Running
            .schedule()
        }

        .refreshReadings()
    }

    private mtd stopScan()
    {
        if .state == .Running or .state == .Paused
        {
            // Finish the bounded directory batch already in flight and keep its results.
            .state = .Stopped
            .requestProjection()
        }
        else if .resultsPending
        {
            .showResults(.Tree)
        }

        .schedule()
        .refreshReadings()
    }

    mtd selectEntry(id: u32, fromList = false)
    {
        if .awaitingFirstProjection
        {
            return
        }

        let entry = .projected.entry(id)
        if not entry
        {
            return
        }

        .selected       = deref entry
        .hasSelection   = true
        .query.selected = id
        .query.reveal   = false
        if not fromList
        {
            if .projected.rowIndex.tryFind(id)
            {
                .synchronizeFileSelection()
            }
            else
            {
                .query.reveal = true
                .requestProjection()
            }
        }

        let detail = .selected.failure.isEmpty() ? String.from(.selected.name) :
                     Format.toString("% · %", .selected.name, .selected.failure)
        .selectedPath.setText(detail)
        .selectedPath.toolTip = .selected.path
        .map.invalidate()
    }

    mtd enterDirectory(index: u32)
    {
        if index != 0
        {
            let item = .projected.entry(index)
            if not item or not item.directory
            {
                return
            }
        }

        .query.visibleRoot = index
        .clearSelection()
        .requestProjection()
    }

    mtd clearSelection()
    {
        .query.selected = NoEntry
        .query.reveal   = false
        .hasSelection   = false
        .selectedPath.setText("")
        .selectedPath.toolTip.clear()
        .updating = true
        .filesList.unselectAll()
        .updating = false
    }

    private mtd openSelection()
    {
        if not .hasSelection
        {
            return
        }

        if .selected.directory or not .selected.link
        {
            let option = Format.toString("--path=%", .selected.path)
            .sendCommandEvent(.selected.directory ? ViewerCommands.OpenPlace : ViewerCommands.Open, [option.toString()])
        }
    }

    // Answers a double click or Enter: a folder of the tree opens in place, anything else in Scope.
    private mtd activateSelection()
    {
        if .hasSelection and .selected.directory and .projected.mode == .Tree
        {
            .toggleFolder(.selected.id)
        }
        else
        {
            .sendCommandEvent(Action.Open)
        }
    }

    private mtd toggleRow(row: u32)
    {
        if row < .projected.rows.count
        {
            .toggleFolder(.projected.rows[row].entry.id)
        }
    }

    private mtd toggleFolder(id: u32)
    {
        .toggles.add({id, .projected.mode == .Tree and .projected.filtered})
        .requestProjection()
    }

    // Offers what the Explorer offers for the same file or folder. The analysis is left out: this
    // is already it.
    mtd showSelectionMenu(position: Math.Point)
    {
        if not .hasSelection
        {
            return
        }

        let window = viewerWindowFor(me)
        if .selected.directory
        {
            window.showLocationMenu(.selected.path, position, directory: true, analyze: false)
            return
        }

        let menu = MenuCtrl.createPopup(window, owner: window)
        menu.addItem(Action.Open)
        window.addFileActions(menu, .selected.path)
        setPathMenuArguments(menu, .selected.path)
        discard menu.doModal(position, autoDestroy: true)
    }

    private mtd locateSelection()
    {
        if .hasSelection
        {
            .revealPending   = .selected.path
            .revealDirectory = .selected.directory
            .schedule()
        }
    }

    private mtd describeActions(entries: *Viewer.LensEntries)
    {
        let panel       = me
        let labels      = texts()
        let noSelection = not .hasSelection
        let active      = .state == .Running or .state == .Paused
        discard entries.add(labels.ui_Refresh, .Update, func|panel|() { panel.refresh() }, bindId: Action.Refresh, help: "Start a fresh disk scan for the selected locations.")
        discard entries.add(.state == .Paused ? labels.ui_Resume : labels.ui_Pause, .Pause, func|panel|() { panel.togglePause() }, disabled: not active, bindId: Action.Pause, help: "Pause or resume the active disk scan.")
        discard entries.add(labels.ui_Stop, .Stop, func|panel|() { panel.stopScan() }, disabled: not active and not .resultsPending, bindId: Action.Stop, help: "Stop the active scan or return to the directory tree.")
        discard entries.add(labels.ui_Overview, .ParentFolder, func|panel|() { panel.enterDirectory(0) }, bindId: Action.Overview, help: "Show the combined totals for all scanned locations.")
        discard entries.add(labels.ui_Tree, .Folder, func|panel|() { panel.showResults(.Tree) }, checked: .query.mode == .Tree, bindId: Action.Tree, help: "Browse folders and files within the selected part of the scan.")
        discard entries.add(labels.ui_Largest, .Rows, func|panel|() { panel.showResults(.Largest) }, checked: .query.mode == .Largest, bindId: Action.Largest, help: "List files in descending order of size.")
        discard entries.add(labels.ui_ClearType, .Filter, func|panel|() { panel.clearTypeFilter() }, disabled: not .query.hasTypeFilter, bindId: Action.ClearType, help: "Restore entries hidden by the file type filter.")
        discard entries.add(labels.ui_Search, .Search, func|panel|() { panel.showSearch() }, bindId: Action.Search, help: "Open the field for searching file names and paths.")
        if .filter.isLocallyVisible()
        {
            discard entries.add(labels.ui_CloseSearch, .WndClose, func|panel|() { panel.closeSearch() }, bindId: Action.CloseSearch, help: "Clear the text filter and put focus back in the result list.")
        }

        discard entries.add(panel.mapButton.text(), .Grid, func|panel|() { panel.chooseChart() }, bindId: Action.MapMenu, help: "Choose how the file sizes are represented in the chart.")
        discard entries.add(labels.ui_Treemap, .Grid, func|panel|() { panel.changeChart(.Treemap) }, checked: .map.mode == .Treemap, bindId: Action.Treemap, help: "Show usage as nested rectangles sized by file and folder size.")
        discard entries.add(labels.ui_Sunburst,
                            .Appearance,
                            func|panel|() { panel.changeChart(.Sunburst) },
                            checked: .map.mode == .Sunburst,
                            bindId: Action.Sunburst,
                            help: "Show usage in rings grouped by folder depth.")
        discard entries.add(labels.ui_Flame, .Rows, func|panel|() { panel.changeChart(.Flame) }, checked: .map.mode == .Flame, bindId: Action.Flame, help: "Show usage as stacked rows with the same folder depth.")
        discard entries.add(labels.ui_Duplicates,
                            .Duplicate,
                            func|panel|() { panel.showResults(.Duplicates) },
                            checked: .query.mode == .Duplicates,
                            bindId: Action.Duplicates,
                            help: "Compare file contents and group identical files.")
        discard entries.add(labels.ui_Export, .Export, func|panel|() { panel.chooseExport() }, disabled: not .projected.ready, bindId: Action.Export, help: "Save the scan results to a CSV or JSON report.")
        discard entries.add(.query.allocated ? labels.ui_Allocated : labels.ui_Logical, .Histogram, func|panel|() { panel.toggleMetric() }, bindId: Action.Metric, help: "Switch between logical size and filesystem allocation.")
        discard entries.add(labels.ui_OpenFile, .OpenFile, func|panel|() { panel.openSelection() }, disabled: noSelection, bindId: Action.Open, help: "Open the selected file, or show the selected folder in the Explorer.")
        discard entries.add(labels.ui_Locate, .Folder, func|panel|() { panel.locateSelection() }, disabled: noSelection, bindId: Action.Locate, help: "Reveal the selected file or folder in the system file manager.")
        discard entries.add(labels.ui_CopyPath, .Copy, func|panel|() { Clipboard.setString(panel.selected.path) }, disabled: noSelection, bindId: Action.CopyPath, help: "Copy the full path of the selected entry.")
    }

    private mtd showResults(mode: ResultMode)
    {
        if mode == .query.mode
        {
            return
        }

        .query.mode = mode
        if mode == .Duplicates
        {
            .query.visibleRoot = 0
        }

        .resultsPending = mode != .Tree
        .clearSelection()
        .filesList.setVirtualCount(0)

        .requestProjection()
        .refreshReadings()
    }

    private mtd toggleMetric()
    {
        .query.allocated = not .query.allocated
        .metric.setSelectedIndex(.query.allocated ? 1 : 0, notify: false)
        .requestProjection()
    }

    private mtd retire()->bool
    {
        .stopTimer(ref .liveTimer)
        .livePending = false
        if not .work.retire()
        {
            return false
        }

        if not .cleaning
        {
            .cleaning = true
            let panel = me
            .cleanup.submit(func|panel|()->bool
            {
                panel.worker.saveProgress()
                panel.projected = {}
                panel.discarded = {}
                panel.worker    = {}
                if panel.work.task.isDone()
                {
                    discard catch panel.work.task.take()
                }

                return true
            },
                            .taskNotifier(ref .cleanup),
                            executor: ref .executor)
        }

        return .cleanup.isDone()
    }

    private mtd chooseChart()
    {
        let menu = MenuCtrl.createPopup(.mapButton, owner: me)
        menu.addItem(Action.Treemap)
        menu.addItem(Action.Sunburst)
        menu.addItem(Action.Flame)
        let anchor = .mapButton.surfaceRect()
        discard menu.doModal({anchor.x, anchor.bottom() + 6}, autoDestroy: true)
    }

    private mtd changeChart(mode: MapMode)
    {
        if .map.mode == mode
        {
            return
        }

        .map.mode = mode
        switch #complete mode
        {
        case .Treemap:  .mapButton.setQuietText(texts().ui_Treemap)
        case .Sunburst: .mapButton.setQuietText(texts().ui_Sunburst)
        case .Flame:    .mapButton.setQuietText(texts().ui_Flame)
        }

        .applyLayout()
        .map.refreshTiles()
    }

    private mtd chooseExport()
    {
        if not .projected.ready or .awaitingFirstProjection
        {
            return
        }

        var options: FileDlgOptions
        options.mode        = .CreateFile
        options.title       = texts().ui_Export
        options.initialName = "disk-usage.csv"
        options.filters.add({name: "CSV", extensions: ".csv"})
        options.filters.add({name: "JSON", extensions: ".json"})
        let dialog = FileDlg.create(unwrap .surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            .exportPending = dialog.selectedPath()
            .schedule()
        }
    }
}

private impl IWnd for Panel
{
    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .liveTimer and .state == .Complete and not .cleaning and not fileIndexPaused()
        {
            .livePending = true
            .schedule()
        }
    }

    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = evt.id == FilterTypeAction or evt.id == TypeSortAction
        if evt.accepted
        {
            let arguments = CommandLine.argumentViews(evt.arguments.toSlice())
            catch .runResultCommand(evt.id orelse "", arguments.toSlice())
        }
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .work.claim(evt)
        {
            evt.accepted = false
            return
        }

        let cancelled = .work.task.isCancelled()
        var outcome: WorkResult
        let error     = .work.finishDiagnostic(ref outcome)
        if not cancelled
        {
            .cached         = outcome.cached
            .restoring      = outcome.restoring
            .upgradePending = outcome.upgradePending
            .preview        = outcome.preview
            .volumeMetadata = outcome.volumeMetadata
            .folderScan     = outcome.folderScan
            .live           = outcome.live
            if .displayRevision == .requestRevision
            {
                .resultsPending = outcome.resultsPending
            }

            if not .request.exportPath.isEmpty()
            {
                if outcome.exported
                {
                    Toast.create(me).show(texts().ui_Exported)
                }
                else
                {
                    Toast.create(me).show(outcome.failure.text(), tone: .Failure)
                }
            }

            if not .request.revealPath.isEmpty() and not outcome.revealed
            {
                Toast.create(me).show(texts().ui_RevealFailed, tone: .Failure)
            }

            if error.kind != .None
            {
                .state = .Stopped
                Toast.create(me).show(error.text(), tone: .Failure)
            }
            else if .state == .Running and not .resetPending and not outcome.hasMore
            {
                .state = .Complete
            }

            if outcome.liveWatching and .state == .Complete
            {
                if not .liveTimer
                {
                    .liveTimer = .addTimer(250_ms)
                }
            }
            else
            {
                .stopTimer(ref .liveTimer)
            }

            .livePending = .livePending or (outcome.liveMore and .state == .Complete)
            .nextPath    = #move outcome.path
        }

        if not cancelled and outcome.projection.ready and .displayRevision == .requestRevision
        {
            .discarded               = #move .projected
            .projected               = #move outcome.projection
            .awaitingFirstProjection = false
            .query.visibleRoot       = .projected.root.id
            if outcome.selectionRemoved
            {
                .clearSelection()
            }

            .publishProjection()
        }
        else
        {
            .discarded = #move outcome.projection
        }

        .schedule()
        .refreshReadings()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .liveTimer)
        .work.task.cancel()
        .executor.close()
        .worker.saveProgress()
    }
}

private func stripFor(parent: *Wnd, height: f32, dock = DockStyle.Top)->*Wnd
{
    with let strip = Wnd.create!{Wnd}(parent, "", {0, 0, 0, height})
    {
        .dockStyle       = dock
        .backgroundStyle = .Transparent
    }

    return strip
}

private func addHeaderAction(parent: *Wnd, icon: ThemeIcons, title: string, command: WndId)->*IconButton
{
    let size        = themeRowIconSize(parent.themeMetrics())
    with let button = IconButton.create(parent, parent.theme().icon(icon, size), {0, 0, Viewer.ReadingCellSize, Viewer.ReadingCellSize}, command, flags: .IconOnly | .CenterContent)
    {
        .dockStyle = .Right
        .maxSize.y = Viewer.ReadingCellSize
        .padding   = parent.themeMetrics().action_Padding
        .toolTip   = title
        .setForm(.Rectangle)
    }

    return button
}

private func addButton(parent: *Wnd, title: string, command: WndId, dock = DockStyle.Left, form = PushButtonForm.Flat)->*PushButton
{
    with let button = PushButton.create(parent, title, {}, command, form)
    {
        .dockStyle = dock
        .maxSize.y = 32
        .fitWidthToLabel()
    }

    return button
}

private func addLabel(parent: *Wnd, title: string, dock: DockStyle, fixed = false)->*Label
{
    with let label = Label.create(parent, title, {}, null, .Ellipsis | .SecondaryText)
    {
        .dockStyle = dock
        .setTextAlignment(.Left, .OpticalCenter)
        if fixed
        {
            .style.setFont(parent.theme().createDefaultFontFs(parent.themeMetrics().defaultFixedFontSize), .Regular)
        }
    }

    return label
}

private func addSectionTitle(parent: *Wnd, title: string)
{
    let heading = addLabel(parent, String.toUpper(title), dock: .Center)
    heading.style.setFont(parent.theme().createDefaultFont(11, .SemiBold), .Regular)
}

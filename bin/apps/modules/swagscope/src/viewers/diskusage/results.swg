#global internal
#global namespace Viewers.DiskUsage

using Core, Core.Errors, Gui, Pixel

private struct UsageSummary
{
    logicalBytes:           u64
    allocatedBytes:         u64
    filesWithoutAllocation: u64
    files:                  u64
    failedDirectories:      u64
    partial:                bool
}

private struct FilterOptions
{
    text: String
}

impl Panel
{
    mtd publishProjection()
    {
        .updating = true
        defer .updating = false
        let scroll = .filesList.scrollWnd.scrollPos
        .filesList.setVirtualCount(cast(u32, .projected.rows.count))
        .filesList.scrollWnd.setScrollPos(scroll.x, scroll.y)
        .filesList.header.clearSortIndicator()
        .filesList.header.setSortIndicator(.query.sortColumn, .query.descending ? .Descending : .Ascending)
        if let row = .projected.rowIndex.tryFind(.query.selected)
        {
            .filesList.setFocusedIndex(row.value, ensureVisible: .request.query.reveal)
            .filesList.selectLine(row.value)
        }

        .typesList.setVirtualCount(cast(u32, .projected.types.count))
        .updateTypeSelection()
        .map.refreshTiles()
    }

    mtd refreshReadings()
    {
        let labels  = texts()
        let root    = ref .projected.root
        let measure = .projected.allocated and root.unknownAllocation ? labels.ui_Unknown :
                      displaySize(.projected.allocated ? root.allocated : root.bytes).toString()
        .summary.setText(.projected.ready ? Format.toString(labels.ui_Amount, measure) : "")
        let paths = root.id ? root.path.toString() :
                    .paths.count == 1 ? .paths[0].toString() :
                    Format.toString(labels.ui_Many, .paths.count).toString()
        .summary.toolTip = paths
        .sourceLabel.setText(Path.fileName(paths) orelse paths)
        .sourceLabel.toolTip = paths
        .scopeBar.show(.query.visibleRoot != 0)
        let capacity = .projected.space
        var reading: String
        if capacity.capacity and not root.id
        {
            reading = Format.toString(labels.ui_Capacity, displaySize(capacity.free), displaySize(capacity.capacity))
            if .state == .Complete and not .cached and
               not .projected.failures and
               not root.unknownAllocation and
               not Path.directoryName(.paths[0]) and
               capacity.capacity >= capacity.free and
               capacity.capacity - capacity.free >= root.allocated
            {
                reading += " · "
                reading += Format.toString(labels.ui_Unassigned, displaySize(capacity.capacity - capacity.free - root.allocated))
            }
        }

        var status: String
        switch #complete .state
        {
        case .Running:  status = Format.toString(labels.ui_Scanning, root.files)
        case .Paused:   status = Format.toString(labels.ui_Paused, root.files)
        case .Stopped:  status = Format.toString(labels.ui_Stopped, root.files)
        case .Complete: status = Format.toString(labels.ui_Complete, root.files)
        }

        if .cached and .state == .Complete
        {
            status = Format.toString(labels.ui_Cached, root.files)
        }

        if .projected.failures
        {
            status = Format.toString(labels.ui_Partial, status, .projected.failures)
        }

        if .query.mode == .Duplicates
        {
            if .findingDuplicates
            {
                status = labels.ui_FindingDuplicates
            }
            else if .projected.duplicatesReady
            {
                status = Format.toString(labels.ui_DuplicateGroups, .projected.duplicateGroups, .projected.duplicateSkipped)
            }
        }

        if .state == .Complete
        {
            status += " | "
            status += .volumeMetadata and .folderScan ? labels.ui_MixedScan : .volumeMetadata ? labels.ui_Ntfs : labels.ui_FolderScan
        }

        if .projected.omittedRows
        {
            status += " · "
            status += Format.toString(labels.ui_OmittedRows, .projected.omittedRows)
        }

        if not reading.isEmpty()
        {
            status += " · "
            status += reading
        }

        .status.setText(status)
        .status.toolTip = .nextPath
        .spinner.show(.state == .Running or .findingDuplicates)
        let pauseTitle = .state == .Paused ? labels.ui_Resume : labels.ui_Pause
        if .pause.toolTip != pauseTitle
        {
            .pause.toolTip = pauseTitle
            let icon = .state == .Paused ? ThemeIcons.Play : ThemeIcons.Pause
            .pause.setIcon(.theme().icon(icon, themeRowIconSize(.themeMetrics())))
        }
        .pause.show(.state == .Paused or .state == .Running)
        .stop.show(.state == .Paused or .state == .Running or .findingDuplicates)
        .refreshButton.show(.state == .Complete or .state == .Stopped)
        .metric.setSelectedIndex(.query.allocated ? 1 : 0, notify: false)
        .resultsMode.setSelectedIndex(cast(u32, .query.mode))
    }

    mtd changeFilter()
    {
        .query.text = .filter.text()
        if not .query.text.isEmpty()
        {
            .filter.show()
        }

        .requestProjection()
    }

    mtd showSearch()
    {
        .filter.show()
        .filter.setFocus()
    }

    mtd closeSearch()
    {
        .filter.setText("")
        .filter.hide()
        .filesList.listView.setFocus()
    }

    mtd sort(column: u32)
    {
        let order = column == 2 ? 1 : column
        .query.descending = .query.sortColumn == order ? not .query.descending : order != 0
        .query.sortColumn = order
        .requestProjection()
    }

    mtd synchronizeFileSelection()
    {
        if let index = .projected.rowIndex.tryFind(.query.selected)
        {
            .updating = true
            defer .updating = false
            .filesList.unselectAll()
            .filesList.setFocusedIndex(index.value, ensureVisible: true)
            .filesList.selectLine(index.value)
            .filesList.invalidate()
        }
    }

    mtd synchronizeTypeSelection()
    {
        .updating = true
        defer .updating = false
        .updateTypeSelection()
    }

    private mtd updateTypeSelection()
    {
        .typesList.unselectAll()
        if .query.hasTypeFilter or (.hasSelection and not .selected.directory)
        {
            let ext = .query.hasTypeFilter ? .query.typeFilter : .selected.extension
            if let index = .projected.typeIndex.tryFind(ext)
            {
                .typesList.setFocusedIndex(index.value, ensureVisible: false)
                .typesList.selectLine(index.value)
            }
        }

        .typesList.invalidate()
    }

    mtd selectType(name: string)
    {
        .query.hasTypeFilter = not .query.hasTypeFilter or .query.typeFilter != name
        .query.typeFilter    = name
        .clearType.show(.query.hasTypeFilter)
        .requestProjection()
        .synchronizeTypeSelection()
        .map.invalidate()
    }

    mtd registerUsageCommands(catalog: *Commands.Catalog, label: string) fail
    {
        let summary = Commands.Binding{spec: {name: "scope.diskUsage.readDiskUsageSummary",
                                              title: texts().ui_Name,
                                              description: "Read the visible scan totals, allocation coverage and completion state."},
                                       invoke: func|panel = me|(_, arguments, receive) fail
                                       {
                                           if arguments.count
                                           {
                                               fail BadParameterError{"Reading scan totals takes no arguments"}
                                           }

                                           if receive
                                           {
                                               let root = ref panel.projected.root
                                               try receive(UsageSummary{root.bytes, root.allocated, root.unknownAllocation,
                                                                        root.files, panel.projected.failures,
                                                                        panel.state != .Complete or panel.cached or panel.projected.failures != 0})
                                           }
                                       }}
        let filter = Commands.Binding{spec: {name: "scope.diskUsage.filterDiskUsage",
                                             title: texts().ui_Search,
                                             description: "Change the file name or path filter applied to the scan results.",
                                             argumentHelp: "Use --text with a name or path fragment.",
                                             argumentRequired: true,
                                             argumentType: FilterOptions},
                                      invoke: func|panel = me|(_, arguments, _) fail
                                      {
                                          var options: FilterOptions
                                          discard try CommandLine.parse(ref options, arguments)
                                          panel.filter.setText(options.text)
                                      }}
        let target = Format.toString("scope.diskUsage.%", cast(u64, me))
        try catalog.join(target, label, [summary, filter])
    }
}

func extensionColor(theme: *Theme, name: string)->Color
{
    let label = Format.toString("file%", name)
    let icon  = theme.fileGlyph(label, false, themeRowIconSize(ref theme.metrics))
    return icon.color
}

func fillFileRow(list: *ListCtrl, line: maybe *ListLine, index: u32)
{
    let panel = assume cast(*ListPane, list.parent).panel
    if not line or index >= panel.projected.rows.count
    {
        return
    }

    let row       = ref panel.projected.rows[index]
    let entry     = ref row.entry
    let theme     = panel.theme()
    let dimension = themeRowIconSize(panel.themeMetrics())
    let glyph     = not entry.failure.isEmpty() ? theme.icon(.Warning, dimension) :
                    entry.directory ? theme.icon(.Folder, dimension) : theme.fileGlyph(entry.name, false, dimension)
    let title = row.group ? Format.toString("% · %", row.group, entry.path) :
                entry.directory ? Format.toString("% %", row.expanded ? "⌄" : "›", entry.name) :
                String.from(entry.name)
    line.level = row.depth
    line.setItem(0, title, glyph)
    let allocated = panel.projected.allocated
    let bytes     = allocated ? entry.allocated : entry.bytes
    let total     = allocated ? panel.projected.root.allocated : panel.projected.root.bytes
    let unknown   = allocated and entry.unknownAllocation != 0
    var size      = unknown ? String.from(texts().ui_Unknown) : displaySize(bytes)
    if entry.link
    {
        size = texts().ui_Link
    }
    else if entry.mountPoint
    {
        size = texts().ui_Mount
    }
    else if allocated and entry.sharedAllocation
    {
        size = texts().ui_Shared
    }

    let ink = panel.themeColors().softText
    setReading(line, 1, size, ink)
    setReading(line, 2, not unknown and total ? Format.toString("%{f1}%%", 100.0 * cast(f64, bytes) / cast(f64, total)) : "", ink)
}

func fillTypeRow(list: *ListCtrl, line: maybe *ListLine, index: u32)
{
    let panel = assume cast(*ListPane, list.parent).panel
    if not line or index >= panel.projected.types.count
    {
        return
    }

    let entry = ref panel.projected.types[index]
    let theme = panel.theme()
    var glyph = theme.icon(.Dot, themeRowIconSize(panel.themeMetrics()))
    glyph.color = extensionColor(theme, entry.name)
    line.setItem(0, entry.name.isEmpty() ? texts().ui_NoType : entry.name.toString(), glyph)
    let allocated = panel.projected.allocated
    let size      = allocated and entry.unknownAllocation ? String.from(texts().ui_Unknown) : displaySize(allocated ? entry.allocated : entry.bytes)
    let ink       = panel.themeColors().softText
    setReading(line, 1, size, ink)
    setReading(line, 2, Format.toString("%", entry.files), ink)
}

private func setReading(line: *ListLine, column: u32, text: string, ink: Color)
{
    with let reading = line.setItem(column, text)
    {
        .mono      = true
        .horzAlign = .Right
        .colorFg   = ink
    }
}

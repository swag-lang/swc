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
    live:                   LiveState
}

private struct FilterOptions
{
    #[CommandLine.ArgParams(help: "Part of a name or of a path.")]
    text: String
}

const FilterTypeAction = "scope.diskUsage.filterDiskType"
const FilterTypeHelp   = "Use extension: with a leading dot, or extension:  for files without an extension."
const TypeSortAction   = "scope.diskUsage.sortFileTypes"

struct TypeFilterOptions
{
    #[CommandLine.ArgParams(help: "Extension with its dot, or nothing for the files that have none.")]
    extension: String
}

struct TypeSortOptions
{
    #[CommandLine.ArgParams(help: "Column that orders the file types.")]
    column: TypeSortColumn
}

impl Panel
{
    mtd publishProjection()
    {
        .updating = true
        defer .updating = false
        let scroll = .projected.mode == .discarded.mode ? .filesList.scrollWnd.scrollPos : Math.Point{}
        if .filesList.isVirtual
        {
            .filesList.updateVirtualCount(cast(u32, .projected.rows.count))
        }
        else
        {
            .filesList.setVirtualCount(cast(u32, .projected.rows.count))
        }

        .filesList.scrollWnd.setScrollPos(scroll.x, scroll.y)
        .filesList.header.clearSortIndicator()
        if .projected.mode == .Duplicates
        {
            .filesList.header.updateFlags(remove: .Clickable)
        }
        else
        {
            .filesList.header.updateFlags(.Clickable)
            .filesList.header.setSortIndicator(.query.sortColumn, .query.descending ? .Descending : .Ascending)
        }

        .filesList.unselectAll()
        if let row = .projected.rowIndex.tryFind(.query.selected)
        {
            .filesList.setFocusedIndex(row.value, ensureVisible: .request.query.reveal)
            .filesList.selectLine(row.value)
        }

        .filesList.updateFlags(add: .projected.mode == .Tree ? .ReserveExpandMargin : .None,
                               remove: .projected.mode == .Tree ? .None : .ReserveExpandMargin)
        .filesList.listView.invalidate()

        if .typesList.isVirtual
        {
            .typesList.updateVirtualCount(cast(u32, .projected.types.count))
        }
        else
        {
            .typesList.setVirtualCount(cast(u32, .projected.types.count))
        }

        .typesList.header.clearSortIndicator()
        .typesList.header.setSortIndicator(cast(u32, .query.typeSort), .query.typeDescending ? .Descending : .Ascending)
        .updateTypeSelection()
        .map.refreshTiles()
    }

    mtd refreshReadings()
    {
        let labels    = texts()
        let root      = ref .projected.root
        let usage     = .visibleUsage()
        let allocated = .preview.hasTotals ? .query.allocated : .projected.allocated
        let size      = displaySize(allocated ? usage.allocatedBytes : usage.logicalBytes)
        let measure   = allocated and usage.filesWithoutAllocation ? labels.ui_Unknown :
                        size.toString()
        let ready = .preview.hasTotals or (.projected.ready and not .awaitingFirstProjection)
        .summary.setText(ready ? Format.toString(labels.ui_Amount, measure) : "")
        let many  = Format.toString(labels.ui_Many, .paths.count)
        let paths = root.id ? root.path.toString() :
                    .paths.count == 1 ? .paths[0].toString() :
                    many.toString()
        .summary.toolTip = paths
        .sourceLabel.setText(Path.fileName(paths) orelse paths)
        .sourceLabel.toolTip = paths
        .scopeBar.show(.query.visibleRoot != 0)
        .refreshStatus()
        .spinner.show(.state == .Running or .resultsPending)
        let pauseTitle = .state == .Paused ? labels.ui_Resume : labels.ui_Pause
        if .pause.toolTip != pauseTitle
        {
            .pause.toolTip = pauseTitle
            let icon = .state == .Paused ? ThemeIcons.Play : ThemeIcons.Pause
            .pause.setIcon(.theme().icon(icon, themeRowIconSize(.themeMetrics())))
        }

        .pause.show(.state == .Paused or .state == .Running)
        .stop.show(.state == .Paused or .state == .Running or .resultsPending)
        .refreshButton.show(.state == .Complete or .state == .Stopped)
        .metric.setSelectedIndex(.query.allocated ? 1 : 0, notify: false)
        .resultsMode.setSelectedIndex(cast(u32, .query.mode))
    }

    private mtd refreshStatus()
    {
        let labels = texts()
        let usage  = .visibleUsage()
        let files  = Viewer.groupThousands(.awaitingFirstProjection and not .preview.hasTotals ? 0_u64 : usage.files)
        var scan: String
        switch #complete .state
        {
        case .Running:
            scan = .preview.hasTotals ? Format.toString(labels.ui_Cached, files) :
                   .restoring ? String.from(labels.ui_Restoring) : Format.toString(labels.ui_Scanning, files)

        case .Paused:
            scan = Format.toString(labels.ui_Paused, files)

        case .Stopped:
            scan = Format.toString(labels.ui_Stopped, files)

        case .Complete:
            scan = Format.toString(.cached ? labels.ui_Cached : labels.ui_Complete, files)
        }

        if .state == .Running and .upgradePending
        {
            scan += " · "
            scan += labels.ui_CheckingNtfs
        }
        else if .volumeMetadata or .folderScan
        {
            scan += " · "
            scan += .volumeMetadata and .folderScan ? labels.ui_MixedScan : .volumeMetadata ? labels.ui_Ntfs : labels.ui_FolderScan
        }

        var status = scan
        var empty  = .query.hasFilter() ? labels.ui_NoMatches : labels.ui_Empty
        if .query.mode == .Duplicates
        {
            if .resultsPending or .projected.mode != .Duplicates
            {
                empty = labels.ui_FindingDuplicates
            }
            else if .projected.duplicatesReady
            {
                empty = .projected.duplicateGroups ? labels.ui_NoMatches : labels.ui_NoDuplicates
                if .projected.duplicateGroups
                {
                    status = Format.toString(labels.ui_DuplicateGroups, Viewer.groupThousands(.projected.duplicateGroups))
                }
            }
        }
        else if .query.mode == .Largest and (.resultsPending or .projected.mode != .Largest)
        {
            empty = labels.ui_FindingLargest
        }

        .filesList.setEmptyText(empty)

        let showScanInDetails = status != scan
        if not .awaitingFirstProjection and .projected.failures
        {
            status += " · "
            status += Format.toString(labels.ui_Partial, Viewer.groupThousands(.projected.failures))
        }

        if .state == .Complete and .live == .Stale
        {
            status += " · "
            status += labels.ui_LiveStale
        }

        var details = showScanInDetails ? Format.toString("%\n%", status, scan) : status
        if .state == .Complete and .live != .Following
        {
            if .live == .Stale or .cached
            {
                details += "\n"
                details += labels.ui_CachedHint
            }
        }

        if .query.mode == .Duplicates and .projected.duplicateSkipped
        {
            details += "\n"
            details += Format.toString(labels.ui_DuplicateSkipped, Viewer.groupThousands(.projected.duplicateSkipped))
        }

        if not .awaitingFirstProjection and .projected.omittedRows
        {
            details += "\n"
            details += Format.toString(labels.ui_OmittedRows, Viewer.groupThousands(.projected.omittedRows))
        }

        .appendCapacityDetails(ref details)
        if not .nextPath.isEmpty()
        {
            details += "\n"
            details += .nextPath
        }

        .status.setText(status)
        .status.toolTip = details
    }

    private mtd appendCapacityDetails(details: *String)
    {
        let root     = ref .projected.root
        let capacity = .projected.space
        if .awaitingFirstProjection or not capacity.capacity or root.id
        {
            return
        }

        details.append('\n'_u8)
        details.append(Format.toString(texts().ui_Capacity, displaySize(capacity.free), displaySize(capacity.capacity)))
        if .state == .Complete and
           not .cached and
           not .projected.failures and
           not root.unknownAllocation and
           not Path.directoryName(.paths[0]) and
           capacity.capacity >= capacity.free and
           capacity.capacity - capacity.free > root.allocated
        {
            details.append('\n'_u8)
            details.append(Format.toString(texts().ui_Unassigned, displaySize(capacity.capacity - capacity.free - root.allocated)))
        }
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
        if .query.mode == .Duplicates
        {
            return
        }

        let order = column == 2 ? 1 : column
        .query.descending = .query.sortColumn == order ? not .query.descending : order != 0
        .query.sortColumn = order
        .requestProjection()
    }

    mtd synchronizeFileSelection()
        where ends any ListCtrl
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
        where ends any ListCtrl
    {
        .updating = true
        defer .updating = false
        .updateTypeSelection()
    }

    private mtd updateTypeSelection()
    {
        .typesList.unselectAll()
        if .query.hasTypeFilter
        {
            if let index = .projected.typeIndex.tryFind(.query.typeFilter)
            {
                .typesList.setFocusedIndex(index.value, ensureVisible: false)
                .typesList.selectLine(index.value)
            }
        }

        .typesList.invalidate()
    }

    mtd clearTypeFilter()
    {
        .query.hasTypeFilter = false
        .query.typeFilter.clear()
        .updateTypeFilter()
    }

    private mtd updateTypeFilter()
    {
        .clearType.updateCommandState()
        .clearType.setQuietText(texts().ui_ClearType)
        .clearType.show(.query.hasTypeFilter)
        .synchronizeTypeSelection()
        .requestProjection()
        .map.invalidate()
    }

    private mtd filterType(arguments: [..] const string) fail
    {
        var options: TypeFilterOptions
        let parsed    = try Commands.parse(ref options, arguments)
        let extension = options.extension.toLower()
        if not parsed.isSet(ref options.extension) or not .projected.typeIndex.tryFind(extension)
        {
            fail BadParameterError{"Select an extension present in the file type list"}
        }

        .query.hasTypeFilter = true
        .query.typeFilter    = extension
        if .hasSelection and not .selected.directory and .selected.extension != extension
        {
            .clearSelection()
        }

        .updateTypeFilter()
    }

    mtd runResultCommand(id: string, arguments: [..] const string) fail
    {
        var catalog: Commands.Catalog
        try .registerUsageCommands(ref catalog, .paths[0])
        try catalog.run(.usageTarget(), id, arguments)
    }

    private mtd usageTarget()->String => Format.toString("scope.diskUsage.%", cast(u64, me))

    private mtd const visibleUsage()->UsageSummary
    {
        if .preview.hasTotals
        {
            return {.preview.logicalBytes, .preview.allocatedBytes, .preview.filesWithoutAllocation,
                    .preview.files, .preview.failedDirectories, true, .live}
        }

        let root = ref .projected.root
        return {root.bytes, root.allocated, root.unknownAllocation, root.files, .projected.failures,
                .state != .Complete or .cached or .projected.failures != 0 or .live == .Stale, .live}
    }

    mtd registerUsageCommands(catalog: *Commands.Catalog, label: string) fail
        where ends catalog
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
                                               try receive(panel.visibleUsage())
                                           }
                                       }}
        let filter = Commands.Binding{spec: {name: "scope.diskUsage.filterDiskUsage",
                                             title: texts().ui_Search,
                                             description: "Change the file name or path filter applied to the scan results.",
                                             argumentHelp: "Use text: with a name or path fragment.",
                                             argumentRequired: true,
                                             argumentType: FilterOptions},
                                      invoke: func|panel = me|(_, arguments, _) fail
                                      {
                                          var options: FilterOptions
                                          discard try Commands.parse(ref options, arguments)
                                          panel.filter.setText(options.text)
                                      }}
        let byType = Commands.Binding{spec: {name: FilterTypeAction,
                                             title: texts().ui_FilterType,
                                             description: "Show files with the selected extension in the scan results.",
                                             argumentHelp: FilterTypeHelp,
                                             argumentRequired: true,
                                             argumentType: TypeFilterOptions},
                                      invoke: func|panel = me|(_, arguments, _) fail { try panel.filterType(arguments) }}
        let sortTypes = Commands.Binding{spec: {name: TypeSortAction,
                                                title: texts().ui_SortTypes,
                                                description: "Order the file type table and reverse the direction when the column is selected again.",
                                                argumentHelp: "Use column: with Extension, Size, or Files.",
                                                argumentRequired: true,
                                                argumentType: TypeSortOptions},
                                         invoke: func|panel = me|(_, arguments, _) fail
                                         {
                                             var options: TypeSortOptions
                                             let parsed = try Commands.parse(ref options, arguments)
                                             if not parsed.isSet(ref options.column)
                                             {
                                                 fail BadParameterError{"Sorting file types needs a column"}
                                             }

                                             panel.query.typeDescending = panel.query.typeSort == options.column ?
                                         not panel.query.typeDescending : options.column != .Extension
                                             panel.query.typeSort = options.column
                                             panel.requestProjection()
                                         }}
        try catalog.join(.usageTarget(), label, [summary, filter, byType, sortTypes])
    }
}

func extensionColor(theme: *Theme, name: string)->Color
{
    let label = Format.toString("file%", name)
    let icon  = theme.fileGlyph(label, false, themeRowIconSize(ref theme.metrics))
    return icon.color
}

func fillFileRow(list: *ListCtrl, line: maybe *ListLine, index: u32)
    where ends line.items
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
    var title = String.from(entry.name)
    if panel.projected.mode != .Tree
    {
        let directory = Path.directoryName(entry.path) orelse ""
        title = row.group ? Format.toString("% · % · %", row.group, entry.name, directory) :
                Format.toString("% · %", entry.name, directory)
    }
    else if entry.directory
    {
        line.forceExpandMark = row.expandable
        line.expanded        = row.expanded
    }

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
    where ends line.items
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

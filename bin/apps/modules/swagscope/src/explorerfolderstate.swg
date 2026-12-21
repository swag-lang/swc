using Core, Gui

// One location's presentation, including an archive's internal folder.
struct ExplorerFolderState
{
    path:            String
    folder:          String
    mode:            ExplorerMode = .Auto
    forced:          bool
    board:           ExplorerBoard
    artwork:         ExplorerArtworkSource = .Online
    kind:            ExplorerKindFilter
    additionalKinds: u32
    sortColumn:      u32
    descending:      bool
    showTileCaption: bool         = true
    query:           String
    selected:        String
    scroll:          Math.Point
    columns:         ExplorerColumns     // The Details columns; a state saved before they were chosen keeps the default set.
}

impl ExplorerFolderState
{
    mtd const matches(path, folder: string)->bool => Path.equals(.path, path) and .folder == folder

    func capture(explorer: *Explorer)->ExplorerFolderState
    {
        with var result: #returntype
        {
            .path            = explorer.listing.path
            .folder          = explorer.folder
            .mode            = explorer.modeChoice
            .forced          = explorer.forced
            .board           = explorer.forcedBoard
            .artwork         = explorer.artworkSource
            .kind            = explorer.kindFilter
            .additionalKinds = explorer.additionalKindFilters
            .sortColumn      = explorer.sortColumn
            .descending      = explorer.descending
            .showTileCaption = explorer.showTileCaption
            .columns         = explorer.columns
            .query           = explorer.filter.text()
            let tiles = explorer.isThumbnailView()
            if explorer.window.isPendingDestroy
            {
                // The scroll controls may already have lost their viewport when the session is saved.
                .scroll = tiles ? explorer.lastGridScroll : explorer.lastListScroll
            }
            else
            {
                let scroll = tiles ? explorer.scroll : explorer.list.scrollWnd
                .scroll = scroll.scrollPosition()
            }

            if explorer.selected < explorer.entries.count
            {
                .selected = explorer.entries[explorer.selected].path
            }
        }

        return result
    }

    mtd const apply(explorer: *Explorer)
    {
        explorer.modeChoice            = cast(u32, .mode) < ExplorerModeValues.count ? .mode : .Auto
        explorer.forced                = .forced
        explorer.forcedBoard           = cast(u32, .board) < ExplorerBoardValues.count ? .board : .Grid
        explorer.artworkSource         = cast(u32, .artwork) < ExplorerArtworkSourceValues.count ? .artwork : .Online
        explorer.kindFilter            = cast(u32, .kind) < ExplorerKindFilterValues.count ? .kind : .All
        explorer.additionalKindFilters = .additionalKinds
        if explorer.kindFilter != .All
        {
            explorer.additionalKindFilters &= ~explorer.kindFilterBit(explorer.kindFilter)
        }

        explorer.sortColumn      = .sortColumn < ExplorerColumnValues.count and explorerColumnSortable(ExplorerColumnValues[.sortColumn]) ? .sortColumn : 0
        explorer.descending      = .descending
        explorer.showTileCaption = .showTileCaption
        explorer.setColumns(.columns.normalized(), remember: false)
        explorer.filter.setText(.query, notify: false)
        if explorer.window.isExploring()
        {
            explorer.window.searchBox.setText(.query, notify: false)
        }
    }

    // Selection is restored only if it still belongs to the filtered listing.
    mtd const restorePosition(explorer: *Explorer)
    {
        for index, row in explorer.shown where not .selected.isEmpty() and explorer.entries[index].path == .selected
        {
            explorer.selected = index
            if not explorer.isThumbnailView()
            {
                explorer.list.setFocusedIndex(cast(u32, row), ensureVisible: false)
                explorer.list.selectLine(cast(u32, row))
            }
        }

        let scroll = explorer.isThumbnailView() ? explorer.scroll : explorer.list.scrollWnd
        scroll.setScrollPos(.scroll.x, .scroll.y)
        explorer.showMediaInfo()
    }
}

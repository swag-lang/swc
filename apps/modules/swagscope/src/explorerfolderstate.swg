using Core, Gui

// One location's presentation, including an archive's internal folder.
struct ExplorerFolderState
{
    path:            String
    folder:          String
    mode:            s32          = cast(s32, ExplorerMode.Auto)     // An `ExplorerMode`, or a number a former version saved.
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

    // A query looking below the folder, and where the folder stood before it.
    below:          bool
    hasReturn:      bool
    returnSelected: String
    returnScroll:   Math.Point
}

impl ExplorerFolderState
{
    mtd const matches(path, folder: string)->bool => Path.equals(.path, path) and .folder == folder

    // Returns the saved choice. The list of names, which was zero, became the details.
    mtd const savedMode()->ExplorerMode
    {
        if .mode == 0
        {
            return .Details
        }

        for mode in ExplorerModeValues where cast(s32, mode) == .mode
        {
            return mode
        }

        return .Auto
    }

    func capture(explorer: *Explorer)->ExplorerFolderState
    {
        with var result: #returntype
        {
            .path            = explorer.listing.path
            .folder          = explorer.folder
            .mode            = cast(s32, explorer.modeChoice)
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
            .below           = explorer.search.below
            .hasReturn       = explorer.search.hasReturn
            .returnSelected  = explorer.search.returnSelected
            .returnScroll    = explorer.search.returnScroll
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
        explorer.modeChoice            = .savedMode()
        explorer.forced                = .forced
        explorer.forcedBoard           = cast(u32, .board) < ExplorerBoardValues.count ? .board : .Grid
        explorer.artworkSource         = cast(u32, .artwork) < ExplorerArtworkSourceValues.count ? .artwork : .Online
        explorer.kindFilter            = cast(u32, .kind) < ExplorerKindFilterValues.count ? .kind : .All
        explorer.additionalKindFilters = .additionalKinds
        if explorer.kindFilter != .All
        {
            explorer.additionalKindFilters &= ~explorer.kindFilterBit(explorer.kindFilter)
        }

        explorer.sortColumn = validSortColumn(.sortColumn)
        explorer.descending = .descending
        if not .below
        {
            explorer.forgetLocationSort()
        }

        explorer.search.below          = .below
        explorer.search.queried        = not .query.isEmpty()
        explorer.search.hasReturn      = .hasReturn
        explorer.search.returnSelected = .returnSelected
        explorer.search.returnScroll   = .returnScroll
        explorer.showTileCaption       = .showTileCaption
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

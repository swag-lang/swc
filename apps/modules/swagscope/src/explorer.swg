#global internal

using Core, Gui, Pixel, Video

private func thumbnailCacheLimit()->u64 => Hardware.itemShare(128, 512 * 512 * 4)

// Places uses an empty history entry, independent of the page's window visibility.
func explorerHistoryShowsPlaces(history: *const NavigationHistory)->bool
{
    return history.index < history.entries.count and history.entries[history.index].isEmpty()
}

// The original values keep their serialized identities in saved folder views.
enum ExplorerMode { Names, Details, Small, Medium, Large, Auto, Tree }

// Whether the foot reads the room left on the volume. Tests turn it off: the room is the machine's.
var g_ExplorerReadsFreeSpace = true

const SortOptions = [ViewerCommands.SortName, ViewerCommands.SortType, ViewerCommands.SortSize,
                     ViewerCommands.SortModified]

// The orders only the listing of an archive offers.
const ArchiveSortOptions = [ViewerCommands.SortPacked, ViewerCommands.SortMethod, ViewerCommands.SortPermissions]
enum ExplorerKindFilter { All, Videos, Images, Audio, Documents, Subtitles, Archives, Folders }
enum ExplorerArtworkSource { Online, Local }

// Whether the tree lists files: by what follows it, or as the reader chose.
enum TreeFilesChoice { Automatic, Shown, Hidden }
const ExplorerModeValues:          [6] ExplorerMode          = [.Names, .Details, .Small, .Medium, .Large, .Auto]
const ExplorerKindFilterValues:    [8] ExplorerKindFilter    = [.All, .Videos, .Images, .Audio, .Documents, .Subtitles, .Archives, .Folders]
const ExplorerArtworkSourceValues: [2] ExplorerArtworkSource = [.Online, .Local]

// The shape the tiles of a folder take, read from what most of it holds.
enum ExplorerBoard
{
    Grid        // Anything: one even grid, with wide cells for folders of films.
    Posters     // Films: upright posters.
    Covers      // Music: square covers, the album then who made it and when.
    Album       // One album: the cover large, then its tracks.
}

const ExplorerBoardValues: [4] ExplorerBoard = [.Grid, .Posters, .Covers, .Album]

// Width over height of a tile's picture: a page for a folder of documents, a screen for a folder
// that is mostly films.
const ExplorerTilePreviewAspect: f32 = 0.8
const ExplorerFilmPreviewAspect: f32 = 16.0 / 9.0
const ExplorerFilmTileAspect:    f32 = 9.0 / 16.0

private struct ExplorerListingSummary
{
    board:         ExplorerBoard
    previewAspect: f32 = ExplorerTilePreviewAspect
    boardFiles:    u64
    films:         u64
    tracks:        u64
    weight:        u64
    albumFolders:  u64
    albums:        u64
    hasMedia:      bool
    oneAlbum:      bool
}

// Returns the title of a track from its file name: without its extension and without the
// number and separator a ripper writes before it.
func trackTitle(name: string)->String
{
    let stem = Path.fileNameWithoutExtension(name) orelse name
    var at   = 0_u64
    while at < stem.count and Latin1.isDigit(stem[at])
    {
        at += 1
    }

    if at == 0 or at == stem.count
    {
        return String.from(stem)
    }

    while at < stem.count and (stem[at] == ' ' or stem[at] == '-' or stem[at] == '.' or stem[at] == '_')
    {
        at += 1
    }

    return String.from(stem[at to])
}

// Writes a duration the way players do: hours only when there are some, minutes and seconds always.
// Writes a length on the information sheet: a film's as hours and minutes, as under its poster,
// anything shorter as minutes and seconds.
func sheetDuration(seconds: u64)->String
{
    if seconds < 3600
    {
        return formatDuration(seconds)
    }

    let minutes = Format.toString("%{02}", (seconds / 60) % 60)
    return Format.toString(appStrings().explore_Length, seconds / 3600, minutes)
}

func formatDuration(seconds: u64)->String
{
    let hours   = seconds / 3600
    let minutes = (seconds / 60) % 60
    if hours
    {
        return Format.toString("%:%{02}:%{02}", hours, minutes, seconds % 60)
    }

    return Format.toString("%:%{02}", minutes, seconds % 60)
}

// Returns the number of days from the civil epoch to `time`'s date, to count days between dates.
func explorerCivilDay(time: Time.DateTime)->s64
{
    let month = cast(s64, time.month)
    let year  = cast(s64, time.year) - (month <= 2 ? 1 : 0)
    let era   = (year >= 0 ? year : year - 399) / 400
    let yoe   = year - era * 400
    let doy   = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + cast(s64, time.day) - 1
    let doe   = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146097 + doe
}

// Writes a local file time in the current interface language and date order. The past week reads
// as days, the way a reader remembers it: yesterday, then the name of the day.
func explorerFileTime(time, now: Time.DateTime, language: string)->String
{
    let days = explorerCivilDay(now) - explorerCivilDay(time)
    if days == 0
    {
        return time.toString(.TimeIsoHm)
    }

    if days == 1
    {
        return Format.toString(appStrings().explore_DateYesterday, time.toString(.TimeIsoHm))
    }

    if days > 1 and days < 7
    {
        let names = Tokenize.split(appStrings().explore_DateWeekdays, ';'_rune)
        return Format.toString(appStrings().explore_DateSameYear, names[cast(u64, time.dayOfWeek())], time.toString(.TimeIsoHm))
    }

    let months = Tokenize.split(appStrings().explore_DateMonths, ';'_rune)
    let month  = months[time.month - 1]
    let date   = language == "fr" ? Format.toString("% %", time.day, month) : Format.toString("% %", month, time.day)
    if time.year == now.year
    {
        return Format.toString(appStrings().explore_DateSameYear, date, time.toString(.TimeIsoHm))
    }

    return Format.toString(appStrings().explore_DateOtherYear, date, time.year)
}

// Returns the duration a thumbnail is labelled with, in seconds, or zero when it carries none.
func thumbnailDuration(image: *const Image)->u64
{
    for ref record in image.metadata where record.isTag(cast([..] const u8, Viewer.ThumbnailDurationTag))
    {
        return catch StrConv.toU64(cast(string, record.toSlice())) orelse 0
    }

    return 0
}

struct ExplorerTemporary
{
    file:       String
    title:      String
    archive:    String
    parentFile: String
    record:     u64
    child:      Viewers.Archive.VirtualChild
    external:   bool     // An external application may still need the prepared copy.
}

// Owns exploration independently of the file currently being viewed.
//
// The cell header holds, on one line, the navigation of its own history, the path, a chip per
// active filter, the View button, the pin toggle and the search glyph that opens the filename
// field in place. A quiet foot under the listing counts what it holds and what is chosen. The
// online media choices — everything else is an entry of the window's lens, and the item chosen
// is described in the window's sheet.
#[Swag.ReflectPublic]
struct Explorer
{
    using wnd: Wnd

    late
    {
        window:        *ViewerWindow
        header:        *Wnd
        tools:         *StackLayoutCtrl
        address:       *PathBar
        title:         *Label
        status:        *Label
        failure:       *ViewerErrorView
        extractAll:    *IconButton
        modeMenu:      *IconButton       // Opens the Explorer's view options.
        sortButton:    *IconButton       // Opens the sort choices for the tiles.
        viewButton:    *IconButton       // Names the view in force and opens the choice of views.
        paneForm:      *PaneSelector     // Tree, Folder or File.
        linkButton:    *IconButton       // The link of the pane, which starts its foot.
        moreButton:    *IconButton       // The other actions of the pane, among them adding one.
        closeButton:   *IconButton       // Closes the pane.
        searchButton:  *IconButton
        kindChip:      *ExplorerChip
        queryChip:     *ExplorerChip     // The name looked for.
        scopeChip:     *ExplorerChip     // Says the query looks below the folder.
        foot:          *Wnd
        footLabel:     *Label
        footSpace:     *Label     // The room left on the volume, at the end of the foot.
        openLink:      *IconButton
        compareLink:   *IconButton
        stopLink:      *IconButton
        skippedLink:   *IconButton     // Opens the places a search did not enter.
        emptyBelow:    *IconButton     // The two ways out of an empty filter result.
        emptyClear:    *IconButton
        emptyReveal:   *IconButton
        filter:        *EditBox
        list:          *ListCtrl
        archiveHeader: *Header
        scroll:        *ScrollWnd
        grid:          *ExplorerGrid
    }

    lockMark:              maybe *IconButton     // Says the folder is read in private.
    storeMark:             maybe *IconButton     // Says the folder is a File Store.
    readButton:            maybe *IconButton     // Goes back to reading the document listed here.
    detailNameWidth:       f32
    buildingColumns:       bool     // The header is being filled: it must not be filled again from inside.
    density:               ExplorerDensity       = .Full     // What the width of the cell last had room for.
    columnsRoom:           f32     // The width of the page the Details columns were fitted to.
    narrowedNameWidth:     f32     // The width the name was narrowed to for want of room, or zero.
    jump:                  ExplorerNameJump
    placesPage:            maybe *ViewerHome
    layingHeader:          bool
    filterOpen:            bool     // Whether the filename field stands open in the header.
    nameFilterStatus:      ViewerRegexSearchStatus
    factChips:             Array!{*ExplorerChip}     // One for each criterion of the query but its name, in its order.
    footCount:             String     // What the listing counts, before its weight or its selection.
    freeSpaceFolder:       String     // The folder `freeSpace` was read for.
    freeSpace:             u64        // The room left on the volume of `freeSpaceFolder`, zero when unknown.
    folderTree:            maybe *ExplorerFolderTree
    treeMode:              bool
    viewPicture:           maybe *ExplorerViewPicture
    treeFiles:             TreeFilesChoice
    treeFile:              String     // The file last chosen in the tree.
    placesActive:          bool
    mode:                  ExplorerMode          = .Medium     // The layout currently shown.
    modeChoice:            ExplorerMode          = .Auto       // The reader's choice for this location.
    history:               NavigationHistory
    listing:               ExplorerListing
    listingRevision:       u64
    entries:               Array!{ExplorerEntry}
    sortOrder:             Array!{u64}
    shown:                 Array!{u64}
    groups:                Array!{ListSection}     // How the order cuts `shown`, empty when it does not.
    folder:                String
    requested:             String
    requestedFolder:       String
    listingMatchesRequest: bool                  = true     // The current rows belong to the requested location.
    load:                  ExplorerListingLoad
    details:               ExplorerListingDetails
    durations:             ExplorerDurations
    replaced:              ExplorerReplacedListing
    search:                ExplorerSearch
    late loadingSpinner:   *Spinner
    loadingTimer:          maybe *Timer
    loadingWantedSince:    u64
    loadingShownSince:     u64
    watchTimer:            maybe *Timer
    folderSizeRevision:    u64                   = Swag.U64.Max
    watchRefreshAt:        u64
    watchDebounce:         u64                   = 400_000     // Microseconds a change waits for its writer to finish.
    watchReload:           bool
    refreshPending:        bool
    dragSource:            maybe *Wnd
    dragOrigin:            Math.Point
    dragPath:              String
    draggingFile:          bool
    dragEntry:             u64                   = Swag.U64.Max
    dragListing:           u64
    previews:              Array!{*ExplorerPreview}     // Stable task storage while the runtime owns each preview.
    generation:            u64
    selectedFiles:         ExplorerSelection
    selected:              u64                   = Swag.U64.Max
    readerFiles:           Array!{String}     // What [[visibleFiles]] returns, once something asks.
    readerFilesDirty:      bool
    pendingOpen:           u64                   = Swag.U64.Max
    pendingOpenAction:     maybe WndId
    temporaryFiles:        Array!{ExplorerTemporary}
    openingSource:         ExplorerSource
    sourceStep:            u64
    cached:                Array!{u64}
    sortColumn:            u32
    descending:            bool
    columns:               ExplorerColumns
    shownColumns:          Array!{u32}     // The `ExplorerColumn` of each header column, in order.
    columnWidths:          [ExplorerColumnValues.count] f32     // What each column was last given, kept while it is hidden.
    archiveColumnWidths:   [6] f32         // What the reader gave each archive column; zero follows the page.
    kindFilter:            ExplorerKindFilter
    additionalKindFilters: u32     // Other file kinds included with `kindFilter`.
    filterCriteriaValid:   bool                  = true
    artworkSource:         ExplorerArtworkSource = .Online
    showTileCaption:       bool                  = true
    menuPaths:             Array!{String}
    previewSettings:       String
    previewEpoch:          u64
    previewPalette:        ThumbnailPalette
    previewAspect:         f32                   = ExplorerTilePreviewAspect     // Shape of the tiles, chosen from what the listing holds.
    listingBoardValue:     ExplorerBoard         = .Grid
    extraction:            ArchiveExtraction
    verification:          Viewers.Archive.ZipVerification
    verificationReady:     bool
    cacheClear:            ExplorerCacheClear
    clearingCaches:        bool
    cacheRoot:             String
    toast:                 maybe *Toast
    forcedBoard:           ExplorerBoard     // The board the view menu forces, when `forced`.
    forced:                bool
    holdsMedia:            bool     // Whether the page shows films or albums, whose pictures may come from online.
    restoredView:          ExplorerFolderState
    restoringView:         bool
    lastListScroll:        Math.Point
    lastGridScroll:        Math.Point
    folderVisitOpen:       bool
    privateView:           bool     // A private visit stays transient until the location is entered again.
}

// Returns the glyph of the kinds of file `filter` keeps.
func kindFilterIcon(filter: ExplorerKindFilter)->ThemeIcons
{
    switch filter
    {
    case .Videos:    return .FileVideo
    case .Images:    return .FileImage
    case .Audio:     return .FileAudio
    case .Documents: return .File
    case .Subtitles: return .Outline
    case .Archives:  return .FileArchive
    case .Folders:   return .Folder
    default:         return .File
    }
}

impl Explorer
{
    // The air between a pane and its edges, the same at every width: a pane fills the room it has.
    const PageMargin = 12.0

    // The size the title of an album is set in.
    const TitleFontSize    = 36_u32
    const MinTitleFontSize = 28_u32

    // The header is one line: its controls and its field are 28 high, centred in 36. The foot
    // under the listing is one quiet line, the row the reading line of a viewer cell is.
    const HeaderHeight = 36.0
    const ControlSize  = 28.0
    const ControlGap   = 2.0     // Air between two controls of the header line: `action_Gap`, the one gap of the chart.
    const FieldHeight  = 28.0
    const FootHeight   = ViewerReadingLine.Height
    const HeaderGap    = 8.0      // Air between two groups of the header line.
    const PathGap      = 88.0     // Air the path keeps after it, besides `HeaderGap`, before it shows an ancestor.
    const PathFieldGap = 48.0     // The same air before the filter field and the chips, which belong to the path.
    const CrumbMinimum = 63.0     // The least the path keeps before it ellipsizes away.

    // With chips standing, the path may squeeze further, and a chip squeezes to a stub before it goes.
    const ChipCrumbMinimum = 56.0
    const ChipMinimum      = 56.0
    const ChipGap          = 6.0

    // What a hidden item keeps of its ink when it is listed.
    const HiddenOpacity = 0.5_f32

    // The least the name column keeps when "Fit to Width" squeezes the others.
    const MinimumNameWidth = 160.0_f32

    func create(parent: *Wnd, window: *ViewerWindow)->*Explorer
    {
        with let result = Wnd.create!{Explorer}(parent, "scope.explorer")
        {
            .dockStyle       = .Center
            .backgroundStyle = .View
            .window          = window
        }

        with result.emptyBelow = IconButton.createQuiet(result, menu: false)
        {
            .wndFlags   |= .TopMost
            .sigPressed += func|result|(_) { discard result.window.runCommand(ViewerCommands.SearchBelow) }
            .hide()
        }

        with result.emptyClear = IconButton.createQuiet(result, menu: false)
        {
            .wndFlags   |= .TopMost
            .sigPressed += func|result|(_) { discard result.window.runCommand(ViewerCommands.ClearFilter) }
            .hide()
        }

        with result.emptyReveal = IconButton.createQuiet(result, menu: false)
        {
            .wndFlags   |= .TopMost
            .sigPressed += func|result|(_) { discard result.window.runCommand(ViewerCommands.HiddenItems) }
            .hide()
        }

        with result.loadingSpinner = Spinner.create(result)
        {
            .backgroundStyle = .Transparent
            .wndFlags        |= .TopMost | .Disabled
            .hide()
        }

        result.createHeader()
        result.registerKeyShortcut(.None, .Oem2, ViewerCommands.Find)

        // The tiles draw from the cell edge, so the sheet steps in by the air a cell keeps, and
        // its pictures line up with the title above them.
        let sheetMargin = PageMargin - ExplorerGrid.CellInset
        with result.archiveHeader = Header.create(result)
        {
            .dockStyle   = .Top
            .form        = .Transparent
            .padding.x   = ExplorerGrid.CellInset
            .padding.z   = ExplorerGrid.CellInset
            .ruleInset   = ExplorerGrid.CellInset
            .itemPadding = ExplorerGrid.ArchiveCellInset
            for column in ArchiveColumnValues
            {
                let right = column == .Packed or column == .Size or column == .Modified
                .addColumn(archiveColumnTitle(column), align: right ? .Right : .Left)
            }

            .sigColumnClicked += func|result|(_, position)
            {
                let column = cast(u32, ArchiveColumnValues[position])
                result.sortBy(column, result.sortColumn == column and not result.descending)
            }

            .sigLayoutChanged += func|result|(_)
            {
                result.grid.adoptArchiveColumns()
            }

            .hide()
        }

        with result.list = ListCtrl.createMultiColumns(result)
        {
            .dockStyle       = .Center
            .backgroundStyle = .View
            .margin          = Math.Vector4{sheetMargin, 0, sheetMargin, 0}
            .updateFlags(.Ellipsis | .HotTrack)
            if result.window.workspace
            {
                .setSelectionMode(.Multi)
            }

            .sigSelectionChanged += func|result|(list)
            {
                if list.focusIndex < result.shown.count
                {
                    result.selected = result.shown[list.focusIndex]
                    result.showMediaInfo()
                    result.requestPreview()
                }
            }

            .onFillVirtualLine = func(list, line, row)
            {
                if not line
                {
                    return
                }

                let explorer = unwrap list.ancestorByType!{Explorer}()
                let index    = explorer.shown[row]
                let entry    = ref explorer.entries[index]

                // Mark the linked row without overriding the glyph's kind color.
                if explorer.isLinkedEntry(entry)
                {
                    line.colorBk = explorer.themeColors().fileTile_SelectedBk
                }

                let item = line.setItem(0, entry.name, explorer.entryIcon(index))
                if entry.isHidden()
                {
                    let faint = explorer.themeColors().faintText
                    item.colorFg    = faint
                    item.icon.color = faint
                }

                if explorer.mode == .Details
                {
                    explorer.fillDetailCells(line, entry)
                }
            }

            .sigLeftDoubleClicked += func|result|(_, point)
            {
                let list = result.list
                let row  = list.rowAt(list.listView.localToSurface(point))
                if row < result.shown.count
                {
                    result.activate(result.shown[row])
                }
            }

            .sigRightClicked += func|result|(_, point)
            {
                let list = result.list
                result.showEntryMenu(list.hotIndex, list.listView.localToSurface(point))
            }

            .sigKeyPressed += func|result|(_, evt)
            {
                if evt.key == .Return and evt.modifiers.has(.Control)
                {
                    result.openInNewTab(result.selected)
                    evt.accepted = true
                }
                else if evt.key == .Return
                {
                    result.openSelection()
                    evt.accepted = true
                }
            }
        }

        result.list.listView.hookOnEvent = func|result|(source, evt)->bool
        {
            if evt is ResizeEvent and result.mode == .Names
            {
                result.fitNameColumn()
            }
            else if evt is ResizeEvent
            {
                result.fitDetailColumns()
            }

            if evt is MouseEvent as mouse
            {
                return result.handleFileDrag(source, mouse)
            }

            return false
        }

        result.list.header.updateFlags(.Movable)
        result.list.header.sigColumnMoved += func|result|(_, position, place)
        {
            if position < result.shownColumns.count
            {
                result.moveColumn(ExplorerColumnValues[result.shownColumns[position]], place)
            }
        }

        result.list.header.sigColumnClicked += func|result|(_, position)
        {
            if position < result.shownColumns.count
            {
                let column = result.shownColumns[position]
                result.sortBy(column, result.sortColumn == column and not result.descending)
            }
        }

        for column in ExplorerColumnValues
        {
            result.columnWidths[cast(u32, column)] = explorerColumnWidth(column)
        }

        result.buildColumns()

        with result.scroll = Wnd.create!{ScrollWnd}(result)
        {
            .dockStyle = .Center
            .margin    = Math.Vector4{sheetMargin, 0, sheetMargin, 0}
            .updateFlags(.DisableHorizontal)
            .sigScrollPositionChanged += func|result|(_, _, position)
            {
                if not result.window.isPendingDestroy
                {
                    result.lastGridScroll = position
                }

                result.archiveHeader.scrollPos.x = position.x
                result.archiveHeader.invalidate()
                result.prioritizeVisible()
            }
        }

        result.list.scrollWnd.sigScrollPositionChanged += func|result|(_, _, position)
        {
            if not result.window.isPendingDestroy
            {
                result.lastListScroll = position
            }
        }

        with result.grid = result.scroll.createView!{ExplorerGrid}()
        {
            .explorer        = result
            .backgroundStyle = .View
            .focusPolicy     = .Tab
        }

        with result.failure = ViewerErrorView.create(result, "", .Folder)
        {
            .dockStyle = .Center
            .margin    = Math.Vector4{PageMargin, 0, PageMargin, 0}
            .hide()
        }

        result.retranslate()
        result.previews.add(Memory.new!{ExplorerPreview}())
        result.applyMode(.Medium)
        return result
    }

    // Builds the header line, from the navigation of the cell to the search glyph, and the foot
    // under the listing; the location is the path inside the line.
    private mtd createHeader()
    {
        let theme    = me.theme()
        let iconSize = themeRowIconSize(me.themeMetrics())
        with .header = Wnd.create!{Wnd}(me, Math.Rectangle{0, 0, 0, HeaderHeight}, "scope.explorer.header")
        {
            .dockStyle       = .Top
            .backgroundStyle = .Transparent
            .padding         = Math.Vector4{PageMargin, 0, PageMargin, 0}
        }

        with let line = Wnd.create!{Wnd}(.header)
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
        }

        .paneForm = PaneSelector.create(line, .window)

        with .address = PathBar.create(line, "scope.explorer.address")
        {
            .focusPolicy                = .Click
            configurePanePath(.breadcrumb, me.paneForm.home)
            .position.height            = ControlSize
            .sigNavigate                += func|explorer = me|(_, path)
            {
                explorer.navigateBreadcrumb(path)
            }

            .sigEditFinished += func|explorer = me|(_)
            {
                explorer.focusContent()
            }

            .breadcrumb.sigFillMenu += func|explorer = me|(_, index, menu)
            {
                explorer.fillBreadcrumbMenu(index, menu)
            }

            .breadcrumb.sigFillOverflowMenu += func|explorer = me|(_, menu)
            {
                menu.addItem(ViewerCommands.TreeMode)
                menu.addItem(ViewerCommands.CopyLocation)
                explorer.addPaneMenuItems(menu)
            }

            .breadcrumb.hookOnEvent = func|explorer = me|(_, evt)
            {
                if evt is MouseEvent as mouse
                {
                    if mouse.kind == .Released and mouse.button == .Right
                    {
                        explorer.showBreadcrumbMenu(mouse.surfacePos)
                        return true
                    }

                    return explorer.window.dragPathLevel(explorer.address, mouse)
                }

                return false
            }

            .edit.hookOnEvent = func|explorer = me|(_, evt)
            {
                if evt is KeyEvent as key where key.kind == .Pressed and key.key == .Return
                {
                    explorer.submitAddress()
                    return true
                }

                return false
            }

            .edit.sigTextChanged += func|explorer = me|(_)
            {
                explorer.clearAddressError()
            }

            .edit.sigFocusLost += func|explorer = me|(_)
            {
                explorer.clearAddressError()
            }
        }

        // A chip stands for each filter in force; pressing it lifts that filter.
        with .kindChip = ExplorerChip.create(line)
        {
            .sigCleared += func|view = me|(_) { view.setKindFilter(.All) }
        }

        with .scopeChip = ExplorerChip.create(line)
        {
            .sigCleared += func|view = me|(_) { view.setSearchBelow(false) }
        }

        with .queryChip = ExplorerChip.create(line)
        {
            .sigCleared += func|view = me|(_) { discard view.removeCriterion(view.queryChip.text) }
        }

        // The tools stand at the end of the line: the extraction of an archive, the View button
        // and the search glyph.
        with .tools = StackLayoutCtrl.create(line, .Left, {0, 0, 0, 0})
        {
            .backgroundStyle = .Transparent
            .spacing         = ControlGap
        }

        with .status = Label.create(.tools, "", {0, 0, 0, ControlSize}, null, .SecondaryText)
        {
            .layoutSpec.alignY = .Center
            .style.setFont(theme.createDefaultFontFs(12), .Regular)
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
            .setTextAlignment(.Right, .OpticalCenter)
            .hide()
        }

        // Retain the folder query while the shared editor is used by an open document.
        with .filter = EditBox.create(line,
                                      "",
                                      {0, 0, ViewerWindow.SearchNoOptionsFieldWidth, FieldHeight},
                                      flags: .ClearButton | .ReleaseFocusOnEnterOrEscape)
        {
            .dockStyle = .Center
            .setForm(.Transparent)
            .setIcon(theme.icon(.Search, iconSize))
            .setPlaceholder(appStrings().ui_FilterFiles)
            .toolTip = appStrings().explore_FilterSyntax
            .hide()
            .sigTextChanged += func|view = me|(_)
            {
                view.applyQuery()
                view.layoutTools()
            }

            .sigSubmitted += func|view = me|(_)
            {
                view.focusContent()
            }

            .sigCancelled += func|view = me|(_)
            {
                view.filter.setText("")
                view.focusContent()
            }
        }

        // Use the same glyph as the archive menu.
        with .extractAll = IconButton.createQuiet(.tools, ViewerCommands.ExtractAll, menu: false)
        {
            .layoutSpec.alignY = .Center
            .updateFlags(add: .IconOnly)
            .setIcon(theme.icon(.Download, iconSize))
            .resize(ControlSize, ControlSize)
            .hide()
        }

        with .searchButton = IconButton.createQuiet(.tools, menu: false)
        {
            .layoutSpec.alignY = .Center
            .setIcon(theme.icon(.Search, iconSize))
            .resize(ControlSize, ControlSize)
            .toolTip    = appStrings().ui_FilterFiles
            .sigPressed += func|view = me|(_) { view.toggleFilter() }
        }

        with .moreButton = IconButton.createQuiet(.tools, menu: false, id: "scope.pane.more")
        {
            .layoutSpec.alignY = .Center
            .setIcon(me.window.scopeIcon(.PaneMenu, iconSize))
            .resize(ControlSize, ControlSize)
            .updateFlags(add: .IconOnly)
            .sigPressed += func|view = me|(_) { view.window.showPaneMenu(view.moreButton) }
        }

        with .closeButton = IconButton.createQuiet(.tools, menu: false, id: "scope.pane.close")
        {
            .layoutSpec.alignY = .Center
            .setIcon(theme.icon(.WndClose, iconSize))
            .resize(ControlSize, ControlSize)
            .updateFlags(add: .IconOnly)
            .sigPressed += func|view = me|(_)
            {
                if view.window.workspace
                {
                    view.window.workspace.closeDocument(view.window)
                }
                else
                {
                    view.window.closeFile()
                }
            }
        }

        // The breadcrumb names the folder: the title stays hidden and only holds the location's
        // name.
        with .title = Label.create(line, "", {}, null, .Ellipsis)
        {
            .style.setFont(theme.createDefaultFont(TitleFontSize, .Bold), .Regular)
            .setTextAlignment(.Left, .Bottom)
            .hide()
        }

        .createFoot()
    }

    // Shows the filter of the listing and gives it the keyboard.
    mtd revealFilter()
    {
        .window.showSearch()
    }

    // Shows the listing presentation and its thumbnail options in one compact sheet.
    mtd showModeMenu()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        .createViewOptionsSheet().doModal(.modeMenu, autoDestroy: true)
    }

    mtd createViewOptionsSheet()->*OptionSheet.View
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me =>
            OptionSheet.View.create(.modeMenu, func|view = me|(page) { view.describeViewOptions(page) }, owner: me)

    // Chooses the entry at `row` alone and brings it into view, whatever the listing shows.
    mtd revealRow(row: u64)
    {
        if row >= .shown.count
        {
            return
        }

        if .list.isLocallyVisible()
        {
            .list.unselectAll()
            .list.setFocusedIndex(cast(u32, row))
            .list.selectLine(cast(u32, row))
            .selected = .shown[row]
            .showMediaInfo()
        }
        else
        {
            .grid.select(row)
        }
    }

    // Shows the order choices of the listing under the sort anchor.
    mtd showSortMenu()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let sheet = OptionSheet.View.create(.sortButton, func|view = me|(page) { view.describeSortOptions(page) }, owner: me)
        sheet.doModal(.sortButton, autoDestroy: true)
    }

    // Shows the choice of views under the view anchor.
    mtd showViewMenu()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let sheet = OptionSheet.View.create(.viewButton, func|view = me|(page) { view.describeModeOptions(page) }, owner: me)
        sheet.doModal(.viewButton, autoDestroy: true)
    }

    mtd describeModeOptions(page: *OptionSheet.Page)
    {
        for id in ViewerCommands.ModeOptions
        {
            page.addCommand(id, .window)
        }
    }

    // The wording of the view command in force.
    mtd chosenViewName()->String
    {
        for id in ViewerCommands.ModeOptions
        {
            let state = .window.sendComputeCommandStateEvent(id)
            if state.updatedFields.has(.Checked) and state.checked
            {
                return String.from(state.updatedFields.has(.LongName) ? state.longName : state.name)
            }
        }

        return String.from(.viewName())
    }

    mtd describeSortOptions(page: *OptionSheet.Page)
    {
        let window = .window
        for id in SortOptions
        {
            let column = sortColumnOf(id)
            page.addChoice(sortCommandName(column), .sortColumn == column, func|window, id|() { window.sendCommandEvent(id) })
        }

        for id in ArchiveSortOptions where .listing.isArchive
        {
            let column = sortColumnOf(id)
            page.addChoice(sortCommandName(column), .sortColumn == column, func|window, id|() { window.sendCommandEvent(id) })
        }

        page.addToggle(appStrings().cmd_SortDescending,
                       .descending,
                       func|window|(descending)
                       {
                           window.sendCommandEvent(descending ? ViewerCommands.SortDescending : ViewerCommands.SortAscending)
                       },
                       icon: .theme().icon(.ChevronDown, themeRowIconSize(.themeMetrics())))
    }

    mtd sortLabel()->string => explorerColumnTitle(SortColumnValues[.sortColumn])

    mtd sortDirectionIcon()->Icon => .theme().icon(.descending ? .ChevronDown : .ChevronUp, .themeMetrics().chevron_Size)

    mtd describeViewOptions(page: *OptionSheet.Page)
    {
        let text = appStrings()
        let size = themeRowIconSize(.themeMetrics())

        // What the foot has no room for leads the sheet.
        if not .viewButton.isLocallyVisible()
        {
            page.addCommandLink(text.explore_View, ViewerCommands.ModeOptions, .window, .window.explorerModeIcon(.treeMode ? .Tree : .mode))
        }

        if .treeMode
        {
            page.addCommand(ViewerCommands.HiddenItems, .window)
            page.addCommand(ViewerCommands.Refresh, .window, accented: false)
            return
        }

        if .mode != .Details and not .sortButton.isLocallyVisible()
        {
            page.addLink(.sortLabel(), "", func|view = me|(choices) { view.describeSortOptions(choices) }, icon: .sortDirectionIcon())
        }

        if .isThumbnailView() or .resizesColumns()
        {
            page.addHeading(text.explore_SectionLayout)
        }

        if .isThumbnailView() and not .listing.isArchive
        {
            page.addLink(text.explore_Organization,
                         .viewName(),
                         func|view = me|(choices)
                         {
                             for id in ViewerCommands.Boards
                             {
                                 choices.addCommand(id, view.window)
                             }
                         },
                         icon: .theme().icon(.Grid, size))
        }

        if .showsMedia()
        {
            page.addCommandLink(text.explore_ArtworkSection, ViewerCommands.Artwork, .window, .theme().icon(.FileImage, size))
        }

        if .isThumbnailView()
        {
            page.addCommand(ViewerCommands.ThumbnailCaptions, .window)
        }

        if .showsColumns()
        {
            page.addLink(text.explore_Columns,
                         "",
                         func|view = me|(choices)
                         {
                             for id in ViewerCommands.Columns
                             {
                                 choices.addCommand(id, view.window)
                             }

                             choices.addCommand(ViewerCommands.ColumnsFit, view.window)
                             choices.addCommand(ViewerCommands.ColumnsReset, view.window)
                         },
                         icon: .theme().icon(.Columns, size))
        }
        else if .resizesColumns()
        {
            page.addCommand(ViewerCommands.ColumnsFit, .window, accented: false)
            page.addCommand(ViewerCommands.ColumnsReset, .window, accented: false)
        }

        page.addHeading(text.explore_SectionShown)
        page.addCommandLink(text.explore_FilterByType, ViewerCommands.KindFilters, .window, .theme().icon(.Filter, size))
        page.addCommand(ViewerCommands.HiddenItems, .window)

        page.addHeading(text.explore_SectionFolder)
        page.addCommand(ViewerCommands.PinFolder, .window, accented: false)
        page.addCommand(ViewerCommands.Refresh, .window, accented: false)
        if .listing.isArchive and not .listing.archive.isDebian()
        {
            page.addCommand(ViewerCommands.ExtractAll, .window, accented: false)
        }
    }

    // Reports whether the page lists files in columns the reader can choose. The listing of an
    // archive has columns of its own.
    mtd showsColumns()->bool => .mode == .Details and not .listing.isArchive

    // Reports whether the page lists files in columns the reader can resize.
    mtd resizesColumns()->bool => .mode == .Details

    mtd setTileCaption(show: bool)
    {
        if .showTileCaption == show
        {
            return
        }

        .showTileCaption = show
        .grid.toolTip    = ""
        .grid.refreshLayout()
        .prioritizeVisible()
    }

    // Reports whether the thumbnails show films or music, whose illustrations may come from
    // online. The choice holds in every arrangement, an even grid included, because the films
    // and the albums of the page take their pictures from it whatever shape their tiles have.
    mtd showsMedia()->bool => .holdsMedia and .isThumbnailView() and not .listing.isArchive

    mtd setArtworkSource(source: ExplorerArtworkSource)
    {
        if .artworkSource == source
        {
            return
        }

        .artworkSource = source
        .refreshQuietMenus()
        .refreshPreviewSettings()
        .fill()
    }

    // Forces the shape of the tiles to `board`, or without `forced` gives it back to what the
    // folder holds.
    mtd forceBoard(forced: bool, board = ExplorerBoard.Grid)
    {
        let musicArtwork = .showsMusicArtwork()
        .forced      = forced
        .forcedBoard = board
        if .mode == .Names or .mode == .Details
        {
            .setMode(.Medium)
        }
        else
        {
            .refreshMusicArtwork(musicArtwork)
            .fill()
        }
    }

    private mtd showsMusicArtwork()->bool
    {
        let board = .listingBoard()
        return .mode == .Names or .mode == .Details or board == .Covers or board == .Album
    }

    private mtd refreshMusicArtwork(previous: bool)
    {
        if previous == .showsMusicArtwork() or .previewSettings.isEmpty()
        {
            return
        }

        for ref entry in .entries where albumAudio(entry.viewerFileName())
        {
            .retirePreviews()
            break
        }
    }

    // Writes the chosen kind on its menu so the active filter stays visible.
    mtd filterKindName()->String
    {
        let text  = appStrings()
        var count = Swag.countOnes(.additionalKindFilters)
        if .kindFilter != .All
        {
            count += 1
        }

        if count > 1
        {
            return String.from(Format.toString(text.explore_FilterCount, count))
        }

        switch .kindFilter
        {
        case .Videos:    return text.explore_FilterVideos
        case .Images:    return text.explore_FilterImages
        case .Audio:     return text.explore_FilterAudio
        case .Documents: return text.explore_FilterDocuments
        case .Subtitles: return text.explore_FilterSubtitles
        case .Archives:  return text.explore_FilterArchives
        case .Folders:   return text.explore_FilterFolders
        default:         return text.explore_FilterAll
        }
    }

    mtd setKindFilter(filter: ExplorerKindFilter)
    {
        if filter == .All
        {
            if not .hasKindFilter()
            {
                return
            }

            .kindFilter = .All
            .additionalKindFilters = 0
        }
        else if .isKindFilterEnabled(filter)
        {
            let bit = .kindFilterBit(filter)
            if .kindFilter == filter
            {
                .kindFilter = .All
                for candidate in ExplorerKindFilterValues where candidate != .All and
                                                                (.additionalKindFilters & .kindFilterBit(candidate)) != 0
                {
                    .kindFilter = candidate
                    .additionalKindFilters &= ~.kindFilterBit(candidate)
                    break
                }
            }
            else
            {
                .additionalKindFilters &= ~bit
            }
        }
        else if .kindFilter == .All
        {
            .kindFilter = filter
        }
        else
        {
            .additionalKindFilters |= .kindFilterBit(filter)
        }

        .refreshQuietMenus()
        .fill()
    }

    mtd kindFilterBit(filter: ExplorerKindFilter)->u32 => 1_u32 << (cast(u32, filter) - 1)

    mtd isKindFilterEnabled(filter: ExplorerKindFilter)->bool =>
        filter == .All ? not .hasKindFilter() : .kindFilter == filter or (.additionalKindFilters & .kindFilterBit(filter)) != 0

    mtd hasKindFilter()->bool => .kindFilter != .All or .additionalKindFilters != 0

    private mtd matchesFileKind(key: string, icon: ThemeIcons, filter: ExplorerKindFilter)->bool
    {
        switch filter
        {
        case .Videos:    return icon == .FileVideo
        case .Images:    return icon == .FileImage
        case .Audio:     return icon == .FileAudio
        case .Subtitles: return key == "subtitle"
        case .Archives:  return icon == .FileArchive
        case .Documents: return icon == .FileCode or (icon == .File and key != "binary")
        default:         return false
        }
    }

    // Sorts the published entries by index so selection, active jobs and cached tiles keep their identity.
    mtd sortBy(column: u32, descending: bool)
    {
        if .sortColumn == column and .descending == descending
        {
            return
        }

        .sortColumn = column
        .descending = descending
        if .load.started
        {
            .refreshQuietMenus()
            return
        }

        .sortPublishedEntries()
        .refitDetailColumns()
        .updateSortIndicators()
        .fill()
    }

    private mtd refreshFolderSizes()->bool
    {
        if .privateView or
           .search.active or
           .listing.isArchive or
           .listing.isFileStore or
           .showingPlaces()
        {
            return false
        }

        return refreshIndexedFolderSizes(.listing.path, .entries.toSlice(), ref .folderSizeRevision)
    }

    mtd sortPublishedEntries()
    {
        .sortOrder = explorerSortOrder(.entries.toSlice(), .sortColumn, .descending, ref .listing.archive)
    }

    mtd updateSortIndicators()
    {
        let direction = .descending ? HeaderSortDirection.Descending : .Ascending
        .list.header.clearSortIndicator()

        // A layout raised while the header is being filled comes here with columns still missing.
        // Whoever fills it sets the marker again once it is whole.
        for column, position in .shownColumns where column == .sortColumn and position < .list.header.items.count
        {
            .list.header.setSortIndicator(cast(u32, position), direction)
        }

        .archiveHeader.clearSortIndicator()
        for column, position in ArchiveColumnValues where cast(u32, column) == .sortColumn
        {
            .archiveHeader.setSortIndicator(cast(u32, position), direction)
        }
    }

    // Updates the localized header controls and filter chips.
    mtd refreshQuietMenus()
    {
        let text = appStrings()
        .modeMenu.toolTip     = text.explore_View
        .searchButton.toolTip = text.ui_FilterFiles
        .extractAll.toolTip = text.cmd_ExtractAll
        .window.refreshExplorerCaption()

        .layoutTools()
    }

    // Names what the page shows: the list it is, or the shape of its thumbnails.
    mtd viewName()->string
    {
        let text = appStrings()
        switch .mode
        {
        case .Names:   return text.explore_Names
        case .Details: return text.explore_Details
        default:       break
        }

        switch .listingBoard()
        {
        case .Posters: return text.board_Posters
        case .Covers:  return text.board_Covers
        case .Album:   return text.explore_Album
        default:       return text.board_Grid
        }
    }

    // Returns the name of the explored location, as the page title and the window title show it.
    mtd locationName()->String
    {
        if not .showingPlaces() and .listing.isFileStore and .listingMatchesRequest
        {
            return .listing.fileStorePath.count ?
                   .listing.fileStorePath[0].name : appStrings().explore_FileStore
        }

        let location = .locationText()
        var trimmed  = location.toString()
        while trimmed.count > 1 and trimmed[trimmed.count - 1] == '/'_u8
        {
            trimmed = trimmed[0 until trimmed.count - 1]
        }

        return Path.fileName(trimmed) orelse trimmed
    }

    // Reports whether the chosen item is a piece of music the reader may match by hand.
    mtd canChooseMusic()->bool => .selected < .entries.count and
                                  .window.onlineMusic and
                                  not .listing.isArchive and
                                  not .entries[.selected].directory and
                                  (Path.hasExtension(.entries[.selected].path, ".mp3") or Path.hasExtension(.entries[.selected].path, ".flac"))

    // Returns the displayed directory while its Explorer visit is still open.
    mtd const recentFolder()->string
    {
        if .folderVisitOpen and
           not .showingPlaces() and
           .listingMatchesRequest and
           not .listing.isArchive and
           not .privateView
        {
            return .listing.path.toString()
        }

        return ""
    }

    mtd rememberRecentFolder()
    {
        let folder = .recentFolder()
        if folder.count
        {
            .window.rememberExplored(folder, listed: true)
        }
    }

    // Shows or hides the listing. With `animated`, it arrives like a page the reader comes back
    // to, or fades out.
    mtd setShown(visible: bool, rememberFolder = true, animated = false)
    {
        if not visible
        {
            if rememberFolder
            {
                .rememberRecentFolder()
            }

            .clearFileDrag()
        }

        .folderVisitOpen = visible

        // A hidden Explorer keeps its queued events: the end of a listing or a preview it still
        // waits for must reach it, or the load would read as running once the page shows again.
        if not visible
        {
            .window.leavePage(me, animated)
        }
        else if not .isLocallyVisible()
        {
            if animated
            {
                .window.enterPage(me, back: true)
            }
            else
            {
                .window.showPageStill(me)
            }
        }

        .updateFolderSpinner(Time.monotonicMicroseconds())
        .window.registerKeyShortcut(.None, .F5, visible ? ViewerCommands.Refresh : ViewerCommands.Reload)
        .updateWatchTimer()
        .window.updateSearchAvailability()
        if visible
        {
            .showMediaInfo()
            .requestPreview()
            .warmListingIndex()
        }
    }

    private mtd warmListingIndex()
    {
        if .folderVisitOpen and
           not .showingPlaces() and
           .listingMatchesRequest and
           not .listing.path.isEmpty() and
           not .privateView and
           not .listing.isArchive and
           not .listing.isFileStore
        {
            warmFileIndex(.listing.path)
        }
    }

    // Reports what the location holds, or why it holds nothing, on the foot of the listing.
    mtd setStatus(text: string, listing = false)
    {
        .status.setText(text)
        .status.position.width = Math.ceil(.status.itf.measureContent({}).x)

        // A listing writes its foot once the rows it holds are known.
        if not listing
        {
            .footCount.clear()
            .refreshFoot()
        }

        .layoutTools()
        .window.refreshTitle()
    }

    mtd showListingFailure(error: string)
    {
        let entering = not .failure.isLocallyVisible()
        .failure.setReason(error)
        .failure.show()
        if entering
        {
            discard .app().animator.fadeIn(.failure, Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds))
        }
        .refreshListingVisibility()
        .setStatus("")
        .updateFolderSpinner(Time.monotonicMicroseconds())
    }

    mtd refreshMediaOptions()
    {
        .previewAspect = .listingPreviewAspect()
        .grid.refreshLayout()
        .refreshPreviewSettings()
        .requestPreview()
        .grid.invalidate()
    }

    mtd chooseMusic()
    {
        if .selected >= .entries.count
        {
            return
        }

        let selected   = .selected
        let generation = .generation
        let previous   = .window.privacy.selectedMusicId(ref .entries[selected])
        let dialog     = .createMusicChoiceDialog(previous)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        if generation != .generation or selected != .selected or selected >= .entries.count
        {
            return
        }

        let answer = dialog.text()
        let text   = Latin1.trim(answer.toString())
        if text.count and not validMusicId(text)
        {
            .setStatus(appStrings().explore_InvalidMusicId)
            return
        }

        .window.privacy.rememberMusicChoice(ref .entries[selected], String.toLower(text), .listing.isArchive ? .listing.path.toString() : .entries[selected].path.toString())
        .retirePreviews()
        .requestPreview()
    }

    mtd createMusicChoiceDialog(previous: string)->*EditDlg
        where ends any Surface
    {
        return EditDlg.createSingleLine(unwrap .window.surface, {title: appStrings().explore_ChooseMusic,
                                                                 message: appStrings().explore_ChooseMusicHelp,
                                                                 text: previous})
    }

    // Describes the chosen item again in the window's sheet, when the sheet is showing.
    mtd showMediaInfo()
    {
        .refreshFoot()
        if not .window.infoSheet.isLocallyVisible()
        {
            return
        }

        .window.refreshInformation()
    }

    // Opens the window's sheet on the chosen item.
    mtd showInformation()
    {
        .window.keepInformation(true)
        .window.openInformation()
    }

    // Returns whether the selected filesystem item is the file now shown by the window.
    mtd describesFile(path: string)->bool
    {
        if .listing.isArchive or .selected >= .entries.count
        {
            return false
        }

        var selectedPath = String.from(.entries[.selected].path)
        Path.normalize(ref selectedPath)
        return Path.equals(selectedPath, path)
    }

    // Plays what is chosen: an album from its first track, a piece of music with the folder
    // after it.
    mtd playChosen()
    {
        if .grid.board == .Album
        {
            .playAlbum(false)
            return
        }

        if .grid.board != .Covers or .selected >= .entries.count
        {
            return
        }

        .window.setPlayMode(.Folder)
        let entry = ref .entries[.selected]
        if not entry.albumTrack.isEmpty()
        {
            .window.queueFile(entry.albumTrack)
            return
        }

        .activate(.selected)
    }

    // Opens the first track of the album, or one drawn by chance with the folder played in
    // shuffle, every track once before any comes again.
    mtd playAlbum(shuffle: bool)
    {
        if shuffle
        {
            .window.setPlayMode(.Shuffle)
        }

        for index in .shown
        {
            let entry = ref .entries[index]
            if entry.directory or entry.readName(ref .window.index).icon != .FileAudio
            {
                continue
            }

            .activate(index)
            return
        }
    }

    // Asks where to extract, then extracts the whole archive into a folder named after it there,
    // or, without `all`, the chosen member or folder of the archive right there.
    mtd chooseExtraction(all: bool)
    {
        if not .listing.isArchive or .listing.archive.isDebian() or .extraction.started
        {
            return
        }

        if not all and (.selected >= .entries.count or .entries[.selected].archiveLink)
        {
            return
        }

        let revision = .listingRevision
        let selected = .selected

        with var options: FileDlgOptions
        {
            .mode  = .SelectFolder
            .title = all ? appStrings().cmd_ExtractAll : appStrings().cmd_Extract
            .state = ref me.window.fileDlgState
        }

        let dialog = FileDlg.create(unwrap .window.surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        if .listingRevision != revision or (not all and .selected != selected)
        {
            return
        }

        let chosen = dialog.selectedPath()
        if all
        {
            let name = Path.fileNameWithoutExtension(.logicalPath(.listing.path)) orelse "archive"
            .extractTo(Path.combine(chosen, name), all: true)
        }
        else
        {
            .extractTo(chosen, all: false)
        }
    }

    // Extracts into `target`: the whole archive with `all`, else the chosen member or folder.
    mtd extractTo(target: string, all: bool)
    {
        if not .listing.isArchive or .listing.archive.isDebian() or .extraction.started
        {
            return
        }

        var members: Array!{Viewers.Archive.ZipEntry}
        var strip:   String
        if all
        {
            members = .listing.archive.entries
        }
        else
        {
            if .selected >= .entries.count
            {
                return
            }

            let entry = ref .entries[.selected]
            strip = .folder
            if entry.directory
            {
                for ref member in .listing.archive.entries where Utf8.startsWith(member.path, entry.path)
                {
                    members.add(deref member)
                }
            }
            else if entry.archiveIndex < .listing.archive.entries.count
            {
                members.add(.listing.archive.entries[entry.archiveIndex])
            }
        }

        .extraction.start(.listing.path, #move members, strip, target, me)
    }

    // Says how the extraction went, in a toast over the page.
    private mtd finishExtraction()
    {
        .extraction.wait()
        let text = appStrings()
        if not .toast
        {
            .toast = Toast.create(me, "scope.explorer.toast")
        }

        if not .extraction.error.isEmpty()
        {
            .toast.show(text.explore_ExtractFailed, .extraction.error, .Failure)
            return
        }

        var message: String
        if .extraction.written == 1
        {
            message = String.from(text.explore_ExtractedOne)
        }
        else
        {
            message = Format.toString(text.explore_Extracted, .extraction.written)
        }

        if .extraction.kept
        {
            message = Format.toString(text.explore_ExtractedKept, message, .extraction.kept)
        }

        let archiveText = Viewers.Archive.texts()
        if .extraction.linksSkipped == 1
        {
            message = Format.toString(archiveText.ui_SkippedOneLink, message)
        }
        else if .extraction.linksSkipped
        {
            message = Format.toString(archiveText.ui_SkippedLinks, message, .extraction.linksSkipped)
        }

        .toast.show(message, .extraction.target)
    }

    // Gives the keyboard to the listing, in whichever form it is shown.
    mtd focusContent()
    {
        if .treeMode
        {
            .folderTree!.list.setFocus()
        }
        else if .showingPlaces()
        {
            .placesPage!.setFocus()
        }
        else if .list.isLocallyVisible()
        {
            .list.setFocus()
        }
        else
        {
            .grid.setFocus()
        }
    }

    mtd retranslate()
    {
        let text = appStrings()
        .folderTree?.retranslate()
        if .showingPlaces()
        {
            .placesPage?.retranslate()
            .updateBreadcrumb()
        }

        .failure.retranslate()
        .showMediaInfo()
        .filter.setPlaceholder(text.ui_FilterFiles)
        .filter.toolTip    = text.explore_FilterSyntax
        .address.breadcrumb.toolTip = text.cmd_EditLocation
        .kindChip.toolTip  = text.explore_ClearFilter
        .scopeChip.toolTip = text.explore_SearchFolder
        .queryChip.toolTip = text.explore_ClearFilter
        for chip in .factChips
        {
            chip.toolTip = text.explore_ClearFilter
        }

        .filter.setIcon(.theme().icon(.Search, themeRowIconSize(.themeMetrics())))
        for column, position in .shownColumns
        {
            .list.header.itemAt(cast(u32, position)).name = explorerColumnTitle(ExplorerColumnValues[column])
        }

        for column, position in ArchiveColumnValues
        {
            .archiveHeader.itemAt(cast(u32, position)).name = archiveColumnTitle(column, .listing.showsContents())
        }

        .archiveHeader.invalidate()
        .refreshQuietMenus()
    }

    mtd const showingPlaces()->bool => .placesActive

    mtd setTreeMode(enabled: bool)
    {
        if enabled == .treeMode
        {
            return
        }

        .treeMode = enabled
        if enabled
        {
            .clearFileDrag()
            .filterOpen = false
            if not .folderTree
            {
                .folderTree = ExplorerFolderTree.create(me)
                .folderTree.refreshRoots()
            }

            .folderTree.show()
            .placesPage?.hide(keepActivities: true)
        }
        else
        {
            .folderTree?.hide(keepActivities: true)
            if .showingPlaces()
            {
                .placesPage!.show()
                .refreshPlacesPage()
            }
        }

        .refreshListingVisibility()
        .updateFolderSpinner(Time.monotonicMicroseconds())
        .window.updateSearchAvailability()
        .refreshFoot()
        .layoutTools()
        .window.refreshTitle()
    }

    mtd refreshFolderTreeSelection()
    {
        if not .treeMode
        {
            return
        }

        let tree = unwrap .folderTree
        tree.setShowsFiles(.treeShowsFiles())
        let target = .window.workspace?.linkedFollowingExplorer(.window) orelse me
        if target.showingPlaces()
        {
            tree.follow("", confirmed: false)
        }
        else
        {
            let path = target.listingMatchesRequest and target.listing.isArchive ?
                       (Path.directoryName(target.nativeArchivePath()) orelse "") : target.requested.toString()

            // A file chosen in this folder keeps the mark while the tree lists files.
            let file = .treeFile.toString()
            if target == me and
               tree.isShowingFiles() and
               file.count and
               Path.equals(Path.directoryName(file) orelse "", path)
            {
                tree.follow(file, confirmed: true)
            }
            else
            {
                tree.follow(path, confirmed: target.listingMatchesRequest and not target.failure.isLocallyVisible())
            }
        }

        tree.revealWhenVisible()
    }

    mtd refreshPlacesPage()
    {
        if .placesPage?.isVisible() orelse false
        {
            .placesPage!.refresh()
        }
    }

    mtd showPlaces(remember = true)
    {
        if not .showingPlaces()
        {
            .rememberRecentFolder()
            .leave()
            .load.task.cancel()
            .dropSearch()
            .clearFileDrag()
            .failure.hide()
            .filterOpen = false
            if not .placesPage
            {
                .placesPage = ViewerHome.create(me, .window, me)
            }

            .placesActive = true
            if .treeMode
            {
                .placesPage.hide(keepActivities: true)
            }
            else
            {
                .placesPage.show()
            }

            .window.closeInformation()
        }

        if remember
        {
            // Folder history entries always carry a path and an archive-member separator.
            .history.push("")
        }

        .refreshPlacesPage()
        .refreshFolderTreeSelection()
        .refreshListingVisibility()
        .updateWatchTimer()
        .updateFolderSpinner(Time.monotonicMicroseconds())
        .updateBreadcrumb()
        .refreshFoot()
        .layoutTools()
        .window.updateSearchAvailability()
        .window.workspace?.refreshFileSequences()
        .focusContent()
    }

    mtd navigate(path: string, folder: string = "", remember = true, restore: maybe *const ExplorerFolderState = null)
    {
        .openingSource = {}
        .clearFileDrag()
        .rememberView()
        let searching = .search.below and .filter.text().count != 0
        .search.reveal.clear()
        .dropSearch()
        let fromPlaces = .showingPlaces()
        .placesActive = false
        .placesPage?.hide(keepActivities: true)
        var targetPath   = path.count ? (catch Path.absolute(path) orelse String.from(path)) : String{}
        var targetFolder = String.from(folder)
        // A share that does not answer must not hold the window: its listing looks for a File Store
        // off this thread, and moves the request to the root of the one it finds.
        let storeRoot = Directory.isRemote(path) ? String{} : (catch findFileStoreRoot(path) orelse String{})
        if storeRoot.count
        {
            if not Path.equals(path, storeRoot.toString())
            {
                targetFolder.clear()
            }

            targetPath = storeRoot
        }

        // An explicit revisit to a private location starts in Auto, even for the same path.
        if .privateView or
           not Path.equals(.requested, targetPath.toString()) or
           .requestedFolder != targetFolder
        {
            let wasPrivate = .privateView
            .privateView = not .window.privacy.mayRemember(targetPath.toString())
            if wasPrivate and not .privateView
            {
                .filter.setText("", notify: false)
                if .window.isExploring()
                {
                    .window.searchBox.setText("", notify: false)
                }
            }

            .restoringView = false
            .modeChoice    = .Auto
            let state = restore and restore.matches(targetPath.toString(), targetFolder.toString()) ?
                        restore : .window.privacy.folderView(targetPath.toString(), targetFolder.toString())
            if state
            {
                .restoredView  = deref state
                .restoringView = true
                state.apply(me)
            }
            else
            {
                // The question was asked of the folder being left.
                if searching
                {
                    .setQuerySilently("")
                }

                .forgetLocationSort()
                .search.below     = false
                .search.hasReturn = false
                .search.queried   = .filter.text().count != 0
            }

            if .privateView
            {
                .modeChoice = .Auto
            }
        }

        .failure.hide()
        .generation += 1
        .suspend()
        .pendingOpen           = Swag.U64.Max
        .requested             = targetPath
        .requestedFolder       = targetFolder
        .listingMatchesRequest = Path.equals(.requested, .listing.path) and .requestedFolder == .folder
        .refreshListingVisibility()
        if .window.isExploring()
        {
            .window.workspace?.updateDocumentPath(.window, .sourceArchivePath(targetPath.toString()))
        }

        .refreshPending = fromPlaces and .load.started
        if remember
        {
            .history.push(Format.toString("%\n%", targetPath, targetFolder))
        }

        .updateBreadcrumb()
        .refreshFolderTreeSelection()
        .setStatus("")
        if not .load.started
        {
            .startListing()
        }

        .updateFolderSpinner(Time.monotonicMicroseconds())
        if fromPlaces
        {
            .window.updateSearchAvailability()
            .refreshFoot()
        }

        .window.workspace?.refreshFileSequences()
    }

    mtd rememberView()
    {
        if .showingPlaces() or
           .restoringView or
           .listing.path.isEmpty() or
           not Path.equals(.listing.path, .requested) or
           .folder != .requestedFolder or
           .failure.isLocallyVisible()
        {
            return
        }

        if not .window.privacy.mayRemember(.listing.path)
        {
            .privateView = true
        }

        .window.privacy.rememberFolderView(ExplorerFolderState.capture(me), transient: .privateView)
    }

    // Lists the folder again and gives its previews a fresh cache identity. This also refreshes
    // media on shares whose timestamps do not change when their contents do.
    mtd forceRefresh()
    {
        if .treeMode
        {
            .folderTree!.refresh()
            return
        }

        if .showingPlaces()
        {
            .placesPage!.refresh()
            return
        }

        if .requested.isEmpty()
        {
            return
        }

        .advancePreviewEpoch()
        .previewSettings.clear()
        if .load.started
        {
            .refreshPending = true
        }
        else
        {
            .reloadListing()
        }
    }

    // The clock keeps epochs distinct across sessions, but it reads in milliseconds: two
    // refreshes within one reading would share an epoch and reuse the previews they retire.
    private mtd advancePreviewEpoch()
    {
        .previewEpoch = Math.max(Time.Timestamp.utcNow().ticks, .previewEpoch + 1)
    }

    private mtd reloadListing()
    {
        .leave()
        .startListing()
    }

    private mtd pollFolderChanges()->bool
    {
        if .selected < .entries.count and not .listing.isArchive
        {
            return .load.pollChanges(.entries[.selected].path)
        }

        return .load.pollChanges()
    }

    private mtd updateWatchTimer()
    {
        if not .isLocallyVisible() or .showingPlaces()
        {
            .stopTimer(ref .watchTimer)
        }
        else if not .load.started
        {
            if not .load.watcher.isOpen()
            {
                .stopTimer(ref .watchTimer)
            }
            else if not .watchTimer
            {
                .watchTimer = .addTimer(250_ms)
            }
        }
    }

    mtd clearCaches(root: string = "")
    {
        if .clearingCaches
        {
            return
        }

        .clearingCaches = true
        .cacheRoot      = root
        .advancePreviewEpoch()
        .previewSettings.clear()
        .setStatus(appStrings().explore_ClearingCaches)
        .retirePreviews()
        .window.archivePreviews.clearTar()
        for ref entry in .entries
        {
            entry.duration  = 0
            entry.timed     = false
            entry.technical = {}
        }

        .startCacheClearWhenIdle()
    }

    private mtd startCacheClearWhenIdle()
    {
        if not .clearingCaches or .cacheClear.started
        {
            return
        }

        for preview in .previews where preview.started
        {
            return
        }

        .cacheClear.start(me, .cacheRoot)
    }

    private mtd startListing()
    {
        .details.task.cancel()
        .durations.task.cancel()
        .watchRefreshAt = 0
        .watchReload    = false
        .load.start(.requested, .requestedFolder, .sortColumn, .descending, me, ref .window.archivePreviews, ref .window.index)
    }

    mtd requestListingDetails()
    {
        if not .showingPlaces() and
           not .load.started and
           not .details.started and
           .listingMatchesRequest and
           not .listing.isArchive and
           not .listing.isFileStore and
           .entries.count
        {
            .details.start(me)
        }
    }

    // Reads the next durations the Details column lacks, when it is on screen.
    mtd requestDurations()
    {
        if .mode == .Details and
           .columns.has(.Duration) and
           not .showingPlaces() and
           not .load.started and
           not .durations.started and
           .listingMatchesRequest and
           not .listing.isArchive and
           not .listing.isFileStore and
           .entries.count
        {
            .durations.start(me)
        }
    }

    mtd isVideoFile(file: string)->bool
    {
        var plugin: u64
        return .window.index.namePlugin(file, ref plugin) and .window.index.plugins[plugin].key == "video"
    }

    private mtd visit(location: string)
    {
        if not location.count
        {
            .showPlaces(remember: false)
            return
        }

        let split = Utf8.indexOf(location, "\n")
        .navigate(location[0 until split], location[split + 1 to], false)
        .focusContent()
    }

    mtd navigateBreadcrumb(location: string)
    {
        if not location.count
        {
            return
        }

        let split = Utf8.indexOf(location, "\n")
        .navigate(location[0 until split], location[split + 1 to])
    }

    // Returns the explored location as one path, including the destination while it loads.
    mtd locationText()->String
    {
        if .showingPlaces()
        {
            return String.from(appStrings().home_Places)
        }

        if not .listingMatchesRequest
        {
            return String.from(.logicalPath(.requested))
        }

        if .listing.isFileStore
        {
            var path = String.from(appStrings().explore_FileStore)
            for ref part in .listing.fileStorePath.reversed()
            {
                path += "/"
                path += part.name
            }

            return path
        }

        let path = .logicalPath(.listing.path)
        if .folder.isEmpty()
        {
            return path
        }

        return Format.toString("%/%", path, .folder)
    }

    mtd nativeArchivePath()->string => .listing.isArchive ? .sourceArchivePath(.listing.path) : ""

    mtd sourceArchivePath(path: string)->string
        where result from me or path
    {
        for file in .temporaryFiles where file.file == path
        {
            return file.archive
        }

        return path
    }

    // Returns the provenance of a retained preview by its materialized file.
    mtd const tryFindArchiveChild(path: string)->maybe *const Viewers.Archive.VirtualChild
    {
        for file in .temporaryFiles where file.file == path
        {
            return ref file.child
        }

        return null
    }

    // Restores the budget for an already materialized archive, or starts a new route.
    mtd archiveBudgetFor(path: string)->Viewers.Archive.PreviewBudget =>
        .tryFindArchiveChild(path)?.budget orelse {}

    // Goes to a location typed into the address: the folder or archive it names, a folder inside
    // the archive on show, or the file it names, which opens as any other file does.
    //
    // A path copied from the system file browser comes between quotes, which are not part of it.
    #[Swag.Discardable]
    mtd navigateTyped(text: string)->bool
    {
        var typed = Latin1.trim(text)
        if typed.count >= 2 and typed[0] == '"'_u8 and typed[typed.count - 1] == '"'_u8
        {
            typed = typed[1 until typed.count - 1]
        }

        if .locationText() == typed and typed.count
        {
            return true
        }

        if not .showingPlaces() and .listing.isFileStore
        {
            let rootLabel = appStrings().explore_FileStore
            if typed == rootLabel
            {
                .navigate(.listing.path.toString())
                return true
            }

            if typed.count > rootLabel.count and
               Utf8.startsWith(typed, rootLabel) and
               typed[rootLabel.count] == '/'_u8
            {
                if not .load.hasCatalog
                {
                    return false
                }

                var parentId: Guid128
                var begin = rootLabel.count + 1
                for offset in begin to typed.count where offset == typed.count or typed[offset] == '/'_u8
                {
                    if offset == begin
                    {
                        return false
                    }

                    let name     = String.from(typed[begin until offset])
                    let children = catch .load.catalog.listFolder(parentId)
                    {
                        return false
                    }

                    var found: Guid128
                    for child in children where child.isFolder and
                                                Utf8.compare(child.name.toSlice(), name.toSlice(), .Latin1NoCase) == 0
                    {
                        found = child.id
                        break
                    }

                    if found.isNull()
                    {
                        return false
                    }

                    parentId = found
                    begin    = offset + 1
                }

                .navigate(.listing.path.toString(), parentId.toString())
                return true
            }

            return false
        }

        if not .showingPlaces() and .listing.isArchive
        {
            let archive = .logicalPath(.listing.path)
            if typed == archive
            {
                .navigate(.listing.path)
                return true
            }

            if typed.count > archive.count and
               Utf8.startsWith(typed, archive) and
               Path.isDirectorySeparator(typed[archive.count])
            {
                var member = String.from(typed[archive.count + 1 to])
                member.replace("\\", "/")
                if member.isEmpty()
                {
                    .navigate(.listing.path)
                    return true
                }

                if not Utf8.endsWith(member, "/")
                {
                    member += '/'_u8
                }

                for ref entry in .listing.archive.entries where Utf8.startsWith(entry.path, member)
                {
                    .navigate(.listing.path, member)
                    return true
                }

                return false
            }
        }

        if not Path.isValidPathName(typed)
        {
            return false
        }

        let base     = .listing.isArchive ? (Path.directoryName(.listing.path) orelse "") : .listing.path.toString()
        let path     = Path.isRooted(typed) ? String.from(typed) : Path.combine(base, typed)
        let absolute = catch Path.absolute(path) { return false }
        if Directory.exists(absolute)
        {
            .navigate(absolute)
        }
        else if File.exists(absolute)
        {
            .window.queueFile(absolute)
        }
        else
        {
            return false
        }

        return true
    }

    private mtd submitAddress()
    {
        if .navigateTyped(.address.edit.text())
        {
            .address.endEdit()
            .focusContent()
            return
        }

        let message = appStrings().explore_NotFound
        .address.edit.toolTip = message
        .address.edit.setValidator(func||(_) => .InvalidVisible)
        if not .toast
        {
            .toast = Toast.create(me, "scope.explorer.toast")
        }

        .toast.show(message, "")
    }

    private mtd clearAddressError()
    {
        if .address.edit.isValid()
        {
            return
        }

        .address.edit.toolTip = ""
        .address.edit.setValidator(null)
    }

    mtd chooseFolder()
    {
        .address.endEdit()
        let initialFolder = .listing.isArchive ? (Path.directoryName(.nativeArchivePath()) orelse "") : .listing.path.toString()
        let chosen        = .window.selectExplorerFolder(initialFolder)
        if chosen.isEmpty()
        {
            return
        }

        if .showingPlaces() or .listing.isArchive or not Path.equals(chosen, .listing.path)
        {
            .navigate(chosen)
        }

        .focusContent()
    }

    private mtd showBreadcrumbMenu(position: Math.Point)
    {
        if .showingPlaces()
        {
            return
        }

        let breadcrumb = .address.breadcrumb
        let point      = breadcrumb.surfaceToLocal(position) + breadcrumb.scrollPos
        var path       = .listing.path.toString()
        var folder     = .folder.toString()
        for ref item in breadcrumb.items where item.bodyRect.contains(point) or item.arrowRect.contains(point)
        {
            let tag   = item.tag.toString()
            let split = Utf8.indexOf(tag, "\n")
            if split != Swag.U64.Max
            {
                path   = tag[0 until split]
                folder = tag[split + 1 to]
            }

            break
        }

        if path.count == 0
        {
            return
        }

        if .listing.isArchive and path == .listing.path
        {
            let archive  = .logicalPath(path)
            let location = folder.count == 0 ? String.from(archive) : Format.toString("%/%", archive, folder)
            .window.showLocationMenu(location, position, directory: false, archive: .nativeArchivePath())
        }
        else
        {
            .window.showLocationMenu(path, position, directory: true, canPin: not .listing.isFileStore)
        }
    }

    mtd showEntryMenu(row: u64, position: Math.Point)
    {
        if .load.started or row >= .shown.count
        {
            return
        }

        let index        = .shown[row]
        let entry        = ref .entries[index]
        let path         = String.from(entry.path)
        let directory    = entry.directory
        let nativeFolder = directory and not .listing.isArchive and not .listing.isFileStore
        if .window.workspace and .selectedEntries().count > 1
        {
            let menu = MenuCtrl.createPopup(me, owner: .window)
            menu.addItems([ViewerCommands.OpenChosen, SceneCommands.CompareSelection])
            if nativeFolder
            {
                menu.addSeparator()
                .window.addFolderPinAction(menu, path)
            }

            discard menu.doModal(position, autoDestroy: true)
            return
        }

        if .isThumbnailView()
        {
            .grid.select(row)
        }
        else
        {
            .selected = .shown[row]
            .showMediaInfo()
            .requestPreview()
        }

        if .listing.isArchive
        {
            let menu = .createArchiveEntryMenu(index)
            discard menu.doModal(position, autoDestroy: true)
        }
        else if directory
        {
            .window.showLocationMenu(path, position, directory: true, canPin: nativeFolder)
        }
        else
        {
            .window.showFileActions(path, position)
        }
    }

    mtd updateBreadcrumb()
    {
        let breadcrumb = .address.breadcrumb
        let changing   = not .listingMatchesRequest
        breadcrumb.clear()
        if .showingPlaces()
        {
            let name = appStrings().home_Places
            breadcrumb.addItem(name, hasArrow: false)
            .address.setText("")
            .address.refreshPath()
            .title.setText(name)
            .window.refreshTitle()
            return
        }

        if .listing.isFileStore and not changing
        {
            breadcrumb.addItem(appStrings().explore_FileStore, hasArrow: .folder.count != 0, tag: Format.toString("%\n", .listing.path))
            for ref part in .listing.fileStorePath.reversed()
            {
                breadcrumb.addItem(part.name, hasArrow: part.id.toString() != .folder.toString(), tag: Format.toString("%\n%", .listing.path, part.id))
            }

            .address.setText(.locationText())
            .address.refreshPath()
            .title.setText(.locationName())
            .window.refreshTitle()
            return
        }

        var ancestors: Array!{String}
        let root   = changing ? .requested.toString() : .listing.path.toString()
        let folder = changing ? "" : .folder.toString()
        let native = .sourceArchivePath(root)
        var path   = native
        while path.count
        {
            ancestors.add(path)
            let parent = Path.directoryName(path) orelse ""
            if not parent.count or parent == path
            {
                break
            }

            path = parent
        }

        // Include the current folder so the address names the complete location on its own.
        for ancestor in ancestors.reversed()
        {
            let full     = ancestor.toString()
            let name     = Path.fileName(full) orelse full
            let hasArrow = full != native or native != root or folder.count != 0
            breadcrumb.addItem(name.count ? name : full, hasArrow: hasArrow, tag: Format.toString("%\n", full), menuOnly: full == "/")
        }

        .appendContainerBreadcrumbs(root)
        if .listing.isArchive and not changing
        {
            .appendArchiveFolders(.listing.path, .folder, followedByMember: false)
        }

        .address.setText(.locationText())
        .address.refreshPath()
        .title.setText(.locationName())
        .window.refreshTitle()
    }

    mtd fillBreadcrumbMenu(index: u64, menu: *MenuCtrl)
    {
        if .listing.isFileStore
        {
            return
        }

        let breadcrumb = .address.breadcrumb
        if index >= breadcrumb.items.count
        {
            return
        }

        let location = breadcrumb.items[index].tag.toString()
        let split    = Utf8.indexOf(location, "\n")
        let path     = location[0 until split]
        let folder   = location[split + 1 to]
        var children: Array!{ExplorerEntry}
        if .listing.isArchive and path == .listing.path.toString()
        {
            children = .listing.children(folder)
        }
        else
        {
            let directories = catch Directory.enumerateDirectories(path)
            {
                return
            }

            let next = index + 1 < breadcrumb.items.count ? breadcrumb.items[index + 1].tag.toString() : ""
            for ref directory in directories
            {
                // A hidden folder on the path still leads somewhere the reader already is.
                let name = Path.fileName(directory.fullName) orelse directory.fullName.toString()
                if not .window.showHiddenItems and
                   explorerHiddenName(name, cast(u64, directory.attributes)) and
                   Format.toString("%\n", directory.fullName) != next
                {
                    continue
                }

                children.add({name: name,
                              path: directory.fullName, directory: true})
            }
        }

        children.sort(func(a, b)->s32 { return Text.compareNames(a.name, b.name) })
        .menuPaths.clear()
        .menuPaths.reserve(children.count)
        for ref child in children where child.directory
        {
            let target = .listing.isArchive and path == .listing.path.toString() ?
                         Format.toString("%\n%", path, child.path) : Format.toString("%\n", child.path)
            .menuPaths.add(target)
        }

        var item: u64
        for ref child in children where child.directory
        {
            let target   = .menuPaths[item].toString()
            let selected = index + 1 < breadcrumb.items.count and breadcrumb.items[index + 1].tag == target
            menu.addItem(child.name, target, .theme().folderGlyph(target, .themeMetrics().menuPopup_IconSize), checked: selected)
            item += 1
        }
    }

    mtd goBack()
    {
        if .history.canGoBack()
        {
            .visit(.history.goBack())
        }
    }

    mtd goForward()
    {
        if .history.canGoForward()
        {
            .visit(.history.goForward())
        }
    }

    mtd goUp()
    {
        if not .canGoUp()
        {
            return
        }

        if .listing.isFileStore and not .folder.isEmpty()
        {
            var parent: String
            if .listing.fileStorePath.count > 1
            {
                parent = .listing.fileStorePath[1].id.toString()
            }

            .navigate(.listing.path.toString(), parent)
        }
        else if .listing.isArchive and not .folder.isEmpty()
        {
            let trimmed = .folder.toString()[0 until .folder.length - 1]
            let parent  = Path.directoryName(trimmed) orelse ""
            .navigate(.listing.path, parent.count ? Format.toString("%/", parent) : {})
        }
        else
        {
            if let parent = .containerParent(.listing.path) where .listing.isArchive
            {
                .navigate(parent.parentFile, ExplorerSourceMember{path: parent.child.member.path}.folder())
            }
            else if .listing.isArchive and .history.canGoBack()
            {
                .goBack()
            }
            else
            {
                let path   = .requested.toString()
                let parent = Path.directoryName(path) orelse ""
                if parent.count and not Path.equals(parent, path)
                {
                    .navigate(parent)
                }
                else
                {
                    .showPlaces()
                }
            }
        }
    }

    mtd canGoUp()->bool
    {
        if .showingPlaces()
        {
            return false
        }

        if .listing.isFileStore and not .folder.isEmpty()
        {
            return true
        }

        if .listing.isArchive and (not .folder.isEmpty() or .history.canGoBack())
        {
            return true
        }

        return not .requested.isEmpty()
    }

    // A folder that is not an album is pictured by its first items, except among covers.
    mtd showsFolderMosaic(entry: *const ExplorerEntry)->bool =>
        entry.directory and
        entry.albumTrack.isEmpty() and
        not entry.archiveLink and
        .grid.board != .Covers

    mtd clearTextures()
    {
        for ref entry in .entries where entry.texture.isValid()
        {
            .app().renderer.removeTexture(ref entry.texture)
        }

        .cached.clear()
    }

    // A renderer reset retires the textures while the listing and any in-flight images survive.
    private mtd recoverLostPreviews()
    {
        let count = .cached.count
        for position in reversed(count) where not .entries[.cached[position]].texture.isValid()
        {
            with let entry = ref .entries[.cached[position]]
            {
                .texture   = {}
                .attempted = false
            }

            .cached.removeAtOrdered(position)
        }

        if .cached.count < count and .isVisible()
        {
            .showMediaInfo()
            .requestPreview()
        }
    }

    private mtd publish(keepPreviews = false)
    {
        if keepPreviews
        {
            .reusePreviews(.listing.entries.toSlice())
        }
        else
        {
            .clearTextures()
        }

        swap(ref .entries, ref .listing.entries)
        .replaced.release(ref .listing.entries)
        .dropSearch()
        if .wantsSearchBelow()
        {
            .beginSearch()
            if .restoringView
            {
                .search.resume   = .restoredView
                .search.resuming = true
            }
        }
        else
        {
            .forgetLocationSort()
        }

        if .shownColumns.contains(cast(u32, ExplorerColumn.Location)) != .search.active
        {
            .buildColumns()
        }

        .folderSizeRevision = Swag.U64.Max
        discard .refreshFolderSizes()
        .sortOrder.clear()
        .shown.clear()
        .selected = Swag.U64.Max
        .selectedFiles.clear()
        .grid.selectionAnchor = Swag.U64.Max
        .showMediaInfo()
        .updateBreadcrumb()

        .updateSortIndicators()
        .applyMode(.resolvedMode())

        .scroll.setScrollPos(0, 0)
        if .restoringView
        {
            .restoredView.restorePosition(me)
            .restoringView = false
        }

        .window.privacy.refreshIndicator()
    }

    private mtd reusePreviews(entries: [..] ExplorerEntry)
    {
        var oldPaths: HashTable!{String, u64}
        for ref entry, index in .entries
        {
            oldPaths.add(entry.path, index)
        }

        for ref entry in entries
        {
            let found = oldPaths.tryFind(entry.path)
            if not found
            {
                continue
            }

            let old = ref .entries[found.value]
            if entry.creationStamp != old.creationStamp or
               entry.modifiedStamp != old.modifiedStamp or
               entry.size != old.size
            {
                continue
            }

            entry.texture        = #move old.texture
            old.texture          = {}
            entry.framing        = #move old.framing
            entry.previewReader  = #move old.previewReader
            entry.previewFailure = old.previewFailure
            entry.media          = #move old.media
            entry.children       = old.children
            entry.albumTrack     = #move old.albumTrack
            entry.duration       = old.duration
            entry.timed          = old.timed
            entry.technical      = #move old.technical
            entry.attempted      = old.attempted
            entry.onlinePending  = old.onlinePending
        }

        .clearTextures()
        for ref entry, index in entries where entry.texture.isValid()
        {
            .cached.add(index)
        }
    }

    private mtd const matchesWatchedListing(entries: [..] const ExplorerEntry)->bool
    {
        if entries.count != .entries.count
        {
            return false
        }

        for ref entry, index in entries
        {
            if not entry.sameListingState(ref .entries[index])
            {
                return false
            }
        }

        return true
    }

    private mtd retainOpenWrites(listing: *ExplorerListing)
    {
        // A different file may finish while another is still being written. Publish the
        // completed changes while retaining the last committed entry for each open writer.
        var oldPaths: HashTable!{String, u64}
        for ref entry, index in .entries
        {
            oldPaths.add(entry.path, index)
        }

        var held = false
        for index in reversed(listing.entries.count)
        {
            let entry = ref listing.entries[index]
            let old   = oldPaths.tryFind(entry.path)
            if old and entry.sameListingState(ref .entries[old.value])
            {
                continue
            }

            if not .load.hasOpenWrite(entry.path) and not writeStillOpen(entry.path)
            {
                continue
            }

            .load.trackOpenWrite(entry.path)
            held = true
            if old
            {
                deref entry   = .entries[old.value]
                entry.texture = {}
            }
            else
            {
                listing.entries.removeAtOrdered(index)
            }
        }

        if held
        {
            sortExplorerEntries(listing.entries.toSlice(), .sortColumn, .descending)
        }
    }

    // Chooses the preview shape from the files listed, before any image arrives. A folder of films
    // uses wide cells whether its previews come from local frames or online artwork.
    mtd listingPreviewAspect()->f32 => .previewAspect

    // Returns the shape of the tiles, from what most of the folder holds: films whose posters are
    // looked up stand upright, pieces of music show their covers, or one album when they all
    // belong to the same, and anything else uses an even grid.
    mtd listingBoard()->ExplorerBoard
    {
        if .listing.isArchive or .search.active
        {
            return .Grid
        }

        if .forced
        {
            return .forcedBoard
        }

        if .kindFilter == .Videos and .additionalKindFilters == 0
        {
            return .Posters
        }

        if .kindFilter == .Images and .additionalKindFilters == 0
        {
            return .Grid
        }

        if .kindFilter == .Audio and .additionalKindFilters == 0
        {
            return .Covers
        }

        return .listingBoardValue
    }

    // Classifies the shown entries once. The result feeds the tile shape, the media controls and
    // the foot count, so changing folders does not repeat extension and decoder lookups per row.
    private mtd summarizeShown()->ExplorerListingSummary
    {
        var result: #returntype
        result.oneAlbum = true
        var namedFiles, videoPlugins: u64
        var firstAlbum: String
        var albums:     HashTable!{String, u64}
        for index in .shown
        {
            let entry = ref .entries[index]
            if entry.directory and entry.albumTrack.isEmpty() and entry.children == Swag.U64.Max
            {
                continue
            }

            if entry.directory
            {
                if not entry.albumTrack.isEmpty()
                {
                    result.tracks       += 1
                    result.albumFolders += 1
                    result.hasMedia     = true
                }

                result.boardFiles += 1
                result.oneAlbum   = false
                continue
            }

            namedFiles        += 1
            result.boardFiles += 1
            if not .listing.isArchive or .listing.showsContents()
            {
                result.weight += entry.size
            }

            let facts = entry.readName(ref .window.index)
            if facts.plugin != Swag.U64.Max and .window.index.plugins[facts.plugin].key == "video"
            {
                videoPlugins += 1
            }

            if facts.media
            {
                result.hasMedia = true
            }

            if facts.icon == .FileVideo
            {
                result.films += 1
            }
            else if facts.icon == .FileAudio
            {
                result.tracks += 1
                if entry.music().title.isEmpty()
                {
                    result.oneAlbum = false
                }

                let album = entry.music().title.isEmpty() ? entry.name : entry.music().title
                if not albums.tryFind(album)
                {
                    albums.add(album, 1)
                    result.albums += 1
                }

                if not entry.music().title.isEmpty()
                {
                    if firstAlbum.isEmpty()
                    {
                        firstAlbum = entry.music().title
                    }
                    else if firstAlbum != entry.music().title
                    {
                        result.oneAlbum = false
                    }
                }
            }
        }

        if videoPlugins * 2 > namedFiles
        {
            result.previewAspect = ExplorerFilmPreviewAspect
        }

        if result.films * 2 > result.boardFiles
        {
            result.board = .Posters
        }
        else if result.tracks * 2 > result.boardFiles
        {
            result.board = result.oneAlbum and result.tracks >= 2 ? .Album : .Covers
        }
        else
        {
            result.board = .Grid
        }

        return result
    }

    // Whether a linked cell of the tab shows `entry`: the file of the content cell, or the folder
    // of the Explorer chained after this one.
    mtd isLinkedEntry(entry: *const ExplorerEntry)->bool
    {
        let workspace = .window.workspace
        if not workspace
        {
            return false
        }

        let linked = entry.directory ? workspace.linkedFollowingFolder(.window) : workspace.linkedContentFile(.window)
        return linked.count != 0 and Path.equals(linked, entry.path)
    }

    // Repaints the listing so the mark of the linked entry follows the link.
    mtd refreshLinkedMarks()
    {
        .grid.invalidate()
        .list.invalidate()
    }

    mtd entryIcon(index: u64, size: f32 = 16)->Icon
    {
        let entry = ref .entries[index]
        if entry.directory
        {
            return .theme().folderGlyph(entry.path, size)
        }

        if entry.archiveLink
        {
            return .theme().icon(.Link, size)
        }

        var icon = .window.fileNameIcon(entry.viewerFileName(), size)
        icon.color = .theme().fileGlyph(entry.name, false, size).color
        return icon
    }

    // Keeps folders navigable in file-kind filters, while the folder choice isolates them.
    private mtd matchesKind(index: u64)->bool
    {
        let entry       = ref .entries[index]
        let foldersOnly = .kindFilter == .Folders and .additionalKindFilters == 0
        if foldersOnly
        {
            return entry.directory
        }

        if entry.directory
        {
            // A folder found by its name is a result like another, not a way through the page.
            return not .search.active or .isKindFilterEnabled(.Folders)
        }

        let facts = entry.readName(ref .window.index)
        if facts.plugin == Swag.U64.Max
        {
            return false
        }

        let key = .window.index.plugins[facts.plugin].key
        if .kindFilter != .All and .matchesFileKind(key, facts.icon, .kindFilter)
        {
            return true
        }

        for filter in ExplorerKindFilterValues where filter != .All and
                                                     filter != .kindFilter and
                                                     (.additionalKindFilters & .kindFilterBit(filter)) != 0
        {
            if .matchesFileKind(key, facts.icon, filter)
            {
                return true
            }
        }

        return false
    }

    mtd emptyListingMessage()->string
    {
        if let message = viewerRegexSearchError(.nameFilterStatus)
        {
            return message
        }

        let texts = appStrings()
        if not .filterCriteriaValid
        {
            return texts.explore_FilterSyntaxError
        }

        switch
        {
        case .search.running:                                 return texts.explore_Searching
        case .search.active:                                  return texts.explore_NoMatchesBelow
        case .listing.showsContents() and .entries.isEmpty(): return texts.explore_NoContents
        case .filter.text().count != 0 or .hasKindFilter():   return texts.explore_NoMatches
        case .entries.count != 0:                             return texts.explore_OnlyHidden
        default: return texts.explore_Empty
        }
    }

    mtd fill(preserveListSelection = false)
    {
        if not .listingMatchesRequest or .failure.isLocallyVisible()
        {
            return
        }

        .grid.endBox(false)
        let preserveRows = preserveListSelection and .list.isLocallyVisible()
        let listPosition = .list.scrollWnd.scrollPosition()
        var previousRows: Array!{u64}
        if preserveRows
        {
            swap(ref previousRows, ref .shown)
        }
        else
        {
            .shown.clear()
        }

        .grid.hovered = Swag.U64.Max
        let query        = .filter.text()
        let criteria     = parseExplorerFilterCriteria(query)
        let nameQuery    = criteria.name.toString()
        let hasNameQuery = nameQuery.count != 0
        let kindFiltered = .hasKindFilter()
        let options      = .nameSearchOptions()

        // The worker has already matched the name and the facts of a result.
        let results = .search.active
        var regex:   ViewerRegexSearch
        var literal: Text.NameFilter
        if hasNameQuery
        {
            if options.regularExpression
            {
                regex.prepare(nameQuery, options)
            }
            else
            {
                literal = assume Viewer.createNameFilter(nameQuery, options, wildcards: true)
            }
        }

        let sorted = .sortOrder.count == .entries.count
        var listed: u64     // The rows the folder offers before any filter.
        for position in .entries.count
        {
            if regex.status != .Complete
            {
                break
            }

            let index = sorted ? .sortOrder[position] : position
            let entry = ref .entries[index]
            if not .window.showHiddenItems and entry.isHidden()
            {
                continue
            }

            listed += 1
            if kindFiltered and not .matchesKind(index)
            {
                continue
            }

            if results
            {
                .shown.add(index)
                continue
            }

            if not criteria.matches(entry)
            {
                continue
            }

            let name = entry.fileStoreId.isNull() ? entry.name.toString() : entry.fileStoreText.toString()
            if hasNameQuery
            {
                let matchesName = options.regularExpression ? regex.nextMatch(name).found : literal.isMatch(name)
                if not matchesName
                {
                    continue
                }
            }

            .shown.add(index)
        }

        .nameFilterStatus    = regex.status == .Complete and results ? .search.progress.regex : regex.status
        .filterCriteriaValid = criteria.valid
        var filterError = viewerRegexSearchError(.nameFilterStatus)
        if not criteria.valid
        {
            filterError = appStrings().explore_FilterSyntaxError
        }

        if filterError
        {
            .shown.clear()
        }

        .groups = explorerGroups(.entries.toSlice(), .shown.toSlice(), .sortColumn, .descending, explorerNow())

        var selectionVisible = false
        for index in .shown where index == .selected
        {
            selectionVisible = true
        }

        if not selectionVisible
        {
            .selected = Swag.U64.Max
        }

        let summary = .summarizeShown()
        .previewAspect     = summary.previewAspect
        .listingBoardValue = summary.board
        .holdsMedia        = summary.hasMedia
        let board = .listingBoard()

        var count: String
        switch .shown.count
        {
        case 0:  count = Format.toString(appStrings().explore_Count, 0)
        case 1:  count = appStrings().explore_OneItem
        default: count = Format.toString(appStrings().explore_Count, .shown.count)
        }

        // A homogeneous media folder can count in its own words. Forcing a board only changes
        // presentation; the count must still describe every item left on the page.
        if .shown.count > 1 and not .forced and not results
        {
            if board == .Covers and summary.albumFolders == .shown.count
            {
                count = Format.toString(appStrings().explore_Albums, summary.albumFolders)
            }
            else if board == .Covers and summary.tracks == .shown.count
            {
                count = Format.toString("% · %", Format.toString(appStrings().explore_Albums, summary.albums), Format.toString(appStrings().explore_Tracks, summary.tracks))
            }
            else if board == .Album and summary.tracks == .shown.count
            {
                count = Format.toString(appStrings().explore_Tracks, summary.tracks)
            }
            else if board == .Posters and summary.films == .shown.count
            {
                count = Format.toString(appStrings().explore_Films, summary.films)
            }
        }

        // A filter says how much of the folder it leaves.
        if results
        {
            count = .searchSummary()
        }
        else if (query.count or .hasKindFilter()) and .shown.count != listed
        {
            count = Format.toString(appStrings().explore_OfItems, .shown.count, listed)
        }

        .footCount = filterError ? "" : count.toString()

        // A folder says what its files weigh; an archive what it weighs packed and what it will
        // weigh once extracted.
        if not results and
           (not .listing.isArchive or .listing.showsContents()) and
           .shown.count and
           summary.weight
        {
            count = Format.toString("% · %", count, displaySize(summary.weight))
        }

        if .listing.isArchive and not .listing.showsContents() and .shown.count
        {
            let zip = ref .listing.archive
            count = Format.toString(appStrings().explore_ArchiveSummary, count, displaySize(zip.compressedSize), displaySize(zip.uncompressedSize))
        }

        .setStatus(filterError orelse count.toString(), listing: true)
        .list.setEmptyText(.emptyListingMessage())
        if .window.isExploring() and .window.searchBox.text() == query
        {
            discard .window.searchBox.revalidate()
            .window.searchBox.toolTip = filterError orelse appStrings().explore_FilterSyntax
        }

        // A metadata refresh with the same rows keeps the keyboard range anchor.
        if preserveRows and .list.isVirtual and Slice.equals(previousRows.toSlice(), .shown.toSlice())
        {
            .list.setVirtualSections(.groups.toSlice())
            .list.invalidate()
        }
        else
        {
            var chosen: HashTable!{u64, bool}
            if preserveRows
            {
                for index, row in previousRows where .list.isLineSelected(cast(u32, row))
                {
                    chosen.add(index, true)
                }
            }

            .list.setVirtualCount(cast(u32, .shown.count))
            .list.setVirtualSections(.groups.toSlice())
            for index, row in .shown where index == .selected and (not preserveListSelection or chosen.tryFind(index))
            {
                .list.setFocusedIndex(cast(u32, row), ensureVisible: false)
                .list.selectLine(cast(u32, row))
                break
            }

            if preserveRows
            {
                for index, row in .shown where index != .selected and chosen.tryFind(index)
                {
                    .list.selectLine(cast(u32, row))
                }

                .list.scrollWnd.setScrollPos(listPosition.x, listPosition.y)
            }
        }

        .readerFilesDirty = true
        .grid.refreshLayout()
        .refreshQuietMenus()
        .prioritizeVisible()
        .refreshFoot()
        .window.workspace?.refreshFileSequences()
    }

    // Fills the header with the shown columns, each at the width it last had. A column that was
    // hidden comes back as wide as it was; without `keepWidths` the widths are those of `columnWidths`.
    // The columns the page has no room for are left out, unless `everyColumn` asks for them.
    mtd buildColumns(keepWidths = true, everyColumn = false)
        where ends any Header.items
    {
        // Emptying the header lays the listing out, which can show or hide its scroll bar and ask
        // for the columns again: a nested fill would leave every column twice.
        if .buildingColumns
        {
            return
        }

        .buildingColumns = true
        defer .buildingColumns = false

        let header = .list.header

        // In the list of names the name column stands for the page; its own width waits in
        // `detailNameWidth`.
        let fitted = .list.scrollWnd.flags.has(.DisableHorizontal)
        if keepWidths
        {
            let nameWidth = header.items.isEmpty() ? .columnWidths[0] : .ownNameWidth()
            for column, position in .shownColumns where position < header.items.count
            {
                .columnWidths[column] = header.itemWidthAt(cast(u32, position))
            }

            .columnWidths[0] = fitted ? .detailNameWidth : nameWidth
        }

        header.clearColumns()
        .shownColumns = everyColumn ? .columns.shown(located: .search.active) : .columnsInRoom()
        for column in .shownColumns
        {
            let id   = ExplorerColumnValues[column]
            let item = header.addColumn(explorerColumnTitle(id), .columnWidths[column])
            item.isClickable = explorerColumnSortable(id)
        }

        if fitted
        {
            .fitNameColumn()
        }
        else
        {
            .fitDetailName()
        }

        .list.listView.invalidate()
        .requestDurations()
    }

    // Shows the columns of `columns` in the Details listing, ordered as they always are.
    mtd setColumns(columns: ExplorerColumns, remember = true)
        where ends any Header.items
    {
        if columns.mask == .columns.mask
        {
            return
        }

        .columns = columns
        .buildColumns()
        .updateSortIndicators()
        if remember
        {
            .rememberView()
        }
    }

    // Shows or hides one column of the Details listing. The name stays.
    mtd showColumn(column: ExplorerColumn, shown: bool)
        where ends any Header.items
    {
        var columns = .columns
        columns.set(column, shown)
        .setColumns(columns)
    }

    // Puts `column` at display position `place` of the Details listing, counted from the name at
    // zero. The name, and the location of search results, stay first.
    mtd moveColumn(column: ExplorerColumn, place: u32)
        where ends any Header.items
    {
        if column == .Name or column == .Location
        {
            return
        }

        var others: Array!{u32}
        for shown in .shownColumns where shown != cast(u32, column)
        {
            others.add(shown)
        }

        let first = .search.active ? 2_u64 : 1_u64
        let at    = Math.clamp(cast(u64, place), Math.min(first, others.count), others.count)
        var columns = .columns
        columns.move(column, at < others.count ? ExplorerColumnValues[others[at]] : .Name)
        .columns = columns
        .buildColumns()
        .updateSortIndicators()
        .rememberView()
    }

    // Gives the Details listing the columns, and their widths, it starts with.
    mtd resetColumns()
        where ends any Header.items
    {
        if .grid.rows
        {
            for index in .archiveColumnWidths.count
            {
                .archiveColumnWidths[index] = 0
            }

            .grid.refreshLayout()
            return
        }

        for column in ExplorerColumnValues
        {
            .columnWidths[cast(u32, column)] = explorerColumnWidth(column)
        }

        .detailNameWidth = explorerColumnWidth(.Name)
        .columns         = {}
        .buildColumns(keepWidths: false)
        .updateSortIndicators()
        .rememberView()
    }

    // Narrows or widens the chosen columns so they exactly fill the page, those that had left it for
    // want of room included: the name takes what the others leave, and the others shrink together
    // when they would leave it too little.
    mtd fitColumns()
    {
        if .grid.rows
        {
            .grid.fillArchiveColumns()
            return
        }

        let header = .list.header
        let room   = .list.listView.paddedClientRect().width
        if room <= 0 or header.items.count == 0
        {
            return
        }

        .buildColumns(everyColumn: true)
        .updateSortIndicators()
        var others = 0.0_f32
        for position in 1 until header.items.count
        {
            others += header.itemWidthAt(cast(u32, position))
        }

        let overhead = header.contentWidth() - header.itemWidthAt(0) - others
        if others > 0 and room - overhead - others < MinimumNameWidth
        {
            let scale = Math.max((room - overhead - MinimumNameWidth) / others, 0.5)
            for position in 1 until header.items.count
            {
                header.setItemWidth(cast(u32, position), Math.floor(header.itemWidthAt(cast(u32, position)) * scale))
            }
        }

        header.setItemWidth(0, Math.max(room - (header.contentWidth() - header.itemWidthAt(0)), MinimumNameWidth))
        .narrowedNameWidth = 0
        .rememberView()
    }

    // Writes what the Details listing shows of `entry` under each of its columns but the name.
    private mtd fillDetailCells(line: *ListLine, entry: *ExplorerEntry)
    {
        let faint    = .themeColors().faintText
        let language = activeLanguage()
        for column, position in .shownColumns where column != 0
        {
            let id = ExplorerColumnValues[column]
            var text: String
            switch id
            {
            case .Type:       text = entry.directory ? appStrings().ui_Folder : (entryExtension(entry.name) orelse "")
            case .Size:       text = entry.sizeText()
            case .Modified:   text = explorerDetailTime(entry.when, language)
            case .Created:    text = explorerDetailTime(entry.createdWhen, language)
            case .Accessed:   text = explorerDetailTime(entry.accessedWhen, language)
            case .Duration:   text = entry.duration ? formatDuration(entry.duration) : ""
            case .Attributes: text = entry.attributesText()
            case .Dimensions: text = entry.width and entry.height ? Format.toString("% × %", entry.width, entry.height) : ""
            case .Lines:      text = entry.lines ? Format.toString("%", entry.lines) : ""
            case .Location:   text = .locationOf(entry)
            default:          break
            }

            with let item = line.setItem(cast(u32, position), text)
            {
                .colorFg = faint
                .mono    = id != .Type and id != .Location
            }
        }
    }

    // Names the folder of a search result.
    mtd locationOf(entry: *const ExplorerEntry)->string
        where result from entry =>
            entry.location.isEmpty() ? appStrings().explore_ThisFolder : entry.location.toString()

    private mtd fitNameColumn()
    {
        let width = .list.listView.paddedClientRect().width
        if width > 0 and .list.header.itemWidthForColumn(0) != width
        {
            .list.header.setItemWidthForColumn(0, width)
        }
    }

    // Chooses a view before any previews arrive, from the complete unfiltered listing and the width
    // of the cell.
    mtd resolvedMode()->ExplorerMode
    {
        if .search.active
        {
            // Results come from several folders: a list of names alone would not tell them apart.
            return .modeChoice == .Small or .modeChoice == .Medium or .modeChoice == .Large ? .modeChoice : .Details
        }

        if .modeChoice != .Auto
        {
            return .modeChoice
        }

        if .listing.isFileStore
        {
            return .Names
        }

        if .listing.isArchive
        {
            return .Details
        }

        if .entries.isEmpty() or not Path.directoryName(.listing.path)
        {
            return .autoLayout(tiles: false)
        }

        var media, listed: u64
        for ref entry in .entries where .window.showHiddenItems or not entry.isHidden()
        {
            listed += 1
            if entry.directory or entry.archiveLink
            {
                continue
            }

            let pluginIndex = entry.readName(ref .window.index).plugin
            if pluginIndex != Swag.U64.Max
            {
                let plugin = ref .window.index.plugins[pluginIndex]
                if plugin.thumbnail and (plugin.key == "image" or plugin.key == "video" or plugin.key == "model")
                {
                    media += 1
                }
            }
        }

        return .autoLayout(tiles: media and 5 * media >= 3 * listed)
    }

    // Follows the choice of listing hidden items. A search in force asks its question again.
    mtd refreshHiddenItems()
    {
        .folderTree?.refreshHidden()
        if not .listingMatchesRequest or .showingPlaces()
        {
            return
        }

        if .search.active
        {
            .applyQuery()
        }
        else
        {
            .applyMode(.resolvedMode())
        }
    }

    mtd setMode(choice: ExplorerMode)
    {
        .setTreeMode(false)
        .modeChoice = choice
        if .listingMatchesRequest
        {
            let previous = .mode
            let anchor   = .isThumbnailView() and .grid.board != .Album ? .grid.sizeAnchor() : Swag.U64.Max
            let onTile   = anchor < .shown.count
            let top      = onTile ? .grid.tileRect(anchor).y - .grid.scrollPos.y : 0
            let item     = onTile ? .shown[anchor] : .selected
            .applyMode(.resolvedMode())
            if previous != .mode and item < .entries.count
            {
                for index, row in .shown where index == item
                {
                    if .isThumbnailView() and .grid.board != .Album
                    {
                        let tile = .grid.tileRect(row)
                        .scroll.setScrollPos(0, tile.y - (onTile ? top : .grid.flow.headingHeight))
                    }
                    else if .list.isLocallyVisible()
                    {
                        .list.ensureVisibleLine(cast(u32, row))
                    }

                    break
                }
            }

            .rememberView()
        }
    }

    mtd applyMode(mode: ExplorerMode, keepSelection = false)
    {
        let changed = mode != .mode
        if changed
        {
            .clearFileDrag()
            .grid.selectionAnchor = Swag.U64.Max
        }

        let musicArtwork = .showsMusicArtwork()
        .mode = mode
        .refreshMusicArtwork(musicArtwork)
        let namesOnly = .list.scrollWnd.flags.has(.DisableHorizontal)
        if mode == .Names and not namesOnly
        {
            .detailNameWidth   = .ownNameWidth()
            .narrowedNameWidth = 0
            .list.scrollWnd.updateFlags(.DisableHorizontal)
            .fitNameColumn()
        }
        else if mode != .Names and namesOnly
        {
            // Both lines can lay the listing out, which asks for the columns again. Filled between
            // them, the name would take the width of the page for its own.
            .buildingColumns = true
            .list.header.setItemWidthForColumn(0, .detailNameWidth)
            .list.scrollWnd.updateFlags(remove: .DisableHorizontal)
            .buildingColumns = false
        }

        .refreshQuietMenus()

        // Archive details keep their compression readings in a dedicated column.
        // They scroll sideways once the reader makes them wider than the page.
        .grid.rows = mode == .Details and .listing.isArchive
        .scroll.updateFlags(add: .grid.rows ? .None : .DisableHorizontal, remove: .grid.rows ? .DisableHorizontal : .None)
        .list.header.show(mode == .Details)
        .refreshListingVisibility()
        .applyLayout()
        .refitDetailColumns()
        .fill(preserveListSelection: keepSelection)
    }

    // Keep a listing across refreshes of its own location. A navigation waits for its own rows.
    private mtd refreshListingVisibility()
    {
        let visible = not .treeMode and
                      not .showingPlaces() and
                      .listingMatchesRequest and
                      not .failure.isLocallyVisible()
        let rows = (.mode == .Names or .mode == .Details) and not .grid.rows
        .list.show(visible and rows)
        .archiveHeader.show(visible and .grid.rows)
        .scroll.show(visible and not rows)
    }

    mtd isThumbnailView()->bool => not .listing.isFileStore and .mode != .Names and .mode != .Details

    private mtd clearFileDrag()
    {
        if .grid != null
        {
            .grid.endBox(false)
        }

        let source = .dragSource
        .dragSource = null
        .dragPath.clear()
        .dragEntry = Swag.U64.Max
        if source and source.mouseCapture() == source
        {
            source.releaseMouse()
        }
    }

    // Leaves ordinary clicks to the list or grid. Capture lets the drag start even when the
    // first move beyond the desktop's threshold is already outside the source control.
    private mtd handleFileDrag(source: *Wnd, evt: *MouseEvent)->bool
    {
        // The middle button opens what it points at in a tab of its own, as a browser does.
        if evt.button == .Middle
        {
            if evt.kind == .Released
            {
                let row = source == .grid ? .grid.rowAt(source.surfaceToLocal(evt.surfacePos)) : cast(u64, .list.rowAt(evt.surfacePos))
                if row < .shown.count
                {
                    .openInNewTab(.shown[row])
                }
            }

            return evt.kind == .Released or evt.kind == .Pressed
        }

        if evt.kind == .Pressed and evt.button == .Left
        {
            .clearFileDrag()
            let row = source == .grid ? .grid.rowAt(source.surfaceToLocal(evt.surfacePos)) : cast(u64, .list.rowAt(evt.surfacePos))
            if row < .shown.count
            {
                let entry = ref .entries[.shown[row]]
                if .isDraggableEntry(.shown[row]) and not entry.path.isEmpty()
                {
                    .dragPath    = entry.path
                    .dragEntry   = .shown[row]
                    .dragListing = .listingRevision
                    .dragOrigin  = evt.surfacePos
                    .dragSource  = source
                    source.captureMouse()
                }
            }

            return false
        }

        if .dragSource != source
        {
            return false
        }

        if evt.kind == .Released and evt.button == .Left
        {
            let inside = source.surfaceRect().contains(evt.surfacePos)
            .clearFileDrag()
            return not inside
        }

        if evt.kind != .Move
        {
            return false
        }

        if source.mouseCapture() != source
        {
            .clearFileDrag()
            return false
        }

        // Polled input reports the new button state on a move before delivering the release.
        // Only the release can finish a click while this control still has capture.
        if not .app().mouse.isButtonPressed(.Left) or not source.exceedsDragThreshold(.dragOrigin, evt.surfacePos)
        {
            return false
        }

        var archive: String
        var member:  Viewers.Archive.ZipEntry
        var version: File.Version
        var data:    DragData
        let index    = .dragEntry
        let revision = .dragListing
        if .listing.isArchive
        {
            if not .hasArchiveEntry(index) or revision != .listingRevision
            {
                .clearFileDrag()
                return true
            }

            let entry = ref .entries[index]
            archive = .listing.path
            version = .listing.archive.sourceVersion
            member  = .listing.archive.entries[entry.archiveIndex]
            data.addContent(entry.name, func|ref archive, ref version, ref member|()->Array!{u8}
            {
                return catch Viewers.Archive.Zip.loadEntry(archive, ref member, expectedVersion: version) orelse {}
            })
        }
        else
        {
            data.addFile(.dragPath)
        }

        .clearFileDrag()
        .draggingFile = true
        .dragEntry    = index
        .dragListing  = revision
        defer
        {
            .draggingFile = false
            .dragEntry    = Swag.U64.Max
        }

        .window.startPaneDrag(source, ref data)
        return true
    }

    // Carries a place of the tree out of it, as a row of a listing does.
    mtd dragPlace(source: *Wnd, path: string)
    {
        var data: DragData
        data.addFile(path)
        .draggingFile = true
        defer .draggingFile = false
        .window.startPaneDrag(source, ref data)
    }

    mtd suspend()
    {
        for preview in .previews
        {
            if preview.started and preview.generation == .generation and preview.index < .entries.count
            {
                if preview.online
                {
                    .entries[preview.index].onlinePending = true
                }
                else
                {
                    .entries[preview.index].attempted = false
                }
            }

            preview.task.cancel()
        }
    }

    mtd leave()
    {
        if .isLocallyVisible()
        {
            .rememberView()
        }

        .suspend()
        .generation  += 1
        .pendingOpen = Swag.U64.Max
    }

    mtd cancelForRetirement()
    {
        .folderTree?.cancelForRetirement()
        .placesPage?.cancelForRetirement()
        .load.task.cancel()
        .details.task.cancel()
        .dropSearch()
        .verification.task.cancel()
        .cacheClear.task.cancel()
        for preview in .previews
        {
            preview.task.cancel()
        }
    }

    mtd hasPendingWork()->bool
    {
        if (.folderTree?.hasPendingWork() orelse false) or
           (.placesPage?.hasPendingWork() orelse false) or
           (.load.started and not .load.isDone()) or
           (.details.started and not .details.isDone()) or
           (.durations.started and not .durations.isDone()) or
           (.search.traversal.started and not .search.traversal.isDone()) or
           (.extraction.started and not .extraction.isDone()) or
           (.verification.started and not .verification.isDone()) or
           (.cacheClear.started and not .cacheClear.isDone())
        {
            return true
        }

        for preview in .previews where preview.started and not preview.isDone()
        {
            return true
        }

        return false
    }

    mtd displayPath(path: string)->string
        where result from me or path
    {
        for file in .temporaryFiles where file.file == path
        {
            return file.title
        }

        return path
    }

    // Retains archive ancestry without the presentation spaces used by displayPath.
    // Path operations consume this name; filesystem operations still consume the temporary file.
    mtd const logicalPath(path: string)->string
        where result from me or path
    {
        for file in .temporaryFiles where file.file == path
        {
            return file.child.path
        }

        return path
    }

    private mtd retainsPreview(file: string)->bool
    {
        let information = ref .window.information.preview
        if file == .listing.path or
           file == .requested or
           file == .window.currentFile or
           file == .window.pendingFile or
           file == .window.openingFile.absoluteFileName or
           (.load.started and file == .load.path) or
           (.window.choiceLoad.started and file == .window.choiceLoad.fileName) or
           (.extraction.started and file == .extraction.archiveFile) or
           (.verification.started and file == .verification.fileName) or
           (information.started and file == information.archivePath)
        {
            return true
        }

        for preview in .previews where preview.started and file == preview.archivePath
        {
            return true
        }

        for location in .history.entries where location.count > file.count and
                                               location[file.count] == '\n' and
                                               Utf8.startsWith(deref location, file)
        {
            return true
        }

        return false
    }

    // Releases abandoned branches once no current reader, operation or history references them.
    mtd releasePreviews()
        where ends any ViewerWindow.archivePreviews
    {
        for index in reversed(.temporaryFiles.count)
        {
            let file = ref .temporaryFiles[index]
            if file.external or .retainsPreview(file.file)
            {
                continue
            }

            .window.archivePreviews.remove(file.file)
            .temporaryFiles.removeAtOrdered(index)
        }
    }

    private mtd prioritizeVisible()
    {
        .grid.hovered = Swag.U64.Max
        let tiles = .isThumbnailView() or .grid.rows
        var range: #decltype(.grid.visibleRange())
        if tiles
        {
            range = .grid.visibleRange()
        }

        for preview in .previews where preview.started and not preview.opening and preview.generation == .generation
        {
            var visible = not tiles and preview.index == .selected
            for row in range.first until range.end where .shown[row] == preview.index
            {
                visible = true
                break
            }

            if visible
            {
                continue
            }

            if preview.index < .entries.count
            {
                if preview.online
                {
                    .entries[preview.index].onlinePending = true
                }
                else
                {
                    .entries[preview.index].attempted = false
                }
            }

            preview.generation = Swag.U64.Max
            preview.task.cancel()
        }

        .requestPreview()
    }

    mtd isSelected(index: u64)->bool =>
        .selectedFiles.isEmpty() ? .selected == index : .selectedFiles.contains(index)

    // Returns the paths of the chosen files, in the order they are listed.
    mtd selectionPaths()->Array!{String}
    {
        var result: #returntype
        for index in .selectedEntries()
        {
            result.add(.entries[index].path)
        }

        return result
    }

    // Returns the entries of the chosen files, in the order they are listed. Folders are not
    // files, and an archive or a page without tabs offers nothing to open together.
    mtd selectedEntries()->Array!{u64}
    {
        var result: #returntype
        if .showingPlaces() or .listing.isArchive or not .window.workspace
        {
            return result
        }

        let rows = .list.isLocallyVisible()
        for index, row in .shown where not .entries[index].directory
        {
            let selected = rows ? .list.isLineSelected(cast(u32, row)) : .isSelected(index)
            if selected
            {
                result.add(index)
            }
        }

        return result
    }

    // Opens the entry at `index`, a folder or a file, in a new tab, leaving this one as it is.
    mtd openInNewTab(index: u64)
    {
        let workspace = .window.workspace
        if not workspace or
           index >= .entries.count or
           .entries[index].path.isEmpty()
        {
            return
        }

        if .listing.isArchive
        {
            .openArchiveEntryTab(index)
            return
        }

        .openPathInNewTab(.entries[index].path)
    }

    // Opens `path` in a new tab, leaving this one as it is. The path may belong to a row of this
    // Explorer, which the new tab can retire.
    mtd openPathInNewTab(path: string)
    {
        let workspace = .window.workspace
        if workspace and path.count and workspace.scenes.count < ViewerWorkspace.MaxScenes
        {
            workspace.openDocument(String.from(path), newTab: true)
        }
    }

    mtd openSelection(compare = false)
    {
        let paths = .selectionPaths()
        if paths.count > 1
        {
            .window.workspace!.openScene(paths.toSlice(), compare ? .SideBySide : .Auto, compare)
            return
        }

        .activate(.selected)
    }

    // A file can be dragged out to a reader, and a folder of the disk to any pane to be listed there.
    mtd const isDraggableEntry(index: u64)->bool
        => .isReaderEntry(index) or
           (index < .entries.count and
            .entries[index].directory and
            not .listing.isArchive and
            not .listing.isFileStore)

    mtd const isReaderEntry(index: u64)->bool
    {
        let entry = ref .entries[index]
        return not entry.directory and not entry.archiveLink and not .listing.archive.isDebian()
    }

    // Returns the path of every file on show that a viewer can open, in the order of the page. A
    // wide folder is listed often and stepped through rarely, so the paths are written on demand.
    mtd visibleFiles()->*const Array!{String}
    {
        if .readerFilesDirty
        {
            .readerFilesDirty = false
            .readerFiles.clear()
            for index in .shown where .isReaderEntry(index)
            {
                .readerFiles.add(.readerEntryPath(index))
            }
        }

        return ref .readerFiles
    }

    mtd const readerEntryPath(index: u64)->String
    {
        let path = .entries[index].path
        if .listing.isArchive
        {
            return Format.toString("%/%", .logicalPath(.listing.path), path)
        }

        return String.from(path)
    }

    mtd revealReader(path: string, record = Swag.U64.Max)
    {
        for index, row in .shown where .isReaderEntry(index)
        {
            let entry = .readerEntryPath(index)
            if .listing.isArchive ? entry == path and (record == Swag.U64.Max or .entries[index].archiveIndex == record) : Path.equals(entry, path)
            {
                .revealRow(row)
                return
            }
        }
    }

    mtd openArchiveReader(index: u64, fileStep = false, playback = false, autoplayScene = false)
    {
        .selected = index
        .window.explorerFiles = deref .visibleFiles()
        .window.queueArchiveMember(.readerEntryPath(index), .entries[index].archiveIndex, fileStep, playback, autoplayScene)
        .window.pendingDocumentItem = .listing.showsContents()
        .pendingOpen       = index
        .pendingOpenAction = null
        .requestPreview()
    }

    // Opens a file chosen in the tree, down the chain of panes that follow it: a listing shows it
    // in its folder and a reader opens it. A tree nothing follows only opens it, in its own pane, when
    // `direct` says that the reader asked for more than choosing it.
    mtd openTreeFile(path: string, direct: bool)
    {
        .treeFile = path
        let following = .window.workspace?.linkedFollowingExplorer(.window)
        following?.showFile(path)
        let opened = .window.workspace?.openLinkedExplorerFile(.window, path) orelse false
        if direct and not opened and not following
        {
            .window.queueFile(path, restoreResume: true)
        }
    }

    // Lists the folder of `path` and selects it there.
    mtd showFile(path: string)
    {
        let folder = Path.directoryName(path) orelse ""
        if .listingMatchesRequest and not .showingPlaces() and Path.equals(.listing.path, folder)
        {
            for slot, row in .shown where Path.equals(.entries[slot].path, path)
            {
                .revealRow(row)
                break
            }

            return
        }

        var state = ExplorerFolderState.capture(me)
        state.path     = folder
        state.folder   = ""
        state.query    = ""
        state.selected = path
        state.scroll   = {}
        .navigate(folder, restore: state)
    }

    // The tree lists files until a pane listing folders follows it, unless the reader chose.
    mtd treeShowsFiles()->bool
    {
        if .treeFiles != .Automatic
        {
            return .treeFiles == .Shown
        }

        return .window.workspace?.linkedFollowingExplorer(.window) == null
    }

    mtd setTreeFiles(choice: TreeFilesChoice)
    {
        .treeFiles = choice
        .folderTree?.setShowsFiles(.treeShowsFiles())
        .refreshFolderTreeSelection()
        .refreshFoot()
    }

    mtd activate(index: u64)
    {
        if .load.started or index >= .entries.count
        {
            return
        }

        let entry = ref .entries[index]
        if entry.archiveLink or .listing.archive.isDebian()
        {
            .selected = index
            .leave()
            .showInformation()
        }
        else if entry.directory
        {
            if not .isLocallyVisible()
            {
                .window.closeFile()
            }

            if .listing.isFileStore
            {
                .navigate(.listing.path.toString(), entry.path)
            }
            else if .listing.isArchive
            {
                .navigate(.listing.path, entry.path)
            }
            else if not (.window.workspace?.openLinkedExplorerFolder(.window, entry.path) orelse false)
            {
                .navigate(entry.path)
            }
        }
        else if .listing.isArchive
        {
            if not (.window.workspace?.openLinkedContainerEntry(me, index) orelse false)
            {
                .openArchiveReader(index)
            }
        }
        else if not (.window.workspace?.openLinkedExplorerFile(.window, entry.path) orelse false)
        {
            .window.explorerFiles = deref .visibleFiles()
            .window.queueFile(entry.path, keepSequence: true, restoreResume: true)
        }
    }

    // Names the action opening the chosen item, in the sheet and in the lens alike: where it takes
    // a file up again, or only Open.
    mtd openActionName()->String
    {
        let entry = .selected < .entries.count ? ref .entries[.selected] : null
        if entry and (entry.archiveLink or .listing.archive.isDebian())
        {
            return String.from(appStrings().cmd_Information)
        }

        let point = entry and not entry.directory ? .window.resumePoint(entry.path) : null
        return point ? point.positionText() : String.from(appStrings().cmd_OpenChosen)
    }

    // Submit every useful visible preview; the runtime admits background work for the host.
    mtd requestPreview()
    {
        if .showingPlaces() or
           .listing.isFileStore or
           .clearingCaches or
           .load.started or
           not .listingMatchesRequest or
           .listing.archive.isDebian() or
           (.shown.isEmpty() and .pendingOpen == Swag.U64.Max)
        {
            return
        }

        if .pendingOpen != Swag.U64.Max
        {
            // A cancelled archive preview can still occupy a slot in the shared pool.
            // Its completion will release the slot and request this opening again.
            for preview in .previews where preview.started and
                                           preview.generation != .generation and
                                           not preview.archivePath.isEmpty()
            {
                return
            }
        }

        .refreshPreviewTheme()
        .refreshPreviewSettings()

        for preview in .previews where not preview.started
        {
            if not .startPreview(preview)
            {
                return
            }
        }

        for
        {
            let preview = Memory.new!{ExplorerPreview}()
            .previews.add(preview)
            if not .startPreview(preview)
            {
                return
            }
        }
    }

    private mtd refreshPreviewTheme()
    {
        let palette = thumbnailPalette(.window.themeColors())
        if .previewPalette == .Neutral
        {
            .previewPalette = palette
            return
        }

        if palette == .previewPalette
        {
            return
        }

        for preview in .previews where preview.started and
                                       not preview.opening and
                                       thumbnailUsesTheme(ref .window.index, preview.path)
        {
            preview.task.cancel()
            if preview.generation == .generation and preview.index < .entries.count
            {
                .entries[preview.index].attempted = false
            }
        }

        for position in reversed(.cached.count)
        {
            let entry  = ref .entries[.cached[position]]
            let themed = entry.previewReader.isEmpty() ? thumbnailUsesTheme(ref .window.index, entry.viewerFileName()) :
                         thumbnailKindUsesTheme(entry.previewReader)
            if not entry.directory and themed
            {
                .app().renderer.removeTexture(ref entry.texture)
                entry.texture        = {}
                entry.framing        = {}
                entry.attempted      = false
                entry.previewFailure = .None
                .cached.removeAtOrdered(position)
            }
        }

        .previewPalette = palette
        .grid.invalidate()
    }

    mtd refreshPreviewSettings()
    {
        let settings = ThumbnailSettings.capture(.window,
                                                 localArtworkOnly: .artworkSource == .Local,
                                                 previewEpoch: .previewEpoch,
                                                 includeTheme: false)
        if .previewSettings == settings
        {
            return
        }

        // The first snapshot precedes all jobs; later changes retire every old publication.
        if not .previewSettings.isEmpty()
        {
            .retirePreviews()
        }

        .previewSettings = settings
    }

    private mtd retirePreviews()
    {
        // Extracting an opened archive member does not depend on its thumbnail appearance.
        for preview in .previews
        {
            if preview.opening and preview.generation == .generation
            {
                preview.generation += 1
            }
            else
            {
                preview.task.cancel()
            }
        }

        .generation += 1
        .clearTextures()
        for ref entry in .entries
        {
            entry.attempted      = false
            entry.onlinePending  = false
            entry.previewFailure = .None
            entry.media.setMovie({})
            entry.media.setMusic({})
        }

        .showMediaInfo()
        .grid.invalidate()
    }

    // Returns the active slot for a tile, including work waiting for GUI publication.
    mtd previewSlot(index: u64)->u64
    {
        for preview, slot in .previews where preview.started and
                                             not preview.opening and
                                             preview.generation == .generation and
                                             preview.index == index
        {
            return slot
        }

        return Swag.U64.Max
    }

    private mtd startPreview(preview: *ExplorerPreview)->bool
    {
        if .load.started or (not .isVisible() and .pendingOpen == Swag.U64.Max)
        {
            return false
        }

        var wanted  = .pendingOpen
        var online  = false
        let opening = wanted != Swag.U64.Max
        if not opening
        {
            if .mode == .Names or .mode == .Details
            {
                if .selected >= .entries.count
                {
                    return false
                }

                let selected = ref .entries[.selected]
                if selected.archiveLink
                {
                    return false
                }

                var pluginIndex: u64
                let movie = File.exists(selected.path) and
                            .window.index.namePlugin(selected.path, ref pluginIndex) and
                            .window.index.plugins[pluginIndex].key == "video"
                let music = File.exists(selected.path) and albumAudio(selected.path)
                if (selected.directory and selected.albumTrack.isEmpty()) or
                   (selected.attempted and not selected.onlinePending) or
                   not (movie or music or .grid.rows) or
                   .previewSlot(.selected) != Swag.U64.Max
                {
                    return false
                }

                wanted = .selected
                online = selected.onlinePending
            }
            else
            {
                let range = .grid.visibleRange()
                for row in Math.min(range.first, .shown.count) until Math.min(range.end, .shown.count)
                {
                    let index = .shown[row]
                    if index < .entries.count and
                       not .entries[index].archiveLink and
                       (not .entries[index].directory or
                        not .entries[index].albumTrack.isEmpty() or
                        .grid.board != .Covers or
                        .entries[index].children == Swag.U64.Max) and
                       not .entries[index].attempted and
                       .previewSlot(index) == Swag.U64.Max
                    {
                        wanted = index
                        break
                    }
                }

                // Music keeps its local cover pass before online enrichment.
                if wanted == Swag.U64.Max
                {
                    for row in Math.min(range.first, .shown.count) until Math.min(range.end, .shown.count)
                    {
                        let index = .shown[row]
                        if index < .entries.count and
                           .entries[index].onlinePending and
                           .previewSlot(index) == Swag.U64.Max
                        {
                            wanted = index
                            online = true
                            break
                        }
                    }
                }
            }
        }

        if wanted >= .entries.count
        {
            return false
        }

        if not opening and not online and .cached.count >= thumbnailCacheLimit()
        {
            let range = .grid.visibleRange()
            var evict = Swag.U64.Max
            for cached, position in .cached
            {
                var visible = false
                for row in Math.min(range.first, .shown.count) until Math.min(range.end, .shown.count) where .shown[row] == cached
                {
                    visible = true
                }

                if not visible
                {
                    evict = position
                    break
                }
            }

            if evict == Swag.U64.Max
            {
                return false
            }

            let old = .cached[evict]
            .app().renderer.removeTexture(ref .entries[old].texture)
            .entries[old].attempted = false
            .cached.removeAtOrdered(evict)
            if old == .selected
            {
                .showMediaInfo()
            }
        }

        let entry = ref .entries[wanted]
        if .listing.isArchive and entry.archiveIndex >= .listing.archive.entries.count
        {
            return false
        }

        preview.openAction     = opening ? .pendingOpenAction : null
        .pendingOpen           = Swag.U64.Max
        .pendingOpenAction     = null
        preview.path           = entry.path
        preview.mediaFile      = entry.albumTrack
        preview.musicArtwork   = .showsMusicArtwork() or not entry.albumTrack.isEmpty()
        preview.index          = wanted
        preview.generation     = .generation
        preview.opening        = opening
        preview.settings       = ThumbnailSettings.capture(.window, entry, localArtworkOnly: .artworkSource == .Local, previewEpoch: .previewEpoch)
        preview.archivePath    = .listing.isArchive ? .listing.path : {}
        preview.privacy        = .listing.isArchive ? .window.privacy.policy(.listing.path) : {}
        preview.archiveVersion = .listing.archive.sourceVersion
        if .listing.isArchive
        {
            preview.entry         = .listing.archive.entries[entry.archiveIndex]
            preview.archiveRecord = entry.archiveIndex
            preview.archiveBudget = .archiveBudgetFor(.listing.path)
        }

        if not opening and
           not online and
           preview.archivePath.isEmpty() and
           not albumAudio(entry.path) and
           Reader.canOpen(entry.path)
        {
            let settings = catch ThumbnailSettings.decode(preview.settings) orelse {}
            if onlinePreviewWanted(entry.path, ref settings, entry.duration)
            {
                online = true
            }
        }

        preview.online       = online
        preview.folderMosaic = .showsFolderMosaic(entry)
        entry.attempted      = true
        if not opening
        {
            entry.previewFailure = .None
        }

        if online
        {
            entry.onlinePending = false
        }

        preview.start(me, durationHint: entry.duration)
        .grid.invalidate()
        return true
    }
}

impl IWnd for Explorer
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        .wnd.IWnd.onPaint(evt)
        .window.paintPaneFocusMark(evt.paintContext.painter, me)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .layoutTools()
        .fitDensity()
    }

    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        // A drag released over its own listing must not bubble up and open the source file.
        evt.accepted = .draggingFile
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .loadingTimer
        {
            .updateFolderSpinner(Time.monotonicMicroseconds())
            return
        }

        if evt.timer == .search.timer
        {
            .pollSearch()
            return
        }

        if evt.timer != .watchTimer
        {
            evt.accepted = false
            return
        }

        // The results answer the moment they were asked; the changes wait for the folder's own rows.
        if .load.started or .search.active
        {
            return
        }

        if .refreshFolderSizes()
        {
            if .sortColumn == 2
            {
                .sortPublishedEntries()
            }

            .fill()
        }

        let now = Time.monotonicMicroseconds()
        if .pollFolderChanges() and not .watchRefreshAt
        {
            .watchRefreshAt = now + .watchDebounce
        }

        if .watchRefreshAt and now >= .watchRefreshAt
        {
            .startListing()
            .watchReload = true
        }
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .cacheClear.claim(evt)
        {
            .cacheClear.wait()
            .clearingCaches = false
            .cacheRoot.clear()
            .setStatus("")
            for preview in .previews
            {
                Memory.delete(preview)
            }

            .previews.clear()
            .previews.add(Memory.new!{ExplorerPreview}())
            if not .toast
            {
                .toast = Toast.create(me, "scope.explorer.toast")
            }

            if .cacheClear.error.isEmpty()
            {
                .toast.show(appStrings().explore_CachesCleared)
            }
            else
            {
                .toast.show(appStrings().explore_CacheClearFailed, .cacheClear.error, .Failure)
            }

            .requestPreview()
            return
        }

        if .verification.claim(evt)
        {
            .finishArchiveVerification()
            .releasePreviews()
            return
        }

        if .extraction.claim(evt)
        {
            .finishExtraction()
            .releasePreviews()
            return
        }

        if .search.traversal.claim(evt)
        {
            .finishTraversal()
            return
        }

        if .load.claim(evt)
        {
            var listing: ExplorerListing
            let error = .load.finish(ref listing)
            if .showingPlaces()
            {
                return
            }

            if .load.path != .requested or
               .load.folder != .requestedFolder or
               .load.sortColumn != .sortColumn or
               .load.descending != .descending or
               .refreshPending
            {
                .refreshPending = false
                .startListing()
                return
            }

            .updateWatchTimer()
            if not error.isEmpty()
            {
                .showListingFailure(error)
                return
            }

            let keepPreviews = .watchReload and not listing.isArchive and Path.equals(.listing.path, listing.path)
            .watchReload = false
            if keepPreviews
            {
                if .pollFolderChanges() and not .watchRefreshAt
                {
                    .watchRefreshAt = Time.monotonicMicroseconds() + .watchDebounce
                }

                .retainOpenWrites(ref listing)
                if .matchesWatchedListing(listing.entries.toSlice())
                {
                    .requestListingDetails()
                    .requestPreview()
                    return
                }

                .leave()
            }

            if not .restoringView and
               Path.equals(.listing.path, listing.path) and
               .folder == .requestedFolder
            {
                .restoredView  = ExplorerFolderState.capture(me)
                .restoringView = true
            }

            // A watcher event is a hint. Only follow a rename confirmed by the fresh listing,
            // and never override a selection made while enumeration was in flight.
            var oldName, newName: String
            if keepPreviews and .restoringView and not .load.renameFrom.isEmpty() and .restoredView.selected == .load.renameFrom
            {
                for ref entry in listing.entries where entry.path == .load.renameTo
                {
                    oldName = Path.fileName(.load.renameFrom) orelse ""
                    newName = entry.name
                    .restoredView.selected = entry.path
                    break
                }
            }

            .load.renameFrom.clear()
            .load.renameTo.clear()
            .failure.hide()
            .replaced.wait()
            .replaced.archive = #move .listing.archive
            .listing = #move listing
            Viewers.Archive.releaseModelScene(keptPath: .listing.path)
            if not .listing.isArchive and archiveColumnOnly(.sortColumn)
            {
                // The listing already stands by name, which these columns leave a folder.
                .sortColumn = 0
            }

            .forgetStaleVerification()
            if .listing.isFileStore and not Path.equals(.requested, .listing.path)
            {
                .requested = .listing.path
                .requestedFolder.clear()
                .updateBreadcrumb()
            }

            .folder = .requestedFolder
            .listingMatchesRequest = true
            .listingRevision       += 1
            .publish(keepPreviews)
            if not oldName.isEmpty() and not newName.isEmpty()
            {
                if not .toast
                {
                    .toast = Toast.create(me, "scope.explorer.toast")
                }

                .toast.show(Format.toString(appStrings().explore_Renamed, newName), oldName)
            }

            if not .search.reveal.isEmpty()
            {
                let reveal = #move .search.reveal
                .revealPath(reveal)
            }

            if .listing.isArchive and
               .folder.isEmpty() and
               .nativeArchivePath() == .listing.path and
               (not .window.viewerRecentArchive.count or not Path.equals(.window.viewerRecentArchive, .listing.path))
            {
                .window.viewerRecentArchive = .listing.path
                .window.rememberViewerRecent(.listing.path, "archive")
            }

            .warmListingIndex()
            .updateFolderSpinner(Time.monotonicMicroseconds())
            .requestListingDetails()
            .requestDurations()
            .releasePreviews()
            .continueSource()
        }
        else if .durations.claim(evt)
        {
            // The lines of the listing are written as they are painted.
            if .durations.finish(me)
            {
                .list.listView.invalidate()
                .showMediaInfo()
            }

            .requestDurations()
        }
        else if .details.claim(evt)
        {
            let superseded = .details.revision != .listingRevision or .details.task.isCancelled()
            if .details.finish(me)
            {
                if .sortColumn == 8 or .sortColumn == 9
                {
                    .sortPublishedEntries()
                }

                .fill(preserveListSelection: true)
            }

            if superseded
            {
                .requestListingDetails()
            }
        }
        else
        {
            for preview in .previews where preview.claim(evt)
            {
                preview.wait()
                .refreshPreviewTheme()
                .refreshPreviewSettings()
                .grid.invalidate()
                let stalePalette = not preview.opening and
                                   preview.service.palette != .Neutral and
                                   preview.service.palette != .previewPalette and
                                   preview.themeSensitive
                let current = preview.generation == .generation and
                              not preview.task.isCancelled() and
                              not stalePalette
                if not current
                {
                    preview.clearTemporary()
                    if stalePalette and
                       preview.generation == .generation and
                       preview.index < .entries.count
                    {
                        .entries[preview.index].attempted = false
                    }
                }

                let extracted = not preview.temporary.isEmpty()
                if extracted
                {
                    let title   = Format.toString("% / %", .displayPath(preview.archivePath), preview.path)
                    let parent  = .logicalPath(preview.archivePath)
                    let path    = Format.toString("%/%", parent, preview.entry.path)
                    let archive = String.from(.sourceArchivePath(preview.archivePath))
                    .window.privacy.inherit(preview.temporary, preview.archivePath)
                    .temporaryFiles.add({
                        file: #move preview.temporary,
                        title: title,
                        archive: archive,
                        parentFile: preview.archivePath,
                        record: preview.archiveRecord,
                        external: preview.openAction != null and preview.openAction != TabCommands.OpenItem,
                        child: {
                            path: path,
                            parentPath: String.from(parent),
                            parentVersion: preview.archiveVersion,
                            member: preview.entry,
                            packedRange: preview.archiveRange,
                            budget: preview.archiveBudget}})
                }

                if current
                {
                    if not preview.opening
                    {
                        .entries[preview.index].previewFailure = preview.failure
                    }

                    if not preview.opening and preview.durationHint
                    {
                        .entries[preview.index].duration = preview.durationHint
                    }

                    if not preview.opening and not preview.online
                    {
                        .entries[preview.index].onlinePending = preview.needsOnline
                    }

                    if preview.opening
                    {
                        if preview.openAction == TabCommands.OpenItem
                        {
                            .finishSource(extracted and preview.error.isEmpty() ? .temporaryFiles.back().file.toString() : "", preview.error)
                        }
                        else if let action = preview.openAction
                        {
                            if preview.error.isEmpty() and extracted
                            {
                                .window.runFileAction(action, .temporaryFiles.back().file)
                            }
                            else
                            {
                                .setStatus(preview.error)
                            }
                        }
                        else if preview.error.isEmpty() and extracted
                        {
                            .window.finishArchiveMember(.temporaryFiles.back().file)
                        }
                        else
                        {
                            .window.finishArchiveMember("", preview.error)
                        }
                    }
                    else if preview.image.isValid() and (preview.online or not preview.needsOnline)
                    {
                        if .entries[preview.index].directory and not preview.mediaFile.isEmpty()
                        {
                            .entries[preview.index].albumTrack = preview.mediaFile
                        }

                        let uploaded = .app().renderer.addImage(preview.image)
                        if not uploaded.isValid()
                        {
                            .entries[preview.index].previewFailure = .Error
                            .requestPreview()
                            return
                        }

                        let replacing = .entries[preview.index].texture.isValid()
                        if not replacing and .cached.count >= thumbnailCacheLimit()
                        {
                            let old = .cached[0]
                            .app().renderer.removeTexture(ref .entries[old].texture)
                            .entries[old].attempted = false
                            .cached.removeAtOrdered(0)
                            if old == .selected
                            {
                                .showMediaInfo()
                            }
                        }

                        if replacing
                        {
                            .app().renderer.removeTexture(ref .entries[preview.index].texture)
                        }

                        .entries[preview.index].texture       = uploaded
                        .entries[preview.index].previewStart  = .grid.previewArrival(replacing)
                        .entries[preview.index].framing       = preview.framing
                        .entries[preview.index].previewReader = preview.readerKey
                        .entries[preview.index].media.setMosaic(folderMosaic(ref preview.image))
                        if .entries[preview.index].mosaic().held != Swag.U64.Max and .entries[preview.index].children == Swag.U64.Max
                        {
                            .entries[preview.index].children = .entries[preview.index].mosaic().held
                        }

                        let duration = thumbnailDuration(ref preview.image)
                        // A preview that could not tell keeps what the column already read.
                        if duration
                        {
                            .entries[preview.index].duration = duration
                        }

                        .entries[preview.index].media.setMovie(MovieSummary.fromImage(ref preview.image))
                        let technical = MediaInfoData.fromVideoThumbnail(ref preview.image)
                        if technical.rows.count
                        {
                            .entries[preview.index].technical = #move technical
                        }

                        var music      = MusicSummary.fromImage(ref preview.image)
                        let localMusic = .entries[preview.index].music()
                        if not localMusic.track.isEmpty()
                        {
                            music.track = localMusic.track
                        }

                        if not localMusic.albumArtist.isEmpty()
                        {
                            music.albumArtist = localMusic.albumArtist
                        }

                        if music.title.isEmpty() and
                           (not .entries[preview.index].albumTrack.isEmpty() or not localMusic.track.isEmpty())
                        {
                            music = deref localMusic
                            if music.title.isEmpty()
                            {
                                music.title = .entries[preview.index].name
                            }
                        }

                        .entries[preview.index].media.setMusic(music)
                        if .selected == preview.index
                        {
                            .showMediaInfo()
                        }

                        if not replacing
                        {
                            .cached.add(preview.index)
                        }

                        if .grid.board == .Album or .grid.board == .Covers
                        {
                            .grid.refreshLayout()
                        }

                        .grid.invalidate()
                    }
                }

                .releasePreviews()
                .requestPreview()
                .startCacheClearWhenIdle()
                return
            }

            evt.accepted = false
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .address.destroy()

        .cancelForRetirement()
        .load.wait()
        .replaced.wait()
        .details.wait()
        .durations.wait()
        .search.traversal.wait()
        .extraction.wait()
        .verification.wait()

        for preview in .previews
        {
            preview.wait()
            preview.clearTemporary()
            Memory.delete(preview)
        }

        .cacheClear.wait()
        .clearTextures()
        for file in .temporaryFiles
        {
            .window.archivePreviews.remove(file.file)
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
            .fill()
        }
        else if evt.kind == .ThemeChanged
        {
            .refreshPreviewTheme()
            .recoverLostPreviews()
            if .isVisible()
            {
                .requestPreview()
            }
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        // Typing in the cell goes to the first name that starts with what was typed.
        let now = Time.monotonicMicroseconds()
        if evt.kind == .Character
        {
            if .typesName(evt, now)
            {
                .typeName(evt.character, now)
                return
            }

            evt.accepted = false
            return
        }

        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        // Inside a word being typed, a letter is no longer the shortcut it is on its own.
        if .jump.isLive(now) and not evt.modifiers.has(.Control) and not evt.modifiers.has(.Alt)
        {
            switch evt.key
            {
            case .I, .P, .Space, .Oem2: return
            default: break
            }
        }

        switch evt.key
        {
        case .L where evt.modifiers.has(.Control): .address.beginEdit()
        case .D where evt.modifiers.has(.Alt):     .address.beginEdit()
        case .Left where evt.modifiers.has(.Alt):  .goBack()
        case .Right where evt.modifiers.has(.Alt): .goForward()
        case .Up where evt.modifiers.has(.Alt):    .goUp()
        case .Back:                                .goUp()
        case .P where evt.modifiers == .None:      .playChosen()
        default:                                   evt.accepted = false
        }
    }
}

private struct ExplorerNameScroll
{
    row:     u64
    tick:    u64
    endTick: u64
    step:    u64
}

// A virtual tile viewport: one painted cell per visible file, independent of directory size.
struct ExplorerGrid
{
    using wnd:       Wnd
    using flow:      ExplorerGridFlow     // Where the cells stand, under the labels of their groups.
    late explorer:   *Explorer
    selectionOpacity: f32 = 1
    boxPending:      bool
    boxActive:       bool
    boxStart:        Math.Point
    boxPoint:        Math.Point
    boxTimer:        maybe *Timer
    previewClock:    f32
    previewMotion:   AnimationHandle
    hoverOpacity:    f32        = 1
    hovered:         u64        = Swag.U64.Max
    selectionAnchor: u64        = Swag.U64.Max
    spinners:        Array!{*Spinner}
    busy:            Array!{bool}     // Which spinners a visible tile claimed during the current paint.
    spinnerUse:      u64
    nameTimer:       maybe *Timer
    nameScrolls:     [2] ExplorerNameScroll     // At most the hovered and selected titles.
    rows:            bool     // Whether the entries stand one per line, as an archive lists them.
    fittingColumns:  bool     // Whether the page, not the reader, is giving the archive columns their widths.
    posters:         bool     // Whether the tiles stand upright, as the posters of a folder of films.
    tile:            Math.Point = {160, 142}
    board:           ExplorerBoard
    places:          Array!{Math.Rectangle}     // Where each album track stands.
    contentHeight:   f32
    albumCover:      Math.Rectangle
    albumText:       Math.Rectangle
    playButton:      maybe *PushButton
    shuffleButton:   maybe *PushButton
}

impl ExplorerGrid
{
    // The air the listing keeps around its tiles: the cell a tile fills under the pointer or the
    // choice, and the focus ring drawn around that cell.
    const CellInset = 12.0

    // The mark of the file a linked cell shows: an Arc dot and the ring of ground around it.
    const LinkedMarkRadius = 4.0
    const LinkedMarkRing   = 2.0

    // The tiles: the air between two of them, the narrowest a tile gets and its height over its
    // width, upright for posters; and the room under a tile for its name and its facts.
    const Gap          = 16.0
    const TileWidth    = 150.0
    const TileAspect   = 3.0 / 4.0
    const PosterWidth  = 170.0
    const PosterAspect = 1.38

    // Reveal the whole name even when the overflow would take too long at one pixel per tick.
    const NameScrollInterval: Time.Duration = 50_ms
    const NameScrollMaxTicks = 100_u64

    // One album: the side of its cover, the air between the cover and the tracks, and the pitch of
    // a track.
    const CoverSide  = 280.0
    const AlbumGap   = 48.0
    const TrackPitch = 38.0
    const AlbumHead  = 156.0

    // Archive rows share their column bounds with the header above the viewport.
    const RowPitch         = 34.0
    const RatioWidth       = 64.0
    const ArchiveCellInset = 12.0

    // The least a reader can leave an archive column: a glyph and a few letters of the name, or
    // an ellipsized reading.
    const ArchiveNameMinimum   = 96.0_f32
    const ArchiveColumnMinimum = 48.0_f32

    // Reuses standard animated marks for every visible tile waiting for a final preview.
    mtd ensureSpinners(count: u64)
        where ends .busy
        where ends .children
        where ends .spinners
    {
        while .spinners.count < count
        {
            with let spinner = Spinner.create(me)
            {
                .backgroundStyle = .Transparent
                .hide()
                .hookOnEvent = func|grid = me|(_, evt)
                {
                    if evt is MouseEvent as mouse
                    {
                        grid.itf.onMouseEvent(mouse)
                        return true
                    }

                    return false
                }
            }

            .spinners.add(spinner)
        }

        .busy.resize(.spinners.count)
    }

    mtd rowAt(point: Math.Point)->u64
    {
        if .board == .Album
        {
            let at = point + .scrollPos
            for place, row in .places where place.width > 0 and place.contains(at)
            {
                return row
            }

            return Swag.U64.Max
        }

        if point.y < .flow.pinned(.scrollPos.y).bottom
        {
            return Swag.U64.Max
        }

        return .flow.rowAt(point + .scrollPos - Math.Point{CellInset, 0}, .rows ? 0 : Gap)
    }

    // Stands the cells under the labels of the groups. An album is one page of its own.
    private mtd arrangeCells()
    {
        var groups: [..] const ListSection = []
        if .board != .Album
        {
            groups = .explorer.groups.toSlice()
        }

        .flow.arrange(groups,
                      .explorer.shown.count,
                      .themeMetrics().inspector_SectionHeight,
                      CellInset,
                      insetLines: not .rows)
    }

    // Paints the labels of the visible groups: the pinned one, then those standing further down.
    private mtd paintGroupLabels(painter: *Painter)
    {
        let pinned = .flow.pinned(.scrollPos.y)
        let height = .flow.headingHeight
        let left   = CellInset + (.rows ? ArchiveCellInset : 0)
        var rect   = Math.Rectangle{.scrollPos.x + left, .scrollPos.y + pinned.bottom - height,
                                    Math.max(.clientRect().width - 2 * left, 0), height}
        SectionLabel.paint(me, painter, rect, .explorer.groups[pinned.band].title)
        for index in pinned.band + 1 until .flow.bands.count
        {
            rect.y = .flow.bands[index].top
            if rect.y >= .scrollPos.y + .clientRect().height
            {
                break
            }

            SectionLabel.paint(me, painter, rect, .explorer.groups[index].title)
        }
    }

    mtd refreshLayout()
    {
        if .rows
        {
            .stopTimer(ref .nameTimer)
            .board   = .Grid
            .posters = false
            .refreshAlbumButtons()
            .columns = 1
            .cell    = Math.Point{Math.max(.clientRect().width - 2 * CellInset, 0), RowPitch}
            .fitArchiveColumns()

            // Rows are as wide as their columns, and the page scrolls only when they pass its edge.
            let header   = .explorer.archiveHeader
            let last     = cast(u32, header.items.count) - 1
            let content  = header.itemPositionAt(last) + header.itemWidthAt(last) - header.padding.x
            let overflow = content > .cell.x + 0.5
            if overflow
            {
                .cell.x = content
            }

            .arrangeCells()
            .explorer.scroll.setScrollSize(overflow ? content + 2 * CellInset : 0, .flow.contentHeight)
            .invalidate()
            return
        }

        // Every tile has the same size and the grid fills the width of the page: as many columns
        // as the narrowest tile allows, the tiles sharing what is left. A folder of films stands
        // its posters upright; anything else on a tile a little wider than tall.
        .board   = .explorer.listingBoard()
        .posters = .board == .Posters
        .refreshAlbumButtons()
        if .board == .Album
        {
            .stopTimer(ref .nameTimer)
            .layoutAlbum()
            .arrangeCells()
            return
        }

        let aspect = .posters ? PosterAspect :
                     (.board == .Covers ? 1.0 :
                      (.board == .Grid and .explorer.previewAspect == ExplorerFilmPreviewAspect ?
                       ExplorerFilmTileAspect : TileAspect))
        var narrowest = .posters ? PosterWidth : TileWidth
        switch .explorer.mode
        {
        case .Small: narrowest *= 0.75
        case .Large: narrowest *= 1.4
        default:     break
        }

        let room = Math.max(.clientRect().width - 2 * CellInset, 1)
        .columns = Math.max(1_u64, cast(u64, (room + Gap) / (narrowest + Gap)))
        let width = Math.floor((room - Gap * cast(f32, .columns - 1)) / cast(f32, .columns))
        .tile = Math.Point{width, Math.round(width * cast(f32, aspect))}
        .cell = Math.Point{width + Gap, .tile.y + (.explorer.showTileCaption ? FileTile.captionHeight(me) : 0) + Gap}
        .arrangeCells()
        .explorer.scroll.setScrollSize(0, .flow.contentHeight)
        .invalidate()
        .startNameScroll()
    }

    // Returns the width the archive columns share in the page, without the gaps between them.
    private mtd archiveColumnRoom()->f32
    {
        let gaps = cast(f32, .explorer.archiveHeader.items.count - 1) * .themeMetrics().header_Separator
        return Math.max(.clientRect().width - 2 * CellInset - gaps, 0)
    }

    // Gives each archive column the width the reader chose, or its share of the page.
    mtd fitArchiveColumns()
        where ends any Header.items
    {
        let header = .explorer.archiveHeader
        let room   = .archiveColumnRoom()

        // Keep the name and unpacked length first as the listing narrows. Information exposes
        // the member's complete metadata at any width.
        let raw: f32 = room >= 176 ? Math.clamp(Math.floor(room * 0.20), 88.0, 164.0) : 0

        // What a document holds has no date, packed size, method or permissions of its own.
        let archive              = not .explorer.listing.showsContents()
        let date:        f32     = archive and room >= 320 ? Math.clamp(Math.floor(room * 0.22), 112.0, 136.0) : 0
        let packed:      f32     = archive and room >= 480 ? Math.clamp(Math.floor(room * 0.23), 110.0, 164.0) : 0
        let method:      f32     = archive and room >= 712 ? 108.0 : 0
        let permissions: f32     = archive and room >= 832 ? 114.0 : 0
        let name                 = room - packed - raw - date - method - permissions
        let shares:      [6] f32 = [name, packed, raw, date, method, permissions]

        .fittingColumns = true
        defer .fittingColumns = false
        for share, index in shares
        {
            let position = cast(u32, index)
            let chosen   = share > 0 or archive ? .explorer.archiveColumnWidths[index] : 0
            let width    = chosen > 0 ? chosen : share
            let minimum  = index == 0 ? ArchiveNameMinimum : ArchiveColumnMinimum
            header.setItemWidthLimits(position, minimum: Math.min(width, minimum))
            header.setItemWidth(position, width)

            // A column the page has no room for leaves no separator behind.
            header.itemAt(position).isResizable = width > 0
            header.itemAt(position).name        = archiveColumnTitle(ArchiveColumnValues[index], not archive)
        }
    }

    // Keeps the widths a dragged separator leaves. Every visible column stops following the page,
    // so the others hold their place under the pointer; the hidden ones still come back with room.
    mtd adoptArchiveColumns()
    {
        if .fittingColumns
        {
            return
        }

        let header = .explorer.archiveHeader
        for index in ArchiveColumnValues.count
        {
            let width = header.itemWidthAt(cast(u32, index))
            if width > 0
            {
                .explorer.archiveColumnWidths[index] = width
            }
        }

        .refreshLayout()
    }

    // Narrows or widens the visible archive columns so they exactly fill the page, as
    // [[Explorer.fitColumns]] does for a folder.
    mtd fillArchiveColumns()
    {
        let header = .explorer.archiveHeader
        let room   = .archiveColumnRoom()
        var others = 0.0_f32
        for index in 1 until ArchiveColumnValues.count
        {
            others += header.itemWidthAt(cast(u32, index))
        }

        var scale = 1.0_f32
        if others > 0 and room - others < Explorer.MinimumNameWidth
        {
            scale = Math.clamp((room - Explorer.MinimumNameWidth) / others, 0.5, 1)
        }

        var left = room
        for index in 1 until ArchiveColumnValues.count
        {
            let width = header.itemWidthAt(cast(u32, index))
            if width > 0
            {
                let fitted = Math.max(Math.floor(width * scale), ArchiveColumnMinimum)
                .explorer.archiveColumnWidths[index] = fitted
                left -= fitted
            }
        }

        .explorer.archiveColumnWidths[0] = Math.max(left, ArchiveNameMinimum)
        .refreshLayout()
    }

    // Lays one album out: its cover at the left, then at its right its title over its tracks, one
    // per line.
    mtd layoutAlbum()
    {
        let explorer = .explorer
        let width    = Math.max(.clientRect().width - 2 * CellInset, 1)
        let metrics  = .themeMetrics()
        let stacked  = width < CoverSide * 2 + AlbumGap
        let cover    = Math.min(stacked ? TileWidth : CoverSide, width)
        .albumCover = Math.Rectangle{CellInset, CellInset, cover, cover}
        let gap   = stacked ? metrics.floating_Inset : AlbumGap
        let textX = CellInset + cover + gap
        .albumText = Math.Rectangle{textX, CellInset, Math.max(width - cover - gap, 1), AlbumHead}
        .places.clear()
        .places.resize(explorer.shown.count)
        .columns = 1
        .cell    = Math.Point{stacked ? width : .albumText.width, TrackPitch}
        var y = stacked ? Math.max(.albumText.bottom(), .albumCover.bottom() + metrics.btnPush_Height + AlbumGap) : .albumText.bottom()
        for index, at in explorer.shown
        {
            let entry = ref explorer.entries[index]
            if entry.directory or entry.readName(ref explorer.window.index).icon != .FileAudio
            {
                continue
            }

            .places[at] = Math.Rectangle{stacked ? CellInset : .albumText.x, y, .cell.x, TrackPitch - 4}
            y += TrackPitch
        }

        .contentHeight = Math.max(y, CellInset + CoverSide + 80) + CellInset
        explorer.scroll.setScrollSize(0, .contentHeight)
        .refreshAlbumButtons()
        .invalidate()
    }

    // Shows Play and Shuffle under the cover of an album, and hides them otherwise.
    mtd refreshAlbumButtons()
    {
        let album = .board == .Album
        if album and not .playButton
        {
            let play    = PushButton.create(me, appStrings().explore_Play, {}, ViewerCommands.AlbumPlay, .Strong)
            let shuffle = PushButton.create(me, appStrings().explore_Shuffle, {}, ViewerCommands.AlbumShuffle)

            .playButton    = play
            .shuffleButton = shuffle
        }

        if not .playButton
        {
            return
        }

        let height = .themeMetrics().btnPush_Height
        let top    = .albumCover.bottom() + .themeMetrics().infoSheet_BlockGap
        .playButton.setPosition(Math.Rectangle{CellInset, top, 96, height})
        .shuffleButton!.setPosition(Math.Rectangle{CellInset + 106, top, 96, height})
        .playButton.setText(appStrings().explore_Play)
        .shuffleButton.setText(appStrings().explore_Shuffle)
        .playButton.show(album)
        .shuffleButton.show(album)
    }

    // Returns the row that keeps its height on screen while the tiles change size: the one under the
    // pointer, else the chosen one when it is on screen, else the first one when nothing is chosen.
    mtd sizeAnchor()->u64
    {
        if .hovered < .explorer.shown.count
        {
            return .hovered
        }

        let range = .visibleRange()
        for row in range.first until range.end
        {
            let tile = .tileRect(row)
            if tile.y < .scrollPos.y + .flow.pinned(.scrollPos.y).bottom or tile.y >= .scrollPos.y + .clientRect().height
            {
                continue
            }

            if .explorer.selected >= .explorer.entries.count or .explorer.shown[row] == .explorer.selected
            {
                return row
            }
        }

        return Swag.U64.Max
    }

    // Returns where the tile of `row` stands in the grid.
    mtd tileRect(row: u64)->Math.Rectangle
    {
        if .board == .Album and row < .places.count
        {
            return .places[row]
        }

        let place = .flow.place(row)
        return Math.Rectangle{CellInset + place.x, place.y, .tile.x, .tile.y}
    }

    // A tile's caption and selection ring reach outside its image rectangle.
    private mtd tilePaintRect(tile: Math.Rectangle)->Math.Rectangle
    {
        var rect    = FileTile.cellRect(me, tile, .explorer.showTileCaption)
        let metrics = .themeMetrics()

        // Keep the focus ring and its antialiased fringe inside the repaint.
        rect.inflate(metrics.focusRing_Offset + metrics.focusRing_Size + 1)
        return rect
    }

    private mtd invalidateTile(row: u64)
    {
        if row >= .explorer.shown.count
        {
            return
        }

        var rect = .tilePaintRect(.tileRect(row))
        rect.offset(-.scrollPos.x, -.scrollPos.y)
        rect.intersect(.clientRect())
        .invalidateRect(rect)
    }

    // One linear clock drives the entire visible batch. Never keep a pointer into
    // the listing across a sort, a refresh or an eviction from the texture cache.
    mtd previewArrival(replacing: bool)->f32
    {
        if replacing or .rows or not .isVisible() or .app().isReducedMotion()
        {
            return -1
        }

        let start = .previewClock
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_PageSeconds)
        options.easing   = .Linear
        .app().animator.cancel(.previewMotion)
        .previewMotion = .app().animator.animateF32(me, AnimationChannel.from("Scope.Grid.Previews"), start, start + 1, func(grid, value) { grid.previewClock = value }, options)
        return start
    }

    // How much of the preview of `entry` has come in since it was published.
    mtd previewOpacity(entry: *const ExplorerEntry)->f32 =>
        .app().animator.isActive(.previewMotion) ? Math.saturate(.previewClock - entry.previewStart) : 1

    // The virtual grid supplies data and custom document previews; Gui owns the tile rendering.
    mtd paintTile(painter: *Painter, row: u64, tile: Math.Rectangle)
    {
        let index   = .explorer.shown[row]
        let entry   = ref .explorer.entries[index]
        let glyph   = entry.archiveLink ? .theme().icon(.Link, 32) : .theme().fileGlyph(entry.directory ? entry.path.toString() : entry.name.toString(), entry.directory, 32)
        let name    = safeMediaText(.tileName(entry))
        let facts   = .reading(entry)
        let size    = .sizeText(entry)
        let hovered = .hovered == row
        let badge   = hovered and entry.duration and not .explorer.showTileCaption and not .posters ? formatDuration(entry.duration) : String{}
        var content: FileTile.Content
        content.texture = entry.texture
        content.icon    = glyph

        // A folder is drawn as one, holding its first items; it needs no glyph to be read.
        var inside: [4] FileTile.FolderItem
        content.folder = .explorer.showsFolderMosaic(entry)
        if content.folder
        {
            content.texture    = {}
            content.emptyLabel = appStrings().explore_FolderEmpty
            content.held       = entry.children == 0 ? 0 : Swag.U64.Max
            let mosaic = entry.mosaic()
            if entry.texture.isValid() and mosaic.held != Swag.U64.Max
            {
                let side = cast(f32, entry.texture.width) * 0.5
                for slot in mosaic.count
                {
                    let item = ref inside[slot]
                    switch mosaic.kinds[slot]
                    {
                    case .Image:
                        item.texture = entry.texture
                        if not mosaic.wholePicture
                        {
                            item.source = {cast(f32, slot % 2) * side, cast(f32, slot / 2) * side, side, side}
                        }

                    case .Folder:
                        item.folder = true

                    case .File:
                        item.icon = .theme().fileGlyph(mosaic.names[slot], false, 16)
                    }
                }

                content.held   = mosaic.held
                content.inside = inside[0 until mosaic.count]
            }
        }

        // A picture already says what a file is; a glyph names the kind of a cell without one.
        if .explorer.showTileCaption and not content.folder and not entry.texture.isValid()
        {
            content.captionIcon = .explorer.entryIcon(index, .themeMetrics().chevron_Size)
        }

        // What a folder holds stands where a file's size does, so every cell reads its weight
        // at the same side.
        content.name = name
        if entry.directory
        {
            content.detail = facts
        }
        else
        {
            content.facts  = facts
            content.detail = size
        }

        // Where a result lies tells more than what it measures: its name is known already.
        if .explorer.search.active
        {
            content.facts  = .explorer.locationOf(entry)
            content.detail = entry.directory ? "" : size.toString()
        }

        content.badge       = badge
        content.placeholder = thumbnailFailureLabel(entry.previewFailure)

        var options: FileTile.Options
        options.fit              = .Contain
        options.hovered          = hovered
        options.hoverOpacity     = .hoverOpacity
        options.imageOpacity     = .previewOpacity(entry)
        options.selected         = .explorer.isSelected(index)
        options.selectionOpacity = index == .explorer.selected ? .selectionOpacity : 1
        options.focused          = index == .explorer.selected and .showsFocusRing()
        options.showCaption      = .explorer.showTileCaption
        for scroll in .nameScrolls where scroll.endTick and scroll.row == row
        {
            options.nameTick = scroll.tick
        }

        options.previewPainter = func|grid = me, index|(_, painter, tile)->bool
        {
            let entry = ref grid.explorer.entries[index]
            let glyph = grid.theme().fileGlyph(entry.directory ? entry.path.toString() : entry.name.toString(), entry.directory, 16)
            if entry.texture.isValid() and
               (entry.texture.width > 1 or
                entry.texture.height > 1 or
                glyph.index == cast(s32, ThemeIcons.FileImage) or
                glyph.index == cast(s32, ThemeIcons.FileVideo))
            {
                let shape: ThumbnailShape = grid.posters ? .Poster :
                                            (grid.board == .Covers ? .Square :
                                             (grid.explorer.previewAspect == ExplorerFilmPreviewAspect ? .Wide : .Grid))
                entry.framing.paint(grid, painter, entry.texture, tile, shape, grid.thumbnailPresentation(entry), grid.previewOpacity(entry))
                return true
            }

            if grid.board == .Covers and entry.texture.isValid() and entry.texture.width <= 1
            {
                grid.paintBlankCover(painter, tile)
                return true
            }

            return false
        }

        FileTile.paint(me, painter, tile, ref content, options)
        if entry.isHidden()
        {
            painter.fillRect(.tilePaintRect(tile), .themeColors().view_Bk.withAlphaF32(1 - Explorer.HiddenOpacity))
        }

        // The file a linked cell shows beside the Explorer carries a small Arc mark, so the eye
        // finds it again once the keyboard has gone to that cell.
        if .explorer.isLinkedEntry(entry)
        {
            .paintLinkedMark(painter, tile)
        }

        // A file left in its middle carries how far it was read along the foot of its picture.
        if not entry.directory
        {
            if let point = .explorer.window.resumePoint(entry.path)
            {
                let emphasized = hovered or options.selected
                let thread     = emphasized ? .themeMetrics().fileTile_RingWidth : 1.0
                let ink        = emphasized ? .themeColors().arc : .themeColors().arc.withAlphaF32(0.6)
                painter.fillRect(Math.Rectangle{tile.x, tile.bottom() - thread, Math.round(tile.width * point.progress), thread}, ink)
            }
        }
    }

    // Keep document pages and cover artwork whole, including in a mixed grid.
    private mtd thumbnailPresentation(entry: *const ExplorerEntry)->ThumbnailPresentation
    {
        var index: u64
        if .board == .Covers or .board == .Album or entry.movie().usesPoster()
        {
            return .Whole
        }

        if entry.directory or
           entry.archiveLink or
           (entry.previewReader.isEmpty() and not .explorer.window.index.namePlugin(entry.viewerFileName(), ref index))
        {
            return .board == .Grid ? .Fill : .Whole
        }

        let kind = entry.previewReader.isEmpty() ? .explorer.window.index.plugins[index].key.toString() :
                   entry.previewReader.toString()
        if kind == "image" and
           (Path.hasExtension(entry.viewerFileName(), ".ico") or
            Path.hasExtension(entry.viewerFileName(), ".icns") or
            Path.hasExtension(entry.viewerFileName(), ".cur"))
        {
            return .Icon
        }

        if kind == "image" or kind == "video"
        {
            return .Cover
        }

        if .board != .Grid or kind == "model"
        {
            return .Whole
        }

        switch kind
        {
        case "code", "text", "json", "xml", "ini", "toml": return .Fill
        case "archive", "binary", "hex", "subtitle":       return .Whole

        case "pdf", "docx", "odt", "rtf", "html", "markdown", "notebook", "epub", "comic",
             "xlsx", "ods", "table", "pptx", "odp", "odg", "sound", "font", "midi", "shortcut":
            return .Whole

        default: return .Fill
        }
    }

    private mtd positionTileSpinner(index: u64, tile: Math.Rectangle)
    {
        // A mark is a window of its own and would stand over the pinned label.
        if .flow.headingHeight > 0 and tile.y < .scrollPos.y + .flow.pinned(.scrollPos.y).bottom
        {
            return
        }

        let entry = ref .explorer.entries[index]
        let slot  = .explorer.previewSlot(index)

        // Keep the generic tile under the spinner until a local image or online artwork is ready.
        // A queued online music pass has no worker slot yet, but is still busy.
        let eligible = not entry.path.isEmpty() and
                       (not entry.directory or
                        not entry.albumTrack.isEmpty() or
                        (.board == .Covers and entry.children == Swag.U64.Max))
        if not entry.texture.isValid() and
           (slot != Swag.U64.Max or entry.onlinePending or (eligible and not entry.attempted))
        {
            let metrics = .themeMetrics()
            let size    = metrics.spinner_Size
            let spinner = .spinners[.spinnerUse]
            spinner.setPosition(Math.Rectangle{tile.right() - size - metrics.fileTile_Inset,
                                               tile.y + metrics.fileTile_Inset,
                                               size, size},
                                computeLayout: false)
            .busy[.spinnerUse] = true
            .spinnerUse        += 1
        }
    }

    // A missing album image stays a neutral sleeve, never a byte-map page masquerading as art.
    mtd paintBlankCover(painter: *Painter, tile: Math.Rectangle)
        where ends painter
    {
        let colors = .themeColors()
        let radius = Math.max(12.0, Math.min(tile.width, tile.height) * 0.32)
        let center = Math.Point{tile.horzCenter(), tile.vertCenter()}
        painter.drawCircle(center.x, center.y, radius, colors.faintText, 1.5)
        painter.drawCircle(center.x, center.y, radius * 0.68, colors.line)
        painter.fillCircle(center.x, center.y, 5, colors.softText)
    }

    // Returns the same title the tile paints: a catalogue title when the board has one, otherwise
    // the file name.
    mtd tileName(entry: *const ExplorerEntry)->String
    {
        if .posters and entry.movie().title.length
        {
            return entry.movie().title
        }

        if .board == .Covers and entry.music().title.length
        {
            return entry.music().title
        }

        return entry.name
    }

    // Paints one album: its cover at the left, then its kind and year, its title, who made it and
    // its facts over its tracks, each a number, a title and a length, the chosen one on the Arc
    // ground led by ▶.
    mtd paintAlbum(painter: *Painter)
    {
        let explorer = .explorer
        let colors   = .themeColors()
        let metrics  = .themeMetrics()
        let radius   = metrics.corner_Control
        let mono     = .theme().createDefaultFontFs(12)
        let body     = .theme().createDefaultFont(15)
        painter.setAntialiased(true)

        // The cover is the picture of the first track that has one.
        var cover: maybe *const ExplorerEntry
        var first: maybe *const ExplorerEntry
        var tracks, seconds, bytes: u64
        for index, at in explorer.shown where .places[at].height > 0
        {
            let entry = ref explorer.entries[index]
            if not first
            {
                first = entry
            }

            if not cover and entry.texture.isValid() and entry.texture.width > 1
            {
                cover = entry
            }

            tracks  += 1
            seconds += entry.duration
            bytes   += entry.size
        }

        let coverRect = .albumCover
        painter.fillRoundRect(coverRect, radius, radius, colors.raised)
        if cover and cover.texture.width > 1
        {
            cover.framing.paint(me, painter, cover.texture, coverRect, .Square, .Whole, .previewOpacity(cover))
        }
        else
        {
            .paintBlankCover(painter, coverRect)
        }

        if not first
        {
            return
        }

        let left  = .albumText.x
        let top   = .albumText.y
        let texts = appStrings()
        var kind  = String.from(texts.explore_Album)
        if first.music().date.length >= 4
        {
            kind = Format.toString("% · %", kind, first.music().date.toString()[0 until 4])
        }

        painter.pushClippingRect(.albumText)
        painter.drawString(left, mono.opticalLineTop(top + 8), String.toUpper(kind.toString(), .Unicode), mono, colors.faintText)

        var title     = first.music().title.length ? String.from(first.music().title) : explorer.locationName()
        var titleFont = .theme().createDefaultFont(Explorer.TitleFontSize, .Bold)
        if Painter.measureString(title, titleFont).width > .albumText.width
        {
            titleFont = .theme().createDefaultFont(Explorer.MinTitleFontSize, .Bold)
        }

        painter.drawString(left, titleFont.opticalLineTop(top + 48), title, titleFont, colors.text)
        if first.music().artist.length
        {
            painter.drawString(left, body.opticalLineTop(top + 86), first.music().artist, body, colors.softText)
        }

        var facts = Format.toString(texts.explore_Tracks, tracks)
        if seconds
        {
            if seconds >= 3600
            {
                facts = Format.toString("% · %", facts, Format.toString(texts.explore_Length, seconds / 3600, Format.toString("%{02}", (seconds / 60) % 60)))
            }
            else
            {
                facts = Format.toString("% · % min", facts, (seconds + 30) / 60)
            }
        }

        if bytes
        {
            facts = Format.toString("% · %", facts, displaySize(bytes))
        }

        painter.drawString(left, mono.opticalLineTop(top + 114), facts, mono, colors.faintText)

        painter.popClippingRect()

        // The tracks.
        var number = 0_u64
        for index, at in explorer.shown
        {
            let place = .places[at]
            if place.height <= 0
            {
                continue
            }

            number += 1
            let entry   = ref explorer.entries[index]
            let chosen  = explorer.isSelected(index)
            let centerY = place.vertCenter()
            if chosen
            {
                painter.fillRoundRect(place, radius, radius, colors.selection)
            }
            else if .hovered == at
            {
                painter.fillRoundRect(place, radius, radius, colors.raised.withAlphaF32(.hoverOpacity))
            }

            let ink   = chosen ? colors.arc : colors.text
            let label = Format.toString("%", number)
            painter.drawString(place.x + 12, mono.opticalLineTop(centerY), label, mono, colors.faintText)

            let length      = entry.duration ? formatDuration(entry.duration) : String.from("")
            let lengthWidth = Painter.measureString(length, mono).width
            painter.drawString(place.right() - 12 - lengthWidth, mono.opticalLineTop(centerY), length, mono, colors.faintText)
            painter.pushClippingRect(Math.Rectangle{place.x + 48, place.y, Math.max(place.width - 48 - lengthWidth - 32, 0), place.height})
            painter.drawString(place.x + 48, body.opticalLineTop(centerY), trackTitle(entry.name), body, ink)
            painter.popClippingRect()
        }
    }

    // Returns the size shown beside a tile's facts when the size is available.
    mtd sizeText(entry: *const ExplorerEntry)->String
    {
        if .posters or .board == .Covers or (not entry.directory and not entry.size)
        {
            return {}
        }

        return entry.sizeText()
    }

    mtd paintArchiveReading(painter: *Painter, rect: Math.Rectangle, column: u32, text: string, font: *Font, ink: Color, right = false)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let header = .explorer.archiveHeader
        let width  = header.itemWidthAt(column)
        let room   = width - 2 * ArchiveCellInset
        if room <= 0 or not text.count
        {
            return
        }

        let scale     = .deviceScale()
        let x         = header.itemPositionAt(column)
        var caption   = text
        var shortened: String
        var textWidth = Painter.measureStringSnapped(text, font, deviceScale: scale)
        if textWidth > room
        {
            shortened = Painter.elideString(text, font, room, scale)
            caption   = shortened.toString()
            textWidth = Painter.measureStringSnapped(caption, font, deviceScale: scale)
        }

        let left = right ? x + width - ArchiveCellInset - textWidth : x + ArchiveCellInset
        painter.pushClippingRect({x, rect.y, width, rect.height})
        painter.drawString(left, font.opticalLineTop(rect.vertCenter()), caption, font, ink)
        painter.popClippingRect()
    }

    // Paints recorded archive readings beside the same member's name and savings bar.
    mtd paintRows(painter: *Painter, first, end: u64)
    {
        let explorer    = .explorer
        let header      = explorer.archiveHeader
        let colors      = .themeColors()
        let metrics     = .themeMetrics()
        let body        = .theme().createDefaultFont(14)
        let mono        = .theme().createDefaultFontFs(11)
        let nameRight   = header.itemPositionAt(0) + header.itemWidthAt(0)
        let ratioX      = header.itemPositionAt(1) + ArchiveCellInset
        let packedWidth = header.itemWidthAt(1)
        let showMethod  = header.itemWidthAt(4) > 0
        let showMode    = header.itemWidthAt(5) > 0
        let now         = explorerNow()
        painter.setAntialiased(true)
        for row in first until end
        {
            let index   = explorer.shown[row]
            let entry   = ref explorer.entries[index]
            let rect    = Math.Rectangle{CellInset, .flow.place(row).y, .cell.x, .cell.y}
            let centerY = rect.vertCenter()
            if explorer.isSelected(index)
            {
                painter.fillRoundRect(rect, metrics.corner_Control, metrics.corner_Control, colors.selection)
            }
            else if .hovered == row
            {
                painter.fillRoundRect(rect, metrics.corner_Control, metrics.corner_Control, colors.raised.withAlphaF32(.hoverOpacity))
            }

            let glyph    = explorer.entryIcon(index, metrics.menuPopup_IconSize)
            let hidden   = entry.isHidden()
            let glyphInk = explorer.isSelected(index) ? colors.arc : (hidden ? colors.faintText : colors.softText)
            glyph.paint(painter, rect.x + ArchiveCellInset, Math.round(centerY - glyph.sizeY * 0.5), glyphInk)

            let nameX = rect.x + 36
            painter.pushClippingRect({nameX, rect.y, Math.max(nameRight - nameX - ArchiveCellInset, 0), rect.height})
            painter.drawString(nameX, body.opticalLineTop(centerY), entry.name, body, hidden ? colors.faintText : colors.text)
            painter.popClippingRect()

            let date = entry.when.year ? explorerFileTime(entry.when, now, explorer.window.language) : String{}
            .paintArchiveReading(painter, rect, 3, date, mono, colors.faintText, right: true)

            if entry.directory
            {
                let items = entry.archiveItems
                let count = items == 1 ? String.from(appStrings().explore_OneItem) : Format.toString(appStrings().explore_Count, items)
                .paintArchiveReading(painter, rect, 2, count, mono, colors.faintText, right: true)
            }
            else
            {
                let size = entry.converted ? String.from("—") : Format.toString("%", entry.size)
                .paintArchiveReading(painter, rect, 2, size, mono, colors.faintText, right: true)
            }

            let member: maybe *const Viewers.Archive.ZipEntry = entry.archiveIndex < explorer.listing.archive.entries.count ?
                                                                ref explorer.listing.archive.entries[entry.archiveIndex] : null
            if showMethod
            {
                let method = member ? Viewers.Archive.memberCompression(member, compact: true) : String.from("—")
                .paintArchiveReading(painter, rect, 4, method, mono, colors.faintText)
            }

            if showMode
            {
                let permissions = member ? Viewers.Archive.memberPermissions(member) : String{}
                .paintArchiveReading(painter, rect, 5, permissions.count ? permissions.toString() : "—", mono, colors.faintText)
            }

            if not entry.directory and member and packedWidth > 0
            {
                let packedKnown = Viewers.Archive.memberHasPackedSize(member)
                let packed      = packedKnown ? Format.toString("%", member.compressedSize) : String.from("—")
                .paintArchiveReading(painter, rect, 1, packed, mono, colors.faintText, right: true)

                // A stored member keeps an empty track. A whole-stream TAR.GZ has no member ratio.
                let textWidth  = Painter.measureStringSnapped(packed, mono, deviceScale: .deviceScale())
                let ratioWidth = Math.min(RatioWidth, packedWidth - 2 * ArchiveCellInset - textWidth - 8)
                if packedKnown and member.uncompressedSize and ratioWidth >= 3
                {
                    let saved = 1 - Math.clamp(cast(f32, member.compressedSize) / cast(f32, member.uncompressedSize), 0, 1)
                    let track = Math.Rectangle{ratioX, Math.round(centerY - 1.5), ratioWidth, 3}
                    let fill  = Math.round(ratioWidth * saved)
                    painter.fillRoundRect(track, 1.5, 1.5, colors.raised)
                    if fill >= 1
                    {
                        painter.fillRoundRect(Math.Rectangle{track.x, track.y, Math.max(fill, 3), 3}, 1.5, 1.5, colors.arc)
                    }
                }
            }
        }
    }

    // Returns the facts written under the name of a tile, at the left: the year and length of a
    // film, the length of anything else that plays, how many items a folder holds.
    mtd reading(entry: *const ExplorerEntry)->String
    {
        var result: #returntype
        if .board == .Covers and not entry.albumTrack.isEmpty()
        {
            result = entry.music().artist
            if entry.music().date.length >= 4
            {
                if result.length
                {
                    result += " · "
                }

                result += entry.music().date.toString()[0 until 4]
            }

            return result
        }

        if entry.directory
        {
            if entry.children == 1
            {
                result = String.from(appStrings().explore_OneItem)
            }
            else if entry.children != Swag.U64.Max
            {
                result = Format.toString(appStrings().explore_Count, entry.children)
            }

            return result
        }

        // A cover says who made the album and when.
        if .board == .Covers and entry.music().title.length
        {
            result = entry.music().artist
            if entry.music().date.length >= 4
            {
                if result.length
                {
                    result += " · "
                }

                result += entry.music().date.toString()[0 until 4]
            }

            return result
        }

        // What a file measures: a picture its size, a document its pages, a presentation its
        // slides, a notebook its cells, a score its tracks, code its lines, Markdown its
        // sections, a font its face.
        let texts = appStrings()
        if entry.width and entry.height
        {
            return Format.toString("% × %", entry.width, entry.height)
        }

        if entry.pages
        {
            return entry.pages == 1 ? String.from(texts.explore_OnePage) : Format.toString(texts.explore_Pages, entry.pages)
        }

        if entry.slides
        {
            return entry.slides == 1 ? String.from(texts.explore_OneSlide) : Format.toString(texts.explore_Slides, entry.slides)
        }

        if entry.cells
        {
            return Format.toString(texts.explore_Cells, entry.cells)
        }

        if entry.tracks
        {
            return Format.toString(texts.explore_ScoreTracks, entry.tracks)
        }

        if entry.sections
        {
            return Format.toString(texts.explore_Sections, entry.sections)
        }

        if entry.lines
        {
            return Format.toString(texts.explore_Lines, entry.lines)
        }

        if not entry.face.isEmpty()
        {
            return String.from(entry.face)
        }

        if entry.members
        {
            return Format.toString(texts.explore_Files, entry.members)
        }

        if not entry.movie().date.isEmpty()
        {
            result = entry.movie().date.toString()[0 until Math.min(entry.movie().date.length, 4_u64)]
        }

        if entry.duration
        {
            if not result.isEmpty()
            {
                result += " · "
            }

            // A film is as long as its hours and minutes, the way a programme lists it.
            if .posters and entry.duration >= 3600
            {
                result += Format.toString(appStrings().explore_Length, entry.duration / 3600, Format.toString("%{02}", (entry.duration / 60) % 60))
            }
            else
            {
                result += formatDuration(entry.duration)
            }
        }

        return result
    }

    mtd visibleRange()->struct {first: u64, end: u64}
    {
        if .board == .Album
        {
            let top    = .scrollPos.y
            let bottom = top + .clientRect().height
            var first  = Swag.U64.Max
            var end    = 0_u64
            for place, row in .places where place.height > 0 and place.bottom() >= top and place.y <= bottom
            {
                first = Math.min(first, row)
                end   = row + 1
            }

            if first == Swag.U64.Max
            {
                return {first: 0, end: 0}
            }

            return {first: first, end: end}
        }

        // The layout already looks two lines ahead when scrolling down. On the way
        // back, spend one of those lines above the viewport within the same budget.
        let ahead = Math.clamp(.scrollPos.y - .explorer.scroll.scrollTarget().y, 0, .cell.y)
        return .flow.visibleRange(.scrollPos.y - ahead, .clientRect().height)
    }

    // Draws the mark of the file shown in the linked cell: an Arc dot ringed with the ground, in
    // the upper trailing corner of its picture.
    private mtd paintLinkedMark(painter: *Painter, tile: Math.Rectangle)
    {
        let colors = .themeColors()
        let inset  = .themeMetrics().fileTile_Inset
        let center = Math.Point{tile.right() - inset - LinkedMarkRadius, tile.y + inset + LinkedMarkRadius}
        painter.setAntialiased(true)
        painter.fillCircle(center.x, center.y, LinkedMarkRadius + LinkedMarkRing, colors.ground)
        painter.fillCircle(center.x, center.y, LinkedMarkRadius, colors.arc)
    }

    private mtd nameScrollRect(row: u64)->Math.Rectangle
    {
        let tile = .tileRect(row)
        let rect = Math.Rectangle{tile.x - .scrollPos.x, tile.bottom() - .scrollPos.y,
                                  tile.width, FileTile.captionHeight(me)}
        return Math.Rectangle.intersect(rect, .clientRect())
    }

    mtd startNameScroll()
    {
        .stopTimer(ref .nameTimer)
        for scroll in .nameScrolls where scroll.endTick and scroll.tick
        {
            .invalidateRect(.nameScrollRect(scroll.row))
        }

        Swag.init(ref .nameScrolls, 1)
        if .rows or .board == .Album or not .isVisible() or .app().isReducedMotion()
        {
            return
        }

        let range = .visibleRange()
        var count = 0_u64
        for row in range.first until range.end
        {
            let index = .explorer.shown[row]
            if (row != .hovered and index != .explorer.selected) or .nameScrollRect(row).isEmpty()
            {
                continue
            }

            let name = safeMediaText(.tileName(ref .explorer.entries[index]))
            let end  = FileTile.nameScrollTicks(me, name, .tile.x)
            if not end
            {
                continue
            }

            .nameScrolls[count] = {row: row, endTick: end, step: (end + NameScrollMaxTicks - 1) / NameScrollMaxTicks}
            count += 1
        }

        if count
        {
            .nameTimer = .addTimer(NameScrollInterval)
        }
    }

    mtd select(row: u64, modifiers = Input.KeyModifiers.None)
    {
        if row >= .explorer.shown.count
        {
            return
        }

        let explorer = .explorer
        let entry    = explorer.shown[row]
        let multi    = explorer.window.workspace and not explorer.listing.isArchive
        let previous = explorer.selected
        if multi and modifiers.has(.Shift)
        {
            let anchorEntry = .selectionAnchor == Swag.U64.Max ? explorer.selected : .selectionAnchor
            var anchor      = row
            for index, slot in explorer.shown where index == anchorEntry
            {
                anchor = slot
                break
            }

            .selectionAnchor = explorer.shown[anchor]
            explorer.selectedFiles.clear()
            for slot in Math.min(row, anchor) to Math.max(row, anchor)
            {
                let index = explorer.shown[slot]
                if not explorer.entries[index].directory
                {
                    explorer.selectedFiles.add(index)
                }
            }

            explorer.selected = entry
        }
        else if multi and modifiers.has(.Control) and not explorer.entries[entry].directory
        {
            let before = explorer.selected
            if explorer.selectedFiles.isEmpty() and
               before < explorer.entries.count and
               not explorer.entries[before].directory
            {
                explorer.selectedFiles.add(before)
            }

            if explorer.selectedFiles.contains(entry)
            {
                explorer.selectedFiles.remove(entry)
            }
            else
            {
                explorer.selectedFiles.add(entry)
            }

            explorer.selected = explorer.selectedFiles.isEmpty() ? Swag.U64.Max : explorer.selectedFiles.last()
            .selectionAnchor  = explorer.selected
        }
        else
        {
            explorer.selectedFiles.clear()
            explorer.selected = entry
            .selectionAnchor  = entry
        }

        if not .rows and .board != .Album and previous != explorer.selected and explorer.selected == entry
        {
            // The ground and the keyboard focus appear at once. Only the ring settles.
            var options: AnimationOptions
            options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
            options.easing   = .EaseOut
            discard .app().animator.animateF32(me, AnimationChannel.from("Scope.Grid.Selection"), 0, 1, func(grid, value) { grid.selectionOpacity = value }, options,
                func|grid = me|(_) { grid.selectionOpacity = 1 })
        }

        .explorer.showMediaInfo()
        if .rows
        {
            .explorer.requestPreview()
        }

        // The pinned label covers the top of the page.
        let place   = .tileRect(row)
        let top     = .rows ? place.y : place.y - CellInset
        let reach   = .rows ? .cell.y : place.height + (.board == .Album ? 0 : FileTile.captionHeight(me) + Gap)
        let covered = .flow.headingHeight
        if top < .scrollPos.y + covered
        {
            .explorer.scroll.setScrollPos(.scrollPos.x, top - covered)
        }
        else if top + reach > .scrollPos.y + .clientRect().height
        {
            .explorer.scroll.setScrollPos(.scrollPos.x, top + reach - .clientRect().height)
        }

        .startNameScroll()
        .invalidate()
    }
}

impl IWnd for ExplorerGrid
{
    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .boxTimer
        {
            .scrollBox()
            return
        }

        if evt.timer != .nameTimer
        {
            return
        }

        if not .isVisible() or .surface!.isMinimized or .app().isReducedMotion()
        {
            Swag.init(ref .nameScrolls, 1)
            .stopTimer(ref .nameTimer)
            return
        }

        var moving = false
        for ref scroll in .nameScrolls where scroll.endTick
        {
            let rect = .nameScrollRect(scroll.row)
            scroll.tick += scroll.step
            let active = scroll.row < .explorer.shown.count and
                         (scroll.row == .hovered or .explorer.shown[scroll.row] == .explorer.selected)
            if not active or rect.isEmpty() or scroll.tick >= scroll.endTick
            {
                scroll.endTick = 0
            }
            else
            {
                moving = true
            }

            .invalidateRect(rect)
        }

        if not moving
        {
            .stopTimer(ref .nameTimer)
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .explorer != null
        {
            .refreshLayout()
            if .isVisible()
            {
                .explorer.prioritizeVisible()
            }
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let range   = .visibleRange()
        if .explorer.shown.isEmpty()
        {
            let text = .explorer.emptyListingMessage()
            let font = unwrap .font().regular
            let x    = Math.max(CellInset, (.clientRect().width - Painter.measureString(text, font).width) * 0.5)

            // The sentence answers the filter, so it stands under the find bar floating over
            // the page rather than behind it.
            let inset = .themeMetrics().floating_Inset
            var y     = inset * 2
            let bar   = .explorer.window.searchBar
            if bar.isLocallyVisible()
            {
                let below = .surfaceToLocal(Math.Point{0, bar.surfaceRect().bottom()}).y + .scrollPos.y
                y = Math.max(y, below + inset * 1.5)
            }

            painter.drawString(x, font.opticalLineTop(y), text, font, .themeColors().faintText)
            for spinner in .spinners
            {
                spinner.hide()
            }

            return
        }

        let grouped = .flow.headingHeight > 0
        if grouped
        {
            .paintGroupLabels(painter)

            // The cells pass under the pinned label, which has no ground of its own.
            let covered = .flow.pinned(.scrollPos.y).bottom
            painter.pushClippingRect({.scrollPos.x,
                                      .scrollPos.y + covered,
                                      .clientRect().width,
                                      Math.max(.clientRect().height - covered, 0)})
        }

        defer if grouped
        {
            painter.popClippingRect()
        }

        if .rows
        {
            .paintRows(painter, range.first, range.end)
            for spinner in .spinners
            {
                spinner.hide()
            }

            return
        }

        .ensureSpinners(range.end - range.first)
        .busy.fill(false)
        .spinnerUse = 0
        if .board == .Album
        {
            .paintAlbum(painter)
        }
        else
        {
            let transform = painter.transform()
            var clip      = painter.clippingRect()
            clip.offset(-transform.tx, -transform.ty)
            for row in range.first until range.end
            {
                let tile = .tileRect(row)
                if .tilePaintRect(tile).intersects(clip)
                {
                    .paintTile(painter, row, tile)
                }

                .positionTileSpinner(.explorer.shown[row], tile)
            }
        }

        for spinner, slot in .spinners
        {
            spinner.show(.busy[slot])
        }

        if .boxActive
        {
            let rect = .selectionBox()
            painter.fillRect(rect, .themeColors().selection)
            painter.drawRect(rect, .themeColors().arc, .themeMetrics().wnd_BorderSize)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .trackBox(evt) or .explorer.handleFileDrag(me, evt)
        {
            return
        }

        if evt.kind == .Move or evt.kind == .Enter or evt.kind == .Leave
        {
            let row = evt.kind == .Leave ? Swag.U64.Max : .rowAt(.surfaceToLocal(evt.surfacePos))
            if not .explorer.showTileCaption and
               not .rows and
               .board != .Album and
               row < .explorer.shown.count
            {
                .toolTip = .tileToolTip(row)
            }
            else
            {
                .toolTip = ""
            }

            if .hovered != row
            {
                let previous = .hovered
                .hovered = row
                if row != Swag.U64.Max
                {
                    var options: AnimationOptions
                    options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
                    options.easing   = .EaseOut
                    discard .app().animator.animateF32(me, AnimationChannel.from("Scope.Grid.Hover"), 0, 1, func(grid, value) { grid.hoverOpacity = value }, options)
                }

                .startNameScroll()
                if .rows or .board == .Album
                {
                    .invalidate()
                }
                else
                {
                    .invalidateTile(previous)
                    .invalidateTile(row)
                }
            }

            return
        }

        if evt.kind == .Released and evt.button == .Right
        {
            .explorer.showEntryMenu(.rowAt(.surfaceToLocal(evt.surfacePos)), evt.surfacePos)
            return
        }

        if (evt.kind != .Pressed and evt.kind != .DoubleClick) or evt.button != .Left
        {
            evt.accepted = false
            return
        }

        let row = .rowAt(.surfaceToLocal(evt.surfacePos))
        .select(row, evt.modifiers)
        .setFocus()
        if evt.kind == .DoubleClick and row < .explorer.shown.count
        {
            .explorer.activate(.explorer.shown[row])
        }
    }

    private mtd tileToolTip(row: u64)->String
    {
        let text    = appStrings()
        let entry   = ref .explorer.entries[.explorer.shown[row]]
        var result  = safeMediaText(.tileName(entry))
        let members = ref .explorer.listing.archive.entries
        let kind    = entry.archiveLink and entry.archiveIndex < members.count ? Viewers.Archive.linkKindText(members[entry.archiveIndex].linkKind) :
                      entry.directory ? text.ui_Folder : (entryExtension(entry.name) orelse text.explore_File)
        result += Format.toString("\n%: %", text.explore_Type, kind)
        if .explorer.search.active
        {
            result += Format.toString("\n%: %", text.explore_Location, .explorer.locationOf(entry))
        }

        let size = entry.sizeText()
        if not size.isEmpty()
        {
            result += Format.toString("\n%: %", text.explore_Size, size)
        }

        if entry.when.year
        {
            result += Format.toString("\n%: %", text.explore_Modified, explorerFileTime(entry.when, explorerNow(), .explorer.window.language))
        }

        if entry.duration
        {
            result += Format.toString("\n%", formatDuration(entry.duration))
        }

        var pluginIndex: u64
        if not entry.directory and
           not entry.archiveLink and
           .explorer.window.index.namePlugin(entry.viewerFileName(), ref pluginIndex)
        {
            result += Format.toString("\n%", .explorer.window.index.plugins[pluginIndex].displayName())
        }

        return result
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed or evt.modifiers.has(.Alt)
        {
            evt.accepted = false
            return
        }

        if .boxPending and evt.key == .Escape
        {
            .endBox(false)
            return
        }

        var row = 0_u64
        if .explorer.selected == Swag.U64.Max and
           (evt.key == .Left or evt.key == .Right or evt.key == .Up or evt.key == .Down)
        {
            .select(0)
            return
        }

        for index, at in .explorer.shown where index == .explorer.selected
        {
            row = at
        }

        let rangeModifiers = evt.modifiers & .Shift
        switch evt.key
        {
        case .Return:
            if evt.modifiers.has(.Control)
            {
                .explorer.openInNewTab(.explorer.selected)
            }
            else
            {
                .explorer.openSelection()
            }

        case .Left:
            .select(row > 0 ? row - 1 : 0, rangeModifiers)

        case .Right:
            .select(row + 1, rangeModifiers)

        case .Up:
            .select(.flow.above(row), rangeModifiers)

        case .Down:
            .select(.flow.below(row), rangeModifiers)

        case .Home:
            .select(0)

        case .End where not .explorer.shown.isEmpty():
            .select(.explorer.shown.count - 1)

        case .Back:
            .explorer.goUp()

        default:
            evt.accepted = false
        }
    }
}

#global internal

using Core, Pixel, Gui

// One file of the history the home shows: the first one as the card to take up again, the others
// as tiles.
struct ViewerHomeRow
{
    file:         String
    opened:       u64         // Local ticks of the last time it was opened; zero when unknown.
    glyph:        Icon        // Glyph of the file's kind, standing in for the picture until it arrives.
    texture:      Texture     // Preview of the file, rendered in the background; invalid until then.
    framing:      ThumbnailFraming
    arrival:      f32 = -1     // Picture clock when the picture arrived on a page already shown.
    attempted:    bool     // Whether the source was checked for a preview.
    cacheChecked: bool     // Whether the preview was looked for in the local cache.
    posters:      bool     // Whether the settings, and the folder of the file, let it show a poster found online.
    upright:      bool     // Whether the picture stands in the frame of a poster, like in the Explorer.

    // Only a viewer that decodes a picture of its file, or a text a reader can recognise, gives
    // the home a preview; a sample of the bytes of anything else says nothing about the file, so
    // its glyph stays. A picture fills its frame; a page of text stands whole inside it.
    previewable: bool
    fit = FileTile.Fit.Cover
}

impl ViewerHomeRow
{
    mtd cropPainter(shape: ThumbnailShape, opacity = 1_f32)->maybe (func||(*Wnd, *Painter, Math.Rectangle)->bool)
    {
        if not .texture.isValid() or .fit != .Cover
        {
            return null
        }

        return func|row = me, shape, opacity|(host, painter, tile)->bool
        {
            row.framing.paint(host, painter, row.texture, tile, shape, opacity: opacity)
            return true
        }
    }
}

// The sections of the places of the home, in the order the page shows them.
enum ViewerHomePlaceGroup
{
    Pinned      // Folders the reader pinned in Scope.
    Folders     // The system's known folders: the desktop, documents, downloads, pictures...
    Drives      // The volumes of the machine.
    Recent      // The folders explored lately.
}

struct ViewerHomePlace
{
    folder:           String
    glyph:            Icon
    specialDirectory: Env.SpecialDirectory     // Only the known places have a localized label.
    pinned:           bool
    group:            ViewerHomePlaceGroup
    available:        bool = true     // Stays true until a probe reports failure.
    checked:          bool            // Whether a probe has answered for this place.
    shown:            bool            // Whether the reader has seen it in the list.
}

impl ViewerHomePlace
{
    mtd const placeIcon(window: *ViewerWindow, size: f32)->Icon
        where result from window
    {
        let theme = window.theme()
        if .pinned
        {
            return theme.icon(.StarFilled, size)
        }

        // A list of drives given to the home names them, whatever their paths say.
        if .group == .Drives
        {
            return theme.icon(.Drive, size)
        }

        // A known folder says which one it is; any other is read from its path.
        return .specialDirectory != .Temp ? theme.specialFolderGlyph(.specialDirectory, size) : theme.folderGlyph(.folder, size)
    }

    mtd const sameEntry(other: *const ViewerHomePlace)->bool
    {
        return .group == other.group and
               .specialDirectory == other.specialDirectory and
               Path.equals(.folder, other.folder)
    }

    func systemLabel(kind: Env.SpecialDirectory)->string
    {
        let labels = Gui.strings()
        switch kind
        {
        case .Desktop:       return labels.browser_Desktop
        case .UserPictures:  return labels.browser_Pictures
        case .UserVideos:    return labels.browser_Videos
        case .UserMusic:     return labels.browser_Music
        case .UserDocuments: return labels.browser_Documents
        case .Downloads:     return labels.browser_Downloads
        default:             return ""
        }
    }
}

// Finds the places away from the GUI thread, including when the shared worker pool is busy, then
// asks each drive once whether it is there ([[ViewerHomeVolume]]). An unavailable network location
// must not delay the first frame.
struct ViewerHomeFolders
{
    using operation:  Viewer.BackgroundOperation
    executor:         Swag.Executor
    pinned:           Array!{String}
    recent:           Array!{String}
    system:           Array!{String}
    drives:           Array!{String}     // Last enumerated roots, kept while discovery runs again.
    discoveredDrives: Array!{String}
    discoveredSystem: Array!{String}
    found:            Array!{ViewerHomePlace}     // Candidates in display order, owned by the GUI thread.
    generation:       u64
    discovering:      bool
    volumes:          Array!{*ViewerHomeVolume}     // The drives of the places and of the files, each with its worker.
    exists:           func(string)->bool = ref Directory.exists     // Replaced by a test that simulates a drive.
    useSystemPlaces:  bool
    useDrives:        bool
    allPlaces:        bool
    driveList:        String     // File naming one drive per line in place of the machine's, for tests, maybe with a tab and a label.
}

impl ViewerHomeFolders
{
    const SystemPlaceKinds = [Env.SpecialDirectory.Desktop, Env.SpecialDirectory.UserDocuments, Env.SpecialDirectory.Downloads,
                              Env.SpecialDirectory.UserPictures, Env.SpecialDirectory.UserVideos, Env.SpecialDirectory.UserMusic]

    // The most places one section lists: the folders explored lately give way first.
    const MaxRecent = 6_u64
    const MaxDrives = 12_u64

    mtd start(home: *ViewerHome)
    {
        let history = home.window.historyWindow()
        .pinned          = history.pinnedFolders
        .recent          = history.exploredFolders
        .system          = history.systemPlaces
        .useSystemPlaces = home.useSystemPlaces or history.home.useSystemPlaces
        .useDrives       = home.useDrives or history.home.useDrives
        .driveList       = history.home.driveList
        .allPlaces       = home.explorer != null

        .generation = home.placesGeneration
        .startDiscovery(home)
    }

    mtd startDiscovery(owner: *Wnd)
        where .owner keeps owner
        where .task keeps owner
        where ends .discoveredDrives
        where ends .discoveredSystem
    {
        .collectPlaces()
        .discoveredDrives.clear()
        .discoveredSystem.clear()
        .discovering = true
        if not .executor.isStarted()
        {
            .executor.start(.Background)
        }

        let load = me
        let discoverDrives = .useDrives
        let discoverSystem = .useSystemPlaces and .system.isEmpty()
        .submit(func|load, discoverDrives, discoverSystem|() { load.discover(discoverDrives, discoverSystem) }, owner, executor: ref .executor)
    }

    mtd finishDiscovery()
    {
        .discovering = false
        .drives      = #move .discoveredDrives
        if .system.isEmpty()
        {
            .system = #move .discoveredSystem
        }
        else
        {
            .discoveredSystem.clear()
        }

        .collectPlaces()
    }

    private mtd discover(drives, system: bool)
    {
        if drives
        {
            .discoveredDrives = catch listDrives(.driveList) orelse {}

            // A list that could not be read says nothing of the drives already known.
            if .discoveredDrives.isEmpty()
            {
                .discoveredDrives = .drives
            }
        }

        // Known folders can be redirected to an offline share, so resolve them here rather than
        // in the window constructor.
        if system
        {
            for kind in SystemPlaceKinds
            {
                if Swag.isCancelled()
                {
                    return
                }

                .discoveredSystem.add(Env.getSpecialDirectory(kind))
            }
        }
    }

    // Linux also enumerates virtual filesystems. Keep the root and added or removable mounts.
    private func listDrives(driveList: string)->Array!{String} fail
    {
        var result: #returntype
        if driveList.count
        {
            let text = try File.readAllText(driveList)
            for line in Tokenize.splitLines(text) where line.count
            {
                result.add(Tokenize.split(line, '\t'_u8)[0])
            }

            return result
        }

        for drive in try Directory.drives()
        {
            #static if #os != Swag.TargetOs.Windows
            {
                let path = drive.toString()
                if path != "/" and
                   not Utf8.startsWith(path, "/media/") and
                   not Utf8.startsWith(path, "/mnt/") and
                   not Utf8.startsWith(path, "/run/media/")
                {
                    continue
                }
            }

            result.add(deref drive)
        }

        return result
    }

    mtd collectPlaces()
    {
        let previous = #move .found
        .collect(.pinned.toSlice(), .Pinned)
        .collect(.system.toSlice(), .Folders)
        if .useDrives
        {
            .collectDrives()
        }

        .collect(.recent.toSlice(), .Recent)
        for ref place in .found
        {
            for ref old in previous where Path.equals(place.folder, old.folder)
            {
                place.available = old.available
                place.checked   = old.checked
                place.shown     = old.shown
                break
            }

            if not place.checked and .isAway(place.folder)
            {
                place.available = false
                place.checked   = true
            }
        }
    }

    private mtd collectDrives()
    {
        var count = 0_u64
        for drive in .drives
        {
            if not .allPlaces and count == MaxDrives
            {
                return
            }

            var root = deref drive
            Path.normalize(ref root)
            if .addPlace(root, .Drives)
            {
                count += 1
            }
        }
    }

    private mtd collect(paths: [..] const String, group: ViewerHomePlaceGroup)
    {
        for path, index in paths where not path.isEmpty()
        {
            let known = group == .Folders and .useSystemPlaces and index < SystemPlaceKinds.count
            let kind  = known ? SystemPlaceKinds[index] : Env.SpecialDirectory.Temp
            discard .addPlace(deref path, group, kind)
        }
    }

    // The Explorer keeps a drive or known folder listed even when its path is pinned.
    private mtd addPlace(path: string, group: ViewerHomePlaceGroup, kind = Env.SpecialDirectory.Temp)->bool
    {
        for ref existing in .found where Path.equals(existing.folder, path)
        {
            if .allPlaces and
               group != .Recent and
               (existing.group != group or (group == .Folders and existing.specialDirectory != kind))
            {
                continue
            }

            return false
        }

        .found.add({folder: path, group: group, pinned: group == .Pinned, specialDirectory: kind})
        return true
    }
}

// Where the parts of the home stand, from the size of the window.
struct ViewerHomeLayout
{
    column:      Math.Rectangle     // The measured column every part shares an edge with.
    mark:        Math.Rectangle     // The Scope mark of a home without history.
    line:        f32                // Middle of the invitation of a home without history.
    actions:     f32                // Top of the direct actions.
    heroLabel:   Math.Rectangle     // Section label of the card.
    hero:        Math.Rectangle     // Picture of the card.
    heroText:    Math.Rectangle     // Words of the card, beside its picture.
    recentLabel: Math.Rectangle     // Section label of the tiles.
    tile:        Math.Point         // Size of the picture of one tile.
    lineTops:    [ViewerHome.MaxTiles] f32     // Top of each line of tiles, from `tilesTop`.
    lineHeights: [ViewerHome.MaxTiles] f32     // Height of the tallest picture of each line.
    tilesTop:    f32
    columns:     u64 = 1
    places:      Math.Rectangle     // The list of the places: beside the reading, or under it.
    rowActions:  bool               // Whether the direct actions are rows of the page, as a history makes them.
    openRows:    Math.Rectangle     // Those two rows, under their label.
    height:      f32      // Height of the whole page, both columns.
    scrollRange: f32      // How far the page scrolls; zero when it fits the window.
}

private enum ViewerHomeTargetKind
{
    File
    Action
    Place
}

// The home draws its rows itself. These Tab stops leave pointer hit testing with the page.
struct ViewerHomeTarget
{
    using wnd: Wnd
    late home: *ViewerHome
    kind:      ViewerHomeTargetKind
    index:     u64
}

impl ViewerHomeTarget
{
    func create(home: *ViewerHome, kind: ViewerHomeTargetKind, index: u64, order: s32)->*ViewerHomeTarget
    {
        with let target = Wnd.create!{ViewerHomeTarget}(home)
        {
            .home            = home
            .kind            = kind
            .index           = index
            .tabIndex        = order
            .backgroundStyle = .Transparent
            .focusPolicy     = .Tab
            .hide()
        }

        return target
    }

    mtd rect()->Math.Rectangle
    {
        switch #complete .kind
        {
        case .File:   return .home.rowRect(.index)
        case .Action: return .home.actionRect(.index)
        case .Place:  return .home.placeRect(.index)
        }
    }

    mtd activate()
    {
        switch #complete .kind
        {
        case .File:   .home.openRow(.index)
        case .Action: .home.openAction(.index)
        case .Place:  .home.openPlace(.index)
        }
    }
}

impl IWnd for ViewerHomeTarget
{
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed or evt.modifiers != .None
        {
            return
        }

        switch evt.key
        {
        case .Return, .Space:
            evt.accepted = true
            .activate()

        case .Left, .Up, .Right, .Down where .kind == .File:
            evt.accepted = true
            let previous = evt.key == .Left or evt.key == .Up
            let index    = previous ? (.index ? .index - 1 : 0) : Math.min(.index + 1, .home.rows.count - 1)
            .home.rowTargets[index].setFocus()

        case .Up, .Down where .kind == .Place:
            evt.accepted = true
            let index = evt.key == .Up ? (.index ? .index - 1 : 0) : Math.min(.index + 1, .home.places.count - 1)
            .home.placeTargets[index].setFocus()

        case .Delete where .kind == .File:
            evt.accepted = true
            .home.confirmRemoveRow(.index)

        case .Delete where .kind == .Place and .home.places[.index].pinned:
            evt.accepted = true
            .home.window.unpinFolder(.home.places[.index].folder)

        default:
            break
        }
    }
}

// The window without a file, and the page of the places of the machine.
//
// The reading stands in the main column: the last file as a card with its picture, where it was
// left and the one action that takes it up again; the files before it as tiles with their
// pictures. The direct actions head the column beside them, over the places, or follow the history
// in one column when the window is too narrow for two. Without history, the Scope mark and the invitation to drop join them. Beside the reading, or under
// it in a narrow window, the places are one list in sections: the folders the reader pinned, the
// system's known folders, the drives, and the folders explored lately.
// The page scrolls when it is taller than the window. Everything older is in the lens, under `/`.
//
// The tile under the pointer is ringed and offers the cross that takes it out of the history; the
// Clear menu at the end of the label of the tiles offers the partial clears and, apart, the whole
// one.
struct ViewerHome
{
    using wnd: Wnd

    late window:        *ViewerWindow
    explorer:           maybe *Explorer
    late clearButton:   *IconButton
    late removeButton:  *IconButton
    late resumeButton:  *PushButton
    late restartButton: *PushButton
    empty:              maybe *EmptyPane     // What the home shows in an empty pane of a grid.
    late openButton:    *PushButton
    late exploreButton: *PushButton

    rowTargets:    Array!{*ViewerHomeTarget}
    actionTargets: Array!{*ViewerHomeTarget}
    placeTargets:  Array!{*ViewerHomeTarget}
    nameTimer:     maybe *Timer
    nameRow:       u64 = Swag.U64.Max
    nameTick:      u64
    nameEnd:       u64

    message:          String     // Sentence standing in for the invitation, such as why a file did not open.
    rows:             Array!{ViewerHomeRow}
    places:           Array!{ViewerHomePlace}
    explored:         bool     // Whether `places` hold folders the reader explored lately.
    hovered:          u64 = Swag.U64.Max
    hoveredPlace:     u64 = Swag.U64.Max
    hoveredAction:    u64 = Swag.U64.Max
    chosen:           u64 = Swag.U64.Max
    pointerIn:        bool
    hoverOpacity:     f32 = 1     // Strength of the ground under the pointer.
    pictureClock:     f32         // Drives the pictures that arrive on a page already shown.
    pictureMotion:    AnimationHandle
    now:              u64     // Local ticks the times are written against; zero for the clock.
    preview:          ExplorerPreview
    previewExecutor:  Swag.Executor
    previewPalette:   ThumbnailPalette
    folders:          ViewerHomeFolders
    placesGeneration: u64
    useSystemPlaces:  bool
    useDrives:        bool
    driveList:        String     // File standing in for the drives of the machine, for tests.
    retiring:         bool
    scrollY:          f32     // How far the page is scrolled down.
    checkingPhase:    f32     // Position in the cycle of the spinners of the places not answered yet.
    holding:          bool     // Whether the page waits to be whole before it shows.
    holdTimer:        maybe *Timer     // Ends the wait, started by the first frame.
    painted:          bool     // Whether the reader has seen the places as they are listed.
}

impl ViewerHome
{
    // The measures of the home, from its picture.
    const ColumnWidth        = 880.0
    const ColumnMargin       = 48.0
    const HomeMinMargin      = 16.0     // The air around the places, a fortieth of the pane between
    const HomeMaxMargin      = 32.0     // these two bounds.
    const HeroHeight         = 150.0
    const HeroWidth          = 240.0     // A 16:10 picture: a film frame, a page, a photograph.
    const HeroGap            = 28.0
    const LabelHeight        = 20.0
    const LabelGap           = 12.0
    const SectionGap         = 36.0
    const TileGap            = 20.0
    const TileMinWidth       = 120.0
    const MaxTiles           = 5_u64
    const MaxRows            = 1 + MaxTiles
    const PlaceHeight        = 30.0
    const PlaceInset         = 10.0     // Ground of a place row around the edge of its column.
    const PlaceGlyph         = 16.0
    const PlaceTextGap       = 10.0      // Between the glyph of a place and its name.
    const PlaceSection       = 26.0      // Between two sections of places.
    const SingleColumn       = 600.0     // Widest column of a history that has no places beside it.
    const PlacesWidth        = 260.0     // Column of the places beside the reading.
    const PlacesGap          = 48.0      // Between the reading and the places.
    const PlacesStacked      = 400.0     // Widest column of the places under the reading.
    const SplitWidth         = 720.0     // Narrowest page that keeps the places beside the reading.
    const ScrollStep         = 48.0
    const BottomReserve      = 64.0     // The foot of the window, where the hint line stands.
    const MarkSize           = 64.0
    const MarkToLine         = 34.0
    const LineToActions      = 28.0
    const ActionInset        = 10.0
    const ActionsGap         = 8.0
    const TitleSize          = 22_u32
    const FontSize           = 14_u32
    const MonoSize           = 12_u32
    const HoldLimit: Time.Duration = 300_ms     // Longest time the first page stays empty.

    func create(parent: *Wnd, window: *ViewerWindow, explorer: maybe *Explorer = null)->*ViewerHome
    {
        with let result = Wnd.create!{ViewerHome}(parent, explorer ? "scope.explorer.places" : "scope.home")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .focusPolicy     = .Click
            .window          = window
            .explorer        = explorer
        }

        let texts      = appStrings()
        let metrics    = result.themeMetrics()
        let removeSize = metrics.control_InspectorHeight
        with result.clearButton = IconButton.createQuiet(result)
        {
            .tabIndex = 5
            .setQuietText(texts.home_Clear)
            .sigPressed += func|home = result|(_) { home.showClearMenu() }
            .hide()
        }

        with result.removeButton = IconButton.create(result,
                                                     result.theme().icon(.Remove, themeRowIconSize(metrics)),
                                                     Math.Rectangle{0, 0,
                                                                    removeSize,
                                                                    removeSize},
                                                     "scope.home.remove")
        {
            .updateFlags(.IconOnly)
            .focusPolicy = .Click
            .toolTip     = texts.home_RemoveRecent
            .sigPressed  += func|home = result|(_) { home.removeHovered() }
            .hide()
        }

        with result.resumeButton = PushButton.create(result, texts.home_Open, {}, "scope.home.resume", .Strong)
        {
            .tabIndex   = 1
            .sigPressed += func|home = result|(_) { home.openRow(0) }
            .hide()
        }

        with result.restartButton = PushButton.create(result, texts.home_StartOver, {}, "scope.home.restart", .Flat)
        {
            .tabIndex   = 2
            .sigPressed += func|home = result|(_) { home.restartRow(0) }
            .hide()
        }

        with result.openButton = PushButton.create(result, texts.home_OpenFile, {}, ViewerCommands.Open)
        {
            .tabIndex = 3
            .setToolTip(texts.home_OpenFile, Input.formatKeyShortcut(.Control, .O))
            .hide()
        }

        with result.exploreButton = PushButton.create(result, texts.cmd_Explore, {}, ViewerCommands.Explore)
        {
            .tabIndex = 4
            .setToolTip(texts.cmd_Explore, Input.formatKeyShortcut(.Control, .E))
            .hide()
        }

        for index in MaxRows
        {
            let order = index == 0 ? 0 : 5 + cast(s32, index)
            result.rowTargets.add(ViewerHomeTarget.create(result, .File, index, order))
        }

        for index in 2
        {
            result.actionTargets.add(ViewerHomeTarget.create(result, .Action, index, 3 + cast(s32, index)))
        }

        return result
    }

    // Shows `message` in place of the invitation, or the invitation with an empty one.
    mtd setMessage(message: string)
    {
        .message = message
        .invalidate()
    }

    // Keeps the page empty until the places and the saved pictures of the files are there, so that it
    // shows at once rather than in pieces. A drive that does not answer delays it by [[HoldLimit]] at most.
    mtd holdUntilWhole()
    {
        .holding = true
        .refreshButtons()
        .layoutChildren()
    }

    private mtd isWhole()->bool
    {
        if not .folders.isSettled() or (.preview.started and .preview.cachedOnly)
        {
            return false
        }

        for ref row in .rows where not row.cacheChecked
        {
            return false
        }

        return true
    }

    private mtd endHold(force = false)
    {
        if not .holding or not (force or .isWhole())
        {
            return
        }

        .holding = false
        .stopTimer(ref .holdTimer)
        .refreshButtons()
        .layoutChildren()
        .layoutRemoveButton()
        discard .app().animator.fadeIn(me, Time.Duration.fromSeconds(.themeMetrics().motion_PageSeconds))
        .invalidate()
    }

    // One clock drives all the pictures that arrive, so none restarts another.
    private mtd startPictureArrival()->f32
    {
        if not .isVisible() or .app().isReducedMotion()
        {
            return -1
        }

        let start = .pictureClock
        .app().animator.cancel(.pictureMotion)
        .pictureMotion = .app().animator.animateF32(me, AnimationChannel.from("Scope.Home.Pictures"), start, start + 1, func(home, value) { home.pictureClock = value }, .motion(.themeMetrics().motion_PageSeconds, .Linear))
        return start
    }

    private mtd motion(seconds: f32, easing: AnimationEasing)->AnimationOptions =>
        {duration: Time.Duration.fromSeconds(seconds), easing: easing}

    private mtd pictureOpacity(row: *const ViewerHomeRow)->f32 =>
        .app().animator.isActive(.pictureMotion) ? Math.saturate(.pictureClock - row.arrival) : 1

    // The ground of a row under the pointer, as it comes in.
    private mtd hotColor()->Color => Color.lerp(.themeColors().wnd_Bk, .themeColors().raised, .hoverOpacity)

    // Takes the last files read and the folders explored from the window's history again, keeping
    // the pictures of the files still shown.
    mtd refresh()
    {
        if .isLeaving()
        {
            return
        }

        .nameRow = Swag.U64.Max
        .resetNameScroll()

        if .explorer
        {
            .refreshPlaces()
            return
        }

        // A vacant cell invites; it has neither history nor folders to show.
        if .isVacant()
        {
            for ref old in .rows where old.texture.isValid()
            {
                .app().renderer.removeTexture(ref old.texture)
            }

            .rows.clear()
            .places.clear()
            .hovered      = Swag.U64.Max
            .hoveredPlace = Swag.U64.Max
            .chosen       = Swag.U64.Max
            .refreshButtons()
            .layoutChildren()
            .removeButton.hide()
            .invalidate()
            return
        }

        let window  = .window.historyWindow()
        let palette = thumbnailPalette(.window.themeColors())
        let recolor = palette != .previewPalette
        if recolor and .preview.started and thumbnailUsesTheme(ref window.index, .preview.path)
        {
            .preview.task.cancel()
        }

        .previewPalette = palette
        var rows: Array!{ViewerHomeRow}
        for index in Math.min(window.recent.count, MaxRows)
        {
            let file     = window.recent[index].toString()
            with let row = rows.emplaceInitAddress()
            {
                .file   = file
                .opened = index < window.recentOpened.count ? window.recentOpened[index] : 0
                .glyph  = me.theme().fileGlyph(file, false, 32)
            }

            // Home follows the folder of the file: one set to local pictures shows no poster here either,
            // and one whose tiles were given a shape keeps it. Nothing here waits for the picture, so
            // that its arrival moves nothing.
            let view = window.privacy.keptFolderView(Path.directoryName(file) orelse "")
            row.posters = .window.onlineMovies and (view == null or view.artwork == .Online)
            if view and view.forced
            {
                row.upright = view.board == .Posters
            }
            else
            {
                row.upright = row.posters and Viewers.Film.g_MovieDetectionSettings.nameMatches(file)
            }

            var plugin: u64
            if window.index.namePlugin(file, ref plugin)
            {
                let descriptor = ref window.index.plugins[plugin]
                row.previewable = descriptor.thumbnail != null or
                                  descriptor.textual or
                                  thumbnailUsesTheme(ref window.index, file) or
                                  descriptor.key == "archive"
                row.fit = descriptor.thumbnail != null and (descriptor.key == "image" or descriptor.key == "video") ? .Cover : .Contain
            }

            for ref old in .rows where old.file == file and
                                       (not recolor or not thumbnailUsesTheme(ref window.index, file))
            {
                row.texture      = old.texture
                row.framing      = old.framing
                row.arrival      = old.arrival
                row.attempted    = old.attempted and old.posters == row.posters
                row.cacheChecked = old.cacheChecked
                old.texture      = {}
            }
        }

        for ref old in .rows where old.texture.isValid()
        {
            .app().renderer.removeTexture(ref old.texture)
        }

        .rows = #move rows
        .refreshPlaces()

        if .hovered >= .rows.count
        {
            .hovered = Swag.U64.Max
        }

        if .hoveredPlace >= .places.count
        {
            .hoveredPlace = Swag.U64.Max
        }

        if .chosen >= .rows.count
        {
            .chosen = .rows.isEmpty() ? Swag.U64.Max : 0
        }

        .refreshButtons()
        .layoutChildren()
        .removeButton.hide()
        .requestPreview()
        .invalidate()
    }

    // Refreshing the home never waits for a saved path to answer. A newer history supersedes
    // a pending probe; its result cannot put forgotten folders back on the home.
    private mtd refreshPlaces()
    {
        .placesGeneration += 1
        if .folders.started
        {
            .folders.task.cancel()
            return
        }

        .startPlaces()
    }

    private mtd startPlaces()
    {
        .folders.start(me)
        .publishPlaces()
    }

    private mtd finishPlaces()
    {
        .folders.wait()
        if .isLeaving()
        {
            return
        }

        if .folders.generation != .placesGeneration
        {
            .startPlaces()
            return
        }

        if .folders.discovering
        {
            .folders.finishDiscovery()
            let history = .window.historyWindow()
            if .folders.useSystemPlaces and history.systemPlaces.isEmpty()
            {
                history.systemPlaces = .folders.system
            }
        }

        .folders.checkVolumes(me)
        .publishPlaces()
        .endHold()
    }

    private mtd finishVolume(volume: *ViewerHomeVolume)
    {
        if .isLeaving()
        {
            volume.wait()
            return
        }

        let wasAway = volume.answered and not volume.available
        .folders.finishVolume(volume, me)

        // A drive that comes back has the pictures its files could not give.
        if wasAway and volume.available
        {
            for ref row in .rows where not row.texture.isValid() and .folders.volumeOf(row.file) == volume
            {
                row.attempted = false
            }
        }

        .publishPlaces()
        .requestPreview()
        .endHold()
    }

    private mtd publishPlaces()
    {
        let focusedPlace = .focusedPlace()
        let focused      = focusedPlace < .places.count ? .places[focusedPlace] : ViewerHomePlace{}
        var anchor:  ViewerHomePlace
        var anchorY: f32
        if .explorer and (.scrollY > 0 or not focused.folder.isEmpty())
        {
            let layout = .layout()
            let top    = .clientRect().y
            for index in .places.count
            {
                let row = .placeRowRect(index, ref layout)
                if row.bottom() > top
                {
                    anchor  = .places[index]
                    anchorY = row.y
                    break
                }
            }
        }

        if .painted
        {
            .painted = false
            for ref place in .places
            {
                for ref candidate in .folders.found where candidate.sameEntry(place)
                {
                    candidate.shown = true
                    break
                }
            }
        }

        // A folder already read on the page keeps its row when its drive turns out to be away: the
        // page does not move under the eye.
        var recent = 0_u64
        .places.clear()
        for ref candidate in .folders.found
        {
            let stays = candidate.shown and .folders.isAway(candidate.folder)
            if not candidate.available and not stays and (candidate.group == .Recent or (not .explorer and candidate.group == .Folders))
            {
                continue
            }

            if candidate.group == .Recent
            {
                if recent == ViewerHomeFolders.MaxRecent
                {
                    break
                }

                recent += 1
            }

            var place = deref candidate
            place.glyph = place.placeIcon(.window, PlaceGlyph)
            .places.add(#move place)
        }

        while .placeTargets.count < .places.count
        {
            let index = .placeTargets.count
            let order = 5 + cast(s32, MaxRows + index)
            .placeTargets.add(ViewerHomeTarget.create(me, .Place, index, order))
        }

        .explored     = recent != 0
        .hoveredPlace = Swag.U64.Max
        let nextFocus = .findPlace(ref focused, fallbackToPath: true)
        if focused.folder.count and nextFocus == Swag.U64.Max
        {
            .chosen = Swag.U64.Max
            .setFocus()
        }

        .clampScroll()
        let nextAnchor = .findPlace(ref anchor)
        if nextAnchor < .places.count
        {
            .scrollY += .placeRect(nextAnchor).y - anchorY
            .clampScroll()
        }

        .layoutChildren()
        .layoutRemoveButton()
        if nextFocus < .places.count and nextFocus != focusedPlace
        {
            .placeTargets[nextFocus].setFocus()
        }

        .invalidate()
    }

    private mtd findPlace(previous: *const ViewerHomePlace, fallbackToPath = false)->u64
    {
        var fallback = Swag.U64.Max
        if not previous.folder.isEmpty()
        {
            for ref place, index in .places
            {
                if place.sameEntry(previous)
                {
                    return index
                }

                if fallbackToPath and
                   fallback == Swag.U64.Max and
                   Path.equals(place.folder, previous.folder)
                {
                    fallback = index
                }
            }
        }

        return fallback
    }

    private mtd focusedPlace()->u64
    {
        let focused = .focusedWindow()
        for target, index in .placeTargets where target == focused
        {
            return index
        }

        return Swag.U64.Max
    }

    // Remeasures the translated actions and chips without starting a new directory probe.
    mtd retranslate()
    {
        if not .explorer
        {
            .refreshButtons()
        }

        .layoutChildren()
        .invalidate()
    }

    // Names the card's action by what it does: where it takes the file up again, or only Open.
    private mtd refreshButtons()
    {
        let texts = appStrings()
        let point = .rows.isEmpty() ? null : .window.resumePoint(.rows[0].file)
        .resumeButton.setText(point ? point.positionText() : String.from(texts.home_Open))
        .resumeButton.fitWidthToLabel(96)
        .restartButton.setText(texts.home_StartOver)
        .restartButton.fitWidthToLabel()
        .openButton.setText(texts.home_OpenFile)
        .openButton.fitWidthToLabel(120)
        .exploreButton.setText(texts.cmd_Explore)
        .exploreButton.fitWidthToLabel(120)
        .clearButton.setQuietText(texts.home_Clear)
        .removeButton.toolTip = texts.home_RemoveRecent

        let history = not .rows.isEmpty() and not .holding
        .resumeButton.show(history)
        .restartButton.show(history and point != null)
        .clearButton.show(history)
        .openButton.show(not .holding)
        .exploreButton.show(not .holding)
    }

    // Reports whether this home is the invitation of a hole in a tiled scene: a quiet sentence
    // above the two direct actions, with no history and no folders.
    mtd isVacant()->bool
    {
        let workspace = .window.workspace
        return workspace and workspace.isTiled() and (workspace.vacancy == .window or workspace.scene()!.viewIndex(.window) != Swag.U64.Max)
    }

    // Returns where every part of the home stands, from the size of the home and how far it is
    // scrolled. The places stand beside the reading when the page is wide enough, under it
    // otherwise.
    mtd layout()->ViewerHomeLayout
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        if .explorer
        {
            let client = .clientRect()
            let inset  = Math.clamp(client.width / 40, HomeMinMargin, HomeMaxMargin)
            let height = .placesHeight()
            let range  = Math.max(height + 2 * inset - client.height, 0)
            return {places: {inset, inset - Math.min(.scrollY, range), Math.max(client.width - 2 * inset, 0), height},
                    height: height, scrollRange: range}
        }

        if .isVacant()
        {
            return {}
        }

        var result: #returntype
        let client   = .clientRect()
        let metrics  = .themeMetrics()
        let width    = Math.min(ColumnWidth, Math.max(client.width - 2 * ColumnMargin, 0))
        let left     = Math.round(client.horzCenter() - width * 0.5)
        let ceiling  = client.y + .stripInset() + 24
        let places   = .placesHeight()
        let discover = .folders.started and
                       .folders.discovering and
                       (.folders.useSystemPlaces or .folders.useDrives)
        let listed = places > 0 or discover
        let split  = (listed or not .rows.isEmpty()) and width >= SplitWidth
        let side   = PlacesWidth

        // A history is its reading with a column beside it, places or not. Without places the
        // reading is narrower, so that the pair stays one group in the middle of the window. A
        // window too narrow for two columns stacks them on the same two edges.
        let single = not split and not .rows.isEmpty()
        var main   = split ? width - side - PlacesGap : single ? Math.min(width, SingleColumn) : width
        if split and not listed
        {
            main = Math.min(main, SingleColumn)
        }

        let used  = split ? main + PlacesGap + side : main
        let start = split or single ? Math.round(client.horzCenter() - used * 0.5) : left

        // Beside a history, the direct actions open the column of the places as its first section,
        // rows like the places under them, so that all of them
        // say where a file comes from, and the card keeps its own action alone.
        result.rowActions = not .rows.isEmpty()
        let openSpan = LabelHeight + LabelGap + 2 * PlaceHeight
        let head     = split and result.rowActions ? openSpan + PlaceSection : 0

        // The reading: the card and the tiles, or the mark and the invitation of a first launch.
        var reading = 0.0
        if .rows.isEmpty()
        {
            reading = MarkSize + MarkToLine + LineToActions + metrics.btnPush_Height
        }
        else
        {
            result.columns = Math.clamp(cast(u64, (main + TileGap) / (TileMinWidth + TileGap)), 1, MaxTiles)
            let tileWidth = Math.floor((main - cast(f32, result.columns - 1) * TileGap) / cast(f32, result.columns))
            result.tile = {tileWidth, Math.round(tileWidth * 0.75)}
            let tiles     = .rows.count - 1
            let tileRows  = (tiles + result.columns - 1) / result.columns

            // A line is as tall as its tallest picture, and the others stand on the same foot, so the
            // names of a line stay level.
            var tilesSpan = 0.0
            for line in tileRows
            {
                result.lineTops[line] = tilesSpan
                result.lineHeights[line] = result.tile.y
                for index in 1 + line * result.columns until Math.min(1 + (line + 1) * result.columns, .rows.count)
                {
                    result.lineHeights[line] = Math.max(result.lineHeights[line], .tileHeight(index, ref result))
                }

                tilesSpan += result.lineHeights[line] + FileTile.captionHeight(me) + (line + 1 < tileRows ? TileGap : 0)
            }

            reading = LabelHeight + LabelGap + HeroHeight + (tiles ? SectionGap + LabelHeight + LabelGap + tilesSpan : 0)
        }

        // Under the reading, the direct actions come before the places.
        let below = single ? SectionGap + openSpan : 0
        result.height = split ? Math.max(reading, head + places) : reading + below + (places > 0 ? SectionGap + places : 0)
        let resting = Math.round(Math.max(ceiling, client.y + (client.height - result.height) * 0.42))
        result.scrollRange = Math.max(resting + result.height + BottomReserve - client.bottom(), 0)
        let top = resting - Math.min(.scrollY, result.scrollRange)

        // A first launch stands its mark and actions against the middle of the places beside it.
        let readingTop = split and .rows.isEmpty() ? top + Math.round((result.height - reading) * 0.42) : top
        if split
        {
            result.places = {start + main + PlacesGap, top + head, side, places}
        }
        else
        {
            let stacked = single ? main : Math.min(width, PlacesStacked)
            let x       = single ? start : Math.round(client.horzCenter() - stacked * 0.5)
            result.places = {x, readingTop + reading + below + SectionGap, stacked, places}
        }

        if .rows.isEmpty()
        {
            let centre = split ? start + main * 0.5 : client.horzCenter()
            result.column  = {start, readingTop, main, reading}
            result.mark    = {Math.round(centre - MarkSize * 0.5), readingTop, MarkSize, MarkSize}
            result.line    = readingTop + MarkSize + MarkToLine
            result.actions = result.line + LineToActions
            return result
        }

        result.column    = {start, top, main, reading}
        result.heroLabel = {start, top, main, LabelHeight}
        let heroWidth: f32 = .rows[0].upright ? cast(f32, Math.round(HeroHeight / ExplorerGrid.PosterAspect)) : HeroWidth
        result.hero      = {start, top + LabelHeight + LabelGap, heroWidth, HeroHeight}
        result.heroText  = {result.hero.right() + HeroGap, result.hero.y, Math.max(main - heroWidth - HeroGap, 0), HeroHeight}
        if .rows.count > 1
        {
            result.recentLabel = {start, result.hero.bottom() + SectionGap, main, LabelHeight}
            result.tilesTop    = result.recentLabel.bottom() + LabelGap
        }

        let openTop = split ? top : top + reading + SectionGap
        result.actions  = openTop + LabelHeight + LabelGap
        result.openRows = {split ? result.places.x : start, result.actions, split ? result.places.width : main, 2 * PlaceHeight}

        return result
    }

    // Returns the picture of row `index`: the card's for the first one, a tile's for the others.
    mtd pictureRect(index: u64)->Math.Rectangle
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let place = .layout()
        if index == 0
        {
            return place.hero
        }

        let tile   = index - 1
        let line   = tile / place.columns
        let height = .tileHeight(index, ref place)
        return {place.column.x + cast(f32, tile % place.columns) * (place.tile.x + TileGap),
                place.tilesTop + place.lineTops[line] + place.lineHeights[line] - height,
                place.tile.x, height}
    }

    private mtd const tileHeight(index: u64, place: *const ViewerHomeLayout)->f32 =>
        .rows[index].upright ? Math.round(place.tile.x * cast(f32, ExplorerGrid.PosterAspect)) : place.tile.y

    // Returns what the pointer can take of row `index`: the whole card, or a tile with its caption.
    mtd rowRect(index: u64)->Math.Rectangle
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let picture = .pictureRect(index)
        if index == 0
        {
            let text = .layout().heroText
            return {picture.x, picture.y, text.right() - picture.x, picture.height}
        }

        return {picture.x, picture.y, picture.width, picture.height + FileTile.captionHeight(me)}
    }

    // Returns the place of the cross that takes row `index` out of the history, in the corner of its picture.
    mtd removeRect(index: u64)->Math.Rectangle
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let picture = .pictureRect(index)
        let size    = .themeMetrics().control_InspectorHeight
        return {picture.right() - size - 4, picture.y + 4, size, size}
    }

    // Returns the ground of direct action `index`, opening a file then exploring a folder, when
    // the home has a history; an empty rectangle otherwise.
    mtd actionRect(index: u64)->Math.Rectangle
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let place = .layout()
        if not place.rowActions or index >= 2
        {
            return {}
        }

        let rows = place.openRows
        return {rows.x - PlaceInset, rows.y + cast(f32, index) * PlaceHeight, rows.width + 2 * PlaceInset, PlaceHeight}
    }

    private mtd actionAt(pos: Math.Point)->u64
    {
        for i in 2 where .actionRect(i).contains(pos) and .clientRect().contains(pos)
        {
            return i
        }

        return Swag.U64.Max
    }

    // Returns the height of the list of places, its section labels included; zero without places.
    mtd placesHeight()->f32
    {
        var result = 0.0
        for ref place, index in .places
        {
            if index == 0 or place.group != .places[index - 1].group
            {
                result += (index ? PlaceSection : 0) + LabelHeight + LabelGap
            }

            result += PlaceHeight
        }

        return result
    }

    // Returns the section label that opens the section of place `index`, or an empty rectangle
    // when the place is not the first of its section.
    mtd placeLabelRect(index: u64, place: *const ViewerHomeLayout)->Math.Rectangle
    {
        if index > 0 and .places[index].group == .places[index - 1].group
        {
            return {}
        }

        let row = .placeRowRect(index, place)
        return {place.places.x, row.y - LabelGap - LabelHeight, place.places.width, LabelHeight}
    }

    // Returns the ground of the row of place `index`, which reaches a little past its column so its
    // glyph stands on the edge the section labels share.
    private mtd placeRowRect(index: u64, place: *const ViewerHomeLayout)->Math.Rectangle
    {
        var y = place.places.y
        for i in Math.min(index + 1, .places.count)
        {
            if i == 0 or .places[i].group != .places[i - 1].group
            {
                y += (i ? PlaceSection : 0) + LabelHeight + LabelGap
            }

            if i == index
            {
                break
            }

            y += PlaceHeight
        }

        return {place.places.x - PlaceInset, y, place.places.width + 2 * PlaceInset, PlaceHeight}
    }

    // Returns the ground of the row of place `index`.
    mtd placeRect(index: u64)->Math.Rectangle
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let place = .layout()
        return .placeRowRect(index, ref place)
    }

    private mtd placeRemoveRect(index: u64)->Math.Rectangle
    {
        let rect = .placeRect(index)
        let size = .themeMetrics().control_InspectorHeight
        return {rect.right() - size - 2, Math.round(rect.vertCenter() - size * 0.5), size, size}
    }

    // Reports whether place `index` stands whole in the window, as the page is scrolled now.
    mtd placeShown(index: u64)->bool
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        if index >= .places.count
        {
            return false
        }

        let rect   = .placeRect(index)
        let client = .clientRect()
        return rect.y >= client.y and rect.bottom() <= client.bottom()
    }

    // Uses the same labels as the file chooser for known places, the root of a drive for a drive,
    // and path names for the other folders.
    mtd placeName(index: u64)->string
    {
        let place = ref .places[index]
        let label = ViewerHomePlace.systemLabel(place.specialDirectory)
        if label.count
        {
            return label
        }

        let folder = place.folder.toString()
        if place.group == .Drives
        {
            var root = folder
            while root.count > 1 and (root[root.count - 1] == '\\' or root[root.count - 1] == '/')
            {
                root = root[0 until root.count - 1]
            }

            let name = Path.fileName(root) orelse ""
            return name.count and root.count > 2 ? name : root
        }

        let name = Path.fileName(folder) orelse ""
        return name.count ? name : folder
    }

    // Pinned and recent folders show their parent at the end of the row.
    mtd placeDetail(index: u64)->String
    {
        let place = ref .places[index]
        return place.group == .Pinned or place.group == .Recent ? ViewerHome.folderText(place.folder, 1) : String{}
    }

    // Names the section of `group`.
    func groupName(group: ViewerHomePlaceGroup)->string
    {
        let texts = appStrings()
        switch group
        {
        case .Pinned:  return texts.home_Pinned
        case .Folders: return texts.home_Folders
        case .Drives:  return texts.home_Drives
        case .Recent:  return texts.home_RecentFolders
        }
    }

    // Keeps the page within its range after a resize or a change of what it holds.
    private mtd clampScroll()
    {
        // The home is resized while it is being created, before it knows its window.
        if .exploreButton == null
        {
            return
        }

        .scrollY = Math.clamp(.scrollY, 0, .layout().scrollRange)
    }

    // Scrolls the page by `delta`, kept within its range.
    mtd scrollBy(delta: f32)
        where ends any Application
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let before = .scrollY
        .scrollY = Math.clamp(.scrollY + delta, 0, .layout().scrollRange)
        if .scrollY == before
        {
            return
        }

        .hovered       = Swag.U64.Max
        .hoveredPlace  = Swag.U64.Max
        .hoveredAction = Swag.U64.Max
        .nameRow       = Swag.U64.Max
        .resetNameScroll()
        .layoutChildren()
        .layoutRemoveButton()
        .invalidate()
    }

    private mtd layoutChildren()
    {
        // The home lays out while it is being created, before its controls exist.
        if .exploreButton == null
        {
            return
        }

        let place  = .layout()
        let vacant = .isVacant()
        if vacant and not .empty
        {
            .empty = EmptyPane.create(me, unwrap .window.workspace, .window)
        }

        .empty?.show(vacant)
        let metrics = .themeMetrics()
        let height  = metrics.btnPush_Height
        for target, index in .rowTargets
        {
            target.show(not vacant and not .holding and index < .rows.count)
        }

        for target in .actionTargets
        {
            target.show(place.rowActions and not .holding)
        }

        for target, index in .placeTargets
        {
            target.show(not vacant and not .holding and index < .places.count)
        }

        if vacant
        {
            .openButton.hide()
            .exploreButton.hide()
            .empty!.setPosition(.clientRect())
            .empty.refresh()
            return
        }

        if .rows.isEmpty()
        {
            let width = .openButton.position.width + ActionsGap + .exploreButton.position.width
            let left  = Math.round(place.mark.horzCenter() - width * 0.5)
            .openButton.setPosition({left, place.actions, .openButton.position.width, height})
            .exploreButton.setPosition({left + .openButton.position.width + ActionsGap, place.actions, .exploreButton.position.width, height})
            return
        }

        // With a history the actions are rows; the buttons belong to a home without one.
        .openButton.hide()
        .exploreButton.hide()

        let bottom = place.heroText.bottom() - height
        .resumeButton.setPosition({place.heroText.x, bottom, .resumeButton.position.width, height})
        .restartButton.setPosition({.resumeButton.position.right() + ActionsGap, bottom, .restartButton.position.width, height})

        let label = .rows.count > 1 ? place.recentLabel : place.heroLabel
        let width = .clearButton.position.width
        let quiet = metrics.quiet_Height
        .clearButton.setPosition({label.right() - width, label.vertCenter() - quiet * 0.5, width, quiet})
    }

    private mtd layoutRemoveButton()
    {
        if .removeButton == null
        {
            return
        }

        // The pointer may already rest on a row of a page that does not show yet.
        if .holding
        {
            .removeButton.hide()
            return
        }

        let place = .hoveredPlace < .places.count ? ref .places[.hoveredPlace] : null
        .toolTip = place and not place.available ? appStrings().home_Unavailable : ""
        if place and place.pinned
        {
            .removeButton.toolTip = appStrings().home_RemovePinnedFolder
            .removeButton.setIcon(.theme().icon(.Star, themeRowIconSize(.themeMetrics())))
            .removeButton.setPosition(.placeRemoveRect(.hoveredPlace))
            .removeButton.show()
            return
        }

        if .hovered >= .rows.count
        {
            .removeButton.hide()
            return
        }

        .removeButton.toolTip = appStrings().home_RemoveRecent
        .removeButton.setIcon(.theme().icon(.Remove, themeRowIconSize(.themeMetrics())))
        .removeButton.setPosition(.removeRect(.hovered))
        .removeButton.show()
    }

    private mtd resetNameScroll()
    {
        .stopTimer(ref .nameTimer)
        .nameTick = 0
        .nameEnd  = 0
    }

    private mtd startNameScroll()
    {
        .resetNameScroll()
        if .nameRow >= .rows.count or not .isVisible() or .app().isReducedMotion()
        {
            return
        }

        let file = .rows[.nameRow].file.toString()
        let name = Path.fileName(file) orelse file
        .nameEnd = FileTile.nameScrollTicks(me, name, .pictureRect(.nameRow).width)
        if .nameEnd
        {
            .nameTimer = .addTimer(ExplorerGrid.NameScrollInterval)
        }
    }

    private mtd updateNameHover(pos: Math.Point)
    {
        var index = Swag.U64.Max
        for _, i in .rows where i > 0 and .rowRect(i).contains(pos)
        {
            index = i
            break
        }

        if index != .nameRow
        {
            .nameRow = index
            .startNameScroll()
            .invalidate()
        }
    }

    // Asks for the picture of the first row that has none yet, one at a time, in the background.
    mtd requestPreview()
    {
        if .retiring or .preview.started or .window.thumbnailMode or not .isVisible()
        {
            return
        }

        // Look up all the saved previews before the first source can block on an offline drive.
        for ref row, index in .rows where not row.cacheChecked
        {
            row.cacheChecked = true
            if row.previewable
            {
                .startPreview(index, cachedOnly: true)
                return
            }
        }

        // A file waits for the answer of its drive, and is not looked for on a drive that is away.
        if .folders.started
        {
            return
        }

        for ref row, index in .rows where not row.attempted
        {
            let volume = .folders.volumeOf(row.file)
            if volume and volume.isAwaited()
            {
                continue
            }

            row.attempted = true
            if row.previewable and not .folders.isAway(row.file)
            {
                .startPreview(index, cachedOnly: false)
                return
            }
        }
    }

    private mtd startPreview(index: u64, cachedOnly: bool)
    {
        .preview.path        = .rows[index].file
        .preview.recentFile  = true
        .preview.cachedOnly  = cachedOnly
        .preview.settings    = ThumbnailSettings.capture(.window, localArtworkOnly: true)
        .preview.foundPoster = .rows[index].posters
        if not .previewExecutor.isStarted()
        {
            .previewExecutor.start(.Background)
        }

        .preview.start(me, executor: ref .previewExecutor)
    }

    // A page that leaves makes nothing new, and ignores the end of a search.
    private mtd const isLeaving()->bool => .retiring or .isPendingDestroy

    // The workspace can leave this page behind while an OS request still owns its state.
    mtd cancelForRetirement()
    {
        .retiring = true
        .folders.task.cancel()
        for volume in .folders.volumes
        {
            volume.task.cancel()
        }

        .preview.task.cancel()
    }

    mtd hasPendingWork()->bool
    {
        for volume in .folders.volumes where volume.started and not volume.isDone()
        {
            return true
        }

        return (.folders.started and not .folders.isDone()) or (.preview.started and not .preview.isDone())
    }

    // Reports whether every row's picture was asked for and arrived, or failed.
    mtd previewsSettled()->bool
    {
        if .preview.started
        {
            return false
        }

        for ref row in .rows where not row.attempted
        {
            return false
        }

        return true
    }

    // Writes when a file was opened: the time today, "yesterday", the day within the week, and
    // the date before that.
    func openedText(opened, now: u64)->String
    {
        if not opened
        {
            return {}
        }

        let when  = Time.Timestamp.fromTicks(opened).toDateTime()
        let today = now / Time.TicksPerDay
        let day   = opened / Time.TicksPerDay
        if day == today
        {
            return Format.toString("%{02}:%{02}", when.hour, when.minute)
        }

        if day + 1 == today
        {
            return appStrings().home_Yesterday
        }

        if day + 7 > today
        {
            var names = Tokenize.split(appStrings().home_Weekdays, ' '_u8)
            let index = cast(u64, when.dayOfWeek())
            if index < names.count
            {
                return names[index]
            }
        }

        return Format.toString("%-%{02}-%{02}", when.year, when.month, when.day)
    }

    // Names the folder of `file` by its last `levels` levels, as a reader recognises it.
    func folderText(file: string, levels = 3_u32)->String
    {
        var result: #returntype
        var path = Path.directoryName(file) orelse ""
        for _ in levels
        {
            let name = Path.fileName(path) orelse ""
            if not name.count
            {
                break
            }

            result = result.isEmpty() ? String.from(name) : Format.toString("% / %", name, result)
            let parent = Path.directoryName(path) orelse ""
            if parent == path
            {
                break
            }

            path = parent
        }

        return result
    }

    mtd openAction(index: u64)
    {
        .sendCommandEvent(index == 0 ? ViewerCommands.Open : ViewerCommands.Explore)
    }

    mtd openPlace(index: u64)
    {
        .window.sendCommand!{PathOptions}(ViewerCommands.OpenPlace, {path: .places[index].folder})
    }

    // Opens row `index` where it was left, or from its start when it has no point.
    mtd openRow(index: u64)
    {
        if index >= .rows.count
        {
            return
        }

        .chosen = index
        .window.resumeFile(String.from(.rows[index].file))
    }

    // Opens row `index` from its start, forgetting where it was left.
    mtd restartRow(index: u64)
    {
        if index >= .rows.count
        {
            return
        }

        .chosen = index
        .window.restartFile(String.from(.rows[index].file))
    }

    // Takes row `index` out of the history.
    mtd removeRow(index: u64)
    {
        if index >= .rows.count
        {
            return
        }

        let file = String.from(.rows[index].file)
        .window.historyWindow().forgetRecent(file)
    }

    private mtd removeHovered()
    {
        if .hoveredPlace < .places.count and .places[.hoveredPlace].pinned
        {
            .window.unpinFolder(.places[.hoveredPlace].folder)
            return
        }

        .confirmRemoveHovered()
    }

    // Confirms the named row before taking it out of the recent-file list.
    mtd confirmRemoveRow(index: u64)
    {
        if index >= .rows.count
        {
            return
        }

        let file = String.from(.rows[index].file)
        var options: MessageDlgOptions
        options.title = appStrings().home_RemoveRecentTitle
        if MessageDlg.confirm(unwrap .window.surface,
                              Format.toString("%", Path.fileName(file) orelse file),
                              appStrings().home_AskRemoveRecent,
                              options: options) == Dialog.BtnYes
        {
            .window.historyWindow().forgetRecent(file)
        }
    }

    private mtd confirmRemoveHovered()
    {
        .confirmRemoveRow(.hovered)
    }

    // Opens the partial clears and, apart, the whole one.
    mtd showClearMenu()
    {
        const MissingId = "scope.home.clear.missing"
        const OlderId   = "scope.home.clear.older"
        const AllId     = "scope.home.clear.all"

        let texts    = appStrings()
        let theme    = .theme()
        let iconSize = themeRowIconSize(.themeMetrics())
        let history  = .window.historyWindow()
        let menu     = MenuCtrl.createPopup(me, owner: me)
        menu.addItem(texts.home_ClearMissing,
                     MissingId,
                     theme.icon(.Remove, iconSize),
                     disabled: history.historyCleanup.started or history.recent.isEmpty()).critical = true
        menu.addItem(texts.home_ClearOlder,
                     OlderId,
                     theme.icon(.Remove, iconSize),
                     disabled: history.olderRecentCount() == 0).critical = true
        menu.addSeparator()
        menu.addItem(texts.home_ClearAll, AllId, theme.icon(.RemoveAll, iconSize)).critical = true

        switch menu.doModal(.clearButton, autoDestroy: true) orelse ""
        {
        case MissingId: history.removeMissingRecent()
        case OlderId:   history.removeOlderRecent()
        case AllId:     history.confirmClearRecent()
        }
    }

    private mtd pictureAt(pos: Math.Point)->u64
    {
        for i in .rows.count where .pictureRect(i).contains(pos)
        {
            return i
        }

        return Swag.U64.Max
    }

    private mtd placeAt(pos: Math.Point)->u64
    {
        let place  = .layout()
        let client = .clientRect()
        for i in .places.count
        {
            let rect = .placeRowRect(i, ref place)
            if rect.contains(pos) and client.contains(pos)
            {
                return i
            }
        }

        return Swag.U64.Max
    }

    // Paints the card of the last file: its picture with how far it was read along its foot, its
    // name, where it lives and when it was opened, and where it was left. Its actions stand at the
    // foot of the words.
    private mtd paintHero(painter: *Painter, place: *const ViewerHomeLayout)
    {
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let row     = ref .rows[0]
        let point   = .window.resumePoint(row.file)

        var content: FileTile.Content
        content.texture = row.texture
        content.icon    = row.glyph
        var options: FileTile.Options
        options.fit            = row.fit
        options.previewPainter = row.cropPainter(row.upright ? .Poster : .HomeHero, .pictureOpacity(row))
        options.imageOpacity   = .pictureOpacity(row)
        options.hoverOpacity   = .hoverOpacity
        options.hovered        = .hovered == 0
        options.selected       = .rowTargets[0].hasFocus() or (.chosen == 0 and .hasFocus())
        options.focused        = .rowTargets[0].showsFocusRing()
        options.showCaption    = false
        FileTile.paint(me, painter, place.hero, ref content, options)

        if point
        {
            let thread = metrics.fileTile_RingWidth + 1
            painter.fillRect(Math.Rectangle{place.hero.x, place.hero.bottom() - thread, Math.round(place.hero.width * point.progress), thread}, colors.arc)
        }

        let text  = place.heroText
        let title = .theme().createDefaultFont(TitleSize, .Bold)
        let mono  = .theme().createDefaultFontFs(MonoSize)
        let scale = .deviceScale()
        let file  = row.file.toString()
        let name  = Path.fileName(file) orelse file
        var y     = text.y + 4
        painter.drawString(text.x, y, Painter.elideString(name, title, text.width, scale), title, colors.text)
        y += title.height + 6

        var facts = ViewerHome.folderText(file)
        let when  = ViewerHome.openedText(row.opened, .now ? .now : Time.Timestamp.now().ticks)
        if not when.isEmpty()
        {
            facts = facts.isEmpty() ? when : Format.toString("%  ·  %", facts, when)
        }

        painter.drawString(text.x, y, Painter.elideString(facts, mono, text.width, scale), mono, colors.faintText)
        y += mono.height + 12

        // A recording says how long it is beside where it was left; a page or a share is already
        // the words of the action.
        if point and point.length > 0
        {
            painter.drawString(text.x, y, point.shortText(), mono, colors.softText)
        }
    }

    // Paints the tile of row `index` through the shared file tile: when it was opened and, when it
    // has one, where it was left.
    private mtd paintTile(painter: *Painter, index: u64)
    {
        let row    = ref .rows[index]
        let point  = .window.resumePoint(row.file)
        let file   = row.file.toString()
        let when   = ViewerHome.openedText(row.opened, .now ? .now : Time.Timestamp.now().ticks)
        let detail = point ? point.shortText() : String.from("")

        var content: FileTile.Content
        content.texture = row.texture
        content.icon    = row.glyph
        content.name    = Path.fileName(file) orelse file
        content.facts   = when
        content.detail  = detail
        var options: FileTile.Options
        options.fit            = row.fit
        options.previewPainter = row.cropPainter(row.upright ? .Poster : .Grid, .pictureOpacity(row))
        options.imageOpacity   = .pictureOpacity(row)
        options.hoverOpacity   = index == .hovered ? .hoverOpacity : 1
        options.hovered        = index == .hovered or index == .nameRow
        options.selected       = .rowTargets[index].hasFocus() or (index == .chosen and .hasFocus())
        options.focused        = .rowTargets[index].showsFocusRing()
        options.nameTick       = index == .nameRow ? .nameTick : 0
        FileTile.paint(me, painter, .pictureRect(index), ref content, options)
    }

    // Paints the places in sections, with a spinner for a location that has not answered yet and a
    // critical glyph for one that did not.
    private mtd paintPlaces(painter: *Painter, place: *const ViewerHomeLayout)
    {
        var spinning = false
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let font    = .theme().createDefaultFont(FontSize)
        let mono    = .theme().createDefaultFontFs(MonoSize)
        let scale   = .deviceScale()
        let client  = .clientRect()
        for i in .places.count
        {
            let rect = .placeRowRect(i, place)
            if rect.bottom() < client.y or rect.y > client.bottom()
            {
                continue
            }

            let label = .placeLabelRect(i, place)
            if label.height > 0
            {
                SectionLabel.paint(me, painter, label, ViewerHome.groupName(.places[i].group))
            }

            let item     = ref .places[i]
            let hot      = i == .hoveredPlace
            let selected = .explorer and .placeTargets[i].hasFocus()
            if hot or selected
            {
                painter.fillRoundRect(rect, metrics.corner_Control, metrics.corner_Control, selected ? colors.selection : .hotColor())
            }

            let ink    = not item.available ? colors.faintText : hot or selected ? colors.text : colors.softText
            let glyphX = rect.x + PlaceInset
            let glyphY = Math.round(rect.vertCenter() - PlaceGlyph * 0.5)
            var glyph  = item.glyph
            if not item.available
            {
                glyph.color = colors.faintText
            }

            glyph.paint(painter, glyphX, glyphY, item.pinned ? colors.faintText : colors.softText)

            // The cross of a pinned row takes the place of its detail under the hand.
            let textX  = glyphX + PlaceGlyph + PlaceTextGap
            var right  = rect.right() - PlaceInset
            let remove = hot and item.pinned
            if remove
            {
                right -= metrics.control_InspectorHeight
            }

            // A volume or a share that has not answered yet says that something is going on.
            let checking = not item.checked and (item.group == .Drives or Directory.isRemote(item.folder))
            let detail   = item.available and not remove and not checking ? .placeDetail(i) : String{}
            if checking
            {
                Spinner.paintRing(painter, {right - PlaceGlyph, glyphY, PlaceGlyph, PlaceGlyph}, .checkingPhase, colors.spinner_Mark)
                right -= PlaceGlyph + PlaceTextGap
                spinning = true
            }
            else if not item.available
            {
                .theme().icon(.Critical, PlaceGlyph).paint(painter, right - PlaceGlyph, glyphY, colors.critical)
                right -= PlaceGlyph + PlaceTextGap
            }
            else if detail.count
            {
                let width = Painter.measureString(detail, mono).width
                painter.drawString(right - width, mono.opticalLineTop(rect.vertCenter()), detail, mono, colors.faintText)
                right -= width + PlaceTextGap
            }

            let name = Painter.elideString(.placeName(i), font, Math.max(right - textX, 0), scale)
            painter.drawString(textX, font.opticalLineTop(rect.vertCenter()), name, font, ink)
            if .placeTargets[i].showsFocusRing()
            {
                .theme().drawFocusRing(painter, rect, metrics.corner_Control)
            }
        }

        if spinning
        {
            .checkingPhase = Math.fract(.checkingPhase + .paintDeltaSeconds() * metrics.spinner_Speed)
            .invalidate()
        }
    }

    // Paints the thin thumb that says the page goes on below, or above, while it scrolls.
    private mtd paintScrollThumb(painter: *Painter, place: *const ViewerHomeLayout)
    {
        if place.scrollRange <= 0
        {
            return
        }

        let client = .clientRect()
        let track  = client.height - 2 * ActionInset
        let thumb  = Math.max(track * client.height / (client.height + place.scrollRange), 24)
        let y      = client.y + ActionInset + (track - thumb) * Math.min(.scrollY, place.scrollRange) / place.scrollRange
        painter.fillRoundRect({client.right() - 7, y, 3, thumb}, 1.5, 1.5, .themeColors().scrollBar_Box)
    }

    // Paints a home without history: the mark and the invitation; the actions are children.
    private mtd paintInvitation(painter: *Painter, place: *const ViewerHomeLayout)
    {
        let colors = .themeColors()
        let body   = .theme().createDefaultFont(FontSize)
        let mark   = .app().appGlyph(MarkSize)
        if mark.isValid()
        {
            mark.paint(painter, place.mark.x, place.mark.y, colors.strongLine)
        }

        let line  = .message.isEmpty() ? appStrings().home_Invite : .message.toString()
        let width = Painter.measureString(line, body).width
        painter.drawString(Math.round(place.mark.horzCenter() - width * 0.5), body.opticalLineTop(place.line), line, body, colors.softText)
    }

    // Paints the direct actions of a home with a history: beside it, or under it.
    private mtd paintOpenRows(painter: *Painter, place: *const ViewerHomeLayout)
    {
        let body = .theme().createDefaultFont(FontSize)
        if not place.rowActions
        {
            return
        }

        // The section of the direct actions: two rows with their shortcuts where a place shows its
        // detail.
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let texts   = appStrings()
        SectionLabel.paint(me, painter, {place.openRows.x, place.actions - LabelGap - LabelHeight, place.openRows.width, LabelHeight}, texts.home_OpenSection)
        let names:  [2] string     = [texts.home_OpenFile, texts.cmd_Explore]
        let glyphs: [2] ThemeIcons = [.OpenFile, .ExploreFolder]
        let keys:   [2] Input.Key  = [.O, .E]
        for i in 2_u32
        {
            let rect = .actionRect(i)
            let hot  = i == .hoveredAction
            if hot
            {
                painter.fillRoundRect(rect, metrics.corner_Control, metrics.corner_Control, .hotColor())
            }

            var glyph = .theme().icon(glyphs[i], PlaceGlyph)
            glyph.paint(painter, rect.x + PlaceInset, Math.round(rect.vertCenter() - PlaceGlyph * 0.5), colors.softText)
            painter.drawString(rect.x + PlaceInset + PlaceGlyph + PlaceTextGap, body.opticalLineTop(rect.vertCenter()), names[i], body, hot ? colors.text : colors.softText)
            let shortcut = Input.formatKeyShortcut(.Control, keys[i])
            paintKeyCaps(me, painter, rect.right() - PlaceInset - keyCapsWidth(me, shortcut), rect.vertCenter(), shortcut)
            if .actionTargets[i].showsFocusRing()
            {
                .theme().drawFocusRing(painter, rect, metrics.corner_Control)
            }
        }
    }
}

impl IWnd for ViewerHome
{
    mtd impl onLayout()
    {
        .layoutChildren()
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .clampScroll()
        .layoutChildren()
        .layoutRemoveButton()
        .startNameScroll()
    }

    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Show
        {
            .requestPreview()
        }
        else if evt.kind == .Hide
        {
            .nameRow = Swag.U64.Max
            .resetNameScroll()
        }

        evt.accepted = false
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if .holdTimer and evt.timer == .holdTimer
        {
            .endHold(force: true)
            return
        }

        if evt.timer != .nameTimer
        {
            return
        }

        .nameTick += (.nameEnd + ExplorerGrid.NameScrollMaxTicks - 1) / ExplorerGrid.NameScrollMaxTicks
        if .nameTick >= .nameEnd or
           not .isVisible() or
           .surface!.isMinimized or
           .app().isReducedMotion()
        {
            .resetNameScroll()
        }

        if .nameRow < .rows.count
        {
            .invalidateRect(.rowRect(.nameRow))
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        evt.accepted = false
        if evt.kind != .ChildFocusChanged
        {
            return
        }

        let focus = .focusedWindow()
        if focus and focus.parent == me
        {
            var rect = focus.position
            if focus is ViewerHomeTarget as target
            {
                rect = target.rect()
            }

            let client = .clientRect()
            let margin = .themeMetrics().focusRing_Size + .themeMetrics().focusRing_Offset
            if rect.y < client.y + .stripInset() + margin
            {
                .scrollBy(rect.y - client.y - .stripInset() - margin)
            }
            else if rect.bottom() > client.bottom() - margin
            {
                .scrollBy(rect.bottom() - client.bottom() + margin)
            }
        }

        .invalidate()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .folders.claim(evt)
        {
            .finishPlaces()
            return
        }

        for volume in .folders.volumes where volume.claim(evt)
        {
            .finishVolume(volume)
            return
        }

        if not .preview.claim(evt)
        {
            evt.accepted = false
            return
        }

        .preview.wait()
        if .retiring
        {
            .preview.image = {}
            return
        }

        let stalePalette = .preview.service.palette != .Neutral and
                           .preview.service.palette != thumbnailPalette(.window.themeColors()) and
                           .preview.themeSensitive
        for ref row in .rows where row.file == .preview.path and not .preview.task.isCancelled() and not stalePalette
        {
            if .preview.image.isValid()
            {
                let uploaded = .app().renderer.addImage(.preview.image)
                if uploaded.isValid()
                {
                    // A picture that takes the place of another one does not fade: the row would blink.
                    row.arrival = -1
                    if row.texture.isValid()
                    {
                        .app().renderer.removeTexture(ref row.texture)
                    }
                    else if .painted and not .holding
                    {
                        row.arrival = .startPictureArrival()
                    }

                    row.texture = uploaded
                    row.framing = .preview.framing
                }
            }
            else if .preview.failure != .None and row.texture.isValid()
            {
                .app().renderer.removeTexture(ref row.texture)
                row.texture = {}
            }

            break
        }

        .preview.image = {}
        .requestPreview()
        .endHold()
        .invalidate()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .cancelForRetirement()
        .folders.close()
        .preview.stop(ref .previewExecutor)
        .previewExecutor.close()
        for ref row in .rows where row.texture.isValid()
        {
            .app().renderer.removeTexture(ref row.texture)
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .holding
        {
            if not .holdTimer
            {
                .holdTimer = .addTimer(HoldLimit)
            }

            return
        }

        .painted = true
        let painter = evt.paintContext.painter
        let place   = .layout()
        painter.setAntialiased(true)

        if .explorer
        {
            .paintPlaces(painter, ref place)
            .paintScrollThumb(painter, ref place)
            return
        }

        if .isVacant()
        {
            return
        }

        if .rows.isEmpty()
        {
            .paintInvitation(painter, ref place)
            .paintPlaces(painter, ref place)
            .paintScrollThumb(painter, ref place)
            return
        }

        let texts = appStrings()
        let point = .window.resumePoint(.rows[0].file)
        SectionLabel.paint(me, painter, place.heroLabel, point ? texts.home_Continue : texts.home_LastOpened)
        .paintHero(painter, ref place)
        .paintOpenRows(painter, ref place)
        if .rows.count > 1
        {
            SectionLabel.paint(me, painter, place.recentLabel, texts.ui_Recent)
            for index in 1 until .rows.count
            {
                .paintTile(painter, index)
            }
        }

        // The cross stands over a picture, so it keeps a ground of its own to be read on.
        if .hovered < .rows.count
        {
            let metrics = .themeMetrics()
            painter.fillRoundRect(.removeRect(.hovered), metrics.corner_Control, metrics.corner_Control, .themeColors().surface)
        }

        .paintPlaces(painter, ref place)
        .paintScrollThumb(painter, ref place)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let pos = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Enter, .Move:
            .updateNameHover(pos)
            let picture = .pictureAt(pos)
            let place   = .placeAt(pos)
            let action  = .actionAt(pos)
            if picture != .hovered or
               place != .hoveredPlace or
               action != .hoveredAction or
               not .pointerIn
            {
                let placeChanged = place != .hoveredPlace
                let changed      = placeChanged or picture != .hovered or action != .hoveredAction
                if changed and (picture < .rows.count or place < .places.count or action < 2)
                {
                    discard .app().animator.animateF32(me, AnimationChannel.from("Scope.Home.Hover"), 0, 1, func(home, value) { home.hoverOpacity = value }, .motion(.themeMetrics().motion_QuickSeconds, .EaseOut))
                }

                let hadTip       = not .toolTip.isEmpty()
                .hovered       = picture
                .hoveredPlace  = place
                .hoveredAction = action
                .pointerIn     = true
                .layoutRemoveButton()
                if evt.kind == .Move and placeChanged
                {
                    if not .toolTip.isEmpty()
                    {
                        .app().toolTip.show(me, evt.surfacePos, .toolTip)
                    }
                    else if hadTip
                    {
                        .app().toolTip.hide()
                    }
                }

                .invalidate()
            }

            evt.accepted = false

        case .Leave:
            .updateNameHover(pos)
            let picture = .pictureAt(pos)
            .hovered       = picture
            .hoveredPlace  = .placeAt(pos)
            .hoveredAction = .actionAt(pos)
            .pointerIn     = picture < .rows.count
            .layoutRemoveButton()
            .invalidate()

        case .Wheel:
            .scrollBy(-evt.delta.y * ScrollStep)

        case .Released where evt.button == .Right:
            let place = .placeAt(pos)
            if place < .places.count
            {
                .window.showLocationMenu(.places[place].folder, evt.surfacePos, directory: true)
            }

        case .DoubleClick where evt.button == .Left and .explorer:
            let place = .placeAt(pos)
            if place < .places.count
            {
                .openPlace(place)
            }

        case .Pressed where evt.button == .Left:
            .setFocus()
            let action = .actionAt(pos)
            if action < .actionTargets.count
            {
                .openAction(action)
                return
            }

            let place = .placeAt(pos)
            if place < .places.count
            {
                if .places[place].pinned and .placeRemoveRect(place).contains(pos)
                {
                    .window.unpinFolder(.places[place].folder)
                    return
                }

                if .explorer
                {
                    .placeTargets[place].setFocus()
                }
                else
                {
                    .openPlace(place)
                }

                return
            }

            let row = .pictureAt(pos)
            if row >= .rows.count
            {
                return
            }

            if .removeRect(row).contains(pos)
            {
                .confirmRemoveRow(row)
                return
            }

            .openRow(row)

        default:
            evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        // The page scrolls by the keys of a page, with or without a history.
        if evt.kind == .Pressed and evt.modifiers == .None
        {
            let page = Math.max(.clientRect().height - BottomReserve, ScrollStep)
            switch evt.key
            {
            case .PageDown:
                .scrollBy(page)
                return

            case .PageUp:
                .scrollBy(-page)
                return

            case .End:
                .scrollBy(.layout().scrollRange)
                return

            case .Home:
                .scrollBy(-.scrollY)
                return

            case .Up, .Down where .explorer and .places.count:
                .placeTargets[evt.key == .Down ? 0 : .places.count - 1].setFocus()
                return

            default:
                break
            }
        }

        if evt.kind != .Pressed or evt.modifiers != .None or .rows.isEmpty()
        {
            evt.accepted = false
            return
        }

        switch evt.key
        {
        case .Left, .Up:
            .chosen = .chosen == Swag.U64.Max ? 0 : (.chosen ? .chosen - 1 : 0)

        case .Right, .Down:
            .chosen = .chosen == Swag.U64.Max ? 0 : Math.min(.chosen + 1, .rows.count - 1)

        case .Return where .chosen < .rows.count:
            .openRow(.chosen)

        case .Delete where .chosen < .rows.count:
            .confirmRemoveRow(.chosen)

        default:
            evt.accepted = false
            return
        }

        .invalidate()
    }

    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        .invalidate()
        evt.accepted = false
    }
}

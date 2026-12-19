#global internal

using Core, Pixel, Gui

// One file of the history the home shows: the first one as the card to take up again, the others
// as tiles.
struct ViewerHomeRow
{
    file:      String
    opened:    u64         // Local ticks of the last time it was opened; zero when unknown.
    glyph:     Icon        // Glyph of the file's kind, standing in for the picture until it arrives.
    texture:   Texture     // Preview of the file, rendered in the background; invalid until then.
    framing:   ThumbnailFraming
    attempted: bool     // Whether its preview was asked for, whatever came of it.

    // Only a viewer that decodes a picture of its file, or a text a reader can recognise, gives
    // the home a preview; a sample of the bytes of anything else says nothing about the file, so
    // its glyph stays. A picture fills its frame; a page of text stands whole inside it.
    previewable: bool
    fit = FileTile.Fit.Cover
}

impl ViewerHomeRow
{
    mtd cropPainter(shape: ThumbnailShape)->maybe func||(*Wnd, *Painter, Math.Rectangle)->bool
    {
        if not .texture.isValid() or (.fit != .Cover and not .framing.specimen)
        {
            return null
        }

        return func|row = me, shape|(host, painter, tile)->bool
        {
            row.framing.paint(host, painter, row.texture, tile, shape)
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
    available:        bool = true     // Whether the place answered the probe.
    freeSpace:        u64             // Room left on a drive; zero when unknown.
}

// Probes an immutable history snapshot away from the GUI thread, including when the shared
// worker pool is busy. An unavailable network location must not delay the first frame.
struct ViewerHomeFolders
{
    using operation: Viewer.BackgroundOperation
    executor:        Swag.Executor
    pinned:          Array!{String}
    recent:          Array!{String}
    system:          Array!{String}
    found:           Array!{ViewerHomePlace}     // The places, section after section, without glyphs.
    generation:      u64
    explored:        bool
    useSystemPlaces: bool
    useDrives:       bool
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
        .pinned = home.window.pinnedFolders
        .recent = home.window.exploredFolders
        .system = home.window.systemPlaces

        // Every tab is a page of the places, as the first window of the workspace is.
        let workspace = home.window.workspace
        let primary   = workspace and workspace.primary != null ? workspace.primary.home : home
        .useSystemPlaces = home.useSystemPlaces or primary.useSystemPlaces
        .useDrives       = home.useDrives or primary.useDrives
        if .system.isEmpty() and workspace and workspace.primary != null
        {
            .system = workspace.primary.systemPlaces
        }

        .found.clear()
        .generation = home.placesGeneration
        .explored   = false
        if not .executor.isStarted()
        {
            .executor.start(.Background)
        }

        let load = me
        .submit(func|load|() { load.probe() }, home, executor: ref .executor)
    }

    private mtd probe()
    {
        // Pinned folders stay listed while their location is away, so they can be unpinned.
        .collect(.pinned.toSlice(), .Pinned, retainMissing: true)

        // Known folders can be redirected to an offline share, so resolve them here rather than
        // in the window constructor.
        if .useSystemPlaces and .system.isEmpty()
        {
            for kind in SystemPlaceKinds
            {
                if Swag.isCancelled()
                {
                    return
                }

                .system.add(Env.getSpecialDirectory(kind))
            }
        }

        .collect(.system.toSlice(), .Folders, knownPlaces: .useSystemPlaces)
        if .useDrives
        {
            .collectDrives()
        }

        let before = .found.count
        .collect(.recent.toSlice(), .Recent, limit: MaxRecent)
        .explored = .found.count > before
    }

    // Lists the volumes a reader stores files on. Linux mounts every virtual filesystem too,
    // so there only the root and the removable or added mounts are places.
    private mtd collectDrives()
    {
        let drives = catch Directory.drives()
        {
            return
        }

        var count = 0_u64
        for drive in drives
        {
            if Swag.isCancelled() or count == MaxDrives
            {
                return
            }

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

            with var place: ViewerHomePlace
            {
                .folder    = deref drive
                .group     = .Drives
                .available = Directory.exists(deref drive)
                .freeSpace = .available ? (catch Directory.freeSpace(deref drive) orelse 0) : 0
            }

            .found.add(#move place)
            count += 1
        }
    }

    // Adds the folders of `paths` to `group`, once each across the whole page. A folder already
    // listed above, a pinned one among the recent ones say, is not listed again.
    private mtd collect(paths: [..] const String, group: ViewerHomePlaceGroup, knownPlaces = false, retainMissing = false, limit = Swag.U64.Max)
    {
        var count = 0_u64
        for path, index in paths
        {
            if Swag.isCancelled() or count == limit
            {
                return
            }

            if path.isEmpty()
            {
                continue
            }

            var duplicate = false
            for ref existing in .found where Path.equals(existing.folder, deref path)
            {
                duplicate = true
                break
            }

            if duplicate
            {
                continue
            }

            let available = Directory.exists(deref path)
            if not available and not retainMissing
            {
                continue
            }

            with var place: ViewerHomePlace
            {
                .folder           = deref path
                .group            = group
                .pinned           = group == .Pinned
                .available        = available
                .specialDirectory = knownPlaces and index < SystemPlaceKinds.count ? SystemPlaceKinds[index] : Env.SpecialDirectory.Temp
            }

            .found.add(#move place)
            count += 1
        }
    }
}

// Where the parts of the home stand, from the size of the window.
struct ViewerHomeLayout
{
    column:      Math.Rectangle     // The measured column every part shares an edge with.
    mark:        Math.Rectangle     // The Scope mark of a home without history.
    line:        f32                // Middle of the invitation beside the direct actions.
    actions:     f32                // Top of the direct actions.
    heroLabel:   Math.Rectangle     // Section label of the card.
    hero:        Math.Rectangle     // Picture of the card.
    heroText:    Math.Rectangle     // Words of the card, beside its picture.
    recentLabel: Math.Rectangle     // Section label of the tiles.
    tile:        Math.Point         // Size of the picture of one tile.
    tilesTop:    f32
    columns:     u64 = 1
    places:      Math.Rectangle     // The list of the places: beside the reading, or under it.
    sideActions: bool     // Whether the direct actions head the column of the places.
    height:      f32      // Height of the whole page, both columns.
    scrollRange: f32      // How far the page scrolls; zero when it fits the window.
    invite:      bool     // Whether a vacant cell has room for its sentence above its two actions.
}

// The window without a file, and the page of the places of the machine.
//
// The reading stands in the main column: the last file as a card with its picture, where it was
// left and the one action that takes it up again; the files before it as tiles with their
// pictures. The invitation to drop and the direct actions remain between the last file and the
// recent ones. Without history, the Scope mark joins those actions. Beside the reading, or under
// it in a narrow window, the places are one list in sections: the folders the reader pinned, the
// system's known folders, the drives with the room left on them, and the folders explored lately.
// The page scrolls when it is taller than the window. Everything older is in the lens, under `/`.
//
// The tile under the pointer is ringed and offers the cross that takes it out of the history; the
// Clear menu at the end of the label of the tiles offers the partial clears and, apart, the whole
// one.
struct ViewerHome
{
    using wnd: Wnd

    late window:        *ViewerWindow
    late clearButton:   *IconButton
    late removeButton:  *IconButton
    late resumeButton:  *PushButton
    late restartButton: *PushButton
    late openButton:    *PushButton
    late exploreButton: *PushButton

    message:          String     // Sentence standing in for the invitation, such as why a file did not open.
    rows:             Array!{ViewerHomeRow}
    places:           Array!{ViewerHomePlace}
    explored:         bool     // Whether `places` hold folders the reader explored lately.
    hovered:          u64 = Swag.U64.Max
    hoveredPlace:     u64 = Swag.U64.Max
    hoveredAction:    u64 = Swag.U64.Max
    chosen:           u64 = Swag.U64.Max
    pointerIn:        bool
    now:              u64     // Local ticks the times are written against; zero for the clock.
    preview:          ExplorerPreview
    previewExecutor:  Swag.Executor
    previewRow:       u64 = Swag.U64.Max
    folders:          ViewerHomeFolders
    placesGeneration: u64
    useSystemPlaces:  bool
    useDrives:        bool
    scrollY:          f32     // How far the page is scrolled down.
}

impl ViewerHome
{
    // The measures of the home, from its picture.
    const ColumnWidth   = 880.0
    const ColumnMargin  = 48.0
    const HeroHeight    = 150.0
    const HeroWidth     = 240.0     // A 16:10 picture: a film frame, a page, a photograph.
    const HeroGap       = 28.0
    const LabelHeight   = 20.0
    const LabelGap      = 12.0
    const SectionGap    = 36.0
    const TileGap       = 20.0
    const TileMinWidth  = 120.0
    const MaxTiles      = 5_u64
    const MaxRows       = 1 + MaxTiles
    const PlaceHeight   = 30.0
    const PlaceInset    = 10.0     // Ground of a place row around the edge of its column.
    const PlaceGlyph    = 16.0
    const PlaceTextGap  = 10.0      // Between the glyph of a place and its name.
    const PlaceSection  = 26.0      // Between two sections of places.
    const PlacesWidth   = 260.0     // Column of the places beside the reading.
    const PlacesGap     = 48.0      // Between the reading and the places.
    const PlacesStacked = 400.0     // Widest column of the places under the reading.
    const SplitWidth    = 720.0     // Narrowest page that keeps the places beside the reading.
    const ScrollStep    = 48.0
    const HintGap       = 6.0      // Between the direct actions and the invitation under them.
    const BottomReserve = 64.0     // The foot of the window, where the hint line stands.
    const MarkSize      = 64.0
    const MarkToLine    = 34.0
    const LineToActions = 28.0
    const ActionInset   = 10.0
    const ActionsGap    = 8.0
    const VacantMargin  = 12.0     // Room a vacant cell keeps around its sentence and actions.
    const VacantGap     = 14.0     // Between the sentence of a vacant cell and its first action.
    const TitleSize     = 22_u32
    const FontSize      = 14_u32
    const MonoSize      = 12_u32

    func create(parent: *Wnd, window: *ViewerWindow)->*ViewerHome
    {
        with let result = Wnd.create!{ViewerHome}(parent, "scope.home")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .focusPolicy     = .Click
            .window          = window
        }

        let texts      = appStrings()
        let metrics    = result.themeMetrics()
        let removeSize = metrics.control_InspectorHeight
        with result.clearButton = IconButton.createQuiet(result)
        {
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
            .toolTip    = texts.home_RemoveRecent
            .sigPressed += func|home = result|(_) { home.removeHovered() }
            .hide()
        }

        with result.resumeButton = PushButton.create(result, texts.home_Open, {}, "scope.home.resume", .Strong)
        {
            .sigPressed += func|home = result|(_) { home.openRow(0) }
            .hide()
        }

        with result.restartButton = PushButton.create(result, texts.home_StartOver, {}, "scope.home.restart", .Flat)
        {
            .sigPressed += func|home = result|(_) { home.restartRow(0) }
            .hide()
        }

        with result.openButton = PushButton.create(result, texts.home_OpenFile, {}, ViewerCommands.Open)
        {
            .toolTip = Input.formatKeyShortcut(.Control, .O)
            .hide()
        }

        with result.exploreButton = PushButton.create(result, texts.cmd_Explore, {}, ViewerCommands.Explore)
        {
            .toolTip = Input.formatKeyShortcut(.Control, .E)
            .hide()
        }

        return result
    }

    // Shows `message` in place of the invitation, or the invitation with an empty one.
    mtd setMessage(message: string)
    {
        .message = message
        .invalidate()
    }

    // Takes the last files read and the folders explored from the window's history again, keeping
    // the pictures of the files still shown.
    mtd refresh()
    {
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

        let window = .window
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

            var plugin: u64
            if window.index.namePlugin(file, ref plugin)
            {
                let descriptor = ref window.index.plugins[plugin]
                row.previewable = descriptor.thumbnail != null or descriptor.textual
                row.fit         = descriptor.thumbnail != null and (descriptor.key == "image" or descriptor.key == "video") ? .Cover : .Contain
            }

            for ref old in .rows where old.file == file
            {
                row.texture   = old.texture
                row.framing   = old.framing
                row.attempted = old.attempted
                old.texture   = {}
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

        .folders.start(me)
    }

    private mtd finishPlaces()
    {
        .folders.wait()
        if .folders.generation != .placesGeneration
        {
            .folders.start(me)
            return
        }

        if .folders.useSystemPlaces and .window.systemPlaces.isEmpty()
        {
            .window.systemPlaces = .folders.system
        }

        .places = .folders.found
        for ref place in .places
        {
            place.glyph = .theme().fileGlyph(place.folder, true)
        }

        .explored     = .folders.explored
        .hoveredPlace = Swag.U64.Max
        .clampScroll()
        .layoutChildren()
        .invalidate()
    }

    // Remeasures the translated actions and chips without starting a new directory probe.
    mtd retranslate()
    {
        .refreshButtons()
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

        let history = not .rows.isEmpty()
        .resumeButton.show(history)
        .restartButton.show(point != null)
        .clearButton.show(history)
        .openButton.show()
        .exploreButton.show()
    }

    // Reports whether this home is the invitation of a hole in a tiled scene: a quiet sentence
    // above the two direct actions, with no history and no folders.
    mtd isVacant()->bool
    {
        let workspace = .window.workspace
        return workspace != null and workspace.vacancy == .window and workspace.isTiled()
    }

    // Returns where the invitation of a vacant cell stands, centred in the cell. The sentence is the
    // first to give way when the cell is small; the two actions stay stacked.
    private mtd vacantLayout()->ViewerHomeLayout
    {
        var result: #returntype
        let client  = .clientRect()
        let metrics = .themeMetrics()
        let body    = .theme().createDefaultFont(FontSize)
        let height  = metrics.btnPush_Height
        let actions = 2 * height + ActionsGap
        let full    = body.height + VacantGap + actions
        result.invite = client.height >= full + 2 * VacantMargin
        let span = result.invite ? full : actions
        let top  = Math.round(client.y + (client.height - span) * 0.5)
        result.column  = {client.x, top, client.width, span}
        result.line    = top + body.height * 0.5
        result.actions = result.invite ? top + body.height + VacantGap : top
        return result
    }

    // Returns where every part of the home stands, from the size of the home and how far it is
    // scrolled. The places stand beside the reading when the page is wide enough, under it
    // otherwise.
    mtd layout()->ViewerHomeLayout
    {
        if .isVacant()
        {
            return .vacantLayout()
        }

        var result: #returntype
        let client  = .clientRect()
        let metrics = .themeMetrics()
        let width   = Math.min(ColumnWidth, Math.max(client.width - 2 * ColumnMargin, 0))
        let left    = Math.round(client.horzCenter() - width * 0.5)
        let ceiling = client.y + .stripInset() + 24
        let places  = .placesHeight()
        let split   = places > 0 and width >= SplitWidth
        let body    = .theme().createDefaultFont(FontSize)
        let hint    = Math.ceil(Painter.measureString(appStrings().home_Invite, body).width)
        let side    = Math.max(PlacesWidth, .rows.isEmpty() ? 0 : hint + PlaceGlyph + PlaceTextGap)
        let main    = split ? width - side - PlacesGap : width

        // Beside a history, the direct actions open the column of the places as its first section,
        // rows like the places under them, with the invitation to drop as their foot: all say
        // where a file comes from, and the card keeps its own action alone.
        result.sideActions = split and not .rows.isEmpty()
        let head = result.sideActions ? LabelHeight + LabelGap + 2 * PlaceHeight + HintGap + body.height + PlaceSection : 0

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
            let tilesSpan = tiles ? cast(f32, tileRows) * (result.tile.y + FileTile.captionHeight(me)) + cast(f32, tileRows - 1) * TileGap : 0
            let afterCard = result.sideActions ? SectionGap : metrics.btnPush_Height + 2 * ActionInset
            reading = LabelHeight + LabelGap + HeroHeight + afterCard + (tiles ? LabelHeight + LabelGap + tilesSpan : 0)
        }

        result.height = split ? Math.max(reading, head + places) : reading + (places > 0 ? SectionGap + places : 0)
        let resting = Math.round(Math.max(ceiling, client.y + (client.height - result.height) * 0.42))
        result.scrollRange = Math.max(resting + result.height + BottomReserve - client.bottom(), 0)
        let top = resting - Math.min(.scrollY, result.scrollRange)

        // A first launch stands its mark and actions against the middle of the places beside it.
        let readingTop = split and .rows.isEmpty() ? top + Math.round((result.height - reading) * 0.42) : top
        if split
        {
            result.places = {left + main + PlacesGap, top + head, side, places}
        }
        else
        {
            let stacked = Math.min(width, PlacesStacked)
            let x       = .rows.isEmpty() ? Math.round(client.horzCenter() - stacked * 0.5) : left
            result.places = {x, readingTop + reading + SectionGap, stacked, places}
        }

        if .rows.isEmpty()
        {
            let centre = split ? left + main * 0.5 : client.horzCenter()
            result.column  = {left, readingTop, main, reading}
            result.mark    = {Math.round(centre - MarkSize * 0.5), readingTop, MarkSize, MarkSize}
            result.line    = readingTop + MarkSize + MarkToLine
            result.actions = result.line + LineToActions
            return result
        }

        let actionSpan = result.sideActions ? SectionGap : metrics.btnPush_Height + 2 * ActionInset
        result.column    = {left, top, main, reading}
        result.heroLabel = {left, top, main, LabelHeight}
        result.hero      = {left, top + LabelHeight + LabelGap, HeroWidth, HeroHeight}
        result.heroText  = {result.hero.right() + HeroGap, result.hero.y, Math.max(main - HeroWidth - HeroGap, 0), HeroHeight}
        result.actions   = result.sideActions ? top + LabelHeight + LabelGap : result.hero.bottom() + ActionInset
        result.line      = result.sideActions ?
                           result.actions + 2 * PlaceHeight + HintGap + body.height * 0.5 :
                           result.hero.bottom() + ActionInset + metrics.btnPush_Height * 0.5
        let bottom = result.hero.bottom() + actionSpan
        if .rows.count > 1
        {
            result.recentLabel = {left, bottom, main, LabelHeight}
            result.tilesTop    = result.recentLabel.bottom() + LabelGap
        }

        return result
    }

    // Returns the picture of row `index`: the card's for the first one, a tile's for the others.
    mtd pictureRect(index: u64)->Math.Rectangle
    {
        let place = .layout()
        if index == 0
        {
            return place.hero
        }

        let tile = index - 1
        return {place.column.x + cast(f32, tile % place.columns) * (place.tile.x + TileGap),
                place.tilesTop + cast(f32, tile / place.columns) * (place.tile.y + FileTile.captionHeight(me) + TileGap),
                place.tile.x, place.tile.y}
    }

    // Returns what the pointer can take of row `index`: the whole card, or a tile with its caption.
    mtd rowRect(index: u64)->Math.Rectangle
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
    {
        let picture = .pictureRect(index)
        let size    = .themeMetrics().control_InspectorHeight
        return {picture.right() - size - 4, picture.y + 4, size, size}
    }

    // Returns the ground of direct action `index`, opening a file then exploring a folder, when
    // the actions head the column of the places; an empty rectangle otherwise.
    mtd actionRect(index: u64)->Math.Rectangle
    {
        let place = .layout()
        if not place.sideActions or index >= 2
        {
            return {}
        }

        return {place.places.x - PlaceInset, place.actions + cast(f32, index) * PlaceHeight, place.places.width + 2 * PlaceInset, PlaceHeight}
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
        let place  = ref .places[index]
        let labels = Gui.strings()
        switch place.specialDirectory
        {
        case .Desktop:       return labels.browser_Desktop
        case .UserPictures:  return labels.browser_Pictures
        case .UserVideos:    return labels.browser_Videos
        case .UserMusic:     return labels.browser_Music
        case .UserDocuments: return labels.browser_Documents
        case .Downloads:     return labels.browser_Downloads
        default:             break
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

    // Returns the faint words at the end of the row of place `index`: the room left on a drive,
    // the folder a pinned or recent folder lives in, or that the place did not answer.
    mtd placeDetail(index: u64)->String
    {
        let place = ref .places[index]
        if not place.available
        {
            return String.from(appStrings().home_Unavailable)
        }

        switch place.group
        {
        case .Drives: return place.freeSpace ? Format.toString(appStrings().explore_FreeSpace, displaySize(place.freeSpace)) : String{}
        case .Pinned, .Recent: return ViewerHome.folderText(place.folder, 1)
        default:      return {}
        }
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

        let place   = .layout()
        let metrics = .themeMetrics()
        let height  = metrics.btnPush_Height
        if .isVacant()
        {
            // The actions are measured again each time, so a narrow cell never shrinks them for good.
            .openButton.fitWidthToLabel(120)
            .exploreButton.fitWidthToLabel(120)
            let client = .clientRect()
            let room   = Math.max(client.width - 2 * VacantMargin, 0)
            let width  = Math.min(Math.max(.openButton.position.width, .exploreButton.position.width), room)
            let left   = Math.round(client.horzCenter() - width * 0.5)
            .openButton.setPosition({left, place.actions, width, height})
            .exploreButton.setPosition({left, place.actions + height + ActionsGap, width, height})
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

        // Beside the places, the actions are rows of the list; the buttons stand for them elsewhere.
        .openButton.show(not place.sideActions)
        .exploreButton.show(not place.sideActions)
        let actionsWidth = .openButton.position.width + ActionsGap + .exploreButton.position.width
        let actionsLeft  = place.column.right() - actionsWidth
        .openButton.setPosition({actionsLeft, place.actions, .openButton.position.width, height})
        .exploreButton.setPosition({.openButton.position.right() + ActionsGap, place.actions, .exploreButton.position.width, height})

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

        if .hoveredPlace < .places.count and .places[.hoveredPlace].pinned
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

    // Asks for the picture of the first row that has none yet, one at a time, in the background.
    mtd requestPreview()
    {
        if .preview.started or .window.thumbnailMode or not .isVisible()
        {
            return
        }

        for ref row, index in .rows where not row.attempted
        {
            row.attempted = true
            if not row.previewable
            {
                continue
            }

            .previewRow       = index
            .preview.path     = row.file
            .preview.opening  = false
            .preview.online   = false
            .preview.settings = ThumbnailSettings.capture(.window, localArtworkOnly: true)
            .preview.mediaFile.clear()
            .preview.archivePath.clear()
            if not .previewExecutor.isStarted()
            {
                .previewExecutor.start(.Background)
            }

            .preview.start(me, executor: ref .previewExecutor)
            return
        }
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
        for levels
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
        .window.forgetRecent(file)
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
            .window.forgetRecent(file)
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
        let menu     = MenuCtrl.createPopup(me, owner: me)
        menu.addItem(texts.home_ClearMissing,
                     MissingId,
                     theme.icon(.Remove, iconSize),
                     disabled: .window.historyCleanup.started or .window.recent.isEmpty()).critical = true
        menu.addItem(texts.home_ClearOlder,
                     OlderId,
                     theme.icon(.Remove, iconSize),
                     disabled: .window.olderRecentCount() == 0).critical = true
        menu.addSeparator()
        menu.addItem(texts.home_ClearAll, AllId, theme.icon(.RemoveAll, iconSize)).critical = true

        switch menu.doModal(.clearButton, autoDestroy: true) orelse ""
        {
        case MissingId: .window.removeMissingRecent()
        case OlderId:   .window.removeOlderRecent()
        case AllId:     .window.confirmClearRecent()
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
        options.previewPainter = row.cropPainter(.HomeHero)
        options.hovered        = .hovered == 0
        options.selected       = .chosen == 0 and .hasFocus()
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
        if not row.texture.isValid()
        {
            content.placeholder = Path.extension(file) orelse ""
        }

        var options: FileTile.Options
        options.fit            = row.fit
        options.previewPainter = row.cropPainter(.Grid)
        options.hovered        = index == .hovered
        options.selected       = index == .chosen and .hasFocus()
        FileTile.paint(me, painter, .pictureRect(index), ref content, options)
    }

    // Paints the places as one list in sections: a glyph, the name, and faint at the end of the row
    // the room left on a drive or the folder a folder lives in. The row under the hand is raised;
    // a place that did not answer stays listed, faded, and reports its failure only when opened.
    private mtd paintPlaces(painter: *Painter, place: *const ViewerHomeLayout)
    {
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

            let item = ref .places[i]
            let hot  = i == .hoveredPlace
            if hot
            {
                painter.fillRoundRect(rect, metrics.corner_Control, metrics.corner_Control, colors.raised)
            }

            let ink    = not item.available ? colors.faintText : hot ? colors.text : colors.softText
            let glyphX = rect.x + PlaceInset
            let glyphY = Math.round(rect.vertCenter() - PlaceGlyph * 0.5)
            if item.group == .Drives
            {
                paintDriveGlyph(painter, {glyphX, glyphY, PlaceGlyph, PlaceGlyph}, item.available ? colors.softText : colors.faintText)
            }
            else
            {
                var glyph = item.pinned ? .theme().icon(.StarFilled, PlaceGlyph) : item.glyph
                glyph.sizeX, glyph.sizeY = PlaceGlyph
                glyph.paint(painter, glyphX, glyphY, colors.faintText)
            }

            // The cross of a pinned row takes the place of its detail under the hand.
            let textX  = glyphX + PlaceGlyph + PlaceTextGap
            var right  = rect.right() - PlaceInset
            let detail = hot and item.pinned ? String{} : .placeDetail(i)
            if detail.count
            {
                let width = Painter.measureString(detail, mono).width
                painter.drawString(right - width, mono.opticalLineTop(rect.vertCenter()), detail, mono, colors.faintText)
                right -= width + PlaceTextGap
            }
            else if hot and item.pinned
            {
                right -= metrics.control_InspectorHeight
            }

            let name = Painter.elideString(.placeName(i), font, Math.max(right - textX, 0), scale)
            painter.drawString(textX, font.opticalLineTop(rect.vertCenter()), name, font, ink)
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

    // Paints the invitation of a vacant cell: one faint sentence, when the cell has room for it.
    private mtd paintVacancy(painter: *Painter, place: *const ViewerHomeLayout)
    {
        if not place.invite
        {
            return
        }

        let body  = .theme().createDefaultFont(FontSize)
        let line  = appStrings().home_VacantInvite
        let width = Painter.measureString(line, body).width
        painter.drawString(Math.round(.clientRect().horzCenter() - width * 0.5), body.opticalLineTop(place.line), line, body, .themeColors().faintText)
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

    // Keeps the drop invitation visible beside the same opening controls when history exists.
    private mtd paintDropHint(painter: *Painter, place: *const ViewerHomeLayout)
    {
        let body = .theme().createDefaultFont(FontSize)
        if not place.sideActions
        {
            painter.drawString(place.column.x, body.opticalLineTop(place.line), appStrings().home_Invite, body, .themeColors().softText)
            return
        }

        // The section of the direct actions: two rows with their shortcuts where a place shows its
        // detail, and the invitation to drop under them, faint, on the edge of their names.
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let mono    = .theme().createDefaultFontFs(MonoSize)
        let texts   = appStrings()
        SectionLabel.paint(me, painter, {place.places.x, place.actions - LabelGap - LabelHeight, place.places.width, LabelHeight}, texts.home_OpenSection)
        let names:  [2] string     = [texts.home_OpenFile, texts.cmd_Explore]
        let glyphs: [2] ThemeIcons = [.OpenFile, .ExploreFolder]
        let keys:   [2] Input.Key  = [.O, .E]
        for i in 2
        {
            let rect = .actionRect(i)
            let hot  = i == .hoveredAction
            if hot
            {
                painter.fillRoundRect(rect, metrics.corner_Control, metrics.corner_Control, colors.raised)
            }

            var glyph = .theme().icon(glyphs[i], PlaceGlyph)
            glyph.paint(painter, rect.x + PlaceInset, Math.round(rect.vertCenter() - PlaceGlyph * 0.5), colors.softText)
            painter.drawString(rect.x + PlaceInset + PlaceGlyph + PlaceTextGap, body.opticalLineTop(rect.vertCenter()), names[i], body, hot ? colors.text : colors.softText)
            let shortcut = Input.formatKeyShortcut(.Control, keys[i])
            let width    = Painter.measureString(shortcut, mono).width
            painter.drawString(rect.right() - PlaceInset - width, mono.opticalLineTop(rect.vertCenter()), shortcut, mono, colors.faintText)
        }

        painter.drawString(place.places.x + PlaceGlyph + PlaceTextGap, body.opticalLineTop(place.line), texts.home_Invite, body, colors.faintText)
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
    }

    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Show
        {
            .requestPreview()
        }

        evt.accepted = false
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .folders.claim(evt)
        {
            .finishPlaces()
            return
        }

        if not .preview.claim(evt)
        {
            evt.accepted = false
            return
        }

        .preview.wait()
        let index = .previewRow
        .previewRow = Swag.U64.Max
        if index < .rows.count and .rows[index].file == .preview.path and .preview.image.isValid()
        {
            let uploaded = .app().renderer.addImage(.preview.image)
            if uploaded.isValid()
            {
                if .rows[index].texture.isValid()
                {
                    .app().renderer.removeTexture(ref .rows[index].texture)
                }

                .rows[index].texture = uploaded
                .rows[index].framing = ThumbnailFraming.fromImage(ref .preview.image)
            }
        }

        .preview.image = {}
        .requestPreview()
        .invalidate()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .folders.task.cancel()
        .folders.wait()
        .folders.executor.close()
        .preview.task.cancel()
        .preview.wait()
        .previewExecutor.close()
        for ref row in .rows where row.texture.isValid()
        {
            .app().renderer.removeTexture(ref row.texture)
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let place   = .layout()
        painter.setAntialiased(true)

        if .isVacant()
        {
            .paintVacancy(painter, ref place)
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
        .paintDropHint(painter, ref place)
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
            let picture = .pictureAt(pos)
            let place   = .placeAt(pos)
            let action  = .actionAt(pos)
            if picture != .hovered or
               place != .hoveredPlace or
               action != .hoveredAction or
               not .pointerIn
            {
                .hovered       = picture
                .hoveredPlace  = place
                .hoveredAction = action
                .pointerIn     = true
                .layoutRemoveButton()
                .invalidate()
            }

            evt.accepted = false

        case .Leave:
            let picture = .pictureAt(pos)
            .hovered       = picture
            .hoveredPlace  = .placeAt(pos)
            .hoveredAction = .actionAt(pos)
            .pointerIn     = picture < .rows.count
            .layoutRemoveButton()
            .invalidate()

        case .Wheel:
            .scrollBy(-evt.delta.y * ScrollStep)

        case .Pressed where evt.button == .Left:
            .setFocus()
            switch .actionAt(pos)
            {
            case 0:
                .sendCommandEvent(ViewerCommands.Open)
                return

            case 1:
                .sendCommandEvent(ViewerCommands.Explore)
                return

            default:
                break
            }

            let place = .placeAt(pos)
            if place < .places.count
            {
                if .places[place].pinned and .placeRemoveRect(place).contains(pos)
                {
                    .window.unpinFolder(.places[place].folder)
                    return
                }

                .window.openExplorer(String.from(.places[place].folder))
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

// Draws a drive as the line glyphs draw their objects: a flat case with a light at its end.
private func paintDriveGlyph(painter: *Painter, box: Math.Rectangle, ink: Color)
{
    let unit  = box.width / 16
    let shell = Math.Rectangle{box.x + 1.5 * unit, box.y + 4.5 * unit, 13 * unit, 7 * unit}
    painter.drawRoundRect(shell, 1.5 * unit, 1.5 * unit, ink, 1.4 * unit)
    painter.fillCircle(shell.right() - 3 * unit, shell.vertCenter(), 0.9 * unit, ink)
}

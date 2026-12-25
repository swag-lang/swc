using Threading, Time

// Returns the localized wording used where a vector rating glyph cannot be painted.
func ratingLabel(rating: u8)->String
{
    switch rating
    {
    case 0:  return appStrings().act_NoRating
    case 1:  return appStrings().act_Rating1
    case 2:  return appStrings().act_Rating2
    case 3:  return appStrings().act_Rating3
    case 4:  return appStrings().act_Rating4
    default: return appStrings().act_Rating5
    }
}

// Writes `value` on two digits, as a day or a month is read in a date.
func twoDigits(value: u64)->String => value < 10 ? Format.toString("0%", value) : Format.toString("%", value)

// The loader and the ranking write them, and the interface reads them: 1 is true.
var g_UpdatingLib: Swag.AtomicValue!{u32}
var g_DirtyList:   Swag.AtomicValue!{u32} = {1}
const RatingGlyphSize = 12.0

// File metadata uses atlas marks, so a fixed-pitch font never needs a star or heart glyph.
func paintLibraryFacts(host: *Wnd, painter: *Painter, rect: Math.Rectangle, date: string, favorite: bool, rating: u8)
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
    where ends painter
{
    let font = host.theme().createDefaultFontFs(host.themeMetrics().fileTile_FactsFontSize)
    let ink  = host.themeColors().faintText
    let y    = font.opticalLineTop(rect.vertCenter())
    var x    = rect.x
    painter.drawString(x, y, date, font, ink)
    x += Painter.measureString(date, font).width
    let separator = " · "
    for kind in [ThemeIcons.Star, .StarFilled]
    {
        if kind == .Star and not favorite or kind == .StarFilled and not rating
        {
            continue
        }

        painter.drawString(x, y, separator, font, ink)
        x += Painter.measureString(separator, font).width
        let icon = host.theme().icon(kind, RatingGlyphSize)
        icon.paint(painter, x, Math.round(rect.vertCenter() - RatingGlyphSize * 0.5), ink)
        x += RatingGlyphSize
        if kind == .StarFilled
        {
            let score = Format.toString(" %", rating)
            painter.drawString(x, y, score, font, ink)
        }
    }
}

// The grid of the library: thumbnails with their name and a mono line of facts under them.
const LibraryCellGap = 32.0     // Air between two cells of a row.
const LibraryRowGap  = 12.0     // Air between two rows of cells.

// Room kept around the grid for the cell the shared file tile fills under the pointer or the
// choice (`fileTile_CellPadding`) and for the focus ring drawn around it.
const LibraryCellRing = 10.0

// Smallest useful first page when the window has not received its first layout yet.
const LibraryInitialVisibleItems = 32

// Items ranked by similarity without a worker: it takes a few milliseconds, and the page does not
// show another order first.
const SimilarInlineLimit = 256

// How often the visible set is rebuilt while the previews are still streaming in. Each
// loaded capture marks the list dirty, so without a cadence the rebuild runs on every
// frame of the load, and each rebuild is proportional to the whole library.
const ListRefreshDelay = 200

// How far beyond the viewport, in viewport heights, a decoded thumbnail is kept before its
// texture is released. Zero releases a thumbnail the pixel it leaves the view and decodes it
// again the pixel it comes back, which is what a scroll does continuously.
const TextureKeepBand = 0.5

// Bound preview work per paint. Ready thumbnails can upload together when uploads are cheap.
const ThumbnailUploadBudgetUs = 4_000

// Whether a library entry is a capture document or a plain image.
enum LibraryItemKind
{
    Capture
    Image
}

// The selection and the focus of the grid, by file, so they survive a rebuild of the
// visible set. The rebuild runs while previews stream in and looks up every cell, so the
// files are hashed: a whole selected library must not cost a scan of itself per cell.
struct LibrarySelection
{
    files:   HashSet!{String}
    focused: String
}

// One library entry: its file, what it holds once loaded, and where it sits in the grid.
struct LibraryItem
{
    fi:   File.FileInfo
    kind: LibraryItemKind
    #[Swag.Owns]
    capture:  maybe *Capture
    image:    Image
    width:    s32
    height:   s32
    haar:     ImageStatistics.HaarFeatures
    texture:  Texture
    rect:     Math.Rectangle
    visible:  bool
    filtered: bool
    loaded:   bool
    sortName: String     // The name a sort by name compares, taken once per sort.

    // The place of the item when the library is ordered by similarity, `U64.Max` until it has one.
    similarRank: u64 = Swag.U64.Max
}

impl LibraryItem
{
    mtd opDrop()
    {
        if .texture.isValid()
        {
            g_App.renderer.removeTexture(ref .texture)
        }

        Memory.delete(.capture)
    }

    // Returns the name the item is shown and sorted by: the name of its capture once loaded, its
    // file until then.
    mtd const name()->String => nameOf(.fi.fullName, .capture)

    // Returns the name of the item stored at `fullName` whose loaded capture is `capture`.
    func nameOf(fullName: string, capture: maybe *const Capture)->String
    {
        var result: #returntype
        if capture
        {
            result = capture.displayName()
        }

        if result.isEmpty()
        {
            result = Path.fileNameWithoutExtension(fullName) orelse ""
        }

        return result
    }
}

// The thumbnail grid of the library, filled by a background loader.
struct LibraryView
{
    using wnd: Wnd

    late
    {
        scrollWnd: *ScrollWnd
        libWnd:    *LibraryWnd
        mainWnd:   *MainWnd
    }

    allItems:      ArrayPtr!{LibraryItem}
    items:         Array!{*LibraryItem}
    priorityItems: Array!{*LibraryItem}
    mutexLoaded:   Swag.Mutex
    thread:        Thread
    hotItem:       u32 = Swag.U32.Max
    focusItem:     u32 = Swag.U32.Max
    selModel:      SelModel
    filterYear:    u64
    filterMonth:   u64
    filterDay:     u64
    rankThread:    Thread                   // Orders the library by similarity.
    rankDone:      Swag.AtomicFlag          // `rankThread` wrote `rankOrder` and no longer reads the items.
    rankItems:     Array!{*LibraryItem}     // The items being ranked, in the order they are compared.
    rankOrder:     Array!{u64}              // Their places in `rankItems`, by similarity.
    listRefresh:   Time.Stopwatch
    nameTimer:     maybe *Gui.Timer
    nameTick:      u64
    late imgSpin:  *Spinner
}

impl IWnd for LibraryView
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .scrollWnd != null
        {
            .publishScrollExtent()
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .nameTimer
        {
            .nameTick += 1
            .invalidate()
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        // The loader and the ranking borrow this view and its items, and can still post repaint
        // events. Join them before the window is unregistered or any of its storage is released.
        .stopLoading()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Leave
        {
            .hotItem = Swag.U32.Max
            .invalidate()
            return
        }

        if evt.kind == .Wheel
        {
            evt.accepted = false
        }

        var pos = .surfaceToLocal(evt.surfacePos)
        pos += .scrollWnd.scrollPosition()

        // Hit test
        var ht = Swag.U32.Max
        for it, idx in .items
        {
            if it.rect.contains(pos)
            {
                ht = cast(u32, idx)
                break
            }
        }

        if ht != .hotItem
        {
            .invalidate()
            .hotItem  = ht
            .nameTick = 0
        }

        let shiftPressed = evt.modifiers.has(.Shift)
        let ctrlPressed  = evt.modifiers.has(.Control)

        if evt.button == .Left
        {
            if evt.kind == .Released
            {
                .selectAt(.hotItem, shiftPressed, ctrlPressed)
                .setFocus()
            }
            else if evt.kind == .DoubleClick and .hotItem < .items.count and not .libWnd.trashMode
            {
                .setFocusItem(.hotItem)
                .libWnd.sendCommandEvent(ActionLibSel.Open)
            }
        }

        if evt.kind == .Pressed and evt.button == .Right and .hotItem < .items.count
        {
            .showItemMenu(evt.surfacePos)
        }
    }

    // Opens the context menu for the cell under the pointer, preserving a multiple selection
    // while directing file-specific commands at that cell.
    mtd showItemMenu(surfacePos: Math.Point)
    {
        if not .selModel.isSelected(.hotItem)
        {
            .setFocusItem(.hotItem)
        }
        else
        {
            .focusItem = .hotItem
            .invalidate()
        }

        let focused        = .items[.focusItem]
        let focusedCapture = focused.capture

        with let menu = MenuCtrl.createPopup(me)
        {
            if me.libWnd.trashMode
            {
                .addItem(ActionLibTrash.Restore)
                .addSeparator()
                .addItem(ActionLibTrash.DeleteForever)
            }
            else if focused.kind == .Image
            {
                .addItem(ActionLibSel.Open)
                .addSeparator()
                .addItem(ActionLibSel.RevealImage)
            }
            else
            {
                .addItem(ActionLibSel.Open)
                .addSeparator()
                .addItem(ActionFile.CopyImage)
                .addItem(ActionLibSel.Export)
                .addItem(ActionFile.RenameCapture)
                .addItem(ActionLibSel.EditTags)
                .addItem(ActionLibSel.Favorite)

                let metrics     = .themeMetrics()
                let ratingNames = [appStrings().act_NoRating,
                                   appStrings().act_Rating1,
                                   appStrings().act_Rating2,
                                   appStrings().act_Rating3,
                                   appStrings().act_Rating4,
                                   appStrings().act_Rating5]
                with let ratingChoices = StackLayoutCtrl.create(menu, .HorizontalCenter)
                {
                    .backgroundStyle = .Transparent
                    .spacing         = metrics.menuPopup_SpaceLines
                }

                for rating in 0 until ratingNames.count
                {
                    with let button = IconButton.create(ratingChoices,
                                                        .theme().icon(.Star, metrics.menuPopup_IconSize),
                                                        {0, 0, 0, metrics.menuPopup_ItemHeight - metrics.menuPopup_SpaceLines * 0.75},
                                                        flags: .Radio)
                    {
                        .preferredSize.x = 0
                        .padding         = metrics.btnIcon_Padding * 0.5
                        .setIconSize(metrics.menuPopup_IconSize, metrics.menuPopup_IconSize)
                        .setText(Format.toString("%", rating))
                        .setTextPosition(.Right)
                        .setForm(.RoundedRectangle)
                        .setCheckIndicator(.Frame)
                        .setChecked(focusedCapture and focusedCapture.rating == rating)
                        .toolTip = ratingNames[rating]
                    }

                    button.sigCheckedChanged += func|toolbar = ratingChoices, rating|(wnd)
                    {
                        let selected = assume cast(*IconButton, wnd)
                        for child in toolbar.children
                        {
                            if child is IconButton as other
                            {
                                other.setChecked(other == selected)
                            }
                        }

                        selected.postCommandEvent(RatingCommandIds[rating])
                    }
                }

                menu.addWidget(ratingChoices, fullWidth: true)

                .addSeparator()
                .addItem(ActionLibSel.Move)
                .addItem(ActionFile.DeleteCapture)
                .addSeparator()
                .addItem(ActionFile.CaptureFileLocation)
                .addItem(ActionFile.LinkedFileLocation)
                .addSeparator()
                .addItem(ActionFile.FileDetails)
            }
        }

        discard menu.doModal(surfacePos, autoDestroy: true)
    }

    // The library owns the item's facts and actions; Gui supplies the common file-tile rendering.
    mtd paintItem(painter: *Painter, it: *LibraryItem, index: u64, capture: maybe *Capture, itemLoaded: bool)->bool
    {
        let label          = LibraryItem.nameOf(it.fi.fullName, capture)
        let date           = it.fi.lastWriteTime
        let facts          = Format.toString("%/%", twoDigits(date.day), twoDigits(date.month))
        let favorite       = capture and capture.favorite
        let rating: u8     = capture and .libWnd.showRatingOverlay ? capture.rating : 0
        var size:   String = ""
        if capture
        {
            size = Format.toString("% × %", capture.width, capture.height)
        }
        else if itemLoaded and it.image.isValid()
        {
            size = Format.toString("% × %", it.image.width, it.image.height)
        }

        var content: FileTile.Content
        content.texture     = it.texture
        content.name        = label
        content.facts       = facts
        content.detail      = size
        content.badge       = it.kind == .Image ? appStrings().ui_ImageBadge : ""
        content.placeholder = ""
        if not content.texture.isValid()
        {
            // Reuse the chrome's icon atlas. A new atlas size would rasterize every glyph
            // on the first frame just to show a temporary placeholder.
            if itemLoaded and it.kind == .Image and not it.image.isValid()
            {
                content.icon = .theme().icon(.Warning)
            }
            else if itemLoaded and (not capture or capture.previewBytes.isEmpty())
            {
                content.icon = .mainWnd.icon(.Archive)
            }
            else
            {
                content.icon = .theme().icon(.HourGlass)
            }

            content.icon.sizeX, content.icon.sizeY = 32
        }

        var options: FileTile.Options
        options.fit          = .Contain
        options.hovered      = index == .hotItem
        options.selected     = .selModel.isSelected(cast(u32, index))
        options.focused      = index == .focusItem and .showsFocusRing()
        options.nameTick     = .nameTick
        options.factsPainter = func|dateText = facts.toString(), favorite, rating|(host, painter, rect)
        {
            paintLibraryFacts(host, painter, rect, dateText, favorite, rating)
        }

        let {w, h}   = .getPreviewSize()
        let rect     = Math.Rectangle{it.rect.x, it.rect.y, w, h}
        let sampling = painter.interpolationMode()
        painter.setInterpolationMode(.Linear)
        let animate = FileTile.paint(me, painter, rect, ref content, options)
        painter.setInterpolationMode(sampling)
        if capture
        {
            let infos = RecentInfos{linkedUpToDate: capture.linkedUpToDate, linked: capture.linkedImage, showLinked: .libWnd.showLinkOverlay, duration: capture.keptDuration()}
            RecentView.paintLinkBadge(me, painter, rect, infos, .themeMetrics().corner_Control)
            RecentView.paintDurationBadge(me, painter, rect, infos, .themeMetrics().corner_Control)
        }

        return animate
    }

    // Releases the thumbnail texture of `it`. SCC items retain their compressed PNG, not a decoded
    // image plus a texture for every file in the library, so only those can give it back.
    mtd releaseThumbnail(it: *LibraryItem, renderer: IRenderer)
    {
        .mutexLoaded.lock()
        let capture = it.capture
        .mutexLoaded.unlock()
        if capture and not capture.previewBytes.isEmpty()
        {
            renderer.removeTexture(ref it.texture)
        }
    }

    // Uploads the thumbnail of a visible capture and releases the transient pixels.
    private mtd uploadThumbnail(it: *LibraryItem, capture: *Capture, renderer: IRenderer)
    {
        if not capture.preview.isValid()
        {
            catch capture.materializePreview()
        }

        // A bad preview settles on the archive glyph without retrying its decoder every paint.
        if not capture.preview.isValid()
        {
            capture.previewBytes.clear()
            return
        }

        it.texture      = renderer.addImage(capture.preview)
        capture.preview = {}
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if not .isBusy()
        {
            .imgSpin.hide()
        }

        let painter = evt.paintContext.painter
        if g_DirtyList.load() != 0 and .takeListRefresh()
        {
            .filter()
            .libWnd.refreshAutomaticFilters()
        }

        // Publish the extent before painting a cell. A newly needed scrollbar narrows the
        // viewport; painting with the old width would put the last thumbnail under its bar.
        for attempt in 3
        {
            discard attempt
            let oldWidth = .position.width
            .publishScrollExtent()
            if .position.width == oldWidth
            {
                break
            }
        }

        let clientRect = .paddedClientRect()
        var x          = clientRect.x
        var y          = clientRect.y
        let {w, h}     = .getPreviewSize()
        let columns    = .numImagesPerLine()
        var column     = 0_u32

        // The viewport, and the band a thumbnail is kept decoded in. A library holds thousands
        // of captures where a viewport shows a dozen, so the loop below places every cell — the
        // scroll extent needs the whole grid — and paints only the cells the viewport shows.
        // Building the paths, the glyph runs and the vertex buffers of an off-screen cell costs
        // what an on-screen one costs; only the clip that discards them afterwards differs.
        let spos       = .scrollWnd.scrollPosition()
        let viewTop    = spos.y
        let viewBottom = spos.y + .position.height
        let keepTop    = viewTop - .position.height * TextureKeepBand
        let keepBottom = viewBottom + .position.height * TextureKeepBand

        var uploadsRemain = false
        var animateNames  = false
        var uploadUs: u64

        let cellHeight = h + FileTile.captionHeight(me)
        for it, i in .items
        {
            it.rect    = Math.Rectangle{x, y, w, cellHeight}
            it.visible = y + cellHeight >= viewTop and y <= viewBottom

            // Next cell. The grid advances whether or not this one is painted, so a culled cell
            // leaves the layout and the scroll extent exactly where they were.
            x      += w + LibraryCellGap
            column += 1
            if column == columns
            {
                column = 0
                x      = clientRect.x
                y      += cellHeight + LibraryRowGap
            }

            if not it.visible
            {
                // A thumbnail is released a band later than it leaves the view, because a scroll
                // that crosses the edge and comes back would otherwise decode the same PNG again
                // on the very next frame.
                if it.texture.isValid() and (it.rect.bottom() < keepTop or it.rect.y > keepBottom)
                {
                    .releaseThumbnail(it, evt.paintContext.renderer)
                }

                continue
            }

            // Retrieve the loaded capture if it exists
            .mutexLoaded.lock()
            let capture    = it.capture
            let itemLoaded = it.loaded
            .mutexLoaded.unlock()

            // The loader writes the image before it marks the item loaded, and never again after,
            // so a loaded item's image is read in place: a copy would duplicate its pixels on
            // every frame the cell is shown.
            let captureReady = capture and (capture.preview.isValid() or not capture.previewBytes.isEmpty())
            let imageReady   = it.kind == .Image and itemLoaded and it.image.isValid()
            if not it.texture.isValid() and (captureReady or imageReady)
            {
                // A test host paints every picture in one pass, whatever the machine takes to upload.
                if .app().isDeterministicStreaming() or uploadUs < ThumbnailUploadBudgetUs
                {
                    let uploadAt = Time.monotonicMicroseconds()
                    if capture
                    {
                        .uploadThumbnail(it, capture, evt.paintContext.renderer)
                    }
                    else
                    {
                        it.texture = evt.paintContext.renderer.addImage(it.image)
                    }

                    uploadUs += Time.monotonicMicroseconds() - uploadAt
                }
                else
                {
                    uploadsRemain = true
                }
            }

            if .paintItem(painter, it, i, capture, itemLoaded)
            {
                animateNames = true
            }
        }

        if animateNames
        {
            if not .nameTimer
            {
                .nameTimer = .addTimer(50_ms)
            }
        }
        else
        {
            .stopTimer(ref .nameTimer)
        }

        // An empty page says why, faint, where the first row would stand: nothing captured yet, or
        // nothing the filters and the search let through.
        if .items.count == 0 and g_UpdatingLib.load() == 0
        {
            let font = unwrap .theme().createDefaultFontFamily(.themeMetrics().defaultFontSize).regular
            let text = .allItems.count == 0 ? appStrings().ui_LibraryEmpty : appStrings().ui_LibraryNoMatch
            painter.drawString(clientRect.x, font.opticalLineTop(clientRect.y + .themeMetrics().fileTile_NameHeight), text, font, .themeColors().faintText)
        }

        // Cells this frame could not afford to upload. Ask for another paint; their hourglass is
        // the same one they carry while their capture is still loading.
        if uploadsRemain
        {
            .invalidate()
        }
    }
}

impl LibraryView
{
    mtd publishScrollExtent()
    {
        if .position.width <= 0
        {
            return
        }

        let columns = .numImagesPerLine()
        let {h}     = .getPreviewSize()
        let rows    = (.items.count + cast(u64, columns) - 1) / cast(u64, columns)
        let extent  = rows > 0 ? .paddedClientRect().y + cast(f32, rows) * (h + FileTile.captionHeight(me)) +
                      cast(f32, rows - 1) * LibraryRowGap + LibraryCellRing : 0
        .scrollWnd.setScrollSize(0, extent)
    }

    // Answers whether this frame rebuilds the visible set, and consumes the dirty mark when it
    // does.
    //
    // Every loaded capture marks the list dirty and asks for a repaint, and the spinner repaints
    // on its own besides, so a load of a large library asks for one full rebuild per frame. The
    // list converges just as well on a fixed cadence, and the last state is never missed: the
    // loader clears `g_UpdatingLib` before its final repaint, and that frame rebuilds at once.
    mtd takeListRefresh()->bool
    {
        if g_UpdatingLib.load() != 0 and
           .listRefresh.isRunning() and
           .listRefresh.elapsedMilliseconds() < ListRefreshDelay
        {
            return false
        }

        g_DirtyList.store(0)
        .listRefresh.restart()
        return true
    }

    // Whether a worker is still reading the previews or ordering them by similarity.
    mtd const isBusy()->bool => g_UpdatingLib.load() != 0 or .rankThread.isValid()

    // Joins the workers that read the items: the loader, and the ranking by similarity.
    mtd stopLoading()
        where ends .rankThread
        where ends .thread
    {
        .stopRanking()
        if not .thread.isValid()
        {
            return
        }

        .thread.safeForceEnd()
        .thread.wait()
    }

    // Starts the loading thread when an item is still not loaded, and shows the spinner while it
    // runs.
    mtd startLoading() fail
    {
        .markVisibleItems()
        .priorityItems.clear()
        for item in .items where item.visible and not item.loaded
        {
            .priorityItems.add(item)
        }

        // What an item looks like is known once loaded, and so is its place by similarity.
        var hasPending: bool
        for it in .allItems where not it!.loaded
        {
            hasPending     = true
            it.similarRank = Swag.U64.Max
        }

        if not hasPending
        {
            g_UpdatingLib.store(0)
            return
        }

        .stopRanking()
        g_UpdatingLib.store(1)
        .imgSpin.show()

        // Without its thread nothing loads, so the library stops announcing a load.
        defer #fail
        {
            g_UpdatingLib.store(0)
            .imgSpin.hide()
        }

        try .thread.init(func|view = me|(th: *const Thread) { view.loadFiles(th) })
        try .thread.start()
    }

    // Marks the first viewport before the worker orders its first batch. No paint is guaranteed
    // between fill() and startLoading(), so relying on onPaint() leaves every new item off-screen.
    private mtd markVisibleItems()
    {
        // LibraryWnd.fill() can start the loader before the first window layout. In that case
        // there is no viewport height to measure, so prioritize the first page in display order.
        if .position.height <= 0
        {
            for item, index in .items
            {
                item.visible = index < LibraryInitialVisibleItems
            }

            return
        }

        let clientRect = .paddedClientRect()
        let {h}        = .getPreviewSize()
        let columns    = .numImagesPerLine()
        let pitch      = h + FileTile.captionHeight(me) + LibraryRowGap
        let viewTop    = .scrollWnd.scrollPosition().y
        let viewBottom = viewTop + .position.height

        for item, index in .items
        {
            let row = index / cast(u64, columns)
            let y   = clientRect.y + cast(f32, row) * pitch
            item.visible = y + pitch - LibraryRowGap >= viewTop and y <= viewBottom
        }
    }

    // Opens `item` in the editor and leaves the library: an image as a new capture, a capture
    // from the front of the recent strip.
    mtd openItem(item: *LibraryItem)
        where ends any Capture
        where ends any Gui.Timer
        where ends any Surface
    {
        if item.kind == .Image
        {
            .mainWnd.loadExternalMedia(item.fi.fullName)
            return
        }

        .mutexLoaded.lock()
        let capture = item.capture
        .mutexLoaded.unlock()
        if not capture
        {
            return
        }

        catch capture.materializePreview()
        catch File.touch(item.fi.fullName)
        .mainWnd.recentWnd.addRecent(item.fi.fullName, capture.preview, front: true, linked: capture.linkedImage, duration: capture.keptDuration())
        if not capture.previewBytes.isEmpty()
        {
            capture.preview = {}
        }

        .mainWnd.recentWnd.setScrollPos(0, 0)
        let active = .mainWnd.editWnd.getCapture()
        if active and active.file == item.fi.fullName
        {
            .mainWnd.recentWnd.cancelRequestedSelection()
            .mainWnd.swapLibraryMode()
            .mainWnd.updateState()
        }
        else
        {
            .mainWnd.recentWnd.requestSelection(item.fi.fullName, false, {}, returnToEditor: true)
        }
    }

    // Returns how many cells a row of the grid holds: as many as the chosen preview size lets fit.
    mtd const numImagesPerLine()->u32
    {
        let nominal = .nominalPreviewHeight() * 4.0 / 3.0
        let room    = Math.max(.paddedClientRect().width + LibraryCellGap, 0)
        return Math.max(cast(u32, room / (nominal + LibraryCellGap)), 1)
    }

    // Returns the height of a preview at the size the reader chose, before the row widens it.
    mtd const nominalPreviewHeight()->f32
    {
        switch .libWnd.previewSize
        {
        case .Small:  return 128
        case .Medium: return 256
        default:      return 512
        }
    }

    // Returns the size of one grid cell. The cells of a row fill the width of the page, so the
    // last one ends on its edge, in line with the search and the chips above; every preview keeps
    // the 4:3 frame of a capture thumbnail.
    mtd const getPreviewSize()->{ w: f32, h: f32 }
    {
        let columns = cast(f32, .numImagesPerLine())
        let width   = .paddedClientRect().width
        let w       = Math.max(Math.floor((width - (columns - 1) * LibraryCellGap) / columns), 1)
        return {w: w, h: Math.round(w * 3.0 / 4.0)}
    }

    // Gives the library item of `capture` its new preview.
    mtd updateRecent(capture: *Capture)
        where me keeps capture
    {
        for it in .items
        {
            if capture.file == it.fi.fullName
            {
                if it.capture
                {
                    it.capture.previewBytes.clear()
                    it.capture.preview = capture.preview
                }

                if it.capture and it.texture.isValid()
                {
                    .app().renderer.removeTexture(ref it.texture)
                    it.texture = .app().renderer.addImage(capture.preview)
                }

                break
            }
        }
    }

    // Case-insensitive filter used by the library search box. Its words look in the file name, and
    // for a capture in its title, its linked image, where it was taken, and its tags, so the user can
    // find a capture by any of the names it is known under.
    mtd const matchSearch(it: *LibraryItem, capture: maybe *Capture, filter: *Text.NameFilter)->bool
    {
        let fileName = Path.fileName(it.fi.fullName) orelse ""
        if not capture
        {
            return filter.isMatch(fileName)
        }

        var names: Array!{string}
        names.add([fileName, capture.title.toString(), capture.linkedImage.toString(), capture.sourceApplication.toString(),
                   capture.sourceExecutable.toString(), capture.sourceWindowTitle.toString(), capture.sourceWindowClass.toString()])
        for ref tag in capture.tags
        {
            names.add(tag.toString())
        }

        return filter.isMatch(names.toSlice())
    }

    // Returns the files of the selected and focused cells.
    mtd rememberSelection()->LibrarySelection
    {
        var result: #returntype
        for item, i in .items
        {
            if .selModel.isSelected(cast(u32, i))
            {
                result.files.add(item.fi.fullName)
            }

            if i == .focusItem
            {
                result.focused = item.fi.fullName
            }
        }

        return result
    }

    // Selects and focuses again the cells showing the files of `selection`, wherever the
    // rebuild placed them.
    mtd restoreSelection(selection: LibrarySelection)
        where ends .selModel
    {
        .selModel.clear()
        .focusItem = Swag.U32.Max
        for item, i in .items
        {
            if selection.files.contains(item.fi.fullName)
            {
                .selModel.select(cast(u32, i))
            }

            if item.fi.fullName == selection.focused
            {
                .focusItem = cast(u32, i)
            }
        }

        if .focusItem == Swag.U32.Max
        {
            .focusItem = .firstSelected()
        }
    }

    // Drops the cells of `files`, which left the library. The selection and the focus stay on the
    // files they were on, wherever their cells move back to; when none of them is left, the focus
    // passes to the cell taking the place of the last one removed, so the keys go on from there.
    // The caller filters the grid again and resumes the loader.
    mtd removeFiles(files: [..] const String)
    {
        // The loader walks its own list of the items. Join it before one of them is deleted.
        .stopLoading()

        var removed: HashSet!{String}
        for file in files
        {
            removed.add(file)
        }

        let selection = .rememberSelection()
        var kept:      Array!{*LibraryItem}
        var removedAt: u64
        for item in .items
        {
            if removed.contains(item.fi.fullName)
            {
                removedAt = kept.count
            }
            else
            {
                kept.add(item)
            }
        }

        .items = #move kept
        for i in reversed(.allItems.count) where removed.contains(.allItems[i]!.fi.fullName)
        {
            .allItems.deleteAt(i)
        }

        .hotItem = Swag.U32.Max
        .restoreSelection(selection)
        if removed.contains(selection.focused) and .focusItem == Swag.U32.Max and not .items.isEmpty()
        {
            .focusItem = cast(u32, Math.min(removedAt, .items.count - 1))
        }
    }

    // Whether the date of `it` falls on the year, month, and day the sidebar picked; a zero picks
    // any.
    mtd matchesDate(it: *LibraryItem)->bool
    {
        let time = it.fi.lastWriteTime
        return (.filterYear == 0 or time.year == .filterYear) and
               (.filterMonth == 0 or time.month == .filterMonth) and
               (.filterDay == 0 or time.day == .filterDay)
    }

    // Whether the library shows `it`: its date, kind, linked image, favorite, rating, application,
    // tag, and text all pass the filters. `byDate` says whether the date filter applies.
    mtd accepts(it: *LibraryItem, capture: maybe *Capture, loaded: bool, filter: *Text.NameFilter, byDate: bool)->bool
    {
        let lib = .libWnd
        if byDate and not .matchesDate(it)
        {
            return false
        }

        switch lib.contentFilter
        {
        case .Captures, .Animations, .ScreenCaptures, .ImportedCaptures where it.kind != .Capture: return false
        case .Images where it.kind != .Image: return false
        default: break
        }

        // Nothing is known about an item until its preview loads. While a search or a filter on
        // what it holds is active, hide it (it re-appears once loaded if it matches) so results
        // are not padded with unloaded, possibly non-matching, captures.
        if not loaded
        {
            return filter.isEmpty() and
                   lib.contentFilter != .ScreenCaptures and
                   lib.contentFilter != .ImportedCaptures and
                   lib.contentFilter != .Animations and
                   not lib.filtersMetadata()
        }

        switch lib.contentFilter
        {
        case .ScreenCaptures where not capture or capture.sourceKind != .Screen: return false
        case .ImportedCaptures where not capture or (capture.sourceKind != .ImageFile and capture.sourceKind != .Clipboard): return false
        case .Animations where not capture or not capture.isTimed(): return false
        default: break
        }

        if it.kind == .Image
        {
            return not lib.filtersMetadata() and .matchSearch(it, null, filter)
        }

        if not capture
        {
            return false
        }

        let linked = not capture.linkedImage.isEmpty()
        if linked and not lib.showLinkedImage
        {
            return false
        }

        if not linked and not lib.showUnLinkedImage
        {
            return false
        }

        if linked and capture.linkedUpToDate and not lib.showUpToDateLinkedImage
        {
            return false
        }

        if linked and not capture.linkedUpToDate and not lib.showUnSavedLinkedImage
        {
            return false
        }

        if lib.favoritesOnly and not capture.favorite
        {
            return false
        }

        if capture.rating < lib.minimumRating
        {
            return false
        }

        if not lib.applicationFilter.isEmpty() and Utf8.compare(capture.sourceApplication.toSlice(), lib.applicationFilter, .Latin1NoCase) != 0
        {
            return false
        }

        if not lib.tagFilter.isEmpty() and not capture.hasTag(lib.tagFilter)
        {
            return false
        }

        return .matchSearch(it, capture, filter)
    }

    // Rebuilds the shown items from every item the filters accept, in the order the library is
    // sorted by, keeping the selection.
    mtd filter()
    {
        let selection = .rememberSelection()
        .items.clear()
        var filter = assume Text.NameFilter.create(.libWnd.searchText, wildcards: true)

        // Both folders are resolved once for the whole pass. They do not change while it runs,
        // and asking for them per item is a path build — and, for the default library, a shell
        // lookup — repeated as many times as the library holds captures.
        let dateFilterApplies = .libWnd.currentFolder() == Library.getFolder()

        for it in .allItems
        {
            let itn = unwrap it
            .mutexLoaded.lock()
            let capture    = itn.capture
            let itemLoaded = itn.loaded
            .mutexLoaded.unlock()

            itn.filtered = not .accepts(itn, capture, itemLoaded, ref filter, dateFilterApplies)
            if not itn.filtered
            {
                .items.add(itn)
            }
        }

        .orderItems()
        .restoreSelection(selection)
        .libWnd.updateEmptyState()
        .publishScrollExtent()
        .invalidate()
    }

    // Loads what the grid shows for one item: the capture and its preview, or the image, with the
    // features similarity sorting compares. Runs on the loading thread.
    mtd loadOne(it: *LibraryItem, keepPreview = false)
    {
        if it.kind == .Capture
        {
            var capture: maybe *Capture
            catch { capture = try Capture.load(it.fi.fullName, preview: true, deferPreviewDecode: true) }
            var haar: ImageStatistics.HaarFeatures
            var width, height: s32
            if capture
            {
                catch capture.materializePreview()
                if capture.preview.isValid()
                {
                    haar = ImageStatistics.quickExtractHaarFeatures(capture.preview, 32)
                    if not keepPreview and not capture.previewBytes.isEmpty()
                    {
                        capture.preview = {}
                    }
                }

                width  = capture.width
                height = capture.height
            }

            .mutexLoaded.lock()
            it.capture = capture
            it.haar    = haar
            it.width   = width
            it.height  = height
            it.loaded  = true
            .mutexLoaded.unlock()
        }
        else
        {
            var image = catch CaptureImages.load(it.fi.fullName) orelse {}
            var haar: ImageStatistics.HaarFeatures
            var width, height: s32
            if image.isValid()
            {
                width  = image.width
                height = image.height
                haar   = ImageStatistics.quickExtractHaarFeatures(image, 32)
                resizeLibraryPreview(ref image)
            }

            .mutexLoaded.lock()
            it.image  = image
            it.haar   = haar
            it.width  = width
            it.height = height
            it.loaded = true
            .mutexLoaded.unlock()
        }

        g_DirtyList.store(1)
    }

    // The loading thread serves the initial viewport in display order, then reads the rest of
    // the index. Only the UI changes the display order and visibility as previews arrive.
    mtd loadFiles(th: *const Thread)
    {
        for it in .priorityItems
        {
            if th.requestEnd.isRaised()
            {
                break
            }

            .loadOne(it, keepPreview: true)
            .postInvalidateEvent()
        }

        // The UI joins the loader before it changes the index or deletes an item.
        for entry, index in .allItems
        {
            if th.requestEnd.isRaised()
            {
                break
            }

            let it = unwrap entry
            if it.loaded
            {
                continue
            }

            .loadOne(it)
            if (index & 15) == 0
            {
                .postInvalidateEvent()
            }
        }

        // The last refresh rebuilds the list even when a refresh during the load already took
        // the last preview: a sort deferred until the end of the load runs there.
        g_UpdatingLib.store(0)
        g_DirtyList.store(1)
        .postInvalidateEvent()
    }

    // Orders the items so each one is followed by the most similar of those left, comparing their
    // preview features.
    //
    // Every item is compared with all those left, so the whole library is ranked once, and the
    // items a search or a filter shows follow those ranks. An item loaded or added since has no
    // rank, which is when the library is ranked again.
    //
    // A small library is ranked at once. The time grows with the square of the library, so a
    // larger one is ranked on a worker: the items keep the order they have until the refresh that
    // follows its end.
    mtd sortSimilar()
    {
        if .rankThread.isValid()
        {
            if not .rankDone.isRaised()
            {
                return
            }

            .rankThread.wait()
            .applyRanks()
        }

        var isRanked = true
        for it in .allItems where it!.similarRank == Swag.U64.Max
        {
            isRanked = false
            break
        }

        if not isRanked
        {
            // The shown items come first in their order, so a capture with nothing to compare
            // stays where the previous order put it.
            .rankItems = .items
            .rankItems.reserve(.allItems.count)
            for it in .allItems where it!.filtered
            {
                .rankItems.add(it)
            }

            if .rankItems.count > SimilarInlineLimit and (catch .startRanking() orelse false)
            {
                return
            }

            .computeRanks(null)
            .applyRanks()
        }

        .items.sort(func(a, b) => a.similarRank <=> b.similarRank)
    }

    // Starts ranking `rankItems` on a worker, and returns true once it runs.
    private mtd startRanking()->bool fail
    {
        .rankDone.reset()
        try .rankThread.init(func|view = me|(th: *const Thread)
        {
            view.computeRanks(th)
            view.rankDone.raise()
            g_DirtyList.store(1)
            view.postInvalidateEvent()
        })

        try .rankThread.start()
        .imgSpin.show()
        return true
    }

    // Drops the ranking under way. The items it was ranking keep no rank.
    mtd stopRanking()
        where ends .rankThread
    {
        if not .rankThread.isValid()
        {
            return
        }

        .rankThread.safeForceEnd()
        .rankThread.wait()
        .rankItems.clear()
        .rankOrder.clear()
    }

    // Finds the order of `rankItems` by similarity. Runs on the ranking thread when there is one:
    // the loader is over, and the UI joins the thread before it deletes an item.
    private mtd computeRanks(thread: maybe *const Thread)
    {
        var features: Array!{*const ImageStatistics.HaarFeatures}
        features.reserve(.rankItems.count)
        for it in .rankItems
        {
            features.add(ref it.haar)
        }

        .rankOrder = orderBySimilarity(features.toSlice(), thread)
    }

    // Gives the ranked items their place in the order of similarity.
    private mtd applyRanks()
    {
        for place, rank in .rankOrder
        {
            .rankItems[place].similarRank = rank
        }

        .rankItems.clear()
        .rankOrder.clear()
    }

    // Sorts the items by the criterion the library window selected.
    mtd sortFiles()
    {
        // Only the active criterion is read. A comparator runs O(n log n) times per re-sort and
        // the list re-sorts while the previews stream in, so materializing every criterion — two
        // file names, two applications, two window titles — on each comparison was most of the
        // cost of a re-sort, whichever criterion was actually selected. A name is built from the
        // capture, so it is built once per item rather than twice per comparison.
        if .libWnd.sortMethod == .Name
        {
            for it in .items
            {
                it.sortName = it.name()
            }
        }

        // While the index is still loading, using the capture date for just the files
        // already read can move their thumbnails out of view and put placeholders back.
        // The final refresh sorts the complete grid by capture date.
        let useCaptureDate = g_UpdatingLib.load() == 0
        .items.sort(func|libWnd = me.libWnd, useCaptureDate|(a, b)
        {
            var value: s32

            let captureA = a.capture
            let captureB = b.capture

            switch libWnd.sortMethod
            {
            case .Recent:
                let capturedA = useCaptureDate and captureA and captureA.capturedAt.isValid() ? captureA.capturedAt : a.fi.lastWriteTime
                let capturedB = useCaptureDate and captureB and captureB.capturedAt.isValid() ? captureB.capturedAt : b.fi.lastWriteTime
                value = capturedB <=> capturedA

            case .Modified:
                value = b.fi.lastWriteTime <=> a.fi.lastWriteTime

            case .Name:
                value = Text.compareNames(a.sortName.toSlice(), b.sortName.toSlice())

            case .Application:
                let applicationA: [..] const u8 = captureA ? captureA.sourceApplication.toSlice() : ""
                let applicationB: [..] const u8 = captureB ? captureB.sourceApplication.toSlice() : ""
                value = Text.compareNames(applicationA, applicationB)

            case .WindowTitle:
                let windowA: [..] const u8 = captureA ? captureA.sourceWindowTitle.toSlice() : ""
                let windowB: [..] const u8 = captureB ? captureB.sourceWindowTitle.toSlice() : ""
                value = Text.compareNames(windowA, windowB)

            case .Dimensions:
                value = cast(u64, b.width) * cast(u64, b.height) <=> cast(u64, a.width) * cast(u64, a.height)

            case .FileSize:
                value = b.fi.size <=> a.fi.size

            case .Similar:
                break
            }

            if not value
            {
                value = Text.compareNames(a.fi.fullName.toSlice(), b.fi.fullName.toSlice())
            }

            if libWnd.invertSort
            {
                return -value
            }

            return value
        })
    }

    // Sorts the shown items by the selected criterion, keeping the selection.
    mtd sort()
        where ends .rankThread
        where ends .selModel
    {
        let selection = .rememberSelection()
        .orderItems()
        .restoreSelection(selection)
        .invalidate()
    }

    // Puts the shown items in the order of the selected criterion. The selection counts cells, so
    // the caller remembers it before and restores it after.
    //
    // Similarity compares every remaining item with the last one placed, and needs the previews
    // the loader is still decoding: while it runs, that quadratic pass would be repeated at each
    // refresh of the list, holding the lock the loader needs, for an order the next preview
    // changes. The refresh that follows the last preview sorts once.
    private mtd orderItems()
    {
        if .libWnd.sortMethod != .Similar
        {
            .stopRanking()
        }

        if .items.isEmpty()
        {
            return
        }

        if .libWnd.sortMethod == .Similar and g_UpdatingLib.load() != 0
        {
            return
        }

        .mutexLoaded.lock()
        defer .mutexLoaded.unlock()

        if .libWnd.sortMethod == .Similar
        {
            .sortSimilar()
        }
        else
        {
            .sortFiles()
        }
    }

    // Lists the items of the folder the page shows, applies the filters, and starts loading
    // their previews.
    mtd fill() fail
        where ends .allItems
    {
        .stopLoading()

        // Items come from the folder the page currently shows. The Swag Capture home
        // folder uses the in-memory index (so the date sidebar and delete handlers stay in
        // sync, honouring the date filter); any other folder (the recycle bin included) is
        // listed straight from disk.
        var result: Array!{File.FileInfo}
        let cf = .libWnd.currentFolder()
        if Library.getFolder() == cf
        {
            result = g_Library.files
        }
        else
        {
            result = catch Library.enumerateSupportedFiles(cf) orelse {}
        }

        // `items` only borrows pointers owned by `allItems`. Drop those borrows before their
        // owners so filter() never snapshots selection state through destroyed LibraryItems.
        .items.clear()
        .hotItem = Swag.U32.Max
        .clearSelection()
        .allItems.clear()
        .allItems.reserve(result.count)
        for fi in result
        {
            with let ptr = .allItems.addNew()
            {
                .fi   = fi
                .kind = Capture.isFileName(fi.fullName) ? .Capture : .Image
            }
        }

        .filter()

        // The previews are read on a worker thread.
        try .startLoading()

        .invalidate()
    }

    // Keeps the focused cell in the selection, including when a Ctrl-click removes it.
    mtd selectAt(index: u32, extend: bool, toggle: bool)
        where ends .selModel
    {
        if index >= .items.count
        {
            if not extend and not toggle
            {
                .clearSelection()
            }

            return
        }

        if extend and .focusItem < .items.count
        {
            .selModel.selectRange(index, .focusItem)
        }
        else if toggle and .selModel.isSelected(index)
        {
            .selModel.unselect(index)
            if .focusItem == index
            {
                .focusItem = .firstSelected()
            }

            .invalidate()
            return
        }
        else
        {
            if not toggle
            {
                .selModel.clear()
            }

            .selModel.select(index)
        }

        .focusItem = index
        .invalidate()
    }

    private mtd const firstSelected()->u32
    {
        for index in .items.count where .selModel.isSelected(cast(u32, index))
        {
            return cast(u32, index)
        }

        return Swag.U32.Max
    }

    mtd clearSelection()
    {
        .focusItem = Swag.U32.Max
        .selModel.clear()
        .invalidate()
    }

    mtd setFocusItem(focus: u32)
        where ends .selModel
    {
        .selModel.clear()
        .focusItem = focus
        .selModel.select(.focusItem)
        .invalidate()
    }

    // Scrolls the least that shows the whole focused cell and its ring. A key walking past an edge
    // of the view moves the grid by the row it entered, and a cell the edge cuts comes into view.
    mtd scrollToFocus()
    {
        if .focusItem >= .items.count
        {
            return
        }

        let rect   = .items[.focusItem].rect
        let pos    = .scrollWnd.scrollPosition()
        let top    = rect.y - LibraryCellRing
        let bottom = rect.bottom() + LibraryCellRing
        if top < pos.y
        {
            .scrollWnd.setScrollPos(pos.x, top)
        }
        else if bottom > pos.y + .position.height
        {
            .scrollWnd.setScrollPos(pos.x, bottom - .position.height)
        }
    }
}

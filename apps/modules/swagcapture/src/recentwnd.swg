using Core, Gui, Pixel

const MaxRecent = 15
const RecentSpinnerDelay: Time.Duration = 200_ms

// Air between two thumbnails, and around the strip. It holds the cell the shared file tile
// fills around the picture under the pointer or the choice (`fileTile_CellPadding` on each side).
const RecentPadding = 12.0

// The linked-image badge, at the inline-badge size of the application chart.
const LinkBadgeSize  = 16.0
const LinkBadgeGlyph = 12.0

// Side of the cross closing the recent strip.
const RecentCloseSize = 18.0

// The panel holding the recent strip. A cross in its top right margin closes it, and shows only
// while the pointer is over the panel.
struct RecentBar
{
    using wnd:   Wnd
    late main:        *MainWnd
    closeButton:      maybe *IconButton     // Missing while the panel is first sized.
}

impl RecentBar
{
    func create(main: *MainWnd, height: f32)->*RecentBar
    {
        with let bar = Wnd.create!{RecentBar}(main, {0, 0, 0, height})
        {
            .main = main
            // The thumbnails take the pointer: the panel watches theirs as well as its own.
            .hookOnChildEvent = func(wnd, evt)->bool
            {
                if evt is MouseEvent as mouse
                {
                    (assume cast(*RecentBar, wnd)).revealClose(mouse)
                }

                return false
            }
        }

        return bar
    }

    // Adds the cross. Call it after the strip is in place, so the cross stands above it.
    mtd createCloseButton()
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends .children
    {
        let icon = .theme().icon(.WndClose, .themeMetrics().embInfo_CloseGlyph)
        with .closeButton = IconButton.create(me, icon, {0, 0, RecentCloseSize, RecentCloseSize}, flags: .Flat)
        {
            .focusPolicy = .None
            .hide()
            .sigPressed += func|bar = me|(_)
            {
                bar.closeButton?.hide()
                bar.main.postCommandEvent(ActionView.Recent)
            }
        }
    }

    // Shows the cross while the pointer is over the panel.
    private mtd revealClose(evt: *MouseEvent)
    {
        let close = .closeButton orelse return
        if evt.kind != .Enter and evt.kind != .Leave and evt.kind != .Move
        {
            return
        }

        let inside = .surfaceRect().contains(evt.surfacePos)
        if inside == close.isLocallyVisible()
        {
            return
        }

        if inside
        {
            // Read here, so a change of language or of palette needs no rebuild.
            close.setToolTip(appStrings().tip_HideRecent, Input.formatKeyShortcut(.CtrlShift, .H))
            close.setIconColor(.themeColors().faintText)
        }

        close.show(inside)
    }
}

private impl IWnd for RecentBar
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        let close  = .closeButton orelse return
        let margin = .themeMetrics().panel_GutterSize
        close.setPosition({.position.width - margin - RecentCloseSize, Math.max((margin - RecentCloseSize) * 0.5, 0),
                                  RecentCloseSize, RecentCloseSize})
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        .revealClose(evt)
        evt.accepted = false
    }
}

// One thumbnail of the recent strip: the capture file, its linked image, and its preview.
struct RecentItem
{
    file:           String
    linked:         String
    linkedUpToDate: bool
    duration:       u64     // Length of an animation, in microseconds; zero for a picture.
    preview:        Texture
    ownerApp:       maybe *Application
    rect:           Math.Rectangle
    zoom:           f32
}

impl RecentItem
{
    mtd opDrop()
    {
        if .ownerApp
        {
            .ownerApp.renderer.removeTexture(ref .preview)
        }
    }
}

// The state a capture thumbnail is painted in, for the paint of one frame: it borrows the path of
// the linked image instead of copying it for every thumbnail of every frame.
struct RecentInfos
{
    hot:            bool
    selected:       bool
    linkedUpToDate: bool
    linked:         string = ""
    showLinked:     bool   = true
    duration:       u64     // Length of an animation, in microseconds; zero for a picture.
}

// The thumbnails of the recent strip, which open and select captures.
struct RecentView
{
    using wnd: Wnd

    late main:           *MainWnd
    late recentWnd:      *RecentWnd
    late loadingSpinner: *Spinner
    items:               ArrayPtr!{RecentItem}
    selected:            u64 = Swag.U64.Max
    hotItem:             u64 = Swag.U64.Max
}

impl RecentView
{
    mtd showContextMenu(pos: Math.Point)
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        with let menu = MenuCtrl.createPopup(me)
        {
            .addItem(ActionFile.UpdateLinkedImage)
            .addSeparator()
            .addItem(ActionFile.DupCapture)
            .addItem(ActionFile.RenameCapture)
            .addItem(ActionFile.DeleteCapture)
            .addSeparator()
            .addItem(ActionCopyPaste.CopyAsImage)
            .addSeparator()
            .addItem(ActionFile.CaptureFileLocation)
            .addItem(ActionFile.LinkedFileLocation)
            .addSeparator()
            .addItem(ActionFile.FileDetails)
        }

        discard menu.doModal(pos, autoDestroy: true)
    }

    // Opens `capture`, loaded for item `idx`, in the editor at the zoom the item last had.
    // The outgoing capture has already been snapshotted by the recent window.
    private mtd selectLoaded(idx: u64, capture: *Capture)->maybe *Capture
    {
        if idx >= .items.count
        {
            Memory.delete(capture)
            return null
        }

        let view = .main.editWnd.editView

        // Save current zoom
        if .selected < .items.count
        {
            let sel = unwrap .items[.selected]
            sel.zoom = view.zoom
        }

        // Only commit the selection once the capture has actually loaded,
        // otherwise .selected would point at an item never shown in the view.
        .selected = idx
        let outgoing = view.replaceCapture(capture)
        let item     = unwrap .items[idx]
        if item.zoom == 0
        {
            view.zoomToFit(false)
        }
        else
        {
            view.setZoom(item.zoom)
        }

        view.main.freezeSelection(false)
        .invalidate()
        return outgoing
    }

    // A pointer or lens selection keeps the current editor responsive while the next capture
    // decodes. The popup is shown only after the clicked capture becomes the active one.
    mtd requestSelect(idx: u64, contextMenu = false, pos: Math.Point = {})
    {
        if idx >= .items.count
        {
            return
        }

        if .selected == idx
        {
            .recentWnd.cancelRequestedSelection()
            if contextMenu
            {
                .showContextMenu(pos)
            }

            return
        }

        let item = unwrap .items[idx]
        .recentWnd.requestSelection(item.file, contextMenu, pos)
    }

    // Marks a capture linked to an image file, inside the leading top corner of its picture `rect`:
    // a chip on the floating ground, which reads over any picture, with a soft link while the
    // image matches the capture and a caution link once the capture changed since the image was
    // written. Caution is a state, not the accent: the yellow of the window stays the primary
    // action's.
    func paintLinkBadge(parent: *Wnd, painter: *Painter, rect: Math.Rectangle, infos: RecentInfos, corner: f32)
        where ends painter
    {
        if not infos.showLinked or infos.linked.count == 0
        {
            return
        }

        let colors = parent.themeColors()
        let gap    = parent.themeMetrics().fileTile_NameGap
        if rect.width < LinkBadgeSize + 2 * gap or rect.height < LinkBadgeSize + 2 * gap
        {
            return
        }

        let chip = Math.Rectangle{rect.x + gap, rect.y + gap, LinkBadgeSize, LinkBadgeSize}
        let ink  = infos.linkedUpToDate ? colors.softText : colors.caution
        painter.fillRoundRect(chip, corner, corner, colors.surface)

        var icon = parent.theme().icon(.Link)
        icon.sizeX, icon.sizeY = LinkBadgeGlyph
        let inset = (LinkBadgeSize - LinkBadgeGlyph) * 0.5
        icon.paint(painter, chip.x + inset, chip.y + inset, ink)
    }

    // Marks an animation inside the trailing bottom corner of its picture `rect`: a chip on the
    // floating ground, which reads over any picture, with a play glyph and the length in the
    // fixed-width family.
    func paintDurationBadge(parent: *Wnd, painter: *Painter, rect: Math.Rectangle, infos: RecentInfos, corner: f32)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        if not infos.duration
        {
            return
        }

        let colors  = parent.themeColors()
        let metrics = parent.themeMetrics()
        let gap     = metrics.fileTile_NameGap
        let font    = parent.theme().createDefaultFontFs(metrics.defaultFontSize - 2)
        let text    = Capture.clockText(infos.duration)
        let width   = LinkBadgeSize + Painter.measureString(text, font).width + gap
        if rect.width < width + 2 * gap or rect.height < LinkBadgeSize + 2 * gap
        {
            return
        }

        let chip = Math.Rectangle{rect.right() - gap - width, rect.bottom() - gap - LinkBadgeSize, width, LinkBadgeSize}
        painter.fillRoundRect(chip, corner, corner, colors.surface)

        var icon = parent.theme().icon(.Play)
        icon.sizeX, icon.sizeY = LinkBadgeGlyph
        let inset = (LinkBadgeSize - LinkBadgeGlyph) * 0.5
        icon.paint(painter, chip.x + inset, chip.y + inset, colors.softText)
        painter.drawString(chip.x + LinkBadgeSize, font.opticalLineTop(chip.vertCenter()), text, font, colors.text)
    }

    // Paints one capture of the recent strip in the cell `rect`.
    //
    // It is a file tile without a caption, as the library and the lens draw their captures: the
    // cell shows the whole picture. The pointer lifts the cell around it, and the capture being
    // edited is chosen as a cell washed and lined in Arc.
    func paintRecent(parent: *Wnd, painter: *Painter, texture: Texture, rect: Math.Rectangle, infos: RecentInfos)
    {
        var content: Gui.FileTile.Content
        content.texture = texture
        content.icon    = parent.theme().icon(.FileImage, parent.themeMetrics().menuPopup_IconSize)
        var options: Gui.FileTile.Options
        options.fit         = .Contain
        options.hovered     = infos.hot
        options.selected    = infos.selected
        options.showCaption = false
        let sampling = painter.interpolationMode()
        painter.setInterpolationMode(.Linear)
        Gui.FileTile.paint(parent, painter, rect, ref content, options)
        painter.setInterpolationMode(sampling)

        paintLinkBadge(parent, painter, rect, infos, parent.themeMetrics().corner_Chip)
        paintDurationBadge(parent, painter, rect, infos, parent.themeMetrics().corner_Chip)
    }
}

impl IWnd for RecentView
{
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Wheel
        {
            evt.accepted = false
        }

        var pos = .surfaceToLocal(evt.surfacePos)
        pos += .recentWnd.scrollPosition()

        // Hit test
        var ht = Swag.U64.Max
        for i, idx in .items
        {
            if i!.rect.contains(pos)
            {
                ht = idx
                break
            }
        }

        if ht != .hotItem
        {
            .invalidate()
            .hotItem = ht
        }

        if evt.kind == .Pressed and .hotItem != Swag.U64.Max
        {
            if evt.button == .Left
            {
                .sendCommand!{RecentFileOptions}(ActionFile.OpenRecent, {path: .items[.hotItem]!.file})
            }
            else if evt.button == .Right
            {
                .requestSelect(.hotItem, contextMenu: true, pos: evt.surfacePos)
            }
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter    = evt.paintContext.painter
        let clientRect = .paddedClientRect()
        let requested  = .recentWnd.selectionSpinnerTimer ? "" : .recentWnd.requestedFile.toString()

        var x       = clientRect.x
        var loading = false
        for item, idx in .items
        {
            let it = unwrap item
            let w  = clientRect.height * 4.0 / 3

            let rect = Math.Rectangle{x, clientRect.y, w, clientRect.height}
            it.rect = rect

            with var infos: RecentInfos
            {
                .hot            = idx == me.hotItem
                .selected       = idx == me.selected
                .linkedUpToDate = it.linkedUpToDate
                .linked         = it.linked
                .duration       = it.duration
            }

            RecentView.paintRecent(me, painter, it.preview, rect, infos)
            if requested.count != 0 and it.file == requested
            {
                let size = Math.min(.themeMetrics().spinner_Size, rect.height)
                .loadingSpinner.setPosition(rect.horzCenter() - size * 0.5,
                                            rect.vertCenter() - size * 0.5,
                                            size,
                                            size,
                                            computeLayout: false)
                loading = true
            }

            x = rect.right() + RecentPadding
        }

        if not loading
        {
            .loadingSpinner.hide()
        }
        else if not .loadingSpinner.isLocallyVisible()
        {
            let duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
            discard .app().animator.fadeIn(.loadingSpinner, duration)
        }

        .recentWnd.setScrollSize(x, 0)
    }
}

// The scrolling recent strip, which loads its thumbnails a few at a time.
struct RecentWnd
{
    using scrollWnd:       ScrollWnd
    late main:             *MainWnd
    late recentView:       *RecentView
    timer:                 maybe *Gui.Timer
    loadTimer:             maybe *Gui.Timer
    selectionTimer:        maybe *Gui.Timer
    selectionSpinnerTimer: maybe *Gui.Timer
    loadJob:               maybe *CaptureLoadJob
    captureCache:          RecentCaptureCache
    readyCapture:          maybe *Capture
    readyFile:             String
    readyRevision:         File.FileInfo
    activeCapture:         maybe *Capture
    activeRevision:        File.FileInfo
    requestedFile:         String
    requestedMenu:         bool
    requestedMenuPos:      Math.Point
    returnToEditor:        bool
    startupSelection:      String
    initialSelectionTried: bool
    pendingRecentFiles:    Array!{String}
    pendingRecentIndex:    u64
    loadDone:              bool
    prepareLoadRecent:     bool
}

impl IWnd for RecentWnd
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .timer)
        .stopTimer(ref .loadTimer)
        .stopTimer(ref .selectionTimer)
        .stopTimer(ref .selectionSpinnerTimer)
        if .readyCapture
        {
            Memory.delete(.readyCapture)
        }

        if .loadJob
        {
            let job = .loadJob
            .loadJob = null
            job.task.cancel()
            job.task.wait()
            if job.capture
            {
                Memory.delete(job.capture)
            }

            Memory.delete(job)
        }

        // The automatic save owns no window: land it before the strip that schedules
        // and collects it goes away.
        discard g_CaptureSaves.flush()
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .selectionSpinnerTimer
        {
            .stopTimer(ref .selectionSpinnerTimer)
            .recentView.invalidate()
            return
        }

        if evt.timer == .selectionTimer
        {
            .stopTimer(ref .selectionTimer)
            .startRequestedSelection()
            return
        }

        // The scroll window has its own timer, which lets the bar fade once the strip is still.
        if evt.timer != .loadTimer and evt.timer != .timer
        {
            .scrollWnd.IWnd.onTimerEvent(evt)
            return
        }

        if evt.timer == .loadTimer
        {
            .stopTimer(ref .loadTimer)
            if .prepareLoadRecent
            {
                .prepareLoadRecent = false
                .loadRecent()
            }
            else
            {
                .loadNextRecent()
            }

            return
        }

        // The one-second timer drives the deferred save, which lands in the background.
        // Keep the timer alive while a save is still writing, then surface its outcome
        // before scheduling the next one.
        let failedSave = g_CaptureSaves.collect()
        if not failedSave.isEmpty()
        {
            MessageDlg.error(unwrap .main.surface, Format.toString(appStrings().msg_FailedSaveCapture, failedSave))
        }

        if g_CaptureSaves.busy()
        {
            return
        }

        let capture = .main.editWnd.getCapture()
        if capture and capture.changed
        {
            // The one-second arm can predate a drag; rebuilding the preview now
            // would freeze the gesture mid-move, so just try again on the next tick.
            if capture.interactiveMove or capture.mouseMode != .None
            {
                return
            }

            if .saveEdited(capture)
            {
                return
            }
        }

        .stopTimer(ref .timer)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        let job = .loadJob
        if not job or evt.task != ref job.task
        {
            evt.accepted = false
            return
        }

        .loadJob = null
        let loaded   = job.capture
        let failure  = #move job.error
        let file     = job.file
        let revision = job.revision
        Memory.delete(job)

        // A later click, a deletion, or an immediate programmatic selection supersedes this
        // result. The worker never touches the current editor or its selection.
        if .requestedFile != file
        {
            if loaded
            {
                Memory.delete(loaded)
            }

            .startRequestedSelection()
            return
        }

        if loaded
        {
            .readyCapture  = loaded
            .readyFile     = file
            .readyRevision = revision
            .finishRequestedSelection()
            return
        }

        if .returnToEditor and .main.libraryMode and g_UpdatingLib.load() == 0
        {
            .main.libWnd.view.imgSpin.hide()
        }

        .clearRequestedFile()
        .requestedMenu  = false
        .returnToEditor = false
        .invalidate()
        if .startupSelection == file
        {
            .startupSelection.clear()
            .initialSelectionTried = false
            var afterFailed = false
            for it in .recentView.items
            {
                if afterFailed
                {
                    .requestSelection(it!.file, false, {}, startup: true)
                    return
                }

                if it!.file == file
                {
                    afterFailed = true
                }
            }

            return
        }

        MessageDlg.error(unwrap .main.surface, Format.toString(appStrings().msg_FailedLoadFile, file), failure)
    }
}

impl RecentWnd
{
    // Refreshes the thumbnail of the edited `capture`, the selected item of the strip, and
    // schedules its save. Returns false when the strip does not show it.
    mtd saveEdited(capture: *Capture)->bool
    {
        // The 1s save timer isn't cancelled when the selection is cleared
        // (e.g. onDeleteFile sets .selected to the Max sentinel), so only save
        // into a valid recent item to avoid indexing out of range.
        if .recentView.selected >= .recentView.items.count
        {
            return false
        }

        capture.computePreview()
        let item = unwrap .recentView.items[.recentView.selected]
        if item.ownerApp
        {
            item.ownerApp.renderer.removeTexture(ref item.preview)
        }

        item.ownerApp = .app()
        item.preview  = .app().renderer.addImage(capture.preview)
        .invalidate()

        .main.libWnd.view.updateRecent(capture)

        // The snapshot happens now; a worker produces the file and
        // atomically replaces it, and the next tick collects the outcome.
        catch capture.scheduleSave()
        {
            MessageDlg.error(unwrap .main.surface, Format.toString(appStrings().msg_FailedSaveCapture, capture.file))
        }

        return true
    }

    private mtd clearRequestedFile()
    {
        .stopTimer(ref .selectionSpinnerTimer)
        .requestedFile.clear()
    }

    private mtd discardReadyCapture()
    {
        if .readyCapture
        {
            Memory.delete(.readyCapture)
        }

        .readyCapture = null
        .readyFile.clear()
        .readyRevision = {}
    }

    mtd cancelRequestedSelection()
        where ends any Application
        where ends any Capture
    {
        .loadJob?.task.cancel()
        .discardReadyCapture()
        if .returnToEditor and .main.libraryMode and g_UpdatingLib.load() == 0
        {
            .main.libWnd.view.imgSpin.hide()
        }

        if not .startupSelection.isEmpty()
        {
            .initialSelectionTried = false
        }

        .startupSelection.clear()
        .clearRequestedFile()
        .requestedMenu  = false
        .returnToEditor = false
        .stopTimer(ref .selectionTimer)
        .invalidate()
    }

    mtd requestSelection(file: string, contextMenu: bool, pos: Math.Point, startup = false, returnToEditor = false)
    {
        // Let short opens finish before announcing a wait. Another click on the same
        // capture leaves its timer and visible indicator in place.
        if .requestedFile != file
        {
            .stopTimer(ref .selectionSpinnerTimer)
            if file.count != 0
            {
                .selectionSpinnerTimer = .addTimer(RecentSpinnerDelay)
            }
        }

        if .loadJob and .loadJob.file != file
        {
            .loadJob.task.cancel()
        }

        if .readyCapture and .readyFile != file
        {
            .discardReadyCapture()
        }

        .initialSelectionTried = true
        .startupSelection      = startup ? file : ""
        .requestedFile         = file
        .requestedMenu         = contextMenu
        .requestedMenuPos      = pos
        .returnToEditor        = returnToEditor
        if returnToEditor and .main.libraryMode
        {
            .main.libWnd.view.imgSpin.show()
        }

        .invalidate()
        .startRequestedSelection()
    }

    private mtd startRequestedSelection()
    {
        if .requestedFile.isEmpty()
        {
            return
        }

        if .readyCapture
        {
            .finishRequestedSelection()
            return
        }

        if .loadJob
        {
            return
        }

        let file  = String.from(.requestedFile)
        var found = false
        for it in .recentView.items where it!.file == file
        {
            found = true
            break
        }

        if not found
        {
            .cancelRequestedSelection()
            return
        }

        // Reading a file while its automatic save replaces it can return stale content.
        // Poll that one writer instead of joining it on the interface thread.
        if g_CaptureSaves.writing(file)
        {
            if g_CaptureSaves.busy()
            {
                if not .selectionTimer
                {
                    .selectionTimer = .addTimer(16_ms)
                }

                return
            }

            .main.flushCaptureSave(file)
            if .requestedFile != file
            {
                .startRequestedSelection()
                return
            }
        }

        let cached = .captureCache.take(file, ref .readyRevision)
        if cached
        {
            .readyCapture = cached
            .readyFile    = file
            .finishRequestedSelection()
            return
        }

        let job = Memory.new!{CaptureLoadJob}()
        job.file = file
        .loadJob = job
        job.task.submit(func|job|()
        {
            let before = catch File.info(job.file) orelse {}
            catch { job.capture = try Capture.load(job.file) } into job.error
            let after = catch File.info(job.file) orelse {}
            if RecentCaptureCache.sameRevision(before, after)
            {
                job.revision = after
            }
        },
                        .taskNotifier(ref job.task))
    }

    // A decoded capture waits for the outgoing document's save slot without joining a writer
    // on the interface thread. The outgoing snapshot is taken before the editor releases it.
    private mtd finishRequestedSelection()
    {
        let loaded = .readyCapture
        if not loaded
        {
            return
        }

        if .requestedFile != .readyFile
        {
            .discardReadyCapture()
            .startRequestedSelection()
            return
        }

        if not .readyRevision.fullName.isEmpty() and
           not RecentCaptureCache.sameRevision(.readyRevision, catch File.info(.readyFile) orelse {})
        {
            .discardReadyCapture()
            .startRequestedSelection()
            return
        }

        var idx = Swag.U64.Max
        for it, i in .recentView.items where it!.file == .readyFile
        {
            idx = i
            break
        }

        if idx == Swag.U64.Max
        {
            .cancelRequestedSelection()
            return
        }

        let outgoing = .main.editWnd.getCapture()
        if outgoing and outgoing.changed
        {
            if g_CaptureSaves.busy()
            {
                if not .selectionTimer
                {
                    .selectionTimer = .addTimer(16_ms)
                }

                return
            }

            let failed = g_CaptureSaves.collect()
            if not failed.isEmpty()
            {
                .main.reportFailure(Format.toString(appStrings().msg_FailedSaveCapture, failed))
            }

            catch outgoing.scheduleSave()
            {
                .main.reportFailure(Format.toString(appStrings().msg_FailedSaveCapture, outgoing.file))
                .cancelRequestedSelection()
                return
            }
        }

        let loadedRevision = .readyRevision
        .readyCapture = null
        .readyFile.clear()
        .readyRevision = {}
        .stopTimer(ref .selectionTimer)
        .clearRequestedFile()
        .startupSelection.clear()
        let openMenu = .requestedMenu
        .requestedMenu = false
        let returnToEditor = .returnToEditor
        .returnToEditor = false
        .invalidate()

        let previous = .recentView.selectLoaded(idx, loaded)
        if previous
        {
            if previous == .activeCapture
            {
                .captureCache.put(previous, .activeRevision)
            }
            else
            {
                Memory.delete(previous)
            }
        }

        .activeCapture  = loaded
        .activeRevision = loadedRevision
        if returnToEditor and .main.libraryMode
        {
            .main.swapLibraryMode()
            .main.updateState()
        }

        if openMenu
        {
            .recentView.showContextMenu(.requestedMenuPos)
        }
    }

    // Builds the recent strip: a horizontal scroll of capture thumbnails.
    func create(parent: *Wnd, main: *MainWnd)->*RecentWnd
    {
        with let recent = Wnd.create!{RecentWnd}(parent)
        {
            .backgroundStyle = .Panel
            .main = main

            .recentView           = recent.createView!{RecentView}()
            .recentView.padding   = RecentPadding
            .recentView.main      = main
            .recentView.recentWnd = recent
            .view.backgroundStyle = .Transparent

            with .recentView.loadingSpinner = Spinner.create(.recentView)
            {
                .backgroundStyle = .Transparent
                .enable(false)     // Clicks belong to the thumbnail under the spinner.
                .hide()
            }
        }

        return recent
    }

    mtd scheduleLoadRecent()
        where ends any Application
    {
        if .loadDone or .loadTimer
        {
            return
        }

        .prepareLoadRecent = true
        .loadTimer         = .addTimer(1_ms)
    }

    // Drops `file` from the recent strip once the library deleted it.
    mtd onLibraryFileDeleted(file: String)
    {
        .captureCache.invalidate(file)
        if .requestedFile == file
        {
            .cancelRequestedSelection()
        }

        for it, i in .recentView.items
        {
            if it!.file == file
            {
                // Remove from recent
                .recentView.items.destroy(it)
                .recentView.items.removeAtOrdered(i)

                // Select new one
                if .recentView.selected == i
                {
                    .recentView.selected = Swag.U64.Max
                    if not .recentView.items.isEmpty()
                    {
                        .recentView.requestSelect(Math.min(i, .recentView.items.count - 1))
                    }
                }
                // A removal before the selected item shifts everything after it
                // down by one, so decrement the index to keep tracking the same item.
                else if .recentView.selected != Swag.U64.Max and i < .recentView.selected
                {
                    .recentView.selected -= 1
                }

                .invalidate()
                break
            }
        }
    }

    // Lists the newest captures of the library for the strip, once, and starts loading them one
    // at a time.
    mtd loadRecent()
    {
        if .loadDone
        {
            return
        }

        .loadDone = true

        g_Library.onDeleteFile += func|recent = me|(file) { recent.onLibraryFileDeleted(file) }

        // The recent strip needs only the newest capture names. Validating every SCC in the
        // library here would open the complete collection before the first thumbnail could
        // appear, so that index stays lazy: each recent candidate is validated as it is loaded.
        var result = catch Directory.enumerateFiles(Library.getFolder()) orelse {}
        result.sort(func(a, b) => b.lastWriteTime <=> a.lastWriteTime)

        // The application state is an SCC container too, but never a capture to open.
        let state = Library.getStatePath()
        for r in result where Capture.isFileName(r.fullName) and not Path.equals(r.fullName, state)
        {
            .pendingRecentFiles.add(r.fullName)
        }

        // Enumeration already runs on the deferred startup turn. Show the first preview
        // now; another timer would allow a redundant empty-editor frame in between.
        .loadNextRecent()
    }

    mtd scheduleLoadNextRecent()
        where ends any Application
    {
        if .loadTimer or
           .recentView.items.count >= MaxRecent or
           .pendingRecentIndex >= .pendingRecentFiles.count
        {
            return
        }

        .prepareLoadRecent = false
        .loadTimer         = .addTimer(1_ms)
    }

    // Loads the next preview into the strip, one per call; the first valid item starts a
    // separate full decode for the editor.
    mtd loadNextRecent()
        where ends any Application
    {
        if .recentView.items.count >= MaxRecent or .pendingRecentIndex >= .pendingRecentFiles.count
        {
            return
        }

        let file = .pendingRecentFiles[.pendingRecentIndex]
        catch
        {
            let capture = try Capture.load(file, preview: true)
            defer Memory.delete(capture)
            .addRecent(capture.file, capture.preview, front: false, linkedUpToDate: capture.linkedUpToDate, linked: capture.linkedImage, duration: capture.keptDuration())
            g_Library.addFile(capture.file)

            if not .initialSelectionTried and not .main.editWnd.editView.capture
            {
                .requestSelection(capture.file, false, {}, startup: true)
            }
        }

        .pendingRecentIndex += 1
        .scheduleLoadNextRecent()
    }

    // Refreshes the selected item of the strip from the capture being edited, and restarts the
    // timer that renews its thumbnail.
    mtd updateRecent()
    {
        if .recentView.selected >= .recentView.items.count
        {
            return
        }

        .stopTimer(ref .timer)
        .timer = .addTimer(1_s)

        let capture = .main.editWnd.getCapture()
        if not capture
        {
            return
        }

        with let item = unwrap .recentView.items[.recentView.selected]
        {
            .linked         = capture.linkedImage
            .linkedUpToDate = capture.linkedUpToDate
            .duration       = capture.keptDuration()
        }

        .invalidate()
    }

    mtd removeRecent()
        where ends any Application
    {
        if .recentView.selected >= .recentView.items.count
        {
            return
        }

        let item = unwrap .recentView.items[.recentView.selected]
        let file = String.from(item.file)

        // Be sure there's no pending save
        .stopTimer(ref .timer)
        .timer = null

        // Delete file
        if not g_Library.removeFile(file)
        {
            MessageDlg.error(unwrap .main.surface, appStrings().msg_FailedMoveCaptures)
        }
    }

    mtd addRecent(file: String, front = true, sel = false)->*Capture fail
    {
        // The strip shows thumbnails: a preview load reads the SCC header and the
        // preview chunk alone, never the image payloads. The full capture is loaded
        // by the recent window's background task when an item becomes the edited one.
        let loaded = try Capture.load(file, preview: true)
        .addRecent(loaded.file, loaded.preview, front, sel, loaded.linkedUpToDate, loaded.linkedImage, loaded.keptDuration())
        return loaded
    }

    // Adds `file` to the recent strip, or moves it to the front when it is already there, and keeps
    // the strip within `MaxRecent` items.
    mtd addRecent(file: String, preview: Image, front = true, sel = false, linkedUpToDate = true, linked: string = "", duration: u64 = 0)
    {
        .captureCache.invalidate(file)

        // Already there ?
        for it, i in .recentView.items
        {
            let itn = unwrap it
            if itn.file == file
            {
                var idxSel = i

                // Move the item to the first position, shifting items 0..i-1 down by one.
                // swap() would dump the old first item into slot i and scramble MRU order,
                // so relocate the (owned) pointer slot instead without freeing the item.
                if front and i
                {
                    let oldSelected = .recentView.selected
                    .recentView.items.removeAtOrdered(i)
                    .recentView.items.insertAt(0, it)
                    idxSel = 0

                    if oldSelected == i
                    {
                        .recentView.selected = 0
                    }
                    else if oldSelected < i
                    {
                        .recentView.selected = oldSelected + 1
                    }
                }

                if sel
                {
                    .recentView.requestSelect(idxSel)
                }

                if itn.ownerApp
                {
                    itn.ownerApp.renderer.removeTexture(ref itn.preview)
                }

                itn.ownerApp       = .app()
                itn.preview        = .app().renderer.addImage(preview)
                itn.linked         = linked
                itn.linkedUpToDate = linkedUpToDate
                itn.duration       = duration
                .invalidate()
                return
            }
        }

        with let item = .recentView.items.allocate()
        {
            .preview        = me.app().renderer.addImage(preview)
            .ownerApp       = me.app()
            .file           = file
            .linked         = linked
            .linkedUpToDate = linkedUpToDate
            .duration       = duration
        }

        if front
        {
            if .recentView.selected < .recentView.items.count
            {
                .recentView.selected += 1
            }

            .recentView.items.insertAt(0, item)
            if sel
            {
                .recentView.requestSelect(0)
                .setScrollPos(0, 0)
            }
        }
        else
        {
            .recentView.items.add(item)
            if sel
            {
                .recentView.requestSelect(.recentView.items.count - 1)
            }
        }

        // Captures created from the clipboard reach this overload directly, without loading a
        // file first. Enforce the same MRU bound for both paths so thumbnail textures cannot
        // accumulate for the whole application lifetime.
        if front and .recentView.items.count > MaxRecent
        {
            if .recentView.selected == .recentView.items.count - 1
            {
                .recentView.selected = Swag.U64.Max
            }

            let back = unwrap .recentView.items.back()
            .captureCache.invalidate(back.file)
            .recentView.items.destroy(back)
            .recentView.items.removeBack()
        }

        .invalidate()
    }
}

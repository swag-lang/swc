#global internal

using Core, Gui

// One scrolled viewport of a view, found again through the child indices that lead to it.
struct ViewerScrollState
{
    path:     Array!{u32}
    position: Math.Point
}

// A reload keeps the selected viewer, its reading scale, and its reading positions.
//
// Paths contain child indices, never pointers into the retired window tree.
struct ViewerReadingState
{
    viewer:       String
    query:        String
    fileIdentity: String
    #[Serialization.NoSerialize]
    useSavedViewer: bool
    #[Serialization.NoSerialize]
    liveReload: bool
    #[Serialization.NoSerialize]
    followLog: bool
    #[Serialization.NoSerialize]
    logAppendVersion:       File.Version
    hasSearchSettings:      bool
    searchMatchCase:        bool
    searchWholeWord:        bool
    searchRegex:            bool
    searchFilter:           bool
    scrolls:                Array!{ViewerScrollState}
    zoom:                   u32  = 100
    wrapping:               bool = true
    panelOpen:              bool
    restoring:              bool
    contentSettingsApplied: bool
    imageZoom:              f32  = 1
    imageFitted:            bool = true
    imageFit:               ImageViewFit
    imagePan:               Math.Point
    imageRendition:         Pixel.ImageRendition
    imageClipping:          bool
    imageRotation:          u32
    imageMirrored:          bool
    pdfZoom:                f32  = 1
    pdfZoomMode:            PdfZoomMode
    pdfLayout:              PdfPageLayout
    pdfCoverPage:           bool
    pdfRotation:            u32
    page:                   u64
    pdfPositionPage:        u64  = Swag.U64.Max
    pdfPositionPoint:       Math.Point
    pdfPositionGap:         f32
    comicRightToLeft:       bool
    seconds:                f64
    soundSampleFrame:       u64  = Swag.U64.Max
    playing:                bool
    muted:                  bool
    volume:                 f32  = 1
    playbackRate:           f64  = 1
    subtitleDelay:          f64
    epubChapter:            u64  = Swag.U64.Max
    epubSourceOffset:       u64  = Swag.U64.Max
    epubPositionVersion:    u32     // Version 1 stores source/text offsets, a line fraction, and start state.
    epubTextOffset:         u64  = Swag.U64.Max
    epubLineFraction:       f32
    epubAtStart:            bool
    epubPaged:              bool
    hexTopByte:             u64  = Swag.U64.Max     // First byte of the top visible row.
    hexCaret:               u64
    hexScrollX:             f32
    htmlSourceOffset:       u64  = Swag.U64.Max
    htmlTextOffset:         u64  = Swag.U64.Max
    htmlLineFraction:       f32
    htmlAtStart:            bool
    traceLayout:            Viewers.Trace.SavedTrackLayout
    worksheet:              u64  = Swag.U64.Max     // Sheet a workbook shows.
    worksheetHidden:        bool                    // The hidden sheets of the workbook were revealed.
    worksheetMoved:         bool                    // The sheet in view is not the one the workbook opens on.
    #[Serialization.NoSerialize]
    worksheetRequested: bool

    // Navigation history belongs to the document session and survives tab switches.
    #[Serialization.NoSerialize]
    soundBackHistory: Array!{f32}
    #[Serialization.NoSerialize]
    soundForwardHistory: Array!{f32}
    #[Serialization.NoSerialize]
    hexHistory: Array!{u64}
    #[Serialization.NoSerialize]
    hexHistoryIndex: u64 = Swag.U64.Max
    #[Serialization.NoSerialize]
    sourceVersion:            File.Version
    textBookmarks:            Array!{Viewers.PlainText.Bookmark}
    textBookmarkIdentity:     String
    textBookmarksPersistable: bool = true
}

impl ViewerReadingState
{
    mtd validateEpubIdentity(fileName: string)->bool
        where ends .scrolls
    {
        if .viewer != "epub"
        {
            return true
        }

        if .fileIdentity.count
        {
            let current = viewerFileIdentity(fileName)
            if viewerFileIdentityMatches(fileName, .fileIdentity, current)
            {
                .fileIdentity = current
                return true
            }
        }

        // Old or changed resume records must not fall back to their pixel scroll positions.
        .scrolls.clear()
        .epubChapter         = Swag.U64.Max
        .epubSourceOffset    = Swag.U64.Max
        .epubPositionVersion = 0
        .epubTextOffset      = Swag.U64.Max
        .epubLineFraction    = 0
        .epubAtStart         = false
        .epubPaged           = false
        .fileIdentity.clear()
        return false
    }

    mtd const hasSavedScroll()->bool
    {
        if .viewer == "pdf"
        {
            return .pdfPositionPage != Swag.U64.Max and .pdfPositionPoint != {}
        }

        if .viewer == "comic" or .viewer == "pptx" or .viewer == "odp" or .viewer == "odg"
        {
            return .fileIdentity.count != 0 and .page != 0 and .page != Swag.U64.Max
        }

        if .worksheetMoved
        {
            return true
        }

        if .viewer == "hex"
        {
            return .hexTopByte != Swag.U64.Max and (.hexTopByte != 0 or .hexCaret != 0 or .hexScrollX != 0)
        }

        for saved in .scrolls where saved.position != {}
        {
            return true
        }

        return false
    }

    private mtd captureScrolls(wnd: *Wnd, path: *Array!{u32})
    {
        if wnd is ScrollWnd as scroll
        {
            .scrolls.add(ViewerScrollState{deref path, scroll.scrollPosition()})
        }

        for child, index in wnd.children
        {
            path.add(cast(u32, index))
            .captureScrolls(deref child, path)
            discard path.popBack()
        }
    }

    // Records what `session` shows, under the viewer `key` and the active `search`, before a reload.
    mtd capture(session: *ViewerSession, key, search: string)
    {
        .viewer           = key
        .query            = search
        .liveReload       = false
        .followLog        = false
        .logAppendVersion = {}
        .fileIdentity.clear()
        .epubChapter         = Swag.U64.Max
        .epubSourceOffset    = Swag.U64.Max
        .epubPositionVersion = 0
        .epubTextOffset      = Swag.U64.Max
        .epubLineFraction    = 0
        .epubAtStart         = false
        .epubPaged           = false
        .hexTopByte          = Swag.U64.Max
        .htmlSourceOffset    = Swag.U64.Max
        .htmlTextOffset      = Swag.U64.Max
        .htmlLineFraction    = 0
        .htmlAtStart         = false
        .sourceVersion       = {}
        .traceLayout         = {}
        .worksheet           = Swag.U64.Max
        .worksheetHidden     = false
        .worksheetMoved      = false
        .soundSampleFrame    = Swag.U64.Max
        .panelOpen           = session.sidePanelButton?.isChecked orelse false
        .scrolls.clear()
        .textBookmarks.clear()
        .textBookmarkIdentity = ""
        if key != "pdf" and
           key != "comic" and
           key != "hex" and
           key != "trace" and
           not (session.view is Viewers.Pptx.Panel)
        {
            var path: Array!{u32}
            .captureScrolls(unwrap session.view, ref path)
        }

        switch session.view
        {
        case Viewers.PlainText.Panel as view:
            .zoom      = view.zoomPercent
            .wrapping  = view.wrapping
            .followLog = view.followLog
            for bookmark in view.bookmarks
            {
                .textBookmarks.add(bookmark)
            }

            .textBookmarkIdentity     = view.bookmarkIdentity
            .textBookmarksPersistable = view.bookmarksPersistable

        case Viewers.Code.Panel as view:
            .zoom = view.zoomPercent

        case Viewers.Xlsx.Panel as view where view.sheet < view.workbook.sheets.count:
            .fileIdentity    = viewerFileIdentity(view.workbook.sourceVersion)
            .worksheet       = view.pendingSheet < view.workbook.sheets.count ? view.pendingSheet : view.sheet
            .worksheetHidden = view.showHidden
            .worksheetMoved  = .worksheet != view.workbook.activeSheet

            // A sheet still being read leaves the scroll positions of the one it replaces.
            if .worksheet != view.sheet
            {
                .scrolls.clear()
            }

        case Viewers.Html.Panel as view:
            .zoom = view.zoomPercent
            if not view.displaysSourceFile()
            {
                .scrolls.clear()
                break
            }

            .captureHtmlPosition(view)
            .fileIdentity  = viewerFileIdentity(view.fileVersion)
            .sourceVersion = view.fileVersion

        case Viewers.PdfDocument.Panel as view:
            let position = view.pdfView.readingPosition()
            .fileIdentity     = view.fileIdentity
            .pdfZoom          = view.pdfView.zoom
            .pdfZoomMode      = view.pdfView.zoomMode
            .pdfLayout        = view.pdfView.pageLayout
            .pdfCoverPage     = view.pdfView.coverPage
            .pdfRotation      = view.pdfView.rotation
            .page             = view.pdfView.pageIndex
            .pdfPositionPage  = position.pageIndex
            .pdfPositionPoint = position.point
            .pdfPositionGap   = position.gapOffset

        case Viewers.Pptx.Panel as view:
            .fileIdentity  = viewerFileIdentity(view.presentation.fileVersion)
            .sourceVersion = view.presentation.fileVersion
            .page          = view.slide

        case Viewers.Comic.Panel as view:
            .fileIdentity     = view.book.fileIdentity
            .page             = view.activePage
            .comicRightToLeft = view.rightToLeft

        case Viewers.Epub.Panel as view:
            if view.view and view.chapter < view.book.chapters.count
            {
                var chapter  = view.chapter
                var position = view.view.readingPosition()
                var paged    = view.isPaged()
                if not view.resource.isEmpty()
                {
                    // A marked note is a separate document, not a spine chapter. Resume at the
                    // latest referring spine passage instead of applying note offsets to it.
                    var foundSpine = false
                    for index in 0 until view.history.backVisits.count
                    {
                        let visit = view.history.backVisits[view.history.backVisits.count - index - 1]
                        if visit.resource.isEmpty() and visit.chapter < view.book.chapters.count
                        {
                            chapter    = visit.chapter
                            position   = visit.position
                            paged      = visit.paged
                            foundSpine = true
                            break
                        }
                    }

                    if not foundSpine
                    {
                        position = {}
                        paged    = false
                    }
                }

                .fileIdentity     = view.fileIdentity
                .epubChapter      = chapter
                .epubSourceOffset = position.isValid() ? position.sourceByteOffset() :
                                    (view.resource.isEmpty() ? view.view.readingOffset() : Swag.U64.Max)
                .epubPaged = paged
                if position.isValid()
                {
                    .epubPositionVersion = 1
                    .epubSourceOffset    = position.sourceByteOffset()
                    .epubTextOffset      = position.decodedTextOffset()
                    .epubLineFraction    = position.fractionWithinLine()
                    .epubAtStart         = position.isAtStart()
                }
            }

        case Viewers.Trace.Panel as view where view.timeline:
            .fileIdentity = viewerFileIdentity(view.fileVersion)
            .traceLayout  = view.timeline!.captureTrackLayout()

        case Viewers.Picture.Panel as view:
            .imageZoom      = view.imageView.zoom
            .imageFitted    = view.imageView.isFitted
            .imageFit       = view.imageView.fit
            .imagePan       = view.imageView.panOffset
            .imageRendition = view.analysis.rendition
            .imageClipping  = view.analysis.markClipping
            .imageRotation  = view.imageView.rotationQuarterTurns
            .imageMirrored  = view.imageView.isMirrored

        case Viewers.Hex.Panel as view:
            .fileIdentity    = viewerFileIdentity(view.fileVersion)
            .sourceVersion   = view.fileVersion
            .hexHistory      = view.navigationHistory
            .hexHistoryIndex = view.navigationIndex
            .hexTopByte      = view.grid.topRow * view.grid.bytesPerRow
            .hexCaret        = view.grid.caret
            .hexScrollX      = view.grid.scroll.scrollPosition().x

        case Viewers.Sound.Panel as view:
            .fileIdentity = viewerFileIdentity(view.fileVersion)
            if view.voice and not .fileIdentity.isEmpty() and view.canGoToSampleFrame()
            {
                .soundSampleFrame = view.voice.playbackSampleFrame()
            }

            .soundBackHistory    = view.backHistory
            .soundForwardHistory = view.forwardHistory
            .seconds             = cast(f64, view.playbackPosition())
            .playing             = view.playing
            .volume              = view.volume
            .muted               = view.muted
            .playbackRate        = view.playbackRate

        case Viewers.Midi.Panel as view:
            .seconds = view.playback.position()
            .playing = view.playback.isPlaying
            .volume  = view.playback.volume
            .muted   = view.playback.isMuted

        case Viewers.Film.Panel as view:
            if view.hasFrame
            {
                .fileIdentity = viewerFileIdentity(view.fileVersion)
            }

            .seconds       = view.currentSeconds()
            .playing       = view.playing
            .volume        = view.volume
            .muted         = view.muted
            .playbackRate  = view.playbackRate
            .subtitleDelay = view.subtitleDelay
        }

        if key == "markdown" and session.info
        {
            .zoom = assume cast(*Viewers.MarkdownText.ZoomButton, session.info.children[0]).zoomPercent
        }
    }

    private mtd captureHtmlPosition(view: *Viewers.Html.Panel)
    {
        let position = view.view.readingPosition()
        .htmlSourceOffset = position.sourceByteOffset()
        .htmlTextOffset   = position.decodedTextOffset()
        .htmlLineFraction = position.fractionWithinLine()
        .htmlAtStart      = position.isAtStart()
    }

    // Records the page on screen when a link of the opened file replaced it inside the viewer.
    mtd captureHtmlPage(view: *Viewers.Html.Panel)
    {
        .captureHtmlPosition(view)
        .fileIdentity = viewerFileIdentity(view.view.sourceFileName())
    }

    mtd captureSearchSettings(window: *const ViewerWindow)
    {
        .hasSearchSettings = true
        .searchMatchCase   = window.searchMatchCaseOption
        .searchWholeWord   = window.searchWholeWordOption
        .searchRegex       = window.searchRegexOption
        .searchFilter      = window.searchFilterMode
    }

    mtd const restoreSearch(window: *ViewerWindow)
    {
        if .hasSearchSettings
        {
            window.searchMatchCaseOption = .searchMatchCase
            window.searchWholeWordOption = .searchWholeWord
            window.searchRegexOption     = .searchRegex
            window.searchFilterMode      = .searchFilter
        }

        window.searchBox.setText(.query, notify: false)
        window.restartSearch(keepPosition: true)
    }

    // Applies the recorded reading scale to the reloaded `session`, then arms [[ViewerReadingState.restore]].
    mtd applySettings(session: *ViewerSession, fileName: string = "")
        where ends .scrolls
    {
        discard .validateEpubIdentity(fileName)

        switch unwrap session.view
        {
        case Viewers.PlainText.Panel as view:
            view.leaveFileEnd()
            view.setZoom(.zoom, remember: false)
            if view.wrapping != .wrapping
            {
                view.toggleWrap()
            }

        case Viewers.Code.Panel as view:
            view.setZoom(.zoom, remember: false)

        case Viewers.Html.Panel as view:
            view.setZoom(.zoom, remember: false)

        case Viewers.Comic.Panel as view:
            view.prepareResume(.page, .comicRightToLeft, .fileIdentity)

        case Viewers.Epub.Panel as view:
            let precise = .epubPositionVersion == 1 and
                          (.epubAtStart or (.epubSourceOffset != Swag.U64.Max and .epubTextOffset != Swag.U64.Max)) and
                          Math.isFinite(.epubLineFraction) and
                          .epubLineFraction >= 0 and
                          .epubLineFraction <= 1
            view.prepareResume(.epubChapter,
                               .epubSourceOffset,
                               .fileIdentity,
                               .epubPositionVersion <= 1 and .epubPaged,
                               precise ? .epubPositionVersion : 0,
                               precise ? .epubTextOffset : Swag.U64.Max,
                               precise ? .epubLineFraction : 0,
                               precise and .epubAtStart)
        }

        if .viewer == "markdown" and session.info
        {
            assume cast(*Viewers.MarkdownText.ZoomButton, session.info.children[0]).applyZoom(.zoom, remember: false)
        }

        .restoring = true
        .contentSettingsApplied = false
        .worksheetRequested     = false
    }

    private mtd const restorePdf(view: *Viewers.PdfDocument.Panel)
    {
        let sameContent = viewerFileIdentityMatches(view.fileName, .fileIdentity, view.fileIdentity)
        if not sameContent and not .liveReload
        {
            return
        }

        view.setRotation(.pdfRotation)
        view.pdfView.setCoverPage(.pdfCoverPage)
        view.pdfView.setPageLayout(.pdfLayout)
        view.pdfView.setZoom(.pdfZoom)
        view.pdfView.setZoomMode(.pdfZoomMode)
        if sameContent and
           view.pdfView.restoreReadingPosition({pageIndex: .pdfPositionPage,
                                                point: .pdfPositionPoint,
                                                zoomMode: .pdfZoomMode,
                                                zoom: .pdfZoom,
                                                gapOffset: .pdfPositionGap})
        {
            return
        }

        // A live edit can still keep the current page when its former geometry is stale.
        view.pdfView.showPage(.page)
    }

    private mtd const matchesFileVersion(version: File.Version)->bool =>
        not .fileIdentity.isEmpty() and .fileIdentity == viewerFileIdentity(version)

    mtd const matchesHexVersion(version: File.Version)->bool =>
        .viewer == "hex" and .hexTopByte != Swag.U64.Max and .matchesFileVersion(version)

    private mtd const restoreHex(view: *Viewers.Hex.Panel)
    {
        // A live edit can keep its byte position on the same object. Saved positions require
        // the same revision, and replacing the object restarts both kinds of reading.
        if not .matchesHexVersion(view.fileVersion) and not (.liveReload and .sourceVersion.sameFile(view.fileVersion))
        {
            return
        }

        view.navigationHistory = .hexHistory
        view.navigationIndex   = .hexHistoryIndex
        let grid = view.grid
        grid.moveCaret(.hexCaret, false)
        grid.scroll.setScrollPos(.hexScrollX, grid.scroll.scrollPosition().y)
        grid.setTopRow(.hexTopByte / grid.bytesPerRow)
    }

    // Brings the recorded position back to the reloaded `session`, and reports whether it is done.
    //
    // It waits for the initial viewport, applies the saved position once, then lets streaming settle.
    mtd restore(session: *ViewerSession, fileName: string = "")->bool
        where ends .scrolls
    {
        discard .validateEpubIdentity(fileName)

        if not session.view
        {
            return true
        }

        let sound = session.view is Viewers.Sound.Panel

        // Sound can seek once the file opens, while the waveform builds in the background.
        if session.view is Viewers.Sound.Panel as audio
        {
            if not audio.openFinished
            {
                return false
            }
        }
        else if session.isLoading and session.isLoading()
        {
            return false
        }

        if .contentSettingsApplied
        {
            return true
        }

        // Reapplying an unreachable position interrupts the viewer's own seek and scroll
        // animation on every watch tick, so a shorter replacement can never finish loading.
        .contentSettingsApplied = true
        var restoreScrolls = .viewer != "pdf" and
                             .viewer != "comic" and
                             .viewer != "hex" and
                             (.viewer != "epub" or .epubSourceOffset == Swag.U64.Max)
        switch session.view
        {
        case Viewers.Trace.Panel as view:
            restoreScrolls = false
            if view.timeline and .matchesFileVersion(view.fileVersion)
            {
                view.timeline.restoreTrackLayout(ref .traceLayout)
                view.syncTrackFilter()
            }

        case Viewers.Html.Panel as view:

            // Live reloads preserve the visible viewport on the same file. A durable position
            // belongs to the exact source revision and follows the line after layout changes.
            let matches = .liveReload ? .sourceVersion.sameFile(view.fileVersion) : .matchesFileVersion(view.fileVersion)
            restoreScrolls = view.displaysSourceFile() and matches
            if restoreScrolls and not .liveReload
            {
                restoreScrolls = not view.view.restoreReadingPosition(.htmlSourceOffset, .htmlTextOffset, .htmlLineFraction, .htmlAtStart)
            }

        case Viewers.PdfDocument.Panel as view:
            .restorePdf(view)

        case Viewers.Xlsx.Panel as view where .worksheet != Swag.U64.Max:
            // A saved sheet belongs to one revision; a live edit keeps the sheet in view.
            if not .liveReload and not .matchesFileVersion(view.workbook.sourceVersion)
            {
                restoreScrolls = false
                break
            }

            if not .worksheetRequested
            {
                .worksheetRequested = true
                if .worksheetHidden
                {
                    view.setShowHidden(true)
                }

                view.showSheet(.worksheet)
            }

            // A large sheet is read on demand, and has no scroll range before that.
            if view.pendingSheet == .worksheet
            {
                .contentSettingsApplied = false
                return false
            }

            restoreScrolls = view.sheet == .worksheet

        case Viewers.Pptx.Panel as view:
            restoreScrolls = false
            let version = view.presentation.fileVersion
            if .matchesFileVersion(version) or (.liveReload and .sourceVersion.sameFile(version))
            {
                view.showSlide(.page)
            }

        case Viewers.PlainText.Panel as view:
            view.restoreBookmarks(.textBookmarks.toSlice(), .textBookmarkIdentity)
            view.bookmarksPersistable = .textBookmarksPersistable
            view.followLog = .liveReload and .followLog and view.canFollowLog()
            let appended = viewerFileIdentity(.logAppendVersion)
            if view.followLog and not appended.isEmpty() and view.fileIdentity == appended
            {
                restoreScrolls = false
                view.seekFileEnd()
            }

        case Viewers.Picture.Panel as view:
            if .imageMirrored
            {
                view.imageView.mirrorHorizontally()
            }

            for _ in .imageRotation
            {
                view.imageView.rotateClockwise()
            }

            if .imageFitted
            {
                view.imageView.zoomToFit(.imageFit)
            }
            else
            {
                view.imageView.setZoom(.imageZoom)
            }

            view.imageView.setPanOffset(.imagePan)
            view.setInspection(.imageRendition, .imageClipping)

        case Viewers.Hex.Panel as view:
            .restoreHex(view)

        case Viewers.Sound.Panel as view:
            if not .fileIdentity.isEmpty() and not .matchesFileVersion(view.fileVersion)
            {
                restoreScrolls = false
                break
            }

            view.backHistory    = .soundBackHistory
            view.forwardHistory = .soundForwardHistory
            view.setVolume(.volume)
            view.setMuted(.muted)
            view.setPlaybackRate(.playbackRate)
            if .soundSampleFrame != Swag.U64.Max and
               not .fileIdentity.isEmpty() and
               view.canGoToSampleFrame()
            {
                if not view.goToSampleFrame(.soundSampleFrame, remember: false)
                {
                    break
                }
            }
            else
            {
                view.seekSeconds(cast(f32, .seconds), remember: false)
            }

            if view.playing != .playing
            {
                view.togglePlayback()
            }

        case Viewers.Midi.Panel as view:

            // An edited score keeps the place and the level it is being heard at.
            view.setVolume(.volume)
            view.setMuted(.muted)
            if .seconds > 0
            {
                view.jumpTo(.seconds)
            }

            if view.playback.isPlaying != .playing
            {
                view.togglePlayback()
            }

        case Viewers.Film.Panel as view:
            restoreScrolls = false
            if not view.hasFrame or not .matchesFileVersion(view.fileVersion)
            {
                break
            }

            view.setVolume(.volume)
            view.setMuted(.muted)
            view.setPlaybackRate(.playbackRate)
            view.subtitleDelay = .subtitleDelay
            view.seekSeconds(.seconds)
            if view.playing != .playing
            {
                view.togglePlayback()
            }
        }

        .restoreSidePanel(session)

        if restoreScrolls
        {
            for saved in .scrolls
            {
                var wnd = session.view
                for index in saved.path
                {
                    if index >= wnd.children.count
                    {
                        wnd = null
                        break
                    }

                    wnd = wnd!.children[index]
                }

                if wnd
                {
                    if wnd is ScrollWnd as scroll
                    {
                        scroll.setScrollPos(saved.position)
                    }
                }
            }
        }

        return sound or not session.isLoading or not session.isLoading()
    }

    // Opens or closes the panel of `session` as it was, through its toggle, so the lane and what it
    // lists follow the button. The keyboard stays where it is.
    private mtd restoreSidePanel(session: *ViewerSession)
    {
        let button = session.sidePanelButton
        if not button or button.isChecked == .panelOpen
        {
            return
        }

        let focus = button.focusedWindow()
        button.setChecked(.panelOpen)
        button.sigCheckedChanged.call(button)
        if focus
        {
            focus.setFocus()
        }
        else
        {
            button.surface?.clearFocus()
        }
    }
}

private const FileVersionPrefix = "file-version/"

// Captures the opened file object and the revision a saved reading place describes.
func viewerFileIdentity(fileName: string)->String
{
    let version = catch File.version(fileName) { return "" }
    return viewerFileIdentity(version)
}

// Formats the identity of a file revision a reader already verified.
func viewerFileIdentity(version: File.Version)->String
{
    let token = version.token()
    if token.isEmpty()
    {
        return ""
    }

    var result = String.from(FileVersionPrefix)
    result += token
    return result
}

// Upgrades old records only when their original metadata still describes the current path.
func viewerFileIdentityMatches(fileName, saved, current: string)->bool
{
    return current.count and
           (saved == current or
            (saved.count and
             not Utf8.startsWith(saved, FileVersionPrefix) and
             saved == legacyViewerFileIdentity(fileName) and
             current == viewerFileIdentity(fileName)))
}

func legacyViewerFileIdentity(fileName: string)->String
{
    let absolute = catch Path.absolute(fileName) { return "" }
    let info     = catch File.info(absolute) { return "" }
    if info.attributes.has(.ReparsePoint)
    {
        // Old records described the link entry and cannot verify its target.
        return ""
    }

    return Format.toString("%\n%\n%\n%",
                           absolute,
                           info.size,
                           Hash.hash64(info.creationTime),
                           Hash.hash64(info.lastWriteTime))
}

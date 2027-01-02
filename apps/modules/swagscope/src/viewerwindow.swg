using Core, Pixel, Gui

// One file's explicit viewer choice, retained only by this window for its current session.
struct ViewerFileChoice
{
    file:   String
    viewer: String
}

// One recently viewed folder and the last file that made it current.
struct ViewerFolderHistory
{
    folder: String
    file:   String
}

// The durable bookmark registry is a bounded least-recently-stored list.
internal const ViewerTextBookmarkFileLimit = 64_u64
internal const ViewerTextBookmarkLimit     = 64_u64

// The durable text bookmarks kept for one file identity.
internal struct ViewerTextBookmarkFile
{
    path:      String
    identity:  String
    bookmarks: Array!{Viewers.PlainText.Bookmark}
}

// Borrows the presenting view until the window exits presentation or retires the view.
struct ViewerPresentation
{
    view:          maybe *Wnd     // A PDF panel or a slide panel.
    wasFullScreen: bool
    layout:        PdfPageLayout      // The reading of a PDF to restore.
    reading:       PdfReadingPosition
    textMode:      bool     // The reading of a slide deck to restore.
    notesMode:     bool
}

// Returns the application window that hosts `view`.
func maybeViewerWindowFor(view: *Wnd)->maybe *ViewerWindow
{
    var ancestor = view.parent
    while ancestor
    {
        if ancestor is ViewerWindow as window
        {
            return window
        }

        ancestor = ancestor.parent
    }

    return null
}

func viewerWindowFor(view: *Wnd)->*ViewerWindow => unwrap maybeViewerWindowFor(view)

// Replaces a viewer that failed after creation with the standard error surface.
func reportViewerFailure(view: *Wnd, reason: string) { maybeViewerWindowFor(view)?.replaceFailedViewer(view, reason) }

private func reportViewerFailureDiagnostic(view: *Wnd, diagnostic: *const Viewer.FailureDiagnostic)
{
    maybeViewerWindowFor(view)?.replaceFailedViewer(view, diagnostic.text(), diagnostic)
}

// The main window of Swag Scope: the document and nothing else on screen.
//
// Everything the window can do is an entry of its lens, which `Ctrl Space` opens; what
// it knows about the open file is in the sheet `I` opens. Viewers can contribute contextual
// controls and readings around their document, while search floats at the top when asked for and
// the lens lists the files beside the open one on demand.
#[Swag.ReflectPublic]
struct ViewerWindow
{
    using wnd: Wnd

    late
    {
        searchBar:               *FloatingPanel
        searchGroup:             *Wnd
        searchNavigation:        *Wnd
        searchBox:               *EditBox
        searchTarget:            *Label
        searchCountLabel:        *Label
        searchPrevious:          *IconButton
        searchNext:              *IconButton
        searchCancelButton:      *IconButton
        searchCloseButton:       *IconButton
        searchOptionsButton:     *IconButton
        searchResults:           *ViewerSearchResults
        appearanceButton:        *AppearanceButton
        windowMenuCaptionButton: *CaptionButton
        lens:                    *Lens.View
        commandsCaptionButton:   *CaptionButton
        information:             *ViewerInformation
        infoSheet:               *InfoSheet
        readingLine:             *ViewerReadingLine
        documentHost:            *Wnd
        documentPanel:           *Wnd
        paneBar:                 *PaneBar
        mainSplitter:            *SplitterCtrl
        outlinePanelPlaceholder: *Wnd
        sidePanelPlaceholder:    *Wnd
        informationHost:         *Wnd
        readingCover:            *Wnd
        loadingOverlay:          *ViewerLoadingOverlay
        searchOverlay:           *ViewerSearchOverlay
        dropHighlight:           *FileDropHighlight
        viewerBar:               *FloatingPanel
        home:                    *ViewerHome
    }

    workspace:          maybe *ViewerWorkspace
    folderCard:         maybe *FolderCard       // Stands in for a file in a pane given a folder.
    cardFolder:         String                  // The folder that card names, or empty.
    cutPaneSource:      u64     // Identity of the pane the last cut link came from, to restore it.
    pathDragPath:       String                  // Level of a breadcrumb under a press that may become a drag.
    pathDragOrigin:     Math.Point
    thumbnailMode:      bool
    explorerActive:     bool
    explorerTransition: bool     // Keep the folder visible until the file viewer can replace it.
    pageLeft:           bool     // Whether a page faded out for the file being opened.
    leavingPage:        maybe *const Wnd     // Last page that faded out. Compared only: it can be gone.
    explorer:           maybe *Explorer
    locationClosing:    bool
    locationView:       Viewer.LocationView
    locationRequest:    LocationViewRequest
    pendingLocation:    LocationViewRequest
    archivePreviews:    Viewers.Archive.PreviewPool
    modelPreviews:      Viewers.Model.ThumbnailWorker

    index:                   ViewerPluginRegistry
    pluginIcons:             Array!{ViewerPluginIcons}
    currentView:             maybe *Wnd
    currentActions:          maybe *Wnd
    currentInfo:             maybe *Wnd
    currentCommands:         maybe *Wnd
    currentSidePanelHost:    maybe *Wnd
    currentSidePanelButton:  maybe *IconButton
    outgoingView:            maybe *Wnd
    outgoingActions:         maybe *Wnd
    outgoingInfo:            maybe *Wnd
    outgoingCommands:        maybe *Wnd
    outgoingSidePanelHost:   maybe *Wnd
    outgoingSidePanelButton: maybe *IconButton
    choices:                 Array!{ViewerPluginChoice}
    instances:               Array!{ViewerSession}
    activeChoiceIndex:       u32  = Swag.U32.Max
    pendingViewerChoice:     u32  = Swag.U32.Max
    startupTimer:            maybe *Timer
    awaitingRetirement:      bool     // A viewer is still retiring; the next task event below the window asks it again.
    searchTimer:             maybe *Timer
    searchBoundsTimer:       maybe *Timer
    loadingTimer:            maybe *Timer
    loadingWantedSince:      u64     // Monotonic microseconds at which the current wait began asking for the mark; zero outside a wait.
    loadingShownSince:       u64     // Monotonic microseconds at which the mark was shown; zero while it is hidden.
    choiceLoad:              ViewerChoiceLoad
    contentsProbe:           ViewerContentsProbe
    smokeTimer:              maybe *Timer
    searchEncoding:          Text.Encoding
    searchStream:            File.FileStream
    fileRegex:               FileRegexSearch
    searchQuery:             String
    searchToolTip:           String
    searchPlaceholder:       String
    searchError:             String
    searchCarry:             String
    searchCarryBase:         u64
    searchByteRange:         Viewer.SearchByteRange
    searchBytesRead:         u64
    searchProcessed:         u64
    searchProgress:          u64
    searchStartedAt:         u64
    searchTotalBytes:        u64
    searchSpan:              u64
    searchMatches:           Array!{Viewer.SearchMatch}
    searchIndex:             u64  = Swag.U64.Max
    searchMatch:             u64  = Swag.U64.Max
    searchComplete:          bool
    searchIncomplete:        bool
    searchPendingDirection:  s32
    searchKeepPosition:      bool
    searchMatchesCapped:     bool
    searchCancelled:         bool
    searchMatchCaseOption:   bool
    searchWholeWordOption:   bool
    searchRegexOption:       bool
    searchRegexInvalid:      bool
    searchFilterMode:        bool
    fileRequest:             u64
    fileRequestedAt:         u64
    openingRequest:          u64
    openingFile:             ViewerClassifiedFile
    pendingMember:           String
    pendingMemberRecord:     u64  = Swag.U64.Max
    pendingDocumentItem:     bool     // Whether `pendingMember` is an item a document holds.
    pendingFailure:          String
    pendingFile:             String
    pendingFileStep:         bool
    pendingReuseFolder:      bool
    committedMember:         String
    committedMemberRecord:   u64  = Swag.U64.Max
    folderFilesPath:         String
    explorerFiles:           Array!{String}
    memberResumePoints:      Array!{ViewerResumePoint}
    linkedFileSource:        maybe *ViewerWindow
    pendingEmpty:            String
    pendingRemember:         bool = true
    pendingForgetMissing:    bool
    preserveViewerBarOnOpen: bool
    fileWatch:               ViewerFileWatch
    privacy:                 ViewerPrivacy
    historyCleanup:          ViewerHistoryCleanup
    privacyTimer:            maybe *Timer
    nextPicture:             NextPicture
    fileWatchTimer:          maybe *Timer
    desktopLaunches:         Array!{DesktopLaunchWatch}     // System requests whose refusal can still arrive.
    desktopLaunchTimer:      maybe *Timer
    readingState:            ViewerReadingState
    linkHistory:             Viewer.History!{LinkVisit}     // Documents left by following links.
    applyingReadingRestore:  bool
    reloading:               bool
    currentFile:             String
    currentFileSize:         String
    folderFiles:             Array!{String}
    siblings:                Array!{String}
    siblingIndex:            u64
    siblingsDirty:           bool = true

    // Whether next/previous keep only the neighbours the current file's
    // viewer would open, so a reader flips through the pictures of a folder without landing on
    // the notes stored beside them.
    folderSameKind: bool

    // The play mode and what it needs: the slideshow pace, the timer counting it down, the view
    // that reported a still picture for it to count, and the files already read in the current
    // folder round. The same round state drives shuffle choice.
    playMode:            Viewer.PlayMode
    sceneAutoPlay:       bool
    sceneSlidesPaused:   bool
    slideSeconds:        f32 = Viewer.SlideDefaultSeconds
    slideTimer:          maybe *Timer
    stillView:           maybe *Wnd
    folderReadingMode:   Viewer.PlayMode
    folderReadingFolder: String
    folderReadingFiles:  Array!{String}

    // Guards the one nested dispatch [[ViewerWindow.forwardKeyToViewer]] makes, so a key the viewer
    // declines falls back to file navigation instead of being offered again.
    forwardingViewerKey: bool
    playPauseKeyDown:    bool
    recent:              Array!{String}
    viewerRecent:        Array!{ViewerRecentFile}
    keepViewerRecent:    bool
    recentKey:           String
    recentPanel:         maybe *ViewerRecentPanel
    recentPopupOwner:    maybe *ViewerWindow
    pendingRecentViewer: String
    pendingViewerVisit:  bool
    viewerRecentArchive: String
    recentOpened:        Array!{u64}     // Local ticks each entry of `recent` was last opened at, in the same order; zero when unknown.
    folderHistory:       Array!{ViewerFolderHistory}

    internal
    {
        textBookmarkFiles: Array!{ViewerTextBookmarkFile}
        textTabWidth:      s32 = 4
        textMonospace:     bool
        textLogsAtEnd:     bool
        codeTabWidth:      s32 = 4
    }

    resumePoints:              Array!{ViewerResumePoint}        // Where the files of the history were left, most recent first.
    exploredFolders:           Array!{String}                   // Directories explored lately, most recent first.
    pinnedFolders:             Array!{String}                   // Directories the user explicitly pinned in Scope.
    foldedPlaces:              Array!{ViewerHomePlaceGroup}     // Sections of the Places tree the reader folded.
    folderViews:               Array!{ExplorerFolderState}
    systemPlaces:              Array!{String}     // Known paths in ViewerHomeFolders.SystemPlaceKinds order.
    fileViewerChoices:         Array!{ViewerFileChoice}
    musicChoices:              Array!{MusicChoice}
    onlineMovies:              bool = true
    onlineMusic:               bool = true
    showHiddenItems:           bool     // Whether Explorers list hidden files and folders.
    leftPanelWidth:            f32
    rightPanelWidth:           f32
    informationWidth:          f32      // Width the reader gave the docked information; zero for the one of the chart.
    informationKept:           bool     // Whether the reader left the information open; the first document answers for all.
    fileDlgState:              FileDlgState
    themeIndex:                u32  = cast(u32, AppearanceTheme.Document)
    language:                  String
    updatingReadingAppearance: bool

    // Which groups of the options page were open, as Gui.Properties.groupStates words it.
    optionGroups: String

    // A monitor-sized presentation is transient: what the window was before entering it is what
    // leaving it restores, placement, maximized state, and surface flags alike.
    fullScreen:                bool
    fullScreenWasMaximized:    bool
    fullScreenRestorePosition: Math.Rectangle
    fullScreenRestoreFlags:    SurfaceFlags
    presentation:              ViewerPresentation

    // Playback and full-screen overlays follow pointer activity. Document controls
    // stay in their own row, and Find takes a row above the document.
    viewerBarShown:   bool
    lensBytes:        Array!{u8}     // The open file as the lens searches it, read on its first question.
    lensBytesFile:    String         // The file `lensBytes` holds.
    lensEncoding:     Text.Encoding
    lensContentStart: u64             // Source bytes skipped before the first decoded character.
    lensLineStarts:   Array!{u64}     // Offset in `lensBytes` of the start of each line.
    fileLensSearch:   FileLensSearch
    viewerBarTimer:   maybe *Timer
    pointerPosition:  Math.Point
    searchShown:      bool
    searchComparison: maybe *SceneComparison
    smokeDirectory:   String
    smokeSpecIndex:   u64
    smokeWaitSteps:   u32
    smokeFile:        String
    smokeSelected:    bool
    smokeRunning:     bool
}

// Records the format summary a viewer reported after creation, and shows it while that viewer is active.
func reportViewerDetails(view: *Wnd, details: string)
{
    let window = maybeViewerWindowFor(view)
    if not window or not window.acceptsViewerReport(view)
    {
        return
    }

    for ref instance, index in window.instances where instance.view == view
    {
        // Pointer probes and timers repeat a summary that has not moved. The line already shows
        // it, and laying the line out or describing an open sheet again would only cost a frame.
        if instance.details == details
        {
            return
        }

        instance.details = details
        if index == window.activeChoiceIndex and window.currentView == view
        {
            window.updateFileInfo(details)
        }

        return
    }
}

// Describes the open information sheet again when the viewer whose contribution changed is the
// one it describes.
func reportViewerInformationChanged(view: *Wnd)
{
    let window = maybeViewerWindowFor(view)
    if not window or not window.acceptsViewerReport(view) or window.currentView != view
    {
        return
    }

    window.workspace?.comparisonSheet?.refresh()
    if readingMarkdownView(view)
    {
        window.layoutFileInfo()
    }
    else
    {
        window.refreshReadingAppearance()
    }

    if window.infoSheet.isLocallyVisible()
    {
        window.refreshInformation()
    }
}

func readingMarkdownView(view: maybe *Wnd)->maybe *Markdown.View
{
    if view is Viewers.Notebook.Panel as notebook
    {
        return notebook.markdown
    }

    return catch cast(maybe *Markdown.View, view) orelse null
}

// Re-measures viewer-owned chrome after a compact value or action group changes shape.
func reportViewerChromeChanged(view: *Wnd)
{
    let window = maybeViewerWindowFor(view)
    if not window or not window.acceptsViewerReport(view) or window.currentView != view
    {
        return
    }

    if view is Viewers.Film.Panel as film
    {
        if film.veilsShown
        {
            window.revealViewerBar()
        }

        window.layoutFileInfo()
        return
    }

    window.layoutFileInfo()
    window.refreshExplorerCaption()
    window.applyLayout()
}

// Opens a neighboring file for the viewer that chose to own directional navigation.
func navigateViewerFile(view: *Wnd, delta: s32)
{
    let window = maybeViewerWindowFor(view)
    if window and window.currentView == view and not window.hasFileRequest()
    {
        window.navigateImage(delta)
    }
}

// Answers a viewer that has finished presenting its file with what the play mode calls for.
func reportViewerFinished(view: *Wnd)->Viewer.Continuation
{
    // A viewer detached while its host retires it has no window left to answer.
    let window = maybeViewerWindowFor(view)
    if not window
    {
        return .Stop
    }

    return window.continueAfter(view)
}

// Starts the slideshow pace for a viewer showing content with no end of its own.
func reportViewerShown(view: *Wnd)
{
    maybeViewerWindowFor(view)?.showStill(view)
}

// Reads the shared playback policy without creating viewer chrome.
func readViewerPlayback(view: *Wnd)->Viewer.PlaybackSettings
{
    let window = viewerWindowFor(view)
    return Viewer.PlaybackSettings{window.playMode, window.slideSeconds}
}

// Applies playback preferences chosen by a viewer-owned control.
func writeViewerPlayback(view: *Wnd, settings: Viewer.PlaybackSettings)
{
    let window = viewerWindowFor(view)
    window.setPlayMode(settings.mode)
    if window.slideSeconds != settings.slideSeconds
    {
        window.setSlideSeconds(settings.slideSeconds)
    }
}

// Lets a viewer wake the generic wait presentation when work starts again after being idle.
func reportViewerLoadingChanged(view: *Wnd)
{
    if let window = maybeViewerWindowFor(view)
    {
        if not window.acceptsViewerReport(view)
        {
            return
        }

        window.commitViewerTransition(view)
        window.updateLoadingIndicator()
        window.workspace?.refreshComparison()
        let comparisonSheet = window.workspace?.comparisonSheet
        if comparisonSheet and comparisonSheet.panel.isLocallyVisible()
        {
            comparisonSheet.refresh()
        }

        window.workspace?.updateMediaViewport(window)
        if window.currentView == view
        {
            window.selectLoadedSearchMatch()
            if window.sceneSlidesPaused and view is Viewers.Picture.Panel
            {
                window.setPicturePlaying(false)
            }

            window.workspace?.updateMedia()
        }
    }
}

private func reportViewerSearchChanged(view: *Wnd)
{
    let window = maybeViewerWindowFor(view)
    if window and
       window.currentView == view and
       not window.hasFileRequest() and
       window.searchBox.text().count
    {
        window.restartSearch(keepPosition: true)
    }
}

// Returns the services a viewer of the main window reaches its host through.
func viewerHostServices()->Viewer.HostServices
{
    with var result: #returntype
    {
        .reportFailure            = ref reportViewerFailure
        .reportFailureDiagnostic  = ref reportViewerFailureDiagnostic
        .reportDetails            = ref reportViewerDetails
        .reportInformationChanged = ref reportViewerInformationChanged
        .reportChromeChanged      = ref reportViewerChromeChanged
        .reportLoadingChanged     = ref reportViewerLoadingChanged
        .reportSearchChanged      = ref reportViewerSearchChanged
        .navigateFile             = ref navigateViewerFile
        .reportFinished           = ref reportViewerFinished
        .reportShown              = ref reportViewerShown
        .playback.readSettings    = ref readViewerPlayback
        .playback.writeSettings   = ref writeViewerPlayback
    }

    return result
}

impl IWnd for ViewerWindow
{
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Move or evt.kind == .Enter
        {
            .notePointer(evt.surfacePos)
        }

        evt.accepted = false
    }

    // The document keeps clear of the window chrome floating over the top of the window, and the
    // floating parts follow the document.
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        // The window is resized while it is being built, before the parts below exist.
        if .lens == null
        {
            return
        }

        ViewerWindow.fitDocumentPanes(.mainSplitter, .clientRect().width)
        .placeInformation()
        if .shortSearch() and .compactInformation()
        {
            .closeInformation()
        }

        .updateDocumentInsets()
        .layoutFloatingParts()
    }

    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        if .workspace
        {
            evt.accepted = false
            return
        }

        if evt.kind == .Leave
        {
            .dropHighlight.leave()
            evt.accepted = true
            return
        }

        let fileName = evt.data.singleFile()
        let effect   = pickDropEffect(evt.allowed & (DropEffect.Copy | DropEffect.Link), evt.modifiers)
        if not fileName or effect == .None
        {
            .dropHighlight.leave()
            evt.accepted = false
            return
        }

        // The system holds the whole drag — the source window's own loop included — until this
        // returns, so a drop only records the file. Reading a header, building a viewer and
        // decoding a first picture happen on the next turn of the event loop, by which time the
        // drag is over and both windows can paint again.
        if evt.kind == .Drop
        {
            .dropHighlight.leave()
            .queueFile(fileName)
        }
        else
        {
            .dropHighlight.showTarget(not .home.isLocallyVisible())
        }

        evt.effect = effect
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind == .Pressed and evt.key == .Escape and not .recentKey.isEmpty()
        {
            .hideViewerRecent(restoreFocus: true)
            evt.accepted = true
            return
        }

        if .routePlaybackKey(evt)
        {
            return
        }

        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        // An editor inserts letters on the character event. Its preceding key-down must not run a viewer shortcut.
        if .focusedWindow() is EditBox and (evt.modifiers == .None or evt.modifiers == .Shift)
        {
            switch evt.key
            {
            case .A, .B, .C, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M,
                 .N, .O, .P, .Q, .R, .S, .T, .U, .V, .W, .X, .Y, .Z:
                evt.accepted = true
                return

            default:
                break
            }
        }

        if .focusedWindow() is EditBox
        {
            let command = .keyShortcut(evt.modifiers, evt.key)
            if command == ViewerCommands.PreviousFile or command == ViewerCommands.NextFile
            {
                return
            }
        }

        // A viewer's own shortcuts work wherever the keyboard is in the window: a key no control
        // above took is offered to the viewer. The arrows give it the keyboard as they browse;
        // any other key leaves the focus where it is, on a field or a panel the reader chose.
        // A key the viewer declines bubbles back here and is not offered twice.
        // A field keeps every other key that reaches here: what it does not type is not a command.
        let browse = evt.modifiers == .None and (evt.key == .Left or evt.key == .Right)
        if not browse and .focusedWindow() is EditBox
        {
            evt.accepted = false
            return
        }

        evt.accepted = not .forwardingViewerKey and .forwardKeyToViewer(evt, takeFocus: browse)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .privacyTimer
        {
            let changed = .privacy.refresh()
            .privacy.refreshIndicator()
            if changed or .privacy.dirty
            {
                .captionDocument().refreshViewerRecent()
            }

            if .privacy.dirty
            {
                .refreshHome()
                catch .saveState()
            }

            .privacy.clearCaches()
            return
        }

        if evt.timer == .desktopLaunchTimer
        {
            .pollDesktopLaunches()
            return
        }

        if evt.timer == .fileWatchTimer
        {
            if .hasFileRequest() or .currentFile.isEmpty() or not .committedMember.isEmpty()
            {
                return
            }

            if .readingState.restoring
            {
                .finishReadingRestore()
                return
            }

            .prepareNextPicture(Time.monotonicMicroseconds())
            var text: maybe *Viewers.PlainText.Panel
            if .currentView is Viewers.PlainText.Panel as view
            {
                text = view
            }

            let log = text?.canFollowLog() orelse false
            switch .fileWatch.poll(.currentFile, verifyAppend: log)
            {
            case .Appended:
                let tail    = text?.followsLogTail() orelse false
                let version = .fileWatch.candidate.version
                .reloadCurrentFile()
                .readingState.logAppendVersion = tail ? version : File.Version{}

            case .Modified, .Grew, .Shrank, .Replaced, .Restored:
                .reloadCurrentFile()

            default:
                break
            }

            return
        }

        if evt.timer == .smokeTimer
        {
            .reviewSmokeStep()
            return
        }

        if evt.timer == .loadingTimer
        {
            .stopTimer(ref .loadingTimer)
            .updateLoadingIndicator()
            return
        }

        if evt.timer == .searchTimer
        {
            .stopTimer(ref .searchTimer)
            .searchStep()
            return
        }

        if evt.timer == .searchResults.timer
        {
            .searchResults.tick()
            return
        }

        if evt.timer == .searchBoundsTimer
        {
            .stopTimer(ref .searchBoundsTimer)
            .refreshSearchHighlight()
            return
        }

        if evt.timer == .slideTimer
        {
            .stopTimer(ref .slideTimer)
            .continueSlide()
            return
        }

        if evt.timer == .viewerBarTimer
        {
            .concealViewerBar()
            return
        }

        if evt.timer == .fileLensSearch.timer
        {
            .fileLensSearch.tick(me)
            return
        }

        if evt.timer != .startupTimer
        {
            evt.accepted = false
            return
        }

        .continueStartup()
    }

    // The classification of a queued file ended.
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .fileLensSearch.finish(me, evt)
        {
            return
        }

        if .privacy.scan.claim(evt)
        {
            .privacy.finishScan()
            .refreshHome()
            return
        }

        if .historyCleanup.claim(evt)
        {
            .historyCleanup.finish(me)
            return
        }

        if .contentsProbe.load.claim(evt)
        {
            .contentsProbe.finish(me)
            .refreshExplorerCaption()
            return
        }

        if not .choiceLoad.claim(evt)
        {
            evt.accepted = false
            return
        }

        .continueStartup()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .hideViewerRecent()

        .showPointer()
        if .fullScreen and .isWorkspacePrimary()
        {
            .presentation = {}
            .setFullScreen(false)
        }

        if .isWorkspacePrimary() and not (.workspace?.indexRestart.handedOff orelse false)
        {
            if .workspace
            {
                .workspace.finishSceneRestore(resume: false)
                .workspace.rememberFoldersOnExit()
            }
            else
            {
                .explorer?.rememberRecentFolder()
            }

            catch .saveState()
        }

        .stopSearch()
        .fileLensSearch.close(me)
        .stopLoadingIndicator()
        .stopSlide()
        .stopTimer(ref .privacyTimer)
        .privacy.flush()
        .historyCleanup.task.cancel()
        .historyCleanup.wait()
        .nextPicture.discardPicture()
        .stopTimer(ref .fileWatchTimer)
        .stopTimer(ref .viewerBarTimer)

        for ref set in .pluginIcons
        {
            set.icons.free()
        }

        .stopTimer(ref .startupTimer)
    }

    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind != .Init
        {
            evt.accepted = false
            return
        }

        if .thumbnailMode or not .isWorkspacePrimary()
        {
            return
        }

        catch .app().loadState()
        .applyTheme(.themeIndex)
        .applyLanguage()
        if .workspace and not .workspace.startupWindow.isEmpty()
        {
            .surface?.showNormalAt(.workspace.startupWindow)
        }
        else
        {
            .surface?.constrainPositionToScreen(topLeft: true, margin: 10)
        }

        .refreshHome()
        evt.accepted = true
    }

    mtd impl onSerializeStateEvent(evt: *SerializeStateEvent)
    {
        if not .isWorkspacePrimary()
        {
            return
        }

        if not (.workspace?.automation orelse false)
        {
            .workspace?.serializeScenes(evt.serializer)
        }

        if not evt.serializer.isReading() and .currentSidePanelHost
        {
            let splitter = assume cast(*SplitterCtrl, .currentSidePanelHost.parent)
            for index in splitter.items.count
            {
                let item = unwrap splitter.items[index]
                if item.view == .currentSidePanelHost
                {
                    let width = item.size - .themeMetrics().floating_Inset
                    if .currentSidePanelButton?.id == OutlineToggleId
                    {
                        .leftPanelWidth = width
                    }
                    else
                    {
                        .rightPanelWidth = width
                    }
                }
            }
        }

        if not evt.serializer.isReading()
        {
            .rememberInformationWidth()
            .rememberTextBookmarkSessions()
            .textTabWidth  = Viewers.PlainText.defaultTabWidth()
            .textMonospace = Viewers.PlainText.defaultMonospace()
            .textLogsAtEnd = Viewers.PlainText.opensLogsAtEnd()
            .codeTabWidth  = Viewers.Code.defaultTabWidth()
            if .explorer and .explorer.isLocallyVisible()
            {
                .explorer.rememberView()
            }

            .privacy.track(Viewers.Model.g_ModelMemory.sky)
            for ref path in Viewers.Model.g_ModelMemory.recentSkies
            {
                .privacy.track(deref path)
            }

            .privacy.sanitize()
            .captureResume()
        }

        .privacy.serializeState(evt.serializer)
        catch evt.serializer.serialize("ViewerWindow.textTabWidth", ref me.textTabWidth)
        catch evt.serializer.serialize("ViewerWindow.textMonospace", ref me.textMonospace)
        catch evt.serializer.serialize("ViewerWindow.textLogsAtEnd", ref me.textLogsAtEnd)
        catch evt.serializer.serialize("ViewerWindow.codeTabWidth", ref me.codeTabWidth)
        catch evt.serializer.serialize("ViewerWindow.themeIndex", ref me.themeIndex)
        catch evt.serializer.serialize("ViewerWindow.language", ref me.language)
        catch evt.serializer.serialize("ViewerWindow.onlineMovies", ref me.onlineMovies)
        catch evt.serializer.serialize("ViewerWindow.onlineMusic", ref me.onlineMusic)
        catch evt.serializer.serialize("ViewerWindow.showHiddenItems", ref me.showHiddenItems)
        catch evt.serializer.serialize("ViewerWindow.foldedPlaces", ref me.foldedPlaces)
        catch evt.serializer.serialize("ViewerWindow.leftPanelWidth", ref me.leftPanelWidth)
        catch evt.serializer.serialize("ViewerWindow.rightPanelWidth", ref me.rightPanelWidth)
        catch evt.serializer.serialize("ViewerWindow.informationWidth", ref me.informationWidth)
        catch evt.serializer.serialize("ViewerWindow.informationKept", ref me.informationKept)
        catch evt.serializer.serialize("ViewerWindow.folderSameKind", ref me.folderSameKind)
        catch evt.serializer.serialize("ViewerWindow.playMode", ref me.playMode)
        catch evt.serializer.serialize("ViewerWindow.slideSeconds", ref me.slideSeconds)
        catch evt.serializer.serialize("ViewerWindow.searchMatchCase", ref me.searchMatchCaseOption)
        catch evt.serializer.serialize("ViewerWindow.searchWholeWord", ref me.searchWholeWordOption)
        catch evt.serializer.serialize("ViewerWindow.searchRegularExpression", ref me.searchRegexOption)
        catch evt.serializer.serialize("ViewerWindow.videoSubtitles", ref Viewers.Film.g_SubtitleSettings)
        catch evt.serializer.serialize("ViewerWindow.videoHintUses", ref Viewers.Film.g_PlaybackHintUses)
        catch evt.serializer.serialize("ViewerWindow.movieDetection", ref Viewers.Film.g_MovieDetectionSettings)
        catch evt.serializer.serialize("ViewerWindow.markdown", ref Viewers.MarkdownText.g_ViewerSettings)
        catch evt.serializer.serialize("ViewerWindow.midi", ref Viewers.Midi.g_ViewerSettings)

        catch evt.serializer.serialize("ViewerWindow.optionGroups", ref me.optionGroups)
        if evt.serializer.isReading()
        {
            Viewers.Film.g_MovieDetectionSettings.sanitize()
            if .textTabWidth != 2 and .textTabWidth != 4 and .textTabWidth != 8
            {
                .textTabWidth = 4
            }

            if .codeTabWidth != 2 and .codeTabWidth != 4 and .codeTabWidth != 8
            {
                .codeTabWidth = 4
            }

            Viewers.PlainText.setDefaultTabWidth(.textTabWidth)
            Viewers.PlainText.setDefaultMonospace(.textMonospace)
            Viewers.PlainText.setOpensLogsAtEnd(.textLogsAtEnd)
            Viewers.Code.setDefaultTabWidth(.codeTabWidth)
            .themeIndex = Math.min(.themeIndex, cast(u32, AppearanceTheme.Document))
            if .rightPanelWidth > 0
            {
                .rightPanelWidth = Math.clamp(.rightPanelWidth, RightPanelMinWidth, RightPanelMaxWidth)
            }

            if .leftPanelWidth > 0
            {
                .leftPanelWidth = Math.clamp(.leftPanelWidth, RightPanelMinWidth, RightPanelMaxWidth)
            }

            if .mainSplitter.items.count > 2
            {
                if .rightPanelWidth > 0 and not .informationDocked()
                {
                    let rightWidth = .rightPanelWidth + .themeMetrics().floating_Inset
                    if .mainSplitter.items[2]!.view.isLocallyVisible()
                    {
                        .mainSplitter.setPaneSize(2, rightWidth)
                    }
                    else
                    {
                        .mainSplitter.items[2]!.size = rightWidth
                    }
                }

                if .leftPanelWidth > 0
                {
                    let leftWidth = .leftPanelWidth + .themeMetrics().floating_Inset
                    if .mainSplitter.items[0]!.view.isLocallyVisible()
                    {
                        .mainSplitter.setPaneSize(0, leftWidth)
                    }
                    else
                    {
                        .mainSplitter.items[0]!.size = leftWidth
                    }
                }

                .mainSplitter.sendResizeEvent()
            }

            while .recent.count > RecentCount
            {
                .recent.removeAtOrdered(.recent.count - 1)
            }

            .recentOpened.resize(.recent.count)
            .privacy.sanitize()
            .pruneResume()
            while .exploredFolders.count > FolderHistoryCount
            {
                .exploredFolders.removeBack()
            }

            while .pinnedFolders.count > PinnedFolderCount
            {
                .pinnedFolders.removeBack()
            }

            while .folderHistory.count > FolderHistoryCount
            {
                .folderHistory.removeAtOrdered(.folderHistory.count - 1)
            }

            discard .searchBox.revalidate()
            if cast(u32, .playMode) > cast(u32, Viewer.PlayMode.Shuffle)
            {
                .playMode = .Once
            }

            .slideSeconds = Math.clamp(.slideSeconds, Viewer.SlideMinSeconds, Viewer.SlideMaxSeconds)
            Viewers.MarkdownText.g_ViewerSettings.sanitize()
            Viewers.Midi.g_ViewerSettings.sanitize()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        switch evt.kind
        {
        case .LanguageChanged:
            .retranslate()
            .dropHighlight.setPrompt(appStrings().ui_DropTitle)

        case .ThemeChanged:
            for ref instance in .instances where instance.view and not instance.failureReason.isEmpty()
            {
                assume cast(*ViewerErrorView, instance.view).refreshTheme()
            }

            .refreshArtwork()
            .refreshHome()
            .layoutFloatingParts()

        case .KeyboardLayoutChanged, .ShortcutsChanged, .ChildFocusChanged, .PressedElsewhere:
            break
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onComputeStateEvent(evt: *CommandStateEvent)
    {
        if .computeCommandState(evt)
        {
            return
        }

        var commands = .resolveViewerCommand(evt.id)
        var state    = commands.commandState(evt.id)
        let accepted = state.accepted
        if accepted
        {
            state.base   = evt.base
            state.source = evt.source
            deref evt    = #move state
        }

        evt.accepted = accepted
    }

    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        let arguments = CommandLine.argumentViews(evt.arguments.toSlice())
        if .runWindowCommand(evt.id, arguments.toSlice())
        {
            evt.accepted = true
            return
        }

        var commands = .resolveViewerCommand(evt.id)
        evt.accepted = commands.runCommand(evt.id, arguments.toSlice())
    }
}

impl ViewerWindow
{
    // The floating bar of the viewer's commands, the band an embedded viewer keeps its title in,
    // and the narrowest window.
    const BarHeight = 44.0
    const MinWidth  = 880

    // How long the viewer's commands stay after the pointer last moved.
    const ViewerBarLinger: Time.Duration = 2500_ms

    // The document and its viewer-specific side panel.
    const DocumentMinWidth       = 320.0
    const LeftPanelIndex         = 0
    const DocumentPanelIndex     = 1
    const RightPanelIndex        = 2
    const RightPanelMinWidth     = 220.0
    const RightPanelMaxWidth     = 600.0
    const RightPanelDefaultWidth = 368.0

    // Files the recent list keeps. Long enough to cross a working session, short enough that the
    // list stays something a reader scans rather than searches.
    const RecentCount        = 12_u64
    const FolderHistoryCount = 8_u64
    const PinnedFolderCount  = 6_u64

    // The search group of the floating find bar.
    const SearchFieldWidth          = 180.0
    const SearchNoOptionsFieldWidth = 256.0
    const SearchCountWidth          = 52.0
    const SearchGroupSpacing        = 8.0

    // Search reads the file one chunk at a time. A match that may continue into the next chunk
    // waits for it, so each chunk keeps the query span plus this margin of the one before.
    const SearchChunkSize   = 256 * 1024_u64
    const SearchCarryMargin = 4_u64
    const SearchMatchLimit  = 100_000_u64

    // How often the current match follows a moving or progressively loaded view.
    const SearchBoundsPoll: Time.Duration = 16_ms
    const SearchCancelDelayMicroseconds   = 150_000_u64

    // How long a viewer may keep the window waiting before the activity mark appears, how long the
    // mark then stays once it has, and how often the wait is looked at.
    //
    // A file that arrives inside the delay was never a wait, and the document before it stays on
    // screen for that long anyway: showing the mark would only announce a pause nobody felt. A mark
    // that appears and leaves within one frame is a flicker over the document, so once shown it
    // lingers past the end of the wait. Both thresholds are what keep a fast file change reading as
    // instantaneous.
    const LoadingShowDelayMicroseconds       = 200_000_u64
    const LoadingMinVisibleMicroseconds      = 500_000_u64
    const LoadingPollInterval: Time.Duration = 50_ms

    // In full screen the surface loses its frame and stays above other windows.
    const FullScreenRemovedFlags = SurfaceFlags.LargeCaption |
                                   SurfaceFlags.SmallCaption |
                                   SurfaceFlags.MinimizeButton |
                                   SurfaceFlags.MaximizeButton |
                                   SurfaceFlags.CloseButton |
                                   SurfaceFlags.Border |
                                   SurfaceFlags.Resizable
    const FullScreenAddedFlags = SurfaceFlags.NoShadow | SurfaceFlags.TopMost

    // The smoke review normally gives a viewer `SmokeStepLimit` readiness checks. It shows every
    // viewer for `SmokeMinimumSteps` and ones loading progressively for `SmokeExposureSteps`.
    const SmokeStepLimit     = 300_u32
    const SmokeExposureSteps = 25_u32
    const SmokeMinimumSteps  = 2_u32

    // A cold 3D renderer can spend longer preparing shaders and presenting its first frame.
    const SmokeModelFirstFrameStepLimit = 6_000_u32

    // Rasterizes one glyph of a plugin-owned vector document through this window's renderer.
    //
    // A plugin names the document it embeds and the cell it wants; the frame textures belong to
    // the host, which keeps one set per document and releases them with the window.
    mtd pluginIcon(plugin: *const Viewer.Plugin, size = 0.0)->Icon
    {
        if not plugin.iconAtlas
        {
            return {}
        }

        return .atlasIcon(plugin.iconAtlas, plugin.iconIndex, size ? size : themeRowIconSize(.themeMetrics()))
    }

    mtd scopeIcon(glyph: ViewerIcons, size: f32 = 0)->Icon => .atlasIcon(viewerIcons(), cast(s32, glyph), size ? size : .themeMetrics().menuPopup_IconSize)

    // The title and the Explorer identify a file with the same viewer glyph.
    mtd fileNameIcon(name: string, size: f32)->Icon
    {
        var pluginIndex: u64
        if .index.namePlugin(name, ref pluginIndex)
        {
            let icon = .pluginIcon(ref .index.plugins[pluginIndex], size)
            if icon.isValid()
            {
                return icon
            }
        }

        return .theme().icon(.OpenFile, size)
    }

    private mtd atlasIcon(atlas: *IconAtlas, index: s32, size: f32)->Icon
    {
        for ref set in .pluginIcons where set.atlas == atlas
        {
            return set.icons.icon(index, size, .theme().res.atlasScale)
        }

        let added = .pluginIcons.emplaceInitAddress()
        added.atlas = atlas
        added.icons.setup(.app().renderer, atlas)
        return added.icons.icon(index, size, .theme().res.atlasScale)
    }

    mtd applyTheme(index: u32)
    {
        .themeIndex = Math.min(index, cast(u32, AppearanceTheme.Document))
        let theme = .themeIndex == cast(u32, AppearanceTheme.Document) ? AppearanceTheme.Document : AppearanceThemeValues[.themeIndex]
        .appearanceButton.setAppearanceTheme(theme)
        .layoutFileInfo()
    }

    mtd applyLanguage()
    {
        discard catch .appearanceButton.setAppearanceLanguage(.language)
    }

    // Keeps the few decorative glyphs aligned with the active palette and document kind.
    mtd refreshArtwork()
    {
        let theme       = .theme()
        let metrics     = .themeMetrics()
        let captionSize = metrics.wnd_CaptionButtonGlyph
        let actionSize  = themeActionIconSize(metrics)
        .commandsCaptionButton.button.setIcon(theme.icon(.MainMenu, captionSize))
        .searchPrevious.setIcon(theme.icon(.SearchPrevious, actionSize))
        .searchNext.setIcon(theme.icon(.SearchNext, actionSize))
        .searchCancelButton.setIcon(theme.icon(.Stop, actionSize))
        .refreshSearchPresentation()
        .refreshExplorerCaption()
    }

    mtd refreshExplorerCaption()
    {
        if not .isWorkspaceActive()
        {
            return
        }

        if not .canRefreshCaption()
        {
            return
        }

        // The caption packs visible actions immediately so their glyphs and hit targets move together.
        .privacy.refreshIndicator()
        .refreshReadingTools()
        let text = appStrings()

        .surface?.wnd.showTitle(.showsCaptionTitle())
        .commandsCaptionButton.show(not .fullScreen)
        .windowMenuCaptionButton.show(not .fullScreen)
        .windowMenuCaptionButton.toolTip = text.scene_WindowMenu
        .commandsCaptionButton.toolTip   = Gui.strings().lens_Commands
        if .workspace and .workspace.tabs != null
        {
            .refreshPaneBar()
            .workspace.tabs.layoutTabs()
        }
    }

    // Lays the home out again for the history or theme in force.
    private mtd refreshHome()
    {
        if .isWorkspacePrimary()
        {
            .refreshFolderTrees()
        }

        if .home.isVisible()
        {
            .home.refresh()
        }

        let active = .workspace?.activeDocument() orelse me
        if active != me and active.historyWindow() == me and active.home.isVisible()
        {
            active.home.refresh()
        }

        .explorer?.refreshPlacesPage()
        if let scene = .workspace?.scene()
        {
            for view in scene.views where view.document != me
            {
                view.document?.explorer?.refreshPlacesPage()
            }
        }
    }

    // Saves the regular placement even during full screen. Privacy changes must reach disk
    // immediately without changing the presentation the reader currently sees.
    mtd saveState() fail
    {
        if .thumbnailMode or (.workspace?.automation orelse false)
        {
            return
        }

        if not .isWorkspacePrimary()
        {
            try .workspace!.primary.saveState()
            return
        }

        // Keep the previous session on disk until its paths have been checked.
        if .workspace and .workspace.restoreScan.started
        {
            .workspace.saveAfterRestore = true
            return
        }

        let surface           = unwrap .surface
        let presentation      = surface.state
        let presentationFlags = surface.flags
        defer if .fullScreen
        {
            surface.state = presentation
            surface.flags = presentationFlags
        }

        if .fullScreen
        {
            surface.flags            = .fullScreenRestoreFlags
            surface.position         = .fullScreenRestorePosition
            surface.restoredPosition = .fullScreenRestorePosition
            surface.isMaximized      = .fullScreenWasMaximized
        }

        try .app().saveState()
        .privacy.dirty = false
    }

    // Puts the commands of the active viewer in the floating bar, or empties it.
    mtd updateViewerBar()
        where ends any Application
    {
        // Automatic playback keeps the bar's current visibility and idle timer across the handover.
        let preserveVisibility = .preserveViewerBarOnOpen
        .preserveViewerBarOnOpen = false

        if not .currentCommands or (.usesTimedViewerBar() and not preserveVisibility)
        {
            .stopTimer(ref .viewerBarTimer)
            .viewerBarShown = false
            if .currentCommands and .isWorkspaceActive() and not .thumbnailMode
            {
                .revealViewerBar()
                return
            }
        }

        .layoutViewerBar()
    }

    // Document commands get their own row. Playback transports keep their native
    // overlay and idle behaviour, as does a full-screen presentation.
    mtd reservesViewerBar()->bool => not .fullScreen and .currentView != null and
                                     not (.currentView is Viewers.Film.Panel) and
                                     not (.currentView is Viewers.Sound.Panel) and
                                     not (.currentView is Viewers.Picture.Panel)

    // Whether the viewer's commands may leave the stage.
    mtd concealsViewerBar()->bool => .fullScreen or .usesTimedViewerBar()

    // Whether the viewer's commands leave once the pointer rests, like a video player's.
    mtd usesTimedViewerBar()->bool
    {
        if .currentCommands and .reservesViewerBar()
        {
            return false
        }

        // Nothing stands behind a sound's transport: a single view keeps it on the stage.
        if .currentView is Viewers.Sound.Panel
        {
            return .workspace?.usesCellCaptions() orelse false
        }

        return true
    }

    // The explorer remains the place to return to while a file opened from it is being read.
    mtd canReturnToExplorer()->bool => .isLocationViewer() or
                                       (.explorerActive and
                                        .explorer != null and
                                        not .currentFile.isEmpty() and
                                        not .explorer.isLocallyVisible())

    // Shows the viewer's commands for as long as the pointer keeps moving.
    mtd revealViewerBar()
        where ends any Application
    {
        if not .currentCommands
        {
            return
        }

        .showPointer()
        .viewerBarShown = true
        .layoutViewerBar()
        .stopTimer(ref .viewerBarTimer)
        .viewerBarTimer = .addTimer(ViewerBarLinger)
    }

    // Lets the viewer's commands go when the pointer, keyboard and modal controls have left.
    mtd concealViewerBar()
    {
        .stopTimer(ref .viewerBarTimer)
        let focused  = .focusedWindow()
        let timed    = .usesTimedViewerBar()
        let hovering = not timed and .viewerBar.surfaceRect().contains(.pointerPosition)
        let typing   = focused is EditBox
        let keyboard = (not timed or typing or .app().focusVisible) and .viewerBar.isAncestorOf(focused)
        let captured = .mouseCapture()

        // A popup for the layout or another pane must not keep this viewer's controls awake.
        let popup = .app().isInModalLoop() and
                    (.viewerBar.isOwnerOf(captured) or (.currentView?.isOwnerOf(captured) orelse false))
        let held = hovering or
                   keyboard or
                   .viewerBar.isAncestorOf(captured) or
                   popup or
                   .lens.isOpen()
        if held and .viewerBarShown and .isVisible()
        {
            .viewerBarTimer = .addTimer(ViewerBarLinger)
            return
        }

        .viewerBarShown = false
        .layoutViewerBar()
        if .currentView is Viewers.Film.Panel as film
        {
            film.hideVeils()
        }

        if .fullScreen and ((.workspace?.documentCount() orelse 0) <= 1 or .workspace!.isHoveredDocument(me))
        {
            .setPointerHidden(true)
        }
    }

    // Remembers where the pointer is, and brings the viewer's commands back.
    mtd notePointer(position: Math.Point, moved = false)
        where ends any Application
    {
        if not moved and position == .pointerPosition
        {
            return
        }

        .pointerPosition = position
        .showPointer()
        .revealViewerBar()
    }

    // Hides the system pointer with the resting viewer chrome, then restores it on activity.
    mtd setPointerHidden(hidden: bool)
    {
        .app().setCursorHidden(hidden)
    }

    mtd showPointer()
    {
        .app().setCursorHidden(false)
    }

    // Places the floating bar of the viewer's commands at the foot of the document, as wide as
    // the commands ask and never wider than the document.
    mtd layoutViewerBar()
    {
        let commands = visibleViewerCommands(.currentCommands)
        let compact  = .compactVideoCell()
        let visible  = commands != null and not .compactInformation() and not .shortSearch() and
                       (not .concealsViewerBar() or .viewerBarShown)
        .showViewerOverlay(.viewerBar, visible, animate: commands != null)
        .refreshPaneBar()
        defer
        {
            if .isWorkspaceActive()
            {
                .workspace?.layoutMaximizedHint()
            }
        }

        if not commands
        {
            return
        }

        let metrics = .themeMetrics()
        let area    = .documentArea()
        let inset   = compact or .reservesViewerBar() and area.width < 400 ? metrics.miniBar_Distance : metrics.floating_Inset
        let pad     = .viewerBar.padding
        let room    = Math.max(area.width - 2 * inset - pad.x - pad.z, 0)
        let wanted  = commands.preferredSize.x > 0 ? commands.preferredSize.x : room
        let width   = Math.min(wanted, room)
        let height  = commands.position.height + pad.y + pad.w
        let gap     = .readingLine.isLocallyVisible() or .reservesViewerBar() ? metrics.miniBar_Distance : inset
        let bottom  = area.bottom() + .documentPanel.margin.w - gap
        .viewerBar.setPosition(Math.Rectangle{Math.round(area.horzCenter() - (width + pad.x + pad.z) * 0.5), bottom - height, width + pad.x + pad.z, height}, computeLayout: false)
        commands.dockStyle = .None
        commands.setPosition(Math.Rectangle{pad.x, pad.y, width, commands.position.height}, computeLayout: false)
        commands.applyLayout()
        if .currentView is Viewers.Film.Panel as film
        {
            let top = film.surfaceToLocal({0, .viewerBar.surfaceRect().y}).y
            film.layoutAroundTransport(visible ? Math.max(0, film.clientRect().bottom() - top) : 0)
        }

        if .currentView is Viewers.Sound.Panel as sound
        {
            // A held transport covers the foot of the page for good: the wave stays above it.
            let top = sound.surfaceToLocal({0, .viewerBar.surfaceRect().y}).y
            sound.layoutAroundTransport(.concealsViewerBar() ? 0 : Math.max(0, sound.clientRect().bottom() - top))
        }
    }

    // Returns the rectangle the document takes in the window, below the strip and beside the
    // panels shown with it.
    mtd documentArea()->Math.Rectangle
    {
        var result = .documentPanel.surfaceRect()
        let origin = .surfaceToLocal(Math.Point{result.x, result.y})
        result.x = origin.x
        result.y = origin.y
        return result
    }

    // Places the floating commands and hint, then sizes the reserved search strip.
    mtd layoutFloatingParts()
    {
        .layoutViewerRecent()
        .layoutViewerBar()
        .layoutSearchBar()
        .explorer?.layoutTools()
    }

    mtd traceSearchNavigation()->maybe *Viewers.Trace.Navigation
    {
        if .currentView is Viewers.Trace.Panel as trace
        {
            return trace.navigation
        }

        return null
    }

    private mtd shortSearch()->bool => .searchBar != null and .searchBar.isLocallyVisible() and not .sharedFind() and .clientRect().height < 280

    // A short cell can otherwise leave only the title of the floating sheet visible.
    private mtd compactInformation()->bool => .infoSheet != null and not .infoSheet.docked and
                                              .infoSheet.isLocallyVisible() and .clientRect().height < 360

    // Aligns the query with the active viewer's header or the document's right edge.
    mtd layoutSearchBar()
    {
        // A window that is being destroyed still lays out, and moves nothing.
        if .isPendingDestroy
        {
            return
        }

        if .infoSheet.docked
        {
            .setInformationMargins(.fullScreen or .sharedInformation() ? 0 : .stripInset(), 0)
        }

        let floats       = not .infoSheet.docked
        let sheetMetrics = .themeMetrics()
        let sheetArea    = .documentArea()
        let strip        = .stripInset()
        let sheetTop     = Math.max(sheetArea.y, strip) + sheetMetrics.floating_Inset
        let workBottom   = visibleViewerCommands(.currentCommands) ? Math.min(sheetArea.bottom(), .viewerBar.position.y) : sheetArea.bottom()
        let compactSheet = .compactInformation()
        let foot         = compactSheet ? sheetArea.bottom() + .documentPanel.margin.w : workBottom
        let trim         = compactSheet ? sheetMetrics.floating_Inset - SearchGroupSpacing : 0
        let sheetBottom  = Math.max(.clientRect().bottom() - foot, 0) - trim
        let sheetBase    = sheetTop - trim - Math.max(sheetMetrics.floating_Inset, strip)
        if .isExploring()
        {
            .searchBar.hide()
            if .workspace and .searchBar.parent == .workspace
            {
                .searchBar.setParent(me)
                .searchBar.owner = null
                .workspace.layoutScene()
            }

            .explorer!.layoutTools()
            let header      = .explorer.header.surfaceRect()
            let toolsBottom = .surfaceToLocal(Math.Point{header.x, header.bottom()}).y
            let sheetInset  = Math.max(sheetBase, toolsBottom + sheetMetrics.floating_Inset - Math.max(sheetMetrics.floating_Inset, .stripInset()))
            if floats
            {
                .setInformationMargins(sheetInset, sheetBottom)
            }

            return
        }

        let comparison = .searchShown ? .lineComparison() : null
        let shared     = .sharedFind()
        let wasShared  = .workspace and .searchBar.parent == .workspace
        let parent     = shared ? cast(*Wnd, unwrap .workspace) : comparison ? cast(*Wnd, comparison) : cast(*Wnd, me)
        if .searchBar.parent != parent
        {
            .searchBar.setParent(parent)
            .searchBar.owner = parent == me ? null : me
        }

        if let traceSearch = .traceSearchNavigation() where not comparison
        {
            .searchBar.hide()
            if floats
            {
                .setInformationMargins(sheetBase, sheetBottom)
            }

            // The window owns the shared controls across viewer reloads and transitions.
            let slot   = traceSearch.searchSlot()
            let origin = .surfaceToLocal(traceSearch.localToSurface(Math.Point{slot.x, slot.y}))
            .searchGroup.setParent(me)
            .searchGroup.setPosition({origin.x, origin.y, slot.width, slot.height}, computeLayout: false)
            .searchGroup.show(traceSearch.isVisible())
            .searchGroup.bringToFront()
            if floats and .infoSheet.isLocallyVisible()
            {
                .infoSheet.bringToFront()
            }

            .arrangeSearchControls(slot.width, slot.height, rowY: 0, compact: false, inlineTrace: true)
            return
        }

        .searchGroup.setParent(.searchBar)
        .searchGroup.show()

        let metrics          = .themeMetrics()
        let inset            = shared or sheetArea.width < 560 or .shortSearch() ? SearchGroupSpacing : metrics.floating_Inset
        let height           = themeActionButtonSize(metrics)
        var area             = shared ? .workspace!.clientRect() : comparison ? comparison.captionArea(.workspace!.scene()!.active) : sheetArea
        let pad              = .searchBar.padding
        var sheetBelowSearch = false
        if not comparison and floats and .infoSheet.isLocallyVisible()
        {
            let beside = Math.max(Math.min(area.right(), .infoSheet.position.x - inset) - area.x, 0)
            sheetBelowSearch = beside < 320
            if not sheetBelowSearch
            {
                area.width = beside
            }
        }

        // The tab already identifies the file in a single view. Only a grid needs a target.
        let width         = Math.min(shared ? 620_f32 : 600_f32, Math.max(area.width - 2 * inset, 0))
        var targetWidth   = 0.0_f32
        if shared
        {
            let path = .logicalFile()
            let name = Path.fileName(path) orelse path
            let text = Painter.measureString(name, unwrap .searchTarget.font().regular).width
            targetWidth = Math.min(Math.ceil(text) + 20, Math.min(144.0, Math.max(0, width - 360)))
            .searchTarget.setText(name)
            .searchTarget.toolTip = path
        }

        let innerWidth    = Math.max(width - pad.x - pad.z - targetWidth, 0)
        // Decide after removing the sheet and gutters. Prefer one row in a short grid cell.
        let compact       = innerWidth < 256 or innerWidth < 264 and .clientRect().height >= 360
        let top           = (shared ? .workspace!.stripInset() : comparison ? area.bottom() : strip) + inset * 0.5
        let rowY          = compact ? height + SearchGroupSpacing : 0
        let contentHeight = height + rowY
        let inlineResults = .searchResults.isLocallyVisible() and not .searchResults.projected
        let resultGap     = inlineResults ? metrics.panel_GutterSize : 0
        let available     = Math.max(0, area.bottom() - top - contentHeight - 2 * inset)
        // The match list scrolls. Leave room for the grid and the inspector below it.
        let resultRoom    = shared ? Math.min(available, Math.floor(area.height / 3)) : available
        let resultHeight  = inlineResults ? .searchResults.heightFor(resultRoom) : 0
        let totalHeight   = contentHeight + resultGap + resultHeight + pad.y + pad.w
        let resized       = .searchBar.position.height != totalHeight
        let sheetInset    = Math.max(sheetBase, sheetBelowSearch and .searchBar.isLocallyVisible() ? totalHeight + inset : 0)
        if floats
        {
            .setInformationMargins(sheetInset, sheetBottom)
        }

        // The shared row spans the whole window, including any inspector. Its
        // centre stays put as focus changes or the inspector opens and closes.
        let left = comparison ? area.right() - inset - width : Math.round(area.horzCenter() - width * 0.5)
        .searchBar.setPosition({left, top, width, totalHeight}, computeLayout: false)
        .searchTarget.show(targetWidth > 0)
        if targetWidth > 0
        {
            .searchTarget.setPosition({pad.x, pad.y, Math.max(0, targetWidth - 12), height}, computeLayout: false)
        }

        .searchGroup.setPosition({pad.x + targetWidth, pad.y, innerWidth, contentHeight}, computeLayout: false)
        if inlineResults
        {
            .searchResults.arrange({pad.x, pad.y + contentHeight + resultGap, innerWidth + targetWidth, resultHeight})
        }
        else if .searchResults.projected
        {
            .searchResults.arrangeProjection(.searchBar.surfaceRect().bottom())
        }

        .arrangeSearchControls(innerWidth, height, rowY, compact)
        if shared != wasShared or shared and resized
        {
            .workspace!.layoutScene()
        }

        if .searchBar.isLocallyVisible()
        {
            .searchBar.bringToFront()
            if resized
            {
                .updateDocumentInsets()
                .documentHost.applyLayout()
            }
        }
    }

    private mtd arrangeSearchControls(width, height, rowY: f32, compact: bool, inlineTrace = false)
    {
        let metrics    = .themeMetrics()
        let iconGap    = metrics.action_Gap
        let closeWidth = inlineTrace ? 0 : height + iconGap
        var right      = compact ? width : width - closeWidth
        .searchCloseButton.show(not inlineTrace)
        .searchCloseButton.setPosition({x: width - height, y: 0, width: height, height: height}, computeLayout: false)
        if .searchOptionsButton.isLocallyVisible()
        {
            let options = themeActionButtonSize(metrics)
            right -= options + (compact ? SearchGroupSpacing : iconGap)
            .searchOptionsButton.setPosition({right, rowY, options, height}, computeLayout: false)
        }

        let cancelWidth     = .searchCancelButton.isLocallyVisible() ? height + iconGap : 0
        let navigationWidth = 2 * height + iconGap + cancelWidth
        let showNavigation  = not inlineTrace or width >= navigationWidth + metrics.inspector_LabelWidth
        .searchNavigation.show(showNavigation)
        if showNavigation
        {
            let countText = .searchCountLabel.text()
            let measured  = Painter.measureString(countText, unwrap .searchCountLabel.font().regular).width + SearchGroupSpacing
            let fieldRoom = compact ? 0.0 : 112.0
            let countRoom = right - navigationWidth - 2 * SearchGroupSpacing - fieldRoom
            var count     = Math.min(countRoom, Math.max(SearchCountWidth, measured))
            if count < Math.max(measured, 28) or inlineTrace and (not countText.count or width < count + navigationWidth + metrics.inspector_LabelWidth)
            {
                count = 0
            }

            .searchCountLabel.show(count > 0)
            let navigation = count + navigationWidth
            right -= navigation + SearchGroupSpacing
            .searchNavigation.setPosition({right, rowY, navigation, height}, computeLayout: false)
            .searchCountLabel.setPosition({0, 0, count, height}, computeLayout: false)
            .searchPrevious.setPosition({x: count, y: 0, width: height, height: height}, computeLayout: false)
            .searchNext.setPosition({x: count + height + iconGap, y: 0, width: height, height: height}, computeLayout: false)
            if .searchCancelButton.isLocallyVisible()
            {
                .searchCancelButton.setPosition({x: count + 2 * height + 2 * iconGap,
                                                 y: 0,
                                                 width: height,
                                                 height: height},
                                                computeLayout: false)
            }
        }

        let fieldWidth = compact ? width - height - SearchGroupSpacing : right - (inlineTrace ? 0 : SearchGroupSpacing)
        .searchBox.setPosition({0, 0, Math.max(fieldWidth, 0), height})
        let hint        = .searchPlaceholder.toString()
        let shortHint   = .searchFilterMode ? appStrings().ui_FilterMode : appStrings().ui_SearchMode
        let available   = fieldWidth - height - 12
        let font        = unwrap .searchBox.font().regular
        let fits        = Painter.measureString(hint, font).width <= available
        let placeholder = fits ? hint : Painter.measureString(shortHint, font).width <= available ? shortHint : ""
        if .searchBox.name.text != placeholder
        {
            .searchBox.setPlaceholder(placeholder)
        }
    }

    mtd canPresent(view: *Wnd)->bool
    {
        if .currentView != view
        {
            return false
        }

        let workspace = .workspace
        if not workspace
        {
            return true
        }

        let scene = workspace.scene()
        return workspace.activeDocument() == me and
               (not scene or scene.maximized or (scene.views.count == 1 and not workspace.isTiled()))
    }

    mtd presents(view: *Wnd)->bool
    {
        let root = .workspace?.primary orelse me
        return root.presentation.view == view
    }

    mtd togglePdfPresentation(view: *Viewers.PdfDocument.Panel)->bool
    {
        let root = .workspace?.primary orelse me
        if root.presentation.view == view
        {
            return root.endPresentation()
        }

        if root.presentation.view or not .canPresent(view) or not view.pdfView.pageCount()
        {
            return false
        }

        let pdf  = view.pdfView
        let page = pdf.pageIndex
        root.presentation = {view, wasFullScreen: root.fullScreen, layout: pdf.pageLayout, reading: pdf.readingPosition()}
        root.setFullScreen(true)
        pdf.setPageLayout(.Single)
        pdf.zoomToFit()
        pdf.showPage(page)
        pdf.setFocus()
        return true
    }

    // Shows the slides of a deck full screen, from the slide being read, or leaves that show.
    mtd toggleSlideShow(view: *Viewers.Pptx.Panel)->bool
    {
        let root = .workspace?.primary orelse me
        if root.presentation.view == view
        {
            return root.endPresentation()
        }

        if root.presentation.view or not .canPresent(view) or not view.canStartSlideShow()
        {
            return false
        }

        root.presentation = {view, wasFullScreen: root.fullScreen, textMode: view.textMode, notesMode: view.notesMode}
        root.setFullScreen(true)
        view.beginSlideShow()
        return true
    }

    // Leaves a presentation, including when the window was already full-screen.
    mtd endPresentation()->bool
    {
        let root  = .workspace?.primary orelse me
        let saved = root.presentation
        if not saved.view
        {
            return false
        }

        if saved.wasFullScreen
        {
            root.presentation = {}
            restorePresentation(saved)
        }
        else
        {
            root.setFullScreen(false)
        }

        return true
    }

    // Drops the borrowed pointer before a closing view starts to release its resources.
    mtd retirePresentation(view: *Wnd)
    {
        let root = .workspace?.primary orelse me
        if root.presentation.view != view
        {
            return
        }

        let wasFullScreen = root.presentation.wasFullScreen
        root.presentation = {}
        if not wasFullScreen and not root.isPendingDestroy
        {
            root.setFullScreen(false)
        }
    }

    private func restorePresentation(saved: ViewerPresentation)
    {
        let view = saved.view
        if not view
        {
            return
        }

        if view is Viewers.PdfDocument.Panel as pdf
        {
            pdf.pdfView.setPageLayout(saved.layout)
            discard pdf.pdfView.restoreReadingPosition(saved.reading)
        }
        else if view is Viewers.Pptx.Panel as slides
        {
            slides.endSlideShow(saved.textMode, saved.notesMode)
        }
    }

    // Enters or leaves a borderless monitor-sized presentation without losing the reader's
    // previous window placement or maximized state.
    mtd setFullScreen(enabled: bool)
    {
        let workspace = .workspace
        if workspace and workspace.primary != me
        {
            workspace.primary.setFullScreen(enabled)
            return
        }

        if .fullScreen == enabled
        {
            return
        }

        let stopped = enabled ? ViewerPresentation{} : .presentation
        if not enabled
        {
            .presentation = {}
        }

        let surface = unwrap .surface
        if enabled
        {
            .fullScreenRestorePosition = surface.isMaximized ? surface.restoredPosition : surface.position
            .fullScreenRestoreFlags    = surface.flags
            .fullScreenWasMaximized    = surface.isMaximized
            surface.updateFlags(add: FullScreenAddedFlags, remove: FullScreenRemovedFlags)
        }
        else
        {
            let transitionFlags = FullScreenRemovedFlags | FullScreenAddedFlags
            let flagsToAdd      = .fullScreenRestoreFlags & transitionFlags
            let flagsToRemove   = transitionFlags & ~.fullScreenRestoreFlags
            surface.updateFlags(add: flagsToAdd, remove: flagsToRemove)
        }

        .applyFullScreenPresentation(enabled)
        if workspace and not workspace.isPendingDestroy
        {
            if let scene = workspace.scene()
            {
                for view in scene.views where view.document and view.document != me
                {
                    view.document.applyFullScreenPresentation(enabled)
                }
            }
        }

        // Apply the chrome before changing the native size. Restore directly to the
        // desired state so the window never visits its normal bounds on the way to maximized.
        if enabled
        {
            surface.showNormalAt(Env.monitorForRectangle(.fullScreenRestorePosition).physicalBounds)
        }
        else if .fullScreenWasMaximized
        {
            surface.showMaximized(.fullScreenRestorePosition)
        }
        else
        {
            surface.showNormalAt(.fullScreenRestorePosition)
        }

        if workspace and not workspace.isPendingDestroy
        {
            workspace.layoutScene()
        }
        else
        {
            .applyLayout()
            .layoutFloatingParts()
        }

        restorePresentation(stopped)
    }

    // Updates a document's chrome for the presentation of its shared window.
    mtd applyFullScreenPresentation(enabled: bool)
    {
        if .fullScreen == enabled
        {
            return
        }

        .fullScreen = enabled
        .documentPanel.backgroundStyle = .View
        if enabled
        {
            .readingLine.show(.hasCellFooter())
            .mainSplitter.setPaneVisible(LeftPanelIndex, false)
            .placeInformation()
        }
        else
        {
            .readingLine.show(.hasCellFooter() or .readingLine.hasContent() and .canShowReadingLine() and not .isEdgeToEdge())
            if .currentSidePanelButton and .currentSidePanelButton.id == OutlineToggleId
            {
                .mainSplitter.items[LeftPanelIndex]!.view = .currentSidePanelHost orelse .outlinePanelPlaceholder
                .mainSplitter.items[LeftPanelIndex]!.view.show(.currentSidePanelButton.isChecked)
                .mainSplitter.setPaneVisible(LeftPanelIndex, .currentSidePanelButton.isChecked)
            }

            .placeInformation()
        }

        .updateDocumentInsets()
        .refreshExplorerCaption()
        .refreshReadingAppearance()
    }

    mtd isWorkspacePrimary()->bool => not .workspace or .workspace.primary == null or .workspace.primary == me

    // All home pages read the workspace's history.
    mtd historyWindow()->*ViewerWindow => .workspace?.primary orelse me

    mtd acceptsViewCommands()->bool => not (.workspace?.focusOnGrid orelse false)

    mtd isWorkspaceActive()->bool => not .workspace or .workspace.primary == null or .workspace.activeDocument() == me

    mtd canRefreshCaption()->bool
        => .isWorkspaceActive() and not (.workspace?.sceneCaptionPending orelse false)

    mtd captionDocument()->*ViewerWindow
    {
        if .workspace and .workspace.primary != null
        {
            return .workspace.activeDocument()
        }

        return me
    }

    // Builds the main window around the viewer registry `index`: the document
    // and the parts floating over it, then the lens that reaches every command.
    func create(parent: *Wnd, index: #move ViewerPluginRegistry, workspace: maybe *ViewerWorkspace = null)->*ViewerWindow
    {
        let result = Wnd.create!{ViewerWindow}(parent, "scope.main")
        result.workspace = workspace
        if not workspace
        {
            result.surface!.setView(result)
        }

        result.surface!.minSize = {MinWidth, 420}
        result.backgroundStyle  = .Application
        result.index            = #move index
        result.language         = Gui.ReferenceLanguage
        if result.isWorkspacePrimary()
        {
            result.index.attachTo(result.app())
        }

        if result.isWorkspacePrimary()
        {
            result.surface.wnd.captionActionMinWidth = Viewer.ReadingCellSize

            // The Commands menu comes first after the mark: every other leading action follows it.
            with result.commandsCaptionButton = CaptionButton.createLeading(result.surface, .MainMenu)
            {
                .sigPressed += func|window = result|(_) { window.openCommandMenu() }
            }

            // Trailing actions are registered from the window controls toward the title.
            result.createAppearanceChrome()
            with result.windowMenuCaptionButton = CaptionButton.create(result.surface, .Settings, "scope.window.menu")
            {
                .sigPressed     += func|window = result|(_) { window.captionDocument().showWindowMenu() }
                .sigPopupClosed += func|window = result|(_) { window.recentPopupOwner?.viewerRecentClosed() }
            }
        }
        else
        {
            let primary = workspace!.primary
            result.windowMenuCaptionButton = primary.windowMenuCaptionButton
            result.commandsCaptionButton   = primary.commandsCaptionButton
            result.appearanceButton        = primary.appearanceButton
        }

        with result.mainSplitter = SplitterCtrl.create(result)
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .flags           = .HideDividers
            .hookOnEvent     = func|window = result|(_, evt)
            {
                if evt is PaintEvent as paint where window.currentSidePanelButton?.id == OutlineToggleId and
                                                    (window.currentSidePanelHost?.isVisible() orelse false)
                {
                    // The grip still handles the cursor and dragging. Only the reading ground crosses it.
                    if paint.kind == .After
                    {
                        return true
                    }

                    if paint.kind == .Content and window.currentView
                    {
                        let host   = window.documentHost.position
                        let body   = window.documentPanel.position
                        let ground = window.currentView.themeColors().view_Bk
                        paint.paintContext.painter.fillRect({0, host.y + body.y, host.x, body.height}, ground)
                    }
                }

                return false
            }
        }

        result.createDocumentPanel()
        result.createSearchBar()
        result.createViewerBar()
        result.createSheet()
        result.dropHighlight = FileDropHighlight.create(result, appStrings().ui_DropTitle, "scope.drop.highlight")
        result.createLens()
        result.privacy.window = result
        if result.isWorkspacePrimary() {}

        result.privacyTimer = result.addTimer(250_ms)
        result.hookChildEvents()

        if result.isWorkspacePrimary()
        {
            result.applyLanguage()
        }

        result.refreshArtwork()
        result.updateViewerBar()
        result.updateDocumentInsets()
        result.applyLayout()
        result.layoutFloatingParts()
        return result
    }

    // Creates the about box with the product identity and the list of supported viewers. `version`
    // replaces the running compiler's version when given.
    mtd createAboutDialog(buildDate: Time.DateTime, version: maybe string = null)->*AboutDlg
    {
        let liveVersion = Format.toString("%.%.%", #swcversion, #swcrevision, #swcbuildnum)

        with var about: ApplicationAboutDlgParams
        {
            .productName     = ProductName
            .version         = version orelse liveVersion.toString()
            .buildDate       = buildDate
            .sourceUrl       = "https://github.com/swag-lang/swc/tree/master/apps/modules/swagscope"
            .copyrightHolder = "Christophe Beaudet"
        }

        // The registry remains the source of the compact capability line, but extension details
        // stay out of the identity box: the viewer names communicate the supported content
        // families without turning About into a file-association inventory.
        let dialog = AboutDlg.createApplication(unwrap .surface, about)
        dialog.addSection(appStrings().ui_AboutViewers, .aboutViewerList())
        const TmdbLogo = #include("../datas/tmdb.svg")
        let logoDrawing = expect Svg.Drawing.parse(Swag.makeString(TmdbLogo.buffer, TmdbLogo.count))
        dialog.addSectionImage(logoDrawing.rasterize(138, 100), 138, 100)
        dialog.addSection("TMDB / Apple / Wikipedia / Wikidata", appStrings().ui_AboutWikiNotice)
        return dialog
    }

    // Opens the command menu of the document in the caption under the Commands glyph: the
    // families of its lens, with their current state. `Ctrl Space` still opens the lens itself.
    mtd openCommandMenu()
    {
        let document = .captionDocument()
        let menu = document.lens.createCommandMenu()
        let text = appStrings()
        let gui  = Gui.strings()
        let size = .themeMetrics().menuPopup_IconSize
        for family in menu.items where family and family.popup != null
        {
            let name = family.name.text
            if name == text.lens_File            { family.icon = .theme().icon(.File, size) }
            else if name == text.scene_SceneList { family.icon = .theme().icon(.Duplicate, size) }
            else if name == text.lens_View       { family.icon = .theme().icon(.Eye, size) }
            else if name == text.lens_Find       { family.icon = .theme().icon(.Search, size) }
            else if name == text.lens_Folder     { family.icon = .theme().icon(.Folder, size) }
            else if name == text.lens_Playback   { family.icon = .theme().icon(.Play, size) }
            else if name == gui.lens_Application { family.icon = .theme().icon(.Settings, size) }

            for group in family.popup.items where group and group.popup != null
            {
                let title = group.name.text
                if title == text.scene_Layout          { group.icon = .theme().icon(.Grid, size) }
                else if title == text.menu_ThisFile    { group.icon = .theme().icon(.File, size) }
                else if title == text.scene_Transport  { group.icon = .theme().icon(.Link, size) }
                else if title == gui.appearance_Theme  { group.icon = .theme().icon(.Appearance, size) }
                else if title == gui.appearance_Language { group.icon = .scopeIcon(.Html, size) }
            }
        }

        discard menu.doModal(ref .commandsCaptionButton.button, autoDestroy: true)
    }

    // Opens the standard product identity and provenance dialog.
    mtd showAbout()
    {
        const BuildDate = #run Time.DateTime.now()
        discard .createAboutDialog(BuildDate).doModal()
    }

    // Returns every registered viewer name in selection order, as one compact capability line.
    //
    // The names carry the content families without repeating the registry's extension inventory.
    // The line is an inline markup sentence, as an about section expects.
    mtd const aboutViewerList()->String
    {
        var result: #returntype
        for plugin in .index.plugins
        {
            // The no-break spaces keep each separator with the name before it, so a line never
            // opens on one.
            if not result.isEmpty()
            {
                result += "\u00A0\u00A0·  "
            }

            result += Format.toString("<b>%</b>", RichString.escape(plugin.displayName()))
        }

        return result
    }

    // Returns the window of the active viewer that owns the keyboard, or the viewer itself when
    // it declares no traversal stop. A composite stop hands out its focus delegate, which is
    // the window that actually reads the keys.
    mtd viewerFocusTarget()->maybe *Wnd
    {
        let view = .currentView
        if not view
        {
            return null
        }

        let order = FocusOrder.collect(view)
        let stop  = order.stops.isEmpty() ? view : order.stops[0]
        return stop.focusTarget()
    }

    // Routes playback keys before a focused child can consume them. One physical press toggles
    // once even when the operating system emits repeated pressed transitions while it is held.
    mtd routePlaybackKey(evt: *KeyEvent)->bool
    {
        if .forwardingViewerKey
        {
            return false
        }

        if evt.kind == .Pressed and
           evt.key == .Tab and
           not evt.modifiers.has(.Control) and
           .usesTimedViewerBar()
        {
            .revealViewerBar()
            return false
        }

        let arrowKey  = evt.key == .Left or evt.key == .Right
        let rateStep  = evt.modifiers == .Shift and arrowKey
        let frameStep = evt.modifiers == .Control and arrowKey
        let timeJump  = evt.modifiers == .Control and evt.key == .G
        if evt.modifiers != .None and not rateStep and not frameStep and not timeJump
        {
            return false
        }

        let toggle = evt.key == .Space or evt.key == .MediaPlayPause
        if toggle and evt.kind == .Released
        {
            let handled = .playPauseKeyDown
            .playPauseKeyDown = false
            return handled
        }

        if evt.kind != .Pressed or .lens.isOpen()
        {
            return false
        }

        let editing = evt.target is EditBox or .focusedWindow() is EditBox
        if editing and evt.key != .MediaPlayPause and evt.key != .MediaStop and evt.key != .VolumeMute
        {
            return false
        }

        if .activeChoiceIndex >= .choices.count
        {
            return false
        }

        let key = .choices[.activeChoiceIndex].key.toString()
        let playbackViewer = key == "video" or key == "sound" or key == "image"
        if not playbackViewer
        {
            return false
        }

        if rateStep and key == "sound"
        {
            return .forwardKeyToViewer(evt, skipFocused: false, takeFocus: false)
        }

        if rateStep or frameStep or timeJump
        {
            if key != "video"
            {
                return false
            }

            return .forwardKeyToViewer(evt, skipFocused: false, takeFocus: false)
        }

        if toggle
        {
            if .playPauseKeyDown
            {
                return true
            }

            let handled = .forwardKeyToViewer(evt, skipFocused: false, takeFocus: false)
            .playPauseKeyDown = handled
            if handled and .usesTimedViewerBar()
            {
                .revealViewerBar()
            }

            return handled
        }

        if evt.key != .MediaStop and evt.key != .VolumeMute and evt.key != .M
        {
            return false
        }

        return .forwardKeyToViewer(evt, skipFocused: false, takeFocus: false)
    }

    // Offers a key the window received to the active viewer, unless the viewer already declined it,
    // and returns whether the viewer accepted it. `takeFocus` gives the keyboard to a viewer that
    // accepted the key.
    private mtd forwardKeyToViewer(evt: *KeyEvent, skipFocused = true, takeFocus = true)->bool
    {
        let target = .viewerFocusTarget()
        if not target
        {
            return false
        }

        // A key the viewer's key owner already saw and declined must not be offered twice.
        let focused = .focusedWindow()
        if skipFocused and focused and (focused == target or target.isOwnerOf(focused))
        {
            return false
        }

        let view = .currentView
        var copy = KeyEvent{kind: evt.kind, key: evt.key, modifiers: evt.modifiers}
        .forwardingViewerKey = true
        defer .forwardingViewerKey = false
        target.sendEvent(ref copy)

        // A declined key bubbles back here and navigates to another file, which destroys the
        // viewer the key was offered to; only a viewer that is still showing takes the keyboard.
        if takeFocus and
           copy.accepted and
           .currentView == view and
           target.focusPolicy != .None
        {
            target.setFocus()
        }

        return copy.accepted
    }

    // Applies the current language to the window's own texts and tooltips, to failure views, and to
    // the empty state when no file is open.
    mtd retranslate()
    {
        let texts = appStrings()
        .refreshTitle()
        .searchPrevious.toolTip     = texts.ui_SearchPrevious
        .searchNext.toolTip         = texts.ui_SearchNext
        .searchCancelButton.toolTip = texts.ui_SearchCancel
        .refreshExplorerCaption()
        .searchOptionsButton.toolTip = texts.ui_SearchOptions
        .searchCloseButton.toolTip   = texts.ui_CloseSearch
        .searchResults.retranslate()
        .refreshReadingTools()
        .refreshSearchPresentation()
        .refreshSearchReadout()
        .loadingOverlay.retranslate()
        for ref instance in .instances where instance.view and not instance.failureReason.isEmpty()
        {
            assume cast(*ViewerErrorView, instance.view).retranslate(me)
        }

        if .currentFile.isEmpty() and .home.isVisible()
        {
            .home.retranslate()
        }

        if .infoSheet.isLocallyVisible()
        {
            .refreshInformation()
        }

        .invalidate()
    }

    // Names what the window shows in its title: the open file, followed by the viewer when the
    // reader chose another than the one the file opens in; the explored folder; or the product.
    mtd refreshTitle()
    {
        let surface = .surface
        if not surface
        {
            return
        }

        if not .canRefreshCaption()
        {
            return
        }

        .refreshExplorerCaption()

        let scene = .workspace?.scene()
        if scene and scene.views.count > 1
        {
            surface.setTitle(.workspace!.sceneName(scene))
            return
        }

        if .isExploring()
        {
            let explorer = unwrap .explorer
            if explorer.showingPlaces()
            {
                surface.setTitle(appStrings().home_Places)
                return
            }

            let path = explorer.listingMatchesRequest ? explorer.listing.path.toString() : explorer.requested.toString()
            surface.setTitle(Path.fileName(path) orelse path)
            return
        }

        if .isLocationViewer()
        {
            surface.setTitle(.index.locationPlugin(.locationRequest.key)!.plugin.name())
            return
        }

        if .currentFile.isEmpty()
        {
            surface.setTitle(ProductName)
            return
        }

        let path = .logicalFile()
        var title: String = Path.fileName(path) orelse path
        if .activeChoiceIndex > 0 and .activeChoiceIndex < .choices.count
        {
            title += " · "
            title += .index.plugins[.choices[.activeChoiceIndex].pluginIndex].displayName()
        }

        surface.setTitle(title)
    }
}

impl ViewerWindow
{
    // Enters exploration explicitly; opening one ordinary file never creates an explorer.
    mtd exploreFolder()
    {
        if .explorerActive and
           .explorer and
           not .explorer.isLocallyVisible() and
           .explorer.displayPath(.currentFile) != .currentFile.toString()
        {
            .closeFile()
            return
        }

        if not .currentFile.isEmpty()
        {
            let folder = Path.directoryName(.currentFile) orelse ""
            if folder.count
            {
                if .explorerActive and .explorer and .explorer.listing.path == folder
                {
                    .closeFile()
                }
                else
                {
                    .openExplorer(folder)
                }
            }

            return
        }

        let folder = .selectExplorerFolder()
        if not folder.isEmpty()
        {
            .openExplorer(folder)
        }
    }

    mtd selectExplorerFolder(initialFolder: string = "")->String
    {
        with var options: FileDlgOptions
        {
            .mode          = .SelectFolder
            .initialFolder = initialFolder
            .state         = ref me.fileDlgState
        }

        let dialog = FileDlg.create(unwrap .surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return {}
        }

        return dialog.selectedPath()
    }

    mtd openExplorer(path: string, restore: maybe *const ExplorerFolderState = null, history: maybe *const NavigationHistory = null, keepLocation = false, tree = false)
    {
        .hideViewerRecent()
        .viewerRecentArchive.clear()

        // Own the path before retiring the viewer whose currentFile may have supplied it.
        let source = String.from(path)
        if .workspace?.primary == me
        {
            .workspace?.adoptPrimary(source)
        }

        .workspace?.fillVacancy(me, source)
        if .isWorkspaceActive()
        {
            .surface?.clearFocus()
        }

        let back     = .currentView != null
        let entering = not (.explorer?.isLocallyVisible() orelse false)
        if not .explorer
        {
            .explorer = Explorer.create(.documentPanel, me)
            .explorer.hide(keepActivities: true)
            if tree
            {
                .explorer.setTreeMode(true)
            }
        }

        if history
        {
            .explorer.history = deref history
        }

        .explorerActive = true
        if not source.isEmpty()
        {
            .privacy.track(source)
        }

        if not keepLocation
        {
            .closeFile(forExplorer: true)
        }

        .leavePage(.home, .home.painted)
        .hideFolderCard()
        .searchBox.setText(.explorer.filter.text(), notify: false)
        .explorer.setShown(true)
        if entering and (.pageLeft or back)
        {
            .enterPage(.explorer, back)
        }

        if source.isEmpty() or (history and explorerHistoryShowsPlaces(history))
        {
            .explorer.requested = source
            .workspace?.updateDocumentPath(me, source)
            .explorer.showPlaces(remember: not history)
        }
        else
        {
            let folder = restore and Path.equals(restore.path, source) ? restore.folder.toString() : ""
            .explorer.navigate(source, folder, remember: not history, restore: restore)
        }

        .workspace?.updateMedia()
        if .isWorkspaceActive()
        {
            .surface?.clearFocus()
        }

        .refreshTitle()
        .applyLayout()
        .restoreInformation()
    }
}

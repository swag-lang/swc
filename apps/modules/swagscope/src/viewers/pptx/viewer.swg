#global internal
#global namespace Viewers.Pptx

using Core, Gui, Pixel

private struct FirstSlideReadyEvent
{
    using event: Event
    page:        SlidePage
    size:        Math.Point
}

impl IEvent for FirstSlideReadyEvent {}

// Offers a presentation's slides before the generic ZIP package structure.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "pptx"
        .staticName   = "Presentation"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Pptx)
        .create       = ref createViewer
        .smokeFixture = "pptx/sample.pptx"
        .thumbnail    = ref loadThumbnail
        .addSelectors(".pptx;.ppsx;.pptm;.ppt;.pps;.pot;.potx;.potm")
    }

    return result
}

// Fits one authored slide to the reading surface; a text mode retains the accessible reading order.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    presentation:      Presentation
    decoding:          Viewer.BackgroundLoad!{Array!{DecodedSlide}}     // The deferred slides being read.
    requested:         Array!{u64}     // The slides that `decoding` reads, in that order.
    decodingStale:     u32             // Set when the reader moved on, so the worker stops after its slide.
    decodedBytes:      u64
    cache:             SlideCache
    drawingMode:       bool
    load:              Viewer.BackgroundLoad!{Presentation}
    earlySlideVisible: bool
    services:          Viewer.HostServices
    view:              maybe *HtmlView
    fittedView:        bool     // `view` keeps the proportions of a slide.
    slide:             u64 = Swag.U64.Max
    textMode:          bool
    notesMode:         bool
    presenting:        bool     // The deck is shown full screen, one slide at a time.
    slideShowButton:   maybe *IconButton
    searchCache:       SlideCache     // Serves the search worker.
    search:            DocumentSearch
    marked:            Viewer.SearchMatch     // The match shown on its slide; without a length there is none.
    using navigation:  DocumentPageNavigation
    previews:          Array!{Layer}

    using steps: Viewer.PageSteps
    edges:       Viewer.PageEdges

    late
    {
        status:     *Label
        slideLabel: *IconButton
        outline:    *DocumentOutline
    }
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.pptx.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .search.stop()
        .clearPreviews()
    }

    mtd impl onThemeEvent(evt: *ThemeEvent)
    {
        .clearPreviews()
        .wnd.IWnd.onThemeEvent(evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .search.claim(evt)
        {
            return
        }

        if .decoding.claim(evt)
        {
            if .receiveSlides()
            {
                .buildSlide()
                .services.loadingChanged(me)
            }

            .requestSlides()
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        let cancelled = .load.task.isCancelled()
        let failure   = .load.finishDiagnostic(ref .presentation)
        .earlySlideVisible = false
        if cancelled
        {
            return
        }

        if failure.kind != .None
        {
            .services.failed(me, ref failure)
            return
        }

        var hasTitles = false
        var headings: Array!{DocumentHeading}
        for page, index in .presentation.slides
        {
            hasTitles = hasTitles or not page.title.isEmpty()
            let title = page.title.isEmpty() ? Format.toString(.pageTitle(), index + 1) : page.title
            headings.add(DocumentHeading{title, 1, index})
        }

        // A deck without named slides opens directly to its visual index.
        if not hasTitles
        {
            headings.clear()
        }

        .decodedBytes = 0
        for ref page in .presentation.slides where not page.deferred
        {
            .decodedBytes += page.contentBytes()
        }

        .outline.publish(headings.toSlice())
        .clearPreviews()
        .navigation.pageCount   = .presentation.slides.count
        .navigation.slideAspect = .presentation.width / .presentation.height
        .previews.resize(.presentation.slides.count)
        .setNavigationMode(not hasTitles)
        .openSearch()
        .showSlide(0)
        .outline.markReading(.slide)
        .refreshNavigation()
        .services.loadingChanged(me)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .layoutSlide()
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .handleKey(evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .translateNavigation(.pageCollectionName(), texts().ui_Titles)
            if .notesMode
            {
                .changeReading()
            }
            else
            {
                .refreshNavigation()
            }
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

private impl Panel
{
    mtd const pageTitle()->string          => .drawingMode ? texts().ui_Page : texts().ui_Slide
    mtd const pageCollectionName()->string => .drawingMode ? texts().ui_Pages : texts().ui_Thumbnails
    mtd const pagePreviousName()->string   => .drawingMode ? texts().ui_PreviousPage : texts().ui_Previous
    mtd const pageNextName()->string       => .drawingMode ? texts().ui_NextPage : texts().ui_Next
    mtd const pageShowName()->string       => .drawingMode ? texts().ui_ShowPages : texts().ui_ShowSlides
    mtd const pageReadTextName()->string   => .drawingMode ? texts().ui_ReadPageText : texts().ui_ReadText
    mtd const documentName()->string       => .drawingMode ? texts().ui_Drawing : texts().ui_Name

    internal mtd retire()->bool
    {
        maybeViewerWindowFor(me)?.retirePresentation(me)
        let opened   = .load.retire()
        let decoded  = .decoding.retire()
        let searched = .search.retire()
        return opened and decoded and searched
    }

    // Whether the open slide still waits for its content.
    internal mtd isLoading()->bool
    {
        return .load.isPending() or
               (.decoding.isPending() and
                .slide < .presentation.slides.count and
                .presentation.slides[.slide].deferred)
    }

    mtd refreshNavigation()
    {
        let count = .presentation.slides.count
        if .steps.updateSteps(.slide, count)
        {
            .services.chromeChanged(me)
        }

        .refreshSlideShowButton()
        .previousButton.toolTip = .pagePreviousName()
        .nextButton.toolTip     = .pageNextName()
        if .slide >= count
        {
            return
        }

        var detail = String.from(.documentName())
        if .notesMode
        {
            detail += Format.toString(" · %", texts().ui_NotesMode)
        }
        else if .textMode
        {
            detail += Format.toString(" · %", texts().ui_TextMode)
        }
        else if .presentation.slides[.slide].simplified or .presentation.slides[.slide].omittedImages
        {
            let page      = ref .presentation.slides[.slide]
            let omissions = describeOmissions(page.omissions | (page.omittedImages ? SlideOmission.Picture : 0))
            detail += Format.toString(" · %", texts().ui_Simplified)
            if not omissions.isEmpty()
            {
                detail += Format.toString(" (%)", omissions)
            }
        }

        .services.showDetails(me, detail)
    }

    // Whether the deck has slides that a slide show can start from.
    internal mtd const canStartSlideShow()->bool =>
        not .drawingMode and not .load.isPending() and .slide < .presentation.slides.count

    // Shows the slides alone, whatever was being read: the window keeps that reading to restore it.
    internal mtd beginSlideShow()
    {
        .presenting = true
        if .textMode or .notesMode
        {
            .textMode  = false
            .notesMode = false
            .changeReading()
        }

        .layoutSlide()
        .refreshSlideShowButton()
        .setFocus()
    }

    // Returns to the reading that the show started from, on the slide the show reached.
    internal mtd endSlideShow(textMode, notesMode: bool)
    {
        .presenting = false
        if textMode or notesMode
        {
            .textMode  = textMode
            .notesMode = notesMode
            .changeReading()
        }

        .layoutSlide()
        .refreshSlideShowButton()
        .setFocus()
    }

    mtd refreshSlideShowButton()
    {
        let button = .slideShowButton
        if not button
        {
            return
        }

        button.setIcon(.theme().icon(.presenting ? .ExitFullScreen : .FullScreen, themeActionIconSize(.themeMetrics())))
        button.setToolTip(.presenting ? texts().ui_LeaveSlideShow : texts().ui_SlideShow,
                          Input.formatKeyShortcut(.Control | .Shift, .P))
        button.enable(.presenting or .canStartSlideShow())

        // A single slide brings no command bar over the document: the lens and the keys still show it.
        button.show(.presentation.slides.count > 1)
    }

    mtd toggleSlideShow()
    {
        discard (maybeViewerWindowFor(me)?.toggleSlideShow(me) orelse false)
    }

    internal mtd showSlide(index: u64)
    {
        if index >= .presentation.slides.count or (index == .slide and .view)
        {
            return
        }

        .slide = index
        if .presentation.slides[index].deferred
        {
            // The previous slide stays on screen until the worker has read this one.
            Atomic.set(ref .decodingStale, 1)
            .refreshNavigation()
            .services.loadingChanged(me)
        }
        else
        {
            .buildSlide()
        }

        .outline.markReading(index)
        .navigation.currentPage = index
        if .gallery.isVisible()
        {
            .gallery.revealCurrentPage()
        }

        .requestSlides()
    }

    internal mtd turn(direction: s32)
    {
        if .steps.canTurn(direction)
        {
            .showSlide(direction < 0 ? .slide - 1 : .slide + 1)
        }
    }

    mtd showBoundary(direction: s32)
    {
        if .steps.canTurn(direction)
        {
            .showSlide(direction < 0 ? 0 : .presentation.slides.count - 1)
        }
    }

    internal mtd setTextMode(enabled: bool)
    {
        if .textMode == enabled and not .notesMode
        {
            return
        }

        .textMode  = enabled
        .notesMode = false
        .changeReading()
    }

    internal mtd showNotes()
    {
        if .notesMode
        {
            return
        }

        .notesMode = true
        .textMode  = false
        .changeReading()
    }

    // Shows the deck in a new reading mode, whose words are the ones a search finds.
    mtd changeReading()
    {
        .rebuildSlide()
        if not .load.isPending()
        {
            .openSearch()
            .services.searchChanged(me)
        }
    }

    // Shows the open slide again in the current reading mode, once its content is there.
    mtd rebuildSlide()
    {
        if .slide < .presentation.slides.count and not .presentation.slides[.slide].deferred
        {
            .buildSlide()
        }
    }

    mtd buildSlide()
    {
        .view?.hide()
        .view?.destroy()
        let reading = .reading()
        let page    = ref .presentation.slides[.slide]
        var style   = HtmlStyle.theme()
        .fittedView = reading.isFitted(page)
        if .fittedView
        {
            style.followTheme = false
        }
        else
        {
            style.maxContentWidth = 680
            style.bodyFontSize    = 18
        }

        with .view = HtmlView.createText(me, reading.html(page, .slide), style)
        {
            .dockStyle = .None
        }

        .status.hide()
        .layoutSlide()
        .refreshNavigation()
        if .marked.length and .marked.major == .slide
        {
            discard .view.revealText(.marked.offset, .marked.length)
        }
    }

    mtd layoutSlide()
    {
        let view = .view
        if not view or .slide >= .presentation.slides.count
        {
            return
        }

        let inset      = .presenting ? 0.0 : .themeMetrics().floating_Inset
        let top        = .presenting ? 0.0 : .stripInset() + inset
        let area       = .clientRect()
        let roomWidth  = Math.max(area.width - 2 * inset, 1)
        let roomHeight = Math.max(area.height - top - inset, 1)
        var bounds     = Math.Rectangle{inset, top, roomWidth, roomHeight}
        if .fittedView
        {
            let scale = Math.min(roomWidth / .presentation.width, roomHeight / .presentation.height)
            bounds.width  = Math.round(.presentation.width * scale)
            bounds.height = Math.round(.presentation.height * scale)
            bounds.x      += Math.round((roomWidth - bounds.width) * 0.5)
            bounds.y      += Math.round((roomHeight - bounds.height) * 0.5)
        }

        view.setPosition(bounds, computeLayout: false)
        view.applyLayout()
    }

    // Returns the slide as shown, in surface coordinates: the margins beside it turn the slides.
    internal mtd pageBounds()->Math.Rectangle => .view ? .view.surfaceRect() : {}

    mtd handleKey(key: *const KeyEvent)->bool
    {
        if key.kind != .Pressed
        {
            return false
        }

        if key.modifiers == (.Control | .Shift) and key.key == .P and not .drawingMode
        {
            .sendCommandEvent("scope.pptx.presentation")
            return true
        }

        // A slide show also turns with the keys of a remote control and of any slide program.
        if .presenting and key.modifiers == .None
        {
            switch key.key
            {
            case .Right, .Down, .PageDown, .Space, .Return: .steps.turn(1)
            case .Left, .Up, .PageUp, .Back:                .steps.turn(-1)
            case .Home:                                     .sendCommandEvent("scope.pptx.first")
            case .End:                                      .sendCommandEvent("scope.pptx.last")
            default:                                        return false
            }

            return true
        }

        let direction = Viewer.pageKeyDirection(key)
        if direction
        {
            .steps.turn(direction)
            return true
        }

        if key.modifiers != .None and key.modifiers != .Control
        {
            return false
        }

        switch key.key
        {
        case .PageUp:                               .steps.turn(-1)
        case .PageDown:                             .steps.turn(1)
        case .Home where key.modifiers == .Control: .sendCommandEvent("scope.pptx.first")
        case .End where key.modifiers == .Control:  .sendCommandEvent("scope.pptx.last")
        default:                                    return false
        }

        return true
    }

    mtd describeLens(entries: *Viewer.LensEntries)
    {
        let strings        = texts()
        let canTurnBack    = .steps.canTurn(-1)
        let canTurnForward = .steps.canTurn(1)
        .steps.addPageJump(entries)
        .steps.addPageTurn(entries, -1, .pagePreviousName(), {.Control, .PageUp})
        .steps.addPageTurn(entries, 1, .pageNextName(), {.Control, .PageDown})
        entries.add(.drawingMode ? strings.ui_FirstPage : strings.ui_First, .ChevronUp, func|view = me|() { view.showBoundary(-1) }, disabled: not canTurnBack, defaultKey: {modifiers: .Control, key: .Home}, bindId: "scope.pptx.first")
        entries.add(.drawingMode ? strings.ui_LastPage : strings.ui_Last, .ChevronDown, func|view = me|() { view.showBoundary(1) }, disabled: not canTurnForward, defaultKey: {modifiers: .Control, key: .End}, bindId: "scope.pptx.last")
        entries.add(.drawingMode ? texts().ui_ShowPages : texts().ui_ShowThumbnails, .Grid, func|view = me|() { view.openPages() }, disabled: .presentation.slides.isEmpty(), bindId: "scope.pptx.thumbnails")
        entries.add(.pageShowName(), .File, func|view = me|() { view.setTextMode(false) }, checked: not .textMode and not .notesMode, bindId: "scope.pptx.showSlides")
        entries.add(.pageReadTextName(), .Wrap, func|view = me|() { view.setTextMode(true) }, checked: .textMode, bindId: "scope.pptx.readText")
        if not .drawingMode
        {
            entries.add(texts().ui_ReadNotes, .Wrap, func|view = me|() { view.showNotes() }, checked: .notesMode, bindId: "scope.pptx.readNotes")
            if let window = maybeViewerWindowFor(me)
            {
                let presenting = window.presents(me)
                entries.add(presenting ? strings.ui_LeaveSlideShow : strings.ui_SlideShow,
                            presenting ? .ExitFullScreen : .FullScreen,
                            func|view = me|() { view.toggleSlideShow() },
                            disabled: not presenting and (not .canStartSlideShow() or not window.canPresent(me)),
                            defaultKey: {modifiers: .Control | .Shift, key: .P},
                            bindId: "scope.pptx.presentation")
            }
        }
    }

    func create(host: Viewer.Host, drawingMode = false)->*Panel
    {
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.pptx")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .services        = host.services()
            .drawingMode     = drawingMode
        }

        let metrics  = result.themeMetrics()
        let showRoom = drawingMode ? 0.0 : themeActionButtonSize(metrics) + metrics.action_Gap
        let controls = host.createCommandGroup(Viewer.pageArrowsWidth(metrics) + showRoom)
        let readings = host.createInfoGroup(Viewer.PageReadoutWidth)
        if not drawingMode
        {
            with result.slideShowButton = Viewer.createActionButton(controls, .FullScreen)
            {
                .dockStyle  = .Left
                .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.pptx.presentation") }
            }
        }

        result.steps.bindCommands(result, "scope.pptx.previous", "scope.pptx.next", "scope.pptx.goToPage")
        result.slideLabel = result.steps.createReading(controls, readings, "scope.pptx.page", result.drawingMode ? .Page : .Slide, func|view = result|(dir) { view.turn(dir) }, func|view = result|(index) { view.showSlide(index) })

        if result.drawingMode
        {
            result.status = Viewer.createLoadingLabel(result, texts().ui_PreparingDrawing)
            result.status.setLocalizedText(func()->string => texts().ui_PreparingDrawing)
        }
        else
        {
            result.status = Viewer.createLoadingLabel(result, texts().ui_Preparing)
            result.status.setLocalizedText(func()->string => texts().ui_Preparing)
        }

        result.edges.attach(result, ref result.steps, func|view = result|()->Math.Rectangle => view.pageBounds())
        result.hookOnChildEvent = func|result|(_, evt)
        {
            if result.edges.claim(evt)
            {
                return true
            }

            if evt is KeyEvent as key
            {
                return result.handleKey(key)
            }

            return false
        }

        result.refreshNavigation()
        result.applyLayout()
        return result
    }
}

// How a deck is read: its fitted slides, their text, or the speaker notes.
struct SlideReading
{
    textMode:    bool
    notesMode:   bool
    drawingMode: bool
    size:        Math.Point
}

impl SlideReading
{
    // Whether the slide keeps its authored canvas.
    mtd const isFitted(page: *const SlidePage)->bool =>
        page.failure.isEmpty() and
        not .notesMode and
        not .textMode and
        page.usesFittedCanvas()

    // Writes one slide. The reading view shows this source, so its text is the text a search addresses.
    mtd const html(page: *const SlidePage, index: u64)->String
    {
        if .isFitted(page)
        {
            return page.canvasHtml(.size.x, .size.y)
        }

        var result: String = "<html><body>"
        if page.failure.isEmpty() and not .notesMode
        {
            result += page.readingHtml()
            result += "</body></html>"
            return result
        }

        let name = .drawingMode ? texts().ui_Page : texts().ui_Slide
        result += "<h1>"
        Package.appendHtmlEscaped(ref result, page.title.isEmpty() ? Format.toString(name, index + 1) : page.title)
        result += "</h1>"
        if page.failure.isEmpty() and not page.notesHtml.isEmpty()
        {
            result += page.notesHtml
        }
        else
        {
            result += "<p>"
            Package.appendHtmlEscaped(ref result, page.failure.isEmpty() ? texts().ui_NoNotes : page.failure.toString())
            result += "</p>"
        }

        result += "</body></html>"
        return result
    }
}

// Search of the whole deck in its current reading mode. A match names its slide, which opens when the
// match is revealed.
impl Panel
{
    mtd const reading()->SlideReading => {.textMode, .notesMode, .drawingMode, {.presentation.width, .presentation.height}}

    mtd openSearch()
    {
        .marked = {}
        let reading = .reading()
        .search.open(me, func|view = me, reading|(cursor, text)->bool => view.readSearchText(reading, cursor, text))
    }

    // Reads the text of one slide on the search worker. A deck that decodes its slides on demand is read
    // from its package, because the decoded ones come and go with the reader.
    private mtd readSearchText(reading: SlideReading, cursor: *u64, result: *SearchText)->bool
    {
        let index = deref cursor
        if index >= .presentation.slides.count
        {
            return false
        }

        deref cursor += 1
        result.places.add({index, 0})
        var decoded: SlidePage
        if .presentation.hasSlideSource()
        {
            decoded = catch .presentation.decodeSlide(index, ref .searchCache)
            {
                result.unreadable = true
                return true
            }
        }

        let page = .presentation.hasSlideSource() ? ref decoded : ref .presentation.slides[index]
        result.text = (HtmlDocumentText.parse(reading.html(page, index))).text
        return true
    }

    // Shows the slide of a match, then marks its words, at once or when the slide has been read.
    mtd revealMatch(match: Viewer.SearchMatch)->bool
    {
        if match.major >= .presentation.slides.count
        {
            return false
        }

        .marked = match
        if match.major != .slide
        {
            // Building the slide marks the match.
            .showSlide(match.major)
            return true
        }

        return .presentation.slides[.slide].deferred or
               (.view != null and .view.revealText(match.offset, match.length))
    }

    mtd searchApi()->Viewer.SearchApi
    {
        with var result = .search.api()
        {
            .revealMatch = func|view = me|(match, _)->bool
            {
                return view.revealMatch(match)
            }

            .explainSearch = func|view = me|(_)->String
            {
                return String.from(view.search.incomplete ? texts().ui_SearchIncomplete : "")
            }

            .matchBounds = func|view = me|(match, bounds)->bool
            {
                return match.major == view.slide and view.view != null and view.view.searchMatchRect(bounds)
            }

            .clear = func|view = me|()
            {
                view.search.clear()
                view.marked = {}
                view.view?.clearSearch()
            }
        }

        return result
    }
}

func createViewer(host: Viewer.Host)
{
    createPresentationViewer(host, ref loadPresentationFile, progressive: true)
}

// Reject package families that share PowerPoint's brand and filename patterns but use structures
// the Open XML slide reader cannot decode.
private func readPresentationFile(fileName: string,
                                  publishFirst: maybe func||(page: *const SlidePage, size: Math.Point) = null)->Presentation fail
{
    let extension = Path.extension(fileName) orelse ""
    if Latin1.compare(extension, ".ppt", ignoreCase: true) == 0 or
       Latin1.compare(extension, ".pps", ignoreCase: true) == 0
    {
        fail Errors.UnsupportedFormatError{texts().err_LegacyFormat}
    }

    if Latin1.compare(extension, ".pot", ignoreCase: true) == 0 or
       Latin1.compare(extension, ".potx", ignoreCase: true) == 0 or
       Latin1.compare(extension, ".potm", ignoreCase: true) == 0
    {
        fail Errors.UnsupportedFormatError{texts().err_TemplateFormat}
    }

    return try Presentation.load(fileName, publishFirst: publishFirst)
}

func loadPresentationFile(fileName: string)->Presentation fail => try readPresentationFile(fileName)

impl Panel
{
    // Describes the presentation in the information sheet with what its package says of it, read
    // with the slides on the loading worker.
    internal mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        var data: MediaInfoData
        .presentation.properties.describe(ref data)
        data.describe(sheet)
    }
}

func createPresentationViewer(host: Viewer.Host, loader: func(string)->Presentation fail, drawingMode = false, progressive = false)
{
    let view = Panel.create(host, drawingMode)
    host.attachView(view)
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })
    view.outline = DocumentOutline.create(host)
    view.createSlideNavigation()
    view.outline.sigSelected += func|view|(_, index) { view.showSlide(index) }
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setSearch(view.searchApi())
    view.load.fileName = host.fileName()
    let app = view.app()
    if progressive
    {
        view.hookOnEvent = func|view|(_, event)->bool
        {
            if event is FirstSlideReadyEvent as ready
            {
                if view.load.isPending() and not view.load.retiring and not view.view
                {
                    view.presentation.width  = ready.size.x
                    view.presentation.height = ready.size.y
                    view.presentation.slides.add(#move ready.page)
                    view.navigation.pageCount   = 1
                    view.navigation.slideAspect = ready.size.x / ready.size.y
                    view.previews.resize(1)
                    view.showSlide(0)
                    view.earlySlideVisible = true
                    view.services.loadingChanged(view)
                }

                return true
            }

            // The page edges share the panel's only event hook.
            return view.edges.claim(event)
        }
    }

    let readPresentation = func|view, loader, progressive, app|()->Presentation fail
    {
        let name   = view.load.fileName.toString()
        let before = catch File.version(name) orelse {}
        var deck: Presentation
        if progressive
        {
            let publish = func|app, view|(page: *const SlidePage, size: Math.Point)
            {
                if not Swag.isCancelled()
                {
                    let event = Event.create!{FirstSlideReadyEvent}()
                    event.target = ref view.wnd
                    event.page   = deref page
                    event.size   = size
                    app.postEvent(event)
                }
            }

            deck = try readPresentationFile(name, publish)
        }
        else
        {
            deck = try loader(name)
        }

        // The package reader opens members by path. A changed package has no stable resume identity.
        let after = catch File.version(name) orelse {}
        if before.sameVersion(after)
        {
            deck.fileVersion = after
        }

        return deck
    }

    view.load.start(readPresentation, view)
    var lifecycle = Viewer.loadLifecycle(view)
    lifecycle.isLoading = func|view|()->bool => view.isLoading()
    lifecycle.needsLoadingOverlay = func|view|()->bool => view.load.isPending() and not view.earlySlideVisible
    lifecycle.readLoadingProgress = func|view|()->Viewer.LoadingProgress => view.load.isPending() ? Viewer.LoadingProgress{phase: .IndexingDocument} : Viewer.LoadingProgress{}

    host.setLifecycle(lifecycle)
}

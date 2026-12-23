#global internal
#global namespace Viewers.Html

using Core, Gui, Pixel

private var g_ZoomPercent: u32 = 100

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let source = catch Viewer.readTextPrefix(fileName, RichThumbnailHtmlLimit) { return {} }
    return try renderRichDocumentThumbnail(source, maxSide, {ReadingColumn, ReadingColumn * 1.25}, colors)
}

// Offers the rendered surface for a page that announces itself, whatever the file is called.
//
// The two spellings a document begins with are the only markers taken. Anything looser claims an
// XML file, a template, or a source file that merely mentions a tag.
private func pluginProbe(content: Viewer.ProbeContent)->bool => content.opensWith("<!doctype html") or content.opensWith("<html")

// Describes the HTML viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "html"
        .staticName   = "HTML"
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Html)
        .create       = ref createViewer
        .probe        = ref pluginProbe
        .thumbnail    = ref loadThumbnail
        .textual      = true
        .smokeFixture = "html/sample.html"
        .addSelectors(".htm;.html;.shtml;.xht;.xhtml")
    }

    return result
}

// The HTML viewer: the document view and its zoom readout.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        view:      *HtmlView
        zoomLabel: *IconButton
    }

    fileName:    String
    fileVersion: File.Version
    zoomPercent: u32 = 100
    outline:     maybe *DocumentOutline
    services:    Viewer.HostServices
    shownFacts:  HtmlDocumentFacts     // What the information sheet was last told of the page's head.
    factsFinal:  bool     // Whether `shownFacts` was read from a page that had finished loading.
    canvasColor: Color
    pageName:    String     // The file on screen when the search and the history last followed it.
    history:     Viewer.History!{PageVisit}
    linkNotice:  maybe *Toast
    search:      PageSearch
}

impl Panel
{
    // Local links can replace the displayed source without changing the host's opened file.
    mtd const displaysSourceFile()->bool => Path.equals(.fileName, .view.sourceFileName())
}

// The fallback reading measure for a page without its own CSS width.
const ReadingColumn = 680.0

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.html.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .zoomLabel.toolTip = texts().ui_ZoomMenu
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

private impl Panel
{
    internal mtd setZoom(percent: u32, remember = true)
    {
        .zoomPercent = Viewer.clampZoom(percent)
        if remember
        {
            g_ZoomPercent = .zoomPercent
        }

        .view.setDocumentStyle(.documentStyle())
        .zoomLabel.setText(Viewer.zoomText(.zoomPercent))
    }

    // Returns the style of the page at the current zoom.
    internal mtd documentStyle()->HtmlStyle
    {
        var style = HtmlStyle.theme()
        style.bodyFontSize    = cast(u32, Math.max(Math.round(16.0 * cast(f32, .zoomPercent) / 100), 1))
        style.codeFontSize    = cast(u32, Math.max(Math.round(14.0 * cast(f32, .zoomPercent) / 100), 1))
        style.pageOwnsWidth   = true
        style.maxContentWidth = Math.round(ReadingColumn * cast(f32, .zoomPercent) / 100)
        return style
    }

    // Tells the host what a new layout of the page can change: its canvas, the page a link led to,
    // and the head the information sheet reads.
    internal mtd documentChanged()
    {
        let loading = .view.isLoading()
        let color   = .view.authoredCanvasBackground()
        if .canvasColor != color
        {
            .canvasColor = color
            .services.informationChanged(me)
        }

        // Matches belong to one page. Another one is searched again once it has arrived.
        if not loading and .pageName != .view.sourceFileName()
        {
            .pageName = .view.sourceFileName()
            .services.searchChanged(me)
        }

        // A head read once the page has streamed in changes what the information sheet says.
        //
        // Only a page still arriving, or a newly followed one, can change its head; reading the facts
        // walks every node, so the relayouts of a loaded page for zoom or width do not read them again.
        if .factsFinal and not loading
        {
            return
        }

        .factsFinal = not loading

        let facts = .view.documentFacts()
        if facts.title != .shownFacts.title or
           facts.language != .shownFacts.language or
           facts.description != .shownFacts.description
        {
            .shownFacts = facts
            .services.informationChanged(me)
        }
    }

    // Gives the lens the reading mode and zoom of the page.
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        Viewer.describeZoomPresets(entries, "scope.html.setZoom", .zoomPercent, me, func(view, percent) { view.setZoom(percent) })
        entries.add(texts().ui_ReaderView,
                    .Wrap,
                    func|viewer = me|() { viewer.view.setReaderMode(not viewer.view.isReaderMode()) },
                    checked: .view.isReaderMode(),
                    bindId: "scope.html.readerView")
        entries.add(texts().ui_Back, .ChevronLeft, func|viewer = me|() { viewer.goBack() }, disabled: not .history.canGoBack(), defaultKey: {modifiers: .Alt, key: .Left}, bindId: "scope.html.back", listed: false)
        entries.add(texts().ui_Forward, .ChevronRight, func|viewer = me|() { viewer.goForward() }, disabled: not .history.canGoForward(), defaultKey: {modifiers: .Alt, key: .Right}, bindId: "scope.html.forward", listed: false)
        entries.addZoom(.In, .zoomPercent, func|viewer = me, percent = Viewer.zoomTarget(.In, me.zoomPercent)|() { viewer.setZoom(percent) })
        entries.addZoom(.Out, .zoomPercent, func|viewer = me, percent = Viewer.zoomTarget(.Out, me.zoomPercent)|() { viewer.setZoom(percent) })
        entries.addZoom(.Reset, .zoomPercent, func|viewer = me, percent = Viewer.zoomTarget(.Reset, me.zoomPercent)|() { viewer.setZoom(percent) })
        entries.add(appStrings().cmd_ZoomMenu, .ZoomLevels, func|viewer = me|() { viewer.showZoomMenu() }, bindId: "scope.html.zoomMenu")
    }

    mtd showZoomMenu()
    {
        Viewer.showZoomChoices(me, .zoomLabel, .zoomPercent, "scope.html.setZoom")
    }

    // Names the encoding the page is read with and what decided it, the way the information
    // sheet reads it: "Windows-1252 · declared by the page".
    internal mtd encodingText()->String
    {
        let strings = texts()
        var source: string
        switch #complete .view.encodingSource
        {
        case .Content:       source = strings.ui_EncodingDetected
        case .ByteOrderMark: source = strings.ui_EncodingMarked
        case .Declaration:   source = strings.ui_EncodingDeclared
        }

        return Format.toString("% · %", Viewer.encodingName(.view.encoding), source)
    }

    // Describes the page in the information sheet: its format, and the encoding in force for the
    // document on screen, which a followed link may have changed.
    mtd describeInformation(sheet: *InfoSheet)
    {
        var data: MediaInfoData

        // What the page says of itself in its head, as written.
        let facts = .view.documentFacts()
        .shownFacts = facts
        if not facts.title.isEmpty() or not facts.language.isEmpty() or not facts.description.isEmpty()
        {
            data.add(.Document, group: true)
            if not facts.title.isEmpty()
            {
                data.add(.Title, facts.title)
            }

            if not facts.language.isEmpty()
            {
                data.add(.Language, facts.language)
            }

            if not facts.description.isEmpty()
            {
                data.add(.Description, facts.description)
            }
        }

        data.add(.Text, group: true)
        data.add(.Format, "HTML")
        data.add(.Encoding, .encodingText())
        data.describe(sheet)
    }

    // Creates the zoom menu button in the host's information group `info`.
    mtd createZoomControl(info: *Wnd)
    {
        .zoomLabel = Viewer.createZoomButton(info, "scope.html.zoom", texts().ui_ZoomMenu)
        .zoomLabel.sigPressed += func|viewer = me|(_) { viewer.sendCommandEvent("scope.html.zoomMenu") }
    }

    // Routes the zoom shortcuts to the page, wherever the keyboard focus is inside it.
    mtd hookZoomKeys()
    {
        .hookOnChildEvent = func|viewer = me|(_, evt)
        {
            if evt is KeyEvent as key
            {
                if viewer.handleHistoryKey(key)
                {
                    return true
                }
            }

            let zoom = Viewer.requestedZoom(evt, viewer.zoomPercent)
            if zoom
            {
                if evt is KeyEvent
                {
                    Viewer.sendZoomCommand(viewer, "scope.html.setZoom", zoom)
                }
                else
                {
                    viewer.setZoom(zoom)
                }

                return true
            }

            return false
        }
    }
}

// Creates the integrated reusable HTML view.
func createViewer(host: Viewer.Host)
{
    let parent      = host.contentParent()
    with let result = Wnd.create!{Panel}(parent, parent.paddedClientRect(), "scope.html")
    {
        .backgroundStyle = .View
        .fileName        = host.fileName()
        .pageName        = host.fileName()
        .zoomPercent     = Viewer.clampZoom(g_ZoomPercent)
    }

    // The page opens in a view that already has its place and its style: every later change of
    // either lays its first screens out again.
    // Host air remains separate from authored page margins and responsive CSS.
    let inset = result.themeMetrics().floating_Inset
    with result.view = HtmlView.createText(result, "", result.documentStyle(), progressive: true)
    {
        .dockStyle = .Center
        .margin    = {inset, 0, inset, 0}
    }

    result.applyLayout()
    result.view.openFile(result.fileName)

    if not result.view.failureReason.isEmpty()
    {
        host.reject(result.view.failureReason)
        result.destroy()
        return
    }

    result.createZoomControl(host.createInfoGroup(Viewer.ZoomSlotWidth))
    result.zoomLabel.setText(Viewer.zoomText(result.zoomPercent))
    result.hookZoomKeys()

    let services = host.services()
    result.services = services
    result.view.sigDocumentChanged += func|result|(_) { result.documentChanged() }

    if services.reportFailure
    {
        let reportFailure: Viewer.ReportFailure = services.reportFailure
        result.view.sigLoadFailed += func|reportFailure, result|(_, reason) { reportFailure(result, reason) }
    }

    result.applyLayout()
    result.documentChanged()
    host.attachView(result)
    result.outline = DocumentOutline.create(host)

    // Subscribed before the outline reveals its heading, so the place kept is the one left.
    result.outline.sigSelected += func|result|(_, _) { result.history.visit(result.currentVisit()) }
    result.outline.bindHtml(result.view)
    result.view.linkHandler = func|result|(_, url)->bool => result.followLink(url)
    host.setDetails(texts().ui_Details)
    host.setInformation(func|result|(sheet) { result.describeInformation(sheet) })

    host.setSearch(result.searchApi())
    host.setLensSource(func|result|(entries) { result.describeLens(entries) })

    host.setLifecycle({isLoading: func|result|()->bool => result.view.isLoading()})
    if not host.isThumbnail()
    {
        var arrival = takeLinkArrival(result.fileName)
        result.history = #move arrival.htmlHistory
        if not arrival.section.isEmpty()
        {
            discard result.view.navigateToFragment(Format.toString("#%", arrival.section))
        }
    }

    result.view.sigLinkActivated += func|result|(_, url)
    {
        result.sendCommand!{LinkOptions}(ViewerCommands.OpenLink, {url: url})
    }
}

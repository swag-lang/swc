#global internal

using Core, Gui

// A formatted document retains its decoded model while a single reading page presents its HTML.
// Each reader supplies its paper, width and link policy. The host owns the page and its outline.
//
// A reader whose long documents take a while to project can also read their opening: the first screens,
// written as the whole document will write them. They are on screen while the whole document is read, and
// everything that depends on the document waits for it.
struct RichDocumentPage!{T}
{
    using wnd: Wnd
    document:  T
    load:      Viewer.BackgroundLoad!{T}
    opening:   Viewer.BackgroundLoad!{T}     // The first screens, read beside the whole document.
    services:  Viewer.HostServices
    view:      maybe *HtmlView
    outline:   maybe *DocumentOutline
    search:    Viewers.Html.PageSearch
    openLinks: bool

    // The reader's own commands: a prefix naming them, and the callback that lists them for the lens.
    commandPrefix: String
    lensSource:    maybe func||(*RichDocumentPage!{T}, *Viewer.LensEntries)

    linkHandler:  maybe HtmlLinkHandler      // Handles the links of the page before its default navigation.
    languageHtml: maybe func(*T)->string     // Writes the page again when its own words change language.

    late
    {
        status:   *Label
        styleFor: func(*const T)->HtmlStyle
    }
}

impl IWnd for RichDocumentPage
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = .lensSource != null and
                       not .commandPrefix.isEmpty() and
                       Utf8.startsWith(evt.id, .commandPrefix.toString()) and
                       Viewer.executeCommand(func|page = me|(entries) { page.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .opening.claim(evt)
        {
            .showOpening()
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        discard .opening.retire()
        let failure = .load.finish(ref .document)
        if not failure.isEmpty()
        {
            .services.failed(me, failure)
            return
        }

        .presentView(ref .document)
        .view!.completeText(.document.html)

        // A long document opens on its beginning; its end tells the host the reading is complete.
        .view.sigDocumentChanged += func|page = me|(_) { page.services.loadingChanged(page) }

        .search.view = .view
        .outline?.bindHtml(.view)
        .services.showDetails(me, .document.details())
        .services.loadingChanged(me)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged and .view and not .load.isPending()
        {
            if .languageHtml
            {
                .showHtml(.languageHtml(ref .document))
            }

            .services.showDetails(me, .document.details())
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

impl RichDocumentPage
{
    // Stops both readings. True once neither worker reads this page any more.
    mtd retire()->bool
    {
        let loadRetired    = .load.retire()
        let openingRetired = .opening.retire()
        return loadRetired and openingRetired
    }

    // Creates the view already at its place, which lays the first screens out once, or gives the one that shows
    // the opening the style of the whole document.
    private mtd presentView(document: *const T)
    {
        let style = .styleFor(document)
        if .view
        {
            let shown = ref .view.documentStyle
            if style.maxContentWidth != shown.maxContentWidth or style.followTheme != shown.followTheme
            {
                .view.setDocumentStyle(style)
            }

            return
        }

        let margin = .themeMetrics().floating_Inset
        let html = HtmlView.createText(me, "", style, progressive: true)
        .view = html
        with html
        {
            .dockStyle   = .Center
            .margin      = {margin, 0, margin, 0}
            html.linkHandler = me.linkHandler
        }

        .status.hide()
        .applyLayout()
        if .openLinks
        {
            .view.sigLinkActivated += func|page = me|(_, url)
            {
                page.sendCommand!{LinkOptions}(ViewerCommands.OpenLink, {url: url})
            }
        }
    }

    // Shows the first screens of a document still being read. Only the reading of the whole document reports failures.
    private mtd showOpening()
    {
        var document: T
        if not .opening.finish(ref document).isEmpty() or document.html.isEmpty()
        {
            return
        }

        .presentView(ref document)
        .view!.setOpeningText(document.html)
        .outline?.setCanvasGround(me, .view!.authoredCanvasBackground())
        .services.loadingChanged(me)
    }

    // Lists the commands of the reader for the lens and for the controls that send them.
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        if .lensSource
        {
            .lensSource(me, entries)
        }
    }

    // Shows `source` in place of the document's text, keeping the view, its outline and its links.
    mtd showHtml(source: string)
    {
        if .view
        {
            .view.setText(source)
        }
    }

    // `loadOpening` reads the first screens of a long document and nothing else. It answers a document without
    // text when the file is short enough to wait for, or when its beginning depends on the rest.
    func create(host: Viewer.Host,
                id: string,
                preparing: func()->string,
                styleFor: func(*const T)->HtmlStyle,
                withOutline = true,
                loadOpening: maybe func(string)->T fail = null)->*RichDocumentPage!{T}
    {
        with let result = Wnd.create!{RichDocumentPage!{T}}(host.contentParent(), id)
        {
            .backgroundStyle = .View
            .services        = host.services()
            .styleFor        = styleFor
        }

        result.status = Viewer.createLoadingLabel(result, preparing())
        result.status.setLocalizedText(preparing)
        host.attachView(result)
        if withOutline
        {
            result.outline = DocumentOutline.create(host)
        }

        result.applyLayout()
        if loadOpening
        {
            result.opening.start(host.fileName(), loadOpening, result)
        }

        result.load.start(host.fileName(), ref T.load, result)

        host.setSearch(result.search.api())

        var lifecycle = Viewer.loadLifecycle(result)
        lifecycle.isLoading = func|page = result|()->bool => page.load.isPending() or (page.view != null and page.view.isLoading())
        lifecycle.needsLoadingOverlay = func|page = result|()->bool => page.load.isPending() and page.view == null
        host.setLifecycle(lifecycle)
        return result
    }
}

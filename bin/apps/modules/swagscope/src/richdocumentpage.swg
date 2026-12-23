#global internal

using Core, Gui

// A formatted document retains its decoded model while a single reading page presents its HTML.
// Each reader supplies its paper, width and link policy. The host owns the page and its outline.
struct RichDocumentPage!{T}
{
    using wnd: Wnd
    document:  T
    load:      Viewer.BackgroundLoad!{T}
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
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        let failure = .load.finish(ref .document)
        if not failure.isEmpty()
        {
            .services.failed(me, failure)
            return
        }

        // The document opens in a view already at its place, which lays its first screens out once.
        let margin = .themeMetrics().floating_Inset
        with .view = HtmlView.createText(me, "", .styleFor(ref .document), progressive: true)
        {
            .dockStyle   = .Center
            .margin      = {margin, 0, margin, 0}
            .linkHandler = me.linkHandler
        }

        .status.hide()
        .applyLayout()
        .view.setText(.document.html)
        if .openLinks
        {
            .view.sigLinkActivated += func|page = me|(_, url)
            {
                page.sendCommand!{LinkOptions}(ViewerCommands.OpenLink, {url: url})
            }
        }

        // A long document opens on its beginning; its end tells the host the reading is complete.
        .view.sigDocumentChanged += func|page = me|(_) { page.services.loadingChanged(page) }

        .search.view = .view
        .outline?.bindHtml(.view)
        .services.showDetails(me, .document.details())
        .services.loadingChanged(me)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged and .view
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
    mtd retire()->bool => .load.retire()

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

    func create(host: Viewer.Host, id: string, preparing: *const string, styleFor: func(*const T)->HtmlStyle, withOutline = true)->*RichDocumentPage!{T}
    {
        with let result = Wnd.create!{RichDocumentPage!{T}}(host.contentParent(), id)
        {
            .backgroundStyle = .View
            .services        = host.services()
            .styleFor        = styleFor
        }

        result.status = Viewer.createLoadingLabel(result, deref preparing)
        result.status.setLocalizedText(preparing)
        host.attachView(result)
        if withOutline
        {
            result.outline = DocumentOutline.create(host)
        }

        result.applyLayout()
        result.load.start(host.fileName(), ref T.load, result)

        host.setSearch(result.search.api())

        var lifecycle = Viewer.loadLifecycle(result)
        lifecycle.isLoading = func|page = result|()->bool => page.load.isPending() or (page.view != null and page.view.isLoading())
        host.setLifecycle(lifecycle)
        return result
    }
}

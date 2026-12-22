#global internal

using Core, Gui

// A formatted document retains its decoded model while a single reading page presents its HTML.
// Each reader supplies its paper, width and link policy. The host owns the page and its outline.
struct RichDocumentPage!{T}
{
    using wnd: Wnd
    document:  T
    load:      Viewer.BackgroundLoad!{T}
    encoded:   Array!{u8}
    services:  Viewer.HostServices
    view:      maybe *HtmlView
    outline:   maybe *DocumentOutline
    openLinks: bool

    // The reader's own commands: a prefix naming them, and the callback that lists them for the lens.
    commandPrefix: String
    lensSource:    maybe func||(*RichDocumentPage!{T}, *Viewer.LensEntries)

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

        with .view = HtmlView.createText(me, .document.html, .styleFor(ref .document))
        {
            .dockStyle = .Center
        }

        let margin = .themeMetrics().floating_Inset
        .view.margin = {margin, 0, margin, 0}
        if .openLinks
        {
            .view.sigLinkActivated += func|page = me|(_, url)
            {
                page.sendCommandEvent(ViewerCommands.OpenLink, [Format.toString("--url=%", url).toString()])
            }
        }

        .outline?.bindHtml(.view)
        .status.hide()
        .applyLayout()
        .services.showDetails(me, .document.details())
        .services.loadingChanged(me)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged and .view
        {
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

    func create(host: Viewer.Host, id: string, preparing: *const string, styleFor: func(*const T)->HtmlStyle, withOutline = true, decode: maybe func(#move Array!{u8})->T fail = null)->*RichDocumentPage!{T}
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
        if let decoder = decode where host.contentBytes() != null
        {
            result.encoded.add(unwrap host.contentBytes())
            result.load.start(func|result, decoder|()->T fail => try (unwrap decoder)(#move result.encoded), result)
        }
        else
        {
            result.load.start(host.fileName(), ref T.load, result)
        }

        host.setLifecycle(Viewer.loadLifecycle(result))
        return result
    }
}

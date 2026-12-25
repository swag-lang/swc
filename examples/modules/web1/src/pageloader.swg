// Connects an HTML view, which opens no connection, to the HTTP queue that fetches for it.
using Core, Gui, Net

// Gives a reference of a page its absolute URL, and refuses what is not on the web.
func resolveWebReference(base: string, reference: string)->String
{
    let address = Url.escape(reference)
    let target  = catch Url.resolve(base, address.toString()) orelse {}
    if not Utf8.startsWith(target.toString(), "http://", .Latin1NoCase) and
       not Utf8.startsWith(target.toString(), "https://", .Latin1NoCase)
    {
        return {}
    }

    return target
}

// Fetches the page a view shows, then what that page asks for. It must not move once open.
#[Swag.NoCopy]
struct PageLoader
{
    view:  maybe *HtmlView
    queue: Http.FetchQueue
    timer: maybe *Timer
    page:  u64     // The request of the page on its way, or zero.
}

impl PageLoader
{
    mtd open(view: *HtmlView, client: *Http.Client) fail
        where ends any Application.timers
    {
        try .queue.open(client, {userAgent: "Swag web1"})
        .view = view
        view.sigResourceRequested += func|loader = me|(_, url, _) { discard loader.queue.add(url) }
        view.sigLinkActivated     += func|loader = me|(_, url) { loader.load(url) }

        // The results are taken on the interface thread.
        .timer = view.addTimer(20_ms)
        view.hookOnEvent = func|loader = me|(_, evt)->bool
        {
            if not (evt is TimerEvent) or (assume cast(*TimerEvent, evt)).timer != loader.timer
            {
                return false
            }

            loader.pump()
            return true
        }
    }

    // Leaves the current page for the one at `address`, which can omit its scheme.
    mtd load(address: string)
    {
        var url = Url.escape(address)
        if not Utf8.contains(url.toString(), "://")
        {
            url = Format.toString("https://%", url)
        }

        // What the previous page still waits for is of no use anymore.
        .queue.cancelAll()
        .page = .queue.add(url.toString())
    }

    mtd pump()
    {
        let view = unwrap .view
        var result: Http.FetchResult
        while .queue.take(ref result)
        {
            let response = ref result.received.response
            let type     = Http.parseContentType(response.header("content-type"))
            if result.id == .page
            {
                .page = 0
                .showPage(ref result, type)
            }
            else if result.error.isEmpty() and response.status >= 200 and response.status < 300
            {
                view.provideResource(result.url.toString(),
                                     response.body.toSlice(),
                                     result.received.url.toString(),
                                     type.charset.toString())
            }
            else
            {
                view.refuseResource(result.url.toString())
            }
        }
    }

    private mtd showPage(result: *Http.FetchResult, type: Http.ContentType)
    {
        let view = unwrap .view
        if not result.error.isEmpty()
        {
            view.setText("<h1>The page cannot be loaded</h1>")
            return
        }

        let media = type.mediaType.toString()
        if media.count and media != "text/html" and media != "application/xhtml+xml"
        {
            view.setText("<h1>This address is not a web page</h1>")
            return
        }

        discard view.setRemotePage(result.received.response.body.toSlice(),
                                   result.received.url.toString(),
                                   ref resolveWebReference,
                                   type.charset.toString())
    }
}

#global internal

using Core

func htmlFixturePath()->String => guiTestFixturePath("html.comprehensive.html")

func parseDocument(source: string)->HtmlDocument
{
    var result = HtmlDocument.create()
    var parser: HtmlParser
    parser.start(ref result)
    parser.feed(source)
    parser.finish()
    return result
}

func openHeadlessHtmlView(host: *Testing.HeadlessHost, source: string, width, height: f32)->*HtmlView
{
    host.setup(width, height)
    let view = HtmlView.createText(ref host.root, source)
    view.resize(width, height)
    view.applyLayout()
    view.rebuild()
    return view
}

// Reads a document to its end and lets the worker complete a large one.
func completeHtmlDocument(host: *Testing.HeadlessHost, view: *HtmlView)
{
    for _ in 10_000
    {
        if not view.isLoading() and not view.preparation
        {
            return
        }

        if not view.sourceDone and not view.preparation
        {
            view.streamStep()
        }

        Swag.drainWork()
        host.pump()
    }

    Swag.require(false, "the document is never complete")
}

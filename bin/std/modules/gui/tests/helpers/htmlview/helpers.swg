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

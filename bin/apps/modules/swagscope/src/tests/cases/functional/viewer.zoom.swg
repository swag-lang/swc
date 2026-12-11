#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func zoomFixturePath(name: string)->String => scopeTestFixturePath(name, #curlocation)

private var g_ReportedDetails: String

private func reportTestDetails(_: *Wnd, details: string) { g_ReportedDetails = details }

#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 520)

    var textResult = openTestViewer(PlainText.viewerPlugin(), ref host.root, zoomFixturePath("txt/comprehensive.txt"))
    let text       = assume cast(*PlainText.Panel, textResult.view)
    defer text.setZoom(100)
    var wheel = MouseEvent{kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control}
    Swag.require(text.hookOnChildEvent!(text.editor, ref wheel) and text.zoomPercent == 125)

    // Only Ctrl alone makes the wheel a zoom, as only Ctrl alone makes plus, minus and 0 zoom keys.
    // Another modifier leaves the wheel to the view, which scrolls across under Shift.
    let otherChords: [2] Input.KeyModifiers = [.Control | .Shift, .Control | .Alt]
    for modifiers in otherChords
    {
        wheel = {kind: .Wheel, delta: Math.Point{0, 120}, modifiers: modifiers}
        Swag.require(not text.hookOnChildEvent(text.editor, ref wheel) and text.zoomPercent == 125)
    }

    textResult = openTestViewer(PlainText.viewerPlugin(), ref host.root, zoomFixturePath("txt/comprehensive.txt"))
    Swag.require(assume cast(*PlainText.Panel, textResult.view).zoomPercent == 125)

    var codeResult = openTestViewer(Code.viewerPlugin(), ref host.root, zoomFixturePath("cpp/sample.cpp"))
    let code       = assume cast(*Code.Panel, codeResult.view)
    defer code.setZoom(100)
    wheel = {kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control}
    Swag.require(code.hookOnChildEvent!(code.editor, ref wheel) and code.zoomPercent == 125)
    wheel = {kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control | .Shift}
    Swag.require(not code.hookOnChildEvent(code.editor, ref wheel) and code.zoomPercent == 125)
    codeResult = openTestViewer(Code.viewerPlugin(), ref host.root, zoomFixturePath("cpp/sample.cpp"))
    Swag.require(assume cast(*Code.Panel, codeResult.view).zoomPercent == 125)

    var htmlResult = openTestViewer(Html.viewerPlugin(), ref host.root, zoomFixturePath("html/sample.html"))
    let html       = assume cast(*Html.Panel, htmlResult.view)
    defer html.setZoom(100)
    wheel = {kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control}
    Swag.require(html.hookOnChildEvent!(html.view, ref wheel) and html.zoomPercent == 125)
    wheel = {kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control | .Shift}
    Swag.require(not html.hookOnChildEvent(html.view, ref wheel) and html.zoomPercent == 125)
    htmlResult = openTestViewer(Html.viewerPlugin(), ref host.root, zoomFixturePath("html/sample.html"))
    Swag.require(assume cast(*Html.Panel, htmlResult.view).zoomPercent == 125)

    let markdownResult = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, zoomFixturePath("md/sample.md"))
    let markdown       = unwrap markdownResult.view
    let zoomButton     = assume cast(*MarkdownText.ZoomButton, markdownResult.info!.children[0])
    defer zoomButton.applyZoom(100)
    zoomButton.applyZoom(100)
    wheel = {kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control}
    Swag.require(markdown.hookOnEvent!(markdown, ref wheel) and zoomButton.zoomPercent == 125)
    wheel = {kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control | .Shift}
    Swag.require(not markdown.hookOnEvent(markdown, ref wheel) and zoomButton.zoomPercent == 125)
}

#test
{
    let fileName = Testing.tempFilePath("scope-statistics-", ".md")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "Alpha beta\r\nthree\u00a0four\n")

    var host: Testing.HeadlessHost
    host.setup(800, 520)

    var services: Viewer.HostServices
    services.reportDetails = ref reportTestDetails

    g_ReportedDetails.clear()
    var textResult = openTestViewer(PlainText.viewerPlugin(), ref host.root, fileName, services: services)
    let text       = assume cast(*PlainText.Panel, textResult.view)
    completeTextStatistics(ref host, text)
    Swag.require(text.statistics.characters == 23)
    Swag.require(Utf8.contains(g_ReportedDetails.toSlice(), "23 characters"))

    g_ReportedDetails.clear()
    let markdownResult = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, fileName, services: services)
    let zoomButton     = assume cast(*MarkdownText.ZoomButton, markdownResult.info!.children[0])
    completeViewerBackgroundLoad(ref host, ref zoomButton.statisticsLoad)
    Swag.require(zoomButton.statistics.characters == 23)
    Swag.require(g_ReportedDetails == "Markdown · UTF-8 · 2 lines · 4 words · 23 characters")
}

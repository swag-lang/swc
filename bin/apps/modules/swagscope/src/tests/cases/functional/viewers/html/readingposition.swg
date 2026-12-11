#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func writeHtmlReadingFixture(fileName, title: string)
{
    var source = String.from("<html><body>")
    for index in 80
    {
        source += Format.toString("<p>% section %. ", title, index)
        for 12
        {
            source += "The same source words lay out differently in narrower windows. "
        }

        source += "</p>\n"
    }

    source += "</body></html>"
    discard expect File.writeAllText(fileName, source)
}

func htmlReadingScroll(view: *HtmlView)->*ScrollWnd => assume cast(*ScrollWnd, view.children[0])

// A fresh window restores the source location after different wrapping changes its pixel position.
#test
{
    let fileName = Testing.tempFilePath("scope-html-resume-", ".html")
    defer discard catch File.delete(fileName)
    writeHtmlReadingFixture(fileName, "North")
    var saved:    String
    var original: HtmlReadingPosition
    var originalWidth, originalScroll: f32
    let fileVersion = expect File.version(fileName)
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(1_000, 610)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.systemPlaces.clear()
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let view   = assume cast(*Html.Panel, window.currentView).view
        let scroll = htmlReadingScroll(view)
        scroll.setScrollPos(0, 780)
        originalWidth  = scroll.clientRect().width
        originalScroll = scroll.scrollPosition().y
        original       = view.readingPosition()
        Swag.require(original.isValid() and not original.isAtStart() and originalScroll == 780)
        window.captureResume()
        let point = unwrap window.resumePoint(fileName)
        Swag.require(point.reading.htmlSourceOffset == original.sourceByteOffset())
        Swag.require(point.reading.htmlTextOffset == original.decodedTextOffset())
        saved = saveViewerState(window)
    }

    scope
    {
        var host: Testing.HeadlessHost
        host.setup(490, 540)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        loadViewerState(window, saved.toSlice())
        window.resumeFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let view     = assume cast(*Html.Panel, window.currentView).view
        let scroll   = htmlReadingScroll(view)
        let restored = scroll.scrollPosition().y
        Swag.require(scroll.clientRect().width < originalWidth and Math.abs(restored - originalScroll) > 30)
        Swag.require(view.readingPosition().sourceByteOffset() == original.sourceByteOffset())
        Swag.require(view.restoreReadingPosition(original) and scroll.scrollPosition().y == restored)
    }

    // A replacement may have the same size and the same markup structure.
    let replacement = Testing.tempFilePath("scope-html-replaced-", ".html")
    defer discard catch File.delete(replacement)
    writeHtmlReadingFixture(replacement, "South")
    expect File.move(fileName, replacement)
    let currentVersion = expect File.version(fileName)
    Swag.require(currentVersion.size() == fileVersion.size() and not currentVersion.sameFile(fileVersion))
    var host: Testing.HeadlessHost
    host.setup(490, 540)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, saved.toSlice())
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*Html.Panel, window.currentView).view
    Swag.require(htmlReadingScroll(view).scrollPosition().y == 0)
}

// A local link can change the displayed document without changing the opened file in Scope.
#test
{
    let fileName = Testing.tempFilePath("scope-html-resume-link-", ".html")
    let target   = Testing.tempFilePath("scope-html-resume-target-", ".html")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(target)
    let link = Path.fileName(target) orelse ""
    discard expect File.writeAllText(fileName, Format.toString("<p><a href=\"%\">Onward</a></p>", link))
    writeHtmlReadingFixture(target, "North")

    var host: Testing.HeadlessHost
    host.setup(720, 540)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let panel = assume cast(*Html.Panel, window.currentView)
    Swag.require(panel.displaysSourceFile() and panel.view.findText("Onward"))
    var bounds: Math.Rectangle
    Swag.require(panel.view.searchMatchRect(ref bounds))
    panel.view.clearSearch()
    host.click(Math.Point{bounds.x + bounds.width / 2, bounds.y + bounds.height / 2})
    completeQueuedViewerFile(ref host, window)
    Swag.require(not panel.displaysSourceFile() and Path.equals(panel.view.sourceFileName(), target))
    htmlReadingScroll(panel.view).setScrollPos(0, 780)
    Swag.require(panel.view.readingProgress() > 0.01)
    window.captureResume()
    Swag.require(window.resumePoint(fileName) == null)
}

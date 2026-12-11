#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Viewers

func archiveViewerFixturePath()->String => scopeTestFixturePath("zip/archive.zip")

// Offscreen archive rendering retains the embedded viewer for thumbnail generation. Interactive
// navigation uses Explorer instead; its tests cover the common folder and ZIP surface.
#[Swag.TestTag("golden")]
#test
{
    let archiveFile = archiveViewerFixturePath()

    var host: Testing.HeadlessHost
    host.setup(1180, 720)
    shipFrame(ref host)

    var index = createViewerPluginRegistry()

    with let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    {
        .thumbnailMode = true
        .resize(1180, 720)
        .openFile(archiveFile)
    }

    completeViewerWindowClassification(ref host, window)

    let viewer = assume cast(*Archive.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref viewer.load)
    Swag.require(viewer.list.lineCount() == 4)
    Swag.require(viewer.entryLines.count == 2)

    // Shell icon pixels depend on Windows, file associations, and its scaling path. Keep
    // checking that the viewer supplied icons, then render fixed folder/JSON/text inputs.
    let iconFile  = scopeTestFixturePath("png/archive-icons.png")
    let iconImage = expect Image.load(iconFile)
    var icons     = ImageList.create(host.app.renderer.addImage(ref iconImage), 16, 16)
    defer icons.release(host.app.renderer)
    Swag.require(icons.frameCount == 3)
    for index in viewer.list.lineCount()
    {
        let row  = unwrap viewer.list.lineAt(index)
        let item = row.itemAt(0)
        Swag.require(item.icon.isValid())
        let frame = row.canExpand() ? 0 : item.name == "json/sample.json" ? 1 : 2
        item.icon = Icon.from(ref icons, frame)
    }

    let line         = unwrap viewer.entryLines[1]
    var visibleIndex = Swag.U32.Max
    for index in viewer.list.lineCount() where viewer.list.lineAt(index) == line
    {
        visibleIndex = index
    }

    Swag.require(visibleIndex != Swag.U32.Max)
    viewer.list.selectLine(visibleIndex)
    Swag.require(viewer.treePane.isLocallyVisible() and not viewer.previewPane.isLocallyVisible())
    viewer.requestPreview(1)
    Swag.require(not viewer.treePane.isLocallyVisible() and viewer.previewPane.isLocallyVisible())
    Swag.require(not viewer.facts.isLocallyVisible() and not window.readingLine.isLocallyVisible())
    Swag.require(viewer.pendingPreview == Swag.U64.Max)

    viewer.extract.task.wait()
    host.pump()
    Swag.require(not viewer.previewFile.isEmpty())

    let embedded = assume cast(*EmbeddedViewer, viewer.previewPane.children[0])
    Swag.require(embedded.choices[0].key == "text")
    Swag.require(embedded.currentView != null)

    let textView = assume cast(*PlainText.Panel, embedded.currentView)
    completeTextReads(ref host, textView)
    host.fireTimer(textView.loadTimer)

    Swag.require(not viewer.embedded.isLoading())
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.archive.document")
    assertScopeAnchoredMenu(ref host, window, embedded.viewerMenu, "menus.archive.viewer")

    var matches: Array!{Viewer.SearchMatch}
    let session = ref window.instances[window.activeChoiceIndex]
    collectViewerMatches(unwrap session.collectMatches, "readme", ref matches)
    Swag.require(matches.count == 1 and matches[0].major == 1)
    let revealed = session.revealMatch!(matches[0], "readme")
    Swag.require(revealed)
    var bounds: Math.Rectangle
    Swag.require(session.searchBounds!(matches[0], ref bounds) and not bounds.isEmpty())
    session.clearSearch!()

    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(viewer.list.header.itemAt(0).name.text == Archive.texts().ui_ColName)
    Swag.require(viewer.list.header.itemAt(1).name.text == Archive.texts().ui_ColSize)
    expect host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)

    host.clickWnd(viewer.backButton)
    host.pump()
    Swag.require(viewer.treePane.isLocallyVisible() and not viewer.previewPane.isLocallyVisible())
    Swag.require(viewer.facts.isLocallyVisible() and not viewer.returnBar.isLocallyVisible())
    Swag.require(embedded.currentView == null and viewer.previewFile.isEmpty())
    var entries = host.renderSettled(window)
    assertScopeImageGolden(ref entries, "viewer.archive.entries")
}

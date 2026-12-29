#global private

using Core, Pixel, Gui, Viewers

// Context commands use the same live command metadata as the lens and anchored menus.
func captureScopeContextMenu(host: *Testing.HeadlessHost, golden: string)
{
    host.app.sigFrame += func|host, golden|(_)
    {
        let menu   = unwrap host.capturedPopupMenu()
        let parent = unwrap menu.parent
        Swag.require(menu.wndFlags.has(.TopMost))
        Swag.require(parent.children.back() == menu)
        for item in menu.items where item and not item.separator and not item.label and item.name.text.count != 0
        {
            Swag.require(item.icon.isValid(), item.id)
        }

        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        assertScopeImageGolden(ref image, golden)
        Swag.require(host.dismissPopupMenu())
    }
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 900, height: 565)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"), newTab: true)
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"), newTab: true)
    openViews(ref host, workspace)
    isolateScopeFileSequence(workspace.activeDocument())
    let tabs  = workspace.tabs
    var point = tabs.localToSurface(tabs.items[0].rect.center())
    host.surface.surfaceToScreen(ref point)
    captureScopeContextMenu(ref host, "menus.tab.file.encre")
    host.click(point, .Right)
    host.app.sigFrame.clear()
}

#[Swag.TestTag("golden")]
#test
{
    let root   = Testing.tempFilePath("scope-folder-tab-menu-", "")
    let folder = Path.combine(root, "Projects")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 900, height: 520)
    defer host.shutdown()
    workspace.openDocument(folder, newTab: true)
    openViews(ref host, workspace)
    completeExplorerCapture(ref host, unwrap workspace.activeDocument().explorer)
    workspace.openDocument(scopeTestFixturePath("txt/sample.txt"), newTab: true)
    openViews(ref host, workspace)
    isolateScopeFileSequence(workspace.activeDocument())
    let tabs  = workspace.tabs
    var point = tabs.localToSurface(tabs.items[0].rect.center())
    host.surface.surfaceToScreen(ref point)
    captureScopeContextMenu(ref host, "menus.tab.folder.paper")
    host.click(point, .Right)
    host.app.sigFrame.clear()
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("exe/console.exe"), true)
    let view   = assume cast(*Binary.Panel, window.currentView)
    captureScopeContextMenu(ref host, "menus.binary.context.paper")
    view.showContextMenu({350, 240})
    host.app.sigFrame.clear()
    host.pump()
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/title.png"), false)
    for choice, index in window.choices where choice.key == "hex"
    {
        window.selectViewer(cast(u32, index))
        break
    }

    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*Hex.Panel, window.currentView)
    captureScopeContextMenu(ref host, "menus.hex.context")
    view.grid.showContextMenu({350, 240})
    host.app.sigFrame.clear()
    host.pump()
}

// The Commands glyph opens the families of the lens under it, File open beside the root,
// over a document that stays undimmed.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 900, height: 565)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"), newTab: true)
    openViews(ref host, workspace)
    isolateScopeFileSequence(workspace.activeDocument())
    host.finishAnimations()

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured or not host.capturedPopupMenu()
        {
            return
        }

        deref captured = true
        Swag.require(host.openPopupSubMenu(appStrings().lens_File))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        assertScopeImageGolden(ref image, "menus.commands.file.encre")
        Swag.require(host.dismissPopupMenu())
    }

    let button = workspace.primary.commandsCaptionButton
    button.sigPressed.call(cast(*Button, button))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// Exercise the shipped opener and modal path, keeping the surrounding view in the image.
internal func assertScopeAnchoredMenuWith(host: *Testing.HeadlessHost, window: *ViewerWindow, golden: string, open: func||())
{
    window.revealViewerBar()
    window.applyLayout()
    host.finishAnimations()
    var captured: bool
    host.app.sigFrame += func|host, golden, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        let menu  = host.capturedPopupMenu()
        let sheet = host.capturedOptionSheet()
        Swag.require(menu != null or sheet != null)
        if menu
        {
            for item in menu.items where item and not item.separator and not item.label and item.name.text.count != 0
            {
                let title     = item.name.text.toString()
                let zoomLevel = title.count and Latin1.isDigit(title[0]) and Utf8.endsWith(title, " %")
                Swag.require(item.icon.isValid() == not zoomLevel, item.id)
            }
        }

        if sheet
        {
            for ref row in sheet.page.rows where row.kind == .Action or row.kind == .Link or row.kind == .Toggle
            {
                Swag.require(row.icon.isValid(), row.label.text)
            }
        }

        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        assertScopeImageGolden(ref image, golden)
        deref captured = true
        if menu
        {
            Swag.require(host.dismissPopupMenu())
        }
        else
        {
            sheet!.close()
        }
    }

    open()
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

internal func assertScopeAnchoredMenu(host: *Testing.HeadlessHost, window: *ViewerWindow, button: *IconButton, golden: string)
{
    assertScopeAnchoredMenuWith(host, window, golden, func|button|()
    {
        Swag.require(button.isVisible())
        button.sigPressed.call(cast(*Button, button))
    })
}

// On an empty history, both appearance settings fit on the first page.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("scope-appearance.html")
    defer discardIsolatedScopeFixture(fileName)
    expect File.writeAllText(fileName, "<html><body style='background:#fff;color:#262626'><h1>Reading a web page</h1><p>This document defines its own paper and ink.</p></body></html>")

    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    window.applyTheme(cast(u32, AppearanceTheme.Document))
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    host.surface.setTitle("Reading a web page.html")
    window.applyLayout()
    Swag.require(host.app.appearance == .Light)

    var page: OptionSheet.Page
    let paths = window.viewerRecentMenuPaths()
    window.describeWindowMenu(ref page, paths.toSlice())
    Swag.require(page.rows[1].kind == .Segments and page.rows[1].selected == 3)
    assertScopeAnchoredMenu(ref host, window, ref window.windowMenuCaptionButton.button, "appearance.document.papier")
}

// The window sheet lists recent files with both appearance settings still in view.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("cpp/sample.cpp"), false, 880, 490)
    let viewer = window.recentViewerKey()
    window.viewerRecent.clear()
    window.rememberViewerRecent(scopeTestFixturePath("cpp/code-example.cpp"), viewer)
    window.rememberViewerRecent(scopeTestFixturePath("cpp/field-station.cpp"), viewer)
    window.rememberViewerRecent(scopeTestFixturePath("cpp/sample.cpp"), viewer)

    var page: OptionSheet.Page
    let paths = window.viewerRecentMenuPaths()
    window.describeWindowMenu(ref page, paths.toSlice())
    Swag.require(page.rows[4].label == "Recent Files · Code")
    Swag.require(page.rows[5].label == "sample.cpp" and page.rows[5].closesSheet)
    assertScopeAnchoredMenu(ref host, window, ref window.windowMenuCaptionButton.button, "appearance.recent.encre")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: true, width: 960, height: 600)
    let explorer = unwrap window.explorer
    explorer.entries.add({name: "Illustrations", path: "Illustrations", directory: true, attempted: true})
    explorer.entries.add({name: "Notes.txt", path: "Notes.txt", attempted: true})
    showBoard(ref host, window, "Projects", "Documents")
    assertScopeAnchoredMenu(ref host, window, explorer.modeMenu, "menus.explorer.mode")
}

// The sort sheet shows one selected criterion and one descending-order switch.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false, width: 880, height: 560)
    let explorer = unwrap window.explorer
    explorer.entries.add({name: "Reports", path: "Reports", directory: true, attempted: true})
    explorer.entries.add({name: "Notes.txt", path: "Notes.txt", attempted: true})
    showBoard(ref host, window, "Projects", "Documents")
    explorer.sortBy(3, true)
    assertScopeAnchoredMenu(ref host, window, explorer.sortButton, "menus.explorer.sort.paper")
}

#[Swag.TestTag("golden")]
#test
{
    // The picture is alone in its folder, so its position among its siblings is not part of
    // what is recorded.
    let file = isolatedScopeFixture("png/title.png")
    defer discardIsolatedScopeFixture(file)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Picture.Panel, window.currentView)
    assertScopeAnchoredMenu(ref host, window, view.transformButton, "menus.image.transform")
    assertScopeAnchoredMenu(ref host, window, view.zoomLabel, "menus.image.zoom")
    assertScopeAnchoredMenu(ref host, window, ref view.playModeButton.button, "menus.image.playback")
}

#[Swag.TestTag("golden")]
#test
{
    var host:    Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("ttf/arabic.ttf"), true)
    let view    = assume cast(*Typeface.Panel, window.currentView)
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Font", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == Typeface.texts().ui_CharacterRange
    {
        assertScopeAnchoredMenuWith(ref host, window, "menus.font.range.paper", unwrap entry.run)
        return
    }

    Swag.require(false, "Character range missing from font commands")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("mid/groove.mid"), true)
    let view   = assume cast(*Midi.Panel, window.currentView)

    // Earlier MIDI tests exercise the persistent toggle; pin its value for this golden.
    view.setScaleHighlight(false)
    assertScopeAnchoredMenu(ref host, window, view.zoomLabel, "menus.midi.zoom.paper")
    assertScopeAnchoredMenu(ref host, window, view.optionsButton, "menus.midi.options.paper")
}

#[Swag.TestTag("golden")]
#test
{
    let file = createPdfFixture("scope-pdf.pdf")
    defer discardIsolatedScopeFixture(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    host.surface.setTitle("pdf/sample.pdf")
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    assertScopeAnchoredMenu(ref host, window, view.zoomLabel, "menus.pdf.zoom")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("html/page.html"), true)
    let view   = assume cast(*Html.Panel, window.currentView)
    assertScopeAnchoredMenu(ref host, window, view.zoomLabel, "menus.html.zoom.paper")
}

// A packaged document's archive alternative keeps the reader selector beside Information.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/sample.epub"), false)
    for choice, index in window.choices where choice.key == "archive"
    {
        window.selectViewer(cast(u32, index))
        break
    }

    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    assertScopeAnchoredMenuWith(ref host, window, "menus.viewer.choices.archive", func|window|()
    {
        Swag.require(window.runCommand(ViewerCommands.ViewAs))
    })
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), false)
    isolateScopeFileSequence(window)
    let view = assume cast(*PlainText.Panel, window.currentView)
    assertScopeAnchoredMenu(ref host, window, view.zoomLabel, "menus.text.zoom")
    assertScopeAnchoredMenu(ref host, window, view.optionsButton, "menus.text.options")
    window.showSearch()
    assertScopeAnchoredMenu(ref host, window, window.searchOptionsButton, "menus.search.options")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cpp/sample.cpp"), true)
    let view   = assume cast(*Code.Panel, window.currentView)
    assertScopeAnchoredMenu(ref host, window, unwrap view.zoomLabel, "menus.code.zoom.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/title.png"), false)
    for choice, index in window.choices where choice.key == "hex"
    {
        window.selectViewer(cast(u32, index))
        break
    }

    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*Hex.Panel, window.currentView)
    assertScopeAnchoredMenu(ref host, window, unwrap view.zoomLabel, "menus.hex.zoom")
    assertScopeAnchoredMenu(ref host, window, view.optionsButton, "menus.hex.options")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: true)
    let explorer = unwrap window.explorer
    for name in ["Alien.mkv", "Arrival.mkv", "Heat.mkv"]
    {
        explorer.entries.add({name: name, path: name, attempted: true})
    }

    showBoard(ref host, window, "Projects", "Films")
    explorer.forceBoard(true, .Posters)
    Swag.require(explorer.showsMedia())
    assertScopeAnchoredMenu(ref host, window, explorer.modeMenu, "menus.explorer.mode.films.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false, fixedVideoPreview: true)
    assertScopeAnchoredMenu(ref host, window, window.home.clearButton, "menus.home.clear")
}

// The menu that adds a pane names each side over its three forms, each glyph in its own hue.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    window.openFile(scopeTestFixturePath("cpp/sample.cpp"), remember: false)
    completeQueuedViewerFile(ref host, window)
    window.applyLayout()
    assertScopeAnchoredMenuWith(ref host, window, "menus.pane.add", func|window|()
    {
        window.showAddPaneMenu(window.paneBar)
    })
}

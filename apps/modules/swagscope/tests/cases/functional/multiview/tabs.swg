#global private

using Core, Gui, Pixel

// Caption labels are refreshed on the same live workspace and on return to English.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    registerAppStrings(ref host.app.resources)
    defer expect host.app.setLanguage(ReferenceLanguage)

    workspace.newTab()
    Swag.require(Utf8.startsWith(workspace.newTabButton.toolTip, "New Tab"))
    let count = workspace.scenes.count
    expect workspace.primary.appearanceButton.setAppearanceLanguage("fr")
    Swag.require(Utf8.startsWith(workspace.newTabButton.toolTip, "Nouvel onglet"))
    Swag.require(workspace.scenes.count == count)

    expect workspace.primary.appearanceButton.setAppearanceLanguage(ReferenceLanguage)
    Swag.require(Utf8.startsWith(workspace.newTabButton.toolTip, "New Tab"))
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let paths = [expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt")),
                 expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))]
    workspace.openScene(paths, .SideBySide)
    openViews(ref host, workspace)
    let pair = unwrap workspace.scene()
    pair.split = 0.62
    let history = workspace.primary
    let folder  = unwrap Path.directoryName(paths[0])
    history.togglePinnedFolder(folder)

    host.clickWnd(workspace.newTabButton)
    Swag.require(workspace.scenes.count == 2 and workspace.scene()!.views.isEmpty())
    let home = workspace.activeDocument().home
    completeHomeFolders(ref host, home)
    Swag.require(workspace.tabs.isVisible() and home.isVisible() and not home.isVacant())
    Swag.require(home.rows.count == 2 and Path.equals(home.rows[0].file, history.recent[0]))
    Swag.require(home.places.count == 1 and home.places[0].pinned and Path.equals(home.places[0].folder, folder))
    home.removeRow(0)
    Swag.require(history.recent.count == 1 and home.rows.count == 1)
    host.acceptModalFileDialog(scopeTestFixturePath("md/sample.md"))
    host.shortcut(.O, .Control)
    openViews(ref host, workspace)
    Swag.require(host.autoHandled and workspace.scenes.count == 2 and workspace.documentCount() == 1)
    Swag.require(Path.fileName(workspace.activeDocument().currentFile) == "sample.md")

    workspace.selectScene(0)
    openViews(ref host, workspace)
    Swag.require(workspace.scene() == pair and pair.layout == .SideBySide and pair.split == 0.62)
    let document = workspace.activeDocument()
    let closed   = document.runCommand(TabCommands.CloseOthers)
    Swag.require(closed and workspace.scenes.count == 1 and workspace.activeDocument() == document)
    let cleared = document.runCommand(TabCommands.CloseAll)
    Swag.require(cleared and workspace.scenes.isEmpty() and workspace.primary.home.isVisible())
}

#test
{
    let root   = Testing.tempFilePath("scope-tabs-", "")
    let folder = Path.combine(root, "folder")
    expect Directory.create(folder, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(folder, "needle.txt"), "text")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(root)
    let explorer = unwrap workspace.primary.explorer
    completeExplorer(ref host, explorer)
    explorer.navigate(folder)
    completeExplorer(ref host, explorer)
    explorer.setMode(.Details)
    explorer.filter.setText("needle")

    host.keyPress(.T, .Control)
    Swag.require(workspace.scenes.count == 2 and workspace.scene()!.views.isEmpty())
    host.acceptModalFileDialog(folder)
    host.shortcut(.E, .Control)
    openViews(ref host, workspace)
    let second = unwrap workspace.activeDocument().explorer
    completeExplorer(ref host, second)
    Swag.require(workspace.active == 1 and workspace.scenes.count == 2)
    second.setMode(.Details)
    second.filter.setText("another filter")

    workspace.selectScene(0)
    let first = unwrap workspace.activeDocument().explorer
    completeExplorer(ref host, first)
    Swag.require(Path.equals(first.listing.path, folder) and first.history.canGoBack())
    Swag.require(first.mode == .Details and first.filter.text() == "needle")
    workspace.selectScene(1)
    let resumed = unwrap workspace.activeDocument().explorer
    completeExplorer(ref host, resumed)
    Swag.require(resumed.mode == .Details and resumed.filter.text() == "another filter")
}

// A Places view survives a restart both on its own and as the source of a linked pane.
#test
{
    for paired in [false, true]
    {
        let settings = Testing.tempFilePath("scope-places-session-", ".scc")
        defer catch File.delete(settings)
        scope
        {
            var host: Testing.HeadlessHost
            let workspace = testWorkspace(ref host)
            defer host.shutdown()
            host.app.setStatePath(settings)
            let window = workspace.primary
            if paired
            {
                window.openExplorer(scopeTestFixturePath("txt"))
                completeExplorer(ref host, unwrap window.explorer)
                Swag.require(window.runCommand(SceneCommands.ExplorerPane))
            }

            Swag.require(window.runCommand(ViewerCommands.Places))
            Swag.require(window.explorer!.showingPlaces())
            workspace.destroy()
            host.pump()
        }

        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        host.app.setStatePath(settings)
        expect host.app.loadState()
        Swag.require(workspace.restored.count == 1 and workspace.restored[0].views[0].places)
        Swag.require(workspace.restored[0].views[0].path.isEmpty())
        workspace.scanSavedScenes()
        Swag.require(not workspace.restoreScan.started)
        workspace.restoreScenes()

        let document = workspace.activeDocument()
        let explorer = unwrap document.explorer
        Swag.require(document.isExploring() and explorer.showingPlaces() and not explorer.load.started)
        Swag.require(workspace.tabs.label(0) == appStrings().home_Places)
        if not paired
        {
            Swag.require(document.runCommand(SceneCommands.ExplorerPane))
        }

        let scene  = unwrap workspace.scene()
        let reader = unwrap scene.views[scene.viewInCell(1)].document
        Swag.require(scene.links.explorer and workspace.explorerPaneOpen(document) and reader.home.isVacant())
        discard host.renderSettled(ref host.surfaceWnd)
        Swag.require(reader.home.empty!.closePane.isVisible())
        host.clickWnd(reader.home.empty.closePane)
        Swag.require(scene.views.count == 1 and scene.cellCount() == 1 and scene.views[0].document == document)
    }
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()
    let created = workspace.activeDocument().runCommand(TabCommands.NewGrid)
    Swag.require(created and workspace.tabs.isVisible())
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.isEmpty() and scene.cellCount() == 4)

    let saved = saveViewerState(workspace.primary)
    workspace.closeTabs()
    loadViewerState(workspace.primary, saved.toSlice())
    workspace.restoreScenes()
    let restored = unwrap workspace.scene()
    Swag.require(restored.views.isEmpty() and restored.layout == .Grid2 and restored.cellCount() == 4)

    var point = workspace.localToSurface(workspace.gridCellRect(restored, 2).center())
    host.surface.surfaceToScreen(ref point)
    let paths  = [scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")]
    let effect = host.dropFiles(point, [paths[0].toString(), paths[1].toString()])
    Swag.require(effect == .Copy and workspace.scenes.count == 1 and workspace.documentCount() == 2)
    Swag.require(restored.cellOf(0) == 2 and restored.cellOf(1) == 3 and restored.layout == .Grid2)
    openViews(ref host, workspace)
    workspace.closeView()
    workspace.closeView()
    Swag.require(workspace.scene() == restored and restored.views.isEmpty() and restored.cellCount() == 4)

    let closed = workspace.activeDocument().runCommand(TabCommands.Close)
    Swag.require(closed and workspace.scenes.isEmpty() and workspace.primary.home.isVisible())
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    let first = unwrap workspace.scene()

    host.acceptModalFileDialog(scopeTestFixturePath("md/sample.md"))
    let opened = workspace.activeDocument().runCommand(TabCommands.OpenFile)
    openViews(ref host, workspace)
    Swag.require(opened and host.autoHandled and workspace.scenes.count == 2 and workspace.active == 1)
    Swag.require(workspace.scene()!.manual and Path.fileName(workspace.activeDocument().currentFile) == "sample.md")

    let tabs  = workspace.tabs
    var point = tabs.localToSurface(tabs.items[0].rect.center())
    host.surface.surfaceToScreen(ref point)
    host.clickPopupMenuItemWhenShown(TabCommands.CloseOthers)
    host.click(point, .Right)
    Swag.require(host.autoHandled and workspace.scenes.count == 1 and workspace.scene() == first)
    openViews(ref host, workspace)
    Swag.require(Path.fileName(workspace.activeDocument().currentFile) == "sample.cpp")
}

#test
{
    let root   = Testing.tempFilePath("scope-tab-layout-", "")
    let folder = Path.combine(root, "design")
    expect Directory.create(folder, recurse: true)
    defer catch Directory.delete(root, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, dpiScale: 1.5)
    defer host.shutdown()
    workspace.openDocument(folder, newTab: true)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let document = workspace.activeDocument()
    let explorer = unwrap document.explorer
    completeExplorer(ref host, explorer)

    let tabs  = workspace.tabs
    let name  = workspace.sceneName(scene)
    let font  = tabs.font()
    let item  = tabs.items[0].rect
    let glyph = SceneTabs.GlyphSize + SceneTabs.GlyphGap
    let width = item.width - SceneTabs.Leading - glyph - SceneTabs.CloseGap - SceneTabs.CloseSize - tabs.closeTrailing()
    Swag.require(name == "design" and tabs.isExplorerTab(0) and tabs.hasGlyph(0))
    Swag.require(width == Math.ceil(Painter.measureStringSnapped(name, font, deviceScale: tabs.deviceScale())))
    Swag.require(Painter.elideString(name, font, width, tabs.deviceScale()) == name)
    let addRect     = workspace.newTabButton.surfaceRect()
    let groupCenter = (tabs.surfaceRect().x + addRect.right()) * 0.5
    Swag.require(Math.abs(groupCenter - host.surfaceWnd.clientRect().horzCenter()) <= 0.5)

    let button = workspace.mediaTransport
    Swag.require(button.isVisible() and scene.layout == .Single)
    Swag.require(not document.sendComputeCommandStateEvent(MediaCommands.Transport).hidden)
    host.clickPopupMenuItemWhenShown(SceneCommands.Layouts[4])
    host.clickWnd(button)
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and workspace.scene() == scene and workspace.activeDocument() == document)
    Swag.require(scene.layout == .Grid2 and scene.cellCount() == 4 and scene.views.count == 1)
    Swag.require(Path.equals(explorer.listing.path, folder))

    workspace.closeTabs()
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, unwrap workspace.primary.explorer)
    Swag.require(workspace.scene() and workspace.tabs.isVisible() and button.isVisible())
    workspace.primary.closeFile()
    Swag.require(button.isLocallyVisible())
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, workspace.primary.explorer)
    host.clickPopupMenuItemWhenShown(SceneCommands.Layouts[1])
    let opened = workspace.primary.runCommand(MediaCommands.Transport)
    host.pumpPostedEvents()
    Swag.require(opened and host.autoHandled and workspace.scene()!.layout == .SideBySide)
}

// The grid opens at its painted position while the caption adapts to a single file.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, dpiScale: 1.5)
    defer host.shutdown()
    host.setReducedMotion(false)
    let code   = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let folder = unwrap Path.directoryName(code)
    workspace.openScene([code], .Auto)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let document = workspace.activeDocument()
    let grid     = workspace.mediaTransport
    let newTab   = workspace.newTabButton
    let recent   = document.windowMenuCaptionButton

    Swag.require(grid.isVisible() and grid.isEnabled() and recent.isVisible())
    var point = grid.presentationRect().center()
    host.surface.surfaceToScreen(ref point)
    Swag.require(host.mouseTargetAt(point) == grid, "The painted grid button must receive the click")
    host.clickPopupMenuItemWhenShown(SceneCommands.Layouts[1])
    host.click(point)
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and scene.layout == .SideBySide and scene.views.count == 1)

    let gap     = grid.themeMetrics().wnd_CaptionActionGap
    let tabRect = workspace.tabs.surfaceRect()
    let addRect = newTab.surfaceRect()
    Swag.require(Math.abs(addRect.x - tabRect.right() - SceneTabs.Gap) < 1)
    Swag.require(Math.abs(grid.presentationRect().right() + gap - recent.presentationRect().x) < 0.01)

    host.keyPress(.Right, .CtrlAlt)
    Swag.require(scene.viewInCell(1) == 0)
    var left = workspace.localToSurface(emptyCellPoint(workspace, 0))
    host.surface.surfaceToScreen(ref left)
    host.click(left)
    Swag.require(workspace.vacancy and workspace.vacantCell == 0)
    host.acceptModalFileDialog(folder)
    host.shortcut(.E, .Control)
    let explorer = unwrap workspace.activeDocument().explorer
    completeExplorer(ref host, explorer)
    Swag.require(host.autoHandled and Path.equals(explorer.listing.path, folder))
    Swag.require(scene.views.count == 2 and scene.cellOf(scene.active) == 0)
    Swag.require(scene.views[scene.viewInCell(1)].document == document and Path.equals(document.currentFile, code))

    workspace.openDocument(scopeTestFixturePath("txt/sample.txt"), newTab: true)
    Swag.require(workspace.sceneCaptionPending)
    host.clickPopupMenuItemWhenShown(SceneCommands.Layouts[3])
    host.clickWnd(grid)
    host.pumpPostedEvents()
    openViews(ref host, workspace)
    Swag.require(host.autoHandled and workspace.scene()!.layout == .Stacked)
}

// File and directory commands in an inactive tab's menu still target the clicked tab.
#test
{
    let folder = Testing.tempFilePath("scope-tab-location-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let file      = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 880, height: 420)
    defer host.shutdown()
    workspace.openDocument(file, newTab: true)
    openViews(ref host, workspace)
    workspace.openDocument(folder, newTab: true)
    openViews(ref host, workspace)
    completeExplorer(ref host, unwrap workspace.activeDocument().explorer)

    let fileMenu = workspace.activeDocument().createFileActionsMenu()
    var checked: bool
    host.app.sigFrame += func|host = ref host, fileMenu, ref checked|(_)
    {
        if checked
        {
            return
        }

        let menu = host.capturedPopupMenu()
        if not menu
        {
            return
        }

        let area   = host.surfaceWnd.surfaceRect()
        let shadow = menu.themeMetrics().menuPopup_ShadowSize
        Swag.require(menu.surfaceRect().bottom() <= area.bottom() + shadow)
        checked = true
        Swag.require(host.openPopupSubMenu(appStrings().lens_File))
        let actions = unwrap host.capturedPopupMenu()
        Swag.require(actions.surfaceRect().bottom() <= area.bottom() + shadow)

        for item, index in actions.items where item and not item.separator and not item.hidden
        {
            Swag.require(item.icon.isValid(), item.id)
            for peer, next in actions.items where next > index and peer and not peer.separator and not peer.hidden
            {
                Swag.require(item.icon.index != peer.icon.index, item.id)
            }
        }

        for item in fileMenu.items where item and not item.separator
        {
            var found = false
            for row in actions.items where row and row.id == item.id and not row.hidden
            {
                found = row.icon.index == item.icon.index
                break
            }

            Swag.require(found, item.id)
        }

        Swag.require(host.clickPopupMenuItem(ViewerCommands.CopyPath))
    }

    let tabs  = workspace.tabs
    var point = tabs.localToSurface(tabs.items[0].rect.center())
    host.surface.surfaceToScreen(ref point)
    host.click(point, .Right)
    host.app.sigFrame.clear()
    fileMenu.destroy()
    Swag.require(checked and Path.equals(Clipboard.getString(), file) and workspace.active == 1)

    workspace.selectScene(0)
    openViews(ref host, workspace)
    point = tabs.localToSurface(tabs.items[1].rect.center())
    host.surface.surfaceToScreen(ref point)
    host.clickPopupMenuItemWhenShown(ViewerCommands.CopyLocation)
    host.click(point, .Right)
    Swag.require(host.autoHandled and Path.equals(Clipboard.getString(), folder) and workspace.active == 0)

    host.clickPopupMenuItemWhenShown(TabCommands.OpenItem)
    host.click(point, .Right)
    openViews(ref host, workspace)
    Swag.require(host.autoHandled and workspace.scenes.count == 3 and workspace.active == 2)
    Swag.require(Path.equals(workspace.scene()!.views[0].path, folder) and workspace.activeDocument().isExploring())
}

// The name of a grid cell offers the actions of its file, as the tab of a single file does. They
// act on the cell pointed at, which becomes the active one, and the menu closes that file.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let first  = expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt"))
    let second = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    workspace.openScene([first, second], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    workspace.selectView(0)
    discard host.renderSettled(ref host.surfaceWnd)

    let document = unwrap scene.views[1].document
    var point    = document.paneBar.localToSurface(Math.Point{document.paneBar.address.position.right() + 4, Explorer.HeaderHeight * 0.5})
    host.surface.surfaceToScreen(ref point)
    host.clickPopupMenuItemWhenShown(ViewerCommands.CopyPath)
    host.click(point, .Right)
    Swag.require(host.autoHandled and scene.active == 1 and Path.equals(Clipboard.getString(), second))

    host.clickPopupMenuItemWhenShown(ViewerCommands.Close)
    host.click(point, .Right)
    Swag.require(host.autoHandled and scene.views.count == 2 and Path.equals(scene.views[0].path, first))
    Swag.require(workspace.isEmptyView(document))
}

// Switching between Explorer and file actions keeps each visible caption glyph on its hit target.
#test
{
    let folder = Testing.tempFilePath("scope-caption-folders-", "")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([folder, scopeTestFixturePath("txt/sample.txt")], .SideBySide)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let explorer = unwrap scene.views[0].document
    let reader   = unwrap scene.views[1].document
    completeExplorer(ref host, unwrap explorer.explorer)

    let layout      = workspace.mediaTransport
    let newTab      = workspace.newTabButton
    let start       = layout.position.x
    let startNewTab = newTab.position.x
    host.setReducedMotion(false)
    host.clickWnd(reader.readingLine)
    Swag.require(workspace.activeDocument() == reader)

    Swag.require(layout.position.x >= start)
    Swag.require(Math.abs(newTab.surfaceRect().x - workspace.tabs.surfaceRect().right() - SceneTabs.Gap) < 0.5)
    var point = layout.presentationRect().center()
    host.surface.surfaceToScreen(ref point)
    Swag.require(host.mouseTargetAt(point) == layout)
    point = newTab.presentationRect().center()
    host.surface.surfaceToScreen(ref point)
    Swag.require(host.mouseTargetAt(point) == newTab)

    host.clickWnd(explorer.documentPanel)
    Swag.require(workspace.activeDocument() == explorer)
    Swag.require(layout.presentationRect().x == start and newTab.presentationRect().x == startNewTab)
}

// The tabs share the strip with the commands and the actions and never leave it. Past what fits,
// the inactive tabs close up, then the rest go into a last chip that lists them; a narrow window
// keeps the active tab and its place among the others.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 900)
    defer host.shutdown()
    let names = ["cpp/sample.cpp", "txt/comprehensive.txt", "png/sample.png", "srt/sample.srt", "png/title.png", "svg/sample.svg",
                 "txt/sample.txt", "odt/sample.odt", "ods/sample.ods", "docx/sample.docx", "wav/sample.wav", "epub/sample.epub"]
    for name in names
    {
        workspace.openDocument(scopeTestFixturePath(name), newTab: true)
        openViews(ref host, workspace)
    }

    Swag.require(workspace.scenes.count == names.count and workspace.active == names.count - 1)
    let tabs  = workspace.tabs
    let frame = ref host.surfaceWnd
    let room  = frame.captionContentRect()
    let rect  = tabs.surfaceRect()
    let add   = workspace.newTabButton.surfaceRect()
    Swag.require(tabs.isLocallyVisible() and frame.titleHidden)
    Swag.require(rect.x >= room.x and rect.right() <= room.right() + 0.5 and rect.bottom() <= frame.stripInset())
    Swag.require(add.x >= rect.right() and add.right() <= room.right() + 0.5)
    Swag.require(Math.abs(add.x - rect.right() - SceneTabs.Gap) < 1)
    Swag.require(tabs.hidden.count > 0 and tabs.itemOf(workspace.active) < tabs.items.count)
    Swag.require(tabs.items.back().scene == Swag.U64.Max)
    Swag.require(tabs.moreText == Format.toString("+%", tabs.hidden.count))
    Swag.require(tabs.items.count + tabs.hidden.count == names.count + 1)
    for item in tabs.items where item.scene != workspace.active and item.scene != Swag.U64.Max
    {
        let label = tabs.label(item.scene)
        let glyph = tabs.hasGlyph(item.scene) ? SceneTabs.GlyphSize + SceneTabs.GlyphGap : 0
        let width = item.rect.width - SceneTabs.Leading - glyph - SceneTabs.CloseGap - SceneTabs.CloseSize - tabs.closeTrailing()
        let fits  = Painter.elideString(label, tabs.font(), width, tabs.deviceScale()) == label
        Swag.require(item.rect.width >= SceneTabs.MinWidth - 0.5 or fits)
    }

    // The chip lists the scenes left out and opens the one chosen.
    let target = tabs.hidden[0]
    var point  = tabs.localToSurface(tabs.items.back().rect.center())
    host.surface.surfaceToScreen(ref point)
    Swag.require(target == 0)
    let label = tabs.label(target)
    host.activateOptionRowWhenShown(label)
    host.click(point)
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and workspace.active == target)
    Swag.require(tabs.itemOf(target) < tabs.items.count)
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 520)
    defer host.shutdown()
    for name in ["txt/comprehensive.txt", "srt/sample.srt", "cpp/sample.cpp", "txt/sample.txt", "svg/sample.svg"]
    {
        workspace.openDocument(scopeTestFixturePath(name), newTab: true)
        openViews(ref host, workspace)
    }

    // Only the active tab and its place among the others are left in a narrow window.
    workspace.selectScene(2)
    openViews(ref host, workspace)
    let tabs = workspace.tabs
    Swag.require(tabs.isLocallyVisible() and tabs.items.count == 2 and tabs.items[0].scene == 2)
    Swag.require(tabs.moreText == "3 / 5")
}

// File and layout tabs have a glyph. An empty single-view tab has none.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let first  = scopeTestFixturePath("txt/comprehensive.txt")
    let second = scopeTestFixturePath("cpp/sample.cpp")
    let third  = scopeTestFixturePath("md/sample.md")
    workspace.openDocument(first)
    openViews(ref host, workspace)
    workspace.openScene([first, second], .SideBySide)
    openViews(ref host, workspace)
    workspace.openScene([first, second], .Stacked)
    openViews(ref host, workspace)
    workspace.openScene([first, second, third], .Columns3)
    openViews(ref host, workspace)
    workspace.openScene([first, second, third], .Grid2)
    openViews(ref host, workspace)
    workspace.newTab(.Auto)

    let tabs = workspace.tabs
    let want = [SceneLayout.Single, .SideBySide, .Stacked, .Columns3, .Grid2, .Auto]
    Swag.require(workspace.scenes.count == want.count)
    for layout, index in want
    {
        Swag.require(tabs.glyphLayout(cast(u64, index)) == layout)
        Swag.require(tabs.hasGlyph(cast(u64, index)))
    }

    workspace.newTab(.Single)
    Swag.require(tabs.glyphLayout(workspace.active) == .Single and not tabs.hasGlyph(workspace.active))

    // A maximized view does not change what the tab says about its scene.
    workspace.scenes[4]!.maximized = true
    Swag.require(tabs.glyphLayout(4) == .Grid2)
}

#global private

using Core, Gui, Pixel

// The grid sheet lists its layout choices directly and groups the pane actions.
#test
{
    let file = Testing.tempFilePath("scope-layout-picker-", ".txt")
    defer catch File.delete(file)
    discard expect File.writeAllText(file, "Layout")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    workspace.openDocument(file)
    openViews(ref host, workspace)

    let menu = workspace.createGridMenu()
    defer menu.destroy()
    Swag.require(menu.items[0]!.label and menu.items[0]!.name.text == appStrings().scene_Layout)
    for id, index in SceneCommands.Layouts
    {
        Swag.require(menu.items[index + 1]!.id == id)
    }

    var addPane, firstSetup, secondSetup: bool
    for item in menu.items where item
    {
        addPane     = addPane or (item.name.text == appStrings().scene_PaneAdd and item.popup != null)
        firstSetup  = firstSetup or item.id == SceneCommands.ExplorerFile
        secondSetup = secondSetup or item.id == SceneCommands.ExplorerExplorerFile
    }

    Swag.require(addPane and firstSetup and secondSetup)

}

// Folder / File starts from a chosen folder on a blank tab and opens selected files in its reader.
#test
{
    let folder = Testing.tempFilePath("scope-layout-picker-empty-", "")
    let file   = Path.combine(folder, "Alpha.txt")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(file, "Alpha")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    workspace.newTab()
    Swag.require(workspace.mediaTransport.isVisible())

    let folderFile = workspace.primary.sendComputeCommandStateEvent(SceneCommands.ExplorerFile)
    let twoFolders = workspace.primary.sendComputeCommandStateEvent(SceneCommands.ExplorerExplorerFile)
    Swag.require(not folderFile.hidden and
                 not folderFile.disabled and
                 not twoFolders.hidden and
                 not twoFolders.disabled)
    host.acceptModalFileDialog(folder)
    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerFile))
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let explorer = unwrap scene.views[scene.viewInCell(0)].document
    let reader   = unwrap scene.views[scene.viewInCell(1)].document
    completeExplorer(ref host, unwrap explorer.explorer)
    Swag.require(scene.layout == .SideBySide and scene.views.count == 2 and reader.currentFile.isEmpty())
    Swag.require(Path.equals(explorer.explorer.listing.path, folder))
    Swag.require(workspace.openLinkedExplorerFile(explorer, file))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, file) and scene.views[scene.viewInCell(1)].document == reader)
}

// Folder / Folder / File also starts from the chosen base folder in a blank tab.
#test
{
    let folder = Testing.tempFilePath("scope-layout-picker-two-empty-", "")
    let file   = Path.combine(folder, "Alpha.txt")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(file, "Alpha")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    workspace.newTab()
    host.acceptModalFileDialog(folder)
    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerExplorerFile))
    openViews(ref host, workspace)

    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .Columns3 and scene.views.count == 3)
    let left   = unwrap scene.views[scene.viewInCell(0)].document
    let middle = unwrap scene.views[scene.viewInCell(1)].document
    let reader = unwrap scene.views[scene.viewInCell(2)].document
    completeExplorer(ref host, unwrap left.explorer)
    completeExplorer(ref host, unwrap middle.explorer)
    Swag.require(Path.equals(left.explorer.listing.path, folder) and
                 Path.equals(middle.explorer.listing.path, folder) and
                 reader.currentFile.isEmpty())
    Swag.require(workspace.openLinkedExplorerFile(middle, file))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, file) and scene.views[scene.viewInCell(2)].document == reader)
}

// A lone Explorer can open a linked layout and already owns its tab.
#test
{
    let folder = Testing.tempFilePath("scope-layout-picker-solo-explorer-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, unwrap workspace.primary.explorer)

    Swag.require(workspace.scene() and workspace.tabs.isVisible())
    let state = workspace.primary.sendComputeCommandStateEvent(SceneCommands.ExplorerFile)
    Swag.require(not state.hidden and not state.disabled)
    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerFile))
    openViews(ref host, workspace)

    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .SideBySide and scene.views.count == 2)
    Swag.require(scene.views[scene.viewInCell(0)].document == workspace.primary)
}

// The layouts sheet also adds a pane: its row opens the two-column menu.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    Swag.require(workspace.documentCount() == 1)

    host.openPopupSubMenuWhenShown(appStrings().scene_PaneAdd)
    host.thenClickPopupMenuItem("scope.pane.add")
    host.clickWnd(workspace.mediaTransport)
    for _ in 8
    {
        host.finishAnimations()
        host.pump()
    }

    Swag.require(workspace.scene()!.views.count == 2)
}

// Every way of reading a file says what it gives under its name.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    for ref plugin in workspace.primary.index.plugins
    {
        Swag.require(viewerChoiceDetail(plugin.key.toString(), recommended: false).count != 0, plugin.key.toString())
    }
}

// The same compact form menu opens in grid cells and in a wide single pane.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("srt/sample.srt")]
    workspace.openScene(files, .Grid3)
    openViews(ref host, workspace)
    for layout in [SceneLayout.Grid3, .Single]
    {
        workspace.setLayout(layout)
        host.finishAnimations()
        let bar = workspace.activeDocument().paneBar
        checkPaneBar(bar)

        var inspected: bool
        var frames: u32
        host.app.sigFrame += func|host = ref host, ref inspected, ref frames|(_)
        {
            frames += 1
            Swag.require(frames <= 60, "The pane form menu did not close")
            if let menu = host.capturedPopupMenu() where not inspected
            {
                inspected = true
                Swag.require(menu.items.count == 3)
                for item, index in menu.items
                {
                    let row = unwrap item
                    Swag.require(row.icon.isValid() and row.checked == (PaneSelector.Forms[index] == .File))
                    Swag.require(row.rg.has(.ExclusiveGroup))
                }

                var escape = KeyEvent{kind: .Pressed, key: .Escape}
                menu.handleKeyboard(ref escape)
            }
        }

        host.clickWnd(bar.form.button)
        host.app.sigFrame.clear()
        Swag.require(inspected)
    }

    host.clickPopupMenuItemWhenShown(PaneCommands.SetKind)
    host.clickWnd(workspace.activeDocument().paneBar.form.button)
    host.pumpPostedEvents()
    let window = workspace.activeDocument()
    Swag.require(host.autoHandled and window.paneForm() == .Tree)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    let selector = explorer.paneForm
    Swag.require(selector.button.toolTip == appStrings().scene_FormTree)
    Swag.require(explorer.address.surfaceRect().x == selector.surfaceRect().right())
}

// Even a bare file has a root menu, independent of the width and viewer label.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 900)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp")], .Single)
    openViews(ref host, workspace)
    let bar = workspace.activeDocument().paneBar
    let path = bar.address.breadcrumb
    // Cross the viewer label threshold in both directions. The file glyph moves to the name only
    // when the viewer selector disappears. The root always opens the same navigation menu.
    for width in [900, 440, 439, 340, 339, 260, 340, 440, 900]
    {
        host.surfaceWnd.resize(cast(f32, width), 640)
        host.surfaceWnd.applyLayout()
        host.finishAnimations()
        checkPaneBar(bar)
        Swag.require(path.items.back().icon.isValid() != bar.choices.isLocallyVisible())
    }

    for width in [260, 320, 400, 480, 640, 800, 999, 1000, 1280, 1920, 320]
    {
        host.surfaceWnd.resize(cast(f32, width), 640)
        host.surfaceWnd.applyLayout()
        host.finishAnimations()
        // Resizing across the viewer threshold rebuilds the real path. Exercise a root leaf.
        path.clear()
        path.addItem("sample.cpp", hasArrow: false)
        bar.address.refreshPath()
        path.layout()
        Swag.require(path.overflowAlways and path.overflowIcon == .PathRoot)
        Swag.require(path.items[0].bodyRect.x >= path.themeMetrics().control_DialogHeight)
        let rect = path.surfaceRect()
        var point = Math.Point{rect.x + path.themeMetrics().control_DialogHeight * 0.5, rect.vertCenter()}
        Swag.require(host.surfaceWnd.windowAt(point.x, point.y) == path)
        var inspected: bool
        host.app.sigFrame += func|host = ref host, ref inspected|(_)
        {
            if let menu = host.capturedPopupMenu() where not inspected
            {
                Swag.require(menu.items.count == 5)
                Swag.require(menu.items[0]!.id == ViewerCommands.ChooseFolder)
                Swag.require(menu.items[1]!.id == ViewerCommands.Places)
                Swag.require(menu.items[2]!.separator)
                Swag.require(menu.items[3]!.id == ViewerCommands.Locate)
                Swag.require(menu.items[3]!.icon.index == cast(s32, ThemeIcons.GoTo))
                Swag.require(menu.items[4]!.id == ViewerCommands.CopyPath)
                Swag.require(menu.items[4]!.icon.index == cast(s32, ThemeIcons.Copy))
                inspected = true
                Swag.require(host.dismissPopupMenu())
            }
        }

        host.surface.surfaceToScreen(ref point)
        host.click(point)
        host.app.sigFrame.clear()
        Swag.require(inspected)
    }
}

// A parent that would fit only by using the space beside the actions stays in overflow.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 900)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp")], .Single)
    openViews(ref host, workspace)
    let bar = workspace.activeDocument().paneBar
    let path = bar.address.breadcrumb
    let icon = path.items.back().icon
    path.clear()
    path.addItem("Illustrations and typography")
    path.addItem("sample.cpp", icon, hasArrow: false)
    path.layout()
    let full = path.items.back().bodyRect.right()
    let leaf = path.items.back().bodyRect.width
    let arrow = path.items[0].arrowRect
    Swag.require(arrow.width == 16 and path.padX == 2)
    let point = path.localToSurface(arrow.center())
    Swag.require(host.surfaceWnd.windowAt(point.x, point.y) == path)

    // Keep the three form buttons and the icon-only viewer at both widths.
    let tight = 900 - bar.address.position.width + full + 20
    for width in [tight, 900.0_f32, tight]
    {
        host.surfaceWnd.resize(width, 640)
        host.surfaceWnd.applyLayout()
        host.finishAnimations()
        path.layout()
        Swag.require(path.items[0].bodyRect.isEmpty() == (width == tight))
        Swag.require(path.items.back().bodyRect.width == leaf)
        let end = path.localToSurface(path.items.back().bodyRect.center()).x + leaf * 0.5
        Swag.require(bar.choices.surfaceRect().x - end >= 72)
    }
}

// Sweep both directions through the transitions with a translated viewer name.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    registerAppStrings(ref host.app.resources)
    defer expect host.app.setLanguage(ReferenceLanguage)
    for language in [ReferenceLanguage, "fr"]
    {
        expect host.app.setLanguage(language)
        host.notify(.LanguageChanged)
        for width in [2100, 2000, 1998, 1440, 1280, 1278, 880, 878, 680, 678, 560, 400, 320, 960, 1600]
        {
            host.surfaceWnd.resize(cast(f32, width), 640)
            host.surfaceWnd.applyLayout()
            host.finishAnimations()
            for view in scene.views
            {
                let bar = (unwrap view.document).paneBar
                Swag.require(bar.isVisible())
                checkPaneBar(bar)
            }

            // Isolate layout from decoding. Exercise the real names and glyphs of
            // every registered viewer, including the longest translated names.
            let window = workspace.activeDocument()
            let choice = ref window.choices[window.activeChoiceIndex]
            let original = choice.pluginIndex
            for ref plugin, index in window.index.plugins
            {
                choice.pluginIndex = index
                window.paneBar.refresh()
                checkPaneBar(window.paneBar)
                let chip = window.paneBar.choices
                if chip.isLocallyVisible()
                {
                    Swag.require(chip.text().count == 0)
                    Swag.require(chip.toolTip == Format.toString("% · %", appStrings().lens_ViewAs, plugin.displayName()))
                    Swag.require(window.paneBar.address.position.width >= Explorer.CrumbMinimum)
                }
            }

            choice.pluginIndex = original
            window.paneBar.refresh()
            if language == "fr"
            {
                Swag.require(window.paneBar.more.toolTip == "Menu du volet")
            }
        }
    }
}

#global private

using Core, Gui, Pixel

// The grid sheet lists its layout choices directly, followed by the Explorer arrangements.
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

    var options: OptionSheet.Page
    workspace.describeTransport(ref options)
    Swag.require(options.rows.count == SceneCommands.LayoutValues.count + 4)
    for index in 0 until SceneCommands.LayoutValues.count
    {
        Swag.require(options.rows[index].kind == .Choice)
    }

    let divider = SceneCommands.LayoutValues.count
    Swag.require(options.rows[divider].kind == .Heading and
                 options.rows[divider].label == appStrings().scene_ExplorerSetups)
    Swag.require(options.rows[divider + 1].kind == .Action and
                 options.rows[divider + 1].label == appStrings().scene_ExplorerFile)
    Swag.require(options.rows[divider + 2].kind == .Action and
                 options.rows[divider + 2].label == appStrings().scene_ExplorerExplorerFile)
    Swag.require(options.rows[divider + 3].kind == .Action and
                 options.rows[divider + 3].label == appStrings().scene_PaneAdd)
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

    var options: OptionSheet.Page
    workspace.describeTransport(ref options)
    Swag.require(options.rows.count == SceneCommands.LayoutValues.count + 4)
    for index in 0 until SceneCommands.LayoutValues.count
    {
        Swag.require(options.rows[index].kind == .Choice)
    }

    let divider = SceneCommands.LayoutValues.count
    Swag.require(options.rows[divider].kind == .Heading and
                 options.rows[divider + 1].kind == .Action and
                 not options.rows[divider + 1].disabled and
                 options.rows[divider + 2].kind == .Action and
                 not options.rows[divider + 2].disabled)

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

    host.activateOptionRowWhenShown(appStrings().scene_PaneAdd)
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

// The cells of a grid keep one button for their form, at rest too; a wide pane keeps the three.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let cpp   = scopeTestFixturePath("cpp/sample.cpp")
    let text  = scopeTestFixturePath("txt/comprehensive.txt")
    let caps  = scopeTestFixturePath("srt/sample.srt")
    let files = [cpp, text, caps]
    workspace.openScene(files, .Grid3)
    openViews(ref host, workspace)
    host.finishAnimations()
    let scene = unwrap workspace.scene()
    for view in scene.views
    {
        let bar = (unwrap view.document).paneBar
        Swag.require(bar.clientRect().width < PaneSelector.FoldWidth and bar.form.folded)
    }

    let selector = workspace.activeDocument().paneBar.form
    var inspected = false
    host.app.sigFrame += func|host = ref host, ref inspected|(_)
    {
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

            Swag.require(host.dismissPopupMenu())
        }
    }

    host.clickWnd(selector.buttons[2])
    host.app.sigFrame.clear()
    Swag.require(inspected and selector.buttons[2].isChecked)

    workspace.setLayout(.Single)
    host.finishAnimations()
    Swag.require(not workspace.activeDocument().paneBar.form.folded)
    host.clickWnd(selector.buttons[2])
    Swag.require(selector.buttons[2].isChecked)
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
    // Cross both thresholds in both directions. The file glyph moves to the name only
    // when the viewer selector disappears. The root always opens the same navigation menu.
    for width in [900, 440, 439, 340, 339, 260, 340, 440, 900]
    {
        host.surfaceWnd.resize(cast(f32, width), 640)
        host.surfaceWnd.applyLayout()
        host.finishAnimations()
        checkPaneBar(bar)
        Swag.require(bar.form.folded == (bar.clientRect().width < PaneSelector.FoldWidth))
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

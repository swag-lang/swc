#global private

using Core, Gui, Pixel

// The information takes its lane from the Explorer, whose tools follow, and gives it back whole.
#test
{
    var host: Testing.HeadlessHost
    host.setup(880, 420)
    registerAppStrings(ref host.app.resources)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.entries.add({name: "Films", path: "C:/Films", directory: true, attempted: true})
    explorer.fill()
    explorer.show()
    window.applyLayout()

    let line      = unwrap explorer.tools.parent
    let fullRight = line.clientRect().right()
    explorer.showInformation()
    Swag.require(window.infoSheet.docked and window.infoSheet.isLocallyVisible())
    Swag.require(line.clientRect().right() < fullRight)
    Swag.require(line.surfaceRect().right() <= window.infoSheet.surfaceRect().x)
    window.closeInformation()
    Swag.require(line.clientRect().right() == fullRight and not window.infoSheet.isLocallyVisible())
    Swag.require(Math.abs(explorer.tools.position.right() - line.clientRect().right()) < 0.5)

    window.resize(680, 420)
    window.applyLayout()
    Swag.require(Math.abs(explorer.tools.position.right() - line.clientRect().right()) < 0.5)
}

// Docked, the information stands under the strip down to the bottom of the pane; in full screen it
// floats below the header line.
#test
{
    for language, index in [ReferenceLanguage, "fr"]
    {
        var host: Testing.HeadlessHost
        host.setup(960, 680, index == 0 ? 1.0 : 1.5)
        shipFrame(ref host)
        registerAppStrings(ref host.app.resources)
        expect host.app.setLanguage(language)
        defer discard catch host.app.setLanguage(ReferenceLanguage)
        let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        let explorer = Explorer.create(window.documentPanel, window)
        window.explorer       = explorer
        window.explorerActive = true
        explorer.entries.add({name: "Films", path: "C:/Films", directory: true, attempted: true})
        explorer.fill()
        explorer.show()
        explorer.showInformation()
        for width in [960.0_f32, ViewerWindow.MinWidth]
        {
            window.resize(width, 680)
            window.applyLayout()
            let sheet = window.infoSheet.surfaceRect()
            Swag.require(window.infoSheet.docked and sheet.right() == window.surfaceRect().right())
            Swag.require(sheet.y == window.surfaceRect().y + window.stripInset())
            Swag.require(sheet.bottom() == window.documentPanel.surfaceRect().bottom())
            Swag.require(window.documentPanel.surfaceRect().right() <= sheet.x)
        }

        let viewport = host.surface.position
        window.setFullScreen(true)
        host.surface.showNormalAt(viewport)
        window.applyLayout()
        let sheet = window.infoSheet.surfaceRect()
        Swag.require(not window.infoSheet.docked)
        Swag.require(sheet.y == explorer.header.surfaceRect().bottom() + window.themeMetrics().floating_Inset)
    }
}

// The trailing cell's folder path lives inside its header, above its filter and file list.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let left  = scopeTestFixturePath("txt/comprehensive.txt")
    let right = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openScene([left, right], .SideBySide)
    openViews(ref host, workspace)
    workspace.selectView(1)

    let document = workspace.activeDocument()
    document.openExplorer(unwrap Path.directoryName(right))
    let explorer = unwrap document.explorer
    completeExplorer(ref host, explorer)
    host.finishAnimations()
    let address = explorer.address
    let bounds  = address.surfaceRect()
    Swag.require(address.isLocallyVisible() and document.surfaceRect().contains(bounds.center()))
    Swag.require(explorer.header.surfaceRect().contains(bounds))
    Swag.require(host.surfaceWnd.titleHidden and host.surfaceWnd.name == workspace.sceneName(unwrap workspace.scene()))

    let crumb = address.breadcrumb
    Swag.require(crumb.padX == 2 and crumb.arrowPad == 2)
    let point = crumb.localToSurface(crumb.items.backPtr().bodyRect.center())
    Swag.require(host.surfaceWnd.windowAt(point.x, point.y) == crumb)
    var screen = point
    host.surface.surfaceToScreen(ref screen)
    host.click(screen)
    Swag.require(address.edit.isLocallyVisible() and address.edit.hasFocus())

    Swag.require(Path.equals(workspace.scene()!.views[1].path, explorer.requested))
    Swag.require(not workspace.hasSceneTransport() and not workspace.canPlayScene())
    var pointer = explorer.grid.surfaceRect().center()
    host.surface.surfaceToScreen(ref pointer)
    host.moveMouse(pointer)
    host.finishAnimations()

    // A folder cell closes from its own header; its foot only counts what the folder holds. The close
    // command empties the view, then closes it.
    Swag.require(not document.readingLine.isLocallyVisible())
    Swag.require(explorer.foot.isLocallyVisible() and explorer.foot.surfaceRect().y >= explorer.grid.surfaceRect().bottom())
    Swag.require(explorer.closeButton.isLocallyVisible())
    Swag.require(document.sendComputeCommandStateEvent(ViewerCommands.Close).name == appStrings().ui_CloseFolder)
    Swag.require(document.runCommand(ViewerCommands.Close))
    Swag.require(workspace.documentCount() == 2 and not document.isExploring())
    Swag.require(document.sendComputeCommandStateEvent(ViewerCommands.Close).name == appStrings().scene_CloseView)
    Swag.require(document.runCommand(ViewerCommands.Close))
    Swag.require(workspace.documentCount() == 1 and Path.equals(workspace.activeDocument().currentFile, expect Path.absolute(left)))
}

// Closing a neighbouring view keeps the folder editor usable through the transition to solo.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let first = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openScene([first, scopeTestFixturePath("png/sample.png")], .SideBySide)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    document.openExplorer(unwrap Path.directoryName(first))
    let explorer = unwrap document.explorer
    completeExplorer(ref host, explorer)
    document.showSearch()
    Swag.require(document.searchBox.hasFocus())
    workspace.closeView(1)
    Swag.require(workspace.activeDocument() == document and document.searchBox.hasFocus())

    // A single folder names no file, so it shows no cross; the close command still closes it.
    Swag.require(explorer.address.isVisible() and not explorer.closeButton.isLocallyVisible())
    Swag.require(document.runCommand(ViewerCommands.Close))
    Swag.require(workspace.scenes.isEmpty() and workspace.primary.home.isVisible())
}

// Folder controls remain reachable at the divider's narrow limit and return when space allows.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth)
    defer host.shutdown()
    let file = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openScene([file, scopeTestFixturePath("png/sample.png")], .SideBySide)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let document = workspace.activeDocument()
    document.openExplorer(unwrap Path.directoryName(file))
    let explorer = unwrap document.explorer
    completeExplorer(ref host, explorer)
    scene.split = 0.18
    workspace.layoutScene()

    // At this extreme width the line keeps the name of the folder and the View button: the search
    // glyph leaves, Ctrl F and the lens still reach the field,
    // which is closed until asked.
    let header = explorer.header.surfaceRect()
    Swag.require(explorer.modeMenu.isVisible() and
                 not explorer.searchButton.isVisible() and
                 not document.searchGroup.isVisible())
    Swag.require(explorer.address.isVisible() and explorer.address.position.width > 0)
    Swag.require(explorer.modeMenu.surfaceRect().y >= header.bottom())
    Swag.require(explorer.address.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    Swag.require(document.documentHost.position.width == document.clientRect().width)
    explorer.openFilter()
    Swag.require(document.searchGroup.isVisible() and
                 document.searchBox.hasFocus() and
                 document.searchBox.position.width >= 60)
    Swag.require(explorer.closeButton.isVisible())
    Swag.require(document.searchGroup.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    let path = explorer.address.breadcrumb
    Swag.require(path.surfaceRect().width >= path.themeMetrics().control_DialogHeight)
    Swag.require(path.surfaceRect().right() <= document.searchGroup.surfaceRect().x)
    explorer.closeFilter()
    explorer.setMode(.Details)
    explorer.list.setColumnWidth(0, 284)
    explorer.setMode(.Details)
    Swag.require(explorer.list.scrollWnd.flags.has(.DisableHorizontal))
    Swag.require(explorer.list.header.itemWidthForColumn(0) == explorer.list.listView.paddedClientRect().width)
    explorer.setMode(.Details)
    Swag.require(explorer.list.header.itemWidthForColumn(0) == 284 and not explorer.list.scrollWnd.flags.has(.DisableHorizontal))
    host.keyPress(.F, .Control)
    Swag.require(document.searchBox.hasFocus() and explorer.filterOpen)
    host.keyPress(.F6)
    Swag.require(not scene.maximized and document.searchBox.hasFocus())
    host.keyPress(.F)
    host.sendRune(.F, 'f'_rune)
    Swag.require(not scene.maximized and document.searchBox.hasFocus() and document.searchBox.text() == "f")
    document.searchBox.setText("")
    let sheet = OptionSheet.View.create(explorer.modeMenu, func|explorer|(page) { explorer.describeViewOptions(page) }, owner: explorer)
    sheet.refresh()
    Swag.require(sheet.activateRow(appStrings().explore_FilterByType))
    Swag.require(sheet.activateRow(appStrings().explore_FilterImages))
    Swag.require(explorer.kindFilter == .Images)
    sheet.destroy()
    workspace.closeView(1)
    Swag.require(explorer.kindChip.isVisible() and document.searchOptionsButton.isVisible())
}

// With tabs in the strip the folder address belongs to the page, leaving each tab clickable, one
// tab as much as several.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let file = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openDocument(file)
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("srt/sample.srt"))
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    document.openExplorer(unwrap Path.directoryName(file))
    let explorer = unwrap document.explorer
    completeExplorer(ref host, explorer)
    let tabs = workspace.tabs
    Swag.require(tabs.isVisible() and explorer.address.surfaceRect().y >= tabs.surfaceRect().bottom())
    workspace.closeScene(0)
    Swag.require(tabs.isVisible() and tabs.items.count == 1)
    Swag.require(explorer.address.surfaceRect().y >= tabs.surfaceRect().bottom())
}

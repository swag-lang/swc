#global private

using Core, Gui, Audio, Pixel, Swagscope.Viewers

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let first  = expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt"))
    let second = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let third  = expect Path.absolute(scopeTestFixturePath("srt/sample.srt"))
    workspace.openDocument(first)
    openViews(ref host, workspace)

    host.acceptModalFileDialog(second)
    host.shortcut(.O, .Control)
    Swag.require(host.autoHandled)
    openViews(ref host, workspace)
    Swag.require(workspace.scenes.count == 2 and workspace.activeDocument().currentFile == second)

    host.acceptModalFileDialog(third)
    Swag.require(workspace.activeDocument().runCommand(SceneCommands.Beside) and host.autoHandled)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    Swag.require(workspace.scenes.count == 2 and scene.layout == .SideBySide and not scene.linked)
    Swag.require(scene.views[0].path == second and scene.views[1].path == third)

    host.keyPress(.W, .Control)
    host.keyPress(.W, .Control)
    host.acceptModalFileDialog(first)
    Swag.require(workspace.activeDocument().runCommand(SceneCommands.CompareWith) and host.autoHandled)
    openViews(ref host, workspace)
    Swag.require(workspace.scene() == scene and scene.views[1].path == first and scene.compared and scene.linked)

    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    Swag.require(workspace.activeDocument().runCommand(SceneCommands.OpenGrid) and host.autoHandled)
    Swag.require(workspace.scenes.count == 2 and workspace.scene() == scene)

    let gridFirst  = expect Path.absolute(scopeTestFixturePath("cpp/code-example.cpp"))
    let gridSecond = expect Path.absolute(scopeTestFixturePath("cpp/field-station.cpp"))
    let files      = Path.combine(unwrap Path.directoryName(gridFirst), "code-example.cpp;field-station.cpp")
    host.acceptModalFileDialog(files)
    Swag.require(workspace.activeDocument().runCommand(SceneCommands.OpenGrid) and host.autoHandled)
    openViews(ref host, workspace)
    let grid = unwrap workspace.scene()
    Swag.require(workspace.scenes.count == 3 and grid.layout == .Grid2)
    Swag.require(grid.views.count == 2 and grid.views[0].path == gridFirst and grid.views[1].path == gridSecond)

    host.acceptModalFileDialog(first)
    Swag.require(workspace.activeDocument().runCommand(SceneCommands.CompareWith) and host.autoHandled)
    openViews(ref host, workspace)
    Swag.require(workspace.scenes.count == 4 and workspace.documentCount() == 2)
    Swag.require(workspace.scene()!.compared and workspace.scene()!.views[0].path == gridFirst)
    Swag.require(grid.layout == .Grid2 and grid.views[0].path == gridFirst and grid.views[1].path == gridSecond)
}

// Ctrl+O replaces the selected pane, including the sole visible pane of a maximized layout.
#test
{
    let first       = expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt"))
    let other       = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let replacement = expect Path.absolute(scopeTestFixturePath("srt/sample.srt"))
    for layout in [SceneLayout.Auto, .SideBySide, .Stacked, .Grid2, .Grid3, .Grid4]
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        workspace.openScene([first, other], layout)
        openViews(ref host, workspace)
        let scene = unwrap workspace.scene()
        for index in 2
        {
            workspace.selectView(index)
            let pane     = workspace.activeDocument()
            let peer     = unwrap scene.views[1 - index].document
            let peerPath = String.from(peer.currentFile)
            host.acceptModalFileDialog(replacement)
            host.shortcut(.O, .Control)
            openViews(ref host, workspace)
            Swag.require(host.autoHandled and workspace.scenes.count == 1 and workspace.scene() == scene)
            Swag.require(scene.layout == layout and scene.views.count == 2 and scene.cellOf(index) == index)
            Swag.require(scene.views[index].document == pane and pane.currentFile == replacement)
            Swag.require(scene.views[1 - index].document == peer and peer.currentFile == peerPath)
        }

        let pane = workspace.activeDocument()
        workspace.toggleMaximized()
        host.acceptModalFileDialog(other)
        host.shortcut(.O, .Control)
        openViews(ref host, workspace)
        Swag.require(host.autoHandled and scene.maximized and workspace.scene() == scene)
        Swag.require(workspace.activeDocument() == pane and pane.currentFile == other)
        workspace.toggleMaximized()
        Swag.require(scene.views[0].document!.isVisible() and scene.views[0].document!.currentFile == replacement)
    }
}

// Comparison follows the new viewer only after it replaces the previous one.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let text  = expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt"))
    let code  = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let image = expect Path.absolute(scopeTestFixturePath("png/sample.png"))
    workspace.openScene([text, code], .SideBySide, compare: true)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    Swag.require(workspace.comparisonVisible())

    host.acceptModalFileDialog(image)
    host.shortcut(.O, .Control)
    Swag.require(host.autoHandled and workspace.scene() == scene and not workspace.comparisonVisible())
    openViews(ref host, workspace)
    Swag.require(not workspace.comparisonVisible() and workspace.activeDocument().currentFile == image)
    Swag.require(scene.views[1].document!.currentFile == code)

    host.acceptModalFileDialog(text)
    host.shortcut(.O, .Control)
    openViews(ref host, workspace)
    Swag.require(host.autoHandled and workspace.scene() == scene and workspace.comparisonVisible())
}

// A drag follows the pointer between occupied cells. It leaves the active document alone
// until the drop, and replaces only the file in the cell it lands on.
#test
{
    let first       = expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt"))
    let second      = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let third       = expect Path.absolute(scopeTestFixturePath("srt/sample.srt"))
    let replacement = expect Path.absolute(scopeTestFixturePath("txt/sample.txt"))
    let path        = replacement.toString()

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second, third], .Grid2)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let original = workspace.activeDocument()
    let target   = scene.views[1].document

    var left  = workspace.localToSurface(workspace.viewRect(scene, 0).center())
    var right = workspace.localToSurface(workspace.viewRect(scene, 1).center())
    var empty = workspace.localToSurface(workspace.viewRect(scene, 3).center())
    host.surface.surfaceToScreen(ref left)
    host.surface.surfaceToScreen(ref right)
    host.surface.surfaceToScreen(ref empty)
    Swag.require(host.dragFilesOver(left, [path]) == .Copy and workspace.dropView == 0)
    let highlight = unwrap workspace.dropHighlight
    let zones     = unwrap workspace.dropZones
    Swag.require(not highlight.isLocallyVisible() and
                 zones.isLocallyVisible() and
                 zones.target == workspace.dropRect(scene, 0))
    Swag.require(host.dragFilesOver(right, [path]) == .Copy and workspace.dropView == 1)
    Swag.require(zones.target == workspace.dropRect(scene, 1) and zones.hot == .Centre)
    Swag.require(workspace.activeDocument() == original)
    Swag.require(host.dragFilesOver(empty, [path]) == .Copy and workspace.dropView == 3)
    Swag.require(zones.isLocallyVisible() and
                 not highlight.isLocallyVisible() and
                 zones.target == workspace.gridCellRect(scene, 3))
    Swag.require(workspace.activeDocument() == original and scene.views.count == 3)
    Swag.require(scene.views[1].path == second)
    Swag.require(host.dragFilesOver(right, [path]) == .Copy and workspace.dropView == 1)
    host.cancelDrag()
    Swag.require(workspace.dropView == Swag.U64.Max and scene.views[1].path == second)
    Swag.require(not highlight.isLocallyVisible() and not zones.isLocallyVisible())

    Swag.require(host.dropFiles(right, [path]) == .Copy)
    openViews(ref host, workspace)
    Swag.require(workspace.dropView == Swag.U64.Max)
    Swag.require(workspace.scenes.count == 1 and scene.layout == .Grid2 and scene.views.count == 3)
    Swag.require(scene.views[0].document == original and original.currentFile == first)
    Swag.require(scene.views[1].document == target and workspace.activeDocument().currentFile == replacement)
    Swag.require(scene.views[2].path == third)

    Swag.require(host.dropFiles(empty, [path]) == .Copy)
    openViews(ref host, workspace)
    Swag.require(workspace.scene() == scene and scene.views.count == 4 and scene.active == 3)
    Swag.require(scene.views[3].path == replacement and scene.views[0].document == original)

    // Several files still open together in a new scene.
    Swag.require(host.dropFiles(right, [first.toString(), second.toString()]) == .Copy)
    openViews(ref host, workspace)
    Swag.require(workspace.scenes.count == 2 and workspace.documentCount() == 2)
    Swag.require(scene.views[1].path == replacement)

    Swag.require(host.dropFilesOnWnd(workspace.tabs, [path]) == .Copy)
    openViews(ref host, workspace)
    Swag.require(workspace.scenes.count == 3 and workspace.activeDocument().currentFile == replacement)
    let tabs   = workspace.tabs
    let tab    = tabs.itemOf(workspace.active)
    let button = tabs.closeRect(tabs.items[tab].rect)
    var close  = tabs.localToSurface(button.center())
    host.surface.surfaceToScreen(ref close)
    Swag.require(tabs.showsClose(tab))
    var above = tabs.localToSurface(Math.Point{button.horzCenter(), 1})
    host.surface.surfaceToScreen(ref above)
    host.click(above)
    Swag.require(workspace.scenes.count == 3)
    host.click(close)
    Swag.require(workspace.scenes.count == 2)
}

// An Explorer drag leaves its own listing alone and highlights the accepting peer cell.
#test
{
    let folder = Testing.tempFilePath("scope-internal-drop-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let file = Path.combine(folder, "dragged.txt")
    discard expect File.writeAllText(file, "The file dragged from Explorer.")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([folder, scopeTestFixturePath("txt/comprehensive.txt")], .SideBySide)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let source   = unwrap scene.views[0].document
    let explorer = unwrap source.explorer
    completeExplorer(ref host, explorer)
    workspace.selectView(0)
    explorer.draggingFile = true

    var own  = explorer.surfaceRect().center()
    var peer = workspace.localToSurface(workspace.viewRect(scene, 1).center())
    host.surface.surfaceToScreen(ref own)
    host.surface.surfaceToScreen(ref peer)
    let highlight = unwrap workspace.dropHighlight
    Swag.require(host.dragFilesOver(own, [file.toString()]) == .None and not highlight.isLocallyVisible())
    Swag.require(host.dragFilesOver(peer, [file.toString()]) == .Copy and not highlight.isLocallyVisible())
    let zones = unwrap workspace.dropZones
    Swag.require(zones.isLocallyVisible() and
                 zones.target == workspace.dropRect(scene, 1) and
                 zones.hot == .Centre)
    host.cancelDrag()
    Swag.require(not highlight.isLocallyVisible() and not zones.isLocallyVisible())
}

// An edge is chosen by resting on it. A drag that starts on an edge or only crosses one shows
// nothing over its own pane, and opens the file in the pane it is released on.
#test
{
    let folder = Testing.tempFilePath("scope-edge-drop-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let file = Path.combine(folder, "dragged.txt")
    discard expect File.writeAllText(file, "The file dragged from Explorer.")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([folder, scopeTestFixturePath("txt/comprehensive.txt")], .SideBySide)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let explorer = unwrap (unwrap scene.views[0].document).explorer
    completeExplorer(ref host, explorer)
    workspace.selectView(0)
    explorer.draggingFile       = true
    workspace.dropEdge.starting = true

    let paths  = [file.toString()]
    let own    = workspace.dropRect(scene, 0)
    let peer   = workspace.dropRect(scene, 1)
    var left   = workspace.localToSurface(Math.Point{own.x + 40, own.vertCenter()})
    var middle = workspace.localToSurface(own.center())
    var right  = workspace.localToSurface(Math.Point{own.right() - 40, own.vertCenter()})
    var beside = workspace.localToSurface(Math.Point{peer.x + 40, peer.vertCenter()})
    for point in [ref left, ref middle, ref right, ref beside]
    {
        host.surface.surfaceToScreen(point)
    }

    // The edge the drag starts on stays quiet, however long the pointer rests there.
    Swag.require(host.dragFilesOver(left, paths) == .None)
    Swag.require(not workspace.dropEdge.timer and not workspace.dropZones)

    // Once left, it is an edge like the others.
    Swag.require(host.dragFilesOver(middle, paths) == .None)
    Swag.require(host.dragFilesOver(left, paths) == .Copy)
    let zones = unwrap workspace.dropZones
    Swag.require(zones.pending == .Left and zones.hot == .Refused and zones.target.isEmpty())
    host.fireTimer(workspace.dropEdge.timer)
    Swag.require(zones.hot == .Left and zones.target.x == own.x and zones.target.width < own.width)

    // Crossing the other edge towards the next pane chooses nothing on the way.
    Swag.require(host.dragFilesOver(right, paths) == .Copy and zones.target.isEmpty())
    Swag.require(host.dragFilesOver(beside, paths) == .Copy)
    Swag.require(zones.hot == .Centre and zones.target == peer and zones.pending == .Left)

    // Released on an edge that it has not chosen, the file opens in the pane.
    Swag.require(host.dropFiles(beside, paths) == .Copy)
    explorer.draggingFile = false
    openViews(ref host, workspace)
    Swag.require(scene.views.count == 2 and scene.views[1].path == file and not workspace.dropEdge.timer)

    // Released on its own pane before the edge is chosen, nothing happens.
    explorer.draggingFile = true
    workspace.selectView(0)
    Swag.require(host.dropFiles(right, paths) == .None and scene.views.count == 2)

    // Released on a chosen edge, it opens a new pane there.
    Swag.require(host.dragFilesOver(right, paths) == .Copy)
    host.fireTimer(workspace.dropEdge.timer)
    Swag.require(host.dropFiles(right, paths) == .Copy)
    explorer.draggingFile = false
    openViews(ref host, workspace)
    Swag.require(scene.views.count == 3 and not zones.isLocallyVisible())
}

// Focus belongs to the pane edge. Only the selected form is marked inside the group.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()
    let first  = expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt"))
    let second = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    workspace.openScene([first, second], .SideBySide)
    openViews(ref host, workspace)
    let scene  = unwrap workspace.scene()
    let colors = workspace.themeColors()
    let tabs   = workspace.tabs
    Swag.require(colors.tabItem_PushButtonSelectedText.contrastRatio(colors.tabItem_PushButtonSelected) >= 3.5)
    for active in 2
    {
        workspace.selectView(active)
        let image  = host.renderSettled(ref host.surfaceWnd)
        let tab    = tabs.items[tabs.itemOf(workspace.active)].rect
        let ground = tabs.localToSurface(Math.Point{tab.x + SceneTabs.Leading * 0.5, tab.vertCenter()})
        Swag.require(image.pixelColor(cast(s32, ground.x), cast(s32, ground.y)) == colors.tabItem_PushButtonSelected)
        for view, index in scene.views
        {
            let document = unwrap view.document
            let selector = document.paneBar.form
            let marked   = index == active
            Swag.require(selector.isVisible())
            let bar = document.paneBar.surfaceRect()
            Swag.require(image.pixelColor(cast(s32, bar.horzCenter()), cast(s32, bar.y)) != colors.arc)
            Swag.require((image.pixelColor(cast(s32, bar.x + 5), cast(s32, bar.vertCenter())) == colors.arc) == marked)
            Swag.require(not isSelectorOutlined(ref image, selector))
        }
    }

    // Leaving the cells for the grid itself takes the mark from every cell.
    workspace.releaseCellFocus()
    let image = host.renderSettled(ref host.surfaceWnd)
    for view in scene.views
    {
        let pane = (unwrap view.document).paneBar
        let bar  = pane.surfaceRect()
        Swag.require(image.pixelColor(cast(s32, bar.x + 5), cast(s32, bar.vertCenter())) != colors.arc)
        Swag.require(not isSelectorOutlined(ref image, pane.form))
    }
}

// Reports whether the selector carries its outline, whole: read at the middle of its top
// edge and of its left edge, which the bounds of the line around it must not cut.
func isSelectorOutlined(image: *const Pixel.Image, selector: *PaneSelector)->bool
{
    let chip = selector.surfaceRect()
    let ink  = activeCellOutline(selector)
    return isInkedNear(image, chip.horzCenter(), chip.y, ink) and isInkedNear(image, chip.x, chip.vertCenter(), ink)
}

// Reports whether an antialiased stroke of `ink` covers a pixel around `x`, `y`.
func isInkedNear(image: *const Pixel.Image, x, y: f32, ink: Color)->bool
{
    for dy in -1 to 1
    {
        for dx in -1 to 1
        {
            let pixel = image.pixelColor(cast(s32, x) + dx, cast(s32, y) + dy)
            if Math.abs(cast(s32, pixel.r) - ink.r) <= 16 and
               Math.abs(cast(s32, pixel.g) - ink.g) <= 16 and
               Math.abs(cast(s32, pixel.b) - ink.b) <= 16
            {
                return true
            }
        }
    }

    return false
}

// A distant hole keeps its physical position. Cancelling an open leaves it empty, and closing
// that focus never closes a neighbour. Both file and folder shortcuts operate in the chosen cell.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 780, height: 500)
    defer host.shutdown()
    let first = expect Path.absolute(scopeTestFixturePath("png/sample.png"))
    let other = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    workspace.openScene([first, other], .Grid3)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let original = workspace.activeDocument()
    var corner   = workspace.localToSurface(workspace.gridCellRect(scene, 8).center())
    host.surface.surfaceToScreen(ref corner)
    host.click(corner)
    Swag.require(workspace.vacancy and workspace.activeDocument() == workspace.vacancy)
    Swag.require(workspace.vacantCell == 8 and scene.views.count == 2)
    let image = host.renderSettled(ref host.surfaceWnd)

    // The cell it left takes the outline off its name.
    let line     = workspace.themeColors().line
    let previous = original.surfaceRect()

    // The chosen empty cell marks the invitation and offers to close the gap.
    let home  = workspace.vacancy.home
    let place = home.layout()
    let rule  = home.vacantUnderline(ref place)
    let ink   = activeCellOutline(home)
    Swag.require(place.invite)
    for x in [rule.x + 1, rule.horzCenter(), rule.right() - 1]
    {
        let at = home.localToSurface(Math.Point{x, rule.y})
        Swag.require(image.pixelColor(cast(s32, at.x), cast(s32, at.y)) == ink)
    }

    let seam = Math.Point{previous.right(), previous.bottom()}
    Swag.require(image.pixelColor(cast(s32, seam.x), cast(s32, previous.y + 10)) == line)
    Swag.require(image.pixelColor(cast(s32, previous.x + 10), cast(s32, seam.y)) == line)
    let aboveGrid = workspace.localToSurface(Math.Point{0, workspace.gridBody().y - 2}).y
    Swag.require(image.pixelColor(cast(s32, seam.x), cast(s32, aboveGrid)) != line)
    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    host.shortcut(.O, .Control)
    Swag.require(host.autoHandled and workspace.vacancy and scene.views.count == 2)
    host.keyPress(.W, .Control)
    Swag.require(not workspace.vacancy and workspace.activeDocument() == original and scene.views.count == 2)
    Swag.require(scene.layout == .SideBySide)
    workspace.setLayout(.Grid3)
    host.keyPress(.Down, .Alt)
    Swag.require(workspace.vacancy and workspace.vacantCell == 3)
    host.keyPress(.Up, .CtrlAlt)
    Swag.require(workspace.vacantCell == 0 and scene.viewInCell(3) == 0)
    host.keyPress(.Down, .CtrlAlt)
    Swag.require(workspace.vacantCell == 3 and scene.viewInCell(0) == 0)
    host.acceptModalFileDialog(other)
    host.shortcut(.O, .Control)
    openViews(ref host, workspace)
    Swag.require(not workspace.vacancy and workspace.scenes.count == 1 and scene.views.count == 3)
    Swag.require(scene.cellOf(scene.active) == 3 and workspace.activeDocument().currentFile == other)
    host.click(corner)
    let folder = Path.directoryName(first) orelse ""
    host.acceptModalFileDialog(folder)
    host.shortcut(.E, .Control)
    host.pump()
    Swag.require(host.autoHandled and
                 workspace.activeDocument().isExploring() and
                 scene.cellOf(scene.active) == 8)
    let saved = saveViewerState(workspace.primary)

    // Each pane empties first and closes on the next press.
    host.keyPress(.W, .Control)
    Swag.require(scene.cellOf(scene.active) == 8 and workspace.isEmptyView(workspace.activeDocument()))
    host.keyPress(.W, .Control)
    Swag.require(scene.views.count == 3 and workspace.activeDocument().currentFile == other)
    host.keyPress(.W, .Control)
    host.keyPress(.W, .Control)
    host.keyPress(.W, .Control)
    host.keyPress(.W, .Control)
    Swag.require(scene.views.count == 1 and scene.layout == .Single and workspace.activeDocument() == original)
    host.keyPress(.W, .Control)
    Swag.require(not workspace.scene() and workspace.primary.home.isLocallyVisible())
    loadViewerState(workspace.primary, saved.toSlice())
    workspace.restoreScenes()
    openViews(ref host, workspace)
    let restored = unwrap workspace.scene()
    Swag.require(restored.views.count == 4 and restored.cellOf(restored.active) == 8)
    Swag.require(restored.viewInCell(2) == Swag.U64.Max and restored.viewInCell(3) == 2)
}

// The grid owns file drops over a video, including files the standalone player can attach.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let first     = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let video     = scopeTestFixturePath("avi/sample.avi")
    let subtitles = expect Path.absolute(scopeTestFixturePath("srt/sample.srt"))
    workspace.openScene([first, video], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let film  = assume cast(*Viewers.Film.Panel, scene.views[1].document!.currentView)
    waitForVideoFrame(film)
    Swag.require(host.dropFilesOnWnd(film.imageView, [subtitles.toString()]) == .Copy)
    openViews(ref host, workspace)
    Swag.require(scene.views[0].path == first and scene.views[1].path == subtitles)
}

// In a curtain comparison the visible side under the pointer owns the drop.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let left        = expect Path.absolute(scopeTestFixturePath("png/sample.png"))
    let right       = expect Path.absolute(scopeTestFixturePath("jpg/progressive.jpg"))
    let replacement = expect Path.absolute(scopeTestFixturePath("png/title.png"))
    workspace.openScene([left, right], .SideBySide, compare: true)
    openViews(ref host, workspace)
    let scene      = unwrap workspace.scene()
    let comparison = unwrap workspace.comparison
    comparison.setPictureMode(.Curtain)
    comparison.separator = 0.72

    var point = workspace.localToSurface(Math.Point{workspace.clientRect().width * 0.6, workspace.stripInset() + 120})
    host.surface.surfaceToScreen(ref point)
    Swag.require(host.dragFilesOver(point, [replacement.toString()]) == .Copy and workspace.dropView == 0)
    Swag.require(host.dropFiles(point, [replacement.toString()]) == .Copy)
    openViews(ref host, workspace)
    Swag.require(workspace.comparisonVisible() and comparison.mode == .Curtain)
    Swag.require(scene.views[0].path == replacement and scene.views[1].path == right)
}

// The close cross follows the name it closes: right after each cell's name at the start of its
// reading line, then, once one file is left, right after the name centred in the strip.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("srt/sample.srt")]
    workspace.openScene(files, .Grid2)
    openViews(ref host, workspace)
    let scene     = unwrap workspace.scene()
    let original  = workspace.activeDocument()
    let last      = unwrap scene.views[2].document
    let closeFile = original.paneBar.close
    let middle    = unwrap scene.views[1].document
    Swag.require(middle.paneBar.isVisible())

    // Hover must leave the header and its hit targets in place.
    let closeMiddle = middle.paneBar.close
    Swag.require(closeMiddle.isLocallyVisible() and middle.paneBar.more.isLocallyVisible())
    let beforeHover = middle.paneBar.address.surfaceRect()
    let closeRect   = closeMiddle.surfaceRect()
    var over        = workspace.localToSurface(workspace.viewRect(scene, 1).center())
    host.surface.surfaceToScreen(ref over)
    host.moveMouse(over)
    Swag.require(closeMiddle.isLocallyVisible() and middle.paneBar.more.isLocallyVisible())
    Swag.require(closeMiddle.surfaceRect() == closeRect and middle.paneBar.address.surfaceRect() == beforeHover)
    let closePoint = closeMiddle.surfaceRect().center()
    let target     = host.surfaceWnd.windowAt(closePoint.x, closePoint.y)
    Swag.require(target == closeMiddle, Format.toString("hit '%' at %", target?.id orelse "", closePoint))
    Swag.require(closeMiddle.id == "scope.pane.close")

    host.clickWnd(closeMiddle)
    Swag.require(scene.views.count == 3 and scene.views[1].document == middle and scene.views[1].path.isEmpty())
    Swag.require(workspace.activeDocument() == original and scene.layout == .Grid2)
    host.finishAnimations()
    host.clickWnd(middle.home.closePane)
    Swag.require(scene.views.count == 2 and scene.views[1].document == last)
    Swag.require(workspace.activeDocument() == original)
    var pointer = workspace.localToSurface(workspace.viewRect(scene, 1).center())
    host.surface.surfaceToScreen(ref pointer)
    host.moveMouse(pointer)
    host.clickWnd(last.paneBar.close)
    host.finishAnimations()
    host.clickWnd(last.home.closePane)
    Swag.require(scene.views.count == 1 and workspace.activeDocument() == original)
    Swag.require(scene.layout == .Single and not scene.linked and not scene.compared)
    Swag.require(original.position == workspace.clientRect())

    // One file left is one tab like any other, and its pane keeps its bar.
    let tabs = workspace.tabs
    Swag.require(closeFile.isVisible() and tabs.isVisible() and tabs.items.count == 1)
    let tab         = tabs.items[0].rect
    let middleX     = host.surfaceWnd.localToSurface(host.surfaceWnd.clientRect().center()).x
    let groupCenter = tabs.localToSurface(Math.Point{(tabs.position.width + SceneTabs.Gap + workspace.newTabButton.position.width) * 0.5,
                                                     tab.vertCenter()}).x
    Swag.require(Math.abs(groupCenter - middleX) <= 1)
    Swag.require(tabs.showsClose(0))
    var cross = tabs.localToSurface(tabs.closeRect(tab).center())
    host.surface.surfaceToScreen(ref cross)
    host.click(cross)
    Swag.require(workspace.scenes.isEmpty() and workspace.primary.home.isLocallyVisible())
    Swag.require(not tabs.isVisible())
}

// Shared caption actions follow the selected file, and screen and media settings belong to the window.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("png/sample.png"), scopeTestFixturePath("pdf/document-outline.pdf")], .SideBySide)
    openViews(ref host, workspace)
    let scene   = unwrap workspace.scene()
    let picture = unwrap scene.views[0].document
    let pdf     = unwrap scene.views[1].document
    Swag.require(not (unwrap picture.readingLine.outline).isLocallyVisible())

    workspace.selectView(1)
    let outline = unwrap pdf.readingLine.outline
    Swag.require(outline.isLocallyVisible())
    let foot = pdf.readingLine.surfaceRect()
    let left = pdf.documentArea().x
    host.clickWnd(outline)
    Swag.require(pdf.currentSidePanelButton!.isChecked)
    Swag.require(pdf.documentArea().x > left and pdf.readingLine.surfaceRect() == foot)

    let area = pdf.documentArea()
    Swag.require(pdf.runCommand(ViewerCommands.Information))
    host.pump()
    Swag.require(pdf.informationOpen() and
                 pdf.infoSheet.isLocallyVisible() and
                 not picture.infoSheet.isLocallyVisible())
    Swag.require(pdf.documentArea().width < area.width and pdf.infoSheet.parent == workspace.inspector)

    workspace.selectView(0)
    Swag.require(outline.isLocallyVisible() and picture.informationOpen())
    host.pump()
    Swag.require(picture.infoSheet.isLocallyVisible() and not pdf.infoSheet.isLocallyVisible())

    workspace.selectView(1)
    pdf.applyOnlineMedia(false, false)
    Swag.require(not picture.onlineMovies and
                 not picture.onlineMusic and
                 not pdf.onlineMovies and
                 not pdf.onlineMusic)
    host.keyPress(.F11)
    Swag.require(picture.fullScreen and pdf.fullScreen)
    workspace.selectView(0)
    host.keyPress(.F11)
    Swag.require(not picture.fullScreen and
                 not pdf.fullScreen and
                 picture.windowMenuCaptionButton.isLocallyVisible())
}

#test
{
    let first  = scopeTestFixturePath("txt/comprehensive.txt")
    let second = scopeTestFixturePath("cpp/sample.cpp")
    let third  = scopeTestFixturePath("srt/sample.srt")
    var saved: String
    scope
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        workspace.openScene([first, second], .Stacked)
        openViews(ref host, workspace)
        workspace.selectView(0)
        let window = workspace.activeDocument()
        for choice, index in window.choices where choice.key == "hex"
        {
            window.selectViewer(cast(u32, index))
        }

        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices[window.activeChoiceIndex].key == "hex")
        let hex = assume cast(*Viewers.Hex.Panel, window.currentView)
        Swag.require(hex.revealOffset(32, 1) and hex.revealOffset(96, 1))
        Swag.require(hex.navigateHistory(-1) and hex.grid.caret == 32)
        window.searchMatchCaseOption = true
        window.searchBox.setText("53", notify: false)
        workspace.toggleMaximized()
        workspace.openDocument(third)
        openViews(ref host, workspace)
        workspace.selectScene(0)
        openViews(ref host, workspace)
        let resumed = workspace.activeDocument()
        host.fireTimer(resumed.fileWatchTimer)
        let reopened = assume cast(*Viewers.Hex.Panel, resumed.currentView)
        Swag.require(reopened.grid.caret == 32)
        Swag.require(reopened.navigateHistory(1) and reopened.grid.caret == 96)
        workspace.selectScene(1)
        openViews(ref host, workspace)
        saved = saveViewerState(workspace.primary)
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    loadViewerState(workspace.primary, saved.toSlice())
    workspace.startupFiles.add(first)
    workspace.startupFiles.add(third)
    workspace.startupLayout = .SideBySide
    workspace.sendStateEvent(.Init)
    Swag.require(workspace.scenes.count == 1 and workspace.scene()!.layout == .SideBySide)
    workspace.restoreScan.task.wait()
    host.pump()
    openViews(ref host, workspace)
    Swag.require(workspace.scenes.count == 3 and workspace.active == 2)
    Swag.require(workspace.scene()!.layout == .SideBySide and workspace.documentCount() == 2)
    workspace.selectScene(0)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .Stacked and scene.maximized and scene.active == 0)
    Swag.require(not scene.views[1].document!.isLocallyVisible())
    let restored = workspace.activeDocument()
    Swag.require(restored.choices[restored.activeChoiceIndex].key == "hex")
    Swag.require(restored.searchMatchCaseOption and restored.searchBox.text() == "53")
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let first = scopeTestFixturePath("cpp/sample.cpp")
    let files = [first, scopeTestFixturePath("txt/comprehensive.txt")]
    workspace.openScene(files, .Stacked)
    openViews(ref host, workspace)

    let scene = unwrap workspace.scene()
    host.keyPress(.D3, .Control | .Alt)
    Swag.require(scene.layout == .Grid3 and scene.dimensions() == {3, 3})
    host.keyPress(.D4, .Control | .Alt)
    Swag.require(scene.layout == .Grid4 and scene.dimensions() == {4, 4})
    host.keyPress(.D2, .Control | .Alt)
    Swag.require(scene.layout == .Grid2 and scene.dimensions() == {2, 2})
    host.keyPress(.D0, .Control | .Alt)
    Swag.require(scene.layout == .Auto and scene.dimensions() == {2, 1})
    host.keyPress(.Oem5, .Control)
    Swag.require(scene.layout == .SideBySide)

    host.paint(ref host.surfaceWnd)
    var divider = workspace.localToSurface(workspace.dividerRect().center())
    host.surface.surfaceToScreen(ref divider)
    host.drag(divider, divider + Math.Point{120, 0})
    Swag.require(scene.split > 0.55)
    divider = workspace.localToSurface(workspace.dividerRect().center())
    host.surface.surfaceToScreen(ref divider)
    host.doubleClick(divider)
    Swag.require(scene.split == 0.5)

    host.keyPress(.F6)
    Swag.require(scene.maximized and not scene.views[1].document!.isLocallyVisible())
    Swag.require(workspace.maxHint!.surfaceRect().bottom() <= workspace.activeDocument().readingLine.surfaceRect().y)
    host.keyPress(.Right, .Alt)
    Swag.require(scene.active == 1 and scene.views[1].document!.isLocallyVisible())
    host.keyPress(.Escape)
    Swag.require(not scene.maximized and scene.views[0].document!.isLocallyVisible())

    let right = unwrap scene.views[1].document
    let third = scopeTestFixturePath("srt/sample.srt")
    workspace.openDocument(third)
    openViews(ref host, workspace)
    host.paint(ref host.surfaceWnd)
    let tabs     = workspace.tabs
    var otherTab = tabs.localToSurface(tabs.items[0].rect.center())
    host.surface.surfaceToScreen(ref otherTab)
    host.click(otherTab)
    openViews(ref host, workspace)
    Swag.require(workspace.scene() == scene and workspace.activeDocument() != right)
    var lastTab = tabs.localToSurface(tabs.items[1].rect.center())
    host.surface.surfaceToScreen(ref lastTab)
    host.click(lastTab, .Middle)
    Swag.require(workspace.scenes.count == 1 and tabs.isLocallyVisible() and tabs.items.count == 1)
}

// Scene shortcuts follow the user's bindings. The lens retains the input while it is open.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("srt/sample.srt"))
    openViews(ref host, workspace)
    workspace.openScene([scopeTestFixturePath("png/sample.png"), scopeTestFixturePath("cpp/sample.cpp")], .SideBySide)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let document = workspace.activeDocument()
    document.lens.open("grid")
    host.keyPress(.Tab, .Control)
    host.keyPress(.W, .Control)
    Swag.require(document.lens.isOpen() and
                 workspace.scene() == scene and
                 workspace.documentCount() == 2 and
                 not workspace.switcher)
    host.keyPress(.Escape)
    Swag.require(document.lens.isOpen())
    host.keyPress(.Escape)
    Swag.require(not document.lens.isOpen())
    document.registerKeyShortcut(.None, .F6, ViewerCommands.Information)
    document.registerKeyShortcut(.Control, .W, ViewerCommands.Information)
    document.registerKeyShortcut(.CtrlShift, .F8, SceneCommands.Maximize)
    document.registerKeyShortcut(.CtrlShift, .F9, ViewerCommands.Close)
    host.keyPress(.F6)
    host.keyPress(.W, .Control)
    Swag.require(not scene.maximized and scene.views.count == 2)
    host.keyPress(.F8, .CtrlShift)
    Swag.require(scene.maximized)
    host.keyPress(.F9, .CtrlShift)
    Swag.require(workspace.scene() == scene and scene.views.count == 2 and workspace.isEmptyView(document) and not scene.maximized)
}

// A title-ground press leaves the grid in charge of global keys. Files, folders and empty
// cells can reclaim the keyboard without changing the scene or another cell's contents.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()
    let folder = Testing.tempFilePath("scope-focus-folder-", "")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), folder], .Grid2)
    openViews(ref host, workspace)
    let scene   = unwrap workspace.scene()
    let code    = unwrap scene.views[0].document
    let listing = unwrap scene.views[1].document
    completeExplorer(ref host, unwrap listing.explorer)
    workspace.selectView(1)

    let strip = host.surfaceWnd.captionContentRect()
    var title = host.surfaceWnd.localToSurface(strip.center())
    host.surface.surfaceToScreen(ref title)
    host.click(title)
    Swag.require(workspace.focusOnGrid and workspace.hasFocus())
    Swag.require(listing.sendComputeCommandStateEvent(ViewerCommands.Close).disabled)
    Swag.require(not listing.sendComputeCommandStateEvent(SceneCommands.OpenGrid).disabled)
    host.shortcut(.W, .Control)
    host.keyPress(.I)
    Swag.require(not listing.informationOpen() and workspace.documentCount() == 2)
    host.shortcut(.Space, .Control)
    Swag.require(listing.lens.isOpen())
    host.keyPress(.Escape)
    Swag.require(not listing.lens.isOpen() and workspace.focusOnGrid)

    host.finishAnimations()
    host.clickWnd(listing.explorer.scroll)
    Swag.require(not workspace.focusOnGrid)
    workspace.selectView(0)
    host.click(title)
    Swag.require(workspace.focusOnGrid and not code.paneBar.choices.isEnabled())
    host.keyPress(.Right, .Alt)
    Swag.require(not workspace.focusOnGrid and code.paneBar.choices.isEnabled())
    host.click(title)
    host.keyPress(.Tab)
    Swag.require(not workspace.focusOnGrid and workspace.activeDocument() == code)

    var hole = workspace.localToSurface(workspace.gridCellRect(scene, 3).center())
    host.surface.surfaceToScreen(ref hole)
    host.click(hole)
    Swag.require(workspace.vacancy and workspace.vacantCell == 3)
    host.click(title)
    Swag.require(workspace.focusOnGrid and not workspace.vacancy)
    host.clickWnd(code.paneBar.close)
    host.finishAnimations()
    host.clickWnd(code.home.closePane)
    Swag.require(workspace.documentCount() == 1 and not workspace.focusOnGrid)
    host.click(title)
    Swag.require(not workspace.focusOnGrid)
}

// Both grid axes resize without moving other tracks, and the scene keeps its dividers on disk.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("pdf/sample.pdf"), scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt")]
    workspace.openScene(files, .Grid3)
    openViews(ref host, workspace)

    let scene  = unwrap workspace.scene()
    let corner = workspace.gridCellRect(scene, 8)

    func screen(host: *Testing.HeadlessHost, workspace: *ViewerWorkspace, point: Math.Point)->Math.Point
    {
        var result = workspace.localToSurface(point)
        host.surface.surfaceToScreen(ref result)
        return result
    }

    host.paint(ref host.surfaceWnd)
    let column = screen(ref host, workspace, workspace.dividerRect(columns: true).center())
    host.drag(column, column + Math.Point{78, 0})
    let row = screen(ref host, workspace, workspace.dividerRect(columns: false).center())
    host.drag(row, row + Math.Point{0, 48})
    Swag.require(scene.columnCuts.fraction(1, 3) > 0.37 and scene.rowCuts.fraction(1, 3) > 0.37)
    Swag.require(workspace.gridCellRect(scene, 8) == corner)

    let document = workspace.activeDocument()
    Swag.require(document.runCommand(SceneCommands.SwapDirections[1]))
    Swag.require(workspace.activeDocument() == document and scene.cellOf(scene.active) == 1)
    let saved = saveViewerState(workspace.primary)
    loadViewerState(workspace.primary, saved.toSlice())
    let state = ref workspace.restored[0]
    Swag.require(state.columnCuts.fraction(1, 3) == scene.columnCuts.fraction(1, 3))
    Swag.require(state.rowCuts.fraction(1, 3) == scene.rowCuts.fraction(1, 3))
    Swag.require(state.views[scene.active].cellPlusOne == 2)

    Swag.require(document.runCommand(SceneCommands.Equalize))
    Swag.require(scene.columnCuts.fraction(1, 3) == 1.0 / 3 and scene.rowCuts.fraction(1, 3) == 1.0 / 3)
}

// Three views share one row or one column. Each divider moves alone and the cuts survive a restart.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("pdf/sample.pdf"), scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt")]
    workspace.openScene(files, .SideBySide)
    openViews(ref host, workspace)

    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .SideBySide and scene.supportsLayout(.Stacked))
    Swag.require(scene.dimensions() == {3, 1} and scene.cellCount() == 3 and not scene.usesSplit())

    func screen(host: *Testing.HeadlessHost, workspace: *ViewerWorkspace, point: Math.Point)->Math.Point
    {
        var result = workspace.localToSurface(point)
        host.surface.surfaceToScreen(ref result)
        return result
    }

    host.paint(ref host.surfaceWnd)
    let body  = workspace.gridBody()
    let first = workspace.gridCellRect(scene, 0)
    let last  = workspace.gridCellRect(scene, 2)
    Swag.require(first.x == body.x and last.right() == body.right() and first.height == body.height)
    Swag.require(workspace.gridCellRect(scene, 1).x > first.x and last.x > workspace.gridCellRect(scene, 1).x)
    Swag.require(workspace.dividerRect(columns: true, track: 1).width > 0 and workspace.dividerRect(columns: true, track: 2).width > 0)
    Swag.require(workspace.dividerRect(columns: true, track: 3).width == 0 and workspace.dividerRect(columns: false, track: 1).width == 0)

    // The first divider leaves the second one in place.
    let second = workspace.gridCellRect(scene, 1)
    var drag   = screen(ref host, workspace, workspace.dividerRect(columns: true, track: 1).center())
    host.drag(drag, drag + Math.Point{60, 0})
    Swag.require(scene.columnCuts.fraction(1, 3) > 0.36 and scene.columnCuts.fraction(2, 3) == 2.0 / 3)
    Swag.require(workspace.gridCellRect(scene, 2) == last and workspace.gridCellRect(scene, 1).x > second.x)
    Swag.require(scene.split == 0.5)

    drag = screen(ref host, workspace, workspace.dividerRect(columns: true, track: 2).center())
    host.drag(drag, drag + Math.Point{-40, 0})
    Swag.require(scene.columnCuts.fraction(2, 3) < 0.66 and scene.columnCuts.fraction(1, 3) > 0.36)

    // A saved scene keeps its three columns and their cuts.
    let saved = saveViewerState(workspace.primary)
    loadViewerState(workspace.primary, saved.toSlice())
    let state = ref workspace.restored[0]
    Swag.require(state.layout == .SideBySide and state.views.count == 3)
    Swag.require(state.columnCuts.fraction(1, 3) == scene.columnCuts.fraction(1, 3))
    Swag.require(state.columnCuts.fraction(2, 3) == scene.columnCuts.fraction(2, 3))

    // Maximize and restore keep the row and its views in place.
    workspace.selectView(1)
    workspace.toggleMaximized()
    Swag.require(scene.maximized and
                 scene.dimensions() == {1, 1} and
                 scene.dimensions(useMaximized: false) == {3, 1})
    workspace.toggleMaximized()
    Swag.require(not scene.maximized and scene.dimensions() == {3, 1} and scene.cellOf(scene.active) == 1)
    Swag.require(workspace.neighbourCell(.Right) == 2 and
                 workspace.neighbourCell(.Left) == 0 and
                 workspace.neighbourCell(.Down) == Swag.U64.Max)

    // Equalize resets every track.
    let document = workspace.activeDocument()
    Swag.require(document.runCommand(SceneCommands.Equalize))
    Swag.require(scene.columnCuts.fraction(1, 3) == 1.0 / 3 and scene.columnCuts.fraction(2, 3) == 2.0 / 3)

    // The same three views stack in one column, where the row cuts take over.
    Swag.require(document.runCommand(SceneCommands.Layouts[3]))
    Swag.require(scene.layout == .Stacked and scene.dimensions() == {1, 3} and not scene.usesSplit())
    host.paint(ref host.surfaceWnd)
    Swag.require(workspace.dividerRect(columns: false, track: 2).height > 0 and workspace.dividerRect(columns: true, track: 1).height == 0)
    drag = screen(ref host, workspace, workspace.dividerRect(columns: false, track: 1).center())
    host.drag(drag, drag + Math.Point{0, 40})
    Swag.require(scene.rowCuts.fraction(1, 3) > 0.34 and scene.rowCuts.fraction(2, 3) == 2.0 / 3)
    Swag.require(scene.columnCuts.fraction(1, 3) == 1.0 / 3)
    Swag.require(workspace.neighbourCell(.Down) == 2 and workspace.neighbourCell(.Up) == 0)
}

// A third document opened beside keeps the row or the column the reader chose.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt")], .Stacked)
    openViews(ref host, workspace)

    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .Stacked and scene.dimensions() == {1, 2} and scene.usesSplit())
    workspace.openBeside(scopeTestFixturePath("srt/sample.srt"))
    openViews(ref host, workspace)
    Swag.require(scene.views.count == 3 and scene.layout == .Stacked and scene.dimensions() == {1, 3})

    Swag.require(workspace.activeDocument().runCommand(SceneCommands.Layouts[1]))
    Swag.require(scene.layout == .SideBySide and scene.dimensions() == {3, 1})
    workspace.closeView(2)
    Swag.require(scene.views.count == 2 and
                 scene.layout == .SideBySide and
                 scene.dimensions() == {2, 1} and
                 scene.usesSplit())
}

// A chosen hole invites with a faint sentence above its two direct actions, never a shortcut. A
// small cell gives up the sentence first and keeps the actions stacked, inside the cell.
#test
{
    func chooseHole(host: *Testing.HeadlessHost, workspace: *ViewerWorkspace, layout: SceneLayout, cell: u64)->*ViewerHome
    {
        workspace.openScene([scopeTestFixturePath("png/sample.png")], layout)
        openViews(host, workspace)
        let scene = unwrap workspace.scene()
        var point = workspace.localToSurface(workspace.gridCellRect(scene, cell).center())
        host.surface.surfaceToScreen(ref point)
        host.click(point)
        Swag.require(workspace.vacancy and workspace.vacantCell == cell)
        discard host.renderSettled(ref host.surfaceWnd)
        return workspace.vacancy.home
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 780, height: 500)
    defer host.shutdown()
    let home = chooseHole(ref host, workspace, .Grid2, 3)
    Swag.require(home.isLocallyVisible() and home.isVacant() and home.rows.isEmpty() and home.places.isEmpty())
    Swag.require(home.openButton.isVisible() and home.exploreButton.isVisible())
    Swag.require(not home.resumeButton.isVisible() and not home.clearButton.isVisible())
    let place = home.layout()
    Swag.require(place.invite and place.line < home.openButton.position.y)
    Swag.require(home.openButton.position.bottom() <= home.exploreButton.position.y)
    Swag.require(home.openButton.position.x == home.exploreButton.position.x)

    // Return in the hole still asks for a file.
    host.acceptModalFileDialog(scopeTestFixturePath("cpp/sample.cpp"))
    host.keyPress(.Return)
    openViews(ref host, workspace)
    Swag.require(not workspace.vacancy and workspace.scene()!.views.count == 2)
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 780, height: 330)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("png/sample.png")], .Grid3)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    var point = workspace.localToSurface(workspace.gridCellRect(scene, 8).center())
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(workspace.vacancy and workspace.vacantCell == 8)
    discard host.renderSettled(ref host.surfaceWnd)
    let home  = workspace.vacancy.home
    let place = home.layout()
    Swag.require(not place.invite)
    Swag.require(home.openButton.position.bottom() <= home.exploreButton.position.y)
    Swag.require(home.exploreButton.position.bottom() <= home.clientRect().bottom())
}

// The empty pane beside an Explorer accepts a file drop.
#test
{
    let other     = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    let folder    = unwrap Path.directoryName(other)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, unwrap workspace.primary.explorer)
    workspace.setLayout(.SideBySide)
    let scene = unwrap workspace.scene()
    var point = workspace.localToSurface(workspace.gridCellRect(scene, 1).center())
    host.surface.surfaceToScreen(ref point)
    Swag.require(host.dragFilesOver(point, [other.toString()]) == .Copy)
    Swag.require(workspace.dropView == 1)
    Swag.require(host.dropFiles(point, [other.toString()]) == .Copy)
    completeQueuedViewerFile(ref host, unwrap scene.views[1].document)
    Swag.require(workspace.scene() == scene and scene.views.count == 2)
    Swag.require(workspace.primary.isExploring() and scene.views[1].path == other)
    let dropped = unwrap scene.views[1].document
    workspace.selectView(0)
    host.finishAnimations()
    Swag.require(dropped.paneBar.close.isVisible())
    host.clickWnd(dropped.paneBar.close)
    Swag.require(scene.cellCount() == 2 and scene.views.count == 2)
    host.finishAnimations()
    host.clickWnd(dropped.home.closePane)
    Swag.require(scene.cellCount() == 1 and
                 scene.views.count == 1 and
                 workspace.activeDocument() == workspace.primary)
}

// Closing an empty pane keeps the live viewer, its file and the tab.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp")], .SideBySide)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    for layout in [SceneLayout.SideBySide, .Stacked, .Columns3, .Grid2, .Grid3]
    {
        workspace.setLayout(layout)
        let cross = unwrap workspace.emptyCrosses[1]
        Swag.require(cross.isVisible())
        host.clickWnd(cross)
        Swag.require(workspace.scene()!.cellCount() == 1 and workspace.activeDocument() == document)
        workspace.setLayout(layout)
        workspace.focusVacancy(1)
        Swag.require(not cross.isVisible())
        discard host.renderSettled(ref host.surfaceWnd)
        let home = (unwrap workspace.vacancy).home
        Swag.require(home.closePane.isVisible())
        Swag.require(home.closePane.position.bottom() <= home.openButton.position.y)
        host.clickWnd(home.closePane)
        Swag.require(not workspace.vacancy and workspace.activeDocument() == document)
        Swag.require(workspace.scene()!.layout == .Single and workspace.documentCount() == 1)
    }
}

// A sparse column keeps its vertical order even when the lower file opened first.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt")], .Grid3)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    scene.views[0].cellPlusOne = 9
    scene.views[1].cellPlusOne = 3
    let active = workspace.activeDocument()
    workspace.focusVacancy(0)
    host.keyPress(.W, .Control)
    Swag.require(scene.layout == .Stacked and scene.cellOf(0) == 1 and scene.cellOf(1) == 0)
    Swag.require(workspace.activeDocument() == active and scene.views.count == 2)
}

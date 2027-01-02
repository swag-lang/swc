#global private

using Core, Gui

// A seek mark belongs to the chosen time and leaves the playback position alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 320)
    defer host.shutdown()
    let wave = Wnd.create!{Viewers.Sound.WaveformView}(ref host.root, "", {0, 0, 400, 180})
    wave.duration = 20
    wave.sourcePosition = 3
    wave.indicateSeek(9)
    Swag.require(wave.seekPresence == 0)
    host.setReducedMotion(false)
    wave.indicateSeek(9)
    host.advanceAnimations(0.06)
    Swag.require(wave.seekPresence > 0 and wave.seekPresence < 1)
    host.paint()
    wave.indicateSeek(12)
    Swag.require(wave.seekPosition == 12 and wave.sourcePosition == 3)
    host.finishAnimations()
    Swag.require(wave.seekPresence == 0)
}

// Closing and reopening Find in the middle of its arrival must never lose a keystroke.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(scopeTestFixturePath("txt/comprehensive.txt"))
    completeQueuedViewerFile(ref host, window)
    host.finishAnimations()
    host.setReducedMotion(false)

    window.showSearch()
    Swag.require(window.searchBar.isLocallyVisible() and window.searchBox.hasFocus())
    host.advanceAnimations(0.04)
    Swag.require(window.searchBar.presentationOpacity > 0 and window.searchBar.presentationOpacity < 1)
    window.hideSearch()
    Swag.require(not window.searchBar.isLocallyVisible() and not window.searchBox.hasFocus())
    window.showSearch()
    host.finishAnimations()
    Swag.require(window.searchBox.hasFocus() and window.searchBar.presentationOpacity == 1)
    Swag.require(window.searchBar.presentationOffset == Math.Point{})
    window.hideSearch()
    host.finishAnimations()
    Swag.require(not window.searchBar.isLocallyVisible())
}

// An overlapping batch of previews shares a clock and leaves no running track.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 320)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(unwrap Path.directoryName(scopeTestFixturePath("txt/comprehensive.txt")))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Medium)
    let grid = explorer.grid
    host.finishAnimations()
    Swag.require(grid.previewArrival(false) == -1)
    host.setReducedMotion(false)
    let first = grid.previewArrival(false)
    host.advanceAnimations(0.04)
    let second = grid.previewArrival(false)
    Swag.require(first >= 0 and second > first and second < first + 1)

    // The first preview is further in than the second; one shown before the batch stays whole.
    let older = ExplorerEntry{previewStart: first}
    let newer = ExplorerEntry{previewStart: second}
    let shown = ExplorerEntry{}
    host.advanceAnimations(0.04)
    Swag.require(grid.previewOpacity(older) > grid.previewOpacity(newer) and grid.previewOpacity(newer) > 0)
    Swag.require(grid.previewOpacity(older) < 1 and grid.previewOpacity(shown) == 1)
    host.finishAnimations()
    Swag.require(grid.previewOpacity(newer) == 1)
    Swag.require(grid.previewClock >= second + 1 and not host.app.animator.isActive(grid.previewMotion))
}

// A drag from the gutter scrolls without further pointer input and commits on release.
#test
{
    let root = Testing.tempFilePath("scope-box-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    for index in 48
    {
        discard expect File.writeAllText(Path.combine(root, Format.toString("tile-%.txt", index)), "text")
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Medium)
    host.finishAnimations()
    let grid = explorer.grid
    let area = grid.clientRect()
    var start = grid.localToSurface(Math.Point{2, area.height * 0.3})
    var end = grid.localToSurface(Math.Point{area.width * 0.7, area.height - 2})
    host.surface.surfaceToScreen(ref start)
    host.surface.surfaceToScreen(ref end)
    host.mouseDown(start)
    host.moveMouse(end)
    Swag.require(grid.boxActive and grid.mouseCapture() == grid)
    let top = grid.scrollPos.y
    host.tickTimer(grid.boxTimer)
    Swag.require(grid.scrollPos.y > top)
    host.mouseUp(end)
    Swag.require(not grid.boxActive and grid.boxTimer == null and grid.mouseCapture() != grid)
    Swag.require(explorer.selectedFiles.order.count > 1)
    let count = explorer.selectedFiles.order.count
    host.mouseDown(start)
    host.moveMouse(end)
    host.keyPress(.Escape)
    host.mouseUp(end)
    Swag.require(not grid.boxActive and grid.boxTimer == null and explorer.selectedFiles.order.count == count)
}

#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// Fills `window` with a small folder of documents and pictures, in the mode the caller names.
func headerFolder(window: *ViewerWindow, mode: ExplorerMode)
{
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Z:/", tag: "Z:/")
    explorer.address.breadcrumb.addItem("Work", tag: "Z:/Work")
    explorer.address.breadcrumb.addItem("Reports", hasArrow: false, tag: "Z:/Work/Reports")
    explorer.address.setText("Z:/Work/Reports")
    explorer.address.refreshPath()
    explorer.title.setText("Reports")
    for name, index in ["alpha.md", "alpine.txt", "budget.md", "cover.png", "notes.txt", "plan.md"]
    {
        explorer.entries.add({name: name, path: name, size: 12_000 * (index + 1), modified: "2026-10-12 14:26", attempted: true})
    }

    explorer.setMode(mode)
    explorer.fill()
    explorer.show()
    window.updateSearchAvailability()
    window.applyLayout()
}

// Opens a window of `width` pixels holding the folder in `mode`.
func headerWindow(host: *Testing.HeadlessHost, width: s32, mode: ExplorerMode)->*ViewerWindow
{
    host.setup(width, 560)
    shipFrame(host)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    headerFolder(window, mode)
    return window
}

// A text query and a kind filter stand as chips between the path and the tools; the foot counts
// what passes. Full width, Names, Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = headerWindow(ref host, 960, .Names)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.setKindFilter(.Documents)
    explorer.filter.setText("al")
    window.applyLayout()
    Swag.require(explorer.queryChip.isLocallyVisible() and explorer.kindChip.isLocallyVisible())
    Swag.require(explorer.shown.count == 2)
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.header.chips.encre")
}

// The same filters in a narrow cell: the path gives way while the chips and tools keep their place.
// Details, Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = headerWindow(ref host, ViewerWindow.MinWidth, .Details)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    host.theme.setLight()
    host.notify(.ThemeChanged)
    explorer.setKindFilter(.Documents)
    explorer.filter.setText("al")
    window.applyLayout()
    Swag.require(explorer.shown.count == 2)
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.header.chips.narrow.paper")
}

// With several files chosen the foot counts them and offers Open and Compare. Names, Papier.
#[Swag.TestTag("golden")]
#test
{
    let picture = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(picture)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    host.theme.setLight()
    host.notify(.ThemeChanged)
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), picture], .SideBySide)
    openViews(ref host, workspace)
    let window = workspace.activeDocument()
    headerFolder(window, .Names)
    let explorer = unwrap window.explorer
    explorer.selectedFiles.add(0)
    explorer.selectedFiles.add(2)
    explorer.selected = 2
    explorer.list.selectLine(0)
    explorer.list.selectLine(2)
    explorer.showMediaInfo()
    Swag.require(explorer.openLink.isLocallyVisible() and explorer.compareLink.isLocallyVisible())
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.header.foot.paper")
}

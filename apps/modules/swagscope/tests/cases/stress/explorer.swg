#global private

using Core, Gui, Pixel

#[Swag.TestTag("stress")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    explorer.setMode(.Details)
    for index in 20_000
    {
        with var entry: ExplorerEntry
        {
            .name      = Format.toString("File %.txt", index)
            .attempted = true
        }

        explorer.entries.add(#move entry)
    }

    explorer.fill()
    explorer.selected = 1234
    explorer.setMode(.Small)
    window.applyLayout()
    let visible = explorer.grid.visibleRange()
    Swag.require(visible.end - visible.first < 100 and explorer.shown.count == 20_000)
    explorer.setMode(.Details)
    Swag.require(explorer.selected == 1234 and explorer.list.focusIndex == 1234)
    explorer.filter.setText("\"File 1234.txt\"")
    Swag.require(explorer.shown.count == 1 and explorer.shown[0] == 1234)
}

// Every file of a large folder is chosen at once: the foot counts them, and the grid paints them.
#[Swag.TestTag("stress")]
#test
{
    const Files = 20_000
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let explorer = Explorer.create(workspace.primary.documentPanel, workspace.primary)
    explorer.setMode(.Details)
    for index in Files
    {
        explorer.entries.add({name: Format.toString("File %.txt", index), path: Format.toString("/folder/File %.txt", index),
                              size: 1, attempted: true})
    }

    explorer.fill()
    explorer.setMode(.Medium)
    explorer.grid.select(0)
    explorer.grid.select(Files - 1, .Shift)
    Swag.require(explorer.selectedEntries().count == Files)
    Swag.require(explorer.isSelected(explorer.shown[Files / 2]))
    explorer.grid.select(10, .Control)
    Swag.require(explorer.selectionPaths().count == Files - 1 and not explorer.isSelected(explorer.shown[10]))
    explorer.refreshFoot()
    Swag.require(host.render(explorer.grid).isValid())
}

// A folder of an archive counts its items while a large archive is listed, not at each paint.
#[Swag.TestTag("stress")]
#test
{
    var listing = ExplorerListing{isArchive: true}
    for index in 60_000
    {
        listing.archive.entries.add({path: Format.toString("folder%/sub%/file%.txt", index % 300, index % 7, index)})
    }

    let folders = listing.children("")
    Swag.require(folders.count == 300)
    for ref entry in folders
    {
        Swag.require(entry.archiveItems == 7)
    }
}

// Tens of thousands of entries are cut in one pass, and the grid still finds and paints only what
// it shows.
#[Swag.TestTag("stress")]
#test
{
    const Files = 60_000
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    for index in Files
    {
        explorer.entries.add({name: Format.toString("file %.x%", index, index % 500), attempted: true})
    }

    explorer.sortBy(cast(u32, ExplorerColumn.Type), false)
    explorer.setMode(.Medium)
    window.applyLayout()
    Swag.require(explorer.groups.count == 500 and explorer.groups[499].firstRow == Files - 120)
    explorer.grid.select(Files - 1)
    let range = explorer.grid.visibleRange()
    Swag.require(range.end == Files and range.end - range.first < 100)
    Swag.require(explorer.grid.flow.pinned(explorer.grid.scrollPos.y).band == 499)
    Swag.require(host.render(explorer.grid).isValid())
    explorer.setMode(.Details)
    Swag.require(explorer.list.virtualSections().count == 500)
}

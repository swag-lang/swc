#global private

using Core, Gui, Pixel

func createGroupedPage(host: *Testing.HeadlessHost)->*ViewerWindow
{
    host.setup(ViewerWindow.MinWidth, 620)
    shipFrame(host)
    registerAppStrings(ref host.app.resources)
    g_ExplorerClock = GroupsToday
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Z:/", tag: "Z:/")
    explorer.address.breadcrumb.addItem("Downloads", hasArrow: false, tag: "Z:/Downloads")
    explorer.address.setText("Z:/Downloads")
    explorer.address.refreshPath()
    explorer.entries.add(datedEntry("Receipts", {2026, 10, 2, 9, 0, 0, 0}, directory: true))
    explorer.entries[0].children = 4
    for name, index in ["budget.ods", "notes.md", "plan.pdf", "sketch.svg", "talk.odp", "budget.old.ods", "letter.odt", "map.pdf", "poster.svg"]
    {
        let when: Time.DateTime = index < 3 ? {2026, 11, 21, 14 - cast(u16, index), 5, 0, 0} :
                                  (index < 5 ? {2026, 11, 20, 18, 30, 0, 0} : {2026, 9, 12 - cast(u16, index), 10, 0, 0, 0})
        explorer.entries.add(datedEntry(name, when, size: 40_000 * (index + 1)))
    }

    explorer.sortColumn = cast(u32, ExplorerColumn.Modified)
    explorer.descending = true
    explorer.sortPublishedEntries()
    explorer.show()
    window.updateSearchAvailability()
    return window
}

// Tiles sorted by date, scrolled: the label of the day in view is pinned over the tiles passing
// under it, and the next day opens its own line. Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = createGroupedPage(ref host)
    defer host.shutdown()
    defer g_ExplorerClock = {}
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    window.applyLayout()
    explorer.scroll.setScrollPos(0, explorer.grid.flow.bands[1].top + 60)
    let image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.groups.tiles.encre")
}

// Details sorted by date, with a row chosen in the second group. Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = createGroupedPage(ref host)
    defer host.shutdown()
    defer g_ExplorerClock = {}
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    explorer.updateSortIndicators()
    window.applyLayout()
    explorer.revealRow(2)
    let image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.groups.details.paper")
}

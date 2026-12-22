#global private

using Core, Gui

// The day every case below runs on: a Saturday.
internal const GroupsToday = Time.DateTime{2026, 11, 21, 15, 0, 0, 0}

internal func datedEntry(name: string, when: Time.DateTime, size = 1_u64, directory = false)->ExplorerEntry =>
{name: name, path: name, size: size, directory: directory, when: when,
 modified: when.year ? when.toString(.DateTimeIsoHm) : String{}, attempted: true}

// Writes the groups as `title:first row`, in order.
internal func groupsText(groups: [..] const ListSection)->String
{
    var result: String
    for ref group in groups
    {
        if result.count
        {
            result += " | "
        }

        result += Format.toString("%:%", group.title, group.firstRow)
    }

    return result
}

func groupsOf(entries: [..] const ExplorerEntry, column: ExplorerColumn, descending = false)->String
{
    var rows: Array!{u64}
    for index in entries.count
    {
        rows.add(index)
    }

    rows.sort(func|entries, column, descending|(a, b)->s32 =>
              entries[a].compareForSort(ref entries[b], cast(u32, column), descending))
    let groups = explorerGroups(entries, rows.toSlice(), cast(u32, column), descending, GroupsToday)
    return groupsText(groups.toSlice())
}

func selectedRow(explorer: *Explorer)->u64
{
    for index, row in explorer.shown where index == explorer.selected
    {
        return row
    }

    return Swag.U64.Max
}

func createGroupedExplorer(host: *Testing.HeadlessHost)->*Explorer
{
    host.setup(720, 560)
    registerAppStrings(ref host.app.resources)
    g_ExplorerClock = GroupsToday
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    return explorer
}

// Dates read as days, then as months, with the folders apart and unknown dates at the far end.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    var entries: Array!{ExplorerEntry}
    entries.add(datedEntry("unknown.txt", {}))
    entries.add(datedEntry("old.txt", {2025, 3, 5, 9, 8, 0, 0}))
    entries.add(datedEntry("spring.txt", {2026, 3, 9, 9, 8, 0, 0}))
    entries.add(datedEntry("month.txt", {2026, 11, 14, 23, 59, 0, 0}))
    entries.add(datedEntry("week.txt", {2026, 11, 15, 0, 0, 0, 0}))
    entries.add(datedEntry("thursday.txt", {2026, 11, 19, 8, 0, 0, 0}))
    entries.add(datedEntry("yesterday.txt", {2026, 11, 20, 23, 59, 0, 0}))
    entries.add(datedEntry("midnight.txt", {2026, 11, 21, 0, 0, 0, 0}))
    entries.add(datedEntry("tomorrow.txt", {2026, 11, 22, 0, 0, 0, 0}))
    entries.add(datedEntry("folder", {2024, 1, 1, 0, 0, 0, 0}, directory: true))

    let newest = groupsOf(entries.toSlice(), .Modified, descending: true)
    Swag.require(newest == "Folders:0 | After today:1 | Today:2 | Yesterday:3 | Last 7 days:4 | November:6 | March:7 | March 2025:8 | No date:9", newest)
    let oldest = groupsOf(entries.toSlice(), .Modified)
    Swag.require(oldest == "Folders:0 | No date:1 | March 2025:2 | March:3 | November:4 | Last 7 days:5 | Yesterday:7 | Today:8 | After today:9", oldest)
    Swag.require(groupsOf(entries.toSlice(), .Name).isEmpty())

    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    let french = groupsOf(entries[1 until 8], .Modified, descending: true)
    Swag.require(french == "Aujourd’hui:0 | Hier:1 | 7 derniers jours:2 | Novembre:4 | Mars:5 | Mars 2025:6", french)
}

// One group per extension, whatever its case, and bands of sizes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    var entries: Array!{ExplorerEntry}
    for name in ["b.PNG", "a.png", "notes.txt", "LICENSE", "photos"]
    {
        entries.add(datedEntry(name, {}, directory: name == "photos"))
    }

    let kinds = groupsOf(entries.toSlice(), .Type)
    Swag.require(kinds == "Folders:0 | No extension:1 | PNG:2 | TXT:4", kinds)

    entries.clear()
    for size, index in [0_u64, 1, 100 * 1024 - 1, 100 * 1024, 1 << 20, 10 << 20, 100 << 20, 1 << 30, 5 << 30]
    {
        entries.add(datedEntry(Format.toString("%.bin", index), {}, size))
    }

    let sizes = groupsOf(entries.toSlice(), .Size)
    Swag.require(sizes == "Empty:0 | Under 100 KB:1 | 100 KB to 1 MB:3 | 1 MB to 10 MB:4 | 10 MB to 100 MB:5 | 100 MB to 1 GB:6 | 1 GB and over:7", sizes)
}

// An order chosen while rows of another one are still on the page never cuts them at every row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    var entries: Array!{ExplorerEntry}
    for name in ["a.txt", "b.png", "c.txt"]
    {
        entries.add(datedEntry(name, {}))
    }

    let type = cast(u32, ExplorerColumn.Type)
    Swag.require(explorerGroups(entries.toSlice(), [0, 1, 2], type, false, GroupsToday).isEmpty())
    Swag.require(explorerGroups(entries.toSlice(), [1, 0, 2], type, false, GroupsToday).count == 2)
    Swag.require(explorerGroups(entries.toSlice(), [1, 0, 2], type, true, GroupsToday).isEmpty())
    Swag.require(explorerGroups(entries.toSlice(), [], type, false, GroupsToday).isEmpty())
    entries[2].directory = true
    Swag.require(explorerGroups(entries.toSlice(), [1, 0, 2], type, false, GroupsToday).isEmpty())
}

// Tiles stand under the label of their group: the pointer passes over it, it stays pinned while
// its group is in view, and the arrows cross from one group to the next in their column.
#test
{
    var host: Testing.HeadlessHost
    let explorer = createGroupedExplorer(ref host)
    defer host.shutdown()
    defer g_ExplorerClock = {}
    for index in 5
    {
        explorer.entries.add(datedEntry(Format.toString("today%.txt", index), GroupsToday))
    }

    for index in 20
    {
        explorer.entries.add(datedEntry(Format.toString("yesterday%.txt", index), {2026, 11, 20, 8, 0, 0, 0}))
    }

    explorer.setMode(.Medium)
    explorer.window.applyLayout()
    let grid = explorer.grid
    let flat = explorer.scroll.scrollSize.y
    Swag.require(explorer.groups.isEmpty() and grid.columns >= 3 and grid.columns < 5)
    explorer.sortBy(cast(u32, ExplorerColumn.Modified), true)
    Swag.require(groupsText(explorer.groups.toSlice()) == "Today:0 | Yesterday:5")
    Swag.require(explorer.scroll.scrollSize.y > flat)

    // The second group opens its own line.
    let columns = grid.columns
    Swag.require(grid.tileRect(5).x == grid.tileRect(0).x and grid.tileRect(5).y > grid.tileRect(4).bottom())
    Swag.require(grid.rowAt({grid.tileRect(0).x + 4, 4}) == Swag.U64.Max)
    for row in 25
    {
        let tile = grid.tileRect(row)
        if tile.bottom() < grid.clientRect().height
        {
            Swag.require(grid.rowAt({tile.x + 4, tile.y + 4}) == row)
        }
    }

    // Down from the first line reaches the shorter one, then the next group, and Up comes back.
    grid.select(columns - 1)
    host.focus(grid)
    host.keyPress(.Down)
    Swag.require(explorer.selected == explorer.shown[4])
    host.keyPress(.Down)
    Swag.require(explorer.selected == explorer.shown[5 + (4 - columns)])
    host.keyPress(.Up)
    Swag.require(explorer.selected == explorer.shown[4])
    host.keyPress(.Right)
    Swag.require(explorer.selected == explorer.shown[5])
    host.keyPress(.Left)
    Swag.require(explorer.selected == explorer.shown[4])

    // The label names the group under it at every height, and no chosen tile hides behind it.
    host.keyPress(.End)
    let height = grid.flow.headingHeight
    Swag.require(grid.scrollPos.y > 0 and grid.flow.pinned(grid.scrollPos.y).band == 1)
    let second = grid.flow.bands[1].top
    Swag.require(grid.flow.pinned(second - height * 0.5).band == 0 and grid.flow.pinned(second - height * 0.5).bottom == height * 0.5)
    Swag.require(grid.flow.pinned(second).band == 1 and grid.flow.pinned(second).bottom == height)
    for 8
    {
        host.keyPress(.Up)
        let row = selectedRow(explorer)
        Swag.require(grid.tileRect(row).y >= grid.scrollPos.y + height)
        let range = grid.visibleRange()
        Swag.require(row >= range.first and row < range.end)
    }

    Swag.require(selectedRow(explorer) < columns)
    Swag.require(host.render(grid).isValid())
}

// Names and Details name the same groups, and the name order names none.
#test
{
    var host: Testing.HeadlessHost
    let explorer = createGroupedExplorer(ref host)
    defer host.shutdown()
    defer g_ExplorerClock = {}
    for name, index in ["a.txt", "b.png", "c.txt", "d.png"]
    {
        explorer.entries.add(datedEntry(name, GroupsToday, size: index * 2_000_000))
    }

    for mode in [ExplorerMode.Names, .Details]
    {
        explorer.setMode(mode)
        explorer.sortBy(cast(u32, ExplorerColumn.Type), false)
        explorer.window.applyLayout()
        Swag.require(groupsText(explorer.list.virtualSections()) == "PNG:0 | TXT:2")
        Swag.require(explorer.list.lineCount() == 4)

        // The second line of the list is its first row.
        let line = explorer.list.lineHeight()
        host.click(explorer.list.listView.localToSurface(Math.Point{60, line * 1.5}))
        Swag.require(explorer.selected == explorer.shown[0])
        host.keyPress(.Down)
        host.keyPress(.Down)
        Swag.require(explorer.selected == explorer.shown[2])
        explorer.sortBy(cast(u32, ExplorerColumn.Size), false)
        Swag.require(groupsText(explorer.list.virtualSections()) == "Empty:0 | 1 MB to 10 MB:1")
        explorer.sortBy(cast(u32, ExplorerColumn.Name), false)
        Swag.require(explorer.list.virtualSections().count == 0)
    }
}

// The listing of an archive cuts its rows the same way.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 560)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(scopeTestFixturePath("zip/archive.zip", #curlocation))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Details)
    explorer.sortBy(cast(u32, ExplorerColumn.Type), false)
    window.applyLayout()
    let grid = explorer.grid
    Swag.require(grid.rows and
                 explorer.groups.count == grid.flow.bands.count and
                 explorer.groups[0].title == "Folders")
    let row = explorer.shown.count - 1
    let at  = Math.Point{40, grid.flow.place(row).y + 4}
    Swag.require(grid.rowAt(at) == row and grid.rowAt({40, 4}) == Swag.U64.Max)
}

// Results found below the folder join the groups as they arrive, and a tool reads the groups.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.sortBy(cast(u32, ExplorerColumn.Type), false)
    explorer.setSearchBelow(true, "alpha")
    completeSearch(ref host, explorer)
    Swag.require(groupsText(explorer.groups.toSlice()) == "Folders:0 | C:1 | MD:2 | TXT:3", groupsText(explorer.groups.toSlice()))
    explorer.revealRow(3)
    let selected = explorer.selected

    // A later batch: a kind already named grows, and a new one opens between the others.
    explorer.entries.add(datedEntry("alpha-late.md", {}))
    explorer.entries.add(datedEntry("alpha-late.png", {}))
    explorer.sortPublishedEntries()
    explorer.fill(preserveListSelection: true)
    Swag.require(explorer.selected == selected and explorer.list.isLineSelected(cast(u32, selectedRow(explorer))))
    let text = groupsText(explorer.list.virtualSections())
    Swag.require(text == "Folders:0 | C:1 | MD:2 | PNG:4 | TXT:5", text)

    var commands: Commands.Catalog
    expect window.registerViewCommands(ref commands)
    var reading: ExplorerGroupsReading
    expect commands.run("scope.explorer", ViewerCommands.GroupsRead, [], receive: func|result = ref reading|(value) fail { deref result = try cast(ExplorerGroupsReading, value) })
    Swag.require(reading.groups.count == 5 and reading.groups[2].title == "MD")
    Swag.require(reading.groups[2].first == 2 and reading.groups[2].count == 2 and reading.groups[4].count == 2)
    var failed = false
    catch commands.run("scope.explorer", ViewerCommands.GroupsRead, ["extra"]) { failed = true }
    Swag.require(failed)
}

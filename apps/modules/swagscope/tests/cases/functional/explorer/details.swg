#global private

using Core, Gui, Pixel

// Opening a ZIP shows sortable column headings over its detail rows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 500)
    host.theme.setLight()
    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(scopeTestFixturePath("zip/archive.zip"))
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.explorer != null)
    let explorer = window.explorer
    completeExplorer(ref host, explorer)
    window.applyLayout()

    Swag.require(explorer.footLabel.text() == explorer.footCount and not explorer.footCount.isEmpty())
    Swag.require(explorer.footLabel.toolTip == explorer.status.text())
    let header  = explorer.archiveHeader
    let archive = Viewers.Archive.texts()
    Swag.require(explorer.mode == .Details and header.isVisible())
    Swag.require(header.items.count == 6)
    Swag.require(header.itemAt(0).name.text == appStrings().explore_Name)
    Swag.require(header.itemAt(1).name.text == archive.ui_ColPackedBytes and header.itemAt(1).isClickable)
    Swag.require(header.itemAt(2).name.text == archive.ui_ColRawBytes and header.itemAt(2).isClickable)
    Swag.require(header.itemAt(3).name.text == appStrings().explore_Modified)
    Swag.require(header.itemAt(4).name.text == archive.ui_ColMethod and header.itemAt(4).isClickable)
    Swag.require(header.itemAt(5).name.text == archive.ui_Permissions and header.itemAt(5).isClickable)
    Swag.require(header.surfaceRect().x == explorer.grid.surfaceRect().x)
    let lastColumnRight = header.itemPositionAt(5) + header.itemWidthAt(5)
    Swag.require(lastColumnRight == explorer.grid.clientRect().width - ExplorerGrid.CellInset)

    header.sigColumnClicked.call(cast(*Wnd, header), 2_u32)
    completeExplorer(ref host, explorer)
    Swag.require(header.sortColumn == 2 and header.sortDirection == .Ascending)
    header.sigColumnClicked.call(cast(*Wnd, header), 2_u32)
    completeExplorer(ref host, explorer)
    Swag.require(header.sortColumn == 2 and header.sortDirection == .Descending)

    explorer.setMode(.Medium)
    Swag.require(not header.isVisible() and not explorer.list.isVisible())
    explorer.setMode(.Details)
    Swag.require(header.isVisible() and not explorer.list.isVisible())
}

// Writes a ZIP whose three files and one folder differ by every column an archive has, and opens
// it as Details in `host`.
private func openColumnsArchive(host: *Testing.HeadlessHost, path: string, width = 1250_s32)->*ViewerWindow
{
    var entries: [4] ZipFixtureEntry
    entries[0].name       = "a.txt"
    entries[0].method     = 8
    entries[0].creator    = 3
    entries[0].attributes = 0x81ED0000
    for _ in 25
    {
        entries[0].plain.add("one line that packs well\n")
    }

    var deflater: Compress.Deflate
    deflater.init(.BestSpeed, flags: .Zero)
    expect deflater.compress(ref entries[0].packed, entries[0].plain.toSlice())

    // Stored: larger than the packed form of `a.txt`, smaller than its plain form.
    entries[1].name       = "b.txt"
    entries[1].creator    = 3
    entries[1].attributes = 0x81A40000
    for _ in 200
    {
        entries[1].plain.add('b'_u8)
    }

    entries[1].packed = entries[1].plain

    // MS-DOS creator: no permission is recorded.
    entries[2].name       = "c.txt"
    entries[2].attributes = 0x81ED0000
    entries[2].plain.add('c'_u8)
    entries[2].packed     = entries[2].plain
    entries[3].name       = "z/"
    entries[3].creator    = 3
    entries[3].attributes = 0x41ED0010
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())

    host.setup(width, 600)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(path)
    let explorer = unwrap window.explorer
    completeExplorer(host, explorer)
    explorer.setMode(.Details)
    window.applyLayout()
    return window
}

// Joins the names of the rows, in the order the listing shows them.
private func shownOrder(explorer: *Explorer)->String
{
    var result: #returntype
    for index in explorer.shown
    {
        result += explorer.entries[index].name
        result += ' '
    }

    return result
}

// Every column of an archive orders its files, from the header and from its command, and folders
// stay first.
#test
{
    let path = Testing.tempFilePath("scope-archive-sort-", ".zip")
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    let window = openColumnsArchive(ref host, path)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.archiveHeader
    Swag.require(shownOrder(explorer) == "z a.txt b.txt c.txt ", shownOrder(explorer))

    func click(explorer: *Explorer, position: u32)
    {
        explorer.archiveHeader.sigColumnClicked.call(cast(*Wnd, explorer.archiveHeader), position)
    }

    // Packed size, then the same column again for the other direction.
    click(explorer, 1)
    Swag.require(header.sortColumn == 1 and header.sortDirection == .Ascending)
    Swag.require(shownOrder(explorer) == "z c.txt a.txt b.txt ", shownOrder(explorer))
    click(explorer, 1)
    Swag.require(header.sortColumn == 1 and header.sortDirection == .Descending)
    Swag.require(shownOrder(explorer) == "z b.txt a.txt c.txt ", shownOrder(explorer))

    // Unpacked size.
    click(explorer, 2)
    Swag.require(shownOrder(explorer) == "z c.txt b.txt a.txt ", shownOrder(explorer))

    // Method: Deflated before Stored, and the name decides between equals.
    window.sendCommandEvent(ViewerCommands.SortMethod)
    Swag.require(header.sortColumn == 4 and header.sortDirection == .Ascending)
    Swag.require(shownOrder(explorer) == "z a.txt b.txt c.txt ", shownOrder(explorer))
    click(explorer, 4)
    Swag.require(shownOrder(explorer) == "z c.txt b.txt a.txt ", shownOrder(explorer))

    // Permissions: a file that records none comes before every recorded mode.
    click(explorer, 5)
    Swag.require(header.sortColumn == 5 and header.sortDirection == .Ascending)
    Swag.require(shownOrder(explorer) == "z c.txt b.txt a.txt ", shownOrder(explorer))
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.SortPermissions).checked == true)

    // The order survives a new reading of the archive.
    window.sendCommandEvent(ViewerCommands.Refresh)
    completeExplorer(ref host, explorer)
    Swag.require(header.sortColumn == 5 and shownOrder(explorer) == "z c.txt b.txt a.txt ", shownOrder(explorer))

    // A folder has none of these columns: it stands by name, and its commands leave.
    explorer.navigate(unwrap Path.directoryName(scopeTestFixturePath("zip/archive.zip")), "")
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.listing.isArchive and explorer.sortColumn < ExplorerColumnValues.count)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.SortPermissions).hidden)
}

// A dragged separator resizes its column and leaves the others in place. The page scrolls sideways,
// header and rows together, once the columns pass its edge.
#test
{
    let path = Testing.tempFilePath("scope-archive-resize-", ".zip")
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    let window = openColumnsArchive(ref host, path)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.archiveHeader
    var before: [6] f32
    for index in 6
    {
        before[index] = header.itemWidthAt(index)
        Swag.require(before[index] > 0 and header.itemAt(index).isResizable)
    }

    func separator(header: *Header, position: u32)->Math.Point
    {
        let x  = header.itemViewPositionForColumn(position) + header.itemWidthAt(position) + 1
        var pt = header.localToSurface(Math.Point{x, header.clientRect().vertCenter()})
        header.surface!.surfaceToScreen(ref pt)
        return pt
    }

    // The names give up room: every other column keeps its width.
    var from = separator(header, 0)
    host.drag(from, from - Math.Point{80, 0})
    Swag.require(Math.abs(header.itemWidthAt(0) - (before[0] - 80)) <= 1, Format.toString("%", header.itemWidthAt(0)))
    for index in 1 until 6
    {
        Swag.require(header.itemWidthAt(index) == before[index])
    }

    Swag.require(explorer.sortColumn == 0 and explorer.scroll.scrollSize.x == 0)

    // Past the edge of the page, the rows scroll under their header.
    from = separator(header, 1)
    host.drag(from, from + Math.Point{300, 0})
    Swag.require(Math.abs(header.itemWidthAt(1) - (before[1] + 300)) <= 1)
    Swag.require(explorer.scroll.scrollSize.x > explorer.grid.clientRect().width)
    explorer.scroll.setScrollPos(120, 0)
    host.app.animator.finishAll()
    Swag.require(explorer.grid.scrollPos.x == 120 and header.scrollPos.x == 120)
    let cell = explorer.grid.localToSurface(Math.Point{header.itemPositionAt(2) - explorer.grid.scrollPos.x, 0}).x
    let head = header.localToSurface(Math.Point{header.itemViewPositionForColumn(2), 0}).x
    Swag.require(Math.abs(cell - head) <= 1)

    // A column never closes on itself.
    from = separator(header, 1)
    host.drag(from, from - Math.Point{2_000, 0})
    Swag.require(header.itemWidthAt(1) == ExplorerGrid.ArchiveColumnMinimum)

    // The widths belong to the reader until they ask for the page's own again.
    let size = window.position.size()
    window.resize(size.x - 50, size.y)
    window.applyLayout()
    Swag.require(header.itemWidthAt(1) == ExplorerGrid.ArchiveColumnMinimum)
    window.resize(size.x, size.y)
    window.applyLayout()
    window.sendCommandEvent(ViewerCommands.ColumnsFit)
    let filled = header.itemPositionAt(5) + header.itemWidthAt(5)
    Swag.require(Math.abs(filled - (explorer.grid.clientRect().width - ExplorerGrid.CellInset)) <= 1)
    Swag.require(explorer.scroll.scrollSize.x == 0 and explorer.grid.scrollPos.x == 0)
    window.sendCommandEvent(ViewerCommands.ColumnsReset)
    for index in 6
    {
        let width = header.itemWidthAt(index)
        Swag.require(width == before[index], Format.toString("column %: % instead of %", index, width, before[index]))
    }
}

// A page too narrow for every column hides the last ones, separators included, and brings them
// back with room even after a resize.
#test
{
    let path = Testing.tempFilePath("scope-archive-narrow-", ".zip")
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    let window = openColumnsArchive(ref host, path, width: 560)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.archiveHeader
    Swag.require(header.itemWidthAt(5) == 0 and not header.itemAt(5).isResizable)
    header.setItemWidth(2, 130)
    Swag.require(header.itemWidthAt(2) == 130 and header.itemWidthAt(5) == 0)
    window.resize(1_250, 600)
    window.applyLayout()
    Swag.require(header.itemWidthAt(2) == 130 and header.itemWidthAt(5) > 0 and header.itemAt(5).isResizable)
}

// Local audio inspection can provide a track duration without a network lookup or sample decode.
#test
{
    let file = scopeTestFixturePath("wav/pacman-beginning.wav")
    Swag.require(localSoundDuration(file) >= 4)
}

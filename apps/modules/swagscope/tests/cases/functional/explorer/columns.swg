#global private

using Core, Gui

// Writes a folder of three text files whose size and line count tell them apart, and opens it as
// Details in `host`, wide enough for every column unless told otherwise. The files are `one`
// (1 line), `three` (3 lines) and `five` (5 lines, the shortest).
func openColumnsExplorer(host: *Testing.HeadlessHost, root: string, width = 1500.0_f32)->*ViewerWindow
{
    discard expect File.writeAllText(Path.combine(root, "one.txt"), "a\n")
    discard expect File.writeAllText(Path.combine(root, "three.txt"), "aaaaaaaaaaaaaaaaaaaa\nb\nc\n")
    discard expect File.writeAllText(Path.combine(root, "five.txt"), "1\n2\n3\n4\n5\n")
    host.setup(width, 560)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(host, explorer)
    explorer.setMode(.Details)
    return window
}

// Waits for the listing and for the details read beside it: the lines of a file come with them.
func completeExplorerDetails(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    completeExplorer(host, explorer)
    if explorer.details.started
    {
        explorer.details.task.wait()
        host.pump()
    }
}

// Lists the names of the files of the listing, in the order it shows them.
func shownNames(explorer: *Explorer)->Array!{String}
{
    var result: #returntype
    for index in explorer.shown where not explorer.entries[index].directory
    {
        result.add(explorer.entries[index].name)
    }

    return result
}

// Without a choice the Details listing keeps the columns it has always had.
#test
{
    let root = Testing.tempFilePath("scope-columns-default-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window = openColumnsExplorer(ref host, root)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.list.header
    Swag.require(explorer.columns.mask == ExplorerColumns.Default)
    Swag.require(header.items.count == 5)
    let text = appStrings()
    Swag.require(header.itemAt(0).name.text == text.explore_Name and header.itemWidthAt(0) == 320)
    Swag.require(header.itemAt(1).name.text == text.explore_Type and header.itemWidthAt(1) == 96)
    Swag.require(header.itemAt(2).name.text == text.explore_Size and header.itemWidthAt(2) == 88)
    Swag.require(header.itemAt(3).name.text == text.explore_Modified and header.itemWidthAt(3) == 140)
    Swag.require(header.itemAt(4).name.text == text.explore_Duration and header.itemWidthAt(4) == 80)
    Swag.require(not header.itemAt(4).isClickable)
    Swag.require(explorer.shownColumns.count == 5 and explorer.sortColumn == 0)

    // A state saved before the columns could be chosen keeps the default set.
    var old: ExplorerFolderState
    Swag.require(old.columns.mask == ExplorerColumns.Default)
    old.columns.mask = 0
    Swag.require(old.columns.normalized().mask == 1)
}

// A column is shown or hidden on its own; the name stays, and the rest keep their order.
#test
{
    let root = Testing.tempFilePath("scope-columns-toggle-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window = openColumnsExplorer(ref host, root)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.list.header
    let text     = appStrings()

    explorer.showColumn(.Lines, true)
    explorer.showColumn(.Created, true)
    Swag.require(header.items.count == 7)
    Swag.require(header.itemAt(5).name.text == text.explore_Created)
    Swag.require(header.itemAt(6).name.text == text.explore_LinesColumn and header.itemAt(6).horzAlign == .Left)

    explorer.showColumn(.Size, false)
    explorer.showColumn(.Name, false)
    Swag.require(header.items.count == 6)
    Swag.require(header.itemAt(0).name.text == text.explore_Name)
    Swag.require(header.itemAt(2).name.text == text.explore_Modified)

    // A column that comes back is as wide as the reader left it.
    explorer.list.header.setItemWidthForColumn(2, 175)
    explorer.showColumn(.Size, true)
    Swag.require(header.itemAt(2).name.text == text.explore_Size and header.itemWidthAt(2) == 88)
    Swag.require(header.itemAt(3).name.text == text.explore_Modified and header.itemWidthAt(3) == 175)

    // The cells follow the shown columns, once the details of the listing have landed.
    if explorer.details.started
    {
        explorer.details.task.wait()
        host.pump()
    }

    var line: ListLine
    let fill = unwrap explorer.list.onFillVirtualLine
    fill(explorer.list, ref line, 0)
    Swag.require(line.itemAt(0).name.text == "five.txt" and line.itemAt(1).name.text == ".txt")
    Swag.require(line.itemAt(6).name.text == "5" and line.itemAt(2).name.text == StrConv.toDisplaySize(10))

    // The view options and the commands change the same set.
    let sheet = OptionSheet.View.create(explorer.modeMenu, func|explorer|(page) { explorer.describeViewOptions(page) }, owner: explorer)
    sheet.refresh()
    Swag.require(sheet.activateRow(text.explore_Columns))
    Swag.require(sheet.activateRow(text.explore_Duration))
    Swag.require(not explorer.columns.has(.Duration) and header.items.count == 6)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.Columns[3]).checked == false)
    window.sendCommandEvent(ViewerCommands.Columns[3])
    Swag.require(explorer.columns.has(.Duration) and header.items.count == 7)
    sheet.destroy()

    window.sendCommandEvent(ViewerCommands.ColumnsReset)
    Swag.require(explorer.columns.mask == ExplorerColumns.Default and header.items.count == 5)
    Swag.require(header.itemWidthAt(3) == 140)

    // The columns are a choice of the Details listing alone.
    explorer.setMode(.Medium)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.ColumnsReset).hidden)
    explorer.setMode(.Details)
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.ColumnsReset).hidden)
}

// The list of names fills the page with the name, and gives the columns back as they were.
#test
{
    let root = Testing.tempFilePath("scope-columns-names-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window = openColumnsExplorer(ref host, root, width: 900)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.list.header
    let count    = header.items.count
    let name     = header.itemWidthAt(0)
    Swag.require(count > 1)
    for between in [ExplorerMode.Names, .Small, .Names, .Large]
    {
        explorer.setMode(.Names)
        discard host.render(window)
        explorer.setMode(between)
        discard host.render(window)
        explorer.setMode(.Details)
        discard host.render(window)
        Swag.require(header.items.count == count and header.itemWidthAt(0) == name)
    }
}

// Fit to Width makes the columns fill the page exactly, whatever they were.
#test
{
    let root = Testing.tempFilePath("scope-columns-fit-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window = openColumnsExplorer(ref host, root, width: 900)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.list.header
    explorer.showColumn(.Created, true)
    explorer.showColumn(.Accessed, true)
    Swag.require(header.items.count < 7)
    explorer.fitColumns()
    Swag.require(header.items.count == 7)
    let room = explorer.list.listView.paddedClientRect().width
    Swag.require(header.itemWidthAt(0) >= Explorer.MinimumNameWidth)
    Swag.require(Math.abs(header.contentWidth() - room) < 1)

    // What was fitted stays when the columns are built again.
    explorer.refitDetailColumns()
    Swag.require(header.items.count == 7 and Math.abs(header.contentWidth() - room) < 1)
}

// Every column that can be sorted orders the listing, and the order does not change when the
// columns around it come and go.
#test
{
    let root = Testing.tempFilePath("scope-columns-sort-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window = openColumnsExplorer(ref host, root)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    let header   = explorer.list.header
    explorer.showColumn(.Lines, true)
    explorer.showColumn(.Attributes, true)
    explorer.showColumn(.Dimensions, true)

    // Click "Lines" in its place among the columns.
    func position(explorer: *Explorer, column: ExplorerColumn)->u32
    {
        for id, at in explorer.shownColumns where id == cast(u32, column)
        {
            return cast(u32, at)
        }

        unreachable
    }

    header.sigColumnClicked.call(cast(*Wnd, header), position(explorer, .Lines))
    completeExplorerDetails(ref host, explorer)
    Swag.require(explorer.sortColumn == cast(u32, ExplorerColumn.Lines) and not explorer.descending)
    var names = shownNames(explorer)
    Swag.require(names.count == 3 and
                 names[0] == "one.txt" and
                 names[1] == "three.txt" and
                 names[2] == "five.txt")
    Swag.require(header.sortColumn == position(explorer, .Lines) and header.sortDirection == .Ascending)

    header.sigColumnClicked.call(cast(*Wnd, header), position(explorer, .Lines))
    completeExplorerDetails(ref host, explorer)
    names = shownNames(explorer)
    Swag.require(explorer.descending and names[0] == "five.txt" and names[2] == "one.txt")
    Swag.require(header.sortDirection == .Descending)

    // The marker follows the column when others are hidden, and the order is kept when its own
    // column is.
    explorer.showColumn(.Type, false)
    explorer.showColumn(.Attributes, false)
    Swag.require(header.sortColumn == position(explorer, .Lines) and header.sortDirection == .Descending)
    explorer.showColumn(.Lines, false)
    Swag.require(header.sortDirection == .None and explorer.sortColumn == cast(u32, ExplorerColumn.Lines))
    names = shownNames(explorer)
    Swag.require(names[0] == "five.txt" and names[2] == "one.txt")
    explorer.showColumn(.Lines, true)
    Swag.require(header.sortColumn == position(explorer, .Lines) and header.sortDirection == .Descending)

    // The size column sorts as before, and a duration is not a column to sort on.
    header.sigColumnClicked.call(cast(*Wnd, header), position(explorer, .Size))
    completeExplorerDetails(ref host, explorer)
    names = shownNames(explorer)
    Swag.require(explorer.sortColumn == 2 and not explorer.descending)
    Swag.require(names.count == 3 and
                 names[0] == "one.txt" and
                 names[1] == "five.txt" and
                 names[2] == "three.txt")
    Swag.require(not header.itemAt(position(explorer, .Duration)).isClickable)
}

// The chosen columns are part of the folder's saved presentation and come back with it.
#test
{
    let root  = Testing.tempFilePath("scope-columns-state-", "")
    let other = Path.combine(root, "other")
    expect Directory.create(other, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window = openColumnsExplorer(ref host, root)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    explorer.showColumn(.Created, true)
    explorer.showColumn(.Type, false)
    let chosen = explorer.columns.mask
    Swag.require(chosen != ExplorerColumns.Default)

    explorer.navigate(other)
    completeExplorerDetails(ref host, explorer)
    explorer.navigate(root)
    completeExplorerDetails(ref host, explorer)
    Swag.require(explorer.columns.mask == chosen)
    Swag.require(explorer.list.header.items.count == 5 and explorer.list.header.itemAt(1).name.text == appStrings().explore_Size)

    let saved = saveViewerState(window)
    window.folderViews.clear()
    explorer.resetColumns()
    Swag.require(explorer.columns.mask == ExplorerColumns.Default)
    loadViewerState(window, cast([..] const u8, saved))
    let state = unwrap window.privacy.folderView(root, "")
    Swag.require(state.columns.mask == chosen and state.mode == .Details)

    // A damaged set still shows the name, and nothing the version does not know.
    var damaged: ExplorerColumns
    damaged.mask = 0xFFFF_FFF0
    let usable = damaged.normalized()
    Swag.require(usable.has(.Name) and usable.shown().count == 7)
    damaged.mask = 0
    Swag.require(damaged.normalized().shown().count == 1)
}

// Details decodes no preview for a line, so the durations are read beside the listing.
#test
{
    let root = Testing.tempFilePath("scope-columns-duration-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let bytes = expect File.readAllBytes(scopeTestFixturePath("mp4/ffmpeg-h264-baseline.mp4"))
    for index in 30
    {
        let name = Format.toString("film %{02}.mp4", index)
        discard expect File.writeAllBytes(Path.combine(root, name), bytes.toSlice())
    }

    var host: Testing.HeadlessHost
    let window = openColumnsExplorer(ref host, root)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    Swag.require(explorer.durations.started, "Details reads the durations it lacks")

    // More films than one batch holds: each finished batch starts the next.
    for _ in 4
    {
        if explorer.durations.started
        {
            explorer.durations.task.wait()
            host.pump()
        }
    }

    for ref entry in explorer.entries where (Path.extension(entry.name) orelse "") == ".mp4"
    {
        Swag.require(entry.timed and entry.duration != 0, "every film has its duration")
    }
}

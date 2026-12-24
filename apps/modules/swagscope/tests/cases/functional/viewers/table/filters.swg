#global private

using Core, Gui, Viewers

const Shipments = "city,weight,day,status\nParis,120,2026-01-04,Ready\nLyon,4,2026-02-01T08:30:00Z,Waiting\nparis,38,2026/02/01,Ready\nOslo,,2026-03-09,\nLima,15,2026-01-31,Waiting\nParis,38,2025-12-31,Waiting\n"

func openShipments(host: *Testing.HeadlessHost)->*Table.Panel
{
    host.setup(820, 520)
    Table.registerTexts(ref g_App)
    var document = expect Table.parseDocument(Shipments, ',')
    let view     = Table.Panel.createDocument(ref host.root, #move document)
    view.dockStyle = .Center
    host.root.applyLayout()
    return view
}

func requireRows(view: *Table.Panel, rows: [..] const u32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    var shown: String
    for line in view.lineCount()
    {
        shown += Format.toString("% ", view.documentRow(line))
    }

    Swag.require(view.lineCount() == rows.count and view.list.lineCount() == rows.count, shown.toString(), loc)
    for row, line in rows
    {
        Swag.require(view.documentRow(line) == row, shown.toString(), loc)
    }
}

// Each test of a filter keeps the rows it describes. A quantity compares by its value, a date by
// its day, and an empty cell stands on neither side of a comparison.
#test
{
    var host: Testing.HeadlessHost
    let view = openShipments(ref host)

    func only(view: *Table.Panel, column: u32, filter: string, rows: [..] const u32, loc: Swag.SourceCodeLocation = #callerlocation)
    {
        view.clearFilters()
        Swag.require(view.addFilter(column, filter), filter, loc)
        requireRows(view, rows, loc)
    }

    only(view, 0, "par", [0_u32, 2, 5])
    only(view, 0, "!par", [1_u32, 3, 4])
    only(view, 0, "=Paris", [0_u32, 5])
    only(view, 0, "!=Paris", [1_u32, 2, 3, 4])
    only(view, 0, "/^l.*[ae]$/", [4_u32])
    only(view, 1, ">=38", [0_u32, 2, 5])
    only(view, 1, "<38", [1_u32, 4])
    only(view, 1, "=38.0", [2_u32, 5])
    only(view, 2, ">2026-01-31", [1_u32, 2, 3])
    only(view, 2, "=2026-02-01", [1_u32, 2])
    only(view, 2, "<=2026-01-04", [0_u32, 5])
    only(view, 3, "=", [3_u32])
    only(view, 3, "!=", [0_u32, 1, 2, 4, 5])

    view.clearFilters()
    requireRows(view, [0_u32, 1, 2, 3, 4, 5])
    Swag.require(not view.indexed)
}

// A condition that means nothing for its column is refused and leaves the rows alone.
#test
{
    var host: Testing.HeadlessHost
    let view = openShipments(ref host)
    Swag.require(not view.addFilter(0, "") and not view.addFilter(0, "!") and not view.addFilter(0, "/(/"))
    Swag.require(not view.addFilter(1, ">heavy") and not view.addFilter(2, "<2026") and not view.addFilter(9, "a"))
    Swag.require(view.filters.isEmpty() and view.lineCount() == 6)
}

// Filters add up, the foot sums the rows they keep, every one of them has a chip, and pressing a
// chip lifts that filter alone. The file row under the keyboard is kept and named.
#test
{
    var host: Testing.HeadlessHost
    let view = openShipments(ref host)
    view.revealLine(5)
    view.sendCommandEvent("scope.table.filterColumn", ["column: 1", "filter: paris"])
    view.sendCommandEvent("scope.table.filterColumn", ["column: 2", "filter: <100"])
    requireRows(view, [2_u32, 5])
    Swag.require(view.list.focusIndex == 1 and view.focusedRow() == 5)
    Swag.require(view.footSum == "76" and view.strip.isVisible() and view.strip.entries.count == 2)

    // The strip keeps every chip in view, on as many lines as a narrow table needs.
    view.strip.fit(190)
    Swag.require(view.strip.chips[1]!.position.y > view.strip.chips[0]!.position.y)

    view.strip.chips[0]!.sigCleared.call(unwrap view.strip.chips[0])
    requireRows(view, [1_u32, 2, 4, 5])
    Swag.require(view.filters.count == 1 and view.filters[0].column == 1)

    view.sendCommandEvent("scope.table.clearFilters")
    Swag.require(view.lineCount() == 6 and not view.strip.isVisible() and view.focusedRow() == 5)
}

// A second key orders the rows the first one leaves equal, empty cells last in both directions.
// Turning the first key over keeps the second; removing the first promotes it.
#test
{
    var host: Testing.HeadlessHost
    let view = openShipments(ref host)
    view.sendCommandEvent("scope.table.sortColumn", ["column: 4", "descending: false"])
    view.sendCommandEvent("scope.table.thenByColumn", ["column: 2", "descending: true"])
    requireRows(view, [0_u32, 2, 5, 4, 1, 3])
    view.sendCommandEvent("scope.table.sortColumn", ["column: 4", "descending: true"])
    requireRows(view, [5_u32, 4, 1, 0, 2, 3])
    Swag.require(view.strip.entries.count == 1)

    Swag.require(view.addFilter(0, "paris"))
    requireRows(view, [5_u32, 0, 2])

    view.sendCommandEvent("scope.table.removeSort", ["column: 4"])
    requireRows(view, [0_u32, 2, 5])
    Swag.require(view.sortColumn == 1 and view.thenBy.isEmpty())
    view.sendCommandEvent("scope.table.clearSort")
    Swag.require(view.sortColumn == Swag.U32.Max and view.list.header.sortDirection == .None)
}

// No row left says so, and search covers the rows and the columns shown.
#test
{
    var host: Testing.HeadlessHost
    let view = openShipments(ref host)
    Swag.require(view.addFilter(3, "Waiting"))
    var matches: Array!{Viewer.SearchMatch}
    view.collectMatches("paris", {}, ref matches)
    Swag.require(matches.count == 1 and matches[0].major == 5)
    Swag.require(view.revealMatch(matches[0], "paris") and view.list.focusIndex == view.lineOfRow(5))
    Swag.require(not view.revealMatch({major: 0}, "paris"))

    view.setColumnShown(0, false)
    matches.clear()
    view.collectMatches("paris", {}, ref matches)
    Swag.require(matches.isEmpty())

    Swag.require(view.addFilter(3, "Ready"))
    Swag.require(view.lineCount() == 0)
    discard host.render()
}

// A cell offers its own value as a filter, spelled exactly.
#test
{
    var host:   Testing.HeadlessHost
    let view = openShipments(ref host)
    var frames: u32
    host.app.sigFrame += func|host = ref host, view, ref frames|(_)
    {
        frames += 1
        Swag.require(frames < 100, "the sheet did not close")
        if view.mouseCapture() is OptionSheet.View as sheet
        {
            if frames == 1
            {
                Swag.require(sheet.activateRow(Format.toString(Table.texts().ui_FilterTo, "paris").toString()))
            }

            host.fireTimers()
        }
    }

    view.openColumnSheet(0, {40, 40}, 2)
    requireRows(view, [2_u32])
    Swag.require(view.filters[0].test == .Equals and view.filters[0].operand == "paris")
}

// The box asking for a condition refuses one the column cannot answer.
#test
{
    var host: Testing.HeadlessHost
    let view   = openShipments(ref host)
    let dialog = view.createFilterDialog(1)
    defer dialog.destroy()
    dialog.edit!.setText(">many")
    Swag.require(not dialog.validateResult!(dialog, Dialog.BtnOk) and view.filters.isEmpty())
    dialog.edit.setText(">20")
    Swag.require(dialog.validateResult(dialog, Dialog.BtnOk))
    requireRows(view, [0_u32, 2, 5])
}

// A long table is searched a slice at a time: the first match shows while the rest is read, and
// lines sorted meanwhile are read again from the first, each row once and in its new order.
#test
{
    const Rows = 40_000_u32
    var content = String.from("key,number,name\n")
    for index in Rows
    {
        content += Format.toString("%,%,row needle\n", Rows - index, index)
    }

    let file = Testing.tempFilePath("scope-table-slices-", ".csv")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, content)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    defer host.shutdown()
    let view = assume cast(*Table.Panel, window.currentView)

    Threading.waitUntil("every row of the table to load", func|host = ref host, view|()->bool
    {
        host.pump()
        host.fireTimers()
        return view.document.rowCount() == Rows and not view.load.isPending()
    })
    window.searchBox.setText("needle")
    Swag.require(not window.searchComplete and view.searchRunning)
    let first = window.searchMatches.count
    Swag.require(first > 0 and first < Rows and window.searchIndex == 0)

    view.sendCommandEvent("scope.table.sortColumn", ["column: 1", "descending: false"])
    Threading.waitUntil("the sorted table to be indexed and searched", func|host = ref host, view, window|()->bool
    {
        host.pump()
        host.fireTimers()
        return view.indexed and window.searchComplete
    })

    Swag.require(view.indexed and window.searchComplete and not view.searchRunning)
    Swag.require(window.searchMatches.count == Rows, Format.toString("% matches", window.searchMatches.count).toString())
    for ref match, line in window.searchMatches
    {
        Swag.require(match.major == Rows - 1 - line and match.minor == 2)
    }
}

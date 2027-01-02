#global private

using Core, Gui, Viewers

const Prices = "name,2024,unit price\nBolt,3,40\nAnchor,9,7\nClamp,5,12\n"

func openPrices(host: *Testing.HeadlessHost)->*Table.Panel
{
    host.setup(820, 420)
    Table.registerTexts(ref g_App)
    var document = expect Table.parseDocument(Prices, ',')
    let view     = Table.Panel.createDocument(ref host.root, #move document)
    view.dockStyle = .Center
    host.root.applyLayout()
    return view
}

// Lists what the lens of the window offers for `:query`.
func titles(host: *Testing.HeadlessHost, window: *ViewerWindow, query: string)->String
{
    var result: #returntype
    window.lens.open(Format.toString(":%", query).toString())
    host.finishAnimations()
    for section in window.lens.results.sections where section
    {
        for entry in section.entries
        {
            result += entry.title
            result += entry.disabled ? " (off)|" : "|"
        }
    }

    window.lens.close()
    host.finishAnimations()
    return result
}

// An address holds a row, a column by number or by heading, or both.
#test
{
    var host: Testing.HeadlessHost
    let view = openPrices(ref host)

    func requireAddress(view: *Table.Panel, text: string, row: u64, column: u32, loc: Swag.SourceCodeLocation = #callerlocation)
    {
        let {valid, address} = view.document.addressOf(text)
        Swag.require(valid and address.row == row and address.column == column, text, loc)
    }

    requireAddress(view, "12", 12, Swag.U32.Max)
    requireAddress(view, "2:3", 2, 2)
    requireAddress(view, "2:Unit Price", 2, 2)
    requireAddress(view, ":name", 0, 0)
    requireAddress(view, ":2024", 0, 1)
    for text in ["", "0", "2:", "2:9", "2:0", "x:2", "-1", "99999999999999999999999"]
    {
        Swag.require(not view.document.addressOf(text).valid, text)
    }
}

// Once the lines stop following the file, a number offers both spaces by name, and a row a filter
// leaves out says so instead of leading elsewhere.
#test
{
    let file = Testing.tempFilePath("scope-table-address-", ".csv")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, Prices)
    var host: Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, file, false)
    let view    = assume cast(*Table.Panel, window.currentView)
    let strings = Table.texts()
    let shown   = Format.toString(strings.ui_GoToRow, 2)
    let source  = Format.toString(strings.ui_GoToSourceRow, 2)
    Swag.require(titles(ref host, window, "2") == Format.toString("%|", shown))

    view.sortBy(1)
    Swag.require(titles(ref host, window, "2") == Format.toString("%|%|", shown, source))
    view.sendCommandEvent("scope.table.goToRow", ["position: 2:3"])
    Swag.require(view.list.focusIndex == 1 and view.focusedRow() == 2 and view.currentColumn == 2)
    view.sendCommandEvent("scope.table.goToSourceRow", ["position: 2:name"])
    Swag.require(view.list.focusIndex == 2 and view.focusedRow() == 1 and view.currentColumn == 0)

    Swag.require(view.addFilter(0, "!Anchor"))
    let gone = Format.toString(strings.ui_SourceRowHidden, 2)
    Swag.require(titles(ref host, window, "2") == Format.toString("%|% (off)|", shown, gone))
    view.revealLine(0)
    view.sendCommandEvent("scope.table.goToSourceRow", ["position: 2"])
    Swag.require(view.list.focusIndex == 0)
}

// Any other text searches the headings, and going to a hidden column shows it.
#test
{
    let file = Testing.tempFilePath("scope-table-headings-", ".csv")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, Prices)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    let view   = assume cast(*Table.Panel, window.currentView)
    Swag.require(titles(ref host, window, "PRI") == Format.toString("%|", Format.toString(Table.texts().ui_GoToColumn, "unit price")))
    view.setColumnShown(2, false)
    view.sendCommandEvent("scope.table.goToColumn", ["column: 3"])
    Swag.require(view.currentColumn == 2 and view.layout.hiddenCount() == 0)
}

// The current cell moves by keyboard, command and press, and stops at the edges of the table.
#test
{
    let file = Testing.tempFilePath("scope-table-cursor-", ".csv")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, Prices)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    let view   = assume cast(*Table.Panel, window.currentView)
    view.revealLine(0)

    func move(view: *Table.Panel, direction: string)
    {
        view.sendCommandEvent("scope.table.moveCell", ["direction:", direction])
    }

    move(view, "Right")
    host.pump()
    Swag.require(view.currentColumn == 1 and view.list.focusIndex == 0)
    move(view, "Right")
    move(view, "Right")
    host.pump()
    Swag.require(view.currentColumn == 2, "the cell stops at the last column")
    move(view, "Down")
    host.pump()
    Swag.require(view.currentColumn == 2 and view.list.focusIndex == 1)
    move(view, "Up")
    move(view, "Up")
    move(view, "Left")
    host.pump()
    Swag.require(view.currentColumn == 1 and view.list.focusIndex == 0)

    view.list.setFocus()
    host.keyPress(.Left)
    Swag.require(view.currentColumn == 0)
    host.keyPress(.Right)
    Swag.require(view.currentColumn == 1)

    let header = view.list.header
    let slot   = view.slotOf(2)
    let x      = header.itemViewPositionForColumn(slot) + header.itemWidthForColumn(slot) / 2
    let y      = view.list.lineHeight() * 1.5
    host.click(view.list.listView.localToSurface(Math.Point{x, y}))
    host.pump()
    Swag.require(view.currentColumn == 2 and view.list.focusIndex == 1)
}

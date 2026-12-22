#global private

using Core, Gui, Viewers

const Wide = "id,name,price,stock,place,note\n1,Bolt,3,40,A1,plain\n2,Anchor,9,7,B2,heavy\n3,Clamp,5,12,C3,steel\n"

func openWide(host: *Testing.HeadlessHost, width = 820)->*Table.Panel
{
    host.setup(width, 420)
    Table.registerTexts(ref g_App)
    var document = expect Table.parseDocument(Wide, ',')
    let view     = Table.Panel.createDocument(ref host.root, #move document)
    view.dockStyle = .Center
    host.root.applyLayout()
    return view
}

func headings(view: *Table.Panel)->String
{
    var result: #returntype
    for item in view.list.header.items where item
    {
        result += item.name.text
        result += " "
    }

    return result
}

// Hiding and moving keep each column's place among the others, and the hidden ones their neighbours.
#test
{
    var layout: Table.ColumnLayout
    layout.resize(5)
    Swag.require(layout.isNatural() and layout.setShown(1, false) and not layout.setShown(1, false))
    Swag.require(layout.move(0, 2) and layout.shown().toSlice() == [2_u32, 3, 0, 4])
    Swag.require(layout.move(4, 0) and layout.shown().toSlice() == [4_u32, 2, 3, 0])
    Swag.require(layout.setFrozen(9) and layout.frozen == 4)
    Swag.require(layout.setFrozen(2) and layout.setShown(4, false) and layout.frozen == 1)
    Swag.require(layout.setShown(4, true) and layout.frozen == 2)

    discard layout.setShown(0, false)
    discard layout.setShown(2, false)
    discard layout.setShown(3, false)
    Swag.require(not layout.setShown(4, false) and layout.shown().count == 1)
    Swag.require(layout.showAll() and layout.hiddenCount() == 0 and not layout.isNatural())
    layout.reset()
    Swag.require(layout.isNatural() and not layout.frozen)
}

// The commands name a column by its number in the file, wherever it stands. The cells, the copied
// text and a sort follow it, and the row numbers of the file stand before it on request.
#test
{
    var host: Testing.HeadlessHost
    let view = openWide(ref host)
    view.sendCommandEvent("scope.table.showColumn", ["--column=1", "--visible=false"])
    view.sendCommandEvent("scope.table.showColumn", ["--column=6", "--visible=false"])
    view.sendCommandEvent("scope.table.moveColumn", ["--column=3", "--position=1"])
    Swag.require(headings(view) == "price name stock place ", headings(view))
    Swag.require(view.strip.entries.count == 1)

    view.sendCommandEvent("scope.table.sortColumn", ["--column=3", "--descending=true"])
    Swag.require(view.list.header.sortColumn == 0 and view.documentRow(0) == 1)
    var line: ListLine
    view.fillLine(ref line, 0)
    Swag.require(line.itemAt(0).name.text == "9" and line.itemAt(1).name.text == "Anchor")

    view.revealLine(0)
    Swag.require(view.selectionText(withNames: true) == "price\tname\tstock\tplace\n9\tAnchor\t7\tB2\n")

    view.sendCommandEvent("scope.table.rowNumbers")
    Swag.require(headings(view) == "# price name stock place " and view.list.header.sortColumn == 1)
    var numbered: ListLine
    view.fillLine(ref numbered, 0)
    Swag.require(numbered.itemAt(0).name.text == "2" and numbered.itemAt(2).name.text == "Anchor")

    view.strip.chips[0]!.sigCleared.call(unwrap view.strip.chips[0])
    Swag.require(headings(view) == "# id price name stock place note " or headings(view) == "# price id name stock place note ", headings(view))
    view.sendCommandEvent("scope.table.resetColumns")
    Swag.require(headings(view) == "# id name price stock place note ")
}

// A width given or dragged stays with its column when it moves, and zero fits the content again.
#test
{
    var host: Testing.HeadlessHost
    let view   = openWide(ref host)
    let header = view.list.header
    let fitted = header.itemWidthForColumn(1)
    view.sendCommandEvent("scope.table.columnWidth", ["--column=2", "--width=210"])
    Swag.require(header.itemWidthForColumn(1) == 210)
    header.setItemWidthForColumn(0, 130)
    view.moveColumn(0, 5)
    Swag.require(header.itemWidthForColumn(0) == 210 and header.itemWidthForColumn(5) == 130)
    view.sendCommandEvent("scope.table.columnWidth", ["--column=2", "--width=0"])
    Swag.require(header.itemWidthForColumn(0) == fitted)
}

// A frozen column stays under its heading while the others scroll, and going to a column scrolls
// it clear of the frozen ones.
#test
{
    var host: Testing.HeadlessHost
    let view   = openWide(ref host, 420)
    let header = view.list.header
    view.sendCommandEvent("scope.table.freezeColumns", ["--count=1"])
    let place = view.list.cellTextRect(0, 0)
    view.sendCommandEvent("scope.table.goToColumn", ["--column=6"])
    let scroll = view.list.scrollWnd.scrollPosition().x
    Swag.require(scroll > 0 and view.currentColumn == 5)
    Swag.require(view.list.cellTextRect(0, 0).x == place.x and header.itemViewPositionForColumn(0) == header.itemPositionForColumn(0))

    view.sendCommandEvent("scope.table.goToColumn", ["--column=2"])
    Swag.require(view.list.scrollWnd.scrollPosition().x < scroll)
    Swag.require(header.itemViewPositionForColumn(1) >= header.frozenExtent() - 1)
    discard host.render()
}

// A heading dragged past its neighbour moves there, a plain click sorts, and Shift adds a key.
#test
{
    var host: Testing.HeadlessHost
    let view   = openWide(ref host)
    let header = view.list.header

    func gesture(header: *Header, from, goal: f32, modifiers: Input.KeyModifiers)
    {
        var evt = MouseEvent{kind: .Move, modifiers: modifiers}
        evt.surfacePos = header.localToSurface(Math.Point{from, 10})
        header.sendEvent(ref evt)
        evt.button = .Left
        evt.kind   = .Pressed
        header.sendEvent(ref evt)
        evt.surfacePos = header.localToSurface(Math.Point{goal, 10})
        evt.kind       = .Move
        header.sendEvent(ref evt)
        evt.kind   = .Released
        evt.button = .Left
        header.sendEvent(ref evt)
    }

    let first = header.itemPositionAt(0) + 20
    let third = header.itemPositionAt(2) + header.itemWidthAt(2) - 10
    gesture(header, first, third, .None)
    Swag.require(headings(view) == "name price id stock place note ", headings(view))
    Swag.require(view.sortColumn == Swag.U32.Max)

    gesture(header, first, first, .None)
    Swag.require(view.sortColumn == 1)
    let second = header.itemPositionAt(1) + 20
    gesture(header, second, second, .Shift)
    Swag.require(view.sortColumn == 1 and
                 view.thenBy.count == 1 and
                 view.thenBy[0].column == 2 and
                 not view.thenBy[0].descending)
    gesture(header, second, second, .Shift)
    Swag.require(view.thenBy[0].descending)
}

#global private

using Core, Pixel

func createSectionedList(host: *Testing.HeadlessHost, rows: u32)->*ListCtrl
{
    host.setup(300, 260)
    let list = ListCtrl.createSimple(ref host.root, {0, 0, 280, 240})
    list.updateFlags(.HotTrack)
    list.setLineHeight(20)
    list.onFillVirtualLine = func(_, line, index)
    {
        if line
        {
            discard line.setItem(0, Format.toString("row %", index).toString())
        }
    }

    list.setVirtualCount(rows)
    host.root.applyLayout()
    return list
}

// Section labels take a line each without becoming rows: the pointer finds the rows under them,
// a click on a label leaves the selection alone, and the keyboard passes over it.
#test
{
    var host: Testing.HeadlessHost
    let list = createSectionedList(ref host, 5)
    defer host.shutdown()
    list.setVirtualSections([ListSection{0, "First"}, ListSection{2, "Second"}])
    Swag.require(list.lineCount() == 5)

    func at(list: *ListCtrl, line: f32)->Math.Point => list.listView.localToSurface(Math.Point{40, line * list.lineHeight()})
    Swag.require(list.rowAt(at(list, 0.5)) == Swag.U32.Max)
    Swag.require(list.rowAt(at(list, 1.5)) == 0)
    Swag.require(list.rowAt(at(list, 2.5)) == 1)
    Swag.require(list.rowAt(at(list, 3.5)) == Swag.U32.Max)
    Swag.require(list.rowAt(at(list, 4.5)) == 2)
    Swag.require(list.rowAt(at(list, 6.5)) == 4)
    Swag.require(list.rowAt(at(list, 7.5)) == Swag.U32.Max)

    host.click(at(list, 2.5))
    Swag.require(list.focusIndex == 1 and list.isLineSelected(1))
    host.click(at(list, 3.5))
    Swag.require(list.focusIndex == 1 and list.isLineSelected(1))
    list.setFocus()
    host.keyPress(.Down)
    Swag.require(list.focusIndex == 2 and list.isLineSelected(2) and list.selectedLineCount() == 1)
    Swag.require(list.cellTextRect(2, 0).y >= 4 * list.lineHeight())
    Swag.require(list.dropMarkAt(at(list, 3.5)).index == 2 and list.dropMarkAt(at(list, 3.5)).mark == .Before)
}

// The label of the rows in view stays at the top until the next one pushes it out, covers no row
// brought into view, and leaves with the rows it names.
#test
{
    var host: Testing.HeadlessHost
    let list = createSectionedList(ref host, 100)
    defer host.shutdown()
    list.setVirtualSections([ListSection{0, "First"}, ListSection{40, "Second"}])
    let height = list.lineHeight()
    Swag.require(list.scrollWnd.scrollSize.y == 102 * height)

    list.scrollWnd.setScrollPos(0, 10 * height)
    Swag.require(list.pinnedSection().index == 0 and list.pinnedSection().bottom == height)
    Swag.require(list.rowAt(list.listView.localToSurface(Math.Point{40, height * 0.5})) == Swag.U32.Max)

    // The second label stands 41 lines down.
    list.scrollWnd.setScrollPos(0, 40.5 * height)
    Swag.require(list.pinnedSection().index == 0 and list.pinnedSection().bottom == height * 0.5)
    list.scrollWnd.setScrollPos(0, 41 * height)
    Swag.require(list.pinnedSection().index == 1 and list.pinnedSection().bottom == height)

    list.setFocusedIndex(40)
    Swag.require(list.scrollWnd.scrollPosition().y == 41 * height)
    list.setFocusedIndex(20)
    Swag.require(list.scrollWnd.scrollPosition().y == 20 * height)
    Swag.require(list.cellTextRect(20, 0).y >= height)
    discard host.render(list)

    list.updateVirtualCount(40)
    Swag.require(list.sections.count == 1 and list.scrollWnd.scrollSize.y == 41 * height)
    list.setVirtualCount(40)
    Swag.require(list.sections.isEmpty() and list.scrollWnd.scrollSize.y == 40 * height)
}

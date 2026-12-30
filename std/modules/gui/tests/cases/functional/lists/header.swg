#global private

using Swag, Core

// Changing measured column widths invalidates the parent layout.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 80)

    let row    = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 600, 40})
    let header = Header.create(row, {0, 0, 0, 24})
    header.addColumn("Name", 120)
    host.pump()
    let originalWidth = header.measure({}).preferred.x

    header.addColumn("Count", 75)
    host.pump()
    let addedWidth = header.measure({}).preferred.x
    Swag.require(addedWidth != originalWidth, "Adding a header column should change its measured content width")
    Swag.require(header.position.width == addedWidth,
                 Format.toString("Header after add: measured %, committed %", addedWidth, header.position.width).toString())

    header.setItemWidth(0, 250)
    host.pump()
    let resizedWidth = header.measure({}).preferred.x
    Swag.require(resizedWidth != addedWidth, "Changing a header column width should change its measured content width")
    Swag.require(header.position.width == resizedWidth,
                 Format.toString("Header after resize: measured %, committed %", resizedWidth, header.position.width).toString())
}

// Header columns are added with a name and width.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 80)
    let header = Header.create(ref host.root, {10, 10, 300, 24})
    Swag.require(header.items.isEmpty())

    header.addColumn("Name", 120)
    header.addColumn("Size", 80)
    Swag.require(header.items.count == 2)
    Swag.require(header.flags.has(.Clickable) and header.flags.has(.Separators))

    Swag.require(header.itemAt(0).name.text == "Name")
    Swag.require(header.itemAt(1).name.text == "Size")
    Swag.require(Math.abs(header.itemWidthAt(0) - 120) < 0.01)
    Swag.require(header.itemForColumn(1) == header.itemAt(1))

    header.setItemWidthLimits(0, 100, 140)
    header.setItemWidth(0, 20)
    Swag.require(header.itemWidthAt(0) == 100)
    header.setItemWidthForColumn(0, 300)
    Swag.require(header.itemWidthAt(0) == 140)

    header.setSortIndicator(1, .Descending)
    Swag.require(header.sortColumn == 1 and header.sortDirection == .Descending)
    header.clearSortIndicator()
    Swag.require(header.sortColumn == Swag.U32.Max and header.sortDirection == .None)
}

// A compact read-only table can keep the header baseline without drawing or activating vertical
// separators that imply configurable columns.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 70)
    host.root.backgroundStyle = .Window

    let header = Header.create(ref host.root, {10, 10, 200, 24})
    header.form = .Transparent
    header.addColumn("Offset", 80)
    header.addColumn("Value", 100)

    var evt = MouseEvent{kind: .Move}
    evt.surfacePos = header.localToSurface(Math.Point{92, 10})
    header.sendEvent(ref evt)
    Swag.require(header.hotSeparator)

    header.updateFlags(remove: .Separators)
    Swag.require(not header.flags.has(.Separators))
    Swag.require(not header.hotSeparator)
    header.sendEvent(ref evt)
    Swag.require(not header.hotSeparator)
    discard host.render()
}

// A header nested below a presented window keeps its local content clip when the subtree is
// rendered into an off-screen layer. A surface-space clip used to fall outside that layer and
// hide the column labels for the duration of a page transition.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 100)
    host.root.backgroundStyle = .Window

    let page   = Wnd.create!{Wnd}(ref host.root, null, {160, 10, 220, 60})
    let header = Header.create(page, {0, 10, 180, 24})
    header.form = .Transparent
    header.addColumn("Mounted", 160)

    let background = host.theme.colors.wnd_Bk
    let normal     = host.render()
    var normalInk: bool
    var y          = 22_s32
    while y < 41
    {
        var x = 164_s32
        while x < 240
        {
            if normal.pixelColor(x, y).argb != background.argb
            {
                normalInk = true
            }

            x += 1
        }

        y += 1
    }

    Swag.require(normalInk)

    page.setPresentationOpacity(0.5)
    page.setPresentationOffset({8, 0})
    let presented = host.render()
    var presentedInk: bool
    y = 22
    while y < 41
    {
        var x = 172_s32
        while x < 248
        {
            if presented.pixelColor(x, y).argb != background.argb
            {
                presentedInk = true
            }

            x += 1
        }

        y += 1
    }

    Swag.require(presentedInk)
}

// The local viewport clip follows the scroll position so the newly visible caption paints.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 84)
    host.root.backgroundStyle = .Window

    let header = Header.create(ref host.root, {38, 14, 140, 32})
    header.form = .Transparent
    header.addColumn("First", 130)
    header.addColumn("Last", 120, {}, .Right)
    header.scrollPos.x = header.itemPositionForColumn(1)

    let image      = host.render()
    let background = host.theme.colors.wnd_Bk.argb
    var ink        = false
    for y in 18 until 41
    {
        for x in 108 until 160
        {
            if image.pixelColor(cast(s32, x), cast(s32, y)).argb != background
            {
                ink = true
            }
        }
    }

    Swag.require(ink)
}

// A frozen column keeps its place while the others scroll under it, for the paint, the pointer and
// the cells of the list alike. A header too narrow for its frozen columns lets them scroll.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)
    let list = ListCtrl.createMultiColumns(ref host.root, {0, 0, 320, 160})
    list.addColumn("Name", 100)
    list.addColumn("Kind", 180)
    list.addColumn("Size", 180)
    let line = list.createLine("alpha")
    line.setItem(1, "beta")
    line.setItem(2, "gamma")
    list.computeLayout()
    host.pump()

    let header = list.header
    let name   = list.cellTextRect(0, 0)
    let kind   = list.cellTextRect(0, 1)
    header.setFrozenColumns(1)
    list.scrollWnd.setScrollPos(60, 0)
    Swag.require(header.scrollPos.x == 60 and header.isColumnFrozen(0) and not header.isColumnFrozen(1))
    Swag.require(list.cellTextRect(0, 0) == name and list.cellTextRect(0, 1).x == kind.x - 60)

    // The pointer over the frozen column reads it, not the one scrolled under it.
    Swag.require(header.columnAt(header.localToSurface(Math.Point{header.itemPositionForColumn(0) + 90, 5})) == 0)
    Swag.require(header.columnAt(header.localToSurface(Math.Point{header.frozenExtent() + 1, 5})) == 1)
    discard host.render()

    header.setItemWidth(0, 300)
    Swag.require(header.frozenExtent() == 0 and not header.isColumnFrozen(0))
}

// Dragging a movable column asks for the place it is dropped at. The same gesture without the flag,
// or a press that hardly moves, is a click that reports the keys held.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 60)
    let header = Header.create(ref host.root, {0, 0, 400, 30})
    header.addColumn("A", 100)
    header.addColumn("B", 100)
    header.addColumn("C", 100)

    var clicked, moved, place, pointed = Swag.U32.Max
    header.sigColumnClicked += func|ref clicked|(_, column)
    {
        clicked = column
    }

    header.sigColumnRightClicked += func|ref pointed|(_, column)
    {
        pointed = column
    }

    header.sigColumnMoved += func|ref moved, ref place|(_, column, index)
    {
        moved = column
        place = index
    }

    func send(header: *Header, kind: MouseEvent.Kind, button: Input.MouseButton, x: f32)
    {
        var evt = MouseEvent{kind: kind, button: button, modifiers: .Shift}
        evt.surfacePos = header.localToSurface(Math.Point{x, 10})
        header.sendEvent(ref evt)
    }

    let from = header.itemPositionAt(0) + 30
    let goal = header.itemPositionAt(1) + 80
    send(header, .Move, .Left, from)
    send(header, .Pressed, .Left, from)
    send(header, .Move, .Left, goal)
    send(header, .Released, .Left, goal)
    Swag.require(clicked == Swag.U32.Max and moved == Swag.U32.Max)

    header.updateFlags(.Movable)
    send(header, .Move, .Left, from)
    send(header, .Pressed, .Left, from)
    send(header, .Move, .Left, goal)
    send(header, .Released, .Left, goal)
    Swag.require(moved == 0 and place == 1 and clicked == Swag.U32.Max)

    send(header, .Move, .Left, from)
    send(header, .Pressed, .Left, from)
    send(header, .Move, .Left, from + 2)
    send(header, .Released, .Left, from + 2)
    Swag.require(clicked == 0 and header.clickModifiers.has(.Shift))

    send(header, .Released, .Right, goal)
    Swag.require(pointed == 1)
}

// Emptying the header while a column is pressed gives the mouse back.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 80)
    let header = Header.create(ref host.root, {0, 0, 600, 28})
    header.addColumn("Name", 200)
    var evt = MouseEvent{kind: .Pressed, button: .Left}
    evt.surfacePos = header.localToSurface(Math.Point{30, 10})
    header.sendEvent(ref evt)
    Swag.require(host.app.mouseCapture() == cast(*Wnd, header))
    header.clearColumns()
    Swag.require(host.app.mouseCapture() == null)
}

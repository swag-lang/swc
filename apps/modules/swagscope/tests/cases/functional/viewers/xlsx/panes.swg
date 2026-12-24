#global private

using Core, Gui, Gui.Testing, Viewers

// The client rectangle a pane gives a cell: the pane lays it out from its own origin, shifted behind
// the bars that come before it.
func paneCell(grid: *Xlsx.Grid, right, bottom: bool, address: Xlsx.Address)->Math.Rectangle
{
    let saved = grid.enterPane(right, bottom)
    defer grid.leavePane(right, bottom, saved)

    var rect = grid.cellRect(address, address)
    rect.x += right ? grid.splitX() : 0
    rect.y += bottom ? grid.splitY() : 0
    return rect
}

// The centre of a rectangle a pane lays out, as a client point.
func centreOf(rect: Math.Rectangle)->Math.Point => {rect.x + rect.width / 2, rect.y + rect.height / 2}

// An XLSX `state="split"` pane is a free split: its twips become pixels, the sheet view's top left
// cell starts the panes before a bar and the pane's own cell starts the bottom-right one.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/split-panes.xlsx"))
    Swag.require(workbook.sheets.count == 2)
    let both = ref workbook.sheets[0]
    Swag.require(both.name == "Both" and both.frozenColumns == 0 and both.frozenRows == 0)
    Swag.require(both.freeSplit.x == 300 and both.freeSplit.y == 200)
    Swag.require(both.freeSplit.leftColumn == 1 and both.freeSplit.rightColumn == 3)
    Swag.require(both.freeSplit.topRow == 0 and both.freeSplit.bottomRow == 11)
    Swag.require(both.freeSplit.activeRight and both.freeSplit.activeBottom)
    Swag.require(both.savedView.topLeft == Xlsx.Address{11, 3} and both.savedView.selection.active == Xlsx.Address{14, 5})

    // One bar only: both panes share the rows of the pane's cell, and the top-right pane is active.
    let across = ref workbook.sheets[1]
    Swag.require(across.name == "Across" and across.freeSplit.x == 250 and across.freeSplit.y == 0)
    Swag.require(across.freeSplit.leftColumn == 0 and across.freeSplit.rightColumn == 4)
    Swag.require(across.freeSplit.topRow == 4 and across.freeSplit.bottomRow == 4)
    Swag.require(across.freeSplit.activeRight and across.freeSplit.activeBottom)
    Swag.require(across.savedView.topLeft == Xlsx.Address{4, 4} and across.savedView.selection.active == Xlsx.Address{7, 6})
}

// Each pane of a split sheet answers for its own cells: the header filter, the note marker and the
// validation button are hit where the pane under the pointer draws them, and the cursor is drawn
// only in the active pane.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/split-panes.xlsx"), true, 900, 600)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.hasFreeSplit() and grid.splitX() == 300 and grid.splitY() == 200)
    Swag.require(grid.leftOriginX == grid.columnOffsets[1] and grid.originX == grid.columnOffsets[3])
    Swag.require(grid.topOriginY == 0 and grid.originY == grid.rowOffsets[11])
    Swag.require(grid.selected == Xlsx.Address{14, 5} and grid.paneIsActive(true, true))
    Swag.require(not grid.paneIsActive(false, true) and not grid.paneIsActive(true, false))

    // D1's filter button lies at a different place in the two panes above the bar.
    for right in [false, true]
    {
        let saved  = grid.enterPane(right, false)
        var button = grid.filterButtonRect({0, 3})
        grid.leavePane(right, false, saved)
        button.x += right ? grid.splitX() : 0
        let point = centreOf(button)
        let hit   = grid.addressAt(point)
        Swag.require(hit.found and hit.address == Xlsx.Address{0, 3})
        Swag.require(grid.areasAt(point, hit.found, hit.address).filter)
    }

    // E3's note marker is hit in both panes too, and only where the pane draws it.
    for right in [false, true]
    {
        let saved  = grid.enterPane(right, false)
        var marker = grid.noteMarkerRect({2, 4})
        grid.leavePane(right, false, saved)
        marker.x += right ? grid.splitX() : 0
        let point = centreOf(marker)
        let hit   = grid.addressAt(point)
        Swag.require(hit.found and hit.address == Xlsx.Address{2, 4})
        Swag.require(grid.areasAt(point, hit.found, hit.address).note)
    }

    // The validation button hangs on the cursor of the active pane and nowhere else.
    var button = Math.Rectangle{}
    scope
    {
        let saved = grid.enterPane(true, true)
        button = grid.validationButtonRect(grid.dataRect())
        grid.leavePane(true, true, saved)
    }

    button.x += grid.splitX()
    button.y += grid.splitY()
    Swag.require(button.width >= 5)
    var at = grid.addressAt(centreOf(button))
    Swag.require(grid.areasAt(centreOf(button), at.found, at.address).validation)
    grid.activeRight = false
    Swag.require(not grid.areasAt(centreOf(button), at.found, at.address).validation)
    grid.activeRight = true

    // The cursor of F15 is drawn in the bottom-right pane, and in the bottom-left pane (which shows
    // part of F15 as well) only once that pane is the active one.
    let rightRect = paneCell(grid, true, true, {14, 5})
    let leftRect  = paneCell(grid, false, true, {14, 5})
    Swag.require(leftRect.x < grid.headerWidth() + grid.splitX() and leftRect.right() > grid.headerWidth() + grid.splitX() - 40)
    grid.invalidate()
    var first = host.render(window)
    grid.activeRight = false
    grid.invalidate()
    var second  = host.render(window)
    let changed = func|grid, ref first, ref second|(rect: Math.Rectangle, limit: f32)->u32
    {
        var count  = 0_u32
        let origin = grid.localToSurface(Math.Point{rect.x, rect.y})
        for y in 0 until cast(s32, rect.height)
        {
            for x in 0 until cast(s32, Math.min(rect.width, limit))
            {
                let px = cast(s32, origin.x) + x
                let py = cast(s32, origin.y) + y
                count += first.pixelColor(px, py) != second.pixelColor(px, py) ? 1 : 0
            }
        }

        return count
    }

    Swag.require(changed(rightRect, rightRect.width) > 0)
    Swag.require(changed(leftRect, grid.headerWidth() + grid.splitX() - leftRect.x) > 0)
}

// Calc keeps a free split beside a frozen one on the other axis: the frozen columns lead both panes
// above and below the bar, and each pane keeps its own rows.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/mixed-splits.ods"))
    Swag.require(workbook.sheets.count == 2 and workbook.activeSheet == 0)
    let cols = ref workbook.sheets[0]
    Swag.require(cols.name == "Cols" and cols.frozenColumns == 2 and cols.frozenRows == 0)
    Swag.require(cols.freeSplit.x == 0 and cols.freeSplit.y == 200)
    Swag.require(cols.freeSplit.topRow == 1 and
                 cols.freeSplit.bottomRow == 12 and
                 cols.freeSplit.rightColumn == 4)
    Swag.require(cols.savedView.topLeft == Xlsx.Address{12, 4} and cols.savedView.selection.active == Xlsx.Address{14, 6})

    // Frozen rows with a bar between columns: the saved left and right origins both survive.
    let rows = ref workbook.sheets[1]
    Swag.require(rows.name == "Rows" and rows.frozenColumns == 0 and rows.frozenRows == 1)
    Swag.require(rows.freeSplit.x == 300 and rows.freeSplit.y == 0)
    Swag.require(rows.freeSplit.leftColumn == 1 and
                 rows.freeSplit.rightColumn == 5 and
                 rows.freeSplit.bottomRow == 6)
    Swag.require(not rows.freeSplit.activeRight)
    Swag.require(rows.savedView.topLeft == Xlsx.Address{6, 5} and rows.savedView.selection.active == Xlsx.Address{7, 2})
}

// Frozen columns beside a horizontal bar never scroll away, and the panes above and below the bar scroll on their own rows.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/mixed-splits.ods"), true, 700, 600)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.hasFreeSplit() and
                 grid.splitX() == 0 and
                 grid.splitY() == 200 and
                 grid.frozenWidth() == grid.columnOffsets[2] and
                 grid.frozenWidth() > 100)
    Swag.require(grid.originX == grid.columnOffsets[4] and
                 grid.originY == grid.rowOffsets[12] and
                 grid.topOriginY == grid.rowOffsets[1])

    let left   = grid.headerWidth() + 10
    let body   = grid.headerWidth() + grid.frozenWidth() + 10
    let top    = grid.headerHeight() + 10
    let bottom = grid.headerHeight() + grid.splitY() + 10
    Swag.require(grid.addressAt({left, top}).address == Xlsx.Address{1, 0})
    Swag.require(grid.addressAt({body, top}).address == Xlsx.Address{1, 4})
    Swag.require(grid.addressAt({left, bottom}).address == Xlsx.Address{12, 0})
    Swag.require(grid.addressAt({body, bottom}).address == Xlsx.Address{12, 4})

    // The wheel moves the pane under the pointer, and no step carries the body into the frozen band.
    let down = MouseEvent{kind: .Wheel, delta: Math.Point{0, -120}, surfacePos: grid.localToSurface(Math.Point{body, top})}
    var step = down
    grid.sendEvent(ref step)
    Swag.require(grid.topOriginY == grid.rowOffsets[1] + 60 and grid.originY == grid.rowOffsets[12])
    grid.scrollPane(true, true, -100000, 0)
    Swag.require(grid.originX == grid.frozenWidth())
    grid.scrollPane(true, false, -100000, -100000)
    Swag.require(grid.originX == grid.frozenWidth() and grid.topOriginY == 0)
}

// Frozen rows beside a vertical bar keep their row above both panes of the bottom, and the bar's
// two sides scroll their own columns.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/mixed-splits.ods"), true, 700, 600)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    panel.showSheet(1)
    let grid = unwrap panel.grid
    Swag.require(grid.hasFreeSplit() and grid.splitX() == 300 and grid.splitY() == 0 and grid.frozenOffset() > 0)
    Swag.require(grid.leftOriginX == grid.columnOffsets[1] and
                 grid.originX == grid.columnOffsets[5] and
                 grid.originY == grid.rowOffsets[6])

    let left   = grid.headerWidth() + 10
    let right  = grid.headerWidth() + grid.splitX() + 10
    let header = grid.headerHeight() + 5
    let body   = grid.headerHeight() + cast(f32, grid.frozenOffset()) + 5
    Swag.require(grid.addressAt({left, header}).address == Xlsx.Address{0, 1})
    Swag.require(grid.addressAt({right, header}).address == Xlsx.Address{0, 5})
    Swag.require(grid.addressAt({left, body}).address == Xlsx.Address{6, 1})
    Swag.require(grid.addressAt({right, body}).address == Xlsx.Address{6, 5})

    // The frozen row stays when either pane scrolls up, and the columns of the two panes are independent.
    grid.scrollPane(true, true, 0, -100000)
    Swag.require(grid.originY == grid.frozenOffset())
    grid.scrollPane(false, true, 128, 0)
    Swag.require(grid.leftOriginX == grid.columnOffsets[1] + 128 and grid.originX == grid.columnOffsets[5])
}

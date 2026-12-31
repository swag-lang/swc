#global private

using Core, Gui, Viewers

// Select cells of a workbook with the native pointer and keyboard, then change sheet.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let window = journey.window
    let file   = journey.copyData("xlsx/monthly-budget.xlsx", "budget.xlsx")
    window.openFile(file)
    journey.waitForFile(file)
    Swag.require(window.choices[window.activeChoiceIndex].key == "xlsx")
    let panel = expect cast(*Xlsx.Panel, window.currentView)
    journey.waitFor("grid", func|panel|()->bool => panel.grid != null)

    // A point of the surface that falls inside cell B2, whatever the layout and the scale.
    var point: Math.Point
    var found = false
    var y     = 0.0
    while y < panel.grid!.position.height and not found
    {
        var x = 0.0
        while x < panel.grid.position.width and not found
        {
            let cell = panel.grid.addressAt({x, y})
            if cell.found and cell.address.label() == "B2"
            {
                // Step inside, away from the border shared with the previous cell.
                point = panel.grid.localToSurface(Math.Point{x + 6, y + 6})
                found = true
            }

            x += 4
        }

        y += 4
    }

    Swag.require(found, "cell B2 is not on screen")

    var input = Testing.DesktopInput.create(ref journey.app, journey.surface)
    input.drag(ref panel.grid.wnd, point, point)
    journey.waitFor("native cell click", func|panel|()->bool => panel.grid!.selected.label() == "B2")
    input.shortcut(.Down, .None)
    journey.waitFor("native down arrow", func|panel|()->bool => panel.grid!.selected.label() == "B3")
    input.shortcut(.Right, .None)
    journey.waitFor("native right arrow", func|panel|()->bool => panel.grid!.selected.label() == "C3")
    input.shortcut(.Home, .Control)
    journey.waitFor("native return to the first cell", func|panel|()->bool => panel.grid!.selected.label() == "A1")

    // A workbook with two visible sheets, the last one active, for the page keys and the strip.
    let sheets = journey.copyData("xlsx/navigation.xlsx", "navigation.xlsx")
    window.openFile(sheets)
    journey.waitForFile(sheets)
    let book = expect cast(*Xlsx.Panel, window.currentView)
    journey.waitFor("active sheet", func|book|()->bool => book.sheet == 2 and book.grid != null)
    input.click(ref book.grid!.wnd)
    input.shortcut(.PageUp, .Control)
    journey.waitFor("native previous sheet", func|book|()->bool => book.sheet == 0 and book.sheetStrip.active == 0)
    input.click(ref book.sheetStrip.names[1].wnd)
    journey.waitFor("native sheet name click", func|book|()->bool => book.sheet == 2 and book.sheetStrip.active == 2)
}

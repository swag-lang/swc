#global private

using Core, Gui, Gui.Testing, Viewers

// Builds a one-sheet workbook whose view carries `view`, with one 10-wide column and two rows of text.
func zoomWorkbook(view: string)->String
{
    let sheet = Format.toString("""
        <worksheet><sheetViews>%</sheetViews>
          <cols><col min='1' max='1' width='10' customWidth='1'/></cols>
          <sheetData>
            <row r='1' ht='30' customHeight='1'><c r='A1' t='inlineStr'><is><t>Top</t></is></c></row>
            <row r='2'><c r='A2' t='inlineStr'><is><t>Below</t></is></c></row>
          </sheetData></worksheet>""", view)
    let parts = [
        {part: "xl/workbook.xml",            source: "<workbook><sheets><sheet name='Zoom' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels", source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/zoom.xml'/></Relationships>"},
        {part: "xl/worksheets/zoom.xml",     source: sheet.toString()}]
    var entries: Array!{ZipFixtureEntry}
    for member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-sheet-zoom-", ".xlsx")
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return path
}

// A saved zoomScale scales the column, row and font geometry of its sheet; the other views keep 100 percent.
#test
{
    let plain  = zoomWorkbook("<sheetView/>")
    let zoomed = zoomWorkbook("<sheetView zoomScale='150' zoomScaleNormal='150'/>")
    let layout = zoomWorkbook("<sheetView view='pageLayout' zoomScale='200'/>")
    defer
    {
        discard catch File.delete(plain.toString())
        discard catch File.delete(zoomed.toString())
        discard catch File.delete(layout.toString())
    }

    Swag.require((expect Xlsx.Workbook.load(plain.toString())).sheets[0].zoom == 100)
    let workbook = expect Xlsx.Workbook.load(zoomed.toString())
    Swag.require(workbook.sheets[0].zoom == 150)
    Swag.require((expect Xlsx.Workbook.load(plain.toString())).sheets[0].zoom == 100)
    Swag.require((expect Xlsx.Workbook.load(layout.toString())).sheets[0].zoom == 100)

    var host: HeadlessHost
    let first     = framedViewerWindow(ref host, plain.toString(), true)
    let basePanel = assume cast(*Xlsx.Panel, first.currentView)
    let base      = unwrap basePanel.grid
    let baseA1    = base.cellRect({0, 0}, {0, 0})
    let baseA2    = base.cellRect({1, 0}, {1, 0})
    Swag.require(base.zoom == 1 and baseA1.height == 40)

    var other: HeadlessHost
    let window = framedViewerWindow(ref other, zoomed.toString(), true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let a1     = grid.cellRect({0, 0}, {0, 0})
    let a2     = grid.cellRect({1, 0}, {1, 0})
    Swag.require(grid.zoom == 1.5)
    Swag.require(Math.abs(a1.width - baseA1.width * 1.5) < 0.01 and a1.height == 60)
    Swag.require(Math.abs(a2.y - (a1.y + 60)) < 0.01 and Math.abs(a2.height - baseA2.height * 1.5) < 0.01)
    Swag.require(grid.addressAt({a1.x + 2, a1.y + 55}).address.row == 0 and grid.addressAt({a2.x + 2, a2.y + 4}).address.row == 1)
}

// Keyboard, wheel and the named command change one zoom, which the sheet keeps when the grid is rebuilt.
#test
{
    let path = zoomWorkbook("<sheetView zoomScale='150'/>")
    defer discard catch File.delete(path.toString())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path.toString(), true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let width  = grid.cellRect({0, 0}, {0, 0}).width

    var wheelIn = MouseEvent{kind: .Wheel, delta: Math.Point{0, 120}, modifiers: .Control}
    grid.sendEvent(ref wheelIn)
    Swag.require(sheet.zoom == 175 and grid.zoom == 1.75)
    var plus = KeyEvent{kind: .Pressed, key: .OemPlus, modifiers: .Control}
    grid.sendEvent(ref plus)
    Swag.require(sheet.zoom == 200 and Math.abs(grid.cellRect({0, 0}, {0, 0}).width - width * 200 / 150) < 0.01)
    var minus = KeyEvent{kind: .Pressed, key: .OemMinus, modifiers: .Control}
    grid.sendEvent(ref minus)
    grid.sendEvent(ref minus)
    Swag.require(sheet.zoom == 150)
    var wheelOut = MouseEvent{kind: .Wheel, delta: Math.Point{0, -120}, modifiers: .Control}
    grid.sendEvent(ref wheelOut)
    Swag.require(sheet.zoom == 125)

    // The wheel without Ctrl still scrolls, and the selection survives a change of scale.
    grid.selectAddress({1, 0})
    window.sendCommandEvent(Xlsx.WorkbookCommands.Zoom, ["--percent=75"])
    Swag.require(sheet.zoom == 75 and grid.zoom == 0.75 and grid.selected == Xlsx.Address{1, 0})
    var reset = KeyEvent{kind: .Pressed, key: .D0, modifiers: .Control}
    grid.sendEvent(ref reset)
    Swag.require(sheet.zoom == 100 and grid.zoom == 1 and grid.selected == Xlsx.Address{1, 0})
    Swag.require(grid.cellRect({0, 0}, {0, 0}).height == 40)

    // The zoom of a sheet is the sheet's own: leaving and returning keeps it.
    window.sendCommandEvent(Xlsx.WorkbookCommands.Zoom, ["--percent=200"])
    panel.showSheet(0)
    Swag.require(panel.grid.zoom == 2)
}

// Calc saves a percentage zoom per sheet; its page and window fits depend on the window and stay at 100.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/frozen-panes.ods"))
    Swag.require(workbook.sheets[0].zoom == 130 and
                 workbook.sheets[1].zoom == 130 and
                 workbook.sheets[2].zoom == 130)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/frozen-panes.ods"), true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.zoom == 1.3)
}

// The headers, the data area and a chart's metrics scale with the sheet, and a zoomed chart keeps the zoom it paints with.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/chart-combos.xlsx"), true, 1000, 700)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.headerWidth() == 64 and grid.headerHeight() == 28)
    window.sendCommandEvent(Xlsx.WorkbookCommands.Zoom, ["--percent=150"])
    Swag.require(grid.headerWidth() == 96 and grid.headerHeight() == 42)
    Swag.require(grid.dataRect().x == 96 and grid.dataRect().y == 42)
    let a1 = grid.cellRect({0, 0}, {0, 0})
    Swag.require(a1.x == 96 and a1.y == 42 and grid.addressAt({a1.x + 2, a1.y + 2}).address == Xlsx.Address{0, 0})
    Swag.require(grid.addressAt({90, 50}).found == false)
    discard host.render(window)
    let sheet   = unwrap grid.sheet
    var painted = false
    for ref picture in sheet.pictures where not picture.chart.series.isEmpty() and picture.chart.zoom == 1.5
    {
        painted = true
    }

    Swag.require(painted)
}

#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Print the selected worksheet's saved area and titles, including rows beyond the grid's viewport.
#test
{
    let path = worksheetPrintTestPackage()
    defer discard catch File.delete(path)

    let deferred = expect Xlsx.Workbook.load(path, requested: 1)
    Swag.require(deferred.loads[0] == .Deferred and deferred.loads[1] == .Ready)
    let settings = ref deferred.sheets[1].printSettings
    Swag.require(settings.area.first == Xlsx.Address{2, 1} and settings.area.last == Xlsx.Address{83, 3})
    Swag.require(settings.firstTitle == 0 and settings.endTitle == 2)

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, path, false, width: 640, height: 480)
    defer host.shutdown()
    let panel = expect cast(*Xlsx.Panel, window.currentView)
    Swag.require(panel.sheet == 1)

    var source = expect Xlsx.PrintPages.capture(unwrap panel.grid)
    let pages: Gui.Print.IPageSource = ref source
    Swag.require(pages.pageCount() == 3 and source.rows.count == 82)
    Swag.require(source.columns.count == 2 and source.columns[0] == 1 and source.columns[1] == 3)
    Swag.require(source.titles.count == 1 and
                 source.titles[0].index == 0 and
                 source.titles[0].cells[0].text == "Team title")
    Swag.require(source.rows[0].index == 2 and
                 source.rows[0].cells.count == 1 and
                 source.rows[0].cells[0].text == "First body entry")
    Swag.require(source.rows[39].index == 41 and source.rows[39].cells[0].text == "Second page body")
    Swag.require(source.rows[81].index == 83 and source.rows[81].cells[0].text == "Last body entry")

    let size  = expect pages.pageSize(1)
    let first = expect pages.renderPage(0, 1, {0, 0, size.x, size.y})
    let next  = expect pages.renderPage(1, 1, {0, 0, size.x, size.y})
    let last  = expect pages.renderPage(2, 1, {0, 0, size.x, size.y})
    var ink   = false
    for y in 42 until 55
    {
        for x in 40 until 117
        {
            let pixel = first.pixelColor(x, y)
            ink = ink or pixel != Color.fromArgb(Argb.White)
            Swag.require(pixel == next.pixelColor(x, y) and pixel == last.pixelColor(x, y))
        }
    }

    Swag.require(ink)

    panel.showSheet(0)
    let other = expect Xlsx.PrintPages.capture(panel.grid)
    Swag.require(panel.sheet == 0 and
                 other.columns.count == 8 and
                 other.rows.count == 7 and
                 other.titles.isEmpty())
    Swag.require(other.rows[6].cells.count == 1 and other.rows[6].cells[0].text == "Other sheet")
}

// Sheet-local paper dimensions and asymmetric margins determine page edges and capacity.
#test
{
    let path = worksheetPrintLayoutTestPackage()
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, path, false, width: 640, height: 480)
    defer host.shutdown()
    let panel  = expect cast(*Xlsx.Panel, window.currentView)
    var source = expect Xlsx.PrintPages.capture(unwrap panel.grid)
    let pages: Gui.Print.IPageSource = ref source
    let size   = expect pages.pageSize(0)
    Swag.require(source.hasAuthoredPageSetup() and size == Math.Point{792, 612})
    Swag.require(pages.pageCount() == 4 and source.rows.count == 82 and source.titles.count == 1)
    Swag.require(source.bands[0].end == 25 and source.bands[3].first == 75)
    Swag.require(source.rows[81].cells[0].text == "Last body entry")

    let gray  = Color.fromRgb(196, 196, 196)
    let white = Color.fromArgb(Argb.White)
    for index in [0_u64, 3_u64]
    {
        let tile = expect pages.renderPage(index, 1, {34, 76, 8, 8})
        Swag.require(tile.pixelColor(2, 2) == gray)
        Swag.require(tile.pixelColor(1, 2) == white and tile.pixelColor(2, 1) == white)
    }

    panel.showSheet(0)
    var other = expect Xlsx.PrintPages.capture(panel.grid)
    let otherPages: Gui.Print.IPageSource = ref other
    Swag.require(not other.hasAuthoredPageSetup() and (expect otherPages.pageSize(0)) == Math.Point{520, 682})
}

// Individually finite margins can still consume the sheet. Fall back per axis and keep the range.
#test
{
    const Setup = """

        <pageMargins left='5' right='4' top='6' bottom='8' header='0.25' footer='0.25'/>
        <pageSetup paperSize='9' orientation='portrait'/>
        """
    let path = worksheetPrintTestPackage(Setup)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, path, false, width: 640, height: 480)
    defer host.shutdown()
    let panel  = expect cast(*Xlsx.Panel, window.currentView)
    var source = expect Xlsx.PrintPages.capture(unwrap panel.grid)
    let pages: Gui.Print.IPageSource = ref source
    let size   = expect pages.pageSize(0)
    Swag.require(Math.isEqualEpsilon(size.x, 595.276, 0.01) and Math.isEqualEpsilon(size.y, 841.89, 0.01))
    Swag.require(pages.pageCount() == 2 and source.titles.count == 1 and source.rows.count == 82)
    let tile = expect pages.renderPage(0, 1, {35, 59, 4, 4})
    Swag.require(tile.pixelColor(1, 1) == Color.fromRgb(196, 196, 196))
}

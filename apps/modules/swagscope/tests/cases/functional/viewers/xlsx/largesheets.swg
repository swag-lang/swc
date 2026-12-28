#global private

using Core, Gui, Gui.Testing, Viewers

// Builds a sheet whose part is large enough to show its first rows before the rest is read.
func largeSheet(rows: u64, attributes: string)->String
{
    var filler: String
    for _ in 256
    {
        filler += "x"
    }

    var sheet: StrConv.StringBuilder
    sheet.appendString("<worksheet><cols><col min=\"1\" max=\"1\" width=\"20\"/><col min=\"2\" max=\"2\" width=\"40\"/></cols><sheetData>")
    for i in rows
    {
        sheet.appendString(Format.toString("<row r=\"%\"%><c r=\"A%\" t=\"inlineStr\"><is><t>Row %</t></is></c><c r=\"B%\" t=\"inlineStr\"><is><t>%</t></is></c></row>", i + 1, attributes, i + 1, i + 1, i + 1, filler))
    }

    sheet.appendString("</sheetData><mergeCells><mergeCell ref=\"A3:B3\"/></mergeCells></worksheet>")
    return formattedWorkbookVariant("xl/worksheets/one.xml", "", sheet.moveToString(), replacePart: true)
}

// The first rows are published with the geometry of the whole sheet, then the load returns every row.
#test
{
    let path = largeSheet(16_000, " ht=\"24\"")
    defer discard catch File.delete(path)
    var first: Xlsx.Workbook
    var count = 0_u32
    let whole = expect Xlsx.Workbook.load(path,
                                          prioritizeActive: true,
                                          publish: func|ref first, ref count|(book)
                                          {
                                              first = #move deref book
                                              count += 1
                                          })
    let sheet = ref whole.sheets[whole.activeSheet]
    let early = ref first.sheets[first.activeSheet]
    Swag.require(count == 1 and
                 first.sheets.count == whole.sheets.count and
                 first.activeSheet == whole.activeSheet)
    Swag.require(sheet.rows.count == 16_000 and early.rows.count < 1000)
    Swag.require(early.rowCount == sheet.rowCount and early.rows[0].height == 32 and early.merges.count == 1)
    Swag.require(early.columns[0].width == sheet.columns[0].width and early.cellAt({1, 0})!.text == "Row 2")
}

// The whole sheet replaces its first rows without moving the reader or the selection.
#test
{
    // A JIT executor runs inline, so the held load requires the native test pass.
    if Swag.jit()
    {
        return
    }

    let path = largeSheet(16_000, " ht=\"24\"")
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref panel.load)

    var release: Sync.Event
    release.init(manual: true)
    defer release.signal()
    var first: Xlsx.Workbook
    discard expect Xlsx.Workbook.load(path, prioritizeActive: true, publish: func|ref first|(book) { first = #move deref book })
    panel.load.start(func|path = path.toString(), gate = ref release|()->Xlsx.Workbook fail
    {
        gate.wait()
        return try Xlsx.Workbook.load(path, prioritizeActive: true)
    },
                     panel)
    panel.showFirstRows(ref first)
    Swag.require(panel.firstRowsShown and panel.load.isPending() and panel.grid!.sheet!.rows.count < 1000)

    let early = unwrap panel.grid
    early.selectAddress({9000, 1})
    let top = early.rowAt(early.originY)
    Swag.require(top > 8900 and early.selectedText() == "")
    release.signal()
    completeViewerBackgroundLoad(ref host, ref panel.load)
    let grid = panel.grid
    Swag.require(not panel.firstRowsShown and grid.sheet!.rows.count == 16_000)
    Swag.require(grid.selected == Xlsx.Address{9000, 1} and grid.selectedText().count == 256)
    Swag.require(grid.rowAt(grid.originY) == top)
}

// Rows of wrapped text without a saved height open on an estimate, and take their exact height when
// they reach the screen.
#test
{
    var sheet: StrConv.StringBuilder
    sheet.appendString("<worksheet><cols><col min=\"1\" max=\"1\" width=\"10\" customWidth=\"1\"/></cols><sheetData>")
    for i in 3000
    {
        sheet.appendString(Format.toString("<row r=\"%\"><c r=\"A%\" s=\"1\" t=\"inlineStr\"><is><t>A sentence that wraps over several lines in a narrow column %</t></is></c></row>", i + 1, i + 1, i + 1))
    }

    sheet.appendString("</sheetData></worksheet>")
    let path = formattedWorkbookVariant("xl/styles/book.xml",
                                        "<cellXfs count=\"11\">",
                                        "<cellXfs count=\"13\"><xf/><xf applyAlignment=\"1\"><alignment wrapText=\"1\"/></xf>",
                                        otherPart: "xl/worksheets/one.xml",
                                        otherText: sheet.moveToString())
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.estimatedRows.count == 3000 and not grid.estimatedRows[0] and grid.estimatedRows[2999])

    grid.selectAddress({2999, 0})
    Swag.require(not grid.estimatedRows[2999] and grid.estimatedRows[1500])
    let exact  = grid.fitRowHeight(ref grid.sheet!.rows[2999])
    let height = grid.rowOffsets[3000] - grid.rowOffsets[2999]
    Swag.require(exact > 40 and Math.abs(height - cast(f64, exact)) < 0.01)
    Swag.require(Math.abs(grid.originY - grid.maxOrigin()) < 1)

    grid.selectAddress({1200, 0})
    let top  = grid.rowAt(grid.originY)
    let cell = grid.cellRect({1200, 0}, {1200, 0})
    Swag.require(top <= 1200 and not grid.estimatedRows[top] and not grid.estimatedRows[1200])
    Swag.require(cell.y >= 0 and cell.bottom() <= grid.clientRect().height + 1)
}

#global private

using Core, Gui, Gui.Testing, Viewers

// Authored dimensions, merges and hidden ranges are retained alongside formatted cached values.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/geometry.xlsx"))
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.rowCount == 12 and sheet.columns.count == 4 and sheet.merges.count == 2)
    Swag.require(sheet.columns[0].width == 196 and sheet.columns[1].width == 112 and sheet.columns[2].hidden)
    Swag.require(Math.abs(sheet.rows[0].height - 136.0 / 3) < 0.01 and sheet.rows[4].hidden)
    Swag.require(sheet.cellAt({0, 2})!.covered and sheet.cellAt({0, 0})!.merge == 0)
    Swag.require(sheet.cellAt({11, 3})!.text == "$1,327.80" and sheet.cellAt({11, 3})!.formula == "SUM(D3:D6)")
    Swag.require(not Utf8.contains(sheet.readingHtml(), "Private adjustment") and not Utf8.contains(sheet.readingHtml(), "Internal note"))
    Swag.require(Utf8.contains(sheet.readingHtml(true), "Private adjustment") and Utf8.contains(sheet.readingHtml(true), "Internal note"))
}

// The Normal font's digit advance converts stored character widths to pixels as Excel does.
#test
{
    struct Case {family: string; size: string; narrow: f32; wide: f32}
    let cases = [
        Case{"Calibri", "11", 70, 196},
        Case{"Calibri", "14", 90, 252},
        Case{"Arial", "10", 70, 196},
        Case{"Arial", "11", 80, 224},
        Case{"Liberation Sans", "11", 80, 224},
        Case{"Verdana", "10", 80, 224},
        Case{"Times New Roman", "12", 80, 224},
        Case{"Courier New", "10", 80, 224},
        Case{"Segoe UI", "9", 70, 196},
        Case{"Tahoma", "8", 60, 168}]
    for test in cases
    {
        let styles = Format.toString("<fonts count=\"1\"><font><sz val=\"%\"/><name val=\"%\"/></font></fonts><cellXfs count=\"11\">", test.size, test.family)
        let cols   = "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><cols><col min=\"1\" max=\"1\" width=\"10\" customWidth=\"1\"/><col min=\"2\" max=\"2\" width=\"28\" customWidth=\"1\"/></cols><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>x</t></is></c><c r=\"B1\" t=\"inlineStr\"><is><t>y</t></is></c></row></sheetData></worksheet>"
        let path   = formattedWorkbookVariant("xl/styles/book.xml", "<cellXfs count=\"11\">", styles, otherPart: "xl/worksheets/one.xml", otherText: cols)
        defer discard catch File.delete(path)
        let workbook = expect Xlsx.Workbook.load(path)
        let sheet    = ref workbook.sheets[0]
        Swag.require(sheet.columns[0].width == test.narrow and sheet.columns[1].width == test.wide)
    }
}

// Thousands of reversed merge declarations remain selectable, including an earlier vertical span.
#test
{
    var worksheet: StrConv.StringBuilder
    worksheet.appendString("<worksheet><sheetData><row r='1'><c r='E1' t='inlineStr'><is><t>Long span</t></is></c></row><row r='4096'><c r='A4096' t='inlineStr'><is><t>Final merge</t></is></c></row></sheetData><mergeCells>")
    worksheet.appendString("<mergeCell ref='E1:E5000'/>")
    for offset in 4096
    {
        let row = 4096 - offset
        worksheet.appendString(Format.toString("<mergeCell ref='A%:C%'/>", row, row))
    }

    worksheet.appendString("</mergeCells></worksheet>")
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", worksheet.moveToString(), replacePart: true)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.merges.count == 4097 and sheet.rowCount == 5000)

    grid.selectAddress({4095, 2})
    Swag.require(grid.selected.label() == "A4096" and grid.selectedText() == "Final merge")
    grid.selectAddress({4500, 4}, reveal: false)
    Swag.require(grid.selected.label() == "E1" and grid.selectedText() == "Long span")
    Swag.require(grid.mergedRange({4095, 3}).first == Xlsx.Address{4095, 3})

    var visits = 0_u32
    for merge in sheet.intersectingMerges({{4094, 0}, {4095, 4}})
    {
        visits += 1
        if merge.first.column == 4
        {
            continue
        }

        Swag.require(merge.first.row >= 4094 and merge.last.row <= 4095)
    }

    Swag.require(visits == 3)
}

// Overlap is still invalid even when the spanning merge is declared last.
#test
{
    var sheet: Xlsx.Sheet
    var error: Swag.Error
    let source = "<worksheet><mergeCells><mergeCell ref='B2000:C2000'/><mergeCell ref='A1:B3000'/></mergeCells></worksheet>"
    catch sheet.readGeometry(source, 7) into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    var bounded: Xlsx.Sheet
    catch bounded.readGeometry("<worksheet><mergeCells><mergeCell ref='A1:B1'/></mergeCells></worksheet>", 7, modelBudget: 1) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// Column width in an XLSX already includes padding and uses the workbook's Normal font.
#test
{
    var theme = Package.OfficeTheme.defaults()
    theme.minorFont = "Swag Test Unavailable Font"
    let styles = expect Xlsx.CellStyles.parse("<styleSheet><fonts><font><sz val='11'/></font><font><name val='Unused'/><sz val='8'/><scheme val='minor'/></font></fonts><cellStyleXfs><xf fontId='0'/><xf fontId='1'/></cellStyleXfs><cellStyles><cellStyle name='Normal' xfId='1' builtinId='0'/></cellStyles></styleSheet>", ref theme)
    Swag.require(styles.normalFont.size == 8)

    let digit = Xlsx.maximumDigitWidth(ref styles.normalFont)
    Swag.require(digit == 6)
    var sheet: Xlsx.Sheet
    sheet.frozenColumns = 2
    expect sheet.readGeometry("<worksheet><sheetFormatPr defaultColWidth='8.83203125'/><cols><col min='1' max='1' width='116.83203125'/><col min='2' max='2' width='0.5'/></cols></worksheet>", digit)
    Swag.require(sheet.columns[0].width == 701 and sheet.columns[1].width == 3 and sheet.columns[2].width == 53)
}

// Native cell selection, copy and keyboard navigation skip hidden rows and columns.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/geometry.xlsx"), false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    grid.selectAddress({2, 1})
    Swag.require(grid.selected.label() == "B3" and grid.selectedText() == "$1,100.00")

    // The copied cell replaces what the clipboard held, a picture copied before included.
    var picture = Pixel.Image.create(2, 2, .BGRA8)
    picture.clear()
    Clipboard.addImage(picture)
    var copy = KeyEvent{kind: .Pressed, key: .C, modifiers: .Control}
    grid.sendEvent(ref copy)
    Swag.require(Clipboard.getString() == "$1,100.00" and not Clipboard.hasImage())
    var right = KeyEvent{kind: .Pressed, key: .Right}
    grid.sendEvent(ref right)
    Swag.require(grid.selected.label() == "D3")
    var down = KeyEvent{kind: .Pressed, key: .Down}
    grid.sendEvent(ref down)
    grid.sendEvent(ref down)
    Swag.require(grid.selected.label() == "D6")
    grid.selectAddress({7, 2})
    Swag.require(grid.selected.label() == "A7" and grid.selectedText() == "Bring receipts to the next meeting.")
    let merged = grid.cellRect({6, 0}, {7, 3})
    Swag.require(merged.width == 434 and merged.height == 40)
}

// Formula source, a missing cache, and a cached value can vary independently.
#test
{
    let source = """
                 <worksheet><sheetData>
                   <row r='1'>
                     <c r='A1'><v>2</v></c>
                     <c r='B1'><f>A1+1</f><v>3</v></c>
                     <c r='C1'><f>B1+1</f></c>
                     <c r='D1'><f t='shared' si='4'/><v>5</v></c>
                     <c r='E1' t='str'><f>IF(A1,"","abc")</f><v/></c>
                   </row>
                 </sheetData></worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid

    grid.selectAddress({0, 0})
    Swag.require(not grid.selectedFormulaCell())
    grid.selectAddress({0, 1})
    Swag.require(grid.selectedFormulaCell()!.formulaCache == .Saved and grid.selectedFormulaCell()!.formula == "A1+1")
    Swag.require(grid.selectedText() == "3")
    grid.selectAddress({0, 2})
    Swag.require(grid.selectedFormulaCell()!.formulaCache == .Missing and grid.selectedText() == "=B1+1")
    grid.selectAddress({0, 3})
    Swag.require(grid.selectedFormulaCell()!.formulaCache == .Saved and not grid.selectedFormulaCell()!.formula.count)
    Swag.require(grid.selectedText() == "5")
    grid.selectAddress({0, 4})
    Swag.require(grid.selectedFormulaCell()!.formulaCache == .Saved and not grid.selectedText().count)
}

// A rectangular selection retains its anchor and copies the visible grid in row order.
#test
{
    let source = """
                 <worksheet><cols><col min='2' max='2' hidden='1'/></cols><sheetData>
                   <row r='1'><c r='A1' t='inlineStr'><is><t>First</t></is></c><c r='B1'><v>2</v></c><c r='C1'><v>3</v></c></row>
                   <row r='2'><c r='A2' t='inlineStr'><is><t>With &quot;quote&quot;</t></is></c><c r='B2'><v>5</v></c></row>
                 </sheetData></worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid

    grid.selectAddress({0, 0})
    var right = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Shift}
    var down  = KeyEvent{kind: .Pressed, key: .Down, modifiers: .Shift}
    grid.sendEvent(ref right)
    grid.sendEvent(ref down)
    Swag.require(grid.selected.label() == "C2" and grid.hasRectangle())
    Swag.require(grid.selectedText() == "First\t3\n\"With \"\"quote\"\"\"\t")

    var up = KeyEvent{kind: .Pressed, key: .Up, modifiers: .Shift}
    grid.sendEvent(ref up)
    Swag.require(grid.selectedText() == "First\t3")

    grid.selectAddress({0, 0})
    Swag.require(not grid.hasRectangle() and grid.selectedText() == "First")
}

// A qualified lens address opens the named sheet and selects the requested cell.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/geometry.xlsx"), false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    panel.showSheet(0)

    let local = expect panel.cellDestination("$b$3")
    Swag.require(local.sheet == 0 and local.address.label() == "B3" and not local.qualified)
    let destination = expect panel.cellDestination("'dates & TIME'!$b$2")
    Swag.require(destination.sheet == 1 and destination.address.label() == "B2" and destination.qualified)
    Swag.require((expect Xlsx.decodeWorksheetName("'O''Brien!'")) == "O'Brien!")
    for invalid in ["'Dates & time!B2", "'Dates & time'!B2:C3", "Missing!B2", "B2$", "$$B2"]
    {
        var error: Swag.Error
        discard catch panel.cellDestination(invalid) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    host.keyPress(.G, .Control)
    Swag.require(window.lens.isOpen())
    window.lens.setQuery(":'Dates & time'!$B$2")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.count == 1)
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries.count == 1)
    host.keyPress(.Return)
    host.finishAnimations()
    Swag.require(not window.lens.isOpen())
    let grid = unwrap panel.grid
    Swag.require(grid.sheet!.name == "Dates & time" and grid.selected.label() == "B2")
}

// Named references keep worksheet scope, select the entire visible rectangle, and reject expressions.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/geometry.xlsx"), false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    panel.showSheet(0)
    panel.workbook.definedNames = Xlsx.readDefinedNames(#raw """
        <workbook><definedNames>
            <definedName name="amount" localSheetId="0">'Reading room budget'!$B$3</definedName>
            <definedName name="amount">'Dates &amp; time'!$B$2</definedName>
            <definedName name="block">='Reading room budget'!$B$3:$D$4</definedName>
            <definedName name="constant">1</definedName>
            <definedName name="relative">'Reading room budget'!B3</definedName>
            <definedName name="far">'Reading room budget'!$Z$99</definedName>
            <definedName name="noncontiguous">'Reading room budget'!$B$3,$D$4</definedName>
            <definedName name="hiddenRecord">'Reading room budget'!$B$5</definedName>
        </definedNames></workbook>""")

    let local = expect panel.definedCellDestination("AMOUNT")
    Swag.require(local.sheet == 0 and local.first.label() == "B3" and local.name == "amount")
    let workbookName = expect panel.definedCellDestination("'DATES & time'!amount")
    Swag.require(workbookName.sheet == 1 and workbookName.first.label() == "B2")
    for name in ["constant", "relative", "far", "noncontiguous", "hiddenRecord", "unknown"]
    {
        var error: Swag.Error
        discard catch panel.definedCellDestination(name) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    host.keyPress(.G, .Control)
    window.lens.setQuery(":block")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.count == 1)
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries.count == 1)
    host.keyPress(.Return)
    host.finishAnimations()
    let grid = unwrap panel.grid
    Swag.require(grid.hasRectangle() and
                 grid.selection.first.label() == "B3" and
                 grid.selection.last.label() == "D4")
}

// The primary saved view restores both its scroll origin and its active rectangle.
#test
{
    let source = """
        <worksheet>
          <sheetViews>
            <sheetView workbookViewId="1" topLeftCell="A2"><selection activeCell="A2" sqref="A2"/></sheetView>
            <sheetView workbookViewId="0" topLeftCell="C30">
              <selection activeCell="F34" sqref="D1 E33:G36"/>
            </sheetView>
          </sheetViews>
          <cols><col min="1" max="20" width="12"/></cols>
          <sheetData>
            <row r="34"><c r="F34" t="inlineStr"><is><t>Saved selection</t></is></c></row>
            <row r="120"><c r="T120"><v>1</v></c></row>
          </sheetData>
        </worksheet>
        """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false, 620, 420)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.selected.label() == "F34" and grid.selectionLabel() == "E33:G36")
    Swag.require(grid.originX == grid.columnOffsets[2] and grid.originY == grid.rowOffsets[29])
    Swag.require(not grid.keepSelectionVisible and Utf8.contains(grid.selectedText(), "Saved selection"))
}

// A frozen view takes its selection from the saved active pane and its origin from the scrolling pane.
#test
{
    let source = """
        <worksheet>
          <sheetViews><sheetView workbookViewId="0">
            <pane xSplit="2.0" ySplit="2.0" topLeftCell="F12" activePane="topLeft" state="frozen"/>
            <selection pane="bottomRight" activeCell="F14" sqref="F14"/>
            <selection pane="topLeft" activeCell="B1" sqref="B1"/>
          </sheetView></sheetViews>
          <cols><col min="1" max="20" width="12"/></cols>
          <sheetData>
            <row r="1"><c r="B1" t="inlineStr"><is><t>Frozen selection</t></is></c></row>
            <row r="120"><c r="T120"><v>1</v></c></row>
          </sheetData>
        </worksheet>
        """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, 620, 420)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.sheet!.frozenRows == 2 and grid.sheet.frozenColumns == 2)
    Swag.require(grid.selected.label() == "B1" and grid.selectedText() == "Frozen selection")
    Swag.require(grid.originX == grid.columnOffsets[5] and grid.originY == grid.rowOffsets[11])
}

// Frozen authored header rows stay at the top while the worksheet body scrolls below them.
#test
{
    var worksheet = String.from("<worksheet><sheetViews><sheetView workbookViewId='0'><pane xSplit='1' ySplit='2' topLeftCell='B3' activePane='bottomRight' state='frozen'/></sheetView></sheetViews><sheetData><row r='1'><c r='A1' t='inlineStr'><is><t>Fiscal year</t></is></c><c r='T1' t='inlineStr'><is><t>Far cell</t></is></c></row>")
    for row in 2 until 121
    {
        worksheet += Format.toString("<row r='%'/>", row)
    }

    worksheet += "</sheetData></worksheet>"
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", worksheet, replacePart: true)
    defer discard catch File.delete(path)
    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.sheets[0].frozenRows == 2 and workbook.sheets[0].frozenColumns == 1)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, path, false)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let frozenY = grid.cellRect({0, 0}, {0, 0}).y
    let frozenX = grid.cellRect({0, 0}, {0, 0}).x
    Swag.require(grid.originY == grid.rowOffsets[2] and
                 grid.originX == grid.columnOffsets[1] and
                 frozenY == 28 and
                 frozenX == 64)
    grid.originX = grid.columnOffsets[2]
    grid.syncScroll()
    Swag.require(grid.originX > grid.frozenWidth() and
                 grid.cellRect({0, 0}, {0, 0}).x == frozenX and
                 grid.cellRect({0, 2}, {0, 2}).x == 64 + grid.frozenWidth(),
                 Format.toString("A1 %, C1 %, origin %, freeze %", grid.cellRect({0, 0}, {0, 0}).x, grid.cellRect({0, 2}, {0, 2}).x, grid.originX, grid.frozenWidth()))
    grid.originY = grid.rowOffsets[5]
    grid.syncScroll()
    Swag.require(grid.originY > grid.rowOffsets[2] and grid.cellRect({0, 0}, {0, 0}).y == frozenY)
    Swag.require(grid.cellRect({2, 0}, {2, 0}).y == 28 + cast(f32, grid.rowOffsets[2] - grid.originY + grid.rowOffsets[2]))
    let hit = grid.addressAt({70, 35})
    Swag.require(hit.found and hit.address.row == 0 and hit.address.column == 0)

    grid.selectAddress({119, 1})
    let last = grid.cellRect({119, 1}, {119, 1})
    Swag.require(last.bottom() <= grid.clientRect().height)
    Swag.require(last.y >= 28 + cast(f32, grid.frozenOffset()))
}

// A reader can reveal hidden ranges and change reading mode without switching sheets.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/geometry.xlsx"), true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    panel.grid!.selectAddress({3, 3})
    panel.setHiddenRanges(true)
    Swag.require(panel.sheet == 0 and panel.grid.columnOffsets[3] > panel.grid.columnOffsets[2])
    Swag.require(panel.grid.selected.label() == "D4")
    panel.setTextMode(true)
    Swag.require(panel.grid == null and panel.view != null and panel.view.documentStyle.followTheme)
    panel.setTextMode(false)
    Swag.require(panel.grid != null and
                 panel.view == null and
                 panel.sheet == 0 and
                 panel.grid.selected.label() == "D4")
    panel.setHiddenRanges(false)
    Swag.require(panel.grid.columnOffsets[3] == panel.grid.columnOffsets[2])
}

// Malformed or out-of-order coordinates and overlapping merges cannot silently shift data.
#test
{
    for body in ["<row r='2'><c r='A1'/></row>", "<row r='2'/><row r='1'/>", "<row r='1'><c r='B1'/><c r='A1'/></row>", "<row r='1'><c r='A1x'/></row>"]
    {
        let source = Format.toString("<worksheet><sheetData>%</sheetData></worksheet>", body)
        let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
        defer discard catch File.delete(path)
        var error: Swag.Error
        discard catch Xlsx.Workbook.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    let source = "<worksheet><sheetData/><mergeCells><mergeCell ref='A1:C2'/><mergeCell ref='B2:D3'/></mergeCells></worksheet>"
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    var error: Swag.Error
    discard catch Xlsx.Workbook.load(path) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A cell is painted as written: an angle bracket in its text gains no invisible companion.
#test
{
    let source = "<worksheet><sheetData><row r='1'><c r='A1' t='inlineStr'><is><t>a&lt;b</t></is></c></row></sheetData></worksheet>"
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    discard host.render(window)
    Swag.require(grid.scratch.text == "a<b", grid.scratch.text)
}

// The tooltip names the hovered cell, the anchor's text over a merged range, and nothing over the
// headers. It is rebuilt when the pointer enters another cell, not on each move inside one.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/geometry.xlsx"), false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let price  = grid.localToSurface(grid.cellRect({2, 1}, {2, 1}).center())
    host.moveMouse(price)
    Swag.require(grid.toolTip == "$1,100.00", grid.toolTip)

    grid.toolTip = "unchanged"
    host.moveMouse(price + Math.Point{1, 1})
    Swag.require(grid.toolTip == "unchanged", grid.toolTip)

    host.moveMouse(grid.localToSurface(grid.cellRect({7, 2}, {7, 2}).center()))
    Swag.require(grid.toolTip == "Bring receipts to the next meeting.", grid.toolTip)
    host.moveMouse(grid.localToSurface(Math.Point{4, 4}))
    Swag.require(grid.toolTip.isEmpty(), grid.toolTip)
}

// A frozen title can spill across matching empty cells without crossing the pane or overwriting data.
#test
{
    let source = "<worksheet><sheetViews><sheetView workbookViewId='0'><pane xSplit='4' ySplit='1' topLeftCell='E2' state='frozen'/></sheetView></sheetViews><cols><col min='1' max='6' width='8' customWidth='1'/></cols><sheetData><row r='1'><c r='A1' t='inlineStr'><is><t>West</t></is></c><c r='B1'/><c r='C1' s='0' t='inlineStr'><is><t>A long centered\n\tworksheet title</t></is></c><c r='D1'/><c r='E1'/><c r='F1' t='inlineStr'><is><t>East</t></is></c></row></sheetData></worksheet>"
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid

    var centered = grid.styles.look(0)
    centered.fill                 = 0xFFC9FEFF
    centered.alignment.horizontal = .Center
    centered.alignment.wrap       = false
    grid.styles.styles[0]         = centered

    let cells = grid.sheet!.rows[0].cells.toSlice()
    let clip  = grid.textOverflow(cells, 2, 0)
    let pane  = grid.cellRect({0, 1}, {0, 3})
    Swag.require(clip.x == pane.x and clip.width == pane.width)

    let frame = host.render(window)
    for column in [1_u32, 3_u32]
    {
        let rect  = grid.cellRect({0, column}, {0, column})
        let point = grid.localToSurface(Math.Point{rect.x, rect.y})
        let left  = cast(s32, point.x) + 2
        let top   = cast(s32, point.y) + 2
        var ink   = 0_u32
        for y in top until top + cast(s32, rect.height) - 4
        {
            for x in left until left + cast(s32, rect.width) - 4
            {
                let color = frame.pixelColor(x, y)
                if color.r < 80 and color.g < 80 and color.b < 80
                {
                    ink += 1
                }
            }
        }

        Swag.require(ink > 0, Format.toString("Title spill into column %", column))
    }
}

// Solid fills cover worksheet rules in all panes, with authored borders still painted above them.
#test
{
    var worksheet = String.from("<worksheet><sheetViews><sheetView workbookViewId='0'><pane xSplit='2' ySplit='2' topLeftCell='C3' state='frozen'/></sheetView></sheetViews><cols><col min='1' max='7' width='8' customWidth='1'/></cols><sheetData>")
    for row in 1 until 21
    {
        worksheet += Format.toString("<row r='%'><c r='A%' s='0'/><c r='B%' s='1'/><c r='D%' s='0'/><c r='E%' s='0'/></row>", row, row, row, row, row)
    }

    worksheet += "</sheetData></worksheet>"
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", worksheet, replacePart: true)
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid

    let cyan   = Pixel.Color.fromArgb(0xFFCCFFFF)
    let red    = Pixel.Color.fromArgb(0xFFCC0000)
    var filled = grid.styles.look(0)
    filled.fill = cyan.argb
    grid.styles.styles[0] = filled
    filled.edges[1].color = red.argb
    filled.edges[1].width = 2
    grid.styles.styles[1] = filled
    grid.selectAddress({5, 6}, reveal: false)

    let frame = host.render(window)

    func colorAt(frame: *const Pixel.Image, grid: *Xlsx.Grid, point: Math.Point)->Pixel.Color
    {
        let surface = grid.localToSurface(point)
        return frame.pixelColor(cast(s32, surface.x), cast(s32, surface.y))
    }

    for row in [0_u32, 3_u32]
    {
        for column in [0_u32, 3_u32]
        {
            let rect = grid.cellRect({row, column}, {row, column})
            Swag.require(colorAt(ref frame, grid, {rect.right(), rect.vertCenter()}) == cyan)
            Swag.require(colorAt(ref frame, grid, {rect.horzCenter(), rect.bottom()}) == cyan)
        }

        let border = grid.cellRect({row, 1}, {row, 1})
        let blank  = grid.cellRect({row, 2}, {row, 2})
        Swag.require(colorAt(ref frame, grid, {border.right(), border.vertCenter()}) == red)
        let paper = colorAt(ref frame, grid, blank.center())
        let edge  = Math.Point{blank.horzCenter(), blank.bottom()}
        let prior = Math.Point{edge.x, edge.y - 1}
        Swag.require(colorAt(ref frame, grid, edge) != paper or colorAt(ref frame, grid, prior) != paper)
    }
}

// Rows without a stored height fit their wrapped or enlarged text; stored, hidden and merged geometry is kept.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/row-fitting.xlsx"))
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.frozenRows == 2 and sheet.frozenColumns == 1)
    Swag.require(sheet.columns[3].hidden and sheet.columns[0].width == 84 and sheet.columns[1].width == 140)
    Swag.require(sheet.merges.count == 3 and sheet.rows[2].hidden)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/row-fitting.xlsx"), false, 900, 600)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let height = func|grid|(row: u64)->f64 => grid.rowOffsets[row + 1] - grid.rowOffsets[row]
    Swag.require(height(0) == 40 and height(1) == 20 and height(2) == 0 and height(4) == 80 and height(10) == 12)
    Swag.require(height(5) == 80 and height(11) == 35 and height(7) == 20)
}

// Columns scrolled under the frozen band never show through it: the band paints the same pixels
// wherever the sheet is scrolled.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/frozen-panes.ods"), true, 900, 600)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.frozenColumns == 2 and sheet.frozenRows == 3 and grid.originX > grid.frozenWidth())

    let scrolled = host.render(window)
    let band     = grid.localToSurface(Math.Point{0, 0})
    let width    = cast(s32, grid.frozenWidth() + grid.headerWidth()) - 2
    let height   = cast(s32, grid.clientRect().height)

    grid.originX = grid.frozenWidth()
    grid.invalidate()
    let origin = host.render(window)
    Swag.require(grid.originX == grid.frozenWidth())
    var same = true
    for y in 0 until height
    {
        for x in 0 until width
        {
            let px = cast(s32, band.x) + x
            let py = cast(s32, band.y) + y
            same = same and scrolled.pixelColor(px, py) == origin.pixelColor(px, py)
        }
    }

    Swag.require(same)
}

// A free split scrolls each pane on its own origin: the pane under the pointer takes the wheel, and
// the pane that was last pressed, or Calc's saved active pane, takes the keys.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ods/frozen-panes.ods"), true, 900, 600)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    panel.showSheet(2)
    let grid = unwrap panel.grid
    Swag.require(grid.hasFreeSplit() and grid.splitX() == 300 and grid.splitY() == 200)
    Swag.require(grid.leftOriginX == 0 and grid.topOriginY == 0)
    Swag.require(grid.originX == grid.columnOffsets[2] and grid.originY == grid.rowOffsets[8])
    Swag.require(not grid.activeRight and not grid.activeBottom)

    // Each pane maps a point to the cell its own origin shows.
    let left   = grid.headerWidth() + 10
    let right  = grid.headerWidth() + grid.splitX() + 10
    let top    = grid.headerHeight() + 10
    let bottom = grid.headerHeight() + grid.splitY() + 10
    Swag.require(grid.addressAt({left, top}).address == Xlsx.Address{0, 0})
    Swag.require(grid.addressAt({right, top}).address == Xlsx.Address{0, 2})
    Swag.require(grid.addressAt({left, bottom}).address == Xlsx.Address{8, 0})
    Swag.require(grid.addressAt({right, bottom}).address == Xlsx.Address{8, 2})

    // The wheel moves the pane under the pointer on its axis and leaves the others alone.
    var down = MouseEvent{kind: .Wheel, delta: Math.Point{0, -120}, surfacePos: grid.localToSurface(Math.Point{right, top})}
    grid.sendEvent(ref down)
    Swag.require(grid.topOriginY == 60 and grid.leftOriginX == 0)
    Swag.require(grid.originX == grid.columnOffsets[2] and grid.originY == grid.rowOffsets[8])
    down.surfacePos = grid.localToSurface(Math.Point{left, bottom})
    grid.sendEvent(ref down)
    Swag.require(grid.topOriginY == 60 and grid.originY == grid.rowOffsets[8] + 60)
    var across = MouseEvent{kind: .Wheel, delta: Math.Point{0, -120}, modifiers: .Shift, surfacePos: grid.localToSurface(Math.Point{left, bottom})}
    grid.sendEvent(ref across)
    Swag.require(grid.leftOriginX == 64 and grid.originX == grid.columnOffsets[2])
    Swag.require(grid.addressAt({right, top}).address.row == grid.rowAt(60 + 10))

    // A cell selected from the keyboard scrolls the active pane, and a press changes the active pane.
    let rowOrigin = grid.originY
    grid.selectAddress({30, 0})
    Swag.require(grid.originY == rowOrigin and grid.topOriginY > 60)
    var press = MouseEvent{kind: .Pressed, button: .Left, surfacePos: grid.localToSurface(Math.Point{right, bottom})}
    grid.sendEvent(ref press)
    Swag.require(grid.activeRight and grid.activeBottom)
    grid.selectAddress({38, 0})
    Swag.require(grid.originY > rowOrigin)
}

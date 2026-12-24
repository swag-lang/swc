#global private

using Core, Gui, Viewers

// A subtotal inherits its resolved face and size, then applies its own weight.
#test
{
    let styles = """<styles><style:style style:family="table-cell" style:name="Amount"><style:text-properties fo:font-family="Example Serif" fo:font-size="10pt"/></style:style><style:style style:family="table-cell" style:name="Subtotal" style:parent-style-name="Amount"><style:text-properties fo:font-weight="bold"/></style:style></styles>"""
    let body   = """<table:table table:name="Revenue"><table:table-row><table:table-cell table:style-name="Subtotal" office:value-type="float" office:value="1757613000"><text:p>1,757,613,000</text:p></table:table-cell></table:table-row></table:table>"""
    let path   = odsTestPackage(body, styles)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let cell     = unwrap workbook.sheets[0].cellAt({0, 0})
    let font     = workbook.styles.look(cell.style).font
    Swag.require(not font.mono and font.size == 10 and font.bold and cell.text == "1,757,613,000")
}

// Saved Calc cursors are local to their sheet and use the bottom-left origin when unsplit.
#test
{
    let body     = """
        <table:table table:name="Revenue &amp; expenses"><table:table-row table:number-rows-repeated="8"><table:table-cell table:number-columns-repeated="4"><text:p>Saved data</text:p></table:table-cell></table:table-row></table:table>
        <table:table table:name="Split"><table:table-row table:number-rows-repeated="8"><table:table-cell><text:p>Visible</text:p></table:table-cell></table:table-row></table:table>
        <table:table table:name="Invalid"/>
        """
    let settings = """
        <settings><config-item-map-indexed name="Views"><config-item-map-entry><config-item-map-named name="Tables">
            <config-item-map-entry name="Revenue &amp; expenses"><config-item name="PositionTop">7</config-item><config-item name="PositionLeft">1</config-item><config-item name="PositionBottom">2</config-item><config-item name="CursorPositionX">2</config-item><config-item name="CursorPositionY">4</config-item></config-item-map-entry>
            <config-item-map-entry name="Split"><config-item name="VerticalSplitMode">2</config-item><config-item name="PositionBottom">3</config-item><config-item name="CursorPositionX">0</config-item><config-item name="CursorPositionY">6</config-item></config-item-map-entry>
            <config-item-map-entry name="Invalid"><config-item name="CursorPositionX">3</config-item><config-item name="CursorPositionY">-1</config-item><config-item name="PositionLeft">99</config-item><config-item name="PositionBottom">99999999</config-item></config-item-map-entry>
        </config-item-map-named><config-item name="ActiveTable">Split</config-item><config-item name="ShowGrid">false</config-item></config-item-map-entry></config-item-map-indexed></settings>
        """
    let path     = odsTestPackage(body, settings: settings)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    Swag.require(workbook.activeSheet == 1 and not workbook.sheets[0].showGridLines)
    let revenue = workbook.sheets[0].savedView
    Swag.require(revenue.topLeft == Xlsx.Address{2, 1} and revenue.selection.active == Xlsx.Address{4, 2})
    let split = workbook.sheets[1].savedView
    Swag.require(split.topLeft == Xlsx.UnsetWorksheetAddress and split.selection.active == Xlsx.Address{6, 0})
    let invalid = workbook.sheets[2].savedView
    Swag.require(invalid.topLeft == Xlsx.UnsetWorksheetAddress and invalid.selection.active == Xlsx.UnsetWorksheetAddress)
}

// Calc's number styles survive without cached display text; raw values remain readable and omissions explicit.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/number-formats.ods"))
    Swag.require(workbook.sheets.count == 2 and workbook.cells > 40)
    Swag.require(workbook.omittedFormats == 0)

    let sheet = ref workbook.sheets[0]
    Swag.require(sheet.name == "Season summary" and sheet.rowCount == 7)
    let title = unwrap sheet.cellAt({0, 0})
    Swag.require(Utf8.contains(title.text, "North Basin Monitoring"))
    let titleStyle = workbook.styles.look(title.style)
    Swag.require(titleStyle.font.bold and titleStyle.fill == 0xFF216A56)

    // Currency, percentage, date and elapsed-time cells have no cached text, so the number styles supply it as Calc does.
    Swag.require((unwrap sheet.cellAt({2, 1})).text == "18 May 2026")
    Swag.require((unwrap sheet.cellAt({2, 2})).text == "12")
    Swag.require((unwrap sheet.cellAt({2, 3})).text == "38.25")
    Swag.require((unwrap sheet.cellAt({2, 4})).text == "12.5%")
    Swag.require((unwrap sheet.cellAt({2, 5})).text == "€1,250.50")
    Swag.require((unwrap sheet.cellAt({2, 6})).text == "2:45")
    Swag.require((unwrap sheet.cellAt({3, 5})).text == "(€45.50)")
    Swag.require((unwrap sheet.cellAt({6, 4})).text == "(22.5%)")
    Swag.require((unwrap sheet.cellAt({4, 5})).text == "-")
}

// Saved formatted paragraphs win over raw numbers; missing cached formulas stay explicit.
#test
{
    let path = odsTestPackage("""<table:table table:name="Everyday values"><table:table-row><table:table-cell office:value-type="currency" office:value="1234.5"><text:p>€1,234.50</text:p></table:table-cell><table:table-cell office:value-type="date" office:date-value="2026-11-15"/><table:table-cell office:value-type="boolean" office:boolean-value="true"/><table:table-cell table:formula="of:=SUM([.A1:.B1])"/><table:table-cell office:value-type="string" office:string-value="Attribute text"/><table:table-cell><text:p>Two<text:s text:c="2"/>spaces<text:line-break/>next<text:tab/>part</text:p><text:p>Last</text:p></table:table-cell></table:table-row></table:table>""")
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.cells == 6)
    Swag.require((unwrap sheet.cellAt({0, 0})).text == "€1,234.50")
    Swag.require((unwrap sheet.cellAt({0, 1})).text == "2026-11-15")
    Swag.require((unwrap sheet.cellAt({0, 2})).text == Xlsx.texts().ui_True)
    Swag.require((unwrap sheet.cellAt({0, 3})).text == "of:=SUM([.A1:.B1])")
    Swag.require((unwrap sheet.cellAt({0, 4})).text == "Attribute text")
    Swag.require((unwrap sheet.cellAt({0, 5})).text == "Two  spaces\nnext\tpart\nLast")
}

// A repeated cell resolves each column's default style; row defaults and direct styles take precedence.
#test
{
    let styles = """<styles><style name="Green" family="table-cell"><table-cell-properties background-color="#216a56"/></style><style name="Blue" family="table-cell"><table-cell-properties background-color="#234567"/></style></styles>"""
    let path   = odsTestPackage("""<table:table table:name="Defaults"><table:table-column table:default-cell-style-name="Green"/><table:table-column table:default-cell-style-name="Blue"/><table:table-row table:number-rows-repeated="2"><table:table-cell table:number-columns-repeated="2"><text:p>Repeated</text:p></table:table-cell></table:table-row><table:table-row table:default-cell-style-name="Green"><table:table-cell table:number-columns-repeated="2"><text:p>Row</text:p></table:table-cell></table:table-row><table:table-row table:default-cell-style-name="Green"><table:table-cell table:style-name="Blue"><text:p>Direct</text:p></table:table-cell></table:table-row></table:table>""", styles)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.cells == 7 and sheet.rowCount == 4)
    Swag.require(workbook.styles.look((unwrap sheet.cellAt({0, 0})).style).fill == 0xFF216A56)
    Swag.require(workbook.styles.look((unwrap sheet.cellAt({1, 1})).style).fill == 0xFF234567)
    Swag.require(workbook.styles.look((unwrap sheet.cellAt({2, 1})).style).fill == 0xFF216A56)
    Swag.require(workbook.styles.look((unwrap sheet.cellAt({3, 0})).style).fill == 0xFF234567)
}

// A saved active sheet and hidden sheets use the usual explicit reveal and navigation.
#test
{
    let styles   = "<styles><style name='Hidden' family='table'><table-properties display='false'/></style></styles>"
    let settings = "<settings><config-item name='ActiveTable'>Notes</config-item></settings>"
    let path     = odsTestPackage("<table:table table:name='Budget'/><table:table table:name='Private' table:style-name='Hidden'/><table:table table:name='Notes'><table:table-row><table:table-cell><text:p>Welcome back</text:p></table:table-cell></table:table-row></table:table>", styles, settings)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    Swag.require(workbook.activeSheet == 2 and workbook.hiddenSheets == 1)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    Swag.require(panel.sheet == 2 and panel.visible.count == 2)
    panel.setShowHidden(true)
    Swag.require(panel.visible.count == 3)
    panel.showSheet(1)
    Swag.require(panel.sheet == 1)
}

// Huge empty repeated tails stay sparse, while a later populated row retains its real address.
#test
{
    let path = odsTestPackage("""<table:table table:name="Sparse"><table:table-column table:number-columns-repeated="16384"/><table:table-row table:number-rows-repeated="999999"><table:table-cell table:number-columns-repeated="16384"/></table:table-row><table:table-row><table:table-cell><text:p>At a million</text:p></table:table-cell><table:table-cell table:number-columns-repeated="16383"/></table:table-row><table:table-row table:number-rows-repeated="48576"><table:table-cell table:number-columns-repeated="16384"/></table:table-row></table:table>""")
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.rows.count == 1 and sheet.cells == 1 and sheet.rowCount == 1_000_000)
    Swag.require((unwrap sheet.cellAt({999999, 0})).text == "At a million")
}

// Comments are kept as notes and do not leak into saved cell text.
#test
{
    let path = odsTestPackage("""<table:table table:name="Quiet"><table:table-row><table:table-cell><text:p>Before<office:annotation><text:p>Private annotation</text:p></office:annotation>After</text:p></table:table-cell></table:table-row></table:table>""")
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    Swag.require((unwrap workbook.sheets[0].cellAt({0, 0})).text == "BeforeAfter")
    Swag.require(workbook.sheets[0].notes.count == 1 and workbook.sheets[0].notes[0].text == "Private annotation")
}

// Broken structures, overlapping merges and encrypted packages fail instead of shifting cell addresses.
#test
{
    for body in ["<table:table table:name='Broken'><table:table-row>", "<table:table table:name='Overlap'><table:table-row><table:table-cell table:number-columns-spanned='2'/><table:table-cell table:number-columns-spanned='2'/></table:table-row></table:table>", "<table:table table:name='Bad repeat'><table:table-row table:number-rows-repeated='0'/></table:table>"]
    {
        let path = odsTestPackage(body)
        defer discard catch File.delete(path)
        var error: Swag.Error
        discard catch Ods.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    let path = odsTestPackage("<table:table table:name='Encrypted'/>", manifest: "<manifest><encryption-data/></manifest>")
    defer discard catch File.delete(path)
    var error: Swag.Error
    discard catch Ods.load(path) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// Interior repeated hidden empty rows are compressed while trailing empty geometry stays unallocated.
#test
{
    let styles = "<styles><style name='Tall' family='table-row'><table-row-properties row-height='30pt'/></style></styles>"
    let path   = odsTestPackage("<table:table table:name='Hidden gap'><table:table-row table:visibility='collapse' table:number-rows-repeated='20'/><table:table-row><table:table-cell><text:p>After hidden rows</text:p></table:table-cell></table:table-row><table:table-row table:style-name='Tall' table:number-rows-repeated='1000000'/></table:table>", styles)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.rows.count == 21 and sheet.rows[0].hidden and sheet.rowCount == 21 and sheet.hiddenRanges)
}

// Cell paint and inherited typography honor explicit resets without Word's toggle semantics.
#test
{
    var styles: Ods.Styles
    expect styles.read("""<styles><style name="Base" family="table-cell"><text-properties font-size="14pt" font-weight="bold" color="#216a56"/><table-cell-properties background-color="#dff1e8" border="1pt solid #216a56" vertical-align="middle" wrap-option="wrap"/></style><style name="Quiet" family="table-cell" parent-style-name="Base"><text-properties font-size="150%" font-weight="normal"/><table-cell-properties background-color="transparent" border-left="none" wrap-option="no-wrap"/></style></styles>""")
    styles.finish()
    let base  = styles.cells.look(styles.cellId("Base"))
    let quiet = styles.cells.look(styles.cellId("Quiet"))
    Swag.require(base.font.size == 14 and base.font.bold and base.fill == 0xFFDFF1E8)
    Swag.require(quiet.font.size == 21 and not quiet.font.bold and quiet.fill == 0)
    Swag.require(quiet.edges[0].width == 0 and quiet.edges[1].width > 1)
    Swag.require(not quiet.alignment.wrap and quiet.alignment.vertical == .Center)
}

// A carriage return opening a later paragraph repeats the paragraph break instead of adding a blank line.
#test
{
    let body = """<table:table table:name="Form"><table:table-row><table:table-cell office:value-type="string"><text:p>Station one</text:p><text:p>&#13;Call sign</text:p><text:p>&#13;</text:p><text:p>&#13;Tail<text:line-break/>wrapped</text:p></table:table-cell></table:table-row></table:table>"""
    let path = odsTestPackage(body)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let cell     = unwrap workbook.sheets[0].cellAt({0, 0})
    Swag.require(cell.text == "Station one\nCall sign\n\nTail\nwrapped", cell.text)
}

// A style without a stated size uses Calc's 10 pt, and an inherited column fill stays sparse over a million blank rows.
#test
{
    let styles = """<styles><style name="Black" family="table-cell"><table-cell-properties background-color="#000000"/></style></styles>"""
    let body   = """<table:table table:name="Organizer"><table:table-column table:default-cell-style-name="Black"/><table:table-column table:number-columns-repeated="1023"/><table:table-row><table:table-cell/><table:table-cell office:value-type="string"><text:p>Names</text:p></table:table-cell></table:table-row><table:table-row table:number-rows-repeated="1048575"><table:table-cell table:number-columns-repeated="1024"/></table:table-row></table:table>"""
    let path   = odsTestPackage(body, styles)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.cells == 1 and sheet.rows.count == 1)
    Swag.require(workbook.styles.look(sheet.styleAt({500000, 0})).fill == 0xFF000000)
    Swag.require(workbook.styles.look(sheet.styleAt({0, 1})).font.size == 10)
    Swag.require(workbook.styles.look((unwrap sheet.cellAt({0, 1})).style).font.size == 10)
}

// A cursor saved in the blank tail below the last populated row is kept, and a distant one is ignored.
#test
{
    let body     = """<table:table table:name="Revenue"><table:table-row table:number-rows-repeated="3"><table:table-cell><text:p>Total</text:p></table:table-cell></table:table-row></table:table><table:table table:name="Far"><table:table-row><table:table-cell><text:p>Total</text:p></table:table-cell></table:table-row></table:table>"""
    let settings = """<settings><config-item-map-indexed name="Views"><config-item-map-entry><config-item-map-named name="Tables"><config-item-map-entry name="Revenue"><config-item name="CursorPositionX">3</config-item><config-item name="CursorPositionY">32</config-item></config-item-map-entry><config-item-map-entry name="Far"><config-item name="CursorPositionX">3</config-item><config-item name="CursorPositionY">5000</config-item></config-item-map-entry></config-item-map-named></config-item-map-entry></config-item-map-indexed></settings>"""
    let path     = odsTestPackage(body, settings: settings)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    Swag.require(workbook.sheets[0].savedView.selection.active == Xlsx.Address{32, 3} and workbook.sheets[0].rowCount == 33)
    Swag.require(workbook.sheets[1].savedView.selection.active == Xlsx.UnsetWorksheetAddress and workbook.sheets[1].rowCount == 1)
}

// A cell annotation keeps its author and paragraphs beside the cell address, never in the cell's text.
#test
{
    let body = """<table:table table:name="Notes"><table:table-row><table:table-cell><text:p>Plain</text:p></table:table-cell><table:table-cell office:value-type="string"><office:annotation><dc:creator>Ada</dc:creator><dc:date>2026-05-18T10:00:00</dc:date><text:p>Check the total</text:p><text:p>against the ledger</text:p></office:annotation><text:p>Total</text:p></table:table-cell></table:table-row></table:table>"""
    let path = odsTestPackage(body)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.notes.count == 1 and sheet.notes[0].address == Xlsx.Address{0, 1})
    Swag.require(sheet.notes[0].author == "Ada" and sheet.notes[0].text == "Check the total\nagainst the ledger")
    Swag.require((unwrap sheet.cellAt({0, 1})).text == "Total")
}

// Calc's frozen splits keep their rows and columns fixed and the scrolled origin of the lower pane.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/frozen-panes.ods"))
    Swag.require(workbook.sheets.count == 3 and workbook.activeSheet == 0)

    // Two columns and three rows are frozen, and the lower-right pane starts at F4 with G13 selected.
    let both = ref workbook.sheets[0]
    Swag.require(both.name == "Both" and both.frozenColumns == 2 and both.frozenRows == 3)
    Swag.require(both.savedView.topLeft == Xlsx.Address{3, 5} and both.savedView.selection.active == Xlsx.Address{12, 6})

    // Only the first row is frozen; the unsplit columns start at the left edge.
    let rows = ref workbook.sheets[1]
    Swag.require(rows.name == "Rows" and rows.frozenColumns == 0 and rows.frozenRows == 1)
    Swag.require(rows.savedView.topLeft == Xlsx.Address{1, 0} and rows.savedView.selection.active == Xlsx.Address{5, 3})

    // A free split fixes no row or column: it keeps Calc's bars at 300 and 200 pixels and the
    // four pane origins, the lower-right one being the sheet's scrolled position.
    let free = ref workbook.sheets[2]
    Swag.require(free.name == "Free" and free.frozenColumns == 0 and free.frozenRows == 0)
    Swag.require(free.freeSplit.x == 300 and free.freeSplit.y == 200)
    Swag.require(free.freeSplit.leftColumn == 0 and free.freeSplit.rightColumn == 2)
    Swag.require(free.freeSplit.topRow == 0 and free.freeSplit.bottomRow == 8)
    Swag.require(free.freeSplit.activeRight == false and free.freeSplit.activeBottom == false)
    Swag.require(free.savedView.topLeft == Xlsx.Address{8, 2})
    Swag.require(both.freeSplit.x == 0 and rows.freeSplit.y == 0)
}

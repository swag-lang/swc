#global private

using Core, Gui, Gui.Testing, Viewers

private struct XlsxFailureCapture
{
    kind:   Viewer.FailureKind
    detail: String
}

private func captureXlsxFailureDiagnostic(wnd: *Wnd, diagnostic: *const Viewer.FailureDiagnostic)
{
    let captured = cast(*XlsxFailureCapture, unwrap wnd.userData)
    captured.kind   = diagnostic.kind
    captured.detail = diagnostic.detail
}

// Sheet and cell order follow the workbook and cell references, not ZIP member order.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/sample.xlsx"))
    Swag.require(workbook.sheets.count == 2 and workbook.cells == 6)
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "Summary &amp; totals"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<tr><th></th><th>A</th><th>B</th><th>C</th></tr>"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<td>Expense &amp; income</td><td style=\"text-align:right;padding-right:8px\">4</td><td>TRUE</td>"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<td>Hello world</td>"))
    Swag.require(Utf8.contains(workbook.sheets[1].readingHtml(), "<td>Second sheet</td><td></td><td style=\"text-align:right;padding-right:8px\">42</td>"))
}

// A workbook selects its reading surface before the generic archive fallback.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/sample.xlsx"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "xlsx")
    let view = assume cast(*Xlsx.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.grid != null and view.workbook.sheets.count == 2)
}

// A published budget template exercises a populated workbook with formulas and shared strings.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/monthly-budget.xlsx"))
    Swag.require(workbook.sheets.count >= 1 and workbook.cells >= 20)
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "MONTHLY EXPENSES"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "Groceries"))
}

// The published Budget workbook supplies its own table style, independently of pivot defaults.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.hasNamedStyles and sheet.structuredTables.count == 2 and sheet.tableFilters.count == 2)
    let income = ref sheet.structuredTables[0]
    Swag.require(income.style.name == "Simple Monthly Budget" and not income.style.limited)
    Swag.require(income.range.first == Xlsx.Address{3, 1} and income.range.last == Xlsx.Address{6, 2})
    let plain        = grid.styles.look(0)
    let styledHeader = sheet.namedLook({3, 1}, 0, grid.styles)
    Swag.require(styledHeader.font.italic and
                 styledHeader.edges[2].width == 2 and
                 styledHeader.edges[3].width == 2)
    let outside = sheet.namedLook({3, 0}, 0, grid.styles)
    Swag.require(outside.font.color == plain.font.color and outside.edges[2].width == plain.edges[2].width)
}

// Inline strings need no shared-string table, and a skipped column stays empty.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/inline.xlsx"))
    Swag.require(workbook.sheets.count == 1 and workbook.cells == 2)
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<tr><th style=\"padding-right:8px\">1</th>"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<td>Safe &amp; sound</td><td></td><td style=\"text-align:right;padding-right:8px\">12.5</td>"))
}

// Missing relationship metadata is a damaged workbook, not an empty sheet.
#test
{
    let fileName = scopeTestFixturePath("xlsx/damaged.xlsx")
    var loadError: Swag.Error
    discard catch Xlsx.Workbook.load(fileName) into loadError
    Swag.require(loadError.value() is Errors.InvalidFormatError)

    var host: HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Xlsx.viewerPlugin(), ref host.root, fileName, services: {reportFailureDiagnostic: ref captureXlsxFailureDiagnostic})
    let view   = assume cast(*Xlsx.Panel, result.view)
    var failure: XlsxFailureCapture
    view.userData = ref failure
    completeViewerBackgroundLoad(ref host, ref view.load)

    Swag.require(view.failure.kind == .InvalidContent)
    Swag.require(failure.kind == view.failure.kind)
    Swag.require(failure.detail == view.failure.detail)
    Swag.require(not failure.detail.isEmpty(), failure.detail)
}

// A sparse worksheet retains its authored row and column coordinates.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/sparse-rows.xlsx"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<th>A</th><th>B</th><th>C</th>"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(),
                               "<tr><th style=\"padding-right:8px\">7</th><td>Safe &amp; sound</td><td></td><td style=\"text-align:right;padding-right:8px\">12.5</td></tr>"))
}

// Explicitly empty rows and cells keep their addresses without becoming a damaged sheet.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/empty-cells.xlsx"))
    Swag.require(workbook.sheets.count == 1 and workbook.cells == 3)
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<tr><th style=\"padding-right:8px\">3</th><td></td><td></td></tr>"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "<tr><th style=\"padding-right:8px\">4</th></tr>"))
}

// A formula without a cached result remains inspectable, including a shared-formula gap.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/formulas.xlsx"))
    Swag.require(workbook.cells == 4)
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(),
                               "<td>Safe &amp; sound</td><td></td><td>=SUM(2,3)</td><td>[Formula result unavailable]</td><td style=\"text-align:right;padding-right:8px\">4</td>"))
}

// Sparse data keeps the last worksheet column addressable and in its authored position.
#test
{
    let path   = scopeTestFixturePath("xlsx/wide-column.xlsx")
    let last   = expect Xlsx.Address.parse("XFD1")
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 640, height: 420)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    grid.setFocus()
    host.keyPress(.End, .Control)
    Swag.require(grid.selected == last and grid.selectedText() == "12.5")
    Swag.require(grid.selectionLabel() == "XFD1")
    Swag.require(Utf8.startsWith(window.readingLine.details.text(), "XFD1"))
}

// The grid admits a large worksheet and keeps the final row addressable.
#[Swag.TestTag("stress")]
#test
{
    var worksheet: StrConv.StringBuilder
    worksheet.appendString("<worksheet><sheetData>")
    let cell = "<c t=\"inlineStr\"><is><t>Demographic estimates by region, subregion and country. Annual projections by variant and year. Source: Population Division.</t></is></c>"
    for _ in 11_000
    {
        worksheet.appendString("<row>")
        for _ in 10
        {
            worksheet.appendString(cell)
        }

        worksheet.appendString("</row>")
    }

    worksheet.appendString("</sheetData></worksheet>")
    let xml = worksheet.moveToString()
    Swag.require(xml.count > 16 * 1024 * 1024)
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", xml, replacePart: true)
    defer discard catch File.delete(path)

    let workbook = expect Xlsx.Workbook.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.cells == 110_000 and sheet.rowCount == 11_000)
    Swag.require(Utf8.startsWith((unwrap sheet.cellAt({10_999, 9})).text, "Demographic estimates"))
}

#global private

using Core, Pixel, Gui, Viewers

// A dangling quote on an otherwise empty final record leaves all complete records available.
#test
{
    let source   = expect File.readAllText(scopeTestFixturePath("csv/trailing-quote.csv"))
    let document = expect Table.parseDocument(source, ','_u8)
    Swag.require(document.rowCount() == 1 and document.cell(document.row(0), 1) == "22")

    var truncated: Swag.Error
    discard catch Table.parseDocument("city,value\nParis,\"22", ','_u8) into truncated
    Swag.require(truncated.value() != null)
}

// The cell index keeps ragged rows and quoted fields after the source buffer is overwritten.
#test
{
    var source: String = "name,note,amount\r\nrow,\"café\r\n\"\"quoted\"\"\rthird\",7\r\nshort\r\nmiddle,,\n"
    let document       = expect Table.parseDocument(source, ',')
    Memory.set(source.storage(), 'x'_u8, source.length)

    Swag.require(document.columns[1] == "note" and document.rowCount() == 3)
    let first = document.row(0)
    Swag.require(first.count == 3 and document.cell(first, 1) == "café\n\"quoted\"\nthird")
    Swag.require(document.cell(first, 2) == "7")
    let short = document.row(1)
    Swag.require(short.count == 1 and document.cell(short, 0) == "short" and document.cell(short, 1) == "")
    let last = document.row(2)
    Swag.require(last.count == 3 and document.cell(last, 1) == "" and document.cell(last, 2) == "")
}

// A generated monthly survey table keeps its field labels and twelve realistic observations.
#test
{
    let source    = expect File.readAllText(scopeTestFixturePath("csv/field-observations.csv"))
    let delimiter = Table.detectDelimiter("csv/field-observations.csv", source)
    let document  = expect Table.parseDocument(source, delimiter)
    Swag.require(document.columns.count == 6 and document.rowCount() == 12)
    Swag.require(document.columns[0] == "site_id" and document.columns[4] == "conductivity_us_cm")
    Swag.require(document.cell(document.row(2), 0) == "north-marsh" and document.cell(document.row(2), 3) == "38")
    Swag.require(document.cell(document.row(6), 1) == "2026-05-18T09:10:00Z")
}

// Explorer shows the parsed table surface, using only the bounded source prefix.
#test
{
    let file     = scopeTestFixturePath("csv/field-observations.csv")
    let registry = createViewerPluginRegistry()
    let image    = expect renderThumbnail(ref registry, file)

    Swag.require(image.isValid() and Math.max(image.width, image.height) <= 256)
    Swag.require(image.width > image.height)
    var colors: ThemeColors
    colors.setLight()
    Swag.require(image.pixelColor(4, 4) == colors.view_Bk)
    Swag.require(image.pixelColor(50, 10) == colors.edit_Bk)
}

// Bytes beyond the preview budget cannot delay or invalidate the first rows.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-table-thumbnail-", ".csv")
    defer catch File.delete(fileName)

    var source: String = "city,value\nParis,22\n"
    for _ in 3000
    {
        source += "row,2\n"
    }

    source += "\"unfinished"
    discard expect File.writeAllText(fileName, source)

    var service: ThumbnailService
    let image = expect service.render(fileName)
    Swag.require(image.isValid() and image.width == 256)
}

// A damaged text encoding has no table preview.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-table-invalid-", ".csv")
    defer catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, [0xFF_u8])

    var service: ThumbnailService
    let image = expect service.render(fileName)
    Swag.require(not image.isValid())
}

#test
{
    Swag.require(Viewer.isByteRangeInBounds(4, 0, 4))
    Swag.require(Viewer.isByteRangeInBounds(4, 4, 0))
    Swag.require(not Viewer.isByteRangeInBounds(4, Swag.U64.Max, 1))
    Swag.require(not Viewer.isByteRangeInBounds(4, 1, Swag.U64.Max))
}

// A numeric kind uses its opening sample, while the information sheet counts later contradictory
// values across the whole in-memory table instead of silently treating them as empty quantities.
#test
{
    Table.registerTexts(ref g_App)
    var source: String = "measurement\n"
    for index in 128
    {
        source += Format.toString("%\n", index + 1)
    }

    source += "unknown\n"
    var document = expect Table.parseDocument(source, ',')

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let view = Table.Panel.createDocument(ref host.root, #move document)
    Swag.require(view.kinds.count == 1 and view.kinds[0] == .Integer)
    view.profileColumns()
    Swag.require(Utf8.contains(view.profileText(0), Format.toString(Table.texts().ui_Inconsistent, 1).toString()))
}

// Quantities align on the right; a word, or a cell with no digit at all, keeps the column textual.
#test
{
    Swag.require(Table.isNumericCell("148") and Table.isNumericCell("-3.5") and Table.isNumericCell("1,234 %"))
    Swag.require(not Table.isNumericCell("") and not Table.isNumericCell("-") and not Table.isNumericCell("v2"))
}

// A quantity reads the same whether it is written plainly or with spaces, a percent sign, or a
// comma grouping thousands or marking decimals.
#test
{
    var value: f64
    Swag.require(Table.quantityOf("-3.25", ref value) and value == -3.25)
    Swag.require(Table.quantityOf("1,5", ref value) and value == 1.5)
    Swag.require(Table.quantityOf("1,234", ref value) and value == 1234)
    Swag.require(Table.quantityOf("1,234.5", ref value) and value == 1234.5)
    Swag.require(Table.quantityOf("12 %", ref value) and value == 12)
    Swag.require(not Table.quantityOf("-", ref value) and not Table.quantityOf("1.2.3", ref value))
    Swag.require(not Table.quantityOf("1,12,345", ref value) and
                 not Table.quantityOf("1,234.5,678", ref value))
}

#test
{
    Table.registerTexts(ref g_App)

    const Source = "name;note;value\r\nalpha;\"two; parts\";1\r\nbeta;\"two\"\" quotes\";2\r\ngamma;\"two\r\nlines\";3\r\n"
    let delimiter = Table.detectDelimiter("sample.csv", Source)
    Swag.require(delimiter == ';')

    let document = expect Table.parseDocument(Source, delimiter)
    Swag.require(document.columns.count == 3 and document.rowCount() == 3)
    Swag.require(document.columns[0] == "name" and document.columns[2] == "value")
    Swag.require(document.cell(document.row(0), 1) == "two; parts")
    Swag.require(document.cell(document.row(1), 1) == "two\" quotes")
    Swag.require(document.cell(document.row(2), 1) == "two\nlines")
    Swag.require(Table.detectDelimiter("sample.tsv", "a,b\tc\n1,2\t3") == '\t')

    // The summary names the delimiter the file actually uses, not a comma for every other one.
    Swag.require(Table.delimiterKind(',') == "CSV" and Table.delimiterKind('\t') == "TSV")
    Swag.require(Table.delimiterKind(';') == Table.texts().ui_SemicolonKind and Table.delimiterKind('|') == Table.texts().ui_PipeKind)
}

#test
{
    Table.registerTexts(ref g_App)

    let document = expect Table.parseDocument(";second\n1;2;3\n", ';')
    Swag.require(document.columns.count == 3 and document.rowCount() == 1)
    Swag.require(document.columns[0] == "Column 1" and
                 document.columns[1] == "second" and
                 document.columns[2] == "Column 3")

    var quoteErrorOutcome: Swag.Error
    discard catch Table.parseDocument("name,value\n\"unfinished", ',') into quoteErrorOutcome
    let quoteError = quoteErrorOutcome.value()
    Swag.require(quoteError != null)
}

#test
{
    let fileName = Gui.Testing.tempFilePath("scope-table-", ".csv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "city,temp,condition\nParis,22,clear\nReykjavik,8,rain\nTokyo,29,humid\n")

    var host: Testing.HeadlessHost
    host.setup(760, 480)

    var result = openTestViewer(Table.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.view != null and
                 result.commands == null and
                 result.collectMatches != null and
                 result.revealMatch != null and
                 result.searchBounds != null and
                 result.clearSearch != null)
    let view = assume cast(*Table.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.list.isVirtual and view.list.lineCount() == 3 and view.list.header.items.count == 3)
    var line: ListLine
    view.fillLine(ref line, 1)
    Swag.require(line.itemAt(0).name.text == "Reykjavik" and line.itemAt(2).name.text == "rain")
    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(result.collectMatches, "humid", ref matches)
    let revealed = matches.count == 1 and result.revealMatch(matches[0], "humid")
    Swag.require(revealed)
    Swag.require(view.searchRow == 2 and
                 view.searchColumn == 2 and
                 view.searchOffset == 0 and
                 view.searchLength == 5)
    var bounds: Math.Rectangle
    Swag.require(result.searchBounds(matches[0], ref bounds) and not bounds.isEmpty())
    view.searchOffset = Swag.U64.Max
    view.searchLength = 1
    Swag.require(not result.searchBounds(matches[0], ref bounds))
    result.clearSearch()
    Swag.require(not result.searchBounds(matches[0], ref bounds))
}

// A header click sorts the rows without moving them in the document: quantities as numbers, words
// in natural order, empty cells last, and search still reaches the line a row moved to.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-table-sort-", ".csv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "name,size\nfile10,1 200\nfile9,\nfile2,35\nFile1,-4.5\n")

    var host: Testing.HeadlessHost
    host.setup(760, 480)
    var result = openTestViewer(Table.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.collectMatches != null and result.revealMatch != null)
    let view = assume cast(*Table.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.numeric[1] and not view.numeric[0])

    view.sendCommandEvent("scope.table.sortColumn", ["column:", "2", "descending: false"])
    Swag.require(view.order[0] == 3 and view.order[1] == 2 and view.order[2] == 0 and view.order[3] == 1)
    var line: ListLine
    view.fillLine(ref line, 0)
    Swag.require(line.itemAt(0).name.text == "File1")

    view.sendCommandEvent("scope.table.sortColumn", ["column: 2", "descending: true"])
    Swag.require(view.descending and view.order[0] == 0 and view.order[2] == 3 and view.order[3] == 1)

    view.sortBy(0)
    Swag.require(not view.descending and view.order[0] == 3 and view.order[1] == 2 and view.order[3] == 0)
    Swag.require(view.columnText(0) == "File1\nfile2\nfile9\nfile10" and view.columnText(1) == "-4.5\n35\n\n1 200", view.columnText(0))

    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(result.collectMatches, "file10", ref matches)
    Swag.require(matches.count == 1 and result.revealMatch(matches[0], "file10"))
    Swag.require(view.list.focusIndex == view.lineOfRow(0) and view.lineOfRow(0) == 3)

    view.list.unselectAll()
    view.list.setFocusedIndex(0)
    Swag.require(view.selectionText() == "File1\t-4.5\n")
    view.list.selectLine(1)
    view.list.selectLine(2)
    Swag.require(view.selectionText() == "file2\t35\nfile9\t\n")

    var quantity: f64
    Swag.require(Table.quantityOf("1,5", ref quantity) and quantity == 1.5)
    Swag.require(Table.quantityOf("1,234.5", ref quantity) and quantity == 1234.5)
    Swag.require(Table.quantityOf("12 %", ref quantity) and quantity == 12)
}

// Year-first dates sort by their calendar fields even when the source mixes separators. A
// timestamp on the same day keeps its source-time order.
#test
{
    Swag.require(Table.dateKey("2025-12-31") < Table.dateKey("2026-01-02") and
                 Table.dateKey("2026-01-02") < Table.dateKey("2026/02/04"),
                 "date key ordering")
    var document = expect Table.parseDocument("day\n2026/02/04\n2025-12-31\n2026-01-02T09:00:00Z\n2026-01-02T08:00:00Z\n2026-01-02T08:00:00Z\n", ',')
    var host: Testing.HeadlessHost
    host.setup(760, 480)
    let view = Table.Panel.createDocument(ref host.root, #move document)
    view.sortBy(0)
    Swag.require(view.kinds[0] == .Date)
    Swag.require(not view.numeric[0], "date column was marked numeric")
    Swag.require(view.order[0] == 1 and
                 view.order[1] == 3 and
                 view.order[2] == 4 and
                 view.order[3] == 2 and
                 view.order[4] == 0,
                 Format.toString("order: % % % % %", view.order[0], view.order[1], view.order[2], view.order[3], view.order[4]).toString())
    view.sortBy(0)
    Swag.require(view.order[0] == 0 and
                 view.order[1] == 2 and
                 view.order[2] == 3 and
                 view.order[3] == 4 and
                 view.order[4] == 1)

    var plainDates = expect Table.parseDocument("day\n2026-02-04\n2025-12-31\n", ',')
    let plainView  = Table.Panel.createDocument(ref host.root, #move plainDates)
    Swag.require(plainView.kinds[0] == .Date and not plainView.numeric[0])
    plainView.sortBy(0)
    Swag.require(plainView.order[0] == 1 and plainView.order[1] == 0)
}

// A date that contradicts the first 128 rows remains visible at the end instead of masquerading
// as an enormous quantity or a valid calendar date.
#test
{
    Table.registerTexts(ref g_App)
    var source: String = "day\n"
    for _ in 128
    {
        source += "2026-01-02\n"
    }

    source += "2025-02-29\n"
    var document = expect Table.parseDocument(source.toString(), ',')
    var host: Testing.HeadlessHost
    host.setup(760, 480)
    let view = Table.Panel.createDocument(ref host.root, #move document)
    Swag.require(view.kinds[0] == .Date)
    view.sortBy(0)
    Swag.require(view.order[view.order.count - 1] == 128)
    Swag.require(not Table.isDateCell("2025-02-29"))
    view.profileColumns()
    Swag.require(Utf8.contains(view.profileText(0), Format.toString(Table.texts().ui_Inconsistent, 1).toString()))
}

#test
{
    let previewLimit = Table.cellPreviewBytes()
    var giant: String
    giant.reserve(2 * previewLimit + 6)
    for _ in previewLimit
    {
        giant += "a"
    }

    giant += "needle"
    for _ in previewLimit
    {
        giant += "z"
    }

    let leading = Table.cellPreviewRange(giant)
    Swag.require(leading.start == 0 and leading.end <= Table.cellPreviewBytes())

    let focused = Table.cellPreviewRange(giant, previewLimit)
    Swag.require(focused.start > 0 and focused.end - focused.start <= Table.cellPreviewBytes())
    Swag.require(focused.start <= previewLimit and focused.end >= previewLimit + ("needle").count)

    var unicode = String.from("x")
    for _ in 400
    {
        unicode += "\U0001F642"
    }

    let unicodeRange = Table.cellPreviewRange(unicode)
    Swag.require(Utf8.isValid(unicode.toSlice()[unicodeRange.start until unicodeRange.end]))

    var source: String = "payload\n"
    source += giant
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    Table.registerTexts(ref host.app)
    var document = expect Table.parseDocument(source, ',')
    let view     = Table.Panel.createDocument(ref host.root, #move document)

    var line: ListLine
    view.fillLine(ref line, 0)
    let displayed = line.itemAt(0).name.text.toString()
    Swag.require(displayed.count <= Table.cellPreviewBytes())
}

// Generated headings follow the language; authored labels and selected rows remain intact.
#test
{
    // The readout sink outlives the view that reports into it during teardown.
    var details: String
    var host:    Testing.HeadlessHost
    host.setup(640, 360)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    Table.registerTexts(ref host.app)
    var document = expect Table.parseDocument(";Column 2\nfirst;second;third\n", ';')
    let view     = Table.Panel.createDocument(ref host.root, #move document)
    view.userData = ref details
    view.services.reportDetails = func(wnd, value) { deref cast(*String, unwrap wnd.userData) = value }
    view.list.selectLine(0)
    let list       = view.list
    let oldHeading = String.from(view.list.header.items[0]!.name.text)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.list.header.items[0]!.name.text == Format.toString(Table.texts().ui_Column, 1))
    Swag.require(view.list.header.items[0]!.name.text != oldHeading)
    Swag.require(view.list.header.items[1]!.name.text == "Column 2")
    Swag.require(view.list.header.items[2]!.name.text == Format.toString(Table.texts().ui_Column, 3))

    // Structure and selection facts share the bottom reading line in the active language.
    Swag.require(Utf8.contains(details, Table.texts().ui_Row))
    Swag.require(Utf8.contains(details, Table.texts().ui_SemicolonKind) and Utf8.contains(details, "UTF-8"))
    Swag.require(view.list == list and
                 view.list.isLineSelected(0) and
                 view.document.cell(view.document.row(0), 1) == "second")
    expect host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    Swag.require(view.list.header.items[0]!.name.text == oldHeading and view.list.isLineSelected(0))
}

// A colon and a number in the lens go to that row of a table as the row readout counts it, in the
// order on screen; a number past the last row offers nothing.
#test
{
    let fileName = Testing.tempFilePath("scope-table-rows-", ".csv")
    defer discard catch File.delete(fileName)
    var source: String = "name,value\n"
    for i in 300
    {
        source += Format.toString("item %,%\n", i + 1, (i * 7) % 300)
    }

    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let view   = assume cast(*Table.Panel, window.instances[window.activeChoiceIndex].view)
    view.sortBy(1)

    window.lens.open(":250")
    host.finishAnimations()
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries[0].title == Format.toString(Table.texts().ui_GoToRow, 250))
    let arguments = CommandLine.argumentViews(section.entries[0].arguments.toSlice())
    window.sendCommandEvent(section.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.list.focusIndex == 249)
    Swag.require(Utf8.contains(window.instances[window.activeChoiceIndex].details.toString(), Format.toString(Table.texts().ui_RowAt, 250).toString()))

    window.lens.open(":301")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.isEmpty())
    window.lens.close()
    host.finishAnimations()
}

// Copied rows read back as the same values: a value holding a tab, a line break or a quote is
// quoted, its quotes doubled, and the lens copies with or without the column names.
#test
{
    let fileName = Testing.tempFilePath("scope-table-copy-", ".csv")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "name,note\nplain,été\n\"two\nlines\",\"say \"\"hi\"\"\"\n")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    let view   = assume cast(*Table.Panel, window.instances[window.activeChoiceIndex].view)
    view.revealLine(1)
    Swag.require(view.selectionText() == "\"two\nlines\"\t\"say \"\"hi\"\"\"\n")

    // The copied rows replace what the clipboard held, a picture copied before included.
    var picture = Image.create(2, 2, .BGRA8)
    picture.clear()
    Clipboard.addImage(picture)
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Table", host.theme)
    view.revealLine(0)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == Table.texts().ui_CopyRowsNames
    {
        entry.run!()
    }

    Swag.require(Clipboard.getString() == "name\tnote\nplain\tété\n" and not Clipboard.hasImage())
}

// The information sheet profiles each column under its name: its kind, the range and the mean of
// its quantities, and its empty cells.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-table-profile-", ".csv")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "name,price,qty\nA,1.50,3\nB,,7\nC,2.25,\n")

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var result = openTestViewer(Table.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Table.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    let sheet = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, "Columns\nname\ntext\nprice\ndecimal · 1.50 to 2.25 · mean 1.88 · 1 empty"), text)
    Swag.require(Utf8.contains(text, "qty\ninteger · 3 to 7 · mean 5.00 · 1 empty"), text)
    Swag.require(Table.groupThousands(1.999, true) == "2.00" and Table.groupThousands(1234567, false) == "1 234 567")

    // A whole number is rounded rather than cut, and a value that rounds to nothing has no sign.
    Swag.require(Table.groupThousands(6.7, false) == "7" and Table.groupThousands(-1234.5, true) == "-1 234.50")
    Swag.require(Table.groupThousands(-0.001, true) == "0.00" and Table.groupThousands(-0.4, false) == "0")
}

// The foot sums the first column of quantities while the focus moves from row to row, and the
// column the table is sorted on as soon as it is sorted on one that holds quantities.
#test
{
    let fileName = Testing.tempFilePath("scope-table-sum-", ".csv")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "name,count,price\na,1,2.50\nb,2,1 000.25\nc,3,\n")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let view   = assume cast(*Table.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(Utf8.contains(window.instances[window.activeChoiceIndex].details.toString(), "Σ count 6"))

    view.revealLine(2)
    let moved = window.instances[window.activeChoiceIndex].details.toString()
    Swag.require(Utf8.contains(moved, "Σ count 6") and Utf8.contains(moved, Format.toString(Table.texts().ui_RowAt, 3).toString()), moved)

    // Sorting moves the focused row to the line its price gives it, and the foot follows.
    view.revealLine(0)
    view.sortBy(2)
    let sorted = window.instances[window.activeChoiceIndex].details.toString()
    Swag.require(Utf8.contains(sorted, "Σ price 1 002.75") and Utf8.contains(sorted, Format.toString(Table.texts().ui_RowAt, 1).toString()), sorted)
    view.sortBy(2)
    let reversed = window.instances[window.activeChoiceIndex].details.toString()
    Swag.require(Utf8.contains(reversed, Format.toString(Table.texts().ui_RowAt, 2).toString()), reversed)
}

// The table runs from one edge of its pane to the other, wide or narrow.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1200, 500)
    var document = expect Table.parseDocument("Name,Category,Measure,Sample\nNorth,Survey,120,May\n", ',')
    let view     = Table.Panel.createDocument(ref host.root, #move document)
    let columns  = view.list.header.contentWidth()
    view.resize(columns + 260, 420)
    Swag.require(view.padding.x == 0 and view.padding.z == 0 and view.list.position.x == 0)
    view.resize(columns, 260)
    Swag.require(view.padding.x == 0 and view.padding.z == 0 and view.list.position.x == 0)
}

// Frequency compares decoded cells exactly and defines a missing cell as empty. A capped scan
// reports the prefix it counted and refuses to rank an untracked high-cardinality column.
#test
{
    let source   = "state,note\nWashington,1\n\"\",2\nWashington,3\nnaïve,4\nwashington,5\n"
    let document = expect Table.parseDocument(source, ',')
    let full     = document.columnFrequencies(0)
    Swag.require(full.analyzedRows == 5 and not full.tooManyValues and full.values.count == 4)
    Swag.require(full.values[0].text == "Washington" and
                 full.values[0].count == 2 and
                 full.values[0].firstRow == 0)
    Swag.require(full.values[1].text == "" and full.values[1].firstRow == 1)
    Swag.require(full.values[2].text == "naïve" and full.values[3].text == "washington")

    let limited = document.columnFrequencies(0, {rows: 3})
    Swag.require(limited.analyzedRows == 3 and limited.values.count == 2 and limited.values[0].count == 2)
    let bytes = document.columnFrequencies(0, {bytes: 10})
    Swag.require(bytes.analyzedRows == 2 and bytes.values[0].count == 1)
    let cardinality = document.columnFrequencies(0, {values: 1})
    Swag.require(cardinality.analyzedRows == 2 and cardinality.tooManyValues and cardinality.values.isEmpty())

    let ragged = expect Table.parseDocument("city,state\nParis\nLille,\n", ',')
    let empty  = ragged.columnFrequencies(1)
    Swag.require(empty.values.count == 1 and empty.values[0].text == "" and empty.values[0].count == 2)
}

// The read-only lens report identifies its scope and selecting a value reveals its first source
// row even when the displayed table has been sorted.
#test
{
    let fileName = Testing.tempFilePath("scope-table-frequency-", ".csv")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "state,note\nZulu,first\nBeta,second\nZulu,third\nAlpha,fourth\n")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    let view   = assume cast(*Table.Panel, window.instances[window.activeChoiceIndex].view)
    view.sortBy(0)
    Swag.require(view.lineOfRow(0) == 2)

    var report: OptionSheet.Page
    view.describeFrequencies(ref report, 0)
    Swag.require(report.rows[0].label.text == "4 of 4 source rows analyzed")
    Swag.require(report.rows[1].label.text == "Distinct values · 3")
    Swag.require(report.rows[2].label.text == "Zulu" and report.rows[2].detail.text == "2 · 50.00 %")

    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Table", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == Table.texts().ui_ColumnFrequencies
    {
        host.activateOptionRowWhenShown("state")
        host.thenActivateOptionRow("Zulu")
        host.thenActivateOptionRow("Beta")
        entry.run!()
    }

    Swag.require(view.list.focusIndex == view.lineOfRow(1) and host.autoHandled)
}

// The first decoded record survives both interpretations, including quoting and ragged rows.
#test
{
    var document = expect Table.parseDocument("\"first,row\",9\r\nother,20,extra", ',')
    Swag.require(document.firstRecordIsHeader and document.rowCount() == 1 and document.columns.count == 3)
    Swag.require(document.columns[0] == "first,row" and document.generatedColumns.count == 1)

    Swag.require(document.setFirstRecordAsHeader(false))
    Swag.require(document.rowCount() == 2 and document.generatedColumns.count == 3)
    Swag.require(document.cell(document.row(0), 0) == "first,row" and document.cell(document.row(0), 2) == "")
    Swag.require(document.cell(document.row(1), 2) == "extra")
    Swag.require(not document.setFirstRecordAsHeader(false))

    Swag.require(document.setFirstRecordAsHeader(true))
    Swag.require(document.rowCount() == 1 and document.columns[0] == "first,row" and document.columns[1] == "9")
    Swag.require(document.generatedColumns.count == 1 and document.generatedColumns[0] == 2)
}

// The lens switches the projection, refreshes inference and keeps focus on the same sorted record.
#test
{
    Table.registerTexts(ref g_App)
    var document = expect Table.parseDocument("10,unknown\n20,4\n5,2", ',')
    var host: Testing.HeadlessHost
    host.setup(760, 480)
    let view = Table.Panel.createDocument(ref host.root, #move document)
    view.sortBy(0)
    view.sortBy(0)
    view.list.setFocusedIndex(0)
    view.profileColumns()
    Swag.require(view.list.focusIndex == 0 and view.kinds[1] == .Integer and view.profiles.count == 2)

    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Table", host.theme)
    view.describeLens(ref entries)
    var invoked = false
    for ref entry in results.sections[0]!.entries where entry.title == Table.texts().ui_FirstRecordAsData
    {
        Swag.require(not entry.disabled)
        entry.run!()
        invoked = true
    }

    Swag.require(invoked and not view.document.firstRecordIsHeader and view.document.rowCount() == 3)
    Swag.require(view.document.columns[0] == "Column 1" and view.kinds[1] == .Text and view.profiles.isEmpty())
    Swag.require(view.descending and view.columnText(0) == "20\n10\n5")
    Swag.require(view.selectionText() == "20\t4\n")

    var matches: Array!{Viewer.SearchMatch}
    view.collectMatches("unknown", {}, ref matches)
    Swag.require(matches.count == 1)
    view.setFirstRecordAsHeader(true)
    Swag.require(view.document.firstRecordIsHeader and
                 view.document.rowCount() == 2 and
                 view.kinds[1] == .Integer)
    Swag.require(view.descending and view.columnText(0) == "20\n5" and view.selectionText() == "20\t4\n")
    matches.clear()
    view.collectMatches("unknown", {}, ref matches)
    Swag.require(matches.isEmpty())
}

// The vertical scrollbar leaves the last field visible in a wide list. A narrow list reaches
// the same field through its horizontal range, and widening clears that offset.
#test
{
    Table.registerTexts(ref g_App)
    var source: String = "A,B,C,D,E,F,G,H,I,J,K,total\n"
    for row in 50
    {
        source += Format.toString("1,2,3,4,5,6,7,8,9,10,11,%.25\n", row)
    }

    var document = expect Table.parseDocument(source, ',')
    var host: Testing.HeadlessHost
    host.setup(1500, 580)
    let view = Table.Panel.createDocument(ref host.root, #move document)
    view.resize(1500, 580)
    let list   = view.list
    let scroll = list.scrollWnd
    let body   = list.listView
    let last   = cast(u32, view.document.columns.count - 1)
    Swag.require(scroll.scrollSize.y > body.position.height)
    Swag.require(scroll.scrollSize.x <= body.position.width and scroll.scrollPosition().x == 0)
    Swag.require(list.cellTextRect(0, last).right() <= body.position.width)

    view.resize(740, 580)
    Swag.require(scroll.scrollSize.x > body.position.width)
    scroll.setScrollPos(scroll.scrollSize.x, 0)
    Swag.require(scroll.scrollPosition().x > 0 and list.header.scrollPos.x == scroll.scrollPosition().x)
    let lastText = list.cellTextRect(0, last)
    Swag.require(lastText.x >= 0 and lastText.right() <= body.position.width)

    view.resize(1500, 580)
    view.sortBy(last)
    view.sortBy(last)
    Swag.require(scroll.scrollSize.x <= body.position.width and
                 scroll.scrollPosition().x == 0 and
                 list.header.scrollPos.x == 0)
    Swag.require(list.cellTextRect(0, last).right() <= body.position.width and view.columnText(last).startsWith("49.25"))
}

// A semicolon file full of decimal commas is not split on them, and the delimiter that gives every
// record the same number of fields wins over a more frequent one.
#test
{
    Swag.require(Table.detectDelimiter("a.csv", "name;price;stock\nBread;1,20;3\nMilk;0,95;12\n") == ';')
    Swag.require(Table.detectDelimiter("a.csv", "1,5;2,5\n3,5;4,5\n6,5;7,5\n") == ';')
    Swag.require(Table.detectDelimiter("a.csv", "a;b\n1,5,7,9;2,3,4,5\n8;9\n") == ';')
    Swag.require(Table.detectDelimiter("a.csv", "id,note,n\n1,x;y;z;t;u,2\n3,plain,4\n") == ',')
    Swag.require(Table.detectDelimiter("a.csv", "id,note\n1,\"a;b\"\n2,\"c;d\"\n") == ',')
    Swag.require(Table.detectDelimiter("a.csv", "1,2,3\n4,5,6\n") == ',')
    Swag.require(Table.detectDelimiter("a.csv", "a|b|c\n\n1|2,5|3\n") == '|')
    Swag.require(Table.detectDelimiter("a.csv", "single\nvalue\n") == ',')
    Swag.require(Table.detectDelimiter("a.tsv", "a;b\n1;2\n") == '\t')
}

// Integers a `f64` cannot tell apart are added exactly, and a total that leaves the exact range
// says that it is approximate.
#test
{
    var total: Table.ColumnTotal
    total.add("9007199254740993", 9007199254740993.0)
    total.add("2", 2)
    Swag.require(total.text(false) == "9 007 199 254 740 995")
    total.add("-9,007,199,254,740,995", -9007199254740995.0)
    Swag.require(total.text(false) == "0" and total.text(true) == "0.00")

    var overflowed: Table.ColumnTotal
    overflowed.add("9223372036854775807", 9223372036854775807.0)
    overflowed.add("1", 1)
    Swag.require(Utf8.startsWith(overflowed.text(false), "\u2248 "))

    var huge: Table.ColumnTotal
    huge.add("100000000000000000000000000", 1.0e26)
    Swag.require(Utf8.startsWith(huge.text(true), "\u2248 "))
}

// Sorting, the foot of the table and the column profile keep every digit of large integers.
#test
{
    Table.registerTexts(ref g_App)
    var document = expect Table.parseDocument("id\n9007199254740993\n9007199254740992\n123456789012345678901\n123456789012345678900\n-9007199254740993\n-9007199254740992\n",
                                              ',')
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let view = Table.Panel.createDocument(ref host.root, #move document)

    var query: Table.RowQuery
    query.sorts.add({0})
    query.kinds     = view.kinds
    query.sumColumn = 0
    let order = expect view.document.orderRows(ref query)
    Swag.require(order.rows.count == 6)
    let expected: [6] u32 = [4, 5, 1, 0, 3, 2]
    for row, line in order.rows
    {
        Swag.require(row == expected[line])
    }

    var small = expect Table.parseDocument("id\n9007199254740993\n9007199254740992\n", ',')
    let other = Table.Panel.createDocument(ref host.root, #move small)
    other.profileColumns()
    Swag.require(Utf8.contains(other.profileText(0),
                               Format.toString(Table.texts().ui_Range, "9 007 199 254 740 992", "9 007 199 254 740 993").toString()))
    Swag.require(other.document.displaySum(0).text(false) == "18 014 398 509 481 985")
}

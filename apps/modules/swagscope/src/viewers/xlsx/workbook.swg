#global internal
#global namespace Viewers.Xlsx

using Core

private struct SheetReference
{
    name:       String
    path:       String
    hidden:     bool
    chartSheet: bool
    drawingId:  String
    dataBars:   Array!{DataBarSource}
}

enum WorksheetLoadState
{
    Deferred
    Ready
    Unavailable
}

struct WorksheetCancelledError
{
    using base: Swag.BaseError
}

// Receives the first rows of a large sheet while the worker still reads the others. It takes the
// workbook, which holds only that sheet, out of the pointer.
alias PublishFirstRows = func||(*Workbook)

// Where the rows of a worksheet part lie.
private struct SheetDataRange
{
    drawingId: String
    first:     u64     // The offset after the opening tag of `sheetData`.
    end:       u64     // The offset of its closing tag.
}

// A spreadsheet and its document properties, with cells in workbook sheet order.
struct Workbook
{
    styles:         CellStyles
    formats:        CellFormats
    sheets:         Array!{Sheet}
    definedNames:   Array!{DefinedName}
    richText:       Array!{CellRichText}
    activeSheet:    u64
    hiddenSheets:   u64
    cells:          u64
    omittedFormats: u64
    properties:     Package.DocumentProperties
    loads:          Array!{WorksheetLoadState}
    sourceVersion:  File.Version
    cacheBudget:    u64
}

private func readSheets(source: string, relations: [..] const Package.Relationship)->Array!{SheetReference} fail
{
    var scan = Package.Scanner.create(source)
    var token:  Package.Token
    var result: #returntype
    while scan.next(ref token)
    {
        if token.kind != .Start or not token.isElement("sheet")
        {
            continue
        }

        let name = token.attribute("name")
        let id   = token.attribute("id")
        if not name or not id
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var found = false
        for relation in relations where relation.id == id
        {
            let chartSheet = Utf8.endsWith(relation.kind, "/chartsheet")
            if not chartSheet and not Utf8.endsWith(relation.kind, "/worksheet")
            {
                continue
            }

            let hidden = token.attribute("state") == "hidden" or token.attribute("state") == "veryHidden"
            result.add(SheetReference{name, relation.path, hidden, chartSheet})
            found = true
            break
        }

        if not found
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if result.count > 200
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }
    }

    if scan.damaged or result.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}

private struct SharedStrings
{
    values: Array!{String}
    rich:   HashTable!{u64, u32}
}

private func readSharedStrings(source: string, formats: *Array!{CellRichText})->SharedStrings fail
{
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var result: #returntype
    var value:  String
    var inItem = false
    var inText = false
    var inRun  = false
    var run:    CellTextRun
    var rich:   CellRichText
    while scan.next(ref token)
    {
        if Swag.isCancelled()
        {
            fail WorksheetCancelledError{}
        }

        if token.kind == .Start
        {
            if token.isElement("si")
            {
                value.clear()
                inItem = not token.empty
                if token.empty
                {
                    result.values.add(value)
                }
            }
            else if inItem and token.isElement("t")
            {
                inText = not token.empty
            }
            else if inItem and token.isElement("r") and not token.empty
            {
                inRun = true
                run   = {first: value.count}
            }
            else if inRun and token.isElement("rPr") and not token.empty
            {
                readCellRunProperties(ref run, ref scan)
            }
        }
        else if token.kind == .End
        {
            if token.isElement("si")
            {
                if not rich.runs.isEmpty()
                {
                    discard result.rich.add(result.values.count, cast(u32, formats.count))
                    formats.add(#move rich)
                    rich = {}
                }

                result.values.add(value)
                inItem = false
            }
            else if token.isElement("t")
            {
                inText = false
            }
            else if inRun and token.isElement("r")
            {
                rich.addRun(run, value.count)
                inRun = false
            }
        }
        else if inItem and inText
        {
            value += token.text
        }
    }

    if scan.damaged
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}

private func appendCell(result: *Sheet,
                        row: *Row,
                        column: u32,
                        value,
                        kind: string,
                        shared: *const SharedStrings,
                        formats: *const CellFormats,
                        style: u32,
                        formulaCache: FormulaCache = .None,
                        formula: string = "",
                        inlineRich = Swag.U32.Max) fail
{
    var display      = value
    var richIndex    = inlineRich
    var formatted:  String
    var calendarDate = kind == "d"
    var general      = false
    var accounting: AccountingSpacing
    let numericCell  = formulaCache != .Missing and (kind == "" or kind == "n") and value.count
    if kind == "s"
    {
        let index = catch StrConv.toU64(value) { fail Errors.InvalidFormatError{texts().err_Invalid} }
        if index >= shared.values.count
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        display   = shared.values[index]
        richIndex = shared.rich.getOrDefault(index, Swag.U32.Max)
    }
    else if kind == "b"
    {
        display = value == "1" ? texts().ui_True : texts().ui_False
    }
    else if numericCell
    {
        var rendered = try formats.format(value, style)
        calendarDate = rendered.calendarDate
        general      = rendered.general
        accounting   = rendered.accounting
        formatted    = #move rendered.text
        display      = formatted
        if rendered.omitted
        {
            result.omittedFormats += 1
        }
    }

    if display.count > 1024 * 1024 or formula.count > 64 * 1024
    {
        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
    }

    if richIndex != Swag.U32.Max
    {
        result.richCells.add({{row.index, column}, richIndex})
        result.readingBytes += 2 * #sizeof(RichCellReference)
    }

    result.cells        += 1
    result.readingBytes += display.count + formula.count + 80
    for byte in display
    {
        if byte == '&'_u8
        {
            result.readingBytes += 4
        }
        else if byte == '<'_u8 or byte == '>'_u8
        {
            result.readingBytes += 3
        }
        else if byte == '"'_u8
        {
            result.readingBytes += 5
        }
    }

    let boolean = kind == "b" and (value == "0" or value == "1")
    let number  = numericCell ? (catch StrConv.toF64(value) orelse Swag.F64.NaN) : boolean and value == "1" ? 1 : 0
    row.cells.add(Cell{number: number, calendarDate: calendarDate, column: column, text: result.storeCellString(display),
                       formula: result.storeCellString(formula), style: style, numeric: numericCell, boolean: boolean,
                       general: general, error: kind == "e", formulaCache: formulaCache, accounting: accounting})
}

private func appendSheet(result: *Sheet,
                         source: string,
                         shared: *const SharedStrings,
                         formats: *const CellFormats,
                         modelBudget: u64,
                         defaults: *const SheetStyleDefaults,
                         richText: *Array!{CellRichText},
                         requested: maybe *const RequestedWorksheetCells = null,
                         rowLimit = Swag.U64.Max)->SheetDataRange fail
{
    var range:       #returntype
    var scan           = Package.Scanner.create(source)
    var token:       Package.Token
    var row:         Row
    var inRow          = false
    var keepRow        = true
    var inCell         = false
    var inValue        = false
    var inInlineText   = false
    var inInlineRun    = false
    var inlineRun:   CellTextRun
    var inlineStyle: CellRichText
    var inFormula      = false
    var hasFormula     = false
    var hasCachedValue = false
    var nextColumn     = 0_u64
    var nextRow        = 1_u64
    var style          = 0_u32
    var kind:        String
    var value:       String
    var formula:     String
    for
    {
        let at = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if Swag.isCancelled()
        {
            fail WorksheetCancelledError{}
        }

        if result.readingBytes > modelBudget
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        if token.kind == .Start
        {
            if token.isElement("sheetData")
            {
                range.first = scan.offset
                range.end   = scan.offset
            }
            else if token.isElement("drawing") and range.drawingId.isEmpty()
            {
                range.drawingId = token.attribute("id") orelse ""
            }
            else if token.isElement("row")
            {
                let rowValue  = token.attribute("r") orelse ""
                let rowNumber = rowValue.count ?
                                catch StrConv.toU64(rowValue) { fail Errors.InvalidFormatError{texts().err_Invalid} } : nextRow
                if rowNumber < nextRow or rowNumber > 1_048_576
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                if requested and rowNumber - 1 > requested.lastRow
                {
                    break
                }

                nextRow    = rowNumber + 1
                row.index  = cast(u32, rowNumber - 1)
                keepRow    = not requested or requested.rows.contains(row.index)
                inRow      = not token.empty
                nextColumn = 0
                if not keepRow
                {
                    continue
                }

                row.defaultStyle = Swag.U32.Max
                if token.attribute("customFormat") == "1" or token.attribute("customFormat") == "true"
                {
                    row.defaultStyle = catch StrConv.toU32(token.attribute("s") orelse "0") { fail Errors.InvalidFormatError{texts().err_Invalid} }
                }

                let hidden = token.attribute("hidden")
                row.hidden     = hidden == "1" or hidden == "true"
                row.autoHeight = true
                if let height = token.attribute("ht")
                {
                    row.height     = try dimension(height, 409.5) * 4 / 3
                    row.autoHeight = false
                }

                result.rowCount     = cast(u32, rowNumber)
                result.readingBytes += 80
                if token.empty
                {
                    result.rows.add(row)
                }
            }
            else if inRow and keepRow and token.isElement("c")
            {
                value.clear()
                formula.clear()
                hasFormula     = false
                hasCachedValue = false
                let typeName = token.attribute("t")
                kind = typeName ? typeName : ""
                if let reference = token.attribute("r")
                {
                    let address = try Address.parse(reference)
                    if address.row + 1 != nextRow - 1 or address.column < nextColumn
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    nextColumn = address.column
                }

                if nextColumn >= WorksheetColumnCount
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                if requested and not requested.includes(row.index, cast(u32, nextColumn))
                {
                    nextColumn += 1
                    continue
                }

                inCell = true

                if let direct = token.attribute("s")
                {
                    style = catch StrConv.toU32(direct) { fail Errors.InvalidFormatError{texts().err_Invalid} }
                }
                else
                {
                    style = row.defaultStyle != Swag.U32.Max ? row.defaultStyle :
                            nextColumn < defaults.columns.count ? defaults.columns[nextColumn] : 0
                }

                if token.empty
                {
                    try appendCell(result, ref row, cast(u32, nextColumn), "", "", shared, formats, style)
                    nextColumn += 1
                    inCell     = false
                }
            }
            else if inCell and token.isElement("v")
            {
                hasCachedValue = true
                inValue        = not token.empty
            }
            else if inCell and token.isElement("f")
            {
                hasFormula = true
                inFormula  = not token.empty
            }
            else if inCell and token.isElement("t")
            {
                inInlineText = not token.empty
            }
            else if
                not requested and
                inCell and
                kind == "inlineStr" and
                token.isElement("r") and
                not token.empty
            {
                inlineRun   = {first: value.count}
                inInlineRun = true
            }
            else if inInlineRun and token.isElement("rPr") and not token.empty
            {
                readCellRunProperties(ref inlineRun, ref scan)
            }
        }
        else if token.kind == .End
        {
            if token.isElement("v")
            {
                inValue = false
            }
            else if token.isElement("f")
            {
                inFormula = false
            }
            else if token.isElement("t")
            {
                inInlineText = false
            }
            else if inInlineRun and token.isElement("r")
            {
                inlineStyle.addRun(inlineRun, value.count)
                inInlineRun = false
            }
            else if token.isElement("c") and (inCell or not requested)
            {
                if hasFormula and not hasCachedValue
                {
                    kind.clear()
                    if formula.isEmpty()
                    {
                        value = texts().ui_FormulaUnavailable
                    }
                    else
                    {
                        value = "="
                        value += formula
                    }
                }

                var inlineRich = Swag.U32.Max
                if not inlineStyle.runs.isEmpty()
                {
                    if kind == "inlineStr"
                    {
                        inlineRich = cast(u32, richText.count)
                        result.readingBytes += inlineStyle.readingBytes()
                        richText.add(#move inlineStyle)
                    }

                    inlineStyle = {}
                }

                try appendCell(result,
                               ref row,
                               cast(u32, nextColumn),
                               value,
                               kind,
                               shared,
                               formats,
                               style,
                               formulaCache: hasFormula ? (hasCachedValue ? .Saved : .Missing) : .None,
                               formula: formula,
                               inlineRich: inlineRich)
                nextColumn += 1
                inCell     = false
            }
            else if token.isElement("row")
            {
                // A copied row stores the exact cell count. Reuse the growing buffer for parsing.
                if keepRow
                {
                    result.rows.add(row)
                    row.cells.clear()
                    if result.rows.count == rowLimit
                    {
                        return range
                    }
                }

                inRow = false
            }
            else if token.isElement("sheetData")
            {
                range.end = at
            }
        }
        else if inCell and inFormula
        {
            formula += token.text
        }
        else if inCell and (inValue or inInlineText)
        {
            value += token.text
        }
    }

    if scan.damaged or inCell or inRow
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return range
}

// Small packages can publish all sheets for less work than scheduling a second load.
private const SmallWorkbookBytes  = 256 * 1024_u64
private func referencePartBytes()->u64 => Hardware.memoryShare(64 * 1024 * 1024_u64)
private func referenceInputBytes()->u64 => Hardware.memoryShare(128 * 1024 * 1024_u64)
private func referenceModelBytes()->u64 => Hardware.memoryShare(8 * 1024 * 1024_u64)

// A larger worksheet shows its first rows before the worker has read them all.
private func previewPartBytes()->u64 => Hardware.memoryShare(4 * 1024 * 1024_u64)
private const PreviewRows      = 256_u64

func checkWorkbookVersion(fileName: string, version: File.Version) fail
{
    let current = try File.version(fileName)
    if not version.sameVersion(current)
    {
        fail Errors.InvalidFormatError{texts().err_Changed}
    }
}

private func worksheetPlaceholder(reference: *const SheetReference, referenceOnly = false)->Sheet
{
    return Sheet{name: reference.name, hidden: reference.hidden, chartSheet: reference.chartSheet, referenceOnly: referenceOnly}
}

private struct WorksheetReader
{
    parts:           Package.PartReader
    theme:           Package.OfficeTheme
    formats:         CellFormats
    shared:          SharedStrings
    styleSource:     string = ""
    date1904:        bool
    hasPivotCaches:  bool
    digitWidth:      f32
    budget:          u64
    colorsRead:      bool
    colors:          CellColors
    differential:    Array!{DifferentialStyle}
    tableStylesRead: bool
    tableStyles:     TableStyleCatalog
}

private impl WorksheetReader
{
    mtd readColors() fail
    {
        if not .colorsRead
        {
            .colors       = try CellColors.parse(.styleSource, ref .theme)
            .differential = readDifferentialStyles(.styleSource, ref .colors)
            .colorsRead   = true
        }
    }

    // Publishes the first rows of a large sheet, with its columns, merged cells and saved view.
    // `source` is not validated yet, so a sheet that does not read cleanly publishes nothing.
    mtd const publishFirstRows(book: *const Workbook, reference: *const SheetReference, index: u64, source: string, theme: *const Package.OfficeTheme, publish: PublishFirstRows) fail
    {
        var preview: Workbook
        var sheet    = worksheetPlaceholder(reference)
        let defaults = try SheetStyleDefaults.parse(source, beforeSheetData: true)
        let range    = try appendSheet(ref sheet, source, ref .shared, ref .formats, .budget, ref defaults, ref preview.richText, rowLimit: PreviewRows)
        let end      = Utf8.lastIndexOf(source, "sheetData>")
        if sheet.rows.count < PreviewRows or end == Swag.U64.Max or end < range.first
        {
            return
        }

        // The last row number gives the scroll bar its final extent.
        var outline = String.from(source[0 until range.first])
        let close   = Utf8.lastIndexOf(source[range.first until end], "</")
        let last    = Utf8.lastIndexOf(source[range.first until end], "row r=\"")
        if close == Swag.U64.Max or last == Swag.U64.Max
        {
            return
        }

        outline += source[range.first + close to]
        try sheet.readGeometry(outline, .digitWidth, defaults: ref defaults)
        if sheet.savedView.topLeft != UnsetWorksheetAddress and sheet.savedView.topLeft.row + 64 > sheet.rows.back().index
        {
            return
        }

        let digits = source[range.first + last + 7 until end]
        let count  = Utf8.indexOf(digits, '"'_rune)
        let rows   = count == Swag.U64.Max ? 0 : catch StrConv.toU32(digits[0 until count]) orelse 0
        if rows <= 1_048_576
        {
            sheet.rowCount = Math.max(sheet.rowCount, rows)
        }

        preview.styles        = try CellStyles.parse(.styleSource, theme)
        preview.formats       = try CellFormats.parse(.styleSource, .date1904)
        preview.sourceVersion = book.sourceVersion
        preview.cacheBudget   = book.cacheBudget
        preview.activeSheet   = book.activeSheet
        preview.hiddenSheets  = book.hiddenSheets
        preview.definedNames  = book.definedNames
        preview.loads.resize(book.sheets.count)
        for ref placeholder in book.sheets
        {
            preview.sheets.add(Sheet{name: placeholder.name, hidden: placeholder.hidden, chartSheet: placeholder.chartSheet, referenceOnly: true})
        }

        sheet.indexRowFits(ref preview.styles)
        preview.sheets[index] = #move sheet
        preview.loads[index]  = .Ready
        preview.moveSheetRichText()
        publish(ref preview)
    }

    mtd read(book: *Workbook, reference: *SheetReference, index: u64, publish: maybe PublishFirstRows = null) fail
    {
        if Swag.isCancelled()
        {
            fail WorksheetCancelledError{}
        }

        var sheet   = worksheetPlaceholder(reference)
        let content = try .parts.rawText(reference.path, required: true, limit: .budget)
        if publish and content.count > previewPartBytes()
        {
            discard catch .publishFirstRows(book, reference, index, content, ref .theme, publish)
        }

        try Package.validatePartXml(content, .parts.invalidMessage, .parts.tooLargeMessage)
        let defaults = try SheetStyleDefaults.parse(content, beforeSheetData: true)
        let richBase = book.richText.count
        var stored   = false
        defer if not stored
        {
            book.richText.resize(richBase)
        }

        // The other readers look only at what surrounds the rows, which can be most of the part.
        let range  = try appendSheet(ref sheet, content, ref .shared, ref .formats, .budget, ref defaults, ref book.richText)
        let text   = content.toString()
        var source = String.from(text[0 until range.first])
        source += text[range.end until text.count]
        reference.drawingId = range.drawingId
        if not sheet.chartSheet
        {
            if Utf8.contains(source, "sparklineGroup")
            {
                try .readColors()
                try sheet.readSparklines(source, ref .colors, .budget)
            }

            if Utf8.contains(source, "hyperlink")
            {
                try sheet.readHyperlinks(source, ref .parts, reference.path, .budget)
            }

            sheet.autoFilter.date1904 = .date1904
            sheet.notes = catch readWorksheetNotes(ref .parts, reference.path) orelse {}
            try sheet.readGeometry(source, .digitWidth, ref .parts, reference.path, ref defaults, .budget)
            if .hasPivotCaches
            {
                sheet.pivots = catch readWorksheetPivots(ref .parts, reference.path, ref .formats) orelse {}
                sheet.validatePivotGroups()
            }

            if not sheet.pivots.isEmpty() or not sheet.structuredTables.isEmpty()
            {
                try .readColors()
                if not .tableStylesRead
                {
                    .tableStyles     = readTableStyles(.styleSource, .differential.toSlice())
                    .tableStylesRead = true
                }

                sheet.bindNamedStyles(ref .tableStyles, ref .colors)
            }

            if Utf8.contains(source, "conditionalFormatting")
            {
                try .readColors()
                sheet.visualRules  = readVisualRules(source, ref .colors, ref sheet, .differential.toSlice())
                reference.dataBars = readDataBars(source, ref .colors)
            }

            sheet.simplifiedStyles = book.styles.drawsLimited(ref sheet)
            sheet.indexRowFits(ref book.styles)
        }

        var bytes = sheet.readingBytes
        for i in richBase until book.richText.count
        {
            bytes += book.richText[i].readingBytes()
        }

        if bytes > .budget
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        .budget             -= bytes
        sheet.cacheBytes    = sheet.readingBytes
        book.cells          += sheet.cells
        book.omittedFormats += sheet.omittedFormats
        book.sheets[index]  = #move sheet
        stored              = true
    }

    mtd const readReference(book: *Workbook, reference: *const SheetReference, index: u64, selection: *const RequestedWorksheetCells, inputBudget, modelBudget: *u64) fail
    {
        let entry = .parts.tryFindEntry(reference.path)
        if not entry
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if entry.uncompressedSize > referencePartBytes() or
           entry.compressedSize > referencePartBytes() or
           entry.uncompressedSize + entry.compressedSize > deref inputBudget
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        deref inputBudget -= entry.uncompressedSize + entry.compressedSize
        let source = try .parts.text(reference.path, limit: referencePartBytes())
        if Swag.isCancelled()
        {
            fail WorksheetCancelledError{}
        }

        let defaults = try SheetStyleDefaults.parse(source, beforeSheetData: true)
        var sheet    = worksheetPlaceholder(reference, referenceOnly: true)
        var richText: Array!{CellRichText}
        discard try appendSheet(ref sheet,
                                source,
                                ref .shared,
                                ref .formats,
                                deref modelBudget,
                                ref defaults,
                                ref richText,
                                requested: selection)
        if sheet.readingBytes > deref modelBudget
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        try sheet.readReferenceGeometry(source, selection, .digitWidth)
        deref modelBudget     -= sheet.readingBytes
        sheet.referenceRanges = selection.ranges
        book.sheets[index]    = #move sheet
    }

    mtd const dependencies(book: *Workbook, references: [..] const SheetReference, index: u64)->WorksheetRequests
    {
        var found: #returntype
        let sheet     = ref book.sheets[index]
        let reference = ref references[index]
        for ref spark in sheet.sparklines
        {
            discard addWorksheetDependency(ref found, book, spark.sourceReference(), index)
        }

        for ref rule in sheet.validationLists
        {
            let unresolved = addWorksheetDependency(ref found, book, rule.source, index)
            let bracket    = Utf8.indexOf(unresolved, '['_rune)
            if bracket > 0 and
               bracket < unresolved.count and
               unresolved[unresolved.count - 1] == ']'_u8
            {
                rule.vector = .tableDependency(references, unresolved[until bracket], unresolved[bracket + 1 until unresolved.count - 1])
                if rule.vector.sheet < book.sheets.count and rule.vector.sheet != index
                {
                    found.add(rule.vector)
                }
            }
        }

        for ref rule in reference.dataBars
        {
            for ref limit in rule.limits where limit.kind == "formula"
            {
                discard addWorksheetDependency(ref found, book, limit.value, index)
            }
        }

        if not reference.drawingId.isEmpty()
        {
            let drawings = catch .parts.relationships(reference.path) orelse {}
            for ref drawing in drawings where drawing.id == reference.drawingId and Utf8.endsWith(drawing.kind, "/drawing")
            {
                let charts = catch .parts.relationships(drawing.path) orelse {}
                for ref chart in charts where not Swag.isCancelled() and Utf8.endsWith(chart.kind, "/chart")
                {
                    let source = catch .parts.text(chart.path, limit: 8 * 1024 * 1024) { continue }
                    addChartDependencies(ref found, book, source, index)
                }
            }
        }

        return found
    }

    mtd const tableDependency(references: [..] const SheetReference, name, column: string)->WorksheetVector
    {
        for ref sheet, index in references where not sheet.chartSheet and not Swag.isCancelled()
        {
            let links = catch .parts.relationships(sheet.path) orelse {}
            for ref link in links where Utf8.endsWith(link.kind, "/table") and not Swag.isCancelled()
            {
                let entry = .parts.tryFindEntry(link.path)
                if not entry or entry.uncompressedSize > 1024 * 1024
                {
                    continue
                }

                var context: Sheet
                let table = catch context.readStructuredTable(ref .parts, link.path) { continue }
                if Utf8.compare(table.styled.name, name, .UnicodeNoCase) == 0
                {
                    return tableValidationColumn(ref table.styled, index, column)
                }
            }
        }

        return {}
    }
}

private func addChartDependencies(found: *WorksheetRequests, book: *const Workbook, source: string, index: u64)
{
    var scan    = Package.Scanner.create(source)
    var token: Package.Token
    var reading = false
    while scan.next(ref token) and not Swag.isCancelled()
    {
        if token.kind == .Start and token.isElement("f")
        {
            reading = not token.empty
        }
        else if token.kind == .End
        {
            reading = false
        }
        else if reading and token.kind == .Text
        {
            discard addWorksheetDependency(found, book, token.text, index)
        }
    }
}

private func addWorksheetDependency(found: *WorksheetRequests, book: *const Workbook, source: string, index: u64)->string
{
    var reference = source

    // Names may alias other names. Stop at the number of declarations, even on a cycle.
    for _ in book.definedNames.count + 1
    {
        reference = Latin1.trim(reference)
        if Utf8.startsWith(reference, "=")
        {
            reference = Latin1.trim(reference[1 to])
        }

        let vector = catch worksheetVector(reference, book.sheets.toSlice(), index) orelse {}
        if vector.sheet < book.sheets.count
        {
            if vector.sheet != index
            {
                found.add(vector)
            }

            return ""
        }

        let name = definedName(book.definedNames.toSlice(), reference, index)
        if not name
        {
            return reference
        }

        reference = name.value
    }

    return ""
}

impl Workbook
{
    mtd const sheetReady(index: u64)->bool
    {
        if index >= .sheets.count
        {
            return false
        }

        if .loads.isEmpty()
        {
            return true
        }

        return .loads[index] == .Ready
    }

    mtd const sheetRichText(index: u64)->[..] const CellRichText
    {
        return .loads.isEmpty() ? .richText.toSlice() : .sheets[index].viewerRichText.toSlice()
    }

    internal mtd moveSheetRichText()
    {
        for ref sheet in .sheets
        {
            var indices: HashTable!{u32, u32}
            for ref cell in sheet.richCells
            {
                let stored = indices.getOrDefault(cell.index, Swag.U32.Max)
                if stored != Swag.U32.Max
                {
                    cell.index = stored
                    continue
                }

                let span = ref .richText[cell.index]
                let next = cast(u32, sheet.viewerRichText.count)
                discard indices.add(cell.index, next)
                sheet.viewerRichText.add(deref span)
                sheet.cacheBytes += span.readingBytes()
                cell.index       = next
            }
        }

        .richText = {}
    }

    mtd const details()->String
    {
        var result = Format.toString(texts().ui_Details, .sheets.count, .cells)
        if .omittedFormats
        {
            result += Format.toString(texts().ui_FormatsOmitted, .omittedFormats)
        }

        return result
    }

    // Reads visible cell values without executing workbook macros, formulas, or links.
    func load(fileName: string, prioritizeActive = false, requested = Swag.U64.Max, publish: maybe PublishFirstRows = null)->Workbook fail
    {
        let archive   = try Archive.Zip.load(fileName)
        let parts     = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge, opcNames: true}
        let source    = try parts.text("xl/workbook.xml")
        let relations = try parts.relationships("xl/workbook.xml")
        var sheets    = try readSheets(source, relations.toSlice())
        if requested != Swag.U64.Max and requested >= sheets.count
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var activeSheet    = 0_u64
        var readActiveView = false
        var date1904       = false
        var scan           = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start and token.isElement("workbookPr")
            {
                date1904 = token.attribute("date1904") == "1" or token.attribute("date1904") == "true"
            }
            else if token.kind == .Start and token.isElement("workbookView") and not readActiveView
            {
                activeSheet    = catch StrConv.toU64(token.attribute("activeTab") orelse "0") { fail Errors.InvalidFormatError{texts().err_Invalid} }
                readActiveView = true
            }
        }

        var stylePath = Package.relationshipPath(relations.toSlice(), "/styles")
        if stylePath.isEmpty()
        {
            stylePath = "xl/styles.xml"
        }

        let styleSource = try parts.text(stylePath, required: false)
        var formats     = try CellFormats.parse(styleSource, date1904)
        var theme       = Package.OfficeTheme.defaults()
        var themePath   = Package.relationshipPath(relations.toSlice(), "/theme")
        if themePath.isEmpty()
        {
            themePath = "xl/theme/theme1.xml"
        }

        theme.read(try parts.text(themePath, required: false))
        let memory      = Swag.availablePhysicalMemory()
        let modelBudget = memory.valid ? memory.bytes / 4 : 256 * 1024 * 1024_u64
        var result: #returntype
        var shared: SharedStrings
        var sharedPath  = Package.relationshipPath(relations.toSlice(), "/sharedStrings")
        if sharedPath.isEmpty()
        {
            sharedPath = "xl/sharedStrings.xml"
        }

        if parts.tryFindEntry(sharedPath)
        {
            shared = try readSharedStrings(try parts.text(sharedPath, limit: modelBudget), ref result.richText)
        }

        var worksheetBudget = modelBudget
        for ref text in result.richText
        {
            let bytes = text.readingBytes()
            if bytes > worksheetBudget
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            worksheetBudget -= bytes
        }

        result.activeSheet = activeSheet < sheets.count ? activeSheet : 0
        result.styles      = try CellStyles.parse(styleSource, ref theme)
        var reader = WorksheetReader{parts: parts, theme: #move theme, formats: #move formats,
                                     shared: #move shared, styleSource: styleSource, date1904: date1904,
                                     hasPivotCaches: Utf8.contains(source, "pivotCache"),
                                     digitWidth: maximumDigitWidth(ref result.styles.normalFont), budget: worksheetBudget}
        result.definedNames  = readDefinedNames(source)
        result.sourceVersion = archive.sourceVersion
        result.cacheBudget   = modelBudget
        result.sheets.resize(sheets.count)
        for ref reference, index in sheets
        {
            result.sheets[index] = worksheetPlaceholder(reference, referenceOnly: true)
            if reference.hidden
            {
                result.hiddenSheets += 1
            }
        }

        let deferred = requested < sheets.count or (prioritizeActive and archive.uncompressedSize > SmallWorkbookBytes)
        var dependencies:     WorksheetRequests
        var loadedReferences: Array!{u64}
        var active   = result.activeSheet
        if deferred
        {
            result.loads.resize(sheets.count)
            var target = requested < sheets.count ? requested : result.activeSheet
            if requested >= sheets.count and result.sheets[target].hidden
            {
                for ref sheet, index in result.sheets where not sheet.hidden
                {
                    target = index
                    break
                }
            }

            try reader.read(ref result, ref sheets[target], target, publish)
            result.loads[target] = .Ready
            active               = target
            dependencies         = reader.dependencies(ref result, sheets.toSlice(), target)
            var referenceInput = referenceInputBytes()
            var referenceModel = Math.min(reader.budget, referenceModelBytes())
            for ref reference, index in sheets where index != target and not reference.chartSheet and not Swag.isCancelled()
            {
                let selection = dependencies.select(index)
                if selection.cells.isEmpty()
                {
                    continue
                }

                catch reader.readReference(ref result, reference, index, ref selection, ref referenceInput, ref referenceModel) { continue }
                loadedReferences.add(index)
            }
        }
        else
        {
            for ref reference, index in sheets
            {
                try reader.read(ref result, reference, index)
            }
        }

        if Swag.isCancelled()
        {
            fail WorksheetCancelledError{}
        }

        var pictureBudget = 64 * 1024 * 1024_u64
        result.bindValidationSources(result.definedNames.toSlice())
        for ref reference, index in sheets where result.sheetReady(index)
        {
            let stored = result.sheets.toSlice()
            let sheet  = ref result.sheets[index]
            if not sheet.chartSheet
            {
                sheet.printSettings.readRanges(result.definedNames.toSlice(), index, sheet.name)
            }

            if not reference.dataBars.isEmpty()
            {
                sheet.dataBars = resolveDataBars(reference.dataBars.toSlice(), result.definedNames.toSlice(), stored, index)
            }

            if not reference.drawingId.isEmpty()
            {
                let before   = pictureBudget
                var readError: Swag.Error
                var drawings = catch readWorksheetPictures(ref parts,
                                                           reference.path,
                                                           reference.drawingId,
                                                           stored,
                                                           index,
                                                           ref reader.theme,
                                                           ref pictureBudget) into readError orelse {}
                sheet.pictures           = #move drawings.pictures
                sheet.omittedDrawings    = drawings.omitted
                sheet.simplifiedDrawings = drawings.simplified or readError.value() != null
                sheet.cacheBytes         += before - pictureBudget
            }
        }

        result.bindSparklines(ref reader.budget)
        if deferred
        {
            result.cacheReferenceValidation(active, ref dependencies, loadedReferences.toSlice(), ref reader.budget)
            for index in loadedReferences
            {
                result.sheets[index] = worksheetPlaceholder(ref sheets[index], referenceOnly: true)
            }
        }

        if Swag.isCancelled()
        {
            fail WorksheetCancelledError{}
        }

        result.formats    = #move reader.formats
        result.properties = Package.DocumentProperties.read(fileName, ref archive)
        if deferred
        {
            result.moveSheetRichText()
        }

        if prioritizeActive or requested < sheets.count
        {
            try checkWorkbookVersion(fileName, result.sourceVersion)
        }

        return result
    }
}

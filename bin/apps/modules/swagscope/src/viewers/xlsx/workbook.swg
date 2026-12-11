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

private func readSharedStrings(source: string, formats: *Array!{CellRichText}, thumbnail = false)->SharedStrings fail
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
            else if not thumbnail and inItem and token.isElement("r") and not token.empty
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

private func appendCell(result: *Sheet, row: *Row, column: u32, value, kind: string, shared: *const SharedStrings, formats: *const CellFormats, style: u32, formulaCache: FormulaCache = .None, formula: string = "", inlineRich = Swag.U32.Max, thumbnail = false) fail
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

    var label: String
    if thumbnail
    {
        label   = thumbnailLabel(display)
        display = label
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

private func appendSheet(result: *Sheet, source: string, shared: *const SharedStrings, formats: *const CellFormats, modelBudget: u64, defaults: *const SheetStyleDefaults, richText: *Array!{CellRichText}, thumbnail = false)->String fail
{
    var scan           = Package.Scanner.create(source)
    var token:       Package.Token
    var row:         Row
    var inRow          = false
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
    var drawingId:   String
    while scan.next(ref token)
    {
        if thumbnail and Swag.isCancelled()
        {
            return ""
        }

        if result.readingBytes > modelBudget
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        if token.kind == .Start
        {
            if not thumbnail and token.isElement("drawing") and drawingId.isEmpty()
            {
                drawingId = token.attribute("id") orelse ""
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

                if thumbnail and rowNumber > ThumbnailRows
                {
                    break
                }

                nextRow = rowNumber + 1
                row.defaultStyle = Swag.U32.Max
                if token.attribute("customFormat") == "1" or token.attribute("customFormat") == "true"
                {
                    row.defaultStyle = catch StrConv.toU32(token.attribute("s") orelse "0") { fail Errors.InvalidFormatError{texts().err_Invalid} }
                }

                row.index = cast(u32, rowNumber - 1)
                if thumbnail
                {
                    let hidden     = token.attribute("hidden")
                    var zeroHeight = defaults.previewZeroHeight
                    if let height = token.attribute("ht")
                    {
                        zeroHeight = (catch StrConv.toF64(height) orelse 0) <= 0
                    }

                    row.hidden = hidden == "1" or hidden == "true" or zeroHeight
                }

                result.rowCount     = cast(u32, rowNumber)
                result.readingBytes += 80
                inRow               = true
                nextColumn          = 0
                if token.empty
                {
                    result.rows.add(row)
                    inRow = false
                }
            }
            else if inRow and token.isElement("c")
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

                if thumbnail and (nextColumn >= ThumbnailColumns or row.hidden or defaults.previewHidden[nextColumn])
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
            else if not thumbnail and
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
            else if token.isElement("c") and (not thumbnail or inCell)
            {
                if hasFormula and not hasCachedValue
                {
                    kind.clear()
                    if thumbnail
                    {
                        value.clear()
                    }
                    else if formula.isEmpty()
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
                               inlineRich: inlineRich,
                               thumbnail: thumbnail)
                nextColumn += 1
                inCell     = false
            }
            else if token.isElement("row")
            {
                // A copied row stores the exact cell count. Reuse the growing buffer for parsing.
                result.rows.add(row)
                row.cells.clear()
                inRow = false
            }
        }
        else if inCell and inFormula and not thumbnail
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

    return drawingId
}

// Reads only the leading grid of the first visible worksheet in workbook order.
func loadPreviewSheet(fileName: string)->Sheet fail
{
    if Swag.isCancelled() or (try File.info(fileName)).size > ThumbnailPackageLimit
    {
        return {}
    }

    let archive = try Archive.Zip.load(fileName)
    if archive.entries.count > 4096
    {
        return {}
    }

    let parts     = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge, opcNames: true}
    let workbook  = try parts.text("xl/workbook.xml", limit: ThumbnailXmlLimit)
    let relations = try parts.relationships("xl/workbook.xml")
    let order     = try readSheets(workbook, relations.toSlice())
    for ref sheet in order where not sheet.hidden and not sheet.chartSheet
    {
        let source    = try parts.text(sheet.path, limit: ThumbnailXmlLimit)
        let defaults  = try SheetStyleDefaults.parse(source, thumbnail: true)
        let stylePart = Package.relationshipPath(relations.toSlice(), "/styles")
        let styleXml  = try parts.text(stylePart.isEmpty() ? "xl/styles.xml" : stylePart, required: false, limit: ThumbnailXmlLimit)
        var date1904  = false
        var scan      = Package.Scanner.create(workbook)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start and token.isElement("workbookPr")
            {
                let dateSystem = token.attribute("date1904")
                date1904 = dateSystem == "1" or dateSystem == "true"
                break
            }
        }

        let formats    = try CellFormats.parse(styleXml, date1904)
        let sharedPart = Package.relationshipPath(relations.toSlice(), "/sharedStrings")
        let sharedXml  = try parts.text(sharedPart.isEmpty() ? "xl/sharedStrings.xml" : sharedPart, required: false, limit: ThumbnailXmlLimit)
        var richText: Array!{CellRichText}
        let shared     = try readSharedStrings(sharedXml, ref richText, thumbnail: true)
        var result:   Sheet
        result.name = thumbnailLabel(sheet.name)
        result.columns.resize(ThumbnailColumns)
        for ref column, index in result.columns
        {
            column.hidden = defaults.previewHidden[index]
        }

        discard try appendSheet(ref result, source, ref shared, ref formats, ThumbnailXmlLimit, ref defaults, ref richText, thumbnail: true)
        return Swag.isCancelled() ? Sheet{} : #move result
    }

    return {}
}

impl Workbook
{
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
    func load(fileName: string)->Workbook fail
    {
        let archive        = try Archive.Zip.load(fileName)
        let parts          = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge, opcNames: true}
        let source         = try parts.text("xl/workbook.xml")
        let relations      = try parts.relationships("xl/workbook.xml")
        var sheets         = try readSheets(source, relations.toSlice())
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
        let formats     = try CellFormats.parse(styleSource, date1904)
        var theme       = Package.OfficeTheme.defaults()
        var themePath   = Package.relationshipPath(relations.toSlice(), "/theme")
        if themePath.isEmpty()
        {
            themePath = "xl/theme/theme1.xml"
        }

        theme.read(try parts.text(themePath, required: false))
        var result: #returntype
        var shared: SharedStrings
        var sharedPath = Package.relationshipPath(relations.toSlice(), "/sharedStrings")
        if sharedPath.isEmpty()
        {
            sharedPath = "xl/sharedStrings.xml"
        }

        if parts.tryFindEntry(sharedPath)
        {
            shared = try readSharedStrings(try parts.text(sharedPath, limit: Swag.U64.Max), ref result.richText)
        }

        result.activeSheet = activeSheet < sheets.count ? activeSheet : 0
        result.styles      = try CellStyles.parse(styleSource, ref theme)
        let digitWidth         = maximumDigitWidth(ref result.styles.normalFont)
        var barColors:    CellColors
        var differential: Array!{DifferentialStyle}
        var colorsRead         = false
        var hasDataBars        = false
        var hasValidationLists = false
        let hasPivotCaches     = Utf8.contains(source, "pivotCache")
        var tableStyles:  TableStyleCatalog
        var tableStylesRead    = false

        // The grid retains decoded cells. Leave headroom for array growth, inflated XML,
        // and the rest of the application, using available memory instead of a cell count.
        let memory      = Swag.availablePhysicalMemory()
        var modelBudget = memory.valid ? memory.bytes / 4 : Swag.U64.Max
        for ref text in result.richText
        {
            let bytes = text.readingBytes()
            if bytes > modelBudget
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            modelBudget -= bytes
        }

        var pictureBudget = 64 * 1024 * 1024_u64
        for ref reference in sheets
        {
            var sheet: Sheet
            sheet.name       = reference.name
            sheet.hidden     = reference.hidden
            sheet.chartSheet = reference.chartSheet

            // Worksheet XML is bulk data. The ZIP reader still bounds the inflated entry.
            let source   = try parts.text(reference.path, limit: Swag.U64.Max)
            let defaults = try SheetStyleDefaults.parse(source)
            reference.drawingId = try appendSheet(ref sheet, source, ref shared, ref formats, modelBudget, ref defaults, ref result.richText)

            if sheet.chartSheet
            {
                if sheet.hidden
                {
                    result.hiddenSheets += 1
                }

                result.sheets.add(#move sheet)
                continue
            }

            if Utf8.contains(source, "sparklineGroup")
            {
                if not colorsRead
                {
                    barColors    = try CellColors.parse(styleSource, ref theme)
                    differential = readDifferentialStyles(styleSource, ref barColors)
                    colorsRead   = true
                }

                try sheet.readSparklines(source, ref barColors, modelBudget)
            }

            if Utf8.contains(source, "hyperlink")
            {
                try sheet.readHyperlinks(source, ref parts, reference.path, modelBudget)
            }

            sheet.autoFilter.date1904 = date1904
            sheet.notes = catch readWorksheetNotes(ref parts, reference.path) orelse {}
            try sheet.readGeometry(source, digitWidth, ref parts, reference.path, ref defaults, modelBudget)
            modelBudget        -= sheet.readingBytes
            hasValidationLists = hasValidationLists or not sheet.validationLists.isEmpty()
            if hasPivotCaches
            {
                sheet.pivots = catch readWorksheetPivots(ref parts, reference.path, ref formats) orelse {}
                sheet.validatePivotGroups()
            }

            if not sheet.pivots.isEmpty() or not sheet.structuredTables.isEmpty()
            {
                if not tableStylesRead
                {
                    if not colorsRead
                    {
                        barColors    = try CellColors.parse(styleSource, ref theme)
                        differential = readDifferentialStyles(styleSource, ref barColors)
                        colorsRead   = true
                    }

                    tableStyles     = readTableStyles(styleSource, differential.toSlice())
                    tableStylesRead = true
                }

                sheet.bindNamedStyles(ref tableStyles, ref barColors)
            }

            if Utf8.contains(source, "conditionalFormatting")
            {
                if not colorsRead
                {
                    barColors    = try CellColors.parse(styleSource, ref theme)
                    differential = readDifferentialStyles(styleSource, ref barColors)
                    colorsRead   = true
                }

                sheet.visualRules  = readVisualRules(source, ref barColors, ref sheet, differential.toSlice())
                reference.dataBars = readDataBars(source, ref barColors)
                hasDataBars        = hasDataBars or not reference.dataBars.isEmpty()
            }

            for ref row in sheet.rows
            {
                for ref cell in row.cells where result.styles.look(cell.style).limited
                {
                    sheet.simplifiedStyles = true
                }
            }

            result.cells += sheet.cells
            result.omittedFormats += sheet.omittedFormats

            if sheet.hidden
            {
                result.hiddenSheets += 1
            }

            result.sheets.add(#move sheet)
        }

        result.definedNames = readDefinedNames(source)
        if hasDataBars or hasValidationLists
        {
            let names  = result.definedNames.toSlice()
            let stored = result.sheets.toSlice()
            if hasValidationLists
            {
                result.bindValidationSources(names)
            }

            for ref reference, index in sheets where not reference.dataBars.isEmpty()
            {
                let bars = resolveDataBars(reference.dataBars.toSlice(), names, stored, index)
                result.sheets[index].dataBars = bars
            }
        }

        for ref reference, index in sheets where not reference.drawingId.isEmpty()
        {
            result.sheets[index].pictures = catch readWorksheetPictures(ref parts,
                                                                        reference.path,
                                                                        reference.drawingId,
                                                                        result.sheets.toSlice(),
                                                                        index,
                                                                        ref theme,
                                                                        ref pictureBudget) orelse {}
        }

        result.bindSparklines(ref modelBudget)
        result.formats    = #move formats
        result.properties = Package.DocumentProperties.read(fileName, ref archive)
        return result
    }
}

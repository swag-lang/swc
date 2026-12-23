#global internal
#global namespace Viewers.Ods

using Core

private func repeatCount(token: *const Package.Token, name: string, maximum: u32)->u32 fail
{
    let count = catch StrConv.toU32(token.attribute(name) orelse "1") orelse 0
    if not count
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    if count > maximum
    {
        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
    }

    return count
}

const CalcRowCount    = 1_048_576_u32
const CalcColumnCount = 16_384_u32

// A larger content part shows the first rows of its active sheet before the worker has read it all.
private const PreviewPartBytes = 4 * 1024 * 1024_u64
private const PreviewRows      = 256_u64

// What the reader asks of a cell style for every cell.
private struct StyleTraits
{
    paints:  bool
    limited: bool
}

private struct EmptyRows
{
    row:   Xlsx.Row
    count: u32
}

private struct Reader
{
    late styles:      *const Styles
    parts:            maybe *const Package.PartReader
    workbook:         Xlsx.Workbook
    sheet:            Xlsx.Sheet
    row:              Xlsx.Row
    cell:             Xlsx.Cell
    cellText:         String
    cellFormula:      String
    columnDefaults:   Array!{u32}
    traits:           Array!{StyleTraits}
    budget:           u64     // The bytes that the rows, cells, texts and drawings may take.
    modelBytes:       u64
    paintedColumns:   bool            // A column default of the sheet paints its blank cells.
    onlySheet:        string = ""     // The sheet to read, or empty to read them all.
    rowLimit:         u64    = Swag.U64.Max
    rowDefault:       u32    = Swag.U32.Max
    rowIndex:         u32
    columnIndex:      u32
    columnDefinition: u32
    rowRepeat:        u32    = 1
    cellRepeat:       u32    = 1
    spanColumns:      u32    = 1
    spanRows:         u32    = 1
    value:            String
    kind:             String
    paragraphs:       u32
    paragraphStart:   u64
    inParagraph:      bool
    covered:          bool
    inheritColumns:   bool
    cellPresent:      bool
    emptyRows:        Array!{EmptyRows}
    rowOmitted:       u64
    rowBytes:         u64
    late drawings:    *DrawingReader
    note:             Xlsx.WorksheetNote
    noteDepth:        u64    = Swag.U64.Max
    noteField:        u32     // 1 while reading the author, 2 while reading a paragraph.
    chartColumns:     u32
    rowHasChart:      bool
    rules:            RuleReader
    validation:       String     // The validation of the current cell.
}

private impl Reader
{
    // Counts memory before it is allocated, so repeated cells cannot expand past the budget.
    mtd charge(count, size: u64) fail
    {
        if count > (.budget - .modelBytes) / size
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        .modelBytes += count * size
    }

    mtd const traitsOf(style: u32)->StyleTraits
    {
        if style < .traits.count
        {
            return .traits[style]
        }

        return {limited: .styles.cells.look(style).limited}
    }

    mtd beginSheet(token: *const Package.Token) fail
    {
        .sheet = {}
        .emptyRows.clear()
        .sheet.name = token.attribute("name") orelse ""
        if .sheet.name.isEmpty() or .sheet.name.count > 1024
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let geometry = .styles.geometry(token.attribute("style-name") orelse "", "table")
        .sheet.hidden           = geometry.display == .Off or token.attribute("display") == "false"
        .sheet.simplifiedStyles = geometry.look.limited
        .rowIndex               = 0
        .chartColumns           = 0
        .columnDefinition       = 0
        .paintedColumns         = false
        .columnDefaults.clear()
        .columnDefaults.resize(CalcColumnCount)
        .sheet.columns.resize(CalcColumnCount)
    }

    mtd column(token: *const Package.Token) fail
    {
        let count = try repeatCount(token, "number-columns-repeated", CalcColumnCount)
        if .columnDefinition > CalcColumnCount - count
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let geometry  = .styles.geometry(token.attribute("style-name") orelse "", "table-column")
        let cellStyle = .styles.cellId(token.attribute("default-cell-style-name") orelse "")
        let next      = .columnDefinition + count
        let last      = Math.min(next, cast(u32, .sheet.columns.count))
        while .columnDefinition < last
        {
            let item = ref .sheet.columns[.columnDefinition]
            if geometry.width >= 0
            {
                item.width    = geometry.width
                item.authored = true
            }

            item.hidden = token.attribute("visibility") == "collapse" or
                          token.attribute("visibility") == "filter" or
                          item.width == 0
            item.style        = cellStyle == Swag.U32.Max ? 0 : cellStyle
            .columnDefaults[.columnDefinition] = cellStyle
            .columnDefinition += 1
        }

        // Blank cells take the look of their column default.
        let traits = .traitsOf(cellStyle)
        .paintedColumns         = .paintedColumns or traits.paints
        .sheet.simplifiedStyles = .sheet.simplifiedStyles or traits.limited
        .columnDefinition       = next
        .sheet.simplifiedStyles = .sheet.simplifiedStyles or geometry.look.limited
    }

    mtd beginRow(token: *const Package.Token) fail
    {
        .rowRepeat = try repeatCount(token, "number-rows-repeated", CalcRowCount)
        if .rowIndex > CalcRowCount - .rowRepeat
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .row         = {}
        .rowOmitted  = 0
        .rowBytes    = 0
        .rowHasChart = false
        .row.index   = .rowIndex
        let geometry = .styles.geometry(token.attribute("style-name") orelse "", "table-row")
        .row.height = geometry.height >= 0 ? geometry.height : .sheet.defaultRowHeight
        .row.hidden = token.attribute("visibility") == "collapse" or
                      token.attribute("visibility") == "filter" or
                      .row.height == 0
        .rowDefault = .styles.cellId(token.attribute("default-cell-style-name") orelse "")
        if token.attribute("default-cell-style-name") == null
        {
            .rowDefault = Swag.U32.Max
        }

        .row.defaultStyle = .rowDefault

        .columnIndex = 0
        .sheet.simplifiedStyles = .sheet.simplifiedStyles or geometry.look.limited
    }

    mtd beginCell(token: *const Package.Token) fail
    {
        .cellRepeat = try repeatCount(token, "number-columns-repeated", CalcColumnCount)
        .validation = token.attribute("content-validation-name") orelse ""
        if .columnIndex > CalcColumnCount - .cellRepeat
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .covered     = token.isElement("covered-table-cell")
        .cell        = {}
        .cell.column = .columnIndex
        let styleName = token.attribute("style-name")
        .inheritColumns = not styleName and .rowDefault == Swag.U32.Max
        .cell.style     = styleName ? .styles.cellId(styleName) : .rowDefault
        if not styleName and .cell.style == Swag.U32.Max
        {
            .cell.style = .columnIndex < CalcColumnCount ? .columnDefaults[.columnIndex] : 0
        }

        .cellText.clear()
        .cellFormula  = token.attribute("formula") orelse ""
        .kind         = token.attribute("value-type") orelse ""
        .value        = token.attribute("string-value") orelse token.attribute("value") orelse token.attribute("date-value") orelse token.attribute("time-value") orelse token.attribute("boolean-value") orelse ""
        .cell.numeric = .kind == "float" or
                        .kind == "currency" or
                        .kind == "percentage" or
                        .kind == "date" or
                        .kind == "time"
        .cell.boolean = .kind == "boolean"
        .cell.error   = token.attribute("calcext:value-type") == "error"
        .spanColumns  = try repeatCount(token, "number-columns-spanned", CalcColumnCount)
        .spanRows     = try repeatCount(token, "number-rows-spanned", CalcRowCount)
        .paragraphs   = 0
        .inParagraph  = false
        .cellPresent  = true
    }

    mtd finishCell() fail
    {
        if not .paragraphs
        {
            .cellText = .value
            if .kind == "boolean"
            {
                .cellText = .value == "true" or .value == "1" ? Xlsx.texts().ui_True : Xlsx.texts().ui_False
            }
        }

        if .cellText.isEmpty() and not .cellFormula.isEmpty()
        {
            .cellText = .cellFormula
        }

        if .cellText.count > 1024 * 1024 or .cellFormula.count > 64 * 1024
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        // The rules compare the saved value; the cell keeps the text that the file shows for it.
        if .cell.numeric
        {
            .cell.number = catch StrConv.toF64(spreadsheetSerial(.kind, .value)) orelse Swag.F64.NaN
        }
        else if .cell.boolean
        {
            .cell.number = .value == "true" or .value == "1" ? 1 : 0
        }

        .noteRules()
        let content = not .cellText.isEmpty() or not .cellFormula.isEmpty() or .spanColumns > 1 or .spanRows > 1
        let traits  = .traitsOf(.cell.style)
        if not .covered
        {
            if content and
               (.columnIndex >= CalcColumnCount or
                .spanColumns > CalcColumnCount - .columnIndex or
                .spanRows > CalcRowCount - .rowIndex)
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            if (.spanColumns > 1 or .spanRows > 1) and (.cellRepeat > 1 or .rowRepeat > 1)
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            try .charge(.cellText.count + .cellFormula.count, 1)
            .cell.text    = .sheet.storeCellString(.cellText)
            .cell.formula = .sheet.storeCellString(.cellFormula)
            if not .inheritColumns
            {
                .sheet.simplifiedStyles = .sheet.simplifiedStyles or traits.limited
            }

            // Producers close every row with blank cells up to the last column. They add nothing
            // unless they paint, or hide a painted default.
            let rowPaints = .rowDefault != Swag.U32.Max ? .traitsOf(.rowDefault).paints : .paintedColumns
            let count     = content or (not .inheritColumns and (traits.paints or rowPaints)) ? .cellRepeat : 0
            for offset in count
            {
                var item = .cell
                item.column += offset
                if .inheritColumns
                {
                    item.style = .columnDefaults[item.column]
                }

                // A blank cell that only repeats its row or column default is painted from that default.
                // An explicit blank cell is kept when it paints or hides the painted default behind it.
                let fallback  = .rowDefault != Swag.U32.Max ? .rowDefault : .columnDefaults[item.column]
                let inherited = item.style == fallback
                if content or (not inherited and (traits.paints or .traitsOf(fallback).paints))
                {
                    var formatted = false
                    if not .paragraphs and .cell.numeric and not .value.isEmpty()
                    {
                        // Calc recomputes the display text from the number style when no saved text exists.
                        let code   = item.style < .styles.formats.count ? .styles.formats[item.style] : String{}
                        let serial = spreadsheetSerial(.kind, .value)
                        if not code.isEmpty() and not serial.isEmpty()
                        {
                            let shown = Xlsx.NumberFormat{code}.format(serial)
                            if not shown.omitted
                            {
                                item.text = .sheet.storeCellString(shown.text)
                                formatted = true
                            }
                        }
                    }

                    let cost = item.text.count * 6 + item.formula.count + 80
                    .rowBytes += cost
                    .row.cells.add(item)
                    if not .paragraphs and .cell.numeric and not .value.isEmpty() and not formatted
                    {
                        .rowOmitted += 1
                    }
                }
            }

            if .spanColumns > 1 or .spanRows > 1
            {
                let first = Xlsx.Address{.rowIndex, .columnIndex}
                let last  = Xlsx.Address{.rowIndex + .spanRows - 1, .columnIndex + .spanColumns - 1}
                try .charge(1, #sizeof(Xlsx.MergedCells))
                .sheet.merges.add(Xlsx.MergedCells{first, last})
                .sheet.rowCount = Math.max(.sheet.rowCount, last.row + 1)
            }
        }

        .columnIndex += .cellRepeat
        .cellPresent = false
    }

    // Keeps the validation and the conditional style of the current cells, blank ones included.
    mtd noteRules()
    {
        if not .inheritColumns
        {
            .rules.noteCells({.rowIndex, .columnIndex}, .rowRepeat, .cellRepeat, .cell.style, .validation)
            return
        }

        .rules.noteCells({.rowIndex, .columnIndex}, .rowRepeat, .cellRepeat, Swag.U32.Max, .validation)
        if .styles.hasConditions
        {
            let end    = .columnIndex + .cellRepeat
            var column = .columnIndex
            while column < end
            {
                let first = column
                let style = .columnDefaults[column]
                while column < end and .columnDefaults[column] == style
                {
                    column += 1
                }

                .rules.noteCells({.rowIndex, first}, .rowRepeat, column - first, style, "")
            }
        }
    }

    mtd finishRow() fail
    {
        // Producers append vast empty repeated tails. Advance their address without allocating them.
        if not .row.cells.isEmpty() or .rowHasChart
        {
            // Interior empty geometry matters; a producer's unused trailing rows do not.
            for run in .emptyRows
            {
                try .charge(run.count, #sizeof(Xlsx.Row))
                for offset in run.count
                {
                    var item = run.row
                    item.index += offset
                    .sheet.rows.add(item)
                }

                .sheet.hiddenRanges = .sheet.hiddenRanges or run.row.hidden
            }

            .emptyRows.clear()
            try .charge(.rowRepeat, #sizeof(Xlsx.Row) + .row.cells.count * #sizeof(Xlsx.Cell))
            for offset in .rowRepeat
            {
                var row = .row
                row.index += offset
                .sheet.hiddenRanges = .sheet.hiddenRanges or row.hidden
                .sheet.rows.add(row)
            }

            .sheet.cells        += .row.cells.count * .rowRepeat
            .sheet.readingBytes += .rowBytes * .rowRepeat

            .sheet.rowCount       = Math.max(.sheet.rowCount, .rowIndex + .rowRepeat)
            .sheet.omittedFormats += .rowOmitted * .rowRepeat
        }
        else if .row.hidden or
                Math.abs(.row.height - .sheet.defaultRowHeight) > 0.05 or
                (.row.defaultStyle != Swag.U32.Max and .row.defaultStyle != 0)
        {
            .emptyRows.add(EmptyRows{.row, .rowRepeat})
        }

        .rowIndex += .rowRepeat
    }

    mtd finishSheet() fail
    {
        var columns = Math.max(1_u32, .chartColumns)
        for ref row in .sheet.rows
        {
            for ref cell in row.cells
            {
                columns = Math.max(columns, cell.column + 1)
            }
        }

        for range in .sheet.merges
        {
            columns = Math.max(columns, range.last.column + 1)
        }

        .sheet.columns.resize(columns)
        try .sheet.indexMerges()
        for column in .sheet.columns
        {
            .sheet.hiddenRanges = .sheet.hiddenRanges or column.hidden
        }

        for ref row in .sheet.rows
        {
            for ref cell in row.cells where not .sheet.columns[cell.column].authored and
                                            cast(f32, cell.text.count) * 8 + 16 > .sheet.columns[cell.column].width and
                                            .sheet.columns[cell.column].width < 360
            {
                var characters = 0_u64
                Utf8.visitRunes(cell.text)
                { characters += 1 }
                .sheet.columns[cell.column].width = Math.max(.sheet.columns[cell.column].width, Math.min(cast(f32, characters) * 8 + 16, 360))
            }
        }

        for range, index in .sheet.merges
        {
            var row = .sheet.findRow(range.first.row)
            while row < .sheet.rows.count and .sheet.rows[row].index <= range.last.row
            {
                for ref cell in .sheet.rows[row].cells where cell.column >= range.first.column and cell.column <= range.last.column
                {
                    cell.merge   = cast(u32, index)
                    cell.covered = .sheet.rows[row].index != range.first.row or cell.column != range.first.column
                }

                row += 1
            }
        }

        .sheet.rowCount = Math.max(.sheet.rowCount, 1)
        .workbook.cells += .sheet.cells
        .workbook.omittedFormats += .sheet.omittedFormats
        if .sheet.hidden
        {
            .workbook.hiddenSheets += 1
        }

        .rules.finishSheet(.sheet.name)
        .workbook.sheets.add(#move .sheet)
        if .workbook.sheets.count > 200
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }
    }

    // Reads one drawing with its group, and advances the scanner past it. A drawing of a repeated cell has no
    // single place and is left out.
    mtd readDrawing(scan: *Package.Scanner, first: *const Package.Token, onSheet: bool)
    {
        let body    = drawingSource(scan, first)
        let allowed = onSheet or (.rowRepeat == 1 and .cellRepeat == 1 and .columnIndex < CalcColumnCount)
        if not .parts or not allowed
        {
            .sheet.simplifiedStyles = true
            return
        }

        let place = onSheet ? DrawingPlace{onSheet: true} : DrawingPlace{cell: {.rowIndex, .columnIndex}}
        var pictures: Array!{Xlsx.WorksheetPicture}
        .drawings.read(first, body, place, .parts, ref pictures)
        for index in pictures.count
        {
            let picture = ref pictures[index]
            let bytes   = picture.chart.retainedBytes() + picture.shape.readingBytes() + #sizeof(Xlsx.WorksheetPicture)
            if bytes > .budget - .modelBytes
            {
                .drawings.limited = true
                break
            }

            .modelBytes         += bytes
            .sheet.readingBytes += bytes
            if not onSheet
            {
                .chartColumns = Math.max(.chartColumns, .columnIndex + 1, picture.lastColumn() + 1)
                .rowHasChart  = true
            }

            .sheet.pictures.add(#move pictures[index])
        }

        .sheet.simplifiedStyles = .sheet.simplifiedStyles or .drawings.limited
        .drawings.limited       = false
    }

    // Reads one element that states rules, choices, names or sparklines, and advances the scanner past it.
    mtd readRules(scan: *Package.Scanner, first: *const Package.Token, onSheet: bool)->bool
    {
        if first.isElement("named-expressions")
        {
            .rules.readNames(drawingSource(scan, first), onSheet ? .workbook.sheets.count : Swag.U64.Max)
            return true
        }

        if not onSheet
        {
            if first.isElement("content-validations")
            {
                .rules.readValidations(drawingSource(scan, first))
                return true
            }

            return false
        }

        if first.isElement("conditional-formats")
        {
            .rules.readFormats(drawingSource(scan, first), .sheet.name)
            return true
        }

        if first.isElement("sparkline-groups")
        {
            // A sparkline can stand in a cell that the sheet saves as blank.
            let needed = .rules.readSparklines(drawingSource(scan, first), .sheet.name)
            .chartColumns   = Math.max(.chartColumns, needed.columns)
            .sheet.rowCount = Math.max(.sheet.rowCount, needed.rows)
            return true
        }

        return false
    }

    mtd read(source: string)->Xlsx.Workbook fail
    {
        var scan        = Package.Scanner.create(source)
        var token: Package.Token
        var depth       = 0_u64
        var spreadsheet = Swag.U64.Max
        var table       = Swag.U64.Max
        var row         = Swag.U64.Max
        var skip        = Swag.U64.Max
        for ref look in .styles.cells.styles
        {
            .traits.add(StyleTraits{look.fill != 0 or look.hasBorder(), look.limited})
        }

        var shapes = Swag.U64.Max     // The sheet-level shapes, which Calc anchors to the sheet instead of a cell.
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                depth += 1
                if .noteDepth != Swag.U64.Max
                {
                    if token.isElement("creator")
                    {
                        .noteField = 1
                    }
                    else if token.isElement("p")
                    {
                        if not .note.text.isEmpty()
                        {
                            .note.text += "\n"
                        }

                        .noteField = 2
                    }
                    else
                    {
                        .noteField = 0
                    }
                }

                if token.isElement("spreadsheet")
                {
                    spreadsheet = depth
                }
                else if skip == Swag.U64.Max and spreadsheet != Swag.U64.Max
                {
                    if token.isElement("shapes") and
                       table != Swag.U64.Max and
                       row == Swag.U64.Max and
                       not token.empty
                    {
                        shapes = depth
                    }
                    else if isDrawing(ref token) and
                            table != Swag.U64.Max and
                            ((shapes != Swag.U64.Max and depth == shapes + 1) or (row != Swag.U64.Max and .cellPresent))
                    {
                        .readDrawing(ref scan, ref token, onSheet: shapes != Swag.U64.Max)
                        depth -= 1
                        continue
                    }
                    else if row == Swag.U64.Max and .readRules(ref scan, ref token, onSheet: table != Swag.U64.Max)
                    {
                        depth -= 1
                        continue
                    }
                    else if token.isElement("annotation") or
                            token.isElement("scripts") or
                            token.isElement("tracked-changes") or
                            token.isElement("forms") or
                            token.isElement("shapes")
                    {
                        skip = depth
                        if token.isElement("annotation") and
                           .cellPresent and
                           not token.empty
                        {
                            // The note stays outside the cell's displayed value, beside its address.
                            .noteDepth    = depth
                            .noteField    = 0
                            .note         = {}
                            .note.address = {.rowIndex, .columnIndex}
                        }
                        else if table != Swag.U64.Max and not token.empty
                        {
                            // Calc writes an empty `forms` element for a sheet without controls.
                            .sheet.simplifiedStyles = true
                        }
                    }
                    else if token.isElement("table")
                    {
                        if table != Swag.U64.Max
                        {
                            fail Errors.UnsupportedFormatError{texts().err_Invalid}
                        }

                        if .onlySheet.count and token.attribute("name") != .onlySheet
                        {
                            skip = depth
                        }
                        else
                        {
                            try .beginSheet(ref token)
                            table = depth
                        }
                    }
                    else if table != Swag.U64.Max
                    {
                        if token.isElement("table-column")
                        {
                            try .column(ref token)
                        }
                        else if token.isElement("table-row")
                        {
                            row = depth
                            try .beginRow(ref token)
                        }
                        else if row != Swag.U64.Max
                        {
                            if token.isElement("table-cell") or token.isElement("covered-table-cell")
                            {
                                try .beginCell(ref token)
                            }
                            else if .cellPresent
                            {
                                if token.isElement("p")
                                {
                                    if .paragraphs
                                    {
                                        .cellText += "\n"
                                    }

                                    .paragraphs     += 1
                                    .inParagraph    = true
                                    .paragraphStart = .cellText.count
                                }
                                else if token.isElement("line-break")
                                {
                                    .cellText += "\n"
                                }
                                else if token.isElement("tab")
                                {
                                    .cellText += "\t"
                                }
                                else if token.isElement("s")
                                {
                                    let count = try repeatCount(ref token, "c", 8192)
                                    for count
                                    {
                                        .cellText += " "
                                    }
                                }
                            }
                        }
                    }
                }
            }
            else if token.kind == .Text and .noteDepth != Swag.U64.Max
            {
                if .noteField == 1 and .note.author.count < 256
                {
                    .note.author += token.text
                }
                else if .noteField == 2 and .note.text.count < 64 * 1024
                {
                    .note.text += token.text
                }
            }
            else if token.kind == .Text and
                    .cellPresent and
                    .inParagraph and
                    skip == Swag.U64.Max
            {
                // A carriage return that opens a later paragraph duplicates the paragraph break.
                var text = token.text.toString()
                if .paragraphs > 1 and
                   .cellText.count == .paragraphStart and
                   text.count and
                   text[0] == '\r'_u8
                {
                    let prefix = text.count > 1 and text[1] == '\n'_u8 ? 2_u64 : 1_u64
                    text = prefix < text.count ? text[prefix to] : ""
                }

                .cellText += text
            }

            if .cellText.count > 1024 * 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            if token.kind == .End or token.empty
            {
                if .noteDepth != Swag.U64.Max
                {
                    .noteField = 0
                    if .noteDepth == depth
                    {
                        if .sheet.notes.count < 4096 and not .note.text.isEmpty()
                        {
                            .sheet.notes.add(#move .note)
                        }

                        .noteDepth = Swag.U64.Max
                    }
                }

                if skip == depth
                {
                    skip = Swag.U64.Max
                }
                else if skip == Swag.U64.Max and table != Swag.U64.Max
                {
                    if token.isElement("p")
                    {
                        .inParagraph = false
                    }
                    else if token.isElement("table-cell") or token.isElement("covered-table-cell")
                    {
                        try .finishCell()
                    }
                    else if token.isElement("table-row")
                    {
                        try .finishRow()
                        row = Swag.U64.Max
                        if .sheet.rows.count >= .rowLimit
                        {
                            try .finishSheet()
                            return #move .workbook
                        }

                        if Swag.isCancelled()
                        {
                            fail Xlsx.WorksheetCancelledError{}
                        }
                    }
                    else if token.isElement("table")
                    {
                        try .finishSheet()
                        table = Swag.U64.Max
                    }
                }

                if shapes == depth
                {
                    shapes = Swag.U64.Max
                }

                if spreadsheet == depth
                {
                    spreadsheet = Swag.U64.Max
                }

                depth -= 1
            }
        }

        if scan.damaged or .workbook.sheets.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .rules.bind(ref .workbook)
        return #move .workbook
    }
}

// Returns the part before the document body, which holds the automatic styles.
private func contentHead(source: string)->string
{
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("body")
        {
            return source[0 until token.nameStart - 1]
        }
    }

    return source
}

private func readStyles(common, content: string)->Styles fail
{
    var styles: #returntype
    try styles.read(common)
    try styles.read(contentHead(content))
    styles.finish()
    return styles
}

private func readWorkbook(parts: *const Package.PartReader, common, content, settings: string, onlySheet = "", rowLimit = Swag.U64.Max)->Xlsx.Workbook fail
{
    var styles   = try readStyles(common, content)
    var drawings = DrawingReader{common: common, content: content}
    var reader: Reader
    reader.styles       = ref styles
    reader.rules.styles = ref styles
    reader.drawings     = ref drawings
    reader.parts        = parts
    reader.budget       = Package.documentMarkupLimit()
    reader.onlySheet    = onlySheet
    reader.rowLimit     = rowLimit
    var result = try reader.read(content)
    result.styles = #move styles.cells
    readViewSettings(ref result, settings)
    return result
}

// Publishes the first rows of the sheet that opens. `content` is not validated yet, so a sheet that
// does not read cleanly publishes nothing.
private func publishFirstRows(parts: *const Package.PartReader, common, content, settings: string, publish: Xlsx.PublishFirstRows) fail
{
    var preview = try readWorkbook(parts, common, content, settings, activeTableName(settings), PreviewRows)
    let sheet   = ref preview.sheets[0]
    if sheet.hidden or
       sheet.rows.count < PreviewRows or
       sheet.savedView.topLeft != Xlsx.UnsetWorksheetAddress
    {
        return
    }

    publish(ref preview)
}

// Uses saved display strings and cached values; formulas, links and macros are never evaluated.
func load(fileName: string, publish: maybe Xlsx.PublishFirstRows = null)->Xlsx.Workbook fail
{
    let archive  = try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.spreadsheet", texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
    let parts    = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let content  = try parts.rawText("content.xml", required: true, limit: Package.documentMarkupLimit())
    let common   = try parts.text("styles.xml", required: false, limit: 8 * 1024 * 1024)
    let settings = try parts.text("settings.xml", required: false, limit: 2 * 1024 * 1024)
    if publish and content.count > PreviewPartBytes
    {
        discard catch publishFirstRows(ref parts, common, content, settings, publish)
    }

    try Package.validatePartXml(content, parts.invalidMessage, parts.tooLargeMessage)
    var result = try readWorkbook(ref parts, common, content, settings)
    result.properties = Package.DocumentProperties.read(fileName, ref archive)
    return result
}

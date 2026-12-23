#global internal
#global namespace Viewers.Xlsx

using Core

const WorksheetColumnCount = 16_384

enum FormulaCache: u8
{
    None
    Missing
    Saved
}

struct Cell
{
    text:         string = ""     // Borrowed from the owning sheet.
    formula:      string = ""     // Borrowed from the owning sheet.
    number:       f64
    column:       u32
    style:        u32
    merge:        u32    = Swag.U32.Max
    numeric:      bool
    boolean:      bool
    covered:      bool
    calendarDate: bool
    general:      bool
    error:        bool
    formulaCache: FormulaCache
    accounting:   AccountingSpacing
}

struct Row
{
    index:        u32
    height:       f32 = 20
    hidden:       bool
    autoHeight:   bool     // The producer stored no height; readers fit the row to its text.
    defaultStyle: u32 = Swag.U32.Max
    fit:          u32 = Swag.U32.Max     // The entry of `Sheet.rowFits` that decides an automatic height.
    wrappedLines: u32     // The estimated lines of wrapped text, or 0 when every text takes one line.
    cells:        Array!{Cell}
}

// The cell styles that decide the automatic height of the rows that share them.
struct RowFit
{
    styles: Array!{u32}
    table:  u32     // One more than the index of the structured table that covers the row, or 0.
}

struct Column
{
    width:    f32 = 64
    hidden:   bool
    authored: bool
    style:    u32
}

struct Address
{
    row:    u32
    column: u32
}

// A worksheet name in an A1 reference can escape an apostrophe by doubling it.
func decodeWorksheetName(qualifier: string)->String fail
{
    var name: #returntype
    if not qualifier.count
    {
        fail Errors.InvalidFormatError{}
    }

    if qualifier[0] != '\''_u8
    {
        if Utf8.contains(qualifier, '\''_rune) or Utf8.contains(qualifier, '!'_rune)
        {
            fail Errors.InvalidFormatError{}
        }

        return String.from(qualifier)
    }

    if qualifier.count < 3 or qualifier[qualifier.count - 1] != '\''_u8
    {
        fail Errors.InvalidFormatError{}
    }

    var at  = 1_u64
    let end = qualifier.count - 1
    while at < end
    {
        let byte = qualifier[at]
        at += 1
        if byte == '\''_u8
        {
            if at == end or qualifier[at] != '\''_u8
            {
                fail Errors.InvalidFormatError{}
            }

            at += 1
        }

        name += byte
    }

    return name
}

impl Address
{
    func parse(reference: string)->Address fail
    {
        var result: #returntype
        var at     = 0_u64
        var column = 0_u32
        while at < reference.count and reference[at] >= 'A'_u8 and reference[at] <= 'Z'_u8
        {
            column = column * 26 + reference[at] - 'A'_u8 + 1
            if column > WorksheetColumnCount
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            at += 1
        }

        if not column or at == reference.count
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var row = 0_u32
        while at < reference.count
        {
            let byte = reference[at]
            if byte < '0'_u8 or byte > '9'_u8
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            row = row * 10 + byte - '0'_u8
            if row > 1_048_576
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            at += 1
        }

        if not row
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        result.row    = row - 1
        result.column = column - 1
        return result
    }

    mtd const label()->String
    {
        var result = columnName(.column)
        result += Format.toString("%", .row + 1)
        return result
    }
}

struct MergedCells
{
    first: Address
    last:  Address
}

func columnName(column: u32)->String
{
    var result: String
    var remaining = cast(u64, column) + 1
    while remaining
    {
        remaining -= 1
        result.insert(0, 'A'_u8 + cast(u8, remaining % 26))
        remaining /= 26
    }

    return result
}

// Sparse authored rows retain their addresses; empty gaps do not become allocated cell arrays.
struct Sheet
{
    name:                   String
    rows:                   Array!{Row}
    columns:                Array!{Column}
    merges:                 Array!{MergedCells}
    mergeLastRows:          Array!{u32}
    pictures:               Array!{WorksheetPicture}
    notes:                  Array!{WorksheetNote}
    hyperlinks:             Array!{WorksheetHyperlink}
    dataBars:               Array!{DataBar}
    sparklines:             Array!{Sparkline}
    sparklineGroups:        Array!{SparklineGroup}
    visualRules:            Array!{VisualRule}
    hasDifferentialStyles:  bool
    hasNamedStyles:         bool
    pivots:                 Array!{SavedPivot}
    pivotBaseRows:          u32
    pivotExtraRows:         Array!{u32}
    autoFilter:             WorksheetFilter
    tableFilters:           Array!{WorksheetFilter}
    structuredTables:       Array!{StructuredTable}
    validationLists:        Array!{ValidationList}
    printSettings:          WorksheetPrintSettings
    richCells:              Array!{RichCellReference}
    viewerRichText:         Array!{CellRichText}
    referenceOnly:          bool
    referenceRanges:        Array!{WorksheetVector}
    referenceHiddenColumns: HashSet!{u32}
    cacheBytes:             u64
    cacheAccess:            u64
    defaultRowHeight:       f32  = 20
    rowCount:               u32
    cells:                  u64
    readingBytes:           u64
    simplifiedStyles:       bool
    omittedDrawings:        u64
    simplifiedDrawings:     bool     // A shape, picture or group is drawn without part of its look.
    showGridLines:          bool = true
    savedView:              SavedWorksheetView
    zoom:                   u32  = 100     // Saved view scale in percent; the grid scales its geometry by it.
    omittedFormats:         u64
    hidden:                 bool
    chartSheet:             bool
    hiddenRanges:           bool
    frozenRows:             u32
    frozenColumns:          u32
    freeSplit:              FreeSplit
    rowFits:                Array!{RowFit}
    private cellStrings          = ConcatBuffer{granularity: 64 * 1024}
}

impl Sheet
{
    // Appends text to stable sheet-owned storage and returns a borrow for a cell.
    mtd storeCellString(value: string)->string
    {
        if not value.count
        {
            return ""
        }

        let storage = .cellStrings.reserveInPlace(value.count)
        Memory.copy(storage, value.buffer, value.count)
        return Swag.makeString(storage, value.count)
    }

    // Groups the rows whose automatic height depends on the same cell styles, so the grid measures
    // each group once instead of visiting every cell. The loading worker calls it once the sheet is
    // complete. A row left out is measured by itself.
    mtd indexRowFits(styles: *const CellStyles)
    {
        const FitLimit = 256_u64
        var fit: RowFit
        var recent = 0_u64
        for ref row in .rows
        {
            row.fit = Swag.U32.Max
            row.wrappedLines = 0
            if not row.autoHeight or row.cells.isEmpty() or not .tableOfRow(row.index, ref fit.table)
            {
                continue
            }

            fit.styles.clear()
            var merged = false
            for ref cell in row.cells where cell.text.count and cell.column < .columns.count
            {
                merged = merged or cell.merge != Swag.U32.Max
                if fit.styles.isEmpty() or (fit.styles.back() != cell.style and not fit.styles.contains(cell.style))
                {
                    fit.styles.add(cell.style)
                }
            }

            if merged
            {
                continue
            }

            var match = Swag.U64.Max
            for offset in .rowFits.count
            {
                let index = (recent + offset) % .rowFits.count
                let known = ref .rowFits[index]
                if known.table == fit.table and Slice.equals(known.styles.toSlice(), fit.styles.toSlice())
                {
                    match = index
                    break
                }
            }

            if match == Swag.U64.Max
            {
                if .rowFits.count == FitLimit
                {
                    continue
                }

                match = .rowFits.count
                .rowFits.add(fit)
            }

            recent  = match
            row.fit = cast(u32, match)
            row.wrappedLines = .estimateWrappedLines(row, styles)
        }
    }

    // A row at the edge of a structured table, or inside a pivot table, has a look of its own.
    private mtd const tableOfRow(index: u32, table: *u32)->bool
    {
        deref table = 0
        if not .hasNamedStyles
        {
            return true
        }

        for ref item, position in .structuredTables where index >= item.range.first.row and index <= item.range.last.row
        {
            if index <= item.range.first.row + 1 or index == item.range.last.row
            {
                return false
            }

            deref table = cast(u32, position) + 1
        }

        for ref pivot in .pivots where index >= pivot.range.first.row and index <= pivot.range.last.row
        {
            return false
        }

        return true
    }

    // No glyph advance exceeds the font size, so a text that fits by that bound takes one line.
    private mtd const estimateWrappedLines(row: *const Row, styles: *const CellStyles)->u32
    {
        var lines = 0_u32
        for ref cell in row.cells where cell.text.count and cell.column < .columns.count
        {
            let look = styles.look(cell.style)
            if not look.alignment.wrap or look.alignment.rotation
            {
                continue
            }

            let width   = Math.max(.columns[cell.column].width - 6 - cast(f32, look.alignment.indent) * 6, 1)
            let advance = look.font.size * 4 / 3
            if cast(f32, cell.text.count) * advance * 1.25 <= width and not Utf8.contains(cell.text, '\n'_rune)
            {
                continue
            }

            lines = Math.max(lines, cast(u32, Math.min(cast(f32, cell.text.count) * advance * 0.5 / width, 400)) + 1)
        }

        return lines
    }

    mtd const details()->String
    {
        if .chartSheet
        {
            return .pictures.isEmpty() ? texts().ui_ChartSheetUnavailable : texts().ui_ChartSheet
        }

        var result = Format.toString(.cells == 1 ? texts().ui_Cell : texts().ui_Cells, .cells)
        if .omittedFormats
        {
            result += Format.toString(texts().ui_FormatsOmitted, .omittedFormats)
        }

        if .simplifiedStyles
        {
            result += texts().ui_StylesSimplified
        }

        if .omittedDrawings
        {
            result += .omittedDrawings == 1 ? String.from(texts().ui_OneDrawingOmitted) : Format.toString(texts().ui_DrawingsOmitted, .omittedDrawings)
        }

        if .simplifiedDrawings
        {
            result += texts().ui_DrawingsSimplified
        }

        return result
    }

    mtd const findRow(index: u32)->u64
    {
        var first = 0_u64
        var last  = .rows.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .rows[middle].index < index
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return first
    }

    mtd const styleAt(address: Address)->u32
    {
        if let cell = .cellAt(address)
        {
            return cell.style
        }

        let index = .findRow(address.row)
        if index < .rows.count and
           .rows[index].index == address.row and
           .rows[index].defaultStyle != Swag.U32.Max
        {
            return .rows[index].defaultStyle
        }

        return .columns[address.column].style
    }

    mtd const cellAt(address: Address)->maybe *const Cell
    {
        let row = .findRow(address.row)
        if row >= .rows.count or .rows[row].index != address.row
        {
            return null
        }

        for ref cell in .rows[row].cells where cell.column == address.column
        {
            return cell
        }

        return null
    }

    // Reflow builds an HTML document in memory. The grid paints only the visible rows.
    mtd const canReadAsText()->bool => not .chartSheet and .readingBytes <= 32 * 1024 * 1024

    // A theme-aware reflow remains available when the authored grid is not the desired reading mode.
    mtd const readingHtml(includeHidden = false, richText: [..] const CellRichText = [])->String
    {
        var html: String = "<html><body>"
        if .omittedFormats
        {
            html += "<p><small>"
            Package.appendHtmlEscaped(ref html, texts().ui_FormatNotice)
            html += "</small></p>"
        }

        html += "<h2>"
        Package.appendHtmlEscaped(ref html, .name)
        html += "</h2><table><tr><th></th>"
        for column, index in .columns where includeHidden or not column.hidden
        {
            html += "<th>"
            html += columnName(cast(u32, index))
            html += "</th>"
        }

        html += "</tr>"
        for ref row in .rows where (includeHidden or not row.hidden) and .acceptsFilteredRow(row.index, row)
        {
            html += Format.toString("<tr><th style=\"padding-right:8px\">%</th>", row.index + 1)
            var nextColumn = 0_u32
            for cell in row.cells
            {
                while nextColumn < cell.column
                {
                    if includeHidden or not .columns[nextColumn].hidden
                    {
                        html += "<td></td>"
                    }

                    nextColumn += 1
                }

                nextColumn = cell.column + 1
                if not includeHidden and .columns[cell.column].hidden
                {
                    continue
                }

                html += cell.numeric ? "<td style=\"text-align:right;padding-right:8px\">" : "<td>"
                let rich = .richCellIndex({row.index, cell.column})
                if rich < richText.count
                {
                    richText[rich].appendHtml(ref html, cell.text)
                }
                else
                {
                    Package.appendHtmlEscaped(ref html, cell.text)
                }

                html += "</td>"
            }

            html += "</tr>"
        }

        html += "</table></body></html>"
        return html
    }
}

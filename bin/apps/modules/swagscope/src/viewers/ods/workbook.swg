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
    columnDefaults:   [512] u32
    rowDefault:       u32 = Swag.U32.Max
    rowIndex:         u32
    columnIndex:      u32
    columnDefinition: u32
    rowRepeat:        u32 = 1
    cellRepeat:       u32 = 1
    spanColumns:      u32 = 1
    spanRows:         u32 = 1
    value:            String
    kind:             String
    paragraphs:       u32
    paragraphStart:   u64
    inParagraph:      bool
    covered:          bool
    inheritColumns:   bool
    cellPresent:      bool
    readingBytes:     u64
    emptyRows:        Array!{EmptyRows}
    rowOmitted:       u64
    rowBytes:         u64
    chartAttempts:    u32
    note:             Xlsx.WorksheetNote
    noteDepth:        u64 = Swag.U64.Max
    noteField:        u32     // 1 while reading the author, 2 while reading a paragraph.
    chartColumns:     u32
    rowHasChart:      bool
    thumbnail:        bool
}

private impl Reader
{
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
        for index in 512
        {
            .columnDefaults[index] = 0
        }

        .sheet.columns.resize(.thumbnail ? Xlsx.ThumbnailColumns : 512)
    }

    mtd column(token: *const Package.Token) fail
    {
        let count = try repeatCount(token, "number-columns-repeated", 16384)
        if .columnDefinition > 16384 - count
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

        .columnDefinition       = next
        .sheet.simplifiedStyles = .sheet.simplifiedStyles or geometry.look.limited
    }

    mtd beginRow(token: *const Package.Token) fail
    {
        .rowRepeat = try repeatCount(token, "number-rows-repeated", 1_048_576)
        if .rowIndex > 1_048_576 - .rowRepeat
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
        .cellRepeat = try repeatCount(token, "number-columns-repeated", 16384)
        if .columnIndex > 16384 - .cellRepeat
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
            .cell.style = .columnIndex < 512 ? .columnDefaults[.columnIndex] : 0
        }

        .cellText.clear()
        .cellFormula  = .thumbnail ? "" : (token.attribute("formula") orelse "")
        .kind         = token.attribute("value-type") orelse ""
        .value        = token.attribute("string-value") orelse token.attribute("value") orelse token.attribute("date-value") orelse token.attribute("time-value") orelse token.attribute("boolean-value") orelse ""
        .cell.numeric = .kind == "float" or
                        .kind == "currency" or
                        .kind == "percentage" or
                        .kind == "date" or
                        .kind == "time"
        .spanColumns = try repeatCount(token, "number-columns-spanned", 16384)
        .spanRows    = try repeatCount(token, "number-rows-spanned", 1_048_576)
        .paragraphs  = 0
        .inParagraph = false
        .cellPresent = not .thumbnail or (.columnIndex < Xlsx.ThumbnailColumns and not .row.hidden and not .covered)
    }

    mtd finishCell() fail
    {
        if .thumbnail and not .cellPresent
        {
            .columnIndex += .cellRepeat
            return
        }

        if not .paragraphs
        {
            .cellText = .value
            if .kind == "boolean"
            {
                .cellText = .value == "true" or .value == "1" ? Xlsx.texts().ui_True : Xlsx.texts().ui_False
            }
        }

        if .thumbnail
        {
            let label = Xlsx.thumbnailLabel(.cellText)
            if not label.isEmpty()
            {
                .cell.text = .sheet.storeCellString(label)
                let count = Math.min(.cellRepeat, Xlsx.ThumbnailColumns - .columnIndex)
                for offset in count where not .sheet.columns[.columnIndex + offset].hidden
                {
                    var item = .cell
                    item.column += offset
                    .row.cells.add(item)
                }
            }

            .columnIndex += .cellRepeat
            .cellPresent = false
            return
        }

        if .cellText.isEmpty() and not .cellFormula.isEmpty()
        {
            .cellText = .cellFormula
        }

        if .cellText.count > 1024 * 1024 or .cellFormula.count > 64 * 1024
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        let look    = .styles.cells.look(.cell.style)
        let content = not .cellText.isEmpty() or not .cellFormula.isEmpty() or .spanColumns > 1 or .spanRows > 1
        let paint   = look.fill != 0 or look.hasBorder()
        if not .covered
        {
            if (content or (paint and not .inheritColumns)) and
               (.columnIndex + .cellRepeat > 512 or
                .spanColumns > 512 - .columnIndex or
                .spanRows > 1_048_576 - .rowIndex)
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            if (.spanColumns > 1 or .spanRows > 1) and (.cellRepeat > 1 or .rowRepeat > 1)
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            .cell.text    = .sheet.storeCellString(.cellText)
            .cell.formula = .sheet.storeCellString(.cellFormula)
            let count = .columnIndex < 512 ? Math.min(.cellRepeat, 512 - .columnIndex) : 0
            for offset in count
            {
                var item = .cell
                item.column += offset
                if .inheritColumns
                {
                    item.style = .columnDefaults[item.column]
                }

                let itemLook = .styles.cells.look(item.style)
                .sheet.simplifiedStyles = .sheet.simplifiedStyles or itemLook.limited

                // A blank cell that only repeats its row or column default is painted from that default.
                // An explicit blank cell is kept when it paints or hides the painted default behind it.
                let fallback  = .rowDefault != Swag.U32.Max ? .rowDefault : .columnDefaults[item.column]
                let inherited = item.style == fallback
                let behind    = .styles.cells.look(fallback)
                if content or
                   (not inherited and
                    (itemLook.fill != 0 or
                     itemLook.hasBorder() or
                     behind.fill != 0 or
                     behind.hasBorder()))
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
                    if cost > 32 * 1024 * 1024 - .readingBytes - .sheet.readingBytes - .rowBytes
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }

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
                for range in .sheet.merges where first.column <= range.last.column and
                                                 last.column >= range.first.column and
                                                 first.row <= range.last.row and
                                                 last.row >= range.first.row
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                .sheet.merges.add(Xlsx.MergedCells{first, last})
                if .sheet.merges.count > 2048
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                .sheet.rowCount = Math.max(.sheet.rowCount, last.row + 1)
            }
        }

        .columnIndex += .cellRepeat
        .cellPresent = false
    }

    mtd finishRow() fail
    {
        if .thumbnail
        {
            let shown = Math.min(.rowRepeat, Xlsx.ThumbnailRows - .rowIndex)
            if not .row.cells.isEmpty()
            {
                for offset in shown
                {
                    var row = .row
                    row.index    += offset
                    .sheet.cells += row.cells.count
                    .sheet.rows.add(row)
                }
            }

            .sheet.rowCount = .rowIndex + shown
            .rowIndex       += .rowRepeat
            return
        }

        // Producers append vast empty repeated tails. Advance their address without allocating them.
        if not .row.cells.isEmpty() or .rowHasChart
        {
            if .rowBytes * .rowRepeat > 32 * 1024 * 1024 - .readingBytes - .sheet.readingBytes
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            // Interior empty geometry matters; a producer's unused trailing rows do not.
            for run in .emptyRows
            {
                if run.count > 100_000 - .sheet.rows.count
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                for offset in run.count
                {
                    var item = run.row
                    item.index += offset
                    .sheet.rows.add(item)
                }

                .sheet.hiddenRanges = .sheet.hiddenRanges or run.row.hidden
            }

            .emptyRows.clear()
            if .row.cells.count * .rowRepeat > 100_000 - .workbook.cells - .sheet.cells
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            for offset in .rowRepeat
            {
                var row = .row
                row.index += offset
                .sheet.hiddenRanges = .sheet.hiddenRanges or row.hidden
                .sheet.rows.add(row)
                .sheet.cells += row.cells.count
                for cell in row.cells
                {
                    .sheet.readingBytes += cell.text.count * 6 + cell.formula.count + 80
                    if .sheet.readingBytes + .readingBytes > 32 * 1024 * 1024
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }
            }

            .sheet.rowCount       = Math.max(.sheet.rowCount, .rowIndex + .rowRepeat)
            .sheet.omittedFormats += .rowOmitted * .rowRepeat
        }
        else if .row.hidden or
                Math.abs(.row.height - .sheet.defaultRowHeight) > 0.05 or
                (.row.defaultStyle != Swag.U32.Max and .row.defaultStyle != 0)
        {
            if .emptyRows.count >= 100_000
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            .emptyRows.add(EmptyRows{.row, .rowRepeat})
        }

        .rowIndex += .rowRepeat
    }

    mtd finishSheet() fail
    {
        if .thumbnail
        {
            .workbook.sheets.add(#move .sheet)
            return
        }

        var columns = Math.max(1_u32, .chartColumns)
        for row in .sheet.rows
        {
            for cell in row.cells
            {
                columns = Math.max(columns, cell.column + 1)
            }
        }

        for range in .sheet.merges
        {
            columns = Math.max(columns, range.last.column + 1)
        }

        .sheet.columns.resize(columns)
        for column in .sheet.columns
        {
            .sheet.hiddenRanges = .sheet.hiddenRanges or column.hidden
        }

        for row in .sheet.rows
        {
            for cell in row.cells where not .sheet.columns[cell.column].authored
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
        .readingBytes   += .sheet.readingBytes
        if .sheet.hidden
        {
            .workbook.hiddenSheets += 1
        }

        .workbook.sheets.add(#move .sheet)
        if .workbook.sheets.count > 200
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }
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
        var shapes      = Swag.U64.Max     // The sheet-level shapes, which Calc anchors to the sheet instead of a cell.
        while scan.next(ref token)
        {
            if .thumbnail and Swag.isCancelled()
            {
                return {}
            }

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
                       not .thumbnail and
                       not token.empty
                    {
                        shapes = depth
                    }
                    else if token.isElement("frame") and shapes != Swag.U64.Max and depth == shapes + 1
                    {
                        var picture = readChartFrame(ref scan, ref token, .chartAttempts < 64 ? .parts : null, {}, absolute: true)
                        .chartAttempts = Math.min(.chartAttempts + 1, 64)
                        let bytes = picture.chart.retainedBytes() + #sizeof(Xlsx.WorksheetPicture)
                        if not picture.chart.series.isEmpty() and bytes <= 32 * 1024 * 1024 - .readingBytes - .sheet.readingBytes - .rowBytes
                        {
                            .sheet.readingBytes += bytes
                            .sheet.pictures.add(#move picture)
                        }

                        .sheet.simplifiedStyles = true
                        depth -= 1
                        continue
                    }
                    else if token.isElement("frame") and
                            table != Swag.U64.Max and
                            row != Swag.U64.Max and
                            .cellPresent and
                            not .thumbnail
                    {
                        let allowed = .rowRepeat == 1 and
                                      .cellRepeat == 1 and
                                      .columnIndex < 512 and
                                      .chartAttempts < 64
                        .chartAttempts = Math.min(.chartAttempts + 1, 64)
                        let anchor  = Xlsx.Address{.rowIndex, .columnIndex}
                        var picture = readChartFrame(ref scan, ref token, allowed ? .parts : null, anchor)
                        let bytes   = picture.chart.retainedBytes() + #sizeof(Xlsx.WorksheetPicture)
                        if not picture.chart.series.isEmpty() and bytes <= 32 * 1024 * 1024 - .readingBytes - .sheet.readingBytes - .rowBytes
                        {
                            .sheet.readingBytes += bytes
                            .chartColumns       = Math.max(.chartColumns, .columnIndex + 1, picture.lastColumn() + 1)
                            .sheet.pictures.add(#move picture)
                            .rowHasChart = true
                        }

                        // Chart decorations beyond the reading projection and other frames are simplified.
                        .sheet.simplifiedStyles = true
                        depth -= 1
                        continue
                    }
                    else if token.isElement("annotation") or
                            token.isElement("scripts") or
                            token.isElement("tracked-changes") or
                            token.isElement("frame") or
                            token.isElement("forms") or
                            token.isElement("shapes")
                    {
                        skip = depth
                        if token.isElement("annotation") and
                           .cellPresent and
                           not .thumbnail and
                           not token.empty
                        {
                            // The note stays outside the cell's displayed value, beside its address.
                            .noteDepth    = depth
                            .noteField    = 0
                            .note         = {}
                            .note.address = {.rowIndex, .columnIndex}
                        }
                        else if table != Swag.U64.Max
                        {
                            .sheet.simplifiedStyles = true
                        }
                    }
                    else if token.isElement("table")
                    {
                        if table != Swag.U64.Max
                        {
                            fail Errors.UnsupportedFormatError{texts().err_Invalid}
                        }

                        try .beginSheet(ref token)
                        if .thumbnail and .sheet.hidden
                        {
                            skip = depth
                        }
                        else
                        {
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
                                    for .thumbnail ? Math.min(count, Xlsx.ThumbnailLabelRunes) : count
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
                    skip == Swag.U64.Max and
                    (not .thumbnail or .cellText.count < Xlsx.ThumbnailLabelRunes * 4)
            {
                // A carriage return that opens a later paragraph duplicates the paragraph break.
                var text = token.text
                if .paragraphs > 1 and
                   .cellText.count == .paragraphStart and
                   text.count and
                   text[0] == '\r'_u8
                {
                    text = text[1 to]
                    if text.count and text[0] == '\n'_u8
                    {
                        text = text[1 to]
                    }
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
                        if .thumbnail and .rowIndex >= Xlsx.ThumbnailRows
                        {
                            try .finishSheet()
                            break
                        }
                    }
                    else if token.isElement("table")
                    {
                        try .finishSheet()
                        if .thumbnail
                        {
                            break
                        }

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

        if scan.damaged or (.workbook.sheets.isEmpty() and not .thumbnail)
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return #move .workbook
    }
}

// Projects the saved cells of the first displayed table without expanding repeated sheet tails.
func loadPreviewSheet(fileName: string)->Xlsx.Sheet fail
{
    if Swag.isCancelled() or (try File.info(fileName)).size > Xlsx.ThumbnailPackageLimit
    {
        return {}
    }

    let archive = try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.spreadsheet", texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
    let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let source  = try parts.text("content.xml", limit: Xlsx.ThumbnailXmlLimit)
    var styles: Styles
    try styles.read(try parts.text("styles.xml", required: false, limit: Xlsx.ThumbnailXmlLimit))
    try styles.read(source)
    styles.finish()
    var reader: Reader
    reader.styles    = ref styles
    reader.thumbnail = true
    var result = try reader.read(source)
    return result.sheets.isEmpty() ? Xlsx.Sheet{} : #move result.sheets[0]
}

// Uses saved display strings and cached values; formulas, links and macros are never evaluated.
func load(fileName: string)->Xlsx.Workbook fail
{
    let archive = try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.spreadsheet", texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
    let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let source  = try parts.text("content.xml")
    var styles: Styles
    try styles.read(try parts.text("styles.xml", required: false, limit: 8 * 1024 * 1024))
    try styles.read(source)
    styles.finish()
    var reader: Reader
    reader.styles = ref styles
    reader.parts  = ref parts
    var result = try reader.read(source)
    result.styles = #move styles.cells
    readViewSettings(ref result, try parts.text("settings.xml", required: false, limit: 2 * 1024 * 1024))
    result.properties = Package.DocumentProperties.read(fileName, ref archive)
    return result
}

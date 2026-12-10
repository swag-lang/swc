#global internal
#global namespace Viewers.Xlsx

using Core

private func dimension(value: string, maximum: f64)->f32 fail
{
    let number = catch StrConv.toF64(value) { fail Errors.InvalidFormatError{texts().err_Invalid} }
    if not Math.isFinite(number) or number < 0 or number > maximum
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return cast(f32, number)
}

private func columnPixels(value: f32)->f32
{
    if value < 1
    {
        return Math.floor(value * 12 + 0.5)
    }

    return Math.floor(value * 7 + 5)
}

impl Sheet
{
    mtd readGeometry(source: string) fail
    {
        var columnCount = 1_u32
        for row in .rows
        {
            for cell in row.cells
            {
                columnCount = Math.max(columnCount, cell.column + 1)
            }
        }

        var defaultWidth  = 64.0_f32
        var authoredWidth = false
        var defaultHeight = 20.0_f32
        var scan          = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("sheetView")
            {
                .showGridLines = (token.attribute("showGridLines") orelse "1") != "0" and token.attribute("showGridLines") != "false"
            }
            else if token.isElement("sheetFormatPr")
            {
                if let width = token.attribute("defaultColWidth")
                {
                    defaultWidth  = columnPixels(try dimension(width, 255))
                    authoredWidth = true
                }

                if let height = token.attribute("defaultRowHeight")
                {
                    defaultHeight = try dimension(height, 409.5) * 4 / 3
                }
            }
            else if token.isElement("autoFilter")
            {
                .readAutoFilter(token.attribute("ref") orelse "")
                if not token.empty
                {
                    while scan.next(ref token)
                    {
                        if token.kind == .End and token.isElement("autoFilter")
                        {
                            break
                        }

                        if token.kind == .Start and token.isElement("filterColumn") and not token.empty
                        {
                            let offset = catch StrConv.toU32(token.attribute("colId") orelse "") orelse Swag.U32.Max
                            .autoFilter.readColumn(ref scan, offset)
                        }
                    }
                }

                if .autoFilter.enabled
                {
                    columnCount = Math.max(columnCount, .autoFilter.last.column + 1)
                    .rowCount   = Math.max(.rowCount, .autoFilter.last.row + 1)
                }
            }
            else if token.isElement("mergeCell")
            {
                let reference = token.attribute("ref") orelse ""
                let colon     = Utf8.indexOf(reference, ':'_rune)
                if colon == Swag.U64.Max
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                let first = try Address.parse(reference[until colon])
                let last  = try Address.parse(reference[colon + 1 to])
                if first.column > last.column or first.row > last.row
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                for previous in .merges where first.column <= previous.last.column and
                                              last.column >= previous.first.column and
                                              first.row <= previous.last.row and
                                              last.row >= previous.first.row
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                .merges.add(MergedCells{first, last})
                if .merges.count > 2048
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                columnCount = Math.max(columnCount, last.column + 1)
                .rowCount   = Math.max(.rowCount, last.row + 1)
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .rowCount         = Math.max(.rowCount, .frozenRows + 1)
        columnCount       = Math.max(columnCount, .frozenColumns + 1)
        .defaultRowHeight = defaultHeight
        .hiddenRanges     = defaultHeight == 0 or defaultWidth == 0
        .columns.resize(columnCount)
        for ref column in .columns
        {
            column.width    = defaultWidth
            column.authored = authoredWidth
        }

        for ref row in .rows
        {
            row.height = defaultHeight
        }

        scan = Package.Scanner.create(source)
        var rowIndex = 0_u64
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("col")
            {
                let first = catch StrConv.toU64(token.attribute("min") orelse "") orelse 0
                let last  = catch StrConv.toU64(token.attribute("max") orelse "") orelse 0
                if not first or last < first or last > 16384
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                var width = defaultWidth
                if let authored = token.attribute("width")
                {
                    width = columnPixels(try dimension(authored, 255))
                }

                let hidden = token.attribute("hidden") == "1" or token.attribute("hidden") == "true"
                var index  = first - 1
                while index < .columns.count and index < last
                {
                    .columns[index] = Column{width, hidden or width == 0, authoredWidth or token.attribute("width") != null}
                    .hiddenRanges   = .hiddenRanges or hidden or width == 0
                    index           += 1
                }
            }
            else if token.isElement("row")
            {
                if rowIndex >= .rows.count
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                let row = ref .rows[rowIndex]
                if let height = token.attribute("ht")
                {
                    row.height = try dimension(height, 409.5) * 4 / 3
                }

                row.hidden    = token.attribute("hidden") == "1" or token.attribute("hidden") == "true"
                if row.hidden and .autoFilter.hidOnSave(row)
                {
                    row.hidden = false
                }

                .hiddenRanges = .hiddenRanges or row.hidden or row.height == 0
                rowIndex      += 1
            }
        }

        // Without an authored width, a reading grid fits ordinary labels instead of guessing an
        // editor's default font metrics. Explicit column and workbook defaults always take precedence.
        for row in .rows
        {
            for cell in row.cells where not .columns[cell.column].authored
            {
                var characters = 0_u64
                Utf8.visitRunes(cell.text)
                {
                    characters += 1
                }

                .columns[cell.column].width = Math.max(.columns[cell.column].width, Math.min(cast(f32, characters) * 8 + 16, 360))
            }
        }

        // Each disjoint merge visits only its declared sparse row interval, never blank grid cells.
        for range, index in .merges
        {
            var row = .findRow(range.first.row)
            while row < .rows.count and .rows[row].index <= range.last.row
            {
                for ref cell in .rows[row].cells where cell.column >= range.first.column and cell.column <= range.last.column
                {
                    cell.merge   = cast(u32, index)
                    cell.covered = .rows[row].index != range.first.row or cell.column != range.first.column
                }

                row += 1
            }
        }
    }
}

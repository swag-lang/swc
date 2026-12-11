#global internal
#global namespace Viewers.Xlsx

using Core, Pixel

private func dimension(value: string, maximum: f64)->f32 fail
{
    let number = catch StrConv.toF64(value) { fail Errors.InvalidFormatError{texts().err_Invalid} }
    if not Math.isFinite(number) or number < 0 or number > maximum
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return cast(f32, number)
}

// The width is the largest advance of the decimal digits in the Normal style at 96 dpi.
func maximumDigitWidth(normal: *const CellFont)->f32
{
    if let face = normal.face
    {
        // Round the digit advance at 96 dpi without first rounding the font size to a pixel.
        var cache: FontCache
        let font  = cache.createFont(face, 1, .Msdf)
        let scale = font.scale() * Math.max(normal.size * 4 / 3, 1)
        var width = 0.0_f32
        for digit in "0123456789"
        {
            let advance = catch font.referenceGlyphAdvance(font.glyphIndex(cast(rune, digit))) orelse 0
            width = Math.max(width, advance * scale)
        }

        if width > 0
        {
            return Math.max(Math.round(width), 1)
        }
    }

    // Estimate a missing face from its Normal point size, anchored to common Office metrics.
    return Math.max(Math.floor(normal.size * (normal.mono ? 0.8 : 0.625) + 1), 1)
}

private func columnPixels(value, digitWidth: f32)->f32
{
    // OOXML stores the width with cell padding already included, in 1/256-character steps.
    return Math.floor((value + Math.floor(128 / digitWidth) / 256) * digitWidth)
}

impl Sheet
{
    mtd readGeometry(source: string, digitWidth: f32, parts: maybe *const Package.PartReader = null, partPath: string = "", defaults: maybe *const SheetStyleDefaults = null, modelBudget = Swag.U64.Max) fail
    {
        var columnCount = 1_u32
        if defaults
        {
            // Remote column styles still apply when reached by data, a merge or a saved view.
            // An empty style declaration alone should not expand the initial grid across the sheet.
            let initialStyledColumns = Math.min(defaults.columns.count, 512)
            for index in initialStyledColumns where defaults.columns[index] != 0
            {
                columnCount = cast(u32, index + 1)
            }
        }

        for row in .rows
        {
            for cell in row.cells
            {
                columnCount = Math.max(columnCount, cell.column + 1)
            }
        }

        for ref note in .notes
        {
            columnCount = Math.max(columnCount, note.address.column + 1)
            .rowCount   = Math.max(.rowCount, note.address.row + 1)
        }

        for ref link in .hyperlinks
        {
            columnCount = Math.max(columnCount, link.range.last.column + 1)
            .rowCount   = Math.max(.rowCount, link.range.last.row + 1)
        }

        for ref spark in .sparklines
        {
            columnCount = Math.max(columnCount, spark.address.column + 1)
            .rowCount   = Math.max(.rowCount, spark.address.row + 1)
        }

        var defaultWidth    = 64.0_f32
        var authoredWidth   = false
        var defaultHeight   = 20.0_f32
        var scan            = Package.Scanner.create(source)
        var tableLinks:     Array!{Package.Relationship}
        var resolvedTables: HashSet!{string}
        var readTableLinks  = false
        var readPrimaryView = false
        var token:          Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("sheetView") and
               not readPrimaryView and
               (token.attribute("workbookViewId") orelse "0") == "0"
            {
                try .readSavedWorksheetView(ref scan, ref token)
                readPrimaryView = true
            }
            else if token.isElement("sheetFormatPr")
            {
                if let width = token.attribute("defaultColWidth")
                {
                    defaultWidth  = columnPixels(try dimension(width, 255), digitWidth)
                    authoredWidth = true
                }

                if let height = token.attribute("defaultRowHeight")
                {
                    defaultHeight = try dimension(height, 409.5) * 4 / 3
                }
            }
            else if token.isElement("autoFilter")
            {
                .autoFilter = .readFilter(ref scan, ref token, extendHeader: true)

                if .autoFilter.enabled
                {
                    columnCount = Math.max(columnCount, .autoFilter.last.column + 1)
                    .rowCount   = Math.max(.rowCount, .autoFilter.last.row + 1)
                }
            }
            else if token.isElement("dataValidation") and token.attribute("type") == "list"
            {
                var validation = readValidationList(ref scan, ref token)
                if not validation.ranges.isEmpty()
                {
                    .readingBytes += 2 * (#sizeof(ValidationList) + validation.source.count + validation.ranges.count * #sizeof(MergedCells))
                    if .readingBytes > modelBudget
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }

                    for range in validation.ranges
                    {
                        columnCount = Math.max(columnCount, range.last.column + 1)
                        .rowCount   = Math.max(.rowCount, range.last.row + 1)
                    }

                    .validationLists.add(#move validation)
                }
            }
            else if parts and token.isElement("tablePart")
            {
                if not readTableLinks
                {
                    tableLinks     = catch parts.relationships(partPath) orelse {}
                    readTableLinks = true
                }

                let id = token.attribute("id") orelse ""
                for ref link in tableLinks where link.id == id and Utf8.endsWith(link.kind, "/table")
                {
                    let path = link.path.toString()
                    if not resolvedTables.contains(path)
                    {
                        resolvedTables.add(path)
                        var table = catch .readStructuredTable(parts, path) orelse {}
                        if table.filter.enabled
                        {
                            columnCount = Math.max(columnCount, table.filter.last.column + 1)
                            .rowCount   = Math.max(.rowCount, table.filter.last.row + 1)
                            .tableFilters.add(#move table.filter)
                        }

                        if table.styled.range.first.row <= table.styled.range.last.row
                        {
                            columnCount = Math.max(columnCount, table.styled.range.last.column + 1)
                            .rowCount   = Math.max(.rowCount, table.styled.range.last.row + 1)
                            .structuredTables.add(#move table.styled)
                        }
                    }

                    break
                }
            }
            else if token.isElement("mergeCell")
            {
                let reference = token.attribute("ref") orelse ""
                if Utf8.indexOf(reference, ':'_rune) == Swag.U64.Max
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                let range = try conditionalRange(reference)
                .readingBytes += 2 * (#sizeof(MergedCells) + #sizeof(u32))
                if .readingBytes > modelBudget
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                .merges.add(range)
                columnCount = Math.max(columnCount, range.last.column + 1)
                .rowCount   = Math.max(.rowCount, range.last.row + 1)
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        for address in [.savedView.topLeft, .savedView.selection.active, .savedView.selection.range.last] where address.row != UnsetWorksheetAddress.row
        {
            .rowCount   = Math.max(.rowCount, address.row + 1)
            columnCount = Math.max(columnCount, address.column + 1)
        }

        .rowCount         = Math.max(.rowCount, .frozenRows + 1)
        columnCount       = Math.max(columnCount, .frozenColumns + 1)
        .defaultRowHeight = defaultHeight
        .hiddenRanges     = defaultHeight == 0 or defaultWidth == 0
        .columns.resize(columnCount)
        for ref column, index in .columns
        {
            column.width    = defaultWidth
            column.authored = authoredWidth
            column.style    = defaults and index < defaults.columns.count ? defaults.columns[index] : 0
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
                if not first or last < first or last > WorksheetColumnCount
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                var width = defaultWidth
                if let authored = token.attribute("width")
                {
                    width = columnPixels(try dimension(authored, 255), digitWidth)
                }

                let hidden = token.attribute("hidden") == "1" or token.attribute("hidden") == "true"
                var index  = first - 1
                while index < .columns.count and index < last
                {
                    with ref .columns[index]
                    {
                        .width    = width
                        .hidden   = hidden or width == 0
                        .authored = authoredWidth or token.attribute("width") != null
                    }

                    .hiddenRanges = .hiddenRanges or hidden or width == 0
                    index         += 1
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

                row.hidden = token.attribute("hidden") == "1" or token.attribute("hidden") == "true"
                if row.hidden and .wasHiddenBySavedFilter(row)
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

        try .indexMerges()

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

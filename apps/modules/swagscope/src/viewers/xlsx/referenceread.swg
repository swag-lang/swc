#global internal
#global namespace Viewers.Xlsx

using Core

private const MaxRequestedCells  = 16_384_u32
private const MaxRequestedRanges = 512_u32

// The active sheet's cross-sheet readers all share one request budget.
struct WorksheetRequests
{
    ranges: Array!{WorksheetVector}
    cells:  u32
}

impl WorksheetRequests
{
    mtd const has(range: WorksheetVector)->bool
    {
        for saved in .ranges where saved.matches(range)
        {
            return true
        }

        return false
    }

    mtd add(range: WorksheetVector)
        where ends .ranges
    {
        if not range.rows or
           not range.cols or
           .ranges.count >= MaxRequestedRanges or
           range.count() > MaxRequestedCells - .cells or
           .has(range)
        {
            return
        }

        .ranges.add(range)
        .cells += range.count()
    }

    mtd const select(worksheet: u64)->RequestedWorksheetCells
    {
        var result: #returntype
        for range in .ranges where range.sheet == worksheet
        {
            result.ranges.add(range)
            for index in range.count()
            {
                let address = range.address(index)
                result.cells.add(addressKey(address.row, address.column))
                result.rows.add(address.row)
                result.columns.add(address.column)
                result.lastRow = Math.max(result.lastRow, address.row)
            }
        }

        return result
    }
}

struct RequestedWorksheetCells
{
    ranges:  Array!{WorksheetVector}
    cells:   HashSet!{u64}
    rows:    HashSet!{u32}
    columns: HashSet!{u32}
    lastRow: u32
}

private func addressKey(row, column: u32)->u64 => (cast(u64, row) << 32) | column

impl RequestedWorksheetCells
{
    mtd const includes(row, column: u32)->bool => .cells.contains(addressKey(row, column))
}

impl Sheet
{
    mtd const referenceAvailable(range: WorksheetVector)->bool
    {
        if not .referenceOnly
        {
            return true
        }

        for saved in .referenceRanges where saved.matches(range)
        {
            return true
        }

        return false
    }

    // Reference models are never displayed as grids. Keep only the visibility metadata
    // used by sparklines and the merge coverage used by validation lists.
    mtd readReferenceGeometry(source: string, selection: *const RequestedWorksheetCells, digitWidth: f32) fail
    {
        var scan         = Package.Scanner.create(source)
        var token:         Package.Token
        var defaultWidth = 64.0_f32
        var hiddenColumns: [WorksheetColumnCount] bool
        while scan.next(ref token)
        {
            if Swag.isCancelled()
            {
                fail WorksheetCancelledError{}
            }

            if token.kind != .Start
            {
                continue
            }

            if token.isElement("sheetFormatPr")
            {
                if let width = token.attribute("defaultColWidth")
                {
                    defaultWidth = try worksheetColumnWidth(width, digitWidth)
                }
            }
            else if token.isElement("col")
            {
                let column = try readWorksheetColumn(ref token, digitWidth, defaultWidth)
                for index in column.first until column.end
                {
                    hiddenColumns[index] = column.hidden
                }
            }
            else if token.isElement("mergeCell")
            {
                let range = try conditionalRange(token.attribute("ref") orelse "")
                var index = .findRow(range.first.row)
                while index < .rows.count and .rows[index].index <= range.last.row
                {
                    let row = ref .rows[index]
                    for ref cell in row.cells where cell.column >= range.first.column and cell.column <= range.last.column
                    {
                        cell.covered = row.index != range.first.row or cell.column != range.first.column
                    }

                    index += 1
                }
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        for column in selection.columns where hiddenColumns[column]
        {
            .referenceHiddenColumns.add(column)
        }
    }
}

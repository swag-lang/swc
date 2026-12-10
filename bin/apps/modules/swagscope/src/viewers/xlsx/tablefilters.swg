#global internal
#global namespace Viewers.Xlsx

using Core

struct StructuredTable
{
    range:       MergedCells = {first: {Swag.U32.Max, 0}}
    name:        String
    columnNames: Array!{String}
    style:       TableStyleDefinition
    headerRows:  u32         = 1
    totalRows:   u32
    firstColumn: bool
    lastColumn:  bool
    rowBands:    bool
    columnBands: bool
}

struct StructuredTablePart
{
    filter: WorksheetFilter
    styled: StructuredTable
}

impl Sheet
{
    mtd filterAt(header: Address)->maybe *WorksheetFilter
    {
        if .autoFilter.isHeader(header)
        {
            return ref .autoFilter
        }

        for ref filter in .tableFilters where filter.isHeader(header)
        {
            return filter
        }

        return null
    }

    mtd const acceptsFilteredRow(index: u32, row: maybe *const Row)->bool
    {
        if not .autoFilter.accepts(index, row)
        {
            return false
        }

        for ref filter in .tableFilters where not filter.accepts(index, row)
        {
            return false
        }

        return true
    }

    mtd const wasHiddenBySavedFilter(row: *const Row)->bool
    {
        if .autoFilter.hidOnSave(row)
        {
            return true
        }

        for ref filter in .tableFilters where filter.hidOnSave(row)
        {
            return true
        }

        return false
    }

    mtd readStructuredTable(parts: *const Package.PartReader, path: string)->StructuredTablePart fail
    {
        let source = try parts.text(path)
        var scan   = Package.Scanner.create(source)
        var token:  Package.Token
        var result: #returntype
        while scan.next(ref token)
        {
            if token.kind == .Text
            {
                continue
            }

            if token.kind != .Start or not token.isElement("table")
            {
                return result
            }

            break
        }

        result.styled.range      = catch conditionalRange(token.attribute("ref") orelse "") orelse MergedCells{first: {Swag.U32.Max, 0}}
        result.styled.headerRows = catch StrConv.toU32(token.attribute("headerRowCount") orelse "1") orelse Swag.U32.Max
        result.styled.totalRows  = catch StrConv.toU32(token.attribute("totalsRowCount") orelse "0") orelse Swag.U32.Max
        let validRange = result.styled.range.last.row >= result.styled.range.first.row
        let height     = validRange ? result.styled.range.last.row - result.styled.range.first.row + 1 : 0
        let valid      = validRange and
                         result.styled.headerRows <= height and
                         result.styled.totalRows <= height - result.styled.headerRows
        if valid
        {
            result.styled.name = token.attribute("displayName") orelse token.attribute("name") orelse ""
        }
        else
        {
            result.styled.range = {first: {Swag.U32.Max, 0}}
        }

        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("autoFilter")
            {
                result.filter = .readFilter(ref scan, ref token)
            }
            else if valid and
                    token.isElement("tableColumn") and
                    result.styled.columnNames.count <= result.styled.range.last.column - result.styled.range.first.column
            {
                result.styled.columnNames.add(String.from(token.attribute("name") orelse ""))
            }
            else if valid and token.isElement("tableStyleInfo")
            {
                let first = token.attribute("showFirstColumn")
                let last  = token.attribute("showLastColumn")
                let rows  = token.attribute("showRowStripes")
                let cols  = token.attribute("showColumnStripes")
                result.styled.style.name  = token.attribute("name") orelse ""
                result.styled.firstColumn = first == "1" or first == "true"
                result.styled.lastColumn  = last == "1" or last == "true"
                result.styled.rowBands    = rows == "1" or rows == "true"
                result.styled.columnBands = cols == "1" or cols == "true"
            }
        }

        return result
    }
}

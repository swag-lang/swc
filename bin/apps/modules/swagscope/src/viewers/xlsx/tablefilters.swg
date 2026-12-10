#global internal
#global namespace Viewers.Xlsx

using Core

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

    mtd readTableFilter(parts: *const Package.PartReader, path: string)->WorksheetFilter fail
    {
        let source = try parts.text(path)
        var scan   = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Text
            {
                continue
            }

            if token.kind != .Start or not token.isElement("table")
            {
                return {}
            }

            break
        }

        while scan.next(ref token)
        {
            if token.kind == .Start and token.isElement("autoFilter")
            {
                return .readFilter(ref scan, ref token)
            }
        }

        return {}
    }
}

#global internal
#global namespace Viewers.Xlsx

using Core

// Defaults apply only when a cell has no explicit XF. Keep wide empty declarations sparse.
struct SheetStyleDefaults
{
    columns:           Array!{u32}
    previewHidden:     [ThumbnailColumns] bool
    previewZeroHeight: bool
}

impl SheetStyleDefaults
{
    func parse(source: string, thumbnail = false, beforeSheetData = false)->SheetStyleDefaults fail
    {
        var result: #returntype
        var scan             = Package.Scanner.create(source)
        var token:  Package.Token
        var declarations     = 0_u32
        var defaultZeroWidth = false
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if (thumbnail or beforeSheetData) and token.isElement("sheetData")
            {
                break
            }

            if thumbnail and token.isElement("sheetFormatPr")
            {
                let width  = catch StrConv.toF64(token.attribute("defaultColWidth") orelse "1") orelse 0
                let height = catch StrConv.toF64(token.attribute("defaultRowHeight") orelse "1") orelse 0
                result.previewZeroHeight = height <= 0
                defaultZeroWidth         = width <= 0
                for column in ThumbnailColumns
                {
                    result.previewHidden[column] = defaultZeroWidth
                }
            }

            if not token.isElement("col")
            {
                continue
            }

            declarations += 1
            if declarations > WorksheetColumnCount
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            let value = token.attribute("style")
            if not value and not thumbnail
            {
                continue
            }

            let style = catch StrConv.toU32(value orelse "0") { fail Errors.InvalidFormatError{texts().err_Invalid} }
            let first = catch StrConv.toU64(token.attribute("min") orelse "") orelse 0
            let last  = catch StrConv.toU64(token.attribute("max") orelse "") orelse 0
            if not first or last < first or last > WorksheetColumnCount
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            let end = thumbnail ? Math.min(last, cast(u64, ThumbnailColumns)) : last
            if end > result.columns.count
            {
                result.columns.resize(end)
            }

            var hidden = false
            if thumbnail
            {
                let declared  = token.attribute("hidden")
                var zeroWidth = defaultZeroWidth
                if let width = token.attribute("width")
                {
                    zeroWidth = (catch StrConv.toF64(width) orelse 0) <= 0
                }

                hidden = declared == "1" or declared == "true" or zeroWidth
            }

            var column = first - 1
            while column < end
            {
                result.columns[column] = style
                if thumbnail
                {
                    result.previewHidden[column] = hidden
                }

                column += 1
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return result
    }
}

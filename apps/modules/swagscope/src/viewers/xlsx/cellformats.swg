#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core

private struct CustomNumberFormat
{
    id:     u32
    format: NumberFormat
}

// Resolves a cell's style index to its authored numeric display format.
struct CellFormats
{
    custom:   Array!{CustomNumberFormat}
    styles:   Array!{u32}
    date1904: bool
}

impl CellFormats
{
    func parse(source: string, date1904 = false)->CellFormats fail
    {
        var result: #returntype = {date1904: date1904}
        var scan     = Package.Scanner.create(source)
        var token:  Package.Token
        var inStyles = false
        var inBases  = false
        var bases:  Array!{u32}
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("numFmt")
                {
                    let id   = catch StrConv.toU32(token.attribute("numFmtId") orelse "") { fail Errors.InvalidFormatError{texts().err_Invalid} }
                    let code = token.attribute("formatCode") orelse ""
                    if code.count > 512 or result.custom.count >= 4096
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }

                    result.custom.add(CustomNumberFormat{id, NumberFormat{String.from(code)}})
                }
                else if token.isElement("cellXfs")
                {
                    inStyles = not token.empty
                }
                else if token.isElement("cellStyleXfs")
                {
                    inBases = not token.empty
                }
                else if token.isElement("xf") and (inStyles or inBases)
                {
                    let id = catch StrConv.toU32(token.attribute("numFmtId") orelse "0") { fail Errors.InvalidFormatError{texts().err_Invalid} }
                    if inBases
                    {
                        bases.add(id)
                    }
                    else
                    {
                        var effective = id
                        if token.attribute("applyNumberFormat") == "0" or token.attribute("numFmtId") == null
                        {
                            let parent = catch StrConv.toU64(token.attribute("xfId") orelse "0") orelse Swag.U64.Max
                            if parent < bases.count
                            {
                                effective = bases[parent]
                            }
                        }

                        result.styles.add(effective)
                    }

                    if bases.count > 65536 or result.styles.count > 65536
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }
            }
            else if token.kind == .End
            {
                if token.isElement("cellXfs")
                {
                    inStyles = false
                }
                else if token.isElement("cellStyleXfs")
                {
                    inBases = false
                }
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return result
    }

    mtd const format(value: string, style: u32)->FormattedCell fail
    {
        if .styles.isEmpty() and style == 0
        {
            return formatGeneral(value)
        }

        if style >= .styles.count
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return .formatId(value, .styles[style])
    }

    mtd const formatId(value: string, id: u32)->FormattedCell
    {
        for custom in .custom where custom.id == id
        {
            return custom.format.format(value, .date1904)
        }

        return NumberFormat.builtIn(id).format(value, .date1904)
    }
}

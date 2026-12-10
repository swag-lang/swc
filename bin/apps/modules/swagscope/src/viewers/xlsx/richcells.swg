#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

struct CellTextRun
{
    first:     u64
    end:       u64
    bold:      s8 = -1
    italic:    s8 = -1
    underline: s8 = -1
    strike:    s8 = -1
}

struct CellRichText
{
    runs: Array!{CellTextRun}
}

struct RichCellReference
{
    address: Address
    index:   u32
}

func readCellRunProperties(run: *CellTextRun, scan: *Package.Scanner)
{
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("rPr")
        {
            break
        }

        if token.kind != .Start
        {
            continue
        }

        let value       = token.attribute("val")
        let enabled: s8 = value == "0" or value == "false" ? 0 : 1
        if token.isElement("b")
        {
            run.bold = enabled
        }
        else if token.isElement("i")
        {
            run.italic = enabled
        }
        else if token.isElement("strike")
        {
            run.strike = enabled
        }
        else if token.isElement("u")
        {
            run.underline = value == "none" or value == "0" ? 0 : value == "double" ? 2 : 1
        }
    }
}

impl CellRichText
{
    mtd addRun(run: CellTextRun, end: u64)
    {
        if end > run.first and (run.bold >= 0 or run.italic >= 0 or run.underline >= 0 or run.strike >= 0)
        {
            var stored = run
            stored.end = end
            .runs.add(stored)
        }
    }

    mtd const readingBytes()->u64 => 2 * (#sizeof(CellRichText) + .runs.count * #sizeof(CellTextRun))
}

impl Sheet
{
    mtd const richCellIndex(address: Address)->u32
    {
        var first = 0_u64
        var end   = .richCells.count
        while first < end
        {
            let middle = (first + end) / 2
            let cell   = ref .richCells[middle]
            if cell.address == address
            {
                return cell.index
            }

            if cell.address.row < address.row or (cell.address.row == address.row and cell.address.column < address.column)
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        return Swag.U32.Max
    }
}

private func cellRunDecoration(font: *const CellFont, underline, strike: s8)->UnderlineStyle
{
    if strike == 1 or (strike < 0 and font.strike)
    {
        return .Strikeout
    }

    if underline >= 0
    {
        return underline == 2 ? .DoubleUnderline : underline == 1 ? .Underline : .None
    }

    return font.doubleUnderline ? .DoubleUnderline : font.underline ? .Underline : .None
}

impl CellRichText
{
    mtd const setString(output: *RichString, text: string, font: *const CellFont)
    {
        let base = RichStyle{bold: font.bold, italic: font.italic, underline: cellRunDecoration(font, -1, -1)}
        output.clear()
        var first = 0_u64
        for ref run in .runs
        {
            if run.first >= text.count
            {
                break
            }

            output.append(text[first until run.first], base)
            first = Math.min(run.end, text.count)
            output.append(text[run.first until first], {bold: run.bold < 0 ? font.bold : run.bold == 1,
                                                        italic: run.italic < 0 ? font.italic : run.italic == 1,
                                                        underline: cellRunDecoration(font, run.underline, run.strike)})
        }

        output.append(text[first to], base)
    }

    mtd const appendHtml(output: *String, text: string)
    {
        var first = 0_u64
        for ref run in .runs
        {
            if run.first >= text.count
            {
                break
            }

            Package.appendHtmlEscaped(output, text[first until run.first])
            first = Math.min(run.end, text.count)
            if run.bold == 1
            {
                deref output += "<strong>"
            }

            if run.italic == 1
            {
                deref output += "<em>"
            }

            if run.underline > 0
            {
                deref output += "<u>"
            }

            if run.strike == 1
            {
                deref output += "<s>"
            }

            Package.appendHtmlEscaped(output, text[run.first until first])

            if run.strike == 1
            {
                deref output += "</s>"
            }

            if run.underline > 0
            {
                deref output += "</u>"
            }

            if run.italic == 1
            {
                deref output += "</em>"
            }

            if run.bold == 1
            {
                deref output += "</strong>"
            }
        }

        Package.appendHtmlEscaped(output, text[first to])
    }
}

private func cellRunFont(original: *const CellFont, theme: *Theme, cache: *FontCache, bold, italic: bool)->*Font
{
    var font = deref original
    font.bold   = bold
    font.italic = italic
    if font.familyStyle() != original.familyStyle()
    {
        if let face = font.face
        {
            font.resolveFamily(face.familyName())
        }
    }

    return font.create(theme, cache)
}

func cellRunFamily(font: *const CellFont, theme: *Theme, cache: *FontCache)->FontFamily
{
    return {regular: cellRunFont(font, theme, cache, false, false),
            bold: cellRunFont(font, theme, cache, true, false),
            italic: cellRunFont(font, theme, cache, false, true),
            boldItalic: cellRunFont(font, theme, cache, true, true)}
}

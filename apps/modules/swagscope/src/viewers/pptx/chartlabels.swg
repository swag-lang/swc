#global internal
#global namespace Viewers.Pptx

using Core

#[Swag.EnumFlags]
enum ChartLabelFields: u16
{
    None = 0
    Hidden
    Value
    Percent
    Category
    Series
    Format
    Position
    Separator
    Size
    Ink
    Text
}

// A label override keeps omitted settings distinct from explicit empty text or a disabled switch.
struct ChartLabelStyle
{
    fields:    ChartLabelFields
    enabled:   ChartLabelFields
    format:    String
    position:  String
    separator: String
    size:      u32
    ink:       u32
    text:      String
}

impl ChartLabelStyle
{
    mtd overlay(source: *const ChartLabelStyle)
    {
        let fields = source.fields
        .fields  |= fields
        .enabled = (.enabled & ~fields) | source.enabled
        if fields & .Format
        {
            .format = source.format
        }

        if fields & .Position
        {
            .position = source.position
        }

        if fields & .Separator
        {
            .separator = source.separator
        }

        if fields & .Size
        {
            .size = source.size
        }

        if fields & .Ink
        {
            .ink = source.ink
        }

        if fields & .Text
        {
            .text = source.text
        }
    }

    // Reads a direct CT_DLbl or CT_DLbls child. True means its subtree has been consumed.
    private mtd readProperty(scan: *Package.Scanner, token: *const Package.Token, theme: *const SlideTheme)->bool
    {
        var field = ChartLabelFields.None
        switch
        {
        case token.isElement("delete"):      field = .Hidden
        case token.isElement("showVal"):     field = .Value
        case token.isElement("showPercent"): field = .Percent
        case token.isElement("showCatName"): field = .Category
        case token.isElement("showSerName"): field = .Series
        }

        if field != .None
        {
            let value = token.attribute("val") orelse "1"
            .fields |= field
            if value == "1" or value == "true"
            {
                .enabled |= field
            }
            else
            {
                .enabled &= ~field
            }

            return false
        }

        if token.isElement("dLblPos")
        {
            .fields   |= .Position
            .position = token.attribute("val") orelse ""
        }
        else if token.isElement("numFmt")
        {
            let linked = token.attribute("sourceLinked") orelse "0"
            .fields |= .Format
            .format = linked == "1" or linked == "true" ? "" : token.attribute("formatCode") orelse ""
        }
        else if token.isElement("separator")
        {
            .fields |= .Separator
            .separator.clear()
            if not token.empty
            {
                var part: Package.Token
                while scan.next(ref part) and part.kind == .Text
                {
                    .separator += part.text
                }

                if part.kind != .End or not part.isElement("separator")
                {
                    scan.damaged = true
                }

                return true
            }
        }
        else if token.isElement("txPr") and not token.empty
        {
            .readTextProperties(scan, theme)
            return true
        }

        return false
    }

    private mtd readTextProperties(scan: *Package.Scanner, theme: *const SlideTheme)
    {
        var depth    = 1_u32
        var runDepth = 0_u32
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("defRPr") or token.isElement("rPr")
                {
                    let size = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
                    if size
                    {
                        .fields |= .Size
                        .size   = size
                    }

                    runDepth = token.empty ? 0 : depth + 1
                }
                else if runDepth and token.isElement("solidFill") and not token.empty
                {
                    let ink = Xlsx.readDrawingSolidFill(scan, ref theme.office)
                    if ink
                    {
                        .fields |= .Ink
                        .ink    = ink
                    }

                    continue
                }

                if not token.empty
                {
                    depth += 1
                }
            }
            else if token.kind == .End
            {
                if depth == runDepth
                {
                    runDepth = 0
                }

                depth -= 1
                if not depth
                {
                    scan.damaged = not token.isElement("txPr")
                    return
                }
            }
        }

        scan.damaged = true
    }

    // Uses authored rich text or the cached value of a linked string. Formulas stay inert.
    private mtd readText(scan: *Package.Scanner)
    {
        var depth      = 1_u32
        var richDepth  = 0_u32
        var cacheDepth = 0_u32
        var pointDepth = 0_u32
        var valueDepth = 0_u32
        var paragraph  = false
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("rich") and depth == 1
                {
                    .fields |= .Text
                    .text.clear()
                    richDepth = token.empty ? 0 : depth + 1
                }
                else if token.isElement("strCache") and depth == 2
                {
                    cacheDepth = token.empty ? 0 : depth + 1
                }
                else if cacheDepth == depth and token.isElement("pt") and token.attribute("idx") == "0"
                {
                    pointDepth = token.empty ? 0 : depth + 1
                }
                else if richDepth and token.isElement("p") and depth == richDepth
                {
                    if paragraph
                    {
                        .text += '\n'_u8
                    }

                    paragraph = true
                }
                else if richDepth and token.isElement("br")
                {
                    .text += '\n'_u8
                }
                else if (richDepth and token.isElement("t")) or (pointDepth == depth and token.isElement("v"))
                {
                    .fields    |= .Text
                    valueDepth = token.empty ? 0 : depth + 1
                }

                if not token.empty
                {
                    depth += 1
                }
            }
            else if token.kind == .End
            {
                if depth == valueDepth
                {
                    valueDepth = 0
                }

                if depth == pointDepth
                {
                    pointDepth = 0
                }

                if depth == cacheDepth
                {
                    cacheDepth = 0
                }

                if depth == richDepth
                {
                    richDepth = 0
                }

                depth -= 1
                if not depth
                {
                    scan.damaged = not token.isElement("tx")
                    return
                }
            }
            else if valueDepth == depth
            {
                .text += token.text
            }
        }

        scan.damaged = true
    }
}

// Defaults of one chart group or series and each explicitly authored point override.
struct ChartLabels
{
    defaults: ChartLabelStyle
    points:   HashTable!{u64, ChartLabelStyle}
}

impl ChartLabels
{
    mtd read(scan: *Package.Scanner, theme: *const SlideTheme, pointLimit: u64)
    {
        func readPoint(scan: *Package.Scanner, theme: *const SlideTheme)->struct {index: u64, style: ChartLabelStyle}
        {
            var result: #returntype
            result.index = Swag.U64.Max
            var depth = 1_u32
            var token: Package.Token
            while scan.next(ref token)
            {
                if token.kind == .Start
                {
                    if depth == 1
                    {
                        if token.isElement("idx")
                        {
                            result.index = catch StrConv.toU64(token.attribute("val") orelse "") orelse Swag.U64.Max
                        }
                        else if token.isElement("tx") and not token.empty
                        {
                            result.style.readText(scan)
                            continue
                        }
                        else if result.style.readProperty(scan, ref token, theme)
                        {
                            continue
                        }
                    }

                    if not token.empty
                    {
                        depth += 1
                    }
                }
                else if token.kind == .End
                {
                    depth -= 1
                    if not depth
                    {
                        scan.damaged = not token.isElement("dLbl")
                        return result
                    }
                }
            }

            scan.damaged = true
            return result
        }

        var depth = 1_u32
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if depth == 1
                {
                    if token.isElement("dLbl") and not token.empty
                    {
                        let point = readPoint(scan, theme)
                        if point.index < pointLimit and point.style.fields != .None
                        {
                            .points.add(point.index, point.style)
                        }

                        continue
                    }

                    if .defaults.readProperty(scan, ref token, theme)
                    {
                        continue
                    }
                }

                if not token.empty
                {
                    depth += 1
                }
            }
            else if token.kind == .End
            {
                depth -= 1
                if not depth
                {
                    scan.damaged = not token.isElement("dLbls")
                    return
                }
            }
        }

        scan.damaged = true
    }
}

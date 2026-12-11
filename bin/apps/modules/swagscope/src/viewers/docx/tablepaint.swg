#global internal
#global namespace Viewers.Docx

using Core

private enum TableEdge
{
    Top
    Left
    Bottom
    Right
    InsideHorizontal
    InsideVertical
}

enum TableRowBand
{
    None
    Odd
    Even
}

struct TablePaint
{
    fill:      String
    edges:     [TableEdge.count] String
    bandFills: [TableRowBand.count] String
    limited:   bool
}

private const TableEdgeNames: [TableEdge.count] string = ["top", "left", "bottom", "right", "insideH", "insideV"]

impl TablePaint
{
    mtd overlay(other: *const TablePaint)
    {
        if other.fill.count
        {
            .fill = other.fill
        }

        for edge, index in other.edges where edge.count
        {
            .edges[index] = edge
        }

        for fill, index in other.bandFills where fill.count
        {
            .bandFills[index] = fill
        }

        .limited = .limited or other.limited
    }

    mtd const tableCss()->String
    {
        var css: String
        for name, index in TableEdgeNames[until 4] where .edges[index].count and .edges[index] != "none"
        {
            css += Format.toString("border-%:%;", name, .edges[index])
        }

        return css
    }

    mtd const appendCellCss(css: *String, cell: *const TablePaint, innerRow, innerColumn: bool, band: TableRowBand)
    {
        let bandFill = .bandFills[cast(u64, band)]
        let fill     = cell.fill.count ? cell.fill : (bandFill.count ? bandFill : .fill)
        if fill.count and fill != "none"
        {
            deref css += Format.toString("background-color:#%;", fill)
        }

        for name, index in TableEdgeNames[until 4]
        {
            var edge = cell.edges[index]
            if not edge.count
            {
                // Paint one side of each shared default edge. The table owns its outer edges.
                if innerRow and index == cast(u64, TableEdge.Top)
                {
                    edge = .edges[cast(u64, TableEdge.InsideHorizontal)]
                }
                else if innerColumn and index == cast(u64, TableEdge.Left)
                {
                    edge = .edges[cast(u64, TableEdge.InsideVertical)]
                }
            }

            if edge.count and edge != "none"
            {
                deref css += Format.toString("border-%:%;", name, edge)
            }
        }
    }
}

func readTableFill(token: *const Package.Token)->{ color: String, limited: bool }
{
    let kind = token.attribute("val") orelse "clear"
    let fill = token.attribute("fill") orelse "auto"
    if kind == "clear" and Package.isRgbHex(fill)
    {
        return {String.from(fill), false}
    }

    return {String.from("none"), kind != "nil" and (kind != "clear" or fill != "auto" or token.attribute("themeFill") != null)}
}

func suppressHorizontalBands(token: *const Package.Token)->bool
{
    if let flag = token.attribute("noHBand")
    {
        return flag == "1" or flag == "true" or flag == "on"
    }

    let bits = catch StrConv.toU32(Format.toString("0x%", token.attribute("val") orelse "0")) orelse 0
    return (bits & 0x0200) != 0
}

func readTableRowBand(token: *const Package.Token)->TableRowBand
{
    func flag(token: *const Package.Token, bits, name: string, index: u64)->bool
    {
        if let value = token.attribute(name)
        {
            return value == "1" or value == "true" or value == "on"
        }

        return bits.count == 12 and bits[index] == '1'_u8
    }

    let bits = token.attribute("val") orelse ""
    let odd  = flag(token, bits, "oddHBand", 6)
    let even = flag(token, bits, "evenHBand", 7)
    if odd == even
    {
        return .None
    }

    return odd ? .Odd : .Even
}

struct TablePaintReader
{
    paint:     TablePaint
    inBorders: bool
}

impl TablePaintReader
{
    mtd start(token: *const Package.Token, borderContainer: string)->bool
    {
        if token.isElement(borderContainer)
        {
            .inBorders = not token.empty
        }
        else if .inBorders
        {
            var index = cast(u64, TableEdge.count)
            for name, side in TableEdgeNames where token.isElement(name)
            {
                index = side
                break
            }

            if index >= TableEdge.count or (borderContainer == "tcBorders" and index >= 4)
            {
                .paint.limited = true
                return true
            }

            let kind = token.attribute("val") orelse ""
            .paint.edges[index] = "none"
            if kind == "none" or kind == "nil"
            {
                return true
            }

            let width = catch StrConv.toU32(token.attribute("sz") orelse "4") orelse 0
            let color = token.attribute("color") orelse "auto"
            if kind != "single" or
               width < 2 or
               width > 96 or
               (color != "auto" and not Package.isRgbHex(color)) or
               (token.attribute("space") orelse "0") != "0"
            {
                .paint.limited = true
                return true
            }

            // Word stores widths in eighth-points. The reading canvas snaps solid edges to pixels.
            let unit = Math.max(cast(f32, width) / 6, 1.0_f32)
            .paint.edges[index] = color == "auto" ? Format.toString("%{f4}px solid", unit) : Format.toString("%{f4}px solid #%", unit, color)
        }
        else if token.isElement("shd")
        {
            let fill = readTableFill(token)
            .paint.fill    = fill.color
            .paint.limited = .paint.limited or fill.limited
        }
        else
        {
            return false
        }

        return true
    }

    mtd end(token: *const Package.Token, borderContainer: string)
    {
        if token.isElement(borderContainer)
        {
            .inBorders = false
        }
    }
}

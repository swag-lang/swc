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

struct TablePaint
{
    fill:    String
    edges:   [TableEdge.count] String
    limited: bool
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

    mtd const appendCellCss(css: *String, cell: *const TablePaint, innerRow, innerColumn: bool)
    {
        let fill = cell.fill.count ? cell.fill : .fill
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
            let kind = token.attribute("val") orelse "clear"
            let fill = token.attribute("fill") orelse "auto"
            .paint.fill = "none"
            if kind == "clear" and Package.isRgbHex(fill)
            {
                .paint.fill = fill
            }
            else if kind != "nil" and (kind != "clear" or fill != "auto" or token.attribute("themeFill") != null)
            {
                .paint.limited = true
            }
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

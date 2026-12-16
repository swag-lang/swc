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

// Conditional table-style regions, from the highest precedence to the lowest.
enum TableCondition
{
    NwCell
    NeCell
    SwCell
    SeCell
    FirstRow
    LastRow
    FirstColumn
    LastColumn
    Band1Horz
    Band2Horz
    Band1Vert
    Band2Vert
}

// The `w:tblLook` switches that decide which conditional regions of a table style apply.
struct TableLook
{
    firstRow:    bool
    lastRow:     bool
    firstColumn: bool
    lastColumn:  bool
    noHBand:     bool
    noVBand:     bool
}

// Where one cell sits in its table, as the conditional regions of its style see it.
struct TableCellPosition
{
    active:     [TableCondition.count] bool
    rowBand:    TableRowBand
    columnBand: TableRowBand
}

impl TableCellPosition
{
    mtd const isActive(condition: u64)->bool
    {
        if condition == cast(u64, TableCondition.Band1Horz)
        {
            return .rowBand == .Odd
        }

        if condition == cast(u64, TableCondition.Band2Horz)
        {
            return .rowBand == .Even
        }

        if condition == cast(u64, TableCondition.Band1Vert)
        {
            return .columnBand == .Odd
        }

        if condition == cast(u64, TableCondition.Band2Vert)
        {
            return .columnBand == .Even
        }

        return .active[condition]
    }
}

// How many rows a table holds and how many cells each of them holds. The last row, the last
// column and the corners of a style region depend on these counts, so they are taken from a
// pass over the document before any table is read.
struct TableShape
{
    rowCells: Array!{u32}
}

// The shapes of every table of a document body, in the order their `w:tbl` elements open.
func scanTableShapes(source: string)->Array!{TableShape}
{
    var result: Array!{TableShape}
    var open:   Array!{u64}
    var scan  = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("tbl")
        {
            if not token.empty
            {
                open.add(result.count)
            }

            var shape: TableShape
            result.add(#move shape)
        }
        else if token.kind == .Start and open.count and token.isElement("tr")
        {
            result[open.back()].rowCells.add(0)
        }
        else if token.kind == .Start and open.count and token.isElement("tc")
        {
            let rows = ref result[open.back()].rowCells
            if rows.count
            {
                rows[rows.count - 1] += 1
            }
        }
        else if token.kind == .End and open.count and token.isElement("tbl")
        {
            open.removeBack()
        }
    }

    return #move result
}

struct TablePaint
{
    fill:          String
    edges:         [TableEdge.count] String
    fills:         [TableCondition.count] String
    runs:          [TableCondition.count] RunFormat
    rowBandSize:   u32
    columnBandSize: u32
    limited:       bool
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

        for fill, index in other.fills where fill.count
        {
            .fills[index] = fill
        }

        for index in TableCondition.count
        {
            .runs[index].overlay(ref other.runs[index])
        }

        if other.rowBandSize
        {
            .rowBandSize = other.rowBandSize
        }

        if other.columnBandSize
        {
            .columnBandSize = other.columnBandSize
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

    // The band a row or column falls in once the header row and first column are set apart.
    // Word counts bands in groups of `size` rows or columns, starting with the first band.
    mtd const inferBand(index, size: u64)->TableRowBand
    {
        return (index / Math.max(size, 1)) % 2 == 0 ? TableRowBand.Odd : TableRowBand.Even
    }

    // `rows` and `cells` are the row count of the table and the cell count of the cell's row; `cell` is the
    // cell's index in its row.
    mtd const cellPosition(look: TableLook, row, rows, column, cell, cells: u64, rowBand: TableRowBand, rowQualified: bool)->TableCellPosition
    {
        var result: #returntype
        let header      = look.firstRow and row == 0
        let footer      = look.lastRow and row > 0 and row + 1 == rows
        let firstColumn = look.firstColumn and column == 0
        let lastColumn  = look.lastColumn and cell > 0 and cell + 1 == cells

        result.active[cast(u64, TableCondition.FirstRow)]    = header
        result.active[cast(u64, TableCondition.LastRow)]     = footer
        result.active[cast(u64, TableCondition.FirstColumn)] = firstColumn
        result.active[cast(u64, TableCondition.LastColumn)]  = lastColumn
        result.active[cast(u64, TableCondition.NwCell)]      = header and firstColumn
        result.active[cast(u64, TableCondition.NeCell)]      = header and lastColumn
        result.active[cast(u64, TableCondition.SwCell)]      = footer and firstColumn
        result.active[cast(u64, TableCondition.SeCell)]      = footer and lastColumn
        if not header and not footer and not look.noHBand
        {
            result.rowBand = rowQualified ? rowBand : .inferBand(row - (look.firstRow ? 1_u64 : 0_u64), .rowBandSize)
        }

        if not firstColumn and not lastColumn and not look.noVBand
        {
            result.columnBand = .inferBand(column - (look.firstColumn ? 1_u64 : 0_u64), .columnBandSize)
        }

        return result
    }

    // The character formatting the active conditional regions give a cell's text, lowest precedence first.
    mtd const cellRun(position: TableCellPosition)->RunFormat
    {
        var result: #returntype
        for offset in TableCondition.count
        {
            let index = TableCondition.count - 1 - offset
            let on    = position.isActive(index)
            if on
            {
                result.overlay(ref .runs[index])
            }
        }

        return result
    }

    mtd const appendCellCss(css: *String, cell: *const TablePaint, innerRow, innerColumn: bool, position: TableCellPosition)
    {
        var fill = cell.fill
        if not fill.count
        {
            for index in TableCondition.count where position.isActive(index) and .fills[index].count
            {
                fill = .fills[index]
                break
            }
        }

        if not fill.count
        {
            fill = .fill
        }

        if fill.count and fill != "none"
        {
            deref css += Format.toString("background-color:#%;", fill)
            if isDarkFill(fill)
            {
                // Automatic text turns light on a dark fill, as Word and Writer do.
                deref css += "color:#FFFFFF;"
            }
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

// The per-mille weight of the pattern colour in a `w:shd` pattern; stripes and crosses
// average to half coverage.
func shadingCoverage(kind: string)->{ weight: u32, exact: bool }
{
    if kind == "solid"
    {
        return {1000, true}
    }

    if Utf8.startsWith(kind, "pct")
    {
        let percent = catch StrConv.toU32(kind[3 until kind.count]) orelse 101
        if percent <= 100
        {
            // Word's twelve-, thirty-seven-, sixty-two- and eighty-seven-percent patterns are half steps.
            let half = percent == 12 or percent == 37 or percent == 62 or percent == 87
            return {percent * 10 + (half ? 5 : 0), true}
        }
    }

    return {500, false}
}

func mixShadingChannel(pattern, background: string, offset: u64, weight: u32)->u32
{
    let front = catch StrConv.toU32(Format.toString("0x%", pattern[offset until offset + 2])) orelse 0
    let back  = catch StrConv.toU32(Format.toString("0x%", background[offset until offset + 2])) orelse 0
    return (front * weight + back * (1000 - weight) + 500) / 1000
}

// A pattern shading is the pattern colour at the pattern's coverage over the fill colour.
func readTableFill(token: *const Package.Token)->{ color: String, limited: bool }
{
    let kind = token.attribute("val") orelse "clear"
    let fill = token.attribute("fill") orelse "auto"
    if kind == "clear" and Package.isRgbHex(fill)
    {
        return {String.from(fill), false}
    }

    let color = token.attribute("color") orelse "auto"
    if kind != "clear" and kind != "nil" and kind != "none" and
       (color == "auto" or Package.isRgbHex(color)) and
       (fill == "auto" or Package.isRgbHex(fill))
    {
        let coverage   = shadingCoverage(kind)
        let pattern    = color == "auto" ? "000000" : color
        let background = fill == "auto" ? "FFFFFF" : fill
        let mixed      = Format.toString("%{X02}%{X02}%{X02}",
                                         mixShadingChannel(pattern, background, 0, coverage.weight),
                                         mixShadingChannel(pattern, background, 2, coverage.weight),
                                         mixShadingChannel(pattern, background, 4, coverage.weight))
        return {mixed, not coverage.exact}
    }

    return {String.from("none"), kind != "nil" and (kind != "clear" or fill != "auto" or token.attribute("themeFill") != null)}
}

// Dark fills carry light automatic text.
func isDarkFill(fill: string)->bool
{
    if not Package.isRgbHex(fill)
    {
        return false
    }

    let red   = catch StrConv.toU32(Format.toString("0x%", fill[0 until 2])) orelse 255
    let green = catch StrConv.toU32(Format.toString("0x%", fill[2 until 4])) orelse 255
    let blue  = catch StrConv.toU32(Format.toString("0x%", fill[4 until 6])) orelse 255
    return (red * 299 + green * 587 + blue * 114) / 1000 < 160
}

func readTableLook(token: *const Package.Token)->TableLook
{
    func flag(token: *const Package.Token, bits: u32, name: string, mask: u32)->bool
    {
        if let value = token.attribute(name)
        {
            return value == "1" or value == "true" or value == "on"
        }

        return (bits & mask) != 0
    }

    let bits = catch StrConv.toU32(Format.toString("0x%", token.attribute("val") orelse "0")) orelse 0
    return {flag(token, bits, "firstRow", 0x0020),
            flag(token, bits, "lastRow", 0x0040),
            flag(token, bits, "firstColumn", 0x0080),
            flag(token, bits, "lastColumn", 0x0100),
            flag(token, bits, "noHBand", 0x0200),
            flag(token, bits, "noVBand", 0x0400)}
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

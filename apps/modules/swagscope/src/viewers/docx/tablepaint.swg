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

// One cell as the pre-pass sees it: where it starts in the grid and what it shares with its neighbours.
struct TableCellShape
{
    column:      u32
    span:        u32
    merge:       u8       // 0 plain, 1 vertical restart, 2 vertical continuation, 3 unsupported.
    deferRight:  bool     // The next cell of the row paints the edge the two share.
    deferBottom: bool     // The cell below paints the edge the two share.
    lastRow:     bool     // The cell touches the table's bottom edge, through its vertical merge if it has one.
    lastCell:    bool     // The cell ends its row, so it touches the table's right edge.
    merged:      bool     // A vertical restart that a continuation follows.
}

struct TableRowShape
{
    cells:     Array!{TableCellShape}
    topMargin: s32     // The largest top margin in twips that a cell of the row declares itself.
}

// How many rows a table holds and how its cells sit in them. The last row, the last column and the corners
// of a style region, and the borders that two cells share, depend on this, so it is taken from a pass over
// the document before any table is read.
struct TableShape
{
    at:   u64     // Where the name of its start tag lies in the source.
    rows: Array!{TableRowShape}
}

impl TableShape
{
    // A shared edge is painted by the cell that follows it, which sees both candidates. The first
    // cell hands its own edge over when that neighbour is an ordinary cell of the same columns.
    mtd planSharedEdges()
    {
        for rowIndex in .rows.count
        {
            let row = ref .rows[rowIndex]
            for index in row.cells.count
            {
                let cell = ref row.cells[index]
                if cell.merge == 2 or cell.column + cell.span > 63
                {
                    continue
                }

                cell.deferRight = index + 1 < row.cells.count and row.cells[index + 1].merge != 2
                cell.lastCell   = index + 1 == row.cells.count
                cell.lastRow    = rowIndex + 1 == .rows.count
                if cell.merge == 1 and not cell.lastRow
                {
                    var below = rowIndex + 1
                    while below < .rows.count
                    {
                        var continued = false
                        for other in .rows[below].cells where other.column == cell.column and other.merge == 2
                        {
                            continued = true
                        }

                        if not continued
                        {
                            break
                        }

                        cell.lastRow = below + 1 == .rows.count
                        cell.merged  = true
                        below        += 1
                    }
                }

                if cell.merge == 0 and rowIndex + 1 < .rows.count
                {
                    for below in .rows[rowIndex + 1].cells where below.merge == 0 and below.column == cell.column and below.span == cell.span
                    {
                        cell.deferBottom = true
                    }
                }
            }
        }
    }
}

// The position of the table whose start tag is named at `at`, or `Swag.U64.Max`. The scan meets the tables in order, those
// of text boxes and unread alternates included.
func tableShapeAt(shapes: [..] const TableShape, at: u64)->u64
{
    var low  = 0_u64
    var high = shapes.count
    while low < high
    {
        let middle = (low + high) / 2
        if shapes[middle].at < at
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low < shapes.count and shapes[low].at == at ? low : Swag.U64.Max
}

// The shapes of every table of a document body, in the order their `w:tbl` elements open.
func scanTableShapes(source: string)->Array!{TableShape}
{
    var result: Array!{TableShape}
    var open:   Array!{u64}
    var inCellMargins = false
    var scan = Package.Scanner.create(source)
    var token:  Package.Token
    scan.skipToTag("tbl")
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("tbl")
        {
            if not token.empty
            {
                open.add(result.count)
            }

            var shape = TableShape{at: token.nameStart}
            result.add(#move shape)
        }
        else if token.kind == .Start and open.count and token.isElement("tr")
        {
            var row: TableRowShape
            result[open.back()].rows.add(#move row)
        }
        else if token.kind == .Start and open.count and token.isElement("tc")
        {
            let rows = ref result[open.back()].rows
            if rows.count
            {
                let cells  = ref rows[rows.count - 1].cells
                var column = 0_u32
                for cell in cells
                {
                    column += cell.span
                }

                cells.add({column: column, span: 1})
            }
        }
        else if token.kind == .Start and open.count and token.isElement("tcMar")
        {
            inCellMargins = not token.empty
        }
        else if token.kind == .End and token.isElement("tcMar")
        {
            inCellMargins = false
        }
        else if token.kind == .Start and open.count and inCellMargins and token.isElement("top")
        {
            // Writer gives every cell of a row the largest top margin that one of its cells declares.
            let rows = ref result[open.back()].rows
            let size = catch StrConv.toS32(token.attribute("w") orelse "") orelse 0
            if rows.count and
               (token.attribute("type") orelse "dxa") == "dxa" and
               size > 0 and
               size <= 43200
            {
                rows[rows.count - 1].topMargin = Math.max(rows[rows.count - 1].topMargin, size)
            }
        }
        else if token.kind == .Start and
                open.count and
                (token.isElement("gridSpan") or token.isElement("vMerge"))
        {
            let rows = ref result[open.back()].rows
            if rows.count and rows[rows.count - 1].cells.count
            {
                let cells = ref rows[rows.count - 1].cells
                let cell  = ref cells[cells.count - 1]
                if token.isElement("gridSpan")
                {
                    let span = catch StrConv.toS32(token.attribute("val") orelse "") orelse 0
                    if span > 1 and span <= 63
                    {
                        cell.span = cast(u32, span)
                    }
                }
                else
                {
                    let value = token.attribute("val") orelse "continue"
                    cell.merge = open.count != 1 ? 3 : (value == "restart" ? 1 : (value == "continue" ? 2 : 3))
                }
            }
        }
        else if token.kind == .End and open.count and token.isElement("tbl")
        {
            result[open.back()].planSharedEdges()
            open.removeBack()
            if open.isEmpty()
            {
                scan.skipToTag("tbl")
            }
        }
    }

    return #move result
}

// The edge a cell declares on one side, handed to the neighbour that shares it. An edge that the
// cell does not declare is the table's inside edge, which the neighbour knows already.
struct TableEdgeCarry
{
    edge:     String     // A visible edge, or `none` where the cell declares no border.
    width:    f32
    rank:     u8     // How the border style ranks in a conflict: double over single over dashed and dotted.
    declared: bool
}

// What a cell hands on after painting: the explicit edges it left for the cells to its right and below.
struct TableCellEdges
{
    right:   TableEdgeCarry
    bottom:  TableEdgeCarry
    borderX: f32     // The pixels that the painted left and right borders add to the cell's width.
}

struct TablePaint
{
    fill:           String
    edges:          [TableEdge.count] String
    edgeWidths:     [TableEdge.count] f32
    edgeRanks:      [TableEdge.count] u8
    fills:          [TableCondition.count] String
    runs:           [TableCondition.count] RunFormat
    rowBandSize:    u32
    columnBandSize: u32
    margins:        [4] f32     // Top, left, bottom and right cell margins in twips, where `marginMask` has the bit.
    marginMask:     u32
    limited:        bool
}

// Writer pads a table cell by 108 twips on the left and right and by nothing above and below
// when neither the table, its style nor the cell sets a margin.
private const DefaultCellMargins: [4] f32 = [0, 108, 0, 108]

private const TableEdgeNames: [TableEdge.count] string = ["top", "left", "bottom", "right", "insideH", "insideV"]

impl TablePaint
{
    mtd overlay(other: *const TablePaint)
        where .fill keeps other
    {
        if other.fill.count
        {
            .fill = other.fill
        }

        for edge, index in other.edges where edge.count
        {
            .edges[index]      = edge
            .edgeWidths[index] = other.edgeWidths[index]
            .edgeRanks[index]  = other.edgeRanks[index]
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

        for side in 4 where other.marginMask & (1 << side)
        {
            .margins[side] = other.margins[side]
            .marginMask    |= 1 << side
        }

        .limited = .limited or other.limited
    }

    // The padding in pixels that a cell takes on one side: its own margin, else the table's, else Writer's default.
    mtd const cellPadding(cell: *const TablePaint, side: u64)->f32
    {
        if cell.marginMask & (1 << side)
        {
            return cell.margins[side] / 15
        }

        if .marginMask & (1 << side)
        {
            return .margins[side] / 15
        }

        return DefaultCellMargins[side] / 15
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

    // The edge a cell declares on one side, if any.
    mtd const declaredEdge(cell: *const TablePaint, side: u64)->TableEdgeCarry
    {
        var result: #returntype
        let edge = cell.edges[side]
        if edge.count
        {
            result.edge     = edge
            result.width    = cell.edgeWidths[side]
            result.rank     = cell.edgeRanks[side]
            result.declared = true
        }

        return result
    }

    // The pixels a Word border of `width` eighth-points covers on the reading canvas.
    mtd const edgePixels(width: f32)->f32 => Math.max(width / 6, 1.0_f32)

    // The edge the table gives a cell on one side: the inside edge, or on the outer side the table's outer edge.
    mtd const tableEdge(side: u64)->TableEdgeCarry
    {
        var result: #returntype
        if .edges[side].count
        {
            result.edge  = .edges[side]
            result.width = .edgeWidths[side]
            result.rank  = .edgeRanks[side]
        }

        return result
    }

    // The edge a cell paints where it meets the cell before it. Each cell takes the border it declares, or the
    // table's inside border, on its side of the shared edge. Of two visible borders the better style wins (a double
    // line over a single one over a dashed or dotted one), then the wider, and the cell that follows the edge wins
    // a tie. A border that is declared absent gives way to a visible one, whether the cell before declares it or
    // inherits it from the table, but it hides the table's border on its own side. On the table's outer edge the
    // cell's own border replaces the table's, and a cell that declares none shows the table's. The left edge of a
    // vertically merged cell shows no border that nothing declares.
    mtd const sharedEdge(cell: *const TablePaint,
                         side: u64,
                         neighbour: TableEdgeCarry,
                         inner: bool,
                         insideSide,
                         outerSide: u64,
                         merged: bool)->TableEdgeCarry
    {
        var result: #returntype
        let own = cell.edges[side]
        if not inner
        {
            return own == "none" ? result : .outerEdge(cell, side, outerSide)
        }

        if merged and not neighbour.declared and (not own.count or own == "none")
        {
            return result
        }

        let before = neighbour.declared ? neighbour : .tableEdge(insideSide)
        if own == "none"
        {
            if before.edge.count and before.edge != "none"
            {
                return before
            }

            result.edge = own
            return result
        }

        var ownEdge = cell.declaredEdge(cell, side)
        if not own.count
        {
            ownEdge = .tableEdge(insideSide)
        }

        if before.edge == "none" or not before.edge.count
        {
            return ownEdge
        }

        if not ownEdge.edge.count
        {
            return before
        }

        if ownEdge.rank != before.rank
        {
            return ownEdge.rank > before.rank ? ownEdge : before
        }

        return ownEdge.width >= before.width ? ownEdge : before
    }

    // The border of a cell on the table's outer edge: its own, else the table's.
    mtd const outerEdge(cell: *const TablePaint, side, outerSide: u64)->TableEdgeCarry
    {
        if cell.edges[side].count
        {
            return .declaredEdge(cell, side)
        }

        return .tableEdge(outerSide)
    }

    // `left` and `above` are the edges the cells before and above handed over, and `deferRight` and
    // `deferBottom` tell that the cells after and below paint the edges shared with this one instead.
    mtd const appendCellCss(css: *String,
                            cell: *const TablePaint,
                            innerRow,
                            innerColumn: bool,
                            position: TableCellPosition,
                            left,
                            above: TableEdgeCarry,
                            deferRight,
                            deferBottom,
                            lastRow,
                            lastCell,
                            merged: bool)->TableCellEdges
    {
        var result: #returntype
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
            var edge = TableEdgeCarry{edge: cell.edges[index], width: cell.edgeWidths[index], rank: cell.edgeRanks[index]}
            if index == cast(u64, TableEdge.Top)
            {
                // Paint one side of each shared edge: the cell after it, which sees both candidates.
                edge = .sharedEdge(cell, index, above, innerRow, cast(u64, TableEdge.InsideHorizontal), cast(u64, TableEdge.Top), false)
            }
            else if index == cast(u64, TableEdge.Left)
            {
                edge = .sharedEdge(cell, index, left, innerColumn, cast(u64, TableEdge.InsideVertical), cast(u64, TableEdge.Left), merged)
            }
            else if index == cast(u64, TableEdge.Bottom)
            {
                if deferBottom
                {
                    result.bottom = .declaredEdge(cell, index)
                    continue
                }

                if lastRow and cell.edges[index] != "none"
                {
                    edge = .outerEdge(cell, index, index)
                }
            }
            else if index == cast(u64, TableEdge.Right)
            {
                if deferRight
                {
                    result.right = .declaredEdge(cell, index)
                    continue
                }

                if lastCell and cell.edges[index] != "none"
                {
                    edge = .outerEdge(cell, index, index)
                }
            }

            if edge.edge.count and edge.edge != "none"
            {
                deref css += Format.toString("border-%:%;", name, edge.edge)
                if index == cast(u64, TableEdge.Left) or index == cast(u64, TableEdge.Right)
                {
                    result.borderX += .edgePixels(edge.width)
                }
            }
        }

        return result
    }
}

// The per-mille weight of the pattern colour in a `w:shd` pattern; stripes and crosses
// average to half coverage.
func shadingCoverage(kind: string)->struct { weight: u32, exact: bool }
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
func readTableFill(token: *const Package.Token)->struct { color: String, limited: bool }
{
    let kind = token.attribute("val") orelse "clear"
    let fill = token.attribute("fill") orelse "auto"
    if kind == "clear" and Package.isRgbHex(fill)
    {
        return {String.from(fill), false}
    }

    let color = token.attribute("color") orelse "auto"
    if kind != "clear" and
       kind != "nil" and
       kind != "none" and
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
    inMargins: bool
}

impl TablePaintReader
{
    mtd start(token: *const Package.Token, borderContainer: string)->bool
    {
        let marginContainer = borderContainer == "tblBorders" ? "tblCellMar" : "tcMar"
        if token.isElement(borderContainer)
        {
            .inBorders = not token.empty
        }
        else if token.isElement(marginContainer)
        {
            .inMargins = not token.empty
        }
        else if .inMargins
        {
            // `start` and `end` are the left and right margins of a left-to-right table.
            var side = 4_u64
            if token.isElement("top")
            {
                side = 0
            }
            else if token.isElement("left") or token.isElement("start")
            {
                side = 1
            }
            else if token.isElement("bottom")
            {
                side = 2
            }
            else if token.isElement("right") or token.isElement("end")
            {
                side = 3
            }

            let kind    = token.attribute("type") orelse "dxa"
            let measure = catch StrConv.toF64(token.attribute("w") orelse "") orelse -1.0
            if side == 4 or (kind != "dxa" and kind != "nil") or measure < 0 or measure > 43200
            {
                .paint.limited = true
                return true
            }

            .paint.margins[side] = kind == "nil" ? 0 : cast(f32, measure)
            .paint.marginMask    |= 1 << side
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
            let line  = kind == "double" ? "double" : (kind == "dashed" ? "dashed" : (kind == "dotted" ? "dotted" : "solid"))
            if (kind != "single" and kind != "double" and kind != "dashed" and kind != "dotted") or
               width < 2 or
               width > 96 or
               (color != "auto" and not Package.isRgbHex(color)) or
               (token.attribute("space") orelse "0") != "0"
            {
                .paint.limited = true
                return true
            }

            // Word stores widths in eighth-points and draws each line of a double border that wide, with a gap of
            // the same width between them; the reading canvas needs three pixels to show the two lines.
            var unit = Math.max(cast(f32, width) / 6, 1.0_f32)
            var span = cast(f32, width)
            if kind == "double"
            {
                unit = Math.max(cast(f32, width) / 2, 3.0_f32)
                span = unit * 6
            }

            .paint.edges[index]      = color == "auto" ? Format.toString("%{f4}px %", unit, line) : Format.toString("%{f4}px % #%", unit, line, color)
            .paint.edgeWidths[index] = span
            .paint.edgeRanks[index]  = kind == "double" ? 2 : (kind == "single" ? 1 : 0)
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
        else if token.isElement(borderContainer == "tblBorders" ? "tblCellMar" : "tcMar")
        {
            .inMargins = false
        }
    }
}

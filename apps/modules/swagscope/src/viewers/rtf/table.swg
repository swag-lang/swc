#global internal
#global namespace Viewers.Rtf

using Core

enum CellMerge
{
    None
    First         // Opens a run of merged cells.
    Continued     // Belongs to the cell before it, or above it.
}

// The definition that `\cellx` closes.
struct CellFormat
{
    end:        s32     // Twips from the text margin to the right edge.
    edges:      [4] Edge
    declared:   [4] bool     // The cell states the edge, even when it states none.
    fill:       u32     = Swag.U32.Max
    pattern:    u32     = Swag.U32.Max
    coverage:   u32     // Hundredths of a percent of the pattern color over the fill.
    padding:    [4] s32 = [-1, -1, -1, -1]
    vertical:   Alignment     // `Center` or `Right`, for a text in the middle or at the bottom.
    horizontal: CellMerge
    upward:     CellMerge
}

struct RowFormat
{
    cells:     Array!{CellFormat}
    next:      CellFormat     // The cell that the following `\cellx` closes.
    left:      s32
    gap:       s32
    height:    s32
    alignment: Alignment
    edges:     [6] Edge     // The four sides, then the edges between rows and between columns.
    padding:   [4] s32 = [-1, -1, -1, -1]
}

struct TableRow
{
    format: RowFormat
    cells:  Array!{String}
}

// The cells of a line read so far and the lines of the table above it.
struct TableLevel
{
    cell:  String
    cells: Array!{String}
    rows:  Array!{TableRow}
}

// More cells than Word allows in one row.
private const MaxCells = 256

// Boundaries this close draw one column.
private const ColumnTolerance = 20

impl RowFormat
{
    // Applies a row or cell control. Returns false when `word` is not one.
    mtd read(word: string, number: s32)->bool
        where ends .cells
    {
        let distance = Math.clamp(number, -31680, 31680)
        switch word
        {
        case "trgaph":
            .gap = Math.max(distance, 0)

        case "trleft":
            .left = distance

        case "trrh":
            .height = distance

        case "trql":
            .alignment = .Left

        case "trqc":
            .alignment = .Center

        case "trqr":
            .alignment = .Right

        case "trpaddt":
            .padding[cast(u64, Side.Top)] = Math.max(distance, 0)

        case "trpaddl":
            .padding[cast(u64, Side.Left)] = Math.max(distance, 0)

        case "trpaddb":
            .padding[cast(u64, Side.Bottom)] = Math.max(distance, 0)

        case "trpaddr":
            .padding[cast(u64, Side.Right)] = Math.max(distance, 0)

        // Word swaps the names of the top and left margins of a cell.
        case "clpadl":
            .next.padding[cast(u64, Side.Top)] = Math.max(distance, 0)

        case "clpadt":
            .next.padding[cast(u64, Side.Left)] = Math.max(distance, 0)

        case "clpadb":
            .next.padding[cast(u64, Side.Bottom)] = Math.max(distance, 0)

        case "clpadr":
            .next.padding[cast(u64, Side.Right)] = Math.max(distance, 0)

        case "clmgf":
            .next.horizontal = .First

        case "clmrg":
            .next.horizontal = .Continued

        case "clvmgf":
            .next.upward = .First

        case "clvmrg":
            .next.upward = .Continued

        case "clvertalt":
            .next.vertical = .Left

        case "clvertalc":
            .next.vertical = .Center

        case "clvertalb":
            .next.vertical = .Right

        case "clcbpat":
            .next.fill = cast(u32, Math.max(number, 0))

        case "clcfpat":
            .next.pattern = cast(u32, Math.max(number, 0))

        case "clshdng":
            .next.coverage = cast(u32, Math.clamp(number, 0, 10000))

        case "cellx":
            if .cells.count < MaxCells
            {
                .next.end = Math.clamp(number, -31680, 63360)
                .cells.add(.next)
            }

            .next = {}

        default:
            return false
        }

        return true
    }

    mtd const cellEdge(index: u64, side: Side, firstRow, lastRow: bool)->Edge
    {
        let slot = cast(u64, side)
        if index < .cells.count and .cells[index].declared[slot]
        {
            return .cells[index].edges[slot]
        }

        switch #complete side
        {
        case .Top:    return firstRow ? .edges[0] : .edges[4]
        case .Bottom: return lastRow ? .edges[2] : .edges[4]
        case .Left:   return index ? .edges[5] : .edges[1]
        case .Right:  return index + 1 < .cells.count ? .edges[5] : .edges[3]
        }
    }

    mtd const cellPadding(index, slot: u64)->s32
    {
        if index < .cells.count and .cells[index].padding[slot] >= 0
        {
            return .cells[index].padding[slot]
        }

        if .padding[slot] >= 0
        {
            return .padding[slot]
        }

        return slot % 2 ? .gap : 0
    }
}

// One cell as it is drawn: where it stands on the columns of the whole table, and what it covers.
private struct PlacedCell
{
    source:     u64     // Its rank in the row definition.
    lastSource: u64     // The last cell merged into it.
    column:     u64
    columnEnd:  u64
    rows:       u64 = 1
    lastRow:    u64     // The row that gives its bottom edge.
    covered:    bool
    html:       String
}

// The cell that a vertical merge opened on a column.
private struct MergeOrigin
{
    row:  u64
    cell: u64
    open: bool
}

private struct TablePlan
{
    bounds: Array!{s32}
    rows:   Array!{Array!{PlacedCell}}
}

private impl TablePlan
{
    // The column boundary at `position`, which every row's edges are gathered in.
    mtd const boundary(position: s32)->u64
    {
        var low  = 0_u64
        var high = .bounds.count
        while low < high
        {
            let middle = (low + high) / 2
            if .bounds[middle] + ColumnTolerance < position
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return Math.min(low, .bounds.count - 1)
    }

    mtd gatherBounds(rows: [..] const TableRow)
    {
        var positions: Array!{s32}
        for ref row in rows where row.format.cells.count
        {
            positions.add(row.format.left)
            for ref cell in row.format.cells
            {
                positions.add(cell.end)
            }
        }

        positions.sort()
        for position in positions where .bounds.isEmpty() or position - .bounds[.bounds.count - 1] > ColumnTolerance
        {
            .bounds.add(position)
        }
    }

    // Places each row's cells on the shared columns, folding merged cells into the one that opens their run.
    mtd place(rows: [..] TableRow)
    {
        var above: Array!{MergeOrigin}
        above.resize(.bounds.count + 1)
        for ref row, rowIndex in rows
        {
            var placed: Array!{PlacedCell}
            var below:  Array!{MergeOrigin}
            below.resize(.bounds.count + 1)
            var column = row.format.cells.count ? .boundary(row.format.left) : 0
            for ref html, index in row.cells
            {
                if index >= row.format.cells.count
                {
                    placed.add({source: index, lastSource: index, column: column, columnEnd: column + 1, lastRow: rowIndex, html: #move deref html})
                    column += 1
                    continue
                }

                let format = ref row.format.cells[index]
                let end    = Math.max(.boundary(format.end), column + 1)
                if format.horizontal == .Continued and placed.count
                {
                    let owner = placed.backPtr()
                    owner.columnEnd  = end
                    owner.lastSource = index
                    column = end
                    continue
                }

                var cell = PlacedCell{source: index, lastSource: index, column: column, columnEnd: end, lastRow: rowIndex}
                if format.upward == .Continued and column < above.count and above[column].open
                {
                    let owner = ref .rows[above[column].row][above[column].cell]
                    owner.rows    += 1
                    owner.lastRow = rowIndex
                    cell.covered  = true
                    below[column] = above[column]
                }
                else if format.upward == .First and column < below.count
                {
                    below[column] = {rowIndex, placed.count, true}
                }

                if not cell.covered
                {
                    cell.html = #move deref html
                }

                placed.add(#move cell)
                column = end
            }

            .rows.add(#move placed)
            above = #move below
        }
    }
}

// Draws the rows read so far as one table and forgets them.
func renderTable(rows: [..] TableRow, colors: [..] const String)->String
{
    var plan: TablePlan
    plan.gatherBounds(rows)
    if plan.bounds.isEmpty()
    {
        // The rows carry no geometry: their cells share the width of the page.
        var result: String = "<table>"
        for ref row in rows
        {
            result += "<tr>"
            for html in row.cells
            {
                result += "<td>"
                result += html.isEmpty() ? "<br>" : html.toString()
                result += "</td>"
            }

            result += "</tr>"
        }

        result += "</table>"
        return result
    }

    plan.place(rows)
    let first = ref rows[0].format
    var result: String = "<table style=\""
    switch first.alignment
    {
    case .Center: result += "margin-left:auto;margin-right:auto;"
    case .Right:  result += "margin-left:auto;"
    default:      result += Format.toString("margin-left:%px;", pixels(plan.bounds[0]))
    }

    var columns = plan.bounds.count - 1
    for ref cells in plan.rows
    {
        for ref cell in cells
        {
            columns = Math.max(columns, cell.columnEnd)
        }
    }

    // A row with more cells than boundaries leaves the width of its last columns to their contents.
    if columns == plan.bounds.count - 1
    {
        result += Format.toString("width:%px;", pixels(plan.bounds[columns] - plan.bounds[0]))
    }

    result += "\"><colgroup>"
    for index in plan.bounds.count - 1
    {
        result += Format.toString("<col style=\"width:%px;\">", pixels(plan.bounds[index + 1] - plan.bounds[index]))
    }

    result += "</colgroup>"

    // The bottom edge that the row above drew on each column, so that a shared edge is painted once.
    var ruled: Array!{bool}
    ruled.resize(plan.bounds.count + 1)
    for ref cells, rowIndex in plan.rows
    {
        let row = ref rows[rowIndex].format
        result += "<tr>"
        if cells.count and cells[0].column
        {
            result += Format.toString("<td colspan=\"%\" style=\"padding:0;\"></td>", cells[0].column)
        }

        var ruledBefore = false     // Whether the cell before drew the edge it shares with this one.
        for ref cell in cells
        {
            let bottomRow = ref rows[cell.lastRow].format
            let lastRow   = cell.lastRow + 1 == rows.count
            var edges: [4] Edge
            edges[cast(u64, Side.Top)]    = row.cellEdge(cell.source, .Top, rowIndex == 0, lastRow)
            edges[cast(u64, Side.Left)]   = row.cellEdge(cell.source, .Left, rowIndex == 0, lastRow)
            edges[cast(u64, Side.Right)]  = row.cellEdge(cell.lastSource, .Right, rowIndex == 0, lastRow)
            edges[cast(u64, Side.Bottom)] = bottomRow.cellEdge(cell.source, .Bottom, rowIndex == 0, lastRow)
            if ruledBefore
            {
                edges[cast(u64, Side.Left)].style = .None
            }

            ruledBefore = edges[cast(u64, Side.Right)].style != .None
            if cell.covered
            {
                continue
            }

            if ruled[Math.min(cell.column, ruled.count - 1)]
            {
                edges[cast(u64, Side.Top)].style = .None
            }

            for column in cell.column until Math.min(cell.columnEnd, ruled.count)
            {
                ruled[column] = edges[cast(u64, Side.Bottom)].style != .None
            }

            result += "<td"
            if cell.columnEnd - cell.column > 1
            {
                result += Format.toString(" colspan=\"%\"", cell.columnEnd - cell.column)
            }

            if cell.rows > 1
            {
                result += Format.toString(" rowspan=\"%\"", cell.rows)
            }

            result += " style=\""
            var inner = 0.0_f64     // The height that the edges and the padding take.
            var padding: [4] s32
            for name, side in SideNames
            {
                padding[side] = row.cellPadding(cell.source, side)
                if edges[side].style != .None
                {
                    result += Format.toString("border-%:%;", name, edges[side].css(colors))
                }

                if side == cast(u64, Side.Top) or side == cast(u64, Side.Bottom)
                {
                    inner += cast(f64, padding[side]) / 15 + edges[side].pixels()
                }
            }

            result += Format.toString("padding:%px %px %px %px;", pixels(padding[0]), pixels(padding[3]), pixels(padding[2]), pixels(padding[1]))
            if cell.source < row.cells.count
            {
                appendCellPaint(ref result, ref row.cells[cell.source], colors)
            }

            if row.height
            {
                // The reading canvas adds the padding and the painted borders to the height of a cell.
                let height = Math.abs(cast(f64, row.height)) / 15 - inner
                result += Format.toString("min-height:%px;", decimal(Math.max(height, 0)))
            }

            result += "\">"
            result += cell.html.isEmpty() ? "<br>" : cell.html.toString()
            result += "</td>"
        }

        result += "</tr>"
    }

    result += "</table>"
    return result
}

private func appendCellPaint(output: *String, cell: *const CellFormat, colors: [..] const String)
{
    func channels(colors: [..] const String, index: u32, automatic: u32)->u32
    {
        if index >= colors.count or colors[index].isEmpty()
        {
            return automatic
        }

        return catch StrConv.toU32(Format.toString("0x%", colors[index])) orelse automatic
    }

    let named = cell.fill < colors.count and not colors[cell.fill].isEmpty()
    if named or cell.coverage
    {
        // A pattern reads as its two colors mixed by the share of the cell that it covers.
        let back = channels(colors, cell.fill, 0xFFFFFF)
        let ink  = channels(colors, cell.pattern, 0)
        var fill = 0_u32
        for shift in [16_u32, 8, 0]
        {
            let mixed = ((back >> shift) & 255) * (10000 - cell.coverage) + ((ink >> shift) & 255) * cell.coverage
            fill |= ((mixed + 5000) / 10000) << shift
        }

        deref output += Format.toString("background-color:#%{X02}%{X02}%{X02};", (fill >> 16) & 255, (fill >> 8) & 255, fill & 255)
        let luma = ((fill >> 16) & 255) * 299 + ((fill >> 8) & 255) * 587 + (fill & 255) * 114
        if luma < 60000
        {
            // Automatic text turns light on a dark fill, as Word and Writer do.
            deref output += "color:#FFFFFF;"
        }
    }

    switch cell.vertical
    {
    case .Center: deref output += "vertical-align:middle;"
    case .Right:  deref output += "vertical-align:bottom;"
    default:      deref output += "vertical-align:top;"
    }
}

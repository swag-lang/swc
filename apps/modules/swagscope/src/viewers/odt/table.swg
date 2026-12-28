#global internal
#global namespace Viewers.Odt

using Core

struct ColumnHint
{
    css:    String
    share:  f64
    count:  u32        // The column definition repeats this many times.
    points: f64        // The authored width in points, or 0.
    cell:   String     // The style of the cells of this column that name none.
}

// One cell of an open table: where its content lies in the projection, and what its style asks for.
struct TableCell
{
    start:   u64
    end:     u64
    columns: u32 = 1
    rows:    u32 = 1
    count:   u32 = 1     // The cell repeats this many times in its row.
    look:    Odf.CellLook
    css:     String
    top:     f64     // Padding, in points.
    bottom:  f64
    filled:  bool     // It holds a table that takes the whole cell.
}

struct TableRow
{
    first:   u64     // Its first cell, in `Table.cells`.
    count:   u32 = 1
    header:  bool
    css:     String
    fill:    String
    minimum: f64      // The authored height in points, or 0.
    exact:   bool     // The content cannot exceed it.
}

// One table waits here until its end, when every cell knows its neighbors: the columns can then share the width,
// and one line is drawn where two cells meet.
struct Table
{
    hints:      Array!{ColumnHint}
    columns:    u32
    flushed:    bool
    width:      f64             // The authored width in points, or 0.
    share:      f64             // The authored width as a percentage of the column, or 0.
    widths:     Array!{f64}     // The estimated width of each column in points, once the first row has laid them out.
    startAt:    u64             // Where the table starts in the projection.
    cursor:     u32             // The column the next cell of the open row takes.
    rowHeight:  f64             // The tallest cell of the open row so far, in points.
    rowMinimum: f64             // The authored minimum height of the open row.
    height:     f64             // The estimated height of the rows so far.
    css:        String
    separate:   bool     // Each cell draws its own borders, next to those of its neighbors.
    rightFirst: bool     // The first column is the rightmost.
    inCell:     bool     // The table belongs to a cell of another one.
    fills:      bool     // It takes the whole cell.
    outside:    [Odf.CellSide] bool     // The sides on which that cell draws the border.
    open:       bool     // Its last cell still receives content.
    header:     bool     // The open rows repeat on each page.
    cells:      Array!{TableCell}
    rows:       Array!{TableRow}
}

impl Table
{
    // The style of the cells in a column that name none.
    mtd const columnCell(column: u32)->String
    {
        var end = 0_u32
        for hint in .hints
        {
            end += hint.count
            if column < end
            {
                return hint.cell
            }
        }

        return {}
    }
}

private const RowLimit  = 65536_u64
private const CellLimit = 262144_u64
private const GridLimit = 1024 * 1024_u64
private const GridSlots = 256_u64

// A cell where it stands in the grid, with the borders it draws.
private struct PlacedCell
{
    source:  u64
    row:     u64
    column:  u64
    rows:    u64
    columns: u64
    own:     [Odf.CellSide] Odf.EdgeLine     // The authored borders.
    lines:   [Odf.CellSide] Odf.EdgeLine
    leaves:  [2] bool     // The cells before it, and those above it, draw the edge they share with this one.
}

// The edge two cells share takes the wider line, then a double one, then a solid one, then that of the first cell.
private func strongerLine(first, second: Odf.EdgeLine)->Odf.EdgeLine
{
    if second.kind == .None or first.kind == .None
    {
        return first.kind == .None ? second : first
    }

    if first.width != second.width
    {
        return first.width > second.width ? first : second
    }

    return second.kind > first.kind ? second : first
}

private func sameLine(first, second: Odf.EdgeLine)->bool
{
    return first.kind == second.kind and (first.kind == .None or (first.width == second.width and first.color == second.color))
}

// The pixels that a line covers: whole ones, so that a hairline never falls between two of them.
private func linePixels(line: *const Odf.EdgeLine)->f32
{
    if line.kind == .None
    {
        return 0
    }

    return Math.max(cast(f32, Math.round(line.width * 4 / 3)), line.kind == .Double ? 3.0_f32 : 1.0_f32)
}

private struct TableGrid
{
    cells:   Array!{PlacedCell}
    slots:   Array!{u32}     // One more than the index of the cell that covers each slot, row by row. Empty for a large table.
    columns: u64
    rows:    u64
}

private impl TableGrid
{
    // Gives each cell the first free place of its row, as the page that shows the table does.
    mtd place(table: *const Table, rows: [..] const u32) fail
    {
        .rows = rows.count
        var busy: [GridSlots] u64
        for source, row in rows
        {
            let last = source + 1 < table.rows.count ? table.rows[source + 1].first : table.cells.count
            for index in table.rows[source].first until last
            {
                let cell  = ref table.cells[index]
                let width = Math.min(cast(u64, cell.columns), GridSlots)
                for _ in cell.count
                {
                    var column = 0_u64
                    while column + width <= GridSlots
                    {
                        var taken = false
                        for offset in width where busy[column + offset]
                        {
                            taken = true
                        }

                        if not taken
                        {
                            break
                        }

                        column += 1
                    }

                    var placed: PlacedCell
                    placed.source  = index
                    placed.row     = row
                    placed.column  = column
                    placed.columns = width
                    placed.rows    = Math.min(cast(u64, cell.rows), rows.count - row)
                    placed.own     = cell.look.edges
                    placed.lines   = cell.look.edges
                    if column + width <= GridSlots
                    {
                        .columns = Math.max(.columns, column + width)
                        for offset in width
                        {
                            busy[column + offset] = placed.rows
                        }
                    }

                    .cells.add(placed)
                    if .cells.count > CellLimit
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }
            }

            for index in GridSlots where busy[index]
            {
                busy[index] -= 1
            }
        }
    }

    // Finds the cell of each slot, unless the table is too large or has cells outside the grid.
    mtd fillSlots()
    {
        if .rows * .columns > GridLimit or .cells.count >= Swag.U32.Max
        {
            return
        }

        for ref cell in .cells where cell.column + cell.columns > .columns
        {
            return
        }

        .slots.resize(.rows * .columns)
        for ref cell, index in .cells
        {
            for row in cell.rows
            {
                for column in cell.columns
                {
                    .slots[(cell.row + row) * .columns + cell.column + column] = cast(u32, index + 1)
                }
            }
        }
    }

    // The cell on the other side of the edge at `offset` along a side, or null.
    mtd neighbor(cell: *const PlacedCell, side: Odf.CellSide, offset: u64)->maybe *PlacedCell
    {
        var row    = cell.row
        var column = cell.column
        switch side
        {
        case .Left:
            if not column
            {
                return null
            }

            column -= 1
            row    += offset

        case .Right:
            row    += offset
            column += cell.columns

        case .Top:
            if not row
            {
                return null
            }

            row    -= 1
            column += offset

        case .Bottom:
            row    += cell.rows
            column += offset
        }

        if row >= .rows or column >= .columns
        {
            return null
        }

        let slot = .slots[row * .columns + column]
        return slot ? ref .cells[slot - 1] : null
    }

    // The cell after an edge draws it. When the cells before it do not agree on the line, each of them draws its own part.
    mtd leadingLine(cell: *PlacedCell, side, facing: Odf.CellSide)
    {
        let own       = cell.own[side]
        let length    = side == .Top ? cell.columns : cell.rows
        var first:     Odf.EdgeLine
        var strongest: Odf.EdgeLine
        var agree     = true
        var contained = true
        for offset in length
        {
            let before = .neighbor(cell, side, offset)
            var line   = own
            if before
            {
                line = strongerLine(before.own[facing], own)
                if side == .Top
                {
                    contained = contained and
                                before.column >= cell.column and
                                before.column + before.columns <= cell.column + cell.columns
                }
                else
                {
                    contained = contained and
                                before.row >= cell.row and
                                before.row + before.rows <= cell.row + cell.rows
                }
            }
            else
            {
                contained = false
            }

            if not offset
            {
                first     = line
                strongest = line
            }

            agree     = agree and sameLine(first, line)
            strongest = strongerLine(strongest, line)
        }

        if agree or not contained
        {
            cell.lines[side] = strongest
            return
        }

        cell.leaves[side == .Top ? 1 : 0] = true
        cell.lines[side] = {}
    }

    mtd trailingLine(cell: *PlacedCell, side, facing: Odf.CellSide)
    {
        let length = side == .Bottom ? cell.columns : cell.rows
        var line: Odf.EdgeLine
        for offset in length
        {
            let after = .neighbor(cell, side, offset)
            if not after
            {
                line = strongerLine(line, cell.own[side])
            }
            else if after.leaves[facing == .Top ? 1 : 0]
            {
                line = strongerLine(line, strongerLine(cell.own[side], after.own[facing]))
            }
        }

        cell.lines[side] = line
    }

    // Draws one line on each edge that two cells share.
    mtd shareLines()
    {
        if .slots.isEmpty()
        {
            return
        }

        for ref cell in .cells
        {
            .leadingLine(cell, .Left, .Right)
            .leadingLine(cell, .Top, .Bottom)
        }

        for ref cell in .cells
        {
            .trailingLine(cell, .Right, .Left)
            .trailingLine(cell, .Bottom, .Top)
        }
    }
}

// The length that turned text takes along the page, in pixels: that of its longest paragraph, with an average glyph.
private func turnedLength(html: string)->f64
{
    var longest  = 0_u64
    var length   = 0_u64
    var inTag    = false
    var inEntity = false
    for c, at in cast([..] const u8, html)
    {
        if c == '<'
        {
            inTag = true
            if at + 3 < html.count and html[at + 1] == '/' and html[at + 2] == 'p'
            {
                longest = Math.max(longest, length)
                length  = 0
            }
        }
        else if c == '>' and inTag
        {
            inTag = false
        }
        else if not inTag
        {
            inEntity = c == '&' or (inEntity and c != ';')
            length   += not inEntity and (c & 0xC0) != 0x80 ? 1 : 0
        }
    }

    return Math.min(cast(f64, Math.max(longest, length)) * 7, 600)
}

// Opens the box of a text that a cell turns by a quarter. The top of the text lies on the left of the cell when it reads
// upwards, and on the right otherwise.
private func openTurnedText(html: *String, look: *const Odf.CellLook, length: f64)
{
    let up     = look.turn < 0
    let angle  = up ? "-90deg" : "90deg"
    let pixels = cast(u32, Math.round(length))
    deref html += Format.toString("<div style=\"position:relative;height:%px\"><div style=\"position:absolute;width:%px;", pixels, pixels)
    if look.align == "middle"
    {
        deref html += Format.toString("left:50%%;top:50%%;transform:translate(-50%%,-50%%) rotate(%)\">", angle)
        return
    }

    let left = up == (look.align != "bottom")
    deref html += left ? "left:0;top:0;transform-origin:0 0;transform:" : "right:0;top:0;transform-origin:100% 0;transform:"
    if look.align != "bottom"
    {
        deref html += Format.toString("translate(0,%px) rotate(%)\">", pixels, angle)
    }
    else
    {
        deref html += Format.toString("rotate(%) translate(0,-100%%)\">", angle)
    }
}

// The side of the page where a table whose first column is the rightmost draws an edge.
private func mirroredSide(side: Odf.CellSide)->Odf.CellSide
{
    switch side
    {
    case .Left:  return .Right
    case .Right: return .Left
    default:     return side
    }
}

private struct TableWriter
{
    table:   *const Table
    source:  string     // The projection the cells lie in.
    grid:    TableGrid
    rows:    Array!{u32}     // The authored row of each row of the grid.
    above:   Array!{f32}     // The widest line above the cells that start in each row.
    below:   Array!{f32}     // The widest line below the cells that end in each row.
    html:    String
    numbers: Globalization.NumberFormatInfo
}

private impl TableWriter
{
    // Writer keeps the text of a row level: a cell with a thin line gets the space that the thickest line takes.
    mtd levelRows()
    {
        .above.resize(.rows.count)
        .below.resize(.rows.count)
        if .table.separate
        {
            return
        }

        for ref cell in .grid.cells
        {
            let last = cell.row + cell.rows - 1
            .above[cell.row] = Math.max(.above[cell.row], linePixels(ref cell.lines[Odf.CellSide.Top]))
            .below[last]     = Math.max(.below[last], linePixels(ref cell.lines[Odf.CellSide.Bottom]))
        }
    }

    // The width of each column. A table inside a cell shares the width that the cell leaves it, and Writer stretches
    // columns that do not add up to the width of their table.
    mtd openTable()
    {
        let table  = .table
        var total  = 0.0_f64
        var points = 0.0_f64
        var shared = not table.hints.isEmpty()
        var sized  = shared
        for hint in table.hints
        {
            total  += hint.share * cast(f64, hint.count)
            points += hint.points * cast(f64, hint.count)
            shared = shared and hint.share > 0
            sized  = sized and hint.points > 0
        }

        let known = table.width > 0 or table.share > 0 or table.fills
        let ratio = not shared and
                    sized and
                    known and
                    (table.inCell or (table.width > 0 and Math.abs(points - table.width) > table.width * 0.01))
        .html += "<table style=\""
        Package.appendHtmlEscaped(ref .html, table.css)
        if table.fills
        {
            .html += "margin:0;width:100%;"
        }
        else if table.inCell
        {
            .html += "max-width:100%;"
        }

        if known and (shared or sized)
        {
            .html += "table-layout:fixed;"
        }

        .html += "\">"
        for at in table.hints.count
        {
            let hint = ref table.hints[table.rightFirst ? table.hints.count - 1 - at : at]
            .html += "<colgroup>"
            for _ in hint.count
            {
                .html += "<col style=\""
                if shared or ratio
                {
                    .html += Format.toString("width:%", .numbers.format(shared ? hint.share * 100 / total : hint.points * 100 / points, 3))
                    .html += "%;"
                }
                else
                {
                    Package.appendHtmlEscaped(ref .html, hint.css.toString())
                }

                .html += "\">"
            }

            .html += "</colgroup>"
        }
    }

    mtd appendLines(cell: *const PlacedCell)
    {
        const Names: [Odf.CellSide] string = ["left", "right", "top", "bottom"]
        for ref line, side in cell.lines where line.kind != .None
        {
            let name = Names[.table.rightFirst ? mirroredSide(side) : side]
            .html += Format.toString("border-%:%px % #%;", name, cast(u32, linePixels(line)), Odf.edgeCss(line.kind), line.color)
        }
    }

    mtd appendCell(placed: *const PlacedCell)
    {
        let cell = ref .table.cells[placed.source]
        let row  = ref .table.rows[.rows[placed.row]]
        .html += "<td"
        if cell.columns > 1
        {
            .html += Format.toString(" colspan=\"%\"", cell.columns)
        }

        if cell.rows > 1
        {
            .html += Format.toString(" rowspan=\"%\"", cell.rows)
        }

        .html += " style=\""
        Package.appendHtmlEscaped(ref .html, cell.css.toString())
        if not cell.look.fill.count and row.fill.count
        {
            .html += Format.toString("background-color:#%;", row.fill)
        }

        // A merged cell covers at least the authored heights of its rows.
        var minimum = row.minimum * 4 / 3
        if placed.rows <= 1
        {
            Package.appendHtmlEscaped(ref .html, row.css.toString())
        }
        else
        {
            minimum = 0
            for offset in placed.rows
            {
                minimum += .table.rows[.rows[placed.row + offset]].minimum * 4 / 3
            }

            if minimum > 0
            {
                .html += Format.toString("box-sizing:border-box;min-height:%px;", .numbers.format(minimum, 3))
            }
        }

        let above = .above[placed.row] - linePixels(ref placed.lines[Odf.CellSide.Top])
        let below = .below[placed.row + placed.rows - 1] - linePixels(ref placed.lines[Odf.CellSide.Bottom])
        if cell.filled
        {
            .html += "padding:0;"
        }
        else if not .table.separate
        {
            if above > 0
            {
                .html += Format.toString("padding-top:%px;", .numbers.format(cell.top * 4 / 3 + above, 3))
            }

            if below > 0
            {
                .html += Format.toString("padding-bottom:%px;", .numbers.format(cell.bottom * 4 / 3 + below, 3))
            }
        }

        .appendLines(placed)
        let content = .source[cell.start until cell.end]
        if not cell.look.turn
        {
            if cell.look.align == "middle" or cell.look.align == "bottom"
            {
                .html += Format.toString("vertical-align:%;", cell.look.align)
            }

            .html += "\">"
            .html += content
            .html += "</td>"
            return
        }

        // Turned text runs along the height of its cell.
        let around = (cell.top + cell.bottom) * 4 / 3 + .above[placed.row] + .below[placed.row + placed.rows - 1]
        let room   = minimum - around
        .html += cell.look.turn < 0 ? "vertical-align:bottom;\">" : "\">"
        openTurnedText(ref .html, ref cell.look, Math.max(row.exact ? 0 : turnedLength(content), room, 8))
        .html += content
        .html += "</div></div></td>"
    }

    mtd write(limit: u64) fail
    {
        for ref row, index in .table.rows
        {
            if .rows.count + row.count > RowLimit
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            for _ in row.count
            {
                .rows.add(cast(u32, index))
            }
        }

        try .grid.place(.table, .rows.toSlice())
        if .table.fills
        {
            // The cell that holds the table draws these borders.
            for ref cell in .grid.cells
            {
                let ends: [Odf.CellSide] bool = [cell.column == 0,
                                                 cell.column + cell.columns >= .grid.columns,
                                                 cell.row == 0,
                                                 cell.row + cell.rows >= .grid.rows]
                for end, side in ends where end and .table.outside[side]
                {
                    cell.own[side]   = {}
                    cell.lines[side] = {}
                }
            }
        }

        if not .table.separate
        {
            .grid.fillSlots()
            .grid.shareLines()
        }

        .levelRows()
        .openTable()
        var at     = 0_u64
        var header = false
        for source, row in .rows
        {
            if .table.rows[source].header != header
            {
                header = not header
                .html  += header ? "<thead>" : "</thead>"
            }

            .html += "<tr>"
            var end = at
            while end < .grid.cells.count and .grid.cells[end].row == row
            {
                end += 1
            }

            for index in end - at
            {
                .appendCell(ref .grid.cells[.table.rightFirst ? end - 1 - index : at + index])
                if .html.count > limit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }
            }

            .html += "</tr>"
            at    = end
        }

        .html += header ? "</thead></table>" : "</table>"
    }
}

// Writes a finished table. `source` is the projection that its cells lie in, which the result replaces from the start
// of the table on.
func tableHtml(table: *const Table, source: string, limit: u64)->String fail
{
    // Tags that close in the wrong order can leave a cell outside the projection.
    var valid = table.startAt <= source.count
    for ref cell in table.cells
    {
        valid = valid and cell.start <= cell.end and cell.end <= source.count
    }

    if not valid
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    var writer = TableWriter{table: table, source: source}
    try writer.write(limit)
    return #move writer.html
}

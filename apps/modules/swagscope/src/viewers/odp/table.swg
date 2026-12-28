#global internal
#global namespace Viewers.Odp

using Core

private const DrawColumnLimit = 64_u64
private const DrawRowLimit    = 256_u64
private const DrawCellLimit   = 4096_u64

private struct DrawCell
{
    row:        u64
    column:     u64
    rowSpan:    u64 = 1
    columnSpan: u64 = 1
    paint:      Paint
    html:       String
    reading:    String
}

// A table of a drawing page, whose lengths scale with the fitted canvas, and its reading form.
struct DrawTable
{
    html:    String
    reading: String
    plain:   String
    limited: bool
}

private struct DrawGrid
{
    widths:  Array!{f64}        // Canvas pixels, or 0 for a column that takes what is left.
    looks:   Array!{String}     // The default cell style of each column.
    heights: Array!{f64}
    cells:   Array!{DrawCell}
    slots:   Array!{u32}
}

private impl DrawGrid
{
    // The cell that covers a slot, or nothing outside the table.
    mtd const cellAt(row, column: u64)->maybe *const DrawCell
    {
        if row >= .heights.count or column >= .widths.count
        {
            return null
        }

        let index = .slots[row * .widths.count + column]
        return index == Swag.U32.Max ? null : ref .cells[index]
    }

    // The line between a cell and what follows it on one side: the wider of the two that meet there.
    mtd const edge(cell: *const DrawCell, side: CellSide)->CellEdge
    {
        var result = cell.paint.edges[cast(u64, side)]
        var other: maybe *const DrawCell = null
        switch #complete side
        {
        case .Left:
            if cell.column
            {
                other = .cellAt(cell.row, cell.column - 1)
            }

        case .Top:
            if cell.row
            {
                other = .cellAt(cell.row - 1, cell.column)
            }

        case .Right:
            other = .cellAt(cell.row, cell.column + cell.columnSpan)

        case .Bottom:
            other = .cellAt(cell.row + cell.rowSpan, cell.column)
        }

        if other
        {
            let facing = side == .Left ? CellSide.Right : side == .Right ? CellSide.Left : side == .Top ? CellSide.Bottom : CellSide.Top
            let next   = other.paint.edges[cast(u64, facing)]
            if next.width > result.width
            {
                result = next
            }
        }

        return result
    }

    mtd const render(pageWidth: f32)->struct {html: String, reading: String}
    {
        var result: #returntype
        var known   = 0.0_f64
        var unknown = 0_u64
        for width in .widths
        {
            known   += width
            unknown += width > 0 ? 0_u64 : 1_u64
        }

        // A column without a width of its own takes an equal share of the table.
        let share = known > 0 and unknown < .widths.count ? known / cast(f64, .widths.count - unknown) : 1.0_f64
        let total = known + share * cast(f64, unknown)
        result.html    = "<table style=\"width:100%;border-collapse:collapse;table-layout:fixed\"><colgroup>"
        result.reading = "<table style=\"border-collapse:collapse\"><tbody>"
        for width in .widths
        {
            result.html += Format.toString("<col style=\"width:%{f4}%%\">", (width > 0 ? width : share) / total * 100)
        }

        result.html += "</colgroup><tbody>"
        let vw   = 100 / cast(f64, pageWidth)
        var next = 0_u64
        for row in .heights.count
        {
            result.html    += "<tr>"
            result.reading += "<tr>"
            while next < .cells.count and .cells[next].row == row
            {
                let cell = ref .cells[next]
                var spans: String
                if cell.columnSpan > 1
                {
                    spans += Format.toString(" colspan=\"%\"", cell.columnSpan)
                }

                if cell.rowSpan > 1
                {
                    spans += Format.toString(" rowspan=\"%\"", cell.rowSpan)
                }

                var height = 0.0_f64
                for offset in cell.rowSpan where row + offset < .heights.count
                {
                    height += .heights[row + offset]
                }

                const Sides = [CellSide.Left, .Top, .Right, .Bottom]
                let paint = ref cell.paint
                result.html += Format.toString("<td% style=\"box-sizing:border-box;overflow-wrap:anywhere;min-height:%{f4}vw;padding:%{f4}vw %{f4}vw %{f4}vw %{f4}vw;vertical-align:%;",
                                               spans,
                                               height * vw,
                                               paint.inset[1] * vw,
                                               paint.inset[2] * vw,
                                               paint.inset[3] * vw,
                                               paint.inset[0] * vw,
                                               paint.centered == .On ? "middle" : paint.bottomed == .On ? "bottom" : "top")
                for name, index in ["left", "top", "right", "bottom"]
                {
                    // Every line belongs to the cell before it, and only the first row and column draw theirs.
                    let drawn = index >= 2 or (index == 0 and not cell.column) or (index == 1 and not cell.row)
                    let edge  = drawn ? .edge(cell, Sides[index]) : CellEdge{}
                    if edge.width > 0
                    {
                        result.html += Format.toString("border-%:%{f4}vw % #%;", name, edge.width * vw, edge.kind, edge.color)
                    }
                    else
                    {
                        result.html += Format.toString("border-%:0;", name)
                    }
                }

                if paint.fillEnabled != .Off and
                   not paint.fill.isEmpty() and
                   not paint.fillGradient and
                   not paint.fillHatch
                {
                    let color = catch StrConv.toU32(Format.toString("0x%", paint.fill)) orelse 0
                    result.html += Format.toString("background-color:rgba(%,%,%,%{f3});", (color >> 16) & 255, (color >> 8) & 255, color & 255, paint.fillAlpha)
                }

                result.html    += "\">"
                result.html    += cell.html
                result.html    += "</td>"
                result.reading += Format.toString("<td% style=\"border:1px solid #c0c0c0;padding:4px 8px\">%</td>", spans, cell.reading)
                next           += 1
            }

            result.html    += "</tr>"
            result.reading += "</tr>"
        }

        result.html    += "</tbody></table>"
        result.reading += "</tbody></table>"
        return result
    }
}

impl DrawTable
{
    func read(source: string, styles: *const Styles, pageWidth: f32, base: Docx.RunFormat, slideNumber: u64)->DrawTable fail
    {
        func repeats(token: *const Package.Token, name: string, limit: u64)->u64 fail
        {
            let value = catch StrConv.toU64(token.attribute(name) orelse "1") orelse 0
            if not value or value > limit
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }

            return value
        }

        var result:   #returntype
        var grid:     DrawGrid
        var scan      = Package.Scanner.create(source)
        var token:    Package.Token
        var depth     = 0_u64
        var inTable   = Swag.U64.Max
        var cellDepth = Swag.U64.Max
        var cellAt    = 0_u64
        var column    = 0_u64
        var rowLook:  String
        var cell:     DrawCell
        var cellLook: String
        while true
        {
            let at = scan.offset
            if not scan.next(ref token)
            {
                break
            }

            if token.kind == .Start
            {
                depth += 1
                if inTable == Swag.U64.Max
                {
                    if token.isElement("table")
                    {
                        inTable = depth
                    }
                }
                else if cellDepth != Swag.U64.Max
                {
                    // A table inside a cell reads as its text.
                    result.limited = result.limited or token.isElement("table") or token.isElement("frame")
                }
                else if token.isElement("table-column")
                {
                    let width = styles.typography.lookup(token.attribute("style-name") orelse "", .Column).columnWidth * 4 / 3
                    for try repeats(ref token, "number-columns-repeated", DrawColumnLimit)
                    {
                        grid.widths.add(width)
                        grid.looks.add(String.from(token.attribute("default-cell-style-name") orelse ""))
                    }

                    if grid.widths.count > DrawColumnLimit
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }
                }
                else if token.isElement("table-row")
                {
                    if grid.widths.isEmpty() or grid.heights.count >= DrawRowLimit
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }

                    grid.heights.add(styles.typography.lookup(token.attribute("style-name") orelse "", .Row).rowHeight * 4 / 3)
                    rowLook = token.attribute("default-cell-style-name") orelse ""
                    column  = 0
                    let slot = grid.slots.count
                    grid.slots.resize(Math.max(slot, grid.heights.count * grid.widths.count))
                    for index in slot until grid.slots.count
                    {
                        grid.slots[index] = Swag.U32.Max
                    }

                    if grid.heights.count > 1
                    {
                        result.plain += "\n"
                    }
                }
                else if token.isElement("covered-table-cell") and not grid.heights.isEmpty()
                {
                    column += try repeats(ref token, "number-columns-repeated", DrawColumnLimit)
                }
                else if token.isElement("table-cell") and not grid.heights.isEmpty()
                {
                    let row = grid.heights.count - 1
                    if column >= grid.widths.count or grid.cells.count >= DrawCellLimit
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }

                    cell            = {}
                    cell.row        = row
                    cell.column     = column
                    cell.columnSpan = Math.min(try repeats(ref token, "number-columns-spanned", DrawColumnLimit), grid.widths.count - column)
                    cell.rowSpan    = try repeats(ref token, "number-rows-spanned", DrawRowLimit)
                    cellLook        = token.attribute("style-name") orelse ""
                    if cellLook.isEmpty()
                    {
                        cellLook = rowLook.isEmpty() ? grid.looks[column] : rowLook
                    }

                    cellDepth = depth
                    cellAt    = at
                }
            }

            if token.kind == .End or token.empty
            {
                if depth == cellDepth
                {
                    let look = styles.cellLook(cellLook.toString(), base)
                    cell.paint     = look.paint
                    result.limited = result.limited or look.paint.limited
                    let markup = source[cellAt until scan.offset]
                    let text   = try readText(markup, ref styles.typography, look.run, pageWidth, slideNumber: slideNumber, alignment: look.alignment.toString())
                    let plain  = try readText(markup, ref styles.typography, look.run, pageWidth, readerStyle: true, slideNumber: slideNumber)
                    cell.html      = text.html
                    cell.reading   = plain.html
                    result.limited = result.limited or text.limited
                    var words = text.plain
                    words.trim()
                    words.replace("\n", " ")
                    if column
                    {
                        result.plain += "\t"
                    }

                    result.plain += words

                    // The slots of a cell that spans rows are set before the rows below it are read.
                    let needed = (cell.row + cell.rowSpan) * grid.widths.count
                    let known  = grid.slots.count
                    if needed > known
                    {
                        grid.slots.resize(needed)
                        for index in known until needed
                        {
                            grid.slots[index] = Swag.U32.Max
                        }
                    }

                    for down in cell.rowSpan
                    {
                        for across in cell.columnSpan
                        {
                            grid.slots[(cell.row + down) * grid.widths.count + cell.column + across] = cast(u32, grid.cells.count)
                        }
                    }

                    grid.cells.add(cell)
                    column    += 1
                    cellDepth = Swag.U64.Max
                }

                if depth == inTable
                {
                    break
                }

                depth -= 1
            }
        }

        if grid.cells.isEmpty()
        {
            result.html    = texts().ui_ObjectOmitted
            result.limited = true
            return result
        }

        let markup = grid.render(pageWidth)
        result.html    = markup.html
        result.reading = markup.reading
        return result
    }
}

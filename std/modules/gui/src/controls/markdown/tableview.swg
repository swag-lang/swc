#global internal
#global namespace Markdown

using Core, Pixel

private enum TableAlignment
{
    Left
    Center
    Right
}

private struct TableCell
{
    #[Swag.View]
    view:   *InlineView
    row:    u32
    column: u32
}

#[Swag.Opaque]
struct TableView
{
    using wnd: Wnd

    #[Swag.View]
    late owner:   *View
    cells:        Array!{TableCell}
    alignments:   Array!{TableAlignment}
    rowHeights:   Array!{f32}
    columnWidths: Array!{f32}
    tableWidth:   f32
    columnCount:  u32
    rowCount:     u32
    layoutWidth:  f32
    layoutHeight: f32
}

private const MinColumnWidth = 48_f32
private const CellPadding    = 20_f32

internal func parseTableCells(line: string)->Array!{String}
{
    var result: #returntype
    let trimmed = Latin1.trim(line)
    var start   = 0_u64
    var end     = trimmed.count
    if start < end and trimmed[start] == '|'
    {
        start += 1
    }

    if end > start and trimmed[end - 1] == '|'
    {
        end -= 1
    }

    var cell: String
    var index = start
    while index < end
    {
        if trimmed[index] == '\\' and index + 1 < end and trimmed[index + 1] == '|'
        {
            cell  += "|"
            index += 2
            continue
        }

        if trimmed[index] == '|'
        {
            result.add(String.from(Latin1.trim(cell.toString())))
            cell.clear()
            index += 1
            continue
        }

        cell  += trimmed[index until index + 1]
        index += 1
    }

    result.add(String.from(Latin1.trim(cell.toString())))
    return result
}

impl TableView
{
    mtd clearSearchHighlight()
    {
        for ref cell in .cells
        {
            cell.view.clearSearchHighlight()
        }
    }

    mtd searchMatchCount(text: string)->u64
    {
        var result: u64
        for ref cell in .cells
        {
            result += cell.view.searchMatchCount(text)
        }

        return result
    }

    mtd highlightText(text: string, occurrence: u64 = 0)->bool
    {
        .clearSearchHighlight()
        var remaining = occurrence
        for ref cell in .cells
        {
            let count = cell.view.searchMatchCount(text)
            if remaining < count
            {
                return cell.view.highlightText(text, remaining)
            }

            remaining -= count
        }

        return false
    }

    // Highlights a range of the table's text, whose cells follow each other with a line feed after each.
    mtd highlightRange(start, end: u64)->bool
    {
        .clearSearchHighlight()
        var cellStart: u64
        for ref cell in .cells
        {
            let cellEnd = cellStart + cell.view.textLength
            if start < cellEnd
            {
                return start >= cellStart and cell.view.highlightRange(start - cellStart, Math.min(end, cellEnd) - cellStart)
            }

            cellStart = cellEnd + 1
        }

        return false
    }

    mtd searchMatchRect(result: *Math.Rectangle)->bool
    {
        for ref cell in .cells where cell.view.searchMatchRect(result)
        {
            return true
        }

        return false
    }

    mtd addRow(parent: *Wnd, cells: [..] const String, row: u32, header: bool)
        where ends .cells
        where ends any View.inlineOrder
        where ends parent.children
    {
        for column in .columnCount
        {
            let source = column < cells.count ? cells[column].toString() : ""
            let markup = renderInline(source)
            var content: String
            if header
            {
                content += "<b>"
            }

            content += markup
            if header
            {
                content += "</b>"
            }

            let view = InlineView.create(.owner, parent, content.toString(), .Paragraph)
            view.backgroundStyle = .Transparent
            switch .alignments[column]
            {
            case .Center: view.horizontalAlignment = .Center
            case .Right:  view.horizontalAlignment = .Right
            default:      view.horizontalAlignment = .Left
            }

            .cells.add(TableCell{view, row, column})
        }
    }

    mtd columnOffset(column: u32)->f32
    {
        var result = 0_f32
        for one in column
        {
            result += .columnWidths[one]
        }

        return result
    }

    mtd layout(width: f32)->f32
        where ends .columnWidths
        where ends .rowHeights
    {
        if width <= 0 or not .columnCount
        {
            return 0
        }

        if .layoutWidth == width
        {
            return .layoutHeight
        }

        // Columns take their natural content width; only when the table would overflow the
        // document column do the wide columns shrink, and columns at the floor keep it.
        .columnWidths.clear()
        .columnWidths.resize(.columnCount)
        for ref cell in .cells
        {
            .columnWidths[cell.column] = Math.max(.columnWidths[cell.column], cell.view.naturalWidth() + CellPadding)
        }

        var total = 0_f32
        for ref column in .columnWidths
        {
            deref column = Math.max(deref column, MinColumnWidth)
            total        += deref column
        }

        if total > width
        {
            var flexible = 0_f32
            for column in .columnWidths where column > MinColumnWidth
            {
                flexible += column - MinColumnWidth
            }

            if flexible > 0
            {
                let excess = Math.min(total - width, flexible)
                for ref column in .columnWidths where deref column > MinColumnWidth
                {
                    deref column -= (deref column - MinColumnWidth) / flexible * excess
                }
            }

            total = 0
            for column in .columnWidths
            {
                total += column
            }
        }

        .tableWidth = Math.min(total, width)
        .rowHeights.clear()
        for row in .rowCount
        {
            var height = 38_f32
            for ref cell in .cells where cell.row == row
            {
                height = Math.max(height, cell.view.preferredHeight(Math.max(.columnWidths[cell.column] - CellPadding, 1)) + 12)
            }

            .rowHeights.add(height)
        }

        var y = 0_f32
        for row in .rowCount
        {
            for ref cell in .cells where cell.row == row
            {
                let x = .columnOffset(cell.column)
                cell.view.setPosition(Math.Rectangle{x + 10, y + 4, Math.max(.columnWidths[cell.column] - CellPadding, 1), .rowHeights[row] - 8})
            }

            y += .rowHeights[row]
        }

        .layoutWidth  = width
        .layoutHeight = y
        return y
    }

    mtd preferredHeight(width: f32)->f32
        where ends .columnWidths
        where ends .rowHeights => .layout(width)

    func create(owner: *View, parent: *Wnd, source: string)->*TableView
        where result keeps owner
        where result keeps parent
        where ends owner
        where ends parent
    {
        let result = Wnd.create!{TableView}(parent, "gui.markdown.table")
        result.owner = owner
        result.backgroundStyle = .View
        let lines = Tokenize.splitLines(source)
        if lines.count < 2
        {
            return result
        }

        let headers    = parseTableCells(lines[0])
        let separators = parseTableCells(lines[1])
        result.columnCount = cast(u32, Math.max(headers.count, separators.count))
        for column in result.columnCount
        {
            let separator = column < separators.count ? Latin1.trim(separators[column].toString()) : ""
            let left      = separator.count and separator[0] == ':'
            let right     = separator.count and separator[separator.count - 1] == ':'
            var alignment = TableAlignment.Left
            if left and right
            {
                alignment = .Center
            }
            else if right
            {
                alignment = .Right
            }

            result.alignments.add(alignment)
        }

        result.addRow(result, headers.toSlice(), 0, true)
        result.rowCount = 1
        for index in 2 until lines.count
        {
            if not (Latin1.trim(lines[index])).count
            {
                continue
            }

            let row = parseTableCells(lines[index])
            result.addRow(result, row.toSlice(), result.rowCount, false)
            result.rowCount += 1
        }

        return result
    }
}

impl IWnd for TableView
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let rect    = .clientRect()
        let painter = evt.paintContext.painter
        discard .layout(rect.width)

        // No box and no column rules: the columns are separated by air, the head by a firmer rule
        // under it, and each row from the next by a hairline.
        let colors = .themeColors()
        var y      = 0_f32
        for height, row in .rowHeights
        {
            y += height
            if row == .rowHeights.count - 1
            {
                break
            }

            painter.fillRect(Math.Rectangle{0, y - 1, .tableWidth, 1}, row == 0 ? colors.strongLine : colors.line)
        }
    }

    mtd impl onThemeEvent(_: *ThemeEvent)
    {
        for ref cell in .cells
        {
            cell.view.layoutWidth = 0
        }

        .layoutWidth = 0
        .invalidate()
    }
}

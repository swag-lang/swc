#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const PrintColumns     = 6_u64
private const PrintRows        = 40_u64
private const PrintPageLimit   = 512_u64
private const PrintCellLimit   = 80_000_u64
private func printTextLimit()->u64 => Hardware.memoryShare(8 * 1024 * 1024_u64)
private const PrintPixelLimit  = 4352.0_f32     // Includes Legal at the shared print writer's 300 dpi.
private const PrintColumnWidth = 80.0_f32
private const PrintRowHeight   = 16.0_f32
private const PrintRowHeading  = 38.0_f32
private const PrintGridTop     = 24.0_f32
private const PrintPageSize    = Math.Point{520, 682}

private struct PrintGeometry
{
    size:     Math.Point     = PrintPageSize
    content:  Math.Rectangle = {0, 0, PrintPageSize.x, PrintPageSize.y}
    columns:  u64            = PrintColumns
    rows:     u64            = PrintRows
    authored: bool
}

private impl PrintGeometry
{
    func fromPaper(paper: *const WorksheetPrintPaper)->PrintGeometry
    {
        if not paper.authored
        {
            return {}
        }

        let size   = paper.landscape ? Math.Point{paper.portrait.y, paper.portrait.x} : paper.portrait
        var margin = paper.margins

        // A margin pair must leave room for the headings and at least one complete cell.
        if size.x - margin.left - margin.right < PrintRowHeading + PrintColumnWidth + 1
        {
            margin.left  = WorksheetPrintMargin
            margin.right = WorksheetPrintMargin
        }

        if size.y - margin.top - margin.bottom < PrintGridTop + 2 * PrintRowHeight + 1
        {
            margin.top    = WorksheetPrintMargin
            margin.bottom = WorksheetPrintMargin
        }

        let width  = size.x - margin.left - margin.right
        let height = size.y - margin.top - margin.bottom
        return {size, {margin.left, margin.top, width, height},
                cast(u64, Math.floor((width - PrintRowHeading - 1) / PrintColumnWidth)),
                cast(u64, Math.floor((height - PrintGridTop - PrintRowHeight - 1) / PrintRowHeight)), true}
    }
}

private struct PrintCell
{
    column:  u32
    text:    String
    numeric: bool
}

private struct PrintRow
{
    index: u32
    cells: Array!{PrintCell}
}

private struct PrintRowBand
{
    first:  u64
    end:    u64
    titles: bool
}

private struct PrintCapture
{
    grid:        *const Grid
    firstColumn: u32
    positions:   Array!{u32}
    cells:       u64
    bytes:       u64
}

private impl PrintCapture
{
    mtd readRows(first, end: u32, limit: u64)->Array!{PrintRow} fail
    {
        let sheet      = unwrap .grid.sheet
        var result: #returntype
        var nextStored = sheet.findRow(first)
        let last       = sheet.defaultRowHeight > 0 ? end : Math.min(end, sheet.rowCount)
        for index in first until last
        {
            let start = nextStored
            if start < sheet.rows.count and sheet.rows[start].index == index
            {
                nextStored += 1
            }

            if index < sheet.rowCount and .grid.rowOffsets[index + 1] <= .grid.rowOffsets[index]
            {
                continue
            }

            if result.count == limit
            {
                fail Errors.OverflowError{texts().err_PrintTooLarge}
            }

            var row = PrintRow{index: index}
            if start != nextStored
            {
                for ref cell in sheet.rows[start].cells where not cell.covered and cell.text.count and cell.column >= .firstColumn
                {
                    let offset = cell.column - .firstColumn
                    if offset >= .positions.count or .positions[offset] == Swag.U32.Max
                    {
                        continue
                    }

                    if .cells == PrintCellLimit or cell.text.count > printTextLimit() - .bytes
                    {
                        fail Errors.OverflowError{texts().err_PrintTooLarge}
                    }

                    .bytes += cell.text.count
                    .cells += 1
                    row.cells.add(PrintCell{.positions[offset], String.from(cell.text), cell.numeric})
                }
            }

            result.add(#move row)
        }

        return result
    }
}

// Owns the active worksheet's visible values for both print workers. Page bands keep
// the same range and repeated rows at every zoom.
struct PrintPages
{
    name:    String
    rows:    Array!{PrintRow}
    columns: Array!{u32}
    titles:  Array!{PrintRow}
    bands:   Array!{PrintRowBand}
    private geometry: PrintGeometry
}

impl PrintPages
{
    func capture(grid: *const Grid)->PrintPages fail
    {
        let sheet = unwrap grid.sheet
        var result: #returntype
        result.name = sheet.name

        let settings = ref sheet.printSettings
        result.geometry = PrintGeometry.fromPaper(ref settings.paper)
        let hasArea   = settings.area.first.row != Swag.U32.Max
        let firstRow  = hasArea ? settings.area.first.row : 0
        let firstCol  = hasArea ? settings.area.first.column : 0
        let endRow    = hasArea ? settings.area.last.row + 1 : sheet.rowCount
        let endColumn = hasArea ? settings.area.last.column + 1 : sheet.columns.count
        var capture   = PrintCapture{grid: grid, firstColumn: firstCol}

        // The same offsets drive worksheet painting, including current hidden ranges and filters.
        for column in firstCol until endColumn
        {
            if column < sheet.columns.count and grid.columnOffsets[column + 1] <= grid.columnOffsets[column]
            {
                capture.positions.add(Swag.U32.Max)
                continue
            }

            capture.positions.add(cast(u32, result.columns.count))
            result.columns.add(cast(u32, column))
        }

        let bandLimit = PrintPageLimit / result.columnBands()
        if not bandLimit
        {
            fail Errors.OverflowError{texts().err_PrintTooLarge}
        }

        result.rows = try capture.readRows(firstRow, endRow, bandLimit * result.geometry.rows)
        if settings.endTitle - settings.firstTitle < PrintRows
        {
            var titles = try capture.readRows(settings.firstTitle, settings.endTitle, PrintRows - 1)
            if titles.count < result.geometry.rows
            {
                result.titles = #move titles
            }
        }

        try result.buildRowBands(bandLimit)
        return result
    }

    mtd const hasAuthoredPageSetup()->bool => .geometry.authored

    private mtd const columnBands()->u64 => Math.max(1_u64, (.columns.count + .geometry.columns - 1) / .geometry.columns)

    private mtd const count()->u64 => .bands.count * .columnBands()

    private mtd buildRowBands(limit: u64) fail
    {
        var first = 0_u64
        for
        {
            if .bands.count == limit
            {
                fail Errors.OverflowError{texts().err_PrintTooLarge}
            }

            // Preserve leading rows before the title band. A page beginning at or after the
            // title band prints it once, skipping any of its rows already in the body.
            let repeatTitles = not .titles.isEmpty() and (first == .rows.count or .rows[first].index >= .titles[0].index)
            if repeatTitles
            {
                let lastTitle = .titles[.titles.count - 1].index
                while first < .rows.count and .rows[first].index <= lastTitle
                {
                    first += 1
                }
            }

            let capacity = .geometry.rows - (repeatTitles ? .titles.count : 0)
            let end      = Math.min(first + capacity, .rows.count)
            .bands.add({first, end, repeatTitles})
            if end == .rows.count
            {
                break
            }

            first = end
        }
    }

    private mtd const checkIndex(index: u64) fail
    {
        if index >= .count()
        {
            fail Errors.BadParameterError{}
        }
    }
}

private func drawPrintValue(painter: *Painter, font: *Font, text: string, rect: Math.Rectangle, inset: f32, numeric = false)
{
    // Use the first line of a multiline value and mark the omitted continuation.
    let byteLimit = Math.min(text.count, 512_u64)
    var end       = Math.min(Utf8.indexOfAny(text[until byteLimit], "\r\n"), byteLimit)
    while end and end < text.count and (text[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    let line  = end == text.count ? String.from(text) : Format.toString("%…", text[until end])
    let label = Painter.elideString(line, font, rect.width - 2 * inset)
    let left  = numeric ? rect.right() - inset - Painter.measureStringSnapped(label, font) : rect.x + inset
    painter.pushClippingRect(rect)
    painter.drawString(left, rect.y + inset, label, font, Color.fromArgb(Argb.Black))
    painter.popClippingRect()
}

impl Gui.Print.IPageSource for PrintPages
{
    mtd impl pageCount()->u64 => .count()

    mtd impl pageSize(index: u64)->Math.Point fail
    {
        try .checkIndex(index)
        return .geometry.size
    }

    mtd impl renderPage(index: u64, scale: f32, region: Math.Rectangle)->Image fail
    {
        try .checkIndex(index)
        if not Math.isFinite(scale) or scale <= 0 or scale > 16
        {
            fail Errors.BadParameterError{}
        }

        let viewport = Math.Rectangle.intersect(region, {0, 0, .geometry.size.x, .geometry.size.y})
        let width    = Math.ceil(viewport.width * scale)
        let height   = Math.ceil(viewport.height * scale)
        if not Math.isFinite(width) or
           not Math.isFinite(height) or
           width <= 0 or
           height <= 0 or
           width > PrintPixelLimit or
           height > PrintPixelLimit
        {
            fail Errors.BadParameterError{}
        }

        if Swag.isCancelled()
        {
            return {}
        }

        var canvas = try ImageCanvas.create(cast(s32, width), cast(s32, height))
        canvas.clear(Color.fromArgb(Argb.White))
        let painter     = ref canvas.painter
        let face        = try Gui.embeddedTypeFace(false, .Regular)
        let font        = painter.renderer().fontCache().createFont(face, Math.max(1_u32, cast(u32, Math.round(10 * scale))), .Bitmap)
        let ink         = Color.fromRgb(196, 196, 196)
        let left        = (.geometry.content.x - viewport.x) * scale
        let top         = (.geometry.content.y - viewport.y) * scale
        let gridTop     = top + PrintGridTop * scale
        let heading     = PrintRowHeading * scale
        let columnWidth = PrintColumnWidth * scale
        let rowHeight   = PrintRowHeight * scale
        let inset       = 2 * scale

        let bands       = .columnBands()
        let columnStart = (index % bands) * .geometry.columns
        let columnEnd   = Math.min(columnStart + .geometry.columns, .columns.count)
        let rowBand     = ref .bands[index / bands]
        let titleCount  = rowBand.titles ? .titles.count : 0
        let rowCount    = titleCount + rowBand.end - rowBand.first
        let gridWidth   = heading + cast(f32, columnEnd - columnStart) * columnWidth
        let gridHeight  = cast(f32, rowCount + 1) * rowHeight
        let line        = Math.max(1.0, 0.5 * scale)

        drawPrintValue(painter, font, .name, {left, top, .geometry.content.width * scale, PrintGridTop * scale}, inset)
        painter.fillRect({left, gridTop, line, gridHeight}, ink)
        for column in columnStart until columnEnd
        {
            let x = left + heading + cast(f32, column - columnStart) * columnWidth
            drawPrintValue(painter, font, columnName(.columns[column]), {x, gridTop, columnWidth, rowHeight}, inset)
            painter.fillRect({x, gridTop, line, gridHeight}, ink)
        }

        painter.fillRect({left + gridWidth, gridTop, line, gridHeight}, ink)
        painter.fillRect({left, gridTop, gridWidth + line, line}, ink)
        for rowIndex in rowCount
        {
            if Swag.isCancelled()
            {
                return {}
            }

            let row = rowIndex < titleCount ? ref .titles[rowIndex] : ref .rows[rowBand.first + rowIndex - titleCount]
            let y   = gridTop + cast(f32, rowIndex + 1) * rowHeight
            painter.fillRect({left, y, gridWidth + line, line}, ink)
            drawPrintValue(painter, font, Format.toString("%", row.index + 1), {left, y, heading, rowHeight}, inset)
            for ref cell in row.cells where cell.column >= columnStart and cell.column < columnEnd
            {
                let x = left + heading + cast(f32, cell.column - columnStart) * columnWidth
                drawPrintValue(painter, font, cell.text, {x, y, columnWidth, rowHeight}, inset, cell.numeric)
            }
        }

        painter.fillRect({left, gridTop + gridHeight, gridWidth + line, line}, ink)
        if Swag.isCancelled()
        {
            return {}
        }

        return try canvas.toImage()
    }
}

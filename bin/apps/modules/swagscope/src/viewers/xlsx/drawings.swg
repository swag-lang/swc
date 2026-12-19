#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private enum PictureAnchorKind
{
    TwoCell
    OneCell
    Absolute
}

// Cell indices and offsets are independent so the anchor follows authored column and row sizes.
private struct PictureMarker
{
    column: u32
    row:    u32
    offset: Math.Vector2
}

private struct PictureAnchor
{
    kind:     PictureAnchorKind
    first:    PictureMarker
    last:     PictureMarker
    position: Math.Vector2
    size:     Math.Vector2
}

struct WorksheetPicture
{
    private anchor: PictureAnchor
    image: Image
    chart: WorksheetChart
    shape: WorksheetShape
}

private const EmuPerPixel = 9525.0_f64

private func pixels(value: string)->f32
{
    let emu = catch StrConv.toS64(value) orelse 0
    return cast(f32, (cast(f64, emu) / EmuPerPixel))
}

private enum PictureMarkerField
{
    None
    Column
    Row
    ColumnOffset
    RowOffset
}

private func readPictureMarker(scan: *Package.Scanner, name: string)->PictureMarker
{
    var result: PictureMarker
    var field:  PictureMarkerField
    var token:  Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            field = .None

            if token.isElement("col")
            {
                field = .Column
            }
            else if token.isElement("row")
            {
                field = .Row
            }
            else if token.isElement("colOff")
            {
                field = .ColumnOffset
            }
            else if token.isElement("rowOff")
            {
                field = .RowOffset
            }
        }
        else if token.kind == .End
        {
            if token.isElement(name)
            {
                return result
            }

            field = .None
        }
        else if field != .None
        {
            let value = Latin1.trim(token.text)
            switch field
            {
            case .None:         break
            case .Column:       result.column = catch StrConv.toU32(value) orelse 0
            case .Row:          result.row = catch StrConv.toU32(value) orelse 0
            case .ColumnOffset: result.offset.x = pixels(value)
            case .RowOffset:    result.offset.y = pixels(value)
            }
        }
    }

    return result
}

// Consumes the current drawing object and borrows just its XML from the containing part.
private func anchoredShapeSource(scan: *Package.Scanner, first: u64)->string
{
    var depth = 1_u32
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and not token.empty
        {
            depth += 1
        }
        else if token.kind == .End
        {
            depth -= 1
            if not depth
            {
                return scan.source[first until scan.offset]
            }
        }
    }

    return ""
}

private func readWorksheetPicture(scan: *Package.Scanner,
                                  element,
                                  editAs: string,
                                  parts: *const Package.PartReader,
                                  links: [..] const Package.Relationship,
                                  sheets: [..] const Sheet,
                                  sheetIndex: u64,
                                  theme: *const Package.OfficeTheme,
                                  budget: *u64)->WorksheetPicture
{
    var anchor: PictureAnchor
    if element == "absoluteAnchor" or editAs == "absolute"
    {
        anchor.kind = .Absolute
    }
    else if element == "oneCellAnchor" or editAs == "oneCell"
    {
        anchor.kind = .OneCell
    }

    var token:   Package.Token
    var imageId: String
    var chartId: String
    var shape:   WorksheetShape
    var inFrame     = false
    var inPicture   = false
    var hasPicture  = false
    var endMarker   = false
    var firstMarker = false
    for
    {
        let start = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if token.kind == .End
        {
            if token.isElement(element)
            {
                break
            }

            if token.isElement("pic")
            {
                inPicture = false
            }

            if token.isElement("graphicFrame")
            {
                inFrame = false
            }

            continue
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("from") and not token.empty and not hasPicture
        {
            anchor.first = readPictureMarker(scan, "from")
            firstMarker  = true
        }
        else if token.isElement("to") and not token.empty and not hasPicture
        {
            anchor.last = readPictureMarker(scan, "to")
            endMarker   = true
        }
        else if (token.isElement("pos") and not hasPicture) or
                (token.isElement("off") and inPicture and element != "absoluteAnchor")
        {
            anchor.position = {pixels(token.attribute("x") orelse ""), pixels(token.attribute("y") orelse "")}
        }
        else if token.isElement("ext") and (inPicture or not hasPicture)
        {
            let width  = token.attribute("cx")
            let height = token.attribute("cy")
            if width and height
            {
                anchor.size = {pixels(width), pixels(height)}
            }
        }
        else if token.isElement("pic")
        {
            inPicture  = not token.empty
            hasPicture = true
        }
        else if token.isElement("graphicFrame")
        {
            inFrame    = not token.empty
            hasPicture = true
        }
        else if token.isElement("sp") and not token.empty
        {
            let xml = anchoredShapeSource(scan, start)
            shape = readWorksheetShape(xml, theme, links)
            if element != "absoluteAnchor" and
               anchor.kind == .Absolute and
               not shape.savedBounds.isEmpty()
            {
                anchor.position = {shape.savedBounds.x, shape.savedBounds.y}
                anchor.size     = {shape.savedBounds.width, shape.savedBounds.height}
            }

            hasPicture = true
        }
        else if token.isElement("grpSp") and not token.empty
        {
            discard anchoredShapeSource(scan, start)
            hasPicture = true
        }
        else if inFrame and token.isElement("chart") and chartId.isEmpty()
        {
            chartId = token.attribute("id") orelse ""
        }
        else if inPicture and token.isElement("blip") and imageId.isEmpty()
        {
            imageId = token.attribute("embed") orelse ""
        }
    }

    if (imageId.isEmpty() and chartId.isEmpty() and not shape.present) or
       (anchor.kind != .Absolute and not firstMarker) or
       (anchor.kind == .TwoCell and not endMarker) or
       anchor.first.column >= WorksheetColumnCount or
       anchor.first.row >= 1_048_576 or
       anchor.last.column > WorksheetColumnCount or
       anchor.last.row > 1_048_576
    {
        return {}
    }

    // Some writers omit the transform from a two-cell anchor that moves without sizing.
    if anchor.kind == .OneCell and endMarker and (anchor.size.x <= 0 or anchor.size.y <= 0)
    {
        anchor.kind = .TwoCell
    }

    if shape.present
    {
        let bytes = shape.readingBytes()
        if bytes > deref budget
        {
            return {}
        }

        deref budget -= bytes
        return WorksheetPicture{anchor: anchor, shape: #move shape}
    }

    for ref link in links where link.id == chartId and Utf8.endsWith(link.kind, "/chart")
    {
        let source = catch parts.text(link.path, limit: 2 * 1024 * 1024) { return {} }
        var chart  = WorksheetChart.parse(source, sheets, sheetIndex, theme)
        let bytes  = chart.retainedBytes()
        if bytes > deref budget
        {
            return {}
        }

        deref budget -= bytes
        return WorksheetPicture{anchor: anchor, chart: #move chart}
    }

    for ref link in links where link.id == imageId and Utf8.endsWith(link.kind, "/image")
    {
        let entry = parts.tryFindEntry(link.path)
        const MaxEncodedBytes = 8 * 1024 * 1024_u64
        if not entry or entry.uncompressedSize > MaxEncodedBytes or not deref budget
        {
            return {}
        }

        let bytes   = catch Archive.Zip.loadEntry(parts.fileName, entry) { return {} }
        let options = DecodeOptions{maxInputBytes: MaxEncodedBytes, maxPixels: 4 * 1024 * 1024,
                                    maxDecodedBytes: Math.min(deref budget, 16 * 1024 * 1024)}
        var image = catch Image.decode(link.path, bytes.toSlice(), options) { return {} }
        if not image.isValid() or image.byteCount > deref budget
        {
            return {}
        }

        deref budget -= image.byteCount
        return WorksheetPicture{anchor: anchor, image: #move image}
    }

    return {}
}

// Optional, package-local drawings do not prevent displaying the cells.
func readWorksheetPictures(parts: *const Package.PartReader, worksheetPath, drawingId: string, sheets: [..] const Sheet, sheetIndex: u64, theme: *const Package.OfficeTheme, budget: *u64)->Array!{WorksheetPicture} fail
{
    var result: #returntype
    let worksheetLinks = try parts.relationships(worksheetPath)
    for ref relation in worksheetLinks where relation.id == drawingId and Utf8.endsWith(relation.kind, "/drawing")
    {
        let source = try parts.text(relation.path, limit: 8 * 1024 * 1024)
        let links  = try parts.relationships(relation.path)
        var scan   = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token) and result.count < 1024 and deref budget
        {
            if token.kind != .Start or token.empty
            {
                continue
            }

            for name in ["twoCellAnchor", "oneCellAnchor", "absoluteAnchor"] where token.isElement(name)
            {
                var picture = readWorksheetPicture(ref scan, name, token.attribute("editAs") orelse "", parts, links.toSlice(), sheets, sheetIndex, theme, budget)
                if picture.image.isValid() or
                   not picture.chart.series.isEmpty() or
                   picture.shape.present
                {
                    result.add(#move picture)
                }

                break
            }
        }

        break
    }

    return result
}

impl WorksheetPicture
{
    // Projects a stored chart frame from its worksheet cell and physical offsets.
    func anchoredChart(cell: Address, offset, size: Math.Vector2, chart: #move WorksheetChart)->WorksheetPicture
    {
        return WorksheetPicture{anchor: {kind: .OneCell, first: {column: cell.column, row: cell.row, offset: offset}, size: size},
                                chart: #move chart}
    }

    // Projects a chart frame Calc anchors to the sheet: its position counts from the sheet's corner.
    func absoluteChart(position, size: Math.Vector2, chart: #move WorksheetChart)->WorksheetPicture
    {
        return WorksheetPicture{anchor: {kind: .Absolute, position: position, size: size}, chart: #move chart}
    }

    // Projects a stored chart frame that ends at another cell, so it follows their authored sizes.
    func spanningChart(cell: Address, offset: Math.Vector2, last: Address, lastOffset: Math.Vector2, chart: #move WorksheetChart)->WorksheetPicture
    {
        return WorksheetPicture{anchor: {kind: .TwoCell,
                                         first: {column: cell.column, row: cell.row, offset: offset},
                                         last: {column: last.column, row: last.row, offset: lastOffset}},
                                chart: #move chart}
    }

    // The column holding the end of a two-cell anchor, or the start column of any other anchor.
    mtd const lastColumn()->u32 => .anchor.kind == .TwoCell ? .anchor.last.column : .anchor.first.column

    private func markerPoint(grid: *Grid, marker: PictureMarker)->Math.Vector2
    {
        let sheet      = unwrap grid.sheet
        let lastColumn = grid.columnOffsets.count - 1
        let lastRow    = grid.rowOffsets.count - 1
        let column     = Math.min(marker.column, lastColumn)
        let row        = Math.min(marker.row, lastRow)
        let zoom       = grid.zoom
        return {grid.columnOffsets[column] + cast(f32, (marker.column - column)) * 64 * zoom + marker.offset.x * zoom,
                cast(f32, grid.rowOffsets[row]) + cast(f32, (marker.row - row)) * sheet.defaultRowHeight * zoom + marker.offset.y * zoom}
    }

    // Returns the destination in logical sheet coordinates, before viewport scroll and clipping.
    mtd const bounds(grid: *Grid)->Math.Rectangle
    {
        let anchor = ref .anchor
        let zoom   = grid.zoom
        if anchor.kind == .Absolute
        {
            return {anchor.position.x * zoom, anchor.position.y * zoom, anchor.size.x * zoom, anchor.size.y * zoom}
        }

        let first = markerPoint(grid, anchor.first)
        if anchor.kind == .OneCell
        {
            return {first.x, first.y, anchor.size.x * zoom, anchor.size.y * zoom}
        }

        let last = markerPoint(grid, anchor.last)
        return {first.x, first.y, last.x - first.x, last.y - first.y}
    }
}

// Holds the renderer-owned uploads for one grid, rebuilding them after a renderer reset.
struct WorksheetPictureLayer
{
    private textures: Array!{Texture}
    extent: Math.Vector2
}

impl WorksheetPictureLayer
{
    mtd measure(grid: *Grid)
    {
        .extent = {}
        let sheet = unwrap grid.sheet
        for ref drawing in sheet.pictures
        {
            let bounds = drawing.shape.visualBounds(drawing.bounds(grid))
            .extent.x = Math.max(.extent.x, bounds.right())
            .extent.y = Math.max(.extent.y, bounds.bottom())
        }
    }

    mtd clear(renderer: IRenderer)
    {
        for ref texture in .textures where texture.isValid()
        {
            renderer.removeTexture(texture)
        }

        .textures.clear()
    }

    mtd shapeLinkAt(grid: *Grid, local: Math.Point)->u64
    {
        let data  = grid.dataRect()
        let sheet = unwrap grid.sheet
        if not data.contains(local)
        {
            return Swag.U64.Max
        }

        var point = Math.Point{local.x - data.x, local.y - data.y}
        if point.x >= grid.frozenWidth()
        {
            point.x += grid.originX - grid.frozenWidth()
        }

        if point.y >= grid.frozenOffset()
        {
            point.y += cast(f32, grid.originY - grid.frozenOffset())
        }

        for var index = cast(s64, sheet.pictures.count) - 1; index >= 0; index -= 1
        {
            let picture = ref sheet.pictures[cast(u64, index)]
            if picture.shape.contains(picture.bounds(grid), point)
            {
                return picture.shape.link.isEmpty() ? Swag.U64.Max : cast(u64, index)
            }
        }

        return Swag.U64.Max
    }

    mtd paint(grid: *Grid, painter: *Painter, data: Math.Rectangle)
    {
        let sheet = unwrap grid.sheet
        if sheet.pictures.isEmpty() or data.isEmpty()
        {
            return
        }

        let renderer = painter.renderer()
        let theme    = grid.theme()
        .textures.resize(sheet.pictures.count)
        let splitX = Math.min(grid.frozenWidth(), data.width)
        let splitY = Math.min(cast(f32, grid.frozenOffset()), data.height)
        let deltaX = grid.originX - grid.frozenWidth()
        let deltaY = cast(f32, (grid.originY - grid.frozenOffset()))
        let panes  = [
            Math.Rectangle{data.x, data.y, splitX, splitY},
            Math.Rectangle{data.x + splitX, data.y, data.width - splitX, splitY},
            Math.Rectangle{data.x, data.y + splitY, splitX, data.height - splitY},
            Math.Rectangle{data.x + splitX, data.y + splitY, data.width - splitX, data.height - splitY}]
        let shifts        = [Math.Vector2{}, Math.Vector2{deltaX, 0}, Math.Vector2{0, deltaY}, Math.Vector2{deltaX, deltaY}]
        let interpolation = painter.interpolationMode()
        painter.setInterpolationMode(.Linear)
        defer painter.setInterpolationMode(interpolation)

        for ref picture, index in sheet.pictures
        {
            let bounds = picture.bounds(grid)
            if bounds.isEmpty()
            {
                continue
            }

            let texture = ref .textures[index]
            for pane, paneIndex in panes where not pane.isEmpty()
            {
                var destination = bounds
                let shift       = shifts[paneIndex]
                destination.offset(data.x - shift.x, data.y - shift.y)
                if not picture.shape.visualBounds(destination).intersects(pane)
                {
                    continue
                }

                if picture.shape.present
                {
                    painter.pushClippingRect(pane)
                    picture.shape.paint(painter, destination, theme, grid.zoom)
                    painter.popClippingRect()
                    continue
                }

                if not picture.chart.series.isEmpty()
                {
                    painter.pushClippingRect(pane)
                    picture.chart.zoom = grid.zoom
                    let labelSize = cast(u32, Math.max(Math.round(11 * grid.zoom), 1))
                    let titleSize = cast(u32, Math.max(Math.round(22 * grid.zoom), 1))
                    let labelFont = theme.createDefaultFont(labelSize)
                    let titleFont = theme.createDefaultFont(titleSize, .Bold)
                    picture.chart.paint(painter, destination, labelFont, titleFont)
                    painter.popClippingRect()
                    continue
                }

                if not texture.isValid()
                {
                    deref texture = renderer.addImage(picture.image)
                }

                if texture.isValid()
                {
                    painter.pushClippingRect(pane)
                    painter.drawTexture(destination, deref texture)
                    painter.popClippingRect()
                }
            }
        }
    }
}

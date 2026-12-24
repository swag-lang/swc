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
    private frame:  Math.Rectangle = {0, 0, 1, 1}     // The part of the anchored box a grouped drawing takes, in fractions.
    image:          Image
    chart:          WorksheetChart
    shape:          WorksheetShape
}

// The drawings of one worksheet, and what the grid cannot show of them.
struct WorksheetDrawings
{
    pictures:   Array!{WorksheetPicture}
    omitted:    u64
    simplified: bool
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

// Decodes a package-local bitmap within the drawing budget, or returns an invalid image.
func decodeWorksheetImage(parts: *const Package.PartReader, path: string, budget: *u64, simplified: maybe *bool = null)->Image
{
    const MaxEncodedBytes = 8 * 1024 * 1024_u64
    let entry = parts.tryFindEntry(path)
    if not entry or entry.uncompressedSize > MaxEncodedBytes or not deref budget
    {
        return {}
    }

    let bytes = catch Archive.Zip.loadEntry(parts.fileName, entry) { return {} }
    if Package.isMetafileName(path)
    {
        let picture = Package.convertMetafile(bytes.toSlice())
        var drawn   = Package.paintMetafile(ref picture)
        if not drawn.isValid() or drawn.byteCount > deref budget
        {
            return {}
        }

        // A caller that cannot raise a notice only gets a complete drawing.
        if picture.omitted
        {
            if not simplified
            {
                return {}
            }

            deref simplified = true
        }

        deref budget -= drawn.byteCount
        return #move drawn
    }

    let options = DecodeOptions{useDisplayColors: true, maxInputBytes: MaxEncodedBytes, maxPixels: 4 * 1024 * 1024,
                                maxDecodedBytes: Math.min(deref budget, 16 * 1024 * 1024)}
    var image = catch Image.decode(path, bytes.toSlice(), options) orelse Image{}
    if not image.isValid() or image.byteCount > deref budget
    {
        return {}
    }

    deref budget -= image.byteCount
    return image
}

// The `xfrm` of a drawing, in pixels. A group also states the space its children are placed in.
private struct DrawingTransform
{
    bounds:      Math.Rectangle
    childBounds: Math.Rectangle
    rotation:    f32
    flippedX:    bool
    flippedY:    bool
    valid:       bool
}

private func readDrawingTransform(source: string)->DrawingTransform
{
    var result: #returntype
    var scan = Package.Scanner.create(source)
    var token:  Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End
        {
            if token.isElement("xfrm")
            {
                break
            }

            continue
        }

        if token.kind != .Start
        {
            continue
        }

        if token.isElement("xfrm")
        {
            let angle = catch StrConv.toS64(token.attribute("rot") orelse "") orelse 0
            result.rotation = cast(f32, angle % 21_600_000) / 60_000
            result.flippedX = token.attribute("flipH") == "1" or token.attribute("flipH") == "true"
            result.flippedY = token.attribute("flipV") == "1" or token.attribute("flipV") == "true"
            if token.empty
            {
                break
            }

            result.valid = true
        }
        else if result.valid
        {
            let target = token.isElement("chOff") or token.isElement("chExt") ? ref result.childBounds : ref result.bounds
            if token.isElement("off") or token.isElement("chOff")
            {
                target.x = pixels(token.attribute("x") orelse "")
                target.y = pixels(token.attribute("y") orelse "")
            }
            else if token.isElement("ext") or token.isElement("chExt")
            {
                target.width  = Math.max(pixels(token.attribute("cx") orelse ""), 0)
                target.height = Math.max(pixels(token.attribute("cy") orelse ""), 0)
            }
        }
    }

    return result
}

// One drawing of an anchor, placed in the space of the group that holds it.
private struct DrawingPart
{
    picture:  WorksheetPicture
    bounds:   Math.Rectangle
    rotation: f32
    flippedX: bool     // Mirrored by its groups. The drawing already carries its own flips.
    flippedY: bool
    filled:   bool     // The bitmap of the drawing fills a shape.
}

// Excel anchors a drawing turned closer to a quarter turn by the box it takes once turned, with its sides exchanged.
private func isAnchoredSideways(source: string)->bool
{
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("xfrm")
        {
            let angle   = cast(f32, catch StrConv.toS64(token.attribute("rot") orelse "") orelse 0) / 60000
            let quarter = angle - 180 * Math.floor(angle / 180)
            return quarter >= 45 and quarter < 135
        }
    }

    return false
}

private struct DrawingReader
{
    late parts:  *const Package.PartReader
    late theme:  *const Package.OfficeTheme
    late budget: *u64
    links:       [..] const Package.Relationship = []
    sheets:      [..] const Sheet = []
    sheetIndex:  u64
    result:      WorksheetDrawings
}

private impl DrawingReader
{
    // Reads the picture or the chart that a relationship names, or an empty drawing.
    mtd readLinked(imageId, chartId: string)->WorksheetPicture
    {
        for ref link in .links where link.id == chartId and Utf8.endsWith(link.kind, "/chart")
        {
            let source = catch .parts.text(link.path, limit: 2 * 1024 * 1024) { return {} }
            var chart  = WorksheetChart.parse(source, .sheets, .sheetIndex, .theme)
            let bytes  = chart.retainedBytes()
            if bytes > deref .budget
            {
                return {}
            }

            deref .budget -= bytes
            return WorksheetPicture{chart: #move chart}
        }

        for ref link in .links where link.id == imageId and Utf8.endsWith(link.kind, "/image")
        {
            return WorksheetPicture{image: decodeWorksheetImage(.parts, link.path, .budget, ref .result.simplified)}
        }

        return {}
    }

    // Reads one picture, chart or shape. What cannot be shown is counted, unless the author hid it or gave it no ink.
    mtd readObject(source: string, first: *const Package.Token, parts: *Array!{DrawingPart})
    {
        let transform = readDrawingTransform(source)
        var picture: WorksheetPicture
        if first.isElement("sp") or first.isElement("cxnSp")
        {
            var shape = readWorksheetShape(source, .theme, .links)
            if not shape.present
            {
                .result.omitted += shape.limited ? 1 : 0
                return
            }

            let bytes = shape.readingBytes()
            if bytes > deref .budget
            {
                .result.omitted += 1
                return
            }

            if not shape.bitmap.link.isEmpty()
            {
                picture       = .readLinked(shape.bitmap.link, "")
                picture.chart = {}
                if not picture.image.isValid()
                {
                    // The outline and the text stay readable without their picture.
                    shape.limited = true
                    shape.bitmap  = {}
                }
            }

            deref .budget      -= bytes
            .result.simplified = .result.simplified or shape.limited
            picture.shape      = #move shape
        }
        else
        {
            var imageId: String
            var chartId: String
            var hidden = false
            var scan   = Package.Scanner.create(source)
            var token:   Package.Token
            while scan.next(ref token)
            {
                if token.kind != .Start
                {
                    continue
                }

                if token.isElement("cNvPr")
                {
                    hidden = token.attribute("hidden") == "1" or token.attribute("hidden") == "true"
                }
                else if first.isElement("graphicFrame") and token.isElement("chart") and chartId.isEmpty()
                {
                    chartId = token.attribute("id") orelse ""
                }
                else if first.isElement("pic") and token.isElement("blip") and imageId.isEmpty()
                {
                    imageId = token.attribute("embed") orelse ""
                }
            }

            if hidden
            {
                return
            }

            picture = .readLinked(imageId, chartId)
            if not picture.present()
            {
                .result.omitted += 1
                return
            }

            if picture.image.isValid()
            {
                // The frame, the outline and the crop of a picture are those of a shape that it fills.
                picture.shape      = readWorksheetShape(source, .theme, .links)
                .result.simplified = .result.simplified or picture.shape.limited
            }
        }

        parts.add(DrawingPart{picture: #move picture, bounds: transform.bounds, rotation: transform.rotation, filled: not first.isElement("pic")})
    }

    // Reads one child of an anchor or a group. Returns the box it fills, or an empty one for other markup.
    mtd readElement(source: string, first: *const Package.Token, parts: *Array!{DrawingPart}, depth: u32)->Math.Rectangle
    {
        let before = parts.count
        if first.isElement("sp") or
           first.isElement("cxnSp") or
           first.isElement("pic") or
           first.isElement("graphicFrame")
        {
            .readObject(source, first, parts)
            return parts.count > before ? parts[before].bounds : {}
        }

        if first.isElement("contentPart")
        {
            .result.omitted += 1
            return {}
        }

        if first.isElement("AlternateContent")
        {
            // The fallback stands in for a choice that gives nothing to show.
            let omitted = .result.omitted
            var scan    = Package.Scanner.create(source)
            var token: Package.Token
            for
            {
                let start = scan.offset
                if not scan.next(ref token)
                {
                    return {}
                }

                if token.kind != .Start or
                   token.empty or
                   (not token.isElement("Choice") and not token.isElement("Fallback"))
                {
                    continue
                }

                .result.omitted = omitted
                let box = .readChildren(anchoredShapeSource(ref scan, start), parts, depth)
                if parts.count > before
                {
                    return box
                }
            }
        }

        if not first.isElement("grpSp") or first.empty
        {
            return {}
        }

        if depth >= 16
        {
            .result.omitted += 1
            return {}
        }

        return .readGroup(source, parts, depth)
    }

    // Reads the drawings an element holds, and returns the box of the last one.
    mtd readChildren(source: string, parts: *Array!{DrawingPart}, depth: u32)->Math.Rectangle
    {
        var box:   Math.Rectangle
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        discard scan.next(ref token)
        for
        {
            let start = scan.offset
            if not scan.next(ref token) or token.kind == .End
            {
                return box
            }

            if token.kind == .Start
            {
                let before = parts.count
                let body   = token.empty ? source[start until scan.offset] : anchoredShapeSource(ref scan, start)
                let filled = .readElement(body, ref token, parts, depth)
                if parts.count > before
                {
                    box = filled
                }
            }
        }
    }

    // Places the children of a group by its translation, scale, flips and rotation, as `SlideGroup` does for a slide.
    mtd readGroup(source: string, parts: *Array!{DrawingPart}, depth: u32)->Math.Rectangle
    {
        let before = parts.count
        discard .readChildren(source, parts, depth + 1)
        if parts.count == before
        {
            return {}
        }

        var scan = Package.Scanner.create(source)
        var token: Package.Token
        var group: DrawingTransform
        discard scan.next(ref token)
        for
        {
            let start = scan.offset
            if not scan.next(ref token) or token.kind == .End
            {
                break
            }

            if token.kind == .Start and not token.empty
            {
                let body = anchoredShapeSource(ref scan, start)
                if token.isElement("grpSpPr")
                {
                    group = readDrawingTransform(body)
                    break
                }
            }
        }

        if not group.valid or (group.bounds.width <= 0 and group.bounds.height <= 0)
        {
            .result.omitted += parts.count - before
            parts.resize(before)
            return {}
        }

        if group.childBounds.width <= 0 and group.childBounds.height <= 0
        {
            group.childBounds = group.bounds
        }

        let scaleX  = group.childBounds.width > 0 ? group.bounds.width / group.childBounds.width : 1
        let scaleY  = group.childBounds.height > 0 ? group.bounds.height / group.childBounds.height : 1
        let radians = Math.Angle.fromDegrees(group.rotation).radians
        let sine    = Math.sin(radians)
        let cosine  = Math.cos(radians)
        for index in before until parts.count
        {
            let part = ref parts[index]

            // Unequal scales skew a child whose axes are not parallel to the group's.
            let uniform  = Math.abs(scaleX - scaleY) <= Math.max(scaleX, scaleY) * 0.001
            let quarters = Math.round(part.rotation / 90)
            let swapped  = not uniform and (cast(s32, quarters) & 1) != 0
            .result.simplified = .result.simplified or (not uniform and Math.abs(part.rotation - quarters * 90) > 0.01)

            let width  = part.bounds.width * (swapped ? scaleY : scaleX)
            let height = part.bounds.height * (swapped ? scaleX : scaleY)
            var deltaX = (part.bounds.horzCenter() - group.childBounds.horzCenter()) * scaleX
            var deltaY = (part.bounds.vertCenter() - group.childBounds.vertCenter()) * scaleY
            if group.flippedX
            {
                deltaX        = -deltaX
                part.rotation = -part.rotation
                part.flippedX = not part.flippedX
            }

            if group.flippedY
            {
                deltaY        = -deltaY
                part.rotation = -part.rotation
                part.flippedY = not part.flippedY
            }

            part.rotation += group.rotation
            let x = group.bounds.horzCenter() + deltaX * cosine - deltaY * sine
            let y = group.bounds.vertCenter() + deltaX * sine + deltaY * cosine
            part.bounds = {x - width / 2, y - height / 2, width, height}
        }

        return group.bounds
    }

    // Prepares the bitmap of a picture or of a filled shape once its groups have placed it.
    mtd finishBitmap(picture: *WorksheetPicture, bounds: Math.Rectangle)
    {
        let shape = ref picture.shape
        if not shape.bitmap.wanted()
        {
            return
        }

        if picture.isPlain()
        {
            picture.shape = {}
            return
        }

        let before = picture.image.isValid() ? picture.image.byteCount : 0
        if not shape.bitmap.finish(ref picture.image, {bounds.width, bounds.height})
        {
            .result.simplified = true
        }

        let after = picture.image.byteCount
        deref .budget = after > before ? deref .budget - Math.min(deref .budget, after - before) : deref .budget + before - after
    }

    mtd readAnchor(scan: *Package.Scanner, element, editAs: string)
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

        var token: Package.Token
        var parts: Array!{DrawingPart}
        var box:   Math.Rectangle
        var endMarker   = false
        var firstMarker = false
        var sideways    = false
        for
        {
            let start = scan.offset
            if not scan.next(ref token) or (token.kind == .End and token.isElement(element))
            {
                break
            }

            if token.kind != .Start
            {
                continue
            }

            if token.isElement("from") and not token.empty
            {
                anchor.first = readPictureMarker(scan, "from")
                firstMarker  = true
            }
            else if token.isElement("to") and not token.empty
            {
                anchor.last = readPictureMarker(scan, "to")
                endMarker   = true
            }
            else if token.isElement("pos")
            {
                anchor.position = {pixels(token.attribute("x") orelse ""), pixels(token.attribute("y") orelse "")}
            }
            else if token.isElement("ext")
            {
                anchor.size = {pixels(token.attribute("cx") orelse ""), pixels(token.attribute("cy") orelse "")}
            }
            else if not token.empty
            {
                let source = anchoredShapeSource(scan, start)
                let filled = .readElement(source, ref token, ref parts, 0)
                sideways = sideways or isAnchoredSideways(source)
                box      = filled.isEmpty() ? box : filled
            }
        }

        if parts.isEmpty()
        {
            return
        }

        if anchor.kind == .Absolute and element != "absoluteAnchor" and not box.isEmpty()
        {
            anchor.position = {box.x, box.y}
            anchor.size     = {box.width, box.height}
        }
        else
        {
            if sideways
            {
                box = {box.horzCenter() - box.height / 2, box.vertCenter() - box.width / 2, box.height, box.width}
            }

            if parts[0].picture.image.isValid() and not parts[0].filled and not box.isEmpty()
            {
                anchor.size = {box.width, box.height}
            }
        }

        // Some writers omit the transform from a two-cell anchor that moves without sizing.
        if anchor.kind == .OneCell and endMarker and (anchor.size.x <= 0 or anchor.size.y <= 0)
        {
            anchor.kind = .TwoCell
        }

        if (anchor.kind != .Absolute and not firstMarker) or
           (anchor.kind == .TwoCell and not endMarker) or
           anchor.first.column >= WorksheetColumnCount or
           anchor.first.row >= 1_048_576 or
           anchor.last.column > WorksheetColumnCount or
           anchor.last.row > 1_048_576
        {
            .result.omitted += parts.count
            return
        }

        for index in parts.count
        {
            let part = ref parts[index]
            if .result.pictures.count >= 1024
            {
                .result.omitted += parts.count - index
                return
            }

            var picture = #move part.picture
            picture.anchor = anchor
            if box.width > 0
            {
                picture.frame.x     = (part.bounds.x - box.x) / box.width
                picture.frame.width = part.bounds.width / box.width
            }

            if box.height > 0
            {
                picture.frame.y      = (part.bounds.y - box.y) / box.height
                picture.frame.height = part.bounds.height / box.height
            }

            if picture.shape.present
            {
                picture.shape.rotation = part.rotation
                picture.shape.mirror(part.flippedX, part.flippedY)
                .finishBitmap(ref picture, part.bounds)
            }
            else
            {
                .result.simplified = .result.simplified or
                                     part.rotation != 0 or
                                     part.flippedX or
                                     part.flippedY
            }

            .result.pictures.add(#move picture)
        }
    }
}

// Optional, package-local drawings do not prevent displaying the cells.
func readWorksheetPictures(parts: *const Package.PartReader, worksheetPath, drawingId: string, sheets: [..] const Sheet, sheetIndex: u64, theme: *const Package.OfficeTheme, budget: *u64)->WorksheetDrawings fail
{
    let worksheetLinks = try parts.relationships(worksheetPath)
    for ref relation in worksheetLinks where relation.id == drawingId and Utf8.endsWith(relation.kind, "/drawing")
    {
        let source = try parts.text(relation.path, limit: 8 * 1024 * 1024)
        let links  = try parts.relationships(relation.path)
        var reader = DrawingReader{parts: parts, theme: theme, budget: budget, links: links.toSlice(), sheets: sheets, sheetIndex: sheetIndex}
        var scan   = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start or token.empty
            {
                continue
            }

            for name in ["twoCellAnchor", "oneCellAnchor", "absoluteAnchor"] where token.isElement(name)
            {
                reader.readAnchor(ref scan, name, token.attribute("editAs") orelse "")
                break
            }
        }

        return #move reader.result
    }

    return {}
}

impl WorksheetPicture
{
    // Places the drawing in a worksheet cell at a physical offset.
    mtd placeInCell(cell: Address, offset, size: Math.Vector2)
    {
        .anchor = {kind: .OneCell, first: {column: cell.column, row: cell.row, offset: offset}, size: size}
    }

    // Places a drawing Calc anchors to the sheet: its position counts from the sheet's corner.
    mtd placeOnSheet(position, size: Math.Vector2)
    {
        .anchor = {kind: .Absolute, position: position, size: size}
    }

    // Places a drawing that ends at another cell, so it follows their authored sizes.
    mtd placeAcross(cell: Address, offset: Math.Vector2, last: Address, lastOffset: Math.Vector2)
    {
        .anchor = {kind: .TwoCell,
                   first: {column: cell.column, row: cell.row, offset: offset},
                   last: {column: last.column, row: last.row, offset: lastOffset}}
    }

    // Whether the drawing is only a bitmap, stretched over its box as it is.
    mtd const isPlain()->bool
    {
        let shape = ref .shape
        return .image.isValid() and
               shape.isPicture and
               not shape.line and
               not shape.fill and
               not shape.rotation and
               shape.gradient.stops.isEmpty() and
               shape.outline.paths.isEmpty() and
               not shape.ellipse and
               not shape.round and
               shape.bitmap.isWhole()
    }

    // Tells whether the drawing has anything to paint.
    mtd const present()->bool => .image.isValid() or not .chart.series.isEmpty() or .shape.present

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
        let box = .anchorBounds(grid)
        return {box.x + .frame.x * box.width,
                box.y + .frame.y * box.height,
                box.width * .frame.width,
                box.height * .frame.height}
    }

    private mtd const anchorBounds(grid: *Grid)->Math.Rectangle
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
            if picture.shape.visualBounds(bounds).isEmpty()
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
                    if picture.shape.bitmap.shown and not texture.isValid()
                    {
                        deref texture = renderer.addImage(picture.image)
                    }

                    // The cells of a pattern keep their edges.
                    painter.setInterpolationMode(picture.shape.bitmap.pattern.isEmpty() ? .Linear : .Pixel)
                    painter.pushClippingRect(pane)
                    picture.shape.paint(painter, destination, theme, grid.zoom, deref texture)
                    painter.popClippingRect()
                    painter.setInterpolationMode(.Linear)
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

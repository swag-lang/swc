#global internal
#global namespace Metafile
#global #[Swag.StrictSafety]

using Core

private const SavedStateLimit = 256
private const TileLimit       = 1024

const RegionBoxLimit = 65536_u64

struct Pen
{
    hidden:     bool
    color:      u32
    width:      f64     // In logical units. Zero is one device pixel.
    cap:        LineCap
    join:       LineJoin
    dashes:     Array!{f64}     // Marks and gaps, in line widths, or in device pixels for a thin line.
    fixedWidth: bool            // The width is one device pixel, whatever the scale.
}

struct Brush
{
    hidden:  bool
    color:   u32
    hatch:   s32 = -1
    tile:    s32 = -1     // The index of a bitmap among the tiles of the canvas.
    stencil: bool         // The bitmap holds no colors of its own.
}

struct TextFont
{
    face:       String
    height:     f64
    width:      f64     // The mean width of a character, or zero for the face's own.
    escapement: f64     // Tenths of a degree, counterclockwise.
    bold:       bool
    italic:     bool
    underline:  bool
    struck:     bool
    fixedPitch: bool
    charset:    u8
}

enum MetaObjectKind
{
    Empty
    Pen
    Brush
    Font
    Palette
    Region
    Other     // An object without a use here, which still takes its place in the table.
}

struct MetaObject
{
    kind:    MetaObjectKind
    pen:     Pen
    brush:   Brush
    font:    TextFont
    palette: Array!{u32}
    region:  Array!{Box}     // Rectangles in device units, or logical ones for the records that fill them.
}

// How logical units become device units.
enum MapMode
{
    Text
    LowMetric
    HighMetric
    LowEnglish
    HighEnglish
    Twips
    Isotropic
    Anisotropic
}

// What `SaveDC` keeps.
struct DeviceState
{
    pen:            Pen
    brush:          Brush
    font:           TextFont
    textColor:      u32
    paperColor:     u32     = 0xFFFFFF
    opaque:         bool    = true
    evenOdd:        bool    = true
    operation:      u32     = 13     // The binary raster operation, `R2_COPYPEN`.
    textAlign:      u32
    extraSpacing:   f64
    breakSpacing:   f64
    position:       Spot
    windowOrigin:   Spot
    windowExtent:   Spot    = {1, 1}
    viewportOrigin: Spot
    viewportExtent: Spot    = {1, 1}
    mapMode:        MapMode = .Text
    world:          Matrix
    miterLimit:     f64     = 10
    clockwise:      bool
    clip:           Clip
}

// The drawing state that both kinds of metafile share, over the canvas they draw on.
struct Device
{
    canvas:         Canvas
    fonts:          FontCache
    fallbacks:      HashTable!{u32, FallbackFace}     // By character.
    typeFace:       FaceResolver
    decodeText:     TextDecoder
    placement:      Matrix     // From the unit square that the picture fills to the canvas.
    whole:          Clip       // What the picture may paint.
    depth:          u32        // How many metafiles hold this one.
    tiles:          u32        // How many of the tiles of the canvas are those of this metafile.
    toCanvas:       Matrix     // From device units to the canvas.
    unitsPerMeterX: f64 = 3780
    unitsPerMeterY: f64 = 3780
    state:          DeviceState
    transform:      Matrix     // From logical units to the canvas.
    saved:          Array!{DeviceState}
    objects:        Array!{MetaObject}
    palette:        Array!{u32}
    path:           Outline
    inPath:         bool
    figureOpen:     bool
    fixedExtents:   bool     // The extents apply in every map mode, as in the records of a 16-bit metafile.
}

impl Device
{
    // Notes something that this reader leaves out.
    mtd leaveOut(part: Omission) => .canvas.leaveOut(part)

    // Recomputes the transform after a change of the mapping.
    mtd updateTransform()
    {
        let state = ref .state
        var scale = Spot{1, 1}
        switch state.mapMode
        {
        case .LowMetric:   scale = {0.0001, -0.0001}
        case .HighMetric:  scale = {0.00001, -0.00001}
        case .LowEnglish:  scale = {0.000254, -0.000254}
        case .HighEnglish: scale = {0.0000254, -0.0000254}
        case .Twips:       scale = {0.0254 / 1440, -0.0254 / 1440}
        default:           break
        }

        if .fixedExtents or state.mapMode == .Isotropic or state.mapMode == .Anisotropic
        {
            scale = {state.viewportExtent.x / nonZero(state.windowExtent.x), state.viewportExtent.y / nonZero(state.windowExtent.y)}
            if state.mapMode == .Isotropic and not .fixedExtents
            {
                let size = Math.min(Math.abs(scale.x), Math.abs(scale.y))
                scale = {scale.x < 0 ? -size : size, scale.y < 0 ? -size : size}
            }
        }
        else if state.mapMode != .Text
        {
            scale = {scale.x * .unitsPerMeterX, scale.y * .unitsPerMeterY}
        }

        let origin = state.viewportOrigin
        let page   = Matrix{m11: scale.x, m22: scale.y, dx: origin.x - state.windowOrigin.x * scale.x, dy: origin.y - state.windowOrigin.y * scale.y}
        .transform = state.world.followedBy(page).followedBy(.toCanvas)
        if not state.world.isBounded() or not .transform.isBounded()
        {
            .leaveOut(.Damage)
            state.world = {}
            .transform  = .toCanvas
        }
    }

    mtd save()
        where ends .saved
    {
        if .saved.count >= SavedStateLimit
        {
            .leaveOut(.Limit)
            return
        }

        .saved.add(.state)
    }

    // Goes back to a saved state: a positive number counts from the first, a negative one from the last.
    mtd restore(which: s32)
        where ends .saved
        where ends .state
    {
        let count = cast(s32, .saved.count)
        if which == 0 or which > count or which < -count
        {
            return
        }

        let index = cast(u64, which > 0 ? which - 1 : count + which)
        .state = .saved[index]
        .saved.resize(index)
        .updateTransform()
    }

    // Puts an object in the first free place of the table, as a 16-bit metafile numbers its objects.
    mtd addObject(object: #move MetaObject)
        where ends .objects
    {
        for index in .objects.count where .objects[index].kind == .Empty
        {
            .objects[index] = #move object
            return
        }

        if .objects.count < 65536
        {
            .objects.add(#move object)
        }
    }

    // Puts an object at the place that a 32-bit record states.
    mtd setObject(index: u32, object: #move MetaObject)
        where ends .objects
    {
        if not index or index >= 65536
        {
            return
        }

        if index >= .objects.count
        {
            .objects.resize(cast(u64, index) + 1)
        }

        .objects[index] = #move object
    }

    mtd deleteObject(index: u32)
        where ends .objects
    {
        if index < .objects.count
        {
            .objects[index] = {}
        }
    }

    mtd select(index: u32)
        where ends .palette
        where ends .state.font
        where ends .state.pen
    {
        if index >= .objects.count
        {
            return
        }

        let object = ref .objects[index]
        switch object.kind
        {
        case .Pen:     .state.pen = object.pen
        case .Brush:   .state.brush = object.brush
        case .Font:    .state.font = object.font
        case .Palette: .palette = object.palette
        case .Empty, .Other, .Region: break
        }
    }

    // Keeps a bitmap that a brush repeats, and returns the brush. The two colors of a `stencil` are those of the text and
    // the paper when it draws.
    mtd tileBrush(tile: *const Dib, stencil = false)->Brush
        where ends .canvas
        where .canvas apart from tile
    {
        if not tile.isValid() or .tiles >= TileLimit
        {
            .leaveOut(.Brush)
            return Brush{color: 0x808080}
        }

        var kept = Tile{shape: tile.shape}
        kept.pixels.add(tile.pixels)
        .canvas.tiles.add(#move kept)
        .tiles += 1
        return Brush{tile: cast(s32, .canvas.tiles.count - 1), stencil: stencil and tile.bitsPerPixel == 1}
    }

    // The color of a `COLORREF`, which is a red, green and blue value or the index of a palette entry.
    mtd const colorOf(value: u32)->u32
    {
        if value >> 24 == 1
        {
            let index = value & 0xFFFF
            return index < .palette.count ? .palette[index] : 0_u32
        }

        return Math.make32(0, Math.byteAt(value, 0), Math.byteAt(value, 1), Math.byteAt(value, 2))
    }
}

private func nonZero(value: f64)->f64 => value == 0 ? 1.0 : value

// The solid or repeated ink of a brush or a pen.
impl Device
{
    mtd brushPaint(code: u32)->Paint
        where ends .canvas
    {
        let brush = ref .state.brush
        var paint = Paint{code: code, color: brush.color, hatch: brush.hatch}
        paint.hatchOpaque = .state.opaque
        paint.hatchPaper  = .state.paperColor
        if brush.tile < 0
        {
            return paint
        }

        paint.tile = brush.tile
        if brush.stencil
        {
            let ink    = .state.textColor
            let paper  = .state.paperColor
            let source = ref .canvas.tiles[cast(u64, brush.tile)]
            if source.palette[0] != ink or source.palette[1] != paper
            {
                // A pattern already written keeps its colors, so another pair needs its own bitmap.
                if .tiles >= TileLimit
                {
                    .leaveOut(.Brush)
                }
                else
                {
                    var colored = .canvas.tiles[cast(u64, brush.tile)]
                    colored.palette[0] = ink
                    colored.palette[1] = paper
                    .canvas.tiles.add(#move colored)
                    .tiles     += 1
                    brush.tile = cast(s32, .canvas.tiles.count - 1)
                    paint.tile = brush.tile
                }
            }
        }

        // A tile of one color is a plain brush.
        let tile = ref .canvas.tiles[cast(u64, paint.tile)]
        if tile.width * tile.height <= 4096 and tile.colorCount(1) == 1
        {
            paint.color = tile.color(0, 0) & 0xFFFFFF
            paint.tile  = -1
        }

        return paint
    }

    // Fills an outline of the canvas with the brush.
    mtd fillOutline(outline: *const Outline, evenOdd: bool)
        where ends .canvas
    {
        .drawOutline(outline, evenOdd, true, false)
    }

    // Draws the contours of an outline of the canvas with the pen.
    mtd strokeOutline(outline: *const Outline)
        where ends .canvas
    {
        .drawOutline(outline, false, false, true)
    }

    mtd drawOutline(outline: *const Outline, evenOdd, filled, stroked: bool)
        where ends .canvas
    {
        let code                     = Rop.fromBinary(.state.operation)
        let style                    = .strokeStyle()
        let brush                    = .brushPaint(code)
        let pen                      = Paint{code: code, color: .state.pen.color}
        let fill: maybe *const Paint = filled and not .state.brush.hidden ? ref brush : null
        let line: maybe *const Paint = stroked and not .state.pen.hidden ? ref pen : null
        .canvas.draw(outline, evenOdd, fill, line, ref style, ref .state.clip)
    }

    // The line that the pen draws under the current mapping.
    mtd strokeStyle()->StrokeStyle
    {
        let pen   = ref .state.pen
        let unit  = .canvas.unit
        let width = pen.fixedWidth ? 0.0 : pen.width * .transform.scale()
        let thin  = width <= unit
        var style = StrokeStyle{width: Math.min(Math.max(width, .canvas.thinnest), 20_000.0), cap: pen.cap, join: pen.join, miterLimit: .state.miterLimit}
        var total = 0.0_f64
        for dash in pen.dashes
        {
            // A round or a square cap reaches into the gaps of a thick line.
            let size = dash * (thin ? unit : width)
            style.dashes.add(size)
            total += size
        }

        // Dashes too short to see draw a solid line.
        if total < unit
        {
            style.dashes.clear()
        }
        else
        {
            style.cap = .Flat
        }

        return style
    }

    // Draws a shape given in logical units, or adds it to the path that a record opened.
    mtd draw(shape: *const Outline, filled = true)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        if .inPath
        {
            .path.append(shape, .transform)
            .figureOpen = false
            return
        }

        var outline: Outline
        outline.append(shape, .transform)
        .drawOutline(ref outline, .state.evenOdd, filled, true)
    }

    mtd drawPolygon(points: [..] const Spot)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        if points.count > 1
        {
            var shape: Outline
            shape.addClosed(points)
            .draw(ref shape)
        }
    }

    mtd drawLine(points: [..] const Spot)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        if points.count > 1
        {
            var shape: Outline
            shape.addOpen(points)
            .draw(ref shape, false)
        }
    }

    mtd moveTo(point: Spot)
    {
        .state.position = point
        .figureOpen     = false
    }

    // Draws from the current position along `line`, whose first point is that position, and moves to its end.
    mtd continueLine(line: *const Outline)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        if line.points.count < 2
        {
            return
        }

        let start = .path.verbs.count
        let first = .path.points.count
        if .inPath and .figureOpen
        {
            // The figure already holds the first point.
            .path.append(line, .transform)
            .path.verbs.removeAt(start)
            .path.points.removeAt(first)
        }
        else
        {
            .draw(line, false)
            .figureOpen = .inPath
        }

        .state.position = line.points.back()
    }

    // Draws from the current position through `points`, and moves there.
    mtd lineTo(points: [..] const Spot)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        var shape: Outline
        shape.move(.state.position)
        for point in points
        {
            shape.line(deref point)
        }

        .continueLine(ref shape)
    }

    // Draws cubic curves from the current position, three points each, and moves to the last one.
    mtd curveTo(points: [..] const Spot)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        var shape: Outline
        shape.move(.state.position)
        for index in points.count / 3
        {
            shape.curve(points[index * 3], points[index * 3 + 1], points[index * 3 + 2])
        }

        .continueLine(ref shape)
    }
}

enum ArcKind
{
    Whole
    Arc
    ArcTo
    Chord
    Pie
}

// Rectangles, ellipses and their parts.
impl Device
{
    mtd drawBox(box: Box)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        .drawPolygon(box.corners())
    }

    mtd drawRoundBox(box: Box, width, height: f64)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        let across = Math.min(Math.abs(width), Math.abs(box.width())) / 2
        let down   = Math.min(Math.abs(height), Math.abs(box.height())) / 2
        if across <= 0 or down <= 0
        {
            .drawBox(box)
            return
        }

        const Quarter = 1.5707963267948966_f64
        let left   = Math.min(box.left, box.right) + across
        let right  = Math.max(box.left, box.right) - across
        let top    = Math.min(box.top, box.bottom) + down
        let bottom = Math.max(box.top, box.bottom) - down
        var shape: Outline
        for corner in 4_u64
        {
            let center = Spot{corner == 0 or corner == 3 ? right : left, corner < 2 ? bottom : top}
            shape.addArc(center, across, down, Quarter * corner, Quarter, corner != 0)
        }

        shape.close()
        .draw(ref shape)
    }

    // Adds an ellipse, or its part between the directions of `from` and `to`.
    private mtd const addArcTo(shape: *Outline, box: Box, from, last: Spot, whole, joined: bool)
    {
        const FullTurn = 6.283185307179586_f64

        let center = Spot{(box.left + box.right) / 2, (box.top + box.bottom) / 2}
        let radius = Spot{Math.abs(box.width()) / 2, Math.abs(box.height()) / 2}
        var begin  = 0.0_f64
        var sweep  = FullTurn
        if not whole
        {
            begin = Math.atan2((from.y - center.y) / nonZero(radius.y), (from.x - center.x) / nonZero(radius.x))
            let end = Math.atan2((last.y - center.y) / nonZero(radius.y), (last.x - center.x) / nonZero(radius.x))

            // Angles grow clockwise on a picture whose rows go down, unless the mapping mirrors the shape.
            let growing = (.transform.determinant() > 0) == .state.clockwise
            sweep = growing ? end - begin : begin - end
            if sweep <= 0
            {
                sweep += FullTurn
            }

            sweep = growing ? sweep : -sweep
        }

        shape.addArc(center, radius.x, radius.y, begin, sweep, joined)
    }

    mtd drawArc(box: Box, from, last: Spot, kind: ArcKind)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        var shape: Outline
        if kind == .ArcTo
        {
            shape.move(.state.position)
        }

        .addArcTo(ref shape, box, from, last, kind == .Whole, kind == .ArcTo)
        switch kind
        {
        case .Whole, .Chord:
            shape.close()
            .draw(ref shape)

        case .Arc:
            .draw(ref shape, false)

        case .ArcTo:
            .continueLine(ref shape)

        case .Pie:
            shape.line({(box.left + box.right) / 2, (box.top + box.bottom) / 2})
            shape.close()
            .draw(ref shape)
        }
    }

    // A line to the start of a circular arc, then the arc. The angles are in degrees, counterclockwise.
    mtd drawAngleArc(center: Spot, radius, start, sweep: f64)
        where ends .path.points
        where ends .path.verbs
        where ends .canvas
    {
        const Degree = 0.017453292519943295_f64
        if not Math.isFinite(start) or not Math.isFinite(sweep)
        {
            return
        }

        let side = .transform.determinant() > 0 ? -1.0 : 1.0
        var shape: Outline
        shape.move(.state.position)
        shape.addArc(center, radius, radius * side, withinTurn(start) * Degree, Math.clamp(sweep, -360.0, 360.0) * Degree, true)
        .continueLine(ref shape)
    }

    // Fills a box with one color, without an outline.
    mtd fillBox(box: Box, color: u32)
        where ends .canvas
    {
        let outline = .boxOutline(box)
        .canvas.fill(ref outline, false, Paint{color: color}, ref .state.clip)
    }

    // A pixel takes the size that a thin line has.
    mtd drawPixel(at: Spot, color: u32)
        where ends .canvas
    {
        let center = .transform.apply(at)
        let half   = .canvas.unit / 2
        var outline: Outline
        outline.addClosed(Box{center.x - half, center.y - half, center.x + half, center.y + half}.corners())
        .canvas.fill(ref outline, false, Paint{color: color}, ref .state.clip)
    }

    mtd const boxOutline(box: Box)->Outline
    {
        var shape:  Outline
        var result: #returntype
        shape.addClosed(box.corners())
        result.append(ref shape, .transform)
        return result
    }
}

// Clipping.
impl Device
{
    mtd clipBox(box: Box, mode: ClipMode)
        where ends .canvas
    {
        let outline = .boxOutline(box)
        .clipOutline(ref outline, false, mode)
    }

    mtd clipOutline(outline: *const Outline, evenOdd: bool, mode: ClipMode)
        where ends .canvas => .clipRegion(.canvas.regionOf(outline, evenOdd), mode)

    mtd clipRegion(region: Clip, mode: ClipMode)
        where ends .canvas
    {
        .state.clip = .canvas.combine(.state.clip, region, mode)
    }

    mtd resetClip() { .state.clip = .whole }

    mtd offsetClip(move: Spot)
        where ends .canvas
    {
        let origin = .transform.apply({})
        let end    = .transform.apply(move)
        .state.clip = .canvas.movedClip(ref .state.clip, end.x - origin.x, end.y - origin.y)
    }
}

// Regions made of boxes.
impl Device
{
    // The boxes of a region among the objects, on the canvas.
    mtd const regionOutline(index: u32)->Outline
    {
        return index < .objects.count and .objects[index].kind == .Region ? .boxesOutline(.objects[index].region.toSlice(), .transform) : Outline{}
    }

    mtd const boxesOutline(boxes: [..] const Box, transform: Matrix)->Outline
    {
        var result: #returntype
        for ref box in boxes
        {
            var shape: Outline
            shape.addClosed(box.corners())
            result.append(ref shape, transform)
        }

        return result
    }

    mtd selectRegion(index: u32)
        where ends .canvas
    {
        let region = .regionOutline(index)
        .clipOutline(ref region, false, .Copy)
    }

    mtd invertRegion(region: *const Outline)
        where ends .canvas
    {
        const Invert = 0x55
        .canvas.fill(region, false, Paint{code: Invert}, ref .state.clip)
    }

    // Fills the part of a region that lies near its border, as wide as `size` in logical units.
    mtd frameRegion(region: *const Outline, size: Spot)
        where ends .canvas
    {
        let origin = .transform.apply({})
        let end    = .transform.apply({Math.max(Math.abs(size.x), 1), Math.max(Math.abs(size.y), 1)})
        let across = Math.max(Math.abs(end.x - origin.x), .canvas.unit)
        let down   = Math.max(Math.abs(end.y - origin.y), .canvas.unit)

        // What stays inside when the region moves by its border to each corner is what the frame leaves out.
        var inner: Clip
        for corner in 4_u64
        {
            var moved: Outline
            moved.append(region, Matrix{dx: corner & 1 ? across : -across, dy: corner & 2 ? down : -down})
            let part = .canvas.regionOf(ref moved, false)
            inner = corner ? .canvas.combine(inner, part, .And) : part
        }

        let clip  = .state.clip
        let whole = .canvas.regionOf(region, false)
        .clipRegion(.canvas.combine(whole, inner, .Diff), .And)
        .fillOutline(region, false)
        .state.clip = clip
    }
}

// Block transfers.
impl Device
{
    // Paints a box with the brush alone.
    mtd transferPattern(box: Box, code: u32)
        where ends .canvas
    {
        let outline = .boxOutline(box)
        if not .state.brush.hidden or not Rop.readsPattern(code)
        {
            .canvas.fill(ref outline, false, .brushPaint(code), ref .state.clip)
        }
    }

    // Copies the part of a bitmap that starts at (`x`, `y`) from its top left corner into a parallelogram, given by its
    // corners that match the top left, the top right and the bottom left of the part.
    mtd transfer(bitmap, mask: *const Dib, x, y, width, height: f64, corners: [3] Spot, paint: *const Transfer)
        where ends .canvas
        where .canvas apart from bitmap, mask
    {
        if not bitmap.isValid() or not width or not height
        {
            .leaveOut(.Bitmap)
            return
        }

        let origin = .transform.apply(corners[0])
        let across = .transform.apply(corners[1])
        let down   = .transform.apply(corners[2])
        var placed = Matrix{(across.x - origin.x) / width,
                            (across.y - origin.y) / width,
                            (down.x - origin.x) / height,
                            (down.y - origin.y) / height,
                            origin.x,
                            origin.y}

        // Only the pixels that take part are written, so that those beside them cannot show at an edge.
        let left = cast(s32, Math.clamp(Math.floor(Math.min(x, x + width)), 0.0, cast(f64, bitmap.width)))
        let top  = cast(s32, Math.clamp(Math.floor(Math.min(y, y + height)), 0.0, cast(f64, bitmap.height)))
        let area = [left,
                    top,
                    cast(s32, Math.clamp(Math.ceil(Math.max(x, x + width)), 0.0, cast(f64, bitmap.width))),
                    cast(s32, Math.clamp(Math.ceil(Math.max(y, y + height)), 0.0, cast(f64, bitmap.height)))]
        if area[2] <= area[0] or area[3] <= area[1]
        {
            return
        }

        placed = Matrix{dx: left - x, dy: top - y}.followedBy(placed)
        let clip = ref .state.clip
        if paint.blended or paint.keyed
        {
            .canvas.drawBlended(bitmap, area, paint, placed, clip)
        }
        else if bitmap.encoded.count and
                paint.code == Rop.SourceCopy and
                not paint.masked and
                left == 0 and
                top == 0 and
                area[2] == bitmap.width and
                area[3] == bitmap.height
        {
            .canvas.drawEncoded(bitmap.encoded, bitmap.mediaType, bitmap.width, bitmap.height, placed, clip)
        }
        else
        {
            if Rop.readsPattern(paint.code) and (.state.brush.hatch >= 0 or .state.brush.tile >= 0)
            {
                .leaveOut(.Operation)
            }

            .canvas.transferBitmap(bitmap, mask, area, paint, .state.brush.color, placed, clip)
        }
    }

    // Copies a part of a bitmap into a box.
    mtd transferBox(bitmap, mask: *const Dib, x, y, width, height: f64, box: Box, paint: *const Transfer)
        where ends .canvas
        where .canvas apart from bitmap, mask
    {
        .transfer(bitmap, mask, x, y, width, height, [{box.left, box.top}, {box.right, box.top}, {box.left, box.bottom}], paint)
    }
}

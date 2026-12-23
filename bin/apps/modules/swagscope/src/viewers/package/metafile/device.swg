#global internal
#global namespace Viewers.Package.Metafile

using Core, Pixel

private const SavedStateLimit = 256
private const TileLimit       = 1024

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
    hidden: bool
    color:  u32
    hatch:  s32 = -1
    tile:   s32 = -1     // The index of a bitmap among those of the device.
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
    Other     // An object without a use here, which still takes its place in the table.
}

struct MetaObject
{
    kind:    MetaObjectKind
    pen:     Pen
    brush:   Brush
    font:    TextFont
    palette: Array!{u32}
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

// The drawing state that both kinds of metafile share, over the surface they draw on.
struct Device
{
    surface:        Surface
    fonts:          FontCache
    toSurface:      Matrix      // From device units to pixels of the surface.
    unit:           f64 = 1     // The size on the surface of what the picture takes for one device pixel.
    unitsPerMeterX: f64 = 3780
    unitsPerMeterY: f64 = 3780
    state:          DeviceState
    transform:      Matrix     // From logical units to pixels of the surface.
    saved:          Array!{DeviceState}
    objects:        Array!{MetaObject}
    tiles:          Array!{Dib}
    palette:        Array!{u32}
    path:           Outline
    inPath:         bool
    figureOpen:     bool
    fixedExtents:   bool     // The extents apply in every map mode, as in the records of a 16-bit metafile.
    approximate:    bool     // Part of the picture is left out, or only close to what it should be.
}

impl Device
{
    // Notes something that this reader leaves out.
    mtd leaveOut() { .approximate = true }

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
        .transform = state.world.followedBy(page).followedBy(.toSurface)
        if not state.world.isBounded() or not .transform.isBounded()
        {
            .leaveOut()
            state.world = {}
            .transform  = .toSurface
        }
    }

    mtd save()
    {
        if .saved.count >= SavedStateLimit
        {
            .leaveOut()
            return
        }

        .saved.add(.state)
    }

    // Goes back to a saved state: a positive number counts from the first, a negative one from the last.
    mtd restore(which: s32)
    {
        let count = cast(s32, .saved.count)
        if which == 0 or which > count or which < -count
        {
            return
        }

        let index = cast(u64, which > 0 ? which - 1 : count + which)
        .state = .saved[index]
        .saved.resize(index)

        var last = .state.clip.mask
        for ref state in .saved
        {
            last = Math.max(last, state.clip.mask)
        }

        .surface.releaseMasks(last)
        .updateTransform()
    }

    // Puts an object in the first free place of the table, as a 16-bit metafile numbers its objects.
    mtd addObject(object: #move MetaObject)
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
    {
        if index < .objects.count
        {
            .objects[index] = {}
        }
    }

    mtd select(index: u32)
    {
        if index >= .objects.count
        {
            return
        }

        let object = ref .objects[index]
        switch object.kind
        {
        case .Pen:           .state.pen = object.pen
        case .Brush:         .state.brush = object.brush
        case .Font:          .state.font = object.font
        case .Palette:       .palette = object.palette
        case .Empty, .Other: break
        }
    }

    // Keeps a bitmap that a brush repeats, and returns the brush.
    mtd tileBrush(tile: #move Dib)->Brush
    {
        if not tile.isValid() or .tiles.count >= TileLimit
        {
            .leaveOut()
            return Brush{color: 0x808080}
        }

        .tiles.add(#move tile)
        return Brush{tile: cast(s32, .tiles.count - 1)}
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
    {
        let brush = ref .state.brush
        var paint = Paint{code: code, color: brush.color, hatch: brush.hatch, unit: .unit}
        paint.hatchOpaque = .state.opaque
        paint.hatchPaper  = .state.paperColor
        if brush.tile >= 0
        {
            paint.tile = ref .tiles[cast(u64, brush.tile)]
        }

        return paint
    }

    // Fills an outline of the surface with the brush.
    mtd fillOutline(outline: *const Outline, evenOdd: bool)
    {
        if not .state.brush.hidden
        {
            .surface.fill(outline, evenOdd, .brushPaint(Rop.fromBinary(.state.operation)), .state.clip)
        }
    }

    // Draws the contours of an outline of the surface with the pen.
    mtd strokeOutline(outline: *const Outline)
    {
        let pen = ref .state.pen
        if pen.hidden or .surface.isExhausted()
        {
            return
        }

        let width = pen.fixedWidth ? 0.0 : pen.width * .transform.scale()
        let thin  = width <= .unit
        let half  = Math.min(Math.max(width, .unit) / 2, 10_000.0)
        var style = StrokeStyle{half: half, cap: pen.cap, join: pen.join, miterLimit: .state.miterLimit}
        var total = 0.0_f64
        for dash in pen.dashes
        {
            // A round or a square cap reaches into the gaps of a thick line.
            let size = dash * (thin ? .unit : width)
            style.dashes.add(size)
            total += size
        }

        if style.dashes.count & 1
        {
            style.dashes.add(style.dashes.toSlice())
            total *= 2
        }

        if total < 1
        {
            style.dashes.clear()
        }
        else
        {
            style.cap = .Flat
        }

        let area = style.outline(outline)
        .surface.spend(area.points.count * 8)
        .surface.fill(ref area, false, Paint{code: Rop.fromBinary(.state.operation), color: pen.color}, .state.clip)
    }

    // Draws a shape given in logical units, or adds it to the path that a record opened.
    mtd draw(shape: *const Outline, filled = true)
    {
        var outline: Outline
        outline.contours = shape.contours
        for point in shape.points
        {
            outline.points.add(.transform.apply(deref point))
        }

        if .inPath
        {
            let offset = .path.points.count
            for contour in outline.contours
            {
                .path.contours.add(Contour{contour.first + offset, contour.closed})
            }

            .path.points.add(outline.points.toSlice())
            .figureOpen = false
            return
        }

        if filled
        {
            .fillOutline(ref outline, .state.evenOdd)
        }

        .strokeOutline(ref outline)
    }

    mtd drawPolygon(points: [..] const Spot)
    {
        if points.count > 1
        {
            var shape: Outline
            shape.addClosed(points)
            .draw(ref shape)
        }
    }

    mtd drawLine(points: [..] const Spot)
    {
        if points.count > 1
        {
            var shape: Outline
            shape.start()
            shape.points.add(points)
            .draw(ref shape, false)
        }
    }

    mtd moveTo(point: Spot)
    {
        .state.position = point
        .figureOpen     = false
    }

    // Draws from the current position through `points`, and moves there.
    mtd lineTo(points: [..] const Spot)
    {
        if not points.count
        {
            return
        }

        if .inPath
        {
            .openFigure()
            for point in points
            {
                .path.add(.transform.apply(deref point))
            }
        }
        else
        {
            var shape: Outline
            shape.start()
            shape.add(.state.position)
            shape.points.add(points)
            .draw(ref shape, false)
        }

        .state.position = points[points.count - 1]
    }

    // Draws cubic curves from the current position, three points each, and moves to the last one.
    mtd curveTo(points: [..] const Spot)
    {
        var shape: Outline
        shape.start()
        shape.add(.state.position)
        for index in points.count / 3
        {
            shape.addCurve(points[index * 3], points[index * 3 + 1], points[index * 3 + 2])
        }

        .lineTo(shape.points.toSlice()[1 until shape.points.count])
    }

    mtd openFigure()
    {
        if not .figureOpen
        {
            .path.start()
            .path.add(.transform.apply(.state.position))
            .figureOpen = true
        }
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
    mtd drawBox(box: Box) => .drawPolygon(box.corners())

    mtd drawRoundBox(box: Box, width, height: f64)
    {
        let across = Math.min(Math.abs(width), Math.abs(box.width())) / 2
        let down   = Math.min(Math.abs(height), Math.abs(box.height())) / 2
        if across <= 0 or down <= 0
        {
            .drawBox(box)
            return
        }

        const Steps = 12
        let left   = Math.min(box.left, box.right) + across
        let right  = Math.max(box.left, box.right) - across
        let top    = Math.min(box.top, box.bottom) + down
        let bottom = Math.max(box.top, box.bottom) - down
        var points: Array!{Spot}
        for corner in 4
        {
            let center = Spot{corner == 0 or corner == 3 ? right : left, corner < 2 ? bottom : top}
            for step in 0 to Steps
            {
                let angle = (corner + cast(f64, step) / Steps) * 1.5707963267948966
                points.add(Spot{center.x + Math.cos(angle) * across, center.y + Math.sin(angle) * down})
            }
        }

        .drawPolygon(points.toSlice())
    }

    // The points of an ellipse, or of its part between the directions of `from` and `to`.
    private mtd const arcPoints(box: Box, from, last: Spot, whole: bool)->Array!{Spot}
    {
        const Steps    = 96
        const FullTurn = 6.283185307179586_f64

        let center = Spot{(box.left + box.right) / 2, (box.top + box.bottom) / 2}
        let radius = Spot{Math.abs(box.width()) / 2, Math.abs(box.height()) / 2}
        var begin  = 0.0_f64
        var sweep  = FullTurn
        if not whole
        {
            begin = Math.atan2((from.y - center.y) / nonZero(radius.y), (from.x - center.x) / nonZero(radius.x))
            let end = Math.atan2((last.y - center.y) / nonZero(radius.y), (last.x - center.x) / nonZero(radius.x))

            // Angles grow clockwise on a surface whose rows go down, unless the mapping mirrors the shape.
            let growing = (.transform.determinant() > 0) == .state.clockwise
            sweep = growing ? end - begin : begin - end
            if sweep <= 0
            {
                sweep += FullTurn
            }

            sweep = growing ? sweep : -sweep
        }

        var result: #returntype
        for step in 0 to Steps
        {
            let angle = begin + sweep * step / Steps
            result.add(Spot{center.x + Math.cos(angle) * radius.x, center.y + Math.sin(angle) * radius.y})
        }

        return result
    }

    mtd drawArc(box: Box, from, last: Spot, kind: ArcKind)
    {
        var points = .arcPoints(box, from, last, kind == .Whole)
        switch kind
        {
        case .Whole, .Chord:
            .drawPolygon(points.toSlice())

        case .Arc:
            .drawLine(points.toSlice())

        case .ArcTo:
            .lineTo(points.toSlice())

        case .Pie:
            points.add(Spot{(box.left + box.right) / 2, (box.top + box.bottom) / 2})
            .drawPolygon(points.toSlice())
        }
    }

    // A line to the start of a circular arc, then the arc. The angles are in degrees, counterclockwise.
    mtd drawAngleArc(center: Spot, radius, start, sweep: f64)
    {
        const Steps = 96
        if not Math.isFinite(start) or not Math.isFinite(sweep)
        {
            return
        }

        let side = .transform.determinant() > 0 ? -1.0 : 1.0
        var points: Array!{Spot}
        for step in 0 to Steps
        {
            let angle = (start + Math.clamp(sweep, -360.0, 360.0) * step / Steps) * 0.017453292519943295
            points.add(Spot{center.x + Math.cos(angle) * radius, center.y + Math.sin(angle) * radius * side})
        }

        .lineTo(points.toSlice())
    }

    // Fills a box with one color, without an outline.
    mtd fillBox(box: Box, color: u32)
    {
        let outline = .boxOutline(box)
        .surface.fill(ref outline, false, Paint{color: color}, .state.clip)
    }

    // A pixel takes the size that a thin line has.
    mtd drawPixel(at: Spot, color: u32)
    {
        let center = .transform.apply(at)
        let half   = .unit / 2
        var outline: Outline
        outline.addClosed(squareAround(center, half))
        .surface.fill(ref outline, false, Paint{color: color}, .state.clip)
    }

    mtd const boxOutline(box: Box)->Outline
    {
        var result: #returntype
        result.start()
        for corner in box.corners()
        {
            result.add(.transform.apply(deref corner))
        }

        result.close()
        return result
    }
}

// Clipping.
impl Device
{
    mtd clipBox(box: Box, mode: ClipMode)
    {
        let outline = .boxOutline(box)
        .clipOutline(ref outline, false, mode)
    }

    mtd clipOutline(outline: *const Outline, evenOdd: bool, mode: ClipMode)
    {
        let points = outline.points.toSlice()
        let level  = outline.contours.count == 1 and
                     points.count == 4 and
                     Math.abs(points[0].y - points[1].y) < 0.01 and
                     Math.abs(points[1].x - points[2].x) < 0.01 and
                     Math.abs(points[2].y - points[3].y) < 0.01 and
                     Math.abs(points[3].x - points[0].x) < 0.01
        if level and (mode == .And or mode == .Copy)
        {
            var clip = mode == .Copy ? .surface.wholeClip() : .state.clip
            clip.left   = Math.max(clip.left, cast(s32, Math.round(Math.min(points[0].x, points[2].x))))
            clip.top    = Math.max(clip.top, cast(s32, Math.round(Math.min(points[0].y, points[2].y))))
            clip.right  = Math.min(clip.right, cast(s32, Math.round(Math.max(points[0].x, points[2].x))))
            clip.bottom = Math.min(clip.bottom, cast(s32, Math.round(Math.max(points[0].y, points[2].y))))
            .state.clip = clip
            return
        }

        var shared = false
        for ref state in .saved where state.clip.mask == .state.clip.mask
        {
            shared = true
        }

        if not .surface.combine(ref .state.clip, outline, evenOdd, mode, shared)
        {
            .leaveOut()
        }
    }

    mtd resetClip() { .state.clip = .surface.wholeClip() }
}

// Block transfers.
impl Device
{
    // Paints a box with the brush alone.
    mtd transferPattern(box: Box, code: u32)
    {
        let outline = .boxOutline(box)
        if not .state.brush.hidden or not Rop.readsPattern(code)
        {
            .surface.fill(ref outline, false, .brushPaint(code), .state.clip)
        }
    }

    // Copies the part of a bitmap that starts at (`x`, `y`) from its top left corner into a parallelogram, given by its
    // corners that match the top left, the top right and the bottom left of the part.
    mtd transfer(bitmap: *const Dib, x, y, width, height: f64, corners: [3] Spot, paint: Paint)
    {
        if not bitmap.isValid() or not width or not height
        {
            .leaveOut()
            return
        }

        let origin = .transform.apply(corners[0])
        let across = .transform.apply(corners[1])
        let down   = .transform.apply(corners[2])
        let placed = Matrix{(across.x - origin.x) / width,
                            (across.y - origin.y) / width,
                            (down.x - origin.x) / height,
                            (down.y - origin.y) / height,
                            origin.x,
                            origin.y}
        var shape: Outline
        let opposite = Spot{across.x + down.x - origin.x, across.y + down.y - origin.y}
        shape.addClosed([origin, across, opposite, down])

        var used = paint
        used.bitmap      = bitmap
        used.toBitmap    = placed.inverse()
        used.toBitmap.dx += x
        used.toBitmap.dy += y

        // Rounding at an edge must not reach the pixels beside the part.
        let left = Math.clamp(Math.min(x, x + width), 0.0, cast(f64, bitmap.width))
        let top  = Math.clamp(Math.min(y, y + height), 0.0, cast(f64, bitmap.height))
        used.area = [cast(s32, left),
                     cast(s32, top),
                     cast(s32, Math.clamp(Math.max(x, x + width), 0.0, cast(f64, bitmap.width))),
                     cast(s32, Math.clamp(Math.max(y, y + height), 0.0, cast(f64, bitmap.height)))]
        if used.area[2] <= used.area[0] or used.area[3] <= used.area[1]
        {
            return
        }

        .surface.fill(ref shape, false, used, .state.clip)
    }

    // Copies a part of a bitmap into a box.
    mtd transferBox(bitmap: *const Dib, x, y, width, height: f64, box: Box, paint: Paint)
    {
        .transfer(bitmap, x, y, width, height, [{box.left, box.top}, {box.right, box.top}, {box.left, box.bottom}], paint)
    }
}

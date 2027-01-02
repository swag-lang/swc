#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Typeface

using Core, Pixel, TrueType

// A composite glyph and one of the glyphs it draws.
struct GlyphUse
{
    component, composite: u32
}

// Lists which composite glyphs draw each glyph, sorted by component, then by composite.
//
// Only `glyf` outlines have components. A damaged record leaves out that composite alone.
func buildGlyphUses(face: *Face)->Array!{GlyphUse}
{
    var result: #returntype
    if face.isPostScript()
    {
        return result
    }

    for glyph in face.glyphCount
    {
        let record = catch face.glyphRecord(glyph) { continue }
        for component, index in record.components
        {
            // A glyph drawn twice by the same composite is one use.
            var repeated = false
            for earlier in record.components.toSlice()[until index] where earlier.glyphIndex == component.glyphIndex
            {
                repeated = true
                break
            }

            if not repeated
            {
                result.add({component.glyphIndex, glyph})
            }
        }
    }

    result.sort(func(a, b) => a.component != b.component ? a.component <=> b.component : a.composite <=> b.composite)
    return result
}

// Returns the composites of [[buildGlyphUses]] that draw `glyph`.
func usesOfGlyph(uses: [..] const GlyphUse, glyph: u32)->[..] const GlyphUse
{
    var first = 0_u64
    var last  = uses.count
    while first < last
    {
        let middle = first + (last - first) / 2
        if uses[middle].component < glyph
        {
            first = middle + 1
        }
        else
        {
            last = middle
        }
    }

    var end = first
    while end < uses.count and uses[end].component == glyph
    {
        end += 1
    }

    return uses[first until end]
}

// One stored point of an outline, in font units.
struct GlyphPoint
{
    x, y:    f32
    onCurve: bool
}

// A box in font units.
struct GlyphBounds
{
    xMin, yMin, xMax, yMax: f32
}

// Everything the detail panel says of one glyph, read from the face in font units.
struct GlyphDetails
{
    index:        u32
    name:         String           // Name the font gives the glyph, or empty.
    characters:   Array!{rune}     // Characters the selected map draws with it, the first one first.
    record:       GlyphRecord
    advance:      u16
    ascender:     s16     // The face's ascender and descender, in font units; the latter is negative.
    descender:    s16
    hasVertical:  bool     // Whether the face states vertical metrics.
    advanceY:     u16
    topBearing:   s16
    readable:     bool     // Whether the outline could be loaded; every field below needs it.
    contourCount: u32
    points:       Array!{GlyphPoint}
    commands:     Array!{OutlineCommand}
    ink, control: GlyphBounds
    layers:       Array!{ColorGlyphLayer}
}

private impl GlyphDetails
{
    // The outline is loaded at one pixel for each font unit, in 26.6 coordinates.
    func bounds(box: BBox)->GlyphBounds => {cast(f32, box.xMin) / 64, cast(f32, box.yMin) / 64, cast(f32, box.xMax) / 64, cast(f32, box.yMax) / 64}

    mtd readOutline(face: *Face) fail
    {
        try face.setPixelSize(face.unitsPerEm, face.unitsPerEm)
        try face.loadGlyph(.index)
        let outline = ref face.glyph.outline
        .contourCount = cast(u32, outline.contours.count)
        .commands     = outline.decompose()
        .ink          = bounds(outline.inkBounds())
        .control      = bounds(outline.bounds())
        let count = cast(u32, outline.points.count)
        .points.reserve(count)
        for at in count
        {
            // The low bit of a tag marks a point on the curve.
            let point = outline.points[at]
            .points.add({cast(f32, point.x) / 64, cast(f32, point.y) / 64, (outline.tags[at] & 1) != 0})
        }

        .readable = true
    }
}

impl GlyphDetails
{
    // Reads the glyph `index` of `face`, whose reusable slot it replaces. A damaged outline or
    // record leaves `readable` unset and keeps what the other tables say.
    func read(face: *Face, index: u32, firstCharacter: rune, coverage: *const Coverage)->GlyphDetails
        where ends face.familyName
        where ends face.glyph.bitmap.pitch
        where ends face.glyph
        where ends face
    {
        var result: #returntype
        result.index = index
        result.name  = face.glyphName(index) orelse ""
        if firstCharacter
        {
            result.characters.add(firstCharacter)
        }

        for shared in coverage.aliasesOf(index)
        {
            result.characters.add(shared.character)
        }

        result.advance   = catch face.getAdvanceWidth(index) orelse 0
        result.ascender  = face.ascender
        result.descender = face.descender
        let vertical = catch face.getVerticalMetrics(index) orelse null
        if vertical
        {
            result.hasVertical = true
            result.advanceY    = vertical.advanceHeight
            result.topBearing  = vertical.topSideBearing
        }

        result.layers = catch face.getColorLayers(index) orelse {}
        catch
        {
            result.record = try face.glyphRecord(index)
            try result.readOutline(face)
        }

        return result
    }

    // Returns the box the drawing covers: the ink, the advance, the baseline and the face's height.
    mtd const extent()->GlyphBounds
    {
        return {Math.min(0, .ink.xMin),
                Math.min(0, .ink.yMin, cast(f32, .descender)),
                Math.max(cast(f32, .advance), .ink.xMax),
                Math.max(0, .ink.yMax, cast(f32, .ascender))}
    }

    // Returns how many stored points lie on the curve.
    mtd const onCurveCount()->u32
    {
        var result = 0_u32
        for point in .points where point.onCurve
        {
            result += 1
        }

        return result
    }
}

// The outline of a glyph fitted in a frame, with the lines its metrics stand on.
struct GlyphDrawing
{
    paths:  LinePathList
    points: Array!{GlyphPoint}         // In frame coordinates.
    width:  f32                        // Frame width.
    height: f32                        // Frame height.
    baseline, origin, advance: f32     // Frame positions of the baseline, the pen and the next pen.
    ascender, descender:       f32     // Frame positions of the face's two vertical metrics.
    box:                       Math.Rectangle     // The bounding box of the ink, in frame coordinates.
    shown:  bool                       // Whether there is an outline to draw.
}

impl GlyphDrawing
{
    // Points drawn at most: past them the marks would cover the shape they explain.
    const PointLimit = 240_u64

    // Air between the drawing and the edges of its frame.
    const Inset = 18.0_f32

    func fit(details: *const GlyphDetails, width, height: f32)->GlyphDrawing
    {
        var result: #returntype
        result.width  = width
        result.height = height
        result.shown  = details.readable and not details.commands.isEmpty()
        if not result.shown
        {
            return result
        }

        let box    = details.extent()
        let across = Math.max(1, box.xMax - box.xMin)
        let tall   = Math.max(1, box.yMax - box.yMin)
        let scale  = Math.min((width - 2 * Inset) / across, (height - 2 * Inset) / tall)
        let left   = (width - across * scale) * 0.5 - box.xMin * scale
        let base   = (height + tall * scale) * 0.5 + box.yMin * scale
        result.origin   = left
        result.advance  = left + details.advance * scale
        result.baseline = base
        result.ascender  = base - details.ascender * scale
        result.descender = base - details.descender * scale
        result.box       = {left + details.ink.xMin * scale,
                            base - details.ink.yMax * scale,
                            (details.ink.xMax - details.ink.xMin) * scale,
                            (details.ink.yMax - details.ink.yMin) * scale}

        // Path positions come in 26.6 font units, with y growing upward.
        let unit  = scale / 64
        let place = func|left, base, unit|(point: TrueType.Vector)->Math.Vector2 => {left + point.x * unit, base - point.y * unit}
        var path: maybe *LinePath
        for command in details.commands
        {
            switch #complete command.op
            {
            case .MoveTo:
                let start = place(command.point)
                path = result.paths.newPath()
                path.start(start.x, start.y)

            case .LineTo:
                let end = place(command.point)
                path!.lineTo(end.x, end.y)

            case .ConicTo:
                let control = place(command.conic.control)
                let end     = place(command.conic.endPoint)
                path!.bezierTo(end.x, end.y, control.x, control.y)

            case .CubicTo:
                let first  = place(command.cubic.control0)
                let second = place(command.cubic.control1)
                let end    = place(command.cubic.endPoint)
                path!.bezierTo(end.x, end.y, first.x, first.y, second.x, second.y)
            }
        }

        if details.points.count <= PointLimit
        {
            for point in details.points
            {
                result.points.add({left + point.x * scale, base - point.y * scale, point.onCurve})
            }
        }

        return result
    }

    // Paints the drawing with its frame at `(x, y)`.
    mtd paint(painter: *Painter, x, y: f32, ink, body, guide, mark: Color)
        where ends painter.commandBuffer
        where ends .paths
        where ends painter.stackTransform
        where ends painter.sharedLinePath
        where ends painter.gradientStops
        where ends painter.scanContourEnds
        where ends painter.vertexBuffer
        where ends painter.scanPoints
    {
        if not .shown
        {
            return
        }

        // The side bearings are the room between the pen positions and the ink; a negative one
        // overhangs, and is tinted just the same.
        let tint = mark.withAlphaF32(0.12)
        let tall = .descender - .ascender
        for bearing in [[.origin, .box.x], [.box.right(), .advance]]
        {
            painter.fillRect({x + Math.min(bearing[0], bearing[1]), y + .ascender, Math.abs(bearing[1] - bearing[0]), tall}, tint)
        }

        painter.fillRect({x, Math.round(y + .ascender), .width, 1}, guide)
        painter.fillRect({x, Math.round(y + .descender), .width, 1}, guide)
        painter.drawRect({x + .box.x, y + .box.y, .box.width, .box.height}, mark.withAlphaF32(0.45))
        painter.fillRect({x, Math.round(y + .baseline), .width, 1}, guide)
        painter.fillRect({Math.round(x + .origin), y, 1, .height}, guide)
        painter.fillRect({Math.round(x + .advance), y, 1, .height}, guide)

        painter.pushTransform()
        painter.translateTransform(x, y)
        painter.fillPath(ref .paths, body, .NonZero)
        painter.drawPath(ref .paths, Pen.createSolid(ink, 1.25))
        for point in .points
        {
            // A square stands on the curve, a hollow dot steers it.
            if point.onCurve
            {
                painter.fillRect({point.x - 2, point.y - 2, 4, 4}, mark)
            }
            else
            {
                painter.fillCircle(point.x, point.y, 3, mark)
                painter.fillCircle(point.x, point.y, 2, body)
            }
        }

        painter.popTransform()
    }
}

using Swag, Core

// Identifies one operation in a decomposed glyph contour.
public enum OutlineCommandKind
{
    MoveTo      // Starts a new contour at `p0`.
    LineTo      // Adds a straight segment ending at `p0`.
    ConicTo     // Adds a quadratic Bézier with control `p0` and endpoint `p1`.
    CubicTo     // Adds a cubic Bézier with controls `p0`, `p1` and endpoint `p2`.
}

// Represents one path operation produced by [[TrueType.Outline.decompose]].
//
// Coordinates use 26.6 fixed-point pixels. Each operation carries the points it uses.
public struct OutlineCommand
{
    public
    {
        // Operation represented by this value, with its points.
        using op: union(OutlineCommandKind)
        {
            case .MoveTo, .LineTo: point: Vector     // Destination point.
            case .ConicTo:         conic: struct{ control, endPoint: Vector }     // Quadratic Bézier control and endpoint.
            case .CubicTo:         cubic: struct{ control0, control1, endPoint: Vector }     // Cubic Bézier controls and endpoint.
        }
    }
}

// Exposes the borrowed contours of the current scalable glyph.
//
// Points use 26.6 fixed-point pixels with y growing upward. `contours` stores the
// inclusive last point index of each contour; `tags` identifies on-curve points.
// All pointed-to storage belongs to the parent [[TrueType.Face]] and is replaced
// by the next glyph load.
public struct Outline
{
    // The face owns the arrays and their shape. Public outline methods may mutate
    // the pointed-to coordinates without allowing callers to replace the view.

    public readonly
    {
        contourCount: s16                  // Number of closed contours.
        pointCount:   s16                  // Total number of outline points.
        points:       maybe [*] Vector     // Borrowed point array, or null when empty.
        tags:         maybe [*] u8         // Borrowed point-tag array, or null when empty.
        contours:     maybe [*] s16        // Borrowed inclusive contour-end indices.
        flags:        s32                  // Reserved outline flags; currently zero.
    }
}

public impl Outline
{
    internal func borrowed(points: maybe [*] Vector, tags: maybe [*] u8, contours: maybe [*] s16, pointCount, contourCount: s16)->Outline
        where result from points or tags or contours
    {
        with var result: #returntype
        {
            .points       = points
            .tags         = tags
            .contours     = contours
            .pointCount   = pointCount
            .contourCount = contourCount
        }

        return result
    }

    internal mtd reset()
    {
        Swag.init(me, 1)
    }

    internal mtd setView(points: maybe [*] Vector, tags: maybe [*] u8, contours: maybe [*] s16, pointCount, contourCount: s16)
        where .contours keeps contours
        where .points keeps points
        where .tags keeps tags
    {
        .points       = points
        .tags         = tags
        .contours     = contours
        .pointCount   = pointCount
        .contourCount = contourCount
        .flags        = 0
    }

    // Returns the control box of the outline's stored points.
    //
    // Coordinates use 26.6 fixed-point pixels. The box includes Bézier control
    // points, so it may be larger than the exact ink bounds. An empty outline
    // returns a box whose coordinates are all zero.
    mtd const bounds()->BBox
    {
        let raw = computeOutlineBounds(me)
        return BBox{raw.minX, raw.minY, raw.maxX, raw.maxY}
    }

    // Returns the bounds of the drawn curves, control points excluded.
    //
    // Coordinates use 26.6 fixed-point pixels and are rounded outward, so the box holds every point
    // of the contours. It is never larger than [[TrueType.Outline.bounds]]. An empty outline returns
    // a box whose coordinates are all zero.
    mtd const inkBounds()->BBox => measureInkBounds(me)

    // Translates every point by a 26.6 fixed-point offset.
    mtd translate(xOffset, yOffset: s32)
    {
        if .pointCount <= 0
        {
            return
        }

        let points = unwrap .points
        for index in cast(u32, .pointCount)
        {
            points[index].x += xOffset
            points[index].y += yOffset
        }
    }

    // Applies a 16.16 fixed-point linear transform to every point.
    //
    // Translation is intentionally not part of [[TrueType.Matrix]]; call
    // [[TrueType.Outline.translate]] separately when required.
    mtd transform(matrix: Matrix)
    {
        if .pointCount <= 0
        {
            return
        }

        let points = unwrap .points
        for index in cast(u32, .pointCount)
        {
            let pt = points[index]
            points[index].x = roundDiv(cast(s64, pt.x) * matrix.xx + cast(s64, pt.y) * matrix.xy, 65536)
            points[index].y = roundDiv(cast(s64, pt.x) * matrix.yx + cast(s64, pt.y) * matrix.yy, 65536)
        }
    }

    // Thickens the current outline by the requested 26.6 fixed-point strength.
    //
    // The outline is mutated in place. Positive strengths add ink while preserving
    // counters; load the glyph again to recover its original shape.
    mtd embolden(strength: s32) fail
    {
        if .pointCount <= 0 or .contourCount <= 0 or not strength
        {
            return
        }

        // Orientation must be computed once for the whole glyph, not per contour.
        // Outer contours and their holes (counters) are wound in opposite
        // directions, so a single shift sign expands the outer ring and shrinks
        // the holes - both adding ink. Re-deriving the winding per contour would
        // instead grow the holes, making letters bigger but not actually bolder.
        let ccw = totalOutlineSignedArea(me) >= 0

        // Match FreeType's FT_Outline_EmboldenXY, which halves the strength before
        // shifting: each side of a stem moves by strength/2, so the stem thickens by
        // strength total. Shifting by the full strength per side would otherwise
        // double the visual weight for the same nominal value.
        let perSide = cast(f64, strength) * 0.5

        var start    = 0_u32
        let points   = unwrap .points
        let contours = unwrap .contours
        for index in cast(u32, .contourCount)
        {
            let endIdx = cast(u32, contours[index])
            let slice  = Swag.makeSlice(points + start, endIdx - start + 1)
            applyEmboldenToContour(slice, perSide, ccw)
            start = endIdx + 1
        }
    }

    // Converts the contours into an owned sequence of path commands.
    //
    // Quadratic TrueType segments become `ConicTo` commands. The returned array
    // remains valid independently of the face's reusable glyph slot.
    mtd const decompose()->Array!{OutlineCommand} => buildOutlineCommands(me)
}

func midpoint(a, b: Vector)->Vector
{
    var result: #returntype
    result.x = cast(s32, ((cast(s64, a.x) + b.x) / 2))
    result.y = cast(s32, ((cast(s64, a.y) + b.y) / 2))
    return result
}

func pointsEqual(a, b: Vector)->bool => a.x == b.x and a.y == b.y

func isOnCurve(tag: u8)->bool => (tag & CURVE_TAG_ON) != 0

func isCubicControl(tag: u8)->bool => (tag & (CURVE_TAG_ON | CURVE_TAG_CUBIC)) == CURVE_TAG_CUBIC

func buildOutlineCommandsInto(outline: *const Outline, commands: *Array!{OutlineCommand})
    where ends commands
{
    commands.clear()
    if outline.contourCount <= 0 or outline.pointCount <= 0
    {
        return
    }

    var contourStart = 0_u32
    let points       = cast([*] const Vector, unwrap outline.points)
    let tags         = cast([*] const u8, unwrap outline.tags)
    let contours     = cast([*] const s16, unwrap outline.contours)
    for index in cast(u32, outline.contourCount)
    {
        let contourEnd = cast(u32, contours[index])
        let first      = points[contourStart]
        let last       = points[contourEnd]
        let firstOn    = isOnCurve(tags[contourStart])
        let lastOn     = isOnCurve(tags[contourEnd])

        var startPoint: Vector
        var current:    Vector
        var idx = contourStart

        if firstOn
        {
            startPoint = first
            current    = first
            commands.add(OutlineCommand{op: .MoveTo{first}})
            idx += 1
        }
        else
        {
            startPoint = lastOn ? last : midpoint(last, first)
            current    = startPoint
            commands.add(OutlineCommand{op: .MoveTo{startPoint}})
        }

        while idx <= contourEnd
        {
            let point = points[idx]
            if isOnCurve(tags[idx])
            {
                commands.add(OutlineCommand{op: .LineTo{point}})
                current = point
                idx     += 1
                continue
            }

            // A PostScript outline stores its two cubic controls consecutively, and the
            // segment ends on the point that follows them — the contour's own start when
            // the last curve closes the loop.
            if isCubicControl(tags[idx])
            {
                let secondIdx = idx + 1 > contourEnd ? contourStart : idx + 1
                let endIdx    = idx + 2 > contourEnd ? contourStart : idx + 2
                let endPoint  = idx + 2 > contourEnd ? startPoint : points[endIdx]
                commands.add(OutlineCommand{op: .CubicTo{point, points[secondIdx], endPoint}})
                current = endPoint
                idx     += 3
                continue
            }

            let nextIdx = idx == contourEnd ? contourStart : idx + 1
            let nextPt  = points[nextIdx]
            if isOnCurve(tags[nextIdx])
            {
                commands.add(OutlineCommand{op: .ConicTo{point, nextPt}})
                current = nextPt
                idx     += 2
            }
            else
            {
                let mid = midpoint(point, nextPt)
                commands.add(OutlineCommand{op: .ConicTo{point, mid}})
                current = mid
                idx     += 1
            }
        }

        if not pointsEqual(current, startPoint)
        {
            commands.add(OutlineCommand{op: .LineTo{startPoint}})
        }

        contourStart = contourEnd + 1
    }
}

func buildOutlineCommands(outline: *const Outline)->Array!{OutlineCommand}
{
    var commands: Array!{OutlineCommand}
    buildOutlineCommandsInto(outline, ref commands)
    return commands
}

private struct InkRange
{
    low:  f64 = Swag.F64.Max
    high: f64 = -Swag.F64.Max
}

private impl InkRange
{
    mtd include(value: f64)
    {
        .low  = Math.min(.low, value)
        .high = Math.max(.high, value)
    }

    // A curve leaves the box of its two ends only where its derivative is zero.
    mtd includeConic(start, control, end: f64)
    {
        .include(end)
        let bend = start - 2 * control + end
        if bend == 0
        {
            return
        }

        let t = (start - control) / bend
        if t > 0 and t < 1
        {
            .include(start + t * (2 * (control - start) + t * bend))
        }
    }

    mtd includeCubic(start, control0, control1, end: f64)
    {
        .include(end)

        // The derivative is 3 * (a * t^2 + 2 * b * t + c).
        let a = end - 3 * control1 + 3 * control0 - start
        let b = control1 - 2 * control0 + start
        let c = control0 - start
        var roots: [2] f64 = [-1, -1]
        if Math.abs(a) < 1e-9
        {
            roots[0] = b == 0 ? -1.0 : -c / (2 * b)
        }
        else if b * b >= a * c
        {
            let spread = Math.sqrt(b * b - a * c)
            roots[0] = (-b - spread) / a
            roots[1] = (-b + spread) / a
        }

        for t in roots where t > 0 and t < 1
        {
            let u = 1 - t
            .include(u * u * u * start + 3 * u * u * t * control0 + 3 * u * t * t * control1 + t * t * t * end)
        }
    }
}

private func measureInkBounds(outline: *const Outline)->BBox
{
    let commands = buildOutlineCommands(outline)
    if commands.isEmpty()
    {
        return {}
    }

    var x, y: InkRange
    var pen:  Vector
    for command in commands
    {
        switch #complete command.op
        {
        case .MoveTo, .LineTo:
            pen = command.point
            x.include(pen.x)
            y.include(pen.y)

        case .ConicTo:
            let curve = command.conic
            x.includeConic(pen.x, curve.control.x, curve.endPoint.x)
            y.includeConic(pen.y, curve.control.y, curve.endPoint.y)
            pen = curve.endPoint

        case .CubicTo:
            let curve = command.cubic
            x.includeCubic(pen.x, curve.control0.x, curve.control1.x, curve.endPoint.x)
            y.includeCubic(pen.y, curve.control0.y, curve.control1.y, curve.endPoint.y)
            pen = curve.endPoint
        }
    }

    return BBox{cast(s32, Math.floor(x.low)), cast(s32, Math.floor(y.low)),
                cast(s32, Math.ceil(x.high)), cast(s32, Math.ceil(y.high))}
}

func contourSignedArea(points: [..] const Vector)->f64
{
    if points.count < 3
    {
        return 0
    }

    var area: f64 = 0.0
    for index in points.count
    {
        let p0 = points[index]
        let p1 = points[(index + 1) % points.count]
        area += cast(f64, p0.x) * cast(f64, p1.y) - cast(f64, p1.x) * cast(f64, p0.y)
    }

    return area * 0.5
}

// Sum the signed area of every contour. For a well-formed glyph the outer
// contour dominates, so the sign gives the glyph orientation; the magnitude is
// the net filled area (outer minus holes).
func totalOutlineSignedArea(outline: *const Outline)->f64
{
    if outline.pointCount <= 0 or outline.contourCount <= 0
    {
        return 0
    }

    var total    = 0.0_f64
    var start    = 0_u32
    let points   = cast([*] const Vector, unwrap outline.points)
    let contours = cast([*] const s16, unwrap outline.contours)
    for index in cast(u32, outline.contourCount)
    {
        let endIdx = cast(u32, contours[index])
        let slice  = Swag.makeSlice(points + start, endIdx - start + 1)
        total += contourSignedArea(slice)
        start = endIdx + 1
    }

    return total
}

// Returns the 26.6 unit nearest to `value`, and the one further from zero for a half.
//
// A shift of half a unit is common, and its computation often ends one rounding error below the half. Adding the half
// before the fraction is dropped rounds the sum up, so such a value counts as the half that it stands for.
func nearestUnit(value: f64)->s32 => cast(s32, Math.trunc(value + (value < 0 ? -0.5 : 0.5)))

func applyEmboldenToContour(points: [..] Vector, strength: f64, ccw: bool)
{
    if points.count < 2 or Math.isZeroEpsilon(cast(f32, strength))
    {
        return
    }

    var source: Array!{Vector}
    source.add(points)

    for index in points.count
    {
        let prev = source[(source.count + index - 1) % source.count]
        let cur  = source[index]
        let next = source[(index + 1) % source.count]

        var e0x = cast(f64, cur.x) - cast(f64, prev.x)
        var e0y = cast(f64, cur.y) - cast(f64, prev.y)
        var e1x = cast(f64, next.x) - cast(f64, cur.x)
        var e1y = cast(f64, next.y) - cast(f64, cur.y)

        let len0 = Math.sqrt(e0x * e0x + e0y * e0y)
        let len1 = Math.sqrt(e1x * e1x + e1y * e1y)
        if Math.isZeroEpsilon(cast(f32, len0))
        {
            e0x = e1x
            e0y = e1y
        }

        if Math.isZeroEpsilon(cast(f32, len1))
        {
            e1x = e0x
            e1y = e0y
        }

        let il0 = Math.isZeroEpsilon(cast(f32, len0)) ? 0.0 : 1.0 / Math.max(len0, 0.0001)
        let il1 = Math.isZeroEpsilon(cast(f32, len1)) ? 0.0 : 1.0 / Math.max(len1, 0.0001)
        let n0x = ccw ? e0y * il0 : -e0y * il0
        let n0y = ccw ? -e0x * il0 : e0x * il0
        let n1x = ccw ? e1y * il1 : -e1y * il1
        let n1y = ccw ? -e1x * il1 : e1x * il1

        var dirx = n0x + n1x
        var diry = n0y + n1y

        // Keep both squared terms rounded before normalization: FMA can move a 26.6 tie.
        let dirLen = Math.sqrt(Math.mulAdd(dirx, dirx, diry * diry))
        if Math.isZeroEpsilon(cast(f32, dirLen))
        {
            dirx = n1x
            diry = n1y
        }
        else
        {
            dirx /= dirLen
            diry /= dirLen
        }

        // The reciprocal dot controls the displacement; round both products before adding.
        let dot   = Math.abs(Math.mulAdd(dirx, n1x, diry * n1y))
        let miter = dot > 0.25 ? Math.min(4.0, 1.0 / dot) : 1.0

        // Round the displacement before adding the origin at the final 26.6 boundary.
        points[index].x = nearestUnit(Math.mulAdd(dirx * strength, miter, cast(f64, cur.x)))
        points[index].y = nearestUnit(Math.mulAdd(diry * strength, miter, cast(f64, cur.y)))
    }
}

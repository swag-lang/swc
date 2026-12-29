using Core, Core.Math, Swag

// Selects how a [[Pixel.LinePathList]] is stroked.
public enum DrawPathListMode
{
    Separate     // Stroke each path independently, including its own caps.
    Merge        // Treat compatible paths as one continuous stroke.
}

private const RoundDashDiagonal = 0.7071067811865476_f32
private const RoundDashArc: [5] Math.Vector2 = [{1, 0}, {RoundDashDiagonal, RoundDashDiagonal}, {0, 1}, {-RoundDashDiagonal, RoundDashDiagonal}, {-1, 0}]

private struct ScanDashPiece
{
    first, last, normal: Math.Vector2
}

struct Context
{
    posBuffer: Array!{Math.Vector2}
    penSize:   f32

    // Half width the quads and the joins are laid down at: half the pen, plus the border
    // when this walk is painting one. The caps are shaped from `capSize2` instead, so a
    // border keeps the cap it belongs to and only offsets it.
    penSize2: f32
    capSize2: f32

    // Width of the border this walk paints outside the stroke; zero for the stroke itself.
    outline: f32

    // Direction of the segment last laid down, used to close the border across a butt end.
    dir:             Math.Vector2
    beginLine:       bool
    firstLine:       bool
    lastLineInvalid: bool
    lastLineOmitted: bool
    dashEndRecorded: bool
    collectDash:     bool
    firstDashCap:    DashCapStyle
    dashPieces:      StaticArray!{ScanDashPiece, 4}
    fixedOpenDashes: bool
    normalPrev:      Math.Vector2
    normalFirst:     Math.Vector2
    normal:          Math.Vector2
    prim1, prim2:    u64
    prev:            Math.Vector2
    late path:       *const LinePath
    late pen:        *const Pen
    offsetPath:      f32
    segmentClip:     Math.Rectangle

    // Squared distance below which a contour point is not worth a segment of its own,
    // because the one before it already covers the same place on the device grid. Zero
    // walks every point.
    minStepSquared: f32

    // Squared distance below which the two segment ends a join would bridge are the same
    // corner to the device grid, so the join filling the sliver between them is not worth
    // its geometry.
    joinSkipSpanSquared: f32

    remainingPatternLen: f32
    patternTotalLen:     f32
    patternIndex:        s32
    patternSourceCount:  s32
    error:               f32
    divError:            f32
    late pattern:        [*] const f32
    patternCount:        s32
}

impl Context
{
    // Effective length of one pattern element in path units. Blank scaling participates in the
    // period and offset as well as in the segment walk, so every phase uses the same lengths.
    mtd patternLength(index: s32)->f32
    {
        let sourceIndex = index % .patternSourceCount
        var result      = Math.max(.pattern[sourceIndex], 0.01) * .pen.size
        if index & 1
        {
            result *= Math.max(.pen.dashBlankScale, 0)
        }

        return result
    }

    // The stroke's own half-width normal, recovered from the one a border pass widened.
    //
    // A cap is shaped from the stroke it terminates and is then pushed out, so it is measured
    // against the width the stroke has rather than the width this walk is laying down.
    mtd const capNormal()->Math.Vector2
    {
        if .outline <= 0 or .penSize2 <= 0
        {
            return .normal
        }

        return .normal * (.capSize2 / .penSize2)
    }
}

// A cap is one convex outline, and this is the room the widest of them needs. Holding a cap as
// its outline is what lets a border hand the same outline back expanded by the border width,
// instead of drawing the cap a second time at a larger scale.
const MaxCapRingPoints = 4

// How far a corner of an expanded outline may reach, as a multiple of the border width. An
// arrowhead is the sharpest corner a cap has, and this leaves its border a point rather than a
// facet cut across it; a limit still keeps a degenerate outline from shooting off the drawing.
const OutlineMiterLimit = 8.0

// Expands a convex outline outward by `outline`, in place.
//
// Every edge moves out along its own normal and the corners land where the two moved edges meet,
// which is what makes the result the outline's true offset: the border keeps the width it was
// asked for along every side, whatever the angle between them. Scaling the outline instead gives
// a border that thins wherever a side is oblique, which is what an arrowhead is made of.
private func expandConvexRing(points: [..] Math.Vector2, outline: f32)
{
    let count = points.count
    if count < 3 or count > MaxCapRingPoints
    {
        return
    }

    var center: Math.Vector2
    for pt in points
    {
        center += pt
    }

    center /= cast(f32, count)

    // Outward side of each edge, taken as the one facing away from the centre. A convex outline
    // lies on one side of every one of its edges, so this needs no winding order.
    var normals: [MaxCapRingPoints] Math.Vector2
    for i in count
    {
        let a = points[i]
        let b = points[(i + 1) % count]
        var n = (b - a).cross(1).normalizedOrZero()
        if n.dot(((a + b) * 0.5) - center) < 0
        {
            n.negate()
        }

        normals[i] = n
    }

    var moved: [MaxCapRingPoints] Math.Vector2
    for i in count
    {
        let n0 = normals[(i + count - 1) % count]
        let n1 = normals[i]

        // The point where the two moved edges cross, at `outline / cos(half angle)` along their
        // bisector. Two edges folded back on each other have no crossing; leave the corner on
        // one of them rather than sending it to infinity.
        let fold = 1 + n0.dot(n1)
        if fold < 0.0001
        {
            moved[i] = points[i] + n1 * outline
            continue
        }

        var m   = (n0 + n1) * (outline / fold)
        let len = m.length()
        if len > outline * OutlineMiterLimit
        {
            m *= (outline * OutlineMiterLimit) / len
        }

        moved[i] = points[i] + m
    }

    for i in count
    {
        points[i] = moved[i]
    }
}

impl Painter
{
    // All fragments enter the same nonzero fill with the same orientation. This
    // makes crossing stroke segments combine once even when their coverage overlaps.
    private mtd recordStrokeContour(points: [..] const Math.Vector2)
    {
        let origin = points[0]
        var signedArea: f32
        for index in 1 until points.count - 1
        {
            let a = points[index] - origin
            let b = points[index + 1] - origin
            signedArea += a.x * b.y - a.y * b.x
        }

        if signedArea == 0 or not Math.isFinite(signedArea)
        {
            return
        }

        if signedArea > 0
        {
            .scanPoints.add(points)
        }
        else
        {
            for index in reversed(points.count)
            {
                .scanPoints.add(points[index])
            }
        }

        .scanContourEnds.add(.scanPoints.count)
        var low  = .scanStrokeLow
        var high = .scanStrokeHigh
        for ref point in points
        {
            low.x  = Math.min(low.x, point.x)
            low.y  = Math.min(low.y, point.y)
            high.x = Math.max(high.x, point.x)
            high.y = Math.max(high.y, point.y)
        }

        .scanStrokeLow  = low
        .scanStrokeHigh = high
    }

    // Lays down one convex cap outline, expanded by the border width when this walk paints one.
    mtd fillCapRing(points: [..] Math.Vector2, outline: f32, pen: Pen)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        let count = points.count
        if count < 3
        {
            return
        }

        if .scanStroke
        {
            .recordStrokeContour(points)
            return
        }

        if outline > 0
        {
            expandConvexRing(points, outline)
        }

        let antialiased = .curState.paintParams & .Antialiased
        let v0 = points[0]
        for i in 1 until count - 1
        {
            let v1    = points[i]
            let v2    = points[i + 1]
            let prim1 = .pushTriangle(v0, v1, v2, pen.brush.color)
            if not antialiased
            {
                continue
            }

            // Only the edges of the outline itself carry a fringe; the fan's own spokes are
            // interior and a band on them would show as a seam through the cap.
            .addEdgeAA(prim1, v1, v2)
            if i == 1
            {
                .addEdgeAA(prim1, v0, v1)
            }

            if i == count - 2
            {
                .addEdgeAA(prim1, v2, v0)
            }
        }
    }

    mtd drawCapSquare(p, d: Math.Vector2, sens: f32, pen: Pen, outline: f32)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        let n    = Math.Vector2{d.y * sens, -d.x * sens}
        var ring = [p + d, p - d, p - d + n, p + d + n]
        .fillCapRing(ring, outline, pen)
    }

    mtd drawCapTriangle(p, d: Math.Vector2, sens: f32, pen: Pen, outline: f32)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        let n    = Math.Vector2{d.y * sens, -d.x * sens}
        var ring = [p + d, p - d, p + n]
        .fillCapRing(ring, outline, pen)
    }

    mtd drawCapSquareAnchor(p1, d1: Math.Vector2, sens: f32, pen: Pen, start: bool, outline: f32)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        let sx = start ? pen.capBegScaleX : pen.capEndScaleX
        let sy = start ? pen.capBegScaleY : pen.capEndScaleY

        let d = d1 * sx
        var n = Math.Vector2{d.y * sens, -d.x * sens}
        n.setLengthOrZero(d.length() * sy)
        let p = p1 - n * 0.5

        var ring = [p + d, p - d, p - d + n, p + d + n]
        .fillCapRing(ring, outline, pen)
    }

    mtd drawCapArrowAnchor2(p1, d1: Math.Vector2, sens: f32, pen: Pen, start: bool, outline: f32)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        let sx  = start ? pen.capBegScaleX : pen.capEndScaleX
        let sy  = start ? pen.capBegScaleY : pen.capEndScaleY
        let sx2 = sx * sy * 2

        let d  = d1 * sx
        let n  = Math.Vector2{d.y * sens * sy, -d.x * sens * sy}
        let n1 = n.normalized()
        let p  = p1 - n

        // Two halves meeting along the axis. Expanding each of them is exactly expanding their
        // union: growing a shape by a fixed width distributes over the pieces it is made of, and
        // the notch between the two halves closes by the same width from both sides.
        var left  = [p + d - n1 * sx2, p, p + n]
        var right = [p - d - n1 * sx2, p, p + n]
        .fillCapRing(left, outline, pen)
        .fillCapRing(right, outline, pen)
    }

    mtd drawCapArrowAnchor(p1, d1: Math.Vector2, sens: f32, pen: Pen, start: bool, outline: f32)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        let sx = start ? pen.capBegScaleX : pen.capEndScaleX
        let sy = start ? pen.capBegScaleY : pen.capEndScaleY

        let d = d1 * sx
        let n = Math.Vector2{d.y * sens * sy, -d.x * sens * sy}
        let p = p1 - n

        var ring = [p + d, p - d, p + n]
        .fillCapRing(ring, outline, pen)
    }

    mtd drawCapRoundAnchor(p, d: Math.Vector2, pen: Pen, start: bool, outline: f32)
    {
        let sx = start ? pen.capBegScaleX : pen.capEndScaleX

        let angle0 = Math.atan2(-d.y, -d.x)
        let angle1 = angle0 + Math.ConstF32.TwoPi
        let radius = sx * d.length() + outline
        .drawRound(p, radius, angle0, angle1, pen)
    }

    // A round end stays round at every width.
    //
    // Below a couple of pixels of radius this used to fall back to a triangle, which made `.Round`
    // and `.Triangle` the same end on any thin stroke — a dashed hairline in a PDF, a plan, a
    // schematic — and the choice between them do nothing. The arc is subdivided against the
    // flattening tolerance, so a small one costs the two triangles the fallback drew anyway.
    mtd drawCapRound(p, d: Math.Vector2, sens: f32, pen: Pen, outline: f32)
    {
        let angle0 = Math.atan2(-d.y, -d.x)
        let angle1 = angle0 + Math.ConstF32.Pi
        let radius = (d.length() + outline) * sens
        .drawRound(p, radius, angle0, angle1, pen)
    }

    mtd drawLineCap(capStyle: LineCapStyle, p, d: Math.Vector2, sens: f32, pen: Pen, start: bool, outline: f32)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        switch #complete capStyle
        {
        case .None:         return
        case .Triangle:     .drawCapTriangle(p, d, sens, pen, outline)
        case .Round:        .drawCapRound(p, d, sens, pen, outline)
        case .Square:       .drawCapSquare(p, d, sens, pen, outline)
        case .SquareAnchor: .drawCapSquareAnchor(p, d, sens, pen, start, outline)
        case .ArrowAnchor:  .drawCapArrowAnchor(p, d, sens, pen, start, outline)
        case .ArrowAnchor2: .drawCapArrowAnchor2(p, d, sens, pen, start, outline)
        case .RoundAnchor:  .drawCapRoundAnchor(p, d, pen, start, outline)
        }
    }

    // `d` is the half-width of the stroke itself, so a dash end keeps the cap it asked for and a
    // border pass offsets that cap instead of drawing a larger one.
    //
    // Every width draws its dash ends. Dropping them under three pixels of pen silently ignored
    // the style on exactly the strokes that are drawn thin — a dashed hairline of a PDF asks for
    // round dash ends and got flat ones — and made the choice do nothing.
    mtd drawDashCap(cxt: *Context, capStyle: DashCapStyle, p, d: Math.Vector2, sens: f32)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        switch #complete capStyle
        {
        case .None:     break
        case .Triangle: .drawCapTriangle(p, d, sens, deref cxt.pen, cxt.outline)
        case .Round:    .drawCapRound(p, d, sens, deref cxt.pen, cxt.outline)
        case .Square:   .drawCapSquare(p, d, sens, deref cxt.pen, cxt.outline)
        }
    }

    // Closes the border across an end the stroke stops flat at.
    //
    // The widened quad the border pass lays down covers the two sides of the stroke, but stops
    // where the stroke does, leaving that edge bare. This is the piece that squares it off, the
    // same width as the border everywhere else. `dir` points out of the stroke.
    mtd drawOutlineButt(cxt: *Context, p, dir: Math.Vector2)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        let n = cxt.normal
        let e = dir * cxt.outline

        let v0 = p - n
        let v1 = p + n
        let v2 = v1 + e
        let v3 = v0 + e

        let prim1 = .pushTriangle(v0, v1, v2, cxt.pen.brush.color)
        let prim2 = .pushTriangle(v0, v2, v3, cxt.pen.brush.color)
        if .curState.paintParams & .Antialiased
        {
            .addEdgeAA(prim1, v1, v2)
            .addEdgeAA(prim2, v2, v3)
            .addEdgeAA(prim2, v3, v0)
        }
    }

    // Reports whether the border has to close the start of the run being laid down.
    //
    // A cap already covers the end it sits on, so only an end left flat needs the extra piece:
    // the beginning of the path when it carries no cap, and the beginning of every later dash
    // when the pattern asks for none.
    private func outlineOpensRun(cxt: *Context)->bool
    {
        if cxt.pen.dashStyle == .None
        {
            return not cxt.path.isClosed and cxt.pen.begCapStyle == .None
        }

        if cxt.firstLine and not cxt.path.isClosed
        {
            return cxt.pen.begCapStyle == .None
        }

        return cxt.pen.dashBegCapStyle == .None
    }

    mtd drawJoinBevel(p, d1, d2: Math.Vector2, pen: Pen)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        var v0 = p

        var v1, v2: Math.Vector2
        if d1.x * d2.y - d1.y * d2.x < 0
        {
            v0 += d1 * 0.25
            v0 += d2 * 0.25
            v1 = Math.Vector2{p.x - d1.x, p.y - d1.y}
            v2 = Math.Vector2{p.x - d2.x, p.y - d2.y}
        }
        else
        {
            v0 -= d1 * 0.25
            v0 -= d2 * 0.25
            v1 = Math.Vector2{p.x + d1.x, p.y + d1.y}
            v2 = Math.Vector2{p.x + d2.x, p.y + d2.y}
        }

        if .scanStroke
        {
            .recordStrokeContour([v0, v1, v2])
            return
        }

        let prim1 = .pushTriangle(v0, v1, v2, pen.brush.color)
        if .curState.paintParams & .Antialiased
        {
            .addEdgeAA(prim1, v1, v2)
        }
    }

    mtd drawRound(center: Math.Vector2, radius: f32, angle0, angle1: f32, pen: Pen)
    {
        var startPos, endPos: Math.Vector2
        startPos.x = center.x + (Math.cos(angle0) * radius)
        startPos.y = center.y + (Math.sin(angle0) * radius)
        endPos.x   = center.x + (Math.cos(angle1) * radius)
        endPos.y   = center.y + (Math.sin(angle1) * radius)

        // Cap and join arcs follow the flattening scale like every other curve, so a zoomed
        // stroke keeps round ends round.
        let minDist = LinePath.getFlattenDistance(.curState.paintQuality) / .curFlattenScale

        // We divide a segment by half until the computed point on the curve is
        // close to the corresponding segment
        .sharedRoundTmp.clear()
        .sharedRoundTmp.add({factor: angle0, pos: startPos})
        .sharedRoundTmp.add({factor: angle1, pos: endPos})

        var point: Math.Vector2
        var i = 0_u64
        while i < .sharedRoundTmp.count - 1
        {
            let angle = (.sharedRoundTmp[i].factor + .sharedRoundTmp[i + 1].factor) * 0.5
            point.x = center.x + (Math.cos(angle) * radius)
            point.y = center.y + (Math.sin(angle) * radius)
            let dist = Math.Geometry.distanceFromPointToLine(point, .sharedRoundTmp[i].pos, .sharedRoundTmp[i + 1].pos)
            if dist < minDist
            {
                i += 1
                continue
            }

            .sharedRoundTmp.insertAt(cast(u64, i) + 1, {factor: angle, pos: point})
        }

        if .scanStroke
        {
            .scanStrokeArc.clear()
            .scanStrokeArc.add(center)
            for sample in .sharedRoundTmp
            {
                .scanStrokeArc.add(sample.pos)
            }

            .recordStrokeContour(.scanStrokeArc.toSlice())
            return
        }

        // Every triangle of the fan meets the others on the centre, and a pixel sitting exactly
        // on that shared point can fall outside all of them: a round line end over a contrasting
        // ground showed a single hole in its middle. Pull each apex back along its own sector so
        // consecutive triangles overlap there instead of meeting on a point. What that adds is a
        // half-pixel disc around the centre, which is inside the stroke this arc turns around.
        let span     = Math.abs(radius) * 2
        let apexPull = span > 0 ? Math.min(.aaHalfPathSpace() / span, 0.25_f32) : 0

        var v1 = startPos
        for i in 1 until .sharedRoundTmp.count
        {
            let v2    = .sharedRoundTmp[i].pos
            let apex  = center - ((v1 - center) + (v2 - center)) * apexPull
            let prim1 = .pushTriangle(apex, v1, v2, pen.brush.color)
            if .curState.paintParams & .Antialiased
            {
                .addEdgeAA(prim1, v1, v2)
            }

            v1 = v2
        }
    }

    mtd drawJoinRound(p, d1, d2: Math.Vector2, pen: Pen)
    {
        var angle0, angle1: f32
        if d1.x * d2.y - d1.y * d2.x < 0
        {
            angle0 = Math.atan2(-d1.y, -d1.x)
            angle1 = Math.atan2(-d2.y, -d2.x)
        }
        else
        {
            angle0 = Math.atan2(d1.y, d1.x)
            angle1 = Math.atan2(d2.y, d2.x)
        }

        if Math.isEqualEpsilon(angle0, angle1)
        {
            return
        }

        let radius = d1.length()

        if angle1 > angle0 + Math.ConstF32.Pi
        {
            angle1 -= Math.ConstF32.TwoPi
        }
        else if angle1 < angle0 - Math.ConstF32.Pi
        {
            angle1 += Math.ConstF32.TwoPi
        }

        .drawRound(p, radius, angle0, angle1, pen)
    }

    mtd drawJoinMiter(p, d1, d2: Math.Vector2, justMiter: bool, pen: Pen)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        var a = Math.Vector2{d1.x + d2.x, d1.y + d2.y}
        let w = d1.length()
        let l = a.length()
        if Math.isZeroEpsilon(l)
        {
            return
        }

        var m2 = (2 * w) / l
        if m2 > pen.joinMiterLimit
        {
            if justMiter
            {
                m2 = pen.joinMiterLimit
            }
            else
            {
                return .drawJoinBevel(p, d1, d2, pen)
            }
        }

        a.x = a.x / l * m2 * w
        a.y = a.y / l * m2 * w

        var v0 = p

        var v1, v2, v3: Math.Vector2
        if d1.x * d2.y - d1.y * d2.x < 0
        {
            v0 += d1 * 0.25
            v0 += d2 * 0.25
            v1 = Math.Vector2{p.x - d1.x, p.y - d1.y}
            v2 = Math.Vector2{p.x - a.x, p.y - a.y}
            v3 = Math.Vector2{p.x - d2.x, p.y - d2.y}
        }
        else
        {
            v0 -= d1 * 0.25
            v0 -= d2 * 0.25
            v1 = Math.Vector2{p.x + d1.x, p.y + d1.y}
            v2 = Math.Vector2{p.x + a.x, p.y + a.y}
            v3 = Math.Vector2{p.x + d2.x, p.y + d2.y}
        }

        if .scanStroke
        {
            .recordStrokeContour([v0, v1, v2, v3])
            return
        }

        let prim1 = .pushTriangle(v0, v1, v3, pen.brush.color)
        discard .pushTriangle(v1, v3, v2, pen.brush.color)
        if .curState.paintParams & .Antialiased
        {
            .addEdgeAA(prim1, v3, v2)
            .addEdgeAA(prim1, v1, v2)
        }
    }

    mtd drawJoin(cxt: *Context, p, d1, d2: Math.Vector2)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        // `d1` and `d2` are the two corners the turn leaves apart, relative to the vertex, so
        // their distance bounds the sector this join fills. A minified pass sets a span below
        // which that sector cannot reach a pixel; see 'setMinifiedStrokeLimits'.
        if (d1 - d2).lengthSquared() < cxt.joinSkipSpanSquared
        {
            return
        }

        switch #complete cxt.pen.joinStyle
        {
        case .None:       break
        case .Bevel:      .drawJoinBevel(p, d1, d2, deref cxt.pen)
        case .Round:      .drawJoinRound(p, d1, d2, deref cxt.pen)
        case .Miter:      .drawJoinMiter(p, d1, d2, true, deref cxt.pen)
        case .MiterBevel: .drawJoinMiter(p, d1, d2, false, deref cxt.pen)
        }
    }

    // A short monotone dash can share one outline across its joins. Limit the inner
    // intersections to their two neighboring segments before replacing their quads.
    private func roundDashSteps(radius, tolerance: f32)->u64
    {
        if radius < tolerance
        {
            return 1
        }

        if radius * 0.2928932188134524 < tolerance
        {
            return 2
        }

        if radius * 0.0761204674887133 < tolerance
        {
            return 4
        }

        return 0
    }

    private mtd tryRecordDashOutline(cxt: *Context, pieces: [..] const ScanDashPiece, endCap: DashCapStyle)->bool
    {
        if pieces.count < 2 or pieces.count > 4
        {
            return false
        }

        let first         = pieces[0]
        let last          = pieces[pieces.count - 1]
        let chord         = last.last - first.first
        let reach         = chord.length()
        let radiusSquared = cxt.penSize2 * cxt.penSize2
        if reach <= 0.01 or radiusSquared <= 0.000001 or not Math.isFinite(reach)
        {
            return false
        }

        let tolerance  = LinePath.getFlattenDistance(.curState.paintQuality) / .curFlattenScale
        let radius     = cxt.penSize2
        let startRound = cxt.firstDashCap == .Round ? roundDashSteps(radius, tolerance) : 1_u64
        let endRound   = endCap == .Round ? roundDashSteps(radius, tolerance) : 1_u64
        if not startRound or not endRound
        {
            return false
        }

        var rails:  [2][16] Math.Vector2
        var counts: [2] u64 = [1_u64, 1]
        let start = cxt.firstDashCap == .Square ? Math.Vector2{first.normal.y, -first.normal.x} : Math.Vector2.Zero
        rails[0][0] = first.first + first.normal + start
        rails[1][0] = first.first - first.normal + start

        var span = (first.last - first.first).length()
        if span <= 0.01 or (first.last - first.first).dot(chord) <= 0.8 * span * reach
        {
            return false
        }

        for index in 1 until pieces.count
        {
            let before = pieces[index - 1]
            let after  = pieces[index]
            let delta  = after.last - after.first
            let next   = delta.length()
            if before.last != after.first or next <= 0.01 or delta.dot(chord) <= 0.8 * next * reach
            {
                return false
            }

            let normal = before.normal
            let future = after.normal
            let turn   = normal.cross(future)
            let fold   = 1.0 + normal.dot(future) / radiusSquared
            if fold <= 1.5 or Math.abs(turn) * 2 >= Math.min(span, next) * cxt.penSize2 * fold
            {
                return false
            }

            let center = after.first
            if normal == future
            {
                rails[0][counts[0]] = center + normal
                rails[1][counts[1]] = center - normal
                counts[0]           += 1
                counts[1]           += 1
                span                = next
                continue
            }

            let outer = turn < 0 ? 1_u64 : 0_u64
            let inner = outer ^ 1
            let sign  = turn < 0 ? -1.0_f32 : 1.0_f32
            let a     = normal * sign
            let b     = future * sign
            rails[inner][counts[inner]] = center - (a + b) / fold
            counts[inner]               += 1
            rails[outer][counts[outer]] = center + a
            counts[outer]               += 1
            if cxt.pen.joinStyle == .MiterBevel
            {
                let sum    = a + b
                let width  = a.length()
                let length = sum.length()
                let miter  = (2 * width) / length
                if miter <= cxt.pen.joinMiterLimit
                {
                    let point = Math.Vector2{sum.x / length * miter * width, sum.y / length * miter * width}
                    rails[outer][counts[outer]] = center + point
                    counts[outer] += 1
                }
            }

            if cxt.pen.joinStyle == .Round
            {
                let middle   = (a + b) * 0.5
                let measured = middle.length()
                if radius - measured >= tolerance
                {
                    let quarter = Math.sqrt((1.0 + measured / radius) * 0.5)
                    if radius * (1.0 - quarter) >= tolerance
                    {
                        return false
                    }

                    rails[outer][counts[outer]] = center + middle * (radius / measured)
                    counts[outer] += 1
                }
            }

            rails[outer][counts[outer]] = center + b
            counts[outer] += 1
            span = next
        }

        let shift = endCap == .Square ? Math.Vector2{-last.normal.y, last.normal.x} : Math.Vector2.Zero
        rails[0][counts[0]] = last.last + last.normal + shift
        rails[1][counts[1]] = last.last - last.normal + shift
        counts[0]           += 1
        counts[1]           += 1
        let count = counts[0] + counts[1] + startRound + endRound - 2
        if count > 16
        {
            return false
        }

        var ring:    [16] Math.Vector2
        var written: u64
        for i in counts[0]
        {
            ring[written] = rails[0][i]
            written       += 1
        }

        let endOutward = Math.Vector2{-last.normal.y, last.normal.x}
        for i in 1 until endRound
        {
            let unit = RoundDashArc[i * (4 / endRound)]
            ring[written] = last.last + last.normal * unit.x + endOutward * unit.y
            written       += 1
        }

        for i in reversed(counts[1])
        {
            ring[written] = rails[1][i]
            written       += 1
        }

        let startOutward = Math.Vector2{first.normal.y, -first.normal.x}
        for i in 1 until startRound
        {
            let unit = RoundDashArc[i * (4 / startRound)]
            ring[written] = first.first - first.normal * unit.x + startOutward * unit.y
            written       += 1
        }

        // The interval collector can consume this contour without switching the fill path.
        var lowest, highest: u64
        for i in 1 until count
        {
            if ring[i].y < ring[lowest].y
            {
                lowest = i
            }

            if ring[i].y > ring[highest].y
            {
                highest = i
            }
        }

        var current = lowest
        var rising  = true
        for _ in count
        {
            let next = current + 1 == count ? 0_u64 : current + 1
            if current == highest
            {
                rising = false
            }

            if rising ? ring[next].y < ring[current].y : ring[next].y > ring[current].y
            {
                return false
            }

            current = next
        }

        .recordStrokeContour(ring[until count])
        return true
    }

    private mtd flushDashPieces(cxt: *Context, endCap: DashCapStyle, merge = true)
    {
        let parts = cxt.dashPieces.toSlice()
        if not parts.count
        {
            return
        }

        defer cxt.dashPieces.clear()
        if merge and .tryRecordDashOutline(cxt, parts, endCap)
        {
            return
        }

        let first = parts[0]
        .drawDashCap(cxt, cxt.firstDashCap, first.first, first.normal, 1.0)
        for part, index in parts
        {
            if index
            {
                .drawJoin(cxt, part.first, parts[index - 1].normal, part.normal)
            }

            let a = part.first
            let b = part.last
            let n = part.normal
            .recordStrokeContour([a - n, b - n, b + n, a + n])
        }

        let last = parts[parts.count - 1]
        .drawDashCap(cxt, endCap, last.last, last.normal, -1.0)
    }

    mtd drawDashEndCap(cxt: *Context, posCap, normalCap: Math.Vector2)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        if cxt.collectDash and cxt.dashPieces.count
        {
            let cap = cxt.beginLine or cxt.lastLineInvalid ? DashCapStyle.None : cxt.pen.dashEndCapStyle
            .flushDashPieces(cxt, cap)
            return
        }

        if cxt.dashEndRecorded
        {
            cxt.dashEndRecorded = false
            return
        }

        if cxt.beginLine or cxt.lastLineInvalid
        {
            return
        }

        // Cap is defined
        if cxt.pen.dashEndCapStyle != DashCapStyle.None
        {
            .drawDashCap(cxt, cxt.pen.dashEndCapStyle, posCap, normalCap, -1.0)
            return
        }

        // The dash stops flat here, so a border pass closes itself across that end.
        if cxt.outline > 0
        {
            .drawOutlineButt(cxt, posCap, cxt.dir)
            return
        }

        // AA end edge if no cap. Copy the positions out first: addEdgeAA appends
        // fringe geometry, which may reallocate the vertex buffer, and invalidate
        // any pointer into it.
        if not .scanStroke and .curState.paintParams & .Antialiased
        {
            let prim2p = .vertexBuffer.storage() + cxt.prim2
            let p      = prim2p.pos
            let q      = (prim2p + 2).pos
            .addEdgeAA(cxt.prim1, p, q)
        }
    }

    func drawMoveCursor(cxt: *Context, pos: Math.Vector2)
    {
        if cxt.fixedOpenDashes
        {
            cxt.prev      = pos
            cxt.beginLine = true
            return
        }

        if pos.distanceTo(cxt.path.endPoint) < 1
        {
            cxt.prev = cxt.path.endPoint
            if cxt.path.isClosed
            {
                cxt.beginLine = true
            }
        }
        else
        {
            cxt.prev      = pos
            cxt.beginLine = true
        }
    }

    // A round stroke contained in one segment is a convex capsule.
    private mtd recordRoundStroke(first, last, normal: Math.Vector2, minSegments = 1_u64)->bool
    {
        const Error = [1.0, 0.2928932188134524, 0.0761204674887133]
        let radius    = cast(f64, normal.length())
        let tolerance = cast(f64, LinePath.getFlattenDistance(.curState.paintQuality) / .curFlattenScale)
        for error, depth in Error
        {
            let steps = 1_u64 << depth
            if steps >= minSegments and radius * error < tolerance
            {
                let outward = Math.Vector2{normal.y, -normal.x}
                let stride  = 4 / steps
                var contour: [10] Math.Vector2
                for i in steps + 1
                {
                    let unit   = RoundDashArc[i * stride]
                    let offset = -normal * unit.x + outward * unit.y
                    contour[i] = first + offset
                    contour[i + steps + 1] = last - offset
                }

                .recordStrokeContour(contour[until (steps + 1) * 2])
                return true
            }
        }

        return false
    }

    mtd drawLineInternal(cxt: *Context, pos: Math.Vector2, finishDash = false)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        // Compute line (half width on each side)
        let newPos = pos
        var n      = newPos - cxt.prev

        // If previous and next point are too close, we will take
        // the last normal
        if not n.isZeroEpsilon()
        {
            n          = strokeUnitVector(n)
            cxt.dir    = n
            cxt.normal = n.cross(1)
            cxt.normal *= cxt.penSize2
        }

        // If this is still invalid, there's nothing we can:
        cxt.lastLineInvalid = cxt.normal.isZeroEpsilon()
        if cxt.lastLineInvalid
        {
            return
        }

        if cxt.segmentClip.width > 0
        {
            let clip = cxt.segmentClip
            cxt.lastLineOmitted = (cxt.prev.x < clip.x and newPos.x < clip.x) or
                                  (cxt.prev.y < clip.y and newPos.y < clip.y) or
                                  (cxt.prev.x > clip.right() and newPos.x > clip.right()) or
                                  (cxt.prev.y > clip.bottom() and newPos.y > clip.bottom())
            if cxt.lastLineOmitted
            {
                // Keep the direction and endpoint for the join of the next visible segment.
                if cxt.firstLine
                {
                    cxt.normalFirst = cxt.normal
                }

                cxt.normalPrev = cxt.normal
                cxt.prev       = newPos
                cxt.beginLine, cxt.firstLine = false
                return
            }
        }

        // Long dashes keep the original geometry. A flushed prefix leaves its end
        // open so this segment can join it in the ordinary stroke walk.
        if cxt.collectDash and cxt.dashPieces.count == 4
        {
            .flushDashPieces(cxt, .None, merge: false)
        }

        if cxt.collectDash and
           (not finishDash or not cxt.beginLine) and
           (cxt.beginLine or cxt.dashPieces.count)
        {
            if cxt.beginLine
            {
                cxt.firstDashCap = cxt.pen.dashBegCapStyle
            }

            cxt.dashPieces.add({cxt.prev, newPos, cxt.normal})
            cxt.dashEndRecorded = false
            if cxt.firstLine
            {
                cxt.normalFirst = cxt.normal
            }

            cxt.normalPrev = cxt.normal
            cxt.prev       = newPos
            cxt.beginLine, cxt.firstLine = false
            return
        }

        // One outline covers the body and caps of a complete dash within this segment.
        let fullDash   = .scanStroke and finishDash and cxt.beginLine and (not cxt.firstLine or cxt.fixedOpenDashes)
        let squareDash = fullDash and cxt.pen.dashBegCapStyle == .Square and cxt.pen.dashEndCapStyle == .Square
        let roundDash  = fullDash and
                         cxt.pen.dashBegCapStyle == .Round and
                         cxt.pen.dashEndCapStyle == .Round and
                         .recordRoundStroke(cxt.prev, newPos, cxt.normal)
        cxt.dashEndRecorded = false

        // First line cap
        var flatBegin = not cxt.path.isClosed or cxt.pen.dashStyle != .None
        if not squareDash and
           not roundDash and
           cxt.pen.dashStyle != .None and
           (not cxt.firstLine or cxt.path.isClosed or cxt.fixedOpenDashes) and
           cxt.beginLine and
           cxt.pen.dashBegCapStyle != .None
        {
            flatBegin = false
            .drawDashCap(cxt, cxt.pen.dashBegCapStyle, cxt.prev, cxt.capNormal(), 1.0)
        }
        // The run starts flat here, so a border pass closes itself across that end.
        else if cxt.outline > 0 and cxt.beginLine and outlineOpensRun(cxt)
        {
            .drawOutlineButt(cxt, cxt.prev, -n)
        }

        // Joints
        if not cxt.beginLine
        {
            .drawJoin(cxt, cxt.prev, cxt.normalPrev, cxt.normal)
        }

        // Draw quad
        let v0 = cxt.prev - cxt.normal
        let v1 = newPos - cxt.normal
        let v3 = cxt.prev + cxt.normal
        let v2 = newPos + cxt.normal

        let antialiased = .curState.paintParams & .Antialiased
        if squareDash
        {
            let start = Math.Vector2{cxt.normal.y, -cxt.normal.x}
            .recordStrokeContour([v0 + start, v1 - start, v2 - start, v3 + start])
            cxt.dashEndRecorded = true
        }
        else if roundDash
        {
            cxt.dashEndRecorded = true
        }
        else if .scanStroke
        {
            .recordStrokeContour([v0, v1, v2, v3])
        }
        else if antialiased and .curState.paintParams & .DistanceStrokes
        {
            // One quad reaching past the contour by the antialiasing margin, carrying the signed
            // distance to the centre line. Two triangles replace the quad and the two bands.
            var unit = cxt.normal
            unit.normalizeOrZero()
            let margin = .aaHalfPathSpace(unit)
            let extent = cxt.normal + unit * margin

            // The contour sits at the half width, expressed against the span the quad covers.
            let halfWidth = Math.max(cxt.penSize2, 0.000001_f32)
            let edge      = 0.5 * (halfWidth + margin) / halfWidth

            cxt.prim1 = .pushStrokeSegment(cxt.prev, newPos, extent, edge, cxt.pen.brush.color.argb)
            cxt.prim2 = cxt.prim1 + 3
        }
        else
        {
            cxt.prim1 = .pushTriangle(v0, v1, v3, cxt.pen.brush.color)
            cxt.prim2 = .pushTriangle(v1, v3, v2, cxt.pen.brush.color)

            // Generate AA edges.
            //
            // One band per silhouette edge, not one per triangle sharing it: the two triangles of
            // a quad are on the same side of each of its edges, so a second call for the same edge
            // resolves to the same outward direction and emits the same six vertices. A stroked
            // document is mostly this geometry, and the copy cost every one of them.
            if antialiased
            {
                // The quad puts the pen normal on one side of each long edge, so which way each
                // band extrudes is known here and neither has to be derived from the quad's
                // centroid: the near edge always extrudes away from it and the far edge toward it.
                let color = cxt.pen.brush.color.argb
                .addEdgeAAFlipped(v0, v1, true, color)
                .addEdgeAAFlipped(v3, v2, false, color)
            }
        }

        // If we are starting a line, and the line does not have a cap before, then
        // we must AA the corresponding edge. The measured quad carries no distance along the
        // segment, so its butt end needs the band just as the banded one does.
        if not .scanStroke and
           antialiased and
           flatBegin and
           cxt.beginLine and
           (not cxt.firstLine or cxt.pen.begCapStyle == .None or cxt.path.isClosed)
        {
            .addEdgeAA(cxt.prim1, v0, v3)
        }

        // To draw end joint
        if cxt.firstLine
        {
            cxt.normalFirst = cxt.normal
        }

        cxt.normalPrev = cxt.normal
        cxt.prev       = newPos
        cxt.beginLine, cxt.firstLine = false
    }

    func preparePattern(cxt: *Context)
    {
        cxt.patternSourceCount = 0
        switch #complete cxt.pen.dashStyle
        {
        case .None:
            return

        case .Pattern:
            cxt.pattern      = cast([*] const f32, cxt.pen.pattern.storage())
            cxt.patternCount = cast(s32, cxt.pen.pattern.count)
            if cxt.patternCount != 0
            {
                cxt.patternSourceCount = cxt.patternCount
                if cxt.patternCount & 1
                {
                    cxt.patternCount *= 2
                }

                break
            }

            const P = [1.0, 1.0]
            cxt.pattern      = P.buffer
            cxt.patternCount = 2

        case .Dot:
            const P = [1.0, 1.0]
            cxt.pattern      = P.buffer
            cxt.patternCount = 2

        case .Dash:
            const P = [2.0, 1.0]
            cxt.pattern      = P.buffer
            cxt.patternCount = 2

        case .DashDot:
            const P = [2.0, 1.0, 1.0, 1.0]
            cxt.pattern      = P.buffer
            cxt.patternCount = 4
        }

        if cxt.patternSourceCount == 0
        {
            cxt.patternSourceCount = cxt.patternCount
        }

        cxt.patternTotalLen = 0
        for i in cxt.patternCount
        {
            cxt.patternTotalLen += cxt.patternLength(i)
        }

        cxt.error, cxt.divError = 0
        if cxt.pen.dashFitPerimeter
        {
            let repeatCount = cast(s32, cxt.path.polygon.perimeter / cxt.patternTotalLen)
            cxt.error = cxt.path.polygon.perimeter - repeatCount * cxt.patternTotalLen

            // Distribute the remainder across the gaps of the fitted pattern.
            let numBlanks = repeatCount * cxt.patternCount / 2
            cxt.divError = numBlanks ? cxt.error / numBlanks : 0
        }

        // First pattern. We start at half the size of the first pattern, in order to not
        // finish on a blank, but with half the size of the first pattern also.
        cxt.patternIndex        = 0
        cxt.remainingPatternLen = cxt.patternLength(cxt.patternIndex)
        if not cxt.path.isClosed and (cxt.pen.dashStyle != .Pattern or cxt.pen.dashStartHalf)
        {
            cxt.remainingPatternLen *= 0.5
        }

        if cxt.pen.dashOffset
        {
            var phase = cxt.pen.dashOffset
            if phase < 0
            {
                phase = cxt.patternTotalLen - (Math.abs(phase) - Math.floor(Math.abs(phase) / cxt.patternTotalLen) * cxt.patternTotalLen)
            }
            else
            {
                phase -= Math.floor(phase / cxt.patternTotalLen) * cxt.patternTotalLen
            }

            if phase >= cxt.patternTotalLen
            {
                phase = 0
            }

            while phase >= cxt.remainingPatternLen
            {
                phase -= cxt.remainingPatternLen
                cxt.patternIndex        = (cxt.patternIndex + 1) % cxt.patternCount
                cxt.remainingPatternLen = cxt.patternLength(cxt.patternIndex)
            }

            cxt.remainingPatternLen -= phase
        }
    }

    mtd drawLine(cxt: *Context, pos: Math.Vector2)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        // solid
        if cxt.pen.dashStyle == .None
        {
            .drawLineInternal(cxt, pos)
            return
        }

        var v = pos - cxt.prev
        var remainingSegLen = v.length()
        v.normalizeOrZero()

        // True when we are "drawing" blanks
        var blankPatternIdx = cxt.patternIndex & 1 ? true : false

        for
        {
            var lengthInPattern = cxt.remainingPatternLen

            // If we are drawing a blank, take care of error adjustement
            var addBlank = 0_f32
            if cxt.divError > 0 and blankPatternIdx
            {
                addBlank        = Math.min(cxt.error, cxt.divError)
                lengthInPattern += addBlank
            }

            // The current remaining length in the current segment is greater
            // than what's left in the current pattern. We draw to cover the
            // current pattern, and change the pattern to be the next
            if remainingSegLen > lengthInPattern
            {
                let nextp = cxt.prev + (v * lengthInPattern)
                if blankPatternIdx
                {
                    .drawDashEndCap(cxt, cxt.prev, cxt.normal)
                    drawMoveCursor(cxt, nextp)
                    cxt.error -= addBlank
                }
                else
                {
                    .drawLineInternal(cxt, nextp, finishDash: true)
                }

                // Start a new fresh pattern index
                remainingSegLen         -= lengthInPattern
                cxt.patternIndex        = (cxt.patternIndex + 1) % cxt.patternCount
                blankPatternIdx         = blankPatternIdx ? false : true
                cxt.remainingPatternLen = cxt.patternLength(cxt.patternIndex)
                continue
            }

            // Here the segment does not have enough remaining length to cover the current
            // pattern. So draw what remains, and exit. The next line will try to cover the rest.
            cxt.remainingPatternLen -= remainingSegLen
            if blankPatternIdx
            {
                .drawDashEndCap(cxt, cxt.prev, cxt.normal)
                drawMoveCursor(cxt, pos)
            }
            else
            {
                .drawLineInternal(cxt, pos)
            }

            break
        }
    }

    // Optimized version that returns both distance and point information
    struct AnchorSkipInfo
    {
        distance:      f32
        adjustedPoint: Math.Vector2
        pointIndex:    u64
        hasAdjustment: bool
    }

    // Enhanced function that calculates skip distance AND finds the corresponding point
    func getAnchorSkipInfo(cxt: *Context, capStyle: LineCapStyle, start: bool)->AnchorSkipInfo
    {
        var info: AnchorSkipInfo
        info.hasAdjustment = false

        // Calculate skip distance
        switch capStyle
        {
        case .ArrowAnchor:
            let scale = start ? cxt.pen.capBegScaleX : cxt.pen.capEndScaleX
            info.distance = cxt.pen.size * 0.5 * scale

        case .ArrowAnchor2:
            let scale = start ? cxt.pen.capBegScaleX : cxt.pen.capEndScaleX
            info.distance = cxt.pen.size * 0.7 * scale

        case .SquareAnchor:
            let scale = start ? cxt.pen.capBegScaleX : cxt.pen.capEndScaleX
            info.distance = cxt.pen.size * 0.5 * scale
            info.distance -= 1

        case .RoundAnchor:
            let scale = start ? cxt.pen.capBegScaleX : cxt.pen.capEndScaleX
            info.distance = cxt.pen.size * 0.5 * scale
            info.distance -= Math.max(1, info.distance * 0.2)

        default:
            info.distance = 0
            return info
        }

        // If no skip distance needed, return early
        if info.distance <= 0
        {
            return info
        }

        let pointCount = cxt.path.polygon.points.count
        if pointCount < 2
        {
            return info
        }

        var accumulatedDistance = 0_f32

        if start
        {
            let startPoint = cxt.path.polygon.offsetPointAt(0, cxt.offsetPath)
            var lastPoint  = startPoint

            for i in 1 until pointCount
            {
                let currentPoint = cxt.path.polygon.offsetPointAt(i, cxt.offsetPath)
                let segmentVec   = currentPoint - lastPoint
                let segmentLen   = segmentVec.length()

                if segmentLen > 0.01
                {
                    if accumulatedDistance + segmentLen >= info.distance
                    {
                        // Found the target segment - calculate adjusted point
                        let remainingDist = info.distance - accumulatedDistance
                        let ratio         = remainingDist / segmentLen
                        info.adjustedPoint.x = lastPoint.x + segmentVec.x * ratio
                        info.adjustedPoint.y = lastPoint.y + segmentVec.y * ratio
                        info.pointIndex      = i
                        info.hasAdjustment   = true
                        return info
                    }

                    accumulatedDistance += segmentLen
                    lastPoint = currentPoint
                }
            }
        }
        else
        {
            let endPoint  = cxt.path.polygon.offsetPointAt(pointCount - 1, cxt.offsetPath)
            var lastPoint = endPoint

            for i in rangeTo(0_u64, pointCount - 2).reversed()
            {
                let currentPoint = cxt.path.polygon.offsetPointAt(i, cxt.offsetPath)
                let segmentVec   = lastPoint - currentPoint
                let segmentLen   = segmentVec.length()

                if segmentLen > 0.01
                {
                    if accumulatedDistance + segmentLen >= info.distance
                    {
                        // Found the target segment - calculate adjusted point
                        let remainingDist = info.distance - accumulatedDistance
                        let ratio         = remainingDist / segmentLen
                        info.adjustedPoint = lastPoint - segmentVec * ratio
                        info.pointIndex    = i
                        info.hasAdjustment = true
                        return info
                    }

                    accumulatedDistance += segmentLen
                    lastPoint = currentPoint
                }
            }
        }

        return info
    }

    // Simplified drawPath method using the optimized approach
    mtd drawPath(cxt: *Context)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        if cxt.path.polygon.points.isEmpty()
        {
            return
        }

        cxt.penSize         = cxt.pen.size
        cxt.offsetPath      = cxt.pen.plotOffset
        cxt.capSize2        = cxt.penSize * 0.5
        cxt.penSize2        = cxt.capSize2 + cxt.outline
        cxt.beginLine       = true
        cxt.firstLine       = true
        cxt.fixedOpenDashes = cxt.pen.dashStyle != .None and not cxt.pen.dashFitPerimeter and not cxt.path.isClosed

        // Get skip information for both caps in one pass
        let beginSkipInfo = getAnchorSkipInfo(cxt, cxt.pen.begCapStyle, true)
        let endSkipInfo   = getAnchorSkipInfo(cxt, cxt.pen.endCapStyle, false)

        var actualStartPoint = cxt.path.polygon.offsetPointAt(0, cxt.offsetPath)
        var actualEndPoint   = cxt.path.polygon.offsetPointAt(cxt.path.polygon.points.count - 1, cxt.offsetPath)
        var startPointIndex  = 0_u64
        var endPointIndex    = cxt.path.polygon.points.count - 1

        // Apply adjustments if needed
        if not cxt.path.isClosed and beginSkipInfo.hasAdjustment
        {
            actualStartPoint = beginSkipInfo.adjustedPoint
            startPointIndex  = beginSkipInfo.pointIndex
        }

        if not cxt.path.isClosed and endSkipInfo.hasAdjustment
        {
            actualEndPoint = endSkipInfo.adjustedPoint
            endPointIndex  = endSkipInfo.pointIndex
        }

        // Set starting position
        cxt.prev = actualStartPoint

        // Draw line caps first (if not closed)
        if not cxt.path.isClosed and not cxt.fixedOpenDashes
        {
            // Draw begin cap
            if cxt.pen.begCapStyle != .None
            {
                let v1 = cxt.path.polygon.offsetPointAt(0, cxt.offsetPath)
                let v2 = beginSkipInfo.hasAdjustment ? actualStartPoint : cxt.path.polygon.offsetPointAt(1, cxt.offsetPath)
                var n  = v2 - v1
                n.normalizeOrZero()
                var c = n.cross(1)
                c *= cxt.capSize2
                .drawLineCap(cxt.pen.begCapStyle, v1, c, 1.0, deref cxt.pen, true, cxt.outline)
            }

            // Draw end cap
            if cxt.pen.endCapStyle != .None
            {
                let v1 = cxt.path.polygon.offsetPointAt(cxt.path.polygon.points.count - 1, cxt.offsetPath)
                let v2 = endSkipInfo.hasAdjustment ? actualEndPoint : cxt.path.polygon.offsetPointAt(cxt.path.polygon.points.count - 2, cxt.offsetPath)
                var n  = v1 - v2
                n.normalizeOrZero()
                var c = n.cross(1)
                c *= cxt.capSize2
                .drawLineCap(cxt.pen.endCapStyle, v1, c, -1.0, deref cxt.pen, false, cxt.outline)
            }
        }

        // Draw the line segments with proper start/end adjustment
        if cxt.path.polygon.points.count > 1
        {
            // Draw intermediate segments
            if startPointIndex < endPointIndex
            {
                // Draw from adjusted start to the appropriate next point
                if startPointIndex < cxt.path.polygon.points.count
                {
                    let nextPoint = cxt.path.polygon.offsetPointAt(startPointIndex, cxt.offsetPath)
                    let startTo   = actualStartPoint - nextPoint
                    if startTo.length() > 0.01
                    {
                        .drawLine(cxt, nextPoint)
                    }
                }

                for i in (startPointIndex + 1) to endPointIndex
                {
                    if i < cxt.path.polygon.points.count
                    {
                        let p = cxt.path.polygon.offsetPointAt(i, cxt.offsetPath)

                        // A contour is only accurate to its flattening tolerance, so a point
                        // that close to the one already reached describes no separate place;
                        // a whole quad, its fringes and its join for it are geometry the
                        // device grid cannot show. The last point is always kept, so the
                        // stroke still ends where the contour does.
                        if i != endPointIndex and p.distanceSquaredTo(cxt.prev) < cxt.minStepSquared
                        {
                            continue
                        }

                        .drawLine(cxt, p)
                    }
                }

                // Draw final segment to adjusted end point if needed
                let endTo = actualEndPoint - cxt.path.polygon.offsetPointAt(endPointIndex, cxt.offsetPath)
                if endTo.length() > 0.01
                {
                    .drawLine(cxt, actualEndPoint)
                }
            }
            else
            {
                .drawLine(cxt, actualEndPoint)
            }
        }

        if cxt.fixedOpenDashes
        {
            .drawDashEndCap(cxt, cxt.prev, cxt.normal)
            return
        }

        // The path stops flat there, so a border pass closes itself across that end. A walk that
        // finished on a blank already closed its last dash and has nothing left to end.
        let openEnd = not cxt.lastLineInvalid and not cxt.path.isClosed and cxt.pen.endCapStyle == .None
        if openEnd and cxt.outline > 0 and not cxt.beginLine
        {
            .drawOutlineButt(cxt, cxt.prev, cxt.dir)
        }
        // Handle AA and closing as before...
        else if openEnd and
                not cxt.lastLineOmitted and
                not .scanStroke and
                (.curState.paintParams & .Antialiased)
        {
            // Copy positions out before addEdgeAA: it appends geometry and may
            // reallocate the vertex buffer, invalidating pointers into it.
            let prim2p = .vertexBuffer.storage() + cxt.prim2
            let p      = prim2p.pos
            let q      = (prim2p + 2).pos
            .addEdgeAA(cxt.prim1, p, q)
        }
        else if cxt.path.isClosed and not cxt.firstLine and not cxt.beginLine
        {
            .drawJoin(cxt, cxt.prev, cxt.normal, cxt.normalFirst)
        }
    }
}

// Reports whether `pen` asks for a border outside its stroke.
private func strokeHasOutline(pen: Pen)->bool => pen.outlineSize > 0 and pen.outlineColor.a != 0

// The pen the border pass strokes with: the same geometry, painted with the border's own colour.
//
// It keeps the pen's own width, dash pattern and cap styles, because the border is that stroke
// pushed outward rather than a wider one: widening the pen would stretch the dash pattern and
// enlarge every cap along with it.
private func strokeOutlinePen(pen: Pen)->Pen
{
    var result = pen
    result.brush       = Brush.createSolid(pen.outlineColor)
    result.outlineSize = 0
    return result
}

// Returns the pen a sub-pixel stroke is drawn with: exactly one device pixel wide, with
// the width it could not occupy moved into the paint opacity.
//
// A stroke thinner than a device pixel has no representation in coverage alone — the
// fringe it produces rounds away — so drawing it unchanged and dropping it look the same.
// Vector artwork shown below its authored size is mostly such strokes: a map outline, a
// plan, a schematic. Promoting them keeps the drawing legible and lets its weight fade
// with the scale instead of vanishing at a threshold.
//
// `deviceScale` is the physical pixels-per-unit ratio text resolution reads, so a hairline
// on a 125% display is already a whole device pixel and never reaches here.
private func promoteHairline(pen: Pen, deviceScale: f32)->Pen
{
    var result = pen
    result.size = 1 / deviceScale
    result.brush.multiplyOpacity(pen.size * deviceScale)
    result.dashStartHalf = false

    // Dash lengths are stroke-width multiples, so widening the pen must not lengthen them.
    if result.dashStyle != .None
    {
        let ratio = pen.size / result.size
        if result.dashStyle == .Pattern
        {
            if result.pattern.isEmpty()
            {
                result.pattern.add(ratio)
                result.pattern.add(ratio)
            }
            else
            {
                for ref value in result.pattern
                {
                    deref value *= ratio
                }
            }
        }
        else
        {
            result.pattern.clear()
            result.dashStartHalf = true
            switch result.dashStyle
            {
            case .Dot:
                result.pattern.add(ratio)
                result.pattern.add(ratio)

            case .Dash:
                result.pattern.add(2 * ratio)
                result.pattern.add(ratio)

            case .DashDot:
                result.pattern.add(2 * ratio)
                result.pattern.add(ratio)
                result.pattern.add(ratio)
                result.pattern.add(ratio)

            case .None, .Pattern:
                break
            }

            result.dashStyle = .Pattern
        }
    }

    return result
}

public impl Painter
{
    // Strokes a path with a pen.
    //
    // A stroke thinner than one device pixel is drawn one device pixel wide with its opacity
    // reduced in proportion, so a hairline fades with the scale instead of vanishing.
    mtd drawPath(path: *LinePath, color: Color, penSize: f32)
        where ends .commandBuffer
        where ends .gradientStops
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
        where ends path.polygon.points
    {
        let pen = Pen.createSolid(color, penSize)
        .drawPath(path, pen)
    }

    mtd drawPath(path: *LinePath, pen: Pen)
        where ends .commandBuffer
        where ends .gradientStops
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
        where ends path.polygon.points
    {
        .drawStrokeContour(path, pen, {})
    }

    private mtd drawStrokeContour(path: *LinePath, pen: Pen, segmentClip: Math.Rectangle)
    {
        let deviceScale = .textTransformScale()
        if pen.size <= 0 or deviceScale <= 0
        {
            return
        }

        if pen.size * deviceScale >= 1
        {
            if not .recordScanLine(path, ref pen)
            {
                .strokePath(path, pen, segmentClip)
            }

            return
        }

        let promoted = promoteHairline(pen, deviceScale)
        if not .recordScanLine(path, ref promoted)
        {
            .strokePath(path, promoted, segmentClip)
        }
    }

    // A flat-ended line is one four-edge outline with no join or dash state.
    private mtd recordScanLine(path: *const LinePath, pen: *const Pen)->bool
    {
        if not .canRecordScanPath() or
           path.isClosed or
           path.elements.count != 1 or
           path.elements[0].type != .Line or
           pen.brush.type != .SolidColor or
           pen.dashStyle != .None or
           pen.begCapStyle != .None or
           pen.endCapStyle != .None or
           pen.plotOffset != 0 or
           strokeHasOutline(deref pen)
        {
            return false
        }

        let color = pen.brush.color
        if not color.a or .isEmptyClippingRect()
        {
            return true
        }

        let a         = path.startPoint
        let b         = path.endPoint
        let direction = b - a
        if direction.isZeroEpsilon()
        {
            return false
        }

        let normal = strokeUnitVector(direction).cross(1) * (pen.size * 0.5)
        let points = [a - normal, b - normal, b + normal, a + normal]
        let start  = .scanContourEnds.count
        .scanPoints.add(points)
        .scanContourEnds.add(.scanPoints.count)
        let halfSize = Math.Vector2{Math.abs(normal.x), Math.abs(normal.y)}
        .emitScanFill(start, Math.Vector2.min(a, b) - halfSize, Math.Vector2.max(a, b) + halfSize, color, .NonZero)
        return true
    }

    // Fills in what a minified pass is allowed to leave out of a stroke.
    //
    // Only a minified pass leaves anything out. At its own scale or above, a contour was
    // flattened for exactly the tolerance it is drawn at, every point it holds earns its
    // segment, and every join fills a wedge the grid can show; below it, the contour carries
    // the detail of a size the pass is not showing, and walking all of it spends most of a
    // stroke's geometry on places one device pixel cannot tell apart.
    //
    // The step is the tolerance the pass would have flattened with. A dashed stroke keeps
    // every point, because the pattern is laid along the segments it is given.
    private mtd setMinifiedStrokeLimits(cxt: *Context, pen: Pen)
    {
        cxt.minStepSquared, cxt.joinSkipSpanSquared = 0
        if .curFlattenScale >= 1
        {
            return
        }

        if pen.dashStyle == .None
        {
            let step = LinePath.getFlattenDistance(.curState.paintQuality) / .curFlattenScale
            cxt.minStepSquared = step * step
        }

        // A join bridges the two outer corners the turn leaves apart, so the sector it fills
        // is never wider than the distance between them. A tenth of a device pixel of that,
        // in the path units the corners are measured in.
        let deviceScale = .textTransformScale()
        if deviceScale > 0
        {
            let span = 0.1 / deviceScale
            cxt.joinSkipSpanSquared = span * span
        }
    }

    // Lays down one already-flattened path in one pass: the stroke itself when `outline` is zero,
    // the border outside it otherwise.
    private mtd strokePathPass(path: *LinePath, pen: Pen, outline: f32, segmentClip: Math.Rectangle = {})
    {
        var cxt: Context
        cxt.path    = path
        cxt.pen     = ref pen
        cxt.outline = outline
        .setMinifiedStrokeLimits(ref cxt, pen)
        if pen.dashStyle != .None
        {
            preparePattern(ref cxt)
        }

        if outline == 0 and
           not strokeHasOutline(pen) and
           pen.plotOffset == 0 and
           pen.brush.type == .SolidColor and
           .canRecordScanPath()
        {
            if not pen.brush.color.a or .isEmptyClippingRect()
            {
                return
            }

            let first = .scanContourEnds.count
            .scanStroke     = true
            .scanStrokeLow  = Math.Vector2.Max
            .scanStrokeHigh = Math.Vector2.Min
            defer .scanStroke = false
            cxt.collectDash = not path.isClosed and
                              not pen.dashFitPerimeter and
                              pen.dashStyle != .None and
                              not cxt.joinSkipSpanSquared and
                              (pen.joinStyle == .Bevel or
                               pen.joinStyle == .MiterBevel or
                               pen.joinStyle == .Round) and
                              pen.dashBegCapStyle != .Triangle and
                              pen.dashEndCapStyle != .Triangle and
                              .curState.transform.m12 == 0 and
                              .curState.transform.m21 == 0
            .drawPath(ref cxt)
            .emitScanFill(first, .scanStrokeLow, .scanStrokeHigh, pen.brush.color, .NonZero, stroke: true)
            return
        }

        var bvMin = path.minBounds
        var bvMax = path.maxBounds
        bvMin -= pen.size / 2 + outline
        bvMax += pen.size / 2 + outline
        .setTexture0(bvMin, bvMax, pen.brush)
        .resetTextureFont()

        .startOverlapMode(pen)
        if not segmentClip.isEmpty() and not (segmentClip.contains(cast(Point, path.minBounds)) and segmentClip.contains(cast(Point, path.maxBounds)))
        {
            cxt.segmentClip = segmentClip
        }

        .drawPath(ref cxt)
        .stopOverlapMode()
    }

    // A solid or fixed dash stroke needs only endpoints and bounds.
    private mtd prepareStrokePath(path: *LinePath, pen: Pen)->bool
    {
        if pen.dashStyle == .None or (not pen.dashFitPerimeter and not pen.plotOffset)
        {
            path.flattenPoints(.curState.paintQuality, .curFlattenScale)
            if path.hasPolygonMetrics
            {
                return not Math.isZeroEpsilon(path.polygon.perimeter)
            }

            let points = path.polygon.points.toSlice()
            if points.count < 2
            {
                return false
            }

            // One nonzero segment is enough when the caller only needs to reject empty ink.
            if not (points[1] - points[0]).isZeroEpsilon()
            {
                return true
            }
        }

        path.flatten(.curState.paintQuality, .curFlattenScale)
        return not Math.isZeroEpsilon(path.polygon.perimeter)
    }

    // One stroking pass over a single path, with the hairline promotion its width may need.
    private mtd strokeOnePath(path: *LinePath, pen: Pen, outline: f32)
    {
        let deviceScale = .textTransformScale()
        if pen.size <= 0 or deviceScale <= 0
        {
            return
        }

        if not .prepareStrokePath(path, pen)
        {
            return
        }

        if pen.size * deviceScale >= 1
        {
            .strokePathPass(path, pen, outline)
            return
        }

        .strokePathPass(path, promoteHairline(pen, deviceScale), outline)
    }

    private mtd strokePath(path: *LinePath, pen: Pen, segmentClip: Math.Rectangle)
    {
        if not .prepareStrokePath(path, pen)
        {
            return
        }

        // The border is the same walk, one width wider and with every cap and dash end pushed
        // out rather than enlarged, so the stroke laid over it leaves exactly that width showing.
        if strokeHasOutline(pen)
        {
            .strokePathPass(path, strokeOutlinePen(pen), pen.outlineSize)
        }

        .strokePathPass(path, pen, 0, segmentClip)
    }

    // Converts the clip to path space and gives it room for the promoted stroke, its joints
    // and coverage fringes. Keep the ordinary walk for transformed or unbounded geometry.
    private mtd strokeClip(pen: Pen)->Math.Rectangle
    {
        let tr = .curState.transform
        if not .hasClippingRect() or
           pen.dashStyle != .None or
           pen.plotOffset != 0 or
           tr.m12 != 0 or
           tr.m21 != 0 or
           tr.m11 != tr.m22 or
           tr.m11 <= 0
        {
            return {}
        }

        let deviceScale = tr.m11 * .curContentScale
        let inverse     = 1 / tr.m11
        var clip        = .clippingRect()
        clip = {(clip.x - tr.tx) * inverse, (clip.y - tr.ty) * inverse, clip.width * inverse, clip.height * inverse}
        let reach = Math.max(pen.size, 1 / deviceScale) * Math.max(pen.joinMiterLimit, 2) + 4 / deviceScale
        if not (deviceScale > 0.001 and
                Math.isFinite(reach) and
                Math.abs(clip.x) <= 65_536 and
                Math.abs(clip.right()) <= 65_536 and
                Math.abs(clip.y) <= 65_536 and
                Math.abs(clip.bottom()) <= 65_536)
        {
            return {}
        }

        clip.inflate(reach)
        return clip
    }

    private func hasSimpleStrokeCap(cap: LineCapStyle)->bool
    {
        return cap == .None or cap == .Round or cap == .Square or cap == .Triangle
    }

    // Scanline strokes can always skip contours that cannot reach the viewport. For
    // triangle strokes, require the caller's clipping opt-in and the standard RGB pass.
    private mtd canClipStrokeContour(pen: Pen, clipSegments = false)->bool
    {
        let canClipTriangles = clipSegments and
                               .usesDefaultShader and
                               not .overlapMode and
                               not .curPaintAlpha and
                               not .curState.colorMask.a and
                               .curState.blendingMode == .Alpha
        return pen.brush.type == .SolidColor and
               pen.joinMiterLimit >= 0 and
               hasSimpleStrokeCap(pen.begCapStyle) and
               hasSimpleStrokeCap(pen.endCapStyle) and
               (.canRecordScanPath() or canClipTriangles)
    }

    private func missesStrokeClip(path: *const LinePath, clip: Math.Rectangle)->bool
    {
        var low, high: Math.Vector2
        if path.isFlatten and not path.isDirty and (path.isPolyOnly or path.flattenTolerance == 0)
        {
            low  = path.minBounds
            high = path.maxBounds
        }
        else if not path.isPolyOnly and path.elements.count == 1 and path.elements[0].type == .Line
        {
            low  = Math.Vector2.min(path.startPoint, path.endPoint)
            high = Math.Vector2.max(path.startPoint, path.endPoint)
        }
        else
        {
            return false
        }

        return high.x < clip.x or low.x > clip.right() or high.y < clip.y or low.y > clip.bottom()
    }

    private mtd recordRoundSegment(path: *const LinePath, halfWidth: f32)->bool
    {
        if path.isClosed
        {
            return false
        }

        var first, last: Math.Vector2
        if path.isPolyOnly and path.polygon.points.count == 2
        {
            first = path.polygon.points[0]
            last  = path.polygon.points[1]
        }
        else if path.elements.count == 1 and path.elements[0].type == .Line
        {
            first = path.startPoint
            last  = path.endPoint
        }
        else
        {
            return false
        }

        let delta = last - first
        if delta.isZeroEpsilon()
        {
            return false
        }

        let normal = strokeUnitVector(delta).cross(1) * halfWidth
        return .recordRoundStroke(first, last, normal, minSegments: 2)
    }

    // A compound stroke paints its combined coverage once. Keep the ordinary path
    // for hairlines, which promote the pen width and compensate with opacity.
    internal mtd tryRecordMergedStroke(paths: *LinePathList, pen: Pen, cancellable = false)->bool
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        if paths.paths.count < 2 or
           pen.dashStyle != .None or
           pen.plotOffset != 0 or
           strokeHasOutline(pen) or
           not .canClipStrokeContour(pen) or
           not (pen.size * .textTransformScale() >= 1)
        {
            return false
        }

        if not pen.brush.color.a or .isEmptyClippingRect()
        {
            return true
        }

        let clip         = .strokeClip(pen)
        let clipContours = not clip.isEmpty()
        let roundCaps    = pen.begCapStyle == .Round and pen.endCapStyle == .Round
        let halfWidth    = pen.size * 0.5
        let first        = .scanContourEnds.count
        .scanStroke     = true
        .scanStrokeLow  = Math.Vector2.Max
        .scanStrokeHigh = Math.Vector2.Min
        defer .scanStroke = false
        for ref owner, index in paths.paths
        {
            let path = owner.getMutable()
            if (index & 127) == 127 and cancellable and Swag.isCancelled()
            {
                return true
            }

            if clipContours and missesStrokeClip(path, clip)
            {
                continue
            }

            if roundCaps and .recordRoundSegment(path, halfWidth)
            {
                continue
            }

            if not .prepareStrokePath(path, pen)
            {
                continue
            }

            var cxt: Context
            cxt.path = path
            cxt.pen  = ref pen
            .setMinifiedStrokeLimits(ref cxt, pen)
            .drawPath(ref cxt)
        }

        .emitScanFill(first, .scanStrokeLow, .scanStrokeHigh, pen.brush.color, .NonZero, stroke: true, snapToGrid: true)
        return true
    }

    // Strokes every path of a list with a pen.
    //
    // `mode` selects whether each path is stroked on its own or the list is stroked as one
    // continuous stroke. With a pen outline, the whole list is bordered before any path is
    // stroked, so one path's border never covers another's stroke.
    // `clipSegments` lets the standard paint shader skip parts of separate strokes wholly
    // outside the current rectangular clip. Leave it disabled when a shader moves vertices.
    mtd drawPath(pathList: *LinePathList, pen: Pen, mode: DrawPathListMode = .Separate, clipSegments = false)
        where ends .commandBuffer
        where ends .gradientStops
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
        where ends pathList.paths
    {
        .drawPathList(pathList, pen, mode, clipSegments)
    }

    internal mtd drawPathList(pathList: *LinePathList, pen: Pen, mode: DrawPathListMode, clipSegments = false, cancellable = false)
        where ends .commandBuffer
        where ends .gradientStops
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
    {
        if pathList.paths.isEmpty()
        {
            return
        }

        if mode == .Separate
        {
            // One path's border must never cover another's stroke, so the whole list is
            // bordered before any of it is stroked.
            if strokeHasOutline(pen)
            {
                let border = strokeOutlinePen(pen)
                for ref owner in pathList.paths
                {
                    let p = owner.getMutable()
                    .strokeOnePath(p, border, pen.outlineSize)
                }

                var plain = pen
                plain.outlineSize = 0
                for ref owner in pathList.paths
                {
                    let p = owner.getMutable()
                    .strokeOnePath(p, plain, 0)
                }

                return
            }

            let canClipContours = pathList.paths.count > 1 and
                                  .hasClippingRect() and
                                  .canClipStrokeContour(pen, clipSegments)
            let canClipSegments = clipSegments and pen.joinStyle != .Miter
            let clip            = canClipContours or canClipSegments ? .strokeClip(pen) : Math.Rectangle{}
            let segmentClip     = canClipSegments ? clip : Math.Rectangle{}
            let clipContours    = canClipContours and not clip.isEmpty()
            for ref owner, index in pathList.paths
            {
                let p = owner.getMutable()
                if (index & 127) == 127 and cancellable and Swag.isCancelled()
                {
                    return
                }

                if clipContours and missesStrokeClip(p, clip)
                {
                    continue
                }

                .drawStrokeContour(p, pen, segmentClip)
            }

            return
        }

        let deviceScale = .textTransformScale()
        if pen.size <= 0 or deviceScale <= 0
        {
            return
        }

        if pen.size * deviceScale >= 1
        {
            if not .tryRecordMergedStroke(pathList, pen)
            {
                .strokePathList(pathList, pen)
            }

            return
        }

        .strokePathList(pathList, promoteHairline(pen, deviceScale))
    }

    private mtd strokePathList(pathList: *LinePathList, pen: Pen)
    {
        pathList.flatten(.curState.paintQuality, .curFlattenScale)

        // One path's border must never cover another's stroke, so the whole list is bordered
        // before any of it is stroked.
        if strokeHasOutline(pen)
        {
            .strokePathListPass(pathList, strokeOutlinePen(pen), pen.outlineSize)
        }

        .strokePathListPass(pathList, pen, 0)
    }

    private mtd strokePathListPass(pathList: *LinePathList, pen: Pen, outline: f32)
    {
        var bvMin = pathList.minBounds
        var bvMax = pathList.maxBounds
        bvMin -= pen.size / 2 + outline
        bvMax += pen.size / 2 + outline
        .setTexture0(bvMin, bvMax, pen.brush)
        .resetTextureFont()

        .startOverlapMode(pen)

        var cxt: Context
        cxt.outline = outline
        .setMinifiedStrokeLimits(ref cxt, pen)
        for ref owner in pathList.paths
        {
            let p = owner.get()
            cxt.path = p
            cxt.pen  = ref pen
            if pen.dashStyle != .None
            {
                preparePattern(ref cxt)
            }

            .drawPath(ref cxt)
        }

        .stopOverlapMode()
    }

    mtd drawPath(pathList: *LinePathList, color: Color, penSize: f32, mode: DrawPathListMode = .Separate)
        where ends .commandBuffer
        where ends .gradientStops
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
        where ends pathList.paths
    {
        if pathList.paths.isEmpty()
        {
            return
        }

        let pen = Pen.createSolid(color, penSize)
        .drawPath(pathList, pen, mode)
    }

    // Returns the extent of a cap in the frame of the line it terminates.
    //
    // `lineSize` is the stroke width the cap is measured against, and `capScaleX`/`capScaleY` are
    // the scales the pen applies to an anchor. `w` is how far the cap stands across the line and
    // `l` how far it reaches past the point it is placed on; an arrow head answers zero for `l`,
    // because its tip is that point and its body lies back along the line.
    //
    // These are the two axes of the line, not of the drawing. A layer or a cell reserving room
    // around a cap wants [[Pixel.Painter.capStyleRadius]] instead, unless it knows which way the
    // line runs.
    func capStyleExtent(capStyle: LineCapStyle, lineSize, capScaleX: f32, capScaleY: f32 = 2)->struct { w: f32, l: f32 }
    {
        let half = lineSize * 0.5
        switch #complete capStyle
        {
        case .None:         return {w: half, l: 0}
        case .Triangle:     return {w: half, l: half}
        case .Round:        return {w: half, l: half}
        case .Square:       return {w: half, l: half}
        case .ArrowAnchor:  return {w: half * capScaleX, l: 0}
        case .ArrowAnchor2: return {w: half * capScaleX, l: 0}
        case .SquareAnchor: return {w: half * capScaleX, l: half * capScaleX * capScaleY * 0.5}
        case .RoundAnchor:  return {w: half * capScaleX, l: half * capScaleX}
        }
    }

    // Returns how far a cap reaches from the point it is placed on, in any direction.
    //
    // A cap stands across its line as well as along it, so its far corner sits at the diagonal of
    // the two and lands anywhere on the drawing depending on which way the line runs. This is the
    // radius that holds it whatever that direction is, which is what an axis-aligned box around
    // the geometry has to reserve: measured from the two axes alone, that box cuts the corner off
    // a square end or an arrow head as soon as the line stops being axis aligned.
    func capStyleRadius(capStyle: LineCapStyle, lineSize, capScaleX: f32, capScaleY: f32 = 2)->f32
    {
        func hypot(a, b: f32)->f32 => Math.sqrt(a * a + b * b)

        let half  = lineSize * 0.5
        let width = half * capScaleX
        switch #complete capStyle
        {
        case .None, .Triangle, .Round: return half
        case .Square:       return hypot(half, half)
        case .SquareAnchor: return hypot(width, width * capScaleY * 0.5)
        case .RoundAnchor:  return width
        case .ArrowAnchor:  return hypot(width, width * capScaleY)

        // The alternate head pulls its two back corners further along the line than the head
        // itself reaches, by a length the scales set on their own.
        case .ArrowAnchor2: return hypot(width, width * capScaleY + capScaleX * capScaleY * 2)
        }
    }
}

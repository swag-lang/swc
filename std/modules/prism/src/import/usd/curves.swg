#global namespace Usd

using Core, Core.Math, Swag

private const CancellationCurve = 1024_u64

// Triangles that the curves of a stage share, and those that each prim can use whatever the others
// need, so that a rope stays round beside a head of hair.
private const MinCurveTriangles = 2_000_000_u64
private func maxCurveTriangles()->u64 => hostLimit(MinCurveTriangles, 512)

private const FairCurveTriangles = 20_000_u64

// Highest order of a NURBS curve.
private const MaxOrder = 16

// Radius of curves without widths, over the diagonal of their box.
private const DefaultRadius = 0.002_f32

// Steps along each segment, and sides around a tube.
private struct CurveDetail
{
    steps: u32
    sides: u32
}

private enum CurveBasis
{
    Linear
    Bezier
    BSpline
    CatmullRom
    Nurbs
}

private enum CurveWrap
{
    Open
    Periodic     // The last point runs into the first one.
    Pinned       // Reaches its end points, through one more point beyond each.
}

// The curves of a prim, which share a basis.
private struct CurveSet
{
    basis:        CurveBasis
    isHermite:    bool     // Made of the points and the tangents of a prim, as `Bezier` points.
    wrap:         CurveWrap
    counts:       Array!{u32}     // Points of each curve.
    orders:       Array!{u32}     // Order of each NURBS curve, one more than its degree.
    knots:        Array!{f32}     // Knots of the NURBS curves, one after the other.
    weights:      Array!{f32}     // Weights of the points of NURBS curves, or empty.
    segmentCount: u64             // Over all the curves.
    varyingCount: u64
}

// Curves cut into straight lines: how each sample along them mixes the values of the prim.
private struct CurveSamples
{
    points:   Stencils        // Over the points.
    varyings: Stencils        // Over the ends of the segments.
    starts:   Array!{u32}     // First sample of each line, then the number of samples.
    isLinear: bool            // Whether the values of the points run straight from one to the next.
    curves:   Array!{u32}     // Curve of each line.
    isClosed: bool
}

private impl CurveSet
{
    func read(prim: *const Prim, path: string, pointCount: u64, code: f64)->CurveSet fail
    {
        var result: #returntype
        let countValue = prim.property("curveVertexCounts")?.valueAt(code)
        if countValue == null
        {
            return result
        }

        var total = 0_u64
        for count, curve in integersOf(countValue)
        {
            if count < 0 or cast(u64, count) > pointCount - total
            {
                fail invalidError("USD curves % have a curve % of % points beyond their % points", path, curve, count, pointCount)
            }

            total += cast(u64, count)
            result.counts.add(cast(u32, count))
        }

        if prim.typeName == "NurbsCurves"
        {
            try result.readKnots(prim, path, code)
        }
        else if prim.typeName == "HermiteCurves"
        {
            result.basis     = .Bezier
            result.isHermite = true
            for ref count in result.counts where deref count != 0
            {
                deref count = deref count * 3 - 2
            }
        }
        else if prim.tokenAt("type", code, "cubic") == "cubic"
        {
            switch prim.tokenAt("basis", code, "bezier")
            {
            case "bspline":    result.basis = .BSpline
            case "catmullRom": result.basis = .CatmullRom
            default:           result.basis = .Bezier
            }
        }

        let wrap = result.isHermite ? "nonperiodic" : prim.tokenAt("wrap", code, "nonperiodic")
        if wrap == "periodic"
        {
            result.wrap = .Periodic
        }
        else if wrap == "pinned" and (result.basis == .BSpline or result.basis == .CatmullRom)
        {
            result.wrap = .Pinned
        }

        for curve in result.counts.count
        {
            result.segmentCount += result.segmentsOf(curve)
            result.varyingCount += result.varyingsOf(curve)
        }

        return result
    }

    mtd readKnots(prim: *const Prim, path: string, code: f64) fail
    {
        .basis = .Nurbs
        let orderValue  = prim.property("order")?.valueAt(code)
        let knotValue   = prim.property("knots")?.valueAt(code)
        let weightValue = prim.property("pointWeights")?.valueAt(code)
        if orderValue == null or knotValue == null
        {
            fail invalidError("USD curves % have no order or no knots", path)
        }

        let orders = integersOf(orderValue)
        .knots = knotValue.floats()
        if weightValue != null
        {
            .weights = weightValue.floats()
        }

        var knotCount  = 0_u64
        var pointCount = 0_u64
        for count, curve in .counts
        {
            let order = curve < orders.count ? orders[curve] : 0
            if order < 2 or order > MaxOrder
            {
                fail invalidError("USD curves % have a curve % of order %", path, curve, order)
            }

            .orders.add(cast(u32, order))
            knotCount  += count + cast(u64, order)
            pointCount += count
        }

        if knotCount > .knots.count
        {
            fail invalidError("USD curves % have % knots where they need %", path, .knots.count, knotCount)
        }

        for index in 1 until .knots.count where not Math.isFinite(.knots[index]) or not Math.isFinite(.knots[index - 1])
        {
            fail invalidError("USD curves % have a knot % that is not finite", path, index)
        }

        if .weights.count < pointCount
        {
            .weights.clear()
        }
    }

    // Returns the control points of Hermite curves through `points`: each one between two that are a
    // third of its tangent before and after it.
    mtd const controlPoints(prim: *const Prim, path: string, points: [..] const Vector3, code: f64)->Array!{Vector3} fail
    {
        var result: #returntype
        let property = prim.property("tangents")
        let value    = property?.valueAt(code)
        let tangents = value != null and elementLayout(value.type).count == 3 ? property!.floatsAt(code) : Array!{f32}{}
        if tangents.count != points.count * 3
        {
            fail invalidError("USD curves % have % tangents for % points", path, tangents.count / 3, points.count)
        }

        var first = 0_u64
        for curve in .counts.count
        {
            let count = .varyingsOf(curve)
            for index in first until first + count
            {
                let point  = points[index]
                let offset = Vector3{tangents[index * 3], tangents[index * 3 + 1], tangents[index * 3 + 2]} * (1.0 / 3)
                if index > first
                {
                    result.add(point - offset)
                }

                result.add(point)
                if index + 1 < first + count
                {
                    result.add(point + offset)
                }
            }

            first += count
        }

        return result
    }

    // Returns the joints of the control points of Hermite curves, given those of their points: the
    // ones before and after a point, made from its tangent, move with it.
    mtd const controlInfluences(influences: *const PointInfluences, pointCount, controlCount: u64)->PointInfluences
    {
        var stencils = Stencils.create(pointCount, controlCount)
        var first    = 0_u64
        for curve in .counts.count
        {
            let count = .varyingsOf(curve)
            for index in first until first + count
            {
                let copies = 1_u64 + (index > first ? 1 : 0) + (index + 1 < first + count ? 1 : 0)
                for _ in copies
                {
                    stencils.add(index, 1)
                    stencils.endRow()
                }
            }

            first += count
        }

        return influences.mixed(ref stencils)
    }

    // Reports whether `ranges`, two parameters per NURBS curve, trims a curve drawn whole.
    mtd const isTrimmed(ranges: [..] const f32)->bool
    {
        var knot = 0_u64
        for order, curve in .orders where curve * 2 + 1 < ranges.count
        {
            let first     = .knots[knot + order - 1]
            let last      = .knots[knot + .counts[curve]]
            let tolerance = (last - first) * 1e-4
            if ranges[curve * 2] > first + tolerance or ranges[curve * 2 + 1] < last - tolerance
            {
                return true
            }

            knot += .counts[curve] + order
        }

        return false
    }

    // Returns the segments of curve `curve`, zero for one with too few points.
    mtd const segmentsOf(curve: u64)->u64
    {
        let count = cast(u64, .counts[curve])
        switch .basis
        {
        case .Linear:
            if count < 2
            {
                return 0
            }

            return .wrap == .Periodic and count > 2 ? count : count - 1

        case .Bezier:
            if .wrap == .Periodic
            {
                return count / 3
            }

            return count < 4 ? 0 : (count - 1) / 3

        case .BSpline, .CatmullRom:
            switch .wrap
            {
            case .Periodic: return count < 3 ? 0 : count
            case .Pinned:   return count < 2 ? 0 : count - 1
            case .Open:     return count < 4 ? 0 : count - 3
            }

        case .Nurbs:
            let order = cast(u64, .orders[curve])
            return count < order ? 0 : count - order + 1
        }
    }

    // Returns the number of `varying` values of curve `curve`.
    mtd const varyingsOf(curve: u64)->u64
    {
        // A Hermite curve has one per point of the prim, even alone.
        if .isHermite
        {
            return (.counts[curve] + 2) / 3
        }

        // Every point of a line is the end of a segment, even one alone.
        if .basis == .Linear
        {
            return .counts[curve]
        }

        let segments = .segmentsOf(curve)
        return segments == 0 or .isClosed() ? segments : segments + 1
    }

    mtd const isClosed()->bool => .wrap == .Periodic and .basis != .Nurbs

    // For an open uniform cubic B-spline, the second derivative varies linearly between consecutive
    // second differences of the control points. A chord over a parameter interval of length h has
    // positional error at most h*h/8 times the maximum norm of that derivative.
    func splineSteps(points: [..] const Vector3, limit: u32, tolerance: f32)->u32
    {
        var largest: f32
        for index in points.count - 2
        {
            let before = points[index + 1] - points[index]
            let after  = points[index + 2] - points[index + 1]
            largest    = Math.max(largest, (after - before).lengthSquared())
        }

        let steps = Math.sqrt(Math.sqrt(largest) / (8 * tolerance))
        return cast(u32, Math.clamp(Math.ceil(steps), 1.0_f32, cast(f32, limit)))
    }

    // Cuts each segment into `steps` lines, for one curve of `stride`.
    mtd const sample(positions: [..] const Vector3, steps: u32, stride: u64, tolerance: f32 = 0)->CurveSamples
    {
        var result: #returntype
        let rowCount = (.segmentCount / stride) * steps
        result.points   = Stencils.create(positions.count, rowCount)
        result.varyings = Stencils.create(.varyingCount, rowCount)
        result.isClosed = .isClosed()
        result.isLinear = .isHermite
        var firstPoint   = 0_u64
        var firstVarying = 0_u64
        var firstKnot    = 0_u64
        for count, curve in .counts
        {
            let segments = .segmentsOf(curve)
            if segments and curve % stride == 0
            {
                // A line in two points has no way to close.
                let isClosed = result.isClosed and segments > 1
                result.starts.add(cast(u32, result.points.rowCount()))
                result.curves.add(cast(u32, curve))
                let divisions = tolerance > 0 and Math.isFinite(tolerance) ? splineSteps(positions[firstPoint until firstPoint + count], steps, tolerance) : steps
                for step in segments * divisions + (isClosed ? 0 : 1)
                {
                    let segment = Math.min(step / divisions, segments - 1)
                    let t       = cast(f32, step - segment * divisions) / cast(f32, divisions)
                    .addSample(ref result.points, curve, firstPoint, firstKnot, segment, t)
                    let next = result.isClosed ? (segment + 1) % .varyingsOf(curve) : segment + 1
                    result.varyings.add(firstVarying + segment, 1 - t)
                    result.varyings.add(firstVarying + next, t)
                    result.varyings.endRow()
                }
            }

            firstPoint   += count
            firstVarying += .varyingsOf(curve)
            if .basis == .Nurbs
            {
                firstKnot += count + .orders[curve]
            }
        }

        result.starts.add(cast(u32, result.points.rowCount()))
        return result
    }

    // Adds the row of the place `t` of segment `segment` of curve `curve`, whose points start at
    // `first`.
    mtd const addSample(points: *Stencils, curve, first, firstKnot, segment: u64, t: f32)
    {
        let count = cast(u64, .counts[curve])
        let s     = 1 - t
        var weights: [4] f32
        var start = segment
        switch .basis
        {
        case .Linear:
            points.add(first + segment, s)
            points.add(first + (segment + 1) % count, t)
            points.endRow()
            return

        case .Nurbs:
            .addRational(points, curve, first, firstKnot, segment, t)
            return

        case .Bezier:
            weights = [s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t]
            start   = segment * 3

        case .BSpline:
            weights = [s * s * s / 6,
                       ((3 * t - 6) * t * t + 4) / 6,
                       (((-3 * t + 3) * t + 3) * t + 1) / 6,
                       t * t * t / 6]

        case .CatmullRom:
            weights = [((-t + 2) * t - 1) * t / 2,
                       ((3 * t - 5) * t * t + 2) / 2,
                       ((-3 * t + 4) * t + 1) * t / 2,
                       (t - 1) * t * t / 2]
        }

        for weight, index in weights
        {
            if .wrap != .Pinned
            {
                points.add(first + (start + index) % count, weight)
                continue
            }

            // The points beyond the ends mirror the second ones.
            let position = start + index
            if position == 0
            {
                points.add(first, 2 * weight)
                points.add(first + 1, -weight)
            }
            else if position > count
            {
                points.add(first + count - 1, 2 * weight)
                points.add(first + count - 2, -weight)
            }
            else
            {
                points.add(first + position - 1, weight)
            }
        }

        points.endRow()
    }

    // Adds the row of a NURBS curve, by the recurrence of Cox and de Boor.
    mtd const addRational(points: *Stencils, curve, first, firstKnot, segment: u64, t: f32)
    {
        let order = cast(u64, .orders[curve])
        let knots = .knots[firstKnot until firstKnot + .counts[curve] + order]
        let span  = segment + order - 1
        let place = knots[span] + (knots[span + 1] - knots[span]) * t
        var basis: [MaxOrder] f32
        basis[0] = 1
        for degree in 1 until order
        {
            var saved = 0_f32
            for index in degree
            {
                let after  = knots[span + index + 1] - place
                let before = place - knots[span + 1 + index - degree]
                let width  = after + before
                let part   = width > 0 ? basis[index] / width : 0
                basis[index] = saved + after * part
                saved        = before * part
            }

            basis[degree] = saved
        }

        var total = 0_f32
        for index in order
        {
            basis[index] *= .weights.isEmpty() ? 1 : .weights[first + segment + index]
            total        += basis[index]
        }

        for index in order
        {
            points.add(first + segment + index, total != 0 ? basis[index] / total : (index == 0 ? 1 : 0))
        }

        points.endRow()
    }
}

private impl CurveSamples
{
    // Returns the numbers of `primvar` at each sample.
    mtd const evaluate(primvar: Primvar)->Array!{f32}
    {
        var result: #returntype
        switch primvar.reach
        {
        case .Constant, .Uniform:
            for curve, line in .curves
            {
                for _ in .starts[line + 1] - .starts[line]
                {
                    result.add(primvar.item(primvar.reach == .Constant ? 0 : curve))
                }
            }

        case .Vertex where not .isLinear:
            return .points.apply(flat(primvar, .points.inputCount).toSlice(), primvar.width)

        case .Vertex, .Varying, .FaceVarying:
            return .varyings.apply(flat(primvar, .varyings.inputCount).toSlice(), primvar.width)
        }

        return result
    }

    // Returns the first `count` items of `primvar` one after the other.
    func flat(primvar: Primvar, count: u64)->Array!{f32}
    {
        if primvar.indices.isEmpty()
        {
            return primvar.values
        }

        var result: #returntype
        for index in count
        {
            result.add(primvar.item(index))
        }

        return result
    }
}

// What the samples of curves carry, and the triangles made around them.
private struct CurveMesh
{
    primitive: Primitive
    positions: Array!{Vector3}     // Of each sample, as the arrays below.
    radii:     Array!{f32}
    normals:   Array!{Vector3}         // Side each ribbon shows; empty for tubes.
    colors:    Array!{Vector4}         // Or empty.
    texCoords: Array!{Array!{f32}}     // Two numbers or more per sample, or empty.
    texWidths: Array!{u64}
    hasBack:   bool     // Whether ribbons need triangles seen from behind.
    keepsEnds: bool     // Whether tubes are closed even where they start or end in a point.
    hasFibers: bool     // Whether a bound material reads the curve axis.
    sampleOf:  Array!{u32}     // Sample of each vertex.
}

private impl CurveMesh
{
    mtd addVertex(sample: u64, position, normal, direction: Vector3)->u32
    {
        let result = cast(u32, .primitive.positions.count)
        .sampleOf.add(cast(u32, sample))
        .primitive.positions.add(position)
        .primitive.normals.add(normal)
        if .hasFibers
        {
            .primitive.tangents.add({direction.x, direction.y, direction.z, 1})
        }

        if not .colors.isEmpty()
        {
            .primitive.colors.add(.colors[sample])
        }

        for ref values, set in .texCoords where not values.isEmpty()
        {
            let at = sample * .texWidths[set]
            .primitive.texCoordSets[set].add({values[at], 1 - values[at + 1]})
        }

        return result
    }

    mtd addTriangle(a, b, c: u32)
    {
        .primitive.indices.add(a)
        .primitive.indices.add(b)
        .primitive.indices.add(c)
    }

    // Adds the lines of `samples`, each one a tube of `sides` sides or a ribbon.
    mtd addLines(samples: *const CurveSamples, sides: u32) fail
    {
        // Every tube uses the same cross section, and sequential lines reuse the frame buffers.
        var ring: Array!{Vector2}
        if .normals.isEmpty()
        {
            for side in sides
            {
                let angle = Math.ConstF32.TwoPi * cast(f32, side) / cast(f32, sides)
                ring.add({Math.cos(angle), Math.sin(angle)})
            }
        }

        var directions: Array!{Vector3}
        var frames:     Array!{CurveFrame}
        for line in samples.curves.count
        {
            if line % CancellationCurve == 0
            {
                try checkImportCancellation("USD")
            }

            let first = samples.starts[line]
            let last  = samples.starts[line + 1]
            directions.clear()
            frames.clear()
            .addLine(first, last, ring.toSlice(), samples.isClosed and last - first > 2, ref directions, ref frames)
        }
    }

    // Adds the tube of `sides` sides, or the ribbon when there are normals, that follows the samples
    // `first until last`.
    mtd addLine(first, last: u64, ring: [..] const Vector2, isClosed: bool, directions: *Array!{Vector3}, frames: *Array!{CurveFrame})
    {
        let count = last - first

        // Directions of the lines, a line without length going on like the one before.
        var known: Vector3
        for index in count
        {
            let next = first + (index + 1) % count
            let step = (.positions[next] - .positions[first + index]).normalizedOrZero()
            if not step.isZero() and (isClosed or index + 1 < count)
            {
                known = step
            }

            directions.add(known)
        }

        for index in reversed(count) where directions[index].isZero()
        {
            directions[index] = index + 1 < count ? directions[index + 1] : Vector3{1, 0, 0}
        }

        // The section at a sample is halfway between the two lines around it, stretched along the
        // turn so that both keep their width.
        const LeastCosine = 0.5_f32
        for index in count
        {
            let before = index ? directions[index - 1] : (isClosed ? directions[count - 1] : directions[0])
            let after  = directions[index]
            var frame: CurveFrame
            frame.tangent = (before + after).normalizedOrZero()
            if frame.tangent.isZero()
            {
                frame.tangent = after
            }

            frame.turn    = (after - before).normalizedOrZero()
            frame.stretch = 1 / Math.max(after.dot(frame.tangent), LeastCosine) - 1
            frames.add(frame)
        }

        if .normals.isEmpty()
        {
            .turnFrames(frames.toSlice(), isClosed)
            .addTube(first, frames.toSlice(), ring, isClosed)
            return
        }

        .addRibbon(first, frames.toSlice(), isClosed, 1)
        if .hasBack
        {
            .addRibbon(first, frames.toSlice(), isClosed, -1)
        }
    }

    // Gives each frame a side, carried along the curve without twisting.
    func turnFrames(frames: [..] CurveFrame, isClosed: bool)
    {
        func sideOf(tangent, hint: Vector3)->Vector3
        {
            let side = (hint - tangent * hint.dot(tangent)).normalizedOrZero()
            if not side.isZero()
            {
                return side
            }

            return axisAcross(tangent)
        }

        var side: Vector3
        for ref frame in frames
        {
            side       = sideOf(frame.tangent, side)
            frame.side = side
        }

        if not isClosed
        {
            return
        }

        // Spread over the loop the angle that it comes back with.
        let last  = sideOf(frames[0].tangent, side)
        let up    = frames[0].tangent.cross(last)
        let angle = Math.atan2(frames[0].side.dot(up), frames[0].side.dot(last))
        for ref frame, index in frames
        {
            let turn = angle * cast(f32, index) / cast(f32, frames.count)
            frame.side = frame.side * Math.cos(turn) + frame.tangent.cross(frame.side) * Math.sin(turn)
        }
    }

    mtd addTube(first: u64, frames: [..] const CurveFrame, section: [..] const Vector2, isClosed: bool)
    {
        let sides = cast(u32, section.count)
        let base  = cast(u32, .primitive.positions.count)
        for ref frame, index in frames
        {
            let sample = first + index
            let up     = frame.tangent.cross(frame.side)
            for side in section
            {
                let normal = frame.side * side.x + up * side.y
                discard .addVertex(sample, .positions[sample] + frame.stretched(normal) * .radii[sample], normal, frame.tangent)
            }
        }

        let count = cast(u32, frames.count)
        for ring in isClosed ? count : count - 1
        {
            let low  = base + ring * sides
            let high = base + (ring + 1) % count * sides
            for side in sides
            {
                let next = (side + 1) % sides
                .addTriangle(low + side, low + next, high + next)
                .addTriangle(low + side, high + next, high + side)
            }
        }

        // Close the ends. The coarsest tubes are too thin to show them.
        if isClosed or sides < 4
        {
            return
        }

        for end in 2_u32
        {
            let ring   = end == 0 ? base : base + (count - 1) * sides
            let sample = end == 0 ? first : first + count - 1
            let normal = frames[sample - first].tangent * (end == 0 ? -1_f32 : 1_f32)
            if .radii[sample] == 0 and not .keepsEnds
            {
                continue
            }

            let start = cast(u32, .primitive.positions.count)
            for side in sides
            {
                let position = .primitive.positions[ring + side]
                discard .addVertex(sample, position, normal, frames[sample - first].tangent)
            }

            for side in 2 until sides
            {
                .addTriangle(start, start + (end == 0 ? side : side - 1), start + (end == 0 ? side - 1 : side))
            }
        }
    }

    // Adds a band across the normals of the samples, seen from their side, or from behind for a
    // `front` of -1.
    mtd addRibbon(first: u64, frames: [..] const CurveFrame, isClosed: bool, front: f32)
    {
        let base  = cast(u32, .primitive.positions.count)
        let count = cast(u32, frames.count)
        for ref frame, index in frames
        {
            let sample = first + index
            var across = frame.tangent.cross(.normals[sample]).normalizedOrZero()
            if across.isZero()
            {
                across = axisAcross(frame.tangent)
            }

            let normal = across.cross(frame.tangent) * front
            let reach  = frame.stretched(across) * (.radii[sample] * front)
            discard .addVertex(sample, .positions[sample] - reach, normal, frame.tangent)
            discard .addVertex(sample, .positions[sample] + reach, normal, frame.tangent)
        }

        for index in isClosed ? count : count - 1
        {
            let low  = base + index * 2
            let high = base + (index + 1) % count * 2
            .addTriangle(low, high + 1, high)
            .addTriangle(low, low + 1, high + 1)
        }
    }
}

// Returns the radius that `widths` give each of the samples.
private func radiiOf(samples: *const CurveSamples, widths: Primvar, stride: u64)->Array!{f32}
{
    var result: #returntype
    let values = samples.evaluate(widths)
    for sample in samples.points.rowCount()
    {
        result.add(Math.abs(values[sample * widths.width]) * 0.5 * cast(f32, stride))
    }

    return result
}

// Returns the direction that `normals` give each of the samples.
private func sidesOf(samples: *const CurveSamples, normals: Primvar)->Array!{Vector3}
{
    var result: #returntype
    let values = samples.evaluate(normals)
    for sample in samples.points.rowCount()
    {
        let at = sample * normals.width
        result.add({values[at], values[at + 1], values[at + 2]})
    }

    return result
}

private func checkSamples(positions: [..] const Vector3, path: string) fail
{
    for position, sample in positions where not position.isFinite()
    {
        fail invalidError("USD curves % reach a place that is not finite at sample %", path, sample)
    }
}

// Returns a direction across `tangent`.
private func axisAcross(tangent: Vector3)->Vector3
{
    let axis = Math.abs(tangent.x) < 0.5 ? Vector3{1, 0, 0} : Vector3{0, 1, 0}
    return tangent.cross(axis).normalized()
}

// The section of a tube or of a ribbon at a sample.
private struct CurveFrame
{
    tangent: Vector3
    side:    Vector3     // Any direction across the tangent, for a tube.
    turn:    Vector3     // Direction the curve turns to, or zero.
    stretch: f32         // How much longer than its width the section is along `turn`.
}

private impl CurveFrame
{
    mtd const stretched(offset: Vector3)->Vector3 => offset + .turn * (offset.dot(.turn) * .stretch)
}

impl SceneReader
{
    // Reads the curves `prim`: a tube around each one, or a ribbon across its normals when it has
    // some.
    //
    // The tubes get coarser as the curves are more numerous. Past what the coarsest ones allow, as
    // for hair, one curve out of several is drawn, wider in proportion so that it covers as much.
    //
    // `clip` receives the weights of the targets of curves whose shape is animated: their points,
    // tangents, widths or normals. Blend shapes make the targets instead.
    mtd readCurves(prim: u32, clip: *AnimationSampler)->Array!{Primitive} fail
    {
        var result: #returntype
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        let path    = builder.stage.pathOf(prim)
        let code    = builder.timeStart
        let owned   = try pointsOf(element, path, code)
        var points  = owned
        let curves  = try CurveSet.read(element, path, points.count, code)
        if curves.segmentCount == 0
        {
            return result
        }

        if curves.isHermite
        {
            points = try curves.controlPoints(element, path, points.toSlice(), code)
        }

        if let ranges = element.property("ranges")?.valueAt(code) where curves.isTrimmed(ranges.floats().toSlice())
        {
            builder.ignore("UsdGeomNurbsCurves.ranges")
        }

        let bound   = try .materials.materialFor(prim)
        let owners  = curves.isHermite ? curves.varyingCount : points.count
        let domain  = PrimvarDomain{curves.counts.count, owners, curves.varyingCount, curves.varyingCount}
        let widths  = builder.pointValuesAt(element, "widths", 1, domain, code)
        let normals = builder.pointValuesAt(element, "normals", 3, domain, code)

        // The attributes that shape the curves besides their points.
        var shaping: Array!{*const Property}
        shaping.add(builder.pointInputs(prim, "widths").toSlice())
        if normals.isPresent()
        {
            shaping.add(builder.pointInputs(prim, "normals").toSlice())
        }

        if let tangents = element.property("tangents") where curves.isHermite
        {
            shaping.add(tangents)
        }

        // Choose the detail that fits the share of this prim.
        const Details: [6] CurveDetail = [{8, 8}, {6, 6}, {4, 5}, {3, 4}, {2, 3}, {1, 3}]
        let isLinear = curves.basis == .Linear
        let budget   = .curveBudget(points.count)
        var detail: CurveDetail
        var needed   = 0_u64
        for candidate in Details
        {
            detail = candidate
            if isLinear
            {
                detail.steps = 1
            }

            if normals.isPresent()
            {
                detail.sides = 2
            }

            needed = curves.segmentCount * detail.steps * detail.sides * 2
            if needed <= budget
            {
                break
            }
        }

        // Leaving curves out makes sense among many only.
        const LeastDrawn = 64_u64
        let sparest = Math.max(curves.counts.count / LeastDrawn, 1_u64)
        let stride  = Math.clamp((needed + budget - 1) / budget, 1_u64, sparest)
        if stride > 1
        {
            builder.ignore("UsdGeomBasisCurves density")
        }

        let materials = ref builder.scene.materials
        var hasFibers = bound.material != NoMaterial and materials[bound.material].fiber.enabled
        for variant in bound.variants where variant.material != NoMaterial and materials[variant.material].fiber.enabled
        {
            hasFibers = true
            break
        }

        let texCoordNames = .texCoordNames(prim, bound)
        var influences    = try readInfluences(builder, prim, owned.count)
        if curves.isHermite and influences.isPresent()
        {
            influences = curves.controlInfluences(ref influences, owned.count, points.count)
        }

        var tolerance: f32
        if hasFibers and curves.basis == .BSpline and curves.wrap == .Open and detail.steps > 1 and
           not normals.isPresent() and widths.isPresent() and widths.reach == .Constant and not influences.isPresent() and
           bound.variants.isEmpty() and not bound.readsDisplayColor and texCoordNames.isEmpty()
        {
            var isAnimated = (element.property("points")?.sampleCount() orelse 0) > 1 or element.property("skel:blendShapeTargets") != null
            for property in shaping
            {
                isAnimated = isAnimated or property.varies()
            }

            // Keep the centerline within one eighth of the authored fiber radius. Animated or
            // skinned shapes and varying vertex inputs keep their original, fixed-rate sampling.
            if not isAnimated
            {
                tolerance = Math.abs(widths.item(0)[0]) / 16
            }
        }

        let samples = curves.sample(points.toSlice(), detail.steps, stride, tolerance)
        let count   = samples.points.rowCount()
        let ends    = samples.isClosed ? 0 : cast(u64, samples.curves.count)
        try .checkBudget(prim, count * detail.sides, (count - ends) * detail.sides * 6)
        var mesh = CurveMesh{positions: samples.points.applyVectors(points.toSlice()), hasFibers: hasFibers}
        try checkSamples(mesh.positions.toSlice(), path)

        if widths.isPresent()
        {
            mesh.radii = radiiOf(ref samples, widths, stride)

            // The triangles stay the same while the widths change.
            for property in builder.pointInputs(prim, "widths")
            {
                mesh.keepsEnds = mesh.keepsEnds or property.varies()
            }
        }
        else
        {
            var box: Bounds
            for point in points
            {
                box.add(point)
            }

            mesh.radii.resize(count)
            mesh.radii.fill((box.max - box.min).length() * DefaultRadius * cast(f32, stride))
        }

        if normals.isPresent()
        {
            mesh.normals = sidesOf(ref samples, normals)
            let isDoubleSided = bound.material == NoMaterial ? element.numberAt("doubleSided", code, 0) != 0 : builder.scene.materials[bound.material].doubleSided
            mesh.hasBack = not isDoubleSided
        }

        if bound.material == NoMaterial or bound.readsDisplayColor
        {
            let colors    = builder.primvar("displayColor", 3, domain)
            let opacities = builder.primvar("displayOpacity", 1, domain)
            let hues      = colors.isPresent() ? samples.evaluate(colors) : Array!{f32}{}
            let alphas    = opacities.isPresent() ? samples.evaluate(opacities) : Array!{f32}{}
            if not hues.isEmpty() or not alphas.isEmpty()
            {
                for sample in count
                {
                    let at    = sample * colors.width
                    let alpha = alphas.isEmpty() ? 1 : alphas[sample * opacities.width]
                    var color = Vector4{1, 1, 1, alpha}
                    if not hues.isEmpty()
                    {
                        color = {hues[at], hues[at + 1], hues[at + 2], alpha}
                    }

                    mesh.colors.add(color)
                }
            }
        }

        for name in texCoordNames
        {
            let set = builder.primvar(name.toString(), 2, domain)
            mesh.texCoords.add(set.isPresent() ? samples.evaluate(set) : Array!{f32}{})
            mesh.texWidths.add(set.width)
            mesh.primitive.texCoordSets.add({})
        }

        try mesh.addLines(samples, detail.sides)
        if mesh.primitive.indices.isEmpty()
        {
            return result
        }

        if influences.isPresent()
        {
            var skinned = influences.mixed(ref samples.points)
            try skinned.deal(builder, prim, ref mesh.primitive, mesh.sampleOf.toSlice())
        }

        // Build the same triangles around the points of each frame.
        var frames = try readShapeFrames(builder, prim, owned.toSlice(), mesh.primitive.positions.count, normals.isPresent())
        if frames.codes.isEmpty()
        {
            frames = try readFramesOf(builder, prim, owned.toSlice(), mesh.primitive.positions.count, shaping)
        }

        for ref offsets, index in frames.offsets
        {
            for ref offset, point in offsets
            {
                deref offset += owned[point]
            }

            let time = frames.codes[index]
            if curves.isHermite
            {
                deref offsets = try curves.controlPoints(element, path, offsets.toSlice(), time)
            }

            let wide   = builder.pointValuesAt(element, "widths", 1, domain, time)
            let turned = builder.pointValuesAt(element, "normals", 3, domain, time)

            var moved = CurveMesh{positions: samples.points.applyVectors(offsets.toSlice()),
                                  radii: wide.isPresent() ? radiiOf(ref samples, wide, stride) : mesh.radii,
                                  normals: not mesh.normals.isEmpty() and turned.isPresent() ? sidesOf(ref samples, turned) : mesh.normals,
                                  hasBack: mesh.hasBack,
                                  keepsEnds: mesh.keepsEnds,
                                  hasFibers: hasFibers}
            try checkSamples(moved.positions.toSlice(), path)
            try moved.addLines(samples, detail.sides)
            let built  = ref mesh.primitive
            var target = targetTo(built.positions.toSlice(), built.normals.toSlice(), moved.primitive.positions.toSlice(), moved.primitive.normals.toSlice())
            for axis, vertex in built.tangents
            {
                let goal = moved.primitive.tangents[vertex]
                target.tangents.add({goal.x - axis.x, goal.y - axis.y, goal.z - axis.z})
            }

            built.targets.add(#move target)
        }

        deref clip = #move frames.clip
        try .finishPrimitive(prim, bound, ref mesh.primitive)
        result.add(#move mesh.primitive)
        return result
    }

    // Returns the triangles for a prim with `pointCount` points of curves.
    private mtd curveBudget(pointCount: u64)->u64
    {
        let builder = .builder
        if not .stageCurvePoints
        {
            for ref element in builder.stage.prims where element.typeName == "BasisCurves" or
                                                         element.typeName == "NurbsCurves" or
                                                         element.typeName == "HermiteCurves"
            {
                let points = element.property("points")?.valueAt(builder.timeStart)
                .stageCurvePoints += points != null ? points.count() : 0
            }
        }

        let share = maxCurveTriangles() * pointCount / Math.max(.stageCurvePoints, pointCount)

        // The ends of the tubes and the backs of the ribbons take as many indices again at most, and
        // two vertices per triangle.
        let indexRoom  = builder.options.maxIndices - Math.min(builder.indexCount, builder.options.maxIndices)
        let vertexRoom = builder.options.maxVertices - Math.min(builder.vertexCount, builder.options.maxVertices)
        return Math.clamp(Math.max(share, FairCurveTriangles), 1_u64, Math.min(indexRoom / 6, vertexRoom / 2))
    }
}

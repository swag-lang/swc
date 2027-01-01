#global namespace Math
#global namespace Geometry
#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Returns whether `point` lies inside or on the axis-aligned ellipse centered at `center` with the radii `radiusX` and `radiusY`.
//
// Both radii must be positive, which is asserted.
func ellipseContainsPoint(point, center: Vector2, radiusX, radiusY: f32)->bool
{
    Swag.assert(radiusX > 0 and radiusY > 0)
    let normalizedX = (point.x - center.x) / radiusX
    let normalizedY = (point.y - center.y) / radiusY
    return normalizedX * normalizedX + normalizedY * normalizedY <= 1
}

// Returns whether `point` lies inside or on an edge of the triangle `a`, `b`, `c`.
//
// The vertices may be given in either winding order: the point is inside when it lies on the
// same side of all three edges.
func triangleContainsPoint(point, a, b, c: Vector2)->bool
{
    let area = (b - a).cross(c - a)
    if area == 0
    {
        // A degenerate triangle is its convex hull: the segment between its farthest vertices,
        // or a single point when all three vertices coincide.
        var start = a
        var end   = b
        var span  = (b - a).lengthSquared()

        let acSpan = (c - a).lengthSquared()
        if acSpan > span
        {
            end  = c
            span = acSpan
        }

        let bcSpan = (c - b).lengthSquared()
        if bcSpan > span
        {
            start = b
            end   = c
            span  = bcSpan
        }

        let direction = end - start
        let offset    = point - start
        if span == 0
        {
            return point.x == start.x and point.y == start.y
        }

        return direction.cross(offset) == 0 and
               offset.dot(direction) >= 0 and
               offset.dot(direction) <= span
    }

    let aCrossBp = (c - b).cross(point - b)
    let bCrossCp = (a - c).cross(point - c)
    let cCrossAp = (b - a).cross(point - a)

    return ((aCrossBp >= 0) and (bCrossCp >= 0) and (cCrossAp >= 0)) or
           ((aCrossBp <= 0) and (bCrossCp <= 0) and (cCrossAp <= 0))
}

// Returns the distance from `point` to the infinite line through `lineStart` and `lineEnd`.
//
// When the two points coincide there is no line, and the distance to `lineStart` is returned.
func distanceFromPointToLine(point, lineStart, lineEnd: Vector2)->f32
{
    // What remains of the offset once its component along the line is removed is perpendicular to it.
    let toPoint   = point - lineStart
    let direction = lineEnd - lineStart
    let scale     = Math.max(Math.abs(direction.x), Math.abs(direction.y))
    if scale == 0
    {
        return toPoint.length()
    }

    let scaledDirection = direction / scale
    let unitDirection   = scaledDirection / sqrt(scaledDirection.lengthSquared())
    return (toPoint - unitDirection * toPoint.dot(unitDirection)).length()
}

// Returns the shortest distance from `point` to the segment from `segmentStart` to `segmentEnd`.
//
// A segment whose ends coincide is treated as the point `segmentStart`.
func distanceFromPointToSegment(point, segmentStart, segmentEnd: Vector2)->f32
{
    let direction = segmentEnd - segmentStart
    if Math.isZeroEpsilon(direction.lengthSquared(), ConstF32.Epsilon * ConstF32.Epsilon)
    {
        return (point - segmentStart).length()
    }

    let fromEnd   = point - segmentEnd
    let fromStart = point - segmentStart

    let endProjection = direction.dot(fromEnd)
    if endProjection > 0
    {
        return fromEnd.length()
    }

    let startProjection = direction.dot(fromStart)
    if startProjection < 0
    {
        return fromStart.length()
    }

    // The projection falls inside the segment: the parallelogram area over the base length is
    // the height.
    return Math.abs(direction.cross(fromStart)) / direction.length()
}

// Returns the closest pair of points between two segments and the distance separating them.
//
// `first` lies on the segment from `firstStart` to `firstEnd`, and `second` on the segment from
// `secondStart` to `secondEnd`. A segment whose ends coincide is treated as a point. When several
// pairs are equally close, as with overlapping parallel segments, one of them is returned.
// @LICENCE: BSL-1.0
// @ORIGIN: Geometric Tools by David Eberly, https://www.geometrictools.com/GTE/Mathematics/DistSegmentSegment.h
// @MODIFIED: Adapted to Swag's two-dimensional vector API.
// @NOTICE: /THIRDPARTY.md#geometric-tools
func closestPointsBetweenSegments(firstStart, firstEnd: Vector2, secondStart, secondEnd: Vector2)->struct { first: Vector2, second: Vector2, distance: f32 }
{
    let p1p0 = firstEnd - firstStart
    let q1q0 = secondEnd - secondStart
    let p0q0 = firstStart - secondStart
    let a    = p1p0.dot(p1p0)
    let b    = p1p0.dot(q1q0)
    let c    = q1q0.dot(q1q0)
    let d    = p1p0.dot(p0q0)
    let e    = q1q0.dot(p0q0)
    let det  = a * c - b * b

    // Handle point-like segments before solving for two segment parameters.
    var result: #returntype
    let epsilonSquared = ConstF32.Epsilon * ConstF32.Epsilon
    if a <= epsilonSquared and c <= epsilonSquared
    {
        result.first    = firstStart
        result.second   = secondStart
        result.distance = (firstStart - secondStart).length()
        return result
    }

    if a <= epsilonSquared
    {
        let t = Math.clamp(e / c, 0_f32, 1_f32)
        result.first    = firstStart
        result.second   = secondStart + t * q1q0
        result.distance = (result.first - result.second).length()
        return result
    }

    if c <= epsilonSquared
    {
        let s = Math.clamp(-d / a, 0_f32, 1_f32)
        result.first    = firstStart + s * p1p0
        result.second   = secondStart
        result.distance = (result.first - result.second).length()
        return result
    }

    // `s` and `t` range from zero to one along the first and second segments. Solve for `s` first,
    // and keep `t` as a fraction so its bounds are tested before dividing.
    var s: f32
    var tNumerator   = e
    var tDenominator = c
    let sNumerator   = b * e - c * d
    if det > 0 and sNumerator > 0
    {
        if sNumerator < det
        {
            s = sNumerator / det
            tNumerator   = a * e - b * d
            tDenominator = det
        }
        else
        {
            s = 1
            tNumerator = b + e
        }
    }

    // Once `t` stops at an end of the second segment, the closest `s` is the clamped projection of
    // that end onto the first one.
    var t: f32
    if tNumerator <= 0
    {
        t = 0
        s = Math.clamp(-d / a, 0_f32, 1_f32)
    }
    else if tNumerator >= tDenominator
    {
        t = 1
        s = Math.clamp((b - d) / a, 0_f32, 1_f32)
    }
    else
    {
        t = tNumerator / tDenominator
    }

    result.first    = firstStart + s * p1p0
    result.second   = secondStart + t * q1q0
    result.distance = (result.first - result.second).length()
    return result
}

// Returns where two infinite lines cross, as a factor along each: the crossing is
// `start + factor * (end - start)` on both lines.
private func lineIntersectionFactors(start0, end0, start1, end1: Vector2, epsilon: f32)->struct { intersects: bool, firstFactor: f32, secondFactor: f32 }
{
    var result: #returntype

    let firstNumerator = (end1.x - start1.x) * (start0.y - start1.y) -
                         (end1.y - start1.y) * (start0.x - start1.x)
    let secondNumerator = (end0.x - start0.x) * (start0.y - start1.y) -
                          (end0.y - start0.y) * (start0.x - start1.x)
    let denominator = (end1.y - start1.y) * (end0.x - start0.x) -
                      (end1.x - start1.x) * (end0.y - start0.y)

    // Parallel or coincident lines have no single crossing.
    if denominator == 0 or Math.abs(denominator) < epsilon
    {
        return result
    }

    result.intersects   = true
    result.firstFactor  = firstNumerator / denominator
    result.secondFactor = secondNumerator / denominator
    return result
}

// Returns the point where the infinite line through `start0` and `end0` crosses the one through `start1` and `end1`.
//
// `intersects` is false, and `point` is zero, when the lines are parallel or coincident. The
// test compares the cross product of the two direction vectors with `epsilon`, so it depends on
// their lengths as well as on the angle between them.
func intersectLines(start0, end0, start1, end1: Vector2, epsilon: f32 = ConstF32.Epsilon)->struct { intersects: bool, point: Vector2 }
{
    var result: #returntype

    let {intersects, firstFactor, secondFactor: _} = lineIntersectionFactors(start0, end0, start1, end1, epsilon)
    if not intersects
    {
        return result
    }

    result.intersects = true
    result.point      = start0 + firstFactor * (end0 - start0)
    return result
}

// Returns the point where the segment from `start0` to `end0` meets the segment from `start1` to `end1`.
//
// `intersects` reports whether the segments meet, and `point` is only meaningful when they do. `epsilon` is the
// tolerance of both the parallelism test and the segment ends, so segments that touch at an end
// intersect. Collinear segments that overlap report one end of their overlap, and a segment whose
// ends coincide is treated as a point.
func intersectSegments(start0, end0, start1, end1: Vector2, epsilon: f32 = ConstF32.Epsilon)->struct { intersects: bool, point: Vector2 }
{
    var result: #returntype

    let r  = end0 - start0
    let s  = end1 - start1
    let qp = start1 - start0

    if Math.abs(r.cross(s)) < epsilon and Math.abs(qp.cross(r)) < epsilon
    {
        let epsilonSq = epsilon * epsilon

        if Math.isZeroEpsilon(r.lengthSquared(), epsilonSq)
        {
            if Math.isZeroEpsilon(s.lengthSquared(), epsilonSq)
            {
                result.intersects = start0.isEqualEpsilon(start1, epsilon)
                result.point      = start0
                return result
            }

            result.intersects = Math.isZeroEpsilon(distanceFromPointToSegment(start0, start1, end1), epsilon)
            result.point      = start0
            return result
        }

        if Math.isZeroEpsilon(s.lengthSquared(), epsilonSq)
        {
            result.intersects = Math.isZeroEpsilon(distanceFromPointToSegment(start1, start0, end0), epsilon)
            result.point      = start1
            return result
        }

        // Compare collinear spans on the axis with the largest direction component.
        var a0, a1, b0, b1: f32
        let useHorizontalAxis = Math.abs(r.x) >= Math.abs(r.y)
        if useHorizontalAxis
        {
            a0 = start0.x
            a1 = end0.x
            b0 = start1.x
            b1 = end1.x
        }
        else
        {
            a0 = start0.y
            a1 = end0.y
            b0 = start1.y
            b1 = end1.y
        }

        let overlapStart = Math.max(Math.min(a0, a1), Math.min(b0, b1))
        let overlapEnd   = Math.min(Math.max(a0, a1), Math.max(b0, b1))
        if overlapStart > overlapEnd + epsilon
        {
            return result
        }

        let denom  = useHorizontalAxis ? r.x : r.y
        let origin = useHorizontalAxis ? start0.x : start0.y
        let t      = (overlapStart - origin) / denom

        result.intersects = true
        result.point      = start0 + r * t
        return result
    }

    let {intersects, firstFactor, secondFactor} = lineIntersectionFactors(start0, end0, start1, end1, epsilon)
    if not intersects
    {
        return result
    }

    if firstFactor < -epsilon or
       firstFactor > 1 + epsilon or
       secondFactor < -epsilon or
       secondFactor > 1 + epsilon
    {
        return result
    }

    result.intersects = true
    result.point      = start0 + firstFactor * (end0 - start0)
    return result
}

// Returns whether `point` lies inside the polygon whose vertices are `polygon`, in order.
//
// The last vertex connects back to the first, and a self-intersecting polygon follows the
// even-odd rule. A point exactly on an edge may land on either side, and an empty polygon
// contains nothing. This is the PNPoly algorithm by W. Randolph Franklin.
func polygonContainsPoint(polygon: Array!{Math.Vector2}, point: Math.Vector2)->bool
{
    if polygon.isEmpty()
    {
        return false
    }

    // A horizontal ray leaving the point crosses the outline an odd number of times exactly
    // when the point is inside, so every crossed edge flips the answer.
    var contains = false
    var previous = polygon.count - 1
    for index in polygon.count
    {
        let vertex         = polygon[index]
        let previousVertex = polygon[previous]
        if (vertex.y > point.y) != (previousVertex.y > point.y)
        {
            let crossingX = (previousVertex.x - vertex.x) * (point.y - vertex.y) /
                            (previousVertex.y - vertex.y) + vertex.x
            if point.x < crossingX
            {
                contains = not contains
            }
        }

        previous = index
    }

    return contains
}

#global #[Swag.StrictSafety]
#global public

using Core.Math, Core

const ClipperScaleCoords = 1000.0_f64     // Scale from floating path pixels to integer Clipper coordinates.
const OffsetReachFloor   = 2.0_f32        // Reach that an offset corner always has, relative to the offset.
const OffsetReachLimit   = 8.0_f32        // Farthest an offset moves a corner, relative to the offset.

// Owns an ordered polygon contour and cached geometric properties.
//
// Call `recompute` after mutating `points` to refresh winding, convexity, length,
// area, and bounds.
struct Polygon
{
    public points: Array!{Vector2}     // Ordered contour vertices in path-space pixels.

    // Everything [[Pixel.Polygon.recompute]] derives from `points`. Change the points and recompute
    // again; writing one of these on its own would describe a contour that is not there.

    public readonly
    {
        isClockwise: bool             // Winding direction after `recompute`.
        isConvex:    bool             // Whether every turn has the same orientation.
        isSimple:    bool             // Whether non-adjacent edges do not intersect.
        area:        f32              // Unsigned enclosed area, in square pixels.
        perimeter:   f32              // Closed-contour perimeter, in pixels.
        minBounds:   Math.Vector2     // Minimum coordinate bound.
        maxBounds:   Math.Vector2     // Maximum coordinate bound.
    }
}

impl Polygon
{
    internal mtd const appendClipperPath(path: *Clipper.ClipperPath)
        where ends path
    {
        var count = .points.count
        if count > 1 and .points[0].distanceSquaredTo(.points[count - 1]) < 0.5 * 0.5
        {
            count -= 1
        }

        // Clipper multiplies the differences of two coordinates in 64 bits.
        const MaxCoord = 1_500_000_000.0_f64
        for pt in .points.toSlice()[until count]
        {
            let x = Math.clamp(pt.x * ClipperScaleCoords, -MaxCoord, MaxCoord)
            let y = Math.clamp(pt.y * ClipperScaleCoords, -MaxCoord, MaxCoord)
            path.add(Clipper.IntPoint{cast(s64, x), cast(s64, y)})
        }
    }

    internal func setupGeneratedPath(path: *LinePath)
    {
        path.adoptGeneratedPolygon()
    }

    // Borrows the address of the point at zero-based index `i`.
    #[Swag.Inline]
    mtd pointAt(i: u64)->*Vector2
    {
        Swag.assert(i < .points.count)
        return ref .points[i]
    }

    // Borrows the address of the point at zero-based index `i`, as read-only.
    #[Swag.Inline]
    mtd const pointAt(i: u64)->*const Vector2
    {
        Swag.assert(i < .points.count)
        return ref .points[i]
    }

    // Reports whether `pt` lies inside the contour, by the even-odd rule.
    //
    // A point exactly on an edge can land on either side; callers that need a stable
    // answer there should not probe boundary points.
    mtd const contains(pt: Vector2)->bool
    {
        let n = .points.count
        if n < 3
        {
            return false
        }

        var inside = false
        var j      = n - 1
        for i in n
        {
            let a = .points[i]
            let b = .points[j]
            if (a.y > pt.y) != (b.y > pt.y)
            {
                let x = a.x + (pt.y - a.y) / (b.y - a.y) * (b.x - a.x)
                if pt.x < x
                {
                    inside = not inside
                }
            }

            j = i
        }

        return inside
    }

    // Returns point `i`, optionally offset along the averaged edge normal.
    mtd const offsetPointAt(i: u64, offset: f32)->Vector2
    {
        Swag.assert(.points.count)
        let points = .points.toSlice()
        if Math.isZeroEpsilon(offset)
        {
            Swag.assert(i < .points.count)
            return points[i]
        }

        var count = .points.count
        if count > 2 and points[0].distanceSquaredTo(points[count - 1]) < 0.5 * 0.5
        {
            count -= 1
        }

        Swag.assert(count)
        let pointIndex = i % count
        if count < 3
        {
            return points[pointIndex]
        }

        let v0 = points[(pointIndex + count - 1) % count]
        let v1 = points[pointIndex]
        let v2 = points[(pointIndex + 1) % count]

        let tmp0 = Vector2.normalizedOrZero(v1 - v0)
        let n0   = tmp0.cross(1)
        let tmp1 = Vector2.normalizedOrZero(v2 - v1)
        let n1   = tmp1.cross(1)

        let vva1 = v1 + n0
        let vva0 = v0 + n0
        let vvb1 = v2 + n1
        let vvb0 = v1 + n1
        let {intersects, point: intersectionPoint} = Geometry.intersectLines(vva0, vva1, vvb0, vvb1)

        var result: #returntype = v1
        if intersects
        {
            result += ((intersectionPoint - v1) * offset)
        }
        else
        {
            let n = Vector2.normalizedOrZero(n0 + n1)
            result += (n * offset)
        }

        return result
    }

    // Fills `target` with the unit-offset direction of every point of the contour, in order.
    //
    // This answers what [[Pixel.Polygon.offsetPointAt]] answers for offset one, for every point
    // at once. Asking point by point makes a ring pay for the closed-ring test, and for both of
    // its edge normals, once per point — and every edge normal is shared by the two points it
    // joins, so a contour normalizes each of its edges twice. Here each edge is normalized once
    // and read by both of its ends.
    //
    // A direction reaches no farther than 'OffsetReachLimit', and less between short edges: the
    // exact corner of a needle lies so far away that a detail smaller than a pixel would otherwise
    // be filled over many of them.
    internal mtd const fillOffsetDirections(target: *Array!{Vector2})
        where ends target
    {
        target.clear()
        if .points.isEmpty()
        {
            return
        }

        let points = .points.toSlice()
        var count  = .points.count
        if count > 1 and points[0].distanceSquaredTo(points[count - 1]) < 0.5 * 0.5
        {
            count -= 1
        }

        target.reserve(.points.count)
        if count < 3
        {
            for i in .points.count
            {
                target.add(points[i % count] - points[i])
            }

            return
        }

        // Normal of the edge leaving each point, which is the incoming normal of the next.
        var normals: Array!{Vector2}
        normals.reserve(count)
        for i in count
        {
            let next = i + 1 == count ? 0 : i + 1
            normals.add(Vector2.normalizedOrZero(points[next] - points[i]).cross(1))
        }

        let edgeNormals = normals.toSlice()
        for i in .points.count
        {
            let pointIndex = i % count
            let previous   = pointIndex == 0 ? count - 1 : pointIndex - 1
            let n0         = edgeNormals[previous]
            let n1         = edgeNormals[pointIndex]
            let v0         = points[previous]
            let v1         = points[pointIndex]
            let v2         = points[pointIndex + 1 == count ? 0 : pointIndex + 1]

            // Rebuilt the way the per-point answer builds it, down to landing on the point and
            // stepping away from it again, so that a contour offset in one pass and a contour
            // offset point by point stay the same geometry to the last bit.
            let {intersects, point: intersectionPoint} = Geometry.intersectLines(v0 + n0, v1 + n0, v1 + n1, v2 + n1)
            var offsetPoint: Vector2 = v1
            if intersects
            {
                offsetPoint += (intersectionPoint - v1) * 1
            }
            else
            {
                offsetPoint += Vector2.normalizedOrZero(n0 + n1) * 1
            }

            var direction = offsetPoint - v1
            let reach     = direction.lengthSquared()
            if reach > OffsetReachFloor * OffsetReachFloor
            {
                let shortest = Math.sqrt(Math.min(v0.distanceSquaredTo(v1), v1.distanceSquaredTo(v2)))
                let limit    = Math.clamp(shortest * 2, OffsetReachFloor, OffsetReachLimit)
                if reach > limit * limit
                {
                    direction *= limit / Math.sqrt(reach)
                }
            }

            target.add(v1 + direction - points[i])
        }
    }

    // Inserts points so that no edge is longer than `maxDistance`.
    //
    // With `closed`, the edge from the last point back to the first is subdivided too. Call
    // [[Pixel.Polygon.recompute]] afterwards.
    mtd subdivideEdges(maxDistance: f32, closed: bool = true)
        where ends .points
    {
        Swag.assert(maxDistance > 0)
        if .points.count < 2
        {
            return
        }

        var i = 0_u64
        while i < (closed ? .points.count : .points.count - 1)
        {
            defer i += 1
            var v      = .points[(i + 1) % .points.count] - .points[i]
            let d      = v.length()
            var divide = cast(s32, (d / maxDistance))
            if divide > 0
            {
                v /= cast(f32, (divide + 1))
                while divide > 0
                {
                    let np = .points[i] + v
                    .points.insertAt(i + 1, np)
                    divide -= 1
                    i      += 1
                }
            }
        }
    }

    // Declares the winding direction of this contour without recomputing it.
    //
    // The fill passes build contours whose orientation they already know, so they state it
    // instead of paying for a `recompute` that would only confirm it.
    internal mtd assumeClockwise(value: bool)
    {
        .isClockwise = value
    }

    // Removes every point and resets the derived properties.
    mtd clear()
        where ends .points
    {
        .area        = 0
        .isClockwise = false
        .isConvex    = true
        .isSimple    = true
        .perimeter   = 0
        .minBounds   = {}
        .maxBounds   = {}
        .points.clear()
    }

    // Appends a point; call [[Pixel.Polygon.recompute]] once the contour is complete.
    mtd add(v: Vector2)
        where ends .points
    {
        .points.add(v)
    }

    // Rings up to this many points are tested pair by pair; past it the spatial grid pays for
    // itself. It also sizes the on-stack box table of that test.
    private const SmallRingLimit = 48_u64

    // How far outside a segment the intersection test still reports a meeting.
    private const IntersectTolerance = 0.01_f32

    // One segment's bounds, already widened by everything the tolerance allows.
    private struct SegmentBox
    {
        minX, minY, maxX, maxY: f32
    }

    // Returns the widened bounds of one segment.
    //
    // The tolerance lets the reported crossing sit `IntersectTolerance` of the segment's length
    // past either end, and lets a degenerate segment count as met from that absolute distance,
    // so both slacks are added: the Manhattan length is an upper bound of the true one and costs
    // no square root.
    #[Swag.Inline]
    private func segmentBox(a, b: Vector2)->SegmentBox
    {
        let margin = IntersectTolerance * (Math.abs(b.x - a.x) + Math.abs(b.y - a.y) + 1)
        var result: #returntype
        result.minX = Math.min(a.x, b.x) - margin
        result.minY = Math.min(a.y, b.y) - margin
        result.maxX = Math.max(a.x, b.x) + margin
        result.maxY = Math.max(a.y, b.y) + margin
        return result
    }

    #[Swag.Inline]
    private func boxesAreApart(a, b: SegmentBox)->bool => a.maxX < b.minX or b.maxX < a.minX or a.maxY < b.minY or b.maxY < a.minY

    private mtd computeIsSimple(count: u64)->bool
    {
        if count < 4
        {
            return true
        }

        // Small rings: the brute-force all-pairs test is cheaper than building a grid
        // (no allocation), and stays exact. The O(n^2) cost is negligible here.
        if count <= SmallRingLimit
        {
            // Almost every pair of a ring is far apart, and deciding that from two boxes costs
            // four comparisons where the segment test costs a division and two cross products.
            // The boxes are widened by the slack the tolerance grants — the crossing may sit up
            // to `IntersectTolerance` of a segment's own length past its end, and a degenerate
            // edge counts as met from that distance away — so a pair the full test would accept
            // is never rejected here.
            var boxes: [SmallRingLimit] SegmentBox
            for i in count
            {
                let nextI = (i + 1) % count
                boxes[i] = segmentBox(.points[i], .points[nextI])
            }

            for i in count
            {
                let nextI = (i + 1) % count
                let a0    = .points[i]
                let a1    = .points[nextI]
                if a0.isEqualEpsilon(a1)
                {
                    continue
                }

                let boxI = boxes[i]
                var j    = i + 1
                while j < count
                {
                    defer j += 1
                    let nextJ = (j + 1) % count
                    if nextI == j or nextJ == i
                    {
                        continue
                    }

                    if boxesAreApart(boxI, boxes[j])
                    {
                        continue
                    }

                    let b0 = .points[j]
                    let b1 = .points[nextJ]
                    if b0.isEqualEpsilon(b1)
                    {
                        continue
                    }

                    if Geometry.intersectSegments(a0, a1, b0, b1, IntersectTolerance).intersects
                    {
                        return false
                    }
                }
            }

            return true
        }

        // Self-intersection test via a uniform spatial grid over the polygon bbox.
        // Each edge is registered in every cell its tolerance-widened bounding box
        // overlaps and tested only against edges already present in those cells. Two
        // edges accepted by the segment tolerance therefore share a cell, so no pair is missed,
        // while for the dense, short edges produced by flattening this runs in ~O(n)
        // instead of the O(n^2) brute-force all-pairs test. That test dominated the
        // entire vector pipeline (it runs in every non-convex path flatten).
        // `minBounds` and `maxBounds` are already filled by the `recompute` loop.
        var res = cast(s32, Math.sqrt(cast(f32, count)))
        res = Math.clamp(res, 1, 1024)

        let w     = .maxBounds.x - .minBounds.x
        let h     = .maxBounds.y - .minBounds.y
        let invCw = w > Math.ConstF32.Epsilon ? cast(f32, res) / w : 0_f32
        let invCh = h > Math.ConstF32.Epsilon ? cast(f32, res) / h : 0_f32

        // The cells are chained through two flat arrays rather than owning a list each: a grid
        // sized to the contour would otherwise allocate once per cell and once more per cell that
        // receives an edge, which costs more than the test it accelerates. A link is a slot index
        // biased by one so that the zero a fresh cell starts at reads as an empty cell. The chain
        // hands edges back newest-first, which the test does not care about: it answers whether
        // any pair crosses, not which.
        var cellHead: Array!{u32}
        var slotEdge: Array!{u32}
        var slotNext: Array!{u32}
        cellHead.resize(cast(u64, res) * cast(u64, res))
        slotEdge.reserve(count)
        slotNext.reserve(count)

        for i in count
        {
            let nextI = (i + 1) % count
            let a0    = .points[i]
            let a1    = .points[nextI]
            if a0.isEqualEpsilon(a1)
            {
                continue
            }

            let bounds = segmentBox(a0, a1)
            let cx0    = Math.clamp(cast(s32, ((bounds.minX - .minBounds.x) * invCw)), 0, res - 1)
            let cx1    = Math.clamp(cast(s32, ((bounds.maxX - .minBounds.x) * invCw)), 0, res - 1)
            let cy0    = Math.clamp(cast(s32, ((bounds.minY - .minBounds.y) * invCh)), 0, res - 1)
            let cy1    = Math.clamp(cast(s32, ((bounds.maxY - .minBounds.y) * invCh)), 0, res - 1)

            // Test against edges already registered in any cell this edge overlaps.
            for cy in cy0 to cy1
            {
                for cx in cx0 to cx1
                {
                    var link = cellHead[cast(u64, (cy * res + cx))]
                    while link
                    {
                        let j = cast(u64, slotEdge[link - 1])
                        link = slotNext[link - 1]
                        let nextJ = (j + 1) % count
                        if nextI == j or nextJ == i
                        {
                            continue
                        }

                        let b0 = .points[j]
                        let b1 = .points[nextJ]
                        if b0.isEqualEpsilon(b1)
                        {
                            continue
                        }

                        if Geometry.intersectSegments(a0, a1, b0, b1, 0.01).intersects
                        {
                            return false
                        }
                    }
                }
            }

            // Register this edge in every overlapped cell.
            for cy in cy0 to cy1
            {
                for cx in cx0 to cx1
                {
                    let cell = cast(u64, (cy * res + cx))
                    slotEdge.add(cast(u32, i))
                    slotNext.add(cellHead[cell])
                    cellHead[cell] = cast(u32, slotEdge.count)
                }
            }
        }

        return true
    }

    // Moves every point by `value` along its averaged edge normal, then recomputes.
    //
    // This is fast but approximate: sharp corners and large offsets can make the contour
    // self-intersect. The overload taking a [[Pixel.JoinStyle]] computes an exact offset.
    mtd offset(value: f32)
        where ends .points
    {
        if Math.isZeroEpsilon(value)
        {
            return
        }

        if .points.isEmpty()
        {
            return
        }

        var copy: Array!{Vector2}
        copy.reserve(.points.count)

        for i in .points.count
        {
            copy.add(.offsetPointAt(i, value))
        }

        .points = #move copy
        .recompute()
    }

    internal mtd storeClipperResult(res: Clipper.ClipperPath)
        where ends .points
    {
        .clear()
        if not res.count
        {
            return
        }

        for pt in res
        {
            let vec = Math.Vector2{cast(f32, (pt.x / ClipperScaleCoords)), cast(f32, (pt.y / ClipperScaleCoords))}
            .add(vec)
        }

        // Closed path needs last point to be the same as the first one; copy it out
        // before 'add' can reallocate the buffer it points into.
        let v0 = deref .pointAt(0)
        .add(v0)

        // Clipper output contours never self-intersect, so the O(n^2) simplicity
        // test in `recompute` is redundant here.
        .recompute(knownSimple: true)
    }

    internal mtd addOffsetInputs(off: *Clipper.Offset, joinType: Clipper.JoinType)
        where ends off
    {
        if .isSimple
        {
            var path: Clipper.ClipperPath
            .appendClipperPath(ref path)
            off.addPath(path, joinType)
        }
        else
        {
            // Offset cleaned contours only when the polygon is known to be
            // non-simple. Cleaning simple glyph outlines first can fragment
            // inner contours into many tiny loops.
            var paths: Clipper.ClipperPaths
            .cleanInto(ref paths)
            for path in paths
            {
                off.addPath(path, joinType)
            }
        }
    }

    private mtd offsetInto(res: *Clipper.ClipperPaths, value: f32, joinStyle: JoinStyle, toler: f32)
    {
        if Math.isZeroEpsilon(value)
        {
            return
        }

        if not .points.count
        {
            return
        }

        var joinType: Clipper.JoinType
        switch joinStyle
        {
        case .Round:              joinType = .Round
        case .None, .Bevel:       joinType = .Square
        case .Miter, .MiterBevel: joinType = .Miter
        }

        var off: Clipper.Offset
        off.arcTolerance = toler * ClipperScaleCoords
        .addOffsetInputs(ref off, joinType)

        // Compute
        off.execute(res, cast(f64, (value * ClipperScaleCoords)))
    }

    // Replaces the contour with its exact offset by `value`, joining corners with `joinStyle`.
    //
    // `toler` is the round-join approximation tolerance, in pixels. Only the first resulting
    // contour is kept; [[Pixel.Polygon.offsetPaths]] returns all of them.
    mtd offset(value: f32, joinStyle: JoinStyle, toler: f32 = 0.5)
        where ends .points
    {
        var res: Clipper.ClipperPaths

        .offsetInto(ref res, value, joinStyle, toler)
        .clear()
        if res.count
        {
            .storeClipperResult(res[0])
        }
    }

    // Returns every contour of the exact offset by `value`, joining corners with `joinStyle`.
    //
    // `tolerance` is the round-join approximation tolerance, in pixels.
    mtd offsetPaths(value: f32, joinStyle: JoinStyle, tolerance: f32 = 0.5)->LinePathList
    {
        var result: #returntype

        // A zero offset has no Clipper solution because offsetInto intentionally short-circuits.
        // This API returns contours, so preserve the source as a generated closed path instead
        // of turning an identity operation into an empty list.
        if Math.isZeroEpsilon(value)
        {
            if .points.isEmpty()
            {
                return result
            }

            let np = result.newPath()
            for point in .points
            {
                np.polygon.add(point)
            }

            np.polygon.recompute(knownSimple: .isSimple)
            setupGeneratedPath(np)
            result.setBounds(np.minBounds, np.maxBounds)
            return result
        }

        var res: Clipper.ClipperPaths
        .offsetInto(ref res, value, joinStyle, tolerance)

        for p, i in res
        {
            let np = result.newPath()
            np.polygon.storeClipperResult(p)
            setupGeneratedPath(np)
            if i == 0
            {
                result.setBounds(np.minBounds, np.maxBounds)
            }
            else
            {
                result.setBounds(Vector2.min(result.minBounds, np.minBounds), Vector2.max(result.maxBounds, np.maxBounds))
            }
        }

        return result
    }

    private mtd cleanInto(res: *Clipper.ClipperPaths)
    {
        if .points.isEmpty()
        {
            return
        }

        var trf: Clipper.Transform
        trf.strictSimple  = true
        trf.reverseOutput = not .isClockwise

        // Register path
        var path: Clipper.ClipperPath
        .appendClipperPath(ref path)
        trf.addPath(ref path, .Subject)

        // Compute
        trf.execute(.Union, res, .NonZero, .NonZero)
    }

    // Replaces the contour with its simple, self-intersection-free form.
    //
    // Only the first resulting contour is kept; [[Pixel.Polygon.cleanedPaths]] returns all of
    // them.
    mtd clean()
        where ends .points
    {
        var res: Clipper.ClipperPaths
        .cleanInto(ref res)
        .clear()
        if res.count
        {
            .storeClipperResult(res[0])
        }
    }

    // Returns the simple, self-intersection-free contours of this polygon.
    //
    // Outer contours keep the winding of the source. An anticlockwise source yields only its
    // first contour.
    mtd cleanedPaths()->LinePathList
    {
        var result: #returntype

        var res: Clipper.ClipperPaths
        .cleanInto(ref res)

        for p, i in res
        {
            let np = result.newPath()
            np.polygon.storeClipperResult(p)
            setupGeneratedPath(np)
            if i == 0
            {
                result.setBounds(np.minBounds, np.maxBounds)
            }
            else
            {
                result.setBounds(Vector2.min(result.minBounds, np.minBounds), Vector2.max(result.maxBounds, np.maxBounds))
            }

            if not .isClockwise
            {
                break
            }
        }

        return result
    }

    // Computes the polygon's cached geometric properties.
    //
    // Call this after adding all points. `knownSimple` lets a caller that already guarantees
    // the polygon does not self-intersect, such as the output of a Clipper union, clean, or
    // offset, skip the self-intersection test, which otherwise dominates the cost for large
    // contours.
    mtd recompute(knownSimple = false)
    {
        .area        = 0
        .isClockwise = false
        .isConvex    = true
        .isSimple    = true
        .perimeter   = 0
        .minBounds   = {}
        .maxBounds   = {}

        if .points.isEmpty()
        {
            return
        }

        var count = .points.count

        // A two-point contour can be a visible stroke at any zoom. Only a longer
        // contour can have a redundant closing vertex.
        if count > 2 and .points[0].distanceSquaredTo(.points[count - 1]) < 0.5 * 0.5
        {
            count -= 1
        }

        .minBounds = .points[0]
        .maxBounds = .points[0]
        if count == 1
        {
            return
        }

        // The ring is walked with rolling indices rather than by taking `i + 1` and `i + 2`
        // modulo the count: two integer divisions per point cost more than everything else
        // this loop does, and a contour is walked on every flatten of every widget.
        let points          = .points.toSlice()
        var signedTwiceArea = 0_f32
        var firstTurnSign   = 0_f32
        var convexTurnAngle = 0_f32
        var next            = 1_u64
        var afterNext       = count > 2 ? 2_u64 : 2 - count

        // The bounds are a per-lane minimum and maximum over the same coordinates the walk
        // below reads, and neither depends on the order the points arrive in, so they are taken
        // two points at a time and folded once at the end. The perimeter and the signed area do
        // depend on that order — the sign of the area decides the winding direction — so they
        // stay in the sequential walk, added exactly as they were.
        let coords    = Slice.asBytes(points)
        var packedMin = Slice.loadAt!{Simd.F32x4}(coords, 0)
        var packedMax = packedMin
        var pair      = 0_u64
        while pair + 2 <= count
        {
            let packed = Slice.loadAt!{Simd.F32x4}(coords, pair * #sizeof(Vector2))
            packedMin = Math.min(packedMin, packed)
            packedMax = Math.max(packedMax, packed)
            pair      += 2
        }

        .minBounds = Vector2{Math.min(packedMin[0], packedMin[2]), Math.min(packedMin[1], packedMin[3])}
        .maxBounds = Vector2{Math.max(packedMax[0], packedMax[2]), Math.max(packedMax[1], packedMax[3])}
        if pair < count
        {
            .minBounds = Vector2.min(.minBounds, points[pair])
            .maxBounds = Vector2.max(.maxBounds, points[pair])
        }

        for i in count
        {
            let current   = points[i]
            let nextPoint = points[next]
            .perimeter      += current.distanceTo(nextPoint)
            signedTwiceArea += current.x * nextPoint.y - nextPoint.x * current.y

            if count >= 3
            {
                let incoming = nextPoint - current
                let outgoing = points[afterNext] - nextPoint
                let turn     = incoming.cross(outgoing)
                if not Math.isZeroEpsilon(turn)
                {
                    if Math.isZeroEpsilon(firstTurnSign)
                    {
                        firstTurnSign = Math.sign(turn)
                    }
                    else if Math.sign(turn) != firstTurnSign
                    {
                        .isConvex = false
                    }
                }

                if .isConvex
                {
                    convexTurnAngle += Math.atan2(turn, incoming.dot(outgoing))
                }
            }

            next      = next + 1 == count ? 0 : next + 1
            afterNext = afterNext + 1 == count ? 0 : afterNext + 1
        }

        .area        = Math.abs(signedTwiceArea) * 0.5
        .isClockwise = count >= 3 and signedTwiceArea >= 0

        // A self-crossing star can turn in the same direction at every vertex while winding
        // around the center more than once. It is locally convex but not a convex polygon, so
        // bound the total turn before trusting the fast path. A simple convex ring turns once.
        if .isConvex and Math.abs(convexTurnAngle) > Math.ConstF32.TwoPi * 1.5
        {
            .isConvex = false
        }

        // A genuinely convex polygon cannot self-intersect. Clipper's known-simple outputs
        // can skip the spatial test even when they are concave.
        if knownSimple or .isConvex
        {
            .isSimple = true
        }
        else
        {
            .isSimple = .computeIsSimple(count)
        }
    }
}

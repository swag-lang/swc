#global #[Swag.StrictSafety]
using Swag, Core, Core.Math

// Direct stress tests for the poly2tri sweep-line triangulation, independent of
// the painter. A simple closed polygon with N vertices triangulates into N-2
// triangles. Regression guard for the edgeIndex() bug, where a constrained-edge
// side test asserted instead of returning -1, so any polygon with at least four vertices crashed.

// Triangulate a closed simple polygon and return the triangle count.
func triCount(pts: [..] Vector2)->u64
{
    var poly: Pixel.Polygon
    for p in pts
    {
        poly.add(p)
    }

    let first = pts[0]
    poly.add(first)     // close the ring
    poly.recompute()

    var tess: Pixel.Poly2Tri.Tessellate
    tess.addPolyLine(poly)
    tess.triangulate()
    let res = tess.takeResult()
    let n   = res.triangleCount()
    tess.clear()
    return n
}

#test
{
    // Collinear subdivisions on the far edge cross the pairwise/grid threshold without
    // changing this concave contour or its near-endpoint intersection.
    var small: Pixel.Polygon
    small.add({0, 0})
    small.add({14.28, 0})
    small.add({14.285715, -1})
    small.add({14.285715, 1})
    small.add({100, 1})
    small.add({100, 10})
    small.add({0, 10})
    small.recompute()

    var large: Pixel.Polygon
    large.add({0, 0})
    large.add({14.28, 0})
    large.add({14.285715, -1})
    large.add({14.285715, 1})
    large.add({100, 1})
    large.add({100, 10})
    for i in 1 until 44
    {
        large.add({100 * (1 - cast(f32, i) / 44), 10})
    }

    large.add({0, 10})
    large.recompute()

    Swag.require(small.points.count == 7 and large.points.count == 50)
    Swag.require(small.minBounds == large.minBounds and small.maxBounds == large.maxBounds)
    Swag.require(Math.isEqualEpsilon(small.area, large.area, 0.001))
    Swag.require(not small.isSimple and not large.isSimple)
}

// Cached geometry is identical whether the caller stores a conventional contour
// or repeats the first point as an explicit closing vertex.
#test
{
    var open: Pixel.Polygon
    open.add({0, 0})
    open.add({4, 0})
    open.add({0, 3})
    open.recompute()

    Swag.require(Math.isEqualEpsilon(open.area, 6, 0.001))
    Swag.require(Math.isEqualEpsilon(open.perimeter, 12, 0.001))
    Swag.require(open.minBounds == Math.Vector2{0, 0})
    Swag.require(open.maxBounds == Math.Vector2{4, 3})
    Swag.require(open.isClockwise)
    Swag.require(open.isConvex)
    Swag.require(open.isSimple)

    var explicitlyClosed = open
    let closingPoint     = explicitlyClosed.points[0]
    explicitlyClosed.add(closingPoint)
    explicitlyClosed.recompute()

    Swag.require(Math.isEqualEpsilon(explicitlyClosed.area, open.area, 0.001))
    Swag.require(Math.isEqualEpsilon(explicitlyClosed.perimeter, open.perimeter, 0.001))
    Swag.require(explicitlyClosed.minBounds == open.minBounds)
    Swag.require(explicitlyClosed.maxBounds == open.maxBounds)
}

// Degenerate contours remain well-defined and never inherit stale cached bounds.
#test
{
    var poly: Pixel.Polygon
    poly.add({7, 9})
    poly.recompute()
    Swag.require(poly.area == 0)
    Swag.require(poly.perimeter == 0)
    Swag.require(poly.minBounds == Math.Vector2{7, 9})
    Swag.require(poly.maxBounds == Math.Vector2{7, 9})

    poly.clear()
    poly.recompute()
    Swag.require(poly.minBounds == Math.Vector2{})
    Swag.require(poly.maxBounds == Math.Vector2{})
}

// Regular convex N-gon centered at (cx,cy).
func makeNgon(cx, cy, radius: f32, count: s32)->Array!{Math.Vector2}
{
    var result: #returntype
    for i in count
    {
        let a = cast(f32, i) * (Math.ConstF32.TwoPi / cast(f32, count))
        result.add(Math.Vector2{cx + Math.cos(a) * radius, cy + Math.sin(a) * radius})
    }

    return result
}

// Convex polygons: a simple ring of N vertices yields N-2 triangles.
#test
{
    for n in 3 until 13
    {
        let poly = makeNgon(100, 100, 60, n)
        Swag.require(triCount(poly[to]) == cast(u64, (n - 2)))
    }
}

// Axis-aligned quad and triangle.
#test
{
    var tri  = [Math.Vector2{0, 0}, Math.Vector2{100, 0}, Math.Vector2{50, 100}]
    var quad = [Math.Vector2{0, 0}, Math.Vector2{100, 0}, Math.Vector2{100, 100}, Math.Vector2{0, 100}]

    Swag.require(triCount(tri) == 1)
    Swag.require(triCount(quad) == 2)
}

// Concave polygons: still N-2 triangles for a simple ring.
#test
{
    // Concave dart (4 vertices)
    var dart = [Math.Vector2{0, 0}, Math.Vector2{50, 30}, Math.Vector2{100, 0}, Math.Vector2{50, 100}]
    Swag.require(triCount(dart) == 2)

    // L-shape (6 vertices)
    var lshape = [
        Math.Vector2{0, 0}, Math.Vector2{60, 0}, Math.Vector2{60, 20},
        Math.Vector2{20, 20}, Math.Vector2{20, 60}, Math.Vector2{0, 60}]
    Swag.require(triCount(lshape) == 4)

    // Plus / cross (12 vertices). Coordinates are deliberately irregular: a
    // perfectly axis-aligned cross makes several vertices share an x/y during the
    // sweep, which is a known degeneracy of the poly2tri algorithm (collinear
    // points are not supported) and unrelated to path construction.
    var plus = [
        Math.Vector2{21, 1}, Math.Vector2{41, 2}, Math.Vector2{43, 21}, Math.Vector2{61, 23},
        Math.Vector2{62, 41}, Math.Vector2{43, 43}, Math.Vector2{41, 61}, Math.Vector2{22, 62},
        Math.Vector2{21, 43}, Math.Vector2{2, 41}, Math.Vector2{1, 22}, Math.Vector2{19, 19}]
    Swag.require(triCount(plus) == 10)
}

// Star polygons (non-convex, many concavities) with 3..10 branches.
#test
{
    for b in 3 until 11
    {
        var pts: Array!{Vector2}
        let total = b * 2
        for i in total
        {
            var r = 25_f32
            if (i & 1) == 0
            {
                r = 60
            }

            let a = cast(f32, i) * (Math.ConstF32.TwoPi / cast(f32, total))
            pts.add(Math.Vector2{100 + Math.cos(a) * r, 100 + Math.sin(a) * r})
        }

        // A 2b-vertex simple star ring -> 2b-2 triangles.
        Swag.require(triCount(pts[to]) == cast(u64, (total - 2)))
    }
}

// Triangulates one closed ring twice: once through 'reused', which has already run, and once
// through a tessellator that never has.
func assertRecycledMatchesFresh(reused: *Pixel.Poly2Tri.Tessellate, pts: [..] Vector2)
    where ends reused.edges
    where ends reused.nodes
    where ends reused.order
    where ends reused.points
    where ends reused.triIndices
    where ends reused.triangles
{
    var poly: Pixel.Polygon
    for pt in pts
    {
        poly.add(pt)
    }

    poly.add(pts[0])
    poly.recompute()

    reused.addPolyLine(poly)
    reused.triangulate()
    let recycled = reused.takeResult()
    reused.clear()

    var fresh: Pixel.Poly2Tri.Tessellate
    fresh.addPolyLine(poly)
    fresh.triangulate()
    let expected = fresh.takeResult()

    Swag.require(recycled.vertices.count == expected.vertices.count)
    for index in recycled.vertices.count
    {
        Swag.require(recycled.vertices[index] == expected.vertices[index])
    }
}

// One tessellator serves every fill of a frame, and it recycles its points, edges and triangles
// from one tessellation to the next rather than returning them to the allocator. A recycled
// object still carrying anything of the shape before it would corrupt the sweep, so a reused
// tessellator has to answer exactly what a fresh one answers, run after run.
#test
{
    let ngon   = makeNgon(100, 100, 60, 7)
    var dart   = [Math.Vector2{0, 0}, Math.Vector2{50, 30}, Math.Vector2{100, 0}, Math.Vector2{50, 100}]
    var lshape = [
        Math.Vector2{0, 0}, Math.Vector2{60, 0}, Math.Vector2{60, 20},
        Math.Vector2{20, 20}, Math.Vector2{20, 60}, Math.Vector2{0, 60}]

    var reused: Pixel.Poly2Tri.Tessellate
    for _ in 3
    {
        assertRecycledMatchesFresh(ref reused, ngon[to])
        assertRecycledMatchesFresh(ref reused, dart)
        assertRecycledMatchesFresh(ref reused, lshape)
    }
}

// Two rings that share a vertex, which is what a glyph with touching counters hands the sweep.
// The tessellator cannot represent one vertex carrying two constraints, so it separates the
// repeated point; the coincidence index it uses to find repeats must terminate, and must find
// the same repeats a full scan of the point set would.
#test
{
    var tess: Pixel.Poly2Tri.Tessellate

    func ringAt(cx, cy, radius: f32, count: s32)->Pixel.Polygon
    {
        var result: #returntype
        for i in count
        {
            let a = cast(f32, i) * (Math.ConstF32.TwoPi / cast(f32, count))
            result.add(Math.Vector2{cx + Math.cos(a) * radius, cy + Math.sin(a) * radius})
        }

        result.add(result.points[0])
        result.recompute()
        return result
    }

    // Both rings carry the point (0, 0) exactly, plus a run of vertices repeated inside one ring.
    var left: Pixel.Polygon
    left.add({0, 0})
    left.add({-40, -20})
    left.add({-40, 20})
    left.add({-40, 20})
    left.add({0, 0})
    left.recompute()

    var right: Pixel.Polygon
    right.add({0, 0})
    right.add({40, 20})
    right.add({40, -20})
    right.add({0, 0})
    right.recompute()

    tess.addPolyLine(left)
    tess.addPolyLine(right)
    tess.addPolyLine(ringAt(0, 200, 30, 12))
    tess.triangulate()
    let result = tess.takeResult()
    Swag.require(result.triangleCount() != 0)
    tess.clear()
}

// Registering a border point by point reaches the same public tessellation path as addPolyLine.
#test
{
    var tess: Pixel.Poly2Tri.Tessellate
    tess.startPolyLine()
    tess.addPoint({0, 0})
    tess.addPoint({4, 0})
    tess.addPoint({0, 3})
    tess.endPolyLine()
    tess.triangulate()

    let result = tess.takeResult()
    Swag.require(result.triangleCount() == 1)
    tess.clear()
}

// Poly2Tri accepts Polygon's implicit closure and ignores borders that cannot enclose an area.
#test
{
    var empty: Pixel.Polygon

    var short: Pixel.Polygon
    short.add({0, 0})
    short.add({4, 0})

    var collinear: Pixel.Polygon
    collinear.add({0, 0})
    collinear.add({2, 0})
    collinear.add({4, 0})

    var open: Pixel.Polygon
    open.add({0, 0})
    open.add({4, 0})
    open.add({0, 3})

    var tess: Pixel.Poly2Tri.Tessellate
    tess.addPolyLine(empty)
    tess.addPolyLine(short)
    tess.addPolyLine(collinear)
    tess.addPolyLine(open)
    tess.triangulate()

    let result = tess.takeResult()
    Swag.require(result.triangleCount() == 1)
}

// The fallback keeps the hole empty and joins the same edges across unrelated heights.
#test
{
    var contours: Pixel.LinePathList
    contours.newPath().setRectCornersRaw(0, 0, 10, 10)
    let hole = contours.newPath()
    hole.start(3, 3)
    hole.lineTo(3, 7)
    hole.lineTo(7, 7)
    hole.lineTo(7, 3)
    hole.close()
    contours.newPath().setRectCornersRaw(15, 2, 17, 8)
    contours.flatten()

    var filled: Pixel.LinePath
    let source = FillContours{list: ref contours}
    Pixel.tessellateFillSlabs(ref filled, ref source, [0_u64, 1_u64, 2_u64], outward: 1)
    let triangles = filled.triangles.vertices.toSlice()
    Swag.require(triangles.count == 30)
    Swag.require(filled.triangleOffsets.count == triangles.count)
    var area: f32
    for i in triangles.count / 3
    {
        let a        = triangles[i * 3]
        let b        = triangles[i * 3 + 1]
        let c        = triangles[i * 3 + 2]
        let centroid = (a + b + c) / 3
        Swag.require(centroid.x <= 3 or centroid.x >= 7 or centroid.y <= 3 or centroid.y >= 7)
        area += (b - a).cross(c - a) * 0.5
    }

    Swag.require(Math.isEqualEpsilon(area, 96, 0.001))
}

using Core, Core.Math

// Selects how a path made of several contours decides which regions it encloses.
//
// Both rules count how many times the contours wind around a point, and differ only in what
// they conclude from that count. Neither depends on the direction a contour happens to run,
// which is what separates them from the convention [[Pixel.Painter.fillPath]] reads without
// a rule.
public enum PathFillRule
{
    NonZero     // Inside wherever the winding count is not zero.
    EvenOdd     // Inside wherever the winding count is odd.
}

// Describes one path and its winding rule in a clipping intersection.
public struct ClippingPath
{
    public
    {
        late path: *LinePathList     // Contours in the painter's current path space.
        rule:      PathFillRule      // Rule used to determine the inside of those contours.
    }
}

// Identifies one contour point by its exact coordinates. The tessellator copies the points it is
// given, so the two bit patterns are the same value and not merely a close one.
private func contourPointKey(point: Vector2)->u64 => cast(u64, cast #bit(u32, point.x)) << 32 | cast(u64, cast #bit(u32, point.y))

// One region a fill triangulates as a unit, as a range of a companion contour array.
struct FillRegion
{
    flush: u64     // Index of the contour holding the region's tessellation.
    first: u64     // Index of the region's first contour.
    count: u64     // Contours the region is made of.
}

// The share of a pixel below which a region is not drawn.
// The contours that a region is made of: those of a list, or one path alone, which no list owns.
internal struct FillContours
{
    #[Swag.View]
    list: maybe *LinePathList
    #[Swag.View]
    alone: maybe *LinePath
}

impl FillContours
{
    // Returns the contour at `index`, which is not read for a path alone.
    mtd const at(index: u64)->*LinePath
        where result from .list or .alone => .list ? .list.atMutable(index) : unwrap .alone
}

private const MinVisibleArea = 1.0 / 512

// Groups the contours of a fill-prepared list into the regions a fill triangulates.
//
// A region is one outer contour and the holes that follow it: a new one opens at a contour
// winding the other way, or at a change of group. Its tessellation is cached on the last contour
// that contributes to it, identified by its index in the source list. Scratch arrays keep only
// indices and never retain borrowed paths after the operation. A contour of fewer
// than three points bounds nothing and joins no region, but still closes the one before it.
internal func fillRegions(pathList: *LinePathList, contours: *Array!{u64}, regions: *Array!{FillRegion})
    where ends contours
    where ends regions
{
    contours.clear()
    regions.clear()

    var serial   = 0
    var first    = 0_u64
    var flush    = 0_u64
    var hasFlush = false

    for ref owner, pathIndex in pathList.paths
    {
        let p = owner.get()
        if (p.polygon.isClockwise or serial != p.serial) and hasFlush
        {
            serial = p.serial
            regions.add(FillRegion{flush, first, contours.count - first})
            first    = contours.count
            hasFlush = false
        }

        if p.polygon.points.count >= 3
        {
            flush    = pathIndex
            hasFlush = true
            contours.add(pathIndex)
        }
    }

    if hasFlush
    {
        regions.add(FillRegion{flush, first, contours.count - first})
    }
}

// Returns the sign that turns a region's contour directions outward.
//
// A contour's offset directions point away from the region it bounds only when the list follows
// the convention: outers clockwise, holes anticlockwise. A ruled fill of a lone simple contour is
// the one case that reaches a tessellation unnormalized, because the rule makes the direction
// irrelevant to the region; when that contour runs anticlockwise its directions point inward, and
// both the solid's inset and the antialiasing band would place the edge a band outside the
// contour, as hard as the solid.
private func regionOutward(paths: *const FillContours, contours: [..] const u64, ruled: bool)->f32 => ruled and contours.count == 1 and not paths.at(contours[0]).polygon.isClockwise ? -1.0_f32 : 1.0_f32

// Reuses the path's cached miter directions when a convex fill needs an inset vertex.
private func offsetLinePathPoint(path: *LinePath, directions: [..] const Vector2, index: u64, offset: f32)->Vector2
{
    let point = path.polygon.points[index]
    if Math.isZeroEpsilon(offset)
    {
        return point
    }

    return point + directions[index] * offset
}

// Records, for every vertex of a freshly tessellated region, the outward direction of the contour
// point it came from, so the solid can be inset when it is pushed rather than when it is built.
//
// The tessellator answers with plain positions, and a constrained triangulation of contours that
// were already normalized introduces no point of its own, so each vertex is one of the contour
// points and is found by its exact coordinates. A vertex that is not — a tessellator that decided
// otherwise — keeps a zero direction and stays where it is. `directions` is the caller's own
// table: a page of vector glyphs tessellates thousands of regions, and a fresh table for each of
// them is a page's worth of allocation for nothing.
private func buildTriangleOffsets(directions: *HashTable!{u64, Vector2}, p: *LinePath, paths: *const FillContours, contours: [..] const u64, outward: f32)
{
    p.clearTriangleInsetCache()
    p.triangleOffsets.clear()
    p.triangleOffsets.resize(p.triangles.vertices.count)

    // A large compound region can be followed by thousands of small ones.
    // Release an oversized scratch table before its sparse clears dominate them.
    var pointCount = 0_u64
    for index in contours
    {
        pointCount += paths.at(index).polygon.points.count
    }

    if directions.capacity > 256 and directions.capacity / 8 > pointCount
    {
        directions.free()
    }
    else
    {
        directions.clear()
    }

    for index in contours
    {
        let contour = paths.at(index)
        let dirs    = contour.offsetDirections()
        let points  = contour.polygon.points.storage()

        // The first direction filed under a position is the one that stands, which is what
        // asking the table before writing used to express in two probes instead of one.
        for i in contour.polygon.points.count
        {
            directions.add(contourPointKey(points[i]), dirs[i] * outward, updateValue: false)
        }
    }

    for i in p.triangles.vertices.count
    {
        let found = directions.tryFind(contourPointKey(p.triangles.vertices[i]))
        if found
        {
            p.triangleOffsets[i] = found.value
        }
    }
}

private struct FillVertex
{
    position, direction: Vector2
}

private struct FillEdge
{
    first, last: FillVertex
    pairedWith:  u64
    openedAt:    f32
}

private struct FillCrossing
{
    x:    f64
    edge: u64
}

private func pointOnFillEdge(edge: *const FillEdge, y: f32)->FillVertex
{
    if y == edge.first.position.y
    {
        return edge.first
    }

    if y == edge.last.position.y
    {
        return edge.last
    }

    let first = edge.first.position
    let last  = edge.last.position
    let t     = (cast(f64, y) - first.y) / (cast(f64, last.y) - first.y)
    let x     = cast(f32, first.x + (cast(f64, last.x) - first.x) * t)

    // Use the edge's miter offsets at the new vertex so the solid still meets its antialias band.
    return FillVertex{Vector2{x, y}, edge.first.direction + (edge.last.direction - edge.first.direction) * cast(f32, t)}
}

private func appendFillTriangle(path: *LinePath, a, b, c: FillVertex)
{
    path.triangles.vertices.add(a.position)
    path.triangles.vertices.add(b.position)
    path.triangles.vertices.add(c.position)
    path.triangleOffsets.add(a.direction)
    path.triangleOffsets.add(b.direction)
    path.triangleOffsets.add(c.direction)
}

private func closeFillInterval(path: *LinePath, edges: [..] FillEdge, index: u64, upper: f32)
{
    let left = ref edges[index]
    if not left.pairedWith
    {
        return
    }

    let right = ref edges[left.pairedWith - 1]
    let lower = left.openedAt
    left.pairedWith = 0
    if upper <= lower
    {
        return
    }

    let a = pointOnFillEdge(left, lower)
    let b = pointOnFillEdge(right, lower)
    let c = pointOnFillEdge(right, upper)
    let d = pointOnFillEdge(left, upper)
    if b.position.x > a.position.x
    {
        appendFillTriangle(path, a, b, c)
    }

    if c.position.x > d.position.x
    {
        appendFillTriangle(path, a, c, d)
    }
}

// Decomposes a normalized region into horizontal trapezoids when the constrained sweep
// cannot follow an edge or loses one. A slab contains no contour endpoints, so intersections stay in
// left-to-right order and successive pairs enclose its filled intervals.
internal func tessellateFillSlabs(path: *LinePath, paths: *const FillContours, contours: [..] const u64, outward: f32)
    where ends path.triangles
    where ends path.triangleOffsets
    where ends path.triangleInsetVertices
    where ends any LinePath.offsetDirs
{
    var edges:   Array!{FillEdge}
    var heights: Array!{f32}
    path.clearTriangleInsetCache()
    path.triangles.vertices.clear()
    path.triangleOffsets.clear()
    for index in contours
    {
        let contour    = paths.at(index)
        let points     = contour.polygon.points.toSlice()
        let directions = contour.offsetDirections()
        let count      = points.count
        for i in count
        {
            let j = i + 1 == count ? 0 : i + 1
            let a = points[i]
            let b = points[j]
            if a.y == b.y or not a.isFinite() or not b.isFinite()
            {
                continue
            }

            let start = FillVertex{a, directions[i] * outward}
            let end   = FillVertex{b, directions[j] * outward}
            edges.add(a.y < b.y ? FillEdge{first: start, last: end} : FillEdge{first: end, last: start})
            heights.add(a.y)
            heights.add(b.y)
        }
    }

    if edges.count < 2
    {
        return
    }

    func byStart(a, b: FillEdge)->s32
    {
        return a.first.position.y < b.first.position.y ? -1 : (a.first.position.y > b.first.position.y ? 1 : 0)
    }

    func byCrossing(a, b: FillCrossing)->s32
    {
        return a.x < b.x ? -1 : (a.x > b.x ? 1 : 0)
    }

    edges.sort(ref byStart)
    heights.sort()
    let spans    = edges.toSlice()
    var active: Array!{FillCrossing}
    var nextEdge = 0_u64
    var lower    = heights[0]
    for upper, index in heights where index
    {
        if upper == lower
        {
            continue
        }

        let mid  = (cast(f64, lower) + upper) * 0.5
        var live = 0_u64
        for crossing in active
        {
            if spans[crossing.edge].last.position.y <= lower
            {
                closeFillInterval(path, spans, crossing.edge, lower)
                continue
            }

            active[live] = crossing
            live         += 1
        }

        active.resize(live)

        while nextEdge < edges.count and edges[nextEdge].first.position.y <= lower
        {
            active.add(FillCrossing{edge: nextEdge})
            nextEdge += 1
        }

        for ref crossing in active
        {
            let edge = ref edges[crossing.edge]
            let lo   = edge.first.position
            let hi   = edge.last.position
            crossing.x = lo.x + (cast(f64, hi.x) - lo.x) * ((mid - lo.y) / (cast(f64, hi.y) - lo.y))
        }

        active.sort(ref byCrossing)

        // Keep an interval open while its two boundary edges remain paired. Vertex
        // events on unrelated contours do not need to split it into more triangles.
        for interval in active.count / 2
        {
            let leftIndex  = active[interval * 2].edge
            let rightIndex = active[interval * 2 + 1].edge
            closeFillInterval(path, spans, rightIndex, lower)
            let left = ref spans[leftIndex]
            if left.pairedWith == rightIndex + 1
            {
                continue
            }

            closeFillInterval(path, spans, leftIndex, lower)
            left.pairedWith = rightIndex + 1
            left.openedAt   = lower
        }

        if active.count & 1
        {
            closeFillInterval(path, spans, active[active.count - 1].edge, lower)
        }

        lower = upper
    }

    for crossing in active
    {
        closeFillInterval(path, spans, crossing.edge, lower)
    }
}

// Compares the area of the triangles with the area that the contours enclose.
//
// Nearly aligned points can leave an edge of the contour unmarked. The triangles then run through
// it to the ends of the sweep, or stop short of the region.
private func coversRegion(vertices: [..] const Vector2, paths: *const FillContours, contours: [..] const u64)->bool
{
    func twiceArea(origin, a, b: Vector2)->f64
    {
        let ax = cast(f64, a.x) - origin.x
        let ay = cast(f64, a.y) - origin.y
        let bx = cast(f64, b.x) - origin.x
        let by = cast(f64, b.y) - origin.y
        return ax * by - bx * ay
    }

    var expected, extent: f64
    for index in contours
    {
        let points = paths.at(index).polygon.points.toSlice()
        for i in points.count
        {
            let next = points[i + 1 == points.count ? 0 : i + 1]
            expected += twiceArea(points[0], points[i], next)
            extent   += Math.abs(cast(f64, next.x) - points[i].x) + Math.abs(cast(f64, next.y) - points[i].y)
        }
    }

    var covered = 0.0_f64
    for i in vertices.count / 3
    {
        covered += Math.abs(twiceArea(vertices[i * 3], vertices[i * 3 + 1], vertices[i * 3 + 2]))
    }

    // The sweep merges coincident points, which moves the contour by a hair.
    expected = Math.abs(expected)
    return Math.abs(covered - expected) <= expected * 0.001 + extent * 0.01
}

// Triangulates the contours already given to `tess` and caches the result on the region.
//
// The tessellation is kept on the last contour of the region rather than on the list, because
// that is where a fill looks for it, and it is left keyed to the contours it was built from.
private func buildRegionTessellation(tess: *Poly2Tri.Tessellate, directions: *HashTable!{u64, Vector2}, flush: *LinePath, paths: *const FillContours, contours: [..] const u64, ruled: bool)
{
    tess.triangulate()
    let isComplete = not tess.sweepFailed()
    flush.triangles = tess.takeResult()
    let outward = regionOutward(paths, contours, ruled)
    if not isComplete or not coversRegion(flush.triangles.vertices.toSlice(), paths, contours)
    {
        tessellateFillSlabs(flush, paths, contours, outward)
    }
    else
    {
        buildTriangleOffsets(directions, flush, paths, contours, outward)
    }
}

public impl Painter
{
    // Emit a connected, mitered antialiasing fringe ring around a closed polygon
    // contour. Adjacent edges share their mitered inner/outer vertices, so corners
    // stay seamless (no per-edge wedges).
    //
    // 'innerOff'/'outerOff' place the full-coverage (cov=1) and zero-coverage (cov=0)
    // rings relative to the contour. A centered band (-AAHalf / +AAHalf) is what keeps a
    // shape the size it states, and both fills use it wherever the colour channels decide
    // the edge. The non-convex fill cannot inset its cached triangulation, so on a
    // paintAlpha render target — whose alpha is rebuilt by replaying the draws under a
    // maximum, which keeps the solid's own hard edge — it places the band fully outside
    // (0 / 2*AAHalf) instead, so the full-coverage ring coincides with that edge and one
    // clean outward ramp survives the maximum.
    private mtd fillContourAA(contour: *LinePath, color: Color, innerOff: f32, outerOff: f32)
    {
        let polygon = ref contour.polygon
        let count   = polygon.points.count - 1
        if count < 2
        {
            return
        }

        // Where a point moves to is a miter — two normalizations and a line intersection — and it
        // does not depend on how far it moves: the offset only scales it. The ring asked for it
        // four times per edge, and every point is one edge's start and the previous edge's end,
        // so a contour paid eight miters per point where it needs one. The contour resolves them
        // once for the state it is in, and every corner of the band is that direction scaled.
        let dirs = contour.offsetDirections()

        // Adjacent edges share their offset vertices, so carry each pair into the next quad.
        let argb           = color.argb
        let firstPoint     = polygon.points[0]
        let firstDirection = dirs[0]
        let firstInner     = firstPoint + firstDirection * innerOff
        let firstOuter     = firstPoint + firstDirection * outerOff
        var previousInner  = firstInner
        var previousOuter  = firstOuter
        for i in count - 1
        {
            let nextIndex     = i + 1
            let nextPoint     = polygon.points[nextIndex]
            let nextDirection = dirs[nextIndex]
            let nextInner     = nextPoint + nextDirection * innerOff
            let nextOuter     = nextPoint + nextDirection * outerOff
            .pushFringeQuad(previousInner, previousOuter, nextInner, nextOuter, argb)
            previousInner = nextInner
            previousOuter = nextOuter
        }

        .pushFringeQuad(previousInner, previousOuter, firstInner, firstOuter, argb)
    }

    private mtd fillPathTriangulated(t: maybe *Poly2Tri.Tessellate, p: *LinePath, bvMin, bvMax: Vector2, brush: Brush, paths: *const FillContours, island: [..] const u64, ruled: bool)
    {
        .setTexture0(bvMin, bvMax, brush)
        .resetTextureFont()

        let outward = regionOutward(paths, island, ruled)

        // Triangulation
        if p.triangles.vertices.isEmpty()
        {
            buildRegionTessellation(unwrap t, ref .sharedDirections, p, paths, island, ruled)
        }

        // The solid stops half a band short of the contour and the band, centered on the
        // contour, carries the coverage from there out. A solid left on the true contour is a
        // hard edge the band can only add to, so an edge would be placed by whichever side of it
        // a pixel centre happened to fall on: that is what made a page of small vector glyphs
        // read as bold and ragged at once.
        let aa     = .aaHalfPathSpace()
        let offset = p.triangleOffsets.count == p.triangles.vertices.count

        // At a very large scale the band is too narrow to move the vertices.
        let inset = .curState.paintParams & .Antialiased and not Math.isZeroEpsilon(aa) ? aa : 0
        if inset and
           offset and
           (p.triangleInsetScale != inset or p.triangleInsetVertices.count != p.triangles.vertices.count)
        {
            p.triangleInsetVertices.clear()
            p.triangleInsetVertices.resize(p.triangles.vertices.count)
            for i in p.triangles.vertices.count
            {
                p.triangleInsetVertices[i] = p.triangles.vertices[i] - p.triangleOffsets[i] * inset
            }

            p.triangleInsetScale = inset
        }

        for i in p.triangles.triangleCount()
        {
            let vertexIndex = i * 3
            if not inset or not offset
            {
                discard .pushTriangle(p.triangles.vertices[vertexIndex], p.triangles.vertices[vertexIndex + 1], p.triangles.vertices[vertexIndex + 2], brush.color)
                continue
            }

            let v0 = p.triangleInsetVertices[vertexIndex]
            let v1 = p.triangleInsetVertices[vertexIndex + 1]
            let v2 = p.triangleInsetVertices[vertexIndex + 2]
            discard .pushTriangle(v0, v1, v2, brush.color)
        }

        // Every contour of the region gets a band, not only the last one the tessellator was
        // given: a glyph is an outer contour and its counters, and a band on one of them leaves
        // every other edge as a hard step.
        if .curState.paintParams & .Antialiased
        {
            for index in island
            {
                .fillContourAA(paths.at(index), brush.color, -aa * outward, aa * outward)
            }
        }
    }

    // Fills a list of contours, reading each contour's winding direction.
    //
    // A clockwise contour adds ink and an anticlockwise one cuts a hole. Geometry that states a
    // fill rule instead, such as PDF or SVG outlines, belongs in the overloads taking a
    // [[Pixel.PathFillRule]].
    mtd fillPath(pathList: *LinePathList, color: Color)
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends pathList
    {
        if pathList.paths.isEmpty()
        {
            return
        }

        let brush = Brush.createSolid(color)
        .fillPath(pathList, brush)
    }

    // Fills a single contour with a brush.
    //
    // A self-intersecting contour is cleaned into simple ones before it is tessellated.
    mtd fillPath(path: *LinePath, brush: Brush)
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends path.polygon.points
    {
        path.flatten(.curState.paintQuality, .curFlattenScale)
        if Math.isZeroEpsilon(path.polygon.perimeter)
        {
            return
        }

        let polygon = ref path.polygon

        // Convex shape : faster
        if polygon.isConvex
        {
            .setTexture0(path.minBounds, path.maxBounds, brush)
            .resetTextureFont()

            let count = path.polygon.points.count - 1

            // When antialiased, inset the solid by half a fringe so that the centered
            // fringe band (added afterwards) never overlaps the solid fill. This keeps
            // translucent fills clean and the silhouette at its true size.
            var so = 0_f32
            let aa = .aaHalfPathSpace()
            if .curState.paintParams & .Antialiased
            {
                so = polygon.isClockwise ? -aa : aa
            }

            var insetDirections: [..] const Vector2 = []
            if not Math.isZeroEpsilon(so)
            {
                insetDirections = path.offsetDirections()
            }

            // Convex shape : 1 triangle
            if count == 3
            {
                discard .pushTriangle(offsetLinePathPoint(path, insetDirections, 0, so),
                                      offsetLinePathPoint(path, insetDirections, 1, so),
                                      offsetLinePathPoint(path, insetDirections, 2, so),
                                      brush.color)
            }
            // Convex shape : 2 triangles
            else if count == 4
            {
                let v0 = offsetLinePathPoint(path, insetDirections, 0, so)
                let v1 = offsetLinePathPoint(path, insetDirections, 1, so)
                let v2 = offsetLinePathPoint(path, insetDirections, 2, so)
                let v3 = offsetLinePathPoint(path, insetDirections, 3, so)
                discard .pushTriangle(v0, v1, v2, brush.color)
                discard .pushTriangle(v0, v2, v3, brush.color)
            }
            // Convex shape: add a triangle from the center of the shape to each pair of
            // vertices
            else
            {
                let center = Vector2{path.minBounds.x + (path.maxBounds.x - path.minBounds.x) * 0.5, path.minBounds.y + (path.maxBounds.y - path.minBounds.y) * 0.5}
                for i in count
                {
                    let v0 = offsetLinePathPoint(path, insetDirections, i, so)
                    let v1 = offsetLinePathPoint(path, insetDirections, (i + 1) % count, so)
                    discard .pushTriangle(center, v0, v1, brush.color)
                }
            }

            if .curState.paintParams & .Antialiased
            {
                let inner = polygon.isClockwise ? -aa : aa
                .fillContourAA(path, brush.color, inner, -inner)
            }
        }
        // Non convex shape: complex painting (triangulation)
        else
        {
            if path.polygon.isSimple
            {
                // The simple contour needs no normalization. Keep the borrowed path in this
                // call's view; an owning LinePathList must never temporarily own its address.
                let paths    = FillContours{alone: path}
                let contours = [0_u64]
                let build    = path.triangles.vertices.isEmpty()
                if build
                {
                    .tess.addPolyLine(path.polygon)
                }

                .fillPathTriangulated(build ? ref .tess : null, path, path.minBounds, path.maxBounds, brush, ref paths, contours, true)
            }
            else
            {
                .fillCleaned(ref path.polygon, brush)
            }
        }
    }

    #[Swag.Trusted("The only paths that it flattens are those of its own list")]
    private mtd fillCleaned(polygon: *Polygon, brush: Brush)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        var paths = polygon.cleanedPaths()
        .fillPath(ref paths, brush)
    }

    mtd fillPath(path: *LinePath, color: Color)
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends path.polygon.points
    {
        let brush = Brush.createSolid(color)
        .fillPath(path, brush)
    }

    // Fills a list of contours with a brush, reading each contour's winding direction.
    mtd fillPath(pathList: *LinePathList, brush: Brush)
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends pathList
    {
        // Flatten all paths
        pathList.flatten(.curState.paintQuality, .curFlattenScale)

        // Poly2Tri expects simple, non-intersecting contours. Individual simplicity is not
        // enough: holes can cross or meet the outer ring or one another. The list caches both
        // the verdict and the normalized copy, so an unchanged list — a document painted once
        // per frame — decides and normalizes once, not once per fill.
        .fillPreparedPathList(pathList.normalizedFill(.NonZero, byDirection: true), brush, false)
    }

    // Fills a list of paths under an explicitly named fill rule.
    //
    // The plain [[Pixel.Painter.fillPath]] reads the winding *direction* of each contour: a
    // clockwise one adds ink and an anticlockwise one takes it away. That is a convenient
    // convention for geometry authored for it, but it is not what a vector document format
    // means. PDF and SVG state a rule over the winding *count*, and under it a glyph drawn
    // as outlines fills correctly whichever direction its contours happen to run — which is
    // exactly the case the direction convention gets wrong, filling in the counter of every
    // letter whose outer contour runs the unexpected way.
    //
    // The geometry is normalized under `rule` before it is filled, so the result is the
    // region the rule defines rather than the one the directions suggest.
    //
    // ```swag
    // painter.fillPath(ref glyph, brush, .NonZero)
    // ```
    mtd fillPath(pathList: *LinePathList, brush: Brush, rule: PathFillRule)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
        where ends pathList
    {
        if brush.type == .SolidColor and .recordScanFill(pathList, brush.color, rule)
        {
            return
        }

        pathList.flatten(.curState.paintQuality, .curFlattenScale)

        // A single simple contour encloses the same region under either rule; anything else is
        // normalized under the rule. The list caches the normalized copy against its contours'
        // revisions, so a glyph-like path with holes pays the boolean solver once, not once per
        // fill, and the copy keeps its tessellation from one frame to the next.
        .fillPreparedPathList(pathList.normalizedFill(rule == .EvenOdd ? Clipper.PolyFillType.EvenOdd : Clipper.PolyFillType.NonZero, byDirection: false), brush, true)
    }

    // Fills a list of paths under an explicitly named fill rule with a solid color.
    mtd fillPath(pathList: *LinePathList, color: Color, rule: PathFillRule)
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
        where ends pathList
    {
        .fillPath(pathList, Brush.createSolid(color), rule)
    }

    private mtd const canRecordScanPath(allowAdvanced = false)->bool
    {
        let mask = .curState.colorMask
        return .useScanlineFills and
               (not .curRT or (not .curPaintAlpha and .curRT.colorBuffer.pixelFormat == .BGRA8)) and
               not .overlapMode and
               .usesDefaultShader and
               .canSetTexture0 and
               (.curState.paintParams & .Antialiased) and
               (.curState.blendingMode == .Alpha or (allowAdvanced and .curState.blendingMode.usesAdvancedBlending())) and
               mask.r and
               mask.g and
               mask.b and
               not mask.a
    }

    private mtd emitScanFill(start: u64, lowest, highest: Vector2, color: Color, rule: PathFillRule, stroke = false, snapToGrid = false)
    {
        let end = .scanContourEnds.count
        if start < end
        {
            .putCommand(.DrawScanFill{first: start, end: end, low: lowest, high: highest, color: color, rule: rule,
                                      stroke: stroke, snapToGrid: snapToGrid})
        }
    }

    // Replaces the active clipping region with the intersection of several paths.
    //
    // This operation is available on a scanline painter's main surface when antialiasing
    // is enabled. The paths are copied into the recording and may change after this call.
    // Returns false with the region unchanged when the path list is empty or this drawing
    // state needs a polygon fallback.
    mtd trySetClippingPathIntersection(paths: [..] const ClippingPath)->bool
        where ends any LinePathList.paths
        where ends .commandBuffer
        where ends .scanClipShapes
        where ends .scanContourEnds
        where ends .scanPoints
        where ends .vertexBuffer
        where ends any LinePath.polygon.points
        where .scanClipShapes apart from paths
        where .scanContourEnds apart from paths
        where .scanPoints apart from paths
    {
        if not paths.count or
           not .useScanlineFills or
           .curRT or
           .overlapMode or
           not (.curState.paintParams & .Antialiased)
        {
            return false
        }

        let first = .scanClipShapes.count
        let white = Color.fromArgb(Argb.White)
        for shape in paths
        {
            .scanClipShapes.add(.recordScanContours(shape.path, white, shape.rule))
        }

        .startClippingRegion(.Set)
        .putCommand(.DrawScanClip{first: first, end: .scanClipShapes.count})
        .endClippingRegion()
        return true
    }

    // Stores the flattened contours so later edits and temporary paths cannot affect replay.
    private mtd recordScanContours(pathList: *LinePathList, color: Color, rule: PathFillRule)->ScanFillBatch
    {
        let start   = .scanContourEnds.count
        var lowest  = Vector2.Max
        var highest = Vector2.Min
        for ref owner in pathList.paths
        {
            let path = owner.getMutable()
            path.flattenPoints(.curState.paintQuality, .curFlattenScale)
            if path.polygon.points.count < 3
            {
                continue
            }

            .scanPoints.add(path.polygon.points.toSlice())
            .scanContourEnds.add(.scanPoints.count)
            lowest  = Vector2.min(lowest, path.minBounds)
            highest = Vector2.max(highest, path.maxBounds)
        }

        return {first: start, end: .scanContourEnds.count, low: lowest, high: highest, color: color, rule: rule}
    }

    internal mtd recordScanFill(pathList: *LinePathList, color: Color, rule: PathFillRule)->bool
        where ends .commandBuffer
        where ends .scanContourEnds
        where ends .scanPoints
    {
        if not .canRecordScanPath(allowAdvanced: true)
        {
            return false
        }

        if not color.a or .isEmptyClippingRect()
        {
            return true
        }

        let batch = .recordScanContours(pathList, color, rule)
        if batch.first != batch.end
        {
            .putCommand(.DrawScanFill{batch})
        }

        return true
    }

    // `ruled` says the list was prepared for a fill rule rather than for the winding direction,
    // which decides how a lone contour that runs anticlockwise is read.
    private mtd fillPreparedPathList(pathList: *LinePathList, brush: Brush, ruled: bool)
    {
        fillRegions(pathList, ref .sharedContours, ref .sharedRegions)
        let source = FillContours{list: pathList}

        for region in .sharedRegions
        {
            let contours = .sharedContours.toSlice()[region.first until region.first + region.count]
            let flush    = pathList.atMutable(region.flush)

            // The antialiasing band alone would draw a region too small to be seen as a dot.
            if contours.count == 1 and flush.polygon.area * .curFlattenScale * .curFlattenScale < MinVisibleArea
            {
                continue
            }

            // The tessellator is fed the region's contours only when the region still has to be
            // triangulated. A page painted again has every one of them cached, and walking its
            // contours into a tessellator whose result would be discarded is most of what a
            // repeated fill would otherwise cost.
            let build = flush.triangles.vertices.isEmpty()
            if build
            {
                for index in contours
                {
                    .tess.addPolyLine(pathList.at(index).polygon)
                }
            }

            .fillPathTriangulated(build ? ref .tess : null, flush, pathList.minBounds, pathList.maxBounds, brush, ref source, contours, ruled)
        }
    }

    // Fills the region enclosed by one contour, whatever its winding direction.
    //
    // A non-convex contour is first cleaned into simple contours, each filled on its own.
    mtd fillPolygon(path: *LinePath, color: Color)
        where ends path.polygon.points
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if .isInvisible(color)
        {
            return
        }

        let brush = Brush.createSolid(color)
        .fillPolygon(path, brush)
    }

    mtd fillPolygon(path: *LinePath, brush: Brush)
        where ends path.polygon.points
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if .isInvisible(brush)
        {
            return
        }

        path.flatten(.curState.paintQuality, .curFlattenScale)
        if path.polygon.isConvex
        {
            .fillPath(path, brush)
        }
        else
        {
            var clockwiseContour = path.polygon
            clockwiseContour.assumeClockwise(true)
            var res = clockwiseContour.cleanedPaths()
            for ref owner in res.paths
            {
                let p = owner.getMutable()
                .fillPath(p, brush)
            }
        }
    }

    // Fills the closed polygon through `points`; fewer than three points draw nothing.
    mtd fillPolygon(points: [..] const Math.Vector2, brush: Brush)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if points.count < 3
        {
            return
        }

        var path: LinePath
        path.start(points[0].x, points[0].y)
        for pt, index in points where index
        {
            path.lineTo(pt.x, pt.y)
        }

        // A short final edge still belongs to this polygon. LinePath.close may
        // omit it when its endpoints differ by less than half a path unit.
        path.lineTo(points[0].x, points[0].y)
        path.close()
        .fillPath(ref path, brush)
    }
}

// Builds the tessellation a fill would build, without recording anything.
//
// A fill caches its triangulation inside the contours it fills, so the frame that first draws a
// shape pays for it and the frames after it do not. That is what makes drawing an unchanged
// document cheap — and what makes the first frame at a new scale expensive, because flattening
// the geometry finer replaces the contours every cached tessellation was keyed on. A consumer
// that knows ahead of the frame what it is about to draw, and at what scale — a document viewer
// that has just decoded a page, or one whose window has just been resized — can pay that here
// instead, and on whatever thread it likes: nothing below reads a painter, a renderer, or any
// state shared between them.
//
// The preparer owns the workspaces the build needs, so preparing a page's worth of shapes
// allocates once rather than once per shape. One preparer serves one thread, and the geometry it
// is given must not be drawn while it is preparing it. No borrowed path is retained afterward.
//
// ```swag
// var preparer: FillPreparer
// for ref shape in page
// {
//     preparer.prepare(shape, scale, .NonZero)
// }
// ```
#[Swag.Opaque]
public struct FillPreparer
{
    tess:       Poly2Tri.Tessellate
    directions: HashTable!{u64, Vector2}
    contours:   Array!{u64}
    regions:    Array!{FillRegion}
}

public impl FillPreparer
{
    // Prepares what [[Pixel.Painter.fillPath]] under `rule` would build for `pathList`.
    //
    // `scale` is the number of device pixels one path unit covers, the way
    // [[Pixel.Painter.setFlattenScale]] reads it, and is quantized the same way: ask for the
    // scale the shape will be drawn at, and the frame that draws it finds everything cached.
    // Asking for less leaves the frame to flatten the geometry again; asking for more only costs
    // the extra segments.
    mtd prepare(pathList: *LinePathList, scale: f32, rule: PathFillRule, quality = PaintQuality.Normal)
        where ends pathList
    {
        pathList.flatten(quality, Painter.quantizeFlattenScale(scale))
        .prepareRegions(pathList.normalizedFill(rule == .EvenOdd ? Clipper.PolyFillType.EvenOdd : Clipper.PolyFillType.NonZero, byDirection: false), true)
    }

    // Prepares what the winding-direction [[Pixel.Painter.fillPath]] would build for `pathList`.
    mtd prepare(pathList: *LinePathList, scale: f32, quality = PaintQuality.Normal)
        where ends pathList
    {
        pathList.flatten(quality, Painter.quantizeFlattenScale(scale))
        .prepareRegions(pathList.normalizedFill(.NonZero, byDirection: true), false)
    }

    // Flattens a path for a draw at `scale`, without tessellating anything.
    //
    // A stroked path is turned into geometry by the frame that draws it, so there is no
    // tessellation to build for one; flattening it here still keeps the frame from doing it.
    mtd flatten(pathList: *LinePathList, scale: f32, quality = PaintQuality.Normal)
        where ends pathList.paths
    {
        pathList.flatten(quality, Painter.quantizeFlattenScale(scale))
    }

    // Triangulates every region of an already flattened and normalized list.
    private mtd prepareRegions(pathList: *LinePathList, ruled: bool)
    {
        fillRegions(pathList, ref .contours, ref .regions)
        let source = FillContours{list: pathList}
        for region in .regions where pathList.at(region.flush).triangles.vertices.isEmpty()
        {
            let contours = .contours.toSlice()[region.first until region.first + region.count]
            for index in contours
            {
                .tess.addPolyLine(pathList.at(index).polygon)
            }

            buildRegionTessellation(ref .tess, ref .directions, pathList.atMutable(region.flush), ref source, contours, ruled)
        }
    }
}

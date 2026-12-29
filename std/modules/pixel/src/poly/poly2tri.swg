// @LICENCE: BSD-3-Clause
// @ORIGIN: Poly2Tri, https://github.com/jhasse/poly2tri
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#poly2tri

#global #[Swag.StrictSafety]
#global namespace Poly2Tri

using Core

// The parts of a triangulation live in lists of the tessellator and name each other by their place in them plus one, so that zero
// names nothing.
alias PointId    = u32
alias EdgeId     = u32
alias TriangleId = u32
alias NodeId     = u32

enum Orientation
{
    CW
    CCW
    Collinear
}

// Owns the working state for constrained Delaunay triangulation.
//
// Treat this type as opaque and use its tessellation entry points. The returned
// [[Pixel.Poly2Tri.Result]] owns the flattened triangle vertices.
//
// ## Example
//
// ```swag
// var polygon: Pixel.Polygon
// polygon.add(Math.Vector2{0, 0})
// polygon.add(Math.Vector2{100, 0})
// polygon.add(Math.Vector2{50, 80})
// polygon.add(Math.Vector2{0, 0}) // Close the ring.
// polygon.recompute()
//
// var tessellator: Pixel.Poly2Tri.Tessellate
// tessellator.addPolyLine(polygon)
// tessellator.triangulate()
// let triangles = tessellator.takeResult().vertices
// ```
#[Swag.Opaque,
    Swag.NoCopy]

public struct Tessellate
{
    // Sweep-line state of one tessellation: the advancing front and the graph being built. Read the outcome from 'Result', never from here.

    private
    {
        edgeEvent: EdgeEvent     // Constrained edge the current sweep event follows.

        order:      Array!{PointId}        // Points of the input, in sweep order.
        triIndices: Array!{TriangleId}     // Triangles inside the borders.

        // The parts of the triangulation, which live until 'clear'. The lists keep their storage for the next tessellation.
        points:    Array!{Point}
        edges:     Array!{Edge}         // Constrained edges of the input.
        triangles: Array!{Triangle}     // Triangles produced so far.
        nodes:     Array!{Node}         // Nodes of the advancing front.

        // Where every registered point sits on a grid of coincidence-sized cells, so that
        // registering one asks the nine cells that could hold a match rather than the whole
        // point set. See 'dupRegister'.
        dupCells: HashTable!{u64, u32}     // Cell key to the first slot filed in it.
        dupNext:  Array!{u32}              // Slot to the next slot filed in the same cell.
        dupPoint: Array!{PointId}          // Slot to its point, or zero once forgotten.

        front:     AdvancingFront     // The advancing front itself.
        head:      PointId            // Left artificial point of the front.
        tail:      PointId            // Right artificial point of the front.
        polyStart: u64                // Index the current polygon starts at in 'order'.

        edgeSteps:   u32      // Steps taken to insert the current constrained edge.
        failedSweep: bool     // A constrained edge could not be inserted safely.
    }
}

// Owns the triangle vertices produced by one tessellation.
public struct Result
{
    public vertices: Array!{Math.Vector2}     // Triangle vertices stored as consecutive triples.
}

// Stores one tessellation point and the constrained edges that end at it.
struct Point
{
    using v:   Math.Vector2     // Point coordinates in path space.
    firstEdge: EdgeId           // First of the edges whose upper endpoint is this point.
    lastEdge:  EdgeId           // Last of them.
}

// Connects two tessellation points with a constrained edge.
struct Edge
{
    p:         PointId     // Lower endpoint according to Poly2Tri ordering.
    q:         PointId     // Upper endpoint according to Poly2Tri ordering.
    nextUpper: EdgeId      // Next edge with the same upper endpoint.
}

// Stores one triangle and its adjacency/classification state.
struct Triangle
{
    constrainedEdge: [3] bool           // Whether each opposite edge is constrained.
    delaunayEdge:    [3] bool           // Temporary Delaunay edge markers.
    points:          [3] PointId        // Counter-clockwise triangle vertices.
    neighbors:       [3] TriangleId     // Adjacent triangles opposite each point.
    interior:        bool               // Whether the triangle belongs to the output interior.
}

struct EdgeEvent
{
    constrainedEdge: EdgeId
    right: bool
}

struct Basin
{
    leftNode:    NodeId
    rightNode:   NodeId
    width:       f64
    leftHighest: bool
}

struct Node
{
    point:    PointId
    triangle: TriangleId
    next:     NodeId
    prev:     NodeId
    value:    f64
}

struct AdvancingFront
{
    head:       NodeId
    searchNode: NodeId
}

impl Result
{
    // Returns the number of triangles in the result.
    public mtd triangleCount()->u64 => .vertices.count / 3

    // Removes all triangle vertices.
    mtd clear()
        where ends .vertices
    {
        .vertices.clear()
    }
}

impl Triangle
{
    mtd markConstrainedEdge(index: s32)
    {
        .constrainedEdge[index] = true
    }

    mtd markConstrainedEdge(p, q: PointId)
    {
        if (q == .points[0] and p == .points[1]) or (q == .points[1] and p == .points[0])
        {
            .constrainedEdge[2] = true
        }
        else if (q == .points[0] and p == .points[2]) or (q == .points[2] and p == .points[0])
        {
            .constrainedEdge[1] = true
        }
        else if (q == .points[1] and p == .points[2]) or (q == .points[2] and p == .points[1])
        {
            .constrainedEdge[0] = true
        }
    }

    mtd const oppositePoint(t: *const Triangle, p: PointId)->PointId
    {
        let cw = t.pointCW(p)
        return .pointCW(cw)
    }

    // Index of the edge whose endpoints are 'p1' and 'p2', or -1 if 'p1'/'p2' are
    // not both vertices of this triangle. Callers (e.g. isEdgeSideOfTriangle) rely
    // on the -1 result, so this must not go through the asserting .index().
    mtd const edgeIndex(p1, p2: PointId)->s32
    {
        if p1 == .points[0]
        {
            if p2 == .points[1]
            {
                return 2
            }

            if p2 == .points[2]
            {
                return 1
            }
        }
        else if p1 == .points[1]
        {
            if p2 == .points[2]
            {
                return 0
            }

            if p2 == .points[0]
            {
                return 2
            }
        }
        else if p1 == .points[2]
        {
            if p2 == .points[0]
            {
                return 1
            }

            if p2 == .points[1]
            {
                return 0
            }
        }

        return -1
    }

    mtd const index(p: PointId)->s32
    {
        if p == .points[0]
        {
            return 0
        }

        if p == .points[1]
        {
            return 1
        }

        if p == .points[2]
        {
            return 2
        }

        Swag.assert(false)
        return -1
    }

    mtd const neighborAcross(point: PointId)->TriangleId
    {
        let idx = .index(point)
        if idx == 0
        {
            return .neighbors[0]
        }

        if idx == 1
        {
            return .neighbors[1]
        }

        if idx == 2
        {
            return .neighbors[2]
        }

        Swag.assert(false)
        return 0
    }

    mtd const neighborCW(point: PointId)->TriangleId
    {
        let idx = .index(point)
        if idx == 0
        {
            return .neighbors[1]
        }

        if idx == 1
        {
            return .neighbors[2]
        }

        if idx == 2
        {
            return .neighbors[0]
        }

        Swag.assert(false)
        return 0
    }

    mtd const neighborCCW(p: PointId)->TriangleId
    {
        let idx = .index(p)
        if idx == 0
        {
            return .neighbors[2]
        }

        if idx == 1
        {
            return .neighbors[0]
        }

        if idx == 2
        {
            return .neighbors[1]
        }

        Swag.assert(false)
        return 0
    }

    mtd const getConstrainedEdgeCCW(p: PointId)->bool
    {
        let idx = .index(p)
        if idx == 0
        {
            return .constrainedEdge[2]
        }

        if idx == 1
        {
            return .constrainedEdge[0]
        }

        if idx == 2
        {
            return .constrainedEdge[1]
        }

        Swag.assert(false)
        return false
    }

    mtd const getConstrainedEdgeCW(p: PointId)->bool
    {
        let idx = .index(p)
        if idx == 0
        {
            return .constrainedEdge[1]
        }

        if idx == 1
        {
            return .constrainedEdge[2]
        }

        if idx == 2
        {
            return .constrainedEdge[0]
        }

        Swag.assert(false)
        return false
    }

    mtd const pointCW(point: PointId)->PointId
    {
        let idx = .index(point)
        if idx == 0
        {
            return .points[2]
        }

        if idx == 1
        {
            return .points[0]
        }

        if idx == 2
        {
            return .points[1]
        }

        Swag.assert(false)
        return 0
    }

    mtd const pointCCW(point: PointId)->PointId
    {
        let idx = .index(point)
        if idx == 0
        {
            return .points[1]
        }

        if idx == 1
        {
            return .points[2]
        }

        if idx == 2
        {
            return .points[0]
        }

        Swag.assert(false)
        return 0
    }

    mtd const getDelaunayEdgeCCW(p: PointId)->bool
    {
        let idx = .index(p)
        if idx == 0
        {
            return .delaunayEdge[2]
        }

        if idx == 1
        {
            return .delaunayEdge[0]
        }

        if idx == 2
        {
            return .delaunayEdge[1]
        }

        Swag.assert(false)
        return false
    }

    mtd const getDelaunayEdgeCW(p: PointId)->bool
    {
        let idx = .index(p)
        if idx == 0
        {
            return .delaunayEdge[1]
        }

        if idx == 1
        {
            return .delaunayEdge[2]
        }

        if idx == 2
        {
            return .delaunayEdge[0]
        }

        Swag.assert(false)
        return false
    }

    mtd setDelaunayEdgeCCW(p: PointId, e: bool)
    {
        let idx = .index(p)
        if idx == 0
        {
            .delaunayEdge[2] = e
            return
        }

        if idx == 1
        {
            .delaunayEdge[0] = e
            return
        }

        if idx == 2
        {
            .delaunayEdge[1] = e
            return
        }

        Swag.assert(false)
    }

    mtd setDelaunayEdgeCW(p: PointId, e: bool)
    {
        let idx = .index(p)
        if idx == 0
        {
            .delaunayEdge[1] = e
            return
        }

        if idx == 1
        {
            .delaunayEdge[2] = e
            return
        }

        if idx == 2
        {
            .delaunayEdge[0] = e
            return
        }

        Swag.assert(false)
    }

    mtd setConstrainedEdgeCCW(p: PointId, ce: bool)
    {
        let idx = .index(p)
        if idx == 0
        {
            .constrainedEdge[2] = ce
            return
        }

        if idx == 1
        {
            .constrainedEdge[0] = ce
            return
        }

        if idx == 2
        {
            .constrainedEdge[1] = ce
            return
        }

        Swag.assert(false)
    }

    mtd setConstrainedEdgeCW(p: PointId, ce: bool)
    {
        let idx = .index(p)
        if idx == 0
        {
            .constrainedEdge[1] = ce
            return
        }

        if idx == 1
        {
            .constrainedEdge[2] = ce
            return
        }

        if idx == 2
        {
            .constrainedEdge[0] = ce
            return
        }

        Swag.assert(false)
    }

    mtd clearNeighbors()
    {
        .neighbors[0] = 0
        .neighbors[1] = 0
        .neighbors[2] = 0
    }

    mtd clearDelaunayEdges()
    {
        .delaunayEdge[0] = false
        .delaunayEdge[1] = false
        .delaunayEdge[2] = false
    }

    mtd const contains(p: PointId)->bool => p == .points[0] or p == .points[1] or p == .points[2]

    mtd const contains(p1, p2: PointId)->bool => .contains(p1) and .contains(p2)

    mtd markNeighbor(p1, p2: PointId, t: TriangleId)
    {
        if (p1 == .points[2] and p2 == .points[1]) or (p1 == .points[1] and p2 == .points[2])
        {
            .neighbors[0] = t
        }
        else if (p1 == .points[0] and p2 == .points[2]) or (p1 == .points[2] and p2 == .points[0])
        {
            .neighbors[1] = t
        }
        else if (p1 == .points[0] and p2 == .points[1]) or (p1 == .points[1] and p2 == .points[0])
        {
            .neighbors[2] = t
        }
        else
        {
            Swag.assert(false)
        }
    }

    mtd legalize(opoint, npoint: PointId)
    {
        let idx = .index(opoint)
        if idx == 0
        {
            .points[1] = .points[0]
            .points[0] = .points[2]
            .points[2] = npoint
            return
        }

        if idx == 1
        {
            .points[2] = .points[1]
            .points[1] = .points[0]
            .points[0] = npoint
            return
        }

        if idx == 2
        {
            .points[0] = .points[2]
            .points[2] = .points[1]
            .points[1] = npoint
            return
        }

        Swag.assert(false)
    }
}

impl Tessellate
{
    #[Swag.Inline]
    mtd point(id: PointId)->*Point
        where result from .points => ref .points[id - 1]

    #[Swag.Inline]
    mtd edge(id: EdgeId)->*Edge
        where result from .edges => ref .edges[id - 1]

    #[Swag.Inline]
    mtd triangle(id: TriangleId)->*Triangle
        where result from .triangles => ref .triangles[id - 1]

    #[Swag.Inline]
    mtd node(id: NodeId)->*Node
        where result from .nodes => ref .nodes[id - 1]

    // Makes a point, which is not in the order of the sweep yet.
    mtd newPoint(v: Math.Vector2)->PointId
        where ends .points
    {
        .points.add(Point{v: v})
        return cast(PointId, .points.count)
    }

    // Makes the constrained edge of two points, and files it under its upper endpoint.
    mtd newEdge(p1, p2: PointId)
        where ends .edges
    {
        let a = .point(p1).v
        let b = .point(p2).v
        Swag.assert(a.x != b.x or a.y != b.y, "an edge joins two different points")
        let swapped = a.y > b.y or (a.y == b.y and a.x > b.x)
        let upper   = swapped ? p1 : p2
        .edges.add(Edge{p: swapped ? p2 : p1, q: upper})

        let id    = cast(EdgeId, .edges.count)
        let point = .point(upper)
        if point.lastEdge
        {
            .edge(point.lastEdge).nextUpper = id
        }
        else
        {
            point.firstEdge = id
        }

        point.lastEdge = id
    }

    mtd newTriangle(a, b, c: PointId)->TriangleId
        where ends .triangles
    {
        .triangles.add(Triangle{points: [a, b, c]})
        return cast(TriangleId, .triangles.count)
    }

    mtd newNode(node: *const Node)->NodeId
        where ends .nodes
    {
        .nodes.add(node)
        return cast(NodeId, .nodes.count)
    }

    // Discards the registered polylines and the last triangulation, and keeps the storage for the next one.
    public mtd clear()
        where ends .triIndices
        where ends .edges
        where ends .nodes
        where ends .order
        where ends .points
        where ends .triangles
    {
        .edgeEvent   = {}
        .front       = {}
        .polyStart   = 0
        .failedSweep = false
        .head, .tail = 0

        .order.clear()
        .points.clear()
        .edges.clear()
        .triangles.clear()
        .triIndices.clear()
        .nodes.clear()
        .dupClear()
    }

    // Transfers the triangulation result out of this tessellator.
    //
    // The tessellator remains reusable after the transfer. Its point, edge,
    // triangle, and index arrays are empty until new input is added.
    public mtd takeResult()->Result
        where ends .triIndices
        where ends .edges
        where ends .nodes
        where ends .order
        where ends .points
        where ends .triangles
    {
        var result: #returntype
        result.vertices.reserve(.triIndices.count * 3)
        for id in .triIndices
        {
            let corners = .triangle(id).points
            result.vertices.add(.point(corners[0]).v)
            result.vertices.add(.point(corners[1]).v)
            result.vertices.add(.point(corners[2]).v)
        }

        .clear()
        return result
    }

    // Two points closer than this in both axes are the same vertex as far as the sweep is
    // concerned, and the grid cell is sized to match so a candidate can only be in the nine
    // cells around the one it lands in.
    const CoincidentDistance = 0.0005_f32

    // Returns the grid column or row a coordinate falls in.
    //
    // The clamp is what keeps a wild coordinate — a path built from an unchecked transform —
    // from converting to an out-of-range integer; two such points landing in the same clamped
    // cell only costs an extra exact comparison.
    #[Swag.Inline]
    private func dupCellCoord(value: f32)->s32 => cast(s32, Math.floor(Math.clamp(value / CoincidentDistance, -1.0e9, 1.0e9)))

    #[Swag.Inline]
    private func dupCellKey(cx, cy: s32)->u64 => (cast(u64, cast #bit (u32, cx)) << 32) | cast(u64, cast #bit (u32, cy))

    // Files one registered point in its cell.
    //
    // A chain link is a slot index biased by one, so that the zero a fresh table entry starts
    // life with reads as the end of the chain rather than as slot zero pointing at itself.
    private mtd dupRegister(p: PointId)
    {
        let at    = .point(p).v
        let entry = .dupCells.findOrAdd(dupCellKey(dupCellCoord(at.x), dupCellCoord(at.y)))
        .dupPoint.add(p)
        .dupNext.add(entry.value)
        entry.value = cast(u32, .dupPoint.count)
    }

    // Drops one point from its cell, so a point the ring cleanup removed stops matching.
    private mtd dupForget(p: PointId)
    {
        let at    = .point(p).v
        let entry = .dupCells.tryFind(dupCellKey(dupCellCoord(at.x), dupCellCoord(at.y)))
        if not entry
        {
            return
        }

        var link = entry.value
        while link
        {
            if .dupPoint[link - 1] == p
            {
                .dupPoint[link - 1] = 0
                return
            }

            link = .dupNext[link - 1]
        }
    }

    // Whether a point within the coincidence distance of `(x, y)` is already registered.
    private mtd dupContains(x, y: f32)->bool
    {
        if .dupPoint.isEmpty()
        {
            return false
        }

        let cx = dupCellCoord(x)
        let cy = dupCellCoord(y)
        for dy in -1 to 1
        {
            for dx in -1 to 1
            {
                let entry = .dupCells.tryFind(dupCellKey(cx + dx, cy + dy))
                if not entry
                {
                    continue
                }

                var link = entry.value
                while link
                {
                    let id = .dupPoint[link - 1]
                    if id
                    {
                        let other = .point(id).v
                        if Math.abs(x - other.x) < CoincidentDistance and Math.abs(y - other.y) < CoincidentDistance
                        {
                            return true
                        }
                    }

                    link = .dupNext[link - 1]
                }
            }
        }

        return false
    }

    // Reuses coincidence cells that are still proportionate to the last border set.
    private mtd dupClear()
    {
        if .dupCells.capacity > 256 and .dupCells.capacity / 8 > .dupCells.count
        {
            .dupCells.free()
        }
        else
        {
            .dupCells.clear()
        }

        .dupNext.clear()
        .dupPoint.clear()
    }

    // Starts registering one closed polygon border.
    //
    // Add its points with [[Pixel.Poly2Tri.Tessellate.addPoint]], then close it with
    // [[Pixel.Poly2Tri.Tessellate.endPolyLine]].
    public mtd startPolyLine()
    {
        .polyStart = .order.count
    }

    // Adds one point to the polygon border being registered.
    public mtd addPoint(pt: Math.Vector2)
        where ends .order
        where ends .points
    {
        let p = .newPoint(pt)
        .order.add(p)
        .dupRegister(p)
    }

    // Closes the polygon border started by [[Pixel.Poly2Tri.Tessellate.startPolyLine]].
    //
    // Coincident consecutive points and zero-area spikes are dropped from the border.
    public mtd endPolyLine()
        where ends .edges
        where ends .order
    {
        // The sweep rejects rings that carry coincident consecutive points or
        // zero-area spikes (A, B, A), and authored outlines do contain both; drop
        // them until the ring is clean. A spike bounds no area, so removing it never
        // changes the fill.
        func closeEnough(a, b: Math.Vector2)->bool => Math.abs(a.x - b.x) < CoincidentDistance and Math.abs(a.y - b.y) < CoincidentDistance

        // A dropped point leaves the ring for good: it is unfiled from the coincidence grid so
        // it stops matching.
        mtd dropPoint(index: u64)
            where ends .order
        {
            .dupForget(.order[index])
            .order.removeAtOrdered(index)
        }

        var i = 0_u64
        while .order.count - .polyStart >= 3
        {
            let count = .order.count - .polyStart
            if i >= count
            {
                break
            }

            let cur  = .point(.order[.polyStart + i]).v
            let next = .point(.order[.polyStart + (i + 1) % count]).v
            let prev = .point(.order[.polyStart + (i + count - 1) % count]).v
            if closeEnough(cur, next)
            {
                dropPoint(me, .polyStart + (i + 1) % count)
                i = 0
            }
            else if closeEnough(prev, next)
            {
                // Remove the spike tip and one of its equal ends.
                let tip = .polyStart + i
                let end = .polyStart + (i + 1) % count
                dropPoint(me, Math.max(tip, end))
                dropPoint(me, Math.min(tip, end))
                i = 0
            }
            else
            {
                i += 1
            }
        }

        if .order.count - .polyStart < 3
        {
            while .order.count > .polyStart
            {
                dropPoint(me, .order.count - 1)
            }

            .polyStart = .order.count
            return
        }

        // A ring can retain three distinct points and still enclose no area.
        var twiceArea = 0_f64
        var previous  = .point(.order.back()).v
        for i in .polyStart to .order.count - 1
        {
            let current = .point(.order[i]).v
            twiceArea += cast(f64, previous.x) * cast(f64, current.y) - cast(f64, current.x) * cast(f64, previous.y)
            previous  = current
        }

        if Math.isZeroEpsilon(twiceArea)
        {
            while .order.count > .polyStart
            {
                dropPoint(me, .order.count - 1)
            }

            .polyStart = .order.count
            return
        }

        let first = .polyStart
        let count = .order.count - first
        for i in count
        {
            .newEdge(.order[first + i], .order[first + (i + 1) % count])
        }
    }

    // Registers the points of `poly` as one closed polygon border. A repeated final point that is
    // within half a pixel of the first is treated as the closing endpoint and omitted. Borders
    // with fewer than three points are ignored; zero-area borders are ignored when the line closes.
    public mtd addPolyLine(poly: Polygon)
        where ends .order
        where ends .points
        where ends .edges
    {
        .order.grow(.order.count + poly.points.count)
        .points.grow(.points.count + poly.points.count)

        var count = poly.points.count
        if count > 1 and poly.points[0].distanceSquaredTo(poly.points[count - 1]) < 0.5 * 0.5
        {
            count -= 1
        }

        if count < 3
        {
            return
        }

        // Poly2Tri cannot represent two constraints that share a vertex. PDF glyph-like paths
        // nevertheless use touching holes, so separate a repeated point by one thousandth of a
        // path-space pixel toward the contour it belongs to. The perturbation is subpixel even
        // at extreme display scales and turns an undefined topology into the intended tiny
        // bridge of fill between the holes.
        var center: Math.Vector2
        for i in count
        {
            center += poly.points[i]
        }

        if count
        {
            center /= cast(f32, count)
        }

        .startPolyLine()
        for i in count
        {
            var pt = poly.points[i]
            if .dupContains(pt.x, pt.y)
            {
                var direction = Math.Vector2.normalizedOrZero(center - pt)
                if direction.isEqualEpsilon({})
                {
                    direction = {1, 0}
                }

                pt += direction * 0.001
            }

            let p = .newPoint(pt)
            .order.add(p)
            .dupRegister(p)
        }

        .endPolyLine()
    }

    // Triangulates every registered border; read the triangles with [[Pixel.Poly2Tri.Tessellate.takeResult]].
    public mtd triangulate()
        where ends .triIndices
        where ends .order
        where ends .nodes
        where ends .points
        where ends .triangles
    {
        if .order.isEmpty()
        {
            return
        }

        .initTriangulation()
        .createAdvancingFront()
        .sweepPoints()
        if .failedSweep
        {
            return
        }

        .finalizationPolygon()

        .order.add(.head)
        .order.add(.tail)
        .head, .tail = 0
    }

    internal mtd const sweepFailed()->bool => .failedSweep

    mtd sweepPoints()
        where ends .nodes
        where ends .triangles
    {
        for i in 1 until .order.count
        {
            let point = .order[i]
            let node  = .pointEvent(point)
            var edge  = .point(point).firstEdge
            while edge
            {
                .addEdgeEvent2(edge, node)
                if .failedSweep
                {
                    return
                }

                edge = .edge(edge).nextUpper
            }
        }
    }

    // Counts a step of the insertion of an edge. The orientation tolerance can turn the flips of
    // nearly aligned points into a cycle, and each step nests in the one before it.
    private mtd takeEdgeStep()->bool
    {
        const EdgeStepLimit = 2048

        .edgeSteps   += 1
        .failedSweep = .failedSweep or .edgeSteps > EdgeStepLimit
        return not .failedSweep
    }

    mtd addEdgeEvent(ep, eq: PointId, triangle: TriangleId, point: PointId)
    {
        if not .takeEdgeStep()
        {
            return
        }

        if not triangle
        {
            .failedSweep = true
            return
        }

        if .isEdgeSideOfTriangle(triangle, ep, eq)
        {
            return
        }

        let p1 = .triangle(triangle).pointCCW(point)
        let o1 = .orient2d(eq, p1, ep)
        if o1 == .Collinear
        {
            .followCollinearEdge(ep, eq, p1, triangle, point)
            return
        }

        let p2 = .triangle(triangle).pointCW(point)
        let o2 = .orient2d(eq, p2, ep)
        if o2 == .Collinear
        {
            .followCollinearEdge(ep, eq, p2, triangle, point)
            return
        }

        if o1 == o2
        {
            let neighbor = o1 == .CW ? .triangle(triangle).neighborCCW(point) : .triangle(triangle).neighborCW(point)
            .addEdgeEvent(ep, eq, neighbor, point)
        }
        else
        {
            .flipEdgeEvent(ep, eq, triangle, point)
        }
    }

    private mtd followCollinearEdge(ep, eq, next: PointId, triangle: TriangleId, point: PointId)
    {
        // The orientation tolerance can put a point on the edge's line beyond either end.
        // Advancing to that point can reverse the walk. Let the slab fill handle the contour.
        if not .triangle(triangle).contains(eq, next) or (.point(next).v - .point(eq).v).dot(.point(ep).v - .point(next).v) <= 0
        {
            .failedSweep = true
            return
        }

        .triangle(triangle).markConstrainedEdge(eq, next)
        .edge(.edgeEvent.constrainedEdge).q = next
        .addEdgeEvent(ep, next, .triangle(triangle).neighborAcross(point), next)
    }

    mtd flipEdgeEvent(ep, eq: PointId, tri: TriangleId, p: PointId)
    {
        if not .takeEdgeStep()
        {
            return
        }

        var t  = tri
        let ot = .triangle(t).neighborAcross(p)
        if not ot
        {
            .failedSweep = true
            return
        }

        let op = .triangle(ot).oppositePoint(.triangle(t), p)

        if .inScanArea(p, .triangle(t).pointCCW(p), .triangle(t).pointCW(p), op)
        {
            .rotateTrianglePair(t, p, ot, op)
            .mapTriangleToNodes(t)
            .mapTriangleToNodes(ot)

            if p == eq and op == ep
            {
                let constrainedEdge = .edgeEvent.constrainedEdge
                if eq == .edge(constrainedEdge).q and ep == .edge(constrainedEdge).p
                {
                    .triangle(t).markConstrainedEdge(ep, eq)
                    .triangle(ot).markConstrainedEdge(ep, eq)
                    discard .legalize(t)
                    discard .legalize(ot)
                }
            }
            else
            {
                let o = .orient2d(eq, op, ep)
                t = .nextFlipTriangle(o, t, ot, p, op)
                .flipEdgeEvent(ep, eq, t, p)
            }
        }
        else
        {
            let newP = .nextFlipPoint(ep, eq, ot, op)
            .flipScanEdgeEvent(ep, eq, t, ot, newP)
            .addEdgeEvent(ep, eq, t, p)
        }
    }

    mtd nextFlipTriangle(o: Orientation, t, ot: TriangleId, p, op: PointId)->TriangleId
    {
        if o == .CCW
        {
            let edgeIndex = .triangle(ot).edgeIndex(p, op)
            .triangle(ot).delaunayEdge[edgeIndex] = true
            discard .legalize(ot)
            .triangle(ot).clearDelaunayEdges()
            return t
        }

        let edgeIndex = .triangle(t).edgeIndex(p, op)
        .triangle(t).delaunayEdge[edgeIndex] = true
        discard .legalize(t)
        .triangle(t).clearDelaunayEdges()
        return ot
    }

    mtd nextFlipPoint(ep, eq: PointId, ot: TriangleId, op: PointId)->PointId
    {
        let o2d = .orient2d(eq, op, ep)
        if o2d == .CW
        {
            return .triangle(ot).pointCCW(op)
        }

        // A point on the edge leaves no side to flip towards.
        .failedSweep = .failedSweep or o2d == .Collinear
        return .triangle(ot).pointCW(op)
    }

    mtd flipScanEdgeEvent(ep, eq: PointId, flipTriangle: TriangleId, t: TriangleId, p: PointId)
    {
        if not .takeEdgeStep()
        {
            return
        }

        let ot = .triangle(t).neighborAcross(p)
        if not ot
        {
            .failedSweep = true
            return
        }

        let op = .triangle(ot).oppositePoint(.triangle(t), p)
        let p1 = .triangle(flipTriangle).pointCCW(eq)
        let p2 = .triangle(flipTriangle).pointCW(eq)
        if .inScanArea(eq, p1, p2, op)
        {
            .flipEdgeEvent(eq, op, ot, op)
        }
        else
        {
            let newP = .nextFlipPoint(ep, eq, ot, op)
            .flipScanEdgeEvent(ep, eq, flipTriangle, ot, newP)
        }
    }

    mtd addEdgeEvent2(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        .edgeEvent.constrainedEdge = edge
        .edgeEvent.right = .point(.edge(edge).p).x > .point(.edge(edge).q).x

        if .isEdgeSideOfTriangle(.node(node).triangle, .edge(edge).p, .edge(edge).q)
        {
            return
        }

        .fillEdgeEvent(edge, node)
        .addEdgeEvent(.edge(edge).p, .edge(edge).q, .node(node).triangle, .edge(edge).q)
    }

    mtd fillEdgeEvent(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        if .edgeEvent.right
        {
            .fillRightAboveEdgeEvent(edge, node)
        }
        else
        {
            .fillLeftAboveEdgeEvent(edge, node)
        }
    }

    mtd fillRightAboveEdgeEvent(edge: EdgeId, n: NodeId)
        where ends .triangles
    {
        var node = n
        while not .failedSweep and
              .node(node).next and
              .point(.node(.node(node).next).point).x < .point(.edge(edge).p).x
        {
            let adjacent = .node(node).next
            if .orient2d(.edge(edge).q, .node(adjacent).point, .edge(edge).p) == .CCW
            {
                let before = .triangles.count
                .fillRightBelowEdgeEvent(edge, node)
                if .triangles.count == before
                {
                    return
                }
            }
            else
            {
                node = adjacent
            }
        }
    }

    mtd fillRightBelowEdgeEvent(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        if not .failedSweep and .point(.node(node).point).x < .point(.edge(edge).p).x
        {
            let next = .node(node).next
            if not next or not .node(next).next
            {
                .failedSweep = true
                return
            }

            if .orient2d(.node(node).point, .node(next).point, .node(.node(next).next).point) == .CCW
            {
                .fillRightConcaveEdgeEvent(edge, node)
            }
            else
            {
                let before = .triangles.count
                .fillRightConvexEdgeEvent(edge, node)
                if .triangles.count != before
                {
                    .fillRightBelowEdgeEvent(edge, node)
                }
            }
        }
    }

    mtd fillRightConcaveEdgeEvent(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        let remove = .node(node).next
        if not remove or not .node(remove).next
        {
            .failedSweep = true
            return
        }

        .fill(remove)
        let next = .node(node).next
        if next and .node(next).next and .node(next).point != .edge(edge).p
        {
            if .orient2d(.edge(edge).q, .node(next).point, .edge(edge).p) == .CCW
            {
                if .orient2d(.node(node).point, .node(next).point, .node(.node(next).next).point) == .CCW
                {
                    .fillRightConcaveEdgeEvent(edge, node)
                }
            }
        }
    }

    mtd fillRightConvexEdgeEvent(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        let next = .node(node).next
        if not next
        {
            return
        }

        let nextNext = .node(next).next
        if not nextNext or not .node(nextNext).next
        {
            return
        }

        if .orient2d(.node(next).point, .node(nextNext).point, .node(.node(nextNext).next).point) == .CCW
        {
            .fillRightConcaveEdgeEvent(edge, next)
        }
        else
        {
            if .orient2d(.edge(edge).q, .node(nextNext).point, .edge(edge).p) == .CCW
            {
                .fillRightConvexEdgeEvent(edge, next)
            }
        }
    }

    mtd fillLeftAboveEdgeEvent(edge: EdgeId, n: NodeId)
        where ends .triangles
    {
        var node = n
        while not .failedSweep and
              .node(node).prev and
              .point(.node(.node(node).prev).point).x > .point(.edge(edge).p).x
        {
            let adjacent = .node(node).prev
            if .orient2d(.edge(edge).q, .node(adjacent).point, .edge(edge).p) == .CW
            {
                let before = .triangles.count
                .fillLeftBelowEdgeEvent(edge, node)
                if .triangles.count == before
                {
                    return
                }
            }
            else
            {
                node = adjacent
            }
        }
    }

    mtd fillLeftBelowEdgeEvent(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        if not .failedSweep and .point(.node(node).point).x > .point(.edge(edge).p).x
        {
            let prev = .node(node).prev
            if not prev or not .node(prev).prev
            {
                .failedSweep = true
                return
            }

            if .orient2d(.node(node).point, .node(prev).point, .node(.node(prev).prev).point) == .CW
            {
                .fillLeftConcaveEdgeEvent(edge, node)
            }
            else
            {
                let before = .triangles.count
                .fillLeftConvexEdgeEvent(edge, node)
                if .triangles.count != before
                {
                    .fillLeftBelowEdgeEvent(edge, node)
                }
            }
        }
    }

    mtd fillLeftConvexEdgeEvent(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        let prev = .node(node).prev
        if not prev
        {
            return
        }

        let prevPrev = .node(prev).prev
        if not prevPrev or not .node(prevPrev).prev
        {
            return
        }

        if .orient2d(.node(prev).point, .node(prevPrev).point, .node(.node(prevPrev).prev).point) == .CW
        {
            .fillLeftConcaveEdgeEvent(edge, prev)
        }
        else
        {
            if .orient2d(.edge(edge).q, .node(prevPrev).point, .edge(edge).p) == .CW
            {
                .fillLeftConvexEdgeEvent(edge, prev)
            }
        }
    }

    mtd fillLeftConcaveEdgeEvent(edge: EdgeId, node: NodeId)
        where ends .triangles
    {
        let remove = .node(node).prev
        if not remove or not .node(remove).prev
        {
            .failedSweep = true
            return
        }

        .fill(remove)
        let prev = .node(node).prev
        if prev and .node(prev).prev and .node(prev).point != .edge(edge).p
        {
            if .orient2d(.edge(edge).q, .node(prev).point, .edge(edge).p) == .CW
            {
                if .orient2d(.node(node).point, .node(prev).point, .node(.node(prev).prev).point) == .CW
                {
                    .fillLeftConcaveEdgeEvent(edge, node)
                }
            }
        }
    }

    mtd isEdgeSideOfTriangle(triangle: TriangleId, ep, eq: PointId)->bool
    {
        let index = .triangle(triangle).edgeIndex(ep, eq)
        if index != -1
        {
            .triangle(triangle).markConstrainedEdge(index)
            let t = .triangle(triangle).neighbors[index]
            if t
            {
                .triangle(t).markConstrainedEdge(ep, eq)
            }

            return true
        }

        return false
    }

    mtd pointEvent(point: PointId)->NodeId
        where ends .nodes
        where ends .triangles
    {
        let node = .locateNode(point)
        Swag.assert(.node(node).next != 0, "null node")
        let newNode = .newFrontTriangle(point, node)

        // Point coordinates are f32; compare with an f32 epsilon so the test stays in single
        // precision (mixing an f64 epsilon here promotes the f32 operands to f64).
        if .point(point).x <= .point(.node(node).point).x + Math.ConstF32.Epsilon
        {
            .fill(node)
        }

        .fillAdvancingFront(newNode)
        return newNode
    }

    mtd fillAdvancingFront(n: NodeId)
        where ends .triangles
    {
        var node = .node(n).next
        while node and .node(node).next
        {
            if .largeHoleDontFill(node)
            {
                break
            }

            .fill(node)
            node = .node(node).next
        }

        node = .node(n).prev
        while node and .node(node).prev
        {
            if .largeHoleDontFill(node)
            {
                break
            }

            .fill(node)
            node = .node(node).prev
        }

        let nnext = .node(n).next
        if nnext and .node(nnext).next
        {
            let angle = .basinAngle(n)
            if angle < Math.ConstF64.ThreePiBy4
            {
                .fillBasin(n)
            }
        }
    }

    mtd fillBasin(node: NodeId)
        where ends .triangles
    {
        var basin: Basin
        let next = .node(node).next
        if .orient2d(.node(node).point, .node(next).point, .node(.node(next).next).point) == .CCW
        {
            basin.leftNode = .node(next).next
        }
        else
        {
            basin.leftNode = .node(node).next
        }

        let leftNode   = basin.leftNode
        var bottomNode = leftNode
        while .node(bottomNode).next and .point(.node(bottomNode).point).y >= .point(.node(.node(bottomNode).next).point).y
        {
            bottomNode = .node(bottomNode).next
        }

        if bottomNode == leftNode
        {
            return
        }

        var rightNode = bottomNode
        while .node(rightNode).next and .point(.node(rightNode).point).y < .point(.node(.node(rightNode).next).point).y
        {
            rightNode = .node(rightNode).next
        }

        basin.rightNode = rightNode
        if rightNode == bottomNode
        {
            return
        }

        basin.width       = .point(.node(rightNode).point).x - .point(.node(leftNode).point).x
        basin.leftHighest = .point(.node(leftNode).point).y > .point(.node(rightNode).point).y

        .fillBasinReq(bottomNode, ref basin)
    }

    mtd fillBasinReq(n: NodeId, basin: *const Basin)
        where ends .triangles
    {
        var node = n
        if .isShallow(node, basin)
        {
            return
        }

        .fill(node)

        if .node(node).prev == basin.leftNode and .node(node).next == basin.rightNode
        {
            return
        }

        if .node(node).prev == basin.leftNode
        {
            let next = .node(node).next
            let o    = .orient2d(.node(node).point, .node(next).point, .node(.node(next).next).point)
            if o == .CW
            {
                return
            }

            node = next
        }
        else if .node(node).next == basin.rightNode
        {
            let prev = .node(node).prev
            let o    = .orient2d(.node(node).point, .node(prev).point, .node(.node(prev).prev).point)
            if o == .CCW
            {
                return
            }

            node = prev
        }
        else
        {
            if .point(.node(.node(node).prev).point).y < .point(.node(.node(node).next).point).y
            {
                node = .node(node).prev
            }
            else
            {
                node = .node(node).next
            }
        }

        .fillBasinReq(node, basin)
    }

    mtd isShallow(node: NodeId, basin: *const Basin)->bool
    {
        var height: f64
        if basin.leftHighest
        {
            height = .point(.node(basin.leftNode).point).y - .point(.node(node).point).y
        }
        else
        {
            height = .point(.node(basin.rightNode).point).y - .point(.node(node).point).y
        }

        return basin.width > height
    }

    mtd basinAngle(node: NodeId)->f64
    {
        let nextNext = .node(.node(node).next).next
        let ax       = .point(.node(node).point).x - .point(.node(nextNext).point).x
        let ay       = .point(.node(node).point).y - .point(.node(nextNext).point).y
        return Math.atan2(ay, ax)
    }

    mtd largeHoleDontFill(node: NodeId)->bool
    {
        let nextNode = .node(node).next
        let prevNode = .node(node).prev
        if not .angleExceeds90Degrees(.node(node).point, .node(nextNode).point, .node(prevNode).point)
        {
            return false
        }

        if .angleIsNegative(.node(node).point, .node(nextNode).point, .node(prevNode).point)
        {
            return true
        }

        let next2Node = .node(nextNode).next
        if next2Node and not .angleExceedsPlus90DegreesOrIsNegative(.node(node).point, .node(next2Node).point, .node(prevNode).point)
        {
            return false
        }

        let prev2Node = .node(prevNode).prev
        if prev2Node and not .angleExceedsPlus90DegreesOrIsNegative(.node(node).point, .node(nextNode).point, .node(prev2Node).point)
        {
            return false
        }

        return true
    }

    mtd angleIsNegative(origin, pa, pb: PointId)->bool
    {
        let angle = .angle(origin, pa, pb)
        return angle < 0
    }

    mtd angleExceeds90Degrees(origin, pa, pb: PointId)->bool
    {
        let angle = .angle(origin, pa, pb)
        return (angle > Math.ConstF64.PiBy2) or (angle < -Math.ConstF64.PiBy2)
    }

    mtd angleExceedsPlus90DegreesOrIsNegative(origin, pa, pb: PointId)->bool
    {
        let angle = .angle(origin, pa, pb)
        return (angle > Math.ConstF64.PiBy2) or (angle < 0)
    }

    mtd angle(origin, pa, pb: PointId)->f64
    {
        let o = .point(origin).v
        let a = .point(pa).v
        let b = .point(pb).v

        let px = o.x
        let py = o.y
        let ax = a.x - px
        let ay = a.y - py
        let bx = b.x - px
        let by = b.y - py
        let x  = ax * by - ay * bx
        let y  = ax * bx + ay * by
        return Math.atan2(x, y)
    }

    mtd fill(node: NodeId)
        where ends .triangles
    {
        let prev     = .node(node).prev
        let next     = .node(node).next
        let triangle = .newTriangle(.node(prev).point, .node(node).point, .node(next).point)

        .markNeighbors(triangle, .node(prev).triangle)
        .markNeighbors(triangle, .node(node).triangle)

        .node(prev).next = .node(node).next
        .node(next).prev = .node(node).prev

        if not .legalize(triangle)
        {
            .mapTriangleToNodes(triangle)
        }
    }

    mtd newFrontTriangle(point: PointId, node: NodeId)->NodeId
        where ends .nodes
        where ends .triangles
    {
        let oldNext  = .node(node).next
        let triangle = .newTriangle(point, .node(node).point, .node(oldNext).point)

        .markNeighbors(triangle, .node(node).triangle)

        let newNode = .newNode(Node{point: point, triangle: 0, next: oldNext, prev: node, value: .point(point).x})
        .node(oldNext).prev = newNode
        .node(node).next    = newNode

        if not .legalize(triangle)
        {
            .mapTriangleToNodes(triangle)
        }

        return newNode
    }

    mtd orient2d(pa, pb, pc: PointId)->Orientation
    {
        let a        = .point(pa).v
        let b        = .point(pb).v
        let c        = .point(pc).v
        let detleft  = (a.x - c.x) * (b.y - c.y)
        let detright = (a.y - c.y) * (b.x - c.x)
        let val      = detleft - detright
        if Math.isZeroEpsilon(val)
        {
            return Orientation.Collinear
        }

        if val > 0
        {
            return Orientation.CCW
        }

        return Orientation.CW
    }

    mtd inScanArea(pa, pb, pc, pd: PointId)->bool
    {
        let a = .point(pa).v
        let b = .point(pb).v
        let c = .point(pc).v
        let d = .point(pd).v

        let oadb = (a.x - b.x) * (d.y - b.y) - (d.x - b.x) * (a.y - b.y)
        if oadb >= -Math.ConstF64.Epsilon
        {
            return false
        }

        let oadc = (a.x - c.x) * (d.y - c.y) - (d.x - c.x) * (a.y - c.y)
        if oadc <= Math.ConstF64.Epsilon
        {
            return false
        }

        return true
    }

    mtd incircle(pa, pb, pc, pd: PointId)->bool
    {
        let a = .point(pa).v
        let b = .point(pb).v
        let c = .point(pc).v
        let d = .point(pd).v

        let adx = a.x - d.x
        let ady = a.y - d.y
        let bdx = b.x - d.x
        let bdy = b.y - d.y

        let adxbdy = adx * bdy
        let bdxady = bdx * ady
        let oabd   = adxbdy - bdxady

        if oabd <= 0
        {
            return false
        }

        let cdx = c.x - d.x
        let cdy = c.y - d.y

        let cdxady = cdx * ady
        let adxcdy = adx * cdy
        let ocad   = cdxady - adxcdy

        if ocad <= 0
        {
            return false
        }

        let bdxcdy = bdx * cdy
        let cdxbdy = cdx * bdy

        let alift = adx * adx + ady * ady
        let blift = bdx * bdx + bdy * bdy
        let clift = cdx * cdx + cdy * cdy

        let det = alift * (bdxcdy - cdxbdy) + blift * ocad + clift * oabd
        return det > 0
    }

    mtd legalize(t: TriangleId)->bool
    {
        let mine = .triangle(t)
        for i in 3
        {
            if mine.delaunayEdge[i]
            {
                continue
            }

            let ot = mine.neighbors[i]
            if ot
            {
                let other = .triangle(ot)
                let p     = mine.points[i]
                let op    = other.oppositePoint(mine, p)
                let oi    = other.index(op)

                if other.constrainedEdge[oi] or other.delaunayEdge[oi]
                {
                    mine.constrainedEdge[i] = other.constrainedEdge[oi]
                    continue
                }

                let inside = .incircle(p, mine.pointCCW(p), mine.pointCW(p), op)
                if inside
                {
                    mine.delaunayEdge[i]   = true
                    other.delaunayEdge[oi] = true

                    .rotateTrianglePair(t, p, ot, op)

                    var notLegalized = not .legalize(t)
                    if notLegalized
                    {
                        .mapTriangleToNodes(t)
                    }

                    notLegalized = not .legalize(ot)
                    if notLegalized
                    {
                        .mapTriangleToNodes(ot)
                    }

                    mine.delaunayEdge[i]   = false
                    other.delaunayEdge[oi] = false
                    return true
                }
            }
        }

        return false
    }

    mtd rotateTrianglePair(t: TriangleId, p: PointId, ot: TriangleId, op: PointId)
    {
        let first  = .triangle(t)
        let second = .triangle(ot)
        let n1     = first.neighborCCW(p)
        let n2     = first.neighborCW(p)
        let n3     = second.neighborCCW(op)
        let n4     = second.neighborCW(op)

        let ce1 = first.getConstrainedEdgeCCW(p)
        let ce2 = first.getConstrainedEdgeCW(p)
        let ce3 = second.getConstrainedEdgeCCW(op)
        let ce4 = second.getConstrainedEdgeCW(op)

        let de1 = first.getDelaunayEdgeCCW(p)
        let de2 = first.getDelaunayEdgeCW(p)
        let de3 = second.getDelaunayEdgeCCW(op)
        let de4 = second.getDelaunayEdgeCW(op)

        first.legalize(p, op)
        second.legalize(op, p)

        second.setDelaunayEdgeCCW(p, de1)
        first.setDelaunayEdgeCW(p, de2)
        first.setDelaunayEdgeCCW(op, de3)
        second.setDelaunayEdgeCW(op, de4)

        second.setConstrainedEdgeCCW(p, ce1)
        first.setConstrainedEdgeCW(p, ce2)
        first.setConstrainedEdgeCCW(op, ce3)
        second.setConstrainedEdgeCW(op, ce4)

        first.clearNeighbors()
        second.clearNeighbors()
        if n1
        {
            .markNeighbors(ot, n1)
        }

        if n2
        {
            .markNeighbors(t, n2)
        }

        if n3
        {
            .markNeighbors(t, n3)
        }

        if n4
        {
            .markNeighbors(ot, n4)
        }

        .markNeighbors(t, ot)
    }

    mtd mapTriangleToNodes(t: TriangleId)
    {
        for i in 3
        {
            if not .triangle(t).neighbors[i]
            {
                let n = .locatePoint(.triangle(t).pointCW(.triangle(t).points[i]))
                if n
                {
                    .node(n).triangle = t
                }
            }
        }
    }

    mtd locateNode(point: PointId)->NodeId => .locateNodeAt(.point(point).x)

    mtd finalizationPolygon()
        where ends .triIndices
    {
        let headNext = .node(.front.head).next
        var t        = .node(headNext).triangle
        let p        = .node(headNext).point
        while t and not .triangle(t).getConstrainedEdgeCW(p)
        {
            t = .triangle(t).neighborCCW(p)
        }

        if t
        {
            .meshClean(t)
        }
    }

    mtd meshClean(triangle: TriangleId)
        where ends .triIndices
    {
        var stack: Array!{TriangleId}
        stack.add(triangle)

        .triIndices.clear()

        while stack.count
        {
            let id = stack.popBack()
            if not id
            {
                continue
            }

            let t = .triangle(id)
            if t.interior
            {
                continue
            }

            t.interior = true
            .triIndices.add(id)
            for constrained, i in t.constrainedEdge
            {
                if not constrained
                {
                    stack.add(t.neighbors[i])
                }
            }
        }

        // Remove neighbors which are not part of the mesh
        for id in .triIndices
        {
            for e in 3
            {
                let neighbor = .triangle(id).neighbors[e]
                if neighbor and not .triangle(neighbor).interior
                {
                    .triangle(id).neighbors[e] = 0
                }
            }
        }
    }

    mtd initTriangulation()
        where ends .points
    {
        var xmin, xmax = .point(.order[0]).x
        var ymin, ymax = .point(.order[0]).y
        for p in .order
        {
            xmax = Math.max(xmax, .point(p).x)
            xmin = Math.min(xmin, .point(p).x)
            ymax = Math.max(ymax, .point(p).y)
            ymin = Math.min(ymin, .point(p).y)
        }

        const KAlpha = 0.3_f32
        let dx = KAlpha * (xmax - xmin)
        let dy = KAlpha * (ymax - ymin)
        .head = .newPoint({xmin - dx, ymin - dy})
        .tail = .newPoint({xmax + dx, ymin - dy})

        // From the lowest point to the highest one, and from the left to the right on the same height.
        let points = .points.toSlice()
        Slice.sort(.order.toSlice(), func|points|(a, b)
        {
            let p = points[a - 1].v
            let q = points[b - 1].v
            return p.y < q.y ? -1 : p.y > q.y ? 1 : p.x < q.x ? -1 : p.x > q.x ? 1 : 0
        })
    }

    mtd createAdvancingFront()
        where ends .nodes
        where ends .triangles
    {
        let triangle = .newTriangle(.order[0], .head, .tail)
        let corners  = .triangle(triangle).points
        let first    = cast(NodeId, .nodes.count) + 1
        discard .newNode(Node{point: corners[1], triangle: triangle, next: first + 1, prev: 0, value: .point(corners[1]).x})
        discard .newNode(Node{point: corners[0], triangle: triangle, next: first + 2, prev: first, value: .point(corners[0]).x})
        discard .newNode(Node{point: corners[2], triangle: triangle, next: 0, prev: first + 1, value: .point(corners[2]).x})
        .front = {head: first, searchNode: first}
    }

    // Makes two triangles neighbors on the edge that they share.
    mtd markNeighbors(id, otherId: TriangleId)
    {
        let points = .triangle(id).points
        let other  = .triangle(otherId)
        for side in 3
        {
            let p1 = points[side == 0 ? 1 : 0]
            let p2 = points[side == 2 ? 1 : 2]
            if other.contains(p1, p2)
            {
                .triangle(id).neighbors[side] = otherId
                other.markNeighbor(p1, p2, id)
                return
            }
        }
    }

    mtd locatePoint(point: PointId)->NodeId
    {
        let px    = .point(point).x
        let start = .front.searchNode
        var node  = start
        let nx    = .point(.node(start).point).x

        if px == nx
        {
            if point != .node(start).point
            {
                if point == .node(.node(start).prev).point
                {
                    node = .node(start).prev
                }
                else if point == .node(.node(start).next).point
                {
                    node = .node(start).next
                }
                else
                {
                    Swag.assert(false)
                }
            }
        }
        else if px < nx
        {
            node = .node(start).prev
            while node
            {
                if point == .node(node).point
                {
                    break
                }

                node = .node(node).prev
            }
        }
        else
        {
            node = .node(start).next
            while node
            {
                if point == .node(node).point
                {
                    break
                }

                node = .node(node).next
            }
        }

        if node
        {
            .front.searchNode = node
        }

        return node
    }

    mtd locateNodeAt(x: f32)->NodeId
    {
        let start = .front.searchNode
        var node  = start
        if x < .node(start).value
        {
            node = .node(start).prev
            while node
            {
                if x >= .node(node).value
                {
                    .front.searchNode = node
                    return node
                }

                node = .node(node).prev
            }
        }
        else
        {
            node = .node(start).next
            while node
            {
                if x < .node(node).value
                {
                    .front.searchNode = .node(node).prev
                    return .node(node).prev
                }

                node = .node(node).next
            }
        }

        unreachable
    }
}

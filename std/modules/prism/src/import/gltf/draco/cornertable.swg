//! Format: Draco mesh connectivity, version 2.2.
//! Supported: The corner table that edgebreaker decoding builds, and the per-attribute tables that cut it along seams.
//! Role: This file answers the adjacency queries of connectivity decoding, traversal and prediction.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco corner tables, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global namespace Draco

using Core, Core.Errors

// Corners `3f`, `3f + 1` and `3f + 2` belong to face `f`. Every query of an invalid or out-of-range
// index answers [[Prism.Draco.Invalid]], so corrupt adjacency never reads outside the tables.
#[Swag.Inline]
func next(corner: u32)->u32 => corner == Invalid ? Invalid : ((corner + 1) % 3 ? corner + 1 : corner - 2)

#[Swag.Inline]
func previous(corner: u32)->u32 => corner == Invalid ? Invalid : (corner % 3 ? corner - 1 : corner + 2)

struct CornerTable
{
    cornerToVertex: Array!{u32}
    opposites:      Array!{u32}
    vertexCorners:  Array!{u32}     // The left-most corner of each vertex.
}

impl CornerTable
{
    mtd reset(faceCount: u32)
        where ends .cornerToVertex
        where ends .opposites
    {
        let cornerCount = cast(u64, faceCount) * 3
        .cornerToVertex.resize(cornerCount)
        .cornerToVertex.fill(Invalid)
        .opposites.resize(cornerCount)
        .opposites.fill(Invalid)
        .vertexCorners.clear()
    }

    #[Swag.Inline]
    mtd const cornerCount()->u32 => cast(u32, .cornerToVertex.count)

    #[Swag.Inline]
    mtd const faceCount()->u32 => cast(u32, .cornerToVertex.count / 3)

    #[Swag.Inline]
    mtd const vertexCount()->u32 => cast(u32, .vertexCorners.count)

    #[Swag.Inline]
    mtd const opposite(corner: u32)->u32 => cast(u64, corner) < .opposites.count ? .opposites[corner] : Invalid

    #[Swag.Inline]
    mtd const vertex(corner: u32)->u32 => cast(u64, corner) < .cornerToVertex.count ? .cornerToVertex[corner] : Invalid

    #[Swag.Inline]
    mtd const leftMostCorner(vertex: u32)->u32 => cast(u64, vertex) < .vertexCorners.count ? .vertexCorners[vertex] : Invalid

    #[Swag.Inline]
    mtd const swingRight(corner: u32)->u32 => previous(.opposite(previous(corner)))

    #[Swag.Inline]
    mtd const swingLeft(corner: u32)->u32 => next(.opposite(next(corner)))

    #[Swag.Inline]
    mtd const isOnBoundary(vertex: u32)->bool => .swingLeft(.leftMostCorner(vertex)) == Invalid

    // The table as the walks after connectivity decoding read it.
    mtd const view()->TableView => {.cornerToVertex.storage(), .opposites.storage(), .vertexCorners.storage(), .cornerCount(), .vertexCount()}

    // Links two corners as opposite each other. Callers pass corners of the table.
    mtd setOpposites(first, second: u32)
    {
        .opposites[first]  = second
        .opposites[second] = first
    }

    #[Swag.Inline]
    mtd mapCorner(corner, vertex: u32)
    {
        .cornerToVertex[corner] = vertex
    }

    mtd addVertex()->u32
        where ends .vertexCorners
    {
        .vertexCorners.add(Invalid)
        return cast(u32, .vertexCorners.count - 1)
    }

    #[Swag.Inline]
    mtd setLeftMostCorner(vertex, corner: u32)
    {
        if cast(u64, vertex) < .vertexCorners.count
        {
            .vertexCorners[vertex] = corner
        }
    }
}

// How the clockwise swing around a vertex ends, from its left-most corner.
const FanNone  = 0_u8     // The vertex has no corner.
const FanChain = 1_u8     // The swing stops at a boundary.
const FanCycle = 2_u8     // The swing comes back to the left-most corner.
const FanWalk  = 3_u8     // Not gathered: its readers swing through the table themselves.

// The corners around each vertex of a corner table, in the order a clockwise swing from its
// left-most corner meets them, gathered in one walk for the passes that each swing around every
// vertex. A swing longer than a valid table allows is not gathered.
struct VertexFans
{
    corners: Array!{u32}
    starts:  Array!{u32}     // The first corner of each vertex in `corners`, then the end of the last.
    kinds:   Array!{u8}
}

impl VertexFans
{
    mtd build(table: CornerTable)
        where ends .corners
        where ends .starts
    {
        let view        = table.view()
        let vertexCount = cast(u64, view.vertexCount)
        let limit       = cast(u64, view.cornerCount) + 1
        let capacity    = cast(u64, view.cornerCount)
        .corners.clear()
        let corners = .corners.emplaceAddress(view.cornerCount)
        .starts.resize(vertexCount + 1)
        .kinds.resize(vertexCount)
        let starts = .starts.storage()
        let kinds  = .kinds.storage()
        var total  = 0_u64
        for vertex in vertexCount
        {
            starts[vertex] = cast(u32, total)
            let first = view.leftMost[vertex]
            if first == Invalid
            {
                kinds[vertex] = FanNone
                continue
            }

            // A walk that would make a later swing fail is left to that swing.
            var kind = FanWalk
            var at   = total
            if at < capacity
            {
                corners[at] = first
                at += 1
                var swung = view.swingRight(first)
                var steps = 0_u64
                while true
                {
                    if swung == Invalid
                    {
                        kind = FanChain
                        break
                    }

                    if swung == first
                    {
                        kind = FanCycle
                        break
                    }

                    if at >= capacity or steps >= limit
                    {
                        break
                    }

                    corners[at] = swung
                    at          += 1
                    swung       = view.swingRight(swung)
                    steps       += 1
                }
            }

            kinds[vertex] = kind
            if kind != FanWalk
            {
                total = at
            }
        }

        starts[vertexCount] = cast(u32, total)
        .corners.count      = total
    }

    // Where the swing from `start`, a corner of `vertex`, begins in the gathered fan of the vertex:
    // at the left-most corner for any fan, anywhere on a cycle. Swag.U64.Max when it was not gathered.
    mtd const find(vertex: u64, start, leftMost: u32)->u64
    {
        let kind = .kinds[vertex]
        if kind == FanWalk or kind == FanNone
        {
            return Swag.U64.Max
        }

        if start == leftMost
        {
            return 0
        }

        if kind == FanCycle
        {
            let fan = .corners.storage()
            for at in .starts[vertex] until .starts[vertex + 1]
            {
                if fan[at] == start
                {
                    return cast(u64, at - .starts[vertex])
                }
            }
        }

        return Swag.U64.Max
    }
}

// The corner table of one attribute: the mesh table cut along the edges where the attribute's
// values differ, with its own vertices on each side of a seam.
struct AttributeTable
{
    edgeOnSeam:     Array!{bool}
    vertexOnSeam:   Array!{bool}
    opposites:      Array!{u32}     // The opposites of the mesh table, invalid across a seam.
    cornerToVertex: Array!{u32}
    vertexCorners:  Array!{u32}
}

impl AttributeTable
{
    mtd initEmpty(table: CornerTable)
        where ends .cornerToVertex
        where ends .edgeOnSeam
        where ends .vertexOnSeam
    {
        .edgeOnSeam.resize(cast(u64, table.cornerCount()))
        .vertexOnSeam.resize(cast(u64, table.vertexCount()))
        .cornerToVertex.resize(cast(u64, table.cornerCount()))
        .cornerToVertex.fill(Invalid)
        .vertexCorners.clear()
    }

    // Marks the edge of `corner`, a corner of the table, and the edge across it as a seam.
    mtd addSeamEdge(table: CornerTable, corner: u32)
    {
        .markSeamCorner(table, corner)
        let opposite = table.opposite(corner)
        if opposite != Invalid
        {
            .markSeamCorner(table, opposite)
        }
    }

    mtd markSeamCorner(table: CornerTable, corner: u32)
    {
        if cast(u64, corner) >= .edgeOnSeam.count
        {
            return
        }

        .edgeOnSeam[corner] = true
        let first  = table.vertex(next(corner))
        let second = table.vertex(previous(corner))
        if cast(u64, first) < .vertexOnSeam.count
        {
            .vertexOnSeam[first] = true
        }

        if cast(u64, second) < .vertexOnSeam.count
        {
            .vertexOnSeam[second] = true
        }
    }

    #[Swag.Inline]
    mtd const isVertexOnSeam(vertex: u32)->bool => cast(u64, vertex) < .vertexOnSeam.count and .vertexOnSeam[vertex]

    // Numbers the attribute vertices: base vertices in order, and inside each base vertex one more
    // every time a clockwise swing crosses a seam.
    mtd recomputeVertices(table: CornerTable, fans: VertexFans) fail
        where ends .opposites
        where ends .vertexCorners
    {
        // The seams cut the opposites once, so that every later walk reads one array. A seam
        // turns the opposite into all ones, which is [[Prism.Draco.Invalid]].
        let cornerCount = table.cornerCount()
        .opposites.resize(cast(u64, cornerCount))
        let cutOpposites  = .opposites.storage()
        let baseOpposites = table.opposites.storage()
        let seams         = .edgeOnSeam.storage()
        for corner in cornerCount
        {
            cutOpposites[corner] = baseOpposites[corner] | (Invalid * cast(u32, seams[corner]))
        }

        let base     = table.view()
        let cut      = TableView{table.cornerToVertex.storage(), cutOpposites, NoEntries.buffer, cornerCount, 0}
        let vertices = .cornerToVertex.storage()
        let limit    = cast(u64, cornerCount) + 1
        var count    = 0_u32
        for vertex in base.vertexCount
        {
            let corner = base.leftMostCorner(vertex)
            if corner == Invalid
            {
                continue
            }

            var attributeVertex = count
            count += 1
            var first = corner
            if .isVertexOnSeam(vertex)
            {
                var swung = cut.swingLeft(first)
                var steps = 0_u64
                while swung != Invalid
                {
                    first = swung
                    swung = cut.swingLeft(swung)
                    steps += 1
                    if swung == corner or steps > limit
                    {
                        fail InvalidFormatError{"Draco attribute seams do not close around a vertex"}
                    }
                }
            }

            vertices[first] = attributeVertex
            .vertexCorners.add(first)

            // The swing from `first` follows the gathered fan from where `first` sits in it.
            let position = fans.find(vertex, first, corner)
            if position != Swag.U64.Max
            {
                let fan      = fans.corners.storage() + fans.starts[vertex]
                let fanCount = cast(u64, fans.starts[vertex + 1] - fans.starts[vertex])
                for step in 1 until fanCount
                {
                    let at    = position + step
                    let swung = fan[at < fanCount ? at : at - fanCount]
                    if seams[next(swung)]
                    {
                        attributeVertex = count
                        count += 1
                        .vertexCorners.add(swung)
                    }

                    vertices[swung] = attributeVertex
                }

                continue
            }

            var swung = base.swingRight(first)
            var steps = 0_u64
            while swung != Invalid and swung != first
            {
                if seams[next(swung)]
                {
                    attributeVertex = count
                    count += 1
                    .vertexCorners.add(swung)
                }

                vertices[swung] = attributeVertex
                swung = base.swingRight(swung)
                steps += 1
                if steps > limit
                {
                    fail InvalidFormatError{"Draco corners do not close around a vertex"}
                }
            }
        }
    }

    // The table as the walks of the attribute read it, once its vertices are numbered.
    mtd const view()->TableView => {.cornerToVertex.storage(), .opposites.storage(), .vertexCorners.storage(), cast(u32, .cornerToVertex.count), cast(u32, .vertexCorners.count)}
}

// What an empty view reads, which no query does: its counts are zero.
const NoEntries: [1] u32 = [Invalid]

// The table one traversal or prediction walks: the mesh table, or an attribute table over it.
// It reads the arrays of its table, which no longer change once connectivity is decoded, and
// every query of an out-of-range index answers [[Prism.Draco.Invalid]].
struct TableView
{
    vertices:    [*] const u32 = NoEntries.buffer     // The vertex of each corner.
    opposites:   [*] const u32 = NoEntries.buffer     // The opposite of each corner, invalid across a seam.
    leftMost:    [*] const u32 = NoEntries.buffer     // The left-most corner of each vertex.
    cornerCount: u32
    vertexCount: u32
}

impl TableView
{
    #[Swag.Inline]
    mtd const faceCount()->u32 => .cornerCount / 3

    #[Swag.Inline]
    mtd const opposite(corner: u32)->u32 => corner < .cornerCount ? .opposites[corner] : Invalid

    #[Swag.Inline]
    mtd const vertex(corner: u32)->u32 => corner < .cornerCount ? .vertices[corner] : Invalid

    #[Swag.Inline]
    mtd const leftMostCorner(vertex: u32)->u32 => vertex < .vertexCount ? .leftMost[vertex] : Invalid

    #[Swag.Inline]
    mtd const swingRight(corner: u32)->u32 => previous(.opposite(previous(corner)))

    #[Swag.Inline]
    mtd const swingLeft(corner: u32)->u32 => next(.opposite(next(corner)))

    #[Swag.Inline]
    mtd const leftCorner(corner: u32)->u32 => .opposite(previous(corner))

    #[Swag.Inline]
    mtd const rightCorner(corner: u32)->u32 => .opposite(next(corner))

    // A missing corner answers true: swinging from an invalid corner stays invalid.
    #[Swag.Inline]
    mtd const isOnBoundary(vertex: u32)->bool => .swingLeft(.leftMostCorner(vertex)) == Invalid
}

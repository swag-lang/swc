//! Format: Draco mesh connectivity, version 2.2.
//! Supported: The corner table that edgebreaker decoding builds, and the per-attribute tables that cut it along seams.
//! Role: This file answers the adjacency queries of connectivity decoding, traversal and prediction.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco corner tables, https://github.com/google/draco
// @NOTICE: /bin/THIRDPARTY.md#draco

#global namespace Draco

using Core, Core.Errors

// Corners `3f`, `3f + 1` and `3f + 2` belong to face `f`. Every query of an invalid or out-of-range
// index answers [[Prism.Draco.Invalid]], so corrupt adjacency never reads outside the tables.
#[Swag.Inline]
func next(corner: u32)->u32
{
    if corner == Invalid
    {
        return Invalid
    }

    return (corner + 1) % 3 ? corner + 1 : corner - 2
}

#[Swag.Inline]
func previous(corner: u32)->u32
{
    if corner == Invalid
    {
        return Invalid
    }

    return corner % 3 ? corner - 1 : corner + 2
}

struct CornerTable
{
    cornerToVertex: Array!{u32}
    opposites:      Array!{u32}
    vertexCorners:  Array!{u32}     // The left-most corner of each vertex.
}

impl CornerTable
{
    mtd reset(faceCount: u32)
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

// The corner table of one attribute: the mesh table cut along the edges where the attribute's
// values differ, with its own vertices on each side of a seam.
struct AttributeTable
{
    edgeOnSeam:     Array!{bool}
    vertexOnSeam:   Array!{bool}
    cornerToVertex: Array!{u32}
    vertexCorners:  Array!{u32}
}

impl AttributeTable
{
    mtd initEmpty(table: CornerTable)
    {
        .edgeOnSeam.resize(cast(u64, table.cornerCount()))
        .vertexOnSeam.resize(cast(u64, table.vertexCount()))
        .cornerToVertex.resize(cast(u64, table.cornerCount()))
        .cornerToVertex.fill(Invalid)
        .vertexCorners.clear()
    }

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
    mtd const isEdgeOnSeam(corner: u32)->bool => cast(u64, corner) < .edgeOnSeam.count and .edgeOnSeam[corner]

    #[Swag.Inline]
    mtd const isVertexOnSeam(vertex: u32)->bool => cast(u64, vertex) < .vertexOnSeam.count and .vertexOnSeam[vertex]

    // Numbers the attribute vertices: base vertices in order, and inside each base vertex one more
    // every time a clockwise swing crosses a seam.
    mtd recomputeVertices(table: CornerTable) fail
    {
        let limit = cast(u64, table.cornerCount()) + 1
        var count = 0_u32
        for vertex in table.vertexCount()
        {
            let corner = table.leftMostCorner(vertex)
            if corner == Invalid
            {
                continue
            }

            var attributeVertex = count
            count += 1
            var first = corner
            if .isVertexOnSeam(vertex)
            {
                var swung = .swingLeft(table, first)
                var steps = 0_u64
                while swung != Invalid
                {
                    first = swung
                    swung = .swingLeft(table, swung)
                    steps += 1
                    if swung == corner or steps > limit
                    {
                        fail InvalidFormatError{"Draco attribute seams do not close around a vertex"}
                    }
                }
            }

            .cornerToVertex[first] = attributeVertex
            .vertexCorners.add(first)
            var swung = table.swingRight(first)
            var steps = 0_u64
            while swung != Invalid and swung != first
            {
                if .isEdgeOnSeam(next(swung))
                {
                    attributeVertex = count
                    count += 1
                    .vertexCorners.add(swung)
                }

                .cornerToVertex[swung] = attributeVertex
                swung = table.swingRight(swung)
                steps += 1
                if steps > limit
                {
                    fail InvalidFormatError{"Draco corners do not close around a vertex"}
                }
            }
        }
    }

    #[Swag.Inline]
    mtd const opposite(table: CornerTable, corner: u32)->u32 => .isEdgeOnSeam(corner) ? Invalid : table.opposite(corner)

    #[Swag.Inline]
    mtd const swingLeft(table: CornerTable, corner: u32)->u32 => next(.opposite(table, next(corner)))
}

// The table one traversal or prediction walks: the mesh table, or an attribute table over it.
struct TableView
{
    base:      maybe *CornerTable
    attribute: maybe *AttributeTable
}

impl TableView
{
    #[Swag.Inline]
    mtd const faceCount()->u32 => .base!.faceCount()

    mtd const vertexCount()->u32
    {
        if .attribute
        {
            return cast(u32, .attribute.vertexCorners.count)
        }

        return .base!.vertexCount()
    }

    #[Swag.Inline]
    mtd const opposite(corner: u32)->u32
    {
        if .attribute and .attribute.isEdgeOnSeam(corner)
        {
            return Invalid
        }

        return .base!.opposite(corner)
    }

    #[Swag.Inline]
    mtd const vertex(corner: u32)->u32
    {
        if .attribute
        {
            return cast(u64, corner) < .attribute.cornerToVertex.count ? .attribute.cornerToVertex[corner] : Invalid
        }

        return .base!.vertex(corner)
    }

    #[Swag.Inline]
    mtd const leftMostCorner(vertex: u32)->u32
    {
        if .attribute
        {
            return cast(u64, vertex) < .attribute.vertexCorners.count ? .attribute.vertexCorners[vertex] : Invalid
        }

        return .base!.leftMostCorner(vertex)
    }

    #[Swag.Inline]
    mtd const swingRight(corner: u32)->u32 => previous(.opposite(previous(corner)))

    #[Swag.Inline]
    mtd const swingLeft(corner: u32)->u32 => next(.opposite(next(corner)))

    #[Swag.Inline]
    mtd const leftCorner(corner: u32)->u32 => .opposite(previous(corner))

    #[Swag.Inline]
    mtd const rightCorner(corner: u32)->u32 => .opposite(next(corner))

    mtd const isOnBoundary(vertex: u32)->bool
    {
        let corner = .leftMostCorner(vertex)
        return corner == Invalid or .swingLeft(corner) == Invalid
    }
}

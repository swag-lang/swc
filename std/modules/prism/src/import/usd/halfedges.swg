#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Marks a corner with no other side, or a point without corners.
const NoCorner = Swag.U32.Max

// Sharpness from which an edge or a point stays sharp at every level, after OpenSubdiv.
const InfinitelySharp = 10_f32

// The faces of a mesh as half edges. The half edge of a corner goes from its point to the one of
// the next corner of the face.
struct HalfEdges
{
    pointCount:     u64
    faceStarts:     Array!{u32}     // First corner of each face, then the number of corners.
    points:         Array!{u32}     // Point of each corner.
    faces:          Array!{u32}     // Face of each corner.
    edges:          Array!{u32}     // Edge of each corner.
    twins:          Array!{u32}     // Corner that runs along the same edge the other way, or `NoCorner` at a boundary.
    edgeCorners:    Array!{u32}     // One corner of each edge.
    edgeSharpness:  Array!{f32}     // Zero for a smooth edge.
    pointSharpness: Array!{f32}
    firstCorners:   Array!{u32}     // One corner of each point, or `NoCorner`.
    cornerCounts:   Array!{u32}     // Number of corners at each point.
}

// The corners around a point, turning from the front of each face to its left.
struct CornerRing
{
    corners:  Array!{u32}
    isClosed: bool     // Whether the last face touches the first.
    isWhole:  bool     // Whether the ring holds every corner of the point; false where a mesh meets itself.
}

impl HalfEdges
{
    // Joins the faces that run along the same two points in opposite ways. `faceStarts` and
    // `points` are as in the result; every face has three corners at least.
    //
    // An edge of more than two faces, or of two faces turned opposite ways, joins none of them.
    func create(faceStarts, points: #move Array!{u32}, pointCount: u64)->HalfEdges
    {
        var result: #returntype
        result.pointCount = pointCount
        result.faceStarts = #move faceStarts
        result.points     = #move points
        let cornerCount = result.points.count
        result.edges.resize(cornerCount)
        result.twins.resize(cornerCount)
        result.twins.fill(NoCorner)

        // Find the edges by their two points, in a table of one more than their index.
        var slotCount = 16_u64
        while slotCount < cornerCount * 2
        {
            slotCount *= 2
        }

        var slots:     Array!{u32}
        var sideCount: Array!{u32}
        slots.resize(slotCount)
        for face in result.faceStarts.count - 1
        {
            let last = result.faceStarts[face + 1]
            for corner in result.faceStarts[face] until last
            {
                result.faces.add(cast(u32, face))
                let from = result.points[corner]
                let goal = result.points[result.next(corner)]
                let low  = cast(u64, Math.min(from, goal))
                var hash = ((low << 32) | Math.max(from, goal)) * #wrap 0x9E37_79B9_7F4A_7C15
                hash = (hash ^ (hash >> 32)) & (slotCount - 1)
                var edge = NoCorner
                while slots[hash]
                {
                    let known = slots[hash] - 1
                    let other = result.edgeCorners[known]
                    let start = result.points[other]
                    let stop  = result.points[result.next(other)]
                    if (start == from and stop == goal) or (start == goal and stop == from)
                    {
                        edge = known
                        break
                    }

                    hash = (hash + 1) & (slotCount - 1)
                }

                if edge == NoCorner
                {
                    edge        = cast(u32, result.edgeCorners.count)
                    slots[hash] = edge + 1
                    result.edgeCorners.add(corner)
                    sideCount.add(0)
                }

                result.edges[corner] = edge
                sideCount[edge]      += 1
                let other = result.edgeCorners[edge]
                if sideCount[edge] == 2 and result.points[other] == goal and from != goal
                {
                    result.twins[corner] = other
                    result.twins[other]  = corner
                }
                else if sideCount[edge] > 2 and result.twins[other] != NoCorner
                {
                    result.twins[result.twins[other]] = NoCorner
                    result.twins[other] = NoCorner
                }
            }
        }

        result.edgeSharpness.resize(result.edgeCorners.count)
        result.pointSharpness.resize(pointCount)
        result.linkPoints()
        return result
    }

    // Finds a corner of each point and counts them, once `points` is filled.
    mtd linkPoints()
        where ends .cornerCounts
        where ends .firstCorners
    {
        .firstCorners.resize(.pointCount)
        .firstCorners.fill(NoCorner)
        .cornerCounts.resize(.pointCount)
        for point, corner in .points
        {
            .cornerCounts[point] += 1
            if .firstCorners[point] == NoCorner
            {
                .firstCorners[point] = cast(u32, corner)
            }
        }
    }

    mtd const faceCount()->u64 => .faceStarts.count - 1

    // Returns the corner after `corner` in its face.
    #[Swag.Inline]
    mtd const next(corner: u32)->u32
    {
        let face = .faces[corner]
        return corner + 1 == .faceStarts[face + 1] ? .faceStarts[face] : corner + 1
    }

    // Returns the corner before `corner` in its face.
    #[Swag.Inline]
    mtd const previous(corner: u32)->u32
    {
        let face = .faces[corner]
        return corner == .faceStarts[face] ? .faceStarts[face + 1] - 1 : corner - 1
    }

    // Returns the sharpness of the edge of `corner`: a boundary is always sharp.
    #[Swag.Inline]
    mtd const sharpnessAt(corner: u32)->f32
    {
        return .twins[corner] == NoCorner ? InfinitelySharp : .edgeSharpness[.edges[corner]]
    }

    // Replaces `ring` with the corners around `point`, which has some. An open ring starts at the
    // boundary.
    mtd const readRing(point: u64, ring: *CornerRing)
        where ends ring.corners
    {
        let first = .firstCorners[point]
        let count = .cornerCounts[point]
        ring.corners.clear()
        ring.isClosed = false

        // Turn back to the boundary, if there is one.
        var start = first
        for _ in count
        {
            let twin = .twins[start]
            if twin == NoCorner
            {
                break
            }

            start = .next(twin)
            if start == first
            {
                ring.isClosed = true
                break
            }
        }

        var corner = start
        for _ in count
        {
            ring.corners.add(corner)
            corner = .twins[.previous(corner)]
            if corner == NoCorner or corner == start
            {
                break
            }
        }

        ring.isWhole = ring.corners.count == count
    }
}

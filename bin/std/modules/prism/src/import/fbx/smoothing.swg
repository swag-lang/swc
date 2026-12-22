#global namespace Fbx

using Core, Core.Math

// The normals of the polygons that smoothing groups link around one control point.
private struct MaskSum
{
    mask: u32
    sum:  Vector3
}

// An edge polygons blend their normals across: a corner of the first polygon at each of its ends.
private struct SmoothEdge
{
    corners: [2] u32 = [Missing, Missing]
}

// Computes the normals of a mesh from the polygons or the edges its file marks as smooth.
private struct Smoother
{
    source: *GeometrySource
    shares: Array!{Vector3}     // Normal of the polygon of each corner, as long as it counts there.
    owners: Array!{u32}         // Corner standing for the group of each corner, which edges join.
}

// Gives `source` the normals its `LayerElementSmoothing` describes. A mesh without one keeps no
// normals, and is shaded flat.
func smoothNormals(document: *const Document, source: *GeometrySource, element: u32) fail
{
    let layer   = document.child(element, "LayerElementSmoothing")
    let mapping = document.text(document.child(layer, "MappingInformationType"))
    let isEdges = mapping == "ByEdge"
    if not isEdges and mapping != "ByPolygon"
    {
        return
    }

    let limit  = source.corners.count
    let values = try document.integers(document.child(layer, "Smoothing"), limit)
    var isFlat = true
    for value in values where value != 0
    {
        isFlat = false
        break
    }

    if isFlat
    {
        return
    }

    var smoother = Smoother{source: source}
    smoother.measure(byArea: isEdges)
    let sums = isEdges ? try smoother.sumEdges(try document.integers(document.child(element, "Edges"), limit), values) :
               try smoother.sumMasks(values)
    var normals = Attribute{name: "Smoothing", mapping: .Corner, width: 3}
    normals.values.reserve(sums.count * 3)
    for sum in sums
    {
        normals.values.add([cast(f64, sum.x), cast(f64, sum.y), cast(f64, sum.z)])
    }

    source.normals = #move normals
}

private impl Smoother
{
    // Computes the share of every corner in the normal of its control point: the angle of the
    // polygon there, and its area when `byArea` is set. 3ds Max, which writes smoothing groups,
    // counts the angle alone, and Maya, which writes edges, counts both.
    mtd measure(byArea: bool)
    {
        let source = .source
        var positions: Array!{Vector3}
        .shares.reserve(source.corners.count)
        for polygon in source.polygons
        {
            positions.clear()
            for corner in polygon.first until polygon.first + polygon.count
            {
                positions.add(source.points[source.corners[corner]])
            }

            let area   = polygonNormal(positions.toSlice())
            let normal = byArea ? area : area.normalizedOrZero()
            for position, index in positions
            {
                let before = (positions[index ? index - 1 : positions.count - 1] - position).normalizedOrZero()
                let after  = (positions[index + 1 < positions.count ? index + 1 : 0] - position).normalizedOrZero()
                let angle  = before.isZero() or after.isZero() ? 0_f32 : Math.acos(Math.clamp(before.dot(after), -1, 1))
                .shares.add(normal * angle)
            }
        }
    }

    // Blends the polygons around each control point that have a smoothing group in common, one bit
    // of their mask per group, or that others link so. A corner without a group is left at zero.
    mtd sumMasks(masks: Array!{s64})->Array!{Vector3} fail
    {
        let source = .source
        if masks.count < source.polygons.count
        {
            fail invalidError("FBX smoothing groups cover % polygons of %", masks.count, source.polygons.count)
        }

        // List the corners of each control point with a counting sort.
        var starts:      Array!{u32}
        var next:        Array!{u32}
        var order:       Array!{u32}
        var cornerMasks: Array!{u32}
        starts.resize(source.points.count + 1)
        for point in source.corners
        {
            starts[point + 1] += 1
        }

        for index in source.points.count
        {
            starts[index + 1] += starts[index]
        }

        next.add(starts.toSlice())
        order.resize(source.corners.count)
        for point, corner in source.corners
        {
            order[next[point]] = cast(u32, corner)
            next[point]        += 1
        }

        cornerMasks.reserve(source.corners.count)
        for polygon, index in source.polygons
        {
            for polygon.count
            {
                cornerMasks.add(cast(u32, masks[index] & 0xFFFF_FFFF))
            }
        }

        var result: #returntype
        var groups: Array!{MaskSum}
        result.resize(source.corners.count)
        for point in source.points.count
        {
            groups.clear()
            for slot in starts[point] until starts[point + 1]
            {
                // The masks of the groups never meet, so there are at most 32 of them.
                let corner = order[slot]
                var linked = MaskSum{cornerMasks[corner], .shares[corner]}
                for index in reversed(groups.count) where groups[index].mask & linked.mask
                {
                    linked.mask |= groups[index].mask
                    linked.sum  += groups[index].sum
                    groups.removeAt(index)
                }

                if linked.mask
                {
                    groups.add(linked)
                }
            }

            for slot in starts[point] until starts[point + 1]
            {
                let corner = order[slot]
                for group in groups where group.mask & cornerMasks[corner]
                {
                    result[corner] = group.sum
                }
            }
        }

        return result
    }

    // Blends the polygons around each control point that smooth edges link to each other. An edge
    // is named by the corner that starts it, and one the file does not list is sharp.
    mtd sumEdges(edges, smooth: Array!{s64})->Array!{Vector3} fail
    {
        let source = .source
        .owners.reserve(source.corners.count)
        for corner in cast(u32, source.corners.count)
        {
            .owners.add(corner)
        }

        var nexts: Array!{u32}     // Corner after each one, around its polygon.
        nexts.reserve(source.corners.count)
        for polygon in source.polygons
        {
            for corner in polygon.first until polygon.first + polygon.count
            {
                nexts.add(corner + 1 < polygon.first + polygon.count ? corner + 1 : polygon.first)
            }
        }

        func keyOf(a, b: u32)->u64 => (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)

        var links: HashTable!{u64, SmoothEdge}
        for value, index in smooth where value != 0 and index < edges.count
        {
            if cast #bit (u64, edges[index]) >= source.corners.count
            {
                fail invalidError("FBX edge refers to corner % of %", edges[index], source.corners.count)
            }

            let corner = cast(u32, edges[index])
            links.add(keyOf(source.corners[corner], source.corners[nexts[corner]]), {})
        }

        for point, corner in source.corners
        {
            let next = nexts[corner]
            let link = links.tryFind(keyOf(point, source.corners[next]))
            if not link
            {
                continue
            }

            let isReversed = point > source.corners[next]
            for end, index in [isReversed ? next : cast(u32, corner), isReversed ? cast(u32, corner) : next]
            {
                if link.value.corners[index] == Missing
                {
                    link.value.corners[index] = end
                }
                else
                {
                    .owners[.ownerOf(end)] = .ownerOf(link.value.corners[index])
                }
            }
        }

        var sums:   Array!{Vector3}
        var result: #returntype
        sums.resize(source.corners.count)
        for share, corner in .shares
        {
            sums[.ownerOf(cast(u32, corner))] += share
        }

        result.reserve(source.corners.count)
        for corner in cast(u32, source.corners.count)
        {
            result.add(sums[.ownerOf(corner)])
        }

        return result
    }

    // Returns the corner standing for the group of `corner`, and shortens the way to it.
    mtd ownerOf(corner: u32)->u32
    {
        var result = corner
        while .owners[result] != result
        {
            .owners[result] = .owners[.owners[result]]
            result = .owners[result]
        }

        return result
    }
}

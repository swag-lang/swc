#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math, Swag

// The normals of the polygons that smoothing groups link around one point.
private struct MaskSum
{
    mask: u32
    sum:  Vector3
}

// Blends the polygons around each point that have a smoothing group in common, one bit of their mask
// per group, or that others link so.
//
// `corners` names the point of each corner, below `pointCount`, `shares` what its polygon gives to the
// normal there, and `masks` the groups of the polygon. Returns a sum per corner, zero for one without
// a group.
func groupedNormals(corners: [..] const u32, shares: [..] const Vector3, masks: [..] const u32, pointCount: u64)->Array!{Vector3}
{
    // List the corners of each point with a counting sort.
    var starts: Array!{u32}
    var next:   Array!{u32}
    var order:  Array!{u32}
    starts.resize(pointCount + 1)
    for point in corners
    {
        starts[point + 1] += 1
    }

    for index in pointCount
    {
        starts[index + 1] += starts[index]
    }

    next.add(starts.toSlice())
    order.resize(corners.count)
    for point, corner in corners
    {
        order[next[point]] = cast(u32, corner)
        next[point]        += 1
    }

    var result: #returntype
    var groups: Array!{MaskSum}
    result.resize(corners.count)
    for point in pointCount
    {
        groups.clear()
        for slot in starts[point] until starts[point + 1]
        {
            // The masks of the groups never meet, so there are at most 32 of them.
            let corner = order[slot]
            var linked = MaskSum{masks[corner], shares[corner]}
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
            for group in groups where group.mask & masks[corner]
            {
                result[corner] = group.sum
            }
        }
    }

    return result
}

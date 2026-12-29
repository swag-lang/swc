#global #[Swag.StrictSafety]
#global internal
#global namespace Svg

using Core, Core.Math

// A path that text follows, in drawing space, with the length from its start to each point.
struct TextPath
{
    points:  Array!{Vector2}
    lengths: Array!{f32}
    offset:  f32     // Where the text starts.
}

impl TextPath
{
    mtd const length()->f32 => .lengths.isEmpty() ? 0 : .lengths.back()

    // Returns the point at a distance from the start, between zero and the length, and the direction there.
    mtd const locate(distance: f32)->struct { point, direction: Vector2 }
    {
        // The first point that is at least as far. A gap between two contours has no length, so no segment is a gap.
        var first = 1_u64
        var last  = .lengths.count - 1
        while first < last
        {
            let middle = first + (last - first) / 2
            if .lengths[middle] < distance
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        while first + 1 < .lengths.count and .lengths[first] == .lengths[first - 1]
        {
            first += 1
        }

        let from = .points[first - 1]
        let span = .lengths[first] - .lengths[first - 1]
        let step = span > 0 ? (.points[first] - from) / span : Vector2{1, 0}
        return {from + step * (distance - .lengths[first - 1]), step}
    }
}

// Lists the points of a path and the length up to each of them.
func measureTextPath(paths: *LinePathList, points: *Array!{Vector2}, lengths: *Array!{f32})
    where ends lengths
    where ends points
    where ends any LinePath.polygon.points
    where ends any LinePath.triangleOffsets
    where ends any LinePath.triangleInsetVertices
    where ends paths.paths
{
    // The curves stay smooth at the size of a large screen, whatever the units of the drawing are.
    const Resolution = 4096.0_f32
    let bounds = paths.controlBounds()
    let extent = Math.max(bounds.width, bounds.height)
    if not Math.isFinite(extent) or not (extent > 0)
    {
        return
    }

    var length = 0.0_f64
    for ref owner in paths.paths
    {
        let path = owner.getMutable()
        path.flattenPoints(.Normal, Resolution / extent)
        let contour = path.polygon.points.toSlice()
        var count   = contour.count
        if count < 2
        {
            continue
        }

        for index in count + (path.isClosed ? 1_u64 : 0)
        {
            let point = contour[index % count]
            if index
            {
                length += (point - deref points.backPtr()).length()
            }

            points.add(point)
            lengths.add(cast(f32, length))
        }
    }
}

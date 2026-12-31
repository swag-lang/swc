#global internal

using Core, Core.Math

// Resamples the triangles of leaves and grass (std.prism.geometry.112).
//
// Collapsing the edges of a surface that is mostly border erases thin parts first and leaves
// holes that grow with the distance. Here each output rectangle, two triangles, stands for a
// compact set of neighbouring input triangles instead: it keeps their area, their centroid, their
// mean orientation and their spread along two axes. The share of a pixel the surface covers then
// survives every level, whatever the connectivity.
//
// Rectangles share no vertex. Each corner names the source vertex nearest to it, whose attributes
// it takes, and has a position of its own.
struct AggregateSurface
{
    corners:  Array!{Vector3}     // Three positions per triangle.
    vertices: Array!{u32}         // Source vertex of each corner.
    area:     f32                 // Area of the triangles added.
}

impl AggregateSurface
{
    // Adds a triangle. One without area covers nothing and is left out.
    mtd add(points: [3] Vector3, sources: [3] u32)
    {
        let area = (points[1] - points[0]).cross(points[2] - points[0]).length() * 0.5
        if area > 0 and Math.isFinite(area)
        {
            .area += area
            .corners.add(points)
            .vertices.add(sources)
        }
    }

    mtd const count()->u64 => .vertices.count / 3

    // Returns `target` triangles covering what the triangles added do, neighbours next to each
    // other, the largest distance from the centre of a set to one of its corners, and the share of
    // the area that no other triangle of its set hides. `gain` scales the area they cover.
    mtd const resampled(target: u64, gain: f32)->struct {surface: AggregateSurface, error: f32, visible: f32}
    {
        var result: #returntype
        var work = Resampler{source: me, target: ref result.surface, gain: gain}
        work.order.reserve(.count())
        for triangle in .count()
        {
            work.order.add(cast(u32, triangle))
        }

        work.split(0, work.order.count, target)
        result.error   = work.error
        result.visible = .area > 0 ? Math.min(work.visible / .area, 1) : 1
        return result
    }
}

private struct Resampler
{
    source:  *const AggregateSurface
    target:  *AggregateSurface
    order:   Array!{u32}
    keys:    Array!{u64}
    sorted:  Array!{u32}
    error:   f32
    gain:    f32
    visible: f32     // Area left once the triangles of a set that hide each other count once.
}

// Moments of a set of triangles, weighted by area.
private struct SurfaceMoments
{
    area:   f32
    facing: Vector3     // Sum of the unit normals by area.
    center: Vector3
    spread: [3] Vector3     // Rows of the covariance of the points of the surface.
}

private impl SurfaceMoments
{
    mtd const across(direction: Vector3)->Vector3
        =>
    {.spread[0].dot(direction), .spread[1].dot(direction), .spread[2].dot(direction)}

    // Returns the unit direction of the largest spread.
    mtd const longest()->Vector3
    {
        // The row of the largest diagonal entry is never orthogonal to the axis it leads to.
        var row = 0_u32
        if .spread[1].y > .spread[0].x
        {
            row = 1
        }

        if .spread[2].z > (row ? .spread[1].y : .spread[0].x)
        {
            row = 2
        }

        const Steps = 12_u32
        var result = unitOr(.spread[row], {1, 0, 0})
        for _ in Steps
        {
            result = unitOr(.across(result), result)
        }

        return result
    }
}

private func unitOr(value, other: Vector3)->Vector3
{
    let size = value.length()
    return size > 0 and Math.isFinite(size) ? value / size : other
}

private impl Resampler
{
    mtd const corner(triangle, index: u32)->Vector3 => .source.corners[cast(u64, triangle) * 3 + index]

    mtd const measure(first, end: u64)->SurfaceMoments
    {
        var result: SurfaceMoments
        let origin = .corner(.order[first], 0)
        for triangle in .order.toSlice()[first until end]
        {
            let a    = .corner(triangle, 0) - origin
            let b    = .corner(triangle, 1) - origin
            let c    = .corner(triangle, 2) - origin
            let half = (b - a).cross(c - a) * 0.5
            let area = half.length()
            let sum  = a + b + c
            result.area   += area
            result.facing += half
            result.center += sum * (area / 3)

            // The mean of x xT over a triangle is the sum over its corners plus that of
            // their sum, over twelve.
            for point in [a, b, c, sum]
            {
                let weighted = point * (area / 12)
                result.spread[0] += point * weighted.x
                result.spread[1] += point * weighted.y
                result.spread[2] += point * weighted.z
            }
        }

        let center = result.center / result.area
        for ref row in result.spread
        {
            deref row /= result.area
        }

        result.spread[0] -= center * center.x
        result.spread[1] -= center * center.y
        result.spread[2] -= center * center.z
        result.center    = origin + center
        return result
    }

    // Replaces the triangles `order[first until end]` by `count` of them.
    mtd split(first, end, count: u64)
    {
        if end - first <= count
        {
            for triangle in .order.toSlice()[first until end]
            {
                .visible += (.corner(triangle, 1) - .corner(triangle, 0)).cross(.corner(triangle, 2) - .corner(triangle, 0)).length() * 0.5
                .target.add([.corner(triangle, 0), .corner(triangle, 1), .corner(triangle, 2)],
                            [.source.vertices[triangle * 3], .source.vertices[triangle * 3 + 1], .source.vertices[triangle * 3 + 2]])
            }

            return
        }

        let moments = .measure(first, end)
        if count <= 2
        {
            .replace(first, end, moments)
            return
        }

        // Separate either the two ends of the set or the two sides it faces, whichever differ
        // more: a unit of normal counts as the size of an output triangle.
        let axis   = moments.longest()
        let facing = moments.facing / moments.area
        let along  = moments.across(axis).dot(axis)
        let bent   = (1 - facing.dot(facing)) * moments.area / cast(f32, count)
        let folded = bent > along
        let side   = folded ? .foldAxis(first, end, facing) : Vector3.Zero

        .keys.clear()
        for triangle, index in .order.toSlice()[first until end]
        {
            let a     = .corner(triangle, 0) - moments.center
            let b     = .corner(triangle, 1) - moments.center
            let c     = .corner(triangle, 2) - moments.center
            let place = folded ? unitOr((b - a).cross(c - a), facing).dot(side) : (a + b + c).dot(axis)
            .keys.add((cast(u64, orderedBits(place)) << 32) | index)
        }

        Slice.sort(.keys.toSlice())
        .sorted.clear()
        for key in .keys
        {
            .sorted.add(.order[first + (key & 0xFFFF_FFFF)])
        }

        // Each half receives output triangles for its area, and holds at least as many.
        let low    = count / 4 * 2
        let wanted = moments.area * (cast(f32, low) / cast(f32, count))
        var middle = first
        var passed = 0_f32
        for triangle, index in .sorted
        {
            .order[first + index] = triangle
            let area = (.corner(triangle, 1) - .corner(triangle, 0)).cross(.corner(triangle, 2) - .corner(triangle, 0)).length() * 0.5
            if passed + area * 0.5 < wanted
            {
                middle = first + index + 1
            }

            passed += area
        }

        middle = Math.clamp(middle, first + low, end - (count - low))
        .split(first, middle, low)
        .split(middle, end, count - low)
    }

    // Returns the direction in which the normals of the set spread the most.
    mtd const foldAxis(first, end: u64, facing: Vector3)->Vector3
    {
        var farthest = Vector3{0, 1, 0}
        var distance = 0_f32
        for triangle in .order.toSlice()[first until end]
        {
            let a      = .corner(triangle, 0)
            let normal = unitOr((.corner(triangle, 1) - a).cross(.corner(triangle, 2) - a), facing)
            let away   = (normal - facing).lengthSquared()
            if away > distance
            {
                distance = away
                farthest = normal - facing
            }
        }

        return unitOr(farthest, {0, 1, 0})
    }

    // Returns the share of the set seen along its normal: the two sides of a twig, or stacked
    // leaves, hide each other, and a flat rectangle of their whole area would look too large.
    // `u` and `v` map the half sides of the rectangle to one.
    mtd const shown(first, end: u64, moments: SurfaceMoments, u, v: Vector3)->f32
    {
        // One bit for each sample of a grid somewhat larger than the rectangle.
        const Side  = 8_u32
        const Reach = 1.25_f32
        var covered: u64
        var layers = 0_u64
        for triangle in .order.toSlice()[first until end]
        {
            var x, y: [3] f32
            for index in 3_u32
            {
                let place = .corner(triangle, index) - moments.center
                x[index] = (place.dot(u) / Reach + 1) * (Side / 2)
                y[index] = (place.dot(v) / Reach + 1) * (Side / 2)
            }

            let turn = (x[1] - x[0]) * (y[2] - y[0]) - (y[1] - y[0]) * (x[2] - x[0]) < 0 ? -1_f32 : 1_f32
            var hits: u64
            for sample in Side * Side
            {
                // Off the diagonal, which the two halves of a rectangle would both claim.
                let px     = cast(f32, sample % Side) + 0.47
                let py     = cast(f32, sample / Side) + 0.56
                var inside = true
                for index in 3_u32
                {
                    let next = (index + 1) % 3
                    let edge = (x[next] - x[index]) * (py - y[index]) - (y[next] - y[index]) * (px - x[index])
                    inside = inside and edge * turn >= 0
                }

                if inside
                {
                    hits |= 1_u64 << sample
                }
            }

            covered |= hits
            layers  += Math.countOnes(hits)
        }

        // Neighbours that stand for a single layer overlap a little: that much is not hidden, or
        // each level would shrink the surface again. Normals that cancel tell real opposite sides.
        const Overlap = 0.2_f32
        let single = 1 - Overlap * Math.min(moments.facing.length() / moments.area, 1)
        return layers ? Math.min(cast(f32, Math.countOnes(covered)) / (cast(f32, layers) * single), 1) : 1
    }

    // Adds the rectangle that stands for the set.
    mtd replace(first, end: u64, moments: SurfaceMoments)
    {
        let long = moments.longest()

        // Opposite faces cancel in the mean: take the plane the set lies in.
        const MinFacing = 0.2_f32
        var normal = moments.facing
        if normal.length() < moments.area * MinFacing
        {
            var second = SurfaceMoments{spread: moments.spread}
            let size   = moments.across(long).dot(long)
            second.spread[0] -= long * (long.x * size)
            second.spread[1] -= long * (long.y * size)
            second.spread[2] -= long * (long.z * size)
            normal = long.cross(second.longest())
        }

        normal = unitOr(normal, {0, 1, 0})
        let other = Math.abs(normal.x) < 0.7 ? Vector3{1, 0, 0} : Vector3{0, 1, 0}
        let u     = unitOr(long - normal * long.dot(normal), unitOr(other - normal * other.dot(normal), {0, 0, 1}))
        let v     = normal.cross(u)

        // A rectangle of half sides A and B spreads by A * A / 3 and B * B / 3. Keep the ratio of
        // both spreads and set the size from the area. Stacked or curved sets hold more area
        // than the place they cover: do not reach much beyond it.
        const MaxGrowth = 1.25_f32
        let reachU    = Math.sqrt(3 * Math.max(moments.across(u).dot(u), 0))
        let reachV    = Math.sqrt(3 * Math.max(moments.across(v).dot(v), 0))
        let footprint = reachU * reachV * 4
        if not (footprint > 0)
        {
            return
        }

        let area  = moments.area * .shown(first, end, moments, u / reachU, v / reachV)
        let scale = Math.min(Math.sqrt(area * .gain / footprint), MaxGrowth)
        .visible += area
        let reach = u * (reachU * scale)
        let wide  = v * (reachV * scale)
        let points: [4] Vector3 = [moments.center - reach - wide, moments.center + reach - wide,
                                   moments.center + reach + wide, moments.center - reach + wide]
        var sources: [4] u32
        var nearest: [4] f32 = [Swag.F32.Max, Swag.F32.Max, Swag.F32.Max, Swag.F32.Max]
        var farthest         = 0_f32
        for triangle in .order.toSlice()[first until end]
        {
            for index in 3_u32
            {
                let place = .corner(triangle, index)
                farthest = Math.max(farthest, (place - moments.center).lengthSquared())
                for point, at in points
                {
                    let away = (place - point).lengthSquared()
                    if away < nearest[at]
                    {
                        nearest[at] = away
                        sources[at] = .source.vertices[triangle * 3 + index]
                    }
                }
            }
        }

        .error = Math.max(.error, Math.sqrt(farthest))
        .target.add([points[0], points[1], points[2]], [sources[0], sources[1], sources[2]])
        .target.add([points[0], points[2], points[3]], [sources[0], sources[2], sources[3]])
    }
}

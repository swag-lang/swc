#global internal

using Core, Core.Math

// Ear candidates tested against another corner before the rest of a polygon is cut as a fan, which
// bounds the time one hostile face can take.
private const MaxEarTests = 4_u64 * 1024 * 1024

// Cuts planar polygons, convex or not, into triangles that index their corners.
//
// Keep one value for a whole file: its buffers are reused from one polygon to the next.
struct PolygonCutter
{
    triangles: Array!{u32}     // Three corner indices per triangle, in the winding of the polygon.
    fallback:  PolygonFallback // Why the last cut used a fan after ear clipping.

    private
    {
        offsets: Array!{Vector3}     // Corners relative to the first one, scaled to the unit cube.
        points:  Array!{Vector2}     // The same projected along the polygon normal.
        active:  Array!{u32}         // Corners the ears already cut have not removed.
    }
}

impl PolygonCutter
{
    // Replaces `triangles` with those of the polygon `corners`.
    //
    // A polygon with fewer than three corners, or without area, gives none. One that crosses itself
    // may be cut only partway and finished as a fan. `fallback` records this, including when
    // the work limit is reached with corners left. Every corner must be finite.
    mtd cut(corners: [..] const Vector3)
        where ends .active
        where ends .offsets
        where ends .points
        where ends .triangles
    {
        .triangles.clear()
        .fallback = .None
        if corners.count < 3
        {
            return
        }

        if not .project(corners)
        {
            return
        }

        // The winding of a triangle settles it alone.
        let count = .points.count
        if count == 3 ? turn(.points[0], .points[1], .points[2]) > 0 : .isConvex()
        {
            let triangles = cast(u32, count) - 2
            let output    = .triangles.emplaceAddress(triangles * 3)
            for index in triangles
            {
                output[index * 3]     = 0
                output[index * 3 + 1] = index + 1
                output[index * 3 + 2] = index + 2
            }

            return
        }

        if count > 3
        {
            .clipEars()
        }
    }

    private mtd addTriangle(a, b, c: u32)
    {
        .triangles.add(a)
        .triangles.add(b)
        .triangles.add(c)
    }

    // Projects the corners so that the polygon turns counter-clockwise. Returns whether it has an area.
    private mtd project(corners: [..] const Vector3)->bool
    {
        // Offsets keep the precision of a small polygon far from the origin, and their scale keeps
        // the products of a large one finite.
        let count  = corners.count
        let origin = corners[0]
        var extent = 0_f32
        .offsets.reserve(count)
        .offsets.count = count
        for ref offset, index in .offsets
        {
            // Whole vectors would go through a temporary, which costs more than the subtraction.
            let corner = ref corners[index]
            offset.x = corner.x - origin.x
            offset.y = corner.y - origin.y
            offset.z = corner.z - origin.z
            extent   = Math.max(extent, Math.max(Math.abs(offset.x), Math.max(Math.abs(offset.y), Math.abs(offset.z))))
        }

        if extent == 0 or not Math.isFinite(extent)
        {
            return false
        }

        for ref offset in .offsets
        {
            deref offset /= extent
        }

        var normal: Vector3
        for index in 1 until count - 1
        {
            normal += .offsets[index].cross(.offsets[index + 1])
        }

        let size = Vector3{Math.abs(normal.x), Math.abs(normal.y), Math.abs(normal.z)}
        if Math.max(size.x, Math.max(size.y, size.z)) == 0
        {
            return false
        }

        .points.reserve(count)
        .points.count = count

        // Drop the axis along which the normal is longest, and keep the winding.
        let dropped = size.x >= size.y and size.x >= size.z ? 0_u64 : size.y >= size.z ? 1_u64 : 2_u64
        let isAhead = (dropped == 0 ? normal.x : dropped == 1 ? normal.y : normal.z) > 0
        let across  = (dropped + (isAhead ? 1_u64 : 2_u64)) % 3
        let up      = (dropped + (isAhead ? 2_u64 : 1_u64)) % 3
        let offsets = cast([*] const f32, .offsets.storage())
        for ref point, index in .points
        {
            point.x = offsets[index * 3 + across]
            point.y = offsets[index * 3 + up]
        }

        return true
    }

    // Reports whether every corner turns the same way and the outline goes around only once.
    private mtd const isConvex()->bool
    {
        let count = .points.count
        for index in 1 until count - 1
        {
            if turn(.points[0], .points[index], .points[index + 1]) <= 0
            {
                return false
            }
        }

        for index in 1 until count
        {
            let next = index + 1 < count ? index + 1 : 0
            if turn(.points[index], .points[next], .points[next + 1 < count ? next + 1 : 0]) <= 0
            {
                return false
            }
        }

        return true
    }

    // Fans the corners left in `active`.
    private mtd addFan()
    {
        for index in 1 until .active.count - 1
        {
            .addTriangle(.active[0], .active[index], .active[index + 1])
        }
    }

    private mtd clipEars()
    {
        let corners = .points.count
        .active.reserve(corners)
        .active.count = corners
        for ref corner, index in .active
        {
            deref corner = cast(u32, index)
        }

        var tests = 0_u64
        var slot  = 0_u64
        while .active.count > 3
        {
            var flat  = Swag.U64.Max
            var ear   = Swag.U64.Max
            let count = .active.count
            for step in count
            {
                let candidate = (slot + step) % count
                let previous  = .points[.active[(candidate + count - 1) % count]]
                let current   = .points[.active[candidate]]
                let next      = .points[.active[(candidate + 1) % count]]
                let area      = turn(previous, current, next)
                if area == 0
                {
                    flat = candidate
                }
                else if area > 0
                {
                    tests += count
                    if tests > MaxEarTests
                    {
                        .fallback = .EarTestLimit
                        .addFan()
                        return
                    }

                    if not .holdsCorner(previous, current, next)
                    {
                        ear = candidate
                        break
                    }
                }
            }

            if ear == Swag.U64.Max and flat == Swag.U64.Max
            {
                .fallback = .NoEar
                .addFan()
                return
            }

            // A corner in line with its neighbours is dropped only when no ear is left to use it.
            if ear != Swag.U64.Max
            {
                .addTriangle(.active[(ear + count - 1) % count], .active[ear], .active[(ear + 1) % count])
            }

            // Moving on from the corner removed spreads the triangles around the outline.
            let removed = ear != Swag.U64.Max ? ear : flat
            .active.removeAtOrdered(removed)
            slot = removed
        }

        if turn(.points[.active[0]], .points[.active[1]], .points[.active[2]]) > 0
        {
            .addTriangle(.active[0], .active[1], .active[2])
        }
    }

    // Reports whether the triangle holds another corner. Corners placed on one of its own do not
    // count: an outline that reaches a hole through a bridge visits the same place twice.
    private mtd const holdsCorner(a, b, c: Vector2)->bool
    {
        for index in .active
        {
            let point = .points[index]
            if turn(a, b, point) >= 0 and
               turn(b, c, point) >= 0 and
               turn(c, a, point) >= 0 and
               point != a and
               point != b and
               point != c
            {
                return true
            }
        }

        return false
    }
}

// Returns twice the signed area of a triangle, positive when it turns counter-clockwise. A sliver
// within the rounding of its corners counts as flat.
private func turn(a, b, c: Vector2)->f64
{
    let left   = (cast(f64, b.x) - a.x) * (cast(f64, c.y) - a.y)
    let right  = (cast(f64, b.y) - a.y) * (cast(f64, c.x) - a.x)
    let result = left - right
    return Math.abs(result) <= 1e-12 ? 0 : result
}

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

    private
    {
        points: Array!{Vector2}     // Corners projected along the polygon normal, relative to the first one.
        active: Array!{u32}         // Corners the ears already cut have not removed.
    }
}

impl PolygonCutter
{
    // Replaces `triangles` with those of the polygon `corners`.
    //
    // A polygon with fewer than three corners, or without area, gives none. One that crosses itself
    // is cut as far as it can be and finished as a fan. Every corner must be finite.
    mtd cut(corners: [..] const Vector3)
    {
        .triangles.clear()
        if corners.count < 3
        {
            return
        }

        if corners.count == 3
        {
            .addTriangle(0, 1, 2)
            return
        }

        if not .project(corners)
        {
            return
        }

        if .isConvex()
        {
            .addFan()
            return
        }

        .clipEars()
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
        let origin = corners[0]
        var extent = 0_f32
        for corner in corners
        {
            let offset = corner - origin
            extent = Math.max(extent, Math.max(Math.abs(offset.x), Math.max(Math.abs(offset.y), Math.abs(offset.z))))
        }

        if extent == 0 or not Math.isFinite(extent)
        {
            return false
        }

        var normal: Vector3
        for index in 1 until corners.count - 1
        {
            let a = (corners[index] - origin) / extent
            let b = (corners[index + 1] - origin) / extent
            normal += a.cross(b)
        }

        let size = Vector3{Math.abs(normal.x), Math.abs(normal.y), Math.abs(normal.z)}
        if Math.max(size.x, Math.max(size.y, size.z)) == 0
        {
            return false
        }

        .points.clear()
        .active.clear()
        for corner, index in corners
        {
            let offset = (corner - origin) / extent
            var point: Vector2
            if size.x >= size.y and size.x >= size.z
            {
                point = normal.x > 0 ? {offset.y, offset.z} : {offset.z, offset.y}
            }
            else if size.y >= size.z
            {
                point = normal.y > 0 ? {offset.z, offset.x} : {offset.x, offset.z}
            }
            else
            {
                point = normal.z > 0 ? {offset.x, offset.y} : {offset.y, offset.x}
            }

            .points.add(point)
            .active.add(cast(u32, index))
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

        for index in count
        {
            if turn(.points[index], .points[(index + 1) % count], .points[(index + 2) % count]) <= 0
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
                    if not .holdsCorner(previous, current, next)
                    {
                        ear = candidate
                        break
                    }
                }
            }

            if tests > MaxEarTests or (ear == Swag.U64.Max and flat == Swag.U64.Max)
            {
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

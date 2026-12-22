#global namespace Fbx

using Core, Core.Math

// Steps ear clipping may spend per corner of a polygon before the rest is cut as a fan. It only
// stops a polygon made to be slow: a real one finds its ears within a few tries.
private const ClippingSteps = 4096_u64

// Cuts polygons into triangles, keeping its working arrays from one polygon to the next.
struct Triangulator
{
    points:    Array!{Vector2}
    active:    Array!{u32}
    triangles: Array!{u32}     // Three corner numbers per triangle of the last polygon.
}

private func cross(a, b, c: Vector2)->f32 => (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)

// Returns the area vector of `corners`, twice the area long and along the normal of a polygon wound
// counter-clockwise. It is taken around the first corner, so a polygon far from the origin keeps
// its precision.
func polygonNormal(corners: [..] const Vector3)->Vector3
{
    var result: #returntype
    for index in 1 until corners.count - 1
    {
        result += (corners[index] - corners[0]).cross(corners[index + 1] - corners[0])
    }

    return result
}

impl Triangulator
{
    // Fills `triangles` with the ear clipping of `corners`, whose normal is `normal`. A polygon
    // without area, or one that crosses itself, falls back to a fan: it keeps its triangle count.
    mtd run(corners: [..] const Vector3, normal: Vector3)
    {
        .triangles.clear()
        if corners.count == 3
        {
            .triangles.add([0_u32, 1, 2])
            return
        }

        .project(corners, normal)
        .active.clear()
        for index in corners.count
        {
            .active.add(cast(u32, index))
        }

        var slot   = 0_u64
        var misses = 0_u64
        var steps  = corners.count * ClippingSteps
        while .active.count > 3
        {
            let count = .active.count
            let last  = (slot + count - 1) % count
            let next  = (slot + 1) % count
            if steps < count or misses == count
            {
                break
            }

            steps -= count
            if not .isEar(last, slot, next)
            {
                slot   = next
                misses += 1
                continue
            }

            // Step back after a cut, so that the ears do not all share one corner.
            .addTriangle(last, slot, next)
            .active.removeAtOrdered(slot)
            slot   = last > slot ? 0 : last
            misses = 0
        }

        for index in 1 until .active.count - 1
        {
            .addTriangle(0, index, index + 1)
        }
    }

    private mtd addTriangle(a, b, c: u64)
    {
        .triangles.add(.active[a])
        .triangles.add(.active[b])
        .triangles.add(.active[c])
    }

    // Flattens the polygon on the plane that shows it largest, counter-clockwise.
    private mtd project(corners: [..] const Vector3, normal: Vector3)
    {
        let size = normal.absolute()
        .points.clear()
        for corner in corners
        {
            let local = corner - corners[0]
            if size.x >= size.y and size.x >= size.z
            {
                .points.add(normal.x < 0 ? Vector2{local.z, local.y} : Vector2{local.y, local.z})
            }
            else if size.y >= size.z
            {
                .points.add(normal.y < 0 ? Vector2{local.x, local.z} : Vector2{local.z, local.x})
            }
            else
            {
                .points.add(normal.z < 0 ? Vector2{local.y, local.x} : Vector2{local.x, local.y})
            }
        }
    }

    // Reports whether the corner at `slot` turns outward and no other corner lies in its triangle.
    private mtd isEar(last, slot, next: u64)->bool
    {
        let a = .points[.active[last]]
        let b = .points[.active[slot]]
        let c = .points[.active[next]]
        if cross(a, b, c) <= 0
        {
            return false
        }

        for index in .active
        {
            // A corner repeated to join a hole touches the ear without blocking it.
            let point = .points[index]
            if point == a or point == b or point == c
            {
                continue
            }

            if cross(a, b, point) >= 0 and cross(b, c, point) >= 0 and cross(c, a, point) >= 0
            {
                return false
            }
        }

        return true
    }
}

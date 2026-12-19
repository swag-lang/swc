#global internal

using Core, Core.Math

// Returns the point of the triangle `a`, `b`, `c` nearest to `point`.
func closestOnTriangle(point, a, b, c: Vector3)->Vector3
{
    let ab = b - a
    let ac = c - a
    let ap = point - a
    let d1 = ab.dot(ap)
    let d2 = ac.dot(ap)
    if d1 <= 0 and d2 <= 0
    {
        return a
    }

    let bp = point - b
    let d3 = ab.dot(bp)
    let d4 = ac.dot(bp)
    if d3 >= 0 and d4 <= d3
    {
        return b
    }

    let vc = d1 * d4 - d3 * d2
    if vc <= 0 and d1 >= 0 and d3 <= 0
    {
        return a + ab * (d1 / (d1 - d3))
    }

    let cp = point - c
    let d5 = ab.dot(cp)
    let d6 = ac.dot(cp)
    if d6 >= 0 and d5 <= d6
    {
        return c
    }

    let vb = d5 * d2 - d1 * d6
    if vb <= 0 and d2 >= 0 and d6 <= 0
    {
        return a + ac * (d2 / (d2 - d6))
    }

    let va = d3 * d6 - d5 * d4
    if va <= 0 and d4 - d3 >= 0 and d5 - d6 >= 0
    {
        return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))
    }

    let denominator = 1 / (va + vb + vc)
    return a + ab * (vb * denominator) + ac * (vc * denominator)
}

// Returns the distance from `point` to the surface of the triangles `indices` over `positions`.
func distanceToSurface(point: Vector3, positions: [..] const Vector3, indices: [..] const u32)->f32
{
    var best = Swag.F32.Max
    for triangle in indices.count / 3
    {
        let triangleStart = triangle * 3
        let first         = positions[indices[triangleStart]]
        let second        = positions[indices[triangleStart + 1]]
        let third         = positions[indices[triangleStart + 2]]
        let nearest       = closestOnTriangle(point, first, second, third)
        best = Math.min(best, (point - nearest).length())
    }

    return best
}

// Returns the farthest `samples` evenly spread over `points` lie from the surface of the
// triangles `indices` over `surface`: a lower bound of how far that surface strays from the
// points.
func sampledDeviation(points, surface: [..] const Vector3, indices: [..] const u32, samples: u64)->f32
{
    var worst  = 0_f32
    let stride = Math.max(points.count / Math.max(samples, 1), 1)
    var index  = 0_u64
    while index < points.count
    {
        worst = Math.max(worst, distanceToSurface(points[index], surface, indices))
        index += stride
    }

    return worst
}

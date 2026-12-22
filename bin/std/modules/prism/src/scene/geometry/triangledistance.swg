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
    => scanSurface!{false}(point, positions, indices)

private func scanSurface!{PRUNE: bool}(point: Vector3, positions: [..] const Vector3, indices: [..] const u32)->f32
{
    var best         = Swag.F32.Max
    var limitSquared = Swag.F32.Max
    for triangle in indices.count / 3
    {
        let triangleStart = triangle * 3
        let first         = positions[indices[triangleStart]]
        let second        = positions[indices[triangleStart + 1]]
        let third         = positions[indices[triangleStart + 2]]
        let nearest       = closestOnTriangle(point, first, second, third)
        let delta         = point - nearest
        #static if PRUNE
        {
            let squared = delta.lengthSquared()
            if squared > limitSquared and Math.isFinite(squared)
            {
                continue
            }
        }

        best = Math.min(best, delta.length())
        #static if PRUNE
        {
            // Leave room for rounding on both norms. Use the scaled length directly
            // when squaring the best distance could lose precision near underflow.
            limitSquared = best >= 1e-18_f32 ? best * best * 1.00001_f32 : Swag.F32.Max
        }
    }

    return best
}

// Returns the farthest `samples` evenly spread over `points` lie from the surface of the
// triangles `indices` over `surface`: a lower bound of how far that surface strays from the
// points.
func sampledDeviation(points, surface: [..] const Vector3, indices: [..] const u32, samples: u64)->f32
{
    let stride = Math.max(points.count / Math.max(samples, 1), 1)
    let count  = (points.count + stride - 1) / stride
    if indices.count >= 1024 * 3 and count >= 32
    {
        // Keep the triangle order within each search and reduce the results in sample order.
        const Run = 8_u64
        var distances: Array!{f32}
        distances.resize(count)
        let source = points.buffer
        let output = distances.storage()
        parallel for |source, surface, indices, stride, count, output| run in (count + Run - 1) / Run
        {
            let begin = run * Run
            for sample in begin until Math.min(begin + Run, count)
            {
                output[sample] = scanSurface!{true}(source[sample * stride], surface, indices)
            }
        }

        var worst = 0_f32
        for distance in distances
        {
            worst = Math.max(worst, distance)
        }

        return worst
    }

    var worst = 0_f32
    for sample in count
    {
        worst = Math.max(worst, distanceToSurface(points[sample * stride], surface, indices))
    }

    return worst
}

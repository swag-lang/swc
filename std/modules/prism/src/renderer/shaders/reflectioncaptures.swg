#global internal
#global namespace Shading

// A lookup visits the hierarchy's boxes and samples the receiver's two strongest captures.
// The depth-first skip links avoid a per-pixel traversal stack.
func localReflection(table: u32, at, direction: F32x3, roughness: f32)->F32x4
{
    if table == 0
    {
        return splat4(0)
    }

    let rows   = bufferAt!{F32x4}(table)
    let header = cast #bit(U32x2, rows[0].xy)
    var node   = 1_u32
    var first, second: u32
    var firstWeight, secondWeight: f32
    while node < header.x
    {
        let lo   = rows[node]
        let hi   = rows[node + 1]
        let next = cast #bit(u32, lo.w)
        if Swag.vecAny(at < lo.xyz) or Swag.vecAny(at > hi.xyz)
        {
            node = next
            continue
        }

        let leaf = cast #bit(U32x2, rows[node + 2].xy)
        if leaf.y == 0
        {
            node += 3
            continue
        }

        for i in leaf.y
        {
            let capture = header.x + (leaf.x + i) * 5
            let a       = rows[capture]
            let b       = rows[capture + 1]
            var edge: f32
            if b.w > 0
            {
                let offset  = (at - a.xyz) / b.w
                let squared = Swag.vecDot(offset, offset)
                if squared > 1
                {
                    continue
                }

                edge = b.w * (1 - Swag.sqrt(squared))
            }
            else
            {
                edge = Swag.vecReduceMin(Swag.min(at - a.xyz, b.xyz - at))
            }

            if edge < 0
            {
                continue
            }

            let weight = a.w > 0 ? smoothstep(0, a.w, edge) : 1
            if weight > firstWeight
            {
                second       = first
                secondWeight = firstWeight
                first        = capture
                firstWeight  = weight
            }
            else if weight > secondWeight
            {
                second       = capture
                secondWeight = weight
            }
        }

        node = next
    }

    if firstWeight == 0
    {
        return splat4(0)
    }

    var light = sampleLocalCapture(table, header.y, first, at, direction, roughness) * firstWeight
    if secondWeight > 0
    {
        light += sampleLocalCapture(table, header.y, second, at, direction, roughness) * secondWeight
    }

    let coverage = firstWeight + secondWeight
    return withAlpha(light / coverage, Swag.min(coverage, 1))
}

private func sampleLocalCapture(table, sampler, index: u32, at, direction: F32x3, roughness: f32)->F32x3
{
    let rows    = bufferAt!{F32x4}(table)
    let lo      = rows[index]
    let hi      = rows[index + 1]
    let origin  = rows[index + 2]
    let inverse = rows[index + 3]
    var projected: F32x3
    if hi.w > 0
    {
        // Solve for the exit of the unit sphere from an interior point with a unit ray.
        let offset       = (at - lo.xyz) / hi.w
        let along        = Swag.vecDot(offset, direction)
        let discriminant = along * along + 1 - Swag.vecDot(offset, offset)
        let exit         = Swag.sqrt(Swag.max(discriminant, 0)) - along
        projected = (lo.xyz - origin.xyz) + (offset + direction * exit) * hi.w
    }
    else
    {
        let forward     = direction >= 0
        let boundary    = Swag.vecSelect(forward, hi.xyz, lo.xyz)
        let denominator = Swag.vecSelect(forward, splat3(1), splat3(-1)) * Swag.max(Swag.abs(direction), splat3(1e-8))
        let distance    = Swag.vecSelect(Swag.abs(direction) > 1e-8, (boundary - at) / denominator, splat3(Swag.F32.Max))
        projected = at - origin.xyz + direction * Swag.vecReduceMin(distance)
    }

    let ray      = Swag.vecDot(projected, projected) > 1e-12 ? projected : direction
    let turn     = 2 * Swag.vecCross(inverse.xyz, ray)
    let cubeRay  = ray + inverse.w * turn + Swag.vecCross(inverse.xyz, turn)
    let response = rows[index + 4]
    return sampleCube(cast #bit(u32, origin.w), sampler, cubeRay, roughness * response.x).xyz * response.y
}

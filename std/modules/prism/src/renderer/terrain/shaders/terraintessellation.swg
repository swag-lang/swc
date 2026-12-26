#global internal
#global namespace Shading

struct TerrainTessellationPush
{
    source, paint, vertices, weights, indices: u32
    quads, factor, seed, topology: u32
    amount, spacing: f32
}

private func pebbleHash(x, z, seed: u32)->u32
{
    var word = (x * 0x9E3779B9) ^ (z * 0x85EBCA6B) ^ seed
    word = (word ^ (word >> 16)) * 0x7FEB352D
    word = (word ^ (word >> 15)) * 0x846CA68B
    return word ^ (word >> 16)
}

private func pebbleHeight(push: TerrainTessellationPush, x, z, dense: u32)->f32
{
    // Keep an untouched band around the tile and its skirts. Adjacent tiles may
    // be at any stage of refinement and still share their original edge.
    if x <= 1 or z <= 1 or x + 1 >= dense or z + 1 >= dense
    {
        return 0
    }

    let factor = push.factor
    let bits   = pebbleHash(x / factor, z / factor, push.seed)
    let u      = cast(f32, x % factor) / cast(f32, factor) - (0.32 + cast(f32, bits & 7) * 0.05)
    let v      = cast(f32, z % factor) / cast(f32, factor) - (0.32 + cast(f32, (bits >> 3) & 7) * 0.05)
    let radius = 0.24 + cast(f32, (bits >> 6) & 7) * 0.011
    let cap    = Swag.max(1 - (u * u + v * v) / (radius * radius), 0.0_f32)
    return push.amount * cap * cap * (0.22 + 0.78 * cast(f32, (bits >> 9) & 255) / 255)
}

private func terrainGridVertex(push: TerrainTessellationPush, x, z, dense: u32)->[3] F32x4
{
    let side   = push.quads + 1
    let factor = push.factor
    let cx     = Swag.min(x / factor, push.quads - 1)
    let cz     = Swag.min(z / factor, push.quads - 1)
    let u      = cast(f32, x - cx * factor) / cast(f32, factor)
    let v      = cast(f32, z - cz * factor) / cast(f32, factor)
    let lower  = u + v <= 1
    let base   = cz * side + cx
    let first  = lower ? base : base + side + 1
    let b      = base + 1
    let c      = base + side
    let aMix   = lower ? 1 - u - v : u + v - 1
    let bMix   = lower ? u : 1 - v
    let cMix   = lower ? v : 1 - u

    // A vertex is laid out as [position.xyz, normal.x], [normal.yz, uv],
    // and tangent. Interpolate the same triangle and diagonal as the cook.
    let source = bufferAt!{F32x4}(push.source)
    var a      = source[first * 3] * aMix + source[b * 3] * bMix + source[c * 3] * cMix
    var d      = source[first * 3 + 1] * aMix + source[b * 3 + 1] * bMix + source[c * 3 + 1] * cMix
    let t      = source[first * 3 + 2] * aMix + source[b * 3 + 2] * bMix + source[c * 3 + 2] * cMix

    if push.amount > 0 and x > 0 and z > 0 and x < dense and z < dense
    {
        a.y += pebbleHeight(push, x, z, dense)
        let dx = pebbleHeight(push, x + 1, z, dense) - pebbleHeight(push, x - 1, z, dense)
        let dz = pebbleHeight(push, x, z + 1, dense) - pebbleHeight(push, x, z - 1, dense)
        a.w -= dx * d.x / (2 * push.spacing)
        d.y -= dz * d.x / (2 * push.spacing)
    }

    if push.topology != 0
    {
        let paint   = bufferAt!{F32x4}(push.paint)
        let weights = writableAt!{F32x4}(push.weights)
        weights[z * (dense + 1) + x] = paint[first] * aMix + paint[b] * bMix + paint[c] * cMix
    }

    return [a, d, t]
}

private func terrainGridIndices(push: TerrainTessellationPush, index, dense: u32)
{
    let grid  = dense * dense
    let skirt = index >= grid
    let side  = dense + 1
    var a, b, c, d: u32
    if skirt
    {
        let edge = (index - grid) / push.quads
        let quad = (index - grid) % push.quads
        let step = quad * push.factor
        let last = dense * side
        switch edge
        {
        case 0:
            a = step
            b = step + push.factor

        case 1:
            a = step * side + dense
            b = a + push.factor * side

        case 2:
            a = last + dense - step
            b = a - push.factor

        default:
            a = last - step * side
            b = a - push.factor * side
        }

        c = side * side + edge * (push.quads + 1) + quad
        d = c + 1
    }
    else
    {
        a = (index / dense) * side + index % dense
        b = a + 1
        c = a + side
        d = c + 1
    }

    let target = writableAt!{u32}(push.indices)
    let out    = index * 6
    target[out]     = a
    target[out + 1] = skirt ? b : c
    target[out + 2] = skirt ? c : b
    target[out + 3] = b
    target[out + 4] = skirt ? d : c
    target[out + 5] = skirt ? c : d
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func tessellateTerrain(push: TerrainTessellationPush)
{
    let index = Swag.Gpu.globalInvocationId().x
    let dense = push.quads * push.factor
    let side  = dense + 1
    let grid  = side * side
    let base  = push.quads + 1
    if index < grid + base * 4
    {
        var elements: [3] F32x4
        if index < grid
        {
            elements = terrainGridVertex(push, index % side, index / side, dense)
        }
        else
        {
            let from   = base * base + index - grid
            let source = bufferAt!{F32x4}(push.source)
            elements = [source[from * 3], source[from * 3 + 1], source[from * 3 + 2]]
            if push.topology != 0
            {
                writableAt!{F32x4}(push.weights)[index] = bufferAt!{F32x4}(push.paint)[from]
            }
        }

        let target = writableAt!{F32x4}(push.vertices)
        target[index * 3]     = elements[0]
        target[index * 3 + 1] = elements[1]
        target[index * 3 + 2] = elements[2]
    }

    if push.topology != 0 and index < dense * dense + 4 * push.quads
    {
        terrainGridIndices(push, index, dense)
    }
}

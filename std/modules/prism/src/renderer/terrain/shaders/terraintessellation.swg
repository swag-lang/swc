#global internal
#global namespace Shading

struct TerrainTessellationPush
{
    source, paint, vertices, weights, indices: u32
    quads, factor, seed, writePaint: u32
    amount, spacing: f32
    heightCache, materialTable, material: u32
}

private func pebbleHash(x, z, seed: u32)->u32
{
    return mixBits((x * 0x9E3779B9) ^ (z * 0x85EBCA6B) ^ seed)
}

private func terrainEdgeQuarters(x, z, dense, factor: u32)->u32
{
    // Express the border distance in quarter quads of the source lattice.
    let edge = Swag.min(Swag.min(x, z), Swag.min(dense - x, dense - z))
    return edge * 4 / factor
}

private func pebbleRelief(push: TerrainTessellationPush, x, z, dense: u32)->f32
{
    // Keep an untouched band around the tile and its skirts. Adjacent tiles may
    // be at any stage of refinement and still share their original edge.
    if terrainEdgeQuarters(x, z, dense, push.factor) <= 1
    {
        return 0
    }

    let factor = push.factor
    let bits   = pebbleHash(x / factor, z / factor, push.seed)
    let u      = cast(f32, x % factor) / cast(f32, factor) - (0.32 + cast(f32, bits & 7) * 0.05)
    let v      = cast(f32, z % factor) / cast(f32, factor) - (0.32 + cast(f32, (bits >> 3) & 7) * 0.05)
    let radius = 0.24 + cast(f32, (bits >> 6) & 7) * 0.011
    let cap    = Swag.max(1 - (u * u + v * v) / (radius * radius), 0.0_f32)
    return cap * cap * (0.22 + 0.78 * cast(f32, (bits >> 9) & 255) / 255)
}

private func terrainHeightPlane(push: TerrainTessellationPush, layers: U32x4, paint: F32x4, strength: f32, point, dx, dy: F32x2)->f32
{
    let table = bufferAt!{MaterialConstants}(push.materialTable)
    let uv    = terrainDetailUv(point, table[push.material].terrainMacro)
    var heights, relief: F32x4
    for i in 4 where layers[i] != 0 and paint[i] > 0
    {
        let layer = ref table[layers[i] - 1]
        let map   = cast(u32, SurfaceMap.MetallicRoughness)
        let ids   = layer.maps[map]
        heights[i] = 0.5
        if ids.x != 0
        {
            let first  = layer.mappings[map * 2]
            let second = layer.mappings[map * 2 + 1]
            let at: F32x2 = [Swag.vecDot(first.xy, uv) + first.z, Swag.vecDot(second.xy, uv) + second.z]
            let gx: F32x2 = [Swag.vecDot(first.xy, dx), Swag.vecDot(second.xy, dx)]
            let gy: F32x2 = [Swag.vecDot(first.xy, dy), Swag.vecDot(second.xy, dy)]
            let texel = Swag.Shader.sampleGradient(textureAt(ids.x), samplerAt(ids.y), at, gx, gy)
            heights[i] = clamp(texel.x, 0_f32, 1_f32)
            relief[i]  = heights[i]
        }
    }

    return Swag.vecDot(relief, terrainHeightWeights(paint, heights, strength))
}

private func terrainMaterialHeight(push: TerrainTessellationPush, layers: U32x4, paint: F32x4, parameters: F32x2, point, dx, dy, axes: F32x3)->f32
{
    var result: f32
    for axis in 3_u32 where axes[axis] > 0
    {
        result += axes[axis] * terrainHeightPlane(push, layers, paint, parameters.x,
                   terrainPlanar(point, axis), terrainPlanar(dx, axis), terrainPlanar(dy, axis))
    }

    return result
}

private func terrainEdgeWeight(x, z, dense, factor: u32)->f32
{
    let edge = terrainEdgeQuarters(x, z, dense, factor)
    let t    = clamp((cast(f32, edge) - 1) / 3, 0_f32, 1_f32)
    return t * t * (3 - 2 * t)
}

private func terrainHeightDetail(push: TerrainTessellationPush, a, d, weights: F32x4, uvStep: F32x2)->f32
{
    let material = ref bufferAt!{MaterialConstants}(push.materialTable)[push.material]
    let layers   = material.terrainLayers
    let paint    = terrainPaint(weights, layers)
    let params   = material.terrainParameters
    let normal: F32x3 = [a.w, d.x, d.y]
    let axes: F32x3 = params.y == 0 ? [0, 1, 0] : terrainAxes(normal)
    let slope = push.spacing * params.y / Swag.max(normal.y, 0.125_f32)
    let point: F32x3 = [d.z, a.y * params.y, d.w]
    let dx: F32x3 = [uvStep.x, -normal.x * slope, 0]
    let dz: F32x3 = [0, -normal.z * slope, uvStep.y]
    return terrainMaterialHeight(push, layers, paint, params, point, dx, dz, axes)
}

private func terrainGridBasis(push: TerrainTessellationPush, x, z: u32, readPaint: bool)->[4] F32x4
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
    let a = source[first * 3] * aMix + source[b * 3] * bMix + source[c * 3] * cMix
    let d = source[first * 3 + 1] * aMix + source[b * 3 + 1] * bMix + source[c * 3 + 1] * cMix
    let t = source[first * 3 + 2] * aMix + source[b * 3 + 2] * bMix + source[c * 3 + 2] * cMix
    var weights: F32x4
    if readPaint
    {
        let paint   = bufferAt!{F32x4}(push.paint)
        weights = paint[first] * aMix + paint[b] * bMix + paint[c] * cMix
    }

    return [a, d, t, weights]
}

#[Swag.Shader.Compute(64)]
func bakeTerrainDetail(push: TerrainTessellationPush)
{
    let index = Swag.Shader.globalInvocationId().x
    let dense = push.quads * push.factor
    let side = dense + 1
    if index >= side * side
    {
        return
    }

    let x = index % side
    let z = index / side
    if push.materialTable == 0
    {
        writableAt!{f32}(push.heightCache)[index] = pebbleRelief(push, x, z, dense)
        return
    }

    let fade = terrainEdgeWeight(x, z, dense, push.factor)
    var height: f32
    if fade > 0
    {
        let basis = terrainGridBasis(push, x, z, true)
        let source = bufferAt!{F32x4}(push.source)
        let across = (push.quads + 1) * 3 + 1
        let step = cast(F32x2, [source[4].z - source[1].z, source[across].w - source[1].w]) / cast(f32, push.factor)
        height = terrainHeightDetail(push, basis[0], basis[1], basis[3], step) * fade
    }

    writableAt!{f32}(push.heightCache)[index] = height
}

private func terrainGridVertex(push: TerrainTessellationPush, x, z, dense: u32)->[3] F32x4
{
    let basis = terrainGridBasis(push, x, z, push.writePaint != 0)
    var a = basis[0]
    var d = basis[1]
    let side  = dense + 1
    let index = z * side + x
    if push.writePaint != 0
    {
        writableAt!{F32x4}(push.weights)[index] = basis[3]
    }

    if push.amount > 0 and x > 0 and z > 0 and x < dense and z < dense
    {
        var height, dx, dz: f32
        if push.heightCache != 0
        {
            let detail = bufferAt!{f32}(push.heightCache)
            height = detail[index] * push.amount
            dx     = (detail[index + 1] - detail[index - 1]) * push.amount
            dz     = (detail[index + side] - detail[index - side]) * push.amount

            // The border fade keeps the geometry on the source edge. Its ramp
            // does not belong to the material slope used for shading.
            if push.materialTable != 0 and terrainEdgeQuarters(x, z, dense, push.factor) < 4 + 4 / push.factor
            {
                let fade = terrainEdgeWeight(x, z, dense, push.factor)
                if fade > 0
                {
                    let relief = height / fade
                    dx -= relief * (terrainEdgeWeight(x + 1, z, dense, push.factor) - terrainEdgeWeight(x - 1, z, dense, push.factor))
                    dz -= relief * (terrainEdgeWeight(x, z + 1, dense, push.factor) - terrainEdgeWeight(x, z - 1, dense, push.factor))
                }
                else
                {
                    dx = 0
                    dz = 0
                }
            }
        }
        else
        {
            height = pebbleRelief(push, x, z, dense) * push.amount
            dx = (pebbleRelief(push, x + 1, z, dense) - pebbleRelief(push, x - 1, z, dense)) * push.amount
            dz = (pebbleRelief(push, x, z + 1, dense) - pebbleRelief(push, x, z - 1, dense)) * push.amount
        }

        a.y += height
        a.w -= dx * d.x / (2 * push.spacing)
        d.y -= dz * d.x / (2 * push.spacing)
    }

    return [a, d, basis[2]]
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

#[Swag.Shader.Compute(64)]
func tessellateTerrain(push: TerrainTessellationPush)
{
    let index = Swag.Shader.globalInvocationId().x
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
            if push.writePaint != 0
            {
                writableAt!{F32x4}(push.weights)[index] = bufferAt!{F32x4}(push.paint)[from]
            }
        }

        let target = writableAt!{F32x4}(push.vertices)
        target[index * 3]     = elements[0]
        target[index * 3 + 1] = elements[1]
        target[index * 3 + 2] = elements[2]
    }

    if push.indices != 0 and index < dense * dense + 4 * push.quads
    {
        terrainGridIndices(push, index, dense)
    }
}

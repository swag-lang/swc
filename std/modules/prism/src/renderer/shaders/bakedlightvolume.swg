#global internal
#global namespace Shading

struct BakedLightVolumeData
{
    worldToVolume: Columns4x4
    origin:        F32x4     // Minimum corner, then the interior side of a brick.
    inverseSpan:   F32x4
    sources:       U32x4     // Indirection grid, ambient bricks, linear sampler.
    coefficients0: U32x4     // First three RGB coefficient textures, in storage order.
    coefficients1: U32x4     // Last three.
}

private func sampleBakedBrick(texture, sampler: u32, uv: F32x3)->F32x4
{
    let bricks = Swag.Shader.texture3D(TableSet, TextureTable, texture)
    return Swag.Shader.sampleLevel(bricks, samplerAt(sampler), uv, 0)
}

// Returns cosine-weighted irradiance of the authored field, with validity in W.
func bakedVolumeIrradiance(table: u32, place, normal: F32x3)->F32x4
{
    if table == 0
    {
        return splat4(0)
    }

    let volume = ref bufferAt!{BakedLightVolumeData}(table)[0]
    let point  = transform(volume.worldToVolume, withAlpha(place, 1)).xyz
    let uvw    = (point - volume.origin.xyz) * volume.inverseSpan.xyz
    if Swag.vecAny(uvw < 0) or Swag.vecAny(uvw > 1)
    {
        return splat4(0)
    }

    let grid  = Swag.Shader.texture3D(TableSet, TextureTable, volume.sources.x)
    let cell  = Swag.min(uvw, splat3(0.99)) * cast(F32x3, Swag.Shader.extent(grid, 0))
    let brick = Swag.floor(Swag.Shader.fetch(grid, cast(S32x3, cell)) * 255 + 0.5)
    if brick.w == 0
    {
        return splat4(0)
    }

    let size   = volume.origin.w
    let atlas  = Swag.Shader.texture3D(TableSet, TextureTable, volume.sources.y)
    let extent = cast(F32x3, Swag.Shader.extent(atlas, 0))
    if Swag.vecAny((brick.xyz + 1) * (size + 1) > extent)
    {
        return splat4(0)
    }

    let voxel = brick.xyz * (size + 1) + fraction(cell / brick.w) * size + 0.5
    let uv    = voxel / extent
    let dc    = Swag.min(Swag.Shader.sampleLevel(atlas, samplerAt(volume.sources.z), uv, 0).xyz, splat3(65504))
    if Swag.vecAll(dc == 0)
    {
        return [0, 0, 0, 1]
    }

    let n     = transform(volume.worldToVolume, withAlpha(normal, 0)).xyz
    let first = cast(F32x4, [-n.y, n.z, -n.x, n.x * n.y]) *
                cast(F32x4, [0.488603, 0.488603, 0.488603, 1.092548]) *
                cast(F32x4, [0.488603, 0.488603, 0.488603, 1.092548]) / 0.282095 *
                cast(F32x4, [2 * Pi / 3, 2 * Pi / 3, 2 * Pi / 3, Pi / 4])
    let second = cast(F32x4, [-n.y * n.z, 3 * n.z * n.z - 1, -n.x * n.z, n.x * n.x - n.y * n.y]) *
                 cast(F32x4, [1.092548, 0.315392, 1.092548, 0.546274]) *
                 cast(F32x4, [1.092548, 4 * 0.315392, 1.092548, 2 * 0.546274]) * (Pi / (4 * 0.282095))
    let c0 = volume.coefficients0
    let c1 = volume.coefficients1
    let s  = volume.sources.z
    let r  = Swag.vecDot(sampleBakedBrick(c0.x, s, uv) * 2 - 1, first) + Swag.vecDot(sampleBakedBrick(c0.y, s, uv) * 2 - 1, second)
    let g  = Swag.vecDot(sampleBakedBrick(c0.z, s, uv) * 2 - 1, first) + Swag.vecDot(sampleBakedBrick(c1.x, s, uv) * 2 - 1, second)
    let b  = Swag.vecDot(sampleBakedBrick(c1.y, s, uv) * 2 - 1, first) + Swag.vecDot(sampleBakedBrick(c1.z, s, uv) * 2 - 1, second)
    return withAlpha(Swag.max(dc * (cast(F32x3, [r, g, b]) + 0.282095 * Pi), splat3(0)), 1)
}

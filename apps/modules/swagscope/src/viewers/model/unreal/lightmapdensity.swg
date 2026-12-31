#global #[Swag.StrictSafety]
#global internal
#global #[Swag.StrictFloat]
#global namespace Viewers.Model.Unreal

using Core, Core.Math

private struct LightmapDensitySample
{
    section: u32
    density: f32
    weight:  f32
}

// UE4.26 stores this value over its render LODs, trimming each section separately.
// A single source LOD lets us compare the replay against that saved evidence.
func verifyLightmapDensity(mesh: LightmapChartInput, groups: [..] const u32, packed: [..] Vector2, settings: LightmapLayoutSettings)->bool
{
    if settings.lods != 1 or
       not Math.isFinite(settings.savedDensity) or
       settings.savedDensity <= 0 or
       not settings.buildScale.isFinite() or
       packed.count != mesh.vertices.count
    {
        return false
    }

    if not settings.fullPrecision
    {
        for ref uv in packed
        {
            deref uv = {unreal426LightmapHalf(uv.x), unreal426LightmapHalf(uv.y)}
        }
    }

    var samples: Array!{LightmapDensitySample}
    for t in mesh.triangles.count / 3
    {
        let corners = mesh.triangles[t * 3 until t * 3 + 3]
        let a       = mesh.positions[mesh.vertices[corners[0]]] * settings.buildScale
        let b       = mesh.positions[mesh.vertices[corners[1]]] * settings.buildScale
        let c       = mesh.positions[mesh.vertices[corners[2]]] * settings.buildScale
        let area    = atlasVectorLength((b - a).cross(c - a))
        let du      = packed[corners[1]] - packed[corners[0]]
        let dv      = packed[corners[2]] - packed[corners[0]]
        let uvArea  = Math.abs(atlasCross(du, dv))
        if area > 1e-8 and uvArea > 1e-8
        {
            let density = Math.sqrt(area / uvArea)
            if not Math.isFinite(density)
            {
                return false
            }

            let section = t < groups.count ? groups[t] : 0_u32
            samples.add({section, density, Math.sqrt(area)})
        }
    }

    samples.sort(func(a, b) => a.section != b.section ? a.section <=> b.section : a.density <=> b.density)
    var weighted    = 0_f32
    var totalWeight = 0_f32
    var first       = 0_u64
    while first < samples.count
    {
        var end = first + 1
        while end < samples.count and samples[end].section == samples[first].section
        {
            end += 1
        }

        let trim = (end - first) / 10
        for i in first + trim until end - trim
        {
            weighted    += samples[i].density * samples[i].weight
            totalWeight += samples[i].weight
        }

        first = end
    }

    if totalWeight <= 0
    {
        return false
    }

    let density = weighted / totalWeight

    // Account for binary32 accumulation and the section sum/divide round trip.
    let relativeTolerance = cast(f32, 32 + 2 * samples.count) * 1.1920929e-7
    return Math.isFinite(density) and Math.abs(density - settings.savedDensity) <= settings.savedDensity * relativeTolerance
}

// UE4.26 truncates normal binary16 mantissas in the static-mesh vertex buffer.
func unreal426LightmapHalf(value: f32)->f32
{
    var bits = Gpu.CpuTexel.floatToHalf(value)
    if value >= 0.00006103515625 and Gpu.halfToFloat(bits) > value
    {
        bits -= 1
    }

    return Gpu.halfToFloat(bits)
}

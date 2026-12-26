#global internal
#global namespace Shading

// What the forward passes read of a glTF material, after the Khronos glTF Sample Viewer (source/shaders/material_info.glsl).

// The material of a draw, with the bytes of [[Prism.MaterialRecord]].
struct MaterialConstants
{
    baseColor:           F32x4     // Linear color and opacity.
    emissive:            F32x4     // Radiance, then the maps that show a view, a bit each.
    surface:             F32x4     // Metallic, roughness, normal scale, occlusion strength.
    dielectric:          F32x4     // Index of refraction, specular factor, alpha cutoff, transmission.
    specularColor:       F32x4
    clearcoat:           F32x4          // Factor, roughness, normal scale.
    sheen:               F32x4          // Color, roughness.
    volume:              F32x4          // Thickness, attenuation distance (zero for none), dispersion.
    attenuationColor:    F32x4          // Color of white light after the attenuation distance, then the table of the decals.
    iridescence:         F32x4          // Factor, film index of refraction, thickness range in nanometers.
    anisotropy:          F32x4          // Strength, cosine and sine of the rotation.
    diffuseTransmission: F32x4          // Color, factor.
    mappings:            [40] F32x4     // Two rows for each map: transform, then the set of coordinates in the first W.
    maps:                [20] U32x2     // Texture and sampler of each map.
}

// Returns a perceptual roughness widened by the variation of the unit normal `n` across the pixel, so that a lobe narrower than the
// normals it covers does not alias: Tokuyoshi and Kaplanyan, "Improved Geometric Specular Antialiasing" (2019), with their kernel
// variance and clamp.
func filteredRoughness(n: F32x3, roughness, slopeVariance: f32)->f32
{
    let dx       = Swag.Gpu.dFdx(n)
    let dy       = Swag.Gpu.dFdy(n)
    let variance = 0.15915494 * (Swag.vecDot(dx, dx) + Swag.vecDot(dy, dy))
    let kernel   = Swag.min(2 * variance + slopeVariance, 0.18)
    let alpha    = roughness * roughness
    return Swag.sqrt(Swag.sqrt(clamp(alpha * alpha + kernel, 0.0_f32, 1.0_f32)))
}

// Returns a color that a view has encoded for a display, in linear channels.
func decodeDisplay(color: F32x3)->F32x3
{
    return Swag.vecSelect(color > 0.04045, Swag.pow((color + 0.055) / 1.055, splat3(2.4)), color / 12.92)
}

// What reads a material at a fragment.
struct MaterialReader
{
    key:       SurfaceKey
    options:   SurfaceOptions
    material:  *const MaterialConstants
    table:     u32           // Buffer table entry of the material records.
    bias:      f32           // Of the levels of the maps: negative when the frame renders below its output size and the temporal upscaler restores the detail.
    texCoords: [4] F32x2     // The sets that the mesh has, then the first one.
    color:     F32x4         // Of the vertices.
}

impl MaterialReader
{
    // Reports whether the material has `map`, and gives its descriptors. The neutral variant finds it out as it runs.
    mtd const find(map: SurfaceMap, descriptors: *U32x2)->bool
    {
        deref descriptors = .material.maps[cast(u32, map)]
        return .options.has(SurfaceOptions.Fallback) ? descriptors.x != 0 : .key.hasMap(map)
    }

    // Returns the coordinates where `map` is read: a set of the mesh, then its transform.
    mtd const coordinates(map: SurfaceMap)->F32x2
    {
        let place = cast(u32, map) * 2
        let row   = .material.mappings[place]
        let set   = .key.extraSets() != 0 ? cast(u32, clamp(cast(s32, row.w), 0_s32, 3_s32)) : 0
        let uv    = .texCoords[set]
        if not .key.has(SurfaceKey.TextureTransform) and not .options.has(SurfaceOptions.Fallback)
        {
            return uv
        }

        let next = .material.mappings[place + 1]
        return [Swag.vecDot(row.xy, uv) + row.z, Swag.vecDot(next.xy, uv) + next.z]
    }

    private mtd const sample(map: U32x2, at: F32x2)->F32x4
    {
        return Swag.Gpu.sample(textureAt(map.x), samplerAt(map.y), at, .bias)
    }

    // Returns the texel of `map`, one when the material has none.
    mtd const read(map: SurfaceMap)->F32x4
    {
        var found: U32x2
        return .find(map, ref found) ? .sample(found, .coordinates(map)) : splat4(1)
    }

    // Returns the texel of `map`, which holds a parameter of a lobe, averaged over the footprint of the shading. The normal maps keep the
    // detail of the base color: [[filteredRoughness]] accounts for the slopes that they do not resolve.
    mtd const readLobe(map: SurfaceMap)->F32x4
    {
        var found: U32x2
        return .find(map, ref found) ? Swag.Gpu.sample(textureAt(found.x), samplerAt(found.y), .coordinates(map)) : splat4(1)
    }

    private mtd const showsView(map: SurfaceMap)->bool => (cast(u32, .material.emissive.w) & (1_u32 << cast(u32, map))) != 0

    // Returns the texel of `map`, a color that can be the image of a view, which is encoded for a display.
    mtd const readColor(map: SurfaceMap)->F32x4
    {
        let color = .read(map)
        if (.key.has(SurfaceKey.ViewTextures) or .options.has(SurfaceOptions.Fallback)) and .showsView(map)
        {
            return withAlpha(decodeDisplay(color.xyz), color.w)
        }

        return color
    }

    mtd const baseColor()->F32x4
    {
        var found: U32x2
        var result = .material.baseColor
        if .find(.BaseColor, ref found)
        {
            result *= .readColor(.BaseColor)
        }

        if .find(.Opacity, ref found)
        {
            result.w *= .read(.Opacity).x
        }

        return .key.has(SurfaceKey.VertexColor) ? result * .color : result
    }

    mtd const alphaCutoff()->f32 => .material.dielectric.z

    // Returns the texel of a normal map, in the range 0 to 1, which `find` has found.
    private mtd const normalTexel(map: SurfaceMap, descriptors: U32x2)->F32x3
    {
        let uv     = .coordinates(map)
        var result = .sample(descriptors, uv).xyz

        // A companion holds the filtered Z of a map of two channels, read like it.
        let third = cast(u32, .material.mappings[cast(u32, map) * 2 + 1].w)
        if third != 0 and not .showsView(map)
        {
            result.z = .sample([third, descriptors.y], uv).x
        }

        // A map of two channels has a zero blue, even in a cooked pack. A map of three encodes an outward Z at or above one half.
        if result.z == 0
        {
            let xy = result.xy * 2 - 1
            result.z = 0.5 + 0.5 * Swag.sqrt(Swag.max(1 - Swag.vecDot(xy, xy), 0))
        }

        return result
    }
}

// The frame of a surface, on the side that the viewer sees.
struct SurfaceFrame
{
    normal, tangent, bitangent: F32x3     // The normal is the interpolated one.
    isOriented: bool     // The mesh gives the tangent, which its normal maps need.
}

// Returns the frame of a surface around a normal of any length. Without a tangent, any one serves the features that need it.
func surfaceFrame(normal: F32x3, tangent: F32x4, isFront: bool)->SurfaceFrame
{
    var ng         = normalize(normal)
    var t          = tangent.xyz - ng * Swag.vecDot(ng, tangent.xyz)
    let isOriented = Swag.vecDot(t, t) > 1e-12
    var b: F32x3
    if isOriented
    {
        t = normalize(t)
        b = Swag.vecCross(ng, t) * (tangent.w < 0 ? -1.0_f32 : 1.0)
    }
    else
    {
        let axis: F32x3 = Swag.abs(ng.y) < 0.999 ? [0, 1, 0] : [1, 0, 0]
        t = normalize(Swag.vecCross(axis, ng))
        b = Swag.vecCross(ng, t)
    }

    return isFront ? SurfaceFrame{ng, t, b, isOriented} : SurfaceFrame{-ng, -t, -b, isOriented}
}

impl SurfaceFrame
{
    // Returns the normal that a texel of a normal map tilts this frame to, and the variance of the slopes that it does not resolve.
    //
    // Filtering unit normals shortens their mean: its missing length measures the spread of the slopes (Toksvig). A margin for eight
    // bits keeps the lobe of the author at every level of a constant tilted normal.
    mtd const tilted(texel: F32x3, scale: f32, slopeVariance: *f32)->F32x3
    {
        let local  = texel * 2 - 1
        let length = Swag.min(Swag.sqrt(Swag.vecDot(local, local)) + 0.0068, 1)
        deref slopeVariance = scale * scale * (1 - length) / Swag.max(length, 1e-4)
        let turned = .tangent * (local.x * scale) + .bitangent * (local.y * scale) + .normal * local.z
        let square = Swag.vecDot(turned, turned)
        return square > 1e-12 ? turned * (1 / Swag.sqrt(square)) : .normal
    }
}

// What every lit surface has.
struct SurfaceCore
{
    baseColor: F32x3
    normal:    F32x3     // Of the shading, toward the viewer.
    metallic:  f32
    roughness: f32       // Perceptual, filtered.
    f0:        F32x3     // Of the dielectric layer.
    specular:  f32       // Weight of the dielectric reflection.
    occlusion: f32       // In the material.
}

// The materials that the scene projects on its surfaces.
//
// Their table has a header, which places a grid of 16 by 16 cells, the range of the list of each cell, then the lists and the decals.
private struct Decal
{
    depth, v, u: F32x4     // Rows of the inverse projection.
    material:    F32x4     // Record, placeholder of the base color map, weight of the angle.
}

// Returns a texel of the map of a decal, whose coordinates jump between decals: their steps come from the ones of the place.
private func sampleDecal(map: U32x2, uv, dx, dy: F32x2)->F32x4
{
    return Swag.Gpu.sampleGradient(textureAt(map.x), samplerAt(map.y), uv, dx, dy)
}

impl SurfaceCore
{
    // Puts the decals of `table` that cover `place` on the surface.
    mtd projectDecals(table, materialTable: u32, place, face: F32x3)
    {
        // The grid has its origin, its cells by meter and their counts, then the lists of the cells.
        let rows  = bufferAt!{F32x4}(table)
        let size  = rows[2].xyz
        let cell  = cast(U32x3, clamp((place - rows[0].xyz) * rows[1].xyz, splat3(0), size - 1))
        let range = cast #bit (U32x4, rows[3 + (cell.z * cast(u32, size.y) + cell.y) * cast(u32, size.x) + cell.x])
        let dx    = Swag.Gpu.dFdx(place)
        let dy    = Swag.Gpu.dFdy(place)
        for i in range.x until range.y
        {
            let decal        = cast(*const Decal, ref rows[cast #bit (u32, rows[i].x)])
            let at           = withAlpha(place, 1)
            let u            = decal.u
            let v            = decal.v
            let depth        = decal.depth
            let local: F32x3 = [Swag.vecDot(u, at), Swag.vecDot(v, at), Swag.vecDot(depth, at)]
            if Swag.vecAny(Swag.abs(local) > 1)
            {
                continue
            }

            let projector = decal.material
            let coverage  = projector.z == 0 ? 4 - 4 * Swag.abs(local.z) : Swag.vecDot(depth.xyz, face) * projector.z
            if coverage <= 0
            {
                continue
            }

            let material  = ref bufferAt!{MaterialConstants}(materialTable)[cast(u32, projector.x)]
            let uv        = local.xy * 0.5 + 0.5
            let du: F32x2 = [Swag.vecDot(u.xyz, dx) * 0.5, Swag.vecDot(v.xyz, dx) * 0.5]
            let dv: F32x2 = [Swag.vecDot(u.xyz, dy) * 0.5, Swag.vecDot(v.xyz, dy) * 0.5]
            var color     = material.baseColor
            let colorMap  = material.maps[cast(u32, SurfaceMap.BaseColor)]

            // A white placeholder has no mask of the coverage: wait for the first level of the image.
            if colorMap.x != 0 and colorMap.x == cast(u32, projector.y)
            {
                continue
            }

            if colorMap.x != 0
            {
                color *= sampleDecal(colorMap, uv, du, dv)
            }

            let weight    = color.w * Swag.min(coverage, 1)
            let surface   = material.surface
            var factors   = surface.xy
            let lobeMap   = material.maps[cast(u32, SurfaceMap.MetallicRoughness)]
            let normalMap = material.maps[cast(u32, SurfaceMap.Normal)]
            .baseColor = mix(.baseColor, color.xyz, weight)
            if lobeMap.x != 0
            {
                factors *= sampleDecal(lobeMap, uv, du, dv).zy
            }

            .metallic  = mix(.metallic, factors.x, weight)
            .roughness = mix(.roughness, factors.y, weight)
            if normalMap.x != 0
            {
                let slope = sampleDecal(normalMap, uv, du, dv).xy * 2 - 1
                let tilt  = normalize(u.xyz) * slope.x + normalize(v.xyz) * slope.y
                .normal = normalize(.normal + (tilt - .normal * Swag.vecDot(tilt, .normal)) * (weight * surface.z))
            }
        }
    }
}

impl MaterialReader
{
    // Returns the core of the material on `frame`, at `place` in the world.
    mtd const core(frame: *const SurfaceFrame, baseColor, place: F32x3)->SurfaceCore
    {
        var result   = SurfaceCore{baseColor: baseColor, normal: frame.normal, specular: 1, occlusion: 1}
        var variance = 0.0_f32
        let values   = .material.surface
        if .key.hasMap(.Normal) and frame.isOriented
        {
            result.normal = frame.tilted(.normalTexel(.Normal, .material.maps[cast(u32, SurfaceMap.Normal)]), values.z, ref variance)
        }

        result.metallic  = .key.has(SurfaceKey.Dielectric) ? 0.0_f32 : values.x
        result.roughness = values.y
        if .key.hasMap(.MetallicRoughness)
        {
            let texel = .readLobe(.MetallicRoughness)
            result.roughness *= texel.y
            result.metallic  *= texel.z
            if .key.hasMap(.Occlusion) and .key.has(SurfaceKey.SharedOcclusion)
            {
                result.occlusion = texel.x
            }
        }

        result.metallic  = clamp(result.metallic, 0.0_f32, 1.0_f32)
        result.roughness = clamp(result.roughness, 0.0_f32, 1.0_f32)
        if .key.has(SurfaceKey.Decals)
        {
            result.projectDecals(cast(u32, .material.attenuationColor.w), .table, place, frame.normal)
        }

        result.roughness = filteredRoughness(result.normal, result.roughness, variance)

        let ior   = .material.dielectric.x
        let ratio = (ior - 1) / (ior + 1)
        result.f0 = splat3(ratio * ratio)
        if .key.has(SurfaceKey.Specular)
        {
            var tint = .material.specularColor.xyz
            result.specular = .material.dielectric.y
            if .key.hasMap(.Specular)
            {
                result.specular *= .read(.Specular).w
            }

            if .key.hasMap(.SpecularColor)
            {
                tint *= .read(.SpecularColor).xyz
            }

            result.f0 = Swag.min(result.f0 * tint, splat3(1))
        }

        if .key.hasMap(.Occlusion)
        {
            if not .key.has(SurfaceKey.SharedOcclusion)
            {
                result.occlusion = .readLobe(.Occlusion).x
            }

            result.occlusion = 1 + values.w * (result.occlusion - 1)
        }

        return result
    }

    mtd const emission()->F32x3
    {
        var found: U32x2
        let result = .material.emissive.xyz
        return .find(.Emissive, ref found) ? result * .readColor(.Emissive).xyz : result
    }

    // Returns the share of the light that goes through a transmissive surface.
    mtd const transmission()->f32
    {
        if not .key.has(SurfaceKey.Transmission)
        {
            return 0
        }

        let result = .material.dielectric.w
        return .key.hasMap(.Transmission) ? result * .read(.Transmission).x : result
    }

    // Returns the share of the light that spreads through a surface to its other side.
    mtd const diffuseTransmission()->f32
    {
        if not .key.has(SurfaceKey.DiffuseTransmission)
        {
            return 0
        }

        let result = .material.diffuseTransmission.w
        return .key.hasMap(.DiffuseTransmission) ? result * .read(.DiffuseTransmission).w : result
    }
}

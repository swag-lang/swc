#global internal
#global namespace Shading

// What the forward passes read of a glTF material, after the Khronos glTF Sample Viewer (source/shaders/material_info.glsl).
const ReflectionMapIndex = 20_u32

// The material of a draw: one record of the material table, which a draw names in its push constants, so another material binds nothing.
struct MaterialConstants
{
    baseColor:           F32x4          // Linear color and opacity.
    emissive:            F32x4          // Emitted radiance, then the maps that show a view, a bit each: they hold display-encoded colors.
    surface:             F32x4          // Metallic, roughness, normal scale, occlusion strength.
    dielectric:          F32x4          // Index of refraction, specular factor, alpha cutoff, transmission.
    specularColor:       F32x4          // Dielectric specular color, parallax depth.
    clearcoat:           F32x4          // Clearcoat factor, roughness, normal scale, diffuse transmission directionality.
    sheen:               F32x4          // Color, roughness.
    volume:              F32x4          // Thickness, attenuation distance (zero for none), dispersion, refraction plane flag.
    attenuationColor:    F32x4          // Color of white light after the attenuation distance, then the table of the decals.
    iridescence:         F32x4          // Factor, film index of refraction, thickness range in nanometers.
    anisotropy:          F32x4          // Strength, cosine and sine of the rotation, then the angle of the cuticle of a fiber plus one, negated for an appearance color, or zero.
    diffuseTransmission: F32x4          // Color, factor.
    subsurfaceRadius:    F32x4          // World-space RGB lengths, then the share scattered.
    subsurfaceColor:     F32x4          // Scattering albedo, then one when the material gives it.
    mappings:            [42] F32x4     // Two rows for each map: transform, then the set of coordinates in the first W and the texture of the cooked normal Z in the second one, zero for none.
    maps:                [21] U32x2     // Texture and sampler of each map.
    reflectionStrength:  f32            // Share of the reflected environment that comes from the material, negative for mirror-ball projection.
    vertexColorChannels: u32            // RGB in bit zero, alpha in bit one.
    terrainLayers:       U32x4          // Records of the layers of a terrain plus one. Zero ends them.
    terrainParameters:   F32x2          // Terrain height blend and projection scale.
    wetnessResponse:     f32            // How much the projected wetness changes the surface.
    terrainMacro:        f32            // Large variation that hides the tiles of a terrain.
    iris:                F32x4          // Inverse radius, axial center and limbus in radii, caustic weight.
}

// Returns a perceptual roughness widened by the variation of the unit normal across the pixel, whose derivatives are `dx` and `dy`, so
// that a lobe narrower than the normals it covers does not alias: Tokuyoshi and Kaplanyan, "Improved Geometric Specular Antialiasing" (2019), with their kernel
// variance and clamp.
func filteredRoughness(dx, dy: F32x3, roughness, slopeVariance: f32)->f32
{
    let variance = 0.15915494 * (Swag.vecDot(dx, dx) + Swag.vecDot(dy, dy))
    let kernel   = Swag.min(2 * variance + slopeVariance, 0.18)
    let alpha    = roughness * roughness
    return Swag.sqrt(Swag.sqrt(clamp(alpha * alpha + kernel, 0.0_f32, 1.0_f32)))
}

// What the resolve of the visibility buffer knows of the triangle of a pixel, in place of the derivatives of the device: the other pixels
// of the quad can show other triangles.
struct SurfaceQuad
{
    side:         F32x2     // From the pixel to the other one of its row, then of its column. The derivatives go from the even one to the odd one.
    placeDx:      F32x3     // Derivatives of the place in the world,
    placeDy:      F32x3
    texDx:        [4] F32x2     // and of each set of coordinates.
    texDy:        [4] F32x2
    across, down: SurfaceFrame     // Frames of the triangle at the other pixels.
    recorded:     F32x4            // Normal, then roughness, of the G-buffer, for a key that takes them from there.
}

// A normal, and how it changes across the pixel. A forward pass finds the changes later, by its own derivatives.
struct MappedNormal
{
    normal, dx, dy: F32x3
    variance:       f32     // Of the slopes that the map does not resolve.
}

// What reads a material at a fragment.
struct MaterialReader
{
    key:       SurfaceKey
    options:   SurfaceOptions
    material:  *const MaterialConstants
    table:     u32             // Buffer table entry of the material records.
    bias:      f32             // Of the levels of the maps: negative when the frame renders below its output size and the temporal upscaler restores the detail.
    texCoords: [4] F32x2       // The sets that the mesh has, then the first one.
    color:     F32x4           // Of the vertices.
    isFront:   bool            // The viewer sees the front of the surface. Only the passes that shade it tell.
    quad:      SurfaceQuad     // For the resolve only.
}

struct TerrainSurfacePoint
{
    color:               F32x3
    tangentNormal:       F32x3
    roughness, metallic: f32
    variance:            f32
}

impl MaterialReader
{
    mtd const bakedIrradiance(table: u32, draw: *const DrawConstants, normal: F32x3, shadows: *BakedShadowVisibility, wantShadows: bool)->F32x4
    {
        if table == 0
        {
            return splat4(0)
        }

        let index = draw.irradiance()
        if index == 0
        {
            return splat4(0)
        }

        let map      = irradianceSample(table, index)
        let resolved = .options.pass() == .VisibilityResolve
        let uv       = .texCoords[map.set]
        if wantShadows and map.shadowRecord != 0
        {
            let shadow = bakedShadowSample(table, map.shadowRecord)
            if shadow.texture != 0
            {
                var dx, dy: F32x2
                if resolved
                {
                    dx = shadow.direction(.quad.texDx[map.set])
                    dy = shadow.direction(.quad.texDy[map.set])
                }

                let texel = irradianceTexel(shadow.texture, shadow.sampler, shadow.position(uv), dx, dy, resolved)
                deref shadows = bakedShadowVisibility(table, map.shadowRecord, texel)
            }
        }

        if map.texture == 0
        {
            return splat4(0)
        }

        let atlasUv      = map.position(uv)
        let coefficients = irradianceCoefficients(table, map.coefficientRecord)
        var dx, dy: F32x2
        if resolved
        {
            dx = map.direction(.quad.texDx[map.set])
            dy = map.direction(.quad.texDy[map.set])
        }

        let value    = irradianceTexel(map.texture, map.sampler, atlasUv, dx, dy, resolved)
        var strength = map.strength
        if coefficients.x != 0
        {
            let sample = irradianceTexel(coefficients.x, coefficients.y, atlasUv, dx, dy, resolved)
            strength *= directionalIrradiance(table, map.coefficientRecord, sample, normal)
        }

        return withAlpha(value.xyz * strength, 1)
    }

    private func irradianceTexel(texture, sampler: u32, uv, dx, dy: F32x2, resolved: bool)->F32x4
    {
        return resolved ? Swag.Shader.sampleGradient(textureAt(texture), samplerAt(sampler), uv, dx, dy) :
                          Swag.Shader.sample(textureAt(texture), samplerAt(sampler), uv)
    }

    mtd const hasTerrain()->bool => .material.terrainLayers.x != 0

    // Samples one UV0 map of a layer. Gradients are taken before branching on the paint weights.
    private mtd const terrainTexel(layer: *const MaterialConstants, map: SurfaceMap, coord, dx, dy: F32x2, fallback: F32x4)->F32x4
    {
        let descriptors = layer.maps[cast(u32, map)]
        if descriptors.x == 0
        {
            return fallback
        }

        let offset    = cast(u32, map) * 2
        let first     = layer.mappings[offset]
        let second    = layer.mappings[offset + 1]
        let at: F32x2 = [Swag.vecDot(first.xy, coord) + first.z, Swag.vecDot(second.xy, coord) + second.z]
        let sx: F32x2 = [Swag.vecDot(first.xy, dx), Swag.vecDot(second.xy, dx)]
        let sy: F32x2 = [Swag.vecDot(first.xy, dy), Swag.vecDot(second.xy, dy)]
        let sampler   = samplerAt(descriptors.y)
        var result    = Swag.Shader.sampleGradient(textureAt(descriptors.x), sampler, at, sx, sy)
        if map == .Normal
        {
            let third = cast(u32, second.w)
            if third
            {
                result.z = Swag.Shader.sampleGradient(textureAt(third), sampler, at, sx, sy).x
            }
            else if result.z == 0
            {
                let xy = result.xy * 2 - 1
                result.z = 0.5 + 0.5 * Swag.sqrt(Swag.max(1 - Swag.vecDot(xy, xy), 0))
            }
        }

        return result
    }

    mtd const terrainSurface(normal, place: F32x3)->TerrainSurfacePoint
    {
        let uv    = .texCoords[0]
        let dx    = .isResolved() ? .quad.texDx[0] : Swag.Shader.dFdx(uv)
        let dy    = .isResolved() ? .quad.texDy[0] : Swag.Shader.dFdy(uv)
        let scale = .material.terrainParameters.y
        let macro = terrainMacroGain(uv, .material.terrainMacro)
        if scale == 0
        {
            var flat = .terrainPlane(uv, dx, dy)
            flat.color *= macro
            return flat
        }

        let {dx: px, dy: py} = .placeSteps(place)
        let point:  F32x3    = [uv.x, place.y * scale, uv.y]
        let gx:     F32x3    = [dx.x, px.y * scale, dx.y]
        let gy:     F32x3    = [dy.x, py.y * scale, dy.y]
        let weights          = terrainAxes(normal)
        var result: TerrainSurfacePoint
        for axis in 3_u32 where weights[axis] > 0
        {
            let surface = .terrainPlane(terrainPlanar(point, axis), terrainPlanar(gx, axis), terrainPlanar(gy, axis))
            let weight  = weights[axis]
            result.color         += surface.color * weight
            result.metallic      += surface.metallic * weight
            result.roughness     += surface.roughness * surface.roughness * weight
            result.tangentNormal += terrainProjectedNormal(surface.tangentNormal, normal, axis) * weight
            result.variance      += surface.variance * weight
        }

        result.roughness = Swag.sqrt(result.roughness)
        result.color     *= macro
        return result
    }

    private mtd const terrainPlane(point, stepX, stepY: F32x2)->TerrainSurfacePoint
    {
        let layers = .material.terrainLayers
        let paint  = terrainPaint(.color, layers)
        let warp   = .material.terrainMacro
        let uv     = terrainDetailUv(point, warp)
        let dx     = warp > 0 ? terrainDetailUv(point + stepX, warp) - uv : stepX
        let dy     = warp > 0 ? terrainDetailUv(point + stepY, warp) - uv : stepY
        let scale  = Swag.exp2(.bias)
        let table  = bufferAt!{MaterialConstants}(.table)
        var sr:      [4] F32x4
        var heights: F32x4
        for i in 4 where layers[i] != 0 and paint[i] > 0
        {
            let layer = ref table[layers[i] - 1]
            sr[i]      = .terrainTexel(layer, .MetallicRoughness, uv, dx, dy, [0.5, 1, 1, 1])
            heights[i] = clamp(sr[i].x, 0_f32, 1_f32)
        }

        let weights = terrainHeightWeights(paint, heights, .material.terrainParameters.x)
        var result: TerrainSurfacePoint
        for i in 4 where weights[i] > 0
        {
            let layer    = ref table[layers[i] - 1]
            let color    = .terrainTexel(layer, .BaseColor, uv, dx * scale, dy * scale, splat4(1))
            let n        = .terrainTexel(layer, .Normal, uv, dx * scale, dy * scale, [0.5, 0.5, 1, 1]).xyz * 2 - 1
            let strength = layer.surface.z
            let r        = clamp(sr[i].y * layer.surface.y, 0_f32, 1_f32)
            let m        = clamp(sr[i].z * layer.surface.x, 0_f32, 1_f32)
            result.color         += color.xyz * layer.baseColor.xyz * weights[i]
            result.roughness     += r * r * weights[i]
            result.metallic      += m * weights[i]
            result.tangentNormal += cast(F32x3, [n.x * strength, n.y * strength, n.z]) * weights[i]
        }

        let mean = Swag.min(Swag.sqrt(Swag.vecDot(result.tangentNormal, result.tangentNormal)) + 0.0068, 1)
        result.variance  = (1 - mean) / Swag.max(mean, 1e-4)
        result.color     *= .material.baseColor.xyz
        result.roughness = Swag.sqrt(result.roughness)
        return result
    }

    // Offsets the shared UV0 lookup by the first crossing of the height field in tangent space.
    mtd applyParallax(normal: F32x3, tangent: F32x4, toCamera: F32x3)
    {
        let depth = .material.specularColor.w
        let map   = .material.maps[cast(u32, SurfaceMap.MetallicRoughness)]
        if depth <= 0 or map.x == 0 or Swag.vecDot(tangent.xyz, tangent.xyz) <= 1e-12
        {
            return
        }

        let shape = surfaceFrame(normal, tangent, .isFront)
        if not shape.isOriented
        {
            return
        }

        let uv       = .coordinates(.MetallicRoughness)
        let {dx, dy} = .isResolved() ? .steps(.MetallicRoughness) : {Swag.Shader.dFdx(uv), Swag.Shader.dFdy(uv)}
        let view     = normalize(toCamera)
        let z        = Swag.vecDot(view, shape.normal)
        if z <= 0.08
        {
            return
        }

        let direction: F32x2 = [Swag.vecDot(view, shape.tangent), Swag.vecDot(view, shape.bitangent)]
        let grazing          = clamp((z - 0.08) / 0.14, 0.0_f32, 1.0_f32)
        let travel           = direction * (depth * grazing / Swag.max(z, 0.22))
        let mapping          = cast(u32, SurfaceMap.MetallicRoughness) * 2
        let row0             = .material.mappings[mapping].xy
        let row1             = .material.mappings[mapping + 1].xy
        let delta:     F32x2 = [Swag.vecDot(row0, travel), Swag.vecDot(row1, travel)]
        let mipScale         = Swag.exp2(.bias)
        let texture          = textureAt(map.x)
        let sampler          = samplerAt(map.y)
        let count            = cast(u32, 8 + 24 * (1 - clamp(z, 0.0_f32, 1.0_f32)))
        let step             = 1 / cast(f32, count)
        var previous         = clamp(Swag.Shader.sampleGradient(texture, sampler, uv, dx * mipScale, dy * mipScale).x, 0.0_f32, 1.0_f32) - 1
        if previous >= 0
        {
            return
        }

        for layer in 1_u32 to count
        {
            let t      = cast(f32, layer) * step
            let height = clamp(Swag.Shader.sampleGradient(texture, sampler, uv - delta * t, dx * mipScale, dy * mipScale).x, 0.0_f32, 1.0_f32)
            let hit    = t + height - 1
            if hit >= 0
            {
                let fraction = clamp(hit / Swag.max(hit - previous, 1e-6), 0.0_f32, 1.0_f32)
                .texCoords[0] -= travel * (t - step * fraction)
                return
            }

            previous = hit
        }

        .texCoords[0] -= travel
    }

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

    // Reports whether the fragment shades a pixel of the visibility buffer.
    private mtd const isResolved()->bool => .options.pass() == .VisibilityResolve

    // Returns the derivatives of the coordinates where the resolve reads `map`.
    private mtd const steps(map: SurfaceMap)->{dx, dy: F32x2}
    {
        let place = cast(u32, map) * 2
        let row   = .material.mappings[place]
        let set   = .key.extraSets() != 0 ? cast(u32, clamp(cast(s32, row.w), 0_s32, 3_s32)) : 0
        let dx    = .quad.texDx[set]
        let dy    = .quad.texDy[set]
        if not .key.has(SurfaceKey.TextureTransform) and not .options.has(SurfaceOptions.Fallback)
        {
            return {dx, dy}
        }

        let next = .material.mappings[place + 1]
        return {[Swag.vecDot(row.xy, dx), Swag.vecDot(next.xy, dx)], [Swag.vecDot(row.xy, dy), Swag.vecDot(next.xy, dy)]}
    }

    // Returns the derivatives of `place`, the one of the surface in the world.
    mtd const placeSteps(place: F32x3)->{dx, dy: F32x3}
    {
        return .isResolved() ? {.quad.placeDx, .quad.placeDy} : {Swag.Shader.dFdx(place), Swag.Shader.dFdy(place)}
    }

    // Converts scattering lengths to angular widths using the change of the underlying smooth normal per world unit.
    mtd const subsurfaceWidth(normal, place: F32x3)->F32x3
    {
        let {dx, dy}  = .placeSteps(place)
        let nx        = .isResolved() ? .quad.across.normal - normal : Swag.Shader.dFdx(normal)
        let ny        = .isResolved() ? .quad.down.normal - normal : Swag.Shader.dFdy(normal)
        let curvature = Swag.sqrt((Swag.vecDot(nx, nx) + Swag.vecDot(ny, ny)) / Swag.max(Swag.vecDot(dx, dx) + Swag.vecDot(dy, dy), 1e-20))
        return clamp(.material.subsurfaceRadius.xyz * curvature, splat3(0), splat3(1))
    }

    // Samples a texture of `map` at `at`, with a bias of its level.
    private mtd const sample(map: SurfaceMap, from: U32x2, at: F32x2, bias: f32)->F32x4
    {
        if .isResolved()
        {
            let {dx, dy} = .steps(map)
            let scale    = Swag.exp2(bias)
            return Swag.Shader.sampleGradient(textureAt(from.x), samplerAt(from.y), at, dx * scale, dy * scale)
        }

        return Swag.Shader.sample(textureAt(from.x), samplerAt(from.y), at, bias)
    }

    // Returns the texel of `map`, one when the material has none.
    mtd const read(map: SurfaceMap)->F32x4
    {
        var found: U32x2
        return .find(map, ref found) ? .sample(map, found, .coordinates(map), .bias) : splat4(1)
    }

    // Returns the texel of `map`, which holds a parameter of a lobe, averaged over the footprint of the shading. The normal maps keep the
    // detail of the base color: [[filteredRoughness]] accounts for the slopes that they do not resolve.
    mtd const readLobe(map: SurfaceMap)->F32x4
    {
        var found: U32x2
        return .find(map, ref found) ? .sample(map, found, .coordinates(map), 0) : splat4(1)
    }

    private mtd const showsView(map: SurfaceMap)->bool => (cast(u32, .material.emissive.w) & (1_u32 << cast(u32, map))) != 0

    // Returns the texel of `map`, a color that can be the image of a view, which is encoded for a display.
    mtd const readColor(map: SurfaceMap)->F32x4
    {
        let color = .read(map)
        if (.key.has(SurfaceKey.ViewTextures) or .options.has(SurfaceOptions.Fallback)) and .showsView(map)
        {
            return withAlpha(decodeSrgb(color.xyz), color.w)
        }

        return color
    }

    mtd const baseColor()->F32x4
    {
        if .hasTerrain()
        {
            return withAlpha(.material.baseColor.xyz, 1)
        }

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

        if .key.has(SurfaceKey.VertexColor)
        {
            let channels = .material.vertexColorChannels
            if (channels & 1) != 0
            {
                result = withAlpha(result.xyz * .color.xyz, result.w)
            }

            if (channels & 2) != 0
            {
                result.w *= .color.w
            }
        }

        return result
    }

    mtd const alphaCutoff()->f32 => .material.dielectric.z

    // Returns the texel of a normal map at `uv`, in the range 0 to 1.
    private mtd const normalTexel(map: SurfaceMap, uv: F32x2)->F32x3
    {
        let descriptors = .material.maps[cast(u32, map)]
        var result      = .sample(map, descriptors, uv, .bias).xyz

        // A companion holds the filtered Z of a map of two channels, read like it.
        let third = cast(u32, .material.mappings[cast(u32, map) * 2 + 1].w)
        if third != 0 and not .showsView(map)
        {
            result.z = .sample(map, [third, descriptors.y], uv, .bias).x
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

// Reads the retained film and the water that still covers it through one field sample.
private struct WetnessSource
{
    domain: F32x4
    field:  F32x4     // Texture descriptor packed in X, reference elevation in Y.
}

private func wetnessAt(sources: U32x4, place: F32x3)->f32
{
    var coverage  = 0.0_f32
    var immersion = 0.0_f32
    if sources.y == 0
    {
        return coverage
    }

    let fields = bufferAt!{WetnessSource}(sources.x)
    for i in sources.y
    {
        let field = ref fields[i]
        let uv    = (place.xz - field.domain.xy) * field.domain.zw
        if Swag.vecAny(uv < 0) or Swag.vecAny(uv > 1)
        {
            continue
        }

        let column = sampleTexture(cast #bit (u32, field.field.x), sources.z, uv, 0)
        if column.y > 0.001
        {
            let height = place.y - field.field.y - column.x / column.y
            coverage = Swag.max(coverage, column.y * (1 - smoothstep(-0.035, 0.09, height)))
        }

        // The film is at the air/solid interface. The live water surface
        // supplies the reflection and refraction on a submerged bed.
        let flooded = smoothstep(0.004, 0.008, column.w)
        let exposed = smoothstep(-0.005, 0.022, (place.y - field.field.y) - column.z)
        immersion = Swag.max(immersion, flooded * (1 - exposed))
    }

    return coverage * (1 - immersion)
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
    return Swag.Shader.sampleGradient(textureAt(map.x), samplerAt(map.y), uv, dx, dy)
}

impl SurfaceCore
{
    // Puts the decals of `table` that cover `place` on the surface. `dx` and `dy` are the derivatives of the place.
    mtd projectDecals(table, materialTable: u32, place, face, dx, dy: F32x3)
    {
        // The grid has its origin, its cells by meter and their counts, then the lists of the cells.
        let rows  = bufferAt!{F32x4}(table)
        let size  = rows[2].xyz
        let cell  = cast(U32x3, clamp((place - rows[0].xyz) * rows[1].xyz, splat3(0), size - 1))
        let range = cast #bit (U32x4, rows[3 + (cell.z * cast(u32, size.y) + cell.y) * cast(u32, size.x) + cell.x])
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
    // Returns the normal of `map` on `frame`, or the one of the frame without a map.
    mtd const mappedNormal(map: SurfaceMap, frame: *const SurfaceFrame, scale: f32)->MappedNormal
    {
        let isMapped = .key.hasMap(map) and frame.isOriented
        let uv       = .coordinates(map)
        var result   = MappedNormal{normal: frame.normal}
        if isMapped
        {
            result.normal = frame.tilted(.normalTexel(map, uv), scale, ref result.variance)
        }

        if .isResolved()
        {
            let {dx, dy} = .steps(map)
            let side     = .quad.side
            result.dx = side.x * (.neighborNormal(map, ref .quad.across, uv + side.x * dx, scale, isMapped) - result.normal)
            result.dy = side.y * (.neighborNormal(map, ref .quad.down, uv + side.y * dy, scale, isMapped) - result.normal)
        }

        return result
    }

    // Returns the normal of the triangle at another pixel of the quad.
    private mtd const neighborNormal(map: SurfaceMap, frame: *const SurfaceFrame, uv: F32x2, scale: f32, isMapped: bool)->F32x3
    {
        var variance: f32
        return isMapped and frame.isOriented ? frame.tilted(.normalTexel(map, uv), scale, ref variance) : frame.normal
    }

    // Returns the roughness of a lobe around `normal`, which `mapped` gave.
    mtd const lobeRoughness(mapped: *const MappedNormal, normal: F32x3, roughness: f32)->f32
    {
        let dx = .isResolved() ? mapped.dx : Swag.Shader.dFdx(normal)
        let dy = .isResolved() ? mapped.dy : Swag.Shader.dFdy(normal)
        return filteredRoughness(dx, dy, roughness, mapped.variance)
    }

    // Returns the core of the material on `frame`, at `place` in the world.
    mtd const core(frame: *const SurfaceFrame, baseColor, place: F32x3, wetnessSources: U32x4)->SurfaceCore
    {
        let isRecorded = .key.has(SurfaceKey.RecordedNormal)
        let values     = .material.surface
        var result     = SurfaceCore{baseColor: baseColor, specular: 1, occlusion: 1}
        var mapped: MappedNormal
        if isRecorded
        {
            result.normal = .quad.recorded.xyz
        }
        else
        {
            mapped        = .mappedNormal(.Normal, frame, values.z)
            result.normal = mapped.normal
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

        if .hasTerrain()
        {
            let terrain = .terrainSurface(frame.normal, place)
            result.baseColor = terrain.color
            result.metallic  = terrain.metallic
            result.roughness = terrain.roughness
            if not isRecorded and (.material.terrainParameters.y != 0 or frame.isOriented)
            {
                let n     = terrain.tangentNormal
                let world = .material.terrainParameters.y != 0 ? n :
                            frame.tangent * n.x + frame.bitangent * n.y + frame.normal * n.z
                if Swag.vecDot(world, world) > 1e-12
                {
                    result.normal = normalize(world)
                }
            }

            mapped.variance = terrain.variance
        }

        result.metallic  = clamp(result.metallic, 0.0_f32, 1.0_f32)
        result.roughness = clamp(result.roughness, 0.0_f32, 1.0_f32)
        if .key.has(SurfaceKey.SurfaceLayers)
        {
            let decals = cast(u32, .material.attenuationColor.w)
            if decals != 0
            {
                let {dx, dy} = .placeSteps(place)
                let normal   = result.normal
                result.projectDecals(decals, .table, place, frame.normal, dx, dy)
                if isRecorded
                {
                    result.normal = normal
                }
            }

            let response = .material.wetnessResponse
            if response > 0 and wetnessSources.y != 0
            {
                let wet = response * wetnessAt(wetnessSources, place)
                result.baseColor *= 1 - wet * (0.50 - 0.35 * result.metallic)
                result.roughness = mix(result.roughness, Swag.min(result.roughness, 0.24), 0.78 * wet)
            }
        }

        result.roughness = isRecorded ? .quad.recorded.w : .lobeRoughness(ref mapped, result.normal, result.roughness)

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

#global internal
#global namespace Shading

// What the forward passes read of a glTF material, after the Khronos glTF Sample Viewer (source/shaders/material_info.glsl).
const ReflectionMapIndex = 20_u32

// Interface between a material asset's Swag function and the raster passes.
struct MaterialShaderInput
{
    worldPosition, geometricNormal, cameraPosition: F32x3
    pixelDepth: f32
    tangent, bitangent: F32x3
    faceSign: f32
    texCoords: [4] F32x2
    vertexColor: F32x4
    parameters: F32x4
    extraParameters: F32x4
    worldPositionDx, worldPositionDy: F32x3
    shadingNormal, shadingNormalDx, shadingNormalDy: F32x3
    objectCenter: F32x3
    instanceRandom: f32
    objectOrigin, objectAxisX, objectAxisY, objectAxisZ, objectNormal: F32x3
    texCoordDx, texCoordDy: [4] F32x2
    shaderMapTable, shaderMapFirst, shaderMapCount: u32
    textures: [ShaderTextureCount] U32x2
    viewTextures: u32
    textureBias: f32
    time: f32
}

func sampleMaterialTexture(input: *const MaterialShaderInput, map: SurfaceMap, uv, dx, dy: F32x2)->F32x4
{
    let slot = cast(u32, map)
    if slot < FirstShaderTexture or slot >= MaterialTextureCount
    {
        return splat4(1)
    }

    let from = input.textures[slot - FirstShaderTexture]
    if from.x == 0
    {
        return splat4(1)
    }

    var color: F32x4
    #static if HasMaterialDisplacement
    {
        discard dx
        discard dy
        color = Swag.Shader.sampleLevel(textureAt(from.x), samplerAt(from.y), uv, 0)
    }
    else
    {
        let scale = Swag.exp2(input.textureBias)
        color = Swag.Shader.sampleGradient(textureAt(from.x), samplerAt(from.y), uv, dx * scale, dy * scale)
    }
    if (map == .ShaderColor0 or map == .ShaderColor1 or map == .ShaderColor2 or map == .ShaderColor3) and (input.viewTextures & (1_u32 << slot)) != 0
    {
        return withAlpha(decodeSrgb(color.xyz), color.w)
    }

    return color
}

func sampleMaterialTextureAt(input: *const MaterialShaderInput, index: u32, uv, dx, dy: F32x2)->F32x4
{
    if index >= input.shaderMapCount or input.shaderMapTable == 0
    {
        return splat4(1)
    }

    let pair = bufferAt!{U32x4}(input.shaderMapTable)[input.shaderMapFirst + index]
    if pair.x == 0
    {
        return splat4(1)
    }

    #static if HasMaterialDisplacement
    {
        discard dx
        discard dy
        return Swag.Shader.sampleLevel(textureAt(pair.x), samplerAt(pair.y), uv, 0)
    }
    else
    {
        let scale = Swag.exp2(input.textureBias)
        return Swag.Shader.sampleGradient(textureAt(pair.x), samplerAt(pair.y), uv, dx * scale, dy * scale)
    }
}

struct MaterialShaderSurface
{
    specularTint, scatterTint: F32x3
    baseColor: F32x3
    metallic, roughness, occlusion: f32
    emission: F32x3
    normal, tangentNormal: F32x3
    opacity: f32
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
    quad:      SurfaceQuad     // Triangle data for the resolve and saved UV derivatives for forward parallax.
    parallaxGradients: bool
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

    // Reports whether the material blends terrain layers, which leave it without a texture of its own.
    //
    // The options tell it first: the code of the layers is longer than the one of any other material, and its registers slow down every
    // pixel of a shader that holds it, even when no pixel runs it.
    mtd const hasTerrain()->bool => .mayHaveTerrain() and .material.terrainLayers.x != 0

    private mtd const mayHaveTerrain()->bool => .options.has(SurfaceOptions.Fallback) or .options.has(SurfaceOptions.Relief)

    private mtd const mayHaveParallax()->bool => .options.has(SurfaceOptions.Fallback) or (.options.has(SurfaceOptions.Relief) and .key.hasMap(.MetallicRoughness))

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

    // Offsets the material lookups by the first crossing of the height field in tangent space.
    mtd applyParallax(normal: F32x3, tangent: F32x4, toCamera: F32x3)
    {
        if not .mayHaveParallax()
        {
            return
        }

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

        // The shifted UV can jump between two heights within a quad. Keep the
        // footprint of the original chart, like the visibility resolve does.
        if not .isResolved()
        {
            for set in .key.extraSets() + 1
            {
                let coord       = .texCoords[set]
                .quad.texDx[set] = Swag.Shader.dFdx(coord)
                .quad.texDy[set] = Swag.Shader.dFdy(coord)
            }

            .parallaxGradients = true
        }

        let uv       = .coordinates(.MetallicRoughness)
        let {dx, dy} = .steps(.MetallicRoughness)
        let view     = normalize(toCamera)
        let z        = Swag.vecDot(view, shape.normal)
        let direction: F32x2 = [Swag.vecDot(view, shape.tangent), Swag.vecDot(view, shape.bitangent)]
        let grazing          = clamp((z - 0.08) / 0.14, 0.0_f32, 1.0_f32)
        let travel           = direction * (depth * grazing / Swag.max(z, 0.22))
        // The raster uses quad derivatives to move the other UVs. Read them before the view-angle exit.
        let offsets          = .parallaxOffsets(travel)
        if Swag.vecAll(travel == 0)
        {
            return
        }

        let mapping          = cast(u32, SurfaceMap.MetallicRoughness) * 2
        let row0             = .material.mappings[mapping]
        let row1             = .material.mappings[mapping + 1].xy
        let heightOffset     = offsets[.coordinateSet(row0.w)]
        let delta:     F32x2 = [Swag.vecDot(row0.xy, heightOffset), Swag.vecDot(row1, heightOffset)]
        let mipScale         = Swag.exp2(.bias)
        let sx               = dx * mipScale
        let sy               = dy * mipScale
        let texture          = textureAt(map.x)
        let sampler          = samplerAt(map.y)
        let count            = cast(u32, 8 + 24 * (1 - clamp(z, 0.0_f32, 1.0_f32)))
        let step             = 1 / cast(f32, count)
        var previous         = clamp(Swag.Shader.sampleGradient(texture, sampler, uv, sx, sy).x, 0.0_f32, 1.0_f32) - 1
        if previous >= 0
        {
            return
        }

        var crossing = 1.0_f32
        for layer in 1_u32 to count
        {
            let t      = cast(f32, layer) * step
            let height = clamp(Swag.Shader.sampleGradient(texture, sampler, uv - delta * t, sx, sy).x, 0.0_f32, 1.0_f32)
            let hit    = t + height - 1
            if hit >= 0
            {
                var low     = t - step
                var high    = t
                var lowHit  = previous
                var highHit = hit
                // A steep height change makes interpolation across the full
                // step unreliable. Narrow only those brackets before blending.
                if hit - previous > 2 * step
                {
                    for _ in 2
                    {
                        let mid       = (low + high) * 0.5
                        let midHeight = clamp(Swag.Shader.sampleGradient(texture, sampler, uv - delta * mid, sx, sy).x, 0.0_f32, 1.0_f32)
                        let midHit    = mid + midHeight - 1
                        if midHit >= 0
                        {
                            high    = mid
                            highHit = midHit
                        }
                        else
                        {
                            low    = mid
                            lowHit = midHit
                        }
                    }
                }

                let fraction = clamp(highHit / Swag.max(highHit - lowHit, 1e-6), 0.0_f32, 1.0_f32)
                crossing = high - (high - low) * fraction
                break
            }

            previous = hit
        }

        for set in .key.extraSets() + 1
        {
            .texCoords[set] -= offsets[set] * crossing
        }
    }

    // Expresses the authored UV0 displacement in the other coordinate sets of the same triangle.
    private mtd const parallaxOffsets(travel: F32x2)->[4] F32x2
    {
        var result: #returntype
        result[0] = travel
        let extra = cast(u32, .key.extraSets())
        if extra == 0
        {
            return result
        }

        let {dx, dy}    = .coordinateSteps(0)
        let determinant = dx.x * dy.y - dx.y * dy.x
        let extent      = Swag.sqrt(Swag.vecDot(dx, dx) * Swag.vecDot(dy, dy))
        if Swag.abs(determinant) <= Swag.max(extent * 1e-4, 1e-20)
        {
            return result
        }

        // Find a displacement in the pixel plane that gives `travel` in UV0, then apply its
        // two components to each chart. A collapsed UV0 gives no displacement in other sets.
        let x = (travel.x * dy.y - travel.y * dy.x) / determinant
        let y = (travel.y * dx.x - travel.x * dx.y) / determinant
        for set in 1_u32 to extra
        {
            let steps = .coordinateSteps(set)
            result[set] = steps.dx * x + steps.dy * y
        }

        return result
    }

    private mtd const coordinateSet(encoded: f32)->u32
    {
        return .key.extraSets() != 0 ? cast(u32, clamp(cast(s32, encoded), 0_s32, 3_s32)) : 0
    }

    // Returns the value of a set of coordinates. The sets that the mesh lacks hold the value of the first one.
    //
    // A device keeps an array that a variable indexes in memory, and the values of the sets in registers: select them.
    private mtd const ofSet(values: [4] F32x2, set: u32)->F32x2
    {
        var result = values[0]
        for index in 1_u32 until 4 where index <= .key.extraSets()
        {
            result = set == index ? values[index] : result
        }

        return result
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
        let set   = .coordinateSet(row.w)
        let uv    = .ofSet(.texCoords, set)
        if not .key.has(SurfaceKey.TextureTransform) and not .options.has(SurfaceOptions.Fallback)
        {
            return uv
        }

        let next = .material.mappings[place + 1]
        return [Swag.vecDot(row.xy, uv) + row.z, Swag.vecDot(next.xy, uv) + next.z]
    }

    // Reports whether the fragment shades a pixel of the visibility buffer.
    private mtd const isResolved()->bool => .options.pass() == .VisibilityResolve

    private mtd const coordinateSteps(set: u32)->struct {dx, dy: F32x2}
    {
        if .isResolved() or .parallaxGradients
        {
            return {.ofSet(.quad.texDx, set), .ofSet(.quad.texDy, set)}
        }

        let uv = .ofSet(.texCoords, set)
        return {Swag.Shader.dFdx(uv), Swag.Shader.dFdy(uv)}
    }

    // Returns the derivatives of the original chart of `map`, after its transform.
    private mtd const steps(map: SurfaceMap)->struct {dx, dy: F32x2}
    {
        let place = cast(u32, map) * 2
        let row   = .material.mappings[place]
        let set   = .coordinateSet(row.w)
        let dx    = .ofSet(.quad.texDx, set)
        let dy    = .ofSet(.quad.texDy, set)
        if not .key.has(SurfaceKey.TextureTransform) and not .options.has(SurfaceOptions.Fallback)
        {
            return {dx, dy}
        }

        let next = .material.mappings[place + 1]
        return {[Swag.vecDot(row.xy, dx), Swag.vecDot(next.xy, dx)], [Swag.vecDot(row.xy, dy), Swag.vecDot(next.xy, dy)]}
    }

    // Returns the derivatives of `place`, the one of the surface in the world.
    mtd const placeSteps(place: F32x3)->struct {dx, dy: F32x3}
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
        if .isResolved() or .parallaxGradients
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

    private mtd const showsView(map: SurfaceMap)->bool => (cast #bit (u32, .material.emissive.w) & (1_u32 << cast(u32, map))) != 0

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

    private mtd const applyBaseColorMap!{Feedback: bool}(color: F32x4, feedback, partition: u32)->F32x4
    {
        #static if HasVirtualBaseColor
        {
            if .material.virtualBaseColor and not .showsView(.BaseColor)
            {
                let at = .coordinates(.BaseColor)
                let steps = .isResolved() or .parallaxGradients ? .steps(.BaseColor) : {Swag.Shader.dFdx(at), Swag.Shader.dFdy(at)}
                let pageMap = VirtualTextureBinding.fromTable(.material.virtualBaseColor)
                return color * pageMap.sampleGradients!{Feedback}(at, steps.dx, steps.dy, .bias, feedback, partition, .material.virtualFeedbackBase)
            }
        }

        var found: U32x2
        return .find(.BaseColor, ref found) ? color * .readColor(.BaseColor) : color
    }

    mtd const baseColor!{Feedback: bool = false}(feedback = 0_u32, partition = 0_u32)->F32x4
    {
        if .hasTerrain()
        {
            return withAlpha(.material.baseColor.xyz, 1)
        }

        var found: U32x2
        var result = .applyBaseColorMap!{Feedback}(.material.baseColor, feedback, partition)

        if .find(.Opacity, ref found)
        {
            result.w *= .read(.Opacity).x
        }

        if .key.has(SurfaceKey.VertexColor)
        {
            let channels = .material.surfaceFlags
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
    mtd const tilted(texel: F32x3, scale: f32, slopeVariance: *f32)->F32x3
    {
        let local = texel * 2 - 1
        deref slopeVariance = normalSlopeVariance(local, scale)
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
    shaderEmission: F32x3
    shaderScatter: F32x3
    shaderOpacity: f32     // Negative when the material shader leaves the opacity of the material.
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
// The header gives the grid origin, cells per meter, dimensions and conservative world bounds.
const DecalGridHeaderRows = 5_u32
const DecalIndicesPerRow  = 4_u32

private struct Decal
{
    depth, v, u: F32x4     // Rows of the inverse projection.
    material:    F32x4     // Record, placeholder of the base color map, weight of the angle.
}

// A decal uses the projector's chart and the map's own transform. Derive the gradients from the place,
// since the chart can jump between decals.
private func sampleDecal(material: *const MaterialConstants, slot: SurfaceMap, map: U32x2, uv, dx, dy: F32x2)->F32x4
{
    let index     = cast(u32, slot) * 2
    let u         = material.mappings[index]
    let v         = material.mappings[index + 1]
    let at: F32x2 = [Swag.vecDot(u.xy, uv) + u.z, Swag.vecDot(v.xy, uv) + v.z]
    let sx: F32x2 = [Swag.vecDot(u.xy, dx), Swag.vecDot(v.xy, dx)]
    let sy: F32x2 = [Swag.vecDot(u.xy, dy), Swag.vecDot(v.xy, dy)]
    return Swag.Shader.sampleGradient(textureAt(map.x), samplerAt(map.y), at, sx, sy)
}

func decalCandidates(rows: [*] const F32x4, place: F32x3)->U32x2
{
    if Swag.vecAny(place < rows[3].xyz) or Swag.vecAny(place > rows[4].xyz)
    {
        return [0, 0]
    }

    let size  = rows[2].xyz
    let cell  = cast(U32x3, clamp((place - rows[0].xyz) * rows[1].xyz, splat3(0), size - 1))
    let index = (cell.z * cast(u32, size.y) + cell.y) * cast(u32, size.x) + cell.x
    return (cast #bit (U32x4, rows[DecalGridHeaderRows + index])).xy
}

impl SurfaceCore
{
    // Puts the decals of `table` that cover `place` on the surface. `dx` and `dy` are the derivatives of the place.
    mtd projectDecals(table, materialTable: u32, place, face, dx, dy: F32x3)
    {
        let rows  = bufferAt!{F32x4}(table)
        let range = decalCandidates(rows, place)
        for i in range.x until range.y
        {
            let indices      = cast #bit (U32x4, rows[i / DecalIndicesPerRow])
            let decal        = cast(*const Decal, ref rows[indices[i % DecalIndicesPerRow]])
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
                color *= sampleDecal(material, .BaseColor, colorMap, uv, du, dv)
            }

            let opacityMap = material.maps[cast(u32, SurfaceMap.Opacity)]
            if opacityMap.x != 0
            {
                color.w *= sampleDecal(material, .Opacity, opacityMap, uv, du, dv).x
            }

            let weight    = color.w * Swag.min(coverage, 1)
            let surface   = material.surface
            var factors   = surface.xy
            let lobeMap   = material.maps[cast(u32, SurfaceMap.MetallicRoughness)]
            let normalMap = material.maps[cast(u32, SurfaceMap.Normal)]
            .baseColor = mix(.baseColor, color.xyz, weight)
            if lobeMap.x != 0
            {
                factors *= sampleDecal(material, .MetallicRoughness, lobeMap, uv, du, dv).zy
            }

            .metallic  = mix(.metallic, factors.x, weight)
            .roughness = mix(.roughness, factors.y, weight)
            if normalMap.x != 0
            {
                let slope = sampleDecal(material, .Normal, normalMap, uv, du, dv).xy * 2 - 1

                // Green points up the image, and V down.
                let tilt = normalize(u.xyz) * slope.x - normalize(v.xyz) * slope.y
                if projector.w != 0
                {
                    let bent = tilt * surface.z - normalize(depth.xyz) * Swag.sqrt(Swag.max(1 - Swag.vecDot(slope, slope), 0))
                    let sum  = mix(.normal, normalize(bent), weight)

                    // A surface that looks away from the projector can cancel its normal: keep it there.
                    .normal = Swag.vecDot(sum, sum) > 1e-6 ? normalize(sum) : .normal
                }
                else
                {
                    .normal = normalize(.normal + (tilt - .normal * Swag.vecDot(tilt, .normal)) * (weight * surface.z))
                }
            }
        }
    }
}

impl MaterialReader
{
    // Returns `color` under the decals of the scene, for a pass that shows the base color alone.
    mtd const decaledColor(color, normal, place: F32x3)->F32x3
    {
        let decals = cast(u32, .material.attenuationColor.w)
        if decals == 0
        {
            return color
        }

        let {dx, dy} = .placeSteps(place)
        let face = normalize(normal) * (.isFront ? 1.0_f32 : -1.0_f32)
        var core = SurfaceCore{baseColor: color, normal: face}
        core.projectDecals(decals, .table, place, face, dx, dy)
        return core.baseColor
    }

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
    mtd const core(frame: *const SurfaceFrame, baseColor, place: F32x3, frameData: *const FrameConstants, drawTable, instance: u32)->SurfaceCore
    {
        #static if not HasMaterialShader
        {
            discard drawTable
            discard instance
        }

        let isRecorded = .key.has(SurfaceKey.RecordedNormal)
        let values     = .material.surface
        var result     = SurfaceCore{baseColor: baseColor, specular: 1, occlusion: 1}
        var shaderSpecular = splat3(1)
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

        if .key.hasMap(.Occlusion)
        {
            if not .key.has(SurfaceKey.SharedOcclusion)
            {
                result.occlusion = .readLobe(.Occlusion).x
            }

            result.occlusion = 1 + values.w * (result.occlusion - 1)
        }

        #static if HasMaterialShader
        {
            let {dx, dy} = .placeSteps(place)
            var input = MaterialShaderInput{worldPosition: place, geometricNormal: frame.normal, time: frameData.materialTime,
                                            shaderMapTable: frameData.shaderMaps, shaderMapFirst: .material.shaderMaps.x,
                                            shaderMapCount: .material.shaderMaps.y,
                                            cameraPosition: frameData.cameraPosition.xyz, texCoords: .texCoords,
                                            vertexColor: .color, parameters: .material.shaderParameters,
                                            extraParameters: .material.extraShaderParameters,
                                            worldPositionDx: dx, worldPositionDy: dy, textureBias: .bias,
                                            viewTextures: cast #bit (u32, .material.emissive.w)}
            // Read the same texture normal for forward and resolved material expressions.
            if isRecorded
            {
                mapped = .mappedNormal(.Normal, frame, values.z)
            }
            // The W lane of the clip position is the distance along the view.
            input.pixelDepth = transform(frameData.viewProjection, withAlpha(place, 1)).w
            input.tangent = frame.tangent
            input.bitangent = frame.bitangent
            input.faceSign = .isFront ? 1.0_f32 : -1.0_f32
            input.shadingNormal = mapped.normal
            input.shadingNormalDx = .isResolved() ? mapped.dx : Swag.Shader.dFdx(mapped.normal)
            input.shadingNormalDy = .isResolved() ? mapped.dy : Swag.Shader.dFdy(mapped.normal)
            let draw = drawRecordAt(drawTable, instance)
            input.objectOrigin = draw.model[3].xyz
            input.objectCenter = draw.object.xyz
            input.instanceRandom = draw.object.w
            input.objectAxisX  = draw.model[0].xyz
            input.objectAxisY  = draw.model[1].xyz
            input.objectAxisZ  = draw.model[2].xyz
            let local: F32x3   = [Swag.vecDot(frame.normal, input.objectAxisX),
                                  Swag.vecDot(frame.normal, input.objectAxisY),
                                  Swag.vecDot(frame.normal, input.objectAxisZ)]
            let lengthSquared = Swag.vecDot(local, local)
            input.objectNormal = lengthSquared > 1e-20 ? local / Swag.sqrt(lengthSquared) : frame.normal
            for index in 4_u32
            {
                let steps = .coordinateSteps(index)
                input.texCoordDx[index] = steps.dx
                input.texCoordDy[index] = steps.dy
            }

            for index in ShaderTextureCount
            {
                input.textures[index] = .material.maps[FirstShaderTexture + index]
            }

            var surface = MaterialShaderSurface{baseColor: result.baseColor, metallic: result.metallic,
                                                specularTint: splat3(1), scatterTint: splat3(1),
                                                roughness: result.roughness, occlusion: result.occlusion,
                                                emission: .emission(), normal: result.normal, opacity: -1}
            shadeMaterial(ref input, ref surface)
            result.baseColor = surface.baseColor
            result.metallic  = surface.metallic
            result.roughness = surface.roughness
            result.occlusion = clamp(surface.occlusion, 0.0_f32, 1.0_f32)
            result.shaderEmission = Swag.max(surface.emission, splat3(0))
            result.shaderOpacity = Swag.min(surface.opacity, 1.0_f32)
            result.shaderScatter = Swag.max(surface.scatterTint, splat3(0))
            shaderSpecular = Swag.max(surface.specularTint, splat3(0))
            if not isRecorded
            {
                var normal = surface.normal
                let tangent = surface.tangentNormal
                if frame.isOriented and Swag.vecDot(tangent, tangent) > 1e-12
                {
                    normal = frame.tangent * tangent.x + frame.bitangent * tangent.y + frame.normal * tangent.z
                }
                let square = Swag.vecDot(normal, normal)
                if square > 1e-12 and Swag.vecAny(normal != result.normal)
                {
                    result.normal = normal / Swag.sqrt(square)
                }
            }
        }

        if not .key.has(SurfaceKey.Unlit)
        {
            // A surface cannot reflect more light than it receives, whatever tint multiplies its map.
            result.baseColor = clamp(result.baseColor, splat3(0), splat3(1))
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
            let wetnessSources = frameData.wetnessSources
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
        result.f0 = Swag.min(shaderSpecular * (ratio * ratio), splat3(1))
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

        return result
    }

    mtd const emission(core: *const SurfaceCore)->F32x3
    {
        #static if HasMaterialShader
        {
            return core.shaderEmission
        }
        else
        {
            discard core
            return .emission()
        }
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

        return .material.dielectric.w * .read(.Transmission).x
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

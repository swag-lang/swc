#global internal
#global namespace Shading

// What a pass needs to know about the surfaces that its rays hit.
#[Swag.EnumFlags]
enum SurfaceParts: u32
{
    None           = 0x00
    Transmission   = 0x01     // The light that goes through them.
    SharedEmission = 0x02     // Without the emission that only an image can see, for a light that several frames keep.
    FrontOnly      = 0x04     // Nothing but the place, for the back of a surface with one side. See [[TraceSurface.isRejected]].
    MaterialFactors = 0x08    // Read the material factors without maps or baked irradiance.
    VirtualBaseColor = 0x10   // Read virtual pages for base color where the raster material has a binding.
    BaseColorOnly   = 0x20    // Read base color, with no other material map or baked irradiance.
}

// A point of a surface, with its material.
struct TraceSurface
{
    position:     F32x3
    normal:       F32x3     // Of the shading, on the side that the ray comes from.
    geometric:    F32x3     // Of the triangle, on the same side.
    isFront:      bool      // The ray comes from the side of the normals of the vertices.
    isUnlit:      bool
    liveColor:    bool     // A view attachment can change each frame.
    isRejected:   bool     // The back of a surface with one side.
    material:     u32
    baseColor:    F32x3
    metallic:     f32
    roughness:    f32
    dielectricF0: F32x3     // Tinted reflectance at normal incidence, before the specular factor.
    specular:     f32       // Specular factor.
    emission:     F32x3     // Radiance toward the ray, zero from the back of a surface with one side.
    transmission: F32x4     // Tint and factor of the diffuse transmission.
    irradiance:   F32x4     // Baked indirect diffuse irradiance, with validity in W.
    bakedShadows: BakedShadowVisibility
}

// The fifth power of the Fresnel term of Schlick.
func grazingOf(cosine: f32)->f32
{
    let x      = 1 - clamp(cosine, 0.0_f32, 1.0_f32)
    let square = x * x
    return square * square * x
}

func traceAlpha(roughness: f32)->f32
{
    let r = clamp(roughness, 0.03_f32, 1.0_f32)
    return r * r
}

// Returns the direction of a ray past a surface of this ratio of indices, or zeros when it is reflected whole.
func refract(direction, normal: F32x3, ratio: f32)->F32x3
{
    let cosine = Swag.vecDot(normal, direction)
    let square = 1 - ratio * ratio * (1 - cosine * cosine)
    return square < 0 ? splat3(0) : direction * ratio - normal * (ratio * cosine + Swag.sqrt(square))
}

// Returns the covariance of the weights of a triangle's second and third corners under a
// circular ray footprint. The incidence floor bounds the footprint near grazing angles.
func rayFootprint(ab, ac, area, direction: F32x3, width: f32)->struct {areaFactor: f32, covariance: F32x3}
{
    let square          = Swag.vecDot(area, area)
    let projected       = Swag.vecDot(area, direction)
    let projectedSquare = projected * projected
    let determinant     = Swag.max(projectedSquare, 0.04 * square)
    let seen            = Swag.max(Swag.sqrt(determinant), 1e-16)
    let areaFactor      = width * width / seen
    if determinant <= 1e-32
    {
        return {areaFactor, splat3(0)}
    }

    let projection = clamp((square - determinant) / Swag.max(square - projectedSquare, 1e-32), 0.0_f32, 1.0_f32)
    let b = Swag.vecDot(ab, direction)
    let c = Swag.vecDot(ac, direction)
    let gram: F32x3 = [Swag.vecDot(ac, ac) - projection * c * c,
                        Swag.vecDot(ab, ab) - projection * b * b,
                        projection * b * c - Swag.vecDot(ab, ac)]
    return {areaFactor, gram * (areaFactor / seen)}
}

impl TraceScene
{
    mtd const bakedIrradiance(tables: U32x2, instance: u32, at: *const TraceCoordinates, normal: F32x3, shadows: *BakedShadowVisibility)->F32x4
    {
        let index = bufferAt!{u32}(tables.y)[instance]
        if index == 0
        {
            return splat4(0)
        }

        let map   = irradianceSample(tables.x, index)
        let place = .setPlace(at, map.set)
        if map.shadowRecord != 0
        {
            let shadow = bakedShadowSample(tables.x, map.shadowRecord)
            if shadow.texture != 0
            {
                let area  = place.area * edgeArea(shadow.u.xy, shadow.v.xy)
                let texel = tracedIrradianceTexel(shadow.texture, shadow.sampler, shadow.position(place.uv), area)
                deref shadows = bakedShadowVisibility(tables.x, map.shadowRecord, texel)
            }
        }

        if map.texture == 0
        {
            return splat4(0)
        }

        let area         = place.area * edgeArea(map.u.xy, map.v.xy)
        let uv           = map.position(place.uv)
        let value        = tracedIrradianceTexel(map.texture, map.sampler, uv, area)
        let coefficients = irradianceCoefficients(tables.x, map.coefficientRecord)
        var strength     = map.strength
        if coefficients.x != 0
        {
            let sample = tracedIrradianceTexel(coefficients.x, coefficients.y, uv, area)
            strength *= directionalIrradiance(tables.x, map.coefficientRecord, sample, normal)
        }

        return withAlpha(value.xyz * strength, 1)
    }

    private func tracedIrradianceTexel(texture, sampler: u32, uv: F32x2, area: f32)->F32x4
    {
        var level = 0_f32
        if area > 0
        {
            let size = cast(F32x2, Swag.Shader.extent(textureAt(texture)))
            level = 0.5 * Swag.log2(Swag.max(1, area * size.x * size.y))
        }

        return sampleTexture(texture, sampler, uv, level)
    }


    // Returns the surface at a hit of a ray, whose maps are averaged over the patch that `footprint` covers across the ray.
    //
    // `isPlace` asks for the place of the hit alone. The normal of its triangle is then the authored one, on either side.
    mtd const surface!{Parts: SurfaceParts}(hit: TraceHit, direction: F32x3, footprint = 0.0_f32, isPlace = false, feedback = 0_u32)->TraceSurface
    {
        let record    = .instance(hit.instance)
        let toWorld   = record.toWorld
        let toObject  = record.toObject
        let triangle  = .triangle(hit.triangle)
        let primitive = .primitive(record.info.x)
        let w: F32x3  = [1 - hit.weights.x - hit.weights.y, hit.weights.x, hit.weights.y]
        let rows      = triangle.xyz * 3
        let a0        = .vertexRow(rows.x)
        let a1        = .vertexRow(rows.x + 1)
        let b0        = .vertexRow(rows.y)
        let b1        = .vertexRow(rows.y + 1)
        let c0        = .vertexRow(rows.z)
        let c1        = .vertexRow(rows.z + 1)
        var normal    = toObject.normal(a1.xyz * w.x + b1.xyz * w.y + c1.xyz * w.z)

        // Move the edges without the translation, which can be much larger than the triangle.
        let ab   = toWorld.direction(b0.xyz - a0.xyz)
        let ac   = toWorld.direction(c0.xyz - a0.xyz)
        let area = Swag.vecCross(ab, ac)

        // Follow the winding of the raster passes. A tilted normal of the shading must never change the side that emits.
        let isMirrored = Swag.vecDot(Swag.vecCross(toWorld.x.xyz, toWorld.y.xyz), toWorld.z.xyz) < 0
        var geometric  = normalize(area)
        if isMirrored
        {
            geometric = -geometric
        }

        var result = TraceSurface{
            position: toWorld.point(a0.xyz * w.x + b0.xyz * w.y + c0.xyz * w.z),
            isFront: Swag.vecDot(geometric, direction) < 0,
            material: primitive.z}
        if (Parts & .FrontOnly) != .None
        {
            let flags = .materialFlags(primitive.z)
            result.isRejected = not result.isFront and (flags & MaterialDoubleSided) == 0
            if isPlace or result.isRejected and (flags & (MaterialThinGlass | MaterialShell)) == 0
            {
                result.geometric = geometric
                return result
            }
        }

        let uvA: F32x2 = [a0.w, a1.w]
        let uvB: F32x2 = [b0.w, b1.w]
        let uvC: F32x2 = [c0.w, c1.w]
        var at = TraceCoordinates{vertices: triangle.xyz, extra: primitive.w, weights: w, uv: uvA * w.x + uvB * w.y + uvC * w.z}
        if footprint > 0
        {
            let measure = rayFootprint(ab, ac, area, direction, footprint)
            at.footprint = measure.areaFactor
            at.uvArea    = measure.areaFactor * edgeArea(uvB - uvA, uvC - uvA)
            at.barycentricCovariance = measure.covariance
            let first  = uvB - uvA
            let second = uvC - uvA
            at.uvCovariance = transformFootprint(at.barycentricCovariance, [first.x, second.x], [first.y, second.y])
        }

        let material = .material(primitive.z)
        let emission = material.emission
        let flags    = cast #bit (u32, emission.w)
        let values   = material.surface
        const HasMaps = (Parts & (.MaterialFactors | .BaseColorOnly)) == .None
        const HasBaseColor = HasMaps or (Parts & .BaseColorOnly) != .None
        let textures = HasMaps ? material.textures : cast(U32x4, [0, 0, 0, 0])
        let samplers = material.samplers
        let viewMaps = HasBaseColor ? .viewColorMask(primitive.z) : 0
        result.liveColor = viewMaps != 0
        let paint    = .vertexColor(triangle.xyz, primitive.w, w)
        var base     = material.base * ((flags & MaterialIgnoresVertexRgb) == 0 ? withAlpha(paint.xyz, 1) : splat4(1))
        if HasBaseColor
        {
            base *= .hitColor!{(Parts & .VirtualBaseColor) != .None}(primitive.z, flags, ref at, .BaseColor,
                                                                  MapBaseColor, material.textures.x, samplers.x, viewMaps, feedback)
        }

        if (Parts & .Transmission) != .None and (Parts & .BaseColorOnly) == .None and (flags & MaterialDiffuseTransmission) != 0
        {
            result.transmission = HasMaps ? .diffuseTransmission(primitive.z, flags, ref at) :
                                            clamp(material.transmission, splat4(0), splat4(1))
        }

        let ior = material.coverage.w
        let f0  = (ior - 1) / (ior + 1)
        result.dielectricF0 = splat3(f0 * f0)
        result.baseColor    = base.xyz
        result.metallic     = values.x
        result.roughness    = values.y
        result.specular     = values.w
        result.isUnlit      = (flags & MaterialUnlit) != 0
        if HasMaps and (flags & MaterialSpecular) != 0
        {
            .readSpecular(primitive.z, ref at, ref result)
        }

        if textures.y != 0
        {
            let map = .sampleHitMap(textures.y, samplers.y, ref at, primitive.z, flags, MapMetallicRoughness)
            result.roughness *= map.y
            result.metallic  *= map.z
        }

        // The material of a terrain has no map of its own. One place turns the normal, since a second copy would grow every traced
        // shader.
        let isTerrain     = HasMaps and material.terrainLayers.x != 0
        let isProjected   = isTerrain and material.terrainParameters.y > 0
        var mapped: F32x3 = [0, 0, 1]
        var slopeVariance = 0.0_f32
        if isTerrain
        {
            mapped = .terrainHit(ref result, material, paint, ref at, normal, area)
        }
        else if textures.z != 0
        {
            let local = .hitNormalTexel(ref at, primitive.z, flags, textures.z, samplers.z)
            slopeVariance = normalSlopeVariance(local, values.z)
            mapped = [local.x * values.z, local.y * values.z, local.z]
        }

        if isProjected
        {
            normal = mapped
        }
        else if isTerrain or textures.z != 0
        {
            let tilted = .mapHitNormal(normal, rows, ref at, ref toWorld, isMirrored, mapped)
            normal = tilted.normal
            if tilted.isOriented and slopeVariance > 0
            {
                // The ray has no quad derivatives. Resolve the spread already present in the filtered normal map.
                result.roughness = filteredRoughness(splat3(0), splat3(0), result.roughness, slopeVariance)
            }
        }

        if not result.isUnlit
        {
            result.baseColor = clamp(result.baseColor, splat3(0), splat3(1))
        }

        result.normal    = result.isFront ? normal : -normal
        result.geometric = result.isFront ? geometric : -geometric
        if HasMaps and not result.isUnlit
        {
            let baked = .frame().irradiance
            if baked.x != 0 and baked.y != 0
            {
                result.irradiance = .bakedIrradiance(baked.xy, hit.instance, ref at, result.normal, ref result.bakedShadows)
            }

            if result.irradiance.w == 0 and baked.w != 0
            {
                result.irradiance = bakedVolumeIrradiance(baked.w, result.position, result.normal)
            }
        }

        if result.isFront or (flags & MaterialDoubleSided) != 0
        {
            var emitted = emission.xyz
            if (Parts & .SharedEmission) != .None and (flags & MaterialVisibleEmission) != 0
            {
                emitted = splat3(0)
            }

            if HasMaps and Swag.vecAny(emitted != 0)
            {
                emitted *= .hitColor(primitive.z, flags, ref at, .Emissive, MapEmissive, textures.w, samplers.w, viewMaps).xyz
            }

            result.emission = emitted
        }

        return result
    }

    mtd const viewColorMask(index: u32)->u32
    {
        let frame = .frame()
        if (frame.counts.w & FrameViewTextures) == 0
        {
            return 0
        }

        return cast #bit (u32, bufferAt!{MaterialConstants}(frame.materialTable)[index].emissive.w)
    }

    // A view attachment is display-encoded. Read it with the current view's raster mapping
    // and sampler, leaving the authored ray material table shared by all views.
    mtd const hitColor!{Virtual: bool = false}(index, flags: u32, at: *const TraceCoordinates, slot: SurfaceMap,
                                              map, texture, sampler, viewMaps: u32, feedback = 0_u32)->F32x4
    {
        let raster = cast(u32, slot)
        if (viewMaps & (1_u32 << raster)) != 0
        {
            let record  = ref bufferAt!{MaterialConstants}(.frame().materialTable)[index]
            let binding = record.maps[raster]
            let place   = .mappedPlace(at, record.mappings[raster * 2], record.mappings[raster * 2 + 1].xyz)
            let color   = sampleHitPlace(binding.x, binding.y, place)
            return withAlpha(decodeSrgb(color.xyz), color.w)
        }

        #static if Virtual
        {
            let table = .frame().materialTable
            if slot == .BaseColor and table
            {
                let record = ref bufferAt!{MaterialConstants}(table)[index]
                if record.virtualBaseColor
                {
                    let pageMap = VirtualTextureBinding.fromTable(record.virtualBaseColor)
                    let place = .mapPlace(at, index, flags, map)
                    let size = cast(F32x2, pageMap.image.xy)
                    return pageMap.sample!{true}(place.uv, place.mip(size), feedback, partition: 1, pageBase: record.virtualFeedbackBase)
                }
            }
        }

        return texture != 0 ? .sampleHitMap(texture, sampler, at, index, flags, map) : splat4(1)
    }

    private mtd const readSpecular(index: u32, at: *const TraceCoordinates, surface: *TraceSurface)
    {
        let table = .frame().materialTable
        if table == 0
        {
            return
        }

        let record = ref bufferAt!{MaterialConstants}(table)[index]
        var tint     = record.specularColor.xyz
        let color    = cast(u32, SurfaceMap.SpecularColor)
        let colorMap = record.maps[color]
        if colorMap.x != 0
        {
            let place = .mappedPlace(at, record.mappings[color * 2], record.mappings[color * 2 + 1].xyz)
            tint *= sampleHitPlace(colorMap.x, colorMap.y, place).xyz
        }

        surface.dielectricF0 = Swag.min(surface.dielectricF0 * tint, splat3(1))
        let weight    = cast(u32, SurfaceMap.Specular)
        let weightMap = record.maps[weight]
        if weightMap.x != 0
        {
            let place = .mappedPlace(at, record.mappings[weight * 2], record.mappings[weight * 2 + 1].xyz)
            surface.specular *= sampleHitPlace(weightMap.x, weightMap.y, place).w
        }
    }

    // Resolves the same terrain palette at the ray's footprint on its proxy triangle.
    //
    // It returns the normal of the maps in the tangent frame, or the normal in the world when the layers are projected along the axes.
    private mtd const terrainHit(surface: *TraceSurface, material: *const TraceMaterial, paint: F32x4, at: *const TraceCoordinates, normal, area: F32x3)->F32x3
    {
        // One loop for both cases, which keeps one copy of the palette.
        let scale         = material.terrainParameters.y
        let isFlat        = scale <= 0
        let point:  F32x3 = [at.uv.x, surface.position.y * scale, at.uv.y]
        let weights       = Swag.vecSelect(splat3(scale) <= 0, cast(F32x3, [0, 1, 0]), terrainAxes(normal))
        var mapped: F32x3
        surface.baseColor = splat3(0)
        surface.roughness = 0
        surface.metallic  = 0
        for axis in 3_u32 where weights[axis] > 0
        {
            var sample = deref at
            if not isFlat
            {
                sample.uv     = terrainPlanar(point, axis)
                sample.uvArea = at.footprint * Swag.abs(area[axis]) * scale * scale
                sample.uvCovariance = splat3(0)
            }

            sample.uv = terrainDetailUv(sample.uv, material.terrainParameters.z)
            var shaded: TraceSurface
            let local  = .terrainHitPlane(ref shaded, material, paint, ref sample)
            let weight = weights[axis]
            surface.baseColor += shaded.baseColor * weight
            surface.roughness += shaded.roughness * shaded.roughness * weight
            surface.metallic  += shaded.metallic * weight
            mapped += isFlat ? local : terrainProjectedNormal(local, normal, axis) * weight
        }

        surface.roughness = Swag.sqrt(surface.roughness)
        surface.baseColor *= terrainMacroGain(at.uv, material.terrainParameters.z)
        if isFlat
        {
            return mapped
        }

        return Swag.vecDot(mapped, mapped) > 1e-12 ? normalize(mapped) : normal
    }

    private mtd const terrainHitPlane(surface: *TraceSurface, material: *const TraceMaterial, paint: F32x4, at: *const TraceCoordinates)->F32x3
    {
        let layers = material.terrainLayers
        let mask   = terrainPaint(paint, layers)
        var parameters: [4] F32x4
        var heights:    F32x4
        for i in 4 where layers[i] != 0 and mask[i] > 0
        {
            let index = layers[i] - 1
            let layer = .material(index)
            let flags = cast #bit (u32, layer.emission.w)
            parameters[i] = layer.textures.y != 0 ? .sampleHitMap(layer.textures.y, layer.samplers.y, at, index, flags, MapMetallicRoughness) : [0.5, 1, 1, 1]
            heights[i]    = clamp(parameters[i].x, 0_f32, 1_f32)
        }

        let weights = terrainHeightWeights(mask, heights, material.terrainParameters.x)
        var mixed: F32x3
        surface.baseColor = splat3(0)
        surface.roughness = 0
        surface.metallic  = 0
        for i in 4 where weights[i] > 0
        {
            let index = layers[i] - 1
            let layer = .material(index)
            let flags = cast #bit (u32, layer.emission.w)
            let color = layer.textures.x != 0 ? .sampleHitMap(layer.textures.x, layer.samplers.x, at, index, flags, MapBaseColor).xyz : splat3(1)
            let r     = clamp(parameters[i].y * layer.surface.y, 0_f32, 1_f32)
            surface.baseColor += color * layer.base.xyz * weights[i]
            surface.roughness += r * r * weights[i]
            surface.metallic  += clamp(parameters[i].z * layer.surface.x, 0_f32, 1_f32) * weights[i]
            let n = layer.textures.z != 0 ? .hitNormalTexel(at, index, flags, layer.textures.z, layer.samplers.z, layer.surface.z) : cast(F32x3, [0, 0, 1])
            mixed += n * weights[i]
        }

        surface.baseColor *= material.base.xyz
        surface.roughness = Swag.sqrt(surface.roughness)
        return mixed
    }

    // Returns the normal of a point for `mapped`, a normal in the tangent frame of its triangle.
    private mtd const mapHitNormal(normal: F32x3, rows: U32x3, at: *const TraceCoordinates, toWorld: *const TraceRows, isMirrored: bool, mapped: F32x3)->struct {normal: F32x3, isOriented: bool}
    {
        let w     = at.weights
        let local = .vertexRow(rows.x + 2) * w.x + .vertexRow(rows.y + 2) * w.y + .vertexRow(rows.z + 2) * w.z
        if Swag.vecDot(local.xyz, local.xyz) <= 0
        {
            return {normal, false}
        }

        let along   = normalize(toWorld.direction(local.xyz))
        let tangent = normalize(along - normal * Swag.vecDot(normal, along))

        // A reflection reverses the orientation of the frame of the tangent.
        let side      = (local.w < 0) != isMirrored ? -1.0_f32 : 1.0_f32
        let bitangent = Swag.vecCross(normal, tangent) * side
        let tilted    = tangent * mapped.x + bitangent * mapped.y + normal * mapped.z
        let square    = Swag.vecDot(tilted, tilted)
        return {square > 1e-12 ? tilted * (1 / Swag.sqrt(square)) : normal, true}
    }

    private mtd const hitNormalTexel(at: *const TraceCoordinates, material, flags, texture, sampler: u32, scale = 1.0_f32)->F32x3
    {
        var mapped = .sampleHitMap(texture, sampler, at, material, flags, MapNormal).xyz * 2 - 1

        // A map of two channels can have a third one in another texture, with the same coordinates.
        let third = cast(u32, .material(material).mappings[MapNormal * 2 + 1].w)
        if third != 0
        {
            mapped.z = .sampleHitMap(third, sampler, at, material, flags, MapNormal).x * 2 - 1
        }

        // Without it, the third channel reads as zero.
        if mapped.z == -1
        {
            mapped.z = Swag.sqrt(Swag.max(1 - mapped.x * mapped.x - mapped.y * mapped.y, 0))
        }

        return [mapped.x * scale, mapped.y * scale, mapped.z]
    }
}

impl Tracer
{
    // Returns the light that goes on along a ray through a smooth sheet without thickness.
    mtd const sheetTransmission(sheet: TraceHit, direction: F32x3)->F32x3
    {
        const Parts = (Mode & .CoverageFactors) != .None ? SurfaceParts.MaterialFactors : .None
        let glass    = .scene.surface!{Parts}(sheet, direction)
        let material = .scene.material(glass.material)
        let ior      = Swag.max(material.coverage.w, 0)
        var fresnel  = 0.0_f32
        if ior != 1
        {
            let edge = (ior - 1) / (ior + 1)
            let f0   = edge * edge
            fresnel = (f0 + (1 - f0) * grazingOf(Swag.abs(Swag.vecDot(glass.normal, direction)))) * clamp(glass.specular, 0.0_f32, 1.0_f32)
        }

        var color = glass.baseColor
        var share = 1 - fresnel
        if (Mode & .Shells) != .None and (cast #bit (u32, material.emission.w) & MaterialShell) != 0
        {
            // Count both sides of the shell, and the part of the texel that is not metal.
            share *= (1 - fresnel) * (1 - glass.metallic)
            let filter = material.transmission
            if filter.w > 0
            {
                // Turn the refracted ray, of length one, into the units of the mesh, as the transmission of a volume does.
                let normal  = Swag.vecDot(glass.normal, direction) < 0 ? glass.normal : -glass.normal
                let path    = refract(direction, normal, 1 / Swag.max(ior, 1))
                let rows    = .scene.instance(sheet.instance).toObject
                let local   = rows.direction(path)
                let through = filter.w / Swag.max(Swag.sqrt(Swag.vecDot(local, local)), 1e-8)
                color *= Swag.exp2(Swag.log2(filter.xyz) * through)
            }
        }

        return clamp(color, splat3(0), splat3(1)) * share
    }

    // Returns the light that goes through the panes that a ray has met before `reach`.
    mtd const panesTransmission(reach: f32, direction: F32x3)->F32x3
    {
        if not .pane.isFound() or .pane.distance >= reach
        {
            return splat3(1)
        }

        if (Mode & (.Shells | .Films)) == .None
        {
            return .sheetTransmission(.pane, direction)
        }

        // One loop holds the material of both.
        var result = splat3(1)
        let count  = .secondPane.distance < reach ? 2_u32 : 1
        for i in count
        {
            result *= .sheetTransmission(i == 0 ? .pane : .secondPane, direction)
        }

        return result
    }
}

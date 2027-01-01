#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The light that a fragment of a material sends to the viewer, which the opaque and the transparent passes share.

// Returns a color that a target of half floats holds: the highlight of a mirror smaller than a pixel can pass its range. Keeps
// infinities out of the bloom and of the history.
func storedLight(color: F32x3)->F32x3 => Swag.min(color, splat3(65504))

// Returns the share of a light that reaches a surface seen at the pixel `at`.
private func lightVisibility!{Options: u64, IsDirectional: bool}(frame: *const FrameConstants, lights: SceneLights, light: *const LightRecord, surface: *const ShadowSurface, at: F32x4)->F32x3
{
    var share = 1.0_f32
    #static if IsDirectional
    {
        share = lights.mediumTransmittance(surface.place, -light.direction)
        #static if not SurfaceOptions{Options}.isBlended()
        {
            let traced = frame.contactShadows
            if traced.z != 0 and light.shadows.y == traced.y
            {
                return splat3(tracedVisibility(traced.x, at, surface.depth) * share)
            }

            share *= contactVisibility(frame, light, at, surface.depth)
        }
    }

    #static if not SurfaceOptions{Options}.has(SurfaceOptions.NoShadowMaps)
    {
        const IsPunctual = SurfaceOptions{Options}.has(SurfaceOptions.PunctualOnly)
        const HasFilters = SurfaceOptions{Options}.has(SurfaceOptions.FilteredShadows)
        const HasMarks   = SurfaceOptions{Options}.has(SurfaceOptions.MarksPages)
        const IsClassic  = SurfaceOptions{Options}.has(SurfaceOptions.SunOnly)
        return share > 0 ? lights.casterVisibility!{IsDirectional, IsPunctual, HasFilters, HasMarks, IsClassic}(light, surface) * share : splat3(0)
    }
    else
    {
        return splat3(share)
    }
}

impl LitSurface
{
    // Returns the light of a light of the scene that the surface sends to the viewer.
    private mtd const directLight!{Options: u64, IsDirectional: bool}(response: *const LobeResponse, lights: SceneLights, light: *const LightRecord, receiver: *const ShadowSurface, frame: *const FrameConstants, draw: *const DrawConstants, at: F32x4, baked: *const BakedShadowVisibility)->F32x3
    {
        var incidence: Incidence
        if not .incidence(lights, light, IsDirectional, SurfaceOptions{Options}.has(SurfaceOptions.PunctualOnly), ref incidence)
        {
            return splat3(0)
        }

        var shadowed = deref receiver
        if .layers.scatter > 0 and Swag.vecDot(.face, incidence.toward) < 0
        {
            shadowed.normal = -.face
        }

        // A clipped emitter can contribute to no lobe. Transparent receivers still mark shadow pages.
        let incoming = .iris.x > 0 ? .shadeIris(ref incidence, draw) :
                       .key.isLayered() ? .shadeLayers(ref incidence, draw) : response.shade(ref incidence)
        #static if not SurfaceOptions{Options}.has(SurfaceOptions.MarksPages)
        {
            if not Swag.vecAny(incoming != 0)
            {
                return splat3(0)
            }
        }

        let visibility = lightVisibility!{Options, IsDirectional}(frame, lights, light, ref shadowed, at)
        if not Swag.vecAny(visibility > 0)
        {
            return splat3(0)
        }

        return incoming * visibility * baked.forLight(light.bakedShadowKey())
    }
}

impl MaterialReader
{
    // Returns what comes through `surface` from its other side.
    private mtd const throughLight!{Options: u64}(surface: *const LitSurface, frame: *const FrameConstants, draw: *const DrawConstants, field: ProbeField, at: F32x4)->ThroughLight
    {
        let options = SurfaceOptions{Options}
        let layers  = ref surface.layers
        let normal  = surface.core.normal
        var result: ThroughLight
        if .key.has(SurfaceKey.DiffuseTransmission) and layers.scatter > 0
        {
            var back: F32x4
            if options.has(SurfaceOptions.Probes) and field.volume != 0
            {
                back = field.irradiance(surface.place, -surface.face, -normal)
                let sheet = field.sheetRadiance(surface.place, surface.face, draw.model[3].xyz)
                back = mix(back, withAlpha(sheet.xyz, 1), sheet.w)
            }

            result.scattered = diffuseLight(surface.sky, -normal, back, surface.core.occlusion) * layers.scatterColor
            if .key.has(SurfaceKey.Volume)
            {
                result.scattered = attenuate(result.scattered, splat3(layers.thickness * draw.meanScale()), layers.medium, layers.reach)
            }
        }

        if .key.has(SurfaceKey.Transmission)
        {
            result.refracted = frame.refractedLight(surface, draw, at)
        }

        return result
    }
}

// Returns the light that a fragment of a mesh sends to the viewer, before the exposure, and its opacity.
func shadeSurface!{Key: u64, Options: u64}(input: *const SurfaceVertex!{Key, Options}, push: *const ForwardPush, frame: *const FrameConstants, at: F32x4)->F32x4
{
    var reader = materialReader!{Key, Options}(input, push, frame)
    reader.isFront = Swag.Shader.isFrontFacing()
    let normal = SurfaceKey{Key}.has(SurfaceKey.FlatNormals) ? faceNormal(frame, input.place) : input.normal
    return shadeRead!{Key, Options}(input, normal, ref reader, push, frame, at)
}

// Lifts dark materials and keeps enough shading toward the camera to read the shapes.
private func neutralMaterialColor(color: F32x4, normal, toCamera: F32x3)->F32x4
{
    let facing = Swag.abs(Swag.vecDot(normalize(normal), normalize(toCamera)))
    return withAlpha(mix(color.xyz, splat3(1), 0.18) * mix(0.72_f32, 1.0, facing), color.w)
}

// Returns the light of a surface of normal `normal`, before the exposure, and its opacity, from what reads its material.
func shadeRead!{Key: u64, Options: u64}(input: *const SurfaceVertex!{Key, Options}, normal: F32x3, reader: *MaterialReader, push: *const ForwardPush, frame: *const FrameConstants, at: F32x4)->F32x4
{
    let key       = SurfaceKey{Key}
    let options   = SurfaceOptions{Options}
    let isBlended = options.isBlended()
    let toCamera  = frame.towardCamera(input.place)
    reader.applyParallax(normal, input.tangent, toCamera)
    var baseColor = reader.baseColor!{SurfaceOptions{Options}.has(SurfaceOptions.VirtualTextureFeedback)}(frame.virtualTextureFeedback)
    #static if not HasMaterialShader
    {
        if frame.exposure.y > 0
        {
            var color = reader.hasTerrain() ? withAlpha(reader.terrainSurface(normalize(normal), input.place).color, 1) : baseColor
            #static if SurfaceKey{Key}.has(SurfaceKey.SurfaceLayers)
            {
                color = withAlpha(reader.decaledColor(color.xyz, normal, input.place), color.w)
            }
            return neutralMaterialColor(color, normal, toCamera)
        }
    }

    if frame.showsDirectLight() and (isBlended or key.alphaMode() == .Blend)
    {
        return withAlpha(splat3(0), 0)
    }

    #static if not HasMaterialShader
    {
        if key.has(SurfaceKey.Unlit)
        {
            return baseColor
        }
    }
    if key.alphaMode() == .Blend and baseColor.w <= 0
    {
        return baseColor
    }

    let shape = surfaceFrame(normal, input.tangent, reader.isFront)
    var core  = reader.core(ref shape, baseColor.xyz, input.place, frame, push.drawTable, input.instance)
    #static if HasMaterialShader
    {
        if key.alphaMode() == .Blend and core.shaderOpacity >= 0
        {
            baseColor.w = core.shaderOpacity
        }
        if key.has(SurfaceKey.Unlit)
        {
            return withAlpha(core.baseColor, baseColor.w)
        }
        if frame.exposure.y > 0
        {
            return neutralMaterialColor(withAlpha(core.baseColor, baseColor.w), normal, toCamera)
        }
    }

    let plain = frame.showsDirectLight()
    if plain
    {
        core.baseColor = splat3(0.5)
        core.normal    = shape.normal
        core.metallic  = 0
        core.specular  = 0
    }

    return shadePrepared!{Key, Options, false}(input, ref shape, ref core, baseColor.w, reader, push, frame, at, splat3(0))
}

// Lights a material whose core and surface frame have already been evaluated.
func shadePrepared!{Key: u64, Options: u64, StoredEmission: bool}(input: *const SurfaceVertex!{Key, Options}, shape: *const SurfaceFrame, core: *SurfaceCore, opacity: f32, reader: *MaterialReader, push: *const ForwardPush, frame: *const FrameConstants, at: F32x4, storedEmission: F32x3)->F32x4
{
    let key       = StoredEmission ? SurfaceKey{reader.key.bits & (1_u64 << cast(u64, SurfaceMap.Normal))} : SurfaceKey{Key}
    let options   = SurfaceOptions{Options}
    let isBlended = options.isBlended()
    let toCamera  = frame.towardCamera(input.place)
    let plain     = frame.showsDirectLight()
    let sky     = Sky{ref frame.environment, options.has(SurfaceOptions.PunctualOnly)}
    let draw    = drawRecordAt(push.drawTable, input.instance)
    var surface = LitSurface.seen(key, deref core, shape.normal, input.place, normalize(toCamera), sky)
    #static if SurfaceKey{Key}.has(SurfaceKey.Specular)
    {
        surface.setIris(reader.material.iris, reader.material.dielectric.x, draw)
    }

    if key.isLayered() and not plain
    {
        surface.layers = reader.layers(shape, core, input.tangent.xyz, surface.view)
        let layers = ref surface.layers
        if key.has(SurfaceKey.DiffuseTransmission) and reader.material.subsurfaceRadius.w > 0
        {
            layers.subsurface      = reader.material.subsurfaceRadius.w
            layers.subsurfaceWidth = reader.subsurfaceWidth(shape.normal, input.place)
            let color  = reader.material.subsurfaceColor
            let albedo = clamp(color.w > 0 ? color.xyz : core.baseColor, splat3(0), splat3(1))
            let index  = Swag.max(reader.material.dielectric.x, 1)

            // Light outside the escape cone returns into the medium, where it can be absorbed again.
            layers.subsurfaceColor = albedo / (1 + (index * index - 1) * (1 - albedo))
        }

        reader.finish(layers, core, sky, surface.view, surface.nv)
    }

    let field  = ProbeField{volume: push.probeVolume, data: push.probeData}
    var screen = ScreenLight{needsDiffuse: true}
    #static if SurfaceOptions{Options}.isBlended()
    {
        screen = blendedLightAt!{Key, Options}(frame, ref surface, at)
    }
    else
    {
        surface.hide(screenOcclusion(frame, at))
        screen = screenLightAt(frame, at)
    }

    var through: ThroughLight
    if key.has(SurfaceKey.Transmission) or (key.has(SurfaceKey.DiffuseTransmission) and surface.layers.scatter > 0)
    {
        through = reader.throughLight!{Options}(ref surface, frame, draw, field, at)
    }

    var bakedShadow: BakedShadowVisibility
    var irradiance = reader.bakedIrradiance(frame.previousTransforms.y, draw, core.normal, ref bakedShadow, options.has(SurfaceOptions.Lights))
    if irradiance.w == 0 and frame.previousTransforms.w != 0
    {
        irradiance = bakedVolumeIrradiance(frame.previousTransforms.w, input.place, core.normal)
    }

    var color = splat3(0)
    if not plain
    {
        color = surface.surroundings(screen, through, field, options.has(SurfaceOptions.Probes), isBlended, irradiance, reader.material, frame.previousTransforms.z)
    }

    if surface.iris.x > 0
    {
        color *= surface.irisAmbient()
    }

    let response = surface.response()
    var incidence: Incidence
    if surface.pointIncidence(frame.lightDirection.xyz, frame.lightColor.xyz, ref incidence)
    {
        color += surface.iris.x > 0 ? surface.shadeIris(ref incidence, draw) :
                 key.isLayered() ? surface.shadeLayers(ref incidence, draw) : response.shade(ref incidence)
    }

    if options.has(SurfaceOptions.Lights)
    {
        let lights   = SceneLights{push.lightData, options.has(SurfaceOptions.PointsOnly)}
        let {dx, dy} = reader.placeSteps(input.place)
        #static if SurfaceOptions{Options}.has(SurfaceOptions.SunOnly)
        {
            let header = lights.header()
            if header.clusterCounts.w != 0
            {
                let list     = LightList{records: header.sections.x}
                let depth    = Swag.vecDot(withAlpha(input.place, 1), header.viewDepth)
                let receiver = ShadowSurface{input.place, surface.face, dx, dy, depth}
                let light    = lights.directionalLight(ref list, 0)
                color += surface.directLight!{Options, true}(ref response, lights, ref light, ref receiver, frame, draw, at, ref bakedShadow)
            }
        }
        else
        {
            let list     = lights.listAt(input.place, at.xy)
            let receiver = ShadowSurface{input.place, surface.face, dx, dy, list.depth}

            // A local light keeps nothing of the cascades, the pages nor the contact shadows.
            for i in list.directional
            {
                let light = lights.directionalLight(ref list, i)
                color += surface.directLight!{Options, true}(ref response, lights, ref light, ref receiver, frame, draw, at, ref bakedShadow)
            }

            for i in list.count
            {
                let light = lights.localLight(ref list, i)
                color += surface.directLight!{Options, false}(ref response, lights, ref light, ref receiver, frame, draw, at, ref bakedShadow)
            }
        }
    }

    var emission: F32x3
    #static if StoredEmission
    {
        emission = storedEmission
    }
    else
    {
        discard storedEmission
        emission = reader.emission(core)
    }
    return withAlpha(color + (key.has(SurfaceKey.Clearcoat) ? emission * (1 - surface.layers.coat) : emission), opacity)
}

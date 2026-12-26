#global internal
#global namespace Shading

// The fragment stage that shades the opaque surfaces, over the depth of the passes before it.

private const ShortHistory = 2.0_f32     // Frames of the final gather that can stand alone, from the fewest to the most.
private const LongHistory  = 10.0_f32

// Returns what the passes in the space of the screen found at a pixel.
private func screenLightAt(frame: *const FrameConstants, at: F32x4)->ScreenLight
{
    var result = ScreenLight{needsDiffuse: true}
    let maps   = frame.screenTextures
    let uv     = at.xy / frame.viewport.xy
    if maps.w == 0
    {
        return result
    }

    if maps.y != 0
    {
        result.reflection = sampleTexture(maps.y, maps.w, uv)
    }

    if maps.z != 0
    {
        result.indirect   = sampleTexture(maps.z, maps.w, uv)
        result.hasDiffuse = true
        result.isGathered = frame.contactShadows.w != 0
        if result.isGathered
        {
            // A long history can outlive a turn while its directions still settle: a large deficit has more support while it lasts.
            let state  = fetchTexel(frame.contactShadows.w, cast(S32x2, at.xy))
            let recent = smoothstep(0.05, 0.6, state.w)
            let losing = smoothstep(0.1, 0.55, -state.z)
            let short  = 1 - smoothstep(ShortHistory, LongHistory, state.x)
            result.uncertainty  = Swag.max(0.55 * short, recent * mix(0.24_f32, 0.45, losing))
            result.needsDiffuse = result.uncertainty > 0 or result.indirect.w < 0.998     // A half float rounds a full history below one.
        }
    }

    return result
}

// Returns the occlusion of the screen at a pixel: its bent normal, zero for none, then the visibility.
private func screenOcclusion(frame: *const FrameConstants, at: F32x4)->F32x4
{
    let maps = frame.screenTextures
    if maps.x == 0 or maps.w == 0
    {
        return [0, 0, 0, 1]
    }

    let texel = sampleTexture(maps.x, maps.w, at.xy / frame.viewport.xy)
    return withAlpha(Swag.vecDot(texel.xyz, texel.xyz) > 0.25 ? texel.xyz : splat3(0), texel.w)
}

// Returns the light of the emissive triangles that their pass found at a pixel, when the surface that it traced is the one at `distance`
// from the camera: the pass traces the centers of the pixels, so a covered sample of an edge can see another surface.
private func emittedLight(frame: *const FrameConstants, at: F32x4, distance: f32)->F32x3
{
    let table = frame.emissiveLighting
    if table.x == 0
    {
        return splat3(0)
    }

    let texels      = bufferAt!{F32x4}(table.x)
    let tolerance   = 0.02 * distance
    let grid: U32x2 = [table.y & 0xFFFF, table.y >> 16]
    if Swag.vecAll(grid == cast(U32x2, frame.viewport.xy))
    {
        let pixel = cast(U32x2, at.xy)
        let texel = texels[pixel.y * grid.x + pixel.x]
        return Swag.abs(texel.w - distance) <= tolerance ? texel.xyz : splat3(0)
    }

    // Rebuild from the plane that supports the pixel, without a mix of other depths.
    let point = at.xy * cast(F32x2, grid) / frame.viewport.xy - 0.5
    let base  = Swag.floor(point)
    let phase = point - base
    var sum: F32x4
    for i in 4_u32
    {
        let delta: U32x2 = [i & 1, i >> 1]
        let tap          = cast(U32x2, clamp(cast(S32x2, base) + cast(S32x2, delta), [0, 0], cast(S32x2, grid) - 1))
        let texel        = texels[tap.y * grid.x + tap.x]
        let weights      = mix(1 - phase, phase, 0) + (2 * phase - 1) * cast(F32x2, delta)
        if Swag.abs(texel.w - distance) <= tolerance
        {
            sum += withAlpha(texel.xyz, 1) * (weights.x * weights.y)
        }
    }

    return sum.xyz / Swag.max(sum.w, 1e-6)
}

// Returns the share of the light of the sun that reaches a pixel past what the contact pass traced. It applies to the only directional
// light whose rays were traced.
private func contactVisibility(frame: *const FrameConstants, light: *const LightRecord, at: F32x4, depth: f32)->f32
{
    let traced = frame.contactShadows
    if traced.x == 0 or not light.isDirectional() or light.shadows.y != traced.y
    {
        return 1
    }

    let size      = Swag.Gpu.extent(textureAt(traced.x), 0)
    let pixel     = cast(S32x2, at.xy)
    let tolerance = Swag.max(0.02, depth * 0.02)
    if Swag.vecAll(size == cast(S32x2, frame.viewport.xy))
    {
        let texel = fetchTexel(traced.x, pixel)
        return Swag.abs(decodeGuideDepth(texel.y) - depth) < tolerance ? texel.x : 1
    }

    // Half the size samples the even pixels. The odd ones are halfway between neighbors, whose weights are all equal.
    let first = pixel / 2
    let last  = Swag.min((pixel + 1) / 2, size - 1)
    var visibility, total: f32
    for y in first.y to last.y
    {
        for x in first.x to last.x
        {
            let texel  = fetchTexel(traced.x, [x, y])
            let weight = Swag.max(1 - Swag.abs(decodeGuideDepth(texel.y) - depth) / tolerance, 0)
            visibility += texel.x * weight
            total      += weight
        }
    }

    // No depth of the smaller mask can match at a silhouette.
    return total > 1e-4 ? visibility / total : 1
}

// Returns the traced shadow of the sun at a pixel, or at the one beside it whose surface is the nearest in depth when the pixel holds
// another surface, as the edge of several samples does.
private func tracedVisibility(map: u32, at: F32x4, depth: f32)->f32
{
    let pixel  = cast(S32x2, at.xy)
    var traced = fetchTexel(map, pixel)
    var error  = Swag.abs(decodeGuideDepth(traced.x) - depth)
    if error >= Swag.max(0.02, depth * 0.02)
    {
        let last = Swag.Gpu.extent(textureAt(map), 0) - 1
        for y in -1_s32 to 1
        {
            for x in -1_s32 to 1
            {
                let texel    = fetchTexel(map, clamp(pixel + cast(S32x2, [x, y]), [0, 0], last))
                let distance = Swag.abs(decodeGuideDepth(texel.x) - depth)
                if distance < error
                {
                    traced = texel
                    error  = distance
                }
            }
        }
    }

    return traced.w
}

// Returns the share of a light that reaches a surface seen at the pixel `at`.
private func lightVisibility!{IsPunctual: bool, HasMaps: bool, HasFilters: bool}(frame: *const FrameConstants, lights: SceneLights, light: *const LightRecord, surface: *const ShadowSurface, at: F32x4)->F32x3
{
    var share = 1.0_f32
    if light.isDirectional()
    {
        let traced = frame.contactShadows
        let medium = lights.mediumTransmittance(surface.place, -light.direction)
        if traced.z != 0 and light.shadows.y == traced.y
        {
            return splat3(tracedVisibility(traced.x, at, surface.depth) * medium)
        }

        share = contactVisibility(frame, light, at, surface.depth) * medium
    }

    #static if HasMaps
    {
        return share > 0 ? lights.casterVisibility!{IsPunctual, HasFilters}(light, surface) * share : splat3(0)
    }
    else
    {
        return splat3(share)
    }
}

#[Swag.Shader(.Fragment), Swag.EarlyDepthTest]
func shadeOpaque!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->F32x4
{
    let push    = ref given
    let key     = SurfaceKey{Key}
    let options = SurfaceOptions{Options}
    let frame   = frameAt(push.frame)
    if key.has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    let at        = Swag.Gpu.fragmentPosition()
    let isFront   = Swag.Gpu.isFrontFacing()
    let normal    = key.has(SurfaceKey.FlatNormals) ? faceNormal(frame, input.place) : input.normal
    let reader    = materialReader!{Key, Options}(ref input, push, frame)
    let baseColor = reader.baseColor()
    let toCamera  = frame.towardCamera(input.place)
    var color: F32x3
    if frame.exposure.y > 0
    {
        // Lift the dark materials, and keep enough shading toward the camera to read the shapes.
        let facing = Swag.abs(Swag.vecDot(normalize(normal), normalize(toCamera)))
        color = mix(baseColor.xyz, splat3(1), 0.18) * mix(0.72_f32, 1.0, facing)
    }
    else
    {
        color = baseColor.xyz
        if not key.has(SurfaceKey.Unlit)
        {
            let sky     = Sky{ref frame.environment, options.has(SurfaceOptions.PunctualOnly)}
            let shape   = surfaceFrame(normal, input.tangent, isFront)
            var surface = LitSurface.seen(reader.core(ref shape, baseColor.xyz, input.place), shape.normal, input.place, normalize(toCamera), sky)
            surface.hide(screenOcclusion(frame, at))
            let field = ProbeField{volume: push.probeVolume, data: push.probeData}
            color = surface.surroundings(sky, screenLightAt(frame, at), field, options.has(SurfaceOptions.Probes), key.hasMap(.Normal))

            let response = surface.response()
            var incidence: Incidence
            if surface.pointIncidence(frame.lightDirection.xyz, frame.lightColor.xyz, ref incidence)
            {
                color += response.shade(ref incidence)
            }

            if options.has(SurfaceOptions.Lights)
            {
                const OnlyPoints = SurfaceOptions{Options}.has(SurfaceOptions.PunctualOnly)
                const HasMaps    = not SurfaceOptions{Options}.has(SurfaceOptions.NoShadowMaps)
                const HasFilters = SurfaceOptions{Options}.has(SurfaceOptions.FilteredShadows)
                let lights   = SceneLights{push.lightData, options.has(SurfaceOptions.PointsOnly)}
                let list     = lights.listAt(input.place, at.xy)
                let receiver = ShadowSurface{input.place, surface.face, Swag.Gpu.dFdx(input.place), Swag.Gpu.dFdy(input.place), list.depth}
                for i in list.directional + list.count
                {
                    let light = lights.light(ref list, i)
                    if surface.incidence(lights, ref light, OnlyPoints, ref incidence)
                    {
                        let visibility = lightVisibility!{OnlyPoints, HasMaps, HasFilters}(frame, lights, ref light, ref receiver, at)
                        if Swag.vecAny(visibility > 0)
                        {
                            color += response.shade(ref incidence) * visibility
                        }
                    }
                }
            }

            color += reader.emission()
        }

        let away = input.place - frame.cameraPosition.xyz
        color += emittedLight(frame, at, Swag.sqrt(Swag.vecDot(away, away)))
    }

    // The highlight of a mirror smaller than a pixel can pass the range of the target. Keep infinities out of the bloom and of the
    // history.
    return withAlpha(Swag.min(color * frame.exposure.x, splat3(65504)), 1)
}

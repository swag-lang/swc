#global internal
#global namespace Shading

// The light that the surfaces that a reflected ray hits send back along it.

impl Tracer
{
    // Returns the part of a light that reaches a point from `reach` away, with what the panes and the layers on the way let through.
    private mtd lightThrough(origin, direction: F32x3, reach: f32)->F32x3
    {
        .beginPanes(reach)
        .films.visibility = 1
        let isBlocked = .isBlocked(origin, direction, reach)
        .isThroughPanes = false
        return isBlocked ? splat3(0) : .panesTransmission(reach, direction) * .films.visibility
    }

    // Returns the part of a light that a surface sends back toward `view`, with its shadow.
    mtd shadowedLight(surface: *const TraceSurface, view: F32x3, light: LightSample, visibility: *LampVisibility)->F32x3
    {
        let value = surface.reflected(view, light.direction) * light.radiance * surface.bakedShadows.forLight(light.bakedShadowKey)
        if Swag.vecAll(value == 0)
        {
            return value
        }

        var share = visibility.share
        if not visibility.matches(light.direction, light.distance)
        {
            var aimed  = light
            let origin = traceOffset(surface.position, surface.geometric, light.direction)
            let reach  = aimed.aim(surface.position, origin)
            if (Mode & .Films) != .None
            {
                share = .lightThrough(origin, aimed.direction, reach)
            }
            else
            {
                share = .isBlocked(origin, aimed.direction, reach) ? splat3(0) : splat3(1)
            }

            deref visibility = {light.direction, light.distance, share}
        }

        if (Mode & .Films) == .None
        {
            return share.x == 0 ? splat3(0) : value
        }

        return value * share
    }

    // Returns the light of the punctual lights that a surface sends back toward `view`.
    mtd punctualLight(surface: *const TraceSurface, view: F32x3)->F32x3
    {
        var result: F32x3
        var visibility: LampVisibility
        var lamps = .scene.lampsAt()
        while true
        {
            let index = lamps.next(surface.position)
            if index == TraceNone
            {
                break
            }

            result += .shadowedLight(surface, view, .scene.lamp!{false}(index, surface.position), ref visibility)
        }

        return result
    }
}

impl TraceScene
{
    // Returns the light that a surface sends toward `view` from everything but the lights: its emission, and the light of further
    // bounces from the probes, or from the surroundings beyond them.
    mtd const indirectLight(surface: *const TraceSurface, view: F32x3, probeVolume: u32)->F32x3
    {
        let nv         = clamp(Swag.vecDot(surface.normal, view), 0.0_f32, 1.0_f32)
        let entries    = cast #bit (U32x2, .frame().environment.zw)
        let fab        = sampleTexture(entries.y, entries.x, [nv, surface.roughness]).xy
        let dielectric = ggxReflectance(fab, surface.dielectricF0, surface.specular)
        let metal      = ggxReflectance(fab, surface.baseColor, 1)
        let albedo     = (1 - dielectric) * surface.baseColor * (1 - surface.metallic)
        let mirror     = reflect(-view, surface.normal)
        var light: ProbeLight
        if probeVolume != 0
        {
            // Bias the visibility along the geometric normal, as for a hit on the screen.
            let field = ProbeField{volume: probeVolume, data: bufferAt!{ProbeConstants}(probeVolume)[0].atlases.w}
            light = field.gather({surface.position, surface.geometric, surface.normal, mirror, surface.irradiance.w == 0, true, true})
        }

        var diffuse  = light.irradiance / Pi
        var radiance = (light.specular + light.sky.xyz) / Pi
        if light.coverage < 1
        {
            // A hit that the probes cover in part can already see a hidden sky. Do as the raster, so that a change between the
            // screen and the scene does not light then shadow the same surface.
            let confidence  = smoothstep(0, 0.02, light.coverage)
            let environment = .surroundings(surface.normal)
            let fallback    = mix(environment, Swag.min(environment, diffuse), confidence)
            let visibility  = mix(1.0_f32, clamp(light.sky.w, 0.0_f32, 1.0_f32), confidence)
            diffuse  = mix(fallback, diffuse, light.coverage)
            radiance = mix(.surroundings(mirror) * visibility, radiance, light.coverage)
        }

        if surface.irradiance.w > 0
        {
            diffuse = surface.irradiance.xyz / Pi
        }

        let local = localReflection(.frame().irradiance.z, surface.position, mirror, surface.roughness)
        radiance = mix(radiance, local.xyz, local.w)
        let material = .material(surface.material)
        let texture = cast #bit(u32, material.reflectionU.w)
        if texture != 0 and material.terrainParameters.w != 0
        {
            let maps: U32x2 = [texture, cast #bit(u32, material.reflectionV.w)]
            let mapped = mappedReflection(mirror, surface.roughness, material.terrainParameters.w, maps, material.reflectionU.xyz, material.reflectionV.xyz)
            radiance = mix(radiance, mapped.xyz, mapped.w)
        }

        return surface.emission + albedo * diffuse + mix(dielectric, metal, surface.metallic) * radiance
    }
}

#global public

using Core, Core.Math

impl Renderer
{
    // Settings of the default studio environment: its light is smooth, so a small cube and few
    // samples prefilter it without visible error, at a fraction of the Sample Viewer's cost.
    internal const StudioOptions = EnvironmentOptions{cubeSize: 128, specularSize: 128, specularLowestSize: 4, specularSamples: 128, sheenSize: 64, sheenSamples: 64}

    // Lights following frames with the environment of an equirectangular radiance image.
    //
    // The image is laid out as [[Prism.EnvironmentBaker.bake]] reads it, such as a Radiance `.hdr`
    // or OpenEXR panorama decoded by [[Pixel.Image]], or a cubemap in one image. The renderer keeps the last few environments
    // it baked, recognized by the content of their image and `options`, so that switching back to
    // one bakes nothing. Fails, keeping the current environment, when the image cannot be baked.
    // With `extractSun`, a dominant HDR source above the horizon becomes a shadow-casting
    // directional light. Its energy is removed from the panorama, including the background.
    // Leave it off when the scene already supplies the corresponding light.
    mtd setEnvironment(image: Pixel.Image, options: EnvironmentOptions = {}, extractSun = false) fail
        where ends .environments
    {
        .finishFrames()
        try .useEnvironment(image, options, extractSun: extractSun)
    }

    // Makes the environment of `image` and `options` current, baking it unless it is kept. A frame
    // calls it from its own jobs once the frame before has completed, so it waits for no frame.
    internal mtd useEnvironment(image: Pixel.Image, options: EnvironmentOptions, panorama: bool = true, extractSun = false) fail
        where ends .environments
    {
        // Environments kept besides the one in use; each holds a few megabytes of cubes.
        const Kept = 4_u64

        var key = Hash.xxHash64(image.pixels.toSlice())
        key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref options), #sizeof(EnvironmentOptions)), key)
        let shape: [3] u32 = [cast(u32, image.width), cast(u32, image.height), cast(u32, image.pixelFormat)]
        key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref shape), #sizeof(shape)), key)
        let split = extractSun and image.width >= 2 and image.height >= 1 and (image.pixelFormat == .RGBF32 or image.pixelFormat == .RGBAF32)
        if split
        {
            key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref split), #sizeof(split)), key)
        }

        for cached in .environments where cached.key == key
        {
            .panoramaSelected = panorama
            .environment      = cached.environment
            return
        }

        let baked = Memory.new!{Environment}()
        defer #fail Memory.delete(baked)
        if split
        {
            let bytes  = cast(u64, image.width) * cast(u64, image.height) * 12
            let memory = .baker.reserveBake(bytes)
            if not memory.hasValue()
            {
                .baker.refuseBake(bytes)
                fail Cook.MemoryBudgetError{"the panorama could not reserve CPU cook memory"}
            }

            var residual = Environment.isCubeImage(image) ? try Environment.cubePanorama(image) : image.convertedTo(.RGBF32)
            let sun = splitPanoramaSun(ref residual)
            deref baked = try .baker.bake(residual, options)
            baked.panoramaSun = sun
        }
        else
        {
            deref baked = try .baker.bake(image, options)
        }

        baked.contentKey = key
        if .environments.count > Kept
        {
            .discardEnvironment(.environments[0].environment)
            .environments.removeAt(0)
        }

        .environments.add(CachedEnvironment{key, baked})
        .panoramaSelected = panorama
        .environment      = baked
    }

    // Selects the filtered panorama and the directional light used throughout this frame.
    internal mtd prepareFrameEnvironment(world: *const RenderWorld) fail
        where ends .environments
        where ends any Environment
    {
        let now = Time.monotonicMilliseconds()
        if .baker.pendingBrdf.size and now >= .brdfRetryAt
        {
            catch .baker.restoreBrdfTable() as error
            {
                if not (error is Cook.MemoryBudgetError or error is GpuMemoryBudgetError)
                {
                    fail error
                }

                .brdfRetryAt = Time.monotonicMilliseconds() + LightingRetryMs
                reportViewCook(.baker.activity, .Environment, .Unavailable)
                reportViewCookProblem(.baker.activity, .Environment, "Environment",
                                      "Low memory: rough reflections", DebugDraw.Hud.Lifetime)
            }
        }

        let solar   = .settings.solarSky.enabled
        .frameAtmosphere = {}
        if world.drawAtmosphere and .settings.useSceneAtmosphere and not solar and not .settings.neutralLighting
        {
            .frameAtmosphere = buildFrameAtmosphere(world.lights.records.toSlice())
        }
        var azimuth = .settings.environmentRotation.radians
        if solar
        {
            let requested = .settings.solarSky.hour
            let hour      = Math.isFinite(requested) ? Math.clamp(requested, 6, 18) : 12_f32
            if now >= .solarRetryAt and
               (not .solarEnvironment or hour != .solarHour or
                .settings.solarSky.atmosphere != .solarAtmosphere or .settings.solarSky.sunColor != .solarColor)
            {
                catch .bakeSolarEnvironment(hour) as error
                {
                    if not .reportEnvironmentPressure(error)
                    {
                        fail error
                    }

                    .solarRetryAt = Time.monotonicMilliseconds() + LightingRetryMs
                }
            }

            .frameEnvironment = .solarEnvironment orelse .environment
            if .solarEnvironment
            {
                azimuth = 0
                let lights = world.lights.records.toSlice()
                let slot   = solarLightSlot(lights, .solarSun)
                if slot < lights.count
                {
                    let toward = -lights[slot].direction
                    if toward.x * toward.x + toward.z * toward.z > 1e-6
                    {
                        azimuth = Math.atan2(toward.x, toward.z)
                    }
                }
            }
        }
        else
        {
            if not .environment and now >= .studioRetryAt
            {
                catch .useEnvironment(Environment.studioImage(), StudioOptions, panorama: false) as error
                {
                    if not .reportEnvironmentPressure(error)
                    {
                        fail error
                    }

                    .studioRetryAt = Time.monotonicMilliseconds() + LightingRetryMs
                }
            }

            .frameEnvironment = .environment orelse .solarEnvironment
        }

        if not .frameEnvironment
        {
            if not .fallbackEnvironment
            {
                let neutral = Memory.new!{Environment}()
                defer #fail Memory.delete(neutral)
                deref neutral = try Environment.neutral(.device)
                .fallbackEnvironment = neutral
            }

            .frameEnvironment = .fallbackEnvironment
        }

        let environment = unwrap .frameEnvironment
        let authored = .settings.useSceneEnvironmentIntensity and not solar and not .settings.neutralLighting
        environment.intensity = .settings.environmentIntensity * (authored ? world.environmentIntensity : 1)
        environment.rotation  = Quaternion.fromAxisAngle({0, 1, 0}, azimuth)
    }

    internal mtd const frameSun()->RenderLight
    {
        if not .settings.solarSky.enabled and not .settings.neutralLighting
        {
            if let sky = .frameEnvironment where sky.panoramaSun.live and sky.intensity > 0
            {
                var sun = sky.panoramaSun
                sun.direction = sky.rotation.rotate(sun.direction)
                sun.radiance  *= sky.intensity
                return sun
            }
        }

        if not .settings.solarSky.enabled or not .solarEnvironment or .settings.neutralLighting
        {
            return {}
        }

        var result = .solarSun
        result.direction = (unwrap .frameEnvironment).rotation.rotate(.solarSun.direction)
        return result
    }
}

internal impl Renderer
{
    mtd discardEnvironment(environment: maybe *Environment)
        where ends environment
    {
        if .rayScene.environmentShown == environment
        {
            .rayScene.environmentShown = null
        }

        if let released = environment
        {
            .screenSpace.forgetFogIrradiance(.device, released.irradiance)
        }

        Memory.delete(environment)
    }
}

// Returns the linear radiance, pre-exposed, behind the uncovered samples of the transmission copy.
//
// A background color is a display color: decoded from sRGB, it is the radiance the output pass
// would show as that color, up to the tone curve, which is close to the identity in that range.
// An environment background covers every sample, so its color is never read.
internal func backgroundRadiance(background: Vector4, environment: bool)->Vector4
{
    if environment
    {
        return {}
    }

    return vector4Of(Shading.withAlpha(Shading.decodeSrgb(vectorOf(background).xyz), 1))
}

private impl Renderer
{
    const LightingRetryMs = 500_u64

    mtd reportEnvironmentPressure(error: any)->bool
    {
        // Asset captures can be written to disk and need their requested lighting.
        if not .lightingFallbacks
        {
            return false
        }

        if error is GpuMemoryBudgetError
        {
            reportViewCookProblem(.baker.activity, .Environment, "Environment",
                                  "Lighting waits for VRAM", DebugDraw.Hud.Lifetime)
            return true
        }

        return error is Cook.MemoryBudgetError
    }

    mtd bakeSolarEnvironment(hour: f32) fail
        where ends any Environment
    {
        let sky   = SolarSky.create(hour, .settings.solarSky.atmosphere, .settings.solarSky.sunColor)
        let image = sky.image()
        let baked = Memory.new!{Environment}()
        defer #fail Memory.delete(baked)
        deref baked      = try .baker.bakeImage(image, SolarOptions, false)
        baked.contentKey = Hash.xxHash64(image.pixels.toSlice())

        .discardEnvironment(.solarEnvironment)
        .solarEnvironment = baked
        .solarHour        = hour
        .solarAtmosphere  = .settings.solarSky.atmosphere
        .solarColor       = .settings.solarSky.sunColor
        .solarSun         = sky.sun
    }

    const SolarOptions = EnvironmentOptions{cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 32,
                                            irradianceSize: 16, sheenSize: 16, sheenSamples: 16}
}


// The same terrestrial Perez model as the cooked daylight panorama. Only the visible sky
// responds here, so moving a light never uploads or recooks image-based lighting.
private func buildFrameAtmosphere(lights: [..] const RenderLight)->Shading.AtmosphereConstants
{
    var result: #returntype
    for ref light in lights where light.live and light.atmosphereSlot >= 1 and light.atmosphereSlot <= 2
    {
        let slot = light.atmosphereSlot - 1
        if result.toward[slot][3] != 0
        {
            continue
        }

        let toLight = -light.direction
        let up = Math.max(toLight.y, 0)
        let toward = Vector3{toLight.x, up, toLight.z}.normalized()
        let sky = SolarSky.createToward(toward, .Terrestrial, Vector3.One)
        let twilight = Math.smoothstep(-0.15, 0, toLight.y)
        let radiance = light.radiance.isFinite() ? light.radiance * (twilight * 0.1) : Vector3.Zero
        result.toward[slot] = [toward.x, toward.y, toward.z, 1]
        result.radiance[slot] = [radiance.x, radiance.y, radiance.z, 0]
        result.zenith[slot] = [sky.zenith.x, sky.zenith.y, sky.zenith.z, 0]
    }

    let turbidity = SolarSky.turbidity(.Terrestrial)
    let x = SolarSky.xCoefficients(turbidity)
    let y = SolarSky.yCoefficients(turbidity)
    let luminance = SolarSky.luminanceCoefficients(turbidity)
    for index in 5
    {
        result.distribution[index] = [x[index], y[index], luminance[index], 0]
    }
    result.enabled = 1

    return result
}

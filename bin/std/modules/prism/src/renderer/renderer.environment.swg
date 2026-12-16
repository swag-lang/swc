#global public

using Core, Core.Math, Assets

impl Renderer
{
    // Settings of the default studio environment: its light is smooth, so a small cube and few
    // samples prefilter it without visible error, at a fraction of the Sample Viewer's cost.
    internal const StudioOptions = EnvironmentOptions{cubeSize: 128, specularSize: 128, specularLowestSize: 4, specularSamples: 128, sheenSize: 64, sheenSamples: 64}

    // Lights following frames with the environment of an equirectangular radiance image.
    //
    // The image is laid out as [[Prism.EnvironmentBaker.bake]] reads it, such as a Radiance `.hdr`
    // or OpenEXR panorama decoded by [[Pixel.Image]]. The renderer keeps the last few environments
    // it baked, recognized by the content of their image and `options`, so that switching back to
    // one bakes nothing. Fails, keeping the current environment, when the image cannot be baked.
    mtd setEnvironment(image: Pixel.Image, options: EnvironmentOptions = {}) fail
    {
        .finishFrames()
        try .useEnvironment(image, options)
    }

    // Makes the environment of `image` and `options` current, baking it unless it is kept. A frame
    // calls it from its own jobs once the frame before has completed, so it waits for no frame.
    internal mtd useEnvironment(image: Pixel.Image, options: EnvironmentOptions) fail
    {
        // Environments kept besides the one in use; each holds a few megabytes of cubes.
        const Kept = 4_u64

        var key = Hash.xxHash64(image.pixels.toSlice())
        key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref options), #sizeof(EnvironmentOptions)), key)
        key ^= (cast(u64, image.width) << 32) | cast(u64, image.height)
        for cached in .environments where cached.key == key
        {
            .environment = cached.environment
            return
        }

        let baked = Memory.new!{Environment}()
        defer #fail Memory.delete(baked)
        deref baked = try .baker.bake(image, options)
        if .environments.count > Kept
        {
            .discardEnvironment(.environments[0].environment)
            .environments.removeAt(0)
        }

        .environments.add(CachedEnvironment{key, baked})
        .environment = baked
    }

    // Selects the filtered panorama and the directional light used throughout this frame.
    internal mtd prepareFrameEnvironment(world: *const RenderWorld) fail
    {
        let solar   = .settings.solarSky.enabled and not .settings.neutralLighting
        var azimuth = .settings.environmentRotation.radians
        if solar
        {
            let requested = .settings.solarSky.hour
            let hour      = Math.isFinite(requested) ? Math.clamp(requested, 6, 18) : 12_f32
            if not .solarEnvironment or
               hour != .solarHour or
               .settings.solarSky.atmosphere != .solarAtmosphere or
               .settings.solarSky.sunColor != .solarColor
            {
                let sky   = SolarSky.create(hour, .settings.solarSky.atmosphere, .settings.solarSky.sunColor)
                let image = sky.image()
                let baked = Memory.new!{Environment}()
                defer #fail Memory.delete(baked)
                deref baked = try .baker.bakeImage(image, SolarOptions, false)

                .discardEnvironment(.solarEnvironment)
                .solarEnvironment = baked
                .solarHour        = hour
                .solarAtmosphere  = .settings.solarSky.atmosphere
                .solarColor       = .settings.solarSky.sunColor
                .solarSun         = sky.sun
            }

            .frameEnvironment = .solarEnvironment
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
        else
        {
            if not .environment
            {
                try .useEnvironment(Environment.studioImage(), StudioOptions)
            }

            .frameEnvironment = .environment
        }

        let environment = unwrap .frameEnvironment
        environment.intensity = .settings.environmentIntensity
        environment.rotation  = Quaternion.fromAxisAngle({0, 1, 0}, azimuth)
        if solar
        {
            let toward = environment.rotation.rotate(-.solarSun.direction)
            environment.sun = {toward.x, toward.y, toward.z, .solarSun.extentY}
        }
    }

    internal mtd const frameSun()->RenderLight
    {
        if not .settings.solarSky.enabled or .settings.neutralLighting
        {
            return {}
        }

        let toward = (unwrap .frameEnvironment).sun
        var result = .solarSun
        result.direction = {-toward.x, -toward.y, -toward.z}
        return result
    }
}

internal impl Renderer
{
    mtd discardEnvironment(environment: maybe *Environment)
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
    func decode(value: f32)->f32 => value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
    if environment
    {
        return {}
    }

    return {decode(background.x), decode(background.y), decode(background.z), 1}
}

private impl Renderer
{
    const SolarOptions = EnvironmentOptions{cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 32,
                                            irradianceSize: 16, sheenSize: 16, sheenSamples: 16}
}

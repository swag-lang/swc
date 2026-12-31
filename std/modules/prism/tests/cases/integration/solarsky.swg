#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Looks toward the midday sun. The direct source lights surfaces; the environment contains only
// atmospheric dome illumination, without a visible solar disk.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = true
    renderer.settings.background       = .Environment
    renderer.settings.exposure         = {0.15}

    var world: RenderWorld
    let target = expect gpu.createTarget({width: 65, height: 65})
    defer gpu.destroyTarget(target)
    let camera     = OrbitCamera{yaw: 180_deg, pitch: -70_deg}
    let background = Vector4{0, 0, 0, 1}
    expect renderer.render(ref world, camera, target, background)
    let noon   = expect Prism.readTarget(gpu, target)
    let center = noon.pixelColor(32, 32)
    let sky    = noon.pixelColor(12, 32)
    Swag.require(center.r < 240 or center.g < 240 or center.b < 240)
    Swag.require(sky.b > sky.r)
    Swag.require(renderer.lightGrid.lightCount() == 1 and world.lightCount() == 0)

    renderer.settings.solarSky.hour = 17.5
    expect renderer.render(ref world, camera, target, background)
    let evening = expect Prism.readTarget(gpu, target)
    Swag.require(evening.pixelColor(12, 32).argb != sky.argb)
}

// Isolate the existing procedural beam from the diffuse dome. A hazy sky dims
// the blue channel more than red, especially along a longer morning path.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    var settings = cpuRenderSettings()
    settings.solarSky.enabled    = true
    settings.toneMapper          = .Clamp
    settings.environmentIntensity = 0
    settings.exposure             = {0.35}
    let camera = OrbitCamera{distance: 3, pitch: Angle.fromDegrees(52), sceneRadius: 6}
    var ground = primitiveOf(0)
    addQuad(ref ground, {-3, 0, 3}, {6, 0, 0}, {0, 0, -6})
    var parts: Array!{Primitive}
    parts.add(#move ground)
    var scene: Scene
    scene.materials.add(lambertian({0.45, 0.45, 0.45}))
    placeMesh(ref scene, #move parts)

    var redRatios: [2] f32
    for hour, index in [8_f32, 12_f32]
    {
        settings.solarSky.hour = hour
        var colors: [3] Vector3
        for atmosphere, profile in [SolarAtmosphere.Clear, .Terrestrial, .Hazy]
        {
            settings.solarSky.atmosphere = atmosphere
            let image = expect renderImage(gpu, ref renderer, ref scene, camera, settings, size: 65, frames: 1)
            let color = image.pixelColor(32, 32)
            colors[profile] = {srgbValue(color.r), srgbValue(color.g), srgbValue(color.b)}
        }

        let haze = colors[2] / colors[1]
        Swag.require(colors[1].z > 0.02 and colors[0].x < 0.95)
        Swag.check(colors[0].x > colors[1].x and haze.x < 0.84 and haze.z + 0.055 < haze.x,
                   Format.toString("at hour %, haze transmits % of the terrestrial sunlight", hour, haze))
        redRatios[index] = haze.x
    }

    Swag.check(redRatios[0] + 0.10 < redRatios[1], "haze must dim a longer sunlight path more")
    Swag.require(device.stats().stateMismatches == 0)
}

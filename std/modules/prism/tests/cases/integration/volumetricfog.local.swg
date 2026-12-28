#global private

using Core, Core.Math

// Use a fresh view each time so that the fog samples the same positions inside its cells.
func fogFrame(gpu: IDevice, scene: *const Scene, localLights: u32)->Pixel.Image fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                            brdfTableSize: 8, brdfTableSamples: 4})
    var settings = lightingSettings()
    settings.headlight                         = 0
    settings.shadows.enabled                   = false
    settings.screenSpace.enabled               = true
    settings.screenSpace.occlusion.enabled     = false
    settings.screenSpace.diffuse.enabled       = false
    settings.screenSpace.reflections.enabled   = false
    settings.screenSpace.antiAliasing.enabled  = false
    settings.volumetricFog = {enabled: true, density: 0.15, heightFalloff: 0, ambient: 0,
                              noiseStrength: 0, maxDistance: 12, horizon: 0, slices: 16,
                              tileSize: 8, temporalBlend: 1, localLights: localLights}
    return try renderImage(gpu, ref renderer, scene, lightingCamera(), settings, size: 33, frames: 1)
}

// A lamp that only lights surfaces must leave the cell's one scattered-light slot free.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let place   = Matrix4x4.createTranslation({1.2, 1.4, 0.6})
    let surface = Light{kind: .Point, intensity: 1, range: 8, scatteringScale: 0}
    let medium  = Light{kind: .Point, intensity: 15, range: 8}
    var scene = lightingScene([surface, medium], [place, place])
    let dark = expect fogFrame(gpu, ref scene, 0)
    let surfaceFirst = expect fogFrame(gpu, ref scene, 1)
    Swag.require(differ(ref dark, ref surfaceFirst), "a surface-only light consumes the fog light budget")

    scene.lights[0] = medium
    scene.lights[1] = surface
    let mediumFirst = expect fogFrame(gpu, ref scene, 1)
    Swag.require(mediumFirst.pixels.toSlice() == surfaceFirst.pixels.toSlice())
}

// Fog uses every admitted directional light in the same order even when dimmer ones come first.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let sources: [4] Light = [{kind: .Directional, intensity: 4, color: {1, 0.4, 0.4}},
                             {kind: .Directional, intensity: 3, color: {0.4, 1, 0.4}},
                             {kind: .Directional, intensity: 2, color: {0.4, 0.4, 1}},
                             {kind: .Directional, intensity: 1.5, color: {1, 1, 0.5}}]
    let bearings = [lightAt({1, 3, 0}, {}), lightAt({0, 3, 1}, {}),
                    lightAt({-1, 3, 0}, {}), lightAt({0, 3, -1}, {})]
    var four = lightingScene(sources, bearings)
    let expected = expect fogFrame(gpu, ref four, 0)

    var lights: [16] Light
    var places: [16] Matrix4x4
    for i in 12
    {
        lights[i] = {kind: .Directional, intensity: 0.25, scatteringScale: 20}
        places[i] = bearings[i % 4]
    }

    for i in 4
    {
        lights[12 + i] = sources[3 - i]
        places[12 + i] = bearings[3 - i]
    }

    var crowded = lightingScene(lights, places)
    let actual = expect fogFrame(gpu, ref crowded, 0)
    Swag.require(actual.pixels.toSlice() == expected.pixels.toSlice(),
                 "fog changes with the order or scattering of directionals outside the budget")

    four.lights[3].scatteringScale = 0
    let muted = expect fogFrame(gpu, ref four, 0)
    Swag.require(differ(ref expected, ref muted), "the fourth admitted directional does not reach fog")
}

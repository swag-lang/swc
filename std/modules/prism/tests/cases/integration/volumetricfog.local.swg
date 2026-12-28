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

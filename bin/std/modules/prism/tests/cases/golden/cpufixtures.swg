#global private

using Core, Core.Math

// Renders the fixture `name` on `renderer` with `settings`, from its authored camera.
func renderFixture(gpu: IDevice, renderer: *Renderer, name: string, settings: RenderSettings, frames: u32 = 2)->Pixel.Image fail
{
    var scene = try Scene.load(testFixturePath(Format.toString("%.glb", name)))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    return try renderImage(gpu, renderer, ref scene, camera, settings, 96, frames, check: frames == 2)
}

// The duos: a sun shines through two colored filters, a uniform ambient light lets the hall show.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect createLightingRenderer(gpu)
    expect renderer.setEnvironment(uniformEnvironment(0.25), {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16, irradianceSize: 8, sheenSize: 8, sheenSamples: 8})

    var settings = lightingSettings()
    settings.environmentIntensity = 1
    var amber = expect renderFixture(gpu, ref renderer, "duo-amber", settings)
    var blue  = expect renderFixture(gpu, ref renderer, "duo-blue", settings)
    var split = expect renderFixture(gpu, ref renderer, "duo-split", settings)
    Swag.require(differ(ref amber, ref blue) and differ(ref amber, ref split) and differ(ref blue, ref split), "the filters do not change the light")
    Pixel.Testing.assertImageGolden(ref amber, "cpu/lights/fixture-duo-amber")
    Pixel.Testing.assertImageGolden(ref blue, "cpu/lights/fixture-duo-blue")
    Pixel.Testing.assertImageGolden(ref split, "cpu/lights/fixture-duo-split")

    settings.shadows.enabled = false
    var open = expect renderFixture(gpu, ref renderer, "duo-split", settings)
    Swag.require(differ(ref open, ref split), "the sun shadow is inert")
}

// The canopies: the same two filters in two orders, and one alone, under the solar sky.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect createLightingRenderer(gpu)

    var settings = lightingSettings()
    settings.solarSky.enabled     = true
    settings.environmentIntensity = 1
    settings.exposure             = {0.3}
    var amber  = expect renderFixture(gpu, ref renderer, "canopy-amberfirst", settings)
    var cyan   = expect renderFixture(gpu, ref renderer, "canopy-cyanfirst", settings)
    var single = expect renderFixture(gpu, ref renderer, "canopy-single", settings)
    Swag.require(differ(ref amber, ref cyan) and differ(ref amber, ref single), "the filter order does not change the light")
    Pixel.Testing.assertImageGolden(ref amber, windowsGoldenName("cpu/lights/fixture-canopy-amberfirst"))
    Pixel.Testing.assertImageGolden(ref cyan, windowsGoldenName("cpu/lights/fixture-canopy-cyanfirst"))
    Pixel.Testing.assertImageGolden(ref single, windowsGoldenName("cpu/lights/fixture-canopy-single"))
}

#global private

using Core, Core.Math

// Renders the fixture `name` on `renderer` with `settings`, from its authored camera.
func renderFixture(gpu: IDevice, renderer: *Renderer, name: string, settings: RenderSettings, frames: u32)->Pixel.Image fail
{
    var scene = try Scene.load(testFixturePath(Format.toString("%.glb", name)))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    return try renderImage(gpu, renderer, ref scene, camera, settings, 96, frames, check: false)
}

// Renders a fixture twice, each time on a renderer of its own, and requires the same bytes: the
// probes converge over four frames, and the next scene on a renderer would start from their state.
func renderConverged(gpu: IDevice, name: string, settings: RenderSettings)->Pixel.Image fail
{
    var first  = try createLightingRenderer(gpu)
    var second = try createLightingRenderer(gpu)
    let image  = try renderFixture(gpu, ref first, name, settings, 4)
    let again  = try renderFixture(gpu, ref second, name, settings, 4)
    Swag.require(not differ(ref image, ref again), "the converged image is not the same twice")
    return image
}

// The emissive halls and shades are lit by their panels through the probes of global illumination,
// converged over four frames; a sealed shade stays dark.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var settings = lightingSettings()
    settings.globalIllumination.enabled      = true
    settings.globalIllumination.raysPerProbe = 16
    settings.globalIllumination.rayBudget    = 8192
    var warm = expect renderConverged(gpu, "shade-warm", settings)
    var cool = expect renderConverged(gpu, "shade-cool", settings)
    Swag.require(differ(ref warm, ref cool), "the shade color does not change the light")
    Pixel.Testing.assertImageGolden(ref warm, windowsGoldenName("cpu/lights/probes-shade-warm"))
    Pixel.Testing.assertImageGolden(ref cool, windowsGoldenName("cpu/lights/probes-shade-cool"))

    var sealed = expect createLightingRenderer(gpu)
    var black  = expect renderFixture(gpu, ref sealed, "shade-black", settings, 4)
    Swag.require(meanRed(ref black) * 4 < meanRed(ref warm), "a sealed shade lights the hall")

    settings.exposure = {4}
    var hall = expect renderConverged(gpu, "hall-pin", settings)
    Pixel.Testing.assertImageGolden(ref hall, windowsGoldenName("cpu/lights/probes-hall-pin"))
    settings.globalIllumination.enabled = false
    var renderer = expect createLightingRenderer(gpu)
    var direct   = expect renderFixture(gpu, ref renderer, "hall-pin", settings, 2)
    Swag.require(differ(ref direct, ref hall), "global illumination is inert")
}

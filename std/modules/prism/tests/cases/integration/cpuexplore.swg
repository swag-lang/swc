#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// Renders the cube with one setting turned on, and prints the outcome: development only.
func variant(name: string, mutate: func(*Prism.RenderSettings))
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var scene        = expect Prism.Scene.load(testFixturePath("transparency-mask.glb"))
    var settings     = cpuRenderSettings()
    mutate(ref settings)
    var frames: Array!{Pixel.Image}
    var error:  Swag.Error
    var clock:  Time.Stopwatch
    clock.start()
    discard catch renderScene(gpu, ref scene, 64, ref frames, ref settings, 2) into error
    if error.value() != null
    {
        Console.println(Format.toString("VARIANT % FAILED: %", name, error))
    }
    else
    {
        Console.println(Format.toString("VARIANT % ok % ms hash %", name, clock.elapsedMicroseconds() / 1000, Hash.hashBytes32(frames.back().pixels.toSlice())))
    }
}

#[Swag.TestTag("integration.renderer.cpu")]
#test
{
    variant("base", func(_: *Prism.RenderSettings) {})
    variant("msaa4", func(s: *Prism.RenderSettings) { s.samples = 4 })
    variant("shadows", func(s: *Prism.RenderSettings) { s.shadows.enabled = true })
    variant("sky", func(s: *Prism.RenderSettings) { s.solarSky.enabled = true })
    variant("bloom", func(s: *Prism.RenderSettings) { s.bloom.intensity = 0.1 })
    variant("autoExposure", func(s: *Prism.RenderSettings) { s.autoExposure.enabled = true })
    variant("screenSpace", func(s: *Prism.RenderSettings) { s.screenSpace.enabled = true })
    variant("gi", func(s: *Prism.RenderSettings) { s.globalIllumination.enabled = true })
    variant("fog", func(s: *Prism.RenderSettings) { s.volumetricFog.enabled = true })
    variant("contact", func(s: *Prism.RenderSettings) { s.contactShadows.enabled = true })
    variant("tonemap", func(s: *Prism.RenderSettings) { s.toneMapper = .PbrNeutral })
}

// Renders a lit fixture with the screen-space effects and shadows on, and records the image in the
// scratch goldens for a comparison with the Vulkan oracle.
func lit(name: string)
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var scene        = expect Prism.Scene.load(testFixturePath(Format.toString("%.glb", name)))
    var settings     = cpuRenderSettings()
    settings.shadows.enabled            = true
    settings.screenSpace.enabled        = true
    settings.globalIllumination.enabled = true
    settings.headlight                  = 1
    var frames: Array!{Pixel.Image}
    var error:  Swag.Error
    discard catch renderScene(gpu, ref scene, 96, ref frames, ref settings, 3) into error
    if error.value() != null
    {
        Console.println(Format.toString("LIT % FAILED: %", name, error))
        return
    }

    Console.println(Format.toString("LIT % hash %", name, Hash.hashBytes32(frames[2].pixels.toSlice())))
    Pixel.Testing.assertImageGolden(ref frames[2], Format.toString("scratch/cpu.%", name), {maxChannelDelta: 255, maxDifferentPixels: 100000})
}

#[Swag.TestTag("integration.renderer.cpu")]
#test
{
    for name in ["transparency-lighting", "transparency-mask", "forge-mirror", "salon-cove", "dye-ocean"]
    {
        lit(name)
    }
}

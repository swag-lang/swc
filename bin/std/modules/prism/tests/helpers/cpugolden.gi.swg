#global internal

using Core, Core.Math

// Helpers of the goldens of global illumination, reflections and screen-space effects on the CPU
// device. Their scenes are small rooms lit by the sky above them, so they share one low sky.

// Returns a 16 by 8 equirectangular sky, bluish above and warm toward the ground.
func giSky()->Pixel.Image
{
    var sky    = Pixel.Image.create(16, 8, .RGBF32)
    let texels = cast([*] f32, sky.pixels.storage())
    for y in 8
    {
        let t = cast(f32, y) / 7
        for x in 16
        {
            let base = (y * 16 + x) * 3
            texels[base]     = 0.35 + 0.45 * t
            texels[base + 1] = 0.55 + 0.15 * t
            texels[base + 2] = 0.9 - 0.45 * t
        }
    }

    return sky
}

const GiSkyOptions = Prism.EnvironmentOptions{cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16, irradianceSize: 8, sheenSize: 8, sheenSamples: 8}

// Returns the settings of these goldens: one sample, the clamp tone mapper, the sky and no headlight,
// and every lighting effect off but the ones the caller turns on.
func giSettings()->Prism.RenderSettings
{
    var result = cpuRenderSettings()
    result.exposure.scale = 1
    return result
}

// Renders the fixture `name` at `size` by `size` pixels under `settings` for `frameCount` frames,
// the screen-space and probe effects accumulating over them, and returns the last one.
func renderGi(gpu: Prism.IDevice, name: string, size: u32, settings: Prism.RenderSettings, frameCount: u32)->Pixel.Image fail
{
    var scene    = try Prism.Scene.load(testFixturePath(name))
    var renderer = try Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
    renderer.settings = settings
    try renderer.setEnvironment(giSky(), GiSkyOptions)
    try renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    discard camera.fitScene(ref scene)

    let target = try gpu.createTarget({width: size, height: size})
    defer gpu.destroyTarget(target)
    for frameCount
    {
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    return try gpu.readTarget(target)
}

// Returns the mean of the three channels of `image`, from 0 to 255.
func meanLevel(image: *const Pixel.Image)->f32
{
    var sum = 0_f64
    for y in image.height
    {
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            sum += cast(f64, color.r) + cast(f64, color.g) + cast(f64, color.b)
        }
    }

    return cast(f32, sum / (3.0 * image.width * image.height))
}

// A scene of these goldens, and how it is lit.
struct GiCase
{
    fixture:     string
    golden:      string
    frames:      u32  = 6
    exposure:    f32  = 1
    environment: f32  = 1     // Scale of the sky: zero leaves the emissive surfaces the only lights.
    reflections: bool = true
    hostImage:   bool     // Windows rounds a few pixels its own way and keeps its own reference.
}

// Returns the settings of `item` with global illumination and screen-space lighting on, or both off.
func giCaseSettings(item: GiCase, lit: bool)->Prism.RenderSettings
{
    var result = giSettings()
    result.exposure.scale                  = item.exposure
    result.environmentIntensity            = item.environment
    result.screenSpace.enabled             = lit
    result.screenSpace.diffuse.enabled     = lit
    result.screenSpace.reflections.enabled = item.reflections
    result.globalIllumination.enabled      = lit
    result.globalIllumination.raysPerProbe = 64
    result.globalIllumination.rayBudget    = 16384
    return result
}

// Renders `item` lit by probes and the screen, requires that it is not the image without them,
// and compares it with its golden. Returns the hash of the lit image, for the scenes that differ
// from one another only by a material.
func checkGiCase(gpu: Prism.IDevice, item: GiCase, size: u32 = 96)->u32
{
    let name  = Format.toString("%.glb", item.fixture)
    var plain = expect renderGi(gpu, name, size, giCaseSettings(item, false), 2)
    var lit   = expect renderGi(gpu, name, size, giCaseSettings(item, true), item.frames)
    let hash  = Hash.hashBytes32(lit.pixels.toSlice())
    Swag.check(Hash.hashBytes32(plain.pixels.toSlice()) != hash, "the lighting effects change nothing")
    let golden = Format.toString("cpu/gi/%", item.golden)
    Pixel.Testing.assertImageGolden(ref lit, item.hostImage ? windowsGoldenName(golden) : golden)
    return hash
}

// Returns the hash of `image`.
func hashOf(image: *const Pixel.Image)->u32 => Hash.hashBytes32(image.pixels.toSlice())

// Returns the lowest level of any channel of `image`.
func lowestLevel(image: *const Pixel.Image)->u8
{
    var result = 255_u8
    for y in image.height
    {
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            result = Math.min(result, Math.min(color.r, Math.min(color.g, color.b)))
        }
    }

    return result
}

// Returns the settings of the screen-space goldens: the sky lights the scene, the screen-space
// techniques run alone, and `view` is what the frame shows.
func screenSpaceSettings(view: Prism.ScreenSpaceDebugView = .None)->Prism.RenderSettings
{
    var result = giSettings()
    result.screenSpace.enabled         = true
    result.screenSpace.diffuse.enabled = true
    result.screenSpace.debugView       = view
    return result
}

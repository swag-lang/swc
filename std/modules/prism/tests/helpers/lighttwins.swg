#global internal

using Core, Core.Math

// The same renderer in each language. The scenes share them: each one filters the environment when it starts.
struct LightTwins
{
    devices:   [2] *CpuDevice
    renderers: [2] *Renderer
}

// Opens a device whose shaders are in `language`.
func openTwin(language: ShaderLanguage)->*CpuDevice
{
    return expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, shaderLanguage: language})
}

impl LightTwins
{
    // Renders `scene` in both languages, and compares the images, which differ by one level at most but for `strays` pixels: the
    // passes of the screen follow rays that go either way at the edge of two texels. No pixel differs by more than `peak`.
    mtd compare(scene: *const Prism.Scene, settings: RenderSettings, strays: u32 = 0, peak: s32 = 255, loc = #callerlocation)
    {
        var images: [2] Pixel.Image
        for i in 2
        {
            images[i] = expect renderImage(.devices[i], .renderers[i], scene, lightingCamera(), settings, 96, 1, check: false)
        }

        var lit, others: u32
        var most:        s32
        for y in images[0].height
        {
            for x in images[0].width
            {
                let a     = images[0].pixelColor(x, y)
                let b     = images[1].pixelColor(x, y)
                let error = Swag.max(Swag.max(Swag.abs(cast(s32, a.r) - b.r), Swag.abs(cast(s32, a.g) - b.g)), Swag.abs(cast(s32, a.b) - b.b))
                lit    += a.r > 8 or a.g > 8 or a.b > 8 ? 1 : 0
                others += error > 1 ? 1 : 0
                most   = Swag.max(most, error)
            }
        }

        Swag.require(lit > images[0].width * images[0].height / 4, "the scene shows", loc)
        Swag.require(others <= strays and most <= peak, Format.toString("% pixels differ by more than one level, by % at most", others, most), loc)
    }
}

// Returns settings without shadows.
func openSettings()->RenderSettings
{
    var result = lightingSettings()
    result.shadows.enabled = false
    return result
}

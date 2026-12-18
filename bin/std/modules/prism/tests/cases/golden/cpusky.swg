#global private

using Core, Core.Math

// Returns a sky of 64 by 32 texels (Pixel.Image stores the bottom row first): blue above, warm at the horizon, dark below, with a bright
// sun spot at the left of the front.
func skyImage()->Pixel.Image
{
    var result = Pixel.Image.create(64, 32, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for row in 32
    {
        let up = 1 - (cast(f32, row) + 0.5) / 16
        for column in 64
        {
            var color = up > 0 ? Vector3{0.9 - 0.6 * up, 0.8 - 0.3 * up, 0.7 + 0.3 * up} : Vector3{0.05, 0.05, 0.06}
            if column > 13 and column < 19 and row > 7 and row < 13
            {
                color = {5, 4.5, 3.5}
            }

            let base = ((31 - row) * 64 + column) * 3
            texels[base]     = color.x
            texels[base + 1] = color.y
            texels[base + 2] = color.z
        }
    }

    return result
}

// The solar sky at noon and in the evening, and a baked environment, turned about Y, light the
// scene with no light of its own: each image differs from the unlit scene and from the others.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu:     IDevice       = device
    var renderer               = expect createLightingRenderer(gpu)
    let camera                 = lightingCamera()
    let none:    [1] Light     = [Light{kind: .Point, intensity: 0}]
    let noPlace: [1] Matrix4x4 = [Matrix4x4.createTranslation({0, 2, 0})]
    let scene                  = lightingScene(none, noPlace)
    let base                   = lightingSettings()
    var black                  = expect renderImage(gpu, ref renderer, ref scene, camera, base)

    var noon = base
    noon.solarSky.enabled     = true
    noon.environmentIntensity = 1
    noon.exposure             = Exposure{0.3}
    var noonImage = expect renderImage(gpu, ref renderer, ref scene, camera, noon)
    Swag.require(differ(ref noonImage, ref black), "the solar sky is inert")
    Pixel.Testing.assertImageGolden(ref noonImage, windowsGoldenName("cpu/lights/sky-noon"))

    var evening = noon
    evening.solarSky.hour       = 17
    evening.solarSky.atmosphere = .Hazy
    var lateImage = expect renderImage(gpu, ref renderer, ref scene, camera, evening)
    Swag.require(differ(ref lateImage, ref noonImage), "the solar hour is inert")
    Pixel.Testing.assertImageGolden(ref lateImage, "cpu/lights/sky-late")

    expect renderer.setEnvironment(skyImage(), {cubeSize: 32, specularSize: 32, specularSamples: 32, irradianceSize: 16, sheenSize: 32, sheenSamples: 16})
    var ibl = base
    ibl.environmentIntensity = 1
    ibl.background = .Environment
    var iblImage = expect renderImage(gpu, ref renderer, ref scene, camera, ibl)
    Swag.require(differ(ref iblImage, ref black), "the environment is inert")
    Pixel.Testing.assertImageGolden(ref iblImage, "cpu/lights/environment")

    var turned = ibl
    turned.environmentRotation = Angle.fromDegrees(120)
    var turnedImage = expect renderImage(gpu, ref renderer, ref scene, camera, turned)
    Swag.require(differ(ref turnedImage, ref iblImage), "the environment rotation is inert")
    Pixel.Testing.assertImageGolden(ref turnedImage, "cpu/lights/environment-turned")
}

// Bloom spreads a very bright lamp, and the auto exposure meters a dim scene up.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu:       IDevice       = device
    var renderer                 = expect createLightingRenderer(gpu)
    let camera                   = lightingCamera()
    let lamp:      [1] Light     = [Light{kind: .Point, intensity: 40, radius: 0.1}]
    let lampPlace: [1] Matrix4x4 = [Matrix4x4.createTranslation({-0.8, 1.4, 0.9})]
    let scene                    = lightingScene(lamp, lampPlace)
    var base                     = lightingSettings()
    base.toneMapper = .Aces
    var plain = expect renderImage(gpu, ref renderer, ref scene, camera, base)

    var glow = base
    glow.bloom.intensity = 0.5
    glow.bloom.levels    = 4
    var glowImage = expect renderImage(gpu, ref renderer, ref scene, camera, glow)
    Swag.require(differ(ref glowImage, ref plain), "bloom is inert")
    Pixel.Testing.assertImageGolden(ref glowImage, windowsGoldenName("cpu/lights/bloom"))

    var metered = base
    metered.autoExposure.enabled         = true
    metered.autoExposure.adaptationSpeed = 0
    var meteredImage = expect renderImage(gpu, ref renderer, ref scene, camera, metered, frames: 3)
    Swag.require(differ(ref meteredImage, ref plain), "the auto exposure is inert")
    Pixel.Testing.assertImageGolden(ref meteredImage, windowsGoldenName("cpu/lights/auto-exposure"))
}

#global private

using Core, Core.Math

func panorama()->Pixel.Image
{
    var image = Pixel.Image.create(64, 32, .RGBF32)
    let pixels = cast([*] Vector3, image.pixels.storage())
    for i in 64 * 32
    {
        pixels[i] = {1, 1, 1}
    }

    return image
}

// Uniform skies, weak highlights, ground lights and opposing sources have no solar disk.
#test
{
    for mode in 4
    {
        var image = panorama()
        let pixels = cast([*] Vector3, image.pixels.storage())
        if mode == 1
        {
            pixels[18 * 64] = {12, 12, 12}
        }
        else if mode == 2
        {
            pixels[6 * 64] = {400, 400, 400}
        }
        else if mode == 3
        {
            pixels[18 * 64]      = {400, 400, 400}
            pixels[18 * 64 + 32] = {400, 400, 400}
        }

        let before = image
        let sun = splitPanoramaSun(ref image)
        Swag.require(not sun.live and Slice.equals(before.pixels.toSlice(), image.pixels.toSlice()))
    }
}

// A patch crossing the seam is one source. The direct and residual RGB integrals add up.
#test
{
    for scale in [0.125_f32, 1, 8]
    {
        var image = panorama()
        let pixels = cast([*] Vector3, image.pixels.storage())
        let source = Vector3{200, 150, 100}
        pixels[20 * 64]      = source
        pixels[20 * 64 + 63] = source
        for i in 64 * 32
        {
            pixels[i] *= scale
        }

        let sun = splitPanoramaSun(ref image)
        Swag.require(sun.live and sun.kind == .Directional and sun.extentX > 0)
        Swag.require(sun.direction.x > 0.9 and sun.direction.y < -0.4 and Math.abs(sun.direction.z) < 1e-5)
        let step = ConstF32.Pi / 32
        let area = step * (Math.cos(20 * step) - Math.cos(21 * step))
        let residual = pixels[20 * 64] + pixels[20 * 64 + 63]
        Swag.require((sun.radiance / scale + residual * (area / scale) - source * (2 * area)).length() < 1e-4)
        Swag.require(pixels[20 * 64].x > 0 and pixels[20 * 64].x < 20 * scale)
    }
}

// An explicit panorama can switch between authored fill and a shadowed key.
// The cached variant follows rotation, intensity and neutral inspection.
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var image = panorama()
    let pixels = cast([*] Vector3, image.pixels.storage())
    pixels[20 * 64] = {250, 200, 150}
    let original = image
    let renderer = rig.renderer
    var world: Prism.RenderWorld
    let options = Prism.EnvironmentOptions{cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16, sheenSize: 16, sheenSamples: 16}
    expect renderer.setEnvironment(image, options, extractSun: true)
    expect renderer.prepareFrameEnvironment(ref world)
    let first = renderer.frameSun()
    Swag.require(first.live and Slice.equals(original.pixels.toSlice(), image.pixels.toSlice()))
    let authored: [1] RenderLight = [RenderLight.from({kind: .Directional, intensity: 1})]
    Swag.require(solarLightSlot(authored, first) == 1 and solarLightSlot(authored, authored[0]) == 0)
    expect renderer.setEnvironment(image, options)
    expect renderer.prepareFrameEnvironment(ref world)
    Swag.require(not renderer.frameSun().live)
    expect renderer.setEnvironment(image, options, extractSun: true)
    renderer.settings.environmentIntensity = 2
    renderer.settings.environmentRotation = Angle.fromDegrees(180)
    expect renderer.prepareFrameEnvironment(ref world)
    let turned = renderer.frameSun()
    Swag.require(turned.live and (turned.radiance - first.radiance * 2).length() < 1e-5)
    Swag.require(Math.abs(first.direction.x + turned.direction.x) < 1e-5 and Math.abs(first.direction.y - turned.direction.y) < 1e-5)
    renderer.settings.neutralLighting = true
    Swag.require(not renderer.frameSun().live)
    renderer.settings.neutralLighting = false
    renderer.settings.environmentIntensity = 0
    expect renderer.prepareFrameEnvironment(ref world)
    Swag.require(not renderer.frameSun().live)
}

// A panorama alone casts a shadow even without GI, scene lights or the headlight.
// Switching off shadows must restore light to the receiver without changing the sky.
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var image = panorama()
    let pixels = cast([*] Vector3, image.pixels.storage())
    for i in 64 * 32
    {
        pixels[i] = {0.05, 0.05, 0.05}
    }

    pixels[23 * 64 + 53] = {170, 170, 170}
    let options = Prism.EnvironmentOptions{cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16, sheenSize: 16, sheenSamples: 16}
    expect rig.renderer.setEnvironment(image, options, extractSun: true)
    var lights: Array!{Prism.Light}
    var places: Array!{Matrix4x4}
    let scene = lightingScene(lights.toSlice(), places.toSlice())
    var settings = lightingSettings()
    settings.environmentIntensity = 1
    let shadow = expect renderImage(rig.gpu, rig.renderer, ref scene, lightingCamera(), settings)
    settings.shadows.enabled = false
    let open = expect renderImage(rig.gpu, rig.renderer, ref scene, lightingCamera(), settings)
    Swag.require(meanRed(ref shadow) < meanRed(ref open))
}

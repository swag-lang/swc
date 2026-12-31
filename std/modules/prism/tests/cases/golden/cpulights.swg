#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Directional, point and spot lights on the CPU device: each image is exact on every host, and
// differs from the same scene without the light.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect createLightingRenderer(gpu)
    let camera       = lightingCamera()
    let settings     = lightingSettings()

    let none:    [1] Light     = [Light{kind: .Point, intensity: 0}]
    let noPlace: [1] Matrix4x4 = [Matrix4x4.createTranslation({0, 2, 0})]
    let dark                   = lightingScene(none, noPlace)
    var black                  = expect renderImage(gpu, ref renderer, ref dark, camera, settings)

    let sun:      [1] Light     = [Light{kind: .Directional, intensity: 3, color: {1, 0.95, 0.85}}]
    let sunPlace: [1] Matrix4x4 = [lightAt({-2, 3, 2}, {0, 0, 0})]
    let sunScene                = lightingScene(sun, sunPlace)
    var sunImage                = expect renderImage(gpu, ref renderer, ref sunScene, camera, settings)
    Swag.require(differ(ref sunImage, ref black))
    var unshadowed = settings
    unshadowed.shadows.enabled = false
    var open = expect renderImage(gpu, ref renderer, ref sunScene, camera, unshadowed)
    Swag.require(differ(ref sunImage, ref open), "the sun shadow is inert")
    Pixel.Testing.assertImageGolden(ref sunImage, "cpu/lights/directional")

    let lamp:      [1] Light     = [Light{kind: .Point, intensity: 12, color: {1, 0.7, 0.4}}]
    let lampPlace: [1] Matrix4x4 = [Matrix4x4.createTranslation({-1.2, 1.8, 1})]
    let lampScene                = lightingScene(lamp, lampPlace)
    var lampImage                = expect renderImage(gpu, ref renderer, ref lampScene, camera, settings)
    Swag.require(differ(ref lampImage, ref black))
    var lampOpen = expect renderImage(gpu, ref renderer, ref lampScene, camera, unshadowed)
    Swag.require(differ(ref lampImage, ref lampOpen), "the point shadow is inert")
    Pixel.Testing.assertImageGolden(ref lampImage, "cpu/lights/point")

    let beam:      [1] Light     = [Light{kind: .Spot, intensity: 40, color: {0.6, 0.8, 1}, innerConeAngle: Angle.fromDegrees(10), outerConeAngle: Angle.fromDegrees(25)}]
    let beamPlace: [1] Matrix4x4 = [lightAt({1.5, 3, 1.5}, {0, 0, 0})]
    let beamScene                = lightingScene(beam, beamPlace)
    var beamImage                = expect renderImage(gpu, ref renderer, ref beamScene, camera, settings)
    Swag.require(differ(ref beamImage, ref black))
    var beamOpen = expect renderImage(gpu, ref renderer, ref beamScene, camera, unshadowed)
    Swag.require(differ(ref beamImage, ref beamOpen), "the spot shadow is inert")
    Swag.require(differ(ref beamImage, ref lampImage))
    Pixel.Testing.assertImageGolden(ref beamImage, "cpu/lights/spot")
}

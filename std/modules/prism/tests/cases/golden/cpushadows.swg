#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Cascaded sun shadows over a long ground, and the contact-hardening soft shadows of sized lights.
// Each image differs from its hard or single-cascade counterpart.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect createLightingRenderer(gpu)
    var camera       = lightingCamera()
    camera.pitch    = Angle.fromDegrees(14)
    camera.distance = 5.5

    // A low sun, so that the shadow of the sphere stretches over several cascades.
    let sun:      [1] Light     = [Light{kind: .Directional, intensity: 3, angularDiameter: Angle.fromDegrees(4)}]
    let sunPlace: [1] Matrix4x4 = [lightAt({-3, 2.2, 1.5}, {0, 0, 0})]
    let scene = lightingScene(sun, sunPlace)

    var one = lightingSettings()
    one.shadows.cascadeCount = 1
    var single = expect renderImage(gpu, ref renderer, ref scene, camera, one)

    var four = lightingSettings()
    four.shadows.cascadeCount    = 4
    four.shadows.cascadeDistance = 10
    var cascades = expect renderImage(gpu, ref renderer, ref scene, camera, four)
    Swag.require(differ(ref cascades, ref single), "the cascade count is inert")
    Pixel.Testing.assertImageGolden(ref cascades, "cpu/lights/shadow-cascades")

    var soft = four
    soft.shadows.softShadows = true
    var sunSoft = expect renderImage(gpu, ref renderer, ref scene, camera, soft)
    Swag.require(differ(ref sunSoft, ref cascades), "the soft sun shadow is inert")
    Pixel.Testing.assertImageGolden(ref sunSoft, "cpu/lights/shadow-sun-soft")

    // A sized lamp close to the sphere: the penumbra widens away from the caster.
    let lamp:      [1] Light     = [Light{kind: .Point, intensity: 14, radius: 0.35}]
    let lampPlace: [1] Matrix4x4 = [Matrix4x4.createTranslation({-1.4, 1.6, 0.8})]
    let lampScene                = lightingScene(lamp, lampPlace)
    var hard                     = lightingSettings()
    var lampHard                 = expect renderImage(gpu, ref renderer, ref lampScene, lightingCamera(), hard)
    var lampSoft                 = expect renderImage(gpu, ref renderer, ref lampScene, lightingCamera(), soft)
    Swag.require(differ(ref lampSoft, ref lampHard), "the soft local shadow is inert")
    Pixel.Testing.assertImageGolden(ref lampSoft, "cpu/lights/shadow-point-soft")
}

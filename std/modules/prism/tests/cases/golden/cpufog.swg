#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A sun and a lamp scatter in a height-shaped medium, which the screen-space path integrates:
// the image differs from the same frame without the medium.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu:    IDevice   = device
    let camera = lightingCamera()
    let lights: [2] Light = [Light{kind: .Directional, intensity: 3, color: {1, 0.95, 0.85}},
                             Light{kind: .Point, intensity: 20, color: {1, 0.6, 0.3}}]
    let places: [2] Matrix4x4 = [lightAt({-2, 3, 2}, {0, 0, 0}), Matrix4x4.createTranslation({1.2, 1.4, 0.6})]
    let scene = lightingScene(lights, places)

    var clear = lightingSettings()
    clear.screenSpace.enabled              = true
    clear.screenSpace.diffuse.enabled      = false
    clear.screenSpace.occlusion.enabled    = false
    clear.screenSpace.reflections.enabled  = false
    clear.screenSpace.antiAliasing.enabled = false
    var open = expect renderFirstFrame(gpu, ref scene, camera, clear)

    var fog = clear
    fog.volumetricFog.enabled       = true
    fog.volumetricFog.density       = 0.1
    fog.volumetricFog.heightFalloff = 0.3
    fog.volumetricFog.noiseStrength = 0
    fog.volumetricFog.slices        = 16
    fog.volumetricFog.maxDistance   = 12
    fog.volumetricFog.localLights   = 4
    fog.volumetricFog.ambient       = 0
    var fogged = expect renderFirstFrame(gpu, ref scene, camera, fog)
    Swag.require(differ(ref fogged, ref open), "the volumetric fog is inert")
    Pixel.Testing.assertImageGolden(ref fogged, "cpu/lights/fog")
}

#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

#test
{
    var scene = Scene{drawAtmosphere: true}
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.background = .Environment
    renderer.settings.solarSky.enabled = false
    renderer.settings.environmentBackgroundIntensity = 1
    expect renderer.upload(ref scene)

    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var light = Light{kind: .Directional, intensity: 10, atmosphereSlot: 1}
    let raised = Quaternion.fromAxisAngle(Vector3.UnitX, -0.75)
    let handle = world.addLight(light, raised.toMatrix4x4())
    expect renderer.render(ref world, frontCamera(), target, {0, 0, 0, 1})
    let day = (expect Prism.readTarget(device, target)).pixelColor(16, 16)
    Swag.require(renderer.frameAtmosphere.radiance[0][0] > 0)

    light.intensity = 0
    world.setLight(handle, light)
    expect renderer.render(ref world, frontCamera(), target, {0, 0, 0, 1})
    let night = (expect Prism.readTarget(device, target)).pixelColor(16, 16)
    Swag.require(renderer.frameAtmosphere.radiance[0][0] == 0)
    let evidence = Format.toString("Atmosphere pixels day % and night %", day, night)
    Swag.require(cast(u32, day.r) + day.g + day.b > 64 and night.r < 3 and night.g < 3 and night.b < 3, evidence)
}

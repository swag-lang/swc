#global private

using Core, Core.Math

// Looks toward the midday sun. The direct source lights surfaces; the environment contains only
// atmospheric dome illumination, without a visible solar disk.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu)
    renderer.settings.solarSky.enabled    = true
    renderer.settings.screenSpace.enabled = false
    renderer.settings.background          = .Environment
    renderer.settings.exposure            = {0.15}

    var world: RenderWorld
    let target = expect gpu.createTarget({width: 65, height: 65})
    defer gpu.destroyTarget(target)
    let camera     = OrbitCamera{yaw: 180_deg, pitch: -70_deg}
    let background = Vector4{0, 0, 0, 1}
    expect renderer.render(ref world, camera, target, background)
    let noon   = expect gpu.readTarget(target)
    let center = noon.pixelColor(32, 32)
    let sky    = noon.pixelColor(12, 32)
    Swag.require(center.r < 240 or center.g < 240 or center.b < 240)
    Swag.require(sky.b > sky.r)
    Swag.require(renderer.lightGrid.lightCount() == 1 and world.lightCount() == 0)

    renderer.settings.solarSky.hour = 17.5
    expect renderer.render(ref world, camera, target, background)
    let evening = expect gpu.readTarget(target)
    Swag.require(evening.pixelColor(12, 32).argb != sky.argb)
}

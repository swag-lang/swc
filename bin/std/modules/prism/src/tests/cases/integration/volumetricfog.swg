#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// The fog pass samples the scene depth, reconstructs the medium along the camera rays, and
// scatters the headlight into pixels that have no surface.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.Low)
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.headlight = 30000
    renderer.settings.volumetricFog.enabled = true
    renderer.settings.volumetricFog.density = 0.18
    renderer.settings.volumetricFog.maxDistance = 12
    renderer.settings.volumetricFog.noiseStrength = 0.4
    expect renderer.upload(ref scene)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let fogged = expect gpu.readTarget(target)
    renderer.settings.volumetricFog.enabled = false
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let clear = expect gpu.readTarget(target)

    var changed = false
    for y in 4 until 60 where not changed
    {
        for x in 4 until 92
        {
            if fogged.pixelColor(x, y).argb != clear.pixelColor(x, y).argb
            {
                changed = true
                break
            }
        }
    }

    Swag.require(changed, "volumetric scattering does not change the rendered frame")
    Swag.require(livePasses(ref renderer, "volumetric fog") == 0)
}

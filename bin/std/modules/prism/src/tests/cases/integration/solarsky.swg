#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Looks toward the midday sun. Its disk is drawn in the background independently of the
// filtered sky used for lighting, and disappears when the sun moves out of the frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu)
    renderer.settings.solarSky.enabled = true
    renderer.settings.screenSpace.enabled = false
    renderer.settings.background = .Environment
    renderer.settings.exposure = {0.15}

    var world: RenderWorld
    let target = expect gpu.createTarget({width: 65, height: 65})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{yaw: 180_deg, pitch: -70_deg}
    let background = Vector4{0, 0, 0, 1}
    expect renderer.render(ref world, camera, target, background)
    let noon = expect gpu.readTarget(target)
    let disk = noon.pixelColor(32, 32)
    let sky = noon.pixelColor(12, 32)
    Swag.require(disk.r > 240 and disk.g > 240 and disk.b > 240)
    Swag.require(sky.b > sky.r and sky.r < disk.r)
    Swag.require(renderer.lightGrid.lightCount() == 1 and world.lightCount() == 0)

    renderer.settings.solarSky.hour = 17.5
    expect renderer.render(ref world, camera, target, background)
    let evening = expect gpu.readTarget(target)
    Swag.require(evening.pixelColor(32, 32).r < disk.r - 60)
    Swag.require(evening.pixelColor(12, 32).argb != sky.argb)

    if RayScene.isSupported(gpu)
    {
        renderer.settings.mode = .PathTraced
        renderer.settings.pathTracing.samplesPerFrame = 8
        renderer.settings.solarSky.hour = 12
        let empty = Scene{}
        expect renderer.upload(ref empty)
        expect renderer.render(ref world, camera, target, background)
        let tracedNoon = expect gpu.readTarget(target)
        Swag.require(tracedNoon.pixelColor(32, 32).r > 240)
        expect renderer.render(ref world, camera, target, background)
        Swag.require(renderer.pathTracer.samples == 16)

        renderer.settings.solarSky.hour = 17.5
        expect renderer.render(ref world, camera, target, background)
        let tracedEvening = expect gpu.readTarget(target)
        Swag.require(renderer.pathTracer.samples == 8 and tracedEvening.pixelColor(32, 32).r < 180)
    }
}

// Changes the daylight of an authored scene in place while preserving its two lamps. Both
// shadow maps and ray-traced probes receive the new sun, and the courtyard image responds.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let scene = expect Scene.load(testFixturePath("mcguire/crytek-sponza.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fitScene(ref scene)

    var renderer = expect Renderer.create(gpu)
    with ref renderer.settings
    {
        .setQuality(.Medium)
        .autoExposure.enabled = false
        .screenSpace.enabled = false
        .shadows.atlasSize = 1024
        .shadows.cascadeSize = 256
        .globalIllumination.rayBudget = 4096
        .solarSky.enabled = true
        .background = .Environment
    }
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 192, height: 108})
    defer gpu.destroyTarget(target)
    let background = Vector4{0, 0, 0, 1}

    expect renderer.render(ref world, camera, target, background)
    let noon = expect gpu.readTarget(target)
    Swag.require(renderer.lightGrid.directional.count == 1 and renderer.lightGrid.lightCount() == world.lightCount())
    Swag.require(renderer.shadows.viewCount > 0)
    let sun = renderer.frameSun()
    let authored = world.lights.records[0].direction
    let atNoon = Vector3{sun.direction.x, 0, sun.direction.z}.normalized()
    Swag.require(atNoon.dot(Vector3{authored.x, 0, authored.z}.normalized()) > 0.999)

    // At midday the roof casts a strip of shadow across the floor of Sponza's atrium.
    renderer.settings.shadows.enabled = false
    expect renderer.render(ref world, camera, target, background)
    let unshadowed = expect gpu.readTarget(target)
    var shadowed = 0
    for y in 80 until 103
    {
        for x in 64 until 128
        {
            let a = noon.pixelColor(x, y)
            let b = unshadowed.pixelColor(x, y)
            shadowed += cast(s32, b.r) - cast(s32, a.r) > 24 ? 1 : 0
        }
    }
    Swag.require(shadowed > 100, "the solar shadow did not reach the courtyard floor")
    renderer.settings.shadows.enabled = true

    renderer.settings.solarSky.hour = 17.5
    expect renderer.render(ref world, camera, target, background)
    let evening = expect gpu.readTarget(target)
    let lowSun = renderer.frameSun()
    Swag.require(lowSun.direction.y > sun.direction.y and lowSun.radiance.x > lowSun.radiance.z * 2)
    if GlobalIllumination.isSupported(gpu)
    {
        let traced = ref renderer.rayScene
        Swag.require(traced.punctual.count == world.lightCount())
        Swag.require(traced.punctual[0].direction.isEqualEpsilon(lowSun.direction, 0.0001))
        Swag.require(renderer.globalIllumination.active)
    }

    var changed = 0
    for y in 80 until 103
    {
        for x in 64 until 128
        {
            let a = noon.pixelColor(x, y)
            let b = evening.pixelColor(x, y)
            changed += Math.abs(cast(s32, a.r) - cast(s32, b.r)) > 12 ? 1 : 0
        }
    }
    Swag.require(changed > 100, "solar time did not visibly change the courtyard")

    renderer.settings.solarSky.enabled = false
    expect renderer.render(ref world, camera, target, background)
    Swag.require(not renderer.frameSun().live)
    Swag.require(renderer.lightGrid.directional.count == 1 and renderer.lightGrid.lightCount() == world.lightCount())
}

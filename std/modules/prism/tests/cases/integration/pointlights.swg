#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Complex lights outside the viewport keep the point-only shader. Their contributions return
// when they enter the viewport, and directional lights and mapped shadows use the general shader.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 33_u32

    var scene = texturedSquare({})
    scene.materials[0] = {metallic: 0, roughness: 0.6}
    var world: RenderWorld
    world.extract(ref scene)
    let point = Light{kind: .Point, color: {1, 0, 0}, intensity: 0.0005, range: 0.6}
    for row in 100
    {
        for column in 100
        {
            let position = Vector3{(cast(f32, column) - 49.5) * 0.04, (cast(f32, row) - 49.5) * 0.04, 0.4}
            discard world.addLight(point, Matrix4x4.createTranslation(position))
        }
    }

    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 4, halfHeight: 1.55, sceneRadius: 2}
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled     = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.shadows.enabled      = false
    renderer.settings.headlight            = 0
    renderer.settings.toneMapper           = .Clamp
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.pointLightsOnly)
    let baseline = expect Prism.readTarget(gpu, target)
    let before   = baseline.pixelColor(Size / 2, Size / 2)
    Swag.require(before.r > before.g)

    let lamps: [3] Light = [
        {kind: .Spot, color: {0, 1, 0}, intensity: 2, range: 3},
        {kind: .Point, color: {0, 1, 0}, intensity: 2, range: 3, radius: 0.15},
        {kind: .Rect, color: {0, 1, 0}, intensity: 2, range: 3}]
    let outside = Matrix4x4.createTranslation({1000, 0, 1})
    let inside  = Matrix4x4.createTranslation({0, 0, 1})
    for ref lamp in lamps
    {
        let handle = world.addLight(deref lamp, outside)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(renderer.pointLightsOnly)
        let offscreen = expect Prism.readTarget(gpu, target)
        Swag.require(offscreen.pixels.toSlice() == baseline.pixels.toSlice())

        world.setLightTransform(handle, inside)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(not renderer.pointLightsOnly)
        let onscreen = expect Prism.readTarget(gpu, target)
        Swag.require(onscreen.pixelColor(Size / 2, Size / 2).g > before.g)
        world.removeLight(handle)
    }

    let sun = world.addLight({kind: .Directional, intensity: 1}, outside)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(not renderer.pointLightsOnly)
    world.removeLight(sun)

    renderer.settings.shadows.enabled = true
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(not renderer.pointLightsOnly)
}

#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A second pane enters and leaves the reflected path of an offscreen emitter.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene = glossyFloorScene()
    scene.materials[1].emissive = {1, 1, 1}
    scene.materials.add(Material{baseColor: {0.1, 0.9, 0.1, 1}, metallic: 0, roughness: 0, transmission: 1})
    scene.materials.add(Material{baseColor: {0.8, 0.25, 0.8, 1}, metallic: 0, roughness: 0, transmission: 1})
    addReflectionPane(ref scene, 1.2, 2)
    addReflectionPane(ref scene, 1.5, 3)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled        = true
    renderer.settings.tracedReflections.enabled  = true
    renderer.settings.tracedReflections.frontLayer = false
    renderer.settings.autoExposure.enabled       = false
    renderer.settings.environmentIntensity       = 0.1
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let camera  = glossyFloorCamera()
    let eye     = camera.position()
    let mirror  = Vector3{0, -3, -3.25}
    let crossed = eye + (mirror - eye) * (eye.y / (eye.y - mirror.y))
    let seen    = tracedPixelOf(camera, crossed, 96, 64)
    let pane    = world.instanceOf(3)
    let inPath  = world.transform(pane)
    let clear   = Matrix4x4.createTranslation({8, 0, 0})
    var tint: [3] f32
    for phase in 3
    {
        world.setTransform(pane, phase == 1 ? inPath : clear)
        for _ in 12
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        tint[phase] = tracedMeanColor(expect Prism.readTarget(gpu, target), seen).y
    }

    Console.printf("reflected green with one, two, then one pane: %, %, %\n", tint[0], tint[1], tint[2])
    Swag.require(tint[1] > 15 and tint[0] - tint[1] > 20, "the second pane should filter the reflection")
    Swag.require(Math.abs(tint[0] - tint[2]) < 6, "the reflection should recover after the far pane leaves")
}

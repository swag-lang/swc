#global private

using Core, Core.Math

// Releasing and recreating the CPU culling mirror must preserve the pixels as a
// view switches between CPU and GPU culling on the same renderer.
#[Swag.TestTag("integration.renderer.vulkan.cullmirror")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Renderer.supportsInstanceCulling(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = RenderSettings{neutralLighting: true, samples: 1}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    for index in 8
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, index % 4) * 1.5 - 2.25, 0, cast(f32, index / 4) * 1.5}))
    }

    var camera: OrbitCamera
    camera.fit(world.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0.02, 0.03, 0.04, 1}
    var reference: Pixel.Image
    for culling, index in [false, true, false, true]
    {
        renderer.settings.gpuCulling = culling
        expect renderer.render(ref world, camera, target, clear)
        let table = renderer.drawTable()
        Swag.require(table.cullMirror == culling)
        Swag.require(culling ? table.cullRecords.count == world.slotCount() : table.cullRecords.capacity == 0)
        let image = expect readTarget(gpu, target)
        if not index
        {
            reference = image
        }
        else
        {
            Swag.require(countDifferent(reference, image) == 0)
        }
    }

    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}

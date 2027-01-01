#global private

using Core, Core.Math

// Slot buffers from submitted frames retire when a world is emptied. Recreating
// them for the next world preserves the image and does not invalidate queued work.
#[Swag.TestTag("integration.renderer.vulkan.drawslotsempty")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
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
    expect renderer.render(ref world, camera, target, clear)
    let reference = expect readTarget(gpu, target)
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, clear)
    }
    Swag.require(not renderer.drawSlots.buffers.isEmpty())

    // The per-slot mesh table can be retired independently of its cumulative counters.
    let page = expect gpu.createBuffer({size: 64, usage: .Storage}, [])
    defer gpu.destroyBuffer(page)
    for slot in 2_u32
    {
        let records = expect renderer.meshClusters.begin(gpu, slot, 512)
        Swag.require(records.count == 512)
        discard expect renderer.meshClusters.pageEntry(gpu, slot, page)
    }
    let counters = renderer.meshClusters.counters
    Swag.require(counters.isValid())

    world.clear()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.drawSlots.buffers.isEmpty())
    Swag.require(renderer.meshClusters.buffers.capacity == 0 and renderer.meshClusters.counters == counters)
    world.extract(ref scene)
    for index in 8
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, index % 4) * 1.5 - 2.25, 0, cast(f32, index / 4) * 1.5}))
    }

    expect renderer.render(ref world, camera, target, clear)
    Swag.require(countDifferent(reference, expect readTarget(gpu, target)) == 0)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}

#global private

using Core, Core.Math

// Draw the records on either side of the descriptor boundary, then update both
// and reuse the storage after shrinking to one descriptor and growing again.
#[Swag.TestTag("integration.renderer.vulkan.cullrecordrange")]
#test
{
    const Limit = 128_u64 * 1024
    const FirstPage = cast(u32, Limit / #sizeof(CullRecord))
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
    renderer.settings = RenderSettings{neutralLighting: true, samples: 1, gpuCulling: true}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    for index in FirstPage - 1
    {
        discard world.add(0, Matrix4x4.createTranslation({900 + cast(f32, index), 0, 0}))
    }

    let left  = world.add(0, Matrix4x4.createTranslation({-0.65, 0, 0}))
    let right = world.add(0, Matrix4x4.createTranslation({0.65, 0, 0}))
    let camera = OrbitCamera{distance: 4, pitch: Angle.fromDegrees(15), sceneRadius: 5}
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0.02, 0.03, 0.04, 1}
    let previousLimit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    expect renderer.render(ref world, camera, target, clear)
    let table = renderer.drawTable()
    Swag.require(renderer.gpuCulling.instanced and table.cullPages.entries.count == 2)
    let buffer  = table.cullBuffer.buffer
    let binding = table.cullBinding()
    let before  = expect readTarget(gpu, target)

    world.setTransform(left, Matrix4x4.createTranslation({-0.65, 0.4, 0}))
    let shifted = Matrix4x4.createTranslation({0.65, -0.3, 0})
    world.setTransform(right, shifted)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(table.cullBuffer.buffer == buffer and table.cullBinding() == binding)
    let moved = expect readTarget(gpu, target)
    Swag.require(countDifferent(before, moved) > 0)

    scope
    {
        Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
        defer Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
        var direct = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        direct.settings = renderer.settings
        expect direct.upload(ref scene)
        expect direct.render(ref world, camera, target, clear)
        Swag.require(direct.gpuCulling.instanced and direct.drawTable().cullBinding() & Shading.PagedDrawRecords == 0)
        Swag.require(countDifferent(moved, expect readTarget(gpu, target)) == 0)
    }

    world.remove(right)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(table.cullBuffer.buffer == buffer and table.cullBinding() & Shading.PagedDrawRecords == 0)
    let trimmed = expect readTarget(gpu, target)
    Swag.require(countDifferent(moved, trimmed) > 0)

    discard world.add(0, shifted)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(table.cullBuffer.buffer == buffer and table.cullBinding() == binding)
    Swag.require(countDifferent(moved, expect readTarget(gpu, target)) == 0)
    renderer.settings.gpuOcclusion = true
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.gpuCulling.visibility.isValid())

    // Drop the paged tables with the last instance, then compare the rebuilt
    // tables with a fresh renderer after the world is populated again.
    world.clear()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(not renderer.drawTable().buffer.buffer.isValid() and not renderer.drawTable().cullBuffer.buffer.isValid())
    Swag.require(renderer.gpuCulling.buffers.isEmpty() and not renderer.gpuCulling.visibility.isValid())
    world.extract(ref scene)
    discard world.add(0, Matrix4x4.createTranslation({-0.65, 0.4, 0}))
    discard world.add(0, shifted)
    expect renderer.render(ref world, camera, target, clear)
    let restored = expect readTarget(gpu, target)
    var fresh = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    fresh.settings = renderer.settings
    expect fresh.upload(ref scene)
    expect fresh.render(ref world, camera, target, clear)
    Swag.require(countDifferent(restored, expect readTarget(gpu, target)) == 0)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}

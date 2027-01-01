#global private

using Core, Core.Math

// Compare the single binding and subranges with only the records at either end of
// the two pages in view. Dirty updates cross the boundary without a full upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Limit = 64_u64 * 1024
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: 72, height: 56})
    defer gpu.destroyTarget(target)
    let fullRange = device.features().maxStorageBufferBytes

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    var world: RenderWorld
    world.extract(ref scene)
    var boundary: [2] InstanceHandle
    var instances: [512] InstanceHandle
    for slot in 512_u32
    {
        var position = Vector3{900 + cast(f32, slot), 0, 0}
        switch slot
        {
        case 0:   position.x = -1.5
        case 255: position.x = -0.5
        case 256: position.x = 0.5
        case 511: position.x = 1.5
        }
        let scale = Matrix4x4.createScale({slot % 2 ? -0.28 : 0.28, 0.22, 0.35})
        let instance = world.add(0, scale.multiplied(Matrix4x4.createTranslation(position)))
        instances[slot] = instance
        if slot == 255 or slot == 256
        {
            boundary[slot - 255] = instance
        }
    }

    let camera = OrbitCamera{distance: 4, pitch: Angle.fromDegrees(15), sceneRadius: 5}
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    with ref renderer.settings
    {
        .samples              = 1
        .gpuCulling           = true
        .gpuOcclusion         = false
        .shadows.enabled      = false
        .solarSky.enabled     = false
        .headlight            = 2
        .environmentIntensity = 0
    }

    expect renderer.upload(ref scene)
    let matrix = camera.viewMatrix().multiplied(camera.projectionMatrix(72.0_f32 / 56))
    let point  = matrix.transformPoint({1.5, 0, 0})
    let x      = cast(u32, (0.5 + 0.5 * point.x) * 72)
    let y      = cast(u32, (0.5 - 0.5 * point.y) * 56)
    Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
    let hit = expect renderer.pickPixel(ref world, camera, 72, 56, x, y)
    Swag.require(hit.instance == instances[511])
    renderer.finishFrames()
    for ref table in renderer.drawTables
    {
        table.release(gpu)
    }

    Gpu.Diagnostics.setStorageBufferLimit(device, fullRange)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let plain = expect Prism.readTarget(gpu, target)
    renderer.finishFrames()
    for ref table in renderer.drawTables
    {
        table.release(gpu)
    }

    Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let paged = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.drawTable().drawPages.entries.count >= 2)
    Swag.require(renderer.gpuCulling.instanced and differingPixels(paged, plain) == 0)
    let buffer = renderer.drawTable().buffer.buffer
    let index  = renderer.drawTable().binding()
    world.setTransform(boundary[0], Matrix4x4.createScale({-0.42, 0.17, 0.37}).multiplied(Matrix4x4.createTranslation({-0.5, 0.4, 0})))
    world.setTransform(boundary[1], Matrix4x4.createScale({0.18, 0.46, 0.20}).multiplied(Matrix4x4.createTranslation({0.5, 0.34, 0})))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let moved = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.drawTable().buffer.buffer == buffer and renderer.drawTable().binding() == index)
    Swag.require(differingPixels(moved, plain) > 0)

    renderer.finishFrames()
    for ref table in renderer.drawTables
    {
        table.release(gpu)
    }

    Gpu.Diagnostics.setStorageBufferLimit(device, fullRange)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let reference = expect Prism.readTarget(gpu, target)
    Swag.require(differingPixels(moved, reference) == 0)
    if device.features().primitiveIds
    {
        renderer.settings.visibilityBuffer = true
        renderer.settings.softwareRaster   = device.features().fragmentInt64Atomics
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let visibility = expect Prism.readTarget(gpu, target)
        renderer.finishFrames()
        for ref table in renderer.drawTables
        {
            table.release(gpu)
        }

        Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        discard requireVisibilityPath(ref renderer, false, true)
        Swag.require(renderer.drawTable().drawPages.entries.count >= 2)
        let pagedVisibility = expect Prism.readTarget(gpu, target)
        Swag.require(differingPixels(visibility, pagedVisibility) == 0)
    }

    Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let allocation = renderer.drawTable().buffer.buffer
    let beforeTrim = expect Prism.readTarget(gpu, target)
    for slot in 384 until instances.count
    {
        world.remove(instances[slot])
    }

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let trimmed = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.drawTable().buffer.buffer == allocation)
    Swag.require(renderer.drawTable().binding() & Shading.PagedDrawRecords == 0)
    Swag.require(differingPixels(beforeTrim, trimmed) > 0)

    for slot in 384 until instances.count
    {
        let scale = Matrix4x4.createScale({slot % 2 ? -0.28 : 0.28, 0.22, 0.35})
        let x = slot == 511 ? 1.5 : 900 + cast(f32, slot)
        discard world.add(0, scale.multiplied(Matrix4x4.createTranslation({x, 0, 0})))
    }

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let restored = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.drawTable().buffer.buffer == allocation)
    Swag.require(renderer.drawTable().binding() & Shading.PagedDrawRecords != 0)
    Swag.require(differingPixels(beforeTrim, restored) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The camera's GPU buckets fit, while their replication for the shadow views
// exceeds a storage binding. The CPU supplies the casters before the frame draws.
#[Swag.TestTag("integration.renderer.vulkan.shadowrange")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().indirect
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.gpuCulling = true
    renderer.settings.gpuOcclusion = false
    renderer.settings.shadows.atlasSize = 512
    renderer.settings.shadows.cascadeSize = 256
    renderer.settings.shadows.localMaxSize = 128
    renderer.settings.shadows.localMinSize = 64
    renderer.retainShadowAtlas = false

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    let representative = scene.meshes[0].primitives[0]
    for _ in 23
    {
        scene.meshes[0].primitives.add(representative)
    }

    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)
    discard world.addLight(Light{kind: .Spot, intensity: 50, range: 40}, Matrix4x4.createLookAt({8, 12, -8}, {8, 0, -8}, {0, 0, 1}).inverted())
    for z in 16
    {
        for x in 16
        {
            discard world.add(0, Matrix4x4.createTranslation({cast(f32, x) * 2, 0, cast(f32, z) * -2}))
        }
    }

    var camera: OrbitCamera
    camera.fit(world.bounds())
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0.02, 0.02, 0.03, 1}

    expect renderer.render(ref world, camera, target, clear)
    let shadow = ref renderer.viewState.shadowCulling
    Swag.require(shadow.active and shadow.buckets.count == 24 and shadow.pass.constants.viewCount >= 2)

    let previousLimit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, Math.min(previousLimit, 48_u64 * 1024))
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(not shadow.active and livePasses(ref renderer, "shadow culling") == 0)
    Swag.require(livePasses(ref renderer, "instance culling") == 1)
    let fallback = expect Prism.readTarget(gpu, target)

    renderer.settings.gpuShadowCulling = false
    expect renderer.render(ref world, camera, target, clear)
    let reference = expect Prism.readTarget(gpu, target)
    Swag.require(Slice.equals(fallback.pixels.toSlice(), reference.pixels.toSlice()))

    // Empty and repopulate the world while frames may still be in flight.
    Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
    renderer.settings.gpuShadowCulling = true
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(shadow.active and not shadow.buffers.isEmpty())
    world.clear()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(shadow.buffers.isEmpty() and shadow.buffers.capacity == 0)
    world.extract(ref scene)
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)
    discard world.addLight(Light{kind: .Spot, intensity: 50, range: 40}, Matrix4x4.createLookAt({8, 12, -8}, {8, 0, -8}, {0, 0, 1}).inverted())
    for z in 16
    {
        for x in 16
        {
            discard world.add(0, Matrix4x4.createTranslation({cast(f32, x) * 2, 0, cast(f32, z) * -2}))
        }
    }

    expect renderer.render(ref world, camera, target, clear)
    Swag.require(shadow.active and not shadow.buffers.isEmpty())
    let reloaded = expect Prism.readTarget(gpu, target)
    Swag.require(Slice.equals(reference.pixels.toSlice(), reloaded.pixels.toSlice()))
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}

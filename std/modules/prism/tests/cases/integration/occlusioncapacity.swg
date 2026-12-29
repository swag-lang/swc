#global private

using Core, Core.Math

// The first instance list fits in the binding and retaining the second lists
// would overflow it. The view still draws every frustum-visible instance.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features = gpu.features()
    if not Renderer.supportsInstanceCulling(features) or not features.storageTextures or not features.sampledDepth
    {
        reportSkippedCase()
        return
    }

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    let representative = scene.meshes[0].primitives[0]
    for _ in 23
    {
        scene.meshes[0].primitives.add(representative)
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = RenderSettings{neutralLighting: true, samples: 1, gpuCulling: true, gpuOcclusion: true}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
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
    let clear = Vector4{0.02, 0.03, 0.04, 1}
    expect renderer.render(ref world, camera, target, clear)
    let culling = ref renderer.gpuCulling
    Swag.require(culling.instanced and culling.instanceSecond and not culling.clusters)
    let words = cast(u64, culling.pass.constants.scratch) + renderer.drawTable().tree.scratchWords(1)
    let previousLimit = features.maxStorageBufferBytes
    let exact = words * #sizeof(u32)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)

    Gpu.Diagnostics.setStorageBufferLimit(device, exact - 4)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(culling.instanced and not culling.instanceSecond and not culling.history)
    Swag.require(livePasses(ref renderer, "instance culling") == 1 and livePasses(ref renderer, "instance occlusion") == 0)
    let fallback = expect readTarget(gpu, target)

    renderer.settings.gpuOcclusion = false
    expect renderer.render(ref world, camera, target, clear)
    let reference = expect readTarget(gpu, target)
    Swag.require(countDifferent(fallback, reference) == 0)

    renderer.settings.gpuOcclusion = true
    Gpu.Diagnostics.setStorageBufferLimit(device, exact)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(culling.instanceSecond and culling.pass.constants.history == 0)
    Swag.require(countDifferent(reference, expect readTarget(gpu, target)) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#global private

using Core, Core.Math

// A cold fixed mesh contributes demand without an indirect draw. Once the same primitive
// has a resident level, both windings draw through the GPU's indexed instance buckets.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 1, 0)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.nodes.clear()
    scene.roots.clear()
    var world: RenderWorld
    world.extract(ref scene)
    for index in 512_u32
    {
        let scale = Matrix4x4.createScale({index % 2 ? -0.07 : 0.07, 0.07, 0.07})
        let position = Matrix4x4.createTranslation({cast(f32, index % 32) * 0.18 - 2.8, 0, cast(f32, index / 32) * 0.18 - 1.4})
        discard world.add(0, scale.multiplied(position))
    }

    let camera = OrbitCamera{distance: 6, pitch: Angle.fromDegrees(52), sceneRadius: 8}
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    with ref renderer.settings
    {
        .samples              = 1
        .gpuCulling           = true
        .gpuOcclusion         = false
        .shadows.enabled      = false
        .solarSky.enabled     = false
        .environmentIntensity = 0
        .headlight            = 2
    }

    expect renderer.upload(ref scene)
    var gate = Sync.Event.create()
    var worker: Swag.Work
    Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
    defer
    {
        gate.signal()
        worker.wait()
    }

    for _ in 6
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let cold = ref renderer.gpuCulling
    Console.printf("fixed mesh cold: % resident, % buckets, GPU demands % with % samples\n",
                   renderer.meshStreamingStats().resident, cold.buckets.count, cold.meshesMeasured, cold.demand.count)
    Swag.require(not renderer.meshStreamingStats().resident and not cold.buckets.count)
    Swag.require(cold.meshesMeasured and not cold.demand.isEmpty() and cold.demand[0].scale > 0)

    gate.signal()
    worker.wait()
    Threading.waitUntil("the fixed mesh reaches its indexed instance buckets", func|ref renderer, ref world, camera = ref camera, target|()->bool
    {
        expect renderer.render(ref world, deref camera, target, {0, 0, 0, 1})
        return renderer.meshStreamingStats().resident == 1 and renderer.gpuCulling.buckets.count == 2
    })

    let culled = expect Prism.readTarget(gpu, target)
    let names = gpuCulled(gpu, ref renderer)
    Swag.require(not renderer.recordedDraws.keys.count and names.count == 512)
    Swag.require(renderer.primitives[0].levelCount == 1 and renderer.gpuCulling.buckets[0].level != NoLevel)
    renderer.settings.gpuCulling = false
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let classic = expect Prism.readTarget(gpu, target)
    Console.printf("fixed mesh resident: % culled placements, % CPU keys, % differing pixels\n",
                   names.count, renderer.recordedDraws.keys.count, differingPixels(culled, classic))
    Swag.require(differingPixels(culled, classic) == 0)

    renderer.settings.gpuCulling       = true
    renderer.settings.gpuOcclusion     = true
    renderer.settings.visibilityBuffer = true
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    discard requireVisibilityPath(ref renderer, false, true)
    Swag.require(renderer.gpuCulling.occludes)
    let visible = expect Prism.readTarget(gpu, target)
    Swag.require(differingPixels(visible, classic) == 0)

    renderer.setMeshStreamingActive(0, false)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(not renderer.meshStreamingStats().resident and not renderer.gpuCulling.buckets.count)
    let empty = expect Prism.readTarget(gpu, target)
    Swag.require(differingPixels(empty, classic) > 0)

    renderer.setMeshStreamingActive(0, true)
    Threading.waitUntil("the fixed mesh returns after eviction", func|ref renderer, ref world, camera = ref camera, target|()->bool
    {
        expect renderer.render(ref world, deref camera, target, {0, 0, 0, 1})
        return renderer.meshStreamingStats().resident == 1 and renderer.gpuCulling.buckets.count == 2
    })
    let restored = expect Prism.readTarget(gpu, target)
    Swag.require(differingPixels(restored, classic) == 0)

    let other = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(other)
    let views = [RenderView{view: renderer.createView(), target: target, camera: camera, settings: renderer.settings, background: {0, 0, 0, 1}},
                 RenderView{view: renderer.createView(), target: other, camera: camera, settings: renderer.settings, background: {0, 0, 0, 1}}]
    defer renderer.destroyView(views[1].view)
    defer renderer.destroyView(views[0].view)
    expect renderer.renderViews(ref world, views)
    for view in views
    {
        let state = unwrap renderer.stateOf(view.view)
        Swag.require(state.gpuCulling.buckets.count == 2)
        let image = expect Prism.readTarget(gpu, view.target)
        Swag.require(differingPixels(image, classic) == 0)
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

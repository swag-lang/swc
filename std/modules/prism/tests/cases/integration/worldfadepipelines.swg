#global private

using Core, Core.Math

struct DetailFrameGate
{
    entered: Sync.Event
    resume:  Sync.Event
}

impl IRenderOverlay for DetailFrameGate
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        .entered.signal()
        discard try .resume.waitFor(2_s)
    }

    mtd impl release(_: IDevice) {}
}

// A cold fade pipeline keeps the already drawn proxy fully visible until the camera
// can draw both sides. The regular fade can proceed once the pipelines are drawable.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice({validation: true, shaderFallbacks: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var executor: Swag.Executor
    var gate = DetailFrameGate{entered: Sync.Event.create(), resume: Sync.Event.create()}
    let overlays: [1] IRenderOverlay = [ref gate]
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, deferMaterialPipelines: true})
    renderer.settings = cpuRenderSettings()
    renderer.settings.shadows.enabled = false
    renderer.settings.visibilityBuffer = false
    renderer.settings.gpuCulling = false
    var scene = texturedSquares(2, {})
    for ref material in scene.materials
    {
        material.setTexture(.BaseColor, {})
    }

    scene.materials[1].alphaMode = .Mask
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let placement = [StreamCellPlacement{0, Matrix4x4.createIdentity()}]
    expect cells.prefetch(0, placement)
    expect cells.prefetch(1, placement)
    expect cells.prefetch(2, [StreamCellPlacement{1, Matrix4x4.createIdentity()}])
    Swag.require(cells.setVisible(0, true))
    Swag.require(cells.isReady(0) and cells.isReady(1))

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let clear = Vector4{0, 0, 1, 1}
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, clear)
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    expect renderer.render(ref world, camera, target, clear)
    let reference = expect Prism.readTarget(gpu, target)
    Swag.require(reference.pixelColor(32, 32).argb != reference.pixelColor(0, 0).argb, "the outgoing proxy is empty")

    // A caller can share its time across cells without hiding the outgoing proxy.
    var noTime = WorldCellActivationBudget{37, 0}
    let beforePipelines = renderer.pipelines.count()
    Swag.require(not cells.advanceDetail(0, [1], true, 0.125, pipelineBudget: ref noTime))
    Swag.require(noTime.placements == 37 and noTime.microseconds == 0)
    Swag.require(renderer.pipelines.count() == beforePipelines and cells.isVisible(0) and not cells.isVisible(1))

    let pipelines = expect renderer.cameraPipelines(ref renderer.primitives[0], false, false, true, false, false)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    Swag.require(expect renderer.cameraPipelinesReady(ref renderer.primitives[0], pipelines))
    scope
    {
        let shading = renderer.pipelines.handle(pipelines.shading)
        let depth   = renderer.pipelines.handle(pipelines.depth)
        let shadedLayout = expect Gpu.Diagnostics.withholdPipelineLayout(device, shading)
        defer expect Gpu.Diagnostics.restorePipelineLayout(device, shading, shadedLayout)
        let depthLayout = expect Gpu.Diagnostics.withholdPipelineLayout(device, depth)
        defer expect Gpu.Diagnostics.restorePipelineLayout(device, depth, depthLayout)

        let blocked = expect renderer.cameraPipelines(ref renderer.primitives[0], false, false, true, false, false)
        Swag.require(not (expect renderer.cameraPipelinesReady(ref renderer.primitives[0], blocked)), "the held fade variant must be unavailable")
        let blocking = device.stats().blockingCompiles
        var oneSlice = WorldCellActivationBudget{37, 1}
        discard cells.advanceDetail(0, [1], true, 0.125, pipelineBudget: ref oneSlice)
        let staged = ref (unwrap cells.cells.tryFind(0)).value
        Swag.require(staged.pipelineMesh > 0 or staged.pipelinePrimitive > 0 or staged.pipelinePrepared,
                     "a positive budget did not advance a pipeline request")
        Swag.require(oneSlice.placements == 37 and cells.isVisible(0) and not cells.isVisible(1))
        var enough = WorldCellActivationBudget{37, Swag.U64.Max}
        Swag.require(not cells.advanceDetail(0, [1], true, 0.125, pipelineBudget: ref enough))
        Swag.require(enough.placements == 37)
        Swag.require(device.stats().blockingCompiles == blocking)
        Swag.require(cells.isVisible(0) and not cells.isVisible(1), "the pending fade changed the world")
        expect renderer.render(ref world, camera, target, clear)
        let pending = expect Prism.readTarget(gpu, target)
        Swag.require(reference.pixels.toSlice() == pending.pixels.toSlice(), "pending fade pipelines removed coverage")
    }

    var completedBudget = WorldCellActivationBudget{37, Swag.U64.Max}
    Swag.require(not cells.advanceDetail(0, [1], true, 0.125, pipelineBudget: ref completedBudget) and cells.isVisible(0) and cells.isVisible(1))
    Swag.require(cells.advanceDetail(0, [1], true, 0.125, pipelineBudget: ref completedBudget) and not cells.isVisible(0) and cells.isVisible(1))
    Swag.require(cells.trySetDetail(0, [1], false))

    // A zero-duration switch to the mask variant needs that variant's normal pipeline.
    let normal = expect renderer.cameraPipelines(ref renderer.primitives[1], false, false, false, false, false)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    scope
    {
        let shading = renderer.pipelines.handle(normal.shading)
        let depth   = renderer.pipelines.handle(normal.depth)
        let shadedLayout = expect Gpu.Diagnostics.withholdPipelineLayout(device, shading)
        defer expect Gpu.Diagnostics.restorePipelineLayout(device, shading, shadedLayout)
        let depthLayout = expect Gpu.Diagnostics.withholdPipelineLayout(device, depth)
        defer expect Gpu.Diagnostics.restorePipelineLayout(device, depth, depthLayout)
        let blocking = device.stats().blockingCompiles
        Swag.require(not cells.advanceDetail(0, [2], true, 0, durationSeconds: 0))
        Swag.require(device.stats().blockingCompiles == blocking)
        expect renderer.render(ref world, camera, target, clear)
        let pending = expect Prism.readTarget(gpu, target)
        Swag.require(reference.pixels.toSlice() == pending.pixels.toSlice(), "pending replacement pipelines removed coverage")
        Swag.require(cells.isVisible(0) and not cells.isVisible(2))
    }

    Swag.require(cells.advanceDetail(0, [2], true, 0, durationSeconds: 0))
    Swag.require(not cells.isVisible(0) and cells.isVisible(2))
    expect renderer.render(ref world, camera, target, clear)
    let replaced = expect Prism.readTarget(gpu, target)
    Swag.require(replaced.pixelColor(32, 32).argb != replaced.pixelColor(0, 0).argb)

    // Preparing a replacement can wait for an earlier CPU frame without joining it.
    scope
    {
        executor.start("HLOD frame")
        defer executor.close()
        renderer.deviceThread = ref executor
        defer
        {
            gate.resume.signal()
            renderer.finishFrames()
            renderer.deviceThread = null
        }

        expect renderer.renderPrepared(ref world, func||(_: Threading.TaskJob) fail {},
                                       {camera: camera, target: target, settings: renderer.settings, overlays: overlays},
                                       func||(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) })
        Swag.require(expect gate.entered.waitFor(30_s))
        Swag.require(not cells.trySetDetail(0, [2], false) and renderer.hasFrameInFlight())
        Swag.require(not cells.isVisible(0) and cells.isVisible(2))
    }

    Swag.require(cells.trySetDetail(0, [2], false) and cells.isVisible(0) and not cells.isVisible(2))

}

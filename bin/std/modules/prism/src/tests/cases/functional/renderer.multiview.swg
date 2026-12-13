#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Different output sizes and cameras keep separate temporal history across the batch.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {cook: {enabled: false}})
    var scene           = screenCube()
    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Node{light: 0})
    scene.roots.add(1)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let first  = expect gpu.createTarget({width: 48, height: 32})
    let second = expect gpu.createTarget({width: 24, height: 24, sampled: true})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    var main = OrbitCamera{}
    main.fit(scene.bounds())
    var side = main
    side.orbit(Angle.fromDegrees(75), Angle.fromDegrees(10))
    var settings: RenderSettings
    settings.samples = 1
    settings.screenSpace.enabled = true
    settings.screenSpace.antiAliasing.enabled = true
    settings.shadows.depthBias   = 1

    var views: [2] RenderView = [
        {view: renderer.createView(), camera: main, target: first,  settings: settings},
        {view: renderer.createView(), camera: side, target: second, settings: settings}]
    views[1].settings.shadows.depthBias = 3
    expect renderer.renderViews(ref world, views)
    let pipelines = device.pipelines.count
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.frames.frameCount() == 2 and device.pipelines.count == pipelines)

    let a = unwrap renderer.views[views[0].view.slot - 1].state
    let b = unwrap renderer.views[views[1].view.slot - 1].state
    Swag.require(a.temporal.valid and b.temporal.valid)
    Swag.require(a.shadowPipelines.count() != 0 and b.shadowPipelines.count() != 0)
    Swag.require(device.pipeline(a.shadowPipelines.handle(0).id).depthBias == 1)
    Swag.require(device.pipeline(b.shadowPipelines.handle(0).id).depthBias == 3)
    Swag.require(a.temporal.width == 48 and b.temporal.width == 24)
    let mainProjection = main.viewMatrix().multiplied(main.projectionMatrix(1.5))
    let sideProjection = side.viewMatrix().multiplied(side.projectionMatrix(1))
    Swag.require(Math.abs(a.temporal.previousViewProjection.m[0, 0] - mainProjection.m[0, 0]) < 1e-5)
    Swag.require(Math.abs(b.temporal.previousViewProjection.m[0, 0] - sideProjection.m[0, 0]) < 1e-5)
    Swag.require(renderer.settings.samples == 4)

    expect renderer.resetView(views[1].view)
    Swag.require(a.temporal.valid and not b.temporal.valid)
    let stale = views[0].view
    renderer.destroyView(stale)
    renderer.destroyView(stale)
    let replacement = renderer.createView()
    Swag.require(replacement.slot == stale.slot and replacement.generation != stale.generation)
    var error: Swag.Error
    let before = device.submissions.count
    catch renderer.renderViews(ref world, views) into error
    Swag.require(error.value() != null and device.submissions.count == before)
    views[0].view = replacement
    let feedback: [1] ViewTexture = [{material: 0, target: second}]
    views[1].textures = feedback
    catch renderer.renderViews(ref world, views) into error
    Swag.require(error.value() != null and device.submissions.count == before)
    views[1].textures = []
    expect renderer.renderViews(ref world, views)
}

// The same primitive chooses a different resident level in each camera. An omitted or culled
// camera contributes no demand and the upload plan sees the whole batch.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeSpheresDocument(ref files, 1, 4)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)

    let closeTarget = expect gpu.createTarget({width: 192, height: 192})
    let farTarget   = expect gpu.createTarget({width: 32, height: 32})
    defer
    {
        gpu.destroyTarget(farTarget)
        gpu.destroyTarget(closeTarget)
    }

    var near: OrbitCamera
    near.fit(scene.bounds())
    var far = near
    far.distance    = 500
    far.sceneRadius = 500
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: near, target: closeTarget, settings: settings},
        {view: renderer.createView(), camera: far,  target: farTarget,   settings: settings}]

    let streaming = unwrap renderer.meshStreaming
    let nearState = unwrap renderer.views[views[0].view.slot - 1].state
    let farState  = unwrap renderer.views[views[1].view.slot - 1].state
    var timer: Time.Stopwatch
    timer.start()
    while nearState.drawnTriangles <= farState.drawnTriangles
    {
        expect renderer.renderViews(ref world, views)
        Swag.require(timer.elapsedMicroseconds() < 15_000_000, "the near view did not receive a finer level")
        Threading.Thread.yield()
    }

    let mesh      = ref streaming.meshes[0]
    let nearScale = mesh.scale
    Swag.require(farState.drawnTriangles > 0 and mesh.seen)
    views[1].camera.target.x = 10000
    expect renderer.renderViews(ref world, views)
    Swag.require(farState.drawnTriangles == 0 and mesh.scale == nearScale and mesh.seen)

    expect renderer.renderViews(ref world, Swag.makeSlice(ref views[1], 1))
    Swag.require(not mesh.seen and mesh.drawn == NoLevel)
}

// Views contribute independent visibility and magnification to the shared mip plan, which
// advances only once per batch. A third, unseen image only needs its streaming tail.
#test
{
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    let unseen = writeLevelsFile(2)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
        catch File.delete(unseen.toString())
    }

    var scene = texturedSquares(3, {})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)
    addImageFile(ref scene, unseen)
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {cook: {enabled: false}})
    expect renderer.upload(ref scene)
    let near = expect gpu.createTarget({width: 256, height: 256})
    let far  = expect gpu.createTarget({width: 16, height: 16})
    defer
    {
        gpu.destroyTarget(far)
        gpu.destroyTarget(near)
    }

    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: near, settings: settings},
        {view: renderer.createView(), camera: camera, target: far,  settings: settings}]
    let streaming = unwrap renderer.imageStreaming
    expect renderer.renderViews(ref world, views)
    Swag.require(streaming.frame == 1)
    let demand = streamed(ref renderer, 0).demand
    Swag.require(demand > 7 and streamed(ref renderer, 1).demand == UnseenDemand)

    views[1].camera.fit(squareBounds(1))
    expect renderer.renderViews(ref world, views)
    Swag.require(streaming.frame == 2 and renderer.imageStreamingStats().visible == 2)
    Swag.require(streamed(ref renderer, 0).demand == demand and streamed(ref renderer, 1).demand < demand)
    Swag.require(streamed(ref renderer, 2).demand == UnseenDemand)

    var timer: Time.Stopwatch
    timer.start()
    while streamed(ref renderer, 0).stage != .Complete or streamed(ref renderer, 2).residentBytes == 0
    {
        expect renderer.renderViews(ref world, views)
        Swag.require(timer.elapsedMicroseconds() < 15_000_000, "the visible image did not receive its finest mip")
        Threading.Thread.yield()
    }

    let hidden = streamed(ref renderer, 2)
    Swag.require(hidden.resident == hidden.tailFirst and hidden.target == hidden.tailFirst)
}

// An interleaved path-traced view keeps its accumulation and prepares the shared trace
// tables for its own camera before adding any samples.
#test
{
    var device:       RecordingDevice
    let gpu:          IDevice = ref device
    var renderer = expect Renderer.create(gpu, {cook: {enabled: false}})
    let scene    = screenCube()
    let traced   = RenderSettings{mode: .PathTraced, samples: 1}
    let viewSettings: [1] RenderSettings = [traced]
    expect renderer.upload(ref scene, viewSettings)
    var world: RenderWorld
    world.extract(ref scene)

    let first  = expect gpu.createTarget({width: 32, height: 32})
    let second = expect gpu.createTarget({width: 32, height: 32})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var rotated = camera
    rotated.orbit(Angle.fromDegrees(90), {})
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera,  target: first,  settings: traced},
        {view: renderer.createView(), camera: rotated, target: second, settings: traced}]
    let a = unwrap renderer.views[views[0].view.slot - 1].state
    let b = unwrap renderer.views[views[1].view.slot - 1].state
    expect renderer.renderViews(ref world, views)
    expect renderer.renderViews(ref world, views)
    Swag.require(a.pathTracer.samples == 2 and b.pathTracer.samples == 2)
    Swag.require(a.pathTracer.accumulation.id != b.pathTracer.accumulation.id)
    Swag.require(Math.abs(renderer.rayScene.frame.cameraPosition.x - rotated.position().x) < 1e-5)

    views[1].settings.mode = .Raster
    expect renderer.renderViews(ref world, views)
    Swag.require(a.pathTracer.samples == 3 and b.pathTracer.samples == 2)
    Swag.require(Math.abs(renderer.rayScene.frame.cameraPosition.x - camera.position().x) < 1e-5)
}

// Same-size views reuse one scene target while retaining separate sampled outputs.
// Composition declares its target dependencies even when a source is placed twice.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {cook: {enabled: false}})
    var world:  RenderWorld
    let display         = expect gpu.createTarget({width: 80, height: 16})
    defer gpu.destroyTarget(display)

    var views: [5] RenderView
    for ref view in views
    {
        view.view                     = renderer.createView()
        view.target                   = expect gpu.createTarget({width: 16, height: 16, sampled: true})
        view.settings.neutralLighting = true
        view.settings.samples         = 1
        view.background               = {0, 0, 0, 1}
    }

    defer
    {
        for view in views
        {
            gpu.destroyTarget(view.target)
        }
    }

    let before = device.targetsCreated
    for 5
    {
        expect renderer.renderViews(ref world, views)
    }

    Swag.require(device.targetsCreated == before + 1 and renderer.graph.pooledCount() == 1)
    Swag.require(renderer.graph.poolFrame == 5)
    let layout: [3] ViewComposition = [
        {source: views[0].target, region: {0, 0, 16, 16}},
        {source: views[0].target, region: {16, 0, 16, 16}},
        {source: views[4].target, region: {64, 0, 16, 16}}]
    expect renderer.composeViews(display, layout)
    let submission = device.submissions.back()
    Swag.require(submission.explicit and renderer.graph.passes.count == 1)
    Swag.require(renderer.graph.passes[0].name == "compose views" and renderer.graph.resources.count == 3)
    Swag.require(renderer.graph.poolFrame == 5)
}

struct SlotOverlay
{
    slot: u32
}

impl IRenderOverlay for SlotOverlay
{
    mtd impl declare(_: IDevice, context: *const OverlayContext, _: *OverlayGraph) fail
    {
        .slot = context.frameSlot
    }

    mtd impl release(_: IDevice) {}
}

// Independent overlay instances can use one batch slot. Reusing an overlay across two
// cameras takes a new slot so it can safely write its per-draw upload memory.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {cook: {enabled: false}})
    var world:  RenderWorld
    let first           = expect gpu.createTarget({width: 16, height: 16})
    let second          = expect gpu.createTarget({width: 16, height: 16})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    var left, right:   SlotOverlay
    let leftOverlays:  [1] IRenderOverlay = [ref left]
    let rightOverlays: [1] IRenderOverlay = [ref right]
    var views:         [2] RenderView     = [
        {view: renderer.createView(), target: first,  overlays: leftOverlays},
        {view: renderer.createView(), target: second, overlays: rightOverlays}]
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.frames.frameCount() == 1 and left.slot == right.slot)

    views[1].overlays = leftOverlays
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.frames.frameCount() == 3)
}

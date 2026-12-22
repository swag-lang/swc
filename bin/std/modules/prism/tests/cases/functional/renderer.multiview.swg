#global private

using Core, Core.Math

// Reuses the input-target set between views and imports each sampled target only once.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene           = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let first  = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    let second = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    var output: [2] TargetHandle
    output[0] = expect gpu.createTarget({width: 16, height: 16})
    output[1] = expect gpu.createTarget({width: 16, height: 16})
    defer
    {
        for target in output
        {
            gpu.destroyTarget(target)
        }

        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let firstInputs:  [2] ViewTexture = [{material: 0, target: first}, {material: 0, slot: .Emissive, target: first}]
    let secondInputs: [2] ViewTexture = [{material: 0, target: second}, {material: 0, slot: .Emissive, target: second}]
    var views:        [2] RenderView  = [
        {view: renderer.createView(), camera: camera, target: output[0], settings: settings, textures: firstInputs},
        {view: renderer.createView(), camera: camera, target: output[1], settings: settings, textures: firstInputs}]
    expect renderer.renderViews(ref world, views)

    var imported = 0_u32
    for resource in renderer.graph.resources where resource.name == "view texture"
    {
        imported += 1
    }

    Swag.require(imported == 1)

    views[0].textures = secondInputs
    views[1].textures = secondInputs
    expect renderer.renderViews(ref world, views)
    imported = 0
    for resource in renderer.graph.resources where resource.name == "view texture"
    {
        imported += 1
    }

    Swag.require(imported == 1)
}

// Different output sizes and cameras keep separate temporal history across the batch.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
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
    var boundsJobs = 0_u32
    for job in a.frameProfiler.frameStats().jobs where job.name == "lighting bounds"
    {
        boundsJobs += 1
    }

    Swag.require(boundsJobs == 1)

    var instanceUploads = 0_u32
    for job in a.frameProfiler.frameStats().jobs where job.name == "draw table upload"
    {
        instanceUploads += 1
    }

    Swag.require(instanceUploads == 1)
    for job in b.frameProfiler.frameStats().jobs
    {
        Swag.require(job.name != "draw table upload" and job.name != "lighting bounds")
    }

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
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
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
    while nearState.drawnTriangles <= farState.drawnTriangles and timer.elapsedMicroseconds() < 60_000_000
    {
        expect renderer.renderViews(ref world, views)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(nearState.drawnTriangles > farState.drawnTriangles, "the near view did not receive a finer level")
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
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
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
    while (streamed(ref renderer, 0).stage != .Complete or streamed(ref renderer, 2).residentBytes == 0) and
          timer.elapsedMicroseconds() < 60_000_000
    {
        expect renderer.renderViews(ref world, views)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(streamed(ref renderer, 0).stage == .Complete and streamed(ref renderer, 2).residentBytes > 0,
                 "the visible image did not receive its finest mip")
    let hidden = streamed(ref renderer, 2)
    Swag.require(hidden.resident == hidden.tailFirst and hidden.target == hidden.tailFirst)

    // Both views have already drawn and the large view holds the only finest mip the budget
    // fits. The teleport sends demand for its destination at the next boundary, even when
    // the teleported view draws second.
    let firstImage = streamed(ref renderer, 0)
    renderer.setImageMemoryBudget(firstImage.residentBytes + streamed(ref renderer, 1).residentBytes + hidden.residentBytes)
    var swapped: [2] RenderView = [views[1], views[0]]
    swapped[1].camera.fit(squareBounds(2))
    expect renderer.renderViews(ref world, swapped)
    Swag.require(hidden.demand == demand and hidden.coverage > streamed(ref renderer, 1).coverage)
    var waiting: Time.Stopwatch
    waiting.start()
    while (hidden.target != 0 or firstImage.target != firstImage.tailFirst) and waiting.elapsedMicroseconds() < 60_000_000
    {
        expect renderer.renderViews(ref world, swapped)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(hidden.target == 0 and firstImage.target == firstImage.tailFirst,
                 Format.toString("the swapped views did not settle their mip targets: hidden %, first %, tail %", hidden.target, firstImage.target, firstImage.tailFirst))
}

// Same-size views reuse one scene target while retaining separate sampled outputs.
// Composition declares its target dependencies even when a source is placed twice.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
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
    Swag.require(renderer.graph.passes.count == 1)
    Swag.require(renderer.graph.passes[0].name == "compose views" and renderer.graph.resources.count == 3)
    Swag.require(renderer.graph.poolFrame == 5)
    expect renderer.composeViews(display, layout)
    Swag.require(renderer.graph.passes.count == 1 and renderer.graph.resources.count == 3)
}

struct SlotOverlay
{
    slot:     u32
    threadId: u64
    failDraw: bool
}

impl IRenderOverlay for SlotOverlay
{
    mtd impl declare(_: IDevice, context: *const OverlayContext, _: *OverlayGraph) fail
    {
        if .failDraw
        {
            fail Errors.BadParameterError{"overlay failed"}
        }

        .slot     = context.frameSlot
        .threadId = Env.Process.currentThreadId()
    }

    mtd impl release(_: IDevice) {}
}

// Independent overlay instances can use one batch slot. Reusing an overlay across two
// cameras takes a new slot so it can safely write its per-draw upload memory.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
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
    let callerId = Env.Process.currentThreadId()
    Swag.require(left.threadId == callerId and right.threadId == callerId)

    views[1].overlays = leftOverlays
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.frames.frameCount() == 3)

    // A caller job can fail while other cameras are prepared. The next batch starts fresh.
    views[1].overlays = rightOverlays
    let submissions = device.submissions.count
    right.threadId = 0
    left.failDraw  = true
    var error: Swag.Error
    catch renderer.renderViews(ref world, views) into error
    Swag.require(error.value() is Errors.BadParameterError and right.threadId == 0)
    Swag.require(device.submissions.count == submissions)
    let skipped = unwrap renderer.views[views[1].view.slot - 1].state
    Swag.require(skipped.frameProfiler.recordCount.load() == skipped.frameProfiler.frameFirst)

    // The view whose draw failed gave its state back.
    Swag.require(renderer.enteredView.state == null and not renderer.activeView.isValid())
    left.failDraw = false
    expect renderer.renderViews(ref world, views)
    Swag.require(right.threadId == callerId)
}

// Views drawn in turn prepare, record and submit as jobs of the batch's graph, as the frames of a
// renderer's own view do: with a device thread, the passes of each view record in pieces on the
// pool, never on the device thread, which submits them once they are all recorded.
#test
{
    var deviceThread: u64
    var probe:        Swag.Work
    var executor:     Swag.Executor
    executor.start()
    defer executor.close()
    probe.submit(func|ref deviceThread|() { deviceThread = Env.Process.currentThreadId() }, executor: ref executor)
    probe.wait()

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    var scene = screenCube()
    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Node{light: 0})
    scene.roots.add(1)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let first  = expect gpu.createTarget({width: 32, height: 24})
    let second = expect gpu.createTarget({width: 24, height: 24})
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
    settings.setQuality(.Reference)
    settings.samples = 1
    let views: [2] RenderView = [
        {view: renderer.createView(), camera: main, target: first,  settings: settings},
        {view: renderer.createView(), camera: side, target: second, settings: settings}]
    for 2
    {
        expect renderer.renderViews(ref world, views)
    }

    for request in views
    {
        let state  = unwrap renderer.views[request.view.slot - 1].state
        let jobs   = state.frameProfiler.frameStats().jobs
        var record = 0_u32
        var submit = 0_u32
        for job, index in jobs
        {
            if job.name == "record" and not job.parent
            {
                record = cast(u32, index + 1)
            }
            else if job.name == "submit" and not job.parent
            {
                submit = cast(u32, index + 1)
            }
        }

        Swag.require(record != 0 and submit != 0)
        var pieces = 0_u32
        var lastEnd: f64
        for job in jobs where job.parent == record
        {
            Swag.require(job.thread != deviceThread, job.name)
            lastEnd = Math.max(lastEnd, job.endMs)
            pieces  += 1
        }

        Swag.require(pieces > 1)
        Swag.require(jobs[submit - 1].thread == deviceThread and jobs[submit - 1].startMs >= lastEnd)
    }

    Swag.require(renderer.enteredView.state == null and not renderer.activeView.isValid())
}

// Another shadow tolerance draws the virtual shadow pages of every view again, and the same one
// keeps them.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    let views    = [renderer.createView(), renderer.createView()]
    renderer.setMeshShadowLevelError(0)
    Swag.require(renderer.shadows.virtual.redrawAll)
    for view in views
    {
        let state = unwrap renderer.stateOf(view)
        Swag.require(state.shadows.virtual.redrawAll)
        state.shadows.virtual.redrawAll = false
    }

    renderer.setMeshShadowLevelError(0)
    for view in views
    {
        Swag.require(not renderer.stateOf(view)!.shadows.virtual.redrawAll)
    }
}

// Another scene cannot read the light the gather kept at the surfaces of the one it replaces.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene           = screenCube()
    expect renderer.upload(ref scene)
    let view   = renderer.createView()
    let screen = ref renderer.stateOf(view)!.screenSpace
    screen.surfaceCache = expect gpu.createBuffer({size: 64, usage: .Storage}, [])
    screen.surfaceEntry = expect gpu.createBufferDescriptor(screen.surfaceCache, 0, 0)
    screen.surfaceFrame = 7
    expect renderer.upload(ref scene)
    Swag.require(not screen.surfaceCache.isValid() and
                 not screen.surfaceEntry.isValid() and
                 screen.surfaceFrame == 0)
}

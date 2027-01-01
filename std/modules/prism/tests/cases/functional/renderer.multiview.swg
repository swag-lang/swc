#global private

using Core, Core.Math

// The cull job must use the world after preparation, not the size it had when
// scheduled: both a large world emptied there and a fresh placement are valid.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var handles: Array!{InstanceHandle}
    for _ in RenderWorld.CullBatch * 2
    {
        handles.add(world.add(0, Matrix4x4.createIdentity()))
    }

    var camera: OrbitCamera
    camera.fit(world.bounds())
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let request = RenderView{camera: camera, target: target, settings: settings}
    renderer.settings = settings
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.viewState.culling.batches.isEmpty())
    expect renderer.renderPrepared(ref world, func|ref world, ref handles|(_: Threading.TaskJob) fail
    {
        for handle in handles.toSlice().reversed()
        {
            world.remove(handle)
        }
    }, request)
    Swag.require(world.slotCount() == 0 and renderer.viewState.culling.batches.capacity == 0)

    expect renderer.renderPrepared(ref world, func|ref world|(_: Threading.TaskJob) fail
    {
        discard world.add(0, Matrix4x4.createIdentity())
    }, request)
    Swag.require(world.slotCount() == 1 and renderer.recordedDraws.items.count == 1)
}

// CPU and GPU culling views both release their per-view staging when a later
// batch sees an empty world, even if one of the views now hides its surfaces.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    for _ in RenderWorld.CullBatch * 2
    {
        discard world.add(0, Matrix4x4.createIdentity())
    }

    var camera: OrbitCamera
    camera.fit(world.bounds())
    let first = expect gpu.createTarget({width: 16, height: 16})
    let second = expect gpu.createTarget({width: 16, height: 16})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    let cpu = RenderSettings{neutralLighting: true, samples: 1}
    var accelerated = cpu
    accelerated.gpuCulling = true
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: first, settings: accelerated},
        {view: renderer.createView(), camera: camera, target: second, settings: cpu}]
    expect renderer.renderViews(ref world, views)
    let gpuView = unwrap renderer.stateOf(views[0].view)
    let cpuView = unwrap renderer.stateOf(views[1].view)
    Swag.require(gpuView.culling.cpuSlots.position.capacity >= world.slotCount())
    Swag.require(not cpuView.culling.batches.isEmpty() and cpuView.culling.batches[0].capacity != 0)

    // Seed two frame slots of each view as a mesh-shader frame would, including page
    // descriptors. The counters accumulate across worlds and must survive the empty one.
    let page = expect gpu.createBuffer({size: 64, usage: .Storage}, [])
    defer gpu.destroyBuffer(page)
    for view in [gpuView, cpuView]
    {
        for slot in 2_u32
        {
            let records = expect view.meshClusters.begin(gpu, slot, 512)
            Swag.require(records.count == 512)
            discard expect view.meshClusters.pageEntry(gpu, slot, page)
        }
    }
    let gpuCounter = gpuView.meshClusters.counters
    let cpuCounter = cpuView.meshClusters.counters
    Swag.require(gpuCounter.isValid() and cpuCounter.isValid())

    world.clear()
    views[0].settings = cpu
    views[1].settings.hideSurfaces = true
    expect renderer.renderViews(ref world, views)
    Swag.require(gpuView.culling.cpuSlots.position.capacity == 0 and gpuView.culling.batches.capacity == 0)
    Swag.require(cpuView.culling.cpuSlots.position.capacity == 0 and cpuView.culling.batches.capacity == 0)
    Swag.require(gpuView.drawItems.capacity == 0 and cpuView.drawItems.capacity == 0)
    Swag.require(gpuView.meshClusters.buffers.capacity == 0 and cpuView.meshClusters.buffers.capacity == 0)
    Swag.require(gpuView.meshClusters.counters == gpuCounter and cpuView.meshClusters.counters == cpuCounter)

    world.extract(ref scene)
    discard world.add(0, Matrix4x4.createIdentity())
    views[0].settings = accelerated
    views[1].settings = cpu
    expect renderer.renderViews(ref world, views)
    Swag.require(gpuView.culling.cpuSlots.position.count == 1 and cpuView.drawItems.count == 1)
}

// A batch retains the culling mirror if any view needs GPU culling, independent of
// view order. A later CPU-only batch can discard it and a GPU view can build it again.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let first = expect gpu.createTarget({width: 32, height: 24})
    let second = expect gpu.createTarget({width: 32, height: 24})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    let cpu = RenderSettings{neutralLighting: true, samples: 1}
    var accelerated = cpu
    accelerated.gpuCulling = true
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: first, settings: cpu},
        {view: renderer.createView(), camera: camera, target: second, settings: accelerated}]
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.drawTable().cullMirror and renderer.drawTable().cullRecords.count == world.slotCount())

    views[1].settings = cpu
    expect renderer.renderViews(ref world, views)
    Swag.require(not renderer.drawTable().cullMirror and renderer.drawTable().cullRecords.capacity == 0)
    views[0].settings = accelerated
    expect renderer.renderViews(ref world, views)
    Swag.require(renderer.drawTable().cullMirror and renderer.drawTable().cullRecords.count == world.slotCount())
}

// Each logical view keeps its learned recording costs and tuning samples.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    // Give this small recording-device fixture a tunable split independent of CPU speed.
    renderer.graph.balance.minPartTicks = 1
    var scene = screenCube()
    let primitive = scene.meshes[0].primitives[0]
    // Distinct primitives give both views enough recording items to train the tuner.
    for _ in 1 until 2 * GraphBalance.MinItems
    {
        scene.meshes[0].primitives.add(primitive)
    }

    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let mainTarget = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(mainTarget)
    let mapTarget = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(mapTarget)
    let settings = RenderSettings{neutralLighting: true, samples: 1, drawsPerList: 1}
    let views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: mainTarget, settings: settings},
        {view: renderer.createView(), camera: camera, target: mapTarget, settings: settings}]
    let standaloneFrames = renderer.graph.balance.tuner.frames
    let standaloneCosts = renderer.graph.balance.costs.count

    for _ in 4
    {
        expect renderer.renderViews(ref world, views[until 1])
    }

    let main = unwrap renderer.stateOf(views[0].view)
    let map  = unwrap renderer.stateOf(views[1].view)
    let mainFrames = main.recordingHistory.tuner.frames
    Swag.require(mainFrames != 0 and map.recordingHistory.tuner.frames == 0)
    Swag.require(not main.recordingHistory.costs.isEmpty() and map.recordingHistory.costs.isEmpty())
    let mainCostFrames = main.recordingHistory.costs[0].frames
    Swag.require(mainCostFrames >= 2)

    expect renderer.renderViews(ref world, views[1 until])
    Swag.require(not map.recordingHistory.costs.isEmpty() and not map.recordingHistory.costs[0].known)
    for _ in 3
    {
        expect renderer.renderViews(ref world, views[1 until])
    }

    Swag.require(main.recordingHistory.tuner.frames == mainFrames and map.recordingHistory.tuner.frames != 0)
    Swag.require(main.recordingHistory.costs[0].frames == mainCostFrames and map.recordingHistory.costs[0].known)
    Swag.require(renderer.graph.balance.tuner.frames == standaloneFrames and renderer.graph.balance.costs.count == standaloneCosts)
}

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

    let duplicated: [2] ViewTexture = [firstInputs[0], secondInputs[0]]
    views[1].textures = duplicated
    let submitted = device.submissions.count
    requireError(try renderer.renderViews(ref world, views), Errors.BadParameterError, message: "a view binds each material slot at most once")
    Swag.require(device.submissions.count == submitted)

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

    // A changed render world may contain identical slot generations and render sizes.
    var other: RenderWorld
    other.extract(ref scene)
    let instance = world.instanceOf(0)
    Swag.require(instance.slot == other.instanceOf(0).slot and instance.generation == other.instanceOf(0).generation)
    other.setTransform(other.instanceOf(0), Matrix4x4.createTranslation({0.1, 0, 0}))
    expect renderer.renderViews(ref other, views)
    Swag.require(not a.temporal.valid and not a.temporal.outputValid and not b.temporal.valid)
    expect renderer.renderViews(ref other, views)
    Swag.require(a.temporal.valid and b.temporal.valid)

    expect renderer.resetView(views[1].view)
    Swag.require(a.temporal.valid and not b.temporal.valid)
    let stale = views[0].view
    renderer.destroyView(stale)
    renderer.destroyView(stale)
    let replacement = renderer.createView()
    Swag.require(replacement.slot == stale.slot and replacement.generation != stale.generation)
    let before = device.submissions.count
    requireError(try renderer.renderViews(ref world, views))
    Swag.require(device.submissions.count == before)
    views[0].view = replacement
    let feedback: [1] ViewTexture = [{material: 0, target: second}]
    views[1].textures = feedback
    requireError(try renderer.renderViews(ref world, views))
    Swag.require(device.submissions.count == before)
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
    Threading.waitUntil("the near view receives a finer level", func|renderer = ref renderer, world = ref world, views = ref views, nearState, farState|()->bool
    {
        expect renderer.renderViews(world, deref views)
        return nearState.drawnTriangles > farState.drawnTriangles
    })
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

    Threading.waitUntil("the visible image receives its finest mip", func|renderer = ref renderer, world = ref world, views = ref views|()->bool
    {
        expect renderer.renderViews(world, deref views)
        return streamed(renderer, 0).stage == .Complete and streamed(renderer, 2).residentBytes > 0
    })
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
    Threading.waitUntil("the swapped views settle their mip targets", func|renderer = ref renderer, world = ref world, swapped = ref swapped, hidden, firstImage|()->bool
    {
        expect renderer.renderViews(world, deref swapped)
        return hidden.target == 0 and firstImage.target == firstImage.tailFirst
    })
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
    for _ in 5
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
    requireError(try renderer.renderViews(ref world, views), Errors.BadParameterError)
    Swag.require(right.threadId == 0)
    Swag.require(device.submissions.count == submissions)
    let skipped = unwrap renderer.views[views[1].view.slot - 1].state
    Swag.require(skipped.frameProfiler.recordCount.load() == skipped.frameProfiler.frameFirst)

    // The view whose draw failed gave its state back.
    Swag.require(renderer.enteredView.state == null and not renderer.activeView.isValid())
    left.failDraw = false
    expect renderer.renderViews(ref world, views)
    Swag.require(right.threadId == callerId)
}

// Only the successful prefix is usable when the next view fails during recording.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene           = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var settings: RenderSettings
    settings.samples = 1
    settings.screenSpace.enabled = true
    settings.screenSpace.antiAliasing.enabled = true

    let first = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    defer gpu.destroyTarget(first)
    let second = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    defer gpu.destroyTarget(second)
    let third = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    defer gpu.destroyTarget(third)
    let deadSource = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    gpu.destroyTarget(deadSource)
    let inputsA:         [1] ViewTexture    = [{material: 0, target: first}]
    let inputsB:         [1] ViewTexture    = [{material: 0, target: second}]
    let inputsC:         [1] ViewTexture    = [{material: 0, target: third}]
    let stale:           [1] ViewTexture    = [{material: 0, target: deadSource}]
    var failing = SlotOverlay{failDraw: true}
    var skipped:         SlotOverlay
    let failingOverlays: [1] IRenderOverlay = [ref failing]
    let skippedOverlays: [1] IRenderOverlay = [ref skipped]
    var views:           [3] RenderView     = [
        {view: renderer.createView(), camera: camera, target: first, settings: settings},
        {view: renderer.createView(), camera: camera, target: second, settings: settings, textures: inputsA, overlays: failingOverlays},
        {view: renderer.createView(), camera: camera, target: third, settings: settings, textures: inputsB, overlays: skippedOverlays}]
    var reports: [3] ViewSubmission
    expect renderer.renderViews(ref world, views[until 1])
    let before = device.batches.count

    requireError(try renderer.renderViews(ref world, views, reports[until 1]), Errors.BadParameterError)

    let secondView = views[1].view
    views[1].view = views[0].view
    requireError(try renderer.renderViews(ref world, views, reports), Errors.BadParameterError,
                 message: "each draw needs a distinct live view")
    views[1].view = secondView
    views[1].target = first
    requireError(try renderer.renderViews(ref world, views, reports), Errors.BadParameterError,
                 message: "each view needs a distinct destination target")
    views[1].target = second

    // The third output would close the two existing dependencies into a cycle.
    views[0].textures = inputsC
    requireError(try renderer.renderViews(ref world, views, reports), Errors.BadParameterError,
                 message: "view 1 reads the output of view 3 before it is produced")
    for report in reports
    {
        Swag.require(report.status == .Skipped and not report.serial)
    }

    Swag.require(device.batches.count == before)
    views[0].textures = []
    views[1].textures = inputsB
    requireError(try renderer.renderViews(ref world, views, reports), Errors.BadParameterError,
                 message: "view 2 reads the output of view 2 before it is produced")
    views[1].textures = stale
    requireError(try renderer.renderViews(ref world, views, reports))
    Swag.require(device.batches.count == before and reports[0].status == .Skipped)

    views[1].textures = inputsA
    requireError(try renderer.renderViews(ref world, views, reports), Errors.BadParameterError)
    Swag.require(reports[0].status == .Submitted and
                 reports[1].status == .Failed and
                 reports[2].status == .Skipped)
    let graphics = reports[0].tickets[cast(u32, QueueKind.Graphics)]
    var draw: SubmitTicket
    for ref batch in device.batches.toSlice()[before until]
    {
        for ref list in device.submissions.toSlice()[batch.first until batch.first + batch.count]
        {
            for command in list.commands where command.kind == .BeginPass
            {
                Swag.require(command.target.id != second.id and command.target.id != third.id)
                if command.target.id == first.id
                {
                    draw = batch.ticket
                }
            }
        }
    }

    Swag.require(draw.isValid() and graphics.queue == draw.queue and graphics.value >= draw.value)
    Swag.require(skipped.threadId == 0)
    for ticket in reports[1].tickets
    {
        Swag.require(not ticket.isValid(), "the overlay failed before the graph submitted")
    }

    let state = unwrap renderer.stateOf(views[0].view)
    Swag.require(state.temporal.valid)
    let snapshot = state.temporal.frameIndex
    failing.failDraw = false
    expect renderer.renderViews(ref world, views[1 until], reports[1 until])
    Swag.require(reports[1].status == .Submitted and reports[2].status == .Submitted and skipped.threadId != 0)
    Swag.require(state.temporal.valid and state.temporal.frameIndex == snapshot)

    // Reusing the output storage after a preflight error clears old tickets and results.
    views[1].textures = stale
    requireError(try renderer.renderViews(ref world, views, reports))
    for report in reports
    {
        Swag.require(report.status == .Skipped)
        for ticket in report.tickets
        {
            Swag.require(not ticket.isValid())
        }
    }
}

struct SubmissionPass {}

impl IRenderPass for SubmissionPass
{
    mtd impl record(_: *const RenderGraph, _: *CommandList, _: GraphItems) {}
}

// A device can accept compute work before rejecting the graphics batch of the same view.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let desc = BufferDesc{size: 256, usage: .Storage}
    let buffer = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(buffer)
    let graph = ref renderer.graph
    graph.begin()
    let intermediate = graph.createBuffer("intermediate", desc)
    let output = graph.importBuffer("output", buffer)
    let produce = graph.addPass("prepare", .Compute, .Compute)
    graph.write(produce, intermediate)
    let consume = graph.addPass("consume", .Compute)
    graph.read(consume, intermediate)
    graph.write(consume, output)

    var pass: SubmissionPass
    let recorders: [2] IRenderPass = [ref pass, ref pass]
    let pieces = expect renderer.beginViewExecution(recorders, null)
    graph.recordPieces(pieces, recorders)
    let before = device.batches.count
    device.submissionQuota = before + 1
    device.holdQueues = true
    var report = ViewSubmission{status: .Failed}
    requireError(try renderer.endViewExecution(recorders, submission: ref report), Swag.SystemError)
    Swag.require(device.batches.count == before + 1 and report.status == .Failed)
    let partial = report.tickets[cast(u32, QueueKind.Compute)]
    Swag.require(partial.isValid() and partial.queue == .Compute and partial.value == device.batches[before].ticket.value)
    Swag.require(not report.tickets[cast(u32, QueueKind.Graphics)].isValid())
    Swag.require(not gpu.isComplete(partial))
    expect report.waitForUses(gpu)
    Swag.require(gpu.isComplete(partial) and not (expect report.pollReady(gpu)))
}

struct RejectHostView {}

impl IRenderOverlay for RejectHostView
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        fail Swag.SystemError{"reject this accepted view"}
    }

    mtd impl release(_: IDevice) {}
}

// A host can observe each accepted draw through its report without asking for another frame.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var requests: [3] RenderView
    defer
    {
        for request in requests
        {
            renderer.destroyView(request.view)
            gpu.destroyTarget(request.target)
        }
    }

    for ref request, index in requests
    {
        deref request = {view: renderer.createView(), camera, target: expect gpu.createTarget({width: 16, height: 16}),
                         settings: {samples: 1, screenSpace: {enabled: true, antiAliasing: {enabled: true}}}}
        request.camera.yaw = Angle.fromDegrees(cast(f32, index) * 35)
    }

    requests[0].simulationTick = {value: 0, known: true}
    requests[2].simulationTick = {value: 17, known: true}
    var reports: [3] ViewSubmission
    device.holdQueues = true
    expect renderer.renderViews(ref world, requests, reports)
    for report, index in reports
    {
        Swag.require(report.status == .Submitted and report.serial == index + 1)
        Swag.require(report.simulationTick.known == requests[index].simulationTick.known and
                     report.simulationTick.value == requests[index].simulationTick.value)
        Swag.require((unwrap renderer.frameStats(requests[index].view)).submissionSerial == 0)
    }

    let firstTickets = reports[0].tickets
    let lastTickets  = reports[2].tickets
    let prefix  = unwrap renderer.stateOf(requests[0].view)
    let failed  = unwrap renderer.stateOf(requests[1].view)
    let skipped = unwrap renderer.stateOf(requests[2].view)
    let prefixProjection = prefix.temporal.viewProjection.m[0, 0]
    let lastProjection   = skipped.temporal.viewProjection.m[0, 0]
    let lastFrame        = skipped.temporal.frameIndex
    Swag.require(prefix.temporal.finished and failed.temporal.finished and skipped.temporal.finished)
    Swag.require(prefixProjection != lastProjection)
    let last = ref reports[2]
    Swag.require(not (expect last.pollReady(gpu)))
    expect last.waitForUses(gpu)
    Swag.require(expect last.pollReady(gpu))

    let target = requests[2].target
    requests[2].target = requests[1].target
    let batches = device.batches.count
    requireError(try renderer.renderViews(ref world, requests, reports), Errors.BadParameterError)
    for report in reports
    {
        Swag.require(report.status == .Skipped and report.serial == 0 and not report.simulationTick.known)
    }

    Swag.require(device.batches.count == batches)
    requests[2].target = target

    var reject: RejectHostView
    let overlays: [1] IRenderOverlay = [ref reject]
    requests[1].overlays   = overlays
    requests[0].camera.yaw = Angle.fromDegrees(15)
    requests[2].camera.yaw = Angle.fromDegrees(85)
    requests[0].simulationTick = {value: 21, known: true}
    requests[1].simulationTick = {value: 22, known: true}
    requests[2].simulationTick = {value: 23, known: true}
    requireError(try renderer.renderViews(ref world, requests, reports), Swag.SystemError)
    Swag.require(reports[0].status == .Submitted and reports[0].serial == 4 and reports[0].simulationTick.value == 21)
    let completed = unwrap renderer.frameStats(requests[0].view)
    Swag.require(completed.gpuTimed and completed.submissionSerial == 1)
    Swag.require(completed.simulationTick.known and completed.simulationTick.value == 0)
    for ticket, queue in completed.tickets
    {
        Swag.require(ticket == firstTickets[queue])
    }
    Swag.require(reports[1].status == .Failed and reports[1].serial == 5 and reports[1].simulationTick.value == 22)
    Swag.require(reports[2].status == .Skipped and reports[2].serial == 0 and not reports[2].simulationTick.known)
    Swag.require(not (expect reports[1].pollReady(gpu)) and not (expect reports[2].pollReady(gpu)))
    Swag.require(prefix.temporal.finished and prefix.temporal.valid and
                 prefix.temporal.previousViewProjection.m[0, 0] == prefixProjection and
                 prefix.temporal.viewProjection.m[0, 0] != prefixProjection)
    let prefixFrame = prefix.temporal.frameIndex
    Swag.require(not failed.temporal.finished and not failed.temporal.valid)
    Swag.require(skipped.temporal.finished and skipped.temporal.frameIndex == lastFrame)
    Swag.require(skipped.temporal.viewProjection.m[0, 0] == lastProjection)

    expect renderer.renderViews(ref world, requests[2 until 3], reports[2 until 3])
    Swag.require(reports[2].status == .Submitted and reports[2].serial == 6)
    let resumed = unwrap renderer.frameStats(requests[2].view)
    Swag.require(resumed.submissionSerial == 3 and resumed.simulationTick.known and resumed.simulationTick.value == 17)
    for ticket, queue in resumed.tickets
    {
        Swag.require(ticket == lastTickets[queue])
    }
    expect reports[2].waitForUses(gpu)
    Swag.require(expect reports[2].pollReady(gpu))
    Swag.require(skipped.temporal.finished and skipped.temporal.valid and skipped.temporal.frameIndex == lastFrame + 1)
    Swag.require(skipped.temporal.previousViewProjection.m[0, 0] == lastProjection and
                 skipped.temporal.viewProjection.m[0, 0] != lastProjection)

    requests[1].overlays   = []
    requests[1].camera.yaw = Angle.fromDegrees(45)
    expect renderer.renderViews(ref world, requests[1 until 2], reports[1 until 2])
    Swag.require(reports[1].status == .Submitted and reports[1].serial == 7)
    Swag.require(failed.temporal.finished and not failed.temporal.valid and not failed.temporal.outputValid)
    Swag.require(failed.temporal.previousViewProjection.m[0, 0] == failed.temporal.viewProjection.m[0, 0])
    expect reports[1].waitForUses(gpu)
    Swag.require(expect reports[1].pollReady(gpu))
    Swag.require(prefix.temporal.finished and prefix.temporal.frameIndex == prefixFrame)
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
    for _ in 2
    {
        expect renderer.renderViews(ref world, views)
    }

    for request in views
    {
        let state  = unwrap renderer.views[request.view.slot - 1].state
        let jobs   = state.frameProfiler.frameStats().jobs
        var record = 0_u32
        var submit = 0_u32
        var cameraSetup, cull, enter, batch: JobTiming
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
            else if job.name == "camera setup"
            {
                cameraSetup = job
            }
            else if job.name == "cull" and not job.parent
            {
                cull = job
            }
            else if job.name == "enter view"
            {
                enter = job
            }
            else if job.name == "prepare view batch"
            {
                batch = job
            }
        }

        Swag.require(cameraSetup.name.count and cull.name.count and enter.name.count)
        Swag.require(cameraSetup.endMs <= cull.startMs and cull.endMs <= enter.startMs)
        Swag.require(enter.thread == deviceThread)
        if request.view == views[0].view
        {
            Swag.require(batch.name.count and batch.endMs <= enter.startMs)
        }
        else
        {
            Swag.require(not batch.name.count)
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

#global private

using Core, Core.Math

// A sparse capture follows the active count. A catalog change during a partial capture
// restarts it, and equal priorities still rank by stable primitive index.
#test
{
    var scheduler: StreamingScheduler
    scheduler.executor.start()
    defer scheduler.executor.close()
    let streaming = MeshStreaming.create(null, false, ref scheduler)
    defer MeshStreaming.close(streaming)
    let planner = unwrap streaming.planner
    planner.frameMeshes = 256
    streaming.meshes.resize(1024)

    func activate(streaming: *MeshStreaming, index: u32)
    {
        let mesh = ref streaming.meshes[index]
        mesh.stage    = .Levels
        mesh.proxy    = 1
        mesh.resident = 1
        mesh.seen     = true
        mesh.scale    = 4
        mesh.coverage = 0.25
        mesh.levels.add(StreamedMeshLevel{bytes: 8})
        mesh.levels.add(StreamedMeshLevel{bytes: 8, error: 1})
        streaming.active.add(index)
    }

    for index in 960_u32 until 1024
    {
        activate(streaming, index)
    }

    planner.capture(streaming, 8 * 65, {})
    Swag.require(planner.running)
    planner.work.wait()
    Swag.require(planner.entries.count == 64 and planner.entries[0].index == 960)
    planner.clearPlan()

    for index in 1_u32 until 258
    {
        activate(streaming, index)
    }

    planner.capture(streaming, 8 * 322, {})
    Swag.require(not planner.running and planner.input == 256)
    streaming.active.remove(960)
    activate(streaming, 0)
    planner.capture(streaming, 8 * 322, {})
    Swag.require(not planner.running and planner.input == 256)
    planner.capture(streaming, 8 * 322, {})
    Swag.require(planner.running)
    planner.work.wait()

    Swag.require(planner.entries.count == streaming.active.items.count)
    Swag.require(planner.entries[0].index == 0 and planner.entries[0].target == 0)
    var previous = 0_u32
    for entry, index in planner.entries where index > 0
    {
        Swag.require(entry.index > previous and entry.index != 960 and entry.target == 1)
        previous = entry.index
    }
}

enum ClassicPolicyEdit
{
    DeviceBudget
    ViewTolerance
    ShadowTolerance
}

// A slow frame stretches the time slices of streaming, which are shares of the target frame.
#test
{
    Swag.require(StreamingFrameBudget.paceOf(0, 16) == 1 and StreamingFrameBudget.paceOf(8, 16) == 1)
    Swag.require(StreamingFrameBudget.paceOf(160, 16) == 10)
    Swag.require(StreamingFrameBudget.paceOf(16_000, 16) == 1000)
    Swag.require(StreamingFrameBudget.paceOf(Swag.F64.Inf, 16) == 1)

    var streaming: MeshStreaming
    Swag.require(streaming.slice(750) == 750)
    streaming.pace = 10
    Swag.require(streaming.slice(750) == 7_500)
}

// A level that fills whole frames leaves a part of each to the cluster pages, and a slow frame
// writes as many more bytes as it lasts longer.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var streaming: MeshStreaming
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.setMeshUploadBudget(1_000_000)
    renderer.meshStreaming = ref streaming
    defer renderer.meshStreaming = null

    Swag.require(renderer.meshUploadRoom(1_000_000) == 0)
    Swag.require(renderer.meshUploadRoom(renderer.meshPageSpent(1_000_000)) == 250_000)
    Swag.require(renderer.meshPageSpent(10) == 10)
    streaming.pace = 2
    Swag.require(renderer.meshUploadRoom(1) == 1_999_999)
    streaming.pace = 30
    Swag.require(renderer.meshUploadRoom(1) == 29_999_999)
}

// Before the root of a hierarchy is resident, every instance of its primitive asks for the root
// and nothing else, even when a classic level could draw the entire object.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let streaming = MeshStreaming.create(null, false)
    renderer.meshStreaming = streaming
    defer
    {
        renderer.meshStreaming = null
        MeshStreaming.close(streaming)
    }

    var pack: Streaming.Pack.Source
    renderer.materials.resize(1)
    renderer.primitives.resize(1)
    streaming.levelError = 1
    streaming.meshes.resize(1)
    let mesh = ref streaming.meshes[0]
    mesh.stage    = .Levels
    mesh.priority = 1
    mesh.pack     = ref pack
    defer mesh.pack = null
    mesh.levels.add(StreamedMeshLevel{bytes: 8, error: 0.5, indexCount: 90})
    mesh.clusters.groups.add({childCount: 1})
    mesh.clusters.groups.add({firstChild: 1, childCount: 2, poolBytes: 64})
    mesh.clusters.clusters.add({source: MeshPageCook.NoGroup, group: 0})
    mesh.clusters.clusters.add({source: 0, group: 1, indexCount: 45, bounds: {{-3, -1, -1}, {-2, 1, 1}}})
    mesh.clusters.clusters.add({source: MeshPageCook.NoGroup, group: 1, indexCount: 45, bounds: {{2, -1, -1}, {3, 1, 1}}})

    let item: DrawItem
    streaming.resetClusterDemand()
    Swag.require(renderer.demandClusterRoot(item, 0) and streaming.clusterDemand.count == 2)
    for _ in 3
    {
        Swag.require(renderer.demandClusterRoot(item, 0))
    }

    Swag.require(streaming.clusterDemand.count == 2)
    Swag.require(streaming.clusterDemand[0].cluster == 1 and streaming.clusterDemand[1].cluster == 2)

    let dag = ref mesh.clusters
    Swag.require(not dag.isGroupResident(1))
    // Both instances need more than the coarsest level. With no root they make
    // the same request, but both still contribute to the visible area.
    streaming.resetClusterDemand()
    streaming.hasClusters = true
    streaming.byPrimitive.add(0)
    var world: RenderWorld
    world.meshBoxes.add({})
    discard world.add(0, Matrix4x4.createIdentity())
    discard world.add(0, Matrix4x4.createIdentity())
    let items: [2] DrawItem = [{instance: 0}, {instance: 1}]
    let measures: [2] DrawMeasure = [{4, 0.25, true}, {5, 0.5, true}]
    let before = renderer.gpuCulling.cpuClusterDraws
    renderer.measureMeshDemand(ref world, items, measures, Matrix4x4.createIdentity(), {}, 1, 1)
    Swag.require(renderer.gpuCulling.cpuClusterDraws - before == 1)
    Swag.require(mesh.coverage == 0.75 and mesh.seen and streaming.clusterDemand.count == 2)

    dag.clusters[1].resident = true
    Swag.require(not dag.isGroupResident(1))
    mesh.clustersFailed = true
    Swag.require(not renderer.demandClusterRoot(item, 0))
}

// Camera demand visits the meshes touched by any view or GPU feedback, including base-only
// feedback, and can replay a CPU sample after a delayed GPU sample without keeping stale demand.
#test
{
    let streaming = MeshStreaming.create(null, false)
    defer MeshStreaming.close(streaming)
    const Meshes = 1024_u32
    streaming.meshes.resize(Meshes)
    for index in Meshes
    {
        streaming.active.add(index)
        streaming.byPrimitive.add(index)
        streaming.meshes[index].whole = true
    }

    streaming.addInstanceDemand(100, {scale: 4, coverage: 0.2}, 1, false)
    streaming.addInstanceDemand(100, {scale: 6, coverage: 0.3}, 1, false)
    streaming.addInstanceDemand(900, {scale: 2, coverage: 0.1}, 1, false)
    streaming.noteCameraBase(7, true)
    Swag.require(streaming.cameraTouched.count == 3 and streaming.meshes[100].scale == 6 and streaming.meshes[100].coverage == 0.5)
    streaming.resetCameraDemand()
    Swag.require(streaming.visible == 2 and streaming.missing == 0 and streaming.cameraTouched.isEmpty())
    Swag.require(not streaming.meshes[100].seen and not streaming.meshes[900].seen and not streaming.meshes[7].cameraPageDrawn)

    streaming.addInstanceDemand(100, {scale: 3, coverage: 0.5}, 1, false)
    streaming.noteCameraBase(7, true)
    var planner: MeshPlanner
    planner.cameraDemand.add({mesh: 900, scale: 8, coverage: 0.25})
    streaming.restoreCameraDemand(ref planner)
    Swag.require(not streaming.meshes[100].seen and streaming.meshes[900].seen and streaming.meshes[900].scale == 8)
    Swag.require(streaming.meshes[7].cameraPageDrawn)
    streaming.resetCameraDemand()
    Swag.require(streaming.visible == 1 and not streaming.meshes[7].cameraPageDrawn)

    // A retired mesh is ignored at reset. Reactivating it with old feedback schedules that
    // feedback for the next reset, just as the dense active scan did.
    streaming.addInstanceDemand(100, {scale: 1, coverage: 0.25}, 1, false)
    streaming.active.remove(100)
    streaming.resetCameraDemand()
    Swag.require(streaming.visible == 0 and streaming.meshes[100].seen and not streaming.meshes[100].cameraTouched)
    streaming.active.add(100)
    streaming.touchCameraDemand(100)
    streaming.resetCameraDemand()
    Swag.require(streaming.visible == 1 and not streaming.meshes[100].seen)

    streaming.noteCameraBase(7, true)
    streaming.clear()
    Swag.require(streaming.cameraTouched.isEmpty() and streaming.meshes.isEmpty())
}

// The roots of the visible hierarchies keep their room beside finer levels that would fill the
// budget, which never gives them more than half of it.
#test
{
    let levels = [MeshPlanLevel{bytes: 60}, {bytes: 10, error: 1}]
    var meshes = [MeshPlanEntry{levels: levels, count: 2, stage: .Levels, seen: true, proxy: 1, resident: 1, scale: 4, coverage: 0.25, priority: 1},
                  {levels: levels, count: 2, stage: .Levels, seen: true, proxy: 1, resident: 1, scale: 4, coverage: 0.25, priority: 1}]
    var planner: MeshPlanScratch
    let active = [0_u32, 1]
    Swag.require(planner.planMeshes!{MeshPlanEntry}(meshes, active, 140, 0, 1, 1) == 0)
    Swag.require(planner.needed == 20)
    Swag.require(meshes[0].target == 0 and meshes[1].target == 0)

    meshes[1].rootBytes = 30
    Swag.require(planner.planMeshes!{MeshPlanEntry}(meshes, active, 140, 0, 1, 1) == 60)
    Swag.require(meshes[0].target == 0 and meshes[1].target == 1)

    meshes[1].rootBytes = 1_000
    Swag.require(planner.planMeshes!{MeshPlanEntry}(meshes, active, 160, 0, 1, 1) == 80)

    // Small roots still leave the clusters their share: a quarter of 140 bytes keeps a level of 60
    // out, though it would fit beside the root alone.
    meshes[1].rootBytes = 1
    Swag.require(planner.planMeshes!{MeshPlanEntry}(meshes, active, 140, 0, 1, 1) == 60)
    Swag.require(meshes[0].target == 0 and meshes[1].target == 1)

    // A hierarchy that needs no finer level leaves the room free.
    meshes[1].seen = false
    Swag.require(planner.planMeshes!{MeshPlanEntry}(meshes, active, 140, 0, 1, 1) == 60)

    // Without any feedback of the view, resident levels do not take the share of the clusters.
    for ref mesh in meshes
    {
        mesh.seen     = false
        mesh.resident = 0
    }

    Swag.require(planner.planMeshes!{MeshPlanEntry}(meshes, active, 140, 0, 1, 1) >= 140 / MeshPlanScratch.ClusterShare)
}

// The device budget moves at almost every frame of a large load. A plan serves the budgets near
// its own, and hands on only the free bytes they keep.
#test
{
    let made = MeshPlanPolicy{1_100, 100, 1, 1}
    Swag.require(made.serves(made) and made.remaining(400, made) == 400)
    Swag.require(made.serves({1_000, 100, 1, 1}) and made.remaining(400, {1_000, 100, 1, 1}) == 300)
    Swag.require(made.serves({1_200, 100, 1, 1}) and made.remaining(400, {1_200, 100, 1, 1}) == 400)
    Swag.require(made.remaining(50, {1_000, 100, 1, 1}) == 0)

    // Geometry drawn whole moves with the budget and leaves the detail as it was.
    Swag.require(made.serves({5_000, 4_000, 1, 1}) and made.remaining(400, {5_000, 4_000, 1, 1}) == 400)

    Swag.require(not made.serves({800, 100, 1, 1}) and not made.serves({1_400, 100, 1, 1}))
    Swag.require(not made.serves({0, 0, 1, 1}))
    Swag.require(not made.serves({1_100, 100, 2, 1}) and not made.serves({1_100, 100, 1, 2}))
}

// A change between publication batches makes the rest of the eviction plan obsolete.
#test
{
    const Meshes = 130_u32
    const LevelBytes = 8_u64
    for edit in [ClassicPolicyEdit.DeviceBudget, .ViewTolerance, .ShadowTolerance]
    {
        var scheduler: StreamingScheduler
        scheduler.executor.start()
        defer scheduler.executor.close()
        let streaming = MeshStreaming.create(null, false, ref scheduler)
        defer MeshStreaming.close(streaming)
        streaming.untimed = true
        let planner = unwrap streaming.planner
        var device: RecordingDevice
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        renderer.primitives.resize(Meshes)
        renderer.meshLevels.resize(2 * Meshes)
        renderer.meshLevelBytes = 2 * Meshes * LevelBytes
        streaming.meshes.resize(Meshes)
        streaming.clusterBudget = 17

        func applyBudget(renderer: *Renderer, bytes: u64)
        {
            var sample: DeviceMemory
            sample.heapCount = 1
            sample.heaps[0] = {size: bytes, budget: bytes, deviceLocal: true}
            renderer.applyDeviceMemory(sample, settle: false)
        }

        applyBudget(ref renderer, edit == .DeviceBudget ? 3_000 : 12_288)
        streaming.levelError  = edit == .ViewTolerance ? 100 : 1
        streaming.shadowError = edit == .ShadowTolerance ? 100 : 1
        for index in Meshes
        {
            let mesh = ref streaming.meshes[index]
            mesh.primitive   = index
            mesh.stage       = .Resident
            mesh.limitedCook = true
            mesh.seen        = true
            mesh.scale       = edit == .ShadowTolerance ? 0 : 1
            mesh.shadow      = edit == .ShadowTolerance ? 1 : 0
            mesh.coverage    = 0.25
            mesh.proxy       = 1
            mesh.recentLevels.update(1)
            mesh.drawn       = 1
            mesh.resident    = 0
            mesh.levels.add(StreamedMeshLevel{bytes: LevelBytes})
            mesh.levels.add(StreamedMeshLevel{bytes: LevelBytes, error: 2})
            streaming.active.add(index)
            renderer.primitives[index] = {levelFirst: index * 2, levelCount: 2}
            for level in 2
            {
                let buffer = expect gpu.createBuffer({size: LevelBytes, usage: .Vertex}, [])
                renderer.meshLevels[index * 2 + level] = {vertices: buffer, bytes: LevelBytes, indexCount: 3}
            }
        }

        Swag.require(not renderer.prepareMeshUploads(streaming, false))
        planner.work.wait()
        Swag.require(planner.entries.count == Meshes and planner.entries[Meshes - 1].target == 1)
        planner.frameMeshes = 128
        Swag.require(not renderer.prepareMeshUploads(streaming, false))
        Swag.require(planner.output == 128 and streaming.meshes[127].resident == 1 and streaming.meshes[128].resident == 0)
        Swag.require(streaming.clusterBudget == 17)

        switch #complete edit
        {
        case .DeviceBudget:     applyBudget(ref renderer, 12_288)
        case .ViewTolerance:    streaming.levelError = 1
        case .ShadowTolerance:  streaming.shadowError = 1
        }
        Swag.require(not renderer.meshBudgetPending)
        planner.frameMeshes = 256
        let before = renderer.meshLevelBytes
        let published = renderer.prepareMeshUploads(streaming, false)
        Console.printf("classic policy: % change, mesh bytes % to %, old allowance published %\n",
                       edit, before, renderer.meshLevelBytes, published)
        Swag.require(not published and planner.hasPendingResidency(streaming, renderer.meshPlanBudget()))
        Swag.require(renderer.meshLevelBytes == before and streaming.clusterBudget == 17)
        Swag.require(streaming.meshes[128].resident == 0 and streaming.meshes[129].resident == 0)

        planner.work.wait()
        planner.frameMeshes = 128
        Swag.require(not renderer.prepareMeshUploads(streaming, false))
        Swag.require(renderer.prepareMeshUploads(streaming, false))
        Swag.require(planner.appliedPolicy.matches(MeshPlanPolicy.capture(streaming, renderer.meshPlanBudget())))
        Swag.require(streaming.clusterBudget == renderer.meshMemoryBudget - 2 * Meshes * LevelBytes)
        Swag.require(renderer.meshLevelBytes == before)
    }
}

// Each recently needed classic level has its own retention window. Tightening the memory
// budget can still remove a recent level, and the window alone never requests it again.
#test
{
    const LevelBytes = 1024_u64
    const LastFine = MeshStreaming.RetainedPlans
    const Intermediate = LastFine - 10
    const LastIntermediate = Intermediate + MeshStreaming.RetainedPlans
    let levels: [4] MeshPlanLevel = [{bytes: LevelBytes}, {bytes: LevelBytes}, {bytes: LevelBytes}, {bytes: LevelBytes}]
    let active = [0_u32]
    var planner: MeshPlanScratch
    for pressure in [false, true]
    {
        var entries: [1] MeshPlanEntry = [{levels: levels, stage: .Levels, seen: true, proxy: 3, priority: 1}]
        let mesh = ref entries[0]
        for plan in LastIntermediate + 2
        {
            mesh.drawn = plan == 0 ? 0 : plan == Intermediate ? 1 : 2
            let trim = pressure and plan == LastFine + 2
            discard planner.planMeshes!{MeshPlanEntry}(entries, active, trim ? 2 * LevelBytes : 4 * LevelBytes, 0, 1, 1)
            if plan <= LastFine
            {
                Swag.require(mesh.target == 0, "the finest level expired before the retention window ended")
            }
            else if plan <= LastIntermediate and (not pressure or plan == LastFine + 1)
            {
                Swag.require(mesh.target == 1, "the intermediate level expired with the older finest level")
            }
            else
            {
                Swag.require(mesh.target == 2, "expiration or pressure did not release the intermediate level")
            }

            mesh.resident = mesh.target
        }
    }
}

// A requested level that cannot fit leaves room for a recent resident level.
// If the requested level does fit, it takes precedence over that retained level.
#test
{
    var large:  [2] MeshPlanLevel = [{bytes: 12}, {bytes: 4, error: 2}]
    let small:  [2] MeshPlanLevel = [{bytes: 2}, {bytes: 4, error: 2}]
    var meshes: [2] MeshPlanEntry = [
        {stage: .Levels, seen: true, proxy: 1, resident: 1, drawn: 1, scale: 1,    priority: 1},
        {stage: .Levels, seen: true, proxy: 1, resident: 0, drawn: 1, scale: 0.25, priority: 1}]
    meshes[0].levels = large
    meshes[1].levels = small
    meshes[0].recentLevels.update(1)
    meshes[1].recentLevels.update(0)
    var scratch: MeshPlanScratch

    let available = scratch.planMeshes!{MeshPlanEntry}(meshes, [0_u32, 1], 16, 0, 1, 1)
    Swag.require(available == 6 and meshes[0].target == 1 and meshes[1].target == 0)
    Swag.require(meshes[1].needed == 1 and meshes[1].recentLevels.remaining[0] == MeshStreaming.RetainedPlans)

    large[0].bytes = 8
    let used = scratch.planMeshes!{MeshPlanEntry}(meshes, [0_u32, 1], 16, 0, 1, 1)
    Swag.require(used == 0 and meshes[0].target == 0 and meshes[1].target == 1)

    large[0].bytes = 12
    meshes[1].recentLevels.remaining[0] = 1
    let expired = scratch.planMeshes!{MeshPlanEntry}(meshes, [0_u32, 1], 16, 0, 1, 1)
    Swag.require(expired == 8 and meshes[0].target == 1 and meshes[1].target == 1)

    meshes[1].recentLevels.update(0)
    meshes[1].resident = 1
    let missing = scratch.planMeshes!{MeshPlanEntry}(meshes, [0_u32, 1], 16, 0, 1, 1)
    Swag.require(missing == 8 and meshes[1].target == 1)
}

// A root without classic geometry covers the primitive only when each camera that
// needs it can draw from its pages.
#test
{
    let streaming = MeshStreaming.create(null, false)
    defer MeshStreaming.close(streaming)
    streaming.meshes.resize(1)
    streaming.active.add(0)
    streaming.byPrimitive.add(0)
    streaming.clusterRevision = 1
    let mesh = ref streaming.meshes[0]
    mesh.levels.add(StreamedMeshLevel{bytes: 32})
    mesh.resident = 1
    mesh.clusters.groups.add(MeshClusterGroup{childCount: 1})
    var tables = ClusterCutTables{revision: 1}
    tables.meshes.add(ClusterCutMesh{groupCount: 1})
    tables.residencyWords.add(1)

    Swag.require(streaming.hasDrawableBase(0, ref tables))
    mesh.seen = true
    streaming.touchCameraDemand(0)
    streaming.resetCameraDemand()
    Swag.require(streaming.visible == 1 and streaming.missing == 1)

    mesh.seen = true
    streaming.noteCameraBase(0, true)
    streaming.noteCameraBase(0, false)
    Swag.require(not streaming.hasDrawableBase(0, ref tables))
    streaming.resetCameraDemand()
    Swag.require(streaming.visible == 1 and streaming.missing == 1)

    mesh.seen = true
    streaming.noteCameraBase(0, true)
    streaming.resetCameraDemand()
    Swag.require(streaming.visible == 1 and streaming.missing == 0)

    tables.residencyWords[0] = 0
    Swag.require(not streaming.hasDrawableBase(0, ref tables))
    tables.residencyWords[0] = 1
    streaming.clusterRevision += 1
    Swag.require(not streaming.hasDrawableBase(0, ref tables))
}

// Eager geometry and the streamed base share the budget. A refinement that cannot
// coexist with them releases its ready request while a fitting refinement stays planned.
#test
{
    var scene = texturedSquare({})
    scene.materials[0].setTexture(.BaseColor, {})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    let eager     = renderer.meshStreamingStats().residentBytes
    let baseBytes = eager / 4
    Swag.require(baseBytes > 0)
    renderer.setMeshMemoryBudget(eager + 2 * baseBytes)

    let streaming = MeshStreaming.create(null, false)
    defer MeshStreaming.close(streaming)
    streaming.meshes.resize(1)
    streaming.active.add(0)
    let mesh = ref streaming.meshes[0]
    mesh.stage    = .Levels
    mesh.proxy    = 1
    mesh.resident = 1
    mesh.seen     = true
    mesh.scale    = 4
    mesh.coverage = 0.25
    mesh.drawn    = 1
    mesh.levels.add(StreamedMeshLevel{})
    mesh.levels.add(StreamedMeshLevel{bytes: baseBytes, error: 1})

    for fits in [false, true]
    {
        let request = streaming.loader.request({decode: func(context: *Streaming.DecodeContext) { context.output.add("ready") }})
        streaming.loader.waitFor(request)
        streaming.owners.add(request.id(), 0)
        mesh.levels[0].request = request
        mesh.levels[0].bytes   = fits ? baseBytes : 2 * baseBytes
        renderer.prepareMeshUploads(streaming, trim: false)

        Swag.check(mesh.target == (fits ? 0_u32 : 1_u32) and mesh.resident == 1)
        Swag.check(streaming.loader.state(request) == (fits ? .Ready : .Released))
        Swag.check(renderer.meshStreamingStats().residentBytes == eager and renderer.primitives[0].indexCount != 0)
        streaming.stop(0)
        streaming.ready.clear()
    }
}

// The image plan admits a ready base while the mesh header worker waits on its loader.
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    var image = Pixel.Image.create(4, 4, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    var png   = expect image.encode("base.png")
    let bytes = unwrap png.toSlice()
    let path  = files.write("base.png", bytes)

    var scheduler: StreamingScheduler
    scheduler.files = Streaming.FileSource.create({backend: .Threads})
    scheduler.executor.start()
    let meshes = MeshStreaming.create(null, false, ref scheduler)
    defer MeshStreaming.close(meshes)
    let images = ImageStreaming.create({}, null, false, scheduler: ref scheduler)
    defer ImageStreaming.close(images)

    images.add(0, {path: path, size: bytes.count}, {color: true})
    images.loader.waitFor(images.images[0].whole)
    Swag.require(images.loader.state(images.images[0].whole) == .Ready)
    let imagePlan = unwrap images.planner
    imagePlan.demandFrame = 1
    imagePlan.demand[0]   = {frame: 1, scale: 4, coverage: 0.25}

    let headers = ref (unwrap meshes.planner).headers
    meshes.meshes.resize(2)
    for ref mesh, index in meshes.meshes
    {
        let request = meshes.loader.request({decode: func(context: *Streaming.DecodeContext)
        {
            context.output.add("header")
        }})
        meshes.loader.waitFor(request)
        mesh.preparingHead = request
        headers.waiting.add({mesh: cast(u32, index), request: request})
    }

    var plannedWhileHeld = false
    scope
    {
        meshes.loader.mutex.lock()
        defer meshes.loader.mutex.unlock()
        headers.dispatch(meshes, ref scheduler)
        images.startPlan(1024, 1024, trim: false, viewDemandOnly: true)

        // A plan that waited for the headers would never end while the loader is locked.
        Threading.waitUntil("texture planning ends while mesh headers wait", func|imagePlan|()->bool => imagePlan.work.isDone())
        plannedWhileHeld = headers.work.isPending()
    }

    imagePlan.work.wait()
    for index in 2_u32
    {
        meshes.stop(index)
    }

    headers.work.wait()
    for header in headers.batch
    {
        Swag.check(meshes.loader.state(header.request) == .Released)
    }

    headers.publish(meshes, {})
    Swag.check(headers.next == headers.batch.count)
    Swag.check(plannedWhileHeld, "texture planning waited for unrelated mesh headers")
    Swag.check(imagePlan.baseReady and imagePlan.uploads.count == 1)
}

// The hierarchies of a batch enter as long as their measured publication fits the frame, one at least.
#test
{
    var streaming: MeshStreaming
    var headers: MeshHeaderQueue
    streaming.meshes.resize(4)
    headers.batch.resize(4)
    for ref header, index in headers.batch
    {
        // A live request elsewhere: the header is consumed without being installed.
        streaming.meshes[index].preparingHead = {index: 1, generation: 1}
        header.mesh = cast(u32, index)
        header.clusters.clusters.resize(100)
    }

    headers.prepared = 4
    let budget = StreamingFrameBudget.start(true, 33)
    headers.publish(ref streaming, budget)
    Swag.require(headers.next == 1, "the first hierarchy measures the device alone")

    streaming.headerClusterNs = 1_000_000_000
    headers.publish(ref streaming, budget)
    Swag.require(headers.next == 2, "a hierarchy over the frame still goes alone")

    streaming.headerClusterNs = 0.001
    headers.prepared = 3
    headers.publish(ref streaming, StreamingFrameBudget.start(true, 1000))
    Swag.require(headers.next == 3, "a header that the worker still prepares waits")
    headers.prepared = 4
    headers.publish(ref streaming, StreamingFrameBudget.start(true, 1000))
    Swag.require(headers.next == 4)
}

// A whole mesh can publish while the worker that prepares the pack headers is busy, and the headers join its next batch.
#test
{
    if Swag.jit()
    {
        return
    }

    var files  = documentFiles()
    let path   = writeSpheresDocument(ref files, 2, 0)
    let scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var resume = Sync.Event.create()
    var scheduler: StreamingScheduler
    scheduler.executor.start()
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)

    let meshes  = unwrap renderer.meshStreaming
    let planner = Memory.new!{MeshPlanner}()
    meshes.planner    = planner
    planner.scheduler = ref scheduler
    planner.headers.executor.start()
    renderer.setMeshStreamingActive(1, true)
    let base = meshes.meshes[1].request
    meshes.loader.waitFor(base)
    Swag.require(meshes.loader.state(base) == .Ready)

    // Put a ready header ahead of the base in the same delivery batch.
    let header = meshes.loader.request({priority: 1000, decode: func(context: *Streaming.DecodeContext)
    {
        context.output.add("header")
    }})
    meshes.loader.waitFor(header)
    meshes.meshes[0].head  = header
    meshes.meshes[0].stage = .Header
    meshes.owners.add(header.id(), 0)

    scope
    {
        let gate = ref resume
        planner.headers.work.submit(func|gate|()
        {
            gate.wait()
        },
                                    executor: ref planner.headers.executor)
        defer resume.signal()
        for _ in 8
        {
            renderer.prepareMeshUploads(meshes, trim: false)
            if not meshes.ready.isEmpty()
            {
                var spent = 0_u64
                expect renderer.writeDelivery(meshes, meshes.ready.back(), ref spent, baseOnly: true)
                break
            }
        }

        Swag.check(meshes.meshes[1].whole and renderer.primitives[1].indexCount != 0)
        Swag.check(meshes.meshes[0].preparingHead == header and planner.headers.waiting.count == 1)
    }

    planner.headers.work.wait()
    meshes.stop(0)
}

// A completed image plan applies only under limits at least as loose as those it was built with.
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    var image = Pixel.Image.create(4, 4, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    var png   = expect image.encode("base.png")
    let bytes = unwrap png.toSlice()
    let path  = files.write("base.png", bytes)

    var scheduler: StreamingScheduler
    scheduler.files = Streaming.FileSource.create({backend: .Threads})
    scheduler.executor.start()
    let images = ImageStreaming.create({}, null, false, scheduler: ref scheduler)
    defer Memory.delete(images)
    images.add(0, {path: path, size: bytes.count}, {color: true})
    images.loader.waitFor(images.images[0].whole)
    let planner = unwrap images.planner
    planner.demandFrame = 1
    planner.demand[0]   = {frame: 1, scale: 4, coverage: 0.25}

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    let admitted = func|ref renderer, images, planner|(planBudget, budget: u64, planViewOnly, viewOnly: bool)->u64
    {
        images.startPlan(1024, planBudget, trim: false, viewDemandOnly: planViewOnly)
        planner.work.wait()
        Swag.require(planner.ready and planner.uploads.count == 1)
        expect renderer.takeImagePlan(images, planner, 1024, budget, viewOnly)
        return planner.uploads.count
    }

    Swag.check(admitted(2048, 2048, false, false) == 1)
    Swag.check(admitted(2048, 1024, false, false) == 0, "the plan admits more than the lowered upload budget")
    Swag.check(admitted(1024, 2048, false, false) == 1)
    Swag.check(admitted(2048, 2048, false, true) == 0, "the plan prefetches after a switch to measured demand")
    Swag.check(admitted(2048, 2048, true, false) == 1, "a stricter plan must still load")
}

// A denied visible upload asks for reclamation even while its trim plan waits for the worker.
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    var image = Pixel.Image.create(4, 4, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    let png   = expect image.encode("base.png")
    let bytes = unwrap png.toSlice()
    let path  = files.write("base.png", bytes)

    var wake = Sync.Event.create()
    var held: Swag.Work
    var scheduler: StreamingScheduler
    scheduler.executor.start()
    defer scheduler.executor.close()
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    var scene = texturedSquare({})
    addImageFile(ref scene, path)
    expect renderer.upload(ref scene)
    let meshes = renderer.ensureMeshStreaming()
    let images = unwrap renderer.imageStreaming
    images.loader.waitFor(images.images[0].whole)

    let planner = Memory.new!{ImagePlanner}()
    images.planner = planner
    planner.scheduler = ref scheduler
    planner.demand.resize(1)
    planner.demandFrame = 1
    planner.demand[0]   = {frame: 1, scale: 4, coverage: 0.25}
    images.startPlan(renderer.imageMemoryBudget, renderer.imageUploadBudget, trim: false, viewDemandOnly: false)
    planner.work.wait()
    Swag.require(planner.baseReady)

    device.textureDenials = 1
    scope
    {
        defer
        {
            wake.signal()
            held.wait()
        }

        let gate = ref wake
        scheduler.submit(ref held, func|gate|() { gate.wait() })
        expect renderer.pumpStreaming(images, meshes, capped: true, viewDemandOnly: false)
        Swag.require(renderer.streamTrim and device.textureDenials == 0)
        Swag.require(not images.planAvailable())

        expect renderer.admitStreaming(images, meshes, capped: true, viewDemandOnly: false, budget: {})
        Swag.check(renderer.streamTrim, "a mesh-only service pass forgot the pending image trim")
        Swag.require(images.images[0].stage != .Complete)
    }

    planner.work.wait()
    Swag.require(planner.ready and planner.budget == 0)

    // The old trim exceeds the new upload allowance. The renderer must request its replacement.
    let uploadBudget = renderer.imageUploadBudget
    renderer.setImageUploadBudget(1024)
    expect renderer.pumpStreaming(images, meshes, capped: true, viewDemandOnly: false)
    planner.work.wait()
    Swag.require(renderer.streamTrim and planner.ready and planner.budget == 0 and planner.uploadBudget == 1024)
    Swag.require(images.images[0].stage != .Complete)

    // A second denial before publication renews the request. The stricter plan still applies when room returns.
    renderer.setImageUploadBudget(uploadBudget)
    device.textureDenials = 1
    expect renderer.pumpStreaming(images, meshes, capped: true, viewDemandOnly: false)
    planner.work.wait()
    Swag.require(renderer.streamTrim and device.textureDenials == 0)
    expect renderer.pumpStreaming(images, meshes, capped: true, viewDemandOnly: false)
    planner.work.wait()
    Swag.require(images.images[0].stage == .Complete and not renderer.streamTrim)
}

// The proxies the traced scene waits for leave room to the roots and to what the camera sees: past
// their share, the heaviest move to coarser levels, and one the traced scene holds stays as it is.
// Within their share, none moves.
#test
{
    func plan(budget: u64, meshes: *Array!{StreamedMesh})->u64
    {
        meshes.clear()
        for index in 8_u32
        {
            var mesh: StreamedMesh
            mesh.stage     = .Levels
            mesh.seen      = true
            mesh.scale     = 0.01
            mesh.rootBytes = 4
            mesh.resident  = 4
            mesh.traced    = index == 7
            let size = index < 2 ? 1000_u64 : 100_u64
            mesh.levels.add(StreamedMeshLevel{bytes: size * 4})
            mesh.levels.add(StreamedMeshLevel{bytes: size, error: 0.1})
            mesh.levels.add(StreamedMeshLevel{bytes: size / 10, error: 0.2})
            mesh.levels.add(StreamedMeshLevel{bytes: 4, error: 0.4})
            mesh.proxy = 0
            meshes.add(#move mesh)
        }

        var active: Array!{u32}
        for index in 8_u32
        {
            active.add(index)
        }

        var scratch: MeshPlanScratch
        return scratch.planMeshes!{StreamedMesh}(meshes.toSlice(), active.toSlice(), budget, 0, 1, 1)
    }

    var meshes: Array!{StreamedMesh}
    discard plan(100_000, ref meshes)
    for mesh in meshes
    {
        Swag.require(mesh.proxy == 0, "a proxy within the share moved")
    }

    let left = plan(2000, ref meshes)
    var held = 0_u64
    for mesh in meshes
    {
        for level in mesh.base() until 3
        {
            held += mesh.levels[level].bytes
        }
    }

    Swag.require(held <= 1000 and left >= 8 * 4, "the proxies leave no room to the roots")
    Swag.require(meshes[0].proxy > meshes[2].proxy, "the heaviest proxies are not the first to move")
    Swag.require(meshes[7].proxy == 0, "a proxy the traced scene holds moved")
}

// A level on its way survives the plans where the view that wanted it a moment ago does not ask for it, as a
// resident one does, and leaves once nothing has asked for it for long enough.
#test
{
    let levels = [MeshPlanLevel{bytes: 100}, {bytes: 10, error: 1}]
    var meshes = [MeshPlanEntry{levels: levels, count: 2, stage: .Levels, proxy: 1, resident: 1, drawn: 1, shadow: 4, priority: 1}]
    let active = [0_u32]

    for budget in [1000_u64, 115]
    {
        var scratch: MeshPlanScratch
        meshes[0].recentLevels = {}
        meshes[0].arriving     = NoLevel
        meshes[0].recentLevels.update(0)

        // Nothing is on its way yet: the pause asks for nothing.
        meshes[0].shadow = 0
        discard scratch.planMeshes!{MeshPlanEntry}(meshes, active, budget, 0, 1, 1)
        Swag.require(meshes[0].target == 1)

        meshes[0].arriving = 0
        for _ in MeshStreaming.RetainedPlans - 1
        {
            discard scratch.planMeshes!{MeshPlanEntry}(meshes, active, budget, 0, 1, 1)
            Swag.require(meshes[0].target == 0)
        }

        discard scratch.planMeshes!{MeshPlanEntry}(meshes, active, budget, 0, 1, 1)
        Swag.require(meshes[0].target == 1)
    }

    // The budget still decides: it does not fit here.
    meshes[0].recentLevels.update(0)
    var scratch: MeshPlanScratch
    discard scratch.planMeshes!{MeshPlanEntry}(meshes, active, 90, 0, 1, 1)
    Swag.require(meshes[0].target == 1)
}

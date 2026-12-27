#global internal

using Core, Core.Math, Core.Math.Geometry, Core.Threading

#test
{
    let source = Env.variable("PRISM_COOK_BENCH_SOURCE")
    if source.isEmpty()
    {
        return
    }

    let threads = Env.variable("SWAG_RUNTIME_THREADS")
    if not threads.isEmpty()
    {
        let requested = expect StrConv.toU32(threads)
        Swag.setWorkerCount(requested)
        Swag.require(not requested or Swag.workerCount() == requested, "the current CPU affinity cannot supply the requested cook workers")
    }

    let directory = Env.variable("PRISM_COOK_BENCH_CACHE")
    Swag.require(not directory.isEmpty())
    var recorded: RecordingDevice
    let device:   IDevice = ref recorded
    let target = expect device.createTarget({width: 64, height: 64})
    defer device.destroyTarget(target)
    let budget = Env.variable("PRISM_COOK_BENCH_MEMORY")
    let cookMemoryBudget = budget.isEmpty() ? Cook.DefaultMemoryBudget : expect StrConv.toU64(budget)
    var renderer = expect Renderer.create(device, {quality: .Reference,
                                                  cook: {directory: directory.toString(), racyWindow: 0, cookMemoryBudget: cookMemoryBudget}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)

    let total = CookBenchClock.read()
    var scene = expect Scene.load(source.toString(), {deferMeshBuffers: true})
    total.report("import")
    Swag.require(scene.meshes.count == 1 and scene.meshes[0].primitives.count == 1)
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.deferred.indexCount > 0 and
                 primitive.positions.isEmpty() and
                 primitive.indices.isEmpty(),
                 "geometry was not deferred")
    cookBenchEvent("ImportOptions.deferMeshBuffers=true")

    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    Swag.require(streaming.meshes.count == 1 and streaming.meshes[0].cook.paged, "renderer did not schedule a paged mesh")
    let mesh = ref streaming.meshes[0]
    var idle = 0_u32
    while idle < renderer.frames.count() + 2
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let stats = renderer.meshStreamingStats()
        Swag.require(stats.failed == 0, "mesh streaming failed")
        Swag.require(not mesh.limitedCook, "the cook budget did not admit the full hierarchy")
        let settled = stats.resident == 1 and
                      mesh.cuts and
                      not mesh.clusters.isEmpty() and
                      renderer.isStreamingSettled()
        idle = settled ? idle + 1 : 0
        if not settled
        {
            Thread.sleep(Time.Duration.fromMilliseconds(1))
        }
    }

    cookBenchEvent("jobs_drained")
    cookBenchEvent("hierarchy_published")
    total.report("total")
    let cached   = unwrap renderer.cookCache
    let reserved = cached.stats().cookMemoryPeak
    Swag.require(reserved <= cookMemoryBudget)
    Console.println(Format.toString("PRISM_BENCH memory % %", cookMemoryBudget, reserved))
    let packPath = cached.localPath(MeshCook.cooker(), mesh.cook.key)
    let pack     = expect Streaming.Pack.Index.load(packPath.toString())
    Swag.require(pack.find(MeshCook.Resource) == Streaming.Pack.NoResource, "pack contains classic levels")
    Swag.require(pack.find(MeshPageCook.Resource) != Streaming.Pack.NoResource)

    let dag = ref mesh.clusters
    var depths: Array!{u32}
    for group in dag.groups
    {
        var depth = 1_u32
        for cluster in dag.clusters[group.firstChild until group.firstChild + group.childCount] where cluster.source != MeshPageCook.NoGroup
        {
            depth = Math.max(depth, depths[cluster.source] + 1)
        }

        depths.add(depth)
    }

    Console.println(Format.toString("PRISM_BENCH counts % % % % % %",
                                    primitive.deferred.indexCount / 3,
                                    Swag.workerCount(),
                                    dag.clusters.count,
                                    dag.groups.count,
                                    dag.clusters.count,
                                    depths.back()))
    for level in mesh.levels
    {
        Console.println(Format.toString("PRISM_BENCH cut %", level.indexCount / 3))
    }

    Console.println(Format.toString("PRISM_BENCH pack %", packPath.toString()))
    cookBenchEvent("observation_complete")
    let export = Env.variable("PRISM_COOK_BENCH_CUTS")
    if not export.isEmpty()
    {
        expect exportBenchCuts(export.toString(), packPath.toString(), ref pack, dag)
    }
}

#[Swag.Propagate]
func exportBenchCuts(directory, path: string, pack: *const Streaming.Pack.Index, dag: *const MeshClusterDag) fail
{
    var wanted: Array!{bool}
    wanted.resize(dag.clusters.count)
    let levels = ClusterLevel.levelsOf(dag.groups.toSlice(), dag.clusters.toSlice())
    for level, index in levels where index == 0 or index == levels.count / 2 or index == levels.count - 1
    {
        var clusters: Array!{u32}
        ClusterLevel.clustersOf(dag.groups.toSlice(), dag.clusters.toSlice(), level.threshold, ref clusters)
        saveBenchSelection(directory, Format.toString("fixed-%", index).toString(), clusters.toSlice(), ref wanted)
    }

    let center    = Vector3{0, 4.65, 0}
    let direction = Vector3{11, 6.5, 23}.normalized()
    let fov       = 0.62831853_f32
    let pixels    = 768 / (2 * Math.tan(fov / 2))
    let matrix    = Matrix4x4.createIdentity()
    let lens      = Matrix4x4.createPerspective(fov, 1, 0.01, 200)
    var refine: Array!{f32}
    for frame in 24
    {
        let distance = 36_f32 - cast(f32, frame) * (27_f32 / 23)
        let eye      = center + direction * distance
        let camera   = Matrix4x4.createLookAt(eye, center, {0, 1, 0}).multiplied(lens)
        let view     = MeshClusterView{frustum: Frustum3.fromMatrix(camera), transform: matrix, eye: eye,
                                       depth: clusterLodDepth(camera), pixels: pixels, scale: 1, error: 2}
        dag.cut(ref refine, view)
        var clusters: Array!{u32}
        discard dag.drawn(refine.toSlice(), Frustum3{}, ref clusters)
        let name = Format.toString("view-%", frame)
        saveBenchSelection(directory, name.toString(), clusters.toSlice(), ref wanted)
        Console.println(Format.toString("PRISM_BENCH view % %", name, distance))
    }

    // Decode each referenced page once. Keep its vertices local and its cluster ID intact.
    var files = Streaming.FileSource.create({direct: false})
    let inner:  Streaming.ISource = ref files
    var source: Streaming.Pack.Source
    source.openBorrowed(pack, path, inner)
    let pagesPath = Path.combine(directory, "pages.bin")
    var pages     = File.openWrite(pagesPath.toString())
    for keep, cluster in wanted where keep
    {
        let name          = MeshPageCook.clusterName(cluster)
        let bytes         = source.readResource(name.toString())
        let value         = ClusterPage.decode(bytes.toSlice())
        let head: [3] u32 = [cast(u32, cluster), cast(u32, value.vertices.count), cast(u32, value.indices.count)]
        pages.writeAll(Swag.makeSlice(cast([*] const u8, ref head), #sizeof(head)))
        var points: Array!{Vector3}
        points.reserve(value.vertices.count)
        for vertex in value.vertices
        {
            points.add(vertex.position)
        }

        pages.writeAll(Swag.makeSlice(cast([*] const u8, points.buffer), points.count * #sizeof(Vector3)))
        pages.writeAll(Swag.makeSlice(cast([*] const u8, value.indices.buffer), value.indices.count * #sizeof(u32)))
    }
}

#[Swag.Propagate]
func saveBenchSelection(directory, name: string, clusters: [..] const u32, wanted: *Array!{bool}) fail
{
    for cluster in clusters
    {
        wanted[cluster] = true
    }

    let path = Path.combine(directory, Format.toString("%.indices", name).toString())
    discard File.writeAllBytes(path.toString(), Swag.makeSlice(cast([*] const u8, clusters.buffer), clusters.count * #sizeof(u32)))
}

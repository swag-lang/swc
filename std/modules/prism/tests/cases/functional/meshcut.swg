#global private

using Core, Core.Math, Core.Math.Geometry

private impl Renderer
{
    mtd cameraCutForTest(world: *const RenderWorld, view: MeshClusterView, viewProjection: Matrix4x4)
    {
        .drawItems.clear()
        .drawItems.add({instance: 0, primitive: 0})
        .lodEye    = view.eye
        .lodDepth  = view.depth
        .lodPixels = view.pixels
        expect .expandClusterDraws(world, viewProjection, screenSpace: false, frame: null)
    }
}

// The CPU camera draw reuses the wanted cut and uses the same resident clusters as a full
// resident cut. A missing root leaves the classic draw in place.
#test
{
    var scene = texturedSquares(1, {})
    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    renderer.primitives.add({material: 0})
    renderer.materials.add({})

    let streaming = MeshStreaming.create(null, false)
    renderer.meshStreaming    = streaming
    renderer.meshMemoryBudget = 1024
    streaming.hasClusters     = true
    streaming.byPrimitive.add(0)
    streaming.meshes.resize(1)
    let mesh = ref streaming.meshes[0]
    mesh.pack = Memory.new!{Streaming.Pack.Source}()
    mesh.levels.add(StreamedMeshLevel{indexCount: 15, bytes: 32})

    let bounds = Bounds{min: {-1, -1, 0}, max: {1, 1, 0}}
    let dag    = ref mesh.clusters
    dag.parents.add(1)
    dag.groups.add(MeshClusterGroup{bounds: bounds, error: 1, childCount: 2, parentCount: 1})
    dag.groups.add(MeshClusterGroup{bounds: bounds, firstChild: 2, childCount: 1, bytes: 16})
    let patch = Bounds{min: {-0.25, -0.25, 0}, max: {0.25, 0.25, 0}}
    dag.clusters.add(MeshCluster{bounds: patch, source: MeshPageCook.NoGroup, indexCount: 6, slot: 10})
    dag.clusters.add(MeshCluster{bounds: patch, source: MeshPageCook.NoGroup, indexCount: 9, slot: 11})
    dag.clusters.add(MeshCluster{bounds: bounds, group: 1, source: 0, indexCount: 3, slot: 12})

    let projection = Matrix4x4.createOrthographic(-10, 10, -10, 10, -10, 10)
    let view       = MeshClusterView{frustum: Frustum3.fromMatrix(projection),
                                     transform: Matrix4x4.createIdentity(),
                                     eye: {0, 0, 2},
                                     depth: cameraLodDepth(projection),
                                     pixels: 16,
                                     scale: 1,
                                     error: 1,
                                     resident: true}
    // A view that sees the entire finest cut still uses the hierarchy.
    // The estimated spacing only limits adaptive cameras, never solid casters
    // or a request for exact source geometry.
    dag.groups[1].reach = bounds
    dag.measureSpacing()
    // Two triangles fill the sparsest child: the spacing is the side of its square.
    Swag.require(Math.abs(dag.groups[0].spacing - 0.5) < 0.0001)
    Swag.require(dag.groups[1].spacing == Swag.F32.Max)
    var sample = view
    sample.pixels = 1.25
    sample.resident = false
    var wanted: Array!{f32}
    dag.cut(ref wanted, sample)
    Swag.require(wanted[0] > 0)
    sample.adaptive = true
    dag.cut(ref wanted, sample)
    Swag.require(wanted[0] == 0)
    sample.shadow = true
    sample.depth.w = 1
    dag.cut(ref wanted, sample)
    Swag.require(wanted[0] > 0)
    dag.aggregate = true
    dag.cut(ref wanted, sample)
    Swag.require(wanted[0] == 0)
    dag.aggregate = false
    sample.shadow = false
    sample.error = 0
    dag.cut(ref wanted, sample)
    var requests: Array!{u32}
    dag.demandCamera(wanted.toSlice(), ref requests)
    Swag.require(requests.toSlice() == [2_u32, 0, 1])

    let residency: [4] [3] bool = [[false, false, false], [false, true, true],
                                   [true, true, false], [true, true, true]]
    let counts: [4] u64 = [0, 3, 15, 15]
    for mask, index in residency
    {
        for ref cluster, number in dag.clusters
        {
            cluster.resident = mask[number]
        }

        var refine: Array!{f32}
        var draws:  Array!{u32}
        dag.cut(ref refine, view)
        let count = dag.drawn(refine.toSlice(), view.frustum, ref draws)
        Swag.require(count == counts[index])
        renderer.cameraCutForTest(ref world, view, projection)
        if count
        {
            Swag.require(renderer.meshPageDrawLevels.count == draws.count)
            for cluster, number in draws
            {
                Swag.require(renderer.meshPageDrawLevels[number] == dag.clusters[cluster].slot)
            }
        }
        else
        {
            Swag.require(renderer.meshPageDrawLevels.toSlice() == [NoLevel])
        }
    }

    // A shadow's cheap classic level cannot displace resident clusters until that level is
    // resident. A hard virtual-shadow cut may compare a finer cluster error than the classic.
    mesh.levels.clear()
    mesh.levels.add(StreamedMeshLevel{indexCount: 3, bytes: 32})
    mesh.levels.add(StreamedMeshLevel{indexCount: 15, bytes: 32, error: 0.75})
    var shadow = view
    shadow.shadow = true
    shadow.error  = 0.5
    shadow.depth.w = 1
    renderer.primitives[0].indexCount = 15
    renderer.primitives[0].levelResident = 1
    renderer.setMeshShadowLevelError(0.5)
    let item = DrawItem{instance: 0, primitive: 0}
    Swag.require(renderer.wantedMeshClusters(item, 0, shadow, 1))

    renderer.primitives[0].levelResident = 0
    Swag.require(not renderer.wantedMeshClusters(item, 0, shadow, 1))

    renderer.primitives[0].levelResident = 1
    renderer.setMeshShadowLevelError(1)
    Swag.require(not renderer.wantedMeshClusters(item, 0, shadow, 1))
}

// A root can retire after the camera's instance filter has been built.
#test
{
    var scene = texturedSquares(1, {})
    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    renderer.cullPrimitives[0] = false
    let streaming = MeshStreaming.create(null, false)
    renderer.meshStreaming = streaming
    streaming.meshes.resize(1)
    streaming.byPrimitive.add(0)
    let mesh = ref streaming.meshes[0]
    mesh.pack = Memory.new!{Streaming.Pack.Source}()
    mesh.levels.add(StreamedMeshLevel{indexCount: 6, bytes: 32})
    mesh.clusters.groups.add(MeshClusterGroup{childCount: 1, bytes: 16})
    mesh.clusters.clusters.add(MeshCluster{resident: true, place: {chunk: 0}})
    var seeds = ClusterSeedSet{count: 1}
    seeds.seeds.add(true)
    let frame = CameraFrame{clusterSeeds: ref seeds}
    Swag.require(renderer.seedsClusterCut(0))
    expect renderer.restoreSeedDraws(ref world, ref frame, published: true)
    Swag.require(renderer.drawItems.isEmpty())

    mesh.clusters.clusters[0].resident = false
    expect renderer.restoreSeedDraws(ref world, ref frame, published: true)
    Swag.require(renderer.drawItems.count == 1 and renderer.drawItems[0].primitive == 0)
}

// The error that settles most groups at once leaves the cut exactly as measuring every group.
#test
{
    let dag  = wavesClusters(64)
    var slow = dag
    slow.groups[slow.root()].reach = {}
    var settledGroups = 0_u64
    for base in cutViews()
    {
        for shadow in 2
        {
            for error in [0_f32, 0.25, 1, 4, 64]
            {
                var view: MeshClusterView = base
                view.shadow   = shadow != 0
                view.adaptive = error == 1
                view.resident = false
                view.error    = error
                if view.shadow
                {
                    view.depth = {0, 0, 0, 1}
                }

                var fast, full: Array!{f32}
                dag.cut(ref fast, view)
                slow.cut(ref full, view)
                Swag.require(fast.toSlice() == full.toSlice())
                let settled = dag.settledError(view)
                for ref group in dag.groups where group.error <= settled
                {
                    settledGroups += 1
                }
            }
        }
    }

    Swag.require(settledGroups > 0)
}

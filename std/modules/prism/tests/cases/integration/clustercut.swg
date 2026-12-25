#global private

using Core, Core.Math, Core.Math.Geometry

// Returns the cluster hierarchy of the waves of `cells` cells a side, 41,472 triangles by default,
// read from a pack cooked in memory.
func wavesClusters(cells: u32 = 144)->MeshClusterDag
{
    var files   = documentFiles()
    let path    = writeWavesDocument(ref files, cells, 0.025)
    let scene   = expect Scene.load(path.toString())
    let shape   = ref scene.meshes[0].primitives[0]
    let streams = GeometryStreams.build(shape)
    let cooked  = MeshPageCook.build(shape, geometryHead(shape, streams), streams.view(shape.indices.toSlice()))
    var writer  = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 1)
    MeshPageCook.writeDag(ref writer, cooked)
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    return readMeshClusters(ref index, cast(u32, shape.indices.count))
}

// Returns the views the test cuts: cameras near and far, inside and around the waves, through a
// transform that moves, turns and scales them or not, at several thresholds, and shadow views.
func cutViews()->Array!{MeshClusterView}
{
    var result: #returntype
    let placements = [Matrix4x4.createIdentity(),
                      Matrix4x4.createTRS({2, -1, 5}, Quaternion.fromAxisAngle({0, 1, 0}, 0.7), {3, 3, 3})]
    let eyes = [Vector3{-1, 0.2, -1}, Vector3{0, 0.12, 0}, Vector3{0.5, 0.05, -0.3}, Vector3{0, 40, 0}, Vector3{3, 1.5, 2}]
    for transform in placements
    {
        for eye in eyes
        {
            // The camera looks at the center of the placed waves, a wide and a narrow lens.
            let placedEye = transform.transformPoint(eye)
            let target    = transform.transformPoint({0.1, 0, 0.2})
            let lookAt    = Matrix4x4.createLookAt(placedEye, target, {0, 1, 0})
            for fov in [1.2_f32, 0.35]
            {
                let projection = Matrix4x4.createPerspective(fov, 1.5, 0.01, 200)
                let frustum    = Frustum3.fromMatrix(transform.multiplied(lookAt.multiplied(projection)))
                for error in [0_f32, 0.25, 1, 4]
                {
                    for resident in [false, true]
                    {
                        result.add({frustum: frustum, transform: transform, eye: placedEye, pixels: 360, scale: largestScale(transform), error: error, resident: resident})
                    }
                }
            }
        }

        // A cascade of a sun at 60 degrees: distances are the clip w of an orthographic view.
        let light = Matrix4x4.createLookAt({1.5, 2.6, 0.4}, {0, 0, 0}, {0, 1, 0}).multiplied(Matrix4x4.createOrthographic(-0.8, 0.8, -0.8, 0.8, 0.1, 8))
        for error in [0.5_f32, 2]
        {
            for resident in [false, true]
            {
                result.add({frustum: Frustum3.fromMatrix(transform.multiplied(light)),
                            transform: transform,
                            depth: {0.1, -0.9, 0.3, 2},
                            shadow: true,
                            pixels: 512,
                            scale: largestScale(transform),
                            error: error,
                            resident: resident})
            }
        }
    }

    return result
}

// Reads `words` words of the cut buffer of the current frame of `cut`.
func readCut(gpu: IDevice, cut: *const GpuClusterCut, words: u64)->Array!{u32}
{
    let size     = words * #sizeof(u32)
    let output   = cut.output()
    let readback = expect gpu.createBuffer(BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
    cut.record(ref commands)
    commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
    commands.copyBuffer(output, 0, readback, 0, size)
    commands.barrier(Barrier.ofBuffer(output, .CopySource, .AnyRead))
    let ticket = expect submitList(gpu, ref commands)
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, size)
    let bytes = expect gpu.mapBuffer(readback)

    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u32, bytes.buffer), words))
    return result
}

// Whether the CPU and the cut shader on `device` round every operation alike. The release preset lets
// the CPU fuse some multiplies and adds, which moves a group's value by a few units in the last
// place. Vulkan leaves the last bits of a division and of a square root to the driver: the software
// adapter rounds them as the CPU does, a GPU need not.
func exactMath(device: *const VulkanDevice)->bool
{
    return device.softwareAdapter and not #run Swag.compiler().getBuildCfg()!.backend.math.fma
}

// The cut on the GPU equals the CPU's cut for every view: the value of every group, bit for bit
// where [[exactMath]] holds, else within a millionth or so, the indices of the clusters of the wanted
// cut, and the clusters drawn, wanted or with the resident clusters, and the clusters the resident views need
// to stream, at the value of their group, under several patterns of residency.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var dag   = wavesClusters()
    let views = cutViews()
    Swag.require(not dag.isEmpty())

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:    IDevice = device
    let exact = exactMath(device)
    var tables: ClusterCutTables
    defer tables.release(gpu)
    var cut: GpuClusterCut
    defer cut.release(gpu)
    let dags: [1] *const MeshClusterDag = [ref dag]
    expect tables.build(gpu, dags)

    var records: Array!{ClusterCutView}
    for view in views
    {
        records.add(ClusterCutView.of(view, 0))
    }

    var noise:       TestNoise
    var refine:      Array!{f32}
    var cpuDrawn:    Array!{u32}
    var gpuDrawn:    Array!{u32}
    var compared   = 0_u64
    var drawnTotal = 0_u64
    var mixed      = 0_u64
    var contracted = 0_u64
    var refining   = 0_u64
    var demanded   = 0_u64
    var wantedCut:   Array!{f32}
    var residentCut: Array!{f32}
    var needed:      Array!{u32}
    var demand:      Array!{f32}
    for pattern in 6
    {
        // Every cluster, the children of the root only, a random three quarters, a random half,
        // nine in ten, and none of the children of the root.
        for ref cluster in dag.clusters
        {
            let root = cluster.group == dag.root()
            switch pattern
            {
            case 0:  cluster.resident = true
            case 1:  cluster.resident = root
            case 2:  cluster.resident = noise.next() < 0.75
            case 3:  cluster.resident = root or noise.next() < 0.5
            case 4:  cluster.resident = root or noise.next() < 0.9
            default: cluster.resident = not root
            }
        }

        discard tables.setResidency(0, ref dag, [])
        expect tables.upload(gpu)
        expect cut.prepare(gpu, ref tables, 0, records.toSlice(), [])
        let words  = cut.constants.listBase + cut.constants.listCapacity * 2
        let output = readCut(gpu, ref cut, words)
        let count  = output[0]
        Swag.require(count <= cut.constants.listCapacity)

        // The clusters the resident views need, each at the largest value of its group across
        // them, as the CPU measures them for streaming.
        demand.clear()
        demand.resize(dag.clusters.count)
        for view in views where view.resident
        {
            var wanted = deref view
            wanted.resident = false
            dag.cut(ref wantedCut, wanted)
            residentCut.clear()
            residentCut.add(wantedCut.toSlice())
            dag.keepResident(ref residentCut, view.frustum)
            needed.clear()
            dag.demand(wantedCut.toSlice(), residentCut.toSlice(), ref needed)
            for cluster in needed
            {
                demand[cluster] = Math.max(demand[cluster], Math.min(wantedCut[dag.clusters[cluster].group], MeshClusterDag.RootPriority))
            }
        }

        let demandBase = GpuClusterCut.HeaderWords + views.count
        for value, cluster in demand
        {
            let gpuValue = cast #bit (f32, output[demandBase + cluster])
            Swag.require((value > 0) == (gpuValue > 0), "the GPU's cuts need other clusters")
            Swag.require(gpuValue == value or (not exact and Math.abs(gpuValue - value) <= value * 1e-5), "a cluster is needed at another value")
            if value > 0
            {
                demanded += 1
            }
        }

        for view, index in views
        {
            // The values and the indices of the wanted cut.
            var wanted = deref view
            wanted.resident = false
            dag.cut(ref refine, wanted)
            let base = cut.refineOf(index)
            for value, group in refine where output[base + group] != cast #bit (u32, value)
            {
                // A fused multiply-add of the CPU rounds once where the shader rounds twice; a
                // difference of nearby terms can carry that unit to the sixth decimal.
                let gpuValue = cast #bit (f32, output[base + group])
                Swag.require(not exact and Math.abs(gpuValue - value) <= value * 1e-5, "a group's value differs from the CPU cut")
                contracted += 1
            }

            cpuDrawn.clear()
            let indices = dag.drawn(refine.toSlice(), view.frustum, ref cpuDrawn)
            Swag.require(output[GpuClusterCut.HeaderWords + index] == indices, "the wanted cut counts other indices")

            // The clusters the view draws, and the groups its resident cut refines.
            if view.resident
            {
                dag.cut(ref refine, view)
                cpuDrawn.clear()
                discard dag.drawn(refine.toSlice(), view.frustum, ref cpuDrawn)
                for value, group in refine
                {
                    Swag.require((output[base + refine.count + group] != 0) == (value > 0), "the resident cut refines other groups")
                    if value > 0
                    {
                        refining += 1
                    }
                }
            }

            gpuDrawn.clear()
            for pair in count where output[cut.constants.listBase + pair * 2] == index
            {
                gpuDrawn.add(output[cut.constants.listBase + pair * 2 + 1])
            }

            cpuDrawn.sort()
            gpuDrawn.sort()
            Swag.require(cpuDrawn.count == gpuDrawn.count, "the GPU cut draws another number of clusters")
            for cluster, position in cpuDrawn
            {
                Swag.require(gpuDrawn[position] == cluster, "the GPU cut draws other clusters")
            }

            var original, simplified = false
            for cluster in cpuDrawn
            {
                original   = original or dag.clusters[cluster].source == MeshPageCook.NoGroup
                simplified = simplified or dag.clusters[cluster].source != MeshPageCook.NoGroup
            }

            if original and simplified
            {
                mixed += 1
            }

            compared   += refine.count
            drawnTotal += cpuDrawn.count
        }
    }

    Swag.require(mixed > 0, "no cut mixed levels")
    Swag.require(demanded > 0, "no view needs a cluster")
    Console.printf("cluster cut: % views x 6 residency patterns, % group values (% apart by their rounding), % groups the resident cuts refine, % drawn clusters, % mixed cuts, % needed clusters equal on the GPU\n",
                   views.count,
                   compared,
                   contracted,
                   refining,
                   drawnTotal,
                   mixed,
                   demanded)
}

// One view that refines the whole hierarchy of 294,912 triangles spreads its groups over many workgroups of the shared
// queue (std.prism.098), and its cut is the CPU's: the values of its groups, the indices of its
// wanted cut and the clusters it draws.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var dag = wavesClusters(384)
    Swag.require(not dag.isEmpty())
    for ref cluster in dag.clusters
    {
        cluster.resident = true
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:    IDevice = device
    let exact = exactMath(device)
    var tables: ClusterCutTables
    defer tables.release(gpu)
    var cut: GpuClusterCut
    defer cut.release(gpu)
    let dags: [1] *const MeshClusterDag = [ref dag]
    expect tables.build(gpu, dags)
    discard tables.setResidency(0, ref dag, [])
    expect tables.upload(gpu)

    // Above the waves with a wide lens, at no error: every group refines.
    let eye        = Vector3{0, 1.5, 0.01}
    let projection = Matrix4x4.createPerspective(1.6, 1, 0.01, 200)
    let frustum    = Frustum3.fromMatrix(Matrix4x4.createLookAt(eye, {0, 0, 0}, {0, 1, 0}).multiplied(projection))
    let view       = MeshClusterView{frustum: frustum, transform: Matrix4x4.createIdentity(), eye: eye, pixels: 360, scale: 1, error: 0, resident: true}
    let records: [1] ClusterCutView = [ClusterCutView.of(view, 0)]
    expect cut.prepare(gpu, ref tables, 0, records, [])
    let output = readCut(gpu, ref cut, cut.constants.listBase + cut.constants.listCapacity * 2)

    var refine: Array!{f32}
    var wanted = view
    wanted.resident = false
    dag.cut(ref refine, wanted)
    let base = cut.refineOf(0)
    for value, group in refine
    {
        let gpuValue = cast #bit (f32, output[base + group])
        Swag.require(gpuValue == value or (not exact and Math.abs(gpuValue - value) <= value * 1e-5), "a group's value differs from the CPU cut")
    }

    var cpuDrawn: Array!{u32}
    let indices = dag.drawn(refine.toSlice(), view.frustum, ref cpuDrawn)
    Swag.require(output[GpuClusterCut.HeaderWords] == indices, "the wanted cut counts other indices")

    dag.cut(ref refine, view)
    cpuDrawn.clear()
    discard dag.drawn(refine.toSlice(), view.frustum, ref cpuDrawn)
    var gpuDrawn: Array!{u32}
    for pair in output[0]
    {
        gpuDrawn.add(output[cut.constants.listBase + pair * 2 + 1])
    }

    cpuDrawn.sort()
    gpuDrawn.sort()
    Swag.require(cpuDrawn.toSlice() == gpuDrawn.toSlice(), "the GPU cut draws other clusters")

    let visited = output[GpuClusterCut.VisitedWord]
    let widest  = output[GpuClusterCut.WidestWord]
    Swag.require(visited == dag.groups.count, "the view does not visit every group it refines")
    Swag.require(widest * GpuClusterCut.GroupSize >= visited and widest > 1, "the groups of the view do not spread over workgroups")
    Console.printf("cluster cut of one view: % groups visited over up to % workgroups, % clusters drawn, the CPU's cut\n", visited, widest, cpuDrawn.count)
}

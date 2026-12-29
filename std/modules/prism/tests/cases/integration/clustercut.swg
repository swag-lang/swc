#global private

using Core, Core.Math, Core.Math.Geometry

// Whether the CPU and the cut shader on `device` round every operation alike. The release preset lets
// the CPU fuse some multiplies and adds, which moves a group's value by a few units in the last
// place. Vulkan leaves the last bits of a division and of a square root to the driver: the software
// adapter rounds them as the CPU does, a GPU need not.
func exactMath(device: *const VulkanDevice)->bool
{
    return device.usesSoftwareAdapter() and not #run Swag.compiler().getBuildCfg()!.backend.math.fma
}

// The cut on the GPU equals the CPU's cut for every view ([[compareClusterCuts]]).
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    compareClusterCuts(device, exactMath(device))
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
    let records: [1] Shading.CutView = [Shading.CutView.of(view, 0)]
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

// Runs the native cut from one GPU seed, which builds its own frustum.
func seededPrecisionCut(gpu: IDevice, cut: *GpuClusterCut, tables: *ClusterCutTables, model: Matrix4x4, camera: ClusterCutCamera)->u32
{
    var draw: [9] Vector4
    for row in 4
    {
        draw[row] = {model.m[row, 0], model.m[row, 1], model.m[row, 2], model.m[row, 3]}
    }

    let transform = expect gpu.createBuffer({size: #sizeof(draw), usage: .Storage, memory: .Upload},
                                             Swag.makeSlice(cast([*] const u8, ref draw), #sizeof(draw)))
    defer gpu.destroyBuffer(transform)
    let descriptor = expect gpu.createBufferDescriptor(transform, 0, 0)
    defer gpu.destroyDescriptor(descriptor)
    let primitives: [1] Shading.CutPrimitive = [{mesh: 0, buckets: [0, Shading.CutNone]}]
    let seeding = ClusterSeeding{primitives: primitives, seeds: 1, poolWords: GpuClusterCut.ViewGroupWords, slots: 1, drawTable: descriptor.index}
    var buckets: [1] ClusterCutBucket = [{draws: {capacity: 1}}]
    expect cut.prepare(gpu, tables, 0, [], buckets, seeding: seeding, camera: camera)

    // The instance pass normally writes the seed count and setup dispatch.
    let seed: [7] u32 = [1, 1, 1, 1, 0, 0, 0]
    let source = expect gpu.createBuffer({size: #sizeof(seed), usage: .CopySource, memory: .Upload},
                                          Swag.makeSlice(cast([*] const u8, ref seed), #sizeof(seed)))
    defer gpu.destroyBuffer(source)
    let result = expect gpu.createBuffer({size: 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(result)
    let output = cut.output()
    let base   = cast(u64, cut.constants.seedBase)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
    cut.recordReset(ref commands)
    commands.barriers([Barrier.ofBuffer(output, .ShaderWrite, .CopyDest), Barrier.ofBuffer(source, .AnyRead, .CopySource)])
    commands.copyBuffer(source, 0, output, base * #sizeof(u32), 4 * #sizeof(u32))
    commands.copyBuffer(source, 4 * #sizeof(u32), output, (base + GpuClusterCut.SeedHeader) * #sizeof(u32), 3 * #sizeof(u32))
    commands.barrier(Barrier.ofBuffer(output, .CopyDest, .ShaderWrite))
    cut.recordTraversal(ref commands)
    commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
    commands.copyBuffer(output, cast(u64, buckets[0].count) * #sizeof(u32), result, 0, #sizeof(u32))
    commands.barrier(Barrier.ofBuffer(output, .CopySource, .AnyRead))
    let ticket = expect submitList(gpu, ref commands)
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(result, 0, #sizeof(u32))
    let data = expect gpu.mapBuffer(result)
    return deref cast(*const u32, data.buffer)
}

// At a large offset the vertex stage rounds the world position before
// projection. The local bounds must still admit its visible triangle.
#[Swag.TestTag("integration.renderer.vulkan.clusterprecision")]
#test
{
    const Far = 1048576_f32
    let vertices: [3] Vector3 = [{3.0 / 64, -1.0 / 64, -1}, {5.0 / 64, 0, -1}, {3.0 / 64, 1.0 / 64, -1}]
    let bounds = Bounds{min: vertices[0], max: {vertices[1].x, vertices[2].y, -1}}
    var dag: MeshClusterDag
    dag.groups.add({bounds: bounds, reach: bounds, childCount: 1})
    dag.clusters.add({bounds: bounds, source: MeshPageCook.NoGroup, indexCount: 3, resident: true})
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var tables: ClusterCutTables
    defer tables.release(gpu)
    var cut: GpuClusterCut
    defer cut.release(gpu)
    let dags: [1] *const MeshClusterDag = [ref dag]
    expect tables.build(gpu, dags)
    let page: [1] ClusterPlacement = [{corner: 3, chunk: 0}]
    discard tables.setResidency(0, ref dag, page)
    expect tables.upload(gpu)

    var scene = screenCube()
    let primitive = ref scene.meshes[0].primitives[0]
    primitive.positions.clear()
    primitive.positions.add(vertices)
    primitive.indices.clear()
    primitive.indices.add([0_u32, 1, 2])
    scene.materials[0] = {baseColor: {1, 1, 1, 1}, unlit: true, doubleSided: true}
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    renderer.settings.solarSky.enabled = false
    renderer.settings.gpuCulling = false
    renderer.settings.samples = 1
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let viewHandle = renderer.createView()
    defer renderer.destroyView(viewHandle)
    var world: RenderWorld
    world.extract(ref scene)
    let model = world.instancesOf(0)[0]

    let proj = Matrix4x4.createOrthographic(-1.0 / 32, 1.0 / 32, -1.0 / 32, 1.0 / 32, 0.125, 3)
    for shift in [0.0_f32, Far, -Far]
    {
        // Shear the positively translated instance and mirror the negative one.
        var transform = Matrix4x4.createTranslation({shift, 0, 0})
        transform.m[0, 0] = shift < 0 ? -1 : 1
        transform.m[1, 0] = shift > 0 ? 0.25 : 0
        let toClip = Matrix4x4.createTranslation({-shift, 0, 0}).multiplied(proj)
        world.setTransform(model, transform)
        let host = RenderCamera{view: Matrix4x4.createTranslation({-shift, 0, 0}), projection: proj}
        expect renderer.renderViews(ref world, [RenderView{view: viewHandle, target: target, explicitCamera: ref host,
                                                            settings: renderer.settings, background: {0, 0, 0, 1}}])
        let image = expect Prism.readTarget(gpu, target)
        var covered = 0_u32
        for row in image.height
        {
            for column in image.width where image.pixelColor(column, row).r > 0
            {
                covered += 1
            }
        }

        Swag.require((covered != 0) == (shift != 0))
        let a = toClip.transformPoint(transform.transformPoint(vertices[0]))
        let b = toClip.transformPoint(transform.transformPoint(vertices[1]))
        Swag.require(shift ? a.x == 0 and Math.abs(b.x) == 4 : a.x == 1.5 and b.x == 2.5)
        let frustum = clusterFrustum(transform, toClip, bounds, 0)
        let view = MeshClusterView{frustum: frustum, transform: transform, eye: {shift, 0, 0}, pixels: 32, scale: 1, resident: true}
        let records = [Shading.CutView.of(view, 0)]
        let camera  = ClusterCutCamera{eye: view.eye, viewProjection: toClip}
        expect cut.prepare(gpu, ref tables, 0, records, [], camera: camera)
        let output = readCut(gpu, ref cut, cut.constants.listBase + cut.constants.listCapacity * 2)
        let seeded = seededPrecisionCut(gpu, ref cut, ref tables, transform, camera)
        Console.printf("cluster precision: offset %, raster clip x % to %, % covered pixels, % queued and % seeded clusters\n", shift, a.x, b.x, covered, output[0], seeded)
        let expected = shift ? 1_u32 : 0
        Swag.require(output[0] == expected and seeded == expected)
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// Run the native camera gate with no room for cluster values, so it must draw a classic level.
func gatedClassicLevel(gpu: IDevice, cut: *GpuClusterCut, tables: *ClusterCutTables, seeds: ClusterSeeding, source, result: BufferHandle, screenError: f32, hysteresis = 0.25_f32)->u32
{
    let eye        = Vector3{0, 0, 1 / screenError - 1}
    let projection = Matrix4x4.createPerspective(1, 1, 0.125, 3)
    let toClip     = Matrix4x4.createTranslation(-eye).multiplied(projection)
    let camera = ClusterCutCamera{eye: eye, perspective: true, viewProjection: toClip, lodEye: eye,
                                  pixels: 1, error: 1, hysteresis: hysteresis}
    var buckets: [3] ClusterCutBucket = [{draws: {capacity: 1}}, {draws: {capacity: 1}}, {draws: {capacity: 1}}]
    expect cut.prepare(gpu, tables, 0, [], buckets, seeding: seeds, camera: camera)
    let output = cut.output()
    let base   = cast(u64, cut.constants.seedBase)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
    cut.recordReset(ref commands)
    commands.barriers([Barrier.ofBuffer(output, .ShaderWrite, .CopyDest), Barrier.ofBuffer(source, .AnyRead, .CopySource)])
    commands.copyBuffer(source, 0, output, base * #sizeof(u32), 4 * #sizeof(u32))
    commands.copyBuffer(source, 4 * #sizeof(u32), output, (base + GpuClusterCut.SeedHeader) * #sizeof(u32), 3 * #sizeof(u32))
    commands.barrier(Barrier.ofBuffer(output, .CopyDest, .ShaderWrite))
    if cut.classicActive
    {
        commands.barrier(Barrier.ofBuffer(cut.classicHistory, .AnyRead, .ShaderWrite))
    }

    cut.recordTraversal(ref commands)
    if cut.classicActive
    {
        commands.barrier(Barrier.ofBuffer(cut.classicHistory, .ShaderWrite, .AnyRead))
    }

    commands.barrier(Barrier.ofBuffer(source, .CopySource, .AnyRead))
    commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
    commands.copyBuffer(output, cast(u64, buckets[0].count) * #sizeof(u32), result, 0, 3 * #sizeof(u32))
    commands.barrier(Barrier.ofBuffer(output, .CopySource, .AnyRead))
    let ticket = expect submitList(gpu, ref commands)
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(result, 0, 3 * #sizeof(u32))
    let counts = cast([*] const u32, (expect gpu.mapBuffer(result)).buffer)
    Swag.require(counts[0] == 0 and counts[1] + counts[2] == 1, "the native camera gate must draw exactly one classic LOD")
    return counts[2]
}

// Movement across the nominal threshold must refine once and stay fine until the exit threshold.
#[Swag.TestTag("integration.renderer.vulkan.classiclodhysteresis")]
#test
{
    let bounds = Bounds{min: {-0.25, -0.25, -1}, max: {0.25, 0.25, -1}}
    var dag: MeshClusterDag
    dag.groups.add({bounds: bounds, reach: bounds, childCount: 1})
    dag.clusters.add({bounds: bounds, source: MeshPageCook.NoGroup, indexCount: 3, resident: true})
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var tables: ClusterCutTables
    defer tables.release(gpu)
    let dags: [1] *const MeshClusterDag = [ref dag]
    expect tables.build(gpu, dags)
    expect tables.upload(gpu)

    let identity = Matrix4x4.createIdentity()
    var model: [9] Vector4
    for row in 4
    {
        model[row] = {identity.m[row, 0], identity.m[row, 1], identity.m[row, 2], identity.m[row, 3]}
    }

    let transform = expect gpu.createBuffer({size: #sizeof(model), usage: .Storage, memory: .Upload},
                                             Swag.makeSlice(cast([*] const u8, ref model), #sizeof(model)))
    defer gpu.destroyBuffer(transform)
    let descriptor = expect gpu.createBufferDescriptor(transform, 0, 0)
    defer gpu.destroyDescriptor(descriptor)
    var cull = CullRecord{}
    let cullBytes = Swag.makeSlice(cast([*] const u8, ref cull), #sizeof(cull))
    let cullBuffer = expect gpu.createBuffer({size: #sizeof(cull), usage: .Storage, memory: .Upload}, cullBytes)
    defer gpu.destroyBuffer(cullBuffer)
    let cullDescriptor = expect gpu.createBufferDescriptor(cullBuffer, 0, 0)
    defer gpu.destroyDescriptor(cullDescriptor)
    let seed: [7] u32 = [1, 1, 1, 1, 0, 0, 0]
    let source = expect gpu.createBuffer({size: #sizeof(seed), usage: .CopySource, memory: .Upload},
                                          Swag.makeSlice(cast([*] const u8, ref seed), #sizeof(seed)))
    defer gpu.destroyBuffer(source)
    let result = expect gpu.createBuffer({size: 3 * #sizeof(u32), usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(result)

    let gate = Shading.CutGate{levels: 2, center: [0, 0, -1]}
    let levels: [2] Shading.CutLevel = [{measure: 12, indices: 12}, {error: 1, measure: 6, indices: 6}]
    var gateWords: Array!{u32}
    gateWords.add(wordsOf(ref gate))
    gateWords.add(wordsOf(ref levels))
    let primitives: [1] Shading.CutPrimitive = [{mesh: 0, buckets: [0, Shading.CutNone], gates: [Shading.CutNone, 0], classic: [1, Shading.CutNone]}]
    let seeding = ClusterSeeding{primitives: primitives, gates: gateWords.toSlice(), feedbackWords: GpuClusterCut.FeedbackWords,
                                 seeds: 1, gatedSeeds: 1, cameraRuns: 2, slots: 1, drawTable: descriptor.index,
                                 cullTable: cullDescriptor.index, classicStride: 1}
    var cut: GpuClusterCut
    defer cut.release(gpu)
    for frame in 120
    {
        let level = gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, frame % 2 == 0 ? 0.99 : 1.01)
        Swag.require(level == (frame == 0 ? 1 : 0), "the classic level oscillates inside the hysteresis band")
    }

    var independent: GpuClusterCut
    defer independent.release(gpu)
    Swag.require(gatedClassicLevel(gpu, ref independent, ref tables, seeding, source, result, 0.99) == 1)
    Swag.require(gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, 0.76) == 0)
    Swag.require(gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, 0.74) == 1)

    Swag.require(gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, 1.01) == 0)
    let mapped = expect gpu.mapBuffer(cullBuffer)
    cast(*CullRecord, mapped.buffer).flags = 1 << CullRecord.GenerationShift
    expect gpu.flushBuffer(cullBuffer, 0, #sizeof(cull))
    Swag.require(gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, 0.99) == 1)

    Swag.require(gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, 1.01, hysteresis: 0.1) == 0)
    Swag.require(gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, 0.85, hysteresis: 0.1) == 1)
    for frame in 4
    {
        let coarse = frame % 2 == 0
        let level  = gatedClassicLevel(gpu, ref cut, ref tables, seeding, source, result, coarse ? 0.99 : 1.01, hysteresis: 0)
        Swag.require(level == (coarse ? 1 : 0), "disabling hysteresis must use the nominal threshold")
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// Each branch can stand on its coarse page or replace it with its original
// page. Replacing it when neither page is ready takes a chain of producers.
func clusterChains(branches, depth: u32)->MeshClusterDag
{
    var dag: MeshClusterDag
    let root = branches * depth
    let bounds = Bounds{min: {-0.25, -0.25, -0.25}, max: {0.25, 0.25, 0.25}}
    for group in root
    {
        let parent = Math.min(group + branches, root)
        dag.groups.add({bounds: bounds, reach: bounds, firstChild: group, childCount: 1,
                        firstParent: group, parentCount: 1})
        dag.parents.add(parent)
        dag.clusters.add({bounds: bounds, group: group, indexCount: 3,
                          source: group < branches ? MeshPageCook.NoGroup : group - branches})
    }

    dag.groups.add({bounds: bounds, reach: bounds, firstChild: root, childCount: branches})
    for branch in branches
    {
        dag.clusters.add({bounds: bounds, group: root, indexCount: 3, source: root - branches + branch, resident: true})
    }

    return dag
}

// Compare native cuts through catalogs built incrementally and rebuilt from scratch.
func checkAppendedClusterHeaders(meshes: u64, grows: bool)
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var dag = clusterChains(4, 1)
    for ref cluster, index in dag.clusters
    {
        cluster.resident = true
        cluster.place    = {chunk: 0, words: {first: cast(u32, index)}}
    }

    dag.prepareCutIndexBounds()
    var streaming: MeshStreaming
    streaming.meshes.resize(meshes)
    var dags: Array!{*const MeshClusterDag}
    for ref mesh, number in streaming.meshes
    {
        if number != 1 and number != 3
        {
            mesh.clusters = dag
        }

        dags.add(ref mesh.clusters)
    }

    var appended, rebuilt: ClusterCutTables
    defer appended.release(gpu)
    defer rebuilt.release(gpu)
    expect appended.build(gpu, dags.toSlice())
    var placements: Array!{ClusterPlacement}
    for source, number in dags where not source.isEmpty()
    {
        appended.setPageResidency(cast(u32, number), source, ref placements)
    }

    expect appended.upload(gpu)
    let buffer = appended.tables.buffer
    let residency = appended.residency.buffer
    let old = appended.meshes[2]
    appended.revision = 1
    streaming.meshes[3].clusters = dag
    streaming.meshes[1].clusters = dag
    streaming.newClusterHeaders.add([3_u32, 1])
    streaming.clusterRevision = 3
    Swag.require(expect appended.appendHeaders(gpu, ref streaming))
    Swag.require((appended.tables.buffer != buffer) == grows and (appended.residency.buffer != residency) == grows)
    Swag.require(appended.meshes[2].groups == old.groups and appended.meshes[2].residency == old.residency)

    expect rebuilt.build(gpu, dags.toSlice())
    for source, number in dags
    {
        rebuilt.setPageResidency(cast(u32, number), source, ref placements)
    }

    expect rebuilt.upload(gpu)
    let eye  = Vector3{0, 0, 2}
    let clip = Matrix4x4.createLookAt(eye, {}, {0, 1, 0}).multiplied(Matrix4x4.createPerspective(1.2, 1, 0.01, 20))
    let view = MeshClusterView{frustum: Frustum3.fromMatrix(clip), transform: Matrix4x4.createIdentity(), eye: eye,
                               pixels: 120, scale: 1, resident: true}
    let views = [Shading.CutView.of(view, 1), Shading.CutView.of(view, 2), Shading.CutView.of(view, 3)]
    var cut: GpuClusterCut
    defer cut.release(gpu)
    var reference: Array!{u32}
    for tables in [ref rebuilt, ref appended]
    {
        expect cut.prepare(gpu, tables, 0, views, [])
        let output = readCut(gpu, ref cut, cut.constants.listBase + cut.constants.listCapacity * 2)
        Swag.require(output[0] == 3 * dag.groups[dag.root()].childCount)
        var draws: Array!{u32}
        for ordinal in output[0]
        {
            let pair = cut.constants.listBase + ordinal * 2
            draws.add(output[pair] * cast(u32, dag.clusters.count) + output[pair + 1])
        }

        draws.sort()
        if reference.isEmpty()
        {
            reference = #move draws
        }
        else
        {
            Swag.require(draws.toSlice() == reference.toSlice())
        }
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// Exercise both preallocated headroom and replacement of both buffers on growth.
#[Swag.TestTag("integration.renderer.vulkan.clusterappend")]
#test
{
    checkAppendedClusterHeaders(14, false)
    checkAppendedClusterHeaders(6, true)
}

// Replay partial residency from both directions. The missing original pages
// prune chains of otherwise refined groups across workgroups; every branch
// must still select one resident page, with the CPU's final memberships.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Branches = 12_u32
    const Depth    = 12_u32
    var dag = clusterChains(Branches, Depth)
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var tables: ClusterCutTables
    defer tables.release(gpu)
    var cut: GpuClusterCut
    defer cut.release(gpu)
    let dags: [1] *const MeshClusterDag = [ref dag]
    expect tables.build(gpu, dags)

    let eye        = Vector3{0, 0, 2}
    let projection = Matrix4x4.createPerspective(1.2, 1, 0.01, 20)
    let frustum    = Frustum3.fromMatrix(Matrix4x4.createLookAt(eye, {}, {0, 1, 0}).multiplied(projection))
    let view       = MeshClusterView{frustum: frustum, transform: Matrix4x4.createIdentity(), eye: eye, pixels: 120, scale: 1, resident: true}
    let record     = Shading.CutView.of(view, 0)
    let records    = [record, record, record, record]
    var gpuDrawn, cpuDrawn: Array!{u32}
    var expected: Array!{f32}
    var converged = 0_u32
    for reverse in [false, true]
    {
        for branch in Branches
        {
            dag.clusters[branch].resident = reverse
        }

        for batch in 2_u32
        {
            for i in Branches / 2
            {
                let step = batch * (Branches / 2) + i
                let branch = reverse ? Branches - step - 1 : step
                dag.clusters[branch].resident = branch % 2 == 0
            }

            discard tables.setResidency(0, ref dag, [])
            expect tables.upload(gpu)
            dag.cut(ref expected, view)
            cpuDrawn.clear()
            discard dag.drawn(expected.toSlice(), frustum, ref cpuDrawn)
            cpuDrawn.sort()
            Swag.require(cpuDrawn.count == Branches)

            // Different queue widths vary how adjacent groups share workgroups.
            for views in [1_u32, cast(u32, records.count)]
            {
                expect cut.prepare(gpu, ref tables, 0, records[0 until views], [])
                let output = readCut(gpu, ref cut, cut.constants.listBase + cut.constants.listCapacity * 2)
                Swag.require(output[GpuClusterCut.VisitedWord] == dag.groups.count * views and output[GpuClusterCut.WidestWord] > 1)
                Swag.require(output[0] == Branches * views)
                converged += output[GpuClusterCut.PassesWord]
                for index in views
                {
                    let resident = cut.refineOf(index) + expected.count
                    for value, group in expected
                    {
                        Swag.require((output[resident + group] != 0) == (value > 0), "resident group differs from the CPU fixed point")
                    }

                    gpuDrawn.clear()
                    for pair in output[0] where output[cut.constants.listBase + pair * 2] == index
                    {
                        gpuDrawn.add(output[cut.constants.listBase + pair * 2 + 1])
                    }

                    gpuDrawn.sort()
                    Swag.require(gpuDrawn.toSlice() == cpuDrawn.toSlice(), "the resident cut lost or duplicated a branch")
                }
            }
        }
    }

    Console.printf("cluster chains: % groups, % cuts needed the per-view convergence step\n", dag.groups.count, converged)
}

// A small or exhausted late list keeps the uncovered clusters in the first
// phase. An exact-fit list keeps them all for the second phase.
#[Swag.TestTag("integration.renderer.vulkan.clusterbudget")]
#test
{
    const Branches = 4_u32
    const TailWords = 64_u64
    const Instance = 7_u32
    var dag = clusterChains(Branches, 1)
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var tables: ClusterCutTables
    defer tables.release(gpu)
    let dags: [1] *const MeshClusterDag = [ref dag]
    expect tables.build(gpu, dags)
    var placements: Array!{ClusterPlacement}
    for _, index in dag.clusters
    {
        placements.add({corner: cast(u32, index + 1) * 3, chunk: 0})
    }

    discard tables.setResidency(0, ref dag, placements.toSlice())
    expect tables.upload(gpu)

    let eye = Vector3{0, 0, 2}
    let projection = Matrix4x4.createPerspective(1.2, 1, 0.01, 20)
    let viewProjection = Matrix4x4.createLookAt(eye, {}, {0, 1, 0}).multiplied(projection)
    let view = MeshClusterView{frustum: Frustum3.fromMatrix(viewProjection), transform: Matrix4x4.createIdentity(),
                               eye: eye, pixels: 120, scale: 1, resident: true}
    var record = Shading.CutView.of(view, 0)
    record.flags |= Shading.CutView.Draw
    record.slot = Instance
    let records = [record]

    // A far depth at every sample lets every cluster in the late list pass its test.
    let depth: [2] f32 = [1, 1]
    let far = expect gpu.createTexture({width: 1, height: 1, format: .Rg32Float, mipmaps: false},
                                       Swag.makeSlice(cast([*] const u8, ref depth), #sizeof(depth)))
    defer gpu.destroyTexture(far)
    let pyramid = expect gpu.createTextureDescriptor(far)
    defer gpu.destroyDescriptor(pyramid)
    let sampler = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .Nearest})
    defer gpu.destroySampler(sampler)
    let sampled = expect gpu.createSamplerDescriptor(sampler)
    defer gpu.destroyDescriptor(sampled)
    let occlusion = ClusterOcclusion{occludes: true, history: true, viewProjection: viewProjection,
                                     width: 16, height: 16, sampler: sampled.index, buckets: 1}
    let camera = ClusterCutCamera{eye: eye, viewProjection: viewProjection}

    const Budget = 32_u32 * 1024 * 1024 / 8
    for room in [Branches, Branches - 1, 0_u32, Budget]
    {
        var cut: GpuClusterCut
        defer cut.release(gpu)
        var buckets: [2] ClusterCutBucket = [{draws: {capacity: Branches}}, {draws: {capacity: Branches}}]
        // Raise the candidate reservation without adding more views to the cut.
        let seeding = ClusterSeeding{tests: room == Budget ? 65_536_u64 * 512 : 0}
        expect cut.prepare(gpu, ref tables, 0, records, buckets, occlusion, seeding, camera)
        let testBase = cast(u64, cut.constants.testBase)
        if room != Budget
        {
            let previousLimit = gpu.features().maxStorageBufferBytes
            Gpu.Diagnostics.setStorageBufferLimit(device, (testBase + TailWords + room * 2) * #sizeof(u32))
            defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)
            if not room
            {
                let output   = cut.output()
                let entry    = cut.frames[0].outputDescriptor
                let capacity = cut.constants.testCapacity
                requireError(try cut.reserveTail(gpu, TailWords + 1), Errors.OverflowError)
                Swag.require(cut.output() == output and cut.frames[0].outputDescriptor == entry)
                Swag.require(cut.constants.testCapacity == capacity)
            }

            let tail = expect cut.reserveTail(gpu, TailWords)
            Swag.require(tail == testBase + room * 2)
        }

        Swag.require(cut.constants.testCapacity == room)

        // The previous view saw none of the clusters. Without a late test, a
        // cluster must draw early to remain visible in this frame.
        let visibility: [4] u32 = [Instance, 0, cut.stamp - 1, 0]
        expect gpu.writeBuffer(cut.visibility, 0, Swag.makeSlice(cast([*] const u8, ref visibility), #sizeof(visibility)))
        cut.constants.levels = 1
        cut.constants.pyramidSize = [1, 1]
        let bytes = testBase * #sizeof(u32)
        let output = cut.output()
        let readback = expect gpu.createBuffer({size: bytes + 4, usage: .CopyDest, memory: .Readback}, [])
        defer gpu.destroyBuffer(readback)

        var commands: CommandList
        commands.barriers([Barrier.ofBuffer(output, .AnyRead, .ShaderWrite), Barrier.ofBuffer(cut.visibility, .AnyRead, .ShaderWrite)])
        cut.record(ref commands)
        commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
        commands.copyBuffer(output, buckets[0].count * 4, readback, 0, 4)
        commands.barrier(Barrier.ofBuffer(output, .CopySource, .ShaderWrite))
        cut.recordOcclusion(ref commands, pyramid.index)
        commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
        commands.copyBuffer(output, 0, readback, 4, bytes)
        let ticket = expect submitList(gpu, ref commands)
        expect gpu.wait(ticket)
        expect gpu.invalidateBuffer(readback, 0, bytes + 4)
        let mapped = expect gpu.mapBuffer(readback)
        let counts = cast([*] const u32, mapped.buffer)
        let drawn = counts + 1
        let tested = Math.min(Branches, room)
        let args = cut.constants.seedBase + GpuClusterCut.LateTestArgs
        Swag.require(drawn[args] == (tested == 0 ? 0 : 1) and drawn[args + 1] == 1 and drawn[args + 2] == 1,
                     "the late dispatch did not match the recorded tests")
        Swag.require(counts[0] == Branches - tested, "a cluster without late storage was not drawn early")
        Swag.require(drawn[buckets[0].count] == Branches and drawn[buckets[1].count] == tested)
        var seen = 0_u32
        for index in Branches
        {
            let corner = drawn[buckets[0].commands + index * 5 + 3]
            let bit = 1_u32 << (corner / 3)
            Swag.require((seen & bit) == 0, "the cut emitted a duplicate cluster")
            seen |= bit
        }

        Swag.require(seen == ((1_u32 << Branches) - 1) << (Branches + 1), "the cut selected other clusters")
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

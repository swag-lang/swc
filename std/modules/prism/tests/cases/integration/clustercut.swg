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

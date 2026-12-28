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

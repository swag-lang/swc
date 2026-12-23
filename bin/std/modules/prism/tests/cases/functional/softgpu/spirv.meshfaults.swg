#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// Returns whether a module met a fault of `kind` whose message holds `text`.
func hasFault(module: *const SoftGpu.Spirv.Module, kind: SoftGpu.Spirv.FaultKind, text: string)->bool
{
    for ref fault in module.faults()
    {
        if fault.kind == kind and fault.message().contains(text)
        {
            return true
        }
    }

    return false
}

// Runs case `which` of `mesh-faults.mesh` after its task shader, with its guard or without it.
func runMeshFaults(which: u32, guarded: bool)->SoftGpu.Spirv.Module
{
    var task  = loadCheckedModule("mesh-faults-task.spv")
    var binds = TestBindings{}
    binds.setPush([0_u32, 1])
    var launched: SoftGpu.Spirv.TaskOutputs
    task.runTask(unwrap task.entry("main"), ref binds, {}, ref launched)
    requireNoFault(ref task)
    Swag.require(launched.payload[0] == 9)

    var module = loadCheckedModule("mesh-faults-mesh.spv")
    binds.setPush([which, guarded ? 1_u32 : 0])
    var mesh: SoftGpu.Spirv.MeshOutputs
    module.runMesh(unwrap module.entry("main"), ref binds, {}, ref launched, ref mesh)
    return module
}

// Requires that a case reports a fault of `kind` whose message holds `text`, and only it unless
// `others` is set, and that its guard leaves nothing to report.
func requireMeshFault(which: u32, kind: SoftGpu.Spirv.FaultKind, text: string, others = false)
{
    let bare = runMeshFaults(which, false)
    Swag.require(hasFault(ref bare, kind, text))
    Swag.require(others or bare.faults().count == 1)
    Swag.require(bare.faults()[0].stage == .Mesh)
    Swag.require(runMeshFaults(which, true).faults().count == 0)
}

// The workgroup declares its vertices and primitives once, together, before it writes them.
#test
{
    requireMeshFault(0, .Index, "writes vertex 0 before the workgroup declares its outputs")
    requireMeshFault(1, .Workgroup, "declares 9 vertices of at most 8")
    requireMeshFault(2, .Workgroup, "declares 5 primitives of at most 4", others: true)
    requireMeshFault(3, .Unset, "takes a count that was never set")
    requireMeshFault(4, .Workgroup, "reached by 3 of the 4 invocations of the workgroup", others: true)
    requireMeshFault(5, .Workgroup, "runs again in the same workgroup", others: true)
}

// Every output that the pipeline reads has a value.
#test
{
    requireMeshFault(6, .Unset, "ends without a value in component 0 of the Position output of vertex 3")
    requireMeshFault(7, .Unset, "ends without a value in component 1 of output location 0 of vertex 1")
    requireMeshFault(9, .Unset, "of the PrimitiveTriangleIndicesEXT output of primitive 0")
    requireMeshFault(10, .Unset, "of the PrimitiveTriangleIndicesEXT output of primitive 1")
    requireMeshFault(11, .Unset, "ends without a value in component 0 of output location 1 of primitive 0")
    requireMeshFault(14, .Unset, "of the CullPrimitiveEXT output of primitive 1")
}

// A primitive names a declared vertex, and no write goes past the declared counts.
#test
{
    requireMeshFault(8, .Index, "ends with primitive 0 naming vertex 4 of 4")
    requireMeshFault(15, .Index, "writes vertex 4 of a workgroup that declares 4")
    requireMeshFault(16, .Index, "writes primitive 3 of a workgroup that declares 2")
    requireMeshFault(17, .Index, "index 8 of 8 elements")
}

// The words of the payload that the task shader did not set have no value in the mesh shader either.
#test
{
    requireMeshFault(12, .Unset, "ends without a value in component 0 of output location 1 of primitive 0")
}

// A culled primitive may leave its outputs without a value.
#test
{
    Swag.require(runMeshFaults(13, false).faults().count == 0)
}

// Runs case `which` of `mesh-faults.task`.
func runTaskFaults(which: u32, guarded: bool)->SoftGpu.Spirv.Module
{
    var module = loadCheckedModule("mesh-faults-task.spv")
    var binds  = TestBindings{}
    binds.setPush([which, guarded ? 1_u32 : 0])
    var launched: SoftGpu.Spirv.TaskOutputs
    module.runTask(unwrap module.entry("main"), ref binds, {}, ref launched)
    return module
}

// Requires that a case of the task shader reports one fault of `kind` whose message holds `text`, and
// that its guard leaves nothing to report.
func requireTaskFault(which: u32, kind: SoftGpu.Spirv.FaultKind, text: string)
{
    let bare = runTaskFaults(which, false)
    Swag.require(bare.faults().count == 1 and hasFault(ref bare, kind, text))
    Swag.require(bare.faults()[0].stage == .Task)
    Swag.require(runTaskFaults(which, true).faults().count == 0)
}

// Every invocation of a task shader launches the mesh workgroups, with a grid that has a value.
#test
{
    requireTaskFault(1, .Workgroup, "ends without OpEmitMeshTasksEXT")
    requireTaskFault(2, .Workgroup, "reached by 1 of the 4 invocations of the workgroup")
    requireTaskFault(3, .Unset, "takes a count that was never set")
}

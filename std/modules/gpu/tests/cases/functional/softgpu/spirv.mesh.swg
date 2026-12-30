#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// Runs the task workgroup `place` of `mesh-launch.task`, which asks for `grid` mesh workgroups.
func launch(place: Gpu.SoftGpu.Spirv.MeshGroup, grid: [3] u32, spread: u32 = 0)->Gpu.SoftGpu.Spirv.TaskOutputs
{
    var module = loadModule("mesh-launch.spv", checked: true)
    var binds  = TestBindings{}
    binds.setPush([grid[0], grid[1], grid[2], spread])
    var result: #returntype
    module.runTask(unwrap module.entry("main"), ref binds, place, ref result)
    requireNoFault(ref module)
    return result
}

// The invocations of a task workgroup fill one payload, and the first one gives the grid.
#test
{
    let task = launch({grid: [5, 3, 1], group: [4, 2, 0], drawIndex: 6}, [2, 3, 4], spread: 50)
    Swag.require(task.grid == [2, 3, 4])
    requireWords(task.payload.toSlice(), [420, 421, 422, 423, bits(0.5), bits(-2.0), 10, 5, 6])

    // The payload of a workgroup does not outlive it, and a grid may be empty.
    let empty = launch({}, [0, 1, 1])
    Swag.require(empty.grid == [0, 1, 1])
    requireWords(empty.payload.toSlice()[0 until 4], [0, 1, 2, 3])
}

// An entry point describes its workgroup, what it may emit and its outputs.
#test
{
    let task  = loadModule("mesh-launch.spv")
    let first = unwrap task.entry("main")
    Swag.require(first.stage == .Task and first.localSize == [2, 2, 1])

    let mesh  = loadModule("mesh-quads.spv")
    let entry = unwrap mesh.entry("main")
    Swag.require(entry.stage == .Mesh and entry.localSize == [4, 1, 1])
    Swag.require(entry.meshTopology == .Triangles and entry.maxVertices == 6 and entry.maxPrimitives == 3)
    Swag.require(entry.writesPrimitiveId)

    // Location, components and whether the output is given once per primitive.
    let expected: [8] [3] u32 = [[0, 4, 0], [1, 2, 0], [2, 3, 0], [3, 2, 0], [4, 2, 0], [6, 2, 1], [7, 3, 1], [8, 1, 1]]
    Swag.require(entry.outputs.count == expected.count)
    for output, index in entry.outputs
    {
        Swag.require(output.location == expected[index][0] and output.components == expected[index][1])
        Swag.require(output.perPrimitive == (expected[index][2] == 1))
    }

    let shade = loadModule("mesh-shade.spv")
    for input in (unwrap shade.entry("main")).inputs
    {
        Swag.require(input.perPrimitive == (input.location != 0) and input.flat == input.perPrimitive)
    }
}

// Returns the float at component `c` of location `location` of the outputs `varyings`.
func varying(varyings: [..] const u32, location, c: u32)->f32 => cast #bit (f32, varyings[location * 4 + c])

// Several mesh workgroups emit vertices and primitives from the payload of one task workgroup: one
// invocation may write the vertex of another, and a primitive may ask not to be drawn.
#test
{
    let task   = launch({group: [1, 0, 0]}, [2, 2, 1])
    var module = loadModule("mesh-quads.spv", checked: true)
    var binds  = TestBindings{}
    let entry  = unwrap module.entry("main")
    var mesh: Gpu.SoftGpu.Spirv.MeshOutputs
    for group in 4_u32
    {
        let x = group & 1
        let y = group >> 1
        module.runMesh(entry, ref binds, {grid: [2, 2, 1], group: [x, y, 0]}, ref task, ref mesh)
        requireNoFault(ref module)
        Swag.require(mesh.vertices.count == 4 and mesh.primitives.count == 2)
        for ref vertex, index in mesh.vertices
        {
            let v = cast(u32, index)
            Swag.require(vertex.position == [0.5, -2, cast(f32, v), 1])
            Swag.require(vertex.pointSize == 1)
            Swag.require(varying(vertex.varyings, 0, 0) == cast(f32, 100 + v) and varying(vertex.varyings, 0, 1) == 10)
            Swag.require(varying(vertex.varyings, 0, 2) == cast(f32, y) and varying(vertex.varyings, 0, 3) == 0.25)
            Swag.require(vertex.varyings[4] == 0 - #wrap v and vertex.varyings[5] == x)
            Swag.require(varying(vertex.varyings, 2, 0) == 10 and
                         varying(vertex.varyings, 2, 1) == 1 and
                         varying(vertex.varyings, 2, 2) == 0)
            Swag.require(varying(vertex.varyings, 3, 0) == cast(f32, v) and varying(vertex.varyings, 3, 1) == 0.5)
            Swag.require(varying(vertex.varyings, 4, 0) == cast(f32, v ^ 1) and varying(vertex.varyings, 4, 1) == 1.5)
            Swag.require(vertex.varyings[6 * 4] == 0)
        }

        for ref primitive, index in mesh.primitives
        {
            let p = cast(u32, index)
            Swag.require(primitive.vertices == [p, p + 1, p + 2])
            Swag.require(primitive.primitiveId == 40 + 2 * x + p)
            Swag.require(primitive.culled == (p == 1 and y == 1))
            Swag.require(primitive.varyings[6 * 4] == p + 7 and primitive.varyings[6 * 4 + 1] == x * 4 + p)
            Swag.require(varying(primitive.varyings, 7, 0) == cast(f32, p) and varying(primitive.varyings, 7, 2) == 3)
            Swag.require(varying(primitive.varyings, 8, 0) == 2)
            Swag.require(primitive.varyings[0] == 0)
        }
    }
}

// A module without checks gives the same outputs.
#test
{
    let task    = launch({}, [1, 1, 1])
    var checked = loadModule("mesh-quads.spv", checked: true)
    var plain   = loadModule("mesh-quads.spv")
    var binds   = TestBindings{}
    var a, b: Gpu.SoftGpu.Spirv.MeshOutputs
    checked.runMesh(unwrap checked.entry("main"), ref binds, {}, ref task, ref a)
    plain.runMesh(unwrap plain.entry("main"), ref binds, {}, ref task, ref b)
    Swag.require(a.vertices.count == b.vertices.count and a.primitives.count == b.primitives.count)
    for i in a.vertices.count
    {
        requireWords(a.vertices[i].varyings, b.vertices[i].varyings)
        Swag.require(a.vertices[i].position == b.vertices[i].position)
    }

    for i in a.primitives.count
    {
        requireWords(a.primitives[i].varyings, b.primitives[i].varyings)
        Swag.require(a.primitives[i].vertices == b.primitives[i].vertices)
    }
}

// Lines and points, and a workgroup that emits nothing after one that did.
#test
{
    var binds = TestBindings{}
    var mesh: Gpu.SoftGpu.Spirv.MeshOutputs
    let names = ["mesh-lines.spv", "mesh-points.spv"]
    for name, which in names
    {
        var module = loadModule(name, checked: true)
        let entry  = unwrap module.entry("main")
        Swag.require(entry.meshTopology == (which ? Gpu.SoftGpu.Spirv.MeshTopology.Points : .Lines))
        binds.setPush([1_u32])
        module.runMesh(entry, ref binds, {}, null, ref mesh)
        Swag.require(mesh.vertices.count == 3 and mesh.primitives.count == 3)
        for i in 3_u32
        {
            let vertices = which ? [2 - i, 0, 0] : [i, (i + 1) % 3, 0]
            Swag.require(mesh.primitives[i].vertices == vertices and not mesh.primitives[i].culled)
            Swag.require(mesh.vertices[i].pointSize == (which ? cast(f32, i) + 2 : 1))
        }

        binds.setPush([0_u32])
        module.runMesh(entry, ref binds, {}, null, ref mesh)
        Swag.require(mesh.vertices.count == 0 and mesh.primitives.count == 0)
        requireNoFault(ref module)
    }
}

// A fragment shader reads what the mesh shader gives once per primitive as any other input.
#test
{
    var module = loadModule("mesh-shade.spv", checked: true)
    var binds  = TestBindings{}
    var quad: Gpu.SoftGpu.Spirv.FragmentQuad
    for ref lane in quad.inputs
    {
        lane.primitiveId         = 41
        lane.varyings[6 * 4]     = 8
        lane.varyings[7 * 4 + 1] = bits(2.0)
        lane.varyings[8 * 4]     = bits(0.5)
    }

    module.runFragmentQuad(unwrap module.entry("main"), ref binds, ref quad)
    requireNoFault(ref module)
    for ref lane in quad.outputs
    {
        Swag.require(colorF(lane, 0, 0) == 41 and
                     colorF(lane, 0, 1) == 8 and
                     colorF(lane, 0, 2) == 2 and
                     colorF(lane, 0, 3) == 0.5)
    }
}

// The mesh shaders of the other extension, and an output that starts with a value, are refused.
#test
{
    var words = loadWords("mesh-quads.spv")
    var at    = findOp(words.toSlice(), 15)

    // The execution model of `SPV_NV_mesh_shader`.
    words[at + 1] = 5268
    Swag.require(parseFailure(words.toSlice()) == "unsupported execution model 5268")
    words[at + 1] = 5365
    Swag.require(parseFailure(words.toSlice()).isEmpty())

    // Give the first output variable an initial value.
    while (words[at] & 0xFFFF) != 59 or words[at + 3] != 3
    {
        at += words[at] >> 16
    }

    words[at] = (5 << 16) | 59
    words.insertAt(at + 4, words[at + 2])
    Swag.require(parseFailure(words.toSlice()) == "unsupported initial value of a mesh shader output")
}

// The invocations of a task or mesh workgroup form subgroups as those of a compute shader do, the last
// one partial.
#test
{
    for stage in 2
    {
        for checked in [false, true]
        {
            let name   = stage ? "mesh-subgroups-mesh.spv" : "mesh-subgroups-task.spv"
            var module = loadModule(name, checked)
            var binds  = TestBindings{}
            let out    = binds.addZeroBuffer(0, 0, 0, 48)
            let entry  = unwrap module.entry("main")
            if stage
            {
                var mesh: Gpu.SoftGpu.Spirv.MeshOutputs
                module.runMesh(entry, ref binds, {}, null, ref mesh)
            }
            else
            {
                var task: Gpu.SoftGpu.Spirv.TaskOutputs
                module.runTask(entry, ref binds, {}, ref task)
            }

            requireNoFault(ref module)
            for i in 6_u32
            {
                let id     = i % 4
                let below  = (1_u32 << id) - 1
                let ballot = i % 2 ? 0_u32 : (i < 4 ? 5_u32 : 1)
                let expected: [8] u32 = [id, i / 4, 2, 4, below, 15 - below, i < 4 ? 10 : 11, ballot]
                for word in 8_u32
                {
                    Swag.require(binds.word(out, i * 8 + word) == expected[word])
                }
            }
        }
    }
}

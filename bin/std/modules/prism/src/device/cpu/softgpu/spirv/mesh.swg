#global namespace SoftGpu.Spirv

using Swag, Core

// Task and mesh shaders (SPV_EXT_mesh_shader).
//
// Both run as workgroups, like a compute shader. The payload of a task shader and the outputs of a
// mesh shader belong to the whole workgroup, so they live in the workgroup memory, after the shared
// variables. The run of a group reads them there once every invocation is done.

// Primitives that a mesh shader emits.
public enum MeshTopology
{
    Points        // One vertex for each primitive.
    Lines         // Two vertices for each primitive.
    Triangles     // Three vertices for each primitive.
}

// The workgroup of a task or mesh shader to run, in its grid.
public struct MeshGroup
{
    public
    {
        grid:      [3] u32 = [1, 1, 1]     // Size of the grid of workgroups, the value of `NumWorkgroups`.
        group:     [3] u32     // Position of the workgroup in the grid, the value of `WorkgroupId`.
        drawIndex: u32         // Value of `DrawIndex`.
        viewIndex: u32         // Value of `ViewIndex`.
    }
}

// What a task shader workgroup hands to the mesh shader workgroups that it launches.
public struct TaskOutputs
{
    public
    {
        grid:    [3] u32         // Size of the grid of mesh shader workgroups to run. A zero launches none.
        payload: Array!{u32}     // Words of the payload, without padding between the members.
    }

    payloadUnset: Array!{u32}     // The bits of `payload` that hold no value, for a checked module.
}

// A primitive that a mesh shader workgroup emitted.
public struct MeshPrimitive
{
    public
    {
        vertices:      [3] u32     // Positions of its vertices in [[Prism.SoftGpu.Spirv.MeshOutputs.vertices]]: one for a point, two for a line, three for a triangle.
        culled:        bool        // Not to be drawn: the shader set `CullPrimitiveEXT`, or named a vertex that it does not emit.
        primitiveId:   u32         // Value of `PrimitiveId`, zero when unwritten.
        layer:         u32         // Value of `Layer`, zero when unwritten.
        viewportIndex: u32         // Value of `ViewportIndex`, zero when unwritten.
        varyings:      [LocationWords] u32     // Outputs given once per primitive by location, four words per location.
    }
}

// What a mesh shader workgroup emitted.
public struct MeshOutputs
{
    public
    {
        vertices:   Array!{VertexOutputs}     // The vertices that the workgroup declared.
        primitives: Array!{MeshPrimitive}     // The primitives that the workgroup declared, in the order of their index.
    }
}

// Execution modes of a task or mesh entry point, as declared.
struct MeshModes
{
    localSizeIds:  [3] u32     // Constants of the workgroup size, zero when the module gives literals.
    topology:      MeshTopology
    maxVertices:   u32
    maxPrimitives: u32
}

// The payload of an entry point in the workgroup memory.
struct MeshPayload
{
    first: u32
    words: u32
}

// An output array of a mesh shader in the workgroup memory.
struct MeshRange
{
    first:        u32
    words:        u32
    stride:       u32      // Words of one element.
    perPrimitive: bool     // The elements are primitives, not vertices.
}

// What the invocations of a task or mesh shader workgroup declared together.
struct MeshState
{
    declared: bool        // The instruction that gives `counts` ran.
    payload:  bool        // The mesh shader workgroups receive the payload.
    unknown:  bool        // A count was never set, which is a fault by itself: the outputs are not checked against it.
    counts:   [3] u32     // The grid that a task shader launches, or the vertices and the primitives of a mesh shader.
    limits:   [3] u32     // The largest counts that the shader may declare.
}

public impl EntryPoint
{
    // Returns the words of the payload that a task entry point fills or a mesh one receives.
    mtd const payloadWords()->u32 => .payload.words
}

impl Decoder
{
    // Returns whether a variable is an output of a mesh shader.
    mtd isMeshOutput(id, storage: u32)->bool
    {
        if storage != cast(u32, SpvStorage.Output)
        {
            return false
        }

        for ref entry in .entries where entry.stage == .Mesh
        {
            if entry.interfaceIds.contains(id)
            {
                return true
            }
        }

        return false
    }

    // Returns the storage class whose memory holds a variable: the one of the workgroup for a payload
    // and for an output of a mesh shader, which every invocation of the group can write.
    mtd variableStorage(id, storage, len: u32)->SpvStorage fail
    {
        if storage == cast(u32, SpvStorage.TaskPayloadWorkgroupEXT)
        {
            return .Workgroup
        }

        if not .isMeshOutput(id, storage)
        {
            return cast(SpvStorage, storage)
        }

        if len > 4
        {
            fail reject("unsupported initial value of a mesh shader output")
        }

        return .Workgroup
    }

    // Records an execution mode of a task or mesh entry point.
    mtd meshMode(modes: *MeshModes, at: u32)
    {
        switch .word(at, 2)
        {
        case 38:   modes.localSizeIds = [.word(at, 3), .word(at, 4), .word(at, 5)]
        case 26:   modes.maxVertices = .word(at, 3)
        case 5270: modes.maxPrimitives = .word(at, 3)
        case 27:   modes.topology = .Points
        case 5269: modes.topology = .Lines
        case 5298: modes.topology = .Triangles
        default:   break
        }
    }

    // Gives an entry point its execution modes, once the constants that they name are known.
    mtd applyMeshModes(entry: *EntryPoint, modes: MeshModes)
    {
        entry.meshTopology  = modes.topology
        entry.maxVertices   = modes.maxVertices
        entry.maxPrimitives = modes.maxPrimitives
        if modes.localSizeIds[0]
        {
            for axis in 3
            {
                entry.localSize[axis] = .ids[modes.localSizeIds[axis]].cv
            }
        }
    }

    // Returns whether an interface variable holds a value for each primitive, not for each vertex.
    // The members of a block carry the decoration together.
    mtd isPerPrimitive(id: u32)->bool
    {
        if .hasDeco(id, .PerPrimitiveEXT)
        {
            return true
        }

        switch cast(SpvBuiltIn, .decoValue(id, .BuiltIn, NoValue))
        {
        case SpvBuiltIn.PrimitivePointIndicesEXT, SpvBuiltIn.PrimitiveLineIndicesEXT,
             SpvBuiltIn.PrimitiveTriangleIndicesEXT:
            return true

        default: break
        }

        var info = .typeOf(.typeOf(.ids[id].type).elem)
        if info.kind == .Array
        {
            info = .typeOf(info.elem)
        }

        return info.kind == .Struct and info.count != 0 and .mod.members[info.first].perPrimitive
    }

    // Marks the leaves of the fragment input `id`, from `first`, when it holds a value for each primitive.
    mtd markPerPrimitive(entry: *EntryPoint, id: u32, first: u64)
    {
        if not .isPerPrimitive(id)
        {
            return
        }

        for i in first until entry.leaves.count
        {
            entry.leaves[i].perPrimitive = true
            entry.leaves[i].flat         = true
        }
    }

    // Returns a bit for each member of the output block `variable` that some instruction writes.
    mtd writtenMembers(variable: u32)->u64
    {
        var elements: Array!{u32}
        var result = 0_u64
        var at     = .functionAt.count ? .functionAt[0] : cast(u32, .words.count)
        while at < .words.count
        {
            let len = .words[at] >> 16
            switch cast(SpvOp, .words[at] & 0xFFFF)
            {
            case SpvOp.AccessChain, SpvOp.InBoundsAccessChain:

                // The first index selects the vertex or the primitive, the next one the member.
                let base   = .word(at, 3)
                let member = base == variable ? 5_u32 : 4_u32
                if base != variable and not elements.contains(base)
                {
                    break
                }

                if len > member
                {
                    result |= 1_u64 << (.ids[.word(at, member)].cv & 63)
                }
                else
                {
                    elements.add(.word(at, 2))
                }

            case SpvOp.Store, SpvOp.CopyMemory:
                if .word(at, 1) == variable or elements.contains(.word(at, 1))
                {
                    result = Swag.U64.Max
                }

            case SpvOp.FunctionCall:
                for i in 4 until len
                {
                    if .word(at, i) == variable or elements.contains(.word(at, i))
                    {
                        result = Swag.U64.Max
                    }
                }

            default:
                break
            }

            at += len
        }

        return result
    }

    // Adds the interface variable `id` to a task or mesh entry point when it lives in the workgroup
    // memory, and returns whether it does.
    mtd addMeshInterface(entry: *EntryPoint, id: u32)->bool fail
    {
        let variable = .ids[id]
        let storage  = .typeOf(variable.type).storage
        let pointee  = .typeOf(variable.type).elem
        if storage == cast(u32, SpvStorage.TaskPayloadWorkgroupEXT)
        {
            entry.payload = {variable.ptrW1, .typeOf(pointee).words}
            return true
        }

        if entry.stage != .Mesh or storage != cast(u32, SpvStorage.Output)
        {
            return false
        }

        let array = .typeOf(pointee)
        if array.kind != .Array
        {
            fail reject("a mesh shader output is not an array")
        }

        let element = .typeOf(array.elem)
        var range   = MeshRange{variable.ptrW1, array.words, element.words, .isPerPrimitive(id)}
        .mod.meshRanges.add(range)

        let first   = entry.leaves.count
        let builtIn = .decoValue(id, .BuiltIn, NoValue)
        .addLeaves(entry, array.elem, variable.ptrW1, true, .decoValue(id, .Location, 0), .decoValue(id, .Component), builtIn, .hasDeco(id, .Flat), .hasDeco(id, .NoPerspective), .hasDeco(id, .Centroid), .hasDeco(id, .Sample))
        let written = element.kind == .Struct ? .writtenMembers(id) : Swag.U64.Max
        for i in first until entry.leaves.count
        {
            let leaf = ref entry.leaves[i]
            leaf.stride       = range.stride
            leaf.perPrimitive = range.perPrimitive
            leaf.flat         = leaf.flat or range.perPrimitive
            leaf.written      = true
            if element.kind != .Struct
            {
                continue
            }

            for m in element.count
            {
                let member = ref .mod.members[element.first + m]
                let offset = leaf.slot - range.first
                if offset >= member.wordOffset and offset < member.wordOffset + .typeOf(member.type).words
                {
                    leaf.written = (written & (1_u64 << (m & 63))) != 0
                }
            }

            if leaf.builtIn == cast(u32, SpvBuiltIn.PrimitiveId)
            {
                entry.writesPrimitiveId = leaf.written
            }
        }

        return true
    }

    // Emits `OpEmitMeshTasksEXT`, which ends the invocation, or `OpSetMeshOutputsEXT`.
    mtd emitMeshInstruction(at, len: u32, opcode: SpvOp)
    {
        if opcode == SpvOp.SetMeshOutputsEXT
        {
            .op(.MeshOutputs)
            .emit(.slotOf(.word(at, 1)))
            .emit(.slotOf(.word(at, 2)))
            return
        }

        .op(.MeshTasks)
        .emit(.slotOf(.word(at, 1)))
        .emit(.slotOf(.word(at, 2)))
        .emit(.slotOf(.word(at, 3)))
        .emit(len > 4 ? 1 : 0)
        .op(.Terminate)
    }
}

impl Machine
{
    // Runs the instruction at `pc` by which a workgroup declares what it launches or emits, for the
    // invocations that wait there, and returns its length.
    //
    // The first invocation gives the counts. A mesh shader never emits more than its arrays hold.
    mtd declareMesh(mod: *const Module, pc: u32)->u32
    {
        let rec     = mod.code.storage() + pc
        let tasks   = cast(Ins, rec[0]) == Ins.MeshTasks
        let count   = tasks ? 3_u32 : 2_u32
        let length  = tasks ? 5_u32 : 3_u32
        var lead    = NoValue
        var reached = 0_u32
        for i in .laneCount
        {
            if .lanes[i].blocked and .lanes[i].pc == pc
            {
                lead    = Math.min(lead, i)
                reached += 1
            }
        }

        let lane = ref .lanes[lead]
        if mod.checked
        {
            if .mesh.declared
            {
                if let fault = .report(mod, lane, .Workgroup)
                {
                    fault.detail = "runs again in the same workgroup"
                }
            }
            else if reached != .laneCount
            {
                if let fault = .report(mod, lane, .Workgroup)
                {
                    fault.detail = Format.toString("reached by % of the % invocations of the workgroup", reached, .laneCount)
                }
            }

            for i in count where lane.unset[rec[1 + i]] != 0
            {
                .reportUnset(mod, lane, "takes a count that was never set")
                .mesh.unknown = true
                break
            }
        }

        if .mesh.declared
        {
            return length
        }

        .mesh.declared = true
        .mesh.payload  = tasks and rec[4] != 0
        for i in count
        {
            let wanted = lane.mem[rec[1 + i]]
            .mesh.counts[i] = Math.min(wanted, .mesh.limits[i])
            if mod.checked and wanted > .mesh.limits[i] and lane.unset[rec[1 + i]] == 0
            {
                if let fault = .report(mod, lane, .Workgroup)
                {
                    fault.detail = Format.toString("declares % % of at most %", wanted, i ? "primitives" : "vertices", .mesh.limits[i])
                }
            }
        }

        return length
    }

    // Checks a write of `words` words at `at` of the workgroup memory against the vertices and the
    // primitives that a mesh shader declared.
    mtd checkMeshWrite(mod: *const Module, lane: *Lane, at, words: u32)
    {
        for ref range in mod.meshRanges
        {
            if at < range.first or at >= range.first + range.words
            {
                continue
            }

            let element = (at + words - 1 - range.first) / range.stride
            let count   = .mesh.counts[range.perPrimitive ? 1 : 0]
            if .mesh.unknown or (.mesh.declared and element < count)
            {
                return
            }

            if let fault = .report(mod, lane, .Index)
            {
                let kind = range.perPrimitive ? "primitive" : "vertex"
                fault.detail = .mesh.declared ?
                               Format.toString("writes % % of a workgroup that declares %", kind, element, count) :
                               Format.toString("writes % % before the workgroup declares its outputs", kind, element)
            }

            return
        }
    }

    // Reports the outputs of a finished mesh shader workgroup that are left without a value, and the
    // primitives that name a vertex past the declared ones.
    //
    // A vertex that no primitive names, and a culled primitive, draw nothing: they may hold anything.
    mtd checkMeshOutputs(mod: *const Module, entry: *const EntryPoint)
    {
        if .mesh.unknown
        {
            return
        }

        let lane     = ref .lanes[0]
        let vertices = .mesh.counts[0]
        var used: Array!{bool}
        used.resize(vertices)

        for p in .mesh.counts[1]
        {
            var culled = false
            for ref leaf in entry.leaves where leaf.builtIn == cast(u32, SpvBuiltIn.CullPrimitiveEXT) and leaf.written
            {
                let at = leaf.slot + p * leaf.stride
                culled = .shared[at] != 0 and .sharedUnset[at] == 0
            }

            for ref leaf in entry.leaves where leaf.output and leaf.perPrimitive and leaf.written and not culled
            {
                .checkMeshLeaf(mod, lane, leaf, p)
                if not isPrimitiveIndices(leaf.builtIn)
                {
                    continue
                }

                for i in leaf.words
                {
                    let at    = leaf.slot + p * leaf.stride + i
                    let index = .shared[at]
                    if .sharedUnset[at] != 0
                    {
                        continue
                    }

                    if index < vertices
                    {
                        used[index] = true
                        continue
                    }

                    if let fault = .report(mod, lane, .Index)
                    {
                        fault.detail = Format.toString("ends with primitive % naming vertex % of %", p, index, vertices)
                    }
                }
            }
        }

        for ref leaf in entry.leaves where leaf.output and not leaf.perPrimitive and leaf.written
        {
            // What the pipeline never reads does not count, as for a vertex shader.
            let read = leaf.builtIn == NoValue or
                       leaf.builtIn == cast(u32, SpvBuiltIn.Position) or
                       (leaf.builtIn == cast(u32, SpvBuiltIn.PointSize) and entry.meshTopology == .Points)
            for v in vertices where read and used[v]
            {
                .checkMeshLeaf(mod, lane, leaf, v)
            }
        }
    }

    // Reports an output of the vertex or primitive `element` that is left without a value.
    mtd checkMeshLeaf(mod: *const Module, lane: *Lane, leaf: *const InterfaceLeaf, element: u32)
    {
        for i in leaf.words where .sharedUnset[leaf.slot + element * leaf.stride + i] != 0
        {
            if let fault = .report(mod, lane, .Unset)
            {
                let kind = leaf.perPrimitive ? "primitive" : "vertex"
                fault.detail = leaf.builtIn == NoValue ?
                               Format.toString("ends without a value in component % of output location % of % %", leaf.component + i, leaf.location, kind, element) :
                               Format.toString("ends without a value in component % of the % output of % %", i, builtInName(leaf.builtIn), kind, element)
            }

            return
        }
    }
}

// Returns whether a built-in holds the vertices of the primitives of a mesh shader.
func isPrimitiveIndices(builtIn: u32)->bool
{
    return builtIn >= cast(u32, SpvBuiltIn.PrimitivePointIndicesEXT) and builtIn <= cast(u32, SpvBuiltIn.PrimitiveTriangleIndicesEXT)
}

private impl Module
{
    // Prepares the workgroup `place` of a task or mesh shader: its memory, its invocations and their
    // inputs. The workgroup memory starts zeroed.
    mtd beginGroup(entry: *const EntryPoint, bindings: IBindings, place: MeshGroup)
    {
        let size        = entry.localSize
        let invocations = size[0] * size[1] * size[2]
        .machine.begin(me, bindings, invocations, false)
        .machine.stage = entry.stage
        .machine.mesh  = {}
        if .checked
        {
            Memory.copy(.machine.sharedUnset.storage(), .sharedUnset.storage(), cast(u64, .sharedWords) * 4)
        }

        for li in invocations
        {
            let lane  = ref .machine.lanes[li]
            let local = [li % size[0], (li / size[0]) % size[1], li / (size[0] * size[1])]
            let world = [place.group[0] * size[0] + local[0], place.group[1] * size[1] + local[1], place.group[2] * size[2] + local[2]]
            .machine.start(me, lane, entry.function)
            lane.invocation = world
            for ref leaf in entry.leaves where not leaf.output and leaf.builtIn != NoValue
            {
                var value: [4] u32
                switch cast(SpvBuiltIn, leaf.builtIn)
                {
                case SpvBuiltIn.LocalInvocationId:    value = [local[0], local[1], local[2], 0]
                case SpvBuiltIn.WorkgroupId:          value = [place.group[0], place.group[1], place.group[2], 0]
                case SpvBuiltIn.GlobalInvocationId:   value = [world[0], world[1], world[2], 0]
                case SpvBuiltIn.NumWorkgroups:        value = [place.grid[0], place.grid[1], place.grid[2], 0]
                case SpvBuiltIn.LocalInvocationIndex: value[0] = li
                case SpvBuiltIn.WorkgroupSize:        value = [size[0], size[1], size[2], 0]
                case SpvBuiltIn.DrawIndex:            value[0] = place.drawIndex
                case SpvBuiltIn.ViewIndex:            value[0] = place.viewIndex
                default: break
                }

                for i in leaf.words
                {
                    lane.mem[leaf.slot + i] = value[i]
                }
            }
        }
    }

    // Copies `count` words of an output of the vertex or primitive `element` to `target`.
    mtd readLeaf(leaf: *const InterfaceLeaf, element, count: u32, target: [*] u32)
    {
        Memory.copy(target, .machine.shared.storage() + leaf.slot + element * leaf.stride, cast(u64, count) * 4)
    }
}

public impl Module
{
    // Runs one workgroup of a task entry point, and writes the grid of mesh shader workgroups that it
    // launches and their payload to `outputs`.
    //
    // The invocations advance together between barriers, as those of
    // [[Prism.SoftGpu.Spirv.Module.runCompute]]. The caller runs the grid with
    // [[Prism.SoftGpu.Spirv.Module.runMesh]].
    mtd runTask(entry: *const EntryPoint, bindings: IBindings, place: MeshGroup, outputs: *TaskOutputs)
    {
        .beginGroup(entry, bindings, place)
        let state = ref .machine.mesh
        state.limits = [NoValue, NoValue, NoValue]
        .machine.schedule(me, bindings)
        if .checked and not state.declared
        {
            if let fault = .machine.report(me, ref .machine.lanes[0], .Workgroup)
            {
                fault.detail = "ends without OpEmitMeshTasksEXT"
            }
        }

        outputs.grid = state.counts
        outputs.payload.clear()
        outputs.payloadUnset.clear()
        if not state.payload
        {
            return
        }

        let first = entry.payload.first
        let last  = first + entry.payload.words
        outputs.payload.add(.machine.shared.toSlice()[first until last])
        if .checked
        {
            outputs.payloadUnset.add(.machine.sharedUnset.toSlice()[first until last])
        }
    }

    // Runs one workgroup of a mesh entry point, and writes what it emits to `outputs`.
    //
    // `task` holds the payload of the task shader workgroup that launched it, null without a task
    // shader. A workgroup that does not execute `OpSetMeshOutputsEXT` emits nothing. The outputs that
    // the shader leaves unwritten read zero, and the point size one.
    mtd runMesh(entry: *const EntryPoint, bindings: IBindings, place: MeshGroup, task: maybe *const TaskOutputs, outputs: *MeshOutputs)
    {
        .beginGroup(entry, bindings, place)
        .machine.mesh.limits = [entry.maxVertices, entry.maxPrimitives, 0]
        if task
        {
            let words = Math.min(task.payload.count, entry.payload.words)
            Memory.copy(.machine.shared.storage() + entry.payload.first, task.payload.storage(), words * 4)
            if .checked
            {
                // The payload of an unchecked module does not tell what it holds.
                let known = task.payloadUnset.count == task.payload.count
                let unset = .machine.sharedUnset.storage() + entry.payload.first
                for i in words
                {
                    unset[i] = known ? task.payloadUnset[i] : 0
                }
            }
        }

        .machine.schedule(me, bindings)
        if .checked
        {
            .machine.checkMeshOutputs(me, entry)
        }

        let vertices   = .machine.mesh.counts[0]
        let primitives = .machine.mesh.counts[1]
        outputs.vertices.resize(vertices)
        outputs.primitives.resize(primitives)
        for v in vertices
        {
            let vertex = ref outputs.vertices[v]
            deref vertex     = {}
            vertex.pointSize = 1.0
            for ref leaf in entry.leaves where leaf.output and not leaf.perPrimitive and leaf.written
            {
                .readVertexLeaf(leaf, v, vertex)
            }
        }

        for p in primitives
        {
            let primitive = ref outputs.primitives[p]
            deref primitive = {}
            for ref leaf in entry.leaves where leaf.output and leaf.perPrimitive and leaf.written
            {
                .readPrimitiveLeaf(leaf, p, primitive)
            }

            for i in cast(u32, entry.meshTopology) + 1
            {
                primitive.culled = primitive.culled or primitive.vertices[i] >= vertices
            }
        }
    }
}

private impl Module
{
    // Reads an output of vertex `index` of the workgroup that ran last.
    mtd readVertexLeaf(leaf: *const InterfaceLeaf, index: u32, vertex: *VertexOutputs)
    {
        switch leaf.builtIn
        {
        case NoValue:
            if leaf.location < MaxLocations
            {
                .readLeaf(leaf, index, leaf.words, vertex.varyings.buffer + leaf.location * 4 + leaf.component)
            }

        case cast(u32, SpvBuiltIn.Position):
            .readLeaf(leaf, index, 4, cast([*] u32, cast(*void, vertex.position.buffer)))

        case cast(u32, SpvBuiltIn.PointSize):
            .readLeaf(leaf, index, 1, cast([*] u32, cast(*void, ref vertex.pointSize)))

        case cast(u32, SpvBuiltIn.ClipDistance):
            .readLeaf(leaf, index, Math.min(leaf.words, 8), cast([*] u32, cast(*void, vertex.clipDistance.buffer)))

        default:
            break
        }
    }

    // Reads an output of primitive `index` of the workgroup that ran last.
    mtd readPrimitiveLeaf(leaf: *const InterfaceLeaf, index: u32, primitive: *MeshPrimitive)
    {
        if leaf.builtIn == NoValue
        {
            if leaf.location < MaxLocations
            {
                .readLeaf(leaf, index, leaf.words, primitive.varyings.buffer + leaf.location * 4 + leaf.component)
            }

            return
        }

        if isPrimitiveIndices(leaf.builtIn)
        {
            .readLeaf(leaf, index, leaf.words, primitive.vertices.buffer)
            return
        }

        var value: [1] u32
        .readLeaf(leaf, index, 1, value.buffer)
        switch cast(SpvBuiltIn, leaf.builtIn)
        {
        case SpvBuiltIn.CullPrimitiveEXT: primitive.culled = value[0] != 0
        case SpvBuiltIn.PrimitiveId:      primitive.primitiveId = value[0]
        case SpvBuiltIn.Layer:            primitive.layer = value[0]
        case SpvBuiltIn.ViewportIndex:    primitive.viewportIndex = value[0]
        default: break
        }
    }
}

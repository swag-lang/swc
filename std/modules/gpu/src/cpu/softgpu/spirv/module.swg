#global namespace SoftGpu.Spirv

using Swag, Core

// A parsed and decoded SPIR-V module, ready to run.
//
// Parsing validates the module against what the interpreter runs and decodes it once into a
// compact program: constants are materialized, structured control flow becomes jumps, every
// value gets a fixed slot of the invocation memory. Running never decodes again.
//
// A module keeps the scratch memory of its runs, so one module runs one entry point at a time.
public struct Module
{
    public entryPoints: Array!{EntryPoint}     // The entry points, in declaration order.

    code:         Array!{u32}
    moves:        Array!{u32}
    template:     Array!{u32}
    sharedWords:  u32
    resets:       Array!{SlotRange}     // Words that an invocation needs back in their initial state, see lanestart.swg.
    variableEnds: Array!{u32}           // For each word of a variable, the end of the variables around it, else zero.
    atomics:      bool                  // Some instruction is an atomic, whose result depends on the order of the invocations.
    types:        Array!{TypeInfo}
    members:      Array!{MemberInfo}
    resources:    Array!{ResourceVar}
    functions:    Array!{FunctionInfo}
    machine:      Machine
    scratchWords: u32 = 256            // Words that the largest copy through `Machine.tmp` needs.
    tangled:      bool                 // The module uses subgroups, see subgroups.swg.
    loops:        Array!{LoopInfo}     // Loops of a module that uses subgroups.

    // Only for a checked module, see checks.swg.
    checked:     bool
    unset:       Array!{u32}           // The bits of `template` that hold no value.
    sharedUnset: Array!{u32}           // The bits of the workgroup memory that hold no value when a group starts.
    meshRanges:  Array!{MeshRange}     // The outputs of the mesh shaders in the workgroup memory.
    sites:       Array!{Site}          // Instructions that the checks name.
    files:       Array!{String}        // Source files that the sites name.
    source:      String                // Text of the source file `sourceFile`.
    sourceFile:  u32 = NoValue
}

public impl Module
{
    // Parses and decodes the words of a SPIR-V module.
    //
    // Parsing fails with a message that names the unsupported opcode, capability or feature, so a
    // module never fails while it runs. The modules of Vulkan shaders are decoded, whether a compiler
    // or an assembler wrote them: vertex, fragment, compute, task and mesh entry points, integers of
    // 8 to 64 bits and floats of 16 to 64 bits, their vectors, matrices, arrays and structs, the
    // GLSL.std.450 extended instructions, buffers reached by device address, the subgroup operations,
    // on subgroups of 4 invocations, and the ray queries of `GL_EXT_ray_query`.
    //
    // A `checked` module reports the undefined operations that it runs in
    // [[Gpu.SoftGpu.Spirv.Module.faults]]. Its results are the same, and it runs several times slower.
    // The other modules have no check and do not pay for them.
    func parse(words: [..] const u32, checked = false)->Module fail
    {
        var result: #returntype
        result.checked = checked
        var decoder = Decoder{words: words, mod: ref result}
        let count = try decoder.prepare()

        // The first entry of the move table is reserved: index zero means no moves.
        result.moves.add(0)
        result.moves.add(0)
        try decoder.run(count)
        return result
    }

    // Returns the entry point called `name`, or null.
    mtd const entry(name: string)->maybe *const EntryPoint
    {
        for ref candidate in .entryPoints
        {
            if candidate.name == name
            {
                return candidate
            }
        }

        return null
    }

    // Returns the undefined operations that the runs of a checked module met since the last
    // [[Gpu.SoftGpu.Spirv.Module.clearFaults]], in the order they were met.
    //
    // They are the ones of [[Gpu.SoftGpu.Spirv.FaultKind]]. An unset variable is a fault where its
    // content changes what the shader does or writes: copying it, or computing with it, is not one.
    // Helper lanes report nothing. The slice is valid until the next run.
    mtd const faults()->[..] const Fault => .machine.faults.toSlice()

    // Forgets the faults of the previous runs.
    mtd clearFaults()
        where ends .machine.faults
    {
        .machine.faults.clear()
    }
}

// Interface values of an invocation are written to and read from the memory of its lane.
private impl Module
{
    // Writes the words of an input interface leaf.
    mtd setLeaf(lane: *Lane, leaf: *const InterfaceLeaf, source: [*] const u32)
    {
        for i in leaf.words
        {
            lane.mem[leaf.slot + i] = source[i]
        }
    }

    // Copies an output leaf that has a location to its place among the locations `target`.
    mtd const readLocation(lane: *const Lane, leaf: *const InterfaceLeaf, target: [*] u32)
    {
        for i in leaf.words where leaf.location < MaxLocations
        {
            target[leaf.location * 4 + leaf.component + i] = lane.mem[leaf.slot + i]
        }
    }

    // Starts the invocations of the workgroup `place`: its memory, zeroed, and their inputs.
    mtd startGroup(entry: *const EntryPoint, place: *const MeshGroup)
    {
        if .sharedWords > 0
        {
            Memory.clear(.machine.shared.storage(), cast(u64, .sharedWords) * 4)
            if .checked
            {
                Memory.copy(.machine.sharedUnset.storage(), .sharedUnset.storage(), cast(u64, .sharedWords) * 4)
            }
        }

        let size        = entry.localSize
        let invocations = size[0] * size[1] * size[2]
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
                default: subgroupBuiltIn(leaf.builtIn, li, invocations, value.buffer)
                }

                .setLeaf(lane, leaf, value.buffer)
            }
        }
    }
}

impl Machine
{
    // Runs the lanes to completion, executing the instructions that need the whole group together.
    mtd schedule(mod: *const Module, bindings: IBindings)
        where ends .faults
    {
        let code = mod.code.storage()
        for
        {
            .advance(mod, bindings)
            var best = NoValue
            for i in .laneCount
            {
                let lane = ref .lanes[i]
                if lane.blocked and lane.pc < best
                {
                    best = lane.pc
                }
            }

            if best == NoValue
            {
                break
            }

            if mod.tangled
            {
                best = .selectTangle(mod)
            }

            if mod.checked
            {
                .checkQuad(mod, best)
            }

            var length = 1_u32
            let ins    = cast(Ins, code[best])
            switch ins
            {
            case Ins.Deriv:
                length = 5

            case Ins.Img:
                length = ImgLen

            case Ins.Subgroup:
                length = SubgroupLen
                .execSubgroups(mod, best)

            case Ins.MeshTasks, Ins.MeshOutputs:
                length = .declareMesh(mod, best)

            default:
                break
            }

            for i in .laneCount where .lanes[i].waitsAt(best)
            {
                let lane = ref .lanes[i]
                if ins == Ins.Deriv
                {
                    .derivative(i, code + best)
                }
                else if ins == Ins.Img
                {
                    execImage(mod, bindings, me, lane, i, code + best)
                }

                lane.pc      = best + length
                lane.blocked = false
            }

            if mod.tangled
            {
                .unpark()
            }
        }
    }

    // Executes a derivative instruction for one lane of a quad.
    //
    // A fine derivative compares the lane with its neighbor, a coarse one the first lanes of the quad.
    mtd derivative(index: u32, rec: [*] u32)
    {
        let d    = rec[1]
        let s    = rec[2]
        let n    = rec[3]
        let kind = cast(Derivative, rec[4])
        let out  = asF32(.lanes[index].mem.storage())
        if not .quad
        {
            for i in n
            {
                out[d + i] = 0.0
            }

            return
        }

        for i in n
        {
            let v0      = asF32(.lanes[0].mem.storage())[s + i]
            let v1      = asF32(.lanes[1].mem.storage())[s + i]
            let v2      = asF32(.lanes[2].mem.storage())[s + i]
            let fineX   = asF32(.lanes[index | 1].mem.storage())[s + i] - asF32(.lanes[index & ~1_u32].mem.storage())[s + i]
            let fineY   = asF32(.lanes[(index & 1) + 2].mem.storage())[s + i] - asF32(.lanes[index & 1].mem.storage())[s + i]
            let coarseX = v1 - v0
            let coarseY = v2 - v0
            switch kind
            {
            case .FineX:       out[d + i] = fineX
            case .FineY:       out[d + i] = fineY
            case .FineWidth:   out[d + i] = Math.abs(fineX) + Math.abs(fineY)
            case .CoarseX:     out[d + i] = coarseX
            case .CoarseY:     out[d + i] = coarseY
            case .CoarseWidth: out[d + i] = Math.abs(coarseX) + Math.abs(coarseY)
            }
        }
    }
}

public impl Module
{
    // Returns the number of instructions that every run of this module has executed so far.
    //
    // It counts decoded instructions, which are close to the SPIR-V instructions of the shader.
    // The speed of the interpreter is this number divided by the time spent running.
    mtd const instructionCount()->u64 => .machine.retired

    // Runs a compute entry point over a grid of workgroups.
    //
    // The groups run one after the other, x varying fastest, then y, then z. The invocations of a
    // group advance together between barriers and share the workgroup memory, which starts zeroed
    // for every group. Their atomics run in the order of their local index. Buffers are read and
    // written through `bindings` in place, and atomics are plain read-modify-write.
    mtd runCompute(entry: *const EntryPoint, bindings: IBindings, groupCounts: [3] u32)
        where ends .machine.faults
    {
        let total = cast(u64, groupCounts[0]) * groupCounts[1] * groupCounts[2]
        .runComputeRange(entry, bindings, groupCounts, 0, total)
    }

    // Runs a compute entry point over `count` of the workgroups of a grid, from the linear group
    // `first`, which counts x fastest, then y, then z.
    //
    // The groups run as [[Gpu.SoftGpu.Spirv.Module.runCompute]] runs them, in the same order, and see
    // the whole grid in `NumWorkgroups`. Runs of consecutive ranges, on modules decoded from the
    // same words, make the same writes as one run of the grid when no group reads what another
    // writes: they may run at the same time.
    mtd runComputeRange(entry: *const EntryPoint, bindings: IBindings, groupCounts: [3] u32, first, groups: u64)
        where ends .machine.faults
    {
        let size = entry.localSize
        .machine.begin(me, bindings, size[0] * size[1] * size[2], false)
        .machine.stage = .Compute
        let rowGroups        = cast(u64, groupCounts[0])
        let planeGroups      = rowGroups * groupCounts[1]
        var place: MeshGroup = {grid: groupCounts}
        for group in first until first + groups
        {
            place.group = [cast(u32, group % rowGroups), cast(u32, (group / rowGroups) % groupCounts[1]), cast(u32, group / planeGroups)]
            .startGroup(entry, ref place)
            .machine.schedule(me, bindings)
        }
    }

    // Runs a vertex entry point for one vertex.
    //
    // `inputs` supplies the vertex attributes by location and the index built-ins. The position,
    // the point size, the clip distances and the outputs by location are written to `outputs`.
    mtd runVertex(entry: *const EntryPoint, bindings: IBindings, inputs: *const VertexInputs, outputs: *VertexOutputs)
        where ends .machine.faults
    {
        .machine.begin(me, bindings, 1, false)
        .machine.stage = .Vertex
        let lane = ref .machine.lanes[0]
        .machine.start(me, lane, entry.function)
        lane.invocation = [inputs.vertexIndex, inputs.instanceIndex, 0]
        for ref leaf in entry.leaves where not leaf.output
        {
            if leaf.builtIn == NoValue
            {
                if leaf.location >= MaxLocations
                {
                    continue
                }

                .setLeaf(lane, leaf, inputs.attributes.buffer + leaf.location * 4 + leaf.component)
                continue
            }

            var value: [4] u32
            switch cast(SpvBuiltIn, leaf.builtIn)
            {
            case SpvBuiltIn.VertexIndex, SpvBuiltIn.VertexId:     value[0] = inputs.vertexIndex
            case SpvBuiltIn.InstanceIndex, SpvBuiltIn.InstanceId: value[0] = inputs.instanceIndex
            case SpvBuiltIn.BaseVertex:                           value[0] = inputs.baseVertex
            case SpvBuiltIn.BaseInstance:                         value[0] = inputs.baseInstance
            case SpvBuiltIn.DrawIndex:                            value[0] = inputs.drawIndex
            case SpvBuiltIn.ViewIndex:                            value[0] = inputs.viewIndex
            default: subgroupBuiltIn(leaf.builtIn, 0, 1, value.buffer)
            }

            .setLeaf(lane, leaf, value.buffer)
        }

        .machine.schedule(me, bindings)
        if .checked
        {
            .machine.checkOutputs(me, entry)
        }

        deref outputs     = {}
        outputs.pointSize = 1.0
        for ref leaf in entry.leaves where leaf.output
        {
            if leaf.builtIn == NoValue
            {
                .readLocation(lane, leaf, outputs.varyings.buffer)
                continue
            }

            switch cast(SpvBuiltIn, leaf.builtIn)
            {
            case SpvBuiltIn.Position:
                for i in 4
                {
                    outputs.position[i] = cast #bit (f32, lane.mem[leaf.slot + i])
                }

            case SpvBuiltIn.PointSize:
                outputs.pointSize = cast #bit (f32, lane.mem[leaf.slot])

            case SpvBuiltIn.ClipDistance:
                for i in Math.min(leaf.words, 8)
                {
                    outputs.clipDistance[i] = cast #bit (f32, lane.mem[leaf.slot + i])
                }

            case SpvBuiltIn.Layer:
                outputs.layer = lane.mem[leaf.slot]

            case SpvBuiltIn.ViewportIndex:
                outputs.viewportIndex = lane.mem[leaf.slot]

            default:
                break
            }
        }
    }

    // Runs a fragment entry point on the four lanes of a quad.
    //
    // The lanes advance together at every derivative and implicit level of detail, so each lane
    // sees the values of its neighbors. A lane that discards stops writing to memory but keeps
    // feeding those derivatives. The outputs of the lanes are written to `quad.outputs`.
    mtd runFragmentQuad(entry: *const EntryPoint, bindings: IBindings, quad: *FragmentQuad)
        where .machine.entry keeps entry
        where .machine.interpolator keeps quad
        where ends .machine.faults
    {
        .machine.begin(me, bindings, 4, true)
        .machine.stage        = .Fragment
        .machine.interpolator = quad.interpolator
        .machine.entry        = entry
        for l in 4
        {
            let lane   = ref .machine.lanes[l]
            let inputs = ref quad.inputs[l]
            .machine.start(me, lane, entry.function)
            lane.helper     = inputs.helper
            lane.invocation = [cast(u32, Math.max(inputs.fragCoord[0], 0.0)), cast(u32, Math.max(inputs.fragCoord[1], 0.0)), 0]
            for ref leaf in entry.leaves where not leaf.output
            {
                if leaf.builtIn == NoValue
                {
                    if leaf.location >= MaxLocations
                    {
                        continue
                    }

                    .setLeaf(lane, leaf, inputs.varyings.buffer + leaf.location * 4 + leaf.component)
                    continue
                }

                var value: [4] u32
                switch cast(SpvBuiltIn, leaf.builtIn)
                {
                case SpvBuiltIn.FragCoord:
                    for i in 4
                    {
                        value[i] = cast #bit (u32, inputs.fragCoord[i])
                    }

                case SpvBuiltIn.PointCoord:
                    for i in 2
                    {
                        value[i] = cast #bit (u32, inputs.pointCoord[i])
                    }

                case SpvBuiltIn.FrontFacing:
                    value[0] = inputs.frontFacing ? 1 : 0

                case SpvBuiltIn.HelperInvocation:
                    value[0] = inputs.helper ? 1 : 0

                case SpvBuiltIn.PrimitiveId:
                    value[0] = inputs.primitiveId

                case SpvBuiltIn.SampleId:
                    value[0] = inputs.sampleId

                case SpvBuiltIn.SampleMask:
                    value[0] = inputs.sampleMask

                case SpvBuiltIn.Layer:
                    value[0] = inputs.layer

                case SpvBuiltIn.ViewportIndex:
                    value[0] = inputs.viewportIndex

                default:
                    subgroupBuiltIn(leaf.builtIn, cast(u32, l), 4, value.buffer)
                }

                .setLeaf(lane, leaf, value.buffer)
            }
        }

        .machine.schedule(me, bindings)
        if .checked
        {
            .machine.checkOutputs(me, entry)
        }

        for l in 4
        {
            let lane    = ref .machine.lanes[l]
            let outputs = ref quad.outputs[l]
            deref outputs     = {}
            outputs.depth     = quad.inputs[l].fragCoord[2]
            outputs.discarded = lane.discarded
            for ref leaf in entry.leaves where leaf.output
            {
                if leaf.builtIn == NoValue
                {
                    .readLocation(lane, leaf, outputs.colors.buffer)
                    continue
                }

                switch cast(SpvBuiltIn, leaf.builtIn)
                {
                case SpvBuiltIn.FragDepth:
                    outputs.depth       = cast #bit (f32, lane.mem[leaf.slot])
                    outputs.writesDepth = true

                case SpvBuiltIn.SampleMask:
                    outputs.sampleMask       = lane.mem[leaf.slot]
                    outputs.writesSampleMask = true

                default:
                    break
                }
            }
        }
    }
}

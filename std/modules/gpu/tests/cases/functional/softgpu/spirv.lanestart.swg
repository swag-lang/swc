#global #[Swag.StrictSafety]
#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// Runs `lanestart.comp` in `module` and returns its four outputs.
private func runLaneStart(module: *Gpu.SoftGpu.Spirv.Module, at: s32, value: u32)->[4] u32
{
    var binds = TestBindings{}
    discard binds.addBuffer(0, 0, 0, [cast #bit (u32, at), value])
    let out = binds.addZeroBuffer(0, 1, 0, 4)
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    return [binds.word(out, 0), binds.word(out, 1), binds.word(out, 2), binds.word(out, 3)]
}

// An invocation starts from the initial variables, whatever the previous ones of the module wrote.
#test
{
    var module = loadModule("lanestart.spv")
    Swag.require(runLaneStart(ref module, 2, 5) == [5_u32, 12, 3, 5])
    Swag.require(runLaneStart(ref module, 6, 2) == [2_u32, 9, 5, 2])
    Swag.require(runLaneStart(ref module, 2, 5) == [5_u32, 12, 3, 5])
}

// A write through an index outside an array of the invocation never reaches a constant or a result,
// so it changes nothing for the invocations after it, and a read there gives what a new module gives.
#test
{
    var module = loadModule("lanestart.spv")
    for at in -256 to 256
    {
        var fresh = loadModule("lanestart.spv")
        Swag.require(runLaneStart(ref module, cast(s32, at), 0xFFFF_FFF1) == runLaneStart(ref fresh, cast(s32, at), 0xFFFF_FFF1))
        Swag.require(runLaneStart(ref module, 2, 5) == [5_u32, 12, 3, 5])
    }
}

// A derivative that a lane does not reach reads the same value after any other quad.
#test
{
    const inputs: [3, 4] f32 = [[10, 20, 40, 80], [0, 1, 0, 1], [0, 1, 0, 1]]
    var quads: [3] Gpu.SoftGpu.Spirv.FragmentQuad
    var used  = loadModule("faults-frag.spv")
    var fresh = loadModule("faults-frag.spv")
    var values: [2, 4] f32
    for i in 3
    {
        var binds = TestBindings{}
        binds.setPush([0_u32])
        let quad = ref quads[i]
        for l in 4
        {
            quad.inputs[l].varyings[0] = bits(inputs[i, l])
        }

        if i < 2
        {
            used.runFragmentQuad(unwrap used.entry("main"), ref binds, quad)
        }
        else
        {
            fresh.runFragmentQuad(unwrap fresh.entry("main"), ref binds, quad)
        }

        if i != 0
        {
            for l in 4
            {
                values[i - 1, l] = colorF(ref quad.outputs[l], 0, 0)
            }
        }
    }

    for l in 4
    {
        Swag.require(values[0, l] == values[1, l])
    }
}

// Packs the twelve words of each ray in the buffer layout of `rayquery.comp`.
private func rayInput(rays: [..] const TestRay)->Array!{u32}
{
    var result: Array!{u32}
    result.reserve(rays.count * 12)
    for ref ray in rays
    {
        let words = [bits(ray.origin[0]), bits(ray.origin[1]), bits(ray.origin[2]), bits(ray.tMin),
                     bits(ray.direction[0]), bits(ray.direction[1]), bits(ray.direction[2]), bits(ray.tMax),
                     ray.flags, ray.mask, ray.policy, bits(ray.generated)]
        result.add(words)
    }

    return result
}

// Runs `rayquery.comp` in `module` over `rays` and returns its results.
private func runRays(module: *Gpu.SoftGpu.Spirv.Module, scene: *const Gpu.SoftGpu.Ray.TopLevel, rays: [..] const TestRay)->Array!{u32}
{
    let count = cast(u32, rays.count)
    var binds = TestBindings{scene: scene}
    let input = rayInput(rays)
    discard binds.addBuffer(0, 0, 0, input.toSlice())
    let out = binds.addZeroBuffer(0, 1, 0, count * RayWords)
    module.runCompute(unwrap module.entry("main"), ref binds, [(count + 3) / 4, 1, 1])
    return binds.words(out, count * RayWords)
}

// Builds a scene of one opaque triangle at z = 0.
private func buildTriangle(level: *Gpu.SoftGpu.Ray.BottomLevel, top: *Gpu.SoftGpu.Ray.TopLevel)
{
    level.addGeometry(true)
    level.addTriangle([0, 0, 0], [4, 0, 0], [0, 4, 0])
    level.build(ref buildTree)
    top.addInstance({toWorld: placed(0, 0, 0), mask: 0xFF, level: level})
    top.build(ref buildTree)
}

// A ray leaves nothing to the next invocation of its lane: neither a hit, nor the state of its query.
#test
{
    var level: Gpu.SoftGpu.Ray.BottomLevel
    var top:   Gpu.SoftGpu.Ray.TopLevel
    buildTriangle(ref level, ref top)
    let hits   = [TestRay{origin: [1, 2, -3]}, TestRay{origin: [1, 1, -2]}, TestRay{origin: [2, 1, 5], direction: [0, 0, -1]}, TestRay{origin: [1, 2, -9]}]
    let others = [TestRay{origin: [5, 5, -3]}, TestRay{origin: [1, 2, -3], tMax: 1}, TestRay{origin: [2, 1, -7]}, TestRay{origin: [1, 2, 3]}]
    for checked in [false, true]
    {
        var used  = loadModule("rayquery.spv", checked)
        var fresh = loadModule("rayquery.spv", checked)
        let first = runRays(ref used, ref top, hits)
        let next  = runRays(ref used, ref top, others)
        requireWords(next.toSlice(), runRays(ref fresh, ref top, others).toSlice())
        requireWords(runRays(ref used, ref top, hits).toSlice(), first.toSlice())
        Swag.require(first[0] == 1 and next[0] == 0)
        requireNoFault(ref used)
    }
}

// Runs `lanestart-rayquery.comp` in `module` and returns its four outputs.
private func runQueryIndex(module: *Gpu.SoftGpu.Spirv.Module, scene: *const Gpu.SoftGpu.Ray.TopLevel, at: s32, starts, value: u32)->[4] u32
{
    var binds = TestBindings{scene: scene}
    discard binds.addBuffer(0, 0, 0, [cast #bit (u32, at), starts, value])
    let out = binds.addZeroBuffer(0, 1, 0, 4)
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    return [binds.word(out, 0), binds.word(out, 1), binds.word(out, 2), binds.word(out, 3)]
}

// A query that no instruction starts gives zeros after an invocation that did start it. One at an
// index outside its array never reaches a constant or a result.
#test
{
    var level: Gpu.SoftGpu.Ray.BottomLevel
    var top:   Gpu.SoftGpu.Ray.TopLevel
    buildTriangle(ref level, ref top)
    var used         = loadModule("lanestart-rayquery.spv")
    let hit: [4] u32 = [0, 1, bits(3), 5]
    for at in 2_s32
    {
        Swag.require(runQueryIndex(ref used, ref top, at, 1, 2) == hit)
        Swag.require(runQueryIndex(ref used, ref top, at, 0, 3) == [0_u32, 0, 0, 7])
    }

    for at in -256 to 256
    {
        var fresh = loadModule("lanestart-rayquery.spv")
        Swag.require(runQueryIndex(ref used, ref top, cast(s32, at), 1, 1) == runQueryIndex(ref fresh, ref top, cast(s32, at), 1, 1))
        Swag.require(runQueryIndex(ref used, ref top, 1, 1, 2) == hit)
    }

    var checked = loadModule("lanestart-rayquery.spv", checked: true)
    Swag.require(runQueryIndex(ref checked, ref top, 0, 1, 2) == hit)
    requireNoFault(ref checked)
    discard runQueryIndex(ref checked, ref top, 0, 0, 2)
    Swag.require(checked.faults().count != 0)
    Swag.require(checked.faults()[0].message().contains("uses a ray query before its initialization"))
}

// Runs `name`, which writes `outputWords` words from `input`, in `module`.
private func runGroups(module: *Gpu.SoftGpu.Spirv.Module, input: [..] const u32, outputWords, groups: u32)->Array!{u32}
{
    var binds = TestBindings{}
    discard binds.addBuffer(0, 0, 0, input)
    let out = binds.addZeroBuffer(0, 1, 0, outputWords)
    module.runCompute(unwrap module.entry("main"), ref binds, [groups, 1, 1])
    return binds.words(out, outputWords)
}

// The invocations of a subgroup take other branches and leave their loops after other iterations than
// those that their lanes ran before: what they read from each other is of the same run.
#test
{
    func inputOf(seed: u32)->[8] u32
    {
        var result: #returntype
        var state = seed * #wrap 2654435761 + #wrap 1
        for i in 8
        {
            state     = state * #wrap 1664525 + #wrap 1013904223
            result[i] = (state >> 16) & 0xFF
        }

        return result
    }

    for checked in [false, true]
    {
        var used = loadModule("subgroups-flow.spv", checked)
        for seed in 64_u32
        {
            var fresh = loadModule("subgroups-flow.spv", checked)
            let input = inputOf(seed)
            requireWords(runGroups(ref used, input, 64, 1).toSlice(), runGroups(ref fresh, input, 64, 1).toSlice())
        }

        requireNoFault(ref used)
    }
}

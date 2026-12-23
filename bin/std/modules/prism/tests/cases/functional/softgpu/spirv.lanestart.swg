#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// Runs `lanestart.comp` in `module` and returns its four outputs.
func runLaneStart(module: *SoftGpu.Spirv.Module, at: s32, value: u32)->[4] u32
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
    func derivatives(module: *SoftGpu.Spirv.Module, x: [4] f32)->[4] f32
    {
        var binds = TestBindings{}
        binds.setPush([0_u32])
        var quad: SoftGpu.Spirv.FragmentQuad
        for l in 4
        {
            quad.inputs[l].varyings[0] = cast #bit (u32, x[l])
        }

        module.runFragmentQuad(unwrap module.entry("main"), ref binds, ref quad)
        return [colorF(ref quad.outputs[0], 0, 0), colorF(ref quad.outputs[1], 0, 0), colorF(ref quad.outputs[2], 0, 0), colorF(ref quad.outputs[3], 0, 0)]
    }

    var used  = loadModule("faults-frag.spv")
    var fresh = loadModule("faults-frag.spv")
    discard derivatives(ref used, [10, 20, 40, 80])
    Swag.require(derivatives(ref used, [0, 1, 0, 1]) == derivatives(ref fresh, [0, 1, 0, 1]))
}

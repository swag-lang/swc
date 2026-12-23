#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// The constants of `spec-constant.comp` are the values that GLSL gives their expressions, an array has the length one
// of them computes, and the workgroup has the size that another one names.
#test
{
    var binds = TestBindings{}
    let out   = binds.addZeroBuffer(0, 0, 0, 80)
    discard runCompute(ref binds, "spec-constant.spv", [2, 1, 1])
    for invocation in 4
    {
        let expected: [20] s32 = [2, -35, -2, 1, 1333333333, 1, -3, 15, 13, 11, 15, -9, 5, 15, 21, 4, 2, cast(s32, invocation) & 1, -7, 0]
        for i in 20
        {
            Swag.require(binds.word(out, cast(u32, invocation * 20 + i)) == cast #bit (u32, expected[i]))
        }
    }
}

// The entry point reports the workgroup size that its constants give.
#test
{
    let module = loadModule("spec-constant.spv")
    let entry  = unwrap module.entry("main")
    Swag.require(entry.localSize[0] == 2 and entry.localSize[1] == 1 and entry.localSize[2] == 1)
}

// A constant that divides by zero is reported once, by the module that computes it, and has a value all the same.
#test
{
    var module = loadCheckedModule("spec-constant-fault.spv")
    Swag.require(module.faults().count == 1)
    Swag.require(module.faults()[0].kind == .Division)
    Swag.require(module.faults()[0].message().contains("divides by zero"))

    var binds = TestBindings{}
    let out   = binds.addZeroBuffer(0, 0, 0, 1)
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    Swag.require(module.faults().count == 1)
    Swag.require(binds.word(out, 0) == 4)

    // The same module without checks reports nothing.
    Swag.require(loadModule("spec-constant-fault.spv").faults().count == 0)
}

// An operation that needs the Kernel capability is refused.
#test
{
    var words = loadWords("spec-constant-fault.spv")
    for i in words.count - 3
    {
        // `OpSpecConstantOp` with the opcode `OpSDiv` becomes one with `OpFDiv`.
        if words[i] == ((6_u32 << 16) | 52) and words[i + 3] == 135
        {
            words[i + 3] = 136
            break
        }
    }

    Swag.require(parseFailure(words.toSlice()).contains("FDiv in OpSpecConstantOp"))
}

// Constants of 8, 16 and 64 bits wrap to their width.
#test
{
    let expected: [7] s32 = [-900, 5536, 4, 1, -25536, -1794967296, 1]
    for checked in [false, true]
    {
        var module = checked ? loadCheckedModule("spec-constant-typed.spv") : loadModule("spec-constant-typed.spv")
        var binds  = TestBindings{}
        let out    = binds.addZeroBuffer(0, 0, 0, 7)
        module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
        requireNoFault(ref module)
        for i in 7_u32
        {
            Swag.require(binds.word(out, i) == cast #bit (u32, expected[i]))
        }
    }
}

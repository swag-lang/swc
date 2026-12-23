#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// Runs case `which` of `faults.comp` in a checked module, with its guard or without it, and returns
// the module with the faults it met. Four words follow the three inputs of the buffer.
func runFaults(which: u32, k: s32, x: f32, guarded: bool, loc: Swag.SourceCodeLocation = #callerlocation)->SoftGpu.Spirv.Module
{
    let words  = loadWords("faults-comp.spv", loc)
    var module = expect SoftGpu.Spirv.Module.parse(words.toSlice(), checked: true)
    var binds  = TestBindings{}
    discard binds.addBuffer(0, 0, 0, [which, cast #bit (u32, k), cast #bit (u32, x), 1, 2, 3, 4])
    discard binds.addZeroBuffer(0, 1, 0, 4)
    binds.setPush([guarded ? 1_u32 : 0])
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    return module
}

// Requires that a case reports one fault of `kind` whose message holds `text`, and that the guard of
// the shader leaves nothing to report.
func requireFault(which: u32, k: s32, x: f32, kind: SoftGpu.Spirv.FaultKind, text: string, loc: Swag.SourceCodeLocation = #callerlocation)
{
    let bare = runFaults(which, k, x, false, loc)
    for ref fault in bare.faults()
    {
        Console.println(fault.message())
    }

    Swag.require(bare.faults().count == 1)
    Swag.require(bare.faults()[0].kind == kind)
    Swag.require(bare.faults()[0].message().contains(text))

    let guarded = runFaults(which, k, x, true, loc)
    for ref fault in guarded.faults()
    {
        Console.println(Format.toString("guarded: %", fault.message()))
    }

    Swag.require(guarded.faults().count == 0)
}

// An index outside an array, a vector or a buffer.
#test
{
    requireFault(0, 4, 0, .Index, "index 4 of 4 elements")
    requireFault(0, -1, 0, .Index, "index -1 of 4 elements")
    requireFault(1, 3, 0, .Index, "index 3 of 3 elements")
    requireFault(2, 4, 0, .Index, "bytes 28 to 31 of a buffer of 28 bytes")
}

// A division by zero, and the one quotient that does not fit.
#test
{
    requireFault(3, 0, 0, .Division, "OpSDiv: divides by zero")
    requireFault(4, -1, 0, .Division, "OpSDiv: divides the lowest integer by -1")
}

// A shift by the width or more, and a bit field that leaves its value.
#test
{
    requireFault(5, 32, 0, .Shift, "shifts a 32-bit value by 32")
    requireFault(6, 29, 0, .Shift, "29 bits from bit 4 of a 32-bit value")
}

// A math function outside its domain.
#test
{
    requireFault(7, 0, -4, .Domain, "Sqrt: argument -4")
    requireFault(8, 0, 2, .Domain, "FClamp: arguments 0.5")
}

// A branch, a write and a component that depend on a variable never set, and workgroup memory that no
// invocation wrote.
#test
{
    requireFault(9, 0, 0, .Unset, "branches on a value that was never set")
    requireFault(10, 0, 0, .Unset, "writes a value that was never set to a buffer")
    requireFault(11, 0, 1, .Unset, "writes a value that was never set to a buffer")
    requireFault(12, 0, 0, .Unset, "writes a value that was never set to a buffer")
}

// Values inside every bound report nothing without a guard.
#test
{
    for which in 13
    {
        let k = which == 1 ? 2 : 3
        if which != 11 and which != 12
        {
            Swag.require(runFaults(cast(u32, which), k, 1, false).faults().count == 0)
        }
    }
}

// A fault names its instruction, its line and its invocation, and counts its repetitions.
#test
{
    var module = runFaults(3, 0, 0, false)
    let fault  = module.faults()[0]
    Swag.require(fault.stage == .Compute)
    Swag.require(fault.operation == "OpSDiv")
    Swag.require(fault.file == "faults.comp")
    Swag.require(fault.source == "return a / b;")
    Swag.require(fault.line == 38)
    Swag.require(fault.message() == "faults.comp:38: OpSDiv: divides by zero (invocation 0, 0, 0): return a / b;")

    var binds = TestBindings{}
    discard binds.addBuffer(0, 0, 0, [3, 0, 0, 1, 2, 3, 4])
    discard binds.addZeroBuffer(0, 1, 0, 4)
    binds.setPush([0_u32])
    module.runCompute(unwrap module.entry("main"), ref binds, [2, 1, 1])
    Swag.require(module.faults().count == 1)
    Swag.require(module.faults()[0].count == 3)

    module.clearFaults()
    Swag.require(module.faults().count == 0)
}

// A module without checks runs the same operations and reports nothing.
#test
{
    var module = loadModule("faults-comp.spv")
    var binds  = TestBindings{}
    discard binds.addBuffer(0, 0, 0, [3, 0, 0, 1, 2, 3, 4])
    let out = binds.addZeroBuffer(0, 1, 0, 4)
    binds.setPush([0_u32])
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    Swag.require(module.faults().count == 0)
    Swag.require(binds.word(out, 0) == 0)
}

// Runs case `which` of `faults.frag` over a quad whose lanes are at `x`, with the given helper lanes.
func runQuadFaults(which: u32, x: [4] f32, helpers: [4] bool, loc: Swag.SourceCodeLocation = #callerlocation)->SoftGpu.Spirv.Module
{
    let words  = loadWords("faults-frag.spv", loc)
    var module = expect SoftGpu.Spirv.Module.parse(words.toSlice(), checked: true)
    var binds  = TestBindings{}
    binds.setPush([which])
    var quad: SoftGpu.Spirv.FragmentQuad
    for l in 4
    {
        quad.inputs[l].varyings[0] = cast #bit (u32, x[l])
        quad.inputs[l].fragCoord   = [cast(f32, l & 1) + 10.5, cast(f32, l >> 1) + 20.5, 0.5, 1.0]
        quad.inputs[l].helper      = helpers[l]
    }

    module.runFragmentQuad(unwrap module.entry("main"), ref binds, ref quad)
    for ref fault in module.faults()
    {
        Console.println(fault.message())
    }

    return module
}

// A derivative that two lanes of the quad do not reach, and the same one taken before the branch.
#test
{
    let split: [4] f32 = [0, 1, 0, 1]
    let bare = runQuadFaults(0, split, [false, false, false, false])
    Swag.require(bare.faults().count == 1)
    Swag.require(bare.faults()[0].kind == .Derivative)
    Swag.require(bare.faults()[0].message().contains("reached by 2 of the 4 lanes of the quad (pixel 11, 20)"))

    Swag.require(runQuadFaults(1, split, [false, false, false, false]).faults().count == 0)
    Swag.require(runQuadFaults(0, [1, 1, 1, 1], [false, false, false, false]).faults().count == 0)
}

// An output left without a value, unless only helper lanes leave it.
#test
{
    let bare = runQuadFaults(2, [1, 1, 1, 1], [false, false, false, false])
    Swag.require(bare.faults().count == 1)
    Swag.require(bare.faults()[0].kind == .Unset)
    Swag.require(bare.faults()[0].count == 4)
    Swag.require(bare.faults()[0].message().contains("ends without a value in component 1 of output location 0"))
    Swag.require(runQuadFaults(2, [1, 1, 1, 1], [true, true, true, true]).faults().count == 0)
}

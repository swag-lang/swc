#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// Runs `variable-pointers.spvasm` over two workgroups with an input of `10 * i` and the step `k`.
func runPointers(k: s32)->Array!{u32}
{
    var binds = TestBindings{}
    discard binds.addBuffer(0, 0, 0, [0, 10, 20, 30, 40, 50, 60, 70])
    let out = binds.addZeroBuffer(0, 1, 0, 16)
    binds.setPush([cast #bit (u32, k)])
    discard runCompute(ref binds, "variable-pointers.spv", [2, 1, 1])
    var result: Array!{u32}
    for i in 16_u32
    {
        result.add(binds.word(out, i))
    }

    return result
}

// A pointer moves by whole elements in both directions, is selected, compared, subtracted, and goes round a loop.
#test
{
    // The constant step, the dynamic one, the way back, the selection, the equality, the difference, the workgroup
    // memory and the sum of the loop. The second workgroup selects the other pointer.
    requireWords(runPointers(4).toSlice(), [30, 50, 10, 10, 1, 0xFFFF_FFFC, 5, 60, 30, 50, 10, 30, 1, 0xFFFF_FFFC, 5, 60])
    requireWords(runPointers(0).toSlice(), [30, 10, 10, 10, 1, 0, 5, 60, 30, 10, 10, 30, 1, 0, 5, 60])
    requireWords(runPointers(-1).toSlice(), [30, 0, 10, 10, 1, 1, 5, 60, 30, 0, 10, 30, 1, 1, 5, 60])
}

// Moves a pointer to element 1 of four elements of workgroup memory by `k`.
func runWorkgroupPointer(k: s32, out: *u32)->SoftGpu.Spirv.Module
{
    var module = loadCheckedModule("workgroup-pointer.spv")
    var binds  = TestBindings{}
    let buffer = binds.addZeroBuffer(0, 0, 0, 1)
    binds.setPush([cast #bit (u32, k)])
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    deref out = binds.word(buffer, 0)
    return module
}

// A checked module reports a pointer that leaves the workgroup memory, and nothing for one that stays there.
#test
{
    var value = 0_u32
    requireNoFault(runWorkgroupPointer(1, ref value))
    Swag.require(value == 20)
    requireNoFault(runWorkgroupPointer(0, ref value))
    Swag.require(value == 10)

    for k in [3_s32, -2]
    {
        let module = runWorkgroupPointer(k, ref value)
        Swag.require(module.faults().count == 1)
        Swag.require(module.faults()[0].kind == .Index)
        Swag.require(module.faults()[0].message().contains("moves a pointer out of the workgroup memory"))
    }
}

// A pointer without an element size cannot move.
#test
{
    var words = loadWords("variable-pointers.spv")
    var at    = 5_u32
    while at < words.count
    {
        // `OpDecorate %ptrint ArrayStride 4`, the second decoration of that kind, becomes a relaxed precision.
        let len = words[at] >> 16
        if words[at] == ((4_u32 << 16) | 71) and words[at + 2] == 6 and words[at + 3] == 4
        {
            words[at + 2] = 44     // Alignment, which nothing reads.
        }

        at += len
    }

    Swag.require(parseFailure(words.toSlice()).contains("needs a pointer type with an ArrayStride"))
}

#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// A workgroup reduction: shared memory, barriers and atomics run in a deterministic order.
#test
{
    var input: Array!{u32}
    for i in 256
    {
        input.add(cast(u32, i * 7 + 3))
    }

    var module = loadModule("reduce.spv")
    let entry  = unwrap module.entry("main")
    Swag.require(entry.localSize[0] == 64)
    var binds = TestBindings{}
    discard binds.addBuffer(0, 0, 0, input.toSlice())
    let out = binds.addZeroBuffer(0, 1, 0, 528)
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(entry, itf, [4, 1, 1])

    var total  = 0_u32
    var maxSum = 0_u32
    var minSum = Swag.U32.Max
    var xorAll = 0_u32
    for g in 4
    {
        var sum = 0_u32
        for l in 64
        {
            sum += input[g * 64 + l]
        }

        Swag.require(binds.word(out, cast(u32, g)) == sum)
        total  += sum
        maxSum = Math.max(maxSum, sum)
        minSum = Math.min(minSum, sum | 1)
        xorAll ^= sum
    }

    Swag.require(binds.word(out, 4) == total)
    Swag.require(binds.word(out, 5) == maxSum)
    Swag.require(binds.word(out, 6) == 0)     // The buffer starts at zero, so the minimum stays zero.
    Swag.require(binds.word(out, 7) == 0xF)
    Swag.require(binds.word(out, 8) == xorAll)
    Swag.require(binds.word(out, 9) == 3)
    Swag.require(binds.word(out, 10) == 100)
    Swag.require(binds.word(out, 11) == 0)
    Swag.require(binds.word(out, 12) == 256)
    for i in 256
    {
        Swag.require(binds.word(out, cast(u32, 16 + i)) == cast(u32, i % 64))
        Swag.require(binds.word(out, cast(u32, 272 + i)) == cast(u32, i))
    }
}

// Runs of consecutive ranges of groups make the writes of one run of the grid.
#test
{
    var input: Array!{u32}
    for i in 256
    {
        input.add(cast(u32, i * 11 + 5))
    }

    var whole      = loadModule("reduce.spv")
    let entryWhole = unwrap whole.entry("main")
    var bindsWhole = TestBindings{}
    discard bindsWhole.addBuffer(0, 0, 0, input.toSlice())
    let outWhole = bindsWhole.addZeroBuffer(0, 1, 0, 528)
    let itfWhole: Gpu.SoftGpu.Spirv.IBindings = ref bindsWhole
    whole.runCompute(entryWhole, itfWhole, [4, 1, 1])

    var parts      = loadModule("reduce.spv")
    let entryParts = unwrap parts.entry("main")
    var bindsParts = TestBindings{}
    discard bindsParts.addBuffer(0, 0, 0, input.toSlice())
    let outParts = bindsParts.addZeroBuffer(0, 1, 0, 528)
    let itfParts: Gpu.SoftGpu.Spirv.IBindings = ref bindsParts
    parts.runComputeRange(entryParts, itfParts, [4, 1, 1], 0, 1)
    parts.runComputeRange(entryParts, itfParts, [4, 1, 1], 1, 2)
    parts.runComputeRange(entryParts, itfParts, [4, 1, 1], 3, 1)
    parts.runComputeRange(entryParts, itfParts, [4, 1, 1], 4, 0)
    for i in 132
    {
        Swag.require(bindsWhole.word(outWhole, cast(u32, i)) == bindsParts.word(outParts, cast(u32, i)))
    }
}

// Bit field instructions work on every component of a vector.
#test
{
    let a: [4] u32 = [0x1234_5678, 0xFFFF_FFFF, 0x0000_0F00, 0x8000_0800]
    let b: [4] u32 = [0x0000_00AB, 0x0000_0000, 0x0000_00FF, 0x0000_0012]
    var binds      = TestBindings{}
    discard binds.addBuffer(0, 0, 0, [a[0], a[1], a[2], a[3], b[0], b[1], b[2], b[3], 4, 8])
    let out = binds.addZeroBuffer(0, 1, 0, 12)
    discard runCompute(ref binds, "bitvec.spv", [1, 1, 1])
    for i in 4_u32
    {
        let field = (a[i] >> 4) & 0xFF
        Swag.require(binds.word(out, i) == ((a[i] & 0xFFFF_F00F) | (b[i] << 4)))
        Swag.require(binds.word(out, 4 + i) == field)
        Swag.require(binds.word(out, 8 + i) == (field >= 0x80 ? field | 0xFFFF_FF00 : field))
    }
}

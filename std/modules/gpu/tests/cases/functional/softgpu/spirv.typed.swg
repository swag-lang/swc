#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Spirv

// A wide extract and insert move both words and their unset bits. A wide out-of-range index
// reports the fault, produces zero for the extract and leaves the vector unchanged for the insert.
#test
{
    var mod: Gpu.SoftGpu.Spirv.Module
    mod.code.add([cast(u32, Ins.Typed), 7, cast(u32, TypedFamily.ExtractWide), 7, 0, 6, 2,
                  cast(u32, Ins.Typed), 8, cast(u32, TypedFamily.InsertWide), 9, 0, 4, 6, 2])
    mod.sites.add({opcode: cast(u32, SpvOp.VectorExtractDynamic)})
    mod.sites.add({opcode: cast(u32, SpvOp.VectorInsertDynamic)})

    var lane: Lane
    lane.mem.add([0x1122_3344_u32, 0x5566_7788, 0x99AA_BBCC, 0xDDEE_FF00, 0x1234_5678, 0x9ABC_DEF0])
    lane.mem.resize(13)
    lane.unset.resize(lane.mem.count)
    lane.unset[2] = 0x10
    lane.unset[4] = 0x100

    var machine: Machine
    for index in [1_u32, Swag.U32.Max]
    {
        lane.mem[6] = index
        for at, site in [0_u32, 7]
        {
            machine.checkInstruction(ref mod, ref lane, cast(u32, site), at)
            execTyped(lane.mem.toSlice(), mod.typedInstruction(at))
        }

        if index == 1
        {
            Swag.require(machine.faults.isEmpty())
            requireWords(lane.mem[7 until 13], [0x99AA_BBCC, 0xDDEE_FF00, 0x1122_3344, 0x5566_7788, 0x1234_5678, 0x9ABC_DEF0])
            requireWords(lane.unset[7 until 13], [0x10, 0, 0, 0, 0x100, 0])
        }
        else
        {
            Swag.require(machine.faults.count == 2)
            for fault in machine.faults
            {
                Swag.require(fault.kind == .Index)
                Swag.require(fault.detail.toString() == "index -1 of 2 elements")
            }

            requireWords(lane.mem[7 until 13], [0, 0, 0x1122_3344, 0x5566_7788, 0x99AA_BBCC, 0xDDEE_FF00])
            requireWords(lane.unset[7 until 13], [0, 0, 0, 0, 0x10, 0])
        }
    }
}

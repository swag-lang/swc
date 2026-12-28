#global namespace SoftGpu.Spirv

using Swag, Core

// Constants that a module computes from its specialization constants (`OpSpecConstantOp`).
//
// The interpreter has no specialization: a specialization constant keeps its default. Such a
// constant is therefore computed once, when the module is decoded, by the instructions that would
// compute the same value in a function.

// Answers for the descriptors of a computation that reads none.
private struct NoBindings {}

private impl IBindings for NoBindings
{
    mtd impl bufferBytes(_, _, _: u32)->[..] u8                             => []
    mtd impl texture(_, _, _: u32)->maybe *Image.Texture                    => null
    mtd impl level(_, _, _: u32)->u32                                       => 0
    mtd impl sampler(_, _, _: u32)->maybe *Image.Sampler                    => null
    mtd impl memory(_: u64, _: *u64)->[..] u8                               => []
    mtd impl pushConstants()->[..] const u8                                 => []
    mtd impl accelerationStructure(_, _, _: u32)->maybe *const Ray.TopLevel => null
    mtd impl accelerationStructureAt(_: u64)->maybe *const Ray.TopLevel     => null
}

// Returns whether the Shader capability allows an opcode in `OpSpecConstantOp`.
func isConstantOp(opcode: SpvOp)->bool
{
    switch opcode
    {
    case SpvOp.SConvert, SpvOp.UConvert, SpvOp.FConvert, SpvOp.QuantizeToF16, SpvOp.SNegate,
         SpvOp.Not, SpvOp.IAdd, SpvOp.ISub, SpvOp.IMul, SpvOp.UDiv, SpvOp.SDiv, SpvOp.UMod,
         SpvOp.SRem, SpvOp.SMod, SpvOp.ShiftRightLogical, SpvOp.ShiftRightArithmetic,
         SpvOp.ShiftLeftLogical, SpvOp.BitwiseOr, SpvOp.BitwiseXor, SpvOp.BitwiseAnd,
         SpvOp.VectorShuffle, SpvOp.CompositeExtract, SpvOp.CompositeInsert,
         SpvOp.LogicalOr, SpvOp.LogicalAnd, SpvOp.LogicalNot, SpvOp.LogicalEqual,
         SpvOp.LogicalNotEqual, SpvOp.Select, SpvOp.IEqual, SpvOp.INotEqual, SpvOp.ULessThan,
         SpvOp.SLessThan, SpvOp.UGreaterThan, SpvOp.SGreaterThan, SpvOp.ULessThanEqual,
         SpvOp.SLessThanEqual, SpvOp.UGreaterThanEqual, SpvOp.SGreaterThanEqual:
        return true

    default: return false
    }
}

impl Decoder
{
    // Defines the constant that an `OpSpecConstantOp` computes.
    //
    // The code is still empty at the module scope, so the instruction is emitted there, run by one
    // lane, and removed. In a checked module, what it leaves undefined is a fault of the module.
    mtd declareSpecOp(at, len: u32) fail
        where ends .specWords
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let opcode = .word(at, 3)
        if not isConstantOp(cast(SpvOp, opcode))
        {
            fail rejection(Format.toString("unsupported SPIR-V opcode % in OpSpecConstantOp", spvOpName(opcode)))
        }

        // The same instruction as a function holds it: its opcode moves to the first word.
        let instruction = ref .specWords
        instruction.clear()
        instruction.add(((len - 1) << 16) | opcode)
        instruction.add(.word(at, 1))
        instruction.add(.word(at, 2))
        for i in 4 until len
        {
            instruction.add(.word(at, i))
        }

        let module = .words
        let id     = .word(at, 2)
        .defineValue(.word(at, 1), id)
        .words   = instruction.toSlice()
        .curAt   = 0
        .curSite = NoValue
        try .emitInstruction(0, len - 1, cast(SpvOp, opcode))
        .op(.Terminate)
        for _ in 4
        {
            .emit(cast(u32, Ins.Nop))
        }

        .words = module
        .runConstant(id)
        .mod.code.clear()
    }

    // Runs the code of the module and keeps the value it gives to `id` as a constant.
    private mtd runConstant(id: u32)
    {
        let mod     = .mod
        let count   = mod.template.count
        let slot    = .slotOf(id)
        let words   = .wordsOfValue(id)
        var machine = Machine{laneCount: 1}
        machine.stage = .entries.count ? .entries[0].stage : Stage.Compute
        machine.lanes.resize(1)
        machine.tmp.resize(mod.scratchWords)
        let lane = ref machine.lanes[0]
        lane.mem.add(mod.template.toSlice())
        if mod.checked
        {
            machine.tmpUnset.resize(mod.scratchWords)
            mod.unset.resize(count)
            lane.unset.add(mod.unset.toSlice())
        }

        var none = NoBindings{}
        machine.advance(mod, ref none)
        Memory.copy(mod.template.storage() + slot, lane.mem.storage() + slot, words * 4)
        if mod.checked
        {
            Memory.copy(mod.unset.storage() + slot, lane.unset.storage() + slot, words * 4)
            for ref fault in machine.faults
            {
                mod.machine.faults.add(#move deref fault)
            }
        }

        let result = ref .ids[id]
        result.isConst = true
        switch .typeOf(result.type).kind
        {
        case .Bool, .Int, .Float:
            result.constant = true
            result.cv       = mod.template[slot]

        default:
            break
        }
    }

    // Gives the entry point of an `OpExecutionModeId` the workgroup size that three constants hold.
    // They are declared later, so [[Gpu.SoftGpu.Spirv.Decoder.localSizeOf]] reads them at the end.
    mtd declareLocalSizeId(at: u32)
    {
        if cast(SpvMode, .word(at, 2)) != SpvMode.LocalSizeId
        {
            return
        }

        for ref entry in .entries where entry.function == .word(at, 1)
        {
            entry.localSizeIds = [.word(at, 3), .word(at, 4), .word(at, 5)]
        }
    }

    // Returns the workgroup size of an entry point.
    mtd localSizeOf(entry: *const EntryDecl)->[3] u32
    {
        if entry.localSizeIds[0] == 0
        {
            return entry.localSize
        }

        return [.ids[entry.localSizeIds[0]].cv, .ids[entry.localSizeIds[1]].cv, .ids[entry.localSizeIds[2]].cv]
    }
}

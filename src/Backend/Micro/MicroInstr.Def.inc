SWC_MICRO_INSTR_DEF(
    End,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    Label,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

SWC_MICRO_INSTR_DEF(
    Push,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    Pop,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    Nop,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    Breakpoint,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    Trap,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::TerminatorInstruction,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
// Reads EAX/ECX and writes EAX/EBX/ECX/EDX. The encoder reports these fixed registers.
SWC_MICRO_INSTR_DEF(
    CpuId,
    MicroInstrDef{
        .flags = MicroInstrFlagsE::EncoderRegUseDef,
    })
// Reads ECX and writes EDX:EAX. The encoder reports these fixed registers.
SWC_MICRO_INSTR_DEF(
    XGetBv,
    MicroInstrDef{
        .flags = MicroInstrFlagsE::EncoderRegUseDef,
    })
// Loads two or four 128-bit lanes from each source, updates them in encoder scratch, then
// stores both lanes through the first pointer. All source and destination ranges
// may overlap, so the optimizer must treat the memory effect as opaque.
SWC_MICRO_INSTR_DEF(
    VecClmulXorPair,
    MicroInstrDef{
        .regModes = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .flags    = MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef,
    })
SWC_MICRO_INSTR_DEF(
    VecClmulXorQuad,
    MicroInstrDef{
        .regModes = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .flags    = MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef,
    })
// Reads all input, factors, and the seed before the output write, and
// permits overlap. Register effects model the encoder's fixed SIMD scratch.
SWC_MICRO_INSTR_DEF(
    VecCarrylessProductSum16,
    MicroInstrDef{
        .regModes = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .flags    = MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef,
    })
// Cache hint for the line holding [op0.reg]. It never faults and has no observable effect, so it
// carries no memory flag: passes neither order it against stores nor read it as a load, and it
// survives dead-code elimination only because it defines nothing.
SWC_MICRO_INSTR_DEF(
    Prefetch,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
// Sanitizer marker: the storage at [op0.reg .. op0.reg+op1.valueU64) was abandoned by a
// '#move'/'#relocate' (moved-from, not reset). Consumed by the sanity pass; encodes to nothing.
SWC_MICRO_INSTR_DEF(
    SanityInvalidate,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
// The pointer stored at [op0.reg + op1.valueU64] is released by the following
// allocator-interface call. The sanity pass consumes and removes this marker.
SWC_MICRO_INSTR_DEF(
    SanityRelease,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
// Preserve a source signed division before its overflow guard bypasses the machine operation.
SWC_MICRO_INSTR_DEF(
    SanityIntDivision,
    MicroInstrDef{
        .regModes   = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .flags      = MicroInstrFlagsE::Zero,
        .opBitsMask = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    Ret,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::TerminatorInstruction,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

SWC_MICRO_INSTR_DEF(
    CallLocal,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::IsCallInstruction | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    CallExtern,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::IsCallInstruction | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    CallIndirect,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 1,
        .flags                 = MicroInstrFlagsE::IsCallInstruction | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

// The encoder aligns, copies and restores the outgoing stack within this one instruction.
// Register allocation only sees the original stack pointer on either side of the call.
SWC_MICRO_INSTR_DEF(
    CallAlignedIndirect,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 1,
        .flags                 = MicroInstrFlagsE::IsCallInstruction | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

SWC_MICRO_INSTR_DEF(
    JumpCond,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::TerminatorInstruction | MicroInstrFlagsE::JumpInstruction | MicroInstrFlagsE::ConditionalJump | MicroInstrFlagsE::UsesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    JumpReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::TerminatorInstruction | MicroInstrFlagsE::JumpInstruction,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    JumpCondImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::TerminatorInstruction | MicroInstrFlagsE::JumpInstruction | MicroInstrFlagsE::ConditionalJump | MicroInstrFlagsE::UsesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })

SWC_MICRO_INSTR_DEF(
    LoadRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    LoadRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    LoadRegPtrImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    LoadRegPtrReloc,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    LoadRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RegisterDefsAtOutput | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })
// A load the optimizer leaves where it is: never hoisted, merged with another read,
// dropped, or reordered with a memory access. It carries the memory-writer flag for
// exactly that reason - every pass that steps around a store steps around it too. What
// 'Swag.atomicLoad' lowers to: an aligned load is already an atomic acquire on x86-64.
SWC_MICRO_INSTR_DEF(
    LoadVolatileRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    LoadMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })
// A store the optimizer leaves where it is: never dropped as dead, merged with another write,
// forwarded to a later read, or reordered with a memory access. What 'Swag.atomicStore' lowers to:
// an aligned store is already an atomic release on x86-64.
SWC_MICRO_INSTR_DEF(
    StoreVolatileMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    LoadMemImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 2,
        .opBitsMask            = (1 << 1),
    })

SWC_MICRO_INSTR_DEF(
    LoadSignedExtRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 4,
        .opBitsMask            = (1 << 2) | (1 << 3),
    })
SWC_MICRO_INSTR_DEF(
    LoadZeroExtRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 4,
        .opBitsMask            = (1 << 2) | (1 << 3),
    })
SWC_MICRO_INSTR_DEF(
    LoadSignedExtRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2) | (1 << 3),
    })
SWC_MICRO_INSTR_DEF(
    LoadZeroExtRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2) | (1 << 3),
    })

// Reads bits 8..15 of the source and zero-extends them to the destination.
SWC_MICRO_INSTR_DEF(
    LoadHighByteRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

SWC_MICRO_INSTR_DEF(
    LoadAddrRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })

SWC_MICRO_INSTR_DEF(
    LoadAmcRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })
SWC_MICRO_INSTR_DEF(
    LoadSignedExtAmcRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })
SWC_MICRO_INSTR_DEF(
    LoadAmcMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })
SWC_MICRO_INSTR_DEF(
    LoadAmcMemImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })
SWC_MICRO_INSTR_DEF(
    LoadAddrAmcRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })

SWC_MICRO_INSTR_DEF(
    VecTestReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    TestRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    TestRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    CmpRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    CmpRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    CmpMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    CmpMemImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 2,
        .opBitsMask            = (1 << 1),
    })

SWC_MICRO_INSTR_DEF(
    SetCondReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::UsesCpuFlags | MicroInstrFlagsE::EncoderRegUseDef,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })
SWC_MICRO_INSTR_DEF(
    ClearReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })

SWC_MICRO_INSTR_DEF(
    OpUnaryMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 1),
    })
// Carry arithmetic reads the incoming flags and defines the outgoing flags.
SWC_MICRO_INSTR_DEF(
    AddCarryRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::UsesCpuFlags | MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })

SWC_MICRO_INSTR_DEF(
    SubtractBorrowRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::UsesCpuFlags | MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })

// Carry arithmetic reads the incoming flags and defines the outgoing flags.
SWC_MICRO_INSTR_DEF(
    SubtractBorrowRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::UsesCpuFlags | MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })

SWC_MICRO_INSTR_DEF(
    OpUnaryReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })

SWC_MICRO_INSTR_DEF(
    LoadCondRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::UsesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3),
    })

SWC_MICRO_INSTR_DEF(
    OpBinaryRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::OpBinaryRegReg,
        .microOpIndex          = 3,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::EncoderRegUseDef | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })
// Non-destructive three-operand arithmetic: dst = src1 op src2. The destination
// can be independent of both inputs. Legacy SSE only writes back into
// one of its inputs - so building `c = a * b` means copying a into c first, and
// those copies survive to the hot loop. AVX's VEX encoding takes the three
// registers directly. The pre-RA peephole folds adjacent scalar copies before
// allocation, and the post-RA peephole catches physical copies separated from
// their operation by operand loads. The vectorizer emits this form directly
// for its 128-bit packed operations to avoid allocating their input copies.
SWC_MICRO_INSTR_DEF(
    OpBinaryRegRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 4,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3),
    })
// Scalar floating or packed arithmetic: dst = left op [base + offset].
// Scalar VEX forms copy upper lanes from left; packed forms replace all lanes.
SWC_MICRO_INSTR_DEF(
    OpBinaryRegRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 4,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RegisterDefsAtOutput | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 2,
        .memOffsetOperandIndex = 5,
        .opBitsMask            = (1 << 3),
    })
// FMA with a memory third operand; the destination is also an input.
// Scalar forms retain its upper lanes; packed forms read and write all lanes.
SWC_MICRO_INSTR_DEF(
    OpTernaryRegRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 4,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 2,
        .memOffsetOperandIndex = 5,
        .opBitsMask            = (1 << 3),
    })
SWC_MICRO_INSTR_DEF(
    OpBinaryRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::EncoderRegUseDef,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 1),
    })
SWC_MICRO_INSTR_DEF(
    OpBinaryRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::OpBinaryRegMem,
        .microOpIndex          = 3,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::EncoderRegUseDef | MicroInstrFlagsE::RegisterDefsAtOutput | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 4,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    OpBinaryRegAmcMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::OpBinaryRegMem,
        .microOpIndex          = 7,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })
SWC_MICRO_INSTR_DEF(
    OpUnaryAmcMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 7,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })
SWC_MICRO_INSTR_DEF(
    OpBinaryAmcMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 7,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })
SWC_MICRO_INSTR_DEF(
    OpBinaryAmcMemImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 7,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2) | (1 << 3),
    })
SWC_MICRO_INSTR_DEF(
    OpBinaryMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::OpBinaryMemReg,
        .microOpIndex          = 3,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 4,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    OpBinaryMemImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::EncoderRegUseDef | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 1),
    })

SWC_MICRO_INSTR_DEF(
    OpTernaryRegRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::OpTernaryRegRegReg,
        .microOpIndex          = 4,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3),
    })

// lock cmpxchg [op1 + op4], op2: compares the memory word with op0, stores op2 on a
// match, and leaves the value it saw in op0 either way. A memory writer whose effect
// stands whether or not anything reads its result.
SWC_MICRO_INSTR_DEF(
    CompareExchangeRegMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 4,
        .opBitsMask            = (1 << 3),
    })
SWC_MICRO_INSTR_DEF(
    LoadVecRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })

SWC_MICRO_INSTR_DEF(
    StoreVecMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })

// Appended after the vector forms to keep prior opcode values stable.
// Indexed movzx: same operand layout as LoadSignedExtAmcRegMem
// [dst, base, index, dstBits, srcBits, mul, add].
SWC_MICRO_INSTR_DEF(
    LoadZeroExtAmcRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })

// Indexed compare against an immediate:
// [base, index, cmpBits, addrBits, mul, add, imm].
SWC_MICRO_INSTR_DEF(
    CmpAmcImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2) | (1 << 3),
    })

// Indexed compare against a register:
// [base, index, src, addrBits, cmpBits, mul, add].
SWC_MICRO_INSTR_DEF(
    CmpAmcReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })

// Packed four-lane permute (pshufd): dst = shuffle(src, control), with dst
// distinct from src allowed. The only non-destructive reg/reg/imm shape in
// the instruction set, hence its own opcode: [dst, src, opBits, control].
// Does not touch the CPU flags.
SWC_MICRO_INSTR_DEF(
    VecShuffleRegRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })

// Non-destructive shift-by-immediate: dst = src <op> imm, with dst distinct
// from src. Legacy SSE shifts write back into their input, so a rotate - which
// needs its source twice - has to copy it first, and that copy is what the
// register allocator was spilling in vectorized ChaCha rounds. VEX names the
// destination separately. Layout [dst, src, opBits, microOp, imm]. Created
// after register allocation by the post-RA peephole, like the three-operand
// arithmetic form; nothing before then emits this opcode. The integer multiply
// writes the CPU flags; the rotate and the packed shifts leave them alone.
SWC_MICRO_INSTR_DEF(
    OpBinaryRegRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 3,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })

// Non-destructive packed unary: dst = op(src), with dst distinct from src.
// Carries the widen, abs, sqrt, and movemask packed forms; movemask is the
// one whose destination is an integer register. Layout [dst, src, opBits,
// microOp]. Does not touch the CPU flags.
SWC_MICRO_INSTR_DEF(
    VecUnaryRegReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 3,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 2),
    })

// Non-destructive three-operand form with an immediate: dst = op(src1, src2,
// imm). Carries the packed float compares, whose predicate rides in the
// immediate. Layout [dst, src1, src2, opBits, microOp, imm]. Does not touch
// the CPU flags.
SWC_MICRO_INSTR_DEF(
    OpTernaryRegRegRegImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 4,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3),
    })

// AVX2 four-dword gather: dst = base[indices], with the scale fixed at four.
// The x64 encoder owns the destructive all-ones mask register. Layout
// [dst, base, indices].
SWC_MICRO_INSTR_DEF(
    VecGatherS32,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Fixed128BitOperands | MicroInstrFlagsE::EncoderRegUseDef,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

// Materializes the address of an instruction-stream label with a relative
// displacement. Layout [dst, label].
SWC_MICRO_INSTR_DEF(
    LoadLabelAddress,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

// Relative 32-bit offsets from this instruction's code position to the named
// labels. The preceding control-flow instruction must make these bytes
// unreachable as instructions. Layout [label0, ...].
SWC_MICRO_INSTR_DEF(
    JumpTableData,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::None, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

// Non-destructive packed widening whose source is memory: dst = op([base +
// offset]), reading the eight bytes the low widening needs. Carries the six
// widen forms of VecUnaryRegReg and nothing else. Layout [dst, base, opBits,
// offset, microOp]. Does not touch the CPU flags.
SWC_MICRO_INSTR_DEF(
    VecUnaryRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 4,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 1,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })

// The indexed form of VecUnaryRegMem: dst = op([base + index * mul + add]),
// reading the eight bytes the low widening needs. Layout [dst, base, index,
// opBits, addrBits, mul, add, microOp], the indexed load's with the
// operation behind it. Does not touch the CPU flags.
SWC_MICRO_INSTR_DEF(
    VecUnaryAmcRegMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 7,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })

// dst = the thread-local slot `index` of the calling thread, read straight from
// the thread environment block: the platform keeps the first slots of a thread
// at a fixed place in it, and one instruction reaches them. What needs it is
// the error state a fallible call leaves behind, read after every such call:
// through the runtime it is an opaque call, which spills everything the caller
// holds. Layout [dst, index]. Does not touch the CPU flags.
SWC_MICRO_INSTR_DEF(
    LoadRegTlsSlot,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

// dst = the 64-bit word `offset` bytes past the thread pointer of the calling
// thread, read through the FS segment as x86-64 Linux sets it up. The C library
// keeps the first thread-local slots at a fixed place there, which the runtime
// learns; the error test after a fallible call and the context lookup read their
// slot with it instead of calling the library. Layout [dst, offset]. Does not
// touch the CPU flags.
SWC_MICRO_INSTR_DEF(
    LoadRegThreadMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
    })

// Memory tests read their operands and define flags without writing a value.
SWC_MICRO_INSTR_DEF(
    TestMemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
    })
SWC_MICRO_INSTR_DEF(
    TestMemImm,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::CompareOrTest | MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::RelocatableMemoryAccess,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 2,
        .opBitsMask            = (1 << 1),
    })

// Compare a scalar float register with an indexed memory operand:
// [lhs, base, index, cmpBits, addrBits, mul, add]. Defines CPU flags.
SWC_MICRO_INSTR_DEF(
    CmpRegAmc,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::DefinesCpuFlags,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })

// Insert an indexed 64-bit memory value into the high half of a vector in place.
// Layout [dst, base, index, valueBits, addrBits, mul, add].
SWC_MICRO_INSTR_DEF(
    VecInsertHigh64Amc,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::UseDef, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::Zero,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 3) | (1 << 4),
    })

// Scalar floating or packed VEX arithmetic: dst = left op [base + index * scale + offset].
SWC_MICRO_INSTR_DEF(
    OpBinaryRegRegAmcMem,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Def, MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 5,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::RegisterDefsAtOutput,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 0,
        .opBitsMask            = (1 << 4),
    })

// Both halves of the 32-byte memory result are zero. The source must come from
// a target zero idiom that also clears the upper vector state; only the late
// paired-zero-store rule emits this form. Register width stays 128 bits.
SWC_MICRO_INSTR_DEF(
    StoreZero32MemReg,
    MicroInstrDef{
        .regModes              = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::None},
        .special               = MicroInstrRegSpecial::None,
        .microOpIndex          = 0,
        .callConvIndex         = 0,
        .flags                 = MicroInstrFlagsE::HasMemBaseOffsetOperands | MicroInstrFlagsE::WritesMemory,
        .memBaseOperandIndex   = 0,
        .memOffsetOperandIndex = 3,
        .opBitsMask            = (1 << 2),
        .fixedMemoryBytes      = 32,
    })

// Retain the direct call's operands and relocation. The callee returns to the original caller.
SWC_MICRO_INSTR_DEF(
    TailCall,
    MicroInstrDef{
        .flags = MicroInstrFlagsE::IsCallInstruction | MicroInstrFlagsE::TerminatorInstruction | MicroInstrFlagsE::RegisterDefsAtOutput,
    })

// Retain the indirect call's operands. The target register is read before the jump, and the
// callee returns to the original caller.
SWC_MICRO_INSTR_DEF(
    TailCallIndirect,
    MicroInstrDef{
        .regModes      = {MicroInstrRegMode::Use, MicroInstrRegMode::None, MicroInstrRegMode::None},
        .callConvIndex = 1,
        .flags         = MicroInstrFlagsE::IsCallInstruction | MicroInstrFlagsE::TerminatorInstruction | MicroInstrFlagsE::RegisterDefsAtOutput,
    })

// Reads four states, factors, shuffle, and all input before writing the states.
// The encoded loop defines flags and uses fixed integer and vector scratch.
SWC_MICRO_INSTR_DEF(
    VecClmulXorQuadRun,
    MicroInstrDef{
        .regModes = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .flags    = MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::EncoderRegUseDef,
    })

// Reads all input and weights before writing the two output rows.
// The encoded loop defines flags and uses fixed integer and vector scratch.
SWC_MICRO_INSTR_DEF(
    VecWeightedByteSums,
    MicroInstrDef{
        .regModes = {MicroInstrRegMode::Use, MicroInstrRegMode::Use, MicroInstrRegMode::Use},
        .flags    = MicroInstrFlagsE::WritesMemory | MicroInstrFlagsE::DefinesCpuFlags | MicroInstrFlagsE::EncoderRegUseDef,
    })

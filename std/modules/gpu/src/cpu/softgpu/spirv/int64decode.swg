#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Decodes the instructions on 64-bit integers, which int64.swg executes.

// Returns the integer operation of an opcode, or `Wide.Add` with `ok` unset.
func wideOp(opcode: SpvOp, ok: *bool)->Wide
{
    deref ok = true
    switch opcode
    {
    case SpvOp.IAdd:
        return .Add

    case SpvOp.ISub:
        return .Sub

    case SpvOp.IMul:
        return .Mul

    case SpvOp.UDiv:
        return .UDiv

    case SpvOp.SDiv:
        return .SDiv

    case SpvOp.UMod:
        return .UMod

    case SpvOp.SRem:
        return .SRem

    case SpvOp.SMod:
        return .SMod

    case SpvOp.ShiftLeftLogical:
        return .Shl

    case SpvOp.ShiftRightLogical:
        return .ShrL

    case SpvOp.ShiftRightArithmetic:
        return .ShrA

    case SpvOp.IEqual:
        return .IEq

    case SpvOp.INotEqual:
        return .INe

    case SpvOp.UGreaterThan:
        return .UGt

    case SpvOp.SGreaterThan:
        return .SGt

    case SpvOp.UGreaterThanEqual:
        return .UGe

    case SpvOp.SGreaterThanEqual:
        return .SGe

    case SpvOp.ULessThan:
        return .ULt

    case SpvOp.SLessThan:
        return .SLt

    case SpvOp.ULessThanEqual:
        return .ULe

    case SpvOp.SLessThanEqual:
        return .SLe

    case SpvOp.SNegate:
        return .Neg

    case SpvOp.BitCount:
        return .BitCount

    default:
        deref ok = false
        return .Add
    }
}

impl Decoder
{
    // Returns whether a value is a 64-bit integer or a vector of them.
    mtd isWide(id: u32)->bool
    {
        let kind = .valueKind(id)
        return kind == .U64 or kind == .S64
    }

    // Emits a 64-bit integer instruction `[op, sub, d, a, b, lanes, bStride]`.
    mtd emitWide(sub: Wide, d, a, b, lanes, bStride: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        .emitIns(.Int64, [cast(u32, sub), d, a, b, lanes, bStride])
    }

    // Emits a conversion from or to 64-bit integers.
    mtd emitWideConversion(at: u32, sub: Wide)
        where ends any Module.code
        where ends any Module.sites
    {
        .emitWide(sub, .operand(at, 2), .operand(at, 3), .operand(at, 3), .componentsOf(.word(at, 3)), 1)
    }

    // Emits the instructions that work on 64-bit integers, and returns whether `opcode` is one.
    mtd emitWideInstruction(at, len: u32, opcode: SpvOp)->bool fail
        where ends any Module.code
        where ends any Module.sites
    {
        switch opcode
        {
        case SpvOp.UConvert, SpvOp.SConvert:
            let wide = .isWide(.word(at, 2))
            if wide == .isWide(.word(at, 3))
            {
                .emitCopy(.operand(at, 2), .operand(at, 3), .operandWords(at, 2))
            }
            else
            {
                .emitWideConversion(at, not wide ? Wide.Truncate : (opcode == SpvOp.UConvert ? Wide.ZeroExtend : Wide.SignExtend))
            }

            return true

        case SpvOp.ConvertSToF, SpvOp.ConvertUToF:
            if not .isWide(.word(at, 3))
            {
                return false
            }

            .emitWideConversion(at, opcode == SpvOp.ConvertSToF ? Wide.SToF : Wide.UToF)
            return true

        case SpvOp.ConvertFToS, SpvOp.ConvertFToU:
            if not .isWide(.word(at, 2))
            {
                return false
            }

            .emitWideConversion(at, opcode == SpvOp.ConvertFToS ? Wide.FToS : Wide.FToU)
            return true

        case SpvOp.AtomicStore:
            if not .isWide(.word(at, 4))
            {
                return false
            }

            .emitIns(.Atomic64, [cast(u32, Atomic64Kind.Store), 0, .operand(at, 1), .operand(at, 4), 0])
            return true

        case SpvOp.BitwiseAnd, SpvOp.BitwiseOr, SpvOp.BitwiseXor, SpvOp.Not, SpvOp.Bitcast,
             SpvOp.CopyLogical, SpvOp.CompositeConstruct, SpvOp.CompositeExtract,
             SpvOp.CompositeInsert, SpvOp.VectorShuffle, SpvOp.CopyObject,
             SpvOp.Phi, SpvOp.Load, SpvOp.AccessChain, SpvOp.InBoundsAccessChain,
             SpvOp.FunctionCall, SpvOp.ExtInst, SpvOp.VectorExtractDynamic,
             SpvOp.VectorInsertDynamic, SpvOp.ArrayLength, SpvOp.SampledImage,
             SpvOp.Image, SpvOp.Select, SpvOp.ConvertUToAccelerationStructureKHR:
            return false

        default:
            break
        }

        let atomic = atomicIns(opcode)
        if atomic != Ins.Nop
        {
            if not .isWide(.word(at, 2))
            {
                return false
            }

            // `Atomic64Kind` lists the operations in the order of the 32-bit ones.
            #assert(cast(u32, Atomic64Kind.Dec) == cast(u32, Ins.AtomicDec) - cast(u32, Ins.AtomicAdd))
            let compares = atomic == Ins.AtomicCas
            .emitIns(.Atomic64, [cast(u32, atomic) - cast(u32, Ins.AtomicAdd), .operand(at, 2), .operand(at, 3),
                                 compares ? .operand(at, 7) : (len > 6 ? .operand(at, 6) : 0), compares ? .operand(at, 8) : 0])
            return true
        }

        // Binary and unary operations on 64-bit operands.
        if len < 4 or not producesValue(opcode) or not .isWide(.word(at, 3))
        {
            return false
        }

        var ok  = false
        let sub = wideOp(opcode, ref ok)
        if not ok
        {
            try .unsupportedWidth(.valueKind(.word(at, 3)), opcode)
        }

        let lanes = .componentsOf(.word(at, 3))
        if sub == Wide.Neg or sub == Wide.BitCount
        {
            .emitWide(sub, .operand(at, 2), .operand(at, 3), .operand(at, 3), lanes, 2)
            return true
        }

        .emitWide(sub, .operand(at, 2), .operand(at, 3), .operand(at, 4), lanes, scalarWords(.valueKind(.word(at, 4))))
        return true
    }
}

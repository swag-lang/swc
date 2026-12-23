#global namespace SoftGpu.Spirv

using Swag, Core

// Decodes the instructions on 64-bit integers, which int64.swg executes.

// Returns the 64-bit integer operation of an opcode, or `Wide.Add` with `ok` unset.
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
    // Returns whether a type is a 64-bit integer or a vector of them.
    mtd isWide(type: u32)->bool
    {
        var scalar = type
        if .typeOf(scalar).kind == .Vector
        {
            scalar = .typeOf(scalar).elem
        }

        return .typeOf(scalar).kind == .Int and .typeOf(scalar).bits == 64
    }

    // Returns the number of elements of a scalar or vector type.
    mtd elementCount(type: u32)->u32
    {
        return .typeOf(type).kind == .Vector ? .typeOf(type).count : 1
    }

    // Emits a 64-bit integer instruction `[op, sub, d, a, b, lanes, bStride]`.
    mtd emitWide(sub: Wide, d, a, b, lanes, bStride: u32)
    {
        .op(.Int64)
        .emit(cast(u32, sub))
        .emit(d)
        .emit(a)
        .emit(b)
        .emit(lanes)
        .emit(bStride)
    }

    // Emits the instructions that work on 64-bit integers, and returns whether `opcode` is one.
    mtd emitWideInstruction(at, len: u32, opcode: SpvOp)->bool fail
    {
        var ok = false
        switch opcode
        {
        case SpvOp.UConvert, SpvOp.SConvert:
            let res      = .word(at, 2)
            let src      = .word(at, 3)
            let lanes    = .elementCount(.ids[.word(at, 1)].type)
            let toWide   = .isWide(.ids[.word(at, 1)].type)
            let fromWide = .isWide(.ids[src].type)
            if toWide == fromWide
            {
                .emitCopy(.slotOf(res), .slotOf(src), .wordsOfValue(res))
            }
            else if toWide
            {
                .emitWide(opcode == SpvOp.UConvert ? Wide.ZeroExtend : Wide.SignExtend, .slotOf(res), .slotOf(src), .slotOf(src), lanes, 1)
            }
            else
            {
                .emitWide(Wide.Truncate, .slotOf(res), .slotOf(src), .slotOf(src), lanes, 1)
            }

            return true

        case SpvOp.ConvertSToF, SpvOp.ConvertUToF:
            let src = .word(at, 3)
            if not .isWide(.ids[src].type)
            {
                return false
            }

            .emitWide(opcode == SpvOp.ConvertSToF ? Wide.SToF : Wide.UToF,
                      .slotOf(.word(at, 2)),
                      .slotOf(src),
                      .slotOf(src),
                      .elementCount(.ids[src].type),
                      1)
            return true

        case SpvOp.ConvertFToS, SpvOp.ConvertFToU:
            let typeId = .word(at, 1)
            if not .isWide(.ids[typeId].type)
            {
                return false
            }

            let src = .word(at, 3)
            .emitWide(opcode == SpvOp.ConvertFToS ? Wide.FToS : Wide.FToU,
                      .slotOf(.word(at, 2)),
                      .slotOf(src),
                      .slotOf(src),
                      .elementCount(.ids[typeId].type),
                      1)
            return true

        case SpvOp.AtomicIIncrement, SpvOp.AtomicIDecrement, SpvOp.AtomicLoad,
             SpvOp.AtomicExchange, SpvOp.AtomicIAdd, SpvOp.AtomicISub, SpvOp.AtomicSMin,
             SpvOp.AtomicUMin, SpvOp.AtomicSMax, SpvOp.AtomicUMax, SpvOp.AtomicAnd,
             SpvOp.AtomicOr, SpvOp.AtomicXor, SpvOp.AtomicCompareExchange:
            if not .isWide(.ids[.word(at, 1)].type)
            {
                return false
            }

            var kind    = Atomic64Kind.Add
            var value   = 0_u32
            var compare = 0_u32
            switch opcode
            {
            case SpvOp.AtomicIIncrement: kind = .Inc
            case SpvOp.AtomicIDecrement: kind = .Dec
            case SpvOp.AtomicLoad:       kind = .Load
            case SpvOp.AtomicExchange:   kind = .Exch
            case SpvOp.AtomicIAdd:       kind = .Add
            case SpvOp.AtomicISub:       kind = .Sub
            case SpvOp.AtomicSMin:       kind = .SMin
            case SpvOp.AtomicUMin:       kind = .UMin
            case SpvOp.AtomicSMax:       kind = .SMax
            case SpvOp.AtomicUMax:       kind = .UMax
            case SpvOp.AtomicAnd:        kind = .And
            case SpvOp.AtomicOr:         kind = .Or
            case SpvOp.AtomicXor:        kind = .Xor
            default: kind = .Cas
            }

            if opcode == SpvOp.AtomicCompareExchange
            {
                value   = .slotOf(.word(at, 7))
                compare = .slotOf(.word(at, 8))
            }
            else if len > 6
            {
                value = .slotOf(.word(at, 6))
            }

            .op(.Atomic64)
            .emit(cast(u32, kind))
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(value)
            .emit(compare)
            return true

        case SpvOp.AtomicStore:
            if not .isWide(.ids[.word(at, 4)].type)
            {
                return false
            }

            .op(.Atomic64)
            .emit(cast(u32, Atomic64Kind.Store))
            .emit(0)
            .emit(.slotOf(.word(at, 1)))
            .emit(.slotOf(.word(at, 4)))
            .emit(0)
            return true

        case SpvOp.Select:
            let res = .word(at, 2)
            if not .isWide(.ids[.word(at, 1)].type)
            {
                return false
            }

            let cond  = .word(at, 3)
            let lanes = .elementCount(.ids[.word(at, 1)].type)
            let step  = .wordsOfValue(cond) == 1 and lanes > 1 ? 0_u32 : 1_u32
            for i in lanes
            {
                .op(.Select)
                .emit(.slotOf(res) + i * 2)
                .emit(.slotOf(cond) + i * step)
                .emit(.slotOf(.word(at, 4)) + i * 2)
                .emit(.slotOf(.word(at, 5)) + i * 2)
                .emit(2)
                .emit(0)
            }

            return true

        default:
            break
        }

        // Binary and unary operations on 64-bit operands.
        if len < 4 or not producesValue(cast(u32, opcode))
        {
            return false
        }

        let first = .word(at, 3)
        if first >= .ids.count or .ids[first].kind != .Value or not .isWide(.ids[first].type)
        {
            return false
        }

        switch opcode
        {
        case SpvOp.BitwiseAnd, SpvOp.BitwiseOr, SpvOp.BitwiseXor, SpvOp.Not, SpvOp.Bitcast,
             SpvOp.CopyLogical, SpvOp.CompositeConstruct, SpvOp.CompositeExtract,
             SpvOp.CompositeInsert, SpvOp.VectorShuffle, SpvOp.CopyObject,
             SpvOp.Phi, SpvOp.Load, SpvOp.AccessChain, SpvOp.InBoundsAccessChain,
             SpvOp.FunctionCall, SpvOp.ExtInst, SpvOp.VectorExtractDynamic,
             SpvOp.VectorInsertDynamic, SpvOp.ArrayLength, SpvOp.SampledImage, SpvOp.Image:
            return false

        default: break
        }

        let sub = wideOp(opcode, ref ok)
        if not ok
        {
            var message = String.from("unsupported 64-bit integer instruction ")
            message += spvOpName(cast(u32, opcode))
            fail rejection(message)
        }

        let lanes = .elementCount(.ids[first].type)
        if sub == Wide.Neg or sub == Wide.BitCount
        {
            .emitWide(sub, .slotOf(.word(at, 2)), .slotOf(first), .slotOf(first), lanes, 2)
            return true
        }

        let second  = .word(at, 4)
        var bStride = 2_u32
        if .wordsOfValue(second) == 1 and .elementCount(.ids[first].type) == 1
        {
            bStride = 1
        }
        else if not .isWide(.ids[second].type)
        {
            bStride = 1
        }

        .emitWide(sub, .slotOf(.word(at, 2)), .slotOf(first), .slotOf(second), lanes, bStride)
        return true
    }
}

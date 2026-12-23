#global namespace SoftGpu.Spirv

using Swag, Core

// Instructions of a function body.

// Returns whether an opcode in a function body defines a value, so that its result type and id
// are the first two operands.
func producesValue(opcode: u32)->bool
{
    if opcode == 1 or
       opcode == 12 or
       opcode == 57 or
       opcode == 60 or
       opcode == 61 or
       opcode == 245 or
       opcode == 400 or
       (opcode >= 401 and opcode <= 403)
    {
        return true
    }

    if opcode >= 65 and opcode <= 70
    {
        return true
    }

    if opcode >= 77 and opcode <= 84
    {
        return true
    }

    if opcode >= 86 and opcode <= 107 and opcode != 99
    {
        return true
    }

    if opcode >= 109 and opcode <= 124
    {
        return true
    }

    if opcode >= 126 and opcode <= 152
    {
        return true
    }

    if opcode >= 154 and opcode <= 191
    {
        return true
    }

    if opcode >= 194 and opcode <= 205
    {
        return true
    }

    if opcode >= 207 and opcode <= 215
    {
        return true
    }

    if opcode == 227 or (opcode >= 229 and opcode <= 242)
    {
        return true
    }

    if (opcode >= 305 and opcode <= 316) or opcode == 320
    {
        return true
    }

    if (opcode >= 333 and opcode <= 366) or opcode == 4431
    {
        return true
    }

    if opcode == 4447 or opcode == 4477 or opcode == 4479 or (opcode >= 6016 and opcode <= 6032)
    {
        return true
    }

    if opcode == 4450 or opcode == 4451 or opcode == 4452 or opcode == 5381
    {
        return true
    }

    return false
}

// Returns the binary operation that an opcode maps to, or `Ins.Nop`.
func binaryIns(opcode: SpvOp)->Ins
{
    switch opcode
    {
    case SpvOp.IAdd:                             return .IAdd
    case SpvOp.ISub:                             return .ISub
    case SpvOp.IMul:                             return .IMul
    case SpvOp.UDiv:                             return .UDiv
    case SpvOp.SDiv:                             return .SDiv
    case SpvOp.UMod:                             return .UMod
    case SpvOp.SRem:                             return .SRem
    case SpvOp.SMod:                             return .SMod
    case SpvOp.ShiftLeftLogical:                 return .Shl
    case SpvOp.ShiftRightLogical:                return .ShrL
    case SpvOp.ShiftRightArithmetic:             return .ShrA
    case SpvOp.BitwiseOr, SpvOp.LogicalOr:       return .Or
    case SpvOp.BitwiseXor:                       return .Xor
    case SpvOp.BitwiseAnd, SpvOp.LogicalAnd:     return .And
    case SpvOp.FAdd:                             return .FAdd
    case SpvOp.FSub:                             return .FSub
    case SpvOp.FMul:                             return .FMul
    case SpvOp.FDiv:                             return .FDiv
    case SpvOp.FRem:                             return .FRem
    case SpvOp.FMod:                             return .FMod
    case SpvOp.IEqual, SpvOp.LogicalEqual:       return .IEq
    case SpvOp.INotEqual, SpvOp.LogicalNotEqual: return .INe
    case SpvOp.UGreaterThan:                     return .UGt
    case SpvOp.SGreaterThan:                     return .SGt
    case SpvOp.UGreaterThanEqual:                return .UGe
    case SpvOp.SGreaterThanEqual:                return .SGe
    case SpvOp.ULessThan:                        return .ULt
    case SpvOp.SLessThan:                        return .SLt
    case SpvOp.ULessThanEqual:                   return .ULe
    case SpvOp.SLessThanEqual:                   return .SLe
    case SpvOp.FOrdEqual:                        return .FEq
    case SpvOp.FOrdNotEqual:                     return .FNe
    case SpvOp.FOrdLessThan:                     return .FLt
    case SpvOp.FOrdGreaterThan:                  return .FGt
    case SpvOp.FOrdLessThanEqual:                return .FLe
    case SpvOp.FOrdGreaterThanEqual:             return .FGe
    case SpvOp.FUnordEqual:                      return .FUEq
    case SpvOp.FUnordNotEqual:                   return .FUNe
    case SpvOp.FUnordLessThan:                   return .FULt
    case SpvOp.FUnordGreaterThan:                return .FUGt
    case SpvOp.FUnordLessThanEqual:              return .FULe
    case SpvOp.FUnordGreaterThanEqual:           return .FUGe
    case SpvOp.Ordered:                          return .FOrdered
    case SpvOp.Unordered:                        return .FUnordered
    case SpvOp.IAddCarry:                        return .IAddCarry
    case SpvOp.ISubBorrow:                       return .ISubBorrow
    case SpvOp.UMulExtended:                     return .UMulExt
    case SpvOp.SMulExtended:                     return .SMulExt
    default:                                     return .Nop
    }
}

// Returns the unary operation that an opcode maps to, or `Ins.Nop`.
func unaryIns(opcode: SpvOp)->Ins
{
    switch opcode
    {
    case SpvOp.SNegate:     return .SNeg
    case SpvOp.FNegate:     return .FNeg
    case SpvOp.Not:         return .Not
    case SpvOp.LogicalNot:  return .LNot
    case SpvOp.ConvertFToS: return .FToS
    case SpvOp.ConvertFToU: return .FToU
    case SpvOp.ConvertSToF: return .SToF
    case SpvOp.ConvertUToF: return .UToF
    case SpvOp.IsNan:       return .IsNan
    case SpvOp.IsInf:       return .IsInf
    case SpvOp.IsFinite:    return .IsFinite
    case SpvOp.IsNormal:    return .IsNormal
    case SpvOp.BitCount:    return .BitCount
    case SpvOp.BitReverse:  return .BitRev
    case SpvOp.SignBitSet:  return .SignBit
    case SpvOp.Bitcast, SpvOp.CopyLogical: return .Copy
    case SpvOp.Any:         return .AnyOf
    case SpvOp.All:         return .AllOf
    default:                return .Nop
    }
}

impl Decoder
{
    // Walks literal indices of a composite and returns the word offset and the type reached.
    mtd compositeOffset(type: u32, at, first, last: u32, offset: *u32)->u32
    {
        var cur = type
        deref offset = 0
        for i in first until last
        {
            let index = .word(at, i)
            let info  = .typeOf(cur)
            switch info.kind
            {
            case .Struct:
                let member = ref .mod.members[info.first + index]
                deref offset += member.wordOffset
                cur = member.type

            case .Vector, .Matrix, .Array:
                deref offset += index * .typeOf(info.elem).words
                cur = info.elem

            default:
                break
            }
        }

        return cur
    }

    // Emits one instruction of a function body.
    mtd emitInstruction(at, len: u32, opcode: SpvOp) fail
    {
        let typed = try .emitTypedInstruction(at, len, opcode)
        if typed
        {
            return
        }

        let grouped = try .emitSubgroup(at, len, opcode)
        if grouped
        {
            return
        }

        let wide = try .emitWideInstruction(at, len, opcode)
        if wide
        {
            return
        }

        let binary = binaryIns(opcode)
        if binary != Ins.Nop
        {
            let res = .word(at, 2)
            .op(binary)
            .emit(.slotOf(res))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))
            return
        }

        let unary = unaryIns(opcode)
        if unary != Ins.Nop
        {
            let res = .word(at, 2)
            .op(unary)
            .emit(.slotOf(res))
            .emit(.slotOf(.word(at, 3)))
            .emit(unary == Ins.AnyOf or unary == Ins.AllOf ? .wordsOfValue(.word(at, 3)) : .wordsOfValue(res))
            return
        }

        switch opcode
        {
        case SpvOp.Line:
            .curFile = .ids[.word(at, 1)].index
            .curLine = .word(at, 2)

        case SpvOp.NoLine:
            .curLine = 0

        case SpvOp.Undef:
            .markUnset(.slotOf(.word(at, 2)), .wordsOfValue(.word(at, 2)))

        case SpvOp.Nop, SpvOp.Name, SpvOp.MemberName, SpvOp.Source,
             SpvOp.LifetimeStart, SpvOp.LifetimeStop, SpvOp.MemoryBarrier,
             SpvOp.Function, SpvOp.FunctionParameter, SpvOp.Phi:
            break

        case SpvOp.Label:
            let label = .word(at, 1)
            .ids[label].index = cast(u32, .mod.code.count)
            .curLabel         = label
            .curLine          = 0     // A line covers the rest of its block.
            while .mergeStack.count > 0 and .mergeStack.back() == label
            {
                .mergeStack.removeBack()
            }

            if .mod.tangled
            {
                .enterLoopBlock(at)
            }

        case SpvOp.SelectionMerge:
            .mergeStack.add(.word(at, 1))

        case SpvOp.LoopMerge:
            .mergeStack.add(.word(at, 1))

        case SpvOp.Variable:

            // A variable with an initializer runs it every time its function is entered.
            if len > 4
            {
                let id    = .word(at, 2)
                let words = .typeOf(.typeOf(.ids[id].type).elem).words
                .emitCopy(.ids[id].ptrW1, .slotOf(.word(at, 4)), words)
            }
            else if .mod.checked
            {
                let id = ref .ids[.word(at, 2)]
                .emit(cast(u32, Ins.Unset))
                .emit(id.ptrW1)
                .emit(.typeOf(.typeOf(id.type).elem).words)
            }

        case SpvOp.Load:
            try .emitLoad(at)

        case SpvOp.Store:
            try .emitStore(.word(at, 1), .word(at, 2))

        case SpvOp.CopyMemory:
            let dstPtr  = .ids[.word(at, 1)]
            let srcPtr  = .ids[.word(at, 2)]
            let pointee = .typeOf(dstPtr.type).elem
            if isExplicit(.typeOf(dstPtr.type).storage)
            {
                try .requireLayout(ref dstPtr, pointee)
            }

            if isExplicit(.typeOf(srcPtr.type).storage)
            {
                try .requireLayout(ref srcPtr, pointee)
            }

            let effects = .mod.sideEffects
            .mod.scratchWords = Math.max(.mod.scratchWords, .typeOf(pointee).words)
            .op(.CopyMem)
            .emit(dstPtr.slot)
            .emit(srcPtr.slot)
            .emit(pointee)
            .emit(dstPtr.mStride | (dstPtr.mRow ? 0x8000_0000 : 0))
            .emit(srcPtr.mStride | (srcPtr.mRow ? 0x8000_0000 : 0))
            .emit(isExplicit(.typeOf(dstPtr.type).storage) ? 1 : 0)
            .emit(isExplicit(.typeOf(srcPtr.type).storage) ? 1 : 0)
            if isLocalStorage(.typeOf(dstPtr.type).storage)
            {
                .mod.sideEffects = effects
            }

        case SpvOp.AccessChain, SpvOp.InBoundsAccessChain, SpvOp.PtrAccessChain:
            try .emitChain(at, len)

        case SpvOp.PtrEqual, SpvOp.PtrNotEqual, SpvOp.PtrDiff:
            try .emitPointerCompare(at, opcode)

        case SpvOp.CopyObject:
            let res = .word(at, 2)
            let src = .ids[.word(at, 3)]
            if .typeOf(src.type).kind == .Pointer
            {
                let dst = ref .ids[res]
                dst.slot      = src.slot
                dst.ptrStatic = src.ptrStatic
                dst.ptrW0     = src.ptrW0
                dst.ptrW1     = src.ptrW1
                dst.descVar   = src.descVar
                dst.descArray = src.descArray
                dst.mStride   = src.mStride
                dst.mRow      = src.mRow
            }
            else if not .forwardValue(res, .word(at, 3), 0)
            {
                .emitCopy(.slotOf(res), src.slot, .wordsOfValue(res))
            }

        case SpvOp.ArrayLength:
            let ptr     = .ids[.word(at, 3)]
            let structT = .typeOf(.typeOf(ptr.type).elem)
            let member  = ref .mod.members[structT.first + .word(at, 4)]
            .op(.ArrayLen)
            .emit(.slotOf(.word(at, 2)))
            .emit(ptr.slot)
            .emit(member.offset)
            .emit(.typeOf(member.type).arrayStride)

        case SpvOp.CompositeConstruct:
            let res    = .word(at, 2)
            var offset = 0_u32
            var all    = true
            for i in len - 3
            {
                all = all and .ids[.word(at, 3 + i)].isConst
            }

            for i in len - 3
            {
                let part  = .word(at, 3 + i)
                let count = .wordsOfValue(part)
                if all
                {
                    // Every part is a constant: the result is one, and starts with its value.
                    .copyTemplate(.slotOf(res) + offset, .slotOf(part), count)
                }
                else
                {
                    .emitCopy(.slotOf(res) + offset, .slotOf(part), count)
                }

                offset += count
            }

            .ids[res].isConst = all

        case SpvOp.CompositeExtract:
            let res    = .word(at, 2)
            let src    = .word(at, 3)
            var offset = 0_u32
            discard .compositeOffset(.ids[src].type, at, 4, len, ref offset)
            if not .forwardValue(res, src, offset)
            {
                .emitCopy(.slotOf(res), .slotOf(src) + offset, .wordsOfValue(res))
            }

        case SpvOp.CompositeInsert:
            let res       = .word(at, 2)
            let object    = .word(at, 3)
            let composite = .word(at, 4)
            var offset    = 0_u32
            discard .compositeOffset(.ids[composite].type, at, 5, len, ref offset)
            .emitCopy(.slotOf(res), .slotOf(composite), .wordsOfValue(res))
            .emitCopy(.slotOf(res) + offset, .slotOf(object), .wordsOfValue(object))

        case SpvOp.VectorShuffle:
            let res    = .word(at, 2)
            let first  = .word(at, 3)
            let second = .word(at, 4)
            let count1 = .wordsOfValue(first)
            let total  = len - 5

            // One run of one source is the source itself.
            let sel0 = .word(at, 5)
            if sel0 != NoValue
            {
                var whole = true
                for k in total
                {
                    whole = whole and .word(at, 5 + k) == sel0 + k and (sel0 < count1) == (sel0 + k < count1)
                }

                if whole and (sel0 < count1 ? .forwardValue(res, first, sel0) : .forwardValue(res, second, sel0 - count1))
                {
                    return
                }
            }

            var i = 0_u32
            while i < total
            {
                let sel = .word(at, 5 + i)
                if sel == NoValue
                {
                    i += 1
                    continue
                }

                let src = sel < count1 ? .slotOf(first) + sel : .slotOf(second) + sel - count1

                // Merge a run of consecutive components of the same source.
                var run = 1_u32
                while i + run < total
                {
                    let next = .word(at, 5 + i + run)
                    if next != sel + run or (sel < count1 and next >= count1)
                    {
                        break
                    }

                    run += 1
                }

                .emitCopy(.slotOf(res) + i, src, run)
                i += run
            }

        case SpvOp.VectorExtractDynamic:
            .op(.ExtractDyn)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))

        case SpvOp.VectorInsertDynamic:
            .op(.InsertDyn)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(.wordsOfValue(.word(at, 3)))

        case SpvOp.Select:
            let res  = .word(at, 2)
            let cond = .word(at, 3)
            let n    = .wordsOfValue(res)
            .op(.Select)
            .emit(.slotOf(res))
            .emit(.slotOf(cond))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(n)
            .emit(.wordsOfValue(cond) == 1 and n > 1 ? 0 : 1)

        case SpvOp.BitFieldInsert:
            .op(.BitInsert)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(.slotOf(.word(at, 6)))
            .emit(.wordsOfValue(.word(at, 2)))

        case SpvOp.BitFieldSExtract, SpvOp.BitFieldUExtract:
            .op(opcode == SpvOp.BitFieldSExtract ? Ins.BitExtractS : Ins.BitExtractU)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(.wordsOfValue(.word(at, 2)))

        case SpvOp.VectorTimesScalar, SpvOp.MatrixTimesScalar:
            .op(.VecScalar)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 2)))

        case SpvOp.VectorTimesMatrix:
            let matrix = .typeOf(.ids[.word(at, 4)].type)
            .op(.VecMat)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(matrix.count)
            .emit(.typeOf(matrix.elem).count)

        case SpvOp.MatrixTimesVector:
            let matrix = .typeOf(.ids[.word(at, 3)].type)
            .op(.MatVec)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(matrix.count)
            .emit(.typeOf(matrix.elem).count)

        case SpvOp.MatrixTimesMatrix:
            let left  = .typeOf(.ids[.word(at, 3)].type)
            let right = .typeOf(.ids[.word(at, 4)].type)
            .op(.MatMat)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(left.count)
            .emit(.typeOf(left.elem).count)
            .emit(right.count)

        case SpvOp.OuterProduct:
            .op(.Outer)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))
            .emit(.wordsOfValue(.word(at, 4)))

        case SpvOp.Transpose:
            let matrix = .typeOf(.ids[.word(at, 3)].type)
            .op(.Transpose)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(matrix.count)
            .emit(.typeOf(matrix.elem).count)

        case SpvOp.Dot:
            .op(.Dot)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))

        case SpvOp.DPdx, SpvOp.DPdxFine, SpvOp.DPdy, SpvOp.DPdyFine, SpvOp.Fwidth,
             SpvOp.FwidthFine, SpvOp.DPdxCoarse, SpvOp.DPdyCoarse, SpvOp.FwidthCoarse:
            var kind = 0_u32
            switch opcode
            {
            case SpvOp.DPdx, SpvOp.DPdxFine:     kind = 0
            case SpvOp.DPdy, SpvOp.DPdyFine:     kind = 1
            case SpvOp.Fwidth, SpvOp.FwidthFine: kind = 2
            case SpvOp.DPdxCoarse:               kind = 3
            case SpvOp.DPdyCoarse:               kind = 4
            default: kind = 5
            }

            .shareValue(.slotOf(.word(at, 3)), .wordsOfValue(.word(at, 3)))
            .op(.Deriv)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.wordsOfValue(.word(at, 3)))
            .emit(kind)

        case SpvOp.ControlBarrier:
            .op(.Barrier)

        case SpvOp.AtomicIIncrement, SpvOp.AtomicIDecrement, SpvOp.AtomicLoad:
            .op(opcode == SpvOp.AtomicIIncrement ? Ins.AtomicInc : opcode == SpvOp.AtomicIDecrement ? Ins.AtomicDec : Ins.AtomicLoad)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))

        case SpvOp.AtomicStore:
            .op(.AtomicStore)
            .emit(.slotOf(.word(at, 1)))
            .emit(.slotOf(.word(at, 4)))

        case SpvOp.AtomicCompareExchange:
            .op(.AtomicCas)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 8)))
            .emit(.slotOf(.word(at, 7)))

        case SpvOp.AtomicExchange, SpvOp.AtomicIAdd, SpvOp.AtomicISub,
             SpvOp.AtomicSMin, SpvOp.AtomicUMin, SpvOp.AtomicSMax,
             SpvOp.AtomicUMax, SpvOp.AtomicAnd, SpvOp.AtomicOr, SpvOp.AtomicXor:
            var ins = Ins.AtomicAdd
            switch opcode
            {
            case SpvOp.AtomicExchange: ins = .AtomicExch
            case SpvOp.AtomicIAdd:     ins = .AtomicAdd
            case SpvOp.AtomicISub:     ins = .AtomicSub
            case SpvOp.AtomicSMin:     ins = .AtomicSMin
            case SpvOp.AtomicUMin:     ins = .AtomicUMin
            case SpvOp.AtomicSMax:     ins = .AtomicSMax
            case SpvOp.AtomicUMax:     ins = .AtomicUMax
            case SpvOp.AtomicAnd:      ins = .AtomicAnd
            case SpvOp.AtomicOr:       ins = .AtomicOr
            default: ins = .AtomicXor
            }

            .op(ins)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 6)))

        case SpvOp.ExtInst:
            if .word(at, 3) != .glslSet
            {
                fail reject("unsupported extended instruction set")
            }

            let glslOp = .word(at, 4)
            if glslOp >= cast(u32, GlslOp.InterpolateAtCentroid) and glslOp <= cast(u32, GlslOp.InterpolateAtOffset)
            {
                try .checkInterpolant(.word(at, 5), .word(at, 2))
            }

            .op(.ExtInst)
            .emit(.slotOf(.word(at, 2)))
            .emit(glslOp)
            .emit(.wordsOfValue(.word(at, 2)))
            .emit(len - 5)
            for i in len - 5
            {
                let arg = .word(at, 5 + i)
                .emit(.slotOf(arg))
                .emit(.wordsOfValue(arg))
            }

        case SpvOp.Image:
            .emitCopy(.slotOf(.word(at, 2)), .slotOf(.word(at, 3)), 2)

        case SpvOp.SampledImage:
            .emitCopy(.slotOf(.word(at, 2)), .slotOf(.word(at, 3)), 2)
            .emitCopy(.slotOf(.word(at, 2)) + 2, .slotOf(.word(at, 4)), 2)

        case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod,
             SpvOp.ImageSampleDrefImplicitLod, SpvOp.ImageSampleDrefExplicitLod,
             SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod,
             SpvOp.ImageSampleProjDrefImplicitLod, SpvOp.ImageSampleProjDrefExplicitLod,
             SpvOp.ImageFetch, SpvOp.ImageGather, SpvOp.ImageDrefGather, SpvOp.ImageRead,
             SpvOp.ImageWrite, SpvOp.ImageQuerySizeLod, SpvOp.ImageQuerySize,
             SpvOp.ImageQueryLod, SpvOp.ImageQueryLevels, SpvOp.ImageQuerySamples:
            if opcode == SpvOp.ImageWrite
            {
                .mod.sideEffects = true
            }

            try .emitImage(at, len, opcode)

        case SpvOp.ImageTexelPointer:
            try .emitTexelPointer(at)

        case SpvOp.ImageSparseSampleImplicitLod, SpvOp.ImageSparseSampleExplicitLod,
             SpvOp.ImageSparseSampleDrefImplicitLod, SpvOp.ImageSparseSampleDrefExplicitLod,
             SpvOp.ImageSparseFetch, SpvOp.ImageSparseGather,
             SpvOp.ImageSparseDrefGather, SpvOp.ImageSparseRead:
            try .emitSparse(at, len, opcode)

        case SpvOp.ImageSparseTexelsResident:
            .emitTexelsResident(at)

        case SpvOp.FunctionCall:
            let callee = .ids[.word(at, 3)].index
            let info   = ref .mod.functions[callee]
            let res    = .word(at, 2)
            .op(.Call)
            .callPatches.add({cast(u32, .mod.code.count), callee})
            .emit(0)
            .emit(.typeOf(info.returnType).kind == .Void ? NoValue : .slotOf(res))
            .emit(len - 4)
            for i in len - 4
            {
                .emit(info.params[i])
                .emit(.slotOf(.word(at, 4 + i)))
                .emit(info.paramWords[i])
            }

        case SpvOp.Return:
            .op(.Ret)

        case SpvOp.ReturnValue:
            .op(.RetVal)
            .emit(.slotOf(.word(at, 1)))
            .emit(.wordsOfValue(.word(at, 1)))

        case SpvOp.Branch:

            // A branch to the block that follows only needs the moves of its edge.
            let target = .word(at, 1)
            let next   = at + len
            if (.words[next] & 0xFFFF) == cast(u32, SpvOp.Label) and
               .word(next, 1) == target and
               .edge(target) == 0
            {
                break
            }

            .emitBranch(target)

        case SpvOp.BranchConditional:
            .op(.BrCond)
            .emit(.slotOf(.word(at, 1)))
            .patches.add({cast(u32, .mod.code.count), .word(at, 2)})
            .emit(0)
            .emit(.edge(.word(at, 2)))
            .patches.add({cast(u32, .mod.code.count), .word(at, 3)})
            .emit(0)
            .emit(.edge(.word(at, 3)))

        case SpvOp.Switch:
            let cases = (len - 3) / 2
            .op(.Switch)
            .emit(.slotOf(.word(at, 1)))
            .emit(cases)
            .patches.add({cast(u32, .mod.code.count), .word(at, 2)})
            .emit(0)
            .emit(.edge(.word(at, 2)))
            for i in cases
            {
                let target = .word(at, 4 + i * 2)
                .emit(.registerWord(.ids[.word(at, 1)].type, .word(at, 3 + i * 2)))
                .patches.add({cast(u32, .mod.code.count), target})
                .emit(0)
                .emit(.edge(target))
            }

        case SpvOp.Kill, SpvOp.TerminateInvocation:
            .usesDiscard = true
            if .mergeStack.count > 0
            {
                .op(.Demote)
                .emitBranch(.mergeStack.back())
            }
            else
            {
                .op(.Terminate)
            }

        case SpvOp.DemoteToHelperInvocation:
            .usesDiscard = true
            .emitDemote()

        case SpvOp.IsHelperInvocationEXT:
            .op(.IsHelper)
            .emit(.slotOf(.word(at, 2)))

        case SpvOp.Unreachable:
            .op(.Terminate)

        case SpvOp.EmitMeshTasksEXT, SpvOp.SetMeshOutputsEXT:
            .emitMeshInstruction(at, len, opcode)

        default:
            if isRayOp(cast(u32, opcode))
            {
                .emitRay(at, len, opcode)
                break
            }

            try .unsupportedOp(cast(u32, opcode))
        }
    }
}

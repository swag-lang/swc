#global namespace SoftGpu.Spirv

using Swag, Core

// Instructions of a function body.

// Returns whether an opcode in a function body defines a value, so that its result type and id
// are the first two operands.
func producesValue(opcode: SpvOp)->bool
{
    switch opcode
    {
    case SpvOp.Undef, SpvOp.ExtInst, SpvOp.FunctionCall, SpvOp.ImageTexelPointer,
         SpvOp.Load, SpvOp.AccessChain to SpvOp.InBoundsPtrAccessChain,
         SpvOp.VectorExtractDynamic to SpvOp.Transpose, SpvOp.SampledImage to SpvOp.ImageRead,
         SpvOp.Image to SpvOp.ImageQuerySamples, SpvOp.ConvertFToU to SpvOp.Bitcast,
         SpvOp.SNegate to SpvOp.SMulExtended, SpvOp.Any to SpvOp.FUnordGreaterThanEqual,
         SpvOp.ShiftRightLogical to SpvOp.BitCount, SpvOp.DPdx to SpvOp.FwidthCoarse,
         SpvOp.AtomicLoad, SpvOp.AtomicExchange to SpvOp.AtomicXor, SpvOp.Phi,
         SpvOp.ImageSparseSampleImplicitLod to SpvOp.ImageSparseTexelsResident,
         SpvOp.ImageSparseRead, SpvOp.GroupNonUniformElect to SpvOp.GroupNonUniformQuadSwap,
         SpvOp.GroupNonUniformRotateKHR, SpvOp.CopyLogical to SpvOp.PtrDiff,
         SpvOp.SDot to SpvOp.SUDot, SpvOp.IsHelperInvocationEXT,
         SpvOp.ConvertUToAccelerationStructureKHR,
         SpvOp.RayQueryProceedKHR, SpvOp.RayQueryGetIntersectionTypeKHR,
         SpvOp.RayQueryGetRayTMinKHR to SpvOp.RayQueryGetIntersectionWorldToObjectKHR:
        return true

    default: return false
    }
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

// Returns the atomic operation that an opcode maps to, or `Ins.Nop`.
func atomicIns(opcode: SpvOp)->Ins
{
    switch opcode
    {
    case SpvOp.AtomicLoad:            return .AtomicLoad
    case SpvOp.AtomicStore:           return .AtomicStore
    case SpvOp.AtomicExchange:        return .AtomicExch
    case SpvOp.AtomicCompareExchange: return .AtomicCas
    case SpvOp.AtomicIIncrement:      return .AtomicInc
    case SpvOp.AtomicIDecrement:      return .AtomicDec
    case SpvOp.AtomicIAdd:            return .AtomicAdd
    case SpvOp.AtomicISub:            return .AtomicSub
    case SpvOp.AtomicSMin:            return .AtomicSMin
    case SpvOp.AtomicUMin:            return .AtomicUMin
    case SpvOp.AtomicSMax:            return .AtomicSMax
    case SpvOp.AtomicUMax:            return .AtomicUMax
    case SpvOp.AtomicAnd:             return .AtomicAnd
    case SpvOp.AtomicOr:              return .AtomicOr
    case SpvOp.AtomicXor:             return .AtomicXor
    default: return .Nop
    }
}

impl Decoder
{
    // Returns the word offset that the literal indices of an instruction, from `first` to `last`, reach in
    // a composite of type `type`.
    mtd compositeOffset(type: u32, at, first, last: u32)->u32
    {
        var cur    = type
        var offset = 0_u32
        for i in first until last
        {
            let info = .typeOf(cur)
            if info.kind == .Struct
            {
                let member = ref .mod.members[info.first + .word(at, i)]
                offset += member.wordOffset
                cur    = member.type
            }
            else
            {
                offset += .word(at, i) * .typeOf(info.elem).words
                cur    = info.elem
            }
        }

        return offset
    }

    // Emits the code of one function.
    mtd emitFunction(at, index: u32) fail
    {
        .curFunction = index
        let analysisInput = FunctionAnalysisInput{words: .words, ids: .ids.toSlice(), types: .mod.types.toSlice(),
                                                  heads: .decoHead.toSlice(), decos: .decos.toSlice()}
        .analysis.analyze(analysisInput, at, index)
        .curOrd = 0
        .mod.functions[index].entryPc = cast(u32, .mod.code.count)
        .mergeStack.clear()
        .patches.clear()
        .beginLoops(at)

        var pos = at + (.words[at] >> 16)
        for
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = cast(SpvOp, first & 0xFFFF)
            if opcode == SpvOp.FunctionEnd
            {
                break
            }

            .curAt   = pos
            .curSite = NoValue
            let start = cast(u32, .mod.code.count)
            if .physical
            {
                try .emitAddressed(pos, len, opcode)
            }
            else
            {
                try .emitInstruction(pos, len, opcode)
            }

            if producesValue(opcode) and .mod.code.count > start
            {
                let first   = cast(Ins, .mod.code[start])
                let defined = ref .ids[.word(pos, 2)]
                if writesDestinationFirst(first)
                {
                    defined.defPos    = start
                    defined.defAt     = pos
                    defined.defCopies = false
                }
                else if first == Ins.Copy1 or first == Ins.Copy
                {
                    defined.defPos    = start
                    defined.defEnd    = cast(u32, .mod.code.count)
                    defined.defAt     = pos
                    defined.defCopies = true
                }
            }

            if opcode != SpvOp.Label
            {
                .curOrd += 1
            }

            pos += len
        }

        for patch in .patches
        {
            .mod.code[patch.at] = .ids[patch.label].index
        }

        try .endLoops()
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
            .emitIns(binary, [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operandWords(at, 3)])
            return
        }

        let unary = unaryIns(opcode)
        if unary != Ins.Nop
        {
            let reduces = unary == Ins.AnyOf or unary == Ins.AllOf
            .emitIns(unary, [.operand(at, 2), .operand(at, 3), .operandWords(at, reduces ? 3 : 2)])
            return
        }

        let atomic = atomicIns(opcode)
        if atomic != Ins.Nop
        {
            .emitAtomic(at, len, atomic)
            return
        }

        switch opcode
        {
        case SpvOp.Nop, SpvOp.Name, SpvOp.MemberName, SpvOp.Source,
             SpvOp.LifetimeStart, SpvOp.LifetimeStop, SpvOp.MemoryBarrier,
             SpvOp.Function, SpvOp.FunctionParameter, SpvOp.Phi:
            break

        case SpvOp.Line:
            .curFile = .ids[.word(at, 1)].index
            .curLine = .word(at, 2)

        case SpvOp.NoLine:
            .curLine = 0

        case SpvOp.Undef:
            .markUnset(.operand(at, 2), .operandWords(at, 2))

        // Memory, see memory.swg.
        case SpvOp.Variable:
            .emitInitialValue(at, len)

        case SpvOp.Load:
            try .emitLoad(at)

        case SpvOp.Store:
            try .emitStore(.word(at, 1), .word(at, 2))

        case SpvOp.CopyMemory:
            try .emitCopyMemory(at)

        case SpvOp.AccessChain, SpvOp.InBoundsAccessChain, SpvOp.PtrAccessChain:
            try .emitChain(at, len)

        case SpvOp.PtrEqual, SpvOp.PtrNotEqual, SpvOp.PtrDiff:
            try .emitPointerCompare(at, opcode)

        case SpvOp.ArrayLength:
            let ptr    = ref .ids[.word(at, 3)]
            let block  = .typeOf(.typeOf(ptr.type).elem)
            let member = ref .mod.members[block.first + .word(at, 4)]
            .emitIns(.ArrayLen, [.operand(at, 2), ptr.slot, member.offset, .typeOf(member.type).arrayStride])

        // Composites.
        case SpvOp.CopyObject:
            .emitCopyObject(at)

        case SpvOp.CompositeConstruct:
            .emitConstruct(at, len)

        case SpvOp.CompositeExtract:
            let source = .word(at, 3)
            let offset = .compositeOffset(.ids[source].type, at, 4, len)
            if not .forwardValue(.word(at, 2), source, offset)
            {
                .emitCopy(.operand(at, 2), .slotOf(source) + offset, .operandWords(at, 2))
            }

        case SpvOp.CompositeInsert:
            let offset = .compositeOffset(.ids[.word(at, 4)].type, at, 5, len)
            .emitCopy(.operand(at, 2), .operand(at, 4), .operandWords(at, 2))
            .emitCopy(.operand(at, 2) + offset, .operand(at, 3), .operandWords(at, 3))

        case SpvOp.VectorShuffle:
            .emitShuffle(at, len)

        case SpvOp.VectorExtractDynamic:
            .emitIns(.ExtractDyn, [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operandWords(at, 3)])

        case SpvOp.VectorInsertDynamic:
            .emitIns(.InsertDyn,
                     [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operand(at, 5), .operandWords(at, 3)])

        case SpvOp.Select:
            .emitSelect(at)

        // Arithmetic.
        case SpvOp.BitFieldInsert:
            .emitIns(.BitInsert, [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operand(at, 5), .operand(at, 6),
                                  .operandWords(at, 2)])

        case SpvOp.BitFieldSExtract, SpvOp.BitFieldUExtract:
            .emitIns(opcode == SpvOp.BitFieldSExtract ? Ins.BitExtractS : Ins.BitExtractU,
                     [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operand(at, 5), .operandWords(at, 2)])

        case SpvOp.VectorTimesScalar, SpvOp.MatrixTimesScalar:
            .emitIns(.VecScalar, [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operandWords(at, 2)])

        case SpvOp.VectorTimesMatrix:
            let matrix = .typeOf(.ids[.word(at, 4)].type)
            .emitIns(.VecMat,
                     [.operand(at, 2), .operand(at, 3), .operand(at, 4), matrix.count, .typeOf(matrix.elem).count])

        case SpvOp.MatrixTimesVector:
            let matrix = .typeOf(.ids[.word(at, 3)].type)
            .emitIns(.MatVec,
                     [.operand(at, 2), .operand(at, 3), .operand(at, 4), matrix.count, .typeOf(matrix.elem).count])

        case SpvOp.MatrixTimesMatrix:
            let left  = .typeOf(.ids[.word(at, 3)].type)
            let right = .typeOf(.ids[.word(at, 4)].type)
            .emitIns(.MatMat, [.operand(at, 2), .operand(at, 3), .operand(at, 4), left.count, .typeOf(left.elem).count,
                               right.count])

        case SpvOp.OuterProduct:
            .emitIns(.Outer,
                     [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operandWords(at, 3), .operandWords(at, 4)])

        case SpvOp.Transpose:
            let matrix = .typeOf(.ids[.word(at, 3)].type)
            .emitIns(.Transpose, [.operand(at, 2), .operand(at, 3), matrix.count, .typeOf(matrix.elem).count])

        case SpvOp.Dot:
            .emitIns(.Dot, [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operandWords(at, 3)])

        case SpvOp.DPdx, SpvOp.DPdxFine:
            .emitDerivative(at, .FineX)

        case SpvOp.DPdy, SpvOp.DPdyFine:
            .emitDerivative(at, .FineY)

        case SpvOp.Fwidth, SpvOp.FwidthFine:
            .emitDerivative(at, .FineWidth)

        case SpvOp.DPdxCoarse:
            .emitDerivative(at, .CoarseX)

        case SpvOp.DPdyCoarse:
            .emitDerivative(at, .CoarseY)

        case SpvOp.FwidthCoarse:
            .emitDerivative(at, .CoarseWidth)

        case SpvOp.ExtInst:
            try .emitExtInst(at, len)

        // Images, see imagedecode.swg.
        case SpvOp.Image:
            .emitCopy(.operand(at, 2), .operand(at, 3), 2)

        case SpvOp.SampledImage:
            .emitCopy(.operand(at, 2), .operand(at, 3), 2)
            .emitCopy(.operand(at, 2) + 2, .operand(at, 4), 2)

        case SpvOp.ImageSampleImplicitLod to SpvOp.ImageWrite,
             SpvOp.ImageQuerySizeLod to SpvOp.ImageQuerySamples:
            .laneLayout.addShared(try .emitImage(at, len, opcode))

        case SpvOp.ImageTexelPointer:
            try .emitTexelPointer(at)

        case SpvOp.ImageSparseSampleImplicitLod, SpvOp.ImageSparseSampleExplicitLod,
             SpvOp.ImageSparseSampleDrefImplicitLod, SpvOp.ImageSparseSampleDrefExplicitLod,
             SpvOp.ImageSparseFetch, SpvOp.ImageSparseGather,
             SpvOp.ImageSparseDrefGather, SpvOp.ImageSparseRead:
            .laneLayout.addShared(try .emitSparse(at, len, opcode))

        case SpvOp.ImageSparseTexelsResident:
            .emitTexelsResident(at)

        // Control flow, see controlflow.swg.
        case SpvOp.Label:
            .enterBlock(at)

        case SpvOp.SelectionMerge, SpvOp.LoopMerge:
            .mergeStack.add(.word(at, 1))

        case SpvOp.Branch:

            // A branch to the block that follows only needs the moves of its edge.
            let target = .word(at, 1)
            let next   = at + len
            if (.words[next] & 0xFFFF) != cast(u32, SpvOp.Label) or
               .word(next, 1) != target or
               .edge(target) != 0
            {
                .op(.Br)
                .emitTarget(target)
            }

        case SpvOp.BranchConditional:
            .emitIns(.BrCond, [.operand(at, 1)])
            .emitTarget(.word(at, 2))
            .emitTarget(.word(at, 3))
            .emitMerge()

        case SpvOp.Switch:
            .emitSwitch(at, len)

        case SpvOp.FunctionCall:
            .emitCall(at, len)

        case SpvOp.Return:
            .op(.Ret)

        case SpvOp.ReturnValue:
            .emitIns(.RetVal, [.operand(at, 1), .operandWords(at, 1)])

        case SpvOp.Kill, SpvOp.TerminateInvocation:
            .emitKill()

        case SpvOp.Unreachable:
            .op(.Terminate)

        case SpvOp.ControlBarrier:
            .op(.Barrier)

        case SpvOp.DemoteToHelperInvocation:
            .emitDemote()

        case SpvOp.IsHelperInvocationEXT:
            .emitIns(.IsHelper, [.operand(at, 2)])

        case SpvOp.EmitMeshTasksEXT, SpvOp.SetMeshOutputsEXT:
            .emitMeshInstruction(at, len, opcode)

        default:
            if not isRayOp(opcode)
            {
                try .unsupportedOp(opcode)
            }

            .emitRay(at, len, opcode)
        }
    }

    // Emits `OpCopyObject`. A copy of a pointer keeps what is known of it.
    mtd emitCopyObject(at: u32)
        where ends any Module.code
        where ends any Module.sites
    {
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
    }

    // Emits `OpCompositeConstruct`.
    mtd emitConstruct(at, len: u32)
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.unset
    {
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
    }

    // Emits `OpVectorShuffle`.
    mtd emitShuffle(at, len: u32)
        where ends any Module.code
        where ends any Module.sites
    {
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
    }

    // Emits a selection. A value of 64 bits moves both words of each component together.
    mtd emitSelect(at: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        let cond   = .operand(at, 3)
        let scalar = .operandWords(at, 3) == 1
        let count  = .operandWords(at, 2)
        if scalarWords(.valueKind(.word(at, 2))) != 2
        {
            .emitIns(.Select,
                     [.operand(at, 2), cond, .operand(at, 4), .operand(at, 5), count, scalar and count > 1 ? 0 : 1])
            return
        }

        for i in count / 2
        {
            .emitIns(.Select, [.operand(at, 2) + i * 2, cond + (scalar ? 0 : i), .operand(at, 4) + i * 2,
                               .operand(at, 5) + i * 2, 2, 0])
        }
    }

    // Emits a derivative.
    mtd emitDerivative(at: u32, kind: Derivative)
        where ends .laneLayout.shared
        where ends any Module.code
        where ends any Module.sites
    {
        .laneLayout.addShared({.operand(at, 3), .operandWords(at, 3)})
        .emitIns(.Deriv, [.operand(at, 2), .operand(at, 3), .operandWords(at, 3), cast(u32, kind)])
    }

    // Emits an instruction of GLSL.std.450.
    mtd emitExtInst(at, len: u32) fail
        where ends any Module.code
        where ends any Module.sites
    {
        if .word(at, 3) != .glslSet
        {
            fail reject("unsupported extended instruction set")
        }

        let glslOp = .word(at, 4)
        if glslOp >= cast(u32, GlslOp.InterpolateAtCentroid) and glslOp <= cast(u32, GlslOp.InterpolateAtOffset)
        {
            try .checkInterpolant(.word(at, 5), .word(at, 2))
        }

        .emitIns(.ExtInst, [.operand(at, 2), glslOp, .operandWords(at, 2), len - 5])
        for i in len - 5
        {
            let arg = .word(at, 5 + i)
            .emit(.slotOf(arg))
            .emit(.wordsOfValue(arg))
        }
    }
}

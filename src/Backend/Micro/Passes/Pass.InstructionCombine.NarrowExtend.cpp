#include "pch.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

// Zero/sign extend whose upper bits are never read. Collapses to a plain
// LoadRegReg at srcBits, or an erase when dst == src.
//
// The bits a value's readers take are its demanded bits, walked through
// plain copies as LLVM's DemandedBits walks through moves and casts: a
// parameter sign-extended on entry, copied into a local and only compared at
// 32 bits never needs its upper half.

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        using MicroOptimizationLimits::InstructionCombineNarrowExtend::K_MAX_DEMAND_CHAIN_DEPTH;
        using MicroOptimizationLimits::InstructionCombineNarrowExtend::K_MAX_DEMAND_VISITS;
        using MicroOptimizationLimits::InstructionCombineNarrowExtend::K_MAX_DEMAND_PHIS;
        // A chain of selects, one per `if`, passes its value through each.
        using MicroOptimizationLimits::InstructionCombineNarrowExtend::K_MAX_SELECT_DEPTH;

        // The width of a byte or word operation that updates `reg` in place, or
        // 0: such an operation reads its own bits and carries the rest of the
        // register into its result.
        uint32_t partialUpdateBits(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg reg)
        {
            if (!ops || ops[0].reg != reg)
                return 0;

            MicroOpBits bits = MicroOpBits::Zero;
            switch (inst.op)
            {
                case MicroInstrOpcode::OpBinaryRegReg:
                case MicroInstrOpcode::OpBinaryRegMem:
                    bits = ops[2].opBits;
                    break;
                // [dst, base, index, opBits, addrBits, scale, disp, op]
                case MicroInstrOpcode::OpBinaryRegAmcMem:
                    bits = ops[3].opBits;
                    break;
                case MicroInstrOpcode::OpBinaryRegImm:
                case MicroInstrOpcode::OpUnaryReg:
                    bits = ops[1].opBits;
                    break;
                default:
                    return 0;
            }

            return bits == MicroOpBits::B8 || bits == MicroOpBits::B16 ? getNumBits(bits) : 0;
        }

        // The widest bit any reader takes from the value `reg` holds; 64 when a
        // reader is not understood. A copy into another virtual register reads
        // what that register's own readers read, capped at the copy's width. A
        // byte or word update reads its own bits plus whatever its result's
        // readers take from the bits it carries through. A phi reads what the
        // merged value's readers read: one nothing reads, as the SSA places at
        // a join the value does not live through, reads nothing, and one met
        // again on a loop adds nothing new.
        //
        // A byte sum the lowering spells `t = s ; t += x` per term passes one
        // copy and one byte update per term, so copies and updates follow the
        // chain as far as selects do; the visit budget bounds the walk when the
        // values fan out instead.
        uint32_t demandedBitsWithin(const Context& ctx, const MicroSsaState::ValueInfo& valueInfo, MicroReg reg, uint32_t depth, SmallVector<uint32_t>& visitedPhis, uint32_t& visits)
        {
            if (++visits > K_MAX_DEMAND_VISITS)
                return 64;
            const MicroSsaState&       ssa      = *ctx.ssa;
            const MicroStorage&        storage  = *ctx.storage;
            const MicroOperandStorage& operands = *ctx.operands;
            uint32_t                   widest   = 0;
            for (const auto& useSite : valueInfo.uses)
            {
                if (useSite.isPhi())
                {
                    const MicroSsaState::PhiInfo* phi = ssa.phiInfo(useSite.phiIndex);
                    if (!phi || phi->reg != reg)
                        return 64;
                    if (std::ranges::find(visitedPhis, useSite.phiIndex) != visitedPhis.end())
                        continue;
                    if (visitedPhis.size() >= K_MAX_DEMAND_PHIS)
                        return 64;
                    visitedPhis.push_back(useSite.phiIndex);
                    const auto* phiValue = ssa.valueInfo(phi->resultValueId);
                    if (!phiValue)
                        return 64;
                    // A phi only merges the value: it is no nesting of its own, and
                    // the visited list already ends every cycle through the loops.
                    widest = std::max(widest, demandedBitsWithin(ctx, *phiValue, reg, depth, visitedPhis, visits));
                    if (widest >= 64)
                        return 64;
                    continue;
                }
                if (useSite.isPhi())
                    return 64;
                const MicroInstr* useInst = storage.ptr(useSite.instRef);
                if (!useInst)
                    return 64;
                const MicroInstrOperand* useOps  = useInst->ops(operands);
                const MicroOpBits        useBits = useReadBits(*useInst, useOps, reg);
                if (useBits == MicroOpBits::Zero)
                    return 64;

                uint32_t       bits        = getNumBits(useBits);
                const uint32_t partialBits = partialUpdateBits(*useInst, useOps, reg);
                if (partialBits && depth >= K_MAX_DEMAND_CHAIN_DEPTH)
                    return 64;
                if (partialBits)
                {
                    uint32_t resultValueId = 0;
                    if (!ssa.defValue(reg, useSite.instRef, resultValueId))
                        return 64;
                    const auto* resultInfo = ssa.valueInfo(resultValueId);
                    if (!resultInfo)
                        return 64;
                    bits = std::max(partialBits, demandedBitsWithin(ctx, *resultInfo, reg, depth + 1, visitedPhis, visits));
                }
                // A queued 32-bit select reads only that width from either arm.
                // Its rewrite is already claimed and will be applied in this run.
                if (useInst->op == MicroInstrOpcode::LoadCondRegReg && ctx.narrowedSelects.contains(useSite.instRef.get()))
                    bits = std::min(bits, 32u);
                // A select carries the value it keeps through, at its width.
                else if (useInst->op == MicroInstrOpcode::LoadCondRegReg && useOps[0].reg == reg && useOps[1].reg != reg && depth < K_MAX_SELECT_DEPTH)
                {
                    uint32_t resultValueId = 0;
                    if (!ssa.defValue(reg, useSite.instRef, resultValueId))
                        return 64;
                    const auto* resultInfo = ssa.valueInfo(resultValueId);
                    if (!resultInfo)
                        return 64;
                    bits = std::min(getNumBits(useOps[3].opBits), demandedBitsWithin(ctx, *resultInfo, reg, depth + 1, visitedPhis, visits));
                }
                if (useInst->op == MicroInstrOpcode::LoadRegReg && useOps[1].reg == reg && useOps[0].reg != reg &&
                    useOps[0].reg.isVirtual() && depth < K_MAX_DEMAND_CHAIN_DEPTH)
                {
                    uint32_t copyValueId = 0;
                    if (!ssa.defValue(useOps[0].reg, useSite.instRef, copyValueId))
                        return 64;
                    const auto* copyInfo = ssa.valueInfo(copyValueId);
                    if (!copyInfo)
                        return 64;
                    bits = std::min(bits, demandedBitsWithin(ctx, *copyInfo, useOps[0].reg, depth + 1, visitedPhis, visits));
                }

                widest = std::max(widest, bits);
                if (widest >= 64)
                    return 64;
            }
            return widest;
        }

        uint32_t demandedBits(const Context& ctx, const MicroSsaState::ValueInfo& valueInfo, MicroReg reg, uint32_t depth, SmallVector<uint32_t>& visitedPhis)
        {
            uint32_t visits = 0;
            return demandedBitsWithin(ctx, valueInfo, reg, depth, visitedPhis, visits);
        }

        // Whether `reg`, read at 32 bits where `atRef` reads it, is a boolean:
        // a setcc byte zero-extended to at least 32 bits, possibly copied.
        bool isExtendedBooleanByte(const Context& ctx, MicroReg reg, MicroInstrRef atRef)
        {
            for (uint32_t depth = 0; depth < K_MAX_COPY_CHAIN; ++depth)
            {
                const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
                if (!def.valid() || def.isPhi || !def.inst)
                    return false;

                const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
                if (def.inst->op == MicroInstrOpcode::LoadRegReg && ops[1].reg.isVirtualInt() && getNumBits(ops[2].opBits) >= 32)
                {
                    reg   = ops[1].reg;
                    atRef = def.instRef;
                    continue;
                }

                if (def.inst->op != MicroInstrOpcode::LoadZeroExtRegReg || ops[3].opBits != MicroOpBits::B8 || getNumBits(ops[2].opBits) < 32 ||
                    !ops[1].reg.isVirtualInt())
                    return false;
                const MicroSsaState::ReachingDef set = ctx.ssa->reachingDef(ops[1].reg, def.instRef);
                return set.valid() && !set.isPhi && set.inst && set.inst->op == MicroInstrOpcode::SetCondReg;
            }

            return false;
        }
    }

    // `a <=> b` lowers to zext(a > b) - zext(a < b) at 32 bits, sign-extended
    // into the result or copied out as it is. The difference of two booleans
    // fits a byte, so the subtraction and the extension take the bytes, as
    // LLVM narrows it, and the two zero-extensions die. A dword copy of the
    // difference becomes the sign extension itself.
    bool tryNarrowBooleanDifference(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
        const bool               copy = inst.op == MicroInstrOpcode::LoadRegReg;
        if (!ops || !ops[1].reg.isVirtualInt() || ops[0].reg == ops[1].reg)
            return false;
        if (copy ? ops[2].opBits != MicroOpBits::B32 : (ops[3].opBits != MicroOpBits::B32 || getNumBits(ops[2].opBits) < 32))
            return false;

        const MicroSsaState::ReachingDef sub = ctx.ssa->reachingDef(ops[1].reg, ref);
        if (!sub.valid() || sub.isPhi || !sub.inst || sub.inst->op != MicroInstrOpcode::OpBinaryRegReg || ctx.isClaimed(sub.instRef))
            return false;

        const MicroInstrOperand* subOps = sub.inst->ops(*ctx.operands);
        if (subOps[3].microOp != MicroOp::Subtract || subOps[2].opBits != MicroOpBits::B32 || !subOps[1].reg.isVirtualInt() || subOps[0].reg == subOps[1].reg)
            return false;
        if (singleDirectInstructionUse(*ctx.ssa, sub.valueId) != ref)
            return false;
        if (!isExtendedBooleanByte(ctx, subOps[0].reg, sub.instRef) || !isExtendedBooleanByte(ctx, subOps[1].reg, sub.instRef))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(sub.instRef))
            return false;
        if (!ctx.claimAll({ref, sub.instRef}))
            return false;

        MicroInstrOperand narrowOps[4];
        for (size_t idx = 0; idx < 4; ++idx)
            narrowOps[idx] = subOps[idx];
        narrowOps[2].opBits = MicroOpBits::B8;
        ctx.emitRewrite(sub.instRef, MicroInstrOpcode::OpBinaryRegReg, narrowOps);

        MicroInstrOperand extendOps[4] = {};
        extendOps[0]                   = ops[0];
        extendOps[1]                   = ops[1];
        extendOps[2].opBits            = copy ? MicroOpBits::B32 : ops[2].opBits;
        extendOps[3].opBits            = MicroOpBits::B8;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadSignedExtRegReg, extendOps, copy);
        return true;
    }

    namespace
    {
        // `setbe T` after `cmp I, K` after `I = X - LO` (a 32-bit lea): T says
        // whether X lies in [LO, LO + K].
        struct RangeByte
        {
            MicroInstrRef setRef;
            MicroInstrRef cmpRef;
            MicroInstrRef leaRef;
            MicroReg      value;
            uint32_t      valueId = 0;
            uint64_t      low     = 0;
            uint64_t      span    = 0;
        };

        bool matchRangeByte(RangeByte& out, const Context& ctx, const MicroSsaState::ReachingDef& set)
        {
            if (!set.valid() || set.isPhi || !set.inst || set.inst->op != MicroInstrOpcode::SetCondReg ||
                set.inst->ops(*ctx.operands)[1].cpuCond != MicroCond::BelowOrEqual)
                return false;

            const MicroInstrRef cmpRef = ctx.storage->findPreviousInstructionRef(set.instRef);
            const MicroInstr*   cmp    = cmpRef.isValid() ? ctx.storage->ptr(cmpRef) : nullptr;
            if (!cmp || cmp->op != MicroInstrOpcode::CmpRegImm)
                return false;
            const MicroInstrOperand* cmpOps = cmp->ops(*ctx.operands);
            if (cmpOps[1].opBits != MicroOpBits::B32 || cmpOps[2].hasWideImmediateValue() || !cmpOps[0].reg.isVirtualInt())
                return false;

            const MicroInstrRef leaRef = ctx.storage->findPreviousInstructionRef(cmpRef);
            const MicroInstr*   lea    = leaRef.isValid() ? ctx.storage->ptr(leaRef) : nullptr;
            if (!lea || lea->op != MicroInstrOpcode::LoadAddrRegMem)
                return false;
            const MicroInstrOperand* leaOps = lea->ops(*ctx.operands);
            if (leaOps[0].reg != cmpOps[0].reg || leaOps[2].opBits != MicroOpBits::B32 || !leaOps[1].reg.isVirtualInt() || leaOps[1].reg == leaOps[0].reg)
                return false;

            const MicroSsaState::ReachingDef source     = ctx.ssa->reachingDef(leaOps[1].reg, leaRef);
            uint32_t                         leaValueId = 0;
            if (!source.valid() || !ctx.ssa->defValue(leaOps[0].reg, leaRef, leaValueId) || singleDirectInstructionUse(*ctx.ssa, leaValueId) != cmpRef)
                return false;

            out.setRef  = set.instRef;
            out.cmpRef  = cmpRef;
            out.leaRef  = leaRef;
            out.value   = leaOps[1].reg;
            out.valueId = source.valueId;
            out.low     = (0 - leaOps[3].valueU64) & 0xFFFFFFFFu;
            out.span    = cmpOps[2].valueU64 & 0xFFFFFFFFu;
            return true;
        }

        // The bit a range keeps constant from its low end to its high end, with
        // every bit above it: the range is one block of values under that bit.
        bool rangeKeepsBitsFrom(const RangeByte& range, uint32_t bit)
        {
            const uint64_t high = range.low + range.span;
            return high <= 0xFFFFFFFFu && (range.low >> bit) == (high >> bit);
        }
    }

    // Two ranges of the same span that differ in one bit, as 'a'..'z' and
    // 'A'..'Z', are one range once that bit is cleared, as LLVM folds them:
    //
    //     I1 = X - 0x61; cmp I1, 25; setbe T1      I1 = X; I1 &= ~0x20; I1 -= 0x41
    //     D = T1                             ->    cmp I1, 25; setbe T1
    //     I2 = X - 0x41; cmp I2, 25; setbe T2      D = T1
    //     D |= T2
    //
    // The second test is left to the dead-code pass.
    bool tryFoldCaseRangePair(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].microOp != MicroOp::Or || ops[2].opBits != MicroOpBits::B8 || !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() ||
            ops[0].reg == ops[1].reg)
            return false;

        // D holds the first byte, copied or OR-ed in, and only this OR reads it.
        const MicroSsaState::ReachingDef merged = ctx.ssa->reachingDef(ops[0].reg, ref);
        if (!merged.valid() || merged.isPhi || !merged.inst || singleDirectInstructionUse(*ctx.ssa, merged.valueId) != ref)
            return false;
        const MicroInstrOperand* mergedOps = merged.inst->ops(*ctx.operands);
        MicroReg                 firstByte;
        if (merged.inst->op == MicroInstrOpcode::LoadRegReg && mergedOps[2].opBits == MicroOpBits::B8)
            firstByte = mergedOps[1].reg;
        else if (merged.inst->op == MicroInstrOpcode::OpBinaryRegReg && mergedOps[3].microOp == MicroOp::Or && mergedOps[2].opBits == MicroOpBits::B8)
            firstByte = mergedOps[1].reg;
        else
            return false;
        if (!firstByte.isVirtualInt())
            return false;

        const MicroSsaState::ReachingDef firstSet  = ctx.ssa->reachingDef(firstByte, merged.instRef);
        const MicroSsaState::ReachingDef secondSet = ctx.ssa->reachingDef(ops[1].reg, ref);
        RangeByte                        first;
        RangeByte                        second;
        if (!matchRangeByte(first, ctx, firstSet) || !matchRangeByte(second, ctx, secondSet))
            return false;
        if (singleDirectInstructionUse(*ctx.ssa, firstSet.valueId) != merged.instRef || singleDirectInstructionUse(*ctx.ssa, secondSet.valueId) != ref)
            return false;
        if (first.value != second.value || first.valueId != second.valueId || first.span != second.span)
            return false;

        const uint64_t diff = first.low ^ second.low;
        if (!diff || (diff & (diff - 1)) != 0)
            return false;
        const uint32_t bit = static_cast<uint32_t>(std::countr_zero(diff));
        if (!rangeKeepsBitsFrom(first, bit) || !rangeKeepsBitsFrom(second, bit))
            return false;

        if (ctx.isClaimed(first.leaRef) || ctx.isClaimed(first.cmpRef) || ctx.isClaimed(merged.instRef))
            return false;
        if (!ctx.claimAll({ref, first.leaRef, first.cmpRef, first.setRef, merged.instRef}))
            return false;

        const uint64_t    low   = std::min(first.low, second.low);
        const MicroReg    index = ctx.storage->ptr(first.leaRef)->ops(*ctx.operands)[0].reg;
        MicroInstrOperand copyOps[3];
        copyOps[0].reg    = index;
        copyOps[1].reg    = first.value;
        copyOps[2].opBits = MicroOpBits::B32;
        ctx.emitRewrite(first.leaRef, MicroInstrOpcode::LoadRegReg, copyOps);

        MicroInstrOperand maskOps[4];
        maskOps[0].reg     = index;
        maskOps[1].opBits  = MicroOpBits::B32;
        maskOps[2].microOp = MicroOp::And;
        maskOps[3].setImmediateValue(ApInt(~diff & 0xFFFFFFFFu, 32));
        ctx.emitInsertBefore(first.cmpRef, MicroInstrOpcode::OpBinaryRegImm, maskOps);
        if (low)
        {
            MicroInstrOperand subOps[4];
            subOps[0].reg     = index;
            subOps[1].opBits  = MicroOpBits::B32;
            subOps[2].microOp = MicroOp::Subtract;
            subOps[3].setImmediateValue(ApInt(low, 32));
            ctx.emitInsertBefore(first.cmpRef, MicroInstrOpcode::OpBinaryRegImm, subOps);
        }

        ctx.emitErase(ref);
        return true;
    }

    // `c >= 'A' and c <= 'Z'` on a byte compares the byte promoted to 32 bits:
    //
    //     I = zext(C)                        J = C             (byte)
    //     J = I - LO           (lea)   ->    J -= LO           (byte)
    //     cmp J, K                           cmp J, K          (byte)
    //
    // When the whole range fits a byte, the byte difference wraps exactly when
    // the wide one leaves the range, so unsigned and equality tests read the
    // same flags, as LLVM keeps the test at the byte's width. The widening
    // dies once nothing else reads it.
    bool tryNarrowByteRangeCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || ops[1].opBits != MicroOpBits::B32 || ops[2].hasWideImmediateValue())
            return false;
        const uint64_t span = ops[2].valueU64 & 0xFFFFFFFFu;

        // The only reader of the flags is the next instruction, an unsigned or
        // equality test.
        const MicroInstrRef readerRef = ctx.storage->findNextInstructionRef(ref);
        const MicroInstr*   reader    = readerRef.isValid() ? ctx.storage->ptr(readerRef) : nullptr;
        if (!reader)
            return false;
        MicroCond cond            = MicroCond::Unconditional;
        bool      mergedIntoChain = false;
        if (reader->op == MicroInstrOpcode::SetCondReg)
        {
            // A byte merged into a boolean chain stays a wide range test when
            // the widened byte feeds other tests: the chain and case-range
            // folds read that form. A lone range, such as a digit test whose
            // byte is copied out as the result, narrows.
            cond = reader->ops(*ctx.operands)[1].cpuCond;

            const MicroInstrRef mergeRef = ctx.storage->findNextInstructionRef(readerRef);
            const MicroInstr*   merge    = mergeRef.isValid() ? ctx.storage->ptr(mergeRef) : nullptr;
            if (merge)
            {
                const MicroInstrOperand* mergeOps = merge->ops(*ctx.operands);
                const MicroReg           flag     = reader->ops(*ctx.operands)[0].reg;
                if ((merge->op == MicroInstrOpcode::LoadRegReg && mergeOps[1].reg == flag && mergeOps[2].opBits == MicroOpBits::B8) ||
                    (merge->op == MicroInstrOpcode::OpBinaryRegReg && mergeOps[1].reg == flag && mergeOps[2].opBits == MicroOpBits::B8))
                    mergedIntoChain = true;
            }
        }
        else if (reader->op == MicroInstrOpcode::JumpCond)
            cond = reader->ops(*ctx.operands)[0].cpuCond;
        else
            return false;
        switch (cond)
        {
            case MicroCond::Equal:
            case MicroCond::NotEqual:
            case MicroCond::Below:
            case MicroCond::BelowOrEqual:
            case MicroCond::Above:
            case MicroCond::AboveOrEqual:
                break;
            default:
                return false;
        }
        if (!ctx.areCpuFlagsDeadAfter(readerRef))
            return false;

        // J = I - LO, read by this compare alone.
        const MicroSsaState::ReachingDef offset = ctx.ssa->reachingDef(ops[0].reg, ref);
        if (!offset.valid() || offset.isPhi || !offset.inst || offset.inst->op != MicroInstrOpcode::LoadAddrRegMem || ctx.isClaimed(offset.instRef) ||
            singleDirectInstructionUse(*ctx.ssa, offset.valueId) != ref)
            return false;
        const MicroInstrOperand* leaOps = offset.inst->ops(*ctx.operands);
        if (leaOps[0].reg != ops[0].reg || leaOps[2].opBits != MicroOpBits::B32 || !leaOps[1].reg.isVirtualInt())
            return false;
        const uint64_t low = (0 - leaOps[3].valueU64) & 0xFFFFFFFFu;
        if (low > 0xFF || span > 0xFF - low)
            return false;

        // I = zext(C) from a byte.
        const MicroSsaState::ReachingDef widened = ctx.ssa->reachingDef(leaOps[1].reg, offset.instRef);
        if (!widened.valid() || widened.isPhi || !widened.inst || widened.inst->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        if (mergedIntoChain && singleDirectInstructionUse(*ctx.ssa, widened.valueId) != offset.instRef)
            return false;
        const MicroInstrOperand* extOps = widened.inst->ops(*ctx.operands);
        if (extOps[0].reg != leaOps[1].reg || extOps[3].opBits != MicroOpBits::B8 || getNumBits(extOps[2].opBits) < 32 || !extOps[1].reg.isAnyInt() ||
            extOps[1].reg == extOps[0].reg)
            return false;

        // The byte still holds C where the offset reads it.
        const MicroReg                   byteReg  = extOps[1].reg;
        const MicroSsaState::ReachingDef atExtend = ctx.ssa->reachingDef(byteReg, widened.instRef);
        const MicroSsaState::ReachingDef atOffset = ctx.ssa->reachingDef(byteReg, offset.instRef);
        if (!byteReg.isVirtualInt() || !atExtend.valid() || !atOffset.valid() || atExtend.valueId != atOffset.valueId)
            return false;

        // The copy reads the byte past its widening: a fold of the same sweep
        // must not absorb the byte's definition into that widening.
        const MicroInstrRef byteDefRef = atExtend.isPhi ? widened.instRef : atExtend.instRef;
        if (!ctx.claimAll({ref, offset.instRef, widened.instRef, byteDefRef}))
            return false;

        MicroInstrOperand copyOps[3];
        copyOps[0].reg    = ops[0].reg;
        copyOps[1].reg    = byteReg;
        copyOps[2].opBits = MicroOpBits::B8;
        ctx.emitRewrite(offset.instRef, MicroInstrOpcode::LoadRegReg, copyOps);

        if (low)
        {
            MicroInstrOperand subOps[4];
            subOps[0].reg     = ops[0].reg;
            subOps[1].opBits  = MicroOpBits::B8;
            subOps[2].microOp = MicroOp::Subtract;
            subOps[3].setImmediateValue(ApInt(low, 8));
            ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegImm, subOps);
        }

        MicroInstrOperand cmpOps[3];
        cmpOps[0].reg    = ops[0].reg;
        cmpOps[1].opBits = MicroOpBits::B8;
        cmpOps[2].setImmediateValue(ApInt(span, 8));
        ctx.emitRewrite(ref, MicroInstrOpcode::CmpRegImm, cmpOps);
        return true;
    }

    namespace
    {
        using MicroOptimizationLimits::InstructionCombineNarrowExtend::K_MAX_FLAG_WALK;

        // The compare whose flags `ref` reads: the nearest earlier compare
        // across instructions that leave the flags alone.
        MicroInstrRef findFlagSource(const Context& ctx, MicroInstrRef ref)
        {
            auto walker = MicroStorage::Iterator{ctx.storage, ref};
            for (uint32_t step = 0; step < K_MAX_FLAG_WALK; ++step)
            {
                --walker;
                const MicroInstrRef at   = walker.current;
                const MicroInstr*   inst = at.isValid() ? &*walker : nullptr;
                if (!inst)
                    return MicroInstrRef::invalid();
                if (inst->op == MicroInstrOpcode::CmpRegReg || inst->op == MicroInstrOpcode::CmpRegImm)
                    return at;
                if (inst->op != MicroInstrOpcode::LoadRegImm && inst->op != MicroInstrOpcode::LoadRegReg)
                    return MicroInstrRef::invalid();
            }
            return MicroInstrRef::invalid();
        }

        // Whether two compares test the same values the same way.
        bool isSameCompareOfSameValues(const Context& ctx, MicroInstrRef leftRef, MicroInstrRef rightRef)
        {
            const MicroInstr* left  = ctx.storage->ptr(leftRef);
            const MicroInstr* right = ctx.storage->ptr(rightRef);
            if (!left || !right || left->op != right->op)
                return false;
            const MicroInstrOperand* leftOps  = left->ops(*ctx.operands);
            const MicroInstrOperand* rightOps = right->ops(*ctx.operands);
            if (leftOps[0].reg != rightOps[0].reg || leftOps[1].opBits != rightOps[1].opBits)
                return false;
            if (left->op == MicroInstrOpcode::CmpRegReg)
            {
                if (leftOps[1].reg != rightOps[1].reg || leftOps[2].opBits != rightOps[2].opBits)
                    return false;
            }
            else if (leftOps[2].hasWideImmediateValue() || rightOps[2].hasWideImmediateValue() || leftOps[2].valueU64 != rightOps[2].valueU64)
                return false;

            if (!leftOps[0].reg.isVirtualInt() || !ctx.ssa->sameValueAt(leftOps[0].reg, leftRef, rightRef))
                return false;
            return left->op != MicroInstrOpcode::CmpRegReg || (leftOps[1].reg.isVirtualInt() && ctx.ssa->sameValueAt(leftOps[1].reg, leftRef, rightRef));
        }

        // Whether `reg`, where `atRef` reads it, is `cond ? value : 0` at
        // `bits`: a select over a zero, or, for 1, a widened setcc. Returns the
        // compare the selection read.
        MicroInstrRef matchFlagSelect(const Context& ctx, MicroReg reg, MicroInstrRef atRef, MicroCond cond, uint64_t value, MicroOpBits bits)
        {
            MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* copyOps = def.inst->ops(*ctx.operands);
                if (getNumBits(copyOps[2].opBits) < getNumBits(bits) || !copyOps[1].reg.isVirtualInt())
                    return MicroInstrRef::invalid();
                def = ctx.ssa->reachingDef(copyOps[1].reg, def.instRef);
            }
            if (!def.valid() || def.isPhi || !def.inst)
                return MicroInstrRef::invalid();

            const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
            if (def.inst->op == MicroInstrOpcode::LoadCondRegReg)
            {
                uint64_t initial  = 0;
                uint64_t selected = 0;
                if (ops[2].cpuCond != cond || getNumBits(ops[3].opBits) < getNumBits(bits) || !resolveIntConstant(initial, ctx, ops[0].reg, def.instRef, bits) ||
                    !resolveIntConstant(selected, ctx, ops[1].reg, def.instRef, bits))
                    return MicroInstrRef::invalid();
                if ((initial & getBitsMask(bits)) != 0 || (selected & getBitsMask(bits)) != (value & getBitsMask(bits)))
                    return MicroInstrRef::invalid();
                return findFlagSource(ctx, def.instRef);
            }

            if (def.inst->op == MicroInstrOpcode::LoadZeroExtRegReg && value == 1 && ops[3].opBits == MicroOpBits::B8 &&
                getNumBits(ops[2].opBits) >= getNumBits(bits) && ops[1].reg.isVirtualInt())
            {
                const MicroSsaState::ReachingDef set = ctx.ssa->reachingDef(ops[1].reg, def.instRef);
                if (!set.valid() || set.isPhi || !set.inst || set.inst->op != MicroInstrOpcode::SetCondReg ||
                    set.inst->ops(*ctx.operands)[1].cpuCond != cond)
                    return MicroInstrRef::invalid();
                return findFlagSource(ctx, set.instRef);
            }

            return MicroInstrRef::invalid();
        }
    }

    // `if a < b return -1; if a > b return 1; return 0` selects twice from
    // the same compare:
    //
    //     D = 0; cmovg D, 1                  setg H
    //     cmp a, b                     ->    setl L
    //     cmovl D, -1                        H -= L         (bytes)
    //                                        D = sext(H)
    //
    // The two conditions exclude each other, so D is the three-way sign,
    // lowered as LLVM lowers `scmp`. Either order of the two selects, and the
    // unsigned conditions, take the same form.
    bool tryFoldThreeWaySelects(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa || !ctx.passContext)
            return false;

        const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
        const MicroReg           dst  = ops[0].reg;
        const MicroOpBits        bits = ops[3].opBits;
        if (!dst.isVirtualInt() || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
            return false;

        MicroCond greater = MicroCond::Unconditional;
        MicroCond less    = MicroCond::Unconditional;
        switch (ops[2].cpuCond)
        {
            case MicroCond::Less:
            case MicroCond::Greater:
                greater = MicroCond::Greater;
                less    = MicroCond::Less;
                break;
            case MicroCond::Below:
            case MicroCond::Above:
                greater = MicroCond::Above;
                less    = MicroCond::Below;
                break;
            default:
                return false;
        }

        // The outer select takes 1 on `greater` or -1 on `less`; the value it
        // replaces is the other one or zero.
        const bool     outerIsLess = ops[2].cpuCond == less;
        const uint64_t minusOne    = getBitsMask(bits);
        uint64_t       selected    = 0;
        if (!resolveIntConstant(selected, ctx, ops[1].reg, ref, bits) || selected != (outerIsLess ? minusOne : 1))
            return false;

        const MicroInstrRef outerCompare = findFlagSource(ctx, ref);
        if (!outerCompare.isValid())
            return false;
        const MicroInstrRef innerCompare = matchFlagSelect(ctx, dst, ref, outerIsLess ? greater : less, outerIsLess ? 1 : minusOne, bits);
        if (!innerCompare.isValid() || !isSameCompareOfSameValues(ctx, innerCompare, outerCompare))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(ref))
            return false;

        ctx.ensureVirtualIndices();
        if (ctx.nextVirtualIntRegIndex + 2 >= MicroReg::K_MAX_INDEX)
            return false;
        if (!ctx.claimAll({ref}))
            return false;

        const MicroReg high = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
        const MicroReg low  = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);

        MicroInstrOperand highOps[2];
        highOps[0].reg     = high;
        highOps[1].cpuCond = greater;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::SetCondReg, highOps);
        MicroInstrOperand lowOps[2];
        lowOps[0].reg     = low;
        lowOps[1].cpuCond = less;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::SetCondReg, lowOps);
        MicroInstrOperand subOps[4];
        subOps[0].reg     = high;
        subOps[1].reg     = low;
        subOps[2].opBits  = MicroOpBits::B8;
        subOps[3].microOp = MicroOp::Subtract;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, subOps);

        MicroInstrOperand signOps[4];
        signOps[0].reg    = dst;
        signOps[1].reg    = high;
        signOps[2].opBits = bits;
        signOps[3].opBits = MicroOpBits::B8;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadSignedExtRegReg, signOps);
        return true;
    }

    // A compare whose flags are written again before anything reads them does
    // nothing, as a select folded away leaves its compare behind.
    bool tryDropDeadCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        SWC_UNUSED(inst);
        if (ctx.isClaimed(ref) || !MicroPassHelpers::areCpuFlagsRedefinedBeforeBoundary(*ctx.storage, *ctx.operands, ref))
            return false;
        if (!ctx.claimAll({ref}))
            return false;
        ctx.emitErase(ref);
        return true;
    }

    // A 64-bit select whose result is only read on its low 32 bits selects at
    // 32 bits: a branch turned into a select takes the width of its widest
    // arm, and the narrower arm then needs a zero-extending copy the dword
    // select no longer asks for.
    bool tryNarrowSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].opBits != MicroOpBits::B64 || !ops[0].reg.isVirtualInt() || !ops[1].reg.isAnyInt())
            return false;

        uint32_t valueId = 0;
        if (!ctx.ssa->defValue(ops[0].reg, ref, valueId))
            return false;
        const auto* valueInfo = ctx.ssa->valueInfo(valueId);
        if (!valueInfo || valueInfo->uses.empty())
            return false;
        SmallVector<uint32_t> visitedPhis;
        if (demandedBits(ctx, *valueInfo, ops[0].reg, 0, visitedPhis) > 32)
            return false;

        // The readers keep reading no more than the low half during the sweep.
        // A reading select narrows by this same rule, from the same demand, so
        // a chain of them narrows in one sweep.
        const auto isSelect = [&](MicroInstrRef useRef) {
            const MicroInstr* useInst = ctx.storage->ptr(useRef);
            return useInst && useInst->op == MicroInstrOpcode::LoadCondRegReg;
        };
        for (const auto& useSite : valueInfo->uses)
        {
            if (!useSite.isPhi() && !isSelect(useSite.instRef) && ctx.isClaimed(useSite.instRef))
                return false;
        }
        if (!ctx.claimAll({ref}))
            return false;
        for (const auto& useSite : valueInfo->uses)
        {
            if (!useSite.isPhi() && !isSelect(useSite.instRef))
                ctx.claimed.insert(useSite.instRef.get());
        }

        MicroInstrOperand narrowOps[4];
        for (size_t i = 0; i < 4; ++i)
            narrowOps[i] = ops[i];
        narrowOps[3].opBits = MicroOpBits::B32;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadCondRegReg, narrowOps);
        ctx.narrowedSelects.insert(ref.get());
        return true;
    }

    bool deferNarrowSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.isClaimed(ref) && inst.ops(*ctx.operands)[3].opBits == MicroOpBits::B64)
            ctx.pendingNarrowSelects.push_back(ref);
        return false;
    }

    void runSelectNarrowing(Context& ctx)
    {
        // A partial update copied into the next select carries its upper bits.
        // Knowing that reader will narrow lets the preceding select narrow too,
        // without another SSA rebuild or another whole optimization sweep.
        for (size_t i = ctx.pendingNarrowSelects.size(); i > 0; --i)
        {
            const MicroInstrRef ref = ctx.pendingNarrowSelects[i - 1];
            tryNarrowSelect(ctx, ref, *ctx.storage->ptr(ref));
        }
    }

    bool tryNarrowExtend(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        const MicroReg    dst     = ops[0].reg;
        const MicroReg    src     = ops[1].reg;
        const MicroOpBits dstBits = ops[2].opBits;
        const MicroOpBits srcBits = ops[3].opBits;

        if (!dst.isVirtual() || dstBits == srcBits || srcBits == MicroOpBits::Zero)
            return false;

        uint32_t valueId = 0;
        if (!ctx.ssa->defValue(dst, ref, valueId))
            return false;

        const auto* valueInfo = ctx.ssa->valueInfo(valueId);
        if (!valueInfo || valueInfo->uses.empty())
            return false;

        SmallVector<uint32_t> visitedPhis;
        if (demandedBits(ctx, *valueInfo, dst, 0, visitedPhis) > getNumBits(srcBits))
            return false;

        if (!ctx.claimAll({ref}))
            return false;

        if (dst == src)
        {
            ctx.emitErase(ref);
            return true;
        }

        MicroInstrOperand moveOps[3];
        moveOps[0].reg    = dst;
        moveOps[1].reg    = src;
        moveOps[2].opBits = srcBits;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, moveOps);
        return true;
    }

    bool Context::isBooleanMerge(MicroReg reg)
    {
        if (!booleanMergesReady)
        {
            SWC_ASSERT(ssa != nullptr);
            // Only partial-width candidates need this scan. Queued rewrites leave
            // its instruction and SSA snapshot intact until the pass finishes.
            const auto view  = storage->view();
            const auto endIt = view.end();
            for (auto it = view.begin(); it != endIt; ++it)
            {
                if (it->op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const MicroInstrOperand* ops = it->ops(*operands);
                if (!ops || ops[2].opBits != MicroOpBits::B8 || !ops[0].reg.isVirtualInt())
                    continue;
                MicroSsaState::ReachingDef source = ssa->reachingDef(ops[1].reg, it.current);
                if (source.valid() && !source.isPhi && source.inst && source.inst->op == MicroInstrOpcode::LoadZeroExtRegReg)
                {
                    const MicroInstrOperand* extOps = source.inst->ops(*operands);
                    if (extOps && extOps[0].reg == extOps[1].reg)
                        source = ssa->reachingDef(extOps[1].reg, source.instRef);
                }
                if (source.valid() && !source.isPhi && source.inst && source.inst->op == MicroInstrOpcode::SetCondReg)
                    booleanMerges.insert(ops[0].reg.index());
            }
            booleanMergesReady = true;
        }
        return booleanMerges.contains(reg.index());
    }

    // A 32-bit copy whose readers never look above bit 31 moves the whole
    // register instead. The zero-extension it performed is unobservable, and
    // a full-width move is what copy elimination merges and what the
    // allocator's same-register copies erase to: `mov ecx, ecx` survived to the
    // emitted code for every u32 parameter copied into a local. The readers are
    // claimed so no rule of the same sweep can lean on the upper half being
    // zero while it stops being so.
    //
    // A byte or word write whose readers take no more than its own bits is
    // widened to 32 bits the same way, as LLVM promotes i8 arithmetic on x86:
    // the write no longer keeps the rest of the register, so the value it
    // replaces can die, and a select of two such bytes becomes a cmov.
    bool tryWidenCopyWithNarrowReaders(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        const bool        immediate = inst.op == MicroInstrOpcode::LoadRegImm;
        const MicroOpBits bits      = ops[immediate ? 1 : 2].opBits;
        const bool        partial   = bits == MicroOpBits::B8 || bits == MicroOpBits::B16;
        if (bits != MicroOpBits::B32 && !partial)
            return false;
        if (immediate && (!partial || ops[2].hasWideImmediateValue()))
            return false;

        const MicroReg dst = ops[0].reg;
        const MicroReg src = immediate ? MicroReg::invalid() : ops[1].reg;
        if (!dst.isVirtualInt() || (!immediate && (!src.isAnyInt() || dst == src)))
            return false;
        if (partial && ctx.isBooleanMerge(dst))
            return false;

        uint32_t valueId = 0;
        if (!ctx.ssa->defValue(dst, ref, valueId))
            return false;
        const auto* valueInfo = ctx.ssa->valueInfo(valueId);
        if (!valueInfo || valueInfo->uses.empty())
            return false;
        SmallVector<uint32_t> visitedPhis;
        if (demandedBits(ctx, *valueInfo, dst, 0, visitedPhis) > getNumBits(bits))
            return false;

        if (ctx.isRelocated(ref))
            return false;
        for (const auto& useSite : valueInfo->uses)
        {
            if (!useSite.isPhi() && ctx.isClaimed(useSite.instRef))
                return false;
        }
        if (!ctx.claimAll({ref}))
            return false;
        for (const auto& useSite : valueInfo->uses)
        {
            if (!useSite.isPhi())
                ctx.claimed.insert(useSite.instRef.get());
        }

        if (immediate)
        {
            MicroInstrOperand loadOps[3];
            loadOps[0].reg      = dst;
            loadOps[1].opBits   = MicroOpBits::B32;
            loadOps[2].valueU64 = ops[2].valueU64 & (bits == MicroOpBits::B8 ? 0xFF : 0xFFFF);
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegImm, loadOps);
            return true;
        }

        MicroInstrOperand moveOps[3];
        moveOps[0].reg = dst;
        moveOps[1].reg = src;
        // A byte or word copy read on at most 32 bits moves the whole register at
        // once: both widths write all of it, and the full move is the one copy
        // elimination merges, a sweep earlier.
        moveOps[2].opBits = MicroOpBits::B64;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, moveOps);
        return true;
    }

    // A byte or word load whose readers take no more than its own bits loads
    // with movzx instead, as LLVM selects every i8 and i16 load on x86. The
    // narrow `mov r8, [m]` merges into the register it writes, so each load
    // waits for the previous value of that register: in a digit loop the
    // merge chained every iteration's load to the subtraction of the one
    // before. The readers are claimed for the reason the copy rule above
    // claims them.
    bool tryWidenLoadWithNarrowReaders(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || ctx.isRelocated(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops     = inst.ops(*ctx.operands);
        const bool               indexed = inst.op == MicroInstrOpcode::LoadAmcRegMem;
        if (!ops || (!indexed && inst.op != MicroInstrOpcode::LoadRegMem))
            return false;
        const MicroOpBits bits = indexed ? ops[3].opBits : ops[2].opBits;
        if (bits != MicroOpBits::B8 && bits != MicroOpBits::B16)
            return false;
        // The indexed movzx forms a 64-bit address.
        if (indexed && ops[4].opBits != MicroOpBits::B64)
            return false;
        const MicroReg dst = ops[0].reg;
        if (!dst.isVirtualInt() || ops[1].reg.isInstructionPointer() || ctx.isBooleanMerge(dst))
            return false;

        uint32_t valueId = 0;
        if (!ctx.ssa->defValue(dst, ref, valueId))
            return false;
        const auto* valueInfo = ctx.ssa->valueInfo(valueId);
        if (!valueInfo || valueInfo->uses.empty())
            return false;
        SmallVector<uint32_t> visitedPhis;
        if (demandedBits(ctx, *valueInfo, dst, 0, visitedPhis) > getNumBits(bits))
            return false;

        for (const auto& useSite : valueInfo->uses)
        {
            if (!useSite.isPhi() && ctx.isClaimed(useSite.instRef))
                return false;
        }
        if (!ctx.claimAll({ref}))
            return false;
        for (const auto& useSite : valueInfo->uses)
        {
            if (!useSite.isPhi())
                ctx.claimed.insert(useSite.instRef.get());
        }

        if (indexed)
        {
            MicroInstrOperand loadOps[8];
            for (uint32_t i = 0; i < 8; ++i)
                loadOps[i] = ops[i];
            loadOps[3].opBits = MicroOpBits::B32;
            loadOps[4].opBits = bits;
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadZeroExtAmcRegMem, loadOps);
            return true;
        }

        MicroInstrOperand loadOps[5];
        loadOps[0].reg      = dst;
        loadOps[1].reg      = ops[1].reg;
        loadOps[2].opBits   = MicroOpBits::B32;
        loadOps[3].opBits   = bits;
        loadOps[4].valueU64 = ops[3].valueU64;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadZeroExtRegMem, loadOps);
        return true;
    }

    namespace
    {
        // The register a zero or sign extension of at least a byte reads, when
        // `reg` is one - possibly copied - and that source still holds the
        // same value at `atRef`. A rewrite that reads the source instead must
        // claim `outClaims`, the extension and the source's definition: a fold
        // of the same sweep could otherwise absorb that definition into the
        // extension and leave the rewrite reading nothing.
        MicroReg extendedSource(const Context& ctx, MicroReg reg, MicroInstrRef atRef, bool zeroOnly, MicroOpBits& outSourceBits, std::array<MicroInstrRef, 2>& outClaims)
        {
            MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* copy = def.inst->ops(*ctx.operands);
                if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < 32)
                    return MicroReg::invalid();
                def = ctx.ssa->reachingDef(copy[1].reg, def.instRef);
            }
            if (!def.valid() || def.isPhi || !def.inst)
                return MicroReg::invalid();
            const bool zero = def.inst->op == MicroInstrOpcode::LoadZeroExtRegReg;
            if (!zero && (zeroOnly || def.inst->op != MicroInstrOpcode::LoadSignedExtRegReg))
                return MicroReg::invalid();

            const MicroInstrOperand* ext = def.inst->ops(*ctx.operands);
            if (!ext || !ext[1].reg.isVirtualInt() || getNumBits(ext[3].opBits) < 8 || getNumBits(ext[2].opBits) <= getNumBits(ext[3].opBits))
                return MicroReg::invalid();
            const MicroSsaState::ReachingDef source = ctx.ssa->reachingDef(ext[1].reg, def.instRef);
            if (!source.valid() || ctx.ssa->reachingValueId(ext[1].reg, atRef) != source.valueId)
                return MicroReg::invalid();

            outSourceBits = ext[3].opBits;
            outClaims     = {def.instRef, source.isPhi ? def.instRef : source.instRef};
            return ext[1].reg;
        }

        // Every reader of the flags `ref` sets tests an unsigned order or
        // equality, up to the next flag write in the same block.
        bool flagsReadOnlyUnsigned(const Context& ctx, MicroInstrRef ref)
        {
            auto scanIt = MicroStorage::Iterator{ctx.storage, ref};
            ++scanIt;
            for (; scanIt.current.isValid(); ++scanIt)
            {
                const MicroInstrRef scanRef = scanIt.current;
                const MicroInstr*   scan    = &*scanIt;
                if (!scan || scan->op == MicroInstrOpcode::Label)
                    return false;
                const MicroInstrOperand* scanOps = scan->ops(*ctx.operands);
                if (MicroPassHelpers::instructionActuallyUsesCpuFlags(*scan, scanOps))
                {
                    uint8_t condIndex = 0;
                    if (!MicroPassHelpers::conditionOperandIndex(scan->op, condIndex) || !MicroPassHelpers::isUnsignedOrEqualityCondition(scanOps[condIndex].cpuCond))
                        return false;
                }

                const MicroInstrFlags flags = MicroInstr::info(scan->op).flags;
                if (flags.has(MicroInstrFlagsE::JumpInstruction))
                    return ctx.builder && MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*ctx.builder, scanRef);
                if (MicroPassHelpers::instructionOverwritesCpuFlags(*scan, scanOps) || flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    return true;
            }
            return true;
        }
    }

    // A variable shift reads five or six bits of its count, which an
    // extension of at least a byte leaves as they were. The shift can read
    // the narrow source instead, as LLVM's demanded bits strip the cast from
    // a shift amount, and the extension dies when nothing else reads it:
    //
    //     %x = zext %c ; %k = %k >> %x    ->    %k = %k >> %c
    bool tryBypassShiftCountExtension(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops        = inst.ops(*ctx.operands);
        const uint32_t           countIndex = inst.op == MicroInstrOpcode::OpBinaryRegRegReg ? 2 : 1;
        if (!ops || !ops[countIndex].reg.isVirtualInt() ||
            (ops[countIndex + 1].opBits != MicroOpBits::B32 && ops[countIndex + 1].opBits != MicroOpBits::B64))
            return false;
        if (!MicroPassHelpers::isVariableScalarShiftOp(ops[countIndex + 2].microOp))
            return false;

        MicroOpBits                  sourceBits = MicroOpBits::Zero;
        std::array<MicroInstrRef, 2> claims;
        const MicroReg               source = extendedSource(ctx, ops[countIndex].reg, ref, false, sourceBits, claims);
        if (!source.isValid() || source == ops[0].reg || (countIndex == 2 && source == ops[1].reg) || !ctx.claimAll({ref, claims[0], claims[1]}))
            return false;

        MicroInstrOperand shift[5];
        std::copy_n(ops, inst.numOperands, shift);
        shift[countIndex].reg = source;
        ctx.emitRewrite(ref, inst.op, std::span{shift, inst.numOperands});
        return true;
    }

    // An unsigned or equality test of a zero-extended byte or word against a
    // constant it can hold gives the same answer on the narrow source, as
    // LLVM's instcombine shrinks `icmp ult (zext i8 %c), 33`, and the
    // extension dies:
    //
    //     %x = zext %c ; cmp %x, 32 ; setbe    ->    cmp %c (byte), 32 ; setbe
    //
    // Only a test that is the extension's last reader: two tests of one
    // extended value are a range, which folds to a single one first.
    bool tryNarrowCompareOfZeroExtension(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || ops[2].hasWideImmediateValue() ||
            (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64))
            return false;

        const MicroSsaState::ReachingDef extension = ctx.ssa->reachingDef(ops[0].reg, ref);
        if (!extension.valid() || extension.isPhi || !extension.inst || extension.inst->op != MicroInstrOpcode::LoadZeroExtRegReg ||
            singleDirectInstructionUse(*ctx.ssa, extension.valueId) != ref)
            return false;
        MicroOpBits                  sourceBits = MicroOpBits::Zero;
        std::array<MicroInstrRef, 2> claims;
        const MicroReg               source = extendedSource(ctx, ops[0].reg, ref, true, sourceBits, claims);
        if (!source.isValid() || getNumBits(sourceBits) >= getNumBits(ops[1].opBits))
            return false;
        const uint64_t value = ops[2].valueU64 & getBitsMask(ops[1].opBits);
        if (value > getBitsMask(sourceBits) || !flagsReadOnlyUnsigned(ctx, ref) || !ctx.claimAll({ref, claims[0], claims[1]}))
            return false;

        MicroInstrOperand narrow[3] = {ops[0], ops[1], ops[2]};
        narrow[0].reg               = source;
        narrow[1].opBits            = sourceBits;
        narrow[2].valueU64          = value;
        ctx.emitRewrite(ref, MicroInstrOpcode::CmpRegImm, narrow);
        return true;
    }
}

SWC_END_NAMESPACE();

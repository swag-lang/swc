#include "pch.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

// Compares: flags an earlier instruction already produced reused instead of
// computed again, and known values folded into the compared operand.

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        bool isAllOnesLoad(const MicroSsaState::ReachingDef& def, const MicroOperandStorage& operands, MicroOpBits bits)
        {
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadRegImm)
                return false;
            const MicroInstrOperand* ops = def.inst->ops(operands);
            return ops && ops[1].opBits == bits && !ops[2].hasWideImmediateValue() &&
                   (ops[2].valueU64 & getBitsMask(bits)) == getBitsMask(bits);
        }
    }

    // Whole-vector equality is an XOR followed by a zero test. Work on the
    // SSA values before allocation so a later setcc reusing the mask register
    // cannot make its dead upper bytes look like another mask observation.
    bool tryFoldVectorEqualityMask(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (!ctx.ssa || ctx.isClaimed(cmpRef))
            return false;
        const auto* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isVirtualInt() || cmp[1].opBits != MicroOpBits::B32 ||
            cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0xFFFF)
            return false;
        const MicroInstrRef readerRef = ctx.storage->findNextInstructionRef(cmpRef);
        const MicroInstr*   reader    = ctx.storage->ptr(readerRef);
        const auto*         readerOps = reader ? reader->ops(*ctx.operands) : nullptr;
        if (!reader || !readerOps || (reader->op != MicroInstrOpcode::SetCondReg && reader->op != MicroInstrOpcode::JumpCond))
            return false;
        const MicroCond condition = readerOps[reader->op == MicroInstrOpcode::SetCondReg ? 1 : 0].cpuCond;
        if ((condition != MicroCond::Equal && condition != MicroCond::NotEqual && condition != MicroCond::Zero && condition != MicroCond::NotZero) ||
            !ctx.areCpuFlagsDeadAfter(readerRef))
            return false;
        const auto  extracted = ctx.ssa->reachingDef(cmp[0].reg, cmpRef);
        const auto* move      = extracted.inst ? extracted.inst->ops(*ctx.operands) : nullptr;
        if (!extracted.valid() || extracted.isPhi || !extracted.inst || extracted.inst->op != MicroInstrOpcode::VecUnaryRegReg ||
            extracted.instRef != ctx.storage->findPreviousInstructionRef(cmpRef) ||
            ctx.ssa->transitiveInstructionUseCount(extracted.valueId, 2) != 1 || !move || move[2].opBits != MicroOpBits::B128 ||
            move[3].microOp != MicroOp::VecMoveMaskB)
            return false;
        const auto  compared = ctx.ssa->reachingDef(move[1].reg, extracted.instRef);
        const auto* vector   = compared.inst ? compared.inst->ops(*ctx.operands) : nullptr;
        if (!compared.valid() || compared.isPhi || !compared.inst || compared.inst->op != MicroInstrOpcode::OpBinaryRegRegReg ||
            ctx.ssa->transitiveInstructionUseCount(compared.valueId, 2) != 1 || !vector || vector[3].opBits != MicroOpBits::B128 ||
            (vector[4].microOp != MicroOp::VecCmpEq8 && vector[4].microOp != MicroOp::VecCmpEq16 &&
             vector[4].microOp != MicroOp::VecCmpEq32 && vector[4].microOp != MicroOp::VecCmpEq64) ||
            !ctx.claimAll({compared.instRef, extracted.instRef, cmpRef}))
            return false;
        MicroReg testReg = move[1].reg;
        for (uint32_t zeroIndex : {1u, 2u})
        {
            const auto     zero    = ctx.ssa->reachingDef(vector[zeroIndex].reg, compared.instRef);
            const auto*    zeroOps = zero.inst ? zero.inst->ops(*ctx.operands) : nullptr;
            const MicroReg other   = vector[zeroIndex == 1 ? 2 : 1].reg;
            if (zero.valid() && !zero.isPhi && zero.inst && zero.inst->op == MicroInstrOpcode::ClearReg &&
                !ctx.isClaimed(zero.instRef) && !ctx.isRelocated(zero.instRef) && zeroOps && zeroOps[1].opBits == MicroOpBits::B128 &&
                ctx.ssa->sameValueAt(other, compared.instRef, extracted.instRef))
            {
                testReg = other;
                break;
            }
        }
        MicroInstrOperand testOps[2] = {};
        testOps[0].reg               = testReg;
        testOps[1].opBits            = MicroOpBits::B128;
        if (testReg != move[1].reg)
            ctx.emitErase(compared.instRef);
        else
        {
            MicroInstrOperand xorOps[5];
            std::copy_n(vector, 5, xorOps);
            xorOps[4].microOp = MicroOp::VecXor;
            ctx.emitRewrite(compared.instRef, MicroInstrOpcode::OpBinaryRegRegReg, xorOps);
        }
        ctx.emitRewrite(extracted.instRef, MicroInstrOpcode::VecTestReg, testOps);
        ctx.emitErase(cmpRef);
        return true;
    }

    // A word comparison produces two identical byte sign bits per lane.
    // Testing every high-byte bit is therefore the same as testing all 16
    // movemask bits, provided the masked value is not otherwise observed.
    bool tryFoldWordCompareMask(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (!ctx.ssa || ctx.isClaimed(cmpRef))
            return false;
        const auto* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isVirtualInt() || cmp[1].opBits != MicroOpBits::B32 ||
            cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0xAAAA)
            return false;
        MicroStorage::Iterator cursor{ctx.storage, cmpRef};
        auto                   next = cursor;
        ++next;
        const MicroInstrRef setRef = next.current;
        const MicroInstr*   set    = setRef.isValid() ? &*next : nullptr;
        const auto*         setOps = set ? set->ops(*ctx.operands) : nullptr;
        if (!set || set->op != MicroInstrOpcode::SetCondReg || !setOps ||
            (setOps[1].cpuCond != MicroCond::Equal && setOps[1].cpuCond != MicroCond::NotEqual &&
             setOps[1].cpuCond != MicroCond::Zero && setOps[1].cpuCond != MicroCond::NotZero) ||
            !ctx.areCpuFlagsDeadAfter(setRef))
            return false;
        const auto masked   = ctx.ssa->reachingDef(cmp[0].reg, cmpRef);
        auto       previous = cursor;
        --previous;
        if (!masked.valid() || masked.isPhi || !masked.inst || masked.inst->op != MicroInstrOpcode::OpBinaryRegImm ||
            masked.instRef != previous.current || ctx.ssa->transitiveInstructionUseCount(masked.valueId, 2) != 1)
            return false;
        const auto* mask = masked.inst->ops(*ctx.operands);
        if (!mask || mask[0].reg != cmp[0].reg || mask[1].opBits != MicroOpBits::B32 || mask[2].microOp != MicroOp::And ||
            mask[3].hasWideImmediateValue() || mask[3].valueU64 != 0xAAAA)
            return false;
        const auto  extracted = ctx.ssa->reachingDef(mask[0].reg, masked.instRef);
        const auto* move      = extracted.inst ? extracted.inst->ops(*ctx.operands) : nullptr;
        if (!extracted.valid() || extracted.isPhi || !extracted.inst || extracted.inst->op != MicroInstrOpcode::VecUnaryRegReg ||
            !move || move[2].opBits != MicroOpBits::B128 || move[3].microOp != MicroOp::VecMoveMaskB)
            return false;
        const auto  compared = ctx.ssa->reachingDef(move[1].reg, extracted.instRef);
        const auto* vector   = compared.inst ? compared.inst->ops(*ctx.operands) : nullptr;
        if (!compared.valid() || compared.isPhi || !compared.inst || compared.inst->op != MicroInstrOpcode::OpBinaryRegRegReg ||
            !vector || vector[3].opBits != MicroOpBits::B128 ||
            (vector[4].microOp != MicroOp::VecCmpEq16 && vector[4].microOp != MicroOp::VecCmpGtS16))
            return false;
        if (!ctx.claimAll({masked.instRef, cmpRef}))
            return false;
        MicroInstrOperand rewritten[3] = {cmp[0], cmp[1], cmp[2]};
        rewritten[2].setImmediateValue(ApInt(0xFFFF, 32));
        ctx.emitErase(masked.instRef);
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegImm, rewritten);
        return true;
    }

    namespace
    {
        // Whether the low byte of the value `valueId` names is 0 or 1: a setcc, the
        // constant 0 or 1, or a copy or zero-extension of such a byte, merged through
        // phis. A phi met again on a loop adds nothing: every other way in decides.
        bool isBooleanByteValue(const Context& ctx, uint32_t valueId, SmallVector<uint32_t>& visitedPhis, uint32_t depth)
        {
            using MicroOptimizationLimits::InstructionCombineCompare::K_MAX_BOOLEAN_BYTE_DEPTH;
            if (depth >= K_MAX_BOOLEAN_BYTE_DEPTH)
                return false;
            const MicroSsaState::ValueInfo* info = ctx.ssa->valueInfo(valueId);
            if (!info)
                return false;

            if (info->isPhi())
            {
                if (std::ranges::find(visitedPhis, valueId) != visitedPhis.end())
                    return true;
                visitedPhis.push_back(valueId);
                const MicroSsaState::PhiInfo* phi = ctx.ssa->phiInfo(info->phiIndex);
                if (!phi || phi->incomingValueIds.empty())
                    return false;
                for (const uint32_t incoming : phi->incomingValueIds)
                {
                    if (incoming == MicroSsaState::K_INVALID_VALUE || !isBooleanByteValue(ctx, incoming, visitedPhis, depth + 1))
                        return false;
                }
                return true;
            }

            const MicroInstr* inst = ctx.storage->ptr(info->instRef);
            if (!inst)
                return false;
            const MicroInstrOperand* ops = inst->ops(*ctx.operands);
            if (!ops || ops[0].reg != info->reg)
                return false;

            switch (inst->op)
            {
                case MicroInstrOpcode::SetCondReg:
                    return true;
                case MicroInstrOpcode::LoadRegImm:
                    return !ops[2].hasWideImmediateValue() && (ops[2].valueU64 & 0xFF) <= 1;
                case MicroInstrOpcode::LoadRegReg:
                case MicroInstrOpcode::LoadZeroExtRegReg:
                {
                    if (inst->op == MicroInstrOpcode::LoadZeroExtRegReg && ops[3].opBits != MicroOpBits::B8)
                        return false;
                    if (!ops[1].reg.isVirtualInt())
                        return false;
                    const MicroSsaState::ReachingDef source = ctx.ssa->reachingDef(ops[1].reg, info->instRef);
                    return source.valid() && isBooleanByteValue(ctx, source.valueId, visitedPhis, depth + 1);
                }
                default:
                    return false;
            }
        }
    }

    // A boolean byte tested against zero and set again from the test is itself:
    //
    //     cmp   B, 0 (b8)           D = B (b8)
    //     setne D             ->
    //
    // A `b ? 1 : 0` whose branches have become a setcc leaves this shape over a
    // byte the short-circuit `or` merged from several setcc at a join. The
    // compare's flags must die at the setcc. `sete`, the flipped byte, stays:
    // the branch fusions read it as the inverted test, which an `xor` would hide.
    bool tryForwardBooleanByteRetest(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (!ctx.ssa || ctx.isClaimed(cmpRef))
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isVirtualInt() || cmp[1].opBits != MicroOpBits::B8 || cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0)
            return false;

        MicroStorage::Iterator cursor{ctx.storage, cmpRef};
        ++cursor;
        const MicroInstrRef      setRef = cursor.current;
        const MicroInstr*        set    = setRef.isValid() ? &*cursor : nullptr;
        const MicroInstrOperand* setOps = set ? set->ops(*ctx.operands) : nullptr;
        if (!set || set->op != MicroInstrOpcode::SetCondReg || !setOps || !setOps[0].reg.isVirtualInt() || ctx.isClaimed(setRef) || ctx.isRelocated(setRef))
            return false;
        if (setOps[1].cpuCond != MicroCond::NotEqual && setOps[1].cpuCond != MicroCond::NotZero)
            return false;
        if (!ctx.areCpuFlagsDeadAfter(setRef))
            return false;

        // A byte one setcc wrote, copied or widened on the way, is the branch
        // fusions' to fold back onto the flags that setcc read: only a byte merged
        // from several of them is left to this rule.
        const MicroSsaState::ReachingDef tested = ctx.ssa->reachingDef(cmp[0].reg, cmpRef);
        if (!tested.valid())
            return false;
        MicroSsaState::ReachingDef origin = tested;
        for (uint32_t depth = 0; depth < K_MAX_COPY_CHAIN && origin.valid() && !origin.isPhi; ++depth)
        {
            if (!origin.inst || (origin.inst->op != MicroInstrOpcode::LoadRegReg && origin.inst->op != MicroInstrOpcode::LoadZeroExtRegReg))
                return false;
            const MicroInstrOperand* originOps = origin.inst->ops(*ctx.operands);
            if (!originOps || !originOps[1].reg.isVirtualInt())
                return false;
            origin = ctx.ssa->reachingDef(originOps[1].reg, origin.instRef);
        }
        if (!origin.valid() || !origin.isPhi)
            return false;
        SmallVector<uint32_t> visitedPhis;
        if (!isBooleanByteValue(ctx, tested.valueId, visitedPhis, 0))
            return false;
        if (!ctx.claimAll({cmpRef, setRef}))
            return false;

        const MicroReg dst = setOps[0].reg;
        const MicroReg src = cmp[0].reg;
        ctx.emitErase(cmpRef);
        if (dst == src)
        {
            ctx.emitErase(setRef);
            return true;
        }

        MicroInstrOperand copyOps[3];
        copyOps[0].reg    = dst;
        copyOps[1].reg    = src;
        copyOps[2].opBits = MicroOpBits::B8;
        ctx.emitRewrite(setRef, MicroInstrOpcode::LoadRegReg, copyOps);
        return true;
    }

    // The low byte of a copied value is unchanged. When an indexed compare
    // is its only reader, use the still-current source byte directly.
    bool tryBypassByteCopyInIndexedCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || !ctx.ssa)
            return false;
        const auto* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || cmp[4].opBits != MicroOpBits::B8 || !cmp[2].reg.isVirtualInt() ||
            cmp[2].reg == cmp[0].reg || cmp[2].reg == cmp[1].reg)
            return false;
        const MicroReg copied = cmp[2].reg;
        const auto     def    = ctx.ssa->reachingDef(copied, cmpRef);
        if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadRegReg ||
            ctx.isClaimed(def.instRef) || ctx.isRelocated(def.instRef))
            return false;
        const auto* copy = def.inst->ops(*ctx.operands);
        if (!copy || copy[0].reg != copied || copy[2].opBits != MicroOpBits::B8 || !copy[1].reg.isVirtualInt() ||
            copy[1].reg == cmp[0].reg || copy[1].reg == cmp[1].reg ||
            ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
            return false;
        if (!ctx.ssa->sameValueAt(copy[1].reg, def.instRef, cmpRef) ||
            !ctx.claimAll({cmpRef, def.instRef}))
            return false;
        MicroInstrOperand rewritten[7] = {};
        for (uint32_t i = 0; i < 7; ++i)
            rewritten[i] = cmp[i];
        rewritten[2].reg = copy[1].reg;
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpAmcReg, rewritten, /*allocNewBlock=*/true);
        ctx.emitErase(def.instRef);
        return true;
    }

    // A comparison has already read the indexed cell, so loading that same
    // cell on only one branch does not need another memory access:
    //
    //     result = fallback             result = [base + index]
    //     cmp [base + index], fallback  cmp result, fallback
    //     jCC .join                  -> cmovCC result, fallback
    //     temp = [base + index]
    //     result = temp
    //   .join:
    //
    // The unconditional load is safe because the original compare reads the
    // cell on both paths. This also leaves the conditional move available to
    // the normal register allocator instead of carrying a load-bearing arm.
    bool trySelectComparedIndexedLoad(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (!ctx.ssa || ctx.isClaimed(cmpRef) || cmpInst.op != MicroInstrOpcode::CmpAmcReg)
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || cmp[3].opBits != MicroOpBits::B64 ||
            (cmp[4].opBits != MicroOpBits::B32 && cmp[4].opBits != MicroOpBits::B64))
            return false;

        MicroStorage::Iterator patternIt{ctx.storage, cmpRef};
        auto                   initIt = patternIt;
        --initIt;
        if (!initIt.current.isValid() || initIt->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrRef initRef = initIt.current;
        const MicroInstr*   init    = &*initIt;

        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::JumpCond)
            return false;
        const MicroInstrRef jumpRef = patternIt.current;
        const MicroInstr*   jump    = &*patternIt;
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::LoadAmcRegMem)
            return false;
        const MicroInstrRef loadRef = patternIt.current;
        const MicroInstr*   load    = &*patternIt;
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrRef copyRef = patternIt.current;
        const MicroInstr*   copy    = &*patternIt;
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::Label)
            return false;
        const MicroInstr*        label    = &*patternIt;
        const MicroInstrOperand* initOps  = init->ops(*ctx.operands);
        const MicroInstrOperand* jumpOps  = jump->ops(*ctx.operands);
        const MicroInstrOperand* loadOps  = load->ops(*ctx.operands);
        const MicroInstrOperand* copyOps  = copy->ops(*ctx.operands);
        const MicroInstrOperand* labelOps = label->ops(*ctx.operands);
        if (!initOps || !jumpOps || !loadOps || !copyOps || !labelOps ||
            jumpOps[0].cpuCond == MicroCond::Unconditional || jumpOps[2].valueU64 != labelOps[0].valueU64 ||
            initOps[2].opBits != cmp[4].opBits || copyOps[2].opBits != cmp[4].opBits ||
            loadOps[3].opBits != cmp[4].opBits || loadOps[4].opBits != cmp[3].opBits ||
            loadOps[1].reg != cmp[0].reg || loadOps[2].reg != cmp[1].reg ||
            loadOps[5].valueU64 != cmp[5].valueU64 || loadOps[6].valueU64 != cmp[6].valueU64 ||
            initOps[1].reg != cmp[2].reg || copyOps[0].reg != initOps[0].reg || copyOps[1].reg != loadOps[0].reg)
            return false;
        const MicroReg result   = initOps[0].reg;
        const MicroReg fallback = cmp[2].reg;
        const MicroReg temp     = loadOps[0].reg;
        if (!result.isVirtualInt() || !fallback.isVirtualInt() || !temp.isVirtualInt() ||
            result == fallback || result == cmp[0].reg || result == cmp[1].reg ||
            temp == result || temp == fallback || temp == cmp[0].reg || temp == cmp[1].reg)
            return false;
        if (!ctx.ssa->sameValueAt(cmp[0].reg, cmpRef, loadRef) ||
            !ctx.ssa->sameValueAt(cmp[1].reg, cmpRef, loadRef) ||
            !ctx.ssa->sameValueAt(fallback, initRef, cmpRef))
            return false;
        uint32_t tempValue = 0;
        if (!ctx.ssa->defValue(temp, loadRef, tempValue) || singleDirectInstructionUse(*ctx.ssa, tempValue) != copyRef ||
            !ctx.claimAll({initRef, cmpRef, jumpRef, loadRef, copyRef}))
            return false;

        MicroInstrOperand selectedLoad[7] = {};
        std::copy_n(loadOps, 7, selectedLoad);
        selectedLoad[0].reg                  = result;
        MicroInstrOperand selectedCompare[3] = {};
        selectedCompare[0].reg               = result;
        selectedCompare[1].reg               = fallback;
        selectedCompare[2].opBits            = cmp[4].opBits;
        MicroInstrOperand selectedMove[4]    = {};
        selectedMove[0].reg                  = result;
        selectedMove[1].reg                  = fallback;
        selectedMove[2].cpuCond              = jumpOps[0].cpuCond;
        selectedMove[3].opBits               = cmp[4].opBits;
        ctx.emitRewrite(initRef, MicroInstrOpcode::LoadAmcRegMem, selectedLoad, true);
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegReg, selectedCompare);
        ctx.emitRewrite(jumpRef, MicroInstrOpcode::LoadCondRegReg, selectedMove, true);
        ctx.emitErase(loadRef);
        ctx.emitErase(copyRef);
        return true;
    }

    namespace
    {
        // Walk backwards from the reload to the comparison. Every incoming
        // path must reach that read before a write or call, including paths
        // around nested read-only scans. A path outside the bounded region
        // declines the rewrite rather than assuming that it is unreachable.
        bool hasUnchangedComparedMemory(const Context& ctx, MicroInstrRef cmpRef, MicroInstrRef loadRef)
        {
            const MicroControlFlowGraph& cfg = ctx.builder->controlFlowGraph();
            if (cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
                return false;
            const uint32_t first = cfg.indexOf(cmpRef);
            const uint32_t last  = cfg.indexOf(loadRef);
            if (first >= last || last - first > MicroOptimizationLimits::InstructionCombineCompare::K_MAX_RELOAD_SCAN)
                return false;
            SmallVector<uint32_t>                                                                                   pending;
            std::array<uint64_t, (MicroOptimizationLimits::InstructionCombineCompare::K_MAX_RELOAD_SCAN + 63) / 64> visited{};
            for (const uint32_t predecessor : cfg.predecessors(last))
                pending.push_back(predecessor);
            if (pending.empty())
                return false;
            const auto refs = cfg.instructionRefs();
            while (!pending.empty())
            {
                const uint32_t index = pending.back();
                pending.pop_back();
                if (index == first)
                    continue;
                if (index < first || index >= last)
                    return false;
                // A materialized label can be entered without following the
                // explicit CFG predecessors, bypassing the compared read.
                const auto addressTaken = cfg.addressTakenLabelIndices();
                if (std::ranges::find(addressTaken, index) != addressTaken.end())
                    return false;
                const uint32_t relativeIndex = index - first;
                uint64_t&      visitedWord   = visited[relativeIndex >> 6u];
                const uint64_t visitedMask   = 1ull << (relativeIndex & 63u);
                if (visitedWord & visitedMask)
                    continue;
                visitedWord |= visitedMask;
                const MicroInstr* inst = ctx.storage->ptr(refs[index]);
                if (!inst || ctx.isClaimed(refs[index]))
                    return false;
                const MicroInstrDef& info = MicroInstr::info(inst->op);
                if (info.flags.has(MicroInstrFlagsE::WritesMemory) || info.flags.has(MicroInstrFlagsE::IsCallInstruction) || cfg.predecessors(index).empty())
                    return false;
                for (const uint32_t predecessor : cfg.predecessors(index))
                    pending.push_back(predecessor);
            }
            return true;
        }
    }

    // A compare followed by a branch may already have read the exact indexed
    // cell loaded on the fallthrough path. Load it into a fresh value before
    // the compare and let register allocation coalesce the fallthrough copy.
    bool tryReuseComparedIndexedLoad(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || cmpInst.op != MicroInstrOpcode::CmpAmcReg)
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || cmp[3].opBits != MicroOpBits::B64 ||
            (cmp[4].opBits != MicroOpBits::B32 && cmp[4].opBits != MicroOpBits::B64))
            return false;

        MicroStorage::Iterator patternIt{ctx.storage, cmpRef};
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::JumpCond)
            return false;
        const MicroInstrRef      jumpRef = patternIt.current;
        const MicroInstr*        jump    = &*patternIt;
        const MicroInstrOperand* jumpOps = jump->ops(*ctx.operands);
        if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional || !cmp[2].reg.isVirtualInt())
            return false;

        MicroInstrRef            loadRef = MicroInstrRef::invalid();
        const MicroInstrOperand* loadOps = nullptr;
        for (uint32_t distance = 0; distance < MicroOptimizationLimits::InstructionCombineCompare::K_MAX_RELOAD_SCAN; ++distance)
        {
            ++patternIt;
            if (!patternIt.current.isValid())
                break;
            if (patternIt->op != MicroInstrOpcode::LoadAmcRegMem)
                continue;
            const auto* candidate = patternIt->ops(*ctx.operands);
            if (!candidate || candidate[2].reg != cmp[1].reg ||
                candidate[3].opBits != cmp[4].opBits || candidate[4].opBits != cmp[3].opBits ||
                candidate[5].valueU64 != cmp[5].valueU64 || candidate[6].valueU64 != cmp[6].valueU64 ||
                !candidate[0].reg.isVirtualInt())
                continue;
            if (candidate[1].reg != cmp[0].reg)
            {
                if (!ctx.ssa)
                    continue;
                const auto  base = ctx.ssa->reachingDef(candidate[1].reg, patternIt.current);
                const auto* copy = base.valid() && !base.isPhi && base.inst && base.inst->op == MicroInstrOpcode::LoadRegReg ? base.inst->ops(*ctx.operands) : nullptr;
                if (!copy || copy[2].opBits != MicroOpBits::B64 || copy[1].reg != cmp[0].reg ||
                    !ctx.ssa->sameValueAt(cmp[0].reg, cmpRef, base.instRef))
                    continue;
            }
            if (distance && (!ctx.ssa || !ctx.builder ||
                             !ctx.ssa->sameValueAt(cmp[0].reg, cmpRef, patternIt.current) ||
                             !ctx.ssa->sameValueAt(cmp[1].reg, cmpRef, patternIt.current) ||
                             !hasUnchangedComparedMemory(ctx, cmpRef, patternIt.current)))
                continue;
            loadRef = patternIt.current;
            loadOps = candidate;
            break;
        }
        if (!loadRef.isValid() || !ctx.claimAll({cmpRef, jumpRef, loadRef}))
            return false;

        ctx.ensureVirtualIndices();
        const MicroReg    saved        = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
        MicroInstrOperand earlyLoad[7] = {};
        std::copy_n(loadOps, 7, earlyLoad);
        earlyLoad[0].reg = saved;
        // A copied load base may only be defined after the comparison.
        // Materialize the read through the address the comparison itself used.
        earlyLoad[1]                 = cmp[0];
        earlyLoad[2]                 = cmp[1];
        MicroInstrOperand compare[3] = {};
        compare[0].reg               = saved;
        compare[1].reg               = cmp[2].reg;
        compare[2].opBits            = cmp[4].opBits;
        MicroInstrOperand copy[3]    = {};
        copy[0].reg                  = loadOps[0].reg;
        copy[1].reg                  = saved;
        copy[2].opBits               = cmp[4].opBits;
        ctx.emitInsertBefore(cmpRef, MicroInstrOpcode::LoadAmcRegMem, earlyLoad);
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegReg, compare);
        ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadRegReg, copy);
        return true;
    }

    // Delay a loop index's address-style increment until its old value is no
    // longer needed. The temporary must feed only the copy and its following
    // comparison; both then read the updated index instead.
    bool tryDelayCopiedAddressIncrement(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (ctx.isClaimed(copyRef) || !ctx.ssa || copyInst.op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* copy = copyInst.ops(*ctx.operands);
        if (!copy || copy[2].opBits != MicroOpBits::B64 ||
            !copy[0].reg.isVirtualInt() || !copy[1].reg.isVirtualInt() || copy[0].reg == copy[1].reg)
            return false;
        MicroStorage::Iterator patternIt{ctx.storage, copyRef};
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::CmpRegReg)
            return false;
        const MicroInstrRef cmpRef  = patternIt.current;
        const MicroInstr*   cmpInst = &*patternIt;
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::JumpCond)
            return false;
        const MicroInstrOperand* cmp = cmpInst->ops(*ctx.operands);
        if (!cmp || cmp[2].opBits != MicroOpBits::B64 ||
            (cmp[0].reg != copy[1].reg && cmp[1].reg != copy[1].reg))
            return false;
        const MicroReg other = cmp[0].reg == copy[1].reg ? cmp[1].reg : cmp[0].reg;
        if (other == copy[0].reg || other == copy[1].reg)
            return false;

        const auto address = ctx.ssa->reachingDef(copy[1].reg, copyRef);
        if (!address.valid() || address.isPhi || !address.inst ||
            address.inst->op != MicroInstrOpcode::LoadAddrRegMem || ctx.isClaimed(address.instRef))
            return false;
        const MicroInstrOperand* lea = address.inst->ops(*ctx.operands);
        if (!lea || lea[0].reg != copy[1].reg || lea[1].reg != copy[0].reg ||
            lea[2].opBits != MicroOpBits::B64 || lea[3].hasWideImmediateValue() ||
            !lea[3].valueU64 ||
            static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(lea[3].valueU64))) != lea[3].valueU64)
            return false;
        if (!ctx.ssa->sameValueAt(copy[0].reg, address.instRef, copyRef))
            return false;
        const auto* value = ctx.ssa->valueInfo(address.valueId);
        if (!value || ctx.ssa->transitiveInstructionUseCount(address.valueId, 3) != 2)
            return false;
        bool usedByCopy    = false;
        bool usedByCompare = false;
        for (const auto& use : value->uses)
        {
            if (use.isPhi())
                continue;
            if (use.instRef != copyRef && use.instRef != cmpRef)
                return false;
            usedByCopy |= use.instRef == copyRef;
            usedByCompare |= use.instRef == cmpRef;
        }
        if (!usedByCopy || !usedByCompare || !ctx.claimAll({address.instRef, copyRef, cmpRef}))
            return false;

        MicroInstrOperand increment[4] = {};
        increment[0].reg               = copy[0].reg;
        increment[1].opBits            = MicroOpBits::B64;
        increment[2].microOp           = MicroOp::Add;
        increment[3].valueU64          = lea[3].valueU64;
        MicroInstrOperand compare[3]   = {};
        std::copy_n(cmp, 3, compare);
        if (compare[0].reg == copy[1].reg)
            compare[0].reg = copy[0].reg;
        else
            compare[1].reg = copy[0].reg;
        ctx.emitErase(address.instRef);
        ctx.emitRewrite(copyRef, MicroInstrOpcode::OpBinaryRegImm, increment, true);
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegReg, compare);
        return true;
    }

    // A signed comparison with zero only asks for the loaded value's sign
    // bit. Read that bit directly instead of materializing flags and setcc:
    //
    //     cmp [base + index*scale + disp], 0
    //     setl B                              -> load R, [base + index*scale + disp]
    //     zero_extend R, B                       shr  R, bits - 1
    //
    // The result width deliberately matches the compared width here. Wider
    // and narrower casts keep their existing explicit extension so this rule
    // does not change how their upper bits are represented in the micro IR.
    bool tryFoldIndexedSignBit(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || !ctx.ssa || cmpInst.op != MicroInstrOpcode::CmpAmcImm)
            return false;

        const MicroInstrOperand* cmpOps = cmpInst.ops(*ctx.operands);
        if (!cmpOps || (cmpOps[2].opBits != MicroOpBits::B32 && cmpOps[2].opBits != MicroOpBits::B64) ||
            cmpOps[6].hasWideImmediateValue() || cmpOps[6].valueU64 != 0)
            return false;

        MicroStorage::Iterator patternIt{ctx.storage, cmpRef};
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::SetCondReg)
            return false;
        const MicroInstrRef      setRef = patternIt.current;
        const MicroInstr*        set    = &*patternIt;
        const MicroInstrOperand* setOps = set->ops(*ctx.operands);
        if (!setOps || setOps[1].cpuCond != MicroCond::Less || !setOps[0].reg.isVirtualInt() ||
            !valueHasSingleUse(*ctx.ssa, setOps[0].reg, setRef))
            return false;

        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        const MicroInstrRef      extendRef = patternIt.current;
        const MicroInstr*        extend    = &*patternIt;
        const MicroInstrOperand* extendOps = extend->ops(*ctx.operands);
        if (!extendOps || extendOps[1].reg != setOps[0].reg || extendOps[2].opBits != cmpOps[2].opBits ||
            extendOps[3].opBits != MicroOpBits::B8 || !extendOps[0].reg.isVirtualInt() ||
            !ctx.areCpuFlagsDeadAfter(setRef) ||
            !ctx.claimAll({cmpRef, setRef, extendRef}))
            return false;

        MicroInstrOperand loadOps[7];
        loadOps[0]        = extendOps[0];
        loadOps[1]        = cmpOps[0];
        loadOps[2]        = cmpOps[1];
        loadOps[3].opBits = cmpOps[2].opBits;
        loadOps[4]        = cmpOps[3];
        loadOps[5]        = cmpOps[4];
        loadOps[6]        = cmpOps[5];

        MicroInstrOperand shiftOps[4];
        shiftOps[0]          = extendOps[0];
        shiftOps[1]          = cmpOps[2];
        shiftOps[2].microOp  = MicroOp::ShiftRight;
        shiftOps[3].valueU64 = getNumBits(cmpOps[2].opBits) - 1;

        ctx.emitRewrite(cmpRef, MicroInstrOpcode::LoadAmcRegMem, loadOps, /*allocNewBlock=*/true);
        ctx.emitRewrite(setRef, MicroInstrOpcode::OpBinaryRegImm, shiftOps, /*allocNewBlock=*/true);
        ctx.emitErase(extendRef);
        return true;
    }

    // For an unsigned saturating sum, `left <= MAX - right` is exactly the
    // absence of carry from `left + right`. The addition already sits next to
    // the select by the time this rule runs, so its flags can replace the
    // explicit limit calculation and comparison:
    //
    //     limit = MAX - right              sum = left
    //     result = MAX                     sum += right
    //     sum = left                ->     cmovae result, sum
    //     sum += right
    //     cmp left, limit
    //     cmovbe result, sum
    //
    // Dead-code elimination removes the now-unused limit chain.
    bool tryReuseSaturatingAddFlags(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || !ctx.ssa || cmpInst.op != MicroInstrOpcode::CmpRegReg)
            return false;

        const MicroInstrOperand* cmpOps = cmpInst.ops(*ctx.operands);
        if (!cmpOps || (cmpOps[2].opBits != MicroOpBits::B32 && cmpOps[2].opBits != MicroOpBits::B64))
            return false;
        const MicroOpBits bits = cmpOps[2].opBits;

        MicroStorage::Iterator patternIt{ctx.storage, cmpRef};
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::LoadCondRegReg)
            return false;
        const MicroInstrRef      selectRef = patternIt.current;
        const MicroInstr*        select    = &*patternIt;
        const MicroInstrOperand* selectOps = select->ops(*ctx.operands);
        if (!selectOps || selectOps[2].cpuCond != MicroCond::BelowOrEqual || selectOps[3].opBits != bits ||
            !selectOps[0].reg.isVirtualInt() || !selectOps[1].reg.isVirtualInt())
            return false;

        auto previousIt = MicroStorage::Iterator{ctx.storage, cmpRef};
        --previousIt;
        if (!previousIt.current.isValid())
            return false;
        const MicroInstrRef              previousRef = previousIt.current;
        const MicroSsaState::ReachingDef sumDef      = ctx.ssa->reachingDef(selectOps[1].reg, selectRef);
        if (!sumDef.valid() || sumDef.isPhi || !sumDef.inst || sumDef.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
            sumDef.instRef != previousRef)
            return false;
        const MicroInstrOperand* addOps = sumDef.inst->ops(*ctx.operands);
        if (!addOps || addOps[0].reg != selectOps[1].reg || addOps[2].opBits != bits || addOps[3].microOp != MicroOp::Add)
            return false;

        const MicroSsaState::ReachingDef sumInput = ctx.ssa->reachingDef(addOps[0].reg, sumDef.instRef);
        if (!sumInput.valid() || sumInput.isPhi || !sumInput.inst || sumInput.inst->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* copyOps = sumInput.inst->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != addOps[0].reg || copyOps[1].reg != cmpOps[0].reg ||
            getNumBits(copyOps[2].opBits) < getNumBits(bits) || !ctx.ssa->sameValueAt(cmpOps[0].reg, sumInput.instRef, cmpRef))
            return false;

        const MicroSsaState::ReachingDef limitDef = ctx.ssa->reachingDef(cmpOps[1].reg, cmpRef);
        if (!limitDef.valid() || limitDef.isPhi || !limitDef.inst || limitDef.inst->op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        const MicroInstrOperand* subOps = limitDef.inst->ops(*ctx.operands);
        if (!subOps || subOps[0].reg != cmpOps[1].reg || subOps[1].reg != addOps[1].reg || subOps[2].opBits != bits ||
            subOps[3].microOp != MicroOp::Subtract || !ctx.ssa->sameValueAt(addOps[1].reg, limitDef.instRef, sumDef.instRef))
            return false;

        const MicroSsaState::ReachingDef limitInput = ctx.ssa->reachingDef(subOps[0].reg, limitDef.instRef);
        const MicroSsaState::ReachingDef fallback   = ctx.ssa->reachingDef(selectOps[0].reg, selectRef);
        if (!isAllOnesLoad(limitInput, *ctx.operands, bits) || !isAllOnesLoad(fallback, *ctx.operands, bits) ||
            !ctx.areCpuFlagsDeadAfter(selectRef) ||
            !ctx.claimAll({sumDef.instRef, cmpRef, selectRef}))
            return false;

        MicroInstrOperand rewritten[4] = {selectOps[0], selectOps[1], selectOps[2], selectOps[3]};
        rewritten[2].cpuCond           = MicroCond::AboveOrEqual;
        ctx.emitErase(cmpRef);
        ctx.emitRewrite(selectRef, MicroInstrOpcode::LoadCondRegReg, rewritten);
        return true;
    }

    // Two selects on the same flags pass a value through a register nothing
    // else reads:
    //
    //     cmovCC mid, source              cmovCC result, source
    //     cmovCC result, mid     ->
    //
    // The second select moves only when the first did, so it can take the
    // first one's source directly. `mid` may flow around a loop into the first
    // select's own unchanged path; once that select is gone, nothing reads it.
    bool tryFoldChainedSelect(Context& ctx, MicroInstrRef selectRef, const MicroInstr& selectInst)
    {
        if (ctx.isClaimed(selectRef) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops = selectInst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() || ops[2].cpuCond == MicroCond::Unconditional)
            return false;

        const MicroInstrRef firstRef = ctx.previousRef(selectRef);
        const MicroInstr*   first    = ctx.instruction(firstRef);
        if (!first || first->op != MicroInstrOpcode::LoadCondRegReg || ctx.isClaimed(firstRef))
            return false;
        const MicroInstrOperand* firstOps = first->ops(*ctx.operands);
        const MicroReg           result   = ops[0].reg;
        const MicroReg           mid      = ops[1].reg;
        const MicroReg           source   = firstOps[1].reg;
        if (firstOps[0].reg != mid || !source.isVirtualInt() || firstOps[2].cpuCond != ops[2].cpuCond ||
            firstOps[3].opBits != ops[3].opBits || mid == result || mid == source || result == source)
            return false;

        // Every reader of the moved value is the second select, or a chain of
        // phis, as nested loops build, that only the first select reads as the
        // value it keeps.
        constexpr uint32_t K_MAX_PHIS = 8;
        uint32_t           valueId    = MicroSsaState::K_INVALID_VALUE;
        if (!ctx.ssa->defValue(mid, firstRef, valueId))
            return false;
        const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(valueId);
        if (!value)
            return false;
        SmallVector<uint32_t, K_MAX_PHIS> phis;
        const auto                        addPhi = [&](uint32_t phiIndex) {
            if (std::ranges::contains(phis, phiIndex))
                return true;
            if (phis.size() == K_MAX_PHIS)
                return false;
            phis.push_back(phiIndex);
            return true;
        };
        for (const MicroSsaState::UseSite& use : value->uses)
        {
            if (use.isPhi() ? !addPhi(use.phiIndex) : use.instRef != selectRef)
                return false;
        }
        for (size_t idx = 0; idx < phis.size(); ++idx)
        {
            const MicroSsaState::PhiInfo*   phi       = ctx.ssa->phiInfo(phis[idx]);
            const MicroSsaState::ValueInfo* phiResult = phi ? ctx.ssa->valueInfo(phi->resultValueId) : nullptr;
            if (!phiResult)
                return false;
            for (const MicroSsaState::UseSite& phiUse : phiResult->uses)
            {
                if (phiUse.isPhi() ? !addPhi(phiUse.phiIndex) : phiUse.instRef != firstRef)
                    return false;
            }
        }

        if (!ctx.claimAll({firstRef, selectRef}))
            return false;
        MicroInstrOperand rewritten[4] = {ops[0], ops[1], ops[2], ops[3]};
        rewritten[1].reg               = source;
        ctx.emitErase(firstRef);
        ctx.emitRewrite(selectRef, MicroInstrOpcode::LoadCondRegReg, rewritten);
        return true;
    }

    // A min/max select does not need a separate result register when one
    // compared operand dies at the select:
    //
    //     result = left                  cmp left, right
    //     cmp left, right       ->        cmov!CC right, left
    //     cmovCC result, right
    //
    //                                   result = right
    //
    // SSA proves that right's previous value has no observer other than this
    // compare/select pair and that the register is not redefined before any
    // consumer of the result, so copy elimination then renames them to
    // `right`. Renaming them here would miss a reader another rule of the
    // same sweep forwards onto `result`, which would then read the register
    // the erased copy no longer writes.
    bool tryReuseCompareOperandForSelect(Context& ctx, MicroInstrRef selectRef, const MicroInstr& selectInst)
    {
        if (ctx.isClaimed(selectRef) || !ctx.ssa || selectInst.op != MicroInstrOpcode::LoadCondRegReg)
            return false;
        const MicroInstrOperand* selectOps = selectInst.ops(*ctx.operands);
        if (!selectOps || !selectOps[0].reg.isVirtualInt() || !selectOps[1].reg.isVirtualInt() ||
            (selectOps[3].opBits != MicroOpBits::B32 && selectOps[3].opBits != MicroOpBits::B64))
            return false;

        const MicroReg    result = selectOps[0].reg;
        const MicroReg    right  = selectOps[1].reg;
        const MicroOpBits bits   = selectOps[3].opBits;
        if (result == right)
            return false;

        MicroStorage::Iterator patternIt{ctx.storage, selectRef};
        --patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::CmpRegReg)
            return false;
        const MicroInstrRef      cmpRef = patternIt.current;
        const MicroInstr*        cmp    = &*patternIt;
        const MicroInstrOperand* cmpOps = cmp->ops(*ctx.operands);
        if (!cmpOps || cmpOps[1].reg != right || cmpOps[2].opBits != bits || !cmpOps[0].reg.isVirtualInt())
            return false;
        const MicroReg left = cmpOps[0].reg;
        if (left == right || left == result)
            return false;

        --patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrRef      copyRef = patternIt.current;
        const MicroInstr*        copy    = &*patternIt;
        const MicroInstrOperand* copyOps = copy->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != result || copyOps[1].reg != left || getNumBits(copyOps[2].opBits) < getNumBits(bits) ||
            !valueHasSingleUse(*ctx.ssa, result, copyRef))
            return false;

        const MicroSsaState::ReachingDef rightValue = ctx.ssa->reachingDef(right, cmpRef);
        if (!rightValue.valid() || rightValue.isPhi || ctx.ssa->transitiveInstructionUseCount(rightValue.valueId, 3) != 2)
            return false;
        const MicroSsaState::ValueInfo* rightInfo = ctx.ssa->valueInfo(rightValue.valueId);
        if (!rightInfo)
            return false;
        for (const MicroSsaState::UseSite& use : rightInfo->uses)
        {
            if (use.isPhi() || (use.instRef != cmpRef && use.instRef != selectRef))
                return false;
        }

        uint32_t resultValueId = 0;
        if (!ctx.ssa->defValue(result, selectRef, resultValueId))
            return false;
        const MicroSsaState::ValueInfo* resultInfo = ctx.ssa->valueInfo(resultValueId);
        if (!resultInfo || resultInfo->uses.empty())
            return false;

        SmallVector<MicroInstrRef, 8> uses;
        for (const MicroSsaState::UseSite& use : resultInfo->uses)
        {
            if (use.isPhi() || ctx.isClaimed(use.instRef) || ctx.isRelocated(use.instRef) ||
                ctx.ssa->reachingValueId(right, use.instRef) != rightValue.valueId)
                return false;
            // Direct SSA uses are appended instruction by instruction; repeated
            // operands for the same value in one instruction are adjacent.
            if (uses.empty() || uses.back() != use.instRef)
                uses.push_back(use.instRef);
        }

        for (const MicroInstrRef useRef : uses)
        {
            MicroInstr* useInst = ctx.storage->ptr(useRef);
            if (!useInst || useInst->numOperands > Action::K_MAX_OPS)
                return false;
            const MicroInstrOperand* useOps = useInst->ops(*ctx.operands);
            if (!useOps)
                return false;
            const auto modes = MicroInstr::info(useInst->op).resolvedRegModes(useOps);
            bool       found = false;
            for (size_t operandIndex = 0; operandIndex < modes.size(); ++operandIndex)
            {
                const MicroInstrRegMode mode = modes[operandIndex];
                if (mode == MicroInstrRegMode::None || useOps[operandIndex].reg != result)
                    continue;
                if (mode != MicroInstrRegMode::Use)
                    return false;
                found = true;
            }
            if (!found)
                return false;
        }

        const MicroInstrRef nextRef  = ctx.storage->findNextInstructionRef(selectRef);
        MicroCond           inverted = MicroCond::Unconditional;
        if (!nextRef.isValid() || !MicroPassHelpers::invertCondition(inverted, selectOps[2].cpuCond) ||
            !ctx.claimAll({copyRef, cmpRef, selectRef, nextRef}))
            return false;

        MicroInstrOperand rewrittenSelect[4];
        rewrittenSelect[0].reg     = right;
        rewrittenSelect[1].reg     = left;
        rewrittenSelect[2].cpuCond = inverted;
        rewrittenSelect[3].opBits  = bits;
        MicroInstrOperand resultCopy[3];
        resultCopy[0].reg    = result;
        resultCopy[1].reg    = right;
        resultCopy[2].opBits = MicroOpBits::B64;
        ctx.emitErase(copyRef);
        ctx.emitRewrite(selectRef, MicroInstrOpcode::LoadCondRegReg, rewrittenSelect);
        ctx.emitInsertBefore(nextRef, MicroInstrOpcode::LoadRegReg, resultCopy);
        return true;
    }

    // `a > b ? a - b : b - a` computes `a - b` before the compare that the
    // select reads, and a subtraction sets the flags of that very compare:
    //
    //     T = a; T -= b                      U = b; U -= a
    //     U = b; U -= a              ->      T = a; T -= b
    //     cmp a, b                           cmovbe T, U
    //     cmovbe T, U
    //
    // Moving the subtraction next to the reader drops the compare, as LLVM's
    // x86 lowering reuses the flags of a `sub` for its `cmp`. Nothing between
    // may read T or the flags, and a and b must hold the same values at both
    // places.
    bool tryReuseSubtractionFlags(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        using MicroOptimizationLimits::InstructionCombineCompare::K_MAX_WINDOW;

        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops   = inst.ops(*ctx.operands);
        const MicroReg           left  = ops[0].reg;
        const MicroReg           right = ops[1].reg;
        const MicroOpBits        bits  = ops[2].opBits;
        if (!left.isVirtualInt() || !right.isVirtualInt() || left == right)
            return false;

        // The reader right after the compare, and nothing after it that reads
        // the flags a subtraction would leave different.
        MicroStorage::Iterator patternIt{ctx.storage, ref};
        ++patternIt;
        if (!patternIt.current.isValid() ||
            (patternIt->op != MicroInstrOpcode::LoadCondRegReg && patternIt->op != MicroInstrOpcode::SetCondReg && patternIt->op != MicroInstrOpcode::JumpCond))
            return false;
        const MicroInstrRef readerRef = patternIt.current;

        // Walk back to `sub T, right` whose T held `left`.
        SmallVector<MicroInstrRef, 8> between;
        auto                          scanIt = MicroStorage::Iterator{ctx.storage, ref};
        --scanIt;
        MicroInstrRef subRef = MicroInstrRef::invalid();
        for (uint32_t step = 0; step < K_MAX_WINDOW && scanIt.current.isValid(); ++step)
        {
            const MicroInstr*        candidate    = &*scanIt;
            const MicroInstrOperand* candidateOps = candidate->ops(*ctx.operands);
            if (candidate->op == MicroInstrOpcode::OpBinaryRegReg && candidateOps[3].microOp == MicroOp::Subtract &&
                candidateOps[1].reg == right && candidateOps[2].opBits == bits && candidateOps[0].reg.isVirtualInt() &&
                candidateOps[0].reg != left && candidateOps[0].reg != right)
            {
                subRef = scanIt.current;
                break;
            }
            if (candidate->op == MicroInstrOpcode::Label || MicroPassHelpers::instructionActuallyUsesCpuFlags(*candidate, candidateOps))
                return false;
            const MicroInstrFlags flags = MicroInstr::info(candidate->op).flags;
            if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            between.push_back(scanIt.current);
            --scanIt;
        }
        if (!subRef.isValid() || between.size() >= K_MAX_WINDOW || ctx.isClaimed(subRef))
            return false;

        const MicroInstr*        sub    = ctx.storage->ptr(subRef);
        const MicroInstrOperand* subOps = sub->ops(*ctx.operands);
        if (sub->op != MicroInstrOpcode::OpBinaryRegReg || subOps[3].microOp != MicroOp::Subtract || subOps[1].reg != right)
            return false;
        const MicroReg result = subOps[0].reg;

        // T = left right before the subtraction.
        const MicroInstrRef copyRef = ctx.storage->findPreviousInstructionRef(subRef);
        const MicroInstr*   copy    = copyRef.isValid() ? ctx.storage->ptr(copyRef) : nullptr;
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || ctx.isClaimed(copyRef))
            return false;
        const MicroInstrOperand* copyOps = copy->ops(*ctx.operands);
        if (copyOps[0].reg != result || copyOps[1].reg != left || getNumBits(copyOps[2].opBits) < getNumBits(bits))
            return false;

        // left and right keep their values, and the moved pair's register is
        // not touched in between.
        if (!ctx.ssa->sameValueAt(left, copyRef, ref) || !ctx.ssa->sameValueAt(right, subRef, ref))
            return false;
        // Copies of T move along with it; nothing else in between may mention
        // T or those copies.
        SmallVector<MicroInstrRef, 4> followers;
        SmallVector<MicroReg, 4>      followerRegs;
        for (const MicroInstrRef betweenRef : between)
        {
            const MicroInstr*        betweenInst = ctx.storage->ptr(betweenRef);
            const MicroInstrOperand* betweenOps  = betweenInst->ops(*ctx.operands);
            if (betweenInst->op == MicroInstrOpcode::LoadRegReg && betweenOps[1].reg == result && betweenOps[0].reg.isVirtualInt() &&
                betweenOps[0].reg != left && betweenOps[0].reg != right && getNumBits(betweenOps[2].opBits) >= getNumBits(bits) &&
                !ctx.isClaimed(betweenRef))
            {
                followers.push_back(betweenRef);
                followerRegs.push_back(betweenOps[0].reg);
            }
        }
        for (const MicroInstrRef betweenRef : between)
        {
            if (std::ranges::find(followers, betweenRef) != followers.end())
                continue;
            const MicroInstr*        betweenInst = ctx.storage->ptr(betweenRef);
            const MicroInstrOperand* betweenOps  = betweenInst->ops(*ctx.operands);
            if (!betweenOps)
                continue;
            const auto modes = MicroInstr::info(betweenInst->op).resolvedRegModes(betweenOps);
            for (size_t operandIndex = 0; operandIndex < modes.size(); ++operandIndex)
            {
                if (modes[operandIndex] == MicroInstrRegMode::None)
                    continue;
                const MicroReg reg = betweenOps[operandIndex].reg;
                if (!reg.isValid() || reg.isNoBase())
                    continue;
                if (reg == result || std::ranges::find(followerRegs, reg) != followerRegs.end())
                    return false;
            }
        }

        if (!ctx.areCpuFlagsDeadAfter(readerRef))
            return false;
        if (!ctx.claimAll({ref, subRef, copyRef, readerRef}))
            return false;

        MicroInstrOperand movedCopy[3];
        for (size_t i = 0; i < 3; ++i)
            movedCopy[i] = copyOps[i];
        MicroInstrOperand movedSub[4];
        for (size_t i = 0; i < 4; ++i)
            movedSub[i] = subOps[i];
        for (const MicroInstrRef followerRef : followers)
        {
            if (!ctx.claimAll({followerRef}))
                return false;
        }

        ctx.emitErase(copyRef);
        ctx.emitErase(subRef);
        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, movedCopy);
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, movedSub);
        // `between` runs backwards: the copies go back in their order.
        for (auto it = followers.rbegin(); it != followers.rend(); ++it)
        {
            const MicroInstrOperand* followerOps = ctx.storage->ptr(*it)->ops(*ctx.operands);
            MicroInstrOperand        movedFollower[3];
            for (size_t i = 0; i < 3; ++i)
                movedFollower[i] = followerOps[i];
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, movedFollower);
            ctx.emitErase(*it);
        }
        ctx.emitErase(ref);
        return true;
    }
    namespace
    {
        // The flag readers of a compare whose result is only asked for equality, each with the
        // opposite condition. Any other reader refuses, and the flags must die after the last.
        bool collectInvertedEqualityReaders(SmallVector<FlagConsumer, 4>& out, const Context& ctx, MicroInstrRef cmpRef)
        {
            MicroInstrRef ref = ctx.nextRef(cmpRef);
            for (uint32_t step = 0; step < MicroOptimizationLimits::InstructionCombineCompare::K_MAX_CARRY_READER_SCAN && ref.isValid(); ++step)
            {
                const MicroInstr&        inst  = *ctx.instruction(ref);
                const MicroInstrFlags    flags = MicroInstr::info(inst.op).flags;
                const MicroInstrOperand* ops   = inst.ops(*ctx.operands);
                if (flags.has(MicroInstrFlagsE::UsesCpuFlags) && MicroPassHelpers::instructionActuallyUsesCpuFlags(inst, ops))
                {
                    FlagConsumer consumer;
                    consumer.ref = ref;
                    if (!ops || ctx.isClaimed(ref) || !MicroPassHelpers::conditionOperandIndex(inst.op, consumer.condIdx))
                        return false;
                    switch (ops[consumer.condIdx].cpuCond)
                    {
                        case MicroCond::Equal:
                        case MicroCond::Zero:
                            consumer.swappedCond = MicroCond::NotEqual;
                            break;
                        case MicroCond::NotEqual:
                        case MicroCond::NotZero:
                            consumer.swappedCond = MicroCond::Equal;
                            break;
                        default:
                            return false;
                    }
                    out.push_back(consumer);
                    if (inst.op == MicroInstrOpcode::JumpCond)
                        break;
                }
                else if (isControlOrCall(inst) ||
                         (flags.has(MicroInstrFlagsE::DefinesCpuFlags) && MicroPassHelpers::instructionOverwritesCpuFlags(inst, ops)))
                {
                    break;
                }
                ref = ctx.nextRef(ref);
            }

            return !out.empty() && ctx.areCpuFlagsDeadAfter(out.back().ref);
        }
    }

    namespace
    {
        // The condition that tests `R op 0`, where R is the sign `(x > y) - (x < y)` built from
        // the flags of `cmp x, y`, directly on those flags. `less` and `greater` name the
        // order the sign was built from.
        MicroCond threeWaySignConditionInOrder(MicroCond tested, bool isUnsigned)
        {
            switch (tested)
            {
                case MicroCond::Less:
                case MicroCond::Sign:
                    return isUnsigned ? MicroCond::Below : MicroCond::Less;
                case MicroCond::GreaterOrEqual:
                case MicroCond::NotSign:
                    return isUnsigned ? MicroCond::AboveOrEqual : MicroCond::GreaterOrEqual;
                case MicroCond::Greater:
                    return isUnsigned ? MicroCond::Above : MicroCond::Greater;
                case MicroCond::LessOrEqual:
                    return isUnsigned ? MicroCond::BelowOrEqual : MicroCond::LessOrEqual;
                case MicroCond::Equal:
                case MicroCond::Zero:
                    return MicroCond::Equal;
                case MicroCond::NotEqual:
                case MicroCond::NotZero:
                    return MicroCond::NotEqual;
                default:
                    return MicroCond::Unconditional;
            }
        }

        MicroCond mirroredCondition(MicroCond cond)
        {
            switch (cond)
            {
                case MicroCond::Below:
                    return MicroCond::Above;
                case MicroCond::Above:
                    return MicroCond::Below;
                case MicroCond::BelowOrEqual:
                    return MicroCond::AboveOrEqual;
                case MicroCond::AboveOrEqual:
                    return MicroCond::BelowOrEqual;
                case MicroCond::Less:
                    return MicroCond::Greater;
                case MicroCond::Greater:
                    return MicroCond::Less;
                case MicroCond::LessOrEqual:
                    return MicroCond::GreaterOrEqual;
                case MicroCond::GreaterOrEqual:
                    return MicroCond::LessOrEqual;
                default:
                    return cond;
            }
        }

        MicroCond threeWaySignCondition(MicroCond tested, bool isUnsigned, bool mirrored)
        {
            const MicroCond cond = threeWaySignConditionInOrder(tested, isUnsigned);
            return mirrored ? mirroredCondition(cond) : cond;
        }

        bool isIntegerCompareOpcode(MicroInstrOpcode op)
        {
            switch (op)
            {
                case MicroInstrOpcode::CmpRegReg:
                case MicroInstrOpcode::CmpRegImm:
                case MicroInstrOpcode::CmpMemReg:
                case MicroInstrOpcode::CmpMemImm:
                case MicroInstrOpcode::CmpAmcReg:
                case MicroInstrOpcode::CmpAmcImm:
                case MicroInstrOpcode::CmpRegAmc:
                    return true;
                default:
                    return false;
            }
        }

        // The byte a setcc wrote, widened to 32 bits: returns the setcc and its condition.
        bool widenedSetcc(const Context& ctx, MicroReg reg, MicroInstrRef atRef, MicroInstrRef& outZext, MicroInstrRef& outSet, MicroCond& outCond)
        {
            const MicroSsaState::ReachingDef zext = ctx.ssa->reachingDef(reg, atRef);
            if (!zext.valid() || zext.isPhi || !zext.inst || zext.inst->op != MicroInstrOpcode::LoadZeroExtRegReg)
                return false;
            const MicroInstrOperand* zextOps = zext.inst->ops(*ctx.operands);
            if (!zextOps || zextOps[0].reg != reg || !zextOps[1].reg.isVirtualInt() || getNumBits(zextOps[2].opBits) < 32 || zextOps[3].opBits != MicroOpBits::B8)
                return false;
            const MicroSsaState::ReachingDef set = ctx.ssa->reachingDef(zextOps[1].reg, zext.instRef);
            if (!set.valid() || set.isPhi || !set.inst || set.inst->op != MicroInstrOpcode::SetCondReg)
                return false;
            const MicroInstrOperand* setOps = set.inst->ops(*ctx.operands);
            if (!setOps || setOps[0].reg != zextOps[1].reg)
                return false;
            outZext = zext.instRef;
            outSet  = set.instRef;
            outCond = setOps[1].cpuCond;
            return true;
        }
    }

    // A three-way integer compare whose sign is only tested against zero is the compare itself.
    // `(x <=> y) < 0` reaches the backend this way whenever the three-way result crosses an
    // inlined call, as an `opCompare` or a sort's comparison function does:
    //
    //     cmp   x, y                          cmp   x, y
    //     setb  l; movzx l, l                 jb    L
    //     seta  g; movzx g, g       ->
    //     r = g; r -= l
    //     cmp   r, 0
    //     jl    L
    //
    // The sign and its zero compare go, and the reader takes the condition the sign encodes
    // on the flags of the original compare. Each value of the chain must have its one reader
    // in it, and only the subtraction may change the flags between the two compares. When an
    // earlier rule already let the reader test the subtraction's own flags, as a `cmovs` of
    // a counted `if` does, the subtraction is the zero compare.
    // A float compare is left alone: an unordered pair gives the sign -1, which no single
    // condition of the flags reproduces for equality.
    bool tryFoldThreeWaySignTest(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        using MicroOptimizationLimits::InstructionCombineCompare::K_MAX_THREE_WAY_WINDOW;

        if (!ctx.ssa || ctx.isClaimed(cmpRef))
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp)
            return false;

        // The flags are tested by a zero compare of the sign or, once a rule reused them, by the
        // subtraction itself, whose result then has no reader.
        const bool                 anchoredOnSub = cmpInst.op == MicroInstrOpcode::OpBinaryRegReg;
        MicroSsaState::ReachingDef subDef;
        if (anchoredOnSub)
        {
            uint32_t valueId = 0;
            if (cmp[3].microOp != MicroOp::Subtract || !cmp[0].reg.isVirtualInt() || !ctx.ssa->defValue(cmp[0].reg, cmpRef, valueId) ||
                ctx.ssa->transitiveInstructionUseCount(valueId, 1) != 0)
                return false;
            subDef.valueId = valueId;
            subDef.instRef = cmpRef;
            subDef.inst    = const_cast<MicroInstr*>(&cmpInst);
        }
        else
        {
            if (!cmp[0].reg.isVirtualInt() || cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0)
                return false;
            subDef = ctx.ssa->reachingDef(cmp[0].reg, cmpRef);
        }

        // r = g; r -= l, at a width the zero compare does not exceed.
        const MicroReg sign = cmp[0].reg;
        if (!subDef.valid() || subDef.isPhi || !subDef.inst || subDef.inst->op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        const MicroInstrOperand* subOps = subDef.inst->ops(*ctx.operands);
        if (!subOps || subOps[3].microOp != MicroOp::Subtract || subOps[0].reg != sign || !subOps[1].reg.isVirtualInt() || subOps[1].reg == sign)
            return false;
        if (getNumBits(subOps[2].opBits) < 8)
            return false;
        if (!anchoredOnSub && (getNumBits(cmp[1].opBits) > getNumBits(subOps[2].opBits) || !valueHasSingleUse(*ctx.ssa, sign, subDef.instRef)))
            return false;

        const MicroSsaState::ReachingDef copyDef = ctx.ssa->reachingDef(sign, subDef.instRef);
        if (!copyDef.valid() || copyDef.isPhi || !copyDef.inst || copyDef.inst->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* copyOps = copyDef.inst->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != sign || !copyOps[1].reg.isVirtualInt() || getNumBits(copyOps[2].opBits) < getNumBits(subOps[2].opBits))
            return false;

        MicroInstrRef greaterZext, greaterSet, lessZext, lessSet;
        MicroCond     greaterCond, lessCond;
        if (!widenedSetcc(ctx, copyOps[1].reg, copyDef.instRef, greaterZext, greaterSet, greaterCond))
            return false;
        if (!widenedSetcc(ctx, subOps[1].reg, subDef.instRef, lessZext, lessSet, lessCond))
            return false;

        // A compare whose operands were exchanged builds the sign from the mirrored pair.
        bool isUnsigned = false;
        bool mirrored   = false;
        if (greaterCond == MicroCond::Above && lessCond == MicroCond::Below)
            isUnsigned = true;
        else if (greaterCond == MicroCond::Below && lessCond == MicroCond::Above)
            isUnsigned = mirrored = true;
        else if (greaterCond == MicroCond::Less && lessCond == MicroCond::Greater)
            mirrored = true;
        else if (greaterCond != MicroCond::Greater || lessCond != MicroCond::Less)
            return false;

        // The single reader of the tested flags: the next instruction that reads flags, with
        // nothing before it that changes them or transfers control.
        MicroStorage::Iterator readerIt{ctx.storage, cmpRef};
        ++readerIt;
        for (uint32_t step = 0; step < K_MAX_THREE_WAY_WINDOW && readerIt.current.isValid(); ++step, ++readerIt)
        {
            const MicroInstr&        inst = *readerIt;
            const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
            if (MicroPassHelpers::instructionActuallyUsesCpuFlags(inst, ops))
                break;
            if (isControlOrCall(inst) || MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops))
                return false;
        }
        const MicroInstrRef readerRef = readerIt.current;
        if (!readerRef.isValid() || ctx.isClaimed(readerRef) || ctx.isRelocated(readerRef))
            return false;
        const MicroInstr* reader = &*readerIt;
        if (!MicroPassHelpers::instructionActuallyUsesCpuFlags(*reader, reader->ops(*ctx.operands)))
            return false;
        const MicroInstrOperand* readerOps = nullptr;
        uint32_t                 condIndex = 0;
        if (reader->op == MicroInstrOpcode::JumpCond)
            condIndex = 0;
        else if (reader->op == MicroInstrOpcode::SetCondReg)
            condIndex = 1;
        else if (reader->op == MicroInstrOpcode::LoadCondRegReg)
            condIndex = 2;
        else
            return false;
        readerOps = reader->ops(*ctx.operands);
        if (!readerOps)
            return false;
        const MicroCond folded = threeWaySignCondition(readerOps[condIndex].cpuCond, isUnsigned, mirrored);
        if (folded == MicroCond::Unconditional || !ctx.areCpuFlagsDeadAfter(readerRef))
            return false;

        // Every value of the sign has its one reader in the chain, so the chain goes with the
        // zero compare.
        const MicroInstrRef chain[] = {lessSet, lessZext, greaterSet, greaterZext, copyDef.instRef, subDef.instRef};
        for (const MicroInstrRef ref : chain)
        {
            const MicroInstrOperand* ops = ctx.operandsFor(ref);
            if (!ops || ctx.isRelocated(ref) || (ref != subDef.instRef && !valueHasSingleUse(*ctx.ssa, ops[0].reg, ref)))
                return false;
        }

        // Walk back from the zero compare to the compare whose flags both setcc read. Nothing
        // in between transfers control, and the subtraction is the only instruction there that
        // changes the flags: once the chain is gone, the reader sees that compare's flags.
        MicroInstrRef origin     = MicroInstrRef::invalid();
        bool          sawLess    = false;
        bool          sawGreater = false;
        auto          walkIt     = MicroStorage::Iterator{ctx.storage, cmpRef};
        --walkIt;
        for (uint32_t step = 0; step < K_MAX_THREE_WAY_WINDOW && walkIt.current.isValid(); ++step, --walkIt)
        {
            const MicroInstr&        inst = *walkIt;
            const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
            if (sawLess && sawGreater)
            {
                origin = walkIt.current;
                break;
            }
            if (isControlOrCall(inst))
                return false;
            if (walkIt.current == lessSet)
                sawLess = true;
            else if (walkIt.current == greaterSet)
                sawGreater = true;
            else if (walkIt.current != subDef.instRef && MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops))
                return false;
        }
        if (!origin.isValid())
            return false;
        const MicroInstr* originInst = ctx.storage->ptr(origin);
        if (!originInst || !isIntegerCompareOpcode(originInst->op))
            return false;

        if (anchoredOnSub ? !ctx.claimAll({readerRef, lessSet, lessZext, greaterSet, greaterZext, copyDef.instRef, subDef.instRef})
                          : !ctx.claimAll({cmpRef, readerRef, lessSet, lessZext, greaterSet, greaterZext, copyDef.instRef, subDef.instRef}))
            return false;

        for (const MicroInstrRef ref : chain)
            ctx.emitErase(ref);
        if (!anchoredOnSub)
            ctx.emitErase(cmpRef);

        MicroInstrOperand newReaderOps[Action::K_MAX_OPS];
        for (uint32_t idx = 0; idx < reader->numOperands; ++idx)
            newReaderOps[idx] = readerOps[idx];
        newReaderOps[condIndex].cpuCond = folded;
        ctx.emitRewrite(readerRef, reader->op, std::span(newReaderOps, reader->numOperands));
        return true;
    }

    // `t = x & m; t == m` for a single-bit m is `t != 0`: the masked value is either zero or m.
    // `(x & 1) == 1` is written that way, and the zero compare then becomes a test of x:
    //
    //     and t, m                    and t, m
    //     cmp t, m          ->        cmp t, 0
    //     je  L                       jne L
    //
    // Every reader of the flags must ask only for equality, and takes the opposite condition.
    bool tryNormalizeSingleBitMaskCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (!ctx.ssa || ctx.isClaimed(cmpRef))
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isVirtualInt() || cmp[2].hasWideImmediateValue())
            return false;
        const MicroOpBits cmpBits = cmp[1].opBits;
        const uint64_t    bit     = cmp[2].valueU64 & getBitsMask(cmpBits);
        if (!bit || (bit & (bit - 1)) != 0)
            return false;

        const MicroSsaState::ReachingDef mask = ctx.ssa->reachingDef(cmp[0].reg, cmpRef);
        if (!mask.valid() || mask.isPhi || !mask.inst || mask.inst->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        const MicroInstrOperand* andOps = mask.inst->ops(*ctx.operands);
        if (!andOps || andOps[0].reg != cmp[0].reg || andOps[2].microOp != MicroOp::And || andOps[3].hasWideImmediateValue())
            return false;
        // The and must leave nothing but that bit in the compared width.
        if ((andOps[3].valueU64 & getBitsMask(andOps[1].opBits) & getBitsMask(cmpBits)) != bit)
            return false;
        // A wider compare also reads the bits above the and, which only a 32-bit and clears.
        if (getNumBits(cmpBits) > getNumBits(andOps[1].opBits) && andOps[1].opBits != MicroOpBits::B32)
            return false;

        SmallVector<FlagConsumer, 4> readers;
        if (!collectInvertedEqualityReaders(readers, ctx, cmpRef))
            return false;

        SmallVector<MicroInstrRef, 5> refs;
        refs.push_back(cmpRef);
        for (const FlagConsumer& reader : readers)
            refs.push_back(reader.ref);
        if (!ctx.claimAll(refs.span()))
            return false;

        MicroInstrOperand newOps[3];
        newOps[0] = cmp[0];
        newOps[1] = cmp[1];
        newOps[2].setImmediateValue(ApInt(0, getNumBits(cmpBits)));
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegImm, newOps);
        emitSwappedFlagConsumers(ctx, readers.span());
        return true;
    }

    // `t &= m; cmp t, 0` with nothing else reading the mask is `test t, m`. The test sets
    // every flag the compare does: zero and parity from the same bits, carry and overflow
    // clear, and the sign from the top bit of the narrower width, which the mask leaves clear
    // when the compare is the wider one. Testing the value the mask read, rather than a masked
    // copy, takes the and off the chain that feeds a conditional move.
    bool tryFoldMaskCompareIntoTest(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (!ctx.ssa || ctx.isClaimed(cmpRef))
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isVirtualInt() || cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0)
            return false;
        const MicroReg    masked  = cmp[0].reg;
        const MicroOpBits cmpBits = cmp[1].opBits;

        const MicroSsaState::ReachingDef mask = ctx.ssa->reachingDef(masked, cmpRef);
        if (!mask.valid() || mask.isPhi || !mask.inst || mask.inst->op != MicroInstrOpcode::OpBinaryRegImm || ctx.isClaimed(mask.instRef))
            return false;
        const MicroInstrOperand* andOps = mask.inst->ops(*ctx.operands);
        if (!andOps || andOps[0].reg != masked || andOps[2].microOp != MicroOp::And || andOps[3].hasWideImmediateValue())
            return false;
        const MicroOpBits andBits = andOps[1].opBits;
        if (andBits != MicroOpBits::B32 && andBits != MicroOpBits::B64)
            return false;

        const MicroOpBits testBits = getNumBits(cmpBits) < getNumBits(andBits) ? cmpBits : andBits;
        const uint64_t    imm      = andOps[3].valueU64 & getBitsMask(testBits);
        if (!imm)
            return false;
        if (getNumBits(cmpBits) > getNumBits(andBits) && (imm >> (getNumBits(testBits) - 1)) & 1)
            return false;
        if (testBits == MicroOpBits::B64 && !X64Immediate::canEncodeSigned32(imm))
            return false;

        // The compare is the one instruction reading the mask; a merge that nothing reads may
        // still name it.
        const auto* maskValue = ctx.ssa->valueInfo(mask.valueId);
        if (!maskValue || ctx.ssa->transitiveInstructionUseCount(mask.valueId, 2) != 1 ||
            std::ranges::none_of(maskValue->uses, [&](const auto& use) { return !use.isPhi() && use.instRef == cmpRef; }))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(mask.instRef))
            return false;

        // The value the mask read: the source of a copy into the masked register when that
        // source still holds it at the compare, else the register itself once the and is gone.
        MicroReg                         tested = masked;
        const MicroSsaState::ReachingDef input  = ctx.ssa->reachingDef(masked, mask.instRef);
        if (input.valid() && !input.isPhi && input.inst && input.inst->op == MicroInstrOpcode::LoadRegReg)
        {
            const MicroInstrOperand* copy = input.inst->ops(*ctx.operands);
            if (copy && copy[0].reg == masked && copy[1].reg.isVirtualInt() && getNumBits(copy[2].opBits) >= getNumBits(testBits) &&
                ctx.ssa->sameValueAt(copy[1].reg, input.instRef, cmpRef))
                tested = copy[1].reg;
        }

        if (!ctx.claimAll({cmpRef, mask.instRef}))
            return false;
        MicroInstrOperand testOps[3];
        testOps[0].reg      = tested;
        testOps[1].opBits   = testBits;
        testOps[2].valueU64 = imm;
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::TestRegImm, testOps);
        ctx.emitErase(mask.instRef);
        return true;
    }

    namespace
    {
        // The conditional moves reading a low-bit test, each with the carry condition that
        // replaces its zero condition: the bit is clear exactly when the carry of a right
        // shift by one is. Any other reader, or flags still live past the last one, refuses.
        bool collectLowBitSelects(SmallVector<FlagConsumer, 4>& out, const Context& ctx, MicroInstrRef testRef)
        {
            MicroInstrRef ref = ctx.nextRef(testRef);
            for (uint32_t step = 0; step < MicroOptimizationLimits::InstructionCombineCompare::K_MAX_CARRY_READER_SCAN && ref.isValid(); ++step)
            {
                const MicroInstr&        inst  = *ctx.instruction(ref);
                const MicroInstrFlags    flags = MicroInstr::info(inst.op).flags;
                const MicroInstrOperand* ops   = inst.ops(*ctx.operands);
                if (flags.has(MicroInstrFlagsE::UsesCpuFlags) && MicroPassHelpers::instructionActuallyUsesCpuFlags(inst, ops))
                {
                    FlagConsumer consumer;
                    consumer.ref = ref;
                    if (inst.op != MicroInstrOpcode::LoadCondRegReg || !ops || ctx.isClaimed(ref) ||
                        !MicroPassHelpers::conditionOperandIndex(inst.op, consumer.condIdx))
                        return false;
                    switch (ops[consumer.condIdx].cpuCond)
                    {
                        case MicroCond::Equal:
                        case MicroCond::Zero:
                            consumer.swappedCond = MicroCond::AboveOrEqual;
                            break;
                        case MicroCond::NotEqual:
                        case MicroCond::NotZero:
                            consumer.swappedCond = MicroCond::Below;
                            break;
                        default:
                            return false;
                    }
                    out.push_back(consumer);
                }
                else if (isControlOrCall(inst) ||
                         (flags.has(MicroInstrFlagsE::DefinesCpuFlags) && MicroPassHelpers::instructionOverwritesCpuFlags(inst, ops)))
                {
                    break;
                }
                ref = ctx.nextRef(ref);
            }

            return !out.empty() && ctx.areCpuFlagsDeadAfter(out.back().ref);
        }

        // True when `tested`, as the test at `testRef` reads it, is a copy of `source` taken while
        // `source` held the value it has at `sourceReadRef`. Both then carry the same low bit.
        bool isCopyOfSameValue(const Context& ctx, MicroReg tested, MicroInstrRef testRef, MicroReg source, MicroInstrRef sourceReadRef)
        {
            if (!source.isVirtualInt() || source == tested)
                return false;
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(tested, testRef);
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadRegReg)
                return false;
            const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
            if (!ops || ops[0].reg != tested || ops[1].reg != source)
                return false;
            return ctx.ssa->sameValueAt(source, def.instRef, sourceReadRef);
        }

        // The right shift by one, between the copy `shifted = tested` and the test, that
        // can move down onto the test: nothing between them reads the flags it set or
        // touches the shifted register, and no control flow separates them.
        MicroInstrRef findCarryShift(const Context& ctx, MicroInstrRef testRef, MicroReg tested)
        {
            MicroInstrRef ref = ctx.previousRef(testRef);
            for (uint32_t step = 0; step < MicroOptimizationLimits::InstructionCombineCompare::K_MAX_CARRY_SHIFT_SCAN && ref.isValid(); ++step, ref = ctx.previousRef(ref))
            {
                const MicroInstr&        inst = *ctx.instruction(ref);
                const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
                if (isControlOrCall(inst))
                    return MicroInstrRef::invalid();
                if (MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::UsesCpuFlags) && MicroPassHelpers::instructionActuallyUsesCpuFlags(inst, ops))
                    return MicroInstrRef::invalid();
                if (inst.op != MicroInstrOpcode::OpBinaryRegImm || !ops || ctx.isClaimed(ref))
                    continue;
                const MicroReg shifted = ops[0].reg;
                if (!shifted.isVirtualInt() || shifted == tested ||
                    (ops[2].microOp != MicroOp::ShiftRight && ops[2].microOp != MicroOp::ShiftArithmeticRight) ||
                    ops[3].hasWideImmediateValue() || ops[3].valueU64 != 1)
                    continue;

                const MicroSsaState::ReachingDef copy = ctx.ssa->reachingDef(shifted, ref);
                if (!copy.valid() || copy.isPhi || !copy.inst || copy.inst->op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const MicroInstrOperand* copyOps = copy.inst->ops(*ctx.operands);
                if (!copyOps || copyOps[0].reg != shifted)
                    continue;
                // The shifted copy reads the tested value itself, or the register the tested
                // one was copied from while it still held that value: `if x & 1 ... x = x >> 1`
                // copies x once for the test and once for the shift.
                const bool sameRegister = copyOps[1].reg == tested && ctx.ssa->sameValueAt(tested, copy.instRef, testRef);
                if (!sameRegister && !isCopyOfSameValue(ctx, tested, testRef, copyOps[1].reg, copy.instRef))
                    continue;

                MicroInstrUseDef useDef;
                for (MicroInstrRef between = ctx.nextRef(ref); between != testRef; between = ctx.nextRef(between))
                {
                    ctx.instruction(between)->collectUseDef(useDef, *ctx.operands, nullptr);
                    if (std::ranges::contains(useDef.uses, shifted) || std::ranges::contains(useDef.defs, shifted))
                        return MicroInstrRef::invalid();
                }
                return ref;
            }

            return MicroInstrRef::invalid();
        }
    }

    // A right shift by one moves the low bit into the carry, so when the code already
    // halves a copy of the value, the shift answers the test of that bit:
    //
    //     t = x                        t = x
    //     shr t, 1                     ...
    //     ...                    ->    shr t, 1
    //     test x, 1                    cmovae d, t     ; bit clear: carry clear
    //     cmove d, t
    //
    // The shift moves down onto the test, which drops an instruction and ends the
    // read of `x` at the copy, so the allocator can halve `x` in place. Only conditional
    // moves read the result: a test feeding a jump fuses with it, and a shift does not.
    bool tryReuseShiftCarryForLowBitTest(Context& ctx, MicroInstrRef testRef, const MicroInstr& testInst)
    {
        if (!ctx.ssa || ctx.isClaimed(testRef))
            return false;
        const MicroInstrOperand* test = testInst.ops(*ctx.operands);
        if (!test || !test[0].reg.isVirtualInt() || test[2].hasWideImmediateValue() || test[2].valueU64 != 1)
            return false;

        SmallVector<FlagConsumer, 4> readers;
        if (!collectLowBitSelects(readers, ctx, testRef))
            return false;
        const MicroInstrRef shiftRef = findCarryShift(ctx, testRef, test[0].reg);
        if (shiftRef.isInvalid())
            return false;

        SmallVector<MicroInstrRef, 6> refs;
        refs.push_back(testRef);
        refs.push_back(shiftRef);
        for (const FlagConsumer& reader : readers)
            refs.push_back(reader.ref);
        if (!ctx.claimAll(refs.span()))
            return false;

        const MicroInstrOperand* shiftOps = ctx.operandsFor(shiftRef);
        MicroInstrOperand        moved[4];
        for (size_t i = 0; i < 4; ++i)
            moved[i] = shiftOps[i];
        ctx.emitErase(shiftRef);
        ctx.emitRewrite(testRef, MicroInstrOpcode::OpBinaryRegImm, moved);
        emitSwappedFlagConsumers(ctx, readers.span());
        return true;
    }
}

SWC_END_NAMESPACE();

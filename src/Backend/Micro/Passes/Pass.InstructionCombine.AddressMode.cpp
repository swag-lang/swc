#include "pch.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"
#include "Support/Report/Assert.h"

// Fold a constant-offset computation into a memory operand's offset:
//
//     base' = OpBinaryRegImm(base', ADD/SUB, imm)       (single-use)
//     [optionally] base' = LoadRegReg origBase           (single-use, src stable)
//     [base'] = src  or  dst = [base']
//   ->
//     [origBase + imm] = src  (or the symmetric load form)

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        struct MemLayout
        {
            uint8_t baseIdx = 0;
            uint8_t offIdx  = 0;
        };

        bool memoryLayoutFor(MemLayout& out, MicroInstrOpcode op)
        {
            switch (op)
            {
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::StoreVecMemReg:
                    out.baseIdx = 0;
                    out.offIdx  = 3;
                    return true;
                case MicroInstrOpcode::LoadRegMem:
                // The 128-bit vector pair carries the same base/offset operands as the
                // scalar one, and SIMD code is where the front end materializes an address
                // per access most often.
                case MicroInstrOpcode::LoadVecRegMem:
                case MicroInstrOpcode::VecUnaryRegMem:
                    out.baseIdx = 1;
                    out.offIdx  = 3;
                    return true;
                default:
                    return false;
            }
        }

        struct AddChain
        {
            MicroInstrRef     addRef;
            const MicroInstr* addInst = nullptr;
            MicroOp           addOp   = MicroOp::Add;
            uint64_t          addImm  = 0;
        };

        struct AddSearchContext
        {
            const MicroSsaState* ssa      = nullptr;
            MicroOperandStorage* operands = nullptr;
            MicroReg             baseReg  = MicroReg::invalid();
            MicroInstrRef        memRef   = MicroInstrRef::invalid();
        };

        bool findAdjacentAdd(AddChain& out, const AddSearchContext& ctx)
        {
            SWC_ASSERT(ctx.ssa != nullptr);
            SWC_ASSERT(ctx.operands != nullptr);

            const auto reaching = ctx.ssa->reachingDef(ctx.baseReg, ctx.memRef);
            if (!reaching.valid() || reaching.isPhi || !reaching.inst)
                return false;
            if (reaching.inst->op != MicroInstrOpcode::OpBinaryRegImm)
                return false;

            const MicroInstrOperand* addOps = reaching.inst->ops(*ctx.operands);
            if (!addOps || addOps[0].reg != ctx.baseReg)
                return false;
            if (addOps[1].opBits != MicroOpBits::B64)
                return false;

            const MicroOp addOp = addOps[2].microOp;
            if (addOp != MicroOp::Add && addOp != MicroOp::Subtract)
                return false;

            const auto* addValue = ctx.ssa->valueInfo(reaching.valueId);
            if (!addValue || addValue->uses.size() != 1)
                return false;

            out.addRef  = reaching.instRef;
            out.addInst = reaching.inst;
            out.addOp   = addOp;
            out.addImm  = addOps[3].valueU64;
            return true;
        }

        struct CopySearchContext
        {
            const MicroSsaState* ssa      = nullptr;
            MicroOperandStorage* operands = nullptr;
            MicroReg             baseReg  = MicroReg::invalid();
            MicroInstrRef        addRef   = MicroInstrRef::invalid();
            MicroInstrRef        memRef   = MicroInstrRef::invalid();
        };

        // If baseReg was just copied from another register via a single-use
        // LoadRegReg AND that source register still holds the same SSA value
        // at the memory op, return the copy's source so we can skip the copy
        // entirely. Otherwise originalReg stays as baseReg (we only erase
        // the add).
        void findEliminableCopy(MicroInstrRef& outCopyRef, MicroReg& outOriginalReg, const CopySearchContext& ctx)
        {
            SWC_ASSERT(ctx.ssa != nullptr);
            SWC_ASSERT(ctx.operands != nullptr);

            outCopyRef     = MicroInstrRef::invalid();
            outOriginalReg = ctx.baseReg;

            const auto copyReaching = ctx.ssa->reachingDef(ctx.baseReg, ctx.addRef);
            if (!copyReaching.valid() || copyReaching.isPhi || !copyReaching.inst)
                return;
            if (copyReaching.inst->op != MicroInstrOpcode::LoadRegReg)
                return;

            const MicroInstrOperand* copyOps = copyReaching.inst->ops(*ctx.operands);
            if (!copyOps || copyOps[0].reg != ctx.baseReg)
                return;

            const auto* copyValue = ctx.ssa->valueInfo(copyReaching.valueId);
            if (!copyValue || copyValue->uses.size() != 1)
                return;

            const MicroReg candidate = copyOps[1].reg;

            // Soundness: the copy's source must still hold the same SSA value
            // at the memory op, otherwise substituting it would read a newer
            // value and change semantics.
            if (!ctx.ssa->sameValueAt(candidate, copyReaching.instRef, ctx.memRef))
                return;

            outCopyRef     = copyReaching.instRef;
            outOriginalReg = candidate;
        }
    }

    // Two address values can differ only by a constant displacement. Rebase a
    // one-use indexed load on the other value when that absorbs the load's own
    // displacement. The unused address computation then dies in the next sweep.
    // An equal address is value numbering's to merge: two loads through two
    // equal addresses would otherwise trade them back and forth, one sweep
    // after the other.
    bool tryUseOffsetRelatedIndex(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;

        const MicroInstrOperand* load = inst.ops(*ctx.operands);
        if (!load || !load[2].reg.isVirtualInt() || load[0].reg == load[2].reg ||
            (load[5].valueU64 != 1 && load[5].valueU64 != 2 && load[5].valueU64 != 4 && load[5].valueU64 != 8) ||
            load[6].valueU64 > INT32_MAX)
            return false;

        const auto original = ctx.ssa->reachingDef(load[2].reg, ref);
        if (!original.valid() || original.isPhi || !original.inst || original.inst->op != MicroInstrOpcode::LoadAddrAmcRegMem ||
            ctx.ssa->transitiveInstructionUseCount(original.valueId, 2) != 1)
            return false;
        const MicroInstrOperand* address = original.inst->ops(*ctx.operands);
        if (!address || address[0].reg != load[2].reg || address[3].opBits != MicroOpBits::B64 ||
            address[4].opBits != MicroOpBits::B64 || address[6].valueU64 > INT32_MAX)
            return false;

        auto candidateIt = MicroStorage::Iterator{ctx.storage, ref};
        --candidateIt;
        for (uint32_t steps = 0; candidateIt.current.isValid() && steps < MicroOptimizationLimits::InstructionCombineAddressMode::K_MAX_RELATED_INDEX_SCAN; ++steps, --candidateIt)
        {
            const MicroInstrRef candidateRef = candidateIt.current;
            const MicroInstr*   candidate    = &*candidateIt;
            if (candidate->op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const MicroInstrOperand* other = candidate->ops(*ctx.operands);
            if (!other || !other[0].reg.isVirtualInt() || other[0].reg == load[2].reg ||
                other[0].reg == load[0].reg || other[1].reg != address[1].reg ||
                other[2].reg != address[2].reg || other[3].opBits != address[3].opBits ||
                other[4].opBits != address[4].opBits || other[5].valueU64 != address[5].valueU64 ||
                other[6].valueU64 > INT32_MAX || other[6].valueU64 == address[6].valueU64)
                continue;

            const auto available = ctx.ssa->reachingDef(other[0].reg, ref);
            if (!available.valid() || available.isPhi || available.instRef != candidateRef)
                continue;

            bool sameSources = true;
            for (const MicroReg source : {address[1].reg, address[2].reg})
            {
                if (!ctx.ssa->sameValueAt(source, original.instRef, candidateRef))
                {
                    sameSources = false;
                    break;
                }
            }
            if (!sameSources)
                continue;

            const int64_t offset = static_cast<int64_t>(load[6].valueU64) +
                                   (static_cast<int64_t>(address[6].valueU64) - static_cast<int64_t>(other[6].valueU64)) *
                                       static_cast<int64_t>(load[5].valueU64);
            if (offset < INT32_MIN || offset > INT32_MAX)
                continue;

            std::array<MicroInstrOperand, 8> rewritten;
            std::copy_n(load, rewritten.size(), rewritten.begin());
            rewritten[2].reg      = other[0].reg;
            rewritten[6].valueU64 = static_cast<uint64_t>(offset);
            if (!ctx.claimAll({ref}))
                return false;
            ctx.emitRewrite(ref, inst.op, rewritten);
            return true;
        }
        return false;
    }

    bool tryFoldMemoryAddressing(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;

        MemLayout layout;
        if (!memoryLayoutFor(layout, inst.op))
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        const MicroReg baseReg = ops[layout.baseIdx].reg;
        const uint64_t baseOff = ops[layout.offIdx].valueU64;
        if (!baseReg.isVirtual())
            return false;

        AddChain         chain;
        AddSearchContext addSearch;
        addSearch.ssa      = ctx.ssa;
        addSearch.operands = ctx.operands;
        addSearch.baseReg  = baseReg;
        addSearch.memRef   = ref;
        if (!findAdjacentAdd(chain, addSearch))
            return false;

        MicroInstrRef     copyRef;
        MicroReg          originalReg;
        CopySearchContext copySearch;
        copySearch.ssa      = ctx.ssa;
        copySearch.operands = ctx.operands;
        copySearch.baseReg  = baseReg;
        copySearch.addRef   = chain.addRef;
        copySearch.memRef   = ref;
        findEliminableCopy(copyRef, originalReg, copySearch);

        // 64-bit wrapping arithmetic matches native address behavior.
        const uint64_t newOff = (chain.addOp == MicroOp::Add) ? baseOff + chain.addImm : baseOff - chain.addImm;

        if (!ctx.claimAll({ref, chain.addRef}))
            return false;
        if (copyRef.isValid() && !ctx.claimAll({copyRef}))
            return false;

        MicroInstrOperand newMemOps[4];
        for (uint8_t i = 0; i < 4; ++i)
            newMemOps[i] = ops[i];
        newMemOps[layout.baseIdx].reg     = originalReg;
        newMemOps[layout.offIdx].valueU64 = newOff;
        ctx.emitRewrite(ref, inst.op, newMemOps);

        ctx.emitErase(chain.addRef);
        if (copyRef.isValid())
            ctx.emitErase(copyRef);
        return true;
    }

    namespace
    {
        using MicroPassHelpers::AmcLayout;
        using MicroPassHelpers::amcLayoutFor;
    }

    // Fold `lea idx2, [idx + C]` into the displacement of an indexed access:
    //
    //     LoadAddrRegMem idx2, [idx + C]
    //     ... [base + idx2*scale + d] ...
    //   ->
    //     ... [base + idx*scale + (d + C*scale)] ...
    //
    // The row[i+1] shape of every stencil loop. The lea is left in place when
    // other consumers remain; DCE sweeps it once the last one is folded.
    bool tryFoldLeaConstIntoAmcIndex(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;

        AmcLayout layout;
        if (!amcLayoutFor(layout, inst.op))
            return false;
        if (inst.numOperands > Action::K_MAX_OPS)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        const MicroReg index = ops[layout.indexIdx].reg;
        if (!index.isVirtualInt())
            return false;

        const auto reaching = ctx.ssa->reachingDef(index, ref);
        if (!reaching.valid() || reaching.isPhi || !reaching.inst)
            return false;
        if (reaching.inst->op != MicroInstrOpcode::LoadAddrRegMem)
            return false;

        // LoadAddrRegMem: [dst, base, opBits, off].
        const MicroInstrOperand* leaOps = reaching.inst->ops(*ctx.operands);
        if (!leaOps || leaOps[0].reg != index || leaOps[2].opBits != MicroOpBits::B64)
            return false;
        const MicroReg leaBase = leaOps[1].reg;
        if (!leaBase.isVirtualInt())
            return false;
        if (!ctx.ssa->sameValueAt(leaBase, reaching.instRef, ref))
            return false;

        const uint64_t mulValue = ops[layout.mulIdx].valueU64;
        const int64_t  newAdd   = static_cast<int64_t>(ops[layout.addIdx].valueU64) + static_cast<int64_t>(leaOps[3].valueU64 * mulValue);
        if (newAdd != static_cast<int64_t>(static_cast<int32_t>(newAdd)))
            return false;

        if (!ctx.claimAll({ref}))
            return false;

        SmallVector<MicroInstrOperand, 8> newOps;
        newOps.append(ops, inst.numOperands);
        newOps[layout.indexIdx].reg    = leaBase;
        newOps[layout.addIdx].valueU64 = static_cast<uint64_t>(newAdd);
        ctx.emitRewrite(ref, inst.op, {newOps.data(), newOps.size()});
        return true;
    }

    namespace
    {
        // Walks back from `reg` at `atRef` through one optional single-use 64-bit copy, and
        // reports the instruction that produced the value.
        bool resolveThroughCopy(const Context& ctx, MicroReg reg, MicroInstrRef atRef, MicroInstrRef& outCopyRef, MicroSsaState::ReachingDef& outDef)
        {
            outCopyRef = MicroInstrRef::invalid();
            outDef     = ctx.ssa->reachingDef(reg, atRef);
            if (!outDef.valid() || outDef.isPhi || !outDef.inst)
                return false;
            if (outDef.inst->op != MicroInstrOpcode::LoadRegReg)
                return true;

            const MicroInstrOperand* copyOps = outDef.inst->ops(*ctx.operands);
            if (!copyOps || copyOps[2].opBits != MicroOpBits::B64 || !copyOps[1].reg.isVirtualInt())
                return true;
            if (ctx.ssa->transitiveInstructionUseCount(outDef.valueId, 2) != 1)
                return true;

            const MicroInstrRef copyRef = outDef.instRef;
            const auto          through = ctx.ssa->reachingDef(copyOps[1].reg, copyRef);
            if (!through.valid() || through.isPhi || !through.inst)
                return false;

            outCopyRef = copyRef;
            outDef     = through;
            return true;
        }

        // Strength reduction can already have turned x * 2 into an LEA.
        // Absorb the following add without extending the critical path, including
        // 32-bit wrapping arithmetic whose result remains narrowed by the LEA.
        bool tryFoldDoubledIndexAdd(Context& ctx, const MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            for (uint32_t side = 0; side < 2; ++side)
            {
                const MicroReg scaled = ops[side].reg;
                const MicroReg base   = ops[1 - side].reg;
                auto           def    = ctx.ssa->reachingDef(scaled, ref);
                MicroInstrRef  copyRef;
                if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = def.inst->ops(*ctx.operands);
                    if (!copy || copy[2].opBits != bits || !copy[1].reg.isVirtualInt() || ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                        continue;
                    copyRef = def.instRef;
                    if (!ctx.ssa->sameValueAt(copy[1].reg, copyRef, ref))
                        continue;
                    def = ctx.ssa->reachingDef(copy[1].reg, copyRef);
                }
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadAddrAmcRegMem || ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    continue;
                const auto* address = def.inst->ops(*ctx.operands);
                if (!address || address[3].opBits != bits || address[4].opBits != MicroOpBits::B64 || address[5].valueU64 != 1 || address[6].valueU64 ||
                    address[1].reg != address[2].reg || !address[1].reg.isVirtualInt() || address[1].reg == ops[0].reg ||
                    !ctx.ssa->sameValueAt(address[1].reg, def.instRef, ref))
                    continue;
                // Keep the source live only across the optional copy, never
                // across unrelated work, calls or control-flow boundaries.
                auto next = MicroStorage::Iterator{ctx.storage, def.instRef};
                ++next;
                while (next.current.isValid() && next->op == MicroInstrOpcode::Nop)
                    ++next;
                if (copyRef.isValid() && next.current == copyRef)
                {
                    ++next;
                    while (next.current.isValid() && next->op == MicroInstrOpcode::Nop)
                        ++next;
                }
                if (next.current != ref)
                    continue;
                if (!ctx.areCpuFlagsDeadAfter(ref))
                    return false;
                if (!ctx.claimAll({ref, def.instRef, copyRef.isValid() ? copyRef : ref}))
                    continue;
                MicroInstrOperand combined[8] = {};
                combined[0]                   = ops[0];
                combined[1].reg               = base;
                combined[2]                   = address[1];
                combined[3].opBits            = bits;
                combined[4].opBits            = MicroOpBits::B64;
                combined[5].valueU64          = 2;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, combined, true);
                ctx.emitErase(def.instRef);
                if (copyRef.isValid())
                    ctx.emitErase(copyRef);
                return true;
            }
            return false;
        }

        struct ScaledIndex
        {
            MicroReg      indexReg;
            uint64_t      scale     = 0;
            MicroInstrRef shiftRef  = MicroInstrRef::invalid();
            MicroInstrRef afterCopy = MicroInstrRef::invalid();
            MicroInstrRef inCopyRef = MicroInstrRef::invalid();
        };

        // Recognizes what a subscript of a two, four or eight byte element lowers to: a copy of
        // the index, a shift of that copy, and a copy of the result into whatever the add works
        // on. Every link has to be single-use, since the fold erases all three.
        bool matchScaledIndex(ScaledIndex& out, const Context& ctx, MicroReg reg, MicroInstrRef atRef)
        {
            MicroSsaState::ReachingDef def;
            if (!resolveThroughCopy(ctx, reg, atRef, out.afterCopy, def))
                return false;
            if (def.inst->op != MicroInstrOpcode::OpBinaryRegImm)
                return false;

            const MicroInstrOperand* shiftOps = def.inst->ops(*ctx.operands);
            if (!shiftOps || shiftOps[1].opBits != MicroOpBits::B64 || shiftOps[2].microOp != MicroOp::ShiftLeft)
                return false;
            if (shiftOps[3].hasWideImmediateValue())
                return false;

            const uint64_t shiftAmount = shiftOps[3].valueU64;
            if (shiftAmount < 1 || shiftAmount > 3)
                return false;
            if (ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;

            // The shift is two-address, so the value it scales arrives through its own copy.
            const auto shifted = ctx.ssa->reachingDef(shiftOps[0].reg, def.instRef);
            if (!shifted.valid() || shifted.isPhi || !shifted.inst || shifted.inst->op != MicroInstrOpcode::LoadRegReg)
                return false;

            const MicroInstrOperand* inOps = shifted.inst->ops(*ctx.operands);
            if (!inOps || inOps[2].opBits != MicroOpBits::B64 || !inOps[1].reg.isVirtualInt())
                return false;
            if (ctx.ssa->transitiveInstructionUseCount(shifted.valueId, 2) != 1)
                return false;
            if (!ctx.ssa->sameValueAt(inOps[1].reg, shifted.instRef, atRef))
                return false;

            out.indexReg  = inOps[1].reg;
            out.scale     = 1ull << shiftAmount;
            out.shiftRef  = def.instRef;
            out.inCopyRef = shifted.instRef;
            return true;
        }
    }

    // Fold a scaling shift and the add that follows it into one address:
    //
    //     idx2 = index; idx2 <<= K; sum = idx2; sum += base
    //   ->
    //     sum = &[base + index * (1 << K)]
    //
    // The shape every subscript of a two, four or eight byte element lowers to. Left alone it
    // is four instructions and three dependent steps in front of the load that wants the
    // address, where the machine has one instruction that does all of it.
    bool tryFoldShiftAddIntoScaledAddress(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].microOp != MicroOp::Add)
            return false;

        const MicroReg dst = ops[0].reg;
        const MicroReg src = ops[1].reg;
        if (!dst.isVirtualInt() || !src.isVirtualInt() || dst == src)
            return false;

        if (tryFoldDoubledIndexAdd(ctx, ref, ops))
            return true;
        if (ops[2].opBits != MicroOpBits::B64)
            return false;

        // Either operand can be the scaled one; the other is the base.
        for (uint32_t attempt = 0; attempt < 2; ++attempt)
        {
            const MicroReg scaledReg = attempt == 0 ? src : dst;
            const MicroReg baseReg   = attempt == 0 ? dst : src;

            ScaledIndex scaled;
            if (!matchScaledIndex(scaled, ctx, scaledReg, ref))
                continue;
            if (scaled.indexReg == dst || scaled.indexReg == baseReg)
                continue;

            if (!ctx.claimAll({ref, scaled.shiftRef, scaled.inCopyRef}))
                continue;
            if (scaled.afterCopy.isValid() && !ctx.claimAll({scaled.afterCopy}))
                continue;

            MicroInstrOperand newOps[8] = {};
            newOps[0].reg               = dst;
            newOps[1].reg               = baseReg;
            newOps[2].reg               = scaled.indexReg;
            newOps[3].opBits            = MicroOpBits::B64;
            newOps[4].opBits            = MicroOpBits::B64;
            newOps[5].valueU64          = scaled.scale;
            newOps[6].valueU64          = 0;
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{newOps, 8}, true);
            ctx.emitErase(scaled.shiftRef);
            ctx.emitErase(scaled.inCopyRef);
            if (scaled.afterCopy.isValid())
                ctx.emitErase(scaled.afterCopy);
            return true;
        }

        return false;
    }

    // Split x * (K << S) + y into x * K and &[y + product * (1 << S)].
    // For K in {3,5,9}, both operations become LEAs instead of a multiply
    // followed by an add, shortening the dependency chain of decimal parsers.
    bool tryFoldMultiplyAddIntoScaledAddress(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[2].opBits != MicroOpBits::B64 || ops[3].microOp != MicroOp::Add)
            return false;
        const MicroReg dst = ops[0].reg;
        const MicroReg src = ops[1].reg;
        if (!dst.isVirtualInt() || !src.isVirtualInt() || dst == src)
            return false;

        for (uint32_t attempt = 0; attempt < 2; ++attempt)
        {
            const MicroReg             scaledReg = attempt == 0 ? src : dst;
            const MicroReg             baseReg   = attempt == 0 ? dst : src;
            MicroInstrRef              copyRef;
            MicroSsaState::ReachingDef def;
            if (!resolveThroughCopy(ctx, scaledReg, ref, copyRef, def) || def.inst->op != MicroInstrOpcode::OpBinaryRegImm)
                continue;

            const MicroInstrOperand* mulOps = def.inst->ops(*ctx.operands);
            if (!mulOps || mulOps[1].opBits != MicroOpBits::B64 || mulOps[3].hasWideImmediateValue())
                continue;
            if (mulOps[2].microOp != MicroOp::MultiplySigned && mulOps[2].microOp != MicroOp::MultiplyUnsigned)
                continue;

            const uint64_t multiplier = mulOps[3].valueU64;
            uint64_t       factor     = 0;
            uint64_t       scale      = 0;
            for (const uint64_t candidate : {2ull, 4ull, 8ull})
            {
                if (multiplier % candidate)
                    continue;
                const uint64_t quotient = multiplier / candidate;
                if (quotient == 3 || quotient == 5 || quotient == 9)
                {
                    factor = quotient;
                    scale  = candidate;
                    break;
                }
            }
            if (!scale)
                continue;

            const MicroReg product = mulOps[0].reg;
            if (!product.isVirtualInt() || product == baseReg || ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                continue;
            // Removing the copy makes the address read the product directly.
            // Its register must still hold that definition at the add.
            if (copyRef.isValid() && !ctx.ssa->sameValueAt(product, copyRef, ref))
                continue;
            // Asked only once an operand is a product the address absorbs: the answer
            // scans past the add, and does not depend on which operand that is.
            if (!ctx.areCpuFlagsDeadAfter(ref))
                return false;
            if (!ctx.areCpuFlagsDeadAfter(def.instRef))
                continue;
            if (copyRef.isValid() ? !ctx.claimAll({ref, def.instRef, copyRef}) : !ctx.claimAll({ref, def.instRef}))
                continue;

            MicroInstrOperand reducedMul[4];
            std::copy_n(mulOps, 4, reducedMul);
            reducedMul[3].valueU64 = factor;
            ctx.emitRewrite(def.instRef, MicroInstrOpcode::OpBinaryRegImm, reducedMul);

            MicroInstrOperand address[8] = {};
            address[0].reg               = dst;
            address[1].reg               = baseReg;
            address[2].reg               = product;
            address[3].opBits            = MicroOpBits::B64;
            address[4].opBits            = MicroOpBits::B64;
            address[5].valueU64          = scale;
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{address, 8}, true);
            if (copyRef.isValid())
                ctx.emitErase(copyRef);
            return true;
        }

        return false;
    }

    namespace
    {
        // What an index is before the constant it adds: a register (`index = &[a + C]`,
        // `index = a; index += C`) or an address with no displacement of its own
        // (`index = &[a + b*s + C]`).
        struct IndexPeel
        {
            MicroReg          source          = MicroReg::invalid();
            MicroInstrOperand address[8]      = {};
            uint32_t          addressOperands = 0;
            uint64_t          displacement    = 0;
        };

        // Peels the constant `index` adds at `at` into `displacement`, where the index is
        // scaled by `multiplier`, when the registers it adds still hold their values at `at`
        // and the moved displacement still fits.
        bool peelIndexConstant(IndexPeel& out, Context& ctx, const MicroReg index, const MicroInstrRef at, const uint64_t multiplier, const uint64_t displacement)
        {
            const auto def = ctx.ssa->reachingDef(index, at);
            if (!def.valid() || def.isPhi || !def.inst)
                return false;
            const MicroInstrOperand* defOps = def.inst->ops(*ctx.operands);
            if (!defOps)
                return false;

            const auto moveBy = [&](const uint64_t constant, const bool subtract) {
                if (!constant || static_cast<int64_t>(constant) != static_cast<int32_t>(constant))
                    return false;
                const uint64_t delta = constant * multiplier;
                const int64_t  moved = static_cast<int64_t>(subtract ? displacement - delta : displacement + delta);
                if (moved != static_cast<int32_t>(moved))
                    return false;
                out.displacement = static_cast<uint64_t>(moved);
                return true;
            };

            switch (def.inst->op)
            {
                case MicroInstrOpcode::LoadAddrRegMem:
                    if (defOps[2].opBits != MicroOpBits::B64 || !defOps[1].reg.isVirtualInt() || !ctx.ssa->sameValueAt(defOps[1].reg, def.instRef, at))
                        return false;
                    if (!moveBy(defOps[3].valueU64, false))
                        return false;
                    out.source = defOps[1].reg;
                    return true;

                case MicroInstrOpcode::OpBinaryRegImm:
                {
                    if (defOps[0].reg != index || defOps[1].opBits != MicroOpBits::B64 || defOps[3].hasWideImmediateValue() ||
                        (defOps[2].microOp != MicroOp::Add && defOps[2].microOp != MicroOp::Subtract))
                        return false;
                    const auto copy = ctx.ssa->reachingDef(index, def.instRef);
                    if (!copy.valid() || copy.isPhi || !copy.inst || copy.inst->op != MicroInstrOpcode::LoadRegReg)
                        return false;
                    const MicroInstrOperand* copyOps = copy.inst->ops(*ctx.operands);
                    if (!copyOps || copyOps[0].reg != index || !copyOps[1].reg.isVirtualInt() || copyOps[2].opBits != MicroOpBits::B64 ||
                        !ctx.ssa->sameValueAt(copyOps[1].reg, copy.instRef, at))
                        return false;
                    if (!moveBy(defOps[3].valueU64, defOps[2].microOp == MicroOp::Subtract))
                        return false;
                    out.source = copyOps[1].reg;
                    return true;
                }

                case MicroInstrOpcode::LoadAddrAmcRegMem:
                    if (def.inst->numOperands > 8 || defOps[3].opBits != MicroOpBits::B64 || defOps[4].opBits != MicroOpBits::B64 ||
                        !defOps[1].reg.isVirtualInt() || !defOps[2].reg.isVirtualInt() ||
                        !ctx.ssa->sameValueAt(defOps[1].reg, def.instRef, at) || !ctx.ssa->sameValueAt(defOps[2].reg, def.instRef, at))
                        return false;
                    if (!moveBy(defOps[6].valueU64, false))
                        return false;
                    for (uint32_t i = 0; i < def.inst->numOperands; ++i)
                        out.address[i] = defOps[i];
                    out.address[6].valueU64 = 0;
                    out.addressOperands     = def.inst->numOperands;
                    return true;

                default:
                    return false;
            }
        }
    }

    // An address whose index scales by a power of two past eight - the element of an array
    // of 16-byte vectors or structs - has no machine form. Scale the index up to the last
    // factor of eight first, in a register of its own:
    //
    //     lea A, [B + I*32 + d]    ->    X = I; X <<= 2; lea A, [B + X*8 + d]
    //
    // Left to the legalizer, each such address becomes its own copy, multiply and two adds
    // after the optimization loop, so the subscripts `a[i]`, `a[i + 1]`, ... of one loop
    // body recompute the same product once per access. Split here, the scaled index is one
    // value the numbering shares between them, and each access is one lea.
    bool trySplitWideAddressScale(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref) || inst.numOperands > Action::K_MAX_OPS)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].opBits != MicroOpBits::B64 || ops[4].opBits != MicroOpBits::B64)
            return false;

        const MicroReg index = ops[2].reg;
        const uint64_t scale = ops[5].valueU64;

        // An element of 12, 20, 24, 36 or 40 bytes: the factor of 3, 5 or 9 is one lea of its own
        // (`X = &[I + I*2]`), the rest a scale the address encodes. The field addresses of one
        // element, and the same element of every array indexed alike, then share the product `X`.
        uint64_t product = 0;
        uint64_t rest    = 0;
        for (const uint64_t candidate : {uint64_t{8}, uint64_t{4}, uint64_t{2}, uint64_t{1}})
        {
            if (scale % candidate)
                continue;
            const uint64_t factor = scale / candidate;
            if (factor == 3 || factor == 5 || factor == 9)
            {
                product = factor;
                rest    = candidate;
                break;
            }
        }
        if (index.isVirtualInt() && product)
        {
            if (!ctx.ensureAvailableVirtualIntReg())
                return false;
            if (!ctx.claimAll({ref}))
                return false;
            const MicroReg productIndex = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);

            MicroInstrOperand lea[7] = {};
            lea[0].reg               = productIndex;
            lea[1].reg               = index;
            lea[2].reg               = index;
            lea[3].opBits            = MicroOpBits::B64;
            lea[4].opBits            = MicroOpBits::B64;
            lea[5].valueU64          = product - 1;
            lea[6].valueU64          = 0;
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadAddrAmcRegMem, lea);

            MicroInstrOperand address[8] = {};
            for (uint32_t i = 0; i < inst.numOperands; ++i)
                address[i] = ops[i];
            address[2].reg      = productIndex;
            address[5].valueU64 = rest;
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{address, inst.numOperands}, true);
            return true;
        }

        if (!index.isVirtualInt() || scale <= 8 || scale > (uint64_t{1} << 30) || !std::has_single_bit(scale))
            return false;

        // The shift writes the flags, which the address computation it lands in front of
        // does not; they must hold nothing a later instruction reads.
        if (!ctx.areCpuFlagsDeadAfter(ref))
            return false;

        if (!ctx.ensureAvailableVirtualIntReg())
            return false;
        if (!ctx.claimAll({ref}))
            return false;
        const MicroReg scaledIndex = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);

        MicroInstrOperand copy[3] = {};
        copy[0].reg               = scaledIndex;
        copy[1].reg               = index;
        copy[2].opBits            = MicroOpBits::B64;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copy);

        MicroInstrOperand shift[4] = {};
        shift[0].reg               = scaledIndex;
        shift[1].opBits            = MicroOpBits::B64;
        shift[2].microOp           = MicroOp::ShiftLeft;
        shift[3].valueU64          = static_cast<uint64_t>(std::countr_zero(scale) - 3);
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegImm, shift);

        MicroInstrOperand address[8] = {};
        for (uint32_t i = 0; i < inst.numOperands; ++i)
            address[i] = ops[i];
        address[2].reg      = scaledIndex;
        address[5].valueU64 = 8;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{address, inst.numOperands}, true);
        return true;
    }

    // The index a wide scale was split into still carries the constant of its subscript:
    //
    //     I = a + C; X = I; X <<= k; lea A, [B + X*8 + d]
    //   ->
    //     X = a; X <<= k; lea A, [B + X*8 + d + C * 8 << k]
    //
    // so the subscripts `a[i + 1]`, `a[i + 2]`, ... of one row scale the same register and
    // the numbering keeps one of them. The constant is often still being folded when the
    // scale is split, which is why this waits for it instead of peeling at the split.
    bool tryPeelScaledIndexConstant(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref) || inst.numOperands > Action::K_MAX_OPS)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].opBits != MicroOpBits::B64 || ops[4].opBits != MicroOpBits::B64 || ops[5].valueU64 != 8)
            return false;

        const MicroReg scaled = ops[2].reg;
        if (!scaled.isVirtualInt() || scaled == ops[1].reg)
            return false;

        const auto shift = ctx.ssa->reachingDef(scaled, ref);
        if (!shift.valid() || shift.isPhi || !shift.inst || ctx.isClaimed(shift.instRef))
            return false;

        // The shift of a small scale is often already an address, `X = &[I + I]` or
        // `X = &[I*4]`: the constant of I peels the same way into either.
        if (shift.inst->op == MicroInstrOpcode::LoadAddrAmcRegMem && shift.inst->numOperands <= 8)
        {
            const MicroInstrOperand* leaOps = shift.inst->ops(*ctx.operands);
            if (!leaOps || leaOps[0].reg != scaled || leaOps[3].opBits != MicroOpBits::B64 || leaOps[4].opBits != MicroOpBits::B64 || leaOps[6].valueU64)
                return false;
            const bool     doubled = leaOps[1].reg == leaOps[2].reg && leaOps[5].valueU64 == 1;
            const bool     indexed = leaOps[1].reg.isNoBase() && (leaOps[5].valueU64 == 2 || leaOps[5].valueU64 == 4 || leaOps[5].valueU64 == 8);
            const MicroReg source  = leaOps[2].reg;
            if ((!doubled && !indexed) || !source.isVirtualInt() || source == scaled)
                return false;
            if (ctx.ssa->transitiveInstructionUseCount(shift.valueId, 2) != 1)
                return false;

            IndexPeel      peel;
            const uint64_t factor = doubled ? 2 : leaOps[5].valueU64;
            if (!peelIndexConstant(peel, ctx, source, shift.instRef, factor * 8, ops[6].valueU64))
                return false;

            // A source that was itself an indexed address keeps its sum, without the
            // constant, in a register of its own: the numbering finds it equal to the
            // other subscripts' sums.
            MicroReg base = peel.source;
            if (!base.isValid())
            {
                if (!ctx.ensureAvailableVirtualIntReg())
                    return false;
            }
            if (!ctx.claimAll({ref, shift.instRef}))
                return false;
            if (!base.isValid())
            {
                base                = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
                peel.address[0].reg = base;
                ctx.emitInsertBefore(shift.instRef, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{peel.address, peel.addressOperands});
            }

            MicroInstrOperand newLea[8] = {};
            for (uint32_t i = 0; i < shift.inst->numOperands; ++i)
                newLea[i] = leaOps[i];
            if (doubled)
                newLea[1].reg = base;
            newLea[2].reg = base;
            ctx.emitRewrite(shift.instRef, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{newLea, shift.inst->numOperands}, true);

            MicroInstrOperand address[8] = {};
            for (uint32_t i = 0; i < inst.numOperands; ++i)
                address[i] = ops[i];
            address[6].valueU64 = peel.displacement;
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{address, inst.numOperands}, true);
            return true;
        }

        if (shift.inst->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        const MicroInstrOperand* shiftOps = shift.inst->ops(*ctx.operands);
        if (!shiftOps || shiftOps[0].reg != scaled || shiftOps[1].opBits != MicroOpBits::B64 || shiftOps[2].microOp != MicroOp::ShiftLeft ||
            shiftOps[3].valueU64 == 0 || shiftOps[3].valueU64 > 27)
            return false;
        if (ctx.ssa->transitiveInstructionUseCount(shift.valueId, 2) != 1)
            return false;

        const auto copy = ctx.ssa->reachingDef(scaled, shift.instRef);
        if (!copy.valid() || copy.isPhi || !copy.inst || copy.inst->op != MicroInstrOpcode::LoadRegReg || ctx.isClaimed(copy.instRef))
            return false;
        const MicroInstrOperand* copyOps = copy.inst->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != scaled || copyOps[2].opBits != MicroOpBits::B64 || !copyOps[1].reg.isVirtualInt())
            return false;

        IndexPeel peel;
        if (!peelIndexConstant(peel, ctx, copyOps[1].reg, copy.instRef, uint64_t{8} << shiftOps[3].valueU64, ops[6].valueU64))
            return false;
        if (!ctx.claimAll({ref, copy.instRef}))
            return false;

        if (peel.source.isValid())
        {
            MicroInstrOperand newCopy[3] = {};
            newCopy[0].reg               = scaled;
            newCopy[1].reg               = peel.source;
            newCopy[2].opBits            = MicroOpBits::B64;
            ctx.emitRewrite(copy.instRef, MicroInstrOpcode::LoadRegReg, newCopy);
        }
        else
        {
            peel.address[0].reg = scaled;
            ctx.emitRewrite(copy.instRef, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{peel.address, peel.addressOperands}, true);
        }

        MicroInstrOperand address[8] = {};
        for (uint32_t i = 0; i < inst.numOperands; ++i)
            address[i] = ops[i];
        address[6].valueU64 = peel.displacement;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{address, inst.numOperands}, true);
        return true;
    }

    // A constant that an address's single-use base or index carries moves into the address's
    // own displacement:
    //
    //     I = &[a + b*s + C]; A = &[B + I*k + d]    ->    I = &[a + b*s]; A = &[B + I*k + d + C*k]
    //
    // Subscripts `row[j + 1]`, `row[j + 2]`, ... then compute one index and differ only by
    // their displacements, which is what lets the numbering keep a single copy of it.
    bool tryFoldAddressOperandConstant(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref) || inst.numOperands > Action::K_MAX_OPS)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].opBits != MicroOpBits::B64 || ops[4].opBits != MicroOpBits::B64 || ops[1].reg == ops[2].reg)
            return false;

        for (uint32_t side = 0; side < 2; ++side)
        {
            const MicroReg reg        = side == 0 ? ops[2].reg : ops[1].reg;
            const uint64_t multiplier = side == 0 ? ops[5].valueU64 : 1;
            if (!reg.isVirtualInt() || reg == ops[0].reg)
                continue;

            const auto def = ctx.ssa->reachingDef(reg, ref);
            if (!def.valid() || def.isPhi || !def.inst || ctx.isClaimed(def.instRef) || def.inst->numOperands > Action::K_MAX_OPS)
                continue;
            const MicroInstrOperand* defOps = def.inst->ops(*ctx.operands);
            if (!defOps || defOps[0].reg != reg)
                continue;

            uint64_t constant = 0;
            if (def.inst->op == MicroInstrOpcode::LoadAddrAmcRegMem)
            {
                if (defOps[3].opBits != MicroOpBits::B64 || defOps[4].opBits != MicroOpBits::B64 || defOps[1].reg == reg || defOps[2].reg == reg)
                    continue;
                constant = defOps[6].valueU64;
            }
            else if (def.inst->op == MicroInstrOpcode::LoadAddrRegMem && side == 1)
            {
                if (defOps[2].opBits != MicroOpBits::B64 || !defOps[1].reg.isVirtualInt() || defOps[1].reg == reg)
                    continue;
                // The address stays inside the object its base points at, and its displacement
                // may carry a constant moved out of the index. A frame address displaced from
                // its own base can point at another frame object than that base.
                if (isFrameDerivedAddress(ctx, defOps[1].reg, def.instRef))
                    continue;
                constant = defOps[3].valueU64;
            }
            else
                continue;

            if (!constant || static_cast<int64_t>(constant) != static_cast<int32_t>(constant))
                continue;
            const int64_t moved = static_cast<int64_t>(ops[6].valueU64 + constant * multiplier);
            if (moved != static_cast<int32_t>(moved))
                continue;
            // Only an address with an encodable displacement can consume this SSA query.
            if (ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                continue;
            if (!ctx.claimAll({ref, def.instRef}))
                return false;

            if (def.inst->op == MicroInstrOpcode::LoadAddrAmcRegMem)
            {
                MicroInstrOperand newDef[8] = {};
                for (uint32_t i = 0; i < def.inst->numOperands; ++i)
                    newDef[i] = defOps[i];
                newDef[6].valueU64 = 0;
                ctx.emitRewrite(def.instRef, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{newDef, def.inst->numOperands}, true);
            }
            else
            {
                MicroInstrOperand copy[3] = {};
                copy[0].reg               = reg;
                copy[1].reg               = defOps[1].reg;
                copy[2].opBits            = MicroOpBits::B64;
                ctx.emitRewrite(def.instRef, MicroInstrOpcode::LoadRegReg, copy);
            }

            MicroInstrOperand address[8] = {};
            for (uint32_t i = 0; i < inst.numOperands; ++i)
                address[i] = ops[i];
            address[6].valueU64 = static_cast<uint64_t>(moved);
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{address, inst.numOperands}, true);
            return true;
        }

        return false;
    }

    namespace
    {
        bool instructionMayReadRegister(const MicroInstrDef& info)
        {
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::EncoderRegUseDef) ||
                info.special != MicroInstrRegSpecial::None)
                return true;

            for (const MicroInstrRegMode mode : info.regModes)
            {
                if (mode == MicroInstrRegMode::Use || mode == MicroInstrRegMode::UseDef)
                    return true;
            }
            return false;
        }
    }

    bool Context::allFloatReadsFit(const MicroOpBits bits)
    {
        SWC_ASSERT(ssa);
        SWC_ASSERT(bits == MicroOpBits::B32 || bits == MicroOpBits::B64);
        FloatReadFit& cached = floatReadFits[bits == MicroOpBits::B64 ? 1 : 0];
        if (cached != FloatReadFit::Unknown)
            return cached == FloatReadFit::Fits;

        // Rewrites are queued, so every candidate of this width asks the same
        // question. Cache separately by width to retain each scan's early exit.
        cached           = FloatReadFit::DoesNotFit;
        const auto view  = storage->view();
        const auto endIt = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            const MicroInstrDef& info = MicroInstr::info(it->op);
            if (!instructionMayReadRegister(info))
                continue;

            const auto* useDef = ssa->instrUseDef(it.current);
            if (!useDef)
                return false;
            const MicroInstrOperand* useOps = it->ops(*operands);
            for (const MicroReg used : useDef->uses)
            {
                if (!used.isVirtualFloat())
                    continue;
                const MicroOpBits readBits = it->op == MicroInstrOpcode::OpBinaryRegRegReg && useOps ? useOps[3].opBits : useReadBits(*it, useOps, used);
                if (readBits == MicroOpBits::Zero || getNumBytes(readBits) > getNumBytes(bits))
                    return false;
            }
        }
        cached = FloatReadFit::Fits;
        return true;
    }

    // A pure result copied straight into an accumulator can define that
    // accumulator itself. Indexed addresses, three-operand arithmetic and
    // scalar square roots read their explicit inputs before writing the destination.
    bool tryFoldPureResultCopy(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;
        const bool sqrt = inst.op == MicroInstrOpcode::OpBinaryRegReg;
        if (sqrt && ops[3].microOp != MicroOp::FloatSqrt)
            return false;
        const bool        address = inst.op == MicroInstrOpcode::LoadAddrAmcRegMem;
        const MicroOpBits bits    = ops[sqrt ? 2 : 3].opBits;
        if (address ? !ops[0].reg.isVirtualInt() : !ops[0].reg.isVirtualFloat())
            return false;
        if (bits != MicroOpBits::B64 && (address || bits != MicroOpBits::B32))
            return false;

        const MicroInstrRef copyRef = ctx.storage->findNextInstructionRef(ref);
        const MicroInstr*   copy    = copyRef.isValid() ? ctx.storage->ptr(copyRef) : nullptr;
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* copyOps = copy->ops(*ctx.operands);
        if (!copyOps || copyOps[1].reg != ops[0].reg || !copyOps[0].reg.isVirtual() ||
            !copyOps[0].reg.isSameClass(ops[0].reg) || copyOps[2].opBits != bits)
            return false;
        if (ctx.builder &&
            (ctx.builder->shouldPreserveVirtualCopy(copyOps[0].reg) || ctx.builder->shouldPreserveVirtualCopy(copyOps[1].reg)))
            return false;
        if (!valueHasSingleUse(*ctx.ssa, ops[0].reg, ref))
            return false;
        if (sqrt)
        {
            // MOVSS/MOVSD retain the copy destination's higher lanes, while
            // an out-of-place scalar square root defines them. Retarget only
            // when every floating read stays within the scalar width; unknown or
            // wider consumers keep the original copy and its preserved lanes.
            if (!ctx.allFloatReadsFit(bits))
                return false;
        }
        if (!ctx.claimAll({ref, copyRef}))
            return false;

        MicroInstrOperand rewritten[8] = {};
        std::copy_n(ops, inst.numOperands, rewritten);
        rewritten[0].reg = copyOps[0].reg;
        ctx.emitRewrite(ref, inst.op, std::span{rewritten, inst.numOperands});
        ctx.emitErase(copyRef);
        return true;
    }

    // Fold `lea addr, [base + C]` into the displacement of a plain access:
    //
    //     LoadAddrRegMem addr, [base + C]
    //     ... [addr + d] ...
    //   ->
    //     ... [base + (d + C)] ...
    //
    // The same rewrite the indexed forms get above, for the two operand shapes
    // that carry no index. It matters most where a struct field is read early
    // and written late: the read already comes out as `[base + C]` directly, so
    // the address register survives only to serve the store, and then stays live
    // across everything in between. A function pays for that twice — the value
    // holds a register its own locals wanted, and when it loses that contest it
    // is spilled and reloaded around each store.
    //
    // The lea is left in place when other consumers remain; DCE sweeps it once
    // the last one is folded.
    bool tryFoldLeaConstIntoMemBase(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;

        MemLayout layout;
        if (!memoryLayoutFor(layout, inst.op))
            return false;
        if (inst.numOperands > Action::K_MAX_OPS)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        const MicroReg base = ops[layout.baseIdx].reg;
        if (!base.isVirtualInt())
            return false;

        const auto reaching = ctx.ssa->reachingDef(base, ref);
        if (!reaching.valid() || reaching.isPhi || !reaching.inst)
            return false;
        if (reaching.inst->op != MicroInstrOpcode::LoadAddrRegMem)
            return false;

        // LoadAddrRegMem: [dst, base, opBits, off].
        const MicroInstrOperand* leaOps = reaching.inst->ops(*ctx.operands);
        if (!leaOps || leaOps[0].reg != base || leaOps[2].opBits != MicroOpBits::B64)
            return false;

        const MicroReg leaBase = leaOps[1].reg;
        if (!leaBase.isVirtualInt())
            return false;
        if (!ctx.ssa->sameValueAt(leaBase, reaching.instRef, ref))
            return false;

        const int64_t newOff = static_cast<int64_t>(ops[layout.offIdx].valueU64) + static_cast<int64_t>(leaOps[3].valueU64);
        if (newOff != static_cast<int64_t>(static_cast<int32_t>(newOff)))
            return false;

        if (!ctx.claimAll({ref}))
            return false;

        SmallVector<MicroInstrOperand, 8> newOps;
        newOps.append(ops, inst.numOperands);
        newOps[layout.baseIdx].reg     = leaBase;
        newOps[layout.offIdx].valueU64 = static_cast<uint64_t>(newOff);
        ctx.emitRewrite(ref, inst.op, {newOps.data(), newOps.size()});
        return true;
    }

    // Fold a copy and the register add that follows it into one address:
    //
    //     sum = a; sum += b
    //   ->
    //     sum = &[a + b]
    //
    // The shape of every pointer plus a runtime offset, the strided row of a
    // filter above all. The lea reads both inputs and writes neither, so the
    // allocator keeps `a` where it was, and the access the sum feeds can take
    // the whole address as its own operand. Runs after the scaled forms, which
    // recognize the shift or multiply feeding `b` and keep the scale.
    bool tryFoldCopyAddIntoAddress(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref))
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[2].opBits != MicroOpBits::B64 || ops[3].microOp != MicroOp::Add)
            return false;

        const MicroReg dst   = ops[0].reg;
        const MicroReg other = ops[1].reg;
        if (!dst.isVirtualInt() || !other.isVirtualInt() || dst == other)
            return false;

        // The value the add reads in its destination is a plain copy read
        // nowhere else, of a register still holding that value here.
        const auto copy = ctx.ssa->reachingDef(dst, ref);
        if (!copy.valid() || copy.isPhi || !copy.inst || copy.inst->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* copyOps = copy.inst->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != dst || copyOps[2].opBits != MicroOpBits::B64)
            return false;
        const MicroReg base = copyOps[1].reg;
        if (!base.isVirtualInt() || base == dst)
            return false;
        if (ctx.ssa->transitiveInstructionUseCount(copy.valueId, 2) != 1 || !ctx.ssa->sameValueAt(base, copy.instRef, ref))
            return false;

        // The sum is an address: its one reader is a memory access, or a lea,
        // that takes it as base. A value sum stays an add, where the narrowing
        // and folding rules of the value side find it.
        uint32_t sumValueId = 0;
        if (!ctx.ssa->defValue(dst, ref, sumValueId))
            return false;
        const MicroInstrRef useRef  = singleDirectInstructionUse(*ctx.ssa, sumValueId);
        const MicroInstr*   useInst = useRef.isValid() ? ctx.storage->ptr(useRef) : nullptr;
        if (!useInst)
            return false;
        const MicroInstrDef&     useInfo = MicroInstr::info(useInst->op);
        const MicroInstrOperand* useOps  = useInst->ops(*ctx.operands);
        if (!useOps || !useInfo.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) || useOps[useInfo.memBaseOperandIndex].reg != dst)
            return false;

        // An operand that is itself a copy is not settled: copy elimination
        // forwards it next sweep, and a copy of a loop-carried value, which
        // copy elimination leaves alone, is the sum the induction pass reads
        // through to carry a pointer. Either way this rule is early.
        for (const MicroReg operand : {other, base})
        {
            const auto def = ctx.ssa->reachingDef(operand, operand == base ? copy.instRef : ref);
            if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* defOps = def.inst->ops(*ctx.operands);
                if (defOps && defOps[1].reg.isVirtual())
                    return false;
            }
        }

        // An operand that is a small power-of-two product or shift of another
        // value is a scaled index, on either side of the sum: the scaled
        // forms above take it once strength reduction has made the multiply a
        // shift, and a plain lea here would cost them the scale.
        for (const MicroReg operand : {other, base})
        {
            MicroInstrRef              scaledCopyRef;
            MicroSsaState::ReachingDef scaled;
            const MicroInstrRef        atRef = operand == base ? copy.instRef : ref;
            if (!resolveThroughCopy(ctx, operand, atRef, scaledCopyRef, scaled))
                continue;
            const MicroInstrOperand* scaledOps = scaled.inst->ops(*ctx.operands);
            if (!scaledOps)
                continue;

            // The immediate form, or the register form the peephole has not
            // yet folded the immediate into.
            MicroOp  scaledOp = MicroOp::Add;
            uint64_t imm      = 0;
            bool     known    = false;
            if (scaled.inst->op == MicroInstrOpcode::OpBinaryRegImm && scaledOps[1].opBits == MicroOpBits::B64 && !scaledOps[3].hasWideImmediateValue())
            {
                scaledOp = scaledOps[2].microOp;
                imm      = scaledOps[3].valueU64;
                known    = true;
            }
            else if (scaled.inst->op == MicroInstrOpcode::OpBinaryRegReg && scaledOps[2].opBits == MicroOpBits::B64)
            {
                // The constant may be the source operand, or the value the
                // destination held before the operation, copied from a
                // literal: `t = 2; t *= stride` is how `2 * stride` lowers.
                const auto immediateOf = [&](const MicroReg reg, const MicroInstrRef atOp) -> const MicroInstrOperand* {
                    auto def = ctx.ssa->reachingDef(reg, atOp);
                    for (uint32_t depth = 0; depth < MicroOptimizationLimits::InstructionCombineAddressMode::K_MAX_STRIDE_DEF_DEPTH && def.valid() && !def.isPhi && def.inst; ++depth)
                    {
                        if (def.inst->op == MicroInstrOpcode::LoadRegImm)
                            return def.inst->ops(*ctx.operands);
                        if (def.inst->op != MicroInstrOpcode::LoadRegReg)
                            return nullptr;
                        const MicroInstrOperand* copyOps = def.inst->ops(*ctx.operands);
                        if (!copyOps)
                            return nullptr;
                        def = ctx.ssa->reachingDef(copyOps[1].reg, def.instRef);
                    }
                    return nullptr;
                };
                const MicroInstrOperand* amountOps = immediateOf(scaledOps[1].reg, scaled.instRef);
                if (!amountOps)
                    amountOps = immediateOf(scaledOps[0].reg, scaled.instRef);
                if (amountOps && !amountOps[2].hasWideImmediateValue())
                {
                    scaledOp = scaledOps[3].microOp;
                    imm      = amountOps[2].valueU64;
                    known    = true;
                }
            }
            if (!known)
                continue;

            // A power of two is a scale; three, five or nine times one is a
            // lea and a scale, which the multiply-add rule splits.
            const auto isScaledMultiplier = [](const uint64_t value) {
                for (const uint64_t scale : {2ull, 4ull, 8ull})
                {
                    if (value == scale)
                        return true;
                    if (value % scale == 0 && (value / scale == 3 || value / scale == 5 || value / scale == 9))
                        return true;
                }
                return false;
            };
            const bool multiply = scaledOp == MicroOp::MultiplySigned || scaledOp == MicroOp::MultiplyUnsigned;
            if ((multiply && isScaledMultiplier(imm)) || (scaledOp == MicroOp::ShiftLeft && imm >= 1 && imm <= 3))
                return false;
        }

        // The add wrote the flags; the lea does not.
        if (!ctx.areCpuFlagsDeadAfter(ref))
            return false;

        if (!ctx.claimAll({ref, copy.instRef}))
            return false;

        MicroInstrOperand newOps[8] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = base;
        newOps[2].reg               = other;
        newOps[3].opBits            = MicroOpBits::B64;
        newOps[4].opBits            = MicroOpBits::B64;
        newOps[5].valueU64          = 1;
        newOps[6].valueU64          = 0;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, std::span{newOps, 8}, true);
        ctx.emitErase(copy.instRef);
        return true;
    }
    // A global address used only by one memory operation can be
    // carried by that operation's RIP-relative displacement.
    bool tryFoldGlobalMemoryOp(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa || !ctx.builder)
            return false;

        const MicroInstrOperand* loadOps = inst.ops(*ctx.operands);
        if (!loadOps || !loadOps[0].reg.isVirtualInt() || loadOps[1].opBits != MicroOpBits::B64)
            return false;

        MicroRelocation* relocation = nullptr;
        for (MicroRelocation& candidate : ctx.builder->codeRelocations())
        {
            if (candidate.instructionRef != ref)
                continue;
            if (relocation)
                return false;
            relocation = &candidate;
        }
        if (!relocation || (relocation->kind != MicroRelocation::Kind::GlobalZeroAddress &&
                            relocation->kind != MicroRelocation::Kind::GlobalInitAddress))
            return false;

        uint32_t valueId = 0;
        if (!ctx.ssa->defValue(loadOps[0].reg, ref, valueId))
            return false;
        const MicroInstrRef useRef = singleDirectInstructionUse(*ctx.ssa, valueId);
        if (!useRef.isValid() || ctx.isClaimed(useRef) || ctx.isRelocated(useRef))
            return false;

        const MicroInstr*        useInst = ctx.storage->ptr(useRef);
        const MicroInstrOperand* useOps  = useInst ? useInst->ops(*ctx.operands) : nullptr;
        if (!useOps || useOps[0].reg != loadOps[0].reg)
            return false;

        const MicroOp regOp = useInst->op == MicroInstrOpcode::OpBinaryMemReg ? useOps[3].microOp : MicroOp::Compare;

        const bool regUpdate = useInst->op == MicroInstrOpcode::OpBinaryMemReg &&
                               useOps[4].valueU64 == 0 && useOps[1].reg.isAnyInt() &&
                               (regOp == MicroOp::Add || regOp == MicroOp::Subtract ||
                                regOp == MicroOp::And || regOp == MicroOp::Or || regOp == MicroOp::Xor);

        const bool regCompare = useInst->op == MicroInstrOpcode::CmpMemReg &&
                                useOps[3].valueU64 == 0 && useOps[1].reg.isAnyInt();
        if (useInst->op == MicroInstrOpcode::OpBinaryMemReg && !regUpdate)
            return false;
        const MicroOpBits valueBits = regUpdate || regCompare ? useOps[2].opBits : useOps[1].opBits;
        if (valueBits != MicroOpBits::B8 && valueBits != MicroOpBits::B16 &&
            valueBits != MicroOpBits::B32 && valueBits != MicroOpBits::B64)
            return false;

        const auto fitsMemoryImmediate = [&](const uint64_t value) {
            switch (valueBits)
            {
                case MicroOpBits::B8:
                    return value <= 0xFF;
                case MicroOpBits::B16:
                    return value <= 0xFFFF;
                case MicroOpBits::B32:
                    return value <= 0xFFFFFFFF;
                case MicroOpBits::B64:
                    return X64Immediate::canEncodeSigned32(value);
                default:
                    return false;
            }
        };
        const MicroOp updateOp = useInst->op == MicroInstrOpcode::OpBinaryMemImm ? useOps[2].microOp : MicroOp::Compare;

        const bool isShiftOrRotate = updateOp == MicroOp::ShiftLeft || updateOp == MicroOp::ShiftRight ||
                                     updateOp == MicroOp::ShiftArithmeticLeft || updateOp == MicroOp::ShiftArithmeticRight ||
                                     updateOp == MicroOp::RotateLeft || updateOp == MicroOp::RotateRight;

        const bool isArithmeticOrBitwise = updateOp == MicroOp::Add || updateOp == MicroOp::Subtract ||
                                           updateOp == MicroOp::And || updateOp == MicroOp::Or || updateOp == MicroOp::Xor;
        const bool immediateUpdate = useInst->op == MicroInstrOpcode::OpBinaryMemImm &&
                                     useOps[3].valueU64 == 0 && !useOps[4].hasWideImmediateValue() &&
                                     ((isShiftOrRotate && useOps[4].valueU64 <= 0x7F) ||
                                      (isArithmeticOrBitwise && fitsMemoryImmediate(useOps[4].valueU64)));
        const bool immediateStore = useInst->op == MicroInstrOpcode::LoadMemImm && useOps[2].valueU64 == 0 &&
                                    !useOps[3].hasWideImmediateValue() &&
                                    (useOps[1].opBits != MicroOpBits::B64 || fitsMemoryImmediate(useOps[3].valueU64));
        const bool immediateCompare = useInst->op == MicroInstrOpcode::CmpMemImm && useOps[2].valueU64 == 0 &&
                                      !useOps[3].hasWideImmediateValue() && fitsMemoryImmediate(useOps[3].valueU64);
        // A B64 store with a larger immediate expands into two memory writes;
        // one RIP displacement cannot represent both of their destinations.
        if (!regUpdate && !regCompare && !immediateUpdate && !immediateStore && !immediateCompare)
            return false;

        if (!ctx.claimAll({ref, useRef}, true))
            return false;

        MicroInstrOperand newOps[5] = {};
        const uint8_t     numOps    = regUpdate || immediateUpdate ? 5 : 4;
        for (uint8_t i = 0; i < numOps; ++i)
            newOps[i] = useOps[i];
        newOps[0].reg              = MicroReg::instructionPointer();
        relocation->instructionRef = useRef;
        relocation->form           = MicroRelocation::Form::Relative32;
        ctx.emitRewrite(useRef, useInst->op, std::span{newOps, numOps});
        ctx.emitErase(ref);
        return true;
    }

    // A global load, unary update, and store may each already use a RIP
    // displacement. Their equal relocations prove that one memory operation
    // reads and writes the same global bytes.
    bool tryFoldGlobalUnaryMemoryOp(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || !ctx.ssa || !ctx.builder)
            return false;

        const MicroInstrOperand* loadOps = loadInst.ops(*ctx.operands);
        if (!loadOps || !loadOps[0].reg.isVirtualInt() || !loadOps[1].reg.isInstructionPointer() || loadOps[3].valueU64 != 0)
            return false;

        MicroStorage::Iterator midIt{ctx.storage, loadRef};
        ++midIt;
        if (midIt == ctx.storage->view().end() || midIt->op != MicroInstrOpcode::OpUnaryReg)
            return false;
        const MicroInstrOperand* midOps = midIt->ops(*ctx.operands);
        if (!midOps || midOps[0].reg != loadOps[0].reg || midOps[1].opBits != loadOps[2].opBits ||
            (midOps[2].microOp != MicroOp::BitwiseNot && midOps[2].microOp != MicroOp::Negate))
            return false;

        MicroStorage::Iterator storeIt = midIt;
        ++storeIt;
        if (storeIt == ctx.storage->view().end() || storeIt->op != MicroInstrOpcode::LoadMemReg)
            return false;
        const MicroInstrOperand* storeOps = storeIt->ops(*ctx.operands);
        if (!storeOps || !storeOps[0].reg.isInstructionPointer() || storeOps[1].reg != loadOps[0].reg ||
            storeOps[2].opBits != loadOps[2].opBits || storeOps[3].valueU64 != 0)
            return false;

        MicroRelocation* loadReloc  = nullptr;
        MicroRelocation* storeReloc = nullptr;
        for (MicroRelocation& reloc : ctx.builder->codeRelocations())
        {
            if (reloc.instructionRef == loadRef)
            {
                if (loadReloc)
                    return false;
                loadReloc = &reloc;
            }
            else if (reloc.instructionRef == storeIt.current)
            {
                if (storeReloc)
                    return false;
                storeReloc = &reloc;
            }
        }
        if (!loadReloc || !storeReloc ||
            (loadReloc->kind != MicroRelocation::Kind::GlobalZeroAddress && loadReloc->kind != MicroRelocation::Kind::GlobalInitAddress) ||
            loadReloc->form != MicroRelocation::Form::Relative32 || storeReloc->form != MicroRelocation::Form::Relative32 ||
            !loadReloc->hasSameTarget(*storeReloc) ||
            !valueHasSingleUse(*ctx.ssa, loadOps[0].reg, loadRef) ||
            !valueHasSingleUse(*ctx.ssa, loadOps[0].reg, midIt.current) ||
            !ctx.claimAll({loadRef, midIt.current, storeIt.current}, true))
            return false;

        MicroInstrOperand newOps[4] = {};
        newOps[0].reg               = MicroReg::instructionPointer();
        newOps[1].opBits            = midOps[1].opBits;
        newOps[2].microOp           = midOps[2].microOp;
        newOps[3].valueU64          = 0;
        storeReloc->instructionRef  = midIt.current;
        loadReloc->instructionRef   = MicroInstrRef::invalid();
        ctx.emitRewrite(midIt.current, MicroInstrOpcode::OpUnaryMem, newOps, /*allocNewBlock=*/true);
        ctx.emitErase(loadRef);
        ctx.emitErase(storeIt.current);
        return true;
    }
}

SWC_END_NAMESPACE();

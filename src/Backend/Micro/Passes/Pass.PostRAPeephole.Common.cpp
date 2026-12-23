#include "pch.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOperands.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.Internal.h"

SWC_BEGIN_NAMESPACE();

namespace PostRaPeephole
{
    namespace
    {
        using MicroOptimizationLimits::PostRAPeepholeCommon::K_MAX_STORE_SCAN_WINDOW;

        bool isSelfCopyNoEffect(const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            if (inst.op != MicroInstrOpcode::LoadRegReg || !ops)
                return false;

            if (ops[0].reg != ops[1].reg)
                return false;

            // "mov eax, eax" is not a no-op on x64 because it clears the upper
            // 32 bits of the parent register. Keep those copies intact.
            if (ops[0].reg.isAnyInt() && ops[2].opBits == MicroOpBits::B32)
                return false;

            return true;
        }

        // A frame write the scan can prove lands somewhere else. Two accesses through the
        // same private frame base at disjoint byte ranges cannot alias, and the scans below
        // already stop at anything that moves that base, so stepping over such a write is
        // exact rather than optimistic. It matters because the allocator emits its spill
        // stores in runs: without this, the first neighbouring store ended every forward
        // scan and the reload it could have answered stayed in the loop.
        bool writesDisjointFrameSlot(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg baseReg, const MicroInstrOperand* storeOps)
        {
            if (!ops || !storeOps)
                return false;

            uint64_t offset = 0;
            uint64_t size   = 0;
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::StoreVecMemReg:
                    if (ops[0].reg != baseReg)
                        return false;
                    offset = ops[3].valueU64;
                    size   = getNumBytes(ops[2].opBits);
                    break;
                case MicroInstrOpcode::LoadMemImm:
                    if (ops[0].reg != baseReg)
                        return false;
                    offset = ops[2].valueU64;
                    size   = getNumBytes(ops[1].opBits);
                    break;
                default:
                    return false;
            }

            const uint64_t storeOffset = storeOps[3].valueU64;
            const uint64_t storeSize   = getNumBytes(storeOps[2].opBits);
            return offset + size <= storeOffset || storeOffset + storeSize <= offset;
        }
        bool isSameStoreLocation(const MicroInstrOperand* lhs, const MicroInstrOperand* rhs)
        {
            return lhs && rhs &&
                   lhs[0].reg == rhs[0].reg &&
                   lhs[2].opBits == rhs[2].opBits &&
                   lhs[3].valueU64 == rhs[3].valueU64;
        }
    }

    bool Context::areCpuFlagsDeadAfter(const MicroInstrRef ref) const
    {
        return MicroPassHelpers::cachedCpuFlagsDeadAfter(*this, ref);
    }

    bool Context::isRegDeadAfterCurrent(const MicroReg reg)
    {
        return isRegDeadAfter(reg, instructionIndex);
    }

    bool Context::isRegDeadAfter(const MicroReg reg, const uint32_t index)
    {
        if (!physicalLivenessReady)
        {
            physicalLivenessReady = true;
            MicroPassHelpers::computePhysicalLiveness(physicalLiveness, *passContext, MicroPassHelpers::MicroPhysLivenessMode::LiveOutOnly);
        }
        return !physicalLiveness.isLiveOut(index, reg);
    }

    bool Context::isFullyDeadAfter(const MicroInstrRef ref, const MicroReg result, const uint32_t visitLimit)
    {
        if (!builder)
            return false;
        const auto&    cfg   = builder->controlFlowGraph();
        const auto     refs  = cfg.instructionRefs();
        const uint32_t start = cfg.indexOf(ref);
        if (start == MicroControlFlowGraph::K_NO_INDEX || !isRegDeadAfter(result, start))
            return false;

        // Whole-register liveness counts narrow definitions as kills.
        // A removed write can also supply the bits those definitions retain.
        // Follow each edge until a full physical overwrite.
        SmallVector<uint32_t, K_MAX_LIVENESS_WINDOW> pending, visited;
        for (const uint32_t successor : cfg.successors(start))
            pending.push_back(successor);
        while (!pending.empty())
        {
            const uint32_t index = pending.back();
            pending.pop_back();
            if (std::ranges::find(visited, index) != visited.end())
                continue;
            if (index >= refs.size() || visited.size() == visitLimit)
                return false;
            visited.push_back(index);

            const MicroInstr* inst = instruction(refs[index]);
            if (!inst)
                return false;
            const auto touch = MicroPassHelpers::regTouch(*inst, *operands, result, encoder);
            if (touch.use)
                return false;
            if (touch.def)
            {
                const auto* ops = inst->ops(*operands);
                if (!ops || MicroPassHelpers::integerResultBits(*inst, ops) < 32)
                    return false;
                continue;
            }

            for (const uint32_t successor : cfg.successors(index))
                pending.push_back(successor);
        }
        return true;
    }

    bool Context::claimAll(std::span<const MicroInstrRef> refs)
    {
        for (const MicroInstrRef ref : refs)
            if (isClaimed(ref))
                return false;

        for (const MicroInstrRef ref : refs)
            claimed.insert(ref.get());
        return true;
    }

    bool Context::isPrivateFrameBase(const MicroReg reg) const
    {
        return reg.isValid() &&
               (reg == stackPointer || reg == framePointer || reg == localStackBase);
    }

    const MicroInstrOperand* distinctIntCopy(const Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (ctx.isClaimed(copyRef))
            return nullptr;
        const MicroInstrOperand* copy = copyInst.ops(*ctx.operands);
        if (!copy || !copy[0].reg.isInt() || !copy[1].reg.isInt() || copy[0].reg == copy[1].reg ||
            ctx.isPrivateFrameBase(copy[0].reg) || ctx.isPrivateFrameBase(copy[1].reg))
            return nullptr;
        return copy;
    }

    const MicroInstrOperand* scalarIntCopy(const Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        const MicroInstrOperand* copy = distinctIntCopy(ctx, copyRef, copyInst);
        return copy && (copy[2].opBits == MicroOpBits::B32 || copy[2].opBits == MicroOpBits::B64) ? copy : nullptr;
    }

    const MicroInstrOperand* fullIntCopy(const Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        const MicroInstrOperand* copy = distinctIntCopy(ctx, copyRef, copyInst);
        return copy && copy[2].opBits == MicroOpBits::B64 ? copy : nullptr;
    }

    bool hasConformanceIssue(const Context& ctx, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        MicroConformanceIssue issue;
        return ctx.encoder && ctx.encoder->queryConformanceIssue(issue, inst, ops);
    }

    bool hasConformanceIssue(const Context& ctx, const MicroInstr& inst, const std::span<const MicroInstrOperand> ops)
    {
        return hasConformanceIssue(ctx, inst, ops.data());
    }

    bool hasConformanceIssue(const Context& ctx, const MicroInstrOpcode op, const std::span<const MicroInstrOperand> ops)
    {
        MicroInstr inst;
        inst.op          = op;
        inst.numOperands = static_cast<uint8_t>(ops.size());
        return hasConformanceIssue(ctx, inst, ops.data());
    }

    bool isTriviallyErasableNoEffect(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        return inst.op == MicroInstrOpcode::Nop || isSelfCopyNoEffect(inst, ops);
    }

    bool isRedundantFallthroughJumpToNextLabel(const Context& ctx, MicroInstrRef ref, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::JumpCond || !ops)
            return false;

        const uint64_t targetLabel = ops[2].valueU64;
        auto           scanIt      = MicroStorage::Iterator{ctx.storage, ref};
        for (++scanIt; scanIt.current.isValid(); ++scanIt)
        {
            const MicroInstr* scanInst = &*scanIt;
            if (!scanInst)
                return false;
            if (scanInst->op == MicroInstrOpcode::Nop)
                continue;

            const MicroInstrOperand* scanOps = scanInst->ops(*ctx.operands);
            if (scanInst->op == MicroInstrOpcode::Label)
            {
                if (scanOps && scanOps[0].valueU64 == targetLabel)
                    return true;

                continue;
            }

            if (isTriviallyErasableNoEffect(*scanInst, scanOps))
                continue;

            return false;
        }

        return false;
    }

    using MicroPassHelpers::RegTouch;

    RegTouch regTouch(const Context& ctx, const MicroInstr& inst, MicroReg reg, MicroReg alsoDef = MicroReg::invalid())
    {
        return MicroPassHelpers::regTouch(inst, *ctx.operands, reg, ctx.encoder, alsoDef);
    }

    // Linear "dead after consumer" scan shared by the forwarding rules.
    // Fallthrough-jumps-to-next-label count as no-ops because a sibling pattern
    // in this same pass erases them.
    bool regIsDeadAfter(const Context& ctx, const MicroInstrRef fromRef, const MicroReg reg, const MicroOpBits materializedBits)
    {
        auto scanIt = MicroStorage::Iterator{ctx.storage, fromRef};
        ++scanIt;
        for (int step = 0; step < K_MAX_LIVENESS_WINDOW && scanIt.current.isValid(); ++step, ++scanIt)
        {
            const MicroInstrRef cur  = scanIt.current;
            const MicroInstr*   inst = &*scanIt;
            if (!inst)
                return false;

            const MicroInstrOperand* ops   = inst->ops(*ctx.operands);
            const RegTouch           touch = regTouch(ctx, *inst, reg);
            if (touch.use)
                return false;
            if (touch.def)
            {
                if (!reg.isAnyInt())
                    return true;

                const uint32_t writtenBits = MicroPassHelpers::integerResultBits(*inst, ops);
                if (writtenBits >= 32 || writtenBits >= getNumBits(materializedBits))
                    return true;
            }

            if (inst->op == MicroInstrOpcode::JumpCond &&
                isRedundantFallthroughJumpToNextLabel(ctx, cur, *inst, ops))
                continue;

            if (MicroPassHelpers::transfersControl(*inst))
                return false;
        }

        return false;
    }

    bool tryEraseOverwrittenStore(Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        // Frame homes are private to the current function. A later exact store
        // therefore kills this one when no instruction in between can observe
        // memory and no control-flow edge can enter the scanned sequence.
        const MicroInstrOperand* storeOps = storeInst.ops(*ctx.operands);
        if (!storeOps)
            return false;

        const MicroReg baseReg = storeOps[0].reg;
        if (!ctx.isPrivateFrameBase(baseReg))
            return false;

        auto scanIt = MicroStorage::Iterator{ctx.storage, storeRef};
        ++scanIt;
        for (uint32_t step = 0; step < K_MAX_STORE_SCAN_WINDOW && scanIt.current.isValid(); ++step, ++scanIt)
        {
            const MicroInstr* scanInst = &*scanIt;
            if (!scanInst)
                return false;
            const MicroInstrOperand* scanOps = scanInst->op == MicroInstrOpcode::LoadMemReg ? scanInst->ops(*ctx.operands) : nullptr;

            if (scanInst->op == MicroInstrOpcode::LoadMemReg && isSameStoreLocation(storeOps, scanOps))
            {
                if (!ctx.claimAll({storeRef}))
                    return false;
                ctx.emitErase(storeRef);
                return true;
            }

            const MicroInstrDef& info = MicroInstr::info(scanInst->op);
            if (MicroPassHelpers::endsStraightLine(*scanInst) ||
                info.flags.has(MicroInstrFlagsE::WritesMemory) ||
                scanInst->op == MicroInstrOpcode::Push ||
                scanInst->op == MicroInstrOpcode::Pop ||
                MicroPassHelpers::instructionReadsMemory(*scanInst))
                return false;

            if (regTouch(ctx, *scanInst, baseReg).def)
                return false;
        }

        return false;
    }

    namespace
    {
        // `load` reads back exactly the bytes the LoadMemReg with operands `storeOps` writes.
        bool loadsStoredSlot(const MicroInstr& load, const MicroInstrOperand* loadOps, const MicroInstrOperand* storeOps)
        {
            return load.op == MicroInstrOpcode::LoadRegMem && loadOps && loadOps[1].reg == storeOps[0].reg &&
                   loadOps[2].opBits == storeOps[2].opBits && loadOps[3].valueU64 == storeOps[3].valueU64;
        }

        // False when the frame slot, its base and the stored register are the same on both sides
        // of `inst`. A conditional jump keeps them on its fallthrough path; a label or any other
        // control transfer does not.
        bool mayChangeStoredValue(const Context& ctx, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroInstrOperand* storeOps)
        {
            const MicroInstrFlags flags           = MicroInstr::info(inst.op).flags;
            const bool            conditionalJump = flags.has(MicroInstrFlagsE::JumpInstruction) && flags.has(MicroInstrFlagsE::ConditionalJump);
            if (inst.op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::IsCallInstruction) || (MicroPassHelpers::transfersControl(inst) && !conditionalJump))
                return true;
            if (flags.has(MicroInstrFlagsE::WritesMemory) && !writesDisjointFrameSlot(inst, ops, storeOps[0].reg, storeOps))
                return true;
            if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop)
                return true;
            return regTouch(ctx, inst, storeOps[0].reg, storeOps[1].reg).def;
        }
    }

    bool tryEraseStoreOfReloadedValue(Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        // The register was read from this very frame home and neither has
        // changed since: the store writes back what the home already holds.
        // Allocation leaves the pair when a value reloaded after one call has
        // to survive the next, as a node pointer does between two recursive
        // calls. The reload is claimed with the store, so no rule of the same
        // sweep removes the read that vouches for the register.
        if (ctx.isClaimed(storeRef))
            return false;
        const MicroInstrOperand* storeOps = storeInst.ops(*ctx.operands);
        if (!storeOps)
            return false;

        const MicroReg baseReg   = storeOps[0].reg;
        const MicroReg sourceReg = storeOps[1].reg;
        if (!ctx.isPrivateFrameBase(baseReg) || sourceReg == baseReg)
            return false;

        auto scanIt = MicroStorage::Iterator{ctx.storage, storeRef};
        --scanIt;
        for (uint32_t step = 0; step < K_MAX_STORE_SCAN_WINDOW && scanIt.current.isValid(); ++step, --scanIt)
        {
            const MicroInstrRef scanRef  = scanIt.current;
            const MicroInstr*   scanInst = &*scanIt;
            if (!scanInst)
                return false;
            const MicroInstrOperand* scanOps = scanInst->ops(*ctx.operands);

            if (loadsStoredSlot(*scanInst, scanOps, storeOps) && scanOps[0].reg == sourceReg)
            {
                if (!ctx.claimAll({storeRef, scanRef}))
                    return false;
                ctx.emitErase(storeRef);
                return true;
            }

            if (MicroPassHelpers::transfersControl(*scanInst) || mayChangeStoredValue(ctx, *scanInst, scanOps, storeOps))
                return false;
        }

        return false;
    }

    namespace
    {
        // The operands of an unclaimed store to the private frame, null for any other one.
        const MicroInstrOperand* privateFrameStoreOperands(const Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
        {
            if (ctx.isClaimed(storeRef))
                return nullptr;
            const MicroInstrOperand* storeOps = storeInst.ops(*ctx.operands);
            return storeOps && ctx.isPrivateFrameBase(storeOps[0].reg) ? storeOps : nullptr;
        }
    }

    bool tryEraseRedundantStoreReload(Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        // The stored physical register still contains the same value when it
        // has not been redefined. Conditional jumps are safe here: the reload
        // only belongs to their fallthrough path, while labels stop the scan.
        const MicroInstrOperand* storeOps = privateFrameStoreOperands(ctx, storeRef, storeInst);
        if (!storeOps)
            return false;
        const MicroReg sourceReg = storeOps[1].reg;

        auto scanIt = MicroStorage::Iterator{ctx.storage, storeRef};
        ++scanIt;
        for (uint32_t step = 0; step < K_MAX_STORE_SCAN_WINDOW && scanIt.current.isValid(); ++step, ++scanIt)
        {
            const MicroInstrRef scanRef  = scanIt.current;
            const MicroInstr*   scanInst = &*scanIt;
            if (!scanInst)
                return false;
            const MicroInstrOperand* scanOps = scanInst->ops(*ctx.operands);

            if (loadsStoredSlot(*scanInst, scanOps, storeOps) && scanOps[0].reg == sourceReg)
            {
                // The store is claimed as well, though it is not modified: this
                // erasure depends on `sourceReg` still carrying the stored
                // value, and a sibling rule that folds the store's source as an
                // immediate (tryForwardLoadRegImm) erases the very definition
                // that guarantees it. Actions are batched, so at its scan time
                // this reload still looks like the redefinition that makes the
                // source register dead. Claiming the store makes the two rules
                // mutually exclusive within a sweep.
                if (!ctx.claimAll({storeRef, scanRef}))
                    return false;
                ctx.emitErase(scanRef);
                return true;
            }

            if (mayChangeStoredValue(ctx, *scanInst, scanOps, storeOps))
                return false;

            // The only memory write left is one to another slot of the frame.
            if (MicroPassHelpers::instructionReadsMemory(*scanInst) && !MicroInstr::info(scanInst->op).flags.has(MicroInstrFlagsE::WritesMemory))
                return false;
        }

        return false;
    }

    // A register about to be reused need not round-trip through its spill slot
    // merely to copy the old value into a second register. Swap the two copies
    // around the clobber; keep the store for any later reader of that slot.
    bool tryMoveSpillReloadBeforeSourceOverwrite(Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        const MicroInstrOperand* store = privateFrameStoreOperands(ctx, storeRef, storeInst);
        if (!store || store[2].opBits != MicroOpBits::B64)
            return false;
        const MicroReg source = store[1].reg;
        if (source == store[0].reg || (!source.isFloat() && !source.isInt()))
            return false;

        auto scanIt = MicroStorage::Iterator{ctx.storage, storeRef};
        ++scanIt;
        const MicroInstrRef overwriteRef = scanIt.current;
        const MicroInstr*   overwrite    = overwriteRef.isValid() ? &*scanIt : nullptr;
        const auto*         copy         = overwrite && overwrite->op == MicroInstrOpcode::LoadRegReg ? overwrite->ops(*ctx.operands) : nullptr;
        if (!copy || copy[0].reg != source || copy[2].opBits != MicroOpBits::B64)
            return false;

        ++scanIt;
        const MicroInstrRef reloadRef = scanIt.current;
        const MicroInstr*   reload    = reloadRef.isValid() ? &*scanIt : nullptr;
        const auto*         load      = reload && reload->op == MicroInstrOpcode::LoadRegMem ? reload->ops(*ctx.operands) : nullptr;
        if (!load || load[1].reg != store[0].reg || load[2].opBits != MicroOpBits::B64 ||
            load[3].valueU64 != store[3].valueU64)
            return false;

        const MicroReg destination = load[0].reg;
        const MicroReg replacement = copy[1].reg;
        if (destination == source || replacement == source || destination == replacement ||
            destination == store[0].reg || replacement == store[0].reg ||
            destination.isFloat() != source.isFloat() || replacement.isFloat() != source.isFloat())
            return false;
        if (!ctx.claimAll({storeRef, overwriteRef, reloadRef}))
            return false;

        const auto save    = MicroOperands::regReg(destination, source, MicroOpBits::B64);
        const auto replace = MicroOperands::regReg(source, replacement, MicroOpBits::B64);
        ctx.emitRewrite(overwriteRef, MicroInstrOpcode::LoadRegReg, save);
        ctx.emitRewrite(reloadRef, MicroInstrOpcode::LoadRegReg, replace);
        return true;
    }

    bool tryForwardStoredValueToReload(Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        // A register copy preserves the exact partial-register semantics of an
        // equal-width reload. Unlike the dead-reload rule above, intervening
        // memory reads are harmless; writes can alias the frame slot and stop
        // the scan conservatively.
        const MicroInstrOperand* storeOps = privateFrameStoreOperands(ctx, storeRef, storeInst);
        if (!storeOps)
            return false;
        const MicroReg sourceReg = storeOps[1].reg;

        auto scanIt = MicroStorage::Iterator{ctx.storage, storeRef};
        ++scanIt;
        for (uint32_t step = 0; step < K_MAX_STORE_SCAN_WINDOW && scanIt.current.isValid(); ++step, ++scanIt)
        {
            const MicroInstrRef scanRef  = scanIt.current;
            const MicroInstr*   scanInst = &*scanIt;
            if (!scanInst)
                return false;
            const MicroInstrOperand* scanOps = scanInst->ops(*ctx.operands);

            if (loadsStoredSlot(*scanInst, scanOps, storeOps))
            {
                // The rewritten copy is a new read of `sourceReg`, which no
                // other rule of this sweep can see: actions are batched, so a
                // sibling that folds the store's source as an immediate
                // (tryForwardLoadRegImm) still sees a source register with no
                // reader and erases its definition. Claiming the store, which
                // that fold must also claim, makes the two mutually exclusive.
                if (!ctx.claimAll({storeRef, scanRef}))
                    return false;

                const auto newOps = MicroOperands::regReg(scanOps[0].reg, sourceReg, storeOps[2].opBits);
                ctx.emitRewrite(scanRef, MicroInstrOpcode::LoadRegReg, newOps);
                return true;
            }

            if (mayChangeStoredValue(ctx, *scanInst, scanOps, storeOps))
                return false;
        }

        return false;
    }
}

SWC_END_NAMESPACE();

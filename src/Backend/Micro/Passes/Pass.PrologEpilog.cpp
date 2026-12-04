#include "pch.h"
#include "Backend/Micro/Passes/Pass.PrologEpilog.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.PrologEpilogSanitize.h"
#include "Main/Command/CommandLine.h"
#include "Main/TaskContext.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

// Inserts ABI-mandated save/restore code around the function body.
//
// Pipeline (run after register allocation, when every register is concrete):
//
//   1. remapPersistentIntRegsToUnusedTransient
//        Optimization: for leaf functions (no calls), if RA picked a callee-
//        saved integer register but a free caller-saved one is also available,
//        swap them. The save/restore that would otherwise be required is then
//        unnecessary. Eligible candidates must be defined before any use (so
//        the original ABI value never matters) and be remappable end-to-end.
//
//   2. buildSavedRegsPlan
//        Walks the body and classifies every concrete register touched:
//          - integer persistent regs   -> push/pop in prologue/epilogue
//          - float   persistent regs   -> explicit stack slot (no push form)
//          - frame   pointer           -> push + `mov fp, sp` setup
//        Computes the spill-area size needed to hold the float slots and
//        rounds the prologue stack subtract up to the ABI alignment so the
//        body sees a properly aligned SP.
//
//   3. shrinkUnaddressedBodyAllocation
//        When the plan saves vector registers, trims an entry allocation
//        that no body instruction addresses to the callees' shadow space and
//        alignment, or drops it in a leaf, then plans again: the slots must
//        not be placed above a dead area the sanitize pass can no longer trim.
//
//   4. insertSavedRegsPrologue / insertSavedRegsEpilogue
//        Materializes the planned push/pop, frame setup, stack adjust, and
//        slot stores/loads. The saved area is a self-contained allocation in
//        front of the body: the frame pointer anchored right after it (see
//        the sanitize pass) is what keeps the frame walkable, so the body's
//        own stack motion stays out of the unwind description.

SWC_BEGIN_NAMESPACE();

namespace
{
    using MicroPhysLiveness = MicroPassHelpers::MicroPhysLiveness;

    void insertStackAdjust(const MicroPassContext& context, MicroInstrRef insertBeforeRef, MicroReg stackPointerReg, MicroOp op, uint64_t value)
    {
        MicroInstrOperand ops[4];
        ops[0].reg      = stackPointerReg;
        ops[1].opBits   = MicroOpBits::B64;
        ops[2].microOp  = op;
        ops[3].valueU64 = value;
        context.instructions->insertSyntheticBefore(*context.operands, insertBeforeRef, MicroInstrOpcode::OpBinaryRegImm, ops);
    }

    bool hasCallInstruction(const MicroPassContext& context)
    {
        SWC_ASSERT(context.instructions);
        for (const auto& inst : context.instructions->view())
        {
            if (MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                return true;
        }

        return false;
    }

    uint64_t physicalRegMask(MicroReg reg)
    {
        const uint32_t bit = MicroPhysLiveness::bitOf(reg);
        return bit < MicroPhysLiveness::K_INVALID_BIT ? 1ull << bit : 0;
    }

    template<typename F>
    void visitRegOperands(const MicroInstr& inst, const MicroOperandStorage& operands, F&& visit)
    {
        const MicroInstrOperand* ops = inst.ops(operands);
        if (!ops)
            return;

        const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
        for (size_t index = 0; index < modes.size(); ++index)
        {
            const MicroInstrRegMode mode = modes[index];
            if (mode == MicroInstrRegMode::None)
                continue;

            const MicroReg reg = ops[index].reg;
            if (reg.isValid() && !reg.isNoBase())
                visit(reg, mode);
        }
    }

    void collectUsedConcreteRegs(const MicroPassContext& context, const CallConv& conv, uint64_t& outUsedRegs, uint64_t& outDefinedBeforeUse, uint64_t& outFixedRegs)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        outUsedRegs         = 0;
        outDefinedBeforeUse = 0;
        outFixedRegs        = 0;

        uint64_t pendingRegs = 0;
        for (const MicroReg reg : conv.intPersistentRegs)
        {
            const uint32_t bit = MicroPhysLiveness::bitOf(reg);
            if (reg != conv.framePointer && bit < MicroPhysLiveness::K_INVALID_BIT)
                pendingRegs |= 1ull << bit;
        }

        const auto&      operands = *context.operands;
        MicroInstrUseDef explicitEffects, allEffects;
        for (const auto& inst : context.instructions->view())
        {
            uint64_t usedRegs    = 0;
            uint64_t definedRegs = 0;
            visitRegOperands(inst, operands, [&](MicroReg reg, MicroInstrRegMode mode) {
                const uint64_t regMask = physicalRegMask(reg);
                if (!regMask)
                    return;

                outUsedRegs |= regMask;
                if (!pendingRegs)
                    return;

                const uint64_t mask = regMask & pendingRegs;
                if (mode == MicroInstrRegMode::Use || mode == MicroInstrRegMode::UseDef)
                    usedRegs |= mask;
                if (mode == MicroInstrRegMode::Def || mode == MicroInstrRegMode::UseDef)
                    definedRegs |= mask;
            });

            // These fixed effects are absent from the editable operand list.
            if (context.encoder && MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::EncoderRegUseDef))
            {
                // collectUseDef appends encoder uses and definitions after the operand effects.
                inst.collectUseDef(explicitEffects, operands, nullptr);
                inst.collectUseDef(allEffects, operands, context.encoder);
                for (size_t index = explicitEffects.uses.size(); index < allEffects.uses.size(); ++index)
                    outFixedRegs |= physicalRegMask(allEffects.uses[index]);
                for (size_t index = explicitEffects.defs.size(); index < allEffects.defs.size(); ++index)
                    outFixedRegs |= physicalRegMask(allEffects.defs[index]);
            }

            // Aggregate the entire instruction before resolving first touches:
            // a read wins over a definition even when its operand appears later.
            outDefinedBeforeUse |= pendingRegs & definedRegs & ~usedRegs;
            pendingRegs &= ~(usedRegs | definedRegs);
        }
    }

    bool isFramePointerLocallyInitializedFromStackPointer(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        if (!conv.framePointer.isValid() || !conv.stackPointer.isValid())
            return false;

        const auto& operands = *context.operands;
        for (const auto& inst : context.instructions->view())
        {
            bool framePointerUsed = false;
            bool framePointerDef  = false;
            visitRegOperands(inst, operands, [&](MicroReg reg, MicroInstrRegMode mode) {
                if (reg != conv.framePointer)
                    return;
                framePointerUsed |= mode == MicroInstrRegMode::Use || mode == MicroInstrRegMode::UseDef;
                framePointerDef |= mode == MicroInstrRegMode::Def || mode == MicroInstrRegMode::UseDef;
            });

            if (framePointerUsed)
                return false;

            if (!framePointerDef)
                continue;

            if (inst.op != MicroInstrOpcode::LoadRegReg)
                return false;

            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                return false;

            if (ops[0].reg != conv.framePointer)
                return false;
            if (ops[1].reg != conv.stackPointer)
                return false;
            if (ops[2].opBits != MicroOpBits::B64)
                return false;

            return true;
        }

        return false;
    }

    bool isSafeTransientReplacementIntReg(const CallConv& conv, MicroReg reg)
    {
        if (!reg.isValid() || !reg.isInt())
            return false;

        if (reg == conv.stackPointer || reg == conv.framePointer || reg == conv.intReturn)
            return false;

        if (conv.isIntArgReg(reg))
            return false;

        return true;
    }

    bool tryPickUnusedTransientIntReg(const CallConv& conv, uint64_t usedRegs, MicroReg& outReg)
    {
        for (const MicroReg reg : conv.intTransientRegs)
        {
            if (!reg.isValid())
                continue;

            if (!isSafeTransientReplacementIntReg(conv, reg))
                continue;

            const uint64_t mask = physicalRegMask(reg);
            if (!mask || (usedRegs & mask))
                continue;

            outReg = reg;
            return true;
        }

        return false;
    }

    bool isStackPointerAdjust(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg stackPointer, MicroOp expectedOp)
    {
        if (!ops || inst.op != MicroInstrOpcode::OpBinaryRegImm)
            return false;

        if (ops[0].reg != stackPointer || ops[1].opBits != MicroOpBits::B64)
            return false;

        return ops[2].microOp == expectedOp;
    }

    bool definesStackPointer(const MicroPassContext& context, const MicroInstr& inst, MicroReg stackPointer)
    {
        const MicroInstrOperand* ops = inst.ops(*context.operands);
        if (!ops)
            return false;

        const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
        for (size_t index = 0; index < modes.size(); ++index)
        {
            if ((modes[index] == MicroInstrRegMode::Def || modes[index] == MicroInstrRegMode::UseDef) &&
                ops[index].reg == stackPointer)
                return true;
        }

        return false;
    }

    // The run of stack-pointer adds that releases the frame in front of a
    // return, walked backwards from it. Register allocation puts its own
    // release beside the one lowering emitted, so this is a run and not a
    // single instruction. Returns their total and, through `outFirst`, the
    // earliest of them - which is where anything reading the frame still has
    // to sit.
    uint64_t sumEpilogueAdds(const MicroPassContext& context, MicroReg stackPointer, MicroInstrRef retRef, MicroInstrRef& outFirst)
    {
        auto&    instructions = *context.instructions;
        uint64_t total        = 0;
        outFirst              = MicroInstrRef::invalid();
        auto walker           = MicroStorage::Iterator{&instructions, retRef};
        for (--walker; walker.current.isValid(); --walker)
        {
            const MicroInstr* inst = &*walker;
            if (inst->op == MicroInstrOpcode::Nop)
                continue;

            const MicroInstrOperand* ops = inst->ops(*context.operands);
            if (!isStackPointerAdjust(*inst, ops, stackPointer, MicroOp::Add) || ops[3].hasWideImmediateValue())
                break;

            total += ops[3].valueU64;
            outFirst = walker.current;
        }

        return total;
    }

    // The body's own allocation, when its whole stack shape is one subtract at
    // entry and one run of adds before every return releasing exactly it.
    // Returns zero for anything else, so the fold below can trust the shape it
    // is about to rewrite.
    uint64_t findBodyEntryAllocation(const MicroPassContext& context, const CallConv& conv)
    {
        const MicroReg stackPointer = conv.stackPointer;
        if (!stackPointer.isValid())
            return 0;

        // Lowering and register allocation each contribute a subtract, so the
        // entry allocation is a run too.
        uint64_t   allocation = 0;
        const auto view       = context.instructions->view();
        const auto endIt      = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            const MicroInstrOperand* ops = it->ops(*context.operands);
            if (isStackPointerAdjust(*it, ops, stackPointer, MicroOp::Subtract))
            {
                if (ops[3].hasWideImmediateValue() || !ops[3].valueU64)
                    return 0;

                allocation += ops[3].valueU64;
                continue;
            }

            if (isStackPointerAdjust(*it, ops, stackPointer, MicroOp::Add))
                continue;

            if (definesStackPointer(context, *it, stackPointer) || it->op == MicroInstrOpcode::Push ||
                it->op == MicroInstrOpcode::Pop)
                return 0;
        }

        if (!allocation)
            return 0;

        // Every return must release exactly that allocation, or the epilogue
        // this fold rewrites is not the one it matched.
        for (auto it = view.begin(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::Ret)
                continue;

            MicroInstrRef  first = MicroInstrRef::invalid();
            const uint64_t total = sumEpilogueAdds(context, stackPointer, it.current, first);
            if (!first.isValid() || total != allocation)
                return 0;
        }

        return allocation;
    }

    // Windows unwind data describes the prologue it can see: the nonvolatile pushes and the
    // one stack allocation that follows them. A body that moves the stack pointer afterwards
    // leaves that description short, and recovering the stack pointer from a frame register is
    // what covers the difference. A function whose whole stack shape is one subtract at entry
    // and one add before each return needs no such cover: it can keep the frame register as an
    // ordinary callee-saved one and skip three instructions on every call.
    bool bodyMovesStackPointerAfterPrologue(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        const MicroReg stackPointer = conv.stackPointer;
        if (!stackPointer.isValid())
            return true;

        bool       inEntryRun = true;
        const auto view       = context.instructions->view();
        const auto endIt      = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            const MicroInstrOperand* ops = it->ops(*context.operands);

            if (it->op == MicroInstrOpcode::Push || it->op == MicroInstrOpcode::Pop)
                return true;

            if (isStackPointerAdjust(*it, ops, stackPointer, MicroOp::Subtract))
            {
                if (!inEntryRun)
                    return true;

                continue;
            }

            if (isStackPointerAdjust(*it, ops, stackPointer, MicroOp::Add))
            {
                // Register allocation adds its own release beside the one lowering already
                // emitted, so an epilogue is a run of adds, not a single one.
                auto nextIt = it;
                ++nextIt;
                while (nextIt != endIt &&
                       (nextIt->op == MicroInstrOpcode::Nop ||
                        isStackPointerAdjust(*nextIt, nextIt->ops(*context.operands), stackPointer, MicroOp::Add)))
                    ++nextIt;

                if (nextIt == endIt || nextIt->op != MicroInstrOpcode::Ret)
                    return true;

                // This entire add/Nop run is validated. Resume at the Ret so
                // its entry-run effect is still handled by the main walk.
                it = nextIt;
                --it;
                continue;
            }

            if (definesStackPointer(context, *it, stackPointer))
                return true;

            if (it->op != MicroInstrOpcode::Nop && it->op != MicroInstrOpcode::Label)
                inEntryRun = false;
        }

        return false;
    }

    bool adjustsStackPointer(const MicroPassContext& context, const CallConv& conv)
    {
        for (const MicroInstr& inst : context.instructions->view())
        {
            const MicroInstrOperand* ops = inst.ops(*context.operands);
            if (isStackPointerAdjust(inst, ops, conv.stackPointer, MicroOp::Subtract) ||
                isStackPointerAdjust(inst, ops, conv.stackPointer, MicroOp::Add))
                return true;
        }

        return false;
    }

    // Mem-to-reg can promote every local while the body keeps the entry
    // allocation that held them. The sanitize pass trims such a frame only
    // while nothing else addresses the stack pointer, and the callee-saved
    // vector slots folded above the body allocation do, so the dead area
    // goes here, before the saves exist. The frame keeps what the sanitize
    // trim would keep: the callees' shadow space and alignment, or nothing.
    bool shrinkUnaddressedBodyAllocation(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        // Debug records place the locals in the frame.
        if (context.debugStackBasePhysReg.isValid() || bodyMovesStackPointerAfterPrologue(context, conv))
            return false;

        const uint64_t allocation = findBodyEntryAllocation(context, conv);
        if (!allocation)
            return false;

        // A body naming the frame register gets it anchored at entry, where
        // it could address the allocation without the stack pointer.
        const auto& operands = *context.operands;
        for (const MicroInstr& inst : context.instructions->view())
        {
            bool namesFramePointer = false;
            visitRegOperands(inst, operands, [&](const MicroReg reg, MicroInstrRegMode) { namesFramePointer |= reg == conv.framePointer; });
            if (namesFramePointer)
                return false;
        }

        uint64_t retained = 0;
        if (!MicroPrologEpilogSanitizePass::unaddressedFrameRetainedSize(context, conv, allocation, retained) || retained == allocation)
            return false;

        // The shape is validated: one entry run of subtracts, and one run of
        // adds in front of every return releasing exactly the allocation. The
        // first adjustment of each run carries what remains.
        SmallVector<MicroInstrRef> resized;
        SmallVector<MicroInstrRef> erased;
        bool                       inRun = false;
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            if (it->op == MicroInstrOpcode::Nop || it->op == MicroInstrOpcode::Label)
                continue;
            const MicroInstrOperand* ops = it->ops(operands);
            if (!isStackPointerAdjust(*it, ops, conv.stackPointer, MicroOp::Subtract) &&
                !isStackPointerAdjust(*it, ops, conv.stackPointer, MicroOp::Add))
            {
                inRun = false;
                continue;
            }

            if (inRun || !retained)
                erased.push_back(it.current);
            else
                resized.push_back(it.current);
            inRun = true;
        }

        for (const MicroInstrRef ref : resized)
            context.instructions->ptr(ref)->ops(*context.operands)[3].setImmediateValue(ApInt(retained, 64));
        for (const MicroInstrRef ref : erased)
            context.instructions->erase(ref);
        return true;
    }

    bool remapPersistentIntRegsToUnusedTransient(MicroPassContext& context, const CallConv& conv, bool containsCall)
    {
        if (containsCall)
            return false;

        uint64_t usedRegs         = 0;
        uint64_t definedBeforeUse = 0;
        uint64_t fixedRegs        = 0;
        collectUsedConcreteRegs(context, conv, usedRegs, definedBeforeUse, fixedRegs);
        usedRegs |= fixedRegs;
        if (!usedRegs)
            return false;

        SmallVector<MicroReg> remapCandidates;
        remapCandidates.reserve(conv.intPersistentRegs.size());

        if (conv.framePointer.isValid() &&
            conv.isIntPersistentReg(conv.framePointer) &&
            (usedRegs & physicalRegMask(conv.framePointer)) &&
            !(fixedRegs & physicalRegMask(conv.framePointer)) &&
            isFramePointerLocallyInitializedFromStackPointer(context, conv))
        {
            remapCandidates.push_back(conv.framePointer);
        }

        for (const MicroReg persistentReg : conv.intPersistentRegs)
        {
            if (!persistentReg.isValid())
                continue;

            if (persistentReg == conv.framePointer)
                continue;

            const uint64_t mask = physicalRegMask(persistentReg);
            if (!(usedRegs & mask) || (fixedRegs & mask))
                continue;

            const bool firstIsDef = (definedBeforeUse & mask) != 0;
            if (!firstIsDef)
                continue;

            remapCandidates.push_back(persistentReg);
        }

        if (remapCandidates.empty())
            return false;

        // At most one entry per persistent register of the convention: a short list scanned
        // in place, with the last replacement of a register winning as a map assignment would.
        SmallVector<std::pair<MicroReg, MicroReg>, 8> remap;

        const auto findRemap = [&remap](const MicroReg reg) -> MicroReg* {
            for (auto& [from, to] : remap)
            {
                if (from == reg)
                    return &to;
            }

            return nullptr;
        };

        for (const MicroReg persistentReg : remapCandidates)
        {
            MicroReg replacementReg;
            if (!tryPickUnusedTransientIntReg(conv, usedRegs, replacementReg))
                continue;

            if (MicroReg* known = findRemap(persistentReg))
                *known = replacementReg;
            else
                remap.emplace_back(persistentReg, replacementReg);

            usedRegs |= physicalRegMask(replacementReg);
        }

        if (remap.empty())
            return false;

        // Keep the debug local-stack base in sync: if its physical home is one of the persistent
        // registers being renamed, the debug records must name the replacement or locals would
        // resolve against the wrong register.
        if (context.debugStackBasePhysReg.isValid())
        {
            if (const MicroReg* base = findRemap(context.debugStackBasePhysReg))
                context.debugStackBasePhysReg = *base;
        }

        bool  remapped = false;
        auto& operands = *context.operands;
        for (const auto& inst : context.instructions->view())
        {
            MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                continue;

            const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if (modes[i] == MicroInstrRegMode::None)
                    continue;

                const MicroReg reg = ops[i].reg;
                if (!reg.isValid() || reg.isVirtual())
                    continue;

                const MicroReg* mapped = findRemap(reg);
                if (!mapped)
                    continue;

                ops[i].reg = *mapped;
                remapped   = true;
            }
        }

        return remapped;
    }

    // A leaf whose only frame-pointer references are incoming stack arguments
    // can address them from the unchanged entry stack pointer. The offsets
    // produced by lowering assume `push fp; mov fp, sp`, so removing that push
    // moves every incoming slot down by one pointer. Reject any other frame or
    // stack use: saved registers, local allocations and calls all change the
    // stack-pointer value seen by the body.
    bool rewriteLeafIncomingArgsToStackPointer(MicroPassContext& context, const CallConv& conv, bool containsCall)
    {
        if (!conv.framePointer.isValid() || !conv.stackPointer.isValid() || containsCall)
            return false;

        const uint64_t             firstIncomingArgOffset = ABICall::incomingArgFrameOffset(conv, conv.numArgRegisterSlots());
        SmallVector<MicroInstrRef> accesses;
        auto&                      operands = *context.operands;

        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            MicroInstr*          inst = context.instructions->ptr(it.current);
            MicroInstrOperand*   ops  = inst ? inst->ops(operands) : nullptr;
            const MicroInstrDef& info = MicroInstr::info(inst->op);
            if (inst->op == MicroInstrOpcode::Push || inst->op == MicroInstrOpcode::Pop)
                return false;

            bool namesFramePointer = false;
            if (ops)
            {
                const auto modes = info.resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] == MicroInstrRegMode::None)
                        continue;

                    const bool defines = modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef;
                    if (defines && ops[i].reg == conv.stackPointer)
                        return false;

                    if (ops[i].reg != conv.framePointer)
                        continue;

                    namesFramePointer = true;
                    if (defines || !info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) || i != info.memBaseOperandIndex)
                        return false;
                }
            }

            if (!namesFramePointer)
                continue;

            if (ops[info.memBaseOperandIndex].reg != conv.framePointer ||
                ops[info.memOffsetOperandIndex].valueU64 < firstIncomingArgOffset)
                return false;

            accesses.push_back(it.current);
        }

        if (accesses.empty())
            return false;

        for (const MicroInstrRef ref : accesses)
        {
            MicroInstr*          inst = context.instructions->ptr(ref);
            MicroInstrOperand*   ops  = inst->ops(operands);
            const MicroInstrDef& info = MicroInstr::info(inst->op);

            ops[info.memBaseOperandIndex].reg = conv.stackPointer;
            ops[info.memOffsetOperandIndex].valueU64 -= sizeof(void*);
        }

        return true;
    }
}

Result MicroPrologEpilogPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions);
    context.savedFloatRegMask = 0;

    // Caller can disable this when generated code does not need ABI-preserved registers.
    if (!context.preservePersistentRegs)
    {
        pushedRegs_.clear();
        savedRegSlots_.clear();
        savedRegsStackSubSize_ = 0;
        useFramePointer_       = false;
        return Result::Continue;
    }

    const CallConv& conv                              = CallConv::get(context.callConvKind);
    const bool      containsCall                      = hasCallInstruction(context);
    const bool      remappedPersistentRegsToTransient = remapPersistentIntRegsToUnusedTransient(context, conv, containsCall);

    buildSavedRegsPlan(context, conv);

    // Only vector saves need the dead area gone before they are placed: any
    // other frame keeps its allocation until the sanitize pass trims it, so
    // the post-allocation passes never see a body that starts the function.
    bool shrankBodyAllocation = false;
    if (!savedRegSlots_.empty())
    {
        shrankBodyAllocation = shrinkUnaddressedBodyAllocation(context, conv);
        if (shrankBodyAllocation)
            buildSavedRegsPlan(context, conv);
    }

    bool rewroteIncomingArgs = false;
    if (useFramePointer_ && pushedRegs_.empty() && savedRegSlots_.empty())
    {
        rewroteIncomingArgs = rewriteLeafIncomingArgsToStackPointer(context, conv, containsCall);
        if (rewroteIncomingArgs)
            buildSavedRegsPlan(context, conv);
    }

    if (pushedRegs_.empty() && !savedRegsStackSubSize_ && !useFramePointer_)
    {
        context.passChanged = remappedPersistentRegsToTransient || rewroteIncomingArgs;
        return Result::Continue;
    }

    const auto beginIt = context.instructions->view().begin();
    const auto endIt   = context.instructions->view().end();
    if (beginIt != endIt)
    {
        if (context.spillFrameEntryLo < context.spillFrameEntryHi)
        {
            const auto savedBytes = static_cast<int64_t>((pushedRegs_.size() + (useFramePointer_ ? 1 : 0)) * conv.stackSlotSize() + savedRegsStackSubSize_);
            context.spillFrameEntryLo -= savedBytes;
            context.spillFrameEntryHi -= savedBytes;
        }
        insertSavedRegsPrologue(context, conv, beginIt.current);
        for (const SavedRegSlot& slot : savedRegSlots_)
            if (slot.reg.isFloat() && slot.reg.index() < 32)
                context.savedFloatRegMask |= 1u << slot.reg.index();

        // Insertions before a Ret preserve its successor. Walk from the
        // original first instruction to skip the newly inserted prologue.
        for (auto it = beginIt; it != endIt; ++it)
        {
            if (it->op == MicroInstrOpcode::Ret)
                insertSavedRegsEpilogue(context, conv, it.current);
        }
    }

    context.passChanged = beginIt.current.isValid() || remappedPersistentRegsToTransient || rewroteIncomingArgs || shrankBodyAllocation;
    return Result::Continue;
}

bool MicroPrologEpilogPass::containsSavedSlot(MicroReg reg) const
{
    for (const SavedRegSlot& slot : savedRegSlots_)
    {
        if (slot.reg == reg)
            return true;
    }

    return false;
}

bool MicroPrologEpilogPass::containsPushedReg(MicroReg reg) const
{
    for (const MicroReg pushedReg : pushedRegs_)
    {
        if (pushedReg == reg)
            return true;
    }

    return false;
}

void MicroPrologEpilogPass::buildSavedRegsPlan(MicroPassContext& context, const CallConv& conv)
{
    SWC_ASSERT(context.instructions);

    pushedRegs_.clear();
    savedRegSlots_.clear();
    savedRegsStackSubSize_ = 0;
    useFramePointer_       = context.forceFramePointer;

    bool     framePointerNamed = false;
    uint64_t classifiedRegs    = 0;

    const auto classify = [&](MicroReg reg, MicroInstrRegMode mode) {
        if (reg.isVirtual())
            return;

        // Merely naming the frame pointer requests its setup. Every
        // other register matters only at its first definition.
        if (reg.isInt() && reg == conv.framePointer)
        {
            if (conv.isIntPersistentReg(reg))
            {
                useFramePointer_  = true;
                framePointerNamed = true;
            }

            return;
        }

        if (mode != MicroInstrRegMode::Def && mode != MicroInstrRegMode::UseDef)
            return;

        const uint32_t bit = MicroPhysLiveness::bitOf(reg);
        if (bit < MicroPhysLiveness::K_INVALID_BIT)
        {
            const uint64_t mask = 1ull << bit;
            if (classifiedRegs & mask)
                return;

            classifiedRegs |= mask;
        }

        if (reg.isInt())
        {
            if (!conv.isIntPersistentReg(reg))
                return;

            if (!containsPushedReg(reg))
                pushedRegs_.push_back(reg);
        }
        else if (reg.isFloat())
        {
            if (!conv.isFloatPersistentReg(reg))
                return;

            if (!containsSavedSlot(reg))
            {
                SavedRegSlot savedSlot;
                savedSlot.reg      = reg;
                savedSlot.slotBits = MicroOpBits::B128;
                savedRegSlots_.push_back(savedSlot);
            }
        }
    };

    const auto& storeOps = *context.operands;
    for (const auto& inst : context.instructions->view())
    {
        visitRegOperands(inst, storeOps, classify);
        if (inst.op == MicroInstrOpcode::CallAlignedIndirect)
        {
            // RSP changes inside the encoded call. Keep an explicit frame register so
            // unwinding from the callee never depends on that temporary stack position.
            classify(conv.framePointer, MicroInstrRegMode::Use);
            context.forceFramePointer = true;
        }

        // A foreign convention can clobber registers that this function owes its
        // caller (System V XMM6-XMM15 inside a Swag function, for example). Same-ABI
        // calls cannot clobber persistent registers and need no extra classification.
        // Encoder-only writes such as VPGATHERDD's XMM15 mask have the same obligation.
        const MicroInstrDef& info        = MicroInstr::info(inst.op);
        const bool           foreignCall = info.flags.has(MicroInstrFlagsE::IsCallInstruction) && inst.ops(storeOps)[info.callConvIndex].callConv != context.callConvKind;
        if (foreignCall || (context.encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef)))
        {
            for (const MicroReg reg : inst.collectUseDef(storeOps, context.encoder).defs)
                classify(reg, MicroInstrRegMode::Def);
        }
    }

    // The frame register is only owed to the unwinder by a function whose stack pointer moves
    // where the unwind codes cannot describe it: the description holds the nonvolatile pushes,
    // ONE allocation, and the float saves that follow it. A body whose whole stack shape is one
    // subtract at entry and one add before each return fits, because the saved-register area is
    // folded into that subtract below instead of taking a second allocation of its own. Anything
    // else - a body that keeps moving the stack pointer - still needs the frame register to cover
    // the difference, and it costs a push, a move and a pop on every call.
    //
    // The request is cleared, not just ignored: the sanitize pass synthesizes a setup for any
    // function that still asks for one, so both passes have to read the same answer.
    const bool     bodyStackIsOneAllocation = !bodyMovesStackPointerAfterPrologue(context, conv);
    const uint64_t bodyAllocation           = bodyStackIsOneAllocation ? findBodyEntryAllocation(context, conv) : 0;
    const bool     canMerge                 = bodyStackIsOneAllocation && bodyAllocation != 0;
    // A body that never moves the stack pointer leaves the saved area as the one allocation.
    const bool     bodyKeepsStackPointer    = bodyStackIsOneAllocation && !adjustsStackPointer(context, conv);

    if (useFramePointer_ && !framePointerNamed && bodyStackIsOneAllocation && (savedRegSlots_.empty() || canMerge || bodyKeepsStackPointer))
    {
        useFramePointer_          = false;
        context.forceFramePointer = false;
    }

    if (pushedRegs_.empty() && savedRegSlots_.empty() && !useFramePointer_)
        return;

    uint64_t frameOffset = 0;
    for (auto& slot : savedRegSlots_)
    {
        const uint64_t slotSize = slot.slotBits == MicroOpBits::B128 ? 16 : 8;
        frameOffset             = Math::alignUpU64(frameOffset, slotSize);
        slot.offset             = frameOffset;
        frameOffset += slotSize;
    }

    // Final frame size includes push area + spill slots, rounded to ABI stack alignment.
    uint64_t pushedRegsCount = pushedRegs_.size();
    if (useFramePointer_)
        ++pushedRegsCount;

    const uint64_t pushedRegsSize = pushedRegsCount * sizeof(uint64_t);
    const uint64_t stackAlignment = conv.stackAlignment ? conv.stackAlignment : 16;
    const uint64_t totalFrameSize = Math::alignUpU64(pushedRegsSize + frameOffset, stackAlignment);
    savedRegsStackSubSize_        = totalFrameSize > pushedRegsSize ? totalFrameSize - pushedRegsSize : 0;

    // Fold that area into the body's allocation instead of emitting a second
    // one. The slots go to the top of the merged frame, so every `[sp + k]` the
    // body already computed still addresses the same byte, and the saves land
    // after the one allocation at final-rsp-relative offsets - which is what
    // UWOP_SAVE_XMM128 is defined against.
    //
    // UWOP_SAVE_XMM128 stores the offset scaled by 16, so Windows can only
    // describe a vector save 16-aligned from the final stack pointer, and the
    // unwinder drops any other one: an exception or a stack walk through the
    // frame then hands the caller clobbered xmm6-xmm15. A body that keeps the
    // call alignment allocates 8 mod 16 below the pushes, so the slots start at
    // the next 16-byte boundary above it and the area grows to match. Only code
    // that gets Windows unwind data pays for it: the target's, or the JIT
    // host's when it runs code built for another target.
    mergedIntoBodyAllocation_ = false;
    bodyAllocationSize_       = 0;
    if (savedRegsStackSubSize_ && canMerge)
    {
        uint64_t slotBase      = bodyAllocation;
        uint64_t mergedSubSize = savedRegsStackSubSize_;
        if (needsUnwindableVectorSlots(context))
        {
            slotBase      = Math::alignUpU64(bodyAllocation, 16);
            mergedSubSize = Math::alignUpU64(pushedRegsSize + slotBase - bodyAllocation + frameOffset, stackAlignment) - pushedRegsSize;
        }

        if (bodyAllocation <= std::numeric_limits<uint32_t>::max() - mergedSubSize)
        {
            mergedIntoBodyAllocation_ = true;
            bodyAllocationSize_       = bodyAllocation;
            savedRegsStackSubSize_    = mergedSubSize;
            for (auto& slot : savedRegSlots_)
                slot.offset += slotBase;
        }
    }
}

bool MicroPrologEpilogPass::needsUnwindableVectorSlots(const MicroPassContext& context) const
{
    bool hasVectorSlot = false;
    for (const SavedRegSlot& slot : savedRegSlots_)
        hasVectorSlot |= slot.slotBits == MicroOpBits::B128;
    if (!hasVectorSlot)
        return false;

    if (hostTargetOs() == Runtime::TargetOs::Windows)
        return true;
    return !context.builder || context.builder->ctx().cmdLine().targetOs == Runtime::TargetOs::Windows;
}

void MicroPrologEpilogPass::insertSavedRegsPrologue(const MicroPassContext& context, const CallConv& conv, MicroInstrRef insertBeforeRef) const
{
    if (pushedRegs_.empty() && !savedRegsStackSubSize_ && !useFramePointer_)
        return;

    auto& instructions = *context.instructions;
    auto& operands     = *context.operands;

    if (useFramePointer_)
    {
        MicroInstrOperand pushFrameOps[1];
        pushFrameOps[0].reg = conv.framePointer;
        instructions.insertSyntheticBefore(operands, insertBeforeRef, MicroInstrOpcode::Push, pushFrameOps);

        MicroInstrOperand setFrameOps[3];
        setFrameOps[0].reg    = conv.framePointer;
        setFrameOps[1].reg    = conv.stackPointer;
        setFrameOps[2].opBits = MicroOpBits::B64;
        instructions.insertSyntheticBefore(operands, insertBeforeRef, MicroInstrOpcode::LoadRegReg, setFrameOps);
    }

    for (const MicroReg pushedReg : pushedRegs_)
    {
        MicroInstrOperand pushOps[1];
        pushOps[0].reg = pushedReg;
        instructions.insertSyntheticBefore(operands, insertBeforeRef, MicroInstrOpcode::Push, pushOps);
    }

    // A separate saved area keeps float slots 16-byte aligned for UWOP_SAVE_XMM128.
    // The sanitize pass anchors the frame register after these saves, allowing the
    // unwinder to recover SP despite later stack motion in the body.
    // When merged, enlarge the body's entry allocation and emit saves after it.
    MicroInstrRef saveInsertBeforeRef = insertBeforeRef;
    if (mergedIntoBodyAllocation_)
    {
        // The entry allocation is a run of subtracts. The first one grows to
        // carry the saved area, and the saves go after the last, where the
        // stack pointer has reached its final value.
        MicroInstr*        bodyAlloc = instructions.ptr(insertBeforeRef);
        MicroInstrOperand* allocOps  = bodyAlloc ? bodyAlloc->ops(operands) : nullptr;
        SWC_ASSERT(allocOps && allocOps[0].reg == conv.stackPointer && allocOps[2].microOp == MicroOp::Subtract);
        allocOps[3].valueU64 += savedRegsStackSubSize_;

        MicroInstrRef lastSub = insertBeforeRef;
        auto          walker  = MicroStorage::Iterator{&instructions, insertBeforeRef};
        for (++walker; walker.current.isValid(); ++walker)
        {
            const MicroInstr* inst = &*walker;
            if (inst->op == MicroInstrOpcode::Nop)
                continue;

            if (!isStackPointerAdjust(*inst, inst->ops(operands), conv.stackPointer, MicroOp::Subtract))
                break;

            lastSub = walker.current;
        }

        saveInsertBeforeRef = instructions.findNextInstructionRef(lastSub);
    }
    else if (savedRegsStackSubSize_)
    {
        insertStackAdjust(context, insertBeforeRef, conv.stackPointer, MicroOp::Subtract, savedRegsStackSubSize_);
    }

    // Float persistent regs use explicit stack slots because there is no
    // push/pop form.
    for (const SavedRegSlot& slot : savedRegSlots_)
    {
        MicroInstrOperand storeOps[4];
        storeOps[0].reg      = conv.stackPointer;
        storeOps[1].reg      = slot.reg;
        storeOps[2].opBits   = slot.slotBits;
        storeOps[3].valueU64 = slot.offset;
        instructions.insertSyntheticBefore(operands, saveInsertBeforeRef, MicroInstrOpcode::LoadMemReg, storeOps);
    }
}

void MicroPrologEpilogPass::insertSavedRegsEpilogue(const MicroPassContext& context, const CallConv& conv, MicroInstrRef insertBeforeRef) const
{
    if (pushedRegs_.empty() && !savedRegsStackSubSize_ && !useFramePointer_)
        return;

    auto& instructions = *context.instructions;
    auto& operands     = *context.operands;

    // Reload float slots before releasing the saved area, then pop integer registers.
    // The body has already undone its stack motion unless its allocation was merged;
    // in that case, reload before the first epilogue add and enlarge that release.
    MicroInstrRef reloadBeforeRef = insertBeforeRef;
    if (mergedIntoBodyAllocation_)
    {
        MicroInstrRef  firstAdd = MicroInstrRef::invalid();
        const uint64_t released = sumEpilogueAdds(context, conv.stackPointer, insertBeforeRef, firstAdd);
        SWC_ASSERT(firstAdd.isValid() && released == bodyAllocationSize_);

        MicroInstr*        addInst = instructions.ptr(firstAdd);
        MicroInstrOperand* addOps  = addInst->ops(operands);
        addOps[3].valueU64 += savedRegsStackSubSize_;
        reloadBeforeRef = firstAdd;
    }

    for (const SavedRegSlot& slot : savedRegSlots_)
    {
        MicroInstrOperand loadOps[4];
        loadOps[0].reg      = slot.reg;
        loadOps[1].reg      = conv.stackPointer;
        loadOps[2].opBits   = slot.slotBits;
        loadOps[3].valueU64 = slot.offset;
        instructions.insertSyntheticBefore(operands, reloadBeforeRef, MicroInstrOpcode::LoadRegMem, loadOps);
    }

    if (savedRegsStackSubSize_ && !mergedIntoBodyAllocation_)
        insertStackAdjust(context, insertBeforeRef, conv.stackPointer, MicroOp::Add, savedRegsStackSubSize_);

    for (const MicroReg pushedReg : std::ranges::reverse_view(pushedRegs_))
    {
        MicroInstrOperand popOps[1];
        popOps[0].reg = pushedReg;
        instructions.insertSyntheticBefore(operands, insertBeforeRef, MicroInstrOpcode::Pop, popOps);
    }

    if (useFramePointer_)
    {
        MicroInstrOperand popFrameOps[1];
        popFrameOps[0].reg = conv.framePointer;
        instructions.insertSyntheticBefore(operands, insertBeforeRef, MicroInstrOpcode::Pop, popFrameOps);
    }
}

SWC_END_NAMESPACE();

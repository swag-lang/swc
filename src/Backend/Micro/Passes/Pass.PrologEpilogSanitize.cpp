#include "pch.h"
#include "Backend/Micro/Passes/Pass.PrologEpilogSanitize.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOperands.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Main/Command/CommandLine.h"
#include "Main/TaskContext.h"
#include "Support/Report/Assert.h"

// Tidies up the prologue / epilogue produced by lowering before final emission.
//
//   sanitizePrologueFramePointerSetups
//       Promotes a stray `mov fp, sp` / `lea fp, [sp]` redundantly emitted by
//       earlier stages to a single canonical setup placed right after the
//       frame-pointer push. When --force-frame-pointer is on but no setup was
//       produced, one is synthesized.
//
//   sanitizePrologueStackAdjustments
//       Coalesces consecutive `sub sp, c1` / `sub sp, c2` pairs into a single
//       subtract. Encoder conformance is re-checked so we do not produce an
//       immediate the target cannot encode.
//
//   trimUnusedStackFrame
//       Trims an unaddressed local frame to the remaining callees' shadow space
//       and alignment, or drops it completely when neither is needed.
//
//   compactUnusedStackPrefix
//       Trims a fixed call frame with no surviving stack access, or rebases
//       allocator-owned spills above its unused prefix without moving ABI
//       argument slots.
//
//   layOutFrameByUse
//       Places the most used allocator homes near the stack pointer, below the
//       locals, so that more frame accesses fit a one-byte displacement.
//
//   reserveBodyCallFrame
//       Keeps one ABI call area below a local frame's saved stack base, then
//       restores the original stack address before the final argument frame.
//
//   hoistLoopCallFrame
//       Moves a balanced call frame around one call to the enclosing loop's
//       entry and exit when no other operation in that loop observes rsp.
//
//   expandLargePrologueStackAdjustments
//       Windows requires touching every guard page when growing the stack by
//       more than one page, so a function that subtracts more than 4 KiB needs
//       explicit probe loads. The expansion inserts one dummy load per page
//       between the subtract and the body so the guard pages fault in order.
//
//   expandLargeBodyStackAdjustments
//       Local frames can grow after guards have ended the entry prologue. Probe
//       before those subtracts with memory comparisons, preserving live registers
//       and letting the original subtract produce its own flags.
//
//   sanitizeEpilogueStackAdjustments
//       Same coalescing as the prologue version but applied backwards from
//       each Ret over the run of epilogue instructions.
//
//   shareIdenticalReturnTails
//       Uses one copy of an identical register-restore and stack-release tail
//       for multiple returns from the same function.

SWC_BEGIN_NAMESPACE();

namespace
{
    bool hasStackPointerOperand(const MicroInstrDef& def, const MicroInstrOperand* ops, MicroReg stackPointer, bool allowMemoryBase)
    {
        SWC_ASSERT(stackPointer.isValid() && !stackPointer.isNoBase());
        if (!ops)
            return false;

        const auto modes = def.resolvedRegModes(ops);
        for (size_t i = 0; i < modes.size(); ++i)
        {
            if (modes[i] == MicroInstrRegMode::None || ops[i].reg != stackPointer)
                continue;
            if (!allowMemoryBase || !def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) || i != def.memBaseOperandIndex)
                return true;
        }
        return false;
    }

    bool isFramePointerSetupInstruction(const CallConv& conv, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroReg stackPointer)
    {
        if (!ops || !conv.framePointer.isValid())
            return false;

        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegReg:
                return ops[0].reg == conv.framePointer && ops[1].reg == stackPointer && ops[2].opBits == MicroOpBits::B64;

            case MicroInstrOpcode::LoadAddrRegMem:
                return ops[0].reg == conv.framePointer && ops[1].reg == stackPointer && ops[2].opBits == MicroOpBits::B64;

            default:
                return false;
        }
    }

    bool isStackAdjustWithOp(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg stackPointer, MicroOp expectedOp, uint64_t& outImmediate)
    {
        outImmediate = 0;
        if (!ops || inst.op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        if (ops[0].reg != stackPointer || ops[1].opBits != MicroOpBits::B64)
            return false;
        if (ops[2].microOp != expectedOp)
            return false;

        if (ops[3].hasWideImmediateValue() && !ops[3].wideImmediateValue().fit64())
            return false;

        outImmediate = ops[3].valueU64;
        return true;
    }

    bool isPrologueInstruction(const CallConv& conv, const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg stackPointer)
    {
        if (!ops)
            return false;

        switch (inst.op)
        {
            case MicroInstrOpcode::Push:
                return true;

            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadAddrRegMem:
                return isFramePointerSetupInstruction(conv, inst, ops, stackPointer);

            case MicroInstrOpcode::LoadMemReg:
                return ops[0].reg == stackPointer;

            case MicroInstrOpcode::OpBinaryRegImm:
            {
                uint64_t immediate = 0;
                return isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Subtract, immediate);
            }

            default:
                return false;
        }
    }

    bool isEpilogueInstruction(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg stackPointer)
    {
        if (!ops)
            return false;

        switch (inst.op)
        {
            case MicroInstrOpcode::Pop:
                return true;

            case MicroInstrOpcode::LoadRegMem:
                return ops[1].reg == stackPointer;

            case MicroInstrOpcode::OpBinaryRegImm:
            {
                uint64_t immediate = 0;
                return isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Add, immediate);
            }

            default:
                return false;
        }
    }

    bool tryMergeAdjacentStackAdjust(const MicroPassContext& context, MicroInstrRef firstRef, MicroInstrRef secondRef, MicroReg stackPointer, MicroOp expectedOp)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        if (firstRef.isInvalid() || secondRef.isInvalid())
            return false;
        if (context.instructions->findPreviousInstructionRef(secondRef) != firstRef)
            return false;

        const MicroInstr* firstInst  = context.instructions->ptr(firstRef);
        const MicroInstr* secondInst = context.instructions->ptr(secondRef);
        if (!firstInst || !secondInst)
            return false;

        MicroInstrOperand*       firstOps  = firstInst->ops(*context.operands);
        const MicroInstrOperand* secondOps = secondInst->ops(*context.operands);
        if (!firstOps || !secondOps)
            return false;

        uint64_t firstImmediate  = 0;
        uint64_t secondImmediate = 0;
        if (!isStackAdjustWithOp(*firstInst, firstOps, stackPointer, expectedOp, firstImmediate))
            return false;
        if (!isStackAdjustWithOp(*secondInst, secondOps, stackPointer, expectedOp, secondImmediate))
            return false;
        if (firstImmediate > std::numeric_limits<uint64_t>::max() - secondImmediate)
            return false;

        const ApInt    originalImmediate = firstOps[3].immediateValue(64);
        const uint64_t mergedImmediate   = firstImmediate + secondImmediate;
        firstOps[3].setImmediateValue(ApInt(mergedImmediate, 64));

        if (MicroPassHelpers::violatesEncoderConformance(context, *firstInst, firstOps))
        {
            firstOps[3].setImmediateValue(originalImmediate);
            return false;
        }

        context.instructions->erase(secondRef);
        return true;
    }

    bool sanitizePrologueFramePointerSetups(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        if (!conv.framePointer.isValid())
            return false;

        // Establish the frame pointer only AFTER the stack frame is fully shaped (all nonvolatile pushes
        // and the stack subtract), as `mov fp, sp`, so the frame register equals the final post-prologue
        // stack pointer. UWOP_SET_FPREG then encodes FrameOffset 0 -- a relation (`fp == final_sp`) that
        // actually holds, for ANY frame size (no <= 240 / 16-multiple constraint) -- so the function is
        // walkable by strict unwinders (Visual Studio, lldb) as well as by the OS unwinder used for
        // compile-time `#run`/`#test` execution. The legacy form placed `mov fp, sp` at the top, before
        // the pushes/subtract, leaving fp at `entry_sp - sizeof(void*)` while UWOP_SET_FPREG still claimed
        // FrameOffset 0: the OS unwinder tolerated the lie, but Visual Studio and lldb rejected the frame
        // (callers shown as external code / the call stack failed to walk). Anchoring fp at the final
        // stack pointer is also what makes functions that lower their argument area with a dynamic
        // `sub sp` in the body unwindable at all: the unwinder recovers `sp = fp` independently of the
        // current, dynamically lowered stack pointer (a frame register is required; FPO cannot describe
        // those frames).
        //
        // The body was generated assuming fp sits at the saved-fp slot (entry_sp - sizeof(void*)), i.e.
        // `frameDelta` bytes ABOVE the final stack pointer, and addresses stack arguments as `[fp + disp]`
        // under that assumption. Since fp is now `frameDelta` lower, each frame-pointer-relative access is
        // re-anchored by adding frameDelta to its displacement so it still reaches the same address.
        SmallVector<MicroInstrRef, 2> framePointerSetupRefs;
        MicroInstrRef                 framePointerPushRef = MicroInstrRef::invalid();
        MicroInstrRef                 afterStackShapeRef  = MicroInstrRef::invalid();
        uint64_t                      frameDelta          = 0;
        bool                          seenPrologueStore   = false;

        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstrOperand* ops = it->ops(*context.operands);
            if (!isPrologueInstruction(conv, *it, ops, conv.stackPointer))
                break;

            if (it->op == MicroInstrOpcode::Push)
            {
                auto nextIt = it;
                ++nextIt;

                if (ops && ops[0].reg == conv.framePointer && framePointerPushRef.isInvalid())
                    framePointerPushRef = it.current;
                else
                    frameDelta += sizeof(uint64_t);

                afterStackShapeRef = nextIt.current;
                continue;
            }

            if (it->op == MicroInstrOpcode::LoadMemReg)
            {
                seenPrologueStore = true;
                continue;
            }

            uint64_t subtractImmediate = 0;
            if (isStackAdjustWithOp(*it, ops, conv.stackPointer, MicroOp::Subtract, subtractImmediate))
            {
                // A subtract after the saved-register stores is the body's own
                // (its frame, its spill area, a call adjust) — the prologue's
                // stack shape ended with the stores. The frame pointer must
                // anchor above such subtracts: the unwinder recovers the stack
                // pointer from it, which is what keeps a frame walkable no
                // matter how the body moves the stack pointer afterwards, and
                // the unwind scanner can only describe the setup while it is
                // still inside the tracked prologue.
                if (seenPrologueStore)
                    break;

                frameDelta += subtractImmediate;

                auto nextIt = it;
                ++nextIt;
                afterStackShapeRef = nextIt.current;
                continue;
            }

            if (isFramePointerSetupInstruction(conv, *it, ops, conv.stackPointer))
                framePointerSetupRefs.push_back(it.current);
        }

        const bool hasFramePointerSetup = !framePointerSetupRefs.empty();
        if (!hasFramePointerSetup && !context.forceFramePointer)
            return false;

        const MicroInstrRef insertBeforeRef = afterStackShapeRef;
        if (!insertBeforeRef.isValid())
            return false;

        // Re-anchor every frame-pointer-relative memory access from the old fp (saved-fp slot) to the new
        // fp (final stack pointer), which is frameDelta lower: `[fp + disp]` -> `[fp + disp + frameDelta]`.
        if (frameDelta != 0)
        {
            for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
            {
                const MicroInstrDef& def = MicroInstr::info(it->op);
                if (!def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands))
                    continue;
                MicroInstrOperand* ops = it->ops(*context.operands);
                if (!ops || ops[def.memBaseOperandIndex].reg != conv.framePointer)
                    continue;
                ops[def.memOffsetOperandIndex].valueU64 += frameDelta;
            }
        }

        constexpr auto setupOpcode = MicroInstrOpcode::LoadRegReg;

        const auto setFrameOps = MicroOperands::regReg(conv.framePointer, conv.stackPointer, MicroOpBits::B64);

        context.instructions->insertSyntheticBefore(*context.operands, insertBeforeRef, setupOpcode, setFrameOps);

        bool changed = true;
        for (const MicroInstrRef ref : framePointerSetupRefs)
            changed |= context.instructions->erase(ref);

        return changed;
    }

    bool sanitizePrologueStackAdjustments(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        bool changedAny = false;
        bool retry      = true;
        while (retry)
        {
            retry     = false;
            auto view = context.instructions->view();
            for (auto it = view.begin(); it != view.end(); ++it)
            {
                const MicroInstrOperand* ops = it->ops(*context.operands);
                if (!isPrologueInstruction(conv, *it, ops, conv.stackPointer))
                    return changedAny;

                auto nextIt = it;
                ++nextIt;
                if (nextIt == view.end())
                    return changedAny;

                const MicroInstrOperand* nextOps = nextIt->ops(*context.operands);
                if (!isPrologueInstruction(conv, *nextIt, nextOps, conv.stackPointer))
                    return changedAny;

                if (tryMergeAdjacentStackAdjust(context, it.current, nextIt.current, conv.stackPointer, MicroOp::Subtract))
                {
                    changedAny = true;
                    retry      = true;
                    break;
                }
            }
        }

        return changedAny;
    }

    // The release run in front of a Ret: stack adds, then the pops of the saved
    // registers. True when `addRef` starts such a run.
    bool isFrameRelease(const MicroPassContext& context, const MicroInstrRef addRef)
    {
        auto walker = MicroStorage::Iterator{context.instructions, addRef};
        for (++walker; walker.current.isValid(); ++walker)
        {
            const MicroInstr* inst = &*walker;
            if (inst->op == MicroInstrOpcode::Ret)
                return true;
            if (inst->op == MicroInstrOpcode::Pop || inst->op == MicroInstrOpcode::Nop)
                continue;
            return false;
        }

        return false;
    }

    // Allocation decides which nonvolatile registers the prologue saves, and the
    // post-allocation peephole can still forward every use of one away: an
    // argument copied into rsi whose readers now read rcx. LLVM computes the
    // callee-saved set from the final code (determineCalleeSaves runs after
    // every rewrite of the function body), so a save the body no longer needs is
    // dropped here. The subtract grows by the freed slot: the final stack
    // pointer, every stack-relative offset, the frame-pointer anchor and the call
    // alignment all stay exactly as they were.
    bool eraseUnusedRegisterSaves(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        const MicroReg stackPointer = conv.stackPointer;

        struct Save
        {
            MicroInstrRef              pushRef = MicroInstrRef::invalid();
            MicroReg                   reg;
            bool                       used = false;
            SmallVector<MicroInstrRef> popRefs;
        };

        SmallVector<Save>          saves;
        MicroInstrRef              frameRef   = MicroInstrRef::invalid();
        uint64_t                   frameSize  = 0;
        bool                       inEntryRun = true;
        size_t                     numUnused  = 0;
        SmallVector<MicroInstrRef> rets;
        const auto                 markUsed = [&](const MicroReg reg) {
            for (Save& save : saves)
            {
                if (save.used || save.reg != reg)
                    continue;
                save.used = true;
                --numUnused;
            }
        };

        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstr& inst = *it;
            if (inst.op == MicroInstrOpcode::Nop || inst.op == MicroInstrOpcode::Label)
                continue;
            const MicroInstrOperand* ops = inst.ops(*context.operands);

            uint64_t immediate = 0;
            if (inEntryRun)
            {
                if (inst.op == MicroInstrOpcode::Push && ops && frameRef.isInvalid())
                {
                    // The frame-pointer save anchors the frame; it is never dropped.
                    if (ops[0].reg != conv.framePointer)
                        saves.push_back({.pushRef = it.current, .reg = ops[0].reg});
                    continue;
                }

                if (frameRef.isInvalid() && isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Subtract, immediate))
                {
                    frameRef  = it.current;
                    frameSize = immediate;
                    continue;
                }

                if (saves.empty() || frameRef.isInvalid())
                    return false;
                inEntryRun = false;
                numUnused  = saves.size();
            }

            // Every save is needed: the rest of the function cannot free one.
            if (!numUnused)
                return false;

            if (inst.op == MicroInstrOpcode::Ret)
            {
                rets.push_back(it.current);
                continue;
            }

            // A pop restores a save only inside the release run of a Ret.
            if (inst.op == MicroInstrOpcode::Pop && ops)
            {
                bool matched = false;
                for (Save& save : saves)
                {
                    if (save.reg == ops[0].reg && isFrameRelease(context, it.current))
                    {
                        save.popRefs.push_back(it.current);
                        matched = true;
                    }
                }

                if (!matched)
                    markUsed(ops[0].reg);
                continue;
            }

            const MicroInstrFlags flags = MicroInstr::info(inst.op).flags;
            if (flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                (context.encoder && flags.has(MicroInstrFlagsE::EncoderRegUseDef)))
            {
                const MicroInstrUseDef useDef = inst.collectUseDef(*context.operands, context.encoder);
                for (const MicroReg reg : useDef.uses)
                    markUsed(reg);
                for (const MicroReg reg : useDef.defs)
                    markUsed(reg);
            }
            else if (ops)
            {
                const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] != MicroInstrRegMode::None)
                        markUsed(ops[i].reg);
                }
            }
        }

        if (inEntryRun || rets.empty())
            return false;

        // Each Ret is released by `add sp, frame` followed by the pops.
        SmallVector<MicroInstrRef> releaseRefs;
        for (const MicroInstrRef retRef : rets)
        {
            auto walker = MicroStorage::Iterator{context.instructions, retRef};
            --walker;
            while (walker.current.isValid())
            {
                const MicroInstr* inst = &*walker;
                if (!inst || (inst->op != MicroInstrOpcode::Pop && inst->op != MicroInstrOpcode::Nop))
                    break;
                --walker;
            }

            const MicroInstrRef ref       = walker.current;
            const MicroInstr*   release   = ref.isValid() ? &*walker : nullptr;
            uint64_t            immediate = 0;
            if (!release || !isStackAdjustWithOp(*release, release->ops(*context.operands), stackPointer, MicroOp::Add, immediate) || immediate != frameSize)
                return false;
            releaseRefs.push_back(ref);
        }

        uint64_t freed = 0;
        for (const Save& save : saves)
        {
            if (!save.used && save.popRefs.size() == rets.size())
                freed += sizeof(uint64_t);
        }

        if (!freed)
            return false;

        // Grow the subtract and every release first: an immediate the encoder
        // refuses leaves the function untouched.
        const auto growAdjust = [&context](const MicroInstrRef ref, const uint64_t newSize) {
            const MicroInstr*  inst = context.instructions->ptr(ref);
            MicroInstrOperand* ops  = inst->ops(*context.operands);
            const ApInt        old  = ops[3].immediateValue(64);
            ops[3].setImmediateValue(ApInt(newSize, 64));
            if (!MicroPassHelpers::violatesEncoderConformance(context, *inst, ops))
                return true;
            ops[3].setImmediateValue(old);
            return false;
        };

        if (!growAdjust(frameRef, frameSize + freed))
            return false;
        for (const MicroInstrRef ref : releaseRefs)
            SWC_INTERNAL_CHECK(growAdjust(ref, frameSize + freed));

        for (const Save& save : saves)
        {
            if (save.used || save.popRefs.size() != rets.size())
                continue;
            context.instructions->erase(save.pushRef);
            for (const MicroInstrRef ref : save.popRefs)
                context.instructions->erase(ref);
        }

        return true;
    }

    // Once every local lives in a register, keep only the space needed by the
    // remaining calls. A non-leaf retains the original alignment and each
    // callee's shadow space; a leaf needs neither. Any surviving stack address
    // or dynamic adjustment rejects the rewrite before changing the frame.
    bool trimUnusedStackFrame(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        if (context.forceFramePointer)
            return false;

        const MicroReg             stackPointer = conv.stackPointer;
        MicroInstrRef              frameRef     = MicroInstrRef::invalid();
        uint64_t                   frameSize    = 0;
        uint32_t                   numRets      = 0;
        bool                       inEntryRun   = true;
        SmallVector<MicroInstrRef> releaseRefs;
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstr& inst = *it;
            if (inst.op == MicroInstrOpcode::Nop || inst.op == MicroInstrOpcode::Label)
                continue;
            const MicroInstrOperand* ops = inst.ops(*context.operands);

            uint64_t immediate = 0;
            if (inEntryRun)
            {
                if (inst.op == MicroInstrOpcode::Push)
                    continue;
                if (frameRef.isInvalid() && isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Subtract, immediate))
                {
                    frameRef  = it.current;
                    frameSize = immediate;
                    continue;
                }

                if (frameRef.isInvalid())
                    return false;
                inEntryRun = false;
            }

            if (inst.op == MicroInstrOpcode::Ret)
            {
                ++numRets;
                continue;
            }

            if (inst.op == MicroInstrOpcode::Pop)
                continue;

            if (isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Add, immediate))
            {
                if (immediate != frameSize || !isFrameRelease(context, it.current))
                    return false;
                releaseRefs.push_back(it.current);
                continue;
            }

            if (inst.op == MicroInstrOpcode::Push || isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Subtract, immediate))
                return false;

            // Any access through the stack pointer keeps the whole frame, and most frames have one early.
            const MicroInstrDef& def = MicroInstr::info(inst.op);
            if (ops && def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && ops[def.memBaseOperandIndex].reg == stackPointer)
                return false;
        }

        // A pop outside a release run would read a slot the pushes did not
        // write; isFrameRelease only admits pops between a release and its Ret.
        if (frameRef.isInvalid() || numRets == 0 || releaseRefs.size() != numRets)
            return false;

        uint64_t retainedSize = 0;
        if (!MicroPrologEpilogSanitizePass::unaddressedFrameRetainedSize(context, conv, frameSize, retainedSize) || retainedSize == frameSize)
            return false;
        if (retainedSize)
        {
            context.instructions->ptr(frameRef)->ops(*context.operands)[3].setImmediateValue(ApInt(retainedSize, 64));
            for (const MicroInstrRef ref : releaseRefs)
                context.instructions->ptr(ref)->ops(*context.operands)[3].setImmediateValue(ApInt(retainedSize, 64));
        }
        else
        {
            context.instructions->erase(frameRef);
            for (const MicroInstrRef ref : releaseRefs)
                context.instructions->erase(ref);
        }
        return true;
    }

    // Register allocation can leave a frame with no surviving stack access,
    // or with only spill slots far above the outgoing call area. Keep the ABI
    // shadow and call alignment; move only allocator-owned slots when present.
    // Outgoing argument slots have fixed offsets from rsp and must not move.
    // An address of the frame or a dynamic stack adjustment needs a fuller
    // layout analysis, so neither participates in this conservative rewrite.
    bool compactUnusedStackPrefix(const MicroPassContext& context, const CallConv& conv)
    {
        if (context.forceFramePointer || context.debugStackBasePhysReg.isValid() || context.localStackBaseFolded ||
            !conv.stackShadowSpace || !conv.stackAlignment)
            return false;

        enum class Phase : uint8_t
        {
            Entry,
            Body,
            Exit,
            Done
        };
        Phase         phase       = Phase::Entry;
        MicroInstrRef frameRef    = MicroInstrRef::invalid();
        MicroInstrRef releaseRef  = MicroInstrRef::invalid();
        uint64_t      frameSize   = 0;
        uint64_t      firstOffset = UINT64_MAX;
        bool          hasCall     = false;
        struct StackAccess
        {
            MicroInstrRef ref;
            uint8_t       offsetIndex;
        };
        SmallVector<StackAccess> accesses;

        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstr& inst = *it;
            if (inst.op == MicroInstrOpcode::Nop || inst.op == MicroInstrOpcode::Label)
                continue;
            MicroInstrOperand* ops    = inst.ops(*context.operands);
            uint64_t           adjust = 0;

            if (phase == Phase::Entry)
            {
                if (inst.op == MicroInstrOpcode::Push)
                    continue;
                if (!isStackAdjustWithOp(inst, ops, conv.stackPointer, MicroOp::Subtract, adjust) ||
                    adjust < conv.stackShadowSpace + conv.stackAlignment)
                    return false;
                frameRef  = it.current;
                frameSize = adjust;
                phase     = Phase::Body;
                continue;
            }
            if (phase == Phase::Body && isStackAdjustWithOp(inst, ops, conv.stackPointer, MicroOp::Add, adjust))
            {
                if (adjust != frameSize)
                    return false;
                releaseRef = it.current;
                phase      = Phase::Exit;
                continue;
            }
            if (phase == Phase::Exit)
            {
                if (inst.op == MicroInstrOpcode::Pop)
                    continue;
                if (inst.op != MicroInstrOpcode::Ret)
                    return false;
                phase = Phase::Done;
                continue;
            }
            if (phase != Phase::Body || inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop || inst.op == MicroInstrOpcode::Ret)
                return false;

            const MicroInstrDef& def = MicroInstr::info(inst.op);
            hasCall |= def.flags.has(MicroInstrFlagsE::IsCallInstruction);
            const bool directAccess = ops && def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) &&
                                      ops[def.memBaseOperandIndex].reg == conv.stackPointer;
            if (directAccess)
            {
                if (inst.op == MicroInstrOpcode::LoadAddrRegMem || inst.op == MicroInstrOpcode::LoadAddrAmcRegMem ||
                    ops[def.memOffsetOperandIndex].valueU64 > INT32_MAX)
                    return false;
                if (inst.op != MicroInstrOpcode::LoadMemReg && inst.op != MicroInstrOpcode::LoadRegMem && inst.op != MicroInstrOpcode::StoreZero32MemReg)
                    return false;
                const uint64_t offset = ops[def.memOffsetOperandIndex].valueU64;
                const uint64_t width  = std::max<uint64_t>(getNumBytes(ops[2].opBits), def.fixedMemoryBytes);
                if (context.spillAreaLo >= context.spillAreaHi ||
                    offset < context.spillAreaLo || offset > context.spillAreaHi || width > context.spillAreaHi - offset)
                    return false;
                firstOffset = std::min(firstOffset, ops[def.memOffsetOperandIndex].valueU64);
                accesses.push_back({it.current, def.memOffsetOperandIndex});
            }

            if (hasStackPointerOperand(def, ops, conv.stackPointer, true))
                return false;
        }

        if (phase != Phase::Done || frameRef.isInvalid() || releaseRef.isInvalid())
            return false;

        uint64_t delta = 0;
        if (accesses.empty())
        {
            if (!hasCall || frameSize < conv.stackShadowSpace)
                return false;
            delta = ((frameSize - conv.stackShadowSpace) / conv.stackAlignment) * conv.stackAlignment;
        }
        else
        {
            if (firstOffset < conv.stackShadowSpace + conv.stackAlignment)
                return false;
            delta = ((firstOffset - conv.stackShadowSpace) / conv.stackAlignment) * conv.stackAlignment;
        }
        if (!delta || delta >= frameSize)
            return false;

        for (const StackAccess access : accesses)
            context.instructions->ptr(access.ref)->ops(*context.operands)[access.offsetIndex].valueU64 -= delta;
        context.instructions->ptr(frameRef)->ops(*context.operands)[3].setImmediateValue(ApInt(frameSize - delta, 64));
        context.instructions->ptr(releaseRef)->ops(*context.operands)[3].setImmediateValue(ApInt(frameSize - delta, 64));
        return true;
    }

    // The allocator reserves its homes above the locals, where most displacements need four
    // bytes. Gather the most used homes just below the locals instead, as many as let the
    // largest number of accesses use a one-byte displacement, and sort the homes by use.
    // Outgoing arguments, incoming arguments and saved registers keep their place, and the
    // locals move as one block, so an address that walks from one local to its end stays valid.
    bool layOutFrameByUse(const MicroPassContext& context, const CallConv& conv)
    {
        constexpr uint64_t blockSize = 16;
        constexpr uint64_t cellSize  = 8;
        constexpr uint64_t nearEnd   = 128;
        if (context.forceFramePointer || context.debugStackBasePhysReg.isValid() || context.debugStackBaseVirtualReg.isValid() || context.spillFrameEntryLo >= context.spillFrameEntryHi)
            return false;
        if (context.localStackBaseFolded && !context.foldedLocalsOwnAllAddresses)
            return false;

        // The entry: register saves, then the allocations. The body starts after the last one.
        const MicroReg stackPointer = conv.stackPointer;
        MicroInstrRef  frameRef     = MicroInstrRef::invalid();
        uint64_t       depth        = 0;
        uint64_t       frameSize    = 0;
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstr&        inst   = *it;
            const MicroInstrOperand* ops    = inst.ops(*context.operands);
            uint64_t                 adjust = 0;
            if (inst.op == MicroInstrOpcode::Push)
                depth += conv.stackSlotSize();
            else if (isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Subtract, adjust))
            {
                depth += adjust;
                frameSize = adjust;
                frameRef  = it.current;
            }
            else if (inst.op != MicroInstrOpcode::Nop && (inst.op != MicroInstrOpcode::LoadMemReg || ops[0].reg != stackPointer || !ops[1].reg.isFloat()))
                break;
        }
        if (frameRef.isInvalid() || depth > INT32_MAX)
            return false;

        const int64_t homesLo = context.spillFrameEntryLo + static_cast<int64_t>(depth);
        const int64_t homesHi = context.spillFrameEntryHi + static_cast<int64_t>(depth);
        if (homesLo < 0 || homesHi > static_cast<int64_t>(frameSize) || (homesHi - homesLo) % blockSize)
            return false;
        const auto homesOffset  = static_cast<uint64_t>(homesLo);
        const auto homesEnd     = static_cast<uint64_t>(homesHi);
        const auto localsOffset = context.localStackBaseFolded ? context.foldedLocalsOffset : homesOffset;
        // Every home and local keeps its alignment when it moves by whole blocks.
        if (localsOffset > homesOffset || (homesOffset - localsOffset) % blockSize)
            return false;

        struct Access
        {
            MicroInstrRef ref;
            uint8_t       offsetIndex = 0;
            bool          home        = false;
            bool          local       = false;
        };
        struct Block
        {
            // The cells the block takes over, in order.
            uint32_t cells[2] = {};
            uint32_t uses     = 0;
        };
        SmallVector<Access>   accesses;
        SmallVector<uint32_t> cellUses;
        SmallVector<bool>     pairedCells;
        cellUses.resize((homesEnd - homesOffset) / cellSize, 0);
        pairedCells.resize(cellUses.size() / 2, false);

        bool inRelease = false;
        auto it        = MicroStorage::Iterator{context.instructions, frameRef};
        for (++it; it.current.isValid(); ++it)
        {
            const MicroInstr& inst = *it;
            if (inst.op == MicroInstrOpcode::Nop)
                continue;
            const MicroInstrOperand* ops    = inst.ops(*context.operands);
            uint64_t                 adjust = 0;
            if (inRelease)
            {
                if (inst.op == MicroInstrOpcode::Ret)
                    inRelease = false;
                else if (inst.op != MicroInstrOpcode::Pop && !isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Add, adjust) &&
                         (inst.op != MicroInstrOpcode::LoadRegMem || ops[1].reg != stackPointer || !ops[0].reg.isFloat()))
                    return false;
                continue;
            }
            if (isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Add, adjust))
            {
                if (adjust != frameSize)
                    return false;
                inRelease = true;
                continue;
            }
            if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop || inst.op == MicroInstrOpcode::Ret)
                return false;
            if (!ops)
                continue;

            const MicroInstrDef&        info  = MicroInstr::info(inst.op);
            const auto                  modes = info.resolvedRegModes(ops);
            MicroPassHelpers::AmcLayout amcLayout;
            const bool                  amc         = MicroPassHelpers::amcLayoutFor(amcLayout, inst.op);
            const bool                  memForm     = info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands);
            const uint8_t               baseIndex   = amc ? amcLayout.baseIdx : info.memBaseOperandIndex;
            const uint8_t               offsetIndex = amc ? amcLayout.addIdx : info.memOffsetOperandIndex;
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if (modes[i] == MicroInstrRegMode::None || ops[i].reg != stackPointer)
                    continue;
                if (modes[i] != MicroInstrRegMode::Use || (!amc && !memForm) || i != baseIndex)
                    return false;

                const uint64_t offset = ops[offsetIndex].valueU64;
                if (amc || inst.op == MicroInstrOpcode::LoadAddrRegMem)
                {
                    // Only locals have their address taken, whatever negative bias it carries.
                    // Past their end, it may also be the address of an incoming argument.
                    if (!context.localStackBaseFolded || static_cast<int64_t>(offset) > static_cast<int64_t>(homesOffset))
                        return false;
                    accesses.push_back({.ref = it.current, .offsetIndex = offsetIndex, .local = true});
                    continue;
                }

                uint64_t width = std::max<uint64_t>(info.fixedMemoryBytes, info.flags.has(MicroInstrFlagsE::Fixed128BitOperands) ? 16 : 0);
                for (uint32_t remaining = info.opBitsMask; remaining; remaining &= remaining - 1)
                    width = std::max<uint64_t>(width, getNumBytes(ops[std::countr_zero(remaining)].opBits));
                if (!width || offset > INT32_MAX)
                    return false;
                if (offset >= homesEnd || offset + width <= localsOffset)
                    continue;
                if (offset >= localsOffset && offset + width <= homesOffset)
                {
                    accesses.push_back({.ref = it.current, .offsetIndex = offsetIndex, .local = true});
                    continue;
                }
                if (offset < homesOffset || offset + width > homesEnd)
                    return false;

                const uint64_t first = (offset - homesOffset) / cellSize;
                const uint64_t last  = (offset - homesOffset + width - 1) / cellSize;
                if (first != last)
                {
                    if (first % 2 || last != first + 1)
                        return false;
                    pairedCells[first / 2] = true;
                }
                ++cellUses[first];
                accesses.push_back({.ref = it.current, .offsetIndex = offsetIndex, .home = true});
            }
        }
        if (inRelease || accesses.empty())
            return false;

        // A 16-byte home is one block; the others pair up in order of use.
        SmallVector<Block>    blocks;
        SmallVector<uint32_t> singles;
        for (uint32_t block = 0; block < pairedCells.size(); ++block)
        {
            const uint32_t cell = block * 2;
            if (pairedCells[block])
                blocks.push_back({.cells = {cell, cell + 1}, .uses = cellUses[cell] + cellUses[cell + 1]});
            else
            {
                singles.push_back(cell);
                singles.push_back(cell + 1);
            }
        }
        std::ranges::stable_sort(singles, std::ranges::greater{}, [&](const uint32_t cell) { return cellUses[cell]; });
        for (size_t i = 0; i < singles.size(); i += 2)
            blocks.push_back({.cells = {singles[i], singles[i + 1]}, .uses = cellUses[singles[i]] + cellUses[singles[i + 1]]});
        std::ranges::stable_sort(blocks, std::ranges::greater{}, &Block::uses);

        // Try every number of blocks below the locals that can still leave one of them near.
        const uint64_t localsSize  = homesOffset - localsOffset;
        const auto     blockOffset = [&](const size_t index, const size_t below) {
            return localsOffset + index * blockSize + (index < below ? 0 : localsSize);
        };
        const auto operandOf = [&](const Access& access) -> MicroInstrOperand& {
            return context.instructions->ptr(access.ref)->ops(*context.operands)[access.offsetIndex];
        };
        size_t currentShort = 0;
        for (const Access& access : accesses)
            currentShort += static_cast<int64_t>(operandOf(access).valueU64) < static_cast<int64_t>(nearEnd);
        size_t       bestShort = currentShort;
        size_t       bestBelow = 0;
        bool         found     = false;
        const size_t maxBelow  = localsSize ? std::min<size_t>(blocks.size(), nearEnd / blockSize) : 0;
        for (size_t below = 0; below <= maxBelow; ++below)
        {
            size_t shortCount = 0;
            for (const Access& access : accesses)
                shortCount += access.local && static_cast<int64_t>(operandOf(access).valueU64 + below * blockSize) < static_cast<int64_t>(nearEnd);
            for (size_t i = 0; i < blocks.size() && blockOffset(i, below) < nearEnd; ++i)
            {
                shortCount += cellUses[blocks[i].cells[0]];
                if (blockOffset(i, below) + cellSize < nearEnd)
                    shortCount += cellUses[blocks[i].cells[1]];
            }
            if (shortCount <= bestShort)
                continue;
            bestShort = shortCount;
            bestBelow = below;
            found     = true;
        }
        if (!found)
            return false;

        SmallVector<uint64_t> cellOffsets;
        cellOffsets.resize(cellUses.size(), 0);
        for (size_t i = 0; i < blocks.size(); ++i)
        {
            for (uint32_t half = 0; half < 2; ++half)
                cellOffsets[blocks[i].cells[half]] = blockOffset(i, bestBelow) + half * cellSize;
        }
        for (const Access& access : accesses)
        {
            uint64_t& offset = operandOf(access).valueU64;
            if (access.home)
                offset = cellOffsets[(offset - homesOffset) / cellSize] + (offset - homesOffset) % cellSize;
            else
                offset += bestBelow * blockSize;
        }
        return true;
    }

    // A local frame based on a saved copy of rsp can keep a call frame
    // permanently below that copy. Calls in the body then need no per-call
    // sub/add pair. A later argument frame gives the reserve back before its
    // own contents are addressed, so its rsp and the epilogue stay unchanged.
    bool reserveBodyCallFrame(const MicroPassContext& context, const CallConv& conv)
    {
        if (!context.encoder || conv.stackAlignment != 16 || !conv.framePointer.isValid())
            return false;

        const uint64_t                                                                                        reserve = ABICall::computeCallStackAdjust(context.callConvKind, 0);
        SmallVector<MicroInstrRef, MicroOptimizationLimits::PrologEpilogSanitize::K_MAX_FRAME_SETUP_SCAN + 1> order;
        const auto                                                                                            view  = context.instructions->view();
        auto                                                                                                  it    = view.begin();
        const auto                                                                                            endIt = view.end();
        // The body shape below can only start in the first 32 instructions.
        // Avoid collecting the rest of a function when that prefix cannot match.
        for (; it != endIt && order.size() < MicroOptimizationLimits::PrologEpilogSanitize::K_MAX_FRAME_SETUP_SCAN + 1; ++it)
            order.push_back(it.current);
        if (order.size() < 12)
            return false;

        const auto get = [&](size_t index) -> const MicroInstr* {
            return index < order.size() ? context.instructions->ptr(order[index]) : nullptr;
        };
        const auto opsAt = [&](size_t index) -> const MicroInstrOperand* {
            const MicroInstr* inst = get(index);
            return inst ? inst->ops(*context.operands) : nullptr;
        };

        // The frame-pointer setup must precede the body allocation. The local
        // base copy keeps pointing at the old local frame when rsp moves down.
        size_t   bodyBase        = order.size();
        uint64_t frameSize       = 0;
        bool     sawFramePointer = false;
        for (size_t i = 0; i + 1 < order.size() && i < MicroOptimizationLimits::PrologEpilogSanitize::K_MAX_FRAME_SETUP_SCAN; ++i)
        {
            const MicroInstr*        inst = get(i);
            const MicroInstrOperand* ops  = opsAt(i);
            if (inst && isFramePointerSetupInstruction(conv, *inst, ops, conv.stackPointer))
            {
                sawFramePointer = true;
                continue;
            }
            uint64_t                 adjust  = 0;
            const MicroInstr*        next    = get(i + 1);
            const MicroInstrOperand* nextOps = opsAt(i + 1);
            if (sawFramePointer && inst && isStackAdjustWithOp(*inst, ops, conv.stackPointer, MicroOp::Subtract, adjust) &&
                adjust >= reserve && adjust <= INT32_MAX - reserve && adjust % conv.stackAlignment == 0 &&
                next && next->op == MicroInstrOpcode::LoadRegReg &&
                nextOps && nextOps[1].reg == conv.stackPointer && nextOps[0].reg != conv.framePointer &&
                nextOps[0].reg.isInt() && nextOps[2].opBits == MicroOpBits::B64)
            {
                bodyBase  = i + 1;
                frameSize = adjust;
                break;
            }
        }
        if (bodyBase == order.size())
            return false;
        for (; it != endIt; ++it)
            order.push_back(it.current);
        if (bodyBase + 1 >= order.size())
            return false;

        struct Access
        {
            MicroInstrRef ref;
            uint8_t       offsetIndex;
            uint64_t      newOffset;
        };
        SmallVector<Access>        accesses;
        SmallVector<MicroInstrRef> callAdjusts;
        size_t                     tailStart    = order.size();
        size_t                     finalAdd     = order.size();
        uint64_t                   tailSubtract = 0;
        uint32_t                   retCount     = 0;
        uint32_t                   foldedCalls  = 0;
        for (size_t i = bodyBase + 1; i < order.size(); ++i)
        {
            const MicroInstr*        inst = get(i);
            const MicroInstrOperand* ops  = opsAt(i);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::Ret)
            {
                if (finalAdd == order.size())
                    return false;
                ++retCount;
                continue;
            }
            if (finalAdd != order.size())
            {
                if (inst->op != MicroInstrOpcode::Nop &&
                    !isEpilogueInstruction(*inst, ops, conv.stackPointer))
                    return false;
                continue;
            }

            uint64_t adjust = 0;
            if (isStackAdjustWithOp(*inst, ops, conv.stackPointer, MicroOp::Subtract, adjust))
            {
                if (tailStart != order.size())
                {
                    if (finalAdd != order.size() || adjust > UINT64_MAX - tailSubtract)
                        return false;
                    tailSubtract += adjust;
                    continue;
                }
                if (adjust != reserve)
                {
                    if (adjust <= reserve)
                        return false;
                    tailStart    = i;
                    tailSubtract = adjust;
                    continue;
                }

                // The simple call frame may contain register argument setup,
                // but no stack access, label or second call before its release.
                bool   sawCall = false;
                size_t release = i + 1;
                for (; release < order.size(); ++release)
                {
                    const MicroInstr*        step          = get(release);
                    const MicroInstrOperand* stepOps       = opsAt(release);
                    uint64_t                 releaseAmount = 0;
                    if (step && isStackAdjustWithOp(*step, stepOps, conv.stackPointer, MicroOp::Add, releaseAmount))
                    {
                        if (releaseAmount == reserve && sawCall)
                            break;
                        return false;
                    }
                    if (!step || step->op == MicroInstrOpcode::Label || step->op == MicroInstrOpcode::JumpCond ||
                        step->op == MicroInstrOpcode::Ret || step->op == MicroInstrOpcode::Push || step->op == MicroInstrOpcode::Pop ||
                        isStackAdjustWithOp(*step, stepOps, conv.stackPointer, MicroOp::Subtract, releaseAmount))
                        return false;
                    if (MicroInstr::info(step->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                    {
                        if (sawCall)
                            return false;
                        sawCall = true;
                        continue;
                    }
                    if (hasStackPointerOperand(MicroInstr::info(step->op), stepOps, conv.stackPointer, false))
                        return false;
                }
                if (release >= order.size())
                    return false;
                callAdjusts.push_back(order[i]);
                callAdjusts.push_back(order[release]);
                ++foldedCalls;
                i = release;
                continue;
            }

            if (isStackAdjustWithOp(*inst, ops, conv.stackPointer, MicroOp::Add, adjust))
            {
                if (tailStart == order.size() || finalAdd != order.size() ||
                    frameSize > UINT64_MAX - tailSubtract || adjust != frameSize + tailSubtract)
                    return false;
                finalAdd = i;
                continue;
            }

            if (tailStart != order.size())
            {
                if (finalAdd == order.size() && (inst->op == MicroInstrOpcode::Label || inst->op == MicroInstrOpcode::JumpCond))
                    return false;
                continue;
            }

            if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                inst->op == MicroInstrOpcode::Push || inst->op == MicroInstrOpcode::Pop)
                return false;
            const MicroInstrDef& def    = MicroInstr::info(inst->op);
            const bool           direct = ops && def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && ops[def.memBaseOperandIndex].reg == conv.stackPointer;
            if (direct)
            {
                if ((inst->op != MicroInstrOpcode::LoadRegMem && inst->op != MicroInstrOpcode::LoadMemReg && inst->op != MicroInstrOpcode::StoreZero32MemReg) ||
                    inst->numOperands != 4 || ops[def.memOffsetOperandIndex].valueU64 > frameSize ||
                    std::max<uint64_t>(getNumBytes(ops[2].opBits), def.fixedMemoryBytes) > frameSize - ops[def.memOffsetOperandIndex].valueU64)
                    return false;
                MicroInstrOperand candidate[4];
                std::copy_n(ops, 4, candidate);
                candidate[def.memOffsetOperandIndex].valueU64 += reserve;
                if (MicroPassHelpers::violatesEncoderConformance(context, *inst, candidate))
                    return false;
                accesses.push_back({order[i], def.memOffsetOperandIndex, candidate[def.memOffsetOperandIndex].valueU64});
            }
            if (hasStackPointerOperand(def, ops, conv.stackPointer, true))
                return false;
        }

        if (!foldedCalls || tailStart == order.size() || finalAdd == order.size() || retCount != 1 ||
            finalAdd <= tailStart || finalAdd + 1 >= order.size())
            return false;
        const MicroInstr*        tail    = get(tailStart);
        const MicroInstrOperand* tailOps = opsAt(tailStart);
        MicroInstrOperand        tailCandidate[4];
        std::copy_n(tailOps, 4, tailCandidate);
        tailCandidate[3].setImmediateValue(ApInt(tailOps[3].valueU64 - reserve, 64));
        if (MicroPassHelpers::violatesEncoderConformance(context, *tail, tailCandidate))
            return false;

        for (const Access& access : accesses)
            context.instructions->ptr(access.ref)->ops(*context.operands)[access.offsetIndex].valueU64 = access.newOffset;
        context.instructions->ptr(order[tailStart])->ops(*context.operands)[3] = tailCandidate[3];
        for (const MicroInstrRef ref : callAdjusts)
            context.instructions->erase(ref);

        // The reserve goes right after the saved stack base. The instruction that
        // followed the base may be a call-frame subtract erased just above, so the
        // anchor is taken from the list as it now stands.
        const MicroInstrRef reserveAnchor = context.instructions->findNextInstructionRef(order[bodyBase]);
        SWC_ASSERT(reserveAnchor.isValid());
        const auto reserveOps = MicroOperands::regOpImm(conv.stackPointer, MicroOpBits::B64, MicroOp::Subtract, ApInt(reserve, 64));
        context.instructions->insertSyntheticBefore(*context.operands, reserveAnchor, MicroInstrOpcode::OpBinaryRegImm, reserveOps);
        return true;
    }

    bool hoistLoopCallFrame(const MicroPassContext& context, const CallConv& conv)
    {
        if (!context.builder || !context.encoder)
            return false;
        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        MicroPassHelpers::LoopNest   nest;
        if (!MicroPassHelpers::findLoopNest(nest, cfg))
            return false;

        const auto                                           refs = cfg.instructionRefs();
        const auto                                           n    = cfg.instructionCount();
        SmallVector<const MicroPassHelpers::NaturalLoop*, 4> candidates;
        for (const auto& loop : nest.loops | std::views::values)
            candidates.push_back(&loop);
        std::ranges::sort(candidates, [](const auto* lhs, const auto* rhs) { return lhs->bodySize > rhs->bodySize; });

        const auto flagsDeadUntilRedefined = [&](const uint32_t begin, const uint32_t end) {
            for (uint32_t i = begin; i < end; ++i)
            {
                const MicroInstr* inst = context.instructions->ptr(refs[i]);
                if (!inst)
                    return false;
                const auto* ops = inst->ops(*context.operands);
                if (MicroPassHelpers::instructionActuallyUsesCpuFlags(*inst, ops))
                    return false;
                if (MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, ops))
                    return true;
                if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::JumpInstruction))
                    return false;
            }
            return true;
        };

        for (const auto* loop : candidates)
        {
            if (!loop->header || loop->tails.size() != 1)
                continue;
            const uint32_t header = loop->header;
            const uint32_t tail   = loop->tails[0];
            if (tail + 1 >= n || tail <= header || !loop->inBody[tail] || loop->bodySize != tail - header + 1)
                continue;
            const auto* tailInst = context.instructions->ptr(refs[tail]);
            if (!tailInst || !MicroInstr::info(tailInst->op).flags.has(MicroInstrFlagsE::ConditionalJump))
                continue;
            if (cfg.predecessors(header).size() != 2 || cfg.predecessors(tail + 1).size() != 1 ||
                cfg.predecessors(tail + 1)[0] != tail)
                continue;
            bool hasPreheader = false;
            bool hasBackEdge  = false;
            for (const uint32_t pred : cfg.predecessors(header))
            {
                hasPreheader |= pred == header - 1;
                hasBackEdge |= pred == tail;
            }
            if (!hasPreheader || !hasBackEdge)
                continue;

            bool enclosed = true;
            for (uint32_t i = header; i <= tail && enclosed; ++i)
            {
                if (!loop->inBody[i])
                {
                    enclosed = false;
                    break;
                }
                for (const uint32_t succ : cfg.successors(i))
                    if (succ >= n || (!loop->inBody[succ] && !(i == tail && succ == tail + 1)))
                        enclosed = false;
            }
            if (!enclosed)
                continue;

            uint32_t subIndex  = n;
            uint32_t addIndex  = n;
            uint32_t callCount = 0;
            uint64_t amount    = 0;
            bool     inside    = false;
            for (uint32_t i = header; i <= tail && enclosed; ++i)
            {
                const MicroInstr* inst = context.instructions->ptr(refs[i]);
                const auto*       ops  = inst ? inst->ops(*context.operands) : nullptr;
                if (!inst)
                {
                    enclosed = false;
                    break;
                }
                uint64_t adjust = 0;
                if (isStackAdjustWithOp(*inst, ops, conv.stackPointer, MicroOp::Subtract, adjust))
                {
                    if (inside || subIndex != n || !adjust || adjust > INT32_MAX)
                        enclosed = false;
                    else
                    {
                        subIndex = i;
                        amount   = adjust;
                        inside   = true;
                    }
                    continue;
                }
                if (isStackAdjustWithOp(*inst, ops, conv.stackPointer, MicroOp::Add, adjust))
                {
                    if (!inside || adjust != amount || callCount != 1)
                        enclosed = false;
                    else
                    {
                        addIndex = i;
                        inside   = false;
                    }
                    continue;
                }
                if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                {
                    if (!inside || ++callCount != 1)
                        enclosed = false;
                    continue;
                }
                if (inst->op == MicroInstrOpcode::Push || inst->op == MicroInstrOpcode::Pop)
                {
                    enclosed = false;
                    break;
                }
                if (hasStackPointerOperand(MicroInstr::info(inst->op), ops, conv.stackPointer, inside))
                    enclosed = false;
            }
            if (!enclosed || inside || subIndex == n || addIndex == n || callCount != 1 ||
                !flagsDeadUntilRedefined(header, subIndex) ||
                !flagsDeadUntilRedefined(subIndex + 1, addIndex) ||
                !flagsDeadUntilRedefined(addIndex + 1, tail + 1) ||
                !flagsDeadUntilRedefined(tail + 1, n))
                continue;

            MicroInstrOperand subtract[4];
            MicroInstrOperand release[4];
            std::copy_n(context.instructions->ptr(refs[subIndex])->ops(*context.operands), 4, subtract);
            std::copy_n(context.instructions->ptr(refs[addIndex])->ops(*context.operands), 4, release);
            context.instructions->erase(refs[subIndex]);
            context.instructions->erase(refs[addIndex]);
            context.instructions->insertSyntheticBefore(*context.operands, refs[header], MicroInstrOpcode::OpBinaryRegImm, subtract);
            context.instructions->insertSyntheticBefore(*context.operands, refs[tail + 1], MicroInstrOpcode::OpBinaryRegImm, release);
            return true;
        }
        return false;
    }

    bool expandLargePrologueStackAdjustments(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        if (!conv.intReturn.isValid() || !conv.intReturn.isInt())
            return false;

        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstrOperand* ops = it->ops(*context.operands);
            if (!isPrologueInstruction(conv, *it, ops, conv.stackPointer))
                break;

            uint64_t stackAdjust = 0;
            if (!isStackAdjustWithOp(*it, ops, conv.stackPointer, MicroOp::Subtract, stackAdjust))
                continue;
            if (!context.taskContext || !ABICall::needsStackProbe(context.taskContext->cmdLine().targetOs, stackAdjust))
                continue;

            auto nextIt = it;
            ++nextIt;
            if (nextIt == endIt)
                return false;

            while (nextIt != endIt)
            {
                const MicroInstrOperand* nextOps = nextIt->ops(*context.operands);
                if (!isFramePointerSetupInstruction(conv, *nextIt, nextOps, conv.stackPointer))
                    break;
                ++nextIt;
            }

            if (nextIt == endIt)
                return false;

            const MicroInstrRef insertBeforeRef = nextIt.current;
            uint64_t            remaining       = stackAdjust;

            MicroInstrOperand probeOps[4];
            probeOps[0].reg    = conv.intReturn;
            probeOps[1].reg    = conv.stackPointer;
            probeOps[2].opBits = MicroOpBits::B64;

            while (remaining > ABICall::K_STACK_PROBE_PAGE_SIZE)
            {
                remaining -= ABICall::K_STACK_PROBE_PAGE_SIZE;
                probeOps[3].valueU64 = remaining;
                context.instructions->insertSyntheticBefore(*context.operands, insertBeforeRef, MicroInstrOpcode::LoadRegMem, probeOps);
            }

            probeOps[3].valueU64 = 0;
            context.instructions->insertSyntheticBefore(*context.operands, insertBeforeRef, MicroInstrOpcode::LoadRegMem, probeOps);
            return true;
        }

        return false;
    }

    bool hasBodyStackProbes(const MicroPassContext& context, MicroStorage::Iterator allocation, MicroReg stackPointer, uint64_t stackAdjust)
    {
        const auto begin = context.instructions->view().begin();
        for (uint64_t offset = stackAdjust;; offset = ((offset - 1) / ABICall::K_STACK_PROBE_PAGE_SIZE) * ABICall::K_STACK_PROBE_PAGE_SIZE)
        {
            if (allocation == begin)
                return false;
            --allocation;
            if (allocation->op != MicroInstrOpcode::CmpMemImm)
                return false;
            const MicroInstrOperand* ops = allocation->ops(*context.operands);
            if (ops[0].reg != stackPointer || ops[1].opBits != MicroOpBits::B8 ||
                ops[2].valueU64 != uint64_t{0} - offset || ops[3].valueU64 != 0)
                return false;
            if (offset <= ABICall::K_STACK_PROBE_PAGE_SIZE)
                return true;
        }
    }

    bool expandLargeBodyStackAdjustments(const MicroPassContext& context, const CallConv& conv)
    {
        if (!context.taskContext)
            return false;

        bool inPrologue = true;
        bool changed    = false;
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstrOperand* ops = it->ops(*context.operands);
            if (inPrologue && isPrologueInstruction(conv, *it, ops, conv.stackPointer))
                continue;
            inPrologue = false;

            uint64_t stackAdjust = 0;
            if (!isStackAdjustWithOp(*it, ops, conv.stackPointer, MicroOp::Subtract, stackAdjust) ||
                !ABICall::needsStackProbe(context.taskContext->cmdLine().targetOs, stackAdjust) ||
                hasBodyStackProbes(context, it, conv.stackPointer, stackAdjust))
                continue;

            const MicroInstrRef allocation = it.current;
            MicroInstrOperand   probe[4];
            probe[0].reg    = conv.stackPointer;
            probe[1].opBits = MicroOpBits::B8;
            probe[3].setImmediateValue(ApInt(0, 8));
            for (uint64_t offset = ABICall::K_STACK_PROBE_PAGE_SIZE; offset < stackAdjust; offset += ABICall::K_STACK_PROBE_PAGE_SIZE)
            {
                probe[2].valueU64 = uint64_t{0} - offset;
                context.instructions->insertSyntheticBefore(*context.operands, allocation, MicroInstrOpcode::CmpMemImm, probe);
            }
            probe[2].valueU64 = uint64_t{0} - stackAdjust;
            context.instructions->insertSyntheticBefore(*context.operands, allocation, MicroInstrOpcode::CmpMemImm, probe);
            changed = true;
        }
        return changed;
    }

    bool sanitizeEpilogueStackAdjustments(const MicroPassContext& context, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        bool changedAny = false;
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::Ret)
                continue;

            // Merges erase only predecessors of this Ret, so its iterator and
            // successor remain valid throughout the suffix rewrite.
            const MicroInstrRef retRef   = it.current;
            MicroInstrRef       firstRef = retRef;
            auto                walker   = MicroStorage::Iterator{context.instructions, retRef};
            for (--walker; walker.current.isValid(); --walker)
            {
                const MicroInstr*        inst = &*walker;
                const MicroInstrOperand* ops  = inst->ops(*context.operands);
                if (!isEpilogueInstruction(*inst, ops, conv.stackPointer))
                    break;
                firstRef = walker.current;
            }

            // The first suffix instruction cannot be the erased second member
            // of a pair. Survivors keep their opcode and remain in this suffix.
            auto mergeIt = MicroStorage::Iterator{context.instructions, firstRef};
            while (mergeIt.current != retRef)
            {
                auto nextIt = mergeIt;
                ++nextIt;
                const MicroInstrRef ref     = mergeIt.current;
                const MicroInstrRef nextRef = nextIt.current;
                if (nextRef == retRef)
                    break;

                if (tryMergeAdjacentStackAdjust(context, ref, nextRef, conv.stackPointer, MicroOp::Add))
                {
                    changedAny = true;
                    // Preserve retries of earlier rejected pairs after a
                    // neighboring immediate changes, including conformance.
                    mergeIt = MicroStorage::Iterator{context.instructions, firstRef};
                }
                else
                    mergeIt = nextIt;
            }
        }

        return changedAny;
    }

    struct ReturnTail
    {
        std::vector<MicroInstrRef> refs;
    };

    bool collectReturnTail(const MicroPassContext& context, const MicroReg stackPointer, const MicroInstrRef retRef, ReturnTail& tail)
    {
        auto walker = MicroStorage::Iterator{context.instructions, retRef};
        --walker;
        SmallVector<MicroInstrRef, 8> reversed;
        reversed.push_back(retRef);
        while (walker.current.isValid())
        {
            const MicroInstr* inst = &*walker;
            if (inst->op != MicroInstrOpcode::Pop)
                break;
            reversed.push_back(walker.current);
            --walker;
        }

        MicroInstrRef            ref           = walker.current;
        const MicroInstr*        release       = context.instructions->ptr(ref);
        const MicroInstrOperand* releaseOps    = release ? release->ops(*context.operands) : nullptr;
        uint64_t                 releaseAmount = 0;
        if (!release || !isStackAdjustWithOp(*release, releaseOps, stackPointer, MicroOp::Add, releaseAmount) || !releaseAmount)
            return false;
        reversed.push_back(ref);
        --walker;

        uint32_t restoreCount = 0;
        while (walker.current.isValid())
        {
            const MicroInstr*        inst = &*walker;
            const MicroInstrOperand* ops  = inst->ops(*context.operands);
            if (inst->op != MicroInstrOpcode::LoadRegMem || !ops || !ops[0].reg.isFloat() ||
                ops[1].reg != stackPointer || ops[2].opBits != MicroOpBits::B128)
                break;
            reversed.push_back(walker.current);
            ++restoreCount;
            --walker;
        }
        if (restoreCount < 2)
            return false;
        tail.refs.assign(reversed.rbegin(), reversed.rend());
        return true;
    }

    bool sameReturnTail(const MicroPassContext& context, const ReturnTail& lhs, const ReturnTail& rhs)
    {
        if (lhs.refs.size() != rhs.refs.size())
            return false;
        for (size_t i = 0; i < lhs.refs.size(); ++i)
        {
            const MicroInstr* a = context.instructions->ptr(lhs.refs[i]);
            const MicroInstr* b = context.instructions->ptr(rhs.refs[i]);
            if (!a || !b || a->op != b->op || a->numOperands != b->numOperands)
                return false;
            const MicroInstrOperand* ao = a->ops(*context.operands);
            const MicroInstrOperand* bo = b->ops(*context.operands);
            switch (a->op)
            {
                case MicroInstrOpcode::LoadRegMem:
                    if (ao[0].reg != bo[0].reg || ao[1].reg != bo[1].reg ||
                        ao[2].opBits != bo[2].opBits || ao[3].valueU64 != bo[3].valueU64)
                        return false;
                    break;
                case MicroInstrOpcode::OpBinaryRegImm:
                    if (ao[0].reg != bo[0].reg || ao[1].opBits != bo[1].opBits ||
                        ao[2].microOp != bo[2].microOp ||
                        ao[3].valueInt.bitWidth() != bo[3].valueInt.bitWidth() || !ao[3].valueInt.eq(bo[3].valueInt))
                        return false;
                    break;
                case MicroInstrOpcode::Pop:
                    if (ao[0].reg != bo[0].reg)
                        return false;
                    break;
                case MicroInstrOpcode::Ret:
                    break;
                default:
                    return false;
            }
        }
        return true;
    }

    // An indirect call keeps its target in a register that the removed frame does not restore,
    // so it jumps as directly as a relocated call. Its masks follow the target register.
    bool isTailCallCandidate(const MicroPassContext& context, const CallConv& conv, const MicroInstr& call)
    {
        if (call.op != MicroInstrOpcode::CallLocal && call.op != MicroInstrOpcode::CallExtern && call.op != MicroInstrOpcode::CallIndirect)
            return false;
        const uint32_t convIndex = MicroInstr::info(call.op).callConvIndex;
        const auto*    callOps   = call.ops(*context.operands);
        if (call.numOperands != 4 || callOps[convIndex].callConv != context.callConvKind)
            return false;
        if (call.op == MicroInstrOpcode::CallIndirect && microRegSpanContains(conv.intPersistentRegs, callOps[0].reg))
            return false;
        return !conv.isSystemVAMD64 || (callOps[convIndex + 2].valueU32 & MicroInstr::K_CALL_FIXED_SYSTEM_V_PROTOTYPE);
    }

    // A function whose whole frame is the one slot that aligns its calls, each of them made in
    // tail position, needs no frame at all: every call then jumps with the incoming stack shape
    // of the function, and every other return leaves without touching the stack. This covers a
    // thin wrapper and a function whose fast paths return before a call ends its slow path.
    bool formStackFreeTailCall(MicroPassContext& context, const CallConv& conv)
    {
        if (!context.builder || context.forceFramePointer || !context.preservePersistentRegs ||
            !context.builder->backendBuildCfg().optimizes() || context.builder->backendBuildCfg().debugInfo ||
            context.builder->ctx().cmdLine().targetOs != Runtime::TargetOs::Linux || conv.stackShadowSpace)
            return false;

        auto& storage  = *context.instructions;
        auto& operands = *context.operands;
        if (storage.count() < 4)
            return false;

        const MicroReg      stackPointer = conv.stackPointer;
        const uint64_t      slotSize     = conv.stackSlotSize();
        auto                body         = storage.view().begin();
        const auto          bodyEnd      = storage.view().end();
        const MicroInstrRef reserveRef   = body.current;
        uint64_t            reserveBytes = 0;
        if (!isStackAdjustWithOp(*body, body->ops(operands), stackPointer, MicroOp::Subtract, reserveBytes) || reserveBytes != slotSize)
            return false;

        // Every release must end a return, and every call must be followed by one. Until the body
        // sets the flags itself, the flags it could read are the reserve's, so the entry runs
        // straight to that first definition.
        std::vector<MicroInstrRef> releases;
        std::vector<MicroInstrRef> tailCalls;
        bool                       entryFlags = true;
        for (++body; body != bodyEnd; ++body)
        {
            const MicroInstr& inst         = *body;
            const auto&       info         = MicroInstr::info(inst.op);
            const auto*       ops          = inst.ops(operands);
            uint64_t          releaseBytes = 0;
            if (entryFlags)
            {
                if (MicroPassHelpers::instructionActuallyUsesCpuFlags(inst, ops) || inst.op == MicroInstrOpcode::Label ||
                    info.flags.has(MicroInstrFlagsE::JumpInstruction))
                    return false;
                entryFlags = !MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops);
            }

            if (isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Add, releaseBytes))
            {
                const MicroInstrRef retRef = storage.findNextInstructionRef(body.current);
                if (releaseBytes != slotSize || !retRef.isValid() || storage.ptr(retRef)->op != MicroInstrOpcode::Ret)
                    return false;
                releases.push_back(body.current);
                continue;
            }

            if (inst.op == MicroInstrOpcode::Ret)
            {
                if (releases.empty() || storage.findPreviousInstructionRef(body.current) != releases.back())
                    return false;
                continue;
            }

            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                const MicroInstrRef releaseRef  = storage.findNextInstructionRef(body.current);
                uint64_t            callRelease = 0;
                if (!isTailCallCandidate(context, conv, inst) || !releaseRef.isValid() ||
                    !isStackAdjustWithOp(*storage.ptr(releaseRef), storage.ptr(releaseRef)->ops(operands), stackPointer, MicroOp::Add, callRelease))
                    return false;
                tailCalls.push_back(body.current);
                continue;
            }

            if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop ||
                hasStackPointerOperand(info, ops, stackPointer, false) || hasStackPointerOperand(info, ops, conv.framePointer, false))
                return false;
        }

        if (tailCalls.empty())
            return false;

        for (const MicroInstrRef callRef : tailCalls)
        {
            const MicroInstrRef releaseRef = storage.findNextInstructionRef(callRef);
            const MicroInstrRef retRef     = storage.findNextInstructionRef(releaseRef);
            MicroInstr&         call       = *storage.ptr(callRef);
            call.op                        = call.op == MicroInstrOpcode::CallIndirect ? MicroInstrOpcode::TailCallIndirect : MicroInstrOpcode::TailCall;
            storage.erase(retRef);
        }

        storage.erase(reserveRef);
        for (const MicroInstrRef releaseRef : releases)
            storage.erase(releaseRef);
        context.builder->invalidateControlFlowGraph();
        return true;
    }

    bool touchesAnyOf(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroPassContext& context, const CallConv& conv, std::span<const MicroReg> saved)
    {
        const auto& info = MicroInstr::info(inst.op);
        if (hasStackPointerOperand(info, ops, conv.stackPointer, false) || hasStackPointerOperand(info, ops, conv.framePointer, false))
            return true;
        const MicroInstrUseDef useDef = inst.collectUseDef(*context.operands, nullptr);
        for (const MicroReg reg : saved)
        {
            if (std::ranges::find(useDef.uses, reg) != useDef.uses.end() || std::ranges::find(useDef.defs, reg) != useDef.defs.end())
                return true;
        }
        return false;
    }

    bool isStraightLineBody(const MicroInstr& inst)
    {
        const auto& info = MicroInstr::info(inst.op);
        return inst.op != MicroInstrOpcode::Label && inst.op != MicroInstrOpcode::Push && inst.op != MicroInstrOpcode::Pop &&
               !info.flags.has(MicroInstrFlagsE::JumpInstruction) && !info.flags.has(MicroInstrFlagsE::TerminatorInstruction) &&
               !info.flags.has(MicroInstrFlagsE::IsCallInstruction);
    }

    // A Windows caller can unwind through the guard as a leaf only while the
    // guard uses no frame register or nonvolatile register. Include the encoder's
    // implicit operands when an instruction has any.
    bool usesOnlyWindowsLeafRegisters(const MicroPassContext& context, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        const CallConv& win = CallConv::get(CallConvKind::WindowsX64);
        if (hasStackPointerOperand(MicroInstr::info(inst.op), ops, win.stackPointer, false) ||
            MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::WritesMemory))
            return false;
        const MicroInstrUseDef useDef     = inst.collectUseDef(*context.operands, context.encoder);
        const auto             persistent = [&](const MicroReg reg) {
            return reg == win.stackPointer || win.isIntPersistentReg(reg) || win.isFloatPersistentReg(reg);
        };
        return std::ranges::none_of(useDef.uses, persistent) && std::ranges::none_of(useDef.defs, persistent);
    }

    bool isWindowsXmmSave(const MicroInstr& inst, const MicroInstrOperand* ops, const uint64_t frameBytes)
    {
        const CallConv& win = CallConv::get(CallConvKind::WindowsX64);
        if (inst.op != MicroInstrOpcode::LoadMemReg || !ops || ops[0].reg != win.stackPointer ||
            !win.isFloatPersistentReg(ops[1].reg) || ops[2].opBits != MicroOpBits::B128 || frameBytes < 16)
            return false;
        const uint64_t offset = ops[3].valueU64;
        return offset % 16 == 0 && offset <= frameBytes - 16 && offset / 16 <= UINT16_MAX;
    }

    bool matchesWindowsXmmRestore(const MicroPassContext& context, const MicroInstrRef restoreRef, const MicroInstrRef saveRef)
    {
        const MicroInstr*        restore = context.instructions->ptr(restoreRef);
        const MicroInstrOperand* load    = restore ? restore->ops(*context.operands) : nullptr;
        const MicroInstrOperand* store   = context.instructions->ptr(saveRef)->ops(*context.operands);
        return load && restore->op == MicroInstrOpcode::LoadRegMem && load[0].reg == store[1].reg && load[1].reg == store[0].reg &&
               load[2].opBits == store[2].opBits && load[3].valueU64 == store[3].valueU64;
    }

    struct EntryPrologue
    {
        std::span<const MicroInstrRef> pushes;
        std::span<const MicroReg>      saved;
        MicroInstrRef                  reserveRef;
        std::span<const MicroInstrRef> xmmSaves;
        std::span<const MicroReg>      written;
        bool                           windows = false;
    };

    // Reads the early exit that starts at `startRef`: work that needs neither the saved
    // registers nor the stack, then the exact epilogue of the entry prologue, then the return.
    bool matchEarlyExit(const MicroPassContext& context, const CallConv& conv, std::vector<MicroInstrRef>& outEpilogue, MicroInstrRef startRef, const EntryPrologue& prologue, MicroInstrRef* outReturn = nullptr)
    {
        auto&         storage  = *context.instructions;
        auto&         operands = *context.operands;
        MicroInstrRef ref      = startRef;
        if (ref.isValid() && storage.ptr(ref)->op == MicroInstrOpcode::Label)
            ref = storage.findNextInstructionRef(ref);

        uint64_t reserveBytes = 0;
        if (prologue.reserveRef.isValid())
            isStackAdjustWithOp(*storage.ptr(prologue.reserveRef), storage.ptr(prologue.reserveRef)->ops(operands), conv.stackPointer, MicroOp::Subtract, reserveBytes);

        outEpilogue.clear();
        for (; ref.isValid(); ref = storage.findNextInstructionRef(ref))
        {
            const MicroInstr& inst         = *storage.ptr(ref);
            const auto*       ops          = inst.ops(operands);
            uint64_t          releaseBytes = 0;
            if ((!prologue.xmmSaves.empty() && inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[1].reg == conv.stackPointer) ||
                (prologue.reserveRef.isValid() && isStackAdjustWithOp(inst, ops, conv.stackPointer, MicroOp::Add, releaseBytes)) ||
                (!prologue.reserveRef.isValid() && inst.op == MicroInstrOpcode::Pop))
                break;
            if (!isStraightLineBody(inst) || touchesAnyOf(inst, ops, context, conv, prologue.saved) ||
                (prologue.windows && !usesOnlyWindowsLeafRegisters(context, inst, ops)))
                return false;
        }

        // A return can omit restores for XMM registers it did not write.
        uint32_t restoredXmm = 0;
        while (!prologue.xmmSaves.empty() && ref.isValid() && storage.ptr(ref)->op == MicroInstrOpcode::LoadRegMem)
        {
            if (std::ranges::none_of(prologue.xmmSaves, [&](const MicroInstrRef saveRef) { return matchesWindowsXmmRestore(context, ref, saveRef); }))
                return false;
            const uint32_t mask = 1u << storage.ptr(ref)->ops(operands)[0].reg.index();
            if (restoredXmm & mask)
                return false;
            restoredXmm |= mask;
            outEpilogue.push_back(ref);
            ref = storage.findNextInstructionRef(ref);
        }
        if (prologue.windows)
        {
            for (const MicroReg reg : prologue.written)
            {
                if (reg.isFloat() && !(restoredXmm & (1u << reg.index())))
                    return false;
            }
        }

        if (prologue.reserveRef.isValid())
        {
            const MicroInstr* release      = storage.ptr(ref);
            uint64_t          releaseBytes = 0;
            if (!release || !isStackAdjustWithOp(*release, release->ops(operands), conv.stackPointer, MicroOp::Add, releaseBytes) || releaseBytes != reserveBytes)
                return false;
            outEpilogue.push_back(ref);
            ref = storage.findNextInstructionRef(ref);
        }

        for (size_t index = prologue.pushes.size(); index-- > 0;)
        {
            if (!ref.isValid())
                return false;
            const MicroInstr& pop = *storage.ptr(ref);
            if (pop.op != MicroInstrOpcode::Pop || pop.ops(operands)[0].reg != storage.ptr(prologue.pushes[index])->ops(operands)[0].reg)
                return false;
            outEpilogue.push_back(ref);
            ref = storage.findNextInstructionRef(ref);
        }

        if (!ref.isValid() || storage.ptr(ref)->op != MicroInstrOpcode::Ret)
            return false;
        if (outReturn)
            *outReturn = ref;
        return true;
    }

    struct SharedEarlyReturn
    {
        MicroInstrRef retRef;
        MicroReg      source;
    };

    // The accumulator and its input copy are initialized for the loop. The entry edge
    // can return the original input directly when it reaches their unscaled sum.
    std::optional<SharedEarlyReturn> matchSharedEarlyReturn(const MicroPassContext& context, const CallConv& conv, MicroInstrRef target, std::span<const MicroInstrRef> test, const EntryPrologue& prologue)
    {
        if (test.size() != 3)
            return {};

        const auto& storage  = *context.instructions;
        const auto& operands = *context.operands;
        const auto* clear    = storage.ptr(test[0]);
        const auto* copy     = storage.ptr(test[1]);
        if (copy->op == MicroInstrOpcode::ClearReg)
            std::swap(clear, copy);
        if (clear->op != MicroInstrOpcode::ClearReg || copy->op != MicroInstrOpcode::LoadRegReg)
            return {};

        const auto*    clearOps   = clear->ops(operands);
        const auto*    copyOps    = copy->ops(operands);
        const MicroReg zero       = clearOps[0].reg;
        const MicroReg input      = copyOps[1].reg;
        const MicroReg savedInput = copyOps[0].reg;
        if ((clearOps[1].opBits != MicroOpBits::B32 && clearOps[1].opBits != MicroOpBits::B64) ||
            copyOps[2].opBits != MicroOpBits::B64 || !input.isInt() || zero == savedInput ||
            !std::ranges::contains(prologue.saved, zero) || !std::ranges::contains(prologue.saved, savedInput) ||
            std::ranges::contains(prologue.saved, input))
            return {};

        const MicroInstr& compare = *storage.ptr(test.back());
        if (compare.op != MicroInstrOpcode::CmpRegImm && compare.op != MicroInstrOpcode::CmpRegReg)
            return {};
        if (touchesAnyOf(compare, compare.ops(operands), context, conv, prologue.saved))
            return {};

        const MicroInstrRef sumRef = storage.findNextInstructionRef(target);
        if (!sumRef.isValid())
            return {};
        const MicroInstr& sum = *storage.ptr(sumRef);
        if (sum.op != MicroInstrOpcode::LoadAddrAmcRegMem)
            return {};
        const auto* sumOps = sum.ops(operands);
        if (sumOps[0].reg != conv.intReturn || sumOps[3].opBits != MicroOpBits::B64 || sumOps[4].opBits != MicroOpBits::B64 ||
            sumOps[5].valueU64 != 1 || sumOps[6].valueU64 ||
            !((sumOps[1].reg == zero && sumOps[2].reg == savedInput) ||
              (sumOps[1].reg == savedInput && sumOps[2].reg == zero)))
            return {};

        // Keep the original epilogue for the other incoming edges.
        const MicroInstrRef        epilogueStart = storage.findNextInstructionRef(sumRef);
        std::vector<MicroInstrRef> epilogue;
        if (!matchEarlyExit(context, conv, epilogue, epilogueStart, prologue) || epilogue.empty() || epilogue.front() != epilogueStart)
            return {};
        return SharedEarlyReturn{.retRef = storage.findNextInstructionRef(epilogue.back()), .source = input};
    }

    // Until the path overwrites the flags, moving a stack adjustment or an integer
    // register clear could change what it reads. A call leaves them undefined.
    bool readsFlagsBeforeSettingThem(const MicroPassContext& context, MicroInstrRef ref)
    {
        auto& storage  = *context.instructions;
        auto& operands = *context.operands;
        if (ref.isValid() && storage.ptr(ref)->op == MicroInstrOpcode::Label)
            ref = storage.findNextInstructionRef(ref);
        for (; ref.isValid(); ref = storage.findNextInstructionRef(ref))
        {
            const MicroInstr& inst = *storage.ptr(ref);
            const auto*       ops  = inst.ops(operands);
            if (MicroPassHelpers::instructionActuallyUsesCpuFlags(inst, ops))
                return true;
            if (MicroPassHelpers::instructionOverwritesCpuFlags(inst, ops) || MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            if (!isStraightLineBody(inst))
                return true;
        }
        return true;
    }

    bool hasOnlyPredecessor(const MicroControlFlowGraph& graph, MicroInstrRef ref, uint32_t predecessor)
    {
        const uint32_t index = graph.indexOf(ref);
        if (index == MicroControlFlowGraph::K_NO_INDEX)
            return false;
        const auto& predecessors = graph.predecessors(index);
        return predecessors.size() == 1 && predecessors[0] == predecessor;
    }

    struct SavedRegRename
    {
        MicroReg saved;
        MicroReg scratch;
    };

    void renameRegister(const MicroPassContext& context, MicroInstrRef ref, MicroReg from, MicroReg to)
    {
        MicroInstrRegOperandRefs regOps;
        context.instructions->ptr(ref)->collectRegOperands(*context.operands, regOps, context.encoder);
        for (const MicroInstrRegOperandRef& regOp : regOps)
        {
            if (regOp.reg && *regOp.reg == from)
                *regOp.reg = to;
        }
    }

    bool referencesRegister(const MicroPassContext& context, MicroInstrRef ref, MicroReg reg, bool defsOnly, const bool windows)
    {
        const MicroInstrUseDef useDef = context.instructions->ptr(ref)->collectUseDef(*context.operands, windows ? context.encoder : nullptr);
        if (std::ranges::find(useDef.defs, reg) != useDef.defs.end())
            return true;
        return !defsOnly && std::ranges::find(useDef.uses, reg) != useDef.uses.end();
    }

    // Decides how the path that keeps the frame gets back the saved registers the entry test
    // writes: a plain copy that nothing after it in the test needs moves to that path, and any
    // other write goes to a scratch register the function never names, copied back after the
    // pushes. A call only clobbers the scratch register, which is dead by then.
    bool planSavedRegisterWrites(const MicroPassContext& context, const CallConv& conv, std::span<const MicroInstrRef> testRefs, MicroInstrRef branchRef, std::span<const MicroReg> written, const bool windows, std::vector<MicroInstrRef>& outSunkCopies, std::vector<SavedRegRename>& outRenames)
    {
        auto& storage  = *context.instructions;
        auto& operands = *context.operands;

        std::vector<MicroReg> renamed;
        for (const MicroReg reg : written)
        {
            MicroInstrRef copyRef  = MicroInstrRef::invalid();
            uint32_t      defCount = 0;
            for (size_t index = 0; index < testRefs.size(); ++index)
            {
                if (!referencesRegister(context, testRefs[index], reg, true, windows))
                    continue;
                ++defCount;
                const MicroInstr& inst = *storage.ptr(testRefs[index]);
                const auto*       ops  = inst.ops(operands);
                if (inst.op != MicroInstrOpcode::LoadRegReg || ops[0].reg != reg)
                    continue;
                const bool intCopy = reg.isInt() && ops[1].reg.isInt() && ops[2].opBits == MicroOpBits::B64;
                const bool xmmCopy = windows && reg.isFloat() && ops[1].reg.isFloat() && ops[2].opBits == MicroOpBits::B128;
                if (!intCopy && !xmmCopy)
                    continue;
                bool movable = !referencesRegister(context, branchRef, reg, false, windows);
                for (size_t next = index + 1; next < testRefs.size() && movable; ++next)
                    movable = !referencesRegister(context, testRefs[next], reg, false, windows) && !referencesRegister(context, testRefs[next], ops[1].reg, true, windows);
                if (movable)
                    copyRef = testRefs[index];
            }
            if (defCount == 1 && copyRef.isValid())
                outSunkCopies.push_back(copyRef);
            else
                renamed.push_back(reg);
        }
        if (renamed.empty())
            return true;
        if (windows)
            return false;

        std::vector<MicroReg> named;
        for (const MicroInstr& inst : storage.view())
        {
            const MicroInstrUseDef useDef = inst.collectUseDef(operands, nullptr);
            named.insert(named.end(), useDef.uses.begin(), useDef.uses.end());
            if (!useDef.isCall)
                named.insert(named.end(), useDef.defs.begin(), useDef.defs.end());
        }
        for (const MicroReg reg : renamed)
        {
            MicroReg scratch = MicroReg::invalid();
            for (const MicroReg candidate : conv.intTransientRegs)
            {
                if (candidate == conv.intReturn || candidate == conv.stackPointer || candidate == conv.framePointer ||
                    std::ranges::find(named, candidate) != named.end())
                    continue;
                scratch = candidate;
                break;
            }
            if (!scratch.isValid())
                return false;
            named.push_back(scratch);
            outRenames.push_back({reg, scratch});
        }
        return true;
    }

    // A function that tests an argument and returns before it needs anything it saves keeps its
    // prologue off that early return (shrink-wrapping):
    //
    //     push r12 ; sub rsp, 8 ; test rcx, rcx ; je exit ; ... exit: xor eax, eax ; add rsp, 8 ; pop r12 ; ret
    //  -> test rcx, rcx ; je exit ; push r12 ; sub rsp, 8 ; ... exit: xor eax, eax ; ret
    //
    // Linux describes every stack state. Windows starts one runtime-function range at the
    // deferred prologue, so the guard and its return must form a contiguous leaf prefix.
    bool sinkPrologueBelowEarlyExit(MicroPassContext& context, const CallConv& conv)
    {
        if (!context.builder || context.forceFramePointer || !context.preservePersistentRegs ||
            !context.builder->backendBuildCfg().optimizes() || context.builder->backendBuildCfg().debugInfo)
            return false;

        const Runtime::TargetOs targetOs = context.builder->ctx().cmdLine().targetOs;
        const bool              windows  = targetOs == Runtime::TargetOs::Windows;
        if (windows && (!context.encoder || (context.callConvKind != CallConvKind::Swag && context.callConvKind != CallConvKind::WindowsX64)))
            return false;
        if (!windows && (targetOs != Runtime::TargetOs::Linux || conv.stackShadowSpace))
            return false;

        auto& storage  = *context.instructions;
        auto& operands = *context.operands;
        if (storage.count() < 4)
            return false;

        std::vector<MicroInstrRef> pushes;
        std::vector<MicroReg>      saved;
        MicroInstrRef              reserveRef = MicroInstrRef::invalid();
        MicroInstrRef              ref        = storage.view().begin().current;
        for (; ref.isValid(); ref = storage.findNextInstructionRef(ref))
        {
            const MicroInstr& inst = *storage.ptr(ref);
            if (inst.op != MicroInstrOpcode::Push || !inst.ops(operands)[0].reg.isInt())
                break;
            const MicroReg reg = inst.ops(operands)[0].reg;
            if (windows && (!CallConv::get(CallConvKind::WindowsX64).isIntPersistentReg(reg) || std::ranges::find(saved, reg) != saved.end()))
                return false;
            pushes.push_back(ref);
            saved.push_back(reg);
        }
        uint64_t reserveBytes = 0;
        if (ref.isValid() && isStackAdjustWithOp(*storage.ptr(ref), storage.ptr(ref)->ops(operands), conv.stackPointer, MicroOp::Subtract, reserveBytes))
        {
            reserveRef = ref;
            ref        = storage.findNextInstructionRef(ref);
        }
        if (pushes.empty() && !reserveRef.isValid())
            return false;

        std::vector<MicroInstrRef> xmmSaves;
        if (windows)
        {
            if (reserveRef.isValid() && (reserveBytes < 8 || reserveBytes % 8 != 0 || ABICall::needsStackProbe(targetOs, reserveBytes)))
                return false;
            for (; ref.isValid(); ref = storage.findNextInstructionRef(ref))
            {
                const MicroInstr&        inst = *storage.ptr(ref);
                const MicroInstrOperand* ops  = inst.ops(operands);
                if (!isWindowsXmmSave(inst, ops, reserveBytes))
                    break;
                if (std::ranges::find(saved, ops[1].reg) != saved.end() || std::ranges::any_of(xmmSaves, [&](const MicroInstrRef priorRef) {
                        return storage.ptr(priorRef)->ops(operands)[3].valueU64 == ops[3].valueU64;
                    }))
                    return false;
                xmmSaves.push_back(ref);
                saved.push_back(ops[1].reg);
            }
        }

        // The entry test: straight-line work that reads no saved register before writing it.
        // A saved register it writes is set again on the path that keeps the frame.
        const MicroInstrRef           bodyStart = ref;
        MicroInstrRef                 branchRef = MicroInstrRef::invalid();
        bool                          setsFlags = false;
        std::vector<MicroInstrRef>    testRefs;
        SmallVector<MicroInstrRef, 2> entryLabels;
        std::vector<MicroReg>         written;
        for (; ref.isValid(); ref = storage.findNextInstructionRef(ref))
        {
            const MicroInstr& inst = *storage.ptr(ref);
            const auto*       ops  = inst.ops(operands);
            if (inst.op == MicroInstrOpcode::JumpCond && ops[0].cpuCond != MicroCond::Unconditional)
            {
                branchRef = ref;
                break;
            }
            if (inst.op == MicroInstrOpcode::Label)
            {
                if (windows)
                    return false;
                entryLabels.push_back(ref);
                continue;
            }
            if (!isStraightLineBody(inst) || touchesAnyOf(inst, ops, context, conv, {}))
                return false;
            const MicroInstrUseDef useDef = inst.collectUseDef(operands, windows ? context.encoder : nullptr);
            for (const MicroReg use : useDef.uses)
            {
                if (std::ranges::find(saved, use) != saved.end() && std::ranges::find(written, use) == written.end())
                    return false;
            }
            for (const MicroReg def : useDef.defs)
            {
                if (std::ranges::find(saved, def) != saved.end() && std::ranges::find(written, def) == written.end())
                    written.push_back(def);
            }
            if (!setsFlags && MicroPassHelpers::instructionActuallyUsesCpuFlags(inst, ops))
                return false;
            setsFlags |= MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops);
            testRefs.push_back(ref);
        }
        if (!branchRef.isValid() || !setsFlags || bodyStart == branchRef || (!entryLabels.empty() && testRefs.size() != 3))
            return false;

        const MicroControlFlowGraph& graph = context.builder->controlFlowGraph();
        if (windows && (graph.hasUnsupportedControlFlowForCfgLiveness() || !graph.addressTakenLabelIndices().empty()))
            return false;
        const uint32_t branchIndex = graph.indexOf(branchRef);
        const uint64_t targetId    = storage.ptr(branchRef)->ops(operands)[2].valueU64;
        const uint32_t targetIndex = graph.indexOfLabel(targetId);
        if (branchIndex == MicroControlFlowGraph::K_NO_INDEX || targetIndex == MicroControlFlowGraph::K_NO_INDEX)
            return false;
        const MicroInstrRef targetRef      = graph.instructionRefs()[targetIndex];
        const MicroInstrRef fallthroughRef = storage.findNextInstructionRef(branchRef);
        if (!fallthroughRef.isValid() || targetRef == fallthroughRef)
            return false;

        const EntryPrologue              prologue{.pushes = pushes, .saved = saved, .reserveRef = reserveRef, .xmmSaves = xmmSaves, .written = written, .windows = windows};
        std::vector<MicroInstrRef>       epilogue;
        std::optional<SharedEarlyReturn> sharedReturn;
        MicroInstrRef                    earlyReturn  = MicroInstrRef::invalid();
        const bool                       uniqueTarget = hasOnlyPredecessor(graph, targetRef, branchIndex);
        bool                             exitIsTarget = entryLabels.empty() && uniqueTarget && matchEarlyExit(context, conv, epilogue, targetRef, prologue, &earlyReturn);
        if (!exitIsTarget && (!entryLabels.empty() || !hasOnlyPredecessor(graph, fallthroughRef, branchIndex) ||
                              !matchEarlyExit(context, conv, epilogue, fallthroughRef, prologue, &earlyReturn)))
        {
            if (windows || uniqueTarget || targetIndex <= branchIndex || !graph.hasExactFlow() || !graph.addressTakenLabelIndices().empty())
                return false;

            // Labels retained in the entry sequence cannot be reached after the
            // framed path starts, because moving its writes would change that edge.
            for (const MicroInstrRef label : entryLabels)
            {
                const uint32_t previous = graph.indexOf(storage.findPreviousInstructionRef(label));
                if (!hasOnlyPredecessor(graph, label, previous))
                    return false;
            }
            sharedReturn = matchSharedEarlyReturn(context, conv, targetRef, testRefs, prologue);
            if (!sharedReturn)
                return false;
            exitIsTarget = true;
        }

        MicroCond inverted = MicroCond::Unconditional;
        if (windows && exitIsTarget && !MicroPassHelpers::invertCondition(inverted, storage.ptr(branchRef)->ops(operands)[0].cpuCond))
            return false;
        if (windows && !exitIsTarget && storage.findPreviousInstructionRef(targetRef) != earlyReturn)
            return false;

        // The framed path must replace the flags set by the moved instructions. A
        // prologue placed in front of the branch target needs its own entry edge.
        const MicroInstrRef mainRef = exitIsTarget ? fallthroughRef : targetRef;
        if ((reserveRef.isValid() || sharedReturn) && readsFlagsBeforeSettingThem(context, mainRef))
            return false;
        if (!exitIsTarget)
        {
            const MicroInstrRef before = storage.findPreviousInstructionRef(targetRef);
            const MicroInstr*   prev   = before.isValid() ? storage.ptr(before) : nullptr;
            if (!prev || !(prev->op == MicroInstrOpcode::Ret || prev->op == MicroInstrOpcode::TailCall || prev->op == MicroInstrOpcode::TailCallIndirect ||
                           (prev->op == MicroInstrOpcode::JumpCond && prev->ops(operands)[0].cpuCond == MicroCond::Unconditional)))
                return false;
        }

        std::vector<MicroInstrRef>  sunkWrites;
        std::vector<SavedRegRename> renames;
        if (sharedReturn)
        {
            sunkWrites.assign(testRefs.begin(), testRefs.begin() + 2);

            // The framed return keeps its stack state. The new label is reached
            // only from the entry test with the incoming stack state.
            const MicroInstrRef retRef = sharedReturn->retRef;
            storage.insertSyntheticBefore(operands, retRef, MicroInstrOpcode::Ret, {});
            MicroInstrOperand labelOps[1];
            labelOps[0].valueU64 = context.builder->createLabel().get();
            storage.insertSyntheticBefore(operands, retRef, MicroInstrOpcode::Label, labelOps);
            storage.ptr(branchRef)->ops(operands)[2].valueU64 = labelOps[0].valueU64;
            if (sharedReturn->source != conv.intReturn)
            {
                const auto copyOps = MicroOperands::regReg(conv.intReturn, sharedReturn->source, MicroOpBits::B64);
                storage.insertSyntheticBefore(operands, retRef, MicroInstrOpcode::LoadRegReg, copyOps);
            }
        }
        else
        {
            if (!written.empty() && !planSavedRegisterWrites(context, conv, testRefs, branchRef, written, windows, sunkWrites, renames))
                return false;
            if (windows)
            {
                for (const MicroInstrRef testRef : testRefs)
                {
                    const MicroInstr& test = *storage.ptr(testRef);
                    if (std::ranges::find(sunkWrites, testRef) == sunkWrites.end() && !usesOnlyWindowsLeafRegisters(context, test, test.ops(operands)))
                        return false;
                }
            }
            for (const MicroInstrRef epilogueRef : epilogue)
                storage.erase(epilogueRef);
        }

        if (windows && exitIsTarget)
        {
            // Swap which arm falls through. Nothing but the entry branch could reach
            // the moved block, and its own return prevents any fall-through into the frame.
            MicroInstrRef moveRef = targetRef;
            for (;;)
            {
                const MicroInstrRef next = storage.findNextInstructionRef(moveRef);
                storage.moveBefore(moveRef, fallthroughRef);
                if (moveRef == earlyReturn)
                    break;
                moveRef = next;
            }
            storage.ptr(branchRef)->ops(operands)[0].cpuCond = inverted;
        }

        MicroInstrRef insertBefore = fallthroughRef;
        if (!exitIsTarget || windows)
        {
            const uint64_t frameId  = context.builder->createLabel().get();
            const auto     labelOps = MicroOperands::value(frameId);
            insertBefore            = exitIsTarget ? fallthroughRef : targetRef;
            storage.insertSyntheticBefore(operands, insertBefore, MicroInstrOpcode::Label, labelOps);
            storage.ptr(branchRef)->ops(operands)[2].valueU64 = frameId;
        }

        for (const MicroInstrRef pushRef : pushes)
            storage.moveBefore(pushRef, insertBefore);
        if (reserveRef.isValid())
            storage.moveBefore(reserveRef, insertBefore);
        for (const MicroInstrRef saveRef : xmmSaves)
            storage.moveBefore(saveRef, insertBefore);
        if (windows)
            context.windowsUnwindBeginRef = pushes.empty() ? reserveRef : pushes.front();
        for (const SavedRegRename& rename : renames)
        {
            for (const MicroInstrRef testRef : testRefs)
                renameRegister(context, testRef, rename.saved, rename.scratch);
            const auto copyOps = MicroOperands::regReg(rename.saved, rename.scratch, MicroOpBits::B64);
            storage.insertSyntheticBefore(operands, insertBefore, MicroInstrOpcode::LoadRegReg, copyOps);
        }
        for (const MicroInstrRef writeRef : sunkWrites)
            storage.moveBefore(writeRef, insertBefore);
        context.builder->invalidateControlFlowGraph();
        return true;
    }

    // A loop that copies a register each time round only for the code after it, as
    // `hashBytes32` does with its running result, copies it once on the way out:
    //
    //     top: ... ; r10 = rdx ; add rsi, 8 ; cmp rsi, rdi ; jne top
    //  -> top: ... ; add rsi, 8 ; cmp rsi, rdi ; jne top ; r10 = rdx
    //
    // The loop must leave only by falling out of its back branch, so every exit runs the
    // copy last, with nothing between the copy and the branch writing either register and
    // nothing in the loop reading the copy.
    bool sinkLoopExitCopies(MicroPassContext& context, const CallConv& conv)
    {
        if (!context.builder || !context.builder->backendBuildCfg().optimizes() || !context.builder->mayHaveLoop())
            return false;
        auto& storage  = *context.instructions;
        auto& operands = *context.operands;

        std::vector<MicroInstrRef>             order;
        std::unordered_map<uint64_t, uint32_t> labelIndex;
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            if (it->op == MicroInstrOpcode::JumpReg)
                return false;
            if (it->op == MicroInstrOpcode::Label)
                labelIndex.emplace(it->ops(operands)[0].valueU64, static_cast<uint32_t>(order.size()));
            order.push_back(it.current);
        }

        struct Sink
        {
            MicroInstrRef copyRef;
            MicroInstrRef branchRef;
        };
        std::vector<Sink> sinks;
        for (uint32_t branchIndex = 0; branchIndex < order.size(); ++branchIndex)
        {
            const MicroInstr& branch = *storage.ptr(order[branchIndex]);
            if (branch.op != MicroInstrOpcode::JumpCond || branch.ops(operands)[0].cpuCond == MicroCond::Unconditional)
                continue;
            const auto header = labelIndex.find(branch.ops(operands)[2].valueU64);
            if (header == labelIndex.end() || header->second >= branchIndex || branchIndex - header->second > 256)
                continue;

            // Only the back branch leaves the loop.
            bool closed = true;
            for (uint32_t index = header->second; index < branchIndex && closed; ++index)
            {
                const MicroInstr& inst = *storage.ptr(order[index]);
                if (inst.op == MicroInstrOpcode::JumpCond)
                {
                    const auto target = labelIndex.find(inst.ops(operands)[2].valueU64);
                    closed            = target != labelIndex.end() && target->second >= header->second && target->second <= branchIndex;
                }
                else if (MicroPassHelpers::transfersControl(inst))
                    closed = false;
            }
            if (!closed)
                continue;

            // The copy runs on every way to the branch: no label between them.
            for (uint32_t copyIndex = branchIndex; copyIndex-- > header->second + 1;)
            {
                const MicroInstr& inst = *storage.ptr(order[copyIndex]);
                if (inst.op == MicroInstrOpcode::Label)
                    break;
                const auto* ops = inst.ops(operands);
                if (inst.op != MicroInstrOpcode::LoadRegReg || !ops[0].reg.isInt() || !ops[1].reg.isInt() || ops[0].reg == ops[1].reg ||
                    (ops[2].opBits != MicroOpBits::B64 && ops[2].opBits != MicroOpBits::B32) ||
                    ops[0].reg == conv.stackPointer || ops[0].reg == conv.framePointer)
                    continue;
                const MicroReg dst      = ops[0].reg;
                const MicroReg src      = ops[1].reg;
                bool           sinkable = true;
                for (uint32_t index = header->second; index <= branchIndex && sinkable; ++index)
                {
                    if (index == copyIndex)
                        continue;
                    const MicroInstrUseDef useDef = storage.ptr(order[index])->collectUseDef(operands, nullptr);
                    if (std::ranges::find(useDef.uses, dst) != useDef.uses.end() || std::ranges::find(useDef.defs, dst) != useDef.defs.end())
                        sinkable = false;
                    else if (index > copyIndex && std::ranges::find(useDef.defs, src) != useDef.defs.end())
                        sinkable = false;
                }
                if (sinkable)
                    sinks.push_back({order[copyIndex], order[branchIndex]});
            }
        }
        if (sinks.empty())
            return false;

        for (const Sink& sink : sinks)
        {
            const MicroInstrRef exitRef = storage.findNextInstructionRef(sink.branchRef);
            if (!exitRef.isValid())
                continue;
            storage.moveBefore(sink.copyRef, exitRef);
        }
        context.builder->invalidateControlFlowGraph();
        return true;
    }

    bool shareIdenticalReturnTails(MicroPassContext& context, const CallConv& conv)
    {
        if (!context.builder)
            return false;
        std::vector<ReturnTail> tails;
        MicroInstrRef           firstRet       = MicroInstrRef::invalid();
        bool                    collectedFirst = false;
        for (auto it = context.instructions->view().begin(), end = context.instructions->view().end(); it != end; ++it)
        {
            if (it->op != MicroInstrOpcode::Ret)
                continue;
            if (firstRet.isInvalid())
            {
                firstRet = it.current;
                continue;
            }
            if (!collectedFirst)
            {
                ReturnTail firstTail;
                if (collectReturnTail(context, conv.stackPointer, firstRet, firstTail))
                    tails.push_back(std::move(firstTail));
                collectedFirst = true;
            }
            ReturnTail tail;
            if (collectReturnTail(context, conv.stackPointer, it.current, tail))
                tails.push_back(std::move(tail));
        }
        if (tails.size() < 2)
            return false;

        bool                  changed = false;
        std::vector<uint32_t> targetLabels;
        for (size_t i = 0; i < tails.size(); ++i)
        {
            for (size_t j = tails.size(); j-- > i + 1;)
            {
                if (!sameReturnTail(context, tails[i], tails[j]))
                    continue;
                if (targetLabels.empty())
                    targetLabels.assign(tails.size(), UINT32_MAX);
                if (targetLabels[j] == UINT32_MAX)
                {
                    targetLabels[j]     = context.builder->createLabel().get();
                    const auto labelOps = MicroOperands::value(targetLabels[j]);
                    context.instructions->insertDerivedBefore(*context.operands, tails[j].refs.front(), MicroInstrOpcode::Label, labelOps);
                }
                const auto jumpOps = MicroOperands::jump(MicroCond::Unconditional, MicroOpBits::B32, targetLabels[j]);
                context.instructions->insertDerivedBefore(*context.operands, tails[i].refs.front(), MicroInstrOpcode::JumpCond, jumpOps);
                for (const MicroInstrRef ref : tails[i].refs)
                    context.instructions->erase(ref);
                changed = true;
                break;
            }
        }
        return changed;
    }
}

bool MicroPrologEpilogSanitizePass::unaddressedFrameRetainedSize(const MicroPassContext& context, const CallConv& conv, const uint64_t frameSize, uint64_t& outRetainedSize)
{
    SWC_ASSERT(context.instructions);
    SWC_ASSERT(context.operands);

    outRetainedSize             = 0;
    const MicroReg stackPointer = conv.stackPointer;
    uint64_t       callShadow   = 0;
    bool           hasCall      = false;
    for (const MicroInstr& inst : context.instructions->view())
    {
        if (inst.op == MicroInstrOpcode::Nop || inst.op == MicroInstrOpcode::Label)
            continue;
        const MicroInstrOperand* ops       = inst.ops(*context.operands);
        uint64_t                 immediate = 0;
        if (isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Subtract, immediate) ||
            isStackAdjustWithOp(inst, ops, stackPointer, MicroOp::Add, immediate))
            continue;

        const MicroInstrDef& info = MicroInstr::info(inst.op);
        if (info.flags.has(MicroInstrFlagsE::IsCallInstruction))
        {
            // The encoded aligned call moves the stack pointer itself.
            if (inst.op == MicroInstrOpcode::CallAlignedIndirect)
                return false;
            const CallConv& callee = CallConv::get(ops[info.callConvIndex].callConv);
            if (!conv.stackAlignment || callee.stackAlignment != conv.stackAlignment)
                return false;
            hasCall    = true;
            callShadow = std::max(callShadow, static_cast<uint64_t>(callee.stackShadowSpace));
        }

        if (!ops)
            continue;
        const auto modes = info.resolvedRegModes(ops);
        for (size_t i = 0; i < modes.size(); ++i)
        {
            if (modes[i] != MicroInstrRegMode::None && ops[i].reg == stackPointer)
                return false;
        }
    }

    if (hasCall)
    {
        if (frameSize < callShadow)
            return false;
        outRetainedSize = callShadow + (frameSize - callShadow) % conv.stackAlignment;
    }
    return true;
}

Result MicroPrologEpilogSanitizePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions);
    SWC_ASSERT(context.operands);

    const CallConv& conv                      = CallConv::get(context.callConvKind);
    const bool      changedFramePointerProlog = sanitizePrologueFramePointerSetups(context, conv);
    const bool      changedStackProlog        = sanitizePrologueStackAdjustments(context, conv);
    const bool      changedStackEpilogue      = sanitizeEpilogueStackAdjustments(context, conv);
    const bool      changedUnusedSaves        = eraseUnusedRegisterSaves(context, conv);
    const bool      changedUnusedFrame        = trimUnusedStackFrame(context, conv);
    const bool      changedCompactFrame       = compactUnusedStackPrefix(context, conv);
    const bool      changedFrameLayout        = layOutFrameByUse(context, conv);
    const bool      changedReservedCallFrame  = reserveBodyCallFrame(context, conv);
    const bool      changedLoopCallFrame      = hoistLoopCallFrame(context, conv);
    const bool      changedStackProbeProlog   = expandLargePrologueStackAdjustments(context, conv);
    const bool      changedStackProbeBody     = expandLargeBodyStackAdjustments(context, conv);
    const bool      changedTailCall           = formStackFreeTailCall(context, conv);
    const bool      changedShrinkWrap         = sinkPrologueBelowEarlyExit(context, conv);
    const bool      changedReturnTails        = shareIdenticalReturnTails(context, conv);
    const bool      changedLoopExitCopies     = sinkLoopExitCopies(context, conv);
    const bool      changed                   = changedFramePointerProlog || changedStackProlog || changedStackProbeProlog || changedStackProbeBody || changedStackEpilogue || changedUnusedSaves || changedUnusedFrame || changedCompactFrame || changedFrameLayout || changedReservedCallFrame || changedLoopCallFrame || changedTailCall || changedShrinkWrap || changedReturnTails || changedLoopExitCopies;
    context.passChanged                       = changed;
    return Result::Continue;
}

SWC_END_NAMESPACE();

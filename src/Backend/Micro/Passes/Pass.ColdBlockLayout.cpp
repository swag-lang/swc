#include "pch.h"
#include "Backend/Micro/Passes/Pass.ColdBlockLayout.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroInstrInfo.h"
#include "Backend/Micro/MicroLabelHelpers.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Main/TaskContext.h"
#include "Support/Report/Assert.h"

// Cold block layout. See the header for why it exists and why it runs last.
//
// Two shapes reach this pass, both straight-line and both holding a report:
//
//     jcc  L                        jncc C
//     ...report...           ->   L:
//   L:                              ...
//                                 C:
//                                   ...report...
//                                   jmp  L
//
//     jmp  L                      L:
//   F:                              ...
//     ...report...           ->   F:
//   L:                              ...report...
//                                   jmp  L
//
// The first is a guard whose success jumps over the report. The second is a
// report several tests branch to, behind a jump the passing path takes; once
// the report is gone that jump targets the next instruction and is dropped.
// A report that already ends with a jump of its own, or with the trap behind
// a report that never returns, keeps it and needs none added.
//
// A loop's early return has the first shape without a report: the body jumps
// over a straight line that ends in `ret`. It runs once per call at most, so it
// leaves the loop for the end like a report, and the iteration that continues
// falls through instead of taking a jump - one taken branch per trip fewer, as
// a block placement that keeps loop bodies contiguous lays out a search loop.
// Only a leaf exit moves: one that touches neither the stack nor a call, so no
// epilogue changes place.

SWC_BEGIN_NAMESPACE();

namespace
{
    using MicroLabelHelpers::tryGetJumpTargetLabelId;
    using MicroLabelHelpers::tryGetLabelId;

    FlatKeySet collectColdCallRefs(const MicroBuilder& builder)
    {
        // Compiler-owned thunks have no runtime symbols and can be lowered before sema setup.
        if (builder.codeRelocations().empty())
            return {};
        FlatKeySet          refs    = MicroPassHelpers::collectReportCallRefs(builder);
        const IdentifierRef writeId = builder.ctx().idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::ValueBorrowWrite);
        for (const MicroRelocation& relocation : builder.codeRelocations())
        {
            const MicroInstr* call = builder.instructions().ptr(relocation.instructionRef);
            if (call && call->compilerSafetyCall && relocation.targetSymbol && relocation.targetSymbol->idRef() == writeId)
                refs.insert(relocation.instructionRef.get());
        }
        return refs;
    }

    bool isUnconditionalLabelJump(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        return inst.op == MicroInstrOpcode::JumpCond && ops && ops[0].cpuCond == MicroCond::Unconditional;
    }

    // Control never runs past this instruction into the next one.
    bool endsControlFlow(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        return inst.op == MicroInstrOpcode::Ret || inst.op == MicroInstrOpcode::Trap || inst.op == MicroInstrOpcode::JumpReg ||
               inst.op == MicroInstrOpcode::JumpTableData || isUnconditionalLabelJump(inst, ops);
    }

    struct ColdBlock
    {
        MicroInstrRef guardRef = MicroInstrRef::invalid(); // The jump skipping the block, or the one in front of its label.
        MicroInstrRef firstRef = MicroInstrRef::invalid();
        MicroInstrRef lastRef  = MicroInstrRef::invalid();
        MicroInstrRef joinRef  = MicroInstrRef::invalid(); // The label the block falls into; invalid when it jumps away.
        uint32_t      joinId   = 0;
        bool          skipped  = false; // First shape: the guard jumps over the block.
    };

    // Walks the straight line opened at `firstRef`. It is a report when it holds
    // one of the calls and ends either by falling into a label or with a jump of
    // its own. `skipTarget` is the label a guard jumps to; the block then has to
    // end exactly there.
    // An instruction a moved early return may hold: nothing that reads or
    // writes the stack, so the frame the exit leaves through stays where the
    // unwind information describes it.
    bool isLeafExitInstruction(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroReg stackPointer)
    {
        if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop || MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::IsCallInstruction))
            return false;
        for (uint32_t i = 0; ops && i < inst.numOperands; ++i)
        {
            if (ops[i].reg == stackPointer)
                return false;
        }
        return true;
    }

    // `exitStackPointer` is valid when the block may instead be a leaf early
    // return: no report, ending in `ret` right before the skip target.
    bool matchColdBlock(ColdBlock& outBlock, const MicroPassContext& context, const FlatKeySet& coldCalls, MicroInstrRef firstRef, const uint32_t* skipTarget, const MicroReg exitStackPointer = MicroReg::invalid())
    {
        const MicroStorage&        storage  = *context.instructions;
        const MicroOperandStorage& operands = *context.operands;

        bool          hasColdCall = false;
        bool          jumpsAway   = false;
        bool          returns     = false;
        bool          leafExit    = exitStackPointer.isValid();
        MicroInstrRef lastRef     = MicroInstrRef::invalid();
        for (MicroStorage::ConstIterator it{&storage, firstRef}; it.current.isValid(); ++it)
        {
            const MicroInstrRef      ref  = it.current;
            const MicroInstr*        inst = &*it;
            const MicroInstrOperand* ops  = inst->ops(operands);

            if (inst->op == MicroInstrOpcode::Label)
            {
                // Several tests can enter the same fallback, including a final test that
                // jumps over it. Its entry label moves with the block in either shape.
                uint32_t labelId = 0;
                if (ref == firstRef && tryGetLabelId(labelId, *inst, ops) && (!skipTarget || labelId != *skipTarget))
                {
                    lastRef = ref;
                    continue;
                }

                if (!(hasColdCall || (leafExit && returns)) || !tryGetLabelId(labelId, *inst, ops) || (skipTarget && labelId != *skipTarget))
                    return false;
                outBlock.firstRef = firstRef;
                outBlock.lastRef  = lastRef;
                outBlock.joinRef  = jumpsAway ? MicroInstrRef::invalid() : ref;
                outBlock.joinId   = labelId;
                return true;
            }

            // A jump of its own may only close the block, and nothing else may leave it.
            if (jumpsAway || inst->op == MicroInstrOpcode::JumpTableData || inst->op == MicroInstrOpcode::LoadLabelAddress)
                return false;
            leafExit = leafExit && isLeafExitInstruction(*inst, ops, exitStackPointer);
            if (inst->op == MicroInstrOpcode::Ret && leafExit && !hasColdCall)
            {
                jumpsAway = true;
                returns   = true;
                lastRef   = ref;
                continue;
            }
            // The trap behind a report that never returns closes the block like a jump of its own.
            jumpsAway = isUnconditionalLabelJump(*inst, ops) || (inst->op == MicroInstrOpcode::Trap && hasColdCall);
            if (MicroInstrInfo::isTerminatorInstruction(*inst) && !jumpsAway)
                return false;

            hasColdCall = hasColdCall || coldCalls.contains(ref.get());
            lastRef     = ref;
        }

        return false;
    }
}

Result MicroColdBlockLayoutPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);

    context.coldTailRef = MicroInstrRef::invalid();
    if (!context.builder)
        return Result::Continue;
    if (context.instructions->count() == 0)
        return Result::Continue;
    if (!context.builder->hasLabelReferences())
        return Result::Continue;

    // Generated value-borrow calls are the fallback of an inline extent test. They return
    // normally and use the same cold-block return edge as a report does.
    const FlatKeySet coldCalls = collectColdCallRefs(*context.builder);

    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;

    // The spans of the loops, as [header, back edge] ordinals: an early return
    // moves only from inside one.
    SmallVector<std::pair<uint32_t, uint32_t>> loops;
    {
        FlatKeyMap<uint32_t, uint32_t> labelOrdinals;
        uint32_t                       ordinal = 0;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it, ++ordinal)
        {
            const MicroInstrOperand* ops     = it->ops(operands);
            uint32_t                 labelId = 0;
            if (it->op == MicroInstrOpcode::Label && tryGetLabelId(labelId, *it, ops))
                labelOrdinals.getOrInsert(labelId) = ordinal;
            else if (tryGetJumpTargetLabelId(labelId, *it, ops))
            {
                if (const uint32_t* header = labelOrdinals.find(labelId))
                    loops.push_back({*header, ordinal});
            }
        }
    }
    if (coldCalls.empty() && loops.empty())
        return Result::Continue;
    const MicroReg stackPointer = CallConv::get(context.callConvKind).stackPointer;

    // The blocks land behind the last instruction, which must not run into them.
    const MicroInstr* tail = storage.ptr(storage.lastInstructionRef());
    if (!tail || !endsControlFlow(*tail, tail->ops(operands)))
        return Result::Continue;

    // Recognition reads the listing as lowering left it; the moves come after,
    // so a block never sees another one's relocated half.
    SmallVector<ColdBlock> blocks;
    MicroInstrRef          previousRef  = MicroInstrRef::invalid();
    const auto             view         = storage.view();
    auto                   it           = view.begin();
    const auto             endIt        = view.end();
    uint32_t               ordinal      = 0;
    bool                   inLeafPrefix = context.windowsUnwindBeginRef.isValid();
    while (it != endIt)
    {
        const MicroInstrRef      ref  = it.current;
        const MicroInstr*        inst = &*it;
        const MicroInstrOperand* ops  = inst->ops(operands);
        ColdBlock                block;
        bool                     matched = false;

        // The Windows runtime-function range can start only after the leaf return.
        inLeafPrefix &= ref != context.windowsUnwindBeginRef;
        if (inLeafPrefix)
        {
            previousRef = ref;
            ++it;
            ++ordinal;
            continue;
        }

        uint32_t targetId = 0;
        if (tryGetJumpTargetLabelId(targetId, *inst, ops) && ops[0].cpuCond != MicroCond::Unconditional)
        {
            MicroCond inverted = MicroCond::Unconditional;
            if (MicroPassHelpers::invertCondition(inverted, ops[0].cpuCond))
            {
                auto       nextIt = it;
                const bool inLoop = std::ranges::any_of(loops, [ordinal](const auto& loop) { return loop.first < ordinal && ordinal < loop.second; });
                ++nextIt;
                matched        = matchColdBlock(block, context, coldCalls, nextIt.current, &targetId, inLoop ? stackPointer : MicroReg::invalid());
                block.skipped  = true;
                block.guardRef = ref;
            }
        }
        else if (inst->op == MicroInstrOpcode::Label && previousRef.isValid())
        {
            const MicroInstr* previous = storage.ptr(previousRef);
            if (endsControlFlow(*previous, previous->ops(operands)))
            {
                matched        = matchColdBlock(block, context, coldCalls, ref, nullptr);
                block.guardRef = previousRef;
            }
        }

        if (!matched)
        {
            previousRef = ref;
            ++it;
            ++ordinal;
            continue;
        }

        blocks.push_back(block);
        // The guard will immediately precede the next label once the block moves.
        // In particular, an inverted conditional falls through to that label, even
        // if the moved block ended in a trap. The next block must keep that entry.
        previousRef = block.guardRef;
        for (it = MicroStorage::Iterator{&storage, ref}; it.current != block.lastRef; ++it)
            ++ordinal;
        ++it;
        ++ordinal;
    }

    if (blocks.empty())
        return Result::Continue;

    for (const ColdBlock& block : blocks)
    {
        MicroInstrRef firstRef = block.firstRef;
        MicroInstrRef lastRef  = block.lastRef;

        if (block.skipped)
        {
            const uint64_t    coldId = context.builder->createLabel().get();
            MicroInstrOperand labelOps[1];
            labelOps[0].valueU64 = coldId;
            firstRef             = storage.insertDerivedBefore(operands, block.firstRef, MicroInstrOpcode::Label, labelOps);

            MicroInstrOperand* guardOps = storage.ptr(block.guardRef)->ops(operands);
            MicroCond          inverted = MicroCond::Unconditional;
            SWC_INTERNAL_CHECK(MicroPassHelpers::invertCondition(inverted, guardOps[0].cpuCond));
            guardOps[0].cpuCond  = inverted;
            guardOps[2].valueU64 = coldId;
        }

        if (block.joinRef.isValid())
        {
            MicroInstrOperand jumpOps[3] = {};
            jumpOps[0].cpuCond           = MicroCond::Unconditional;
            jumpOps[1].opBits            = MicroOpBits::B32;
            jumpOps[2].valueU64          = block.joinId;
            lastRef                      = storage.insertDerivedBefore(operands, block.joinRef, MicroInstrOpcode::JumpCond, jumpOps);
        }

        storage.moveRangeToEnd(firstRef, lastRef);
        if (context.coldTailRef.isInvalid())
            context.coldTailRef = firstRef;
    }

    // The jump the passing path took over a report now reaches the next instruction.
    for (const ColdBlock& block : blocks)
    {
        if (block.skipped)
            continue;
        const MicroInstr* guard = storage.ptr(block.guardRef);
        const MicroInstr* next  = storage.ptr(storage.findNextInstructionRef(block.guardRef));
        if (!guard || !next)
            continue;
        const MicroInstrOperand* guardOps = guard->ops(operands);
        uint32_t                 guardId  = 0;
        uint32_t                 nextId   = 0;
        if (isUnconditionalLabelJump(*guard, guardOps) && tryGetJumpTargetLabelId(guardId, *guard, guardOps) &&
            next->op == MicroInstrOpcode::Label && tryGetLabelId(nextId, *next, next->ops(operands)) && guardId == nextId)
            storage.erase(block.guardRef);
    }

    context.builder->invalidateControlFlowGraph();
    context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();

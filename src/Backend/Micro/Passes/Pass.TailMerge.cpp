#include "pch.h"
#include "Backend/Micro/Passes/Pass.TailMerge.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroLabelHelpers.h"
#include "Backend/Micro/MicroOperands.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/PointerSet.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"

// Tail merging. See the header for why it exists and what a merge may cost.
//
//     A:  a1                       A:  a1
//         lea  x                   M:  lea  x
//         call drop                    call drop
//         jmp  L                       jmp  L
//     B:  b1                 ->    B:  b1
//         lea  x                       jmp  M
//         call drop
//         jmp  L
//
// The paths that reach one point - a label, a return, or a trap - are compared
// backwards from that point. The walk crosses labels, which move to the matching place
// of the retained copy, and conditional jumps to the same target. It stops at anything
// that ends control flow.
//
// Each round works on a snapshot of the listing. A round merges the instructions that
// several paths share up to the first difference; the next one sees the new label as a
// meeting point of its own, which merges paths that share more with each other than
// with the copy retained first.

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_NO_INDEX = std::numeric_limits<uint32_t>::max();

    struct TailItem
    {
        MicroInstrRef          ref;
        const MicroRelocation* relocation = nullptr;
        uint32_t               hash       = 0;
        bool                   label      = false;
        bool                   endsFlow   = false; // Control never runs into the next item.
        bool                   barrier    = false; // Never part of a merged run.
        bool                   call       = false;
        bool                   inLoop     = false;
        bool                   retained   = false; // Another path runs this copy: it must stay.
        bool                   erased     = false;
    };

    // One path reaching a meeting point: its last instruction, and the jump, return or trap
    // behind it. The path that falls into the label has none.
    struct TailPath
    {
        uint32_t last = K_NO_INDEX;
        uint32_t exit = K_NO_INDEX;
    };

    struct TailMatch
    {
        uint32_t keptFirst    = K_NO_INDEX;
        uint32_t droppedFirst = K_NO_INDEX;
        uint32_t count        = 0;
        bool     hasCall      = false;
        bool     inLoop       = false;

        // The labels met inside the dropped run, each with the retained instruction it now names.
        SmallVector<std::pair<uint32_t, uint32_t>> labels;
    };

    class TailMerger
    {
    public:
        explicit TailMerger(MicroPassContext& context) :
            context_(&context),
            storage_(context.instructions),
            operands_(context.operands)
        {
        }

        bool runRound()
        {
            collectItems();
            collectPaths();

            bool changed = false;
            for (auto& [target, paths] : labelPaths_)
                changed |= mergePaths(paths, target);
            changed |= mergePaths(returnPaths_, K_NO_INDEX);
            changed |= mergePaths(trapPaths_, K_NO_INDEX);
            return changed;
        }

    private:
        const MicroInstr&        instOf(const uint32_t index) const { return *storage_->ptr(items_[index].ref); }
        const MicroInstrOperand* opsOf(const uint32_t index) const { return instOf(index).ops(*operands_); }

        static bool isUnconditionalJump(const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            return inst.op == MicroInstrOpcode::JumpCond && ops[0].cpuCond == MicroCond::Unconditional;
        }

        void collectItems()
        {
            relocations_.clear();
            const std::vector<MicroRelocation>& relocations = context_->builder->codeRelocations();
            for (uint32_t i = 0; i < relocations.size(); ++i)
            {
                if (relocations[i].instructionRef.isValid())
                    relocations_.emplace(relocations[i].instructionRef.get(), i);
            }

            items_.clear();
            items_.reserve(storage_->count());
            labelItems_.clear();
            mergeLabels_.clear();
            SmallVector<std::pair<uint32_t, uint32_t>> loops;

            // The Windows runtime-function range can start behind a leaf return: nothing may
            // cross into the prefix it leaves out.
            bool inLeafPrefix = context_->windowsUnwindBeginRef.isValid();
            for (auto it = storage_->view().begin(), end = storage_->view().end(); it != end; ++it)
            {
                inLeafPrefix &= it.current != context_->windowsUnwindBeginRef;
                if (it->op == MicroInstrOpcode::Nop)
                    continue;

                const MicroInstr&        inst  = *it;
                const MicroInstrOperand* ops   = inst.ops(*operands_);
                const auto               index = static_cast<uint32_t>(items_.size());
                TailItem                 item{.ref = it.current};

                uint32_t labelId = 0;
                if (MicroLabelHelpers::tryGetLabelId(labelId, inst, ops))
                {
                    item.label                       = true;
                    labelItems_.getOrInsert(labelId) = index;
                }
                else if (MicroLabelHelpers::tryGetJumpTargetLabelId(labelId, inst, ops))
                {
                    if (const uint32_t* header = labelItems_.find(labelId))
                        loops.push_back({*header, index});
                }

                classify(item, inst, ops);
                item.barrier |= inLeafPrefix || it.current == context_->windowsUnwindBeginRef;
                if (!item.label && !item.barrier)
                {
                    if (const uint32_t* relocation = relocations_.find(it.current.get()))
                        item.relocation = &relocations[*relocation];
                    item.hash = hashOf(inst, ops, item.relocation);
                }

                items_.push_back(item);
            }

            for (const auto& [header, backEdge] : loops)
            {
                for (uint32_t i = header; i <= backEdge; ++i)
                    items_[i].inLoop = true;
            }
        }

        static void classify(TailItem& item, const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            switch (inst.op)
            {
                case MicroInstrOpcode::Label:
                    return;

                case MicroInstrOpcode::JumpCond:
                    item.endsFlow = isUnconditionalJump(inst, ops);
                    item.barrier  = item.endsFlow;
                    return;

                case MicroInstrOpcode::Ret:
                case MicroInstrOpcode::Trap:
                case MicroInstrOpcode::JumpReg:
                case MicroInstrOpcode::JumpTableData:
                case MicroInstrOpcode::TailCall:
                case MicroInstrOpcode::TailCallIndirect:
                    item.endsFlow = true;
                    item.barrier  = true;
                    return;

                // The entry of the frame belongs to one path of execution.
                case MicroInstrOpcode::Push:
                case MicroInstrOpcode::JumpCondImm:
                    item.barrier = true;
                    return;

                default:
                    item.call = MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::IsCallInstruction);
                    return;
            }
        }

        static uint32_t hashOf(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroRelocation* relocation)
        {
            uint32_t hash = Math::hashCombine(static_cast<uint32_t>(inst.op), static_cast<uint32_t>(inst.numOperands));
            for (uint32_t i = 0; i < inst.numOperands; ++i)
                hash = Math::hashCombine(hash, ops[i].valueU64);
            if (relocation)
                hash = Math::hashCombine(hash, reinterpret_cast<uint64_t>(relocation->targetSymbol));
            return hash;
        }

        static void fallThrough(SmallVector<TailPath>& paths, const uint32_t last)
        {
            const TailPath path{.last = last};
            paths.insert(paths.begin(), path);
        }

        void collectPaths()
        {
            labelPaths_.clear();
            returnPaths_.clear();
            trapPaths_.clear();
            FlatKeyMap<uint32_t> pathsOfTarget;

            const auto pathsFor = [&](const uint32_t target) -> SmallVector<TailPath>& {
                pathsOfTarget.emplace(target, static_cast<uint32_t>(labelPaths_.size()));
                const uint32_t slot = *pathsOfTarget.find(target);
                if (slot == labelPaths_.size())
                    labelPaths_.push_back({target, {}});
                return labelPaths_[slot].second;
            };

            for (uint32_t i = 0; i < items_.size(); ++i)
            {
                const MicroInstr& inst = instOf(i);
                const uint32_t    last = previousInstruction(i);

                // The path that falls into a label comes first: its copy is the one to keep.
                if (items_[i].label)
                {
                    if (last != K_NO_INDEX && !items_[i - 1].label)
                        fallThrough(pathsFor(firstInstructionFrom(i)), last);
                    continue;
                }

                if (last == K_NO_INDEX)
                    continue;
                if (inst.op == MicroInstrOpcode::Ret)
                    returnPaths_.push_back({.last = last, .exit = i});
                else if (inst.op == MicroInstrOpcode::Trap)
                    trapPaths_.push_back({.last = last, .exit = i});
                else if (items_[i].endsFlow && inst.op == MicroInstrOpcode::JumpCond)
                {
                    uint32_t labelId = 0;
                    if (!MicroLabelHelpers::tryGetJumpTargetLabelId(labelId, inst, inst.ops(*operands_)))
                        continue;
                    if (const uint32_t* label = labelItems_.find(labelId))
                        pathsFor(firstInstructionFrom(*label)).push_back({.last = last, .exit = i});
                }
            }
        }

        // The instruction that runs right before `index` on the path falling into it, or none.
        uint32_t previousInstruction(uint32_t index) const
        {
            while (index--)
            {
                if (items_[index].label)
                    continue;
                return items_[index].endsFlow || items_[index].barrier ? K_NO_INDEX : index;
            }
            return K_NO_INDEX;
        }

        uint32_t firstInstructionFrom(uint32_t index) const
        {
            while (index < items_.size() && items_[index].label)
                ++index;
            return index;
        }

        bool sameInstruction(const uint32_t left, const uint32_t right) const
        {
            const TailItem& a = items_[left];
            const TailItem& b = items_[right];
            if (a.hash != b.hash || a.barrier || b.barrier || (a.relocation != nullptr) != (b.relocation != nullptr))
                return false;

            const MicroInstr& instA = instOf(left);
            const MicroInstr& instB = instOf(right);
            if (instA.op != instB.op || instA.numOperands != instB.numOperands || instA.compilerSafetyCall != instB.compilerSafetyCall ||
                instA.frameWriteGuard != instB.frameWriteGuard || instA.guardClass != instB.guardClass)
                return false;

            const MicroInstrOperand* opsA = instA.ops(*operands_);
            const MicroInstrOperand* opsB = instB.ops(*operands_);
            for (uint32_t i = 0; i < instA.numOperands; ++i)
            {
                if (opsA[i].valueU64 != opsB[i].valueU64 || opsA[i].hasWideImmediateValue() != opsB[i].hasWideImmediateValue())
                    return false;
                if (opsA[i].hasWideImmediateValue() && !(opsA[i].valueInt.bitWidth() == opsB[i].valueInt.bitWidth() && opsA[i].valueInt.eq(opsB[i].valueInt)))
                    return false;
            }

            return !a.relocation || (a.relocation->form == b.relocation->form && a.relocation->hasSameTarget(*b.relocation));
        }

        // Walks both paths backwards while they hold the same instructions.
        TailMatch matchPaths(const TailPath& kept, const TailPath& dropped) const
        {
            TailMatch                                  match;
            SmallVector<std::pair<uint32_t, uint32_t>> pendingLabels;
            uint32_t                                   keptIndex    = kept.last;
            uint32_t                                   droppedIndex = dropped.last;

            // Labels between the last instruction and the exit name the exit itself, which the
            // dropped path keeps as a jump to the retained copy: only a later round looks at them.
            while (true)
            {
                if (items_[keptIndex].erased || items_[droppedIndex].erased || items_[droppedIndex].retained || !sameInstruction(keptIndex, droppedIndex))
                    break;

                match.keptFirst    = keptIndex;
                match.droppedFirst = droppedIndex;
                match.hasCall |= items_[keptIndex].call;
                match.inLoop |= items_[keptIndex].inLoop || items_[droppedIndex].inLoop;
                ++match.count;

                // The labels in front of this instruction now name the retained one, whether
                // the walk goes on or ends here.
                uint32_t droppedPrevious = droppedIndex;
                while (droppedPrevious && items_[droppedPrevious - 1].label)
                    match.labels.push_back({--droppedPrevious, keptIndex});

                keptIndex    = previousInstruction(keptIndex);
                droppedIndex = previousInstruction(droppedIndex);
                if (keptIndex == K_NO_INDEX || droppedIndex == K_NO_INDEX)
                    break;

                // One path may continue the other in the listing: the two runs stay apart.
                if (droppedIndex > keptIndex ? droppedIndex <= kept.last : keptIndex <= dropped.last)
                    break;
            }

            return match;
        }

        bool worthMerging(const TailMatch& match, const TailPath& dropped, const bool sharedFurtherOn) const
        {
            if (!match.count)
                return false;

            // The jump behind the run now goes to the retained copy, and nothing else changes.
            if (instOf(dropped.exit).op == MicroInstrOpcode::JumpCond && !sharedFurtherOn)
                return match.hasCall || !match.inLoop;

            return match.hasCall && !match.inLoop;
        }

        bool mergePaths(const std::span<TailPath> paths, const uint32_t target)
        {
            if (paths.size() < 2)
                return false;

            const bool sharedFurtherOn = target != K_NO_INDEX && target < items_.size() && mergedRuns_.contains(items_[target].ref.get());
            bool       changed         = false;
            for (uint32_t i = 1; i < paths.size(); ++i)
            {
                const TailPath& dropped = paths[i];
                if (items_[dropped.last].erased || items_[dropped.last].retained)
                    continue;

                TailMatch best;
                uint32_t  compared = 0;
                for (uint32_t j = 0; j < i && compared < MicroOptimizationLimits::TailMerge::K_MAX_COMPARED_PATHS; ++j)
                {
                    if (items_[paths[j].last].hash != items_[dropped.last].hash || items_[paths[j].last].erased)
                        continue;
                    ++compared;
                    TailMatch match = matchPaths(paths[j], dropped);
                    if (match.count > best.count)
                        best = std::move(match);
                }

                if (!worthMerging(best, dropped, sharedFurtherOn))
                    continue;

                merge(best, dropped);
                changed = true;
            }

            return changed;
        }

        uint32_t labelBefore(const uint32_t keptIndex)
        {
            if (const uint32_t* existing = mergeLabels_.find(keptIndex))
                return *existing;

            const uint32_t labelId  = context_->builder->createLabel().get();
            const auto     labelOps = MicroOperands::value(labelId);
            storage_->insertDerivedBefore(*operands_, items_[keptIndex].ref, MicroInstrOpcode::Label, labelOps);
            mergeLabels_.emplace(keptIndex, labelId);
            mergedRuns_.insert(items_[keptIndex].ref.get());
            return labelId;
        }

        void merge(const TailMatch& match, const TailPath& dropped)
        {
            const uint32_t labelId = labelBefore(match.keptFirst);
            for (uint32_t i = match.keptFirst, left = match.count; left; ++i)
            {
                if (items_[i].label)
                    continue;
                items_[i].retained = true;
                --left;
            }

            for (const auto& [label, keptIndex] : match.labels)
                storage_->moveBefore(items_[label].ref, items_[keptIndex].ref);

            for (uint32_t i = match.droppedFirst; i <= dropped.last; ++i)
            {
                if (items_[i].label)
                    continue;
                if (items_[i].relocation)
                    context_->builder->invalidateRelocationForInstruction(items_[i].ref);
                storage_->erase(items_[i].ref);
                items_[i].erased = true;
            }

            redirectExit(match, dropped, labelId);
        }

        // Sends the path that lost its run to the retained copy.
        void redirectExit(const TailMatch& match, const TailPath& dropped, const uint32_t labelId)
        {
            const MicroInstrRef exitRef     = items_[dropped.exit].ref;
            const MicroInstrRef previousRef = storage_->findPreviousInstructionRef(exitRef);
            MicroInstr*         previous    = storage_->ptr(previousRef);

            // The labels in front of the run moved with it, so a run that was entered only
            // through them leaves nothing behind.
            const bool unreachable = previous && previous->op != MicroInstrOpcode::Label && match.droppedFirst && runEndsBefore(match.droppedFirst);
            if (unreachable)
            {
                storage_->erase(exitRef);
                items_[dropped.exit].erased = true;
                return;
            }

            // A branch around the run now branches to the retained copy instead.
            const MicroInstrRef nextRef = storage_->findNextInstructionRef(exitRef);
            const MicroInstr*   next    = storage_->ptr(nextRef);
            if (previous && next && previous->op == MicroInstrOpcode::JumpCond && next->op == MicroInstrOpcode::Label)
            {
                MicroInstrOperand* guardOps = previous->ops(*operands_);
                uint32_t           guardId = 0, nextId = 0;
                MicroCond          inverted = MicroCond::Unconditional;
                if (MicroLabelHelpers::tryGetJumpTargetLabelId(guardId, *previous, guardOps) && MicroLabelHelpers::tryGetLabelId(nextId, *next, next->ops(*operands_)) &&
                    guardId == nextId && MicroPassHelpers::invertCondition(inverted, guardOps[0].cpuCond))
                {
                    guardOps[0].cpuCond  = inverted;
                    guardOps[2].valueU64 = labelId;
                    storage_->erase(exitRef);
                    items_[dropped.exit].erased   = true;
                    items_[dropped.exit].endsFlow = false;
                    return;
                }
            }

            const auto jumpOps = MicroOperands::jump(MicroCond::Unconditional, MicroOpBits::B32, labelId);
            storage_->insertDerivedBefore(*operands_, exitRef, MicroInstrOpcode::JumpCond, jumpOps);
            storage_->erase(exitRef);
            items_[dropped.exit].erased = true;
        }

        // Whether control stops before the run, once the labels in front of it are gone.
        bool runEndsBefore(uint32_t index) const
        {
            while (index--)
            {
                if (!items_[index].label)
                    return items_[index].endsFlow;
            }
            return false;
        }

        MicroPassContext*    context_  = nullptr;
        MicroStorage*        storage_  = nullptr;
        MicroOperandStorage* operands_ = nullptr;

        std::vector<TailItem>                                   items_;
        std::vector<std::pair<uint32_t, SmallVector<TailPath>>> labelPaths_;
        SmallVector<TailPath>                                   returnPaths_;
        SmallVector<TailPath>                                   trapPaths_;
        FlatKeyMap<uint32_t>                                    relocations_;
        FlatKeyMap<uint32_t>                                    labelItems_;
        FlatKeyMap<uint32_t>                                    mergeLabels_;

        // First instructions of the retained runs of every round.
        FlatKeySet mergedRuns_;
    };
}

Result MicroTailMergePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);

    if (!context.builder || context.builder->backendBuildCfg().debugInfo || !context.builder->hasLabelReferences())
        return Result::Continue;

    TailMerger merger(context);
    for (uint32_t round = 0; round < MicroOptimizationLimits::TailMerge::K_MAX_ROUNDS; ++round)
    {
        if (!merger.runRound())
            break;
        context.builder->invalidateControlFlowGraph();
        context.passChanged = true;
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();

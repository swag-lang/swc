#include "pch.h"
#include "Backend/Micro/Passes/Pass.BranchSimplify.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroCompare.h"
#include "Backend/Micro/MicroInstrInfo.h"
#include "Backend/Micro/MicroLabelHelpers.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/Passes/Pass.BranchSimplify.Internal.h"
#include "Backend/Micro/Passes/Pass.SsaValuePropagation.Internal.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Main/TaskContext.h"
#include "Support/Math/ApInt.h"
#include "Support/Report/Assert.h"

// Pre-RA branch simplification and CFG cleanup.
//
// The pass focuses on monotonic structural rewrites that compose well with the
// fixed-point loop in MicroPassManager:
//
//   - Fold conditional branches whose compare inputs are known constants.
//   - Thread jumps through empty trampoline blocks (`L0: jmp L1`).
//   - Erase jumps whose target is the immediate fall-through label run.
//   - Remove instructions that become unreachable after a terminator.
//   - Drop CFG-unreachable instructions when the builder can rebuild a precise CFG.
//   - If-convert the smallest branch shapes into conditional moves.
//
// The pass never invents new blocks or labels. It only retargets / erases
// existing jumps and then lets the surrounding optimization loop rebuild SSA.

SWC_BEGIN_NAMESPACE();

namespace
{
    using MicroLabelHelpers::tryGetJumpTargetLabelId;
    using MicroLabelHelpers::tryGetLabelId;

    // A register value known at compile time, and the WIDTH it is known at: a narrower
    // definition says nothing about the bits above it, which a wider reader would observe.
    // Every producer records the width it actually wrote and every consumer refuses to read
    // wider than that.
    using KnownValue = MicroSsaKnownValue;

    KnownValue makeKnownValue(uint64_t value, MicroOpBits opBits)
    {
        return {.value = value & getBitsMask(opBits), .opBits = opBits};
    }

    // The part of a known value a definition of 'writeBits' leaves behind: the copy carries
    // the low 'writeBits' bits, and anything the source itself did not define stays unknown.
    KnownValue narrowKnownValue(const KnownValue& source, MicroOpBits writeBits)
    {
        const MicroOpBits resultBits = getNumBits(writeBits) < getNumBits(source.opBits) ? writeBits : source.opBits;
        return makeKnownValue(source.value, resultBits);
    }

    // Whether a read of 'readBits' from 'reg' observes only known bits: a dword integer
    // definition also proves its zero upper half to a qword read.
    bool isKnownAtLeast(const KnownValue& value, MicroOpBits readBits, MicroReg reg)
    {
        return value.covers(readBits, reg);
    }

    // Whether a definition is a dword operation: on x86-64 it writes the whole register with a
    // zero upper half, so a qword read of the result is the dword value.
    bool definesZeroedUpperHalf(const MicroInstr& def, const MicroInstrOperand* ops)
    {
        switch (def.op)
        {
            case MicroInstrOpcode::OpBinaryRegImm:
                return ops[1].opBits == MicroOpBits::B32 && MicroPassHelpers::isFlagReuseSafeMicroOp(ops[2].microOp);
            case MicroInstrOpcode::OpBinaryRegReg:
                return ops[2].opBits == MicroOpBits::B32 && MicroPassHelpers::isFlagReuseSafeMicroOp(ops[3].microOp);
            case MicroInstrOpcode::LoadAddrRegMem:
                return ops[2].opBits == MicroOpBits::B32;
            default:
                return false;
        }
    }

    using KnownValueTraits  = MicroSsaKnownValueTraits;
    using KnownValueContext = MicroSsaKnownValueContext;

    // Label ordinals, label reference counts and register mentions. The branch scans are rebuilt
    // after every rewrite into thread-local caches, so a cleared table is refilled in place.
    using CountTable         = FlatKeyMap<uint32_t>;
    using RetainedCountTable = TrackedClearFlatKeyMap<uint32_t>;

    struct ProgramLayout
    {
        std::vector<MicroInstrRef>    order;
        mutable std::vector<uint32_t> ordinalByRef;
        size_t                        ordinalSlotCount = 0;
        mutable bool                  ordinalsBuilt    = false;
        RetainedCountTable            labelOrdinalById;
        bool                          hasAnyLabel         = false;
        bool                          hasConditionalJump  = false;
        bool                          hasImmediateCompare = false;
        bool                          hasRegisterCompare  = false;
        // A subtraction, which sets the flags of the compare of its operands.
        bool hasSubtract     = false;
        bool hasSetCondition = false;
        bool hasIntegerClear = false;

        uint32_t ordinalOf(MicroInstrRef ref) const
        {
            if (ref.get() >= ordinalSlotCount)
                return std::numeric_limits<uint32_t>::max();
            if (!ordinalsBuilt)
            {
                ordinalByRef.resize(ordinalSlotCount);
                for (uint32_t ordinal = 0; ordinal < order.size(); ++ordinal)
                    ordinalByRef[order[ordinal].get()] = ordinal;
                ordinalsBuilt = true;
            }
            return ordinalByRef[ref.get()];
        }
    };

    bool tryInferInstructionConstant(KnownValue& outValue, const KnownValueContext& context, const uint32_t, const MicroSsaState::ValueInfo& valueInfo, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags)
    {
        if (!valueInfo.instRef.isValid() || !valueInfo.reg.isVirtualInt())
            return false;

        SWC_ASSERT(context.storage != nullptr);
        SWC_ASSERT(context.operands != nullptr);

        const MicroInstr* inst = context.storage->ptr(valueInfo.instRef);
        if (!inst)
            return false;

        const MicroInstrOperand* ops = inst->ops(*context.operands);
        if (!ops)
            return false;

        switch (inst->op)
        {
            case MicroInstrOpcode::LoadRegImm:
                if (ops[0].reg != valueInfo.reg)
                    return false;

                outValue = makeKnownValue(ops[2].valueU64, ops[1].opBits);
                return true;

            case MicroInstrOpcode::ClearReg:
                if (ops[0].reg != valueInfo.reg)
                    return false;

                outValue = makeKnownValue(0, ops[1].opBits);
                return true;

            case MicroInstrOpcode::LoadRegReg:
            {
                if (ops[0].reg != valueInfo.reg)
                    return false;

                // A narrower copy still carries a known value, just a narrower one. This is the
                // shape every materialized boolean takes ('%2 = 1' then a 'b8' copy into the
                // register the guard compares), so refusing it would leave the guard unfolded
                // until another pass happens to collapse the copy.
                KnownValue inputValue;
                if (!tryGetKnownReachingValue(inputValue, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef))
                    return false;

                outValue = narrowKnownValue(inputValue, ops[2].opBits);
                return true;
            }

            case MicroInstrOpcode::OpBinaryRegImm:
            {
                if (ops[0].reg != valueInfo.reg)
                    return false;

                KnownValue inputValue;
                if (!tryGetKnownReachingValue(inputValue, context, knownValues, knownFlags, ops[0].reg, valueInfo.instRef))
                    return false;
                if (!isKnownAtLeast(inputValue, ops[1].opBits, ops[0].reg))
                    return false;

                uint64_t   foldedValue = 0;
                const auto status      = MicroPassHelpers::foldBinaryImmediate(foldedValue, inputValue.value, ops[3].valueU64, ops[2].microOp, ops[1].opBits);
                if (status != Math::FoldStatus::Ok)
                    return false;

                outValue = makeKnownValue(foldedValue, ops[1].opBits);
                return true;
            }

            case MicroInstrOpcode::OpBinaryRegReg:
            {
                if (ops[0].reg != valueInfo.reg)
                    return false;

                KnownValue lhs;
                KnownValue rhs;
                if (!tryGetKnownReachingValue(lhs, context, knownValues, knownFlags, ops[0].reg, valueInfo.instRef))
                    return false;
                if (!tryGetKnownReachingValue(rhs, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef))
                    return false;
                if (!isKnownAtLeast(lhs, ops[2].opBits, ops[0].reg) || !isKnownAtLeast(rhs, ops[2].opBits, ops[1].reg))
                    return false;

                uint64_t   foldedValue = 0;
                const auto status      = MicroPassHelpers::foldBinaryImmediate(foldedValue, lhs.value, rhs.value, ops[3].microOp, ops[2].opBits);
                if (status != Math::FoldStatus::Ok)
                    return false;

                outValue = makeKnownValue(foldedValue, ops[2].opBits);
                return true;
            }

            default:
                break;
        }

        return false;
    }

    // A table dispatch reaches every label its jump names, and its table's label is read for its
    // address: each counts as a reference, so no rewrite takes such a label for one entered only from
    // the jumps it sees. Only a jump through a register that names no label hides its targets.
    template<typename Table>
    bool countComputedJumpLabels(Table& labelReferences, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (!ops || inst.numOperands < 2)
            return false;
        for (uint8_t operandIndex = 1; operandIndex < inst.numOperands; ++operandIndex)
            ++labelReferences.getOrInsert(static_cast<uint32_t>(ops[operandIndex].valueU64));
        return true;
    }

    void buildProgramLayout(ProgramLayout& outLayout, const MicroStorage& storage, const MicroOperandStorage& operands, RetainedCountTable* outLabelReferences = nullptr, bool* outHiddenJump = nullptr)
    {
        outLayout.order.clear();
        outLayout.order.reserve(storage.count());
        if (outLabelReferences)
            outLabelReferences->clear();
        if (outHiddenJump)
            *outHiddenJump = false;
        // Only a few branch fusions query ordinals. Retain the table's capacity,
        // but defer filling it until one of those queries actually occurs.
        outLayout.ordinalSlotCount = storage.slotCount();
        outLayout.ordinalsBuilt    = false;
        outLayout.labelOrdinalById.clear();
        outLayout.hasAnyLabel         = false;
        outLayout.hasConditionalJump  = false;
        outLayout.hasImmediateCompare = false;
        outLayout.hasRegisterCompare  = false;
        outLayout.hasSubtract         = false;
        outLayout.hasSetCondition     = false;
        outLayout.hasIntegerClear     = false;

        uint32_t ordinal = 0;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it, ++ordinal)
        {
            outLayout.order.push_back(it.current);
            if (outLabelReferences && (it->op == MicroInstrOpcode::JumpReg || it->op == MicroInstrOpcode::LoadLabelAddress))
            {
                if (!countComputedJumpLabels(*outLabelReferences, *it, it->ops(operands)) && outHiddenJump)
                    *outHiddenJump = true;
                continue;
            }

            uint32_t labelId = 0;
            if (it->op == MicroInstrOpcode::Label)
            {
                outLayout.hasAnyLabel = true;
                if (tryGetLabelId(labelId, *it, it->ops(operands)))
                    outLayout.labelOrdinalById.getOrInsert(labelId) = ordinal;
            }
            else if (it->op == MicroInstrOpcode::JumpCond)
            {
                const MicroInstrOperand* ops = it->ops(operands);
                if (outLabelReferences && tryGetJumpTargetLabelId(labelId, *it, ops))
                    ++outLabelReferences->getOrInsert(labelId);
                outLayout.hasConditionalJump |= ops && ops[0].cpuCond != MicroCond::Unconditional;
            }
            else if (it->op == MicroInstrOpcode::CmpRegImm)
                outLayout.hasImmediateCompare = true;
            else if (it->op == MicroInstrOpcode::CmpRegReg)
                outLayout.hasRegisterCompare = true;
            else if (it->op == MicroInstrOpcode::OpBinaryRegReg || it->op == MicroInstrOpcode::OpBinaryRegImm)
            {
                const MicroInstrOperand* ops = it->ops(operands);
                outLayout.hasSubtract |= ops && ops[it->op == MicroInstrOpcode::OpBinaryRegReg ? 3 : 2].microOp == MicroOp::Subtract;
            }
            else if (it->op == MicroInstrOpcode::SetCondReg)
                outLayout.hasSetCondition = true;
            else if (it->op == MicroInstrOpcode::ClearReg)
            {
                const MicroInstrOperand* ops = it->ops(operands);
                outLayout.hasIntegerClear |= ops && ops[0].reg.isInt();
            }
        }
    }

    struct ProgramLayoutCache
    {
        ProgramLayout        layout;
        const ProgramLayout* borrowed = nullptr;
        bool                 built    = false;

        void invalidate()
        {
            borrowed = nullptr;
            built    = false;
        }

        void borrow(const ProgramLayout& source)
        {
            borrowed = &source;
            built    = false;
        }

        const ProgramLayout& get(const MicroStorage& storage, const MicroOperandStorage& operands)
        {
            if (borrowed)
                return *borrowed;
            if (!built)
            {
                buildProgramLayout(layout, storage, operands);
                built = true;
            }
            return layout;
        }
    };

    // Every branch-shape transform below opens on the same walk: the program order
    // with its label ordinals, how many jumps name each label, and how many operands
    // mention each virtual integer register. All of it is a pure function of the
    // instruction stream, so one walk serves a whole pass run and is redone only
    // after a transform has rewritten that stream.
    struct BranchScan
    {
        ProgramLayout                  layout;
        RetainedCountTable             labelReferences;
        RetainedCountTable             mentions;
        FlatKeyMap<uint32_t, uint64_t> diamondImmediateLabelReferences;
        bool                           hiddenJump        = false;
        bool                           diamondScanUsable = true;
    };

    struct BranchScanCache
    {
        BranchScan scan;
        bool       built         = false;
        bool       layoutBuilt   = false;
        const bool countMentions = true;

        void invalidate()
        {
            built       = false;
            layoutBuilt = false;
        }

        void ensureLayout(MicroStorage& storage, MicroOperandStorage& operands)
        {
            if (!layoutBuilt)
            {
                RetainedCountTable* labelReferences = countMentions ? nullptr : &scan.labelReferences;
                bool*               hiddenJump      = countMentions ? nullptr : &scan.hiddenJump;
                buildProgramLayout(scan.layout, storage, operands, labelReferences, hiddenJump);
                layoutBuilt = true;
            }
        }
    };

    struct RelocationRefCache
    {
        FlatKeySet refs;
        bool       built = false;

        void invalidate()
        {
            built = false;
        }

        const FlatKeySet& get(const MicroPassContext& context)
        {
            if (!built)
            {
                refs.clear();
                if (context.builder)
                {
                    for (const MicroRelocation& reloc : context.builder->codeRelocations())
                    {
                        if (reloc.instructionRef.isValid())
                            refs.insert(reloc.instructionRef.get());
                    }
                }
                built = true;
            }
            return refs;
        }
    };

    struct JumpLabelReferenceCache
    {
        RetainedCountTable        counts;
        const RetainedCountTable* borrowed   = nullptr;
        bool                      built      = false;
        bool                      hiddenJump = false;

        void invalidate()
        {
            borrowed = nullptr;
            built    = false;
        }

        void borrow(const RetainedCountTable& source)
        {
            // Keep the same scratch-node lifetime as a fresh count build.
            counts.clear();
            borrowed = &source;
            built    = false;
        }

        // Null when a jump through a register names no label: its targets are unknown.
        const RetainedCountTable* get(const MicroStorage& storage, const MicroOperandStorage& operands)
        {
            if (borrowed)
                return borrowed;
            if (!built)
            {
                counts.clear();
                hiddenJump = false;
                for (const MicroInstr& inst : storage.view())
                {
                    if (inst.op == MicroInstrOpcode::JumpReg || inst.op == MicroInstrOpcode::LoadLabelAddress)
                    {
                        hiddenJump |= !countComputedJumpLabels(counts, inst, inst.ops(operands));
                        continue;
                    }
                    if (inst.op != MicroInstrOpcode::JumpCond)
                        continue;
                    uint32_t labelId = 0;
                    if (tryGetJumpTargetLabelId(labelId, inst, inst.ops(operands)))
                        ++counts.getOrInsert(labelId);
                }
                built = true;
            }
            return hiddenJump ? nullptr : &counts;
        }
    };

    template<typename Table>
    uint32_t lookupCount(const Table& counts, const uint32_t key)
    {
        const uint32_t* count = counts.find(key);
        return count ? *count : 0;
    }

    // Null when the function jumps through a register that names no label: none of the
    // transforms that share this walk can reason about where such a jump lands. A table
    // dispatch names its labels, which count as references like any jump's target.
    BranchScan* ensureBranchScan(BranchScanCache& cache, MicroStorage& storage, MicroOperandStorage& operands)
    {
        BranchScan& scan = cache.scan;
        cache.ensureLayout(storage, operands);
        if (!scan.layout.hasConditionalJump || !scan.layout.hasAnyLabel)
            return nullptr;
        if (!cache.built)
        {
            if (!cache.countMentions)
            {
                // The layout walk already decoded every jump target, the
                // labels of table dispatches included, so the late scan has all its facts.
                cache.built = true;
                return scan.hiddenJump ? nullptr : &scan;
            }

            cache.built            = true;
            scan.hiddenJump        = false;
            scan.diamondScanUsable = true;
            scan.labelReferences.clear();
            scan.mentions.clear();
            scan.diamondImmediateLabelReferences.clear();
            for (const MicroInstrRef ref : scan.layout.order)
            {
                const MicroInstr* inst = storage.ptr(ref);
                if (!inst)
                    continue;
                if ((inst->op == MicroInstrOpcode::JumpReg || inst->op == MicroInstrOpcode::LoadLabelAddress) &&
                    !countComputedJumpLabels(scan.labelReferences, *inst, inst->ops(operands)))
                {
                    scan.hiddenJump = true;
                    break;
                }

                const MicroInstrOperand* ops     = cache.countMentions || inst->op == MicroInstrOpcode::JumpCond ? inst->ops(operands) : nullptr;
                uint32_t                 labelId = 0;
                if (inst->op == MicroInstrOpcode::JumpCond && tryGetJumpTargetLabelId(labelId, *inst, ops))
                    ++scan.labelReferences.getOrInsert(labelId);

                if (inst->op == MicroInstrOpcode::JumpCond || inst->op == MicroInstrOpcode::JumpCondImm)
                {
                    if (!ops || inst->numOperands < 3)
                        scan.diamondScanUsable = false;
                    else if (inst->op == MicroInstrOpcode::JumpCondImm)
                        ++scan.diamondImmediateLabelReferences.getOrInsert(ops[2].valueU64);
                }

                if (cache.countMentions && ops)
                {
                    const auto modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
                    for (size_t i = 0; i < modes.size(); ++i)
                    {
                        if (modes[i] != MicroInstrRegMode::None && ops[i].reg.isVirtualInt())
                            ++scan.mentions.getOrInsert(ops[i].reg.index());
                    }
                }
            }
        }

        return scan.hiddenJump ? nullptr : &scan;
    }

    // The next free virtual integer register index. Answering it walks every instruction and
    // every register operand of the function, and a transform needs it only once it actually
    // rewrites something - which is the rare case - so it is computed on the first request
    // rather than on the way in. Nothing between a transform's entry and its first rewrite
    // changes the answer, so the deferred walk sees the same instruction stream.
    struct LazyVirtualIntRegs
    {
        const MicroPassContext& context;
        uint32_t                next  = 0;
        bool                    ready = false;

        uint32_t& index()
        {
            if (!ready)
            {
                ready = true;
                next  = MicroPassHelpers::computeNextVirtualIntRegIndex(context);
            }

            return next;
        }

        MicroReg take()
        {
            return MicroReg::virtualIntReg(index()++);
        }
    };

    bool isTargetInImmediateLabelRun(const ProgramLayout& layout, const MicroStorage& storage, const MicroOperandStorage& operands, const MicroInstrRef jumpRef, const uint32_t targetLabelId)
    {
        const uint32_t jumpOrdinal = layout.ordinalOf(jumpRef);
        if (jumpOrdinal == std::numeric_limits<uint32_t>::max())
            return false;

        for (uint32_t ordinal = jumpOrdinal + 1; ordinal < layout.order.size(); ++ordinal)
        {
            const MicroInstr* nextInst = storage.ptr(layout.order[ordinal]);
            if (!nextInst)
                return false;

            if (nextInst->op != MicroInstrOpcode::Label)
                return false;

            const MicroInstrOperand* nextOps = nextInst->ops(operands);
            uint32_t                 labelId = 0;
            if (!tryGetLabelId(labelId, *nextInst, nextOps))
                return false;

            if (labelId == targetLabelId)
                return true;
        }

        return false;
    }

    bool tryGetTrampolineTarget(uint32_t& outTargetLabelId, const ProgramLayout& layout, const MicroStorage& storage, const MicroOperandStorage& operands, const uint32_t labelId)
    {
        outTargetLabelId    = 0;
        const auto* labelIt = layout.labelOrdinalById.find(labelId);
        if (!labelIt)
            return false;

        for (uint32_t ordinal = *labelIt + 1; ordinal < layout.order.size(); ++ordinal)
        {
            const MicroInstr* inst = storage.ptr(layout.order[ordinal]);
            if (!inst)
                return false;

            if (inst->op == MicroInstrOpcode::Label)
                continue;
            if (inst->op != MicroInstrOpcode::JumpCond)
                return false;

            const MicroInstrOperand* ops = inst->ops(operands);
            if (!MicroInstrInfo::isUnconditionalJumpInstruction(*inst, ops))
                return false;

            return tryGetJumpTargetLabelId(outTargetLabelId, *inst, ops);
        }

        return false;
    }

    bool tryResolveTrampolineTarget(uint32_t& outFinalTargetLabelId, const ProgramLayout& layout, const MicroStorage& storage, const MicroOperandStorage& operands, const uint32_t startLabelId)
    {
        uint32_t currentLabelId = 0;
        if (!tryGetTrampolineTarget(currentLabelId, layout, storage, operands, startLabelId))
        {
            outFinalTargetLabelId = startLabelId;
            return false;
        }

        // A flat set the worker keeps: a chain inserts a few labels and allocates nothing.
        thread_local FlatKeySet visited;
        visited.clear();
        visited.insert(startLabelId);

        while (visited.insert(currentLabelId))
        {
            uint32_t nextLabelId = 0;
            if (!tryGetTrampolineTarget(nextLabelId, layout, storage, operands, currentLabelId))
            {
                outFinalTargetLabelId = currentLabelId;
                return currentLabelId != startLabelId;
            }

            currentLabelId = nextLabelId;
        }

        return false;
    }

    bool tryEvaluateCompareCondition(bool& outTaken, const uint64_t lhsValue, const uint64_t rhsValue, const MicroOpBits opBits, const MicroCond cond)
    {
        return MicroCompare::evaluate(lhsValue, rhsValue, opBits).tryCondition(outTaken, cond);
    }

    bool tryEvaluateKnownBranch(bool& outTaken, const KnownValueContext& context, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags, MicroInstrRef flagDefRef, MicroCond jumpCond)
    {
        outTaken = false;
        if (!flagDefRef.isValid())
            return false;

        SWC_ASSERT(context.storage != nullptr);
        SWC_ASSERT(context.operands != nullptr);

        const MicroInstr* flagDefInst = context.storage->ptr(flagDefRef);
        if (!flagDefInst)
            return false;

        const MicroInstrOperand* flagOps = flagDefInst->ops(*context.operands);
        if (!flagOps)
            return false;

        switch (flagDefInst->op)
        {
            case MicroInstrOpcode::CmpRegImm:
            {
                if (!flagOps[0].reg.isVirtualInt())
                    return false;

                KnownValue lhsValue;
                if (!tryGetKnownReachingValue(lhsValue, context, knownValues, knownFlags, flagOps[0].reg, flagDefRef))
                    return false;
                if (!isKnownAtLeast(lhsValue, flagOps[1].opBits, flagOps[0].reg))
                    return false;

                return tryEvaluateCompareCondition(outTaken, lhsValue.value, flagOps[2].valueU64, flagOps[1].opBits, jumpCond);
            }

            case MicroInstrOpcode::CmpRegReg:
            {
                if (!flagOps[0].reg.isVirtualInt() || !flagOps[1].reg.isVirtualInt())
                    return false;

                KnownValue lhsValue;
                KnownValue rhsValue;
                if (!tryGetKnownReachingValue(lhsValue, context, knownValues, knownFlags, flagOps[0].reg, flagDefRef))
                    return false;
                if (!tryGetKnownReachingValue(rhsValue, context, knownValues, knownFlags, flagOps[1].reg, flagDefRef))
                    return false;
                if (!isKnownAtLeast(lhsValue, flagOps[2].opBits, flagOps[0].reg) || !isKnownAtLeast(rhsValue, flagOps[2].opBits, flagOps[1].reg))
                    return false;

                return tryEvaluateCompareCondition(outTaken, lhsValue.value, rhsValue.value, flagOps[2].opBits, jumpCond);
            }

            case MicroInstrOpcode::ClearReg:
                return tryEvaluateCompareCondition(outTaken, 0, 0, flagOps[1].opBits, jumpCond);

            default:
                break;
        }

        return false;
    }

    // A set of register values, as disjoint closed intervals of unsigned numbers
    // at a compare's width, sorted.
    using ValueIntervals = SmallVector<std::pair<uint64_t, uint64_t>, 2>;

    // The values of `x` for which `cmp x, imm ; j<cond>` jumps. A signed order
    // is the unsigned one with the sign bit flipped.
    bool tryGetTakenValues(ValueIntervals& out, const MicroCond cond, uint64_t imm, const MicroOpBits opBits)
    {
        out.clear();
        const uint64_t mask    = getBitsMask(opBits);
        const uint64_t signBit = (mask >> 1) + 1;
        imm &= mask;

        bool isSigned = false;
        switch (cond)
        {
            case MicroCond::Less:
            case MicroCond::LessOrEqual:
            case MicroCond::Greater:
            case MicroCond::GreaterOrEqual:
                isSigned = true;
                imm ^= signBit;
                break;
            default:
                break;
        }

        uint64_t lo = 0;
        uint64_t hi = 0;
        switch (cond)
        {
            case MicroCond::Equal:
            case MicroCond::Zero:
                out.push_back({imm, imm});
                return true;
            case MicroCond::NotEqual:
            case MicroCond::NotZero:
                if (imm)
                    out.push_back({0, imm - 1});
                if (imm != mask)
                    out.push_back({imm + 1, mask});
                return true;
            case MicroCond::Below:
            case MicroCond::Less:
                if (!imm)
                    return true;
                hi = imm - 1;
                break;
            case MicroCond::BelowOrEqual:
            case MicroCond::NotAbove:
            case MicroCond::LessOrEqual:
                hi = imm;
                break;
            case MicroCond::Above:
            case MicroCond::Greater:
                if (imm == mask)
                    return true;
                lo = imm + 1;
                hi = mask;
                break;
            case MicroCond::AboveOrEqual:
            case MicroCond::GreaterOrEqual:
                lo = imm;
                hi = mask;
                break;
            default:
                return false;
        }

        if (!isSigned)
            out.push_back({lo, hi});
        else if (hi < signBit)
            out.push_back({lo + signBit, hi + signBit});
        else if (lo >= signBit)
            out.push_back({lo - signBit, hi - signBit});
        else
        {
            out.push_back({0, hi - signBit});
            out.push_back({lo + signBit, mask});
        }

        return true;
    }

    bool areValuesCovered(const ValueIntervals& inner, const ValueIntervals& outer)
    {
        for (const auto& [lo, hi] : inner)
        {
            if (std::ranges::none_of(outer, [&](const auto& interval) { return interval.first <= lo && hi <= interval.second; }))
                return false;
        }

        return true;
    }

    bool doValuesMeet(const ValueIntervals& lhs, const ValueIntervals& rhs)
    {
        for (const auto& [lhsLo, lhsHi] : lhs)
        {
            for (const auto& [rhsLo, rhsHi] : rhs)
            {
                if (lhsLo <= rhsHi && rhsLo <= lhsHi)
                    return true;
            }
        }

        return false;
    }

    // The values both sets hold.
    ValueIntervals intersectValues(const ValueIntervals& lhs, const ValueIntervals& rhs)
    {
        ValueIntervals out;
        for (const auto& [lhsLo, lhsHi] : lhs)
        {
            for (const auto& [rhsLo, rhsHi] : rhs)
            {
                const uint64_t lo = std::max(lhsLo, rhsLo);
                const uint64_t hi = std::min(lhsHi, rhsHi);
                if (lo <= hi)
                    out.push_back({lo, hi});
            }
        }

        return out;
    }

    // The set `{v + delta}` for every `v` of `values`, wrapping as the register does.
    ValueIntervals shiftValues(const ValueIntervals& values, const uint64_t delta, const uint64_t mask)
    {
        ValueIntervals out;
        for (const auto& [lo, hi] : values)
        {
            const uint64_t shiftedLo = (lo + delta) & mask;
            const uint64_t shiftedHi = (hi + delta) & mask;
            if (shiftedLo <= shiftedHi)
                out.push_back({shiftedLo, shiftedHi});
            else
            {
                out.push_back({shiftedLo, mask});
                out.push_back({0, shiftedHi});
            }
        }

        return out;
    }

    // How 'a' can stand against 'b' when `cmp a, b ; j<cond>` jumps, as K_ORDER_* bits.
    // The strict orders of the unsigned conditions and of the signed ones are different
    // facts, so a set also says which order it speaks of; equality belongs to both.
    constexpr uint8_t K_ORDER_LESS    = 1;
    constexpr uint8_t K_ORDER_EQUAL   = 2;
    constexpr uint8_t K_ORDER_GREATER = 4;

    enum class CompareOrder : uint8_t
    {
        Either,
        Unsigned,
        Signed,
    };

    struct TakenOrders
    {
        uint8_t      orders = 0;
        CompareOrder order  = CompareOrder::Either;
    };

    bool tryGetTakenOrders(TakenOrders& out, const MicroCond cond)
    {
        switch (cond)
        {
            case MicroCond::Equal:
            case MicroCond::Zero:
                out = {.orders = K_ORDER_EQUAL, .order = CompareOrder::Either};
                return true;
            case MicroCond::NotEqual:
            case MicroCond::NotZero:
                out = {.orders = K_ORDER_LESS | K_ORDER_GREATER, .order = CompareOrder::Either};
                return true;
            case MicroCond::Below:
                out = {.orders = K_ORDER_LESS, .order = CompareOrder::Unsigned};
                return true;
            case MicroCond::BelowOrEqual:
            case MicroCond::NotAbove:
                out = {.orders = K_ORDER_LESS | K_ORDER_EQUAL, .order = CompareOrder::Unsigned};
                return true;
            case MicroCond::Above:
                out = {.orders = K_ORDER_GREATER, .order = CompareOrder::Unsigned};
                return true;
            case MicroCond::AboveOrEqual:
                out = {.orders = K_ORDER_GREATER | K_ORDER_EQUAL, .order = CompareOrder::Unsigned};
                return true;
            case MicroCond::Less:
                out = {.orders = K_ORDER_LESS, .order = CompareOrder::Signed};
                return true;
            case MicroCond::LessOrEqual:
                out = {.orders = K_ORDER_LESS | K_ORDER_EQUAL, .order = CompareOrder::Signed};
                return true;
            case MicroCond::Greater:
                out = {.orders = K_ORDER_GREATER, .order = CompareOrder::Signed};
                return true;
            case MicroCond::GreaterOrEqual:
                out = {.orders = K_ORDER_GREATER | K_ORDER_EQUAL, .order = CompareOrder::Signed};
                return true;
            default:
                return false;
        }
    }

    // The same set once the two operands of the compare trade places.
    uint8_t swappedOrders(const uint8_t orders)
    {
        return static_cast<uint8_t>((orders & K_ORDER_EQUAL) | (orders & K_ORDER_LESS ? K_ORDER_GREATER : 0) | (orders & K_ORDER_GREATER ? K_ORDER_LESS : 0));
    }

    // A conditional jump a dominating one already decides, as LLVM's jump
    // threading folds a branch whose condition a single-predecessor chain
    // implies (processImpliedCondition):
    //
    //     cmp n, 0 ; je .Ret         cmp n, 0 ; je .Ret
    //     ...                  ->    ...
    //     cmp n, 0 ; jbe .Skip       (never taken: n != 0 here)
    //
    // The walk climbs the one path that reaches the compare, through straight
    // lines and labels a single jump reaches, and stops where the register is
    // written. Each jump on the way that tests the same register, holding the
    // same SSA value, says by the edge the path takes out of it which values
    // it can hold; when those all make the test jump, it jumps always, and
    // when none does, never. `a == null or b == null` tests two registers:
    // the first says nothing of the second.
    //
    // A compare of two registers is decided the same way by an earlier compare
    // of the same two values, in either operand order:
    //
    //     cmp i, n ; jae .Out        cmp i, n ; jae .Out
    //     ...                  ->    ...
    //     cmp i, n ; jb .InRange     jmp .InRange
    //
    // which is how a bound the program tested itself removes the guard on the
    // access that follows.
    //
    // A value loaded from memory is decided by an earlier compare of the same
    // cell, which the combiner folds into the compare when nothing else reads it:
    //
    //     cmp [s + 8], 4 ; jb .Ret   cmp [s + 8], 4 ; jb .Ret
    //     ...                  ->    ...
    //     n = [s + 8]                (always taken: the cell held 4 or more)
    //     cmp n, 3 ; ja .InRange
    //
    // and likewise `cmp [s + 8], i` for a later `cmp i, n`.
    // Above the load the walk follows the cell instead of the register, and
    // ends at the first store or call, either of which may rewrite it.
    bool foldImpliedBranches(MicroStorage& storage, MicroOperandStorage& operands, const MicroSsaState& ssaState, const ProgramLayout& layout, const MicroReg stackPointer, const MicroBuilder* builder)
    {
        const uint32_t count = static_cast<uint32_t>(layout.order.size());

        struct LabelUse
        {
            uint32_t  references  = 0;
            uint32_t  jumpOrdinal = 0;
            MicroCond condition   = MicroCond::Unconditional;
        };
        // By label id; only looked up.
        FlatKeyMap<LabelUse> labelUses;
        // A label a table dispatch names, or whose address is taken, is entered
        // from a path the walk does not follow, so the walk stops there.
        FlatKeyMap<uint32_t> computedReferences;
        struct ConditionalJump
        {
            uint32_t  ordinal   = 0;
            MicroCond condition = MicroCond::Unconditional;
        };
        SmallVector<ConditionalJump, 16> conditionalJumps;
        for (uint32_t ordinal = 0; ordinal < count; ++ordinal)
        {
            const MicroInstr* inst = storage.ptr(layout.order[ordinal]);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::JumpReg || inst->op == MicroInstrOpcode::LoadLabelAddress)
            {
                if (!countComputedJumpLabels(computedReferences, *inst, inst->ops(operands)))
                    return false;
                continue;
            }
            if (inst->op == MicroInstrOpcode::JumpCondImm)
                return false;
            uint32_t                 labelId = 0;
            const MicroInstrOperand* jumpOps = inst->op == MicroInstrOpcode::JumpCond ? inst->ops(operands) : nullptr;
            if (ordinal && jumpOps && jumpOps[0].cpuCond != MicroCond::Unconditional)
                conditionalJumps.push_back({.ordinal = ordinal, .condition = jumpOps[0].cpuCond});
            if (jumpOps && tryGetJumpTargetLabelId(labelId, *inst, jumpOps))
            {
                LabelUse& use = labelUses.getOrInsert(labelId);
                ++use.references;
                use.jumpOrdinal = ordinal;
                use.condition   = jumpOps[0].cpuCond;
            }
        }

        // `cmp R, imm` or `cmp R, R2` right before the jump at `jumpOrdinal`; `outOther` is
        // valid for the second form only. A subtraction sets the flags its compare would, from
        // the values its operands held before it: an overflow guard on `a - b` is the test
        // `a < b`, and the values compared are the ones reaching the subtraction.
        //
        // `outCompareOrdinal` is where the compare is. With `allowKeptBoolean`, a boolean kept
        // for later (`setcc`, then copies of it) may sit between the compare and the jump: it
        // leaves the flags alone. A fact read that way is matched by value, at the compare.
        const auto compareBefore = [&](const uint32_t jumpOrdinal, MicroReg& outReg, MicroReg& outOther, MicroOpBits& outBits, uint64_t& outImm, uint32_t& outCompareOrdinal, const bool allowKeptBoolean) {
            if (!jumpOrdinal)
                return false;
            uint32_t at = jumpOrdinal - 1;
            while (allowKeptBoolean && at)
            {
                const MicroInstr* kept = storage.ptr(layout.order[at]);
                if (!kept || (kept->op != MicroInstrOpcode::SetCondReg && kept->op != MicroInstrOpcode::LoadRegReg) || jumpOrdinal - at > 4)
                    break;
                --at;
            }

            outCompareOrdinal     = at;
            const MicroInstr* cmp = storage.ptr(layout.order[at]);
            if (!cmp)
                return false;
            const MicroInstrOperand* cmpOps = cmp->ops(operands);
            outOther                        = MicroReg::invalid();
            if (cmp->op == MicroInstrOpcode::OpBinaryRegReg)
            {
                if (cmpOps[3].microOp != MicroOp::Subtract || !cmpOps[0].reg.isVirtualInt() || !cmpOps[1].reg.isVirtualInt())
                    return false;
                outReg   = cmpOps[0].reg;
                outOther = cmpOps[1].reg;
                outBits  = cmpOps[2].opBits;
                return getNumBits(outBits) != 0;
            }

            if (cmp->op == MicroInstrOpcode::OpBinaryRegImm)
            {
                if (cmpOps[2].microOp != MicroOp::Subtract || !cmpOps[0].reg.isVirtualInt() || cmpOps[3].hasWideImmediateValue())
                    return false;
                outReg  = cmpOps[0].reg;
                outBits = cmpOps[1].opBits;
                outImm  = cmpOps[3].valueU64;
                return getNumBits(outBits) != 0;
            }

            if (cmp->op == MicroInstrOpcode::CmpRegReg)
            {
                if (!cmpOps[0].reg.isVirtualInt() || !cmpOps[1].reg.isVirtualInt())
                    return false;
                outReg   = cmpOps[0].reg;
                outOther = cmpOps[1].reg;
                outBits  = cmpOps[2].opBits;
                return getNumBits(outBits) != 0;
            }

            if (cmp->op != MicroInstrOpcode::CmpRegImm)
                return false;
            if (!cmpOps[0].reg.isVirtualInt() || cmpOps[2].hasWideImmediateValue())
                return false;
            outReg  = cmpOps[0].reg;
            outBits = cmpOps[1].opBits;
            outImm  = cmpOps[2].valueU64;
            return getNumBits(outBits) != 0;
        };

        // `cmp [base + offset], imm` or `cmp [base + offset], R` feeding the jump at
        // `jumpOrdinal`; `outOther` is valid for the second form only. A boolean kept for
        // later (`setcc`, then copies of it) may sit between the two: it leaves the flags alone.
        const auto memoryCompareBefore = [&](const uint32_t jumpOrdinal, MicroInstrRef& outRef, MicroReg& outBase, MicroReg& outOther, uint64_t& outOffset, MicroOpBits& outBits, uint64_t& outImm) {
            SmallVector<MicroReg, 4> written;
            uint32_t                 at  = jumpOrdinal;
            const MicroInstr*        cmp = nullptr;
            while (at)
            {
                --at;
                outRef = layout.order[at];
                cmp    = storage.ptr(outRef);
                if (!cmp)
                    return false;
                if (cmp->op != MicroInstrOpcode::SetCondReg && cmp->op != MicroInstrOpcode::LoadRegReg)
                    break;
                if (written.size() == written.capacity())
                    return false;
                written.push_back(cmp->ops(operands)[0].reg);
                cmp = nullptr;
            }

            if (!cmp || (cmp->op != MicroInstrOpcode::CmpMemImm && cmp->op != MicroInstrOpcode::CmpMemReg))
                return false;
            const MicroInstrOperand* cmpOps = cmp->ops(operands);
            if (!cmpOps[0].reg.isVirtualInt() && cmpOps[0].reg != stackPointer)
                return false;
            if (std::ranges::find(written, cmpOps[0].reg) != written.end())
                return false;
            outBase  = cmpOps[0].reg;
            outOther = MicroReg::invalid();
            if (cmp->op == MicroInstrOpcode::CmpMemReg)
            {
                if (!cmpOps[1].reg.isVirtualInt() || std::ranges::find(written, cmpOps[1].reg) != written.end())
                    return false;
                outOther  = cmpOps[1].reg;
                outBits   = cmpOps[2].opBits;
                outOffset = cmpOps[3].valueU64;
                return getNumBits(outBits) != 0;
            }

            if (cmpOps[3].hasWideImmediateValue())
                return false;
            outBits   = cmpOps[1].opBits;
            outOffset = cmpOps[2].valueU64;
            outImm    = cmpOps[3].valueU64;
            return getNumBits(outBits) != 0;
        };

        // The indexed compare `cmp [base + index * mul + add], imm` the jump at 'jumpOrdinal'
        // reads, with the values its base and index hold there.
        const auto amcCompareBefore = [&](const uint32_t jumpOrdinal, uint32_t& outBaseValue, uint32_t& outIndexValue, uint64_t& outMul, uint64_t& outAdd, MicroOpBits& outBits, MicroOpBits& outAddrBits, uint64_t& outImm) {
            if (!jumpOrdinal)
                return false;
            const MicroInstrRef cmpRef = layout.order[jumpOrdinal - 1];
            const MicroInstr*   cmp    = storage.ptr(cmpRef);
            if (!cmp || cmp->op != MicroInstrOpcode::CmpAmcImm)
                return false;
            const MicroInstrOperand* cmpOps = cmp->ops(operands);
            if (!cmpOps[0].reg.isVirtualInt() || !cmpOps[1].reg.isVirtualInt() || cmpOps[6].hasWideImmediateValue())
                return false;
            outBaseValue  = ssaState.reachingValueId(cmpOps[0].reg, cmpRef);
            outIndexValue = ssaState.reachingValueId(cmpOps[1].reg, cmpRef);
            outBits       = cmpOps[2].opBits;
            outAddrBits   = cmpOps[3].opBits;
            outMul        = cmpOps[4].valueU64;
            outAdd        = cmpOps[5].valueU64;
            outImm        = cmpOps[6].valueU64;
            return getNumBits(outBits) != 0 && outBaseValue != MicroSsaState::K_INVALID_VALUE && outIndexValue != MicroSsaState::K_INVALID_VALUE;
        };

        // `r = [base + offset]` then `cmp r, imm` before the jump at `jumpOrdinal`, with nothing
        // between the read and the jump that writes memory or joins another path: the compare
        // speaks of the cell as a memory compare would. `outRef` is the read.
        const auto loadedCompareBefore = [&](const uint32_t jumpOrdinal, MicroInstrRef& outRef, MicroReg& outBase, uint64_t& outOffset, MicroOpBits& outBits, uint64_t& outImm) {
            MicroReg    tested      = MicroReg::invalid();
            MicroReg    testedOther = MicroReg::invalid();
            MicroOpBits testedBits  = MicroOpBits::Zero;
            uint64_t    testedImm   = 0;
            uint32_t    compareAt   = 0;
            if (!compareBefore(jumpOrdinal, tested, testedOther, testedBits, testedImm, compareAt, true) || testedOther.isValid() || !tested.isVirtualInt())
                return false;
            const uint32_t                  valueId = ssaState.reachingValueId(tested, layout.order[compareAt]);
            const MicroSsaState::ValueInfo* info    = ssaState.valueInfo(valueId);
            const MicroInstr*               load    = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
            if (!load || load->op != MicroInstrOpcode::LoadRegMem)
                return false;
            const MicroInstrOperand* loadOps = load->ops(operands);
            if (getNumBits(loadOps[2].opBits) < getNumBits(testedBits))
                return false;
            const uint32_t loadOrdinal = layout.ordinalOf(info->instRef);
            if (loadOrdinal >= compareAt)
                return false;
            for (uint32_t at = loadOrdinal + 1; at < jumpOrdinal; ++at)
            {
                const MicroInstr* between = storage.ptr(layout.order[at]);
                if (!between || between->op == MicroInstrOpcode::Label || between->op == MicroInstrOpcode::JumpCond)
                    return false;
                const MicroInstrFlags flags = MicroInstr::info(between->op).flags;
                if (flags.has(MicroInstrFlagsE::WritesMemory) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                    return false;
            }

            outRef    = info->instRef;
            outBase   = loadOps[1].reg;
            outOffset = loadOps[3].valueU64;
            outBits   = testedBits;
            outImm    = testedImm;
            return true;
        };

        // Names the cell `[base + offset]` read at `atRef` so that two reads of it compare
        // equal. A frame slot is named by the stack pointer, which holds one value from the
        // prologue to the epilogue, whether it is addressed directly or through a register
        // that took its address; any other cell by the value its base register holds.
        const auto resolveCell = [&](const MicroReg base, const uint64_t offset, const MicroInstrRef atRef, MicroReg& outBase, uint64_t& outOffset, uint32_t& outValueId) {
            outBase          = base;
            outOffset        = offset;
            outValueId       = MicroSsaState::K_INVALID_VALUE;
            MicroInstrRef at = atRef;
            // An address is taken from another one a few times at most: a local, then a field of it.
            for (uint32_t depth = 0; depth < 4; ++depth)
            {
                if (outBase == stackPointer)
                {
                    outValueId = MicroSsaState::K_INVALID_VALUE;
                    return true;
                }

                if (!outBase.isVirtualInt())
                    return false;
                outValueId = ssaState.reachingValueId(outBase, at);
                if (outValueId == MicroSsaState::K_INVALID_VALUE)
                    return false;

                const MicroSsaState::ValueInfo* info = ssaState.valueInfo(outValueId);
                const MicroInstr*               def  = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
                if (!def || def->op != MicroInstrOpcode::LoadAddrRegMem)
                    return true;
                const MicroInstrOperand* defOps = def->ops(operands);
                if (defOps[1].reg != stackPointer && !defOps[1].reg.isVirtualInt())
                    return true;
                outBase = defOps[1].reg;
                outOffset += defOps[3].valueU64;
                at = info->instRef;
            }

            return false;
        };

        // Whether the pointer `valueId` is read from the frame slot at `slotOffset` with nothing
        // between that read and the jump at `jumpOrdinal` that writes memory, calls or joins
        // another path: it is then the pointer the slot still holds at the jump.
        const auto readsFrameSlotBefore = [&](const uint32_t valueId, const uint64_t slotOffset, const uint32_t jumpOrdinal) {
            const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
            const MicroInstr*               load = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
            if (!load || load->op != MicroInstrOpcode::LoadRegMem)
                return false;
            const MicroInstrOperand* loadOps = load->ops(operands);
            MicroReg                 slotBase;
            uint64_t                 offset = 0;
            uint32_t                 slot   = MicroSsaState::K_INVALID_VALUE;
            if (loadOps[2].opBits != MicroOpBits::B64 || !resolveCell(loadOps[1].reg, loadOps[3].valueU64, info->instRef, slotBase, offset, slot) || slotBase != stackPointer || offset != slotOffset)
                return false;
            const uint32_t loadOrdinal = layout.ordinalOf(info->instRef);
            if (loadOrdinal >= jumpOrdinal)
                return false;
            for (uint32_t at = loadOrdinal + 1; at < jumpOrdinal; ++at)
            {
                const MicroInstr* between = storage.ptr(layout.order[at]);
                if (!between || between->op == MicroInstrOpcode::Label || between->op == MicroInstrOpcode::JumpCond)
                    return false;
                const MicroInstrFlags flags = MicroInstr::info(between->op).flags;
                if (flags.has(MicroInstrFlagsE::WritesMemory) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                    return false;
            }
            return true;
        };

        // The value `reg` holds before `atRef`, seen through the copies that carry it: a test
        // and the operation it guards often read two copies of one value.
        const auto rootValue = [&](const MicroReg reg, const MicroInstrRef atRef, const MicroOpBits bits) {
            uint32_t valueId = ssaState.reachingValueId(reg, atRef);
            for (uint32_t depth = 0; depth < 8 && valueId != MicroSsaState::K_INVALID_VALUE; ++depth)
            {
                const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
                const MicroInstr*               def  = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
                if (!def || def->op != MicroInstrOpcode::LoadRegReg)
                    break;
                const MicroInstrOperand* defOps = def->ops(operands);
                if (!defOps[1].reg.isVirtualInt() || getNumBits(defOps[2].opBits) < getNumBits(bits))
                    break;
                valueId = ssaState.reachingValueId(defOps[1].reg, info->instRef);
            }

            return valueId;
        };

        // The largest value of `value << amount` at `shiftRef`, for a constant `value` and an
        // amount bounded by a constant or a mask; the full mask of 'bits' when either is unknown
        // or a bit could be shifted out.
        const auto constantShiftBound = [&](const MicroInstrRef shiftRef, const MicroReg valueReg, const MicroReg amountReg, const MicroOpBits bits) {
            const uint64_t mask      = getBitsMask(bits);
            const auto     definedBy = [&](const uint32_t valueId) -> const MicroInstr* {
                const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
                return info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
            };

            const MicroInstr* valueDef = definedBy(rootValue(valueReg, shiftRef, bits));
            if (!valueDef || valueDef->op != MicroInstrOpcode::LoadRegImm)
                return mask;
            const MicroInstrOperand* valueOps = valueDef->ops(operands);
            if (getNumBits(valueOps[1].opBits) < getNumBits(bits) || valueOps[2].hasWideImmediateValue())
                return mask;
            const uint64_t value = valueOps[2].valueU64 & mask;

            const MicroInstr* amountDef = definedBy(rootValue(amountReg, shiftRef, MicroOpBits::B8));
            if (!amountDef)
                return mask;
            const MicroInstrOperand* amountOps = amountDef->ops(operands);
            uint64_t                 amount    = mask;
            if (amountDef->op == MicroInstrOpcode::LoadRegImm && !amountOps[2].hasWideImmediateValue())
                amount = amountOps[2].valueU64 & getBitsMask(amountOps[1].opBits);
            // An 'and' of 32 or 64 bits clears every bit above its mask; a narrower one keeps
            // the bits it does not write.
            else if (amountDef->op == MicroInstrOpcode::OpBinaryRegImm && amountOps[2].microOp == MicroOp::And && !amountOps[3].hasWideImmediateValue() &&
                     getNumBits(amountOps[1].opBits) >= 32)
                amount = amountOps[3].valueU64 & getBitsMask(amountOps[1].opBits);
            if (amount >= getNumBits(bits) || value > (mask >> amount))
                return mask;
            return value << amount;
        };

        // The largest unsigned value a definition can produce in 'bits': a constant, a mask,
        // a logical right shift, a zero extension or a condition flag bounds it without a test.
        const auto upperBound = [&](uint32_t valueId, const MicroOpBits bits) {
            uint64_t bound = getBitsMask(bits);
            uint32_t shift = 0;
            for (uint32_t depth = 0; depth < 4 && valueId != MicroSsaState::K_INVALID_VALUE; ++depth)
            {
                const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
                const MicroInstr*               def  = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
                if (!def)
                    break;
                const MicroInstrOperand* defOps = def->ops(operands);
                if (def->op == MicroInstrOpcode::LoadRegImm)
                {
                    if (defOps[1].opBits == bits && !defOps[2].hasWideImmediateValue())
                        bound = std::min(bound, (defOps[2].valueU64 & getBitsMask(bits)) >> shift);
                    break;
                }
                if (def->op == MicroInstrOpcode::SetCondReg)
                {
                    if (bits == MicroOpBits::B8)
                        bound = std::min<uint64_t>(bound, uint64_t{1} >> shift);
                    break;
                }
                if (def->op == MicroInstrOpcode::LoadZeroExtRegReg || def->op == MicroInstrOpcode::LoadZeroExtRegMem)
                {
                    if (defOps[2].opBits == bits && getNumBits(defOps[3].opBits) < getNumBits(bits))
                        bound = std::min(bound, getBitsMask(defOps[3].opBits) >> shift);
                    break;
                }
                if (def->op == MicroInstrOpcode::OpBinaryRegReg)
                {
                    // `c << k` with a constant `c` and a bounded `k` is at most `c << max(k)`
                    // when that does not shift a bit out. A dword shift clears the upper half
                    // that a qword read sees.
                    const MicroOpBits shiftBits = defOps[2].opBits;
                    if (defOps[3].microOp == MicroOp::ShiftLeft && (shiftBits == bits || (shiftBits == MicroOpBits::B32 && bits == MicroOpBits::B64)))
                    {
                        const uint64_t shifted = constantShiftBound(info->instRef, defOps[0].reg, defOps[1].reg, shiftBits);
                        bound                  = std::min(bound, shifted >> shift);
                    }
                    break;
                }
                if (def->op != MicroInstrOpcode::OpBinaryRegImm || defOps[1].opBits != bits || defOps[3].hasWideImmediateValue())
                    break;
                const uint64_t imm = defOps[3].valueU64;
                if (defOps[2].microOp == MicroOp::And)
                {
                    bound = std::min(bound, (imm & getBitsMask(bits)) >> shift);
                    break;
                }
                if (defOps[2].microOp != MicroOp::ShiftRight || imm >= getNumBits(bits))
                    break;
                // `v >> k` is at most the bound of `v` shifted by k: look at `v`.
                shift += static_cast<uint32_t>(imm);
                if (shift >= getNumBits(bits))
                    return uint64_t{0};
                bound   = std::min(bound, getBitsMask(bits) >> shift);
                valueId = ssaState.reachingValueId(defOps[0].reg, info->instRef);
            }

            return bound;
        };

        const auto fallsIntoLabel = [&](const uint32_t labelOrdinal) {
            if (!labelOrdinal)
                return true;
            const MicroInstr* prev = storage.ptr(layout.order[labelOrdinal - 1]);
            if (!prev)
                return true;
            if (prev->op == MicroInstrOpcode::Ret || prev->op == MicroInstrOpcode::Trap || prev->op == MicroInstrOpcode::JumpReg ||
                prev->op == MicroInstrOpcode::JumpTableData)
                return false;
            const MicroInstrFlags    prevFlags = MicroInstr::info(prev->op).flags;
            const MicroInstrOperand* prevOps   = prevFlags.has(MicroInstrFlagsE::ConditionalJump) ? prev->ops(operands) : nullptr;
            return !MicroInstrInfo::isUnconditionalJumpInstruction(*prev, prevOps);
        };

        // The largest value of 'valueId' the tests on the path into 'startOrdinal' allow, for a
        // value that no instruction on that path redefines. The walk follows the one way in,
        // like the main walk, and reads only compares of the value against a constant.
        const auto boundBefore = [&](const uint32_t valueId, const MicroOpBits bits, const uint32_t startOrdinal) {
            ValueIntervals           known{{0, upperBound(valueId, bits)}};
            int64_t                  at = static_cast<int64_t>(startOrdinal);
            SmallVector<uint32_t, 8> seenLabels;
            for (uint32_t step = 0; at >= 0 && step < MicroOptimizationLimits::BranchSimplify::K_MAX_WALK && !known.empty(); ++step)
            {
                const uint32_t    current  = static_cast<uint32_t>(at);
                const MicroInstr* inst     = storage.ptr(layout.order[current]);
                MicroCond         factCond = MicroCond::Unconditional;
                uint32_t          factJump = 0;
                if (!inst)
                    break;
                if (inst->op == MicroInstrOpcode::Label)
                {
                    uint32_t labelId = 0;
                    if (!tryGetLabelId(labelId, *inst, inst->ops(operands)) || computedReferences.find(labelId) || std::ranges::find(seenLabels, labelId) != seenLabels.end())
                        break;
                    seenLabels.push_back(labelId);
                    const LabelUse* labelUse   = labelUses.find(labelId);
                    const uint32_t  references = labelUse ? labelUse->references : 0;
                    const bool      fallsInto  = fallsIntoLabel(current);
                    if (!references)
                    {
                        if (!fallsInto)
                            break;
                        --at;
                        continue;
                    }
                    if (references != 1 || fallsInto)
                        break;
                    factCond = labelUse->condition;
                    factJump = labelUse->jumpOrdinal;
                    at       = static_cast<int64_t>(factJump) - 1;
                }
                else if (inst->op == MicroInstrOpcode::JumpCond)
                {
                    const MicroInstrOperand* jumpOps = inst->ops(operands);
                    if (jumpOps[0].cpuCond == MicroCond::Unconditional || !MicroPassHelpers::invertCondition(factCond, jumpOps[0].cpuCond))
                        break;
                    factJump = current;
                    --at;
                }
                else
                {
                    if (inst->op == MicroInstrOpcode::Ret || inst->op == MicroInstrOpcode::Trap || inst->op == MicroInstrOpcode::JumpReg ||
                        inst->op == MicroInstrOpcode::JumpTableData)
                        break;
                    --at;
                    continue;
                }

                MicroReg       factReg     = MicroReg::invalid();
                MicroReg       factOther   = MicroReg::invalid();
                MicroOpBits    factBits    = MicroOpBits::Zero;
                uint64_t       factImm     = 0;
                uint32_t       factCompare = 0;
                ValueIntervals values;
                if (!compareBefore(factJump, factReg, factOther, factBits, factImm, factCompare, true) || factOther.isValid() || factBits != bits)
                    continue;
                if (rootValue(factReg, layout.order[factCompare], bits) != valueId || !tryGetTakenValues(values, factCond, factImm, factBits))
                    continue;
                known = intersectValues(known, values);
            }

            return known.empty() ? uint64_t{0} : known.back().second;
        };

        // A loop counter is a phi of the loop header: the value it enters with, and the value
        // the back edge carries when its test `next < limit` jumps. The header must have one way
        // in, falling through from above, and one back edge: then a limit defined above the loop
        // keeps, on every turn, the bound the tests before the loop gave it. The counter is at
        // most the larger of its entry bound and the limit's bound less one.
        const auto loopBound = [&](const uint32_t valueId, const MicroOpBits bits, uint64_t& outBound) {
            const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
            const MicroSsaState::PhiInfo*   phi  = info && info->isPhi() ? ssaState.phiInfo(info->phiIndex) : nullptr;
            if (!phi || phi->incomingValueIds.size() != 2 || phi->predecessorBlocks.size() != 2)
                return false;
            const std::span<const MicroInstrRef> header = ssaState.blockInstructions(phi->blockIndex);
            if (header.empty())
                return false;
            const MicroInstr* headerLabel = storage.ptr(header.front());
            uint32_t          labelId     = 0;
            if (!headerLabel || headerLabel->op != MicroInstrOpcode::Label || !tryGetLabelId(labelId, *headerLabel, headerLabel->ops(operands)) || computedReferences.find(labelId))
                return false;
            const uint32_t headerOrdinal = layout.ordinalOf(header.front());
            if (headerOrdinal >= count || !headerOrdinal || !fallsIntoLabel(headerOrdinal))
                return false;
            const LabelUse* labelUse = labelUses.find(labelId);
            if (!labelUse || labelUse->references != 1 || labelUse->jumpOrdinal <= headerOrdinal)
                return false;
            const uint32_t backOrdinal = labelUse->jumpOrdinal;
            // The back edge leaves from inside the loop: no path reaches it around the header.
            if (!ssaState.definitionDominates(valueId, layout.order[backOrdinal]))
                return false;

            uint32_t entryValueId = MicroSsaState::K_INVALID_VALUE;
            uint32_t backValueId  = MicroSsaState::K_INVALID_VALUE;
            for (size_t i = 0; i < 2; ++i)
            {
                const std::span<const MicroInstrRef> predecessor = ssaState.blockInstructions(phi->predecessorBlocks[i]);
                if (predecessor.empty())
                    return false;
                const uint32_t lastOrdinal = layout.ordinalOf(predecessor.back());
                if (lastOrdinal == backOrdinal)
                    backValueId = phi->incomingValueIds[i];
                else if (lastOrdinal == headerOrdinal - 1)
                    entryValueId = phi->incomingValueIds[i];
            }
            if (entryValueId == MicroSsaState::K_INVALID_VALUE || backValueId == MicroSsaState::K_INVALID_VALUE)
                return false;

            const MicroInstr* backJump = storage.ptr(layout.order[backOrdinal]);
            if (!backJump || backJump->op != MicroInstrOpcode::JumpCond)
                return false;
            const MicroCond backCond = backJump->ops(operands)[0].cpuCond;
            if (backCond != MicroCond::Below && backCond != MicroCond::BelowOrEqual)
                return false;
            MicroReg    nextReg     = MicroReg::invalid();
            MicroReg    limitReg    = MicroReg::invalid();
            MicroOpBits compareBits = MicroOpBits::Zero;
            uint64_t    limitImm    = 0;
            uint32_t    compareAt   = 0;
            if (!compareBefore(backOrdinal, nextReg, limitReg, compareBits, limitImm, compareAt, false) || compareBits != bits)
                return false;
            const MicroInstrRef compareRef = layout.order[compareAt];
            if (ssaState.reachingValueId(nextReg, compareRef) != backValueId && rootValue(nextReg, compareRef, bits) != backValueId)
                return false;

            uint64_t limit = limitImm & getBitsMask(bits);
            if (limitReg.isValid())
            {
                const uint32_t limitValueId = rootValue(limitReg, compareRef, bits);
                if (limitValueId == MicroSsaState::K_INVALID_VALUE || !ssaState.definitionDominates(limitValueId, header.front()))
                    return false;
                const MicroSsaState::ValueInfo* limitInfo = ssaState.valueInfo(limitValueId);
                if (!limitInfo || limitInfo->isPhi() || limitInfo->blockIndex == phi->blockIndex)
                    return false;
                limit = boundBefore(limitValueId, bits, headerOrdinal - 1);
            }

            const uint64_t backBound  = backCond == MicroCond::BelowOrEqual ? limit : (limit ? limit - 1 : 0);
            const uint64_t entryBound = upperBound(entryValueId, bits);
            outBound                  = std::max(entryBound, backBound);
            return outBound < getBitsMask(bits);
        };

        // A join of edges that all come from above, such as the `min` of a value and a constant,
        // is at most the largest bound an edge brings in: the constant on one, the test that
        // chose the value on the other.
        // An edge may bring another join, as `clamp` brings its `min` into its `max`.
        const auto joinBoundAt = [&](const auto& self, const uint32_t valueId, const MicroOpBits bits, const uint32_t depth, uint64_t& outBound) -> bool {
            const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
            const MicroSsaState::PhiInfo*   phi  = info && info->isPhi() ? ssaState.phiInfo(info->phiIndex) : nullptr;
            if (!phi || phi->incomingValueIds.empty() || phi->incomingValueIds.size() != phi->predecessorBlocks.size() || phi->incomingValueIds.size() > 4)
                return false;
            const std::span<const MicroInstrRef> header = ssaState.blockInstructions(phi->blockIndex);
            if (header.empty())
                return false;
            const MicroInstr* headerLabel = storage.ptr(header.front());
            uint32_t          labelId     = 0;
            if (!headerLabel || headerLabel->op != MicroInstrOpcode::Label || !tryGetLabelId(labelId, *headerLabel, headerLabel->ops(operands)) || computedReferences.find(labelId))
                return false;
            const uint32_t headerOrdinal = layout.ordinalOf(header.front());
            if (headerOrdinal >= count || !headerOrdinal)
                return false;

            const uint64_t mask   = getBitsMask(bits);
            uint64_t       joined = 0;
            for (size_t i = 0; i < phi->incomingValueIds.size(); ++i)
            {
                const std::span<const MicroInstrRef> predecessor = ssaState.blockInstructions(phi->predecessorBlocks[i]);
                if (predecessor.empty())
                    return false;
                const uint32_t lastOrdinal = layout.ordinalOf(predecessor.back());
                if (lastOrdinal >= headerOrdinal || !lastOrdinal)
                    return false;

                // The value the edge carries, through the copies that named it.
                uint32_t incoming = phi->incomingValueIds[i];
                for (uint32_t depth = 0; depth < 8 && incoming != MicroSsaState::K_INVALID_VALUE; ++depth)
                {
                    const MicroSsaState::ValueInfo* incomingInfo = ssaState.valueInfo(incoming);
                    const MicroInstr*               copy         = incomingInfo && !incomingInfo->isPhi() && incomingInfo->instRef.isValid() ? storage.ptr(incomingInfo->instRef) : nullptr;
                    if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
                        break;
                    const MicroInstrOperand* copyOps = copy->ops(operands);
                    if (!copyOps[1].reg.isVirtualInt() || getNumBits(copyOps[2].opBits) < getNumBits(bits))
                        break;
                    incoming = ssaState.reachingValueId(copyOps[1].reg, incomingInfo->instRef);
                }
                if (incoming == MicroSsaState::K_INVALID_VALUE)
                    return false;

                const MicroInstr*        last      = storage.ptr(predecessor.back());
                const MicroInstrOperand* lastOps   = last && last->op == MicroInstrOpcode::JumpCond ? last->ops(operands) : nullptr;
                uint32_t                 target    = 0;
                const bool               jumpsHere = lastOps && tryGetJumpTargetLabelId(target, *last, lastOps) && target == labelId;
                uint64_t                 edge      = mask;
                if (jumpsHere)
                {
                    // An edge that is both the jump and the fall into the join says nothing.
                    if (lastOrdinal + 1 == headerOrdinal)
                        return false;
                    edge                       = boundBefore(incoming, bits, lastOrdinal - 1);
                    MicroReg       testedReg   = MicroReg::invalid();
                    MicroReg       testedOther = MicroReg::invalid();
                    MicroOpBits    testedBits  = MicroOpBits::Zero;
                    uint64_t       testedImm   = 0;
                    uint32_t       testedAt    = 0;
                    ValueIntervals taken;
                    if (lastOps[0].cpuCond != MicroCond::Unconditional && compareBefore(lastOrdinal, testedReg, testedOther, testedBits, testedImm, testedAt, false) && !testedOther.isValid() &&
                        testedBits == bits && rootValue(testedReg, layout.order[testedAt], bits) == incoming && tryGetTakenValues(taken, lastOps[0].cpuCond, testedImm, bits) && !taken.empty())
                        edge = std::min(edge, taken.back().second);
                }
                else if (lastOrdinal + 1 == headerOrdinal && fallsIntoLabel(headerOrdinal))
                    edge = boundBefore(incoming, bits, lastOrdinal);
                else
                    return false;
                uint64_t inner = 0;
                if (depth && edge > 0 && self(self, incoming, bits, depth - 1, inner))
                    edge = std::min(edge, inner);
                joined = std::max(joined, edge);
            }

            outBound = joined;
            return joined < mask;
        };

        const auto joinBound = [&](const uint32_t valueId, const MicroOpBits bits, uint64_t& outBound) {
            return joinBoundAt(joinBoundAt, valueId, bits, 2, outBound);
        };

        // `c << k` is never zero when the lowest set bit of the constant `c` moved by the
        // largest `k` stays inside the register: `(1 << width) - 1` does not borrow once the
        // shift count is tested below the width. The count is bounded by what defines it or by
        // the tests on the way to the shift.
        const auto isNonZeroShift = [&](const uint32_t valueId, const MicroOpBits bits) {
            const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
            const MicroInstr*               def  = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
            if (!def || def->op != MicroInstrOpcode::OpBinaryRegReg)
                return false;
            const MicroInstrOperand* defOps    = def->ops(operands);
            const MicroOpBits        shiftBits = defOps[2].opBits;
            if (defOps[3].microOp != MicroOp::ShiftLeft || !defOps[0].reg.isVirtualInt() || !defOps[1].reg.isVirtualInt())
                return false;
            // A nonzero dword is a nonzero qword: the dword write clears the upper half.
            if (shiftBits != bits && !(shiftBits == MicroOpBits::B32 && bits == MicroOpBits::B64))
                return false;

            const uint32_t                  constantId   = rootValue(defOps[0].reg, info->instRef, shiftBits);
            const MicroSsaState::ValueInfo* constantInfo = ssaState.valueInfo(constantId);
            const MicroInstr*               constantDef  = constantInfo && !constantInfo->isPhi() && constantInfo->instRef.isValid() ? storage.ptr(constantInfo->instRef) : nullptr;
            if (!constantDef || constantDef->op != MicroInstrOpcode::LoadRegImm)
                return false;
            const MicroInstrOperand* constantOps = constantDef->ops(operands);
            if (getNumBits(constantOps[1].opBits) < getNumBits(shiftBits) || constantOps[2].hasWideImmediateValue())
                return false;
            const uint64_t constant = constantOps[2].valueU64 & getBitsMask(shiftBits);
            if (!constant)
                return false;

            const uint32_t shiftOrdinal = layout.ordinalOf(info->instRef);
            if (shiftOrdinal >= count || !shiftOrdinal)
                return false;
            uint64_t amount = getBitsMask(MicroOpBits::B64);
            for (const MicroOpBits amountBits : {MicroOpBits::B64, MicroOpBits::B32})
            {
                const uint32_t amountId = rootValue(defOps[1].reg, info->instRef, amountBits);
                if (amountId == MicroSsaState::K_INVALID_VALUE)
                    continue;
                amount = std::min(amount, boundBefore(amountId, amountBits, shiftOrdinal - 1));
            }
            return std::countr_zero(constant) + amount < getNumBits(shiftBits);
        };

        // An entry read from a constant table is at most the largest entry the index can reach.
        // Only the entries at the read's own stride are read, so a table of records bounds one
        // field, and the bound is given up when the index can leave the table.
        const auto tableBound = [&](const uint32_t valueId, const MicroOpBits bits, uint64_t& outBound) {
            if (!builder)
                return false;
            const MicroSsaState::ValueInfo* info = ssaState.valueInfo(valueId);
            const MicroInstr*               def  = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
            if (!def)
                return false;
            // The read is either indexed itself, or reads an address an indexed `lea` computed.
            const MicroInstrOperand* defOps     = def->ops(operands);
            MicroReg                 baseReg    = MicroReg::invalid();
            MicroReg                 indexReg   = MicroReg::invalid();
            MicroInstrRef            addressRef = info->instRef;
            uint64_t                 scale      = 0;
            uint64_t                 offset     = 0;
            MicroOpBits              entryBits  = MicroOpBits::Zero;
            uint32_t                 written    = 0;
            if (def->op == MicroInstrOpcode::LoadZeroExtAmcRegMem || def->op == MicroInstrOpcode::LoadAmcRegMem)
            {
                const bool zeroExtend = def->op == MicroInstrOpcode::LoadZeroExtAmcRegMem;
                baseReg               = defOps[1].reg;
                indexReg              = defOps[2].reg;
                scale                 = defOps[5].valueU64;
                offset                = defOps[6].valueU64;
                entryBits             = zeroExtend ? defOps[4].opBits : defOps[3].opBits;
                written               = getNumBits(zeroExtend ? defOps[3].opBits : entryBits);
            }
            else if (def->op == MicroInstrOpcode::LoadZeroExtRegMem || def->op == MicroInstrOpcode::LoadRegMem)
            {
                const bool zeroExtend = def->op == MicroInstrOpcode::LoadZeroExtRegMem;
                entryBits             = zeroExtend ? defOps[3].opBits : defOps[2].opBits;
                written               = getNumBits(defOps[2].opBits);
                offset                = zeroExtend ? defOps[4].valueU64 : defOps[3].valueU64;
                if (!defOps[1].reg.isVirtualInt())
                    return false;
                const uint32_t                  addressId   = rootValue(defOps[1].reg, info->instRef, MicroOpBits::B64);
                const MicroSsaState::ValueInfo* addressInfo = ssaState.valueInfo(addressId);
                const MicroInstr*               address     = addressInfo && !addressInfo->isPhi() && addressInfo->instRef.isValid() ? storage.ptr(addressInfo->instRef) : nullptr;
                if (!address || address->op != MicroInstrOpcode::LoadAddrAmcRegMem)
                    return false;
                const MicroInstrOperand* addressOps = address->ops(operands);
                baseReg                             = addressOps[1].reg;
                indexReg                            = addressOps[2].reg;
                scale                               = addressOps[5].valueU64;
                offset += addressOps[6].valueU64;
                addressRef = addressInfo->instRef;
            }
            else
                return false;
            const uint32_t entryBytes = getNumBits(entryBits) / 8;
            if (!entryBytes || entryBytes > 4 || !baseReg.isVirtualInt() || !indexReg.isVirtualInt() || offset > 0xFFFFFFFF)
                return false;
            // The compared bits are bits the read defines, or the upper half a dword write clears;
            // fewer bits of an entry are at most the entry.
            if (getNumBits(bits) > written && written < 32)
                return false;

            const uint32_t                  baseId   = rootValue(baseReg, addressRef, MicroOpBits::B64);
            const MicroSsaState::ValueInfo* baseInfo = ssaState.valueInfo(baseId);
            if (!baseInfo || baseInfo->isPhi() || !baseInfo->instRef.isValid())
                return false;
            const MicroInstr* baseDef = storage.ptr(baseInfo->instRef);
            if (!baseDef || baseDef->op != MicroInstrOpcode::LoadRegPtrReloc)
                return false;
            const MicroRelocation* table = nullptr;
            for (const MicroRelocation& relocation : builder->codeRelocations())
            {
                if (relocation.instructionRef == baseInfo->instRef)
                {
                    table = &relocation;
                    break;
                }
            }
            if (!table || table->kind != MicroRelocation::Kind::ConstantAddress || !table->hasConstantSource() || table->constantShard >= ConstantStorageLayout::SHARD_COUNT)
                return false;

            const uint32_t indexId = rootValue(indexReg, addressRef, MicroOpBits::B64);
            if (indexId == MicroSsaState::K_INVALID_VALUE)
                return false;
            const uint32_t loadOrdinal = layout.ordinalOf(info->instRef);
            if (loadOrdinal >= count || !loadOrdinal)
                return false;
            const uint64_t lastIndex = boundBefore(indexId, MicroOpBits::B64, loadOrdinal - 1);
            if (lastIndex >= MicroOptimizationLimits::BranchSimplify::K_MAX_TABLE_BOUND_ENTRIES)
                return false;

            const DataSegment&    segment = builder->ctx().cstMgr().shardDataSegment(table->constantShard);
            DataSegmentAllocation allocation;
            if (!segment.findAllocation(allocation, table->constantOffset))
                return false;
            const uint64_t first = static_cast<uint64_t>(table->constantOffset) + offset;
            const uint64_t end   = static_cast<uint64_t>(allocation.offset) + allocation.size;
            uint64_t       bound = 0;
            for (uint64_t index = 0; index <= lastIndex; ++index)
            {
                const uint64_t at = first + index * scale;
                if (at < allocation.offset || at + entryBytes > end)
                    return false;
                uint64_t entry = 0;
                for (uint32_t byte = 0; byte < entryBytes; ++byte)
                {
                    const uint8_t* data = segment.ptr<uint8_t>(static_cast<uint32_t>(at + byte));
                    if (!data)
                        return false;
                    entry |= static_cast<uint64_t>(*data) << (8 * byte);
                }
                bound = std::max(bound, entry);
            }

            outBound = std::min(bound, getBitsMask(bits));
            return outBound < getBitsMask(bits);
        };

        struct Decision
        {
            MicroInstrRef jumpRef;
            MicroInstrRef compareRef;
            bool          taken = false;
        };
        thread_local std::vector<Decision> decisions;
        decisions.clear();
        thread_local FlatKeySet visitedLabels;

        using MicroOptimizationLimits::BranchSimplify::K_MAX_WALK;
        for (const ConditionalJump& candidate : conditionalJumps)
        {
            const uint32_t ordinal        = candidate.ordinal;
            MicroReg       reg            = MicroReg::invalid();
            MicroReg       other          = MicroReg::invalid();
            MicroOpBits    bits           = MicroOpBits::Zero;
            uint64_t       imm            = 0;
            uint32_t       compareOrdinal = 0;
            if (!compareBefore(ordinal, reg, other, bits, imm, compareOrdinal, false))
                continue;
            ValueIntervals tested;
            TakenOrders    testedOrders;
            if (other.isValid() ? !tryGetTakenOrders(testedOrders, candidate.condition) : !tryGetTakenValues(tested, candidate.condition, imm, bits))
                continue;
            const uint32_t valueId = rootValue(reg, layout.order[ordinal - 1], bits);
            if (valueId == MicroSsaState::K_INVALID_VALUE)
                continue;
            const uint32_t otherValueId = other.isValid() ? rootValue(other, layout.order[ordinal - 1], bits) : MicroSsaState::K_INVALID_VALUE;
            if (other.isValid() && otherValueId == MicroSsaState::K_INVALID_VALUE)
                continue;

            // A register compared with itself is equal to itself: a slice to the end checks
            // its end against the count it was just given.
            if (other.isValid() && otherValueId == valueId)
            {
                decisions.push_back({.jumpRef = layout.order[ordinal], .compareRef = layout.order[ordinal - 1], .taken = (testedOrders.orders & K_ORDER_EQUAL) != 0});
                continue;
            }

            // A conditional move that picks a constant once a value is above it yields at most
            // that value: `size - Swag.min(size, 16)` never borrows.
            if (other.isValid() && testedOrders.order != CompareOrder::Signed)
            {
                const auto isAtMost = [&](const uint32_t minId, const uint32_t baseId) {
                    const MicroSsaState::ValueInfo* info = ssaState.valueInfo(minId);
                    const MicroInstr*               move = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
                    if (!move || move->op != MicroInstrOpcode::LoadCondRegReg)
                        return false;
                    const MicroInstrOperand* moveOps = move->ops(operands);
                    if (moveOps[3].opBits != bits || !moveOps[0].reg.isVirtualInt() || !moveOps[1].reg.isVirtualInt())
                        return false;
                    if (rootValue(moveOps[0].reg, info->instRef, bits) != baseId)
                        return false;

                    const uint32_t                  constantId   = rootValue(moveOps[1].reg, info->instRef, bits);
                    const MicroSsaState::ValueInfo* constantInfo = constantId == MicroSsaState::K_INVALID_VALUE ? nullptr : ssaState.valueInfo(constantId);
                    const MicroInstr*               constantDef  = constantInfo && !constantInfo->isPhi() && constantInfo->instRef.isValid() ? storage.ptr(constantInfo->instRef) : nullptr;
                    if (!constantDef || constantDef->op != MicroInstrOpcode::LoadRegImm)
                        return false;
                    const MicroInstrOperand* constantOps = constantDef->ops(operands);
                    if (constantOps[1].opBits != bits || constantOps[2].hasWideImmediateValue())
                        return false;
                    const uint64_t constant = constantOps[2].valueU64 & getBitsMask(bits);

                    // The flags the move reads come from the compare above it, past moves of
                    // constants and copies that leave them alone.
                    uint32_t at = layout.ordinalOf(info->instRef);
                    if (at >= count || !at)
                        return false;
                    const MicroInstr* compare = nullptr;
                    for (uint32_t steps = 0; steps < 4 && at; ++steps)
                    {
                        --at;
                        compare = storage.ptr(layout.order[at]);
                        if (!compare || (compare->op != MicroInstrOpcode::LoadRegImm && compare->op != MicroInstrOpcode::LoadRegReg))
                            break;
                        compare = nullptr;
                    }

                    if (!compare || compare->op != MicroInstrOpcode::CmpRegImm)
                        return false;
                    const MicroInstrOperand* compareOps = compare->ops(operands);
                    if (!compareOps[0].reg.isVirtualInt() || compareOps[1].opBits != bits || compareOps[2].hasWideImmediateValue() || (compareOps[2].valueU64 & getBitsMask(bits)) != constant)
                        return false;
                    if (rootValue(compareOps[0].reg, layout.order[at], bits) != baseId)
                        return false;

                    // Moving the constant happens only for values at or above it.
                    ValueIntervals moved;
                    if (!tryGetTakenValues(moved, moveOps[2].cpuCond, constant, bits) || moved.empty())
                        return false;
                    switch (moveOps[2].cpuCond)
                    {
                        case MicroCond::Above:
                        case MicroCond::AboveOrEqual:
                            return moved.front().first >= constant;
                        default:
                            return false;
                    }
                };

                uint8_t knownOrders = 0;
                if (isAtMost(otherValueId, valueId))
                    knownOrders = K_ORDER_GREATER | K_ORDER_EQUAL;
                else if (isAtMost(valueId, otherValueId))
                    knownOrders = K_ORDER_LESS | K_ORDER_EQUAL;
                if (knownOrders && !(knownOrders & ~testedOrders.orders))
                {
                    decisions.push_back({.jumpRef = layout.order[ordinal], .compareRef = layout.order[ordinal - 1], .taken = true});
                    continue;
                }
                if (knownOrders && !(knownOrders & testedOrders.orders))
                {
                    decisions.push_back({.jumpRef = layout.order[ordinal], .compareRef = layout.order[ordinal - 1], .taken = false});
                    continue;
                }
            }

            // A constant against a bounded value is ordered without a test: `U64.Max - v`
            // never borrows, and `v >> 60` stays below 16.
            if (other.isValid() && testedOrders.order != CompareOrder::Signed)
            {
                const auto constantOf = [&](const uint32_t id, uint64_t& out) {
                    const MicroSsaState::ValueInfo* info = ssaState.valueInfo(id);
                    const MicroInstr*               def  = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
                    if (!def || def->op != MicroInstrOpcode::LoadRegImm)
                        return false;
                    const MicroInstrOperand* defOps = def->ops(operands);
                    if (defOps[1].opBits != bits || defOps[2].hasWideImmediateValue())
                        return false;
                    out = defOps[2].valueU64 & getBitsMask(bits);
                    return true;
                };

                uint8_t  knownOrders = 0;
                uint64_t constant    = 0;
                if (constantOf(valueId, constant))
                {
                    const uint64_t bound = upperBound(otherValueId, bits);
                    if (bound < constant)
                        knownOrders = K_ORDER_GREATER;
                    else if (bound == constant)
                        knownOrders = K_ORDER_GREATER | K_ORDER_EQUAL;
                }
                else if (constantOf(otherValueId, constant))
                {
                    const uint64_t bound = upperBound(valueId, bits);
                    if (bound < constant)
                        knownOrders = K_ORDER_LESS;
                    else if (bound == constant)
                        knownOrders = K_ORDER_LESS | K_ORDER_EQUAL;
                }

                if (knownOrders && !(knownOrders & ~testedOrders.orders))
                {
                    decisions.push_back({.jumpRef = layout.order[ordinal], .compareRef = layout.order[ordinal - 1], .taken = true});
                    continue;
                }
                if (knownOrders && !(knownOrders & testedOrders.orders))
                {
                    decisions.push_back({.jumpRef = layout.order[ordinal], .compareRef = layout.order[ordinal - 1], .taken = false});
                    continue;
                }
            }

            // A test against a constant can also be read on the values the tested one was
            // computed from: through a constant offset, `table[v - 0x80]` after
            // `v >= 0x80 and v <= 0x9F`, and through a widening, an index extended from a narrow
            // value. Each reading keeps its own facts; the first is the value itself.
            struct ValueView
            {
                uint32_t       valueId = MicroSsaState::K_INVALID_VALUE;
                MicroOpBits    bits    = MicroOpBits::Zero;
                ValueIntervals tested;
                ValueIntervals known;
                bool           knownAny = false;
            };
            SmallVector<ValueView, 4> views;
            if (!other.isValid())
            {
                views.push_back({.valueId = valueId, .bits = bits, .tested = tested});
                for (uint32_t depth = 0; depth < 3; ++depth)
                {
                    const ValueView                 last = views.back();
                    const MicroSsaState::ValueInfo* info = ssaState.valueInfo(last.valueId);
                    const MicroInstr*               def  = info && !info->isPhi() && info->instRef.isValid() ? storage.ptr(info->instRef) : nullptr;
                    // A dword load defines all 64 bits with a zero upper half: a qword test
                    // of it is a dword test, which dword facts decide.
                    if (def && last.bits == MicroOpBits::B64 && (def->op == MicroInstrOpcode::LoadRegReg || def->op == MicroInstrOpcode::LoadRegMem))
                    {
                        const MicroInstrOperand* loadOps = def->ops(operands);
                        if (!loadOps[0].reg.isVirtualInt())
                            break;
                        // A qword copy of a register a dword operation defined is that dword
                        // too: the operation cleared the upper half.
                        if (loadOps[2].opBits == MicroOpBits::B64 && def->op == MicroInstrOpcode::LoadRegReg && loadOps[1].reg.isVirtualInt())
                        {
                            const uint32_t                  copiedId   = rootValue(loadOps[1].reg, info->instRef, MicroOpBits::B32);
                            const MicroSsaState::ValueInfo* copiedInfo = copiedId == MicroSsaState::K_INVALID_VALUE ? nullptr : ssaState.valueInfo(copiedId);
                            const MicroInstr*               copiedDef  = copiedInfo && !copiedInfo->isPhi() && copiedInfo->instRef.isValid() ? storage.ptr(copiedInfo->instRef) : nullptr;
                            if (!copiedDef || !definesZeroedUpperHalf(*copiedDef, copiedDef->ops(operands)))
                                break;
                            views.push_back({.valueId = copiedId, .bits = MicroOpBits::B32, .tested = intersectValues(last.tested, ValueIntervals{{0, getBitsMask(MicroOpBits::B32)}})});
                            continue;
                        }
                        if (loadOps[2].opBits != MicroOpBits::B32)
                            break;
                        const bool     fromCopy      = def->op == MicroInstrOpcode::LoadRegReg && loadOps[1].reg.isVirtualInt();
                        const uint32_t sourceValueId = fromCopy ? rootValue(loadOps[1].reg, info->instRef, MicroOpBits::B32) : last.valueId;
                        if (sourceValueId == MicroSsaState::K_INVALID_VALUE)
                            break;
                        views.push_back({.valueId = sourceValueId, .bits = MicroOpBits::B32, .tested = intersectValues(last.tested, ValueIntervals{{0, getBitsMask(MicroOpBits::B32)}})});
                        continue;
                    }
                    if (def && def->op == MicroInstrOpcode::LoadZeroExtRegReg)
                    {
                        const MicroInstrOperand* extOps = def->ops(operands);
                        if (extOps[2].opBits != last.bits || !extOps[1].reg.isVirtualInt() || getNumBits(extOps[3].opBits) >= getNumBits(last.bits))
                            break;
                        const MicroOpBits narrowBits    = extOps[3].opBits;
                        const uint32_t    sourceValueId = rootValue(extOps[1].reg, info->instRef, narrowBits);
                        if (sourceValueId == MicroSsaState::K_INVALID_VALUE)
                            break;
                        views.push_back({.valueId = sourceValueId, .bits = narrowBits, .tested = intersectValues(last.tested, ValueIntervals{{0, getBitsMask(narrowBits)}})});
                        continue;
                    }

                    // A qword test of what a dword operation defined is a dword test of it.
                    if (def && last.bits == MicroOpBits::B64 && definesZeroedUpperHalf(*def, def->ops(operands)))
                    {
                        views.push_back({.valueId = last.valueId, .bits = MicroOpBits::B32, .tested = intersectValues(last.tested, ValueIntervals{{0, getBitsMask(MicroOpBits::B32)}})});
                        continue;
                    }

                    if (def && def->op == MicroInstrOpcode::LoadAddrRegMem)
                    {
                        // `lea t, [s + k]` is the sum the combiner makes of `t = s + k`.
                        const MicroInstrOperand* leaOps = def->ops(operands);
                        if (leaOps[2].opBits != last.bits || !leaOps[0].reg.isVirtualInt() || !leaOps[1].reg.isVirtualInt())
                            break;
                        const uint32_t leaSourceId = rootValue(leaOps[1].reg, info->instRef, last.bits);
                        if (leaSourceId == MicroSsaState::K_INVALID_VALUE)
                            break;
                        const uint64_t leaMask = getBitsMask(last.bits);
                        views.push_back({.valueId = leaSourceId, .bits = last.bits, .tested = shiftValues(last.tested, (0 - leaOps[3].valueU64) & leaMask, leaMask)});
                        continue;
                    }

                    if (!def || def->op != MicroInstrOpcode::OpBinaryRegImm)
                        break;
                    const MicroInstrOperand* defOps = def->ops(operands);
                    const MicroOp            op     = defOps[2].microOp;
                    if ((op != MicroOp::Add && op != MicroOp::Subtract) || defOps[1].opBits != last.bits || defOps[3].hasWideImmediateValue() || !defOps[0].reg.isVirtualInt())
                        break;
                    const uint32_t sourceValueId = rootValue(defOps[0].reg, info->instRef, last.bits);
                    if (sourceValueId == MicroSsaState::K_INVALID_VALUE)
                        break;
                    // `t = s + k` is in `tested` exactly when `s` is in `tested - k`.
                    const uint64_t mask  = getBitsMask(last.bits);
                    const uint64_t delta = op == MicroOp::Add ? (0 - defOps[3].valueU64) & mask : defOps[3].valueU64 & mask;
                    views.push_back({.valueId = sourceValueId, .bits = last.bits, .tested = shiftValues(last.tested, delta, mask)});
                }
            }

            // Most backward walks remain in straight-line code. Clear the
            // retained cycle detector only when a label is encountered.
            bool    visitedLabelsReady = false;
            int64_t at                 = static_cast<int64_t>(ordinal) - 2;
            bool    decided            = false;
            bool    taken              = false;
            // What every fact met so far says of a value tested against a constant: facts
            // from several links (`v >= lo and v <= hi`) decide together what none decides alone.
            const auto learn = [&](ValueView& view, const ValueIntervals& known) {
                view.known    = view.knownAny ? intersectValues(view.known, known) : known;
                view.knownAny = true;
                if (areValuesCovered(view.known, view.tested))
                {
                    decided = true;
                    taken   = true;
                }
                else if (!doValuesMeet(view.known, view.tested))
                {
                    decided = true;
                    taken   = false;
                }
            };
            // Set once the walk has climbed above the load that defines a tested value:
            // from there that value is the cell it was read from.
            MicroReg cellBase        = MicroReg::invalid();
            uint32_t cellBaseValueId = MicroSsaState::K_INVALID_VALUE;
            // Set once the walk has climbed above a read of the cell's base pointer from a frame
            // slot: from there the cell is the field of whatever pointer that slot holds.
            bool     cellViaSlot    = false;
            uint64_t cellSlotOffset = 0;
            // Set once the walk has climbed above an indexed load that defines the tested value:
            // from there the value is the cell at `base + index * cellMul + cellOffset`.
            bool        cellIndexed      = false;
            uint32_t    cellIndexValueId = MicroSsaState::K_INVALID_VALUE;
            uint64_t    cellMul          = 0;
            MicroOpBits cellAddrBits     = MicroOpBits::Zero;
            // In a compare of two registers, whether the cell stands for the first.
            bool     cellIsFirst = true;
            uint64_t cellOffset  = 0;
            // The instructions that define the two tested values.
            const MicroSsaState::ValueInfo* firstInfo  = ssaState.valueInfo(valueId);
            const MicroSsaState::ValueInfo* secondInfo = other.isValid() ? ssaState.valueInfo(otherValueId) : nullptr;
            const MicroInstrRef             firstDef   = firstInfo && !firstInfo->isPhi() ? firstInfo->instRef : MicroInstrRef::invalid();
            const MicroInstrRef             secondDef  = secondInfo && !secondInfo->isPhi() ? secondInfo->instRef : MicroInstrRef::invalid();
            for (ValueView& view : views)
            {
                const uint64_t bound = upperBound(view.valueId, view.bits);
                if (!decided && bound < getBitsMask(view.bits))
                    learn(view, ValueIntervals{{0, bound}});
                uint64_t loopLimit = 0;
                if (!decided && loopBound(view.valueId, view.bits, loopLimit))
                    learn(view, ValueIntervals{{0, loopLimit}});
                uint64_t joinLimit = 0;
                if (!decided && joinBound(view.valueId, view.bits, joinLimit))
                    learn(view, ValueIntervals{{0, joinLimit}});
                uint64_t tableLimit = 0;
                if (!decided && tableBound(view.valueId, view.bits, tableLimit))
                    learn(view, ValueIntervals{{0, tableLimit}});
                if (!decided && isNonZeroShift(view.valueId, view.bits))
                    learn(view, ValueIntervals{{1, getBitsMask(view.bits)}});
            }
            for (uint32_t step = 0; at >= 0 && step < K_MAX_WALK && !decided; ++step)
            {
                const uint32_t    current  = static_cast<uint32_t>(at);
                const MicroInstr* inst     = storage.ptr(layout.order[current]);
                MicroCond         factCond = MicroCond::Unconditional;
                uint32_t          factJump = 0;

                if (inst->op == MicroInstrOpcode::Label)
                {
                    const MicroInstrOperand* instOps = inst->ops(operands);
                    uint32_t                 labelId = 0;
                    if (!tryGetLabelId(labelId, *inst, instOps))
                        break;
                    if (!visitedLabelsReady)
                    {
                        visitedLabels.clear();
                        visitedLabelsReady = true;
                    }
                    if (!visitedLabels.insert(labelId) || computedReferences.find(labelId))
                        break;
                    const LabelUse* labelUse   = labelUses.find(labelId);
                    const uint32_t  references = labelUse ? labelUse->references : 0;
                    const bool      fallsInto  = fallsIntoLabel(current);
                    if (!references)
                    {
                        if (!fallsInto)
                            break;
                        --at;
                        continue;
                    }
                    if (references != 1 || fallsInto)
                        break;

                    const uint32_t from = labelUse->jumpOrdinal;
                    factCond            = labelUse->condition;
                    factJump            = from;
                    at                  = static_cast<int64_t>(from) - 1;
                }
                else if (inst->op == MicroInstrOpcode::JumpCond)
                {
                    // The path falls through: the jump was not taken.
                    const MicroInstrOperand* jumpOps = inst->ops(operands);
                    if (jumpOps[0].cpuCond == MicroCond::Unconditional || !MicroPassHelpers::invertCondition(factCond, jumpOps[0].cpuCond))
                        break;
                    factJump = current;
                    --at;
                }
                else
                {
                    if (inst->op == MicroInstrOpcode::Ret || inst->op == MicroInstrOpcode::Trap || inst->op == MicroInstrOpcode::JumpReg ||
                        inst->op == MicroInstrOpcode::JumpTableData)
                        break;
                    // Facts are matched by value, so a write of a register on the way only
                    // matters where it defines a tested value: above it, that value is gone,
                    // unless it was read from memory and the cell can stand for it.
                    const MicroInstrRef currentRef = layout.order[current];
                    if (cellBase.isValid())
                    {
                        const MicroInstrFlags flags = MicroInstr::info(inst->op).flags;
                        if (flags.has(MicroInstrFlagsE::WritesMemory) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                            break;
                        const MicroInstrUseDef* useDef = ssaState.instrUseDef(currentRef);
                        if (!useDef)
                            break;
                        if (cellIndexed && std::ranges::find(useDef->defs, cellBase) != useDef->defs.end())
                            break;
                        if (!cellViaSlot && std::ranges::find(useDef->defs, cellBase) != useDef->defs.end())
                        {
                            // The base pointer is read from a frame slot nothing below writes:
                            // another read of that slot gives the same pointer.
                            const MicroSsaState::ValueInfo* baseInfo = ssaState.valueInfo(cellBaseValueId);
                            if (inst->op != MicroInstrOpcode::LoadRegMem || !baseInfo || baseInfo->isPhi() || baseInfo->instRef != currentRef)
                                break;
                            const MicroInstrOperand* slotOps = inst->ops(operands);
                            MicroReg                 slotBase;
                            uint64_t                 slotOffset = 0;
                            uint32_t                 slotValue  = MicroSsaState::K_INVALID_VALUE;
                            if (slotOps[2].opBits != MicroOpBits::B64 || !resolveCell(slotOps[1].reg, slotOps[3].valueU64, currentRef, slotBase, slotOffset, slotValue) || slotBase != stackPointer)
                                break;
                            cellViaSlot    = true;
                            cellSlotOffset = slotOffset;
                        }
                        if (currentRef == (cellIsFirst ? secondDef : firstDef))
                            break;
                        --at;
                        continue;
                    }

                    const bool definesFirst  = currentRef == firstDef;
                    const bool definesSecond = other.isValid() && currentRef == secondDef;
                    // Above any other definition, facts can still speak of the values it was
                    // computed from, which the views follow.
                    if ((definesFirst || definesSecond) && definesFirst != definesSecond && inst->op == MicroInstrOpcode::LoadRegMem)
                    {
                        const MicroInstrOperand* loadOps = inst->ops(operands);
                        if (getNumBits(loadOps[2].opBits) < getNumBits(bits))
                            break;
                        if (!resolveCell(loadOps[1].reg, loadOps[3].valueU64, currentRef, cellBase, cellOffset, cellBaseValueId))
                        {
                            cellBase = MicroReg::invalid();
                            break;
                        }

                        cellIsFirst = definesFirst;
                        --at;
                        continue;
                    }
                    if ((definesFirst || definesSecond) && definesFirst != definesSecond && !other.isValid() && inst->op == MicroInstrOpcode::LoadAmcRegMem)
                    {
                        const MicroInstrOperand* loadOps = inst->ops(operands);
                        if (getNumBits(loadOps[3].opBits) < getNumBits(bits) || !loadOps[1].reg.isVirtualInt() || !loadOps[2].reg.isVirtualInt())
                            break;
                        cellBase         = loadOps[1].reg;
                        cellBaseValueId  = ssaState.reachingValueId(loadOps[1].reg, currentRef);
                        cellIndexValueId = ssaState.reachingValueId(loadOps[2].reg, currentRef);
                        cellMul          = loadOps[5].valueU64;
                        cellAddrBits     = loadOps[4].opBits;
                        cellOffset       = loadOps[6].valueU64;
                        if (cellBaseValueId == MicroSsaState::K_INVALID_VALUE || cellIndexValueId == MicroSsaState::K_INVALID_VALUE)
                            break;
                        cellIndexed = true;
                        cellIsFirst = definesFirst;
                        --at;
                        continue;
                    }

                    --at;
                    continue;
                }

                if (factCond == MicroCond::Unconditional)
                    continue;

                MicroReg    factReg   = MicroReg::invalid();
                MicroReg    factOther = MicroReg::invalid();
                MicroOpBits factBits  = MicroOpBits::Zero;
                uint64_t    factImm   = 0;
                if (cellIndexed)
                {
                    uint32_t    factBaseValue  = MicroSsaState::K_INVALID_VALUE;
                    uint32_t    factIndexValue = MicroSsaState::K_INVALID_VALUE;
                    uint64_t    factMul        = 0;
                    uint64_t    factAdd        = 0;
                    MicroOpBits factAddrBits   = MicroOpBits::Zero;
                    if (!amcCompareBefore(factJump, factBaseValue, factIndexValue, factMul, factAdd, factBits, factAddrBits, factImm))
                        continue;
                    if (factBits != bits || factBaseValue != cellBaseValueId || factIndexValue != cellIndexValueId || factMul != cellMul || factAdd != cellOffset || factAddrBits != cellAddrBits)
                        continue;
                    ValueIntervals known;
                    if (!tryGetTakenValues(known, factCond, factImm, factBits) || known.empty())
                        continue;
                    learn(views.front(), known);
                    continue;
                }
                if (cellBase.isValid())
                {
                    MicroInstrRef factRef    = MicroInstrRef::invalid();
                    uint64_t      factOffset = 0;
                    if (!memoryCompareBefore(factJump, factRef, factReg, factOther, factOffset, factBits, factImm) &&
                        !loadedCompareBefore(factJump, factRef, factReg, factOffset, factBits, factImm))
                        continue;
                    if (factBits != bits || factOther.isValid() != other.isValid())
                        continue;
                    MicroReg factBase       = MicroReg::invalid();
                    uint64_t factCellOffset = 0;
                    uint32_t factValueId    = MicroSsaState::K_INVALID_VALUE;
                    if (!resolveCell(factReg, factOffset, factRef, factBase, factCellOffset, factValueId))
                        continue;
                    if (factCellOffset != cellOffset)
                        continue;
                    if (cellViaSlot)
                    {
                        if (!readsFrameSlotBefore(factValueId, cellSlotOffset, factJump))
                            continue;
                    }
                    else if (factBase != cellBase || factValueId != cellBaseValueId)
                        continue;

                    if (other.isValid())
                    {
                        // The fact reads `cell ? named`; the test reads `reg ? other`.
                        if (rootValue(factOther, factRef, bits) != (cellIsFirst ? otherValueId : valueId))
                            continue;
                        TakenOrders known;
                        if (!tryGetTakenOrders(known, factCond))
                            continue;
                        if (known.order != CompareOrder::Either && testedOrders.order != CompareOrder::Either && known.order != testedOrders.order)
                            continue;
                        const uint8_t knownOrders = cellIsFirst ? known.orders : swappedOrders(known.orders);
                        if (!(knownOrders & ~testedOrders.orders))
                        {
                            decided = true;
                            taken   = true;
                        }
                        else if (!(knownOrders & testedOrders.orders))
                        {
                            decided = true;
                            taken   = false;
                        }
                        continue;
                    }

                    ValueIntervals known;
                    if (!tryGetTakenValues(known, factCond, factImm, factBits) || known.empty())
                        continue;

                    learn(views.front(), known);
                    continue;
                }

                uint32_t factCompare = 0;
                if (!compareBefore(factJump, factReg, factOther, factBits, factImm, factCompare, true) || factOther.isValid() != other.isValid())
                    continue;
                if (other.isValid() && factBits != bits)
                    continue;

                if (other.isValid())
                {
                    // The earlier compare may name the same two values the other way around.
                    const uint32_t factFirst  = rootValue(factReg, layout.order[factCompare], bits);
                    const uint32_t factSecond = rootValue(factOther, layout.order[factCompare], bits);
                    const bool     swapped    = factFirst == otherValueId && factSecond == valueId;
                    if (!swapped && (factFirst != valueId || factSecond != otherValueId))
                        continue;
                    TakenOrders known;
                    if (!tryGetTakenOrders(known, factCond))
                        continue;
                    if (known.order != CompareOrder::Either && testedOrders.order != CompareOrder::Either && known.order != testedOrders.order)
                        continue;
                    const uint8_t knownOrders = swapped ? swappedOrders(known.orders) : known.orders;
                    if (!(knownOrders & ~testedOrders.orders))
                    {
                        decided = true;
                        taken   = true;
                    }
                    else if (!(knownOrders & testedOrders.orders))
                    {
                        decided = true;
                        taken   = false;
                    }
                    continue;
                }

                for (ValueView& view : views)
                {
                    if (decided || factBits != view.bits || rootValue(factReg, layout.order[factCompare], view.bits) != view.valueId)
                        continue;
                    ValueIntervals known;
                    if (!tryGetTakenValues(known, factCond, factImm, factBits) || known.empty())
                        continue;

                    learn(view, known);
                }
            }

            if (decided)
                decisions.push_back({.jumpRef = layout.order[ordinal], .compareRef = layout.order[ordinal - 1], .taken = taken});
        }

        bool changed = false;
        for (const Decision& decision : decisions)
        {
            MicroInstr*        jump    = storage.ptr(decision.jumpRef);
            MicroInstrOperand* jumpOps = jump ? jump->ops(operands) : nullptr;
            if (!jumpOps)
                continue;

            // The compare fed this jump alone: it goes with it, rather than
            // leave a dead flag definition before whatever follows.
            const bool compareDies = MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, decision.jumpRef);

            uint32_t targetLabelId = 0;
            if (!decision.taken || (tryGetJumpTargetLabelId(targetLabelId, *jump, jumpOps) &&
                                    isTargetInImmediateLabelRun(layout, storage, operands, decision.jumpRef, targetLabelId)))
                changed |= storage.erase(decision.jumpRef);
            else
            {
                jumpOps[0].cpuCond = MicroCond::Unconditional;
                changed            = true;
            }
            // A subtraction that stood for the compare still produces its difference.
            const MicroInstr* compare = storage.ptr(decision.compareRef);
            if (compareDies && compare && (compare->op == MicroInstrOpcode::CmpRegImm || compare->op == MicroInstrOpcode::CmpRegReg))
                storage.erase(decision.compareRef);
        }

        return changed;
    }

    bool foldKnownBranches(MicroStorage& storage, MicroOperandStorage& operands, const MicroSsaState& ssaState, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags, const ProgramLayout& layout, MicroBuilder* builder)
    {
        const KnownValueContext context{&ssaState, &storage, &operands};

        bool          changed        = false;
        MicroInstrRef currentFlagDef = MicroInstrRef::invalid();

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt;)
        {
            const MicroInstrRef instRef = it.current;
            MicroInstr&         inst    = *it;
            ++it;

            if (inst.op == MicroInstrOpcode::Label)
            {
                currentFlagDef = MicroInstrRef::invalid();
                continue;
            }

            const bool         mayDefineFlags = MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::DefinesCpuFlags);
            const bool         needsFlagOps   = mayDefineFlags && MicroPassHelpers::instructionCpuFlagsDependOnOperands(inst);
            MicroInstrOperand* ops            = inst.op == MicroInstrOpcode::JumpCond || needsFlagOps ? inst.ops(operands) : nullptr;
            if (inst.op == MicroInstrOpcode::JumpCond && ops && ops[0].cpuCond != MicroCond::Unconditional)
            {
                bool branchTaken = false;
                if (tryEvaluateKnownBranch(branchTaken, context, knownValues, knownFlags, currentFlagDef, ops[0].cpuCond))
                {
                    uint32_t   targetLabelId = 0;
                    const bool hasTarget     = tryGetJumpTargetLabelId(targetLabelId, inst, ops);

                    if (!branchTaken)
                    {
                        changed |= storage.erase(instRef);
                    }
                    else
                    {
                        if (hasTarget && isTargetInImmediateLabelRun(layout, storage, operands, instRef, targetLabelId))
                        {
                            changed |= storage.erase(instRef);
                        }
                        else
                        {
                            ops[0].cpuCond = MicroCond::Unconditional;
                            changed        = true;
                        }
                    }

                    currentFlagDef = MicroInstrRef::invalid();
                    continue;
                }
            }

            // An XMM clear shares its opcode with integer XOR, but preserves the
            // comparison flags a fused boolean branch still observes.
            if (mayDefineFlags && MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops))
                currentFlagDef = instRef;

            if (MicroInstrInfo::isTerminatorInstruction(inst))
                currentFlagDef = MicroInstrRef::invalid();
        }

        if (changed || !builder || !layout.hasImmediateCompare)
            return changed;

        // A join can merge different constants even though each incoming edge decides
        // its test. Keep the assignments and bypass only the compare and branch:
        //     value = 1; jump JOIN; ...; JOIN: compare value, 0; je ELSE
        // The SSA value at the incoming jump, rather than at JOIN, proves this edge.
        SmallVector<std::pair<MicroInstrRef, uint32_t>, 4> edges;
        SmallVector<std::pair<MicroInstrRef, uint32_t>, 4> fallThroughLabels;
        for (const MicroInstrRef edgeRef : layout.order)
        {
            const MicroInstr* edge = storage.ptr(edgeRef);
            if (!edge || edge->op != MicroInstrOpcode::JumpCond)
                continue;
            const auto* edgeOps = edge->ops(operands);
            if (!edgeOps || edgeOps[0].cpuCond != MicroCond::Unconditional)
                continue;
            uint32_t joinId = 0;
            if (!tryGetJumpTargetLabelId(joinId, *edge, edgeOps))
                continue;
            const auto* join = layout.labelOrdinalById.find(joinId);
            if (!join)
                continue;
            size_t ordinal = *join + 1;
            while (ordinal < layout.order.size() && storage.ptr(layout.order[ordinal])->op == MicroInstrOpcode::Label)
                ++ordinal;
            if (ordinal + 2 >= layout.order.size())
                continue;
            const MicroInstr* compare = storage.ptr(layout.order[ordinal]);
            const MicroInstr* branch  = storage.ptr(layout.order[ordinal + 1]);
            if (!compare || compare->op != MicroInstrOpcode::CmpRegImm || !branch || branch->op != MicroInstrOpcode::JumpCond)
                continue;
            const auto* compared = compare->ops(operands);
            const auto* branched = branch->ops(operands);
            if (!compared || !branched || !compared[0].reg.isVirtualInt() || compared[2].hasWideImmediateValue())
                continue;
            KnownValue value;
            bool       taken = false;
            if (!tryGetKnownReachingValue(value, context, knownValues, knownFlags, compared[0].reg, edgeRef) ||
                !isKnownAtLeast(value, compared[1].opBits, compared[0].reg) ||
                !tryEvaluateCompareCondition(taken, value.value, compared[2].valueU64, compared[1].opBits, branched[0].cpuCond) ||
                !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*builder, layout.order[ordinal + 1]))
                continue;

            uint32_t targetId = 0;
            if (taken)
            {
                if (!tryGetJumpTargetLabelId(targetId, *branch, branched) || targetId == joinId)
                    continue;
            }
            else
            {
                const MicroInstrRef nextRef = layout.order[ordinal + 2];
                const MicroInstr*   next    = storage.ptr(nextRef);
                if (next->op != MicroInstrOpcode::Label || !tryGetLabelId(targetId, *next, next->ops(operands)))
                {
                    for (const auto& [ref, id] : fallThroughLabels)
                    {
                        if (ref == nextRef)
                            targetId = id;
                    }
                    if (!targetId)
                    {
                        targetId = builder->createLabel().get();
                        fallThroughLabels.push_back({nextRef, targetId});
                    }
                }
            }
            edges.push_back({edgeRef, targetId});
        }

        // Analyze the unchanged CFG first; every bypass leaves the original value and
        // effects intact, and the existing DCE pass can remove newly unused assignments.
        for (const auto& [ref, id] : fallThroughLabels)
        {
            MicroInstrOperand labelOps[1];
            labelOps[0].valueU64 = id;
            storage.insertDerivedBefore(operands, ref, MicroInstrOpcode::Label, labelOps);
        }
        for (const auto& [ref, id] : edges)
            storage.ptr(ref)->ops(operands)[2].valueU64 = id;
        return !edges.empty();
    }

    // A boolean materialized from a decided comparison is that constant:
    // `cmp 1, 0 ; setne` is how a `true` assigned to a bool reaches the
    // backend. Once the boolean is a field inserted into a register-held
    // record, the constant is what lets the insertion fold to an immediate.
    // This runs late, on the converged code: while the loop still iterates,
    // the fuse below wants the setcc chain to thread a branch through a flag
    // left for it, and a constant would hide that chain.
    bool foldDecidedBooleans(MicroStorage& storage, MicroOperandStorage& operands, const MicroSsaState& ssaState, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags)
    {
        const KnownValueContext context{&ssaState, &storage, &operands};

        bool          changed        = false;
        MicroInstrRef currentFlagDef = MicroInstrRef::invalid();
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt;)
        {
            const MicroInstrRef instRef = it.current;
            MicroInstr&         inst    = *it;
            ++it;

            const MicroInstrFlags flags = MicroInstr::info(inst.op).flags;
            if (inst.op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction))
            {
                currentFlagDef = MicroInstrRef::invalid();
                continue;
            }

            // Every flag writer moves the tracked definition, a compare above
            // all: one whose flags do not depend on its operands is still the
            // instruction a following setcc reads.
            if (inst.op != MicroInstrOpcode::SetCondReg && !flags.has(MicroInstrFlagsE::DefinesCpuFlags))
                continue;

            const MicroInstrOperand* ops = inst.ops(operands);
            if (inst.op == MicroInstrOpcode::SetCondReg)
            {
                bool isSet = false;
                if (ops && ops[0].reg.isVirtualInt() &&
                    tryEvaluateKnownBranch(isSet, context, knownValues, knownFlags, currentFlagDef, ops[1].cpuCond))
                {
                    MicroInstrOperand loadOps[3];
                    loadOps[0].reg    = ops[0].reg;
                    loadOps[1].opBits = MicroOpBits::B8;
                    loadOps[2].setImmediateValue(ApInt(isSet ? 1 : 0, 8));
                    storage.insertDerivedBefore(operands, instRef, MicroInstrOpcode::LoadRegImm, loadOps);
                    changed |= storage.erase(instRef);
                }
                continue;
            }

            if (flags.has(MicroInstrFlagsE::DefinesCpuFlags) && MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops))
                currentFlagDef = instRef;
        }

        return changed;
    }

    // Fuse a materialized-boolean branch back onto the comparison flags that
    // produced it:
    //
    //     cmp   a, b              cmp   a, b
    //     setcc CC, Rb            (Rb left for DCE)
    //     [zext Rb, Rb]      ->   (left for DCE)
    //     cmp   Rb, 0            (erased)
    //     je/jne .L              j(~CC)/j(CC) .L      ; tests a?b flags directly
    //
    // `setcc` and the optional widening never touch CPU flags, so once the
    // `cmp Rb, 0` is removed the branch observes exactly the flags `setcc`
    // consumed. Testing the boolean for zero is the logical complement of `CC`
    // (`je`), testing for non-zero is `CC` itself (`jne`). The boolean
    // definition is not erased here: dead-code elimination drops it on the next
    // sweep once `Rb` has no remaining users, which keeps this rewrite free of
    // liveness reasoning while still folding the common case.
    //
    // Chain members do not need to be adjacent: a boolean produced for a
    // short-circuit condition typically also feeds a copy or a spill store for
    // its consumer at the join, and those sit inside the chain. Instructions in
    // between are skipped as long as they leave the CPU flags, the boolean
    // register and the control flow alone; anything else ends the search and
    // blocks the fold.

    // Previous instruction that either touches the CPU flags, redefines
    // `trackedReg`, or (when `stopOnFlagUse`) reads the flags. Control-flow
    // boundaries (labels, terminators, jumps, calls) report failure.
    MicroInstrRef previousFlagChainInstruction(MicroStorage& storage, const MicroOperandStorage& operands, MicroInstrRef fromRef, MicroReg trackedReg, bool stopOnFlagUse)
    {
        MicroStorage::Iterator walker{&storage, fromRef};
        --walker;
        for (; walker.current.isValid(); --walker)
        {
            const MicroInstrRef scanRef  = walker.current;
            const MicroInstr&   scanInst = *walker;

            const MicroInstrFlags flags = MicroInstr::info(scanInst.op).flags;
            if (scanInst.op == MicroInstrOpcode::Label ||
                flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return MicroInstrRef::invalid();

            const MicroInstrDef& info                = MicroInstr::info(scanInst.op);
            bool                 mayDefineTrackedReg = trackedReg.isValid() && (info.special != MicroInstrRegSpecial::None || flags.has(MicroInstrFlagsE::EncoderRegUseDef));
            if (trackedReg.isValid() && !mayDefineTrackedReg)
            {
                for (const MicroInstrRegMode mode : info.regModes)
                {
                    if (mode == MicroInstrRegMode::Def || mode == MicroInstrRegMode::UseDef)
                    {
                        mayDefineTrackedReg = true;
                        break;
                    }
                }
            }

            // What the operation does, not what its opcode may do: a bitwise
            // complement, a move and an address computation share an opcode
            // with arithmetic that writes the flags, and leave them alone.
            // Likewise, read-only register modes cannot end the tracked-value
            // search, so they need no operand decode on that path.
            const MicroInstrOperand* scanOps      = nullptr;
            const bool               needsFlagOps = flags.has(MicroInstrFlagsE::DefinesCpuFlags) && MicroPassHelpers::instructionCpuFlagsDependOnOperands(scanInst);
            if (mayDefineTrackedReg || needsFlagOps)
                scanOps = scanInst.ops(operands);
            if (stopOnFlagUse && flags.has(MicroInstrFlagsE::UsesCpuFlags))
                return scanRef;
            if (flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
                MicroPassHelpers::instructionActuallyDefinesCpuFlags(scanInst, scanOps))
                return scanRef;

            if (mayDefineTrackedReg)
            {
                if (!scanOps)
                    continue;
                const auto modes = MicroInstr::info(scanInst.op).resolvedRegModes(scanOps);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if ((modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef) && scanOps[i].reg == trackedReg)
                        return scanRef;
                }
            }
        }

        return MicroInstrRef::invalid();
    }

    bool fuseMaterializedBoolBranches(MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder* builder)
    {
        bool changed = false;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt;)
        {
            const MicroInstrRef jumpRef  = it.current;
            MicroInstr&         jumpInst = *it;
            ++it;

            // A conditional move reads the flags exactly as a conditional jump
            // does, and a select whose condition was named by the source
            // arrives the same way: the comparison, a setcc, then a test of
            // that byte in front of every use of it. The arithmetic decoder
            // selects three values on one comparison and paid three tests for
            // it; the condition the setcc carries is the one the moves want.
            const bool isConditionalMove = jumpInst.op == MicroInstrOpcode::LoadCondRegReg;
            if (jumpInst.op != MicroInstrOpcode::JumpCond && !isConditionalMove)
                continue;

            MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps)
                continue;

            // LoadCondRegReg: [dst, src, cond, opBits]; JumpCond: [cond, ...].
            const uint8_t   condIdx  = isConditionalMove ? 2 : 0;
            const MicroCond jumpCond = jumpOps[condIdx].cpuCond;
            bool            branchOnBoolZero;
            if (jumpCond == MicroCond::Equal || jumpCond == MicroCond::Zero)
                branchOnBoolZero = true;
            else if (jumpCond == MicroCond::NotEqual || jumpCond == MicroCond::NotZero)
                branchOnBoolZero = false;
            else
                continue;

            // The next flag-relevant instruction upstream must be the boolean
            // test. A `not` applied to the boolean on the way, as an inlined
            // `not isFinite(x) or ...` gives, reads the same test with a setcc
            // of its own: zero or not zero, which the erased compare answers
            // the same way the setcc's condition does, so it is rewritten with
            // the jump. Any other flag reader in between ends the fold.
            MicroInstrRef                                  cmpRef = previousFlagChainInstruction(storage, operands, jumpRef, MicroReg::invalid(), true);
            SmallVector<std::pair<MicroInstrRef, bool>, 2> zeroReaders;
            while (cmpRef.isValid() && zeroReaders.size() < 2)
            {
                const MicroInstr* readerInst = storage.ptr(cmpRef);
                if (!readerInst || readerInst->op != MicroInstrOpcode::SetCondReg)
                    break;
                const MicroInstrOperand* readerOps = readerInst->ops(operands);
                if (!readerOps)
                    break;
                const MicroCond readerCond = readerOps[1].cpuCond;
                if (readerCond == MicroCond::Equal || readerCond == MicroCond::Zero)
                    zeroReaders.push_back({cmpRef, true});
                else if (readerCond == MicroCond::NotEqual || readerCond == MicroCond::NotZero)
                    zeroReaders.push_back({cmpRef, false});
                else
                    break;
                cmpRef = previousFlagChainInstruction(storage, operands, cmpRef, MicroReg::invalid(), true);
            }
            if (!cmpRef.isValid())
                continue;
            const MicroInstr* cmpInst = storage.ptr(cmpRef);
            if (!cmpInst || cmpInst->op != MicroInstrOpcode::CmpRegImm)
                continue;
            const MicroInstrOperand* cmpOps = cmpInst->ops(operands);
            if (!cmpOps || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0)
                continue;

            const MicroReg boolReg = cmpOps[0].reg;
            if (!boolReg.isVirtual())
                continue;
            if (!builder)
                continue;

            // Readers between the setcc and the compare still see the original
            // comparison's flags, so only flag writers end the walk here.
            MicroInstrRef     defRef  = previousFlagChainInstruction(storage, operands, cmpRef, boolReg, false);
            const MicroInstr* defInst = defRef.isValid() ? storage.ptr(defRef) : nullptr;
            if (!defInst)
                continue;

            // The boolean reaches its test through whatever the lowering put
            // between: a widening of the byte the setcc wrote, and a copy of
            // it per reader when several read it - which is exactly the shape
            // a condition named once and used by three selects takes.
            MicroReg                 trackedBool     = boolReg;
            MicroInstrRef            processedDefRef = MicroInstrRef::invalid();
            const MicroInstrOperand* processedDefOps = nullptr;
            for (uint32_t hop = 0; defInst && hop < MicroOptimizationLimits::BranchSimplify::K_MAX_BOOL_DEF_HOPS; ++hop)
            {
                const MicroInstrOperand* stepOps = defInst->ops(operands);
                processedDefRef                  = defRef;
                processedDefOps                  = stepOps;
                if (!stepOps)
                    break;

                if ((defInst->op == MicroInstrOpcode::LoadZeroExtRegReg || defInst->op == MicroInstrOpcode::LoadSignedExtRegReg) &&
                    stepOps[0].reg == trackedBool && stepOps[1].reg == trackedBool)
                {
                    defRef  = previousFlagChainInstruction(storage, operands, defRef, trackedBool, false);
                    defInst = defRef.isValid() ? storage.ptr(defRef) : nullptr;
                    continue;
                }

                if (defInst->op == MicroInstrOpcode::LoadRegReg && stepOps[0].reg == trackedBool && stepOps[1].reg.isVirtual())
                {
                    trackedBool = stepOps[1].reg;
                    defRef      = previousFlagChainInstruction(storage, operands, defRef, trackedBool, false);
                    defInst     = defRef.isValid() ? storage.ptr(defRef) : nullptr;
                    continue;
                }

                break;
            }

            if (!defInst)
                continue;

            if (defInst->op != MicroInstrOpcode::SetCondReg)
                continue;
            const MicroInstrOperand* setOps = processedDefRef == defRef ? processedDefOps : defInst->ops(operands);
            if (!setOps || setOps[0].reg != trackedBool)
                continue;

            const MicroCond setCond = setOps[1].cpuCond;
            MicroCond       newCond = setCond;
            if (branchOnBoolZero && !MicroPassHelpers::invertCondition(newCond, setCond))
                continue;
            MicroCond invertedSetCond = setCond;
            if (!zeroReaders.empty() && !MicroPassHelpers::invertCondition(invertedSetCond, setCond))
                continue;

            // Jumps and conditional moves preserve the flags they read. The
            // boolean compare can only go when no later reader observes it.
            // Repeated selects with their own boolean compares still qualify:
            // each next compare overwrites the flags before the next reader.
            // Resolve the local setcc chain first so unrelated zero compares
            // do not build or query CFG flag liveness.
            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*builder, jumpRef))
                continue;

            jumpOps[condIdx].cpuCond = newCond;
            for (const auto& [readerRef, onZero] : zeroReaders)
                storage.ptr(readerRef)->ops(operands)[1].cpuCond = onZero ? invertedSetCond : setCond;
            changed |= storage.erase(cmpRef);
        }

        return changed;
    }

    // A float `==` keeps its answer in two flags: ZF says equal and PF says
    // unordered, and the front end materializes both before testing the
    // result. Branching on that boolean pays seven instructions where two
    // conditional jumps on the compare's own flags do the work:
    //
    //     cmp   a, b                       cmp   a, b
    //     setcc B, e                       jp    .L
    //     zext  B                          jne   .L
    //     setcc C, np
    //     zext  C               ->
    //     and   B, C
    //     cmp   B, 0
    //     je    .L
    //
    // The `!=` form (`setne`, `setp`, `or`) taken on a non-zero boolean is the
    // same pair of jumps. The opposite senses, taken when the operands are
    // equal, step over the equality jump on parity: `jp .skip; je .L; .skip:`.
    // The chain goes only when nothing else names its two registers and no
    // later reader observes the flags the test wrote.
    bool splitFloatEqualityBranches(MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder* builder)
    {
        if (!builder)
            return false;

        std::optional<RetainedCountTable> mentions;
        const auto                        countMentions = [&] {
            mentions.emplace();
            for (const MicroInstr& inst : storage.view())
            {
                const MicroInstrOperand* instOps = inst.ops(operands);
                if (!instOps)
                    continue;
                const auto modes = MicroInstr::info(inst.op).resolvedRegModes(instOps);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] != MicroInstrRegMode::None && instOps[i].reg.isVirtual())
                        ++mentions->getOrInsert(instOps[i].reg.index());
                }
            }
        };
        const auto mentionsOf = [&](const MicroReg reg) {
            const uint32_t* count = mentions->find(reg.index());
            return count ? *count : 0u;
        };

        bool changed = false;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt;)
        {
            const MicroInstrRef jumpRef  = it.current;
            MicroInstr&         jumpInst = *it;
            ++it;
            if (jumpInst.op != MicroInstrOpcode::JumpCond)
                continue;
            MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps)
                continue;
            const MicroCond jumpCond = jumpOps[0].cpuCond;
            const bool      onZero   = jumpCond == MicroCond::Equal || jumpCond == MicroCond::Zero;
            if (!onZero && jumpCond != MicroCond::NotEqual && jumpCond != MicroCond::NotZero)
                continue;

            // The seven instructions in front of the jump, nearest first.
            MicroInstrRef          refs[7];
            const MicroInstr*      insts[7];
            bool                   complete = true;
            MicroStorage::Iterator walker{&storage, jumpRef};
            for (uint32_t i = 0; i < 7; ++i)
            {
                --walker;
                if (!walker.current.isValid())
                {
                    complete = false;
                    break;
                }
                refs[i]  = walker.current;
                insts[i] = &*walker;
            }
            if (!complete)
                continue;

            const MicroInstr& test    = *insts[0];
            const MicroInstr& combine = *insts[1];
            if (test.op != MicroInstrOpcode::CmpRegImm || combine.op != MicroInstrOpcode::OpBinaryRegReg ||
                insts[2]->op != MicroInstrOpcode::LoadZeroExtRegReg || insts[3]->op != MicroInstrOpcode::SetCondReg ||
                insts[4]->op != MicroInstrOpcode::LoadZeroExtRegReg || insts[5]->op != MicroInstrOpcode::SetCondReg ||
                insts[6]->op != MicroInstrOpcode::CmpRegReg)
                continue;

            const MicroInstrOperand* testOps    = test.ops(operands);
            const MicroInstrOperand* combineOps = combine.ops(operands);
            const MicroInstrOperand* lateExt    = insts[2]->ops(operands);
            const MicroInstrOperand* lateSet    = insts[3]->ops(operands);
            const MicroInstrOperand* earlyExt   = insts[4]->ops(operands);
            const MicroInstrOperand* earlySet   = insts[5]->ops(operands);
            if (!testOps || !combineOps || !lateExt || !lateSet || !earlyExt || !earlySet)
                continue;
            if (testOps[2].hasWideImmediateValue() || testOps[2].valueU64 != 0)
                continue;

            const MicroReg earlyReg = earlySet[0].reg;
            const MicroReg lateReg  = lateSet[0].reg;
            if (!earlyReg.isVirtual() || !lateReg.isVirtual() || earlyReg == lateReg)
                continue;
            if (earlyExt[0].reg != earlyReg || earlyExt[1].reg != earlyReg || lateExt[0].reg != lateReg || lateExt[1].reg != lateReg)
                continue;
            const MicroReg boolReg  = combineOps[0].reg;
            const MicroReg otherReg = boolReg == earlyReg ? lateReg : earlyReg;
            if ((boolReg != earlyReg && boolReg != lateReg) || combineOps[1].reg != otherReg || testOps[0].reg != boolReg)
                continue;

            // `and` of equal and ordered, or `or` of not-equal and unordered.
            const MicroCond earlyCond = earlySet[1].cpuCond;
            const MicroCond lateCond  = lateSet[1].cpuCond;
            const auto      isPair    = [&](const MicroCond primary, const MicroCond parity) {
                return (earlyCond == primary && lateCond == parity) || (earlyCond == parity && lateCond == primary);
            };
            bool takenWhenEqual;
            if (combineOps[3].microOp == MicroOp::And && isPair(MicroCond::Equal, MicroCond::NotParity))
                takenWhenEqual = !onZero;
            else if (combineOps[3].microOp == MicroOp::Or && isPair(MicroCond::NotEqual, MicroCond::Parity))
                takenWhenEqual = onZero;
            else
                continue;
            if (takenWhenEqual && !it.current.isValid())
                continue;

            if (!mentions)
                countMentions();
            // setcc, zext (twice), and, cmp for the result; setcc, zext (twice), and for the other.
            if (mentionsOf(boolReg) != 5 || mentionsOf(otherReg) != 4)
                continue;
            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*builder, jumpRef))
                continue;

            MicroInstrOperand parityOps[3];
            std::copy_n(jumpOps, 3, parityOps);
            parityOps[0].cpuCond = MicroCond::Parity;
            jumpOps[0].cpuCond   = takenWhenEqual ? MicroCond::Equal : MicroCond::NotEqual;
            if (takenWhenEqual)
            {
                MicroInstrOperand labelOps[1];
                labelOps[0].valueU64 = builder->createLabel().get();
                parityOps[2]         = labelOps[0];
                storage.insertDerivedBefore(operands, it.current, MicroInstrOpcode::Label, labelOps);
            }
            storage.insertDerivedBefore(operands, jumpRef, MicroInstrOpcode::JumpCond, parityOps);
            for (uint32_t i = 0; i < 6; ++i)
                storage.erase(refs[i]);
            changed = true;
        }

        return changed;
    }

    // An inlined boolean return can reach a sole branch through a copy and a
    // join. Thread the producer's condition to the consumer's two successors
    // when the temporary and the merged byte have no other readers.
    bool threadInlinedBooleanBranches(MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder* builder, ProgramLayoutCache& layoutCache, const RetainedCountTable* mentionCounts)
    {
        if (!builder)
            return false;

        const ProgramLayout& layout = layoutCache.get(storage, operands);
        if (!layout.hasConditionalJump || !layout.hasSetCondition || !layout.hasImmediateCompare)
            return false;
        const auto soleUsesAre = [&](MicroReg firstReg, MicroInstrRef firstReader, MicroReg secondReg, MicroInstrRef secondReader) {
            uint32_t firstUses  = 0;
            uint32_t secondUses = 0;
            for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
            {
                const MicroInstrOperand* instOps = it->ops(operands);
                if (!instOps)
                    continue;
                const auto modes = MicroInstr::info(it->op).resolvedRegModes(instOps);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] != MicroInstrRegMode::Use && modes[i] != MicroInstrRegMode::UseDef)
                        continue;
                    const MicroReg use = instOps[i].reg;
                    if (use == firstReg && (++firstUses > 1 || it.current != firstReader))
                        return false;
                    if (use == secondReg && (++secondUses > 1 || it.current != secondReader))
                        return false;
                }
            }
            return firstUses == 1 && secondUses == 1;
        };
        const auto soleUsesMatchCachedMentions = [&](const MicroReg firstReg, const MicroInstrRef firstReader, const MicroReg secondReg, const MicroInstrRef secondReader) {
            if (mentionCounts && firstReg != secondReg)
            {
                const uint32_t* firstMentions = mentionCounts->find(firstReg.index());
                if (firstMentions && *firstMentions == 2u)
                {
                    const uint32_t* secondMentions = mentionCounts->find(secondReg.index());
                    if (secondMentions && *secondMentions == 2u)
                        return true;
                }
            }
            return soleUsesAre(firstReg, firstReader, secondReg, secondReader);
        };

        for (size_t ordinal = 2; ordinal + 1 < layout.order.size(); ++ordinal)
        {
            const MicroInstrRef jumpRef  = layout.order[ordinal];
            MicroInstr*         jumpInst = storage.ptr(jumpRef);
            if (!jumpInst || jumpInst->op != MicroInstrOpcode::JumpCond)
                continue;
            MicroInstrOperand* jumpOps = jumpInst->ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            const MicroInstrRef setRef   = layout.order[ordinal - 2];
            const MicroInstrRef copyRef  = layout.order[ordinal - 1];
            const MicroInstr*   setInst  = storage.ptr(setRef);
            const MicroInstr*   copyInst = storage.ptr(copyRef);
            if (!setInst || setInst->op != MicroInstrOpcode::SetCondReg ||
                !copyInst || copyInst->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrOperand* setOps  = setInst->ops(operands);
            const MicroInstrOperand* copyOps = copyInst->ops(operands);
            if (!setOps || !copyOps || !setOps[0].reg.isVirtualInt() || !copyOps[0].reg.isVirtualInt() ||
                copyOps[1].reg != setOps[0].reg || copyOps[2].opBits != MicroOpBits::B8)
                continue;

            uint32_t joinId = 0;
            if (!tryGetJumpTargetLabelId(joinId, *jumpInst, jumpOps))
                continue;
            const auto* joinIt = layout.labelOrdinalById.find(joinId);
            if (!joinIt || *joinIt + 3 >= layout.order.size())
                continue;
            const size_t        joinOrdinal = *joinIt;
            const MicroInstrRef cmpRef      = layout.order[joinOrdinal + 1];
            const MicroInstrRef branchRef   = layout.order[joinOrdinal + 2];
            const MicroInstr*   cmpInst     = storage.ptr(cmpRef);
            const MicroInstr*   branchInst  = storage.ptr(branchRef);
            if (!cmpInst || cmpInst->op != MicroInstrOpcode::CmpRegImm ||
                !branchInst || branchInst->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* cmpOps    = cmpInst->ops(operands);
            const MicroInstrOperand* branchOps = branchInst->ops(operands);
            if (!cmpOps || !branchOps || cmpOps[0].reg != copyOps[0].reg ||
                cmpOps[1].opBits != MicroOpBits::B8 || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0 ||
                (branchOps[0].cpuCond != MicroCond::Equal && branchOps[0].cpuCond != MicroCond::NotEqual) ||
                !soleUsesMatchCachedMentions(setOps[0].reg, copyRef, copyOps[0].reg, cmpRef) ||
                !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*builder, branchRef))
                continue;

            uint32_t exitId = 0;
            if (!tryGetJumpTargetLabelId(exitId, *branchInst, branchOps))
                continue;
            const MicroInstrRef continueRef  = layout.order[joinOrdinal + 3];
            const MicroInstr*   continueInst = storage.ptr(continueRef);
            if (!continueInst)
                continue;
            uint32_t   continueId         = 0;
            const bool needsContinueLabel = continueInst->op != MicroInstrOpcode::Label || !tryGetLabelId(continueId, *continueInst, continueInst->ops(operands));
            if (needsContinueLabel)
                continueId = builder->createLabel().get();
            if (continueId == exitId)
                continue;

            const bool        exitOnZero = branchOps[0].cpuCond == MicroCond::Equal;
            MicroInstrOperand otherJumpOps[3];
            std::copy_n(jumpOps, 3, otherJumpOps);
            otherJumpOps[2].valueU64 = exitOnZero ? exitId : continueId;
            jumpOps[0].cpuCond       = setOps[1].cpuCond;
            jumpOps[2].valueU64      = exitOnZero ? continueId : exitId;
            storage.insertDerivedBefore(operands, layout.order[ordinal + 1], MicroInstrOpcode::JumpCond, otherJumpOps);
            storage.erase(setRef);
            storage.erase(copyRef);
            if (needsContinueLabel)
            {
                MicroInstrOperand labelOps[1];
                labelOps[0].valueU64 = continueId;
                storage.insertDerivedBefore(operands, continueRef, MicroInstrOpcode::Label, labelOps);
            }
            return true;
        }
        return false;
    }

    // Threads a short-circuit exit through the boolean merge it decides.
    //
    // The `and`/`or` lowering materializes its result and branches around the
    // rhs on the lhs comparison flags:
    //
    //     cmp   a, b                          cmp   a, b
    //     setcc CC, B                         setcc CC, B     (left for DCE)
    //     [zext B] [mov B', ..]               ...
    //     j(~CC) .JOIN                        j(~CC) .EXIT    ; B is 0 there
    //     <rhs>                               <rhs>
    //     .JOIN:                       ->     .JOIN:
    //     cmp   B, 0                          cmp   B, 0
    //     je    .EXIT                         je    .EXIT
    //
    // On the taken edge the boolean's value is pinned by the branch condition
    // itself, so the join's test is already decided: the jump goes straight to
    // the join's own target, as LLVM's jump threading does. Once the threaded
    // edge no longer reaches the join, the remaining single-definition chain
    // is the shape fuseMaterializedBoolBranches folds, and a chain of `and`s
    // ends up as plain compare-and-branch pairs. When the pinned value makes
    // the join fall through instead, as the `and` inside `(a and b) or c`
    // does, the jump goes past the join's test, to a label placed there if
    // none is, provided the fall-through never reads the flags the join's
    // test wrote and is no link the branchless `or` conversion would take.
    // The low bits of each register known to hold the boolean: a setcc
    // writes eight, a 32-bit move clears the upper half, a narrower one keeps
    // the destination's own upper bits.
    using BoolBits = SmallVector<std::pair<MicroReg, uint32_t>, 4>;

    uint32_t boolBitsOf(const BoolBits& bits, const MicroReg reg)
    {
        for (const auto& [known, count] : bits)
        {
            if (known == reg)
                return count;
        }
        return 0;
    }

    void setBoolBits(BoolBits& bits, const MicroReg reg, const uint32_t count)
    {
        for (auto& entry : bits)
        {
            if (entry.first == reg)
            {
                entry.second = count;
                return;
            }
        }
        if (count)
            bits.push_back({reg, count});
    }

    bool applyBoolChainStep(BoolBits& bits, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (!ops || !ops[0].reg.isVirtualInt())
            return false;
        if (inst.op == MicroInstrOpcode::LoadRegReg)
        {
            const uint32_t width  = getNumBits(ops[2].opBits);
            uint32_t       source = boolBitsOf(bits, ops[1].reg);
            source                = std::min(source, width);
            if (width == 32 && source == 32)
                source = 64;
            setBoolBits(bits, ops[0].reg, source);
            return true;
        }
        if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg && ops[0].reg == ops[1].reg)
        {
            const uint32_t known = boolBitsOf(bits, ops[0].reg);
            uint32_t       wide  = getNumBits(ops[2].opBits);
            if (wide == 32)
                wide = 64;
            setBoolBits(bits, ops[0].reg, known >= getNumBits(ops[3].opBits) ? wide : 0);
            return true;
        }
        return false;
    }

    using MicroOptimizationLimits::BranchSimplify::K_MAX_SHORT_CIRCUIT_BOOL_CHAIN;

    inline bool collectShortCircuitBoolChain(MicroStorage& storage, MicroOperandStorage& operands, MicroInstrRef jumpRef, SmallVector<MicroInstrRef, K_MAX_SHORT_CIRCUIT_BOOL_CHAIN>& outChain, bool requireCopy, const MicroInstrOperand*& outSetOps, BoolBits& outBits)
    {
        auto chainIt = MicroStorage::Iterator{&storage, jumpRef};
        --chainIt;
        const MicroInstr* setInst = chainIt.current.isValid() ? &*chainIt : nullptr;
        while (setInst && setInst->op != MicroInstrOpcode::SetCondReg && outChain.size() < K_MAX_SHORT_CIRCUIT_BOOL_CHAIN &&
               (setInst->op == MicroInstrOpcode::LoadRegReg || setInst->op == MicroInstrOpcode::LoadZeroExtRegReg))
        {
            outChain.push_back(chainIt.current);
            --chainIt;
            setInst = chainIt.current.isValid() ? &*chainIt : nullptr;
        }
        if (requireCopy && outChain.empty())
            return false;
        if (!setInst || setInst->op != MicroInstrOpcode::SetCondReg)
            return false;

        outSetOps = setInst->ops(operands);
        if (!outSetOps || !outSetOps[0].reg.isVirtualInt())
            return false;

        setBoolBits(outBits, outSetOps[0].reg, 8);
        for (size_t i = outChain.size(); i > 0; --i)
        {
            const MicroInstr* step = storage.ptr(outChain[i - 1]);
            if (!step || !applyBoolChainStep(outBits, *step, step->ops(operands)))
                return false;
        }
        return true;
    }

    struct CopiedZeroTest
    {
        MicroReg    reg;
        MicroOpBits bits;
        bool        nonzero;
    };

    // The copied value need not be a canonical boolean. Its zero test is
    // identical at this width, including the flags left on the taken edge.
    // A wider copy carries the tested low bits too: a call's `bool` result is
    // copied whole and tested as a byte.
    std::optional<CopiedZeroTest> matchCopiedZeroTest(MicroStorage& storage, MicroOperandStorage& operands, MicroInstrRef jumpRef, MicroCond condition)
    {
        const bool nonzero = condition == MicroCond::NotEqual || condition == MicroCond::NotZero;
        if (!nonzero && condition != MicroCond::Equal && condition != MicroCond::Zero)
            return {};
        auto previous = MicroStorage::Iterator{&storage, jumpRef};
        --previous;
        const MicroInstr* compare = previous.current.isValid() ? &*previous : nullptr;
        if (!compare || compare->op != MicroInstrOpcode::CmpRegImm)
            return {};
        const auto* cmp = compare->ops(operands);
        --previous;
        const MicroInstr* copy = previous.current.isValid() ? &*previous : nullptr;
        if (!cmp || cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0 || !copy || copy->op != MicroInstrOpcode::LoadRegReg)
            return {};
        const auto* copied = copy->ops(operands);
        if (!copied || !copied[0].reg.isVirtualInt() || !copied[1].reg.isVirtualInt() ||
            copied[1].reg != cmp[0].reg || getNumBits(copied[2].opBits) < getNumBits(cmp[1].opBits))
            return {};
        return CopiedZeroTest{copied[0].reg, cmp[1].opBits, nonzero};
    }

    inline bool tryGetShortCircuitBoolValue(bool& outValue, MicroCond setCond, MicroCond branchCond)
    {
        if (setCond == branchCond)
        {
            outValue = true;
            return true;
        }

        MicroCond invertedCond = MicroCond::Unconditional;
        return MicroPassHelpers::invertCondition(invertedCond, setCond) && invertedCond == branchCond;
    }

    // How many low bits of `reg` the instruction reads, or 0 when the read is
    // not one of the plain copies, compares and extensions a boolean meets.
    uint32_t booleanReadBits(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroReg reg)
    {
        if (!ops)
            return 0;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegReg:
                return ops[1].reg == reg && ops[0].reg != reg ? getNumBits(ops[2].opBits) : 0;
            case MicroInstrOpcode::CmpRegImm:
                return getNumBits(ops[1].opBits);
            case MicroInstrOpcode::CmpRegReg:
                return getNumBits(ops[2].opBits);
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::LoadSignedExtRegReg:
                return ops[1].reg == reg ? getNumBits(ops[3].opBits) : 0;
            default:
                return 0;
        }
    }

    bool endsBlock(const MicroInstr& inst)
    {
        const auto& info = MicroInstr::info(inst.op);
        return inst.op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
               info.flags.has(MicroInstrFlagsE::TerminatorInstruction);
    }

    void renameRegisterOperands(std::span<const MicroInstrRef> refs, MicroStorage& storage, MicroOperandStorage& operands, MicroReg from, MicroReg to)
    {
        for (const MicroInstrRef ref : refs)
        {
            MicroInstr*        instruction    = storage.ptr(ref);
            MicroInstrOperand* instructionOps = instruction->ops(operands);
            if (!instructionOps)
                continue;
            const auto modes = MicroInstr::info(instruction->op).resolvedRegModes(instructionOps);
            for (size_t operand = 0; operand < modes.size(); ++operand)
            {
                if (modes[operand] != MicroInstrRegMode::None && instructionOps[operand].reg == from)
                    instructionOps[operand].reg = to;
            }
        }
    }

    bool definesEitherRegister(const MicroInstr& instruction, const MicroOperandStorage& operands, const Encoder* encoder, MicroReg first, MicroReg second)
    {
        const MicroInstrDef& info = MicroInstr::info(instruction.op);
        if (encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef))
        {
            const MicroInstrUseDef useDef = instruction.collectUseDef(operands, encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == first || reg == second)
                    return true;
            }
            return false;
        }

        const MicroInstrOperand* instructionOps = instruction.ops(operands);
        if (!instructionOps)
            return false;
        const auto modes = info.resolvedRegModes(instructionOps);
        for (size_t operand = 0; operand < modes.size(); ++operand)
        {
            if ((modes[operand] == MicroInstrRegMode::Def || modes[operand] == MicroInstrRegMode::UseDef) &&
                (instructionOps[operand].reg == first || instructionOps[operand].reg == second))
                return true;
        }
        return false;
    }

    // Gives the results of a chain of `and`s or `or`s one register.
    //
    // Each operator merges its result into a register of its own, and the
    // join of the enclosing operator copies it into the next one:
    //
    //     setcc T; D = T; j(~CC) .J          setcc T; D = T; j(~CC) .J
    //     <rhs, ending with D = T'>          <rhs, ending with D = T'>
    //     .J:                         ->     .J:
    //     E = D                              cmp D, 0
    //     cmp D, 0                           je  .K
    //     je  .K                             ... every E reads D
    //
    // D lives only from the operator to its join, and nothing reads E before
    // the join writes it, so the two never hold different values at once: one
    // register serves both, as a coalescing allocator would decide. The join
    // is left as the bare test threadShortCircuitExits decides, and a chain of
    // any length settles without a copy per exit. Joins are visited last to
    // first so each result register takes over the next one's readers.
    bool coalesceShortCircuitResults(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, ProgramLayoutCache& layoutCache, RelocationRefCache& relocationCache, const BranchScan* branchScan)
    {
        // The shared scan gives up on a jump that names no label, and so does the local count below.
        if (branchScan && branchScan->hiddenJump)
            branchScan = nullptr;
        const ProgramLayout& layout = layoutCache.get(storage, operands);
        if (!layout.hasConditionalJump || !layout.hasImmediateCompare)
            return false;
        const size_t count = layout.order.size();

        // Backward or missing targets never query these counts. A local table
        // is filled once and destroyed here, so it needs no cleared-slot list.
        std::optional<CountTable> localLabelReferences;
        const auto                labelReferenceCount = [&](const uint32_t labelId) -> std::optional<uint32_t> {
            if (branchScan)
                return lookupCount(branchScan->labelReferences, labelId);
            if (!localLabelReferences)
            {
                localLabelReferences.emplace();
                for (uint32_t ordinal = 0; ordinal < count; ++ordinal)
                {
                    const MicroInstr* inst = storage.ptr(layout.order[ordinal]);
                    if (!inst)
                        continue;
                    // A table dispatch reaches every label it names, and its table's label is read
                    // for its address: each counts as a reference, so no such label passes for a join
                    // entered from its operator alone. A jump that names no table hides its targets.
                    if (inst->op == MicroInstrOpcode::JumpReg || inst->op == MicroInstrOpcode::LoadLabelAddress)
                    {
                        if (!countComputedJumpLabels(*localLabelReferences, *inst, inst->ops(operands)))
                            return std::nullopt;
                        continue;
                    }
                    uint32_t targetId = 0;
                    if (inst->op == MicroInstrOpcode::JumpCond && tryGetJumpTargetLabelId(targetId, *inst, inst->ops(operands)))
                        ++localLabelReferences->getOrInsert(targetId);
                }
            }
            return lookupCount(*localLabelReferences, labelId);
        };

        // Where every virtual integer register is read and written, and which instructions a
        // relocation pins. Both are only consulted once a jump, its single-reference forward
        // label and the join behind it have all matched, which is rare, and neither is read
        // before the first rewrite - so both are collected the first time they are asked for
        // rather than on the way in. Collecting the sites is the expensive half of this
        // transform: a use/def query on every instruction, and a pair of lists per register.
        struct RegSites
        {
            SmallVector<uint32_t, 4> uses;
            SmallVector<uint32_t, 4> defs;
        };

        std::optional<FlatKeyMap<uint32_t>>  siteIndexByReg;
        std::optional<std::vector<RegSites>> sites;
        const auto                           regSites = [&]() -> std::vector<RegSites>& {
            if (!sites)
            {
                siteIndexByReg.emplace();
                sites.emplace();
                for (uint32_t ordinal = 0; ordinal < count; ++ordinal)
                {
                    const MicroInstr* inst = storage.ptr(layout.order[ordinal]);
                    if (!inst)
                        continue;

                    const MicroInstrOperand* instOps = inst->ops(operands);
                    if (!instOps)
                        continue;
                    const auto modes = MicroInstr::info(inst->op).resolvedRegModes(instOps);
                    for (size_t i = 0; i < modes.size(); ++i)
                    {
                        if (modes[i] == MicroInstrRegMode::None)
                            continue;
                        const MicroReg reg = instOps[i].reg;
                        if (!reg.isVirtualInt())
                            continue;
                        uint32_t& siteIndex = siteIndexByReg->getOrInsert(reg.index());
                        if (!siteIndex)
                        {
                            sites->emplace_back();
                            siteIndex = static_cast<uint32_t>(sites->size());
                        }
                        RegSites& sitesForReg = (*sites)[siteIndex - 1];
                        if (modes[i] == MicroInstrRegMode::Use || modes[i] == MicroInstrRegMode::UseDef)
                            sitesForReg.uses.push_back(ordinal);
                        if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                            sitesForReg.defs.push_back(ordinal);
                    }
                }
            }

            return *sites;
        };

        // Site ordinals start ordered; register merges can append earlier sites, so
        // retain bounded queries only until the first rewrite changes that order.
        bool       siteListsOrdered = true;
        const auto allWithin        = [&](const SmallVector<uint32_t, 4>& list, const uint32_t lo, const uint32_t hi) {
            if (siteListsOrdered)
                return list.empty() || (list.front() >= lo && list.back() < hi);
            for (const uint32_t ordinal : list)
            {
                if (ordinal < lo || ordinal >= hi)
                    return false;
            }
            return true;
        };
        const auto noneWithin = [&](const SmallVector<uint32_t, 4>& list, const uint32_t lo, const uint32_t hi) {
            if (siteListsOrdered)
            {
                const auto firstAtOrAfterLo = std::lower_bound(list.begin(), list.end(), lo);
                return firstAtOrAfterLo == list.end() || *firstAtOrAfterLo >= hi;
            }
            for (const uint32_t ordinal : list)
            {
                if (ordinal >= lo && ordinal < hi)
                    return false;
            }
            return true;
        };

        bool changed = false;
        for (uint32_t jumpOrdinal = static_cast<uint32_t>(count); jumpOrdinal > 0; --jumpOrdinal)
        {
            const uint32_t    p        = jumpOrdinal - 1;
            const MicroInstr* jumpInst = storage.ptr(layout.order[p]);
            if (!jumpInst || jumpInst->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jumpOps = jumpInst->ops(operands);
            uint32_t                 labelId = 0;
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional || !tryGetJumpTargetLabelId(labelId, *jumpInst, jumpOps))
                continue;
            const auto* labelIt = layout.labelOrdinalById.find(labelId);
            if (!labelIt || *labelIt <= p)
                continue;
            const auto references = labelReferenceCount(labelId);
            if (!references)
                return false;
            if (*references != 1 || relocationCache.get(context).contains(layout.order[*labelIt].get()))
                continue;
            const uint32_t j = *labelIt;

            // The rhs runs straight into the join.
            bool straight = true;
            for (uint32_t mid = p + 1; mid < j && straight; ++mid)
            {
                const MicroInstr* midInst = storage.ptr(layout.order[mid]);
                straight                  = midInst && !endsBlock(*midInst);
            }
            if (!straight)
                continue;

            // The join: copies, `cmp D, 0`, a conditional jump.
            uint32_t cmpOrdinal = j + 1;
            while (cmpOrdinal < count)
            {
                const MicroInstr* inst = storage.ptr(layout.order[cmpOrdinal]);
                if (!inst || inst->op != MicroInstrOpcode::LoadRegReg)
                    break;
                ++cmpOrdinal;
            }
            if (cmpOrdinal + 1 >= count)
                continue;
            const MicroInstr* cmpInst  = storage.ptr(layout.order[cmpOrdinal]);
            const MicroInstr* nextJump = storage.ptr(layout.order[cmpOrdinal + 1]);
            if (!cmpInst || cmpInst->op != MicroInstrOpcode::CmpRegImm || !nextJump || nextJump->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* cmpOps = cmpInst->ops(operands);
            if (!cmpOps || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0 || !cmpOps[0].reg.isVirtualInt())
                continue;
            const MicroReg d = cmpOps[0].reg;

            uint32_t copyOrdinal = 0;
            MicroReg e;
            uint32_t width = 0;
            for (uint32_t ordinal = j + 1; ordinal < cmpOrdinal; ++ordinal)
            {
                const MicroInstrOperand* copyOps = storage.ptr(layout.order[ordinal])->ops(operands);
                if (copyOps && copyOps[1].reg == d && copyOps[0].reg.isVirtualInt() && copyOps[0].reg != d)
                {
                    copyOrdinal = ordinal;
                    e           = copyOps[0].reg;
                    width       = getNumBits(copyOps[2].opBits);
                    break;
                }
            }
            if (!copyOrdinal || width < getNumBits(cmpOps[1].opBits))
                continue;

            uint32_t start = p;
            while (start > 0)
            {
                const MicroInstr* inst = storage.ptr(layout.order[start - 1]);
                if (!inst || endsBlock(*inst))
                    break;
                --start;
            }

            // D is written in the operator's block or the rhs and read only in
            // the join; nothing touches E from there up to the copy; every
            // reader of either takes no more bits than the copy moves.
            std::vector<RegSites>& siteMap = regSites();
            const uint32_t*        dIndex  = siteIndexByReg->find(d.index());
            const uint32_t*        eIndex  = siteIndexByReg->find(e.index());
            SWC_ASSERT(dIndex && *dIndex && eIndex && *eIndex);
            RegSites&       dSites = siteMap[*dIndex - 1];
            const RegSites& eSites = siteMap[*eIndex - 1];
            if (!allWithin(dSites.defs, start, j) || !allWithin(dSites.uses, j + 1, cmpOrdinal + 1) ||
                !noneWithin(eSites.uses, start, copyOrdinal) || !noneWithin(eSites.defs, start, copyOrdinal))
                continue;
            bool narrowReaders = true;
            for (const SmallVector<uint32_t, 4>* list : {&std::as_const(dSites).uses, &eSites.uses})
            {
                bool     hasPreviousOrdinal = false;
                uint32_t previousOrdinal    = 0;
                for (const uint32_t ordinal : *list)
                {
                    if (hasPreviousOrdinal && ordinal == previousOrdinal)
                        continue;
                    previousOrdinal    = ordinal;
                    hasPreviousOrdinal = true;
                    if (ordinal == copyOrdinal)
                        continue;
                    const MicroInstr* reader = storage.ptr(layout.order[ordinal]);
                    const MicroReg    reg    = list == &dSites.uses ? d : e;
                    const uint32_t    bits   = reader ? booleanReadBits(*reader, reader->ops(operands), reg) : 0;
                    if (!bits || bits > width)
                    {
                        narrowReaders = false;
                        break;
                    }
                }
                if (!narrowReaders)
                    break;
            }
            if (!narrowReaders)
                continue;

            const auto rewriteRegisterAt = [&](const uint32_t ordinal) {
                MicroInstr*        instruction    = storage.ptr(layout.order[ordinal]);
                MicroInstrOperand* instructionOps = instruction->ops(operands);
                if (!instructionOps)
                    return;
                const auto modes = MicroInstr::info(instruction->op).resolvedRegModes(instructionOps);
                for (size_t operand = 0; operand < modes.size(); ++operand)
                {
                    if (modes[operand] != MicroInstrRegMode::None && instructionOps[operand].reg == e)
                        instructionOps[operand].reg = d;
                }
            };
            // Both site lists are appended in program order. Merge them so a
            // use-def instruction, or an instruction with repeated E operands,
            // is decoded and rewritten only once.
            size_t useIndex = 0;
            size_t defIndex = 0;
            while (useIndex < eSites.uses.size() || defIndex < eSites.defs.size())
            {
                const uint32_t useOrdinal = useIndex < eSites.uses.size() ? eSites.uses[useIndex] : UINT32_MAX;
                const uint32_t defOrdinal = defIndex < eSites.defs.size() ? eSites.defs[defIndex] : UINT32_MAX;
                const uint32_t ordinal    = std::min(useOrdinal, defOrdinal);
                while (useIndex < eSites.uses.size() && eSites.uses[useIndex] == ordinal)
                    ++useIndex;
                while (defIndex < eSites.defs.size() && eSites.defs[defIndex] == ordinal)
                    ++defIndex;
                if (ordinal != copyOrdinal)
                    rewriteRegisterAt(ordinal);
            }
            storage.erase(layout.order[copyOrdinal]);

            const auto usesEnd = std::remove(dSites.uses.begin(), dSites.uses.end(), copyOrdinal);
            dSites.uses.resize(usesEnd - dSites.uses.begin());
            for (const uint32_t ordinal : eSites.uses)
            {
                if (ordinal != copyOrdinal)
                    dSites.uses.push_back(ordinal);
            }
            for (const uint32_t ordinal : eSites.defs)
            {
                if (ordinal != copyOrdinal)
                    dSites.defs.push_back(ordinal);
            }
            siteListsOrdered = false;
            // The flat index keeps its slot, but every instruction now uses D instead of E.
            siteMap[*eIndex - 1] = {};
            changed              = true;
        }

        return changed;
    }

    bool isPureChainInstruction(const MicroInstr& inst, const MicroInstrOperand* ops);
    bool isSpeculatableArmInstruction(const MicroInstr& inst, const MicroOperandStorage& operands, const MicroInstrOperand*& ops);

    // Whether the link a join falls into holds only what the branchless `or`
    // conversion runs unconditionally: that conversion reads the join as it
    // stands, possibly a sweep later, so the join is left to it.
    bool fallsIntoBranchlessLink(const ProgramLayout& layout, const MicroStorage& storage, const MicroOperandStorage& operands, size_t ordinal)
    {
        using MicroOptimizationLimits::BranchSimplify::K_MAX_LINK;

        for (size_t step = 0; step < K_MAX_LINK && ordinal + step < layout.order.size(); ++step)
        {
            const MicroInstr* inst = storage.ptr(layout.order[ordinal + step]);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::SetCondReg)
                return true;
            if (!isPureChainInstruction(*inst, inst->ops(operands)))
                return false;
        }
        return false;
    }

    // A short-circuit chain whose join hands the boolean on - to the return
    // register, typically - rather than testing it again:
    //
    //     cmp ; setge T ; D = T ; jl .JOIN          cmp ; jl .ZERO
    //     cmp ; setl  T ; D = T                     cmp ; setl T ; D = T
    //     .JOIN: R = D ; ret                  ->    .JOIN: R = D ; ret
    //                                               .ZERO: D = 0 ; jmp .JOIN
    //
    // On the taken edge the boolean is pinned by the branch condition, so
    // that edge carries a constant, as the `false` incoming value of LLVM's
    // phi does. The edge goes to a block past the function's end that sets
    // it, and the setcc and copy before the jump die on both paths: clang's
    // `and` chains test and branch, and only the last link materializes.
    // The block costs a move and a jump, so it needs two edges to pay.
    bool threadShortCircuitReturnValues(MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder* builder, BranchScanCache& scanCache)
    {
        if (!builder)
            return false;

        // The preceding speculation pass has already built this layout when it
        // left the instruction stream unchanged.
        scanCache.ensureLayout(storage, operands);
        const ProgramLayout& layout = scanCache.scan.layout;

        struct ConstantEdge
        {
            uint32_t      joinLabelId = 0;
            MicroReg      reg;
            bool          value = false;
            MicroLabelRef label;
            uint32_t      edges = 0;
        };
        SmallVector<ConstantEdge, 4>                       blocks;
        SmallVector<std::pair<MicroInstrRef, uint32_t>, 8> jumps;
        for (size_t ordinal = 0; ordinal < layout.order.size(); ++ordinal)
        {
            const MicroInstrRef jumpRef  = layout.order[ordinal];
            MicroInstr*         jumpInst = storage.ptr(jumpRef);
            if (!jumpInst || jumpInst->op != MicroInstrOpcode::JumpCond)
                continue;
            MicroInstrOperand* jumpOps = jumpInst->ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(joinLabelId, *jumpInst, jumpOps))
                continue;

            // The copies right before the jump back to their setcc; the last
            // copy's destination is the value the join receives.
            SmallVector<MicroInstrRef, K_MAX_SHORT_CIRCUIT_BOOL_CHAIN> chain;
            BoolBits                                                   bits;
            const MicroInstrOperand*                                   setOps = nullptr;
            if (!collectShortCircuitBoolChain(storage, operands, jumpRef, chain, true, setOps, bits))
                continue;
            const MicroReg value = storage.ptr(chain[0])->ops(operands)[0].reg;

            bool boolOne = false;
            if (!tryGetShortCircuitBoolValue(boolOne, setOps[1].cpuCond, jumpOps[0].cpuCond))
                continue;

            // The join copies the value on, reading no more than the boolean.
            const auto* labelIt = layout.labelOrdinalById.find(joinLabelId);
            if (!labelIt || *labelIt + 1 >= layout.order.size())
                continue;
            const MicroInstr* joinInst = storage.ptr(layout.order[*labelIt + 1]);
            if (!joinInst || joinInst->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrOperand* joinOps = joinInst->ops(operands);
            if (!joinOps || joinOps[1].reg != value || boolBitsOf(bits, value) < getNumBits(joinOps[2].opBits))
                continue;

            uint32_t blockIndex = 0;
            while (blockIndex < blocks.size() &&
                   (blocks[blockIndex].joinLabelId != joinLabelId || blocks[blockIndex].reg != value || blocks[blockIndex].value != boolOne))
                ++blockIndex;
            if (blockIndex == blocks.size())
                blocks.push_back({joinLabelId, value, boolOne, MicroLabelRef{}, 0});
            ++blocks[blockIndex].edges;
            jumps.push_back({jumpRef, blockIndex});
        }

        bool changed = false;
        for (ConstantEdge& block : blocks)
        {
            if (block.edges >= 2)
                block.label = builder->createLabel();
        }
        for (const auto& [jumpRef, blockIndex] : jumps)
        {
            if (blocks[blockIndex].edges < 2)
                continue;
            storage.ptr(jumpRef)->ops(operands)[2].valueU64 = blocks[blockIndex].label.get();
            changed                                         = true;
        }

        for (const ConstantEdge& block : blocks)
        {
            if (block.edges < 2)
                continue;
            builder->placeLabel(block.label);
            builder->emitLoadRegImm(block.reg, ApInt(block.value ? 1 : 0, 64), MicroOpBits::B32);
            builder->emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, MicroLabelRef{block.joinLabelId});
        }
        return changed;
    }

    // `d < c and d > -c` on floats is `|d| < c`, as LLVM's instcombine folds
    // the two ordered compares into one of the absolute value:
    //
    //     cmp C, D ; seta T ; R = T ; jbe .J        A = D ; A &= |mask|
    //     cmp D, -C ; seta T' ; R = T'        ->    cmp C, A ; seta T ; R = T
    //   .J:                                       .J:
    //
    // A NaN fails both tests and the absolute one alike, and -0.0 passes all
    // three. The mask is 16 bytes, aligned: andps reads a whole m128.
    bool foldAbsoluteRangeTests(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache)
    {
        if (!context.builder || !context.taskContext || !context.taskContext->hasCompiler())
            return false;

        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        auto&                labelReferences = scanPtr->labelReferences;

        const auto at = [&](size_t ordinal, MicroInstrOpcode op) -> const MicroInstrOperand* {
            const MicroInstr* inst = ordinal < layout.order.size() ? storage.ptr(layout.order[ordinal]) : nullptr;
            return inst && inst->op == op ? inst->ops(operands) : nullptr;
        };

        uint32_t nextInt   = 0;
        uint32_t nextFloat = 0;
        bool     changed   = false;
        for (size_t ordinal = 0; ordinal + 9 < layout.order.size(); ++ordinal)
        {
            const MicroInstrOperand* limit = at(ordinal, MicroInstrOpcode::LoadRegImm);
            if (!limit)
                continue;
            const MicroInstrOperand* upper = at(ordinal + 1, MicroInstrOpcode::CmpRegReg);
            if (!upper)
                continue;
            const MicroInstrOperand* upperSet = at(ordinal + 2, MicroInstrOpcode::SetCondReg);
            if (!upperSet)
                continue;
            const MicroInstrOperand* upperCopy = at(ordinal + 3, MicroInstrOpcode::LoadRegReg);
            const MicroInstrOperand* exit      = at(ordinal + 4, MicroInstrOpcode::JumpCond);
            const MicroInstrOperand* negLimit  = at(ordinal + 5, MicroInstrOpcode::LoadRegImm);
            const MicroInstrOperand* lower     = at(ordinal + 6, MicroInstrOpcode::CmpRegReg);
            const MicroInstrOperand* lowerSet  = at(ordinal + 7, MicroInstrOpcode::SetCondReg);
            const MicroInstrOperand* lowerCopy = at(ordinal + 8, MicroInstrOpcode::LoadRegReg);
            const MicroInstrOperand* joinMark  = at(ordinal + 9, MicroInstrOpcode::Label);
            if (!upperCopy || !exit || !negLimit || !lower || !lowerSet || !lowerCopy || !joinMark)
                continue;

            const MicroOpBits bits = upper[2].opBits;
            if ((bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || limit[1].opBits != bits || negLimit[1].opBits != bits ||
                lower[2].opBits != bits || limit[2].hasWideImmediateValue() || negLimit[2].hasWideImmediateValue())
                continue;
            const uint64_t signBit = bits == MicroOpBits::B64 ? uint64_t{1} << 63 : uint64_t{1} << 31;
            const uint64_t mask    = bits == MicroOpBits::B64 ? ~uint64_t{0} : 0xFFFFFFFFull;
            const uint64_t c       = limit[2].valueU64 & mask;
            if ((c & signBit) || (negLimit[2].valueU64 & mask) != (c | signBit))
                continue;

            // cmp C, D then cmp D, -C, both strict or both not.
            const MicroReg  limitReg = limit[0].reg;
            const MicroReg  value    = upper[1].reg;
            const MicroCond cond     = upperSet[1].cpuCond;
            if (!limitReg.isVirtualFloat() || !value.isVirtualFloat() || upper[0].reg != limitReg || lower[0].reg != value ||
                lower[1].reg != negLimit[0].reg || value == limitReg || (cond != MicroCond::Above && cond != MicroCond::AboveOrEqual) ||
                lowerSet[1].cpuCond != cond)
                continue;
            MicroCond inverted = MicroCond::Unconditional;
            if (!MicroPassHelpers::invertCondition(inverted, cond) || exit[0].cpuCond != inverted)
                continue;
            if (upperCopy[1].reg != upperSet[0].reg || lowerCopy[1].reg != lowerSet[0].reg || upperCopy[0].reg != lowerCopy[0].reg ||
                upperCopy[2].opBits != MicroOpBits::B8 || lowerCopy[2].opBits != MicroOpBits::B8)
                continue;
            uint32_t joinLabel = 0;
            uint32_t markLabel = 0;
            if (!tryGetJumpTargetLabelId(joinLabel, *storage.ptr(layout.order[ordinal + 4]), exit) ||
                !tryGetLabelId(markLabel, *storage.ptr(layout.order[ordinal + 9]), joinMark) || joinLabel != markLabel ||
                lookupCount(labelReferences, joinLabel) != 1)
                continue;

            if (!nextFloat)
                MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
            const MicroReg absolute = MicroReg::virtualFloatReg(nextFloat++);

            std::array<char, 16> absMask = {};
            for (size_t lane = 0; lane < 16; lane += bits == MicroOpBits::B64 ? 8 : 4)
            {
                const uint64_t laneBits = bits == MicroOpBits::B64 ? ~signBit : 0x7FFFFFFFull;
                std::memcpy(absMask.data() + lane, &laneBits, bits == MicroOpBits::B64 ? 8 : 4);
            }
            DataSegmentRef         maskRef;
            const std::string_view maskStorage = context.taskContext->cstMgr().addPayloadBuffer(std::string_view{absMask.data(), absMask.size()}, &maskRef, 16);

            const MicroInstrRef anchor  = layout.order[ordinal];
            MicroInstrOperand   copy[3] = {};
            copy[0].reg                 = absolute;
            copy[1].reg                 = value;
            copy[2].opBits              = bits;
            storage.insertDerivedBefore(operands, anchor, MicroInstrOpcode::LoadRegReg, copy);
            MicroInstrOperand andOps[5] = {};
            andOps[0].reg               = absolute;
            andOps[1].reg               = MicroReg::instructionPointer();
            andOps[2].opBits            = bits;
            andOps[3].microOp           = MicroOp::FloatAnd;
            andOps[4].valueU64          = 0;
            const MicroInstrRef andRef  = storage.insertDerivedBefore(operands, anchor, MicroInstrOpcode::OpBinaryRegMem, andOps);

            MicroRelocation relocation;
            relocation.kind             = MicroRelocation::Kind::ConstantAddress;
            relocation.form             = MicroRelocation::Form::Relative32;
            relocation.instructionRef   = andRef;
            relocation.targetAddress    = reinterpret_cast<uint64_t>(maskStorage.data());
            relocation.constantShard    = maskRef.shardIndex;
            relocation.constantOffset   = maskRef.offset;
            relocation.constantCopySize = static_cast<uint32_t>(absMask.size());
            context.builder->addRelocation(relocation);

            storage.ptr(layout.order[ordinal + 1])->ops(operands)[1].reg = absolute;
            for (size_t index = 4; index <= 9; ++index)
                storage.erase(layout.order[ordinal + index]);
            changed = true;
            ordinal += 9;
        }

        return changed;
    }

    // The width an instruction writes its whole destination at, for the
    // loads, copies and constants that replace it outright; 0 otherwise.
    uint32_t wholeDefinitionBits(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (!ops)
            return 0;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadZeroExtRegMem:
            case MicroInstrOpcode::LoadSignedExtRegMem:
                return getNumBits(ops[2].opBits);
            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                return getNumBits(ops[3].opBits);
            case MicroInstrOpcode::LoadRegImm:
                return getNumBits(ops[1].opBits);
            default:
                return 0;
        }
    }

    // A diamond whose else arm only sets the result from a constant or a
    // register:
    //
    //     jcc .E ; D = <load> ; jmp .J ; .E: D = K ; .J:
    //   ->
    //     D = K ; jcc .J ; D = <load> ; .J:
    //
    // The then arm replaces D without reading it, so the else arm can run on
    // both paths: it moves above the branch, as LLVM's SimplifyCFG speculates
    // a cheap block, and the jump over it goes. A bounds-checked load is
    // clang's `xor eax, eax ; cmp ; jae ; mov`. It runs on the converged IR,
    // after the select conversions that take a diamond whole.
    bool speculateCheapElseArms(MicroStorage& storage, MicroOperandStorage& operands, BranchScanCache& scanCache)
    {
        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        auto&                labelReferences = scanPtr->labelReferences;

        bool changed = false;
        for (size_t ordinal = 0; ordinal + 5 < layout.order.size(); ++ordinal)
        {
            MicroInstr* branch = storage.ptr(layout.order[ordinal]);
            if (!branch || branch->op != MicroInstrOpcode::JumpCond)
                continue;
            MicroInstrOperand* branchOps = branch->ops(operands);
            uint32_t           elseLabel = 0;
            if (!branchOps || branchOps[0].cpuCond == MicroCond::Unconditional || !tryGetJumpTargetLabelId(elseLabel, *branch, branchOps))
                continue;

            const MicroInstr* thenInst = storage.ptr(layout.order[ordinal + 1]);
            const MicroInstr* skip     = storage.ptr(layout.order[ordinal + 2]);
            const MicroInstr* elseMark = storage.ptr(layout.order[ordinal + 3]);
            const MicroInstr* elseInst = storage.ptr(layout.order[ordinal + 4]);
            const MicroInstr* joinMark = storage.ptr(layout.order[ordinal + 5]);
            if (!thenInst || !skip || !elseMark || !elseInst || !joinMark)
                continue;
            const MicroInstrOperand* skipOps   = skip->ops(operands);
            uint32_t                 joinLabel = 0;
            uint32_t                 markId    = 0;
            if (skip->op != MicroInstrOpcode::JumpCond || !skipOps || skipOps[0].cpuCond != MicroCond::Unconditional ||
                !tryGetJumpTargetLabelId(joinLabel, *skip, skipOps) || elseMark->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(markId, *elseMark, elseMark->ops(operands)) || markId != elseLabel || lookupCount(labelReferences, elseLabel) != 1 ||
                joinMark->op != MicroInstrOpcode::Label || !tryGetLabelId(markId, *joinMark, joinMark->ops(operands)) ||
                markId != joinLabel)
                continue;

            // D = K, D = 0 or D = X in the else arm.
            const MicroInstrOperand* elseOps = elseInst->ops(operands);
            if (!elseOps || !elseOps[0].reg.isVirtualInt())
                continue;
            const MicroReg result = elseOps[0].reg;
            if (elseInst->op == MicroInstrOpcode::LoadRegReg)
            {
                if (!elseOps[1].reg.isVirtualInt() || elseOps[1].reg == result)
                    continue;
            }
            else if (elseInst->op != MicroInstrOpcode::LoadRegImm && elseInst->op != MicroInstrOpcode::ClearReg)
                continue;

            // The then arm replaces all of D and reads nothing the else arm
            // writes.
            const MicroInstrOperand* thenOps = thenInst->ops(operands);
            if (!thenOps || thenOps[0].reg != result || wholeDefinitionBits(*thenInst, thenOps) < 32)
                continue;
            const auto thenModes   = MicroInstr::info(thenInst->op).resolvedRegModes(thenOps);
            bool       readsResult = false;
            for (size_t operand = 0; operand < thenModes.size(); ++operand)
            {
                if ((thenModes[operand] == MicroInstrRegMode::Use || thenModes[operand] == MicroInstrRegMode::UseDef) && thenOps[operand].reg == result)
                {
                    readsResult = true;
                    break;
                }
            }
            if (readsResult)
                continue;

            // Between the compare and its jump the hoisted arm must leave the
            // flags alone: a clear is an xor, so it moves as a zero load.
            MicroInstrOperand hoisted[3] = {};
            MicroInstrOpcode  hoistedOp  = elseInst->op;
            uint8_t           hoistedNum = elseInst->numOperands;
            if (elseInst->op == MicroInstrOpcode::ClearReg)
            {
                hoistedOp           = MicroInstrOpcode::LoadRegImm;
                hoistedNum          = 3;
                hoisted[0].reg      = result;
                hoisted[1].opBits   = elseOps[1].opBits;
                hoisted[2].valueU64 = 0;
            }
            else
            {
                std::copy_n(elseOps, elseInst->numOperands, hoisted);
            }
            // Above the compare when it does not read D: the zero can then
            // be the shorter xor, as clang's `xor eax, eax ; cmp ; jae`.
            MicroInstrRef     insertRef = layout.order[ordinal];
            const MicroInstr* compare   = ordinal ? storage.ptr(layout.order[ordinal - 1]) : nullptr;
            if (compare && (compare->op == MicroInstrOpcode::CmpRegImm || compare->op == MicroInstrOpcode::CmpRegReg ||
                            compare->op == MicroInstrOpcode::TestRegReg || compare->op == MicroInstrOpcode::TestRegImm))
            {
                // These compare/test forms read their registers and define only CPU flags.
                const MicroInstrOperand* compareOps           = compare->ops(operands);
                const bool               comparesTwoRegisters = compare->op == MicroInstrOpcode::CmpRegReg || compare->op == MicroInstrOpcode::TestRegReg;
                if (!compareOps || (compareOps[0].reg != result && (!comparesTwoRegisters || compareOps[1].reg != result)))
                    insertRef = layout.order[ordinal - 1];
            }

            // Retarget before inserting: the insertion may grow the operand
            // storage and leave branchOps dangling.
            branchOps[2].valueU64 = joinLabel;
            storage.insertDerivedBefore(operands, insertRef, hoistedOp, std::span{hoisted, hoistedNum});
            storage.erase(layout.order[ordinal + 2]);
            storage.erase(layout.order[ordinal + 3]);
            storage.erase(layout.order[ordinal + 4]);
            changed = true;
            ordinal += 5;
        }

        return changed;
    }

    bool threadShortCircuitExits(MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder* builder, ProgramLayoutCache& layoutCache)
    {
        const ProgramLayout& layout = layoutCache.get(storage, operands);
        if (!layout.hasConditionalJump || !layout.hasImmediateCompare)
            return false;

        // Labels placed past a join's test, by the join's jump.
        std::optional<CountTable> fallThroughLabels;

        // A retargeted jump changes the graph without a storage revision.
        bool changed    = false;
        bool retargeted = false;
        for (size_t ordinal = 0; ordinal < layout.order.size(); ++ordinal)
        {
            const MicroInstrRef jumpRef  = layout.order[ordinal];
            MicroInstr*         jumpInst = storage.ptr(jumpRef);
            if (!jumpInst || jumpInst->op != MicroInstrOpcode::JumpCond)
                continue;
            MicroInstrOperand* jumpOps = jumpInst->ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(joinLabelId, *jumpInst, jumpOps))
                continue;

            // Walk the boolean chain immediately preceding the jump back to
            // the setcc that consumed the flags the jump reads. Copies and
            // self-extensions do not touch the flags.
            SmallVector<MicroInstrRef, K_MAX_SHORT_CIRCUIT_BOOL_CHAIN> chain;
            BoolBits                                                   bits;
            const MicroInstrOperand*                                   setOps      = nullptr;
            bool                                                       boolOne     = false;
            MicroOpBits                                                rawTestBits = MicroOpBits::Zero;
            if (collectShortCircuitBoolChain(storage, operands, jumpRef, chain, false, setOps, bits))
            {
                // A setcc pins the canonical boolean on the taken edge.
                if (!tryGetShortCircuitBoolValue(boolOne, setOps[1].cpuCond, jumpOps[0].cpuCond))
                    continue;
            }
            else
            {
                const auto copied = matchCopiedZeroTest(storage, operands, jumpRef, jumpOps[0].cpuCond);
                if (!copied)
                    continue;
                bits.clear();
                setBoolBits(bits, copied->reg, getNumBits(copied->bits));
                rawTestBits = copied->bits;
                boolOne     = copied->nonzero;
            }

            // The join: copies of the boolean, `cmp B, 0`, a conditional jump.
            const auto* labelIt = layout.labelOrdinalById.find(joinLabelId);
            if (!labelIt)
                continue;
            const size_t      joinOrdinal = *labelIt + 1;
            const MicroInstr* joinInst    = joinOrdinal < layout.order.size() ? storage.ptr(layout.order[joinOrdinal]) : nullptr;
            if (!joinInst || joinInst->op != MicroInstrOpcode::CmpRegImm || joinOrdinal + 1 >= layout.order.size())
                continue;
            const MicroInstrOperand* joinCmpOps = joinInst->ops(operands);
            if (!joinCmpOps || joinCmpOps[2].hasWideImmediateValue() || joinCmpOps[2].valueU64 != 0 ||
                boolBitsOf(bits, joinCmpOps[0].reg) < getNumBits(joinCmpOps[1].opBits) ||
                (rawTestBits != MicroOpBits::Zero && rawTestBits != joinCmpOps[1].opBits))
                continue;
            const MicroInstrRef joinJumpRef = layout.order[joinOrdinal + 1];
            const MicroInstr*   joinJump    = storage.ptr(joinJumpRef);
            if (!joinJump || joinJump->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps)
                continue;

            const MicroCond joinCond        = joinJumpOps[0].cpuCond;
            const bool      joinTakenOnZero = joinCond == MicroCond::Equal || joinCond == MicroCond::Zero;
            const bool      joinTakenOnOne  = joinCond == MicroCond::NotEqual || joinCond == MicroCond::NotZero;
            if (!joinTakenOnZero && !joinTakenOnOne)
                continue;
            if (boolOne ? joinTakenOnZero : joinTakenOnOne)
            {
                // The join falls through on this edge.
                if (!builder || joinOrdinal + 2 >= layout.order.size() ||
                    fallsIntoBranchlessLink(layout, storage, operands, joinOrdinal + 2))
                    continue;
                // A loop body usually ends at its back edge before its next
                // compare: the graph then proves the flags dead past the jump.
                if (!MicroPassHelpers::areCpuFlagsRedefinedBeforeBoundary(storage, operands, joinJumpRef))
                {
                    if (retargeted)
                    {
                        builder->invalidateControlFlowGraph();
                        retargeted = false;
                    }
                    if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*builder, joinJumpRef))
                        continue;
                }
                if (!fallThroughLabels)
                    fallThroughLabels.emplace();
                uint32_t    pastLabelId = 0;
                const auto* known       = fallThroughLabels->find(joinJumpRef.get());
                if (known)
                {
                    pastLabelId = *known;
                }
                else
                {
                    const MicroInstrRef pastRef = layout.order[joinOrdinal + 2];
                    const MicroInstr*   past    = storage.ptr(pastRef);
                    if (!past)
                        continue;
                    if (past->op != MicroInstrOpcode::Label || !tryGetLabelId(pastLabelId, *past, past->ops(operands)))
                    {
                        pastLabelId = builder->createLabel().get();
                        MicroInstrOperand labelOps[1];
                        labelOps[0].valueU64 = pastLabelId;
                        storage.insertDerivedBefore(operands, pastRef, MicroInstrOpcode::Label, labelOps);
                    }
                    fallThroughLabels->emplace(joinJumpRef.get(), pastLabelId);
                }
                if (pastLabelId == joinLabelId)
                    continue;
                storage.ptr(jumpRef)->ops(operands)[2].valueU64 = pastLabelId;
                changed                                         = true;
                retargeted                                      = true;
                continue;
            }

            uint32_t joinTargetId = 0;
            if (!tryGetJumpTargetLabelId(joinTargetId, *joinJump, joinJumpOps) || joinTargetId == joinLabelId)
                continue;
            if (rawTestBits == MicroOpBits::Zero)
            {
                // A setcc proves the value, but its original comparison need
                // not leave the flags the join's zero test would define.
                const auto* targetOrdinal = layout.labelOrdinalById.find(joinTargetId);
                if (!targetOrdinal)
                    continue;
                const MicroInstrRef targetRef = layout.order[*targetOrdinal];
                if (retargeted && builder)
                {
                    builder->invalidateControlFlowGraph();
                    retargeted = false;
                }
                if (!storage.ptr(targetRef) || !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, targetRef, builder))
                    continue;
            }
            jumpOps[2].valueU64 = joinTargetId;
            changed             = true;
            retargeted          = true;
        }

        return changed;
    }

    // How many instructions write each virtual integer register. Only a chain that
    // copies its value asks, so the walk waits for the first question.
    struct LazyDefinitionCounts
    {
        std::optional<CountTable> counts;

        bool isDefinedOnce(MicroStorage& storage, const MicroOperandStorage& operands, const MicroReg reg)
        {
            if (!counts)
            {
                counts.emplace();
                for (const MicroInstr& inst : storage.view())
                {
                    const MicroInstrOperand* ops = inst.ops(operands);
                    if (!ops)
                        continue;
                    const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
                    for (size_t i = 0; i < modes.size(); ++i)
                    {
                        if ((modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef) && ops[i].reg.isVirtualInt())
                            ++counts->getOrInsert(ops[i].reg.index());
                    }
                }
            }

            const uint32_t* count = counts->find(reg.index());
            return count && *count == 1;
        }
    };

    // The one value an equality chain tests, whichever register a link names it by.
    // The links read copies of the value and zero extensions of those copies until the
    // copies settle: `cmp.b8 X, 9` and, once `Y = zext.b8 X`, `cmp.b32 Y, 10` ask about
    // the same eight bits.
    struct EqualityChainValue
    {
        struct Alias
        {
            MicroReg reg;
            uint32_t knownBits = 0; // Low bits equal to the value's own.
            uint32_t zeroBits  = 0; // Width up to which the bits above those are zero.
        };

        MicroReg              reg;
        MicroOpBits           bits = MicroOpBits::Zero;
        SmallVector<Alias, 8> aliases;

        const Alias* find(const MicroReg other) const
        {
            for (const Alias& alias : aliases)
            {
                if (alias.reg == other)
                    return &alias;
            }
            return nullptr;
        }

        static bool isCopy(const MicroInstr* inst, const MicroInstrOperand* ops)
        {
            return inst && (inst->op == MicroInstrOpcode::LoadRegReg || inst->op == MicroInstrOpcode::LoadZeroExtRegReg) &&
                   ops[0].reg.isVirtualInt() && ops[1].reg.isVirtualInt();
        }

        // What a copy of the value, or of one of its aliases, still knows of it.
        bool tryGetCopy(Alias& outAlias, const MicroInstr& inst, const MicroInstrOperand* ops) const
        {
            const bool     zeroExtend = inst.op == MicroInstrOpcode::LoadZeroExtRegReg;
            const uint32_t copiedBits = getNumBits(ops[zeroExtend ? 3 : 2].opBits);
            Alias          source     = {.reg = reg, .knownBits = 64, .zeroBits = 0};
            if (ops[1].reg != reg)
            {
                const Alias* alias = find(ops[1].reg);
                if (!alias)
                    return false;
                source = *alias;
            }

            outAlias.reg       = ops[0].reg;
            outAlias.knownBits = std::min(source.knownBits, copiedBits);
            outAlias.zeroBits  = 0;
            if (copiedBits <= source.knownBits || copiedBits <= source.zeroBits)
                outAlias.zeroBits = zeroExtend ? getNumBits(ops[2].opBits) : copiedBits;
            return true;
        }

        // Takes the value the compare at `at` tests from the copies made right before it.
        void start(const MicroStorage& storage, const MicroOperandStorage& operands, const ProgramLayout& layout, const size_t at)
        {
            using MicroOptimizationLimits::BranchSimplify::K_MAX_CHAIN_COPIES;

            const MicroInstrOperand* cmpOps = storage.ptr(layout.order[at])->ops(operands);
            const MicroReg           tested = cmpOps[0].reg;
            size_t                   first  = at;
            reg                             = tested;
            while (first && at - first < K_MAX_CHAIN_COPIES)
            {
                const MicroInstr*        copy = storage.ptr(layout.order[first - 1]);
                const MicroInstrOperand* ops  = copy ? copy->ops(operands) : nullptr;
                if (!isCopy(copy, ops))
                    break;
                if (ops[0].reg == reg)
                    reg = ops[1].reg;
                --first;
            }

            for (; first < at; ++first)
            {
                const MicroInstr*        copy = storage.ptr(layout.order[first]);
                const MicroInstrOperand* ops  = copy->ops(operands);
                Alias                    alias;
                if (ops[0].reg == reg || find(ops[0].reg))
                {
                    // A register written twice here names two values.
                    reg = tested;
                    aliases.clear();
                    break;
                }
                if (tryGetCopy(alias, *copy, ops))
                    aliases.push_back(alias);
            }

            bits               = cmpOps[1].opBits;
            const Alias* alias = find(tested);
            if (!alias || getNumBits(bits) <= alias->knownBits)
                return;
            if (getNumBits(bits) <= alias->zeroBits)
            {
                bits = alias->knownBits == 8 ? MicroOpBits::B8 : alias->knownBits == 16 ? MicroOpBits::B16
                                                                                        : MicroOpBits::B32;
                return;
            }
            reg = tested;
            aliases.clear();
        }

        // A copy between two links stays in place while the exits that skipped it go, so it
        // now runs on every path. Nothing can tell when it is the register's only definition.
        bool tryAddCopy(MicroStorage& storage, const MicroOperandStorage& operands, LazyDefinitionCounts& definitions, const MicroInstr& inst)
        {
            const MicroInstrOperand* ops = inst.ops(operands);
            Alias                    alias;
            if (!isCopy(&inst, ops) || ops[0].reg == reg || find(ops[0].reg) || !tryGetCopy(alias, inst, ops) ||
                !definitions.isDefinedOnce(storage, operands, alias.reg))
                return false;
            aliases.push_back(alias);
            return true;
        }

        // The constant a compare holds the value against, at the chain's width.
        bool tryGetConstant(uint64_t& outConstant, const MicroInstrOperand* cmpOps) const
        {
            if (cmpOps[2].hasWideImmediateValue())
                return false;
            const uint32_t chainBits   = getNumBits(bits);
            const uint32_t compareBits = getNumBits(cmpOps[1].opBits);
            const Alias*   alias       = cmpOps[0].reg == reg ? nullptr : find(cmpOps[0].reg);
            if (cmpOps[0].reg != reg && (!alias || alias->knownBits < chainBits))
                return false;
            outConstant = cmpOps[2].valueU64 & getBitsMask(cmpOps[1].opBits);
            if (compareBits == chainBits)
                return true;

            // A wider compare reads the zeros above the value, so the constant must have them too.
            return alias && alias->knownBits == chainBits && compareBits > chainBits && compareBits <= alias->zeroBits &&
                   outConstant <= getBitsMask(bits);
        }
    };

    // The constants of an equality chain as one word: bit `C - low` is set for each constant C.
    struct EqualityChainMask
    {
        uint64_t low  = UINT64_MAX;
        uint64_t high = 0;

        void add(const uint64_t constant)
        {
            low  = std::min(low, constant);
            high = std::max(high, constant);
        }

        // Constants under a word need no offset.
        bool fitsWord()
        {
            if (high < 64)
                low = 0;
            return high - low < 64;
        }

        uint64_t bitOf(const uint64_t constant) const
        {
            return 1ULL << (constant - low);
        }
    };

    // I = X [- LO]; cmp I, HI - LO, inserted before `beforeRef`. Returns I.
    MicroReg emitEqualityChainRangeCompare(MicroStorage& storage, MicroOperandStorage& operands, LazyVirtualIntRegs& nextVirtualIntRegs, const MicroInstrRef beforeRef, const EqualityChainValue& value, const EqualityChainMask& mask)
    {
        const uint32_t numBits = getNumBits(value.bits);
        MicroReg       index   = value.reg;
        if (mask.low)
        {
            index = nextVirtualIntRegs.take();
            MicroInstrOperand copyOps[3];
            copyOps[0].reg    = index;
            copyOps[1].reg    = value.reg;
            copyOps[2].opBits = value.bits;
            storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::LoadRegReg, copyOps);
            MicroInstrOperand subOps[4];
            subOps[0].reg     = index;
            subOps[1].opBits  = value.bits;
            subOps[2].microOp = MicroOp::Subtract;
            subOps[3].setImmediateValue(ApInt(mask.low, numBits));
            storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::OpBinaryRegImm, subOps);
        }

        MicroInstrOperand cmpOps[3];
        cmpOps[0].reg    = index;
        cmpOps[1].opBits = value.bits;
        cmpOps[2].setImmediateValue(ApInt(mask.high - mask.low, numBits));
        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::CmpRegImm, cmpOps);
        return index;
    }

    // M = MASK; R = M >> I, inserted before `beforeRef`. Returns R, whose low bit is the answer.
    // The shift leaves the mask alone, so a loop can keep it in a register.
    MicroReg emitEqualityChainTableShift(MicroStorage& storage, MicroOperandStorage& operands, LazyVirtualIntRegs& nextVirtualIntRegs, const MicroInstrRef beforeRef, const MicroReg index, const uint64_t bitMask)
    {
        const MicroReg    table  = nextVirtualIntRegs.take();
        const MicroReg    result = nextVirtualIntRegs.take();
        MicroInstrOperand tableOps[3];
        tableOps[0].reg    = table;
        tableOps[1].opBits = MicroOpBits::B64;
        tableOps[2].setImmediateValue(ApInt(bitMask, 64));
        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::LoadRegImm, tableOps);
        MicroInstrOperand shiftOps[5];
        shiftOps[0].reg     = result;
        shiftOps[1].reg     = table;
        shiftOps[2].reg     = index;
        shiftOps[3].opBits  = MicroOpBits::B64;
        shiftOps[4].microOp = MicroOp::ShiftRight;
        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::OpBinaryRegRegReg, shiftOps);
        return result;
    }

    // A chain of equality tests of one value against constants, as `c == ' '
    // or c == '\t' or c == '\n'` leaves it once its exits are threaded:
    //
    //     cmp X, C1; sete T1; D = T1; je .END        I = X [- LO]
    //     cmp X, C2; sete T2; D = T2; je .END        cmp I, HI - LO; setbe R
    //     ...                                  ->    M = MASK >> I
    //     cmp X, Cn; sete Tn; D = Tn                 R &= M
    //     .END:                                      D = R
    //
    // is one bit test when the constants span less than a word, as LLVM's
    // SimplifyBranchOnICmpChain and switch bit-test lowering produce. The
    // dual `c != C1 and c != C2 ...` (setne, the same exits) is its complement.
    bool convertEqualityChainsToBitTests(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache, RelocationRefCache& relocationCache)
    {
        using MicroOptimizationLimits::BranchSimplify::K_MAX_CHAIN;
        using MicroOptimizationLimits::BranchSimplify::K_MIN_CHAIN;

        if (!context.builder)
            return false;
        scanCache.ensureLayout(storage, operands);
        // Every chain has cmp/setcc links and conditional exits. Avoid the
        // richer reference scan when the current layout lacks one of them.
        if (!scanCache.scan.layout.hasImmediateCompare || !scanCache.scan.layout.hasSetCondition ||
            !scanCache.scan.layout.hasConditionalJump)
            return false;

        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        auto&                labelReferences = scanPtr->labelReferences;
        auto&                mentions        = scanPtr->mentions;

        bool                 changed = false;
        LazyVirtualIntRegs   nextVirtualIntRegs{context};
        LazyDefinitionCounts definitions;
        size_t               ordinal = 0;
        while (ordinal < layout.order.size())
        {
            const size_t start = ordinal++;
            if (start + 3 >= layout.order.size())
                continue;
            const MicroInstr* firstInst = storage.ptr(layout.order[start]);
            if (!firstInst || firstInst->op != MicroInstrOpcode::CmpRegImm)
                continue;

            // One link: cmp X, C; setcc T; D = T; then a je to the end or the end label itself.
            EqualityChainValue             value;
            EqualityChainMask              mask;
            MicroReg                       result;
            MicroCond                      setCond = MicroCond::Unconditional;
            uint32_t                       endId   = 0;
            bool                           hasEnd  = false;
            bool                           closed  = false;
            SmallVector<uint64_t, 8>       links;
            SmallVector<MicroInstrRef, 32> chainRefs;
            size_t                         bodyEnd = start;
            size_t                         at      = start;
            while (at + 3 < layout.order.size() && links.size() < K_MAX_CHAIN)
            {
                const MicroInstr* cmp  = storage.ptr(layout.order[at]);
                const MicroInstr* set  = storage.ptr(layout.order[at + 1]);
                const MicroInstr* copy = storage.ptr(layout.order[at + 2]);
                const MicroInstr* next = storage.ptr(layout.order[at + 3]);
                if (!links.empty() && cmp && value.tryAddCopy(storage, operands, definitions, *cmp))
                {
                    ++at;
                    continue;
                }
                if (!cmp || !set || !copy || !next || cmp->op != MicroInstrOpcode::CmpRegImm || set->op != MicroInstrOpcode::SetCondReg ||
                    copy->op != MicroInstrOpcode::LoadRegReg)
                    break;
                const MicroInstrOperand* cmpOps  = cmp->ops(operands);
                const MicroInstrOperand* setOps  = set->ops(operands);
                const MicroInstrOperand* copyOps = copy->ops(operands);
                if (links.empty())
                    value.start(storage, operands, layout, at);
                uint64_t constant = 0;
                if (!cmpOps[0].reg.isVirtualInt() || !value.tryGetConstant(constant, cmpOps) ||
                    (setOps[1].cpuCond != MicroCond::Equal && setOps[1].cpuCond != MicroCond::NotEqual) ||
                    !setOps[0].reg.isVirtualInt() || copyOps[1].reg != setOps[0].reg || copyOps[2].opBits != MicroOpBits::B8 ||
                    !copyOps[0].reg.isVirtualInt() || copyOps[0].reg == value.reg || value.find(copyOps[0].reg) ||
                    lookupCount(mentions, setOps[0].reg.index()) != 2)
                    break;
                if (links.empty())
                {
                    setCond = setOps[1].cpuCond;
                    result  = copyOps[0].reg;
                }
                else if (setOps[1].cpuCond != setCond || copyOps[0].reg != result)
                    break;

                links.push_back(constant);
                mask.add(constant);
                bodyEnd = at + 2;
                chainRefs.push_back(layout.order[at]);
                chainRefs.push_back(layout.order[at + 1]);
                chainRefs.push_back(layout.order[at + 2]);

                uint32_t labelId = 0;
                if (next->op == MicroInstrOpcode::JumpCond)
                {
                    const MicroInstrOperand* jumpOps = next->ops(operands);
                    if (jumpOps[0].cpuCond != MicroCond::Equal || !tryGetJumpTargetLabelId(labelId, *next, jumpOps) || (hasEnd && labelId != endId))
                        break;
                    endId   = labelId;
                    hasEnd  = true;
                    bodyEnd = at + 3;
                    chainRefs.push_back(layout.order[at + 3]);
                    at += 4;
                    continue;
                }
                if (next->op == MicroInstrOpcode::Label && tryGetLabelId(labelId, *next, next->ops(operands)) && hasEnd && labelId == endId)
                    closed = true;
                break;
            }
            if (!closed || links.size() < K_MIN_CHAIN || lookupCount(labelReferences, endId) != links.size() - 1)
                continue;

            if (relocationCache.get(context).contains(layout.order[bodyEnd + 1].get()))
                continue;

            if (!mask.fitsWord())
                continue;
            const MicroInstrRef lastRef = layout.order[bodyEnd];
            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, lastRef))
                continue;

            uint64_t bitMask = 0;
            for (const uint64_t constant : links)
                bitMask |= mask.bitOf(constant);

            const MicroInstrRef firstRef = layout.order[start];
            const MicroReg      index    = emitEqualityChainRangeCompare(storage, operands, nextVirtualIntRegs, firstRef, value, mask);
            const MicroReg      inRange  = nextVirtualIntRegs.take();
            MicroInstrOperand   setOps[2];
            setOps[0].reg     = inRange;
            setOps[1].cpuCond = MicroCond::BelowOrEqual;
            storage.insertDerivedBefore(operands, firstRef, MicroInstrOpcode::SetCondReg, setOps);

            const MicroReg    table = emitEqualityChainTableShift(storage, operands, nextVirtualIntRegs, firstRef, index, bitMask);
            MicroInstrOperand andOps[4];
            andOps[0].reg     = inRange;
            andOps[1].reg     = table;
            andOps[2].opBits  = MicroOpBits::B8;
            andOps[3].microOp = MicroOp::And;
            storage.insertDerivedBefore(operands, firstRef, MicroInstrOpcode::OpBinaryRegReg, andOps);
            if (setCond == MicroCond::NotEqual)
            {
                MicroInstrOperand flipOps[4];
                flipOps[0].reg     = inRange;
                flipOps[1].opBits  = MicroOpBits::B8;
                flipOps[2].microOp = MicroOp::Xor;
                flipOps[3].setImmediateValue(ApInt(1, 8));
                storage.insertDerivedBefore(operands, firstRef, MicroInstrOpcode::OpBinaryRegImm, flipOps);
            }
            MicroInstrOperand resultOps[3];
            resultOps[0].reg    = result;
            resultOps[1].reg    = inRange;
            resultOps[2].opBits = MicroOpBits::B8;
            storage.insertDerivedBefore(operands, firstRef, MicroInstrOpcode::LoadRegReg, resultOps);

            for (const MicroInstrRef ref : chainRefs)
                storage.erase(ref);
            changed = true;
            ordinal = bodyEnd + 1;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // The same chain once its exits reach the code they select, as an `if` or a
    // `switch` case over single constants leaves it:
    //
    //     cmp X, C1; je .T                          I = X [- LO]
    //     cmp X, C2; je .T                          cmp I, HI - LO; ja .F
    //     ...                                  ->   R = MASK >> I; R &= 1
    //     cmp X, Cn; jne .F                         cmp R, 0; je .F
    //   .T:                                       .T:
    //
    // The range test leaves first: most values of a scanner fall outside the
    // span and pay one compare. When the last link also jumps to .T, the code
    // after it is .F, which takes a label of its own.
    bool convertEqualityBranchesToBitTests(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache, RelocationRefCache& relocationCache)
    {
        using MicroOptimizationLimits::BranchSimplify::K_MAX_CHAIN;
        using MicroOptimizationLimits::BranchSimplify::K_MIN_CHAIN;

        if (!context.builder)
            return false;
        scanCache.ensureLayout(storage, operands);
        const ProgramLayout& layout = scanCache.scan.layout;
        if (!layout.hasImmediateCompare || !layout.hasConditionalJump)
            return false;

        const auto instAt = [&](const size_t ordinal) -> const MicroInstr* {
            return ordinal < layout.order.size() ? storage.ptr(layout.order[ordinal]) : nullptr;
        };

        // Labels at one address are one target.
        constexpr size_t K_NO_TARGET = std::numeric_limits<size_t>::max();
        const auto       targetOf    = [&](const uint32_t labelId) -> size_t {
            const auto* ordinal = layout.labelOrdinalById.find(labelId);
            if (!ordinal)
                return K_NO_TARGET;
            size_t first = *ordinal;
            while (first)
            {
                const MicroInstr* previous = instAt(first - 1);
                if (!previous || previous->op != MicroInstrOpcode::Label)
                    break;
                --first;
            }
            return first;
        };

        bool                 changed = false;
        LazyVirtualIntRegs   nextVirtualIntRegs{context};
        LazyDefinitionCounts definitions;
        for (size_t start = 0; start + 1 < layout.order.size(); ++start)
        {
            const MicroInstr* firstCmp = instAt(start);
            if (!firstCmp || firstCmp->op != MicroInstrOpcode::CmpRegImm || !firstCmp->ops(operands)[0].reg.isVirtualInt())
                continue;

            EqualityChainValue             value;
            EqualityChainMask              mask;
            SmallVector<uint64_t, 8>       constants;
            SmallVector<MicroInstrRef, 16> chainRefs;
            MicroInstrOperand              takenOps[3];
            size_t                         target         = K_NO_TARGET;
            size_t                         last           = start;
            bool                           exitsWhenOther = false;
            value.start(storage, operands, layout, start);
            for (size_t at = start; constants.size() < K_MAX_CHAIN;)
            {
                const MicroInstr* cmp = instAt(at);
                if (cmp && !constants.empty() && value.tryAddCopy(storage, operands, definitions, *cmp))
                {
                    ++at;
                    continue;
                }

                const MicroInstr* jump = instAt(at + 1);
                if (!cmp || !jump || cmp->op != MicroInstrOpcode::CmpRegImm || jump->op != MicroInstrOpcode::JumpCond)
                    break;
                const MicroInstrOperand* jumpOps  = jump->ops(operands);
                uint64_t                 constant = 0;
                uint32_t                 labelId  = 0;
                if (!value.tryGetConstant(constant, cmp->ops(operands)) || !tryGetJumpTargetLabelId(labelId, *jump, jumpOps))
                    break;

                const MicroCond cond    = jumpOps[0].cpuCond;
                const bool      onEqual = cond == MicroCond::Equal || cond == MicroCond::Zero;
                if (onEqual)
                {
                    const size_t linkTarget = targetOf(labelId);
                    if (linkTarget == K_NO_TARGET || (!constants.empty() && linkTarget != target))
                        break;
                    target = linkTarget;
                }
                else
                {
                    // The closing link leaves on any other value and falls into the target.
                    if ((cond != MicroCond::NotEqual && cond != MicroCond::NotZero) || constants.empty() || target != at + 2)
                        break;
                    exitsWhenOther = true;
                }

                std::copy_n(jumpOps, 3, takenOps);
                constants.push_back(constant);
                mask.add(constant);
                chainRefs.push_back(layout.order[at]);
                chainRefs.push_back(layout.order[at + 1]);
                last = at + 1;
                if (exitsWhenOther)
                    break;
                at += 2;
            }

            if (constants.size() < K_MIN_CHAIN || !mask.fitsWord() || last + 1 >= layout.order.size())
                continue;
            if (std::ranges::any_of(chainRefs, [&](const MicroInstrRef ref) { return relocationCache.get(context).contains(ref.get()); }))
                continue;
            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, layout.order[last]))
                continue;

            uint64_t bitMask = 0;
            for (const uint64_t constant : constants)
                bitMask |= mask.bitOf(constant);
            // A repeated constant makes the chain shorter than it looks.
            if (static_cast<uint32_t>(std::popcount(bitMask)) < K_MIN_CHAIN)
                continue;

            uint64_t otherLabelId = takenOps[2].valueU64;
            if (!exitsWhenOther)
            {
                otherLabelId = context.builder->createLabel().get();
                MicroInstrOperand labelOps[1];
                labelOps[0].valueU64 = otherLabelId;
                storage.insertDerivedBefore(operands, layout.order[last + 1], MicroInstrOpcode::Label, labelOps);
            }

            // The copies between the links stay ahead of the test: .F may read them.
            const MicroInstrRef insertRef = layout.order[last - 1];
            const MicroReg      index     = emitEqualityChainRangeCompare(storage, operands, nextVirtualIntRegs, insertRef, value, mask);
            MicroInstrOperand   rangeJumpOps[3];
            rangeJumpOps[0].cpuCond  = MicroCond::Above;
            rangeJumpOps[1].opBits   = takenOps[1].opBits;
            rangeJumpOps[2].valueU64 = otherLabelId;
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::JumpCond, rangeJumpOps);

            const MicroReg    table = emitEqualityChainTableShift(storage, operands, nextVirtualIntRegs, insertRef, index, bitMask);
            MicroInstrOperand andOps[4];
            andOps[0].reg     = table;
            andOps[1].opBits  = MicroOpBits::B32;
            andOps[2].microOp = MicroOp::And;
            andOps[3].setImmediateValue(ApInt(1, 32));
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::OpBinaryRegImm, andOps);
            MicroInstrOperand testOps[3];
            testOps[0].reg    = table;
            testOps[1].opBits = MicroOpBits::B32;
            testOps[2].setImmediateValue(ApInt(uint64_t{0}, 32));
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::CmpRegImm, testOps);
            takenOps[0].cpuCond = exitsWhenOther ? MicroCond::Equal : MicroCond::NotEqual;
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::JumpCond, takenOps);

            for (const MicroInstrRef ref : chainRefs)
                storage.erase(ref);
            changed = true;
            start   = last;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // A chain of byte tests joined by early exits, as `(c >= 'a' and c <= 'z')
    // or (c >= 'A' and c <= 'Z') or ...` leaves it once its ranges fold:
    //
    //     <B1> setcc T1; D = T1; jcc .END          <B1> setcc T1; D = T1
    //     <B2> setcc T2; D = T2; jcc .END    ->    <B2> setcc T2; D |= T2
    //     <B3> setcc T3; D = T3                    <B3> setcc T3; D |= T3
    //     .END:                                    .END:
    //
    // Each jcc tests the flags its setcc read, so it leaves exactly when that
    // byte is 1 and D is already the OR of the bytes so far. The links after
    // the first are a few register-only instructions that cannot fault and
    // whose results only the link reads, so running them on every path is
    // unobservable, and the branches go, as SimplifyCFG folds branches to a
    // common destination into one `or`.
    bool isPureChainInstruction(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::CmpRegImm:
            case MicroInstrOpcode::CmpRegReg:
                return true;
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadAddrRegMem:
                return ops[0].reg.isVirtualInt();
            case MicroInstrOpcode::OpBinaryRegImm:
                if (!ops[0].reg.isVirtualInt())
                    return false;
                return MicroPassHelpers::isFlagReuseSafeMicroOp(ops[2].microOp);
            default:
                return false;
        }
    }

    bool isChainCompare(const MicroInstr* inst)
    {
        return inst && (inst->op == MicroInstrOpcode::CmpRegImm || inst->op == MicroInstrOpcode::CmpRegReg);
    }

    bool convertOrChainsToBranchless(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache)
    {
        using MicroOptimizationLimits::BranchSimplify::K_MAX_BODY;
        using MicroOptimizationLimits::BranchSimplify::K_MAX_LINKS;

        if (!context.builder)
            return false;
        scanCache.ensureLayout(storage, operands);
        if (!scanCache.scan.layout.hasSetCondition || !scanCache.scan.layout.hasConditionalJump)
            return false;

        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        auto&                labelReferences = scanPtr->labelReferences;
        auto&                mentions        = scanPtr->mentions;

        struct Link
        {
            size_t merge   = 0;
            size_t jump    = 0;
            bool   hasJump = false;
        };

        const size_t count  = layout.order.size();
        const auto   instAt = [&](size_t index) -> const MicroInstr* {
            return index < count ? storage.ptr(layout.order[index]) : nullptr;
        };

        bool                                        changed = false;
        std::optional<CountTable>                   insideCounts;
        SmallVector<std::pair<size_t, MicroReg>, 8> insideDefs;
        for (size_t start = 1; start < count; ++start)
        {
            const MicroInstr* firstSet = instAt(start);
            if (!firstSet || firstSet->op != MicroInstrOpcode::SetCondReg || !isChainCompare(instAt(start - 1)))
                continue;

            MicroReg             result;
            uint32_t             endId  = 0;
            bool                 hasEnd = false;
            bool                 closed = false;
            SmallVector<Link, 4> links;
            size_t               at = start;
            while (links.size() < K_MAX_LINKS)
            {
                // The body of a later link, then the compare its setcc reads.
                size_t setAt = at;
                while (!links.empty() && setAt < count && setAt - at < K_MAX_BODY)
                {
                    const MicroInstr* inst = instAt(setAt);
                    if (!inst || inst->op == MicroInstrOpcode::SetCondReg || !isPureChainInstruction(*inst, inst->ops(operands)))
                        break;
                    ++setAt;
                }

                const MicroInstr* set  = instAt(setAt);
                const MicroInstr* copy = instAt(setAt + 1);
                if (!set || !copy || setAt == 0 || set->op != MicroInstrOpcode::SetCondReg || copy->op != MicroInstrOpcode::LoadRegReg ||
                    !isChainCompare(instAt(setAt - 1)) || (!links.empty() && setAt == at))
                    break;
                const MicroInstrOperand* setOps  = set->ops(operands);
                const MicroInstrOperand* copyOps = copy->ops(operands);
                if (!setOps[0].reg.isVirtualInt() || copyOps[1].reg != setOps[0].reg || copyOps[2].opBits != MicroOpBits::B8)
                    break;

                // T reaches D directly or through one more byte.
                Link   link;
                size_t next = setAt + 2;
                link.merge  = setAt + 1;
                if (links.empty())
                    result = copyOps[0].reg;
                if (!result.isVirtualInt())
                    break;
                if (copyOps[0].reg != result)
                {
                    const MicroInstr* second = instAt(next);
                    if (!second || second->op != MicroInstrOpcode::LoadRegReg)
                        break;
                    const MicroInstrOperand* secondOps = second->ops(operands);
                    if (secondOps[1].reg != copyOps[0].reg || secondOps[0].reg != result)
                        break;
                    link.merge = next++;
                }

                // What a later link defines, other than D, only that link reads.
                if (!links.empty())
                {
                    if (!insideCounts)
                        insideCounts.emplace();
                    auto& inside = *insideCounts;
                    inside.clear();
                    insideDefs.clear();
                    for (size_t index = at; index <= link.merge; ++index)
                    {
                        const MicroInstr*        instruction    = instAt(index);
                        const MicroInstrOperand* instructionOps = instruction->ops(operands);
                        if (!instructionOps)
                            continue;
                        if (!isChainCompare(instruction))
                            insideDefs.push_back({index, instructionOps[0].reg});
                        const auto modes = MicroInstr::info(instruction->op).resolvedRegModes(instructionOps);
                        for (size_t operand = 0; operand < modes.size(); ++operand)
                        {
                            if (modes[operand] != MicroInstrRegMode::None && instructionOps[operand].reg.isVirtualInt())
                                ++inside.getOrInsert(instructionOps[operand].reg.index());
                        }
                    }

                    bool local = lookupCount(inside, result.index()) == 1;
                    for (const auto& [index, defined] : insideDefs)
                    {
                        if (!local)
                            break;
                        if (defined == result && index == link.merge)
                            continue;
                        if (!defined.isVirtualInt() || defined == result || lookupCount(inside, defined.index()) != lookupCount(mentions, defined.index()))
                            local = false;
                    }
                    if (!local)
                        break;
                }

                const MicroInstr* exit    = instAt(next);
                uint32_t          labelId = 0;
                if (exit && exit->op == MicroInstrOpcode::JumpCond)
                {
                    const MicroInstrOperand* jumpOps = exit->ops(operands);
                    if (jumpOps[0].cpuCond != setOps[1].cpuCond || !tryGetJumpTargetLabelId(labelId, *exit, jumpOps) || (hasEnd && labelId != endId))
                        break;
                    endId        = labelId;
                    hasEnd       = true;
                    link.jump    = next;
                    link.hasJump = true;
                    links.push_back(link);
                    at = next + 1;
                    continue;
                }

                if (exit && exit->op == MicroInstrOpcode::Label && hasEnd && tryGetLabelId(labelId, *exit, exit->ops(operands)) && labelId == endId)
                {
                    links.push_back(link);
                    closed = true;
                }
                break;
            }

            if (!closed || links.size() < 2 || lookupCount(labelReferences, endId) != links.size() - 1)
                continue;

            // D leaves the chain as a byte, read once right after the join.
            const size_t      endAt  = links.back().merge + 1;
            const MicroInstr* reader = instAt(endAt + 1);
            if (!reader || lookupCount(mentions, result.index()) != links.size() + 1)
                continue;
            const MicroInstrOperand* readerOps = reader->ops(operands);

            const bool byteRead = (reader->op == MicroInstrOpcode::LoadZeroExtRegReg && readerOps[3].opBits == MicroOpBits::B8) ||
                                  (reader->op == MicroInstrOpcode::LoadRegReg && readerOps[2].opBits == MicroOpBits::B8);
            if (!byteRead || readerOps[1].reg != result || readerOps[0].reg == result)
                continue;

            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, layout.order[links.back().merge]))
                continue;

            for (size_t index = 0; index < links.size(); ++index)
            {
                const Link& link = links[index];
                if (index)
                {
                    const MicroInstrRef mergeRef = layout.order[link.merge];
                    MicroInstrOperand   orOps[4];
                    orOps[0].reg     = result;
                    orOps[1].reg     = storage.ptr(mergeRef)->ops(operands)[1].reg;
                    orOps[2].opBits  = MicroOpBits::B8;
                    orOps[3].microOp = MicroOp::Or;
                    storage.insertDerivedBefore(operands, mergeRef, MicroInstrOpcode::OpBinaryRegReg, orOps);
                    storage.erase(mergeRef);
                }
                if (link.hasJump)
                    storage.erase(layout.order[link.jump]);
            }

            changed = true;
            start   = endAt;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // `n == 3 or (n == 2 and alive)`: the `or` exits early on its first test,
    // and the right side opens on a test of the same register that the first
    // excludes.
    //
    //     cmp X, 3; sete T1; D = T1; je .END        cmp X, 3; sete T1; D = T1
    //     cmp X, 2; sete T2; E = T2; jne .J         cmp X, 2; sete T2; E = T1; jne .J
    //     <rhs, ending with E = ...>          ->    <rhs, ending with E = ...>
    //   .J: D = E                                 .J: D = E
    //   .END:                                     .END:
    //
    // Where the first test holds, the second fails, so the path it took to
    // .END now leaves through .J with E holding T1, which is 1 there; where it
    // fails, T1 is 0, the value T2 gave E on that edge. The rhs still runs
    // only when the second test holds, so a load or a call in it is never
    // speculated: the only added work is the second compare. One branch fewer
    // on data that picks between the two tests, as the cell rule of a Life
    // step does, is one source of mispredictions fewer; gcc and clang keep
    // both branches there.
    bool mergeExclusiveShortCircuitExits(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache)
    {
        using MicroOptimizationLimits::BranchSimplify::K_MAX_WALK;

        if (!context.builder)
            return false;
        scanCache.ensureLayout(storage, operands);
        if (!scanCache.scan.layout.hasSetCondition || !scanCache.scan.layout.hasConditionalJump || !scanCache.scan.layout.hasImmediateCompare)
            return false;

        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        const auto&          labelReferences = scanPtr->labelReferences;
        const auto&          mentions        = scanPtr->mentions;

        const size_t count  = layout.order.size();
        const auto   instAt = [&](size_t index) -> const MicroInstr* {
            return index < count ? storage.ptr(layout.order[index]) : nullptr;
        };

        // `cmp X, imm; setcc T; R = T` (a byte copy), starting at `at`.
        struct Link
        {
            MicroReg    tested;
            MicroOpBits bits = MicroOpBits::Zero;
            uint64_t    imm  = 0;
            MicroCond   cond = MicroCond::Unconditional;
            MicroReg    value;
            MicroReg    result;
        };
        const auto matchLink = [&](Link& out, const size_t at) {
            const MicroInstr* cmp  = instAt(at);
            const MicroInstr* set  = instAt(at + 1);
            const MicroInstr* copy = instAt(at + 2);
            if (!cmp || !set || !copy || cmp->op != MicroInstrOpcode::CmpRegImm || set->op != MicroInstrOpcode::SetCondReg ||
                copy->op != MicroInstrOpcode::LoadRegReg)
                return false;
            const MicroInstrOperand* cmpOps  = cmp->ops(operands);
            const MicroInstrOperand* setOps  = set->ops(operands);
            const MicroInstrOperand* copyOps = copy->ops(operands);
            if (!cmpOps[0].reg.isVirtualInt() || cmpOps[2].hasWideImmediateValue() || getNumBits(cmpOps[1].opBits) == 0)
                return false;
            if (!setOps[0].reg.isVirtualInt() || copyOps[1].reg != setOps[0].reg || copyOps[2].opBits != MicroOpBits::B8 || !copyOps[0].reg.isVirtualInt())
                return false;
            if (setOps[0].reg == cmpOps[0].reg || copyOps[0].reg == cmpOps[0].reg || copyOps[0].reg == setOps[0].reg)
                return false;
            out.tested = cmpOps[0].reg;
            out.bits   = cmpOps[1].opBits;
            out.imm    = cmpOps[2].valueU64;
            out.cond   = setOps[1].cpuCond;
            out.value  = setOps[0].reg;
            out.result = copyOps[0].reg;
            return true;
        };

        bool changed = false;
        for (size_t start = 0; start + 9 < count; ++start)
        {
            Link first;
            if (!matchLink(first, start))
                continue;

            // The early exit leaves on the first test, to the `or`'s end.
            const MicroInstr* exit  = instAt(start + 3);
            uint32_t          endId = 0;
            if (!exit || exit->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* exitOps = exit->ops(operands);
            if (exitOps[0].cpuCond != first.cond || !tryGetJumpTargetLabelId(endId, *exit, exitOps))
                continue;

            // The right side tests the same value and leaves when its test fails.
            Link second;
            if (!matchLink(second, start + 4) || second.tested != first.tested || second.bits != first.bits || second.value == first.value ||
                second.result == first.value || second.result == first.result)
                continue;
            const MicroInstr* skip   = instAt(start + 7);
            uint32_t          joinId = 0;
            MicroCond         failed = MicroCond::Unconditional;
            if (!skip || skip->op != MicroInstrOpcode::JumpCond || !MicroPassHelpers::invertCondition(failed, second.cond))
                continue;
            const MicroInstrOperand* skipOps = skip->ops(operands);
            if (skipOps[0].cpuCond != failed || !tryGetJumpTargetLabelId(joinId, *skip, skipOps) || joinId == endId ||
                lookupCount(labelReferences, joinId) != 1)
                continue;

            ValueIntervals firstTaken;
            ValueIntervals secondTaken;
            if (!tryGetTakenValues(firstTaken, first.cond, first.imm, first.bits) ||
                !tryGetTakenValues(secondTaken, second.cond, second.imm, second.bits) || doValuesMeet(firstTaken, secondTaken))
                continue;

            // The rhs runs straight to the join and ends by giving E its value;
            // E has no other reader than the join's copy into D.
            size_t at      = start + 8;
            bool   guarded = false;
            while (at < count && at - start < K_MAX_WALK)
            {
                const MicroInstr* inst = instAt(at);
                if (!inst || inst->op == MicroInstrOpcode::Label || MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::ConditionalJump) ||
                    inst->op == MicroInstrOpcode::JumpCond || inst->op == MicroInstrOpcode::JumpReg || inst->op == MicroInstrOpcode::Ret ||
                    inst->op == MicroInstrOpcode::Trap)
                    break;
                const MicroInstrOperand* instOps = nullptr;
                guarded |= inst->op != MicroInstrOpcode::SetCondReg && !isSpeculatableArmInstruction(*inst, operands, instOps);
                ++at;
            }
            // A rhs of register work alone is left to the branchless forms, which
            // drop both branches; this rewrite is for a rhs that must stay guarded.
            if (at == start + 8 || !guarded)
                continue;
            const MicroInstr* last    = instAt(at - 1);
            const MicroInstr* join    = instAt(at);
            const MicroInstr* merge   = instAt(at + 1);
            const MicroInstr* end     = instAt(at + 2);
            uint32_t          labelId = 0;
            if (!last || !join || !merge || !end || last->op != MicroInstrOpcode::LoadRegReg || join->op != MicroInstrOpcode::Label ||
                merge->op != MicroInstrOpcode::LoadRegReg || end->op != MicroInstrOpcode::Label)
                continue;
            const MicroInstrOperand* lastOps  = last->ops(operands);
            const MicroInstrOperand* mergeOps = merge->ops(operands);
            if (!tryGetLabelId(labelId, *join, join->ops(operands)) || labelId != joinId || !tryGetLabelId(labelId, *end, end->ops(operands)) ||
                labelId != endId)
                continue;
            if (lastOps[0].reg != second.result || lastOps[1].reg == second.result || lastOps[2].opBits != MicroOpBits::B8)
                continue;
            if (mergeOps[0].reg != first.result || mergeOps[1].reg != second.result || mergeOps[2].opBits != MicroOpBits::B8)
                continue;
            if (lookupCount(mentions, second.result.index()) != 3)
                continue;

            MicroInstrOperand* copyOps = storage.ptr(layout.order[start + 6])->ops(operands);
            copyOps[1].reg             = first.value;
            storage.erase(layout.order[start + 3]);
            changed = true;
            start   = at + 2;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // `x > y ? 1 : (x < y ? -1 : 0)`, the three-way sign, leaves a diamond
    // whose other arm negates the `x < y` byte:
    //
    //     cmp X, Y                            cmp X, Y
    //     jle .ELSE                           setg A
    //     D = 1                               setl B
    //     jmp .END                      ->    A -= B          (bytes)
    //   .ELSE:                                D = sext(A)
    //     cmp X, Y
    //     setl T; Z = zext(T); neg Z
    //     D = Z
    //   .END:
    //
    // LLVM matches the same pair of selects as `scmp` and lowers it to the two
    // setcc bytes. The unsigned form tests `jbe`, `seta` and `setb`. The
    // mirrored order, `x < y ? -1 : (x > y ? 1 : 0)`, branches with `jge`,
    // loads -1 and keeps the `x > y` byte without negating it.
    bool isSameCompare(const MicroInstr& left, const MicroInstrOperand* leftOps, const MicroInstr& right, const MicroInstrOperand* rightOps)
    {
        if (left.op != right.op || leftOps[0].reg != rightOps[0].reg || leftOps[1].opBits != rightOps[1].opBits)
            return false;
        if (left.op == MicroInstrOpcode::CmpRegReg)
            return leftOps[1].reg == rightOps[1].reg && leftOps[2].opBits == rightOps[2].opBits;
        return left.op == MicroInstrOpcode::CmpRegImm && !leftOps[2].hasWideImmediateValue() && !rightOps[2].hasWideImmediateValue() &&
               leftOps[2].valueU64 == rightOps[2].valueU64;
    }

    bool convertThreeWaySignDiamonds(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache, RelocationRefCache& relocationCache)
    {
        if (!context.builder)
            return false;
        scanCache.ensureLayout(storage, operands);
        if (!scanCache.scan.layout.hasSetCondition || !scanCache.scan.layout.hasConditionalJump)
            return false;

        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        auto&                labelReferences = scanPtr->labelReferences;
        auto&                mentions        = scanPtr->mentions;

        using MicroOptimizationLimits::BranchSimplify::K_MAX_SHAPE;
        const size_t count  = layout.order.size();
        const auto   instAt = [&](size_t index) -> const MicroInstr* {
            return index < count ? storage.ptr(layout.order[index]) : nullptr;
        };

        bool               changed = false;
        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (size_t at = 0; at + K_MAX_SHAPE - 1 <= count; ++at)
        {
            const MicroInstr* cmp    = instAt(at);
            const MicroInstr* branch = instAt(at + 1);
            if (!cmp || !branch || (cmp->op != MicroInstrOpcode::CmpRegReg && cmp->op != MicroInstrOpcode::CmpRegImm) ||
                branch->op != MicroInstrOpcode::JumpCond)
                continue;

            // `jle`/`jbe` leaves the 1 for the negated `x < y` byte; `jge`/`jae`
            // leaves the -1 for the `x > y` byte.
            const MicroInstrOperand* branchOps = branch->ops(operands);
            MicroCond                greater   = MicroCond::Unconditional;
            MicroCond                less      = MicroCond::Unconditional;
            bool                     negated   = true;
            switch (branchOps[0].cpuCond)
            {
                case MicroCond::LessOrEqual:
                    greater = MicroCond::Greater;
                    less    = MicroCond::Less;
                    break;
                case MicroCond::BelowOrEqual:
                    greater = MicroCond::Above;
                    less    = MicroCond::Below;
                    break;
                case MicroCond::GreaterOrEqual:
                    greater = MicroCond::Greater;
                    less    = MicroCond::Less;
                    negated = false;
                    break;
                case MicroCond::AboveOrEqual:
                    greater = MicroCond::Above;
                    less    = MicroCond::Below;
                    negated = false;
                    break;
                default:
                    continue;
            }
            const size_t shapeSize = negated ? K_MAX_SHAPE : K_MAX_SHAPE - 1;
            if (at + shapeSize > count)
                continue;

            const MicroInstr* one     = instAt(at + 2);
            const MicroInstr* skip    = instAt(at + 3);
            const MicroInstr* elseLbl = instAt(at + 4);
            const MicroInstr* again   = instAt(at + 5);
            const MicroInstr* set     = instAt(at + 6);
            const MicroInstr* extend  = instAt(at + 7);
            const MicroInstr* negate  = negated ? instAt(at + 8) : nullptr;
            const MicroInstr* merge   = instAt(at + shapeSize - 2);
            const MicroInstr* endLbl  = instAt(at + shapeSize - 1);
            if (!one || !skip || !elseLbl || elseLbl->op != MicroInstrOpcode::Label || !again || !set || !extend || (negated && !negate) || !merge ||
                !endLbl || endLbl->op != MicroInstrOpcode::Label)
                continue;
            if (one->op != MicroInstrOpcode::LoadRegImm || skip->op != MicroInstrOpcode::JumpCond || set->op != MicroInstrOpcode::SetCondReg ||
                extend->op != MicroInstrOpcode::LoadZeroExtRegReg || (negated && negate->op != MicroInstrOpcode::OpUnaryReg) ||
                merge->op != MicroInstrOpcode::LoadRegReg)
                continue;

            const MicroInstrOperand* cmpOps   = cmp->ops(operands);
            const MicroInstrOperand* oneOps   = one->ops(operands);
            const MicroInstrOperand* skipOps  = skip->ops(operands);
            const MicroInstrOperand* setOps   = set->ops(operands);
            const MicroInstrOperand* extOps   = extend->ops(operands);
            const MicroInstrOperand* mergeOps = merge->ops(operands);
            if (!isSameCompare(*cmp, cmpOps, *again, again->ops(operands)))
                continue;

            uint32_t elseId = 0;
            uint32_t endId  = 0;
            uint32_t label  = 0;
            if (!tryGetJumpTargetLabelId(elseId, *branch, branchOps) || skipOps[0].cpuCond != MicroCond::Unconditional ||
                !tryGetJumpTargetLabelId(endId, *skip, skipOps) || elseId == endId)
                continue;
            if (!tryGetLabelId(label, *elseLbl, elseLbl->ops(operands)) || label != elseId)
                continue;
            if (!tryGetLabelId(label, *endLbl, endLbl->ops(operands)) || label != endId)
                continue;
            if (lookupCount(labelReferences, elseId) != 1 || lookupCount(labelReferences, endId) != 1)
                continue;

            // D = 1 on one side and D = -zext(x < y) on the other, or D = -1 and
            // D = zext(x > y), at one width.
            const MicroReg    result = oneOps[0].reg;
            const MicroOpBits bits   = oneOps[1].opBits;
            const uint64_t    loaded = negated ? 1 : getBitsMask(bits);
            if (!result.isVirtualInt() || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || oneOps[2].hasWideImmediateValue() ||
                (oneOps[2].valueU64 & getBitsMask(bits)) != loaded)
                continue;
            const MicroReg flag  = setOps[0].reg;
            const MicroReg value = extOps[0].reg;
            if (setOps[1].cpuCond != (negated ? less : greater) || !flag.isVirtualInt() || !value.isVirtualInt() || extOps[1].reg != flag ||
                extOps[2].opBits != bits || extOps[3].opBits != MicroOpBits::B8)
                continue;
            if (negated)
            {
                const MicroInstrOperand* negOps = negate->ops(operands);
                if (negOps[0].reg != value || negOps[1].opBits != bits || negOps[2].microOp != MicroOp::Negate)
                    continue;
            }
            if (mergeOps[0].reg != result || mergeOps[1].reg != value || mergeOps[2].opBits != bits)
                continue;
            if (value == result || flag == result)
                continue;

            // The byte and its negation live in the arm alone.
            const uint32_t valueUses   = negated ? 3 : 2;
            const uint32_t flagInside  = flag == value ? valueUses + 2 : 2;
            const uint32_t valueInside = flag == value ? valueUses + 2 : valueUses;
            if (lookupCount(mentions, flag.index()) != flagInside || lookupCount(mentions, value.index()) != valueInside)
                continue;

            const auto& relocated     = relocationCache.get(context);
            const bool  hasRelocation = std::ranges::any_of(std::span(layout.order).subspan(at + 1, shapeSize - 1), [&](MicroInstrRef ref) { return relocated.contains(ref.get()); });
            if (hasRelocation || !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, layout.order[at + shapeSize - 2]))
                continue;

            const MicroInstrRef insertRef = layout.order[at + 1];
            const MicroReg      high      = nextVirtualIntRegs.take();
            const MicroReg      low       = nextVirtualIntRegs.take();

            MicroInstrOperand highOps[2];
            highOps[0].reg     = high;
            highOps[1].cpuCond = greater;
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::SetCondReg, highOps);
            MicroInstrOperand lowOps[2];
            lowOps[0].reg     = low;
            lowOps[1].cpuCond = less;
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::SetCondReg, lowOps);
            MicroInstrOperand subOps[4];
            subOps[0].reg     = high;
            subOps[1].reg     = low;
            subOps[2].opBits  = MicroOpBits::B8;
            subOps[3].microOp = MicroOp::Subtract;
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::OpBinaryRegReg, subOps);
            MicroInstrOperand signOps[4];
            signOps[0].reg    = result;
            signOps[1].reg    = high;
            signOps[2].opBits = bits;
            signOps[3].opBits = MicroOpBits::B8;
            storage.insertDerivedBefore(operands, insertRef, MicroInstrOpcode::LoadSignedExtRegReg, signOps);

            for (size_t index = at + 1; index < at + shapeSize; ++index)
                storage.erase(layout.order[index]);

            changed = true;
            at += shapeSize - 1;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // A switch that only picks a constant, as `switch k { case .A: return 1
    // case .B: return 4 ... default: return 16 }`, is a dispatch chain whose
    // targets each load one immediate into the same register:
    //
    //     cmp X, C0; je .L0                 I = X - LO
    //     cmp X, C1; je .L1                 cmp I, N - 1; cmova I, DEFAULT
    //     ...                               I *= W
    //     jmp .LD                     ->    T = PACKED >> I
    //   .L0: D = V0; ret                    T = low W bits of T
    //     ...                               D = T
    //   .LD: D = VD; ret                    ret
    //
    // LLVM's SwitchToLookupTable packs such a table into a register when its
    // entries fit (a bitmap table): one shift reads every value and the chain
    // of branches goes. An index past the cases is clamped to an entry that
    // holds the default, a hole or entry N, which also keeps the shift inside
    // the register. The cases may also join after their loads, the default
    // then being what D held before the chain.
    bool convertSwitchesToPackedTables(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache, RelocationRefCache& relocationCache)
    {
        using MicroOptimizationLimits::BranchSimplify::K_MAX_ENTRIES;
        using MicroOptimizationLimits::BranchSimplify::K_MAX_LOOKBACK;
        using MicroOptimizationLimits::BranchSimplify::K_MIN_CASES;

        if (!context.builder)
            return false;
        scanCache.ensureLayout(storage, operands);
        // Packed cases require an immediate compare followed by a conditional exit.
        if (!scanCache.scan.layout.hasImmediateCompare || !scanCache.scan.layout.hasConditionalJump)
            return false;

        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        auto&                labelReferences = scanPtr->labelReferences;

        const size_t count  = layout.order.size();
        const auto   instAt = [&](size_t index) -> const MicroInstr* {
            return index < count ? storage.ptr(layout.order[index]) : nullptr;
        };
        const auto unconditionalJumpOps = [&](const MicroInstr* inst) -> const MicroInstrOperand* {
            if (!inst || inst->op != MicroInstrOpcode::JumpCond)
                return nullptr;
            const MicroInstrOperand* ops = inst->ops(operands);
            return ops && ops[0].cpuCond == MicroCond::Unconditional ? ops : nullptr;
        };
        const auto isUnconditionalJump = [&](const MicroInstr* inst) {
            return unconditionalJumpOps(inst) != nullptr;
        };

        struct Arm
        {
            size_t   labelAt = 0;
            uint64_t value   = 0;
            bool     falls   = false;
        };

        struct TableScratch
        {
            CountTable      chainJumps;
            FlatKeyMap<Arm> arms;
        };

        bool                                           changed = false;
        LazyVirtualIntRegs                             nextVirtualIntRegs{context};
        std::optional<TableScratch>                    tableScratch;
        SmallVector<std::pair<uint64_t, uint32_t>, 16> cases;
        SmallVector<uint32_t, 16>                      chainJumpTargets;
        for (size_t start = 0; start < count; ++start)
        {
            // Candidate starts can overlap along a long compare chain. Reuse
            // any grown buffers instead of reallocating them for each suffix.
            cases.clear();
            chainJumpTargets.clear();
            const MicroInstr* first = instAt(start);
            if (!first || first->op != MicroInstrOpcode::CmpRegImm)
                continue;
            const MicroInstr* firstJump = instAt(start + 1);
            if (!firstJump || firstJump->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* firstOps = first->ops(operands);
            if (!firstOps)
                continue;
            const MicroReg    key     = firstOps[0].reg;
            const MicroOpBits keyBits = firstOps[1].opBits;
            if (!key.isVirtualInt())
                continue;

            // The chain: compares of the key, each taking its case on equality,
            // or a case range `cmp X, LO; jb .SKIP; cmp X, HI; jbe .L; .SKIP:`.
            size_t     at            = start;
            bool       fallsIntoCase = false;
            uint32_t   fallDefaultId = 0;
            uint64_t   low           = UINT64_MAX;
            uint64_t   high          = 0;
            const auto addCase       = [&](const uint64_t caseValue, const uint32_t labelId) {
                cases.push_back({caseValue, labelId});
                low  = std::min(low, caseValue);
                high = std::max(high, caseValue);
            };
            while (true)
            {
                const MicroInstr* cmp  = instAt(at);
                const MicroInstr* jump = instAt(at + 1);
                if (!cmp || !jump || cmp->op != MicroInstrOpcode::CmpRegImm || jump->op != MicroInstrOpcode::JumpCond)
                    break;
                const MicroInstrOperand* cmpOps  = at == start ? firstOps : cmp->ops(operands);
                const MicroInstrOperand* jumpOps = jump->ops(operands);
                uint32_t                 target  = 0;
                // The last case may leave for the default on inequality and fall
                // into its own arm.
                if (jumpOps[0].cpuCond == MicroCond::NotEqual)
                {
                    const MicroInstr* arm   = instAt(at + 2);
                    uint32_t          armId = 0;
                    if (cmpOps[0].reg != key || cmpOps[1].opBits != keyBits || cmpOps[2].hasWideImmediateValue() || !arm ||
                        arm->op != MicroInstrOpcode::Label || !tryGetLabelId(armId, *arm, arm->ops(operands)) ||
                        !tryGetJumpTargetLabelId(fallDefaultId, *jump, jumpOps))
                        break;
                    addCase(cmpOps[2].valueU64 & getBitsMask(keyBits), armId);
                    fallsIntoCase = true;
                    at += 1;
                    break;
                }
                if (jumpOps[0].cpuCond == MicroCond::Below)
                {
                    const MicroInstr* highCmp  = instAt(at + 2);
                    const MicroInstr* highJump = instAt(at + 3);
                    const MicroInstr* skip     = instAt(at + 4);
                    uint32_t          skipId   = 0;
                    uint32_t          placedId = 0;
                    if (!highCmp || !highJump || !skip || highCmp->op != MicroInstrOpcode::CmpRegImm || highJump->op != MicroInstrOpcode::JumpCond ||
                        !tryGetJumpTargetLabelId(skipId, *jump, jumpOps) || skip->op != MicroInstrOpcode::Label ||
                        !tryGetLabelId(placedId, *skip, skip->ops(operands)) || placedId != skipId ||
                        lookupCount(labelReferences, skipId) != 1)
                        break;
                    const MicroInstrOperand* highOps     = highCmp->ops(operands);
                    const MicroInstrOperand* highJumpOps = highJump->ops(operands);
                    if (cmpOps[0].reg != key || cmpOps[1].opBits != keyBits || cmpOps[2].hasWideImmediateValue() || highOps[0].reg != key ||
                        highOps[1].opBits != keyBits || highOps[2].hasWideImmediateValue() || highJumpOps[0].cpuCond != MicroCond::BelowOrEqual ||
                        !tryGetJumpTargetLabelId(target, *highJump, highJumpOps))
                        break;
                    const uint64_t rangeLow  = cmpOps[2].valueU64 & getBitsMask(keyBits);
                    const uint64_t rangeHigh = highOps[2].valueU64 & getBitsMask(keyBits);
                    if (rangeHigh < rangeLow || rangeHigh - rangeLow >= K_MAX_ENTRIES)
                        break;
                    for (uint64_t caseValue = rangeLow; caseValue <= rangeHigh; ++caseValue)
                        addCase(caseValue, target);
                    chainJumpTargets.push_back(target);
                    at += 5;
                    continue;
                }
                if (cmpOps[0].reg != key || cmpOps[1].opBits != keyBits || cmpOps[2].hasWideImmediateValue() || jumpOps[0].cpuCond != MicroCond::Equal ||
                    !tryGetJumpTargetLabelId(target, *jump, jumpOps))
                    break;
                addCase(cmpOps[2].valueU64 & getBitsMask(keyBits), target);
                chainJumpTargets.push_back(target);
                at += 2;
            }
            if (cases.size() < K_MIN_CASES)
                continue;

            const size_t      tailAt    = at;
            const MicroInstr* tail      = instAt(tailAt);
            uint32_t          defaultId = fallDefaultId;
            if (!fallsIntoCase)
            {
                const MicroInstrOperand* tailOps = tail && tail->op == MicroInstrOpcode::JumpCond ? tail->ops(operands) : nullptr;
                if (!tailOps || tailOps[0].cpuCond != MicroCond::Unconditional || !tryGetJumpTargetLabelId(defaultId, *tail, tailOps))
                    continue;
            }

            if (!tableScratch)
                tableScratch.emplace();
            auto& chainJumps = tableScratch->chainJumps;
            auto& arms       = tableScratch->arms;
            chainJumps.clear();
            for (const uint32_t target : chainJumpTargets)
                ++chainJumps.getOrInsert(target);

            // Every case loads one immediate into the same register, then
            // returns, or joins at one label.
            MicroReg    result;
            MicroOpBits resultBits = MicroOpBits::Zero;
            bool        returns    = false;
            bool        joins      = false;
            uint32_t    endId      = 0;
            const auto  matchArm   = [&](uint32_t labelId, Arm& arm) {
                const auto* found = layout.labelOrdinalById.find(labelId);
                if (!found || *found == 0)
                    return false;
                const size_t      labelAt    = *found;
                const MicroInstr* before     = instAt(labelAt - 1);
                const MicroInstr* load       = instAt(labelAt + 1);
                const MicroInstr* exit       = instAt(labelAt + 2);
                const bool        fallenInto = fallsIntoCase && labelAt == tailAt + 1;
                if (!before || !load || !exit || (!fallenInto && before->op != MicroInstrOpcode::Ret && !isUnconditionalJump(before)))
                    return false;
                if (load->op != MicroInstrOpcode::LoadRegImm || (labelAt >= start && labelAt <= tailAt))
                    return false;
                const MicroInstrOperand* loadOps = load->ops(operands);
                if (loadOps[2].hasWideImmediateValue() || !loadOps[0].reg.isAnyInt() || loadOps[0].reg == key)
                    return false;
                if (!result.isValid())
                {
                    result     = loadOps[0].reg;
                    resultBits = loadOps[1].opBits;
                }
                else if (loadOps[0].reg != result || loadOps[1].opBits != resultBits)
                    return false;
                const auto& relocated = relocationCache.get(context);
                if (relocated.contains(layout.order[labelAt + 1].get()) || relocated.contains(layout.order[labelAt + 2].get()))
                    return false;

                arm.labelAt = labelAt;
                arm.value   = loadOps[2].valueU64 & getBitsMask(resultBits);
                arm.falls   = false;
                if (exit->op == MicroInstrOpcode::Ret)
                {
                    returns = true;
                    return !joins;
                }

                uint32_t exitId = 0;
                if (const MicroInstrOperand* jumpOps = unconditionalJumpOps(exit))
                {
                    if (!tryGetJumpTargetLabelId(exitId, *exit, jumpOps))
                        return false;
                }
                else if (exit->op == MicroInstrOpcode::Label && tryGetLabelId(exitId, *exit, exit->ops(operands)))
                    arm.falls = true;
                else
                    return false;
                if (returns || (joins && exitId != endId))
                    return false;
                joins = true;
                endId = exitId;
                return true;
            };

            arms.clear();
            bool valid = true;
            for (const auto& [caseValue, labelId] : cases)
            {
                if (arms.find(labelId))
                    continue;
                Arm arm;
                if (!matchArm(labelId, arm) || lookupCount(labelReferences, labelId) != lookupCount(chainJumps, labelId))
                {
                    valid = false;
                    break;
                }
                arms.emplace(labelId, arm);
            }
            if (!valid || arms.find(defaultId))
                continue;

            // The default: its own constant arm, or what D held before the chain
            // when the chain's last jump goes straight to the join.
            uint64_t defaultValue = 0;
            Arm      defaultArm;
            bool     defaultIsArm = false;
            if (joins && defaultId == endId)
            {
                bool found = false;
                for (size_t back = 1; back <= K_MAX_LOOKBACK && back <= start && !found; ++back)
                {
                    const MicroInstr* inst = instAt(start - back);
                    if (!inst)
                        break;
                    const MicroInstrFlags flags = MicroInstr::info(inst->op).flags;
                    if (inst->op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                        flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                        break;
                    const MicroInstrOperand* ops = nullptr;
                    if (inst->op == MicroInstrOpcode::LoadRegImm)
                    {
                        ops = inst->ops(operands);
                        if (ops && ops[0].reg == result && ops[1].opBits == resultBits && !ops[2].hasWideImmediateValue())
                        {
                            defaultValue = ops[2].valueU64 & getBitsMask(resultBits);
                            found        = true;
                            break;
                        }
                    }
                    bool touches = false;
                    if (!ops)
                        ops = inst->ops(operands);
                    if (ops)
                    {
                        const auto modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
                        for (size_t operand = 0; operand < modes.size(); ++operand)
                        {
                            if (modes[operand] != MicroInstrRegMode::None && ops[operand].reg == result)
                            {
                                touches = true;
                                break;
                            }
                        }
                    }
                    if (touches)
                        break;
                }
                if (!found)
                    continue;
            }
            else
            {
                if (!matchArm(defaultId, defaultArm) || lookupCount(labelReferences, defaultId) != 1)
                    continue;
                defaultValue = defaultArm.value;
                defaultIsArm = true;
            }
            if (!result.isValid() || (!returns && !joins))
                continue;
            if (joins && !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, layout.order[tailAt]))
                continue;

            // The table: a hole holds the default already, else entry N does,
            // and the entries must fit a register.
            // The span first: the keys may cover the whole word.
            if (high - low >= K_MAX_ENTRIES)
                continue;
            const uint64_t entries = high - low + 1;

            SmallVector<uint64_t, 64> table;
            SmallVector<uint8_t, 64>  isSet;
            table.resize(entries + 1, defaultValue);
            isSet.resize(entries + 1, 0);
            for (const auto& [caseValue, labelId] : cases)
            {
                const uint64_t index = caseValue - low;
                if (isSet[index])
                    continue;
                const Arm* arm = arms.find(labelId);
                SWC_ASSERT(arm != nullptr);
                table[index] = arm->value;
                isSet[index] = 1;
            }

            uint64_t clampIndex = entries;
            for (uint64_t index = 0; index < entries; ++index)
            {
                if (!isSet[index])
                {
                    clampIndex = index;
                    table.resize(entries);
                    break;
                }
            }

            const uint32_t resultWidth   = getNumBits(resultBits);
            uint32_t       unsignedWidth = 1;
            uint32_t       signedWidth   = 1;
            for (const uint64_t entry : table)
            {
                const int64_t signedEntry = static_cast<int64_t>(entry << (64 - resultWidth)) >> (64 - resultWidth);
                unsignedWidth             = std::max(unsignedWidth, static_cast<uint32_t>(64 - std::countl_zero(entry | 1)));
                const uint64_t magnitude  = signedEntry < 0 ? ~static_cast<uint64_t>(signedEntry) : static_cast<uint64_t>(signedEntry);
                signedWidth               = std::max(signedWidth, static_cast<uint32_t>(65 - std::countl_zero(magnitude)));
            }
            const bool     isSigned = signedWidth < unsignedWidth;
            const uint32_t width    = isSigned ? signedWidth : unsignedWidth;

            // Wider than a flag, the entries go to a constant table read at the
            // index, as LLVM's SwitchToLookupTable does once they do not fit a
            // register: an address and one load, against a scaled shift, a
            // 64-bit immediate and an extraction for the packed form.
            const uint32_t entryBytes  = width <= 8 ? 1 : width <= 16 ? 2
                                                      : width <= 32   ? 4
                                                                      : 8;
            const bool     memoryTable = width > 1 && entryBytes * 8 <= resultWidth && table.size() <= MicroOptimizationLimits::BranchSimplify::K_MAX_MEMORY_TABLE_ENTRIES && context.taskContext && context.taskContext->hasCompiler();
            if (!memoryTable && (width >= resultWidth || static_cast<uint64_t>(width) * table.size() > 64))
                continue;

            uint64_t packed = 0;
            if (!memoryTable)
            {
                for (size_t index = 0; index < table.size(); ++index)
                    packed |= (table[index] & ((1ULL << width) - 1)) << (index * width);
            }

            // Emit before the chain, then drop the chain and its arms.
            const MicroInstrRef anchor    = layout.order[start];
            const MicroOpBits   indexBits = keyBits == MicroOpBits::B64 ? MicroOpBits::B64 : MicroOpBits::B32;
            const MicroReg      index     = nextVirtualIntRegs.take();
            const MicroReg      clamp     = nextVirtualIntRegs.take();
            const MicroReg      bits      = nextVirtualIntRegs.take();
            const auto          insert    = [&](MicroInstrOpcode op, std::span<const MicroInstrOperand> ops) {
                storage.insertDerivedBefore(operands, anchor, op, ops);
            };

            if (keyBits == MicroOpBits::B8 || keyBits == MicroOpBits::B16)
            {
                MicroInstrOperand ops[4];
                ops[0].reg    = index;
                ops[1].reg    = key;
                ops[2].opBits = MicroOpBits::B32;
                ops[3].opBits = keyBits;
                insert(MicroInstrOpcode::LoadZeroExtRegReg, ops);
            }
            else
            {
                MicroInstrOperand ops[3];
                ops[0].reg    = index;
                ops[1].reg    = key;
                ops[2].opBits = indexBits;
                insert(MicroInstrOpcode::LoadRegReg, ops);
            }
            if (low)
            {
                MicroInstrOperand ops[4];
                ops[0].reg     = index;
                ops[1].opBits  = indexBits;
                ops[2].microOp = MicroOp::Subtract;
                ops[3].setImmediateValue(ApInt(low, getNumBits(indexBits)));
                insert(MicroInstrOpcode::OpBinaryRegImm, ops);
            }
            {
                MicroInstrOperand loadOps[3];
                loadOps[0].reg    = clamp;
                loadOps[1].opBits = indexBits;
                loadOps[2].setImmediateValue(ApInt(clampIndex, getNumBits(indexBits)));
                insert(MicroInstrOpcode::LoadRegImm, loadOps);
                MicroInstrOperand cmpOps[3];
                cmpOps[0].reg    = index;
                cmpOps[1].opBits = indexBits;
                cmpOps[2].setImmediateValue(ApInt(entries - 1, getNumBits(indexBits)));
                insert(MicroInstrOpcode::CmpRegImm, cmpOps);
                MicroInstrOperand moveOps[4];
                moveOps[0].reg     = index;
                moveOps[1].reg     = clamp;
                moveOps[2].cpuCond = MicroCond::Above;
                moveOps[3].opBits  = indexBits;
                insert(MicroInstrOpcode::LoadCondRegReg, moveOps);
            }
            if (memoryTable)
            {
                // Eight-byte slots: the JIT copies whole slots into its
                // constant island.
                std::string payload((table.size() * entryBytes + 7) & ~size_t{7}, '\0');
                for (size_t entry = 0; entry < table.size(); ++entry)
                    std::memcpy(payload.data() + entry * entryBytes, &table[entry], entryBytes);
                DataSegmentRef         segmentRef;
                const std::string_view stored = context.taskContext->cstMgr().addPayloadBuffer(payload, &segmentRef);

                const MicroReg    tableReg = nextVirtualIntRegs.take();
                MicroInstrOperand addressOps[3];
                addressOps[0].reg              = tableReg;
                addressOps[1].opBits           = MicroOpBits::B64;
                addressOps[2].valueU64         = reinterpret_cast<uint64_t>(stored.data());
                const MicroInstrRef addressRef = storage.insertDerivedBefore(operands, anchor, MicroInstrOpcode::LoadRegPtrReloc, addressOps);

                MicroRelocation relocation;
                relocation.kind           = MicroRelocation::Kind::ConstantAddress;
                relocation.instructionRef = addressRef;
                relocation.targetAddress  = reinterpret_cast<uint64_t>(stored.data());
                relocation.constantShard  = segmentRef.shardIndex;
                relocation.constantOffset = segmentRef.offset;
                context.builder->addRelocation(relocation);

                const MicroOpBits entryBits = entryBytes == 1 ? MicroOpBits::B8 : entryBytes == 2 ? MicroOpBits::B16
                                                                              : entryBytes == 4   ? MicroOpBits::B32
                                                                                                  : MicroOpBits::B64;
                MicroInstrOperand loadOps[7];
                loadOps[0].reg      = bits;
                loadOps[1].reg      = tableReg;
                loadOps[2].reg      = index;
                loadOps[5].valueU64 = entryBytes;
                loadOps[6].valueU64 = 0;
                // Loaded at the result's width, at least a dword: a narrower
                // entry extends into it, and a dword write clears the rest.
                const MicroOpBits loadBits = resultWidth >= 32 ? resultBits : MicroOpBits::B32;
                if (entryBits == loadBits || (!isSigned && entryBits == MicroOpBits::B32))
                {
                    loadOps[3].opBits = entryBits;
                    loadOps[4].opBits = MicroOpBits::B64;
                    insert(MicroInstrOpcode::LoadAmcRegMem, loadOps);
                }
                else
                {
                    loadOps[3].opBits = isSigned ? loadBits : MicroOpBits::B32;
                    loadOps[4].opBits = entryBits;
                    insert(isSigned ? MicroInstrOpcode::LoadSignedExtAmcRegMem : MicroInstrOpcode::LoadZeroExtAmcRegMem, loadOps);
                }
            }
            if (!memoryTable && width > 1)
            {
                MicroInstrOperand ops[4];
                ops[0].reg    = index;
                ops[1].opBits = indexBits;
                if (std::has_single_bit(width))
                {
                    ops[2].microOp = MicroOp::ShiftLeft;
                    ops[3].setImmediateValue(ApInt(std::countr_zero(width), getNumBits(indexBits)));
                }
                else
                {
                    ops[2].microOp = MicroOp::MultiplySigned;
                    ops[3].setImmediateValue(ApInt(width, getNumBits(indexBits)));
                }
                insert(MicroInstrOpcode::OpBinaryRegImm, ops);
            }
            if (!memoryTable)
            {
                MicroInstrOperand loadOps[3];
                loadOps[0].reg    = bits;
                loadOps[1].opBits = MicroOpBits::B64;
                loadOps[2].setImmediateValue(ApInt(packed, 64));
                insert(MicroInstrOpcode::LoadRegImm, loadOps);
                MicroInstrOperand shiftOps[4];
                shiftOps[0].reg     = bits;
                shiftOps[1].reg     = index;
                shiftOps[2].opBits  = MicroOpBits::B64;
                shiftOps[3].microOp = MicroOp::ShiftRight;
                insert(MicroInstrOpcode::OpBinaryRegReg, shiftOps);
            }
            if (memoryTable)
            {
            }
            else if (isSigned && (width == 8 || width == 16 || width == 32))
            {
                MicroInstrOperand ops[4];
                ops[0].reg    = bits;
                ops[1].reg    = bits;
                ops[2].opBits = MicroOpBits::B64;
                ops[3].opBits = width == 8 ? MicroOpBits::B8 : width == 16 ? MicroOpBits::B16
                                                                           : MicroOpBits::B32;
                insert(MicroInstrOpcode::LoadSignedExtRegReg, ops);
            }
            else if (isSigned)
            {
                for (const MicroOp op : {MicroOp::ShiftLeft, MicroOp::ShiftArithmeticRight})
                {
                    MicroInstrOperand ops[4];
                    ops[0].reg     = bits;
                    ops[1].opBits  = MicroOpBits::B64;
                    ops[2].microOp = op;
                    ops[3].setImmediateValue(ApInt(64 - width, 64));
                    insert(MicroInstrOpcode::OpBinaryRegImm, ops);
                }
            }
            else
            {
                MicroInstrOperand ops[4];
                ops[0].reg     = bits;
                ops[1].opBits  = MicroOpBits::B64;
                ops[2].microOp = MicroOp::And;
                ops[3].setImmediateValue(ApInt((1ULL << width) - 1, 64));
                insert(MicroInstrOpcode::OpBinaryRegImm, ops);
            }
            {
                MicroInstrOperand ops[3];
                ops[0].reg    = result;
                ops[1].reg    = bits;
                ops[2].opBits = resultBits;
                insert(MicroInstrOpcode::LoadRegReg, ops);
            }
            // The chain's last jump leaves for the join; returning arms return here.
            if (returns)
            {
                storage.insertDerivedBefore(operands, anchor, MicroInstrOpcode::Ret, std::span<const MicroInstrOperand>{});
                storage.erase(layout.order[tailAt]);
            }
            else
            {
                MicroInstrOperand* tailOps = storage.ptr(layout.order[tailAt])->ops(operands);
                tailOps[0].cpuCond         = MicroCond::Unconditional;
                tailOps[2].valueU64        = endId;
            }

            for (size_t chainAt = start; chainAt < tailAt; ++chainAt)
                storage.erase(layout.order[chainAt]);

            const auto eraseArm = [&](const Arm& arm) {
                storage.erase(layout.order[arm.labelAt]);
                storage.erase(layout.order[arm.labelAt + 1]);
                if (!arm.falls)
                    storage.erase(layout.order[arm.labelAt + 2]);
            };
            // Case targets can repeat. Reuse the jump-count table, whose
            // validation work is complete, to erase each mapped arm once.
            chainJumps.clear();
            for (const auto& [caseValue, labelId] : cases)
            {
                uint32_t& seen = chainJumps.getOrInsert(labelId);
                if (seen)
                    continue;
                seen           = 1;
                const Arm* arm = arms.find(labelId);
                SWC_ASSERT(arm != nullptr);
                eraseArm(*arm);
            }
            if (defaultIsArm)
                eraseArm(defaultArm);

            changed = true;
            break;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // A range test lowered as two exits to the same label:
    //
    //     cmp  X, LO                      T = X
    //     jb   .Lout                      T -= LO
    //     cmp  X, HI              ->      cmp  T, HI - LO
    //     ja   .Lout                      ja   .Lout            ; unsigned
    //
    // `c >= '0' and c <= '9'` in a scanner lowers to this. It is LLVM's
    // range-check fold (InstCombine's foldAndOrOfICmpsUsingRanges): X lies in
    // [LO, HI] exactly when X - LO, wrapped, is at most HI - LO. The signed
    // pair (jl, jg) folds the same way once LO <= HI as signed values. Either
    // exit may come first. The flags the exits leave differ afterwards, so no
    // successor may read them.
    bool isRangeExitPair(bool& outSigned, const MicroCond lowExit, const MicroCond highExit)
    {
        if (lowExit == MicroCond::Below && highExit == MicroCond::Above)
        {
            outSigned = false;
            return true;
        }

        if (lowExit == MicroCond::Less && highExit == MicroCond::Greater)
        {
            outSigned = true;
            return true;
        }

        return false;
    }

    bool foldRangeChecks(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context)
    {
        if (!context.builder)
            return false;

        struct RangeCheck
        {
            MicroInstrRef firstCmpRef  = MicroInstrRef::invalid();
            MicroInstrRef firstJumpRef = MicroInstrRef::invalid();
            MicroInstrRef lastCmpRef   = MicroInstrRef::invalid();
            MicroInstrRef lastJumpRef  = MicroInstrRef::invalid();
            MicroReg      value;
            MicroOpBits   bits  = MicroOpBits::Zero;
            uint64_t      low   = 0;
            uint64_t      range = 0;
        };

        SmallVector<RangeCheck>   checks;
        std::optional<FlatKeySet> used;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            auto firstJumpIt = it;
            if (++firstJumpIt == endIt)
                continue;
            auto lastCmpIt = firstJumpIt;
            if (++lastCmpIt == endIt)
                continue;
            auto lastJumpIt = lastCmpIt;
            if (++lastJumpIt == endIt)
                continue;

            RangeCheck check;
            check.firstCmpRef  = it.current;
            check.firstJumpRef = firstJumpIt.current;
            check.lastCmpRef   = lastCmpIt.current;
            check.lastJumpRef  = lastJumpIt.current;

            const MicroInstr* firstCmp  = &*it;
            const MicroInstr* firstJump = &*firstJumpIt;
            const MicroInstr* lastCmp   = &*lastCmpIt;
            const MicroInstr* lastJump  = &*lastJumpIt;
            if (firstCmp->op != MicroInstrOpcode::CmpRegImm || lastCmp->op != MicroInstrOpcode::CmpRegImm ||
                firstJump->op != MicroInstrOpcode::JumpCond || lastJump->op != MicroInstrOpcode::JumpCond)
                continue;
            if (used && used->contains(check.firstCmpRef.get()))
                continue;

            const MicroInstrOperand* firstCmpOps  = firstCmp->ops(operands);
            const MicroInstrOperand* lastCmpOps   = lastCmp->ops(operands);
            const MicroInstrOperand* firstJumpOps = firstJump->ops(operands);
            const MicroInstrOperand* lastJumpOps  = lastJump->ops(operands);
            uint32_t                 firstTarget  = 0;
            uint32_t                 lastTarget   = 0;
            if (!tryGetJumpTargetLabelId(firstTarget, *firstJump, firstJumpOps) || !tryGetJumpTargetLabelId(lastTarget, *lastJump, lastJumpOps) || firstTarget != lastTarget)
                continue;

            check.value = firstCmpOps[0].reg;
            check.bits  = firstCmpOps[1].opBits;
            if (!check.value.isVirtualInt() || lastCmpOps[0].reg != check.value || lastCmpOps[1].opBits != check.bits)
                continue;
            if (firstCmpOps[2].hasWideImmediateValue() || lastCmpOps[2].hasWideImmediateValue())
                continue;
            if (firstJumpOps[1].opBits != lastJumpOps[1].opBits)
                continue;

            const uint64_t mask     = getBitsMask(check.bits);
            uint64_t       low      = firstCmpOps[2].valueU64 & mask;
            uint64_t       high     = lastCmpOps[2].valueU64 & mask;
            MicroCond      lowExit  = firstJumpOps[0].cpuCond;
            MicroCond      highExit = lastJumpOps[0].cpuCond;
            bool           isSigned = false;
            if (!isRangeExitPair(isSigned, lowExit, highExit))
            {
                if (!isRangeExitPair(isSigned, highExit, lowExit))
                    continue;
                std::swap(low, high);
            }

            // An empty range would fold to a test that always passes.
            if (isSigned)
            {
                const uint32_t numBits = getNumBits(check.bits);
                const int64_t  lowS    = static_cast<int64_t>(low << (64 - numBits)) >> (64 - numBits);
                const int64_t  highS   = static_cast<int64_t>(high << (64 - numBits)) >> (64 - numBits);
                if (lowS > highS)
                    continue;
            }
            else if (low > high)
                continue;

            if (context.builder && !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, check.lastJumpRef))
                continue;

            check.low   = low;
            check.range = (high - low) & mask;
            if (!used)
                used.emplace();
            used->insert(check.lastCmpRef.get());
            checks.push_back(check);
        }

        if (checks.empty())
            return false;

        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (const RangeCheck& check : checks)
        {
            const MicroReg offset = nextVirtualIntRegs.take();

            MicroInstrOperand copyOps[3];
            copyOps[0].reg    = offset;
            copyOps[1].reg    = check.value;
            copyOps[2].opBits = check.bits;
            storage.insertDerivedBefore(operands, check.firstCmpRef, MicroInstrOpcode::LoadRegReg, copyOps);

            MicroInstrOperand subOps[4];
            subOps[0].reg     = offset;
            subOps[1].opBits  = check.bits;
            subOps[2].microOp = MicroOp::Subtract;
            subOps[3].setImmediateValue(ApInt(check.low, getNumBits(check.bits)));
            storage.insertDerivedBefore(operands, check.firstCmpRef, MicroInstrOpcode::OpBinaryRegImm, subOps);

            MicroInstrOperand* lastCmpOps = storage.ptr(check.lastCmpRef)->ops(operands);
            lastCmpOps[0].reg             = offset;
            lastCmpOps[2].setImmediateValue(ApInt(check.range, getNumBits(check.bits)));
            storage.ptr(check.lastJumpRef)->ops(operands)[0].cpuCond = MicroCond::Above;

            storage.erase(check.firstCmpRef);
            storage.erase(check.firstJumpRef);
        }

        context.builder->invalidateControlFlowGraph();
        return true;
    }

    // A short-circuit `and`/`or` whose result is kept as a value:
    //
    //     cmp    X1                      cmp    X1
    //     setcc1 A                       setcc1 A
    //     B = A                          B = A
    //     j(~cc1) .L        ; and        cmp    X2
    //     cmp    X2                ->    setcc2 D
    //     setcc2 D                       [zext D]
    //     [zext D]                       B &= D            ; B |= D for `or`
    //     B = D                        .L:
    //   .L:
    //
    // On the skipping edge B holds A, which the branch pins to 0 for `and` (1
    // for `or`), so B is A op D on both paths once the second compare runs
    // unconditionally - the `and i1` LLVM makes of two branches to a common
    // destination. The second compare is a register compare: it cannot fault.
    // The flags leave through the join changed, so they must be dead there,
    // and D may not be read anywhere else.
    // `x >= LO and x <= HI` kept as a value: both sides bound the same value,
    // so the right side becomes the whole test - x - LO compared unsigned
    // against HI - LO (foldRangeChecks' fold) - and B simply takes it. The left
    // side stays for the dead-code pass: B's first byte is overwritten.
    struct RangeMerge
    {
        MicroInstrRef leftCmpRef  = MicroInstrRef::invalid();
        MicroInstrRef rightCmpRef = MicroInstrRef::invalid();
        MicroInstrRef rightSetRef = MicroInstrRef::invalid();
        MicroCond     leftCond    = MicroCond::Unconditional;
    };

    bool tryFoldRangeMerge(MicroStorage& storage, MicroOperandStorage& operands, const RangeMerge& merge, uint32_t& nextVirtualIntRegIndex)
    {
        const MicroInstr* leftCmp  = merge.leftCmpRef.isValid() ? storage.ptr(merge.leftCmpRef) : nullptr;
        const MicroInstr* rightCmp = storage.ptr(merge.rightCmpRef);
        const MicroInstr* rightSet = storage.ptr(merge.rightSetRef);
        if (!leftCmp || leftCmp->op != MicroInstrOpcode::CmpRegImm || rightCmp->op != MicroInstrOpcode::CmpRegImm)
            return false;

        const MicroInstrOperand* leftOps  = leftCmp->ops(operands);
        MicroInstrOperand*       rightOps = rightCmp->ops(operands);
        const MicroReg           value    = leftOps[0].reg;
        const MicroOpBits        bits     = leftOps[1].opBits;
        if (!value.isVirtualInt() || rightOps[0].reg != value || rightOps[1].opBits != bits)
            return false;
        if (leftOps[2].hasWideImmediateValue() || rightOps[2].hasWideImmediateValue())
            return false;

        const uint64_t  mask      = getBitsMask(bits);
        uint64_t        low       = leftOps[2].valueU64 & mask;
        uint64_t        high      = rightOps[2].valueU64 & mask;
        const MicroCond rightCond = rightSet->ops(operands)[1].cpuCond;
        bool            isSigned  = false;
        if (merge.leftCond == MicroCond::AboveOrEqual && rightCond == MicroCond::BelowOrEqual)
            isSigned = false;
        else if (merge.leftCond == MicroCond::GreaterOrEqual && rightCond == MicroCond::LessOrEqual)
            isSigned = true;
        else if (merge.leftCond == MicroCond::BelowOrEqual && rightCond == MicroCond::AboveOrEqual)
            std::swap(low, high);
        else if (merge.leftCond == MicroCond::LessOrEqual && rightCond == MicroCond::GreaterOrEqual)
        {
            isSigned = true;
            std::swap(low, high);
        }
        else
            return false;

        if (isSigned)
        {
            const uint32_t numBits = getNumBits(bits);
            const int64_t  lowS    = static_cast<int64_t>(low << (64 - numBits)) >> (64 - numBits);
            const int64_t  highS   = static_cast<int64_t>(high << (64 - numBits)) >> (64 - numBits);
            if (lowS > highS)
                return false;
        }
        else if (low > high)
            return false;

        const MicroReg offset = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);

        MicroInstrOperand copyOps[3];
        copyOps[0].reg    = offset;
        copyOps[1].reg    = value;
        copyOps[2].opBits = bits;
        storage.insertDerivedBefore(operands, merge.rightCmpRef, MicroInstrOpcode::LoadRegReg, copyOps);

        MicroInstrOperand subOps[4];
        subOps[0].reg     = offset;
        subOps[1].opBits  = bits;
        subOps[2].microOp = MicroOp::Subtract;
        subOps[3].setImmediateValue(ApInt(low, getNumBits(bits)));
        storage.insertDerivedBefore(operands, merge.rightCmpRef, MicroInstrOpcode::OpBinaryRegImm, subOps);

        rightOps        = storage.ptr(merge.rightCmpRef)->ops(operands);
        rightOps[0].reg = offset;
        rightOps[2].setImmediateValue(ApInt((high - low) & mask, getNumBits(bits)));
        storage.ptr(merge.rightSetRef)->ops(operands)[1].cpuCond = MicroCond::BelowOrEqual;
        return true;
    }

    // A short-circuit RHS may compare a cell that the LHS already read. Keep
    // that first value in a register so the RHS becomes a pure comparison and
    // the regular boolean combiner can safely remove the branch:
    //
    //     cmp [address], X            value = [address]
    //     setcc A                     cmp value, X
    //     B = A                       setcc A
    //     jcc .Ljoin          ->      B = A
    //     cmp [address], K            cmp value, K
    //     setcc C                     setcc C
    //     B = C                       B = C
    //
    // The first comparison already performs the load on every path. No write
    // or call may separate it from the repeated comparison.
    bool forwardRepeatedMemoryCompareInShortCircuit(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, RelocationRefCache& relocationCache, const BranchScanCache& scanCache)
    {
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::JumpCond)
                continue;

            MicroStorage::Iterator copyIt = it;
            --copyIt;
            if (!copyIt.current.isValid() || copyIt->op != MicroInstrOpcode::LoadRegReg)
                continue;
            MicroStorage::Iterator setIt = copyIt;
            --setIt;
            if (!setIt.current.isValid() || setIt->op != MicroInstrOpcode::SetCondReg)
                continue;
            const MicroInstr*      set       = &*setIt;
            MicroStorage::Iterator leftCmpIt = setIt;
            --leftCmpIt;
            if (!leftCmpIt.current.isValid() ||
                (leftCmpIt->op != MicroInstrOpcode::CmpAmcReg && leftCmpIt->op != MicroInstrOpcode::CmpAmcImm))
                continue;
            const MicroInstrRef leftCmpRef = leftCmpIt.current;
            const MicroInstr*   leftCmp    = &*leftCmpIt;

            MicroStorage::Iterator rightCmpIt = it;
            ++rightCmpIt;
            if (!rightCmpIt.current.isValid() || rightCmpIt->op != MicroInstrOpcode::CmpAmcImm)
                continue;
            const MicroInstrRef rightCmpRef = rightCmpIt.current;
            const MicroInstr*   rightCmp    = &*rightCmpIt;

            const auto& relocated = relocationCache.get(context);
            if (relocated.contains(it.current.get()) || relocated.contains(leftCmpRef.get()) || relocated.contains(rightCmpRef.get()))
                continue;

            const MicroInstrOperand* leftOps  = leftCmp->ops(operands);
            const MicroInstrOperand* rightOps = rightCmp->ops(operands);
            if (!leftOps || !rightOps)
                continue;
            const uint32_t leftBitsIndex = leftCmp->op == MicroInstrOpcode::CmpAmcReg ? 4 : 2;
            const uint32_t leftMulIndex  = leftCmp->op == MicroInstrOpcode::CmpAmcReg ? 5 : 4;
            const uint32_t leftAddIndex  = leftCmp->op == MicroInstrOpcode::CmpAmcReg ? 6 : 5;
            if (leftOps[0].reg != rightOps[0].reg || leftOps[1].reg != rightOps[1].reg ||
                leftOps[leftBitsIndex].opBits != rightOps[2].opBits || leftOps[3].opBits != rightOps[3].opBits ||
                leftOps[leftMulIndex].valueU64 != rightOps[4].valueU64 || leftOps[leftAddIndex].valueU64 != rightOps[5].valueU64)
                continue;

            bool                   safe      = true;
            MicroStorage::Iterator betweenIt = leftCmpIt;
            ++betweenIt;
            for (; betweenIt.current.isValid() && betweenIt.current != rightCmpRef; ++betweenIt)
            {
                const MicroInstr&    between = *betweenIt;
                const MicroInstrDef& info    = MicroInstr::info(between.op);
                if (info.flags.has(MicroInstrFlagsE::WritesMemory) || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    definesEitherRegister(between, operands, context.encoder, leftOps[0].reg, leftOps[1].reg))
                {
                    safe = false;
                    break;
                }
            }
            if (!safe)
                continue;

            const bool               leftHasRegister = leftCmp->op == MicroInstrOpcode::CmpAmcReg;
            MicroInstrRef            sourceLoadRef   = MicroInstrRef::invalid();
            const MicroInstrOperand* sourceLoadOps   = nullptr;
            MicroCond                swappedSetCond  = MicroCond::Unconditional;
            MicroCond                swappedJumpCond = MicroCond::Unconditional;
            if (leftHasRegister)
            {
                sourceLoadRef                = storage.findPreviousInstructionRef(leftCmpRef);
                const MicroInstr* sourceLoad = storage.ptr(sourceLoadRef);
                sourceLoadOps                = sourceLoad && sourceLoad->op == MicroInstrOpcode::LoadAmcRegMem ? sourceLoad->ops(operands) : nullptr;
                if (!sourceLoadOps || relocated.contains(sourceLoadRef.get()) || sourceLoadOps[0].reg != leftOps[2].reg ||
                    sourceLoadOps[3].opBits != leftOps[leftBitsIndex].opBits)
                    continue;

                const uint32_t* cachedSourceMentions = nullptr;
                if (sourceLoadOps[0].reg.isVirtualInt() && scanCache.built && !scanCache.scan.hiddenJump)
                    cachedSourceMentions = scanCache.scan.mentions.find(sourceLoadOps[0].reg.index());

                uint32_t sourceMentions = cachedSourceMentions ? *cachedSourceMentions : 0;
                if (!cachedSourceMentions)
                {
                    for (MicroInstr& inst : storage.view())
                    {
                        const MicroInstrOperand* instOps = inst.ops(operands);
                        if (!instOps)
                            continue;
                        const auto modes = MicroInstr::info(inst.op).resolvedRegModes(instOps);
                        for (size_t operand = 0; operand < modes.size(); ++operand)
                        {
                            if (modes[operand] != MicroInstrRegMode::None && instOps[operand].reg == sourceLoadOps[0].reg)
                                ++sourceMentions;
                        }
                    }
                }
                const MicroInstrOperand* setOps  = set->ops(operands);
                const MicroInstrOperand* jumpOps = it->ops(operands);
                if (sourceMentions != 2 || !setOps || !jumpOps ||
                    !MicroPassHelpers::swapCompareCondition(swappedSetCond, setOps[1].cpuCond) ||
                    !MicroPassHelpers::swapCompareCondition(swappedJumpCond, jumpOps[0].cpuCond))
                    continue;
            }

            const MicroReg    value = MicroReg::virtualIntReg(MicroPassHelpers::computeNextVirtualIntRegIndex(context));
            MicroInstrOperand loadOps[7];
            loadOps[0].reg = value;
            loadOps[1]     = leftOps[0];
            loadOps[2]     = leftOps[1];
            loadOps[3]     = leftOps[leftBitsIndex];
            loadOps[4]     = leftOps[3];
            loadOps[5]     = leftOps[leftMulIndex];
            loadOps[6]     = leftOps[leftAddIndex];

            MicroInstrOperand leftRegOps[7];
            leftRegOps[0].reg = value;
            if (leftHasRegister)
            {
                leftRegOps[0]     = sourceLoadOps[1];
                leftRegOps[1]     = sourceLoadOps[2];
                leftRegOps[2].reg = value;
                leftRegOps[3]     = sourceLoadOps[4];
                leftRegOps[4]     = sourceLoadOps[3];
                leftRegOps[5]     = sourceLoadOps[5];
                leftRegOps[6]     = sourceLoadOps[6];
            }
            else
            {
                leftRegOps[1] = leftOps[leftBitsIndex];
                leftRegOps[2] = leftOps[6];
            }

            MicroInstrOperand rightRegOps[3];
            rightRegOps[0].reg = value;
            rightRegOps[1]     = rightOps[2];
            rightRegOps[2]     = rightOps[6];

            if (leftHasRegister)
            {
                set->ops(operands)[1].cpuCond = swappedSetCond;
                it->ops(operands)[0].cpuCond  = swappedJumpCond;
            }
            storage.insertDerivedBefore(operands, leftHasRegister ? sourceLoadRef : leftCmpRef, MicroInstrOpcode::LoadAmcRegMem, loadOps);
            storage.insertDerivedBefore(operands, leftCmpRef, leftHasRegister ? MicroInstrOpcode::CmpAmcReg : MicroInstrOpcode::CmpRegImm,
                                        std::span<const MicroInstrOperand>(leftRegOps, leftHasRegister ? 7 : 3));
            storage.insertDerivedBefore(operands, rightCmpRef, MicroInstrOpcode::CmpRegImm, rightRegOps);
            if (leftHasRegister)
                storage.erase(sourceLoadRef);
            storage.erase(leftCmpRef);
            storage.erase(rightCmpRef);
            return true;
        }

        return false;
    }

    bool convertShortCircuitBooleans(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, const BranchScanCache& scanCache)
    {
        if (!context.builder)
            return false;

        struct Candidate
        {
            MicroInstrRef jumpRef  = MicroInstrRef::invalid();
            MicroInstrRef mergeRef = MicroInstrRef::invalid();
            MicroReg      result;
            MicroReg      rhs;
            MicroOp       op          = MicroOp::And;
            uint32_t      mentions    = 2;
            MicroInstrRef leftCmpRef  = MicroInstrRef::invalid();
            MicroInstrRef rightCmpRef = MicroInstrRef::invalid();
            MicroInstrRef rightSetRef = MicroInstrRef::invalid();
            MicroCond     leftCond    = MicroCond::Unconditional;
            MicroReg      skippedDecrement;
            MicroReg      skippedMask;
        };

        // The skipped part and the join are consecutive instructions, so a table dispatch can
        // enter only at the join, which keeps its label; only a jump that names no label stops it.
        SmallVector<Candidate> candidates;
        if (scanCache.built && scanCache.scan.hiddenJump)
            return false;
        const bool hasCurrentBranchScan = scanCache.built;
        if (!hasCurrentBranchScan)
        {
            for (const MicroInstr& inst : storage.view())
            {
                if (inst.op == MicroInstrOpcode::JumpReg && inst.numOperands < 2)
                    return false;
            }
        }

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrRef      jumpRef = it.current;
            const MicroInstrOperand* jumpOps = it->ops(operands);
            uint32_t                 joinId  = 0;
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional || !tryGetJumpTargetLabelId(joinId, *it, jumpOps))
                continue;

            // Before the jump: the copy of A into B, then the setcc of the
            // flags the jump reads.
            auto previousIt = it;
            --previousIt;
            if (!previousIt.current.isValid() || previousIt->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstr*        copy    = &*previousIt;
            const MicroInstrOperand* copyOps = copy->ops(operands);
            if (copyOps[2].opBits != MicroOpBits::B8 || !copyOps[0].reg.isVirtualInt())
                continue;
            --previousIt;
            if (!previousIt.current.isValid() || previousIt->op != MicroInstrOpcode::SetCondReg)
                continue;
            const MicroInstr*        set    = &*previousIt;
            const MicroInstrOperand* setOps = set->ops(operands);
            if (!setOps || setOps[0].reg != copyOps[1].reg)
                continue;

            const MicroCond leftCond = setOps[1].cpuCond;
            MicroCond       inverted = MicroCond::Unconditional;
            if (!MicroPassHelpers::invertCondition(inverted, leftCond))
                continue;
            Candidate candidate;
            if (jumpOps[0].cpuCond == inverted)
                candidate.op = MicroOp::And;
            else if (jumpOps[0].cpuCond == leftCond)
                candidate.op = MicroOp::Or;
            else
                continue;
            candidate.jumpRef  = jumpRef;
            candidate.result   = copyOps[0].reg;
            candidate.leftCond = leftCond;
            --previousIt;
            candidate.leftCmpRef = previousIt.current;

            // The skipped part: a register compare, its setcc, an optional
            // widening of that byte, the copy into B, then the join.
            auto patternIt = it;
            ++patternIt;
            MicroInstrRef     ref  = patternIt.current;
            const MicroInstr* inst = ref.isValid() ? &*patternIt : nullptr;
            if (inst && inst->op != MicroInstrOpcode::CmpRegReg && inst->op != MicroInstrOpcode::CmpRegImm)
            {
                // The one profitable pure RHS currently admitted here is the
                // canonical clear-lowest-bit test. Its two temporaries are
                // checked for outside mentions below before speculation.
                if (inst->op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const MicroInstrOperand* decrementCopy = inst->ops(operands);
                if (!decrementCopy || (decrementCopy[2].opBits != MicroOpBits::B32 && decrementCopy[2].opBits != MicroOpBits::B64))
                    continue;
                const MicroOpBits bits     = decrementCopy[2].opBits;
                const MicroReg    source   = decrementCopy[1].reg;
                candidate.skippedDecrement = decrementCopy[0].reg;

                ++patternIt;
                ref                                = patternIt.current;
                inst                               = ref.isValid() ? &*patternIt : nullptr;
                const MicroInstrOperand* decrement = inst && inst->op == MicroInstrOpcode::OpBinaryRegImm ? inst->ops(operands) : nullptr;
                if (!decrement || decrement[0].reg != candidate.skippedDecrement || decrement[1].opBits != bits ||
                    decrement[2].microOp != MicroOp::Subtract || decrement[3].hasWideImmediateValue() || decrement[3].valueU64 != 1)
                    continue;

                ++patternIt;
                ref                               = patternIt.current;
                inst                              = ref.isValid() ? &*patternIt : nullptr;
                const MicroInstrOperand* maskCopy = inst && inst->op == MicroInstrOpcode::LoadRegReg ? inst->ops(operands) : nullptr;
                if (!maskCopy || maskCopy[1].reg != source || maskCopy[2].opBits != bits)
                    continue;
                candidate.skippedMask = maskCopy[0].reg;

                ++patternIt;
                ref                           = patternIt.current;
                inst                          = ref.isValid() ? &*patternIt : nullptr;
                const MicroInstrOperand* mask = inst && inst->op == MicroInstrOpcode::OpBinaryRegReg ? inst->ops(operands) : nullptr;
                if (!mask || mask[0].reg != candidate.skippedMask || mask[1].reg != candidate.skippedDecrement ||
                    mask[2].opBits != bits || mask[3].microOp != MicroOp::And)
                    continue;

                ++patternIt;
                ref                              = patternIt.current;
                inst                             = ref.isValid() ? &*patternIt : nullptr;
                const MicroInstrOperand* compare = inst && inst->op == MicroInstrOpcode::CmpRegImm ? inst->ops(operands) : nullptr;
                if (!compare || compare[0].reg != candidate.skippedMask || compare[1].opBits != bits ||
                    compare[2].hasWideImmediateValue() || compare[2].valueU64 != 0)
                    continue;
            }
            if (!inst || (inst->op != MicroInstrOpcode::CmpRegReg && inst->op != MicroInstrOpcode::CmpRegImm))
                continue;
            const MicroInstrOperand* cmpOps = inst->ops(operands);
            if (cmpOps[0].reg == candidate.result || (inst->op == MicroInstrOpcode::CmpRegReg && cmpOps[1].reg == candidate.result))
                continue;
            candidate.rightCmpRef = ref;

            ++patternIt;
            ref  = patternIt.current;
            inst = ref.isValid() ? &*patternIt : nullptr;
            if (!inst || inst->op != MicroInstrOpcode::SetCondReg)
                continue;
            candidate.rhs         = inst->ops(operands)[0].reg;
            candidate.rightSetRef = ref;
            if (!candidate.rhs.isVirtualInt() || candidate.rhs == candidate.result)
                continue;

            ++patternIt;
            ref  = patternIt.current;
            inst = ref.isValid() ? &*patternIt : nullptr;
            if (inst && inst->op == MicroInstrOpcode::LoadZeroExtRegReg)
            {
                const MicroInstrOperand* extOps = inst->ops(operands);
                if (extOps[0].reg != candidate.rhs || extOps[1].reg != candidate.rhs)
                    continue;
                candidate.mentions += 2;
                ++patternIt;
                ref  = patternIt.current;
                inst = ref.isValid() ? &*patternIt : nullptr;
            }

            if (!inst || inst->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrOperand* mergeOps = inst->ops(operands);
            if (mergeOps[0].reg != candidate.result || mergeOps[1].reg != candidate.rhs || mergeOps[2].opBits != MicroOpBits::B8)
                continue;
            candidate.mergeRef = ref;

            ++patternIt;
            const MicroInstrRef labelRef = patternIt.current;
            const MicroInstr*   label    = labelRef.isValid() ? &*patternIt : nullptr;
            uint32_t            labelId  = 0;
            if (!label || label->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(labelId, *label, label->ops(operands)) || labelId != joinId)
                continue;
            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, candidate.mergeRef))
                continue;

            candidates.push_back(candidate);
        }

        if (candidates.empty())
            return false;

        // D is a byte the skipped part made for B alone: nothing else may read
        // it, or running that part on the other path would be observable.
        std::optional<RetainedCountTable> localMentions;
        const auto*                       mentions = &scanCache.scan.mentions;
        if (!hasCurrentBranchScan)
        {
            auto& counts = localMentions.emplace();
            mentions     = &counts;
            for (const Candidate& candidate : candidates)
            {
                counts.getOrInsert(candidate.rhs.index()) = 0;
                if (candidate.skippedDecrement.isValid())
                {
                    counts.getOrInsert(candidate.skippedDecrement.index()) = 0;
                    counts.getOrInsert(candidate.skippedMask.index())      = 0;
                }
            }
            for (const MicroInstr& inst : storage.view())
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (!ops)
                    continue;
                const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] == MicroInstrRegMode::None || !ops[i].reg.isVirtualInt())
                        continue;
                    uint32_t* found = counts.find(ops[i].reg.index());
                    if (found)
                        ++*found;
                }
            }
        }
        const auto mentionCount = [&](const MicroReg reg) {
            const uint32_t* count = mentions->find(reg.index());
            return count ? *count : 0u;
        };

        bool               changed = false;
        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (const Candidate& candidate : candidates)
        {
            // The setcc, the optional self-widening and the merge only.
            if (mentionCount(candidate.rhs) != candidate.mentions)
                continue;
            if (candidate.skippedDecrement.isValid() &&
                (mentionCount(candidate.skippedDecrement) != 3 || mentionCount(candidate.skippedMask) != 3))
                continue;

            const RangeMerge range{.leftCmpRef = candidate.leftCmpRef, .rightCmpRef = candidate.rightCmpRef, .rightSetRef = candidate.rightSetRef, .leftCond = candidate.leftCond};
            if (candidate.op == MicroOp::And && tryFoldRangeMerge(storage, operands, range, nextVirtualIntRegs.index()))
            {
                storage.erase(candidate.jumpRef);
                changed = true;
                continue;
            }

            MicroInstrOperand mergeOps[4];
            mergeOps[0].reg     = candidate.result;
            mergeOps[1].reg     = candidate.rhs;
            mergeOps[2].opBits  = MicroOpBits::B8;
            mergeOps[3].microOp = candidate.op;
            storage.insertDerivedBefore(operands, candidate.mergeRef, MicroInstrOpcode::OpBinaryRegReg, mergeOps);
            storage.erase(candidate.mergeRef);
            storage.erase(candidate.jumpRef);
            changed = true;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // The same range test once the short-circuit is already a byte AND: the
    // bounds were not yet immediates when the branch went away, so the fold
    // happens on the straight-line form.
    //
    //     cmp    X, LO                   cmp    X, LO           ; left for DCE
    //     setge  A                       setge  A
    //     B = A                          B = A
    //     cmp    X, HI             ->    T = X; T -= LO
    //     setle  D                       cmp    T, HI - LO
    //     [zext  D]                      setbe  D
    //     B &= D                         [zext D]
    //                                    B = D
    bool foldRangeAnds(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, const BranchScanCache& scanCache)
    {
        if (!context.builder)
            return false;

        struct Candidate
        {
            MicroInstrRef andRef = MicroInstrRef::invalid();
            MicroReg      rhs;
            uint32_t      mentions = 2;
            RangeMerge    range;
        };

        SmallVector<Candidate> candidates;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::OpBinaryRegReg)
                continue;
            const MicroInstrOperand* andOps = it->ops(operands);
            if (!andOps || andOps[3].microOp != MicroOp::And || andOps[2].opBits != MicroOpBits::B8)
                continue;

            Candidate candidate;
            candidate.andRef      = it.current;
            candidate.rhs         = andOps[1].reg;
            const MicroReg result = andOps[0].reg;
            if (!candidate.rhs.isVirtualInt() || !result.isVirtualInt() || candidate.rhs == result)
                continue;

            auto walker = MicroStorage::Iterator{&storage, it.current};
            --walker;
            MicroInstrRef     ref  = walker.current;
            const MicroInstr* inst = ref.isValid() ? &*walker : nullptr;
            if (inst && inst->op == MicroInstrOpcode::LoadZeroExtRegReg)
            {
                const MicroInstrOperand* extOps = inst->ops(operands);
                if (extOps[0].reg != candidate.rhs || extOps[1].reg != candidate.rhs)
                    continue;
                candidate.mentions += 2;
                --walker;
                ref  = walker.current;
                inst = ref.isValid() ? &*walker : nullptr;
            }
            if (!inst || inst->op != MicroInstrOpcode::SetCondReg || inst->ops(operands)[0].reg != candidate.rhs)
                continue;
            candidate.range.rightSetRef = ref;

            --walker;
            ref  = walker.current;
            inst = ref.isValid() ? &*walker : nullptr;
            if (!inst || inst->op != MicroInstrOpcode::CmpRegImm)
                continue;
            candidate.range.rightCmpRef = ref;

            --walker;
            ref  = walker.current;
            inst = ref.isValid() ? &*walker : nullptr;
            if (!inst || inst->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrOperand* copyOps = inst->ops(operands);
            if (copyOps[0].reg != result || copyOps[2].opBits != MicroOpBits::B8)
                continue;

            --walker;
            ref  = walker.current;
            inst = ref.isValid() ? &*walker : nullptr;
            if (!inst || inst->op != MicroInstrOpcode::SetCondReg || inst->ops(operands)[0].reg != copyOps[1].reg)
                continue;
            candidate.range.leftCond = inst->ops(operands)[1].cpuCond;
            --walker;
            candidate.range.leftCmpRef = walker.current;

            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, candidate.andRef))
                continue;
            candidates.push_back(candidate);
        }

        if (candidates.empty())
            return false;

        std::optional<RetainedCountTable> localMentions;
        const bool                        hasCurrentBranchScan = scanCache.built && !scanCache.scan.hiddenJump;
        const auto*                       mentions             = &scanCache.scan.mentions;
        if (!hasCurrentBranchScan)
        {
            auto& counts = localMentions.emplace();
            mentions     = &counts;
            for (const Candidate& candidate : candidates)
                counts.getOrInsert(candidate.rhs.index()) = 0;
            for (const MicroInstr& inst : storage.view())
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (!ops)
                    continue;
                const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] == MicroInstrRegMode::None || !ops[i].reg.isVirtualInt())
                        continue;
                    uint32_t* found = counts.find(ops[i].reg.index());
                    if (found)
                        ++*found;
                }
            }
        }
        const auto mentionCount = [&](const MicroReg reg) {
            const uint32_t* count = mentions->find(reg.index());
            return count ? *count : 0u;
        };

        bool               changed = false;
        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (const Candidate& candidate : candidates)
        {
            if (mentionCount(candidate.rhs) != candidate.mentions)
                continue;
            if (!tryFoldRangeMerge(storage, operands, candidate.range, nextVirtualIntRegs.index()))
                continue;

            MicroInstrOperand* andOps = storage.ptr(candidate.andRef)->ops(operands);
            MicroInstrOperand  copyOps[3];
            copyOps[0].reg    = andOps[0].reg;
            copyOps[1].reg    = candidate.rhs;
            copyOps[2].opBits = MicroOpBits::B8;
            storage.insertDerivedBefore(operands, candidate.andRef, MicroInstrOpcode::LoadRegReg, copyOps);
            storage.erase(candidate.andRef);
            changed = true;
        }

        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // A byte multiply is lowered through the implicit accumulator, so the
    // generic diamond conversion cannot join two multiplied arms with a byte
    // conditional move. Select the varying operand while it is still a
    // virtual register and keep one multiply:
    //
    //     if CC: R = A * C       T = B
    //     else:  R = A * B   ->  T = C if CC
    //                            R = A * T
    bool factorByteMultiplyDiamond(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, JumpLabelReferenceCache& labelCache)
    {
        if (!context.builder)
            return false;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* branchOps  = it->ops(operands);
            uint32_t                 armLabelId = 0;
            if (!branchOps || branchOps[0].cpuCond == MicroCond::Unconditional ||
                !tryGetJumpTargetLabelId(armLabelId, *it, branchOps))
                continue;

            auto fallCopyIt = it;
            ++fallCopyIt;
            if (fallCopyIt == endIt || fallCopyIt->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrRef fallCopyRef = fallCopyIt.current;
            const MicroInstr*   fallCopy    = &*fallCopyIt;
            const auto*         fallCopyOps = fallCopy->ops(operands);
            if (!fallCopyOps)
                continue;
            ++fallCopyIt;
            if (fallCopyIt == endIt || fallCopyIt->op != MicroInstrOpcode::OpBinaryRegReg)
                continue;
            const MicroInstrRef fallOpRef = fallCopyIt.current;
            const MicroInstr*   fallOp    = &*fallCopyIt;
            const auto*         fallOpOps = fallOp->ops(operands);
            if (!fallOpOps || fallOpOps[0].reg != fallCopyOps[0].reg || fallOpOps[2].opBits != MicroOpBits::B8 ||
                (fallOpOps[3].microOp != MicroOp::MultiplySigned && fallOpOps[3].microOp != MicroOp::MultiplyUnsigned))
                continue;
            ++fallCopyIt;
            if (fallCopyIt == endIt || fallCopyIt->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrRef fallMergeRef = fallCopyIt.current;
            const MicroInstr*   fallMerge    = &*fallCopyIt;
            const auto*         fallMergeOps = fallMerge->ops(operands);
            if (!fallMergeOps || fallMergeOps[1].reg != fallOpOps[0].reg)
                continue;
            ++fallCopyIt;
            if (fallCopyIt == endIt || fallCopyIt->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrRef joinJumpRef = fallCopyIt.current;
            const MicroInstr*   joinJump    = &*fallCopyIt;
            const auto*         joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;
            const RetainedCountTable* labelReferences = labelCache.get(storage, operands);
            if (!labelReferences)
                return false;
            if (lookupCount(*labelReferences, armLabelId) != 1)
                continue;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || lookupCount(*labelReferences, joinLabelId) != 1)
                continue;

            ++fallCopyIt;
            if (fallCopyIt == endIt)
                continue;
            const MicroInstrRef armLabelRef     = fallCopyIt.current;
            const MicroInstr*   armLabel        = &*fallCopyIt;
            uint32_t            foundArmLabelId = 0;
            if (!armLabel || armLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundArmLabelId, *armLabel, armLabel->ops(operands)) || foundArmLabelId != armLabelId)
                continue;
            ++fallCopyIt;
            if (fallCopyIt == endIt || fallCopyIt->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrRef jumpCopyRef = fallCopyIt.current;
            const MicroInstr*   jumpCopy    = &*fallCopyIt;
            const auto*         jumpCopyOps = jumpCopy->ops(operands);
            if (!jumpCopyOps || jumpCopyOps[1].reg != fallCopyOps[1].reg)
                continue;
            ++fallCopyIt;
            if (fallCopyIt == endIt || fallCopyIt->op != MicroInstrOpcode::OpBinaryRegReg)
                continue;
            const MicroInstrRef jumpOpRef = fallCopyIt.current;
            const MicroInstr*   jumpOp    = &*fallCopyIt;
            const auto*         jumpOpOps = jumpOp->ops(operands);
            if (!jumpOpOps || jumpOpOps[0].reg != jumpCopyOps[0].reg || jumpOpOps[2].opBits != MicroOpBits::B8 ||
                jumpOpOps[3].microOp != fallOpOps[3].microOp)
                continue;
            ++fallCopyIt;
            if (fallCopyIt == endIt || fallCopyIt->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrRef jumpMergeRef = fallCopyIt.current;
            const MicroInstr*   jumpMerge    = &*fallCopyIt;
            const auto*         jumpMergeOps = jumpMerge->ops(operands);
            if (!jumpMergeOps || jumpMergeOps[0].reg != fallMergeOps[0].reg || jumpMergeOps[1].reg != jumpOpOps[0].reg)
                continue;
            ++fallCopyIt;
            if (fallCopyIt == endIt)
                continue;
            const MicroInstrRef joinLabelRef     = fallCopyIt.current;
            const MicroInstr*   joinLabel        = &*fallCopyIt;
            uint32_t            foundJoinLabelId = 0;
            if (!joinLabel || joinLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundJoinLabelId, *joinLabel, joinLabel->ops(operands)) ||
                foundJoinLabelId != joinLabelId ||
                !fallCopyOps[0].reg.isVirtualInt() || !jumpCopyOps[0].reg.isVirtualInt() ||
                !fallMergeOps[0].reg.isVirtualInt() || !fallOpOps[1].reg.isVirtualInt() || !jumpOpOps[1].reg.isVirtualInt() ||
                !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, joinLabelRef, context.builder))
                continue;

            const MicroReg    chosen        = MicroReg::virtualIntReg(MicroPassHelpers::computeNextVirtualIntRegIndex(context));
            MicroInstrOperand chooseCopy[3] = {};
            chooseCopy[0].reg               = chosen;
            chooseCopy[1].reg               = fallOpOps[1].reg;
            chooseCopy[2].opBits            = MicroOpBits::B64;
            MicroInstrOperand choose[4]     = {};
            choose[0].reg                   = chosen;
            choose[1].reg                   = jumpOpOps[1].reg;
            choose[2].cpuCond               = branchOps[0].cpuCond;
            choose[3].opBits                = MicroOpBits::B32;
            MicroInstrOperand resultCopy[3] = {};
            resultCopy[0].reg               = fallMergeOps[0].reg;
            resultCopy[1].reg               = fallCopyOps[1].reg;
            resultCopy[2].opBits            = MicroOpBits::B64;
            MicroInstrOperand multiply[4]   = {};
            multiply[0].reg                 = fallMergeOps[0].reg;
            multiply[1].reg                 = chosen;
            multiply[2].opBits              = MicroOpBits::B8;
            multiply[3].microOp             = fallOpOps[3].microOp;

            storage.insertDerivedBefore(operands, fallCopyRef, MicroInstrOpcode::LoadRegReg, chooseCopy);
            storage.insertDerivedBefore(operands, fallCopyRef, MicroInstrOpcode::LoadCondRegReg, choose);
            storage.insertDerivedBefore(operands, fallCopyRef, MicroInstrOpcode::LoadRegReg, resultCopy);
            storage.insertDerivedBefore(operands, fallCopyRef, MicroInstrOpcode::OpBinaryRegReg, multiply);
            for (const MicroInstrRef ref : {it.current, fallCopyRef, fallOpRef, fallMergeRef, joinJumpRef, armLabelRef,
                                            jumpCopyRef, jumpOpRef, jumpMergeRef, joinLabelRef})
                storage.erase(ref);
            context.builder->invalidateControlFlowGraph();
            return true;
        }
        return false;
    }

    // Two pure guards that return one only when both pass need no control
    // flow. Materialize each passing condition, combine the bytes, then
    // restore the original full-width boolean result.
    bool convertBooleanGuardPairs(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, JumpLabelReferenceCache& labelCache)
    {
        if (!context.builder)
            return false;

        struct Candidate
        {
            MicroInstrRef firstJumpRef  = MicroInstrRef::invalid();
            MicroInstrRef secondJumpRef = MicroInstrRef::invalid();
            MicroInstrRef oneRef        = MicroInstrRef::invalid();
            MicroInstrRef joinJumpRef   = MicroInstrRef::invalid();
            MicroInstrRef falseLabelRef = MicroInstrRef::invalid();
            MicroInstrRef zeroRef       = MicroInstrRef::invalid();
            MicroInstrRef joinLabelRef  = MicroInstrRef::invalid();
            MicroCond     firstTrue     = MicroCond::Unconditional;
            MicroCond     secondTrue    = MicroCond::Unconditional;
            MicroReg      result;
            MicroOpBits   resultBits = MicroOpBits::Zero;
        };

        SmallVector<Candidate>    candidates;
        std::optional<FlatKeySet> claimedRefs; // instruction slot ids
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* firstJumpOps = it->ops(operands);
            if (!firstJumpOps || firstJumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;
            Candidate candidate;
            candidate.firstJumpRef = it.current;
            if (!MicroPassHelpers::invertCondition(candidate.firstTrue, firstJumpOps[0].cpuCond))
                continue;
            uint32_t falseLabelId = 0;
            if (!tryGetJumpTargetLabelId(falseLabelId, *it, firstJumpOps))
                continue;

            auto patternIt = it;
            ++patternIt;
            if (patternIt == endIt || (patternIt->op != MicroInstrOpcode::CmpRegReg && patternIt->op != MicroInstrOpcode::CmpRegImm))
                continue;
            ++patternIt;
            if (patternIt == endIt || patternIt->op != MicroInstrOpcode::JumpCond)
                continue;
            candidate.secondJumpRef         = patternIt.current;
            const MicroInstr* secondJump    = &*patternIt;
            const auto*       secondJumpOps = secondJump->ops(operands);
            if (!secondJumpOps || secondJumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;
            uint32_t secondTarget = 0;
            if (!tryGetJumpTargetLabelId(secondTarget, *secondJump, secondJumpOps) || secondTarget != falseLabelId ||
                !MicroPassHelpers::invertCondition(candidate.secondTrue, secondJumpOps[0].cpuCond))
                continue;
            const RetainedCountTable* labelReferences = labelCache.get(storage, operands);
            if (!labelReferences)
                return false;
            if (lookupCount(*labelReferences, falseLabelId) != 2)
                continue;

            ++patternIt;
            if (patternIt == endIt || patternIt->op != MicroInstrOpcode::LoadRegImm)
                continue;
            candidate.oneRef         = patternIt.current;
            const MicroInstr* one    = &*patternIt;
            const auto*       oneOps = one->ops(operands);
            if (!oneOps || oneOps[2].hasWideImmediateValue() || oneOps[2].valueU64 != 1 ||
                (oneOps[1].opBits != MicroOpBits::B32 && oneOps[1].opBits != MicroOpBits::B64))
                continue;
            candidate.result     = oneOps[0].reg;
            candidate.resultBits = oneOps[1].opBits;
            if (!candidate.result.isVirtualInt())
                continue;

            ++patternIt;
            if (patternIt == endIt || patternIt->op != MicroInstrOpcode::JumpCond)
                continue;
            candidate.joinJumpRef         = patternIt.current;
            const MicroInstr* joinJump    = &*patternIt;
            const auto*       joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || lookupCount(*labelReferences, joinLabelId) != 1)
                continue;

            ++patternIt;
            if (patternIt == endIt || patternIt->op != MicroInstrOpcode::Label)
                continue;
            candidate.falseLabelRef           = patternIt.current;
            const MicroInstr* falseLabel      = &*patternIt;
            uint32_t          foundFalseLabel = 0;
            if (!tryGetLabelId(foundFalseLabel, *falseLabel, falseLabel->ops(operands)) || foundFalseLabel != falseLabelId)
                continue;
            ++patternIt;
            if (patternIt == endIt || patternIt->op != MicroInstrOpcode::LoadRegImm)
                continue;
            candidate.zeroRef         = patternIt.current;
            const MicroInstr* zero    = &*patternIt;
            const auto*       zeroOps = zero->ops(operands);
            if (!zeroOps || zeroOps[0].reg != candidate.result ||
                zeroOps[1].opBits != candidate.resultBits || zeroOps[2].hasWideImmediateValue() || zeroOps[2].valueU64 != 0)
                continue;
            ++patternIt;
            if (patternIt == endIt || patternIt->op != MicroInstrOpcode::Label)
                continue;
            candidate.joinLabelRef           = patternIt.current;
            const MicroInstr* joinLabel      = &*patternIt;
            uint32_t          foundJoinLabel = 0;
            if (!tryGetLabelId(foundJoinLabel, *joinLabel, joinLabel->ops(operands)) || foundJoinLabel != joinLabelId ||
                !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, candidate.joinLabelRef, context.builder))
                continue;

            const std::array candidateRefs = {
                candidate.firstJumpRef,
                candidate.secondJumpRef,
                candidate.oneRef,
                candidate.joinJumpRef,
                candidate.falseLabelRef,
                candidate.zeroRef,
                candidate.joinLabelRef,
            };
            if (!claimedRefs)
                claimedRefs.emplace();
            if (std::ranges::any_of(candidateRefs, [&](MicroInstrRef ref) { return claimedRefs->contains(ref.get()); }))
                continue;
            for (const MicroInstrRef ref : candidateRefs)
                claimedRefs->insert(ref.get());

            candidates.push_back(candidate);
        }

        if (candidates.empty())
            return false;

        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (const Candidate& candidate : candidates)
        {
            const MicroReg    firstResult  = nextVirtualIntRegs.take();
            const MicroReg    secondResult = nextVirtualIntRegs.take();
            MicroInstrOperand firstSet[2]  = {};
            firstSet[0].reg                = firstResult;
            firstSet[1].cpuCond            = candidate.firstTrue;
            MicroInstrOperand secondSet[2] = {};
            secondSet[0].reg               = secondResult;
            secondSet[1].cpuCond           = candidate.secondTrue;
            MicroInstrOperand combine[4]   = {};
            combine[0].reg                 = secondResult;
            combine[1].reg                 = firstResult;
            combine[2].opBits              = MicroOpBits::B8;
            combine[3].microOp             = MicroOp::And;
            MicroInstrOperand extend[4]    = {};
            extend[0].reg                  = candidate.result;
            extend[1].reg                  = secondResult;
            extend[2].opBits               = candidate.resultBits;
            extend[3].opBits               = MicroOpBits::B8;

            storage.insertDerivedBefore(operands, candidate.firstJumpRef, MicroInstrOpcode::SetCondReg, firstSet);
            storage.insertDerivedBefore(operands, candidate.secondJumpRef, MicroInstrOpcode::SetCondReg, secondSet);
            storage.insertDerivedBefore(operands, candidate.oneRef, MicroInstrOpcode::OpBinaryRegReg, combine);
            storage.insertDerivedBefore(operands, candidate.joinJumpRef, MicroInstrOpcode::LoadZeroExtRegReg, extend);
            storage.erase(candidate.firstJumpRef);
            storage.erase(candidate.secondJumpRef);
            storage.erase(candidate.oneRef);
            storage.erase(candidate.joinJumpRef);
            storage.erase(candidate.falseLabelRef);
            storage.erase(candidate.zeroRef);
            storage.erase(candidate.joinLabelRef);
        }

        context.builder->invalidateControlFlowGraph();
        return true;
    }

    // Labels no jump references are pure fall-through markers, but they stop
    // every straight-line pattern walk (the materialized-boolean fusion in
    // particular). The sweep collects the targets of every label-consuming
    // jump form and stands down entirely next to computed jumps or
    // instruction-anchored relocations, whose targets it cannot see.
    bool eraseUnreferencedLabels(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, RelocationRefCache& relocationCache)
    {
        FlatKey64Set               referencedLabels;
        SmallVector<MicroInstrRef> labelRefs;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& inst = *it;
            if (inst.op == MicroInstrOpcode::JumpReg)
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (!ops || inst.numOperands < 2)
                    return false;
                for (uint8_t operandIndex = 1; operandIndex < inst.numOperands; ++operandIndex)
                    referencedLabels.insert(ops[operandIndex].valueU64);
                continue;
            }
            if (inst.op == MicroInstrOpcode::Label)
            {
                labelRefs.push_back(it.current);
                continue;
            }
            if (inst.op == MicroInstrOpcode::LoadLabelAddress)
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (!ops || inst.numOperands < 2)
                    return false;
                referencedLabels.insert(ops[1].valueU64);
                continue;
            }
            if (inst.op != MicroInstrOpcode::JumpCond && inst.op != MicroInstrOpcode::JumpCondImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops || inst.numOperands < 3)
                return false;
            referencedLabels.insert(ops[2].valueU64);
        }

        bool changed = false;
        for (const MicroInstrRef labelRef : labelRefs)
        {
            const MicroInstr*        labelInst = storage.ptr(labelRef);
            const MicroInstrOperand* labelOps  = labelInst ? labelInst->ops(operands) : nullptr;
            if (!labelOps || referencedLabels.contains(labelOps[0].valueU64))
                continue;
            // Only an unreferenced label needs the relocation snapshot.
            if (relocationCache.get(context).contains(labelRef.get()))
                continue;
            changed |= storage.erase(labelRef);
        }

        return changed;
    }

    bool redirectJumpChains(MicroStorage& storage, MicroOperandStorage& operands, const ProgramLayout& layout)
    {
        bool changed = false;
        for (MicroInstr& inst : storage.view())
        {
            if (inst.op != MicroInstrOpcode::JumpCond)
                continue;

            MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                continue;

            uint32_t targetLabelId = 0;
            if (!tryGetJumpTargetLabelId(targetLabelId, inst, ops))
                continue;

            uint32_t resolvedLabelId = 0;
            if (!tryResolveTrampolineTarget(resolvedLabelId, layout, storage, operands, targetLabelId))
                continue;
            if (resolvedLabelId == targetLabelId)
                continue;

            ops[2].valueU64 = resolvedLabelId;
            changed         = true;
        }

        return changed;
    }

    bool eraseJumpsToImmediateLabels(MicroStorage& storage, MicroOperandStorage& operands, const ProgramLayout& layout)
    {
        bool changed = false;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt;)
        {
            const MicroInstrRef instRef = it.current;
            const MicroInstr&   inst    = *it;
            ++it;

            if (inst.op != MicroInstrOpcode::JumpCond)
                continue;

            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                continue;

            uint32_t targetLabelId = 0;
            if (!tryGetJumpTargetLabelId(targetLabelId, inst, ops))
                continue;

            if (!isTargetInImmediateLabelRun(layout, storage, operands, instRef, targetLabelId))
                continue;

            changed |= storage.erase(instRef);
        }

        return changed;
    }

    // A conditional jump over an unconditional one folds into a single
    // inverted branch when the conditional's target is the label run right
    // after the pair:
    //
    //     jcc  CC, .Lnext              jcc  ~CC, .Lfar
    //     jmp  .Lfar            =>     .Lnext:
    //     .Lnext:
    //
    // This is what `if cond do continue` inside a loop lowers to, so without
    // the fold the hot path pays a taken jump on every iteration. Flag
    // conditions come in exact complement pairs (unordered float compares
    // included), so the inversion is semantics-preserving at the flags level.
    bool invertJumpOverAdjacentJump(MicroStorage& storage, MicroOperandStorage& operands, const ProgramLayout& layout)
    {
        bool changed = false;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt;)
        {
            MicroInstr& condInst = *it;
            ++it;

            if (condInst.op != MicroInstrOpcode::JumpCond)
                continue;
            MicroInstrOperand* condOps = condInst.ops(operands);
            if (!condOps || condInst.numOperands < 3 || condOps[0].cpuCond == MicroCond::Unconditional)
                continue;

            if (it == endIt)
                break;

            const MicroInstrRef jumpRef  = it.current;
            const MicroInstr&   jumpInst = *it;
            if (jumpInst.op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps || jumpInst.numOperands < 3 || jumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            uint32_t condTarget = 0;
            uint32_t jumpTarget = 0;
            if (!tryGetJumpTargetLabelId(condTarget, condInst, condOps))
                continue;
            if (!tryGetJumpTargetLabelId(jumpTarget, jumpInst, jumpOps))
                continue;
            if (condTarget == jumpTarget)
                continue;

            if (!isTargetInImmediateLabelRun(layout, storage, operands, jumpRef, condTarget))
                continue;

            MicroCond inverted = MicroCond::Unconditional;
            if (!MicroPassHelpers::invertCondition(inverted, condOps[0].cpuCond))
                continue;

            ++it;
            condOps[0].cpuCond  = inverted;
            condOps[2].valueU64 = jumpTarget;
            changed |= storage.erase(jumpRef);
        }

        return changed;
    }

    // Conditions the cmov encoder can express. Every condition
    // MicroPassHelpers::invertCondition can produce is encodable; this only fences off
    // the unconditional marker defensively.
    bool conditionSupportsConditionalMove(const MicroCond cond)
    {
        return cond != MicroCond::Unconditional;
    }

    // If-conversion of the smallest diamond-free branch:
    //
    //     jcc   CC, .L                cmov(~CC) D, S      ; or: mov T, imm
    //     mov   D, S             ->                       ;     cmov(~CC) D, T
    //     .L:                         .L:
    //
    // The skipped body runs exactly when CC is false, which is what the
    // conditional move with the inverted condition expresses; the label stays
    // for any other jump that targets it. A copy converts directly. An
    // immediate load converts by materializing the immediate into a fresh
    // scratch register above the branch — an immediate load never touches the
    // CPU flags the move consumes. This removes the classic min/max and
    // conditional-constant branches, which are the least predictable ones in
    // the numeric kernels.
    //
    // A body of several copies converts to one conditional move per copy, in
    // order. A conditional move leaves the flags alone, so every move tests the
    // same condition, and each one performs its copy exactly when the skipped
    // body would have, after the copies before it: `m = r ; v = w` selecting an
    // index and its value together, as a heap's child selection does.
    // A float select between the two values a comparison tested is their
    // maximum or minimum, as LLVM's x86 lowering picks maxss and minss:
    //
    //     comiss x, y ; jbe .E ; d = x ; jmp .J ; .E: d = y ; .J:
    //   ->
    //     d = x ; maxss d, y
    //
    // maxss keeps its first operand when it is greater and takes the second
    // otherwise, equal values and NaN included, which is exactly what the
    // ordered `x > y` test selects; minss is the mirror. Only the strict test
    // matches: `x >= y ? x : y` keeps x on equal values, where maxss would
    // hand back y, and 0.0 and -0.0 compare equal.
    bool convertFloatSelectsToMinMax(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, BranchScanCache& scanCache)
    {
        using MicroOptimizationLimits::BranchSimplify::K_MAX_FLAG_WINDOW;

        BranchScan* scanPtr = ensureBranchScan(scanCache, storage, operands);
        if (!scanPtr)
            return false;
        const ProgramLayout& layout          = scanPtr->layout;
        auto&                labelReferences = scanPtr->labelReferences;

        const auto floatCopy = [&](const MicroInstr* inst, MicroOpBits bits, MicroReg& outDst, MicroReg& outSrc) {
            if (!inst || inst->op != MicroInstrOpcode::LoadRegReg)
                return false;
            const MicroInstrOperand* ops = inst->ops(operands);
            if (!ops || !ops[0].reg.isVirtualFloat() || !ops[1].reg.isVirtualFloat() || ops[2].opBits != bits)
                return false;
            outDst = ops[0].reg;
            outSrc = ops[1].reg;
            return true;
        };
        const auto labelIdAt = [&](size_t ordinal, uint32_t& outId) {
            const MicroInstr* inst = storage.ptr(layout.order[ordinal]);
            return inst && inst->op == MicroInstrOpcode::Label && tryGetLabelId(outId, *inst, inst->ops(operands));
        };

        bool changed = false;
        for (size_t ordinal = 0; ordinal + 5 < layout.order.size(); ++ordinal)
        {
            const MicroInstrRef jumpRef = layout.order[ordinal];
            const MicroInstr*   jump    = storage.ptr(jumpRef);
            if (!jump || jump->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jumpOps = jump->ops(operands);
            const MicroCond          cond    = jumpOps ? jumpOps[0].cpuCond : MicroCond::Unconditional;
            if (cond != MicroCond::Above && cond != MicroCond::BelowOrEqual)
                continue;
            uint32_t elseLabelId = 0;
            if (!tryGetJumpTargetLabelId(elseLabelId, *jump, jumpOps))
                continue;

            // The float comparison that set the flags, with only flag- and
            // operand-preserving instructions before the jump.
            MicroInstrRef     cmpRef = MicroInstrRef::invalid();
            const MicroInstr* cmp    = nullptr;
            for (size_t back = 1; back <= K_MAX_FLAG_WINDOW && back <= ordinal; ++back)
            {
                const MicroInstr* candidate = storage.ptr(layout.order[ordinal - back]);
                if (!candidate)
                    break;
                if (candidate->op == MicroInstrOpcode::CmpRegReg)
                {
                    cmpRef = layout.order[ordinal - back];
                    cmp    = candidate;
                    break;
                }
                if (candidate->op != MicroInstrOpcode::SetCondReg)
                    break;
            }
            if (!cmp)
                continue;
            const MicroInstrOperand* cmpOps = cmp->ops(operands);
            const MicroOpBits        bits   = cmpOps[2].opBits;
            const MicroReg           left   = cmpOps[0].reg;
            const MicroReg           right  = cmpOps[1].reg;
            if (!left.isVirtualFloat() || !right.isVirtualFloat() || left == right || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
                continue;

            // d = p ; jmp .J ; .E: d = q ; .J:
            MicroReg fallDst, fallSrc, jumpDst, jumpSrc;
            if (!floatCopy(storage.ptr(layout.order[ordinal + 1]), bits, fallDst, fallSrc))
                continue;
            const MicroInstr* skip = storage.ptr(layout.order[ordinal + 2]);
            if (!skip || skip->op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* skipOps = skip->ops(operands);
            if (!skipOps || skipOps[0].cpuCond != MicroCond::Unconditional)
                continue;
            uint32_t joinLabelId = 0;
            uint32_t armLabelId  = 0;
            uint32_t endLabelId  = 0;
            if (!tryGetJumpTargetLabelId(joinLabelId, *skip, skipOps) || !labelIdAt(ordinal + 3, armLabelId) ||
                armLabelId != elseLabelId || !floatCopy(storage.ptr(layout.order[ordinal + 4]), bits, jumpDst, jumpSrc) ||
                !labelIdAt(ordinal + 5, endLabelId) || endLabelId != joinLabelId)
                continue;
            if (fallDst != jumpDst || lookupCount(labelReferences, elseLabelId) != 1 || lookupCount(labelReferences, joinLabelId) != 1)
                continue;
            if (!((fallSrc == left && jumpSrc == right) || (fallSrc == right && jumpSrc == left)))
                continue;

            // d = (x > y) ? taken : other.
            const MicroReg takenOnAbove = cond == MicroCond::Above ? jumpSrc : fallSrc;
            const MicroReg otherwise    = cond == MicroCond::Above ? fallSrc : jumpSrc;
            const MicroOp  op           = takenOnAbove == left ? MicroOp::FloatMax : MicroOp::FloatMin;

            MicroInstrOperand copyOps[3] = {};
            copyOps[0].reg               = fallDst;
            copyOps[1].reg               = takenOnAbove;
            copyOps[2].opBits            = bits;
            MicroInstrOperand minMax[4]  = {};
            minMax[0].reg                = fallDst;
            minMax[1].reg                = otherwise;
            minMax[2].opBits             = bits;
            minMax[3].microOp            = op;
            storage.insertDerivedBefore(operands, jumpRef, MicroInstrOpcode::LoadRegReg, copyOps);
            storage.insertDerivedBefore(operands, jumpRef, MicroInstrOpcode::OpBinaryRegReg, minMax);
            for (size_t index = 0; index <= 4; ++index)
                storage.erase(layout.order[ordinal + index]);
            changed = true;
            ordinal += 5;
        }

        if (changed && context.builder)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    using MicroOptimizationLimits::BranchSimplify::K_MAX_IF_CONVERT_ARM_INSTR;

    // A body instruction a conditional move can perform: a copy or an immediate
    // load into a 32/64-bit integer register, the widths cmov exists for.
    // An address `D = &[B + disp]` touches neither memory nor the flags, so it
    // can run above the branch into a scratch register that the conditional
    // move then selects, as LLVM speculates a cheap arm (SimplifyCFG's
    // SpeculativelyExecuteBB): `if c == '-' { i += 1 }` keeps the loop's index
    // off the mispredicted branch.
    bool isSpeculatedAddressBody(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        return ops && inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64 &&
               ops[0].reg.isVirtualInt() && ops[1].reg.isVirtualInt();
    }

    bool isConditionalMoveBody(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (isSpeculatedAddressBody(inst, ops))
            return true;
        if (!ops || (inst.op != MicroInstrOpcode::LoadRegImm && inst.op != MicroInstrOpcode::LoadRegReg))
            return false;
        const bool fromImm = inst.op == MicroInstrOpcode::LoadRegImm;
        if (getNumBits(fromImm ? ops[1].opBits : ops[2].opBits) < 32)
            return false;
        if (!ops[0].reg.isVirtualInt() && !ops[0].reg.isInt())
            return false;
        // A >64-bit immediate cannot be re-materialized from the stored word.
        if (fromImm)
            return ops[2].valueInt.bitWidth() <= 64;
        return ops[1].reg.isVirtualInt() || ops[1].reg.isInt();
    }

    bool convertBranchesToConditionalMoves(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context)
    {
        struct Conversion
        {
            MicroInstrRef                                          jumpRef = MicroInstrRef::invalid();
            SmallVector<MicroInstrRef, K_MAX_IF_CONVERT_ARM_INSTR> bodyRefs;
            MicroInstrRef                                          labelRef = MicroInstrRef::invalid();
            MicroCond                                              cond     = MicroCond::Unconditional;
        };

        SmallVector<Conversion> conversions;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& jumpInst = *it;
            if (jumpInst.op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;

            Conversion    conversion;
            MicroInstrRef nextRef = storage.findNextInstructionRef(it.current);
            // A speculated address reads its base above the branch, before the
            // moves of the arm: no earlier instruction of the arm may write it.
            SmallVector<MicroReg, K_MAX_IF_CONVERT_ARM_INSTR> armDefs;
            uint32_t                                          numAddresses = 0;
            while (nextRef.isValid() && conversion.bodyRefs.size() < K_MAX_IF_CONVERT_ARM_INSTR)
            {
                const MicroInstr*        bodyInst = storage.ptr(nextRef);
                const MicroInstrOperand* bodyOps  = bodyInst ? bodyInst->ops(operands) : nullptr;
                if (!bodyInst || !isConditionalMoveBody(*bodyInst, bodyOps))
                    break;
                if (isSpeculatedAddressBody(*bodyInst, bodyOps))
                {
                    if (std::ranges::find(armDefs, bodyOps[1].reg) != armDefs.end())
                        break;
                    ++numAddresses;
                }
                armDefs.push_back(bodyOps[0].reg);
                conversion.bodyRefs.push_back(nextRef);
                nextRef = storage.findNextInstructionRef(nextRef);
            }
            if (conversion.bodyRefs.empty() || !nextRef.isValid())
                continue;
            // An arm with one result, address included, is the speculative
            // conversion's below: it renames the address into the one move.
            // Here an address only rides along with at least two other results.
            if (numAddresses && conversion.bodyRefs.size() - numAddresses < 2)
                continue;

            const MicroInstr* labelInst = storage.ptr(nextRef);
            if (!labelInst || labelInst->op != MicroInstrOpcode::Label)
                continue;
            uint32_t labelId = 0;
            if (!tryGetLabelId(labelId, *labelInst, labelInst->ops(operands)))
                continue;
            uint32_t targetLabelId = 0;
            if (!tryGetJumpTargetLabelId(targetLabelId, jumpInst, jumpOps) || targetLabelId != labelId)
                continue;

            if (!MicroPassHelpers::invertCondition(conversion.cond, jumpOps[0].cpuCond) || !conditionSupportsConditionalMove(conversion.cond))
                continue;

            conversion.jumpRef  = it.current;
            conversion.labelRef = nextRef;
            conversions.push_back(std::move(conversion));
        }

        if (conversions.empty())
            return false;

        // Copies keep their existing registers. Mixed plans still reserve names
        // from the original instruction stream, before any conversion mutates it.
        LazyVirtualIntRegs nextVirtualIntRegs{context};

        for (const Conversion& conversion : conversions)
        {
            for (const MicroInstrRef bodyRef : conversion.bodyRefs)
            {
                // Read every operand first: an insertion may move the operand storage.
                const MicroInstr*        bodyInst = storage.ptr(bodyRef);
                const MicroInstrOperand* bodyOps  = bodyInst->ops(operands);
                const bool               fromImm  = bodyInst->op == MicroInstrOpcode::LoadRegImm;
                const bool               fromAddr = bodyInst->op == MicroInstrOpcode::LoadAddrRegMem;
                const MicroReg           dstReg   = bodyOps[0].reg;
                const MicroOpBits        bodyBits = fromImm ? bodyOps[1].opBits : bodyOps[2].opBits;
                MicroReg                 srcReg   = fromImm || fromAddr ? MicroReg::invalid() : bodyOps[1].reg;

                if (fromAddr)
                {
                    srcReg = nextVirtualIntRegs.take();

                    MicroInstrOperand addrOps[4];
                    addrOps[0].reg      = srcReg;
                    addrOps[1].reg      = bodyOps[1].reg;
                    addrOps[2].opBits   = bodyBits;
                    addrOps[3].valueU64 = bodyOps[3].valueU64;
                    storage.insertDerivedBefore(operands, conversion.jumpRef, MicroInstrOpcode::LoadAddrRegMem, addrOps);
                }
                else if (fromImm)
                {
                    srcReg = nextVirtualIntRegs.take();

                    MicroInstrOperand immOps[3];
                    immOps[0].reg    = srcReg;
                    immOps[1].opBits = bodyBits;
                    immOps[2].setImmediateValue(bodyOps[2].immediateValue());
                    storage.insertDerivedBefore(operands, conversion.jumpRef, MicroInstrOpcode::LoadRegImm, immOps);
                }

                MicroInstrOperand movOps[4];
                movOps[0].reg     = dstReg;
                movOps[1].reg     = srcReg;
                movOps[2].cpuCond = conversion.cond;
                movOps[3].opBits  = bodyBits;
                storage.insertDerivedBefore(operands, conversion.labelRef, MicroInstrOpcode::LoadCondRegReg, movOps);
            }

            storage.erase(conversion.jumpRef);
            for (const MicroInstrRef bodyRef : conversion.bodyRefs)
                storage.erase(bodyRef);
        }

        return true;
    }

    // Speculative if-conversion of the two-armed diamond a ternary lowers to:
    //
    //     cmp   X, Y                    A...                ; unchanged
    //     jcc   CC, .Lb                 B'...               ; every D in B renamed D'
    //     A...  (defines D)       ->    [cmp X, Y]          ; re-issued when an arm wrote the flags
    //     jmp   .Ljoin                  cmov(CC) D, D'
    //   .Lb:                          .Ljoin:
    //     B...  (defines D)
    //   .Ljoin:
    //
    // Both arms run and the condition picks the result, which is what clang
    // and MSVC emit for `c ? a : b`, `Math.clamp` and every integer select in
    // a pixel loop. Running an arm on the path that used to skip it is only
    // sound when every instruction in it is pure and cannot fault — no memory
    // access, no call, no division — when the arm leaves nothing behind but D,
    // and when the arm the branch used to skip reads nothing the other arm
    // overwrote. Short arms only: past a handful of instructions the work of
    // the untaken arm costs more than the branch it replaces. The single-arm
    // triangle is convertBranchesToConditionalMoves above; a diamond whose
    // arms hold their own selects converts from the inside out, one
    // fixed-point iteration per nesting level.

    bool isSpeculatableMicroOp(const MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::And:
            case MicroOp::Or:
            case MicroOp::Xor:
            case MicroOp::Subtract:
            case MicroOp::ShiftLeft:
            case MicroOp::ShiftRight:
            case MicroOp::ShiftArithmeticLeft:
            case MicroOp::ShiftArithmeticRight:
            case MicroOp::RotateLeft:
            case MicroOp::RotateRight:
            case MicroOp::MultiplySigned:
            case MicroOp::Negate:
            case MicroOp::BitwiseNot:
                return true;
            default:
                return false;
        }
    }

    // An instruction that can run on a path that used to skip it: no memory
    // read (a guarded load may fault), no write, no call, no trap, and
    // integer register results the conditional move can join.
    bool isSpeculatableArmInstruction(const MicroInstr& inst, const MicroOperandStorage& operands, const MicroInstrOperand*& ops)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::CmpRegReg:
            case MicroInstrOpcode::CmpRegImm:
            case MicroInstrOpcode::LoadCondRegReg:
            case MicroInstrOpcode::ClearReg:
                if (!ops)
                    ops = inst.ops(operands);
                return ops != nullptr;
            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::OpBinaryRegRegImm:
            {
                if (!ops)
                    ops = inst.ops(operands);
                return ops && isSpeculatableMicroOp(ops[3].microOp);
            }
            case MicroInstrOpcode::OpBinaryRegImm:
            case MicroInstrOpcode::OpUnaryReg:
            {
                if (!ops)
                    ops = inst.ops(operands);
                return ops && isSpeculatableMicroOp(ops[2].microOp);
            }
            case MicroInstrOpcode::OpBinaryRegRegReg:
            {
                if (!ops)
                    ops = inst.ops(operands);
                return ops && isSpeculatableMicroOp(ops[4].microOp);
            }
            default:
                return false;
        }
    }

    // The width an arm instruction writes its destination at. Zero for the
    // compares, which define no register.
    MicroOpBits armInstructionWriteBits(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::ClearReg:
            case MicroInstrOpcode::OpBinaryRegImm:
            case MicroInstrOpcode::OpUnaryReg:
                return ops[1].opBits;
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::OpBinaryRegRegImm:
                return ops[2].opBits;
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::LoadCondRegReg:
            case MicroInstrOpcode::OpBinaryRegRegReg:
                return ops[3].opBits;
            default:
                return MicroOpBits::Zero;
        }
    }

    struct DiamondArm
    {
        SmallVector<MicroInstrRef, 8> refs;
        SmallVector<MicroReg, 8>      defs;
        MicroOpBits                   resultBits      = MicroOpBits::Zero;
        bool                          definesFlags    = false;
        bool                          readsEntryFlags = false;
    };

    struct Diamond
    {
        MicroInstrRef flagsRef     = MicroInstrRef::invalid();
        MicroInstrRef jumpRef      = MicroInstrRef::invalid();
        MicroInstrRef joinJumpRef  = MicroInstrRef::invalid();
        MicroInstrRef armLabelRef  = MicroInstrRef::invalid();
        MicroInstrRef joinLabelRef = MicroInstrRef::invalid();
        DiamondArm    fallthroughArm;
        DiamondArm    jumpArm;
        MicroCond     cond        = MicroCond::Unconditional;
        MicroReg      result      = MicroReg::invalid();
        MicroReg      jumpResult  = MicroReg::invalid(); // the jump arm's own result, twoResults only
        MicroOpBits   moveBits    = MicroOpBits::B64;
        bool          sinkCompare = false;
        bool          twoResults  = false;
        bool          hoistArms   = false; // twoResults only: the arms move above flagsRef
        bool          copyEntry   = false; // one result: the renamed jump arm starts from a copy of it
    };

    struct DiamondScan
    {
        MicroBuilder*                  builder  = nullptr;
        const MicroSsaState*           ssa      = nullptr;
        const MicroStorage*            storage  = nullptr;
        const MicroOperandStorage*     operands = nullptr;
        FlatKeyMap<uint32_t, uint64_t> labelReferences;
        const BranchScan*              borrowedBranchScan = nullptr;
        const FlatKeySet*              relocated          = nullptr;

        uint64_t labelReferenceCount(const uint32_t labelId) const
        {
            if (borrowedBranchScan)
            {
                uint64_t count = 0;
                if (const uint32_t* directCount = borrowedBranchScan->labelReferences.find(labelId))
                    count += *directCount;
                if (const uint32_t* immediateCount = borrowedBranchScan->diamondImmediateLabelReferences.find(labelId))
                    count += *immediateCount;
                return count;
            }

            const uint32_t* count = labelReferences.find(labelId);
            return count ? *count : 0;
        }
    };

    // Collect up to K_MAX_IF_CONVERT_ARM_INSTR speculatable instructions after
    // `fromRef`, stopping at the first one that is not; return its reference and
    // pointer for the caller to classify.
    bool collectDiamondArm(DiamondArm& outArm, MicroInstrRef& outStopRef, const MicroInstr*& outStopInst, const DiamondScan& scan, MicroInstrRef fromRef)
    {
        auto walker = MicroStorage::ConstIterator{scan.storage, fromRef};
        ++walker;
        outStopRef  = walker.current;
        outStopInst = nullptr;
        while (walker.current.isValid())
        {
            outStopRef                    = walker.current;
            outStopInst                   = &*walker;
            const MicroInstr*        inst = outStopInst;
            const MicroInstrOperand* ops  = nullptr;
            if (!inst || !isSpeculatableArmInstruction(*inst, *scan.operands, ops))
                return true;
            if (outArm.refs.size() >= K_MAX_IF_CONVERT_ARM_INSTR || scan.relocated->contains(outStopRef.get()))
                return false;
            outArm.refs.push_back(outStopRef);
            ++walker;
        }
        outStopRef = MicroInstrRef::invalid();
        return false;
    }

    // The two arms and the three control instructions, by position alone. The
    // SSA-backed checks come after, once a function is known to hold a diamond
    // at all, so the analysis is not rebuilt for the many that hold none.
    bool tryMatchDiamondShape(Diamond& out, const DiamondScan& scan, MicroInstrRef jumpRef, const MicroInstr& jumpInst, const MicroInstrOperand* jumpOps, const uint32_t expectedArmReferences = 1, const bool allowForwardedJoin = false)
    {
        uint32_t armLabelId = 0;
        if (!tryGetJumpTargetLabelId(armLabelId, jumpInst, jumpOps))
            return false;

        // The fall-through arm, ended by the jump to the join.
        MicroInstrRef     stopRef;
        const MicroInstr* stopInst;
        if (!collectDiamondArm(out.fallthroughArm, stopRef, stopInst, scan, jumpRef) || out.fallthroughArm.refs.empty())
            return false;
        const MicroInstr* joinJumpInst = stopInst;
        if (!joinJumpInst || joinJumpInst->op != MicroInstrOpcode::JumpCond)
            return false;
        const MicroInstrOperand* joinJumpOps = joinJumpInst->ops(*scan.operands);
        uint32_t                 joinLabelId = 0;
        if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
            return false;
        if (!tryGetJumpTargetLabelId(joinLabelId, *joinJumpInst, joinJumpOps) || joinLabelId == armLabelId)
            return false;
        out.joinJumpRef = stopRef;

        // The jump arm's label is reached from this branch alone, so folding
        // the arm into the straight line strands no other path.
        out.armLabelRef = scan.storage->findNextInstructionRef(out.joinJumpRef);
        if (!out.armLabelRef.isValid() || scan.relocated->contains(out.armLabelRef.get()))
            return false;
        const MicroInstr* armLabelInst = scan.storage->ptr(out.armLabelRef);
        if (!armLabelInst || armLabelInst->op != MicroInstrOpcode::Label)
            return false;
        uint32_t labelId = 0;
        if (!tryGetLabelId(labelId, *armLabelInst, armLabelInst->ops(*scan.operands)) || labelId != armLabelId)
            return false;
        if (scan.labelReferenceCount(armLabelId) != expectedArmReferences)
            return false;

        // The jump arm, ended by the join label.
        if (!collectDiamondArm(out.jumpArm, stopRef, stopInst, scan, out.armLabelRef) || out.jumpArm.refs.empty())
            return false;
        const MicroInstr* joinLabelInst = stopInst;
        if (!joinLabelInst || joinLabelInst->op != MicroInstrOpcode::Label)
            return false;
        if (!tryGetLabelId(labelId, *joinLabelInst, joinLabelInst->ops(*scan.operands)))
            return false;
        if (labelId != joinLabelId)
        {
            // Jump threading may already have sent the fall-through arm past a
            // join that only forwards: `.Lj: jmp .Lh` after the jump arm, the
            // other arm's `jmp .Lj` now `jmp .Lh`. The jump arm still ends by
            // falling into that forward, so the selects go right before it.
            if (!allowForwardedJoin)
                return false;
            auto walker = MicroStorage::ConstIterator{scan.storage, stopRef};
            ++walker;
            while (walker.current.isValid() && walker->op == MicroInstrOpcode::Label)
                ++walker;
            if (!walker.current.isValid() || walker->op != MicroInstrOpcode::JumpCond)
                return false;
            const MicroInstrOperand* forwardOps = walker->ops(*scan.operands);
            uint32_t                 forwardId  = 0;
            if (!forwardOps || forwardOps[0].cpuCond != MicroCond::Unconditional ||
                !tryGetJumpTargetLabelId(forwardId, *walker, forwardOps) || forwardId != joinLabelId)
                return false;
        }
        out.joinLabelRef = stopRef;

        out.jumpRef = jumpRef;
        out.cond    = jumpOps[0].cpuCond;
        return true;
    }

    // True when something outside `insideRefs` reads the value — directly, or
    // through the phis that merge it with the other arm's result at the join.
    bool isValueReadOutside(const MicroSsaState& ssa, uint32_t valueId, const std::span<const MicroInstrRef> insideRefs, SmallVector<uint32_t>& visitedPhis)
    {
        const MicroSsaState::ValueInfo* info = ssa.valueInfo(valueId);
        if (!info)
            return true;

        for (const MicroSsaState::UseSite& use : info->uses)
        {
            if (!use.isPhi())
            {
                if (std::ranges::find(insideRefs, use.instRef) == insideRefs.end())
                    return true;
                continue;
            }

            if (std::ranges::find(visitedPhis, use.phiIndex) != visitedPhis.end())
                continue;
            if (visitedPhis.size() >= MicroOptimizationLimits::BranchSimplify::K_MAX_OUTSIDE_USE_PHIS)
                return true;
            visitedPhis.push_back(use.phiIndex);

            const MicroSsaState::PhiInfo* phi = ssa.phiInfo(use.phiIndex);
            if (!phi || phi->resultValueId == MicroSsaState::K_INVALID_VALUE)
                return true;
            // An arm is straight-line code, so a phi carries the value across
            // its boundary. A use in the same arm can belong to the next loop
            // iteration and must not be mistaken for an arm-local temporary.
            if (isValueReadOutside(ssa, phi->resultValueId, {}, visitedPhis))
                return true;
        }

        return false;
    }

    // Classify one arm: what it writes, whether it touches the flags, and the
    // single register it hands to the join. Fails when the arm leaks anything
    // other than that one register.
    bool analyzeDiamondArm(DiamondArm& arm, MicroReg& outResult, const DiamondScan& scan)
    {
        outResult              = MicroReg::invalid();
        bool definedFlagsSoFar = false;
        for (const MicroInstrRef ref : arm.refs)
        {
            const MicroInstr*        inst = scan.storage->ptr(ref);
            const MicroInstrOperand* ops  = inst->ops(*scan.operands);
            const MicroInstrDef&     info = MicroInstr::info(inst->op);
            if (info.flags.has(MicroInstrFlagsE::UsesCpuFlags) && !definedFlagsSoFar)
                arm.readsEntryFlags = true;
            if (info.flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
                MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, ops))
            {
                arm.definesFlags = true;
                definedFlagsSoFar |= MicroPassHelpers::instructionOverwritesCpuFlags(*inst, ops);
            }

            const MicroInstrUseDef* useDef = scan.ssa->instrUseDef(ref);
            if (!useDef)
                return false;

            for (const MicroReg def : useDef->defs)
            {
                if (!def.isVirtualInt())
                    return false;
                arm.defs.push_back(def);

                uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
                if (!scan.ssa->defValue(def, ref, valueId))
                    return false;

                SmallVector<uint32_t> visitedPhis;
                if (!isValueReadOutside(*scan.ssa, valueId, arm.refs.span(), visitedPhis))
                    continue;

                // Exactly one register may leave the arm, and only its last
                // write can reach the join, so the width seen here is final.
                if (outResult.isValid() && outResult != def)
                    return false;
                outResult      = def;
                arm.resultBits = armInstructionWriteBits(*inst, ops);
            }
        }

        return outResult.isValid();
    }

    // True when `arm` reads `reg` before writing it, i.e. observes the value
    // live at its entry.
    bool armReadsRegisterLiveIn(const DiamondArm& arm, const DiamondScan& scan, const MicroReg reg)
    {
        for (const MicroInstrRef ref : arm.refs)
        {
            const MicroInstrUseDef* useDef = scan.ssa->instrUseDef(ref);
            if (std::ranges::find(useDef->uses, reg) != useDef->uses.end())
                return true;
            if (std::ranges::find(useDef->defs, reg) != useDef->defs.end())
                return false;
        }
        return false;
    }

    bool armReadsAnyRegisterLiveIn(const DiamondArm& arm, const DiamondScan& scan, SmallVector<MicroReg, 8>& pending)
    {
        for (const MicroInstrRef ref : arm.refs)
        {
            const MicroInstrUseDef* useDef = scan.ssa->instrUseDef(ref);
            if (!useDef)
                return true;
            for (const MicroReg use : useDef->uses)
            {
                if (std::ranges::find(pending, use) != pending.end())
                    return true;
            }
            for (const MicroReg def : useDef->defs)
            {
                for (size_t i = pending.size(); i-- > 0;)
                {
                    if (pending[i] == def)
                    {
                        pending.erase_unordered(pending.begin() + i);
                        break;
                    }
                }
            }
            if (pending.empty())
                return false;
        }
        return false;
    }

    // Arms that each leave their own register, as a binary search's
    // `if a[mid] < k do lo = mid + 1 else hi = mid` does: each arm runs into a
    // copy of its result and its own conditional move keeps or takes it, the
    // fall-through arm's on the inverted condition. The register the other arm
    // leaves keeps its entry value on that path, so both must have one.
    bool qualifyTwoResultDiamond(Diamond& diamond, const DiamondScan& scan, const MicroReg fallthroughResult, const MicroReg jumpResult)
    {
        MicroCond inverted = MicroCond::Unconditional;
        if (!conditionSupportsConditionalMove(diamond.cond) || !MicroPassHelpers::invertCondition(inverted, diamond.cond) ||
            !conditionSupportsConditionalMove(inverted))
            return false;
        if (scan.ssa->reachingValueId(fallthroughResult, diamond.jumpRef) == MicroSsaState::K_INVALID_VALUE ||
            scan.ssa->reachingValueId(jumpResult, diamond.jumpRef) == MicroSsaState::K_INVALID_VALUE)
            return false;

        // Renaming covers each arm's own result only: neither arm may write the other's.
        if (std::ranges::find(diamond.fallthroughArm.defs, jumpResult) != diamond.fallthroughArm.defs.end() ||
            std::ranges::find(diamond.jumpArm.defs, fallthroughResult) != diamond.jumpArm.defs.end())
            return false;

        // The jump arm now runs after the fall-through arm and must not read a
        // temporary that arm wrote. The fall-through result itself is renamed,
        // so the jump arm still reads its entry value.
        SmallVector<MicroReg, 8> liveInChecks;
        for (const MicroReg def : diamond.fallthroughArm.defs)
        {
            if (def != fallthroughResult && std::ranges::find(liveInChecks, def) == liveInChecks.end())
                liveInChecks.push_back(def);
        }
        if (!liveInChecks.empty() && armReadsAnyRegisterLiveIn(diamond.jumpArm, scan, liveInChecks))
            return false;

        diamond.result     = fallthroughResult;
        diamond.jumpResult = jumpResult;
        diamond.moveBits   = MicroOpBits::B64;
        diamond.twoResults = true;
        if (!diamond.fallthroughArm.definesFlags && !diamond.jumpArm.definesFlags)
            return true;

        // An arm that writes the flags moves, with the other, above the compare
        // that feeds the branch, which then reaches both moves untouched. Only
        // a flag reader such as the setcc the lowering leaves may sit between
        // the compare and the branch. The arms may neither read what those
        // instructions define nor write a temporary they read; each arm's
        // result is renamed, so reading the result itself is fine.
        if (diamond.fallthroughArm.readsEntryFlags || diamond.jumpArm.readsEntryFlags)
            return false;
        SmallVector<MicroInstrRef, 4> moved;
        MicroInstrRef                 ref = scan.storage->findPreviousInstructionRef(diamond.jumpRef);
        while (true)
        {
            if (!ref.isValid() || scan.relocated->contains(ref.get()) || moved.size() >= 4)
                return false;
            const MicroInstr* inst = scan.storage->ptr(ref);
            if (!inst)
                return false;
            moved.push_back(ref);
            if (MicroInstr::isCompareOrTest(inst->op))
                break;
            if (inst->op != MicroInstrOpcode::SetCondReg)
                return false;
            ref = scan.storage->findPreviousInstructionRef(ref);
        }

        for (const MicroInstrRef movedRef : moved)
        {
            const MicroInstrUseDef* useDef = scan.ssa->instrUseDef(movedRef);
            if (!useDef)
                return false;
            SmallVector<MicroReg, 8> defs;
            for (const MicroReg def : useDef->defs)
                defs.push_back(def);
            if (!defs.empty() && (armReadsAnyRegisterLiveIn(diamond.fallthroughArm, scan, defs) || armReadsAnyRegisterLiveIn(diamond.jumpArm, scan, defs)))
                return false;
            for (const MicroReg use : useDef->uses)
            {
                if ((use != fallthroughResult && std::ranges::find(diamond.fallthroughArm.defs, use) != diamond.fallthroughArm.defs.end()) ||
                    (use != jumpResult && std::ranges::find(diamond.jumpArm.defs, use) != diamond.jumpArm.defs.end()))
                    return false;
            }
        }

        diamond.flagsRef  = moved.back();
        diamond.hoistArms = true;
        return true;
    }

    bool qualifyDiamond(Diamond& diamond, const DiamondScan& scan, const bool allowTwoResults = false, const bool allowEntryCopy = false)
    {
        MicroReg fallthroughResult;
        MicroReg jumpResult;
        if (!analyzeDiamondArm(diamond.fallthroughArm, fallthroughResult, scan))
            return false;
        if (!analyzeDiamondArm(diamond.jumpArm, jumpResult, scan))
            return false;

        // cmov exists for 32/64-bit registers only. The move must carry every
        // bit either arm defined: a 32-bit write zero-extends, so the wider of
        // the two final writes is the width that keeps both results intact.
        const uint32_t fallthroughBits = getNumBits(diamond.fallthroughArm.resultBits);
        const uint32_t jumpBits        = getNumBits(diamond.jumpArm.resultBits);
        if (fallthroughBits < 32 || jumpBits < 32)
            return false;

        if (fallthroughResult != jumpResult)
        {
            if (!allowTwoResults || !qualifyTwoResultDiamond(diamond, scan, fallthroughResult, jumpResult))
                return false;
        }
        else
        {
            diamond.result   = fallthroughResult;
            diamond.moveBits = fallthroughBits == 64 || jumpBits == 64 ? MicroOpBits::B64 : MicroOpBits::B32;
        }

        // The jump arm now runs after the fall-through arm and must not read
        // anything the other arm wrote. Its first touch of the result must be a
        // write, so the rename to D' covers every occurrence; otherwise, when
        // allowed, D' starts as a copy of D taken before the fall-through arm,
        // as for a triangle: `x = odd ? 3 * x + 1 : x >> 1` reads x in both
        // arms. Two results were already checked against each other.
        if (!diamond.twoResults && armReadsRegisterLiveIn(diamond.jumpArm, scan, diamond.result))
        {
            if (!allowEntryCopy)
                return false;
            diamond.copyEntry = true;
        }

        if (!diamond.twoResults && diamond.fallthroughArm.defs.size() <= 7)
        {
            SmallVector<MicroReg, 8> liveInChecks;
            for (const MicroReg def : diamond.fallthroughArm.defs)
            {
                if (def != diamond.result && std::ranges::find(liveInChecks, def) == liveInChecks.end())
                    liveInChecks.push_back(def);
            }
            if (!liveInChecks.empty() && armReadsAnyRegisterLiveIn(diamond.jumpArm, scan, liveInChecks))
                return false;
        }
        else if (!diamond.twoResults)
        {
            for (const MicroReg def : diamond.fallthroughArm.defs)
            {
                if (def != diamond.result && armReadsRegisterLiveIn(diamond.jumpArm, scan, def))
                    return false;
            }
        }

        // Hoisted arms leave the compare's flags at the join, where an arm's
        // used to reach on its path: nothing after the join may read either.
        if (diamond.hoistArms)
            return MicroPassHelpers::areCpuFlagsDeadAfter(*scan.storage, *scan.operands, diamond.joinLabelRef, scan.builder);

        // When neither arm writes the flags, the conditional move at the join
        // still observes the compare that fed the branch, wherever it sits.
        // Otherwise the compare is re-issued right before the move: it must be
        // the instruction feeding the branch, a pure register compare whose
        // inputs neither arm overwrites, and no arm may read the flags it
        // enters with, since those flags will no longer be the compare's.
        diamond.sinkCompare = diamond.fallthroughArm.definesFlags || diamond.jumpArm.definesFlags;
        if (!diamond.sinkCompare)
            return true;
        if (diamond.fallthroughArm.readsEntryFlags || diamond.jumpArm.readsEntryFlags)
            return false;

        diamond.flagsRef = scan.storage->findPreviousInstructionRef(diamond.jumpRef);
        if (!diamond.flagsRef.isValid() || scan.relocated->contains(diamond.flagsRef.get()))
            return false;
        const MicroInstr* flagsInst = scan.storage->ptr(diamond.flagsRef);
        if (flagsInst->op != MicroInstrOpcode::CmpRegReg && flagsInst->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const MicroInstrUseDef* flagsUseDef = scan.ssa->instrUseDef(diamond.flagsRef);
        if (!flagsUseDef)
            return false;
        for (const MicroReg use : flagsUseDef->uses)
        {
            if (std::ranges::find(diamond.fallthroughArm.defs, use) != diamond.fallthroughArm.defs.end())
                return false;
            if (std::ranges::find(diamond.jumpArm.defs, use) != diamond.jumpArm.defs.end())
                return false;
        }

        // After the join the flags used to be whichever arm last wrote them;
        // now they are the compare's. Nothing may depend on either.
        return MicroPassHelpers::areCpuFlagsDeadAfter(*scan.storage, *scan.operands, diamond.joinLabelRef, scan.builder);
    }

    // The label reference counts and the relocated instructions every
    // if-conversion consults. False when a computed jump makes the counts
    // meaningless.
    bool prepareDiamondScan(DiamondScan& scan, MicroStorage& storage, MicroOperandStorage& operands, const MicroPassContext& context)
    {
        scan.storage            = &storage;
        scan.operands           = &operands;
        scan.builder            = context.builder;
        scan.borrowedBranchScan = nullptr;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& inst = *it;

            // A table dispatch reaches every label it names, and its table's label is read for its
            // address: each counts as a reference, so no such label passes for an arm entered from
            // its branch alone. Arms hold only speculatable instructions, never the dispatch or its
            // table. A jump through a register that names no table hides its targets.
            if (inst.op == MicroInstrOpcode::JumpReg || inst.op == MicroInstrOpcode::LoadLabelAddress)
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (!ops || inst.numOperands < 2)
                    return false;
                for (uint8_t operandIndex = 1; operandIndex < inst.numOperands; ++operandIndex)
                    ++scan.labelReferences.getOrInsert(ops[operandIndex].valueU64);
                continue;
            }
            if (inst.op != MicroInstrOpcode::JumpCond && inst.op != MicroInstrOpcode::JumpCondImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops || inst.numOperands < 3)
                return false;
            ++scan.labelReferences.getOrInsert(ops[2].valueU64);
        }

        return true;
    }

    // The diamond transforms below all read the same two facts about the function:
    // how many jumps name each label, and which instructions a relocation pins. Both
    // are a pure function of the instruction stream and the relocation list, so one
    // scan serves every transform of a run and is redone only once a transform has
    // rewritten either.
    struct DiamondScanCache
    {
        DiamondScan         scan;
        RelocationRefCache* relocations = nullptr;
        const BranchScan*   branchScan  = nullptr;
        bool                built       = false;
        bool                usable      = false;

        void reset(RelocationRefCache& source, const BranchScan* currentBranchScan)
        {
            relocations = &source;
            branchScan  = currentBranchScan;
            built       = false;
        }

        void invalidate()
        {
            built      = false;
            branchScan = nullptr;
            relocations->invalidate();
        }
    };

    DiamondScan* ensureDiamondScan(DiamondScanCache& cache, MicroStorage& storage, MicroOperandStorage& operands, const MicroPassContext& context)
    {
        if (!cache.built)
        {
            if (cache.branchScan && cache.branchScan->diamondScanUsable)
            {
                cache.scan.storage            = &storage;
                cache.scan.operands           = &operands;
                cache.scan.builder            = context.builder;
                cache.scan.borrowedBranchScan = cache.branchScan;
                cache.usable                  = true;
            }
            else
            {
                // A fresh table: clearing a kept one would cost its largest size ever, not this scan's.
                cache.scan.labelReferences = {};
                cache.usable               = prepareDiamondScan(cache.scan, storage, operands, context);
            }
            if (cache.usable)
                cache.scan.relocated = &cache.relocations->get(context);
            cache.built = true;
        }

        // Every transform that reads SSA installs its own state; none inherits the
        // one a previous transform left behind, whose storage is already gone.
        cache.scan.ssa = nullptr;
        return cache.usable ? &cache.scan : nullptr;
    }

    // The compared value is already available in a register before the
    // branch, so an arm that reloads the exact same cell can reuse it. This
    // exposes an ordinary two-copy diamond to the generic if-converter:
    //
    //     left  = [left address]          left  = [left address]
    //     right = [right address]         right = [right address]
    //     cmp left, right                 cmp left, right
    //     jcc .Lright                     jcc .Lright
    //     result = left                   result = left
    //     jmp .Ljoin                      jmp .Ljoin
    //   .Lright:                        .Lright:
    //     result = [right address]   ->    result = right
    //   .Ljoin:                         .Ljoin:
    //
    // The source load must immediately feed the comparison, and no write or
    // call may occur before the reload. Keeping these constraints local makes
    // the memory equivalence independent of alias analysis.
    bool forwardComparedLoadIntoDiamondArm(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstrRef cmpRef = it.current;
            const MicroInstr&   cmp    = *it;
            if (cmp.op != MicroInstrOpcode::CmpRegReg || scan.relocated->contains(cmpRef.get()))
                continue;
            const MicroInstrOperand* cmpOps = cmp.ops(operands);
            if (!cmpOps || (cmpOps[2].opBits != MicroOpBits::B32 && cmpOps[2].opBits != MicroOpBits::B64) ||
                !cmpOps[0].reg.isVirtualInt() || !cmpOps[1].reg.isVirtualInt())
                continue;

            MicroStorage::Iterator sourceLoadIt = it;
            --sourceLoadIt;
            const MicroInstrRef sourceLoadRef = sourceLoadIt.current;
            const MicroInstr*   sourceLoad    = sourceLoadRef.isValid() ? &*sourceLoadIt : nullptr;
            if (!sourceLoad)
                continue;
            const auto* sourceLoadOps = sourceLoad->ops(operands);
            if (sourceLoad->op != MicroInstrOpcode::LoadAmcRegMem || !sourceLoadOps ||
                scan.relocated->contains(sourceLoadRef.get()) || sourceLoadOps[0].reg != cmpOps[1].reg ||
                sourceLoadOps[3].opBits != cmpOps[2].opBits)
                continue;

            MicroStorage::Iterator jumpIt = it;
            ++jumpIt;
            const MicroInstrRef jumpRef = jumpIt.current;
            const MicroInstr*   jump    = jumpRef.isValid() ? &*jumpIt : nullptr;
            if (!jump)
                continue;
            const auto* jumpOps = jump->ops(operands);
            if (jump->op != MicroInstrOpcode::JumpCond || !jumpOps ||
                jumpOps[0].cpuCond == MicroCond::Unconditional || !conditionSupportsConditionalMove(jumpOps[0].cpuCond) ||
                scan.relocated->contains(jumpRef.get()))
                continue;

            MicroStorage::Iterator fallthroughIt = jumpIt;
            ++fallthroughIt;
            const MicroInstrRef fallthroughRef = fallthroughIt.current;
            const MicroInstr*   fallthrough    = fallthroughRef.isValid() ? &*fallthroughIt : nullptr;
            if (!fallthrough)
                continue;
            const auto* fallthroughOps = fallthrough->ops(operands);
            if (fallthrough->op != MicroInstrOpcode::LoadRegReg || !fallthroughOps ||
                fallthroughOps[1].reg != cmpOps[0].reg || fallthroughOps[2].opBits != cmpOps[2].opBits ||
                scan.relocated->contains(fallthroughRef.get()))
                continue;

            MicroStorage::Iterator joinJumpIt = fallthroughIt;
            ++joinJumpIt;
            const MicroInstrRef joinJumpRef = joinJumpIt.current;
            const MicroInstr*   joinJump    = joinJumpRef.isValid() ? &*joinJumpIt : nullptr;
            if (!joinJump)
                continue;
            if (joinJump->op != MicroInstrOpcode::JumpCond || scan.relocated->contains(joinJumpRef.get()))
                continue;
            const auto* joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            uint32_t armLabelId  = 0;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(armLabelId, *jump, jumpOps) ||
                !tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || armLabelId == joinLabelId)
                continue;
            if (scan.labelReferenceCount(armLabelId) != 1)
                continue;

            MicroStorage::Iterator armLabelIt = joinJumpIt;
            ++armLabelIt;
            const MicroInstrRef armLabelRef = armLabelIt.current;
            const MicroInstr*   armLabel    = armLabelRef.isValid() ? &*armLabelIt : nullptr;
            if (!armLabel)
                continue;
            uint32_t foundLabelId = 0;
            if (armLabel->op != MicroInstrOpcode::Label || scan.relocated->contains(armLabelRef.get()) ||
                !tryGetLabelId(foundLabelId, *armLabel, armLabel->ops(operands)) || foundLabelId != armLabelId)
                continue;

            MicroStorage::Iterator reloadIt = armLabelIt;
            ++reloadIt;
            const MicroInstrRef reloadRef = reloadIt.current;
            const MicroInstr*   reload    = reloadRef.isValid() ? &*reloadIt : nullptr;
            if (!reload)
                continue;
            const auto* reloadOps = reload->ops(operands);
            if (reload->op != MicroInstrOpcode::LoadAmcRegMem || !reloadOps ||
                scan.relocated->contains(reloadRef.get()) || reloadOps[0].reg != fallthroughOps[0].reg ||
                reloadOps[1].reg != sourceLoadOps[1].reg || reloadOps[2].reg != sourceLoadOps[2].reg ||
                reloadOps[3].opBits != sourceLoadOps[3].opBits || reloadOps[4].opBits != sourceLoadOps[4].opBits ||
                reloadOps[5].valueU64 != sourceLoadOps[5].valueU64 || reloadOps[6].valueU64 != sourceLoadOps[6].valueU64)
                continue;

            MicroStorage::Iterator joinLabelIt = reloadIt;
            ++joinLabelIt;
            const MicroInstrRef joinLabelRef = joinLabelIt.current;
            const MicroInstr*   joinLabel    = joinLabelRef.isValid() ? &*joinLabelIt : nullptr;
            if (!joinLabel || joinLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundLabelId, *joinLabel, joinLabel->ops(operands)) || foundLabelId != joinLabelId)
                continue;

            bool                   safe      = true;
            MicroStorage::Iterator betweenIt = sourceLoadIt;
            ++betweenIt;
            for (; betweenIt.current.isValid() && betweenIt.current != reloadRef; ++betweenIt)
            {
                const MicroInstr&    between = *betweenIt;
                const MicroInstrDef& info    = MicroInstr::info(between.op);
                if (info.flags.has(MicroInstrFlagsE::WritesMemory) || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    definesEitherRegister(between, operands, context.encoder, sourceLoadOps[1].reg, sourceLoadOps[2].reg))
                {
                    safe = false;
                    break;
                }
            }
            if (!safe)
                continue;

            MicroInstrOperand copyOps[3] = {};
            copyOps[0]                   = reloadOps[0];
            copyOps[1].reg               = cmpOps[1].reg;
            copyOps[2]                   = reloadOps[3];
            storage.insertDerivedBefore(operands, reloadRef, MicroInstrOpcode::LoadRegReg, copyOps);
            storage.erase(reloadRef);
            return true;
        }

        return false;
    }

    // Both subtraction arms of an absolute difference reload the values that
    // fed the comparison. Compute both register differences in straight-line
    // code, with the forward subtraction last so its flags also select the
    // result:
    //
    //     cmp left, right                  reverse = right
    //     jbe .Lreverse                    reverse -= left
    //     result = left - [right]   ->     result = left
    //     jmp .Ljoin                       result -= right
    //   .Lreverse:                         cmovbe result, reverse
    //     result = [right] - [left]
    //   .Ljoin:
    bool convertComparedLoadsSubtractDiamond(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        const auto sameAddress = [](const MicroInstrOperand* loadOps, const MicroInstrOperand* memoryOps) {
            return loadOps[1].reg == memoryOps[1].reg && loadOps[2].reg == memoryOps[2].reg &&
                   loadOps[3].opBits == memoryOps[3].opBits && loadOps[4].opBits == memoryOps[4].opBits &&
                   loadOps[5].valueU64 == memoryOps[5].valueU64 && loadOps[6].valueU64 == memoryOps[6].valueU64;
        };

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstrRef cmpRef = it.current;
            const MicroInstr&   cmp    = *it;
            if (cmp.op != MicroInstrOpcode::CmpRegReg || scan.relocated->contains(cmpRef.get()))
                continue;
            const MicroInstrOperand* cmpOps = cmp.ops(operands);
            if (!cmpOps || (cmpOps[2].opBits != MicroOpBits::B32 && cmpOps[2].opBits != MicroOpBits::B64))
                continue;

            MicroStorage::Iterator rightSourceIt = it;
            --rightSourceIt;
            const MicroInstrRef rightSourceRef = rightSourceIt.current;
            if (!rightSourceRef.isValid())
                continue;
            const MicroInstr*      rightSource  = &*rightSourceIt;
            MicroStorage::Iterator leftSourceIt = rightSourceIt;
            --leftSourceIt;
            const MicroInstrRef leftSourceRef = leftSourceIt.current;
            const MicroInstr*   leftSource    = leftSourceRef.isValid() ? &*leftSourceIt : nullptr;
            if (!leftSource)
                continue;
            const auto* rightSourceOps = rightSource->ops(operands);
            const auto* leftSourceOps  = leftSource->ops(operands);
            if (rightSource->op != MicroInstrOpcode::LoadAmcRegMem || !rightSourceOps ||
                leftSource->op != MicroInstrOpcode::LoadAmcRegMem || !leftSourceOps ||
                rightSourceOps[0].reg != cmpOps[1].reg || leftSourceOps[0].reg != cmpOps[0].reg ||
                rightSourceOps[3].opBits != cmpOps[2].opBits || leftSourceOps[3].opBits != cmpOps[2].opBits ||
                scan.relocated->contains(rightSourceRef.get()) || scan.relocated->contains(leftSourceRef.get()))
                continue;

            MicroStorage::Iterator jumpIt = it;
            ++jumpIt;
            const MicroInstrRef jumpRef = jumpIt.current;
            const MicroInstr*   jump    = jumpRef.isValid() ? &*jumpIt : nullptr;
            if (!jump)
                continue;
            const auto* jumpOps = jump->ops(operands);
            if (jump->op != MicroInstrOpcode::JumpCond || !jumpOps ||
                jumpOps[0].cpuCond == MicroCond::Unconditional || !conditionSupportsConditionalMove(jumpOps[0].cpuCond) ||
                scan.relocated->contains(jumpRef.get()))
                continue;

            MicroStorage::Iterator forwardCopyIt = jumpIt;
            ++forwardCopyIt;
            const MicroInstrRef forwardCopyRef = forwardCopyIt.current;
            const MicroInstr*   forwardCopy    = forwardCopyRef.isValid() ? &*forwardCopyIt : nullptr;
            if (!forwardCopy)
                continue;
            const auto* forwardCopyOps = forwardCopy->ops(operands);
            if (forwardCopy->op != MicroInstrOpcode::LoadRegReg || !forwardCopyOps ||
                forwardCopyOps[1].reg != cmpOps[0].reg || forwardCopyOps[2].opBits != cmpOps[2].opBits)
                continue;

            MicroStorage::Iterator forwardSubIt = forwardCopyIt;
            ++forwardSubIt;
            const MicroInstrRef forwardSubRef = forwardSubIt.current;
            const MicroInstr*   forwardSub    = forwardSubRef.isValid() ? &*forwardSubIt : nullptr;
            if (!forwardSub)
                continue;
            const auto* forwardSubOps = forwardSub->ops(operands);
            if (forwardSub->op != MicroInstrOpcode::OpBinaryRegAmcMem || !forwardSubOps ||
                forwardSubOps[0].reg != forwardCopyOps[0].reg || forwardSubOps[7].microOp != MicroOp::Subtract ||
                !sameAddress(rightSourceOps, forwardSubOps))
                continue;

            MicroStorage::Iterator forwardResultIt = forwardSubIt;
            ++forwardResultIt;
            const MicroInstrRef forwardResultRef = forwardResultIt.current;
            const MicroInstr*   forwardResult    = forwardResultRef.isValid() ? &*forwardResultIt : nullptr;
            if (!forwardResult)
                continue;
            const auto* forwardResultOps = forwardResult->ops(operands);
            if (forwardResult->op != MicroInstrOpcode::LoadRegReg || !forwardResultOps ||
                forwardResultOps[1].reg != forwardCopyOps[0].reg || forwardResultOps[2].opBits != cmpOps[2].opBits)
                continue;

            MicroStorage::Iterator joinJumpIt = forwardResultIt;
            ++joinJumpIt;
            const MicroInstrRef joinJumpRef = joinJumpIt.current;
            const MicroInstr*   joinJump    = joinJumpRef.isValid() ? &*joinJumpIt : nullptr;
            if (!joinJump)
                continue;
            if (joinJump->op != MicroInstrOpcode::JumpCond || scan.relocated->contains(joinJumpRef.get()))
                continue;
            const auto* joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            uint32_t armLabelId  = 0;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(armLabelId, *jump, jumpOps) ||
                !tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || armLabelId == joinLabelId)
                continue;
            if (scan.labelReferenceCount(armLabelId) != 1)
                continue;

            MicroStorage::Iterator armLabelIt = joinJumpIt;
            ++armLabelIt;
            const MicroInstrRef armLabelRef = armLabelIt.current;
            const MicroInstr*   armLabel    = armLabelRef.isValid() ? &*armLabelIt : nullptr;
            if (!armLabel)
                continue;
            uint32_t foundLabelId = 0;
            if (armLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundLabelId, *armLabel, armLabel->ops(operands)) || foundLabelId != armLabelId)
                continue;

            MicroStorage::Iterator reverseLoadIt = armLabelIt;
            ++reverseLoadIt;
            const MicroInstrRef reverseLoadRef = reverseLoadIt.current;
            const MicroInstr*   reverseLoad    = reverseLoadRef.isValid() ? &*reverseLoadIt : nullptr;
            if (!reverseLoad)
                continue;
            const auto* reverseLoadOps = reverseLoad->ops(operands);
            if (reverseLoad->op != MicroInstrOpcode::LoadAmcRegMem || !reverseLoadOps ||
                !sameAddress(rightSourceOps, reverseLoadOps))
                continue;

            MicroStorage::Iterator reverseSubIt = reverseLoadIt;
            ++reverseSubIt;
            const MicroInstrRef reverseSubRef = reverseSubIt.current;
            const MicroInstr*   reverseSub    = reverseSubRef.isValid() ? &*reverseSubIt : nullptr;
            if (!reverseSub)
                continue;
            const auto* reverseSubOps = reverseSub->ops(operands);
            if (reverseSub->op != MicroInstrOpcode::OpBinaryRegAmcMem || !reverseSubOps ||
                reverseSubOps[0].reg != reverseLoadOps[0].reg || reverseSubOps[7].microOp != MicroOp::Subtract ||
                !sameAddress(leftSourceOps, reverseSubOps))
                continue;

            MicroStorage::Iterator reverseResultIt = reverseSubIt;
            ++reverseResultIt;
            const MicroInstrRef reverseResultRef = reverseResultIt.current;
            const MicroInstr*   reverseResult    = reverseResultRef.isValid() ? &*reverseResultIt : nullptr;
            if (!reverseResult)
                continue;
            const auto* reverseResultOps = reverseResult->ops(operands);
            if (reverseResult->op != MicroInstrOpcode::LoadRegReg || !reverseResultOps ||
                reverseResultOps[0].reg != forwardResultOps[0].reg || reverseResultOps[1].reg != reverseLoadOps[0].reg ||
                reverseResultOps[2].opBits != cmpOps[2].opBits)
                continue;

            MicroStorage::Iterator joinLabelIt = reverseResultIt;
            ++joinLabelIt;
            const MicroInstrRef joinLabelRef = joinLabelIt.current;
            const MicroInstr*   joinLabel    = joinLabelRef.isValid() ? &*joinLabelIt : nullptr;
            if (!joinLabel || joinLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundLabelId, *joinLabel, joinLabel->ops(operands)) || foundLabelId != joinLabelId)
                continue;

            MicroInstrOperand reverseCopyOps[3];
            reverseCopyOps[0]     = reverseLoadOps[0];
            reverseCopyOps[1].reg = cmpOps[1].reg;
            reverseCopyOps[2]     = cmpOps[2];
            MicroInstrOperand reverseRegOps[4];
            reverseRegOps[0]         = reverseSubOps[0];
            reverseRegOps[1].reg     = cmpOps[0].reg;
            reverseRegOps[2]         = cmpOps[2];
            reverseRegOps[3].microOp = MicroOp::Subtract;
            MicroInstrOperand resultCopyOps[3];
            resultCopyOps[0]     = forwardResultOps[0];
            resultCopyOps[1].reg = cmpOps[0].reg;
            resultCopyOps[2]     = cmpOps[2];
            MicroInstrOperand resultSubOps[4];
            resultSubOps[0]         = forwardResultOps[0];
            resultSubOps[1].reg     = cmpOps[1].reg;
            resultSubOps[2]         = cmpOps[2];
            resultSubOps[3].microOp = MicroOp::Subtract;
            MicroInstrOperand selectOps[4];
            selectOps[0] = forwardResultOps[0];
            selectOps[1] = reverseLoadOps[0];
            selectOps[2] = jumpOps[0];
            selectOps[3] = cmpOps[2];

            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadRegReg, reverseCopyOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::OpBinaryRegReg, reverseRegOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadRegReg, resultCopyOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::OpBinaryRegReg, resultSubOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadCondRegReg, selectOps);
            storage.erase(cmpRef);
            storage.erase(jumpRef);
            storage.erase(forwardCopyRef);
            storage.erase(forwardSubRef);
            storage.erase(forwardResultRef);
            storage.erase(joinJumpRef);
            storage.erase(armLabelRef);
            storage.erase(reverseLoadRef);
            storage.erase(reverseSubRef);
            storage.erase(reverseResultRef);
            return true;
        }

        return false;
    }

    struct IndexedDiamondCell
    {
        MicroInstrRef atRef = MicroInstrRef::invalid();
        MicroReg      base  = MicroReg::invalid();
        MicroReg      index = MicroReg::invalid();
        MicroOpBits   bits  = MicroOpBits::Zero;
        uint64_t      mul   = 0;
        uint64_t      add   = 0;
    };

    bool matchIndexedDiamondCell(IndexedDiamondCell& out, const MicroSsaState& ssa, const MicroOperandStorage& operands, MicroInstrRef ref, const MicroInstr& inst)
    {
        const MicroInstrOperand* ops = inst.ops(operands);
        if (!ops)
            return false;

        if (inst.op == MicroInstrOpcode::LoadAmcRegMem)
        {
            if (ops[4].opBits != MicroOpBits::B64)
                return false;
            out = {.atRef = ref, .base = ops[1].reg, .index = ops[2].reg, .bits = ops[3].opBits, .mul = ops[5].valueU64, .add = ops[6].valueU64};
            return true;
        }

        if (inst.op != MicroInstrOpcode::LoadRegMem || ops[3].valueU64 != 0)
            return false;
        const MicroSsaState::ReachingDef address = ssa.reachingDef(ops[1].reg, ref);
        if (!address.valid() || address.isPhi || !address.inst || address.inst->op != MicroInstrOpcode::LoadAddrAmcRegMem)
            return false;
        const MicroInstrOperand* addressOps = address.inst->ops(operands);
        if (!addressOps || addressOps[3].opBits != MicroOpBits::B64 || addressOps[4].opBits != MicroOpBits::B64)
            return false;
        out = {.atRef = address.instRef, .base = addressOps[1].reg, .index = addressOps[2].reg, .bits = ops[2].opBits, .mul = addressOps[5].valueU64, .add = addressOps[6].valueU64};
        return true;
    }

    bool sameIndexedDiamondCell(const IndexedDiamondCell& left, const IndexedDiamondCell& right, const MicroSsaState& ssa)
    {
        if (left.bits != right.bits || left.mul != right.mul || left.add != right.add)
            return false;
        const uint32_t leftBase = ssa.reachingValueId(left.base, left.atRef);
        if (leftBase == MicroSsaState::K_INVALID_VALUE || leftBase != ssa.reachingValueId(right.base, right.atRef))
            return false;
        const uint32_t leftIndex = ssa.reachingValueId(left.index, left.atRef);
        return leftIndex != MicroSsaState::K_INVALID_VALUE && leftIndex == ssa.reachingValueId(right.index, right.atRef);
    }

    // A narrow saturating subtraction can repeat both indexed reads in its
    // subtracting arm after the comparison already proved the reads safe. Keep
    // those values in zero-extended registers and select the difference from
    // the subtraction flags instead of retaining the load-bearing diamond.
    bool convertComparedMemoryNarrowSaturatingSubtract(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, MicroSsaState& localSsaState, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstrRef cmpRef = it.current;
            const MicroInstr&   cmp    = *it;
            if (cmp.op != MicroInstrOpcode::CmpAmcReg || scan.relocated->contains(cmpRef.get()))
                continue;
            const MicroInstrOperand* cmpOps = cmp.ops(operands);
            if (!cmpOps || (cmpOps[4].opBits != MicroOpBits::B8 && cmpOps[4].opBits != MicroOpBits::B16) ||
                cmpOps[3].opBits != MicroOpBits::B64)
                continue;
            const MicroOpBits bits = cmpOps[4].opBits;

            MicroStorage::Iterator rightSourceIt = it;
            --rightSourceIt;
            const MicroInstrRef rightSourceRef = rightSourceIt.current;
            const MicroInstr*   rightSource    = rightSourceRef.isValid() ? &*rightSourceIt : nullptr;
            if (!rightSource)
                continue;
            const auto* rightSourceOps = rightSource->ops(operands);
            if (rightSource->op != MicroInstrOpcode::LoadAmcRegMem || !rightSourceOps ||
                rightSourceOps[0].reg != cmpOps[2].reg || rightSourceOps[3].opBits != bits ||
                rightSourceOps[4].opBits != MicroOpBits::B64 || scan.relocated->contains(rightSourceRef.get()))
                continue;

            MicroStorage::Iterator jumpIt = it;
            ++jumpIt;
            const MicroInstrRef jumpRef = jumpIt.current;
            const MicroInstr*   jump    = jumpRef.isValid() ? &*jumpIt : nullptr;
            if (!jump)
                continue;
            const auto* jumpOps = jump->ops(operands);
            if (jump->op != MicroInstrOpcode::JumpCond || !jumpOps ||
                jumpOps[0].cpuCond != MicroCond::AboveOrEqual || scan.relocated->contains(jumpRef.get()))
                continue;

            MicroStorage::Iterator zeroIt = jumpIt;
            ++zeroIt;
            const MicroInstrRef zeroRef = zeroIt.current;
            const MicroInstr*   zero    = zeroRef.isValid() ? &*zeroIt : nullptr;
            if (!zero)
                continue;
            const auto* zeroOps = zero->ops(operands);
            if (zero->op != MicroInstrOpcode::LoadRegImm || !zeroOps || zeroOps[2].valueU64 != 0 ||
                !zeroOps[0].reg.isVirtualInt() || scan.relocated->contains(zeroRef.get()))
                continue;

            MicroStorage::Iterator joinJumpIt = zeroIt;
            ++joinJumpIt;
            const MicroInstrRef joinJumpRef = joinJumpIt.current;
            const MicroInstr*   joinJump    = joinJumpRef.isValid() ? &*joinJumpIt : nullptr;
            if (!joinJump)
                continue;
            if (joinJump->op != MicroInstrOpcode::JumpCond || scan.relocated->contains(joinJumpRef.get()))
                continue;
            const auto* joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            uint32_t armLabelId  = 0;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(armLabelId, *jump, jumpOps) ||
                !tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || armLabelId == joinLabelId)
                continue;
            if (scan.labelReferenceCount(armLabelId) != 1)
                continue;

            MicroStorage::Iterator armLabelIt = joinJumpIt;
            ++armLabelIt;
            const MicroInstrRef armLabelRef = armLabelIt.current;
            const MicroInstr*   armLabel    = armLabelRef.isValid() ? &*armLabelIt : nullptr;
            if (!armLabel)
                continue;
            uint32_t foundLabelId = 0;
            if (armLabel->op != MicroInstrOpcode::Label || scan.relocated->contains(armLabelRef.get()) ||
                !tryGetLabelId(foundLabelId, *armLabel, armLabel->ops(operands)) || foundLabelId != armLabelId)
                continue;

            MicroStorage::Iterator leftLoadIt = armLabelIt;
            ++leftLoadIt;
            const MicroInstrRef leftLoadRef = leftLoadIt.current;
            const MicroInstr*   leftLoad    = leftLoadRef.isValid() ? &*leftLoadIt : nullptr;
            if (!leftLoad)
                continue;
            const auto*            leftLoadOps = leftLoad->ops(operands);
            MicroStorage::Iterator rightLoadIt = leftLoadIt;
            ++rightLoadIt;
            const MicroInstrRef rightLoadRef = rightLoadIt.current;
            const MicroInstr*   rightLoad    = rightLoadRef.isValid() ? &*rightLoadIt : nullptr;
            if (!rightLoad)
                continue;
            const auto*            rightLoadOps = rightLoad->ops(operands);
            MicroStorage::Iterator subIt        = rightLoadIt;
            ++subIt;
            const MicroInstrRef subRef = subIt.current;
            const MicroInstr*   sub    = subRef.isValid() ? &*subIt : nullptr;
            if (!sub)
                continue;
            const auto* subOps = sub->ops(operands);
            if (!leftLoadOps || !rightLoadOps || sub->op != MicroInstrOpcode::OpBinaryRegReg || !subOps ||
                subOps[0].reg != leftLoadOps[0].reg || subOps[1].reg != rightLoadOps[0].reg ||
                subOps[2].opBits != bits || subOps[3].microOp != MicroOp::Subtract)
                continue;

            MicroStorage::Iterator resultCopyIt = subIt;
            ++resultCopyIt;
            const MicroInstrRef resultCopyRef = resultCopyIt.current;
            const MicroInstr*   resultCopy    = resultCopyRef.isValid() ? &*resultCopyIt : nullptr;
            if (!resultCopy)
                continue;
            const auto* resultCopyOps = resultCopy->ops(operands);
            if (resultCopy->op != MicroInstrOpcode::LoadRegReg || !resultCopyOps ||
                resultCopyOps[0].reg != zeroOps[0].reg || resultCopyOps[1].reg != leftLoadOps[0].reg)
                continue;

            MicroStorage::Iterator joinLabelIt = resultCopyIt;
            ++joinLabelIt;
            const MicroInstrRef joinLabelRef = joinLabelIt.current;
            const MicroInstr*   joinLabel    = joinLabelRef.isValid() ? &*joinLabelIt : nullptr;
            if (!joinLabel || joinLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundLabelId, *joinLabel, joinLabel->ops(operands)) || foundLabelId != joinLabelId)
                continue;

            MicroStorage::Iterator finalExtendIt = joinLabelIt;
            ++finalExtendIt;
            const MicroInstrRef finalExtendRef = finalExtendIt.current;
            const MicroInstr*   finalExtend    = finalExtendRef.isValid() ? &*finalExtendIt : nullptr;
            if (!finalExtend)
                continue;
            const auto* finalExtendOps = finalExtend->ops(operands);
            if (finalExtend->op != MicroInstrOpcode::LoadZeroExtRegReg || !finalExtendOps ||
                finalExtendOps[1].reg != zeroOps[0].reg || finalExtendOps[2].opBits != MicroOpBits::B64 ||
                finalExtendOps[3].opBits != bits)
                continue;

            const MicroSsaState* ssa = MicroSsaState::ensureFor(context, localSsaState);
            if (!ssa || !ssa->isValid())
                return false;
            IndexedDiamondCell sourceCell;
            IndexedDiamondCell leftCell;
            IndexedDiamondCell rightCell;
            if (!matchIndexedDiamondCell(sourceCell, *ssa, operands, rightSourceRef, *rightSource) ||
                !matchIndexedDiamondCell(leftCell, *ssa, operands, leftLoadRef, *leftLoad) ||
                !matchIndexedDiamondCell(rightCell, *ssa, operands, rightLoadRef, *rightLoad))
                continue;
            const IndexedDiamondCell comparedCell = {.atRef = cmpRef, .base = cmpOps[0].reg, .index = cmpOps[1].reg, .bits = bits, .mul = cmpOps[5].valueU64, .add = cmpOps[6].valueU64};
            if (!sameIndexedDiamondCell(comparedCell, leftCell, *ssa) || !sameIndexedDiamondCell(sourceCell, rightCell, *ssa))
                continue;

            MicroInstrOperand widenedRightOps[7];
            std::copy_n(rightSourceOps, 7, widenedRightOps);
            widenedRightOps[3].opBits = MicroOpBits::B32;
            widenedRightOps[4].opBits = bits;
            MicroInstrOperand widenedLeftOps[7];
            widenedLeftOps[0]        = leftLoadOps[0];
            widenedLeftOps[1]        = cmpOps[0];
            widenedLeftOps[2]        = cmpOps[1];
            widenedLeftOps[3].opBits = MicroOpBits::B32;
            widenedLeftOps[4].opBits = bits;
            widenedLeftOps[5]        = cmpOps[5];
            widenedLeftOps[6]        = cmpOps[6];
            MicroInstrOperand clearOps[2];
            clearOps[0]        = zeroOps[0];
            clearOps[1].opBits = MicroOpBits::B32;
            MicroInstrOperand subtractOps[4];
            subtractOps[0]         = leftLoadOps[0];
            subtractOps[1]         = rightSourceOps[0];
            subtractOps[2].opBits  = MicroOpBits::B32;
            subtractOps[3].microOp = MicroOp::Subtract;
            MicroInstrOperand selectOps[4];
            selectOps[0]         = zeroOps[0];
            selectOps[1]         = leftLoadOps[0];
            selectOps[2].cpuCond = MicroCond::AboveOrEqual;
            selectOps[3].opBits  = MicroOpBits::B32;
            MicroInstrOperand returnOps[3];
            returnOps[0]        = finalExtendOps[0];
            returnOps[1]        = zeroOps[0];
            returnOps[2].opBits = MicroOpBits::B32;

            storage.insertDerivedBefore(operands, rightSourceRef, MicroInstrOpcode::LoadZeroExtAmcRegMem, widenedRightOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadZeroExtAmcRegMem, widenedLeftOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::ClearReg, clearOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::OpBinaryRegReg, subtractOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadCondRegReg, selectOps);
            storage.insertDerivedBefore(operands, finalExtendRef, MicroInstrOpcode::LoadRegReg, returnOps);
            storage.erase(rightSourceRef);
            storage.erase(cmpRef);
            storage.erase(jumpRef);
            storage.erase(zeroRef);
            storage.erase(joinJumpRef);
            storage.erase(armLabelRef);
            storage.erase(leftLoadRef);
            storage.erase(rightLoadRef);
            storage.erase(subRef);
            storage.erase(resultCopyRef);
            storage.erase(finalExtendRef);
            return true;
        }

        return false;
    }

    // Repeated indexed expressions can spell both arms of a narrow absolute
    // difference as fresh loads even though the comparison already loaded the
    // same cells. Reuse the compared values, compute both non-wrapping choices
    // in 32 bits, and select from the flags of left minus right.
    bool convertRepeatedLoadNarrowAbsoluteDifference(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, MicroSsaState& localSsaState, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstrRef cmpRef = it.current;
            const MicroInstr&   cmp    = *it;
            if (cmp.op != MicroInstrOpcode::CmpRegReg || scan.relocated->contains(cmpRef.get()))
                continue;
            const MicroInstrOperand* cmpOps = cmp.ops(operands);
            if (!cmpOps || (cmpOps[2].opBits != MicroOpBits::B8 && cmpOps[2].opBits != MicroOpBits::B16))
                continue;
            const MicroOpBits bits = cmpOps[2].opBits;

            MicroStorage::Iterator rightSourceIt = it;
            --rightSourceIt;
            const MicroInstrRef rightSourceRef = rightSourceIt.current;
            if (!rightSourceRef.isValid())
                continue;
            const MicroInstr*      rightSource  = &*rightSourceIt;
            MicroStorage::Iterator leftSourceIt = rightSourceIt;
            --leftSourceIt;
            const MicroInstrRef leftSourceRef = leftSourceIt.current;
            const MicroInstr*   leftSource    = leftSourceRef.isValid() ? &*leftSourceIt : nullptr;
            if (!leftSource)
                continue;
            const auto* rightSourceOps = rightSource->ops(operands);
            const auto* leftSourceOps  = leftSource->ops(operands);
            if (rightSource->op != MicroInstrOpcode::LoadAmcRegMem || !rightSourceOps ||
                leftSource->op != MicroInstrOpcode::LoadAmcRegMem || !leftSourceOps ||
                rightSourceOps[0].reg != cmpOps[1].reg || leftSourceOps[0].reg != cmpOps[0].reg ||
                rightSourceOps[3].opBits != bits || leftSourceOps[3].opBits != bits ||
                rightSourceOps[4].opBits != MicroOpBits::B64 || leftSourceOps[4].opBits != MicroOpBits::B64 ||
                scan.relocated->contains(rightSourceRef.get()) || scan.relocated->contains(leftSourceRef.get()))
                continue;

            MicroStorage::Iterator jumpIt = it;
            ++jumpIt;
            const MicroInstrRef jumpRef = jumpIt.current;
            const MicroInstr*   jump    = jumpRef.isValid() ? &*jumpIt : nullptr;
            if (!jump)
                continue;
            const auto* jumpOps = jump->ops(operands);
            if (jump->op != MicroInstrOpcode::JumpCond || !jumpOps ||
                jumpOps[0].cpuCond != MicroCond::AboveOrEqual || scan.relocated->contains(jumpRef.get()))
                continue;

            MicroStorage::Iterator forwardCopyIt = jumpIt;
            ++forwardCopyIt;
            const MicroInstrRef forwardCopyRef = forwardCopyIt.current;
            const MicroInstr*   forwardCopy    = forwardCopyRef.isValid() ? &*forwardCopyIt : nullptr;
            if (!forwardCopy)
                continue;
            const auto* forwardCopyOps = forwardCopy->ops(operands);
            if (forwardCopy->op != MicroInstrOpcode::LoadRegReg || !forwardCopyOps ||
                forwardCopyOps[1].reg != cmpOps[1].reg)
                continue;

            MicroStorage::Iterator forwardLoadIt = forwardCopyIt;
            ++forwardLoadIt;
            const MicroInstrRef forwardLoadRef = forwardLoadIt.current;
            const MicroInstr*   forwardLoad    = forwardLoadRef.isValid() ? &*forwardLoadIt : nullptr;
            if (!forwardLoad)
                continue;
            const auto*            forwardLoadOps = forwardLoad->ops(operands);
            MicroStorage::Iterator forwardSubIt   = forwardLoadIt;
            ++forwardSubIt;
            const MicroInstrRef forwardSubRef = forwardSubIt.current;
            const MicroInstr*   forwardSub    = forwardSubRef.isValid() ? &*forwardSubIt : nullptr;
            if (!forwardSub)
                continue;
            const auto* forwardSubOps = forwardSub->ops(operands);
            if (!forwardLoadOps || forwardSub->op != MicroInstrOpcode::OpBinaryRegReg || !forwardSubOps ||
                forwardSubOps[0].reg != forwardCopyOps[0].reg || forwardSubOps[1].reg != forwardLoadOps[0].reg ||
                forwardSubOps[2].opBits != bits || forwardSubOps[3].microOp != MicroOp::Subtract)
                continue;

            MicroStorage::Iterator forwardResultIt = forwardSubIt;
            ++forwardResultIt;
            const MicroInstrRef forwardResultRef = forwardResultIt.current;
            const MicroInstr*   forwardResult    = forwardResultRef.isValid() ? &*forwardResultIt : nullptr;
            if (!forwardResult)
                continue;
            const auto* forwardResultOps = forwardResult->ops(operands);
            if (forwardResult->op != MicroInstrOpcode::LoadRegReg || !forwardResultOps ||
                forwardResultOps[1].reg != forwardCopyOps[0].reg)
                continue;

            MicroStorage::Iterator joinJumpIt = forwardResultIt;
            ++joinJumpIt;
            const MicroInstrRef joinJumpRef = joinJumpIt.current;
            const MicroInstr*   joinJump    = joinJumpRef.isValid() ? &*joinJumpIt : nullptr;
            if (!joinJump)
                continue;
            if (joinJump->op != MicroInstrOpcode::JumpCond || scan.relocated->contains(joinJumpRef.get()))
                continue;
            const auto* joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            uint32_t armLabelId  = 0;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(armLabelId, *jump, jumpOps) ||
                !tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || armLabelId == joinLabelId)
                continue;
            if (scan.labelReferenceCount(armLabelId) != 1)
                continue;

            MicroStorage::Iterator armLabelIt = joinJumpIt;
            ++armLabelIt;
            const MicroInstrRef armLabelRef = armLabelIt.current;
            const MicroInstr*   armLabel    = armLabelRef.isValid() ? &*armLabelIt : nullptr;
            if (!armLabel)
                continue;
            uint32_t foundLabelId = 0;
            if (armLabel->op != MicroInstrOpcode::Label || scan.relocated->contains(armLabelRef.get()) ||
                !tryGetLabelId(foundLabelId, *armLabel, armLabel->ops(operands)) || foundLabelId != armLabelId)
                continue;

            MicroStorage::Iterator reverseLeftIt = armLabelIt;
            ++reverseLeftIt;
            const MicroInstrRef reverseLeftRef = reverseLeftIt.current;
            const MicroInstr*   reverseLeft    = reverseLeftRef.isValid() ? &*reverseLeftIt : nullptr;
            if (!reverseLeft)
                continue;
            const auto*            reverseLeftOps = reverseLeft->ops(operands);
            MicroStorage::Iterator reverseRightIt = reverseLeftIt;
            ++reverseRightIt;
            const MicroInstrRef reverseRightRef = reverseRightIt.current;
            const MicroInstr*   reverseRight    = reverseRightRef.isValid() ? &*reverseRightIt : nullptr;
            if (!reverseRight)
                continue;
            const auto*            reverseRightOps = reverseRight->ops(operands);
            MicroStorage::Iterator reverseSubIt    = reverseRightIt;
            ++reverseSubIt;
            const MicroInstrRef reverseSubRef = reverseSubIt.current;
            const MicroInstr*   reverseSub    = reverseSubRef.isValid() ? &*reverseSubIt : nullptr;
            if (!reverseSub)
                continue;
            const auto* reverseSubOps = reverseSub->ops(operands);
            if (!reverseLeftOps || !reverseRightOps || reverseSub->op != MicroInstrOpcode::OpBinaryRegReg || !reverseSubOps ||
                reverseSubOps[0].reg != reverseLeftOps[0].reg || reverseSubOps[1].reg != reverseRightOps[0].reg ||
                reverseSubOps[2].opBits != bits || reverseSubOps[3].microOp != MicroOp::Subtract)
                continue;

            MicroStorage::Iterator reverseResultIt = reverseSubIt;
            ++reverseResultIt;
            const MicroInstrRef reverseResultRef = reverseResultIt.current;
            const MicroInstr*   reverseResult    = reverseResultRef.isValid() ? &*reverseResultIt : nullptr;
            if (!reverseResult)
                continue;
            const auto* reverseResultOps = reverseResult->ops(operands);
            if (reverseResult->op != MicroInstrOpcode::LoadRegReg || !reverseResultOps ||
                reverseResultOps[0].reg != forwardResultOps[0].reg || reverseResultOps[1].reg != reverseLeftOps[0].reg)
                continue;

            MicroStorage::Iterator joinLabelIt = reverseResultIt;
            ++joinLabelIt;
            const MicroInstrRef joinLabelRef = joinLabelIt.current;
            const MicroInstr*   joinLabel    = joinLabelRef.isValid() ? &*joinLabelIt : nullptr;
            if (!joinLabel || joinLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundLabelId, *joinLabel, joinLabel->ops(operands)) || foundLabelId != joinLabelId)
                continue;
            MicroStorage::Iterator finalExtendIt = joinLabelIt;
            ++finalExtendIt;
            const MicroInstrRef finalExtendRef = finalExtendIt.current;
            const MicroInstr*   finalExtend    = finalExtendRef.isValid() ? &*finalExtendIt : nullptr;
            if (!finalExtend)
                continue;
            const auto* finalExtendOps = finalExtend->ops(operands);
            if (finalExtend->op != MicroInstrOpcode::LoadZeroExtRegReg || !finalExtendOps ||
                finalExtendOps[1].reg != forwardResultOps[0].reg || finalExtendOps[2].opBits != MicroOpBits::B64 ||
                finalExtendOps[3].opBits != bits)
                continue;

            const MicroSsaState* ssa = MicroSsaState::ensureFor(context, localSsaState);
            if (!ssa || !ssa->isValid())
                return false;
            IndexedDiamondCell leftSourceCell;
            IndexedDiamondCell rightSourceCell;
            IndexedDiamondCell forwardLeftCell;
            IndexedDiamondCell reverseLeftCell;
            IndexedDiamondCell reverseRightCell;
            if (!matchIndexedDiamondCell(leftSourceCell, *ssa, operands, leftSourceRef, *leftSource) ||
                !matchIndexedDiamondCell(rightSourceCell, *ssa, operands, rightSourceRef, *rightSource) ||
                !matchIndexedDiamondCell(forwardLeftCell, *ssa, operands, forwardLoadRef, *forwardLoad) ||
                !matchIndexedDiamondCell(reverseLeftCell, *ssa, operands, reverseLeftRef, *reverseLeft) ||
                !matchIndexedDiamondCell(reverseRightCell, *ssa, operands, reverseRightRef, *reverseRight))
                continue;
            if (!sameIndexedDiamondCell(leftSourceCell, forwardLeftCell, *ssa) ||
                !sameIndexedDiamondCell(leftSourceCell, reverseLeftCell, *ssa) ||
                !sameIndexedDiamondCell(rightSourceCell, reverseRightCell, *ssa))
                continue;

            MicroInstrOperand widenedLeftOps[7];
            MicroInstrOperand widenedRightOps[7];
            std::copy_n(leftSourceOps, 7, widenedLeftOps);
            std::copy_n(rightSourceOps, 7, widenedRightOps);
            widenedLeftOps[3].opBits  = MicroOpBits::B32;
            widenedLeftOps[4].opBits  = bits;
            widenedRightOps[3].opBits = MicroOpBits::B32;
            widenedRightOps[4].opBits = bits;
            MicroInstrOperand forwardCopyNewOps[3];
            forwardCopyNewOps[0]        = forwardCopyOps[0];
            forwardCopyNewOps[1]        = rightSourceOps[0];
            forwardCopyNewOps[2].opBits = MicroOpBits::B32;
            MicroInstrOperand forwardSubNewOps[4];
            forwardSubNewOps[0]         = forwardCopyOps[0];
            forwardSubNewOps[1]         = leftSourceOps[0];
            forwardSubNewOps[2].opBits  = MicroOpBits::B32;
            forwardSubNewOps[3].microOp = MicroOp::Subtract;
            MicroInstrOperand resultCopyOps[3];
            resultCopyOps[0]        = forwardResultOps[0];
            resultCopyOps[1]        = leftSourceOps[0];
            resultCopyOps[2].opBits = MicroOpBits::B32;
            MicroInstrOperand resultSubOps[4];
            resultSubOps[0]         = forwardResultOps[0];
            resultSubOps[1]         = rightSourceOps[0];
            resultSubOps[2].opBits  = MicroOpBits::B32;
            resultSubOps[3].microOp = MicroOp::Subtract;
            MicroInstrOperand selectOps[4];
            selectOps[0]         = forwardResultOps[0];
            selectOps[1]         = forwardCopyOps[0];
            selectOps[2].cpuCond = MicroCond::Below;
            selectOps[3].opBits  = MicroOpBits::B32;
            MicroInstrOperand returnOps[3];
            returnOps[0]        = finalExtendOps[0];
            returnOps[1]        = forwardResultOps[0];
            returnOps[2].opBits = MicroOpBits::B32;

            storage.insertDerivedBefore(operands, leftSourceRef, MicroInstrOpcode::LoadZeroExtAmcRegMem, widenedLeftOps);
            storage.insertDerivedBefore(operands, rightSourceRef, MicroInstrOpcode::LoadZeroExtAmcRegMem, widenedRightOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadRegReg, forwardCopyNewOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::OpBinaryRegReg, forwardSubNewOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadRegReg, resultCopyOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::OpBinaryRegReg, resultSubOps);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadCondRegReg, selectOps);
            storage.insertDerivedBefore(operands, finalExtendRef, MicroInstrOpcode::LoadRegReg, returnOps);
            storage.erase(leftSourceRef);
            storage.erase(rightSourceRef);
            storage.erase(cmpRef);
            storage.erase(jumpRef);
            storage.erase(forwardCopyRef);
            storage.erase(forwardLoadRef);
            storage.erase(forwardSubRef);
            storage.erase(forwardResultRef);
            storage.erase(joinJumpRef);
            storage.erase(armLabelRef);
            storage.erase(reverseLeftRef);
            storage.erase(reverseRightRef);
            storage.erase(reverseSubRef);
            storage.erase(reverseResultRef);
            storage.erase(finalExtendRef);
            return true;
        }

        return false;
    }

    // A comparison already reads this exact cell on every path, so reusing a
    // register load for the arm cannot introduce a fault:
    //
    //     cmp [base+index*scale], imm      result = [base+index*scale]
    //     jcc .Lload                 ->    cmp result, imm
    //     result = fallback                cmov!cc result, fallback
    //     jmp .Ljoin
    //   .Lload:
    //     result = [base+index*scale]
    //   .Ljoin:
    //
    // This is the common `cell == 0 ? fallback : cell` shape. General diamond
    // conversion deliberately cannot speculate loads, while this one is safe
    // because the preceding memory compare performed the same access.
    bool convertComparedLoadDiamond(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstrRef cmpRef = it.current;
            const MicroInstr&   cmp    = *it;
            if (cmp.op != MicroInstrOpcode::CmpAmcImm || scan.relocated->contains(cmpRef.get()))
                continue;
            const MicroInstrOperand* cmpOps = cmp.ops(operands);
            if (!cmpOps)
                continue;

            MicroStorage::Iterator jumpIt = it;
            ++jumpIt;
            const MicroInstrRef jumpRef = jumpIt.current;
            const MicroInstr*   jump    = jumpIt.current.isValid() ? &*jumpIt : nullptr;
            if (!jump)
                continue;
            const auto* jumpOps = jump->ops(operands);
            if (jump->op != MicroInstrOpcode::JumpCond || !jumpOps ||
                jumpOps[0].cpuCond == MicroCond::Unconditional || !conditionSupportsConditionalMove(jumpOps[0].cpuCond) ||
                scan.relocated->contains(jumpRef.get()))
                continue;

            MicroStorage::Iterator fallthroughIt = jumpIt;
            ++fallthroughIt;
            const MicroInstrRef fallthroughRef = fallthroughIt.current;
            const MicroInstr*   fallthrough    = fallthroughIt.current.isValid() ? &*fallthroughIt : nullptr;
            if (!fallthrough)
                continue;
            const auto* fallthroughOps       = fallthrough->ops(operands);
            const bool  hasFallbackCopy      = fallthrough->op == MicroInstrOpcode::LoadRegReg && fallthroughOps && !scan.relocated->contains(fallthroughRef.get());
            const bool  hasFallbackImmediate = fallthrough->op == MicroInstrOpcode::LoadRegImm && fallthroughOps &&
                                              !scan.relocated->contains(fallthroughRef.get());
            if (!hasFallbackCopy && !hasFallbackImmediate)
                continue;
            MicroStorage::Iterator joinJumpIt = fallthroughIt;
            ++joinJumpIt;
            const MicroInstrRef joinJumpRef = joinJumpIt.current;
            const MicroInstr*   joinJump    = joinJumpIt.current.isValid() ? &*joinJumpIt : nullptr;
            if (!joinJump)
                continue;
            if (joinJump->op != MicroInstrOpcode::JumpCond || scan.relocated->contains(joinJumpRef.get()))
                continue;
            const auto* joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            uint32_t armLabelId  = 0;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(armLabelId, *jump, jumpOps) ||
                !tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || armLabelId == joinLabelId)
                continue;
            if (scan.labelReferenceCount(armLabelId) != 1)
                continue;

            MicroStorage::Iterator armLabelIt = joinJumpIt;
            ++armLabelIt;
            const MicroInstrRef armLabelRef = armLabelIt.current;
            const MicroInstr*   armLabel    = armLabelIt.current.isValid() ? &*armLabelIt : nullptr;
            if (!armLabel)
                continue;
            uint32_t foundLabelId = 0;
            if (armLabel->op != MicroInstrOpcode::Label || scan.relocated->contains(armLabelRef.get()) ||
                !tryGetLabelId(foundLabelId, *armLabel, armLabel->ops(operands)) || foundLabelId != armLabelId)
                continue;

            MicroStorage::Iterator loadIt = armLabelIt;
            ++loadIt;
            const MicroInstrRef loadRef = loadIt.current;
            const MicroInstr*   load    = loadIt.current.isValid() ? &*loadIt : nullptr;
            if (!load)
                continue;
            const auto* loadOps = load->ops(operands);
            if (load->op != MicroInstrOpcode::LoadAmcRegMem || !loadOps || scan.relocated->contains(loadRef.get()) ||
                loadOps[1].reg != cmpOps[0].reg || loadOps[2].reg != cmpOps[1].reg ||
                loadOps[3].opBits != cmpOps[2].opBits || loadOps[4].opBits != cmpOps[3].opBits ||
                loadOps[5].valueU64 != cmpOps[4].valueU64 || loadOps[6].valueU64 != cmpOps[5].valueU64)
                continue;
            const MicroOpBits fallbackBits = hasFallbackCopy ? fallthroughOps[2].opBits : fallthroughOps[1].opBits;
            if (fallthroughOps[0].reg != loadOps[0].reg || fallbackBits != loadOps[3].opBits)
                continue;

            MicroStorage::Iterator joinLabelIt = loadIt;
            ++joinLabelIt;
            const MicroInstrRef joinLabelRef = joinLabelIt.current;
            const MicroInstr*   joinLabel    = joinLabelIt.current.isValid() ? &*joinLabelIt : nullptr;
            if (!joinLabel || joinLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundLabelId, *joinLabel, joinLabel->ops(operands)) || foundLabelId != joinLabelId)
                continue;

            MicroCond fallbackCond;
            if (!MicroPassHelpers::invertCondition(fallbackCond, jumpOps[0].cpuCond) || !conditionSupportsConditionalMove(fallbackCond))
                continue;

            const MicroReg result   = loadOps[0].reg;
            const MicroReg loaded   = result;
            const MicroReg fallback = hasFallbackCopy ? fallthroughOps[1].reg : MicroReg::virtualIntReg(MicroPassHelpers::computeNextVirtualIntRegIndex(context));

            MicroInstrOperand loadBefore[7];
            loadBefore[0].reg = loaded;
            for (uint32_t i = 1; i < 7; ++i)
                loadBefore[i] = loadOps[i];

            MicroInstrOperand regCmp[3];
            regCmp[0].reg = loaded;
            regCmp[1]     = cmpOps[2];
            regCmp[2]     = cmpOps[6];

            MicroInstrOperand immediateOps[3];
            if (hasFallbackImmediate)
            {
                immediateOps[0].reg = fallback;
                immediateOps[1]     = fallthroughOps[1];
                immediateOps[2]     = fallthroughOps[2];
            }

            MicroInstrOperand selectOps[4];
            selectOps[0].reg     = result;
            selectOps[1].reg     = fallback;
            selectOps[2].cpuCond = fallbackCond;
            selectOps[3].opBits  = loadOps[3].opBits;

            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::LoadAmcRegMem, loadBefore);
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::CmpRegImm, regCmp);
            if (hasFallbackImmediate)
                storage.insertDerivedBefore(operands, joinLabelRef, MicroInstrOpcode::LoadRegImm, immediateOps);
            storage.insertDerivedBefore(operands, joinLabelRef, MicroInstrOpcode::LoadCondRegReg, selectOps);

            storage.erase(cmpRef);
            storage.erase(jumpRef);
            storage.erase(fallthroughRef);
            storage.erase(joinJumpRef);
            storage.erase(armLabelRef);
            storage.erase(loadRef);
            return true;
        }
        return false;
    }

    // Select one of two adjacent cells through an index, so exactly the chosen
    // address is read without retaining the diamond's two loads and jumps.
    bool convertAdjacentLoadDiamond(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        // Computed on the first pair of cells that could share an indexed load.
        FlatKeySet frameDerived;
        bool       frameDerivedReady = false;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& jumpInst = *it;
            if (jumpInst.op != MicroInstrOpcode::JumpCond || scan.relocated->contains(it.current.get()))
                continue;
            const MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;

            MicroStorage::Iterator flagsIt = it;
            --flagsIt;
            const MicroInstrRef flagsRef = flagsIt.current;
            const MicroInstr*   flags    = flagsRef.isValid() ? &*flagsIt : nullptr;
            if (!flags || scan.relocated->contains(flagsRef.get()))
                continue;
            const MicroInstrOperand* flagOps = MicroPassHelpers::instructionCpuFlagsDependOnOperands(*flags) ? flags->ops(operands) : nullptr;
            if (!MicroPassHelpers::instructionActuallyDefinesCpuFlags(*flags, flagOps))
                continue;

            MicroStorage::Iterator firstLoadIt = it;
            ++firstLoadIt;
            const MicroInstrRef firstLoadRef = firstLoadIt.current;
            const MicroInstr*   firstLoad    = firstLoadRef.isValid() ? &*firstLoadIt : nullptr;
            if (!firstLoad)
                continue;
            if ((firstLoad->op != MicroInstrOpcode::LoadRegMem && firstLoad->op != MicroInstrOpcode::LoadAmcRegMem) ||
                scan.relocated->contains(firstLoadRef.get()))
                continue;
            const MicroInstrOperand* firstOps = firstLoad->ops(operands);

            MicroStorage::Iterator joinJumpIt = firstLoadIt;
            ++joinJumpIt;
            const MicroInstrRef joinJumpRef = joinJumpIt.current;
            const MicroInstr*   joinJump    = joinJumpRef.isValid() ? &*joinJumpIt : nullptr;
            if (!joinJump)
                continue;
            if (joinJump->op != MicroInstrOpcode::JumpCond || scan.relocated->contains(joinJumpRef.get()))
                continue;
            const auto* joinJumpOps = joinJump->ops(operands);
            if (!joinJumpOps || joinJumpOps[0].cpuCond != MicroCond::Unconditional)
                continue;

            uint32_t armLabelId  = 0;
            uint32_t joinLabelId = 0;
            if (!tryGetJumpTargetLabelId(armLabelId, jumpInst, jumpOps) || !tryGetJumpTargetLabelId(joinLabelId, *joinJump, joinJumpOps) || armLabelId == joinLabelId)
                continue;
            if (scan.labelReferenceCount(armLabelId) != 1)
                continue;

            MicroStorage::Iterator armLabelIt = joinJumpIt;
            ++armLabelIt;
            const MicroInstrRef armLabelRef = armLabelIt.current;
            const MicroInstr*   armLabel    = armLabelRef.isValid() ? &*armLabelIt : nullptr;
            if (!armLabel)
                continue;
            uint32_t foundLabelId = 0;
            if (armLabel->op != MicroInstrOpcode::Label || scan.relocated->contains(armLabelRef.get()) ||
                !tryGetLabelId(foundLabelId, *armLabel, armLabel->ops(operands)) || foundLabelId != armLabelId)
                continue;

            MicroStorage::Iterator secondLoadIt = armLabelIt;
            ++secondLoadIt;
            const MicroInstrRef secondLoadRef = secondLoadIt.current;
            const MicroInstr*   secondLoad    = secondLoadRef.isValid() ? &*secondLoadIt : nullptr;
            if (!secondLoad)
                continue;
            if (secondLoad->op != firstLoad->op || scan.relocated->contains(secondLoadRef.get()))
                continue;
            const MicroInstrOperand* secondOps = secondLoad->ops(operands);

            MicroStorage::Iterator joinLabelIt = secondLoadIt;
            ++joinLabelIt;
            const MicroInstrRef joinLabelRef = joinLabelIt.current;
            const MicroInstr*   joinLabel    = joinLabelRef.isValid() ? &*joinLabelIt : nullptr;
            if (!joinLabel || joinLabel->op != MicroInstrOpcode::Label ||
                !tryGetLabelId(foundLabelId, *joinLabel, joinLabel->ops(operands)) || foundLabelId != joinLabelId)
                continue;

            uint32_t selectedOperand = UINT32_MAX;
            if (firstOps && secondOps && firstOps[0].reg == secondOps[0].reg)
            {
                if (firstLoad->op == MicroInstrOpcode::LoadRegMem && firstOps[2].opBits == secondOps[2].opBits &&
                    firstOps[3].valueU64 == secondOps[3].valueU64 && firstOps[1].reg != secondOps[1].reg &&
                    firstOps[1].reg.isVirtualInt() && secondOps[1].reg.isVirtualInt())
                    selectedOperand = 1;
                else if (firstLoad->op == MicroInstrOpcode::LoadAmcRegMem && firstOps[1].reg == secondOps[1].reg &&
                         firstOps[3].opBits == secondOps[3].opBits && firstOps[4].opBits == secondOps[4].opBits &&
                         firstOps[5].valueU64 == secondOps[5].valueU64 && firstOps[6].valueU64 == secondOps[6].valueU64 &&
                         firstOps[2].reg != secondOps[2].reg && firstOps[2].reg.isVirtualInt() && secondOps[2].reg.isVirtualInt())
                    selectedOperand = 2;
            }

            if (selectedOperand != UINT32_MAX)
            {
                const MicroInstrOpcode loadOp       = firstLoad->op;
                const uint32_t         numOperands  = firstLoad->numOperands;
                const MicroReg         firstSource  = firstOps[selectedOperand].reg;
                const MicroReg         secondSource = secondOps[selectedOperand].reg;
                MicroInstrOperand      selectedLoad[8];
                std::copy_n(firstOps, numOperands, selectedLoad);
                const MicroReg selected = MicroReg::virtualIntReg(MicroPassHelpers::computeNextVirtualIntRegIndex(context));

                MicroInstrOperand copyOps[3];
                copyOps[0].reg    = selected;
                copyOps[1].reg    = firstSource;
                copyOps[2].opBits = MicroOpBits::B64;
                storage.insertDerivedBefore(operands, flagsRef, MicroInstrOpcode::LoadRegReg, copyOps);

                MicroInstrOperand selectOps[4];
                selectOps[0].reg     = selected;
                selectOps[1].reg     = secondSource;
                selectOps[2].cpuCond = jumpOps[0].cpuCond;
                selectOps[3].opBits  = MicroOpBits::B64;
                storage.insertDerivedBefore(operands, it.current, MicroInstrOpcode::LoadCondRegReg, selectOps);

                selectedLoad[selectedOperand].reg = selected;
                storage.insertDerivedBefore(operands, firstLoadRef, loadOp, std::span<const MicroInstrOperand>(selectedLoad, numOperands));

                storage.erase(it.current);
                storage.erase(firstLoadRef);
                storage.erase(joinJumpRef);
                storage.erase(armLabelRef);
                storage.erase(secondLoadRef);
                return true;
            }

            if (firstLoad->op != MicroInstrOpcode::LoadRegMem)
                continue;

            if (!firstOps || !secondOps || firstOps[0].reg != secondOps[0].reg || firstOps[1].reg != secondOps[1].reg || firstOps[2].opBits != secondOps[2].opBits)
                continue;
            const MicroReg    resultReg = firstOps[0].reg;
            const MicroReg    baseReg   = firstOps[1].reg;
            const MicroOpBits loadBits  = firstOps[2].opBits;

            // Two cells of the frame at adjacent offsets are not one object: stack promotion
            // takes each local on its own, and an indexed read reaching the neighbour of the
            // cell it names would read a slot whose store it has already removed.
            if (!frameDerivedReady)
            {
                MicroPassHelpers::collectFrameDerivedRegs(frameDerived, storage, operands, CallConv::get(context.callConvKind).stackPointer);
                frameDerivedReady = true;
            }
            if (frameDerived.contains(baseReg.packed))
                continue;

            const uint32_t cellBits  = getNumBits(firstOps[2].opBits);
            const uint64_t cellBytes = cellBits / 8;
            if (!cellBytes || cellBytes > 8 || cellBits % 8)
                continue;
            const uint64_t firstOffset  = firstOps[3].valueU64;
            const uint64_t secondOffset = secondOps[3].valueU64;
            const uint64_t lowOffset    = std::min(firstOffset, secondOffset);
            const uint64_t highOffset   = std::max(firstOffset, secondOffset);
            if (highOffset - lowOffset != cellBytes)
                continue;

            MicroCond indexCond = jumpOps[0].cpuCond;
            if (secondOffset != highOffset)
            {
                MicroCond inverted;
                if (!MicroPassHelpers::invertCondition(inverted, indexCond))
                    continue;
                indexCond = inverted;
            }

            const MicroReg    indexReg = MicroReg::virtualIntReg(MicroPassHelpers::computeNextVirtualIntRegIndex(context));
            MicroInstrOperand setOps[2];
            setOps[0].reg     = indexReg;
            setOps[1].cpuCond = indexCond;
            storage.insertDerivedBefore(operands, it.current, MicroInstrOpcode::SetCondReg, setOps);

            MicroInstrOperand extendOps[4];
            extendOps[0].reg    = indexReg;
            extendOps[1].reg    = indexReg;
            extendOps[2].opBits = MicroOpBits::B64;
            extendOps[3].opBits = MicroOpBits::B8;
            storage.insertDerivedBefore(operands, firstLoadRef, MicroInstrOpcode::LoadZeroExtRegReg, extendOps);

            MicroInstrOperand loadOps[8];
            loadOps[0].reg      = resultReg;
            loadOps[1].reg      = baseReg;
            loadOps[2].reg      = indexReg;
            loadOps[3].opBits   = loadBits;
            loadOps[4].opBits   = MicroOpBits::B64;
            loadOps[5].valueU64 = cellBytes;
            loadOps[6].valueU64 = lowOffset;
            storage.insertDerivedBefore(operands, firstLoadRef, MicroInstrOpcode::LoadAmcRegMem, loadOps);

            storage.erase(it.current);
            storage.erase(firstLoadRef);
            storage.erase(joinJumpRef);
            storage.erase(armLabelRef);
            storage.erase(secondLoadRef);
            return true;
        }
        return false;
    }

    // Two adjacent comparison guards that reject to the same arm form a
    // select whose inner diamond deliberately has a shared label:
    //
    //     cmp1 X, Y                         A... (defines D)
    //     jcc1 .B                           B'... (defines T)
    //     cmp2 X, Z                   ->    cmp2 X, Z
    //     jcc2 .B                           cmov(cc2) D, T
    //     A... (defines D)                  cmp1 X, Y
    //     jmp .JOIN                         cmov(cc1) D, T
    //   .B:
    //     B... (defines D)
    //   .JOIN:
    //
    // The second comparison may execute when the first guard would have
    // skipped it, but compares cannot fault and the final move ignores its
    // result on that path. Both arms use the generic diamond safety checks;
    // additionally neither may observe entry flags or overwrite an operand of
    // either comparison, since both comparisons move below the arms.
    bool convertGuardedSelectDiamonds(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, MicroSsaState& localSsaState, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& secondJumpInst = *it;
            if (secondJumpInst.op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* secondJumpOps = secondJumpInst.ops(operands);
            if (!secondJumpOps || secondJumpOps[0].cpuCond == MicroCond::Unconditional ||
                !conditionSupportsConditionalMove(secondJumpOps[0].cpuCond))
                continue;

            Diamond diamond;
            if (!tryMatchDiamondShape(diamond, scan, it.current, secondJumpInst, secondJumpOps, 2))
                continue;

            auto compareIt = MicroStorage::Iterator{&storage, diamond.jumpRef};
            --compareIt;
            const MicroInstrRef secondCompareRef = compareIt.current;
            --compareIt;
            const MicroInstrRef firstJumpRef = compareIt.current;
            --compareIt;
            const MicroInstrRef firstCompareRef = compareIt.current;
            if (!secondCompareRef.isValid() || !firstJumpRef.isValid() || !firstCompareRef.isValid() ||
                scan.relocated->contains(secondCompareRef.get()) || scan.relocated->contains(firstJumpRef.get()) ||
                scan.relocated->contains(firstCompareRef.get()))
                continue;

            const MicroInstr*        secondCompareInst = storage.ptr(secondCompareRef);
            const MicroInstr*        firstJumpInst     = storage.ptr(firstJumpRef);
            const MicroInstr*        firstCompareInst  = storage.ptr(firstCompareRef);
            const MicroInstrOperand* firstJumpOps      = firstJumpInst ? firstJumpInst->ops(operands) : nullptr;
            if (!secondCompareInst || !firstJumpInst || !firstCompareInst || !firstJumpOps ||
                firstJumpInst->op != MicroInstrOpcode::JumpCond || firstJumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;
            if ((secondCompareInst->op != MicroInstrOpcode::CmpRegReg && secondCompareInst->op != MicroInstrOpcode::CmpRegImm) ||
                (firstCompareInst->op != MicroInstrOpcode::CmpRegReg && firstCompareInst->op != MicroInstrOpcode::CmpRegImm))
                continue;

            // The diamond shape already validated the second branch target.
            const uint32_t secondTarget = static_cast<uint32_t>(secondJumpOps[2].valueU64);
            uint32_t       firstTarget  = 0;
            if (!tryGetJumpTargetLabelId(firstTarget, *firstJumpInst, firstJumpOps) || firstTarget != secondTarget ||
                !conditionSupportsConditionalMove(firstJumpOps[0].cpuCond))
                continue;

            if (!scan.ssa)
            {
                scan.ssa = MicroSsaState::ensureFor(context, localSsaState);
                if (!scan.ssa || !scan.ssa->isValid())
                    return false;
            }
            if (!qualifyDiamond(diamond, scan) || diamond.fallthroughArm.readsEntryFlags || diamond.jumpArm.readsEntryFlags)
                continue;

            const auto compareInputsSurvive = [&diamond, &scan](const MicroInstrRef compareRef) {
                const MicroInstrUseDef* useDef = scan.ssa->instrUseDef(compareRef);
                if (!useDef)
                    return false;
                for (const MicroReg use : useDef->uses)
                {
                    if (std::ranges::find(diamond.fallthroughArm.defs, use) != diamond.fallthroughArm.defs.end() ||
                        std::ranges::find(diamond.jumpArm.defs, use) != diamond.jumpArm.defs.end())
                        return false;
                }
                return true;
            };
            if (!compareInputsSurvive(firstCompareRef) || !compareInputsSurvive(secondCompareRef) ||
                !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, diamond.joinLabelRef, scan.builder))
                continue;

            MicroInstrOperand firstCompareOps[3];
            MicroInstrOperand secondCompareOps[3];
            SWC_ASSERT(firstCompareInst->numOperands <= 3 && secondCompareInst->numOperands <= 3);
            const uint8_t            firstCompareNumOperands  = firstCompareInst->numOperands;
            const uint8_t            secondCompareNumOperands = secondCompareInst->numOperands;
            const MicroInstrOpcode   firstCompareOp           = firstCompareInst->op;
            const MicroInstrOpcode   secondCompareOp          = secondCompareInst->op;
            const MicroCond          firstCond                = firstJumpOps[0].cpuCond;
            const MicroCond          secondCond               = secondJumpOps[0].cpuCond;
            const MicroInstrOperand* firstCompareSourceOps    = firstCompareInst->ops(operands);
            const MicroInstrOperand* secondCompareSourceOps   = secondCompareInst->ops(operands);
            for (uint32_t i = 0; i < firstCompareNumOperands; ++i)
                firstCompareOps[i] = firstCompareSourceOps[i];
            for (uint32_t i = 0; i < secondCompareNumOperands; ++i)
                secondCompareOps[i] = secondCompareSourceOps[i];

            const MicroReg rejected = MicroReg::virtualIntReg(MicroPassHelpers::computeNextVirtualIntRegIndex(context));
            renameRegisterOperands(diamond.jumpArm.refs.span(), storage, operands, diamond.result, rejected);

            storage.insertDerivedBefore(operands, diamond.joinLabelRef, secondCompareOp,
                                        std::span<const MicroInstrOperand>(secondCompareOps, secondCompareNumOperands));
            MicroInstrOperand secondMoveOps[4];
            secondMoveOps[0].reg     = diamond.result;
            secondMoveOps[1].reg     = rejected;
            secondMoveOps[2].cpuCond = secondCond;
            secondMoveOps[3].opBits  = diamond.moveBits;
            storage.insertDerivedBefore(operands, diamond.joinLabelRef, MicroInstrOpcode::LoadCondRegReg, secondMoveOps);

            storage.insertDerivedBefore(operands, diamond.joinLabelRef, firstCompareOp,
                                        std::span<const MicroInstrOperand>(firstCompareOps, firstCompareNumOperands));
            MicroInstrOperand firstMoveOps[4];
            firstMoveOps[0].reg     = diamond.result;
            firstMoveOps[1].reg     = rejected;
            firstMoveOps[2].cpuCond = firstCond;
            firstMoveOps[3].opBits  = diamond.moveBits;
            storage.insertDerivedBefore(operands, diamond.joinLabelRef, MicroInstrOpcode::LoadCondRegReg, firstMoveOps);

            storage.erase(firstCompareRef);
            storage.erase(firstJumpRef);
            storage.erase(secondCompareRef);
            storage.erase(diamond.jumpRef);
            storage.erase(diamond.joinJumpRef);
            storage.erase(diamond.armLabelRef);
            return true;
        }

        return false;
    }

    bool convertDiamondsToConditionalMoves(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, MicroSsaState& localSsaState, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        thread_local std::vector<Diamond> diamonds;
        diamonds.clear();
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& jumpInst = *it;
            if (jumpInst.op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;

            Diamond diamond;
            if (tryMatchDiamondShape(diamond, scan, it.current, jumpInst, jumpOps, 1, true))
                diamonds.push_back(std::move(diamond));
        }

        if (diamonds.empty())
            return false;

        scan.ssa = MicroSsaState::ensureFor(context, localSsaState);
        if (!scan.ssa || !scan.ssa->isValid())
            return false;

        std::erase_if(diamonds, [&scan](Diamond& diamond) { return !qualifyDiamond(diamond, scan, true, true); });
        if (diamonds.empty())
            return false;

        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (const Diamond& diamond : diamonds)
        {
            const MicroReg renamedResult = nextVirtualIntRegs.take();
            MicroReg       renamedJump   = MicroReg::invalid();

            if (diamond.twoResults)
            {
                // Each arm starts from its result's entry value and works on the copy.
                renamedJump = nextVirtualIntRegs.take();
                MicroInstrOperand copyOps[3];
                copyOps[0].reg    = renamedResult;
                copyOps[1].reg    = diamond.result;
                copyOps[2].opBits = MicroOpBits::B64;
                storage.insertDerivedBefore(operands, diamond.fallthroughArm.refs.front(), MicroInstrOpcode::LoadRegReg, copyOps);
                renameRegisterOperands(diamond.fallthroughArm.refs.span(), storage, operands, diamond.result, renamedResult);
                copyOps[0].reg = renamedJump;
                copyOps[1].reg = diamond.jumpResult;
                storage.insertDerivedBefore(operands, diamond.jumpArm.refs.front(), MicroInstrOpcode::LoadRegReg, copyOps);
                renameRegisterOperands(diamond.jumpArm.refs.span(), storage, operands, diamond.jumpResult, renamedJump);

                if (diamond.hoistArms)
                {
                    // Both copies and both arms, in order, above the compare.
                    MicroInstrRef from = storage.findNextInstructionRef(diamond.jumpRef);
                    while (from.isValid() && from != diamond.joinLabelRef)
                    {
                        const MicroInstrRef next = storage.findNextInstructionRef(from);
                        const MicroInstr*   inst = storage.ptr(from);
                        if (inst->op != MicroInstrOpcode::Label && from != diamond.joinJumpRef)
                        {
                            SmallVector<MicroInstrOperand, 8> movedOps;
                            const MicroInstrOperand*          ops = inst->ops(operands);
                            for (uint32_t i = 0; i < inst->numOperands; ++i)
                                movedOps.push_back(ops[i]);
                            const MicroInstrOpcode op = inst->op;
                            storage.insertDerivedBefore(operands, diamond.flagsRef, op, movedOps.span());
                            storage.erase(from);
                        }
                        from = next;
                    }
                }
            }
            else
            {
                if (diamond.copyEntry)
                {
                    MicroInstrOperand copyOps[3];
                    copyOps[0].reg    = renamedResult;
                    copyOps[1].reg    = diamond.result;
                    copyOps[2].opBits = MicroOpBits::B64;
                    storage.insertDerivedBefore(operands, diamond.fallthroughArm.refs.front(), MicroInstrOpcode::LoadRegReg, copyOps);
                }
                renameRegisterOperands(diamond.jumpArm.refs.span(), storage, operands, diamond.result, renamedResult);
            }

            if (diamond.sinkCompare)
            {
                const MicroInstr*        flagsInst = storage.ptr(diamond.flagsRef);
                const MicroInstrOperand* flagsOps  = flagsInst->ops(operands);
                MicroInstrOperand        sunkOps[3];
                SWC_ASSERT(flagsInst->numOperands <= 3);
                for (uint32_t i = 0; i < flagsInst->numOperands; ++i)
                    sunkOps[i] = flagsOps[i];
                storage.insertDerivedBefore(operands, diamond.joinLabelRef, flagsInst->op, std::span<const MicroInstrOperand>(sunkOps, flagsInst->numOperands));
                storage.erase(diamond.flagsRef);
            }

            MicroInstrOperand movOps[4];
            movOps[0].reg     = diamond.result;
            movOps[1].reg     = renamedResult;
            movOps[2].cpuCond = diamond.cond;
            movOps[3].opBits  = diamond.moveBits;
            if (diamond.twoResults)
            {
                // The fall-through arm's result is taken when the branch was not.
                const bool inverted = MicroPassHelpers::invertCondition(movOps[2].cpuCond, diamond.cond);
                SWC_ASSERT(inverted);
                storage.insertDerivedBefore(operands, diamond.joinLabelRef, MicroInstrOpcode::LoadCondRegReg, movOps);
                movOps[0].reg     = diamond.jumpResult;
                movOps[1].reg     = renamedJump;
                movOps[2].cpuCond = diamond.cond;
            }
            storage.insertDerivedBefore(operands, diamond.joinLabelRef, MicroInstrOpcode::LoadCondRegReg, movOps);

            storage.erase(diamond.jumpRef);
            storage.erase(diamond.joinJumpRef);
            storage.erase(diamond.armLabelRef);
        }

        return true;
    }

    // Speculative if-conversion of a triangle whose arm is more than one move:
    //
    //     cmp   X, Y                    cmp   X, Y
    //     jcc   CC, .Ljoin              D' = D
    //     A...  (defines D)       ->    A'...               ; every D in A renamed D'
    //   .Ljoin:                         [cmp X, Y]          ; re-issued when A wrote the flags
    //                                   cmov(~CC) D, D'
    //                                 .Ljoin:
    //
    // `if a[i] > k do c += 1` lowers to this shape. LLVM speculates such a
    // block into a select (SimplifyCFG's SpeculativelyExecuteBB) and then
    // lowers the select without a branch; the arm rules are the diamond's:
    // pure, short, nothing leaving but D. The copy in front keeps D's
    // entry value visible to the renamed arm, so an arm that reads D before
    // writing it, or writes only part of it, still computes what it did, and
    // the full-width move then carries exactly the value the arm left.
    struct Triangle
    {
        MicroInstrRef flagsRef     = MicroInstrRef::invalid();
        MicroInstrRef jumpRef      = MicroInstrRef::invalid();
        MicroInstrRef joinLabelRef = MicroInstrRef::invalid();
        DiamondArm    arm;
        MicroCond     moveCond    = MicroCond::Unconditional;
        MicroReg      result      = MicroReg::invalid();
        bool          sinkCompare = false;
    };

    bool tryMatchTriangleShape(Triangle& out, const DiamondScan& scan, MicroInstrRef jumpRef, const MicroInstr& jumpInst, const MicroInstrOperand* jumpOps)
    {
        uint32_t joinLabelId = 0;
        if (!tryGetJumpTargetLabelId(joinLabelId, jumpInst, jumpOps))
            return false;
        if (!MicroPassHelpers::invertCondition(out.moveCond, jumpOps[0].cpuCond) || !conditionSupportsConditionalMove(out.moveCond))
            return false;

        MicroInstrRef     stopRef;
        const MicroInstr* stopInst;
        if (!collectDiamondArm(out.arm, stopRef, stopInst, scan, jumpRef) || out.arm.refs.empty() || !stopRef.isValid())
            return false;

        // A lone move is convertBranchesToConditionalMoves' shape.
        if (out.arm.refs.size() == 1)
        {
            const MicroInstrOpcode op = scan.storage->ptr(out.arm.refs.front())->op;
            if (op == MicroInstrOpcode::LoadRegReg || op == MicroInstrOpcode::LoadRegImm)
                return false;
        }

        const MicroInstr* labelInst = stopInst;
        if (!labelInst || labelInst->op != MicroInstrOpcode::Label)
            return false;
        uint32_t labelId = 0;
        if (!tryGetLabelId(labelId, *labelInst, labelInst->ops(*scan.operands)) || labelId != joinLabelId)
            return false;

        out.jumpRef      = jumpRef;
        out.joinLabelRef = stopRef;
        return true;
    }

    bool qualifyTriangle(Triangle& triangle, const DiamondScan& scan)
    {
        if (!analyzeDiamondArm(triangle.arm, triangle.result, scan))
            return false;

        // The skipping path carries D's entry value to the join; the move
        // needs that value to exist.
        if (scan.ssa->reachingValueId(triangle.result, triangle.jumpRef) == MicroSsaState::K_INVALID_VALUE)
            return false;

        triangle.sinkCompare = triangle.arm.definesFlags;
        if (!triangle.sinkCompare)
            return true;
        if (triangle.arm.readsEntryFlags)
            return false;

        triangle.flagsRef = scan.storage->findPreviousInstructionRef(triangle.jumpRef);
        if (!triangle.flagsRef.isValid() || scan.relocated->contains(triangle.flagsRef.get()))
            return false;
        const MicroInstr* flagsInst = scan.storage->ptr(triangle.flagsRef);
        if (flagsInst->op != MicroInstrOpcode::CmpRegReg && flagsInst->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const MicroInstrUseDef* flagsUseDef = scan.ssa->instrUseDef(triangle.flagsRef);
        if (!flagsUseDef)
            return false;
        // The renamed arm no longer writes D, so the compare may read it; any
        // other register the arm writes would reach the re-issued compare changed.
        for (const MicroReg use : flagsUseDef->uses)
        {
            if (use != triangle.result && std::ranges::find(triangle.arm.defs, use) != triangle.arm.defs.end())
                return false;
        }

        // The arm's flags no longer reach the join.
        return MicroPassHelpers::areCpuFlagsDeadAfter(*scan.storage, *scan.operands, triangle.joinLabelRef, scan.builder);
    }

    bool convertTrianglesToConditionalMoves(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, MicroSsaState& localSsaState, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        thread_local std::vector<Triangle> triangles;
        triangles.clear();
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& jumpInst = *it;
            if (jumpInst.op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;

            Triangle triangle;
            if (tryMatchTriangleShape(triangle, scan, it.current, jumpInst, jumpOps))
                triangles.push_back(std::move(triangle));
        }

        if (triangles.empty())
            return false;

        scan.ssa = MicroSsaState::ensureFor(context, localSsaState);
        if (!scan.ssa || !scan.ssa->isValid())
            return false;

        std::erase_if(triangles, [&scan](Triangle& triangle) { return !qualifyTriangle(triangle, scan); });

        // Two triangles never share an arm instruction: each arm ends at its
        // own join label, and an arm holds no jump.
        if (triangles.empty())
            return false;

        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (const Triangle& triangle : triangles)
        {
            const MicroReg renamedResult = nextVirtualIntRegs.take();

            renameRegisterOperands(triangle.arm.refs.span(), storage, operands, triangle.result, renamedResult);

            MicroInstrOperand copyOps[3];
            copyOps[0].reg    = renamedResult;
            copyOps[1].reg    = triangle.result;
            copyOps[2].opBits = MicroOpBits::B64;
            storage.insertDerivedBefore(operands, triangle.arm.refs.front(), MicroInstrOpcode::LoadRegReg, copyOps);

            if (triangle.sinkCompare)
            {
                const MicroInstr*        flagsInst = storage.ptr(triangle.flagsRef);
                const MicroInstrOperand* flagsOps  = flagsInst->ops(operands);
                MicroInstrOperand        sunkOps[3];
                SWC_ASSERT(flagsInst->numOperands <= 3);
                for (uint32_t i = 0; i < flagsInst->numOperands; ++i)
                    sunkOps[i] = flagsOps[i];
                storage.insertDerivedBefore(operands, triangle.joinLabelRef, flagsInst->op, std::span<const MicroInstrOperand>(sunkOps, flagsInst->numOperands));
                storage.erase(triangle.flagsRef);
            }

            MicroInstrOperand movOps[4];
            movOps[0].reg     = triangle.result;
            movOps[1].reg     = renamedResult;
            movOps[2].cpuCond = triangle.moveCond;
            movOps[3].opBits  = MicroOpBits::B64;
            storage.insertDerivedBefore(operands, triangle.joinLabelRef, MicroInstrOpcode::LoadCondRegReg, movOps);

            storage.erase(triangle.jumpRef);
        }

        return true;
    }

    // Speculative if-conversion of an early return:
    //
    //     cmp   X, Y                    cmp   X, Y
    //     jcc   CC, .Lrest              A'...               ; every def of A renamed
    //     A...                          Ta = <A's value>
    //     RET = <A's value>       ->    B...
    //     ret                           Tb = <B's value>
    //   .Lrest:                         [cmp X, Y]          ; re-issued when a path wrote the flags
    //     B...                          cmov(!CC) Tb, Ta
    //     RET = <B's value>             RET = Tb
    //     ret                           ret
    //
    // The `if v < lo do return lo` chain of a clamp or an absolute value written
    // as statements lowers to this shape: each statement is a triangle whose
    // body leaves the function, so the diamond conversion above never sees a
    // join. Folding the innermost pair leaves one straight-line return for the
    // statement above it, and the fixed point folds the chain from the bottom.
    // Both paths run and the condition picks the value, under the diamond's
    // rules - pure, short, nothing leaving a path but its result - with the
    // result the instruction that writes the ABI's integer return register
    // right before the epilogue.
    struct ReturnPath
    {
        SmallVector<MicroInstrRef, 8> refs;
        MicroInstrRef                 valueRef        = MicroInstrRef::invalid();
        MicroInstrRef                 epilogueRef     = MicroInstrRef::invalid();
        MicroInstrRef                 retRef          = MicroInstrRef::invalid();
        MicroOpBits                   valueBits       = MicroOpBits::Zero;
        bool                          definesFlags    = false;
        bool                          readsEntryFlags = false;
    };

    struct EarlyReturn
    {
        MicroInstrRef flagsRef = MicroInstrRef::invalid();
        MicroInstrRef jumpRef  = MicroInstrRef::invalid();
        MicroInstrRef labelRef = MicroInstrRef::invalid();
        ReturnPath    arm;
        ReturnPath    tail;
        MicroCond     moveCond    = MicroCond::Unconditional;
        MicroOpBits   moveBits    = MicroOpBits::B64;
        bool          sinkCompare = false;
    };

    bool isStackRestore(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroReg stackPointer)
    {
        return inst.op == MicroInstrOpcode::OpBinaryRegImm && ops && ops[0].reg == stackPointer && ops[2].microOp == MicroOp::Add;
    }

    // The straight line from `fromRef` to a `ret`: speculatable instructions
    // writing virtual registers, the one that materializes the result in the
    // return register, and at most the epilogue's stack restore after it.
    bool collectReturnPath(ReturnPath& out, const DiamondScan& scan, const CallConv& conv, const MicroInstrRef fromRef)
    {
        bool                        definedFlagsSoFar = false;
        MicroStorage::ConstIterator it{scan.storage, fromRef};
        ++it;
        for (; it.current.isValid(); ++it)
        {
            const MicroInstrRef cur = it.current;
            if (scan.relocated->contains(cur.get()))
                return false;

            const MicroInstr* inst = &*it;

            if (inst->op == MicroInstrOpcode::Ret)
            {
                out.retRef = cur;
                return out.valueRef.isValid();
            }

            if (out.valueRef.isValid())
            {
                if (out.epilogueRef.isValid() || inst->op != MicroInstrOpcode::OpBinaryRegImm)
                    return false;
                const MicroInstrOperand* ops = inst->ops(*scan.operands);
                if (!isStackRestore(*inst, ops, conv.stackPointer))
                    return false;
                out.epilogueRef = cur;
                continue;
            }

            const MicroInstrOperand* ops = nullptr;
            if (!isSpeculatableArmInstruction(*inst, *scan.operands, ops))
                return false;

            const MicroInstrDef& info = MicroInstr::info(inst->op);
            if (info.flags.has(MicroInstrFlagsE::UsesCpuFlags) && !definedFlagsSoFar)
                out.readsEntryFlags = true;
            if (info.flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
                MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, ops))
            {
                out.definesFlags = true;
                definedFlagsSoFar |= MicroPassHelpers::instructionOverwritesCpuFlags(*inst, ops);
            }

            const MicroOpBits writeBits = armInstructionWriteBits(*inst, ops);
            if (writeBits != MicroOpBits::Zero)
            {
                if (ops[0].reg == conv.intReturn)
                {
                    out.valueRef  = cur;
                    out.valueBits = writeBits;
                    continue;
                }
                // Speculatable arm instructions define only this destination;
                // the comparisons report no write width and define no register.
                if (!ops[0].reg.isVirtualInt())
                    return false;
            }
            if (out.refs.size() >= K_MAX_IF_CONVERT_ARM_INSTR)
                return false;
            out.refs.push_back(cur);
        }

        return false;
    }

    bool tryMatchEarlyReturn(EarlyReturn& out, const DiamondScan& scan, const CallConv& conv, const MicroInstrRef jumpRef, const MicroInstr& jumpInst, const MicroInstrOperand* jumpOps)
    {
        uint32_t labelId = 0;
        if (!tryGetJumpTargetLabelId(labelId, jumpInst, jumpOps))
            return false;
        if (!MicroPassHelpers::invertCondition(out.moveCond, jumpOps[0].cpuCond) || !conditionSupportsConditionalMove(out.moveCond))
            return false;

        out.jumpRef = jumpRef;
        if (!collectReturnPath(out.arm, scan, conv, jumpRef))
            return false;

        // The rest starts at the jump's label, right after the early return,
        // and nothing else lands there.
        out.labelRef = scan.storage->findNextInstructionRef(out.arm.retRef);
        if (!out.labelRef.isValid() || scan.relocated->contains(out.labelRef.get()))
            return false;
        const MicroInstr* labelInst = scan.storage->ptr(out.labelRef);
        if (!labelInst || labelInst->op != MicroInstrOpcode::Label)
            return false;
        uint32_t foundLabelId = 0;
        if (!tryGetLabelId(foundLabelId, *labelInst, labelInst->ops(*scan.operands)) || foundLabelId != labelId)
            return false;
        if (scan.labelReferenceCount(labelId) != 1)
            return false;

        if (!collectReturnPath(out.tail, scan, conv, out.labelRef))
            return false;

        // One epilogue serves both: they restore the same frame or none.
        if (out.arm.epilogueRef.isValid() != out.tail.epilogueRef.isValid())
            return false;
        if (out.arm.epilogueRef.isValid())
        {
            const MicroInstrOperand* armOps  = scan.storage->ptr(out.arm.epilogueRef)->ops(*scan.operands);
            const MicroInstrOperand* tailOps = scan.storage->ptr(out.tail.epilogueRef)->ops(*scan.operands);
            if (armOps[1].opBits != tailOps[1].opBits || armOps[3].valueU64 != tailOps[3].valueU64)
                return false;
        }

        // cmov exists for 32/64-bit registers only, and a 32-bit write
        // zero-extends, so the wider of the two results is the move's width.
        const uint32_t armBits  = getNumBits(out.arm.valueBits);
        const uint32_t tailBits = getNumBits(out.tail.valueBits);
        if (armBits < 32 || tailBits < 32)
            return false;
        out.moveBits = armBits == 64 || tailBits == 64 ? MicroOpBits::B64 : MicroOpBits::B32;

        // The rest used to run straight after the compare. When either path
        // writes the flags, the compare is re-issued before the move, which
        // needs it pure and its inputs untouched by the rest; the early path
        // cannot touch them, every register it writes is renamed.
        out.sinkCompare = out.arm.definesFlags || out.tail.definesFlags;
        if (!out.sinkCompare)
            return true;
        if (out.arm.readsEntryFlags || out.tail.readsEntryFlags)
            return false;

        out.flagsRef = scan.storage->findPreviousInstructionRef(jumpRef);
        if (!out.flagsRef.isValid() || scan.relocated->contains(out.flagsRef.get()))
            return false;
        const MicroInstr* flagsInst = scan.storage->ptr(out.flagsRef);
        if (flagsInst->op != MicroInstrOpcode::CmpRegReg && flagsInst->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const MicroInstrOperand* flagsOps = flagsInst->ops(*scan.operands);
        SWC_ASSERT(flagsOps != nullptr);
        const MicroReg first  = flagsOps[0].reg;
        const MicroReg second = flagsInst->op == MicroInstrOpcode::CmpRegReg ? flagsOps[1].reg : first;
        for (const MicroInstrRef ref : out.tail.refs)
        {
            if (definesEitherRegister(*scan.storage->ptr(ref), *scan.operands, nullptr, first, second))
                return false;
        }

        return true;
    }

    // Rename every virtual register the early path writes, so the rest of
    // the function - which used to run instead of it - still reads what it
    // read before, and route the path's result into `valueReg`. False when a
    // read-modify-write touches a register the path never wrote first: its
    // read needs the old value and its write the new name.
    bool renameEarlyPath(const ReturnPath& path, MicroStorage& storage, MicroOperandStorage& operands, const MicroReg returnReg, const MicroReg valueReg, uint32_t& nextVirtualIntRegIndex)
    {
        FlatKeyMap<MicroReg> renamed;
        const auto           renameInstruction = [&](const MicroInstrRef ref) {
            MicroInstr*        instruction    = storage.ptr(ref);
            MicroInstrOperand* instructionOps = instruction->ops(operands);
            if (!instructionOps)
                return true;
            const auto modes = MicroInstr::info(instruction->op).resolvedRegModes(instructionOps);
            for (size_t operand = 0; operand < modes.size(); ++operand)
            {
                const MicroInstrRegMode mode = modes[operand];
                if (mode == MicroInstrRegMode::None)
                    continue;
                MicroReg& reg = instructionOps[operand].reg;
                if (!reg.isValid() || reg.isNoBase())
                    continue;
                const bool isDef = mode == MicroInstrRegMode::Def || mode == MicroInstrRegMode::UseDef;
                if (isDef && ref == path.valueRef && reg == returnReg)
                {
                    reg = valueReg;
                    continue;
                }

                const MicroReg* renamedReg = renamed.find(reg.packed);
                if (renamedReg)
                {
                    reg = *renamedReg;
                    continue;
                }
                if (!isDef || !reg.isVirtualInt())
                    continue;
                if (mode == MicroInstrRegMode::UseDef)
                    return false;

                const MicroReg fresh = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                renamed.emplace(reg.packed, fresh);
                reg = fresh;
            }
            return true;
        };

        for (const MicroInstrRef ref : path.refs)
        {
            if (!renameInstruction(ref))
                return false;
        }
        return renameInstruction(path.valueRef);
    }

    bool convertEarlyReturnsToSelects(MicroStorage& storage, MicroOperandStorage& operands, MicroPassContext& context, DiamondScanCache& scanCache)
    {
        DiamondScan* scanPtr = ensureDiamondScan(scanCache, storage, operands, context);
        if (!scanPtr)
            return false;
        DiamondScan& scan = *scanPtr;

        const CallConv& conv = CallConv::get(context.callConvKind);
        if (!conv.intReturn.isValid())
            return false;

        thread_local std::vector<EarlyReturn> candidates;
        candidates.clear();
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& jumpInst = *it;
            if (jumpInst.op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jumpOps = jumpInst.ops(operands);
            if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
                continue;

            EarlyReturn candidate;
            if (tryMatchEarlyReturn(candidate, scan, conv, it.current, jumpInst, jumpOps))
                candidates.push_back(std::move(candidate));
        }

        if (candidates.empty())
            return false;

        bool               changed = false;
        LazyVirtualIntRegs nextVirtualIntRegs{context};
        for (const EarlyReturn& earlyReturn : candidates)
        {
            const MicroReg armValue  = nextVirtualIntRegs.take();
            const MicroReg tailValue = nextVirtualIntRegs.take();
            if (!renameEarlyPath(earlyReturn.arm, storage, operands, conv.intReturn, armValue, nextVirtualIntRegs.index()))
                continue;

            MicroInstrOperand* tailValueOps = storage.ptr(earlyReturn.tail.valueRef)->ops(operands);
            tailValueOps[0].reg             = tailValue;

            const MicroInstrRef insertBefore = earlyReturn.tail.epilogueRef.isValid() ? earlyReturn.tail.epilogueRef : earlyReturn.tail.retRef;
            if (earlyReturn.sinkCompare)
            {
                const MicroInstr*        flagsInst = storage.ptr(earlyReturn.flagsRef);
                const MicroInstrOperand* flagsOps  = flagsInst->ops(operands);
                MicroInstrOperand        sunkOps[3];
                SWC_ASSERT(flagsInst->numOperands <= 3);
                for (uint32_t i = 0; i < flagsInst->numOperands; ++i)
                    sunkOps[i] = flagsOps[i];
                storage.insertDerivedBefore(operands, insertBefore, flagsInst->op, std::span<const MicroInstrOperand>(sunkOps, flagsInst->numOperands));
                storage.erase(earlyReturn.flagsRef);
            }

            MicroInstrOperand movOps[4];
            movOps[0].reg     = tailValue;
            movOps[1].reg     = armValue;
            movOps[2].cpuCond = earlyReturn.moveCond;
            movOps[3].opBits  = earlyReturn.moveBits;
            storage.insertDerivedBefore(operands, insertBefore, MicroInstrOpcode::LoadCondRegReg, movOps);

            MicroInstrOperand retOps[3];
            retOps[0].reg    = conv.intReturn;
            retOps[1].reg    = tailValue;
            retOps[2].opBits = earlyReturn.moveBits;
            storage.insertDerivedBefore(operands, insertBefore, MicroInstrOpcode::LoadRegReg, retOps);

            storage.erase(earlyReturn.jumpRef);
            if (earlyReturn.arm.epilogueRef.isValid())
                storage.erase(earlyReturn.arm.epilogueRef);
            storage.erase(earlyReturn.arm.retRef);
            storage.erase(earlyReturn.labelRef);
            changed = true;
        }

        return changed;
    }

    bool instructionHasNoFallthrough(const MicroInstr& inst, const MicroOperandStorage& operands)
    {
        if (!MicroInstrInfo::isTerminatorInstruction(inst))
            return false;

        const MicroInstrFlags flags = MicroInstr::info(inst.op).flags;
        if (flags.has(MicroInstrFlagsE::JumpInstruction))
        {
            if (!flags.has(MicroInstrFlagsE::ConditionalJump))
                return true;
            return MicroInstrInfo::isUnconditionalJumpInstruction(inst, inst.ops(operands));
        }

        return true;
    }

    bool eraseDeadInstructionsAfterTerminators(MicroStorage& storage, const MicroOperandStorage& operands)
    {
        bool changed      = false;
        bool inDeadRegion = false;

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt;)
        {
            const MicroInstrRef instRef = it.current;
            const MicroInstr&   inst    = *it;
            ++it;

            if (inst.op == MicroInstrOpcode::Label)
            {
                inDeadRegion = false;
                continue;
            }

            if (inDeadRegion)
            {
                changed |= storage.erase(instRef);
                continue;
            }

            if (instructionHasNoFallthrough(inst, operands))
                inDeadRegion = true;
        }

        return changed;
    }

    bool eraseCfgUnreachable(MicroBuilder& builder, MicroStorage& storage, const MicroOperandStorage&)
    {
        const MicroControlFlowGraph& cfg = builder.controlFlowGraph();
        if (!cfg.instructionCount() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
            return false;

        // Repeated structural rounds and later functions reuse these capacities.
        thread_local std::vector<uint8_t>  reachable;
        thread_local std::vector<uint32_t> stack;
        reachable.assign(cfg.instructionCount(), 0);
        stack.clear();
        stack.push_back(0);
        reachable[0] = 1;

        for (const uint32_t labelIndex : cfg.addressTakenLabelIndices())
        {
            if (reachable[labelIndex])
                continue;
            reachable[labelIndex] = 1;
            stack.push_back(labelIndex);
        }

        const auto instructionRefs = cfg.instructionRefs();

        while (!stack.empty())
        {
            const uint32_t currentIndex = stack.back();
            stack.pop_back();

            for (const uint32_t successorIndex : cfg.successors(currentIndex))
            {
                SWC_ASSERT(successorIndex < reachable.size());
                if (reachable[successorIndex])
                    continue;

                reachable[successorIndex] = 1;
                stack.push_back(successorIndex);
            }
        }

        bool changed = false;
        for (uint32_t instructionIndex = 0; instructionIndex < instructionRefs.size(); ++instructionIndex)
        {
            if (reachable[instructionIndex])
                continue;

            changed |= storage.erase(instructionRefs[instructionIndex]);
        }

        return changed;
    }

    // `b ? 1 : 0` on a boolean byte is the byte itself:
    //
    //     cmp  B, 0 ; je .L0
    //     X = 1 ; jmp .J                      X = zext B
    //   .L0:                          ->    .J:
    //     X = 0
    //   .J:
    //
    // B qualifies when each of its definitions is a setcc or a byte copy of
    // a register that qualifies. Left as a branch, the test of the merged
    // boolean of an `or` or an `and` is threaded back into every test that
    // fed it: the setcc die, each test keeps a data-dependent branch, and
    // the branchless and single-branch forms of the merge never see it.
    bool foldBooleanSelectDiamonds(MicroStorage& storage, MicroOperandStorage& operands, const Encoder* encoder)
    {
        std::vector<MicroInstrRef>                          order;
        std::unordered_map<uint64_t, uint32_t>              labelUses;
        std::unordered_map<uint32_t, std::vector<uint32_t>> defsOf;
        std::unordered_map<uint32_t, uint32_t>              usesOf;
        bool                                                hasCandidate = false;
        for (auto it = storage.view().begin(); it != storage.view().end(); ++it)
        {
            const MicroInstr&        inst = *it;
            const MicroInstrOperand* ops  = inst.ops(operands);
            if (inst.op == MicroInstrOpcode::JumpReg)
                return false;
            if (inst.op == MicroInstrOpcode::JumpCond && ops)
                ++labelUses[ops[2].valueU64];
            if (inst.op == MicroInstrOpcode::CmpRegImm && ops && ops[1].opBits == MicroOpBits::B8 && !ops[2].hasWideImmediateValue() && ops[2].valueU64 == 0)
                hasCandidate = true;
            if (inst.op != MicroInstrOpcode::Label)
            {
                const MicroInstrUseDef useDef = inst.collectUseDef(operands, encoder);
                for (const MicroReg reg : useDef.defs)
                {
                    if (reg.isVirtualInt())
                        defsOf[reg.index()].push_back(static_cast<uint32_t>(order.size()));
                }
                for (const MicroReg reg : useDef.uses)
                {
                    if (reg.isVirtualInt())
                        ++usesOf[reg.index()];
                }
            }
            order.push_back(it.current);
        }
        if (!hasCandidate)
            return false;

        // The left test of an `and` leaves on a zero byte: `cmp S, 0 ; je`.
        std::unordered_set<uint32_t> andLeftTests;
        for (size_t i = 0; i + 1 < order.size(); ++i)
        {
            const MicroInstr&        cmp     = *storage.ptr(order[i]);
            const MicroInstr&        jump    = *storage.ptr(order[i + 1]);
            const MicroInstrOperand* cmpOps  = cmp.ops(operands);
            const MicroInstrOperand* jumpOps = jump.ops(operands);
            if (cmp.op == MicroInstrOpcode::CmpRegImm && jump.op == MicroInstrOpcode::JumpCond && cmpOps && jumpOps && cmpOps[0].reg.isVirtualInt() &&
                cmpOps[1].opBits == MicroOpBits::B8 && !cmpOps[2].hasWideImmediateValue() && cmpOps[2].valueU64 == 0 && jumpOps[0].cpuCond == MicroCond::Equal)
                andLeftTests.insert(cmpOps[0].reg.index());
        }
        // The merged result of an `and` is left to the forms that make the
        // whole `and` branchless; this fold would keep the branch of its left test.
        const auto isAndResult = [&](MicroReg reg) {
            const auto defs = defsOf.find(reg.index());
            if (defs == defsOf.end())
                return false;
            for (const uint32_t index : defs->second)
            {
                const MicroInstr* defPtr = storage.ptr(order[index]);
                if (!defPtr)
                    return true;
                const MicroInstr&        def    = *defPtr;
                const MicroInstrOperand* defOps = def.ops(operands);
                if (def.op == MicroInstrOpcode::LoadRegReg && defOps && defOps[1].reg.isVirtualInt() && andLeftTests.contains(defOps[1].reg.index()))
                    return true;
            }
            return false;
        };

        // 0: unknown, 1: in progress or proven, 2: refuted.
        std::unordered_map<uint32_t, uint8_t> booleanState;
        const auto                            isBoolean = [&](const auto& self, MicroReg reg) -> bool {
            if (!reg.isVirtualInt())
                return false;
            uint8_t& state = booleanState[reg.index()];
            if (state)
                return state == 1;
            state            = 1;
            const auto* defs = defsOf.find(reg.index()) != defsOf.end() ? &defsOf[reg.index()] : nullptr;
            bool        ok   = defs && !defs->empty();
            for (size_t i = 0; ok && i < defs->size(); ++i)
            {
                // A fold earlier in this walk may have erased the definition.
                const MicroInstr* defPtr = storage.ptr(order[(*defs)[i]]);
                if (!defPtr)
                {
                    ok = false;
                    break;
                }
                const MicroInstr&        def    = *defPtr;
                const MicroInstrOperand* defOps = def.ops(operands);
                if (def.op == MicroInstrOpcode::SetCondReg && defOps && defOps[0].reg == reg)
                    continue;
                if (def.op == MicroInstrOpcode::LoadRegReg && defOps && defOps[0].reg == reg && defOps[2].opBits == MicroOpBits::B8 && self(self, defOps[1].reg))
                    continue;
                if (def.op == MicroInstrOpcode::LoadZeroExtRegReg && defOps && defOps[0].reg == reg && defOps[3].opBits == MicroOpBits::B8 && self(self, defOps[1].reg))
                    continue;
                if (def.op == MicroInstrOpcode::OpBinaryRegReg && defOps && defOps[0].reg == reg && defOps[2].opBits == MicroOpBits::B8 &&
                    (defOps[3].microOp == MicroOp::And || defOps[3].microOp == MicroOp::Or || defOps[3].microOp == MicroOp::Xor) && self(self, defOps[1].reg))
                    continue;
                ok = false;
            }
            booleanState[reg.index()] = ok ? 1 : 2;
            return ok;
        };

        const auto immediateLoad = [&](size_t index, MicroReg& outReg, uint64_t& outValue) {
            const MicroInstr*        inst = index < order.size() ? storage.ptr(order[index]) : nullptr;
            const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!ops || inst->op != MicroInstrOpcode::LoadRegImm || !ops[0].reg.isVirtualInt() || (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64) ||
                ops[2].hasWideImmediateValue() || ops[2].valueU64 > 1)
                return false;
            outReg   = ops[0].reg;
            outValue = ops[2].valueU64;
            return true;
        };

        // The compare's flags must not reach a reader past the join.
        const auto flagsDeadFrom = [&](size_t from) {
            for (size_t k = from; k < order.size(); ++k)
            {
                // A label on the way leaves the flags of this path as they are.
                const MicroInstr&     next  = *storage.ptr(order[k]);
                const MicroInstrFlags flags = MicroInstr::info(next.op).flags;
                if (next.op == MicroInstrOpcode::Label)
                    continue;
                if (next.op == MicroInstrOpcode::Ret)
                    return true;
                if (flags.has(MicroInstrFlagsE::UsesCpuFlags) || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                    flags.has(MicroInstrFlagsE::IsCallInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    return false;
                if (flags.has(MicroInstrFlagsE::DefinesCpuFlags) && MicroPassHelpers::instructionActuallyDefinesCpuFlags(next, next.ops(operands)))
                    return true;
            }
            return false;
        };

        const auto tryFoldBooleanIncrement = [&](size_t i) {
            const MicroInstrOperand* cmpOps  = storage.ptr(order[i])->ops(operands);
            const MicroInstrOperand* jumpOps = storage.ptr(order[i + 1])->ops(operands);
            const MicroInstr&        copy    = *storage.ptr(order[i + 2]);
            const MicroInstr&        add     = *storage.ptr(order[i + 3]);
            const MicroInstr&        back    = *storage.ptr(order[i + 4]);
            const MicroInstr&        label   = *storage.ptr(order[i + 5]);
            const MicroInstrOperand* copyOps = copy.ops(operands);
            const MicroInstrOperand* addOps  = add.ops(operands);
            const MicroInstrOperand* backOps = back.ops(operands);
            const MicroInstrOperand* lblOps  = label.ops(operands);
            if (copy.op != MicroInstrOpcode::LoadRegReg || add.op != MicroInstrOpcode::OpBinaryRegImm || back.op != MicroInstrOpcode::LoadRegReg ||
                label.op != MicroInstrOpcode::Label || !copyOps || !addOps || !backOps || !lblOps)
                return false;
            const MicroReg    temp = copyOps[0].reg;
            const MicroReg    acc  = copyOps[1].reg;
            const MicroOpBits bits = copyOps[2].opBits;
            if (bits != MicroOpBits::B64 && bits != MicroOpBits::B32)
                return false;
            if (!temp.isVirtualInt() || !acc.isVirtualInt() || temp == acc || addOps[0].reg != temp || addOps[1].opBits != bits || (addOps[2].microOp != MicroOp::Add && addOps[2].microOp != MicroOp::Subtract) ||
                addOps[3].hasWideImmediateValue() || addOps[3].valueU64 != 1 || backOps[0].reg != acc || backOps[1].reg != temp || backOps[2].opBits != bits)
                return false;
            if (lblOps[0].valueU64 != jumpOps[2].valueU64 || labelUses[jumpOps[2].valueU64] != 1)
                return false;
            // A 32-bit add clears the upper half on the path that skipped
            // the increment too: every other write of X must clear it already.
            if (bits == MicroOpBits::B32)
            {
                for (const uint32_t index : defsOf[acc.index()])
                {
                    const MicroInstr* defPtr = storage.ptr(order[index]);
                    if (!defPtr)
                        return false;
                    const MicroInstr&        def    = *defPtr;
                    const MicroInstrOperand* defOps = def.ops(operands);
                    const uint8_t            mask   = MicroInstr::info(def.op).opBitsMask;
                    if (def.op == MicroInstrOpcode::ClearReg && defOps && defOps[0].reg == acc)
                        continue;
                    if (!defOps || defOps[0].reg != acc || !mask || defOps[std::countr_zero(mask)].opBits != MicroOpBits::B32)
                        return false;
                }
            }
            const MicroReg flag = cmpOps[0].reg;
            if (flag == temp || flag == acc || isAndResult(flag) || defsOf[temp.index()].size() != 2 || usesOf[temp.index()] != 2 || !isBoolean(isBoolean, flag) || !flagsDeadFrom(i + 6))
                return false;

            // Inserting appends to the operand storage and may move it: read the operation now.
            const MicroOp     addOp = addOps[2].microOp;
            MicroInstrOperand extOps[4];
            extOps[0].reg    = temp;
            extOps[1].reg    = flag;
            extOps[2].opBits = MicroOpBits::B32;
            extOps[3].opBits = MicroOpBits::B8;
            storage.insertDerivedBefore(operands, order[i], MicroInstrOpcode::LoadZeroExtRegReg, extOps);
            MicroInstrOperand addRegOps[4];
            addRegOps[0].reg     = acc;
            addRegOps[1].reg     = temp;
            addRegOps[2].opBits  = bits;
            addRegOps[3].microOp = addOp;
            storage.insertDerivedBefore(operands, order[i], MicroInstrOpcode::OpBinaryRegReg, addRegOps);
            for (size_t k = i; k < i + 6; ++k)
                storage.erase(order[k]);
            return true;
        };

        bool changed = false;
        for (size_t i = 0; i + 5 < order.size(); ++i)
        {
            const MicroInstr*        cmp    = storage.ptr(order[i]);
            const MicroInstrOperand* cmpOps = cmp->ops(operands);
            if (cmp->op != MicroInstrOpcode::CmpRegImm || !cmpOps || cmpOps[1].opBits != MicroOpBits::B8 || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0)
                continue;
            const MicroInstr*        jump    = storage.ptr(order[i + 1]);
            const MicroInstrOperand* jumpOps = jump->ops(operands);
            if (jump->op != MicroInstrOpcode::JumpCond || !jumpOps || (jumpOps[0].cpuCond != MicroCond::Equal && jumpOps[0].cpuCond != MicroCond::NotEqual))
                continue;
            // The one-armed form, `if b { x += 1 }`, adds the byte, and
            // `if b { x -= 1 }` subtracts it:
            //
            //     cmp  B, 0 ; je .L
            //     T = X ; T += 1 ; X = T              T = zext B ; X += T
            //   .L:
            if (jumpOps[0].cpuCond == MicroCond::Equal && tryFoldBooleanIncrement(i))
            {
                changed = true;
                i += 5;
                continue;
            }
            if (i + 7 >= order.size())
                continue;
            MicroReg firstReg, secondReg;
            uint64_t firstValue = 0, secondValue = 0;
            if (!immediateLoad(i + 2, firstReg, firstValue))
                continue;
            const MicroInstr*        skip    = storage.ptr(order[i + 3]);
            const MicroInstrOperand* skipOps = skip->ops(operands);
            const MicroInstr*        target  = storage.ptr(order[i + 4]);
            const MicroInstrOperand* tgtOps  = target->ops(operands);
            const MicroInstr*        join    = storage.ptr(order[i + 6]);
            const MicroInstrOperand* joinOps = join->ops(operands);
            if (skip->op != MicroInstrOpcode::JumpCond || !skipOps || skipOps[0].cpuCond != MicroCond::Unconditional ||
                target->op != MicroInstrOpcode::Label || !tgtOps || tgtOps[0].valueU64 != jumpOps[2].valueU64 || labelUses[jumpOps[2].valueU64] != 1 ||
                join->op != MicroInstrOpcode::Label || !joinOps || joinOps[0].valueU64 != skipOps[2].valueU64)
                continue;
            if (!immediateLoad(i + 5, secondReg, secondValue) || secondReg != firstReg || firstValue == secondValue)
                continue;
            // The fall-through holds the value for B != 0 after `je`, for B == 0 after `jne`.
            const uint64_t valueWhenSet = jumpOps[0].cpuCond == MicroCond::Equal ? firstValue : secondValue;
            if (valueWhenSet != 1 || firstReg == cmpOps[0].reg || isAndResult(cmpOps[0].reg) || !isBoolean(isBoolean, cmpOps[0].reg))
                continue;

            if (!flagsDeadFrom(i + 7))
                continue;

            MicroInstrOperand extOps[4];
            extOps[0].reg    = firstReg;
            extOps[1].reg    = cmpOps[0].reg;
            extOps[2].opBits = MicroOpBits::B32;
            extOps[3].opBits = MicroOpBits::B8;
            storage.insertDerivedBefore(operands, order[i], MicroInstrOpcode::LoadZeroExtRegReg, extOps);
            for (size_t k = i; k < i + 6; ++k)
                storage.erase(order[k]);
            changed = true;
            i += 6;
        }
        return changed;
    }

}

Result MicroBranchSimplifyPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);

    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;
    if (storage.count() == 0)
        return Result::Continue;

    if (late_)
    {
        // Late transforms consult label counts, never register mentions.
        thread_local BranchScanCache scanCache{.countMentions = false};
        scanCache.invalidate();
        scanCache.ensureLayout(storage, operands);
        const bool hasSetCondition = scanCache.scan.layout.hasSetCondition;
        if (!scanCache.scan.layout.hasConditionalJump && !hasSetCondition)
            return Result::Continue;

        bool lateChanged = false;
        if (scanCache.scan.layout.hasConditionalJump)
        {
            lateChanged = speculateCheapElseArms(storage, operands, scanCache);
            if (lateChanged)
                scanCache.invalidate();
            if (threadShortCircuitReturnValues(storage, operands, context.builder, scanCache))
            {
                lateChanged = true;
                scanCache.invalidate();
            }
            lateChanged |= foldAbsoluteRangeTests(storage, operands, context, scanCache);
        }
        if (hasSetCondition)
        {
            std::optional<MicroSsaState> localSsaState;
            MicroSsaState&               ssaScratch = context.ssaState ? *context.ssaState : localSsaState.emplace();
            if (lateChanged && context.ssaState)
                context.ssaState->invalidate();
            if (lateChanged)
                context.builder->invalidateControlFlowGraph();
            const MicroSsaState* ssaState = MicroSsaState::ensureFor(context, ssaScratch);
            if (ssaState && ssaState->isValid())
            {
                SWC_ASSERT(context.ssaValueScratch != nullptr);
                MicroSsaValueScratch& scratch = *context.ssaValueScratch;
                computeSsaKnownValues<tryInferInstructionConstant>(scratch.knownValues, scratch.flags, *ssaState, storage, operands);
                lateChanged |= foldDecidedBooleans(storage, operands, *ssaState, scratch.knownValues, scratch.flags);
            }
        }
        if (lateChanged)
        {
            context.passChanged = true;
            context.builder->invalidateControlFlowGraph();
            if (context.ssaState)
                context.ssaState->invalidate();
        }
        return Result::Continue;
    }

    // One walk of the instruction stream serves every transform below that opens on
    // the program order and its label and register counts. It only describes the
    // stream as it stands, so a transform that rewrites it drops the walk, and the
    // next reader pays for a new one; a run where nothing fires pays for exactly one.
    thread_local BranchScanCache scanCache;
    scanCache.invalidate();
    scanCache.ensureLayout(storage, operands);
    const bool hasConditionalJump = scanCache.scan.layout.hasConditionalJump;
    // Every branch-shaped transform needs a conditional jump, a condition result, or a label.
    // Keep the linear dead-tail cleanup, which also applies to straight-line code.
    if (!hasConditionalJump && !scanCache.scan.layout.hasSetCondition && !scanCache.scan.layout.hasAnyLabel)
    {
        const bool deadTailChanged = eraseDeadInstructionsAfterTerminators(storage, operands);
        if (deadTailChanged)
        {
            if (context.builder)
                context.builder->invalidateControlFlowGraph();
            context.passChanged = true;
        }
        return Result::Continue;
    }

    bool foldedDiamonds = false;
    if (hasConditionalJump && scanCache.scan.layout.hasSetCondition && foldBooleanSelectDiamonds(storage, operands, context.encoder))
    {
        foldedDiamonds = true;
        scanCache.invalidate();
        scanCache.ensureLayout(storage, operands);
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
        if (context.ssaState)
            context.ssaState->invalidate();
    }

    // The pre-RA loop provides shared SSA. Construct a fallback only when this
    // pass runs standalone, instead of initializing its many buffers every run.
    // Branch-value folds need SSA only when a conditional branch has a compare,
    // a subtraction or a clear that can produce its flags.
    std::optional<MicroSsaState> localSsaState;
    MicroSsaState&               ssaScratch       = context.ssaState ? *context.ssaState : localSsaState.emplace();
    const bool                   hasSsaBranchWork = hasConditionalJump &&
                                  (scanCache.scan.layout.hasImmediateCompare || scanCache.scan.layout.hasRegisterCompare || scanCache.scan.layout.hasIntegerClear ||
                                   scanCache.scan.layout.hasSubtract);
    const MicroSsaState* ssaState = hasSsaBranchWork ? MicroSsaState::ensureFor(context, ssaScratch) : nullptr;

    SWC_ASSERT(context.ssaValueScratch != nullptr);
    MicroSsaValueScratch& scratch     = *context.ssaValueScratch;
    auto&                 knownValues = scratch.knownValues;
    auto&                 knownFlags  = scratch.flags;
    if (ssaState && ssaState->isValid() && (scanCache.scan.layout.hasImmediateCompare || scanCache.scan.layout.hasRegisterCompare))
        computeSsaKnownValues<tryInferInstructionConstant>(knownValues, knownFlags, *ssaState, storage, operands);

    bool changed = foldedDiamonds;

    thread_local RelocationRefCache relocationCache;
    relocationCache.invalidate();
    const auto rewrote = [&](const bool transformChanged) {
        if (transformChanged)
        {
            changed = true;
            scanCache.invalidate();
            relocationCache.invalidate();
        }

        return transformChanged;
    };

    const ProgramLayout& layout = scanCache.scan.layout;
    if (ssaState && ssaState->isValid() && (layout.hasImmediateCompare || layout.hasRegisterCompare || layout.hasIntegerClear) &&
        (!knownValues.empty() || layout.hasIntegerClear))
        rewrote(foldKnownBranches(storage, operands, *ssaState, knownValues, knownFlags, scanCache.scan.layout, context.builder));
    // The SSA snapshot describes the code before any fold above.
    // Implied branch facts come only from compares of a register against an
    // immediate or another register, or from a subtraction. Avoid building its
    // label maps for a branchy function without one.
    if (!changed && hasConditionalJump && (scanCache.scan.layout.hasImmediateCompare || scanCache.scan.layout.hasRegisterCompare || scanCache.scan.layout.hasSubtract) &&
        ssaState && ssaState->isValid())
        rewrote(foldImpliedBranches(storage, operands, *ssaState, scanCache.scan.layout, CallConv::get(context.callConvKind).stackPointer, context.builder));

    if (changed && context.builder)
        context.builder->invalidateControlFlowGraph();
    // Threading one exit of an `and` chain exposes the next join to the
    // fuse, and the fused test to the next threading: a chain settles in
    // one run instead of one link per optimization sweep.

    thread_local ProgramLayoutCache shortCircuitLayout;
    const auto                      K_MAX_THREAD_ROUNDS = MicroOptimizationLimits::configured(context.optimizer().iterations.branchThreadRounds, MicroOptimizationLimits::BranchSimplify::K_MAX_THREAD_ROUNDS);
    uint32_t                        rounds              = 0;
    bool                            stopped             = false;
    for (uint32_t round = 0; round < K_MAX_THREAD_ROUNDS; ++round)
    {
        ++rounds;
        shortCircuitLayout.invalidate();
        if (round == 0 && scanCache.layoutBuilt)
            shortCircuitLayout.borrow(scanCache.scan.layout);
        // The first round can reuse the earlier scan unless a preceding fold rewrote
        // the stream. Every fusion needs both a SetCondReg producer and a CmpRegImm
        // that tests its materialized boolean.
        const bool canFuse = round != 0 || !scanCache.layoutBuilt ||
                             (scanCache.scan.layout.hasSetCondition && scanCache.scan.layout.hasImmediateCompare);
        bool roundChanged = canFuse && splitFloatEqualityBranches(storage, operands, context.builder);
        roundChanged |= canFuse && fuseMaterializedBoolBranches(storage, operands, context.builder);
        if (roundChanged)
            shortCircuitLayout.invalidate();
        const BranchScan* currentBranchScan = !roundChanged && scanCache.built ? &scanCache.scan : nullptr;
        const bool        coalesced         = coalesceShortCircuitResults(storage, operands, context, shortCircuitLayout, relocationCache, currentBranchScan);
        roundChanged |= coalesced;
        if (coalesced)
        {
            currentBranchScan = nullptr;
            shortCircuitLayout.invalidate();
            relocationCache.invalidate();
        }
        const RetainedCountTable* currentMentions = currentBranchScan ? &currentBranchScan->mentions : nullptr;
        if (threadInlinedBooleanBranches(storage, operands, context.builder, shortCircuitLayout, currentMentions))
        {
            roundChanged = true;
            shortCircuitLayout.invalidate();
        }
        roundChanged |= threadShortCircuitExits(storage, operands, context.builder, shortCircuitLayout);
        // The first-round scan can rule out labels without collecting jump
        // targets and relocations. A preceding rewrite makes it stale.
        if (roundChanged || !scanCache.layoutBuilt || scanCache.scan.layout.hasAnyLabel)
            roundChanged |= eraseUnreferencedLabels(storage, operands, context, relocationCache);
        stopped = roundChanged;
        if (!roundChanged)
            break;
        rewrote(true);
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    if (context.optimizerStats)
        context.optimizerStats->observeBudget("branch-thread-rounds", rounds, K_MAX_THREAD_ROUNDS, stopped);
    if (changed && context.builder)
        context.builder->invalidateControlFlowGraph();
    rewrote(convertEqualityChainsToBitTests(storage, operands, context, scanCache, relocationCache));
    rewrote(convertSwitchesToPackedTables(storage, operands, context, scanCache, relocationCache));
    rewrote(convertEqualityBranchesToBitTests(storage, operands, context, scanCache, relocationCache));
    // A range exit pair needs immediate compares and conditional jumps.
    // Reuse the current layout when the earlier transforms left it intact.
    if (!scanCache.layoutBuilt || (scanCache.scan.layout.hasImmediateCompare && scanCache.scan.layout.hasConditionalJump))
        rewrote(foldRangeChecks(storage, operands, context));
    if (changed && context.builder)
        context.builder->invalidateControlFlowGraph();
    // A whole `or` chain goes at once, before the two-link form takes its tail.
    rewrote(convertOrChainsToBranchless(storage, operands, context, scanCache));
    rewrote(mergeExclusiveShortCircuitExits(storage, operands, context, scanCache));
    rewrote(convertThreeWaySignDiamonds(storage, operands, context, scanCache, relocationCache));
    // Both comparison shapes consume a setcc and branch before the repeated load.
    if (!scanCache.layoutBuilt || (scanCache.scan.layout.hasSetCondition && scanCache.scan.layout.hasConditionalJump))
        rewrote(forwardRepeatedMemoryCompareInShortCircuit(storage, operands, context, relocationCache, scanCache));
    // A matching chain has both a conditional jump and a setcc. Use the
    // existing layout only while it still describes the current stream.
    if (!scanCache.layoutBuilt || (scanCache.scan.layout.hasConditionalJump && scanCache.scan.layout.hasSetCondition))
        rewrote(convertShortCircuitBooleans(storage, operands, context, scanCache));
    if (changed && context.builder)
        context.builder->invalidateControlFlowGraph();
    // This fold needs immediate compares and a setcc result before the boolean and.
    if (!scanCache.layoutBuilt || (scanCache.scan.layout.hasImmediateCompare && scanCache.scan.layout.hasSetCondition))
        rewrote(foldRangeAnds(storage, operands, context, scanCache));

    if (changed && context.builder)
        context.builder->invalidateControlFlowGraph();

    // A float select starts at a conditional jump, and building the richer
    // branch scan is unnecessary when the current layout excludes one.
    if (!scanCache.layoutBuilt || scanCache.scan.layout.hasConditionalJump)
        rewrote(convertFloatSelectsToMinMax(storage, operands, context, scanCache));
    // The small branch-to-cmov pattern starts at a conditional jump.
    if ((!scanCache.layoutBuilt || scanCache.scan.layout.hasConditionalJump) &&
        rewrote(convertBranchesToConditionalMoves(storage, operands, context)))
    {
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }

    bool structuralChanged = true;
    while (structuralChanged)
    {
        structuralChanged = false;

        {
            // The branch scan already has the current layout when earlier transforms
            // inspected this stream without rewriting it.
            scanCache.ensureLayout(storage, operands);
            ProgramLayout& layout = scanCache.scan.layout;
            if (layout.hasAnyLabel)
            {
                structuralChanged |= redirectJumpChains(storage, operands, layout);
                const bool erasedImmediateJumps = eraseJumpsToImmediateLabels(storage, operands, layout);
                structuralChanged |= erasedImmediateJumps;
                // Retargeting preserves layout; erasing jumps leaves holes that the
                // adjacent-label query deliberately rejects, so rebuild only then.
                if (erasedImmediateJumps)
                    buildProgramLayout(layout, storage, operands);
                structuralChanged |= invertJumpOverAdjacentJump(storage, operands, layout);
            }
        }
        structuralChanged |= eraseDeadInstructionsAfterTerminators(storage, operands);

        if (structuralChanged && context.builder)
            context.builder->invalidateControlFlowGraph();

        // With no labels, the linear terminator sweep above removes every
        // unreachable instruction. A rewrite may have changed that layout.
        if (context.builder && scanCache.scan.layout.hasAnyLabel)
        {
            const bool erasedUnreachable = eraseCfgUnreachable(*context.builder, storage, operands);
            if (erasedUnreachable)
            {
                context.builder->invalidateControlFlowGraph();
                structuralChanged = true;
            }
        }

        rewrote(structuralChanged);
    }

    thread_local JumpLabelReferenceCache jumpLabelCache;
    jumpLabelCache.invalidate();
    // The richer branch scan already counted these jumps when its snapshot is
    // still current and no computed jump interrupted the count.
    if (scanCache.built && !scanCache.scan.hiddenJump)
        jumpLabelCache.borrow(scanCache.scan.labelReferences);
    // Both shapes begin at a conditional jump. Reuse the current layout when
    // the structural cleanup above left its instruction stream unchanged.
    if ((!scanCache.layoutBuilt || scanCache.scan.layout.hasConditionalJump) &&
        rewrote(factorByteMultiplyDiamond(storage, operands, context, jumpLabelCache)))
    {
        jumpLabelCache.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }

    if ((!scanCache.layoutBuilt || scanCache.scan.layout.hasConditionalJump) &&
        rewrote(convertBooleanGuardPairs(storage, operands, context, jumpLabelCache)))
    {
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }

    // Diamond if-conversion reads the liveness of what each arm writes off
    // SSA, so it runs on the settled IR; the analysis built above is stale
    // once anything changed, and is rebuilt lazily only for a function that
    // actually holds a diamond.
    if (changed)
    {
        ssaScratch.invalidate();
    }

    // Every remaining if-conversion needs a conditional JumpCond. The shared
    // layout still describes the stream only when no preceding rewrite dropped it.
    if (scanCache.layoutBuilt && !scanCache.scan.layout.hasConditionalJump)
    {
        if (changed)
        {
            if (context.builder)
                context.builder->invalidateControlFlowGraph();
            context.passChanged = true;
        }
        return Result::Continue;
    }

    thread_local DiamondScanCache diamondCache;
    // Earlier transforms may already have indexed this unchanged relocation list.
    const BranchScan* currentBranchScan = scanCache.built && !scanCache.scan.hiddenJump ? &scanCache.scan : nullptr;
    diamondCache.reset(relocationCache, currentBranchScan);
    if (convertComparedLoadDiamond(storage, operands, context, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    if (convertAdjacentLoadDiamond(storage, operands, context, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    if (forwardComparedLoadIntoDiamondArm(storage, operands, context, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    if (convertComparedMemoryNarrowSaturatingSubtract(storage, operands, context, ssaScratch, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    if (convertRepeatedLoadNarrowAbsoluteDifference(storage, operands, context, ssaScratch, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    if (convertComparedLoadsSubtractDiamond(storage, operands, context, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    if (convertGuardedSelectDiamonds(storage, operands, context, ssaScratch, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }
    else if (convertDiamondsToConditionalMoves(storage, operands, context, ssaScratch, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }

    if (BranchSimplify::convertFloatStoreTriangles(context))
    {
        changed = true;
        diamondCache.invalidate();
        ssaScratch.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }

    if (!changed && convertTrianglesToConditionalMoves(storage, operands, context, ssaScratch, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }

    if (convertEarlyReturnsToSelects(storage, operands, context, diamondCache))
    {
        changed = true;
        diamondCache.invalidate();
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
    }

    if (changed)
    {
        if (context.builder)
            context.builder->invalidateControlFlowGraph();
        context.passChanged = true;
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();

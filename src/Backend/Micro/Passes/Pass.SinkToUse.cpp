#include "pch.h"
#include "Backend/Micro/Passes/Pass.SinkToUse.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroDenseRegIndex.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.Peephole.Core.h"
#include "Support/Core/SmallVector.h"
#include "Support/Report/Assert.h"

// See the header for why this exists. One round finds every definition that
// can legally sit just before its single consumer and moves it there; chains
// resolve over successive rounds when a consumer moves farther than its
// producer's destination in the current instruction listing.

SWC_BEGIN_NAMESPACE();

namespace
{

    // How far a definition may sink. The point is collapsing the long
    // materialize-everything-then-compute runs a block is emitted as; a bound
    // keeps the barrier scans linear in practice.
    using MicroOptimizationLimits::SinkToUse::K_MAX_SINK_DISTANCE;
    using MicroOptimizationLimits::SinkToUse::K_MAX_TREE_DEPTH;

    struct RegCounts
    {
        uint32_t definitions  = 0;
        uint32_t uses         = 0;
        uint32_t onlyUseIndex = 0;
    };

    struct Move
    {
        MicroInstrRef                  ref;
        MicroInstrRef                  beforeRef;
        MicroInstrOpcode               op = MicroInstrOpcode::Nop;
        SmallVector<MicroInstrOperand> ops;
        bool                           foldAddress = false;
        bool                           replaceCopy = false;
    };

    struct SinkScratch
    {
        std::vector<MicroInstrRef>    instructionRefs;
        std::vector<uint32_t>         blockIds;
        std::vector<MicroInstrUseDef> useDefs;
        MicroDenseRegIndex            virtualRegs;
        std::vector<RegCounts>        regCounts;
        FlatKeySet                    relocationRefs;
        std::vector<Move>             moves;
        MicroPeephole::LazyU32Set     foldedConsumers;
        std::vector<uint32_t>         treeRoots;
    };

    thread_local SinkScratch sinkScratch;

    // A definition this pass may move: writes exactly one virtual register,
    // reads and writes no CPU flags, has no side effect beyond that write,
    // and stays inside one block by construction of the checks around it.
    bool isSinkableDefinition(const MicroInstr& inst, const MicroInstrUseDef& useDef, const MicroOperandStorage& operands)
    {
        const MicroInstrDef& info = MicroInstr::info(inst.op);
        if (MicroPassHelpers::instructionMayDefineCpuFlags(inst, operands) ||
            info.flags.has(MicroInstrFlagsE::UsesCpuFlags) ||
            info.flags.has(MicroInstrFlagsE::WritesMemory) ||
            info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
            info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
            info.flags.has(MicroInstrFlagsE::JumpInstruction))
            return false;
        if (inst.op == MicroInstrOpcode::Label ||
            inst.op == MicroInstrOpcode::Push ||
            inst.op == MicroInstrOpcode::Pop)
            return false;
        if (useDef.isCall)
            return false;

        if (useDef.defs.size() != 1 || !useDef.defs[0].isVirtual())
            return false;
        // Sinking a definition to its reader ends its result's live range
        // there but stretches every register it reads down to the same
        // point. A materialization reads nothing, a load one base register:
        // the move costs nothing or breaks even. A compute over two registers
        // sunk to the end of a chain keeps both alive across everything in
        // between; a run of them turns a block into every load first and
        // every compute last, and the allocator pays the width of the run.
        uint32_t virtualReads = 0;
        for (const MicroReg used : useDef.uses)
        {
            if (used.isVirtual())
            {
                if (++virtualReads > 1)
                    return false;
            }
            else if (!used.isInt() && !used.isFloat())
                return false;
        }
        return true;
    }

    // Argument staging has already consumed the old destination. Copying a
    // virtual value before a call can therefore end the source's live range at
    // the call, while the destination already needs to survive it. Neither
    // register may participate in the call itself, including an indirect target.
    bool hoistCopiesAcrossCalls(MicroPassContext& context)
    {
        auto&                      storage  = *context.instructions;
        auto&                      operands = *context.operands;
        std::vector<MicroInstrRef> calls;
        for (auto it = storage.view().begin(); it != storage.view().end(); ++it)
            if (MicroInstr::info(it->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                calls.push_back(it.current);

        bool changed = false;
        for (const auto callRef : calls)
        {
            const auto*      call = storage.ptr(callRef);
            MicroInstrUseDef callUseDef;
            call->collectUseDef(callUseDef, operands, context.encoder);
            auto copyRef = storage.findNextInstructionRef(callRef);
            while (copyRef.isValid())
            {
                const auto* copy = storage.ptr(copyRef);
                if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
                    break;
                const auto* ops = copy->ops(operands);
                if (!ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() || ops[2].opBits != MicroOpBits::B64)
                    break;
                bool conflict = false;
                for (const auto reg : {ops[0].reg, ops[1].reg})
                    if (std::ranges::find(callUseDef.uses, reg) != callUseDef.uses.end() ||
                        std::ranges::find(callUseDef.defs, reg) != callUseDef.defs.end())
                        conflict = true;
                if (conflict || MicroPassHelpers::isRegisterLiveAfterInstruction(context, copyRef, ops[1].reg))
                    break;
                const auto              next          = storage.findNextInstructionRef(copyRef);
                const MicroInstrOperand replacement[] = {ops[0], ops[1], ops[2]};
                storage.insertDerivedBefore(operands, callRef, MicroInstrOpcode::LoadRegReg, replacement);
                storage.erase(copyRef);
                context.builder->invalidateControlFlowGraph();
                copyRef = next;
                changed = true;
            }
        }
        if (changed)
        {
            MicroPassHelpers::invalidateCfgAndSsa(context);
        }
        return changed;
    }

    // A copy into a variable's home that only the branches leaving a straight run
    // read: `d = s`, then conditional jumps out of the run, then an unconditional
    // jump that no longer reaches `d`. The run's own path never needs the copy,
    // so it moves to the head of each label those jumps alone reach. A decoder's
    // fast path that keeps `literalLength` for its slow path stops copying it.
    bool sinkCopiesIntoColdTargets(MicroPassContext& context)
    {
        if (!context.builder)
            return false;
        // Only a loop's fast path pays for the copy on every trip; a function without labels
        // has none, and must not build the graph for this.
        bool hasLabel = false;
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt && !hasLabel; ++it)
            hasLabel = it->op == MicroInstrOpcode::Label;
        if (!hasLabel)
            return false;
        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.supportsDeadCodeLiveness() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.hasLoop())
            return false;

        MicroStorage&                        storage  = *context.instructions;
        MicroOperandStorage&                 operands = *context.operands;
        const std::span<const MicroInstrRef> refs     = cfg.instructionRefs();
        const uint32_t                       count    = static_cast<uint32_t>(refs.size());

        struct Sink
        {
            MicroInstrRef                    eraseRef;
            std::array<MicroInstrOperand, 3> copy{};
            SmallVector<MicroInstrRef, 2>    before;
        };
        std::vector<Sink> sinks;
        uint32_t          queries = 0;

        for (uint32_t i = 0; i < count; ++i)
        {
            const MicroInstr* copyInst = storage.ptr(refs[i]);
            if (!copyInst || copyInst->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrOperand* copy = copyInst->ops(operands);
            const MicroReg           dst  = copy[0].reg;
            const MicroReg           src  = copy[1].reg;
            if (!dst.isVirtualInt() || !src.isVirtualInt() || dst == src)
                continue;

            SmallVector<uint32_t, 4> targets;
            uint32_t                 exitIndex = MicroControlFlowGraph::K_NO_INDEX;
            bool                     failed    = false;
            const uint32_t           limit     = std::min(count, i + 1 + MicroOptimizationLimits::SinkToUse::K_COLD_COPY_WINDOW);
            for (uint32_t j = i + 1; j < limit && !failed; ++j)
            {
                const MicroInstr* inst = storage.ptr(refs[j]);
                if (!inst || inst->op == MicroInstrOpcode::Label || inst->op == MicroInstrOpcode::JumpCondImm ||
                    inst->op == MicroInstrOpcode::JumpReg || inst->op == MicroInstrOpcode::Ret)
                {
                    failed = true;
                    break;
                }
                if (MicroPassHelpers::regTouch(*inst, operands, dst, context.encoder).any() ||
                    MicroPassHelpers::regTouch(*inst, operands, src, context.encoder).def)
                {
                    failed = true;
                    break;
                }
                if (inst->op != MicroInstrOpcode::JumpCond)
                    continue;
                const MicroInstrOperand* jump = inst->ops(operands);
                if (jump[0].cpuCond == MicroCond::Unconditional)
                {
                    exitIndex = j;
                    break;
                }
                const uint32_t target = cfg.indexOfLabel(jump[2].valueU64);
                if (target == MicroControlFlowGraph::K_NO_INDEX)
                {
                    failed = true;
                    break;
                }
                if (std::ranges::find(targets, target) == targets.end())
                    targets.push_back(target);
            }
            if (failed || exitIndex == MicroControlFlowGraph::K_NO_INDEX || targets.empty() || targets.size() > 4)
                continue;

            // The run must be straight-line up to its exit, and the labels each target
            // opens must be reached only by the run's own jumps or by the label before.
            // A run of adjacent labels is one landing site.
            SmallVector<uint32_t, 2> landings;
            bool                     shape = true;
            for (const uint32_t target : targets)
            {
                uint32_t first = target;
                while (first > 0 && storage.ptr(refs[first - 1]) && storage.ptr(refs[first - 1])->op == MicroInstrOpcode::Label)
                    --first;
                uint32_t last = target;
                while (last + 1 < count && storage.ptr(refs[last + 1]) && storage.ptr(refs[last + 1])->op == MicroInstrOpcode::Label)
                    ++last;
                if (first <= exitIndex || last + 1 >= count)
                {
                    shape = false;
                    break;
                }
                for (uint32_t label = first; label <= last; ++label)
                {
                    if (std::ranges::find(cfg.addressTakenLabelIndices(), label) != cfg.addressTakenLabelIndices().end())
                        shape = false;
                    for (const uint32_t pred : cfg.predecessors(label))
                        if ((pred <= i || pred >= exitIndex) && !(label > first && pred == label - 1))
                            shape = false;
                }
                if (std::ranges::find(landings, last) == landings.end())
                    landings.push_back(last);
            }
            if (!shape || landings.size() > 2)
                continue;

            if (queries + 1 + landings.size() > MicroOptimizationLimits::SinkToUse::K_COLD_COPY_QUERIES)
                break;
            queries += 1 + static_cast<uint32_t>(landings.size());
            if (MicroPassHelpers::isRegisterLiveAfterInstruction(context, refs[exitIndex], dst))
                continue;

            Sink sink;
            sink.eraseRef = refs[i];
            std::copy_n(copy, 3, sink.copy.begin());
            for (const uint32_t landing : landings)
                if (MicroPassHelpers::isRegisterLiveAfterInstruction(context, refs[landing], dst))
                    sink.before.push_back(refs[landing + 1]);
            if (sink.before.empty())
                continue;
            sinks.push_back(std::move(sink));
        }

        if (sinks.empty())
            return false;

        for (const Sink& sink : sinks)
            for (const MicroInstrRef beforeRef : sink.before)
                storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::LoadRegReg, sink.copy);
        for (const Sink& sink : sinks)
            storage.erase(sink.eraseRef);

        MicroPassHelpers::invalidateCfgAndSsa(context);
        return true;
    }

    // Recreate a two-LEA return address on a successful loop exit when the
    // original base and index already survive the call on failure.
    bool sinkIndexedReturnAddress(MicroPassContext& context)
    {
        auto& storage  = *context.instructions;
        auto& operands = *context.operands;
        if (!context.builder->hasLabelReferences())
            return false;

        const auto&          conv = CallConv::get(context.callConvKind);
        FlatKeySet           indexedDefinitions;
        MicroSsaState        localSsa;
        const MicroSsaState* ssa = nullptr;
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            if (it->op == MicroInstrOpcode::LoadAddrAmcRegMem)
                indexedDefinitions.insert(it->ops(operands)[0].reg.packed);
            if (it->op != MicroInstrOpcode::LoadRegReg)
                continue;
            const auto* copy = it->ops(operands);
            if (copy[0].reg != conv.intReturn || !copy[1].reg.isVirtualInt() || copy[2].opBits != MicroOpBits::B64 ||
                !indexedDefinitions.contains(copy[1].reg.packed))
                continue;

            const MicroInstrRef next = storage.findNextInstructionRef(it.current);
            const MicroInstr*   tail = storage.ptr(next);
            if (tail && tail->op == MicroInstrOpcode::OpBinaryRegImm &&
                tail->ops(operands)[0].reg == conv.stackPointer &&
                tail->ops(operands)[2].microOp == MicroOp::Add)
                tail = storage.ptr(storage.findNextInstructionRef(next));
            if (!tail || tail->op != MicroInstrOpcode::Ret)
                continue;

            const auto& cfg   = context.builder->controlFlowGraph();
            const auto  entry = cfg.singleEntry();
            if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() ||
                !cfg.supportsDeadCodeLiveness() || entry == MicroControlFlowGraph::K_NO_INDEX)
                return false;
            if (!ssa)
                ssa = MicroSsaState::ensureFor(context, localSsa);
            if (!ssa || !ssa->isValid())
                return false;

            const auto address = ssa->reachingDef(copy[1].reg, it.current);
            if (!address.inst || address.inst->op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const auto* value = ssa->valueInfo(address.valueId);
            if (!value || ssa->transitiveInstructionUseCount(address.valueId, 2) != 1 ||
                !std::ranges::any_of(value->uses, [&](const MicroSsaState::UseSite& use) {
                    return !use.isPhi() && use.instRef == it.current;
                }))
                continue;
            const auto*    addressOps = address.inst->ops(operands);
            const MicroReg base       = addressOps[1].reg;
            if (!base.isVirtualInt() || !addressOps[2].reg.isVirtualInt() ||
                addressOps[3].opBits != MicroOpBits::B64 || addressOps[4].opBits != MicroOpBits::B64)
                continue;

            const auto index = ssa->reachingDef(addressOps[2].reg, address.instRef);
            if (!index.inst || index.inst->op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const auto*    indexOps = index.inst->ops(operands);
            const MicroReg source   = indexOps[1].reg;
            if (!source.isVirtualInt() || source != indexOps[2].reg ||
                indexOps[3].opBits != MicroOpBits::B64 || indexOps[4].opBits != MicroOpBits::B64 ||
                !ssa->sameValueAt(base, address.instRef, it.current) || !ssa->sameValueAt(source, index.instRef, it.current))
                continue;

            const auto addressIndex = cfg.indexOf(address.instRef);
            const auto copyIndex    = cfg.indexOf(it.current);
            if (addressIndex >= copyIndex || copyIndex - addressIndex > K_MAX_SINK_DISTANCE)
                continue;

            MicroPassHelpers::MicroDomTree dom;
            if (!ssa->copyInstructionDominators(dom, cfg))
                dom = MicroPassHelpers::computeInstructionDominators(cfg, entry);
            const auto loops            = MicroPassHelpers::findNaturalLoops(cfg, dom);
            bool       callInExitedLoop = false;
            for (const auto& loop : loops | std::views::values)
            {
                if (!loop.inBody[addressIndex] || loop.inBody[copyIndex])
                    continue;
                for (uint32_t j = addressIndex + 1; j < copyIndex; ++j)
                {
                    if (!loop.inBody[j])
                        continue;
                    const auto* inst = storage.ptr(cfg.instructionRefs()[j]);
                    if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                    {
                        callInExitedLoop = true;
                        break;
                    }
                }
                if (callInExitedLoop)
                    break;
            }
            if (!callInExitedLoop)
                continue;

            bool inputsAreLive = true;
            for (uint32_t j = addressIndex + 1; j < copyIndex && inputsAreLive; ++j)
            {
                const auto  ref  = cfg.instructionRefs()[j];
                const auto* inst = storage.ptr(ref);
                if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                    inputsAreLive = MicroPassHelpers::isRegisterLiveAfterInstruction(context, ref, base) &&
                                    MicroPassHelpers::isRegisterLiveAfterInstruction(context, ref, source);
            }
            if (!inputsAreLive)
                continue;

            if (std::ranges::any_of(context.builder->codeRelocations(), [&](const MicroRelocation& relocation) {
                    return relocation.instructionRef == address.instRef || relocation.instructionRef == index.instRef;
                }))
                continue;

            std::array<MicroInstrOperand, 8> scaled{};
            std::array<MicroInstrOperand, 8> formed{};
            std::ranges::copy(std::span(indexOps, index.inst->numOperands), scaled.begin());
            std::ranges::copy(std::span(addressOps, address.inst->numOperands), formed.begin());
            scaled[0].reg = conv.intReturn;
            formed[0].reg = conv.intReturn;
            formed[2].reg = conv.intReturn;
            storage.insertDerivedBefore(operands, it.current, MicroInstrOpcode::LoadAddrAmcRegMem, scaled);
            storage.insertDerivedBefore(operands, it.current, MicroInstrOpcode::LoadAddrAmcRegMem, formed);
            storage.erase(it.current);
            storage.erase(address.instRef);
            MicroPassHelpers::invalidateCfgAndSsa(context);
            return true;
        }
        return false;
    }

    bool sinkRound(MicroPassContext& context)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        auto& instructionRefs = sinkScratch.instructionRefs;
        instructionRefs.clear();
        instructionRefs.reserve(storage.count());
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
            instructionRefs.push_back(it.current);

        const uint32_t n = static_cast<uint32_t>(instructionRefs.size());
        if (!n)
            return false;

        auto& scratch = sinkScratch;

        // Block ids from the linear listing: a label opens a block, a
        // terminator closes one.
        scratch.blockIds.resize(n);
        // Sinking only needs instruction-local register effects. Building SSA
        // here would also compute dominators, phis and reaching values on each
        // round, none of which participates in the movement checks below.
        scratch.useDefs.resize(n);
        scratch.virtualRegs.clear();
        scratch.virtualRegs.reserve(n / 2);
        scratch.regCounts.clear();
        scratch.regCounts.reserve(n / 2);
        {
            uint32_t current   = 0;
            bool     openBlock = true;
            for (uint32_t i = 0; i < n; ++i)
            {
                const MicroInstr* inst = storage.ptr(instructionRefs[i]);
                if (!inst)
                    return false;
                // Release the old backing stores before filling this entry directly.
                scratch.useDefs[i] = {};
                inst->collectUseDef(scratch.useDefs[i], operands, context.encoder);
                const MicroInstrDef& info = MicroInstr::info(inst->op);
                if (inst->op == MicroInstrOpcode::Label || !openBlock)
                {
                    ++current;
                    openBlock = true;
                }
                scratch.blockIds[i] = current;
                if (info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    openBlock = false;

                // Counts span the whole function even though each move stays
                // inside one block. Preserve definition-before-use indexing.
                const MicroInstrUseDef& useDef = scratch.useDefs[i];
                for (const MicroReg def : useDef.defs)
                {
                    if (!def.isVirtual())
                        continue;

                    bool           inserted   = false;
                    const uint32_t denseIndex = scratch.virtualRegs.ensure(def, &inserted);
                    if (inserted)
                        scratch.regCounts.emplace_back();
                    ++scratch.regCounts[denseIndex].definitions;
                }
                for (const MicroReg used : useDef.uses)
                {
                    if (!used.isVirtual())
                        continue;

                    bool           inserted   = false;
                    const uint32_t denseIndex = scratch.virtualRegs.ensure(used, &inserted);
                    if (inserted)
                        scratch.regCounts.emplace_back();
                    ++scratch.regCounts[denseIndex].uses;
                    scratch.regCounts[denseIndex].onlyUseIndex = i;
                }
            }
        }

        scratch.relocationRefs.clear();
        scratch.moves.clear();
        scratch.foldedConsumers.clear();
        bool                       relocationsReady = false;
        thread_local MicroSsaState addressSsa;
        bool                       addressSsaReady = false;
        const MicroReg             stackPointer    = CallConv::get(context.callConvKind).stackPointer;
        MicroReg                   frameBase;
        bool                       frameBaseReady = false;

        // The instruction a chain of single-use, single-definition values ends in: the first one
        // that is not itself a definition this pass may move. Every operand chain feeding one
        // consumer shares its root, wherever its members sit in the listing.
        scratch.treeRoots.assign(n, UINT32_MAX);
        const auto treeRootOf = [&](const uint32_t start) {
            uint32_t index = start;
            for (uint32_t depth = 0; depth < K_MAX_TREE_DEPTH; ++depth)
            {
                if (scratch.treeRoots[index] != UINT32_MAX)
                {
                    index = scratch.treeRoots[index];
                    break;
                }
                const MicroInstr*       member    = storage.ptr(instructionRefs[index]);
                const MicroInstrUseDef& memberDef = scratch.useDefs[index];
                if (!member || !isSinkableDefinition(*member, memberDef, operands))
                    break;
                const uint32_t denseIndex = scratch.virtualRegs.find(memberDef.defs[0]);
                if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX)
                    break;
                const RegCounts& counts = scratch.regCounts[denseIndex];
                if (counts.definitions != 1 || counts.uses != 1 || counts.onlyUseIndex <= index || scratch.blockIds[counts.onlyUseIndex] != scratch.blockIds[index])
                    break;
                index = counts.onlyUseIndex;
            }
            scratch.treeRoots[start] = index;
            return index;
        };

        for (uint32_t i = 0; i < n; ++i)
        {
            const MicroInstr* inst = storage.ptr(instructionRefs[i]);
            if (!inst || scratch.foldedConsumers.contains(i))
                continue;

            const MicroInstrUseDef* useDef = &scratch.useDefs[i];
            if (!isSinkableDefinition(*inst, *useDef, operands))
                continue;

            const MicroReg value           = useDef->defs[0];
            const uint32_t valueDenseIndex = scratch.virtualRegs.find(value);
            if (valueDenseIndex == MicroDenseRegIndex::K_INVALID_INDEX)
                continue;
            const RegCounts& valueCounts = scratch.regCounts[valueDenseIndex];
            if (valueCounts.definitions != 1 || valueCounts.uses != 1)
                continue;

            const uint32_t useIdx = valueCounts.onlyUseIndex;
            if (useIdx <= i || useIdx - i > K_MAX_SINK_DISTANCE ||
                (useIdx == i + 1 && inst->op != MicroInstrOpcode::LoadAddrRegMem))
                continue;
            const MicroInstrOperand*    ops      = inst->ops(operands);
            const MicroInstr*           consumer = storage.ptr(instructionRefs[useIdx]);
            MicroPassHelpers::AmcLayout layout;
            bool                        foldAddress     = false;
            bool                        retargetAddress = false;
            uint64_t                    displacement    = 0;
            if (inst->op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64 &&
                consumer->op != MicroInstrOpcode::LoadAddrRegMem && consumer->op != MicroInstrOpcode::LoadAddrAmcRegMem)
            {
                const auto& info             = MicroInstr::info(consumer->op);
                bool        hasMemoryAddress = MicroPassHelpers::amcLayoutFor(layout, consumer->op);
                if (!hasMemoryAddress && info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands))
                {
                    hasMemoryAddress = true;
                    layout.baseIdx   = info.memBaseOperandIndex;
                    layout.addIdx    = info.memOffsetOperandIndex;
                }
                if (hasMemoryAddress)
                {
                    const auto* consumerOps = consumer->ops(operands);
                    displacement            = consumerOps[layout.addIdx].valueU64 + ops[3].valueU64;
                    foldAddress             = consumerOps[layout.baseIdx].reg == value && static_cast<int64_t>(displacement) == static_cast<int64_t>(static_cast<int32_t>(displacement));
                }
            }
            if (inst->op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64 &&
                consumer->op == MicroInstrOpcode::LoadRegReg)
            {
                const auto* copied = consumer->ops(operands);
                // This replaces the copy at its original point; it does not
                // coalesce its protected argument lane with an older source.
                retargetAddress = copied[0].reg.isAnyInt() && copied[1].reg == value && copied[2].opBits == MicroOpBits::B64;
                // A copy of `x + c` back into `x` becomes `x += c` in place, as
                // value numbering leaves `j -= 1` once `j - 1` has folded into its
                // addressing: the sum stops living beside `x`, which already
                // lives up to the copy, and one register carries `x` around a loop.
                const bool inPlace = retargetAddress && copied[0].reg == ops[1].reg;
                // Moving a frame address into a loop can reshuffle its carried
                // values into spills. Keep that extension for a loop cost model.
                if (retargetAddress && !inPlace && context.builder->controlFlowGraph().hasLoop())
                    retargetAddress = false;
                if (retargetAddress && !inPlace && ops[1].reg != stackPointer && ops[1].reg != context.debugStackBaseVirtualReg)
                {
                    // The frame base already lives wherever locals are addressed.
                    // Extending a heap base can instead displace another hot value.
                    if (!frameBaseReady)
                    {
                        MicroInstrRef frameDefinition;
                        uint64_t      frameOffset = 0;
                        frameBase                 = MicroPassHelpers::detectFrameBase(storage, operands, stackPointer, context.debugStackBaseVirtualReg, frameDefinition, frameOffset);
                        frameBaseReady            = true;
                    }
                    retargetAddress = ops[1].reg == frameBase;
                }
            }
            const bool crossesBlocks = scratch.blockIds[useIdx] != scratch.blockIds[i];
            if (crossesBlocks)
            {
                if (!foldAddress && !retargetAddress)
                    continue;
                // Address substitution can cross a branch without moving a load.
                // Only build SSA when such a candidate needs an all-path proof.
                if (!addressSsaReady)
                {
                    addressSsa.clear();
                    addressSsa.build(*context.builder, storage, operands, context.encoder);
                    if (context.optimizerStats && context.optimizerStats->activePass)
                        ++context.optimizerStats->activePass->ssaBuilds;
                    addressSsaReady = true;
                }
                if (!addressSsa.sameValueAt(ops[1].reg, instructionRefs[i], instructionRefs[useIdx]))
                    continue;
            }

            if (!relocationsReady)
            {
                for (const MicroRelocation& reloc : context.builder->codeRelocations())
                {
                    if (reloc.instructionRef.isValid())
                        scratch.relocationRefs.insert(reloc.instructionRef.get());
                }
                relocationsReady = true;
            }
            if (scratch.relocationRefs.contains(instructionRefs[i].get()))
                continue;

            // Nothing between the definition and its consumer may redefine
            // what the definition reads, and a memory read may not cross a
            // memory write or a call. The move must also cross something that
            // is not just another operand of the same consumer: the operand
            // cluster in front of a consumer must reach a stable order, or the
            // members endlessly rotate past one another and the optimization
            // loop never converges.
            const bool readsMemory   = MicroPassHelpers::instructionReadsMemory(*inst);
            bool       blocked       = false;
            bool       meaningfulGap = false;
            for (uint32_t k = i + 1; !crossesBlocks && k < useIdx && !blocked; ++k)
            {
                const MicroInstr*       between       = storage.ptr(instructionRefs[k]);
                const MicroInstrUseDef* betweenUseDef = &scratch.useDefs[k];
                if (!between)
                {
                    blocked = true;
                    break;
                }
                const MicroInstrDef& betweenInfo = MicroInstr::info(between->op);
                if (betweenInfo.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                    between->op == MicroInstrOpcode::Label)
                {
                    blocked = true;
                    break;
                }
                if (readsMemory &&
                    (betweenInfo.flags.has(MicroInstrFlagsE::WritesMemory) || betweenUseDef->isCall))
                {
                    blocked = true;
                    break;
                }
                for (const MicroReg def : betweenUseDef->defs)
                {
                    if (std::ranges::find(useDef->uses, def) != useDef->uses.end())
                    {
                        blocked = true;
                        break;
                    }
                }
                if (blocked)
                    break;

                // Crossing a member of the same operand tree reorders the cluster without
                // bringing the definition closer to anything the tree does not share.
                if (!meaningfulGap)
                    meaningfulGap = treeRootOf(k) != treeRootOf(i);
            }
            if (blocked)
                continue;

            // Promotion and vectorization have already consumed the original
            // frame-array shape. Only the address changes; the memory access
            // keeps its position, width, flags and volatile/atomic semantics.
            if (foldAddress)
            {
                const auto* consumerOps = consumer->ops(operands);
                Move        fold;
                fold.ref         = instructionRefs[i];
                fold.beforeRef   = instructionRefs[useIdx];
                fold.foldAddress = true;
                fold.ops.assign(consumerOps, consumerOps + consumer->numOperands);
                fold.ops[layout.baseIdx].reg     = ops[1].reg;
                fold.ops[layout.addIdx].valueU64 = displacement;
                scratch.moves.push_back(std::move(fold));
                // Do not later sink a snapshot of the consumer's old operands.
                scratch.foldedConsumers.insert(useIdx);
                continue;
            }
            if (!meaningfulGap && !retargetAddress)
                continue;

            Move move;
            move.ref       = instructionRefs[i];
            move.beforeRef = instructionRefs[useIdx];
            move.op        = inst->op;
            if (ops && inst->numOperands)
                move.ops.assign(ops, ops + inst->numOperands);
            if (retargetAddress)
            {
                // Form the address in its final argument/result register instead
                // of carrying a temporary across intervening calls and branches.
                move.ops[0].reg  = consumer->ops(operands)[0].reg;
                move.replaceCopy = true;
                scratch.foldedConsumers.insert(useIdx);
            }
            scratch.moves.push_back(std::move(move));
        }

        if (scratch.moves.empty())
            return false;

        // Moves follow the original instruction order, and every destination
        // lies after its producer. A destination therefore still exists when
        // its producer moves, even if the destination itself moves later.
        for (const Move& move : scratch.moves)
        {
            if (move.foldAddress)
                std::ranges::copy(move.ops, storage.ptr(move.beforeRef)->ops(operands));
            else
            {
                storage.insertDerivedBefore(operands, move.beforeRef, move.op, move.ops);
                if (move.replaceCopy)
                    storage.erase(move.beforeRef);
            }
            storage.erase(move.ref);
        }

        MicroPassHelpers::invalidateCfgAndSsa(context);
        return true;
    }
}

Result MicroSinkToUsePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    if (!context.builder)
        return Result::Continue;

    // Once, on the converged pre-RA IR. Reordering reduces nothing a fixed
    // point measures, so this pass must not participate in one: later sweeps
    // of the legalize/allocate loop see it as a no-op.
    if (!context.isFirstAllocationSweep)
        return Result::Continue;
    if (context.instructions->count() < 3)
        return Result::Continue;

    bool       changedAny   = false;
    const auto K_MAX_ROUNDS = MicroOptimizationLimits::configured(context.optimizer().iterations.sinkToUseRounds, MicroOptimizationLimits::SinkToUse::K_MAX_ROUNDS);
    uint32_t   rounds       = 0;
    bool       stopped      = false;
    for (uint32_t round = 0; round < K_MAX_ROUNDS; ++round)
    {
        ++rounds;
        stopped = sinkRound(context);
        if (!stopped)
            break;
        changedAny = true;
    }
    if (context.optimizerStats)
        context.optimizerStats->observeBudget("sink-to-use-rounds", rounds, K_MAX_ROUNDS, stopped, stopped && context.builder ? std::string_view{context.builder->printSymbolName()} : std::string_view{});

    changedAny |= sinkIndexedReturnAddress(context);
    changedAny |= sinkCopiesIntoColdTargets(context);
    changedAny |= hoistCopiesAcrossCalls(context);
    if (changedAny)
        context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();

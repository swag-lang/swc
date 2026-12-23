#include "pch.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOperands.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.Internal.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"

// Post-RA peephole optimization on physical registers.
//
// Architecture
// ------------
// Mirrors instruction-combine on purpose:
// - rules are small self-contained functions;
// - rules are registered by anchor opcode;
// - scans batch Actions and apply them after the walk finishes.
//
// This keeps the pass cheap today while making it easy to add more post-RA
// cleanup rules later without growing one large if/else cascade.

SWC_BEGIN_NAMESPACE();

namespace
{
    using namespace PostRaPeephole;

    // The opcodes one instruction stream holds. The graph rewrites below each open on a fixed
    // sequence of opcodes, and most functions lack at least one of them: a single walk answers
    // for all of them what would otherwise take each its own.
    class OpcodePresence
    {
    public:
        void collect(const MicroStorage& storage)
        {
            words_ = {};
            for (const MicroInstr& inst : storage.view())
                words_[wordOf(inst.op)] |= bitOf(inst.op);
        }

        bool hasAll(const std::initializer_list<MicroInstrOpcode> opcodes) const
        {
            return std::ranges::all_of(opcodes, [this](const MicroInstrOpcode op) { return (words_[wordOf(op)] & bitOf(op)) != 0; });
        }

    private:
        static constexpr size_t   wordOf(const MicroInstrOpcode op) { return static_cast<size_t>(op) / 64; }
        static constexpr uint64_t bitOf(const MicroInstrOpcode op) { return uint64_t{1} << (static_cast<size_t>(op) % 64); }

        std::array<uint64_t, (static_cast<size_t>(MicroInstrOpcode::Count) + 63) / 64> words_{};
    };

    // Select both an adjacent index and its already-read value. The bounds
    // edge still reads only the first element; the second element is read only
    // on the original fallthrough. ADC reuses the comparison's carry without
    // retaining a third value register or loading the selected address again.
    bool reuseGuardedAdjacentValue(MicroPassContext& context)
    {
        if (!context.builder || !context.encoder || !context.encoder->supportsCarryArithmetic())
            return false;
        auto&       storage  = *context.instructions;
        auto&       operands = *context.operands;
        const auto& cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow())
            return false;
        const auto refs = cfg.instructionRefs();
        for (uint32_t index = 0; index + 9 < refs.size(); ++index)
        {
            const auto at = [&](uint32_t offset) {
                return storage.ptr(refs[index + offset]);
            };
            if (at(0)->op != MicroInstrOpcode::LoadAddrRegMem || at(1)->op != MicroInstrOpcode::CmpRegReg ||
                at(2)->op != MicroInstrOpcode::JumpCond || at(3)->op != MicroInstrOpcode::LoadAmcRegMem ||
                at(4)->op != MicroInstrOpcode::CmpAmcReg || at(5)->op != MicroInstrOpcode::LoadCondRegReg ||
                at(6)->op != MicroInstrOpcode::Label || at(7)->op != MicroInstrOpcode::LoadAmcRegMem ||
                at(8)->op != MicroInstrOpcode::LoadAmcRegMem || at(9)->op != MicroInstrOpcode::CmpRegReg)
                continue;
            const auto*      adjacent    = at(0)->ops(operands);
            const auto*      bounds      = at(1)->ops(operands);
            const auto*      branch      = at(2)->ops(operands);
            const auto*      first       = at(3)->ops(operands);
            const auto*      compare     = at(4)->ops(operands);
            const auto*      choose      = at(5)->ops(operands);
            const auto*      selected    = at(7)->ops(operands);
            const auto*      next        = at(8)->ops(operands);
            const auto*      nextCompare = at(9)->ops(operands);
            const MicroReg   element     = adjacent[1].reg;
            const MicroReg   result      = adjacent[0].reg;
            const MicroReg   temporary   = first[0].reg;
            const MicroReg   base        = first[1].reg;
            const std::array regs{element, result, temporary, base};
            bool             distinct = true;
            for (size_t a = 0; a < regs.size(); ++a)
                for (size_t b = a + 1; b < regs.size(); ++b)
                    distinct &= regs[a] != regs[b];
            if (!distinct || std::ranges::any_of(regs, [](MicroReg reg) { return !reg.isInt() || reg.isVirtual(); }) ||
                adjacent[2].opBits != MicroOpBits::B64 || adjacent[3].valueU64 != 1 ||
                bounds[0].reg != result || bounds[2].opBits != MicroOpBits::B64 ||
                branch[0].cpuCond == MicroCond::Unconditional ||
                cfg.indexOfLabel(branch[2].valueU64) != index + 6 ||
                first[2].reg != element || first[3].opBits != MicroOpBits::B64 || first[4].opBits != MicroOpBits::B64 ||
                !isAmcScale(first[5].valueU64) ||
                compare[0].reg != base || compare[1].reg != element || compare[2].reg != temporary ||
                compare[3].opBits != MicroOpBits::B64 || compare[4].opBits != MicroOpBits::B64 ||
                compare[5].valueU64 != first[5].valueU64 || compare[6].valueU64 != first[6].valueU64 + first[5].valueU64 ||
                choose[0].reg != element || choose[1].reg != result || choose[2].cpuCond != MicroCond::Below || choose[3].opBits != MicroOpBits::B64 ||
                selected[0].reg != result || selected[1].reg != base || selected[2].reg != element ||
                selected[3].opBits != MicroOpBits::B64 || selected[4].opBits != MicroOpBits::B64 ||
                selected[5].valueU64 != first[5].valueU64 || selected[6].valueU64 != first[6].valueU64 ||
                next[0].reg != temporary || next[1].reg == temporary || next[2].reg == temporary ||
                next[3].opBits != MicroOpBits::B64 || next[4].opBits != MicroOpBits::B64 ||
                nextCompare[2].opBits != MicroOpBits::B64)
                continue;
            const auto& predecessors = cfg.predecessors(index + 6);
            if (predecessors.size() != 2 || predecessors[0] != index + 2 || predecessors[1] != index + 5 ||
                std::ranges::find(cfg.addressTakenLabelIndices(), index + 6) != cfg.addressTakenLabelIndices().end())
                continue;

            std::array<MicroInstrOperand, 8> rightLoad{};
            std::copy_n(first, 8, rightLoad.begin());
            rightLoad[6].valueU64                         = compare[6].valueU64;
            const auto                       valueCompare = MicroOperands::regReg(temporary, result, MicroOpBits::B64);
            std::array<MicroInstrOperand, 3> carry{};
            carry[0].reg    = element;
            carry[1].opBits = MicroOpBits::B64;
            storage.insertDerivedBefore(operands, refs[index + 4], MicroInstrOpcode::LoadAmcRegMem, rightLoad);
            storage.insertDerivedBefore(operands, refs[index + 5], MicroInstrOpcode::CmpRegReg, valueCompare);
            storage.insertDerivedBefore(operands, refs[index + 6], MicroInstrOpcode::AddCarryRegImm, carry);
            auto* moved  = storage.ptr(refs[index + 3])->ops(operands);
            moved[0].reg = result;
            storage.moveBefore(refs[index + 3], refs[index + 2]);
            auto* selection  = storage.ptr(refs[index + 5])->ops(operands);
            selection[0].reg = result;
            selection[1].reg = temporary;
            storage.erase(refs[index + 4]);
            storage.erase(refs[index + 7]);
            return true;
        }
        return false;
    }

    // A unary step of one (ADD/SUB [amc], 1) or NEG already describes the
    // stored value in SF and ZF. A compare with zero only clears OF/CF. Signed positive/nonpositive branches can
    // consume SF/ZF separately, avoiding a store-dependent memory reload even
    // when the arithmetic overflowed. No successor may observe the old flags.
    bool reuseIndexedResultFlags(MicroPassContext& context)
    {
        if (!context.builder)
            return false;
        auto&       storage  = *context.instructions;
        auto&       operands = *context.operands;
        const auto& cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow())
            return false;
        const auto refs = cfg.instructionRefs();
        for (uint32_t index = 0; index + 3 < refs.size(); ++index)
        {
            const auto* producer = storage.ptr(refs[index]);
            const auto* compare  = storage.ptr(refs[index + 1]);
            const auto* branch   = storage.ptr(refs[index + 2]);
            if (producer->op != MicroInstrOpcode::OpUnaryAmcMem || compare->op != MicroInstrOpcode::CmpAmcImm || branch->op != MicroInstrOpcode::JumpCond)
                continue;
            const auto* produced = producer->ops(operands);
            const auto* compared = compare->ops(operands);
            const auto* branched = branch->ops(operands);
            if ((produced[7].microOp != MicroOp::Add && produced[7].microOp != MicroOp::Subtract && produced[7].microOp != MicroOp::Negate) ||
                produced[0].reg != compared[0].reg || produced[1].reg != compared[1].reg ||
                produced[3].opBits != MicroOpBits::B64 || compared[3].opBits != MicroOpBits::B64 ||
                produced[4].opBits != compared[2].opBits || produced[5].valueU64 != compared[4].valueU64 ||
                produced[6].valueU64 != compared[5].valueU64 || compared[6].hasWideImmediateValue() || compared[6].valueU64 != 0)
                continue;
            MicroCond condition = branched[0].cpuCond;
            bool      split     = false;
            switch (condition)
            {
                case MicroCond::Equal:
                case MicroCond::NotEqual:
                case MicroCond::Sign:
                case MicroCond::NotSign:
                    break;
                case MicroCond::GreaterOrEqual:
                    condition = MicroCond::NotSign;
                    break;
                case MicroCond::Less:
                    condition = MicroCond::Sign;
                    break;
                case MicroCond::Above:
                    condition = MicroCond::NotEqual;
                    break;
                case MicroCond::BelowOrEqual:
                    condition = MicroCond::Equal;
                    break;
                case MicroCond::Greater:
                case MicroCond::LessOrEqual:
                    split = true;
                    break;
                default:
                    continue;
            }
            if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(cfg, storage, operands, index + 2))
                continue;
            std::array<MicroInstrOperand, 3> zeroBranch{};
            std::copy_n(branched, 3, zeroBranch.begin());
            if (split)
            {
                zeroBranch[0].cpuCond = MicroCond::Equal;
                if (condition == MicroCond::Greater)
                {
                    const MicroLabelRef skip = context.builder->createLabel();
                    context.builder->placeLabel(skip);
                    storage.moveBefore(storage.lastInstructionRef(), refs[index + 3]);
                    zeroBranch[2].valueU64 = skip.get();
                    condition              = MicroCond::NotSign;
                }
                else
                    condition = MicroCond::Sign;
                storage.insertDerivedBefore(operands, refs[index + 2], MicroInstrOpcode::JumpCond, zeroBranch);
            }
            storage.ptr(refs[index + 2])->ops(operands)[0].cpuCond = condition;
            storage.erase(refs[index + 1]);
            return true;
        }
        return false;
    }

    // The last store on a guarded edge supplies an exact reload at its join.
    // The other edge still has the value loaded before the guard. Updating its
    // carrier after the store therefore removes the reload on both paths.
    bool forwardGuardedStore(MicroPassContext& context)
    {
        if (!context.builder)
            return false;
        auto&       storage  = *context.instructions;
        auto&       operands = *context.operands;
        const auto& cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow())
            return false;
        const auto refs = cfg.instructionRefs();
        for (uint32_t index = 0; index + 5 < refs.size(); ++index)
        {
            const auto* load    = storage.ptr(refs[index]);
            const auto* compare = storage.ptr(refs[index + 1]);
            const auto* branch  = storage.ptr(refs[index + 2]);
            if (load->op != MicroInstrOpcode::LoadAmcRegMem || compare->op != MicroInstrOpcode::CmpRegReg || branch->op != MicroInstrOpcode::JumpCond)
                continue;
            const auto*    loaded   = load->ops(operands);
            const auto*    branched = branch->ops(operands);
            const MicroReg carrier  = loaded[0].reg;
            if (!carrier.isInt() || loaded[3].opBits != MicroOpBits::B64 || loaded[4].opBits != MicroOpBits::B64 ||
                loaded[1].reg == carrier || loaded[2].reg == carrier || branched[0].cpuCond == MicroCond::Unconditional)
                continue;
            uint32_t join = index + 3;
            while (join < refs.size() && storage.ptr(refs[join])->op == MicroInstrOpcode::LoadAmcMemReg)
                ++join;
            if (join == index + 3 || join + 1 >= refs.size() || storage.ptr(refs[join])->op != MicroInstrOpcode::Label ||
                cfg.indexOfLabel(branched[2].valueU64) != join)
                continue;
            const auto* store = storage.ptr(refs[join - 1])->ops(operands);
            if (store[0].reg != loaded[1].reg || store[1].reg != loaded[2].reg || !store[2].reg.isInt() ||
                store[3].opBits != MicroOpBits::B64 || store[4].opBits != MicroOpBits::B64 ||
                store[5].valueU64 != loaded[5].valueU64 || store[6].valueU64 != loaded[6].valueU64)
                continue;
            const auto& predecessors = cfg.predecessors(join);
            if (predecessors.size() != 2 || predecessors[0] != index + 2 || predecessors[1] != join - 1 ||
                std::ranges::find(cfg.addressTakenLabelIndices(), join) != cfg.addressTakenLabelIndices().end())
                continue;
            const auto* reload = storage.ptr(refs[join + 1]);
            if (reload->op != MicroInstrOpcode::LoadAmcRegMem)
                continue;
            const auto* reloaded = reload->ops(operands);
            bool        same     = true;
            for (uint32_t operand = 0; operand < 7; ++operand)
            {
                if (operand < 3)
                    same &= loaded[operand].reg == reloaded[operand].reg;
                else if (operand < 5)
                    same &= loaded[operand].opBits == reloaded[operand].opBits;
                else
                    same &= loaded[operand].valueU64 == reloaded[operand].valueU64;
            }
            if (!same)
                continue;
            const auto copy = MicroOperands::regReg(carrier, store[2].reg, MicroOpBits::B64);
            storage.insertDerivedBefore(operands, refs[join], MicroInstrOpcode::LoadRegReg, copy);
            storage.erase(refs[join + 1]);
            return true;
        }
        return false;
    }

    // A strict comparison guards a swap of two equally sized indexed lanes.
    // On the swapping edge the lanes cannot alias: equal addresses would have
    // produced equal values. Keep the reloaded lane in its original carrier on
    // that edge, so the closed join no longer needs to read it from memory.
    bool forwardConditionalSwap(MicroPassContext& context)
    {
        if (!context.builder)
            return false;
        auto&       storage  = *context.instructions;
        auto&       operands = *context.operands;
        const auto& cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow())
            return false;
        const auto refs = cfg.instructionRefs();
        for (uint32_t index = 0; index + 7 < refs.size(); ++index)
        {
            const auto at = [&](uint32_t offset) {
                return storage.ptr(refs[index + offset]);
            };
            if (at(0)->op != MicroInstrOpcode::LoadAmcRegMem || at(1)->op != MicroInstrOpcode::LoadAmcRegMem ||
                at(2)->op != MicroInstrOpcode::CmpRegReg || at(3)->op != MicroInstrOpcode::JumpCond ||
                at(4)->op != MicroInstrOpcode::LoadAmcMemReg || at(5)->op != MicroInstrOpcode::LoadAmcMemReg ||
                at(6)->op != MicroInstrOpcode::Label)
                continue;
            const auto*     a           = at(0)->ops(operands);
            const auto*     b           = at(1)->ops(operands);
            const auto*     compare     = at(2)->ops(operands);
            const auto*     branch      = at(3)->ops(operands);
            const auto*     firstStore  = at(4)->ops(operands);
            const auto*     secondStore = at(5)->ops(operands);
            const MicroCond condition   = branch[0].cpuCond;
            if (condition != MicroCond::Equal && condition != MicroCond::AboveOrEqual && condition != MicroCond::BelowOrEqual &&
                condition != MicroCond::GreaterOrEqual && condition != MicroCond::LessOrEqual)
                continue;
            if (!a[0].reg.isInt() || !b[0].reg.isInt() || a[0].reg == b[0].reg ||
                a[3].opBits != MicroOpBits::B64 || a[4].opBits != MicroOpBits::B64 ||
                b[3].opBits != MicroOpBits::B64 || b[4].opBits != MicroOpBits::B64 ||
                a[1].reg != b[1].reg || a[5].valueU64 != 8 || b[5].valueU64 != 8 || a[6].valueU64 != b[6].valueU64 ||
                compare[0].reg != a[0].reg || compare[1].reg != b[0].reg || compare[2].opBits != MicroOpBits::B64 ||
                cfg.indexOfLabel(branch[2].valueU64) != index + 6)
                continue;
            const auto stableAddress = [&](const MicroInstrOperand* load) {
                return load[1].reg != a[0].reg && load[1].reg != b[0].reg &&
                       load[2].reg != a[0].reg && load[2].reg != b[0].reg;
            };
            const auto matchesStore = [&](const MicroInstrOperand* store, const MicroInstrOperand* load, MicroReg value) {
                return store[0].reg == load[1].reg && store[1].reg == load[2].reg && store[2].reg == value &&
                       store[3].opBits == MicroOpBits::B64 && store[4].opBits == MicroOpBits::B64 &&
                       store[5].valueU64 == load[5].valueU64 && store[6].valueU64 == load[6].valueU64;
            };
            if (!stableAddress(a) || !stableAddress(b) ||
                !matchesStore(firstStore, b, a[0].reg) || !matchesStore(secondStore, a, b[0].reg))
                continue;
            const auto& predecessors = cfg.predecessors(index + 6);
            if (predecessors.size() != 2 || predecessors[0] != index + 3 || predecessors[1] != index + 5 ||
                std::ranges::find(cfg.addressTakenLabelIndices(), index + 6) != cfg.addressTakenLabelIndices().end())
                continue;
            for (uint32_t gap = 0; gap < 2 && index + 7 + gap < refs.size(); ++gap)
            {
                const auto* reload = at(7 + gap);
                if (reload->op != MicroInstrOpcode::LoadAmcRegMem)
                    break;
                const auto* loaded      = reload->ops(operands);
                const auto  matchesLoad = [&](const MicroInstrOperand* old) {
                    return loaded[0].reg == old[0].reg && loaded[1].reg == old[1].reg && loaded[2].reg == old[2].reg &&
                           loaded[3].opBits == old[3].opBits && loaded[4].opBits == old[4].opBits &&
                           loaded[5].valueU64 == old[5].valueU64 && loaded[6].valueU64 == old[6].valueU64;
                };
                const bool retainsA = matchesLoad(a);
                const bool retainsB = matchesLoad(b);
                if (!retainsA && !retainsB)
                    continue;
                const MicroReg carrier = retainsA ? a[0].reg : b[0].reg;
                const MicroReg value   = retainsA ? b[0].reg : a[0].reg;
                if (gap)
                {
                    const auto* crossed = at(7)->ops(operands);
                    if (crossed[0].reg == carrier || crossed[0].reg == loaded[1].reg || crossed[0].reg == loaded[2].reg ||
                        crossed[1].reg == carrier || crossed[2].reg == carrier)
                        continue;
                }
                const auto copy = MicroOperands::regReg(carrier, value, MicroOpBits::B64);
                storage.insertDerivedBefore(operands, refs[index + 6], MicroInstrOpcode::LoadRegReg, copy);
                storage.erase(refs[index + 7 + gap]);
                return true;
            }
        }
        return false;
    }

    // A register comparison and its branch preserve the loaded value. Either
    // outgoing edge may reuse it, provided no other edge enters the reload.
    // Every such reload goes in one run: each proof reads the instructions as they are now, and
    // a reload that repeats a register it already holds changes nothing a later proof relies on,
    // a chain of guarded reloads included. Erasing one per run made a function with many of them
    // settle one per sweep. The erasures wait until every proof is done, since the graph names them.
    bool eraseGuardedReload(MicroPassContext& context)
    {
        if (!context.builder || !context.builder->hasLabelReferences() || context.instructions->count() < 3)
            return false;
        auto&       storage  = *context.instructions;
        auto&       operands = *context.operands;
        const auto& cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow() || !cfg.hasLabels())
            return false;
        const auto                 refs = cfg.instructionRefs();
        SmallVector<MicroInstrRef> erasures;
        for (uint32_t index = 0; index + 2 < refs.size(); ++index)
        {
            const auto* inst = storage.ptr(refs[index]);
            if (inst->op != MicroInstrOpcode::LoadRegMem)
                continue;
            const auto* load = inst->ops(operands);
            if (!load[0].reg.isInt() || !load[1].reg.isInt() || load[0].reg == load[1].reg ||
                (load[2].opBits != MicroOpBits::B64 && load[2].opBits != MicroOpBits::B32))
                continue;
            const auto* compare = storage.ptr(refs[index + 1]);
            if (compare->op != MicroInstrOpcode::CmpRegImm && compare->op != MicroInstrOpcode::CmpRegReg &&
                compare->op != MicroInstrOpcode::TestRegImm && compare->op != MicroInstrOpcode::TestRegReg)
                continue;
            if (compare->ops(operands)[0].reg != load[0].reg)
                continue;
            const auto* branch = storage.ptr(refs[index + 2]);
            if (branch->op != MicroInstrOpcode::JumpCond || branch->ops(operands)[0].cpuCond == MicroCond::Unconditional)
                continue;

            for (const uint32_t successor : cfg.successors(index + 2))
            {
                uint32_t at       = successor;
                uint32_t previous = index + 2;
                while (at != 0 && at < refs.size())
                {
                    const auto& predecessors = cfg.predecessors(at);
                    if (predecessors.size() != 1 || predecessors[0] != previous ||
                        std::ranges::find(cfg.addressTakenLabelIndices(), at) != cfg.addressTakenLabelIndices().end())
                        break;
                    const auto* target = storage.ptr(refs[at]);
                    if (target->op == MicroInstrOpcode::Label)
                    {
                        previous = at++;
                        continue;
                    }
                    if (at == index || target->op != MicroInstrOpcode::LoadRegMem)
                        break;
                    const auto* reload = target->ops(operands);
                    if (reload[0].reg == load[0].reg && reload[1].reg == load[1].reg &&
                        reload[2].opBits == load[2].opBits && reload[3].valueU64 == load[3].valueU64)
                    {
                        if (std::ranges::find(erasures, refs[at]) == erasures.end())
                            erasures.push_back(refs[at]);
                    }
                    break;
                }
            }
        }

        for (const MicroInstrRef ref : erasures)
            storage.erase(ref);
        return !erasures.empty();
    }

    // Put a frame reload only on incoming edges that need it. Proven jumps
    // retain the stored value; other edges enter a shared restore block.
    // A loop's common branch can then skip a reload needed only after its
    // uncommon branch has reused the register. The reload may sit behind a
    // comparison of other registers, which only writes the flags the reload
    // leaves alone: a branch on the joined value typically comes first.
    bool sinkFrameReloadToNeededEdges(MicroPassContext& context)
    {
        if (!context.builder || !context.builder->hasLabelReferences() || context.instructions->count() < 3)
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        const auto&          cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow() || !cfg.hasLabels())
            return false;

        const auto      refs = cfg.instructionRefs();
        const CallConv& conv = CallConv::get(context.callConvKind);
        using MicroOptimizationLimits::PostRAPeephole::K_MAX_BACKTRACK;
        std::vector<std::pair<uint32_t, int64_t>> delayedPending;
        FlatKeyMap<int64_t>                       delayedSeen;
        std::vector<uint32_t>                     backtrackPending;
        FlatKeySet                                backtrackVisited;
        // The walkers clear or reset these for each label edge, so retain
        // their allocations across candidates in this pass.
        for (uint32_t labelIndex = 1; labelIndex + 1 < refs.size(); ++labelIndex)
        {
            const MicroInstr* label   = storage.ptr(refs[labelIndex]);
            const MicroInstr* middle  = storage.ptr(refs[labelIndex + 1]);
            const bool        delayed = middle && middle->op == MicroInstrOpcode::OpUnaryReg && labelIndex + 2 < refs.size();

            const bool compared = middle && labelIndex + 2 < refs.size() &&
                                  (middle->op == MicroInstrOpcode::CmpRegImm || middle->op == MicroInstrOpcode::CmpRegReg ||
                                   middle->op == MicroInstrOpcode::TestRegImm || middle->op == MicroInstrOpcode::TestRegReg);

            const uint32_t    loadIndex = labelIndex + (delayed || compared ? 2 : 1);
            const MicroInstr* load      = storage.ptr(refs[loadIndex]);
            const auto*       at        = load && load->op == MicroInstrOpcode::LoadRegMem ? load->ops(operands) : nullptr;
            if (!label || label->op != MicroInstrOpcode::Label || !at ||
                !at[0].reg.isInt() || at[1].reg != conv.stackPointer || at[0].reg == at[1].reg ||
                at[2].opBits != MicroOpBits::B64 ||
                std::ranges::find(cfg.addressTakenLabelIndices(), labelIndex) != cfg.addressTakenLabelIndices().end())
                continue;

            // CFG construction adds predecessors while scanning source instructions in order.
            const auto& incoming = cfg.predecessors(labelIndex);
            if (incoming.size() < 2 || !std::ranges::binary_search(incoming, labelIndex - 1))
                continue;
            const MicroInstr* fallthrough            = storage.ptr(refs[labelIndex - 1]);
            const bool        conditionalFallthrough = delayed && fallthrough && fallthrough->op == MicroInstrOpcode::JumpCond &&
                                                fallthrough->ops(operands)[0].cpuCond != MicroCond::Unconditional;
            if (!fallthrough || (MicroInstr::info(fallthrough->op).flags.has(MicroInstrFlagsE::TerminatorInstruction) && !conditionalFallthrough))
                continue;
            if (delayed)
            {
                if (context.spillAreaHi < context.spillAreaLo ||
                    context.spillAreaHi - context.spillAreaLo < sizeof(uint64_t) ||
                    at[3].valueU64 < context.spillAreaLo ||
                    at[3].valueU64 > context.spillAreaHi - sizeof(uint64_t))
                    continue;
                const MicroInstrUseDef useDef = middle->collectUseDef(operands, context.encoder);
                if (std::ranges::find(useDef.uses, at[0].reg) != useDef.uses.end() ||
                    std::ranges::find(useDef.defs, at[0].reg) != useDef.defs.end() ||
                    std::ranges::find(useDef.defs, at[1].reg) != useDef.defs.end())
                    continue;
            }
            if (compared)
            {
                const MicroInstrUseDef useDef = middle->collectUseDef(operands, context.encoder);
                if (std::ranges::find(useDef.uses, at[0].reg) != useDef.uses.end() ||
                    std::ranges::find(useDef.defs, at[0].reg) != useDef.defs.end() ||
                    std::ranges::find(useDef.defs, at[1].reg) != useDef.defs.end())
                    continue;
            }

            const bool               partitionEdges = delayed && fallthrough->op != MicroInstrOpcode::Label;
            SmallVector<uint32_t, 4> restoreEdges;
            uint32_t                 knownEdges = 0;

            // The adjacent label is the new cold-edge reload. Walk each hot
            // incoming edge back to a register/frame equivalence source. A
            // balanced stack adjustment changes the meaning of an offset only
            // temporarily; track it rather than rejecting every call frame.
            const auto proveDelayedJump = [&](uint32_t jumpIndex) {
                delayedPending.assign(1, {jumpIndex, 0});
                delayedSeen.clear();
                while (!delayedPending.empty())
                {
                    const auto [index, delta] = delayedPending.back();
                    delayedPending.pop_back();
                    // The transformed join establishes register/home equality:
                    // proven edges retain it, all other edges execute the reload.
                    // This is an induction hypothesis for a preceding loop trip.
                    if (partitionEdges && index == loadIndex)
                    {
                        if (delta != 0)
                            return false;
                        continue;
                    }
                    if (!partitionEdges && index == labelIndex - 1)
                    {
                        if (delta != 0)
                            return false;
                        continue;
                    }
                    if (const int64_t* seenDelta = delayedSeen.find(index))
                    {
                        if (*seenDelta != delta)
                            return false;
                        continue;
                    }
                    delayedSeen.emplace(index, delta);
                    if (delayedSeen.size() > K_MAX_BACKTRACK)
                        return false;
                    const MicroInstr* inst = storage.ptr(refs[index]);
                    if (!inst || (partitionEdges && std::ranges::find(cfg.addressTakenLabelIndices(), index) != cfg.addressTakenLabelIndices().end()))
                        return false;
                    const auto* ops = inst->ops(operands);
                    if (index != loadIndex && ops && inst->op == MicroInstrOpcode::LoadMemReg &&
                        ops[0].reg == at[1].reg && ops[1].reg == at[0].reg &&
                        ops[2].opBits == at[2].opBits && ops[3].valueU64 == at[3].valueU64)
                    {
                        if (delta != 0)
                            return false;
                        continue;
                    }
                    if (index != loadIndex && ops && inst->op == MicroInstrOpcode::LoadRegMem &&
                        ops[0].reg == at[0].reg && ops[1].reg == at[1].reg &&
                        ops[2].opBits == at[2].opBits && ops[3].valueU64 == at[3].valueU64)
                    {
                        if (delta != 0)
                            return false;
                        continue;
                    }

                    int64_t previousDelta = delta;
                    if (index != loadIndex)
                    {
                        const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
                        if (std::ranges::find(useDef.defs, at[0].reg) != useDef.defs.end())
                            return false;
                        if (std::ranges::find(useDef.defs, at[1].reg) != useDef.defs.end())
                        {
                            if (inst->op != MicroInstrOpcode::OpBinaryRegImm || !ops ||
                                ops[0].reg != at[1].reg || ops[1].opBits != MicroOpBits::B64 ||
                                ops[3].valueU64 > 0x100000 ||
                                (ops[2].microOp != MicroOp::Add && ops[2].microOp != MicroOp::Subtract))
                                return false;
                            previousDelta += ops[2].microOp == MicroOp::Subtract ? static_cast<int64_t>(ops[3].valueU64) : -static_cast<int64_t>(ops[3].valueU64);
                            if (previousDelta < -0x100000 || previousDelta > 0)
                                return false;
                        }
                        const auto& info = MicroInstr::info(inst->op);
                        if (info.flags.has(MicroInstrFlagsE::WritesMemory))
                        {
                            if (info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && ops &&
                                ops[info.memBaseOperandIndex].reg == at[1].reg)
                            {
                                const uint64_t accessOffset = ops[info.memOffsetOperandIndex].valueU64;
                                if (accessOffset > 0x100000)
                                    return false;
                                uint64_t accessSize = 64;
                                if (inst->op == MicroInstrOpcode::LoadMemReg)
                                    accessSize = getNumBytes(ops[2].opBits);
                                else if (inst->op == MicroInstrOpcode::LoadMemImm)
                                    accessSize = getNumBytes(ops[1].opBits);
                                const int64_t first = previousDelta + static_cast<int64_t>(accessOffset);
                                if (first <= static_cast<int64_t>(at[3].valueU64 + 7) &&
                                    first + static_cast<int64_t>(accessSize) > static_cast<int64_t>(at[3].valueU64))
                                    return false;
                            }
                            else
                                return false; // Another base may alias this frame slot.
                        }
                    }
                    // The first instruction remains a function entry even
                    // when a loop back edge gives it CFG predecessors.
                    if (index == 0 || cfg.predecessors(index).empty())
                        return false;
                    for (const uint32_t predecessor : cfg.predecessors(index))
                        delayedPending.emplace_back(predecessor, previousDelta);
                }
                return true;
            };

            bool valid = true;
            for (const uint32_t jumpIndex : incoming)
            {
                if (jumpIndex == labelIndex - 1)
                    continue;
                const MicroInstr* jump    = storage.ptr(refs[jumpIndex]);
                const auto*       jumpOps = jump && jump->op == MicroInstrOpcode::JumpCond ? jump->ops(operands) : nullptr;
                if (!jumpOps ||
                    std::ranges::find(cfg.successors(jumpIndex), labelIndex) == cfg.successors(jumpIndex).end() ||
                    jumpIndex >= labelIndex)
                {
                    valid = false;
                    break;
                }
                if (delayed)
                {
                    const bool known = proveDelayedJump(jumpIndex);
                    if (partitionEdges)
                    {
                        if (jumpOps[2].valueU64 != label->ops(operands)[0].valueU64)
                        {
                            valid = false;
                            break;
                        }
                        if (known)
                            ++knownEdges;
                        else
                            restoreEdges.push_back(jumpIndex);
                    }
                    else if (!known)
                    {
                        valid = false;
                        break;
                    }
                    continue;
                }

                // Every backward path must reach a matching frame store (or
                // reload) before a register change or a memory write. The
                // bounded walk deliberately rejects complicated joins.
                backtrackPending.assign(1, jumpIndex);
                backtrackVisited.clear();
                while (!backtrackPending.empty() && valid)
                {
                    const uint32_t index = backtrackPending.back();
                    backtrackPending.pop_back();
                    if (!backtrackVisited.insert(index))
                    {
                        valid = false;
                        break;
                    }
                    // A back edge may reach a store at the preceding loop
                    // latch. Never use the reload being moved as its own
                    // proof of register/frame equivalence.
                    if (backtrackVisited.size() > K_MAX_BACKTRACK || index == loadIndex)
                    {
                        valid = false;
                        break;
                    }
                    const MicroInstr* inst = storage.ptr(refs[index]);
                    if (!inst)
                    {
                        valid = false;
                        break;
                    }
                    const auto* ops = inst->ops(operands);
                    if (ops && inst->op == MicroInstrOpcode::LoadMemReg &&
                        ops[0].reg == at[1].reg && ops[1].reg == at[0].reg &&
                        ops[2].opBits == at[2].opBits && ops[3].valueU64 == at[3].valueU64)
                        continue;
                    if (ops && inst->op == MicroInstrOpcode::LoadRegMem &&
                        ops[0].reg == at[0].reg && ops[1].reg == at[1].reg &&
                        ops[2].opBits == at[2].opBits && ops[3].valueU64 == at[3].valueU64)
                        continue;
                    if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::WritesMemory) ||
                        MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                    {
                        valid = false;
                        break;
                    }
                    const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
                    if (std::ranges::find(useDef.defs, at[0].reg) != useDef.defs.end() ||
                        std::ranges::find(useDef.defs, at[1].reg) != useDef.defs.end() ||
                        cfg.predecessors(index).empty())
                    {
                        valid = false;
                        break;
                    }
                    for (const uint32_t predecessor : cfg.predecessors(index))
                        backtrackPending.push_back(predecessor);
                }
                if (!valid)
                    break;
            }
            if (!valid || (partitionEdges && !knownEdges))
                continue;

            MicroInstrOperand movedOps[4];
            std::copy_n(at, 4, movedOps);
            if (!restoreEdges.empty())
            {
                const MicroLabelRef restore = context.builder->createLabel();
                MicroInstrOperand   restoreLabel{};
                restoreLabel.valueU64 = restore.get();
                storage.insertDerivedBefore(operands, refs[labelIndex], MicroInstrOpcode::Label, std::span(&restoreLabel, 1));
                for (const uint32_t edge : restoreEdges)
                    storage.ptr(refs[edge])->ops(operands)[2].valueU64 = restore.get();
            }
            storage.insertDerivedBefore(operands, refs[labelIndex], MicroInstrOpcode::LoadRegMem, movedOps);
            storage.erase(refs[loadIndex]);
            return true;
        }
        return false;
    }

    // A spill store may be delayed until the sole branch that reads its home.
    // Restrict this to allocator-owned slots: program pointers cannot reach
    // them, and every explicit frame access can be checked at its stack depth.
    bool sinkFrameStoreIntoBranchTarget(MicroPassContext& context)
    {
        if (!context.builder || !context.builder->hasLabelReferences() || context.instructions->count() < 3 || context.spillAreaLo >= context.spillAreaHi ||
            context.spillAreaHi - context.spillAreaLo < sizeof(uint64_t))
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        const auto&          cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow() || !cfg.hasLabels())
            return false;

        const auto     refs  = cfg.instructionRefs();
        const MicroReg stack = CallConv::get(context.callConvKind).stackPointer;

        // What a candidate store has to be judged against is the same for every candidate: the
        // instructions that address the frame through the stack pointer, and whether any
        // instruction makes every slot opaque. Both are read off the function once, on the first
        // candidate, instead of walking the whole function again for each spill store.
        bool                                          frameAccessesCollected = false;
        bool                                          anySlotOpaque          = false;
        std::vector<uint32_t>                         frameAccesses;
        std::vector<uint32_t>                         sameStores;
        std::vector<MicroInstrRef>                    deadStores;
        std::vector<int64_t>                          frameDepth;
        std::vector<uint8_t>                          reachesRead;
        std::vector<uint8_t>                          seen;
        std::vector<uint32_t>                         pending;
        std::optional<MicroPassHelpers::MicroDomTree> dominators;
        uint8_t                                       seenStamp     = 0;
        const auto                                    nextSeenStamp = [&] {
            seenStamp = static_cast<uint8_t>(seenStamp + 1);
            if (!seenStamp)
            {
                std::ranges::fill(seen, uint8_t{0});
                seenStamp = 1;
            }
            return seenStamp;
        };
        const auto collectFrameAccesses = [&] {
            frameAccessesCollected = true;
            // Outgoing-call adjustments change the meaning of a displacement.
            // Give every access an address relative to the entry stack pointer
            // before deciding which stores and readers share a spill slot.
            // An address-taken label makes every candidate opaque below.
            if (refs.empty() || !cfg.addressTakenLabelIndices().empty())
            {
                anySlotOpaque = true;
                return;
            }
            pending.assign(1, 0);
            frameDepth.assign(refs.size(), INT64_MIN);
            frameDepth[0] = 0;
            while (!pending.empty())
            {
                const uint32_t index = pending.back();
                pending.pop_back();
                const MicroInstr* inst = storage.ptr(refs[index]);
                if (!inst)
                {
                    anySlotOpaque = true;
                    return;
                }
                const auto*            ops       = inst->ops(operands);
                const MicroInstrUseDef useDef    = inst->collectUseDef(operands, context.encoder);
                int64_t                nextDepth = frameDepth[index];
                if (std::ranges::find(useDef.defs, stack) != useDef.defs.end())
                {
                    if (inst->op == MicroInstrOpcode::OpBinaryRegImm && ops && ops[0].reg == stack &&
                        ops[1].opBits == MicroOpBits::B64 && ops[3].valueU64 <= 0x100000 &&
                        (ops[2].microOp == MicroOp::Add || ops[2].microOp == MicroOp::Subtract))
                        nextDepth += ops[2].microOp == MicroOp::Add ? static_cast<int64_t>(ops[3].valueU64) : -static_cast<int64_t>(ops[3].valueU64);
                    else if (inst->op == MicroInstrOpcode::Push)
                        nextDepth -= 8;
                    else if (inst->op == MicroInstrOpcode::Pop && ops && ops[0].reg != stack)
                        nextDepth += 8;
                    else
                    {
                        anySlotOpaque = true;
                        return;
                    }
                }
                for (const uint32_t successor : cfg.successors(index))
                {
                    if (frameDepth[successor] == INT64_MIN)
                    {
                        frameDepth[successor] = nextDepth;
                        pending.push_back(successor);
                    }
                    else if (frameDepth[successor] != nextDepth)
                    {
                        anySlotOpaque = true;
                        return;
                    }
                }
            }
            for (uint32_t index = 0; index < refs.size(); ++index)
            {
                const MicroInstr* inst = storage.ptr(refs[index]);
                if (!inst)
                {
                    anySlotOpaque = true;
                    return;
                }
                const auto* ops  = inst->ops(operands);
                const auto& info = MicroInstr::info(inst->op);

                const bool indexedMemory = inst->op == MicroInstrOpcode::LoadAmcRegMem ||
                                           inst->op == MicroInstrOpcode::LoadSignedExtAmcRegMem ||
                                           inst->op == MicroInstrOpcode::LoadZeroExtAmcRegMem ||
                                           inst->op == MicroInstrOpcode::LoadAmcMemReg ||
                                           inst->op == MicroInstrOpcode::LoadAmcMemImm ||
                                           inst->op == MicroInstrOpcode::OpBinaryRegAmcMem ||
                                           inst->op == MicroInstrOpcode::OpUnaryAmcMem ||
                                           inst->op == MicroInstrOpcode::OpBinaryAmcMemReg ||
                                           inst->op == MicroInstrOpcode::OpBinaryAmcMemImm ||
                                           inst->op == MicroInstrOpcode::CmpAmcImm ||
                                           inst->op == MicroInstrOpcode::CmpAmcReg ||
                                           inst->op == MicroInstrOpcode::VecUnaryAmcRegMem ||
                                           inst->op == MicroInstrOpcode::VecInsertHigh64Amc ||
                                           inst->op == MicroInstrOpcode::CmpRegAmc;
                if (ops && indexedMemory)
                {
                    for (uint8_t operand = 0; operand < std::min<uint8_t>(inst->numOperands, 3); ++operand)
                        anySlotOpaque = anySlotOpaque || ops[operand].reg == stack;
                    if (anySlotOpaque)
                        return;
                }
                if (ops && info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && ops[info.memBaseOperandIndex].reg == stack)
                {
                    const int64_t displacement = static_cast<int64_t>(ops[info.memOffsetOperandIndex].valueU64);
                    if (frameDepth[index] == INT64_MIN || displacement < INT32_MIN || displacement > INT32_MAX)
                    {
                        anySlotOpaque = true;
                        return;
                    }
                    frameAccesses.push_back(index);
                }
            }
        };

        for (uint32_t storeIndex = 0; storeIndex + 2 < refs.size(); ++storeIndex)
        {
            const MicroInstr* store = storage.ptr(refs[storeIndex]);
            const auto*       saved = store && store->op == MicroInstrOpcode::LoadMemReg ? store->ops(operands) : nullptr;
            if (!saved || saved[0].reg != stack || !saved[1].reg.isInt() || saved[1].reg == stack ||
                saved[2].opBits != MicroOpBits::B64 || saved[3].valueU64 < context.spillAreaLo ||
                saved[3].valueU64 > context.spillAreaHi - sizeof(uint64_t))
                continue;

            const MicroReg value       = saved[1].reg;
            uint32_t       reloadIndex = MicroControlFlowGraph::K_NO_INDEX;
            bool           slotOpaque  = false;
            if (!frameAccessesCollected)
                collectFrameAccesses();
            // An opaque instruction rejects every candidate, whichever slot it names.
            if (anySlotOpaque)
                return false;

            const int64_t offset = frameDepth[storeIndex] + static_cast<int64_t>(saved[3].valueU64);
            sameStores.clear();
            for (const uint32_t index : frameAccesses)
            {
                const MicroInstr* inst = storage.ptr(refs[index]);
                const auto*       ops  = inst->ops(operands);
                const auto&       info = MicroInstr::info(inst->op);

                const int64_t accessOffset = frameDepth[index] + static_cast<int64_t>(ops[info.memOffsetOperandIndex].valueU64);
                int64_t       accessSize   = 64;
                if (inst->op == MicroInstrOpcode::LoadRegMem || inst->op == MicroInstrOpcode::LoadMemReg)
                    accessSize = getNumBytes(ops[2].opBits);
                else if (inst->op == MicroInstrOpcode::LoadMemImm)
                    accessSize = getNumBytes(ops[1].opBits);
                if (accessOffset > offset + 7 || (accessOffset < offset && offset - accessOffset >= accessSize))
                    continue;
                if (inst->op == MicroInstrOpcode::LoadMemReg && accessOffset == offset &&
                    ops[1].reg == value && ops[2].opBits == MicroOpBits::B64)
                {
                    sameStores.push_back(index);
                    continue;
                }
                if (inst->op == MicroInstrOpcode::LoadRegMem && accessOffset == offset &&
                    ops[2].opBits == MicroOpBits::B64 && reloadIndex == MicroControlFlowGraph::K_NO_INDEX)
                {
                    reloadIndex = index;
                    continue;
                }
                slotOpaque = true;
                break;
            }
            if (slotOpaque || reloadIndex == MicroControlFlowGraph::K_NO_INDEX || reloadIndex <= storeIndex ||
                frameDepth[reloadIndex] != frameDepth[storeIndex])
                continue;

            // Every candidate targets the same reload in the unchanged CFG.
            // Collect its reverse reachability only when the first one needs it.
            reachesRead.clear();
            for (uint32_t labelIndex = storeIndex + 1; labelIndex < reloadIndex; ++labelIndex)
            {
                const MicroInstr* label = storage.ptr(refs[labelIndex]);
                if (!label || label->op != MicroInstrOpcode::Label || cfg.predecessors(labelIndex).size() != 1 ||
                    frameDepth[labelIndex] != frameDepth[storeIndex])
                    continue;
                const MicroInstr* targetFirst = storage.ptr(refs[labelIndex + 1]);
                if (!targetFirst || targetFirst->op == MicroInstrOpcode::Label)
                    continue;
                const uint32_t    branchIndex = cfg.predecessors(labelIndex)[0];
                const MicroInstr* branch      = storage.ptr(refs[branchIndex]);
                if (!branch || branch->op != MicroInstrOpcode::JumpCond || branchIndex <= storeIndex ||
                    branchIndex >= labelIndex)
                    continue;

                // The target must dominate its only reader, even through the
                // loop back edge. Otherwise delaying the write leaves a path
                // that can observe an older slot value.
                // Every candidate reads the same immutable graph. Build its dominance
                // intervals once instead of walking from the entry for each target.
                if (!dominators)
                    dominators = MicroPassHelpers::computeInstructionDominators(cfg, 0);
                // An entry-unreachable reader also passed the old path-exclusion proof.
                if (dominators->reachable(reloadIndex) && !dominators->dominates(labelIndex, reloadIndex))
                    continue;
                if (seen.empty())
                    seen.assign(refs.size(), 0);

                // A matching offset names the same slot only when the stack
                // pointer has the same value at the moved store and the read.
                // Track balanced outgoing-call adjustments on every route.
                if (reachesRead.empty())
                {
                    reachesRead.assign(refs.size(), 0);
                    reachesRead[reloadIndex] = 1;
                    pending.assign(1, reloadIndex);
                    while (!pending.empty())
                    {
                        const uint32_t index = pending.back();
                        pending.pop_back();
                        for (const uint32_t predecessor : cfg.predecessors(index))
                        {
                            // This full traversal only computes membership. Mark on
                            // insertion so joins and cycles never enqueue a node twice.
                            if (reachesRead[predecessor])
                                continue;
                            reachesRead[predecessor] = 1;
                            pending.push_back(predecessor);
                        }
                    }
                }
                pending.assign(1, labelIndex);
                const uint8_t stableStackStamp = nextSeenStamp();
                bool          stableStack      = true;
                while (!pending.empty() && stableStack)
                {
                    const uint32_t index = pending.back();
                    pending.pop_back();
                    if (!reachesRead[index] || seen[index] == stableStackStamp)
                        continue;
                    seen[index] = stableStackStamp;
                    if (frameDepth[index] > frameDepth[labelIndex])
                    {
                        stableStack = false;
                        break;
                    }
                    if (index != reloadIndex)
                    {
                        for (const uint32_t successor : cfg.successors(index))
                        {
                            if (reachesRead[successor])
                                pending.push_back(successor);
                        }
                    }
                }
                if (!stableStack)
                    continue;

                // On every incoming path, the register must still equal the
                // slot's last value. A later loop-latch store is also a valid
                // source; the store we move is the source on the first trip.
                pending.assign(1, branchIndex);
                const uint8_t valueStamp   = nextSeenStamp();
                size_t        visitedCount = 0;
                bool          valid        = true;
                while (!pending.empty() && valid)
                {
                    const uint32_t index = pending.back();
                    pending.pop_back();
                    // A repeated index still rejects the proof, without a separate hash set.
                    if (index >= seen.size() || seen[index] == valueStamp ||
                        ++visitedCount > MicroOptimizationLimits::PostRAPeephole::K_MAX_STACK_VALUE_VISITS)
                    {
                        valid = false;
                        break;
                    }
                    seen[index]            = valueStamp;
                    const MicroInstr* inst = storage.ptr(refs[index]);
                    if (!inst)
                    {
                        valid = false;
                        break;
                    }
                    const auto* ops = inst->ops(operands);
                    if (ops && inst->op == MicroInstrOpcode::LoadMemReg &&
                        ops[0].reg == stack && ops[1].reg == value &&
                        ops[2].opBits == MicroOpBits::B64 &&
                        frameDepth[index] + static_cast<int64_t>(ops[3].valueU64) == offset)
                        continue;
                    if (index == reloadIndex ||
                        MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::WritesMemory) ||
                        MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                    {
                        valid = false;
                        break;
                    }
                    const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
                    if (std::ranges::find(useDef.defs, value) != useDef.defs.end() ||
                        std::ranges::find(useDef.defs, stack) != useDef.defs.end() ||
                        cfg.predecessors(index).empty())
                    {
                        valid = false;
                        break;
                    }
                    for (const uint32_t predecessor : cfg.predecessors(index))
                        pending.push_back(predecessor);
                }
                if (!valid)
                    continue;

                // A later write to this private slot is dead when every route
                // from that write to the sole read crosses the new cold-entry
                // store. This removes the loop-latch write on the hot path.
                deadStores.clear();
                for (const uint32_t otherStore : sameStores)
                {
                    if (otherStore == storeIndex)
                        continue;
                    pending.clear();
                    for (const uint32_t successor : cfg.successors(otherStore))
                        pending.push_back(successor);
                    const uint8_t otherStoreStamp = nextSeenStamp();
                    bool          readBeforeCold  = false;
                    while (!pending.empty() && !readBeforeCold)
                    {
                        const uint32_t index = pending.back();
                        pending.pop_back();
                        if (index == labelIndex || seen[index] == otherStoreStamp)
                            continue;
                        seen[index] = otherStoreStamp;
                        if (index == reloadIndex)
                        {
                            readBeforeCold = true;
                            break;
                        }
                        for (const uint32_t successor : cfg.successors(index))
                            pending.push_back(successor);
                    }
                    if (!readBeforeCold)
                        deadStores.push_back(refs[otherStore]);
                }
                if (deadStores.empty())
                    continue;

                MicroInstrOperand movedOps[4];
                std::copy_n(saved, 4, movedOps);
                storage.insertDerivedBefore(operands, refs[labelIndex + 1], MicroInstrOpcode::LoadMemReg, movedOps);
                storage.erase(refs[storeIndex]);
                for (const MicroInstrRef deadStore : deadStores)
                    storage.erase(deadStore);
                return true;
            }
        }
        return false;
    }

    // A spill store is dead when every path from it overwrites the whole slot
    // before anything reads it. Moving a reload to the uncommon branch of a
    // join (sinkFrameReloadToNeededEdges) typically leaves the common branch
    // storing a value only the uncommon branch, which stores it again, reads.
    //
    // Only allocator-owned slots qualify: program pointers cannot reach them,
    // so the explicit stack accesses are every access. A path is followed
    // until it rewrites the slot or leaves the function; one that reads any
    // byte of it, or leaves the stack depth unknown, keeps the store.
    // Normalize stack accesses to function entry so outgoing-call
    // adjustments cannot confuse two slots. A known internal call with only
    // register arguments cannot read an allocator home above its stack pointer;
    // other calls remain possible readers. Every dead store goes in one run.
    bool eraseDeadSpillStore(MicroPassContext& context)
    {
        if (!context.builder || context.spillAreaLo >= context.spillAreaHi ||
            context.spillAreaHi - context.spillAreaLo < sizeof(uint64_t) ||
            context.spillFrameEntryLo >= context.spillFrameEntryHi)
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        const MicroReg       stack    = CallConv::get(context.callConvKind).stackPointer;

        // An indexed access through the stack pointer can name any slot. Find
        // possible spill stores in the same scan so empty functions can return
        // before allocating the per-instruction walk state below.
        bool hasSpillStoreCandidate = false;
        for (const MicroInstr& inst : storage.view())
        {
            if (inst.op == MicroInstrOpcode::LoadMemReg)
            {
                const auto* saved = inst.ops(operands);
                if (saved && saved[0].reg == stack && (saved[2].opBits == MicroOpBits::B64 || saved[2].opBits == MicroOpBits::B128))
                {
                    const uint64_t slotSize = getNumBytes(saved[2].opBits);
                    hasSpillStoreCandidate |= saved[3].valueU64 >= context.spillAreaLo && saved[3].valueU64 <= context.spillAreaHi &&
                                              slotSize <= context.spillAreaHi - saved[3].valueU64;
                }
            }
            MicroPassHelpers::AmcLayout layout;
            if (!MicroPassHelpers::amcLayoutFor(layout, inst.op))
                continue;
            const auto* ops = inst.ops(operands);
            if (!ops || ops[layout.baseIdx].reg == stack || ops[layout.indexIdx].reg == stack)
                return false;
        }
        if (!hasSpillStoreCandidate)
            return false;

        const auto& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow())
            return false;

        const auto refs = cfg.instructionRefs();
        if (refs.empty())
            return false;

        std::optional<FlatKeyMap<uint64_t>> stackOffsets;
        std::optional<FlatKeySet>           registerOnlyCalls;
        const auto                          absoluteOffset = [&](uint32_t index, uint64_t displacement) -> std::optional<int64_t> {
            if (!stackOffsets)
                stackOffsets = MicroPassHelpers::collectStackPointerOffsets(context, refs.front(), 0);
            const auto* delta = stackOffsets->find(refs[index].get());
            if (!delta)
                return std::nullopt;
            const auto signedDelta        = static_cast<int64_t>(*delta);
            const auto signedDisplacement = static_cast<int64_t>(displacement);
            if (signedDelta < INT32_MIN || signedDelta > INT32_MAX || signedDisplacement < INT32_MIN || signedDisplacement > INT32_MAX)
                return std::nullopt;
            return signedDelta + signedDisplacement;
        };

        enum class SlotAccess : uint8_t
        {
            None,
            Overwrite,
            Other,
        };
        // Displacements are signed: an access below the stack pointer must not
        // wrap past the slot and read as disjoint from it.
        const auto classify = [&](uint32_t index, const MicroInstr& inst, const MicroInstrOperand* ops, const int64_t offset, const int64_t slotSize) {
            const auto& info = MicroInstr::info(inst.op);
            const bool  push = inst.op == MicroInstrOpcode::Push;
            const bool  pop  = inst.op == MicroInstrOpcode::Pop;
            if (!push && !pop && (!ops || !info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) || ops[info.memBaseOperandIndex].reg != stack))
                return SlotAccess::None;
            const uint64_t displacement = push ? 0ull - CallConv::get(context.callConvKind).stackSlotSize() : pop ? 0
                                                                                                                  : ops[info.memOffsetOperandIndex].valueU64;
            const auto     access       = absoluteOffset(index, displacement);
            if (!access)
                return SlotAccess::Other;
            const auto accessOffset = *access;
            int64_t    accessSize   = push || pop ? CallConv::get(context.callConvKind).stackSlotSize() : 64;
            bool       pureStore    = push;
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::StoreVecMemReg:
                    pureStore = true;
                    [[fallthrough]];
                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadVecRegMem:
                case MicroInstrOpcode::OpBinaryRegMem:
                    accessSize = getNumBytes(ops[2].opBits);
                    break;
                case MicroInstrOpcode::OpBinaryRegRegMem:
                case MicroInstrOpcode::OpTernaryRegRegMem:
                    accessSize = getNumBytes(ops[3].opBits);
                    break;
                case MicroInstrOpcode::LoadMemImm:
                    pureStore  = true;
                    accessSize = getNumBytes(ops[1].opBits);
                    break;
                default:
                    break;
            }
            if (accessOffset >= offset + slotSize || accessOffset + accessSize <= offset)
                return SlotAccess::None;
            if (pureStore && accessOffset <= offset && accessOffset + accessSize >= offset + slotSize)
                return SlotAccess::Overwrite;
            return SlotAccess::Other;
        };

        // A bounded walk: a store whose fate is not settled within it stays.
        using MicroOptimizationLimits::PostRAPeephole::K_MAX_WALK;
        std::vector<uint32_t>      seen(refs.size(), 0);
        std::vector<uint32_t>      pending;
        std::vector<MicroInstrRef> deadStores;
        uint32_t                   stamp = 0;
        for (uint32_t storeIndex = 0; storeIndex < refs.size(); ++storeIndex)
        {
            const MicroInstr* store = storage.ptr(refs[storeIndex]);
            // The allocator homes a value in eight bytes, or in sixteen when
            // some instruction names it as a whole vector.
            const auto* saved = store && store->op == MicroInstrOpcode::LoadMemReg ? store->ops(operands) : nullptr;
            if (!saved || saved[0].reg != stack || (saved[2].opBits != MicroOpBits::B64 && saved[2].opBits != MicroOpBits::B128))
                continue;
            const uint64_t slotSize = getNumBytes(saved[2].opBits);
            if (saved[3].valueU64 < context.spillAreaLo || saved[3].valueU64 > context.spillAreaHi ||
                slotSize > context.spillAreaHi - saved[3].valueU64)
                continue;

            const auto storedOffset = absoluteOffset(storeIndex, saved[3].valueU64);
            if (!storedOffset || *storedOffset < context.spillFrameEntryLo || *storedOffset > context.spillFrameEntryHi ||
                slotSize > static_cast<uint64_t>(context.spillFrameEntryHi - *storedOffset))
                continue;
            const auto offset = *storedOffset;
            ++stamp;
            pending.assign(cfg.successors(storeIndex).begin(), cfg.successors(storeIndex).end());
            bool     live  = false;
            uint32_t steps = 0;
            while (!pending.empty() && !live)
            {
                const uint32_t index = pending.back();
                pending.pop_back();
                if (index >= refs.size() || seen[index] == stamp)
                    continue;
                seen[index] = stamp;
                if (++steps > K_MAX_WALK)
                {
                    live = true;
                    break;
                }
                const MicroInstr* inst = storage.ptr(refs[index]);
                if (!inst)
                {
                    live = true;
                    break;
                }
                const auto*      ops    = inst->ops(operands);
                const SlotAccess access = classify(index, *inst, ops, offset, static_cast<int64_t>(slotSize));
                if (access == SlotAccess::Overwrite)
                    continue;
                if (access == SlotAccess::Other)
                {
                    live = true;
                    break;
                }
                const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
                if (useDef.isCall)
                {
                    if (!registerOnlyCalls)
                        registerOnlyCalls = MicroPassHelpers::collectRegisterOnlyCallRefs(*context.builder);
                    const auto callStack = absoluteOffset(index, 0);
                    if (!registerOnlyCalls->contains(refs[index].get()) || !callStack || offset < *callStack)
                    {
                        live = true;
                        break;
                    }
                }
                if (std::ranges::find(useDef.defs, stack) != useDef.defs.end())
                {
                    if (std::ranges::any_of(cfg.successors(index), [&](uint32_t successor) { return !absoluteOffset(successor, 0); }))
                    {
                        live = true;
                        break;
                    }
                }
                for (const uint32_t successor : cfg.successors(index))
                    pending.push_back(successor);
            }
            if (!live)
                deadStores.push_back(refs[storeIndex]);
        }

        for (const MicroInstrRef deadStore : deadStores)
            storage.erase(deadStore);
        return !deadStores.empty();
    }

    // A RIP load needed only on one side of a forward branch need not run on
    // the other side. Keep this after allocation: moving it earlier changes
    // physical-register pressure, while moving it into the sole successor
    // leaves allocation and the successful path's instruction count intact.
    bool sinkRipLoadIntoBranchTarget(MicroPassContext& context)
    {
        if (!context.builder || !context.builder->hasLabelReferences())
            return false;
        auto& relocations = context.builder->codeRelocations();
        if (relocations.empty() || context.instructions->count() < 5)
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        const auto&          cfg      = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow() || !cfg.hasLabels())
            return false;

        const auto                                       refs = cfg.instructionRefs();
        thread_local MicroPassHelpers::MicroPhysLiveness liveness;
        bool                                             livenessReady = false;
        for (MicroRelocation& relocation : relocations)
        {
            if (relocation.form != MicroRelocation::Form::Relative32 ||
                (relocation.kind != MicroRelocation::Kind::ConstantAddress &&
                 relocation.kind != MicroRelocation::Kind::GlobalInitAddress &&
                 relocation.kind != MicroRelocation::Kind::GlobalZeroAddress))
                continue;

            const uint32_t loadIndex = cfg.indexOf(relocation.instructionRef);
            if (loadIndex == MicroControlFlowGraph::K_NO_INDEX || loadIndex + 3 >= refs.size())
                continue;
            const MicroInstr* load = storage.ptr(refs[loadIndex]);
            const auto*       ops  = load ? load->ops(operands) : nullptr;
            if (!load || load->op != MicroInstrOpcode::LoadRegMem || !ops ||
                ops[1].reg != MicroReg::instructionPointer())
                continue;

            const MicroReg dst = ops[0].reg;
            if (MicroPassHelpers::MicroPhysLiveness::bitOf(dst) == MicroPassHelpers::MicroPhysLiveness::K_INVALID_BIT)
                continue;

            // Require a straight-line region. No intervening instruction may
            // consume or redefine the loaded register, call, or write memory
            // before the branch.
            const uint32_t limit = static_cast<uint32_t>(refs.size());
            for (uint32_t branchIndex = loadIndex + 1; branchIndex < limit; ++branchIndex)
            {
                const MicroInstr* inst = storage.ptr(refs[branchIndex]);
                if (!inst || cfg.predecessors(branchIndex).size() != 1 ||
                    cfg.predecessors(branchIndex)[0] != branchIndex - 1)
                    break;
                if (inst->op == MicroInstrOpcode::JumpCond)
                {
                    const auto& successors = cfg.successors(branchIndex);
                    if (successors.size() != 2)
                        break;
                    const uint32_t target = successors[0];
                    if (target <= branchIndex + 1 || target + 1 >= refs.size() ||
                        cfg.predecessors(target).size() != 1 || cfg.predecessors(target)[0] != branchIndex ||
                        cfg.predecessors(target + 1).size() != 1 || cfg.predecessors(target + 1)[0] != target)
                        break;
                    const MicroInstr* targetInst = storage.ptr(refs[target]);
                    const MicroInstr* nextInst   = storage.ptr(refs[target + 1]);
                    if (!targetInst || targetInst->op != MicroInstrOpcode::Label ||
                        !nextInst || nextInst->op == MicroInstrOpcode::Label ||
                        std::ranges::find(cfg.addressTakenLabelIndices(), target) != cfg.addressTakenLabelIndices().end())
                        break;

                    if (!livenessReady)
                    {
                        MicroPassHelpers::computePhysicalLiveness(liveness, context, MicroPassHelpers::MicroPhysLivenessMode::LiveOutOnly);
                        livenessReady = true;
                    }
                    const uint32_t bit = MicroPassHelpers::MicroPhysLiveness::bitOf(dst);
                    if (!liveness.valid || !(liveness.liveIn[target] & (1ull << bit)) ||
                        (liveness.liveIn[branchIndex + 1] & (1ull << bit)))
                        break;

                    MicroInstrOperand movedOps[4];
                    std::copy_n(ops, 4, movedOps);
                    const MicroInstrRef moved = storage.insertDerivedBefore(operands, refs[target + 1], MicroInstrOpcode::LoadRegMem,
                                                                            movedOps);
                    relocation.instructionRef = moved;
                    storage.erase(refs[loadIndex]);
                    return true;
                }

                const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
                if (std::ranges::find(useDef.uses, dst) != useDef.uses.end() ||
                    std::ranges::find(useDef.defs, dst) != useDef.defs.end() ||
                    useDef.isCall || MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::WritesMemory) ||
                    MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    break;
            }
        }
        return false;
    }

    PatternRegistry buildRegistry()
    {
        PatternRegistry r;
        r.add(MicroInstrOpcode::Nop, tryEraseTrivial);
        r.add(MicroInstrOpcode::ClearReg, tryEraseScalarReturnConversionClear);
        r.add(MicroInstrOpcode::LoadRegReg, tryEraseTrivial);
        r.add(MicroInstrOpcode::LoadRegReg, tryEraseRedundantIntegerSelfCopy);
        r.add(MicroInstrOpcode::LoadSignedExtRegReg, tryEraseRedundantIntegerSelfCopy);
        r.add(MicroInstrOpcode::LoadZeroExtRegMem, tryEraseByteZeroExtendAfterSubtract);
        r.add(MicroInstrOpcode::LoadZeroExtAmcRegMem, tryEraseByteZeroExtendAfterSubtract);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldByteLoadSubtractExtend);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldFloatReturnSelectDiamond);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldFloatReturnXorCopyChain);
        r.add(MicroInstrOpcode::JumpCond, tryEraseTrivial);
        r.add(MicroInstrOpcode::JumpCond, tryInvertBranchOverJump);
        r.add(MicroInstrOpcode::JumpCond, tryThreadJumpToJump);
        r.add(MicroInstrOpcode::JumpCond, tryShareReturnEpilogue);
        r.add(MicroInstrOpcode::CmpRegImm, tryFoldConditionalBitwiseNot);
        r.add(MicroInstrOpcode::CmpRegImm, tryFactorCommonConditionalShiftNoCopy);
        r.add(MicroInstrOpcode::CmpRegImm, tryFactorCommonConditionalShiftBare);
        r.add(MicroInstrOpcode::CmpRegImm, tryReuseFlagsForCompare);
        r.add(MicroInstrOpcode::CmpRegImm, tryReuseFlagsForBooleanTest);
        r.add(MicroInstrOpcode::CmpMemImm, tryReuseMemoryFlagsForCompare);
        r.add(MicroInstrOpcode::TestMemReg, tryEraseDeadCompare);
        r.add(MicroInstrOpcode::TestMemImm, tryEraseDeadCompare);
        r.add(MicroInstrOpcode::TestRegReg, tryFoldSignedAddOverflow);
        r.add(MicroInstrOpcode::TestRegReg, tryReuseFlagsForSelfTest);
        r.add(MicroInstrOpcode::TestRegReg, tryReuseFlagsForBooleanTest);
        r.add(MicroInstrOpcode::TestRegReg, tryEraseDeadCompare);
        r.add(MicroInstrOpcode::TestRegImm, tryEraseDeadCompare);
        r.add(MicroInstrOpcode::TestRegImm, tryFoldCanonicalMaskTest);
        r.add(MicroInstrOpcode::CmpRegImm, tryFoldCanonicalMaskTest);
        r.add(MicroInstrOpcode::CmpRegReg, tryReuseAddFlagsForUnsignedWrap);
        r.add(MicroInstrOpcode::CmpRegReg, tryFactorCommonConditionalShiftNoCopy);
        r.add(MicroInstrOpcode::CmpRegReg, tryFactorCommonConditionalShiftBare);
        r.add(MicroInstrOpcode::CmpRegReg, tryEraseRepeatedCompare);
        r.add(MicroInstrOpcode::CmpMemReg, tryEraseRepeatedCompare);
        for (const MicroInstrOpcode op : {MicroInstrOpcode::CmpRegReg, MicroInstrOpcode::CmpRegImm, MicroInstrOpcode::TestRegReg, MicroInstrOpcode::TestRegImm})
            r.add(op, tryEraseCompareAtJoin);
        r.add(MicroInstrOpcode::CmpRegReg, tryEraseDeadCompare);
        r.add(MicroInstrOpcode::CmpRegImm, tryEraseDeadCompare);
        for (const MicroInstrOpcode op : {MicroInstrOpcode::CmpRegReg, MicroInstrOpcode::CmpRegImm, MicroInstrOpcode::CmpMemReg,
                                          MicroInstrOpcode::CmpMemImm, MicroInstrOpcode::CmpAmcReg, MicroInstrOpcode::CmpAmcImm,
                                          MicroInstrOpcode::TestRegReg, MicroInstrOpcode::TestRegImm, MicroInstrOpcode::TestMemReg,
                                          MicroInstrOpcode::TestMemImm})
            r.add(op, tryEraseCompareAfterBranch);
        r.add(MicroInstrOpcode::CmpMemReg, tryEraseDeadCompare);
        r.add(MicroInstrOpcode::CmpMemImm, tryEraseDeadCompare);
        r.add(MicroInstrOpcode::OpUnaryReg, tryFoldCarryMask);
        r.add(MicroInstrOpcode::OpUnaryReg, tryFoldZeroComparisonMask);
        r.add(MicroInstrOpcode::OpUnaryReg, tryFoldOffsetIntoPriorSum);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldZeroBooleanProduct);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldUnsignedAverage);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldCarryArithmetic);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldCarryComparisonSum);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldWidenedCarryArithmetic);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldZeroTestBooleanSum);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryNarrowBitwiseZeroExtensions);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryUseTestForDeadMask);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldBorrowDifference);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryFoldConditionalAddSubtract);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryFoldOffsetIntoPriorSum);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryUseTestForDeadMask);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryFoldCarryOffset);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryNarrowShiftedBoolean);
        r.add(MicroInstrOpcode::LoadAddrRegMem, tryFoldOffsetIntoPriorSum);
        r.add(MicroInstrOpcode::LoadAddrRegMem, tryShortenAddressUnitOffset);
        r.add(MicroInstrOpcode::LoadAddrRegMem, tryFoldCarryOffset);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldScaledOffsetAddressAdd);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryShortenAddressAdd);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldScaledAdd);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldIndexedAddressIntoLoads);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldMaskedDoubleIntoAddress);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldPointerAddIntoNextLoad);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldAddIntoFieldAddress);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryFoldBooleanOrSelect);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryReuseNegationForSignSelect);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryFoldCarrySelectOfConstants);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryFoldCarrySelectOfStep);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryNarrowZeroExtendedShift);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryFoldRepeatedZeroExtend);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryFoldSubtractBoolean);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryEraseBooleanRecanonicalization);
        r.add(MicroInstrOpcode::SetCondReg, tryFoldBooleanRetest);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryFoldZeroExtendedBooleanCompare);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryExtractHighByte);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryNarrowTruncatedRightShift);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryExtractSignBoolean);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryClearBeforeSetCondition);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryHoistNarrowZeroExtendAcrossUnary);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryFoldNarrowUnsignedAverage);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryRetargetNarrowZeroSelect);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryRetargetNarrowAbsoluteDifference);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryRetargetNarrowSelectCascade);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryWidenNarrowSelectGraph);
        r.add(MicroInstrOpcode::LoadRegImm, tryClearZeroBeforeSelect);
        r.add(MicroInstrOpcode::LoadRegImm, tryFoldConstantBooleanSet);
        r.add(MicroInstrOpcode::LoadRegImm, tryForwardLoadRegImm);
        r.add(MicroInstrOpcode::LoadRegImm, tryEraseRepeatedImmediate);
        r.add(MicroInstrOpcode::LoadRegImm, tryCanonicalizeZeroToClear);
        r.add(MicroInstrOpcode::LoadRegMem, tryLoadIntoFirstFloatConsumer);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldLoadIntoTest);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldDeadScalarMemoryUpdate);
        r.add(MicroInstrOpcode::LoadRegMem, tryErasePrivateFrameReloadAfterBranch);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldLoadIntoNarrowExtract);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldLoadIntoBinary);
        r.add(MicroInstrOpcode::LoadZeroExtRegMem, tryFoldLoadIntoBinary);
        r.add(MicroInstrOpcode::LoadZeroExtAmcRegMem, tryFoldLoadIntoBinary);
        r.add(MicroInstrOpcode::LoadRegMem, tryEraseFloatClearBeforeFullWrite);
        r.add(MicroInstrOpcode::ClearReg, tryMergeWideZeroStores);
        r.add(MicroInstrOpcode::ClearReg, tryEraseRepeatedVectorClear);
        r.add(MicroInstrOpcode::ClearReg, tryEraseFloatClearBeforeFullWrite);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldClearIntoResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryEraseFloatClearBeforeFullWrite);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldIndexedFloatAccumulation);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldIndexedHigh64Insert);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldIndexedFloatCompare);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldLoadIntoBinary);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldIndexedByteAverage);
        r.add(MicroInstrOpcode::LoadMemReg, tryEraseOverwrittenStore);
        r.add(MicroInstrOpcode::LoadMemReg, tryEraseRedundantStoreReload);
        r.add(MicroInstrOpcode::LoadMemReg, tryEraseStoreOfReloadedValue);
        r.add(MicroInstrOpcode::LoadMemReg, tryMoveSpillReloadBeforeSourceOverwrite);
        r.add(MicroInstrOpcode::LoadMemReg, tryForwardStoredValueToReload);
        r.add(MicroInstrOpcode::LoadMemReg, tryForwardStoredValueToIntegerOperand);
        r.add(MicroInstrOpcode::OpBinaryRegMem, tryUseSelfOperandForFloatBinary);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldCopyIntoFloatBinary);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldCopyIntoIntegerMultiply);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldCopyIntoRotateImm);
        r.add(MicroInstrOpcode::OpUnaryReg, tryFoldByteSwapLoad);
        r.add(MicroInstrOpcode::OpUnaryReg, tryFoldNotIntoAndNot);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldMultiplyShiftResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldMultiplyIntoResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldFloatBinaryIntoResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldFloatSqrtResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldCopyIntoVecShiftImm);
        r.add(MicroInstrOpcode::LoadRegReg, tryInvertZeroSelect);
        r.add(MicroInstrOpcode::LoadRegReg, tryInvertResultZeroSelect);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetUnaryResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryEraseUnobservedFloatSwapPair);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldCopyRoundTrip);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldIndexedByteSaturatingAdd);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldByteMultiplySelectCopies);
        r.add(MicroInstrOpcode::LoadRegReg, tryFactorNarrowConditionalShift);
        r.add(MicroInstrOpcode::LoadRegReg, tryFactorCommonConditionalShift);
        r.add(MicroInstrOpcode::LoadRegReg, tryFactorCommonConditionalBinary);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldSelectedIntegerAdd);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldCopyIntoIntegerAdd);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetAddressResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldMaskedIndexIncrement);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldCommutativeAddressCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryCommuteBinaryResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetFloatConversionBeforeCompare);
        r.add(MicroInstrOpcode::LoadRegReg, tryNarrowShiftCountCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldSignedCeilAverage);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldSignedFloorAverage);
        r.add(MicroInstrOpcode::LoadRegReg, tryNarrowCopyOf32BitResult);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldAddMultiplyResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetLoadedValueBeforeOffset);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetOffsetSelectResult);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldIntegerAddResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldUnsignedCeilAverage64);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldUnsignedCeilAverage);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetSelectedValueCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetSelectedIntermediate);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldConditionalCascadeResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldConditionalChainResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldConditionalResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryRetargetNegatedConditionalResultCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryForwardCopySource);
        r.add(MicroInstrOpcode::LoadRegReg, tryCoalesceLocalCopyChain);
        r.add(MicroInstrOpcode::LoadRegReg, tryForwardSiblingCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryForwardVectorCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryForwardCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryEraseRedundantCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryNarrowCopyBefore32BitWrite);
        r.add(MicroInstrOpcode::LoadSignedExtRegReg, tryDropSignExtendBeforeNarrowCompare);
        r.add(MicroInstrOpcode::LoadSignedExtRegReg, tryFoldConditionalCascadeResultCopy);
        return r;
    }

    const PatternRegistry& registry()
    {
        static const PatternRegistry R = buildRegistry();
        return R;
    }

    void runPerInstructionPatterns(Context& ctx)
    {
        MicroPeephole::runPerInstructionPatterns(ctx, registry(), [&ctx] { ++ctx.instructionIndex; });
    }

    // A clear that leaves the whole register zero. The float form is a VEX
    // xor, which zeroes every lane; a byte or word integer xor keeps the bits
    // above it.
    bool clearsWholeRegister(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::ClearReg || !ops)
            return false;
        if (ops[0].reg.isFloat())
            return true;
        return ops[0].reg.isInt() && (ops[1].opBits == MicroOpBits::B32 || ops[1].opBits == MicroOpBits::B64);
    }

    // A zero kept in its register stays there: a clear of a register that
    // holds zero on every path to it does nothing.
    //
    //     xorps xmm0, xmm0 ; ucomiss xmm1, xmm0 ; ... ; xorps xmm0, xmm0 ; ucomiss xmm2, xmm0
    //
    // Register allocation gives the zero of each unrolled arm, or of each
    // branch, the same register when nothing else wants it there, and the
    // later clears rebuild what is still in it. The register's lifetime does
    // not grow: it was already reserved between the clears.
    //
    // A forward must-analysis over the instruction graph: a whole-register
    // clear makes its register known zero, and any other definition, a call's
    // clobbers included, forgets it. An integer clear also writes the flags,
    // so it goes only where nothing reads them. Every clear goes in one run.
    bool eraseClearsOfKnownZero(MicroPassContext& context)
    {
        if (!context.builder)
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        // Only a register cleared twice can be cleared needlessly.
        uint64_t clearedOnce  = 0;
        uint64_t clearedTwice = 0;
        for (const MicroInstr& inst : storage.view())
        {
            if (inst.op != MicroInstrOpcode::ClearReg)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            const uint64_t           bit = ops ? MicroPassHelpers::MicroPhysLiveness::maskOf(ops[0].reg) : 0;
            clearedTwice |= clearedOnce & bit;
            clearedOnce |= bit;
        }
        if (!clearedTwice)
            return false;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasExactFlow())
            return false;
        const auto     refs  = cfg.instructionRefs();
        const uint32_t count = cfg.instructionCount();
        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;

        // What each instruction writes, and the zero a whole-register clear
        // leaves. Only registers cleared twice are worth tracking.
        std::vector<uint64_t> kills(count);
        std::vector<uint64_t> gens(count);
        for (uint32_t index = 0; index < count; ++index)
        {
            const MicroInstr* inst = storage.ptr(refs[index]);
            if (!inst)
                return false;
            const MicroInstrOperand* ops  = inst->ops(operands);
            const MicroInstrDef&     info = MicroInstr::info(inst->op);
            uint64_t                 defs = 0;
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) || (context.encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef)))
            {
                const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
                for (const MicroReg reg : useDef.defs)
                    defs |= MicroPassHelpers::MicroPhysLiveness::maskOf(reg);
            }
            else if (ops)
            {
                const auto modes = info.resolvedRegModes(ops);
                for (size_t operand = 0; operand < modes.size(); ++operand)
                {
                    if (modes[operand] == MicroInstrRegMode::Def || modes[operand] == MicroInstrRegMode::UseDef)
                        defs |= MicroPassHelpers::MicroPhysLiveness::maskOf(ops[operand].reg);
                }
            }
            kills[index] = defs & clearedTwice;
            gens[index]  = clearsWholeRegister(*inst, ops) ? MicroPassHelpers::MicroPhysLiveness::maskOf(ops[0].reg) & clearedTwice : 0;
        }
        const auto transfer = [&](const uint32_t index, const uint64_t before) {
            return (before & ~kills[index]) | gens[index];
        };

        // Control can arrive at an address-taken label with anything in the
        // registers, as it does at the entry.
        std::vector<uint8_t> unknownEntry(count, 0);
        unknownEntry[entry] = 1;
        for (const uint32_t label : cfg.addressTakenLabelIndices())
        {
            if (label < count)
                unknownEntry[label] = 1;
        }

        std::vector<uint64_t> in(count, ~uint64_t{0});
        std::vector<uint64_t> out(count, ~uint64_t{0});
        std::vector<uint8_t>  queued(count, 1);
        SmallVector<uint32_t> worklist;
        for (uint32_t i = count; i > 0; --i)
            worklist.push_back(i - 1);
        while (!worklist.empty())
        {
            const uint32_t index = worklist.back();
            worklist.pop_back();
            queued[index] = 0;

            uint64_t state = unknownEntry[index] ? 0 : ~uint64_t{0};
            for (const uint32_t pred : cfg.predecessors(index))
                state &= out[pred];
            in[index]            = state;
            const uint64_t after = transfer(index, state);
            if (after == out[index])
                continue;
            out[index] = after;
            for (const uint32_t succ : cfg.successors(index))
            {
                if (!queued[succ])
                {
                    queued[succ] = 1;
                    worklist.push_back(succ);
                }
            }
        }

        // Every proof reads the instructions as they are now, and an erased write that no reader
        // observes cannot change what another reader sees, so all of them go in one run: erasing
        // one per run made a function with many such clears settle one per sweep and ran into the
        // sweep cap. The erasures wait until every proof is done, since the graph still names them.
        SmallVector<MicroInstrRef> erasures;
        for (uint32_t index = 0; index < count; ++index)
        {
            const MicroInstr* inst = storage.ptr(refs[index]);
            if (!inst || inst->op != MicroInstrOpcode::ClearReg)
                continue;
            const MicroInstrOperand* ops = inst->ops(operands);
            if (!ops || (cfg.predecessors(index).empty() && !unknownEntry[index]))
                continue;
            const uint64_t bit = MicroPassHelpers::MicroPhysLiveness::maskOf(ops[0].reg);
            if (!bit || !(in[index] & bit))
                continue;
            if (!ops[0].reg.isFloat() && !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(cfg, storage, operands, index))
                continue;
            erasures.push_back(refs[index]);
        }

        for (const MicroInstrRef ref : erasures)
            storage.erase(ref);
        return !erasures.empty();
    }

    // A zero rebuilt in every iteration of a loop that leaves its register
    // to it is built once before the loop instead:
    //
    //     loop: xorps xmm0, xmm0 ; ucomiss xmm1, xmm0 ; ... ; jb loop
    //
    // The register holds nothing else in the loop: every definition of it
    // there, a call's clobbers included, is such a clear, and nothing reads
    // it on entry to the loop. One clear moves onto the loop's only entry edge,
    // where the register is free, and the others in the body go: the register
    // enters the loop zero and keeps it. One clear in the body must run on
    // every iteration, so the moved clear never costs more than one per loop
    // entry. An integer clear writes the flags and stays where it is.
    bool hoistLoopFloatZero(MicroPassContext& context)
    {
        if (!context.builder)
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        bool hasFloatClear = false;
        for (const MicroInstr& inst : storage.view())
        {
            if (inst.op == MicroInstrOpcode::ClearReg)
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                hasFloatClear |= ops && ops[0].reg.isFloat();
            }
        }
        if (!hasFloatClear)
            return false;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        MicroPassHelpers::LoopNest   nest;
        if (!MicroPassHelpers::findLoopNest(nest, cfg))
            return false;

        MicroPassHelpers::MicroPhysLiveness liveness;
        MicroPassHelpers::computePhysicalLiveness(liveness, context);
        if (!liveness.valid)
            return false;
        const auto refs = cfg.instructionRefs();

        for (const auto& loop : nest.loops | std::views::values)
        {
            // The entry edge is the fallthrough into the header, so a clear
            // placed right before the header runs on it and on nothing else.
            const uint32_t header = loop.header;
            if (!header || loop.inBody[header - 1] || std::ranges::find(cfg.addressTakenLabelIndices(), header) != cfg.addressTakenLabelIndices().end())
                continue;
            if (!MicroPassHelpers::entersOnlyFromAbove(cfg, loop))
                continue;

            // Registers defined in the body by anything but a float clear,
            // and those a clear of the body defines on every iteration.
            uint64_t otherDefs   = 0;
            uint64_t everyRound  = 0;
            uint64_t clearedRegs = 0;
            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
            {
                if (!loop.inBody[i])
                    continue;
                const MicroInstr*        inst = storage.ptr(refs[i]);
                const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
                if (!inst)
                    return false;
                if (inst->op != MicroInstrOpcode::ClearReg || !ops || !ops[0].reg.isFloat())
                {
                    otherDefs |= liveness.useDefs[i].defs;
                    continue;
                }

                const uint64_t bit = MicroPassHelpers::MicroPhysLiveness::maskOf(ops[0].reg);
                clearedRegs |= bit;
                const bool runsEveryIteration = std::ranges::all_of(loop.tails, [&](const uint32_t tail) { return nest.dom.dominates(i, tail); });
                if (runsEveryIteration)
                    everyRound |= bit;
            }

            const uint64_t candidates = clearedRegs & everyRound & ~otherDefs & ~liveness.liveIn[header];
            if (!candidates)
                continue;

            // The register enters the loop zero and keeps it there, so every
            // clear of it in the body goes.
            uint64_t hoisted = 0;
            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
            {
                if (!loop.inBody[i])
                    continue;
                const MicroInstr* inst = storage.ptr(refs[i]);
                if (inst->op != MicroInstrOpcode::ClearReg)
                    continue;
                const MicroInstrOperand* ops = inst->ops(operands);
                const uint64_t           bit = MicroPassHelpers::MicroPhysLiveness::maskOf(ops[0].reg);
                if (!(candidates & bit))
                    continue;

                if (!(hoisted & bit))
                {
                    const std::array<MicroInstrOperand, 2> clearOps{ops[0], ops[1]};
                    storage.insertDerivedBefore(operands, refs[header], MicroInstrOpcode::ClearReg, clearOps);
                    hoisted |= bit;
                }
                storage.erase(refs[i]);
            }
            return true;
        }

        return false;
    }

    // Runs the graph rewrites until one of them edits the function. Each is skipped when the
    // function holds no instance of an opcode its sequence requires.
    bool runGraphRewrites(MicroPassContext& context, const OpcodePresence& present)
    {
        using enum MicroInstrOpcode;
        if (present.hasAll({OpUnaryAmcMem, CmpAmcImm, JumpCond}) && reuseIndexedResultFlags(context))
            return true;
        if (present.hasAll({LoadAmcRegMem, CmpRegReg, JumpCond, LoadAmcMemReg, Label}) && (forwardGuardedStore(context) || forwardConditionalSwap(context)))
            return true;
        if (present.hasAll({LoadAddrRegMem, CmpRegReg, JumpCond, LoadAmcRegMem, CmpAmcReg, LoadCondRegReg, Label}) && reuseGuardedAdjacentValue(context))
            return true;
        if (reuseLocalStoresForSpillReloads(context))
            return true;
        if (present.hasAll({LoadRegMem, JumpCond}) && eraseGuardedReload(context))
            return true;
        if (sinkFrameReloadToNeededEdges(context) || sinkFrameStoreIntoBranchTarget(context) || sinkRipLoadIntoBranchTarget(context))
            return true;
        if (present.hasAll({LoadMemReg}) && eraseDeadSpillStore(context))
            return true;
        return present.hasAll({ClearReg}) && (eraseClearsOfKnownZero(context) || hoistLoopFloatZero(context));
    }
}

Result MicroPostRaPeepholePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    if (context.instructions->count() == 0)
        return Result::Continue;

    // Each graph rewrite edits the sites it proves and returns, so a function with several sites
    // needs a round per site. Repeating the rounds here settles them in this invocation and lets
    // the scan below see the result at once. Leaving them to the next sweep delayed that scan by
    // one sweep per site, and ran it after the sweep that may forward from freshly allocated code.
    constexpr uint32_t maxRounds   = MicroOptimizationLimits::PostRAPeephole::K_MAX_LOCAL_ROUNDS;
    uint32_t           rounds      = 0;
    bool               stopped     = false;
    bool               chainChange = false;
    OpcodePresence     present;
    present.collect(*context.instructions);
    while (rounds < maxRounds)
    {
        ++rounds;
        stopped = runGraphRewrites(context, present);
        if (!stopped)
            break;
        chainChange = true;
        present.collect(*context.instructions);
    }
    if (context.optimizerStats)
        context.optimizerStats->observeBudget("post-ra-peephole-rounds", rounds, maxRounds, stopped, stopped && context.builder ? std::string_view{context.builder->printSymbolName()} : std::string_view{});
    if (chainChange)
        context.passChanged = true;

    // Reuse the analysis and rewrite storage on this worker. All facts and
    // claims below belong to one pass run and must be reset before its scan.
    thread_local Context ctx;
    ctx.claimed.clear();
    ctx.actions.clear();
    ctx.instructionIndex      = 0;
    ctx.physicalLivenessReady = false;
    ctx.upperHalfReady        = false;
    ctx.upperHalfValid        = false;
    ctx.lastFlagsDeadRef      = MicroInstrRef::invalid();

    const CallConv& conv = CallConv::get(context.callConvKind);
    ctx.passContext      = &context;
    ctx.storage          = context.instructions;
    ctx.operands         = context.operands;
    ctx.encoder          = context.encoder;
    ctx.builder          = context.builder;
    ctx.stackPointer     = conv.stackPointer;
    ctx.framePointer     = conv.framePointer;
    ctx.localStackBase   = context.debugStackBasePhysReg;
    ctx.floatReturn      = conv.floatReturn;
    ctx.allowForwarding  = context.isFirstOptimizationSweep;

    eraseRedundantUpperHalfClears(ctx);
    if (present.hasAll({MicroInstrOpcode::LoadRegMem, MicroInstrOpcode::CmpAmcImm, MicroInstrOpcode::JumpCond}))
        forwardPrivateFrameReloads(ctx);
    runPerInstructionPatterns(ctx);
    optimizeFloatInstructions(ctx);
    // Memory operands must not take register products away from contraction
    // or prevent a result copy from selecting the producer's destination.
    foldFloatMemoryOperands(ctx);
    // A removed lifetime-ending clear must not hide a memory fold in this sweep.
    if (present.hasAll({MicroInstrOpcode::ClearReg}) || present.hasAll({MicroInstrOpcode::VecShuffleRegRegImm}))
        optimizeFloatInstructions(ctx, true);
    // Last, so the width analysis sees every rewrite this sweep claimed.
    rewriteUnobservedPartialWrites(ctx);

    if (ctx.actions.empty())
        return Result::Continue;

    for (const Action& action : ctx.actions)
        MicroPeephole::applyAction(ctx, action);

    context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();

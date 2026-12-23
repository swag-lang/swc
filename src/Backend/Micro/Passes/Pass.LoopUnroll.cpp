#include "pch.h"
#include "Backend/Micro/Passes/Pass.LoopUnroll.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroMatch.h"
#include "Backend/Micro/MicroOperands.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroRelocation.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.LoopUnroll.Internal.h"
#include <set>

// Full unrolling of small counted loops, pre-RA.
//
// The recognized shape is what the code generator emits for a counted `for`:
//
//     LoadRegImm/ClearReg  %i, C          ; straight-line preheader
//   H:                                    ; single back-edge target
//     ...body (may branch internally or exit forward)...
//     OpBinaryRegImm add   %i, step
//     CmpRegImm            %i, N
//     JumpCond   l/b, H
//
// With C, step and N constant the trip count is exact, so the loop becomes
// `trips` copies of the body laid end to end. The counter is not carried
// between copies: each copy k reads its own fresh register materialized as
// the constant C + k*step, and the original counter is re-materialized once
// after the last copy for any post-loop reader. Handing every copy a
// constant counter is what lets the rest of the pre-RA loop finish the job -
// constant folding collapses the per-copy extends, and the constant-index
// fold turns every `[base + i*scale]` into a direct displacement. A pointer
// the body steps in place is handed out the same way, one address operation
// per copy, and a loop over a constant-length slice - a countdown tested at
// the top - is first rewritten into the counted shape.
//
// Cloned instructions keep their relocations: any table the body reads
// through a materialized address is re-attached to each copy. Labels inside
// the body are duplicated with fresh ids per copy, so internal control flow
// (a `continue`, an `if`) lands in the right copy; jumps that leave the loop
// forward keep their external target untouched.
//
// A nest unrolls from the outside in. An inner counted loop whose start is
// the outer counter plus a constant - `for j in i + 1 until N` - has no
// constant trip count of its own, but each copy of the outer body hands it
// one: the sweep after the outer unroll folds the start, drops the zero-trip
// guard that tested it, and the inner loop is then an ordinary candidate.

SWC_BEGIN_NAMESPACE();

namespace
{
    // Resolve the configured unroll budgets at each entry point. Proof bounds stay
    // compiler-owned; table and nested-loop exceptions retain independent growth budgets.
    struct LabelInfo
    {
        uint32_t ordinal   = std::numeric_limits<uint32_t>::max();
        uint32_t firstJump = std::numeric_limits<uint32_t>::max();
        uint32_t lastJump  = std::numeric_limits<uint32_t>::max();
    };

    // Every label of the function, by id. The layout is rebuilt at every run and after every
    // unroll, and a node-based map allocated one node per label each time. Label ids are 32-bit
    // builder indices; a wider one sits the function out before reaching the table.
    using LabelTable = FlatKeyMap<LabelInfo>;

    class RelocationsBySlot
    {
        struct Group
        {
            SmallVector<MicroRelocation, 2> relocations;
        };

    public:
        void append(const uint32_t slot, const MicroRelocation& relocation)
        {
            uint32_t* index = indices_.find(slot);
            if (!index)
            {
                const uint32_t newIndex = static_cast<uint32_t>(groups_.size());
                groups_.emplace_back();
                indices_.getOrInsert(slot) = newIndex;
                index                      = indices_.find(slot);
            }
            groups_[*index].relocations.push_back(relocation);
        }

        bool contains(const uint32_t slot) const noexcept { return indices_.find(slot) != nullptr; }

        const SmallVector<MicroRelocation, 2>* find(const uint32_t slot) const noexcept
        {
            const uint32_t* index = indices_.find(slot);
            return index ? &groups_[*index].relocations : nullptr;
        }

    private:
        FlatKeyMap<uint32_t> indices_;
        std::vector<Group>   groups_;
    };

    constexpr uint64_t K_MAX_LABEL_ID = std::numeric_limits<uint32_t>::max() - 1;

    const LabelInfo* findLabel(const LabelTable& labels, const uint64_t id)
    {
        return id <= K_MAX_LABEL_ID ? labels.find(static_cast<uint32_t>(id)) : nullptr;
    }

    bool defsRegister(const MicroInstr& inst, const MicroOperandStorage& operands, const Encoder* encoder, const MicroReg reg)
    {
        SWC_ASSERT(reg.isVirtualInt());
        return MicroPassHelpers::regTouch(inst, operands, reg, encoder).def;
    }

    // Whether an instruction outside the loop from 'header' to 'jump' reads one of 'regs'.
    bool readsOutsideLoop(const MicroPassContext& context, const std::vector<MicroInstrRef>& order, const uint32_t header, const uint32_t jump, const std::span<const MicroReg> regs)
    {
        for (uint32_t i = 0; !regs.empty() && i < order.size(); ++i)
        {
            if (i > header && i <= jump)
                continue;
            const auto uses = context.instructions->ptr(order[i])->collectUseDef(*context.operands, context.encoder).uses;
            if (std::ranges::any_of(regs, [&](const MicroReg reg) { return std::ranges::contains(uses, reg); }))
                return true;
        }
        return false;
    }

    // The 64-bit constant the counter holds on entry to the loop, or false when it is not known.
    bool constantStart(const MicroPassContext& context, const std::vector<MicroInstrRef>& order, const uint32_t header, const MicroReg counter, uint64_t& outValue)
    {
        const auto& storage  = *context.instructions;
        const auto& operands = *context.operands;
        const auto  limits   = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll);
        for (uint32_t back = 1; back <= limits.initializerLookback && back <= header; ++back)
        {
            const MicroInstr* inst = storage.ptr(order[header - back]);
            if (!inst || inst->op == MicroInstrOpcode::Label)
                return false;
            if (!defsRegister(*inst, operands, context.encoder, counter))
                continue;

            const auto* definition = inst->ops(operands);
            if (!definition || definition[1].opBits != MicroOpBits::B64)
                return false;
            if (inst->op == MicroInstrOpcode::ClearReg)
            {
                outValue = 0;
                return true;
            }
            if (inst->op != MicroInstrOpcode::LoadRegImm || definition[2].hasWideImmediateValue())
                return false;
            outValue = definition[2].valueU64;
            return true;
        }

        return false;
    }

    bool startsAtZero(const MicroPassContext& context, const std::vector<MicroInstrRef>& order, const uint32_t header, const MicroReg counter)
    {
        uint64_t start = 0;
        return constantStart(context, order, header, counter, start) && !start;
    }

    // Whether the jump a compare of the two values feeds is taken.
    bool evaluateCompare(bool& outTaken, const MicroCond cond, const int64_t lhs, const int64_t rhs)
    {
        const uint64_t ulhs = static_cast<uint64_t>(lhs);
        const uint64_t urhs = static_cast<uint64_t>(rhs);
        switch (cond)
        {
            case MicroCond::Equal:
            case MicroCond::Zero:
                outTaken = lhs == rhs;
                return true;
            case MicroCond::NotEqual:
            case MicroCond::NotZero:
                outTaken = lhs != rhs;
                return true;
            case MicroCond::Less:
                outTaken = lhs < rhs;
                return true;
            case MicroCond::LessOrEqual:
                outTaken = lhs <= rhs;
                return true;
            case MicroCond::Greater:
                outTaken = lhs > rhs;
                return true;
            case MicroCond::GreaterOrEqual:
                outTaken = lhs >= rhs;
                return true;
            case MicroCond::Below:
                outTaken = ulhs < urhs;
                return true;
            case MicroCond::BelowOrEqual:
            case MicroCond::NotAbove:
                outTaken = ulhs <= urhs;
                return true;
            case MicroCond::Above:
                outTaken = ulhs > urhs;
                return true;
            case MicroCond::AboveOrEqual:
                outTaken = ulhs >= urhs;
                return true;
            default:
                return false;
        }
    }

    // A loop that tests its counter against a constant at the top and steps it
    // at the bottom, the shape of `for var j = start; j < N; j += k`:
    //
    //   H:
    //     CmpRegImm       %j, N
    //     JumpCond        ae/ge, X
    //     ...straight-line body...
    //     OpBinaryRegImm  add %j, k          ; or: LoadAddrRegMem %t, [%j + k]
    //                                        ;     LoadRegReg     %j, %t
    //                                        ; the address may sit ahead of the body,
    //                                        ; which then reads the next counter too
    //     JumpCond        always, H
    //   X:
    //
    // The header is entered from above and from the back edge alone, and the
    // exit only from the top test. With `allowNest`, the body may also hold
    // conditional jumps and labels, which the caller must account for. With
    // `allowRegisterBound`, the test may read a register the body leaves alone.
    struct TopTestedLoop
    {
        uint32_t bodyBegin = 0;
        uint32_t stepBegin = 0;
        MicroReg counter   = MicroReg::invalid();
        MicroReg temporary = MicroReg::invalid(); // %t, when its address is part of the step
        uint64_t step      = 0;
        uint64_t bound     = 0;
        MicroReg boundReg  = MicroReg::invalid(); // the bound, when it is not a constant
        bool     copyOnly  = false; // the step is the copy of a %t computed ahead of the body
        bool     nested    = false; // the body holds control flow
    };

    bool matchTopTestedLoop(TopTestedLoop& out, const MicroStorage& storage, const MicroOperandStorage& operands, const Encoder* encoder, const std::vector<MicroInstrRef>& order, const LabelTable& labels, uint32_t h, uint32_t latch, const bool allowNest = false, const bool allowRegisterBound = false)
    {
        if (h + 4 > latch || latch + 1 >= order.size())
            return false;
        const MicroInstr* cmp  = storage.ptr(order[h + 1]);
        const MicroInstr* exit = storage.ptr(order[h + 2]);
        const MicroInstr* jump = storage.ptr(order[latch]);
        const MicroInstr* tail = storage.ptr(order[latch + 1]);
        if (!cmp || !exit || !jump || !tail || exit->op != MicroInstrOpcode::JumpCond ||
            jump->op != MicroInstrOpcode::JumpCond || tail->op != MicroInstrOpcode::Label)
            return false;
        const MicroInstrOperand* cmpOps  = cmp->ops(operands);
        const MicroInstrOperand* exitOps = exit->ops(operands);
        const MicroInstrOperand* jumpOps = jump->ops(operands);
        const MicroInstrOperand* tailOps = tail->ops(operands);
        const bool               regBound = allowRegisterBound && cmp->op == MicroInstrOpcode::CmpRegReg;
        if (!regBound && cmp->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const MicroReg    counter  = cmpOps[0].reg;
        const MicroReg    boundReg = regBound ? cmpOps[1].reg : MicroReg::invalid();
        const MicroOpBits bits     = cmpOps[regBound ? 2 : 1].opBits;
        if (!counter.isVirtualInt() || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
            return false;
        if (regBound ? !boundReg.isVirtualInt() || boundReg == counter : cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_BOUND)
            return false;
        if ((exitOps[0].cpuCond != MicroCond::AboveOrEqual && exitOps[0].cpuCond != MicroCond::GreaterOrEqual) ||
            exitOps[2].valueU64 != tailOps[0].valueU64 || jumpOps[0].cpuCond != MicroCond::Unconditional)
            return false;
        const LabelInfo* header    = findLabel(labels, jumpOps[2].valueU64);
        const LabelInfo* exitLabel = findLabel(labels, tailOps[0].valueU64);
        if (!header || header->ordinal != h || header->firstJump != latch || header->lastJump != latch ||
            !exitLabel || exitLabel->firstJump != h + 2 || exitLabel->lastJump != h + 2)
            return false;

        // The step: an in-place add, or an address computation copied back.
        uint32_t                 stepBegin = latch - 1;
        MicroReg                 temporary = MicroReg::invalid();
        uint64_t                 step      = 0;
        bool                     copyOnly  = false;
        const MicroInstr*        last      = storage.ptr(order[latch - 1]);
        const MicroInstrOperand* lastOps   = last ? last->ops(operands) : nullptr;
        if (!lastOps)
            return false;
        if (last->op == MicroInstrOpcode::OpBinaryRegImm)
        {
            if (lastOps[0].reg != counter || lastOps[1].opBits != bits || lastOps[2].microOp != MicroOp::Add || lastOps[3].hasWideImmediateValue())
                return false;
            step = lastOps[3].valueU64;
        }
        else if (last->op == MicroInstrOpcode::LoadRegReg && latch >= h + 5)
        {
            const auto stepsCounter = [&](const MicroInstr* address) {
                const MicroInstrOperand* addressOps = address && address->op == MicroInstrOpcode::LoadAddrRegMem ? address->ops(operands) : nullptr;
                if (!addressOps || addressOps[0].reg != lastOps[1].reg || addressOps[1].reg != counter || addressOps[2].opBits != bits || addressOps[3].hasWideImmediateValue())
                    return false;
                step = addressOps[3].valueU64;
                return true;
            };
            if (lastOps[0].reg != counter || lastOps[1].reg == counter)
                return false;
            if (lastOps[2].opBits == bits && stepsCounter(storage.ptr(order[latch - 2])))
            {
                temporary = lastOps[1].reg;
                stepBegin = latch - 2;
            }
            else
            {
                // The next counter computed once, before any control flow of the body, still
                // stands at the latch: the scan below keeps the counter unchanged until there.
                if (lastOps[2].opBits != bits && lastOps[2].opBits != MicroOpBits::B64)
                    return false;
                uint32_t defOrdinal = 0;
                bool     straight   = true;
                for (uint32_t b = h + 3; b < stepBegin; ++b)
                {
                    const MicroInstr* body = storage.ptr(order[b]);
                    if (!body)
                        return false;
                    straight &= !MicroPassHelpers::endsStraightLine(*body);
                    if (!defsRegister(*body, operands, encoder, lastOps[1].reg))
                        continue;
                    if (defOrdinal || !straight || !stepsCounter(body))
                        return false;
                    defOrdinal = b;
                }
                if (!defOrdinal)
                    return false;
                copyOnly = true;
            }
        }
        else
            return false;
        if (step < 1 || step > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_STEP)
            return false;

        bool nested = false;
        for (uint32_t b = h + 3; b < stepBegin; ++b)
        {
            const MicroInstr* body = storage.ptr(order[b]);
            if (!body)
                return false;
            const bool control = body->op == MicroInstrOpcode::Label || body->op == MicroInstrOpcode::JumpCond;
            nested |= control;
            if (control ? !allowNest : MicroPassHelpers::transfersControl(*body))
                return false;
            if (defsRegister(*body, operands, encoder, counter) || (regBound && defsRegister(*body, operands, encoder, boundReg)) ||
                (temporary.isValid() && defsRegister(*body, operands, encoder, temporary)))
                return false;
        }

        out = TopTestedLoop{.bodyBegin = h + 3, .stepBegin = stepBegin, .counter = counter, .temporary = temporary, .step = step, .bound = regBound ? 0 : cmpOps[2].valueU64, .boundReg = boundReg, .copyOnly = copyOnly, .nested = nested};
        return true;
    }

    // A counted loop: its body, from the instruction after the header to the
    // one before the latch, and what decides how often the latch jumps.
    struct CountedLoop
    {
        uint32_t bodyBegin = 0;
        uint32_t bodyEnd   = 0;
        MicroReg counter   = MicroReg::invalid();
        uint64_t initValue = 0;
        uint64_t step      = 0;
        uint64_t trips     = 0;
    };

    // The size of a nest once the outer loop and then every inner loop are
    // unrolled. The body qualifies when its only control flow is inner counted
    // loops that start at the outer counter plus a constant, and the guards
    // that compare such a value with a constant: each copy of the outer body
    // then knows every trip count and every guard's outcome. An inner loop
    // must also pass the limits it will meet as an ordinary candidate, or the
    // outer unroll would only multiply loops.
    bool flattenedNestSize(uint64_t& outTotal, const MicroPassContext& context, const MicroStorage& storage, const MicroOperandStorage& operands, const std::vector<MicroInstrRef>& order, const LabelTable& labels, const CountedLoop& outer)
    {
        // This estimator evaluates derived offsets in signed host arithmetic.
        // Large counters can still unroll under the ordinary growth budgets.
        if (outer.initValue > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_BOUND ||
            outer.trips > (MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_BOUND - outer.initValue) / outer.step)
            return false;
        const auto limits = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll);
        struct InnerLoop
        {
            uint32_t jump       = 0;
            uint32_t compare    = 0;
            uint32_t bodyCount  = 0;
            uint64_t step       = 0;
            uint64_t bound      = 0;
            int64_t  initOffset = 0;
            bool     topTested  = false;
        };
        struct Guard
        {
            uint32_t  target = 0;
            MicroCond cond   = MicroCond::Equal;
            int64_t   offset = 0;
            int64_t   value  = 0;
        };
        struct OffsetValue
        {
            int64_t offset = 0;
            bool    valid  = false;
        };
        FlatKeyMap<InnerLoop>   innerByHeader;
        FlatKeyMap<Guard>       guardByJump;
        FlatKeyMap<OffsetValue> offsets;
        offsets.emplace(outer.counter.packed, OffsetValue{.offset = 0, .valid = true});

        const auto labelOrdinal = [&](const uint64_t id) {
            const LabelInfo* info = findLabel(labels, id);
            return info ? info->ordinal : std::numeric_limits<uint32_t>::max();
        };

        // Inner latches first: the walk below meets a header before its latch.
        for (uint32_t o = outer.bodyBegin; o < outer.bodyEnd; ++o)
        {
            const MicroInstr*        inst = storage.ptr(order[o]);
            const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!MicroMatch::isInstruction(inst, ops, MicroInstrOpcode::JumpCond) ||
                inst->numOperands < 3)
                continue;
            const uint32_t target = labelOrdinal(ops[2].valueU64);
            if (target >= o)
                continue;
            if (target < outer.bodyBegin || o < target + 4)
                return false;

            if (ops[0].cpuCond == MicroCond::Unconditional)
            {
                TopTestedLoop loop;
                if (!matchTopTestedLoop(loop, storage, operands, context.encoder, order, labels, target, o))
                    return false;
                innerByHeader.emplace(target, InnerLoop{.jump = o, .compare = target + 1, .bodyCount = loop.stepBegin - loop.bodyBegin, .step = loop.step, .bound = loop.bound, .topTested = true});
                continue;
            }

            const MicroInstr*        cmp    = storage.ptr(order[o - 1]);
            const MicroInstr*        add    = storage.ptr(order[o - 2]);
            const MicroInstrOperand* cmpOps = cmp ? cmp->ops(operands) : nullptr;
            const MicroInstrOperand* addOps = add ? add->ops(operands) : nullptr;
            if (!cmpOps || !addOps || cmp->op != MicroInstrOpcode::CmpRegImm || add->op != MicroInstrOpcode::OpBinaryRegImm ||
                (ops[0].cpuCond != MicroCond::Less && ops[0].cpuCond != MicroCond::Below) ||
                addOps[2].microOp != MicroOp::Add || addOps[0].reg != cmpOps[0].reg || !cmpOps[0].reg.isVirtualInt() ||
                cmpOps[2].hasWideImmediateValue() || addOps[3].hasWideImmediateValue() ||
                addOps[3].valueU64 < 1 || addOps[3].valueU64 > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_STEP || cmpOps[2].valueU64 > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_BOUND)
                return false;
            const LabelInfo& header = *findLabel(labels, ops[2].valueU64);
            if (header.firstJump != o || header.lastJump != o)
                return false;

            // A straight-line inner body: the ordinary unroll then renames its temporaries.
            for (uint32_t b = target + 1; b + 2 < o; ++b)
            {
                const MicroInstr* body = storage.ptr(order[b]);
                if (!body || body->op == MicroInstrOpcode::Label)
                    return false;
                const MicroInstrDef& info = MicroInstr::info(body->op);
                if (info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    return false;
            }
            innerByHeader.emplace(target, InnerLoop{.jump = o, .compare = o - 1, .bodyCount = o - 2 - (target + 1), .step = addOps[3].valueU64, .bound = cmpOps[2].valueU64});
        }
        if (innerByHeader.empty())
            return false;

        // One walk in layout order: which registers hold the outer counter
        // plus a constant, where each inner counter starts, what each guard tests.
        for (uint32_t o = outer.bodyBegin; o < outer.bodyEnd; ++o)
        {
            const MicroInstr*        inst = storage.ptr(order[o]);
            const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!inst)
                return false;

            if (inst->op == MicroInstrOpcode::Label)
            {
                const auto innerIt = innerByHeader.find(o);
                if (!innerIt)
                    continue;
                const MicroInstrOperand* cmpOps = storage.ptr(order[innerIt->compare])->ops(operands);
                const OffsetValue*       offset = offsets.find(cmpOps[0].reg.packed);
                if (!offset || !offset->valid)
                    return false;
                innerIt->initOffset = offset->offset;
                continue;
            }

            if (inst->op == MicroInstrOpcode::JumpCond)
            {
                if (!ops || inst->numOperands < 3)
                    return false;
                const uint32_t target = labelOrdinal(ops[2].valueU64);
                if (target < o)
                    continue;
                const MicroInstr*        cmp    = storage.ptr(order[o - 1]);
                const MicroInstrOperand* cmpOps = cmp ? cmp->ops(operands) : nullptr;
                if (target >= outer.bodyEnd || !cmpOps || cmp->op != MicroInstrOpcode::CmpRegImm || cmpOps[2].hasWideImmediateValue())
                    return false;
                const OffsetValue* offset = offsets.find(cmpOps[0].reg.packed);
                bool               probe  = false;
                if (!offset || !offset->valid || !evaluateCompare(probe, ops[0].cpuCond, 0, 0))
                    return false;
                guardByJump.emplace(o, Guard{.target = target, .cond = ops[0].cpuCond, .offset = offset->offset, .value = static_cast<int64_t>(cmpOps[2].valueU64)});
                continue;
            }

            if (!ops)
                continue;
            std::optional<std::pair<MicroReg, int64_t>> derived;
            switch (inst->op)
            {
                case MicroInstrOpcode::LoadRegReg:
                case MicroInstrOpcode::LoadSignedExtRegReg:
                case MicroInstrOpcode::LoadZeroExtRegReg:
                    if (const OffsetValue* source = offsets.find(ops[1].reg.packed); source && source->valid)
                        derived.emplace(ops[0].reg, source->offset);
                    break;
                case MicroInstrOpcode::LoadAddrRegMem:
                    if (const OffsetValue* source = offsets.find(ops[1].reg.packed); source && source->valid && ops[3].valueU64 <= MicroOptimizationLimits::LoopUnroll::K_MAX_DERIVED_OFFSET)
                        derived.emplace(ops[0].reg, source->offset + static_cast<int64_t>(ops[3].valueU64));
                    break;
                default:
                    break;
            }

            const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
            for (const MicroReg def : useDef.defs)
                if (OffsetValue* state = offsets.find(def.packed))
                    state->valid = false;
            if (derived && derived->first.isVirtualInt())
                offsets.getOrInsert(derived->first.packed) = OffsetValue{.offset = derived->second, .valid = true};
        }

        // Replay every copy of the outer body with its counter value.
        uint64_t total = 0;
        for (uint64_t k = 0; k < outer.trips; ++k)
        {
            const int64_t outerValue = static_cast<int64_t>(outer.initValue + k * outer.step);
            for (uint32_t o = outer.bodyBegin; o < outer.bodyEnd;)
            {
                if (const Guard* guardIt = guardByJump.find(o))
                {
                    bool taken = false;
                    evaluateCompare(taken, guardIt->cond, outerValue + guardIt->offset, guardIt->value);
                    o = taken ? guardIt->target : o + 1;
                    continue;
                }

                const auto innerIt = innerByHeader.find(o);
                if (!innerIt)
                {
                    ++total;
                    ++o;
                    continue;
                }

                const InnerLoop& inner     = *innerIt;
                const int64_t    start     = outerValue + inner.initOffset;
                const uint64_t   bodyCount = inner.bodyCount;
                // A loop tested at the top runs no trip from its bound on: only the test remains.
                if (inner.topTested && start >= 0 && static_cast<uint64_t>(start) >= inner.bound)
                {
                    total += 2;
                    o = inner.jump + 1;
                    continue;
                }
                if (start < 0 || static_cast<uint64_t>(start) >= inner.bound || (inner.bound - static_cast<uint64_t>(start)) % inner.step != 0)
                    return false;
                const uint64_t innerTrips = (inner.bound - static_cast<uint64_t>(start)) / inner.step;
                if (!bodyCount || bodyCount > limits.maxOrdinaryBodyInstructions || innerTrips > limits.maxTrips || bodyCount * innerTrips > limits.maxOrdinaryTotalInstructions)
                    return false;
                total += bodyCount * innerTrips;
                o = inner.jump + 1;
            }
        }

        outTotal = total;
        return true;
    }

    // Inserts the instructions of a rewritten loop, all in front of one instruction. The reference is
    // followed: a pass that moves its insertion point moves the emitter with it.
    struct LoopEmitter
    {
        MicroStorage&        storage;
        MicroOperandStorage& operands;
        const MicroInstrRef& before;

        MicroInstrRef emit(MicroInstrOpcode opcode, std::span<const MicroInstrOperand> args) const
        {
            return storage.insertDerivedBefore(operands, before, opcode, args);
        }

        void jump(MicroCond condition, uint64_t labelId) const
        {
            const auto args = MicroOperands::jump(condition, MicroOpBits::B32, labelId);
            emit(MicroInstrOpcode::JumpCond, args);
        }

        void label(uint64_t labelId) const
        {
            const auto args = MicroOperands::value(labelId);
            emit(MicroInstrOpcode::Label, args);
        }

        void binaryImm(MicroReg reg, MicroOp operation, uint64_t value) const
        {
            const auto args = MicroOperands::regOpImm(reg, MicroOpBits::B64, operation, ApInt(value, 64));
            emit(MicroInstrOpcode::OpBinaryRegImm, args);
        }

        void compareImm(MicroReg reg, uint64_t value) const
        {
            const auto args = MicroOperands::regImm(reg, MicroOpBits::B64, ApInt(value, 64));
            emit(MicroInstrOpcode::CmpRegImm, args);
        }
    };

    // Reads the instructions after the header. Refuses one without operands or with a relocation.
    bool readLoopBody(std::span<MicroInstrOpcode> outOps, std::span<const MicroInstrOperand*> outOperands, const MicroStorage& storage, const MicroOperandStorage& operands, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, uint32_t header)
    {
        for (uint32_t i = 0; i < outOps.size(); ++i)
        {
            const MicroInstrRef ref  = order[header + 1 + i];
            const MicroInstr*   inst = storage.ptr(ref);
            if (!inst || relocsBySlot.contains(ref.get()))
                return false;
            outOps[i]      = inst->op;
            outOperands[i] = inst->ops(operands);
            if (!outOperands[i])
                return false;
        }

        return true;
    }

    // A counted XOR checksum over 32-bit words can process four consecutive
    // words at once. The add wraps at 32 bits before each word is XORed into
    // the 64-bit accumulator, so the four packed lanes have identical values.
    bool vectorizeIndexedXorLoop(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder& builder, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, const uint32_t headerOrdinal, const uint32_t jumpOrdinal)
    {
        const auto limits = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll);
        if (jumpOrdinal != headerOrdinal + 7 || jumpOrdinal + 1 >= order.size())
            return false;

        std::array<MicroInstrOpcode, 7>         ops;
        std::array<const MicroInstrOperand*, 7> args;
        if (!readLoopBody(ops, args, storage, operands, order, relocsBySlot, headerOrdinal) ||
            ops[0] != MicroInstrOpcode::LoadAmcRegMem || ops[1] != MicroInstrOpcode::LoadRegReg ||
            ops[2] != MicroInstrOpcode::OpBinaryRegReg || ops[3] != MicroInstrOpcode::OpBinaryRegReg ||
            ops[4] != MicroInstrOpcode::OpBinaryRegImm || ops[5] != MicroInstrOpcode::CmpRegImm)
            return false;

        const auto [loadOps, copyOps, sumOps, foldOps, stepOps, cmpOps, jumpOps] = args;
        if (loadOps[3].opBits != MicroOpBits::B32 || loadOps[4].opBits != MicroOpBits::B64 ||
            loadOps[5].valueU64 != 4 || loadOps[6].hasWideImmediateValue() || loadOps[6].valueU64 != 0 ||
            copyOps[2].opBits != MicroOpBits::B64 || copyOps[1].reg != loadOps[0].reg ||
            sumOps[0].reg != copyOps[0].reg || sumOps[1].reg != loadOps[2].reg ||
            sumOps[2].opBits != MicroOpBits::B32 || sumOps[3].microOp != MicroOp::Add ||
            foldOps[1].reg != copyOps[0].reg || foldOps[2].opBits != MicroOpBits::B64 || foldOps[3].microOp != MicroOp::Xor ||
            stepOps[0].reg != loadOps[2].reg || stepOps[1].opBits != MicroOpBits::B64 ||
            stepOps[2].microOp != MicroOp::Add || stepOps[3].hasWideImmediateValue() || stepOps[3].valueU64 != 1 ||
            cmpOps[0].reg != loadOps[2].reg || cmpOps[1].opBits != MicroOpBits::B64 ||
            cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 < 64 ||
            cmpOps[2].valueU64 > UINT32_MAX ||
            jumpOps[0].cpuCond != MicroCond::Below)
            return false;

        const MicroReg base    = loadOps[1].reg;
        const MicroReg counter = loadOps[2].reg;
        const MicroReg loaded  = loadOps[0].reg;
        const MicroReg value   = copyOps[0].reg;
        const MicroReg accum   = foldOps[0].reg;
        if (!base.isVirtualInt() || !counter.isVirtualInt() || !loaded.isVirtualInt() ||
            !value.isVirtualInt() || !accum.isVirtualInt() ||
            base == counter || base == loaded || base == value || base == accum ||
            counter == loaded || counter == value || counter == accum ||
            loaded == value || loaded == accum || value == accum)
            return false;

        bool haveZeroInit = false;
        for (uint32_t back = 1; back <= limits.initializerLookback && back <= headerOrdinal; ++back)
        {
            const MicroInstr* inst = storage.ptr(order[headerOrdinal - back]);
            if (!inst || inst->op == MicroInstrOpcode::Label)
                break;
            if (!defsRegister(*inst, operands, context.encoder, counter))
                continue;
            const auto* ops = inst->ops(operands);
            haveZeroInit    = inst->op == MicroInstrOpcode::ClearReg || (inst->op == MicroInstrOpcode::LoadRegImm && ops && ops[1].opBits == MicroOpBits::B64 && !ops[2].hasWideImmediateValue() && ops[2].valueU64 == 0);
            break;
        }
        if (!haveZeroInit)
            return false;

        // The scalar temporaries disappear with the body. Neither may have a
        // reader outside it, including a reader after the loop.
        for (uint32_t o = 0; o < order.size(); ++o)
        {
            if (o >= headerOrdinal + 1 && o <= headerOrdinal + 4)
                continue;
            const MicroInstr* inst = storage.ptr(order[o]);
            if (!inst)
                return false;
            const auto& uses = inst->collectUseDef(operands, context.encoder).uses;
            if (std::ranges::find(uses, loaded) != uses.end() || std::ranges::find(uses, value) != uses.end())
                return false;
        }

        // Two independent packed accumulators shorten the XOR dependency chain
        // for larger reductions; the scalar loop below handles any remainder.
        const uint64_t bound       = cmpOps[2].valueU64;
        const bool     twoVectors  = bound >= 128;
        const uint64_t vectorWidth = twoVectors ? 8 : 4;
        const bool     hasTail     = bound % vectorWidth != 0;
        uint32_t       nextInt     = 0;
        uint32_t       nextFloat   = 0;
        MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
        if (nextInt > MicroReg::K_MAX_INDEX - 3 || nextFloat > MicroReg::K_MAX_INDEX - (twoVectors ? 6u : 4u))
            return false;
        const MicroReg                                                                 scalar        = MicroReg::virtualIntReg(nextInt++);
        const MicroReg                                                                 ptr           = MicroReg::virtualIntReg(nextInt++);
        const MicroReg                                                                 lane          = MicroReg::virtualIntReg(nextInt);
        const MicroReg                                                                 index         = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg                                                                 stride        = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg                                                                 packed        = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg                                                                 temp          = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg                                                                 upperIndex    = twoVectors ? MicroReg::virtualFloatReg(nextFloat++) : MicroReg::invalid();
        const MicroReg                                                                 upperAccum    = twoVectors ? MicroReg::virtualFloatReg(nextFloat) : MicroReg::invalid();
        const MicroInstrRef                                                            headerRef     = order[headerOrdinal];
        const MicroInstrRef                                                            bodyRef       = order[headerOrdinal + 1];
        const MicroInstrRef                                                            afterRef      = order[jumpOrdinal + 1];
        auto                                                                           scalarCmp     = MicroOperands::with<3>(cmpOps);
        const auto                                                                     scalarStep    = MicroOperands::with<4>(stepOps);
        const MicroInstrOperand                                                        jumpBits      = jumpOps[1];
        SmallVector<std::pair<MicroInstrOpcode, SmallVector<MicroInstrOperand, 8>>, 6> scalarBody;
        if (hasTail)
        {
            for (uint32_t ordinal = headerOrdinal + 1; ordinal < headerOrdinal + 5; ++ordinal)
            {
                const MicroInstr*                 inst = storage.ptr(order[ordinal]);
                SmallVector<MicroInstrOperand, 8> cloned;
                cloned.append(inst->ops(operands), inst->numOperands);
                scalarBody.emplace_back(inst->op, std::move(cloned));
            }
        }
        const uint64_t    groupId       = builder.createLabel().get();
        const uint64_t    tailId        = hasTail ? builder.createLabel().get() : 0;
        const uint64_t    doneId        = hasTail ? builder.createLabel().get() : 0;
        const auto        vectorStep    = MicroOperands::with<4>(stepOps, 3, ApInt(twoVectors ? 8 : 4, 64));
        const auto insert = [&](MicroInstrRef before, MicroInstrOpcode op, std::span<const MicroInstrOperand> args) {
            storage.insertDerivedBefore(operands, before, op, args);
        };
        const auto emitImmediate = [&](MicroInstrRef before, MicroReg dst, uint32_t imm) {
            const auto args = MicroOperands::regImm(dst, MicroOpBits::B32, ApInt(imm, 32));
            insert(before, MicroInstrOpcode::LoadRegImm, args);
        };
        const auto emitBinary = [&](MicroInstrRef before, MicroReg dst, MicroReg src, MicroOp op, MicroOpBits bits) {
            const auto args = MicroOperands::regRegOp(dst, src, bits, op);
            insert(before, MicroInstrOpcode::OpBinaryRegReg, args);
        };
        const auto emitShuffle = [&](MicroInstrRef before, MicroReg dst, MicroReg src, uint8_t control) {
            const auto args = MicroOperands::regMem(dst, src, MicroOpBits::B128, control);
            insert(before, MicroInstrOpcode::VecShuffleRegRegImm, args);
        };
        const auto emitCopy = [&](MicroInstrRef before, MicroReg dst, MicroReg src, MicroOpBits bits) {
            const auto args = MicroOperands::regReg(dst, src, bits);
            insert(before, MicroInstrOpcode::LoadRegReg, args);
        };

        const auto groupLabel = MicroOperands::value(groupId);
        insert(bodyRef, MicroInstrOpcode::Label, groupLabel);

        auto clear = MicroOperands::reg(index, MicroOpBits::B128);
        insert(headerRef, MicroInstrOpcode::ClearReg, clear);
        for (uint32_t laneIndex = 1; laneIndex < 4; ++laneIndex)
        {
            emitImmediate(headerRef, scalar, laneIndex);
            const auto args = MicroOperands::regRegRegOpImm(index, index, scalar, MicroOpBits::B128, MicroOp::VecInsert32, laneIndex);
            insert(headerRef, MicroInstrOpcode::OpTernaryRegRegRegImm, args);
        }
        emitImmediate(headerRef, scalar, 4);
        emitCopy(headerRef, stride, scalar, MicroOpBits::B32);
        emitShuffle(headerRef, stride, stride, 0);
        if (twoVectors)
        {
            emitCopy(headerRef, upperIndex, index, MicroOpBits::B128);
            emitBinary(headerRef, upperIndex, stride, MicroOp::VecAdd32, MicroOpBits::B128);
            emitImmediate(headerRef, scalar, 8);
            emitCopy(headerRef, stride, scalar, MicroOpBits::B32);
            emitShuffle(headerRef, stride, stride, 0);
        }
        clear[0].reg = packed;
        insert(headerRef, MicroInstrOpcode::ClearReg, clear);
        if (twoVectors)
        {
            clear[0].reg = upperAccum;
            insert(headerRef, MicroInstrOpcode::ClearReg, clear);
        }

        const auto address = MicroOperands::regAmc<8>(ptr, base, counter, MicroOpBits::B64, MicroOpBits::B64, 4, 0);
        insert(bodyRef, MicroInstrOpcode::LoadAddrAmcRegMem, address);
        MicroInstrOperand vecLoad[4] = {};
        vecLoad[0].reg               = temp;
        vecLoad[1].reg               = ptr;
        vecLoad[2].opBits            = MicroOpBits::B128;
        insert(bodyRef, MicroInstrOpcode::LoadVecRegMem, vecLoad);
        emitBinary(bodyRef, temp, index, MicroOp::VecAdd32, MicroOpBits::B128);
        emitBinary(bodyRef, packed, temp, MicroOp::VecXor, MicroOpBits::B128);
        if (twoVectors)
        {
            vecLoad[3].valueU64 = 16;
            insert(bodyRef, MicroInstrOpcode::LoadVecRegMem, vecLoad);
            emitBinary(bodyRef, temp, upperIndex, MicroOp::VecAdd32, MicroOpBits::B128);
            emitBinary(bodyRef, upperAccum, temp, MicroOp::VecXor, MicroOpBits::B128);
            emitBinary(bodyRef, upperIndex, stride, MicroOp::VecAdd32, MicroOpBits::B128);
        }
        emitBinary(bodyRef, index, stride, MicroOp::VecAdd32, MicroOpBits::B128);

        insert(order[headerOrdinal + 5], MicroInstrOpcode::OpBinaryRegImm, vectorStep);
        MicroInstrOperand* groupCmpOps = storage.ptr(order[headerOrdinal + 6])->ops(operands);
        groupCmpOps[2].setImmediateValue(ApInt(bound - vectorWidth + 1, 64));
        MicroInstrOperand* groupJumpOps = storage.ptr(order[jumpOrdinal])->ops(operands);
        groupJumpOps[2].valueU64        = groupId;
        for (uint32_t o = headerOrdinal + 1; o <= headerOrdinal + 5; ++o)
            storage.erase(order[o]);

        if (hasTail)
        {
            // The vector loop stops before its first incomplete group. Keep the
            // original scalar loop for the remaining one to seven elements.
            const auto tailLabel = MicroOperands::value(tailId);
            insert(afterRef, MicroInstrOpcode::Label, tailLabel);
            const auto tailCmp = MicroOperands::with<3>(scalarCmp);
            insert(afterRef, MicroInstrOpcode::CmpRegImm, tailCmp);
            const auto skipTail = MicroOperands::list(MicroCond::AboveOrEqual, jumpBits, doneId);
            insert(afterRef, MicroInstrOpcode::JumpCond, skipTail);
            for (const auto& [op, args] : scalarBody)
                insert(afterRef, op, args);
            insert(afterRef, MicroInstrOpcode::OpBinaryRegImm, scalarStep);
            insert(afterRef, MicroInstrOpcode::CmpRegImm, scalarCmp);
            const auto tailJump = MicroOperands::list(MicroCond::Below, jumpBits, tailId);
            insert(afterRef, MicroInstrOpcode::JumpCond, tailJump);
            const auto doneLabel = MicroOperands::value(doneId);
            insert(afterRef, MicroInstrOpcode::Label, doneLabel);
        }

        if (twoVectors)
            emitBinary(afterRef, packed, upperAccum, MicroOp::VecXor, MicroOpBits::B128);
        emitShuffle(afterRef, temp, packed, 0x4E);
        emitBinary(afterRef, packed, temp, MicroOp::VecXor, MicroOpBits::B128);
        emitShuffle(afterRef, temp, packed, 0xB1);
        emitBinary(afterRef, packed, temp, MicroOp::VecXor, MicroOpBits::B128);
        emitCopy(afterRef, lane, packed, MicroOpBits::B32);
        emitBinary(afterRef, accum, lane, MicroOp::Xor, MicroOpBits::B64);

        builder.invalidateControlFlowGraph();
        context.passChanged = true;
        return true;
    }

    MicroInstrRef partiallyUnrollIndexedLoop(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder& builder, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, uint32_t headerOrdinal, uint32_t jumpOrdinal, uint64_t headerId);

    struct SignedByteIndex
    {
        MicroReg origin         = MicroReg::invalid();
        MicroReg wrapped        = MicroReg::invalid();
        MicroReg extended       = MicroReg::invalid();
        uint32_t invariantCount = 0;
    };

    // The scalar access uses sign_extend(s32(origin + counter)). Recognize
    // both the arithmetic and the LEA forms of the wrapping low-lane sum.
    std::optional<SignedByteIndex> matchSignedByteIndex(std::span<const MicroInstrOpcode> op, std::span<const MicroInstrOperand* const> ops, MicroReg counter, MicroReg index)
    {
        if (op.size() < 2 || op.back() != MicroInstrOpcode::LoadSignedExtRegReg)
            return std::nullopt;
        const auto* extend = ops.back();
        if (extend[0].reg != index || extend[2].opBits != MicroOpBits::B64 || extend[3].opBits != MicroOpBits::B32)
            return std::nullopt;

        const MicroReg wrapped  = extend[1].reg;
        const size_t   addIndex = op.size() - 2;
        const auto*    add      = ops[addIndex];
        if (add[0].reg != wrapped)
            return std::nullopt;
        if (op[addIndex] == MicroInstrOpcode::LoadAddrAmcRegMem && add[3].opBits == MicroOpBits::B32 &&
            add[5].valueU64 == 1 && add[6].isImmediateZero())
        {
            if (add[2].reg == counter)
                return SignedByteIndex{add[1].reg, wrapped, index, static_cast<uint32_t>(addIndex)};
            if (add[1].reg == counter)
                return SignedByteIndex{add[2].reg, wrapped, index, static_cast<uint32_t>(addIndex)};
        }
        if (addIndex && op[addIndex] == MicroInstrOpcode::OpBinaryRegReg && op[addIndex - 1] == MicroInstrOpcode::LoadRegReg &&
            add[1].reg == counter && add[2].opBits == MicroOpBits::B32 && add[3].microOp == MicroOp::Add)
        {
            const auto* copy = ops[addIndex - 1];
            if (copy[0].reg == wrapped && (copy[2].opBits == MicroOpBits::B32 || copy[2].opBits == MicroOpBits::B64))
                return SignedByteIndex{copy[1].reg, wrapped, index, static_cast<uint32_t>(addIndex - 1)};
        }
        return std::nullopt;
    }

    bool invariantByteAddressPrefix(std::span<const MicroInstrOpcode> op, std::span<const MicroInstrOperand* const> ops, std::span<const MicroReg> bodyRegs, MicroReg base)
    {
        SmallVector<MicroReg, 3> definitions;
        for (uint32_t i = 0; i < op.size(); ++i)
        {
            if (op[i] != MicroInstrOpcode::LoadAddrRegMem && op[i] != MicroInstrOpcode::LoadAddrAmcRegMem)
                return false;
            const MicroReg reg = ops[i][0].reg;
            if (!reg.isVirtualInt() || std::ranges::contains(definitions, reg) || (reg != base && std::ranges::contains(bodyRegs, reg)))
                return false;
            definitions.push_back(reg);
        }

        for (uint32_t i = 0; i < op.size(); ++i)
        {
            const uint32_t inputs = op[i] == MicroInstrOpcode::LoadAddrAmcRegMem ? 2 : 1;
            for (uint32_t operand = 1; operand <= inputs; ++operand)
            {
                const MicroReg reg = ops[i][operand].reg;
                if ((reg != base && std::ranges::contains(bodyRegs, reg)) || std::ranges::contains(definitions.span().subspan(i), reg))
                    return false;
            }
        }
        return true;
    }

    // Packed sums preserve the scalar recurrence modulo the accumulator's width.
    // Keep the original counted loop for small bounds and incomplete groups.
    bool vectorizeIndexedSum(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, uint32_t header, uint32_t jump)
    {
        constexpr uint32_t maxInvariantAddresses = 3;
        constexpr uint32_t maxLength             = 8 + maxInvariantAddresses;
        const uint32_t     length                = jump - header;
        if (!context.builder->backendBuildCfg().vectorize || length < 4 || length > maxLength || jump + 1 >= order.size())
            return false;

        auto&                    storage        = *context.instructions;
        auto&                    operands       = *context.operands;
        auto&                    builder        = *context.builder;
        MicroInstrOpcode         op[maxLength]  = {};
        const MicroInstrOperand* ops[maxLength] = {};
        if (!readLoopBody(std::span(op).first(length), ops, storage, operands, order, relocsBySlot, header))
            return false;

        if (op[length - 3] != MicroInstrOpcode::OpBinaryRegImm || op[length - 2] != MicroInstrOpcode::CmpRegReg || op[length - 1] != MicroInstrOpcode::JumpCond)
            return false;
        const auto*     step          = ops[length - 3];
        const auto*     latch         = ops[length - 2];
        const auto*     backEdge      = ops[length - 1];
        const MicroCond backCondition = backEdge[0].cpuCond;
        const bool      signedAddress = backCondition == MicroCond::Less;
        if (signedAddress ? length < 7 : ((length != 4 && length != 5 && length != 6 && length != 8) || backCondition != MicroCond::Below))
            return false;

        const bool         copiedQword    = !signedAddress && length == 6 && op[1] == MicroInstrOpcode::OpBinaryRegAmcMem;
        const bool         qwords         = (!signedAddress && length == 4) || copiedQword;
        const bool         filtered       = !signedAddress && length == 8;
        const bool         copied         = !signedAddress && length == 6 && !copiedQword;
        const uint32_t     scalarAddIndex = qwords ? static_cast<uint32_t>(copiedQword) : filtered || copied ? 2
                                                                                                             : 1;
        const uint32_t     addIndex       = signedAddress ? length - 4 : scalarAddIndex;
        const uint32_t     loadIndex      = signedAddress ? addIndex - 1 : static_cast<uint32_t>(copiedQword);
        const bool         bytes          = op[loadIndex] == MicroInstrOpcode::LoadZeroExtAmcRegMem;
        const bool         signedDwords   = op[loadIndex] == MicroInstrOpcode::LoadSignedExtAmcRegMem;
        const bool         dwords         = op[loadIndex] == MicroInstrOpcode::LoadAmcRegMem || signedDwords;
        const auto*        load           = ops[loadIndex];
        const auto*        add            = ops[addIndex];
        constexpr uint64_t wideDwordLanes = 8;
        const bool         groupedDwords  = !qwords && !filtered && !signedAddress && dwords &&
                                   !load[6].hasWideImmediateValue() && X64Immediate::canEncodeSigned32(load[6].valueU64) &&
                                   X64Immediate::canEncodeSigned32(load[6].valueU64 + (wideDwordLanes - 2) * sizeof(uint32_t));
        const uint64_t lanes = bytes ? 16 : qwords || groupedDwords ? 8
                                                                    : 4;
        if (qwords)
        {
            // The ordinary scalar memory fold has already merged load and add.
            if (op[loadIndex] != MicroInstrOpcode::OpBinaryRegAmcMem || load[7].microOp != MicroOp::Add ||
                load[3].opBits != MicroOpBits::B64 || load[4].opBits != MicroOpBits::B64 || load[5].valueU64 != sizeof(uint64_t) ||
                load[6].hasWideImmediateValue() || !X64Immediate::canEncodeSigned32(load[6].valueU64) ||
                !X64Immediate::canEncodeSigned32(load[6].valueU64 + (lanes - 2) * sizeof(uint64_t)))
                return false;
        }
        else
        {
            if ((!bytes && (signedAddress || !dwords || (signedDwords && !groupedDwords))) ||
                ((filtered || copied) && op[1] != MicroInstrOpcode::LoadRegReg) ||
                (filtered && (bytes || op[3] != MicroInstrOpcode::CmpRegReg || op[4] != MicroInstrOpcode::LoadCondRegReg)) ||
                op[addIndex] != MicroInstrOpcode::OpBinaryRegReg || add[3].microOp != MicroOp::Add)
                return false;
            const MicroOpBits bits        = add[2].opBits;
            const MicroOpBits loadDstBits = bytes || signedDwords ? bits : MicroOpBits::B32;
            const MicroOpBits loadSrcBits = bytes ? MicroOpBits::B8 : signedDwords ? MicroOpBits::B32
                                                                                   : MicroOpBits::B64;
            const uint64_t    scale       = bytes ? 1 : sizeof(uint32_t);
            if ((bits != MicroOpBits::B64 && (!bytes || bits != MicroOpBits::B32)) ||
                load[3].opBits != loadDstBits || load[4].opBits != loadSrcBits || load[5].valueU64 != scale || load[6].hasWideImmediateValue())
                return false;
        }
        const MicroOpBits sumBits = qwords ? MicroOpBits::B64 : add[2].opBits;

        const MicroReg value   = load[0].reg;
        const MicroReg base    = load[1].reg;
        const MicroReg counter = step[0].reg;
        const MicroReg bound   = latch[1].reg;
        if ((!signedAddress && load[2].reg != counter) || step[1].opBits != MicroOpBits::B64 || step[2].microOp != MicroOp::Add ||
            step[3].hasWideImmediateValue() || step[3].valueU64 != 1 ||
            latch[0].reg != counter || latch[2].opBits != MicroOpBits::B64)
            return false;

        MicroReg                 sum       = add[0].reg;
        MicroReg                 threshold = MicroReg::invalid();
        MicroCond                predicate = MicroCond::Unconditional;
        SmallVector<MicroReg, 3> temporaries;
        if (!qwords || copiedQword)
            temporaries.push_back(value);
        if (copiedQword)
        {
            if (op[0] != MicroInstrOpcode::LoadRegReg || op[2] != MicroInstrOpcode::LoadRegReg)
                return false;
            const auto* intoAdd = ops[0];
            const auto* fromAdd = ops[2];
            if (intoAdd[0].reg != value || fromAdd[1].reg != value || fromAdd[0].reg != intoAdd[1].reg ||
                intoAdd[2].opBits != MicroOpBits::B64 || fromAdd[2].opBits != MicroOpBits::B64)
                return false;
            sum = fromAdd[0].reg;
        }
        else if (filtered)
        {
            const auto* copy         = ops[1];
            const auto* compare      = ops[3];
            const auto* select       = ops[4];
            sum                      = copy[1].reg;
            threshold                = compare[1].reg;
            predicate                = select[2].cpuCond;
            const MicroReg candidate = copy[0].reg;
            if (copy[2].opBits != MicroOpBits::B64 || add[0].reg != candidate || add[1].reg != value ||
                compare[0].reg != value || compare[2].opBits != MicroOpBits::B32 ||
                select[0].reg != sum || select[1].reg != candidate || select[3].opBits != MicroOpBits::B64)
                return false;
            temporaries.push_back(candidate);
        }
        else if (copied)
        {
            const auto* copy = ops[1];
            if (copy[1].reg != value || copy[0].reg != add[1].reg || copy[2].opBits != sumBits)
                return false;
            temporaries.push_back(copy[0].reg);
        }
        else if (!qwords && add[1].reg != value)
        {
            return false;
        }

        std::optional<SignedByteIndex> signedIndex;
        if (signedAddress)
        {
            signedIndex = matchSignedByteIndex(std::span(op).first(loadIndex), std::span(ops).first(loadIndex), counter, load[2].reg);
            if (!signedIndex || signedIndex->invariantCount > maxInvariantAddresses)
                return false;
            temporaries.push_back(signedIndex->wrapped);
            temporaries.push_back(signedIndex->extended);
        }

        SmallVector<MicroReg, 8> registers{base, counter, bound, sum};
        registers.append(temporaries.data(), temporaries.size());
        if (filtered)
            registers.push_back(threshold);
        if (signedIndex)
        {
            for (uint32_t i = 0; i < signedIndex->invariantCount; ++i)
                if (ops[i][0].reg == signedIndex->origin)
                    return false;
            if (!invariantByteAddressPrefix(std::span(op).first(signedIndex->invariantCount), std::span(ops).first(signedIndex->invariantCount), registers.span(), base))
                return false;
            registers.push_back(signedIndex->origin);
        }
        for (size_t i = 0; i < registers.size(); ++i)
        {
            if (!registers[i].isVirtualInt() || std::ranges::contains(registers.span().first(i), registers[i]))
                return false;
        }

        const bool equality = predicate == MicroCond::Equal || predicate == MicroCond::NotEqual;
        const bool less     = predicate == MicroCond::Below || predicate == MicroCond::AboveOrEqual;
        const bool greater  = predicate == MicroCond::Above || predicate == MicroCond::BelowOrEqual;
        if (filtered && !equality && !less && !greater)
            return false;
        const bool invert = predicate == MicroCond::NotEqual || predicate == MicroCond::AboveOrEqual || predicate == MicroCond::BelowOrEqual;

        if (!startsAtZero(context, order, header, counter))
            return false;

        // The vector path skips scalar temporaries. Any outside reader needs
        // the exact last scalar value, which only the original path computes.
        if (readsOutsideLoop(context, order, header, jump, temporaries))
            return false;

        uint32_t nextInt   = 0;
        uint32_t nextFloat = 0;
        MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
        if (nextInt > MicroReg::K_MAX_INDEX - (bytes ? 2 : 1) || nextFloat > MicroReg::K_MAX_INDEX - 7)
            return false;
        // The grouped scalar path can claim the first available index.
        if (bytes && !signedAddress)
            ++nextInt;

        const MicroReg vectorEnd  = MicroReg::virtualIntReg(nextInt++);
        const MicroReg pointer    = MicroReg::virtualIntReg(nextInt++);
        const MicroReg vectorBase = signedAddress ? MicroReg::virtualIntReg(nextInt) : base;
        const MicroReg limitsVec  = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg sign       = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg zero       = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg data       = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg mask       = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg upper      = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg sumLo      = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg sumHi      = MicroReg::virtualFloatReg(nextFloat);

        const uint64_t    scalarId   = backEdge[2].valueU64;
        MicroInstrOperand address[8] = {};
        std::copy_n(load, 7, address);
        address[0].reg                  = pointer;
        address[1].reg                  = vectorBase;
        address[2].reg                  = counter;
        address[3].opBits               = MicroOpBits::B64;
        address[4].opBits               = MicroOpBits::B64;
        auto       vectorStep                  = MicroOperands::with<4>(step, 3, ApInt(lanes, 64));
        const auto scalarLatch                 = MicroOperands::with<3>(latch);
        const auto vectorLatch                 = MicroOperands::with<3>(latch, 1, vectorEnd);
        const auto addSum                      = MicroOperands::regRegOp(sum, pointer, sumBits, MicroOp::Add);

        struct InvariantAddress
        {
            MicroInstrOpcode  opcode;
            MicroInstrOperand operands[8];
            uint8_t           count;
        };
        SmallVector<InvariantAddress, maxInvariantAddresses> invariantAddresses;
        if (signedIndex)
        {
            for (uint32_t i = 0; i < signedIndex->invariantCount; ++i)
            {
                auto& instruction  = invariantAddresses.emplace_back();
                instruction.opcode = op[i];
                instruction.count  = storage.ptr(order[header + 1 + i])->numOperands;
                std::copy_n(ops[i], instruction.count, instruction.operands);
            }
        }

        const bool outOfLine = qwords || signedDwords;
        if (outOfLine && storage.ptr(order.back())->op != MicroInstrOpcode::Ret)
            return false;
        const MicroInstrRef headerRef = order[header];
        const MicroInstrRef afterRef  = order[jump + 1];
        MicroInstrRef       entryRef  = headerRef;
        uint64_t            shortId   = scalarId;
        if (bytes && !signedAddress)
        {
            // Keep the established scalar-group fast path on short inputs.
            // Its small-count check comes first. Once the vector path advances
            // the counter, a remainder must enter the original scalar loop.
            const auto groupEntry = partiallyUnrollIndexedLoop(context, storage, operands, builder, order, relocsBySlot, header, jump, scalarId);
            if (groupEntry.isValid())
            {
                shortId          = builder.createLabel().get();
                const auto label = MicroOperands::value(shortId);
                entryRef         = storage.insertDerivedBefore(operands, groupEntry, MicroInstrOpcode::Label, label);
            }
        }

        const uint64_t    mainId   = builder.createLabel().get();
        const uint64_t    doneId   = builder.createLabel().get();
        const uint64_t    narrowId = signedAddress ? builder.createLabel().get() : 0;
        const uint64_t    reduceId = signedAddress || groupedDwords ? builder.createLabel().get() : 0;
        const LoopEmitter emitter{storage, operands, entryRef};
        const auto        emitCopy = [&](MicroReg dst, MicroReg src, MicroOpBits bits) {
            const auto args = MicroOperands::regReg(dst, src, bits);
            emitter.emit(MicroInstrOpcode::LoadRegReg, args);
        };
        const auto emitBinary = [&](MicroReg dst, MicroReg lhs, MicroReg rhs, MicroOp operation) {
            const auto args = MicroOperands::regRegRegOp(dst, lhs, rhs, MicroOpBits::B128, operation);
            emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
        };
        const auto emitShuffle = [&](MicroReg dst, MicroReg src, uint8_t lanesControl) {
            const auto args = MicroOperands::regMem(dst, src, MicroOpBits::B128, lanesControl);
            emitter.emit(MicroInstrOpcode::VecShuffleRegRegImm, args);
        };

        const uint64_t narrowLanes = lanes / 2;
        auto           minElements = filtered || bytes ? MicroOptimizationLimits::LoopUnroll::K_MIN_VECTOR_SUM_ELEMENTS
                                                       : MicroOptimizationLimits::LoopUnroll::K_MIN_UNFILTERED_DWORD_SUM_ELEMENTS;
        if (signedAddress)
            minElements = narrowLanes;
        if (outOfLine)
        {
            // Keep the scalar entry and zero-count branch near their targets.
            // Signed widening needs three groups to amortize the vector fold.
            const uint64_t wideId = builder.createLabel().get();
            emitter.compareImm(bound, signedDwords ? 3 * lanes : lanes);
            emitter.jump(MicroCond::AboveOrEqual, wideId);

            builder.placeLabel(builder.createLabel());
            entryRef                               = storage.lastInstructionRef();
            storage.ptr(entryRef)->debugSourceInfo = storage.ptr(headerRef)->debugSourceInfo;
            emitter.label(wideId);
        }
        else
        {
            emitter.compareImm(bound, minElements);
            emitter.jump(backCondition, shortId);
        }

        if (signedIndex)
        {
            // A B32 offset can wrap even though the loop counter is B64.
            // Check count <= 2^31 - origin before using a linear address.
            const auto extend = MicroOperands::regRegExtend(pointer, signedIndex->origin, MicroOpBits::B64, MicroOpBits::B32);
            emitter.emit(MicroInstrOpcode::LoadSignedExtRegReg, extend);
            const auto limit = MicroOperands::regImm(vectorEnd, MicroOpBits::B64, ApInt(uint64_t{1} << 31, 64));
            emitter.emit(MicroInstrOpcode::LoadRegImm, limit);
            const auto subtract = MicroOperands::regRegOp(vectorEnd, pointer, MicroOpBits::B64, MicroOp::Subtract);
            emitter.emit(MicroInstrOpcode::OpBinaryRegReg, subtract);
            const MicroInstrOperand upperBound[3] = {scalarLatch[1], vectorLatch[1], scalarLatch[2]};
            emitter.emit(MicroInstrOpcode::CmpRegReg, upperBound);
            emitter.jump(MicroCond::Greater, scalarId);

            for (const auto& instruction : invariantAddresses)
                emitter.emit(instruction.opcode, std::span(instruction.operands).first(instruction.count));
            const auto rebase = MicroOperands::regAmc<8>(vectorBase, base, pointer, MicroOpBits::B64, MicroOpBits::B64, 1, 0);
            emitter.emit(MicroInstrOpcode::LoadAddrAmcRegMem, rebase);
        }

        emitCopy(vectorEnd, bound, MicroOpBits::B64);
        const auto endMask = MicroOperands::regOpImm(vectorEnd, MicroOpBits::B64, MicroOp::And, ApInt(~(lanes - 1), 64));
        emitter.emit(MicroInstrOpcode::OpBinaryRegImm, endMask);

        if (filtered)
        {
            emitCopy(limitsVec, threshold, MicroOpBits::B32);
            emitShuffle(limitsVec, limitsVec, 0);
            if (!equality)
            {
                // Flipping the sign bit maps unsigned order to signed order.
                const auto bias = MicroOperands::regImm(pointer, MicroOpBits::B32, ApInt(0x80000000u, 32));
                emitter.emit(MicroInstrOpcode::LoadRegImm, bias);
                emitCopy(sign, pointer, MicroOpBits::B32);
                emitShuffle(sign, sign, 0);
                emitBinary(limitsVec, limitsVec, sign, MicroOp::VecXor);
            }
        }
        for (MicroReg reg : {zero, sumLo, sumHi})
        {
            if ((bytes && reg == sumHi) || ((qwords || groupedDwords) && reg == zero))
                continue;
            const auto clear = MicroOperands::reg(reg, MicroOpBits::B128);
            emitter.emit(MicroInstrOpcode::ClearReg, clear);
        }

        if (signedAddress)
        {
            emitter.compareImm(vectorEnd, lanes);
            emitter.jump(MicroCond::Below, narrowId);
        }
        const auto emitWidenedDwords = [&](uint64_t count) {
            MicroInstrOperand widen[8] = {};
            widen[0].reg               = data;
            widen[1].reg               = base;
            widen[2].reg               = counter;
            widen[3].opBits            = MicroOpBits::B128;
            widen[4].opBits            = MicroOpBits::B64;
            widen[5].valueU64          = sizeof(uint32_t);
            widen[7].microOp           = signedDwords ? MicroOp::VecWidenLoS32 : MicroOp::VecWidenLoU32;
            for (uint64_t lane = 0; lane < count; lane += 2)
            {
                const MicroReg accumulator = lane % 4 == 0 ? sumLo : sumHi;
                widen[6].valueU64          = address[6].valueU64 + lane * sizeof(uint32_t);
                emitter.emit(MicroInstrOpcode::VecUnaryAmcRegMem, widen);
                emitBinary(accumulator, accumulator, data, MicroOp::VecAdd64);
            }
        };

        emitter.label(mainId);

        if (qwords)
        {
            // Sum complete pairs from memory. Two accumulators split the
            // recurrence while one latch retires eight input elements.
            MicroInstrOperand packedAdd[8] = {};
            packedAdd[2].reg               = base;
            packedAdd[3].reg               = counter;
            packedAdd[4].opBits            = MicroOpBits::B128;
            packedAdd[5].microOp           = MicroOp::VecAdd64;
            packedAdd[6].valueU64          = sizeof(uint64_t);
            for (uint64_t lane = 0; lane < lanes; lane += 2)
            {
                const MicroReg accumulator = lane % 4 == 0 ? sumLo : sumHi;
                packedAdd[0].reg           = accumulator;
                packedAdd[1].reg           = accumulator;
                packedAdd[7].valueU64      = address[6].valueU64 + lane * sizeof(uint64_t);
                emitter.emit(MicroInstrOpcode::OpBinaryRegRegAmcMem, packedAdd);
            }
        }
        else if (groupedDwords)
        {
            emitWidenedDwords(lanes);
        }
        else
        {
            emitter.emit(MicroInstrOpcode::LoadAddrAmcRegMem, address);
            const auto vectorLoad = MicroOperands::list(data, pointer, MicroOpBits::B128, MicroOperands::Unused{});
            emitter.emit(MicroInstrOpcode::LoadVecRegMem, vectorLoad);
            if (bytes)
            {
                // Absolute differences from zero sum eight unsigned bytes per lane.
                emitBinary(data, data, zero, MicroOp::VecSadU8);
                emitBinary(sumLo, sumLo, data, MicroOp::VecAdd64);
            }
            else
            {
                if (filtered)
                {
                    if (equality)
                        emitBinary(mask, data, limitsVec, MicroOp::VecCmpEq32);
                    else
                    {
                        emitBinary(mask, data, sign, MicroOp::VecXor);
                        emitBinary(mask, less ? limitsVec : mask, less ? mask : limitsVec, MicroOp::VecCmpGtS32);
                    }
                    emitBinary(data, mask, data, invert ? MicroOp::VecAndNot : MicroOp::VecAnd);
                }
                emitBinary(upper, data, zero, MicroOp::VecUnpackHi32);
                emitBinary(data, data, zero, MicroOp::VecUnpackLo32);
                emitBinary(sumLo, sumLo, data, MicroOp::VecAdd64);
                emitBinary(sumHi, sumHi, upper, MicroOp::VecAdd64);
            }
        }

        emitter.emit(MicroInstrOpcode::OpBinaryRegImm, vectorStep);
        emitter.emit(MicroInstrOpcode::CmpRegReg, vectorLatch);
        emitter.jump(backCondition, mainId);

        if (signedAddress)
        {
            // The full vector path leaves fewer than sixteen bytes. A single
            // qword load also covers short rows and any remaining wide tail.
            emitter.label(narrowId);
            emitCopy(vectorEnd, bound, MicroOpBits::B64);
            const auto remaining = MicroOperands::regRegOp(vectorEnd, counter, MicroOpBits::B64, MicroOp::Subtract);
            emitter.emit(MicroInstrOpcode::OpBinaryRegReg, remaining);
            emitter.compareImm(vectorEnd, narrowLanes);
            emitter.jump(MicroCond::Below, reduceId);

            emitter.emit(MicroInstrOpcode::LoadAddrAmcRegMem, address);
            const auto loadQword = MicroOperands::list(vectorEnd, pointer, MicroOpBits::B64, MicroOperands::Unused{});
            emitter.emit(MicroInstrOpcode::LoadRegMem, loadQword);
            // VMOVQ from a GP register clears the rest of the SIMD register.
            emitCopy(data, vectorEnd, MicroOpBits::B64);
            emitBinary(data, data, zero, MicroOp::VecSadU8);
            emitBinary(sumLo, sumLo, data, MicroOp::VecAdd64);
            vectorStep[3].setImmediateValue(ApInt(narrowLanes, 64));
            emitter.emit(MicroInstrOpcode::OpBinaryRegImm, vectorStep);
            emitter.label(reduceId);
        }
        if (groupedDwords)
        {
            // The full loop consumed a multiple of eight. This bit selects
            // a complete group of four before entering the scalar tail.
            const auto test = MicroOperands::regImm(bound, MicroOpBits::B64, ApInt(narrowLanes, 64));
            emitter.emit(MicroInstrOpcode::TestRegImm, test);
            emitter.jump(MicroCond::Equal, reduceId);
            emitWidenedDwords(narrowLanes);
            vectorStep[3].setImmediateValue(ApInt(narrowLanes, 64));
            emitter.emit(MicroInstrOpcode::OpBinaryRegImm, vectorStep);
            emitter.label(reduceId);
        }
        if (!bytes)
            emitBinary(sumLo, sumLo, sumHi, MicroOp::VecAdd64);
        emitShuffle(sumHi, sumLo, 0x4E);
        emitBinary(sumLo, sumLo, sumHi, MicroOp::VecAdd64);
        emitCopy(pointer, sumLo, sumBits);
        emitter.emit(MicroInstrOpcode::OpBinaryRegReg, addSum);
        emitter.emit(MicroInstrOpcode::CmpRegReg, scalarLatch);
        emitter.jump(signedAddress ? MicroCond::GreaterOrEqual : MicroCond::AboveOrEqual, doneId);
        if (shortId != scalarId || outOfLine)
            emitter.jump(MicroCond::Unconditional, scalarId);

        const auto doneLabel = MicroOperands::value(doneId);
        storage.insertDerivedBefore(operands, afterRef, MicroInstrOpcode::Label, doneLabel);
        builder.invalidateControlFlowGraph();
        context.passChanged = true;
        return true;
    }

    // Vectorize the elementwise update `c[j] = c[j] op2 (s op1 b[j])` over
    // float or double rows, the shape of an axpy row update:
    //
    //     %t = %s                    ; loop-invariant scalar
    //     %x = [B + j*size + dB]
    //     %t op1= %x
    //     %y = [C + j*size + dC]
    //     %y op2= %t
    //     [C + j*size + dC] = %y
    //     add j, 1 / cmp j, n / jb H
    //
    // Each lane performs the scalar operations in the scalar order on the same
    // operands, so results are bit-identical. The vector loop reads a whole
    // group of b before it writes the group of c; that reorders accesses only
    // when the written row starts inside the group window above the read row,
    // so a runtime check sends 0 < (C + dC) - (B + dB) < window to the
    // original loop, which also finishes the remainder.
    //
    // The x86-64-v3 baseline has 256-bit registers. The main loop works on
    // groups of four, which amortizes the loop overhead; a loop of single
    // registers then finishes the rows the groups leave, so rows of one
    // register already take the vector path.
    bool vectorizeIndexedStream(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, uint32_t header, uint32_t jump)
    {
        constexpr uint32_t length = 9;
        if (!context.builder->backendBuildCfg().vectorize || jump - header != length || jump + 1 >= order.size())
            return false;

        auto&                    storage     = *context.instructions;
        auto&                    operands    = *context.operands;
        auto&                    builder     = *context.builder;
        MicroInstrOpcode         op[length]  = {};
        const MicroInstrOperand* ops[length] = {};
        if (!readLoopBody(std::span(op).first(length), ops, storage, operands, order, relocsBySlot, header))
            return false;

        if (op[0] != MicroInstrOpcode::LoadRegReg || op[1] != MicroInstrOpcode::LoadAmcRegMem || op[2] != MicroInstrOpcode::OpBinaryRegReg ||
            op[3] != MicroInstrOpcode::LoadAmcRegMem || op[4] != MicroInstrOpcode::OpBinaryRegReg || op[5] != MicroInstrOpcode::LoadAmcMemReg ||
            op[6] != MicroInstrOpcode::OpBinaryRegImm || op[7] != MicroInstrOpcode::CmpRegReg || op[8] != MicroInstrOpcode::JumpCond)
            return false;

        const auto* copy     = ops[0];
        const auto* loadB    = ops[1];
        const auto* first    = ops[2];
        const auto* loadC    = ops[3];
        const auto* second   = ops[4];
        const auto* store    = ops[5];
        const auto* step     = ops[6];
        const auto* latch    = ops[7];
        const auto* backEdge = ops[8];

        const MicroOpBits bits = copy[2].opBits;
        if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
            return false;
        const uint64_t elementSize = bits == MicroOpBits::B64 ? sizeof(double) : sizeof(float);

        constexpr MicroOpBits vectorBits  = MicroOpBits::B256;
        constexpr uint64_t    vectorBytes = 32;
        constexpr uint32_t    groupRegs   = 4;
        constexpr uint64_t    groupBytes  = groupRegs * vectorBytes;

        const auto vectorOp = [&](MicroOp scalar) {
            const bool wide = bits == MicroOpBits::B64;
            switch (scalar)
            {
                case MicroOp::FloatAdd:
                    return wide ? MicroOp::VecAddF64 : MicroOp::VecAddF32;
                case MicroOp::FloatSubtract:
                    return wide ? MicroOp::VecSubF64 : MicroOp::VecSubF32;
                case MicroOp::FloatMultiply:
                    return wide ? MicroOp::VecMulF64 : MicroOp::VecMulF32;
                default:
                    return MicroOp::Add;
            }
        };
        const MicroOp firstOp  = vectorOp(first[3].microOp);
        const MicroOp secondOp = vectorOp(second[3].microOp);
        if (firstOp == MicroOp::Add || secondOp == MicroOp::Add)
            return false;

        const MicroReg scalar  = copy[1].reg;
        const MicroReg product = copy[0].reg;
        const MicroReg element = loadB[0].reg;
        const MicroReg target  = loadC[0].reg;
        const MicroReg baseB   = loadB[1].reg;
        const MicroReg baseC   = loadC[1].reg;
        const MicroReg counter = step[0].reg;
        const MicroReg bound   = latch[1].reg;

        // The loads, the store and the latch all walk one counter with a unit stride.
        const auto unitAccess = [&](const MicroInstrOperand* access, uint8_t bitsIndex, uint8_t indexIndex) {
            return access[indexIndex].reg == counter && access[bitsIndex].opBits == bits && access[bitsIndex == 3 ? 4 : 3].opBits == MicroOpBits::B64 &&
                   access[5].valueU64 == elementSize && !access[6].hasWideImmediateValue() && X64Immediate::canEncodeSigned32(access[6].valueU64) &&
                   X64Immediate::canEncodeSigned32(access[6].valueU64 + groupBytes);
        };
        if (!unitAccess(loadB, 3, 2) || !unitAccess(loadC, 3, 2) || !unitAccess(store, 4, 1))
            return false;
        if (first[0].reg != product || first[1].reg != element || first[2].opBits != bits ||
            second[0].reg != target || second[1].reg != product || second[2].opBits != bits ||
            store[0].reg != baseC || store[2].reg != target || store[6].valueU64 != loadC[6].valueU64)
            return false;
        if (step[0].reg != counter || step[1].opBits != MicroOpBits::B64 || step[2].microOp != MicroOp::Add ||
            step[3].hasWideImmediateValue() || step[3].valueU64 != 1 ||
            latch[0].reg != counter || latch[2].opBits != MicroOpBits::B64 || backEdge[0].cpuCond != MicroCond::Below)
            return false;

        const MicroReg floats[] = {scalar, product, element, target};
        const MicroReg ints[]   = {baseB, baseC, counter, bound};
        for (size_t i = 0; i < std::size(floats); ++i)
            if (!floats[i].isVirtualFloat() || std::ranges::contains(std::span(floats).first(i), floats[i]))
                return false;
        for (size_t i = 0; i < std::size(ints); ++i)
            if (!ints[i].isVirtualInt() || std::ranges::contains(std::span(ints).first(i), ints[i]))
                return false;

        // The vector path starts from the scalar loop's first iteration.
        if (!startsAtZero(context, order, header, counter))
            return false;

        // The vector path leaves the scalar temporaries unset.
        const MicroReg temporaries[] = {product, element, target};
        if (readsOutsideLoop(context, order, header, jump, temporaries))
            return false;

        uint32_t nextInt   = 0;
        uint32_t nextFloat = 0;
        MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
        if (nextInt > MicroReg::K_MAX_INDEX - 4 || nextFloat > MicroReg::K_MAX_INDEX - 2 * groupRegs - 1)
            return false;
        const MicroReg groupEnd  = MicroReg::virtualIntReg(nextInt++);
        const MicroReg singleEnd = MicroReg::virtualIntReg(nextInt++);
        const MicroReg pointerB  = MicroReg::virtualIntReg(nextInt++);
        const MicroReg pointerC  = MicroReg::virtualIntReg(nextInt);
        const MicroReg splat     = MicroReg::virtualFloatReg(nextFloat++);
        MicroReg       dataB[groupRegs];
        MicroReg       dataC[groupRegs];
        for (uint32_t i = 0; i < groupRegs; ++i)
        {
            dataB[i] = MicroReg::virtualFloatReg(nextFloat++);
            dataC[i] = MicroReg::virtualFloatReg(nextFloat++);
        }

        const uint64_t      groupLanes  = groupBytes / elementSize;
        const uint64_t      singleLanes = vectorBytes / elementSize;
        const uint64_t      scalarId    = backEdge[2].valueU64;
        const uint64_t      groupId     = builder.createLabel().get();
        const uint64_t      singleId    = builder.createLabel().get();
        const uint64_t      singleTest  = builder.createLabel().get();
        const uint64_t      tailTest    = builder.createLabel().get();
        const uint64_t      doneId      = builder.createLabel().get();
        const MicroInstrRef headerRef   = order[header];
        const MicroInstrRef afterRef    = order[jump + 1];

        // Inserting instructions can move the operand storage: keep copies of what is reused.
        MicroInstrOperand accessB[7] = {};
        MicroInstrOperand accessC[7] = {};
        MicroInstrOperand storeC[7]  = {};
        std::copy_n(loadB, 7, accessB);
        std::copy_n(loadC, 7, accessC);
        std::copy_n(store, 7, storeC);
        const auto remaining = MicroOperands::with<3>(latch);

        const LoopEmitter emitter{storage, operands, headerRef};
        const auto        emitAddress = [&](MicroReg dst, const MicroInstrOperand* access, uint8_t baseIndex, uint8_t indexIndex) {
            const auto args = MicroOperands::regAmc<8>(dst, access[baseIndex].reg, access[indexIndex].reg, MicroOpBits::B64, MicroOpBits::B64, access[5].valueU64, access[6].valueU64);
            emitter.emit(MicroInstrOpcode::LoadAddrAmcRegMem, args);
        };
        const auto emitBinary = [&](MicroReg dst, MicroReg lhs, MicroReg rhs, MicroOp operation) {
            const auto args = MicroOperands::regRegRegOp(dst, lhs, rhs, vectorBits, operation);
            emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
        };

        const auto emitCompareCounter = [&](MicroReg end) {
            const auto compare = MicroOperands::regReg(counter, end, MicroOpBits::B64);
            emitter.emit(MicroInstrOpcode::CmpRegReg, compare);
        };
        const auto emitEnd = [&](MicroReg end, uint64_t lanes) {
            const auto copyBound = MicroOperands::regReg(end, bound, MicroOpBits::B64);
            emitter.emit(MicroInstrOpcode::LoadRegReg, copyBound);
            emitter.binaryImm(end, MicroOp::And, ~(lanes - 1));
        };
        // The vector accesses keep the scalar addressing, widened and moved by
        // one register per lane group, so the loop needs no pointer registers.
        const auto emitAccess = [&](MicroInstrOpcode opcode, const MicroInstrOperand* access, MicroReg reg, uint64_t offset) {
            MicroInstrOperand args[7] = {};
            std::copy_n(access, 7, args);
            const bool load           = opcode == MicroInstrOpcode::LoadAmcRegMem;
            args[load ? 0 : 2].reg    = reg;
            args[load ? 3 : 4].opBits = vectorBits;
            args[6].valueU64          = access[6].valueU64 + offset;
            emitter.emit(opcode, args);
        };
        // One pass over `count` registers: all loads, then the operations, then the stores.
        const auto emitPass = [&](uint32_t count) {
            for (uint32_t i = 0; i < count; ++i)
                emitAccess(MicroInstrOpcode::LoadAmcRegMem, accessB, dataB[i], i * vectorBytes);
            for (uint32_t i = 0; i < count; ++i)
                emitAccess(MicroInstrOpcode::LoadAmcRegMem, accessC, dataC[i], i * vectorBytes);
            for (uint32_t i = 0; i < count; ++i)
                emitBinary(dataB[i], splat, dataB[i], firstOp);
            for (uint32_t i = 0; i < count; ++i)
                emitBinary(dataC[i], dataC[i], dataB[i], secondOp);
            for (uint32_t i = 0; i < count; ++i)
                emitAccess(MicroInstrOpcode::LoadAmcMemReg, storeC, dataC[i], i * vectorBytes);
            emitter.binaryImm(counter, MicroOp::Add, count * vectorBytes / elementSize);
        };

        // Rows shorter than one register and rows written just above the rows
        // read keep the scalar loop.
        emitter.compareImm(bound, singleLanes);
        emitter.jump(MicroCond::Below, scalarId);
        emitAddress(pointerC, accessC, 1, 2);
        emitAddress(pointerB, accessB, 1, 2);
        {
            const auto distance = MicroOperands::regRegOp(pointerC, pointerB, MicroOpBits::B64, MicroOp::Subtract);
            emitter.emit(MicroInstrOpcode::OpBinaryRegReg, distance);
        }
        emitter.binaryImm(pointerC, MicroOp::Subtract, 1);
        emitter.compareImm(pointerC, groupBytes - 2);
        emitter.jump(MicroCond::BelowOrEqual, scalarId);

        emitEnd(groupEnd, groupLanes);
        emitEnd(singleEnd, singleLanes);
        {
            const auto broadcast = MicroOperands::regRegOp(splat, scalar, vectorBits, bits == MicroOpBits::B64 ? MicroOp::VecBroadcast64 : MicroOp::VecBroadcast32);
            emitter.emit(MicroInstrOpcode::VecUnaryRegReg, broadcast);
        }

        // The counter is still zero: a row of at least one group enters the group loop.
        emitter.compareImm(bound, groupLanes);
        emitter.jump(MicroCond::Below, singleTest);
        emitter.label(groupId);
        emitPass(groupRegs);
        emitCompareCounter(groupEnd);
        emitter.jump(MicroCond::Below, groupId);

        emitter.label(singleTest);
        emitCompareCounter(singleEnd);
        emitter.jump(MicroCond::AboveOrEqual, tailTest);
        emitter.label(singleId);
        emitPass(1);
        emitCompareCounter(singleEnd);
        emitter.jump(MicroCond::Below, singleId);

        emitter.label(tailTest);
        emitter.emit(MicroInstrOpcode::CmpRegReg, remaining);
        emitter.jump(MicroCond::AboveOrEqual, doneId);

        const auto doneLabel = MicroOperands::value(doneId);
        storage.insertDerivedBefore(operands, afterRef, MicroInstrOpcode::Label, doneLabel);
        builder.invalidateControlFlowGraph();
        context.passChanged = true;
        return true;
    }

    // Vectorize an elementwise float or integer loop of any expression shape over unit-stride arrays:
    //
    //     for j in n { c[j] = f(a[j], b[j], s, ...) }
    //
    // where every access is `[base + j * size + disp]` (a global, a pointer, or a pointer plus
    // an invariant row offset `sext(r + j)`), `f` is made of float add, subtract, multiply and
    // divide, or of 32 and 64-bit integer add, subtract, and, or, xor, 32-bit multiply and constant
    // shifts (which wrap in the lane width like the scalar code), and the other operands are
    // loop-invariant scalars. A compare followed by a conditional move of one register onto the
    // other is a 32-bit signed or unsigned min or max: elementwise it is a packed min/max (so a
    // clamp is two of them), and on a loop-carried accumulator it is a min/max reduction folded
    // horizontally after the loop. 8 and 16-bit integer lanes (add, subtract, bitwise, 16-bit
    // multiply, selects) use the packed byte and word forms, without reductions or floats. The sum
    // or the difference of two such elements computed in 32 bits and clamped to their range is the
    // packed saturating form. Any other 32-bit computation on extended elements (add, subtract,
    // multiply, bitwise and constant shifts) runs on lanes of twice the width as long as an
    // interval proof shows they hold its values, and is packed back where it is stored.
    // Several stores are allowed; every pair of accesses that involves a
    // store is proved apart or guarded below. The body is interpreted
    // symbolically instead of matched instruction by instruction, so copies, address
    // temporaries, sign extensions and a relocation inside the body do not hide the shape.
    //
    // Each lane performs the scalar operations in the scalar order on the same operands, so
    // results are bit-identical. The vector loops run each statement across all lanes of a
    // group before the next statement. That reorders accesses only when a store lands inside
    // the group window of a load of the same loop, so a runtime check sends a store that begins
    // within one window above a later load, or below an earlier one, to the original loop,
    // which also finishes the remainder. Rows shorter than a register take the scalar loop.
    //
    // A sign extension of the counter, or of `r + j` computed in 32 bits, equals the linear
    // index only while it cannot wrap, so the vector path is entered only when the largest
    // index stays within 32 signed bits.
    bool vectorizeFloatElementwise(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, uint32_t header, uint32_t jump, const bool widened)
    {
        constexpr uint32_t maxBody = 76;
        const auto&        cfg     = context.builder->backendBuildCfg();
        if (!cfg.vectorize || jump < header + 4 || jump - header - 4 > maxBody || jump + 1 >= order.size())
            return false;

        auto&               storage   = *context.instructions;
        auto&               operands  = *context.operands;
        auto&               builder   = *context.builder;
        const MicroInstrRef headerRef = order[header];
        const MicroInstrRef afterRef  = order[jump + 1];

        struct Copy
        {
            MicroInstrRef     ref;
            MicroInstrOpcode  op     = MicroInstrOpcode::Label;
            uint8_t           count  = 0;
            MicroInstrOperand ops[8] = {};
        };
        const auto snapshot = [&](uint32_t ordinal, Copy& out) {
            const MicroInstrRef ref  = order[ordinal];
            const MicroInstr*   inst = storage.ptr(ref);
            if (!inst)
                return false;
            const MicroInstrOperand* ops = inst->ops(operands);
            if (!ops || inst->numOperands > 8)
                return false;
            out.ref   = ref;
            out.op    = inst->op;
            out.count = inst->numOperands;
            std::copy_n(ops, inst->numOperands, out.ops);
            return true;
        };

        Copy step, latch, backEdge;
        if (!snapshot(jump - 2, step) || !snapshot(jump - 1, latch) || !snapshot(jump, backEdge))
            return false;
        if (step.op != MicroInstrOpcode::OpBinaryRegImm || step.ops[1].opBits != MicroOpBits::B64 || step.ops[2].microOp != MicroOp::Add ||
            step.ops[3].hasWideImmediateValue() || step.ops[3].valueU64 != 1)
            return false;
        const bool immBound = latch.op == MicroInstrOpcode::CmpRegImm;
        if ((!immBound && latch.op != MicroInstrOpcode::CmpRegReg) || backEdge.op != MicroInstrOpcode::JumpCond)
            return false;
        const MicroReg counter = step.ops[0].reg;
        if (!counter.isVirtualInt() || latch.ops[0].reg != counter || (immBound ? latch.ops[1].opBits : latch.ops[2].opBits) != MicroOpBits::B64)
            return false;
        const MicroCond cond = backEdge.ops[0].cpuCond;
        if (cond != MicroCond::Below && cond != MicroCond::Less)
            return false;
        const bool     signedLoop = cond == MicroCond::Less;
        const MicroReg boundReg   = immBound ? MicroReg::invalid() : latch.ops[1].reg;
        uint64_t       boundImm   = 0;
        if (immBound)
        {
            if (latch.ops[2].hasWideImmediateValue())
                return false;
            boundImm = latch.ops[2].valueU64;
            if (boundImm > 0x0FFFFFFF)
                return false;
        }
        else if (!boundReg.isVirtualInt() || boundReg == counter)
            return false;
        const uint64_t scalarId = backEdge.ops[2].valueU64;

        uint32_t nextInt   = 0;
        uint32_t nextFloat = 0;
        MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);

        // The body: every instruction is interpreted; anything unknown ends the attempt.
        std::vector<Copy> body;
        body.reserve(jump - header - 3);
        // `[address] op= value` is read as the load, the operation on a fresh register, and the store.
        const auto appendMemoryUpdate = [&](const Copy& update) {
            const auto* ops       = update.ops;
            const bool  amc       = update.op == MicroInstrOpcode::OpBinaryAmcMemReg || update.op == MicroInstrOpcode::OpBinaryAmcMemImm || update.op == MicroInstrOpcode::OpUnaryAmcMem;
            const bool  immediate = update.op == MicroInstrOpcode::OpBinaryAmcMemImm || update.op == MicroInstrOpcode::OpBinaryMemImm;
            const bool  unary     = update.op == MicroInstrOpcode::OpUnaryAmcMem || update.op == MicroInstrOpcode::OpUnaryMem;
            if (nextInt >= MicroReg::K_MAX_INDEX - 1)
                return false;

            MicroInstrOperand value;
            value.reg = MicroReg::virtualIntReg(nextInt++);
            MicroInstrOperand width, address, scale, disp, operation, source;
            if (amc && immediate)
            {
                width     = ops[2];
                address   = ops[3];
                scale     = ops[4];
                disp      = ops[5];
                source    = ops[6];
                operation = ops[7];
            }
            else if (amc)
            {
                source    = ops[2];
                address   = ops[3];
                width     = ops[4];
                scale     = ops[5];
                disp      = ops[6];
                operation = ops[7];
            }
            else if (immediate || unary)
            {
                width     = ops[1];
                operation = ops[2];
                disp      = ops[3];
                source    = ops[4];
            }
            else
            {
                source    = ops[1];
                width     = ops[2];
                operation = ops[3];
                disp      = ops[4];
            }

            const auto append = [&](MicroInstrOpcode op, std::initializer_list<MicroInstrOperand> list) {
                Copy part;
                part.ref   = update.ref;
                part.op    = op;
                part.count = static_cast<uint8_t>(list.size());
                std::ranges::copy(list, part.ops);
                body.push_back(part);
            };
            if (amc)
                append(MicroInstrOpcode::LoadAmcRegMem, {value, ops[0], ops[1], width, address, scale, disp});
            else
                append(MicroInstrOpcode::LoadRegMem, {value, ops[0], width, disp});
            if (unary)
                append(MicroInstrOpcode::OpUnaryReg, {value, width, operation});
            else if (immediate)
                append(MicroInstrOpcode::OpBinaryRegImm, {value, width, operation, source});
            else
                append(MicroInstrOpcode::OpBinaryRegReg, {value, source, width, operation});
            if (amc)
                append(MicroInstrOpcode::LoadAmcMemReg, {ops[0], ops[1], value, address, width, scale, disp});
            else
                append(MicroInstrOpcode::LoadMemReg, {ops[0], value, width, disp});
            return true;
        };
        for (uint32_t ordinal = header + 1; ordinal + 2 < jump; ++ordinal)
        {
            Copy copy;
            if (!snapshot(ordinal, copy))
                return false;
            switch (copy.op)
            {
                case MicroInstrOpcode::OpBinaryAmcMemReg:
                case MicroInstrOpcode::OpBinaryAmcMemImm:
                case MicroInstrOpcode::OpBinaryMemReg:
                case MicroInstrOpcode::OpBinaryMemImm:
                case MicroInstrOpcode::OpUnaryAmcMem:
                case MicroInstrOpcode::OpUnaryMem:
                    if (!appendMemoryUpdate(copy))
                        return false;
                    break;
                default:
                    body.push_back(copy);
                    break;
            }
        }
        const auto accessesNarrowElement = [](const Copy& copy) {
            const auto narrow = [](MicroOpBits width) { return width == MicroOpBits::B8 || width == MicroOpBits::B16; };
            switch (copy.op)
            {
                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::LoadSignedExtRegMem: return narrow(copy.ops[3].opBits);
                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                case MicroInstrOpcode::LoadAmcMemReg: return narrow(copy.ops[4].opBits);
                case MicroInstrOpcode::LoadMemReg: return narrow(copy.ops[2].opBits);
                default: return false;
            }
        };
        if (widened && std::ranges::none_of(body, accessesNarrowElement))
            return false;

        enum class IntKind : uint8_t
        {
            Invariant, // a register no instruction of the loop defines, or an in-loop relocation
            Counter,   // the counter, or a 32-bit view of it
            Index,     // the sign extension of the counter
            LinSum,    // r + counter in 32 bits
            LinIndex,  // the sign extension of r + counter
            Address,   // base + index * scale + disp, as a pointer
            Triple,    // three times the index: the element position of an interleaved group of three
            Scaled,    // the index times `scale`: the element position of a group of two, four or eight
        };
        struct IntInfo
        {
            IntKind  kind    = IntKind::Invariant;
            MicroReg root    = MicroReg::invalid(); // Invariant: the register; LinSum/LinIndex: r; Address: the base
            int32_t  reloc   = -1;                  // body ordinal of the relocation load defining the base
            MicroReg lin     = MicroReg::invalid(); // Address: r of a linear index
            uint64_t scale   = 0;
            int64_t  disp    = 0;
            bool     tripled = false; // Address: built on the Triple index
        };
        enum class FloatKind : uint8_t
        {
            Invariant, // a register the loop does not define
            Constant,  // an immediate loaded inside the loop
            Lane,      // one lane per element
        };
        struct FloatInfo
        {
            FloatKind kind    = FloatKind::Invariant;
            MicroReg  root    = MicroReg::invalid();
            int32_t   ordinal = -1; // Constant: the body ordinal
            uint32_t  lane    = 0;  // Lane: index into lanes
        };
        struct Access
        {
            uint32_t base       = 0; // index into bases
            int64_t  disp       = 0;
            bool     store      = false;
            uint32_t position   = 0;
            bool     tripled    = false; // the index is three times the counter
            bool     floatValue = false; // a store of a float register
            bool     isSigned   = false; // how a load extends an element narrower than its lane
            uint32_t bytes      = 0;     // size of the element in memory
            uint32_t step       = 0;     // bytes between the elements of two trips
        };
        struct Base
        {
            MicroReg root  = MicroReg::invalid();
            int32_t  reloc = -1;
            MicroReg lin   = MicroReg::invalid();
            bool     operator==(const Base& other) const noexcept { return root == other.root && reloc == other.reloc && lin == other.lin; }
        };
        // One vector statement: a load, an operation or a store.
        struct Operand
        {
            bool     isLane = true;
            uint32_t index  = 0; // lane, or splat
        };
        struct Statement
        {
            enum class Kind : uint8_t
            {
                Load,
                Binary,
                Shift,      // lhs shifted by the immediate
                Unary,      // op of lhs
                Select,     // rhs where the mask is set, lhs elsewhere
                Accumulate, // reduction `lane` takes lhs
                Store
            } kind        = Kind::Load;
            uint32_t lane = 0;              // destination lane, or the reduction of an Accumulate
            Operand  lhs;                   // Binary lhs, Shift and Unary source, Store source, value a Select keeps
            Operand  rhs;                   // Binary rhs, value a Select takes where its mask is set
            Operand  mask;                  // Select mask
            MicroOp  op     = MicroOp::Add; // an Accumulate names it when it differs from its reduction's
            uint32_t access = 0;            // Load, Store
            uint64_t imm    = 0;            // Shift count
        };
        struct Splat
        {
            MicroReg root      = MicroReg::invalid(); // a float register, or an integer register holding the lane value
            int32_t  ordinal   = -1;                  // constant defined at this body ordinal
            bool     immediate = false;               // an integer immediate
            uint64_t value     = 0;
            bool     widened   = false; // repeated in lanes of twice the element width
        };
        struct Lane
        {
            uint32_t defined  = 0;
            uint32_t lastUsed = 0;
            bool     usesRaw  = false;
            bool     usesBias = false;
            uint64_t most     = UINT32_MAX; // the largest unsigned value a doubleword lane holds
        };

        // A loop-invariant integer computation inside the body is repeated, on fresh registers, ahead
        // of the vector loops; the instruction operands already name those registers.
        struct InvClone
        {
            MicroInstrOpcode  op     = MicroInstrOpcode::LoadRegReg;
            MicroInstrOperand ops[8] = {};
            uint8_t           count  = 0;
        };
        // A load whose address is loop-invariant is read once ahead of the loops, provided no
        // store of the loop can reach it: the vector path checks that at run time.
        struct InvLoad
        {
            MicroReg base  = MicroReg::invalid();
            MicroReg index = MicroReg::invalid();
            uint64_t scale = 0;
            int64_t  disp  = 0;
            uint32_t bytes = 0;
        };
        std::vector<InvClone> invClones;
        std::vector<InvLoad>  invLoads;
        std::vector<int32_t>  relocOrdinals;
        std::map<uint32_t, IntInfo>   ints;
        std::map<uint32_t, FloatInfo> floats;
        std::vector<Base>             bases;
        std::vector<Access>           accesses;
        std::vector<Statement>        statements;
        std::vector<Splat>            splats;
        std::vector<Lane>             lanes;
        std::vector<MicroReg>         definedRegs;
        std::vector<MicroReg>         relocRegs;
        std::set<uint32_t>            clearedFloats; // zeroed floats that no copy has filled yet

        // Registers defined anywhere in the body; reading one before its definition is a carried value.
        for (const Copy& inst : body)
        {
            const MicroInstr*      real   = storage.ptr(inst.ref);
            const MicroInstrUseDef useDef = real->collectUseDef(operands, context.encoder);
            for (const MicroReg reg : useDef.defs)
                definedRegs.push_back(reg);
        }
        const auto definedInBody = [&](MicroReg reg) {
            return std::ranges::contains(definedRegs, reg);
        };

        MicroOpBits bits    = widened ? MicroOpBits::B32 : MicroOpBits::Zero;
        const auto  setBits = [&](MicroOpBits value) {
            if (value != MicroOpBits::B8 && value != MicroOpBits::B16 && value != MicroOpBits::B32 && value != MicroOpBits::B64)
                return false;
            if (bits != MicroOpBits::Zero && bits != value)
                return false;
            bits = value;
            return true;
        };

        const auto intInfo = [&](MicroReg reg, IntInfo& out) {
            if (reg == counter)
            {
                out      = IntInfo{};
                out.kind = IntKind::Counter;
                return true;
            }
            if (const auto it = ints.find(reg.packed); it != ints.end())
            {
                out = it->second;
                return true;
            }
            if (!reg.isVirtualInt() || definedInBody(reg))
                return false;
            out      = IntInfo{};
            out.kind = IntKind::Invariant;
            out.root = reg;
            return true;
        };
        // Integer registers that hold one constant throughout the loop.
        std::map<uint32_t, uint64_t> constants;
        const auto                   floatInfo = [&](MicroReg reg, FloatInfo& out) {
            if (const auto it = floats.find(reg.packed); it != floats.end())
            {
                out = it->second;
                return true;
            }
            if (!reg.isVirtualFloat() || definedInBody(reg))
                return false;
            out      = FloatInfo{};
            out.kind = FloatKind::Invariant;
            out.root = reg;
            return true;
        };
        const auto baseIndex = [&](const IntInfo& base, MicroReg lin) {
            const Base wanted{base.root, base.reloc, lin};
            for (uint32_t i = 0; i < bases.size(); ++i)
                if (bases[i] == wanted)
                    return i;
            bases.push_back(wanted);
            return static_cast<uint32_t>(bases.size() - 1);
        };
        const auto splatImmediate = [&](uint64_t value, bool widened = false) {
            for (uint32_t i = 0; i < splats.size(); ++i)
                if (splats[i].immediate && splats[i].value == value && splats[i].widened == widened)
                    return Operand{false, i};
            splats.push_back({MicroReg::invalid(), -1, true, value, widened});
            return Operand{false, static_cast<uint32_t>(splats.size() - 1)};
        };
        // An invariant operand becomes one broadcast.
        const auto splatOperand = [&](const FloatInfo& info) {
            if (const auto it = constants.find(info.root.packed); info.kind == FloatKind::Invariant && it != constants.end())
                return splatImmediate(it->second & getBitsMask(bits));
            const int32_t ordinal = info.kind == FloatKind::Constant ? info.ordinal : -1;
            for (uint32_t i = 0; i < splats.size(); ++i)
                if (!splats[i].immediate && !splats[i].widened && splats[i].root == info.root && splats[i].ordinal == ordinal)
                    return Operand{false, i};
            splats.push_back({info.root, ordinal, false, 0});
            return Operand{false, static_cast<uint32_t>(splats.size() - 1)};
        };
        // A value of the packed loop: a lane of the loop, or an integer the loop does not define.
        const auto dataInfo = [&](MicroReg reg, FloatInfo& out) {
            if (floatInfo(reg, out))
                return true;
            IntInfo info;
            if (!reg.isVirtualInt() || reg == counter || !intInfo(reg, info) || info.kind != IntKind::Invariant || info.reloc >= 0)
                return false;
            out      = FloatInfo{};
            out.kind = FloatKind::Invariant;
            out.root = info.root;
            return true;
        };
        // A 32-bit register whose value the narrow lanes still describe exactly: the sign or zero
        // extension of one lane, or the sum or difference of two of them, which no lane holds until
        // it is clamped back to the lane range.
        struct ExactValue
        {
            bool    combined  = false; // lhs op rhs, otherwise the extension of the lane `lhs`
            bool    isSigned  = false;
            bool    subtracts = false;
            bool    aboveLow  = false; // clamped to the lowest lane value
            bool    belowHigh = false; // clamped to the highest lane value
            bool    whole     = false; // the 64-bit register holds a signed value too
            Operand lhs       = {};
            Operand rhs       = {};
        };
        std::map<uint32_t, ExactValue> exactValues;
        const auto                     exactValue = [&](MicroReg reg, bool combined) -> const ExactValue* {
            const auto it = exactValues.find(reg.packed);
            return it != exactValues.end() && it->second.combined == combined ? &it->second : nullptr;
        };
        // A 32-bit register computed from extended elements, held in two registers of lanes of
        // twice the element width: the low and the high elements of each 128-bit half. The lanes
        // hold the register's value modulo their width. For byte elements the interval proves the
        // value fits a word, read unsigned when `min` is not negative and signed otherwise. For
        // word elements the lanes are the register itself, and the interval is its signed value.
        // The product of two values a signed word holds also remembers them, for a sum to multiply
        // and add in one operation. For dword elements the register has 64 bits, and `low` is the
        // element it extends or `leftLow` and `rightLow` those it multiplies: only a sum reads it.
        struct WideValue
        {
            Operand low       = {};
            Operand high      = {};
            int64_t min       = 0;
            int64_t max       = 0;
            bool    whole     = false; // the 64-bit register holds the value, not only the 32-bit one
            bool    clamped   = false; // the interval is that of the wrapped 32-bit result
            bool    isSigned  = false; // how a dword element is extended
            bool    product   = false;
            Operand leftLow   = {};
            Operand leftHigh  = {};
            Operand rightLow  = {};
            Operand rightHigh = {};
        };
        std::map<uint32_t, WideValue> wideValues;
        // A register that holds one or zero: whether a compare of the element held, as a lane of ones
        // or zeros.
        std::map<uint32_t, uint32_t> conditions;
        const auto                   isLane = [&](MicroReg reg) {
            const auto it = floats.find(reg.packed);
            return it != floats.end() && it->second.kind == FloatKind::Lane;
        };
        // A register holds one value at a time: a definition replaces whatever the body said about
        // the register before. The two-address operations redefine their destination, so an
        // integer that was a loop invariant until `acc += lane` must not stay one, or its later
        // uses would read the stale invariant instead of the lane.
        const auto defineInt = [&](MicroReg reg, IntInfo info) {
            conditions.erase(reg.packed);
            floats.erase(reg.packed);
            exactValues.erase(reg.packed);
            wideValues.erase(reg.packed);
            ints[reg.packed] = info;
        };
        const auto defineLane = [&](MicroReg reg, FloatInfo info) {
            conditions.erase(reg.packed);
            ints.erase(reg.packed);
            exactValues.erase(reg.packed);
            wideValues.erase(reg.packed);
            floats[reg.packed] = info;
        };
        const auto defineCombined = [&](MicroReg reg, const ExactValue& value) {
            conditions.erase(reg.packed);
            ints.erase(reg.packed);
            floats.erase(reg.packed);
            wideValues.erase(reg.packed);
            exactValues[reg.packed] = value;
        };
        const auto defineWide = [&](MicroReg reg, const WideValue& value) {
            conditions.erase(reg.packed);
            ints.erase(reg.packed);
            floats.erase(reg.packed);
            exactValues.erase(reg.packed);
            wideValues[reg.packed] = value;
            // A 32-bit instruction reads the low half of an extended doubleword, the lane itself.
            if (bits == MicroOpBits::B32 && !value.product && value.low.isLane)
                floats[reg.packed] = {.kind = FloatKind::Lane, .lane = value.low.index};
        };
        // A register the loop carries from one iteration to the next: `acc op= lane` (add, and,
        // or, xor), possibly through a temporary copied from and back into the register. An
        // opted-in floating-point sum can also change the order of its additions. Lanes
        // accumulate in separate vector registers and are folded into `acc` before the scalar
        // remainder.
        enum class ReductionSelect : uint8_t
        {
            None,
            Native,
            Signed64Min,
            Signed64Max,
            Unsigned64Min,
            Unsigned64Max,
        };
        struct Reduction
        {
            MicroReg        reg      = MicroReg::invalid();
            MicroOp         scalarOp = MicroOp::Add; // Add, And, Or, Xor, FloatAdd
            MicroOp         vecOp    = MicroOp::VecAdd32;
            bool            wide     = false;
            uint32_t        mentions = 0; // body instructions that name the register
            ReductionSelect select   = ReductionSelect::None;
            // The scalar register's width, and how many 32-bit counts reach a wider one: the lanes count in
            // their own width, which holds two increments for each of the 2^31 trips.
            MicroOpBits resultBits = MicroOpBits::B32;
            uint32_t    counts     = 0;

            MicroOpBits laneBits() const { return wide ? MicroOpBits::B64 : MicroOpBits::B32; }
            bool        usesMask() const { return select != ReductionSelect::None && select != ReductionSelect::Native; }
            bool        usesBias() const { return select == ReductionSelect::Unsigned64Min || select == ReductionSelect::Unsigned64Max; }
            bool        wantsMax() const { return select == ReductionSelect::Signed64Max || select == ReductionSelect::Unsigned64Max; }
        };
        struct AccumulatorAlias
        {
            MicroReg    source;
            MicroOpBits width;
        };
        std::vector<Reduction>               reductions;
        std::map<uint32_t, AccumulatorAlias> accAlias;       // temporary -> the register it was copied from
        std::map<uint32_t, uint32_t>         copyMentions;   // copies into and out of temporaries, per register
        std::set<uint32_t>                   pendingCarried; // registers whose temporary has not been written back
        // A temporary that was copied onward: it still holds the register's value, for reading by a
        // compare, until the register is updated or written back.
        std::map<uint32_t, MicroReg> snapshots;
        const auto                   dropSnapshots = [&](MicroReg target) {
            std::erase_if(snapshots, [&](const auto& entry) { return entry.second == target; });
        };
        // The register a temporary stands for, or the register itself when it may start a reduction.
        const auto accumulatorTarget = [&](MicroReg reg, MicroReg& target, uint32_t& mentions) {
            if (!reg.isVirtualInt())
                return false;
            if (const auto it = accAlias.find(reg.packed); it != accAlias.end())
            {
                target   = it->second.source;
                mentions = 0;
                return true;
            }
            target   = reg;
            mentions = 1;
            return reg != counter && !ints.contains(reg.packed) && !floats.contains(reg.packed) && !exactValues.contains(reg.packed) && !wideValues.contains(reg.packed) && definedInBody(reg);
        };
        // Finds or creates the reduction of `reg`; false when it was seen with another operation.
        const auto reductionOf = [&](MicroReg reg, MicroOp scalarOp, MicroOp vecOp, bool wide, uint32_t mentions, uint32_t& out, ReductionSelect select = ReductionSelect::None, MicroOpBits resultBits = MicroOpBits::Zero) {
            if (resultBits == MicroOpBits::Zero)
                resultBits = wide ? MicroOpBits::B64 : MicroOpBits::B32;
            for (uint32_t i = 0; i < reductions.size(); ++i)
                if (reductions[i].reg == reg)
                {
                    out = i;
                    reductions[i].mentions += mentions;
                    return reductions[i].vecOp == vecOp && reductions[i].wide == wide && reductions[i].select == select && reductions[i].resultBits == resultBits;
                }
            if (reductions.size() >= 4)
                return false;
            reductions.push_back({reg, scalarOp, vecOp, wide, mentions, select, resultBits});
            out = static_cast<uint32_t>(reductions.size() - 1);
            return true;
        };
        const auto operandOf = [&](const FloatInfo& info, uint32_t position) {
            if (info.kind == FloatKind::Lane)
            {
                lanes[info.lane].lastUsed = position;
                return Operand{true, info.lane};
            }
            return splatOperand(info);
        };
        // The statement computes a new lane, which `reg` holds from here on.
        const auto useOperand = [&](const Operand& operand, uint32_t position) {
            if (operand.isLane)
                lanes[operand.index].lastUsed = position;
        };
        // A narrow store masks only what may exceed its element, and the product of two values a signed
        // word holds takes the cheaper word multiply: both ask for the largest value of a lane.
        const auto maxOf = [&](const Operand& operand) -> uint64_t {
            if (operand.isLane)
                return lanes[operand.index].most;
            return splats[operand.index].immediate ? splats[operand.index].value & UINT32_MAX : UINT32_MAX;
        };
        const auto boundResult = [&](Statement& statement) {
            uint64_t most = UINT32_MAX;
            if (statement.kind == Statement::Kind::Load)
            {
                const Access& access = accesses[statement.access];
                if (access.bytes < sizeof(uint32_t) && !access.isSigned)
                    most = (uint64_t{1} << access.bytes * 8) - 1;
            }
            else if (statement.kind == Statement::Kind::Shift)
            {
                if (statement.op == MicroOp::VecShiftRight32)
                    most = maxOf(statement.lhs) >> statement.imm;
                else if (statement.op == MicroOp::VecShiftLeft32)
                    most = maxOf(statement.lhs) << statement.imm;
            }
            else if (statement.kind == Statement::Kind::Binary)
            {
                const uint64_t lhs = maxOf(statement.lhs);
                const uint64_t rhs = maxOf(statement.rhs);
                switch (statement.op)
                {
                    case MicroOp::VecAdd32: most = lhs + rhs; break;
                    case MicroOp::VecAnd:
                    case MicroOp::VecMinU32: most = std::min(lhs, rhs); break;
                    case MicroOp::VecOr:
                    case MicroOp::VecXor: most = (uint64_t{1} << std::bit_width(lhs | rhs)) - 1; break;
                    case MicroOp::VecMul32:
                        most = lhs * rhs;
                        if (std::max(lhs, rhs) <= static_cast<uint64_t>(std::numeric_limits<int16_t>::max()))
                            statement.op = MicroOp::VecMaddS16;
                        break;
                    default: break;
                }
            }
            return std::min<uint64_t>(most, UINT32_MAX);
        };
        const auto newLane = [&](Statement statement, uint32_t position) {
            if (statement.kind != Statement::Kind::Load)
                useOperand(statement.lhs, position);
            if (statement.kind == Statement::Kind::Binary || statement.kind == Statement::Kind::Select)
                useOperand(statement.rhs, position);
            if (statement.kind == Statement::Kind::Select)
                useOperand(statement.mask, position);
            const uint64_t most = bits == MicroOpBits::B32 ? boundResult(statement) : UINT32_MAX;
            lanes.push_back({.defined = position, .lastUsed = position, .most = most});
            statement.lane = static_cast<uint32_t>(lanes.size() - 1);
            statements.push_back(statement);
            return Operand{true, statement.lane};
        };
        const auto defineLaneFrom = [&](MicroReg reg, const Statement& statement, uint32_t position) {
            FloatInfo result;
            result.kind = FloatKind::Lane;
            result.lane = newLane(statement, position).index;
            defineLane(reg, result);
        };
        const auto defineBinaryLane = [&](MicroReg reg, MicroOp op, const FloatInfo& lhs, const FloatInfo& rhs, uint32_t position) {
            Statement statement;
            statement.kind = Statement::Kind::Binary;
            statement.op   = op;
            statement.lhs  = operandOf(lhs, position);
            statement.rhs  = operandOf(rhs, position);
            defineLaneFrom(reg, statement, position);
        };
        const auto accumulate = [&](uint32_t reduction, const FloatInfo& value, uint32_t position, MicroOp operation = MicroOp::Add) {
            if (value.kind != FloatKind::Lane)
                return false;
            dropSnapshots(reductions[reduction].reg);
            Statement statement;
            statement.kind = Statement::Kind::Accumulate;
            statement.op   = operation == MicroOp::Add ? reductions[reduction].vecOp : operation;
            statement.lane = reduction;
            statement.lhs  = operandOf(value, position);
            statements.push_back(statement);
            return true;
        };
        const auto isFloatReduction = [&](MicroReg target, MicroReg term, MicroOp operation) {
            return cfg.math.unsafe && operation == MicroOp::FloatAdd && target.isVirtualFloat() &&
                   !floats.contains(target.packed) && definedInBody(target) && isLane(term);
        };
        const auto accumulateFloat = [&](MicroReg target, MicroReg term, MicroOpBits width, uint32_t position) {
            uint32_t mentions = 1;
            if (const auto alias = accAlias.find(target.packed); alias != accAlias.end())
            {
                if (alias->second.width != width)
                    return false;
                target   = alias->second.source;
                mentions = 0;
            }
            FloatInfo  value;
            uint32_t   reduction = 0;
            const bool wide      = width == MicroOpBits::B64;
            return (wide || width == MicroOpBits::B32) && setBits(width) && floatInfo(term, value) &&
                   reductionOf(target, MicroOp::FloatAdd, wide ? MicroOp::VecAddF64 : MicroOp::VecAddF32, wide, mentions, reduction) &&
                   accumulate(reduction, value, position);
        };
        // The address of one access, from either addressing form.
        const auto pushAccess = [&](const IntInfo& base, MicroReg lin, bool tripled, uint64_t scale, int64_t disp, bool store, uint32_t position, uint32_t bytes, uint32_t& out) {
            if (!bytes)
                bytes = getNumBytes(bits);
            const uint64_t step = tripled ? 3 * scale : scale;
            if (disp > (1 << 28) || disp < -(1 << 28))
                return false;
            // A wider lane reads the byte of a group of two to four; every other access walks its elements.
            const bool strided = widened && !store && bytes == 1 && step >= 2 && step <= 4;
            if (widened ? !strided && step != bytes : scale != bytes)
                return false;
            if (lin.isValid() && step != getNumBytes(bits))
                return false;
            accesses.push_back({.base = baseIndex(base, lin), .disp = disp, .store = store, .position = position, .tripled = tripled, .bytes = bytes, .step = static_cast<uint32_t>(step)});
            out = static_cast<uint32_t>(accesses.size() - 1);
            return true;
        };
        const auto addAccess = [&](const IntInfo& base, MicroReg index, uint64_t scale, int64_t disp, bool store, uint32_t position, uint32_t& out, uint32_t bytes = 0) {
            IntInfo indexInfo;
            if (base.kind != IntKind::Invariant || !intInfo(index, indexInfo) ||
                (indexInfo.kind != IntKind::Counter && indexInfo.kind != IntKind::Index && indexInfo.kind != IntKind::LinIndex && indexInfo.kind != IntKind::Triple &&
                 indexInfo.kind != IntKind::Scaled))
                return false;
            if (indexInfo.kind == IntKind::Scaled)
                scale *= indexInfo.scale;
            return pushAccess(base, indexInfo.kind == IntKind::LinIndex ? indexInfo.root : MicroReg::invalid(), indexInfo.kind == IntKind::Triple, scale, disp, store, position, bytes, out);
        };
        const auto addressOf = [&](MicroReg reg, int64_t extra, bool store, uint32_t position, uint32_t& out, uint32_t bytes = 0) {
            IntInfo info;
            if (!intInfo(reg, info) || info.kind != IntKind::Address)
                return false;
            IntInfo base;
            base.kind  = IntKind::Invariant;
            base.root  = info.root;
            base.reloc = info.reloc;
            // The pointer was built from a base and an index at its definition; rebuild its record.
            return pushAccess(base, info.lin, info.tripled, info.scale, info.disp + extra, store, position, bytes, out);
        };
        // The address a load reads: indexed when `amc`, else a register and the displacement in
        // operand `dispIndex`.
        const auto loadedFrom = [&](const IntInfo& base, const MicroInstrOperand* ops, bool amc, uint32_t dispIndex, uint32_t position, uint32_t& out, uint32_t bytes = 0) {
            if (amc)
                return addAccess(base, ops[2].reg, ops[5].valueU64, static_cast<int64_t>(ops[6].valueU64), false, position, out, bytes);
            return addressOf(ops[1].reg, static_cast<int64_t>(ops[dispIndex].valueU64), false, position, out, bytes);
        };

        // Repeats a pure integer computation of loop-invariant values on a fresh register:
        // LoadRegReg dst = a; LoadRegImm dst = imm; OpBinaryRegImm dst = a op imm;
        // OpBinaryRegReg dst = a op b; a sign or zero extension dst = ext(a).
        const auto cloneInvariant = [&](MicroInstrOpcode kind, MicroReg dst, MicroOpBits width, MicroReg a, MicroReg b, MicroOp operation, uint64_t immediate, bool twoAddress, uint64_t scale = 0) {
            switch (operation)
            {
                case MicroOp::Move:
                case MicroOp::Add:
                case MicroOp::Subtract:
                case MicroOp::And:
                case MicroOp::Or:
                case MicroOp::Xor:
                case MicroOp::MultiplySigned:
                case MicroOp::MultiplyUnsigned:
                case MicroOp::ShiftLeft:
                case MicroOp::ShiftRight:
                case MicroOp::ShiftArithmeticLeft:
                case MicroOp::ShiftArithmeticRight:
                    break;
                default:
                    return false;
            }
            if (nextInt >= MicroReg::K_MAX_INDEX - 1 || invClones.size() > 24)
                return false;
            const MicroReg fresh = MicroReg::virtualIntReg(nextInt++);
            if (twoAddress)
            {
                // Two-address forms start from a copy of the destination's current value.
                InvClone copy;
                copy.op            = MicroInstrOpcode::LoadRegReg;
                copy.count         = 3;
                copy.ops[0].reg    = fresh;
                copy.ops[1].reg    = a;
                copy.ops[2].opBits = width;
                invClones.push_back(copy);
            }
            InvClone clone;
            clone.op = kind;
            switch (kind)
            {
                case MicroInstrOpcode::LoadRegReg:
                    clone.count         = 3;
                    clone.ops[0].reg    = fresh;
                    clone.ops[1].reg    = a;
                    clone.ops[2].opBits = width;
                    break;
                case MicroInstrOpcode::LoadRegImm:
                    clone.count         = 3;
                    clone.ops[0].reg    = fresh;
                    clone.ops[1].opBits = width;
                    clone.ops[2].setImmediateValue(ApInt(immediate, 64));
                    break;
                case MicroInstrOpcode::OpBinaryRegImm:
                    clone.count          = 4;
                    clone.ops[0].reg     = fresh;
                    clone.ops[1].opBits  = width;
                    clone.ops[2].microOp = operation;
                    clone.ops[3].setImmediateValue(ApInt(immediate, 64));
                    break;
                case MicroInstrOpcode::OpBinaryRegReg:
                    clone.count          = 4;
                    clone.ops[0].reg     = fresh;
                    clone.ops[1].reg     = b;
                    clone.ops[2].opBits  = width;
                    clone.ops[3].microOp = operation;
                    break;
                case MicroInstrOpcode::LoadSignedExtRegReg:
                case MicroInstrOpcode::LoadZeroExtRegReg:
                    clone.count         = 4;
                    clone.ops[0].reg    = fresh;
                    clone.ops[1].reg    = a;
                    clone.ops[2].opBits = MicroOpBits::B64;
                    clone.ops[3].opBits = MicroOpBits::B32;
                    break;
                case MicroInstrOpcode::LoadAddrAmcRegMem:
                    clone.count           = 7;
                    clone.ops[0].reg      = fresh;
                    clone.ops[1].reg      = a;
                    clone.ops[2].reg      = b;
                    clone.ops[3].opBits   = MicroOpBits::B64;
                    clone.ops[4].opBits   = MicroOpBits::B64;
                    clone.ops[5].valueU64 = scale;
                    clone.ops[6].valueU64 = immediate;
                    break;
                default:
                    return false;
            }
            invClones.push_back(clone);
            IntInfo info;
            info.kind = IntKind::Invariant;
            info.root = fresh;
            defineInt(dst, info);
            return true;
        };

        // Reads an invariant address once ahead of the loops, on a fresh register.
        const auto cloneInvariantLoad = [&](MicroInstrOpcode kind, MicroReg dst, MicroOpBits width, MicroReg base, MicroReg index, uint64_t scale, int64_t disp) {
            if (invLoads.size() >= 4 || invClones.size() > 24 || nextInt >= MicroReg::K_MAX_INDEX - 1 || nextFloat >= MicroReg::K_MAX_INDEX - 1)
                return false;
            if (disp > (1 << 28) || disp < -(1 << 28) || (width != MicroOpBits::B32 && width != MicroOpBits::B64))
                return false;
            const bool     isFloat = dst.isVirtualFloat();
            const MicroReg fresh   = isFloat ? MicroReg::virtualFloatReg(nextFloat++) : MicroReg::virtualIntReg(nextInt++);
            InvClone       clone;
            clone.op = kind;
            if (kind == MicroInstrOpcode::LoadRegMem)
            {
                clone.count           = 4;
                clone.ops[0].reg      = fresh;
                clone.ops[1].reg      = base;
                clone.ops[2].opBits   = width;
                clone.ops[3].valueU64 = static_cast<uint64_t>(disp);
            }
            else
            {
                clone.count           = 7;
                clone.ops[0].reg      = fresh;
                clone.ops[1].reg      = base;
                clone.ops[2].reg      = index;
                clone.ops[3].opBits   = width;
                clone.ops[4].opBits   = MicroOpBits::B64;
                clone.ops[5].valueU64 = scale;
                clone.ops[6].valueU64 = static_cast<uint64_t>(disp);
            }
            invClones.push_back(clone);
            invLoads.push_back({base, index, scale, disp, getNumBytes(width)});
            if (isFloat)
            {
                FloatInfo info;
                info.kind = FloatKind::Invariant;
                info.root = fresh;
                defineLane(dst, info);
            }
            else
            {
                IntInfo info;
                info.kind = IntKind::Invariant;
                info.root = fresh;
                defineInt(dst, info);
            }
            return true;
        };

        // The packed form of an integer operation that wraps in the lane width.
        const auto integerVectorOp = [](MicroOp operation, bool wide, MicroOp& out) {
            switch (operation)
            {
                case MicroOp::Add: out = wide ? MicroOp::VecAdd64 : MicroOp::VecAdd32; return true;
                case MicroOp::Subtract: out = wide ? MicroOp::VecSub64 : MicroOp::VecSub32; return true;
                case MicroOp::And: out = MicroOp::VecAnd; return true;
                case MicroOp::Or: out = MicroOp::VecOr; return true;
                case MicroOp::Xor: out = MicroOp::VecXor; return true;
                case MicroOp::MultiplySigned:
                case MicroOp::MultiplyUnsigned: out = MicroOp::VecMul32; return !wide;
                default: return false;
            }
        };

        // The packed form of a float operation on 32-bit or 64-bit lanes.
        const auto floatVectorOp = [](MicroOp operation, MicroOpBits width, MicroOp& out) {
            const bool wide = width == MicroOpBits::B64;
            switch (operation)
            {
                case MicroOp::FloatAdd: out = wide ? MicroOp::VecAddF64 : MicroOp::VecAddF32; return true;
                case MicroOp::FloatSubtract: out = wide ? MicroOp::VecSubF64 : MicroOp::VecSubF32; return true;
                case MicroOp::FloatMultiply: out = wide ? MicroOp::VecMulF64 : MicroOp::VecMulF32; return true;
                case MicroOp::FloatDivide: out = wide ? MicroOp::VecDivF64 : MicroOp::VecDivF32; return true;
                // The packed forms choose the same operand as the scalar ones on a NaN or on two zeros.
                case MicroOp::FloatMin: out = wide ? MicroOp::VecMinF64 : MicroOp::VecMinF32; return true;
                case MicroOp::FloatMax: out = wide ? MicroOp::VecMaxF64 : MicroOp::VecMaxF32; return true;
                case MicroOp::FloatAnd: out = MicroOp::VecAnd; return true;
                case MicroOp::FloatXor: out = MicroOp::VecXor; return true;
                default: return false;
            }
        };

        // The packed form of an integer operation of any lane width, wrapping in that width.
        const auto laneVectorOp = [](MicroOp operation, MicroOpBits width, MicroOp& out) {
            switch (operation)
            {
                case MicroOp::Add: out = width == MicroOpBits::B8 ? MicroOp::VecAdd8 : (width == MicroOpBits::B16 ? MicroOp::VecAdd16 : (width == MicroOpBits::B32 ? MicroOp::VecAdd32 : MicroOp::VecAdd64)); return true;
                case MicroOp::Subtract: out = width == MicroOpBits::B8 ? MicroOp::VecSub8 : (width == MicroOpBits::B16 ? MicroOp::VecSub16 : (width == MicroOpBits::B32 ? MicroOp::VecSub32 : MicroOp::VecSub64)); return true;
                case MicroOp::And: out = MicroOp::VecAnd; return true;
                case MicroOp::Or: out = MicroOp::VecOr; return true;
                case MicroOp::Xor: out = MicroOp::VecXor; return true;
                case MicroOp::MultiplySigned:
                case MicroOp::MultiplyUnsigned:
                    // The low half of a product wraps in the lane width; no packed byte or 64-bit product exists.
                    out = width == MicroOpBits::B16 ? MicroOp::VecMul16 : MicroOp::VecMul32;
                    return width == MicroOpBits::B16 || width == MicroOpBits::B32;
                default: return false;
            }
        };

        // The value of a register set once, before the loop, to a constant.
        const auto constantOf = [&](MicroReg reg) -> std::optional<uint64_t> {
            if (!reg.isVirtualInt() || definedInBody(reg))
                return std::nullopt;
            std::optional<uint64_t> found;
            uint32_t                defCount = 0;
            for (uint32_t i = 0; i < order.size(); ++i)
            {
                if (i > header && i <= jump)
                    continue;
                const MicroInstr* def = storage.ptr(order[i]);
                if (!def || !defsRegister(*def, operands, context.encoder, reg))
                    continue;
                ++defCount;
                const auto* defOps = def->ops(operands);
                if (i < header && defOps && !relocsBySlot.contains(order[i].get()))
                {
                    if (def->op == MicroInstrOpcode::ClearReg)
                        found = 0;
                    else if (def->op == MicroInstrOpcode::LoadRegImm && !defOps[2].hasWideImmediateValue() && (defOps[1].opBits == MicroOpBits::B32 || defOps[1].opBits == MicroOpBits::B64))
                        found = defOps[2].valueU64 & getBitsMask(defOps[1].opBits);
                }
            }
            return defCount == 1 ? found : std::nullopt;
        };
        const auto holdsConstant = [&](MicroReg reg, uint32_t value) {
            const auto constant = constantOf(reg);
            return constant && static_cast<uint32_t>(*constant) == value;
        };

        // The 32-bit sum or difference of two extended lanes, or of one and a constant of its range.
        // The exact result needs one bit more than a lane, so no lane can stand for it yet.
        const auto combineExact = [&](const Copy& inst, uint32_t position) {
            // An addition of a constant may have become a 32-bit address computation.
            const auto*       ops     = inst.ops;
            const bool        address = inst.op == MicroInstrOpcode::LoadAddrRegMem;
            const bool        twoRegs = inst.op == MicroInstrOpcode::OpBinaryRegReg;
            const MicroReg    source  = ops[address ? 1 : 0].reg;
            const ExactValue* lhs     = ops[0].reg.isVirtualInt() && ops[0].reg != counter && source.isVirtualInt() ? exactValue(source, false) : nullptr;
            if (!lhs || relocsBySlot.contains(inst.ref.get()) || ops[address || twoRegs ? 2 : 1].opBits != MicroOpBits::B32)
                return false;
            const MicroOp operation = address ? MicroOp::Add : ops[twoRegs ? 3 : 2].microOp;
            if (operation != MicroOp::Add && operation != MicroOp::Subtract)
                return false;
            ExactValue result;
            result.combined  = true;
            result.isSigned  = lhs->isSigned;
            result.subtracts = operation == MicroOp::Subtract;
            result.lhs       = lhs->lhs;
            if (!twoRegs)
            {
                if (ops[3].hasWideImmediateValue())
                    return false;
                const int32_t constant = static_cast<int32_t>(static_cast<uint32_t>(ops[3].valueU64));
                const int32_t range    = 1 << getNumBits(bits);
                int32_t       value    = constant;
                if (!result.isSigned && value < 0)
                {
                    if (value <= -range)
                        return false;
                    result.subtracts = !result.subtracts;
                    value            = -value;
                }
                if (result.isSigned ? value < -range / 2 || value >= range / 2 : value >= range)
                    return false;
                result.rhs = splatImmediate(static_cast<uint64_t>(static_cast<int64_t>(value)) & getBitsMask(bits));
            }
            else
            {
                const ExactValue* rhs = ops[1].reg.isVirtualInt() ? exactValue(ops[1].reg, false) : nullptr;
                if (!rhs || rhs->isSigned != result.isSigned)
                    return false;
                result.rhs                       = rhs->lhs;
                lanes[result.rhs.index].lastUsed = position;
            }
            lanes[result.lhs.index].lastUsed = position;
            defineCombined(ops[0].reg, result);
            return true;
        };

        // `cmp x, C; d = C if cond` where d and x hold one combined value and C bounds the lane range.
        // The clamp that completes the range turns the value into a lane: the saturating operation.
        const auto clampExact = [&](const Copy& compare, const Copy& select, uint32_t position) {
            const auto* ops = compare.ops;
            const auto* sel = select.ops; // dst, src, cond, opBits
            if (select.op != MicroInstrOpcode::LoadCondRegReg || relocsBySlot.contains(compare.ref.get()) || relocsBySlot.contains(select.ref.get()) || ops[1].opBits != MicroOpBits::B32 ||
                sel[3].opBits != MicroOpBits::B32 || ops[2].hasWideImmediateValue() || !sel[0].reg.isVirtualInt())
                return false;
            // A value already clamped is the extension of its lane, which another clamp leaves alone.
            const bool        combined = exactValue(sel[0].reg, true) != nullptr;
            const ExactValue* compared = exactValue(ops[0].reg, combined);
            const ExactValue* target   = exactValue(sel[0].reg, combined);
            if (!compared || !target || compared->isSigned != target->isSigned || compared->subtracts != target->subtracts || compared->aboveLow != target->aboveLow ||
                compared->belowHigh != target->belowHigh || compared->lhs.index != target->lhs.index || compared->rhs.isLane != target->rhs.isLane || compared->rhs.index != target->rhs.index)
                return false;
            const uint32_t bound = static_cast<uint32_t>(ops[2].valueU64);
            if (!holdsConstant(sel[1].reg, bound))
                return false;

            bool wantMin       = false;
            bool signedCompare = false;
            switch (sel[2].cpuCond)
            {
                case MicroCond::Less:
                case MicroCond::LessOrEqual: signedCompare = true; break;
                case MicroCond::Greater:
                case MicroCond::GreaterOrEqual:
                    signedCompare = true;
                    wantMin       = true;
                    break;
                case MicroCond::Below:
                case MicroCond::BelowOrEqual: break;
                case MicroCond::Above:
                case MicroCond::AboveOrEqual: wantMin = true; break;
                default: return false;
            }

            // Only an unsigned element or the sum of two reads the same in both orders.
            ExactValue result = *target;
            if (!signedCompare && (result.isSigned || result.subtracts))
                return false;
            const uint32_t range = 1u << getNumBits(bits);
            const uint32_t low   = result.isSigned ? 0u - range / 2 : 0u;
            const uint32_t high  = result.isSigned ? range / 2 - 1 : range - 1;
            if (bound != (wantMin ? high : low))
                return false;
            if (!combined)
                return true;
            (wantMin ? result.belowHigh : result.aboveLow) = true;

            // An unsigned sum cannot fall below the range, nor an unsigned difference rise above it.
            const bool complete              = (result.aboveLow || (!result.isSigned && !result.subtracts)) && (result.belowHigh || (!result.isSigned && result.subtracts));
            lanes[result.lhs.index].lastUsed = position;
            if (result.rhs.isLane)
                lanes[result.rhs.index].lastUsed = position;
            if (!complete)
            {
                defineCombined(sel[0].reg, result);
                return true;
            }

            const bool byte = bits == MicroOpBits::B8;
            Statement  statement;
            statement.kind = Statement::Kind::Binary;
            if (result.isSigned)
                statement.op = result.subtracts ? (byte ? MicroOp::VecSatSubS8 : MicroOp::VecSatSubS16) : (byte ? MicroOp::VecSatAddS8 : MicroOp::VecSatAddS16);
            else
                statement.op = result.subtracts ? (byte ? MicroOp::VecSatSubU8 : MicroOp::VecSatSubU16) : (byte ? MicroOp::VecSatAddU8 : MicroOp::VecSatAddU16);
            statement.lhs = result.lhs;
            statement.rhs = result.rhs;
            lanes.push_back({position, position});
            statement.lane = static_cast<uint32_t>(lanes.size() - 1);
            statements.push_back(statement);
            FloatInfo lane;
            lane.kind = FloatKind::Lane;
            lane.lane = statement.lane;
            defineLane(sel[0].reg, lane);
            ExactValue extension;
            extension.isSigned             = result.isSigned;
            extension.lhs                  = Operand{true, statement.lane};
            exactValues[sel[0].reg.packed] = extension;
            return true;
        };

        const auto sameOperand = [](const Operand& a, const Operand& b) {
            return a.isLane == b.isLane && a.index == b.index;
        };

        // ---- Arithmetic on elements widened to twice their width. ----
        const auto binaryLane = [&](MicroOp op, const Operand& lhs, const Operand& rhs, uint32_t position) {
            Statement statement;
            statement.kind = Statement::Kind::Binary;
            statement.op   = op;
            statement.lhs  = lhs;
            statement.rhs  = rhs;
            return newLane(statement, position);
        };
        const auto shiftLane = [&](MicroOp op, const Operand& source, uint64_t count, uint32_t position) {
            Statement statement;
            statement.kind = Statement::Kind::Shift;
            statement.op   = op;
            statement.lhs  = source;
            statement.imm  = count;
            return newLane(statement, position);
        };
        // Records the interval of a result, or fails when the lanes cannot hold it. Lanes as
        // wide as the register hold any result, whose signed reading then is anything.
        const auto setRange = [&](WideValue& value, int64_t min, int64_t max) {
            value.min     = min;
            value.max     = max;
            value.clamped = false;
            value.product = false;
            if (bits == MicroOpBits::B8)
                return min >= 0 ? max <= 0xFFFF : min >= -0x8000 && max <= 0x7FFF;
            if (min < std::numeric_limits<int32_t>::min() || max > std::numeric_limits<int32_t>::max())
            {
                value.min     = std::numeric_limits<int32_t>::min();
                value.max     = std::numeric_limits<int32_t>::max();
                value.clamped = true;
            }
            return true;
        };
        std::map<std::pair<uint32_t, bool>, WideValue> widenedLanes;
        const auto                                     widenOperand = [&](const Operand& lane, bool isSigned, uint32_t position) {
            const auto known = lane.isLane ? widenedLanes.find({lane.index, isSigned}) : widenedLanes.end();
            if (known != widenedLanes.end())
                return known->second;

            const bool    byte  = bits == MicroOpBits::B8;
            const int64_t range = int64_t{1} << getNumBits(bits);
            WideValue     value;
            value.min = isSigned ? -range / 2 : 0;
            value.max = isSigned ? range / 2 - 1 : range - 1;
            if (!lane.isLane)
            {
                uint64_t constant = splats[lane.index].value;
                if (isSigned && constant >= static_cast<uint64_t>(range / 2))
                    constant -= static_cast<uint64_t>(range);
                value.min = value.max = static_cast<int64_t>(constant);
                value.low = value.high = splatImmediate(constant & getBitsMask(byte ? MicroOpBits::B16 : MicroOpBits::B32), true);
                return value;
            }

            // The element fills the top half of the wider lane and is shifted down with its
            // sign, or fills the bottom half under a zero.
            const Operand upper = isSigned ? lane : splatImmediate(0);
            value.low           = binaryLane(byte ? MicroOp::VecUnpackLo8 : MicroOp::VecUnpackLo16, lane, upper, position);
            value.high          = binaryLane(byte ? MicroOp::VecUnpackHi8 : MicroOp::VecUnpackHi16, lane, upper, position);
            if (isSigned)
            {
                const MicroOp op = byte ? MicroOp::VecShiftRightA16 : MicroOp::VecShiftRightA32;
                value.low        = shiftLane(op, value.low, getNumBits(bits), position);
                value.high       = shiftLane(op, value.high, getNumBits(bits), position);
            }
            widenedLanes[{lane.index, isSigned}] = value;
            return value;
        };
        const auto combineWide = [&](WideValue& result, MicroOp op, const WideValue& lhs, const WideValue& rhs, uint32_t position) {
            const bool byte = bits == MicroOpBits::B8;
            MicroOp    vectorOp;
            int64_t    min = 0;
            int64_t    max = 0;
            switch (op)
            {
                case MicroOp::Add:
                    vectorOp = byte ? MicroOp::VecAdd16 : MicroOp::VecAdd32;
                    min      = lhs.min + rhs.min;
                    max      = lhs.max + rhs.max;
                    break;
                case MicroOp::Subtract:
                    vectorOp = byte ? MicroOp::VecSub16 : MicroOp::VecSub32;
                    min      = lhs.min - rhs.max;
                    max      = lhs.max - rhs.min;
                    break;
                case MicroOp::MultiplySigned:
                case MicroOp::MultiplyUnsigned:
                {
                    vectorOp           = byte ? MicroOp::VecMul16 : MicroOp::VecMul32;
                    const auto corners = std::minmax({lhs.min * rhs.min, lhs.min * rhs.max, lhs.max * rhs.min, lhs.max * rhs.max});
                    min                = corners.first;
                    max                = corners.second;
                    if (sameOperand(lhs.low, rhs.low) && sameOperand(lhs.high, rhs.high))
                        min = std::max<int64_t>(min, 0);
                    break;
                }
                case MicroOp::And:
                case MicroOp::Or:
                case MicroOp::Xor:
                    if (lhs.min < 0 || rhs.min < 0)
                        return false;
                    vectorOp = op == MicroOp::And ? MicroOp::VecAnd : op == MicroOp::Or ? MicroOp::VecOr
                                                                                        : MicroOp::VecXor;
                    max      = op == MicroOp::And ? std::min(lhs.max, rhs.max) : (int64_t{1} << std::bit_width(static_cast<uint64_t>(lhs.max | rhs.max))) - 1;
                    break;
                default:
                    return false;
            }
            if (!setRange(result, min, max))
                return false;
            result.low  = binaryLane(vectorOp, lhs.low, rhs.low, position);
            result.high = binaryLane(vectorOp, lhs.high, rhs.high, position);
            return true;
        };
        const auto shiftWide = [&](WideValue& result, MicroOp op, const WideValue& source, uint64_t count, uint32_t position) {
            const bool     byte     = bits == MicroOpBits::B8;
            const uint32_t laneBits = getNumBits(bits) * 2;
            if (!count || count >= laneBits)
                return false;
            bool fits = false;
            switch (op)
            {
                case MicroOp::ShiftLeft:
                case MicroOp::ShiftArithmeticLeft:
                    fits = setRange(result, source.min * (int64_t{1} << count), source.max * (int64_t{1} << count));
                    op   = byte ? MicroOp::VecShiftLeft16 : MicroOp::VecShiftLeft32;
                    break;
                case MicroOp::ShiftArithmeticRight:
                    fits = setRange(result, source.min >> count, source.max >> count);
                    if (source.min < 0)
                        op = byte ? MicroOp::VecShiftRightA16 : MicroOp::VecShiftRightA32;
                    else
                        op = byte ? MicroOp::VecShiftRight16 : MicroOp::VecShiftRight32;
                    break;
                case MicroOp::ShiftRight:
                    // The sign bits a negative dword shifts in are only in lanes of that width.
                    if (source.min < 0 && byte)
                        return false;
                    fits = source.min < 0 ? setRange(result, 0, (int64_t{1} << (32 - count)) - 1) : setRange(result, source.min >> count, source.max >> count);
                    op   = byte ? MicroOp::VecShiftRight16 : MicroOp::VecShiftRight32;
                    break;
                default:
                    return false;
            }
            if (!fits)
                return false;
            result.low  = shiftLane(op, source.low, count, position);
            result.high = shiftLane(op, source.high, count, position);
            return true;
        };
        const auto wideOf = [&](MicroReg reg, WideValue& out, uint32_t position) {
            if (const auto it = wideValues.find(reg.packed); it != wideValues.end())
            {
                out = it->second;
                return true;
            }
            const auto it = exactValues.find(reg.packed);
            if (it == exactValues.end() || it->second.aboveLow || it->second.belowHigh || (bits != MicroOpBits::B8 && bits != MicroOpBits::B16))
                return false;
            const ExactValue exact = it->second;
            const WideValue  lhs   = widenOperand(exact.lhs, exact.isSigned, position);
            if (!exact.combined)
                out = lhs;
            else if (!combineWide(out, exact.subtracts ? MicroOp::Subtract : MicroOp::Add, lhs, widenOperand(exact.rhs, exact.isSigned, position), position))
                return false;
            out.whole = exact.whole || out.min >= 0;
            return true;
        };
        // The element a wide value is truncated to. Packing saturates, so a value outside the
        // element's range is cut to its low bits first.
        const auto narrowWide = [&](const WideValue& value, uint32_t position) {
            const bool    byte  = bits == MicroOpBits::B8;
            const int64_t range = int64_t{1} << getNumBits(bits);
            WideValue     cut   = value;
            MicroOp       pack  = byte ? MicroOp::VecPackUS16 : MicroOp::VecPackUS32;
            if (value.min >= -range / 2 && value.max < range / 2)
                pack = byte ? MicroOp::VecPackSS16 : MicroOp::VecPackSS32;
            else if (value.min < 0 || value.max >= range)
            {
                const Operand mask = splatImmediate(static_cast<uint64_t>(range - 1), true);
                cut.low            = binaryLane(MicroOp::VecAnd, value.low, mask, position);
                cut.high           = binaryLane(MicroOp::VecAnd, value.high, mask, position);
            }
            FloatInfo lane;
            lane.kind = FloatKind::Lane;
            lane.lane = binaryLane(pack, cut.low, cut.high, position).index;
            return lane;
        };
        // The upper doubleword of each pair, moved down. The halves of a broadcast are equal.
        const auto upperHalf = [&](const Operand& operand, uint32_t position) {
            return operand.isLane ? shiftLane(MicroOp::VecShiftRight64, operand, 32, position) : operand;
        };
        // The 64-bit product of an extended element and a constant its extension can stand for.
        const auto multiplyByConstant = [&](MicroReg dst, MicroReg source, MicroOp op, uint64_t constant, uint32_t position) {
            if (op != MicroOp::MultiplySigned && op != MicroOp::MultiplyUnsigned)
                return false;
            const auto extended = wideValues.find(source.packed);
            if (extended == wideValues.end() ? !isLane(source) : extended->second.product)
                return false;
            WideValue value;
            value.isSigned = extended != wideValues.end() && extended->second.isSigned;
            if (constant != (value.isSigned ? static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(constant))) : constant & UINT32_MAX))
                return false;
            value.product  = true;
            value.leftLow  = extended != wideValues.end() ? extended->second.low : Operand{true, floats.find(source.packed)->second.lane};
            value.rightLow = splatImmediate(constant & UINT32_MAX);
            useOperand(value.leftLow, position);
            defineWide(dst, value);
            return true;
        };
        // A dword element extended to 64 bits, or the product of two: a sum reads them, or a shift
        // that leaves the upper half of the product.
        const auto dwordStep = [&](const Copy& inst, uint32_t position) {
            const auto*    ops = inst.ops;
            const MicroReg dst = ops[0].reg;
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadRegReg:
                {
                    const auto source = wideValues.find(ops[1].reg.packed);
                    if (source == wideValues.end() || ops[2].opBits != MicroOpBits::B64)
                        return false;
                    const WideValue value = source->second;
                    defineWide(dst, value);
                    return true;
                }
                case MicroInstrOpcode::LoadZeroExtRegReg:
                case MicroInstrOpcode::LoadSignedExtRegReg:
                {
                    // A value extended again is read from its low half, the element.
                    const auto extended = wideValues.find(ops[1].reg.packed);
                    if (ops[2].opBits != MicroOpBits::B64 || ops[3].opBits != MicroOpBits::B32 || !ops[1].reg.isVirtualInt() ||
                        (extended == wideValues.end() ? !isLane(ops[1].reg) : extended->second.product))
                        return false;
                    WideValue value;
                    value.isSigned = inst.op == MicroInstrOpcode::LoadSignedExtRegReg;
                    value.low      = extended != wideValues.end() ? extended->second.low : Operand{true, floats.find(ops[1].reg.packed)->second.lane};
                    useOperand(value.low, position);
                    defineWide(dst, value);
                    return true;
                }
                case MicroInstrOpcode::OpBinaryRegReg:
                case MicroInstrOpcode::OpBinaryRegRegReg:
                {
                    const bool    three = inst.op == MicroInstrOpcode::OpBinaryRegRegReg;
                    const auto    lhs   = wideValues.find(ops[three ? 1 : 0].reg.packed);
                    const auto    rhs   = wideValues.find(ops[three ? 2 : 1].reg.packed);
                    const MicroOp op    = ops[three ? 4 : 3].microOp;
                    IntInfo       factor;
                    if (rhs == wideValues.end() && ops[three ? 3 : 2].opBits == MicroOpBits::B64 && intInfo(ops[three ? 2 : 1].reg, factor) && factor.kind == IntKind::Invariant)
                    {
                        const auto known    = constants.find(factor.root.packed);
                        const auto constant = known != constants.end() ? std::optional{known->second} : constantOf(factor.root);
                        return constant && multiplyByConstant(dst, ops[three ? 1 : 0].reg, op, *constant, position);
                    }
                    if (ops[three ? 3 : 2].opBits != MicroOpBits::B64 || (op != MicroOp::MultiplySigned && op != MicroOp::MultiplyUnsigned) || lhs == wideValues.end() ||
                        rhs == wideValues.end() || lhs->second.product || rhs->second.product || lhs->second.isSigned != rhs->second.isSigned)
                        return false;
                    WideValue value;
                    value.isSigned = lhs->second.isSigned;
                    value.product  = true;
                    value.leftLow  = lhs->second.low;
                    value.rightLow = rhs->second.low;
                    defineWide(dst, value);
                    return true;
                }
                case MicroInstrOpcode::OpBinaryRegImm:
                {
                    if (ops[1].opBits != MicroOpBits::B64 || ops[3].hasWideImmediateValue())
                        return false;
                    if (multiplyByConstant(dst, dst, ops[2].microOp, ops[3].valueU64, position))
                        return true;
                    // The upper half of a product, shifted further: a division by a constant.
                    const auto     found = wideValues.find(dst.packed);
                    const uint64_t count = ops[3].valueU64;
                    if (found == wideValues.end() || !found->second.product || (ops[2].microOp != MicroOp::ShiftRight && ops[2].microOp != MicroOp::ShiftArithmeticRight) || count < 32 || count > 63)
                        return false;
                    const WideValue product = found->second;
                    const bool      keeps   = ops[2].microOp == MicroOp::ShiftArithmeticRight;
                    if (keeps && !product.isSigned)
                        return false;
                    const MicroOp multiply = product.isSigned ? MicroOp::VecMulS32Wide : MicroOp::VecMulU32Wide;
                    const Operand even     = binaryLane(multiply, product.leftLow, product.rightLow, position);
                    const Operand odd      = binaryLane(multiply, shiftLane(MicroOp::VecShiftRight64, product.leftLow, 32, position), upperHalf(product.rightLow, position), position);
                    Statement     join;
                    join.kind = Statement::Kind::Binary;
                    join.op   = MicroOp::VecBlend32;
                    join.lhs  = shiftLane(MicroOp::VecShiftRight64, even, 32, position);
                    join.rhs  = odd;
                    join.imm  = 0xAA;
                    WideValue value;
                    value.isSigned = keeps;
                    value.low      = newLane(join, position);
                    if (count > 32)
                        value.low = shiftLane(keeps ? MicroOp::VecShiftRightA32 : MicroOp::VecShiftRight32, value.low, count - 32, position);
                    defineWide(dst, value);
                    return true;
                }
                default:
                    return false;
            }
        };
        // An instruction that computes on, copies or truncates a widened element. Returns false,
        // leaving nothing changed that matters, when it is none of these.
        const auto wideStep = [&](const Copy& inst, uint32_t position) {
            const auto* ops = inst.ops;
            if (!inst.count || !ops[0].reg.isVirtualInt() || ops[0].reg == counter || relocsBySlot.contains(inst.ref.get()))
                return false;
            if (bits == MicroOpBits::B32)
                return dwordStep(inst, position);
            if (bits != MicroOpBits::B8 && bits != MicroOpBits::B16)
                return false;
            const MicroReg dst        = ops[0].reg;
            const auto     isExtended = [&](MicroReg reg) {
                return reg.isVirtualInt() && (wideValues.contains(reg.packed) || exactValues.contains(reg.packed));
            };
            const auto immediate = [&](const MicroInstrOperand& operand, WideValue& out) {
                if (operand.hasWideImmediateValue())
                    return false;
                const int64_t value = static_cast<int32_t>(static_cast<uint32_t>(operand.valueU64));
                if (!setRange(out, value, value))
                    return false;
                out.whole = static_cast<int64_t>(operand.valueU64) == value;
                out.low = out.high = splatImmediate(static_cast<uint64_t>(value) & getBitsMask(bits == MicroOpBits::B8 ? MicroOpBits::B16 : MicroOpBits::B32), true);
                return true;
            };

            // A 32-bit operation clears the upper half of its register. A 64-bit one computes on whole
            // values, and its lanes hold the result only when 32 bits do.
            const auto defineResult = [&](WideValue& value, MicroOpBits width, bool wholeOperands) {
                if (width == MicroOpBits::B64 && (!wholeOperands || value.clamped))
                    return false;
                value.whole = width == MicroOpBits::B64 || value.min >= 0;
                defineWide(dst, value);
                return true;
            };

            WideValue lhs;
            WideValue rhs;
            WideValue result;
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadRegReg:
                {
                    if (ops[2].opBits == bits && wideValues.contains(ops[1].reg.packed))
                    {
                        const FloatInfo lane = narrowWide(wideValues.at(ops[1].reg.packed), position);
                        defineLane(dst, lane);
                        return true;
                    }
                    const auto source = wideValues.find(ops[1].reg.packed);
                    if (source == wideValues.end() || (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
                        return false;
                    result = source->second;
                    if (ops[2].opBits == MicroOpBits::B32)
                        result.whole = result.min >= 0;
                    defineWide(dst, result);
                    return true;
                }
                case MicroInstrOpcode::LoadZeroExtRegReg:
                case MicroInstrOpcode::LoadSignedExtRegReg:
                {
                    if (ops[2].opBits == MicroOpBits::B64 && ops[3].opBits == MicroOpBits::B32)
                    {
                        const bool        isSigned = inst.op == MicroInstrOpcode::LoadSignedExtRegReg;
                        const ExactValue* source   = exactValue(ops[1].reg, false);
                        if (source && isLane(ops[1].reg) && !source->aboveLow && !source->belowHigh && (isSigned || !source->isSigned))
                        {
                            ExactValue extension = *source;
                            extension.whole      = true;
                            defineLane(dst, floats.find(ops[1].reg.packed)->second);
                            exactValues[dst.packed] = extension;
                            return true;
                        }
                        if (!isExtended(ops[1].reg) || !wideOf(ops[1].reg, result, position) || (!isSigned && result.min < 0))
                            return false;
                        result.whole = true;
                        defineWide(dst, result);
                        return true;
                    }
                    // The value fits 32 bits, so one extended further reads the same.
                    if (ops[3].opBits != bits || (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
                        return false;
                    FloatInfo lane;
                    if (const auto source = wideValues.find(ops[1].reg.packed); source != wideValues.end())
                        lane = narrowWide(source->second, position);
                    else if (isLane(ops[1].reg))
                        lane = floats.find(ops[1].reg.packed)->second;
                    else
                        return false;
                    defineLane(dst, lane);
                    ExactValue extension;
                    extension.isSigned      = inst.op == MicroInstrOpcode::LoadSignedExtRegReg;
                    extension.whole         = ops[2].opBits == MicroOpBits::B64;
                    extension.lhs           = Operand{true, lane.lane};
                    exactValues[dst.packed] = extension;
                    return true;
                }
                case MicroInstrOpcode::OpBinaryRegReg:
                case MicroInstrOpcode::OpBinaryRegRegReg:
                {
                    const bool        three = inst.op == MicroInstrOpcode::OpBinaryRegRegReg;
                    const MicroReg    left  = ops[three ? 1 : 0].reg;
                    const MicroReg    right = ops[three ? 2 : 1].reg;
                    const MicroOpBits width = ops[three ? 3 : 2].opBits;
                    const MicroOp     op    = ops[three ? 4 : 3].microOp;
                    if ((width != MicroOpBits::B32 && width != MicroOpBits::B64) || !isExtended(left) || !isExtended(right) ||
                        !wideOf(left, lhs, position) || !wideOf(right, rhs, position) || !combineWide(result, op, lhs, rhs, position))
                        return false;
                    if (op == MicroOp::MultiplySigned || op == MicroOp::MultiplyUnsigned)
                    {
                        const auto fits = [](const WideValue& value) {
                            return value.min >= std::numeric_limits<int16_t>::min() && value.max <= std::numeric_limits<int16_t>::max();
                        };
                        const ExactValue* a = exactValue(left, false);
                        const ExactValue* b = exactValue(right, false);
                        if (bits == MicroOpBits::B8 && fits(lhs) && fits(rhs))
                        {
                            result.product   = true;
                            result.leftLow   = lhs.low;
                            result.leftHigh  = lhs.high;
                            result.rightLow  = rhs.low;
                            result.rightHigh = rhs.high;
                        }
                        else if (bits == MicroOpBits::B16 && a && b && a->isSigned && b->isSigned)
                        {
                            result.product  = true;
                            result.leftLow  = a->lhs;
                            result.rightLow = b->lhs;
                        }
                    }
                    return defineResult(result, width, lhs.whole && rhs.whole);
                }
                case MicroInstrOpcode::OpBinaryRegImm:
                case MicroInstrOpcode::OpBinaryRegRegImm:
                {
                    const bool        three   = inst.op == MicroInstrOpcode::OpBinaryRegRegImm;
                    const MicroReg    left    = ops[three ? 1 : 0].reg;
                    const MicroOp     op      = ops[three ? 3 : 2].microOp;
                    const auto&       operand = ops[three ? 4 : 3];
                    const MicroOpBits width   = ops[three ? 2 : 1].opBits;
                    if ((width != MicroOpBits::B32 && width != MicroOpBits::B64) || !isExtended(left) || operand.hasWideImmediateValue() || !wideOf(left, lhs, position))
                        return false;
                    const bool shift = op == MicroOp::ShiftLeft || op == MicroOp::ShiftArithmeticLeft || op == MicroOp::ShiftRight || op == MicroOp::ShiftArithmeticRight;
                    if (shift ? !shiftWide(result, op, lhs, operand.valueU64, position) : (!immediate(operand, rhs) || !combineWide(result, op, lhs, rhs, position)))
                        return false;
                    // The bits a logical shift brings down from the upper half are in no lane.
                    if (width == MicroOpBits::B64 && op == MicroOp::ShiftRight && lhs.min < 0)
                        return false;
                    return defineResult(result, width, lhs.whole && (shift || rhs.whole));
                }
                case MicroInstrOpcode::OpUnaryReg:
                {
                    const MicroOpBits width = ops[1].opBits;
                    if (ops[2].microOp != MicroOp::Negate || (width != MicroOpBits::B32 && width != MicroOpBits::B64) || !isExtended(dst))
                        return false;
                    const ExactValue* difference = exactValue(dst, true);
                    if (difference && width == MicroOpBits::B32 && difference->subtracts && difference->rhs.isLane && !difference->aboveLow && !difference->belowHigh)
                    {
                        // The opposite of a difference is the difference in the other order.
                        ExactValue opposite = *difference;
                        std::swap(opposite.lhs, opposite.rhs);
                        opposite.whole = false;
                        defineCombined(dst, opposite);
                        return true;
                    }
                    rhs.low = rhs.high = splatImmediate(0);
                    if (!wideOf(dst, lhs, position) || !combineWide(result, MicroOp::Subtract, rhs, lhs, position))
                        return false;
                    return defineResult(result, width, lhs.whole);
                }
                case MicroInstrOpcode::LoadAddrRegMem:
                    if (ops[2].opBits != MicroOpBits::B32 || !isExtended(ops[1].reg) || !wideOf(ops[1].reg, lhs, position) || !immediate(ops[3], rhs) ||
                        !combineWide(result, MicroOp::Add, lhs, rhs, position))
                        return false;
                    return defineResult(result, MicroOpBits::B32, false);
                case MicroInstrOpcode::LoadAddrAmcRegMem:
                {
                    // dst = base + index * scale + disp.
                    if (ops[3].opBits != MicroOpBits::B32 || !isExtended(ops[1].reg) || !isExtended(ops[2].reg) || !std::has_single_bit(ops[5].valueU64) ||
                        !wideOf(ops[1].reg, lhs, position) || !wideOf(ops[2].reg, rhs, position))
                        return false;
                    WideValue scaled = rhs;
                    if (ops[5].valueU64 != 1 && !shiftWide(scaled, MicroOp::ShiftLeft, rhs, std::countr_zero(ops[5].valueU64), position))
                        return false;
                    if (!combineWide(result, MicroOp::Add, lhs, scaled, position))
                        return false;
                    if (static_cast<uint32_t>(ops[6].valueU64))
                    {
                        const WideValue sum = result;
                        if (!immediate(ops[6], rhs) || !combineWide(result, MicroOp::Add, sum, rhs, position))
                            return false;
                    }
                    return defineResult(result, MicroOpBits::B32, false);
                }
                default:
                    return false;
            }
        };

        // `cmp x, y` with the conditional move or the condition byte that reads it, on elements and
        // values the loop does not change: a minimum, a maximum, an absolute value, a choice between
        // two values, or a lane of ones where the condition holds. A constant or a copy may be set
        // between the two. `None` leaves the compare to the reductions.
        enum class Taken : uint8_t
        {
            None,
            Done,
            Failed,
        };
        // `|a - b|` of two extended bytes or words: a compare that chooses between the difference and
        // its opposite. The result is itself an element, read unsigned.
        std::map<uint32_t, std::pair<Operand, Operand>> unsignedDistances;
        const auto                                      takeDistance = [&](uint32_t position, uint32_t& next) {
            const Copy& compare   = body[position];
            const auto* ops       = compare.ops;
            const bool  immediate = compare.op == MicroInstrOpcode::CmpRegImm;
            if ((!immediate && compare.op != MicroInstrOpcode::CmpRegReg) || (bits != MicroOpBits::B8 && bits != MicroOpBits::B16) || position + 1 >= body.size() ||
                body[position + 1].op != MicroInstrOpcode::LoadCondRegReg || ops[immediate ? 1 : 2].opBits != MicroOpBits::B32)
                return false;
            const auto* read       = body[position + 1].ops; // dst, src, cond, opBits
            const auto  difference = [&](MicroReg reg) {
                const ExactValue* value = exactValue(reg, true);
                return value && value->subtracts && value->rhs.isLane && !value->aboveLow && !value->belowHigh ? value : nullptr;
            };
            const ExactValue* kept  = difference(read[0].reg);
            const ExactValue* taken = difference(read[1].reg);
            if (!kept || !taken || kept->isSigned != taken->isSigned || !sameOperand(kept->lhs, taken->rhs) || !sameOperand(kept->rhs, taken->lhs) ||
                (read[3].opBits != MicroOpBits::B32 && read[3].opBits != MicroOpBits::B64))
                return false;

            // The two elements the condition orders.
            Operand first, second;
            if (immediate)
            {
                const ExactValue* compared = difference(ops[0].reg);
                if (!compared || ops[2].hasWideImmediateValue() || static_cast<uint32_t>(ops[2].valueU64) != 0)
                    return false;
                first  = compared->lhs;
                second = compared->rhs;
            }
            else
            {
                const ExactValue* a = exactValue(ops[0].reg, false);
                const ExactValue* b = exactValue(ops[1].reg, false);
                if (!a || !b || a->isSigned != kept->isSigned || b->isSigned != kept->isSigned)
                    return false;
                first  = a->lhs;
                second = b->lhs;
            }
            bool greater = false;
            switch (read[2].cpuCond)
            {
                case MicroCond::Greater:
                case MicroCond::GreaterOrEqual: greater = true; break;
                case MicroCond::Less:
                case MicroCond::LessOrEqual: break;
                case MicroCond::Above:
                case MicroCond::AboveOrEqual:
                    if (immediate || kept->isSigned)
                        return false;
                    greater = true;
                    break;
                case MicroCond::Below:
                case MicroCond::BelowOrEqual:
                    if (immediate || kept->isSigned)
                        return false;
                    break;
                default: return false;
            }
            if (!sameOperand(taken->lhs, greater ? first : second) || !sameOperand(taken->rhs, greater ? second : first))
                return false;

            const bool    byte     = bits == MicroOpBits::B8;
            const bool    isSigned = kept->isSigned;
            const Operand high     = binaryLane(isSigned ? (byte ? MicroOp::VecMaxS8 : MicroOp::VecMaxS16) : (byte ? MicroOp::VecMaxU8 : MicroOp::VecMaxU16), first, second, position);
            const Operand low      = binaryLane(isSigned ? (byte ? MicroOp::VecMinS8 : MicroOp::VecMinS16) : (byte ? MicroOp::VecMinU8 : MicroOp::VecMinU16), first, second, position);
            const Operand distance = binaryLane(byte ? MicroOp::VecSub8 : MicroOp::VecSub16, high, low, position);
            if (!isSigned)
                unsignedDistances[distance.index] = {first, second};
            const MicroReg dst = read[0].reg;
            FloatInfo      lane;
            lane.kind = FloatKind::Lane;
            lane.lane = distance.index;
            defineLane(dst, lane);
            ExactValue extension;
            extension.lhs           = distance;
            exactValues[dst.packed] = extension;
            next                    = position + 2;
            return true;
        };
        const auto takeCompare = [&](uint32_t position, uint32_t& next) {
            const Copy& inst      = body[position];
            const auto* ops       = inst.ops;
            const bool  amc       = inst.op == MicroInstrOpcode::CmpAmcReg || inst.op == MicroInstrOpcode::CmpAmcImm;
            const bool  memory    = amc || inst.op == MicroInstrOpcode::CmpMemReg || inst.op == MicroInstrOpcode::CmpMemImm;
            const bool  immediate = inst.op == MicroInstrOpcode::CmpRegImm || inst.op == MicroInstrOpcode::CmpMemImm || inst.op == MicroInstrOpcode::CmpAmcImm;
            if ((!memory && !immediate && inst.op != MicroInstrOpcode::CmpRegReg) || relocsBySlot.contains(inst.ref.get()))
                return Taken::None;

            uint32_t reader = position + 1;
            while (reader < body.size() && (body[reader].op == MicroInstrOpcode::LoadRegImm || body[reader].op == MicroInstrOpcode::LoadRegReg) && body[reader].ops[0].reg.isVirtualInt())
                ++reader;
            if (reader >= body.size() || (body[reader].op != MicroInstrOpcode::LoadCondRegReg && body[reader].op != MicroInstrOpcode::SetCondReg))
                return Taken::None;
            const auto* read   = body[reader].ops;
            const bool  select = body[reader].op == MicroInstrOpcode::LoadCondRegReg;

            // Operand positions of each form.
            const uint32_t widthAt = inst.op == MicroInstrOpcode::CmpRegImm || inst.op == MicroInstrOpcode::CmpMemImm ? 1 : amc && !immediate ? 4
                                                                                                                                              : 2;
            // An indexed compare names its address width, then its scale and displacement.
            const uint32_t    addressAt = 3;
            const uint32_t    scaleAt   = immediate ? 4 : 5;
            const uint32_t    valueAt   = inst.op == MicroInstrOpcode::CmpAmcImm ? 6 : inst.op == MicroInstrOpcode::CmpMemImm ? 3
                                                                                                                              : 2;
            const MicroReg    rightReg  = immediate ? MicroReg::invalid() : ops[amc ? 2 : 1].reg;
            const MicroOpBits compared  = ops[widthAt].opBits;
            MicroOpBits       width     = compared;
            if (immediate && ops[valueAt].hasWideImmediateValue())
                return Taken::None;
            uint64_t constant = immediate ? ops[valueAt].valueU64 & getBitsMask(compared) : 0;

            FloatInfo left, right;
            if ((!memory && !(ops[0].reg.isVirtualInt() && dataInfo(ops[0].reg, left))) || (!immediate && !(rightReg.isVirtualInt() && dataInfo(rightReg, right))))
                return Taken::None;
            if (!memory && left.kind != FloatKind::Lane && (immediate || right.kind != FloatKind::Lane))
                return Taken::None;
            MicroCond cond = select ? read[2].cpuCond : read[1].cpuCond;

            // Extended bytes or words compared in 32 bits: the elements compare the same way.
            if (compared == MicroOpBits::B32 && !memory && (bits == MicroOpBits::B8 || bits == MicroOpBits::B16))
            {
                const ExactValue* a = exactValue(ops[0].reg, false);
                const ExactValue* b = immediate ? nullptr : exactValue(rightReg, false);
                if (!a || (!immediate && (!b || b->isSigned != a->isSigned)))
                    return Taken::None;
                width = bits;
                if (immediate)
                {
                    const auto     value   = static_cast<int32_t>(constant);
                    const uint32_t laneMax = static_cast<uint32_t>(getBitsMask(bits));
                    const bool     fits    = a->isSigned ? value >= -static_cast<int32_t>(laneMax / 2) - 1 && value <= static_cast<int32_t>(laneMax / 2) : constant <= laneMax;
                    if (!fits)
                        return Taken::None;
                    constant &= getBitsMask(bits);
                }
                switch (cond)
                {
                    case MicroCond::Less: cond = a->isSigned ? cond : MicroCond::Below; break;
                    case MicroCond::LessOrEqual: cond = a->isSigned ? cond : MicroCond::BelowOrEqual; break;
                    case MicroCond::Greater: cond = a->isSigned ? cond : MicroCond::Above; break;
                    case MicroCond::GreaterOrEqual: cond = a->isSigned ? cond : MicroCond::AboveOrEqual; break;
                    case MicroCond::Below:
                    case MicroCond::BelowOrEqual:
                    case MicroCond::Above:
                    case MicroCond::AboveOrEqual:
                        // Two sign-extended elements keep their unsigned order in the element width.
                        break;
                    default: break;
                }
            }

            // A register the select reads may be a carried value, which only the reductions know.
            FloatInfo  keptInfo, takenInfo;
            const auto loadedConstant = [&](MicroReg reg) {
                for (uint32_t i = reader; i-- > position + 1;)
                    if (body[i].ops[0].reg == reg)
                        return true;
                return false;
            };
            if (select && ((!loadedConstant(read[0].reg) && !dataInfo(read[0].reg, keptInfo)) || (!loadedConstant(read[1].reg) && !dataInfo(read[1].reg, takenInfo))))
                return Taken::None;
            // The lanes stand for the bits the move copies only in their own width. A byte or a word moves
            // with its whole register, whose other bits no lane vouches for.
            const bool narrow = width == MicroOpBits::B8 || width == MicroOpBits::B16;
            if ((select && read[3].opBits != width && !(narrow && read[3].opBits == MicroOpBits::B32)) || !setBits(width))
                return Taken::None;

            Operand lhs, rhs;
            if (memory)
            {
                uint32_t access = 0;
                if (amc)
                {
                    IntInfo base;
                    if (ops[addressAt].opBits != MicroOpBits::B64 || !intInfo(ops[0].reg, base) ||
                        !addAccess(base, ops[1].reg, ops[scaleAt].valueU64, static_cast<int64_t>(ops[scaleAt + 1].valueU64), false, position, access))
                        return Taken::Failed;
                }
                else if (!addressOf(ops[0].reg, static_cast<int64_t>(ops[widthAt + 1].valueU64), false, position, access))
                    return Taken::Failed;
                Statement load;
                load.kind   = Statement::Kind::Load;
                load.access = access;
                lhs         = newLane(load, position);
            }
            else
                lhs = operandOf(left, position);
            rhs = immediate ? splatImmediate(constant) : operandOf(right, position);

            // The values between the compare and its reader are set after the compare read its operands.
            for (uint32_t i = position + 1; i < reader; ++i)
            {
                const auto* set = body[i].ops;
                if (body[i].op == MicroInstrOpcode::LoadRegReg)
                {
                    FloatInfo value;
                    if (relocsBySlot.contains(body[i].ref.get()) || set[0].reg == counter || getNumBits(set[2].opBits) < std::max(getNumBits(width), 32u) ||
                        exactValues.contains(set[1].reg.packed) || wideValues.contains(set[1].reg.packed) || !dataInfo(set[1].reg, value))
                        return Taken::Failed;
                    defineLane(set[0].reg, value);
                    continue;
                }
                if (relocsBySlot.contains(body[i].ref.get()) || set[0].reg == counter || set[2].hasWideImmediateValue() || (set[1].opBits != MicroOpBits::B32 && set[1].opBits != MicroOpBits::B64) ||
                    !cloneInvariant(MicroInstrOpcode::LoadRegImm, set[0].reg, set[1].opBits, MicroReg::invalid(), MicroReg::invalid(), MicroOp::Move, set[2].valueU64, false))
                    return Taken::Failed;
                constants[ints[set[0].reg.packed].root.packed] = set[2].valueU64;
            }

            Operand kept, taken;
            if (select)
            {
                if (!dataInfo(read[0].reg, keptInfo) || !dataInfo(read[1].reg, takenInfo))
                    return Taken::Failed;
                kept  = operandOf(keptInfo, reader);
                taken = operandOf(takenInfo, reader);
            }

            const bool wide     = width == MicroOpBits::B64;
            const bool isSigned = cond == MicroCond::Less || cond == MicroCond::LessOrEqual || cond == MicroCond::Greater || cond == MicroCond::GreaterOrEqual;
            const bool isEqual  = cond == MicroCond::Equal || cond == MicroCond::Zero || cond == MicroCond::NotEqual || cond == MicroCond::NotZero;
            const bool less     = cond == MicroCond::Less || cond == MicroCond::LessOrEqual || cond == MicroCond::Below || cond == MicroCond::BelowOrEqual;
            if (!isSigned && !isEqual && !less && cond != MicroCond::Above && cond != MicroCond::AboveOrEqual)
                return Taken::Failed;
            const auto extremum = [&](bool minimum) {
                if (width == MicroOpBits::B8)
                    return minimum ? (isSigned ? MicroOp::VecMinS8 : MicroOp::VecMinU8) : (isSigned ? MicroOp::VecMaxS8 : MicroOp::VecMaxU8);
                if (width == MicroOpBits::B16)
                    return minimum ? (isSigned ? MicroOp::VecMinS16 : MicroOp::VecMinU16) : (isSigned ? MicroOp::VecMaxS16 : MicroOp::VecMaxU16);
                return minimum ? (isSigned ? MicroOp::VecMinS32 : MicroOp::VecMinU32) : (isSigned ? MicroOp::VecMaxS32 : MicroOp::VecMaxU32);
            };
            const auto defineFrom = [&](const Operand& result) {
                FloatInfo info;
                info.kind = FloatKind::Lane;
                info.lane = result.index;
                defineLane(read[0].reg, info);
            };
            next = reader + 1;

            if (select && !isEqual && !wide)
            {
                // The smaller or the larger of the two compared values.
                const bool takesFirst = sameOperand(taken, lhs) && sameOperand(kept, rhs);
                if (takesFirst || (sameOperand(taken, rhs) && sameOperand(kept, lhs)))
                {
                    defineFrom(binaryLane(extremum(less == takesFirst), lhs, rhs, reader));
                    return Taken::Done;
                }
                // The value or its opposite, by its sign.
                const auto negates = [&](const Operand& operand) {
                    if (!operand.isLane)
                        return false;
                    const auto it = std::ranges::find_if(statements, [&](const Statement& statement) {
                        return statement.kind != Statement::Kind::Store && statement.kind != Statement::Kind::Accumulate && statement.lane == operand.index;
                    });
                    return it != statements.end() && it->kind == Statement::Kind::Binary &&
                           (it->op == MicroOp::VecSub8 || it->op == MicroOp::VecSub16 || it->op == MicroOp::VecSub32) && sameOperand(it->rhs, lhs) && !it->lhs.isLane &&
                           splats[it->lhs.index].immediate && !splats[it->lhs.index].widened && splats[it->lhs.index].value == 0;
                };
                if (isSigned && lhs.isLane && !rhs.isLane && splats[rhs.index].immediate && splats[rhs.index].value == 0 &&
                    (less ? negates(taken) && sameOperand(kept, lhs) : negates(kept) && sameOperand(taken, lhs)))
                {
                    Statement statement;
                    statement.kind = Statement::Kind::Unary;
                    statement.op   = width == MicroOpBits::B8 ? MicroOp::VecAbsS8 : width == MicroOpBits::B16 ? MicroOp::VecAbsS16
                                                                                                              : MicroOp::VecAbsS32;
                    statement.lhs  = lhs;
                    defineFrom(newLane(statement, reader));
                    return Taken::Done;
                }
            }

            // The mask of the condition, or of its opposite where that is the compare that exists.
            Operand mask;
            bool    inverted = false;
            if (isEqual)
            {
                const MicroOp op = width == MicroOpBits::B8 ? MicroOp::VecCmpEq8 : width == MicroOpBits::B16 ? MicroOp::VecCmpEq16
                                                                               : wide                        ? MicroOp::VecCmpEq64
                                                                                                             : MicroOp::VecCmpEq32;
                mask             = binaryLane(op, lhs, rhs, reader);
                inverted         = cond == MicroCond::NotEqual || cond == MicroCond::NotZero;
            }
            else if (isSigned)
            {
                const MicroOp op     = width == MicroOpBits::B8 ? MicroOp::VecCmpGtS8 : width == MicroOpBits::B16 ? MicroOp::VecCmpGtS16
                                                                                    : wide                        ? MicroOp::VecCmpGtS64
                                                                                                                  : MicroOp::VecCmpGtS32;
                const bool    strict = cond == MicroCond::Less || cond == MicroCond::Greater;
                // x <= y is not x > y, and x >= y is not y > x.
                const bool firstAbove = strict != less;
                mask                  = binaryLane(op, firstAbove ? lhs : rhs, firstAbove ? rhs : lhs, reader);
                inverted              = !strict;
            }
            else
            {
                // No unsigned compare exists: x >= y when the larger of the two is x.
                if (wide)
                    return Taken::Failed;
                const MicroOp op      = width == MicroOpBits::B8 ? MicroOp::VecCmpEq8 : width == MicroOpBits::B16 ? MicroOp::VecCmpEq16
                                                                                                                  : MicroOp::VecCmpEq32;
                const bool    strict  = cond == MicroCond::Below || cond == MicroCond::Above;
                const bool    minimum = strict != less;
                mask                  = binaryLane(op, binaryLane(extremum(minimum), lhs, rhs, reader), lhs, reader);
                inverted              = strict;
            }

            if (select)
            {
                Statement statement;
                statement.kind = Statement::Kind::Select;
                statement.op   = MicroOp::VecBlendVB;
                statement.lhs  = inverted ? taken : kept;
                statement.rhs  = inverted ? kept : taken;
                statement.mask = mask;
                defineFrom(newLane(statement, reader));
                return Taken::Done;
            }
            if (inverted)
                mask = binaryLane(MicroOp::VecXor, mask, splatImmediate(getBitsMask(width)), reader);
            ints.erase(read[0].reg.packed);
            floats.erase(read[0].reg.packed);
            exactValues.erase(read[0].reg.packed);
            wideValues.erase(read[0].reg.packed);
            conditions[read[0].reg.packed] = mask.index;
            return Taken::Done;
        };

        // `acc += value` where the value is computed from extended elements: the lanes of the value are
        // widened to those of the register. Products and words add up in pairs on the way.
        const auto takeExtendedSum = [&](const Copy& inst, uint32_t position) {
            const auto*    ops   = inst.ops; // acc, value, opBits, op
            const MicroReg value = ops[1].reg;
            const bool     wide  = ops[2].opBits == MicroOpBits::B64;
            const bool     adds  = ops[3].microOp == MicroOp::Add;
            const bool     dword = bits == MicroOpBits::B32;
            if (!value.isVirtualInt() || (!dword && bits != MicroOpBits::B8 && bits != MicroOpBits::B16) || (dword && !wide))
                return false;
            // A 32-bit operation clears the upper half of the register it leaves an element in.
            const auto known = wideValues.find(value.packed);
            const bool plain = known == wideValues.end() && isLane(value);
            if (dword ? known == wideValues.end() && !plain : known == wideValues.end() && !exactValues.contains(value.packed))
                return false;
            MicroReg accumulator;
            uint32_t mentions = 0;
            if (isLane(ops[0].reg) || !accumulatorTarget(ops[0].reg, accumulator, mentions))
                return false;

            // The terms, in lanes of 32 bits unless the element has them already.
            SmallVector<Operand, 4> terms;
            bool                    negative = true;
            if (dword)
            {
                WideValue extended;
                if (plain)
                    extended.low = Operand{true, floats.find(value.packed)->second.lane};
                else
                    extended = known->second;
                if (extended.product)
                {
                    const MicroOp multiply = extended.isSigned ? MicroOp::VecMulS32Wide : MicroOp::VecMulU32Wide;
                    const bool    square   = sameOperand(extended.leftLow, extended.rightLow);
                    const Operand left     = shiftLane(MicroOp::VecShiftRight64, extended.leftLow, 32, position);
                    const Operand right    = square ? left : upperHalf(extended.rightLow, position);
                    terms.push_back(binaryLane(multiply, extended.leftLow, extended.rightLow, position));
                    terms.push_back(binaryLane(multiply, left, right, position));
                }
                else
                {
                    const Operand upper = extended.isSigned ? shiftLane(MicroOp::VecShiftRightA32, extended.low, 31, position) : splatImmediate(0);
                    terms.push_back(binaryLane(MicroOp::VecUnpackLo32, extended.low, upper, position));
                    terms.push_back(binaryLane(MicroOp::VecUnpackHi32, extended.low, upper, position));
                }
            }
            else
            {
                const bool        byte  = bits == MicroOpBits::B8;
                const ExactValue* exact = exactValue(value, false);
                WideValue         sum;
                if (!byte && exact && exact->isSigned && !exact->aboveLow && !exact->belowHigh)
                {
                    if (wide && !exact->whole)
                        return false;
                    terms.push_back(binaryLane(MicroOp::VecMaddS16, exact->lhs, splatImmediate(1), position));
                }
                else
                {
                    if (!wideOf(value, sum, position) || (wide && !sum.whole))
                        return false;
                    negative             = sum.min < 0;
                    const int64_t lowest = std::numeric_limits<int16_t>::min();
                    const int64_t most   = std::numeric_limits<int16_t>::max();
                    // Two products may exceed a dword, which only a register of that width ignores.
                    const bool pairs = !wide || (sum.min >= std::numeric_limits<int32_t>::min() / 2 && sum.max <= std::numeric_limits<int32_t>::max() / 2);
                    if (sum.product && pairs)
                    {
                        terms.push_back(binaryLane(MicroOp::VecMaddS16, sum.leftLow, sum.rightLow, position));
                        if (byte)
                            terms.push_back(binaryLane(MicroOp::VecMaddS16, sum.leftHigh, sum.rightHigh, position));
                    }
                    else if (!byte)
                    {
                        terms.push_back(sum.low);
                        terms.push_back(sum.high);
                    }
                    else if (sum.min * 2 >= lowest && sum.max * 2 <= most)
                    {
                        const Operand both = binaryLane(MicroOp::VecAdd16, sum.low, sum.high, position);
                        terms.push_back(binaryLane(MicroOp::VecMaddS16, both, splatImmediate(1, true), position));
                    }
                    else if (sum.min >= lowest && sum.max <= most)
                    {
                        terms.push_back(binaryLane(MicroOp::VecMaddS16, sum.low, splatImmediate(1, true), position));
                        terms.push_back(binaryLane(MicroOp::VecMaddS16, sum.high, splatImmediate(1, true), position));
                    }
                    else
                    {
                        for (const Operand& half : {sum.low, sum.high})
                        {
                            terms.push_back(binaryLane(MicroOp::VecUnpackLo16, half, splatImmediate(0), position));
                            terms.push_back(binaryLane(MicroOp::VecUnpackHi16, half, splatImmediate(0), position));
                        }
                    }
                }
            }

            uint32_t index = 0;
            if (!reductionOf(accumulator, MicroOp::Add, wide ? MicroOp::VecAdd64 : MicroOp::VecAdd32, wide, mentions, index, ReductionSelect::None, ops[2].opBits))
                return false;
            const auto add = [&](const Operand& term) {
                FloatInfo lane;
                lane.kind = FloatKind::Lane;
                lane.lane = term.index;
                return accumulate(index, lane, position, wide ? (adds ? MicroOp::VecAdd64 : MicroOp::VecSub64) : (adds ? MicroOp::VecAdd32 : MicroOp::VecSub32));
            };
            for (const Operand& term : terms)
            {
                if (!wide || dword)
                {
                    if (!add(term))
                        return false;
                    continue;
                }
                const Operand upper = negative ? shiftLane(MicroOp::VecShiftRightA32, term, 31, position) : splatImmediate(0);
                if (!add(binaryLane(MicroOp::VecUnpackLo32, term, upper, position)) || !add(binaryLane(MicroOp::VecUnpackHi32, term, upper, position)))
                    return false;
            }
            return true;
        };

        // `acc += condition` and `acc += byte`: the register counts or sums on lanes wider than the
        // element. The absolute differences of bytes with zero add up eight of them at a time.
        const auto isUnsignedByte = [&](MicroReg reg) {
            const ExactValue* extended = bits == MicroOpBits::B8 && isLane(reg) ? exactValue(reg, false) : nullptr;
            return extended && !extended->isSigned;
        };
        const auto takeWideSum = [&](const Copy& inst, uint32_t position) {
            const auto* ops = inst.ops;
            if (inst.op != MicroInstrOpcode::OpBinaryRegReg || (ops[3].microOp != MicroOp::Add && ops[3].microOp != MicroOp::Subtract) || !ops[0].reg.isVirtualInt() ||
                (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) || relocsBySlot.contains(inst.ref.get()))
                return false;
            if (!conditions.contains(ops[1].reg.packed) && !conditions.contains(ops[0].reg.packed) && !isUnsignedByte(ops[1].reg))
                return takeExtendedSum(inst, position);
            const auto        condition = conditions.find(ops[1].reg.packed);
            const ExactValue* extended  = bits == MicroOpBits::B8 && isLane(ops[1].reg) ? exactValue(ops[1].reg, false) : nullptr;
            MicroReg          accumulator;
            uint32_t          mentions = 0;
            if ((condition == conditions.end() && (!extended || extended->isSigned)) || bits == MicroOpBits::B16 || conditions.contains(ops[0].reg.packed) ||
                isLane(ops[0].reg) || !accumulatorTarget(ops[0].reg, accumulator, mentions))
                return false;

            const bool adds  = ops[3].microOp == MicroOp::Add;
            const bool bytes = bits == MicroOpBits::B8;
            const bool wide  = bits != MicroOpBits::B32;
            uint32_t   index = 0;
            if (!wide && !adds && ops[2].opBits == MicroOpBits::B64)
                return false;
            if (!reductionOf(accumulator, MicroOp::Add, wide ? MicroOp::VecAdd64 : MicroOp::VecAdd32, wide, mentions, index, ReductionSelect::None, ops[2].opBits))
                return false;
            if (!wide && ops[2].opBits == MicroOpBits::B64 && ++reductions[index].counts > 2)
                return false;

            FloatInfo value;
            value.kind = FloatKind::Lane;
            if (condition != conditions.end())
                value.lane = condition->second;
            else if (!dataInfo(ops[1].reg, value))
                return false;
            // A lane of ones is minus one, unless its bytes are summed as zeros and ones.
            bool negated = !bytes;
            if (bytes)
            {
                Operand addend = operandOf(value, position);
                if (condition != conditions.end())
                    addend = binaryLane(MicroOp::VecAnd, addend, splatImmediate(1), position);
                const auto distance = unsignedDistances.find(value.lane);
                if (condition == conditions.end() && distance != unsignedDistances.end())
                    value.lane = binaryLane(MicroOp::VecSadU8, distance->second.first, distance->second.second, position).index;
                else
                    value.lane = binaryLane(MicroOp::VecSadU8, addend, splatImmediate(0), position).index;
            }
            const MicroOp vectorOp = adds != negated ? (wide ? MicroOp::VecAdd64 : MicroOp::VecAdd32) : (wide ? MicroOp::VecSub64 : MicroOp::VecSub32);
            return accumulate(index, value, position, vectorOp);
        };

        bool     hasStore  = false;
        bool     hasMulAdd = false;
        uint32_t resume    = 0; // instructions already taken with an earlier compare
        for (uint32_t position = 0; position < body.size(); ++position)
        {
            if (position < resume)
                continue;
            const Copy& inst = body[position];
            const auto* ops  = inst.ops;
            // A clamp to the range of the element saturates, which is more than a minimum or a maximum.
            if (inst.op == MicroInstrOpcode::CmpRegImm && position + 1 < body.size() && clampExact(inst, body[position + 1], position))
            {
                resume = position + 2;
                continue;
            }
            if (takeDistance(position, resume))
                continue;
            const Taken taken = takeCompare(position, resume);
            if (taken == Taken::Failed)
                return false;
            if (taken == Taken::Done || takeWideSum(inst, position))
                continue;
            if (!conditions.empty())
            {
                const auto condition = inst.op == MicroInstrOpcode::LoadZeroExtRegReg ? conditions.find(ops[1].reg.packed) : conditions.end();
                if (condition != conditions.end() && ops[0].reg != counter)
                {
                    const uint32_t lane = condition->second;
                    ints.erase(ops[0].reg.packed);
                    floats.erase(ops[0].reg.packed);
                    exactValues.erase(ops[0].reg.packed);
                    wideValues.erase(ops[0].reg.packed);
                    conditions[ops[0].reg.packed] = lane;
                    continue;
                }
                // Any other reader takes the one or the zero the register holds.
                for (const MicroReg reg : storage.ptr(inst.ref)->collectUseDef(operands, context.encoder).uses)
                {
                    const auto read = conditions.find(reg.packed);
                    if (read == conditions.end())
                        continue;
                    ExactValue held;
                    held.lhs   = binaryLane(MicroOp::VecAnd, Operand{true, read->second}, splatImmediate(1), position);
                    held.whole = true;
                    FloatInfo lane;
                    lane.kind = FloatKind::Lane;
                    lane.lane = held.lhs.index;
                    defineLane(reg, lane);
                    if (bits == MicroOpBits::B8 || bits == MicroOpBits::B16)
                        exactValues[reg.packed] = held;
                }
                conditions.erase(ops[0].reg.packed);
            }
            if ((inst.op == MicroInstrOpcode::OpBinaryRegReg || inst.op == MicroInstrOpcode::OpBinaryRegImm || inst.op == MicroInstrOpcode::LoadAddrRegMem) && combineExact(inst, position))
                continue;
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg.isVirtualInt() && ops[0].reg != counter && !relocsBySlot.contains(inst.ref.get()) &&
                (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64))
            {
                if (const ExactValue* source = exactValue(ops[1].reg, true))
                {
                    ExactValue copy = *source;
                    copy.whole      = copy.whole && ops[2].opBits == MicroOpBits::B64;
                    defineCombined(ops[0].reg, copy);
                    continue;
                }
                exactValues.erase(ops[0].reg.packed);
            }
            if (wideStep(inst, position))
                continue;

            switch (inst.op)
            {
                case MicroInstrOpcode::CmpRegReg:
                case MicroInstrOpcode::CmpRegImm:
                {
                    // `cmp x, y; d = s if cond` where s is one of the compared registers and the other, c,
                    // is d or a temporary standing for it: d is a loop-carried accumulator taking a lane. The
                    // compare and the conditional move must be adjacent because they communicate through flags.
                    if (position + 1 >= body.size() || body[position + 1].op != MicroInstrOpcode::LoadCondRegReg || relocsBySlot.contains(inst.ref.get()) ||
                        relocsBySlot.contains(body[position + 1].ref.get()))
                        return false;
                    const auto*       sel       = body[position + 1].ops; // dst, src, cond, opBits
                    const bool        immediate = inst.op == MicroInstrOpcode::CmpRegImm;
                    const MicroOpBits width     = ops[immediate ? 1 : 2].opBits;
                    const bool        wide      = width == MicroOpBits::B64;
                    if ((width != MicroOpBits::B32 && !(wide && !immediate)) || sel[3].opBits != width || !setBits(width))
                        return false;
                    const MicroReg destination = sel[0].reg;
                    const MicroReg source      = sel[1].reg;
                    bool           sourceFirst = false;
                    MicroReg       other;
                    if (immediate)
                    {
                        // `cmp x, C` with the select taking a register that holds C: set once before the loop.
                        if (ops[2].hasWideImmediateValue())
                            return false;
                        if (!holdsConstant(source, static_cast<uint32_t>(ops[2].valueU64)))
                            return false;
                        other = ops[0].reg;
                    }
                    else
                    {
                        sourceFirst = source == ops[0].reg;
                        if (!sourceFirst && source != ops[1].reg)
                            return false;
                        other = sourceFirst ? ops[1].reg : ops[0].reg;
                    }
                    // The select takes the source when `x cond y`, so a smaller-than test that takes the first
                    // operand keeps the smaller value.
                    bool wantMin  = false;
                    bool isSigned = false;
                    switch (sel[2].cpuCond)
                    {
                        case MicroCond::Less:
                        case MicroCond::LessOrEqual:
                            wantMin  = sourceFirst;
                            isSigned = true;
                            break;
                        case MicroCond::Greater:
                        case MicroCond::GreaterOrEqual:
                            wantMin  = !sourceFirst;
                            isSigned = true;
                            break;
                        case MicroCond::Below:
                        case MicroCond::BelowOrEqual: wantMin = sourceFirst; break;
                        case MicroCond::Above:
                        case MicroCond::AboveOrEqual: wantMin = !sourceFirst; break;
                        default: return false;
                    }
                    const MicroOp vectorOp = wide ? MicroOp::VecCmpGtS64 : wantMin ? (isSigned ? MicroOp::VecMinS32 : MicroOp::VecMinU32)
                                                                                   : (isSigned ? MicroOp::VecMaxS32 : MicroOp::VecMaxU32);
                    FloatInfo     value;
                    if (!dataInfo(source, value))
                        return false;
                    if (!isLane(other) && !isLane(destination))
                    {
                        // The compare reads the register, a temporary standing for it, or a copied-onward
                        // temporary; the select writes the register or the temporary standing for it.
                        MicroReg accumulator;
                        uint32_t accumulatorMentions = 0;
                        MicroReg selected;
                        uint32_t selectedMentions = 0;
                        if (!accumulatorTarget(destination, selected, selectedMentions))
                            return false;
                        if (const auto it = snapshots.find(other.packed); it != snapshots.end())
                            accumulator = it->second;
                        else if (!accumulatorTarget(other, accumulator, accumulatorMentions))
                            return false;
                        if (accumulator != selected || (accumulatorMentions != 0 && selectedMentions != 0 && other != destination))
                            return false;
                        ReductionSelect select = ReductionSelect::Native;
                        if (wide)
                            select = isSigned ? (wantMin ? ReductionSelect::Signed64Min : ReductionSelect::Signed64Max)
                                              : (wantMin ? ReductionSelect::Unsigned64Min : ReductionSelect::Unsigned64Max);
                        uint32_t reduction = 0;
                        if (!reductionOf(accumulator, MicroOp::Move, vectorOp, wide, accumulatorMentions + selectedMentions, reduction, select) || !accumulate(reduction, value, position))
                            return false;
                    }
                    else
                        return false;
                    resume = position + 2;
                    break;
                }
                case MicroInstrOpcode::LoadRegPtrReloc:
                {
                    const auto* relocs = relocsBySlot.find(inst.ref.get());
                    if (!relocs || relocs->size() != 1 || !ops[0].reg.isVirtualInt() || ints.contains(ops[0].reg.packed))
                        return false;
                    IntInfo info;
                    info.root  = ops[0].reg;
                    info.reloc = static_cast<int32_t>(position);
                    defineInt(ops[0].reg, info);
                    relocRegs.push_back(ops[0].reg);
                    relocOrdinals.push_back(static_cast<int32_t>(position));
                    break;
                }
                case MicroInstrOpcode::LoadRegReg:
                {
                    if (relocsBySlot.contains(inst.ref.get()))
                        return false;
                    const bool floatCopy   = cfg.math.unsafe && ops[0].reg.isVirtualFloat() && ops[1].reg.isVirtualFloat();
                    const bool integerCopy = ops[0].reg.isVirtualInt() && ops[1].reg.isVirtualInt();
                    if ((floatCopy || integerCopy) && !isLane(ops[1].reg) && (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64))
                    {
                        // A temporary that takes a carried register, and the register that takes the temporary back.
                        MicroReg   target;
                        uint32_t   ignored = 0;
                        const auto back    = accAlias.find(ops[1].reg.packed);
                        const bool carried = back == accAlias.end() && !ints.contains(ops[1].reg.packed) && !floats.contains(ops[1].reg.packed) && ops[1].reg != counter &&
                                             definedInBody(ops[1].reg) && !ints.contains(ops[0].reg.packed) && !floats.contains(ops[0].reg.packed) && !accAlias.contains(ops[0].reg.packed) &&
                                             ops[0].reg != counter;
                        if (floatCopy && back != accAlias.end() && back->second.width != ops[2].opBits)
                            return false;
                        if (back != accAlias.end() && back->second.source == ops[0].reg)
                        {
                            ++copyMentions[ops[0].reg.packed];
                            pendingCarried.erase(ops[0].reg.packed);
                            accAlias.erase(back);
                            dropSnapshots(ops[0].reg);
                            break;
                        }
                        if (back != accAlias.end() && ops[0].reg != counter && !ints.contains(ops[0].reg.packed) && !floats.contains(ops[0].reg.packed) && !accAlias.contains(ops[0].reg.packed))
                        {
                            // A copy of a temporary stands for the same register.
                            const AccumulatorAlias alias = back->second;
                            accAlias[ops[0].reg.packed]  = alias;
                            accAlias.erase(ops[1].reg.packed);
                            snapshots[ops[1].reg.packed] = alias.source;
                            break;
                        }
                        if (carried && !pendingCarried.contains(ops[1].reg.packed) && (floatCopy || accumulatorTarget(ops[1].reg, target, ignored)))
                        {
                            accAlias[ops[0].reg.packed] = {.source = ops[1].reg, .width = ops[2].opBits};
                            pendingCarried.insert(ops[1].reg.packed);
                            ++copyMentions[ops[1].reg.packed];
                            break;
                        }
                    }
                    if (ops[0].reg.isVirtualFloat())
                    {
                        FloatInfo source;
                        if (!ops[1].reg.isVirtualFloat() || !setBits(ops[2].opBits) || !floatInfo(ops[1].reg, source) || floats.contains(ops[0].reg.packed))
                            return false;
                        clearedFloats.erase(ops[0].reg.packed);
                        defineLane(ops[0].reg, source);
                        break;
                    }
                    if (ops[0].reg.isVirtualInt() && isLane(ops[1].reg))
                    {
                        // A copy of an integer lane. A wider copy of a narrower lane moves the same meaningful
                        // bits: every operation on lanes keeps to the lane width.
                        const MicroOpBits copyBits = bits != MicroOpBits::Zero && getNumBits(ops[2].opBits) > getNumBits(bits) ? bits : ops[2].opBits;
                        if (ops[0].reg == counter || ints.contains(ops[0].reg.packed) || !setBits(copyBits))
                            return false;
                        const ExactValue* source    = ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64 ? exactValue(ops[1].reg, false) : nullptr;
                        ExactValue        extension = source ? *source : ExactValue{};
                        extension.whole             = extension.whole && ops[2].opBits == MicroOpBits::B64;
                        defineLane(ops[0].reg, floats.find(ops[1].reg.packed)->second);
                        if (source)
                            exactValues[ops[0].reg.packed] = extension;
                        break;
                    }
                    IntInfo    source;
                    const bool narrowCopy = ops[2].opBits == MicroOpBits::B8 || ops[2].opBits == MicroOpBits::B16;
                    if (!ops[0].reg.isVirtualInt() || (ops[2].opBits != MicroOpBits::B64 && ops[2].opBits != MicroOpBits::B32 && !narrowCopy) || !intInfo(ops[1].reg, source) ||
                        ops[0].reg == counter)
                        return false;
                    if (source.kind == IntKind::Invariant && source.reloc < 0)
                    {
                        // A computed or outside value: copy it on a fresh register.
                        if (!cloneInvariant(MicroInstrOpcode::LoadRegReg, ops[0].reg, ops[2].opBits, source.root, MicroReg::invalid(), MicroOp::Move, 0, false))
                            return false;
                        break;
                    }
                    if (narrowCopy)
                        return false;
                    // A 64-bit copy keeps everything; a 32-bit one only of values that stay 32-bit meaningful.
                    if (ops[2].opBits == MicroOpBits::B32 && source.kind != IntKind::Counter)
                        return false;
                    defineInt(ops[0].reg, source);
                    break;
                }
                case MicroInstrOpcode::LoadSignedExtRegReg:
                case MicroInstrOpcode::LoadZeroExtRegReg:
                {
                    const bool narrowSource = ops[3].opBits == MicroOpBits::B8 || ops[3].opBits == MicroOpBits::B16;
                    if (widened && narrowSource && ops[0].reg.isVirtualInt() && ops[0].reg != counter && isLane(ops[1].reg))
                    {
                        // The low bits of a wider lane, extended again inside it.
                        const bool isSigned = inst.op == MicroInstrOpcode::LoadSignedExtRegReg;
                        FloatInfo  lane;
                        if ((isSigned && ops[2].opBits != MicroOpBits::B32) || !dataInfo(ops[1].reg, lane))
                            return false;
                        Operand value = operandOf(lane, position);
                        if (isSigned)
                        {
                            const uint64_t count = 32 - getNumBits(ops[3].opBits);
                            value                = shiftLane(MicroOp::VecShiftRightA32, shiftLane(MicroOp::VecShiftLeft32, value, count, position), count, position);
                        }
                        else
                            value = binaryLane(MicroOp::VecAnd, value, splatImmediate(getBitsMask(ops[3].opBits)), position);
                        lane.lane = value.index;
                        defineLane(ops[0].reg, lane);
                        break;
                    }
                    IntInfo source;
                    if (!ops[0].reg.isVirtualInt() || ops[2].opBits != MicroOpBits::B64 || ops[3].opBits != MicroOpBits::B32 || !intInfo(ops[1].reg, source) ||
                        ops[0].reg == counter)
                        return false;
                    if (source.kind == IntKind::Invariant && source.reloc < 0)
                    {
                        if (!cloneInvariant(inst.op, ops[0].reg, MicroOpBits::B64, source.root, MicroReg::invalid(), MicroOp::Move, 0, false))
                            return false;
                        break;
                    }
                    IntInfo info;
                    if (source.kind == IntKind::Counter)
                        info.kind = IntKind::Index;
                    else if (source.kind == IntKind::LinSum && inst.op == MicroInstrOpcode::LoadSignedExtRegReg)
                    {
                        info.kind = IntKind::LinIndex;
                        info.root = source.root;
                    }
                    else
                        return false;
                    defineInt(ops[0].reg, info);
                    break;
                }
                case MicroInstrOpcode::OpBinaryRegReg:
                {
                    MicroReg accumulator;
                    uint32_t accumulatorMentions = 0;
                    MicroOp  unaryOp             = MicroOp::Add;
                    switch (ops[3].microOp)
                    {
                        case MicroOp::FloatSqrt: unaryOp = ops[2].opBits == MicroOpBits::B64 ? MicroOp::VecSqrtF64 : MicroOp::VecSqrtF32; break;
                        case MicroOp::ConvertIntToFloat: unaryOp = MicroOp::VecConvertS32ToF32; break;
                        case MicroOp::ConvertFloatToInt: unaryOp = MicroOp::VecTruncF32ToS32; break;
                        default: break;
                    }
                    if (ops[3].microOp == MicroOp::ConvertInt64ToFloat32 && isLane(ops[1].reg))
                    {
                        // A doubleword extended to its register. The two halves of an unsigned one convert
                        // exactly, so only their sum rounds.
                        FloatInfo source;
                        if (bits != MicroOpBits::B32 || !ops[0].reg.isVirtualFloat() || !ops[1].reg.isVirtualInt() || !dataInfo(ops[1].reg, source))
                            return false;
                        const auto extended = wideValues.find(ops[1].reg.packed);
                        const bool isSigned = extended != wideValues.end() && extended->second.isSigned;
                        const auto convert = [&](const Operand& value) {
                            Statement statement;
                            statement.kind = Statement::Kind::Unary;
                            statement.op   = MicroOp::VecConvertS32ToF32;
                            statement.lhs  = value;
                            return newLane(statement, position);
                        };
                        const Operand value = operandOf(source, position);
                        Operand       result;
                        if (isSigned || maxOf(value) <= INT32_MAX)
                            result = convert(value);
                        else
                        {
                            const Operand high   = convert(shiftLane(MicroOp::VecShiftRight32, value, 16, position));
                            const Operand low    = convert(binaryLane(MicroOp::VecAnd, value, splatImmediate(0xFFFF), position));
                            const Operand scaled = binaryLane(MicroOp::VecMulF32, high, splatImmediate(std::bit_cast<uint32_t>(65536.0f)), position);
                            result               = binaryLane(MicroOp::VecAddF32, scaled, low, position);
                        }
                        source.lane = result.index;
                        clearedFloats.erase(ops[0].reg.packed);
                        defineLane(ops[0].reg, source);
                        break;
                    }
                    if (unaryOp != MicroOp::Add)
                    {
                        // One operand, whose lane keeps its width through a conversion.
                        const bool converts = ops[3].microOp != MicroOp::FloatSqrt;
                        const bool fromInt  = ops[3].microOp == MicroOp::ConvertIntToFloat;
                        FloatInfo  source;
                        if ((converts && ops[2].opBits != MicroOpBits::B32) || !setBits(ops[2].opBits) || (fromInt ? !ops[1].reg.isVirtualInt() : !ops[1].reg.isVirtualFloat()) ||
                            ops[0].reg == counter || !dataInfo(ops[1].reg, source) || source.kind != FloatKind::Lane)
                            return false;
                        Statement statement;
                        statement.kind = Statement::Kind::Unary;
                        statement.op   = unaryOp;
                        statement.lhs  = operandOf(source, position);
                        clearedFloats.erase(ops[0].reg.packed);
                        defineLaneFrom(ops[0].reg, statement, position);
                        break;
                    }
                    if (ops[0].reg.isVirtualInt() && isLane(ops[1].reg) && !isLane(ops[0].reg) && accumulatorTarget(ops[0].reg, accumulator, accumulatorMentions))
                    {
                        const bool    wide     = ops[2].opBits == MicroOpBits::B64;
                        MicroOp       vectorOp = MicroOp::Add;
                        FloatInfo     value;
                        uint32_t      reduction = 0;
                        const MicroOp scalarOp  = ops[3].microOp;
                        if ((!wide && ops[2].opBits != MicroOpBits::B32) || !setBits(ops[2].opBits) ||
                            (scalarOp != MicroOp::Add && scalarOp != MicroOp::And && scalarOp != MicroOp::Or && scalarOp != MicroOp::Xor) ||
                            !integerVectorOp(scalarOp, wide, vectorOp) || !dataInfo(ops[1].reg, value) ||
                            !reductionOf(accumulator, scalarOp, vectorOp, wide, accumulatorMentions, reduction) || !accumulate(reduction, value, position))
                            return false;
                        break;
                    }
                    if (ops[0].reg.isVirtualInt() && (isLane(ops[0].reg) || isLane(ops[1].reg)))
                    {
                        // Integer lanes: dst = dst op src, wrapping in the lane width.
                        if (!ops[1].reg.isVirtualInt() || !setBits(ops[2].opBits))
                            return false;
                        MicroOp vectorOp = MicroOp::Add;
                        if (!laneVectorOp(ops[3].microOp, ops[2].opBits, vectorOp))
                            return false;
                        FloatInfo lhs, rhs;
                        if (!dataInfo(ops[0].reg, lhs) || !dataInfo(ops[1].reg, rhs))
                            return false;
                        defineBinaryLane(ops[0].reg, vectorOp, lhs, rhs, position);
                        break;
                    }
                    if (ops[0].reg.isVirtualInt())
                    {
                        // r + counter, in 32 bits.
                        IntInfo lhs, rhs;
                        if (ops[0].reg == counter || !intInfo(ops[0].reg, lhs) || !intInfo(ops[1].reg, rhs))
                            return false;
                        if (lhs.kind == IntKind::Invariant && lhs.reloc < 0 && rhs.kind == IntKind::Invariant && rhs.reloc < 0)
                        {
                            if (!cloneInvariant(inst.op, ops[0].reg, ops[2].opBits, lhs.root, rhs.root, ops[3].microOp, 0, true))
                                return false;
                            break;
                        }
                        if (ops[2].opBits != MicroOpBits::B32 || ops[3].microOp != MicroOp::Add)
                            return false;
                        IntInfo info;
                        info.kind = IntKind::LinSum;
                        if (lhs.kind == IntKind::Invariant && lhs.reloc < 0 && rhs.kind == IntKind::Counter)
                            info.root = lhs.root;
                        else if (lhs.kind == IntKind::Counter && rhs.kind == IntKind::Invariant && rhs.reloc < 0)
                            info.root = rhs.root;
                        else
                            return false;
                        defineInt(ops[0].reg, info);
                        break;
                    }
                    if (isFloatReduction(ops[0].reg, ops[1].reg, ops[3].microOp))
                    {
                        if (!accumulateFloat(ops[0].reg, ops[1].reg, ops[2].opBits, position))
                            return false;
                        break;
                    }
                    // Float arithmetic: dst = dst op src.
                    FloatInfo lhs, rhs;
                    MicroOp   vectorOp = MicroOp::Add;
                    if (!floatVectorOp(ops[3].microOp, ops[2].opBits, vectorOp))
                        return false;
                    if (!ops[0].reg.isVirtualFloat() || !ops[1].reg.isVirtualFloat() || !setBits(ops[2].opBits) || !floatInfo(ops[0].reg, lhs) || !floatInfo(ops[1].reg, rhs))
                        return false;
                    if (lhs.kind != FloatKind::Lane && rhs.kind != FloatKind::Lane)
                        return false;
                    if (ops[3].microOp == MicroOp::FloatMultiply)
                        hasMulAdd = true;
                    defineBinaryLane(ops[0].reg, vectorOp, lhs, rhs, position);
                    break;
                }
                case MicroInstrOpcode::OpBinaryRegRegReg:
                {
                    if (ops[0].reg == ops[1].reg && isFloatReduction(ops[0].reg, ops[2].reg, ops[4].microOp))
                    {
                        if (!accumulateFloat(ops[0].reg, ops[2].reg, ops[3].opBits, position))
                            return false;
                        break;
                    }
                    // dst = a op b on floats: the three-operand form of the arithmetic above.
                    MicroOp vectorOp = MicroOp::Add;
                    if (!floatVectorOp(ops[4].microOp, ops[3].opBits, vectorOp))
                        return false;
                    FloatInfo lhs, rhs;
                    if (!ops[0].reg.isVirtualFloat() || !ops[1].reg.isVirtualFloat() || !ops[2].reg.isVirtualFloat() || !setBits(ops[3].opBits) ||
                        !floatInfo(ops[1].reg, lhs) || !floatInfo(ops[2].reg, rhs) || (lhs.kind != FloatKind::Lane && rhs.kind != FloatKind::Lane))
                        return false;
                    if (ops[4].microOp == MicroOp::FloatMultiply)
                        hasMulAdd = true;
                    defineBinaryLane(ops[0].reg, vectorOp, lhs, rhs, position);
                    break;
                }
                case MicroInstrOpcode::OpBinaryRegMem:
                case MicroInstrOpcode::OpBinaryRegAmcMem:
                {
                    // dst op= [address]: an integer lane loaded from memory, then the operation.
                    const bool amc      = inst.op == MicroInstrOpcode::OpBinaryRegAmcMem;
                    const auto width    = ops[amc ? 3 : 2].opBits;
                    const bool wide     = width == MicroOpBits::B64;
                    MicroOp    vectorOp = MicroOp::Add;
                    FloatInfo  lhs;
                    if (relocsBySlot.contains(inst.ref.get()) || !ops[0].reg.isVirtualInt() || (amc && ops[4].opBits != MicroOpBits::B64) ||
                        !laneVectorOp(ops[amc ? 7 : 3].microOp, width, vectorOp) || !setBits(width))
                        return false;
                    const MicroOp scalarOp = ops[amc ? 7 : 3].microOp;
                    MicroReg      accumulator;
                    uint32_t      accumulatorMentions = 0;
                    const bool    reduction           = !dataInfo(ops[0].reg, lhs) && accumulatorTarget(ops[0].reg, accumulator, accumulatorMentions);
                    if (reduction)
                    {
                        // Narrow lanes do not fold: their accumulators would need two more halving steps.
                        if ((scalarOp != MicroOp::Add && scalarOp != MicroOp::And && scalarOp != MicroOp::Or && scalarOp != MicroOp::Xor) || (!wide && width != MicroOpBits::B32))
                            return false;
                    }
                    else if (!dataInfo(ops[0].reg, lhs))
                        return false;
                    IntInfo addressBase;
                    if (!intInfo(ops[1].reg, addressBase))
                        return false;
                    uint32_t access = 0;
                    if (!loadedFrom(addressBase, ops, amc, 4, position, access))
                        return false;
                    lanes.push_back({position, position});
                    Statement load;
                    load.kind   = Statement::Kind::Load;
                    load.lane   = static_cast<uint32_t>(lanes.size() - 1);
                    load.access = access;
                    statements.push_back(load);
                    if (reduction)
                    {
                        FloatInfo loaded;
                        loaded.kind    = FloatKind::Lane;
                        loaded.lane    = load.lane;
                        uint32_t index = 0;
                        if (!reductionOf(accumulator, scalarOp, vectorOp, wide, accumulatorMentions, index) || !accumulate(index, loaded, position))
                            return false;
                        break;
                    }
                    const Operand source = operandOf(lhs, position);
                    Statement     statement;
                    statement.kind            = Statement::Kind::Binary;
                    statement.op              = vectorOp;
                    statement.lhs             = source;
                    statement.rhs             = Operand{true, load.lane};
                    lanes[load.lane].lastUsed = position;
                    defineLaneFrom(ops[0].reg, statement, position);
                    break;
                }
                case MicroInstrOpcode::OpBinaryRegImm:
                {
                    if (isLane(ops[0].reg))
                    {
                        // Integer lanes with an immediate; a shift count must stay below the lane width.
                        const bool wide   = ops[1].opBits == MicroOpBits::B64;
                        const bool narrow = ops[1].opBits == MicroOpBits::B8 || ops[1].opBits == MicroOpBits::B16;
                        if (ops[3].hasWideImmediateValue() || !setBits(ops[1].opBits))
                            return false;
                        const uint64_t value = ops[3].valueU64 & getBitsMask(ops[1].opBits);
                        FloatInfo      lhs;
                        if (!dataInfo(ops[0].reg, lhs))
                            return false;
                        Statement statement;
                        bool      shift = false;
                        // No packed shift exists for byte and word lanes.
                        if (narrow && (ops[2].microOp == MicroOp::ShiftLeft || ops[2].microOp == MicroOp::ShiftRight || ops[2].microOp == MicroOp::ShiftArithmeticRight))
                            return false;
                        switch (ops[2].microOp)
                        {
                            case MicroOp::ShiftLeft:
                                statement.op = wide ? MicroOp::VecShiftLeft64 : MicroOp::VecShiftLeft32;
                                shift        = true;
                                break;
                            case MicroOp::ShiftRight:
                                statement.op = wide ? MicroOp::VecShiftRight64 : MicroOp::VecShiftRight32;
                                shift        = true;
                                break;
                            case MicroOp::ShiftArithmeticRight:
                                if (wide)
                                    return false;
                                statement.op = MicroOp::VecShiftRightA32;
                                shift        = true;
                                break;
                            default:
                                if (!laneVectorOp(ops[2].microOp, ops[1].opBits, statement.op))
                                    return false;
                                break;
                        }
                        statement.lhs = operandOf(lhs, position);
                        if (shift)
                        {
                            if (value == 0 || value >= (wide ? 64u : 32u))
                                return false;
                            statement.kind = Statement::Kind::Shift;
                            statement.imm  = value;
                        }
                        else
                        {
                            statement.kind = Statement::Kind::Binary;
                            statement.rhs  = splatImmediate(value);
                        }
                        defineLaneFrom(ops[0].reg, statement, position);
                        break;
                    }
                    IntInfo lhs;
                    if (!ops[0].reg.isVirtualInt() || ops[0].reg == counter || !intInfo(ops[0].reg, lhs) || lhs.kind != IntKind::Invariant || lhs.reloc >= 0 ||
                        ops[3].hasWideImmediateValue() ||
                        !cloneInvariant(inst.op, ops[0].reg, ops[1].opBits, lhs.root, MicroReg::invalid(), ops[2].microOp, ops[3].valueU64, true))
                        return false;
                    break;
                }
                case MicroInstrOpcode::OpUnaryReg:
                {
                    // The opposite of a lane, or its complement.
                    FloatInfo source;
                    if (!isLane(ops[0].reg) || !ops[0].reg.isVirtualInt() || !setBits(ops[1].opBits) || !dataInfo(ops[0].reg, source))
                        return false;
                    MicroOp vectorOp = MicroOp::VecXor;
                    if (ops[2].microOp == MicroOp::Negate)
                    {
                        if (!laneVectorOp(MicroOp::Subtract, ops[1].opBits, vectorOp))
                            return false;
                    }
                    else if (ops[2].microOp != MicroOp::BitwiseNot)
                        return false;
                    const Operand other = splatImmediate(ops[2].microOp == MicroOp::Negate ? 0 : getBitsMask(ops[1].opBits));
                    Statement     statement;
                    statement.kind = Statement::Kind::Binary;
                    statement.op   = vectorOp;
                    statement.lhs  = other;
                    statement.rhs  = operandOf(source, position);
                    defineLaneFrom(ops[0].reg, statement, position);
                    break;
                }
                case MicroInstrOpcode::ClearReg:
                {
                    // A float cleared ahead of the copy that fills it: the zero is never read.
                    if (ops[0].reg.isVirtualFloat())
                    {
                        if (floats.contains(ops[0].reg.packed))
                            return false;
                        clearedFloats.insert(ops[0].reg.packed);
                        break;
                    }
                    // A zero: an invariant, repeated ahead of the vector loops.
                    if (!ops[0].reg.isVirtualInt() || ops[0].reg == counter || (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64) ||
                        !cloneInvariant(MicroInstrOpcode::LoadRegImm, ops[0].reg, ops[1].opBits, MicroReg::invalid(), MicroReg::invalid(), MicroOp::Move, 0, false))
                        return false;
                    break;
                }
                case MicroInstrOpcode::LoadRegImm:
                {
                    if (ops[0].reg.isVirtualInt())
                    {
                        if (ops[0].reg == counter || ops[2].hasWideImmediateValue() || (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64) ||
                            !cloneInvariant(inst.op, ops[0].reg, ops[1].opBits, MicroReg::invalid(), MicroReg::invalid(), MicroOp::Move, ops[2].valueU64, false))
                            return false;
                        constants[ints[ops[0].reg.packed].root.packed] = ops[2].valueU64;
                        break;
                    }
                    if (!ops[0].reg.isVirtualFloat() || !setBits(ops[1].opBits) || floats.contains(ops[0].reg.packed))
                        return false;
                    FloatInfo info;
                    info.kind    = FloatKind::Constant;
                    info.root    = ops[0].reg;
                    info.ordinal = static_cast<int32_t>(position);
                    defineLane(ops[0].reg, info);
                    break;
                }
                case MicroInstrOpcode::LoadAddrRegMem:
                case MicroInstrOpcode::LoadAddrAmcRegMem:
                {
                    // An address form that computes on lanes: base + index * scale + displacement.
                    const bool amc = inst.op == MicroInstrOpcode::LoadAddrAmcRegMem;
                    if (isLane(ops[1].reg) || (amc && isLane(ops[2].reg)))
                    {
                        const MicroOpBits width = ops[amc ? 3 : 2].opBits;
                        const uint64_t    scale = amc ? ops[5].valueU64 : 1;
                        const uint64_t    disp  = ops[amc ? 6 : 3].valueU64 & getBitsMask(width);
                        const bool        wide  = width == MicroOpBits::B64;
                        const MicroOp     add   = wide ? MicroOp::VecAdd64 : MicroOp::VecAdd32;
                        FloatInfo         term;
                        if ((!wide && width != MicroOpBits::B32) || !setBits(width) || !ops[0].reg.isVirtualInt() || ops[0].reg == counter || !std::has_single_bit(scale))
                            return false;
                        std::optional<Operand> sum;
                        if (amc)
                        {
                            if (!dataInfo(ops[2].reg, term))
                                return false;
                            sum = operandOf(term, position);
                            if (scale > 1)
                                sum = shiftLane(wide ? MicroOp::VecShiftLeft64 : MicroOp::VecShiftLeft32, *sum, std::countr_zero(scale), position);
                        }
                        if (!ops[1].reg.isNoBase())
                        {
                            if (!dataInfo(ops[1].reg, term))
                                return false;
                            const Operand base = operandOf(term, position);
                            sum                = sum ? binaryLane(add, *sum, base, position) : base;
                        }
                        if (disp)
                            sum = binaryLane(add, *sum, splatImmediate(disp), position);
                        if (!sum->isLane)
                            return false;
                        term.kind = FloatKind::Lane;
                        term.lane = sum->index;
                        defineLane(ops[0].reg, term);
                        break;
                    }
                    if (!amc)
                        return false;

                    IntInfo index;
                    if (ops[1].reg.isNoBase())
                    {
                        // The position of an element in an array of groups of two, four or eight.
                        if (!ops[0].reg.isVirtualInt() || ops[0].reg == counter || ops[3].opBits != MicroOpBits::B64 || ops[4].opBits != MicroOpBits::B64 || ops[6].valueU64 != 0 ||
                            !intInfo(ops[2].reg, index) || (index.kind != IntKind::Index && index.kind != IntKind::Counter))
                            return false;
                        IntInfo scaled;
                        scaled.kind  = IntKind::Scaled;
                        scaled.scale = ops[5].valueU64;
                        defineInt(ops[0].reg, scaled);
                        break;
                    }
                    IntInfo base;
                    if (!ops[0].reg.isVirtualInt() || ops[3].opBits != MicroOpBits::B64 || ops[4].opBits != MicroOpBits::B64 || ints.contains(ops[0].reg.packed) || !intInfo(ops[1].reg, base))
                        return false;
                    if (base.kind == IntKind::Index || base.kind == IntKind::Counter)
                    {
                        // index + index, or index + index * 2: the position of an element in an array of
                        // groups of two or three.
                        if (ops[0].reg == counter || ops[2].reg != ops[1].reg || ops[5].valueU64 > 2 || ops[6].valueU64 != 0 || !intInfo(ops[2].reg, index) || index.kind != base.kind)
                            return false;
                        IntInfo group;
                        group.kind  = ops[5].valueU64 == 2 ? IntKind::Triple : IntKind::Scaled;
                        group.scale = 2;
                        defineInt(ops[0].reg, group);
                        break;
                    }
                    if (base.kind != IntKind::Invariant)
                        return false;
                    if (!intInfo(ops[2].reg, index))
                        return false;
                    if (index.kind == IntKind::Invariant && index.reloc < 0)
                    {
                        // An address built of invariants is itself invariant.
                        if (!cloneInvariant(inst.op, ops[0].reg, MicroOpBits::B64, base.root, index.root, MicroOp::Move, ops[6].valueU64, false, ops[5].valueU64))
                            return false;
                        break;
                    }
                    if (index.kind != IntKind::Counter && index.kind != IntKind::Index && index.kind != IntKind::LinIndex && index.kind != IntKind::Triple &&
                        index.kind != IntKind::Scaled)
                        return false;
                    IntInfo info = base;
                    info.kind    = IntKind::Address;
                    info.tripled = index.kind == IntKind::Triple;
                    info.lin     = index.kind == IntKind::LinIndex ? index.root : MicroReg::invalid();
                    info.scale   = index.kind == IntKind::Scaled ? ops[5].valueU64 * index.scale : ops[5].valueU64;
                    info.disp    = static_cast<int64_t>(ops[6].valueU64);
                    defineInt(ops[0].reg, info);
                    break;
                }
                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::LoadSignedExtRegMem:
                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                {
                    // A byte or word loaded and widened: the lane keeps the narrow width, since every use of
                    // the lane reads that many bits.
                    const bool amc     = inst.op == MicroInstrOpcode::LoadZeroExtAmcRegMem || inst.op == MicroInstrOpcode::LoadSignedExtAmcRegMem;
                    const auto srcBits = ops[amc ? 4 : 3].opBits;
                    const auto dstBits = ops[amc ? 3 : 2].opBits;
                    if (relocsBySlot.contains(inst.ref.get()) || !ops[0].reg.isVirtualInt() || (srcBits != MicroOpBits::B8 && srcBits != MicroOpBits::B16 && (srcBits != MicroOpBits::B32 || dstBits != MicroOpBits::B64)) || floats.contains(ops[0].reg.packed) ||
                        ints.contains(ops[0].reg.packed) || ops[0].reg == counter)
                        return false;
                    // An element read into a wider lane: a negative one would need the upper half too.
                    const bool isSigned = inst.op == MicroInstrOpcode::LoadSignedExtRegMem || inst.op == MicroInstrOpcode::LoadSignedExtAmcRegMem;
                    const bool narrow   = widened && srcBits != MicroOpBits::B32;
                    if (narrow ? isSigned && dstBits != MicroOpBits::B32 : !setBits(srcBits))
                        return false;
                    IntInfo addressBase;
                    if (!intInfo(ops[1].reg, addressBase))
                        return false;
                    uint32_t access = 0;
                    if (!loadedFrom(addressBase, ops, amc, 4, position, access, getNumBytes(srcBits)))
                        return false;
                    accesses[access].isSigned = isSigned;
                    Statement statement;
                    statement.kind   = Statement::Kind::Load;
                    statement.access = access;
                    if (srcBits == MicroOpBits::B32)
                    {
                        WideValue element;
                        element.isSigned = isSigned;
                        element.low      = newLane(statement, position);
                        defineWide(ops[0].reg, element);
                        break;
                    }
                    defineLaneFrom(ops[0].reg, statement, position);
                    if (narrow)
                        break;
                    ExactValue extension;
                    extension.isSigned             = isSigned;
                    extension.whole                = dstBits == MicroOpBits::B64;
                    extension.lhs                  = Operand{true, static_cast<uint32_t>(lanes.size() - 1)};
                    exactValues[ops[0].reg.packed] = extension;
                    break;
                }
                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadAmcRegMem:
                {
                    const bool amc = inst.op == MicroInstrOpcode::LoadAmcRegMem;
                    if (relocsBySlot.contains(inst.ref.get()) || (!ops[0].reg.isVirtualFloat() && !ops[0].reg.isVirtualInt()) || (amc && ops[4].opBits != MicroOpBits::B64))
                        return false;
                    // A load of an invariant address: read it once, ahead of the loops.
                    IntInfo addressBase;
                    IntInfo addressIndex;
                    if (!intInfo(ops[1].reg, addressBase))
                        return false;
                    const bool invariantAddress = addressBase.kind == IntKind::Invariant &&
                                                  (!amc || (intInfo(ops[2].reg, addressIndex) && addressIndex.kind == IntKind::Invariant && addressIndex.reloc < 0));
                    if (invariantAddress)
                    {
                        if (ops[0].reg.isVirtualFloat() && !setBits(ops[amc ? 3 : 2].opBits))
                            return false;
                        if (!cloneInvariantLoad(inst.op, ops[0].reg, ops[amc ? 3 : 2].opBits, addressBase.root, amc ? addressIndex.root : MicroReg::invalid(), amc ? ops[5].valueU64 : 0,
                                                static_cast<int64_t>(ops[amc ? 6 : 3].valueU64)))
                            return false;
                        break;
                    }
                    if ((!ops[0].reg.isVirtualFloat() && !ops[0].reg.isVirtualInt()) || floats.contains(ops[0].reg.packed) || ints.contains(ops[0].reg.packed) ||
                        ops[0].reg == counter || !setBits(ops[amc ? 3 : 2].opBits))
                        return false;
                    uint32_t access = 0;
                    if (!loadedFrom(addressBase, ops, amc, 3, position, access))
                        return false;
                    if (accesses[access].tripled)
                    {
                        // Elements of a group are told apart by their position, and the regions of different
                        // bases stay clear of each other: a load of the element this trip stored last reads
                        // the value that was stored.
                        int32_t stored = -1;
                        for (int32_t s = static_cast<int32_t>(statements.size()) - 1; s >= 0 && stored < 0; --s)
                        {
                            if (statements[s].kind != Statement::Kind::Store)
                                continue;
                            const Access& earlier = accesses[statements[s].access];
                            if (earlier.base == accesses[access].base && earlier.disp == accesses[access].disp && earlier.tripled)
                                stored = s;
                        }
                        if (stored >= 0 && statements[stored].lhs.isLane && accesses[statements[stored].access].floatValue == ops[0].reg.isVirtualFloat())
                        {
                            accesses.pop_back();
                            FloatInfo forwarded;
                            forwarded.kind                 = FloatKind::Lane;
                            forwarded.lane                 = statements[stored].lhs.index;
                            lanes[forwarded.lane].lastUsed = position;
                            defineLane(ops[0].reg, forwarded);
                            break;
                        }
                    }
                    Statement statement;
                    statement.kind   = Statement::Kind::Load;
                    statement.access = access;
                    defineLaneFrom(ops[0].reg, statement, position);
                    break;
                }
                case MicroInstrOpcode::LoadAmcMemReg:
                case MicroInstrOpcode::LoadMemReg:
                {
                    const bool amc = inst.op == MicroInstrOpcode::LoadAmcMemReg;
                    if (relocsBySlot.contains(inst.ref.get()))
                        return false;
                    const MicroReg    source = ops[amc ? 2 : 1].reg;
                    const MicroOpBits width  = ops[amc ? 4 : 2].opBits;
                    const bool        narrow = widened && (width == MicroOpBits::B8 || width == MicroOpBits::B16);
                    FloatInfo         value;
                    if ((!source.isVirtualFloat() && !source.isVirtualInt()) || (narrow ? !source.isVirtualInt() : !setBits(width)))
                        return false;
                    if (const auto wide = wideValues.find(source.packed); wide != wideValues.end() && bits != MicroOpBits::B32)
                        value = narrowWide(wide->second, position);
                    else if (!dataInfo(source, value))
                        return false;
                    if (amc && ops[3].opBits != MicroOpBits::B64)
                        return false;
                    uint32_t access = 0;
                    if (amc)
                    {
                        IntInfo base;
                        if (!intInfo(ops[0].reg, base) || !addAccess(base, ops[1].reg, ops[5].valueU64, static_cast<int64_t>(ops[6].valueU64), true, position, access, getNumBytes(width)))
                            return false;
                    }
                    else if (!addressOf(ops[0].reg, static_cast<int64_t>(ops[3].valueU64), true, position, access, getNumBytes(width)))
                        return false;
                    Statement statement;
                    statement.kind              = Statement::Kind::Store;
                    statement.lhs               = operandOf(value, position);
                    statement.access            = access;
                    accesses[access].floatValue = source.isVirtualFloat();
                    statements.push_back(statement);
                    hasStore = true;
                    break;
                }
                default:
                    return false;
            }
            if (inst.op != MicroInstrOpcode::LoadRegPtrReloc && relocsBySlot.contains(inst.ref.get()))
                return false;
        }
        // A computation whose result nothing reads, such as the opposite an absolute value replaces.
        {
            std::vector<bool> read(lanes.size(), false);
            const auto        mark = [&](const Operand& operand) {
                if (operand.isLane)
                    read[operand.index] = true;
            };
            std::vector<Statement> kept;
            for (const Statement& statement : std::views::reverse(statements))
            {
                const bool computes = statement.kind != Statement::Kind::Store && statement.kind != Statement::Kind::Accumulate;
                if (computes && statement.kind != Statement::Kind::Load && !read[statement.lane])
                {
                    lanes[statement.lane].defined  = 1;
                    lanes[statement.lane].lastUsed = 0;
                    continue;
                }
                if (statement.kind != Statement::Kind::Load)
                    mark(statement.lhs);
                if (statement.kind == Statement::Kind::Binary || statement.kind == Statement::Kind::Select)
                    mark(statement.rhs);
                if (statement.kind == Statement::Kind::Select)
                    mark(statement.mask);
                kept.push_back(statement);
            }
            std::ranges::reverse(kept);
            statements = std::move(kept);
        }
        if ((!hasStore && reductions.empty()) || bits == MicroOpBits::Zero || !pendingCarried.empty() || !clearedFloats.empty())
            return false;

        // Elements reached through three times the counter walk an array of three-element groups.
        // When the body is one computation repeated for each element of the group, on its own
        // element and with nothing crossing between them, the loop is the elementwise loop over the
        // flattened array: the three copies collapse into one statement list over a position that
        // runs three times as fast as the counter, and each pass of three registers covers whole
        // groups, so the original loop stays as the remainder.
        uint32_t   stride = 1;
        const bool groups = !widened && std::ranges::any_of(accesses, [](const Access& access) { return access.tripled; });
        if (!groups && body.size() > 41)
            return false;
        if (groups)
        {
            constexpr uint32_t groupSize = 3;
            const auto         esBytes   = static_cast<int64_t>(getNumBytes(bits));
            if (!std::ranges::all_of(accesses, [](const Access& access) { return access.tripled; }) || !reductions.empty() || !hasStore ||
                std::ranges::any_of(bases, [](const Base& base) { return base.lin.isValid(); }) || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
                return false;
            std::vector<uint32_t> parent(lanes.size());
            std::iota(parent.begin(), parent.end(), 0u);
            const auto find = [&](uint32_t x) {
                while (parent[x] != x)
                    x = parent[x] = parent[parent[x]];
                return x;
            };
            const auto join = [&](uint32_t a, uint32_t b) {
                parent[find(a)] = find(b);
            };
            for (const Statement& statement : statements)
            {
                switch (statement.kind)
                {
                    case Statement::Kind::Load: break;
                    case Statement::Kind::Binary:
                        if (statement.lhs.isLane)
                            join(statement.lane, statement.lhs.index);
                        if (statement.rhs.isLane)
                            join(statement.lane, statement.rhs.index);
                        break;
                    case Statement::Kind::Select:
                        for (const Operand& operand : {statement.lhs, statement.rhs, statement.mask})
                            if (operand.isLane)
                                join(statement.lane, operand.index);
                        break;
                    case Statement::Kind::Shift:
                    case Statement::Kind::Unary:
                        if (statement.lhs.isLane)
                            join(statement.lane, statement.lhs.index);
                        break;
                    case Statement::Kind::Store:
                        if (!statement.lhs.isLane)
                            return false;
                        break;
                    case Statement::Kind::Accumulate: return false;
                }
            }
            std::vector<uint32_t>              roots;
            std::vector<std::vector<uint32_t>> members;
            for (uint32_t index = 0; index < statements.size(); ++index)
            {
                const Statement& statement = statements[index];
                const uint32_t   root      = find(statement.kind == Statement::Kind::Store ? statement.lhs.index : statement.lane);
                size_t           slot      = 0;
                while (slot < roots.size() && roots[slot] != root)
                    ++slot;
                if (slot == roots.size())
                {
                    roots.push_back(root);
                    members.emplace_back();
                }
                members[slot].push_back(index);
            }
            if (roots.size() != groupSize)
                return false;

            // Every copy matches the first statement by statement, and reaches its own elements.
            const auto floorMod = [](int64_t value, int64_t modulus) {
                const int64_t rest = value % modulus;
                return rest < 0 ? rest + modulus : rest;
            };
            const auto&          reference = members[0];
            std::vector<int64_t> firstElement(groupSize);
            std::vector<int64_t> deltas(reference.size(), 0);
            for (uint32_t copy = 0; copy < groupSize; ++copy)
            {
                const auto& mine = members[copy];
                if (mine.size() != reference.size())
                    return false;
                std::map<uint32_t, uint32_t> laneMap;
                bool                         haveFirst = false;
                int64_t                      first     = 0;
                for (uint32_t k = 0; k < mine.size(); ++k)
                {
                    const Statement& a = statements[reference[k]];
                    const Statement& b = statements[mine[k]];
                    if (a.kind != b.kind || a.op != b.op || a.imm != b.imm)
                        return false;
                    const auto matches = [&](const Operand& x, const Operand& y) {
                        if (x.isLane != y.isLane)
                            return false;
                        if (!x.isLane)
                            return x.index == y.index;
                        const auto it = laneMap.find(y.index);
                        return it != laneMap.end() && it->second == x.index;
                    };
                    switch (a.kind)
                    {
                        case Statement::Kind::Load: break;
                        case Statement::Kind::Binary:
                            if (!matches(a.lhs, b.lhs) || !matches(a.rhs, b.rhs))
                                return false;
                            break;
                        case Statement::Kind::Select:
                            if (!matches(a.lhs, b.lhs) || !matches(a.rhs, b.rhs) || !matches(a.mask, b.mask))
                                return false;
                            break;
                        case Statement::Kind::Shift:
                        case Statement::Kind::Unary:
                        case Statement::Kind::Store:
                            if (!matches(a.lhs, b.lhs))
                                return false;
                            break;
                        case Statement::Kind::Accumulate: return false;
                    }
                    if (a.kind != Statement::Kind::Store)
                        laneMap[b.lane] = a.lane;
                    if (a.kind == Statement::Kind::Load || a.kind == Statement::Kind::Store)
                    {
                        const Access& x = accesses[a.access];
                        const Access& y = accesses[b.access];
                        if (x.base != y.base || x.store != y.store || x.disp % esBytes != 0 || y.disp % esBytes != 0)
                            return false;
                        const int64_t element = y.disp / esBytes;
                        if (!haveFirst)
                        {
                            haveFirst = true;
                            first     = element;
                        }
                        const int64_t delta = element - first;
                        if (copy == 0)
                            deltas[k] = delta;
                        else if (deltas[k] != delta)
                            return false;
                    }
                }
                if (!haveFirst)
                    return false;
                firstElement[copy] = first;
            }
            // Within a copy every access lands on its own residue of the group size, and the copies
            // take the three residues in turn on the same group row, so no two copies reach one element.
            int64_t row = 0;
            for (uint32_t copy = 0; copy < groupSize; ++copy)
            {
                const int64_t residue = floorMod(firstElement[copy], groupSize);
                const int64_t base    = (firstElement[copy] - residue) / groupSize;
                if (copy == 0)
                    row = base;
                else if (base != row)
                    return false;
                for (uint32_t other = 0; other < copy; ++other)
                    if (floorMod(firstElement[other], groupSize) == residue)
                        return false;
            }
            for (const int64_t delta : deltas)
                if (floorMod(delta, groupSize) != 0)
                    return false;

            // Keep the first copy, its accesses moved to the flattened position.
            std::vector<uint32_t>  laneRemap(lanes.size(), ~0u);
            std::vector<Lane>      keptLanes;
            std::vector<Access>    keptAccesses;
            std::vector<Statement> keptStatements;
            const auto             remapOperand = [&](Operand operand) {
                if (operand.isLane)
                    operand.index = laneRemap[operand.index];
                return operand;
            };
            uint32_t accessOrdinal = 0;
            for (const uint32_t index : reference)
            {
                Statement statement = statements[index];
                statement.lhs       = remapOperand(statement.lhs);
                statement.rhs       = remapOperand(statement.rhs);
                statement.mask      = remapOperand(statement.mask);
                if (statement.kind != Statement::Kind::Store)
                {
                    laneRemap[statement.lane] = static_cast<uint32_t>(keptLanes.size());
                    keptLanes.push_back(lanes[statement.lane]);
                    statement.lane = laneRemap[statement.lane];
                }
                if (statement.kind == Statement::Kind::Load || statement.kind == Statement::Kind::Store)
                {
                    Access access = accesses[statement.access];
                    access.disp   = (row * groupSize + deltas[accessOrdinal++]) * esBytes;
                    keptAccesses.push_back(access);
                    statement.access = static_cast<uint32_t>(keptAccesses.size() - 1);
                }
                keptStatements.push_back(statement);
            }
            lanes      = std::move(keptLanes);
            accesses   = std::move(keptAccesses);
            statements = std::move(keptStatements);
            stride     = groupSize;
        }
        if (bits == MicroOpBits::B8 || bits == MicroOpBits::B16)
        {
            // Byte and word lanes are integer only and fold on the wider lanes of their sums.
            if (std::ranges::any_of(floats, [](const auto& entry) { return MicroReg::fromPacked(entry.first).isVirtualFloat(); }) ||
                std::ranges::any_of(splats, [](const Splat& splat) { return splat.root.isVirtualFloat(); }))
                return false;
        }
        // Every instruction that names a carried register belongs to its reduction.
        for (const Reduction& reduction : reductions)
        {
            uint32_t named = 0;
            for (const Copy& inst : body)
            {
                const MicroInstr* real   = storage.ptr(inst.ref);
                const auto        useDef = real->collectUseDef(operands, context.encoder);
                if (std::ranges::contains(useDef.uses, reduction.reg) || std::ranges::contains(useDef.defs, reduction.reg))
                    ++named;
            }
            const auto extra = copyMentions.find(reduction.reg.packed);
            if (named != reduction.mentions + (extra == copyMentions.end() ? 0 : extra->second))
                return false;
        }
        // A fused multiply-add the vector form would not contract differs from the scalar remainder.
        if (hasMulAdd && cfg.math.fma && !cfg.math.noNaN)
            return false;
        // The loop must not carry or export anything but the counter.
        {
            for (uint32_t i = 0; i < order.size(); ++i)
            {
                if (i > header && i + 2 < jump)
                    continue;
                const MicroInstr* inst = storage.ptr(order[i]);
                if (!inst)
                    return false;
                const auto uses = inst->collectUseDef(operands, context.encoder).uses;
                // A relocation base is redefined by the vector path, so later readers still find it.
                if (std::ranges::any_of(definedRegs, [&](MicroReg reg) {
                        return !std::ranges::contains(relocRegs, reg) && !std::ranges::any_of(reductions, [&](const Reduction& r) { return r.reg == reg; }) && std::ranges::contains(uses, reg);
                    }))
                    return false;
            }
        }

        const uint64_t        elementSize = getNumBytes(bits);
        constexpr MicroOpBits vectorBits  = MicroOpBits::B256;
        constexpr uint64_t    vectorBytes = 32;
        const uint64_t        singleLanes = vectorBytes / elementSize;

        // The counter starts at a small constant, as it does in a loop over the interior of a row, or
        // at a value only the running program knows, as the inner loop of a triangular nest does. The
        // vector passes count from there; the flattened position of a group counts from zero.
        uint64_t   start        = 0;
        const bool dynamicStart = !constantStart(context, order, header, counter, start);
        if (start > 0x0FFFFFFF || ((start || dynamicStart) && stride > 1))
            return false;

        // Elements a few bytes apart: one read of the bytes that eight groups span serves every
        // element of the group, each taken out by its own byte table.
        struct Window
        {
            uint32_t base    = 0;
            uint32_t step    = 0;
            int64_t  disp    = 0;
            uint32_t extent  = 0; // bytes of a group between the first element read and the end of the last
            bool     tripled = false;
            bool     open    = true; // no store follows its first read yet, so a later read may join it
        };
        struct ByteTable
        {
            uint32_t window  = 0;
            uint64_t indices = 0; // where each lane finds its byte in its half of the window
        };
        std::vector<Window>    windows;
        std::vector<ByteTable> byteTables;
        std::vector<uint32_t>  tableOf(accesses.size(), 0);
        const auto             isStrided = [](const Access& access) { return access.step != access.bytes; };
        if (widened)
        {
            std::vector<uint32_t> windowOf(accesses.size(), 0);
            for (uint32_t i = 0; i < accesses.size(); ++i)
            {
                const Access& access = accesses[i];
                if (access.store)
                {
                    for (Window& window : windows)
                        window.open = false;
                }
                if (!isStrided(access))
                    continue;
                if (access.isSigned)
                    return false;
                uint32_t index = 0;
                for (; index < windows.size(); ++index)
                {
                    Window&       window = windows[index];
                    const int64_t first  = std::min(window.disp, access.disp);
                    const int64_t last   = std::max(window.disp + window.extent, access.disp + 1);
                    if (!window.open || window.base != access.base || window.step != access.step || window.tripled != access.tripled || last - first > access.step)
                        continue;
                    window.disp   = first;
                    window.extent = static_cast<uint32_t>(last - first);
                    break;
                }
                if (index == windows.size())
                    windows.push_back({.base = access.base, .step = access.step, .disp = access.disp, .extent = 1, .tripled = access.tripled});
                windowOf[i] = index;
            }
            for (uint32_t i = 0; i < accesses.size(); ++i)
            {
                const Access& access = accesses[i];
                if (!isStrided(access))
                    continue;
                // The upper half ends with the last byte the eight groups read, and never beyond it.
                const Window&  window = windows[windowOf[i]];
                const uint32_t span   = 7 * window.step + window.extent;
                if (span < K_MICRO_128_BIT_BYTES)
                    return false;
                ByteTable      table{.window = windowOf[i]};
                const uint64_t offset = static_cast<uint64_t>(access.disp - window.disp);
                for (uint32_t lane = 0; lane < 8; ++lane)
                {
                    const uint64_t index = offset + static_cast<uint64_t>(lane) * window.step - (lane >= 4 ? span - K_MICRO_128_BIT_BYTES : 0);
                    SWC_ASSERT(index < K_MICRO_128_BIT_BYTES);
                    table.indices |= index << (lane * 8);
                }
                tableOf[i] = static_cast<uint32_t>(byteTables.size());
                byteTables.push_back(table);
            }
            if (byteTables.size() > 8)
                return false;
        }
        const auto storesElement = [&](uint32_t bytes) {
            return widened && std::ranges::any_of(accesses, [&](const Access& access) { return access.store && access.bytes == bytes; });
        };
        // The dword orders that undo the interleaving of the packs, and the masks ahead of them.
        const bool     storesBytes = storesElement(1);
        const bool     storesWords = storesElement(2);
        const uint32_t tableRegs   = static_cast<uint32_t>(byteTables.size()) + storesBytes + storesWords;
        if (widened)
        {
            for (const Statement& statement : statements)
            {
                const uint32_t bytes = statement.kind == Statement::Kind::Store ? accesses[statement.access].bytes : 0;
                if (bytes && bytes < sizeof(uint32_t) && maxOf(statement.lhs) >= uint64_t{1} << bytes * 8)
                    splatImmediate((uint64_t{1} << bytes * 8) - 1);
            }
        }

        // Lane pressure picks the group size: registers live at once, plus the broadcasts.
        uint32_t maxLive = 1;
        for (uint32_t position = 0; position < body.size(); ++position)
        {
            uint32_t live = 0;
            for (const Lane& lane : lanes)
                if (lane.defined <= position && position <= lane.lastUsed)
                    ++live;
            maxLive = std::max(maxLive, live);
        }
        const bool usesReductionMask = std::ranges::any_of(reductions, &Reduction::usesMask);
        const bool usesUnsignedBias  = std::ranges::any_of(reductions, &Reduction::usesBias);
        // Keep lanes in biased form after their definition when every reader is an
        // unsigned reduction. A store, arithmetic operation, or signed reduction
        // requires the raw lane and a separate temporary for the biased copy.
        if (usesUnsignedBias)
        {
            for (const Statement& statement : statements)
            {
                if (statement.kind == Statement::Kind::Load)
                    continue;
                if (statement.lhs.isLane)
                {
                    Lane& lane = lanes[statement.lhs.index];
                    if (statement.kind == Statement::Kind::Accumulate && reductions[statement.lane].usesBias())
                        lane.usesBias = true;
                    else
                        lane.usesRaw = true;
                }
                if ((statement.kind == Statement::Kind::Binary || statement.kind == Statement::Kind::Select) && statement.rhs.isLane)
                    lanes[statement.rhs.index].usesRaw = true;
                if (statement.kind == Statement::Kind::Select && statement.mask.isLane)
                    lanes[statement.mask.index].usesRaw = true;
            }
        }
        const bool     needsBiasedCopy  = usesUnsignedBias && std::ranges::any_of(lanes, [](const Lane& lane) { return lane.usesBias && lane.usesRaw; });
        const uint32_t reductionScratch = usesReductionMask + usesUnsignedBias + needsBiasedCopy;
        const uint32_t reserved         = std::min<uint32_t>(static_cast<uint32_t>(splats.size()) + tableRegs, 8) + reductionScratch;
        const uint32_t transientRegs    = usesUnsignedBias ? static_cast<uint32_t>(CallConv::get(context.callConvKind).floatTransientRegs.size()) : 15;
        const bool     limitToTransient = usesUnsignedBias && !immBound && transientRegs < 15;
        const uint32_t registerLimit    = limitToTransient ? transientRegs : 15;
        maxLive += static_cast<uint32_t>(reductions.size() + windows.size());
        // A runtime short path also pays for the Windows prologue. Keep its dynamic
        // unsigned groups inside the calling convention's transient vector registers.
        if (limitToTransient && registerLimit < reserved + maxLive)
            return false;
        const uint32_t budget = registerLimit - reserved;
        if (stride > 1 && (budget / maxLive < stride || (immBound && boundImm > 0x1FFFFF)))
            return false;
        const uint32_t groupRegs  = stride > 1 ? stride : (budget / maxLive >= 4 ? 4 : (budget / maxLive >= 2 ? 2 : 1));
        const uint64_t groupBytes = groupRegs * vectorBytes;
        const uint64_t groupLanes = groupBytes / elementSize;
        // What one pass of the main loop takes off the counter: a group of three registers holds
        // as many whole groups as a register holds elements.
        const uint64_t passUnits = stride > 1 ? singleLanes : groupLanes;
        // Require three groups to amortize the qword fold. Keep the 48-element
        // threshold when the transient-register limit makes the groups smaller.
        const uint64_t minimumVectorTrips = usesReductionMask ? 3 * (limitToTransient ? 4 * singleLanes : passUnits) : singleLanes;
        if (immBound && boundImm < start + std::max(2 * passUnits, minimumVectorTrips))
            return false;

        // Same-base accesses decide their overlap statically. Every pair that involves a store is
        // examined: statements run across the whole group one after the other, so a pair keeps the
        // scalar result only when its two accesses do not meet at different iterations of one
        // window. Whatever the pair, the later access lying above the earlier one in memory is
        // harmful (a store reaching a load of a later iteration, or a load of an earlier one);
        // two stores are also harmful in the other direction, where the earlier store would be
        // overwritten out of order.
        struct Pair
        {
            uint32_t first  = 0; // earlier in the body
            uint32_t second = 0;
            bool     both   = false; // two stores
        };
        std::vector<Pair> pairs;
        for (uint32_t x = 0; x < accesses.size(); ++x)
            for (uint32_t y = x + 1; y < accesses.size(); ++y)
            {
                const Access& a = accesses[x];
                const Access& b = accesses[y];
                if (!a.store && !b.store)
                    continue;
                if (a.position > b.position)
                    pairs.push_back({y, x, a.store && b.store});
                else
                    pairs.push_back({x, y, a.store && b.store});
            }
        for (const Pair& pair : pairs)
        {
            const Access& first  = accesses[pair.first];
            const Access& second = accesses[pair.second];
            if (bases[first.base] != bases[second.base])
                continue;
            const int64_t diff = second.disp - first.disp; // second minus first, bytes
            const int64_t span = static_cast<int64_t>(stride > 1 ? groupBytes : groupLanes * first.step);
            if (first.step != second.step)
                return false;
            if (pair.both ? (diff != 0 && diff > -span && diff < span) : (diff > 0 && diff < span))
                return false;
        }

        const uint64_t intNeeded   = 13 + byteTables.size() + bases.size() * 3 + 2 * accesses.size() + 8 * pairs.size() + 4 * invLoads.size() * accesses.size() + 3 * splats.size() + 2 * reductions.size() + 2;
        const uint64_t floatNeeded = splats.size() * 3 + lanes.size() * groupRegs + reductions.size() * (groupRegs + 6) + reductionScratch + 2 +
                                     (widened ? 4 * tableRegs + 2 + (groupRegs + 1) * (3 * windows.size() + 3 * accesses.size()) : 0);
        if (nextInt + intNeeded >= MicroReg::K_MAX_INDEX || nextFloat + floatNeeded >= MicroReg::K_MAX_INDEX)
            return false;
        const auto freshInt = [&] {
            return MicroReg::virtualIntReg(nextInt++);
        };
        const auto freshFloat = [&] {
            return MicroReg::virtualFloatReg(nextFloat++);
        };

        // The position the vector loops address through: the counter, or its flattened form.
        const MicroReg flat = stride > 1 ? freshInt() : counter;

        const uint64_t groupId    = builder.createLabel().get();
        const uint64_t singleId   = builder.createLabel().get();
        const uint64_t singleTest = builder.createLabel().get();
        const uint64_t tailTest   = builder.createLabel().get();
        const uint64_t doneId     = builder.createLabel().get();

        const LoopEmitter emitter{storage, operands, headerRef};
        const auto        emitBinaryReg = [&](MicroReg dst, MicroReg src, MicroOp operation) {
            const auto args = MicroOperands::regRegOp(dst, src, MicroOpBits::B64, operation);
            emitter.emit(MicroInstrOpcode::OpBinaryRegReg, args);
        };
        const auto emitCompareReg = [&](MicroReg lhs, MicroReg rhs) {
            const auto args = MicroOperands::regReg(lhs, rhs, MicroOpBits::B64);
            emitter.emit(MicroInstrOpcode::CmpRegReg, args);
        };
        const auto emitCopy = [&](MicroReg dst, MicroReg src) {
            const auto args = MicroOperands::regReg(dst, src, MicroOpBits::B64);
            emitter.emit(MicroInstrOpcode::LoadRegReg, args);
        };
        const auto emitLoadImm = [&](MicroReg dst, uint64_t value) {
            const auto args = MicroOperands::regImm(dst, MicroOpBits::B64, ApInt(value, 64));
            emitter.emit(MicroInstrOpcode::LoadRegImm, args);
        };
        const auto emitLea = [&](MicroReg dst, MicroReg base, MicroReg index, uint64_t scale, int64_t disp) {
            const auto args = MicroOperands::regAmc<8>(dst, base, index, MicroOpBits::B64, MicroOpBits::B64, scale, static_cast<uint64_t>(disp));
            emitter.emit(MicroInstrOpcode::LoadAddrAmcRegMem, args);
        };
        // The condition to leave for the scalar loop when the bound is below `count` lanes.
        const MicroCond belowCond = signedLoop ? MicroCond::Less : MicroCond::Below;
        const MicroCond aboveCond = signedLoop ? MicroCond::Greater : MicroCond::Above;
        const MicroCond doneCond  = signedLoop ? MicroCond::GreaterOrEqual : MicroCond::AboveOrEqual;

        // The trips left when the counter starts at a runtime value. Both ends stay within 31 bits.
        const MicroReg trips     = dynamicStart ? freshInt() : MicroReg::invalid();
        const auto     emitTrips = [&](MicroReg dst) {
            if (immBound)
                emitLoadImm(dst, boundImm);
            else
                emitCopy(dst, boundReg);
            emitBinaryReg(dst, counter, MicroOp::Subtract);
        };
        if (dynamicStart)
        {
            emitter.compareImm(counter, 0x7FFFFFFF);
            emitter.jump(MicroCond::Above, scalarId);
            if (!immBound)
            {
                emitter.compareImm(boundReg, 0x7FFFFFFF);
                emitter.jump(MicroCond::Above, scalarId);
            }
            emitTrips(trips);
            emitter.compareImm(trips, minimumVectorTrips);
            emitter.jump(MicroCond::Less, scalarId);
        }
        else if (!immBound)
        {
            emitter.compareImm(boundReg, start + minimumVectorTrips);
            emitter.jump(belowCond, scalarId);
            emitter.compareImm(boundReg, 0x7FFFFFFF);
            emitter.jump(aboveCond, scalarId);
        }

        // One adjusted base register per distinct base: relocation clone, row offset applied.
        struct BaseRegs
        {
            MicroReg adjusted = MicroReg::invalid();
        };
        std::vector<BaseRegs> baseRegs(bases.size());
        std::vector<int32_t>  clonedRelocs;
        const auto            cloneReloc = [&](int32_t ordinal, MicroReg dst) {
            const Copy&       source  = body[static_cast<size_t>(ordinal)];
            MicroInstrOperand args[3] = {};
            std::copy_n(source.ops, 3, args);
            args[0].reg                = dst;
            const MicroInstrRef newRef = emitter.emit(MicroInstrOpcode::LoadRegPtrReloc, args);
            for (MicroRelocation reloc : *relocsBySlot.find(source.ref.get()))
            {
                reloc.instructionRef = newRef;
                builder.addRelocation(reloc);
            }
        };
        for (const int32_t ordinal : relocOrdinals)
        {
            cloneReloc(ordinal, body[static_cast<size_t>(ordinal)].ops[0].reg);
            clonedRelocs.push_back(ordinal);
        }
        for (const InvClone& clone : invClones)
            emitter.emit(clone.op, std::span<const MicroInstrOperand>(clone.ops, clone.count));
        for (uint32_t i = 0; i < bases.size(); ++i)
        {
            // The clone defines the loop's own register, so a reader after the loop finds it set
            // on the vector path too.
            const MicroReg plain = bases[i].root;
            if (bases[i].reloc >= 0 && !std::ranges::contains(clonedRelocs, bases[i].reloc))
            {
                cloneReloc(bases[i].reloc, plain);
                clonedRelocs.push_back(bases[i].reloc);
            }
            if (!bases[i].lin.isValid())
            {
                baseRegs[i].adjusted = plain;
                continue;
            }
            // base + sext(r) * size, valid while sext(r) + bound - 1 stays within 32 signed bits.
            const MicroReg extended = freshInt();
            {
                const auto args = MicroOperands::regRegExtend(extended, bases[i].lin, MicroOpBits::B64, MicroOpBits::B32);
                emitter.emit(MicroInstrOpcode::LoadSignedExtRegReg, args);
            }
            const MicroReg limit = freshInt();
            emitCopy(limit, extended);
            if (immBound)
                emitter.binaryImm(limit, MicroOp::Add, boundImm - 1);
            else
            {
                emitBinaryReg(limit, boundReg, MicroOp::Add);
                emitter.binaryImm(limit, MicroOp::Subtract, 1);
            }
            emitter.compareImm(limit, 0x7FFFFFFF);
            emitter.jump(MicroCond::Greater, scalarId);
            baseRegs[i].adjusted = freshInt();
            emitLea(baseRegs[i].adjusted, plain, extended, elementSize, 0);
        }

        // Accesses of different bases that come within one window in a harmful direction run scalar.
        std::vector<MicroReg> pointers(accesses.size(), MicroReg::invalid());
        const auto            pointerOf = [&](uint32_t access) {
            if (!pointers[access].isValid())
            {
                pointers[access]     = freshInt();
                MicroReg   index     = counter;
                uint64_t   scale     = stride > 1 ? elementSize : accesses[access].step;
                const bool isTripled = stride == 1 && accesses[access].tripled;
                if (isTripled)
                {
                    index = freshInt();
                    scale /= 3;
                    emitLea(index, counter, counter, 2, 0);
                }
                emitLea(pointers[access], baseRegs[accesses[access].base].adjusted, index, scale, accesses[access].disp);
            }
            return pointers[access];
        };
        const auto emitWindowCheck = [&](uint32_t earlier, uint32_t later) {
            const MicroReg distance = freshInt();
            emitCopy(distance, pointerOf(later));
            emitBinaryReg(distance, pointerOf(earlier), MicroOp::Subtract);
            emitter.binaryImm(distance, MicroOp::Subtract, 1);
            emitter.compareImm(distance, groupLanes * accesses[later].step - 2);
            emitter.jump(MicroCond::BelowOrEqual, scalarId);
        };
        // Reordering the copies of a group, or walking two regions at different speeds, needs the
        // regions the loop reaches through different bases to stay clear of each other altogether,
        // not only inside one pass.
        const auto emitSpanCheck = [&](uint32_t earlier, uint32_t later) {
            const MicroReg distance = freshInt();
            emitCopy(distance, pointerOf(later));
            emitBinaryReg(distance, pointerOf(earlier), MicroOp::Subtract);
            const uint64_t earlierStep = accesses[earlier].step;
            const uint64_t laterStep   = accesses[later].step;
            if (immBound)
            {
                emitter.binaryImm(distance, MicroOp::Add, boundImm * laterStep - 1);
                emitter.compareImm(distance, boundImm * (earlierStep + laterStep) - 2);
            }
            else
            {
                const auto emitSpan = [&](uint64_t step) {
                    const MicroReg span = freshInt();
                    emitCopy(span, boundReg);
                    emitter.binaryImm(span, MicroOp::MultiplyUnsigned, step);
                    return span;
                };
                const MicroReg span = emitSpan(laterStep);
                emitBinaryReg(distance, span, MicroOp::Add);
                emitter.binaryImm(distance, MicroOp::Subtract, 1);
                const MicroReg limit = emitSpan(earlierStep + laterStep);
                emitter.binaryImm(limit, MicroOp::Subtract, 2);
                emitCompareReg(distance, limit);
            }
            emitter.jump(MicroCond::BelowOrEqual, scalarId);
        };
        std::set<std::tuple<uint32_t, int64_t, uint32_t, int64_t>> spanChecked;
        for (const Pair& pair : pairs)
        {
            if (bases[accesses[pair.first].base] == bases[accesses[pair.second].base])
                continue;
            const Access& first  = accesses[pair.first];
            const Access& second = accesses[pair.second];
            // Elements of two sizes drift apart as the loop advances: no window holds for all of it.
            if (stride > 1 || first.step != second.step)
            {
                if (spanChecked.insert({first.base, first.disp, second.base, second.disp}).second)
                    emitSpanCheck(pair.first, pair.second);
                continue;
            }
            emitWindowCheck(pair.first, pair.second);
            if (pair.both)
                emitWindowCheck(pair.second, pair.first);
        }

        // A store of the loop must not reach a value read ahead of it.
        for (const InvLoad& load : invLoads)
            for (uint32_t storeIndex = 0; storeIndex < accesses.size(); ++storeIndex)
            {
                if (!accesses[storeIndex].store)
                    continue;
                const MicroReg address = freshInt();
                if (load.index.isValid())
                    emitLea(address, load.base, load.index, load.scale, load.disp);
                else
                {
                    const auto args = MicroOperands::regMem(address, load.base, MicroOpBits::B64, static_cast<uint64_t>(load.disp));
                    emitter.emit(MicroInstrOpcode::LoadAddrRegMem, args);
                }
                emitBinaryReg(address, pointerOf(storeIndex), MicroOp::Subtract);
                emitter.binaryImm(address, MicroOp::Add, load.bytes - 1);
                if (immBound)
                    emitter.compareImm(address, boundImm * accesses[storeIndex].step + load.bytes - 1);
                else
                {
                    const MicroReg length = freshInt();
                    emitCopy(length, boundReg);
                    if (accesses[storeIndex].tripled)
                        emitter.binaryImm(length, MicroOp::MultiplyUnsigned, 3);
                    const uint64_t scale = accesses[storeIndex].tripled ? accesses[storeIndex].step / 3 : accesses[storeIndex].step;
                    if (scale > 1)
                        emitter.binaryImm(length, MicroOp::ShiftLeft, static_cast<uint64_t>(std::countr_zero(scale)));
                    emitter.binaryImm(length, MicroOp::Add, load.bytes - 1);
                    emitCompareReg(address, length);
                }
                emitter.jump(MicroCond::Below, scalarId);
            }

        // Broadcast every invariant operand.
        std::vector<MicroReg> splatRegs(splats.size());
        for (uint32_t i = 0; i < splats.size(); ++i)
        {
            MicroReg source = splats[i].root;
            if (splats[i].immediate || source.isVirtualInt())
            {
                // An integer lane value: move it into a vector register first. A byte or word value is
                // repeated across 32 bits and broadcast as a doubleword.
                const MicroOpBits width   = !splats[i].widened ? bits : bits == MicroOpBits::B8 ? MicroOpBits::B16
                                                                                                : MicroOpBits::B32;
                const bool        narrow  = width == MicroOpBits::B8 || width == MicroOpBits::B16;
                const uint64_t    pattern = width == MicroOpBits::B8 ? 0x01010101u : 0x00010001u;
                if (splats[i].immediate)
                {
                    source = freshInt();
                    emitLoadImm(source, narrow ? (splats[i].value & getBitsMask(width)) * pattern : splats[i].value);
                }
                else if (narrow)
                {
                    const MicroReg repeated = freshInt();
                    emitCopy(repeated, source);
                    emitter.binaryImm(repeated, MicroOp::And, getBitsMask(width));
                    emitter.binaryImm(repeated, MicroOp::MultiplyUnsigned, pattern);
                    source = repeated;
                }
                const MicroReg moved = freshFloat();
                const auto     args  = MicroOperands::regReg(moved, source, narrow ? MicroOpBits::B32 : width);
                emitter.emit(MicroInstrOpcode::LoadRegReg, args);
                source = moved;
            }
            else if (splats[i].ordinal >= 0)
            {
                const Copy& constant      = body[static_cast<size_t>(splats[i].ordinal)];
                source                    = freshFloat();
                MicroInstrOperand args[3] = {};
                std::copy_n(constant.ops, 3, args);
                args[0].reg = source;
                emitter.emit(MicroInstrOpcode::LoadRegImm, args);
            }
            splatRegs[i]         = freshFloat();
            const auto broadcast = MicroOperands::regRegOp(splatRegs[i], source, vectorBits, bits == MicroOpBits::B64 ? MicroOp::VecBroadcast64 : MicroOp::VecBroadcast32);
            emitter.emit(MicroInstrOpcode::VecUnaryRegReg, broadcast);
        }

        // Eight indices of one byte each, one per lane. In a table that moves bytes, the upper three
        // of a lane read none and clear it.
        const auto emitTable = [&](uint64_t indices, bool movesBytes) {
            const auto broadcast = [&](uint64_t value, MicroOpBits width, MicroOp op) {
                const MicroReg source = freshInt();
                emitLoadImm(source, value);
                const MicroReg moved = freshFloat();
                const auto     move  = MicroOperands::regReg(moved, source, width);
                emitter.emit(MicroInstrOpcode::LoadRegReg, move);
                const MicroReg result = freshFloat();
                const auto     spread = MicroOperands::regRegOp(result, moved, vectorBits, op);
                emitter.emit(MicroInstrOpcode::VecUnaryRegReg, spread);
                return result;
            };
            const MicroReg table = broadcast(indices, MicroOpBits::B64, MicroOp::VecWidenLoU8To32);
            if (movesBytes)
            {
                const auto args = MicroOperands::regRegRegOp(table, table, broadcast(0x80808000, MicroOpBits::B32, MicroOp::VecBroadcast32), vectorBits, MicroOp::VecOr);
                emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
            }
            return table;
        };
        std::vector<MicroReg> tableReg;
        tableReg.reserve(byteTables.size());
        for (const ByteTable& table : byteTables)
            tableReg.push_back(emitTable(table.indices, true));
        const MicroReg byteOrder = storesBytes ? emitTable(0x0703060205010400, false) : MicroReg::invalid();
        const MicroReg wordOrder = storesWords ? emitTable(0x0706030205040100, false) : MicroReg::invalid();

        // The ends of the group and single loops.
        const MicroReg groupEnd  = freshInt();
        const MicroReg singleEnd = freshInt();
        const auto     emitEnd   = [&](MicroReg end, uint64_t lanesPerPass) {
            if (dynamicStart)
            {
                emitTrips(end);
                emitter.binaryImm(end, MicroOp::And, ~(lanesPerPass - 1));
                emitBinaryReg(end, counter, MicroOp::Add);
            }
            else if (immBound)
                emitLoadImm(end, start + ((boundImm - start) & ~(lanesPerPass - 1)));
            else
            {
                emitCopy(end, boundReg);
                if (start)
                    emitter.binaryImm(end, MicroOp::Subtract, start);
                emitter.binaryImm(end, MicroOp::And, ~(lanesPerPass - 1));
                if (start)
                    emitter.binaryImm(end, MicroOp::Add, start);
            }
        };
        emitEnd(groupEnd, passUnits);
        if (!usesReductionMask)
            emitEnd(singleEnd, singleLanes);

        std::vector<std::vector<MicroReg>> laneRegs(lanes.size());
        for (auto& regs : laneRegs)
            for (uint32_t i = 0; i < groupRegs; ++i)
                regs.push_back(freshFloat());

        // Flipping a qword's sign bit maps unsigned order to signed order.
        // Build the bias in SIMD registers to preserve the scalar fallback's
        // GP register budget.
        const MicroReg unsignedBias = usesUnsignedBias ? freshFloat() : MicroReg::invalid();
        if (usesUnsignedBias)
        {
            const auto clear = MicroOperands::reg(unsignedBias, vectorBits);
            emitter.emit(MicroInstrOpcode::ClearReg, clear);

            const auto ones = MicroOperands::regRegRegOp(unsignedBias, unsignedBias, unsignedBias, vectorBits, MicroOp::VecCmpEq64);
            emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, ones);

            const auto shift = MicroOperands::regRegOpImm(unsignedBias, unsignedBias, vectorBits, MicroOp::VecShiftLeft64, ApInt(63, 8));
            emitter.emit(MicroInstrOpcode::OpBinaryRegRegImm, shift);
        }
        const auto bias = [&](MicroReg dst, MicroReg src, MicroOpBits width) {
            const auto args = MicroOperands::regRegRegOp(dst, src, unsignedBias, width, MicroOp::VecXor);
            emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
        };

        // One accumulator register per reduction and copy, set to the identity of its operation.
        std::vector<std::vector<MicroReg>> accRegs(reductions.size());
        for (uint32_t r = 0; r < reductions.size(); ++r)
        {
            const Reduction& reduction = reductions[r];
            for (uint32_t i = 0; i < groupRegs; ++i)
                accRegs[r].push_back(freshFloat());
            // A min or max starts from the register's own value, which it leaves unchanged.
            MicroReg source = reduction.reg;
            if (reduction.select == ReductionSelect::None)
            {
                source = freshInt();
                emitLoadImm(source, reduction.scalarOp == MicroOp::And ? ~uint64_t{0} : 0);
            }
            const MicroReg moved = freshFloat();
            const auto     args  = MicroOperands::regReg(moved, source, reduction.laneBits());
            emitter.emit(MicroInstrOpcode::LoadRegReg, args);
            const auto broadcast = MicroOperands::regRegOp(accRegs[r][0], moved, vectorBits, reduction.wide ? MicroOp::VecBroadcast64 : MicroOp::VecBroadcast32);
            emitter.emit(MicroInstrOpcode::VecUnaryRegReg, broadcast);
            if (reduction.usesBias())
                bias(accRegs[r][0], accRegs[r][0], vectorBits);
            for (uint32_t i = 1; i < groupRegs; ++i)
            {
                const auto copy = MicroOperands::regReg(accRegs[r][i], accRegs[r][0], vectorBits);
                emitter.emit(MicroInstrOpcode::LoadRegReg, copy);
            }
        }

        const MicroReg reductionMask    = usesReductionMask ? freshFloat() : MicroReg::invalid();
        const MicroReg biasedLane       = needsBiasedCopy ? freshFloat() : MicroReg::invalid();
        const auto     combineReduction = [&](const Reduction& reduction, MicroReg dst, MicroReg src, MicroOpBits width, MicroOp operation) {
            auto args = MicroOperands::regRegRegOp(dst, dst, src, width, operation);
            if (!reduction.usesMask())
            {
                emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
                return;
            }

            // AVX2 compares signed qwords but has no packed qword min or max.
            // Every byte of a selected qword receives the same mask bit.
            args[0].reg = reductionMask;
            if (reduction.wantsMax())
                std::swap(args[1].reg, args[2].reg);
            emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
            args[0].reg     = dst;
            args[1].reg     = src;
            args[2].reg     = reductionMask;
            args[4].microOp = MicroOp::VecBlendVB;
            emitter.emit(MicroInstrOpcode::OpTernaryRegRegReg, args);
        };

        const auto emitPass = [&](uint32_t count) {
            const auto operandReg = [&](const Operand& operand, uint32_t copyIndex) {
                return operand.isLane ? laneRegs[operand.index][copyIndex] : splatRegs[operand.index];
            };
            const auto emitAccess = [&](MicroInstrOpcode op, MicroReg value, const Access& access, MicroReg index, uint64_t scale, int64_t disp, MicroOpBits width, MicroOp widen = MicroOp::Add) {
                const bool        load    = op != MicroInstrOpcode::LoadAmcMemReg;
                MicroInstrOperand args[8] = {};
                args[load ? 0 : 2].reg    = value;
                args[load ? 1 : 0].reg    = baseRegs[access.base].adjusted;
                args[load ? 2 : 1].reg    = index;
                args[load ? 3 : 4].opBits = width;
                args[load ? 4 : 3].opBits = MicroOpBits::B64;
                args[5].valueU64          = scale;
                args[6].valueU64          = static_cast<uint64_t>(disp);
                args[7].microOp           = widen;
                emitter.emit(op, std::span<const MicroInstrOperand>(args, op == MicroInstrOpcode::VecUnaryAmcRegMem ? 8 : 7));
            };
            const auto emitVector = [&](MicroOp op, MicroReg lhs, MicroReg rhs) {
                const MicroReg result = freshFloat();
                const auto     args   = MicroOperands::regRegRegOp(result, lhs, rhs, vectorBits, op);
                emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
                return result;
            };

            // The bytes of a window, read once per pass by the first access that takes an element of it.
            MicroReg                           tripleIndex;
            std::vector<std::vector<MicroReg>> windowRegs(windows.size());
            const auto                         windowReg = [&](uint32_t index, const Access& access, uint32_t copyIndex) {
                const Window& window = windows[index];
                if (windowRegs[index].empty())
                {
                    if (window.tripled && !tripleIndex.isValid())
                    {
                        tripleIndex = freshInt();
                        emitLea(tripleIndex, counter, counter, 2, 0);
                    }
                    for (uint32_t i = 0; i < count; ++i)
                    {
                        const int64_t  disp  = window.disp + static_cast<int64_t>(i * singleLanes * window.step);
                        const int64_t  upper = disp + 7 * window.step + window.extent - K_MICRO_128_BIT_BYTES;
                        const MicroReg base  = window.tripled ? tripleIndex : counter;
                        const uint64_t scale = window.tripled ? window.step / 3 : window.step;
                        const MicroReg low   = freshFloat();
                        const MicroReg high  = freshFloat();
                        emitAccess(MicroInstrOpcode::LoadAmcRegMem, low, access, base, scale, disp, MicroOpBits::B128);
                        emitAccess(MicroInstrOpcode::LoadAmcRegMem, high, access, base, scale, upper, MicroOpBits::B128);
                        const MicroReg joined = freshFloat();
                        const auto     args   = MicroOperands::regRegRegOpImm(joined, low, high, vectorBits, MicroOp::VecPermute128, 0x20);
                        emitter.emit(MicroInstrOpcode::OpTernaryRegRegRegImm, args);
                        windowRegs[index].push_back(joined);
                    }
                }
                return windowRegs[index][copyIndex];
            };

            // The lanes of a pass, cut to the size of their element and stored next to each other. The
            // packs interleave the halves of their sources, which the last permutation puts in order.
            const auto emitNarrowStore = [&](const Statement& statement) {
                const Access&              access = accesses[statement.access];
                SmallVector<MicroReg, 4>   values;
                std::optional<MicroReg>    mask;
                const uint64_t             most = (uint64_t{1} << access.bytes * 8) - 1;
                if (maxOf(statement.lhs) > most)
                    mask = splatRegs[splatImmediate(most).index];
                for (uint32_t i = 0; i < count; ++i)
                {
                    const MicroReg value = operandReg(statement.lhs, i);
                    values.push_back(mask ? emitVector(MicroOp::VecAnd, value, *mask) : value);
                }
                const auto packPairs = [&](MicroOp op) {
                    SmallVector<MicroReg, 4> packed;
                    for (uint32_t i = 0; i < values.size(); i += 2)
                        packed.push_back(emitVector(op, values[i], values[std::min<size_t>(i + 1, values.size() - 1)]));
                    values = std::move(packed);
                };
                packPairs(MicroOp::VecPackUS32);
                if (access.bytes == 1)
                    packPairs(MicroOp::VecPackUS16);
                const uint64_t bytes  = std::min<uint64_t>(count * singleLanes * access.bytes, vectorBytes);
                for (uint32_t i = 0; i < values.size(); ++i)
                {
                    const MicroReg ordered = emitVector(MicroOp::VecPermute32, access.bytes == 1 ? byteOrder : wordOrder, values[i]);
                    emitAccess(MicroInstrOpcode::LoadAmcMemReg, ordered, access, flat, access.bytes, access.disp + static_cast<int64_t>(i * vectorBytes), microOpBitsFromBitWidth(static_cast<uint32_t>(bytes * 8)));
                }
            };

            for (const Statement& statement : statements)
            {
                if (statement.kind == Statement::Kind::Store && accesses[statement.access].bytes < elementSize)
                {
                    emitNarrowStore(statement);
                    continue;
                }
                for (uint32_t i = 0; i < count; ++i)
                {
                    switch (statement.kind)
                    {
                        case Statement::Kind::Load:
                        case Statement::Kind::Store:
                        {
                            const bool     load   = statement.kind == Statement::Kind::Load;
                            const Access&  access = accesses[statement.access];
                            const MicroReg value  = load ? laneRegs[statement.lane][i] : operandReg(statement.lhs, i);
                            if (load && widened && isStrided(access))
                            {
                                const uint32_t table = tableOf[statement.access];
                                const auto     args  = MicroOperands::regRegRegOp(value, windowReg(byteTables[table].window, access, i), tableReg[table], vectorBits, MicroOp::VecPermB);
                                emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
                                break;
                            }
                            const int64_t disp = access.disp + static_cast<int64_t>(i * singleLanes * access.bytes);
                            if (access.bytes == elementSize)
                            {
                                emitAccess(load ? MicroInstrOpcode::LoadAmcRegMem : MicroInstrOpcode::LoadAmcMemReg, value, access, flat, elementSize, disp, vectorBits);
                                break;
                            }
                            const MicroOp widen = access.bytes == 1 ? (access.isSigned ? MicroOp::VecWidenLoS8To32 : MicroOp::VecWidenLoU8To32)
                                                                    : (access.isSigned ? MicroOp::VecWidenLoS16 : MicroOp::VecWidenLoU16);
                            emitAccess(MicroInstrOpcode::VecUnaryAmcRegMem, value, access, flat, access.bytes, disp, vectorBits, widen);
                            break;
                        }
                        case Statement::Kind::Binary:
                        {
                            if (statement.op == MicroOp::VecBlend32)
                            {
                                const auto args = MicroOperands::regRegRegOpImm(laneRegs[statement.lane][i], operandReg(statement.lhs, i), operandReg(statement.rhs, i), vectorBits, statement.op, statement.imm);
                                emitter.emit(MicroInstrOpcode::OpTernaryRegRegRegImm, args);
                                break;
                            }
                            const auto args = MicroOperands::regRegRegOp(laneRegs[statement.lane][i], operandReg(statement.lhs, i), operandReg(statement.rhs, i), vectorBits, statement.op);
                            emitter.emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
                            break;
                        }
                        case Statement::Kind::Accumulate:
                        {
                            const Reduction& reduction = reductions[statement.lane];
                            MicroReg         input     = operandReg(statement.lhs, i);
                            if (reduction.usesBias() && lanes[statement.lhs.index].usesRaw)
                            {
                                bias(biasedLane, input, vectorBits);
                                input = biasedLane;
                            }
                            combineReduction(reduction, accRegs[statement.lane][i], input, vectorBits, statement.op);
                            break;
                        }
                        case Statement::Kind::Unary:
                        {
                            const auto args = MicroOperands::regRegOp(laneRegs[statement.lane][i], operandReg(statement.lhs, i), vectorBits, statement.op);
                            emitter.emit(MicroInstrOpcode::VecUnaryRegReg, args);
                            break;
                        }
                        case Statement::Kind::Select:
                        {
                            const MicroReg dst  = laneRegs[statement.lane][i];
                            const auto     keep = MicroOperands::regReg(dst, operandReg(statement.lhs, i), vectorBits);
                            emitter.emit(MicroInstrOpcode::LoadRegReg, keep);
                            const auto args = MicroOperands::regRegRegOp(dst, operandReg(statement.rhs, i), operandReg(statement.mask, i), vectorBits, statement.op);
                            emitter.emit(MicroInstrOpcode::OpTernaryRegRegReg, args);
                            break;
                        }
                        case Statement::Kind::Shift:
                        {
                            const auto args = MicroOperands::regRegOpImm(laneRegs[statement.lane][i], operandReg(statement.lhs, i), vectorBits, statement.op, ApInt(statement.imm, 8));
                            emitter.emit(MicroInstrOpcode::OpBinaryRegRegImm, args);
                            break;
                        }
                    }
                    if (usesUnsignedBias && statement.kind != Statement::Kind::Store && statement.kind != Statement::Kind::Accumulate &&
                        lanes[statement.lane].usesBias && !lanes[statement.lane].usesRaw)
                    {
                        const MicroReg lane = laneRegs[statement.lane][i];
                        bias(lane, lane, vectorBits);
                    }
                }
            }
            emitter.binaryImm(flat, MicroOp::Add, count * vectorBytes / elementSize);
            if (stride > 1)
                emitter.binaryImm(counter, MicroOp::Add, count * vectorBytes / elementSize / stride);
        };

        if (stride > 1)
            emitLoadImm(flat, 0);
        if (groupRegs > 1)
        {
            if (dynamicStart && !usesReductionMask)
            {
                emitter.compareImm(trips, passUnits);
                emitter.jump(MicroCond::Less, singleTest);
            }
            else if (!immBound && !usesReductionMask)
            {
                emitter.compareImm(boundReg, start + passUnits);
                emitter.jump(belowCond, stride > 1 ? tailTest : singleTest);
            }
            emitter.label(groupId);
            emitPass(groupRegs);
            emitCompareReg(counter, groupEnd);
            emitter.jump(MicroCond::Below, groupId);
        }
        if (stride == 1)
        {
            emitter.label(singleTest);
            // Reuse the group limit's register after the full groups have finished.
            if (usesReductionMask)
                emitEnd(singleEnd, singleLanes);
            emitCompareReg(counter, singleEnd);
            emitter.jump(MicroCond::AboveOrEqual, tailTest);
            emitter.label(singleId);
            emitPass(1);
            emitCompareReg(counter, singleEnd);
            emitter.jump(MicroCond::Below, singleId);
        }

        emitter.label(tailTest);
        for (uint32_t r = 0; r < reductions.size(); ++r)
        {
            const Reduction& reduction = reductions[r];
            const MicroReg   total     = accRegs[r][0];
            for (uint32_t i = 1; i < groupRegs; ++i)
                combineReduction(reduction, total, accRegs[r][i], vectorBits, reduction.vecOp);
            const MicroReg swapped = freshFloat();
            {
                const auto args = MicroOperands::regRegRegOpImm(swapped, total, total, vectorBits, MicroOp::VecPermute128, 1);
                emitter.emit(MicroInstrOpcode::OpTernaryRegRegRegImm, args);
            }
            combineReduction(reduction, total, swapped, vectorBits, reduction.vecOp);
            for (const uint8_t control : {uint8_t{0x4E}, uint8_t{0xB1}})
            {
                if (control == 0xB1 && reduction.wide)
                    break;
                const auto args = MicroOperands::regMem(swapped, total, MicroOpBits::B128, control);
                emitter.emit(MicroInstrOpcode::VecShuffleRegRegImm, args);
                combineReduction(reduction, total, swapped, MicroOpBits::B128, reduction.vecOp);
            }
            if (reduction.usesBias())
                bias(total, total, MicroOpBits::B128);
            MicroReg scalar = total;
            if (!reduction.reg.isVirtualFloat())
            {
                scalar          = freshInt();
                const auto args = MicroOperands::regReg(scalar, total, reduction.laneBits());
                emitter.emit(MicroInstrOpcode::LoadRegReg, args);
            }
            if (reduction.select != ReductionSelect::None)
            {
                const auto args = MicroOperands::regReg(reduction.reg, scalar, reduction.laneBits());
                emitter.emit(MicroInstrOpcode::LoadRegReg, args);
                continue;
            }
            const auto args = MicroOperands::regRegOp(reduction.reg, scalar, reduction.resultBits, reduction.scalarOp);
            emitter.emit(MicroInstrOpcode::OpBinaryRegReg, args);
        }
        {
            Copy remaining = latch;
            emitter.emit(latch.op, std::span<const MicroInstrOperand>(remaining.ops, remaining.count));
        }
        emitter.jump(doneCond, doneId);

        const auto doneLabel = MicroOperands::value(doneId);
        storage.insertDerivedBefore(operands, afterRef, MicroInstrOpcode::Label, doneLabel);
        builder.invalidateControlFlowGraph();
        context.passChanged = true;
        return true;
    }

    // The lanes take the width of the elements when one width serves the whole body. Otherwise
    // bytes and words are widened as they are read, and narrowed as they are stored.
    bool vectorizeElementwise(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, uint32_t header, uint32_t jump)
    {
        return vectorizeFloatElementwise(context, order, relocsBySlot, header, jump, false) || vectorizeFloatElementwise(context, order, relocsBySlot, header, jump, true);
    }

    // Vectorize the byte-at-a-time `while (eol < n && text[eol] != '\n')`
    // scan while retaining its original scalar loop as the short-tail path.
    bool vectorizeNewlineScan(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder& builder, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, const uint32_t headerOrdinal, const uint32_t jumpOrdinal)
    {
        if (jumpOrdinal != headerOrdinal + 7 || jumpOrdinal + 1 >= order.size())
            return false;
        std::array<MicroInstrOpcode, 7>         ops;
        std::array<const MicroInstrOperand*, 7> args;
        if (!readLoopBody(ops, args, storage, operands, order, relocsBySlot, headerOrdinal) ||
            ops[0] != MicroInstrOpcode::CmpRegReg || ops[1] != MicroInstrOpcode::JumpCond ||
            ops[2] != MicroInstrOpcode::CmpAmcImm || ops[3] != MicroInstrOpcode::JumpCond ||
            ops[4] != MicroInstrOpcode::LoadAddrRegMem || ops[5] != MicroInstrOpcode::LoadRegReg ||
            ops[6] != MicroInstrOpcode::JumpCond)
            return false;

        const auto [boundOps, boundJmp, byteOps, byteJmp, incOps, copyOps, backOps] = args;
        if (boundOps[2].opBits != MicroOpBits::B64 || boundJmp[0].cpuCond != MicroCond::AboveOrEqual ||
            boundJmp[2].valueU64 != byteJmp[2].valueU64 || byteJmp[0].cpuCond != MicroCond::Equal ||
            byteOps[2].opBits != MicroOpBits::B8 || byteOps[3].opBits != MicroOpBits::B64 ||
            byteOps[4].valueU64 != 1 || byteOps[5].hasWideImmediateValue() || byteOps[5].valueU64 != 0 ||
            byteOps[6].hasWideImmediateValue() || byteOps[6].valueU64 != '\n' ||
            incOps[1].reg != boundOps[0].reg || incOps[2].opBits != MicroOpBits::B64 ||
            incOps[3].hasWideImmediateValue() || incOps[3].valueU64 != 1 ||
            copyOps[0].reg != boundOps[0].reg || copyOps[2].opBits != MicroOpBits::B64 ||
            backOps[0].cpuCond != MicroCond::Unconditional)
            return false;
        const auto* headerOps = storage.ptr(order[headerOrdinal])->ops(operands);
        if (!headerOps || backOps[2].valueU64 != headerOps[0].valueU64)
            return false;

        const MicroReg counter = boundOps[0].reg;
        const MicroReg bound   = boundOps[1].reg;
        const MicroReg base    = byteOps[0].reg;
        if (!counter.isVirtualInt() || !bound.isVirtualInt() || !base.isVirtualInt() ||
            byteOps[1].reg != counter || incOps[0].reg == counter ||
            incOps[0].reg != copyOps[1].reg ||
            counter == bound || counter == base || bound == base || incOps[0].reg == bound || incOps[0].reg == base)
            return false;

        const auto exitId    = boundJmp[2].valueU64;
        bool       foundExit = false;
        for (uint32_t ordinal = jumpOrdinal + 1; ordinal < order.size(); ++ordinal)
        {
            const MicroInstr* inst = storage.ptr(order[ordinal]);
            if (!inst || inst->op != MicroInstrOpcode::Label)
                continue;
            const auto* ops = inst->ops(operands);
            if (ops && ops[0].valueU64 == exitId)
            {
                foundExit = true;
                break;
            }
        }
        if (!foundExit)
            return false;

        uint32_t nextInt = 0, nextFloat = 0;
        MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
        if (nextInt > MicroReg::K_MAX_INDEX - 4 || nextFloat > MicroReg::K_MAX_INDEX - 2)
            return false;
        const MicroReg      remaining = MicroReg::virtualIntReg(nextInt++);
        const MicroReg      ptr       = MicroReg::virtualIntReg(nextInt++);
        const MicroReg      mask      = MicroReg::virtualIntReg(nextInt++);
        const MicroReg      lane      = MicroReg::virtualIntReg(nextInt);
        const MicroReg      bytes     = MicroReg::virtualFloatReg(nextFloat++);
        const MicroReg      needles   = MicroReg::virtualFloatReg(nextFloat);
        const MicroInstrRef headerRef = order[headerOrdinal];
        const uint64_t      groupId   = builder.createLabel().get();
        const uint64_t      foundId   = builder.createLabel().get();
        const uint64_t      scalarId  = builder.createLabel().get();
        struct PendingInstr
        {
            MicroInstrOpcode                  op;
            SmallVector<MicroInstrOperand, 8> args;
        };
        SmallVector<PendingInstr, 32> pending;
        const auto                    insert = [&](const MicroInstrOpcode op, std::span<const MicroInstrOperand> args) {
            PendingInstr instr;
            instr.op = op;
            instr.args.append(args.data(), args.size());
            pending.push_back(std::move(instr));
        };
        const auto emitCmp = [&](MicroReg lhs, MicroReg rhs) {
            const auto args = MicroOperands::regReg(lhs, rhs, MicroOpBits::B64);
            insert(MicroInstrOpcode::CmpRegReg, args);
        };
        const auto emitJump = [&](MicroCond cond, uint64_t target) {
            const auto args = MicroOperands::jump(cond, MicroOpBits::B32, target);
            insert(MicroInstrOpcode::JumpCond, args);
        };
        const auto emitRegReg = [&](MicroInstrOpcode op, MicroReg dst, MicroReg src, MicroOpBits bits) {
            const auto args = MicroOperands::regReg(dst, src, bits);
            insert(op, args);
        };
        const auto emitBinary = [&](MicroReg dst, MicroReg src, MicroOp op, MicroOpBits bits) {
            const auto args = MicroOperands::regRegOp(dst, src, bits, op);
            insert(MicroInstrOpcode::OpBinaryRegReg, args);
        };
        const auto emitImm = [&](MicroReg dst, uint64_t value) {
            const auto args = MicroOperands::regImm(dst, MicroOpBits::B64, ApInt(value, 64));
            insert(MicroInstrOpcode::LoadRegImm, args);
        };
        const auto emitLabel = [&](uint64_t id) {
            const auto args = MicroOperands::value(id);
            insert(MicroInstrOpcode::Label, args);
        };

        // Build 0x0A bytes in a vector without a task-owned constant relocation.
        const auto scalarNeedle = MicroOperands::regImm(lane, MicroOpBits::B32, ApInt(0x0A0A0A0A, 32));
        insert(MicroInstrOpcode::LoadRegImm, scalarNeedle);
        const auto needleMove = MicroOperands::regReg(needles, lane, MicroOpBits::B32);
        insert(MicroInstrOpcode::LoadRegReg, needleMove);
        const auto needleBroadcast = MicroOperands::regMem(needles, needles, MicroOpBits::B128, 0);
        insert(MicroInstrOpcode::VecShuffleRegRegImm, needleBroadcast);

        emitLabel(groupId);
        emitCmp(counter, bound);
        emitJump(MicroCond::AboveOrEqual, exitId);
        emitRegReg(MicroInstrOpcode::LoadRegReg, remaining, bound, MicroOpBits::B64);
        emitBinary(remaining, counter, MicroOp::Subtract, MicroOpBits::B64);
        emitImm(lane, 16);
        emitCmp(remaining, lane);
        emitJump(MicroCond::Below, scalarId);
        const auto addressOps = MicroOperands::regAmc<8>(ptr, base, counter, MicroOpBits::B64, MicroOpBits::B64, 1, 0);
        insert(MicroInstrOpcode::LoadAddrAmcRegMem, addressOps);
        const auto loadOps = MicroOperands::list(bytes, ptr, MicroOpBits::B128, MicroOperands::Unused{});
        insert(MicroInstrOpcode::LoadVecRegMem, loadOps);
        const auto vectorOps = MicroOperands::regRegRegOp(bytes, bytes, needles, MicroOpBits::B128, MicroOp::VecCmpEq8);
        insert(MicroInstrOpcode::OpBinaryRegRegReg, vectorOps);
        const auto maskOps = MicroOperands::regRegOp(mask, bytes, MicroOpBits::B128, MicroOp::VecMoveMaskB);
        insert(MicroInstrOpcode::VecUnaryRegReg, maskOps);
        emitImm(lane, 0);
        emitCmp(mask, lane);
        emitJump(MicroCond::NotEqual, foundId);
        emitImm(lane, 16);
        const auto addOps = MicroOperands::regRegOp(counter, lane, MicroOpBits::B64, MicroOp::Add);
        insert(MicroInstrOpcode::OpBinaryRegReg, addOps);
        emitJump(MicroCond::Unconditional, groupId);
        emitLabel(foundId);
        const auto scanOps = MicroOperands::regRegOp(lane, mask, MicroOpBits::B64, MicroOp::BitScanForward);
        insert(MicroInstrOpcode::OpBinaryRegReg, scanOps);
        const auto addLaneOps = MicroOperands::regRegOp(counter, lane, MicroOpBits::B64, MicroOp::Add);
        insert(MicroInstrOpcode::OpBinaryRegReg, addLaneOps);
        emitJump(MicroCond::Unconditional, exitId);
        emitLabel(scalarId);
        emitJump(MicroCond::Unconditional, headerOps[0].valueU64);

        for (auto it = pending.begin(); it != pending.end(); ++it)
            storage.insertDerivedBefore(operands, headerRef, it->op, it->args);
        builder.invalidateControlFlowGraph();
        context.passChanged = true;
        return true;
    }

    // A short indexed read or copy loop can pay one bound test for four
    // elements. Keep the original loop as the scalar tail. Copy elements stay
    // in source order so overlapping ranges retain their original behavior.
    MicroInstrRef partiallyUnrollIndexedLoop(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, MicroBuilder& builder, const std::vector<MicroInstrRef>& order, const RelocationsBySlot& relocsBySlot, const uint32_t headerOrdinal, const uint32_t jumpOrdinal, const uint64_t headerId)
    {
        const auto limits = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll);
        if (headerOrdinal + 4 > jumpOrdinal || jumpOrdinal + 1 >= order.size())
            return MicroInstrRef::invalid();
        const MicroInstr*        compare = storage.ptr(order[jumpOrdinal - 1]);
        const MicroInstr*        step    = storage.ptr(order[jumpOrdinal - 2]);
        const MicroInstr*        jump    = storage.ptr(order[jumpOrdinal]);
        const MicroInstrOperand* cmpOps  = compare ? compare->ops(operands) : nullptr;
        const MicroInstrOperand* stepOps = step ? step->ops(operands) : nullptr;
        const MicroInstrOperand* jumpOps = jump ? jump->ops(operands) : nullptr;
        if (!MicroMatch::isInstruction(compare, cmpOps, MicroInstrOpcode::CmpRegReg) ||
            !MicroMatch::isInstruction(step, stepOps, MicroInstrOpcode::OpBinaryRegImm) ||
            !jumpOps || jumpOps[0].cpuCond != MicroCond::Below ||
            stepOps[2].microOp != MicroOp::Add || stepOps[3].hasWideImmediateValue() || stepOps[3].valueU64 != 1 ||
            cmpOps[0].reg != stepOps[0].reg || cmpOps[0].reg == cmpOps[1].reg ||
            !cmpOps[0].reg.isVirtualInt() || !cmpOps[1].reg.isVirtualInt() ||
            cmpOps[2].opBits != MicroOpBits::B64 || stepOps[1].opBits != MicroOpBits::B64)
            return MicroInstrRef::invalid();

        const MicroReg counter      = cmpOps[0].reg;
        const MicroReg bound        = cmpOps[1].reg;
        bool           haveZeroInit = false;
        for (uint32_t back = 1; back <= limits.initializerLookback && back <= headerOrdinal; ++back)
        {
            const MicroInstr* inst = storage.ptr(order[headerOrdinal - back]);
            if (!inst || inst->op == MicroInstrOpcode::Label)
                break;
            if (!defsRegister(*inst, operands, context.encoder, counter))
                continue;
            const MicroInstrOperand* ops = inst->ops(operands);

            haveZeroInit = inst->op == MicroInstrOpcode::ClearReg ||
                           (inst->op == MicroInstrOpcode::LoadRegImm && ops && ops[1].opBits == MicroOpBits::B64 &&
                            !ops[2].hasWideImmediateValue() && ops[2].valueU64 == 0);
            break;
        }
        if (!haveZeroInit)
            return MicroInstrRef::invalid();

        const uint32_t bodyBegin = headerOrdinal + 1;
        const uint32_t bodyEnd   = jumpOrdinal - 2;
        const uint32_t bodyCount = bodyEnd - bodyBegin;
        if (!bodyCount || bodyCount > limits.maxPartialBodyInstructions)
            return MicroInstrRef::invalid();
        bool                     indexedRead            = false;
        bool                     indexedWrite           = false;
        bool                     sawStore               = false;
        bool                     allReadsHaveUnitStride = true;
        SmallVector<MicroReg, 2> indexedBases;
        FlatKeySet               bodyDefs;
        MicroReg                 loadedValue   = MicroReg::invalid();
        MicroOpBits              loadedBits    = MicroOpBits::Zero;
        uint64_t                 elementStride = 0;
        for (uint32_t ordinal = bodyBegin; ordinal < bodyEnd; ++ordinal)
        {
            const MicroInstrRef      ref  = order[ordinal];
            const MicroInstr*        inst = storage.ptr(ref);
            const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!inst || !ops || relocsBySlot.contains(ref.get()))
                return MicroInstrRef::invalid();
            sawStore                  = sawStore || inst->op == MicroInstrOpcode::LoadAmcMemReg;
            const MicroInstrDef& info = MicroInstr::info(inst->op);
            if (MicroPassHelpers::endsStraightLine(*inst) ||
                (info.flags.has(MicroInstrFlagsE::WritesMemory) && inst->op != MicroInstrOpcode::LoadAmcMemReg) ||
                MicroPassHelpers::instructionActuallyUsesCpuFlags(*inst, ops))
                return MicroInstrRef::invalid();
            const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
            for (const MicroReg def : useDef.defs)
                bodyDefs.insert(def.packed);
            if (std::ranges::find(useDef.defs, counter) != useDef.defs.end() ||
                std::ranges::find(useDef.defs, bound) != useDef.defs.end())
                return MicroInstrRef::invalid();
            if (std::ranges::find(useDef.uses, counter) == useDef.uses.end())
                continue;
            if (inst->op == MicroInstrOpcode::LoadAmcRegMem || inst->op == MicroInstrOpcode::LoadZeroExtAmcRegMem)
            {
                const uint64_t    stride = ops[5].valueU64;
                const MicroOpBits bits   = inst->op == MicroInstrOpcode::LoadAmcRegMem ? ops[3].opBits : ops[4].opBits;
                if (ops[1].reg == counter || ops[2].reg != counter || !isAmcScale(stride) ||
                    ops[6].hasWideImmediateValue() || ops[6].valueU64 > static_cast<uint64_t>(INT32_MAX) - (limits.partialFactor - 1) * stride)
                    return MicroInstrRef::invalid();
                allReadsHaveUnitStride = allReadsHaveUnitStride && stride == 1;
                indexedRead            = true;
                loadedValue            = ops[0].reg;
                loadedBits             = bits;
                elementStride          = stride;
                indexedBases.push_back(ops[1].reg);
            }
            else if (inst->op == MicroInstrOpcode::LoadAmcMemReg)
            {
                if (indexedWrite || !indexedRead || bodyCount != 2 || ordinal != bodyBegin + 1 ||
                    ops[0].reg == counter || ops[1].reg != counter || ops[2].reg != loadedValue ||
                    ops[3].opBits != loadedBits || ops[4].opBits != loadedBits || ops[5].valueU64 != elementStride ||
                    ops[6].hasWideImmediateValue() || ops[6].valueU64 > static_cast<uint64_t>(INT32_MAX) - (limits.partialFactor - 1) * elementStride)
                    return MicroInstrRef::invalid();
                indexedWrite = true;
                indexedBases.push_back(ops[0].reg);
            }
            else
                return MicroInstrRef::invalid();
        }
        if (!indexedRead)
            return MicroInstrRef::invalid();
        if (sawStore && (!indexedWrite || !indexedRead || bodyCount != 2))
            return MicroInstrRef::invalid();
        if (!sawStore && !allReadsHaveUnitStride)
            return MicroInstrRef::invalid();
        for (const MicroReg base : indexedBases)
        {
            if (bodyDefs.contains(base.packed))
                return MicroInstrRef::invalid();
        }

        const uint32_t nextVirtual = MicroPassHelpers::computeNextVirtualIntRegIndex(context);
        if (nextVirtual >= MicroReg::K_MAX_INDEX)
            return MicroInstrRef::invalid();
        const MicroReg          limit           = MicroReg::virtualIntReg(nextVirtual);
        const uint64_t          groupId         = builder.createLabel().get();
        const uint64_t          exitId          = builder.createLabel().get();
        const MicroInstrRef     headerRef       = order[headerOrdinal];
        const MicroInstrRef     afterRef        = order[jumpOrdinal + 1];
        const MicroInstrOperand jumpBits        = jumpOps[1];
        const auto              originalCmp     = MicroOperands::with<3>(cmpOps);
        const auto              originalStep    = MicroOperands::with<4>(stepOps);

        const auto boundCheck = MicroOperands::regImm(bound, MicroOpBits::B64, ApInt(limits.partialFactor, 64));
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::CmpRegImm, boundCheck);
        const auto shortJump = MicroOperands::list(MicroCond::Below, jumpBits, headerId);
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::JumpCond, shortJump);
        const auto limitCopy  = MicroOperands::regReg(limit, bound, MicroOpBits::B64);
        const auto groupEntry = storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::LoadRegReg, limitCopy);
        const auto limitSub   = MicroOperands::regOpImm(limit, MicroOpBits::B64, MicroOp::Subtract, ApInt(limits.partialFactor - 1, 64));
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::OpBinaryRegImm, limitSub);
        const auto groupLabel = MicroOperands::value(groupId);
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::Label, groupLabel);

        for (uint64_t copy = 0; copy < limits.partialFactor; ++copy)
        {
            for (uint32_t ordinal = bodyBegin; ordinal < bodyEnd; ++ordinal)
            {
                const MicroInstr*                 src    = storage.ptr(order[ordinal]);
                const MicroInstrOperand*          srcOps = src->ops(operands);
                SmallVector<MicroInstrOperand, 8> cloned;
                cloned.append(srcOps, src->numOperands);
                if (src->op == MicroInstrOpcode::LoadAmcRegMem || src->op == MicroInstrOpcode::LoadZeroExtAmcRegMem)
                {
                    if (cloned[2].reg == counter)
                        cloned[6].valueU64 += copy * elementStride;
                }
                else if (src->op == MicroInstrOpcode::LoadAmcMemReg && cloned[1].reg == counter)
                    cloned[6].valueU64 += copy * elementStride;
                storage.insertDerivedBefore(operands, headerRef, src->op, {cloned.data(), cloned.size()});
            }
        }
        const auto groupStep = MicroOperands::with<4>(originalStep, 3, ApInt(limits.partialFactor, 64));
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::OpBinaryRegImm, groupStep);
        const auto groupCmp = MicroOperands::regReg(counter, limit, MicroOpBits::B64);
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::CmpRegReg, groupCmp);
        const auto groupJump = MicroOperands::list(MicroCond::Below, jumpBits, groupId);
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::JumpCond, groupJump);
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::CmpRegReg, originalCmp);
        const auto exitJump = MicroOperands::list(MicroCond::AboveOrEqual, jumpBits, exitId);
        storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::JumpCond, exitJump);
        const auto exitLabel = MicroOperands::value(exitId);
        storage.insertDerivedBefore(operands, afterRef, MicroInstrOpcode::Label, exitLabel);

        builder.invalidateControlFlowGraph();
        context.passChanged = true;
        return groupEntry;
    }

    // A short loop with branches spends its time on taken jumps: the one that skips a part of the
    // body, and the latch. Copies of the body share one latch, and each has its own branches, which
    // the processor predicts apart. The original loop stays as the remainder. Outputs the label of
    // the new loop.
    bool partiallyUnrollBranchedLoop(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const LabelTable& labels, const FlatKey64Set& relocLabels, const RelocationsBySlot& relocsBySlot, const uint32_t headerOrdinal, const uint32_t jumpOrdinal, uint64_t& outGroupId)
    {
        MicroStorage&            storage  = *context.instructions;
        MicroOperandStorage&     operands = *context.operands;
        MicroBuilder&            builder  = *context.builder;
        const uint64_t           factor   = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll).partialFactor;
        const MicroInstr*        latch    = storage.ptr(order[jumpOrdinal - 1]);
        const MicroInstrOperand* cmpOps   = latch->ops(operands);
        const MicroInstrOperand* stepOps  = storage.ptr(order[jumpOrdinal - 2])->ops(operands);
        const MicroInstrOperand* jumpOps  = storage.ptr(order[jumpOrdinal])->ops(operands);
        const uint32_t           bodyEnd  = jumpOrdinal - 2;
        const uint32_t           count    = bodyEnd - headerOrdinal - 1;
        if (factor < 2 || count > MicroOptimizationLimits::LoopUnroll::K_MAX_PARTIAL_BRANCHED_BODY_INSTR || jumpOrdinal + 1 >= order.size())
            return false;

        const bool      immBound = latch->op == MicroInstrOpcode::CmpRegImm;
        const MicroReg  counter  = stepOps[0].reg;
        const MicroReg  bound    = immBound ? MicroReg::invalid() : cmpOps[1].reg;
        const MicroCond stay     = jumpOps[0].cpuCond;
        if (!counter.isVirtualInt() || cmpOps[0].reg != counter || cmpOps[immBound ? 1 : 2].opBits != MicroOpBits::B64 || stepOps[1].opBits != MicroOpBits::B64 ||
            stepOps[2].microOp != MicroOp::Add || stepOps[3].hasWideImmediateValue() || !stepOps[3].valueU64 || stepOps[3].valueU64 > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_STEP ||
            (immBound ? cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 > INT32_MAX : !bound.isVirtualInt() || bound == counter))
            return false;

        // Where the jumps of the body go decides the shape: forward inside it, or out of the loop.
        const uint64_t           step     = stepOps[3].valueU64;
        bool                     branches = false;
        bool                     exits    = false;
        SmallVector<uint64_t, 4> internalLabels;
        for (uint32_t ordinal = headerOrdinal + 1; ordinal < bodyEnd; ++ordinal)
        {
            const MicroInstr*        inst = storage.ptr(order[ordinal]);
            const MicroInstrOperand* ops  = inst->ops(operands);
            const MicroInstrDef&     info = MicroInstr::info(inst->op);
            if (inst->op == MicroInstrOpcode::Label)
            {
                const LabelInfo& label = *findLabel(labels, ops[0].valueU64);
                if (relocLabels.contains(ops[0].valueU64) || (label.firstJump != std::numeric_limits<uint32_t>::max() && (label.firstJump <= headerOrdinal || label.lastJump >= ordinal)))
                    return false;
                internalLabels.push_back(ops[0].valueU64);
                continue;
            }
            if (inst->op == MicroInstrOpcode::JumpCond)
            {
                const LabelInfo* target = findLabel(labels, ops[2].valueU64);
                if (!target || target->ordinal <= headerOrdinal || target->ordinal == std::numeric_limits<uint32_t>::max())
                    return false;
                branches = true;
                exits    = exits || target->ordinal > jumpOrdinal;
                continue;
            }
            if (info.flags.has(MicroInstrFlagsE::TerminatorInstruction) || info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                defsRegister(*inst, operands, context.encoder, counter) || (!immBound && defsRegister(*inst, operands, context.encoder, bound)))
                return false;
        }
        if (!branches)
            return false;

        // The copies run while the counter of the last one stays below the bound.
        const uint64_t ahead      = (factor - 1) * step;
        uint64_t       start      = 0;
        const bool     knownStart = constantStart(context, order, headerOrdinal, counter, start) && start <= INT32_MAX - ahead - 1;
        if (immBound && (!knownStart || cmpOps[2].valueU64 <= start + ahead))
            return false;

        const uint32_t nextInt = MicroPassHelpers::computeNextVirtualIntRegIndex(context);
        if (nextInt + factor >= MicroReg::K_MAX_INDEX)
            return false;
        const MicroInstrRef headerRef = order[headerOrdinal];
        const MicroInstrRef afterRef  = order[jumpOrdinal + 1];
        const uint64_t      headerId  = jumpOps[2].valueU64;
        const uint64_t      groupId   = builder.createLabel().get();
        const uint64_t      doneId    = builder.createLabel().get();
        const LoopEmitter   emitter{storage, operands, headerRef};
        const MicroReg      limit   = MicroReg::virtualIntReg(nextInt);
        const auto          copyCmp = [&](MicroReg against) {
            const auto args = MicroOperands::regReg(counter, against, MicroOpBits::B64);
            emitter.emit(MicroInstrOpcode::CmpRegReg, args);
        };
        if (!immBound)
        {
            const MicroCond below = stay == MicroCond::Less ? MicroCond::LessOrEqual : MicroCond::BelowOrEqual;
            emitter.compareImm(bound, knownStart ? start + ahead : ahead);
            emitter.jump(below, headerId);
            const auto args = MicroOperands::regReg(limit, bound, MicroOpBits::B64);
            emitter.emit(MicroInstrOpcode::LoadRegReg, args);
            emitter.binaryImm(limit, MicroOp::Subtract, ahead);
            if (!knownStart)
            {
                copyCmp(limit);
                emitter.jump(stay == MicroCond::Less ? MicroCond::GreaterOrEqual : MicroCond::AboveOrEqual, headerId);
            }
        }
        emitter.label(groupId);

        SmallVector<MicroInstrOperand, 8> args;
        MicroInstrRegOperandRefs          regOps;
        for (uint64_t copy = 0; copy < factor; ++copy)
        {
            // An exit leaves with the counter of its own trip, so the counter follows the copies.
            // Otherwise each copy reads it at a distance.
            const uint64_t distance = exits ? 0 : copy * step;
            if (exits && copy)
                emitter.binaryImm(counter, MicroOp::Add, step);
            const MicroReg advanced = MicroReg::virtualIntReg(nextInt + static_cast<uint32_t>(copy));
            bool           defined  = false;

            FlatKeyMap<uint64_t> copyLabels;
            for (const uint64_t id : internalLabels)
                copyLabels.getOrInsert(static_cast<uint32_t>(id)) = builder.createLabel().get();
            for (uint32_t pass = 0; pass < 2; ++pass)
            {
                // The first pass only learns whether an instruction needs the advanced counter in a
                // register, which must hold it ahead of every branch.
                for (uint32_t ordinal = headerOrdinal + 1; ordinal < bodyEnd; ++ordinal)
                {
                    const MicroInstrRef      sourceRef = order[ordinal];
                    const MicroInstr*        source    = storage.ptr(sourceRef);
                    const MicroInstrOperand* sourceOps = source->ops(operands);
                    args.clear();
                    args.append(sourceOps, source->numOperands);

                    MicroPassHelpers::AmcLayout layout;
                    bool                        displaced = !distance;
                    if (distance && MicroPassHelpers::amcLayoutFor(layout, source->op) && args[layout.indexIdx].reg == counter && !args[layout.addIdx].hasWideImmediateValue())
                    {
                        const int64_t disp = static_cast<int64_t>(args[layout.addIdx].valueU64) + static_cast<int64_t>(distance * args[layout.mulIdx].valueU64);
                        const auto    uses = source->collectUseDef(operands, context.encoder).uses;
                        if (disp <= INT32_MAX && disp >= INT32_MIN && std::ranges::count(uses, counter) == 1 && args[layout.baseIdx].reg != counter)
                        {
                            args[layout.addIdx].valueU64 = static_cast<uint64_t>(disp);
                            displaced                    = true;
                        }
                    }
                    if (!pass)
                    {
                        if (!displaced && std::ranges::contains(source->collectUseDef(operands, context.encoder).uses, counter) && !defined)
                        {
                            const auto advance = MicroOperands::regMem(advanced, counter, MicroOpBits::B64, distance);
                            emitter.emit(MicroInstrOpcode::LoadAddrRegMem, advance);
                            defined = true;
                        }
                        continue;
                    }

                    if (source->op == MicroInstrOpcode::Label)
                        args[0].valueU64 = *copyLabels.find(static_cast<uint32_t>(args[0].valueU64));
                    else if (source->op == MicroInstrOpcode::JumpCond && std::ranges::contains(internalLabels, args[2].valueU64))
                        args[2].valueU64 = *copyLabels.find(static_cast<uint32_t>(args[2].valueU64));
                    const MicroInstrRef cloneRef = emitter.emit(source->op, args.span());
                    if (!displaced)
                    {
                        regOps.clear();
                        storage.ptr(cloneRef)->collectRegOperands(operands, regOps, context.encoder);
                        for (const MicroInstrRegOperandRef& regOp : regOps)
                            if (*regOp.reg == counter)
                                *regOp.reg = advanced;
                    }
                    if (const auto* relocations = relocsBySlot.find(sourceRef.get()))
                    {
                        for (MicroRelocation reloc : *relocations)
                        {
                            reloc.instructionRef = cloneRef;
                            builder.addRelocation(reloc);
                        }
                    }
                }
            }
        }

        emitter.binaryImm(counter, MicroOp::Add, exits ? step : factor * step);
        if (immBound)
            emitter.compareImm(counter, cmpOps[2].valueU64 - ahead);
        else
            copyCmp(limit);
        emitter.jump(stay, groupId);
        if (immBound)
            emitter.compareImm(counter, cmpOps[2].valueU64);
        else
            copyCmp(bound);
        emitter.jump(stay == MicroCond::Less ? MicroCond::GreaterOrEqual : MicroCond::AboveOrEqual, doneId);
        const auto done = MicroOperands::value(doneId);
        storage.insertDerivedBefore(operands, afterRef, MicroInstrOpcode::Label, done);

        builder.invalidateControlFlowGraph();
        context.passChanged = true;
        outGroupId          = groupId;
        return true;
    }
}

namespace
{
    // A loop over a slice of constant length counts down and tests at the top:
    //
    //     LoadRegImm      %c, K          ; K > 0, in the straight-line preheader
    //   H:
    //     CmpRegImm       %c, 0
    //     JumpCond        e, X
    //     ...body...
    //     OpBinaryRegImm  sub %c, 1
    //     JumpCond        always, H
    //   X:
    //
    // With K positive the first test never leaves, so the loop runs the same as the
    // counted form the unroller recognizes: the body, then `add %c, 1 / cmp %c, K /
    // jb H`, the counter starting at zero and left at zero on the one way out. Only a
    // straight-line body that ignores the counter, and that the unroller will then
    // copy whole, is rewritten: moving the test to the bottom of a loop that stays a
    // loop changes where the allocator sees its header.
    bool rotateConstantCountdown(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const LabelTable& labels, uint32_t h, uint32_t latch)
    {
        const auto           limits   = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll);
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        if (h + 4 > latch || latch + 2 >= order.size())
            return false;

        const MicroInstr* cmp      = storage.ptr(order[h + 1]);
        const MicroInstr* exit     = storage.ptr(order[h + 2]);
        MicroInstr*       step     = storage.ptr(order[latch - 1]);
        const MicroInstr* backEdge = storage.ptr(order[latch]);
        const MicroInstr* tail     = storage.ptr(order[latch + 1]);
        if (cmp->op != MicroInstrOpcode::CmpRegImm || exit->op != MicroInstrOpcode::JumpCond || step->op != MicroInstrOpcode::OpBinaryRegImm ||
            backEdge->op != MicroInstrOpcode::JumpCond || tail->op != MicroInstrOpcode::Label)
            return false;

        const MicroInstrOperand* cmpOps  = cmp->ops(operands);
        const MicroInstrOperand* exitOps = exit->ops(operands);
        MicroInstrOperand*       stepOps = step->ops(operands);
        const MicroInstrOperand* backOps = backEdge->ops(operands);
        const MicroInstrOperand* tailOps = tail->ops(operands);
        const MicroReg           counter = cmpOps[0].reg;
        const MicroOpBits        bits    = cmpOps[1].opBits;
        if (!counter.isVirtualInt() || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64)
            return false;
        if (exitOps[0].cpuCond != MicroCond::Equal && exitOps[0].cpuCond != MicroCond::Zero)
            return false;
        if (backOps[0].cpuCond != MicroCond::Unconditional || exitOps[2].valueU64 != tailOps[0].valueU64)
            return false;
        if (stepOps[0].reg != counter || stepOps[1].opBits != bits || stepOps[2].microOp != MicroOp::Subtract || stepOps[3].hasWideImmediateValue() || stepOps[3].valueU64 != 1)
            return false;

        // The exit is reached only from the top test, which leaves it the counter at zero.
        const LabelInfo* exitLabel = findLabel(labels, tailOps[0].valueU64);
        if (!exitLabel || exitLabel->firstJump != h + 2 || exitLabel->lastJump != h + 2)
            return false;

        // The starting count, from the straight-line preheader, read by nothing before the loop.
        MicroInstrOperand* initOps = nullptr;
        for (uint32_t back = 1; back <= limits.initializerLookback && back <= h && !initOps; ++back)
        {
            MicroInstr* cand = storage.ptr(order[h - back]);
            if (MicroPassHelpers::endsStraightLine(*cand))
                return false;
            const MicroInstrUseDef useDef = cand->collectUseDef(operands, context.encoder);
            if (std::ranges::find(useDef.defs, counter) == useDef.defs.end())
            {
                if (std::ranges::find(useDef.uses, counter) != useDef.uses.end())
                    return false;
                continue;
            }
            if (cand->op != MicroInstrOpcode::LoadRegImm)
                return false;
            initOps = cand->ops(operands);
        }
        if (!initOps || initOps[1].opBits != bits || initOps[2].hasWideImmediateValue())
            return false;
        const uint64_t trips = initOps[2].valueU64;
        if (!trips || trips > limits.maxTrips)
            return false;

        const uint32_t bodyBegin = h + 3;
        const uint32_t bodyEnd   = latch - 1;
        const uint64_t bodyCount = bodyEnd - bodyBegin;
        if (!bodyCount || bodyCount > limits.maxOrdinaryBodyInstructions || bodyCount * trips > limits.maxOrdinaryTotalInstructions)
            return false;
        for (uint32_t o = bodyBegin; o < bodyEnd; ++o)
        {
            const MicroInstr* inst = storage.ptr(order[o]);
            if (MicroPassHelpers::endsStraightLine(*inst))
                return false;
            const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
            if (std::ranges::find(useDef.uses, counter) != useDef.uses.end() || std::ranges::find(useDef.defs, counter) != useDef.defs.end())
                return false;
        }

        // Inserting may move the operand storage: read the back edge before.
        const MicroOpBits jumpBits    = backOps[1].opBits;
        const uint64_t    headerLabel = backOps[2].valueU64;
        initOps[2].setImmediateValue(ApInt(0, getNumBits(bits)));
        stepOps[2].microOp = MicroOp::Add;

        const auto bound = MicroOperands::regImm(counter, bits, ApInt(trips, getNumBits(bits)));
        storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::CmpRegImm, bound);
        const auto jump = MicroOperands::jump(MicroCond::Below, jumpBits, headerLabel);
        storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::JumpCond, jump);

        const auto zero = MicroOperands::regImm(counter, bits, ApInt(0, getNumBits(bits)));
        storage.insertDerivedBefore(operands, order[latch + 2], MicroInstrOpcode::LoadRegImm, zero);

        storage.erase(order[latch]);
        storage.erase(order[h + 2]);
        storage.erase(order[h + 1]);
        return true;
    }

    // `for v in a` counts its remaining trips down next to the index that addresses the element:
    //
    //     %i = 0                                    %i = 0
    //   H:                                          cmp  %n, 0
    //     cmp  %n, 0                                je   X
    //     je   X                                  H:
    //     ...body...                      ->        ...body...
    //     %i += 1                                   %i += 1
    //     %n -= 1                                   cmp  %i, %n
    //     jmp  H                                    jb   H
    //   X:                                        X:
    //
    // The index reaches the starting count on the trip that brings the remainder to zero, so one
    // of the two steps goes, and the loop takes the counted form the vectorizers and the unroller
    // read. Nothing else may read the remainder: it no longer changes.
    bool rotateRemainingCount(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const uint32_t h, const uint32_t latch)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        if (h + 6 > latch || latch + 1 >= order.size())
            return false;

        const MicroInstr* cmp   = storage.ptr(order[h + 1]);
        const MicroInstr* exit  = storage.ptr(order[h + 2]);
        const MicroInstr* step  = storage.ptr(order[latch - 2]);
        const MicroInstr* count = storage.ptr(order[latch - 1]);
        if (cmp->op != MicroInstrOpcode::CmpRegImm || exit->op != MicroInstrOpcode::JumpCond || step->op != MicroInstrOpcode::OpBinaryRegImm ||
            count->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;

        const MicroInstrOperand* cmpOps    = cmp->ops(operands);
        const MicroInstrOperand* exitOps   = exit->ops(operands);
        const MicroInstrOperand* stepOps   = step->ops(operands);
        const MicroInstrOperand* countOps  = count->ops(operands);
        uint32_t                 countStep = latch - 1;
        if (stepOps[0].reg == cmpOps[0].reg)
        {
            std::swap(stepOps, countOps);
            countStep = latch - 2;
        }

        const MicroReg remaining = cmpOps[0].reg;
        const MicroReg index     = stepOps[0].reg;
        if (!remaining.isVirtualInt() || !index.isVirtualInt() || index == remaining || cmpOps[1].opBits != MicroOpBits::B64 ||
            cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 || (exitOps[0].cpuCond != MicroCond::Equal && exitOps[0].cpuCond != MicroCond::Zero))
            return false;
        const auto stepsByOne = [](const MicroInstrOperand* ops, const MicroReg reg, const MicroOp op) {
            return ops[0].reg == reg && ops[1].opBits == MicroOpBits::B64 && ops[2].microOp == op && !ops[3].hasWideImmediateValue() && ops[3].valueU64 == 1;
        };
        if (!stepsByOne(stepOps, index, MicroOp::Add) || !stepsByOne(countOps, remaining, MicroOp::Subtract) || !startsAtZero(context, order, h, index))
            return false;

        // The body leaves both alone, and the remainder has no reader but the test and its step.
        for (uint32_t o = 0; o < order.size(); ++o)
        {
            const bool inLoop = o > h && o < latch;
            if (o == h + 1 || o == countStep || (inLoop && o >= latch - 2))
                continue;
            const MicroInstrUseDef useDef = storage.ptr(order[o])->collectUseDef(operands, context.encoder);
            if (std::ranges::contains(useDef.uses, remaining))
                return false;
            if (inLoop && (std::ranges::contains(useDef.defs, remaining) || std::ranges::contains(useDef.defs, index)))
                return false;
        }

        // The loop is left by falling out of its new latch, so the exit has to follow it.
        const MicroInstr* after = storage.ptr(order[latch + 1]);
        if (after->op != MicroInstrOpcode::Label || after->ops(operands)[0].valueU64 != exitOps[2].valueU64)
            return false;
        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.instructionRef == order[h])
                return false;
        }

        // Neither side of the loop may read the flags of the test that moves.
        if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, order[h + 2]))
            return false;

        const uint64_t    headerId = storage.ptr(order[h])->ops(operands)[0].valueU64;
        const MicroOpBits jumpBits = storage.ptr(order[latch])->ops(operands)[1].opBits;

        MicroInstrOperand compare[3];
        compare[0].reg    = index;
        compare[1].reg    = remaining;
        compare[2].opBits = MicroOpBits::B64;
        storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::CmpRegReg, compare);
        MicroInstrOperand jump[3];
        jump[0].cpuCond  = MicroCond::Below;
        jump[1].opBits   = jumpBits;
        jump[2].valueU64 = headerId;
        storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::JumpCond, jump);
        MicroInstrOperand label[1];
        label[0].valueU64 = headerId;
        storage.insertDerivedBefore(operands, order[h + 3], MicroInstrOpcode::Label, label);

        storage.erase(order[latch]);
        storage.erase(order[countStep]);
        storage.erase(order[h]);
        return true;
    }

    // A loop tested at the top whose counter starts at a constant below its
    // bound (see TopTestedLoop) runs its body at least once, so it becomes the
    // counted form the unroller recognizes: the body, then `add %j, k / cmp %j,
    // N / jb H`, leaving %j at N on the one way out, as the top test did. Like
    // the countdown rotation, only a loop the unroller then copies whole is
    // rewritten. This is what a nest such as `for i in N { for var j = i + 1;
    // j < N; j += 1 {...} }` leaves in each copy of its flattened outer body. The
    // outer loop of a nest qualifies the same way once the whole nest flattens.
    bool rotateConstantCountUp(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const LabelTable& labels, uint32_t h, uint32_t latch)
    {
        const auto           limits   = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll);
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        TopTestedLoop        loop;
        if (!matchTopTestedLoop(loop, storage, operands, context.encoder, order, labels, h, latch, true))
            return false;
        const MicroOpBits bits = storage.ptr(order[h + 1])->ops(operands)[1].opBits;

        // The starting value, from the straight-line preheader.
        const MicroInstrOperand* initOps = nullptr;
        for (uint32_t back = 1; back <= limits.initializerLookback && back <= h && !initOps; ++back)
        {
            const MicroInstr* cand = storage.ptr(order[h - back]);
            if (MicroPassHelpers::endsStraightLine(*cand))
                return false;
            if (!defsRegister(*cand, operands, context.encoder, loop.counter))
                continue;
            if (cand->op != MicroInstrOpcode::LoadRegImm)
                return false;
            initOps = cand->ops(operands);
        }
        if (!initOps || initOps[2].hasWideImmediateValue() || (initOps[1].opBits != bits && initOps[1].opBits != MicroOpBits::B64))
            return false;
        const uint64_t start = initOps[2].valueU64;

        // A counter that starts at or past its bound leaves at the first test, so the
        // back edge is never taken: the test always exits, and the body is unreachable.
        // This is the inner loop of the last copy of a flattened nest, `j = N` against N.
        MicroInstrOperand* exitOps  = storage.ptr(order[h + 2])->ops(operands);
        const uint64_t     value    = start & getBitsMask(bits);
        const bool         negative = exitOps[0].cpuCond == MicroCond::GreaterOrEqual && (value >> (getNumBits(bits) - 1)) != 0;
        if (!negative && value >= loop.bound)
        {
            exitOps[0].cpuCond = MicroCond::Unconditional;
            return true;
        }
        if (start >= loop.bound || (loop.bound - start) % loop.step != 0)
            return false;
        const uint64_t trips     = (loop.bound - start) / loop.step;
        const uint64_t bodyCount = loop.stepBegin - loop.bodyBegin;
        if (!trips || trips > limits.maxTrips || !bodyCount)
            return false;
        if (loop.nested)
        {
            const CountedLoop outer{.bodyBegin = loop.bodyBegin, .bodyEnd = loop.stepBegin, .counter = loop.counter, .initValue = start, .step = loop.step, .trips = trips};
            uint64_t          flattened = 0;
            if (bodyCount > limits.maxBodyInstructions || !flattenedNestSize(flattened, context, storage, operands, order, labels, outer) || flattened > limits.maxNestedTotalInstructions)
                return false;
        }
        else if (bodyCount > limits.maxOrdinaryBodyInstructions || bodyCount * trips > limits.maxOrdinaryTotalInstructions)
            return false;

        // The body reads no stepped copy from the trip before. On the way out the
        // copy holds the final counter, as it did after the last step.
        if (loop.temporary.isValid())
        {
            for (uint32_t o = loop.bodyBegin; o < loop.stepBegin; ++o)
            {
                const MicroInstrUseDef useDef = storage.ptr(order[o])->collectUseDef(operands, context.encoder);
                if (std::ranges::contains(useDef.uses, loop.temporary))
                    return false;
            }
        }
        const MicroReg temporary = loop.temporary;
        const bool     replaces  = temporary.isValid() || loop.copyOnly;

        // Inserting may move the operand storage: read what is reused before.
        const MicroInstrOperand* jumpOps     = storage.ptr(order[latch])->ops(operands);
        const MicroOpBits        jumpBits    = jumpOps[1].opBits;
        const uint64_t           headerLabel = jumpOps[2].valueU64;
        const MicroReg           counter     = loop.counter;

        const auto add = MicroOperands::regOpImm(counter, bits, MicroOp::Add, ApInt(loop.step, getNumBits(bits)));
        if (replaces)
            storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::OpBinaryRegImm, add);
        MicroInstrOperand bound[3];
        bound[0].reg    = counter;
        bound[1].opBits = bits;
        bound[2].setImmediateValue(ApInt(loop.bound, getNumBits(bits)));
        storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::CmpRegImm, bound);
        const auto jump = MicroOperands::jump(MicroCond::Below, jumpBits, headerLabel);
        storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::JumpCond, jump);
        if (temporary.isValid())
        {
            const auto copy = MicroOperands::regReg(temporary, counter, bits);
            storage.insertDerivedBefore(operands, order[latch + 1], MicroInstrOpcode::LoadRegReg, copy);
        }

        storage.erase(order[latch]);
        if (replaces)
            storage.erase(order[latch - 1]);
        if (temporary.isValid())
            storage.erase(order[latch - 2]);
        storage.erase(order[h + 2]);
        storage.erase(order[h + 1]);
        return true;
    }

    // The same loop when neither its start nor its trip count is known, the shape of
    // `while i < n { ...; i += 1 }`:
    //
    //   H:                                        cmp  %i, %n
    //     cmp  %i, %n                             jae  X
    //     jae  X                                H:
    //     ...body...                    ->        ...body...
    //     %i += 1                                 %i += 1
    //     jmp  H                                  cmp  %i, %n
    //   X:                                        jb   H
    //                                           X:
    //
    // The first test keeps guarding the loop, and the loop itself takes the counted form the
    // vectorizers and the unroller read. A body without a memory access has nothing to gain.
    bool rotateTopTestedLoop(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const LabelTable& labels, const uint32_t h, const uint32_t latch)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        TopTestedLoop        loop;
        if (!matchTopTestedLoop(loop, storage, operands, context.encoder, order, labels, h, latch, false, true) || loop.step != 1 || loop.copyOnly ||
            loop.stepBegin - loop.bodyBegin > MicroOptimizationLimits::LoopUnroll::K_MAX_ORDINARY_BODY_INSTR)
            return false;

        bool usesMemory = false;
        for (uint32_t o = 0; o < order.size(); ++o)
        {
            const MicroInstr* inst = storage.ptr(order[o]);
            if (o >= loop.bodyBegin && o < loop.stepBegin)
                usesMemory |= MicroPassHelpers::instructionReadsMemory(*inst) || MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::WritesMemory);
            // The step writes the counter in place, so the stepped copy goes.
            if (loop.temporary.isValid() && o != latch - 1 && std::ranges::contains(inst->collectUseDef(operands, context.encoder).uses, loop.temporary))
                return false;
        }
        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.instructionRef == order[h])
                return false;
        }

        // Neither side of the loop may read the flags of the test that moves.
        if (!usesMemory || !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*context.builder, order[h + 2]))
            return false;

        const MicroInstr*        test        = storage.ptr(order[h + 1]);
        const MicroInstrOpcode   testOp      = test->op;
        const MicroInstrOperand* testOps     = test->ops(operands);
        const MicroOpBits        bits        = testOps[loop.boundReg.isValid() ? 2 : 1].opBits;
        const MicroInstrOperand  again[3]    = {testOps[0], testOps[1], testOps[2]};
        const MicroCond          stay        = storage.ptr(order[h + 2])->ops(operands)[0].cpuCond == MicroCond::GreaterOrEqual ? MicroCond::Less : MicroCond::Below;
        const MicroInstrOperand* jumpOps     = storage.ptr(order[latch])->ops(operands);
        const MicroOpBits        jumpBits    = jumpOps[1].opBits;
        const uint64_t           headerLabel = jumpOps[2].valueU64;
        if (loop.temporary.isValid())
        {
            const auto add = MicroOperands::regOpImm(loop.counter, bits, MicroOp::Add, ApInt(1, getNumBits(bits)));
            storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::OpBinaryRegImm, add);
        }
        storage.insertDerivedBefore(operands, order[latch], testOp, again);
        const auto jump = MicroOperands::jump(stay, jumpBits, headerLabel);
        storage.insertDerivedBefore(operands, order[latch], MicroInstrOpcode::JumpCond, jump);
        const auto header = MicroOperands::value(headerLabel);
        storage.insertDerivedBefore(operands, order[h + 3], MicroInstrOpcode::Label, header);

        storage.erase(order[latch]);
        if (loop.temporary.isValid())
        {
            storage.erase(order[latch - 1]);
            storage.erase(order[latch - 2]);
        }
        storage.erase(order[h]);
        return true;
    }
}

Result MicroLoopUnrollPass::run(MicroPassContext& context)
{
    const auto limits             = MicroOptimizationLimits::resolveUnroll(context.optimizer().unroll);
    context.passChanged           = false;
    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;
    MicroBuilder&        builder  = *context.builder;
    if (!builder.mayHaveLoop())
        return Result::Continue;
    if (storage.count() < 5)
        return Result::Continue;

    // Unroll every candidate in this one run: leaving the rest for later runs
    // would spend one fixed-point iteration per loop, and a function with
    // many small counted loops then exhausts the optimization loop's budget
    // before reaching its fixed point. Each unroll invalidates the layout, so
    // the scan restarts from a fresh one until a sweep finds nothing.
    for (bool unrolledOne = true; unrolledOne;)
    {
        unrolledOne = false;

        // Program layout: ordinals, label positions, and plausible back-edge jumps.
        std::vector<MicroInstrRef>                 order;
        LabelTable                                 labels;
        std::vector<std::pair<uint32_t, uint64_t>> jumps;
        std::vector<uint32_t>                      tableOrdinals;
        SmallVector<uint64_t, 8>                   tableLabels;
        order.reserve(storage.count());

        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            const MicroInstr& inst = *it;
            const uint32_t    ord  = static_cast<uint32_t>(order.size());
            order.push_back(it.current);

            const MicroInstrOperand* ops = inst.ops(operands);

            // A table dispatch reaches every label it names, and its table's label is read for its
            // address: each is recorded as a way in from anywhere. A jump through a register that
            // names no table hides its edges, so the whole function sits out.
            if (inst.op == MicroInstrOpcode::JumpReg || inst.op == MicroInstrOpcode::LoadLabelAddress || inst.op == MicroInstrOpcode::JumpTableData)
            {
                if (!ops || (inst.op == MicroInstrOpcode::JumpReg && inst.numOperands < 2))
                    return Result::Continue;
                tableOrdinals.push_back(ord);
                const uint8_t firstLabel = inst.op == MicroInstrOpcode::JumpTableData ? 0 : 1;
                for (uint8_t operandIndex = firstLabel; operandIndex < inst.numOperands; ++operandIndex)
                {
                    if (ops[operandIndex].valueU64 > K_MAX_LABEL_ID)
                        return Result::Continue;
                    tableLabels.push_back(ops[operandIndex].valueU64);
                }
                continue;
            }

            if (!ops)
                continue;
            if (inst.op == MicroInstrOpcode::Label)
            {
                if (ops[0].valueU64 > K_MAX_LABEL_ID)
                    return Result::Continue;
                labels.getOrInsert(static_cast<uint32_t>(ops[0].valueU64)).ordinal = ord;
            }
            else if (inst.op == MicroInstrOpcode::JumpCond && inst.numOperands >= 3)
            {
                if (ops[2].valueU64 > K_MAX_LABEL_ID)
                    return Result::Continue;
                LabelInfo& target = labels.getOrInsert(static_cast<uint32_t>(ops[2].valueU64));
                if (target.ordinal != std::numeric_limits<uint32_t>::max() && target.ordinal + 4 <= ord)
                    jumps.emplace_back(ord, ops[2].valueU64);
                if (target.firstJump == std::numeric_limits<uint32_t>::max())
                    target.firstJump = ord;
                target.lastJump = ord;
            }
        }

        // A label a table names is entered from outside every region: incoming jumps at the first
        // and the last ordinals refuse it as a loop header, as an internal label of a cloned body
        // and as a rotated loop's exit, while the function's other loops stay candidates.
        for (const uint64_t id : tableLabels)
        {
            LabelInfo& target = labels.getOrInsert(static_cast<uint32_t>(id));
            target.firstJump  = 0;
            target.lastJump   = std::numeric_limits<uint32_t>::max() - 1;
        }

        // A loop whose span holds the dispatch, its table or the table's address would clone or
        // move them: only loops clear of all three are rewritten.
        const auto holdsTable = [&](const uint32_t begin, const uint32_t end) {
            const auto first = std::ranges::lower_bound(tableOrdinals, begin);
            return first != tableOrdinals.end() && *first <= end;
        };

        bool rotated = false;
        for (const auto& [jumpOrdinal, headerId] : jumps)
        {
            if (vectorizeOnly_)
                break;
            const LabelInfo&  label = *findLabel(labels, headerId);
            const MicroInstr* jump  = storage.ptr(order[jumpOrdinal]);
            if (label.firstJump != jumpOrdinal || label.lastJump != jumpOrdinal || jump->ops(operands)[0].cpuCond != MicroCond::Unconditional)
                continue;
            if (holdsTable(label.ordinal, jumpOrdinal))
                continue;
            if (rotateConstantCountdown(context, order, labels, label.ordinal, jumpOrdinal) ||
                rotateConstantCountUp(context, order, labels, label.ordinal, jumpOrdinal) ||
                rotateRemainingCount(context, order, label.ordinal, jumpOrdinal) ||
                rotateTopTestedLoop(context, order, labels, label.ordinal, jumpOrdinal))
            {
                rotated = true;
                break;
            }
        }
        if (rotated)
        {
            builder.invalidateControlFlowGraph();
            context.passChanged = true;
            unrolledOne         = true;
            continue;
        }

        // Labels a relocation points at are pinned; relocations by owning slot
        // let clones keep the tables and constants the body reads.
        FlatKey64Set      relocLabels;
        RelocationsBySlot relocsBySlot;
        bool              relocationsIndexed = false;

        for (const auto& [jccOrdinal, headerId] : jumps)
        {
            const LabelInfo& label = *findLabel(labels, headerId);
            if (label.ordinal == std::numeric_limits<uint32_t>::max())
                continue;
            const uint32_t h = label.ordinal;
            // Backward jump with room for add/cmp plus at least one body instruction.
            if (h + 4 > jccOrdinal)
                continue;
            const MicroInstr*        jcc    = storage.ptr(order[jccOrdinal]);
            const MicroInstrOperand* jccOps = jcc ? jcc->ops(operands) : nullptr;
            if (!jccOps)
                continue;
            const MicroCond cond = jccOps[0].cpuCond;

            // The back-edge must be the header's only way in besides fall-through.
            if (label.firstJump != label.lastJump)
                continue;
            if (holdsTable(h, jccOrdinal))
                continue;

            // The layout and relocations stay unchanged until one candidate is rewritten.
            if (!relocationsIndexed)
            {
                for (const MicroRelocation& reloc : builder.codeRelocations())
                {
                    if (!reloc.instructionRef.isValid())
                        continue;
                    relocsBySlot.append(reloc.instructionRef.get(), reloc);
                    const MicroInstr* inst = storage.ptr(reloc.instructionRef);
                    if (inst && inst->op == MicroInstrOpcode::Label)
                    {
                        const MicroInstrOperand* ops = inst->ops(operands);
                        if (ops)
                            relocLabels.insert(ops[0].valueU64);
                    }
                }
                relocationsIndexed = true;
            }
            if (relocLabels.contains(headerId))
                continue;

            const auto vectorizesExtremumIndex = [&](const MicroInstr& latchCmp) {
                uint64_t start = 0;
                for (uint32_t ordinal = h + 1; ordinal <= jccOrdinal; ++ordinal)
                {
                    if (relocsBySlot.contains(order[ordinal].get()))
                        return false;
                }
                return constantStart(context, order, h, latchCmp.ops(operands)[0].reg, start) &&
                       LoopUnroll::vectorizeExtremumIndex(context, order, h, jccOrdinal, start);
            };

            if (vectorizeOnly_)
            {
                // The converged body: only the counted elementwise loops are looked at.
                const MicroInstr* latchCmp = storage.ptr(order[jccOrdinal - 1]);
                const MicroInstr* latchAdd = storage.ptr(order[jccOrdinal - 2]);
                if ((cond == MicroCond::Less || cond == MicroCond::Below) && latchCmp && latchAdd && latchAdd->op == MicroInstrOpcode::OpBinaryRegImm &&
                    (latchCmp->op == MicroInstrOpcode::CmpRegReg || latchCmp->op == MicroInstrOpcode::CmpRegImm) &&
                    !context.vectorizedLoopHeaders.contains(headerId) &&
                    (vectorizeElementwise(context, order, relocsBySlot, h, jccOrdinal) || vectorizesExtremumIndex(*latchCmp)))
                {
                    context.vectorizedLoopHeaders.insert(headerId);
                    unrolledOne = true;
                    break;
                }
                uint64_t groupId = 0;
                if ((cond == MicroCond::Less || cond == MicroCond::Below) && latchCmp && latchAdd && latchAdd->op == MicroInstrOpcode::OpBinaryRegImm &&
                    (latchCmp->op == MicroInstrOpcode::CmpRegReg || latchCmp->op == MicroInstrOpcode::CmpRegImm) &&
                    !context.vectorizedLoopHeaders.contains(headerId) &&
                    partiallyUnrollBranchedLoop(context, order, labels, relocLabels, relocsBySlot, h, jccOrdinal, groupId))
                {
                    context.vectorizedLoopHeaders.insert(headerId);
                    context.vectorizedLoopHeaders.insert(groupId);
                    unrolledOne = true;
                    break;
                }
                continue;
            }

            const bool newlineMatched = cond == MicroCond::Unconditional &&
                                        vectorizeNewlineScan(context, storage, operands, builder, order, relocsBySlot, h, jccOrdinal);
            if (newlineMatched)
            {
                unrolledOne = true;
                break;
            }
            if (cond != MicroCond::Less && cond != MicroCond::Below)
                continue;

            // The latch: add %i, step / cmp %i, N / jcc H.
            const MicroInstr* cmp = storage.ptr(order[jccOrdinal - 1]);
            const MicroInstr* add = storage.ptr(order[jccOrdinal - 2]);
            if (!cmp || !add || add->op != MicroInstrOpcode::OpBinaryRegImm ||
                (cmp->op != MicroInstrOpcode::CmpRegReg && cmp->op != MicroInstrOpcode::CmpRegImm))
                continue;

            // A vectorized loop stays as the remainder under its own header: that loop is not
            // vectorized again, even when the checks ahead of it fold away and leave it alone.
            const bool vectorizedBefore = context.vectorizedLoopHeaders.contains(headerId);
            if (cmp->op == MicroInstrOpcode::CmpRegImm && !vectorizedBefore &&
                (vectorizeIndexedXorLoop(context, storage, operands, builder, order, relocsBySlot, h, jccOrdinal) ||
                 vectorizeElementwise(context, order, relocsBySlot, h, jccOrdinal)))
            {
                context.vectorizedLoopHeaders.insert(headerId);
                unrolledOne = true;
                break;
            }
            if (cmp->op == MicroInstrOpcode::CmpRegReg && !vectorizedBefore &&
                (vectorizeIndexedSum(context, order, relocsBySlot, h, jccOrdinal) ||
                 vectorizeIndexedStream(context, order, relocsBySlot, h, jccOrdinal) ||
                 vectorizeElementwise(context, order, relocsBySlot, h, jccOrdinal) || vectorizesExtremumIndex(*cmp)))
            {
                context.vectorizedLoopHeaders.insert(headerId);
                unrolledOne = true;
                break;
            }
            if (cmp->op == MicroInstrOpcode::CmpRegReg &&
                partiallyUnrollIndexedLoop(context, storage, operands, builder, order, relocsBySlot, h, jccOrdinal, headerId).isValid())
            {
                unrolledOne = true;
                break;
            }
            if (cmp->op != MicroInstrOpcode::CmpRegImm)
                continue;
            const MicroInstrOperand* cmpOps = cmp->ops(operands);
            const MicroInstrOperand* addOps = add->ops(operands);
            if (!cmpOps || !addOps || addOps[2].microOp != MicroOp::Add)
                continue;

            const MicroReg counter = addOps[0].reg;
            if (!counter.isVirtualInt() || cmpOps[0].reg != counter)
                continue;
            const MicroOpBits counterBits = cmpOps[1].opBits;
            if ((counterBits != MicroOpBits::B32 && counterBits != MicroOpBits::B64) || addOps[1].opBits != counterBits)
                continue;
            if (cmpOps[2].hasWideImmediateValue() || addOps[3].hasWideImmediateValue())
                continue;
            const uint64_t mask  = counterBits == MicroOpBits::B32 ? UINT32_MAX : UINT64_MAX;
            const uint64_t bound = cmpOps[2].valueU64 & mask;
            const uint64_t step  = addOps[3].valueU64;
            if (step < 1 || step > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_STEP)
                continue;

            // The counter's starting constant, from the straight-line preheader.
            uint64_t initValue = 0;
            bool     haveInit  = false;
            for (uint32_t back = 1; back <= limits.initializerLookback && back <= h; ++back)
            {
                const MicroInstr* cand = storage.ptr(order[h - back]);
                if (!cand)
                    break;
                if (MicroPassHelpers::endsStraightLine(*cand))
                    break;
                if (!defsRegister(*cand, operands, context.encoder, counter))
                    continue;

                if (cand->op == MicroInstrOpcode::ClearReg)
                {
                    // x64 clears at least 32 bits to zero the complete integer
                    // register. A byte/word clear does not prove the initial value.
                    const auto* initOps = cand->ops(operands);
                    if (!initOps || (initOps[1].opBits != MicroOpBits::B32 && initOps[1].opBits != MicroOpBits::B64))
                        break;
                    initValue = 0;
                    haveInit  = true;
                }
                else if (cand->op == MicroInstrOpcode::LoadRegImm)
                {
                    const MicroInstrOperand* initOps = cand->ops(operands);
                    if (initOps && !initOps[2].hasWideImmediateValue() && initOps[1].opBits == counterBits)
                    {
                        initValue = initOps[2].valueU64;
                        haveInit  = true;
                    }
                }
                break;
            }
            // Bias signed bit patterns into unsigned order. The distance then
            // works across zero without signed host overflow. An exact positive
            // distance proves that every increment, including the final one,
            // stays in the comparison's domain and exits at the bound.
            initValue &= mask;
            const uint64_t signBias = cond == MicroCond::Less ? (mask >> 1) + 1 : 0;
            const uint64_t startKey = initValue ^ signBias;
            const uint64_t endKey   = bound ^ signBias;
            if (!haveInit || startKey >= endKey || (endKey - startKey) % step != 0)
                continue;
            // A single trip still loses its latch: the body runs once either way.
            const uint64_t trips = (endKey - startKey) / step;

            const uint32_t bodyBegin = h + 1;
            const uint32_t bodyEnd   = jccOrdinal - 2;
            const uint32_t bodyCount = bodyEnd - bodyBegin;
            if (bodyCount)
                context.observeBudget("unroll-body-instructions", bodyCount, limits.maxBodyInstructions, bodyCount > limits.maxBodyInstructions);
            if (!bodyCount || bodyCount > limits.maxBodyInstructions)
                continue;

            // A pure addition or subtraction of the induction values has a
            // closed form. Folding it avoids the code growth of full unrolling.
            // The bound limits each term to one million, so the progression
            // calculation below fits in 64 bits before the accumulator's
            // intentional modular addition.
            if (bodyCount == 1 && cond == MicroCond::Below && bound <= MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_BOUND)
            {
                const MicroInstrRef bodyRef = order[bodyBegin];
                const MicroInstr*   body    = storage.ptr(bodyRef);
                const auto*         bodyOps = body ? body->ops(operands) : nullptr;
                if (MicroMatch::isInstruction(body, bodyOps, MicroInstrOpcode::OpBinaryRegReg) &&
                    (bodyOps[3].microOp == MicroOp::Add || bodyOps[3].microOp == MicroOp::Subtract) &&
                    (bodyOps[2].opBits == MicroOpBits::B32 || bodyOps[2].opBits == MicroOpBits::B64) &&
                    bodyOps[0].reg.isVirtualInt() && bodyOps[0].reg != counter && bodyOps[1].reg == counter &&
                    !relocsBySlot.contains(bodyRef.get()) &&
                    MicroPassHelpers::areCpuFlagsDeadAfterInCfg(builder, order[jccOrdinal]))
                {
                    const MicroReg    accumulator = bodyOps[0].reg;
                    const MicroOpBits sumBits     = bodyOps[2].opBits;
                    uint64_t          initialSum  = 0;
                    bool              haveSumInit = false;
                    for (uint32_t back = 1; back <= limits.sumInitializerLookback && back <= h; ++back)
                    {
                        const MicroInstr* init = storage.ptr(order[h - back]);
                        if (!init)
                            break;
                        if (MicroPassHelpers::endsStraightLine(*init))
                            break;
                        if (!defsRegister(*init, operands, context.encoder, accumulator))
                            continue;
                        const auto* initOps = init->ops(operands);
                        if (initOps && initOps[1].opBits == sumBits)
                        {
                            if (init->op == MicroInstrOpcode::ClearReg)
                                haveSumInit = true;
                            else if (init->op == MicroInstrOpcode::LoadRegImm && !initOps[2].hasWideImmediateValue())
                            {
                                initialSum  = initOps[2].valueU64;
                                haveSumInit = true;
                            }
                        }
                        break;
                    }
                    if (haveSumInit)
                    {
                        const uint64_t progression  = trips * (2 * initValue + (trips - 1) * step) / 2;
                        const uint64_t updatedSum   = bodyOps[3].microOp == MicroOp::Add ? initialSum + progression : initialSum - progression;
                        const uint64_t finalSum     = sumBits == MicroOpBits::B32 ? static_cast<uint32_t>(updatedSum) : updatedSum;
                        const uint32_t sumWidth     = sumBits == MicroOpBits::B32 ? 32 : 64;
                        const uint32_t counterWidth = counterBits == MicroOpBits::B32 ? 32 : 64;
                        const auto     resultOps    = MicroOperands::regImm(accumulator, sumBits, ApInt(finalSum, sumWidth));
                        storage.insertDerivedBefore(operands, bodyRef, MicroInstrOpcode::LoadRegImm, resultOps);

                        const auto exitOps = MicroOperands::regImm(counter, counterBits, ApInt(initValue + trips * step, counterWidth));
                        storage.insertDerivedBefore(operands, order[jccOrdinal - 2], MicroInstrOpcode::LoadRegImm, exitOps);
                        storage.erase(bodyRef);
                        storage.erase(order[jccOrdinal - 2]);
                        storage.erase(order[jccOrdinal - 1]);
                        storage.erase(order[jccOrdinal]);
                        builder.invalidateControlFlowGraph();
                        context.passChanged = true;
                        unrolledOne         = true;
                        break;
                    }
                }
            }
            // Exact larger loops can retain one latch per two trips. Keep the
            // counter updates between copies: body readers see the original value.
            // A loop that walks groups of three elements is left whole for the vectorize phase, which
            // flattens the groups once the body has converged.
            const auto indexesGroups = [&] {
                for (uint32_t o = bodyBegin; o < bodyEnd; ++o)
                {
                    const MicroInstr*        inst = storage.ptr(order[o]);
                    const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
                    if (ops && inst->op == MicroInstrOpcode::LoadAddrAmcRegMem && ops[1].reg == ops[2].reg && ops[5].valueU64 == 2 && ops[6].valueU64 == 0 && ops[1].reg.isVirtualInt())
                        return true;
                }
                return false;
            };
            const bool partial = trips > limits.maxTrips && trips % 2 == 0 &&
                                 trips > limits.maxTotalInstructions / bodyCount &&
                                 bodyCount >= MicroOptimizationLimits::LoopUnroll::K_MIN_PAIRED_BODY_INSTR && bodyCount <= limits.maxOrdinaryBodyInstructions &&
                                 (context.builder->backendBuildCfg().vectorize ? !indexesGroups() : true);
            const uint64_t copies = partial ? 2 : trips;
            const uint64_t expanded = copies > UINT64_MAX / bodyCount ? UINT64_MAX : copies * bodyCount;
            context.observeBudget("unroll-total-instructions", expanded, limits.maxTotalInstructions, copies > limits.maxTotalInstructions / bodyCount);
            if (copies > limits.maxTotalInstructions / bodyCount)
                continue;

            // Body scan: collect internal labels, verify every branch is either
            // internal (remappable) or a forward exit, and that nothing but the
            // latch touches the counter.
            FlatKey64Set             internalLabels;
            SmallVector<uint64_t, 4> internalLabelOrder;
            bool                     ok = true;
            SmallVector<MicroReg, 4> constantTableBases;
            SmallVector<MicroReg, 4> indexValues;
            indexValues.push_back(counter);
            uint32_t indexedConstantLoads = 0;
            for (uint32_t o = bodyBegin; o < bodyEnd && ok; ++o)
            {
                const MicroInstr*        inst = storage.ptr(order[o]);
                const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
                if (!inst)
                {
                    ok = false;
                    break;
                }
                if (partial && (inst->op == MicroInstrOpcode::Label ||
                                MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::JumpInstruction) ||
                                MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                                (ops && MicroPassHelpers::instructionActuallyUsesCpuFlags(*inst, ops))))
                {
                    ok = false;
                    break;
                }
                if (ops && inst->op == MicroInstrOpcode::LoadRegPtrReloc)
                {
                    const auto* relocations = relocsBySlot.find(order[o].get());
                    if (relocations && std::ranges::any_of(*relocations, [](const MicroRelocation& reloc) {
                            return reloc.kind == MicroRelocation::Kind::ConstantAddress;
                        }))
                        constantTableBases.push_back(ops[0].reg);
                }
                if (ops && (inst->op == MicroInstrOpcode::LoadSignedExtRegReg || inst->op == MicroInstrOpcode::LoadZeroExtRegReg || inst->op == MicroInstrOpcode::LoadRegReg) &&
                    std::ranges::find(indexValues, ops[1].reg) != indexValues.end())
                    indexValues.push_back(ops[0].reg);
                if (ops && inst->op == MicroInstrOpcode::LoadAmcRegMem &&
                    std::ranges::find(constantTableBases, ops[1].reg) != constantTableBases.end() &&
                    std::ranges::find(indexValues, ops[2].reg) != indexValues.end())
                    ++indexedConstantLoads;

                switch (inst->op)
                {
                    case MicroInstrOpcode::Label:
                        if (!ops || relocLabels.contains(ops[0].valueU64))
                            ok = false;
                        else if (internalLabels.insert(ops[0].valueU64))
                            internalLabelOrder.push_back(ops[0].valueU64);
                        break;

                    case MicroInstrOpcode::JumpCond:
                    {
                        if (!ops || inst->numOperands < 3)
                        {
                            ok = false;
                            break;
                        }
                        const LabelInfo* targetInfo = findLabel(labels, ops[2].valueU64);
                        if (!targetInfo || targetInfo->ordinal == std::numeric_limits<uint32_t>::max())
                        {
                            ok = false;
                            break;
                        }
                        const uint32_t targetOrdinal = targetInfo->ordinal;
                        // Internal target or forward exit past the latch; anything
                        // aimed at the header, the latch, or behind the loop bails.
                        if (targetOrdinal <= h || (targetOrdinal >= bodyEnd && targetOrdinal <= jccOrdinal))
                            ok = false;
                        break;
                    }

                    default:
                    {
                        const MicroInstrDef& info = MicroInstr::info(inst->op);
                        if (info.flags.has(MicroInstrFlagsE::TerminatorInstruction) || info.flags.has(MicroInstrFlagsE::JumpInstruction))
                        {
                            ok = false;
                            break;
                        }
                        if (defsRegister(*inst, operands, context.encoder, counter))
                            ok = false;
                        break;
                    }
                }
            }
            if (!ok)
                continue;

            // A counted index into immutable storage becomes a constant offset in
            // each copy. This can repay the branch duplication within the overall
            // code-size cap; ordinary branched loops keep the smaller budget.
            const bool foldsTableIndices = indexedConstantLoads != 0;
            if (!foldsTableIndices && !partial)
                context.observeBudget("unroll-trips", trips, limits.maxTrips, trips > limits.maxTrips);
            if (trips > limits.maxTrips && !foldsTableIndices && !partial)
                continue;

            // A nest that flattens completely is judged on its flattened size.
            bool flattensNest = false;
            if (!internalLabels.empty() && trips > 1 && !foldsTableIndices && bodyCount * trips > limits.maxBranchedTotalInstructions)
            {
                const CountedLoop outer{.bodyBegin = bodyBegin, .bodyEnd = bodyEnd, .counter = counter, .initValue = initValue, .step = step, .trips = trips};
                uint64_t          flattened = 0;
                const bool        estimated = flattenedNestSize(flattened, context, storage, operands, order, labels, outer);
                if (estimated)
                    context.observeBudget("unroll-nested-total-instructions", flattened, limits.maxNestedTotalInstructions, flattened > limits.maxNestedTotalInstructions);
                flattensNest = estimated && flattened <= limits.maxNestedTotalInstructions;
            }

            // One trip copies nothing, so no size limit applies to it.
            const bool growsCode = trips > 1 && !flattensNest;
            if (growsCode && (!foldsTableIndices || trips > limits.maxWideTableTrips))
            {
                context.observeBudget("unroll-ordinary-body-instructions", bodyCount, limits.maxOrdinaryBodyInstructions, bodyCount > limits.maxOrdinaryBodyInstructions);
                context.observeBudget("unroll-ordinary-total-instructions", bodyCount * copies, limits.maxOrdinaryTotalInstructions, bodyCount * copies > limits.maxOrdinaryTotalInstructions);
                if (bodyCount > limits.maxOrdinaryBodyInstructions || bodyCount * copies > limits.maxOrdinaryTotalInstructions)
                    continue;
            }
            if (growsCode && !internalLabels.empty() && !foldsTableIndices)
            {
                context.observeBudget("unroll-branched-total-instructions", bodyCount * trips, limits.maxBranchedTotalInstructions, bodyCount * trips > limits.maxBranchedTotalInstructions);
                if (bodyCount * trips > limits.maxBranchedTotalInstructions)
                    continue;
            }

            // No jump from outside the body may land on an internal label.
            // The layout is ordered, so its first and last incoming jumps
            // bound every source without rescanning all function jumps.
            for (const uint64_t target : internalLabelOrder)
            {
                const LabelInfo& internal = *findLabel(labels, target);
                if (internal.firstJump != std::numeric_limits<uint32_t>::max() &&
                    (internal.firstJump < bodyBegin || internal.lastJump >= bodyEnd))
                {
                    ok = false;
                    break;
                }
            }
            if (!ok)
                continue;

            // ------------------------------------------------------------------
            // The original body stays as copy zero. Full unrolling gives each
            // copy a constant counter and removes the latch. Partial unrolling
            // retains the latch and advances the original counter between copies.
            const MicroInstrRef addRef = order[jccOrdinal - 2];
            const MicroInstrRef cmpRef = order[jccOrdinal - 1];
            const MicroInstrRef jccRef = order[jccOrdinal];

            // A copy defines the body's temporaries anew. A register the body
            // writes outright before it reads it, and nothing outside the body
            // reads, is a temporary of one trip: it takes a fresh name at each
            // such write, so the copies are distinct values the passes behind
            // can reason about — value numbering merges the same computation
            // across copies, the peephole folds an address into its one
            // reader — where one name written eight times is opaque to both.
            // A register the body reads before writing carries a value from
            // the trip before, around an enclosing loop too, so it keeps its
            // name, and so does an in-place update and a register the
            // allocator has constraints on. Internal control flow makes a
            // linear renaming wrong at a join, so a body with labels keeps
            // every name.
            FlatKeySet                renamable;
            FlatKeySet                potentialRenamable;
            SmallVector<MicroReg, 16> renamableRegs;
            bool                      hasRenamableFloat = false;
            MicroInstrRegOperandRefs  regOps;
            if (internalLabels.empty())
            {
                FlatKeySet seenInBody;
                for (uint32_t o = bodyBegin; o < bodyEnd; ++o)
                {
                    MicroInstr* inst = storage.ptr(order[o]);
                    if (!inst || !inst->numOperands)
                        continue;
                    const MicroInstrOperand* ops   = inst->ops(operands);
                    const auto               modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
                    // The reads of an instruction come before its writes: a
                    // register first met as a read, or as an in-place update,
                    // is carried; one first met as an outright write is a
                    // temporary.
                    for (size_t i = 0; i < modes.size(); ++i)
                        if ((modes[i] == MicroInstrRegMode::Use || modes[i] == MicroInstrRegMode::UseDef) && ops[i].reg.isVirtual())
                            seenInBody.insert(ops[i].reg.packed);
                    for (size_t i = 0; i < modes.size(); ++i)
                    {
                        if (modes[i] != MicroInstrRegMode::Def || !ops[i].reg.isVirtual())
                            continue;
                        if (seenInBody.insert(ops[i].reg.packed))
                        {
                            potentialRenamable.insert(ops[i].reg.packed);
                            renamableRegs.push_back(ops[i].reg);
                        }
                    }
                }

                // Only the body's candidates matter outside it. Mark those
                // candidates as carried instead of recording unrelated reads.
                FlatKeySet   carriedOutside;
                const size_t outsideCandidateCount = renamableRegs.size() - (counter.isVirtual() && potentialRenamable.contains(counter.packed) ? 1 : 0);
                const auto   excludeOutsideReads   = [&](uint32_t begin, uint32_t end) {
                    for (uint32_t o = begin; o < end && carriedOutside.size() < outsideCandidateCount; ++o)
                    {
                        const MicroInstr* inst = storage.ptr(order[o]);
                        if (!inst || !inst->numOperands)
                            continue;
                        const MicroInstrOperand* ops = inst->ops(operands);
                        for (const auto& operand : MicroInstr::regOperands(inst->op, ops))
                            if (operand.reads() && operand.reg.isVirtual() &&
                                operand.reg != counter && potentialRenamable.contains(operand.reg.packed))
                                carriedOutside.insert(operand.reg.packed);
                    }
                };
                excludeOutsideReads(0, bodyBegin);
                excludeOutsideReads(bodyEnd, static_cast<uint32_t>(order.size()));
                if (counter.isVirtual() && potentialRenamable.contains(counter.packed))
                    carriedOutside.insert(counter.packed);
                for (const MicroReg reg : renamableRegs)
                {
                    if (carriedOutside.contains(reg.packed) || builder.virtualRegForbiddenPhysRegs().contains(reg) || builder.shouldPreserveVirtualCopy(reg))
                        continue;
                    renamable.insert(reg.packed);
                    hasRenamableFloat = hasRenamableFloat || reg.isVirtualFloat();
                }
            }

            // A pointer the body steps by a constant, in place, and addresses memory
            // through is a second induction variable. Each copy computes its own value
            // from the previous copy's with an address operation instead of stepping
            // the shared register, so every address the copies form has one definition
            // the peephole folds into a displacement from the pointer the loop started
            // from. The address operation leaves the CPU flags alone: a body that reads
            // them keeps its steps.
            SmallVector<MicroReg, 4> steppedPointers;
            if (!partial && internalLabels.empty())
            {
                FlatKeyMap<uint32_t> definitions;
                FlatKeySet           addressBases;
                bool                 readsFlags = false;
                for (uint32_t o = bodyBegin; o < bodyEnd && !readsFlags; ++o)
                {
                    const MicroInstr*        inst = storage.ptr(order[o]);
                    const MicroInstrOperand* ops  = inst->ops(operands);
                    readsFlags                    = ops && MicroPassHelpers::instructionActuallyUsesCpuFlags(*inst, ops);
                    const MicroInstrDef& info     = MicroInstr::info(inst->op);
                    if (ops && info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands))
                        addressBases.insert(ops[info.memBaseOperandIndex].reg.packed);
                    const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
                    for (const MicroReg reg : useDef.defs)
                        if (reg.isVirtualInt())
                            definitions.getOrInsert(reg.packed)++;
                    if (inst->op == MicroInstrOpcode::OpBinaryRegImm && ops[1].opBits == MicroOpBits::B64 && !ops[3].hasWideImmediateValue() &&
                        (ops[2].microOp == MicroOp::Add || ops[2].microOp == MicroOp::Subtract) && ops[0].reg.isVirtualInt() && ops[0].reg != counter &&
                        std::ranges::find(steppedPointers, ops[0].reg) == steppedPointers.end())
                        steppedPointers.push_back(ops[0].reg);
                }
                SmallVector<MicroReg, 4> kept;
                for (const MicroReg reg : steppedPointers)
                {
                    const uint32_t* definitionCount = definitions.find(reg.packed);
                    if (!readsFlags && definitionCount && *definitionCount == 1 && !renamable.contains(reg.packed) && addressBases.contains(reg.packed))
                        kept.push_back(reg);
                }
                steppedPointers = kept;
            }

            // The renaming analysis is read-only, so both files can share one
            // scan here while still observing the original instruction stream.
            uint32_t firstFreshVirtual = 0;
            uint32_t nextFreshFloat    = 0;
            if (hasRenamableFloat)
                MicroPassHelpers::computeNextVirtualRegIndices(context, firstFreshVirtual, nextFreshFloat);
            else
                firstFreshVirtual = MicroPassHelpers::computeNextVirtualIntRegIndex(context);

            FlatKeyMap<uint32_t, uint32_t>                currentName;
            uint32_t                                      nextFreshInt = firstFreshVirtual + (partial ? 0 : static_cast<uint32_t>(copies) - 1);
            std::optional<FlatKeyMap<uint64_t, uint64_t>> labelMap;
            if (!internalLabels.empty())
                labelMap.emplace().reserve(internalLabels.size());
            SmallVector<MicroInstrOperand, 8> newOps;

            for (uint64_t k = 1; k < copies; ++k)
            {
                const MicroReg copyCounter = partial ? counter : MicroReg::virtualIntReg(firstFreshVirtual + static_cast<uint32_t>(k) - 1);
                if (partial)
                {
                    const MicroInstr*                 increment = storage.ptr(addRef);
                    SmallVector<MicroInstrOperand, 4> stepCopy;
                    stepCopy.append(increment->ops(operands), increment->numOperands);
                    storage.insertDerivedBefore(operands, addRef, increment->op, stepCopy.span());
                }
                else
                {
                    const auto counterOps = MicroOperands::regImm(copyCounter, counterBits, ApInt(initValue + k * step, getNumBits(counterBits)));
                    storage.insertDerivedBefore(operands, addRef, MicroInstrOpcode::LoadRegImm, counterOps);
                }

                // The keys are the same for every copy. Replace their labels
                // without destroying and allocating the map's nodes again.
                for (const uint64_t id : internalLabelOrder)
                    labelMap->getOrInsert(id) = builder.createLabel().get();

                for (uint32_t o = bodyBegin; o < bodyEnd; ++o)
                {
                    const MicroInstrRef      srcRef = order[o];
                    const MicroInstr*        src    = storage.ptr(srcRef);
                    const MicroInstrOperand* srcOps = src->ops(operands);

                    newOps.clear();
                    newOps.append(srcOps, src->numOperands);

                    if (src->op == MicroInstrOpcode::Label)
                    {
                        const uint64_t* remapped = labelMap->find(newOps[0].valueU64);
                        SWC_ASSERT(remapped);
                        newOps[0].valueU64 = *remapped;
                    }
                    else if (src->op == MicroInstrOpcode::JumpCond && labelMap)
                    {
                        const uint64_t* remapped = labelMap->find(newOps[2].valueU64);
                        if (remapped)
                            newOps[2].valueU64 = *remapped;
                    }

                    if (src->op == MicroInstrOpcode::OpBinaryRegImm && std::ranges::find(steppedPointers, newOps[0].reg) != steppedPointers.end())
                    {
                        const MicroReg  pointer = newOps[0].reg;
                        const uint32_t* nameIt  = currentName.find(pointer.packed);
                        SWC_ASSERT(nextFreshInt < MicroReg::K_MAX_INDEX);
                        const MicroReg fresh   = MicroReg::virtualIntReg(nextFreshInt++);
                        const uint64_t delta   = newOps[2].microOp == MicroOp::Add ? newOps[3].valueU64 : 0 - newOps[3].valueU64;
                        const auto     address = MicroOperands::regMem(fresh, nameIt ? MicroReg::fromPacked(*nameIt) : pointer, MicroOpBits::B64, delta);
                        storage.insertDerivedBefore(operands, addRef, MicroInstrOpcode::LoadAddrRegMem, address);
                        currentName.getOrInsert(pointer.packed) = fresh.packed;
                        continue;
                    }

                    const MicroInstrRef newRef = storage.insertDerivedBefore(operands, addRef, src->op, {newOps.data(), newOps.size()});

                    MicroInstr* inserted = storage.ptr(newRef);
                    if (inserted && inserted->numOperands)
                    {
                        regOps.clear();
                        inserted->collectRegOperands(operands, regOps, context.encoder);

                        // The reads first, under the name the previous write
                        // gave the register, then the outright writes under a
                        // fresh one: an instruction that reads a register and
                        // writes it anew reads the old name.
                        for (const MicroInstrRegOperandRef& regOp : regOps)
                        {
                            if (*regOp.reg == counter)
                                *regOp.reg = copyCounter;
                            else if (regOp.use)
                            {
                                // Only renamable definitions enter this map.
                                const uint32_t* nameIt = currentName.find(regOp.reg->packed);
                                if (nameIt)
                                    *regOp.reg = MicroReg::fromPacked(*nameIt);
                            }
                        }
                        for (const MicroInstrRegOperandRef& regOp : regOps)
                        {
                            if (!regOp.def || regOp.use || !renamable.contains(regOp.reg->packed))
                                continue;
                            const MicroReg original = *regOp.reg;
                            MicroReg       fresh;
                            if (original.isVirtualFloat())
                            {
                                SWC_ASSERT(nextFreshFloat < MicroReg::K_MAX_INDEX);
                                fresh = MicroReg::virtualFloatReg(nextFreshFloat++);
                            }
                            else
                            {
                                SWC_ASSERT(nextFreshInt < MicroReg::K_MAX_INDEX);
                                fresh = MicroReg::virtualIntReg(nextFreshInt++);
                            }
                            currentName.getOrInsert(original.packed) = fresh.packed;
                            *regOp.reg                               = fresh;
                        }
                    }

                    const auto* relocations = relocsBySlot.find(srcRef.get());
                    if (relocations)
                    {
                        for (MicroRelocation reloc : *relocations)
                        {
                            reloc.instructionRef = newRef;
                            builder.addRelocation(reloc);
                        }
                    }
                }
            }

            if (!partial)
            {
                // Post-loop readers of a stepped pointer see the last copy's value.
                for (const MicroReg pointer : steppedPointers)
                {
                    const uint32_t* nameIt = currentName.find(pointer.packed);
                    if (!nameIt)
                        continue;
                    const auto copyOps = MicroOperands::regReg(pointer, MicroReg::fromPacked(*nameIt), MicroOpBits::B64);
                    storage.insertDerivedBefore(operands, addRef, MicroInstrOpcode::LoadRegReg, copyOps);
                }

                // Post-loop readers of the counter see its exit value.
                const auto exitOps = MicroOperands::regImm(counter, counterBits, ApInt(initValue + trips * step, getNumBits(counterBits)));
                storage.insertDerivedBefore(operands, addRef, MicroInstrOpcode::LoadRegImm, exitOps);

                storage.erase(addRef);
                storage.erase(cmpRef);
                storage.erase(jccRef);
            }

            builder.invalidateControlFlowGraph();
            context.passChanged = true;

            // Layout is stale: restart the scan for the next candidate.
            unrolledOne = true;
            break;
        }
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();

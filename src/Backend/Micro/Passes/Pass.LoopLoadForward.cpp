#include "pch.h"
#include "Backend/Micro/Passes/Pass.LoopLoadForward.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroLabelHelpers.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"

// See the header for the transformation. The proofs are local to one loop
// body: positions are indices into the body, the index register has exactly
// one definition in the body (its step), and every access the rule reasons
// about runs before that step, so all of them see the same index value within
// one trip and that value plus the step on the next trip.

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_INVALID = std::numeric_limits<uint32_t>::max();
    using MicroOptimizationLimits::LoopLoadForward::K_MAX_BODY;
    using MicroOptimizationLimits::LoopLoadForward::K_MAX_ROOT_HOP;

    struct RegDefs
    {
        uint32_t      count = 0;
        MicroInstrRef ref   = MicroInstrRef::invalid();
        uint32_t      pos   = 0;
    };

    // One memory access through `[base + index * scale + disp]`. An index
    // that is itself an address of one register, defined once in the body
    // before the access, is described through that register: the doubled
    // index `&[r + r + 2]` of a 16-byte element at `r + 1` is `r * 16 + 16`.
    struct Access
    {
        uint32_t pos = 0;
        // Where the index register is read: the access, or the definition
        // of the derived index it goes through.
        uint32_t    indexPos = 0;
        bool        isStore  = false;
        MicroReg    base;
        MicroReg    index;
        uint64_t    scale = 0;
        uint64_t    disp  = 0;
        uint32_t    width = 0;
        MicroOpBits bits  = MicroOpBits::Zero;
        // The loaded register, or the stored one.
        MicroReg value;
    };

    struct FunctionInfo
    {
        MicroPassContext*    context  = nullptr;
        MicroStorage*        storage  = nullptr;
        MicroOperandStorage* operands = nullptr;
        // Keyed by packed register, by label id and by instruction slot; only looked up.
        FlatKeyMap<RegDefs>  defs;
        FlatKeyMap<uint32_t> labelReferences;
        FlatKeySet           relocated;
        // Instructions before the first label or control transfer run once.
        uint32_t entryEnd = 0;
    };

    // A base register as a constant offset from a stable stack pointer or an
    // entry value. Each hop is one full-width copy or constant-displacement
    // address. When SP moves, a single entry capture provides its own root.
    bool resolveRoot(const FunctionInfo& fn, MicroReg& outRoot, uint64_t& outOffset, MicroReg reg)
    {
        const MicroReg sp     = fn.context->encoder->stackPointerReg();
        uint64_t       offset = 0;
        for (uint32_t hop = 0; hop < K_MAX_ROOT_HOP; ++hop)
        {
            if (reg == sp)
            {
                // Distinct snapshots of a moving stack pointer are not one root.
                const RegDefs* stackDef = fn.defs.find(reg.packed);
                if (stackDef && stackDef->count)
                    return false;
                outRoot   = reg;
                outOffset = offset;
                return true;
            }

            if (!reg.isVirtual())
                return false;
            const RegDefs* it = fn.defs.find(reg.packed);
            if (!it || it->count != 1)
                return false;
            const MicroInstr*        inst = fn.storage->ptr(it->ref);
            const MicroInstrOperand* ops  = inst ? inst->ops(*fn.operands) : nullptr;
            if (!ops)
                return false;
            if (inst->op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64 && !ops[1].reg.isInstructionPointer())
            {
                const RegDefs* stackDef = ops[1].reg == sp ? fn.defs.find(sp.packed) : nullptr;
                if (!stackDef || !stackDef->count)
                {
                    offset += ops[3].valueU64;
                    reg = ops[1].reg;
                    continue;
                }
                // Keep this captured value distinct from every other SP snapshot.
            }
            if (inst->op == MicroInstrOpcode::LoadRegReg && ops[2].opBits == MicroOpBits::B64 && ops[1].reg.isInt() && ops[1].reg.isVirtual())
            {
                reg = ops[1].reg;
                continue;
            }

            // The register is the root: it must hold one value for the call.
            if (it->pos >= fn.entryEnd)
                return false;
            outRoot   = reg;
            outOffset = offset;
            return true;
        }
        return false;
    }

    struct Loop
    {
        MicroInstrRef                         labelRef = MicroInstrRef::invalid();
        MicroInstrRef                         latchRef = MicroInstrRef::invalid();
        std::vector<MicroInstrRef>            refs;
        std::vector<const MicroInstr*>        insts;
        std::vector<const MicroInstrOperand*> ops;
        std::vector<MicroInstrUseDef>         useDefs;
    };

    // Describes the access an instruction of the body makes, when it is one
    // the rule understands. `addrDefs` maps a register to the body position of
    // its single in-body address definition.
    bool describeAccess(Access& out, const Loop& loop, uint32_t pos, const FlatKeyMap<uint32_t>& addrDefs)
    {
        out                           = {};
        out.pos                       = pos;
        out.indexPos                  = pos;
        const MicroInstr&        inst = *loop.insts[pos];
        const MicroInstrOperand* ops  = loop.ops[pos];
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadAmcRegMem:
                // [0] dst, [1] base, [2] index, [3] dst bits, [4] memory bits, [5] scale, [6] disp
                if (ops[3].opBits != ops[4].opBits)
                    return false;
                out.base  = ops[1].reg;
                out.index = ops[2].reg;
                out.scale = ops[5].valueU64;
                out.disp  = ops[6].valueU64;
                out.bits  = ops[4].opBits;
                out.value = ops[0].reg;
                break;
            case MicroInstrOpcode::LoadAmcMemReg:
                // [0] base, [1] index, [2] src, [3] address bits, [4] value bits, [5] scale, [6] disp
                if (ops[3].opBits != MicroOpBits::B64)
                    return false;
                out.isStore = true;
                out.base    = ops[0].reg;
                out.index   = ops[1].reg;
                out.scale   = ops[5].valueU64;
                out.disp    = ops[6].valueU64;
                out.bits    = ops[4].opBits;
                out.value   = ops[2].reg;
                break;
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadMemReg:
            {
                const bool      isStore = inst.op == MicroInstrOpcode::LoadMemReg;
                const MicroReg  addr    = isStore ? ops[0].reg : ops[1].reg;
                const uint32_t* addrPos = addrDefs.find(addr.packed);
                if (!addrPos || *addrPos >= pos)
                    return false;
                const MicroInstrOperand* addrOps = loop.ops[*addrPos];
                SWC_ASSERT(loop.insts[*addrPos]->op == MicroInstrOpcode::LoadAddrAmcRegMem);
                // [0] dst, [1] base, [2] index, [3] dst bits, [4] value bits, [5] scale, [6] disp
                if (addrOps[3].opBits != MicroOpBits::B64 || addrOps[4].opBits != MicroOpBits::B64)
                    return false;
                out.isStore  = isStore;
                out.indexPos = *addrPos;
                out.base     = addrOps[1].reg;
                out.index    = addrOps[2].reg;
                out.scale    = addrOps[5].valueU64;
                out.disp     = addrOps[6].valueU64 + ops[3].valueU64;
                out.bits     = ops[2].opBits;
                out.value    = isStore ? ops[1].reg : ops[0].reg;
                break;
            }
            default:
                return false;
        }

        if (out.bits != MicroOpBits::B8 && out.bits != MicroOpBits::B16 && out.bits != MicroOpBits::B32 && out.bits != MicroOpBits::B64)
            return false;
        out.width = getNumBytes(out.bits);
        if (!out.scale || !out.base.isValid() || !out.index.isValid() || out.base.isInstructionPointer())
            return false;

        // A derived index `&[r + r * k + c]` is `r * (k + 1) + c`; `&[r * k + c]` is `r * k + c`.
        const uint32_t* indexDefPos = addrDefs.find(out.index.packed);
        if (indexDefPos && *indexDefPos < out.indexPos)
        {
            const MicroInstrOperand* indexOps = loop.ops[*indexDefPos];
            const MicroReg           root     = indexOps[2].reg;
            const bool               doubled  = indexOps[1].reg == root;
            if (indexOps[3].opBits == MicroOpBits::B64 && indexOps[4].opBits == MicroOpBits::B64 && root.isValid() && root != out.index &&
                (doubled || !indexOps[1].reg.isValid()))
            {
                const uint64_t factor = indexOps[5].valueU64 + (doubled ? 1 : 0);
                out.disp += indexOps[6].valueU64 * out.scale;
                out.scale *= factor;
                out.index    = root;
                out.indexPos = *indexDefPos;
            }
        }
        return true;
    }

    bool rangesDisjoint(uint64_t startA, uint32_t widthA, uint64_t startB, uint32_t widthB)
    {
        // Address arithmetic wraps. Neither start may fall inside the other
        // byte range, including a range that crosses the end of the address space.
        return startB - startA >= widthA && startA - startB >= widthB;
    }

    // No instruction of the body in `[first, last)` reads or writes `reg`.
    bool isUntouchedBetween(const Loop& loop, MicroReg reg, uint32_t first, uint32_t last)
    {
        for (uint32_t i = first; i < last; ++i)
        {
            const MicroInstrUseDef& useDef = loop.useDefs[i];
            if (std::ranges::find(useDef.uses, reg) != useDef.uses.end() || std::ranges::find(useDef.defs, reg) != useDef.defs.end())
                return false;
        }
        return true;
    }

    struct Forward
    {
        // The consumer's access, with the address the preheader loads.
        Access   consumer;
        uint32_t producer = K_INVALID;
        // The producer runs first in the body: the consumer's copy moves
        // before it, while the carried register still holds the previous trip.
        bool beforeProducer = false;
    };

    // Finds loads whose value the previous trip already read or stored.
    void findForwards(std::vector<Forward>& out, FunctionInfo& fn, const Loop& loop)
    {
        out.clear();
        const auto n = static_cast<uint32_t>(loop.refs.size());

        // Registers the body defines, and where; the index candidates are
        // those defined once, by an immediate step.
        struct BodyRegDefs
        {
            uint32_t count = 0;
            uint32_t pos   = 0;
        };
        FlatKeyMap<BodyRegDefs> definitions;
        // Body position of each single address definition, by packed register; the
        // positions are also listed, for the checks that read every one of them.
        FlatKeyMap<uint32_t>  addrDefs;
        std::vector<uint32_t> addrDefPositions;
        for (uint32_t i = 0; i < n; ++i)
        {
            for (const MicroReg def : loop.useDefs[i].defs)
            {
                BodyRegDefs& info = definitions.getOrInsert(def.packed);
                ++info.count;
                info.pos = i;
            }
        }
        const auto definitionCount = [&](const MicroReg reg) {
            const BodyRegDefs* info = definitions.find(reg.packed);
            return info ? info->count : 0;
        };
        for (uint32_t i = 0; i < n; ++i)
        {
            if (loop.insts[i]->op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const MicroReg dst = loop.ops[i][0].reg;
            if (definitionCount(dst) == 1)
            {
                // A register defined once has one such definition: each key is new.
                addrDefs.getOrInsert(dst.packed) = i;
                addrDefPositions.push_back(i);
            }
        }

        std::vector<Access> accesses;
        for (uint32_t i = 0; i < n; ++i)
        {
            const MicroInstr&    inst = *loop.insts[i];
            const MicroInstrDef& info = MicroInstr::info(inst.op);
            Access               access;
            const bool           known = describeAccess(access, loop, i, addrDefs);
            // Any write the rule cannot place may hit the carried element.
            if (info.flags.has(MicroInstrFlagsE::WritesMemory) && (!known || !access.isStore))
                return;
            if (known)
                accesses.push_back(access);
        }

        for (const Access& consumer : accesses)
        {
            if (consumer.isStore || fn.relocated.contains(loop.refs[consumer.pos].get()))
                continue;

            // The index: one definition in the body, `index += step`, after
            // every access through it; the base: no definition in the body.
            if (definitionCount(consumer.base) != 0)
                continue;
            const BodyRegDefs* indexDefinition = definitions.find(consumer.index.packed);
            if (!indexDefinition || indexDefinition->count != 1)
                continue;
            const uint32_t           stepPos  = indexDefinition->pos;
            const MicroInstr&        stepInst = *loop.insts[stepPos];
            const MicroInstrOperand* stepOps  = loop.ops[stepPos];
            if (stepInst.op != MicroInstrOpcode::OpBinaryRegImm || stepOps[1].opBits != MicroOpBits::B64 ||
                (stepOps[2].microOp != MicroOp::Add && stepOps[2].microOp != MicroOp::Subtract) || stepOps[3].hasWideImmediateValue())
                continue;
            const uint64_t stepImm = stepOps[3].valueU64;
            const uint64_t step    = stepOps[2].microOp == MicroOp::Add ? stepImm : 0 - stepImm;
            const uint64_t stride  = step * consumer.scale;
            if (!rangesDisjoint(stride, consumer.width, 0, consumer.width))
                continue;

            // One access after the step rejects the candidate; later accesses
            // cannot restore the required ordering.
            if (std::ranges::any_of(accesses, [&](const Access& access) { return access.index == consumer.index && access.indexPos > stepPos; }) ||
                std::ranges::any_of(addrDefPositions, [&](const uint32_t pos) { return loop.ops[pos][2].reg == consumer.index && pos > stepPos; }))
                continue;

            // The producer: an access of the previous trip to the same element,
            // through the same base and index. A later one is preferred; an
            // earlier one needs the consumer's copy to move before it, so
            // nothing from the producer to the consumer may read or write the
            // consumer's register: every reader of the load still sees it.
            const Access* producer = nullptr;
            for (const Access& candidate : accesses)
            {
                if (candidate.pos == consumer.pos || candidate.base != consumer.base || candidate.index != consumer.index ||
                    candidate.scale != consumer.scale || candidate.bits != consumer.bits || candidate.disp != consumer.disp + stride)
                    continue;
                if (candidate.value.isAnyFloat() != consumer.value.isAnyFloat())
                    continue;
                if (candidate.pos > consumer.pos)
                {
                    producer = &candidate;
                    break;
                }
                if (!producer)
                    producer = &candidate;
            }
            if (!producer)
                continue;
            const bool beforeProducer = producer->pos < consumer.pos;
            if (beforeProducer && !isUntouchedBetween(loop, consumer.value, producer->pos, consumer.pos))
                continue;

            // Every other store of the body runs between the producer of the
            // previous trip and the consumer of this one, at one of the two
            // index values. Each must miss the carried element on both.
            MicroReg consumerRoot;
            uint64_t consumerOffset = 0;
            bool     disjoint       = true;
            for (const Access& store : accesses)
            {
                if (!store.isStore || &store == producer)
                    continue;
                if (store.index != consumer.index || store.scale != consumer.scale)
                {
                    disjoint = false;
                    break;
                }
                uint64_t baseDelta = 0;
                if (store.base != consumer.base)
                {
                    // Equal bases need only displacement checks. Resolve the
                    // consumer's definition chain once, only for another base.
                    MicroReg storeRoot;
                    uint64_t storeOffset = 0;
                    if ((!consumerRoot.isValid() && !resolveRoot(fn, consumerRoot, consumerOffset, consumer.base)) ||
                        !resolveRoot(fn, storeRoot, storeOffset, store.base) || storeRoot != consumerRoot)
                    {
                        disjoint = false;
                        break;
                    }
                    baseDelta = storeOffset - consumerOffset;
                }

                // Relative to the carried element at this trip's index.
                const uint64_t sameTrip     = baseDelta + store.disp - consumer.disp;
                const uint64_t previousTrip = sameTrip - stride;
                if (!rangesDisjoint(sameTrip, store.width, 0, consumer.width) || !rangesDisjoint(previousTrip, store.width, 0, consumer.width))
                {
                    disjoint = false;
                    break;
                }
            }
            if (!disjoint)
                continue;

            out.push_back({.consumer = consumer, .producer = producer->pos, .beforeProducer = beforeProducer});
        }
    }

    struct ConsumerCopy
    {
        MicroInstrRef consumerRef = MicroInstrRef::invalid();
        // The copy goes before this instruction: the consumer or the producer.
        MicroInstrRef insertRef = MicroInstrRef::invalid();
        MicroInstrRef addRef    = MicroInstrRef::invalid();
        MicroReg      dst;
    };

    // One carried register per producer, shared by every load it supplies.
    struct ForwardPlan
    {
        MicroInstrRef             producerRef = MicroInstrRef::invalid();
        MicroReg                  producerValue;
        MicroReg                  base;
        MicroReg                  index;
        uint64_t                  scale = 0;
        uint64_t                  disp  = 0;
        MicroOpBits               bits  = MicroOpBits::Zero;
        std::vector<ConsumerCopy> consumers;
    };

    struct LoopPlan
    {
        MicroInstrRef            labelRef;
        std::vector<ForwardPlan> forwards;
    };

    // The most registers of one class the body holds at once. A register the
    // body reads before writing it is live around the whole loop.
    uint32_t maxLiveRegisters(const Loop& loop, bool isFloat)
    {
        FlatKeyMap<uint32_t> slots;
        std::vector<uint8_t> exposed;
        const auto           slotOf = [&](const MicroReg reg) {
            uint32_t& slot = slots.getOrInsert(reg.packed);
            if (!slot)
            {
                exposed.push_back(0);
                slot = static_cast<uint32_t>(exposed.size());
            }
            return slot - 1;
        };

        // 1 for read before any write, 2 once written.
        for (const MicroInstrUseDef& useDef : loop.useDefs)
        {
            for (const MicroReg use : useDef.uses)
            {
                if (use.isAnyFloat() == isFloat && !exposed[slotOf(use)])
                    exposed[slotOf(use)] = 1;
            }
            for (const MicroReg def : useDef.defs)
            {
                if (def.isAnyFloat() == isFloat && !exposed[slotOf(def)])
                    exposed[slotOf(def)] = 2;
            }
        }

        std::vector<uint8_t> live(exposed.size(), 0);
        uint32_t             count = 0;
        for (size_t slot = 0; slot < exposed.size(); ++slot)
        {
            live[slot] = exposed[slot] == 1;
            count += live[slot];
        }
        uint32_t maxCount = count;
        for (size_t i = loop.useDefs.size(); i > 0; --i)
        {
            const MicroInstrUseDef& useDef = loop.useDefs[i - 1];
            for (const MicroReg def : useDef.defs)
            {
                if (def.isAnyFloat() == isFloat && live[slotOf(def)])
                {
                    live[slotOf(def)] = 0;
                    --count;
                }
            }
            for (const MicroReg use : useDef.uses)
            {
                if (use.isAnyFloat() == isFloat && !live[slotOf(use)])
                {
                    live[slotOf(use)] = 1;
                    ++count;
                }
            }
            maxCount = std::max(maxCount, count);
        }
        return maxCount;
    }

    // A scalar add immediately after the next-element load can use the old
    // carried value directly if nothing has used or changed the consumer yet.
    MicroInstrRef carryAdd(const Loop& loop, const Forward& forward, MicroReg producerValue)
    {
        const Access&  consumer = forward.consumer;
        const uint32_t addPos   = forward.producer + 1;
        if (forward.beforeProducer || !consumer.value.isVirtualFloat() || !producerValue.isVirtualFloat() ||
            (consumer.bits != MicroOpBits::B32 && consumer.bits != MicroOpBits::B64) || addPos >= loop.insts.size())
            return MicroInstrRef::invalid();
        const MicroInstrOpcode producerOp = loop.insts[forward.producer]->op;
        if (producerOp != MicroInstrOpcode::LoadRegMem && producerOp != MicroInstrOpcode::LoadAmcRegMem)
            return MicroInstrRef::invalid();
        if (loop.insts[addPos]->op != MicroInstrOpcode::OpBinaryRegReg)
            return MicroInstrRef::invalid();
        const MicroInstrOperand* addOps = loop.ops[addPos];
        if (addOps[0].reg != consumer.value || addOps[1].reg != producerValue || addOps[2].opBits != consumer.bits || addOps[3].microOp != MicroOp::FloatAdd ||
            !isUntouchedBetween(loop, consumer.value, consumer.pos + 1, addPos))
            return MicroInstrRef::invalid();
        return loop.refs[addPos];
    }

    bool planLoop(LoopPlan& out, FunctionInfo& fn, const Loop& loop)
    {
        std::vector<Forward> forwards;
        findForwards(forwards, fn, loop);
        if (forwards.empty())
            return false;

        // Each carried register stays live around the loop, and a consumer whose
        // copy moves before its producer holds the previous trip's value while
        // the producer loads the next one. Carry only what fits the registers
        // of its class beside what the body already holds: a spilled carried
        // value costs more than the load it replaces.
        const CallConv&       conv         = CallConv::get(fn.context->callConvKind);
        uint32_t              pressure[2]  = {maxLiveRegisters(loop, false), maxLiveRegisters(loop, true)};
        const size_t          registers[2] = {conv.intRegs.size(), conv.floatRegs.size()};
        std::vector<uint32_t> rejected;

        // Everything is read from the body before the first insertion, which
        // may grow the instruction and operand storage.
        out.labelRef = loop.labelRef;
        auto& plans  = out.forwards;
        for (const Forward& forward : forwards)
        {
            const MicroInstrRef producerRef = loop.refs[forward.producer];
            const auto          it          = std::ranges::find_if(plans, [&](const ForwardPlan& plan) { return plan.producerRef == producerRef; });
            ForwardPlan*        plan        = it != plans.end() ? &*it : nullptr;
            if (!plan)
            {
                if (std::ranges::find(rejected, forward.producer) != rejected.end())
                    continue;
                const bool     isFloat  = forward.consumer.value.isAnyFloat();
                const bool     reversed = std::ranges::any_of(forwards, [&](const Forward& other) { return other.producer == forward.producer && other.beforeProducer; });
                const uint32_t cost     = reversed ? 2 : 1;
                if (pressure[isFloat] + cost >= registers[isFloat])
                {
                    rejected.push_back(forward.producer);
                    continue;
                }
                pressure[isFloat] += cost;

                const Access&            consumer     = forward.consumer;
                const MicroInstr&        producerInst = *loop.insts[forward.producer];
                const MicroInstrOperand* producerOps  = loop.ops[forward.producer];
                plan                                  = &plans.emplace_back();
                plan->producerRef                     = producerRef;
                plan->base                            = consumer.base;
                plan->index                           = consumer.index;
                plan->scale                           = consumer.scale;
                plan->disp                            = consumer.disp;
                plan->bits                            = consumer.bits;
                if (producerInst.op == MicroInstrOpcode::LoadAmcMemReg)
                    plan->producerValue = producerOps[2].reg;
                else if (producerInst.op == MicroInstrOpcode::LoadMemReg)
                    plan->producerValue = producerOps[1].reg;
                else
                    plan->producerValue = producerOps[0].reg;
            }

            const MicroInstrRef consumerRef = loop.refs[forward.consumer.pos];
            plan->consumers.push_back({.consumerRef = consumerRef, .insertRef = forward.beforeProducer ? producerRef : consumerRef, .addRef = carryAdd(loop, forward, plan->producerValue), .dst = forward.consumer.value});
        }
        return !plans.empty();
    }

    void applyLoopPlan(MicroPassContext& context, const LoopPlan& plan, uint32_t& nextInt, uint32_t& nextFloat)
    {
        auto& storage  = *context.instructions;
        auto& operands = *context.operands;
        // A load can also supply an earlier load's next-trip value. Keep every
        // producer reference alive until all copies have been inserted.
        for (const ForwardPlan& forward : plan.forwards)
        {
            SWC_ASSERT(nextInt + 1 < MicroReg::K_MAX_INDEX && nextFloat < MicroReg::K_MAX_INDEX);
            const MicroReg carried = forward.producerValue.isAnyFloat() ? MicroReg::virtualFloatReg(nextFloat++) : MicroReg::virtualIntReg(nextInt++);

            // The preheader loads the first trip's element. A scale the memory
            // operand cannot encode goes through an address, which legalization
            // expands.
            std::array<MicroInstrOperand, 8> preload = {};
            preload[1].reg                           = forward.base;
            preload[2].reg                           = forward.index;
            preload[5].valueU64                      = forward.scale;
            preload[6].valueU64                      = forward.disp;
            if (forward.scale == 1 || forward.scale == 2 || forward.scale == 4 || forward.scale == 8)
            {
                preload[0].reg    = carried;
                preload[3].opBits = forward.bits;
                preload[4].opBits = forward.bits;
                storage.insertDerivedBefore(operands, plan.labelRef, MicroInstrOpcode::LoadAmcRegMem, preload);
            }
            else
            {
                const MicroReg address = MicroReg::virtualIntReg(nextInt++);
                preload[0].reg         = address;
                preload[3].opBits      = MicroOpBits::B64;
                preload[4].opBits      = MicroOpBits::B64;
                storage.insertDerivedBefore(operands, plan.labelRef, MicroInstrOpcode::LoadAddrAmcRegMem, preload);
                std::array<MicroInstrOperand, 4> load = {};
                load[0].reg                           = carried;
                load[1].reg                           = address;
                load[2].opBits                        = forward.bits;
                storage.insertDerivedBefore(operands, plan.labelRef, MicroInstrOpcode::LoadRegMem, load);
            }

            MicroInstrRef     updateAfter = forward.producerRef;
            MicroInstrOperand copy[3];
            copy[1].reg    = carried;
            copy[2].opBits = forward.bits;
            if (forward.consumers.size() == 1 && forward.consumers.front().addRef.isValid())
            {
                const ConsumerCopy&              consumer = forward.consumers.front();
                std::array<MicroInstrOperand, 5> addOps   = {};
                addOps[0].reg                             = consumer.dst;
                addOps[1].reg                             = carried;
                addOps[2].reg                             = forward.producerValue;
                addOps[3].opBits                          = forward.bits;
                addOps[4].microOp                         = MicroOp::FloatAdd;
                MicroInstr* add                           = storage.ptr(consumer.addRef);
                add->op                                   = MicroInstrOpcode::OpBinaryRegRegReg;
                add->opsRef                               = operands.append(addOps);
                add->numOperands                          = static_cast<uint8_t>(addOps.size());
                updateAfter                               = consumer.addRef;
            }
            else
            {
                for (const ConsumerCopy& consumer : forward.consumers)
                {
                    copy[0].reg = consumer.dst;
                    storage.insertDerivedBefore(operands, consumer.insertRef, MicroInstrOpcode::LoadRegReg, copy);
                }
            }
            copy[0].reg = carried;
            copy[1].reg = forward.producerValue;
            storage.insertDerivedBefore(operands, storage.findNextInstructionRef(updateAfter), MicroInstrOpcode::LoadRegReg, copy);
        }
        for (const ForwardPlan& forward : plan.forwards)
        {
            for (const ConsumerCopy& consumer : forward.consumers)
                storage.erase(consumer.consumerRef);
        }
    }

    bool forwardRound(MicroPassContext& context)
    {
        FunctionInfo fn;
        fn.context  = &context;
        fn.storage  = context.instructions;
        fn.operands = context.operands;

        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.instructionRef.isValid())
                fn.relocated.insert(relocation.instructionRef.get());
        }

        uint32_t position = 0;
        bool     inEntry  = true;
        for (auto it = fn.storage->view().begin(), end = fn.storage->view().end(); it != end; ++it, ++position)
        {
            const MicroInstr&        inst = *it;
            const MicroInstrOperand* ops  = inst.ops(*fn.operands);
            const MicroInstrDef&     info = MicroInstr::info(inst.op);
            if (inst.op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
            {
                if (inEntry)
                    fn.entryEnd = position;
                inEntry = false;
            }
            uint32_t target = 0;
            if (MicroLabelHelpers::tryGetJumpTargetLabelId(target, inst, ops))
                fn.labelReferences.getOrInsert(target)++;

            // A table dispatch reaches every label it names, and its table's label is read for its
            // address: each counts as a way in, so neither can pass for a loop entered by falling in.
            if (ops && inst.op == MicroInstrOpcode::JumpReg)
            {
                for (uint8_t operandIndex = 1; operandIndex < inst.numOperands; ++operandIndex)
                    fn.labelReferences.getOrInsert(static_cast<uint32_t>(ops[operandIndex].valueU64))++;
            }
            else if (ops && inst.op == MicroInstrOpcode::LoadLabelAddress && inst.numOperands >= 2)
            {
                fn.labelReferences.getOrInsert(static_cast<uint32_t>(ops[1].valueU64))++;
            }

            const MicroInstrUseDef useDef = inst.collectUseDef(*fn.operands, context.encoder);
            for (const MicroReg def : useDef.defs)
            {
                RegDefs& defs = fn.defs.getOrInsert(def.packed);
                defs.count++;
                defs.ref = it.current;
                defs.pos = position;
            }
        }
        if (inEntry)
            fn.entryEnd = position;

        std::vector<LoopPlan> plans;

        // Rotated single-block loops: `label L; body; jcc L`, entered only by
        // falling into the label.
        MicroInstrRef previousRef = MicroInstrRef::invalid();
        for (auto it = fn.storage->view().begin(), end = fn.storage->view().end(); it != end;)
        {
            const MicroInstrRef labelRef = it.current;
            uint32_t            labelId  = 0;
            if (it->op != MicroInstrOpcode::Label || !MicroLabelHelpers::tryGetLabelId(labelId, *it, it->ops(*fn.operands)))
            {
                previousRef = it.current;
                ++it;
                continue;
            }

            // A conditional jump falls through; any other transfer does not.
            const MicroInstr* previous = previousRef.isValid() ? fn.storage->ptr(previousRef) : nullptr;
            bool              fallsIn  = previous != nullptr;
            if (previous && previous->op == MicroInstrOpcode::JumpCond)
                fallsIn = previous->ops(*fn.operands)[0].cpuCond != MicroCond::Unconditional;
            else if (previous && MicroInstr::info(previous->op).flags.has(MicroInstrFlagsE::TerminatorInstruction))
                fallsIn = false;

            Loop loop;
            loop.labelRef = labelRef;
            previousRef   = it.current;
            ++it;
            bool closed = false;
            while (it != end && loop.refs.size() < K_MAX_BODY)
            {
                const MicroInstr&        inst = *it;
                const MicroInstrOperand* ops  = inst.ops(*fn.operands);
                const MicroInstrDef&     info = MicroInstr::info(inst.op);
                if (inst.op == MicroInstrOpcode::Label)
                    break;
                if (info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                {
                    uint32_t target = 0;
                    closed          = MicroLabelHelpers::tryGetJumpTargetLabelId(target, inst, ops) && target == labelId && ops[0].cpuCond != MicroCond::Unconditional;
                    if (closed)
                        loop.latchRef = it.current;
                    break;
                }
                MicroInstrUseDef useDef = inst.collectUseDef(*fn.operands, context.encoder);
                if (useDef.isCall || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    std::ranges::find(useDef.defs, context.encoder->stackPointerReg()) != useDef.defs.end())
                    break;
                loop.refs.push_back(it.current);
                loop.insts.push_back(&inst);
                loop.ops.push_back(ops);
                loop.useDefs.push_back(std::move(useDef));
                previousRef = it.current;
                ++it;
            }

            const uint32_t* labelReferenceCount = fn.labelReferences.find(labelId);
            if (!closed || !fallsIn || !labelReferenceCount || *labelReferenceCount != 1 || loop.refs.empty())
                continue;

            LoopPlan plan;
            if (planLoop(plan, fn, loop))
                plans.push_back(std::move(plan));
        }

        if (plans.empty())
            return false;
        uint32_t nextInt   = 0;
        uint32_t nextFloat = 0;
        MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
        for (const LoopPlan& plan : plans)
            applyLoopPlan(context, plan, nextInt, nextFloat);
        return true;
    }
}

Result MicroLoopLoadForwardPass::run(MicroPassContext& context)
{
    if (!context.builder || !context.instructions || !context.operands || !context.encoder)
        return Result::Continue;
    if (!context.builder->hasLabelReferences())
        return Result::Continue;
    if (!context.builder->controlFlowGraph().hasLoop())
        return Result::Continue;

    if (forwardRound(context))
    {
        MicroPassHelpers::invalidateCfgAndSsa(context);
        context.passChanged = true;
    }
    return Result::Continue;
}

SWC_END_NAMESPACE();

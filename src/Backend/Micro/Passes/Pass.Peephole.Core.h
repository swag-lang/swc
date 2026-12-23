#pragma once
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/SmallVector.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

class MicroOperandStorage;

// The machinery every peephole pass shares: a rewrite record and queue collected while scanning,
// and a dispatch table that maps an opcode to the patterns worth trying on it. Each pass adds
// only the extra state it needs to its action or context.
namespace MicroPeephole
{
    // Most pass runs claim no instructions or carry no relocations. An empty flat
    // set owns no table, and a filled one is a single allocation. A worker keeps these
    // sets between functions, so clearing one resets only the slots its last fill used.
    class LazyU32Set
    {
    public:
        bool empty() const { return values_.empty(); }
        bool contains(uint32_t value) const { return values_.contains(value); }
        void clear() { values_.clear(); }

        void reserve(size_t count)
        {
            if (count)
                values_.reserve(count);
        }

        void insert(uint32_t value) { values_.insert(value); }

    private:
        TrackedClearFlatKeySet values_;
    };

    struct Action
    {
        // Indexed address forms carry eight operands.
        static constexpr uint8_t K_MAX_OPS = 8;

        MicroInstrRef     ref            = MicroInstrRef::invalid();
        MicroInstrOpcode  newOp          = MicroInstrOpcode::Nop;
        uint8_t           numOps         = 0;
        MicroInstrOperand ops[K_MAX_OPS] = {};
        bool              erase          = false;
        bool              allocOps       = false;
    };

    // An instruction with its reference and operands. The last two are null past either end of
    // the function.
    struct InstrView
    {
        MicroInstrRef            ref;
        const MicroInstr*        inst = nullptr;
        const MicroInstrOperand* ops  = nullptr;
    };

    // Collected rewrites and the instructions already spoken for. A pass derives its Context
    // from this and adds whatever else its patterns read.
    template<typename ACTION>
    struct RewriteQueue
    {
        MicroStorage*        storage  = nullptr;
        MicroOperandStorage* operands = nullptr;
        LazyU32Set           claimed;
        SmallVector<ACTION>  actions;

        bool isClaimed(MicroInstrRef ref) const { return claimed.contains(ref.get()); }

        // Reserves every instruction a rewrite touches or relies on, or none of them when one is
        // already spoken for. An invalid reference names an optional instruction the rewrite did
        // not meet, such as a copy on the way to a definition.
        bool claimAll(std::span<const MicroInstrRef> refs)
        {
            for (const MicroInstrRef ref : refs)
            {
                if (isClaimed(ref))
                    return false;
            }

            for (const MicroInstrRef ref : refs)
            {
                if (ref.isValid())
                    claimed.insert(ref.get());
            }
            return true;
        }

        bool claimAll(std::initializer_list<MicroInstrRef> refs) { return claimAll(std::span{refs.begin(), refs.size()}); }

        void emitErase(MicroInstrRef ref)
        {
            ACTION& action = actions.emplace_back();
            action.ref     = ref;
            action.erase   = true;
        }

        void emitRewrite(MicroInstrRef ref, MicroInstrOpcode newOp, std::span<const MicroInstrOperand> newOps, bool allocNewBlock = false)
        {
            SWC_ASSERT(newOps.size() <= ACTION::K_MAX_OPS);

            ACTION& action  = actions.emplace_back();
            action.ref      = ref;
            action.newOp    = newOp;
            action.numOps   = static_cast<uint8_t>(newOps.size());
            action.allocOps = allocNewBlock;
            for (size_t idx = 0; idx < newOps.size(); ++idx)
                action.ops[idx] = newOps[idx];
        }

        const MicroInstr* instruction(MicroInstrRef ref) const
        {
            SWC_ASSERT(storage != nullptr);
            return storage->ptr(ref);
        }

        const MicroInstrOperand* operandsFor(MicroInstrRef ref) const
        {
            SWC_ASSERT(operands != nullptr);
            const MicroInstr* inst = instruction(ref);
            return inst ? inst->ops(*operands) : nullptr;
        }

        MicroInstrRef nextRef(MicroInstrRef ref) const
        {
            SWC_ASSERT(storage != nullptr);
            return storage->findNextInstructionRef(ref);
        }

        MicroInstrRef previousRef(MicroInstrRef ref) const
        {
            SWC_ASSERT(storage != nullptr);
            return storage->findPreviousInstructionRef(ref);
        }

        InstrView view(MicroInstrRef ref) const
        {
            SWC_ASSERT(operands != nullptr);
            const MicroInstr* inst = instruction(ref);
            return {.ref = ref, .inst = inst, .ops = inst ? inst->ops(*operands) : nullptr};
        }

        InstrView nextView(MicroInstrRef ref) const { return view(nextRef(ref)); }
        InstrView previousView(MicroInstrRef ref) const { return view(previousRef(ref)); }
    };

    // Applies one queued rewrite. Operands are patched in place when the new count fits the
    // existing block; allocOps forces a fresh block instead.
    template<typename CTX, typename ACTION>
    void applyAction(const CTX& ctx, const ACTION& action)
    {
        SWC_ASSERT(ctx.storage != nullptr);
        SWC_ASSERT(ctx.operands != nullptr);

        if (action.erase)
        {
            ctx.storage->erase(action.ref);
            return;
        }

        MicroInstr* inst = ctx.storage->ptr(action.ref);
        SWC_ASSERT(inst != nullptr);

        if (action.allocOps || action.numOps > inst->numOperands)
        {
            inst->opsRef = ctx.operands->append(std::span(action.ops, action.numOps));
        }
        else if (action.numOps)
        {
            MicroInstrOperand* existingOps = inst->ops(*ctx.operands);
            SWC_ASSERT(existingOps != nullptr);
            for (uint8_t idx = 0; idx < action.numOps; ++idx)
                existingOps[idx] = action.ops[idx];
        }

        inst->op          = action.newOp;
        inst->numOperands = action.numOps;
    }

    // Patterns indexed by the opcode they fire on, so a scan only tries what can match.
    template<typename PATTERN_FN>
    struct PatternRegistry
    {
        static constexpr size_t K_OPCODE_COUNT = MICRO_INSTR_OPCODE_INFOS.size();

        std::array<SmallVector<PATTERN_FN, 2>, K_OPCODE_COUNT> byOpcode;

        void                        add(MicroInstrOpcode op, PATTERN_FN fn) { byOpcode[static_cast<size_t>(op)].push_back(fn); }
        std::span<const PATTERN_FN> patternsFor(MicroInstrOpcode op) const { return byOpcode[static_cast<size_t>(op)].span(); }
    };

    // Offers an instruction to its patterns until one rewrites it. A pattern only ever sees an
    // opcode it registered for, with the operands that opcode has, that no earlier rewrite claimed.
    template<typename CTX, typename PATTERN_REGISTRY>
    void tryPatterns(CTX& ctx, const PATTERN_REGISTRY& registry, MicroInstrRef ref, const MicroInstr& inst)
    {
        for (const auto pattern : registry.patternsFor(inst.op))
        {
            SWC_ASSERT(inst.numOperands != 0 || inst.op == MicroInstrOpcode::Nop);
            if (ctx.isClaimed(ref) || pattern(ctx, ref, inst))
                return;
        }
    }

    template<typename CTX, typename PATTERN_REGISTRY, typename AFTER_INSTRUCTION>
    void runPerInstructionPatterns(CTX& ctx, const PATTERN_REGISTRY& registry, AFTER_INSTRUCTION afterInstruction)
    {
        const auto view  = ctx.storage->view();
        const auto endIt = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            tryPatterns(ctx, registry, it.current, *it);
            afterInstruction();
        }
    }
}

SWC_END_NAMESPACE();

#include "pch.h"
#include "Backend/Micro/Passes/Pass.WebRename.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    struct MemoryLocation
    {
        MicroReg base;
        uint64_t offset;

        bool operator==(const MemoryLocation&) const = default;
    };

    struct MemoryLocationHash
    {
        size_t operator()(const MemoryLocation& location) const
        {
            return std::hash<MicroReg>{}(location.base) ^ (std::hash<uint64_t>{}(location.offset) << 1);
        }
    };

    struct Webs
    {
        std::vector<uint32_t> parents;

        uint32_t root(uint32_t value)
        {
            while (parents[value] != value)
            {
                parents[value] = parents[parents[value]];
                value          = parents[value];
            }
            return value;
        }

        void merge(uint32_t a, uint32_t b)
        {
            a = root(a);
            b = root(b);
            if (a != b)
                parents[b] = a;
        }
    };

    // A scalar floating definition replaces its whole lane. Other widths and
    // vector operations need an upper-lane contract before their webs can split.
    bool hasScalarDoubleWidth(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::OpBinaryRegMem:
                return ops[2].opBits == MicroOpBits::B64;
            case MicroInstrOpcode::OpBinaryRegRegReg:
                return ops[3].opBits == MicroOpBits::B64;
            default:
                return false;
        }
    }

    bool endsForwardingRegion(MicroInstrOpcode op)
    {
        const auto flags = MicroInstr::info(op).flags;
        return op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction);
    }

    std::optional<MemoryLocation> doubleStoreLocation(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::LoadMemReg || ops[2].opBits != MicroOpBits::B64 || !ops[1].reg.isVirtualFloat())
            return std::nullopt;
        return MemoryLocation{ops[0].reg, ops[3].valueU64};
    }

    std::optional<MemoryLocation> doubleLoadLocation(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if ((inst.op != MicroInstrOpcode::LoadRegMem && inst.op != MicroInstrOpcode::OpBinaryRegMem) || ops[2].opBits != MicroOpBits::B64)
            return std::nullopt;
        return MemoryLocation{ops[1].reg, ops[inst.op == MicroInstrOpcode::LoadRegMem ? 3 : 4].valueU64};
    }

    // A syntactic match only makes the SSA lookup worthwhile. The pass still
    // checks the reaching definitions before renaming a register.
    bool mayForwardStoredDouble(const MicroPassContext& context)
    {
        std::unordered_set<MemoryLocation, MemoryLocationHash> stores;
        for (const MicroInstr& inst : context.instructions->view())
        {
            if (endsForwardingRegion(inst.op))
            {
                stores.clear();
                continue;
            }

            const auto* ops = inst.ops(*context.operands);
            if (const auto store = doubleStoreLocation(inst, ops))
                stores.insert(*store);
            else if (!stores.empty())
            {
                const auto load = doubleLoadLocation(inst, ops);
                if (load && stores.contains(*load))
                    return true;
            }
        }
        return false;
    }
}

Result MicroWebRenamePass::run(MicroPassContext& context)
{
    if (!context.builder || !context.instructions || !context.operands)
        return Result::Continue;
    if (context.instructions->count() == 0)
        return Result::Continue;

    if (!mayForwardStoredDouble(context))
        return Result::Continue;

    std::optional<MicroSsaState> local;
    MicroSsaState&               scratch = context.ssaState ? *context.ssaState : local.emplace();
    const auto*                  ssa     = MicroSsaState::ensureFor(context, scratch);
    if (!ssa)
        return Result::Continue;

    // Split names only when their reuse hides a stored value from a later
    // load of the same location. Splitting every arithmetic temporary can
    // lengthen unrelated live ranges without exposing memory forwarding.
    struct StoredValue
    {
        MicroReg source;
        uint32_t value;
    };
    std::unordered_map<MemoryLocation, StoredValue, MemoryLocationHash> storedValues;
    // Keyed by the packed register; only looked up.
    FlatKeySet candidates;
    for (auto it = context.instructions->view().begin(); it != context.instructions->view().end(); ++it)
    {
        if (endsForwardingRegion(it->op))
        {
            storedValues.clear();
            continue;
        }
        const auto* ops = it->ops(*context.operands);
        if (const auto store = doubleStoreLocation(*it, ops))
        {
            const uint32_t valueId = ssa->reachingValueId(ops[1].reg, it.current);
            if (valueId != MicroSsaState::K_INVALID_VALUE)
                storedValues.insert_or_assign(*store, StoredValue{ops[1].reg, valueId});
        }
        else if (const auto load = doubleLoadLocation(*it, ops))
        {
            const auto stored = storedValues.find(*load);
            if (stored != storedValues.end() && ssa->reachingValueId(stored->second.source, it.current) != stored->second.value)
                candidates.insert(stored->second.source.packed);
        }
    }
    if (candidates.empty())
        return Result::Continue;

    const auto values = ssa->values();
    Webs       webs;
    webs.parents.resize(values.size());
    std::iota(webs.parents.begin(), webs.parents.end(), 0u);
    // Registers by packed form; only asked about.
    FlatKeySet excluded;
    for (const auto& phi : ssa->phis())
    {
        // A web only connects versions of its own register. Other registers
        // cannot affect the names of the stored-value candidates.
        if (!phi.reg.isVirtualFloat() || !candidates.contains(phi.reg.packed) || !ssa->transitiveInstructionUseCount(phi.resultValueId, 1))
            continue;
        for (const uint32_t incoming : phi.incomingValueIds)
        {
            if (incoming == MicroSsaState::K_INVALID_VALUE)
                excluded.insert(phi.reg.packed);
            else
                webs.merge(phi.resultValueId, incoming);
        }
    }

    for (auto it = context.instructions->view().begin(); it != context.instructions->view().end(); ++it)
    {
        const auto* ops = it->ops(*context.operands);
        if (!ops)
            continue;
        const auto modes = MicroInstr::info(it->op).resolvedRegModes(ops);
        for (size_t operand = 0; operand < modes.size(); ++operand)
        {
            if (modes[operand] == MicroInstrRegMode::None || !ops[operand].reg.isVirtualFloat() || !candidates.contains(ops[operand].reg.packed))
                continue;
            const MicroReg reg = ops[operand].reg;
            if (!hasScalarDoubleWidth(*it, ops))
            {
                excluded.insert(reg.packed);
                continue;
            }
            if (context.builder->virtualRegForbiddenPhysRegs().contains(reg) || context.builder->shouldPreserveVirtualCopy(reg))
            {
                excluded.insert(reg.packed);
                continue;
            }
            uint32_t inputValue = MicroSsaState::K_INVALID_VALUE;
            if (modes[operand] == MicroInstrRegMode::Use || modes[operand] == MicroInstrRegMode::UseDef)
            {
                inputValue = ssa->reachingValueId(reg, it.current);
                if (inputValue == MicroSsaState::K_INVALID_VALUE)
                    excluded.insert(reg.packed);
            }
            if (modes[operand] == MicroInstrRegMode::Def || modes[operand] == MicroInstrRegMode::UseDef)
            {
                uint32_t definition;
                if (!ssa->defValue(reg, it.current, definition))
                {
                    excluded.insert(reg.packed);
                    continue;
                }
                if (modes[operand] == MicroInstrRegMode::UseDef && inputValue != MicroSsaState::K_INVALID_VALUE)
                    webs.merge(definition, inputValue);
            }
        }
    }

    uint32_t nextFloat = 0;
    // Registers by packed form, and the name of each web by its root value; only looked up.
    FlatKeySet           namedRegs;
    FlatKeyMap<MicroReg> names;
    for (uint32_t id = 0; id < values.size(); ++id)
    {
        const auto& value = values[id];
        if (!candidates.contains(value.reg.packed) || excluded.contains(value.reg.packed) || value.isPhi())
            continue;
        const uint32_t web = webs.root(id);
        if (names.find(web))
            continue;
        MicroReg& name = names.getOrInsert(web);
        name           = value.reg;
        if (!namedRegs.insert(value.reg.packed))
        {
            if (!nextFloat)
                nextFloat = MicroPassHelpers::computeNextVirtualFloatRegIndex(context);
            if (nextFloat >= MicroReg::K_MAX_INDEX)
                return Result::Continue;
            name = MicroReg::virtualFloatReg(nextFloat++);
        }
    }

    // With one web per candidate, every name is still the original register.
    if (!nextFloat)
        return Result::Continue;

    struct Rewrite
    {
        MicroInstrOperand* operand;
        MicroReg           reg;
    };
    std::vector<Rewrite> rewrites;
    for (auto it = context.instructions->view().begin(); it != context.instructions->view().end(); ++it)
    {
        auto* ops = it->ops(*context.operands);
        if (!ops)
            continue;
        const auto modes = MicroInstr::info(it->op).resolvedRegModes(ops);
        for (size_t operand = 0; operand < modes.size(); ++operand)
        {
            if (modes[operand] == MicroInstrRegMode::None)
                continue;
            const MicroReg reg = ops[operand].reg;
            if (!candidates.contains(reg.packed) || excluded.contains(reg.packed))
                continue;
            uint32_t id = MicroSsaState::K_INVALID_VALUE;
            if (modes[operand] == MicroInstrRegMode::Def || modes[operand] == MicroInstrRegMode::UseDef)
                ssa->defValue(reg, it.current, id);
            else
                id = ssa->reachingValueId(reg, it.current);
            if (id == MicroSsaState::K_INVALID_VALUE)
                continue;
            const MicroReg* name = names.find(webs.root(id));
            if (name && *name != reg)
                rewrites.push_back({&ops[operand], *name});
        }
    }
    for (const auto& rewrite : rewrites)
        rewrite.operand->reg = rewrite.reg;
    context.passChanged = !rewrites.empty();
    return Result::Continue;
}

SWC_END_NAMESPACE();

#include "pch.h"
#include "Backend/Micro/Passes/Pass.WebRename.h"
#include "Backend/ABI/CallConv.h"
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

    // `dst op= src` with a commutative scalar double operation and another register as `src`:
    // instruction combining reads a load into `dst` as the memory operand of `dst = src op [m]`.
    bool foldsLoadIntoReader(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg loaded)
    {
        if (inst.op != MicroInstrOpcode::OpBinaryRegReg || ops[0].reg != loaded || ops[1].reg == loaded || !ops[1].reg.isVirtualFloat())
            return false;
        if (ops[2].opBits != MicroOpBits::B64)
            return false;
        return ops[3].microOp == MicroOp::FloatAdd || ops[3].microOp == MicroOp::FloatMultiply;
    }

    // Keep repeated scalar loads out of destructive floating webs. Integer
    // registers hold the unchanged bits without extending XMM interference;
    // value numbering can then share the load before the scalar copies. Only
    // a straight line without stores or address changes supplies candidates.
    // A location whose every load feeds a commutative update stays as it is: each
    // load becomes a memory operand, where the integer copy would cost one
    // general-to-vector move per reader.
    // Also tells whether the function names a virtual float register at all: the renaming that
    // follows only ever splits float webs, so a function without one is left as it is.
    bool preserveRepeatedLoads(MicroPassContext& context, bool& outHasVirtualFloat)
    {
        auto& storage  = *context.instructions;
        auto& operands = *context.operands;
        // Membership only, so their order is never read; keyed by the packed register.
        FlatKeySet destructive;
        FlatKeySet excluded;
        outHasVirtualFloat = false;
        for (const MicroInstr& inst : storage.view())
        {
            const auto* ops = inst.ops(operands);
            if (!ops)
                continue;
            const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if (modes[i] == MicroInstrRegMode::None)
                    continue;
                const MicroReg reg = ops[i].reg;
                if (!reg.isVirtualFloat())
                    continue;
                outHasVirtualFloat = true;
                if (!hasScalarDoubleWidth(inst, ops) || context.builder->virtualRegForbiddenPhysRegs().contains(reg) ||
                    context.builder->shouldPreserveVirtualCopy(reg))
                    excluded.insert(reg.packed);
                if (modes[i] == MicroInstrRegMode::UseDef)
                    destructive.insert(reg.packed);
            }
        }
        if (destructive.empty())
            return false;

        // Value numbering deliberately leaves frame reads to mem-to-reg.
        // Preserving them here would create single-use integer copies that
        // instruction combining removes, only to recreate them next sweep.
        struct LoadCandidate
        {
            MicroInstrRef ref;
            size_t        firstOfLocation;
            bool          repeatedLocation;
            bool          foldsIntoReader;
        };

        std::optional<FlatKeySet>                                      frameDerived;
        std::unordered_map<MemoryLocation, size_t, MemoryLocationHash> firstLoadByLocation;
        std::vector<LoadCandidate>                                     loads;
        std::vector<MicroInstrRef>                                     preserve;
        // Loaded registers whose first reader is still ahead, with their candidate index.
        std::vector<std::pair<MicroReg, size_t>> pendingReaders;
        const auto                               flush = [&] {
            for (const LoadCandidate& load : loads)
                if (!load.foldsIntoReader)
                    loads[load.firstOfLocation].foldsIntoReader = false;
            for (const LoadCandidate& load : loads)
                if (load.repeatedLocation && !loads[load.firstOfLocation].foldsIntoReader)
                    preserve.push_back(load.ref);
            loads.clear();
            pendingReaders.clear();
            firstLoadByLocation.clear();
        };
        for (auto it = storage.view().begin(); it != storage.view().end(); ++it)
        {
            const auto& info = MicroInstr::info(it->op);
            const auto* ops  = it->ops(operands);
            if (it->op == MicroInstrOpcode::Label || it->op == MicroInstrOpcode::LoadVolatileRegMem || info.flags.has(MicroInstrFlagsE::WritesMemory) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
            {
                flush();
                continue;
            }
            const auto modes = info.resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if ((modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef) && ops[i].reg.isAnyInt())
                {
                    flush();
                    break;
                }
            }
            for (size_t pending = 0; pending < pendingReaders.size();)
            {
                const auto [loaded, index] = pendingReaders[pending];
                bool touched               = false;
                for (size_t i = 0; i < modes.size(); ++i)
                    touched |= modes[i] != MicroInstrRegMode::None && ops[i].reg == loaded;
                if (!touched)
                {
                    ++pending;
                    continue;
                }
                loads[index].foldsIntoReader = foldsLoadIntoReader(*it, ops, loaded);
                pendingReaders[pending]      = pendingReaders.back();
                pendingReaders.pop_back();
            }
            if (it->op == MicroInstrOpcode::LoadRegMem && ops[2].opBits == MicroOpBits::B64 &&
                ops[0].reg.isVirtualFloat() && ops[1].reg.isVirtualInt() &&
                destructive.contains(ops[0].reg.packed) && !excluded.contains(ops[0].reg.packed))
            {
                if (!frameDerived)
                    MicroPassHelpers::collectFrameDerivedRegs(frameDerived.emplace(), storage, operands, CallConv::get(context.callConvKind).stackPointer);
                if (!frameDerived->contains(ops[1].reg.packed))
                {
                    const MemoryLocation location{.base = ops[1].reg, .offset = ops[3].valueU64};
                    const auto [first, inserted] = firstLoadByLocation.try_emplace(location, loads.size());
                    const bool repeated          = !inserted;
                    if (repeated)
                        loads[first->second].repeatedLocation = true;
                    pendingReaders.emplace_back(ops[0].reg, loads.size());
                    loads.push_back(LoadCandidate{.ref = it.current, .firstOfLocation = first->second, .repeatedLocation = repeated, .foldsIntoReader = false});
                }
            }
        }
        flush();
        if (preserve.empty())
            return false;
        uint32_t nextInt = MicroPassHelpers::computeNextVirtualIntRegIndex(context);
        if (preserve.size() >= MicroReg::K_MAX_INDEX - nextInt)
            return false;
        for (const auto ref : preserve)
        {
            auto*          ops      = storage.ptr(ref)->ops(operands);
            const MicroReg original = ops[0].reg;
            const MicroReg cached   = MicroReg::virtualIntReg(nextInt++);
            ops[0].reg              = cached;
            MicroInstrOperand copy[3];
            copy[0].reg    = original;
            copy[1].reg    = cached;
            copy[2].opBits = MicroOpBits::B64;
            storage.insertDerivedBefore(operands, storage.findNextInstructionRef(ref), MicroInstrOpcode::LoadRegReg, copy);
        }
        return true;
    }
}

Result MicroWebRenamePass::run(MicroPassContext& context)
{
    if (!context.builder || !context.instructions || !context.operands)
        return Result::Continue;
    if (context.instructions->count() == 0)
        return Result::Continue;

    bool hasVirtualFloat = false;
    if (preserveRepeatedLoads(context, hasVirtualFloat))
    {
        context.passChanged = true;
        return Result::Continue;
    }

    // A candidate is the stored source of a float store, so without a virtual float register
    // there is none: the SSA state and the scan below would find nothing.
    if (!hasVirtualFloat)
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
        const auto flags = MicroInstr::info(it->op).flags;
        if (it->op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
        {
            storedValues.clear();
            continue;
        }
        const auto* ops = it->ops(*context.operands);
        if (it->op == MicroInstrOpcode::LoadMemReg && ops[2].opBits == MicroOpBits::B64 && ops[1].reg.isVirtualFloat())
        {
            const uint32_t valueId = ssa->reachingValueId(ops[1].reg, it.current);
            if (valueId != MicroSsaState::K_INVALID_VALUE)
                storedValues.insert_or_assign({ops[0].reg, ops[3].valueU64}, StoredValue{ops[1].reg, valueId});
        }
        else if ((it->op == MicroInstrOpcode::LoadRegMem || it->op == MicroInstrOpcode::OpBinaryRegMem) && ops[2].opBits == MicroOpBits::B64)
        {
            const uint64_t offset = ops[it->op == MicroInstrOpcode::LoadRegMem ? 3 : 4].valueU64;
            const auto     stored = storedValues.find({ops[1].reg, offset});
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

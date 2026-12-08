#include "pch.h"
#include "Backend/Sanitizer/Sanitizer.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Sanitizer/SanitizerCheck.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    SanitizerLocation globalKeyLocation(std::string_view key)
    {
        constexpr uint64_t SEED_HIGH = 0x7d1b3a5e9c2f4608ULL;
        constexpr uint64_t SEED_LOW  = 0xb47c2d1980e6f35aULL;
        const uint32_t     high      = Math::hash(key, SEED_HIGH);
        const uint32_t     low       = Math::hash(key, SEED_LOW);
        return {.basePacked = UINT32_MAX, .slot = low, .offset = high};
    }

    bool isGlobalStorageLocation(const SanitizerLocation& location)
    {
        return location.basePacked == UINT32_MAX ||
               location.basePacked == static_cast<uint32_t>(MicroRelocation::Kind::GlobalInitAddress) ||
               location.basePacked == static_cast<uint32_t>(MicroRelocation::Kind::GlobalZeroAddress);
    }

    // Sanitizer joins intersect these must-facts. An empty incoming map clears all facts without
    // a lookup for every key already stored in the destination.
    template<typename TMap>
    bool clearOnEmptyIntersection(TMap& into, const TMap& from, bool& changed)
    {
        if (!from.empty())
            return false;

        changed |= !into.empty();
        into.clear();
        return true;
    }

    // Keeps the keys both maps hold; a location the two disagree on becomes unknown.
    template<typename TMap>
    void intersectSourceLocations(TMap& into, const TMap& from, bool& changed)
    {
        for (auto it = into.begin(); it != into.end();)
        {
            const auto fromIt = from.find(it->first);
            if (fromIt == from.end())
            {
                it      = into.erase(it);
                changed = true;
            }
            else
            {
                if (it->second.isValid() && (it->second.srcViewRef != fromIt->second.srcViewRef || it->second.tokRef != fromIt->second.tokRef))
                {
                    it->second = {};
                    changed    = true;
                }
                ++it;
            }
        }
    }

    // Keeps every location present on any incoming path. A disagreement loses only
    // the note origin; the warning still points at the possible use.
    template<typename TMap>
    void unionSourceLocations(TMap& into, const TMap& from, bool& changed)
    {
        for (const auto& [key, source] : from)
        {
            const auto found = into.find(key);
            if (found == into.end())
            {
                into.insertOrAssign(key, source);
                changed = true;
            }
            else if (found->second.isValid() && source.isValid() &&
                     (found->second.srcViewRef != source.srcViewRef || found->second.tokRef != source.tokRef))
            {
                found->second = {};
                changed       = true;
            }
        }
    }

    uint8_t sanitizerCheckInterests(const MicroInstr& inst, const MicroInstrDef& def)
    {
        if (inst.compilerSafetyCall)
            return 0;
        uint8_t result = 0;
        if (inst.op == MicroInstrOpcode::SanityIntDivision || inst.op == MicroInstrOpcode::OpBinaryRegImm || inst.op == MicroInstrOpcode::OpBinaryRegReg)
            result |= static_cast<uint8_t>(SanitizerCheckInterest::Binary);
        if (def.flags.has(MicroInstrFlagsE::IsCallInstruction) || inst.op == MicroInstrOpcode::SanityRelease)
            result |= static_cast<uint8_t>(SanitizerCheckInterest::Call);
        if (inst.op == MicroInstrOpcode::Ret)
            result |= static_cast<uint8_t>(SanitizerCheckInterest::Return);

        uint8_t baseOperandIndex = 0;
        if (MicroPassHelpers::dereferenceBaseOperandIndex(baseOperandIndex, inst.op, def))
            result |= static_cast<uint8_t>(SanitizerCheckInterest::Dereference) | static_cast<uint8_t>(SanitizerCheckInterest::MovedStorage);

        return result;
    }
}

Sanitizer::Sanitizer(MicroPassContext& context) :
    context_(context),
    stackBaseReg_(context.debugStackBaseVirtualReg)
{
    // Extents of the declared variables in the frame, for the bound check. Sorted so
    // lookups can bisect. Locals carry their slot in offset()/codeGenLocalSize()
    // (assignLocalStackSlot); by-value parameters spilled to a debug home use the
    // debugStackSlot pair (only set when debug info is on).
    if (context.sanitizerFunction)
    {
        for (const SymbolVariable* symVar : context.sanitizerFunction->localVariables())
        {
            if (symVar && symVar->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) && symVar->codeGenLocalSize())
                localSlots_.push_back({.start = static_cast<int64_t>(symVar->offset()), .size = symVar->codeGenLocalSize(), .sym = symVar});
        }

        for (const SymbolVariable* symVar : context.sanitizerFunction->parameters())
        {
            if (symVar && symVar->debugStackSlotSize())
                localSlots_.push_back({.start = static_cast<int64_t>(symVar->debugStackSlotOffset()), .size = symVar->debugStackSlotSize(), .sym = symVar});
        }

        std::ranges::sort(localSlots_, [](const LocalSlotExtent& a, const LocalSlotExtent& b) { return a.start < b.start; });
    }
}

const Sanitizer::LocalSlotExtent* Sanitizer::findLocalSlot(const int64_t offset) const
{
    auto it = std::ranges::upper_bound(localSlots_, offset, {}, [](const LocalSlotExtent& e) { return e.start; });
    if (it == localSlots_.begin())
        return nullptr;
    --it;
    return offset < it->start + static_cast<int64_t>(it->size) ? &*it : nullptr;
}

bool Sanitizer::findLocalSlotExtents(int64_t offset, int64_t& outStart, uint64_t& outSize) const
{
    const LocalSlotExtent* slot = findLocalSlot(offset);
    if (!slot)
        return false;

    outStart = slot->start;
    outSize  = slot->size;
    return true;
}

const TypeInfo* Sanitizer::declaredPointerType(TypeRef typeRef, uint64_t offset) const
{
    while (typeRef.isValid())
    {
        const TypeInfo& type = ctx().typeMgr().unwrapAliasEnumTypeOrSelf(ctx(), typeRef);
        if (type.isStruct())
        {
            const SymbolStruct& structure = type.payloadSymStruct();
            if (structure.isUnion())
                return nullptr;

            const SymbolVariable* selected = nullptr;
            for (const SymbolVariable* field : structure.fields())
            {
                const uint64_t fieldSize = field->type(ctx()).sizeOf(ctx());
                if (!fieldSize)
                    continue;
                if (offset < field->offset())
                {
                    if (field->offset() - offset < sizeof(uint64_t))
                        return nullptr;
                    continue;
                }
                if (offset - field->offset() >= fieldSize)
                    continue;
                // Overlapping fields cannot identify the active storage type.
                if (selected || fieldSize - (offset - field->offset()) < sizeof(uint64_t) || field->hasExtraFlag(SymbolVariableFlagsE::LateInit))
                    return nullptr;
                selected = field;
            }
            if (!selected)
                return nullptr;
            offset -= selected->offset();
            typeRef = selected->typeRef();
            continue;
        }
        if (type.isArray())
        {
            const TypeInfo& element     = ctx().typeMgr().get(type.payloadArrayElemTypeRef());
            const uint64_t  elementSize = element.sizeOf(ctx());
            if (!elementSize || offset >= type.sizeOf(ctx()))
                return nullptr;
            offset %= elementSize;
            typeRef = element.typeRef();
            continue;
        }
        return offset == 0 && type.isPointerOrReference() ? &type : nullptr;
    }
    return nullptr;
}

const TypeInfo* Sanitizer::stackSlotPointerType(const int64_t slot) const
{
    const LocalSlotExtent* extent = findLocalSlot(slot);
    if (!extent || !extent->sym || extent->sym->hasExtraFlag(SymbolVariableFlagsE::LateInit))
        return nullptr;
    return declaredPointerType(extent->sym->typeRef(), static_cast<uint64_t>(slot - extent->start));
}

bool Sanitizer::hasSingleDefinition(const MicroReg reg) const
{
    const uint8_t* count = definitionCounts_.find(reg.packed);
    return count && *count == 1;
}

bool Sanitizer::frameObjectReachable(const SanitizerState& state, const int64_t slot) const
{
    // A compiler temporary has no extent to bound, so nothing says which writes land in
    // it: only the storage of a declared variable can be proven out of reach.
    const LocalSlotExtent* extent = findLocalSlot(slot);
    return !extent || state.escapedFrameObjects.find(extent->start);
}

void Sanitizer::markFrameObjectEscaped(SanitizerState& state, const SanitizerValue& value) const
{
    if (!value.isStackAddr())
        return;

    // An address inside a compiler temporary marks nothing: a temporary never overlaps a
    // declared variable, so a write staying inside the object it was formed from cannot
    // reach one.
    const int64_t          offset = value.hasStackOrigin() ? value.stackOrigin : value.stackOffset;
    const LocalSlotExtent* extent = findLocalSlot(offset);
    if (extent)
        state.escapedFrameObjects.getOrInsert(extent->start) = 1;
}

void Sanitizer::markEscapesFromValueOperands(SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const
{
    if (!ops)
        return;

    uint8_t    baseIndex = 0;
    const bool hasBase   = MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst.op, def);
    const auto modes     = def.resolvedRegModes(ops);
    const auto regCount  = std::min(static_cast<size_t>(inst.numOperands), modes.size());

    for (size_t r = 0; r < regCount; r++)
    {
        // Reading an address to access what it points at leaves it where it was; every
        // other read hands it to something the engine stops following.
        if (modes[r] == MicroInstrRegMode::None || (hasBase && r == baseIndex))
            continue;
        markFrameObjectEscaped(state, getReg(state, ops[r].reg));
        markFrameObjectEscaped(state, getUpperReg(state, ops[r].reg));
    }
}

void Sanitizer::markEscapesFromCallArguments(SmallVector<int64_t>& outReceived, SanitizerState& state, const CallConvKind callConvKind) const
{
    // A call's arguments are set up in registers the instruction does not name, so an
    // address reaches a callee through one of the convention's argument registers or
    // through a stack argument - and a stack argument is a store, already accounted for.
    // Scanning only those keeps the addresses the codegen materializes to reach a local,
    // and drops the moment they are used, out of the escape set.
    const CallConv& callConv = CallConv::get(callConvKind);
    for (const MicroReg reg : callConv.intArgRegs)
    {
        const SanitizerValue value = getReg(state, reg);
        if (!value.isStackAddr())
            continue;
        const int64_t          offset = value.hasStackOrigin() ? value.stackOrigin : value.stackOffset;
        const LocalSlotExtent* extent = findLocalSlot(offset);
        if (extent)
            outReceived.push_back(extent->start);
        markFrameObjectEscaped(state, value);
    }
}

namespace
{
    // The instructions that only inform this analysis. None of them is read once it has
    // run, and each would otherwise keep an address or a register alive: a moved-from
    // marker reads its slot, which kept relocated locals in memory.
    bool isAnalysisMarker(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::SanityRelease || op == MicroInstrOpcode::SanityIntDivision || op == MicroInstrOpcode::SanityInvalidate;
    }
}

bool Sanitizer::run(std::span<SanitizerCheck* const> checks, SmallVector<MicroInstrRef, 8>& outMarkersToRemove)
{
    outMarkersToRemove.clear();
    const MicroControlFlowGraph& cfg = context_.builder->controlFlowGraph();
    const uint32_t               n   = cfg.instructionCount();
    if (n == 0)
        return reported_;
    if (n > K_MAX_INSTRUCTIONS || checks.empty())
    {
        // The pass still removes these markers when analysis is skipped.
        for (uint32_t i = 0; i < n; ++i)
        {
            const MicroInstrRef ref  = cfg.instructionRefs()[i];
            const MicroInstr&   inst = *context_.instructions->ptr(ref);
            if (isAnalysisMarker(inst.op))
                outMarkersToRemove.push_back(ref);
        }
        return reported_;
    }

    cfg_ = &cfg;
    reached_.assign(n, 0);
    inWorklist_.assign(n, 0);

    // Function properties and chain heads use the same CFG instruction order. Collect
    // both in one walk instead of revisiting the complete instruction stream.
    definitionCounts_       = {};
    stackBaseStable_        = true;
    needsReleaseProvenance_ = false;
    hasMoveInvalidation_    = false;
    hasCall_                = false;

    headStateIndex_.assign(n, K_NO_STATE);
    headStateIndex_[0] = 0;
    SmallVector<uint32_t, 8> stateHeadIndices{0};
    uint32_t                 numStates        = 1;
    const bool               inspectStackBase = stackBaseReg_.isValid();
    for (uint32_t i = 0; i < n; i++)
    {
        const MicroInstr& inst = *context_.instructions->ptr(cfg.instructionRefs()[i]);
        if (isAnalysisMarker(inst.op))
            outMarkersToRemove.push_back(cfg.instructionRefs()[i]);
        needsReleaseProvenance_ |= inst.op == MicroInstrOpcode::SanityRelease;
        hasMoveInvalidation_ |= inst.op == MicroInstrOpcode::SanityInvalidate;
        const MicroInstrDef& def = MicroInstr::info(inst.op);
        hasCall_ |= def.flags.has(MicroInstrFlagsE::IsCallInstruction);
        const MicroInstrOperand* ops = inst.numOperands ? inst.ops(*context_.operands) : nullptr;
        if (ops)
        {
            if (inspectStackBase && stackBaseStable_ &&
                (inst.op == MicroInstrOpcode::OpBinaryRegImm || inst.op == MicroInstrOpcode::OpBinaryRegReg) &&
                ops[0].reg == stackBaseReg_)
                stackBaseStable_ = false;

            const auto modes    = def.resolvedRegModes(ops);
            const auto regCount = std::min(static_cast<size_t>(inst.numOperands), modes.size());
            for (size_t r = 0; r < regCount; r++)
            {
                // Only virtual-register counts are queried by the provenance checks.
                if ((modes[r] == MicroInstrRegMode::Def || modes[r] == MicroInstrRegMode::UseDef) && ops[r].reg.isVirtual())
                {
                    uint8_t& count = definitionCounts_.getOrInsert(ops[r].reg.packed);
                    if (count < 2)
                        ++count;
                }
            }
        }

        if (i == 0)
            continue;
        const MicroControlFlowGraph::EdgeList& preds = cfg.predecessors(i);
        if (preds.size() >= 2)
        {
            headStateIndex_[i] = numStates++;
            stateHeadIndices.push_back(i);
            continue;
        }
        if (preds.size() == 1)
        {
            const MicroInstr&    predInst = *context_.instructions->ptr(cfg.instructionRefs()[preds[0]]);
            const MicroInstrDef& predDef  = MicroInstr::info(predInst.op);
            if (cfg.successors(preds[0]).size() != 1 || predDef.flags.has(MicroInstrFlagsE::ConditionalJump))
            {
                headStateIndex_[i] = numStates++;
                stateHeadIndices.push_back(i);
            }
        }
    }

    // A function without an invalidation cannot acquire a moved-from range. Keep
    // its ordinary reads and writes out of the move check entirely.
    SmallVector<EnabledCheck> enabledChecks;
    for (SanitizerCheck* check : checks)
    {
        uint8_t interests = check->interests();
        if (!hasMoveInvalidation_)
            interests &= ~static_cast<uint8_t>(SanitizerCheckInterest::MovedStorage);
        if (interests)
            enabledChecks.push_back({.check = check, .interests = interests, .safetyMask = static_cast<uint16_t>(check->safety())});
    }
    if (enabledChecks.empty())
        return reported_;

    // Resolve call targets up front: checks identify what a call invokes, and the
    // fixpoint needs to know which calls never return.
    callTargets_ = {};
    globalAddressRelocations_.clear();
    globalAddressLocations_.clear();
    globalAddressLocationIdentities_.clear();
    for (const MicroRelocation& relocation : context_.builder->codeRelocations())
    {
        if (relocation.kind == MicroRelocation::Kind::GlobalZeroAddress || relocation.kind == MicroRelocation::Kind::GlobalInitAddress)
        {
            const MicroInstr* instruction = context_.instructions->ptr(relocation.instructionRef);
            const uint64_t    identity    = (static_cast<uint64_t>(relocation.kind) << 32) | relocation.targetAddress;
            globalAddressRelocations_.emplace(instruction, identity);
            if (const SymbolVariable* global = relocation.targetSymbol ? relocation.targetSymbol->safeCast<SymbolVariable>() : nullptr)
            {
                const SanitizerLocation location = globalKeyLocation(global->getFullScopedName(ctx()).view());
                globalAddressLocations_.emplace(instruction, location);
                globalAddressLocationIdentities_.insert_or_assign(identity, location);
            }
            else if (const SymbolFunction* function = context_.sanitizerFunction)
            {
                const auto addLocation = [&](std::span<const SymbolVariable* const> globals) {
                    for (const SymbolVariable* global : globals)
                        if (global && global->offset() == relocation.targetAddress &&
                            ((relocation.kind == MicroRelocation::Kind::GlobalInitAddress) == (global->globalStorageKind() == DataSegmentKind::GlobalInit)))
                        {
                            const SanitizerLocation location = globalKeyLocation(global->getFullScopedName(ctx()).view());
                            globalAddressLocations_.emplace(instruction, location);
                            globalAddressLocationIdentities_.insert_or_assign(identity, location);
                            return true;
                        }
                    return false;
                };
                if (!addLocation(function->freedGlobals()))
                    if (!addLocation(function->writtenGlobals()))
                        addLocation(function->resetGlobals());
            }
        }
    }
    if (hasCall_)
    {
        for (const MicroRelocation& rel : context_.builder->codeRelocations())
        {
            if (rel.targetSymbol &&
                (rel.kind == MicroRelocation::Kind::LocalFunctionAddress || rel.kind == MicroRelocation::Kind::ForeignFunctionAddress))
            {
                callTargets_.set(rel.instructionRef, rel.targetSymbol);
                if (const auto* callee = rel.targetSymbol->safeCast<SymbolFunction>())
                    needsReleaseProvenance_ |= callee->freesParamsMask() || callee->freesIndirectParamsMask() || !callee->freedParamFields().empty() || !callee->importedFreedParamFields().empty() ||
                                               !callee->freedGlobals().empty() || !callee->importedFreeGlobalKeys().empty() || !callee->returnGlobalKeys().empty() ||
                                               !callee->importedReturnGlobalKeys().empty();
            }
        }
    }

    // Empty hash maps also allocate buckets and sentinel nodes, so only chain heads
    // get a stored state. Intermediate instructions need only the invalid index.
    inState_.clear();
    inState_.resize(numStates);
    computeChainLiveness(stateHeadIndices);

    if (const SymbolFunction* function = context_.sanitizerFunction; function && needsReleaseProvenance_)
    {
        const auto& parameters = function->parameters();
        for (size_t i = 0; i < parameters.size(); ++i)
        {
            if (!parameters[i])
                continue;
            const TypeRef typeRef = parameters[i]->typeRef();
            if (!typeRef.isValid())
                continue;
            const TypeInfo& type = ctx().typeMgr().unwrapAliasEnumTypeOrSelf(ctx(), typeRef);
            MicroReg        reg;
            if (type.isAnyPointer() && !type.isNullable() && callParameterRegister(reg, *function, context_.callConvKind, i))
                setRegValue(inState_[0], reg, SanitizerValue::makeNonZero());
        }
    }

    reached_[0]    = 1;
    inWorklist_[0] = 1;
    // Small CFGs settle without allocating the heap that a vector of one element needs.
    SmallVector<uint32_t, 32> worklist{0};

    // The worklist is a min-heap on the instruction index: the linear layout is close
    // to a topological order, so processing lower indices first lets predecessors
    // settle before their successors and cuts re-iteration dramatically.
    uint64_t steps = 0;
    converged_     = true;
    while (!worklist.empty())
    {
        if (steps >= K_ITERATION_CAP)
        {
            converged_ = false;
            break;
        }

        std::ranges::pop_heap(worklist, std::greater());
        const uint32_t head = worklist.back();
        worklist.pop_back();
        inWorklist_[head] = 0;

        walkChain(head, inState_[headStateIndex_[head]], {}, &worklist, steps);
    }

    // Apply the checks only on the converged states, walking each reached chain with
    // the same transfer function. A capped run never reaches this point with checks:
    // its states are transient pre-join snapshots, and reporting on them would flag
    // spurious findings a finished join would have widened away.
    if (!converged_)
        return reported_;

    uint64_t checkSteps = 0;
    for (const uint32_t i : stateHeadIndices)
    {
        if (reached_[i])
            walkChain(i, std::move(inState_[headStateIndex_[i]]), enabledChecks.span(), nullptr, checkSteps);
    }

    return reported_;
}

void Sanitizer::computeChainLiveness(const std::span<const uint32_t> stateHeadIndices)
{
    const MicroControlFlowGraph& cfg       = *cfg_;
    const size_t                 numStates = inState_.size();

    liveRegIndex_.clear();
    liveWords_ = 0;

    // One pass over every chain, in the shape 'walkChain' follows: the virtual registers
    // a chain reads before writing them, the ones it writes, and the heads it reaches.
    // Where 'walkChain' stops early (a call that never returns), the chain here goes on;
    // that only keeps more registers live.
    struct ChainFacts
    {
        std::vector<uint32_t> uses;
        std::vector<uint32_t> defs;
        std::vector<uint32_t> succStates;
    };

    std::vector<ChainFacts> chains(numStates);
    std::vector<uint32_t>   defStamp;
    MicroInstrUseDef        useDef;
    for (const uint32_t head : stateHeadIndices)
    {
        const uint32_t stateIndex = headStateIndex_[head];

        ChainFacts& chain = chains[stateIndex];
        const auto  stamp = stateIndex + 1;
        // Keep first-use marks distinct from definitions and every other chain's stamp.
        const auto useStamp = stamp + K_MAX_INSTRUCTIONS + 1;
        uint32_t   index    = head;
        for (;;)
        {
            const MicroInstr&    inst = *context_.instructions->ptr(cfg.instructionRefs()[index]);
            const MicroInstrDef& def  = MicroInstr::info(inst.op);
            inst.collectUseDef(useDef, *context_.operands, context_.encoder);
            for (const MicroReg reg : useDef.uses)
            {
                if (!reg.isVirtual())
                    continue;
                bool           inserted = false;
                const uint32_t dense    = liveRegIndex_.ensure(reg, &inserted);
                if (inserted)
                    defStamp.resize(dense + 1, 0);
                if (defStamp[dense] != stamp && defStamp[dense] != useStamp)
                {
                    chain.uses.push_back(dense);
                    defStamp[dense] = useStamp;
                }
            }

            for (const MicroReg reg : useDef.defs)
            {
                if (!reg.isVirtual())
                    continue;
                bool           inserted = false;
                const uint32_t dense    = liveRegIndex_.ensure(reg, &inserted);
                if (inserted)
                    defStamp.resize(dense + 1, 0);
                if (defStamp[dense] != stamp)
                {
                    defStamp[dense] = stamp;
                    chain.defs.push_back(dense);
                }
            }

            const MicroControlFlowGraph::EdgeList& succs = cfg.successors(index);
            if (def.flags.has(MicroInstrFlagsE::TerminatorInstruction) && !def.flags.has(MicroInstrFlagsE::JumpInstruction))
                break;
            if (isModelledSingleEdge(def, succs) && headStateIndex_[succs[0]] == K_NO_STATE)
            {
                index = succs[0];
                continue;
            }

            for (const uint32_t succ : succs)
            {
                if (headStateIndex_[succ] != K_NO_STATE)
                    chain.succStates.push_back(headStateIndex_[succ]);
            }
            break;
        }
    }

    liveWords_ = static_cast<uint32_t>(liveRegIndex_.wordCount());
    if (!liveWords_)
        return;

    const size_t          words = static_cast<size_t>(numStates) * liveWords_;
    std::vector<uint64_t> defBits(words, 0);
    chainLiveIn_.assign(words, 0);
    for (size_t s = 0; s < numStates; s++)
    {
        uint64_t* use = chainLiveIn_.data() + s * liveWords_;
        uint64_t* def = defBits.data() + s * liveWords_;
        for (const uint32_t dense : chains[s].uses)
            use[dense / 64] |= 1ull << (dense % 64);
        for (const uint32_t dense : chains[s].defs)
            def[dense / 64] |= 1ull << (dense % 64);
    }

    // Backward fixpoint over the chains. State indices were handed out in instruction
    // order, so walking them in reverse visits most successors first.
    // Live sets only grow. Seed the inputs with local uses and retain those bits
    // during propagation instead of keeping a second, immutable use matrix.
    // With only forward CFG edges, every successor is final in this reverse walk;
    // a confirmation sweep cannot add a live bit.
    chainLiveOut_.assign(words, 0);
    bool changed;
    do
    {
        changed = false;
        for (size_t s = numStates; s-- > 0;)
        {
            uint64_t*       in  = chainLiveIn_.data() + s * liveWords_;
            uint64_t*       out = chainLiveOut_.data() + s * liveWords_;
            const uint64_t* def = defBits.data() + s * liveWords_;
            for (const uint32_t succ : chains[s].succStates)
            {
                const uint64_t* succIn = chainLiveIn_.data() + static_cast<size_t>(succ) * liveWords_;
                for (uint32_t w = 0; w < liveWords_; w++)
                    out[w] |= succIn[w];
            }

            for (uint32_t w = 0; w < liveWords_; w++)
            {
                const uint64_t newIn = in[w] | (out[w] & ~def[w]);
                if (newIn != in[w])
                {
                    in[w]   = newIn;
                    changed = true;
                }
            }
        }
    } while (changed && cfg.hasLoop());
}

void Sanitizer::pruneDeadRegs(SanitizerState& state, const uint64_t* live) const
{
    if (!live)
        return;

    const auto isDead = [&](const uint32_t packed) {
        const MicroReg reg = MicroReg::fromPacked(packed);
        if (!reg.isVirtual() || reg == state.flagsSubject || reg == stackBaseReg_)
            return false;
        const uint32_t dense = liveRegIndex_.find(reg);
        return dense == MicroDenseRegIndex::K_INVALID_INDEX || !(live[dense / 64] & (1ull << (dense % 64)));
    };

    state.regs.eraseIf([&](uint32_t reg, const SanitizerRegInfo&) { return isDead(reg); });
    state.upperRegValues.eraseIf([&](const auto& entry) { return isDead(entry.first); });
}

void Sanitizer::walkChain(uint32_t head, SanitizerState cur, const std::span<const EnabledCheck> checks, SmallVector<uint32_t, 32>* worklist, uint64_t& steps)
{
    const MicroControlFlowGraph& cfg   = *cfg_;
    uint32_t                     index = head;

    for (;;)
    {
        steps++;
        const MicroInstrRef      instRef = cfg.instructionRefs()[index];
        const MicroInstr&        inst    = *context_.instructions->ptr(instRef);
        const MicroInstrDef&     def     = MicroInstr::info(inst.op);
        const MicroInstrOperand* ops     = inst.numOperands ? inst.ops(*context_.operands) : nullptr;

        transferCallTarget_ = nullptr;
        if (def.flags.has(MicroInstrFlagsE::IsCallInstruction))
            transferCallTarget_ = callTargets_.find(instRef);
        currentCallTarget_     = transferCallTarget_;
        currentInstructionRef_ = instRef;

        if (!checks.empty())
        {
            const uint8_t  interests  = sanitizerCheckInterests(inst, def);
            const uint16_t sanityMask = inst.debugSourceInfo.hasSanityMaskOverride ? inst.debugSourceInfo.sanityMaskOverride : context_.sanitizerSafetyMask;
            for (const EnabledCheck& enabled : checks)
                if ((interests & enabled.interests) && (sanityMask & enabled.safetyMask))
                    enabled.check->run(*this, cur, inst, def, ops);
        }

        applyValueEffects(cur, inst, def, ops);

        const MicroControlFlowGraph::EdgeList& succs = cfg.successors(index);
        if (def.flags.has(MicroInstrFlagsE::TerminatorInstruction) && !def.flags.has(MicroInstrFlagsE::JumpInstruction))
            return; // Ret: no successor

        // A call that never returns (the runtime panic behind a safety guard) has no
        // fall-through: propagating its cleared state would pollute the join after the
        // guard and erase the very facts the checks front-run the guard with.
        if (transferCallTarget_ && def.flags.has(MicroInstrFlagsE::IsCallInstruction))
        {
            const auto calleeName = transferCallTarget_->name(ctx());
            if (calleeName == "Swag.safetyPanic" || calleeName == "__indexPanic" ||
                calleeName == "__sliceBoundsPanic" || calleeName == "__loopCountPanic" || calleeName == "Swag.panic")
                return;
        }

        if (def.flags.has(MicroInstrFlagsE::ConditionalJump) && succs.size() == 2 && ops)
        {
            if (worklist)
            {
                pruneDeadRegs(cur, chainLiveOut(headStateIndex_[head]));
                propagateConditionalBranch(std::move(cur), ops, succs, *worklist);
            }
            return;
        }

        if (isModelledSingleEdge(def, succs))
        {
            const uint32_t s = succs[0];
            if (headStateIndex_[s] == K_NO_STATE)
            {
                index = s; // straight-line: keep walking with the same state
                continue;
            }
            if (worklist)
                propagate(std::move(cur), s, *worklist);
            return;
        }

        if (!worklist || succs.empty())
            return;

        SanitizerState edge = std::move(cur);
        pruneDeadRegs(edge, chainLiveOut(headStateIndex_[head]));
        dropZeros(edge);
        edge.flagsSubject = MicroReg::invalid();
        for (size_t i = 0; i + 1 < succs.size(); ++i)
            propagate(edge, succs[i], *worklist);
        propagate(std::move(edge), succs.back(), *worklist);
        return;
    }
}

TaskContext& Sanitizer::ctx() const
{
    return *context_.taskContext;
}

bool Sanitizer::isModelledSingleEdge(const MicroInstrDef& def, const MicroControlFlowGraph::EdgeList& succs)
{
    // A plain fall-through or an unconditional direct jump: the state flows unchanged to
    // the single successor.
    return succs.size() == 1 && !def.flags.has(MicroInstrFlagsE::ConditionalJump);
}

SanitizerValue Sanitizer::getReg(const SanitizerState& state, MicroReg reg) const
{
    if (stackBaseReg_.isValid() && reg == stackBaseReg_)
        return SanitizerValue::makeStackAddr(0);
    const SanitizerRegInfo* info = state.regs.find(reg.packed);
    return info ? info->value : SanitizerValue{};
}

const SanitizerRegInfo* Sanitizer::findReg(const SanitizerState& state, MicroReg reg)
{
    return state.regs.find(reg.packed);
}

void Sanitizer::setReg(SanitizerState& state, MicroReg reg, const SanitizerRegInfo& info)
{
    if (!reg.isValid())
        return;

    if (reg.isAnyFloat())
        state.upperRegValues.erase(reg.packed);

    // Missing entries already mean Unknown; keep provenance even without a known value.
    if (info == SanitizerRegInfo{})
        state.regs.erase(reg.packed);
    else
        state.regs.insertOrAssign(reg.packed, info);
}

SanitizerValue Sanitizer::getUpperReg(const SanitizerState& state, MicroReg reg)
{
    if (!reg.isAnyFloat())
        return {};
    const auto it = state.upperRegValues.find(reg.packed);
    return it == state.upperRegValues.end() ? SanitizerValue{} : it->second;
}

void Sanitizer::setUpperReg(SanitizerState& state, MicroReg reg, const SanitizerValue& value)
{
    if (value.kind == SanitizerValueKind::Unknown)
        state.upperRegValues.erase(reg.packed);
    else
        state.upperRegValues.insertOrAssign(reg.packed, value);
}

SanitizerValue Sanitizer::getStackLane(const SanitizerState& state, int64_t slot)
{
    const SanitizerValue* stored = state.stack.find(slot);
    if (!stored || stored->storedBytes != 8)
        return {};
    SanitizerValue value = *stored;
    value.storedBytes    = 0;
    return value;
}

void Sanitizer::setStackValue(SanitizerState& state, int64_t slot, SanitizerValue value, uint8_t size)
{
    SWC_ASSERT(size && size <= 8);
    if (size < 8)
    {
        if (value.isConstant())
            value.constant &= (1ULL << (size * 8)) - 1;
        else
            value = {};
    }
    if (value.kind == SanitizerValueKind::Unknown)
        state.stack.erase(slot);
    else
    {
        value.storedBytes = size;
        state.stack.insertOrAssign(slot, value);
    }
}

// Reads the pointer provenance of a register before its destination is rewritten. Writing a
// value replaces the whole entry, so the fact has to be taken first and put back after.
Sanitizer::PointerOrigin Sanitizer::takePointerOrigin(const SanitizerState& state, MicroReg reg)
{
    const SanitizerRegInfo* info = findReg(state, reg);
    if (!info || (!info->hasPointerOriginSlot && !info->releasedPointer))
        return {};
    return {.valid = true, .slot = info->hasPointerOriginSlot ? info->pointerOriginSlot : 0, .hasSlot = info->hasPointerOriginSlot, .released = info->releasedPointer, .releasedOrigin = info->releasedOrigin};
}

void Sanitizer::applyPointerOrigin(SanitizerState& state, MicroReg reg, const PointerOrigin& origin)
{
    if (!origin.valid || !reg.isValid())
        return;

    // A carried origin always contributes a fact, so the entry cannot become empty.
    SWC_ASSERT(origin.hasSlot || origin.released);
    if (reg.isAnyFloat())
        state.upperRegValues.erase(reg.packed);

    SanitizerRegInfo& info = state.regs.getOrInsert(reg.packed);
    if (origin.hasSlot)
    {
        info.hasPointerOriginSlot = true;
        info.pointerOriginSlot    = origin.slot;
    }
    if (origin.released)
    {
        info.releasedPointer = true;
        info.releasedOrigin  = origin.releasedOrigin;
    }
}

void Sanitizer::setRegValue(SanitizerState& state, MicroReg reg, const SanitizerValue& value)
{
    setReg(state, reg, SanitizerRegInfo{value});
}

bool Sanitizer::resolveStackSlot(const SanitizerState& state, MicroReg base, uint64_t offset, int64_t& outSlot) const
{
    const SanitizerValue baseValue = getReg(state, base);
    if (!baseValue.isStackAddr())
        return false;
    outSlot = baseValue.stackOffset + static_cast<int64_t>(offset);
    return true;
}

bool Sanitizer::resolveAccessLocation(SanitizerLocation& outLocation, const SanitizerState& state, const MicroReg base, const int64_t offset) const
{
    outLocation        = {};
    outLocation.offset = offset;

    // The object is whatever pointer the base holds, and what names it across the reloads
    // the codegen makes is where that pointer LIVES: a frame slot, or a register nothing
    // redefines. A base that is neither names nothing that survives the next access.
    const SanitizerRegInfo* baseInfo = findReg(state, base);

    if (baseInfo && baseInfo->value.kind == SanitizerValueKind::GlobalAddr && baseInfo->value.constant)
    {
        if (const auto stable = globalAddressLocationIdentities_.find(baseInfo->value.constant); stable != globalAddressLocationIdentities_.end())
        {
            outLocation = stable->second;
            outLocation.offset += offset;
            return true;
        }
        outLocation.basePacked = static_cast<uint32_t>(baseInfo->value.constant >> 32);
        outLocation.slot       = static_cast<uint32_t>(baseInfo->value.constant);
        return true;
    }

    // An address already formed from an object keeps naming it, offset and all.
    if (baseInfo && baseInfo->hasAddressLocation)
    {
        outLocation = baseInfo->addressLocation;
        outLocation.offset += offset;
        return true;
    }

    if (baseInfo && baseInfo->hasOriginSlot)
    {
        outLocation.fromSlot = true;
        outLocation.slot     = baseInfo->originSlot;
        return true;
    }

    if (base.isVirtual() && hasSingleDefinition(base))
    {
        outLocation.basePacked = base.packed;
        return true;
    }

    return false;
}

bool Sanitizer::resolveGlobalRelocationLocation(SanitizerLocation& outLocation, const MicroInstr& inst, const int64_t offset) const
{
    if (const auto stable = globalAddressLocations_.find(&inst); stable != globalAddressLocations_.end())
    {
        outLocation        = stable->second;
        outLocation.offset = offset;
        return true;
    }
    const auto global = globalAddressRelocations_.find(&inst);
    if (global == globalAddressRelocations_.end())
        return false;

    outLocation = {.basePacked = static_cast<uint32_t>(global->second >> 32), .slot = static_cast<uint32_t>(global->second), .offset = offset};
    return true;
}

bool Sanitizer::resolveAccessStackSlot(int64_t& outSlot, const SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const
{
    if (!ops)
        return false;

    MicroPassHelpers::AmcLayout layout;
    if (MicroPassHelpers::amcLayoutFor(layout, inst.op))
    {
        const SanitizerValue index = getReg(state, ops[layout.indexIdx].reg);
        if (!index.isConstant())
            return false;
        return resolveStackSlot(state, ops[layout.baseIdx].reg, index.constant * ops[layout.mulIdx].valueU64 + ops[layout.addIdx].valueU64, outSlot);
    }

    if (!def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands))
        return false;
    return resolveStackSlot(state, ops[def.memBaseOperandIndex].reg, ops[def.memOffsetOperandIndex].valueU64, outSlot);
}

bool Sanitizer::callParameterRegister(MicroReg& outReg, const SymbolFunction& fn, CallConvKind callConvKind, size_t paramIndex) const
{
    const auto& params = fn.parameters();
    if (paramIndex >= params.size() || !params[paramIndex])
        return false;

    const CallConv& callConv = CallConv::get(callConvKind);
    size_t          abiIndex = paramIndex;

    const ABITypeNormalize::NormalizedType returnType = ABITypeNormalize::normalize(ctx(), callConv, ctx().typeMgr().get(fn.returnTypeRef()), ABITypeNormalize::Usage::Return);
    if (returnType.isIndirect)
        ++abiIndex;
    if (fn.isClosure())
        ++abiIndex;
    if (fn.hasInterfaceMethodSlot())
        ++abiIndex;

    SmallVector<ABICall::ArgLayout> argLayouts;
    argLayouts.resize(params.size() + abiIndex - paramIndex);
    for (size_t i = 0; i < params.size(); ++i)
    {
        if (!params[i])
            return false;
        const ABITypeNormalize::NormalizedType type = ABITypeNormalize::normalize(ctx(), callConv, ctx().typeMgr().get(params[i]->typeRef()), ABITypeNormalize::Usage::Argument);
        // Register selection only reads the floating/integer class.
        argLayouts[i + abiIndex - paramIndex].isFloat = type.isFloat;
    }

    if (argLayouts[abiIndex].isFloat)
        return false;

    const uint32_t regIndex = ABICall::argumentRegisterIndex(callConv, argLayouts, static_cast<uint32_t>(abiIndex));
    if (regIndex == UINT32_MAX)
        return false;
    outReg = callConv.intArgRegs[regIndex];
    return true;
}

bool Sanitizer::locationOwnerPassed(const SanitizerState& state, const SanitizerLocation& location, CallConvKind callConvKind) const
{
    const CallConv& callConv = CallConv::get(callConvKind);
    for (const MicroReg reg : callConv.intArgRegs)
    {
        const auto* handed = findReg(state, reg);
        if (!handed)
            continue;
        if (handed->hasAddressLocation && handed->addressLocation == location)
            return true;
        if (location.fromSlot && handed->hasOriginSlot && handed->originSlot == location.slot)
            return true;
        if (!location.fromSlot && handed->hasOriginReg && handed->originReg.packed == location.basePacked)
            return true;
    }
    return false;
}

void Sanitizer::propagate(const SanitizerState& edge, uint32_t index, SmallVector<uint32_t, 32>& worklist)
{
    const uint32_t stateIndex = headStateIndex_[index];
    SWC_ASSERT(stateIndex != K_NO_STATE);

    bool changed;
    if (!reached_[index])
    {
        reached_[index]      = 1;
        inState_[stateIndex] = edge;
        pruneDeadRegs(inState_[stateIndex], chainLiveIn(stateIndex));
        changed = true;
    }
    else
    {
        changed = joinInto(inState_[stateIndex], edge);
    }

    if (changed && !inWorklist_[index])
    {
        inWorklist_[index] = 1;
        worklist.push_back(index);
        std::ranges::push_heap(worklist, std::greater());
    }
}

void Sanitizer::propagate(SanitizerState&& edge, uint32_t index, SmallVector<uint32_t, 32>& worklist)
{
    const uint32_t stateIndex = headStateIndex_[index];
    SWC_ASSERT(stateIndex != K_NO_STATE);

    if (reached_[index])
    {
        propagate(static_cast<const SanitizerState&>(edge), index, worklist);
        return;
    }

    reached_[index]      = 1;
    inState_[stateIndex] = std::move(edge);
    pruneDeadRegs(inState_[stateIndex], chainLiveIn(stateIndex));
    if (!inWorklist_[index])
    {
        inWorklist_[index] = 1;
        worklist.push_back(index);
        std::ranges::push_heap(worklist, std::greater());
    }
}

bool Sanitizer::joinInto(SanitizerState& into, const SanitizerState& from)
{
    bool changed = false;

    for (auto it = into.upperRegValues.begin(); it != into.upperRegValues.end();)
    {
        const auto other = from.upperRegValues.find(it->first);
        if (other == from.upperRegValues.end() || !it->second.intersect(other->second, changed))
        {
            it      = into.upperRegValues.erase(it);
            changed = true;
        }
        else
            ++it;
    }

    if (into.stack.eraseIf([&](int64_t slot, SanitizerValue& value) {
            const SanitizerValue* other = from.stack.find(slot);
            return !other || !value.intersect(*other, changed);
        }))
        changed = true;

    if (into.regs.eraseIf([&](uint32_t reg, SanitizerRegInfo& info) {
            const SanitizerRegInfo* other = from.regs.find(reg);
            return !other || !info.value.intersect(other->value, changed) || !info.sameProvenance(*other);
        }))
        changed = true;

    if (!clearOnEmptyIntersection(into.movedFrom, from.movedFrom, changed))
    {
        for (auto it = into.movedFrom.begin(); it != into.movedFrom.end();)
        {
            const auto f = from.movedFrom.find(it->first);
            if (f == from.movedFrom.end() || f->second.size != it->second.size)
            {
                it      = into.movedFrom.erase(it);
                changed = true;
            }
            else
            {
                const SourceCodeRef& intoOrigin = it->second.origin;
                const SourceCodeRef& fromOrigin = f->second.origin;
                if (intoOrigin.isValid() && (intoOrigin.srcViewRef != fromOrigin.srcViewRef || intoOrigin.tokRef != fromOrigin.tokRef))
                {
                    it->second.origin = {};
                    changed           = true;
                }
                ++it;
            }
        }
    }

    // The one MAY fact of the state: an address that escaped on either incoming path has
    // escaped here, so this set grows where every other one shrinks.
    from.escapedFrameObjects.forEach([&](const int64_t object, uint8_t) {
        uint8_t& escaped = into.escapedFrameObjects.getOrInsert(object);
        if (escaped)
            return;
        escaped = 1;
        changed = true;
    });

    if (!clearOnEmptyIntersection(into.aliasPtrSlots, from.aliasPtrSlots, changed))
    {
        for (auto it = into.aliasPtrSlots.begin(); it != into.aliasPtrSlots.end();)
        {
            const auto fromIt = from.aliasPtrSlots.find(it->first);
            if (fromIt == from.aliasPtrSlots.end() || fromIt->second != it->second)
            {
                it      = into.aliasPtrSlots.erase(it);
                changed = true;
            }
            else
                ++it;
        }
    }

    if (into.freedPtrLocations && !from.freedPtrLocations)
    {
        changed |= !into.freedPtrLocations->empty();
        into.freedPtrLocations.reset();
    }
    else if (into.freedPtrLocations && from.freedPtrLocations && !clearOnEmptyIntersection(*into.freedPtrLocations, *from.freedPtrLocations, changed))
    {
        intersectSourceLocations(*into.freedPtrLocations, *from.freedPtrLocations, changed);
    }

    if (!clearOnEmptyIntersection(into.freedPtrSlots, from.freedPtrSlots, changed))
    {
        intersectSourceLocations(into.freedPtrSlots, from.freedPtrSlots, changed);
    }

    unionSourceLocations(into.maybeFreedPtrSlots, from.maybeFreedPtrSlots, changed);

    if (!clearOnEmptyIntersection(into.aliasPtrRegs, from.aliasPtrRegs, changed))
    {
        for (auto it = into.aliasPtrRegs.begin(); it != into.aliasPtrRegs.end();)
        {
            const auto fromIt = from.aliasPtrRegs.find(it->first);
            if (fromIt == from.aliasPtrRegs.end() || it->second != fromIt->second)
            {
                it      = into.aliasPtrRegs.erase(it);
                changed = true;
            }
            else
                ++it;
        }
    }

    if (!clearOnEmptyIntersection(into.aliasPtrLocations, from.aliasPtrLocations, changed))
    {
        for (auto it = into.aliasPtrLocations.begin(); it != into.aliasPtrLocations.end();)
        {
            const auto fromIt = from.aliasPtrLocations.find(it->first);
            if (fromIt == from.aliasPtrLocations.end() || it->second != fromIt->second)
            {
                it      = into.aliasPtrLocations.erase(it);
                changed = true;
            }
            else
                ++it;
        }
    }
    if (into.pendingReleaseLocation && into.pendingReleaseLocation != from.pendingReleaseLocation)
    {
        into.pendingReleaseLocation.reset();
        into.pendingReleaseOrigin = {};
        changed                   = true;
    }

    if (into.comparison.isKnown() && into.comparison != from.comparison)
    {
        into.comparison = {};
        changed         = true;
    }

    if (into.flagsSubject.isValid() && (into.flagsSubject != from.flagsSubject || into.flagsBits != from.flagsBits))
    {
        into.flagsSubject = MicroReg::invalid();
        changed           = true;
    }

    return changed;
}

namespace
{
    // Unknown memory widths keep a conservative bound so less common instructions cannot
    // leave stale moved-from facts behind.
    constexpr uint64_t K_ASSUMED_ACCESS_SIZE = 16;

    uint64_t memoryWriteSize(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::StoreVolatileMemReg:
            case MicroInstrOpcode::StoreVecMemReg:
                return getNumBits(ops[2].opBits) / 8;
            case MicroInstrOpcode::LoadMemImm:
                return getNumBits(ops[1].opBits) / 8;
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAmcMemImm:
                return getNumBits(ops[4].opBits) / 8;
            default:
                return K_ASSUMED_ACCESS_SIZE;
        }
    }

    uint64_t memoryReadSize(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadVolatileRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
                return getNumBytes(ops[2].opBits);
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                return getNumBits(ops[2].opBits) / 8;
            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                return getNumBits(ops[4].opBits) / 8;
            default:
                // Preserve the address-only check when an instruction's read width is unknown.
                return 1;
        }
    }

    void clearMovedFromOverlaps(SanitizerState& state, const int64_t slot, const uint64_t size)
    {
        std::vector<std::pair<int64_t, SanitizerMovedRange>> retained;
        const int64_t                                        writeEnd = slot + static_cast<int64_t>(size);
        for (auto it = state.movedFrom.begin(); it != state.movedFrom.end();)
        {
            const int64_t rangeStart = it->first;
            const int64_t rangeEnd   = rangeStart + static_cast<int64_t>(it->second.size);
            if (writeEnd > rangeStart && slot < rangeEnd)
            {
                const SanitizerMovedRange range = it->second;
                if (rangeStart < slot)
                    retained.emplace_back(rangeStart, SanitizerMovedRange{.size = static_cast<uint64_t>(slot - rangeStart), .origin = range.origin});
                if (writeEnd < rangeEnd)
                    retained.emplace_back(writeEnd, SanitizerMovedRange{.size = static_cast<uint64_t>(rangeEnd - writeEnd), .origin = range.origin});
                it = state.movedFrom.erase(it);
            }
            else
                ++it;
        }
        for (const auto& [start, range] : retained)
            state.movedFrom.insertOrAssign(start, range);
    }

    // A pointer-wide fact at 'slot' is invalidated by a store at 'written'.
    bool storeOverlapsPointer(const int64_t slot, const int64_t written, const uint64_t bytes)
    {
        return written + static_cast<int64_t>(bytes) > slot && written < slot + static_cast<int64_t>(sizeof(void*));
    }

}

void Sanitizer::forgetWrittenLifecycleFacts(SanitizerState& state, const int64_t slot, const uint64_t bytes) const
{
    state.freedPtrSlots.eraseIf([slot, bytes](const auto& entry) { return storeOverlapsPointer(entry.first, slot, bytes); });
    state.maybeFreedPtrSlots.eraseIf([slot, bytes](const auto& entry) { return storeOverlapsPointer(entry.first, slot, bytes); });

    // An object is named by where its pointer lives: rewriting that pointer makes the
    // name mean another object, so nothing said about the old one may survive it.
    if (state.freedPtrLocations)
        std::erase_if(*state.freedPtrLocations, [slot, bytes](const auto& entry) { return entry.first.fromSlot && storeOverlapsPointer(entry.first.slot, slot, bytes); });

    // Overwriting either end of a proven copy ends the equality: the copy holds a value
    // the other slot no longer has, and releasing that other slot says nothing about it.
    state.aliasPtrSlots.eraseIf([slot, bytes](const auto& entry) { return storeOverlapsPointer(entry.first, slot, bytes) || storeOverlapsPointer(entry.second, slot, bytes); });
    state.aliasPtrRegs.eraseIf([slot, bytes](const auto& entry) { return storeOverlapsPointer(entry.first, slot, bytes); });
    state.aliasPtrLocations.eraseIf([slot, bytes](const auto& entry) { return storeOverlapsPointer(entry.first, slot, bytes) || (entry.second.fromSlot && storeOverlapsPointer(entry.second.slot, slot, bytes)); });
}

void Sanitizer::forgetReachableLifecycleFacts(SanitizerState& state) const
{
    state.freedPtrSlots.eraseIf([&](const auto& entry) { return frameObjectReachable(state, entry.first); });
    state.maybeFreedPtrSlots.eraseIf([&](const auto& entry) { return frameObjectReachable(state, entry.first); });
    state.aliasPtrSlots.eraseIf([&](const auto& entry) { return frameObjectReachable(state, entry.first) || frameObjectReachable(state, entry.second); });
    state.aliasPtrRegs.eraseIf([&](const auto& entry) { return frameObjectReachable(state, entry.first); });
    state.aliasPtrLocations.eraseIf([&](const auto& entry) { return frameObjectReachable(state, entry.first); });
}

bool Sanitizer::writeMayReachFrame(const SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const
{
    uint8_t baseIndex = 0;
    if (!ops || !MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst.op, def))
        return true;
    return getReg(state, ops[baseIndex].reg).isStackAddr();
}

void Sanitizer::recordSlotCopy(SanitizerState& state, const int64_t slot, const MicroReg valueReg, const MicroOpBits opBits) const
{
    if (opBits == MicroOpBits::B128)
    {
        // Small aggregate copies use a 128-bit load/store pair. Preserve pointer-field
        // equality for each qword lane whose source and destination types are pointers,
        // just as the scalar path does for a B64 copy.
        const SanitizerRegInfo* source = findReg(state, valueReg);
        if (!source || !source->hasOriginSlot || source->originSlotBits < 128)
            return;

        for (const int64_t lane : {int64_t{0}, int64_t{8}})
        {
            const int64_t sourceSlot      = source->originSlot + lane;
            const int64_t destinationSlot = slot + lane;
            if (!stackSlotPointerType(sourceSlot) || !stackSlotPointerType(destinationSlot) || frameObjectReachable(state, destinationSlot))
                continue;

            int64_t    root      = sourceSlot;
            const auto rootEntry = state.aliasPtrSlots.find(root);
            if (rootEntry != state.aliasPtrSlots.end())
                root = rootEntry->second;
            if (root != destinationSlot)
                state.aliasPtrSlots.insertOrAssign(destinationSlot, root);

            const auto released = state.freedPtrSlots.find(root);
            if (released != state.freedPtrSlots.end())
            {
                state.freedPtrSlots.insertOrAssign(destinationSlot, released->second);
                state.maybeFreedPtrSlots.insertOrAssign(destinationSlot, released->second);
            }
            else if (const auto maybeReleased = state.maybeFreedPtrSlots.find(root); maybeReleased != state.maybeFreedPtrSlots.end())
                state.maybeFreedPtrSlots.insertOrAssign(destinationSlot, maybeReleased->second);

            if (const auto location = state.aliasPtrLocations.find(sourceSlot); location != state.aliasPtrLocations.end())
                state.aliasPtrLocations.insertOrAssign(destinationSlot, location->second);
        }
        return;
    }

    // Only a whole pointer proves the two slots hold the same address; a narrower store
    // keeps part of the value and answers nothing about what it points at.
    if (opBits != MicroOpBits::B64)
        return;

    const SanitizerRegInfo* source = findReg(state, valueReg);
    if (needsReleaseProvenance_)
    {
        // Escaping storage is no longer a stable name for the object it used to hold,
        // but a whole-pointer copy still carries the fact that its current value is dead.
        if (source && source->releasedPointer)
        {
            state.freedPtrSlots.insertOrAssign(slot, source->releasedOrigin);
            state.maybeFreedPtrSlots.insertOrAssign(slot, source->releasedOrigin);
        }
        if (source && source->hasOriginLocation)
            state.aliasPtrLocations.insertOrAssign(slot, source->originLocation);
    }
    if (frameObjectReachable(state, slot))
        return;

    if (needsReleaseProvenance_)
    {
        if (source && source->hasOriginReg)
            state.aliasPtrRegs.insertOrAssign(slot, source->originReg);
        else if (valueReg.isVirtual() && hasSingleDefinition(valueReg))
            state.aliasPtrRegs.insertOrAssign(slot, valueReg);
        if (source && !source->hasOriginLocation && source->hasOriginSlot)
        {
            const auto origin = state.aliasPtrLocations.find(source->originSlot);
            if (origin != state.aliasPtrLocations.end())
                state.aliasPtrLocations.insertOrAssign(slot, origin->second);
        }
    }
    if (!source || !source->hasOriginSlot || source->originSlot == slot || frameObjectReachable(state, source->originSlot))
        return;

    // Copies chain to one representative, so a release names the whole class whichever
    // member it was written through.
    int64_t    root      = source->originSlot;
    const auto rootEntry = state.aliasPtrSlots.find(root);
    if (rootEntry != state.aliasPtrSlots.end())
        root = rootEntry->second;
    if (root == slot)
        return;

    state.aliasPtrSlots.insertOrAssign(slot, root);

    // Copying a pointer that is already released carries the release with it.
    const auto released = state.freedPtrSlots.find(root);
    if (released != state.freedPtrSlots.end())
    {
        state.freedPtrSlots.insertOrAssign(slot, released->second);
        state.maybeFreedPtrSlots.insertOrAssign(slot, released->second);
        return;
    }

    const auto maybeReleased = state.maybeFreedPtrSlots.find(root);
    if (maybeReleased != state.maybeFreedPtrSlots.end())
        state.maybeFreedPtrSlots.insertOrAssign(slot, maybeReleased->second);
}

void Sanitizer::appendAliasClass(SmallVector<int64_t>& out, const SanitizerState& state, const int64_t slot)
{
    out.push_back(slot);
    if (state.aliasPtrSlots.empty())
        return;

    int64_t    root  = slot;
    const auto entry = state.aliasPtrSlots.find(slot);
    if (entry != state.aliasPtrSlots.end())
    {
        root = entry->second;
        out.push_back(root);
    }

    for (const auto& [copy, of] : state.aliasPtrSlots)
    {
        if (of == root && copy != slot)
            out.push_back(copy);
    }
}

void Sanitizer::applyValueEffects(SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const
{
    if (MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops) || def.flags.has(MicroInstrFlagsE::IsCallInstruction))
        state.comparison = {};

    if (!state.stack.empty() && def.flags.has(MicroInstrFlagsE::WritesMemory) && !def.flags.has(MicroInstrFlagsE::IsCallInstruction))
    {
        int64_t slot = 0;
        if (resolveAccessStackSlot(slot, state, inst, def, ops))
        {
            const uint64_t size     = memoryWriteSize(inst, ops);
            const auto     overlaps = [slot, size](int64_t stored, const SanitizerValue& value) {
                const uint64_t storedSize = value.storedBytes ? value.storedBytes : 8;
                if (stored <= slot)
                    return static_cast<uint64_t>(slot) - static_cast<uint64_t>(stored) < storedSize;
                return static_cast<uint64_t>(stored) - static_cast<uint64_t>(slot) < size;
            };
            // A fact covers at most eight bytes. Large frames need only a bounded
            // number of hash probes, not a scan of every local on every store.
            if (state.stack.size() <= size + 7)
                state.stack.eraseIf(overlaps);
            else
            {
                for (uint64_t offset = 0; offset < size + 7; ++offset)
                {
                    const int64_t         candidate = std::bit_cast<int64_t>(static_cast<uint64_t>(slot) - 7 + offset);
                    const SanitizerValue* value     = state.stack.find(candidate);
                    if (value && overlaps(candidate, *value))
                        state.stack.erase(candidate);
                }
            }
        }
        else
        {
            uint8_t baseIndex = 0;
            if (!MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst.op, def) ||
                getReg(state, ops[baseIndex].reg).kind != SanitizerValueKind::GlobalAddr)
                state.stack.clear();
        }
    }

    // Returning instrumentation cannot reinitialize the abandoned source storage.
    if (!state.movedFrom.empty() && inst.op != MicroInstrOpcode::SanityInvalidate && !inst.compilerSafetyCall)
    {
        if (def.flags.has(MicroInstrFlagsE::IsCallInstruction))
        {
            // A call can write through any escaped pointer: forget every moved-from range.
            state.movedFrom.clear();
        }
        else if (def.flags.has(MicroInstrFlagsE::WritesMemory))
        {
            int64_t slot = 0;
            if (def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) &&
                resolveStackSlot(state, ops[def.memBaseOperandIndex].reg, ops[def.memOffsetOperandIndex].valueU64, slot))
                clearMovedFromOverlaps(state, slot, memoryWriteSize(inst, ops));
            else
                state.movedFrom.clear();
        }
    }

    // Lifecycle facts - a released pointer, and the slot copies that share it - follow
    // one aliasing discipline: any write that could reassign a slot revalidates it. Calls
    // are handled below, after the freeing call has marked its own arguments.
    const bool hasLifecycleFacts = !state.freedPtrSlots.empty() || !state.maybeFreedPtrSlots.empty() || !state.aliasPtrSlots.empty() || !state.aliasPtrRegs.empty() || !state.aliasPtrLocations.empty() ||
                                   (state.freedPtrLocations && !state.freedPtrLocations->empty());
    if (hasLifecycleFacts && !def.flags.has(MicroInstrFlagsE::IsCallInstruction) && def.flags.has(MicroInstrFlagsE::WritesMemory))
    {
        if (!state.aliasPtrLocations.empty())
        {
            SanitizerLocation written;
            if (def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) &&
                (resolveAccessLocation(written, state, ops[def.memBaseOperandIndex].reg, static_cast<int64_t>(ops[def.memOffsetOperandIndex].valueU64)) ||
                 resolveGlobalRelocationLocation(written, inst, static_cast<int64_t>(ops[def.memOffsetOperandIndex].valueU64))))
                state.aliasPtrLocations.eraseIf([&](const auto& entry) { return entry.second == written; });
            else
            {
                int64_t stackSlot = 0;
                if (!resolveAccessStackSlot(stackSlot, state, inst, def, ops))
                    state.aliasPtrLocations.clear();
            }
        }
        // A pointer a heap object owns is named by base and offset, so writing that
        // exact place revalidates it and any other write the analysis cannot pin drops
        // every such fact.
        if (state.freedPtrLocations && !state.freedPtrLocations->empty())
        {
            uint8_t           baseIndex = 0;
            SanitizerLocation written;
            if (def.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) &&
                MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst.op, def) &&
                (resolveAccessLocation(written, state, ops[baseIndex].reg, static_cast<int64_t>(ops[def.memOffsetOperandIndex].valueU64)) ||
                 resolveGlobalRelocationLocation(written, inst, static_cast<int64_t>(ops[def.memOffsetOperandIndex].valueU64))))
            {
                bool storesReleasedPointer = false;
                if ((inst.op == MicroInstrOpcode::LoadMemReg || inst.op == MicroInstrOpcode::StoreVolatileMemReg || inst.op == MicroInstrOpcode::StoreVecMemReg) &&
                    inst.numOperands > 1 && def.regModes.size() > 1 && def.regModes[1] != MicroInstrRegMode::None)
                {
                    if (const SanitizerRegInfo* stored = findReg(state, ops[1].reg))
                        storesReleasedPointer = stored->releasedPointer;
                }

                const SymbolFunction* currentFunction = passContext().sanitizerFunction;
                bool                  summaryReset    = false;
                if (currentFunction && !written.fromSlot)
                    for (const SymbolVariable* global : currentFunction->resetGlobals())
                        if (global)
                        {
                            const uint64_t relocationKind = global->globalStorageKind() == DataSegmentKind::GlobalInit
                                                                ? static_cast<uint64_t>(MicroRelocation::Kind::GlobalInitAddress)
                                                                : static_cast<uint64_t>(MicroRelocation::Kind::GlobalZeroAddress);
                            if ((written.basePacked == static_cast<uint32_t>(relocationKind) && written.slot == global->offset()) ||
                                written == globalKeyLocation(global->getFullScopedName(ctx()).view()))
                            {
                                summaryReset = true;
                                break;
                            }
                        }

                const bool restoresGlobalAlias = isGlobalStorageLocation(written) && storesReleasedPointer && !summaryReset;
                if (!restoresGlobalAlias)
                {
                    state.freedPtrLocations->erase(written);
                    if (summaryReset)
                        for (const SymbolVariable* global : currentFunction->resetGlobals())
                            if (global)
                            {
                                const std::string_view key = global->getFullScopedName(ctx()).view();
                                state.freedPtrLocations->erase(globalKeyLocation(key));
                            }
                }
            }
            else
            {
                std::erase_if(*state.freedPtrLocations, [](const auto& entry) { return !isGlobalStorageLocation(entry.first); });
                if (state.freedPtrLocations->empty())
                    state.freedPtrLocations.reset();
            }
        }

        int64_t slot = 0;
        if (resolveAccessStackSlot(slot, state, inst, def, ops))
            forgetWrittenLifecycleFacts(state, slot, std::max(K_ASSUMED_ACCESS_SIZE, memoryWriteSize(inst, ops)));
        else if (writeMayReachFrame(state, inst, def, ops))
        {
            // A frame write the analysis cannot pin to one slot: it lands anywhere in the
            // object it indexes, so every fact about the frame goes.
            state.freedPtrSlots.clear();
            state.maybeFreedPtrSlots.clear();
            state.aliasPtrSlots.clear();
            state.aliasPtrRegs.clear();
            state.aliasPtrLocations.clear();
        }
        else
            forgetReachableLifecycleFacts(state);
    }

    switch (inst.op)
    {
        case MicroInstrOpcode::SanityIntDivision:
            return;

        case MicroInstrOpcode::SanityRelease:
        {
            int64_t slot = 0;
            if (resolveStackSlot(state, ops[0].reg, ops[1].valueU64, slot))
            {
                const SanitizerValue* value = state.stack.find(slot);
                if (value && value->isZero())
                    return;

                SmallVector<int64_t> released;
                appendAliasClass(released, state, slot);

                const auto location = state.aliasPtrLocations.find(slot);
                if (location != state.aliasPtrLocations.end())
                {
                    state.pendingReleaseLocation = location->second;
                    state.pendingReleaseOrigin   = inst.debugSourceInfo.sourceCodeRef;
                }

                for (const int64_t alias : released)
                {
                    state.freedPtrSlots.insertOrAssign(alias, inst.debugSourceInfo.sourceCodeRef);
                    state.maybeFreedPtrSlots.insertOrAssign(alias, inst.debugSourceInfo.sourceCodeRef);

                    const auto reg = state.aliasPtrRegs.find(alias);
                    if (reg != state.aliasPtrRegs.end())
                    {
                        SanitizerRegInfo info;
                        if (const auto* previous = findReg(state, reg->second))
                            info = *previous;

                        info.releasedPointer = true;
                        info.releasedOrigin  = inst.debugSourceInfo.sourceCodeRef;
                        setReg(state, reg->second, info);
                    }
                }
            }

            return;
        }

        case MicroInstrOpcode::SanityInvalidate:
        {
            int64_t slot = 0;
            if (resolveStackSlot(state, ops[0].reg, 0, slot) && ops[1].valueU64 > 0)
            {
                markMovedBorrows(state, slot, ops[1].valueU64);
                state.movedFrom.insertOrAssign(slot, {.size = ops[1].valueU64, .origin = inst.debugSourceInfo.sourceCodeRef});
            }

            return;
        }

        case MicroInstrOpcode::LoadRegImm:
            setRegValue(state, ops[0].reg, SanitizerValue::makeConstant(ops[2].valueU64));
            return;

        case MicroInstrOpcode::LoadRegPtrImm:
            setRegValue(state, ops[0].reg, SanitizerValue::makeConstant(ops[2].valueU64));
            return;

        case MicroInstrOpcode::ClearReg:
            setRegValue(state, ops[0].reg, SanitizerValue::makeConstant(0));
            if (ops[1].opBits >= MicroOpBits::B128)
                setUpperReg(state, ops[0].reg, SanitizerValue::makeConstant(0));
            return;

        case MicroInstrOpcode::LoadRegPtrReloc:
        {
            const auto     global   = globalAddressRelocations_.find(&inst);
            const uint64_t identity = global == globalAddressRelocations_.end() ? 0 : global->second;
            setRegValue(state, ops[0].reg, SanitizerValue::makeGlobalAddr(identity));
            return;
        }

        case MicroInstrOpcode::LoadRegReg:
        case MicroInstrOpcode::LoadZeroExtRegReg:
        case MicroInstrOpcode::LoadSignedExtRegReg:
        {
            // A move or a widening extension propagates the whole tracked info (value +
            // origin + zero-test fact). Extensions only widen (bool/narrow int -> wider),
            // so zero-ness and the guard facts are preserved: `dst == 0` iff the source
            // (and its origin slot) is zero. The stack-base register has a special value
            // outside the map.
            SanitizerRegInfo info;
            if (const SanitizerRegInfo* src = findReg(state, ops[1].reg))
                info = *src;
            if (stackBaseReg_.isValid() && ops[1].reg == stackBaseReg_)
                info.value = SanitizerValue::makeStackAddr(0);

            const uint32_t sourceBits = getNumBits(ops[inst.op == MicroInstrOpcode::LoadRegReg ? 2 : 3].opBits);
            if (sourceBits < 64)
            {
                if (info.value.isConstant())
                {
                    info.value.constant &= (1ULL << sourceBits) - 1;
                    if (inst.op == MicroInstrOpcode::LoadSignedExtRegReg && (info.value.constant & (1ULL << (sourceBits - 1))))
                        info.value.constant |= ~((1ULL << sourceBits) - 1);
                }
                else
                    info.value = {};
                info.originSlotBits = std::min(info.originSlotBits, static_cast<uint8_t>(sourceBits));
            }

            // Keep the FIRST virtual register of the copy chain: a value moved into an
            // argument register has to be nameable again after the call clobbers that
            // register, and what the code reads afterwards is another copy of that first
            // one rather than of the argument.
            if (ops[1].reg.isVirtual() && hasSingleDefinition(ops[1].reg) && !info.hasOriginReg)
            {
                info.hasOriginReg = true;
                info.originReg    = ops[1].reg;
            }

            const bool           wide  = inst.op == MicroInstrOpcode::LoadRegReg && ops[2].opBits >= MicroOpBits::B128;
            const SanitizerValue upper = wide ? getUpperReg(state, ops[1].reg) : SanitizerValue{};
            setReg(state, ops[0].reg, info);
            if (wide)
                setUpperReg(state, ops[0].reg, upper);
            return;
        }

        case MicroInstrOpcode::LoadAddrRegMem:
        {
            // An address formed from a pointer still addresses the same object, so the
            // pointer provenance travels with it even though the value origin does not: the
            // result no longer holds what the slot holds. It is carried after the value is
            // written, because writing a value replaces the whole entry.
            const PointerOrigin carried = takePointerOrigin(state, ops[1].reg);

            const SanitizerValue baseValue = getReg(state, ops[1].reg);
            if (baseValue.isStackAddr())
            {
                const int64_t slot = baseValue.stackOffset + static_cast<int64_t>(ops[3].valueU64);
                // The formed address starts the object being addressed: that is the
                // origin, unless the base already carries one (derived pointer).
                const int64_t origin = baseValue.hasStackOrigin() ? baseValue.stackOrigin : slot;
                setRegValue(state, ops[0].reg, SanitizerValue::makeStackAddr(slot, origin, baseValue.movedBorrow));
            }
            else if (baseValue.isZero())
                setRegValue(state, ops[0].reg, SanitizerValue::makeConstant(0)); // zero-derived
            else if (baseValue.kind == SanitizerValueKind::GlobalAddr)
                setRegValue(state, ops[0].reg, SanitizerValue::makeGlobalAddr());
            else
                setRegValue(state, ops[0].reg, {});
            applyPointerOrigin(state, ops[0].reg, carried);

            // Forming a field's address keeps which object it belongs to, so the read
            // that follows names the same place the release did.
            SanitizerLocation formed;
            if (resolveAccessLocation(formed, state, ops[1].reg, static_cast<int64_t>(ops[3].valueU64)))
            {
                SanitizerRegInfo formedInfo;
                if (const SanitizerRegInfo* existing = findReg(state, ops[0].reg))
                    formedInfo = *existing;
                formedInfo.hasAddressLocation = true;
                formedInfo.addressLocation    = formed;
                setReg(state, ops[0].reg, formedInfo);
            }
            return;
        }

        case MicroInstrOpcode::LoadAddrAmcRegMem:
        {
            const PointerOrigin carried = takePointerOrigin(state, ops[1].reg);

            // ops: [dst, base, mulReg, opBitsDst, opBitsValue, mulValue, addValue].
            // Indexed addressing 'base + index*scale + disp': with a provable constant
            // index the resulting frame offset is exact, and the base keeps the origin.
            const SanitizerValue baseValue = getReg(state, ops[1].reg);
            const SanitizerValue idxValue  = getReg(state, ops[2].reg);
            if (baseValue.isStackAddr() && idxValue.isConstant())
            {
                const int64_t offset = baseValue.stackOffset + static_cast<int64_t>(idxValue.constant * ops[5].valueU64 + ops[6].valueU64);
                const int64_t origin = baseValue.hasStackOrigin() ? baseValue.stackOrigin : baseValue.stackOffset;
                setRegValue(state, ops[0].reg, SanitizerValue::makeStackAddr(offset, origin, baseValue.movedBorrow));
            }
            else if (baseValue.kind == SanitizerValueKind::GlobalAddr)
            {
                // Global storage does not move, so an element of it is still global
                // storage - which is what says it never came from an allocator.
                setRegValue(state, ops[0].reg, SanitizerValue::makeGlobalAddr());
            }
            else
            {
                // A dynamic index leaves an address the engine can no longer name a slot
                // for: what it addresses is out of reach from here on.
                markFrameObjectEscaped(state, baseValue);
                // The new register can still address a captured object field. Forget
                // that copy before a later store mistakes the new base for a disjoint one.
                state.aliasPtrLocations.clear();
                setRegValue(state, ops[0].reg, baseValue.isKnownNonZero() ? SanitizerValue::makeNonZero() : SanitizerValue{});
            }
            applyPointerOrigin(state, ops[0].reg, carried);
            return;
        }

        case MicroInstrOpcode::LoadRegMem:
        case MicroInstrOpcode::LoadVecRegMem:
        case MicroInstrOpcode::LoadSignedExtRegMem:
        case MicroInstrOpcode::LoadZeroExtRegMem:
        case MicroInstrOpcode::LoadAmcRegMem:
        case MicroInstrOpcode::LoadSignedExtAmcRegMem:
        case MicroInstrOpcode::LoadZeroExtAmcRegMem:
        {
            // A known indexed address names the same slot as a plain address. Both
            // forms retain its value, pointer provenance and wide-copy lanes.
            const bool indexed         = inst.op == MicroInstrOpcode::LoadAmcRegMem || inst.op == MicroInstrOpcode::LoadSignedExtAmcRegMem || inst.op == MicroInstrOpcode::LoadZeroExtAmcRegMem;
            const bool signedExtension = inst.op == MicroInstrOpcode::LoadSignedExtRegMem || inst.op == MicroInstrOpcode::LoadSignedExtAmcRegMem;
            const bool extension       = signedExtension || inst.op == MicroInstrOpcode::LoadZeroExtRegMem || inst.op == MicroInstrOpcode::LoadZeroExtAmcRegMem;
            int64_t    slot            = 0;
            if (resolveAccessStackSlot(slot, state, inst, def, ops))
            {
                const uint32_t   loadBits = getNumBits(ops[indexed ? (extension ? 4 : 3) : (extension ? 3 : 2)].opBits);
                const bool       wide     = loadBits >= 128;
                SanitizerRegInfo info;
                if (wide)
                    info.value = getStackLane(state, slot);
                else
                {
                    const SanitizerValue* stored = state.stack.find(slot);
                    info.value                   = stored ? *stored : SanitizerValue{};
                    if (info.value.storedBytes && static_cast<uint32_t>(info.value.storedBytes) * 8 < loadBits)
                        info.value = {};
                    else if (loadBits < 64)
                    {
                        if (info.value.isConstant())
                            info.value.constant &= (1ULL << loadBits) - 1;
                        else
                            info.value = {};
                    }
                    info.value.storedBytes = 0;
                }
                info.hasOriginSlot        = true;
                info.originSlot           = slot;
                info.originSlotBits       = static_cast<uint8_t>(std::min(loadBits, 128u));
                info.hasPointerOriginSlot = true;
                info.pointerOriginSlot    = slot;

                // A released owning field sits in an object callees were handed, whose
                // slots are no stable name for a copy: the value itself carries the fact.
                if (const auto released = state.freedPtrSlots.find(slot); released != state.freedPtrSlots.end() && loadBits == 64 && frameObjectReachable(state, slot))
                {
                    info.releasedPointer = true;
                    info.releasedOrigin  = released->second;
                }

                if (const auto alias = state.aliasPtrLocations.find(slot); alias != state.aliasPtrLocations.end())
                {
                    info.hasOriginLocation = true;
                    info.originLocation    = alias->second;
                    if (const auto* released = state.findFreedPtrLocation(alias->second))
                    {
                        info.releasedPointer = true;
                        info.releasedOrigin  = *released;
                    }
                }

                // A full load of a non-null pointer keeps its declared contract through
                // an inline binding whose parameter type is nullable. Keep concrete
                // values (including an unsafe zero) ahead of that type information.
                if (needsReleaseProvenance_ && loadBits == 64 && info.value.kind == SanitizerValueKind::Unknown)
                {
                    const TypeInfo* type = stackSlotPointerType(slot);
                    if (type && type->isAnyPointer() && !type->isNullable())
                        info.value = SanitizerValue::makeNonZero();
                }

                if (info.value.isConstant() && extension)
                {
                    const uint32_t srcBits = getNumBits(ops[indexed ? 4 : 3].opBits);
                    if (srcBits && srcBits < 64)
                    {
                        const uint64_t mask = (1ULL << srcBits) - 1;
                        uint64_t       v    = info.value.constant & mask;
                        if (signedExtension && (v >> (srcBits - 1)) & 1)
                            v |= ~mask;
                        info.value = SanitizerValue::makeConstant(v);
                    }
                }

                const SanitizerValue upper = wide ? getStackLane(state, slot + 8) : SanitizerValue{};
                setReg(state, ops[0].reg, info);
                if (wide)
                    setUpperReg(state, ops[0].reg, upper);
                return;
            }

            if (indexed)
            {
                setRegValue(state, ops[0].reg, {});
                return;
            }

            // Not the frame: the access still names one place, once the OBJECT is named
            // by where its pointer lives rather than by the register that happens to hold
            // it - the codegen reloads that pointer for every access.
            SanitizerRegInfo  locationInfo;
            SanitizerLocation location;
            if (resolveAccessLocation(location, state, ops[def.memBaseOperandIndex].reg, static_cast<int64_t>(ops[def.memOffsetOperandIndex].valueU64)) ||
                resolveGlobalRelocationLocation(location, inst, static_cast<int64_t>(ops[def.memOffsetOperandIndex].valueU64)))
            {
                locationInfo.hasOriginLocation = true;
                locationInfo.originLocation    = location;
                // A field loaded through a named pointer has the same declared
                // contract as a field in the frame, even after inline widening.
                const MicroOpBits loadBits = ops[extension ? 3 : 2].opBits;
                if (needsReleaseProvenance_ && loadBits == MicroOpBits::B64 && location.fromSlot && location.offset >= 0)
                {
                    const TypeInfo* ownerType = stackSlotPointerType(location.slot);
                    if (ownerType && ownerType->isPointerOrReference())
                    {
                        const TypeInfo* type = declaredPointerType(ownerType->payloadTypeRef(), static_cast<uint64_t>(location.offset));
                        if (type && type->isAnyPointer() && !type->isNullable())
                            locationInfo.value = SanitizerValue::makeNonZero();
                    }
                }
                if (const auto* released = state.findFreedPtrLocation(location))
                {
                    locationInfo.releasedPointer = true;
                    locationInfo.releasedOrigin  = *released;
                }
            }

            setReg(state, ops[0].reg, locationInfo);
            return;
        }

        case MicroInstrOpcode::LoadAmcMemReg:
        {
            const SanitizerValue value = getReg(state, ops[2].reg);
            const bool           wide  = ops[4].opBits >= MicroOpBits::B128;
            const SanitizerValue upper = wide ? getUpperReg(state, ops[2].reg) : SanitizerValue{};
            markFrameObjectEscaped(state, value);
            markFrameObjectEscaped(state, upper);

            int64_t slot = 0;
            if (resolveAccessStackSlot(slot, state, inst, def, ops))
            {
                setStackValue(state, slot, value, wide ? 8 : static_cast<uint8_t>(getNumBits(ops[4].opBits) / 8));
                if (wide)
                    setStackValue(state, slot + 8, upper, 8);
                recordSlotCopy(state, slot, ops[2].reg, ops[4].opBits);
            }
            return;
        }

        case MicroInstrOpcode::LoadMemReg:
        case MicroInstrOpcode::StoreVolatileMemReg:
        case MicroInstrOpcode::StoreVecMemReg:
        {
            // Whatever the destination is, an address written to memory can be read back
            // anywhere, so the object it names stops being out of reach.
            const SanitizerValue value = getReg(state, ops[1].reg);
            const bool           wide  = ops[2].opBits >= MicroOpBits::B128;
            const SanitizerValue upper = wide ? getUpperReg(state, ops[1].reg) : SanitizerValue{};
            markFrameObjectEscaped(state, value);
            markFrameObjectEscaped(state, upper);

            int64_t slot = 0;
            if (resolveStackSlot(state, ops[0].reg, ops[3].valueU64, slot))
            {
                // Keep the first two tracked qwords. The full write invalidates
                // previous facts for every other byte before this transfer.
                setStackValue(state, slot, value, wide ? 8 : static_cast<uint8_t>(getNumBytes(ops[2].opBits)));
                if (wide)
                    setStackValue(state, slot + 8, upper, 8);
                recordSlotCopy(state, slot, ops[1].reg, ops[2].opBits);
            }
            return;
        }

        case MicroInstrOpcode::LoadMemImm:
        {
            int64_t slot = 0;
            if (resolveStackSlot(state, ops[0].reg, ops[2].valueU64, slot))
                setStackValue(state, slot, SanitizerValue::makeConstant(ops[3].valueU64), static_cast<uint8_t>(getNumBits(ops[1].opBits) / 8));
            return;
        }

        case MicroInstrOpcode::OpBinaryRegImm:
        {
            const MicroReg       reg      = ops[0].reg;
            const SanitizerValue cur      = getReg(state, reg);
            const uint64_t       imm      = ops[3].valueU64;
            const bool           isAddSub = ops[2].microOp == MicroOp::Add || ops[2].microOp == MicroOp::Subtract;
            if (isAddSub && cur.isZero())
                setRegValue(state, reg, SanitizerValue::makeConstant(0));
            else if (ops[2].microOp == MicroOp::Add && cur.isStackAddr())
                setRegValue(state, reg, SanitizerValue::makeStackAddr(cur.stackOffset + static_cast<int64_t>(imm), cur.stackOrigin, cur.movedBorrow));
            else if (ops[2].microOp == MicroOp::Add && cur.kind == SanitizerValueKind::Constant)
                setRegValue(state, reg, SanitizerValue::makeConstant(cur.constant + imm));
            else if (ops[2].microOp == MicroOp::Subtract && cur.isStackAddr())
                setRegValue(state, reg, SanitizerValue::makeStackAddr(cur.stackOffset - static_cast<int64_t>(imm), cur.stackOrigin, cur.movedBorrow));
            else if (ops[2].microOp == MicroOp::Subtract && cur.kind == SanitizerValueKind::Constant)
                setRegValue(state, reg, SanitizerValue::makeConstant(cur.constant - imm));
            else if (isAddSub && cur.kind == SanitizerValueKind::GlobalAddr)
                setRegValue(state, reg, SanitizerValue::makeGlobalAddr(cur.constant));
            else
            {
                markFrameObjectEscaped(state, cur);
                setRegValue(state, reg, {});
            }
            return;
        }

        case MicroInstrOpcode::OpBinaryRegReg:
        {
            // ops: [dst (use+def), src, opBits, microOp]. The instruction defines the CPU
            // flags, so the compare-subject tracking is reset like the default path does.
            state.flagsSubject = MicroReg::invalid();

            if (ops[3].microOp == MicroOp::ConvertFloatToFloat)
            {
                // Float width conversion (cvtss2sd / cvtsd2ss); opBits is the SOURCE
                // width. A tracked constant is converted so float constants keep flowing
                // (this is how a float literal reaches its use: LoadRegImm f64 bits, then
                // a convert to the destination width).
                const SanitizerValue src = getReg(state, ops[1].reg);
                if (src.kind == SanitizerValueKind::Constant && ops[2].opBits == MicroOpBits::B64)
                {
                    const auto narrowed = static_cast<float>(std::bit_cast<double>(src.constant));
                    setRegValue(state, ops[0].reg, SanitizerValue::makeConstant(std::bit_cast<uint32_t>(narrowed)));
                }
                else if (src.kind == SanitizerValueKind::Constant && ops[2].opBits == MicroOpBits::B32)
                {
                    const auto widened = static_cast<double>(std::bit_cast<float>(static_cast<uint32_t>(src.constant)));
                    setRegValue(state, ops[0].reg, SanitizerValue::makeConstant(std::bit_cast<uint64_t>(widened)));
                }
                else
                    setRegValue(state, ops[0].reg, {});
                return;
            }

            if (ops[3].microOp == MicroOp::Move)
            {
                setRegValue(state, ops[0].reg, getReg(state, ops[1].reg));
                return;
            }

            markFrameObjectEscaped(state, getReg(state, ops[0].reg));
            markFrameObjectEscaped(state, getReg(state, ops[1].reg));
            setRegValue(state, ops[0].reg, {});
            return;
        }

        case MicroInstrOpcode::CmpRegImm:
        {
            const auto left = getReg(state, ops[0].reg);
            if (left.isConstant() && !ops[0].reg.isAnyFloat())
                state.comparison = MicroCompare::evaluate(left.constant, ops[2].valueU64, ops[1].opBits);
            state.flagsSubject = ops[2].valueU64 == 0 ? ops[0].reg : MicroReg::invalid();
            state.flagsBits    = static_cast<uint8_t>(getNumBits(ops[1].opBits));
            return;
        }

        case MicroInstrOpcode::CmpRegReg:
        {
            const auto left  = getReg(state, ops[0].reg);
            const auto right = getReg(state, ops[1].reg);
            if (left.isConstant() && right.isConstant() && !ops[0].reg.isAnyFloat() && !ops[1].reg.isAnyFloat())
                state.comparison = MicroCompare::evaluate(left.constant, right.constant, ops[2].opBits);
            state.flagsBits = static_cast<uint8_t>(getNumBits(ops[2].opBits));
            if (getReg(state, ops[1].reg).isZero())
                state.flagsSubject = ops[0].reg;
            else if (getReg(state, ops[0].reg).isZero())
                state.flagsSubject = ops[1].reg;
            else
                state.flagsSubject = MicroReg::invalid();
            return;
        }

        case MicroInstrOpcode::SetCondReg:
        {
            SanitizerRegInfo info;
            bool             taken = false;
            if (state.comparison.tryCondition(taken, ops[1].cpuCond))
            {
                info.value = SanitizerValue::makeConstant(taken);
                setReg(state, ops[0].reg, info);
                return;
            }
            const SanitizerRegInfo* subject       = state.flagsSubject.isValid() ? findReg(state, state.flagsSubject) : nullptr;
            bool                    trueIfZero    = false;
            bool                    subjectIsZero = false;
            if (subject && condIsZeroTest(ops[1].cpuCond, trueIfZero) && subject->value.tryZeroTest(subjectIsZero, state.flagsBits))
            {
                info.value = SanitizerValue::makeConstant(trueIfZero == subjectIsZero);
                setReg(state, ops[0].reg, info);
                return;
            }
            GuardSlot guard;
            if (subject && condIsZeroTest(ops[1].cpuCond, trueIfZero) && resolveGuardSlot(guard, *subject, state.flagsBits))
            {
                info.hasZeroTest        = true;
                info.zeroTestSlot       = guard.offset;
                info.zeroTestSlotBits   = guard.bits;
                info.zeroTestTrueIfZero = trueIfZero == guard.zeroIfSubjectZero;
            }
            setReg(state, ops[0].reg, info);
            return;
        }

        default:
            break;
    }

    if (def.flags.has(MicroInstrFlagsE::IsCallInstruction))
    {
        if (inst.compilerSafetyCall)
        {
            // Instrumentation cannot mutate a source local or its pointees on a
            // returning path. Its ABI still clobbers physical registers and flags.
            state.regs.eraseIf([](uint32_t reg, const SanitizerRegInfo&) { return !MicroReg::fromPacked(reg).isVirtual(); });
            state.upperRegValues.eraseIf([](const auto& entry) { return !MicroReg::fromPacked(entry.first).isVirtual(); });
            state.flagsSubject = MicroReg::invalid();
            return;
        }
        const auto pendingRelease = state.pendingReleaseLocation;
        const auto pendingOrigin  = state.pendingReleaseOrigin;
        state.pendingReleaseLocation.reset();
        state.pendingReleaseOrigin    = {};
        const auto callConvKind       = ops ? ops[def.callConvIndex].callConv : CallConvKind::Swag;
        const bool keepPendingRelease = pendingRelease && !locationOwnerPassed(state, *pendingRelease, callConvKind);
        // A callee with a FREES summary invalidates what its marked arguments point
        // to: remember the slots those pointers were loaded from, BEFORE the clobber
        // wipe erases the argument registers.
        SmallVector<int64_t>           newlyFreed;
        SmallVector<MicroReg>          newlyFreedRegs;
        SmallVector<SanitizerLocation> newlyFreedLocations;
        SmallVector<int64_t>           newlyFreedOwnedFields;
        const auto*                    calleeFn  = transferCallTarget_ ? transferCallTarget_->safeCast<SymbolFunction>() : nullptr;
        const uint64_t                 freesMask = calleeFn ? calleeFn->freesParamsMask() : 0;
        if (freesMask && ops)
        {
            for (uint64_t remaining = freesMask; remaining; remaining &= remaining - 1)
            {
                const size_t i = std::countr_zero(remaining);
                MicroReg     argReg;
                if (!callParameterRegister(argReg, *calleeFn, ops[0].callConv, i))
                    continue;
                const SanitizerRegInfo* argInfo = findReg(state, argReg);
                if (!argInfo)
                    continue;
                if (argInfo->hasOriginSlot)
                    appendAliasClass(newlyFreed, state, argInfo->originSlot);

                // A pointer with no frame slot of its own - a parameter, above all - is
                // named by the register holding it, which the allocator keeps live across
                // the call. The mark goes on the virtual source, not on the argument
                // register the call is about to clobber.
                if (argInfo->hasOriginReg)
                    newlyFreedRegs.push_back(argInfo->originReg);
                else if (argReg.isVirtual())
                    newlyFreedRegs.push_back(argReg);

                // A pointer this call releases that lived in an object rather than in the
                // frame. A callee handed that object as well can put a live pointer back
                // where this one was, so the release says nothing then.
                if (!argInfo->hasOriginLocation)
                    continue;

                if (!locationOwnerPassed(state, argInfo->originLocation, callConvKind))
                    newlyFreedLocations.push_back(argInfo->originLocation);
            }
        }

        // Field effects keep the carrier itself live while recording the fate of
        // the pointer value it held. A write summary means the post-call field may
        // contain a replacement, but copies made before the call are still stale.
        if (calleeFn && ops)
        {
            const auto applyFieldEffects = [&](std::span<const SymbolFunction::ReturnFieldBorrow> effects) {
                for (const auto& effect : effects)
                {
                    MicroReg argReg;
                    if (!callParameterRegister(argReg, *calleeFn, ops[0].callConv, effect.paramIndex))
                        continue;
                    const SanitizerRegInfo* argInfo = findReg(state, argReg);
                    if (!argInfo)
                        continue;

                    SanitizerLocation fieldLocation;
                    bool              haveLocation = false;
                    const TypeInfo&   paramType    = ctx().typeMgr().unwrapAliasEnumTypeOrSelf(ctx(), calleeFn->parameters()[effect.paramIndex]->typeRef());
                    if (!paramType.isPointerOrReference())
                        continue;
                    const TypeInfo& payloadType = ctx().typeMgr().unwrapAliasEnumTypeOrSelf(ctx(), paramType.payloadTypeRef());
                    if (!payloadType.isStruct())
                        continue;
                    const SymbolStruct&   payloadStruct = payloadType.payloadSymStruct();
                    const SymbolVariable* field         = nullptr;
                    for (const SymbolVariable* candidate : payloadStruct.fields())
                    {
                        if (candidate && candidate->name(ctx()) == effect.fieldName)
                        {
                            field = candidate;
                            break;
                        }
                    }
                    if (!field)
                        continue;

                    // A type with its own drop can release a field under a condition the summary does
                    // not carry, so its fields are left alone unless the declaration says the field
                    // owns its pointee: 'Swag.Owns' makes a release of it final.
                    if ((payloadStruct.opDrop() || payloadStruct.hasDynamicStorage()) && !field->attributes().hasRtFlag(RtAttributeFlagsE::Owns))
                        continue;

                    if (argInfo->value.isStackAddr())
                    {
                        fieldLocation.fromSlot = true;
                        fieldLocation.slot     = argInfo->value.stackOffset;
                        fieldLocation.offset   = field->offset();
                        haveLocation           = true;
                    }
                    else if (argInfo->hasOriginSlot)
                    {
                        fieldLocation.fromSlot = true;
                        fieldLocation.slot     = argInfo->originSlot;
                        fieldLocation.offset   = field->offset();
                        haveLocation           = true;
                    }
                    else if (argInfo->hasAddressLocation)
                    {
                        fieldLocation = argInfo->addressLocation;
                        fieldLocation.offset += field->offset();
                        haveLocation = true;
                    }
                    if (!haveLocation)
                        continue;

                    // A plain aggregate copy can put the pointer field in a second frame
                    // slot. The slot-copy relation is independent of the receiver's
                    // address: releasing this field invalidates every copied field that
                    // still carries the same pointer, even when the callee clears only
                    // the receiver it was passed.
                    if (fieldLocation.fromSlot)
                    {
                        SmallVector<int64_t> fieldAliases;
                        const int64_t        fieldSlot = fieldLocation.slot + fieldLocation.offset;
                        appendAliasClass(fieldAliases, state, fieldSlot);
                        for (const int64_t alias : fieldAliases)
                            if (alias != fieldSlot)
                                newlyFreed.push_back(alias);
                    }

                    state.regs.forEach([&](uint32_t packed, const SanitizerRegInfo& info) {
                        if (info.hasOriginLocation && info.originLocation == fieldLocation)
                        {
                            newlyFreedRegs.push_back(MicroReg::fromPacked(packed));
                        }
                    });
                    for (const auto& [slot, location] : state.aliasPtrLocations)
                        if (location == fieldLocation)
                            appendAliasClass(newlyFreed, state, slot);
                    // A method of a type with a drop commonly releases through a helper and
                    // then clears or refills the field itself. Its summary keeps the release
                    // and the write without their order, so the field is left alone.
                    const bool ownerRewrites = (payloadStruct.opDrop() || payloadStruct.hasDynamicStorage()) &&
                                               calleeFn->hasPossiblyWrittenParamField(effect.paramIndex, effect.fieldName);
                    if (!ownerRewrites && !calleeFn->hasResetParamField(effect.paramIndex, effect.fieldName))
                    {
                        newlyFreedLocations.push_back(fieldLocation);

                        // The field of an owner in this frame is a slot the caller reads
                        // directly. A callee handed the owner could have refilled it, which
                        // is why its slots are otherwise left alone; a summary that frees an
                        // owning field and neither writes nor resets it says it did not.
                        if (argInfo->value.isStackAddr() && field->attributes().hasRtFlag(RtAttributeFlagsE::Owns))
                            newlyFreedOwnedFields.push_back(fieldLocation.slot + fieldLocation.offset);
                    }
                }
            };
            applyFieldEffects(calleeFn->freedParamFields());
            applyFieldEffects(calleeFn->importedFreedParamFields());

            for (const SymbolVariable* global : calleeFn->freedGlobals())
            {
                if (!global)
                    continue;

                const uint64_t          relocationKind = global->globalStorageKind() == DataSegmentKind::GlobalInit
                                                             ? static_cast<uint64_t>(MicroRelocation::Kind::GlobalInitAddress)
                                                             : static_cast<uint64_t>(MicroRelocation::Kind::GlobalZeroAddress);
                const SanitizerLocation storageLocation{.basePacked = static_cast<uint32_t>(relocationKind), .slot = global->offset()};
                const SanitizerLocation summaryLocation = globalKeyLocation(global->getFullScopedName(ctx()).view());
                state.regs.forEach([&](uint32_t packed, const SanitizerRegInfo& info) {
                    if (info.hasOriginLocation && (info.originLocation == storageLocation || info.originLocation == summaryLocation))
                        newlyFreedRegs.push_back(MicroReg::fromPacked(packed));
                });
                for (const auto& [slot, origin] : state.aliasPtrLocations)
                    if (origin == storageLocation || origin == summaryLocation)
                        appendAliasClass(newlyFreed, state, slot);

                if (calleeFn->hasResetGlobal(global->getFullScopedName(ctx()).view()))
                {
                    state.aliasPtrLocations.eraseIf([&](const auto& entry) { return entry.second == storageLocation || entry.second == summaryLocation; });
                    if (state.freedPtrLocations)
                    {
                        state.freedPtrLocations->erase(storageLocation);
                        state.freedPtrLocations->erase(summaryLocation);
                    }
                }
                else
                {
                    newlyFreedLocations.push_back(storageLocation);
                    newlyFreedLocations.push_back(summaryLocation);
                }
            }

            for (const std::string& key : calleeFn->importedFreeGlobalKeys())
            {
                const SanitizerLocation location = globalKeyLocation(key);
                state.regs.forEach([&](uint32_t packed, const SanitizerRegInfo& info) {
                    if (info.hasOriginLocation && info.originLocation == location)
                        newlyFreedRegs.push_back(MicroReg::fromPacked(packed));
                });
                for (const auto& [slot, origin] : state.aliasPtrLocations)
                    if (origin == location)
                        appendAliasClass(newlyFreed, state, slot);

                if (calleeFn->hasResetGlobal(key))
                {
                    state.aliasPtrLocations.eraseIf([&](const auto& entry) { return entry.second == location; });
                    if (state.freedPtrLocations)
                        state.freedPtrLocations->erase(location);
                }
                else
                    newlyFreedLocations.push_back(location);
            }
        }
        const auto callMayWriteLocation = [&](const SanitizerLocation& location) {
            if (!calleeFn || !calleeFn->hasCompleteParamFieldWriteSummary() || !ops)
                return true;

            const auto& parameters = calleeFn->parameters();
            for (size_t i = 0; i < parameters.size(); ++i)
            {
                if (!parameters[i] || !parameters[i]->typeRef().isValid())
                    continue;
                const TypeInfo& paramType = ctx().typeMgr().unwrapAliasEnumTypeOrSelf(ctx(), parameters[i]->typeRef());
                if (!paramType.isPointerOrReference())
                    continue;
                const TypeInfo& payloadType = ctx().typeMgr().unwrapAliasEnumTypeOrSelf(ctx(), paramType.payloadTypeRef());
                if (!payloadType.isStruct())
                    continue;

                MicroReg argReg;
                if (!callParameterRegister(argReg, *calleeFn, ops[0].callConv, i))
                    continue;
                const SanitizerRegInfo* argInfo = findReg(state, argReg);
                if (!argInfo)
                    continue;

                for (const SymbolVariable* field : payloadType.payloadSymStruct().fields())
                {
                    if (!field)
                        continue;
                    SanitizerLocation fieldLocation;
                    bool              haveLocation = false;
                    if (argInfo->value.isStackAddr())
                    {
                        fieldLocation.fromSlot = true;
                        fieldLocation.slot     = argInfo->value.stackOffset;
                        fieldLocation.offset   = field->offset();
                        haveLocation           = true;
                    }
                    else if (argInfo->hasOriginSlot)
                    {
                        fieldLocation.fromSlot = true;
                        fieldLocation.slot     = argInfo->originSlot;
                        fieldLocation.offset   = field->offset();
                        haveLocation           = true;
                    }
                    else if (argInfo->hasAddressLocation)
                    {
                        fieldLocation = argInfo->addressLocation;
                        fieldLocation.offset += field->offset();
                        haveLocation = true;
                    }
                    if (haveLocation && fieldLocation == location)
                        return calleeFn->hasPossiblyWrittenParamField(i, field->name(ctx()));
                }
            }
            return true;
        };
        state.aliasPtrLocations.eraseIf([&](const auto& entry) {
            return locationOwnerPassed(state, entry.second, callConvKind) && callMayWriteLocation(entry.second);
        });

        // A callee releasing the pointer STORED in the box it is handed leaves the box to
        // the callee, which may refill it: what is proven released is every other copy
        // of the pointer the box held - the frame slots and the virtual register proven
        // to hold the same value.
        const uint64_t freesIndirectMask = calleeFn ? calleeFn->freesIndirectParamsMask() : 0;
        if (freesIndirectMask && ops)
        {
            for (uint64_t remaining = freesIndirectMask; remaining; remaining &= remaining - 1)
            {
                const size_t i = std::countr_zero(remaining);
                MicroReg     argReg;
                if (!callParameterRegister(argReg, *calleeFn, ops[0].callConv, i))
                    continue;
                const SanitizerValue box = getReg(state, argReg);
                if (!box.isStackAddr())
                    continue;

                SmallVector<int64_t> copies;
                appendAliasClass(copies, state, box.stackOffset);
                for (const int64_t slot : copies)
                {
                    if (slot != box.stackOffset)
                        newlyFreed.push_back(slot);
                    const auto reg = state.aliasPtrRegs.find(slot);
                    if (reg != state.aliasPtrRegs.end())
                        newlyFreedRegs.push_back(reg->second);
                }
            }
        }

        // Calls clobber caller-saved registers and may mutate escaped locals. A callee
        // reaches a frame slot only through a pointer to it, so what it cannot address it
        // cannot reassign: a release proven before an ordinary call still holds after it,
        // which is the shape almost every real use-after-free has.
        SmallVector<int64_t> addressedByCallee;
        markEscapesFromCallArguments(addressedByCallee, state, ops ? ops[def.callConvIndex].callConv : CallConvKind::Swag);

        // A virtual register is a value the allocator keeps live across the call, and an
        // address formed from the frame is a function of a frame pointer the call
        // preserves. The codegen caches those address registers and reuses them after the
        // call, so dropping them would leave every local but the one at frame offset zero
        // unnameable from there on - which is exactly where a release and its use are
        // separated by an ordinary call. Everything else goes: a physical register is
        // clobbered, and what a register said about the CONTENT of a slot no longer holds
        // once the callee may have written it.
        state.regs.eraseIf([](uint32_t reg, const SanitizerRegInfo& info) { return !MicroReg::fromPacked(reg).isVirtual() || (!info.value.isStackAddr() && !info.releasedPointer); });
        state.upperRegValues.eraseIf([](const auto& entry) { return !MicroReg::fromPacked(entry.first).isVirtual() || !entry.second.isStackAddr(); });
        state.regs.forEach([](uint32_t, SanitizerRegInfo& info) {
            info = SanitizerRegInfo{.value = info.value, .releasedPointer = info.releasedPointer, .releasedOrigin = info.releasedOrigin};
        });

        for (const MicroReg reg : newlyFreedRegs)
        {
            SanitizerRegInfo info;
            if (const SanitizerRegInfo* existing = findReg(state, reg))
                info = *existing;
            info.releasedPointer = true;
            info.releasedOrigin  = inst.debugSourceInfo.sourceCodeRef;
            setReg(state, reg, info);
        }
        if (calleeFn)
        {
            const auto returned = calleeFn->returnGlobalKeys();
            const auto imported = calleeFn->importedReturnGlobalKeys();
            if (returned.size() == 1 || imported.size() == 1)
            {
                SanitizerRegInfo info;
                info.hasOriginLocation = true;
                info.originLocation    = globalKeyLocation(returned.size() == 1 ? returned.front() : imported.front());
                setReg(state, CallConv::get(callConvKind).intReturn, info);
            }
        }
        state.stack.clear();
        forgetReachableLifecycleFacts(state);
        state.flagsSubject = MicroReg::invalid();

        // A callee can write through any pointer it is handed, so nothing said about an
        // object survives a call - the release below re-states what this one just did.
        if (newlyFreedLocations.empty() && !keepPendingRelease)
        {
            if (state.freedPtrLocations)
            {
                std::erase_if(*state.freedPtrLocations, [](const auto& entry) { return !isGlobalStorageLocation(entry.first); });
                if (state.freedPtrLocations->empty())
                    state.freedPtrLocations.reset();
            }
        }
        else
        {
            if (!state.freedPtrLocations)
                state.freedPtrLocations.emplace();
            std::erase_if(*state.freedPtrLocations, [](const auto& entry) { return !isGlobalStorageLocation(entry.first); });
            for (const auto& location : newlyFreedLocations)
                (*state.freedPtrLocations)[location] = inst.debugSourceInfo.sourceCodeRef;
            if (keepPendingRelease)
                (*state.freedPtrLocations)[*pendingRelease] = pendingOrigin;
        }

        // A callee handed both a pointer to release and the storage that holds it can put
        // a live address back where the released one was: what it can reassign, it did
        // not leave released.
        for (const int64_t slot : newlyFreed)
        {
            const LocalSlotExtent* extent = findLocalSlot(slot);
            if (extent && std::ranges::find(addressedByCallee, extent->start) != addressedByCallee.end())
                continue;
            state.freedPtrSlots.insertOrAssign(slot, inst.debugSourceInfo.sourceCodeRef);
            state.maybeFreedPtrSlots.insertOrAssign(slot, inst.debugSourceInfo.sourceCodeRef);
        }

        for (const int64_t slot : newlyFreedOwnedFields)
        {
            state.freedPtrSlots.insertOrAssign(slot, inst.debugSourceInfo.sourceCodeRef);
            state.maybeFreedPtrSlots.insertOrAssign(slot, inst.debugSourceInfo.sourceCodeRef);
        }
        return;
    }

    // Everything the switch above does not model: an address it reads is an address the
    // engine stops following.
    markEscapesFromValueOperands(state, inst, def, ops);

    if (def.flags.has(MicroInstrFlagsE::DefinesCpuFlags))
        state.flagsSubject = MicroReg::invalid();
    invalidateDefs(state, inst, def, ops);
}

void Sanitizer::invalidateDefs(SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops)
{
    const auto regCount = std::min(static_cast<size_t>(inst.numOperands), def.regModes.size());
    for (uint32_t i = 0; i < regCount; i++)
        if (def.regModes[i] == MicroInstrRegMode::Def || def.regModes[i] == MicroInstrRegMode::UseDef)
            setRegValue(state, ops[i].reg, {});
}

bool Sanitizer::condIsZeroTest(MicroCond cond, bool& outTrueIfZero)
{
    switch (cond)
    {
        case MicroCond::Equal:
        case MicroCond::Zero:
            outTrueIfZero = true;
            return true;
        case MicroCond::NotEqual:
        case MicroCond::NotZero:
            outTrueIfZero = false;
            return true;
        default:
            return false;
    }
}

// Conditional branch: narrow the tested slot on each edge, prune infeasible edges,
// and fall back to dropping provable zeros when it cannot be modelled.
void Sanitizer::propagateConditionalBranch(SanitizerState state, const MicroInstrOperand* ops, const MicroControlFlowGraph::EdgeList& succs, SmallVector<uint32_t, 32>& worklist)
{
    bool taken = false;
    if (state.comparison.tryCondition(taken, ops[0].cpuCond))
    {
        state.comparison   = {};
        state.flagsSubject = MicroReg::invalid();
        propagate(std::move(state), succs[taken ? 0 : 1], worklist);
        return;
    }

    const bool              hasSubject   = state.flagsSubject.isValid();
    const SanitizerRegInfo* subject      = hasSubject ? findReg(state, state.flagsSubject) : nullptr;
    const SanitizerValue    subjectValue = stackBaseReg_.isValid() && state.flagsSubject == stackBaseReg_ ? SanitizerValue::makeStackAddr(0) : subject ? subject->value
                                                                                                                                                       : SanitizerValue{};

    bool       condTrueIfSubjectZero = false;
    const bool isZeroTest            = hasSubject && condIsZeroTest(ops[0].cpuCond, condTrueIfSubjectZero);
    if (isZeroTest)
    {
        // A zero-test whose subject value the state already proves decides the branch:
        // only the feasible edge is explored. Inlining a constant null folds the guard
        // to a constant but leaves the guarded dereference as a not-yet-swept dead
        // block, and walking it would report code that can never execute. The compare
        // width matters: a non-null pointer can still have a zero low byte.
        bool provenZero = false;
        if (subjectValue.tryZeroTest(provenZero, state.flagsBits))
        {
            // successors = [taken (cond true), fallthrough (cond false)].
            const bool condIsTrue = condTrueIfSubjectZero == provenZero;
            state.flagsSubject    = MicroReg::invalid();
            propagate(std::move(state), succs[condIsTrue ? 0 : 1], worklist);
            return;
        }
    }

    GuardSlot guard;
    if (subject && isZeroTest && resolveGuardSlot(guard, *subject, state.flagsBits))
    {
        // successors = [taken (cond true), fallthrough (cond false)].
        queueRefined(state, succs[0], guard, condTrueIfSubjectZero == guard.zeroIfSubjectZero, worklist);
        queueRefined(std::move(state), succs[1], guard, (!condTrueIfSubjectZero) == guard.zeroIfSubjectZero, worklist);
        return;
    }

    // Unmodellable branch: keep exploring, but drop provable zeros only if the branch
    // actually tested a value against zero (the flags encode a zero-comparison), so
    // nothing is reported past a zero-guard we could not attribute to a slot (e.g.
    // `assume`). A comparison against a non-zero constant — such as the INT_MIN/-1
    // overflow checks the front end wraps every integer division in — does not constrain
    // zero-ness, so provable zeros must survive it (else no division-by-zero is caught).
    //
    // A subject the state already values exactly refines nothing either: the front end's
    // bound check compares a constant index against a constant count, and dropping every
    // zero across it took the index `table[0]` is written with along with it - which is
    // what made the first element of a local table, and only the first, unnameable.
    const bool dropAcrossEdge = hasSubject && !subjectValue.isConstant();
    if (dropAcrossEdge)
        dropZeros(state);
    state.flagsSubject = MicroReg::invalid();
    propagate(state, succs[0], worklist);
    propagate(std::move(state), succs[1], worklist);
}

bool Sanitizer::resolveGuardSlot(GuardSlot& out, const SanitizerRegInfo& subject, uint8_t bits)
{
    if (subject.hasZeroTest)
    {
        // subject is a bool == (slot is zero) when zeroTestTrueIfZero.
        // subject == 0 (false) ⇒ slot is zero iff !zeroTestTrueIfZero.
        out = {.offset = subject.zeroTestSlot, .bits = subject.zeroTestSlotBits, .zeroIfSubjectZero = !subject.zeroTestTrueIfZero};
        return true;
    }
    if (subject.hasOriginSlot && subject.originSlotBits && bits)
    {
        out = {.offset = subject.originSlot, .bits = std::min(bits, subject.originSlotBits), .zeroIfSubjectZero = true};
        return true;
    }
    return false;
}

void Sanitizer::queueRefined(SanitizerState state, uint32_t index, const GuardSlot& guard, bool slotIsZero, SmallVector<uint32_t, 32>& worklist)
{
    const SanitizerValue* stored  = state.stack.find(guard.offset);
    const SanitizerValue  current = stored ? *stored : SanitizerValue{};

    bool currentIsZero = false;
    if ((!current.storedBytes || current.storedBytes * 8 >= guard.bits) && current.tryZeroTest(currentIsZero, guard.bits) && slotIsZero != currentIsZero)
        return; // infeasible

    // A guard narrows an unknown value, but must retain any value already known,
    // including its storage width: later reloads and wide copies need the same fact.
    if (current.kind == SanitizerValueKind::Unknown)
    {
        auto refined        = slotIsZero ? SanitizerValue::makeConstant(0) : SanitizerValue::makeNonZero();
        refined.storedBytes = guard.bits / 8;
        state.stack.insertOrAssign(guard.offset, refined);
    }
    state.flagsSubject = MicroReg::invalid();
    propagate(std::move(state), index, worklist);
}

void Sanitizer::dropZeros(SanitizerState& state)
{
    state.regs.eraseIf([](uint32_t, SanitizerRegInfo& info) {
        if (info.value.isZero())
            info.value = {};
        return info == SanitizerRegInfo{};
    });
    state.stack.eraseIf([](int64_t, const SanitizerValue& value) { return value.isZero(); });
    state.upperRegValues.eraseIf([](const auto& entry) { return entry.second.isZero(); });
}

void Sanitizer::markMovedBorrows(SanitizerState& state, const int64_t slot, const uint64_t size)
{
    const auto contains = [slot, size](const int64_t offset) {
        return offset >= slot && static_cast<uint64_t>(offset - slot) < size;
    };
    const auto mark = [&](SanitizerValue& value) {
        if (value.isStackAddr() && (contains(value.stackOffset) || (value.hasStackOrigin() && contains(value.stackOrigin))))
            value.movedBorrow = true;
    };

    state.stack.forEach([&](int64_t, SanitizerValue& value) { mark(value); });
    for (auto& [_, value] : state.upperRegValues)
        mark(value);
    state.regs.forEach([&](uint32_t, SanitizerRegInfo& info) {
        // A compiler-created frame address is still usable for reinitialization.
        // Only register values read from pointer storage are old borrows here.
        if (info.hasPointerOriginSlot)
            mark(info.value);
    });
}

void Sanitizer::reportAccessToMovedRange(const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops, const SanitizerState& state, const DiagnosticId id)
{
    if (state.movedFrom.empty())
        return;

    uint8_t baseIndex = 0;
    if (!ops || !MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst.op, def))
        return;
    if (def.flags.has(MicroInstrFlagsE::WritesMemory) && !getReg(state, ops[baseIndex].reg).movedBorrow)
        return;
    int64_t slot = 0;
    if (!resolveAccessStackSlot(slot, state, inst, def, ops))
        return;

    const bool     readsVolatileMemory = inst.op == MicroInstrOpcode::LoadVolatileRegMem;
    const uint64_t accessSize          = def.flags.has(MicroInstrFlagsE::WritesMemory) && !readsVolatileMemory ? memoryWriteSize(inst, ops) : memoryReadSize(inst, ops);
    const int64_t  accessEnd           = slot + static_cast<int64_t>(accessSize);
    for (const auto& [rangeStart, range] : state.movedFrom)
    {
        const int64_t rangeEnd = rangeStart + static_cast<int64_t>(range.size);
        if (accessEnd <= rangeStart || slot >= rangeEnd)
            continue;

        std::array<ReportNote, 2> notes;
        size_t                    noteCount = 0;

        const SanitizerRegInfo* baseInfo  = findReg(state, ops[baseIndex].reg);
        const LocalSlotExtent*  movedSlot = findLocalSlot(rangeStart);
        const LocalSlotExtent*  viewSlot  = baseInfo && baseInfo->hasOriginSlot ? findLocalSlot(baseInfo->originSlot) : nullptr;
        if (viewSlot && movedSlot && viewSlot->sym && movedSlot->sym && viewSlot->sym != movedSlot->sym)
            notes[noteCount++] = {.source = viewSlot->sym->codeRef(), .id = DiagnosticId::sema_note_borrow_taken_here, .sym = viewSlot->sym};
        if (range.origin.isValid() && movedSlot && movedSlot->sym)
            notes[noteCount++] = {.source = range.origin, .id = DiagnosticId::sanity_note_move_origin, .sym = movedSlot->sym};

        report(inst, id, {}, std::span{notes.data(), noteCount});
        return;
    }
}

void Sanitizer::report(const MicroInstr& inst, DiagnosticId id)
{
    report(inst, id, {}, std::span<const ReportNote>{});
}

void Sanitizer::report(const MicroInstr& inst, DiagnosticId id, const SourceCodeRef& noteSource, DiagnosticId noteId)
{
    if (noteId == DiagnosticId::None || !noteSource.isValid())
    {
        report(inst, id);
        return;
    }

    const ReportNote note{.source = noteSource, .id = noteId};
    report(inst, id, {}, std::span{&note, 1});
}

void Sanitizer::report(const MicroInstr& inst, const DiagnosticId id, const std::string_view sym, const std::string_view what)
{
    report(inst, id, {.sym = sym, .what = what}, std::span<const ReportNote>{});
}

void Sanitizer::report(const MicroInstr& inst, DiagnosticId id, const ReportArguments& arguments, const std::span<const ReportNote> notes)
{
    const SourceCodeRef& codeRef  = inst.debugSourceInfo.sourceCodeRef;
    const WarningPolicy* policy   = context_.builder->sourceWarningPolicy(currentInstructionRef_);
    DiagnosticSeverity   severity = Diagnostic::diagIdSeverity(id);
    if (severity == DiagnosticSeverity::Warning)
    {
        WarningLevelQuery query;
        query.id       = id;
        query.cmdLine  = &ctx().cmdLine().warningPolicy;
        query.buildCfg = &ctx().compiler().warningPolicy();
        if (policy)
        {
            query.sourceBlanketLevel = policy->blanketLevel();
            query.sourceLevel        = policy->levelOf(id);
        }
        const WarningLevel level = resolveWarningLevel(query);
        if (level == WarningLevel::Disable)
            return;
        if (level == WarningLevel::Error)
            severity = DiagnosticSeverity::Error;
    }

    // The same source location can be reached by several paths and can lower to several
    // instructions; report each (location, diagnostic) pair once per effective severity.
    // A warning in one expansion cannot hide an error requested in another.
    const uint64_t key = (static_cast<uint64_t>(codeRef.srcViewRef.get()) << 40) ^ (static_cast<uint64_t>(codeRef.tokRef.get()) << 8) ^ static_cast<uint64_t>(id);
    reported_ |= severity == DiagnosticSeverity::Error;
    if (!reportedLocations_)
        reportedLocations_.emplace();
    const auto [found, inserted] = reportedLocations_->try_emplace(key, severity);
    if (!inserted && (found->second == severity || found->second == DiagnosticSeverity::Error))
        return;
    found->second = severity;

    ResolvedDebugSourceInfo resolved;
    if (!tryResolveDebugSourceInfo(*context_.taskContext, resolved, inst.debugSourceInfo))
        return;

    const FileRef fileRef = resolved.sourceFile ? resolved.sourceFile->ref() : FileRef::invalid();
    Diagnostic    diag    = Diagnostic::get(id, fileRef);
    if (policy && Diagnostic::diagIdSeverity(id) == DiagnosticSeverity::Warning)
        diag.setSourceWarningLevels(policy->blanketLevel(), policy->levelOf(id));
    if (!arguments.sym.empty())
        diag.last().addArgument(Diagnostic::ARG_SYM, arguments.sym);
    if (!arguments.what.empty())
        diag.last().addArgument(Diagnostic::ARG_WHAT, arguments.what);
    diag.last().addSpan(resolved.codeRange, "", severity);
    for (const ReportNote& note : notes)
    {
        ResolvedDebugSourceInfo resolvedNote;
        DebugSourceInfo         noteSourceInfo;
        noteSourceInfo.sourceCodeRef = note.source;
        if (tryResolveDebugSourceInfo(*context_.taskContext, resolvedNote, noteSourceInfo))
        {
            diag.addNote(note.id);
            if (note.sym)
                diag.last().addArgument(Diagnostic::ARG_SYM, note.sym->name(ctx()));
            diag.last().addSpan(resolvedNote.codeRange);
        }
    }
    diag.report(*context_.taskContext);
}

SWC_END_NAMESPACE();

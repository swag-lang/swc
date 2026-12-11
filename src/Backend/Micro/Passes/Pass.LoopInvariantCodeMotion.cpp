#include "pch.h"
#include "Backend/Micro/Passes/Pass.LoopInvariantCodeMotion.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroStorage.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/SmallVector.h"
#include "Support/Report/Assert.h"

// Loop-invariant code motion. See the header for the high-level contract.
//
// Operates on the per-instruction CFG exposed by the builder. A single run()
// hoists invariants out of every natural loop in the function, peeling one
// nesting level per internal round until a fixed point is reached, so the
// transform converges on its own rather than relying on the enclosing pre-RA
// optimization loop to re-run it (a large switch full of sibling loops would
// otherwise blow the pre-RA iteration cap).

SWC_BEGIN_NAMESPACE();

namespace
{

    using NaturalLoop          = MicroPassHelpers::NaturalLoop;
    using RegDefinitionSummary = MicroPassHelpers::RegDefinitionSummary;

    // Value-producing opcodes that never write memory or call. A flag-writing
    // clear additionally needs dead flags at both sites. Hoisting relocates its single
    // destination register. The vector forms are the three-operand ones that
    // write a destination they do not read: a lane broadcast, a shuffle, a
    // packed operation on invariant inputs.
    bool isEligibleOpcode(MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::ClearReg:
            case MicroInstrOpcode::LoadRegPtrImm:
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::VecUnaryAmcRegMem:
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::LoadVecRegMem:
            case MicroInstrOpcode::VecUnaryRegMem:
            case MicroInstrOpcode::VecShuffleRegRegImm:
            case MicroInstrOpcode::VecUnaryRegReg:
            case MicroInstrOpcode::OpBinaryRegRegImm:
            case MicroInstrOpcode::OpBinaryRegRegReg:
                return true;
            default:
                return false;
        }
    }

    // A materialization that pays for its register even with a single reader:
    // nonzero scalar float literals become constant loads during legalization,
    // while vectors need lane moves, shuffles or packed operations to rebuild.
    // This is a candidate even when a reader can fold a memory operand: a
    // retained value can remove that memory read from every loop iteration.
    bool isCostlyMaterialization(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (!ops || !ops[0].reg.isVirtualFloat())
            return false;

        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegImm:
                return (ops[1].opBits == MicroOpBits::B32 || ops[1].opBits == MicroOpBits::B64) && !ops[2].isImmediateZero();
            case MicroInstrOpcode::LoadRegReg:
                return ops[1].reg.isAnyInt();
            case MicroInstrOpcode::VecShuffleRegRegImm:
            case MicroInstrOpcode::VecUnaryRegReg:
            case MicroInstrOpcode::OpBinaryRegRegImm:
            case MicroInstrOpcode::OpBinaryRegRegReg:
                return true;
            default:
                return false;
        }
    }

    // Two-address compute opcodes (the destination is read-modify-write). They
    // never qualify alone: the incoming destination value is a use that changes
    // every iteration through the re-copy. They hoist only as the second half of
    // an adjacent copy+compute pair whose copy is hoisted with them, and since
    // they define CPU flags they additionally need flags to be dead both after
    // the compute and at the preheader insertion point.
    bool isEligiblePairedComputeOpcode(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::OpBinaryRegImm || op == MicroInstrOpcode::OpBinaryRegReg;
    }

    // The subset of eligible opcodes that dereference memory. Hoisting these
    // requires the extra alias + speculation guards.
    bool opcodeReadsMemory(MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::VecUnaryAmcRegMem:
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
            case MicroInstrOpcode::VecUnaryRegMem:
                return true;
            default:
                return false;
        }
    }

    // For every eligible memory-reading load and for every store opcode handled
    // below, the addressing base register is the first use operand.
    MicroReg firstUseReg(const MicroInstrUseDef& useDef)
    {
        return useDef.uses.empty() ? MicroReg::invalid() : useDef.uses[0];
    }

    // The relocated instructions a hoist may clone: the relocation patches a
    // global or constant address into a load, so the clone reads the same
    // location wherever it sits. A relocated address materialization stays
    // where it is: it is one dependency-free immediate the allocator would
    // re-make in the loop anyway, and hoisting it only costs a spill slot
    // (measured on sha256's round-constant table, +2 instructions, +1 slot).
    bool isRelocatableHoist(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::LoadRegMem ||
               op == MicroInstrOpcode::LoadAddrRegMem ||
               op == MicroInstrOpcode::LoadSignedExtRegMem ||
               op == MicroInstrOpcode::LoadZeroExtRegMem ||
               op == MicroInstrOpcode::LoadVecRegMem;
    }

    // Stores whose base register is the first use operand. Push/Pop write only
    // the stack; any other memory writer is treated as an opaque pointer store.
    bool isFirstUseBaseStore(MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::LoadMemImm:
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAmcMemImm:
            case MicroInstrOpcode::OpBinaryMemReg:
            case MicroInstrOpcode::OpBinaryMemImm:
            case MicroInstrOpcode::OpUnaryMem:
            case MicroInstrOpcode::StoreVecMemReg:
                return true;
            default:
                return false;
        }
    }

    bool isStackOnlyWrite(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::Push || op == MicroInstrOpcode::Pop;
    }

    // One instruction scheduled to move to a preheader, with its operands
    // snapshotted so applying the move never reads freed storage.
    struct Clone
    {
        MicroInstrOpcode               op;
        std::vector<MicroInstrOperand> ops;
        MicroInstrRef                  original;
    };

    struct HoistPlan
    {
        MicroInstrRef      headerRef = MicroInstrRef::invalid();
        std::vector<Clone> clones; // in preheader emission order
    };

    // Performs one round: hoists invariants out of every natural loop (innermost
    // first; an instruction claimed by an inner loop is left for the next round
    // to lift out of the enclosing one). Returns true if it changed the IR.
    bool licmHoistRound(MicroPassContext& context)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
            return false;

        const uint32_t n = cfg.instructionCount();
        if (n == 0)
            return false;

        const auto instrRefs = cfg.instructionRefs();

        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;

        const MicroPassHelpers::MicroDomTree    dom           = MicroPassHelpers::computeInstructionDominators(cfg, entry, context.ssaState);
        const MicroPassHelpers::NaturalLoopMap& loopsByHeader = MicroPassHelpers::naturalLoopsFor(context.ssaState, cfg, dom);
        if (loopsByHeader.empty())
            return false;

        // Only a loop with a clean fall-through preheader can move code. Keep
        // the existing loop order, but reject the others before collecting
        // whole-function register effects, relocations, and frame privacy.
        thread_local std::vector<const NaturalLoop*> loops;
        loops.clear();
        loops.reserve(loopsByHeader.size());
        for (const NaturalLoop& loop : loopsByHeader | std::views::values)
            loops.push_back(&loop);
        std::ranges::sort(loops, [](const NaturalLoop* a, const NaturalLoop* b) {
            return a->bodySize < b->bodySize;
        });
        std::erase_if(loops, [&](const NaturalLoop* loop) {
            const uint32_t header = loop->header;
            if (!header)
                return true;
            // An indirect entry into the body would skip the new preheader.
            for (const uint32_t label : cfg.addressTakenLabelIndices())
                if (label < n && loop->inBody[label])
                    return true;

            uint32_t externalPredCount = 0;
            for (const uint32_t p : cfg.predecessors(header))
                if (p < n && !loop->inBody[p])
                    ++externalPredCount;
            if (externalPredCount != 1)
                return true;

            const MicroInstrRef prevRef = storage.findPreviousInstructionRef(instrRefs[header]);
            if (prevRef.isInvalid() || instrRefs[header - 1] != prevRef || loop->inBody[header - 1])
                return true;
            const MicroInstr* prevInst = storage.ptr(prevRef);
            if (!prevInst)
                return true;
            const MicroInstrFlags prevFlags = MicroInstr::info(prevInst->op).flags;
            return (prevFlags.has(MicroInstrFlagsE::JumpInstruction) || prevFlags.has(MicroInstrFlagsE::TerminatorInstruction)) &&
                   !prevFlags.has(MicroInstrFlagsE::ConditionalJump);
        });
        if (loops.empty())
            return false;

        std::vector<uint32_t> innermostLoopSizes(n, n + 1);
        for (const auto& nested : loopsByHeader | std::views::values)
        {
            for (uint32_t i = nested.bodyBegin; i < nested.bodyEnd; ++i)
            {
                if (nested.inBody[i])
                    innermostLoopSizes[i] = std::min(innermostLoopSizes[i], nested.bodySize);
            }
        }

        // Hoisting needs instruction-local effects, not SSA values or phis.
        // Collect these only after finding a natural loop worth analyzing.
        thread_local std::vector<MicroInstrUseDef>        ownedUseDefs;
        thread_local std::vector<const MicroInstrUseDef*> useDefs;
        // Keyed by the packed register and only looked up; a fresh table costs what this round
        // records.
        FlatKeyMap<RegDefinitionSummary> definitions;
        useDefs.resize(n);
        const MicroSsaState* cachedSsa     = context.ssaState && context.ssaState->isValidFor(storage) ? context.ssaState : nullptr;
        bool                 sizedFallback = false;
        for (uint32_t i = 0; i < n; ++i)
        {
            const MicroInstr* inst = storage.ptr(instrRefs[i]);
            if (!inst)
                return false;
            const MicroInstrUseDef* useDef = cachedSsa ? cachedSsa->instrUseDef(instrRefs[i]) : nullptr;
            if (!useDef)
            {
                if (!sizedFallback)
                {
                    ownedUseDefs.resize(n);
                    sizedFallback = true;
                }
                ownedUseDefs[i] = {};
                inst->collectUseDef(ownedUseDefs[i], operands, context.encoder);
                useDef = &ownedUseDefs[i];
            }
            useDefs[i] = useDef;
            for (const MicroReg def : useDef->defs)
            {
                RegDefinitionSummary& summary = definitions.getOrInsert(def.packed);
                ++summary.count;
                summary.lastSlot = i;
            }
        }

        auto&                                       relocations   = context.builder->codeRelocations();
        const size_t                                relocationEnd = relocations.size();
        thread_local TrackedClearFlatKeyMap<size_t> firstRelocation;
        thread_local std::vector<size_t>            nextRelocation;
        firstRelocation.clear();
        nextRelocation.assign(relocationEnd, relocationEnd);
        // One compact chain per instruction, preserving relocation order and
        // duplicates without allocating a separate vector for every key.
        for (size_t index = relocationEnd; index != 0;)
        {
            --index;
            const MicroInstrRef ref = relocations[index].instructionRef;
            if (ref.isInvalid())
                continue;
            if (size_t* first = firstRelocation.find(ref.get()))
            {
                nextRelocation[index] = *first;
                *first                = index;
            }
            else
                firstRelocation.emplace(ref.get(), index);
        }

        const auto callDoesNotWrite = [&](const MicroInstrRef ref, const MicroInstrOpcode op) {
            if (op != MicroInstrOpcode::CallLocal && op != MicroInstrOpcode::CallExtern)
                return false;
            const size_t* first = firstRelocation.find(ref.get());
            if (!first)
                return false;
            const Symbol* target = relocations[*first].targetSymbol;
            return target && target->isFunction() && target->cast<SymbolFunction>().attributes().hasRtFlag(RtAttributeFlagsE::ReadOnly);
        };

        // A private global is reached only through its own direct accesses. Its address may sit in
        // a register that is defined once and only ever used as the base of a load or a store:
        // an access through it is still direct. Any other use lets the address flow somewhere a
        // pointer store could reach it from, and the global keeps the ordinary rules.
        const auto relocationKey = [](const MicroRelocation& relocation) {
            return (static_cast<uint64_t>(relocation.kind) << 56) ^ relocation.targetAddress;
        };
        // Relocation keys, and relocation keys by packed base register; only looked up.
        thread_local TrackedClearFlatKey64Set         materializedPrivateGlobals;
        thread_local TrackedClearFlatKeyMap<uint64_t> privateGlobalBases;
        materializedPrivateGlobals.clear();
        privateGlobalBases.clear();
        for (const MicroRelocation& relocation : relocations)
        {
            if (!relocation.privateGlobal || relocation.instructionRef.isInvalid())
                continue;
            const MicroInstr* inst = storage.ptr(relocation.instructionRef);
            if (!inst || inst->op != MicroInstrOpcode::LoadRegPtrReloc)
                continue;
            const MicroInstrOperand* instOps = inst->ops(operands);
            const MicroReg           reg     = instOps ? instOps[0].reg : MicroReg{};
            const auto*              def     = reg.isVirtualInt() ? definitions.find(reg.packed) : nullptr;
            if (!def || def->count != 1)
                materializedPrivateGlobals.insert(relocationKey(relocation));
            else
                privateGlobalBases.emplace(reg.packed, relocationKey(relocation));
        }
        if (!privateGlobalBases.empty())
        {
            for (uint32_t i = 0; i < n; ++i)
            {
                const MicroInstr* inst = storage.ptr(instrRefs[i]);
                if (!inst)
                    continue;
                uint8_t                  baseIndex = 0;
                const bool               hasBase   = MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst->op, MicroInstr::info(inst->op));
                const MicroInstrOperand* instOps   = inst->ops(operands);
                for (const MicroReg use : useDefs[i]->uses)
                {
                    const uint64_t* privateKey = privateGlobalBases.find(use.packed);
                    if (!privateKey)
                        continue;
                    // This loop already proves one use; only a sole base use with no definition stays private.
                    if (!hasBase || !instOps || instOps[baseIndex].reg != use ||
                        std::ranges::count(useDefs[i]->uses, use) != 1 ||
                        std::ranges::find(useDefs[i]->defs, use) != useDefs[i]->defs.end())
                        materializedPrivateGlobals.insert(*privateKey);
                }
            }
        }

        const MicroReg stackPointer = CallConv::get(context.callConvKind).stackPointer;
        const auto     frame        = MicroPassHelpers::analyzeFramePrivacy(context, instrRefs, useDefs, definitions);

        // A value-handle parameter passed by reference is immutable to the
        // callee: no store and no call in a loop changes what a read through
        // its incoming address returns.
        FlatKeySet immutableBases;
        MicroPassHelpers::collectImmutableStorageBases(immutableBases, context);

        thread_local TrackedClearFlatKeySet claimed; // instruction slot ids planned this round
        thread_local std::vector<HoistPlan> plans;
        thread_local std::vector<uint32_t>  bodyIndices;
        thread_local std::vector<MicroReg>  slotDefReg;
        thread_local std::vector<uint8_t>   slotIsFullDef;
        thread_local std::vector<uint8_t>   slotIsCompute;
        // Whether a flag reader follows the slot: 0 not asked yet, 1 none, 2 one.
        thread_local std::vector<uint8_t> slotFlagsDead;
        claimed.clear();
        plans.clear();

        for (const NaturalLoop* loop : loops)
        {
            const uint32_t      header    = loop->header;
            const auto&         inBody    = loop->inBody;
            const MicroInstrRef headerRef = instrRefs[header];
            // The prefilter proved this is the physical fall-through predecessor.
            const MicroInstrRef prevRef = instrRefs[header - 1];

            // Pure loads/copies never touch CPU flags, but a hoisted copy+compute
            // pair inserts a flag-writing instruction at the preheader insertion
            // point, which is only sound when no flags are live across it.
            const bool preheaderFlagsDead = MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, prevRef, context.builder);

            // Classify the loop's memory writers. A call or an opaque pointer
            // store may alias anything and blocks load hoisting; a store to a
            // private frame slot only aliases frame-derived loads.
            // Keep the body's listing order once; acceptance retries must not
            // rescan the rest of the function for each loop.
            bodyIndices.clear();
            bodyIndices.reserve(loop->bodySize);
            // Membership only: registers by packed form, store targets by relocation key. Fresh
            // tables cost what this loop records.
            FlatKeySet   defsInLoop;
            FlatKeySet   dereferenceBasesInLoop;
            FlatKey64Set directStoreTargets;
            bool         loopHasCall         = false;
            bool         loopHasReadOnlyCall = false;
            bool         loopHasPointerStore = false;
            bool         loopHasFrameStore   = false;
            bool         loopHasNestedLoop   = false;
            bool         loopHasAtomic       = false;
            for (uint32_t i = loop->bodyBegin; i < loop->bodyEnd; ++i)
            {
                if (!inBody[i])
                    continue;
                bodyIndices.push_back(i);
                loopHasNestedLoop |= innermostLoopSizes[i] < loop->bodySize;
                const MicroInstr*       inst   = storage.ptr(instrRefs[i]);
                const MicroInstrUseDef* useDef = useDefs[i];
                if (!inst)
                    continue;
                for (const MicroReg def : useDef->defs)
                    defsInLoop.insert(def.packed);
                uint8_t                  baseOperandIndex = 0;
                const MicroInstrOperand* memoryOps        = MicroPassHelpers::dereferenceBaseOperandIndex(baseOperandIndex, inst->op, MicroInstr::info(inst->op)) ? inst->ops(operands) : nullptr;
                if (memoryOps)
                    dereferenceBasesInLoop.insert(memoryOps[baseOperandIndex].reg.packed);
                if (useDef->isCall || MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                {
                    if (callDoesNotWrite(instrRefs[i], inst->op))
                        loopHasReadOnlyCall = true;
                    else
                        loopHasCall = true;
                    continue;
                }
                if (!MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::WritesMemory))
                    continue;
                loopHasAtomic |= MicroPassHelpers::isAtomicOrdering(*inst, inst->ops(operands));
                // A writer carrying a relocation addresses its target directly.
                if (const size_t* firstIndex = firstRelocation.find(instrRefs[i].get()))
                {
                    for (size_t index = *firstIndex; index < relocationEnd; index = nextRelocation[index])
                        directStoreTargets.insert(relocationKey(relocations[index]));
                }
                // So does one writing through a register that holds a private global's address.
                if (memoryOps)
                {
                    if (const uint64_t* privateBase = privateGlobalBases.find(memoryOps[baseOperandIndex].reg.packed))
                        directStoreTargets.insert(*privateBase);
                }
                if (isStackOnlyWrite(inst->op))
                {
                    loopHasFrameStore = true;
                    continue;
                }
                if (!isFirstUseBaseStore(inst->op))
                {
                    loopHasPointerStore = true; // unclassified writer: assume aliasing
                    continue;
                }
                const MicroReg base = firstUseReg(*useDef);
                if (base.isValid() && frame.isFrame(base, stackPointer))
                    loopHasFrameStore = true;
                else
                    loopHasPointerStore = true;
            }

            // Reassociate a three-register memory address at the loop level
            // where exactly one component varies:
            //
            //     inner = &[fixed + induction]
            //       or: inner = fixed; inner += induction
            //       or: inner = induction; inner -= fixed
            //     value = [base + inner]
            //   ->
            //     rooted = &[base + fixed]   // or base - fixed, in the preheader
            //     value  = [rooted + induction]
            //
            // A scaled read, `[base + inner * 8]` for the row of a matrix,
            // roots `&[base + fixed * 8]` the same way and keeps its scale on
            // the induction. Only a sum, not a difference, scales into a lea.
            //
            // x86 cannot encode the first form without the per-iteration LEA.
            // Doing this here, rather than in the instruction combiner, is
            // essential for nested loops: only this loop's definition set can
            // distinguish an outer induction value from the inner induction.
            //
            // Other instructions may sit between the sum and its reader, such
            // as the read of the value an indexed compare consumes, provided
            // control flows straight from one to the other and none of them
            // redefines a part of the sum or the reader's base.
            for (const uint32_t i : bodyIndices)
            {
                const MicroInstrRef ref  = instrRefs[i];
                const MicroInstr*   inst = storage.ptr(ref);
                if (!inst || inst->op == MicroInstrOpcode::LoadAddrAmcRegMem)
                    continue;

                MicroPassHelpers::AmcLayout outerLayout;
                if (!MicroPassHelpers::amcLayoutFor(outerLayout, inst->op))
                    continue;
                const MicroInstrOperand* instOps = inst->ops(operands);
                if (!instOps)
                    continue;
                const uint64_t scale = instOps[outerLayout.mulIdx].valueU64;
                if (scale != 1 && scale != 2 && scale != 4 && scale != 8)
                    continue;

                const MicroReg nestedReg = instOps[outerLayout.indexIdx].reg;
                const MicroReg outerBase = instOps[outerLayout.baseIdx].reg;
                if (!nestedReg.isVirtualInt() || !outerBase.isVirtualInt() || defsInLoop.contains(outerBase.packed))
                    continue;

                const RegDefinitionSummary* definition = definitions.find(nestedReg.packed);
                if (!definition || definition->lastSlot >= i)
                    continue;
                const uint32_t    lastSlot = definition->lastSlot;
                const MicroInstr* nested   = storage.ptr(instrRefs[lastSlot]);
                if (!nested)
                    continue;
                const MicroInstrOperand* nestedOps     = nested->ops(operands);
                MicroReg                 innerBase     = MicroReg::invalid();
                MicroReg                 innerIndex    = MicroReg::invalid();
                int64_t                  innerAdd      = 0;
                bool                     subtractFixed = false;
                if (nested->op == MicroInstrOpcode::LoadAddrAmcRegMem && definition->count == 1)
                {
                    if (!nestedOps || nestedOps[0].reg != nestedReg || nestedOps[3].opBits != MicroOpBits::B64 ||
                        nestedOps[4].opBits != MicroOpBits::B64 || nestedOps[5].valueU64 != 1)
                        continue;
                    innerBase  = nestedOps[1].reg;
                    innerIndex = nestedOps[2].reg;
                    innerAdd   = static_cast<int64_t>(nestedOps[6].valueU64);
                }
                else if (nested->op == MicroInstrOpcode::OpBinaryRegReg && definition->count == 2 && lastSlot > 0 &&
                         inBody[lastSlot - 1] && nestedOps && nestedOps[0].reg == nestedReg &&
                         nestedOps[1].reg != nestedReg && nestedOps[2].opBits == MicroOpBits::B64 &&
                         (nestedOps[3].microOp == MicroOp::Add || nestedOps[3].microOp == MicroOp::Subtract) &&
                         MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, instrRefs[lastSlot], context.builder))
                {
                    const MicroInstr*        copy    = storage.ptr(instrRefs[lastSlot - 1]);
                    const MicroInstrOperand* copyOps = copy ? copy->ops(operands) : nullptr;
                    if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || !copyOps ||
                        copyOps[0].reg != nestedReg || copyOps[1].reg == nestedReg || copyOps[2].opBits != MicroOpBits::B64)
                        continue;
                    innerBase     = copyOps[1].reg;
                    innerIndex    = nestedOps[1].reg;
                    subtractFixed = nestedOps[3].microOp == MicroOp::Subtract;
                }
                else
                    continue;

                // The reader must see the very parts the sum was made of: a
                // sum that reuses one of its parts as destination, or a part
                // redefined on the way to the reader, leaves the reader a
                // different value than the rewritten address would compute.
                if (innerBase == nestedReg || innerIndex == nestedReg)
                    continue;
                bool straightLine = true;
                for (uint32_t at = lastSlot; at < i && straightLine; ++at)
                {
                    const auto& successors   = cfg.successors(at);
                    const auto& predecessors = cfg.predecessors(at + 1);
                    straightLine             = inBody[at + 1] && successors.size() == 1 && successors[0] == at + 1 &&
                                   predecessors.size() == 1 && predecessors[0] == at;
                    if (straightLine && at != lastSlot)
                    {
                        for (const MicroReg def : useDefs[at]->defs)
                            straightLine &= def != innerBase && def != innerIndex && def != outerBase;
                    }
                }
                if (!straightLine)
                    continue;

                const bool baseVaries  = defsInLoop.contains(innerBase.packed);
                const bool indexVaries = defsInLoop.contains(innerIndex.packed);
                if (baseVaries == indexVaries || (subtractFixed && (scale != 1 || !baseVaries || !preheaderFlagsDead)))
                    continue;
                if (subtractFixed)
                {
                    // Two hoisted instructions replace two on every executed
                    // body trip. Do not add work to a skipped body or retain
                    // the new base through iterations that never use it.
                    bool runsOnEveryPath = true;
                    for (const uint32_t tail : loop->tails)
                        runsOnEveryPath &= dom.dominates(lastSlot, tail);
                    for (const uint32_t at : bodyIndices)
                    {
                        if (dom.dominates(lastSlot, at))
                            continue;
                        for (const uint32_t successor : cfg.successors(at))
                        {
                            if (!inBody[successor])
                                runsOnEveryPath = false;
                        }
                    }
                    if (!runsOnEveryPath)
                        continue;
                }

                const MicroReg induction = baseVaries ? innerBase : innerIndex;
                const MicroReg fixed     = baseVaries ? innerIndex : innerBase;
                if (!fixed.isVirtualInt())
                    continue;

                // A constant offset belongs in the displacement, which costs no
                // register: rooting it would keep one alive across the loop.
                if (const RegDefinitionSummary* fixedDef = definitions.find(fixed.packed); fixedDef && fixedDef->count == 1)
                {
                    const MicroInstr* fixedInst = storage.ptr(instrRefs[fixedDef->lastSlot]);
                    if (fixedInst && (fixedInst->op == MicroInstrOpcode::LoadRegImm || fixedInst->op == MicroInstrOpcode::LoadRegPtrImm))
                        continue;
                }

                const int64_t scaledInnerAdd = innerAdd * static_cast<int64_t>(scale);
                if (innerAdd != static_cast<int64_t>(static_cast<int32_t>(innerAdd)) ||
                    scaledInnerAdd != static_cast<int64_t>(static_cast<int32_t>(scaledInnerAdd)))
                    continue;
                const int64_t add = static_cast<int64_t>(instOps[outerLayout.addIdx].valueU64) + scaledInnerAdd;
                if (add != static_cast<int64_t>(static_cast<int32_t>(add)))
                    continue;

                const uint32_t                    nextReg     = MicroPassHelpers::computeNextVirtualIntRegIndex(context);
                const MicroReg                    rooted      = MicroReg::virtualIntReg(nextReg);
                const MicroInstrOpcode            rewrittenOp = inst->op;
                SmallVector<MicroInstrOperand, 8> rewritten;
                rewritten.append(instOps, inst->numOperands);
                rewritten[outerLayout.baseIdx].reg  = rooted;
                rewritten[outerLayout.indexIdx].reg = induction;
                // The constant stays in the reader's displacement. Neighbouring
                // reads, `grid[p - w - 1]`, `grid[p - w]` and `grid[p - w + 1]`,
                // then root the same address, which value numbering merges
                // into one register for the loop instead of one per read.
                rewritten[outerLayout.addIdx].valueU64 = static_cast<uint64_t>(add);

                MicroInstrOperand rootedOps[8] = {};
                rootedOps[0].reg               = rooted;
                rootedOps[1].reg               = outerBase;
                rootedOps[2].reg               = fixed;
                rootedOps[3].opBits            = MicroOpBits::B64;
                rootedOps[4].opBits            = MicroOpBits::B64;
                rootedOps[5].valueU64          = scale;
                rootedOps[6].valueU64          = 0;
                if (subtractFixed)
                {
                    MicroInstrOperand copy[3];
                    copy[0].reg    = rooted;
                    copy[1].reg    = outerBase;
                    copy[2].opBits = MicroOpBits::B64;
                    storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::LoadRegReg, copy);
                    MicroInstrOperand subtract[4];
                    subtract[0].reg     = rooted;
                    subtract[1].reg     = fixed;
                    subtract[2].opBits  = MicroOpBits::B64;
                    subtract[3].microOp = MicroOp::Subtract;
                    storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::OpBinaryRegReg, subtract);
                }
                else
                    storage.insertDerivedBefore(operands, headerRef, MicroInstrOpcode::LoadAddrAmcRegMem, rootedOps);
                storage.insertDerivedBefore(operands, ref, rewrittenOp, {rewritten.data(), rewritten.size()});
                storage.erase(ref);

                MicroPassHelpers::invalidateCfgAndSsa(context);
                return true;
            }

            // Webs: the unit LLVM's MachineLICM gets for free from SSA. The
            // lowering reuses one virtual register through two-address chains,
            // so a register may carry several values in sequence; each full
            // definition (an eligible value-producing opcode) starts a web and
            // every two-address compute continues the web of the previous
            // definition. LLVM never sees the multi-def shape because the
            // TwoAddress copies are only inserted after its loop passes run;
            // here the web is reconstructed and hoisted whole instead - all of
            // a register's defs move or none do - and the preheader emits the
            // members in listing order, which reproduces the def-use texture
            // exactly, mid-web reads between hoisted members included.
            struct RegWeb
            {
                std::vector<uint32_t> defSlots; // ascending
                bool                  chainOk = true;
            };
            // The webs of every loop on this worker share one table: a register finds its web
            // through a flat index, and a web's slot list keeps its capacity for the next loop.
            thread_local std::vector<RegWeb>              webs;
            thread_local TrackedClearFlatKeyMap<uint32_t> webIndexByReg;
            uint32_t                                      webCount = 0;
            webIndexByReg.clear();
            const auto webFor = [&](const MicroReg reg) -> RegWeb& {
                if (const uint32_t* index = webIndexByReg.find(reg.packed))
                    return webs[*index];
                webIndexByReg.emplace(reg.packed, webCount);
                if (webCount == webs.size())
                    webs.emplace_back();
                RegWeb& web = webs[webCount++];
                web.defSlots.clear();
                web.chainOk = true;
                return web;
            };
            const auto findWeb = [&](const MicroReg reg) -> const RegWeb* {
                const uint32_t* index = webIndexByReg.find(reg.packed);
                return index ? &webs[*index] : nullptr;
            };
            slotDefReg.resize(n);
            slotIsFullDef.resize(n);
            slotIsCompute.resize(n);
            slotFlagsDead.resize(n);
            // Only body slots are read below; the other entries can keep their
            // values from an earlier loop or function.
            for (const uint32_t i : bodyIndices)
            {
                slotDefReg[i]    = MicroReg::invalid();
                slotIsFullDef[i] = 0;
                slotIsCompute[i] = 0;
                slotFlagsDead[i] = 0;
                if (i == header)
                    continue;
                const MicroInstr*       inst   = storage.ptr(instrRefs[i]);
                const MicroInstrUseDef* useDef = useDefs[i];
                if (!inst)
                    continue;

                if (useDef->defs.size() != 1 || !useDef->defs[0].isVirtual() || useDef->isCall)
                {
                    for (const MicroReg def : useDef->defs)
                        if (def.isVirtual())
                            webFor(def).chainOk = false;
                    continue;
                }

                const MicroReg destReg = useDef->defs[0];
                RegWeb&        web     = webFor(destReg);

                // A definition that reads its own destination continues the
                // web whatever its opcode: a two-address arithmetic op, or an
                // address computation the multiply-to-lea rewrite produced,
                // `%r = &[%r + %r*2]`. A definition that does not is a full
                // def and starts a fresh value.
                const bool selfUse = std::ranges::find(useDef->uses, destReg) != useDef->uses.end();

                const bool fullDefEligible = isEligibleOpcode(inst->op);
                const bool eligible        = fullDefEligible || isEligiblePairedComputeOpcode(inst->op);
                if (!eligible)
                    web.chainOk = false;
                else if (selfUse)
                    slotIsCompute[i] = 1;
                else if (fullDefEligible)
                    slotIsFullDef[i] = 1;
                else
                    web.chainOk = false; // a paired-compute opcode with no self-read defines from a carried value

                // A compute with no prior definition in the body reads a
                // loop-carried value.
                if (slotIsCompute[i] && web.defSlots.empty())
                    web.chainOk = false;

                web.defSlots.push_back(i);
                slotDefReg[i] = destReg;
            }

            using MicroOptimizationLimits::LoopInvariantCodeMotion::K_MAX_WEB_DEFS;

            const auto eligibleWeb = [&](const MicroReg reg) -> const RegWeb* {
                const RegWeb* web = findWeb(reg);
                if (!web || !web->chainOk)
                    return nullptr;
                if (web->defSlots.size() > K_MAX_WEB_DEFS)
                    return nullptr;
                const RegDefinitionSummary* dc = definitions.find(reg.packed);
                return dc && dc->count == web->defSlots.size() ? web : nullptr;
            };

            FlatKeySet                          hoistSet;
            std::vector<uint32_t>               hoistOrder;
            thread_local TrackedClearFlatKeySet banned; // registers by packed form
            banned.clear();

            // The value a use reads at slot i is hoisted when every earlier def
            // of its register is: emission in listing order then reproduces it
            // in the preheader.
            const auto acceptedPrefix = [&](const RegWeb& web, const uint32_t slot) {
                for (const uint32_t defSlot : web.defSlots)
                {
                    if (defSlot >= slot)
                        break;
                    if (!hoistSet.contains(defSlot))
                        return false;
                }
                return true;
            };

            // The acceptance below reruns until it stops growing, and again after each ban,
            // asking every flag-writing candidate whether a reader follows it. Nothing is
            // rewritten before the hoist, so each slot scans its suffix once.
            const auto flagsDeadAfterSlot = [&](const uint32_t slot) {
                if (!slotFlagsDead[slot])
                    slotFlagsDead[slot] = MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, instrRefs[slot], context.builder) ? 1 : 2;
                return slotFlagsDead[slot] == 1;
            };

            const auto runAcceptance = [&]() {
                hoistSet.clear();
                hoistOrder.clear();
                bool progress = true;
                while (progress)
                {
                    progress = false;
                    for (const uint32_t i : bodyIndices)
                    {
                        if (i == header || hoistSet.contains(i))
                            continue;

                        const MicroInstrRef ref = instrRefs[i];
                        if (claimed.contains(ref.get()))
                            continue;

                        const MicroInstr*       inst   = storage.ptr(ref);
                        const MicroInstrUseDef* useDef = useDefs[i];
                        if (!inst)
                            continue;

                        const MicroReg destReg = slotDefReg[i];
                        if (!destReg.isValid() || banned.contains(destReg.packed))
                            continue;
                        const RegWeb* destWeb = eligibleWeb(destReg);
                        if (!destWeb)
                            continue;
                        if (!slotIsFullDef[i] && !slotIsCompute[i])
                            continue;

                        // A relocation names the instruction it patches. The
                        // clone of a relocated load or address materialization
                        // takes the relocation over when it is emitted; any
                        // other relocated instruction stays where it is.
                        const size_t* firstIndex = firstRelocation.find(ref.get());
                        if (firstIndex && !isRelocatableHoist(inst->op))
                            continue;

                        if (slotIsCompute[i])
                        {
                            if (!acceptedPrefix(*destWeb, i))
                                continue;
                        }
                        // Both a full definition such as an integer clear and
                        // a continuation may write flags. Floating arithmetic
                        // and XMM clears preserve them despite sharing opcodes.
                        if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
                            MicroPassHelpers::instructionActuallyDefinesCpuFlags(
                                *inst, MicroPassHelpers::instructionCpuFlagsDependOnOperands(*inst) ? inst->ops(operands) : nullptr) &&
                            (!preheaderFlagsDead || !flagsDeadAfterSlot(i)))
                            continue;

                        // A multi-def web is only the value sequence its listing
                        // shows when every member runs on every iteration: a
                        // member inside one arm of a branch would make the
                        // register's final value path-dependent, which one
                        // preheader execution cannot reproduce. Every member
                        // must dominate every back-edge tail.
                        if (destWeb->defSlots.size() > 1)
                        {
                            bool dominatesTails = true;
                            for (const uint32_t t : loop->tails)
                            {
                                if (!dom.dominates(i, t))
                                {
                                    dominatesTails = false;
                                    break;
                                }
                            }
                            if (!dominatesTails)
                            {
                                continue;
                            }
                        }

                        bool allInvariant = true;
                        for (const MicroReg use : useDef->uses)
                        {
                            if (use == destReg && slotIsCompute[i])
                                continue; // the web's own previous value
                            if (!defsInLoop.contains(use.packed))
                                continue;
                            const RegWeb* useWeb = banned.contains(use.packed) ? nullptr : eligibleWeb(use);
                            if (!useWeb || !acceptedPrefix(*useWeb, i))
                            {
                                allInvariant = false;
                                break;
                            }
                        }
                        if (!allInvariant)
                            continue;

                        if (opcodeReadsMemory(inst->op))
                        {
                            // The vector conversion constants live in the read-only pool.
                            // Neither calls nor pointer stores can change their bytes.
                            const MicroInstrOperand* loadOps = inst->ops(operands);
                            if (!loadOps)
                                continue;
                            const bool constantPoolVector = inst->op == MicroInstrOpcode::LoadRegMem &&
                                                            loadOps[1].reg.isInstructionPointer() &&
                                                            loadOps[2].opBits == MicroOpBits::B128 &&
                                                            firstIndex &&
                                                            relocations[*firstIndex].kind == MicroRelocation::Kind::ConstantAddress;

                            const bool immutableLoad = loadOps[1].reg.isVirtualInt() && immutableBases.contains(loadOps[1].reg.packed);

                            // A private global read directly: no pointer store reaches it, only a
                            // direct store to the same global in this loop. Only an innermost loop
                            // keeps it: around a nested loop the value must outlive every inner
                            // value, and once the allocator spills it, the hoist trades a load of the
                            // global for a load of the stack slot plus the spill's own traffic.
                            bool privateGlobalLoad = false;
                            if (inst->op == MicroInstrOpcode::LoadRegMem && loadOps[1].reg.isInstructionPointer() && firstIndex)
                            {
                                const MicroRelocation& relocation = relocations[*firstIndex];
                                const uint64_t         key        = relocationKey(relocation);
                                privateGlobalLoad                 = relocation.privateGlobal && !loopHasNestedLoop && !materializedPrivateGlobals.contains(key);
                                if (privateGlobalLoad && directStoreTargets.contains(key))
                                    continue;
                            }

                            // A call may write an ordinary loaded location.
                            if (loopHasCall && !constantPoolVector && !immutableLoad)
                                continue;

                            // An atomic operation is where another thread publishes what this loop
                            // reads, a private global included. Only the read-only pool and storage
                            // frozen for the call stay put.
                            if (loopHasAtomic && !constantPoolVector && !immutableLoad)
                                continue;

                            // Indexed values and pointer-sized fields of an
                            // invariant structure can also cross a read-only
                            // call when the alias checks below exclude stores.
                            if (loopHasReadOnlyCall && !constantPoolVector && !immutableLoad)
                            {
                                bool directGlobal = false;
                                if (inst->op == MicroInstrOpcode::LoadRegMem && loadOps[1].reg.isInstructionPointer() &&
                                    loadOps[2].opBits == MicroOpBits::B64)
                                {
                                    if (firstIndex)
                                    {
                                        const auto kind = relocations[*firstIndex].kind;
                                        directGlobal    = kind == MicroRelocation::Kind::GlobalInitAddress || kind == MicroRelocation::Kind::GlobalZeroAddress;
                                    }
                                }
                                const bool structureField = inst->op == MicroInstrOpcode::LoadRegMem &&
                                                            loadOps[1].reg.isVirtualInt() && loadOps[2].opBits == MicroOpBits::B64 &&
                                                            dereferenceBasesInLoop.contains(loadOps[0].reg.packed);
                                if (!directGlobal && !structureField && inst->op != MicroInstrOpcode::LoadAmcRegMem)
                                    continue;
                            }

                            const MicroReg base        = firstUseReg(*useDef);
                            const bool     baseIsFrame = base.isValid() && frame.isFrame(base, stackPointer);
                            if (immutableLoad)
                            {
                                // Nothing the loop does reaches the parameter's storage.
                            }
                            else if (baseIsFrame)
                            {
                                // Reading a frame slot: any store in the loop may hit it.
                                if (loopHasFrameStore || loopHasPointerStore)
                                    continue;
                            }
                            else
                            {
                                // Reading through a pointer. An opaque pointer store may
                                // alias it. A frame store cannot, provided the load's base
                                // is a single-def register that is definitely not a frame
                                // address and no frame address escapes the function - or
                                // the address is instruction-pointer-relative, which
                                // names a global or a constant and never the frame.
                                if (loopHasPointerStore && !constantPoolVector && !privateGlobalLoad)
                                    continue;
                                const bool baseIsConstantAddress = !base.isValid() || base.isInstructionPointer();
                                if (loopHasFrameStore && !baseIsConstantAddress)
                                {
                                    const RegDefinitionSummary* bc            = base.isValid() ? definitions.find(base.packed) : nullptr;
                                    const bool                  baseSingleDef = bc && bc->count == 1;
                                    if (!frame.framePrivate || !baseSingleDef)
                                        continue;
                                }
                            }

                            // Speculation safety: the load must already run on every
                            // iteration (dominate every back-edge tail). A constant of the
                            // read-only pool is the exception: reading it can neither fault
                            // nor observe a store, so the preheader may read it for an arm
                            // that only some iterations take, as LLVM hoists a constant-pool
                            // load out of a conditional block.
                            bool dominatesAllTails = true;
                            for (const uint32_t t : loop->tails)
                            {
                                if (!dom.dominates(i, t))
                                {
                                    dominatesAllTails = false;
                                    break;
                                }
                            }
                            // A private global is equally safe to read early: its storage always
                            // exists, and no store the arm skips could have changed it.
                            if (!dominatesAllTails && !constantPoolVector && !privateGlobalLoad)
                                continue;
                        }

                        if (hoistSet.insert(i))
                        {
                            hoistOrder.push_back(i);
                            progress = true;
                        }
                    }
                }
            };

            // Loop exits, for the web-consistency rule below: a slot inside the
            // body with a successor outside it. Only multi-def webs need them.
            SmallVector<uint32_t> exitSlots;
            bool                  collectedExitSlots = false;

            // Accept optimistically, filter for profit, then enforce web
            // integrity on what remains: a register with any hoisted def needs
            // all of them hoisted (its in-loop value otherwise restarts from
            // the preheader copy every iteration), and a non-hoisted reader may
            // only see the FINAL value - reads before the first def see the
            // carried final of the previous iteration, which hoisting
            // preserves; reads between defs see an intermediate, which it does
            // not. A violating register is banned and the whole pipeline reruns
            // without it, cascading until stable.
            // Both keyed by the register's packed form, and only looked up.
            FlatKeyMap<uint32_t>  inLoopUse;
            FlatKeySet            nestedLoopUses;
            bool                  countedLoopUses = false;
            FlatKeySet            keep;
            std::vector<uint32_t> worklist;
            for (;;)
            {
                runAcceptance();

                // Profitability filter (do-no-harm). Hoisting a value keeps it
                // live across the whole loop, costing a register. That only
                // pays off for memory reads (a removed per-iteration load) or
                // values recomputed by several in-loop uses. A standalone
                // single-use address/copy would just add register pressure, so
                // keep only memory reads and multiply used values, plus the
                // hoisted webs that feed them. A zeroing clear in a loop that
                // calls does not pay by itself, however many readers it has:
                // the register renamer executes it for free, and hoisted it
                // must survive every call, which takes a callee-saved register
                // the prologue spills - one per clear once several pile up. It
                // then moves only with a kept value that reads it.
                if (!hoistSet.empty())
                {
                    keep.clear();
                    worklist.clear();
                    // Acceptance changes only the hoist plan, not the IR or its uses.
                    if (!countedLoopUses)
                    {
                        for (const uint32_t i : bodyIndices)
                        {
                            for (const MicroReg use : useDefs[i]->uses)
                            {
                                ++inLoopUse.getOrInsert(use.packed);
                                if (innermostLoopSizes[i] < loop->bodySize)
                                    nestedLoopUses.insert(use.packed);
                            }
                        }
                        countedLoopUses = true;
                    }

                    for (const uint32_t i : hoistOrder)
                    {
                        const MicroInstr*       inst = storage.ptr(instrRefs[i]);
                        const MicroInstrUseDef* ud   = useDefs[i];
                        if (!inst || ud->defs.size() != 1)
                            continue;
                        const uint32_t*          uc           = inLoopUse.find(ud->defs[0].packed);
                        const bool               multiplyUsed = uc && *uc >= 2;
                        const MicroInstrOperand* instOps      = inst->ops(operands);

                        if (inst->op == MicroInstrOpcode::ClearReg && loopHasCall)
                            continue;

                        // A value computed only on some iterations, inside one
                        // arm of a branch, saves nothing on the others: however
                        // many readers that arm has, hoisting it trades at most
                        // one instruction on the arm for a register held across
                        // every iteration, the ones that never take the arm
                        // included. A refill or an error path computing a field
                        // address is the typical case. Such a value moves only
                        // when it is costly to rebuild. (A memory read other than a
                        // read-only pool constant already has to run on every
                        // iteration to be accepted.)
                        bool runsEveryIteration = true;
                        for (const uint32_t t : loop->tails)
                        {
                            if (!dom.dominates(i, t))
                            {
                                runsEveryIteration = false;
                                break;
                            }
                        }

                        // One textual reader in a nested loop can consume this
                        // address repeatedly. Moving an address computed on every
                        // iteration keeps the inner loop's live values unchanged;
                        // calls still make the longer lifetime too costly.
                        const bool nestedAddress = !loopHasCall && !loopHasReadOnlyCall &&
                                                   (inst->op == MicroInstrOpcode::LoadAddrRegMem || inst->op == MicroInstrOpcode::LoadAddrAmcRegMem) &&
                                                   nestedLoopUses.contains(ud->defs[0].packed);
                        // A 64-bit constant no instruction takes as an immediate
                        // costs a ten-byte move on every trip: an FNV multiply
                        // by its prime reads it from a register, as gcc keeps it.
                        const bool wideIntConstant = inst->op == MicroInstrOpcode::LoadRegImm && instOps && instOps[0].reg.isVirtualInt() &&
                                                     instOps[1].opBits == MicroOpBits::B64 &&
                                                     (instOps[2].hasWideImmediateValue() || !X64Immediate::canEncodeSigned32(instOps[2].valueU64));
                        if (opcodeReadsMemory(inst->op) || ((multiplyUsed || nestedAddress) && runsEveryIteration) || isCostlyMaterialization(*inst, instOps) ||
                            (wideIntConstant && runsEveryIteration && !loopHasCall))
                        {
                            if (keep.insert(i))
                                worklist.push_back(i);
                        }
                    }
                    while (!worklist.empty())
                    {
                        const uint32_t i = worklist.back();
                        worklist.pop_back();

                        // A web moves or stays as a unit, and a member's
                        // operands pull the producing webs whole: keeping a
                        // compute without the defs before it would compound the
                        // two-address update across iterations.
                        const MicroInstrUseDef* ud = useDefs[i];

                        const auto pullWeb = [&](const MicroReg reg) {
                            const RegWeb* web = findWeb(reg);
                            if (!web)
                                return;
                            for (const uint32_t defSlot : web->defSlots)
                            {
                                if (hoistSet.contains(defSlot) && keep.insert(defSlot))
                                    worklist.push_back(defSlot);
                            }
                        };
                        if (ud->defs.size() == 1)
                            pullWeb(ud->defs[0]);
                        for (const MicroReg use : ud->uses)
                            pullWeb(use);
                    }

                    std::erase_if(hoistOrder, [&keep](const uint32_t i) { return !keep.contains(i); });
                    std::swap(hoistSet, keep);
                }

                // Violations only feed the banned set, so the registers are read in the order
                // their first definition was hoisted.
                SmallVector<MicroReg>                         violations;
                SmallVector<MicroReg>                         keptRegs;
                thread_local TrackedClearFlatKeyMap<uint32_t> keptDefsOf;
                keptDefsOf.clear();
                for (const uint32_t i : hoistOrder)
                {
                    if (keptDefsOf.getOrInsert(slotDefReg[i].packed)++ == 0)
                        keptRegs.push_back(slotDefReg[i]);
                }
                for (const MicroReg reg : keptRegs)
                {
                    const uint32_t count = *keptDefsOf.find(reg.packed);
                    const RegWeb*  web   = findWeb(reg);
                    if (!web || count != web->defSlots.size())
                    {
                        violations.push_back(reg);
                        continue;
                    }

                    // Only a read of the FINAL value survives hoisting: a read
                    // between defs would see an intermediate, and a read before
                    // the first def saw the previous iteration's value on entry
                    // paths this transform cannot audit. Both kinds ban the web.
                    const auto& defSlots = web->defSlots;
                    if (defSlots.size() <= 1)
                        continue;
                    const uint32_t firstDef = defSlots.front();
                    const uint32_t lastDef  = defSlots.back();
                    bool           violated = false;
                    for (const uint32_t s : bodyIndices)
                    {
                        if (s > lastDef || violated)
                            break;
                        if (hoistSet.contains(s))
                            continue;
                        const MicroInstrUseDef* ud = useDefs[s];
                        violated                   = std::ranges::find(ud->uses, reg) != ud->uses.end();
                    }

                    // An exit taken mid-web leaves the register holding an
                    // intermediate of the aborted iteration, which the hoisted
                    // final cannot reproduce. Every exit must either dominate
                    // the first def (the register then held the previous
                    // iteration's final, which hoisting preserves) or be
                    // dominated by the last def (the final of this iteration).
                    if (!violated && !collectedExitSlots)
                    {
                        for (const uint32_t i : bodyIndices)
                        {
                            for (const uint32_t succ : cfg.successors(i))
                            {
                                if (succ < n && !inBody[succ])
                                {
                                    exitSlots.push_back(i);
                                    break;
                                }
                            }
                        }
                        collectedExitSlots = true;
                    }
                    for (const uint32_t e : exitSlots)
                    {
                        if (violated)
                            break;
                        violated = !dom.dominates(e, firstDef) && !dom.dominates(lastDef, e);
                    }

                    // A multi-def web is only atomic when its span is straight
                    // line: a label or jump between its defs would let control
                    // enter or leave mid-sequence, and the register's value
                    // would again depend on the path. The single preheader
                    // execution reproduces exactly the uninterrupted sequence.
                    for (uint32_t s = firstDef; s <= lastDef && !violated; ++s)
                    {
                        const MicroInstr* spanInst = storage.ptr(instrRefs[s]);
                        if (!spanInst)
                        {
                            violated = true;
                            break;
                        }
                        const MicroInstrFlags spanFlags = MicroInstr::info(spanInst->op).flags;

                        violated = spanInst->op == MicroInstrOpcode::Label ||
                                   spanFlags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                                   spanFlags.has(MicroInstrFlagsE::JumpInstruction) ||
                                   spanFlags.has(MicroInstrFlagsE::IsCallInstruction);
                    }

                    if (violated)
                        violations.push_back(reg);
                }

                if (violations.empty())
                {
                    keep = {};
                    std::vector<uint32_t>().swap(worklist);
                    break;
                }
                for (const MicroReg reg : violations)
                    banned.insert(reg.packed);
            }

            if (hoistSet.empty())
                continue;

            // Listing order is the dependency order: every hoisted member sits
            // in one loop body, and its operands are produced above it there.
            std::vector<uint32_t> order = std::move(hoistOrder);
            std::ranges::sort(order);

            HoistPlan plan;
            plan.headerRef = headerRef;
            plan.clones.reserve(order.size());
            for (const uint32_t i : order)
            {
                const MicroInstrRef ref  = instrRefs[i];
                MicroInstr*         inst = storage.ptr(ref);
                if (!inst)
                    continue;
                const MicroInstrOperand* ops = inst->ops(operands);
                Clone                    clone;
                clone.op       = inst->op;
                clone.original = ref;
                if (ops && inst->numOperands)
                    clone.ops.assign(ops, ops + inst->numOperands);
                plan.clones.push_back(std::move(clone));
                claimed.insert(ref.get());
            }
            plans.push_back(std::move(plan));
        }

        if (plans.empty())
            return false;

        for (const HoistPlan& plan : plans)
        {
            for (const Clone& clone : plan.clones)
            {
                const MicroInstrRef hoistedRef = storage.insertDerivedBefore(operands, plan.headerRef, clone.op, clone.ops);
                const size_t*       firstIndex = firstRelocation.find(clone.original.get());
                if (!firstIndex)
                    continue;
                // Cloning only changes MicroStorage; the relocation array and
                // its index chains remain fixed until all retargeting is done.
                for (size_t index = *firstIndex; index != relocationEnd; index = nextRelocation[index])
                    relocations[index].instructionRef = hoistedRef;
            }
        }
        for (const HoistPlan& plan : plans)
            for (const Clone& clone : plan.clones)
                storage.erase(clone.original);

        MicroPassHelpers::invalidateCfgAndSsa(context);
        return true;
    }
}

Result MicroLoopInvariantCodeMotionPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    if (!context.builder)
        return Result::Continue;
    if (!context.builder->hasLabelReferences())
        return Result::Continue;

    // Loop-invariant code motion is meaningless without loops. A cheap back-edge
    // test on the (cached) CFG lets the overwhelmingly common loop-free functions
    // skip the dominator-tree construction and map allocations this
    // pass would otherwise perform every time it runs.
    if (!context.builder->controlFlowGraph().hasLoop())
        return Result::Continue;

    bool       changedAny   = false;
    const auto K_MAX_ROUNDS = MicroOptimizationLimits::configured(context.optimizer().iterations.loopInvariantRounds, MicroOptimizationLimits::LoopInvariantCodeMotion::K_MAX_ROUNDS);
    uint32_t   rounds       = 0;
    bool       stopped      = false;
    for (uint32_t round = 0; round < K_MAX_ROUNDS; ++round)
    {
        ++rounds;
        stopped = licmHoistRound(context);
        if (!stopped)
            break;
        changedAny = true;
    }
    if (context.optimizerStats)
        context.optimizerStats->observeBudget("loop-invariant-rounds", rounds, K_MAX_ROUNDS, stopped);

    if (changedAny)
        context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();

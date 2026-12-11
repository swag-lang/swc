#include "pch.h"
#include "Backend/Micro/Passes/Pass.PostRALoopHoist.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Support/Report/Assert.h"

// Post-RA loop-invariant reload hoisting. See the header for why this exists.

SWC_BEGIN_NAMESPACE();

namespace
{
    using MicroPassHelpers::MicroPhysLiveness;
    using MicroPassHelpers::NaturalLoop;

    // How many times the pass lifts a load one loop level. A load hoisted out of
    // an inner loop lands in the enclosing loop's body and may be invariant
    // there too; three levels covers every loop nest in the standard library
    // and bounds the cost on a pathological one.

    struct FrameRef
    {
        MicroReg base;
        uint64_t lo = 0;
        uint64_t hi = 0;
    };

    // The graph gives a jump table's label an edge from its jump, but the label
    // only names the data behind it: control never runs through it, so it is no
    // loop exit, and nothing may be inserted between it and the table.
    bool isJumpTableLabel(const MicroStorage& storage, const MicroInstrRef ref)
    {
        const MicroInstr* inst = storage.ptr(ref);
        if (!inst || inst->op != MicroInstrOpcode::Label)
            return false;
        const MicroInstr* next = storage.ptr(storage.findNextInstructionRef(ref));
        return next && next->op == MicroInstrOpcode::JumpTableData;
    }

    bool isFrameBaseRegister(const MicroReg reg, const CallConv& conv)
    {
        return reg.isValid() && (reg == conv.stackPointer || reg == conv.framePointer);
    }

    // A constant-offset frame write, whose range the slot analysis can compare
    // against the one being hoisted. An indexed write reaches an offset this pass
    // cannot bound and still makes the body opaque; a write through a program
    // pointer is answered by the frame-reachability test below instead.
    bool frameWriteRange(FrameRef& out, const MicroInstr& inst, const MicroInstrOperand* ops, const CallConv& conv, const MicroReg localBaseReg)
    {
        if (!ops)
            return false;

        auto     bits   = MicroOpBits::Zero;
        uint64_t offset = 0;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::StoreVecMemReg:
            case MicroInstrOpcode::StoreZero32MemReg:
                bits   = ops[2].opBits;
                offset = ops[3].valueU64;
                break;
            case MicroInstrOpcode::LoadMemImm:
                bits   = ops[1].opBits;
                offset = ops[2].valueU64;
                break;
            case MicroInstrOpcode::OpBinaryMemReg:
                // An atomic exchange is an ordering point, not a slot write: whatever escaped
                // may change across it.
                if (MicroPassHelpers::isAtomicOrdering(inst, ops))
                    return false;
                bits   = ops[2].opBits;
                offset = ops[4].valueU64;
                break;
            case MicroInstrOpcode::OpBinaryMemImm:
            case MicroInstrOpcode::OpUnaryMem:
                bits   = ops[1].opBits;
                offset = ops[3].valueU64;
                break;
            default:
                return false;
        }

        if (!isFrameBaseRegister(ops[0].reg, conv) && !(localBaseReg.isValid() && ops[0].reg == localBaseReg))
            return false;

        out.base = ops[0].reg;
        out.lo   = offset;
        out.hi   = offset + std::max<uint64_t>(getNumBytes(bits), MicroInstr::info(inst.op).fixedMemoryBytes);
        return true;
    }

    bool isFrameLoad(FrameRef& out, const MicroInstr& inst, const MicroInstrOperand* ops, const CallConv& conv, const MicroReg localBaseReg)
    {
        if (inst.op != MicroInstrOpcode::LoadRegMem || !ops)
            return false;
        if (!isFrameBaseRegister(ops[1].reg, conv) && !(localBaseReg.isValid() && ops[1].reg == localBaseReg))
            return false;

        out.base = ops[1].reg;
        out.lo   = ops[3].valueU64;
        out.hi   = out.lo + getNumBytes(ops[2].opBits);
        return true;
    }

    // What a program pointer can reach in this function's frame.
    //
    // The frame is the compiler's: nothing outside reaches it unless the function
    // hands out an address into it. When it never does, a store through a program
    // pointer cannot land on a frame slot however opaque that pointer is - which is
    // what lets a loop that writes pixels keep hoisting the strides and counts it
    // reloads on every iteration.
    //
    // A function with local variables addresses them through one register that
    // copies the resting stack pointer once in the prologue. Handing out
    // `&local` is then an address computed from that register, and it reaches
    // the one object it points into, nothing else - a pointer into one object
    // cannot roam the rest of the frame, which is the same per-object rule
    // mem2reg already relies on. So the escapes are classified per source
    // object, from the extents the function's symbols carry, and a slot no
    // escaped object contains stays private even when the frame as a whole
    // does not. Any appearance of a frame base this cannot account for - the
    // base handed out as a value, an address whose object extents are unknown -
    // falls back to the old answer: everything is reachable.
    struct FrameObject
    {
        int64_t  start   = 0;
        uint64_t size    = 0;
        bool     escaped = false;
    };

    // Track stack-pointer and local-base escapes separately for source-object
    // reasoning. The two bases can still refer to the same stack bytes; an
    // escaped pointer into either space can reach stack-pointer slots.
    struct FrameReachability
    {
        bool                       computed               = false;
        bool                       wholeFramePrivate      = false;
        bool                       spSpaceEscapes         = false;
        bool                       localSpaceEscapes      = false;
        bool                       localValuesStayPrivate = true;
        std::vector<MicroInstrRef> spEscapes;
        std::vector<MicroInstrRef> indexedLocalTouches;
        MicroReg                   localBaseReg;
        MicroInstrRef              localBaseRef = MicroInstrRef::invalid();
        bool                       extentsKnown = false;
        std::vector<FrameObject>   objects;
    };

    // A restored register is no longer a frame base, but a straight-line
    // epilogue cannot reach another frame access after restoring it.
    bool isTerminalRegisterRestore(const MicroStorage& storage, MicroInstrRef ref)
    {
        for (MicroInstrRef next = storage.findNextInstructionRef(ref); next.isValid(); next = storage.findNextInstructionRef(next))
        {
            const MicroInstr* inst = storage.ptr(next);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::Ret)
                return true;
            if (inst->op != MicroInstrOpcode::Pop)
                return false;
        }
        return false;
    }

    // Select a unique stable stack copy even when other registers briefly copy
    // the stack pointer. A terminal epilogue restore cannot change its meaning
    // at any later frame access.
    MicroReg findLocalBaseRegister(MicroStorage& storage, MicroOperandStorage& operands, const CallConv& conv, const Encoder* encoder, MicroInstrRef& outRef)
    {
        SmallVector<MicroReg, 8>      candidates;
        SmallVector<MicroInstrRef, 8> candidateRefs;
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            const MicroInstr& inst = *it;
            if (inst.op != MicroInstrOpcode::LoadRegReg)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops || ops[1].reg != conv.stackPointer || ops[2].opBits != MicroOpBits::B64 ||
                !ops[0].reg.isInt() || isFrameBaseRegister(ops[0].reg, conv))
                continue;
            if (std::ranges::find(candidates, ops[0].reg) == candidates.end())
            {
                candidates.push_back(ops[0].reg);
                candidateRefs.push_back(it.current);
            }
        }

        SmallVector<uint8_t, 8> defCounts;
        for (size_t i = 0; i < candidates.size(); ++i)
            defCounts.push_back(0);
        size_t activeCandidates = candidates.size();
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end && activeCandidates; ++it)
        {
            const MicroInstr& inst = *it;
            if (inst.op == MicroInstrOpcode::Pop && isTerminalRegisterRestore(storage, it.current))
                continue;
            const MicroInstrDef& info            = MicroInstr::info(inst.op);
            const auto           countDefinition = [&](const MicroReg reg) {
                const auto candidate = std::ranges::find(candidates, reg);
                if (candidate == candidates.end())
                    return;
                const size_t candidateIndex = static_cast<size_t>(candidate - candidates.begin());
                if (defCounts[candidateIndex] < 2 && ++defCounts[candidateIndex] == 2)
                    --activeCandidates;
            };
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                (encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef)))
            {
                const MicroInstrUseDef useDef = inst.collectUseDef(operands, encoder);
                for (const MicroReg def : useDef.defs)
                    countDefinition(def);
            }
            else if (const MicroInstrOperand* ops = inst.ops(operands))
            {
                const auto modes = info.resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                    if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                        countDefinition(ops[i].reg);
            }
        }

        MicroReg selected;
        size_t   selectedIndex = candidates.size();
        for (size_t i = 0; i < candidates.size(); ++i)
        {
            if (defCounts[i] != 1)
                continue;
            if (selected.isValid())
                return MicroReg::invalid();
            selected      = candidates[i];
            selectedIndex = i;
        }
        if (selected.isValid())
            outRef = candidateRefs[selectedIndex];
        return selected;
    }

    void markEscapedObject(FrameReachability& out, const int64_t offset)
    {
        for (FrameObject& object : out.objects)
        {
            if (offset >= object.start && offset < object.start + static_cast<int64_t>(object.size))
            {
                object.escaped = true;
                return;
            }
        }

        // An address into no known object: the extents cannot vouch for what it
        // reaches.
        out.localSpaceEscapes      = true;
        out.localValuesStayPrivate = false;
    }

    // A short-lived copy that only reads known source objects cannot expose an
    // allocator home. Keep the broader frame model conservative: this proof is
    // only consumed by the private-spill cache, whose slots have separate bounds.
    bool isBoundedReadOnlyFrameCopy(const MicroPassContext& context, const FrameReachability& reach, MicroInstrRef ref)
    {
        const auto&       storage  = *context.instructions;
        const auto&       operands = *context.operands;
        const MicroInstr* copy     = storage.ptr(ref);
        const auto*       copyOps  = copy ? copy->ops(operands) : nullptr;
        if (!reach.extentsKnown || !copy || !copyOps || copy->op != MicroInstrOpcode::LoadRegReg ||
            copyOps[1].reg != reach.localBaseReg || !copyOps[0].reg.isInt() || copyOps[2].opBits != MicroOpBits::B64)
            return false;
        const MicroReg alias        = copyOps[0].reg;
        uint64_t       displacement = 0;
        for (ref = storage.findNextInstructionRef(ref); ref.isValid(); ref = storage.findNextInstructionRef(ref))
        {
            const MicroInstr* inst = storage.ptr(ref);
            if (!inst)
                return false;
            const auto& info = MicroInstr::info(inst->op);
            const auto* ops  = inst->ops(operands);
            if (inst->op == MicroInstrOpcode::Label || inst->op == MicroInstrOpcode::Ret ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            const auto touch = MicroPassHelpers::regTouch(*inst, operands, alias, context.encoder);
            if (touch.use && ops && inst->op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == alias && ops[1].opBits == MicroOpBits::B64)
            {
                const uint64_t amount = ops[3].valueU64;
                if (ops[2].microOp == MicroOp::Add && amount <= UINT64_MAX - displacement)
                    displacement += amount;
                else if (ops[2].microOp == MicroOp::Subtract && amount <= displacement)
                    displacement -= amount;
                else
                    return false;
                continue;
            }
            if (touch.use)
            {
                if (!ops || inst->op != MicroInstrOpcode::LoadRegMem || ops[1].reg != alias || ops[0].reg == alias ||
                    MicroPassHelpers::isAtomicOrdering(*inst, ops))
                    return false;
                if (ops[3].valueU64 > UINT64_MAX - displacement)
                    return false;
                const uint64_t offset = displacement + ops[3].valueU64;
                const uint64_t width  = getNumBytes(ops[2].opBits);
                if (!width || offset + width < offset)
                    return false;
                const bool withinSourceObject = std::ranges::any_of(reach.objects, [&](const FrameObject& object) {
                    if (object.start < 0 || offset < static_cast<uint64_t>(object.start))
                        return false;
                    const uint64_t relative = offset - static_cast<uint64_t>(object.start);
                    return relative <= object.size && width <= object.size - relative;
                });
                if (!withinSourceObject)
                    return false;
            }
            if (touch.def)
            {
                // These unconditional writes replace every pointer bit. Partial
                // writes and read/modify/write instructions retain an alias.
                return !touch.use && ops && ops[0].reg == alias &&
                       (inst->op == MicroInstrOpcode::ClearReg || inst->op == MicroInstrOpcode::LoadRegImm) &&
                       (ops[1].opBits == MicroOpBits::B32 || ops[1].opBits == MicroOpBits::B64);
            }
        }
        return false;
    }

    void analyzeFrameReachability(FrameReachability& out, const MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, const CallConv& conv)
    {
        out.computed = true;

        // Source-object offsets are relative to the compiler's local base,
        // not to every stable copy of the stack pointer.
        if (context.sanitizerFunction && out.localBaseReg.isValid() && out.localBaseReg == context.debugStackBasePhysReg)
        {
            out.extentsKnown = true;
            for (const MicroFrameObject& object : MicroPassHelpers::frameObjects(context))
                out.objects.push_back({.start = static_cast<int64_t>(object.offset), .size = object.size});
            for (const SymbolVariable* symVar : context.sanitizerFunction->parameters())
            {
                if (symVar && symVar->debugStackSlotSize())
                    out.objects.push_back({.start = static_cast<int64_t>(symVar->debugStackSlotOffset()), .size = symVar->debugStackSlotSize()});
            }
        }

        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            const MicroInstr&        inst            = *it;
            const MicroInstrOperand* ops             = inst.ops(operands);
            const MicroInstrDef&     info            = MicroInstr::info(inst.op);
            const auto               markStackEscape = [&] {
                out.spSpaceEscapes = true;
                out.spEscapes.push_back(it.current);
            };

            const auto isTrackedBase = [&](const MicroReg reg) {
                return isFrameBaseRegister(reg, conv) || (out.localBaseReg.isValid() && reg == out.localBaseReg);
            };

            if (inst.op == MicroInstrOpcode::LoadAddrRegMem || inst.op == MicroInstrOpcode::LoadAddrAmcRegMem)
            {
                if (ops && isFrameBaseRegister(ops[1].reg, conv))
                {
                    // An address into the stack-pointer space: call-area
                    // staging and other shapes the extents cannot describe.
                    markStackEscape();
                }
                else if (ops && out.localBaseReg.isValid() && ops[1].reg == out.localBaseReg)
                {
                    if (!out.extentsKnown)
                    {
                        out.localSpaceEscapes      = true;
                        out.localValuesStayPrivate = false;
                    }
                    else if (inst.op == MicroInstrOpcode::LoadAddrRegMem)
                        markEscapedObject(out, static_cast<int64_t>(ops[3].valueU64));
                    else
                        markEscapedObject(out, static_cast<int64_t>(ops[6].valueU64));
                }
            }

            if (!ops)
                continue;
            const auto modes = info.resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if (modes[i] == MicroInstrRegMode::None || !isTrackedBase(ops[i].reg))
                    continue;
                if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop)
                    continue;
                if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                    continue;
                // The prologue copy that defines the local base is the one
                // legitimate value use of the stack pointer.
                if (inst.op == MicroInstrOpcode::LoadRegReg && ops &&
                    (isFrameBaseRegister(ops[0].reg, conv) || (out.localBaseReg.isValid() && ops[0].reg == out.localBaseReg)))
                    continue;
                if (info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && i == info.memBaseOperandIndex)
                    continue;
                uint8_t memoryBase = 0;
                if (ops[i].reg == out.localBaseReg && MicroPassHelpers::dereferenceBaseOperandIndex(memoryBase, inst.op, info) && i == memoryBase)
                {
                    // An indexed access does not expose the address as a value,
                    // but its byte range is unknown. Spill caching can cross it
                    // only when it is outside the loop being rewritten.
                    out.localSpaceEscapes = true;
                    out.indexedLocalTouches.push_back(it.current);
                    continue;
                }
                if (inst.op == MicroInstrOpcode::LoadAddrRegMem || inst.op == MicroInstrOpcode::LoadAddrAmcRegMem)
                    continue; // classified above, per object
                if (isFrameBaseRegister(ops[i].reg, conv))
                    markStackEscape();
                else
                {
                    out.localSpaceEscapes = true;
                    out.localValuesStayPrivate &= isBoundedReadOnlyFrameCopy(context, out, it.current);
                }
            }
        }

        out.wholeFramePrivate = !out.spSpaceEscapes && !out.localSpaceEscapes &&
                                std::ranges::none_of(out.objects, &FrameObject::escaped);
    }

    // The extent of the source object containing `offset`, as a write range
    // over the local-base space. An indexed access through the local base
    // stays inside the object its displacement names, so widening it to that
    // object is what makes it placeable.
    bool findContainingObject(FrameRef& out, const FrameReachability& reach, const MicroReg base, const int64_t offset)
    {
        if (!reach.extentsKnown)
            return false;

        for (const FrameObject& object : reach.objects)
        {
            if (offset >= object.start && offset < object.start + static_cast<int64_t>(object.size))
            {
                out.base = base;
                out.lo   = static_cast<uint64_t>(object.start);
                out.hi   = static_cast<uint64_t>(object.start) + object.size;
                return true;
            }
        }

        return false;
    }

    // Whether no program pointer can land on this slot. An escaped local
    // pointer may also reach stack-pointer slots, so only local-base slots
    // can use source-object extents without a common displacement proof.
    bool slotIsUnreachable(const FrameReachability& reach, const FrameRef& slot, const CallConv& conv)
    {
        if (reach.wholeFramePrivate)
            return true;

        if (isFrameBaseRegister(slot.base, conv))
            return false;

        if (reach.spSpaceEscapes || reach.localSpaceEscapes || !reach.extentsKnown)
            return false;

        for (const FrameObject& object : reach.objects)
        {
            const auto start = static_cast<uint64_t>(object.start);
            if (slot.lo >= start && slot.hi <= start + object.size)
                return !object.escaped;
        }

        return false;
    }
    bool overlaps(const FrameRef& a, const FrameRef& b)
    {
        // Different frame bases may refer to the same stack bytes. Without a
        // common displacement proof, treat them as potentially overlapping.
        return a.base != b.base || (a.lo < b.hi && b.lo < a.hi);
    }

    struct FrameRangeNormalizer
    {
        const MicroPassContext&                     context;
        const MicroControlFlowGraph&                cfg;
        const MicroPassHelpers::MicroDomTree&       dom;
        const FrameReachability&                    reach;
        const CallConv&                             conv;
        mutable std::optional<FlatKeyMap<uint64_t>> stackOffsets;
        mutable std::optional<FlatKeyMap<uint64_t>> entryStackOffsets;

        std::optional<int64_t> entryStackOffset(const uint32_t index) const
        {
            const uint32_t entry = cfg.singleEntry();
            if (entry == MicroControlFlowGraph::K_NO_INDEX)
                return std::nullopt;
            if (!entryStackOffsets)
                entryStackOffsets = MicroPassHelpers::collectStackPointerOffsets(context, cfg.instructionRefs()[entry], 0);
            const auto* delta = entryStackOffsets->find(cfg.instructionRefs()[index].get());
            if (!delta)
                return std::nullopt;
            const int64_t signedDelta = static_cast<int64_t>(*delta);
            if (signedDelta < INT32_MIN || signedDelta > INT32_MAX)
                return std::nullopt;
            return signedDelta;
        }

        bool isPrivateSpill(const FrameRef& slot, const uint32_t index) const
        {
            if (slot.base != conv.stackPointer || context.spillFrameEntryLo >= context.spillFrameEntryHi || slot.hi < slot.lo)
                return false;
            const auto    delta        = entryStackOffset(index);
            const int64_t displacement = static_cast<int64_t>(slot.lo);
            if (!delta || displacement < INT32_MIN || displacement > INT32_MAX)
                return false;
            const int64_t start = *delta + displacement;
            return start >= context.spillFrameEntryLo && start <= context.spillFrameEntryHi &&
                   slot.hi - slot.lo <= static_cast<uint64_t>(context.spillFrameEntryHi - start);
        }

        FrameRef normalize(FrameRef range, const uint32_t index) const
        {
            const uint32_t frameBaseIndex = cfg.indexOf(reach.localBaseRef);
            if (range.base != conv.stackPointer || !reach.localBaseReg.isValid() ||
                frameBaseIndex == MicroControlFlowGraph::K_NO_INDEX || !dom.dominates(frameBaseIndex, index))
                return range;
            if (!stackOffsets)
                stackOffsets = MicroPassHelpers::collectStackPointerOffsets(context, reach.localBaseRef, 0);
            const uint64_t* delta = stackOffsets->find(cfg.instructionRefs()[index].get());
            if (!delta)
                return range;
            const uint64_t lo = range.lo + *delta;
            const uint64_t hi = range.hi + *delta;
            if (hi < lo)
                return range;
            return FrameRef{reach.localBaseReg, lo, hi};
        }
    };

    struct Hoist
    {
        MicroInstrRef ref;
        MicroInstrRef beforeRef;
    };

    // One loop-carried slot promoted out of memory: its load and store inside
    // the body go away, the register is seeded before the loop and written back
    // once after it.
    struct Carried
    {
        MicroInstrRef loadRef;
        MicroInstrRef storeRef;
        MicroInstrRef seedBeforeRef;   // insert the seeding load before this, or invalid if not needed
        MicroInstrRef writeBackBefore; // insert the write-back before this
        MicroReg      reg;
        MicroReg      base;
        uint64_t      offset = 0;
        MicroOpBits   bits   = MicroOpBits::Zero;
    };

    struct SunkStore
    {
        MicroInstrRef storeRef;
        MicroInstrRef writeBackBefore;
        MicroReg      source;
        MicroReg      base;
        uint64_t      offset = 0;
        MicroOpBits   bits   = MicroOpBits::Zero;
    };

    // A redundant reload whose destination is reused right afterwards for
    // something else: rather than leaving a register copy behind, point its
    // readers at the register the slot was hoisted into and report that the
    // load itself can go.
    //
    // The scan is linear and stops at anything that could bring in a different
    // value for the destination: a label (a join arrives with its own), a call,
    // an unconditional jump, or the end of the body. A conditional exit is
    // allowed through only when the destination is dead on the way out, so
    // nothing outside the loop can observe the register we stopped writing.
    // Success means a redefinition was reached, which is what makes the load
    // dead rather than merely redundant.
    bool redirectUsesToHoistedRegister(MicroStorage& storage, MicroOperandStorage& operands, const MicroControlFlowGraph& cfg, const MicroPhysLiveness& liveness, const std::vector<uint8_t>& inBody, const uint32_t loadIndex, const MicroReg hoisted, const Encoder* encoder)
    {
        const auto     instrRefs = cfg.instructionRefs();
        const uint32_t n         = cfg.instructionCount();

        const MicroInstr*        loadInst = storage.ptr(instrRefs[loadIndex]);
        const MicroInstrOperand* loadOps  = loadInst ? loadInst->ops(operands) : nullptr;
        if (!loadOps)
            return false;
        const MicroReg dead = loadOps[0].reg;

        // Pass one decides; nothing is rewritten until the whole stretch is known
        // to be safe.
        SmallVector<uint32_t> useSites;
        bool                  redefined = false;
        for (uint32_t k = loadIndex + 1; k < n && !redefined; ++k)
        {
            if (!inBody[k])
                return false;
            const MicroInstr* inst = storage.ptr(instrRefs[k]);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::Label)
                return false;

            const MicroInstrDef& info   = MicroInstr::info(inst->op);
            const auto&          useDef = liveness.useDefs[k];
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) || useDef.isCall)
                return false;

            const bool usesDead = useDef.usesReg(dead);
            const bool defsDead = useDef.definesReg(dead);

            // A read-modify-write of the destination is both, and rewriting only
            // its read half would change what it writes.
            if (defsDead && usesDead)
                return false;
            if (defsDead)
            {
                redefined = true;
                break;
            }
            if (usesDead)
                useSites.push_back(k);

            if (info.flags.has(MicroInstrFlagsE::JumpInstruction))
            {
                if (!info.flags.has(MicroInstrFlagsE::ConditionalJump))
                    return false;
                const uint32_t deadBit = MicroPhysLiveness::bitOf(dead);
                if (deadBit >= MicroPhysLiveness::K_INVALID_BIT)
                    return false;
                for (const uint32_t succ : cfg.successors(k))
                {
                    if (succ < n && !inBody[succ] && (liveness.liveIn[succ] & (1ull << deadBit)) != 0)
                        return false;
                }
            }
        }

        if (!redefined)
            return false;

        // Every rewritten instruction has to remain encodable with the hoisted
        // register in place of the dead one.
        for (const uint32_t k : useSites)
        {
            const MicroInstr*        inst = storage.ptr(instrRefs[k]);
            const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!ops)
                return false;

            MicroInstrOperand probe[8] = {};
            if (inst->numOperands > 8)
                return false;
            for (uint8_t o = 0; o < inst->numOperands; ++o)
            {
                probe[o] = ops[o];
                if (probe[o].reg == dead)
                    probe[o].reg = hoisted;
            }

            if (encoder)
            {
                MicroInstr probeInst;
                probeInst.op          = inst->op;
                probeInst.numOperands = inst->numOperands;

                MicroConformanceIssue issue;
                if (encoder->queryConformanceIssue(issue, probeInst, probe))
                    return false;
            }
        }

        for (const uint32_t k : useSites)
        {
            const MicroInstr*  inst = storage.ptr(instrRefs[k]);
            MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!ops)
                continue;
            const auto modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
            for (size_t operandIndex = 0; operandIndex < modes.size(); ++operandIndex)
            {
                const MicroInstrRegMode mode = modes[operandIndex];
                if (mode != MicroInstrRegMode::Use && mode != MicroInstrRegMode::UseDef)
                    continue;
                MicroReg& reg = ops[operandIndex].reg;
                if (reg.isValid() && !reg.isNoBase() && reg == dead)
                    reg = hoisted;
            }
        }

        return true;
    }

    // The register allocator hands every non-pinned loop-carried value a stable
    // memory home and writes it back at each control-flow boundary, so an
    // accumulator is loaded and stored on every iteration even when one register
    // could have carried it. This finds that shape and keeps the value in the
    // register the allocator already chose.
    //
    // What has to hold, and all of it is checked on the emitted code:
    //   - the body touches the slot exactly twice, one load then one store, at
    //     the same width and through the same register;
    //   - that register carries nothing else across the iteration: every
    //     definition of it in the body lies between the load and the store, and
    //     it is neither read before the load nor read after the store;
    //   - every way out of the loop lands on one instruction that nothing
    //     outside the loop jumps to, so a single write-back covers them all;
    //   - the register is dead where the seeding load and the write-back land.
    void promoteCarriedSlots(MicroStorage&                storage,
                             MicroOperandStorage&         operands,
                             const MicroControlFlowGraph& cfg,
                             const MicroPhysLiveness&     liveness,
                             const NaturalLoop&           loop,
                             const MicroInstrRef          headerRef,
                             const uint32_t               preheaderIndex,
                             const CallConv&              conv,
                             const FrameReachability&     reach,
                             const bool                   restrictToUnreachable,
                             const MicroPassContext&,
                             std::vector<Carried>&   out,
                             std::vector<SunkStore>& sunkStores)
    {
        const auto     instrRefs = cfg.instructionRefs();
        const uint32_t n         = cfg.instructionCount();
        const auto&    inBody    = loop.inBody;

        // Every way out of the loop must converge on one instruction that only
        // the loop reaches.
        uint32_t exitTarget = std::numeric_limits<uint32_t>::max();
        for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
        {
            if (!inBody[i])
                continue;
            for (const uint32_t succ : cfg.successors(i))
            {
                if (succ < n && (inBody[succ] || isJumpTableLabel(storage, instrRefs[succ])))
                    continue;
                if (exitTarget != std::numeric_limits<uint32_t>::max() && exitTarget != succ)
                    return;
                exitTarget = succ;
            }
        }
        if (exitTarget >= n)
            return;
        for (const uint32_t pred : cfg.predecessors(exitTarget))
        {
            if (pred < n && !inBody[pred])
                return;
        }

        // The write-back belongs at the start of the exit block. When the loop leaves through a
        // label, that start is after the label, since every edge into the block passes it. When
        // it leaves by falling through onto an ordinary instruction the block starts at that
        // instruction, and placing the store after it puts the store past whatever that
        // instruction is - past an unconditional jump, nothing ever runs it, and the loop's
        // result is silently left in the register it was promoted into.
        const MicroInstr* exitInst = storage.ptr(instrRefs[exitTarget]);
        if (!exitInst)
            return;

        MicroInstrRef writeBackBefore = instrRefs[exitTarget];
        if (exitInst->op == MicroInstrOpcode::Label)
        {
            writeBackBefore = storage.findNextInstructionRef(writeBackBefore);
            if (!writeBackBefore.isValid())
                return;
        }

        // Index every constant-offset frame access of the body by (base, slot).
        struct SlotUse
        {
            uint32_t    loadIndex  = std::numeric_limits<uint32_t>::max();
            uint32_t    storeIndex = std::numeric_limits<uint32_t>::max();
            uint32_t    accesses   = 0;
            MicroReg    reg;
            MicroReg    base;
            uint64_t    offset = 0;
            MicroOpBits bits   = MicroOpBits::Zero;
        };
        const auto slotKey = [](const MicroReg base, const uint64_t offset) {
            return (static_cast<uint64_t>(base.hash()) << 32) ^ offset;
        };
        // Ordered by key, so the candidates are visited in an order that does not depend on the
        // functions this worker compiled before.
        thread_local std::map<uint64_t, SlotUse> slots;
        thread_local std::vector<FrameRef>       blockedRanges;
        slots.clear();
        blockedRanges.clear();

        for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
        {
            if (!inBody[i])
                continue;
            const MicroInstr* inst = storage.ptr(instrRefs[i]);
            if (!inst)
                return;
            const MicroInstrOperand* ops = inst->ops(operands);

            FrameRef ref;
            if (isFrameLoad(ref, *inst, ops, conv, reach.localBaseReg))
            {
                SlotUse& use = slots[slotKey(ref.base, ref.lo)];
                ++use.accesses;
                use.base   = ref.base;
                use.offset = ref.lo;
                if (use.loadIndex != std::numeric_limits<uint32_t>::max())
                    use.accesses = 99; // a second load: not the shape
                use.loadIndex = i;
                use.reg       = ops[0].reg;
                use.bits      = ops[2].opBits;
                continue;
            }

            if (inst->op == MicroInstrOpcode::LoadMemReg && ops &&
                (isFrameBaseRegister(ops[0].reg, conv) || (reach.localBaseReg.isValid() && ops[0].reg == reach.localBaseReg)))
            {
                SlotUse& use = slots[slotKey(ops[0].reg, ops[3].valueU64)];
                ++use.accesses;
                use.base   = ops[0].reg;
                use.offset = ops[3].valueU64;
                if (use.storeIndex != std::numeric_limits<uint32_t>::max())
                    use.accesses = 99;
                use.storeIndex = i;
                continue;
            }

            // Any other frame access at all disqualifies the slot it touches. A write the
            // caller could not place is either refused there or proven unable to reach the
            // frame at all, so nothing else needs accounting for here.
            FrameRef written;
            if (frameWriteRange(written, *inst, ops, conv, reach.localBaseReg))
            {
                slots[slotKey(written.base, written.lo)].accesses = 99;
                continue;
            }

            // Any other addressed touch of the frame - an indexed access, a
            // vector load, a compare against memory - disqualifies whatever it
            // can land on: its whole object through the local base, a
            // conservative window otherwise. Removing a slot's store while
            // something else still reads the home would hand that reader a
            // stale value.
            const MicroInstrDef& accessInfo = MicroInstr::info(inst->op);
            if (ops && accessInfo.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands))
            {
                const MicroReg accessBase = ops[accessInfo.memBaseOperandIndex].reg;
                const bool     tracked    = isFrameBaseRegister(accessBase, conv) || (reach.localBaseReg.isValid() && accessBase == reach.localBaseReg);
                if (tracked)
                {
                    const auto accessOffset = static_cast<int64_t>(ops[accessInfo.memOffsetOperandIndex].valueU64);
                    FrameRef   touchedRange;
                    if (!findContainingObject(touchedRange, reach, accessBase, accessOffset))
                    {
                        touchedRange.base = accessBase;
                        touchedRange.lo   = static_cast<uint64_t>(accessOffset);
                        touchedRange.hi   = touchedRange.lo + 16;
                    }
                    blockedRanges.push_back(touchedRange);
                }
            }
        }

        for (auto& [key, use] : slots)
        {
            const uint64_t offset = use.offset;
            if (use.accesses == 1 && use.loadIndex == std::numeric_limits<uint32_t>::max() &&
                use.storeIndex != std::numeric_limits<uint32_t>::max())
            {
                const MicroInstr*        storeInst = storage.ptr(instrRefs[use.storeIndex]);
                const MicroInstrOperand* storeOps  = storeInst ? storeInst->ops(operands) : nullptr;
                if (!storeOps || use.storeIndex == 0)
                    continue;
                if (std::ranges::any_of(sunkStores, [&](const SunkStore& sunk) { return sunk.storeRef == instrRefs[use.storeIndex]; }))
                    continue;

                const MicroReg    source = storeOps[1].reg;
                const MicroOpBits bits   = storeOps[2].opBits;
                if (!source.isInt() || bits != MicroOpBits::B64 || source == use.base)
                    continue;

                const FrameRef slotRef{use.base, offset, offset + getNumBytes(bits)};
                bool           blocked = std::ranges::any_of(blockedRanges, [&](const FrameRef& range) { return overlaps(slotRef, range); });
                if (blocked || !slotIsUnreachable(reach, slotRef, conv))
                    continue;

                // A different frame access, including a partially overlapping one, must
                // not observe the old home while its write is delayed.
                for (uint32_t k = loop.bodyBegin; k < loop.bodyEnd && !blocked; ++k)
                {
                    if (!inBody[k] || k == use.storeIndex)
                        continue;
                    const MicroInstr*        other    = storage.ptr(instrRefs[k]);
                    const MicroInstrOperand* otherOps = other ? other->ops(operands) : nullptr;
                    FrameRef                 otherRef;
                    if (other && (isFrameLoad(otherRef, *other, otherOps, conv, reach.localBaseReg) ||
                                  frameWriteRange(otherRef, *other, otherOps, conv, reach.localBaseReg)))
                        blocked = overlaps(slotRef, otherRef);
                }
                if (blocked)
                    continue;

                // The update and the store are adjacent. The source register has no
                // other definition in the body, so an early exit still sees its
                // previous value and an exit after the update sees the new one.
                const MicroInstr*        update    = storage.ptr(instrRefs[use.storeIndex - 1]);
                const MicroInstrOperand* updateOps = update ? update->ops(operands) : nullptr;
                if (!inBody[use.storeIndex - 1] || !update || update->op != MicroInstrOpcode::OpBinaryRegImm ||
                    !updateOps || updateOps[0].reg != source || updateOps[1].opBits != bits ||
                    updateOps[2].microOp != MicroOp::Add)
                    continue;
                bool otherDefinition = false;
                for (uint32_t k = loop.bodyBegin; k < loop.bodyEnd && !otherDefinition; ++k)
                {
                    if (!inBody[k] || k == use.storeIndex - 1)
                        continue;
                    otherDefinition = liveness.useDefs[k].definesReg(source);
                }
                if (otherDefinition)
                    continue;

                // The loop may exit before its first update. Its preheader must
                // initialize both the frame home and the source to one value.
                const MicroInstr*        initialStore = storage.ptr(instrRefs[preheaderIndex]);
                const MicroInstrOperand* initialOps   = initialStore ? initialStore->ops(operands) : nullptr;
                if (!initialStore || initialStore->op != MicroInstrOpcode::LoadMemReg || !initialOps ||
                    initialOps[0].reg != use.base || initialOps[3].valueU64 != offset || initialOps[2].opBits != bits)
                    continue;
                if (initialOps[1].reg != source)
                {
                    if (!preheaderIndex)
                        continue;
                    const MicroInstr*        copy    = storage.ptr(instrRefs[preheaderIndex - 1]);
                    const MicroInstrOperand* copyOps = copy ? copy->ops(operands) : nullptr;
                    if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || !copyOps ||
                        copyOps[0].reg != source || copyOps[1].reg != initialOps[1].reg || copyOps[2].opBits != bits)
                        continue;
                }

                sunkStores.push_back({instrRefs[use.storeIndex], writeBackBefore, source, use.base, offset, bits});
                continue;
            }
            if (use.accesses != 2 || use.loadIndex == std::numeric_limits<uint32_t>::max() ||
                use.storeIndex == std::numeric_limits<uint32_t>::max() || use.loadIndex > use.storeIndex)
                continue;

            FrameRef slotRef;
            slotRef.base = use.base;
            slotRef.lo   = offset;
            slotRef.hi   = offset + getNumBytes(use.bits);

            bool blocked = std::ranges::any_of(blockedRanges, [&](const FrameRef& range) { return overlaps(slotRef, range); });
            for (uint32_t k = loop.bodyBegin; k < loop.bodyEnd && !blocked; ++k)
            {
                if (!inBody[k] || k == use.loadIndex || k == use.storeIndex)
                    continue;
                const MicroInstr*        other    = storage.ptr(instrRefs[k]);
                const MicroInstrOperand* otherOps = other ? other->ops(operands) : nullptr;
                FrameRef                 otherRef;
                if (other && (isFrameLoad(otherRef, *other, otherOps, conv, reach.localBaseReg) ||
                              frameWriteRange(otherRef, *other, otherOps, conv, reach.localBaseReg)))
                    blocked = overlaps(slotRef, otherRef);
            }
            if (blocked)
                continue;

            if (restrictToUnreachable && !slotIsUnreachable(reach, slotRef, conv))
                continue;
            const MicroInstr*        loadInst  = storage.ptr(instrRefs[use.loadIndex]);
            const MicroInstr*        storeInst = storage.ptr(instrRefs[use.storeIndex]);
            const MicroInstrOperand* storeOps  = storeInst ? storeInst->ops(operands) : nullptr;
            if (!loadInst || !storeOps)
                continue;
            if (storeOps[1].reg != use.reg || storeOps[2].opBits != use.bits)
                continue;
            if (!use.reg.isInt() && !use.reg.isFloat())
                continue;
            if (isFrameBaseRegister(use.reg, conv) || (reach.localBaseReg.isValid() && use.reg == reach.localBaseReg))
                continue;

            // The register must carry nothing else around the iteration.
            bool usable = true;
            for (uint32_t k = 0; k < n && usable; ++k)
            {
                // All touches from the load through the store belong to this
                // accumulator. The next iteration checks the first index after it.
                if (k == use.loadIndex)
                {
                    k = use.storeIndex;
                    continue;
                }
                if (!inBody[k])
                    continue;
                const auto& useDef = liveness.useDefs[k];
                usable             = !useDef.definesReg(use.reg) && !useDef.usesReg(use.reg);
            }
            if (!usable)
                continue;

            // Nothing outside may read the register we now leave holding the
            // accumulator, and nothing may be holding a live value where the
            // seeding load lands.
            if (liveness.isLiveOut(exitTarget, use.reg))
                continue;
            if (liveness.isLiveOut(preheaderIndex, use.reg))
                continue;

            // The preheader usually stores the initial value into the slot
            // already, in which case the register still holds it and no seeding
            // load is needed.
            MicroInstrRef     seedBefore = headerRef;
            const MicroInstr* prev       = storage.ptr(instrRefs[preheaderIndex]);
            if (prev && prev->op == MicroInstrOpcode::LoadMemReg)
            {
                const MicroInstrOperand* prevOps = prev->ops(operands);
                if (prevOps && prevOps[0].reg == use.base && prevOps[3].valueU64 == offset &&
                    prevOps[1].reg == use.reg && prevOps[2].opBits == use.bits)
                    seedBefore = MicroInstrRef::invalid();
            }

            out.push_back({.loadRef         = instrRefs[use.loadIndex],
                           .storeRef        = instrRefs[use.storeIndex],
                           .seedBeforeRef   = seedBefore,
                           .writeBackBefore = writeBackBefore,
                           .reg             = use.reg,
                           .base            = use.base,
                           .offset          = offset,
                           .bits            = use.bits});
        }
    }

    // Only registers whose incoming value is already preserved may be borrowed
    // without changing the prologue, epilogue or unwind description.
    SmallVector<MicroReg, 8> savedIntegerRegisters(const MicroPassContext& context, const CallConv& conv)
    {
        SmallVector<MicroReg, 8> result;
        for (const MicroInstr& inst : context.instructions->view())
        {
            const auto flags = MicroInstr::info(inst.op).flags;
            if (inst.op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                break;
            const auto* ops = inst.ops(*context.operands);
            if (inst.op != MicroInstrOpcode::Push || !ops || !conv.isIntPersistentReg(ops[0].reg))
                continue;
            const MicroReg reg = ops[0].reg;
            if (isFrameBaseRegister(reg, conv) || reg == context.debugStackBasePhysReg)
                continue;
            if (std::ranges::find(result, reg) == result.end())
                result.push_back(reg);
        }
        return result;
    }

    // Recover the low 64 bits through a short raw-copy chain. The original
    // loop's definition mask excludes even partial writes to the integer source.
    MicroReg invariantSpillSource(const MicroPassContext& context, MicroInstrRef storeRef, const uint64_t invariantInputs)
    {
        const auto& storage  = *context.instructions;
        const auto& operands = *context.operands;
        const auto* store    = storage.ptr(storeRef);
        const auto* stored   = store ? store->ops(operands) : nullptr;
        if (!store || !stored || store->op != MicroInstrOpcode::LoadMemReg || stored[2].opBits != MicroOpBits::B64)
            return MicroReg::invalid();
        MicroReg value = stored[1].reg;
        if (value.isInt() && (invariantInputs & MicroPhysLiveness::maskOf(value)))
            return value;
        using MicroOptimizationLimits::PostRALoopHoist::K_MAX_SPILL_SOURCE_LOOKBACK;
        MicroInstrRef cursor = storage.findPreviousInstructionRef(storeRef);
        for (uint32_t step = 0; step < K_MAX_SPILL_SOURCE_LOOKBACK && cursor.isValid(); ++step, cursor = storage.findPreviousInstructionRef(cursor))
        {
            const MicroInstr* inst = storage.ptr(cursor);
            if (!inst)
                break;
            const auto& info = MicroInstr::info(inst->op);
            if (inst->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                break;
            if (!MicroPassHelpers::regTouch(*inst, operands, value, context.encoder).def)
                continue;
            const auto* ops = inst->ops(operands);
            if (!ops || inst->op != MicroInstrOpcode::LoadRegReg || ops[0].reg != value ||
                (ops[2].opBits != MicroOpBits::B64 && ops[2].opBits != MicroOpBits::B128) ||
                (ops[2].opBits == MicroOpBits::B128 && (ops[0].reg.isInt() || ops[1].reg.isInt())))
                break;
            value = ops[1].reg;
            if (value.isInt() && (invariantInputs & MicroPhysLiveness::maskOf(value)))
                return value;
        }
        return MicroReg::invalid();
    }

    // Scalar spill homes may borrow the other register bank without arithmetic
    // conversion. Integer homes prefer an idle, already saved integer register, then
    // an unused caller-saved SIMD register, even when the original GP register
    // changes roles between accesses. Keeping every read and write coherent also
    // handles branch arms and distinct loop exits.
    bool cachePrivateSpills(
        MicroPassContext&            context,
        const MicroControlFlowGraph& cfg,
        const MicroPhysLiveness&     liveness,
        const NaturalLoop&           loop,
        const FrameReachability&     reach,
        const FrameRangeNormalizer&  ranges,
        const bool                   stackEscaped,
        std::vector<uint8_t>&        visited)
    {
        if (stackEscaped || (reach.localSpaceEscapes && !reach.localValuesStayPrivate) || context.spillAreaLo >= context.spillAreaHi)
            return false;
        const CallConv& conv     = CallConv::get(context.callConvKind);
        auto&           storage  = *context.instructions;
        auto&           operands = *context.operands;
        const auto      refs     = cfg.instructionRefs();
        for (const MicroInstrRef touch : reach.indexedLocalTouches)
        {
            const uint32_t index = cfg.indexOf(touch);
            if (index == MicroControlFlowGraph::K_NO_INDEX || loop.inBody[index])
                return false;
        }

        SmallVector<uint32_t, 4>      entries;
        SmallVector<MicroInstrRef, 4> seeds;
        for (const uint32_t predecessor : cfg.predecessors(loop.header))
        {
            if (predecessor >= refs.size())
                return false;
            if (loop.inBody[predecessor])
                continue;
            const MicroInstr* inst = storage.ptr(refs[predecessor]);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::JumpCond)
                seeds.push_back(refs[predecessor]);
            else if (predecessor + 1 == loop.header)
                seeds.push_back(refs[loop.header]);
            else
                return false;
            entries.push_back(predecessor);
        }
        if (entries.empty())
            return false;

        SmallVector<uint32_t, 4> calls;
        SmallVector<FrameRef, 8> localTouches;
        uint64_t                 unavailable    = 0;
        uint64_t                 definedRegs    = 0;
        uint64_t                 rawCopySources = 0;
        for (uint32_t index = loop.bodyBegin; index < loop.bodyEnd && index < refs.size(); ++index)
        {
            if (!loop.inBody[index])
                continue;
            const auto& useDef = liveness.useDefs[index];
            definedRegs |= useDef.defs;
            const MicroInstr* sourceInst = storage.ptr(refs[index]);
            const auto*       sourceOps  = sourceInst ? sourceInst->ops(operands) : nullptr;
            if (sourceOps && sourceInst->op == MicroInstrOpcode::LoadRegReg && sourceOps[0].reg.isFloat() &&
                sourceOps[1].reg.isInt() && sourceOps[2].opBits == MicroOpBits::B64)
                rawCopySources |= MicroPhysLiveness::maskOf(sourceOps[1].reg);
            if (sourceOps && sourceInst->op == MicroInstrOpcode::LoadMemReg && sourceOps[0].reg == conv.stackPointer &&
                sourceOps[1].reg.isInt() && sourceOps[2].opBits == MicroOpBits::B64)
                rawCopySources |= MicroPhysLiveness::maskOf(sourceOps[1].reg);
            // Any other frame base can alias an SP spill. Record only fixed
            // accesses; indexed or escaped addresses need a wider proof.
            for (const MicroReg frameBase : {reach.localBaseReg, conv.framePointer})
            {
                if (!frameBase.isValid() || frameBase == conv.stackPointer || !useDef.usesReg(frameBase))
                    continue;
                const MicroInstr* inst = storage.ptr(refs[index]);
                const auto*       ops  = inst ? inst->ops(operands) : nullptr;
                if (!inst || !ops)
                    return false;
                if (frameBase == reach.localBaseReg && isBoundedReadOnlyFrameCopy(context, reach, refs[index]))
                    continue;
                const auto&                 info = MicroInstr::info(inst->op);
                MicroPassHelpers::AmcLayout layout;
                if (!info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) ||
                    ops[info.memBaseOperandIndex].reg != frameBase ||
                    inst->op == MicroInstrOpcode::LoadAddrRegMem || MicroPassHelpers::amcLayoutFor(layout, inst->op) ||
                    MicroPassHelpers::isAtomicOrdering(*inst, ops))
                    return false;
                const auto modes = info.resolvedRegModes(ops);
                for (size_t operand = 0; operand < modes.size(); ++operand)
                    if (operand != info.memBaseOperandIndex && modes[operand] != MicroInstrRegMode::None && ops[operand].reg == frameBase)
                        return false;
                uint64_t width = std::max<uint64_t>(info.fixedMemoryBytes, info.flags.has(MicroInstrFlagsE::Fixed128BitOperands) ? 16 : 0);
                for (uint32_t operand = 0; operand < inst->numOperands; ++operand)
                    if (info.opBitsMask & (1u << operand))
                        width = std::max<uint64_t>(width, getNumBytes(ops[operand].opBits));
                const uint64_t offset = ops[info.memOffsetOperandIndex].valueU64;
                if (!width || offset + width < offset)
                    return false;
                localTouches.push_back({frameBase, offset, offset + width});
            }
            unavailable |= useDef.uses;
            unavailable |= useDef.isCall ? useDef.defs & liveness.liveOut[index] : useDef.defs;
            if (useDef.isCall)
                calls.push_back(index);
        }
        SmallVector<MicroReg, 16> available;
        SmallVector<MicroReg, 16> candidates;
        for (const MicroReg reg : savedIntegerRegisters(context, conv))
            candidates.push_back(reg);
        for (const MicroReg reg : conv.floatPersistentRegs)
            if (reg.index() < 32 && (context.savedFloatRegMask & (1u << reg.index())))
                candidates.push_back(reg);
        for (const MicroReg reg : conv.floatTransientRegs)
            candidates.push_back(reg);
        // Floating spill bits may also use an otherwise idle caller-saved GP
        // register. Integer homes keep their existing register preference.
        for (const MicroReg reg : conv.intTransientRegs)
            if (!isFrameBaseRegister(reg, conv) && reg != reach.localBaseReg && reg != context.debugStackBasePhysReg)
                candidates.push_back(reg);
        for (const MicroReg reg : candidates)
            if (!(unavailable & (1ull << MicroPhysLiveness::bitOf(reg))) &&
                std::ranges::none_of(entries, [&](const uint32_t entry) { return liveness.isLiveOut(entry, reg); }))
                available.push_back(reg);
        const uint64_t invariantInputs = rawCopySources & ~definedRegs;
        if (available.empty() && (invariantInputs == 0 || !calls.empty()))
            return false;

        // A clobbered cache needs a call-free route to avoid restoring it on
        // every trip. An already preserved register can cross all calls.
        bool callFreeTrip = calls.empty();
        if (!calls.empty())
        {
            visited.assign(refs.size(), 0);
            SmallVector<uint32_t> pending;
            pending.push_back(loop.header);
            while (!pending.empty() && !callFreeTrip)
            {
                const uint32_t index = pending.back();
                pending.pop_back();
                if (visited[index] || liveness.useDefs[index].isCall)
                    continue;
                visited[index] = 1;
                for (const uint32_t successor : cfg.successors(index))
                {
                    if (successor == loop.header)
                        callFreeTrip = true;
                    else if (successor < refs.size() && loop.inBody[successor] && !visited[successor])
                        pending.push_back(successor);
                }
            }
        }

        struct Slot
        {
            FrameRef                      range;
            SmallVector<MicroInstrRef, 4> accesses;
            uint32_t                      writes   = 0;
            bool                          eligible = true;
            bool                          floating = false;
        };
        SmallVector<Slot, 16>    slots;
        SmallVector<uint32_t, 4> exits;
        for (uint32_t index = loop.bodyBegin; index < loop.bodyEnd && index < refs.size(); ++index)
        {
            if (!loop.inBody[index])
                continue;
            const auto& useDef = liveness.useDefs[index];
            if (useDef.definesReg(conv.stackPointer))
                return false;
            const MicroInstr* inst = storage.ptr(refs[index]);
            const auto*       ops  = inst ? inst->ops(operands) : nullptr;
            if (!inst)
                return false;
            for (const uint32_t successor : cfg.successors(index))
            {
                if (successor >= refs.size())
                    return false;
                if (!loop.inBody[successor] && !isJumpTableLabel(storage, refs[successor]) && std::ranges::find(exits, successor) == exits.end())
                    exits.push_back(successor);
            }

            // A derived stack address or indexed stack access needs a wider
            // alias proof. Other fixed accesses only block overlapping slots.
            if (!useDef.usesReg(conv.stackPointer))
                continue;
            const bool                  load  = inst->op == MicroInstrOpcode::LoadRegMem;
            const bool                  store = inst->op == MicroInstrOpcode::LoadMemReg;
            const auto&                 info  = MicroInstr::info(inst->op);
            MicroPassHelpers::AmcLayout layout;
            if (!ops || !info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) ||
                ops[info.memBaseOperandIndex].reg != conv.stackPointer ||
                inst->op == MicroInstrOpcode::LoadAddrRegMem || MicroPassHelpers::amcLayoutFor(layout, inst->op))
                return false;
            const uint64_t offset = ops[info.memOffsetOperandIndex].valueU64;
            uint64_t       width  = std::max<uint64_t>(info.fixedMemoryBytes, info.flags.has(MicroInstrFlagsE::Fixed128BitOperands) ? 16 : 0);
            for (uint32_t operand = 0; operand < inst->numOperands; ++operand)
                if (info.opBitsMask & (1u << operand))
                    width = std::max<uint64_t>(width, getNumBytes(ops[operand].opBits));
            if (!width)
                return false;
            if (offset + width < offset)
                return false;
            auto found = std::ranges::find_if(slots, [&](const Slot& slot) { return slot.range.lo == offset; });
            if (found == slots.end())
            {
                slots.push_back({.range = {conv.stackPointer, offset, offset + width}});
                found = slots.end() - 1;
            }
            const MicroReg value = (load || store) ? ops[load ? 0 : 1].reg : MicroReg::invalid();
            found->eligible &= (load || store) && width == 8 && found->range.hi == offset + width && (value.isInt() || value.isFloat());
            found->floating |= value.isFloat();
            found->range.hi = std::max(found->range.hi, offset + width);
            found->accesses.push_back(refs[index]);
            found->writes += store;
        }
        if (exits.empty())
            return false;
        SmallVector<MicroInstrRef, 4> writeBacks;
        bool                          exclusiveExits = true;
        for (const uint32_t exit : exits)
        {
            for (const uint32_t predecessor : cfg.predecessors(exit))
                if (predecessor >= refs.size() || !loop.inBody[predecessor])
                    exclusiveExits = false;
            MicroInstrRef     before = refs[exit];
            const MicroInstr* inst   = storage.ptr(before);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::Label)
                before = storage.findNextInstructionRef(before);
            if (!before.isValid())
                return false;
            writeBacks.push_back(before);
        }

        // Prefer the slots with the most traffic. Retain collection order for
        // ties so register assignment does not depend on a hash table's order.
        std::stable_sort(slots.begin(), slots.end(), [](const Slot& a, const Slot& b) { return a.accesses.size() > b.accesses.size(); });
        uint32_t selected = 0;
        for (const Slot& slot : slots)
        {
            if (selected == available.size() && !invariantInputs)
                break;
            // A write-only home is observable after the loop, so it benefits
            // too: the last bank transfer replaces repeated spill stores.
            if (!slot.eligible ||
                slot.range.lo < context.spillAreaLo || slot.range.hi > context.spillAreaHi || slot.range.hi < slot.range.lo)
                continue;
            const uint32_t accessIndex = cfg.indexOf(slot.accesses.front());
            if (accessIndex == MicroControlFlowGraph::K_NO_INDEX || !ranges.isPrivateSpill(slot.range, accessIndex))
                continue;
            const FrameRef comparableSlot = ranges.normalize(slot.range, accessIndex);
            if (std::ranges::any_of(localTouches, [&](const FrameRef& touch) { return overlaps(comparableSlot, touch); }))
                continue;
            bool overlap = false;
            for (const Slot& other : slots)
                if (&slot != &other && overlaps(slot.range, other.range))
                    overlap = true;
            if (overlap)
                continue;

            // Reuse a value already held in an unchanged GP register rather
            // than allocating another cache. The unique write must execute on
            // every path to a read or exit, so no entry memory seed is needed.
            if (invariantInputs && calls.empty() && exclusiveExits && slot.writes == 1)
            {
                MicroInstrRef storeRef = MicroInstrRef::invalid();
                for (const MicroInstrRef access : slot.accesses)
                    if (storage.ptr(access)->op == MicroInstrOpcode::LoadMemReg)
                        storeRef = access;
                const MicroReg source     = invariantSpillSource(context, storeRef, invariantInputs);
                const uint32_t storeIndex = cfg.indexOf(storeRef);
                bool           dominates  = source.isValid() && !isFrameBaseRegister(source, conv) && source != reach.localBaseReg;
                if (dominates)
                {
                    for (const MicroInstrRef access : slot.accesses)
                        dominates &= ranges.dom.dominates(storeIndex, cfg.indexOf(access));
                    for (const uint32_t exit : exits)
                        for (const uint32_t predecessor : cfg.predecessors(exit))
                            dominates &= ranges.dom.dominates(storeIndex, predecessor);
                }
                if (dominates)
                {
                    MicroInstrOperand write[4] = {};
                    write[0].reg               = conv.stackPointer;
                    write[1].reg               = source;
                    write[2].opBits            = MicroOpBits::B64;
                    write[3].valueU64          = slot.range.lo;
                    for (const MicroInstrRef before : writeBacks)
                        storage.insertDerivedBefore(operands, before, MicroInstrOpcode::LoadMemReg, write);
                    for (const MicroInstrRef access : slot.accesses)
                    {
                        if (access == storeRef)
                            continue;
                        MicroInstr* load  = storage.ptr(access);
                        auto*       ops   = load->ops(operands);
                        ops[1].reg        = source;
                        load->op          = MicroInstrOpcode::LoadRegReg;
                        load->numOperands = 3;
                    }
                    storage.erase(storeRef);
                    context.builder->invalidateControlFlowGraph();
                    return true;
                }
            }
            if (selected == available.size())
                continue;

            // Keep writes coherent when calls or shared exits prevent deferred
            // write-back. Existing stores also cover paths that skip the loop.
            const bool writeThrough   = slot.writes && (!calls.empty() || !exclusiveExits);
            const bool needsWriteBack = slot.writes && !writeThrough;

            const auto candidate = std::find_if(available.begin() + selected, available.end(), [&](const MicroReg reg) {
                return slot.floating ? reg.isInt() : reg.isFloat() || conv.isIntPersistentReg(reg);
            });
            if (candidate == available.end())
                continue;
            const MicroReg cached       = *candidate;
            const auto     needsRestore = [&](const uint32_t call) {
                return call + 1 < refs.size() && loop.inBody[call + 1] &&
                       liveness.useDefs[call].definesReg(cached);
            };
            // A called loop must reuse the home enough to repay its explicit
            // entry/restore reads. Otherwise the cold arms grow memory traffic.
            const auto restores     = std::ranges::count_if(calls, needsRestore);
            const auto readsRemoved = slot.accesses.size() - (writeThrough ? slot.writes : 0);
            if ((!callFreeTrip && restores) || (writeThrough && !readsRemoved) || (!calls.empty() && readsRemoved <= seeds.size() + restores))
                continue;
            std::iter_swap(available.begin() + selected, candidate);
            ++selected;
            MicroInstrOperand seed[4] = {};
            seed[0].reg               = cached;
            seed[1].reg               = conv.stackPointer;
            seed[2].opBits            = MicroOpBits::B64;
            seed[3].valueU64          = slot.range.lo;
            for (const MicroInstrRef before : seeds)
                storage.insertDerivedBefore(operands, before, MicroInstrOpcode::LoadRegMem, seed);
            // Private spill homes cannot be changed by a callee. Restore
            // only clobbered caches, on the call's fallthrough edge inside the loop.
            for (const uint32_t call : calls)
            {
                if (needsRestore(call))
                    storage.insertDerivedBefore(operands, refs[call + 1], MicroInstrOpcode::LoadRegMem, seed);
            }
            MicroInstrOperand write[4] = {};
            write[0].reg               = conv.stackPointer;
            write[1].reg               = cached;
            write[2].opBits            = MicroOpBits::B64;
            write[3].valueU64          = slot.range.lo;
            if (needsWriteBack)
                for (const MicroInstrRef before : writeBacks)
                    storage.insertDerivedBefore(operands, before, MicroInstrOpcode::LoadMemReg, write);
            for (const MicroInstrRef ref : slot.accesses)
            {
                MicroInstr* inst = storage.ptr(ref);
                auto*       ops  = inst->ops(operands);
                if (writeThrough && inst->op == MicroInstrOpcode::LoadMemReg)
                {
                    MicroInstrOperand copy[3] = {};
                    copy[0].reg               = cached;
                    copy[1].reg               = ops[1].reg;
                    copy[2].opBits            = MicroOpBits::B64;
                    storage.insertDerivedBefore(operands, ref, MicroInstrOpcode::LoadRegReg, copy);
                    continue;
                }
                if (inst->op == MicroInstrOpcode::LoadRegMem)
                    ops[1].reg = cached;
                else
                    ops[0].reg = cached;
                inst->op          = MicroInstrOpcode::LoadRegReg;
                inst->numOperands = 3;
            }
        }
        if (!selected)
            return false;
        context.builder->invalidateControlFlowGraph();
        return true;
    }

    // Prove register/home equality on every path reaching a latch reload.
    // A previous iteration may assume the same equality at this reload. The
    // first iteration must find an independent seed. The other paths restore
    // the register after their last call or potentially aliasing store.
    bool findLatchReloadRestore(const FrameRangeNormalizer& ranges, uint32_t& restoreBefore, const NaturalLoop& loop, const MicroPhysLiveness& liveness, const uint32_t loadIndex)
    {
        const auto&    cfg      = ranges.cfg;
        const auto     refs     = cfg.instructionRefs();
        const auto&    storage  = *ranges.context.instructions;
        const auto&    operands = *ranges.context.operands;
        const auto&    conv     = ranges.conv;
        const auto*    load     = storage.ptr(refs[loadIndex])->ops(operands);
        const auto     dst      = load[0].reg;
        const auto     stack    = conv.stackPointer;
        const FrameRef slot{stack, load[3].valueU64, load[3].valueU64 + sizeof(uint64_t)};
        if (!ranges.isPrivateSpill(slot, loadIndex))
            return false;
        const auto loadDepth = ranges.entryStackOffset(loadIndex);

        FlatKeySet                seen;
        SmallVector<uint32_t, 16> pending;
        const auto&               incoming = cfg.predecessors(loadIndex);
        pending.append(incoming.data(), incoming.size());
        bool retainedTrip = false;
        while (!pending.empty())
        {
            const uint32_t index = pending.back();
            pending.pop_back();
            if (index == loadIndex)
            {
                retainedTrip = true;
                continue;
            }
            if (!seen.insert(index))
                continue;
            if (seen.size() > MicroOptimizationLimits::PostRALoopHoist::K_MAX_LATCH_RELOAD_VISITS ||
                ranges.entryStackOffset(index) != loadDepth)
                return false;

            const MicroInstr*        inst = storage.ptr(refs[index]);
            const MicroInstrOperand* ops  = inst->ops(operands);
            if (ops && inst->op == MicroInstrOpcode::LoadRegMem && ops[0].reg == dst && ops[1].reg == stack && ops[2].opBits == MicroOpBits::B64 && ops[3].valueU64 == slot.lo)
                continue;
            if (ops && inst->op == MicroInstrOpcode::LoadMemReg && ops[0].reg == stack && ops[1].reg == dst && ops[2].opBits == MicroOpBits::B64 && ops[3].valueU64 == slot.lo)
                continue;

            const auto& useDef = liveness.useDefs[index];
            if (useDef.definesReg(stack) || index == cfg.singleEntry() || cfg.predecessors(index).empty() || MicroPassHelpers::isAtomicOrdering(*inst, ops))
                return false;
            // A non-call definition is not a spill restore, and a call that
            // preserves the register can still modify an escaped home.
            if (useDef.definesReg(dst) != useDef.isCall)
                return false;

            const auto& info         = MicroInstr::info(inst->op);
            bool        needsRestore = useDef.isCall;
            if (!needsRestore && info.flags.has(MicroInstrFlagsE::WritesMemory))
            {
                FrameRef written;
                if (frameWriteRange(written, *inst, ops, conv, ranges.reach.localBaseReg))
                {
                    if (written.hi < written.lo || overlaps(slot, written))
                        return false;
                }
                else
                    needsRestore = true;
            }
            if (needsRestore)
            {
                // The home can have aliases even though its allocation range
                // is private. Reload after the last operation that may change
                // it, rather than assuming a stack-derived pointer is disjoint.
                const auto& successors = cfg.successors(index);
                if (restoreBefore != MicroControlFlowGraph::K_NO_INDEX || !loop.inBody[index] || liveness.isLiveOut(index, dst) ||
                    successors.size() != 1 || successors.front() != index + 1)
                    return false;
                if (!useDef.isCall)
                {
                    // Only defer a guarded call's restore past an aliasing store.
                    // The call must be on every path leading to that store.
                    const uint32_t budget      = MicroOptimizationLimits::PostRALoopHoist::K_MAX_LATCH_RELOAD_VISITS;
                    const uint32_t first       = index - std::min(index - loop.bodyBegin, budget);
                    bool           guardedCall = false;
                    for (uint32_t before = index; before > first;)
                    {
                        --before;
                        const auto& earlier = liveness.useDefs[before];
                        if (loop.inBody[before] && earlier.isCall && earlier.definesReg(dst) && ranges.dom.dominates(before, index))
                        {
                            guardedCall = true;
                            break;
                        }
                    }
                    if (!guardedCall)
                        return false;
                }
                restoreBefore = index + 1;
                continue;
            }
            const auto& predecessors = cfg.predecessors(index);
            pending.append(predecessors.data(), predecessors.size());
        }

        return retainedTrip && restoreBefore != MicroControlFlowGraph::K_NO_INDEX && ranges.entryStackOffset(restoreBefore) == loadDepth;
    }

    bool moveLatchReloadToGuardedPath(const NaturalLoop& loop, const FrameRangeNormalizer& ranges, const MicroPhysLiveness& liveness)
    {
        const auto& cfg = ranges.cfg;
        if (!cfg.addressTakenLabelIndices().empty())
            return false;

        const auto& context  = ranges.context;
        auto&       storage  = *context.instructions;
        auto&       operands = *context.operands;
        const auto  refs     = cfg.instructionRefs();
        for (const uint32_t tail : loop.tails)
        {
            const MicroInstr* jump = storage.ptr(refs[tail]);
            if (jump->op != MicroInstrOpcode::JumpCond || jump->ops(operands)[0].cpuCond != MicroCond::Unconditional)
                continue;

            for (uint32_t loadIndex = tail; loadIndex > loop.header + 1;)
            {
                --loadIndex;
                const MicroInstr*        load = storage.ptr(refs[loadIndex]);
                const MicroInstrOperand* ops  = load->op == MicroInstrOpcode::LoadRegMem ? load->ops(operands) : nullptr;
                if (!ops || ops[1].reg != ranges.conv.stackPointer)
                    break;
                const MicroReg dst = ops[0].reg;
                if (!dst.isInt() || isFrameBaseRegister(dst, ranges.conv) || dst == ranges.reach.localBaseReg || ops[2].opBits != MicroOpBits::B64)
                    continue;

                uint32_t restoreBefore = MicroControlFlowGraph::K_NO_INDEX;
                if (!findLatchReloadRestore(ranges, restoreBefore, loop, liveness, loadIndex))
                    continue;

                // The restore must not run repeatedly in an inner cycle.
                // A non-header back edge in this loop leaves that cost unknown.
                for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
                {
                    if (i == loop.header || !loop.inBody[i])
                        continue;
                    if (std::ranges::any_of(cfg.predecessors(i), [&](const uint32_t pred) { return pred >= i && loop.inBody[pred]; }))
                        return false;
                }

                const std::array restore{ops[0], ops[1], ops[2], ops[3]};
                storage.insertDerivedBefore(operands, refs[restoreBefore], MicroInstrOpcode::LoadRegMem, restore);
                storage.erase(refs[loadIndex]);
                context.builder->invalidateControlFlowGraph();
                return true;
            }
        }
        return false;
    }

    // Every predecessor of the return test must carry the same register and
    // frame value. A load or store can seed that equality; an intervening
    // register definition, call, or possibly overlapping write breaks it.
    bool frameHomeAgreesAtReturnTest(const FrameRangeNormalizer& ranges, const MicroPhysLiveness& liveness, const FrameRef& slot, const MicroReg reg, const uint32_t loadIndex, const uint32_t testIndex)
    {
        const auto&               cfg      = ranges.cfg;
        const auto                refs     = cfg.instructionRefs();
        const auto&               operands = *ranges.context.operands;
        const auto&               storage  = *ranges.context.instructions;
        const auto                depth    = ranges.entryStackOffset(loadIndex);
        FlatKeySet                seen;
        SmallVector<uint32_t, 16> pending;
        pending.push_back(testIndex);
        bool reachedLoad = false;
        while (!pending.empty())
        {
            const uint32_t index = pending.back();
            pending.pop_back();
            if (!seen.insert(index))
                continue;
            if (seen.size() > MicroOptimizationLimits::PostRALoopHoist::K_MAX_RETURN_RELOAD_WINDOW || ranges.entryStackOffset(index) != depth)
                return false;

            const MicroInstr*        inst = storage.ptr(refs[index]);
            const MicroInstrOperand* ops  = inst->ops(operands);
            if (ops && inst->op == MicroInstrOpcode::LoadRegMem && ops[0].reg == reg && ops[1].reg == slot.base && ops[2].opBits == MicroOpBits::B64 && ops[3].valueU64 == slot.lo)
            {
                reachedLoad |= index == loadIndex;
                continue;
            }
            if (ops && inst->op == MicroInstrOpcode::LoadMemReg && ops[0].reg == slot.base && ops[1].reg == reg && ops[2].opBits == MicroOpBits::B64 && ops[3].valueU64 == slot.lo)
                continue;

            const auto& useDef   = liveness.useDefs[index];
            const auto& incoming = cfg.predecessors(index);
            if (incoming.empty() || index == cfg.singleEntry() || useDef.isCall || useDef.definesReg(reg) || useDef.definesReg(slot.base) || MicroPassHelpers::isAtomicOrdering(*inst, ops))
                return false;
            if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::WritesMemory))
            {
                FrameRef written;
                if (!frameWriteRange(written, *inst, ops, ranges.conv, ranges.reach.localBaseReg) || written.hi < written.lo || overlaps(slot, written))
                    return false;
            }
            pending.append(incoming.data(), incoming.size());
        }
        return reachedLoad;
    }

    bool sinkReloadToReturnEdge(const NaturalLoop& loop, const FrameRangeNormalizer& ranges, const MicroPhysLiveness& liveness)
    {
        namespace Limits = MicroOptimizationLimits::PostRALoopHoist;
        const auto& cfg  = ranges.cfg;
        if (!cfg.addressTakenLabelIndices().empty() || ranges.context.spillFrameEntryLo >= ranges.context.spillFrameEntryHi)
            return false;

        auto&      storage  = *ranges.context.instructions;
        auto&      operands = *ranges.context.operands;
        const auto refs     = cfg.instructionRefs();
        const auto stack    = ranges.conv.stackPointer;
        for (uint32_t index = loop.bodyBegin; index + 1 < loop.bodyEnd; ++index)
        {
            if (!loop.inBody[index] || !loop.inBody[index + 1])
                continue;
            const MicroInstr*        load = storage.ptr(refs[index]);
            const MicroInstrOperand* ops  = load->op == MicroInstrOpcode::LoadRegMem ? load->ops(operands) : nullptr;
            if (!ops || ops[1].reg != stack || ops[2].opBits != MicroOpBits::B64 || !ops[0].reg.isInt() || isFrameBaseRegister(ops[0].reg, ranges.conv) || ops[0].reg == ranges.reach.localBaseReg)
                continue;

            // Match the dedicated arm's load and jump into a shared test.
            const uint32_t jumpIndex = index + 1;
            const auto&    outgoing  = cfg.successors(jumpIndex);
            const auto*    jump      = storage.ptr(refs[jumpIndex]);
            if (jump->op != MicroInstrOpcode::JumpCond || jump->ops(operands)[0].cpuCond != MicroCond::Unconditional || outgoing.size() != 1)
                continue;

            const uint32_t join = outgoing.front();
            if (cfg.predecessors(join).size() < 2)
                continue;
            uint32_t test = join;
            while (test < loop.bodyEnd && test - join < Limits::K_MAX_RETURN_RELOAD_WINDOW && loop.inBody[test] && storage.ptr(refs[test])->op == MicroInstrOpcode::Label)
                ++test;
            if (test >= loop.bodyEnd || !loop.inBody[test])
                continue;
            const auto testOpcode = storage.ptr(refs[test])->op;
            if (testOpcode != MicroInstrOpcode::CmpRegImm && testOpcode != MicroInstrOpcode::CmpRegReg && testOpcode != MicroInstrOpcode::TestRegImm && testOpcode != MicroInstrOpcode::TestRegReg)
                continue;

            const uint32_t branch   = test + 1;
            const uint32_t retStart = branch + 1;
            if (retStart >= refs.size() || !loop.inBody[branch] || loop.inBody[retStart])
                continue;
            const auto* branchInst = storage.ptr(refs[branch]);
            if (branchInst->op != MicroInstrOpcode::JumpCond || branchInst->ops(operands)[0].cpuCond == MicroCond::Unconditional)
                continue;
            const auto& arms = cfg.successors(branch);
            if (arms.size() != 2 || cfg.predecessors(retStart).size() != 1 || (arms[0] != retStart && arms[1] != retStart))
                continue;
            const uint32_t resume = arms[arms[0] == retStart ? 1 : 0];
            const MicroReg reg    = ops[0].reg;
            const uint64_t bit    = MicroPhysLiveness::maskOf(reg);
            if (!loop.inBody[resume] || !bit || !(liveness.liveIn[retStart] & bit) || (liveness.liveIn[resume] & bit) || liveness.useDefs[test].usesReg(reg) || liveness.useDefs[branch].usesReg(reg))
                continue;

            // The new load is paid only on a straight path ending in return.
            bool returns = false;
            for (uint32_t at = retStart; at < refs.size() && at - retStart < Limits::K_MAX_RETURN_RELOAD_WINDOW; ++at)
            {
                const auto& next = cfg.successors(at);
                if (loop.inBody[at] || liveness.useDefs[at].isCall)
                    break;
                if (storage.ptr(refs[at])->op == MicroInstrOpcode::Ret)
                {
                    returns = true;
                    break;
                }
                if (next.size() != 1 || next.front() != at + 1)
                    break;
            }

            const FrameRef slot{stack, ops[3].valueU64, ops[3].valueU64 + sizeof(uint64_t)};
            if (!returns || !ranges.isPrivateSpill(slot, index) || ranges.entryStackOffset(index) != ranges.entryStackOffset(retStart) ||
                !frameHomeAgreesAtReturnTest(ranges, liveness, slot, reg, index, test))
                continue;

            const std::array reload{ops[0], ops[1], ops[2], ops[3]};
            storage.insertDerivedBefore(operands, refs[retStart], MicroInstrOpcode::LoadRegMem, reload);
            storage.erase(refs[index]);
            ranges.context.builder->invalidateControlFlowGraph();
            return true;
        }
        return false;
    }

    bool hoistRound(MicroPassContext& context, const CallConv& conv, FrameReachability& framePrivacy)
    {
        if (!context.builder->hasLabelReferences())
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
            return false;

        const uint32_t n = cfg.instructionCount();
        if (!n)
            return false;

        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;

        const auto instrRefs = cfg.instructionRefs();

        // Only base-register detection is needed to find a frame reload.
        // Classify escaped objects after one has been found.
        if (!framePrivacy.computed)
            framePrivacy.localBaseReg = findLocalBaseRegister(storage, operands, conv, context.encoder, framePrivacy.localBaseRef);

        bool anyFrameLoad = false;
        for (uint32_t i = 0; i < n && !anyFrameLoad; ++i)
        {
            const MicroInstr* inst = storage.ptr(instrRefs[i]);
            FrameRef          slot;
            if (inst && isFrameLoad(slot, *inst, inst->ops(operands), conv, framePrivacy.localBaseReg))
                anyFrameLoad = true;
        }
        if (!anyFrameLoad)
            return false;

        const auto dom = MicroPassHelpers::computeInstructionDominators(cfg, entry);
        if (framePrivacy.localBaseReg.isValid())
        {
            const uint32_t baseIndex = cfg.indexOf(framePrivacy.localBaseRef);
            for (uint32_t i = 0; i < n; ++i)
            {
                const MicroInstr* inst = storage.ptr(instrRefs[i]);
                if (!inst || inst->op == MicroInstrOpcode::Push || inst->op == MicroInstrOpcode::Pop || dom.dominates(baseIndex, i))
                    continue;
                const auto useDef = inst->collectUseDef(operands, context.encoder);
                if (std::ranges::find(useDef.uses, framePrivacy.localBaseReg) != useDef.uses.end())
                {
                    framePrivacy.localBaseReg = MicroReg::invalid();
                    framePrivacy.localBaseRef = MicroInstrRef::invalid();
                    break;
                }
            }
        }
        auto loopsByHeader = MicroPassHelpers::findNaturalLoops(cfg, dom);
        if (loopsByHeader.empty())
            return false;

        // Physical liveness is only useful for a loop with a clean
        // fall-through preheader. The instruction stream stays unchanged
        // until all candidate loops have been analyzed.
        SmallVector<const NaturalLoop*, 4> loops;
        loops.reserve(loopsByHeader.size());
        for (const auto& loop : loopsByHeader | std::views::values)
        {
            const uint32_t      header            = loop.header;
            const auto&         inBody            = loop.inBody;
            const MicroInstrRef headerRef         = instrRefs[header];
            uint32_t            externalPredCount = 0;
            for (const uint32_t p : cfg.predecessors(header))
            {
                if (p < n && !inBody[p])
                    ++externalPredCount;
            }
            if (externalPredCount != 1)
                continue;

            const MicroInstrRef prevRef = storage.findPreviousInstructionRef(headerRef);
            if (!prevRef.isValid() || !header || instrRefs[header - 1] != prevRef || inBody[header - 1])
                continue;
            const MicroInstr* prevInst = storage.ptr(prevRef);
            if (!prevInst)
                continue;
            const MicroInstrFlags prevFlags = MicroInstr::info(prevInst->op).flags;
            if (prevFlags.has(MicroInstrFlagsE::TerminatorInstruction) &&
                !prevFlags.has(MicroInstrFlagsE::ConditionalJump))
                continue;
            if (prevFlags.has(MicroInstrFlagsE::JumpInstruction) &&
                !prevFlags.has(MicroInstrFlagsE::ConditionalJump))
                continue;
            // A conditional jump directly to the following header can skip
            // instructions inserted before that label on its taken edge.
            if (prevFlags.has(MicroInstrFlagsE::JumpInstruction) && cfg.successors(header - 1).size() == 1)
                continue;
            loops.push_back(&loop);
        }
        if (loops.empty() && context.spillAreaLo >= context.spillAreaHi)
            return false;
        if (!framePrivacy.computed)
            analyzeFrameReachability(framePrivacy, context, storage, operands, conv);
        const FrameReachability& reach        = framePrivacy;
        const bool               framePrivate = reach.wholeFramePrivate;
        // Compare stack and local-base accesses in one coordinate system only
        // where the captured base dominates the access and the SP displacement
        // is known on every path. Otherwise overlaps remains conservative.
        const FrameRangeNormalizer ranges{context, cfg, dom, reach, conv};

        // Hoist rounds run sequentially on a worker. The analysis overwrites
        // the live entries each round, so retain its storage between rounds.
        thread_local MicroPhysLiveness liveness;
        MicroPassHelpers::computePhysicalLiveness(liveness, context);
        if (!liveness.valid)
            return false;

        // Innermost first, so a load leaves the loop it costs most in before the
        // enclosing one is considered.
        std::ranges::sort(loops, [](const NaturalLoop* a, const NaturalLoop* b) { return a->bodySize < b->bodySize; });
        for (const auto* loop : loops)
            if (moveLatchReloadToGuardedPath(*loop, ranges, liveness) || sinkReloadToReturnEdge(*loop, ranges, liveness))
                return true;

        struct Rewrite
        {
            MicroInstrRef ref;
            MicroReg      source;
        };

        struct CachedReload
        {
            MicroInstrRef beforeRef;
            MicroReg      reg;
            MicroReg      base;
            MicroOpBits   bits;
            uint64_t      offset;
        };
        uint64_t unavailableCacheRegs = 0;
        bool     cacheRegsComputed    = false;

        thread_local std::vector<CachedReload>  cachedReloads;
        thread_local std::vector<Hoist>         hoists;
        thread_local std::vector<MicroInstrRef> erasures;
        thread_local std::vector<Rewrite>       rewrites;
        thread_local std::vector<Carried>       carried;
        thread_local std::vector<SunkStore>     sunkStores;
        thread_local FlatKeySet                 claimed;
        cachedReloads.clear();
        hoists.clear();
        erasures.clear();
        rewrites.clear();
        carried.clear();
        sunkStores.clear();
        claimed.clear();
        std::vector<FrameRef>               writes;
        std::optional<std::vector<uint8_t>> stackEscapeReach;
        const auto                          stackEscapedForLoop = [&](const NaturalLoop& loop) {
            if (!reach.spSpaceEscapes)
                return false;
            if (reach.spEscapes.empty())
                return true;
            if (!stackEscapeReach)
                stackEscapeReach = cfg.reachableFrom(reach.spEscapes);
            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
                if (loop.inBody[i] && (*stackEscapeReach)[i])
                    return true;
            return false;
        };

        const uint64_t frameBases = MicroPhysLiveness::maskOf(conv.stackPointer) |
                                    MicroPhysLiveness::maskOf(conv.framePointer) |
                                    MicroPhysLiveness::maskOf(reach.localBaseReg);

        for (const NaturalLoop* loop : loops)
        {
            const uint32_t      header    = loop->header;
            const auto&         inBody    = loop->inBody;
            const MicroInstrRef headerRef = instrRefs[header];

            const uint32_t preheaderIndex = header - 1;

            // Classify the body once: every frame slot it writes, and whether it
            // does anything the slot analysis cannot account for. Count definitions by
            // instruction in two masks, so reload candidates need no body scan.
            bool     bodyOpaque          = false;
            bool     hasUnplaceableWrite = false;
            uint64_t definedRegs         = 0;
            uint64_t usedRegs            = 0;
            uint64_t multiplyDefinedRegs = 0;
            writes.clear();
            for (uint32_t i = loop->bodyBegin; i < loop->bodyEnd && !bodyOpaque; ++i)
            {
                if (!inBody[i])
                    continue;
                const MicroInstr* inst = storage.ptr(instrRefs[i]);
                if (!inst)
                {
                    bodyOpaque = true;
                    break;
                }
                const MicroInstrDef& info = MicroInstr::info(inst->op);
                if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) || liveness.useDefs[i].isCall)
                {
                    bodyOpaque = true;
                    break;
                }
                if (inst->op == MicroInstrOpcode::Push || inst->op == MicroInstrOpcode::Pop)
                {
                    bodyOpaque = true;
                    break;
                }
                // The frame base must mean the same thing on every iteration.
                usedRegs |= liveness.useDefs[i].uses;
                const uint64_t instructionDefs = liveness.useDefs[i].defs;
                if (instructionDefs & frameBases)
                    bodyOpaque = true;
                multiplyDefinedRegs |= definedRegs & instructionDefs;
                definedRegs |= instructionDefs;
                if (bodyOpaque)
                    break;
                if (!info.flags.has(MicroInstrFlagsE::WritesMemory))
                    continue;

                // An indexed write through the local base lands somewhere in
                // the object its displacement names; widen it to that whole
                // object rather than treating it as reaching anywhere.
                if (inst->op == MicroInstrOpcode::LoadAmcMemReg || inst->op == MicroInstrOpcode::LoadAmcMemImm)
                {
                    const MicroInstrOperand* writeOps = inst->ops(operands);
                    FrameRef                 objectRange;
                    if (writeOps && reach.localBaseReg.isValid() && writeOps[0].reg == reach.localBaseReg &&
                        findContainingObject(objectRange, reach, writeOps[0].reg, static_cast<int64_t>(writeOps[6].valueU64)))
                    {
                        writes.push_back(objectRange);
                        continue;
                    }
                }

                FrameRef written;
                if (!frameWriteRange(written, *inst, inst->ops(operands), conv, reach.localBaseReg))
                {
                    // An unplaceable write can reach anything escaped from the frame.
                    // Only slots proven unreachable remain eligible for hoisting.
                    hasUnplaceableWrite = true;
                    continue;
                }
                writes.push_back(ranges.normalize(written, i));
            }
            if (bodyOpaque)
                continue;

            const bool restrictToUnreachable = hasUnplaceableWrite && !framePrivate;

            for (uint32_t i = loop->bodyBegin; i < loop->bodyEnd; ++i)
            {
                if (!inBody[i])
                    continue;
                if (claimed.contains(i))
                    continue;

                const MicroInstr* inst = storage.ptr(instrRefs[i]);
                if (!inst)
                    continue;
                const MicroInstrOperand* ops = inst->ops(operands);
                FrameRef                 slot;
                if (!isFrameLoad(slot, *inst, ops, conv, reach.localBaseReg))
                    continue;

                const MicroReg dst = ops[0].reg;
                if (!dst.isInt() && !dst.isFloat())
                    continue;
                if (isFrameBaseRegister(dst, conv) || (reach.localBaseReg.isValid() && dst == reach.localBaseReg))
                    continue;
                if (restrictToUnreachable && !slotIsUnreachable(reach, slot, conv))
                    continue;

                const FrameRef comparableSlot = ranges.normalize(slot, i);
                bool           aliased        = false;
                for (const FrameRef& written : writes)
                {
                    if (overlaps(comparableSlot, written))
                    {
                        aliased = true;
                        break;
                    }
                }
                if (aliased)
                    continue;

                // Reuse the assigned destination only when it survives the whole
                // loop and is free at the preheader. Otherwise use a separate cache.
                const uint32_t dstBit = MicroPhysLiveness::bitOf(dst);
                SWC_ASSERT(dstBit < MicroPhysLiveness::K_INVALID_BIT);
                MicroReg   cachedReg  = dst;
                const bool needsCache = liveness.isLiveOut(preheaderIndex, dst) || (multiplyDefinedRegs & (1ull << dstBit));
                if (needsCache)
                {
                    // Cache a scalar in the other register bank when an idle
                    // transient register can carry it without an ABI save. A
                    // transfer then replaces each repeated frame read.
                    if (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64)
                        continue;
                    cachedReg = MicroReg::invalid();
                    if (dst.isFloat())
                    {
                        for (const MicroReg reg : conv.intTransientRegs)
                        {
                            const uint32_t bit = MicroPhysLiveness::bitOf(reg);
                            if (bit >= MicroPhysLiveness::K_INVALID_BIT || isFrameBaseRegister(reg, conv) || reg == reach.localBaseReg)
                                continue;
                            const uint64_t mask = 1ull << bit;
                            if (((usedRegs | definedRegs | unavailableCacheRegs) & mask) || liveness.isLiveOut(preheaderIndex, reg))
                                continue;
                            cachedReg = reg;
                            unavailableCacheRegs |= mask;
                            break;
                        }
                    }
                    else if (dst.isInt())
                    {
                        if (!cacheRegsComputed)
                        {
                            for (const auto& useDef : liveness.useDefs)
                            {
                                if (useDef.isCall)
                                    continue;
                                unavailableCacheRegs |= (useDef.uses | useDef.defs) & (~0ull << MicroPhysLiveness::K_FLOAT_BIT_BASE);
                            }
                            cacheRegsComputed = true;
                        }
                        for (const MicroReg reg : conv.floatTransientRegs)
                        {
                            const uint64_t mask = 1ull << MicroPhysLiveness::bitOf(reg);
                            if ((unavailableCacheRegs & mask) || liveness.isLiveOut(preheaderIndex, reg))
                                continue;
                            cachedReg = reg;
                            unavailableCacheRegs |= mask;
                            break;
                        }
                    }
                    if (!cachedReg.isValid())
                        continue;
                    cachedReloads.push_back({headerRef, cachedReg, ops[1].reg, ops[2].opBits, ops[3].valueU64});
                    rewrites.push_back({instrRefs[i], cachedReg});
                }

                // The hoisted register now holds this slot for the whole body:
                // nothing in the body writes the slot, and nothing writes the
                // register. So every other load of the same slot in the body is
                // reading a value already in a register — redundant when it
                // targets that same register, and a register copy rather than a
                // memory access when it targets another one.
                if (!needsCache)
                    hoists.push_back({instrRefs[i], headerRef});
                claimed.insert(i);
                for (uint32_t k = loop->bodyBegin; k < loop->bodyEnd; ++k)
                {
                    if (!inBody[k] || k == i || claimed.contains(k))
                        continue;
                    const MicroInstr* other = storage.ptr(instrRefs[k]);
                    if (!other)
                        continue;
                    const MicroInstrOperand* otherOps = other->ops(operands);
                    FrameRef                 otherSlot;
                    if (!isFrameLoad(otherSlot, *other, otherOps, conv, reach.localBaseReg))
                        continue;
                    otherSlot = ranges.normalize(otherSlot, k);
                    if (otherSlot.base != comparableSlot.base || otherSlot.lo != comparableSlot.lo || otherSlot.hi != comparableSlot.hi)
                        continue;
                    if (otherOps[0].reg == cachedReg)
                    {
                        erasures.push_back(instrRefs[k]);
                    }
                    else
                    {
                        // A copy only replaces the load when both ends live in
                        // the same register class; across classes the move is a
                        // different instruction entirely.
                        if (otherOps[0].reg.isAnyFloat() != dst.isAnyFloat())
                            continue;
                        // Better than a copy: point the readers at the hoisted
                        // register and let the load go. Only worth attempting
                        // when the register is reused right after for something
                        // else, which is the shape that makes the copy pure
                        // overhead — and freeing it is what lets a later pass
                        // keep a loop-carried value there.
                        if (needsCache || !redirectUsesToHoistedRegister(storage, operands, cfg, liveness, inBody, k, cachedReg, context.encoder))
                            rewrites.push_back({instrRefs[k], cachedReg});
                        else
                            erasures.push_back(instrRefs[k]);
                    }
                    claimed.insert(k);
                }
            }

            // Second phase for this loop: a slot the body both reads and writes
            // once, through one register that carries nothing else across the
            // iteration. The allocator gives every non-pinned loop-carried value
            // a memory home and writes it back at each boundary, so an
            // accumulator round-trips through the frame on every iteration; this
            // keeps it in its register for the whole loop and writes it back once
            // on the way out.
            promoteCarriedSlots(storage, operands, cfg, liveness, *loop, headerRef, preheaderIndex, conv, reach, restrictToUnreachable, context, carried, sunkStores);
        }

        if (hoists.empty() && carried.empty() && sunkStores.empty() && cachedReloads.empty())
        {
            // Use the remaining register bank only after ordinary promotion has
            // exhausted its opportunities. Mutate one loop, then refresh liveness.
            SmallVector<const NaturalLoop*, 4> cacheLoops;
            for (const auto& loop : loopsByHeader | std::views::values)
                cacheLoops.push_back(&loop);
            std::ranges::sort(cacheLoops, [](const NaturalLoop* a, const NaturalLoop* b) {
                return a->bodySize != b->bodySize ? a->bodySize < b->bodySize : a->header < b->header;
            });
            std::vector<uint8_t> visited;
            for (const NaturalLoop* loop : cacheLoops)
                if (cachePrivateSpills(context, cfg, liveness, *loop, reach, ranges, stackEscapedForLoop(*loop), visited))
                    return true;
            return false;
        }

        for (const CachedReload& reload : cachedReloads)
        {
            MicroInstrOperand ops[4] = {};
            ops[0].reg               = reload.reg;
            ops[1].reg               = reload.base;
            ops[2].opBits            = reload.bits;
            ops[3].valueU64          = reload.offset;
            storage.insertDerivedBefore(operands, reload.beforeRef, MicroInstrOpcode::LoadRegMem, ops);
        }

        for (const MicroInstrRef ref : erasures)
            storage.erase(ref);

        for (const Rewrite& rewrite : rewrites)
        {
            MicroInstr* inst = storage.ptr(rewrite.ref);
            if (!inst)
                continue;
            MicroInstrOperand* ops = inst->ops(operands);
            if (!ops)
                continue;

            // `mov D, [slot]` becomes `mov D, R`, the register the slot was
            // hoisted into. LoadRegMem is (dst, base, bits, offset) and
            // LoadRegReg is (dst, src, bits), so the base becomes the source
            // and the offset is dropped.
            ops[1].reg        = rewrite.source;
            inst->op          = MicroInstrOpcode::LoadRegReg;
            inst->numOperands = 3;
        }

        for (const Carried& promo : carried)
        {
            // Seed the register before the loop when the preheader has not
            // already left the value in it.
            if (promo.seedBeforeRef.isValid())
            {
                MicroInstrOperand seedOps[4] = {};
                seedOps[0].reg               = promo.reg;
                seedOps[1].reg               = promo.base;
                seedOps[2].opBits            = promo.bits;
                seedOps[3].valueU64          = promo.offset;
                storage.insertDerivedBefore(operands, promo.seedBeforeRef, MicroInstrOpcode::LoadRegMem, std::span(seedOps, 4));
            }

            // Write it back once, at the start of the block every exit reaches.

            MicroInstrOperand backOps[4] = {};
            backOps[0].reg               = promo.base;
            backOps[1].reg               = promo.reg;
            backOps[2].opBits            = promo.bits;
            backOps[3].valueU64          = promo.offset;
            storage.insertDerivedBefore(operands, promo.writeBackBefore, MicroInstrOpcode::LoadMemReg, std::span(backOps, 4));

            storage.erase(promo.loadRef);
            storage.erase(promo.storeRef);
        }

        for (const SunkStore& store : sunkStores)
        {
            MicroInstrOperand ops[4] = {};
            ops[0].reg               = store.base;
            ops[1].reg               = store.source;
            ops[2].opBits            = store.bits;
            ops[3].valueU64          = store.offset;
            storage.insertDerivedBefore(operands, store.writeBackBefore, MicroInstrOpcode::LoadMemReg, std::span(ops, 4));
            storage.erase(store.storeRef);
        }

        for (const Hoist& hoist : hoists)
        {
            const MicroInstr* inst = storage.ptr(hoist.ref);
            if (!inst)
                continue;
            const MicroInstrOperand* ops = inst->ops(operands);
            if (!ops)
                continue;

            MicroInstrOperand copied[4] = {};
            const uint8_t     numOps    = inst->numOperands;
            SWC_ASSERT(numOps <= 4);
            for (uint8_t k = 0; k < numOps; ++k)
                copied[k] = ops[k];

            storage.insertDerivedBefore(operands, hoist.beforeRef, MicroInstrOpcode::LoadRegMem, std::span(copied, numOps));
            storage.erase(hoist.ref);
        }

        context.builder->invalidateControlFlowGraph();
        return true;
    }

    // A guard comparing a position with a saved start can subtract the
    // start immediately on the no-refill edge. The refill edge recovers the
    // original dword and flags, then reads the same frame slot after any writes.
    bool reuseGuardedDwordSubtract(MicroPassContext& context, const CallConv& conv)
    {
        using namespace MicroOptimizationLimits::PostRALoopHoist;

        if (!context.builder->hasLabelReferences())
            return false;

        auto&      storage         = *context.instructions;
        auto&      operands        = *context.operands;
        const auto isFrameSubtract = [&](const MicroInstr& inst) {
            if (inst.op != MicroInstrOpcode::OpBinaryRegMem)
                return false;
            const auto* ops = inst.ops(operands);
            return ops[1].reg == conv.stackPointer && ops[2].opBits == MicroOpBits::B32 && ops[3].microOp == MicroOp::Subtract;
        };
        if (!std::ranges::any_of(storage.view(), isFrameSubtract))
            return false;

        const auto& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness() || !cfg.addressTakenLabelIndices().empty())
            return false;
        const auto refs              = cfg.instructionRefs();
        const auto comesFromPrevious = [&](uint32_t index) {
            const auto& preds = cfg.predecessors(index);
            return preds.size() == 1 && preds.front() == index - 1;
        };
        const auto&               relocations = context.builder->codeRelocations();
        std::optional<FlatKeySet> relocatedRefs;
        bool                      changed = false;
        for (uint32_t index = 3; index + 1 < refs.size(); ++index)
        {
            const auto* jump = storage.ptr(refs[index]);
            if (jump->op != MicroInstrOpcode::JumpCond)
                continue;
            const auto* branch = jump->ops(operands);
            if (branch[0].cpuCond != MicroCond::AboveOrEqual)
                continue;
            const uint32_t join = cfg.indexOfLabel(branch[2].valueU64);
            if (join == MicroControlFlowGraph::K_NO_INDEX || join <= index + 1 || join - index > K_MAX_GUARDED_DWORD_REFILL_LENGTH || join + 1 >= refs.size())
                continue;
            const auto& entries = cfg.predecessors(join);
            if (entries.size() != 2 || std::ranges::find(entries, index) == entries.end() || std::ranges::find(entries, join - 1) == entries.end() || !comesFromPrevious(join + 1))
                continue;
            const auto* second = storage.ptr(refs[join + 1]);
            if (!isFrameSubtract(*second))
                continue;
            const auto*    finalOps = second->ops(operands);
            const MicroReg position = finalOps[0].reg;
            const auto*    load     = storage.ptr(refs[index - 2]);
            const auto*    compare  = storage.ptr(refs[index - 1]);
            const auto*    before   = storage.ptr(refs[index - 3]);
            if (load->op != MicroInstrOpcode::LoadRegMem || compare->op != MicroInstrOpcode::CmpRegReg || before->op != MicroInstrOpcode::OpBinaryRegReg ||
                !comesFromPrevious(index) || !comesFromPrevious(index - 1) || !comesFromPrevious(index - 2))
                continue;
            const auto* loadOps = load->ops(operands);
            const auto* cmpOps  = compare->ops(operands);
            const auto* prevOps = before->ops(operands);
            const auto  start   = loadOps[0].reg;
            if (!position.isInt() || !start.isInt() || position == start || isFrameBaseRegister(position, conv) || isFrameBaseRegister(start, conv) ||
                loadOps[1].reg != conv.stackPointer || loadOps[2].opBits != MicroOpBits::B32 || loadOps[3].valueU64 != finalOps[4].valueU64 ||
                cmpOps[0].reg != position || cmpOps[1].reg != start || cmpOps[2].opBits != MicroOpBits::B32 ||
                prevOps[0].reg != position || prevOps[2].opBits != MicroOpBits::B32 || prevOps[3].microOp != MicroOp::Subtract)
                continue;

            const uint64_t slotOffset = finalOps[4].valueU64;
            bool           linear     = true;
            bool           refills    = false;
            for (uint32_t cold = index + 1; cold < join; ++cold)
            {
                const auto& next      = cfg.successors(cold);
                const auto& inst      = *storage.ptr(refs[cold]);
                const auto  instFlags = MicroInstr::info(inst.op).flags;
                // An explicit jump to the next label would skip the relocated read.
                if (!comesFromPrevious(cold) || next.size() != 1 || next.front() != cold + 1 ||
                    instFlags.has(MicroInstrFlagsE::JumpInstruction) || instFlags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    MicroPassHelpers::regTouch(inst, operands, conv.stackPointer, context.encoder).def)
                {
                    linear = false;
                    break;
                }
                if (inst.op == MicroInstrOpcode::LoadMemReg)
                {
                    const auto* ops = inst.ops(operands);
                    refills |= ops[0].reg == conv.stackPointer && ops[2].opBits == MicroOpBits::B32 && ops[3].valueU64 == slotOffset;
                }
            }
            if (!linear || !refills)
                continue;

            if (!relocations.empty())
            {
                if (!relocatedRefs)
                {
                    relocatedRefs.emplace();
                    relocatedRefs->reserve(relocations.size());
                    for (const MicroRelocation& relocation : relocations)
                    {
                        if (relocation.instructionRef.isValid())
                            relocatedRefs->insert(relocation.instructionRef.get());
                    }
                }
                if (relocatedRefs->contains(refs[index - 1].get()) ||
                    relocatedRefs->contains(refs[index - 2].get()) ||
                    relocatedRefs->contains(refs[join + 1].get()))
                    continue;
            }

            // Both reads see the same slot along the taken edge because the
            // only intervening operations are the compare and the branch.

            const std::array  finalRead{finalOps[0], finalOps[1], finalOps[2], finalOps[3], finalOps[4]};
            MicroInstrOperand subtract[4] = {cmpOps[0], cmpOps[1], cmpOps[2], {}};
            subtract[3].microOp           = MicroOp::Subtract;
            // The preceding dword subtraction zero-extended position, so
            // the dword LEA also restores the same full register on refill.
            MicroInstrOperand recover[8] = {};
            recover[0].reg               = position;
            recover[1].reg               = position;
            recover[2].reg               = start;
            recover[3].opBits            = MicroOpBits::B32;
            recover[4].opBits            = MicroOpBits::B64;
            recover[5].valueU64          = 1;
            MicroInstr recovery;
            recovery.op          = MicroInstrOpcode::LoadAddrAmcRegMem;
            recovery.numOperands = 8;
            if (MicroPassHelpers::violatesEncoderConformance(context, recovery, recover))
                continue;

            storage.insertDerivedBefore(operands, refs[index - 1], MicroInstrOpcode::OpBinaryRegReg, subtract);
            storage.insertDerivedBefore(operands, refs[index + 1], MicroInstrOpcode::LoadAddrAmcRegMem, recover);
            storage.insertDerivedBefore(operands, refs[join], MicroInstrOpcode::OpBinaryRegMem, finalRead);
            storage.erase(refs[index - 1]);
            storage.erase(refs[join + 1]);
            // Resume past the erased read and the next guard's three-instruction lookback.
            index   = join + 4;
            changed = true;
        }
        if (changed)
            context.builder->invalidateControlFlowGraph();
        return changed;
    }

    // A folded memory operand can keep an invariant scalar in memory even
    // when a saved persistent register is idle throughout the loop. Reuse
    // that register at an identical entry read, replacing rather than adding
    // the entry memory access. The loop may call a read-only function, but no
    // instruction in it may write memory or redefine the address base.
    bool hoistFoldedBitwiseOperand(MicroPassContext& context, const CallConv& conv)
    {
        if (!context.builder->hasLabelReferences())
            return false;

        MicroStorage&        storage                 = *context.instructions;
        MicroOperandStorage& operands                = *context.operands;
        bool                 hasFoldedBitwiseOperand = false;
        for (const MicroInstr& inst : storage.view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops && (ops[3].microOp == MicroOp::And || ops[3].microOp == MicroOp::Or || ops[3].microOp == MicroOp::Xor) &&
                (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64) && ops[1].reg.isInt())
            {
                hasFoldedBitwiseOperand = true;
                break;
            }
        }
        if (!hasFoldedBitwiseOperand)
            return false;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
            return false;
        const uint32_t n     = cfg.instructionCount();
        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;
        const auto dom           = MicroPassHelpers::computeInstructionDominators(cfg, entry);
        const auto loopsByHeader = MicroPassHelpers::findNaturalLoops(cfg, dom);
        if (loopsByHeader.empty())
            return false;

        MicroPhysLiveness liveness;
        MicroPassHelpers::computePhysicalLiveness(liveness, context);
        if (!liveness.valid)
            return false;
        const auto refs = cfg.instructionRefs();

        const auto savedRegs = savedIntegerRegisters(context, conv);
        if (savedRegs.empty())
            return false;

        const auto readOnlyCallRefs = MicroPassHelpers::collectReadOnlyCallRefs(*context.builder);
        FlatKeySet relocatedRefs;
        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.instructionRef.isValid())
                relocatedRefs.insert(relocation.instructionRef.get());
        }

        for (const auto& loop : loopsByHeader | std::views::values)
        {
            const uint32_t header = loop.header;
            if (!header || loop.inBody[header - 1])
                continue;
            uint32_t externalPredCount    = 0;
            bool     hasOtherExternalPred = false;
            for (const uint32_t pred : cfg.predecessors(header))
            {
                if (pred < n && !loop.inBody[pred])
                {
                    ++externalPredCount;
                    if (pred != header - 1)
                        hasOtherExternalPred = true;
                }
            }
            if (externalPredCount != 1 || hasOtherExternalPred)
                continue;

            for (uint32_t i = header; i < loop.bodyEnd; ++i)
            {
                if (!loop.inBody[i])
                    continue;
                const MicroInstr*        inst = storage.ptr(refs[i]);
                const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
                if (!ops || inst->op != MicroInstrOpcode::OpBinaryRegMem ||
                    relocatedRefs.contains(refs[i].get()) ||
                    (ops[3].microOp != MicroOp::And && ops[3].microOp != MicroOp::Or && ops[3].microOp != MicroOp::Xor) ||
                    (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
                    !ops[1].reg.isInt())
                    continue;

                const MicroReg base           = ops[1].reg;
                const uint64_t offset         = ops[4].valueU64;
                uint32_t       entryReadIndex = n;
                for (uint32_t j = header; j > 0 && header - j < MicroOptimizationLimits::PostRALoopHoist::K_MAX_ENTRY_READ_LOOKBACK;)
                {
                    --j;
                    const MicroInstr* prior = storage.ptr(refs[j]);
                    if (!prior)
                        break;
                    const MicroInstrFlags flags = MicroInstr::info(prior->op).flags;
                    if (prior->op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                        flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                        flags.has(MicroInstrFlagsE::WritesMemory))
                        break;
                    if (liveness.useDefs[j].definesReg(base))
                        break;
                    const MicroInstrOperand* priorOps = prior->ops(operands);
                    if (prior->op == MicroInstrOpcode::OpBinaryRegMem && priorOps && !relocatedRefs.contains(refs[j].get()) && priorOps[1].reg == base &&
                        priorOps[2].opBits == ops[2].opBits && priorOps[4].valueU64 == offset &&
                        (priorOps[3].microOp == MicroOp::And || priorOps[3].microOp == MicroOp::Or || priorOps[3].microOp == MicroOp::Xor))
                    {
                        entryReadIndex = j;
                        break;
                    }
                }
                if (!entryReadIndex || entryReadIndex == n)
                    continue;

                bool stable = true;
                for (uint32_t j = loop.bodyBegin; j < loop.bodyEnd && stable; ++j)
                {
                    if (!loop.inBody[j])
                        continue;
                    const MicroInstr* bodyInst = storage.ptr(refs[j]);
                    if (!bodyInst)
                    {
                        stable = false;
                        break;
                    }
                    const MicroInstrFlags flags = MicroInstr::info(bodyInst->op).flags;
                    if (flags.has(MicroInstrFlagsE::IsCallInstruction))
                    {
                        if ((bodyInst->op != MicroInstrOpcode::CallLocal && bodyInst->op != MicroInstrOpcode::CallExtern) ||
                            !readOnlyCallRefs.contains(refs[j].get()))
                            stable = false;
                    }
                    else if (flags.has(MicroInstrFlagsE::WritesMemory) || bodyInst->op == MicroInstrOpcode::Push || bodyInst->op == MicroInstrOpcode::Pop)
                        stable = false;
                    if (liveness.useDefs[j].definesReg(base))
                        stable = false;
                }
                if (!stable)
                    continue;

                for (auto it = savedRegs.rbegin(); it != savedRegs.rend(); ++it)
                {
                    const MicroReg scratch = *it;
                    if (scratch == base || scratch == ops[0].reg || liveness.isLiveOut(entryReadIndex - 1, scratch))
                        continue;
                    bool unused = true;
                    for (uint32_t j = entryReadIndex; j < header && unused; ++j)
                    {
                        const auto& useDef = liveness.useDefs[j];
                        unused             = !useDef.usesReg(scratch) && !useDef.definesReg(scratch);
                    }
                    for (uint32_t j = loop.bodyBegin; j < loop.bodyEnd && unused; ++j)
                    {
                        if (!loop.inBody[j])
                            continue;
                        const auto& useDef = liveness.useDefs[j];
                        unused             = !useDef.usesReg(scratch) && !useDef.definesReg(scratch);
                    }
                    if (!unused)
                        continue;

                    SmallVector<MicroInstrRef, 4> foldedRefs;
                    bool                          hasRelocatedUse = false;
                    for (uint32_t j = loop.bodyBegin; j < loop.bodyEnd; ++j)
                    {
                        if (!loop.inBody[j])
                            continue;
                        const MicroInstr*        other    = storage.ptr(refs[j]);
                        const MicroInstrOperand* otherOps = other ? other->ops(operands) : nullptr;
                        if (otherOps && other->op == MicroInstrOpcode::OpBinaryRegMem && otherOps[1].reg == base &&
                            otherOps[2].opBits == ops[2].opBits && otherOps[4].valueU64 == offset &&
                            (otherOps[3].microOp == MicroOp::And || otherOps[3].microOp == MicroOp::Or || otherOps[3].microOp == MicroOp::Xor))
                        {
                            if (relocatedRefs.contains(refs[j].get()))
                            {
                                hasRelocatedUse = true;
                                break;
                            }
                            foldedRefs.push_back(refs[j]);
                        }
                    }
                    if (hasRelocatedUse)
                        continue;

                    MicroInstrOperand loadOps[4] = {};
                    loadOps[0].reg               = scratch;
                    loadOps[1].reg               = base;
                    loadOps[2].opBits            = ops[2].opBits;
                    loadOps[3].valueU64          = offset;
                    storage.insertDerivedBefore(operands, refs[entryReadIndex], MicroInstrOpcode::LoadRegMem, loadOps);
                    foldedRefs.push_back(refs[entryReadIndex]);
                    for (const MicroInstrRef foldedRef : foldedRefs)
                    {
                        MicroInstr*        folded    = storage.ptr(foldedRef);
                        MicroInstrOperand* foldedOps = folded->ops(operands);
                        foldedOps[1].reg             = scratch;
                        folded->op                   = MicroInstrOpcode::OpBinaryRegReg;
                        folded->numOperands          = 4;
                    }
                    context.builder->invalidateControlFlowGraph();
                    return true;
                }
            }
        }
        return false;
    }

    // The value an integer register holds after a constant load, or nothing when
    // the load is not a plain 32- or 64-bit integer materialization.
    std::optional<uint64_t> loadedRegisterConstant(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::LoadRegImm || !ops || !ops[0].reg.isInt() || ops[2].hasWideImmediateValue())
            return std::nullopt;
        if (ops[1].opBits == MicroOpBits::B64)
            return ops[2].valueU64;
        if (ops[1].opBits == MicroOpBits::B32)
            return ops[2].valueU64 & 0xFFFFFFFFull;
        return std::nullopt;
    }

    // The readers of one constant load, when every one of them can read 'held'
    // instead and the load's destination carries nothing else to them. The walk
    // follows the straight line after the load until the destination is dead or
    // redefined; a join, a read-modify-write, a call reading it, or a jump that
    // carries it elsewhere stops the proof. A reader that also writes the
    // destination through a separate operand, as a three-operand shift does,
    // reads the held register and ends the stretch.
    bool collectConstantReaders(SmallVector<uint32_t, 4>&    out,
                                const MicroStorage&          storage,
                                const MicroOperandStorage&   operands,
                                const MicroControlFlowGraph& cfg,
                                const MicroPhysLiveness&     liveness,
                                const uint32_t               loadIndex,
                                const MicroReg               dead,
                                const MicroReg               held,
                                const Encoder*               encoder)
    {
        out.clear();
        const auto     refs     = cfg.instructionRefs();
        const uint32_t n        = cfg.instructionCount();
        const uint64_t deadMask = MicroPhysLiveness::maskOf(dead);
        if (!deadMask)
            return false;

        for (uint32_t k = loadIndex + 1;; ++k)
        {
            if (k >= n)
                return false;
            if (!(liveness.liveIn[k] & deadMask))
                return true;
            const MicroInstr* inst = storage.ptr(refs[k]);
            if (!inst || inst->op == MicroInstrOpcode::Label)
                return false;

            const auto&          useDef = liveness.useDefs[k];
            const MicroInstrDef& info   = MicroInstr::info(inst->op);
            const bool           uses   = useDef.usesReg(dead);
            const bool           defs   = useDef.definesReg(dead);
            if (uses && (useDef.isCall || info.flags.has(MicroInstrFlagsE::IsCallInstruction)))
                return false;
            if (defs && !uses)
                return true;

            if (uses)
            {
                // The reader names the destination as an explicit operand, and
                // stays encodable once it names the held register instead.
                const MicroInstrOperand* ops = inst->ops(operands);
                if (!ops || inst->numOperands > 8)
                    return false;
                MicroInstrOperand probe[8] = {};
                for (uint8_t o = 0; o < inst->numOperands; ++o)
                    probe[o] = ops[o];
                const auto modes    = info.resolvedRegModes(ops);
                bool       replaced = false;
                for (size_t o = 0; o < modes.size() && o < inst->numOperands; ++o)
                {
                    if (modes[o] != MicroInstrRegMode::Use && modes[o] != MicroInstrRegMode::UseDef)
                        continue;
                    if (!probe[o].reg.isValid() || probe[o].reg.isNoBase() || probe[o].reg != dead)
                        continue;
                    if (modes[o] == MicroInstrRegMode::UseDef)
                        return false;
                    probe[o].reg = held;
                    replaced     = true;
                }
                if (!replaced)
                    return false;

                MicroInstr probeInst;
                probeInst.op          = inst->op;
                probeInst.numOperands = inst->numOperands;
                if (encoder)
                {
                    MicroConformanceIssue issue;
                    if (encoder->queryConformanceIssue(issue, probeInst, probe))
                        return false;
                }

                // An implicit read of the destination would survive the rewrite.
                MicroOperandStorage probeOperands;
                probeInst.opsRef = probeOperands.append(std::span<const MicroInstrOperand>(probe, inst->numOperands));
                if (MicroPassHelpers::regTouch(probeInst, probeOperands, dead, encoder).use)
                    return false;
                out.push_back(k);
                if (defs)
                    return true;
            }

            if (info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
            {
                // Only the fall-through may still read the destination.
                if (!info.flags.has(MicroInstrFlagsE::ConditionalJump))
                    return !(liveness.liveOut[k] & deadMask);
                for (const uint32_t succ : cfg.successors(k))
                {
                    if (succ != k + 1 && (succ >= n || (liveness.liveIn[succ] & deadMask)))
                        return false;
                }
            }
        }
    }

    // A constant the register allocator materializes inside a loop is loaded
    // again on every trip: a 64-bit multiplier costs a ten-byte `movabs` at each
    // reader, and a BMI2 shift count a `mov`. Value numbering and LICM run before
    // legalization creates these loads, so they cannot share or hoist them.
    // After allocation, an integer register that the loop never touches and that
    // is dead at its entry can carry the value instead: the load moves before the
    // header once, and the readers in the body name that register. Only registers
    // already free are taken - a transient one, or a persistent one the prologue
    // saves - so the rewrite adds no spill, no save and no pressure the allocator
    // had to fit.
    bool hoistLoopConstants(MicroPassContext& context, const CallConv& conv)
    {
        if (!context.builder->hasLabelReferences())
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        bool anyConstant = false;
        for (const MicroInstr& inst : storage.view())
        {
            if (loadedRegisterConstant(inst, inst.ops(operands)).value_or(0) != 0)
            {
                anyConstant = true;
                break;
            }
        }
        if (!anyConstant)
            return false;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
            return false;
        const uint32_t n     = cfg.instructionCount();
        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (!n || entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;
        const auto dom           = MicroPassHelpers::computeInstructionDominators(cfg, entry);
        const auto loopsByHeader = MicroPassHelpers::findNaturalLoops(cfg, dom);
        if (loopsByHeader.empty())
            return false;

        MicroPhysLiveness liveness;
        MicroPassHelpers::computePhysicalLiveness(liveness, context);
        if (!liveness.valid)
            return false;
        const auto refs = cfg.instructionRefs();

        // Registers the rewrite may take, transient ones first: they need no save.
        SmallVector<MicroReg, 16> pool;
        const auto                addToPool = [&](const MicroReg reg) {
            if (!isFrameBaseRegister(reg, conv) && reg != context.debugStackBasePhysReg && MicroPhysLiveness::maskOf(reg))
                pool.push_back(reg);
        };
        for (const MicroReg reg : conv.intTransientRegs)
            addToPool(reg);
        for (const MicroReg reg : savedIntegerRegisters(context, conv))
            addToPool(reg);
        if (pool.empty())
            return false;

        FlatKeySet relocatedRefs;
        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.instructionRef.isValid())
                relocatedRefs.insert(relocation.instructionRef.get());
        }

        // Outermost first: a register free across a whole nest takes the
        // constant out of every level at once.
        SmallVector<const NaturalLoop*, 4> loops;
        for (const auto& loop : loopsByHeader | std::views::values)
            loops.push_back(&loop);
        std::ranges::sort(loops, [](const NaturalLoop* a, const NaturalLoop* b) {
            return a->bodySize != b->bodySize ? a->bodySize > b->bodySize : a->header < b->header;
        });

        for (const NaturalLoop* loopPtr : loops)
        {
            const NaturalLoop& loop   = *loopPtr;
            const uint32_t     header = loop.header;
            if (!header || loop.inBody[header - 1])
                continue;

            // One preheader that falls into the header: what is inserted before
            // the header label runs once on entry and never on a back edge.
            uint32_t externalPredCount    = 0;
            bool     hasOtherExternalPred = false;
            for (const uint32_t pred : cfg.predecessors(header))
            {
                if (pred < n && !loop.inBody[pred])
                {
                    ++externalPredCount;
                    if (pred != header - 1)
                        hasOtherExternalPred = true;
                }
            }
            if (externalPredCount != 1 || hasOtherExternalPred)
                continue;
            const MicroInstr* prevInst = storage.ptr(refs[header - 1]);
            if (!prevInst)
                continue;
            const MicroInstrFlags prevFlags = MicroInstr::info(prevInst->op).flags;
            if ((prevFlags.has(MicroInstrFlagsE::JumpInstruction) || prevFlags.has(MicroInstrFlagsE::TerminatorInstruction)) &&
                (!prevFlags.has(MicroInstrFlagsE::ConditionalJump) || cfg.successors(header - 1).size() != 2))
                continue;

            // Registers the loop leaves alone and that hold nothing on entry.
            uint64_t touched = liveness.liveIn[header];
            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
            {
                if (loop.inBody[i])
                    touched |= liveness.useDefs[i].uses | liveness.useDefs[i].defs;
            }

            struct Group
            {
                uint64_t                 value = 0;
                SmallVector<uint32_t, 4> loads;
            };
            SmallVector<Group, 4> groups;
            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
            {
                if (!loop.inBody[i] || relocatedRefs.contains(refs[i].get()))
                    continue;
                const MicroInstr* inst = storage.ptr(refs[i]);
                if (!inst)
                    continue;
                const auto value = loadedRegisterConstant(*inst, inst->ops(operands));
                // Zero is an idiom the encoder emits for free.
                if (!value || !*value)
                    continue;
                auto it = std::ranges::find_if(groups, [&](const Group& g) { return g.value == *value; });
                if (it == groups.end())
                {
                    groups.push_back({.value = *value});
                    it = groups.end() - 1;
                }
                it->loads.push_back(i);
            }

            bool changed = false;
            for (const Group& group : groups)
            {
                MicroReg held = MicroReg::invalid();
                for (const MicroReg reg : pool)
                {
                    if (!(touched & MicroPhysLiveness::maskOf(reg)))
                    {
                        held = reg;
                        break;
                    }
                }
                if (!held.isValid())
                    break;

                struct Redirect
                {
                    uint32_t                 load = 0;
                    SmallVector<uint32_t, 4> readers;
                };
                SmallVector<Redirect, 4> redirects;
                for (const uint32_t load : group.loads)
                {
                    const MicroReg dead = storage.ptr(refs[load])->ops(operands)[0].reg;
                    Redirect       redirect{.load = load};
                    if (collectConstantReaders(redirect.readers, storage, operands, cfg, liveness, load, dead, held, context.encoder))
                        redirects.push_back(std::move(redirect));
                }
                if (redirects.empty())
                    continue;

                MicroInstrOperand loadOps[3] = {};
                loadOps[0].reg               = held;
                loadOps[1].opBits            = group.value > 0xFFFFFFFFull ? MicroOpBits::B64 : MicroOpBits::B32;
                loadOps[2].setImmediateValue(ApInt(group.value, 64));
                storage.insertDerivedBefore(operands, refs[header], MicroInstrOpcode::LoadRegImm, loadOps);

                for (const Redirect& redirect : redirects)
                {
                    const MicroReg dead = storage.ptr(refs[redirect.load])->ops(operands)[0].reg;
                    for (const uint32_t reader : redirect.readers)
                    {
                        const MicroInstr*  inst  = storage.ptr(refs[reader]);
                        MicroInstrOperand* ops   = inst->ops(operands);
                        const auto         modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
                        for (size_t o = 0; o < modes.size() && o < inst->numOperands; ++o)
                        {
                            if (modes[o] == MicroInstrRegMode::Use && ops[o].reg.isValid() && !ops[o].reg.isNoBase() && ops[o].reg == dead)
                                ops[o].reg = held;
                        }
                    }
                    storage.erase(refs[redirect.load]);
                }

                touched |= MicroPhysLiveness::maskOf(held);
                changed = true;
            }

            if (changed)
            {
                context.builder->invalidateControlFlowGraph();
                return true;
            }
        }
        return false;
    }

    // A constant load whose value another register still holds - the one a
    // loop constant moved to, or an earlier load of the same value - reads that
    // register instead, and a load into a register that already holds its value
    // goes. The registers that hold each repeated value on every path come from
    // a forward must-analysis; nothing is allocated, so nothing can spill.
    bool forwardHeldConstants(MicroPassContext& context)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        // The values loaded more than once, the analysis tracks only these.
        SmallVector<std::pair<uint64_t, uint32_t>, 16> counts;
        for (const MicroInstr& inst : storage.view())
        {
            const auto value = loadedRegisterConstant(inst, inst.ops(operands));
            if (!value || !*value)
                continue;
            auto it = std::ranges::find_if(counts, [&](const auto& entry) { return entry.first == *value; });
            if (it != counts.end())
                ++it->second;
            else if (counts.size() < 64)
                counts.push_back({*value, 1});
        }
        SmallVector<uint64_t, 16> values;
        for (const auto& [value, count] : counts)
        {
            if (count > 1 && values.size() < MicroOptimizationLimits::PostRALoopHoist::K_MAX_HELD_CONSTANTS)
                values.push_back(value);
        }
        if (values.empty())
            return false;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
            return false;
        const uint32_t n     = cfg.instructionCount();
        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (!n || entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;

        MicroPhysLiveness liveness;
        MicroPassHelpers::computePhysicalLiveness(liveness, context);
        if (!liveness.valid)
            return false;
        const auto refs = cfg.instructionRefs();

        FlatKeySet relocatedRefs;
        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.instructionRef.isValid())
                relocatedRefs.insert(relocation.instructionRef.get());
        }

        // Per instruction, which value it loads into which register.
        const uint32_t        numValues = static_cast<uint32_t>(values.size());
        std::vector<uint8_t>  loadedValue(n, UINT8_MAX);
        std::vector<uint32_t> loadedMask(n, 0);
        for (uint32_t i = 0; i < n; ++i)
        {
            const MicroInstr* inst = storage.ptr(refs[i]);
            if (!inst || relocatedRefs.contains(refs[i].get()))
                continue;
            const MicroInstrOperand* ops   = inst->ops(operands);
            const auto               value = loadedRegisterConstant(*inst, ops);
            if (!value)
                continue;
            const auto it = std::ranges::find(values, *value);
            if (it == values.end())
                continue;
            loadedValue[i] = static_cast<uint8_t>(it - values.begin());
            loadedMask[i]  = static_cast<uint32_t>(MicroPhysLiveness::maskOf(ops[0].reg));
        }

        // Must-analysis: the registers holding each value at the entry of each
        // instruction. Unreached instructions keep the optimistic start.
        constexpr uint32_t    K_ALL = UINT32_MAX;
        std::vector<uint32_t> held(static_cast<size_t>(n) * numValues, K_ALL);
        const auto            transfer = [&](const uint32_t i, const uint32_t v, const uint32_t in) {
            const uint32_t killed = static_cast<uint32_t>(liveness.useDefs[i].defs);
            return (in & ~killed) | (loadedValue[i] == v ? loadedMask[i] : 0);
        };
        std::vector<uint32_t> worklist;
        std::vector<uint8_t>  queued(n, 1);
        worklist.reserve(n);
        for (uint32_t i = n; i > 0; --i)
            worklist.push_back(i - 1);
        while (!worklist.empty())
        {
            const uint32_t i = worklist.back();
            worklist.pop_back();
            queued[i]    = 0;
            bool changed = false;
            for (uint32_t v = 0; v < numValues; ++v)
            {
                uint32_t in = i == entry ? 0 : K_ALL;
                for (const uint32_t pred : cfg.predecessors(i))
                {
                    if (pred < n)
                        in &= transfer(pred, v, held[static_cast<size_t>(pred) * numValues + v]);
                }
                uint32_t& slot = held[static_cast<size_t>(i) * numValues + v];
                if (slot != in)
                {
                    slot    = in;
                    changed = true;
                }
            }
            if (!changed)
                continue;
            for (const uint32_t succ : cfg.successors(i))
            {
                if (succ < n && !queued[succ])
                {
                    queued[succ] = 1;
                    worklist.push_back(succ);
                }
            }
        }

        // A load into a register that already holds its value changes no
        // register state, so every such load can go at once. A redirected load
        // does change state: its destination stops holding the value, and that
        // can void a decision taken anywhere the load reaches, earlier ones
        // included through a back edge. Erasing a redundant load at a loop's
        // head because the end of the body reloads the register, while the
        // reload is redirected to another register, left the head reading a
        // value the body had overwritten. So a round with redundant loads only
        // erases them; redirects wait for a round whose analysis sees that.
        SmallVector<MicroInstrRef, 16> erasures;
        for (uint32_t i = 0; i < n; ++i)
        {
            const uint32_t v = loadedValue[i];
            if (v != UINT8_MAX && (held[static_cast<size_t>(i) * numValues + v] & loadedMask[i]))
                erasures.push_back(refs[i]);
        }

        // Within a round of redirects, one may neither read a register another
        // stops writing, nor stop writing a register another reads, whichever
        // comes first in the stream.
        std::vector<uint32_t>          stale(numValues, 0);
        std::vector<uint32_t>          taken(numValues, 0);
        SmallVector<MicroInstrRef, 16> redirected;
        SmallVector<uint32_t, 4>       readers;
        for (uint32_t i = 0; i < n && erasures.empty(); ++i)
        {
            const uint32_t v = loadedValue[i];
            if (v == UINT8_MAX)
                continue;
            const uint32_t holding = held[static_cast<size_t>(i) * numValues + v] & ~stale[v];
            if (!holding || (loadedMask[i] & taken[v]))
                continue;

            const MicroReg dead = storage.ptr(refs[i])->ops(operands)[0].reg;
            const MicroReg reg  = MicroReg::intReg(static_cast<uint32_t>(std::countr_zero(holding)));
            if (!collectConstantReaders(readers, storage, operands, cfg, liveness, i, dead, reg, context.encoder))
                continue;
            const uint32_t regMask = static_cast<uint32_t>(MicroPhysLiveness::maskOf(reg));
            if (!std::ranges::all_of(readers, [&](const uint32_t reader) { return (held[static_cast<size_t>(reader) * numValues + v] & regMask) != 0; }))
                continue;

            for (const uint32_t reader : readers)
            {
                const MicroInstr*  inst  = storage.ptr(refs[reader]);
                MicroInstrOperand* ops   = inst->ops(operands);
                const auto         modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
                for (size_t o = 0; o < modes.size() && o < inst->numOperands; ++o)
                {
                    if (modes[o] == MicroInstrRegMode::Use && ops[o].reg.isValid() && !ops[o].reg.isNoBase() && ops[o].reg == dead)
                        ops[o].reg = reg;
                }
            }
            stale[v] |= loadedMask[i];
            taken[v] |= regMask;
            redirected.push_back(refs[i]);
        }

        if (erasures.empty() && redirected.empty())
            return false;
        for (const MicroInstrRef ref : erasures)
            storage.erase(ref);
        for (const MicroInstrRef ref : redirected)
            storage.erase(ref);
        context.builder->invalidateControlFlowGraph();
        return true;
    }
}

Result MicroPostRaLoopHoistPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    SWC_ASSERT(context.builder != nullptr);

    // Only the first post-RA sweep: what this hoists is the shape register
    // allocation just produced, and a later sweep would pay for the dominator,
    // loop and liveness analyses to find nothing.
    if (!context.isFirstOptimizationSweep)
        return Result::Continue;

    const CallConv& conv = CallConv::get(context.callConvKind);

    // The frame-reachability answer is a property of the function, so the rounds below share one.
    FrameReachability framePrivacy;
    const auto        K_MAX_LEVELS = MicroOptimizationLimits::configured(context.optimizer().iterations.postRaHoistLevels, MicroOptimizationLimits::PostRALoopHoist::K_MAX_LEVELS);
    uint32_t          levels       = 0;
    bool              stopped      = false;
    for (uint32_t level = 0; level < K_MAX_LEVELS; ++level)
    {
        ++levels;
        stopped = hoistRound(context, conv, framePrivacy);
        if (!stopped)
            break;
        context.passChanged = true;
    }
    if (context.optimizerStats)
        context.optimizerStats->observeBudget("post-ra-hoist-levels", levels, K_MAX_LEVELS, stopped, stopped && context.builder ? std::string_view{context.builder->printSymbolName()} : std::string_view{});

    if (reuseGuardedDwordSubtract(context, conv))
        context.passChanged = true;

    while (hoistFoldedBitwiseOperand(context, conv))
        context.passChanged = true;

    for (uint32_t round = 0; round < MicroOptimizationLimits::PostRALoopHoist::K_MAX_CONSTANT_LOOPS && hoistLoopConstants(context, conv); ++round)
        context.passChanged = true;
    for (uint32_t round = 0; round < MicroOptimizationLimits::PostRALoopHoist::K_MAX_CONSTANT_LOOPS && forwardHeldConstants(context); ++round)
        context.passChanged = true;

    return Result::Continue;
}

SWC_END_NAMESPACE();

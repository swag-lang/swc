#include "pch.h"
#include "Backend/Micro/Passes/Pass.MemToReg.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroStorage.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/SmallVector.h"
#include "Support/Report/Assert.h"

// mem2reg: promote non-escaping fixed-width scalar stack slots to virtual
// registers. See the header for rationale.
//
// Conservative by construction:
//  - it only fires for slots reached exclusively as the base of a constant-
//    offset scalar load/store, and abandons promotion for the whole function on
//    any use of the frame base (or a frame-derived address) it cannot explain
//    (taking a slot's address exposes the whole object, so partial reasoning is
//    unsound).
//
// Loop-carried slots (values live across a back-edge, e.g. reduction
// accumulators) are promoted too. The register allocator keeps the promoted
// value resident in a register when it can pin it, and otherwise gives it a
// single stable spill-slot home that it writes back at every control-flow
// boundary — so the value round-trips through one consistent location across the
// back-edge instead of corrupting silently. See
// MicroRegisterAllocationPass::preallocateLoopCarriedSlots and the loop-carried
// store in flushAllMappedVirtuals.

SWC_BEGIN_NAMESPACE();

namespace
{
    struct SlotAccess
    {
        MicroInstrRef ref     = MicroInstrRef::invalid();
        uint64_t      offset  = 0;
        MicroOpBits   bits    = MicroOpBits::Zero;
        bool          isWrite = false;
    };

    struct SlotInfo
    {
        uint64_t                maxAccessEnd         = 0;
        bool                    hasWrite             = false;
        bool                    stackPointerAccess   = false;
        bool                    selectedForPromotion = false;
        SmallVector<SlotAccess> accesses;
    };

    // The memory-operand ALU and compare forms read (and for the mem-destination
    // ones also write) exactly one slot, just like a load or a store. Leaving
    // them out did not make the analysis safe, it made it self-defeating:
    // instruction-combine folds `load t, [slot]` + `op d, t` into
    // `op d, [slot]`, so a slot an earlier sweep could have promoted became an
    // unexplained escape on the next one and the whole variable was condemned
    // to memory. That is what keeps sha256's eight compression-state words in
    // the frame.
    bool isMemOperandAluOp(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::OpBinaryRegMem ||
               op == MicroInstrOpcode::OpBinaryRegRegMem ||
               op == MicroInstrOpcode::OpBinaryMemReg ||
               op == MicroInstrOpcode::OpBinaryMemImm ||
               op == MicroInstrOpcode::OpUnaryMem ||
               op == MicroInstrOpcode::CmpMemReg ||
               op == MicroInstrOpcode::CmpMemImm;
    }

    // The 128-bit vector load and store are the same shape as the scalar pair, and a slot
    // reached only through them is a vector local. Leaving them out was not neutral: an
    // unrecognized access to a frame-derived address abandons promotion for the whole
    // function, so one vector temporary kept every scalar of a SIMD routine in memory -
    // its strides, its trip counts, and every intermediate vector, each stored and reloaded
    // around the operation that produced it.
    bool isHandledScalarMemOp(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::LoadRegMem ||
               op == MicroInstrOpcode::LoadMemReg ||
               op == MicroInstrOpcode::LoadMemImm ||
               op == MicroInstrOpcode::LoadSignedExtRegMem ||
               op == MicroInstrOpcode::LoadZeroExtRegMem ||
               op == MicroInstrOpcode::LoadVecRegMem ||
               op == MicroInstrOpcode::StoreVecMemReg ||
               isMemOperandAluOp(op);
    }

    // The register whose class the slot must match, or an invalid register when
    // the instruction carries an immediate instead (the slot's class is then
    // resolved from its other accesses, exactly as for LoadMemImm).
    MicroReg slotValueRegister(MicroInstrOpcode op, const MicroInstrOperand* ops)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
            case MicroInstrOpcode::OpBinaryRegMem:
            case MicroInstrOpcode::OpBinaryRegRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
                return ops[0].reg;
            case MicroInstrOpcode::StoreVecMemReg:
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::OpBinaryMemReg:
            case MicroInstrOpcode::CmpMemReg:
                return ops[1].reg;
            default:
                return MicroReg::invalid();
        }
    }

    bool carriesImmediateSlotWrite(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::LoadMemImm ||
               op == MicroInstrOpcode::OpBinaryMemImm ||
               op == MicroInstrOpcode::OpUnaryMem ||
               op == MicroInstrOpcode::CmpMemImm;
    }

    // Whether `reg`, read at `atRef`, holds an all-zero vector. The producer
    // that matters is the clear the front end emits for a local's
    // zero-initialization; a register redefined by anything else in between is
    // not one.
    bool isZeroedVectorRegister(MicroStorage& storage, MicroOperandStorage& operands, MicroInstrRef atRef, MicroReg reg)
    {
        if (!reg.isValid())
            return false;
        MicroStorage::Iterator it{&storage, atRef};
        --it;
        for (; it.current.isValid(); --it)
        {
            const MicroInstr*        inst = &*it;
            const MicroInstrOperand* ops  = inst->ops(operands);
            if (!ops)
                continue;
            const auto modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if ((modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef) && ops[i].reg == reg)
                    return inst->op == MicroInstrOpcode::ClearReg && ops[0].reg == reg;
            }
        }
        return false;
    }

    bool isPromotableBits(MicroOpBits bits)
    {
        // 128 bits is the vector width, and a float register copy of it is full width too;
        // the class check downstream is what keeps it off the integer file.
        if (bits >= MicroOpBits::B128)
            return true;
        // Every scalar width has a register copy of the same shape as its memory
        // access: a 64-bit copy is full width, a 32-bit write zero-extends the
        // register exactly as the 32-bit load does, and the 8- and 16-bit forms
        // are partial writes on both sides - a byte load leaves the upper bits
        // alone and so does a byte register copy, so a slot every access reads
        // and writes at that one width promotes without any extension. For
        // floats, b32/b64 are the scalar single/double widths.
        return bits == MicroOpBits::B8 || bits == MicroOpBits::B16 || bits == MicroOpBits::B32 || bits == MicroOpBits::B64;
    }

    // The local frame base is the stack-pointer-derived register the front-end
    // addresses locals through. It is either a plain copy `mov reg, sp` or a
    // constant lea `lea reg, [sp + C]` (the compiler often biases it past the
    // saved-register / spill area). We pick the candidate that is (a) never
    // redefined or arithmetic-modified after its definition — a register that
    // gets `reg += imm` is a transient address-calculation scratch, not the
    // stable base — and (b) actually used as the base of constant-offset scalar
    // loads/stores, preferring the most-used one. The escape analysis then
    // validates the choice and bails the whole function if it is wrong.
    struct Promotion
    {
        uint64_t    offset;
        MicroOpBits bits;
        bool        isFloat;
        bool        hasLaneReads = false;
    };

    // The reads a field of a split word can serve: each has a register form
    // that reads the field's width from the low bits of a register.
    bool isFieldReadOp(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::LoadRegMem ||
               op == MicroInstrOpcode::LoadSignedExtRegMem ||
               op == MicroInstrOpcode::LoadZeroExtRegMem ||
               op == MicroInstrOpcode::OpBinaryRegMem ||
               op == MicroInstrOpcode::CmpMemReg ||
               op == MicroInstrOpcode::CmpMemImm;
    }

    // Turns one slot access into the register form of the same operation on
    // `vreg`, at the width the access used.
    void rewriteSlotAccess(MicroStorage& storage, MicroOperandStorage& operands, const SlotAccess& acc, const MicroReg vreg)
    {
        const MicroOpBits bits = acc.bits;

        MicroInstr* inst = storage.ptr(acc.ref);
        if (!inst)
            return;
        MicroInstrOperand* ops = inst->ops(operands);
        if (!ops)
            return;

        if (inst->op == MicroInstrOpcode::LoadRegMem || inst->op == MicroInstrOpcode::LoadVecRegMem)
        {
            const MicroReg dst = ops[0].reg;
            ops[0].reg         = dst;
            ops[1].reg         = vreg;
            ops[2].opBits      = bits;
            inst->op           = MicroInstrOpcode::LoadRegReg;
            inst->numOperands  = 3;
        }
        else if (inst->op == MicroInstrOpcode::LoadMemReg || inst->op == MicroInstrOpcode::StoreVecMemReg)
        {
            const MicroReg src = ops[1].reg;
            ops[0].reg         = vreg;
            ops[1].reg         = src;
            ops[2].opBits      = bits;
            inst->op           = MicroInstrOpcode::LoadRegReg;
            inst->numOperands  = 3;
        }
        else if (inst->op == MicroInstrOpcode::LoadMemImm)
        {
            const MicroInstrOperand imm = ops[3];
            ops[0].reg                  = vreg;
            ops[1].opBits               = bits;
            ops[2]                      = imm;
            inst->op                    = MicroInstrOpcode::LoadRegImm;
            inst->numOperands           = 3;
        }
        else if (inst->op == MicroInstrOpcode::LoadSignedExtRegMem ||
                 inst->op == MicroInstrOpcode::LoadZeroExtRegMem)
        {
            // Widening load of the slot becomes a widening register move from
            // the promoted (source-width) register. Destination width
            // (ops[2]) and source width (ops[3]) are preserved; the memory
            // base in ops[1] is replaced by the slot register and the offset
            // operand (ops[4]) is dropped.
            ops[1].reg        = vreg;
            inst->op          = (inst->op == MicroInstrOpcode::LoadSignedExtRegMem) ? MicroInstrOpcode::LoadSignedExtRegReg : MicroInstrOpcode::LoadZeroExtRegReg;
            inst->numOperands = 4;
        }
        // The memory-operand ALU and compare forms lose their memory
        // operand and become the register form of the same operation. Only
        // the base and, where the operand order shifts, the immediate move;
        // the operation and its width are already the slot's.
        else if (inst->op == MicroInstrOpcode::OpBinaryRegMem)
        {
            ops[1].reg        = vreg;
            inst->op          = MicroInstrOpcode::OpBinaryRegReg;
            inst->numOperands = 4;
        }
        else if (inst->op == MicroInstrOpcode::OpBinaryRegRegMem)
        {
            ops[2].reg        = vreg;
            inst->op          = MicroInstrOpcode::OpBinaryRegRegReg;
            inst->numOperands = 5;
        }
        else if (inst->op == MicroInstrOpcode::OpBinaryMemReg)
        {
            ops[0].reg        = vreg;
            inst->op          = MicroInstrOpcode::OpBinaryRegReg;
            inst->numOperands = 4;
        }
        else if (inst->op == MicroInstrOpcode::OpBinaryMemImm)
        {
            const MicroInstrOperand imm = ops[4];
            ops[0].reg                  = vreg;
            ops[3]                      = imm;
            inst->op                    = MicroInstrOpcode::OpBinaryRegImm;
            inst->numOperands           = 4;
        }
        else if (inst->op == MicroInstrOpcode::OpUnaryMem)
        {
            ops[0].reg        = vreg;
            inst->op          = MicroInstrOpcode::OpUnaryReg;
            inst->numOperands = 3;
        }
        else if (inst->op == MicroInstrOpcode::CmpMemReg)
        {
            ops[0].reg        = vreg;
            inst->op          = MicroInstrOpcode::CmpRegReg;
            inst->numOperands = 3;
        }
        else if (inst->op == MicroInstrOpcode::CmpMemImm)
        {
            const MicroInstrOperand imm = ops[3];
            ops[0].reg                  = vreg;
            ops[2]                      = imm;
            inst->op                    = MicroInstrOpcode::CmpRegImm;
            inst->numOperands           = 3;
        }
    }

}

Result MicroMemToRegPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    if (!context.builder)
        return Result::Continue;

    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;

    const CallConv& callConv     = CallConv::get(context.callConvKind);
    const MicroReg  stackPointer = callConv.stackPointer;
    if (!stackPointer.isValid())
        return Result::Continue;

    MicroInstrRef  frameBaseDefRef   = MicroInstrRef::invalid();
    uint64_t       frameBaseSpOffset = 0;
    const MicroReg frameBase         = MicroPassHelpers::detectFrameBase(storage, operands, stackPointer, context.debugStackBaseVirtualReg, frameBaseDefRef, frameBaseSpOffset);
    if (!frameBase.isValid() || !frameBaseDefRef.isValid())
        return Result::Continue;

    // The stack pointer names the same frame as the base, shifted by where the
    // base sits: once the peephole folds the code generator's base copy into
    // its users, `[sp + C]` and `lea r, [sp + C]` are `[fb + C - D]` for a base
    // `lea fb, [sp + D]`. Reading them as anything else hides both their
    // writes and the escape of the addresses they make. That only holds while
    // the body never moves the stack pointer. A function with calls can reserve
    // outgoing argument space around each call while continuing to address all
    // locals through the stable frame base. In that case, resolve direct SP
    // memory through CFG displacement facts when collecting accesses, so an
    // optimizer-created SP access cannot disappear from a local's alias set.
    // Address propagation uses the displacement at its definition too, so a
    // pointer made while SP is adjusted cannot hide an escaped local.
    bool stackPointerTracksFrame = true;
    {
        bool spMoved    = false;
        bool inEntryRun = true;
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end && !spMoved; ++it)
        {
            const MicroInstrOperand* ops = it->ops(operands);
            if (it->op == MicroInstrOpcode::Nop || it->op == MicroInstrOpcode::Label)
                continue;
            const bool isAdjust = it->op == MicroInstrOpcode::OpBinaryRegImm && ops && ops[0].reg == stackPointer;
            if (!isAdjust)
                inEntryRun = false;
            if (it.current == frameBaseDefRef)
                continue;
            if (isAdjust)
            {
                if (!inEntryRun)
                {
                    auto next = MicroStorage::Iterator{&storage, it.current};
                    ++next;
                    while (next.current.isValid() && next->op == MicroInstrOpcode::Nop)
                        ++next;
                    if (!next.current.isValid() || next->op != MicroInstrOpcode::Ret)
                        spMoved = true;
                }
                continue;
            }

            if (!ops)
                continue;
            const auto modes = MicroInstr::info(it->op).resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if ((modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef) && ops[i].reg == stackPointer)
                {
                    spMoved = true;
                    break;
                }
            }
        }
        stackPointerTracksFrame = !spMoved;
    }
    std::optional<FlatKeyMap<uint64_t>> stackPointerOffsets;
    const auto                          frameRegisterOffsetAt = [&](uint64_t& outOffset, MicroReg reg, MicroInstrRef ref) {
        if (reg == frameBase)
        {
            outOffset = 0;
            return true;
        }
        if (reg != stackPointer)
            return false;
        if (stackPointerTracksFrame)
        {
            outOffset = 0ull - frameBaseSpOffset;
            return true;
        }
        if (!stackPointerOffsets)
            stackPointerOffsets = MicroPassHelpers::collectStackPointerOffsets(context, frameBaseDefRef, frameBaseSpOffset);
        const uint64_t* found = stackPointerOffsets->find(ref.get());
        if (!found)
            return false;
        outOffset = *found;
        return true;
    };
    const auto isFrameRegister = [&](const MicroReg reg) {
        return reg == frameBase || reg == stackPointer;
    };

    // ---- Pass 1: collect address registers `lea ar, [fb + off]`. ----
    struct AddrRegInfo
    {
        uint64_t      offset             = 0;
        MicroInstrRef defRef             = MicroInstrRef::invalid();
        bool          ambiguous          = false;
        bool          stackPointerOrigin = false;
    };
    // Keyed by the packed register and only looked up: a fresh flat table costs what this run
    // records. The other two describe one function, but their capacity can serve later mem2reg
    // rounds and functions on the same worker.
    FlatKeyMap<AddrRegInfo>             addrRegOffset;
    thread_local TrackedClearFlatKeySet addressAdjustments;
    // The further frame offsets a register is given by later leas or copies:
    // it may point at any of those objects, so an escape poisons them all.
    thread_local TrackedClearFlatKeyMap<uint32_t>      addrRegMoreOffsetGroups;
    thread_local std::vector<SmallVector<uint64_t, 2>> addrRegMoreOffsets;
    addressAdjustments.clear();
    addrRegMoreOffsetGroups.clear();
    addrRegMoreOffsets.clear();

    for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
    {
        const MicroInstr&        inst = *it;
        const MicroInstrOperand* ops  = inst.ops(operands);
        if (!ops)
            continue;

        if (it.current == frameBaseDefRef)
            continue;

        // `lea ar, [fb + off]`, and its degenerate spelling `mov ar, fb`: the
        // front end passes the address of a frame object at offset zero (an
        // error payload, a first local) as a plain copy of the base, and
        // treating that copy as an untrackable escape used to abandon the
        // whole function.
        uint64_t   sourceOffset = 0;
        const bool isAddrLea    = inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64 && frameRegisterOffsetAt(sourceOffset, ops[1].reg, it.current);
        const bool isBaseCopy   = inst.op == MicroInstrOpcode::LoadRegReg && ops[2].opBits == MicroOpBits::B64 && frameRegisterOffsetAt(sourceOffset, ops[1].reg, it.current);
        if (isAddrLea || isBaseCopy)
        {
            const MicroReg ar     = ops[0].reg;
            uint64_t       offset = (isAddrLea ? ops[3].valueU64 : 0) + sourceOffset;
            // An adjacent add/sub is an exact address even when its flags are
            // live and prevent folding the pair to LEA. No access can observe
            // the intermediate pointer between these adjacent instructions.
            auto nextIt = MicroStorage::Iterator{&storage, it.current};
            ++nextIt;
            const MicroInstrRef nextRef = nextIt.current;
            const MicroInstr*   next    = nextRef.isValid() ? &*nextIt : nullptr;
            if (next && next->op == MicroInstrOpcode::OpBinaryRegImm && ar.isVirtualInt() && ar != frameBase)
            {
                const MicroInstrOperand* nextOps = next->ops(operands);
                if (nextOps[0].reg == ar && nextOps[1].opBits == MicroOpBits::B64 && !nextOps[3].hasWideImmediateValue() &&
                    (nextOps[2].microOp == MicroOp::Add || nextOps[2].microOp == MicroOp::Subtract))
                {
                    offset += nextOps[2].microOp == MicroOp::Add ? nextOps[3].valueU64 : 0ull - nextOps[3].valueU64;
                    addressAdjustments.insert(nextRef.get());
                }
            }
            if (!ar.isVirtualInt() || ar == frameBase)
                continue;
            if (AddrRegInfo* found = addrRegOffset.find(ar.packed))
            {
                found->ambiguous = true;
                found->stackPointerOrigin |= ops[1].reg == stackPointer;
                uint32_t* groupIndex = addrRegMoreOffsetGroups.find(ar.packed);
                if (!groupIndex)
                {
                    const uint32_t newIndex = static_cast<uint32_t>(addrRegMoreOffsets.size());
                    addrRegMoreOffsets.emplace_back();
                    addrRegMoreOffsetGroups.getOrInsert(ar.packed) = newIndex;
                    groupIndex                                     = addrRegMoreOffsetGroups.find(ar.packed);
                }
                addrRegMoreOffsets[*groupIndex].push_back(offset);
            }
            else
                addrRegOffset.emplace(ar.packed, AddrRegInfo{.offset = offset, .defRef = it.current, .stackPointerOrigin = ops[1].reg == stackPointer});
        }
    }

    // A tracked address register redefined by anything other than its recorded
    // definition — plain arithmetic (`ar += reg`), an unrelated copy, a second
    // lea — no longer points at its recorded offset. The map is flow-insensitive
    // and a loop can run the redefinition before an access that appears earlier
    // in the linear order, so the register is disqualified everywhere: accesses
    // through it stop resolving, and its remaining appearances read as
    // unexplainable escapes. Count definitions for pointer-copy analysis in this scan.
    FlatKeySet addressCopies;
    if (!addrRegOffset.empty())
    {
        thread_local TrackedClearFlatKeyMap<uint32_t> definitions;
        definitions.clear();
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            const MicroInstrOperand* ops = it->ops(operands);
            if (!ops)
                continue;
            const auto modes = MicroInstr::info(it->op).resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if (modes[i] != MicroInstrRegMode::Def && modes[i] != MicroInstrRegMode::UseDef)
                    continue;

                const MicroReg reg = ops[i].reg;
                if (!reg.isVirtualInt())
                    continue;

                ++definitions.getOrInsert(reg.packed);
                AddrRegInfo* found = addrRegOffset.find(reg.packed);
                if (found && it.current != found->defRef && !addressAdjustments.contains(it.current.get()))
                {
                    // A frame-derived pointer can cross local-object boundaries:
                    // lowering spells an address as `copy frame; add offset`.
                    // Its original object does not bound the modified pointer.
                    // Only another recorded frame address has a known extent;
                    // defer promotion until address folding resolves the rest.
                    uint64_t   sourceOffset      = 0;
                    const bool knownFrameAddress = (it->op == MicroInstrOpcode::LoadAddrRegMem || it->op == MicroInstrOpcode::LoadRegReg) &&
                                                   ops[2].opBits == MicroOpBits::B64 && frameRegisterOffsetAt(sourceOffset, ops[1].reg, it.current);
                    if (!knownFrameAddress)
                        return Result::Continue;
                    found->ambiguous = true;
                }
            }
        }

        // Follow pointer copies whose only definition follows the known address on
        // the same straight line. Interface dispatch copies a local's address into
        // a temporary before reading its first field; the copy does not expose the
        // object. An actual escape through either register still poisons it below.
        const auto definedOnce = [&](const MicroReg reg) {
            const uint32_t* count = definitions.find(reg.packed);
            return count && *count == 1;
        };
        // An address register whose one definition is its recorded frame address holds that
        // address wherever it is read, so a copy of it in another block is followed too. A call
        // argument read from a `let` after a loop copies the address the declaration made:
        // leaving that copy opaque kept the local in memory and its address in a register
        // across the whole function.
        const auto stableAddress = [&](const MicroReg reg) {
            const AddrRegInfo* source = addrRegOffset.find(reg.packed);
            return source && !source->ambiguous && definedOnce(reg);
        };
        // Registers by packed form, emptied at every block boundary.
        FlatKeySet available;
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            const auto& info = MicroInstr::info(it->op);
            if (it->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                available.clear();
            const auto* ops = it->ops(operands);
            if (!ops)
                continue;
            const AddrRegInfo* found = addrRegOffset.find(ops[0].reg.packed);
            if (it->op == MicroInstrOpcode::LoadRegReg && ops[2].opBits == MicroOpBits::B64 &&
                ops[0].reg.isVirtualInt() && ops[0].reg != frameBase && definedOnce(ops[0].reg) &&
                !found && (available.contains(ops[1].reg.packed) || stableAddress(ops[1].reg)))
            {
                const AddrRegInfo* source = addrRegOffset.find(ops[1].reg.packed);
                SWC_ASSERT(source != nullptr);
                addrRegOffset.emplace(ops[0].reg.packed, AddrRegInfo{.offset = source->offset, .defRef = it.current, .stackPointerOrigin = source->stackPointerOrigin});
                found = addrRegOffset.find(ops[0].reg.packed);
                addressCopies.insert(it.current.get());
            }
            if (found && !found->ambiguous && found->defRef == it.current)
                available.insert(ops[0].reg.packed);
        }
    }

    auto isTracked = [&](MicroReg reg) -> bool {
        return reg == frameBase || (reg.isVirtualInt() && addrRegOffset.find(reg.packed));
    };

    // ---- Local-variable extents: escapes poison one variable, not the function. ----
    //
    // Taking a slot's address exposes the whole OBJECT behind it, and the micro
    // level cannot see object boundaries — which used to force abandoning the
    // entire function on the first escape (one `&local` passed to a call kept
    // every hot scalar of the function in memory). The front end knows every
    // local's frame extent, so when the lowered function is available an escape
    // at a known offset only poisons the variable that contains it, and every
    // other slot stays promotable. The fallback (no function symbol, a frame
    // base that is not the local-stack base, or an escape outside any known
    // variable) is the old whole-function bail.
    struct FrameVarRange
    {
        uint64_t      lo          = 0;
        uint64_t      hi          = 0;
        MicroInstrRef firstEscape = MicroInstrRef::invalid();
        bool          poisoned    = false;
    };
    thread_local std::vector<FrameVarRange> varRanges;
    varRanges.clear();

    const bool rangesUsable = context.sanitizerFunction != nullptr &&
                              (!context.debugStackBaseVirtualReg.isValid() || context.debugStackBaseVirtualReg == frameBase);
    bool varRangesReady = false;

    // An escape at an offset outside every known variable exposes an object the
    // analysis cannot bound - a compiler temporary such as an error payload,
    // which the front end does not list as a local. Frame objects are disjoint,
    // so that unknown object cannot overlap a known variable: the sound answer
    // is to treat all frame space OUTSIDE the known variables as reachable
    // through the escaped pointer, and keep promoting inside them.
    bool          unknownSpaceEscaped = false;
    MicroInstrRef unknownFirstEscape  = MicroInstrRef::invalid();
    // The instruction pass 2 is classifying: where an escape it records happens.
    MicroInstrRef              escapingRef = MicroInstrRef::invalid();
    SmallVector<MicroInstrRef> frameEscapes;

    const auto ensureVarRangesReady = [&] {
        if (!rangesUsable || varRangesReady)
            return;
        thread_local std::vector<std::pair<uint64_t, uint64_t>> extents;
        MicroPassHelpers::collectFrameVariableExtents(extents, context, frameBase);
        for (const auto& [lo, hi] : extents)
            varRanges.push_back({.lo = lo, .hi = hi});
        varRangesReady = true;
    };

    // Poison the variable containing 'offset'; false when object extents
    // are unavailable and the caller must abandon the whole function.
    auto poisonEscapedOffset = [&](const uint64_t offset) -> bool {
        if (!rangesUsable)
            return false;
        // Every escape matters: a later textual escape can reach an earlier
        // store through a back edge even when the first escape cannot.
        frameEscapes.push_back(escapingRef);
        ensureVarRangesReady();
        bool found = false;
        auto range = std::ranges::upper_bound(varRanges, offset, {}, &FrameVarRange::hi);
        if (range != varRanges.end() && offset >= range->lo)
        {
            if (!range->poisoned)
                range->firstEscape = escapingRef;
            range->poisoned = true;
            found           = true;
        }
        if (!found && !unknownSpaceEscaped)
        {
            unknownSpaceEscaped = true;
            unknownFirstEscape  = escapingRef;
        }
        return true;
    };

    // The escaped offset of a tracked register: the frame offset it was given.
    // One given a second recorded frame object is escaped for both (see
    // poisonTrackedEscape); unbounded redefinitions were rejected above.
    auto trackedEscapeOffset = [&](const MicroReg reg, uint64_t& outOffset) -> bool {
        if (reg == frameBase)
            return false;
        const AddrRegInfo* found = addrRegOffset.find(reg.packed);
        if (!found)
            return false;
        outOffset = found->offset;
        return true;
    };

    // Poisons the object `offset` bytes behind every frame object the tracked
    // register `reg` was given.
    auto poisonTrackedEscape = [&](const MicroReg reg, const uint64_t baseOffset, const uint64_t extra) -> bool {
        if (!poisonEscapedOffset(baseOffset + extra))
            return false;
        const uint32_t* groupIndex = addrRegMoreOffsetGroups.find(reg.packed);
        if (groupIndex)
        {
            for (const uint64_t offset : addrRegMoreOffsets[*groupIndex])
            {
                if (!poisonEscapedOffset(offset + extra))
                    return false;
            }
        }
        return true;
    };

    // Same, for the appearances that use the pointer AS the address of the
    // object it points to: stored as a plain value, or the base of an indexed
    // (Amc) access. There the frame base itself is meaningful: it is the
    // address of the object at offset zero - the store-operand spelling of the
    // degenerate `mov ar, fb` the collection pass models - and the front end
    // produces it whenever the address of a function's FIRST local escapes or
    // is indexed (an inlined callee's pointer parameter home, a `state[i]`
    // over a first local). Every appearance of the base as a value is read
    // the same way: the first local, escaping.
    auto escapedObjectOffset = [&](const MicroReg reg, uint64_t& outOffset) -> bool {
        if (isFrameRegister(reg))
        {
            return frameRegisterOffsetAt(outOffset, reg, escapingRef);
        }
        return trackedEscapeOffset(reg, outOffset);
    };

    // ---- Pass 2: classify accesses; an unexplained escape poisons the
    //      containing variable, or bails the whole function when it cannot be
    //      pinned to one. ----
    // Ordered by offset: the passes below walk the slots, and a worker-kept hash table would make
    // that order, and so the emitted code, depend on the functions the worker compiled before.
    thread_local std::map<uint64_t, SlotInfo> slots;
    slots.clear();
    SmallVector<std::pair<uint64_t, uint64_t>> wrappingRanges;
    bool                                       bail               = false;
    bool                                       hasFieldSplitWrite = false;
    bool                                       hasNarrowFieldRead = false;
    bool                                       hasVectorWrite     = false;
    // Slots addressed directly by the stack pointer include outgoing arguments;
    // a callee can read those behind this analysis. Only known local extents
    // can distinguish promotable objects from that implicit argument traffic.
    for (auto it = storage.view().begin(), end = storage.view().end(); it != end && !bail; ++it)
    {
        const MicroInstrRef      ref  = it.current;
        const MicroInstr&        inst = *it;
        const MicroInstrOperand* ops  = inst.ops(operands);
        if (!ops)
            continue;
        escapingRef = ref;

        if (ref == frameBaseDefRef)
            continue;
        if (addressAdjustments.contains(ref.get()))
            continue;
        if (addressCopies.contains(ref.get()))
            continue;
        if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64 && isFrameRegister(ops[1].reg) && addrRegOffset.find(ops[0].reg.packed))
            continue;
        // The `mov ar, fb` address definition recognized by pass 1.
        if (inst.op == MicroInstrOpcode::LoadRegReg && isFrameRegister(ops[1].reg) && ops[2].opBits == MicroOpBits::B64 && addrRegOffset.find(ops[0].reg.packed))
            continue;
        // A second address calculation can cross into a different frame object.
        // If pass 1 did not track its result, later reads through that result are
        // opaque: expose the destination object, including the displacement.
        if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64 && isTracked(ops[1].reg))
        {
            uint64_t offset = 0;
            if (!escapedObjectOffset(ops[1].reg, offset) || !poisonTrackedEscape(ops[1].reg, offset, ops[3].valueU64))
                return Result::Continue;
            continue;
        }
        // The entry subtract and the releases, checked above.
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == stackPointer)
            continue;

        MicroReg baseReg      = MicroReg::invalid();
        uint64_t baseSlot     = 0;
        bool     baseValid    = false;
        bool     stackAddress = false;

        auto resolveBase = [&](MicroReg reg, uint64_t extraOffset) {
            if (isFrameRegister(reg))
            {
                uint64_t frameOffset = 0;
                if (!frameRegisterOffsetAt(frameOffset, reg, ref))
                {
                    bail = true;
                    return;
                }
                baseReg      = reg;
                baseSlot     = extraOffset + frameOffset;
                baseValid    = true;
                stackAddress = reg == stackPointer;
            }
            else
            {
                const AddrRegInfo* found = addrRegOffset.find(reg.packed);
                if (found && !found->ambiguous)
                {
                    baseReg      = reg;
                    baseSlot     = found->offset + extraOffset;
                    baseValid    = true;
                    stackAddress = found->stackPointerOrigin;
                }
            }
        };

        MicroReg   valueReg = MicroReg::invalid();
        SlotAccess pending;
        bool       hasPending = false;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
                resolveBase(ops[1].reg, ops[3].valueU64);
                valueReg = ops[0].reg;
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[2].opBits, false};
                    hasPending = true;
                }
                break;
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::StoreVecMemReg:
                resolveBase(ops[0].reg, ops[3].valueU64);
                valueReg = ops[1].reg;
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[2].opBits, true};
                    hasPending = true;
                }
                break;
            case MicroInstrOpcode::LoadMemImm:
                resolveBase(ops[0].reg, ops[2].valueU64);
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[1].opBits, true};
                    hasPending = true;
                }
                break;
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                // A widening load of a slot (e.g. a 32-bit index sign-extended to
                // 64 bits for array addressing). The slot's width is the SOURCE
                // width (ops[3]); the destination width (ops[2]) belongs to the
                // extended result, not the slot. The offset lives in ops[4].
                resolveBase(ops[1].reg, ops[4].valueU64);
                valueReg = ops[0].reg;
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[3].opBits, false};
                    hasPending = true;
                }
                break;
            // `reg op= [slot]` — one read of the slot at the operation width.
            case MicroInstrOpcode::OpBinaryRegMem:
                resolveBase(ops[1].reg, ops[4].valueU64);
                valueReg = ops[0].reg;
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[2].opBits, false};
                    hasPending = true;
                }
                break;
            case MicroInstrOpcode::OpBinaryRegRegMem:
                resolveBase(ops[2].reg, ops[5].valueU64);
                valueReg = ops[0].reg;
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[3].opBits, false};
                    hasPending = true;
                }
                break;
            // `[slot] op= reg` and `[slot] op= imm` — read-modify-write.
            case MicroInstrOpcode::OpBinaryMemReg:
                resolveBase(ops[0].reg, ops[4].valueU64);
                valueReg = ops[1].reg;
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[2].opBits, true};
                    hasPending = true;
                }
                break;
            case MicroInstrOpcode::OpBinaryMemImm:
            case MicroInstrOpcode::OpUnaryMem:
                resolveBase(ops[0].reg, ops[3].valueU64);
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[1].opBits, true};
                    hasPending = true;
                }
                break;
            // `cmp [slot], reg` and `cmp [slot], imm` — one read.
            case MicroInstrOpcode::CmpMemReg:
                resolveBase(ops[0].reg, ops[3].valueU64);
                valueReg = ops[1].reg;
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[2].opBits, false};
                    hasPending = true;
                }
                break;
            case MicroInstrOpcode::CmpMemImm:
                resolveBase(ops[0].reg, ops[2].valueU64);
                if (baseValid)
                {
                    pending    = {ref, baseSlot, ops[1].opBits, false};
                    hasPending = true;
                }
                break;
            default:
                break;
        }

        // An indexed (Amc) access reaches an unknown offset INSIDE the object
        // its base points to: the base is not a whole-function escape, it
        // exposes exactly that object - poison it and keep going, like any
        // other address escape. Index and stored-value registers still go
        // through the generic escape scan below.
        MicroPassHelpers::AmcLayout amcLayout;
        const bool                  hasAmc    = MicroPassHelpers::amcLayoutFor(amcLayout, inst.op);
        const MicroReg              amcBase   = hasAmc ? ops[amcLayout.baseIdx].reg : MicroReg::invalid();
        const auto&                 instrInfo = MicroInstr::info(inst.op);

        const bool hasOpaqueMemory = !isHandledScalarMemOp(inst.op) &&
                                     instrInfo.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands);

        const MicroReg opaqueBase = hasOpaqueMemory ? ops[instrInfo.memBaseOperandIndex].reg : MicroReg::invalid();
        const MicroReg memoryBase = hasAmc ? amcBase : opaqueBase;
        if (memoryBase.isValid() && (isFrameRegister(memoryBase) || isTracked(memoryBase)))
        {
            // A fixed-offset access reaches the object at the base's offset
            // plus its displacement. Accesses without a promotion rule need
            // that displacement-aware treatment: a folded SIMD widen still
            // reads its source slot even though it is no longer a load.
            // An indexed access stays inside the object its base points at,
            // whatever its displacement: instruction combine moves the
            // constant of an index into it, so `flags[i - 1]` reads
            // `[flags + i*8 - 8]`, a displacement that names the object before
            // `flags`, or none. The displaced object is poisoned as well: a
            // frame address folded into the base leaves its object there.
            const uint64_t displacement  = ops[hasAmc ? amcLayout.addIdx : instrInfo.memOffsetOperandIndex].valueU64;
            uint64_t       escapedOffset = 0;
            if (!escapedObjectOffset(memoryBase, escapedOffset) || !poisonTrackedEscape(memoryBase, escapedOffset, displacement) ||
                (hasAmc && displacement && !poisonTrackedEscape(memoryBase, escapedOffset, 0)))
            {
                bail = true;
                break;
            }
        }

        // Moving a tracked pointer as a value means the address escapes. Only
        // a STORE moves it as a plain value; a load overwrites the register,
        // which the redefinition sweep above already disqualified.
        const bool hasTrackedValue    = baseValid && valueReg.isValid() && isTracked(valueReg);
        const bool storesTrackedValue = inst.op == MicroInstrOpcode::LoadMemReg && hasTrackedValue;
        if (hasTrackedValue)
        {
            uint64_t   escapedOffset = 0;
            const bool resolved      = storesTrackedValue ? escapedObjectOffset(valueReg, escapedOffset) : trackedEscapeOffset(valueReg, escapedOffset);
            if (!resolved || !poisonTrackedEscape(valueReg, escapedOffset, 0))
            {
                bail = true;
                break;
            }
            // The destination slot access stays valid: it holds the pointer as
            // a plain value, and only the pointed-to variable is poisoned.
        }

        // Any tracked register appearing anywhere other than as the base of a
        // recognized scalar access is an escape the scalar analysis cannot
        // explain: poison the variable it points into.
        const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
        for (size_t i = 0; i < modes.size(); ++i)
        {
            if (modes[i] == MicroInstrRegMode::None)
                continue;
            const MicroReg reg = ops[i].reg;
            if (!reg.isValid() || reg.isNoBase() ||
                !(isTracked(reg) || reg == stackPointer))
                continue;
            const bool isExplainedBase       = baseValid && reg == baseReg && isHandledScalarMemOp(inst.op);
            const bool isExplainedValue      = storesTrackedValue && reg == valueReg;
            const bool isExplainedMemoryBase = memoryBase.isValid() && reg == memoryBase;
            if (isExplainedBase || isExplainedValue || isExplainedMemoryBase)
                continue;
            // The frame base read as a value - added to an element offset,
            // copied into an argument register, compared, stored - is the
            // address of the first local, whose object escapes; the front end
            // forms every element address from the object's address, so the
            // base never stands for another object.
            uint64_t   escapedOffset = 0;
            const bool resolved      = escapedObjectOffset(reg, escapedOffset);
            if (!resolved || !poisonTrackedEscape(reg, escapedOffset, 0))
            {
                bail = true;
                break;
            }
        }
        if (bail)
            break;

        if (hasPending)
        {
            // Interval proofs below use unsigned half-open ranges. An outgoing
            // object below the local frame base can end at offset zero: its
            // wrapped endpoint must not make it appear inside a known local.
            if (pending.offset + getNumBytes(pending.bits) <= pending.offset)
                wrappingRanges.emplace_back(pending.offset, pending.offset + getNumBytes(pending.bits));
            if (baseReg != stackPointer && inst.op == MicroInstrOpcode::LoadMemReg &&
                pending.bits == MicroOpBits::B64 && ops[1].reg.isAnyInt())
                hasFieldSplitWrite = true;
            if (!pending.isWrite && isFieldReadOp(inst.op) &&
                (pending.bits == MicroOpBits::B8 || pending.bits == MicroOpBits::B16 || pending.bits == MicroOpBits::B32))
                hasNarrowFieldRead = true;
            SlotInfo& slot = slots[pending.offset];
            slot.stackPointerAccess |= stackAddress;
            slot.accesses.push_back(pending);
            // Compare computed ends, not widths: displacement addition can wrap.
            slot.maxAccessEnd = std::max(slot.maxAccessEnd, pending.offset + getNumBytes(pending.bits));
            if (pending.isWrite)
            {
                slot.hasWrite = true;
                hasVectorWrite |= pending.bits >= MicroOpBits::B128;
            }
        }
    }

    if (bail)
        return Result::Continue;
    if (slots.empty())
        return Result::Continue;

    bool       erasedDeadStores = false;
    const auto finish           = [&] {
        MicroPassHelpers::invalidateCfgAndSsa(context);
        context.passChanged = true;
        return Result::Continue;
    };

    // Slot accesses are at most B256. For larger maps, only starts within the
    // widest access before lo can overlap [lo, hi); preserve the linear walk
    // for small maps where hashing every byte costs more than visiting slots.
    const auto visitOverlappingSlots = [&](const uint64_t lo, const uint64_t hi, const auto& visitor) {
        if (slots.size() <= MicroOptimizationLimits::MemToReg::K_LINEAR_OVERLAP_SCAN_SLOTS)
        {
            for (const auto& [offset, slot] : slots)
            {
                if (slot.maxAccessEnd > lo && offset < hi && !visitor(offset, slot))
                    return false;
            }
            return true;
        }

        constexpr uint64_t K_MAX_ACCESS_BYTES = 32; // B256 is the widest micro memory access.
        const uint64_t     firstOffset        = lo >= K_MAX_ACCESS_BYTES - 1 ? lo - (K_MAX_ACCESS_BYTES - 1) : 0;
        for (uint64_t offset = firstOffset; offset < hi; ++offset)
        {
            const auto it = slots.find(offset);
            if (it != slots.end() && it->second.maxAccessEnd > lo && !visitor(offset, it->second))
                return false;
        }
        return true;
    };

    // ---- Stores killed by a later store before anything reads them. ----
    //
    // A local is cleared where it is declared, and a program that then writes
    // every byte of it before reading one leaves that clear dead - a transpose
    // tile filled right after its declaration, a record assembled field by
    // field over its zero default. On one straight line, a store is dead once
    // later stores through the frame have covered each of its bytes and no
    // instruction in between read an uncovered one.
    //
    // Reads the analysis resolved are compared byte for byte. Any other read
    // through the frame, or through the stack pointer, may reach the store and
    // keeps it. A read through some other pointer cannot reach an object whose
    // address never escapes, or one whose escape cannot reach that read.
    // The entry line uses the first-escape order; other blocks use CFG
    // reachability, including back edges. Calls, jumps and labels end the line.
    {
        // Only a store some other write overlaps can be killed.
        thread_local std::vector<std::pair<uint64_t, uint64_t>> writeRanges;
        writeRanges.clear();
        for (const auto& [offset, slot] : slots)
        {
            for (const SlotAccess& acc : slot.accesses)
            {
                if (acc.isWrite)
                    writeRanges.emplace_back(offset, offset + getNumBytes(acc.bits));
            }
        }
        std::ranges::sort(writeRanges);
        bool overlappingWrites = false;
        for (size_t i = 1; i < writeRanges.size() && !overlappingWrites; ++i)
            overlappingWrites = writeRanges[i].first < writeRanges[i - 1].second;

        if (overlappingWrites && wrappingRanges.empty())
        {
            // Constant and global copies can read between the clear and the
            // field stores, including inside a loop where the local escaped
            // on a previous iteration. Their relocated storage is not a frame
            // alias; an arbitrary pointer-valued constant still might be.
            SmallVector<uint32_t> dataReads;
            for (const MicroRelocation& relocation : context.builder->codeRelocations())
            {
                if (relocation.form != MicroRelocation::Form::Relative32)
                    continue;
                if ((relocation.kind == MicroRelocation::Kind::ConstantAddress && relocation.hasConstantSource()) ||
                    relocation.kind == MicroRelocation::Kind::GlobalInitAddress ||
                    relocation.kind == MicroRelocation::Kind::GlobalZeroAddress ||
                    relocation.kind == MicroRelocation::Kind::CompilerAddress)
                    dataReads.push_back(relocation.instructionRef.get());
            }
            std::ranges::sort(dataReads);

            // By instruction slot, filled in the same order as before so a shared instruction keeps
            // the same access; only looked up.
            FlatKeyMap<const SlotAccess*> accessOf;
            for (const auto& [offset, slot] : slots)
            {
                for (const SlotAccess& acc : slot.accesses)
                    accessOf.getOrInsert(acc.ref.get()) = &acc;
            }

            // The object a byte range lies in: a known variable's index, or
            // -1 for the frame space outside every known variable.
            const auto objectOf = [&](const uint64_t lo, const uint64_t hi) -> int32_t {
                const auto range = std::ranges::upper_bound(varRanges, lo, {}, &FrameVarRange::hi);
                if (range != varRanges.end() && lo >= range->lo && hi <= range->hi)
                    return static_cast<int32_t>(range - varRanges.begin());
                return -1;
            };

            struct PendingStore
            {
                MicroInstrRef ref       = MicroInstrRef::invalid();
                uint64_t      lo        = 0;
                uint32_t      uncovered = 0;
                int32_t       object    = -1;
                bool          onEntry   = false;
            };
            using MicroOptimizationLimits::MemToReg::K_MAX_PENDING;
            SmallVector<PendingStore>           pendingStores;
            SmallVector<MicroInstrRef>          deadStores;
            std::vector<uint8_t>                escapedNow(varRanges.size(), 0);
            bool                                unknownEscapedNow = false;
            bool                                onEntryLine       = true;
            std::optional<std::vector<uint8_t>> escapeReachability;

            const auto framePrivateAt = [&](MicroInstrRef ref) {
                const auto& cfg = context.builder->controlFlowGraph();
                if (!escapeReachability)
                    escapeReachability = cfg.reachableFrom(frameEscapes.span());
                const uint32_t index = cfg.indexOf(ref);
                return index != MicroControlFlowGraph::K_NO_INDEX && !(*escapeReachability)[index];
            };

            // Whether a read through a pointer the analysis does not track can
            // see the pending store's object at this point.
            const auto reachableByUnknownPointer = [&](const PendingStore& pendingStore) {
                if (pendingStore.object < 0)
                    return unknownSpaceEscaped && (!pendingStore.onEntry || unknownEscapedNow);
                const FrameVarRange& range = varRanges[pendingStore.object];
                return range.poisoned && (!pendingStore.onEntry || escapedNow[pendingStore.object] != 0);
            };

            // The bytes of [lo, lo + 16) an access to [accessLo, accessHi) touches.
            const auto touchedBytes = [](const uint64_t lo, const uint64_t accessLo, const uint64_t accessHi) -> uint32_t {
                const uint64_t from = std::max(lo, accessLo);
                const uint64_t to   = std::min(lo + 16, accessHi);
                if (from >= to)
                    return 0;
                const uint32_t width = static_cast<uint32_t>(to - from);
                return ((1u << width) - 1) << (from - lo);
            };

            for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
            {
                const MicroInstrRef      ref  = it.current;
                const MicroInstr&        inst = *it;
                const MicroInstrDef&     info = MicroInstr::info(inst.op);
                const MicroInstrOperand* ops  = inst.ops(operands);

                if (inst.op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                    info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                {
                    pendingStores.clear();
                    onEntryLine = false;
                    continue;
                }

                // Escapes first: the instruction that hands an address out can
                // also read through it.
                if (onEntryLine)
                {
                    for (size_t i = 0; i < varRanges.size(); ++i)
                        escapedNow[i] |= varRanges[i].firstEscape == ref ? 1 : 0;
                    unknownEscapedNow |= unknownFirstEscape == ref;
                }

                if (const SlotAccess* const* found = accessOf.find(ref.get()))
                {
                    const SlotAccess& acc       = **found;
                    const uint64_t    accessLo  = acc.offset;
                    const uint64_t    accessHi  = acc.offset + getNumBytes(acc.bits);
                    const bool        pureStore = inst.op == MicroInstrOpcode::LoadMemReg || inst.op == MicroInstrOpcode::LoadMemImm || inst.op == MicroInstrOpcode::StoreVecMemReg;
                    for (size_t i = 0; i < pendingStores.size();)
                    {
                        PendingStore&  pendingStore = pendingStores[i];
                        const uint32_t touched      = touchedBytes(pendingStore.lo, accessLo, accessHi) & pendingStore.uncovered;
                        if (touched && !pureStore)
                        {
                            pendingStores.erase(pendingStores.begin() + i);
                            continue;
                        }
                        if (touched)
                        {
                            pendingStore.uncovered &= ~touched;
                            if (!pendingStore.uncovered)
                            {
                                deadStores.push_back(pendingStore.ref);
                                pendingStores.erase(pendingStores.begin() + i);
                                continue;
                            }
                        }
                        ++i;
                    }

                    const uint64_t width = accessHi - accessLo;
                    if (pureStore && width <= 16 && pendingStores.size() < K_MAX_PENDING)
                    {
                        PendingStore pendingStore;
                        pendingStore.ref       = ref;
                        pendingStore.lo        = accessLo;
                        pendingStore.uncovered = (1u << width) - 1;
                        pendingStore.object    = objectOf(accessLo, accessHi);
                        pendingStore.onEntry   = onEntryLine;
                        pendingStores.push_back(pendingStore);
                    }
                    continue;
                }

                if (pendingStores.empty() || !ops)
                    continue;

                // A read the analysis could not place. Stores through other
                // pointers read nothing.
                uint8_t    baseIndex = 0;
                const bool viaBase   = MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst.op, info);
                bool       reads     = false;
                if (viaBase)
                    reads = inst.op != MicroInstrOpcode::LoadMemReg && inst.op != MicroInstrOpcode::LoadMemImm &&
                            inst.op != MicroInstrOpcode::StoreVecMemReg && inst.op != MicroInstrOpcode::LoadAmcMemReg &&
                            inst.op != MicroInstrOpcode::LoadAmcMemImm;
                else
                    reads = inst.op == MicroInstrOpcode::Pop || inst.op == MicroInstrOpcode::LoadRegTlsSlot ||
                            inst.op == MicroInstrOpcode::LoadRegThreadMem ||
                            inst.op == MicroInstrOpcode::SanityInvalidate || inst.op == MicroInstrOpcode::Breakpoint;
                if (!reads)
                    continue;

                const bool plainLoad = inst.op == MicroInstrOpcode::LoadRegMem || inst.op == MicroInstrOpcode::LoadVecRegMem ||
                                       inst.op == MicroInstrOpcode::LoadSignedExtRegMem || inst.op == MicroInstrOpcode::LoadZeroExtRegMem;
                if (plainLoad && std::ranges::binary_search(dataReads, ref.get()))
                    continue;

                const MicroReg base         = viaBase ? ops[baseIndex].reg : MicroReg::invalid();
                const bool     framePointer = !base.isValid() || isFrameRegister(base) || isTracked(base) || base == stackPointer;
                if (framePointer)
                    pendingStores.clear();
                else
                {
                    // A branch does not expose the frame. After leaving the
                    // entry line, keep the same proof until an actual escape
                    // can reach this read, including one on a previous iteration.
                    if (std::ranges::any_of(pendingStores, reachableByUnknownPointer) && !framePrivateAt(ref))
                    {
                        const auto removed = std::ranges::remove_if(pendingStores, reachableByUnknownPointer);
                        pendingStores.resize(static_cast<size_t>(removed.begin() - pendingStores.begin()));
                    }
                }
            }

            // The stores go, and so do their accesses: what the slots still
            // see is what the rest of this round rewrites.
            if (!deadStores.empty())
            {
                FlatKeySet erased;
                for (const MicroInstrRef deadStore : deadStores)
                {
                    erased.insert(deadStore.get());
                    storage.erase(deadStore);
                }
                for (auto& [offset, slot] : slots)
                {
                    SmallVector<SlotAccess> live;
                    for (const SlotAccess& acc : slot.accesses)
                    {
                        if (!erased.contains(acc.ref.get()))
                            live.push_back(acc);
                    }
                    slot.accesses = std::move(live);
                    slot.hasWrite = std::ranges::any_of(slot.accesses, [](const SlotAccess& acc) { return acc.isWrite; });
                }
                std::erase_if(slots, [](const auto& entry) { return entry.second.accesses.empty(); });
                context.builder->invalidateControlFlowGraph();
                erasedDeadStores = true;
            }
        }
    }

    // ---- Decide candidate offsets: consistent b32/b64 width, a single
    //      register class (all-int or all-float), a write, and no overlap with
    //      any other accessed slot. ----
    SmallVector<Promotion> promotions;

    auto overlapsPoisonedVariable = [&](const uint64_t lo, const uint64_t hi) -> bool {
        if (hi <= lo)
            return true;
        for (const auto& [wrapLo, wrapHi] : wrappingRanges)
            if (lo < wrapHi || wrapLo < hi)
                return true;
        // Frame objects are disjoint and arrive in offset order. Skip every
        // object ending before this slot, then inspect only starts in its span.
        auto range = std::ranges::upper_bound(varRanges, lo, {}, &FrameVarRange::hi);
        for (; range != varRanges.end() && range->lo < hi; ++range)
        {
            if (range->poisoned)
                return true;
        }
        return false;
    };

    auto insideKnownVariable = [&](const uint64_t lo, const uint64_t hi) -> bool {
        const auto range = std::ranges::upper_bound(varRanges, lo, {}, &FrameVarRange::hi);
        return range != varRanges.end() && lo >= range->lo && hi <= range->hi;
    };

    // A direct SP access to a known local is not an outgoing argument. Its
    // displacement and every derived address were checked above; ordinary
    // object escape and overlap checks still decide whether it can promote.
    for (auto& [offset, slot] : slots)
    {
        if (!slot.stackPointerAccess)
            continue;
        ensureVarRangesReady();
        if (slot.maxAccessEnd > offset && insideKnownVariable(offset, slot.maxAccessEnd))
            slot.stackPointerAccess = false;
    }

    // ---- Store a record copied whole where the copy goes. ----
    //
    // A record returned by value is assembled in a frame temporary - a clear,
    // then one store per field - and then copied to the caller's memory in
    // 16-byte chunks. Each chunk load reads narrower stores it cannot be
    // forwarded from, and waits for them to retire. When the copy is the only
    // read of those bytes and the stores that wrote them precede it on the
    // same straight line, the stores can write the destination instead: each
    // one moves to the copy with its offset rebased, and the copy disappears.
    // Their values are registers nothing redefines up to the copy, and no
    // other instruction can write an object whose address never escapes, so
    // the destination receives the same bytes in the same order. Bytes of a
    // local variable that nothing writes are padding: the destination keeps
    // its own instead of receiving the frame's.
    {
        struct RecordCopy
        {
            MicroInstrRef              load  = MicroInstrRef::invalid();
            MicroInstrRef              store = MicroInstrRef::invalid();
            SmallVector<MicroInstrRef> fieldStores;
            SmallVector<uint64_t>      fieldOffsets;
        };
        SmallVector<RecordCopy>    copies;
        SmallVector<MicroInstrRef> claimed;

        FlatKeyMap<const SlotAccess*> accessOf;
        for (const auto& [offset, slot] : slots)
        {
            for (const SlotAccess& acc : slot.accesses)
                accessOf.getOrInsert(acc.ref.get()) = &acc;
        }

        for (const auto& [offset, slot] : slots)
        {
            for (const SlotAccess& acc : slot.accesses)
            {
                if (acc.isWrite || acc.bits != MicroOpBits::B128 || slot.stackPointerAccess)
                    continue;
                const MicroInstr* load = storage.ptr(acc.ref);
                if (!load || load->op != MicroInstrOpcode::LoadRegMem || !load->ops(operands)[0].reg.isVirtualFloat() ||
                    load->ops(operands)[2].opBits != MicroOpBits::B128)
                    continue;
                const MicroReg      vector   = load->ops(operands)[0].reg;
                const MicroInstrRef storeRef = storage.findNextInstructionRef(acc.ref);
                const MicroInstr*   store    = storeRef.isValid() ? storage.ptr(storeRef) : nullptr;
                if (!store || store->op != MicroInstrOpcode::LoadMemReg || store->ops(operands)[1].reg != vector ||
                    store->ops(operands)[2].opBits != MicroOpBits::B128 || store->ops(operands)[1].reg == store->ops(operands)[0].reg)
                    continue;

                const uint64_t lo = offset;
                const uint64_t hi = offset + 16;
                if (overlapsPoisonedVariable(lo, hi) || (unknownSpaceEscaped && !insideKnownVariable(lo, hi)))
                    continue;

                // A destination in the frame must be a resolved slot clear of the source.
                const MicroReg storeBase = store->ops(operands)[0].reg;
                if (const SlotAccess* const* destination = accessOf.find(storeRef.get()))
                {
                    if ((*destination)->offset < hi && lo < (*destination)->offset + 16)
                        continue;
                }
                else if (isFrameRegister(storeBase) || addrRegOffset.find(storeBase.packed))
                {
                    continue;
                }
                if (MicroPassHelpers::isRegisterLiveAfterInstruction(context, storeRef, vector))
                    continue;

                // Walk back over the straight line to the stores that define the 16 bytes.
                RecordCopy            copy;
                SmallVector<MicroReg> redefined;
                redefined.push_back(vector);
                uint32_t      covered = 0;
                bool          usable  = true;
                MicroInstrRef ref     = storage.findPreviousInstructionRef(acc.ref);
                for (uint32_t steps = 0; usable && covered != 0xFFFF; ++steps)
                {
                    const MicroInstr* inst = ref.isValid() ? storage.ptr(ref) : nullptr;
                    if (!inst || steps >= MicroOptimizationLimits::MemToReg::K_MAX_PENDING)
                        break;
                    const MicroInstrDef&     info = MicroInstr::info(inst->op);
                    const MicroInstrOperand* ops  = inst->ops(operands);
                    if (inst->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                        info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                        break;

                    if (const SlotAccess* const* found = accessOf.find(ref.get()))
                    {
                        const SlotAccess& field   = **found;
                        const uint64_t    fieldHi = field.offset + getNumBytes(field.bits);
                        if (field.isWrite && fieldHi > lo && field.offset < hi)
                        {
                            const bool storesReg = inst->op == MicroInstrOpcode::LoadMemReg && ops[1].reg.isVirtual() &&
                                                   std::ranges::find(redefined, ops[1].reg) == redefined.end();
                            const bool storesImm = inst->op == MicroInstrOpcode::LoadMemImm;
                            if ((!storesReg && !storesImm) || field.offset < lo || fieldHi > hi)
                            {
                                usable = false;
                                break;
                            }
                            const uint32_t width = static_cast<uint32_t>(fieldHi - field.offset);
                            covered |= (width >= 16 ? 0xFFFFu : ((1u << width) - 1)) << (field.offset - lo);
                            copy.fieldStores.push_back(ref);
                            copy.fieldOffsets.push_back(field.offset - lo);
                        }
                    }

                    if (ops)
                    {
                        const auto modes = info.resolvedRegModes(ops);
                        for (size_t i = 0; i < modes.size(); ++i)
                        {
                            if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                                redefined.push_back(ops[i].reg);
                        }
                    }
                    if (covered != 0xFFFF)
                        ref = storage.findPreviousInstructionRef(ref);
                }
                // Bytes no store wrote are padding the copy carries from the
                // frame: a local variable nothing else writes holds no value there.
                if (!usable || copy.fieldStores.empty() || (covered != 0xFFFF && !insideKnownVariable(lo, hi)))
                    continue;

                // The copy must be the only read of these bytes, and the stores their only writers.
                visitOverlappingSlots(lo, hi, [&](const uint64_t other, const SlotInfo& otherSlot) {
                    for (const SlotAccess& inner : otherSlot.accesses)
                    {
                        if (other + getNumBytes(inner.bits) <= lo || other >= hi || inner.ref == acc.ref)
                            continue;
                        if (otherSlot.stackPointerAccess || std::ranges::find(copy.fieldStores, inner.ref) == copy.fieldStores.end())
                        {
                            usable = false;
                            break;
                        }
                    }
                    if (!usable)
                        return false;
                    return true;
                });
                if (!usable)
                    continue;

                // A chain of copies moves one link per round.
                const auto isClaimed = [&](const MicroInstrRef r) {
                    return std::ranges::find(claimed, r) != claimed.end();
                };
                if (isClaimed(acc.ref) || isClaimed(storeRef) || std::ranges::any_of(copy.fieldStores, isClaimed))
                    continue;
                claimed.push_back(acc.ref);
                claimed.push_back(storeRef);
                for (const MicroInstrRef fieldStore : copy.fieldStores)
                    claimed.push_back(fieldStore);

                copy.load  = acc.ref;
                copy.store = storeRef;
                copies.push_back(std::move(copy));
            }
        }

        if (!copies.empty())
        {
            for (const RecordCopy& copy : copies)
            {
                const MicroInstr*        store      = storage.ptr(copy.store);
                const MicroInstrOperand* storeOps   = store->ops(operands);
                const MicroReg           base       = storeOps[0].reg;
                const uint64_t           baseOffset = storeOps[3].valueU64;

                // The walk found the stores last first; they keep their order.
                for (size_t i = copy.fieldStores.size(); i-- > 0;)
                {
                    MicroInstr*          field               = storage.ptr(copy.fieldStores[i]);
                    const MicroInstrDef& info                = MicroInstr::info(field->op);
                    MicroInstrOperand*   ops                 = field->ops(operands);
                    ops[info.memBaseOperandIndex].reg        = base;
                    ops[info.memOffsetOperandIndex].valueU64 = baseOffset + copy.fieldOffsets[i];
                    storage.moveBefore(copy.fieldStores[i], copy.store);
                }

                storage.erase(copy.load);
                storage.erase(copy.store);
            }

            return finish();
        }
    }

    // ---- Split a record copied in and out whole into the fields the function uses. ----
    //
    // A local struct initialized from memory and written back is copied in 16-byte
    // chunks, while the body reads and writes its fields at their own widths. The
    // chunk and the fields disagree on width, so the object stays in the frame and a
    // loop that updates two fields reloads and stores both on every trip: the
    // arithmetic registers of a decoding engine, an iterator's cursor and limit.
    //
    // When every 16-byte access to the chunk is such a copy to or from memory the
    // frame does not reach, and every other access is a scalar inside it, each copy
    // becomes one scalar load and store per piece. The pieces are the scalars the body
    // uses; bytes between them are copied too, so the whole chunk still moves. The next
    // sweep promotes each piece, which now has one width.
    if (hasVectorWrite)
    {
        struct PieceCopy
        {
            MicroInstrRef vector    = MicroInstrRef::invalid();
            MicroInstrRef partner   = MicroInstrRef::invalid();
            bool          intoFrame = true;
        };
        struct RecordSplit
        {
            uint64_t                                      lo = 0;
            SmallVector<std::pair<uint64_t, uint32_t>, 8> pieces;
            SmallVector<PieceCopy, 4>                     copies;
        };
        SmallVector<RecordSplit> recordSplits;
        SmallVector<uint64_t>    handled;

        const auto isPlainMemoryBase = [&](const MicroReg reg) {
            return reg.isVirtualInt() && !isTracked(reg) && reg != frameBase && reg != stackPointer;
        };

        for (const auto& [offset, slot] : slots)
        {
            for (const SlotAccess& acc : slot.accesses)
            {
                if (acc.bits != MicroOpBits::B128 || recordSplits.size() >= 4 || std::ranges::find(handled, acc.offset) != handled.end())
                    continue;
                const uint64_t lo = acc.offset;
                const uint64_t hi = lo + getNumBytes(MicroOpBits::B128);
                handled.push_back(lo);
                if (overlapsPoisonedVariable(lo, hi) || (unknownSpaceEscaped && !insideKnownVariable(lo, hi)))
                    continue;

                RecordSplit split;
                split.lo = lo;
                SmallVector<std::pair<uint64_t, uint32_t>, 8> scalars;
                bool                                          usable  = true;
                bool                                          hasRead = false;
                uint64_t                                      usedHi  = lo;
                visitOverlappingSlots(lo, hi, [&](const uint64_t, const SlotInfo& otherSlot) {
                    if (otherSlot.stackPointerAccess)
                    {
                        usable = false;
                        return false;
                    }
                    for (const SlotAccess& inner : otherSlot.accesses)
                    {
                        const uint64_t width   = getNumBytes(inner.bits);
                        const uint64_t innerHi = inner.offset + width;
                        if (innerHi <= lo || inner.offset >= hi)
                            continue;
                        if (inner.offset < lo || innerHi > hi)
                        {
                            usable = false;
                            break;
                        }
                        if (inner.bits == MicroOpBits::B128)
                        {
                            if (inner.offset != lo)
                            {
                                usable = false;
                                break;
                            }
                            const MicroInstr*        vectorInst = storage.ptr(inner.ref);
                            const MicroInstrOperand* vectorOps  = vectorInst ? vectorInst->ops(operands) : nullptr;
                            if (!vectorInst || !vectorOps)
                            {
                                usable = false;
                                break;
                            }
                            PieceCopy copy;
                            copy.vector    = inner.ref;
                            copy.intoFrame = inner.isWrite;
                            if (inner.isWrite)
                            {
                                if ((vectorInst->op != MicroInstrOpcode::LoadMemReg && vectorInst->op != MicroInstrOpcode::StoreVecMemReg) ||
                                    !vectorOps[1].reg.isVirtualFloat())
                                {
                                    usable = false;
                                    break;
                                }
                                const MicroInstrRef loadRef = storage.findPreviousInstructionRef(inner.ref);
                                const MicroInstr*   load    = loadRef.isValid() ? storage.ptr(loadRef) : nullptr;
                                const auto*         loadOps = load ? load->ops(operands) : nullptr;
                                if (!load || !loadOps || load->op != MicroInstrOpcode::LoadRegMem || loadOps[0].reg != vectorOps[1].reg ||
                                    loadOps[2].opBits != MicroOpBits::B128 || !isPlainMemoryBase(loadOps[1].reg) ||
                                    MicroPassHelpers::isRegisterLiveAfterInstruction(context, inner.ref, vectorOps[1].reg))
                                {
                                    usable = false;
                                    break;
                                }
                                copy.partner = loadRef;
                            }
                            else
                            {
                                if (vectorInst->op != MicroInstrOpcode::LoadRegMem || !vectorOps[0].reg.isVirtualFloat())
                                {
                                    usable = false;
                                    break;
                                }
                                const MicroInstrRef storeRef = storage.findNextInstructionRef(inner.ref);
                                const MicroInstr*   store    = storeRef.isValid() ? storage.ptr(storeRef) : nullptr;
                                const auto*         storeOps = store ? store->ops(operands) : nullptr;
                                if (!store || !storeOps ||
                                    (store->op != MicroInstrOpcode::LoadMemReg && store->op != MicroInstrOpcode::StoreVecMemReg) ||
                                    storeOps[1].reg != vectorOps[0].reg || storeOps[2].opBits != MicroOpBits::B128 ||
                                    !isPlainMemoryBase(storeOps[0].reg) ||
                                    MicroPassHelpers::isRegisterLiveAfterInstruction(context, storeRef, vectorOps[0].reg))
                                {
                                    usable = false;
                                    break;
                                }
                                copy.partner = storeRef;
                                hasRead      = true;
                            }
                            split.copies.push_back(copy);
                            continue;
                        }
                        if (width != 1 && width != 2 && width != 4 && width != 8)
                        {
                            usable = false;
                            break;
                        }
                        usedHi     = std::max(usedHi, innerHi);
                        bool known = false;
                        for (const auto& [scalarOffset, scalarWidth] : scalars)
                        {
                            const bool overlap = inner.offset < scalarOffset + scalarWidth && scalarOffset < innerHi;
                            if (scalarOffset == inner.offset && scalarWidth == width)
                                known = true;
                            else if (overlap)
                                usable = false;
                        }
                        if (!usable)
                            break;
                        if (!known)
                            scalars.emplace_back(inner.offset, static_cast<uint32_t>(width));
                    }
                    return usable;
                });

                // The narrowing below already handles a chunk only read within its first bytes.
                if (!usable || scalars.empty() || split.copies.empty() || (!hasRead && usedHi - lo <= 8))
                    continue;

                std::ranges::sort(scalars);
                uint64_t   cursor = lo;
                const auto fill   = [&](const uint64_t to) {
                    while (cursor < to)
                    {
                        uint32_t width = 8;
                        while (width > 1 && ((cursor - lo) % width != 0 || cursor + width > to))
                            width /= 2;
                        split.pieces.emplace_back(cursor, width);
                        cursor += width;
                    }
                };
                for (const auto& [scalarOffset, scalarWidth] : scalars)
                {
                    fill(scalarOffset);
                    split.pieces.emplace_back(scalarOffset, scalarWidth);
                    cursor = scalarOffset + scalarWidth;
                }
                fill(hi);
                if (split.pieces.size() > 8)
                    continue;
                recordSplits.push_back(std::move(split));
            }
        }

        if (!recordSplits.empty())
        {
            uint32_t nextIntReg = std::max<uint32_t>(1, context.builder->nextVirtualIntRegIndexHint());
            for (const MicroInstr& inst : storage.view())
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (!ops)
                    continue;
                const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] != MicroInstrRegMode::None && ops[i].reg.isVirtualInt() && ops[i].reg.index() < MicroReg::K_MAX_INDEX)
                        nextIntReg = std::max(nextIntReg, ops[i].reg.index() + 1);
                }
            }

            for (const RecordSplit& split : recordSplits)
            {
                for (const PieceCopy& copy : split.copies)
                {
                    // The memory side of the copy: its base and displacement.
                    const MicroInstr*        memoryInst = storage.ptr(copy.partner);
                    const MicroInstrOperand* memoryOps  = memoryInst->ops(operands);
                    const MicroReg           base       = copy.intoFrame ? memoryOps[1].reg : memoryOps[0].reg;
                    const uint64_t           disp       = memoryOps[3].valueU64;
                    for (const auto& [pieceOffset, pieceWidth] : split.pieces)
                    {
                        const MicroOpBits bits   = microOpBitsFromChunkSize(pieceWidth);
                        const MicroReg    scalar = MicroReg::virtualIntReg(nextIntReg++);

                        const uint64_t frameOffset = pieceOffset;
                        const uint64_t memOffset   = disp + (pieceOffset - split.lo);

                        MicroInstrOperand loadOps[4]  = {};
                        MicroInstrOperand storeOps[4] = {};
                        // Load from the source side, store to the destination side.
                        const MicroInstrRef beforeRef = copy.intoFrame ? copy.vector : copy.partner;
                        loadOps[0].reg                = scalar;
                        loadOps[1].reg                = copy.intoFrame ? base : frameBase;
                        loadOps[2].opBits             = bits;
                        loadOps[3].valueU64           = copy.intoFrame ? memOffset : frameOffset;
                        storeOps[0].reg               = copy.intoFrame ? frameBase : base;
                        storeOps[1].reg               = scalar;
                        storeOps[2].opBits            = bits;
                        storeOps[3].valueU64          = copy.intoFrame ? frameOffset : memOffset;
                        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::LoadRegMem, loadOps);
                        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::LoadMemReg, storeOps);
                    }
                    storage.erase(copy.vector);
                    storage.erase(copy.partner);
                }
            }

            return finish();
        }
    }

    // ---- Narrow a vector write to the bytes something reads. ----
    //
    // A struct is cleared and copied in 16-byte chunks whatever its fields, so
    // the chunk that holds a trailing `bool` beside fifteen bytes of padding is
    // written by a vector store and read back by a byte load. That width
    // disagreement keeps the slot in memory, and the byte stored into a cleared
    // chunk that is then copied as a whole is a 16-byte load over a narrower
    // store: the load waits for the store to retire instead of being forwarded.
    // An inlined callee returning `{value, valid}` pays that on every call.
    //
    // Bytes no access reads are dead: the frame is private to the function, and
    // an escape poisons the object it exposes. So a 16-byte write whose bytes
    // are read only within a leading 1, 2, 4 or 8 bytes becomes a write of that
    // width: an immediate zero for a clear, the low part of the vector register
    // otherwise, or a narrow load of the source when the vector is a copy loaded
    // just before and dead after. The slot then has one width, and the next
    // sweep promotes it.
    if (hasVectorWrite)
    {
        struct VectorNarrowing
        {
            MicroInstrRef ref   = MicroInstrRef::invalid();
            uint64_t      bytes = 0;
            // The load that fills the stored vector just before the store,
            // when nothing reads the vector after it.
            MicroInstrRef copyLoad = MicroInstrRef::invalid();
        };
        SmallVector<VectorNarrowing> narrowings;
        for (const auto& [offset, slot] : slots)
        {
            for (const SlotAccess& acc : slot.accesses)
            {
                if (!acc.isWrite || acc.bits != MicroOpBits::B128)
                    continue;
                const MicroInstr* write = storage.ptr(acc.ref);
                if (!write || (write->op != MicroInstrOpcode::LoadMemReg && write->op != MicroInstrOpcode::StoreVecMemReg) ||
                    !write->ops(operands)[1].reg.isVirtualFloat())
                    continue;

                const uint64_t lo          = offset;
                const uint64_t hi          = offset + getNumBytes(MicroOpBits::B128);
                uint64_t       usedHi      = lo;
                bool           usable      = true;
                bool           lowDword    = false;
                bool           laneCarrier = true;
                visitOverlappingSlots(lo, hi, [&](const uint64_t other, const SlotInfo& otherSlot) {
                    if (otherSlot.stackPointerAccess)
                    {
                        usable = false;
                        return false;
                    }
                    for (const SlotAccess& inner : otherSlot.accesses)
                    {
                        const uint64_t innerHi = other + getNumBytes(inner.bits);
                        if (innerHi <= lo || other >= hi)
                            continue;
                        // A read-modify-write reads the bytes it writes.
                        const MicroInstr* innerInst = storage.ptr(inner.ref);
                        if (laneCarrier && inner.ref != acc.ref)
                        {
                            laneCarrier = other == lo && !inner.isWrite && (inner.bits == MicroOpBits::B32 || inner.bits == MicroOpBits::B64) &&
                                          innerInst && innerInst->op == MicroInstrOpcode::LoadRegMem && innerInst->ops(operands)[0].reg.isAnyInt();
                            lowDword |= laneCarrier && inner.bits == MicroOpBits::B32;
                        }
                        const bool reads = !inner.isWrite ||
                                           (innerInst && (innerInst->op == MicroInstrOpcode::OpBinaryMemReg ||
                                                          innerInst->op == MicroInstrOpcode::OpBinaryMemImm ||
                                                          innerInst->op == MicroInstrOpcode::OpUnaryMem));
                        if (!reads)
                            continue;
                        if (other < lo)
                        {
                            usable = false;
                            break;
                        }
                        usedHi = std::max(usedHi, innerHi);
                    }
                    if (!usable)
                        return false;
                    return true;
                });

                const uint64_t used = usedHi - lo;
                if (!usable || used > 8 || overlapsPoisonedVariable(lo, hi) || (unknownSpaceEscaped && !insideKnownVariable(lo, hi)))
                    continue;
                // Mixed low dword and qword reads can keep this vector in a register.
                // Narrowing the write to B64 first would block that promotion.
                if (laneCarrier && lowDword && used == 8)
                    continue;
                VectorNarrowing narrowing;
                narrowing.ref   = acc.ref;
                narrowing.bytes = used ? std::bit_ceil(used) : 0;

                const MicroReg      vector  = write->ops(operands)[1].reg;
                const MicroInstrRef loadRef = storage.findPreviousInstructionRef(acc.ref);
                const MicroInstr*   load    = loadRef.isValid() ? storage.ptr(loadRef) : nullptr;
                if (narrowing.bytes && load && load->op == MicroInstrOpcode::LoadRegMem && load->ops(operands)[0].reg == vector &&
                    load->ops(operands)[2].opBits == MicroOpBits::B128 && !load->ops(operands)[1].reg.isInstructionPointer() &&
                    !MicroPassHelpers::isRegisterLiveAfterInstruction(context, acc.ref, vector))
                    narrowing.copyLoad = loadRef;
                narrowings.push_back(narrowing);
            }
        }

        if (!narrowings.empty())
        {
            uint32_t nextIntReg = std::max<uint32_t>(1, context.builder->nextVirtualIntRegIndexHint());
            for (const MicroInstr& inst : storage.view())
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (!ops)
                    continue;
                const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] != MicroInstrRegMode::None && ops[i].reg.isVirtualInt() && ops[i].reg.index() < MicroReg::K_MAX_INDEX)
                        nextIntReg = std::max(nextIntReg, ops[i].reg.index() + 1);
                }
            }

            for (const VectorNarrowing& narrowing : narrowings)
            {
                if (!narrowing.bytes)
                {
                    storage.erase(narrowing.ref);
                    continue;
                }

                MicroInstr*        write    = storage.ptr(narrowing.ref);
                MicroInstrOperand* writeOps = write->ops(operands);
                const MicroReg     vector   = writeOps[1].reg;
                const MicroOpBits  bits     = microOpBitsFromChunkSize(static_cast<uint32_t>(narrowing.bytes));
                if (isZeroedVectorRegister(storage, operands, narrowing.ref, vector))
                {
                    MicroInstrOperand storeOps[4] = {};
                    storeOps[0].reg               = writeOps[0].reg;
                    storeOps[1].opBits            = bits;
                    storeOps[2].valueU64          = writeOps[3].valueU64;
                    storeOps[3].setImmediateValue(ApInt(uint64_t{0}, getNumBits(bits)));
                    storage.insertSyntheticBefore(operands, narrowing.ref, MicroInstrOpcode::LoadMemImm, storeOps);
                    storage.erase(narrowing.ref);
                    continue;
                }

                const MicroReg scalar = MicroReg::virtualIntReg(nextIntReg++);

                // A copy loads the vector right before storing it: load only the bytes kept.
                if (narrowing.copyLoad.isValid())
                {
                    MicroInstr*        load    = storage.ptr(narrowing.copyLoad);
                    MicroInstrOperand* loadOps = load->ops(operands);
                    if (narrowing.bytes >= 4)
                    {
                        loadOps[0].reg    = scalar;
                        loadOps[2].opBits = bits;
                    }
                    else
                    {
                        MicroInstrOperand extendOps[5];
                        extendOps[0].reg      = scalar;
                        extendOps[1].reg      = loadOps[1].reg;
                        extendOps[2].opBits   = MicroOpBits::B32;
                        extendOps[3].opBits   = bits;
                        extendOps[4].valueU64 = loadOps[3].valueU64;
                        load->opsRef          = operands.append(extendOps);
                        load->op              = MicroInstrOpcode::LoadZeroExtRegMem;
                        load->numOperands     = 5;
                    }
                }
                else
                {
                    MicroInstrOperand moveOps[3];
                    moveOps[0].reg    = scalar;
                    moveOps[1].reg    = vector;
                    moveOps[2].opBits = narrowing.bytes == 8 ? MicroOpBits::B64 : MicroOpBits::B32;
                    storage.insertDerivedBefore(operands, narrowing.ref, MicroInstrOpcode::LoadRegReg, moveOps);
                }

                write              = storage.ptr(narrowing.ref);
                writeOps           = write->ops(operands);
                writeOps[1].reg    = scalar;
                writeOps[2].opBits = bits;
                write->op          = MicroInstrOpcode::LoadMemReg;
            }

            return finish();
        }
    }

    // ---- Scalarize a vector zero-fill over narrowly-used slots. ----
    //
    // A local array is zero-initialized with 16-byte stores of a cleared vector
    // register, whatever its element width. Every element then carries both
    // that B128 write and its own narrow accesses, and a wider WRITE
    // disqualifies the slot (see the width-disagreement rule below), so the
    // whole array stays in memory and pays a load and a store per operation.
    //
    // The fill becomes one immediate store per element when the sixteen bytes
    // it covers are otherwise used only as scalars of one width, each starting
    // on its own element boundary - which is what says the object is an array
    // of scalars and not a vector. Promotion then happens on the next sweep of
    // the pre-RA loop, from a slot map with no width disagreement left.
    //
    // Only the zero fill is split. A whole-object copy is the other vector
    // access such an array sees, and splitting it means rebuilding the loaded
    // value element by element, which this does not attempt.
    if (hasVectorWrite)
    {
        SmallVector<std::pair<MicroInstrRef, std::pair<uint64_t, uint64_t>>> fills;
        for (const auto& [offset, slot] : slots)
        {
            for (const SlotAccess& acc : slot.accesses)
            {
                if (!acc.isWrite || acc.bits != MicroOpBits::B128)
                    continue;
                const MicroInstr* fill = storage.ptr(acc.ref);
                if (!fill || (fill->op != MicroInstrOpcode::LoadMemReg && fill->op != MicroInstrOpcode::StoreVecMemReg))
                    continue;
                if (!isZeroedVectorRegister(storage, operands, acc.ref, fill->ops(operands)[1].reg))
                    continue;

                const uint64_t lo           = offset;
                const uint64_t hi           = offset + getNumBytes(MicroOpBits::B128);
                uint64_t       elementBytes = 0;
                bool           uniform      = true;
                visitOverlappingSlots(lo, hi, [&](const uint64_t other, const SlotInfo& otherSlot) {
                    if (otherSlot.stackPointerAccess)
                        uniform = false;
                    for (const SlotAccess& inner : otherSlot.accesses)
                    {
                        if (inner.ref == acc.ref)
                            continue;
                        const uint64_t width = getNumBytes(inner.bits);
                        if (width != 4 && width != 8)
                            uniform = false;
                        else if (!elementBytes)
                            elementBytes = width;
                        else if (elementBytes != width)
                            uniform = false;
                        if (!uniform || other + width > hi || (other - lo) % width != 0)
                        {
                            uniform = false;
                            break;
                        }
                    }
                    if (!uniform)
                        return false;
                    return true;
                });
                if (!uniform || !elementBytes ||
                    overlapsPoisonedVariable(lo, hi) || (unknownSpaceEscaped && !insideKnownVariable(lo, hi)))
                    continue;

                fills.emplace_back(acc.ref, std::make_pair(offset, elementBytes));
            }
        }

        if (!fills.empty())
        {
            for (const auto& [fillRef, shape] : fills)
            {
                const auto [offset, elementBytes] = shape;
                const MicroOpBits bits            = elementBytes == 8 ? MicroOpBits::B64 : MicroOpBits::B32;
                const uint64_t    count           = getNumBytes(MicroOpBits::B128) / elementBytes;
                for (uint64_t i = 0; i < count; ++i)
                {
                    MicroInstrOperand storeOps[4] = {};
                    // The collected offset is relative to the frame, even
                    // when the original fill used a derived address register.
                    storeOps[0].reg      = frameBase;
                    storeOps[1].opBits   = bits;
                    storeOps[2].valueU64 = offset + i * elementBytes;
                    storeOps[3].setImmediateValue(ApInt(uint64_t{0}, getNumBits(bits)));
                    storage.insertSyntheticBefore(operands, fillRef, MicroInstrOpcode::LoadMemImm, storeOps);
                }
                storage.erase(fillRef);
            }

            context.passChanged = true;
            return Result::Continue;
        }
    }

    for (auto& [offset, slot] : slots)
    {
        if (slot.accesses.empty() || !slot.hasWrite || slot.stackPointerAccess)
            continue;

        // A slot inside an escaped variable can be written behind the scalar
        // analysis's back through the escaped pointer. When an escape landed
        // outside every known variable, the whole unknown part of the frame is
        // reachable through it and only slots inside known variables remain
        // promotable.
        // All accesses have this offset. Both rejection predicates are monotonic
        // in the computed endpoint, so the largest one covers every access.
        if (overlapsPoisonedVariable(offset, slot.maxAccessEnd) || (unknownSpaceEscaped && !insideKnownVariable(offset, slot.maxAccessEnd)))
            continue;

        MicroOpBits bits = slot.accesses[0].bits;
        for (const SlotAccess& acc : slot.accesses)
        {
            if (getNumBits(acc.bits) > getNumBits(bits))
                bits = acc.bits;
        }

        bool consistent = isPromotableBits(bits);
        for (const SlotAccess& acc : slot.accesses)
        {
            if (!consistent)
                break;
            if (acc.bits == bits)
                continue;

            // One width disagreement is allowed, because it has a register form: reading the
            // low half of a vector into an integer register, which is what a lane-zero read
            // compiles to. Promoted, the pair becomes one move out of the vector register
            // instead of a sixteen-byte store followed by a narrower load of the same slot.
            // A narrower WRITE has no such form - it would have to preserve the rest of the
            // register - so it still disqualifies the slot.
            if (bits != MicroOpBits::B128 || acc.isWrite ||
                (acc.bits != MicroOpBits::B32 && acc.bits != MicroOpBits::B64))
            {
                consistent = false;
                break;
            }

            const MicroInstr*        narrowInst = storage.ptr(acc.ref);
            const MicroInstrOperand* narrowOps  = narrowInst ? narrowInst->ops(operands) : nullptr;
            if (!narrowInst || !narrowOps ||
                narrowInst->op != MicroInstrOpcode::LoadRegMem ||
                !narrowOps[0].reg.isAnyInt())
                consistent = false;
        }
        if (!consistent)
            continue;

        // Determine the slot's register class from its reg-valued accesses.
        // The operating forms (memory-operand ALU, compare, widening load,
        // vector) name the class outright and must agree. A plain load or
        // store may disagree with it: the front-end copies a scalar into a
        // local through an integer register whatever its type, so a float
        // local read as a float is written from an integer register - and a
        // scalar register copy across the classes is one `movq`, which is what
        // promotion turns the disagreeing access into. When only plain
        // accesses reach the slot, the readers name the class, so the single
        // cross-class move lands on the write, off the consumers' path.
        bool     ok               = true;
        bool     operatingKnown   = false;
        bool     operatingFloat   = false;
        uint32_t plainReadsInt    = 0;
        uint32_t plainReadsFloat  = 0;
        uint32_t plainWritesInt   = 0;
        uint32_t plainWritesFloat = 0;
        for (const SlotAccess& acc : slot.accesses)
        {
            // A narrow read of a vector slot lands in an integer register; the slot itself is
            // still a vector, so it is the full-width accesses that name the class.
            if (acc.bits != bits)
                continue;

            const MicroInstr*        inst = storage.ptr(acc.ref);
            const MicroInstrOperand* iops = inst ? inst->ops(operands) : nullptr;
            if (!iops)
            {
                ok = false;
                break;
            }
            const MicroReg valueReg = slotValueRegister(inst->op, iops);
            if (!valueReg.isValid())
                continue; // an immediate form: class resolved from the reg accesses
            const bool regFloat = valueReg.isAnyFloat();
            if (!regFloat && !valueReg.isAnyInt())
            {
                ok = false;
                break;
            }

            const bool plainScalar = (inst->op == MicroInstrOpcode::LoadRegMem || inst->op == MicroInstrOpcode::LoadMemReg) && bits < MicroOpBits::B128;
            if (plainScalar)
            {
                uint32_t& counter = acc.isWrite ? (regFloat ? plainWritesFloat : plainWritesInt) : (regFloat ? plainReadsFloat : plainReadsInt);
                ++counter;
                continue;
            }
            if (!operatingKnown)
            {
                operatingKnown = true;
                operatingFloat = regFloat;
            }
            else if (operatingFloat != regFloat)
            {
                ok = false; // mixed int/float view of the same slot
                break;
            }
        }
        if (!ok)
            continue;

        bool isFloat = false;
        if (operatingKnown)
            isFloat = operatingFloat;
        else if (plainReadsInt || plainReadsFloat)
            isFloat = plainReadsFloat >= plainReadsInt;
        else if (plainWritesInt || plainWritesFloat)
            isFloat = plainWritesFloat >= plainWritesInt;
        else
            continue;

        // The integer file has no 128-bit register to promote into.
        if (bits >= MicroOpBits::B128 && !isFloat)
            continue;

        if (isFloat)
        {
            // A float slot reached by an integer immediate in an in-place operation or a compare
            // can't be turned into a float register form, since the operation has no float
            // immediate encoding. A plain store of the bits can: it becomes a register load of
            // the same bits, which is how a zero-initialized float field of a local starts.
            bool hasImm = false;
            for (const SlotAccess& acc : slot.accesses)
            {
                const MicroInstr* inst = storage.ptr(acc.ref);
                if (inst && inst->op == MicroInstrOpcode::LoadMemImm && (bits == MicroOpBits::B32 || bits == MicroOpBits::B64))
                    continue;
                if (inst && carriesImmediateSlotWrite(inst->op))
                {
                    hasImm = true;
                    break;
                }
            }
            if (hasImm)
                continue;
        }

        promotions.push_back({offset, bits, isFloat});
    }

    SmallVector<Promotion> filtered;
    for (Promotion& p : promotions)
    {
        const uint64_t pStart         = p.offset;
        const uint64_t pEnd           = p.offset + getNumBytes(p.bits);
        bool           overlap        = false;
        const auto     inspectOverlap = [&](const uint64_t otherOffset, const SlotInfo& otherSlot) {
            if (otherOffset == p.offset || otherSlot.maxAccessEnd <= pStart || pEnd <= otherOffset)
                return true;

            // Full-vector writes can share a register with aligned lane reads.
            // Every other overlapping access, especially a partial write, must
            // retain the ordinary overlap barrier.
            bool laneReads = p.bits == MicroOpBits::B128 && otherOffset > pStart &&
                             otherSlot.maxAccessEnd <= pEnd && !otherSlot.hasWrite && !otherSlot.stackPointerAccess;
            for (const SlotAccess& acc : otherSlot.accesses)
            {
                if (!laneReads)
                    break;
                const MicroInstr* read = storage.ptr(acc.ref);

                laneReads = !acc.isWrite && (acc.bits == MicroOpBits::B32 || acc.bits == MicroOpBits::B64) &&
                            (acc.offset - pStart) % getNumBytes(acc.bits) == 0 && read &&
                            read->op == MicroInstrOpcode::LoadRegMem && read->ops(operands)[0].reg.isAnyInt();
            }
            if (!laneReads)
                return false;

            p.hasLaneReads = true;
            return true;
        };

        visitOverlappingSlots(pStart, pEnd, [&](const uint64_t otherOffset, const SlotInfo& otherSlot) {
            if (inspectOverlap(otherOffset, otherSlot))
                return true;
            overlap = true;
            return false;
        });
        if (!overlap)
            filtered.push_back(p);
    }
    promotions = std::move(filtered);
    for (const Promotion& promotion : promotions)
    {
        auto slot = slots.find(promotion.offset);
        SWC_ASSERT(slot != slots.end());
        if (slot != slots.end())
            slot->second.selectedForPromotion = true;
    }

    // ---- A word-sized object written once and read field by field. ----
    // A small aggregate passed by value arrives in one register and is spilled
    // to its home at entry, then its fields are read at their own widths, so no
    // single-width promotion applies. LLVM splits such an object into its fields
    // (SROA) and reads each as a shift and a truncation of the incoming value.
    // The same happens here: the store becomes a register copy, each field
    // offset gets one shifted copy right after it, and every read takes its
    // field from there. The store must sit on the entry straight line, so it
    // dominates every read, and nothing else may write the word.
    struct FieldSplit
    {
        uint64_t                offset   = 0;
        MicroInstrRef           writeRef = MicroInstrRef::invalid();
        SmallVector<SlotAccess> reads;
    };
    SmallVector<FieldSplit> splits;
    // A split needs a word store and a narrower field reader. Without both,
    // no candidate can use instruction ordinals or the entry boundary.
    if (hasFieldSplitWrite && hasNarrowFieldRead)
    {
        std::optional<FlatKeyMap<uint32_t>> position;
        uint32_t                            entryEnd        = std::numeric_limits<uint32_t>::max();
        const auto                          ensurePositions = [&] {
            if (position)
                return;
            auto&    ordinals = position.emplace();
            uint32_t index    = 0;
            for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it, ++index)
            {
                ordinals.getOrInsert(it.current.get()) = index;
                const MicroInstrDef& info              = MicroInstr::info(it->op);
                if (entryEnd == std::numeric_limits<uint32_t>::max() &&
                    (it->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                     info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction)))
                    entryEnd = index;
            }
        };

        for (const auto& [offset, slot] : slots)
        {
            if (slot.stackPointerAccess)
                continue;

            const SlotAccess* write  = nullptr;
            bool              usable = true;
            for (const SlotAccess& acc : slot.accesses)
            {
                if (!acc.isWrite)
                    continue;
                if (write)
                {
                    usable = false;
                    break;
                }
                write = &acc;
            }
            if (!usable || !write || write->bits != MicroOpBits::B64)
                continue;
            const MicroInstr* writeInst = storage.ptr(write->ref);
            if (!writeInst || writeInst->op != MicroInstrOpcode::LoadMemReg || !writeInst->ops(operands)[1].reg.isAnyInt())
                continue;
            ensurePositions();
            const uint32_t writePos = position->getOrInsert(write->ref.get());
            const uint64_t end      = offset + 8;
            if (writePos >= entryEnd || overlapsPoisonedVariable(offset, end) || (unknownSpaceEscaped && !insideKnownVariable(offset, end)))
                continue;

            FieldSplit split;
            split.offset   = offset;
            split.writeRef = write->ref;
            bool narrow    = false;
            visitOverlappingSlots(offset, end, [&](const uint64_t other, const SlotInfo& otherSlot) {
                if (other < offset || otherSlot.maxAccessEnd > end || (other != offset && otherSlot.hasWrite) || otherSlot.stackPointerAccess)
                {
                    usable = false;
                    return false;
                }
                for (const SlotAccess& acc : otherSlot.accesses)
                {
                    if (acc.ref == write->ref)
                        continue;
                    const MicroInstr* read = storage.ptr(acc.ref);
                    if (acc.isWrite || !read || !isFieldReadOp(read->op) || position->getOrInsert(acc.ref.get()) <= writePos)
                    {
                        usable = false;
                        break;
                    }
                    // A float field is moved out of the word by movd, or movq
                    // for a double filling it.
                    const MicroReg valueReg = slotValueRegister(read->op, read->ops(operands));
                    if (valueReg.isValid() && !valueReg.isAnyInt() &&
                        !(valueReg.isVirtualFloat() && (acc.bits == MicroOpBits::B32 || (acc.bits == MicroOpBits::B64 && other == offset))))
                    {
                        usable = false;
                        break;
                    }
                    narrow |= other != offset || acc.bits != MicroOpBits::B64;
                    split.reads.push_back(acc);
                }
                if (!usable)
                    return false;
                return true;
            });

            // A word read whole is the plain promotion's; the shifted copies go
            // right after the store, where the flags must be dead.
            if (!usable || !narrow || !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, write->ref, context.builder))
                continue;
            splits.push_back(std::move(split));
        }
    }

    // ---- A vector read lane by lane on one straight line. ----
    // `v[k]` of a local vector spills the vector and reads the lane back: a
    // 16-byte store, then narrower loads at +4, +8 or +12, which overlap the
    // vector slot and keep every access in memory. When the store is the only
    // write and every read follows it on the same straight line, the store
    // becomes a copy into a vector register and each lane comes out with a
    // shuffle that brings it to lane zero and one move to an integer register,
    // which is how LLVM extracts a lane without SSE4.1. A bitcast of a 256-bit
    // vector to two 128-bit vectors uses the same slot shape, with the upper
    // half projected by a lane permutation. A wide accumulator can be
    // updated several times: each read uses the most recent full-width write.
    struct LaneSplit
    {
        uint64_t                offset   = 0;
        MicroInstrRef           writeRef = MicroInstrRef::invalid();
        MicroOpBits             bits     = MicroOpBits::Zero;
        uint32_t                ordinal  = 0;
        SmallVector<SlotAccess> reads;
    };
    SmallVector<LaneSplit> laneSplits;
    if (hasVectorWrite)
    {
        // Instruction ordinals, and the number of block breaks before each, so a
        // read on the write's straight line is one with the same break count.
        // Built on the first slot that has the shape, since most functions with a
        // vector store have none.
        struct InstructionPosition
        {
            uint32_t ordinal = 0;
            uint32_t breaks  = 0;
        };
        std::optional<FlatKeyMap<InstructionPosition>> positions;
        const auto                                     ensureOrdinals = [&] {
            if (positions)
                return;
            auto&    ordinals = positions.emplace();
            uint32_t index    = 0;
            uint32_t breaks   = 0;
            for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it, ++index)
            {
                const MicroInstrDef& info = MicroInstr::info(it->op);
                if (it->op == MicroInstrOpcode::Label)
                    ++breaks;
                ordinals.getOrInsert(it.current.get()) = {index, breaks};
                if (info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    ++breaks;
            }
        };

        for (const auto& [offset, slot] : slots)
        {
            if (!slot.hasWrite || slot.stackPointerAccess || slot.selectedForPromotion)
                continue;

            const auto write = std::ranges::find_if(slot.accesses, &SlotAccess::isWrite);
            if (write == slot.accesses.end() || (write->bits != MicroOpBits::B128 && write->bits != MicroOpBits::B256))
                continue;
            const bool     wide = write->bits == MicroOpBits::B256;
            const uint64_t end  = offset + getNumBytes(write->bits);
            if (overlapsPoisonedVariable(offset, end) || (unknownSpaceEscaped && !insideKnownVariable(offset, end)))
                continue;

            // Only a vector some narrower read overlaps is a candidate.
            bool mayHaveNarrowRead = wide &&
                                     (std::ranges::any_of(slot.accesses, [](const SlotAccess& acc) { return !acc.isWrite && acc.bits == MicroOpBits::B128; }) ||
                                      slots.contains(offset + getNumBytes(MicroOpBits::B128)));
            if (!wide)
            {
                // Accepted B32/B64 lane reads begin at four-byte offsets
                // inside the vector, so only these three slots can qualify.
                for (uint64_t laneOffset = 4; laneOffset < getNumBytes(MicroOpBits::B128); laneOffset += 4)
                {
                    if (slots.contains(offset + laneOffset))
                    {
                        mayHaveNarrowRead = true;
                        break;
                    }
                }
            }
            if (!mayHaveNarrowRead)
                continue;

            ensureOrdinals();
            const uint32_t            writeBlock = positions->getOrInsert(write->ref.get()).breaks;
            SmallVector<LaneSplit, 2> versions;
            bool                      usable = true;
            // Each slot's accesses are collected in instruction order.
            for (const SlotAccess& acc : slot.accesses)
            {
                if (!acc.isWrite)
                    continue;
                const MicroInstr*         inst     = storage.ptr(acc.ref);
                const InstructionPosition position = positions->getOrInsert(acc.ref.get());
                if (acc.bits != write->bits || (!wide && !versions.empty()) || position.breaks != writeBlock ||
                    !inst || (inst->op != MicroInstrOpcode::LoadMemReg && inst->op != MicroInstrOpcode::StoreVecMemReg) ||
                    !inst->ops(operands)[1].reg.isVirtualFloat())
                {
                    usable = false;
                    break;
                }
                versions.push_back({offset, acc.ref, acc.bits, position.ordinal, {}});
            }
            if (!usable)
                continue;

            bool splitRead = false;
            usable         = visitOverlappingSlots(offset, end, [&](const uint64_t other, const SlotInfo& otherSlot) {
                if (other < offset || otherSlot.maxAccessEnd > end || (other != offset && otherSlot.hasWrite) || otherSlot.stackPointerAccess)
                    return false;
                for (const SlotAccess& acc : otherSlot.accesses)
                {
                    if (acc.isWrite)
                        continue;
                    const MicroInstr* read = storage.ptr(acc.ref);
                    if (!read)
                        return false;

                    const MicroReg valueReg   = slotValueRegister(read->op, read->ops(operands));
                    const uint64_t at         = other - offset;
                    const bool     vectorRead = wide && valueReg.isVirtualFloat() &&
                                            (read->op == MicroInstrOpcode::LoadVecRegMem || read->op == MicroInstrOpcode::LoadRegMem ||
                                             read->op == MicroInstrOpcode::OpBinaryRegRegMem);
                    const bool fullRead = vectorRead && acc.bits == MicroOpBits::B256 && at == 0;
                    const bool halfRead = vectorRead && acc.bits == MicroOpBits::B128 && (at == 0 || at == getNumBytes(MicroOpBits::B128));
                    const bool laneRead = !wide && isFieldReadOp(read->op) && (!valueReg.isValid() || valueReg.isAnyInt()) &&
                                          ((acc.bits == MicroOpBits::B32 && at % 4 == 0) || (acc.bits == MicroOpBits::B64 && at % 8 == 0));
                    if (!fullRead && !halfRead && !laneRead)
                        return false;

                    const InstructionPosition readPosition = positions->getOrInsert(acc.ref.get());
                    if (readPosition.breaks != writeBlock)
                        return false;
                    const auto nextWrite = std::ranges::lower_bound(versions, readPosition.ordinal, {}, &LaneSplit::ordinal);
                    if (nextWrite == versions.begin())
                        return false;
                    splitRead |= halfRead || (laneRead && at != 0);
                    (nextWrite - 1)->reads.push_back(acc);
                }
                return true;
            });

            if (usable && splitRead)
            {
                for (LaneSplit& version : versions)
                    laneSplits.push_back(std::move(version));
            }
        }
    }

    // ---- A word-sized record written field by field and read back whole. ----
    // A small aggregate returned or passed in one register is assembled in its
    // frame home: a default for the whole word, then one store per field,
    // then a load of the word - on every path that returns it. The load waits
    // on narrow stores it cannot forward from, and the stores and the load are
    // memory traffic LLVM never emits: SROA keeps such a record in one integer
    // and inserts each field with a shift and an or. The same happens here: a
    // whole store sets the word register, a field store clears the field's
    // bits and ors the shifted field in, and every read takes the word or its
    // shifted field. The clear is skipped where a forward pass over the graph
    // proves the field's bytes still zero, as they are after the declaration's
    // default, so a field costs its shift and its or. Every read and every
    // field store must find the whole word defined on every path.
    struct RecordWord
    {
        uint64_t                offset = 0;
        uint32_t                bytes  = 0;
        SmallVector<SlotAccess> accesses;
    };
    SmallVector<RecordWord> records;
    {
        // Bytes another rewrite of this round already owns.
        const auto claimed = [&](const uint64_t lo, const uint64_t hi) {
            for (const Promotion& p : promotions)
            {
                if (lo < p.offset + getNumBytes(p.bits) && p.offset < hi)
                    return true;
            }
            for (const FieldSplit& split : splits)
            {
                if (lo < split.offset + 8 && split.offset < hi)
                    return true;
            }
            for (const LaneSplit& split : laneSplits)
            {
                if (lo < split.offset + getNumBytes(split.bits) && split.offset < hi)
                    return true;
            }
            return false;
        };

        for (const auto& [offset, slot] : slots)
        {
            if (slot.stackPointerAccess)
                continue;

            // The word is the widest integer read at the slot's own offset.
            uint32_t wordBytes = 0;
            for (const SlotAccess& acc : slot.accesses)
            {
                const MicroInstr* inst = storage.ptr(acc.ref);
                if (!acc.isWrite && inst && inst->op == MicroInstrOpcode::LoadRegMem && inst->ops(operands)[0].reg.isVirtualInt() &&
                    (acc.bits == MicroOpBits::B32 || acc.bits == MicroOpBits::B64))
                    wordBytes = std::max(wordBytes, getNumBytes(acc.bits));
            }
            if (!wordBytes)
                continue;
            const uint64_t end = offset + wordBytes;
            if (claimed(offset, end) || overlapsPoisonedVariable(offset, end) || (unknownSpaceEscaped && !insideKnownVariable(offset, end)))
                continue;

            RecordWord record;
            record.offset = offset;
            record.bytes  = wordBytes;
            bool usable   = true;
            bool narrow   = false;
            for (const auto& [other, otherSlot] : slots)
            {
                if (otherSlot.maxAccessEnd <= offset || other >= end)
                    continue;
                if (other < offset || otherSlot.maxAccessEnd > end || otherSlot.stackPointerAccess)
                {
                    usable = false;
                    break;
                }
                for (const SlotAccess& acc : otherSlot.accesses)
                {
                    const MicroInstr* inst = storage.ptr(acc.ref);
                    if (!inst)
                    {
                        usable = false;
                        break;
                    }
                    const MicroReg valueReg = slotValueRegister(inst->op, inst->ops(operands));
                    const bool     store    = inst->op == MicroInstrOpcode::LoadMemImm || inst->op == MicroInstrOpcode::LoadMemReg;
                    const bool     read     = !acc.isWrite && isFieldReadOp(inst->op);
                    if ((!store && !read) || (valueReg.isValid() && !valueReg.isVirtualInt()))
                    {
                        usable = false;
                        break;
                    }
                    narrow |= other != offset || getNumBytes(acc.bits) != wordBytes;
                    record.accesses.push_back(acc);
                }
                if (!usable)
                    break;
            }
            if (usable && narrow)
                records.push_back(std::move(record));
        }

        // Two words over the same bytes - a narrower one read inside a wider
        // one - are neither a record.
        SmallVector<RecordWord> disjoint;
        for (size_t i = 0; i < records.size(); ++i)
        {
            bool overlap = false;
            for (size_t j = 0; j < records.size() && !overlap; ++j)
                overlap = i != j && records[i].offset < records[j].offset + records[j].bytes && records[j].offset < records[i].offset + records[i].bytes;
            if (!overlap)
                disjoint.push_back(std::move(records[i]));
        }
        records = std::move(disjoint);
    }

    // Per record, the word's defined and known-zero bytes where each access
    // runs, from a forward pass over the instruction graph.
    struct RecordState
    {
        uint8_t defined;
        uint8_t zero;
    };
    static_assert(std::is_trivial_v<RecordState>);
    std::optional<FlatKeyMap<RecordState>> recordStateAt;
    if (!records.empty())
    {
        const MicroControlFlowGraph& cfg   = context.builder->controlFlowGraph();
        const uint32_t               n     = cfg.instructionCount();
        const auto                   refs  = cfg.instructionRefs();
        const uint32_t               entry = MicroPassHelpers::findSingleCfgEntry(cfg);

        // Every record uses this graph. Reject an unsupported graph before
        // allocating per-record access maps and instruction-state arrays.
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE || cfg.hasUnsupportedControlFlowForCfgLiveness())
            records.clear();
        else
            recordStateAt.emplace();

        const bool                     forwardOnly = !cfg.hasLoop();
        const uint32_t                 sweepLimit  = forwardOnly ? 1 : 64;
        SmallVector<RecordWord>        kept;
        FlatKeyMap<RecordState>        writeEffects;
        std::unique_ptr<RecordState[]> in;
        std::vector<uint8_t>           reached;
        if (!records.empty())
        {
            in = std::make_unique_for_overwrite<RecordState[]>(n);
            reached.resize(n);
        }
        uint8_t recordEpoch = 0;
        for (RecordWord& record : records)
        {
            recordEpoch = static_cast<uint8_t>(recordEpoch + 1);
            if (!recordEpoch)
            {
                std::ranges::fill(reached, uint8_t{0});
                recordEpoch = 1;
            }

            const uint8_t all = static_cast<uint8_t>((1u << record.bytes) - 1);
            writeEffects.clear();
            for (const SlotAccess& acc : record.accesses)
            {
                if (!acc.isWrite)
                    continue;
                const MicroInstr*        inst  = storage.ptr(acc.ref);
                const MicroInstrOperand* iops  = inst->ops(operands);
                const uint32_t           rel   = static_cast<uint32_t>(acc.offset - record.offset);
                const uint32_t           count = getNumBytes(acc.bits);
                const uint8_t            mask  = static_cast<uint8_t>(((1u << count) - 1) << rel);
                RecordState              effect{mask, 0};
                if (inst->op == MicroInstrOpcode::LoadMemImm)
                {
                    const uint64_t value = iops[3].valueU64;
                    for (uint32_t b = 0; b < count; ++b)
                    {
                        if (((value >> (b * 8)) & 0xFF) == 0)
                            effect.zero |= static_cast<uint8_t>(1u << (rel + b));
                    }
                }
                writeEffects.getOrInsert(acc.ref.get()) = effect;
            }

            // Store effects do not depend on the incoming state or graph sweep.
            const auto transfer = [&](const uint32_t index, RecordState state) {
                const RecordState* found = writeEffects.find(refs[index].get());
                if (!found)
                    return state;
                const RecordState effect = *found;
                state.defined |= effect.defined;
                state.zero = static_cast<uint8_t>((state.zero & ~effect.defined) | effect.zero);
                return state;
            };

            // The reached epoch guards every read. First arrival assigns a full state,
            // so unreachable slots need no initialization; the entry starts empty.
            in[entry]      = RecordState{};
            reached[entry] = recordEpoch;
            bool changed   = true;
            for (uint32_t sweep = 0; changed && sweep < sweepLimit; ++sweep)
            {
                changed = false;
                for (uint32_t index = 0; index < n; ++index)
                {
                    if (reached[index] != recordEpoch)
                        continue;
                    const RecordState out = transfer(index, in[index]);
                    for (const uint32_t succ : cfg.successors(index))
                    {
                        const bool        successorReached = reached[succ] == recordEpoch;
                        const RecordState merged{
                            .defined = static_cast<uint8_t>(successorReached ? in[succ].defined & out.defined : out.defined),
                            .zero    = static_cast<uint8_t>(successorReached ? in[succ].zero & out.zero : out.zero),
                        };
                        if (!successorReached || merged.defined != in[succ].defined || merged.zero != in[succ].zero)
                        {
                            reached[succ] = recordEpoch;
                            in[succ]      = merged;
                            changed       = true;
                        }
                    }
                }
            }
            // Forward-only edges deliver every predecessor state before its target is
            // visited. One sweep is final; only back-edges need a convergence check.
            bool valid = forwardOnly || !changed;

            // A field store and a read need the whole word; a whole store
            // needs nothing.
            for (const SlotAccess& acc : record.accesses)
            {
                if (!valid)
                    break;
                const uint32_t index = cfg.indexOf(acc.ref);
                if (index == MicroControlFlowGraph::K_NO_INDEX || reached[index] != recordEpoch)
                {
                    valid = false;
                    break;
                }
                const bool wholeStore = acc.isWrite && acc.offset == record.offset && getNumBytes(acc.bits) == record.bytes;
                if (!wholeStore && in[index].defined != all)
                    valid = false;
                // The field's clear, shift and or write the flags.
                const bool rewritesFlags = acc.isWrite ? !wholeStore : acc.offset != record.offset;
                if (rewritesFlags && !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, acc.ref, context.builder))
                    valid = false;
                // Only partial stores consult these byte facts during rewriting.
                if (acc.isWrite && !wholeStore)
                    recordStateAt->getOrInsert(acc.ref.get()) = in[index];
            }
            if (valid)
                kept.push_back(std::move(record));
        }
        records = std::move(kept);
    }

    if (promotions.empty() && splits.empty() && laneSplits.empty() && records.empty())
        return erasedDeadStores ? finish() : Result::Continue;

    // Loop-carried slots (values live across a back-edge) are promoted too: the
    // register allocator gives every non-pinned loop-carried virtual register a
    // stable spill-slot home and writes it back at each control-flow boundary, so
    // a promoted accumulator round-trips through one consistent location across
    // the back-edge instead of corrupting silently. See
    // MicroRegisterAllocationPass::preallocateLoopCarriedSlots and the
    // loop-carried store in flushAllMappedVirtuals.

    // ---- Allocate a fresh virtual register per promoted offset (int or float). ----
    uint32_t nextVirtualIntRegIndex   = std::max<uint32_t>(1, context.builder->nextVirtualIntRegIndexHint());
    uint32_t nextVirtualFloatRegIndex = 1;
    for (const MicroInstr& inst : storage.view())
    {
        const MicroInstrOperand* ops = inst.ops(operands);
        if (!ops)
            continue;
        const auto modes = MicroInstr::info(inst.op).resolvedRegModes(ops);
        for (size_t i = 0; i < modes.size(); ++i)
        {
            if (modes[i] == MicroInstrRegMode::None)
                continue;
            const MicroReg reg = ops[i].reg;
            if (!reg.isValid() || reg.isNoBase() || reg.index() >= MicroReg::K_MAX_INDEX)
                continue;
            if (reg.isVirtualInt())
                nextVirtualIntRegIndex = std::max(nextVirtualIntRegIndex, reg.index() + 1);
            else if (reg.isVirtualFloat())
                nextVirtualFloatRegIndex = std::max(nextVirtualFloatRegIndex, reg.index() + 1);
        }
    }

    const auto vectorLaneSource = [&](MicroReg vector, uint64_t at, MicroOpBits bits, MicroInstrRef before) {
        if (!at)
            return vector;
        const MicroReg    lane = MicroReg::virtualFloatReg(nextVirtualFloatRegIndex++);
        MicroInstrOperand shuffleOps[4];
        shuffleOps[0].reg      = lane;
        shuffleOps[1].reg      = vector;
        shuffleOps[2].opBits   = MicroOpBits::B128;
        shuffleOps[3].valueU64 = bits == MicroOpBits::B64 ? 0xEE : at / 4;
        storage.insertDerivedBefore(operands, before, MicroInstrOpcode::VecShuffleRegRegImm, shuffleOps);
        return lane;
    };

    // ---- Rewrite all accesses of the promoted slots to register ops. ----
    for (const Promotion& p : promotions)
    {
        const MicroReg vreg = p.isFloat ? MicroReg::virtualFloatReg(nextVirtualFloatRegIndex++) : MicroReg::virtualIntReg(nextVirtualIntRegIndex++);

        for (const SlotAccess& acc : slots[p.offset].accesses)
            rewriteSlotAccess(storage, operands, acc, vreg);

        if (!p.hasLaneReads)
            continue;
        // Eligibility proved that lane reads start at aligned B32/B64 offsets
        // inside this B128 value; only +4, +8 and +12 can need rewriting.
        for (uint64_t laneOffset = 4; laneOffset < getNumBytes(MicroOpBits::B128); laneOffset += 4)
        {
            const auto it = slots.find(p.offset + laneOffset);
            if (it == slots.end())
                continue;
            const SlotInfo& slot = it->second;
            // Extract at the use, after whichever vector write reaches it.
            for (const SlotAccess& acc : slot.accesses)
                rewriteSlotAccess(storage, operands, acc, vectorLaneSource(vreg, acc.offset - p.offset, acc.bits, acc.ref));
        }
    }

    // ---- Split the word-sized objects read field by field. ----
    for (FieldSplit& split : splits)
    {
        const MicroReg word = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);

        // The store becomes the copy of the incoming word.
        MicroInstr*        writeInst = storage.ptr(split.writeRef);
        MicroInstrOperand* writeOps  = writeInst->ops(operands);
        const MicroReg     source    = writeOps[1].reg;
        writeOps[0].reg              = word;
        writeOps[1].reg              = source;
        writeOps[2].opBits           = MicroOpBits::B64;
        writeInst->op                = MicroInstrOpcode::LoadRegReg;
        writeInst->numOperands       = 3;

        const MicroInstrRef     afterWrite = storage.findNextInstructionRef(split.writeRef);
        uint64_t                fieldShift = 0;
        MicroReg                field      = word;
        std::array<MicroReg, 2> floatFields{MicroReg::invalid(), MicroReg::invalid()};
        // Low fields first: the word's last reader is then the copy that
        // shifts it, which the allocator can make the word itself.
        std::ranges::stable_sort(split.reads, [](const SlotAccess& a, const SlotAccess& b) { return a.offset < b.offset; });
        for (const SlotAccess& acc : split.reads)
        {
            const uint64_t shift = (acc.offset - split.offset) * 8;
            // Equal offsets are contiguous, so only the current field and its
            // two floating widths can be reused by a later read.
            if (shift != fieldShift)
            {
                field      = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                fieldShift = shift;
                floatFields.fill(MicroReg::invalid());
                MicroInstrOperand copyOps[3];
                copyOps[0].reg    = field;
                copyOps[1].reg    = word;
                copyOps[2].opBits = MicroOpBits::B64;
                storage.insertDerivedBefore(operands, afterWrite, MicroInstrOpcode::LoadRegReg, copyOps);
                MicroInstrOperand shiftOps[4];
                shiftOps[0].reg     = field;
                shiftOps[1].opBits  = MicroOpBits::B64;
                shiftOps[2].microOp = MicroOp::ShiftRight;
                shiftOps[3].setImmediateValue(ApInt(shift, 64));
                storage.insertDerivedBefore(operands, afterWrite, MicroInstrOpcode::OpBinaryRegImm, shiftOps);
            }

            const MicroInstr* read     = storage.ptr(acc.ref);
            const MicroReg    valueReg = read ? slotValueRegister(read->op, read->ops(operands)) : MicroReg::invalid();
            if (!valueReg.isVirtualFloat())
            {
                rewriteSlotAccess(storage, operands, acc, field);
                continue;
            }

            MicroReg& floatField = floatFields[acc.bits == MicroOpBits::B64 ? 1 : 0];
            if (!floatField.isValid())
            {
                floatField = MicroReg::virtualFloatReg(nextVirtualFloatRegIndex++);
                MicroInstrOperand moveOps[3];
                moveOps[0].reg    = floatField;
                moveOps[1].reg    = field;
                moveOps[2].opBits = acc.bits;
                storage.insertDerivedBefore(operands, afterWrite, MicroInstrOpcode::LoadRegReg, moveOps);
            }
            rewriteSlotAccess(storage, operands, acc, floatField);
        }
    }

    // ---- Split the vectors read lane by lane. ----
    for (const LaneSplit& split : laneSplits)
    {
        const MicroReg vector = MicroReg::virtualFloatReg(nextVirtualFloatRegIndex++);

        // Snapshot the value here in case its source register is reused.
        rewriteSlotAccess(storage, operands, {split.writeRef, split.offset, split.bits, true}, vector);

        const MicroInstrRef afterWrite = storage.findNextInstructionRef(split.writeRef);
        if (split.bits == MicroOpBits::B256)
        {
            MicroReg upper = MicroReg::invalid();
            for (const SlotAccess& acc : split.reads)
            {
                if (acc.bits == MicroOpBits::B256)
                {
                    rewriteSlotAccess(storage, operands, acc, vector);
                    continue;
                }
                if (acc.offset == split.offset)
                {
                    MicroInstr* read = storage.ptr(acc.ref);
                    if (read->op == MicroInstrOpcode::OpBinaryRegRegMem)
                    {
                        rewriteSlotAccess(storage, operands, acc, vector);
                        continue;
                    }
                    // This is a narrowing move. A plain 128-bit copy can be
                    // coalesced with the 256-bit source by later passes, which
                    // would expose the upper bits cleared by the load.
                    MicroInstrOperand lowOps[5];
                    lowOps[0].reg     = read->ops(operands)[0].reg;
                    lowOps[1].reg     = vector;
                    lowOps[2].reg     = vector;
                    lowOps[3].opBits  = MicroOpBits::B128;
                    lowOps[4].microOp = MicroOp::VecAnd;
                    read->opsRef      = operands.append(lowOps);
                    read->op          = MicroInstrOpcode::OpBinaryRegRegReg;
                    read->numOperands = 5;
                    continue;
                }
                if (!upper.isValid())
                {
                    upper = MicroReg::virtualFloatReg(nextVirtualFloatRegIndex++);
                    MicroInstrOperand permuteOps[6];
                    permuteOps[0].reg     = upper;
                    permuteOps[1].reg     = vector;
                    permuteOps[2].reg     = vector;
                    permuteOps[3].opBits  = MicroOpBits::B256;
                    permuteOps[4].microOp = MicroOp::VecPermute128;
                    // Match a 128-bit load, which clears the upper half.
                    permuteOps[5].valueU64 = 0x81;
                    storage.insertDerivedBefore(operands, afterWrite, MicroInstrOpcode::OpTernaryRegRegRegImm, permuteOps);
                }
                rewriteSlotAccess(storage, operands, acc, upper);
            }
            continue;
        }

        // Eligibility admits only aligned 32- and 64-bit reads within one 16-byte vector.
        std::array<MicroReg, 8> lanes{};
        for (const SlotAccess& acc : split.reads)
        {
            const uint64_t at   = acc.offset - split.offset;
            MicroReg&      lane = lanes[(at / 4) * 2 + (acc.bits == MicroOpBits::B64 ? 1 : 0)];
            if (!lane.isValid())
            {
                const MicroReg laneSource = vectorLaneSource(vector, at, acc.bits, afterWrite);

                lane = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                MicroInstrOperand moveOps[3];
                moveOps[0].reg    = lane;
                moveOps[1].reg    = laneSource;
                moveOps[2].opBits = acc.bits;
                storage.insertDerivedBefore(operands, afterWrite, MicroInstrOpcode::LoadRegReg, moveOps);
            }

            rewriteSlotAccess(storage, operands, acc, lane);
        }
    }

    // ---- Assemble the records in their word register. ----
    for (const RecordWord& record : records)
    {
        const MicroReg    word     = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
        const MicroOpBits wordBits = record.bytes == 8 ? MicroOpBits::B64 : MicroOpBits::B32;
        const uint64_t    wordMask = record.bytes == 8 ? ~0ull : 0xFFFFFFFFull;

        const auto insertBinaryImm = [&](const MicroInstrRef before, const MicroOp op, const uint64_t value) {
            MicroInstrOperand binOps[4];
            binOps[0].reg     = word;
            binOps[1].opBits  = wordBits;
            binOps[2].microOp = op;
            binOps[3].setImmediateValue(ApInt(value & wordMask, getNumBits(wordBits)));
            storage.insertDerivedBefore(operands, before, MicroInstrOpcode::OpBinaryRegImm, binOps);
        };

        for (const SlotAccess& acc : record.accesses)
        {
            // Read before anything is inserted: an insertion can move the
            // instruction and its operands.
            const MicroInstr*        inst     = storage.ptr(acc.ref);
            const MicroInstrOperand* iops     = inst->ops(operands);
            const bool               storeImm = inst->op == MicroInstrOpcode::LoadMemImm;
            const uint64_t           imm      = storeImm ? iops[3].valueU64 : 0;
            const MicroReg           src      = acc.isWrite && !storeImm ? iops[1].reg : MicroReg::invalid();
            const uint32_t           rel      = static_cast<uint32_t>(acc.offset - record.offset);
            const uint32_t           count    = getNumBytes(acc.bits);
            const uint32_t           shift    = rel * 8;

            if (!acc.isWrite)
            {
                // The word itself, or its field brought down to the low bits.
                if (!rel)
                {
                    rewriteSlotAccess(storage, operands, acc, word);
                    continue;
                }
                const MicroReg    field = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                MicroInstrOperand copyOps[3];
                copyOps[0].reg    = field;
                copyOps[1].reg    = word;
                copyOps[2].opBits = wordBits;
                storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::LoadRegReg, copyOps);
                MicroInstrOperand shiftOps[4];
                shiftOps[0].reg     = field;
                shiftOps[1].opBits  = wordBits;
                shiftOps[2].microOp = MicroOp::ShiftRight;
                shiftOps[3].setImmediateValue(ApInt(shift, getNumBits(wordBits)));
                storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::OpBinaryRegImm, shiftOps);
                rewriteSlotAccess(storage, operands, acc, field);
                continue;
            }

            // A store of the whole word sets the register.
            if (!rel && count == record.bytes)
            {
                rewriteSlotAccess(storage, operands, acc, word);
                continue;
            }

            // A field store: clear the field unless it is known zero, then or
            // the value in.
            // Over a word known to be zero, the field is the whole word.
            const uint64_t    fieldMask = (count == 8 ? ~0ull : (1ull << (count * 8)) - 1) << shift;
            const RecordState state     = recordStateAt->getOrInsert(acc.ref.get());
            const uint8_t     byteMask  = static_cast<uint8_t>(((1u << count) - 1) << rel);
            const bool        wordZero  = state.zero == static_cast<uint8_t>((1u << record.bytes) - 1);
            if ((state.zero & byteMask) != byteMask)
                insertBinaryImm(acc.ref, MicroOp::And, ~fieldMask);

            if (storeImm)
            {
                const uint64_t value = (imm << shift) & fieldMask;
                if (value && wordZero)
                {
                    MicroInstrOperand loadOps[3];
                    loadOps[0].reg    = word;
                    loadOps[1].opBits = wordBits;
                    loadOps[2].setImmediateValue(ApInt(value, getNumBits(wordBits)));
                    storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::LoadRegImm, loadOps);
                }
                else if (value)
                    insertBinaryImm(acc.ref, MicroOp::Or, value);
            }
            else
            {
                const MicroReg    part = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                MicroInstrOperand extendOps[4];
                extendOps[0].reg    = part;
                extendOps[1].reg    = src;
                extendOps[2].opBits = wordBits;
                extendOps[3].opBits = acc.bits;
                if (count == 4)
                {
                    // A 32-bit copy clears the upper half.
                    extendOps[2].opBits = MicroOpBits::B32;
                    storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::LoadRegReg, std::span<const MicroInstrOperand>(extendOps, 3));
                }
                else
                    storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::LoadZeroExtRegReg, extendOps);
                if (shift)
                {
                    MicroInstrOperand shiftOps[4];
                    shiftOps[0].reg     = part;
                    shiftOps[1].opBits  = wordBits;
                    shiftOps[2].microOp = MicroOp::ShiftLeft;
                    shiftOps[3].setImmediateValue(ApInt(shift, getNumBits(wordBits)));
                    storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::OpBinaryRegImm, shiftOps);
                }
                if (wordZero)
                {
                    MicroInstrOperand copyOps[3];
                    copyOps[0].reg    = word;
                    copyOps[1].reg    = part;
                    copyOps[2].opBits = wordBits;
                    storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::LoadRegReg, copyOps);
                }
                else
                {
                    MicroInstrOperand orOps[4];
                    orOps[0].reg     = word;
                    orOps[1].reg     = part;
                    orOps[2].opBits  = wordBits;
                    orOps[3].microOp = MicroOp::Or;
                    storage.insertDerivedBefore(operands, acc.ref, MicroInstrOpcode::OpBinaryRegReg, orOps);
                }
            }
            storage.erase(acc.ref);
        }
    }

    MicroPassHelpers::invalidateCfgAndSsa(context);
    context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();

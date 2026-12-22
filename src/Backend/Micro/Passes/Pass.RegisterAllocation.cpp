#include "pch.h"
#include "Backend/Micro/Passes/Pass.RegisterAllocation.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroDenseRegIndex.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroInstrInfo.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/DenseBits.h"
#include "Support/Core/SmallVector.h"
#include "Support/Math/ApInt.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

// Linear-scan style register allocation for the micro IR.
//
// Overall flow (driven by `run()`):
//
//   clearState           : drop all per-function caches.
//   initState            : capture context, sizes, and reset bookkeeping.
//   coalesceLocalCopies  : remove `mov vDst, vSrc` copies whose source can
//                          take over the destination's role within the same
//                          local flow region. This both shrinks live ranges
//                          and avoids needless register-to-register moves
//                          in the assigned output.
//   prepareInstructionData
//                        : build the per-instruction use/def descriptor
//                          (`instructionUseDefs_`) and the dense-index
//                          tables that map MicroReg -> compact integer for
//                          the liveness bitsets and state arrays.
//   analyzeLiveness      : iterative dataflow over the local CFG; computes
//                          live-in / live-out bit sets per instruction,
//                          tracks call sites for caller-saved spilling, and
//                          builds the per-virtual position lists used for
//                          `distanceToNextUse` heuristics during eviction.
//   coalesceSameValueCopies
//                        : on the interval path, join a copy's source and
//                          destination where they overlap holding the same
//                          value, then analyze again.
//   setupPools           : seed the free-register pools (one per register
//                          class) from the calling-convention's allocatable
//                          regs, honoring per-virtual forbidden-physreg
//                          constraints recorded by Legalize.
//   rewriteInstructions  : single forward pass that, at each instruction:
//                            1. expires mappings whose virtual is no longer
//                               live, returning their phys reg to the pool;
//                            2. spills caller-saved live values around calls;
//                            3. assigns physical regs for use/def operands,
//                               possibly evicting a less-valuable mapping
//                               (chosen by `selectEvictionCandidate`) into a
//                               spill slot or rematerializing a known constant;
//                            4. mutates operand registers in place and queues
//                               any pending spill stores/loads to insert
//                               before/after the instruction.
//   insertSpillFrame     : if any spill slots were used, insert the matching
//                          `sub sp, frameSize` at function entry and the
//                          matching `add sp, frameSize` before each Ret.
//
// Spill / rematerialize policy (see VRegState):
//   - When a virtual is evicted, prefer rematerialization if it has a known
//     constant origin (LoadRegImm/ClearReg) — emit a fresh load at the use
//     site instead of hitting memory.
//   - Otherwise allocate (lazily) a stack slot via `ensureSpillSlot` and
//     emit store-before-eviction / load-before-use as PendingInsert entries.
//   - `spillMemOffset` resolves the slot to a SP-relative offset, accounting
//     for inline pushes/pops between function entry and the access point.
//
// Eviction heuristic (`isCandidateBetter`):
//   - Prefer evicting a value that is dead soon (largest distanceToNextUse).
//   - Prefer evicting a value that already has a spill slot (no extra store).
//   - Prefer evicting a value that is rematerializable from an immediate.
//   - Penalize evicting a value live across a call (it would need a save
//     even if it survives this allocation point).
//
// Constraints honored:
//   - Per-virtual forbidden physical registers (Legalize-supplied; e.g. for
//     fixed shift-count operands).
//   - Caller-saved registers spilled across CallInstruction sites.
//   - Persistent (callee-saved) physical registers tracked separately so
//     PrologEpilog can later push/pop them.
//   - Memory base registers used by destructive load forms are kept off the
//     destination's candidate list (`recordDestructiveAlias`).
//
// The pass converts virtual microcode into concrete register form.

SWC_BEGIN_NAMESPACE();

namespace
{
    bool hasExplicitRegisterOperands(const MicroInstrDef& info)
    {
        return info.special != MicroInstrRegSpecial::None ||
               info.regModes[0] != MicroInstrRegMode::None || info.regModes[1] != MicroInstrRegMode::None ||
               info.regModes[2] != MicroInstrRegMode::None || info.regModes[3] != MicroInstrRegMode::None;
    }

    using MicroOptimizationLimits::RegisterAllocation::K_LOOP_DEPTH_WEIGHTS;

    bool hasVirtualRegisters(const MicroStorage& instructions, const MicroOperandStorage& operands, const Encoder* encoder)
    {
        MicroInstrUseDef useDef;
        for (const MicroInstr& inst : instructions.view())
        {
            const MicroInstrDef& info                = MicroInstr::info(inst.op);
            const bool           hasEncoderRegUseDef = encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef);
            if (info.regModes[0] == MicroInstrRegMode::None && info.regModes[1] == MicroInstrRegMode::None &&
                info.regModes[2] == MicroInstrRegMode::None && info.regModes[3] == MicroInstrRegMode::None && !hasEncoderRegUseDef)
                continue;

            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops)
            {
                const auto modes = info.resolvedRegModes(ops);
                for (size_t index = 0; index < modes.size(); ++index)
                {
                    if (modes[index] != MicroInstrRegMode::None && ops[index].reg.isVirtual())
                        return true;
                }
            }

            // Call ABI uses and clobbers are concrete registers; the call's
            // explicit virtual operands were already checked through regModes.
            // Encoder rules can add register effects outside those modes.
            if (hasEncoderRegUseDef)
            {
                inst.collectUseDef(useDef, operands, encoder);
                for (const MicroReg reg : useDef.uses)
                    if (reg.isVirtual())
                        return true;
                for (const MicroReg reg : useDef.defs)
                    if (reg.isVirtual())
                        return true;
            }
        }
        return false;
    }

    bool appendUniqueDenseIndex(SmallVector<uint32_t, 4>& indices, const uint32_t value)
    {
        for (const auto existing : indices)
        {
            if (existing == value)
                return false;
        }

        indices.push_back(value);
        return true;
    }

    void appendUniquePosition(std::vector<uint32_t>& positions, const uint32_t instructionIndex)
    {
        if (positions.empty() || positions.back() != instructionIndex)
            positions.push_back(instructionIndex);
    }

    void advancePositionCursor(uint32_t& cursor, const std::span<const uint32_t> positions, const uint32_t instructionIndex)
    {
        while (cursor < positions.size() && positions[cursor] <= instructionIndex)
            ++cursor;
    }

    // Widens [lo, hi] for every register set in a liveness row, so that after a
    // full scan each register carries the hull of the range it is live over.
    // Rows arrive in instruction order, making this position the new upper bound.
    void widenSpansFromLiveRow(std::vector<uint32_t>& lo, std::vector<uint32_t>& hi, const MicroLivenessMatrix::Row row, const uint32_t instructionIndex)
    {
        for (auto [wordIndex, wordBits] : row)
        {
            while (wordBits)
            {
                const size_t denseIndex = wordIndex * 64ull + std::countr_zero(wordBits);
                wordBits &= wordBits - 1ull;
                SWC_ASSERT(denseIndex < lo.size() && denseIndex < hi.size());

                lo[denseIndex] = std::min(lo[denseIndex], instructionIndex);
                hi[denseIndex] = instructionIndex;
            }
        }
    }

    bool isRegisterCopyLike(const MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
                return true;

            default:
                return false;
        }
    }
}

void MicroRegisterAllocationPass::initState(MicroPassContext& context)
{
    context_          = &context;
    conv_             = &CallConv::get(context.callConvKind);
    instructions_     = (context.instructions);
    operands_         = (context.operands);
    instructionCount_ = instructions_->count();
    spillFrameUsed_   = 0;
    hasControlFlow_   = false;
    hasVirtualRegs_   = false;
    controlFlowGraph_ = nullptr;

    useVirtualIndices_.reserve(instructionCount_);
    defVirtualIndices_.reserve(instructionCount_);
    useConcreteIndices_.reserve(instructionCount_);
    defConcreteIndices_.reserve(instructionCount_);
    worklist_.reserve(instructionCount_);
    inWorklist_.reserve(instructionCount_);

    relocationSnapshots_.clear();
    relocationByDefInstruction_.clear();
}

uint32_t MicroRegisterAllocationPass::allocRequestPriority(const AllocRequest& request)
{
    if (request.isUse && request.isDef)
        return 0;
    if (request.isUse)
        return 1;

    return 2;
}

bool MicroRegisterAllocationPass::compareAllocRequests(const AllocRequest& lhs, const AllocRequest& rhs)
{
    return allocRequestPriority(lhs) < allocRequestPriority(rhs);
}

void MicroRegisterAllocationPass::coalesceLocalCopies() const
{
    SWC_ASSERT(context_ != nullptr);
    SWC_ASSERT(context_->builder != nullptr);
    SWC_ASSERT(instructions_ != nullptr);
    SWC_ASSERT(operands_ != nullptr);

    MicroInstrUseDef useDef;
    for (auto it = instructions_->view().begin(), endIt = instructions_->view().end(); it != endIt;)
    {
        const MicroInstrRef instructionRef = it.current;
        MicroInstr&         inst           = *it;
        ++it;

        if (inst.op != MicroInstrOpcode::LoadRegReg)
            continue;

        const MicroInstrOperand* ops = inst.ops(*operands_);
        if (!ops)
            continue;

        const MicroReg dstReg = ops[0].reg;
        const MicroReg srcReg = ops[1].reg;
        if (!dstReg.isVirtual() || !srcReg.isVirtual())
            continue;
        if (!dstReg.isSameClass(srcReg))
            continue;
        if (context_->builder &&
            (context_->builder->shouldPreserveVirtualCopy(dstReg) || context_->builder->shouldPreserveVirtualCopy(srcReg)))
            continue;
        // A partial integer copy does not make the registers equal: a 32-bit
        // move clears the upper half of the destination, a narrower one keeps
        // the destination's own upper bits. Only a full move is a rename.
        if (dstReg.isVirtualInt() && ops[2].opBits != MicroOpBits::B64)
            continue;

        if (dstReg == srcReg)
        {
            instructions_->erase(instructionRef);
            context_->passChanged = true;
            continue;
        }

        bool replacedUses = false;
        for (auto scanIt = it; scanIt != endIt; ++scanIt)
        {
            const MicroInstrDef& info            = MicroInstr::info(scanIt->op);
            MicroInstrOperand*   scanOps         = hasExplicitRegisterOperands(info) ? scanIt->ops(*operands_) : nullptr;
            const auto           modes           = scanOps ? info.resolvedRegModes(scanOps) : info.regModes;
            bool                 redefined       = false;
            bool                 usesDestination = false;
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                (context_->encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef)))
            {
                scanIt->collectUseDef(useDef, *operands_, context_->encoder);
                if (microRegSpanContains(useDef.defs, srcReg) || microRegSpanContains(useDef.defs, dstReg))
                    break;
                usesDestination = microRegSpanContains(useDef.uses, dstReg);
            }
            else if (scanOps)
            {
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (scanOps[i].reg == srcReg && (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef))
                    {
                        redefined = true;
                        break;
                    }
                    if (scanOps[i].reg == dstReg)
                    {
                        if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                        {
                            redefined = true;
                            break;
                        }
                        usesDestination |= modes[i] == MicroInstrRegMode::Use;
                    }
                }
            }
            if (redefined)
                break;

            if (usesDestination && scanOps)
            {
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] != MicroInstrRegMode::Use || scanOps[i].reg != dstReg)
                        continue;

                    scanOps[i].reg = srcReg;
                    replacedUses   = true;
                }
            }

            if (scanIt->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                break;
        }

        if (!replacedUses)
            continue;

        context_->builder->mergeVirtualRegForbiddenPhysRegs(dstReg, srcReg);
        if (canEraseCoalescedCopy(instructionRef, dstReg))
            instructions_->erase(instructionRef);

        context_->passChanged = true;
    }
}

namespace
{
    // An operation whose result does not depend on the order of its two
    // register operands, in every bit the copy before it hands over. Integer
    // forms narrower than 32 bits keep the destination's upper bits, which
    // come from the copied operand, so only the forms that write the whole
    // register qualify; packed forms do as long as they replace every lane.
    // An addition already leaves no copy, in either order: the copy and the
    // add become one `lea` with a free destination, which binding the result
    // to the dying operand's register would only constrain.
    bool isCommutableAfterCopy(const MicroOp op, const MicroOpBits opBits, const MicroOpBits copyBits, const bool isFloat)
    {
        if (isFloat)
        {
            switch (op)
            {
                case MicroOp::VecAdd32:
                case MicroOp::VecAnd:
                case MicroOp::VecOr:
                case MicroOp::VecXor:
                    return opBits == MicroOpBits::B128 && copyBits >= MicroOpBits::B128;
                case MicroOp::FloatAnd:
                case MicroOp::FloatXor:
                    // Bitwise forms are packed whatever their width, so they
                    // need every lane of the copy.
                    return copyBits >= MicroOpBits::B128;
                default:
                    return false;
            }
        }

        if (op == MicroOp::Add || !isCommutativeIntMicroOp(op) || (opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64))
            return false;
        return copyBits == MicroOpBits::B64 || copyBits == opBits;
    }
}

// A two-address operation overwrites its first operand, so `d = a; d op= b`
// keeps the copy whenever `a` stays live after it. When the operation is
// commutative and `b` dies there instead, `d = b; d op= a` computes the same
// value and its copy now reads a value that ends at it: both allocators hand
// the dying source's register to the destination and the copy disappears.
// The other order is left alone, so a second visit undoes nothing.
//
// The copy and the operation may be apart, as long as nothing between them
// touches `d` or `b`, redefines `a`, or leaves the block. Liveness decides
// only whether the swap pays; the two forms compute the same value in any
// case. Returns whether an operand was commuted, in which case every analysis
// of the pass is stale.
bool MicroRegisterAllocationPass::commuteCopiesTowardDyingOperand() const
{
    if (!context_->isFirstAllocationSweep || !context_->builder || !context_->builder->backendBuildCfg().optimizes())
        return false;

    const auto     instrRefs = controlFlowGraph_->instructionRefs();
    const MicroReg debugBase = context_->debugStackBaseVirtualReg;
    bool           changed   = false;
    for (uint32_t idx = 0; idx + 2 < instructionCount_; ++idx)
    {
        if (defVirtualIndices_[idx].size() != 1 || useVirtualIndices_[idx].size() != 1)
            continue;
        MicroInstr* copy = instructions_->ptr(instrRefs[idx]);
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
            continue;
        MicroInstrOperand* copyOps = copy->ops(*operands_);
        if (!copyOps)
            continue;
        const MicroReg dstReg = copyOps[0].reg;
        const MicroReg srcReg = copyOps[1].reg;
        if (!dstReg.isVirtual() || !srcReg.isVirtual() || dstReg == srcReg || !dstReg.isSameClass(srcReg))
            continue;
        if (dstReg == debugBase || srcReg == debugBase)
            continue;
        const uint32_t dst = defVirtualIndices_[idx].front();
        const uint32_t src = useVirtualIndices_[idx].front();

        for (uint32_t opIdx = idx + 1; opIdx + 1 < instructionCount_ && opIdx <= idx + MicroOptimizationLimits::RegisterAllocation::K_COMMUTE_COPY_DISTANCE; ++opIdx)
        {
            MicroInstr* inst = instructions_->ptr(instrRefs[opIdx]);
            if (!inst)
                break;
            MicroInstrOperand* ops = inst->op == MicroInstrOpcode::OpBinaryRegReg ? inst->ops(*operands_) : nullptr;
            if (!ops || ops[0].reg != dstReg)
            {
                // Anything between the two must leave all three values as they are, and be
                // on the copy's straight line.
                if (MicroPassHelpers::endsStraightLine(*inst))
                    break;
                const auto& uses = useVirtualIndices_[opIdx];
                const auto& defs = defVirtualIndices_[opIdx];
                if (std::ranges::find(uses, dst) != uses.end() || std::ranges::find(defs, dst) != defs.end() ||
                    std::ranges::find(defs, src) != defs.end())
                    break;
                continue;
            }

            const MicroReg otherReg = ops[1].reg;
            if (!otherReg.isVirtual() || otherReg == dstReg || otherReg == srcReg || !otherReg.isSameClass(dstReg))
                break;
            if (!isCommutableAfterCopy(ops[3].microOp, ops[2].opBits, copyOps[2].opBits, dstReg.isVirtualFloat()))
                break;
            if (context_->builder->shouldPreserveVirtualCopy(dstReg) || context_->builder->shouldPreserveVirtualCopy(srcReg) ||
                context_->builder->shouldPreserveVirtualCopy(otherReg))
                break;

            // The other operand must not be read or written between the copy and the operation,
            // or it would not die at the copy once it moves there.
            const uint32_t other        = denseVirtualIndex(otherReg);
            bool           otherTouched = false;
            for (uint32_t between = idx + 1; between < opIdx; ++between)
            {
                if (std::ranges::find(useVirtualIndices_[between], other) != useVirtualIndices_[between].end() ||
                    std::ranges::find(defVirtualIndices_[between], other) != defVirtualIndices_[between].end())
                {
                    otherTouched = true;
                    break;
                }
            }
            if (otherTouched)
                break;

            // The operation falls through, so its live-out is the next row.
            if (!liveInVirtualBits_.contains(opIdx + 1, src) || liveInVirtualBits_.contains(opIdx + 1, other))
                break;

            copyOps[1].reg = otherReg;
            ops[1].reg     = srcReg;
            changed        = true;
            break;
        }
    }

    if (changed)
        context_->passChanged = true;
    return changed;
}

// A value built in a temporary only to be copied out is built in the copy's
// destination instead:
//
//     t = [p + 8]; p = t                      ->  p = [p + 8]
//     t = c; t += x; c = t; store t           ->  c += x; store c
//
// The allocator can give both one register only while the destination's own
// interval is over. A carried value has one interval around the whole loop, so
// the copy ran on every trip, twice when the update read the carried value.
//
// Everything happens on the copy's straight line: the temporary is defined
// before the copy and read last on it, and it holds the destination's value
// for as long as it outlives the copy. Before the copy the destination's old
// value may only be an input of the definition, which reads before it writes:
// the same sharing the walk gives any operand dying at a definition. The
// destination then covers exactly the points one of the two covered, so the
// register demand never rises.
//
// Returns whether a copy went away, in which case every analysis of the pass
// is stale.
bool MicroRegisterAllocationPass::computeIntoCopyDestination() const
{
    if (!context_->isFirstAllocationSweep || !context_->builder || !context_->builder->backendBuildCfg().optimizes())
        return false;

    constexpr uint32_t   maxDistance = MicroOptimizationLimits::RegisterAllocation::K_COPY_DESTINATION_DISTANCE;
    const auto           instrRefs   = controlFlowGraph_->instructionRefs();
    const MicroReg       debugBase   = context_->debugStackBaseVirtualReg;
    bool                 changed     = false;
    std::vector<uint8_t> renamed;

    const auto contains = [](const auto& indices, const uint32_t dense) {
        return std::ranges::find(indices, dense) != indices.end();
    };
    // Whether the instruction continues the straight line, naming both values
    // only by operands that can be rewritten.
    const auto staysOnLine = [&](const MicroInstr& inst, const uint32_t idx, const uint32_t src, const uint32_t dst) {
        const MicroInstrFlags flags = MicroInstr::info(inst.op).flags;
        if (inst.op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::JumpInstruction) ||
            flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
            return false;
        // A multiply-add updates its first operand with the product before it reads
        // the addend, so the two may not become one register.
        if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg && contains(defVirtualIndices_[idx], dst) && contains(useVirtualIndices_[idx], src))
            return false;
        if (!flags.has(MicroInstrFlagsE::EncoderRegUseDef))
            return true;

        const MicroInstrOperand* ops   = inst.ops(*operands_);
        const auto               modes = ops ? MicroInstr::info(inst.op).resolvedRegModes(ops) : MicroInstr::info(inst.op).regModes;
        for (const uint32_t dense : {src, dst})
        {
            if (!contains(useVirtualIndices_[idx], dense) && !contains(defVirtualIndices_[idx], dense))
                continue;
            bool named = false;
            for (size_t opIndex = 0; ops && opIndex < modes.size(); ++opIndex)
                named |= modes[opIndex] != MicroInstrRegMode::None && ops[opIndex].reg == denseVirtualRegs_.regs()[dense];
            if (!named)
                return false;
        }

        return true;
    };

    for (uint32_t copyIdx = 1; copyIdx + 1 < instructionCount_; ++copyIdx)
    {
        if (defVirtualIndices_[copyIdx].size() != 1 || useVirtualIndices_[copyIdx].size() != 1)
            continue;
        const MicroInstr* copy = instructions_->ptr(instrRefs[copyIdx]);
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
            continue;
        const MicroInstrOperand* copyOps = copy->ops(*operands_);
        if (!copyOps)
            continue;
        const MicroReg    dstReg   = copyOps[0].reg;
        const MicroReg    srcReg   = copyOps[1].reg;
        const MicroOpBits copyBits = copyOps[2].opBits;
        if (!dstReg.isVirtual() || !srcReg.isVirtual() || dstReg == srcReg || !dstReg.isSameClass(srcReg))
            continue;
        if (dstReg == debugBase || srcReg == debugBase)
            continue;
        if (dstReg.isVirtualInt() ? copyBits != MicroOpBits::B64 && copyBits != MicroOpBits::B32 : copyBits < MicroOpBits::B128)
            continue;
        if (context_->builder->shouldPreserveVirtualCopy(dstReg) || context_->builder->shouldPreserveVirtualCopy(srcReg))
            continue;

        // The rows still describe the listing as it was analyzed, which holds
        // for every value this sweep has not renamed.
        const uint32_t dst = defVirtualIndices_[copyIdx].front();
        const uint32_t src = useVirtualIndices_[copyIdx].front();
        if (!renamed.empty() && (renamed[dst] || renamed[src]))
            continue;

        // Back to the definition of the temporary.
        uint32_t firstIdx = copyIdx;
        bool     found    = false;
        bool     lastDef  = true;
        while (!found && firstIdx > 0 && copyIdx - firstIdx < maxDistance)
        {
            --firstIdx;
            const MicroInstr* inst = instructions_->ptr(instrRefs[firstIdx]);
            if (!inst)
                continue;
            if (!staysOnLine(*inst, firstIdx, src, dst))
                break;
            const auto& uses = useVirtualIndices_[firstIdx];
            const auto& defs = defVirtualIndices_[firstIdx];
            if (contains(defs, dst))
                break;
            if (contains(defs, src))
            {
                const MicroInstrOperand* ops = inst->ops(*operands_);
                if (!ops || defs.size() != 1 || ops[0].reg != srcReg)
                    break;

                // A 32-bit copy clears the top half, which only a value that
                // has already done so makes redundant.
                if (lastDef && dstReg.isVirtualInt() && copyBits == MicroOpBits::B32 && !MicroPassHelpers::definesZeroHighBits(*inst, ops))
                    break;
                lastDef = false;
                found   = !contains(uses, src);
            }

            if (!found && contains(uses, dst))
                break;
        }

        if (!found)
            continue;

        // On to the last read of the temporary.
        uint32_t lastIdx = copyIdx;
        while (liveInVirtualBits_.contains(lastIdx + 1, src))
        {
            ++lastIdx;
            const MicroInstr* inst = instructions_->ptr(instrRefs[lastIdx]);
            if (lastIdx + 1 >= instructionCount_ || lastIdx - copyIdx > maxDistance || (inst && !staysOnLine(*inst, lastIdx, src, dst)))
            {
                found = false;
                break;
            }
            if (contains(defVirtualIndices_[lastIdx], src) || (contains(defVirtualIndices_[lastIdx], dst) && liveInVirtualBits_.contains(lastIdx + 1, src)))
            {
                found = false;
                break;
            }
        }

        if (!found)
            continue;

        context_->builder->mergeVirtualRegForbiddenPhysRegs(srcReg, dstReg);
        for (uint32_t idx = firstIdx; idx <= lastIdx; ++idx)
        {
            MicroInstr* inst = instructions_->ptr(instrRefs[idx]);
            if (!inst || idx == copyIdx)
                continue;
            MicroInstrOperand* ops = inst->ops(*operands_);
            if (!ops)
                continue;
            const auto modes = MicroInstr::info(inst->op).resolvedRegModes(ops);
            for (size_t opIndex = 0; opIndex < modes.size(); ++opIndex)
            {
                if (modes[opIndex] != MicroInstrRegMode::None && ops[opIndex].reg == srcReg)
                    ops[opIndex].reg = dstReg;
            }

            // The temporary started as a copy of the old destination. A 32-bit
            // move onto itself still truncates.
            if (inst->op == MicroInstrOpcode::LoadRegReg && ops[0].reg == ops[1].reg &&
                ops[2].opBits >= (dstReg.isVirtualInt() ? MicroOpBits::B64 : MicroOpBits::B128))
                instructions_->erase(instrRefs[idx]);
        }

        instructions_->erase(instrRefs[copyIdx]);
        if (renamed.empty())
            renamed.resize(denseVirtualRegs_.regs().size(), 0);
        renamed[dst] = 1;
        renamed[src] = 1;
        changed      = true;
    }

    if (changed)
        context_->passChanged = true;
    return changed;
}

uint32_t MicroRegisterAllocationPass::denseVirtualIndex(MicroReg key) const
{
    const uint32_t denseIndex = denseVirtualRegs_.find(key);
    SWC_ASSERT(denseIndex != MicroDenseRegIndex::K_INVALID_INDEX);
    return denseIndex;
}

MicroRegisterAllocationPass::VRegState& MicroRegisterAllocationPass::stateForVirtual(MicroReg key)
{
    return states_[denseVirtualIndex(key)];
}

const MicroRegisterAllocationPass::VRegState& MicroRegisterAllocationPass::stateForVirtual(MicroReg key) const
{
    return states_[denseVirtualIndex(key)];
}

bool MicroRegisterAllocationPass::isLiveOut(uint32_t denseIndex, uint32_t stamp) const
{
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= liveStampByDenseIndex_.size())
        return false;
    return liveStampByDenseIndex_[denseIndex] == stamp;
}

void MicroRegisterAllocationPass::markLiveAcrossCall(MicroReg key)
{
    const uint32_t denseIndex        = denseVirtualIndex(key);
    vregsLiveAcrossCall_[denseIndex] = 1;
}

bool MicroRegisterAllocationPass::requiresCallSpill(uint32_t denseIndex) const
{
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= callSpillFlags_.size())
        return false;
    return callSpillFlags_[denseIndex] != 0;
}

void MicroRegisterAllocationPass::appendUniqueReg(SmallVector<MicroReg>& regs, MicroReg reg)
{
    if (!microRegSpanContains(regs, reg))
        regs.push_back(reg);
}

bool MicroRegisterAllocationPass::isPoolRegister(const MicroReg reg) const
{
    if (reg.isFloat())
        return microRegSpanContains(freeFloatPersistent_, reg) || microRegSpanContains(freeFloatTransient_, reg);
    return microRegSpanContains(freeIntPersistent_, reg) || microRegSpanContains(freeIntTransient_, reg);
}

bool MicroRegisterAllocationPass::isPersistentPhysReg(MicroReg reg) const
{
    if (reg.isInt())
        return microRegSpanContains(intPersistentRegs_, reg);

    if (reg.isFloat())
        return microRegSpanContains(floatPersistentRegs_, reg);

    SWC_UNREACHABLE();
}

bool MicroRegisterAllocationPass::isPhysRegForbiddenForVirtual(MicroReg virtKey, MicroReg physReg) const
{
    SWC_ASSERT(context_ != nullptr);
    SWC_ASSERT(context_->builder != nullptr);
    return context_->builder->isVirtualRegPhysRegForbidden(virtKey, physReg);
}

bool MicroRegisterAllocationPass::isLiveInAt(const MicroDenseRegIndex& regs, const std::vector<uint64_t>& liveInBits, uint32_t denseIndex, uint32_t instructionIndex) const
{
    if (instructionIndex >= instructionCount_)
        return false;

    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX)
        return false;

    const uint32_t wordCount = regs.wordCount();
    if (!wordCount)
        return false;

    const std::span<const uint64_t> liveInRow = DenseBits::row(liveInBits, instructionIndex, wordCount);
    return DenseBits::contains(liveInRow, denseIndex);
}

bool MicroRegisterAllocationPass::isLiveInAt(uint32_t denseIndex, uint32_t instructionIndex) const
{
    if (instructionIndex >= instructionCount_ || denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || !denseVirtualRegs_.wordCount())
        return false;
    return liveInVirtualBits_.contains(instructionIndex, denseIndex);
}

bool MicroRegisterAllocationPass::isConcreteLiveInAt(uint32_t denseIndex, uint32_t instructionIndex) const
{
    return isLiveInAt(denseConcreteRegs_, liveInConcreteBits_, denseIndex, instructionIndex);
}

bool MicroRegisterAllocationPass::hasFutureConcreteTouchConflict(MicroReg virtKey, uint32_t denseIndex, uint32_t instructionIndex) const
{
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= concreteTouchPositionsByDenseIndex_.size())
        return false;

    const auto& positions = concreteTouchPositionsByDenseIndex_[denseIndex];
    auto        cursor    = nextConcreteTouchCursor_[denseIndex];
    advancePositionCursor(cursor, positions, instructionIndex);
    if (cursor >= positions.size())
        return false;

    return isLiveInAt(denseVirtualRegs_.find(virtKey), positions[cursor]);
}

bool MicroRegisterAllocationPass::canUsePhysical(MicroReg virtKey, uint32_t instructionIndex, MicroReg physReg, MicroRegSpan forbiddenPhysRegs, bool allowConcreteLive) const
{
    if (!physReg.isInt() && !physReg.isFloat())
        return false;
    if (microRegSpanContains(forbiddenPhysRegs, physReg))
        return false;
    if (isPhysRegForbiddenForVirtual(virtKey, physReg))
        return false;
    const uint32_t concreteIndex = denseConcreteRegs_.find(physReg);
    if (!allowConcreteLive && hasFutureConcreteTouchConflict(virtKey, concreteIndex, instructionIndex))
        return false;

    // The future-touch test above asks whether the REQUESTING value is still
    // alive at the register's next concrete touch — it cannot see a concrete
    // value alive across this very point (defined above, read below) when the
    // requester dies first. The reload or mapping inserted here would clobber
    // that live value: an argument register already loaded for an imminent
    // call is the canonical victim (arg set up first, another arg's reload
    // asks for a register in between). This refusal is absolute — no relaxed
    // path can make the clobber safe — and by construction it only triggers
    // between a concrete definition and its read, so registers stay available
    // before their setup and after their last concrete read.
    if (isConcreteLiveInAt(concreteIndex, instructionIndex))
        return false;

    // A register the first sweep reserved for a whole live range stays
    // off limits for every later sweep: the value it holds is not in this
    // sweep's mapping, so displacing it would go unnoticed and unrepaired.
    // Interval-allocated output has no such hidden values: everything it
    // holds is a concrete touch the guards above already see, and the list
    // only names what a borrow may take.
    if (!context_->isFirstAllocationSweep && !context_->intervalAllocated && microRegSpanContains(context_->globalReservedRegs, physReg))
        return false;

    // Unconditional, unlike the concrete-touch test above: a globally reserved
    // register is owned by its value over the whole range, and the fallback
    // paths that tolerate a concrete conflict have no way to make that one safe.
    if (isReservedByGlobalFor(virtKey, physReg, instructionIndex))
        return false;

    return true;
}

bool MicroRegisterAllocationPass::tryTakeSpecificPhysical(SmallVector<MicroReg>& pool, MicroReg virtKey, uint32_t instructionIndex, MicroReg preferredPhysReg, MicroRegSpan forbiddenPhysRegs, bool allowConcreteLive, MicroReg& outPhys) const
{
    for (size_t candidateIndex = 0; candidateIndex < pool.size(); ++candidateIndex)
    {
        if (pool[candidateIndex] != preferredPhysReg)
            continue;
        if (!canUsePhysical(virtKey, instructionIndex, preferredPhysReg, forbiddenPhysRegs, allowConcreteLive))
            return false;

        outPhys = preferredPhysReg;
        if (candidateIndex != pool.size() - 1)
            pool[candidateIndex] = pool.back();
        pool.pop_back();
        return true;
    }

    return false;
}

bool MicroRegisterAllocationPass::tryTakeAllowedPhysical(SmallVector<MicroReg>& pool, MicroReg virtKey, uint32_t instructionIndex, MicroRegSpan forbiddenPhysRegs, bool allowConcreteLive, MicroReg& outPhys) const
{
    for (size_t index = pool.size(); index > 0; --index)
    {
        const size_t candidateIndex = index - 1;
        const auto   candidateReg   = pool[candidateIndex];
        if (!canUsePhysical(virtKey, instructionIndex, candidateReg, forbiddenPhysRegs, allowConcreteLive))
            continue;

        outPhys = candidateReg;
        if (candidateIndex != pool.size() - 1)
            pool[candidateIndex] = pool.back();
        pool.pop_back();
        return true;
    }

    return false;
}

void MicroRegisterAllocationPass::returnToFreePool(MicroReg reg)
{
    if (reg.isInt())
    {
        if (microRegSpanContains(intPersistentRegs_, reg))
            freeIntPersistent_.push_back(reg);
        else
            freeIntTransient_.push_back(reg);
        return;
    }

    if (reg.isFloat())
    {
        if (microRegSpanContains(floatPersistentRegs_, reg))
            freeFloatPersistent_.push_back(reg);
        else
            freeFloatTransient_.push_back(reg);
        return;
    }

    SWC_UNREACHABLE();
}

void MicroRegisterAllocationPass::computeLoopDepth()
{
    // Approximate loop-nesting depth per instruction from CFG back-edges. A
    // back-edge is a predecessor p of instruction s with p >= s; the loop body
    // it forms spans [s, p]. Depth is the number of such ranges covering an
    // instruction. Used to rank pin candidates (deeper uses benefit most from
    // staying register-resident).
    functionHasLoop_ = false;
    // The CFG records the same backward edges the depth sweep counts.
    if (!hasControlFlow_ || instructionCount_ == 0 || !controlFlowGraph_->hasLoop())
    {
        loopDepth_.clear();
        return;
    }

    // The prefix sweep overwrites every depth. Keep the existing size so a
    // later loop-bearing function does not zero the same entries first.
    loopDepth_.resize(instructionCount_);
    auto& delta = loopDepthDelta_;
    delta.assign(static_cast<size_t>(instructionCount_) + 1, 0);
    for (uint32_t s = 0; s < instructionCount_; ++s)
    {
        const auto& predecessors = predecessors_[s];
        for (size_t predIndex = predecessors.size(); predIndex > 0; --predIndex)
        {
            const uint32_t p = predecessors[predIndex - 1];
            SWC_ASSERT(p < instructionCount_);
            // CFG predecessor lists are sorted by source instruction, so
            // back-edges form a suffix and no earlier edge can match.
            if (p < s)
                break;
            ++delta[s];
            --delta[p + 1];
        }
    }
    functionHasLoop_ = true;

    int32_t running = 0;
    for (uint32_t i = 0; i < instructionCount_; ++i)
    {
        running += delta[i];
        loopDepth_[i] = running > 0 ? static_cast<uint32_t>(running) : 0;
    }
}

bool MicroRegisterAllocationPass::functionHasCalls() const
{
    return !callPositions_.empty();
}

bool MicroRegisterAllocationPass::isFlushBoundary(const uint32_t instructionIndex, const MicroInstr& inst) const
{
    if (!hasControlFlow_)
        return false;
    if (MicroInstrInfo::isTerminatorInstruction(inst))
        return true;
    if (inst.op != MicroInstrOpcode::Label)
        return false;

    // A label reached only by falling through from the instruction before it is
    // not a join: the mapping carried across it is the one its predecessor left.
    if (instructionIndex == 0 || instructionIndex >= predecessors_.size())
        return true;

    const auto& predecessors = predecessors_[instructionIndex];
    return predecessors.size() != 1 || predecessors.front() != instructionIndex - 1;
}

void MicroRegisterAllocationPass::computeVirtualLiveSpans()
{
    // The span of instruction indices over which a value occupies its home. It
    // is the hull of its live range, holes included: a global keeps one
    // register for the whole span, so a hole is given away rather than reused.
    // That costs some packing and buys the property the whole design rests on —
    // one value, one register, everywhere it is live.
    virtualSpanLo_.assign(denseVirtualRegs_.regs().size(), std::numeric_limits<uint32_t>::max());
    // Every dense register came from a use or definition. The forward sweep overwrites each
    // upper bound at least once, so a reused buffer needs no initialization before that walk.
    virtualSpanHi_.resize(denseVirtualRegs_.regs().size());

    for (uint32_t idx = 0; idx < instructionCount_; ++idx)
    {
        widenSpansFromLiveRow(virtualSpanLo_, virtualSpanHi_, liveInVirtualBits_.row(idx), idx);

        // A def is not live-in at its own instruction, and a last use is not
        // live-in at the one after it, so neither endpoint appears in the
        // liveness rows. Both still hold the register.
        for (const uint32_t denseIndex : defVirtualIndices_[idx])
        {
            virtualSpanLo_[denseIndex] = std::min(virtualSpanLo_[denseIndex], idx);
            virtualSpanHi_[denseIndex] = idx;
        }

        for (const uint32_t denseIndex : useVirtualIndices_[idx])
        {
            virtualSpanLo_[denseIndex] = std::min(virtualSpanLo_[denseIndex], idx);
            virtualSpanHi_[denseIndex] = idx;
        }
    }
}

void MicroRegisterAllocationPass::computeConcreteClaimPositions()
{
    // An unsuccessful interval allocation leaves these inputs unchanged for
    // the fallback allocator. clearState invalidates the claims on every run.
    if (concreteClaimPositionsComputed_)
        return;

    // Every instruction at which a fixed register is spoken for: named as an
    // operand, defined by an ABI shuffle, clobbered by a call, or merely live
    // between two of those. A global may not take a register over any of them.
    concreteClaimPositionsByDenseIndex_.resize(denseConcreteRegs_.regs().size());
    // Shrinking has already discarded unused lists. Reset only the retained
    // lists, and only when this run actually needs concrete claims.
    for (auto& positions : concreteClaimPositionsByDenseIndex_)
        positions.clear();
    concreteClaimPositionsComputed_ = true;
    if (denseConcreteRegs_.regs().empty())
        return;

    // Use lists are already unique. Only definitions and live-in positions
    // can repeat an earlier claim at this instruction. Ascending indices keep
    // every register's positions strictly ordered without a separate sort.
    const uint32_t wordCount = denseConcreteRegs_.wordCount();
    for (uint32_t idx = 0; idx < instructionCount_; ++idx)
    {
        for (const uint32_t denseIndex : useConcreteIndices_[idx])
            concreteClaimPositionsByDenseIndex_[denseIndex].push_back(idx);
        for (const uint32_t denseIndex : defConcreteIndices_[idx])
            appendUniquePosition(concreteClaimPositionsByDenseIndex_[denseIndex], idx);

        const std::span<const uint64_t> liveRow = DenseBits::row(liveInConcreteBits_, idx, wordCount);
        for (size_t wordIndex = 0; wordIndex < liveRow.size(); ++wordIndex)
        {
            uint64_t wordBits = liveRow[wordIndex];
            while (wordBits)
            {
                const size_t denseIndex = wordIndex * 64ull + std::countr_zero(wordBits);
                wordBits &= wordBits - 1ull;
                SWC_ASSERT(denseIndex < concreteClaimPositionsByDenseIndex_.size());

                appendUniquePosition(concreteClaimPositionsByDenseIndex_[denseIndex], idx);
            }
        }
    }
}

void MicroRegisterAllocationPass::computeGlobalBenefits(std::vector<uint64_t>& outBenefit) const
{
    // A value is worth a global register exactly when the boundary flush would
    // otherwise push it through memory, and the benefit is what that costs: one
    // spill plus one reload per boundary it is live across, weighted by how
    // often the boundary runs. A value never live across a boundary gets zero —
    // the local allocator already keeps it in a register for its whole life.
    //
    // The weight grows by an order of magnitude per loop nesting level, the
    // usual static estimate of trip count. A linear weight would rank a value
    // spanning many outer boundaries above one crossing a few innermost ones,
    // inverting the real cost.
    outBenefit.assign(denseVirtualRegs_.regs().size(), 0);
    if (!hasControlFlow_)
        return;

    uint32_t idx = 0;
    for (auto it = instructions_->view().begin(), endIt = instructions_->view().end(); it != endIt && idx < instructionCount_; ++it, ++idx)
    {
        if (!isFlushBoundary(idx, *it))
            continue;

        // Only a boundary inside a loop is worth anything. Reserving a register
        // for a value's whole live range to save one round-trip on a path taken
        // once is a bad trade — it denies the local allocator that register
        // everywhere, forever, for a single spill and reload. It also keeps a
        // value that is merely a copy from being handed a register of its own
        // instead of being coalesced away.
        // A boundary inside a loop earns by trip count. In a function with
        // no loop at all — the shape full unrolling produces — every
        // boundary counts at unit weight instead: a value live across a
        // dozen label stitches between unrolled copies pays a dozen
        // round-trips without a register. In a function that does have
        // loops, depth-zero boundaries stay worthless, so cold-path
        // crossings cannot buy a register they would waste.
        const uint32_t depth = idx < loopDepth_.size() ? loopDepth_[idx] : 0u;
        if (!depth && functionHasLoop_)
            continue;

        const uint64_t weight = K_LOOP_DEPTH_WEIGHTS[std::min(depth, static_cast<uint32_t>(K_LOOP_DEPTH_WEIGHTS.size() - 1))];

        const auto liveRow = liveInVirtualBits_.row(idx);
        for (auto [wordIndex, wordBits] : liveRow)
        {
            while (wordBits)
            {
                const size_t denseIndex = wordIndex * 64ull + std::countr_zero(wordBits);
                wordBits &= wordBits - 1ull;
                SWC_ASSERT(denseIndex < outBenefit.size());

                outBenefit[denseIndex] += weight;
            }
        }
    }
}

void MicroRegisterAllocationPass::computeGlobalAccessBenefits(std::vector<uint64_t>& outBenefit) const
{
    // Once a boundary-crossing value is given a stable register, every use and
    // definition in its live range can stay there. Rank those accesses by the
    // loop depth at which they execute. Boundary count alone cannot distinguish
    // a loop cursor used on every iteration from a hoisted address that merely
    // remains live across the same boundaries.
    outBenefit.assign(denseVirtualRegs_.regs().size(), 0);

    for (uint32_t idx = 0; idx < instructionUseDefs_.size(); ++idx)
    {
        const uint32_t depth  = idx < loopDepth_.size() ? loopDepth_[idx] : 0u;
        const uint64_t weight = K_LOOP_DEPTH_WEIGHTS[std::min(depth, static_cast<uint32_t>(K_LOOP_DEPTH_WEIGHTS.size() - 1))];

        const auto addAccess = [&](const MicroReg reg) {
            if (!reg.isVirtual())
                return;

            // analyzeLiveness indexed every virtual use and definition in these lists.
            const uint32_t denseIndex = denseVirtualRegs_.find(reg);
            if (globalBenefits_[denseIndex])
                outBenefit[denseIndex] += weight;
        };

        for (const MicroReg reg : instructionUseDefs_[idx].uses)
            addAccess(reg);
        for (const MicroReg reg : instructionUseDefs_[idx].defs)
            addAccess(reg);
    }
}

bool MicroRegisterAllocationPass::intervalHasCall(const uint32_t lo, const uint32_t hi) const
{
    const auto it = std::ranges::lower_bound(callPositions_, lo);
    return it != callPositions_.end() && *it <= hi;
}

bool MicroRegisterAllocationPass::isGuardedCall(const uint32_t instructionIndex) const
{
    return instructionIndex < instructionCount_ && instructionUseDefs_[instructionIndex].isCall &&
           instructionIndex < guardedCallPositions_.size() && guardedCallPositions_[instructionIndex];
}

bool MicroRegisterAllocationPass::intervalHasHotCall(const uint32_t lo, const uint32_t hi) const
{
    const auto it = std::ranges::lower_bound(hotCallPositions_, lo);
    return it != hotCallPositions_.end() && *it <= hi;
}

void MicroRegisterAllocationPass::computeGuardedCallPositions()
{
    // Guarded calls sit either below a conditional jump to their join, or
    // below a jump over a labeled panic block. Both shapes are presumed cold.
    // With linear control flow every call is hot. An empty table already means
    // unguarded to the other readers, so avoid zeroing one byte per instruction.
    if (callPositions_.empty() || !hasControlFlow_ || !instructionCount_)
        return;
    uint32_t idx = 0;
    for (auto it = instructions_->view().begin(), endIt = instructions_->view().end(); it != endIt && idx < instructionCount_; ++it, ++idx)
    {
        if (it->op != MicroInstrOpcode::JumpCond && it->op != MicroInstrOpcode::JumpCondImm)
            continue;
        const MicroInstrOperand* ops = it->ops(*operands_);
        if (!ops)
            continue;

        const bool     jumpOver  = MicroInstrInfo::isUnconditionalJumpInstruction(*it, ops);
        const uint32_t targetIdx = controlFlowGraph_->indexOfLabel(ops[2].valueU64);
        if (targetIdx == MicroControlFlowGraph::K_NO_INDEX || targetIdx <= idx + (jumpOver ? 2u : 1u))
            continue;

        // The region must end in a call, have no interior entry or terminator,
        // and start with a label when the hot path jumps over it. A call whose
        // result the region keeps still ends it: only register copies may follow
        // it - the result out of its return register, then into the variable it
        // is assigned to - as a slow path that computes a value has them.
        bool     regionIsGuard     = true;
        bool     endsInCall        = false;
        bool     conditionalEntry  = false;
        bool     hasCallResultCopy = false;
        uint32_t inner             = idx + 1;
        for (auto innerIt = std::next(it); regionIsGuard && inner < targetIdx; ++innerIt, ++inner)
        {
            if (innerIt->op == MicroInstrOpcode::Label)
            {
                regionIsGuard = inner == idx + 1;
                if (regionIsGuard && !jumpOver)
                {
                    conditionalEntry = true;
                    // Several forward guards may enter the same slow call (an
                    // unsupported fast-path index, then an absent cached value).
                    // A back edge, indirect entry or unconditional predecessor
                    // does not establish that same guarded-entry shape.
                    regionIsGuard = !controlFlowGraph_->hasUnsupportedControlFlowForCfgLiveness() &&
                                    std::ranges::find(controlFlowGraph_->addressTakenLabelIndices(), inner) == controlFlowGraph_->addressTakenLabelIndices().end();
                    const auto& predecessors = controlFlowGraph_->predecessors(inner);
                    for (size_t predIndex = 0; regionIsGuard && predIndex < predecessors.size(); ++predIndex)
                    {
                        const uint32_t pred = predecessors[predIndex];
                        if (pred == idx)
                            continue;
                        const MicroInstr*        entry    = instructions_->ptr(controlFlowGraph_->instructionRefs()[pred]);
                        const MicroInstrOperand* entryOps = entry->ops(*operands_);

                        regionIsGuard = pred < idx && entryOps &&
                                        (entry->op == MicroInstrOpcode::JumpCond || entry->op == MicroInstrOpcode::JumpCondImm) &&
                                        !MicroInstrInfo::isUnconditionalJumpInstruction(*entry, entryOps);
                    }
                }
            }
            else if (jumpOver && inner == idx + 1)
                regionIsGuard = false;
            else if (MicroInstrInfo::isTerminatorInstruction(*innerIt))
            {
                // A report that never returns closes its region with a trap right behind the call.
                regionIsGuard = innerIt->op == MicroInstrOpcode::Trap && endsInCall && !hasCallResultCopy && inner + 1 == targetIdx;
            }
            else if (instructionUseDefs_[inner].isCall)
            {
                endsInCall        = true;
                hasCallResultCopy = false;
            }
            else if (endsInCall)
            {
                endsInCall        = innerIt->op == MicroInstrOpcode::LoadRegReg;
                hasCallResultCopy = endsInCall;
            }
        }
        // A labeled conditional entry qualifies as the alternate producer of
        // a joined value. Applying the same new preference to void report
        // blocks can add spill frames while retaining every persistent save.
        regionIsGuard = regionIsGuard && endsInCall && (!conditionalEntry || hasCallResultCopy);

        if (!regionIsGuard)
            continue;

        if (guardedCallPositions_.empty())
            guardedCallPositions_.assign(instructionCount_, 0);
        for (auto call = std::ranges::lower_bound(callPositions_, idx + (jumpOver ? 2u : 1u));
             call != callPositions_.end() && *call < targetIdx; ++call)
            guardedCallPositions_[*call] = 1;
    }
}

bool MicroRegisterAllocationPass::hasConcretePositionInRange(const std::vector<std::vector<uint32_t>>& positionsByDenseIndex, const MicroReg physReg, const uint32_t lo, const uint32_t hi) const
{
    const uint32_t denseIndex = denseConcreteRegs_.find(physReg);
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= positionsByDenseIndex.size())
        return false;

    const auto& positions = positionsByDenseIndex[denseIndex];
    const auto  it        = std::ranges::lower_bound(positions, lo);
    return it != positions.end() && *it <= hi;
}

bool MicroRegisterAllocationPass::concreteClaimsOverlap(const MicroReg physReg, const uint32_t lo, const uint32_t hi) const
{
    return hasConcretePositionInRange(concreteClaimPositionsByDenseIndex_, physReg, lo, hi);
}

bool MicroRegisterAllocationPass::isProvenFreeRegister(const MicroReg physReg) const
{
    // Named nowhere in the whole function: never an operand, never an ABI
    // shuffle, never a call clobber, never live as a concrete value. A clash
    // between a global reservation and the rest of allocation would need a
    // concrete claim on the register somewhere, and there are none — which
    // makes the absence of interference a property of the selection, not an
    // outcome to be defended by overlap checks on every path.
    const uint32_t denseIndex = denseConcreteRegs_.find(physReg);
    return denseIndex == MicroDenseRegIndex::K_INVALID_INDEX ||
           denseIndex >= concreteClaimPositionsByDenseIndex_.size() ||
           concreteClaimPositionsByDenseIndex_[denseIndex].empty();
}

bool MicroRegisterAllocationPass::hullConcreteClaimsBlock(const MicroReg physReg, const uint32_t lo, const uint32_t hi) const
{
    // A caller-saved pin is parked around a call that only clobbers it.
    // Persistent pins have no such save. A foreign convention can clobber a
    // register that our convention preserves, so that clobber blocks the pin.
    // Concrete uses and non-call contacts inside the hull always block it.
    const uint32_t denseIndex = denseConcreteRegs_.find(physReg);
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= concreteClaimPositionsByDenseIndex_.size())
        return false;

    const auto& positions = concreteClaimPositionsByDenseIndex_[denseIndex];
    for (auto it = std::ranges::lower_bound(positions, lo); it != positions.end() && *it <= hi; ++it)
    {
        const uint32_t position = *it;
        if (position >= instructionUseDefs_.size())
            return true;

        const MicroInstrUseDef& useDef = instructionUseDefs_[position];
        if (!useDef.isCall || microRegSpanContains(useDef.uses, physReg))
            return true;
        if (isPersistentPhysReg(physReg) && microRegSpanContains(useDef.defs, physReg))
            return true;
    }

    return false;
}

bool MicroRegisterAllocationPass::isPinnedCallSavedOwner(const uint32_t denseIndex) const
{
    return std::ranges::find(pinnedCallSavedDense_, denseIndex) != pinnedCallSavedDense_.end();
}

bool MicroRegisterAllocationPass::globalRangesOverlap(const uint32_t denseIndex, const uint32_t lo, const uint32_t hi) const
{
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= globalRangesByPhysDense_.size())
        return false;

    const auto& ranges = globalRangesByPhysDense_[denseIndex];
    const auto  range  = std::ranges::lower_bound(ranges, lo, {}, &GlobalRange::hi);
    return range != ranges.end() && range->lo <= hi;
}

void MicroRegisterAllocationPass::addGlobalRange(const MicroReg physReg, const uint32_t lo, const uint32_t hi, const uint32_t ownerDense)
{
    bool           inserted   = false;
    const uint32_t denseIndex = denseGlobalPhysRegs_.ensure(physReg, &inserted);
    if (inserted)
        globalRangesByPhysDense_.resize(denseIndex + 1);

    auto&      ranges = globalRangesByPhysDense_[denseIndex];
    const auto at     = std::ranges::lower_bound(ranges, lo, {}, &GlobalRange::lo);
    // Callers check for overlap first, so ordering by lo also orders hi.
    SWC_ASSERT(at == ranges.begin() || std::prev(at)->hi < lo);
    SWC_ASSERT(at == ranges.end() || hi < at->lo);
    ranges.insert(at, {.lo = lo, .hi = hi, .ownerDense = ownerDense});
}

bool MicroRegisterAllocationPass::isReservedByGlobalFor(const MicroReg virtKey, const MicroReg physReg, const uint32_t instructionIndex) const
{
    const uint32_t denseIndex = denseGlobalPhysRegs_.find(physReg);
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= globalRangesByPhysDense_.size())
        return false;

    // The local allocator may take a globally reserved register only where the
    // value it wants to hold dies before the reservation begins. Its span hull
    // is the conservative end of that life.
    const uint32_t virtDense = denseVirtualIndex(virtKey);
    const uint32_t liveUntil = virtDense < virtualSpanHi_.size() ? std::max(virtualSpanHi_[virtDense], instructionIndex) : instructionCount_;

    const auto& ranges = globalRangesByPhysDense_[denseIndex];
    const auto  range  = std::ranges::lower_bound(ranges, instructionIndex, {}, &GlobalRange::hi);
    return range != ranges.end() && range->lo <= liveUntil;
}

void MicroRegisterAllocationPass::collectLoopRegions(SmallVector<LoopRegion>& outRegions)
{
    // A loop region is [header, tail]: a label with a back-edge predecessor,
    // up to the furthest such predecessor. The load that seeds a range-scoped
    // reservation sits before the header label, where only the entry path
    // runs it, so a region qualifies only when entry cannot bypass that load:
    // the sole outside predecessor of the header is the instruction just
    // above falling through, and no label inside the region is reachable from
    // outside it.
    outRegions.clear();
    if (!hasControlFlow_ || !instructionCount_ || !functionHasLoop_)
        return;

    auto& labelIndices        = loopRegionLabelIndices_;
    auto& jumpsToOwnNextLabel = loopRegionJumpsToOwnNextLabel_;
    // The instruction walk records labels in source order and assigns the jump flags before any
    // region reads either table.
    labelIndices.clear();
    jumpsToOwnNextLabel.resize(instructionCount_);
    {
        uint32_t idx = 0;
        for (auto it = instructions_->view().begin(), endIt = instructions_->view().end(); it != endIt && idx < instructionCount_; ++it, ++idx)
        {
            if (it->op == MicroInstrOpcode::Label)
                labelIndices.push_back(idx);

            // A jump to the next label lands after anything inserted before
            // that label, so it cannot enter through the reservation fill.
            if (!MicroInstr::info(it->op).flags.has(MicroInstrFlagsE::JumpInstruction))
            {
                jumpsToOwnNextLabel[idx] = 0;
                continue;
            }
            if (it->op != MicroInstrOpcode::JumpCond && it->op != MicroInstrOpcode::JumpCondImm)
            {
                jumpsToOwnNextLabel[idx] = 1;
                continue;
            }

            const MicroInstrOperand* ops = it->ops(*operands_);
            if (!ops || MicroInstrInfo::isUnconditionalJumpInstruction(*it, ops))
            {
                jumpsToOwnNextLabel[idx] = 1;
                continue;
            }
            const uint32_t targetIdx = controlFlowGraph_->indexOfLabel(ops[2].valueU64);
            jumpsToOwnNextLabel[idx] = targetIdx == MicroControlFlowGraph::K_NO_INDEX || targetIdx == idx + 1;
        }
        SWC_ASSERT(idx == instructionCount_);
    }

    for (size_t headerLabelIndex = 0; headerLabelIndex < labelIndices.size(); ++headerLabelIndex)
    {
        const uint32_t header = labelIndices[headerLabelIndex];
        if (predecessors_[header].empty())
            continue;

        uint32_t tail        = 0;
        bool     hasBackEdge = false;
        bool     entryOk     = true;
        for (const uint32_t pred : predecessors_[header])
        {
            if (pred >= header)
            {
                hasBackEdge = true;
                tail        = std::max(tail, pred);
                continue;
            }
            if (pred + 1 != header || jumpsToOwnNextLabel[pred])
            {
                entryOk = false;
                break;
            }
        }
        if (!hasBackEdge || !entryOk)
            continue;
        SWC_ASSERT(tail < instructionCount_);

        bool sealed = true;
        for (size_t innerLabelIndex = headerLabelIndex + 1;
             innerLabelIndex < labelIndices.size() && labelIndices[innerLabelIndex] <= tail && sealed;
             ++innerLabelIndex)
        {
            const uint32_t inner = labelIndices[innerLabelIndex];
            for (const uint32_t pred : predecessors_[inner])
                sealed = sealed && pred >= header && pred <= tail;
        }
        if (!sealed)
            continue;

        outRegions.push_back({.header = header, .tail = tail});
    }
}

const MicroRegisterAllocationPass::LoopRegion* MicroRegisterAllocationPass::findSealedLoopRegion(const uint32_t headerIndex) const
{
    // collectLoopRegions visits header indices in ascending order.
    const auto region = std::ranges::lower_bound(sealedLoopRegions_, headerIndex, {}, &LoopRegion::header);
    return region != sealedLoopRegions_.end() && region->header == headerIndex ? &*region : nullptr;
}

bool MicroRegisterAllocationPass::isExpectedResident(const uint32_t denseIndex) const
{
    for (const LoopResidency& residency : activeLoopResidency_)
    {
        for (const auto& [expectedDense, expectedPhys] : residency.expected)
        {
            if (expectedDense == denseIndex)
                return true;
        }
    }

    return false;
}

void MicroRegisterAllocationPass::markResidencyConsumed(const uint32_t denseIndex, const MicroReg physReg)
{
    for (LoopResidency& residency : activeLoopResidency_)
    {
        for (size_t pairIndex = 0; pairIndex < residency.expected.size(); ++pairIndex)
        {
            const auto& [expectedDense, expectedPhys] = residency.expected[pairIndex];
            if (expectedDense == denseIndex && expectedPhys == physReg)
                residency.consumed[pairIndex] = 1;
        }
    }
}

void MicroRegisterAllocationPass::beginLoopResidency(const LoopRegion& region, const int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // The linear scan reaches a loop header before it has seen the back-edge
    // state, which is why the header used to drop every mapping and the loop
    // reloaded its whole working set on every iteration. Reverse the
    // reconciliation instead: commit to the state the entry path arrives
    // with, augmented with what the loop reads from memory homes, and make
    // every back-edge restore exactly that state before jumping. Both sides
    // of the back-edge then agree by construction, without splitting any
    // edge: the fixups sit before the back-edge jump, and the preloads sit
    // before the header label, which every back-edge jumps over.
    LoopResidency residency;
    residency.header = region.header;
    residency.tail   = region.tail;
    // The CFG builds predecessor lists in increasing source-instruction order,
    // so filtering the back-edges preserves the order needed by the cursor.
    for (const uint32_t pred : predecessors_[region.header])
    {
        if (pred >= region.header)
            residency.backEdges.push_back(pred);
    }

    // Registers each class must keep out of the committed pairs: the pairs
    // are protected from eviction at the back-edge, and preloads must not
    // drain what the body's own short-lived values allocate from.
    using MicroOptimizationLimits::RegisterAllocation::K_RESIDENT_MIN_FREE_FLOAT;
    using MicroOptimizationLimits::RegisterAllocation::K_RESIDENT_MIN_FREE_INT;

    // Keep only mappings the loop actually reads and whose register nothing
    // fixed can touch inside the region. A value merely carried through holds
    // a register for nothing; a register with a concrete claim inside the
    // loop could not be restored at the back-edge; and a caller-saved
    // register does not survive the calls the loop makes.
    const bool loopHasCall     = intervalHasCall(region.header, region.tail);
    size_t     mappedIntRegs   = 0;
    size_t     mappedFloatRegs = 0;
    for (size_t listIndex = 0; listIndex < mappedVirtualIndices_.size();)
    {
        const uint32_t denseIndex = mappedVirtualIndices_[listIndex];
        const MicroReg physReg    = states_[denseIndex].phys;

        const auto& usePositions = usePositionsByDenseVirtual_[denseIndex];
        const auto  useIt        = std::ranges::lower_bound(usePositions, region.header);
        const bool  usedInLoop   = useIt != usePositions.end() && *useIt <= region.tail;

        const bool keep = usedInLoop &&
                          !hasConcreteTouchInRange(physReg, region.header, region.tail) &&
                          !(loopHasCall && (states_[denseIndex].floatBits == MicroOpBits::B256 || !isPersistentPhysReg(physReg)));
        if (!keep)
        {
            dropMappedVirtualNoStore(denseIndex);
            continue;
        }

        ++(physReg.isFloat() ? mappedFloatRegs : mappedIntRegs);
        ++listIndex;
    }

    // Solvency cap: the pairs are protected from eviction at every back-edge,
    // so each class must keep enough unprotected registers for the worst
    // instruction there. Shed the least-read pairs beyond the cap.
    const size_t totalIntRegs   = freeIntTransient_.size() + freeIntPersistent_.size() + mappedIntRegs;
    const size_t totalFloatRegs = freeFloatTransient_.size() + freeFloatPersistent_.size() + mappedFloatRegs;
    for (int classPass = 0; classPass < 2; ++classPass)
    {
        const bool                                     forFloat       = classPass == 1;
        const size_t                                   cap            = forFloat ? (totalFloatRegs > K_RESIDENT_MIN_FREE_FLOAT ? totalFloatRegs - K_RESIDENT_MIN_FREE_FLOAT : 0)
                                                                                 : (totalIntRegs > K_RESIDENT_MIN_FREE_INT ? totalIntRegs - K_RESIDENT_MIN_FREE_INT : 0);
        size_t                                         mappedCount    = forFloat ? mappedFloatRegs : mappedIntRegs;
        const bool                                     cacheUseCounts = mappedCount > cap && mappedCount - cap > 1;
        SmallVector<std::pair<uint32_t, uint32_t>, 32> useCounts;
        if (cacheUseCounts)
        {
            // The mapped list is bounded by the physical-register pool. When
            // more than one value must be shed, count each loop's uses once;
            // dropping a value below mirrors unmapVirtReg's swap-with-last so
            // equal-use ties keep the same selection order.
            for (const uint32_t denseIndex : mappedVirtualIndices_)
            {
                uint32_t useCount = 0;
                if (states_[denseIndex].phys.isFloat() == forFloat)
                {
                    const auto& positions = usePositionsByDenseVirtual_[denseIndex];
                    for (auto it = std::ranges::lower_bound(positions, region.header); it != positions.end() && *it <= region.tail; ++it)
                        ++useCount;
                }
                useCounts.emplace_back(denseIndex, useCount);
            }
        }
        while (mappedCount > cap)
        {
            uint32_t worstDense = std::numeric_limits<uint32_t>::max();
            uint32_t worstUses  = std::numeric_limits<uint32_t>::max();
            if (cacheUseCounts)
            {
                for (const auto& [denseIndex, useCount] : useCounts)
                {
                    if (states_[denseIndex].phys.isFloat() != forFloat)
                        continue;
                    if (useCount < worstUses)
                    {
                        worstUses  = useCount;
                        worstDense = denseIndex;
                    }
                }
            }
            else
            {
                for (const uint32_t denseIndex : mappedVirtualIndices_)
                {
                    if (states_[denseIndex].phys.isFloat() != forFloat)
                        continue;
                    const auto& usePositions = usePositionsByDenseVirtual_[denseIndex];
                    uint32_t    useCount     = 0;
                    for (auto it = std::ranges::lower_bound(usePositions, region.header); it != usePositions.end() && *it <= region.tail; ++it)
                        ++useCount;
                    if (useCount < worstUses)
                    {
                        worstUses  = useCount;
                        worstDense = denseIndex;
                    }
                }
            }
            if (worstDense == std::numeric_limits<uint32_t>::max())
                break;
            const uint32_t removedIndex = states_[worstDense].mappedListIndex;
            dropMappedVirtualNoStore(worstDense);
            if (cacheUseCounts)
            {
                SWC_ASSERT(removedIndex < useCounts.size());
                if (removedIndex + 1 < useCounts.size())
                    useCounts[removedIndex] = useCounts.back();
                useCounts.pop_back();
            }
            --mappedCount;
        }
    }

    // Preload: home-resident values the loop reads take whatever registers
    // are left, hottest first. This is ordinary allocation, not a
    // reservation: the mapping is evictable under pressure like any other,
    // and the back-edge fixup below repairs whatever an eviction broke.
    struct PreloadCandidate
    {
        uint32_t denseIndex = 0;
        uint32_t useCount   = 0;
    };
    SmallVector<PreloadCandidate> preloads;

    const auto& vregs         = denseVirtualRegs_.regs();
    const auto  headerLiveRow = liveInVirtualBits_.row(region.header);
    // Enumerating live bits avoids probing every function register; bit order
    // is dense-register order, so the stable use-count sort keeps its ties.
    for (auto [wordIndex, wordBits] : headerLiveRow)
    {
        while (wordBits)
        {
            const uint32_t denseIndex = static_cast<uint32_t>(wordIndex * 64ull + std::countr_zero(wordBits));
            wordBits &= wordBits - 1ull;
            if (denseIndex >= vregs.size())
                continue;

            auto& regState = states_[denseIndex];
            if (regState.mapped || regState.pinned)
                continue;
            // The load below reads the value's home, so the value must have one
            // it can be trusted to be in: a spill slot every boundary keeps
            // coherent, or a rematerialization recipe.
            if (!regState.hasSpill && !regState.rematerializable)
                continue;

            const auto& usePositions = usePositionsByDenseVirtual_[denseIndex];
            uint32_t    useCount     = 0;
            for (auto it = std::ranges::lower_bound(usePositions, region.header); it != usePositions.end() && *it <= region.tail; ++it)
                ++useCount;
            if (!useCount)
                continue;

            preloads.push_back({.denseIndex = denseIndex, .useCount = useCount});
        }
    }

    std::ranges::stable_sort(preloads, [](const PreloadCandidate& a, const PreloadCandidate& b) { return a.useCount > b.useCount; });

    // Preloads stop before they drain a class: the body's own short-lived
    // values need free registers too, and measured without this floor the
    // preloads took exactly the claim-free ones, pushing the body's values
    // onto ABI-touched registers where every concrete touch spilled them.
    for (const PreloadCandidate& candidate : preloads)
    {
        const MicroReg virtKey = vregs[candidate.denseIndex];
        const bool     isFloat = virtKey.isVirtualFloat();

        const size_t freeInClass = isFloat ? freeFloatTransient_.size() + freeFloatPersistent_.size() : freeIntTransient_.size() + freeIntPersistent_.size();
        if (freeInClass <= (isFloat ? K_RESIDENT_MIN_FREE_FLOAT : K_RESIDENT_MIN_FREE_INT))
            continue;

        // Ints may fall back to a callee-saved register (one push); floats
        // stay on caller-saved ones, whose preload costs nothing extra — a
        // callee-saved float register would charge the prologue a sixteen-byte
        // store/load pair for a heuristic.
        SmallVector<MicroReg>* pools[2] = {};
        pools[0]                        = isFloat ? &freeFloatTransient_ : &freeIntTransient_;
        pools[1]                        = isFloat ? nullptr : &freeIntPersistent_;

        MicroReg taken = MicroReg::invalid();
        for (int poolIndex = 0; poolIndex < 2 && !taken.isValid(); ++poolIndex)
        {
            SmallVector<MicroReg>* pool = pools[poolIndex];
            if (!pool)
                continue;
            for (size_t regIndex = pool->size(); regIndex > 0 && !taken.isValid(); --regIndex)
            {
                const MicroReg reg = (*pool)[regIndex - 1];
                if (loopHasCall && (states_[candidate.denseIndex].floatBits == MicroOpBits::B256 || !isPersistentPhysReg(reg)))
                    continue;
                if (hasConcreteTouchInRange(reg, region.header, region.tail))
                    continue;
                if (!canUsePhysical(virtKey, region.header, reg, MicroRegSpan{}, false))
                    continue;

                taken                 = reg;
                (*pool)[regIndex - 1] = pool->back();
                pool->pop_back();
            }
        }
        if (!taken.isValid())
            continue;

        auto&          regState = states_[candidate.denseIndex];
        PendingInsert& preload  = pending.emplace_back();
        if (regState.rematerializable)
        {
            queueRematerializedLoad(preload, taken, regState);
        }
        else
        {
            SWC_ASSERT(regState.hasSpill);
            queueSpillLoad(preload, taken, regState, stackDepth);
        }

        mapVirtReg(candidate.denseIndex, taken);
        regState.dirty = false;
    }

    for (const uint32_t denseIndex : mappedVirtualIndices_)
        residency.expected.push_back({denseIndex, states_[denseIndex].phys});
    residency.consumed.clear();
    residency.consumed.resize(residency.expected.size());

    activeLoopResidency_.push_back(std::move(residency));
}

void MicroRegisterAllocationPass::conformLoopResidency(const uint32_t instructionIndex, const int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // Restore the header's committed state on a back-edge. The boundary store
    // phase already made every home coherent, so a mapping that contradicts
    // the expected state is dropped without a store, and every broken pair is
    // refilled from its home (or remade) into exactly the register the header
    // committed to. The fixups land right before the back-edge jump, after
    // the jump's own operands were allocated, so nothing can break the state
    // between here and the label.
    for (size_t residencyIndex = activeLoopResidency_.size(); residencyIndex > 0; --residencyIndex)
    {
        LoopResidency& residency = activeLoopResidency_[residencyIndex - 1];

        while (residency.nextBackEdgeIndex < residency.backEdges.size() && residency.backEdges[residency.nextBackEdgeIndex] < instructionIndex)
            ++residency.nextBackEdgeIndex;
        residency.backEdgeAtCurrentInstruction = residency.nextBackEdgeIndex < residency.backEdges.size() &&
                                                 residency.backEdges[residency.nextBackEdgeIndex] == instructionIndex;
        if (!residency.backEdgeAtCurrentInstruction)
            continue;

        // Demote pairs nothing consumed: no emitted read depends on them, so
        // the back-edge owes them nothing, now or ever. A broken one stays
        // wherever its value went; an intact one keeps its mapping and simply
        // stops being maintained. This is what keeps the fixups from eagerly
        // refilling registers for values the body reloads lazily anyway.
        for (size_t pairIndex = residency.expected.size(); pairIndex > 0; --pairIndex)
        {
            const size_t index                = pairIndex - 1;
            const auto& [pairDense, pairPhys] = residency.expected[index];
            auto&      pairState              = states_[pairDense];
            const bool intact                 = pairState.mapped && pairState.phys == pairPhys;
            if (residency.consumed[index] || intact)
                continue;

            residency.expected[index] = residency.expected.back();
            residency.expected.pop_back();
            residency.consumed[index] = residency.consumed.back();
            residency.consumed.pop_back();
        }

        // Drop whatever contradicts the surviving pairs: a pair's register
        // held by another value, or a pair's value sitting in the wrong
        // register. The store phase already made every home coherent.
        for (size_t listIndex = 0; listIndex < mappedVirtualIndices_.size();)
        {
            const uint32_t denseIndex = mappedVirtualIndices_[listIndex];
            const MicroReg physReg    = states_[denseIndex].phys;

            const bool contradicts = std::ranges::any_of(residency.expected, [&](const auto& expected) {
                const auto& [expectedDense, expectedPhys] = expected;
                if (expectedDense == denseIndex)
                    return expectedPhys != physReg;
                return expectedPhys == physReg;
            });

            if (!contradicts)
            {
                ++listIndex;
                continue;
            }

            // The back-edge jump's own operand (a computed jump's target) may
            // be dead after the jump, so the store phase owed it nothing and
            // its home was never written. Its register is about to be refilled,
            // so store it first: the jump then reads it back from that home.
            if (isUsedByInstruction(denseIndex, instructionIndex))
                spillOrRematerializeLiveValue(physReg, states_[denseIndex], stackDepth, pending);
            dropMappedVirtualNoStore(denseIndex);
        }

        const auto& vregs = denseVirtualRegs_.regs();
        for (const auto& [expectedDense, expectedPhys] : residency.expected)
        {
            auto& regState = states_[expectedDense];
            if (regState.mapped)
            {
                SWC_ASSERT(regState.phys == expectedPhys);
                continue;
            }

            const MicroReg         virtKey        = vregs[expectedDense];
            SmallVector<MicroReg>& transientPool  = expectedPhys.isFloat() ? freeFloatTransient_ : freeIntTransient_;
            SmallVector<MicroReg>& persistentPool = expectedPhys.isFloat() ? freeFloatPersistent_ : freeIntPersistent_;

            // The relaxed path: a concrete touch of this register after the
            // loop, with the value still live there, must not veto the fixup —
            // the original mapping was made under the same future conflict,
            // and the concrete-touch spill handles the collision when it
            // comes. What admission proved is the strict part: no claim
            // inside the region, and never live-at-point here.
            MicroReg taken = MicroReg::invalid();
            if (!tryTakeSpecificPhysical(transientPool, virtKey, instructionIndex, expectedPhys, MicroRegSpan{}, true, taken) &&
                !tryTakeSpecificPhysical(persistentPool, virtKey, instructionIndex, expectedPhys, MicroRegSpan{}, true, taken))
            {
                // Every contradicting mapping was just dropped, so the
                // register must be takeable here. A pair left broken would
                // make the next iteration read a stale register, so failing
                // the compile is the only acceptable fallback.
                SWC_INTERNAL_CHECK(false);
                continue;
            }

            PendingInsert& fixup = pending.emplace_back();
            if (regState.rematerializable)
            {
                queueRematerializedLoad(fixup, expectedPhys, regState);
            }
            else
            {
                SWC_ASSERT(regState.hasSpill);
                queueSpillLoad(fixup, expectedPhys, regState, stackDepth);
            }

            mapVirtReg(expectedDense, expectedPhys);
            regState.dirty = false;
        }
    }

    // Loops whose furthest back-edge this was are finished.
    std::erase_if(activeLoopResidency_, [&](const LoopResidency& residency) { return residency.tail == instructionIndex; });
}

void MicroRegisterAllocationPass::assignGlobalRegisters()
{
    // Give every value that crosses a control-flow boundary one physical
    // register for the whole hull of its live range. That is what makes the
    // boundary flush vacuous: a value still live at a boundary is either a
    // global — which never enters the mapping, so the flush cannot touch it —
    // or one that failed to get a register and keeps the old memory home.
    //
    // Holding one register everywhere is also what lets this skip edge
    // resolution entirely. The usual cost of keeping values in registers across
    // a jump is reconciling the two sides of every edge, which needs critical
    // edges split and parallel copies emitted. Here both sides agree by
    // construction, because there is only ever one place the value lives.
    //
    // This is the whole difference from a whole-function reservation, which was
    // measured to lose: a register is only withheld from the local allocator
    // over the reserving value's own span, so the rest of the function still
    // has the full machine.
    //
    // Only proven-free registers — named nowhere in the function — may be
    // handed out. An earlier variant also granted registers with concrete
    // claims outside the hull, defended by overlap checks; every one of its
    // miscompiles came from a claim interaction those checks missed (a
    // back-edge, a later sweep, an ABI shuffle). Restricting the supply makes
    // that entire class of clash impossible instead of guarded against.
    if (!hasControlFlow_)
        return;

    // A whole-range reservation is only sound when the liveness underneath it is
    // exact, and the fixpoint is only exact when the CFG knows every edge. A
    // A computed jump without an explicit target set, JumpCondImm, or an
    // unresolvable target leaves successors incomplete, so live ranges come out
    // too short and a hull would free its register while the value is still
    // needed. The local allocator tolerates that imprecision — every boundary
    // flush re-homes values in memory — so only this mechanism has to stand down.
    SWC_ASSERT(controlFlowGraph_ != nullptr);
    if (controlFlowGraph_->hasUnsupportedControlFlowForCfgLiveness() || !controlFlowGraph_->supportsDeadCodeLiveness())
        return;

    // Only the sweep that allocates the whole function may reserve a register
    // for a value's entire live range. Legalizing this pass's own output
    // introduces fresh virtual scratch registers and sends the legalize/allocate
    // loop round again; that later sweep sees a function whose registers are
    // already committed, and its state carries no record of the reservations
    // made here. Handing one of those scratch values a whole-range register
    // silently overwrites a value the first sweep parked there. Later sweeps
    // fall back to purely local allocation, which is what they need anyway.
    if (!context_->isFirstAllocationSweep)
        return;

    auto& benefits = globalBenefits_;
    computeGlobalBenefits(benefits);

    // Fixed-point scale for the density ranking below, so the comparison
    // stays in integers.
    using MicroOptimizationLimits::RegisterAllocation::K_DENSITY_SCALE;

    // How far below the best candidate a value may rank and still be granted a register the
    // function names elsewhere (the span-scoped path further down). Without a bound, even
    // low-benefit candidates receive a reservation and increase local allocator pressure.
    using MicroOptimizationLimits::RegisterAllocation::K_SPAN_SCOPED_DENSITY_DIVISOR;

    struct GlobalCandidate
    {
        uint32_t denseIndex    = 0;
        uint32_t lo            = 0;
        uint32_t hi            = 0;
        uint64_t density       = 0;
        uint64_t rawBenefit    = 0;
        uint64_t accessBenefit = 0;
    };
    SmallVector<GlobalCandidate> candidates;
    bool                         hasIntCandidate   = false;
    bool                         hasFloatCandidate = false;
    uint64_t                     maxDensity        = 0;

    const uint32_t lastIndex = instructionCount_ ? instructionCount_ - 1 : 0;
    const auto&    vregs     = denseVirtualRegs_.regs();
    for (uint32_t denseIndex = 0; denseIndex < vregs.size(); ++denseIndex)
    {
        if (!benefits[denseIndex])
            continue;
        if (virtualSpanLo_[denseIndex] > virtualSpanHi_[denseIndex])
            continue;

        // Density remains the admission threshold for span-scoped registers.
        // A register is held for the whole hull, holes included, so a value
        // that crosses many boundaries while spread over the entire function
        // can otherwise deny the local allocator a register everywhere in
        // exchange for savings in one place.
        const uint64_t spanLength = virtualSpanHi_[denseIndex] - virtualSpanLo_[denseIndex] + 1;
        const uint64_t density    = benefits[denseIndex] * K_DENSITY_SCALE / spanLength;
        if (!density)
            continue;

        maxDensity = std::max(maxDensity, density);
        candidates.push_back({
            .denseIndex    = denseIndex,
            .lo            = virtualSpanLo_[denseIndex],
            .hi            = std::min(virtualSpanHi_[denseIndex], lastIndex),
            .density       = density,
            .rawBenefit    = benefits[denseIndex],
            .accessBenefit = 0,
        });
        if (vregs[denseIndex].isVirtualFloat())
            hasFloatCandidate = true;
        else
            hasIntCandidate = true;
    }

    if (candidates.empty())
        return;

    computeConcreteClaimPositions();
    auto& accessBenefits = globalAccessBenefits_;
    computeGlobalAccessBenefits(accessBenefits);
    for (GlobalCandidate& candidate : candidates)
        candidate.accessBenefit = accessBenefits[candidate.denseIndex];

    // Supply and budget are two different things. Widening which registers may be granted (below)
    // is worth it for the values that dominate a hot loop; handing one to every candidate that
    // merely earns something starves the local allocator instead, because a hull holds its
    // register across its holes as well.
    const uint64_t spanScopedMinDensity = maxDensity / K_SPAN_SCOPED_DENSITY_DIVISOR;

    // Grant the scarce carriers to values accessed most often in the hottest
    // loops. Density breaks ties without pushing long-lived cursors behind
    // short-lived values that are merely carried across the same back-edge.
    std::ranges::stable_sort(candidates, [](const GlobalCandidate& a, const GlobalCandidate& b) {
        if (a.accessBenefit != b.accessBenefit)
            return a.accessBenefit > b.accessBenefit;
        return a.density > b.density;
    });

    // The local allocator must keep enough of each class to satisfy the worst
    // single instruction — its register operands plus what a destructive
    // lowering needs — because it cannot spill its way out of an empty pool:
    // it reports an internal error. The floor differs per class: the worst int
    // instruction names four registers and destructive lowerings add three,
    // while the widest float shape is the ternary multiply-add (three
    // registers) plus one legalization scratch. A single shared floor sized
    // for ints would exclude the whole float class, whose pool is smaller
    // than that floor. A function with calls additionally needs callee-saved
    // registers left for its own values live across one.
    using MicroOptimizationLimits::RegisterAllocation::K_MIN_FREE_FLOAT_CLASS;
    using MicroOptimizationLimits::RegisterAllocation::K_MIN_FREE_INT_CLASS;
    // Callee-saved registers kept out of the hulls for the local allocator's
    // own call-crossing values. Ints need two: their first allocation sweep
    // has no other escape hatch, and one proved insolvent. Floats make do
    // with one — they fall back to caller-saved registers spilled around
    // calls, and allocatePhysical has a last-resort valve into the
    // nonvolatile pool.
    using MicroOptimizationLimits::RegisterAllocation::K_MIN_FREE_PERSISTENT_FLOAT;
    using MicroOptimizationLimits::RegisterAllocation::K_MIN_FREE_PERSISTENT_INT;

    // A call's argument temporaries cannot use other registers in its float bank.
    // Keep scratch registers outside those banks when granting pinned ranges.
    SmallVector<MicroReg> floatArgumentRegs;
    if (hasFloatCandidate)
    {
        for (const uint32_t index : callPositions_)
        {
            const MicroInstrUseDef& useDef = instructionUseDefs_[index];
            if (!std::ranges::any_of(useDef.uses, &MicroReg::isFloat))
                continue;
            for (const MicroReg reg : CallConv::get(useDef.callConv).floatArgRegs)
                appendUniqueReg(floatArgumentRegs, reg);
        }
    }

    const auto isFloatScratch = [&](const MicroReg reg) {
        return !floatArgumentRegs.empty() && reg.isFloat() && !microRegSpanContains(floatArgumentRegs, reg);
    };
    const auto floatScratchCount  = static_cast<uint32_t>(std::ranges::count_if(freeFloatTransient_, isFloatScratch));
    const auto floatScratchBudget = floatScratchCount > K_MIN_FREE_FLOAT_CLASS ? floatScratchCount - K_MIN_FREE_FLOAT_CLASS : 0u;

    const bool hasCalls                = functionHasCalls();
    auto&      reservedInt             = reservedInt_;
    auto&      reservedFloat           = reservedFloat_;
    auto&      reservedIntPersistent   = reservedIntPersistent_;
    auto&      reservedFloatPersistent = reservedFloatPersistent_;
    if (hasIntCandidate)
    {
        reservedInt.assign(instructionCount_, 0);
        reservedIntPersistent.assign(instructionCount_, 0);
    }
    if (hasFloatCandidate)
    {
        reservedFloat.assign(instructionCount_, 0);
        reservedFloatPersistent.assign(instructionCount_, 0);
    }

    const size_t totalInt         = freeIntPersistent_.size() + freeIntTransient_.size();
    const size_t totalIntPersist  = freeIntPersistent_.size();
    const size_t totalFloatPersit = freeFloatPersistent_.size();

    for (const GlobalCandidate& cand : candidates)
    {
        const MicroReg vreg    = vregs[cand.denseIndex];
        const bool     isFloat = vreg.isVirtualFloat();
        const uint32_t lo      = cand.lo;
        const uint32_t hi      = cand.hi;

        // The ABI keeps one callee-saved register outside both allocation
        // pools specifically for the local-stack base. Put that value in its
        // dedicated register instead of consuming one of the general global
        // carriers while the dedicated register sits idle.
        const MicroReg localStackBaseReg = conv_->preferredLocalStackBaseReg();
        const bool     isLocalStackBase  = context_->debugStackBaseVirtualReg.isValid() && vreg == context_->debugStackBaseVirtualReg;
        if (isLocalStackBase &&
            localStackBaseReg.isValid() &&
            !isPhysRegForbiddenForVirtual(vreg, localStackBaseReg) &&
            !concreteClaimsOverlap(localStackBaseReg, lo, hi) &&
            !globalRangesOverlap(denseGlobalPhysRegs_.find(localStackBaseReg), lo, hi))
        {
            addGlobalRange(localStackBaseReg, lo, hi, cand.denseIndex);
            appendUniqueReg(context_->globalReservedRegs, localStackBaseReg);

            auto& regState                  = states_[cand.denseIndex];
            regState.pinned                 = true;
            regState.mapped                 = false;
            regState.phys                   = localStackBaseReg;
            context_->debugStackBasePhysReg = localStackBaseReg;
            continue;
        }

        std::vector<uint32_t>& reserved           = isFloat ? reservedFloat : reservedInt;
        std::vector<uint32_t>& reservedPersistent = isFloat ? reservedFloatPersistent : reservedIntPersistent;
        const size_t           total              = isFloat ? freeFloatTransient_.size() : totalInt;
        const size_t           totalPersistent    = isFloat ? totalFloatPersit : totalIntPersist;
        const uint32_t         minFreeClass       = isFloat ? K_MIN_FREE_FLOAT_CLASS : K_MIN_FREE_INT_CLASS;

        // A hull crossing a call that actually runs prefers a callee-saved
        // register; one whose calls are all guard-shadowed prefers a
        // caller-saved register, whose parking cost runs only if a guard
        // fires — a callee-saved save/restore would run on every entry. A
        // caller-saved pick crossing any call parks the value in its slot for
        // the call's duration (saveRestorePinnedAcrossCall).
        const bool crossesCall     = intervalHasCall(lo, hi);
        const bool partialPreserve = states_[cand.denseIndex].floatBits == MicroOpBits::B256;
        const bool needsPersistent = isFloat ? !partialPreserve && intervalHasHotCall(lo, hi) : crossesCall;

        // Headroom is accounted per pool, not per class. The caller-saved
        // budget protects the local allocator's scratch supply — every
        // transient hull is one fewer register for straight-line code. The
        // callee-saved budget only has to keep the escape-hatch floor free:
        // a persistent hull costs one prologue save, it does not starve the
        // scratch pool. Folding both pools under the transient floor capped
        // the whole float class at two carriers while ten callee-saved
        // registers sat idle, which is exactly the boundary flush this
        // mechanism exists to remove.
        const uint32_t transientBudget  = total > minFreeClass ? static_cast<uint32_t>(total - minFreeClass) : 0u;
        const uint32_t persistentBudget = totalPersistent > K_MIN_FREE_PERSISTENT_FLOAT ? static_cast<uint32_t>(totalPersistent - K_MIN_FREE_PERSISTENT_FLOAT) : 0u;

        uint32_t transientHeadroom  = transientBudget;
        uint32_t persistentHeadroom = persistentBudget;
        if (isFloat)
        {
            // Guard-shadowed call crossings never take a persistent register
            // (the prologue save would run on every entry for a cold path).
            if (crossesCall && !needsPersistent)
                persistentHeadroom = 0;
            for (uint32_t idx = lo; idx <= hi; ++idx)
            {
                const uint32_t persistentUsed = reservedPersistent[idx];
                const uint32_t transientUsed  = reserved[idx] - std::min(reserved[idx], persistentUsed);
                transientHeadroom             = std::min(transientHeadroom, transientBudget - std::min(transientUsed, transientBudget));
                persistentHeadroom            = std::min(persistentHeadroom, persistentBudget - std::min(persistentUsed, persistentBudget));
            }
            if (!transientHeadroom && !persistentHeadroom)
                continue;
        }
        else
        {
            if (total <= minFreeClass)
                continue;

            uint32_t headroom = std::numeric_limits<uint32_t>::max();
            for (uint32_t idx = lo; idx <= hi; ++idx)
                headroom = std::min(headroom, transientBudget - std::min(reserved[idx], transientBudget));
            if (!headroom)
                continue;
        }

        // Both pools must come from setupPools, never from the calling
        // convention's raw lists: those still contain the frame pointer and the
        // local stack base, and handing either to a value is a crash, not a
        // slowdown. A value not crossing a call is offered caller-saved
        // registers first, so it does not force a prologue push.
        const SmallVector<MicroReg>& persistentPool    = isFloat ? freeFloatPersistent_ : freeIntPersistent_;
        const SmallVector<MicroReg>& transientPool     = isFloat ? freeFloatTransient_ : freeIntTransient_;
        const uint32_t               minFreePersistent = isFloat ? K_MIN_FREE_PERSISTENT_FLOAT : K_MIN_FREE_PERSISTENT_INT;

        MicroReg picked           = MicroReg::invalid();
        bool     pickedPersistent = false;
        for (int pass = 0; pass < 2 && !picked.isValid(); ++pass)
        {
            // A value not crossing a call is offered caller-saved registers
            // first, so it does not force a prologue push for nothing. One
            // crossing a hot call prefers callee-saved, and falls back to
            // caller-saved with call-site parking. One crossing only guarded
            // calls takes caller-saved with parking or nothing: promoting the
            // overflow to callee-saved was measured to lose — the prologue
            // save/restore runs on every entry of a hot small function, while
            // the memory home it replaces was only touched a few times per
            // iteration.
            if (pass == 1 && isFloat && !needsPersistent && crossesCall)
                break;
            // A float hull prefers a callee-saved register even without a call
            // in its span: the caller-saved pool doubles as the local
            // allocator's scratch supply, and a hull parked there starves the
            // straight-line code inside the very loop the hull serves. The
            // prologue save it costs runs once per entry; the scratch register
            // it frees pays on every iteration. Only guard-shadowed call
            // crossings stay caller-saved (their parking is free until a
            // guard fires, while a prologue save would run every entry).
            const bool preferPersistent = isFloat ? (needsPersistent || !crossesCall) : needsPersistent;

            const SmallVector<MicroReg>& pool             = preferPersistent == (pass == 0) ? persistentPool : transientPool;
            const bool                   poolIsPersistent = &pool == &persistentPool;
            if (pool.empty())
                continue;
            if (isFloat && (poolIsPersistent ? !persistentHeadroom : !transientHeadroom))
                continue;

            // This function-wide floor is independent of the candidate
            // register. Compute it once per pool instead of rescanning all
            // prior reservations for every register in that pool.
            uint32_t distinctClass        = 0;
            uint32_t distinctPersistent   = 0;
            uint32_t distinctFloatScratch = 0;
            for (const MicroReg used : context_->globalReservedRegs)
            {
                // Only registers offered by these pools count toward the
                // local allocator's supply floor; the dedicated stack-base
                // register is intentionally outside that supply.
                if (used.isFloat() != isFloat || !isPoolRegister(used))
                    continue;
                ++distinctClass;
                if (isPersistentPhysReg(used))
                    ++distinctPersistent;
                else if (isFloatScratch(used))
                    ++distinctFloatScratch;
            }

            bool functionFloorAllowsUnreservedReg = true;
            if (isFloat)
            {
                const uint32_t distinctTransient = distinctClass - std::min(distinctClass, distinctPersistent);
                functionFloorAllowsUnreservedReg = poolIsPersistent ? distinctPersistent < persistentBudget : distinctTransient < transientBudget;
            }
            else
            {
                functionFloorAllowsUnreservedReg = distinctClass < static_cast<uint32_t>(total - minFreeClass);
            }
            if (hasCalls && poolIsPersistent)
                functionFloorAllowsUnreservedReg = functionFloorAllowsUnreservedReg && totalPersistent > minFreePersistent &&
                                                   distinctPersistent < static_cast<uint32_t>(totalPersistent - minFreePersistent);

            for (const MicroReg reg : pool)
            {
                // Int hulls take only proven-free registers: later legalize
                // sweeps conjure fixed int registers (shift counts, division
                // pairs) that no claim check at grant time can see. Float
                // shapes have no late fixed-register lowerings — their only
                // concrete contacts are ABI moves and call clobbers, both in
                // the stream already — so a claim check scoped to the hull is
                // sound for them, and it is what lets a float hull take a
                // caller-saved register at all: in a function with any call,
                // every volatile float register carries clobber claims
                // somewhere.
                if (isFloat)
                {
                    if (hullConcreteClaimsBlock(reg, lo, hi))
                        continue;
                }
                else if (isProvenFreeRegister(reg))
                {
                    SWC_ASSERT(!concreteClaimsOverlap(reg, lo, hi));
                }
                else
                {
                    // A register the function names elsewhere may still be granted, on the same
                    // terms the float class already uses: a claim check scoped to the hull. What
                    // made that unsound for ints is that legalization can still demand a fixed
                    // register after allocation, announced by nothing visible here - so the
                    // registers it can demand are excluded, and only those.
                    //
                    // A hull crossing a call may only ride a callee-saved register: the call
                    // preserves it, so the clobber argument that bars caller-saved picks does
                    // not apply. Refusing call-crossing hulls outright instead - which is what
                    // a single call anywhere in the function used to do - kept a parse loop's
                    // base pointers reloading from their stack homes on every byte scanned,
                    // because the one call per parsed record poisoned every hull in the loop.
                    // The density gate protects the caller-saved scratch supply, so it
                    // only applies to caller-saved picks. A callee-saved pick costs one
                    // prologue push however long the hull is, which an absolute benefit
                    // floor covers: the value must cross at least one inner-loop
                    // boundary (or a depth-one boundary ten times over). Density would
                    // veto exactly the values this path exists for — a parse loop's
                    // base pointers live across the whole function, whose density is
                    // microscopic while their reload count is millions.
                    // 100 = one depth-two boundary crossing under computeGlobalBenefits'
                    // order-of-magnitude-per-level weighting.
                    using MicroOptimizationLimits::RegisterAllocation::K_PERSISTENT_MIN_RAW_BENEFIT;

                    // Loop-scoped candidates obey the same density gate: a
                    // reservation over a fat loop body starves the local
                    // allocator exactly the way a whole-span hull would, and
                    // granting one below the gate was measured to add frame
                    // traffic, not remove it. A tight hot loop clears the gate
                    // easily; a three-hundred-instruction body does not, and
                    // should not.
                    const bool persistentPick  = poolIsPersistent;
                    const bool benefitClears   = persistentPick ? cand.rawBenefit >= K_PERSISTENT_MIN_RAW_BENEFIT : cand.density >= spanScopedMinDensity;
                    const bool spanScopedGrant = benefitClears &&
                                                 (!crossesCall || persistentPick) &&
                                                 context_->encoder &&
                                                 !context_->encoder->mayDemandFixedRegisterLate(reg) &&
                                                 !hullConcreteClaimsBlock(reg, lo, hi);
                    if (!spanScopedGrant)
                        continue;
                }
                if (isPhysRegForbiddenForVirtual(vreg, reg))
                    continue;
                const uint32_t regDense = denseGlobalPhysRegs_.find(reg);
                if (globalRangesOverlap(regDense, lo, hi))
                    continue;

                const bool isPersistent = poolIsPersistent;
                if (hasCalls && isPersistent && totalPersistent <= minFreePersistent)
                    continue;

                if (hasCalls && isPersistent)
                {
                    const uint32_t cap  = static_cast<uint32_t>(totalPersistent - minFreePersistent);
                    bool           fits = true;
                    for (uint32_t idx = lo; idx <= hi && fits; ++idx)
                        fits = reservedPersistent[idx] < cap;
                    if (!fits)
                        continue;
                }

                // The per-index floors above bound how many reservations overlap any
                // one instruction, but reservations on disjoint ranges can still land
                // on distinct registers until every register of the class carries one
                // somewhere. A value whose own span covers the whole function is then
                // vetoed on all of them at once and the local allocator has nowhere
                // left to put it — it reports an internal error, it cannot spill its
                // way out. So the floors must also hold function-wide: keep the
                // class floor's worth of registers (and the per-class persistent
                // floor's worth of callee-saved ones) carrying no reservation at all. Registers that
                // already hold one may keep stacking disjoint hulls freely.
                const bool carriesRanges = regDense != MicroDenseRegIndex::K_INVALID_INDEX &&
                                           regDense < globalRangesByPhysDense_.size() &&
                                           !globalRangesByPhysDense_[regDense].empty();
                const bool reservesFloatScratch = !poolIsPersistent && isFloatScratch(reg);
                if (!carriesRanges &&
                    (!functionFloorAllowsUnreservedReg || (reservesFloatScratch && distinctFloatScratch >= floatScratchBudget)))
                    continue;

                picked           = reg;
                pickedPersistent = poolIsPersistent;
                break;
            }
        }

        if (!picked.isValid())
            continue;

        addGlobalRange(picked, lo, hi, cand.denseIndex);
        appendUniqueReg(context_->globalReservedRegs, picked);
        for (uint32_t idx = lo; idx <= hi; ++idx)
        {
            ++reserved[idx];
            if (pickedPersistent)
                ++reservedPersistent[idx];
        }

        auto& regState  = states_[cand.denseIndex];
        regState.pinned = true;
        regState.mapped = false; // never tracked by the spill machinery
        regState.phys   = picked;

        // A caller-saved register does not survive the calls inside the hull on
        // its own: give the value a slot now, and rewriteInstructions parks it
        // there for exactly the duration of each such call.
        if (crossesCall && (partialPreserve || !pickedPersistent))
        {
            ensureSpillSlot(regState, isFloat);
            pinnedCallSavedDense_.push_back(cand.denseIndex);
        }

        // Globals bypass mapVirtReg, so capture the debug local-stack base here
        // too: it is a boundary-crossing value like any other, and without this
        // every local and parameter would be dropped from the debug info.
        if (context_->debugStackBaseVirtualReg.isValid() && vreg == context_->debugStackBaseVirtualReg && !context_->debugStackBasePhysReg.isValid())
            context_->debugStackBasePhysReg = picked;
    }
}

void MicroRegisterAllocationPass::preallocateLoopCarriedSlots()
{
    // A virtual register whose value is live-in at a loop header crosses the
    // back-edge. Unless it was given a global register (assignGlobalRegisters), the
    // linear scan round-trips it through memory at the loop's control-flow
    // boundaries: it is reloaded at the header and re-spilled at the back-edge
    // tail. Spill slots are otherwise allocated lazily, so the header reload and
    // the tail store can end up resolving to *different* slots — the home drifts
    // across the back-edge and the carried value (e.g. a reduction accumulator)
    // is silently lost.
    //
    // Fix the home up front: give every non-pinned loop-carried value one stable
    // slot before allocation begins, so every reload, every spill, and the
    // boundary flush all target the same memory location. This degrades a
    // non-pinned loop-carried value to consistent memory residence (identical to
    // how it behaved before mem2reg promoted it); pinned values keep the register
    // fast path. Rematerialization is left untouched: the existing multi-def
    // guard already forbids rematerializing a value redefined across the loop,
    // while a single-def loop-invariant constant must stay rematerializable.
    if (!hasControlFlow_ || instructionCount_ == 0 || !functionHasLoop_)
        return;

    const auto& vregs = denseVirtualRegs_.regs();

    // Mark loop-carried values by visiting only live bits in loop-header rows.
    // The old register-by-header probe repeated one bit test for every pair.
    bool hasLoopHeader = false;
    for (uint32_t header = 0; header < instructionCount_; ++header)
    {
        const auto& predecessors = predecessors_[header];
        if (predecessors.empty() || predecessors.back() < header)
            continue;
        hasLoopHeader = true;

        const auto row = liveInVirtualBits_.row(header);
        for (auto [wordIndex, wordBits] : row)
        {
            while (wordBits)
            {
                const uint32_t denseIndex = static_cast<uint32_t>(wordIndex * 64ull + std::countr_zero(wordBits));
                wordBits &= wordBits - 1ull;
                if (denseIndex < vregs.size() && !states_[denseIndex].pinned)
                    states_[denseIndex].loopCarriedHome = true;
            }
        }
    }
    if (!hasLoopHeader)
        return;

    // Keep spill-slot assignment in dense-register order, as before.
    for (uint32_t denseIndex = 0; denseIndex < vregs.size(); ++denseIndex)
    {
        auto& regState = states_[denseIndex];
        if (!regState.loopCarriedHome)
            continue;

        ensureSpillSlot(regState, vregs[denseIndex].isVirtualFloat());
    }
}

uint32_t MicroRegisterAllocationPass::distanceToNextUse(uint32_t denseIndex, uint32_t instructionIndex) const
{
    SWC_ASSERT(denseIndex < usePositionsByDenseVirtual_.size());
    const auto& positions = usePositionsByDenseVirtual_[denseIndex];
    auto        cursor    = nextUsePositionCursor_[denseIndex];
    advancePositionCursor(cursor, positions, instructionIndex);
    if (cursor >= positions.size())
        return std::numeric_limits<uint32_t>::max();

    return positions[cursor] - instructionIndex;
}

void MicroRegisterAllocationPass::advanceCurrentPositionCursors(const uint32_t instructionIndex)
{
    for (const uint32_t denseIndex : useVirtualIndices_[instructionIndex])
    {
        SWC_ASSERT(denseIndex < usePositionsByDenseVirtual_.size());
        advancePositionCursor(nextUsePositionCursor_[denseIndex], usePositionsByDenseVirtual_[denseIndex], instructionIndex);
    }

    for (const uint32_t denseIndex : useConcreteIndices_[instructionIndex])
    {
        SWC_ASSERT(denseIndex < concreteTouchPositionsByDenseIndex_.size());
        advancePositionCursor(nextConcreteTouchCursor_[denseIndex], concreteTouchPositionsByDenseIndex_[denseIndex], instructionIndex);
    }

    for (const uint32_t denseIndex : defConcreteIndices_[instructionIndex])
    {
        SWC_ASSERT(denseIndex < concreteTouchPositionsByDenseIndex_.size());
        advancePositionCursor(nextConcreteTouchCursor_[denseIndex], concreteTouchPositionsByDenseIndex_[denseIndex], instructionIndex);
    }
}

bool MicroRegisterAllocationPass::canEraseCoalescedCopy(const MicroInstrRef copyRef, const MicroReg dstReg) const
{
    if (!instructions_->ptr(copyRef))
        return false;

    auto walker = MicroStorage::Iterator{instructions_, copyRef};
    ++walker;
    for (; walker.current.isValid(); ++walker)
    {
        const MicroInstr&    inst    = *walker;
        const MicroInstrDef& info    = MicroInstr::info(inst.op);
        bool                 defined = false;
        if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
            (context_->encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef)))
        {
            const MicroInstrUseDef useDef = inst.collectUseDef(*operands_, context_->encoder);
            if (microRegSpanContains(useDef.uses, dstReg))
                return false;
            defined = microRegSpanContains(useDef.defs, dstReg);
        }
        else if (hasExplicitRegisterOperands(info))
        {
            if (const MicroInstrOperand* ops = inst.ops(*operands_))
            {
                const auto modes = info.resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] == MicroInstrRegMode::None || ops[i].reg != dstReg)
                        continue;
                    if (modes[i] == MicroInstrRegMode::Use || modes[i] == MicroInstrRegMode::UseDef)
                        return false;
                    defined |= modes[i] == MicroInstrRegMode::Def;
                }
            }
        }
        if (defined)
            return true;
        if (inst.op != MicroInstrOpcode::Label &&
            !info.flags.has(MicroInstrFlagsE::IsCallInstruction) &&
            !MicroInstrInfo::isTerminatorInstruction(inst))
            continue;

        return inst.op == MicroInstrOpcode::Ret;
    }

    return true;
}

void MicroRegisterAllocationPass::prepareInstructionData()
{
    controlFlowGraph_                                    = &((context_->builder)->controlFlowGraph());
    const std::span<const MicroInstrRef> instructionRefs = controlFlowGraph_->instructionRefs();
    SWC_ASSERT(instructionRefs.size() == instructionCount_);
    if (instructionRefs.size() != instructionCount_)
        return;

    bool hasVirtual = false;
    for (uint32_t idx = 0; idx < instructionCount_; ++idx)
    {
        const MicroInstr* inst = instructions_->ptr(instructionRefs[idx]);
        if (!inst)
            continue;

        // This collection walk already visits every live instruction after local
        // copy coalescing. No separate scan is needed to detect control flow.
        if (!hasControlFlow_ && (inst->op == MicroInstrOpcode::Label || MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::JumpInstruction)))
            hasControlFlow_ = true;

        MicroInstrUseDef& useDef = instructionUseDefs_[idx];
        inst->collectUseDef(useDef, *operands_, context_->encoder);
        if (!hasVirtual)
        {
            for (const MicroReg reg : useDef.uses)
            {
                if (reg.isVirtual())
                {
                    hasVirtual = true;
                    break;
                }
            }
            if (!hasVirtual)
            {
                for (const MicroReg reg : useDef.defs)
                {
                    if (reg.isVirtual())
                    {
                        hasVirtual = true;
                        break;
                    }
                }
            }
        }

        if (useDef.isCall)
            callPositions_.push_back(idx);
    }

    hasVirtualRegs_       = hasVirtual;
    context_->passChanged = context_->passChanged || hasVirtual;
}

void MicroRegisterAllocationPass::analyzeLiveness()
{
    // CFG-aware backward liveness: captures live-out sets even across back-edges.
    if (!instructionCount_)
        return;

    SWC_ASSERT(controlFlowGraph_ != nullptr);
    const MicroControlFlowGraph&         controlFlowGraph = *controlFlowGraph_;
    const std::span<const MicroInstrRef> instructionRefs  = controlFlowGraph.instructionRefs();
    SWC_ASSERT(instructionRefs.size() == instructionCount_);
    if (instructionRefs.size() != instructionCount_)
        return;

    const size_t denseReserve = static_cast<size_t>(instructionCount_) * 2ull + 8ull;
    denseVirtualRegs_.clear();
    denseConcreteRegs_.clear();
    denseVirtualRegs_.reserve(denseReserve);
    // Include stack/frame roles even when they are outside the allocatable pools.
    denseConcreteRegs_.reserve(conv_->intRegs.size() + conv_->floatRegs.size() + 2);

    // Populate per-register positions while each instruction's unique dense
    // indices are already being collected. A second instruction pass would
    // only revisit these same use/def lists to build the position tables.
    for (auto& positions : usePositionsByDenseVirtual_)
        positions.clear();
    for (auto& positions : concreteTouchPositionsByDenseIndex_)
        positions.clear();
    definitionCounts_.clear();
    states_.clear();

    // clearState destroyed the previous per-instruction lists, so these new
    // entries are empty and need no per-instruction clearing below.
    useVirtualIndices_.resize(instructionCount_);
    defVirtualIndices_.resize(instructionCount_);
    useConcreteIndices_.resize(instructionCount_);
    defConcreteIndices_.resize(instructionCount_);

    for (uint32_t idx = 0; idx < instructionCount_; ++idx)
    {
        const MicroInstrUseDef& useDef = instructionUseDefs_[idx];
        auto&                   usesV  = useVirtualIndices_[idx];
        auto&                   defsV  = defVirtualIndices_[idx];
        auto&                   usesC  = useConcreteIndices_[idx];
        auto&                   defsC  = defConcreteIndices_[idx];
        for (const MicroReg reg : useDef.uses)
        {
            if (reg.isVirtual())
            {
                bool           inserted = false;
                const uint32_t regIndex = denseVirtualRegs_.ensure(reg, &inserted);
                if (inserted)
                {
                    if (regIndex >= usePositionsByDenseVirtual_.size())
                        usePositionsByDenseVirtual_.resize(regIndex + 1);
                    definitionCounts_.resize(regIndex + 1, 0);
                    states_.resize(regIndex + 1);
                }
                if (usesV.addUnique(regIndex))
                    usePositionsByDenseVirtual_[regIndex].push_back(idx);
            }
            else if (reg.isInt() || reg.isFloat())
            {
                bool           inserted = false;
                const uint32_t regIndex = denseConcreteRegs_.ensure(reg, &inserted);
                if (inserted && regIndex >= concreteTouchPositionsByDenseIndex_.size())
                    concreteTouchPositionsByDenseIndex_.resize(regIndex + 1);
                if (appendUniqueDenseIndex(usesC, regIndex))
                    appendUniquePosition(concreteTouchPositionsByDenseIndex_[regIndex], idx);
            }
        }

        for (const MicroReg reg : useDef.defs)
        {
            if (reg.isVirtual())
            {
                bool           inserted = false;
                const uint32_t regIndex = denseVirtualRegs_.ensure(reg, &inserted);
                if (inserted)
                {
                    if (regIndex >= usePositionsByDenseVirtual_.size())
                        usePositionsByDenseVirtual_.resize(regIndex + 1);
                    definitionCounts_.resize(regIndex + 1, 0);
                    states_.resize(regIndex + 1);
                }
                if (defsV.addUnique(regIndex))
                    ++definitionCounts_[regIndex];
            }
            else if (reg.isInt() || reg.isFloat())
            {
                bool           inserted = false;
                const uint32_t regIndex = denseConcreteRegs_.ensure(reg, &inserted);
                if (inserted && regIndex >= concreteTouchPositionsByDenseIndex_.size())
                    concreteTouchPositionsByDenseIndex_.resize(regIndex + 1);
                if (appendUniqueDenseIndex(defsC, regIndex))
                    appendUniquePosition(concreteTouchPositionsByDenseIndex_[regIndex], idx);
            }
        }

        const MicroInstr* inst = instructions_->ptr(instructionRefs[idx]);
        if (!inst)
            continue;
        const auto*       ops        = inst->ops(*operands_);
        const MicroOpBits packedBits = inst->packedOperandBits(ops);
        context_->usesWideVectorValues |= packedBits == MicroOpBits::B256;
        if (packedBits != MicroOpBits::Zero && (!usesV.empty() || !defsV.empty()))
        {
            // Carry the complete live value across a spill even when it occupies YMM.
            const auto  inputBits = inst->packedFloatInputBits(ops);
            const auto& regs      = denseVirtualRegs_.regs();
            for (const uint32_t denseIndex : usesV)
            {
                if (regs[denseIndex].isVirtualFloat())
                    states_[denseIndex].floatBits = std::max(states_[denseIndex].floatBits, inputBits);
            }
            for (const uint32_t denseIndex : defsV)
            {
                if (regs[denseIndex].isVirtualFloat())
                    states_[denseIndex].floatBits = std::max(states_[denseIndex].floatBits, packedBits);
            }
        }
    }

    const uint32_t virtualWordCount  = denseVirtualRegs_.wordCount();
    const uint32_t concreteWordCount = denseConcreteRegs_.wordCount();
    const auto&    virtualRegs       = denseVirtualRegs_.regs();
    const auto&    concreteRegs      = denseConcreteRegs_.regs();

    // Keep prior capacity for positions that the current function reused.
    // Discard unused lists only after all dense indices are known.
    usePositionsByDenseVirtual_.resize(virtualRegs.size());
    concreteTouchPositionsByDenseIndex_.resize(concreteRegs.size());

    nextUsePositionCursor_.assign(virtualRegs.size(), 0);
    nextConcreteTouchCursor_.assign(concreteRegs.size(), 0);
    // No call can mark a live-across value or require a call spill. Readers
    // already interpret an empty array as no such value.
    if (!callPositions_.empty())
    {
        vregsLiveAcrossCall_.assign(virtualRegs.size(), 0);
        vregsLiveAcrossHotCall_.assign(virtualRegs.size(), 0);
        callSpillFlags_.assign(virtualRegs.size(), 0);
    }
    mappedVirtualIndices_.clear();
    mappedVirtualIndices_.reserve(virtualRegs.size());
    currentConcreteLiveOut_.clear();

    // The CFG already inverted every edge in source-instruction order. Keep
    // the same snapshot used by successors throughout allocation and rewriting;
    // storage mutations do not rebuild the CFG during this pass.
    predecessors_ = controlFlowGraph.predecessors();

    // The only reader treats every instruction in a linear function as reachable.
    if (hasControlFlow_)
        computeReachability();
    computeLoopDepth();

    const size_t virtualBitCount  = static_cast<size_t>(instructionCount_) * virtualWordCount;
    const size_t concreteBitCount = static_cast<size_t>(instructionCount_) * concreteWordCount;
    // The fixed point starts empty. On growth, discard stale rows even for an acyclic
    // function: assign can release the old allocation before replacing it, while resize
    // must preserve its contents. Keep the same geometric capacity and reuse policy.
    // Without growth, the acyclic sweep overwrites retained rows before predecessors
    // read them. Only dense register indices are set, preserving zero padding bits.
    // A cyclic function reaches the same compact rows through a block-level fixed point,
    // provided its block rows stay a small fraction of the dense matrix they replace.
    namespace Limits = MicroOptimizationLimits::RegisterAllocation;
    MicroBlockLiveness blockLiveness;
    const bool         compactCandidate = virtualWordCount > 2 && virtualBitCount * sizeof(uint64_t) >= Limits::K_COMPACT_LIVENESS_MIN_BYTES;
    const uint32_t     maxCyclicBlocks  = instructionCount_ / Limits::K_COMPACT_CYCLIC_LIVENESS_INSTRUCTIONS_PER_BLOCK;
    const bool         compactVirtual   = compactCandidate && (!functionHasLoop_ || blockLiveness.partition(controlFlowGraph.successors(), predecessors_, maxCyclicBlocks));
    liveInVirtualBits_.reset(instructionCount_, virtualWordCount, compactVirtual, functionHasLoop_ && !compactVirtual);

    if (functionHasLoop_ || concreteBitCount > liveInConcreteBits_.capacity())
        liveInConcreteBits_.assign(concreteBitCount, 0);
    else
        liveInConcreteBits_.resize(concreteBitCount);

    // computeCurrentLiveOutBits overwrites both rows before their first read.
    tempOutVirtual_.resize(virtualWordCount);
    tempOutConcrete_.resize(concreteWordCount);

    const auto computeLiveIn = [&](const uint32_t instructionIndex) {
        computeCurrentLiveOutBits(instructionIndex);

        // Only live-in is published during the fixed point. Consume the
        // temporary live-out in place; later live-out queries rebuild it.
        {
            const std::span inVirtual = tempOutVirtual_;
            for (const uint32_t bitIndex : defVirtualIndices_[instructionIndex])
                DenseBits::clear(inVirtual, bitIndex);
            for (const uint32_t bitIndex : useVirtualIndices_[instructionIndex])
                DenseBits::set(inVirtual, bitIndex);
        }
        {
            const std::span inConcrete = tempOutConcrete_;
            for (const uint32_t bitIndex : defConcreteIndices_[instructionIndex])
                DenseBits::clear(inConcrete, bitIndex);
            for (const uint32_t bitIndex : useConcreteIndices_[instructionIndex])
                DenseBits::set(inConcrete, bitIndex);
        }
    };

    const auto computeAcyclicLiveIn = [&](const uint32_t instructionIndex) {
        const auto& successors       = controlFlowGraph.successors(instructionIndex);
        auto        inVirtual        = compactVirtual ? std::span<uint64_t>{tempOutVirtual_} : liveInVirtualBits_.denseRow(instructionIndex);
        auto        inConcrete       = DenseBits::row(liveInConcreteBits_, instructionIndex, concreteWordCount);
        uint32_t    firstVirtualWord = 0;
        uint32_t    lastVirtualWord  = virtualWordCount;
        if (compactVirtual)
        {
            firstVirtualWord = virtualWordCount;
            lastVirtualWord  = 0;
            for (const uint32_t successor : successors)
            {
                const auto row = liveInVirtualBits_.row(successor);
                if (row.empty())
                    continue;
                firstVirtualWord = std::min(firstVirtualWord, row.firstWord);
                lastVirtualWord  = std::max(lastVirtualWord, row.endWord());
            }
            for (const uint32_t bit : useVirtualIndices_[instructionIndex])
            {
                firstVirtualWord = std::min(firstVirtualWord, bit >> 6u);
                lastVirtualWord  = std::max(lastVirtualWord, (bit >> 6u) + 1);
            }
            if (firstVirtualWord > lastVirtualWord)
                firstVirtualWord = lastVirtualWord = 0;
            std::ranges::fill(inVirtual.subspan(firstVirtualWord, lastVirtualWord - firstVirtualWord), 0);
            for (const uint32_t successor : successors)
                liveInVirtualBits_.row(successor).mergeInto(inVirtual);
        }
        if (successors.size() == 1)
        {
            SWC_ASSERT(successors[0] < instructionCount_);
            if (!compactVirtual)
                liveInVirtualBits_.row(successors[0]).copyTo(inVirtual);
            std::ranges::copy(DenseBits::row(liveInConcreteBits_, successors[0], concreteWordCount), inConcrete.begin());
        }
        else
        {
            if (!compactVirtual)
                std::ranges::fill(inVirtual, 0);
            std::ranges::fill(inConcrete, 0);
            for (const uint32_t succIdx : successors)
            {
                SWC_ASSERT(succIdx < instructionCount_);
                const auto succInConcrete = DenseBits::row(liveInConcreteBits_, succIdx, concreteWordCount);
                if (!compactVirtual)
                    liveInVirtualBits_.row(succIdx).mergeInto(inVirtual);
                for (size_t word = 0; word < concreteWordCount; ++word)
                    inConcrete[word] |= succInConcrete[word];
            }
        }

        for (const uint32_t bitIndex : defVirtualIndices_[instructionIndex])
            DenseBits::clear(inVirtual, bitIndex);
        for (const uint32_t bitIndex : useVirtualIndices_[instructionIndex])
            DenseBits::set(inVirtual, bitIndex);
        if (compactVirtual)
            liveInVirtualBits_.assignRow(instructionIndex, firstVirtualWord, inVirtual.subspan(firstVirtualWord, lastVirtualWord - firstVirtualWord));
        for (const uint32_t bitIndex : defConcreteIndices_[instructionIndex])
            DenseBits::clear(inConcrete, bitIndex);
        for (const uint32_t bitIndex : useConcreteIndices_[instructionIndex])
            DenseBits::set(inConcrete, bitIndex);
    };

    // Every edge in an acyclic instruction CFG points forward in listing order.
    // One reverse sweep therefore sees final successor rows without a worklist.
    if (!functionHasLoop_)
    {
        for (uint32_t idx = instructionCount_; idx != 0;)
            computeAcyclicLiveIn(--idx);
        liveInVirtualBits_.finishRows();
    }
    else if (compactVirtual)
    {
        // Block rows join virtual and concrete words; concrete bits follow the virtual words.
        const uint32_t concreteBitOffset = virtualWordCount * 64u;
        const auto     transfer          = [&](const uint32_t instructionIndex, const std::span<uint64_t> row) {
            for (const uint32_t bitIndex : defVirtualIndices_[instructionIndex])
                DenseBits::clear(row, bitIndex);
            for (const uint32_t bitIndex : useVirtualIndices_[instructionIndex])
                DenseBits::set(row, bitIndex);
            for (const uint32_t bitIndex : defConcreteIndices_[instructionIndex])
                DenseBits::clear(row, concreteBitOffset + bitIndex);
            for (const uint32_t bitIndex : useConcreteIndices_[instructionIndex])
                DenseBits::set(row, concreteBitOffset + bitIndex);
        };
        const auto publish = [&](const uint32_t instructionIndex, const std::span<const uint64_t> row) {
            liveInVirtualBits_.assignRow(instructionIndex, 0, row.first(virtualWordCount));
            std::ranges::copy(row.subspan(virtualWordCount), DenseBits::row(liveInConcreteBits_, instructionIndex, concreteWordCount).begin());
        };
        blockLiveness.solve(virtualWordCount + concreteWordCount, transfer);
        blockLiveness.publish(transfer, publish);
        liveInVirtualBits_.finishRows();
    }
    else
    {
        worklist_.clear();
        worklist_.reserve(instructionCount_);
        inWorklist_.assign(instructionCount_, 1);
        for (uint32_t idx = 0; idx < instructionCount_; ++idx)
            worklist_.push_back(idx);

        while (!worklist_.empty())
        {
            const uint32_t instructionIndex = worklist_.back();
            worklist_.pop_back();
            inWorklist_[instructionIndex] = 0;
            computeLiveIn(instructionIndex);
            const bool changedVirtual  = DenseBits::copyIfChanged(liveInVirtualBits_.denseRow(instructionIndex), tempOutVirtual_);
            const bool changedConcrete = DenseBits::copyIfChanged(DenseBits::row(liveInConcreteBits_, instructionIndex, concreteWordCount), tempOutConcrete_);
            if (!changedVirtual && !changedConcrete)
                continue;

            for (const uint32_t predIdx : predecessors_[instructionIndex])
            {
                if (inWorklist_[predIdx])
                    continue;

                worklist_.push_back(predIdx);
                inWorklist_[predIdx] = 1;
            }
        }
    }

    // Only calls contribute to these summaries; their concrete live-out set is unused.
    for (const uint32_t idx : callPositions_)
    {
        const bool    hotCall           = idx >= guardedCallPositions_.size() || !guardedCallPositions_[idx];
        const uint8_t weight            = idx < loopDepth_.size() && loopDepth_[idx] ? MicroOptimizationLimits::RegisterAllocation::K_LOOP_CALL_WEIGHT : 1u;
        const auto&   successors        = controlFlowGraph.successors(idx);
        const auto    recordLiveOutWord = [&](const size_t wordIndex, uint64_t wordBits) {
            while (wordBits)
            {
                const uint32_t bitInWord = std::countr_zero(wordBits);
                const size_t   bitIndex  = wordIndex * 64ull + bitInWord;
                SWC_ASSERT(bitIndex < virtualRegs.size());
                vregsLiveAcrossCall_[bitIndex] = 1;
                if (hotCall)
                {
                    // Weight one flat crossing per call, and any in-loop call
                    // enough to dominate: the count decides below whether a
                    // callee-saved register amortizes its prologue traffic.
                    const uint32_t current            = vregsLiveAcrossHotCall_[bitIndex];
                    vregsLiveAcrossHotCall_[bitIndex] = static_cast<uint8_t>(std::min<uint32_t>(current + weight, 255u));
                }
                wordBits &= (wordBits - 1ull);
            }
        };
        if (successors.size() == 1)
        {
            SWC_ASSERT(successors[0] < instructionCount_);
            const auto succInVirtual = liveInVirtualBits_.row(successors[0]);
            for (const auto [wordIndex, wordBits] : succInVirtual)
                recordLiveOutWord(wordIndex, wordBits);
        }
        else
        {
            for (size_t wordIndex = 0; wordIndex < virtualWordCount; ++wordIndex)
            {
                uint64_t wordBits = 0;
                for (const uint32_t succIdx : successors)
                {
                    SWC_ASSERT(succIdx < instructionCount_);
                    wordBits |= liveInVirtualBits_.row(succIdx)[wordIndex];
                }
                recordLiveOutWord(wordIndex, wordBits);
            }
        }
    }
}

void MicroRegisterAllocationPass::computeReachability()
{
    reachableInstructions_.assign(instructionCount_, 0);
    if (!instructionCount_ || controlFlowGraph_ == nullptr)
        return;

    worklist_.clear();
    worklist_.push_back(0);
    reachableInstructions_[0] = 1;

    while (!worklist_.empty())
    {
        const uint32_t instructionIndex = worklist_.back();
        worklist_.pop_back();

        for (const uint32_t succIdx : controlFlowGraph_->successors(instructionIndex))
        {
            SWC_ASSERT(succIdx < instructionCount_);
            if (reachableInstructions_[succIdx])
                continue;

            reachableInstructions_[succIdx] = 1;
            worklist_.push_back(succIdx);
        }
    }
}

void MicroRegisterAllocationPass::computeCurrentLiveOutBits(const uint32_t instructionIndex)
{
    SWC_ASSERT(controlFlowGraph_ != nullptr);

    const auto& successors = controlFlowGraph_->successors(instructionIndex);
    if (successors.size() == 1)
    {
        SWC_ASSERT(successors[0] < instructionCount_);
        const auto succInVirtual  = liveInVirtualBits_.row(successors[0]);
        const auto succInConcrete = DenseBits::row(liveInConcreteBits_, successors[0], denseConcreteRegs_.wordCount());
        succInVirtual.copyTo(tempOutVirtual_);
        std::ranges::copy(succInConcrete, tempOutConcrete_.begin());
        return;
    }

    for (uint64_t& value : tempOutVirtual_)
        value = 0;
    for (uint64_t& value : tempOutConcrete_)
        value = 0;

    for (const uint32_t succIdx : successors)
    {
        SWC_ASSERT(succIdx < instructionCount_);
        const auto                      succInVirtual  = liveInVirtualBits_.row(succIdx);
        const std::span<const uint64_t> succInConcrete = DenseBits::row(liveInConcreteBits_, succIdx, denseConcreteRegs_.wordCount());
        succInVirtual.mergeInto(tempOutVirtual_);
        for (size_t word = 0; word < tempOutConcrete_.size(); ++word)
            tempOutConcrete_[word] |= succInConcrete[word];
    }
}

void MicroRegisterAllocationPass::computeCurrentConcreteLiveOutBits(const uint32_t instructionIndex)
{
    SWC_ASSERT(controlFlowGraph_ != nullptr);

    const auto& successors = controlFlowGraph_->successors(instructionIndex);
    if (successors.size() == 1)
    {
        SWC_ASSERT(successors[0] < instructionCount_);
        const auto succInConcrete = DenseBits::row(liveInConcreteBits_, successors[0], denseConcreteRegs_.wordCount());
        std::ranges::copy(succInConcrete, tempOutConcrete_.begin());
        return;
    }

    for (uint64_t& value : tempOutConcrete_)
        value = 0;

    for (const uint32_t succIdx : successors)
    {
        SWC_ASSERT(succIdx < instructionCount_);
        const std::span<const uint64_t> succInConcrete = DenseBits::row(liveInConcreteBits_, succIdx, denseConcreteRegs_.wordCount());
        for (size_t word = 0; word < tempOutConcrete_.size(); ++word)
            tempOutConcrete_[word] |= succInConcrete[word];
    }
}

void MicroRegisterAllocationPass::markCurrentVirtualLiveOut(const uint32_t instructionIndex, const uint32_t stamp)
{
    SWC_ASSERT(controlFlowGraph_ != nullptr);

    const auto& successors = controlFlowGraph_->successors(instructionIndex);
    if (successors.size() == 1)
    {
        SWC_ASSERT(successors[0] < instructionCount_);
        const auto succInVirtual = liveInVirtualBits_.row(successors[0]);
        for (auto [wordIndex, wordBits] : succInVirtual)
        {
            while (wordBits)
            {
                const uint32_t bitInWord = std::countr_zero(wordBits);
                const size_t   bitIndex  = wordIndex * 64ull + bitInWord;
                SWC_ASSERT(bitIndex < liveStampByDenseIndex_.size());
                liveStampByDenseIndex_[bitIndex] = stamp;
                wordBits &= (wordBits - 1ull);
            }
        }
        return;
    }

    for (size_t wordIndex = 0; wordIndex < denseVirtualRegs_.wordCount(); ++wordIndex)
    {
        uint64_t wordBits = 0;
        for (const uint32_t succIdx : successors)
        {
            SWC_ASSERT(succIdx < instructionCount_);
            wordBits |= liveInVirtualBits_.row(succIdx)[wordIndex];
        }
        while (wordBits)
        {
            const uint32_t bitInWord = std::countr_zero(wordBits);
            const size_t   bitIndex  = wordIndex * 64ull + bitInWord;
            SWC_ASSERT(bitIndex < liveStampByDenseIndex_.size());
            liveStampByDenseIndex_[bitIndex] = stamp;
            wordBits &= (wordBits - 1ull);
        }
    }
}

void MicroRegisterAllocationPass::rebuildCurrentConcreteLiveOutRegs()
{
    const auto& concreteRegs = denseConcreteRegs_.regs();
    currentConcreteLiveOut_.clear();
    for (size_t wordIndex = 0; wordIndex < tempOutConcrete_.size(); ++wordIndex)
    {
        uint64_t wordBits = tempOutConcrete_[wordIndex];
        while (wordBits)
        {
            const uint32_t bitInWord = std::countr_zero(wordBits);
            const size_t   bitIndex  = wordIndex * 64ull + bitInWord;
            SWC_ASSERT(bitIndex < concreteRegs.size());
            currentConcreteLiveOut_.push_back(concreteRegs[bitIndex]);
            wordBits &= (wordBits - 1ull);
        }
    }
}

bool MicroRegisterAllocationPass::isConcreteLiveOutAt(const MicroReg key, const uint32_t instructionIndex) const
{
    SWC_ASSERT(controlFlowGraph_ != nullptr);

    const uint32_t denseIndex = denseConcreteRegs_.find(key);
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX)
        return false;

    const auto& successors = controlFlowGraph_->successors(instructionIndex);
    for (const uint32_t succIdx : successors)
    {
        SWC_ASSERT(succIdx < instructionCount_);
        if (DenseBits::contains(DenseBits::row(liveInConcreteBits_, succIdx, denseConcreteRegs_.wordCount()), denseIndex))
            return true;
    }
    return false;
}

bool MicroRegisterAllocationPass::isInstructionReachable(uint32_t instructionIndex) const
{
    if (instructionIndex >= reachableInstructions_.size())
        return false;

    return reachableInstructions_[instructionIndex] != 0;
}

void MicroRegisterAllocationPass::setupPools()
{
    // Build free lists split by class (int/float) and persistence (transient/persistent).
    intPersistentRegs_.clear();
    floatPersistentRegs_.clear();

    for (const auto reg : conv_->intPersistentRegs)
        intPersistentRegs_.push_back(reg);

    for (const auto reg : conv_->floatPersistentRegs)
        floatPersistentRegs_.push_back(reg);

    freeIntTransient_.clear();
    freeIntPersistent_.clear();
    freeFloatTransient_.clear();
    freeFloatPersistent_.clear();
    freeIntTransient_.reserve(conv_->intRegs.size());
    freeIntPersistent_.reserve(conv_->intRegs.size());
    freeFloatTransient_.reserve(conv_->floatRegs.size());
    freeFloatPersistent_.reserve(conv_->floatRegs.size());

    for (const auto reg : conv_->intRegs)
    {
        if (reg == conv_->framePointer)
            continue;

        // The local-stack-base register is only owed to the function that has one. Holding it
        // back everywhere else costs the scarcest class a carrier for a value that does not
        // exist: the callee-saved pool is what a value living across a call has to ride, and it
        // is six registers wide before this.
        if (context_->debugStackBaseVirtualReg.isValid() && reg == conv_->preferredLocalStackBaseReg())
            continue;

        if (microRegSpanContains(intPersistentRegs_, reg))
            freeIntPersistent_.push_back(reg);
        else
            freeIntTransient_.push_back(reg);
    }

    for (const auto reg : conv_->floatRegs)
    {
        if (microRegSpanContains(floatPersistentRegs_, reg))
            freeFloatPersistent_.push_back(reg);
        else
            freeFloatTransient_.push_back(reg);
    }
}

void MicroRegisterAllocationPass::ensureSpillSlot(VRegState& regState, bool isFloat)
{
    // Allocate spill slots lazily to avoid stack growth for registers that never spill.
    if (regState.hasSpill)
        return;

    const MicroOpBits bits     = isFloat ? regState.floatBits : MicroOpBits::B64;
    const uint64_t    slotSize = getNumBytes(bits);
    spillFrameUsed_            = Math::alignUpU64(spillFrameUsed_, slotSize);

    regState.spillOffset = spillFrameUsed_;
    regState.spillBits   = bits;
    regState.hasSpill    = true;
    spillFrameUsed_ += slotSize;
    context_->passChanged = true;
}

void MicroRegisterAllocationPass::clearRematerialization(VRegState& regState)
{
    regState.rematDefErased   = false;
    regState.rematerializable = false;
    regState.rematImmediate   = {};
    regState.rematBits        = MicroOpBits::B64;
    regState.rematDefInstRef  = MicroInstrRef::invalid();
    regState.rematDefConsumed = false;
    regState.rematIsRelocated = false;
    regState.rematRelocation  = {};
}

void MicroRegisterAllocationPass::noteRematDefConsumed(VRegState& regState)
{
    if (regState.rematDefInstRef.isValid())
        regState.rematDefConsumed = true;
}

void MicroRegisterAllocationPass::retireRematDef(VRegState& regState)
{
    if (!regState.rematDefInstRef.isValid())
        return;

    if (!regState.rematDefConsumed)
    {
        queueErase(regState.rematDefInstRef);
        regState.rematDefErased = true;
    }

    regState.rematDefInstRef  = MicroInstrRef::invalid();
    regState.rematDefConsumed = false;
}

void MicroRegisterAllocationPass::insertPending(const MicroInstrRef beforeRef, const PendingInsert& pendingInst)
{
    const MicroInstrRef insertedRef = instructions_->insertSyntheticBefore(*operands_, beforeRef, pendingInst.op, std::span(pendingInst.ops, pendingInst.numOps));
    if (!pendingInst.hasRelocation)
        return;

    MicroRelocation reloc = pendingInst.relocation;
    reloc.instructionRef  = insertedRef;
    (context_->builder)->addRelocation(reloc);
}

void MicroRegisterAllocationPass::queueErase(const MicroInstrRef instRef)
{
    if (instRef.isValid())
        pendingErasures_.push_back(instRef);
}

void MicroRegisterAllocationPass::flushQueuedErasures()
{
    if (pendingErasures_.empty() || !instructions_)
        return;

    bool erased = false;
    for (const MicroInstrRef ref : pendingErasures_)
        erased |= instructions_->erase(ref);

    if (erased && context_)
        context_->passChanged = true;

    pendingErasures_.clear();
}

void MicroRegisterAllocationPass::setRematerializedImmediate(VRegState& regState, const MicroInstrOperand& immediate, const MicroOpBits opBits)
{
    regState.rematerializable = true;
    regState.rematImmediate   = immediate;
    regState.rematBits        = opBits;
    regState.rematDefConsumed = false;
}

uint64_t MicroRegisterAllocationPass::spillMemOffset(uint64_t spillOffset, int64_t stackDepth)
{
    SWC_ASSERT(spillOffset <= static_cast<uint64_t>(std::numeric_limits<int64_t>::max()));
    auto finalOffset = static_cast<int64_t>(spillOffset);
    finalOffset += stackDepth;
    SWC_ASSERT(finalOffset >= std::numeric_limits<int32_t>::min());
    SWC_ASSERT(finalOffset <= std::numeric_limits<int32_t>::max());
    return static_cast<uint64_t>(finalOffset);
}

void MicroRegisterAllocationPass::queueRematerializedLoad(PendingInsert& out, MicroReg physReg, const VRegState& regState)
{
    SWC_ASSERT(regState.rematerializable);

    // Remaking a float zero as an immediate means staging it through an integer
    // register, because no instruction moves a constant straight into an xmm
    // one. Clearing is a single instruction. Only floats: the integer clear is
    // an xor, and it would wipe flags this insertion point may have live.
    if (!regState.rematIsRelocated && physReg.isAnyFloat() && !regState.rematImmediate.hasWideImmediateValue() && regState.rematImmediate.valueU64 == 0)
    {
        out.op            = MicroInstrOpcode::ClearReg;
        out.numOps        = 2;
        out.ops[0].reg    = physReg;
        out.ops[1].opBits = regState.rematBits;
        return;
    }

    out.op            = regState.rematIsRelocated ? MicroInstrOpcode::LoadRegPtrReloc : MicroInstrOpcode::LoadRegImm;
    out.numOps        = 3;
    out.ops[0].reg    = physReg;
    out.ops[1].opBits = regState.rematBits;
    out.ops[2]        = regState.rematImmediate;

    if (regState.rematIsRelocated)
    {
        out.relocation                = regState.rematRelocation;
        out.relocation.instructionRef = MicroInstrRef::invalid();
        out.relocation.codeOffset     = 0;
        out.hasRelocation             = true;
    }
}

// The emitted spill slots bound a region of the frame that belongs to the allocator alone. A
// post-RA pass reasoning about aliasing needs to know where it is: everything else in the frame
// is a source object, which a pointer can be made to reach.
void MicroRegisterAllocationPass::noteSpillAccess(const uint64_t offset, const MicroOpBits bits)
{
    spillAreaLo_ = std::min(spillAreaLo_, offset);
    spillAreaHi_ = std::max(spillAreaHi_, offset + getNumBytes(bits));
}

void MicroRegisterAllocationPass::queueSpillStore(PendingInsert& out, MicroReg physReg, const VRegState& regState, int64_t stackDepth)
{
    out.op              = MicroInstrOpcode::LoadMemReg;
    out.numOps          = 4;
    out.ops[0].reg      = conv_->stackPointer;
    out.ops[1].reg      = physReg;
    out.ops[2].opBits   = regState.spillBits;
    out.ops[3].valueU64 = spillMemOffset(regState.spillOffset, stackDepth);
    noteSpillAccess(out.ops[3].valueU64, regState.spillBits);
}

void MicroRegisterAllocationPass::queueSpillLoad(PendingInsert& out, MicroReg physReg, const VRegState& regState, int64_t stackDepth)
{
    out.op              = MicroInstrOpcode::LoadRegMem;
    out.numOps          = 4;
    out.ops[0].reg      = physReg;
    out.ops[1].reg      = conv_->stackPointer;
    out.ops[2].opBits   = regState.spillBits;
    out.ops[3].valueU64 = spillMemOffset(regState.spillOffset, stackDepth);
    noteSpillAccess(out.ops[3].valueU64, regState.spillBits);
}

bool MicroRegisterAllocationPass::spillOrRematerializeLiveValue(MicroReg physReg, VRegState& regState, int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    if (regState.rematerializable)
    {
        regState.dirty = false;
        return false;
    }

    const bool hadSpillSlot = regState.hasSpill;
    ensureSpillSlot(regState, physReg.isFloat());
    if (!regState.dirty && hadSpillSlot)
        return false;

    PendingInsert& spillPending = pending.emplace_back();
    queueSpillStore(spillPending, physReg, regState, stackDepth);
    regState.dirty = false;
    return true;
}

void MicroRegisterAllocationPass::updateRematerializationForDef(VRegState& regState, MicroReg virtKey, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* instOps) const
{
    clearRematerialization(regState);
    if (!instOps)
        return;
    if (hasControlFlow_)
    {
        const uint32_t denseIndex = denseVirtualIndex(virtKey);
        if (denseIndex >= definitionCounts_.size() || definitionCounts_[denseIndex] != 1)
            return;
    }

    switch (inst.op)
    {
        case MicroInstrOpcode::LoadRegImm:
            if (instOps[0].reg == virtKey)
            {
                setRematerializedImmediate(regState, instOps[2], instOps[1].opBits);
                regState.rematDefInstRef = instRef;
            }
            return;

        case MicroInstrOpcode::ClearReg:
            if (instOps[0].reg == virtKey)
            {
                MicroInstrOperand zeroImm;
                // Only the clear opcode needs the SIMD register width. The zero operand
                // itself fits in the default scalar representation.
                if (instOps[1].opBits != MicroOpBits::B256)
                    zeroImm.setImmediateValue(ApInt(0, getNumBits(instOps[1].opBits)));
                setRematerializedImmediate(regState, zeroImm, instOps[1].opBits);
                regState.rematDefInstRef = instRef;
            }
            return;

        case MicroInstrOpcode::LoadRegPtrReloc:
        {
            // Remaking one of these costs the same single instruction it cost
            // the first time, so it must never reach a spill slot. Without this
            // an address shared by several uses — which common-subexpression
            // elimination is what creates — turns into a store plus a reload.
            if (instOps[0].reg != virtKey)
                return;
            const uint32_t* snapshotIndex = relocationByDefInstruction_.find(instRef.get());
            if (!snapshotIndex)
                return;

            setRematerializedImmediate(regState, instOps[2], instOps[1].opBits);
            regState.rematDefInstRef  = instRef;
            regState.rematIsRelocated = true;
            regState.rematRelocation  = relocationSnapshots_[*snapshotIndex];
            return;
        }

        case MicroInstrOpcode::LoadRegReg:
            if (instOps[0].reg == virtKey && instOps[1].reg.isVirtual())
            {
                const auto& srcState = stateForVirtual(instOps[1].reg);
                if (srcState.rematerializable && srcState.rematBits == instOps[2].opBits)
                {
                    regState.rematerializable = srcState.rematerializable;
                    regState.rematImmediate   = srcState.rematImmediate;
                    regState.rematBits        = srcState.rematBits;
                    // A relocated address is only an immediate once the emitter
                    // has patched it; carrying the recipe without its relocation
                    // would remake the unpatched word.
                    regState.rematIsRelocated = srcState.rematIsRelocated;
                    regState.rematRelocation  = srcState.rematRelocation;
                    // Don't track this copy as a remat-def: cleaning it up belongs
                    // to the pre-RA copy elimination pass, not to RA's own bookkeeping.
                }
            }
            return;

        default:
            return;
    }
}

void MicroRegisterAllocationPass::applyStackPointerDelta(int64_t& stackDepth, const MicroInstr& inst) const
{
    if (inst.op == MicroInstrOpcode::Push)
    {
        stackDepth += static_cast<int64_t>(sizeof(uint64_t));
        return;
    }

    if (inst.op == MicroInstrOpcode::Pop)
    {
        stackDepth -= static_cast<int64_t>(sizeof(uint64_t));
        return;
    }

    if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
        return;

    const MicroInstrOperand* ops = inst.ops(*operands_);
    if (ops[0].reg != conv_->stackPointer)
        return;
    if (ops[1].opBits != MicroOpBits::B64)
        return;

    const auto immValue = static_cast<int64_t>(ops[3].valueU64);
    if (ops[2].microOp == MicroOp::Subtract)
        stackDepth += immValue;
    else if (ops[2].microOp == MicroOp::Add)
        stackDepth -= immValue;
}

// Propagates the stack depth over the control-flow graph from the entry instruction. Every
// instruction a path can reach gets the depth it runs at, whatever the order of the listing: the
// code of a jump-table case that follows an inlined return epilogue sits after a frame release
// in the listing, yet runs with the whole frame still allocated. An instruction no path reaches
// keeps the minimum value. Returns false when two paths meet with different depths.
bool MicroRegisterAllocationPass::computeStackDepthAt(std::vector<int64_t>& depthAt) const
{
    depthAt.assign(instructionCount_, std::numeric_limits<int64_t>::min());
    if (!instructionCount_ || !controlFlowGraph_)
        return false;

    std::vector<uint32_t> worklist;
    depthAt[0] = 0;
    worklist.push_back(0);
    while (!worklist.empty())
    {
        const uint32_t idx = worklist.back();
        worklist.pop_back();
        int64_t depth = depthAt[idx];

        const MicroInstr* inst = instructions_->ptr(controlFlowGraph_->instructionRefs()[idx]);
        if (!inst)
            return false;
        applyStackPointerDelta(depth, *inst);
        for (const uint32_t succ : controlFlowGraph_->successors(idx))
        {
            SWC_ASSERT(succ < instructionCount_);
            if (depthAt[succ] == std::numeric_limits<int64_t>::min())
            {
                depthAt[succ] = depth;
                worklist.push_back(succ);
            }
            else if (depthAt[succ] != depth)
            {
                return false;
            }
        }
    }

    return true;
}

void MicroRegisterAllocationPass::mergeLabelStackDepth(FlatKeyMap<int64_t>& labelStackDepth, MicroLabelRef labelRef, int64_t stackDepth)
{
    // Keep the first observed depth. Mismatches can happen on dead edges
    // (for example, after a return in linearized IR).
    labelStackDepth.emplace(labelRef.get(), stackDepth);
}

bool MicroRegisterAllocationPass::isCandidateBetter(uint32_t candidateDense, uint32_t currentBestDense, uint32_t instructionIndex, uint32_t stamp) const
{
    if (currentBestDense == MicroDenseRegIndex::K_INVALID_INDEX)
        return true;

    const bool candidateDead = liveStampByDenseIndex_[candidateDense] != stamp;
    const bool bestDead      = liveStampByDenseIndex_[currentBestDense] != stamp;
    if (candidateDead != bestDead)
        return candidateDead;

    const auto& candidateState = states_[candidateDense];
    const auto& bestState      = states_[currentBestDense];

    const bool candidateCleanSpill = candidateState.hasSpill && !candidateState.dirty;
    const bool bestCleanSpill      = bestState.hasSpill && !bestState.dirty;
    if (candidateCleanSpill != bestCleanSpill)
        return candidateCleanSpill;

    const uint32_t candidateDistance = distanceToNextUse(candidateDense, instructionIndex);
    const uint32_t bestDistance      = distanceToNextUse(currentBestDense, instructionIndex);
    if (candidateDistance != bestDistance)
        return candidateDistance > bestDistance;

    // The caller filters every candidate to the same persistent/transient pool.
    const auto& virtualRegs = denseVirtualRegs_.regs();
    return virtualRegs[candidateDense].hash() > virtualRegs[currentBestDense].hash();
}

bool MicroRegisterAllocationPass::selectEvictionCandidate(MicroReg requestVirtKey, uint32_t instructionIndex, bool isFloatReg, bool fromPersistentPool, MicroRegSpan protectedKeys, MicroRegSpan forbiddenPhysRegs, uint32_t stamp, bool allowConcreteLive, MicroReg& outVirtKey, MicroReg& outPhys) const
{
    // Choose mapped virtual reg that is cheapest to evict under current constraints.
    outVirtKey = MicroReg::invalid();
    outPhys    = MicroReg::invalid();

    uint32_t    bestDense   = MicroDenseRegIndex::K_INVALID_INDEX;
    const auto& virtualRegs = denseVirtualRegs_.regs();
    for (const uint32_t mappedDenseIndex : mappedVirtualIndices_)
    {
        SWC_ASSERT(mappedDenseIndex < virtualRegs.size());
        const MicroReg virtKey  = virtualRegs[mappedDenseIndex];
        const auto&    regState = states_[mappedDenseIndex];
        SWC_ASSERT(regState.mapped);
        const MicroReg physReg = regState.phys;

        if (microRegSpanContains(protectedKeys, virtKey))
            continue;
        if (microRegSpanContains(forbiddenPhysRegs, physReg))
            continue;
        if (isFloatReg)
        {
            if (!physReg.isFloat())
                continue;
        }
        else
        {
            if (!physReg.isInt())
                continue;
        }

        const bool isPersistent = isPersistentPhysReg(physReg);
        if (isPersistent != fromPersistentPool)
            continue;

        // Same eligibility as taking a free register: evicting a value does not
        // make its register any more usable. In particular a register a global
        // owns from here on is off limits even though the global itself is
        // never mapped, so it can never be the victim that reveals the clash.
        if (!canUsePhysical(requestVirtKey, instructionIndex, physReg, forbiddenPhysRegs, allowConcreteLive))
            continue;

        if (isCandidateBetter(mappedDenseIndex, bestDense, instructionIndex, stamp))
            bestDense = mappedDenseIndex;
    }

    if (bestDense == MicroDenseRegIndex::K_INVALID_INDEX)
        return false;
    outVirtKey = virtualRegs[bestDense];
    outPhys    = states_[bestDense].phys;
    return true;
}

MicroRegisterAllocationPass::FreePools MicroRegisterAllocationPass::pickFreePools(const AllocRequest& request)
{
    if (request.virtKey.isVirtualInt())
    {
        if (request.needsPersistent)
            return FreePools{&freeIntPersistent_, &freeIntTransient_};

        return FreePools{&freeIntTransient_, freeIntPersistent_.empty() ? nullptr : &freeIntPersistent_};
    }

    SWC_ASSERT(request.virtKey.isVirtualFloat());
    if (request.needsPersistent)
        return FreePools{&freeFloatPersistent_, &freeFloatTransient_};

    // No callee-saved fallback for an ordinary float: every nonvolatile float
    // taken costs the prologue a 16-byte store/load pair, which a short-lived
    // value never repays. Momentary pressure is better served by evicting a
    // caller-saved mapping - the class floor keeps enough of them hull-free.
    return FreePools{&freeFloatTransient_, nullptr};
}

bool MicroRegisterAllocationPass::tryTakePreferredPhysical(const AllocRequest& request, MicroRegSpan forbiddenPhysRegs, const bool allowConcreteLive, MicroReg& outPhys)
{
    if (!request.preferredPhysReg.isValid())
        return false;

    const FreePools pools = pickFreePools(request);
    SWC_ASSERT(pools.primary != nullptr);

    if (tryTakeSpecificPhysical(*pools.primary, request.virtKey, request.instructionIndex, request.preferredPhysReg, forbiddenPhysRegs, allowConcreteLive, outPhys))
        return true;

    if (!pools.secondary)
        return false;

    return tryTakeSpecificPhysical(*pools.secondary, request.virtKey, request.instructionIndex, request.preferredPhysReg, forbiddenPhysRegs, allowConcreteLive, outPhys);
}

bool MicroRegisterAllocationPass::tryTakeFreePhysical(const AllocRequest& request, MicroRegSpan forbiddenPhysRegs, bool allowConcreteLive, MicroReg& outPhys)
{
    const FreePools pools = pickFreePools(request);
    SWC_ASSERT(pools.primary != nullptr);

    if (tryTakeAllowedPhysical(*pools.primary, request.virtKey, request.instructionIndex, forbiddenPhysRegs, allowConcreteLive, outPhys))
        return true;

    if (pools.secondary)
        return tryTakeAllowedPhysical(*pools.secondary, request.virtKey, request.instructionIndex, forbiddenPhysRegs, allowConcreteLive, outPhys);

    return false;
}

void MicroRegisterAllocationPass::unmapVirtReg(VRegState& regState)
{
    if (!regState.mapped)
        return;

    // The original mapping is going away; if nothing ever read it, the defining
    // instruction produced a value no one observed and can be erased post-RA.
    retireRematDef(regState);

    SWC_ASSERT(regState.mappedListIndex != std::numeric_limits<uint32_t>::max());
    SWC_ASSERT(regState.mappedListIndex < mappedVirtualIndices_.size());

    const uint32_t removedListIndex         = regState.mappedListIndex;
    const uint32_t lastDenseIndex           = mappedVirtualIndices_.back();
    mappedVirtualIndices_[removedListIndex] = lastDenseIndex;
    mappedVirtualIndices_.pop_back();

    if (removedListIndex < mappedVirtualIndices_.size())
        states_[lastDenseIndex].mappedListIndex = removedListIndex;

    regState.mapped          = false;
    regState.mappedListIndex = std::numeric_limits<uint32_t>::max();
    regState.phys            = MicroReg::invalid();
}

void MicroRegisterAllocationPass::mapVirtReg(uint32_t denseIndex, MicroReg physReg)
{
    SWC_ASSERT(denseIndex < states_.size());
    SWC_ASSERT(!isPhysRegForbiddenForVirtual(denseVirtualRegs_.regs()[denseIndex], physReg));

    auto& regState = states_[denseIndex];
    if (!regState.mapped)
    {
        regState.mappedListIndex = static_cast<uint32_t>(mappedVirtualIndices_.size());
        mappedVirtualIndices_.push_back(denseIndex);
        regState.mapped = true;
    }

    regState.phys = physReg;

    // Record the physical home the debug local-stack base resolves to. The base is defined once
    // in the prologue and stays resident for the whole function, so its first (defining) mapping
    // is the home all locals are addressed against; capture that and ignore any later reload.
    if (context_->debugStackBaseVirtualReg.isValid() && denseVirtualRegs_.regs()[denseIndex] == context_->debugStackBaseVirtualReg && !context_->debugStackBasePhysReg.isValid())
        context_->debugStackBasePhysReg = physReg;
}

bool MicroRegisterAllocationPass::tryTransferCopySource(const AllocRequest& request, MicroRegSpan forbiddenPhysRegs, const uint32_t stamp, const int64_t stackDepth, std::vector<PendingInsert>& pending, const bool allowLiveSourceSpill, const bool allowConcreteLive, MicroReg& outPhys)
{
    if (!request.transferSource.isVirtual() || request.transferSource == request.virtKey)
        return false;

    const uint32_t sourceDense = denseVirtualIndex(request.transferSource);
    auto&          sourceState = states_[sourceDense];
    if (!sourceState.mapped)
        return false;

    const bool sourceLiveOut = isLiveOut(sourceDense, stamp);
    if (sourceLiveOut && !allowLiveSourceSpill)
        return false;

    const MicroReg sourcePhys = sourceState.phys;
    if (!canUsePhysical(request.virtKey, request.instructionIndex, sourcePhys, forbiddenPhysRegs, allowConcreteLive))
        return false;

    const uint32_t dstDense = request.denseIndex;
    auto&          dstState = states_[dstDense];
    if (dstState.mapped && dstState.phys != sourcePhys)
    {
        const MicroReg dstPhys = dstState.phys;
        unmapVirtReg(dstState);
        returnToFreePool(dstPhys);
    }

    if (sourceLiveOut)
        spillOrRematerializeLiveValue(sourcePhys, sourceState, stackDepth, pending);
    unmapVirtReg(sourceState);
    mapVirtReg(dstDense, sourcePhys);
    outPhys = sourcePhys;
    return true;
}

bool MicroRegisterAllocationPass::selectEvictionCandidateWithFallback(MicroReg requestVirtKey, uint32_t instructionIndex, bool isFloatReg, bool preferPersistentPool, MicroRegSpan protectedKeys, MicroRegSpan forbiddenPhysRegs, uint32_t stamp, bool allowConcreteLive, MicroReg& outVirtKey, MicroReg& outPhys) const
{
    if (selectEvictionCandidate(requestVirtKey, instructionIndex, isFloatReg, preferPersistentPool, protectedKeys, forbiddenPhysRegs, stamp, allowConcreteLive, outVirtKey, outPhys))
        return true;

    return selectEvictionCandidate(requestVirtKey, instructionIndex, isFloatReg, !preferPersistentPool, protectedKeys, forbiddenPhysRegs, stamp, allowConcreteLive, outVirtKey, outPhys);
}

bool MicroRegisterAllocationPass::hasConcreteTouchInRange(const MicroReg physReg, const uint32_t lo, const uint32_t hi) const
{
    return hasConcretePositionInRange(concreteTouchPositionsByDenseIndex_, physReg, lo, hi);
}

bool MicroRegisterAllocationPass::isStraightLineRange(const uint32_t lo, const uint32_t hi) const
{
    // Straight-line means control enters at lo and leaves past hi, exactly once:
    // no branch out, no label to jump into, no call, and nothing that moves the
    // stack pointer. The first three make the save and the restore run as a
    // pair; the last keeps both of them addressing the same slot, since spill
    // addresses are stack-pointer relative and biased by the running depth.
    if (intervalHasCall(lo, hi))
        return false;

    // Live ranges use the original CFG positions. Earlier rewrites have
    // already inserted saves and restores into storage, so counting that
    // mutated listing would inspect a different range.
    const auto refs = controlFlowGraph_->instructionRefs();
    SWC_ASSERT(hi < refs.size());
    for (uint32_t idx = lo; idx <= hi; ++idx)
    {
        const MicroInstr* inst = instructions_->ptr(refs[idx]);
        SWC_ASSERT(inst != nullptr);
        if (inst->op == MicroInstrOpcode::Label || MicroInstrInfo::isTerminatorInstruction(*inst))
            return false;
        if (inst->op == MicroInstrOpcode::Push || inst->op == MicroInstrOpcode::Pop)
            return false;

        int64_t probeDepth = 0;
        applyStackPointerDelta(probeDepth, *inst);
        if (probeDepth != 0)
            return false;
    }

    return true;
}

bool MicroRegisterAllocationPass::tryBorrowReservedRegister(const AllocRequest& request, MicroRegSpan protectedKeys, MicroRegSpan forbiddenPhysRegs, int64_t stackDepth, std::vector<PendingInsert>& pending, MicroReg& outPhys)
{
    // Last resort for a sweep that is not the one which allocated the function.
    // Legalizing the allocator's output asks for a scratch value in a function
    // whose registers are all committed, and the reserved ones are closed to it
    // — so there can be nothing free. The values in the way live under a
    // register's own name and have no spill home, which is exactly what makes
    // taking their register unrecoverable. So give one a home for the length of
    // the borrow: save it to a slot before, read it back after.
    if (context_->isFirstAllocationSweep || context_->globalReservedRegs.empty())
        return false;

    const uint32_t lo         = request.instructionIndex;
    const uint32_t denseIndex = request.denseIndex;
    if (denseIndex == MicroDenseRegIndex::K_INVALID_INDEX || denseIndex >= virtualSpanHi_.size())
        return false;

    const uint32_t hi = virtualSpanHi_[denseIndex];
    if (hi < lo || hi + 1 >= instructionCount_)
        return false;
    if (!isStraightLineRange(lo, hi))
        return false;

    const bool isFloat = request.virtKey.isVirtualFloat();
    for (const MicroReg reg : context_->globalReservedRegs)
    {
        if (reg.isFloat() != isFloat)
            continue;
        if (microRegSpanContains(forbiddenPhysRegs, reg) || microRegSpanContains(protectedKeys, reg))
            continue;
        if (isPhysRegForbiddenForVirtual(request.virtKey, reg))
            continue;
        if (reg == context_->debugStackBasePhysReg)
            continue;

        // The borrow overwrites the register, so nothing inside the range may
        // read or write it under its own name.
        if (hasConcreteTouchInRange(reg, lo, hi))
            continue;

        if (std::ranges::find(pendingBorrowRestores_, reg, &BorrowRestore::physReg) != pendingBorrowRestores_.end())
            continue;
        // A different scratch value can already own this register in the
        // current sweep. Its uses are virtual in the original CFG, so the
        // concrete-touch guard alone cannot see that owner. Expired mappings
        // can remain cached in a function with branches; discard those only
        // after deciding to borrow, just as ordinary eviction would.
        uint32_t mappedOwner = MicroDenseRegIndex::K_INVALID_INDEX;
        for (const uint32_t index : mappedVirtualIndices_)
        {
            if (states_[index].phys == reg)
            {
                mappedOwner = index;
                break;
            }
        }
        if (mappedOwner != MicroDenseRegIndex::K_INVALID_INDEX)
        {
            if (isLiveInAt(mappedOwner, lo) || microRegSpanContains(protectedKeys, denseVirtualRegs_.regs()[mappedOwner]))
                continue;
            unmapVirtReg(states_[mappedOwner]);
        }

        const MicroOpBits bits     = isFloat ? MicroOpBits::B128 : MicroOpBits::B64;
        const uint64_t    slotSize = bits == MicroOpBits::B128 ? 16u : 8u;
        spillFrameUsed_            = Math::alignUpU64(spillFrameUsed_, slotSize);

        const uint64_t slotOffset = spillFrameUsed_;
        spillFrameUsed_ += slotSize;
        context_->passChanged = true;

        PendingInsert& save  = pending.emplace_back();
        save.op              = MicroInstrOpcode::LoadMemReg;
        save.numOps          = 4;
        save.ops[0].reg      = conv_->stackPointer;
        save.ops[1].reg      = reg;
        save.ops[2].opBits   = bits;
        save.ops[3].valueU64 = spillMemOffset(slotOffset, stackDepth);
        noteSpillAccess(save.ops[3].valueU64, bits);

        pendingBorrowRestores_.push_back({.physReg = reg, .slotOffset = slotOffset, .slotBits = bits, .atIndex = hi + 1});

        outPhys = reg;
        return true;
    }

    return false;
}

MicroReg MicroRegisterAllocationPass::allocatePhysical(const AllocRequest& request, MicroRegSpan protectedKeys, MicroRegSpan forbiddenPhysRegs, uint32_t stamp, int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // Prefer free registers; otherwise evict one candidate and spill if needed.
    MicroReg physReg;
    if (tryTakePreferredPhysical(request, forbiddenPhysRegs, false, physReg))
        return physReg;
    if (tryTakeFreePhysical(request, forbiddenPhysRegs, false, physReg))
        return physReg;
    if (tryTakePreferredPhysical(request, forbiddenPhysRegs, true, physReg))
        return physReg;
    if (tryTakeFreePhysical(request, forbiddenPhysRegs, true, physReg))
        return physReg;

    MicroReg victimKey = MicroReg::invalid();
    MicroReg victimReg;

    const bool isFloatReg           = request.virtKey.isVirtualFloat();
    const bool preferPersistentPool = request.needsPersistent;
    if (!selectEvictionCandidateWithFallback(request.virtKey, request.instructionIndex, isFloatReg, preferPersistentPool, protectedKeys, forbiddenPhysRegs, stamp, false, victimKey, victimReg))
    {
        if (!selectEvictionCandidateWithFallback(request.virtKey, request.instructionIndex, isFloatReg, preferPersistentPool, protectedKeys, forbiddenPhysRegs, stamp, true, victimKey, victimReg))
        {
            // Taking over the register of a copy source that is still live is a
            // spill like any other, except that it names its victim in advance
            // instead of choosing one. Tried before eviction it always picked
            // the worst possible victim: a value being copied FROM is by
            // definition about to be read again, while eviction looks for the
            // one whose next use is furthest away. Measured over a release
            // build of the standard library, it was the second largest source
            // of reloads in the whole compiler - 17% of them, four times what
            // eviction under real pressure produces - and four in five of those
            // reloads landed at an instruction that had a register free. It
            // stays as the last resort it should always have been: when nothing
            // can be evicted at all, a named victim beats no register.
            if (tryTransferCopySource(request, forbiddenPhysRegs, stamp, stackDepth, pending, true, true, physReg))
                return physReg;

            MicroReg borrowed;
            if (tryBorrowReservedRegister(request, protectedKeys, forbiddenPhysRegs, stackDepth, pending, borrowed))
                return borrowed;

            // Solvency valve: ordinary floats are kept away from the
            // nonvolatile pool (each taken register costs the prologue a
            // 16-byte store/load pair), but an unallocatable request costs
            // the compile. Only when every caller-saved avenue — free,
            // transfer, eviction, borrow — is exhausted may one be taken.
            if (isFloatReg && tryTakeAllowedPhysical(freeFloatPersistent_, request.virtKey, request.instructionIndex, forbiddenPhysRegs, true, physReg))
                return physReg;

            SWC_INTERNAL_CHECK(false);
        }
    }

    const uint32_t victimDense   = denseVirtualIndex(victimKey);
    auto&          victimState   = states_[victimDense];
    const bool     victimLiveOut = isLiveOut(victimDense, stamp);
    if (victimLiveOut)
        spillOrRematerializeLiveValue(victimReg, victimState, stackDepth, pending);
    unmapVirtReg(victimState);
    return victimReg;
}

void MicroRegisterAllocationPass::recordDestructiveAlias(SmallVector<MicroReg>& liveBases, SmallVector<DestructiveAlias>& concreteAliases, MicroReg dstReg, MicroReg baseReg, const uint32_t stamp, const bool trackVirtualDestConflict) const
{
    if (!baseReg.isVirtual() || !isLiveOut(denseVirtualRegs_.find(baseReg), stamp))
        return;

    if (trackVirtualDestConflict && dstReg.isVirtual())
    {
        if (dstReg != baseReg)
            appendUniqueReg(liveBases, baseReg);
        return;
    }

    if (!dstReg.isInt() && !dstReg.isFloat())
        return;

    for (const auto& alias : concreteAliases)
    {
        if (alias.virtKey == baseReg && alias.physReg == dstReg)
            return;
    }

    DestructiveAlias alias;
    alias.virtKey = baseReg;
    alias.physReg = dstReg;
    concreteAliases.push_back(alias);
}

void MicroRegisterAllocationPass::collectDestructiveLoadConstraints(SmallVector<MicroReg>& liveBases, SmallVector<DestructiveAlias>& concreteAliases, const MicroInstr& inst, const MicroInstrOperand* instOps, const uint32_t stamp) const
{
    if (!instOps)
        return;

    switch (inst.op)
    {
        case MicroInstrOpcode::LoadRegMem:
        case MicroInstrOpcode::LoadVolatileRegMem:
        case MicroInstrOpcode::LoadSignedExtRegMem:
        case MicroInstrOpcode::LoadZeroExtRegMem:
            recordDestructiveAlias(liveBases, concreteAliases, instOps[0].reg, instOps[1].reg, stamp, true);
            break;

        case MicroInstrOpcode::LoadAddrRegMem:
            if (instOps[3].valueU64)
                recordDestructiveAlias(liveBases, concreteAliases, instOps[0].reg, instOps[1].reg, stamp, false);
            break;

        case MicroInstrOpcode::LoadAddrAmcRegMem:
            recordDestructiveAlias(liveBases, concreteAliases, instOps[0].reg, instOps[1].reg, stamp, false);
            recordDestructiveAlias(liveBases, concreteAliases, instOps[0].reg, instOps[2].reg, stamp, false);
            break;

        default:
            break;
    }
}

MicroReg MicroRegisterAllocationPass::assignVirtReg(const AllocRequest& request, MicroRegSpan protectedKeys, MicroRegSpan forbiddenPhysRegs, MicroRegSpan remapForbiddenPhysRegs, uint32_t stamp, int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // Reuse existing mapping when possible, otherwise allocate and load from spill on use.
    const uint32_t denseIndex = request.denseIndex;
    auto&          regState   = states_[denseIndex];

    // Pinned values permanently live in their reserved register: no allocation,
    // transfer, spill, or reload — every def/use simply resolves to that register.
    if (regState.pinned)
        return regState.phys;

    if (!request.isUse && tryTransferCopySource(request, forbiddenPhysRegs, stamp, stackDepth, pending, false, false, regState.phys))
        return regState.phys;

    if (regState.mapped &&
        ((request.isDef && microRegSpanContains(forbiddenPhysRegs, regState.phys)) ||
         microRegSpanContains(remapForbiddenPhysRegs, regState.phys)))
    {
        const MicroReg conflictedPhys = regState.phys;
        if (request.isUse)
            spillOrRematerializeLiveValue(conflictedPhys, regState, stackDepth, pending);
        unmapVirtReg(regState);
        returnToFreePool(conflictedPhys);
    }

    if (regState.mapped)
    {
        // Reusing the original mapping for a use means the defining instruction's
        // physical write is actually observed; keep its remat def alive. It
        // also commits any loop residency holding this pair: the emitted read
        // depends on the register holding the value at the loop header.
        if (request.isUse)
        {
            noteRematDefConsumed(regState);
            if (!activeLoopResidency_.empty())
                markResidencyConsumed(denseIndex, regState.phys);
        }
        return regState.phys;
    }

    const auto physReg = allocatePhysical(request, protectedKeys, forbiddenPhysRegs, stamp, stackDepth, pending);
    SWC_ASSERT(!isReservedByGlobalFor(request.virtKey, physReg, request.instructionIndex));
    mapVirtReg(denseIndex, physReg);

    if (request.isUse)
    {
        PendingInsert& loadPending = pending.emplace_back();
        if (regState.rematerializable)
            queueRematerializedLoad(loadPending, physReg, regState);
        else
            queueSpillLoad(loadPending, physReg, regState, stackDepth);
        regState.dirty = false;
    }

    return physReg;
}

void MicroRegisterAllocationPass::spillMappedVirtualsForConcreteTouches(MicroRegSpan touchedRegs, MicroRegSpan protectedKeys, uint32_t stamp, int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    if (touchedRegs.empty())
        return;

    const auto& virtualRegs = denseVirtualRegs_.regs();
    for (size_t mappedIndex = 0; mappedIndex < mappedVirtualIndices_.size();)
    {
        const uint32_t denseIndex = mappedVirtualIndices_[mappedIndex];
        SWC_ASSERT(denseIndex < virtualRegs.size());
        const MicroReg virtKey  = virtualRegs[denseIndex];
        auto&          regState = states_[denseIndex];
        SWC_ASSERT(regState.mapped);
        const MicroReg physReg = regState.phys;
        if (microRegSpanContains(protectedKeys, virtKey) || !microRegSpanContains(touchedRegs, physReg))
        {
            ++mappedIndex;
            continue;
        }

        if (isLiveOut(denseIndex, stamp))
            spillOrRematerializeLiveValue(physReg, regState, stackDepth, pending);
        unmapVirtReg(regState);
        returnToFreePool(physReg);
    }
}

void MicroRegisterAllocationPass::spillCallLiveOut(uint32_t stamp, int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // Calls may clobber transient regs; force spill of vulnerable live values before call.
    for (size_t mappedIndex = 0; mappedIndex < mappedVirtualIndices_.size();)
    {
        const uint32_t denseIndex = mappedVirtualIndices_[mappedIndex];
        SWC_ASSERT(denseIndex < states_.size());
        auto& regState = states_[denseIndex];
        SWC_ASSERT(regState.mapped);
        const MicroReg physReg = regState.phys;

        if (!requiresCallSpill(denseIndex) || !isLiveOut(denseIndex, stamp))
        {
            ++mappedIndex;
            continue;
        }

        spillOrRematerializeLiveValue(physReg, regState, stackDepth, pending);
        unmapVirtReg(regState);
        returnToFreePool(physReg);
    }
}

void MicroRegisterAllocationPass::saveRestorePinnedAcrossCall(const uint32_t instructionIndex, const int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // A value pinned in a caller-saved register does not survive a call on its
    // own: park it in its slot for exactly the call's duration — store before
    // the call, read back before the next instruction (through
    // pendingBorrowRestores_). The memory traffic lands on the call paths
    // alone; in the common shape those are cold safety-panic blocks, and the
    // straight-line code keeps the pure register form. This stays correct even
    // when a panic call returns through a user panic hook: the value is back
    // in its register before the next instruction runs.
    for (const uint32_t denseIndex : pinnedCallSavedDense_)
    {
        if (instructionIndex < virtualSpanLo_[denseIndex] || instructionIndex > virtualSpanHi_[denseIndex])
            continue;

        auto&          regState = states_[denseIndex];
        PendingInsert& save     = pending.emplace_back();
        queueSpillStore(save, regState.phys, regState, stackDepth);
        pendingBorrowRestores_.push_back({.physReg = regState.phys, .slotOffset = regState.spillOffset, .slotBits = regState.spillBits, .atIndex = instructionIndex + 1});
    }
}

bool MicroRegisterAllocationPass::isUsedByInstruction(const uint32_t denseIndex, const uint32_t instructionIndex) const
{
    if (instructionIndex >= useVirtualIndices_.size())
        return false;
    return std::ranges::find(useVirtualIndices_[instructionIndex], denseIndex) != useVirtualIndices_[instructionIndex].end();
}

void MicroRegisterAllocationPass::flushAllMappedVirtuals(const uint32_t instructionIndex, uint32_t stamp, int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // Control-flow boundaries require a stable memory state for all mapped values.
    // A value the boundary instruction itself reads (the target of a computed
    // jump) keeps its register: it may be dead after the jump, so no store is
    // owed, but dropping it would make the jump reload a home that was never
    // written.
    size_t kept = 0;
    for (const uint32_t denseIndex : mappedVirtualIndices_)
    {
        SWC_ASSERT(denseIndex < states_.size());
        auto& regState = states_[denseIndex];
        SWC_ASSERT(regState.mapped);
        const MicroReg physReg = regState.phys;
        const bool     liveOut = isLiveOut(denseIndex, stamp);
        if (!liveOut && isUsedByInstruction(denseIndex, instructionIndex))
        {
            regState.mappedListIndex      = static_cast<uint32_t>(kept);
            mappedVirtualIndices_[kept++] = denseIndex;
            continue;
        }

        if (liveOut)
            spillOrRematerializeLiveValue(physReg, regState, stackDepth, pending);
        regState.mapped          = false;
        regState.mappedListIndex = std::numeric_limits<uint32_t>::max();
        regState.phys            = MicroReg::invalid();
        returnToFreePool(physReg);
    }

    mappedVirtualIndices_.resize(kept);
}

void MicroRegisterAllocationPass::dropMappedVirtualNoStore(const uint32_t denseIndex)
{
    // Same unmapping as the full flush - no rematerialization retirement, the
    // register goes back to its pool - for a value whose memory home is
    // already coherent, so no store is owed.
    auto& regState = states_[denseIndex];
    SWC_ASSERT(regState.mapped);

    const MicroReg physReg          = regState.phys;
    const uint32_t removedListIndex = regState.mappedListIndex;
    SWC_ASSERT(removedListIndex < mappedVirtualIndices_.size());

    const uint32_t lastDenseIndex           = mappedVirtualIndices_.back();
    mappedVirtualIndices_[removedListIndex] = lastDenseIndex;
    mappedVirtualIndices_.pop_back();
    if (removedListIndex < mappedVirtualIndices_.size())
        states_[lastDenseIndex].mappedListIndex = removedListIndex;

    regState.mapped          = false;
    regState.mappedListIndex = std::numeric_limits<uint32_t>::max();
    regState.phys            = MicroReg::invalid();
    returnToFreePool(physReg);
}

void MicroRegisterAllocationPass::flushAtBoundary(const uint32_t instructionIndex, const MicroInstr& inst, uint32_t stamp, int64_t stackDepth, std::vector<PendingInsert>& pending)
{
    // The write-back protocol. Memory stays the truth at every control-flow
    // boundary - live dirty values are stored, exactly as the full flush
    // did - but the register mapping is a cache that survives the boundary
    // instead of being dropped:
    //
    //   - On the fall-through of a conditional jump, the mapping is simply
    //     still valid: the store made memory coherent, the register still
    //     holds the value.
    //   - On the taken edge, the register ALSO still holds that edge's value
    //     when the target's join keeps the mapping (below); otherwise the
    //     target reloads from the coherent home, which is the old behavior.
    //   - At a join label, a mapping survives only if every incoming edge
    //     agrees on it: the fall-through edge contributes the current state,
    //     and each jump edge contributed a snapshot recorded when the jump
    //     was processed. A register kept this way holds a per-path value the
    //     same way the home slot would, so agreement on (value, register) is
    //     the whole requirement. Everything else is dropped without a store,
    //     because the store phase above already made memory coherent.
    //   - A label with a back-edge predecessor drops everything: the linear
    //     scan has not seen the back-edge state yet. Loop-resident values are
    //     the hull mechanism's job; this path serves forward joins - if/else
    //     merges inside hot loops, and the label stitches of fully unrolled
    //     code.
    //
    // Nothing here emits a reconciliation copy: a mapping either agrees on
    // every edge or dies. That is what keeps this sound without splitting
    // critical edges.
    // A kept mapping holds its register until the value's next use; a far
    // next use makes that a hostage, not a cache — the local allocator loses
    // a scratch register for dozens of instructions to save one reload. The
    // bound keeps the tight-loop and join-heavy shapes (next use within a
    // few instructions) and releases the rest, clean, to the pool. A value a
    // surrounding loop's residency committed to is exempt: dropping it here
    // would only make the back-edge fixup reload it again every iteration.
    using MicroOptimizationLimits::RegisterAllocation::K_KEEP_MAX_NEXT_USE_DISTANCE;

    const LoopRegion* sealedRegion = inst.op == MicroInstrOpcode::Label ? findSealedLoopRegion(instructionIndex) : nullptr;

    // Store phase: identical coverage to the full flush.
    for (size_t listIndex = 0; listIndex < mappedVirtualIndices_.size();)
    {
        const uint32_t denseIndex = mappedVirtualIndices_[listIndex];
        SWC_ASSERT(denseIndex < states_.size());
        auto& regState = states_[denseIndex];
        SWC_ASSERT(regState.mapped);

        if (!isLiveOut(denseIndex, stamp))
        {
            // The boundary instruction's own operand (a computed jump's target)
            // stays in its register; nothing after the jump needs its home.
            if (isUsedByInstruction(denseIndex, instructionIndex))
            {
                ++listIndex;
                continue;
            }

            dropMappedVirtualNoStore(denseIndex);
            continue; // swap-erase: same listIndex now holds another entry
        }

        spillOrRematerializeLiveValue(regState.phys, regState, stackDepth, pending);

        if (!sealedRegion &&
            distanceToNextUse(denseIndex, instructionIndex) > K_KEEP_MAX_NEXT_USE_DISTANCE &&
            !isExpectedResident(denseIndex))
        {
            dropMappedVirtualNoStore(denseIndex);
            continue;
        }

        ++listIndex;
    }

    if (inst.op == MicroInstrOpcode::Label)
    {
        // A sealed loop's header commits to the arriving state instead of
        // joining edges: the store phase above made every home coherent, the
        // preloads seed what the loop reads from memory, and every back-edge
        // will restore exactly this state (conformLoopResidency) — so both
        // sides of each back-edge agree by construction and no intersection
        // is needed.
        if (sealedRegion)
        {
            beginLoopResidency(*sealedRegion, stackDepth, pending);
            return;
        }
        // Join: intersect the surviving mappings with every incoming edge.
        bool dropAll = false;

        SmallVector<const BoundarySnapshot*, 4> edgeSnapshots;
        if (instructionIndex < predecessors_.size())
        {
            for (const uint32_t pred : predecessors_[instructionIndex])
            {
                if (pred >= instructionIndex)
                {
                    dropAll = true; // back-edge: state unseen
                    break;
                }
                if (fallThroughStateValid_ && pred + 1 == instructionIndex)
                    continue; // fall-through edge: the current state
                const uint32_t* snapshotSlot = boundarySnapshotSlots_.find(pred);
                if (!snapshotSlot)
                {
                    dropAll = true; // edge with no recorded state
                    break;
                }
                edgeSnapshots.push_back(&boundarySnapshots_[*snapshotSlot]);
            }
        }
        else
        {
            dropAll = true;
        }

        for (size_t listIndex = 0; listIndex < mappedVirtualIndices_.size();)
        {
            const uint32_t denseIndex = mappedVirtualIndices_[listIndex];
            const MicroReg physReg    = states_[denseIndex].phys;

            bool keep = !dropAll;
            for (const BoundarySnapshot* snapshot : edgeSnapshots)
            {
                if (!keep)
                    break;
                bool found = false;
                for (const auto& [snapDense, snapPhys] : *snapshot)
                {
                    if (snapDense == denseIndex)
                    {
                        found = snapPhys == physReg;
                        break;
                    }
                }
                keep = found;
            }

            if (keep)
            {
                ++listIndex;
                continue;
            }
            dropMappedVirtualNoStore(denseIndex);
        }

        if (!fallThroughStateValid_ && !dropAll && !edgeSnapshots.empty())
            adoptBoundarySnapshots(instructionIndex, std::span(edgeSnapshots.begin(), edgeSnapshots.size()));
    }
    else if (inst.op == MicroInstrOpcode::JumpCond)
    {
        // Record this edge's state for the target label's join. The store
        // phase ran, so every recorded mapping has a coherent home on this
        // edge as well.
        uint32_t slot;
        if (const uint32_t* recordedSlot = boundarySnapshotSlots_.find(instructionIndex))
            slot = *recordedSlot;
        else
        {
            slot = boundarySnapshotCount_++;
            if (slot == boundarySnapshots_.size())
                boundarySnapshots_.emplace_back();
            boundarySnapshotSlots_.emplace(instructionIndex, slot);
        }

        BoundarySnapshot& snapshot = boundarySnapshots_[slot];
        snapshot.clear();
        for (const uint32_t denseIndex : mappedVirtualIndices_)
        {
            snapshot.push_back({denseIndex, states_[denseIndex].phys});
            if (denseIndex < edgeRegisterHint_.size())
                edgeRegisterHint_[denseIndex] = states_[denseIndex].phys;

            // Exporting a residency pair through a snapshot is a read of it:
            // the adoption at the target lets later code read the register on
            // every iteration this edge can leave from, so the back-edge must
            // keep restoring the pair — it can never be demoted as unread.
            if (!activeLoopResidency_.empty())
                markResidencyConsumed(denseIndex, states_[denseIndex].phys);
        }
    }
}

void MicroRegisterAllocationPass::adoptBoundarySnapshots(const uint32_t instructionIndex, const std::span<const BoundarySnapshot* const> edgeSnapshots)
{
    // A label the instruction before it does not fall into is not reached by the
    // state the linear scan is holding: that state belongs to a path that ended
    // at the jump or return above. Intersecting with it drops mappings that are
    // valid on every edge that does arrive here, and the block then reloads a
    // live set already sitting in registers - the else arm of every diamond paid
    // for it. Rebuild the state from the edges instead of from the listing.
    //
    // What a snapshot promises is exactly what is needed: nothing executes
    // between the jump that recorded it and this label, so the register named
    // there still holds the value on that edge. A value is taken back only when
    // every edge agrees on the same register, which is the same rule the
    // intersection above applies, and only when the register is still free and
    // allowed here.
    SWC_ASSERT(!edgeSnapshots.empty());
    const auto& virtualRegs = denseVirtualRegs_.regs();

    for (const auto& [denseIndex, physReg] : *edgeSnapshots.front())
    {
        bool agreed = true;
        for (size_t snapshotIndex = 1; snapshotIndex < edgeSnapshots.size() && agreed; ++snapshotIndex)
        {
            agreed = false;
            for (const auto& [otherDense, otherPhys] : *edgeSnapshots[snapshotIndex])
            {
                if (otherDense != denseIndex)
                    continue;
                agreed = otherPhys == physReg;
                break;
            }
        }

        if (!agreed || denseIndex >= virtualRegs.size())
            continue;

        const MicroReg virtKey = virtualRegs[denseIndex];
        if (!isLiveInAt(denseIndex, instructionIndex))
            continue;

        auto& regState = states_[denseIndex];
        if (regState.mapped || regState.pinned || regState.rematDefErased)
            continue;

        // The home is coherent: the boundary that recorded the snapshot stored
        // the value (or holds it rematerializable) before recording it.
        SmallVector<MicroReg>& transientPool  = physReg.isFloat() ? freeFloatTransient_ : freeIntTransient_;
        SmallVector<MicroReg>& persistentPool = physReg.isFloat() ? freeFloatPersistent_ : freeIntPersistent_;

        MicroReg taken = MicroReg::invalid();
        if (!tryTakeSpecificPhysical(transientPool, virtKey, instructionIndex, physReg, MicroRegSpan{}, false, taken) &&
            !tryTakeSpecificPhysical(persistentPool, virtKey, instructionIndex, physReg, MicroRegSpan{}, false, taken))
            continue;

        mapVirtReg(denseIndex, physReg);
        regState.dirty = false;
        if (denseIndex < edgeRegisterHint_.size())
            edgeRegisterHint_[denseIndex] = physReg;
    }
}

void MicroRegisterAllocationPass::clearAllMappedVirtuals()
{
    for (const uint32_t denseIndex : mappedVirtualIndices_)
    {
        auto& regState = states_[denseIndex];
        SWC_ASSERT(regState.mapped);
        retireRematDef(regState);
        const MicroReg physReg   = regState.phys;
        regState.mapped          = false;
        regState.mappedListIndex = std::numeric_limits<uint32_t>::max();
        regState.phys            = MicroReg::invalid();
        returnToFreePool(physReg);
    }

    mappedVirtualIndices_.clear();
}

void MicroRegisterAllocationPass::expireDeadMappings(uint32_t stamp)
{
    // Eager expiry is an optimization of this pass's bookkeeping, not of the
    // emitted code, so skipping it under control flow costs nothing: a dead
    // mapping is already reclaimable for free on demand. isCandidateBetter
    // ranks dead victims first, and allocatePhysical evicts one without
    // emitting a spill, so the allocator never spills a live value while a dead
    // one holds a register. flushAllMappedVirtuals and
    // spillMappedVirtualsForConcreteTouches likewise skip dead values.
    //
    // The boundary flush in rewriteInstructions still moves live values through
    // memory at terminators and joins. Eager expiry cannot change those transfers.
    if (hasControlFlow_)
        return;

    for (size_t mappedIndex = 0; mappedIndex < mappedVirtualIndices_.size();)
    {
        const uint32_t denseIndex = mappedVirtualIndices_[mappedIndex];
        SWC_ASSERT(denseIndex < states_.size());
        if (isLiveOut(denseIndex, stamp))
        {
            ++mappedIndex;
            continue;
        }

        auto&          regState = states_[denseIndex];
        const MicroReg deadReg  = regState.phys;
        unmapVirtReg(regState);
        returnToFreePool(deadReg);
    }
}

void MicroRegisterAllocationPass::rewriteInstructions()
{
    // Rematerialized address loads need the original relocation. Snapshot only
    // on this fallback path, before inserted loads grow the builder's vector.
    for (const MicroRelocation& reloc : context_->builder->codeRelocations())
    {
        if (reloc.instructionRef.isValid())
        {
            relocationByDefInstruction_.getOrInsert(reloc.instructionRef.get()) = static_cast<uint32_t>(relocationSnapshots_.size());
            relocationSnapshots_.push_back(reloc);
        }
    }

    // Main rewrite pass:
    // 1) assign physical registers for each virtual operand,
    // 2) queue spill loads/stores around the instruction,
    // 3) release dead mappings.
    liveStampByDenseIndex_.assign(denseVirtualRegs_.regs().size(), 0);
    uint32_t stamp      = 1;
    uint32_t idx        = 0;
    int64_t  stackDepth = 0;
    // The stack depth each jump target was first reached at, by label id: only looked up.
    FlatKeyMap<int64_t> labelStackDepth;
    // The depth of every instruction along the control-flow graph, when the paths agree. A label
    // reached only through a jump table gets its depth here; the map above sees conditional jumps only.
    std::vector<int64_t> cfgStackDepth;
    if (!hasControlFlow_ || !computeStackDepthAt(cfgStackDepth))
        cfgStackDepth.clear();
    deferredLoopCarriedStores_.clear();

    // Register mappings may survive a control-flow boundary only when the CFG
    // is precise: the join intersection walks predecessor lists, and an edge
    // the CFG cannot see (computed jump, unresolvable target) would make a
    // kept register silently wrong. When the gate is off, every boundary
    // falls back to the full flush.
    boundarySnapshotSlots_.clear();
    boundarySnapshotCount_ = 0;
    fallThroughStateValid_ = true;
    keepAcrossBoundaries_  = hasControlFlow_ && controlFlowGraph_ != nullptr && !controlFlowGraph_->hasUnsupportedControlFlowForCfgLiveness() && controlFlowGraph_->supportsDeadCodeLiveness();
    // Only boundary snapshots produce these hints. Linear and unsupported
    // functions need no per-virtual-register initialization.
    if (keepAcrossBoundaries_)
        edgeRegisterHint_.assign(denseVirtualRegs_.regs().size(), MicroReg::invalid());
    else
        edgeRegisterHint_.clear();

    // Loop residency needs the same CFG precision the write-back protocol
    // does: a kept register is only sound when every edge into the region is
    // known. Only the sweep that allocates the whole function runs it: a
    // later legalize sweep allocates a handful of scratch values into
    // committed code, where a kept or preloaded register has almost nothing
    // to win and everything to collide with.
    sealedLoopRegions_.clear();
    activeLoopResidency_.clear();
    if (keepAcrossBoundaries_ && context_->isFirstAllocationSweep)
        collectLoopRegions(sealedLoopRegions_);
    for (auto it = instructions_->view().begin(), endIt = instructions_->view().end(); it != endIt && idx < instructionCount_; ++it)
    {
        if (stamp == std::numeric_limits<uint32_t>::max())
        {
            std::ranges::fill(liveStampByDenseIndex_, 0);
            stamp = 1;
        }
        ++stamp;

        markCurrentVirtualLiveOut(idx, stamp);
        advanceCurrentPositionCursors(idx);
        bool       concreteLiveOutRegsReady = false;
        const bool currentReachable         = !hasControlFlow_ || isInstructionReachable(idx);

        if (it->op == MicroInstrOpcode::Label)
        {
            if (currentReachable)
            {
                const MicroInstrOperand* ops = it->ops(*operands_);
                const MicroLabelRef      labelRef(static_cast<uint32_t>(ops[0].valueU64));
                if (idx < cfgStackDepth.size() && cfgStackDepth[idx] != std::numeric_limits<int64_t>::min())
                    stackDepth = cfgStackDepth[idx];
                else if (const int64_t* labelDepth = labelStackDepth.find(labelRef.get()))
                    stackDepth = *labelDepth;
            }
        }

        const MicroInstrRef instructionRef = it.current;
        const bool          isCall         = instructionUseDefs_[idx].isCall;
        const bool          isTerminator   = MicroInstrInfo::isTerminatorInstruction(*it);

        // Flush the write-through stores queued by the previous instruction's
        // loop-carried defs. They land right after that instruction (before this
        // one) so the value's home slot is updated before any boundary flush,
        // call, or branch of the current instruction can act on it.
        for (const auto& storeInst : deferredLoopCarriedStores_)
            insertPending(instructionRef, storeInst);
        deferredLoopCarriedStores_.clear();

        // Give back a register borrowed from a previous sweep, now that the
        // value that borrowed it is past its last use. The range was checked to
        // be straight-line, so this reload runs exactly once for its save, and
        // at the same stack depth.
        size_t retainedRestores = 0;
        for (size_t restoreIndex = 0; restoreIndex < pendingBorrowRestores_.size(); ++restoreIndex)
        {
            const BorrowRestore& restore = pendingBorrowRestores_[restoreIndex];
            if (restore.atIndex != idx)
            {
                if (retainedRestores != restoreIndex)
                    pendingBorrowRestores_[retainedRestores] = restore;
                ++retainedRestores;
                continue;
            }

            PendingInsert reload;
            reload.op              = MicroInstrOpcode::LoadRegMem;
            reload.numOps          = 4;
            reload.ops[0].reg      = restore.physReg;
            reload.ops[1].reg      = conv_->stackPointer;
            reload.ops[2].opBits   = restore.slotBits;
            reload.ops[3].valueU64 = spillMemOffset(restore.slotOffset, stackDepth);
            noteSpillAccess(reload.ops[3].valueU64, restore.slotBits);
            insertPending(instructionRef, reload);
        }
        // Both reload emission and retained requests keep their original order.
        pendingBorrowRestores_.resize(retainedRestores);

        // With globals assigned, this is expected to spill nothing: a value
        // still live here either owns a register for its whole range or kept a
        // memory home. It stays as the fallback for the latter.
        if (isFlushBoundary(idx, *it))
        {
            boundaryPending_.clear();
            if (keepAcrossBoundaries_)
                flushAtBoundary(idx, *it, stamp, stackDepth, boundaryPending_);
            else
                flushAllMappedVirtuals(idx, stamp, stackDepth, boundaryPending_);
            for (const auto& pendingInst : boundaryPending_)
            {
                insertPending(instructionRef, pendingInst);
            }
        }

        // On a back-edge, restore the header's committed state before the
        // jump's own operands are allocated: a fixup emitted after them could
        // overwrite a register the jump just chose to read. The pair values
        // are then protected from the jump's allocation below, so nothing can
        // break the state between here and the label.
        if (!activeLoopResidency_.empty())
        {
            boundaryPending_.clear();
            conformLoopResidency(idx, stackDepth, boundaryPending_);
            for (const auto& pendingInst : boundaryPending_)
            {
                insertPending(instructionRef, pendingInst);
            }
        }

        // A fixed-register write must never land on a register a global owns at
        // this point: the global is not in the mapping, so nothing else would
        // notice the clobber.
        if constexpr (SWC_HAS_ASSERT)
        {
            for (const uint32_t concreteDense : defConcreteIndices_[idx])
            {
                const MicroReg concreteReg = denseConcreteRegs_.regs()[concreteDense];
                const uint32_t globalDense = denseGlobalPhysRegs_.find(concreteReg);
                if (globalDense == MicroDenseRegIndex::K_INVALID_INDEX || globalDense >= globalRangesByPhysDense_.size())
                    continue;
                for (const GlobalRange& range : globalRangesByPhysDense_[globalDense])
                {
                    // A call's implicit clobber of a call-saved pinned register is
                    // the one expected overlap: the value sits parked in its slot
                    // for exactly the call's duration.
                    if (isCall && isPinnedCallSavedOwner(range.ownerDense))
                        continue;
                    SWC_ASSERT(idx < range.lo || idx > range.hi);
                }
            }
        }

        const MicroInstrDef&      info               = MicroInstr::info(it->op);
        const bool                hasRegisterEffects = hasExplicitRegisterOperands(info) || info.flags.has(MicroInstrFlagsE::EncoderRegUseDef);
        MicroInstrOperand*        instOps            = hasRegisterEffects ? it->ops(*operands_) : nullptr;
        const auto                modes              = instOps ? info.resolvedRegModes(instOps) : info.regModes;
        SmallVector<MicroReg>     protectedKeys;
        SmallVector<AllocRequest> allocRequests;
        if (instOps)
        {
            for (size_t operand = 0; operand < modes.size(); ++operand)
            {
                const MicroInstrRegMode mode = modes[operand];
                if (mode == MicroInstrRegMode::None)
                    continue;
                const MicroReg reg = instOps[operand].reg;
                if (!reg.isVirtual())
                    continue;

                AllocRequest* existing = nullptr;
                for (auto& request : allocRequests)
                {
                    if (request.virtKey == reg)
                    {
                        existing = &request;
                        break;
                    }
                }

                if (!existing)
                {
                    protectedKeys.push_back(reg);
                    auto& request            = allocRequests.emplace_back();
                    request.denseIndex       = denseVirtualIndex(reg);
                    request.virtKey          = reg;
                    request.instructionIndex = idx;
                    existing                 = &request;
                }

                existing->isUse |= mode == MicroInstrRegMode::Use || mode == MicroInstrRegMode::UseDef;
                existing->isDef |= mode == MicroInstrRegMode::Def || mode == MicroInstrRegMode::UseDef;
            }
        }

        // On a back-edge, the header's committed pairs were just restored
        // (conformLoopResidency above); the jump's own operand allocation must
        // not evict one, or the state would be broken with nothing left to
        // repair it before the label.
        if (!activeLoopResidency_.empty())
        {
            const auto& vregsForPairs = denseVirtualRegs_.regs();
            for (const LoopResidency& residency : activeLoopResidency_)
            {
                if (!residency.backEdgeAtCurrentInstruction)
                    continue;
                for (const auto& [expectedDense, expectedPhys] : residency.expected)
                    appendUniqueReg(protectedKeys, vregsForPairs[expectedDense]);
            }
        }

        for (auto& request : allocRequests)
        {
            if (instOps && request.isDef && !request.isUse && isRegisterCopyLike(it->op) && instOps[0].reg == request.virtKey)
            {
                const MicroReg srcReg = instOps[1].reg;
                if (request.virtKey.isSameClass(srcReg))
                {
                    if (srcReg.isVirtual())
                        request.transferSource = srcReg;
                    else if (srcReg.isInt() || srcReg.isFloat())
                        request.preferredPhysReg = srcReg;
                }
            }

            // Failing anything better, put a value back where the last edge left it. The two arms of
            // a diamond otherwise pick freely, the join finds them disagreeing and drops the mapping,
            // and the value both arms just computed goes to memory and comes back. A value that a
            // copy can keep in its source register is left alone: outranking that transfer was
            // measured to change nothing, so the cheaper rule stands.
            if (request.preferredPhysReg.isValid() || request.transferSource.isValid())
                continue;
            const uint32_t denseIndex = request.denseIndex;
            if (denseIndex < edgeRegisterHint_.size() && edgeRegisterHint_[denseIndex].isValid())
                request.preferredPhysReg = edgeRegisterHint_[denseIndex];
        }

        std::ranges::stable_sort(allocRequests, compareAllocRequests);

        SmallVector<MicroReg> mentionedConcreteRegs;
        mentionedConcreteRegs.reserve(useConcreteIndices_[idx].size() + defConcreteIndices_[idx].size());
        // Liveness already keeps concrete uses and definitions unique in first-use order.
        // Only the definition list can overlap the uses appended here.
        for (const uint32_t denseIndex : useConcreteIndices_[idx])
            mentionedConcreteRegs.push_back(denseConcreteRegs_.regs()[denseIndex]);
        for (const uint32_t denseIndex : defConcreteIndices_[idx])
            appendUniqueReg(mentionedConcreteRegs, denseConcreteRegs_.regs()[denseIndex]);

        SmallVector<MicroReg> addressSourceRegs;
        addressSourceRegs.reserve(2);
        if (instOps)
        {
            if (it->op == MicroInstrOpcode::LoadAddrRegMem)
            {
                const MicroReg baseReg = instOps[1].reg;
                if ((baseReg.isInt() || baseReg.isFloat()) && isConcreteLiveOutAt(baseReg, idx))
                    appendUniqueReg(addressSourceRegs, baseReg);
            }
            else if (it->op == MicroInstrOpcode::LoadAddrAmcRegMem)
            {
                const MicroReg baseReg = instOps[1].reg;
                if ((baseReg.isInt() || baseReg.isFloat()) && isConcreteLiveOutAt(baseReg, idx))
                    appendUniqueReg(addressSourceRegs, baseReg);

                const MicroReg mulReg = instOps[2].reg;
                if ((mulReg.isInt() || mulReg.isFloat()) && isConcreteLiveOutAt(mulReg, idx))
                    appendUniqueReg(addressSourceRegs, mulReg);
            }
        }

        SmallVector<MicroReg> destructiveLoadLiveBases;
        destructiveLoadLiveBases.reserve(1);
        SmallVector<DestructiveAlias> destructiveConcreteAliases;
        destructiveConcreteAliases.reserve(2);
        collectDestructiveLoadConstraints(destructiveLoadLiveBases, destructiveConcreteAliases, *it, instOps, stamp);

        pending_.clear();

        spillMappedVirtualsForConcreteTouches(mentionedConcreteRegs, protectedKeys, stamp, stackDepth, pending_);

        struct AssignedPhysReg
        {
            MicroReg virtKey = MicroReg::invalid();
            MicroReg physReg = MicroReg::invalid();
        };

        SmallVector<AssignedPhysReg> assignedPhysRegs;
        assignedPhysRegs.reserve(allocRequests.size());

        for (const auto& requestInfo : allocRequests)
        {
            AllocRequest request                  = requestInfo;
            const bool   isDeadIndirectCallTarget = it->op == MicroInstrOpcode::CallIndirect &&
                                                  instOps && instOps[0].reg == request.virtKey &&
                                                  request.isUse && !request.isDef && !isLiveOut(request.denseIndex, stamp);

            const bool defOnlyCopyFromConcrete = request.isDef &&
                                                 !request.isUse &&
                                                 instOps &&
                                                 instOps[0].reg == request.virtKey &&
                                                 ((it->op == MicroInstrOpcode::LoadRegReg && !instOps[1].reg.isVirtual()) ||
                                                  (it->op == MicroInstrOpcode::LoadSignedExtRegReg && !instOps[1].reg.isVirtual()) ||
                                                  (it->op == MicroInstrOpcode::LoadZeroExtRegReg && !instOps[1].reg.isVirtual()));
            if (defOnlyCopyFromConcrete && !concreteLiveOutRegsReady)
            {
                computeCurrentConcreteLiveOutBits(idx);
                rebuildCurrentConcreteLiveOutRegs();
                concreteLiveOutRegsReady = true;
            }

            SmallVector<MicroReg> forbiddenPhysRegs;
            forbiddenPhysRegs.reserve((defOnlyCopyFromConcrete ? currentConcreteLiveOut_.size() : 0) + addressSourceRegs.size() + mentionedConcreteRegs.size() + assignedPhysRegs.size());
            SmallVector<MicroReg> remapForbiddenPhysRegs;
            remapForbiddenPhysRegs.reserve(1 + mentionedConcreteRegs.size() + assignedPhysRegs.size());
            if (defOnlyCopyFromConcrete && (context_->isFirstAllocationSweep || !context_->intervalAllocated))
            {
                for (const MicroReg key : currentConcreteLiveOut_)
                {
                    if (!request.virtKey.isSameClass(key))
                        continue;
                    if (!isConcreteLiveInAt(denseConcreteRegs_.find(key), idx))
                        continue;
                    if (microRegSpanContains(mentionedConcreteRegs, key))
                        continue;
                    forbiddenPhysRegs.push_back(key);
                }
            }

            for (const MicroReg key : addressSourceRegs)
            {
                appendUniqueReg(forbiddenPhysRegs, key);
            }

            for (const MicroReg key : destructiveLoadLiveBases)
            {
                if (!request.isDef || key == request.virtKey)
                    continue;

                const auto& protectedState = stateForVirtual(key);
                if (!protectedState.mapped)
                    continue;

                const MicroReg protectedPhys = protectedState.phys;
                appendUniqueReg(forbiddenPhysRegs, protectedPhys);
            }

            for (const auto& alias : destructiveConcreteAliases)
            {
                if (alias.virtKey != request.virtKey || microRegSpanContains(forbiddenPhysRegs, alias.physReg))
                    continue;

                forbiddenPhysRegs.push_back(alias.physReg);
                appendUniqueReg(remapForbiddenPhysRegs, alias.physReg);
            }

            if (!isRegisterCopyLike(it->op))
            {
                for (const MicroReg key : mentionedConcreteRegs)
                {
                    if (!request.virtKey.isSameClass(key))
                        continue;

                    const uint32_t concreteDense     = denseConcreteRegs_.find(key);
                    const bool     isCallClobberOnly = isDeadIndirectCallTarget &&
                                                   std::ranges::find(defConcreteIndices_[idx], concreteDense) != defConcreteIndices_[idx].end() &&
                                                   std::ranges::find(useConcreteIndices_[idx], concreteDense) == useConcreteIndices_[idx].end();
                    // The call reads its target before clobbering caller-saved registers. A target
                    // that dies here can use a clobbered register, provided it is not a concrete
                    // argument register used by the same call.
                    if (isCallClobberOnly)
                        continue;

                    appendUniqueReg(forbiddenPhysRegs, key);
                    appendUniqueReg(remapForbiddenPhysRegs, key);
                }

                for (const auto& assigned : assignedPhysRegs)
                {
                    if (assigned.virtKey == request.virtKey)
                        continue;
                    if (!request.virtKey.isSameClass(assigned.physReg))
                        continue;

                    appendUniqueReg(forbiddenPhysRegs, assigned.physReg);
                    appendUniqueReg(remapForbiddenPhysRegs, assigned.physReg);
                }
            }

            const uint32_t requestDenseIndex = request.denseIndex;
            const bool     liveAcrossCall    = requestDenseIndex < vregsLiveAcrossCall_.size() && vregsLiveAcrossCall_[requestDenseIndex] != 0;
            // A callee-saved FLOAT register is only worth its prologue
            // save/restore for a value that crosses calls which actually run
            // and do so more than once flat (or inside a loop); one whose
            // calls are guard-shadowed or rare is cheaper spilled around
            // them. Ints keep the simple any-call rule: their persistent
            // save is a one-byte push, not a two-instruction 16-byte slot
            // round-trip.
            if (request.virtKey.isVirtualInt())
                request.needsPersistent = liveAcrossCall && !conv_->intPersistentRegs.empty();
            else
                request.needsPersistent = states_[requestDenseIndex].floatBits != MicroOpBits::B256 && requestDenseIndex < vregsLiveAcrossHotCall_.size() && vregsLiveAcrossHotCall_[requestDenseIndex] >= MicroOptimizationLimits::RegisterAllocation::K_PERSISTENT_FLOAT_CALL_WEIGHT && !conv_->floatPersistentRegs.empty();

            const auto      physReg = assignVirtReg(request, protectedKeys, forbiddenPhysRegs, remapForbiddenPhysRegs, stamp, stackDepth, pending_);
            AssignedPhysReg assignedPhysReg;
            assignedPhysReg.virtKey = request.virtKey;
            assignedPhysReg.physReg = physReg;
            assignedPhysRegs.push_back(assignedPhysReg);

            if (requestDenseIndex < callSpillFlags_.size())
                // Native calls can clobber the upper half even of a callee-saved XMM register.
                callSpillFlags_[requestDenseIndex] = liveAcrossCall &&
                                                     (states_[requestDenseIndex].floatBits == MicroOpBits::B256 || !isPersistentPhysReg(physReg));

            if (request.isDef)
            {
                auto& regState = states_[requestDenseIndex];
                updateRematerializationForDef(regState, request.virtKey, it.current, *it, instOps);
                regState.dirty = true;

                // Write-through a loop-carried value to its stable home right after
                // this defining instruction. The home then always holds the latest
                // value, so the reload at the loop header is correct no matter where
                // the register mapping is later dropped (call clobber, concrete-reg
                // eviction, boundary flush) — the linear, loop-unaware live-out
                // estimate cannot be trusted to spill it at those points. Pinned
                // values stay register-resident across the loop and are exempt.
                if (regState.loopCarriedHome && !regState.pinned && regState.mapped && regState.hasSpill)
                {
                    PendingInsert& storePending = deferredLoopCarriedStores_.emplace_back();
                    queueSpillStore(storePending, physReg, regState, stackDepth);
                    regState.dirty = false;
                }
            }
        }

        if (instOps)
        {
            for (size_t operand = 0; operand < modes.size(); ++operand)
            {
                if (modes[operand] == MicroInstrRegMode::None || !instOps[operand].reg.isVirtual())
                    continue;
                for (const auto& assigned : assignedPhysRegs)
                {
                    if (assigned.virtKey != instOps[operand].reg)
                        continue;
                    instOps[operand].reg = assigned.physReg;
                    break;
                }
            }
        }

        if (it->op == MicroInstrOpcode::LoadRegReg)
        {
            const MicroInstrOperand* rewrittenOps = it->ops(*operands_);
            // A 32-bit self-move still clears the upper half of the register.
            if (rewrittenOps && rewrittenOps[0].reg == rewrittenOps[1].reg && !(rewrittenOps[0].reg.isInt() && rewrittenOps[2].opBits == MicroOpBits::B32))
            {
                // mov rX, rX: drop the instruction entirely. We can't erase here
                // because the iterator would become invalid; queue for end-of-pass.
                queueErase(instructionRef);
            }
        }

        if (isCall)
        {
            spillCallLiveOut(stamp, stackDepth, pending_);
            saveRestorePinnedAcrossCall(idx, stackDepth, pending_);
        }

        for (const auto& pendingInst : pending_)
        {
            insertPending(instructionRef, pendingInst);
        }

        expireDeadMappings(stamp);

        if (it->op == MicroInstrOpcode::JumpCond)
        {
            if (currentReachable)
            {
                const MicroInstrOperand* ops = it->ops(*operands_);
                const MicroLabelRef      labelRef(static_cast<uint32_t>(ops[2].valueU64));
                mergeLabelStackDepth(labelStackDepth, labelRef, stackDepth);
            }
        }

        if (currentReachable)
            applyStackPointerDelta(stackDepth, *it);

        if (hasControlFlow_ && isTerminator)
        {
            // A conditional jump falls through, and nothing runs between it and
            // the instruction after it: the registers it leaves are the
            // registers that instruction starts with, so the mapping is still
            // valid there. That is the whole premise of the write-back protocol
            // in flushAtBoundary, which clearing here used to undo - every
            // conditional branch reloaded its live set on the path that did not
            // even jump. Any other terminator ends the path; whatever follows is
            // reached through a label, whose join rebuilds the state from the
            // edges that actually arrive there.
            bool fallsThrough = false;
            if (keepAcrossBoundaries_ && controlFlowGraph_)
            {
                const auto& successors = controlFlowGraph_->successors(idx);
                fallsThrough           = std::ranges::find(successors, idx + 1) != successors.end();
            }

            if (!fallsThrough)
                clearAllMappedVirtuals();
            fallThroughStateValid_ = fallsThrough;
        }
        else
        {
            fallThroughStateValid_ = true;
        }

        ++idx;
    }
}

void MicroRegisterAllocationPass::insertSpillFrame() const
{
    // Materialize one function-level spill frame and balance it before every return.
    if (!spillFrameUsed_)
        return;

    const uint64_t stackAlignment = conv_->stackAlignment ? conv_->stackAlignment : 16;
    const uint64_t spillFrameSize = Math::alignUpU64(spillFrameUsed_, stackAlignment);
    if (!spillFrameSize)
        return;

    const auto beginIt = instructions_->view().begin();
    if (beginIt == instructions_->view().end())
        return;

    const MicroInstrRef firstRef = beginIt.current;

    context_->spillFrameEntryLo -= static_cast<int64_t>(spillFrameSize);

    MicroInstrOperand stackAdjustOps[4];
    stackAdjustOps[0].reg      = conv_->stackPointer;
    stackAdjustOps[1].opBits   = MicroOpBits::B64;
    stackAdjustOps[2].microOp  = MicroOp::Subtract;
    stackAdjustOps[3].valueU64 = spillFrameSize;
    instructions_->insertSyntheticBefore(*operands_, firstRef, MicroInstrOpcode::OpBinaryRegImm, stackAdjustOps);

    stackAdjustOps[2].microOp = MicroOp::Add;
    // Inserting before the current instruction preserves its successor and iterator.
    for (auto it = instructions_->view().begin(), endIt = instructions_->view().end(); it != endIt; ++it)
    {
        if (it->op == MicroInstrOpcode::Ret)
            instructions_->insertSyntheticBefore(*operands_, it.current, MicroInstrOpcode::OpBinaryRegImm, stackAdjustOps);
    }
}

void MicroRegisterAllocationPass::clearState()
{
    context_          = nullptr;
    conv_             = nullptr;
    instructions_     = nullptr;
    operands_         = nullptr;
    instructionCount_ = 0;
    spillFrameUsed_   = 0;
    spillAreaLo_      = std::numeric_limits<uint64_t>::max();
    spillAreaHi_      = 0;
    hasControlFlow_   = false;
    hasVirtualRegs_   = false;
    controlFlowGraph_ = nullptr;

    vregsLiveAcrossCall_.clear();
    vregsLiveAcrossHotCall_.clear();
    guardedCallPositions_.clear();
    callPositions_.clear();
    hotCallPositions_.clear();
    instructionUseDefs_.clear();
    denseVirtualRegs_.clear();
    denseConcreteRegs_.clear();
    useVirtualIndices_.clear();
    defVirtualIndices_.clear();
    useConcreteIndices_.clear();
    defConcreteIndices_.clear();
    nextUsePositionCursor_.clear();
    nextConcreteTouchCursor_.clear();
    // analyzeLiveness sizes the retained live-in and temporary live-out rows;
    // their producers overwrite them before any allocation query reads them.
    predecessors_ = {};
    virtualSpanLo_.clear();
    // computeVirtualLiveSpans overwrites retained upper bounds before allocation reads them.
    concreteClaimPositionsComputed_ = false;
    denseGlobalPhysRegs_.clear();
    pendingBorrowRestores_.clear();
    pinnedCallSavedDense_.clear();
    sealedLoopRegions_.clear();
    activeLoopResidency_.clear();
    globalRangesByPhysDense_.clear();
    reachableInstructions_.clear();
    worklist_.clear();
    inWorklist_.clear();
    definitionCounts_.clear();
    liveStampByDenseIndex_.clear();
    callSpillFlags_.clear();
    mappedVirtualIndices_.clear();
    currentConcreteLiveOut_.clear();
    intPersistentRegs_.clear();
    floatPersistentRegs_.clear();
    freeIntTransient_.clear();
    freeIntPersistent_.clear();
    freeFloatTransient_.clear();
    freeFloatPersistent_.clear();
    states_.clear();
    pendingErasures_.clear();
    pending_.clear();
    boundaryPending_.clear();
}

namespace
{
    // A function with locals copies the stack pointer into a register once its frame is
    // allocated and addresses every local through that copy, so the copy holds a callee-saved
    // register for the whole body. When nothing in the body moves the stack pointer again -
    // only the frame release on the way to a return does - the copy always equals it, and the
    // locals can be read through the stack pointer itself, as C compilers address them. The
    // register goes back to the allocator. Debug records name the base register, so a build
    // with debug information keeps it.
    //
    // The peephole often has already folded the copy and the first local's displacement into
    // `lea base, [sp + C]`. Every address through the base then takes C on its displacement,
    // and a plain copy of the base becomes the same `lea` into its destination.
    bool foldLocalStackBaseIntoStackPointer(MicroPassContext& context)
    {
        const MicroReg base = context.debugStackBaseVirtualReg;
        if (!base.isValid() || !base.isVirtual() || context.keepLocalStackBase || !context.instructions || !context.operands)
            return false;

        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;
        const MicroReg       stack    = CallConv::get(context.callConvKind).stackPointer;

        std::vector<MicroInstrRef> refs;
        refs.reserve(storage.count());
        for (auto it = storage.view().begin(); it != storage.view().end(); ++it)
            refs.push_back(it.current);

        // The frame release before a return: stack-pointer additions and pops up to the return.
        size_t     cachedReleaseBegin = refs.size();
        size_t     cachedReturnIndex  = refs.size();
        const auto releasesFrame      = [&](size_t index) {
            if (index >= cachedReleaseBegin && index < cachedReturnIndex)
                return true;

            for (size_t cursor = index; cursor < refs.size(); ++cursor)
            {
                const MicroInstr* inst = storage.ptr(refs[cursor]);
                if (!inst)
                    return false;
                if (inst->op == MicroInstrOpcode::Ret)
                {
                    cachedReleaseBegin = index;
                    cachedReturnIndex  = cursor;
                    return true;
                }
                if (inst->op == MicroInstrOpcode::Pop)
                    continue;
                const auto* ops = inst->ops(operands);
                if (inst->op != MicroInstrOpcode::OpBinaryRegImm || !ops || ops[0].reg != stack || ops[2].microOp != MicroOp::Add)
                    return false;
            }
            return false;
        };

        // How a read of the base is rewritten once the base is the stack pointer plus a distance.
        struct BaseUse
        {
            MicroInstrRef ref;
            uint8_t       regIdx    = 0;
            uint8_t       offsetIdx = 0;
            bool          copy      = false; // a plain copy of the base, which becomes a lea
            bool          address   = false; // an address operand whose displacement takes the distance
        };

        MicroInstrRef        defRef   = MicroInstrRef::invalid();
        uint64_t             distance = 0;
        std::vector<BaseUse> uses;
        MicroInstrUseDef     useDef;
        bool                 formsOtherAddress = false;
        for (size_t index = 0; index < refs.size(); ++index)
        {
            MicroInstr* inst = storage.ptr(refs[index]);
            if (!inst)
                return false;
            inst->collectUseDef(useDef, operands, context.encoder);
            bool defsBase  = false;
            bool defsStack = false;
            for (const MicroReg reg : useDef.defs)
            {
                defsBase |= reg == base;
                defsStack |= reg == stack;
            }
            if (defsBase)
            {
                const auto* ops = inst->ops(operands);
                if (defRef.isValid() || !ops || ops[0].reg != base)
                    return false;
                if (inst->op == MicroInstrOpcode::LoadRegReg && ops[1].reg == stack && ops[2].opBits == MicroOpBits::B64)
                    distance = 0;
                else if (inst->op == MicroInstrOpcode::LoadAddrRegMem && ops[1].reg == stack && ops[2].opBits == MicroOpBits::B64 &&
                         !ops[3].hasWideImmediateValue() && ops[3].valueU64 <= INT32_MAX)
                    distance = ops[3].valueU64;
                else
                    return false;
                defRef = refs[index];
                continue;
            }
            if (defsStack)
            {
                // Before the copy, the frame allocation; after it, only the release.
                if (defRef.isValid() && !releasesFrame(index))
                    return false;
                continue;
            }
            formsOtherAddress |= MicroPassHelpers::formsAddressFrom(*inst, inst->ops(operands), stack);
            size_t baseUseCount = 0;
            for (const MicroReg reg : useDef.uses)
                baseUseCount += reg == base;
            if (!baseUseCount)
                continue;
            if (!defRef.isValid())
                return false;

            MicroInstrOperand* ops = inst->ops(operands);
            if (!ops)
                return false;
            const MicroInstrDef& info         = MicroInstr::info(inst->op);
            const auto           modes        = info.resolvedRegModes(ops);
            size_t               explicitUses = 0;
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if (modes[i] == MicroInstrRegMode::None || ops[i].reg != base)
                    continue;
                if (modes[i] != MicroInstrRegMode::Use)
                    return false;

                BaseUse use{.ref = refs[index], .regIdx = static_cast<uint8_t>(i)};
                if (distance)
                {
                    MicroPassHelpers::AmcLayout layout;
                    if (MicroPassHelpers::amcLayoutFor(layout, inst->op) && i == layout.baseIdx)
                    {
                        use.address   = true;
                        use.offsetIdx = layout.addIdx;
                    }
                    else if (info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && i == info.memBaseOperandIndex)
                    {
                        use.address   = true;
                        use.offsetIdx = info.memOffsetOperandIndex;
                    }
                    // A copy becomes the address computation itself, which only an
                    // integer register can receive.
                    else if (inst->op == MicroInstrOpcode::LoadRegReg && i == 1 && ops[2].opBits == MicroOpBits::B64 && ops[0].reg.isAnyInt())
                        use.copy = true;
                    else
                        return false;
                    if (use.address)
                    {
                        const int64_t displaced = static_cast<int64_t>(ops[use.offsetIdx].valueU64) + static_cast<int64_t>(distance);
                        if (displaced < INT32_MIN || displaced > INT32_MAX)
                            return false;
                    }
                }
                uses.push_back(use);
                ++explicitUses;
            }
            if (explicitUses != baseUseCount)
                return false;

            // The stack pointer cannot be the index of an indexed address.
            MicroPassHelpers::AmcLayout layout;
            if (MicroPassHelpers::amcLayoutFor(layout, inst->op) && ops[layout.indexIdx].reg == base)
                return false;
        }

        // Promotion can leave no local at all: the base is neither set nor read, and the
        // register held back for it goes to the allocator like any other.
        if (!defRef.isValid())
        {
            context.debugStackBaseVirtualReg = MicroReg::invalid();
            return true;
        }

        for (const BaseUse& use : uses)
        {
            MicroInstr*        inst = storage.ptr(use.ref);
            MicroInstrOperand* ops  = inst->ops(operands);
            if (use.copy)
            {
                MicroInstrOperand leaOps[4] = {};
                leaOps[0].reg               = ops[0].reg;
                leaOps[1].reg               = stack;
                leaOps[2].opBits            = MicroOpBits::B64;
                leaOps[3].valueU64          = distance;
                storage.insertDerivedBefore(operands, use.ref, MicroInstrOpcode::LoadAddrRegMem, leaOps);
                storage.erase(use.ref);
                continue;
            }
            ops[use.regIdx].reg = stack;
            if (use.address)
                ops[use.offsetIdx].valueU64 += distance;
        }
        storage.erase(defRef);
        context.debugStackBaseVirtualReg    = MicroReg::invalid();
        context.localStackBaseFolded        = true;
        context.foldedLocalsOffset          = distance;
        context.foldedLocalsOwnAllAddresses = !formsOtherAddress;
        return true;
    }
}

Result MicroRegisterAllocationPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions);
    if (context.isFirstAllocationSweep && foldLocalStackBaseIntoStackPointer(context))
        context.passChanged = true;

    // A previous allocation sweep may already have replaced every virtual
    // register. On later sweeps, check before rebuilding CFG and use/def data.
    if (!context.isFirstAllocationSweep && !hasVirtualRegisters(*context.instructions, *context.operands, context.encoder))
        return Result::Continue;

    const auto analyze = [&] {
        clearState();
        initState(context);
        coalesceLocalCopies();
        instructionCount_ = instructions_->count();
        instructionUseDefs_.resize(instructionCount_);

        prepareInstructionData();
        if (!hasVirtualRegs_)
            return false;

        computeGuardedCallPositions();
        for (const uint32_t idx : callPositions_)
        {
            if (guardedCallPositions_.empty() || !guardedCallPositions_[idx])
                hotCallPositions_.push_back(idx);
        }
        analyzeLiveness();
        computeVirtualLiveSpans();
        return true;
    };

    if (!analyze())
        return Result::Continue;
    // Each round leaves the values it renamed to the next one, which a copy of
    // a copied value needs.
    for (uint32_t round = 0; round < MicroOptimizationLimits::RegisterAllocation::K_MAX_COPY_DESTINATION_ROUNDS && computeIntoCopyDestination(); ++round)
    {
        if (!analyze())
            return Result::Continue;
    }
    if (commuteCopiesTowardDyingOperand() && !analyze())
        return Result::Continue;
    // Joining the two values of a copy renames registers and erases the copy,
    // which every analysis above has to see again. A round joins each value
    // once, so a value copied into several others takes more than one round.

    const auto K_MAX_JOIN_ROUNDS = MicroOptimizationLimits::configured(context.optimizer().iterations.registerJoinRounds, MicroOptimizationLimits::RegisterAllocation::K_MAX_JOIN_ROUNDS);
    uint32_t   rounds            = 0;
    bool       stopped           = false;
    for (uint32_t round = 0; round < K_MAX_JOIN_ROUNDS; ++round)
    {
        ++rounds;
        stopped = coalesceSameValueCopies();
        if (!stopped)
            break;
        if (!analyze())
            return Result::Continue;
    }
    if (context.optimizerStats)
        context.optimizerStats->observeBudget("register-join-rounds", rounds, K_MAX_JOIN_ROUNDS, stopped, stopped && context.builder ? std::string_view{context.builder->printSymbolName()} : std::string_view{});
    setupPools();

    // The gated interval path replaces everything below when it
    // succeeds; any bail falls back to the existing allocator untouched.
    if (runIntervalAllocation())
    {
        flushQueuedErasures();
        insertSpillFrame();
        context.spillAreaLo = std::min(context.spillAreaLo, spillAreaLo_);
        context.spillAreaHi = std::max(context.spillAreaHi, spillAreaHi_);
        return Result::Continue;
    }

    assignGlobalRegisters();
    preallocateLoopCarriedSlots();

    rewriteInstructions();
    flushQueuedErasures();
    insertSpillFrame();

    // Merged, not assigned: the legalize/allocate loop runs this pass more than once and each
    // sweep carves its own slots, all of them contiguous with the previous ones.
    context.spillAreaLo = std::min(context.spillAreaLo, spillAreaLo_);
    context.spillAreaHi = std::max(context.spillAreaHi, spillAreaHi_);

    return Result::Continue;
}

SWC_END_NAMESPACE();

#include "pch.h"
#include "Backend/Micro/Passes/Pass.Emit.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroInstrInfo.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Support/Report/Assert.h"

// Final emission pass: converts legalized micro instructions to machine code.
//
// This pass materializes final bytes and relaxes local branches. Each layout
// runs in two stages over the instruction stream:
//
//   1. Forward emission. Each MicroInstr is dispatched to the matching
//      Encoder::encodeXxx routine. Two side tables are populated as we go:
//        - labelOffsets_       : Label opcode -> code offset, used by stage 2.
//        - pendingLabelJumps_  : conditional jumps with unresolved targets,
//                                emitted with a placeholder displacement.
//      Relocation-bearing instructions bind their final code offset into the
//      corresponding MicroRelocation. Calls and mutable-global addresses use
//      relative displacements. Other pointer loads stay absolute because the
//      JIT's independently allocated code and constant arenas need not be
//      within two gigabytes of one another.
//
//   2. Branch patching. Now that every Label has a concrete offset, walk the
//      pending jump list and patch each placeholder displacement. A rel32 jump
//      that fits rel8 is marked short and the layout is repeated. Shrinking can
//      only bring intervening targets closer, so this monotonic process ends
//      with the smallest valid encoding for every local branch.
//
// Debug info source ranges are attached during stage 1 whenever an instruction
// carries valid debug metadata.
//
// In optimized code every loop header - a label some later jump returns to -
// starts on a 16-byte boundary, as LLVM's block placement does on x86. Without
// it, where a small loop body falls relative to the 32- and 64-byte fetch
// windows is decided by the size and order of everything emitted before it.
// Crossing a fetch boundary can slow a short loop with identical instructions.
// Functions start 16-byte aligned in both the native image
// and the JIT, so an offset aligned here stays aligned once placed. The padding
// before a header is executed once per loop entry, never per iteration.
//
// Alignment alone still leaves the branch that closes the loop wherever the body
// puts it. When that branch - with the compare it fuses with - crosses a 32-byte
// boundary or ends on one, the pair can stop issuing as one fused operation.
// LLVM's branch alignment handles that case (MCAssembler needPadding, X86 isMacroFused).
// Once the branches are settled, pinLoopBranchGroups sets the header's phase within
// the 32-byte window and the layout is redone. The function then starts on a 32-byte
// boundary so the window measured here is the real one. fitInnerLoopsInFetchLines then
// places short innermost loops against 64-byte lines the same way.

SWC_BEGIN_NAMESPACE();

namespace
{
    using MicroOptimizationLimits::Emit::K_BRANCH_BOUNDARY;
    using MicroOptimizationLimits::Emit::K_LOOP_FETCH_BOUNDARY;
    using MicroOptimizationLimits::Emit::K_LOOP_FIT_MAX_SIZE;
    using MicroOptimizationLimits::Emit::K_LOOP_HEADER_ALIGNMENT;
    using MicroOptimizationLimits::Emit::K_LOOP_HEADER_MAX_KEPT_PADDING;
    using MicroOptimizationLimits::Emit::K_MAX_BARRIER_LAYOUTS;
    using MicroOptimizationLimits::Emit::K_MAX_JUMPS_FOR_LOOP_PLACEMENT;

    // The smallest multiple of the header alignment that lets a loop of `size` bytes at `start`
    // touch as few fetch lines as its size allows, zero when it already does.
    uint32_t loopLineShift(const uint32_t start, const uint32_t size)
    {
        const uint32_t lines = (size + K_LOOP_FETCH_BOUNDARY - 1) / K_LOOP_FETCH_BOUNDARY;
        for (uint32_t shift = 0; shift < K_LOOP_FETCH_BOUNDARY; shift += K_LOOP_HEADER_ALIGNMENT)
            if ((start + shift) % K_LOOP_FETCH_BOUNDARY + size <= lines * K_LOOP_FETCH_BOUNDARY)
                return shift;
        return 0;
    }

    bool isReturningCall(const MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::CallLocal || op == MicroInstrOpcode::CallExtern || op == MicroInstrOpcode::CallIndirect ||
               op == MicroInstrOpcode::CallAlignedIndirect;
    }

    // LLVM's MCAssembler needPadding: a branch group must neither cross a boundary nor end on one.
    bool needsBoundaryPadding(const uint32_t start, const uint32_t end)
    {
        const bool mayCrossBoundary  = start / K_BRANCH_BOUNDARY != (end - 1) / K_BRANCH_BOUNDARY;
        const bool isAgainstBoundary = end % K_BRANCH_BOUNDARY == 0;
        return mayCrossBoundary || isAgainstBoundary;
    }
}

MicroEmitPass::LabelInfo& MicroEmitPass::labelInfo(const MicroLabelRef labelRef)
{
    const uint32_t index = labelRef.get();
    if (index >= labels_.size())
        labels_.resize(static_cast<size_t>(index) + 1);
    return labels_[index];
}

// The label's entry when the current layout has reached it, null otherwise.
const MicroEmitPass::LabelInfo* MicroEmitPass::findLabelInfo(const MicroLabelRef labelRef) const
{
    const uint32_t index = labelRef.get();
    if (index >= labels_.size() || labels_[index].offsetStamp != layoutStamp_)
        return nullptr;
    return &labels_[index];
}

bool MicroEmitPass::findRelocationIndex(uint32_t& outIndex, const MicroInstrRef instructionRef) const
{
    const uint32_t slot = instructionRef.get();
    if (slot >= slots_.size() || slots_[slot].relocationStamp != functionStamp_)
        return false;
    outIndex = slots_[slot].relocationIndex;
    return true;
}

bool MicroEmitPass::isShortJump(const MicroInstrRef instructionRef) const
{
    const uint32_t slot = instructionRef.get();
    return slot < slots_.size() && slots_[slot].shortJumpStamp == shortJumpEpoch_;
}

void MicroEmitPass::nextFunctionStamp()
{
    if (++functionStamp_)
        return;

    // Zero marks an entry no function has written, so a wrapped counter starts over on clean tables.
    for (LabelInfo& label : labels_)
        label.seenStamp = label.loopHeaderStamp = label.pinnedStamp = 0;
    for (SlotInfo& slot : slots_)
        slot = {};
    functionStamp_ = 1;
}

// Branch relaxation starts over, every jump long again: per function, and whenever a pinned
// loop header widens the padding a short jump was proved against.
void MicroEmitPass::nextShortJumpEpoch()
{
    if (++shortJumpEpoch_)
        return;

    for (SlotInfo& slot : slots_)
        slot.shortJumpStamp = 0;
    shortJumpEpoch_ = 1;
}

void MicroEmitPass::nextLayoutStamp()
{
    if (++layoutStamp_)
        return;

    for (LabelInfo& label : labels_)
        label.offsetStamp = 0;
    std::ranges::fill(boundRelocationStamps_, 0);
    layoutStamp_ = 1;
}

void MicroEmitPass::bindAbs64RelocationOffset(const MicroPassContext& context, uint32_t relocationIndex, uint32_t codeStartOffset, uint32_t codeEndOffset) const
{
    // Relocation-backed absolute pointer loads embed a trailing 64-bit immediate.
    // The caller already resolved the relocation to select this encoding.
    SWC_ASSERT(codeEndOffset >= codeStartOffset + sizeof(uint64_t));
    MicroRelocation& reloc                  = context.builder->codeRelocations()[relocationIndex];
    reloc.codeOffset                        = codeEndOffset - sizeof(uint64_t);
    boundRelocationStamps_[relocationIndex] = layoutStamp_;
}

void MicroEmitPass::bindRel32RelocationOffset(const MicroPassContext& context, MicroInstrRef instructionRef, uint32_t codeStartOffset, uint32_t codeEndOffset, uint32_t trailingBytes) const
{
    uint32_t   relocationIndex = 0;
    const bool found           = findRelocationIndex(relocationIndex, instructionRef);
    SWC_ASSERT(found);
    if (!found)
        return;

    SWC_ASSERT(codeEndOffset >= codeStartOffset + sizeof(uint32_t) + trailingBytes);
    MicroRelocation& reloc = context.builder->codeRelocations()[relocationIndex];
    SWC_ASSERT(reloc.form == MicroRelocation::Form::Relative32 || reloc.form == MicroRelocation::Form::IndirectRelative32);
    reloc.codeOffset = codeEndOffset - trailingBytes - sizeof(uint32_t);

    // A RIP-relative displacement is measured from the end of the instruction,
    // so whoever patches it needs to know where that is. Nothing else in the
    // record carries the instruction's extent.
    reloc.relativeEndOffset                 = codeEndOffset;
    boundRelocationStamps_[relocationIndex] = layoutStamp_;
}

void MicroEmitPass::encodeInstruction(const MicroPassContext& context, MicroInstrRef instructionRef, const MicroInstr& inst)
{
    SWC_ASSERT(context.encoder);
    SWC_ASSERT(context.operands);
    auto&                    encoder                    = *(context.encoder);
    const MicroInstrOperand* ops                        = inst.ops(*context.operands);
    const uint32_t           instructionCodeStartOffset = encoder.size();
    switch (inst.op)
    {
        case MicroInstrOpcode::End:
            break;

        case MicroInstrOpcode::Label:
        {
            // Record concrete code offset so pending branch patches can resolve target.
            SWC_ASSERT(ops[0].valueU64 <= std::numeric_limits<uint32_t>::max());
            const MicroLabelRef labelRef(static_cast<uint32_t>(ops[0].valueU64));
            LabelInfo&          label = labelInfo(labelRef);
            if (label.loopHeaderStamp == functionStamp_)
                encodeHeaderPadding(encoder, label);

            // Padding behind the barrier moves the loop as header padding would, and counts as such.
            label.offset       = encoder.currentOffset();
            label.paddingBytes = static_cast<uint32_t>(label.offset - instructionCodeStartOffset);
            if (label.barrierStamp == layoutStamp_)
                label.paddingBytes += label.barrierPadding;
            label.paddingBefore = paddingBudget_;
            label.offsetStamp   = layoutStamp_;
            break;
        }
        case MicroInstrOpcode::JumpCond:
        {
            // Emit jump with placeholder displacement; patch after all labels are seen.
            MicroJump         jump;
            const MicroOpBits jumpBits = isShortJump(instructionRef) ? MicroOpBits::B8 : ops[1].opBits;
            encoder.encodeJump(jump, ops[0].cpuCond, jumpBits);
            jump.valid = true;
            SWC_ASSERT(ops[2].valueU64 <= std::numeric_limits<uint32_t>::max());
            PendingLabelJump pendingJump;
            pendingJump.jump           = jump;
            pendingJump.instructionRef = instructionRef;
            pendingJump.labelRef       = MicroLabelRef(static_cast<uint32_t>(ops[2].valueU64));
            pendingJump.paddingBefore  = paddingBudget_;
            pendingJump.groupStart     = instructionCodeStartOffset;
            pendingJump.groupEnd       = encoder.size();
            if (prevInstrEnd_ == instructionCodeStartOffset && isMacroFused(prevFusion_, ops[0].cpuCond))
                pendingJump.groupStart = prevInstrStart_;
            pendingLabelJumps_.push_back(pendingJump);
            break;
        }
        case MicroInstrOpcode::JumpCondImm:
        {
            MicroJump  jump;
            const auto opBits = ops[1].opBits == MicroOpBits::Zero ? MicroOpBits::B32 : ops[1].opBits;
            encoder.encodeJump(jump, ops[0].cpuCond, opBits);
            encoder.encodePatchJump(jump, ops[2].valueU64);
            break;
        }
        case MicroInstrOpcode::LoadRegPtrImm:
            encoder.encodeLoadRegImmCompact(ops[0].reg, ops[2].immediateValue(64), ops[1].opBits);
            break;
        case MicroInstrOpcode::LoadRegPtrReloc:
        {
            SWC_ASSERT(ops[1].opBits == MicroOpBits::B64);
            uint32_t   relocationIndex = 0;
            const bool hasRelocation   = findRelocationIndex(relocationIndex, instructionRef);
            SWC_ASSERT(hasRelocation);
            if (!hasRelocation)
                break;

            MicroRelocation& relocation = context.builder->codeRelocations()[relocationIndex];
            const uint32_t   loadStart  = encoder.size();
            if ((relocation.kind == MicroRelocation::Kind::ConstantAddress && relocation.hasConstantSource()) ||
                relocation.kind == MicroRelocation::Kind::GlobalZeroAddress ||
                relocation.kind == MicroRelocation::Kind::GlobalInitAddress)
            {
                // Native images keep segment-backed constants and globals next to code, and
                // the JIT puts those segments in its proximity arena. LEA [RIP+rel32]
                // therefore materializes the exact pointer in both paths with three fewer
                // instruction bytes and no base relocation. Constant-wrapped host pointers
                // have no segment source and must retain their absolute form.
                relocation.form = MicroRelocation::Form::Relative32;
                encoder.encodeLoadAddressRegMem(ops[0].reg, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
                bindRel32RelocationOffset(context, instructionRef, loadStart, encoder.size());
                break;
            }

            const CompilerInstance& compiler = context.builder->ctx().compiler();
            if (compiler.cmdLine().targetOs == Runtime::TargetOs::Linux && !compiler.cmdLine().scriptMode &&
                Runtime::backendKindProducesNativeArtifact(compiler.buildCfg().backendKind) &&
                (relocation.kind == MicroRelocation::Kind::LocalFunctionAddress || relocation.kind == MicroRelocation::Kind::ForeignFunctionAddress))
            {
                // A GOT load keeps external pointer identity; the ELF linker may relax
                // locally bound functions to LEA. JIT patching supplies a nearby pointer slot.
                relocation.form = MicroRelocation::Form::IndirectRelative32;
                encoder.encodeLoadRegMem(ops[0].reg, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
                bindRel32RelocationOffset(context, instructionRef, loadStart, encoder.size());
                break;
            }

            encoder.encodeLoadRegImm(ops[0].reg, ops[2].immediateValue(64), ops[1].opBits);
            bindAbs64RelocationOffset(context, relocationIndex, loadStart, encoder.size());
            break;
        }

        case MicroInstrOpcode::Push:
            encoder.encodePush(ops[0].reg);
            break;
        case MicroInstrOpcode::Pop:
            encoder.encodePop(ops[0].reg);
            break;
        case MicroInstrOpcode::Nop:
            encoder.encodeNop();
            break;
        case MicroInstrOpcode::SanityInvalidate:
        case MicroInstrOpcode::SanityRelease:
        case MicroInstrOpcode::SanityIntDivision:
            // Sanitizer-only marker: encodes to nothing.
            break;
        case MicroInstrOpcode::Trap:
            encoder.encodeTrap();
            break;
        case MicroInstrOpcode::Breakpoint:
            encoder.encodeBreakpoint();
            break;
        case MicroInstrOpcode::CpuId:
            encoder.encodeCpuId();
            break;
        case MicroInstrOpcode::XGetBv:
            encoder.encodeXGetBv();
            break;
        case MicroInstrOpcode::VecClmulXorQuadRun:
            encoder.encodeVecClmulXorQuadRun(ops[0].reg, ops[1].reg, ops[2].reg, ops[3].valueU64 != 0);
            break;
        case MicroInstrOpcode::VecWeightedByteSums:
            encoder.encodeVecWeightedByteSums(ops[0].reg, ops[1].reg, ops[2].reg);
            break;
        case MicroInstrOpcode::VecCarrylessProductSum16:
            encoder.encodeVecCarrylessProductSum16(ops[0].reg, ops[1].reg, ops[2].reg, !context.usesWideVectorValues);
            break;
        case MicroInstrOpcode::VecClmulXorQuad:
            encoder.encodeVecClmulXorQuad(ops[0].reg, ops[1].reg, ops[2].reg, static_cast<uint8_t>(ops[3].valueU64), static_cast<uint8_t>(ops[4].valueU64), !context.usesWideVectorValues);
            break;
        case MicroInstrOpcode::VecClmulXorPair:
            encoder.encodeVecClmulXorPair(ops[0].reg, ops[1].reg, ops[2].reg, static_cast<uint8_t>(ops[3].valueU64), static_cast<uint8_t>(ops[4].valueU64), !context.usesWideVectorValues);
            break;
        case MicroInstrOpcode::Prefetch:
            encoder.encodePrefetch(ops[0].reg);
            break;
        case MicroInstrOpcode::Ret:
            if (cleanUpperState_)
                encoder.encodeVZeroUpper();
            encoder.encodeRet();
            break;
        case MicroInstrOpcode::CallLocal:
        case MicroInstrOpcode::CallExtern:
        case MicroInstrOpcode::TailCall:
        {
            uint32_t   relocationIndex = 0;
            const bool hasRelocation   = findRelocationIndex(relocationIndex, instructionRef);
            SWC_ASSERT(hasRelocation);
            if (!hasRelocation)
                break;

            MicroRelocation& relocation = context.builder->codeRelocations()[relocationIndex];
            if (inst.op == MicroInstrOpcode::CallLocal)
                SWC_ASSERT(relocation.kind == MicroRelocation::Kind::LocalFunctionAddress);
            else if (inst.op == MicroInstrOpcode::CallExtern)
                SWC_ASSERT(relocation.kind == MicroRelocation::Kind::ForeignFunctionAddress);
            else
                SWC_ASSERT(relocation.kind == MicroRelocation::Kind::LocalFunctionAddress || relocation.kind == MicroRelocation::Kind::ForeignFunctionAddress);

            if (cleanUpperState_ && inst.op != MicroInstrOpcode::CallLocal)
                encoder.encodeVZeroUpper();

            const bool              tail           = inst.op == MicroInstrOpcode::TailCall;
            const CompilerInstance& compiler       = context.builder->ctx().compiler();
            const bool              nativeArtifact = !compiler.cmdLine().scriptMode && Runtime::backendKindProducesNativeArtifact(compiler.buildCfg().backendKind);
            if (nativeArtifact)
            {
                const uint32_t callStart = encoder.size();
                relocation.form          = MicroRelocation::Form::Relative32;
                if (tail)
                {
                    MicroJump jump;
                    encoder.encodeJump(jump, MicroCond::Unconditional, MicroOpBits::B32);
                }
                else
                {
                    encoder.encodeCallRelative(relocation.targetSymbol, ops[0].callConv);
                }
                bindRel32RelocationOffset(context, instructionRef, callStart, encoder.size());
                break;
            }

            const CallConv& conv      = CallConv::get(ops[0].callConv);
            const uint32_t  loadStart = encoder.size();
            encoder.encodeLoadRegImm(conv.intReturn, ApInt(relocation.targetAddress, 64), MicroOpBits::B64);
            bindAbs64RelocationOffset(context, relocationIndex, loadStart, encoder.size());
            if (tail)
                encoder.encodeJumpReg(conv.intReturn);
            else
                encoder.encodeCallReg(conv.intReturn, ops[0].callConv);
            break;
        }
        case MicroInstrOpcode::CallIndirect:
            // Call target is already materialized in ops[0] by earlier lowering stages.
            if (cleanUpperState_)
                encoder.encodeVZeroUpper();
            encoder.encodeCallReg(ops[0].reg, ops[1].callConv);
            break;
        case MicroInstrOpcode::TailCallIndirect:
            if (cleanUpperState_)
                encoder.encodeVZeroUpper();
            encoder.encodeJumpReg(ops[0].reg);
            break;
        case MicroInstrOpcode::CallAlignedIndirect:
            if (cleanUpperState_)
                encoder.encodeVZeroUpper();
            encoder.encodeAlignedCallReg(ops[0].reg, ops[1].callConv, {static_cast<uint32_t>(ops[2].valueU64 >> 32), static_cast<uint32_t>(ops[3].valueU64 >> 32)});
            break;
        case MicroInstrOpcode::LoadLabelAddress:
        {
            const uint32_t loadStart = encoder.size();
            encoder.encodeLoadAddressRegMem(ops[0].reg, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
            SWC_ASSERT(encoder.size() >= loadStart + sizeof(uint32_t));

            MicroJump jump;
            jump.patchOffsetAddr = encoder.store_.seekPtr() - sizeof(uint32_t);
            jump.offsetStart     = encoder.currentOffset();
            jump.opBits          = MicroOpBits::B32;
            jump.valid           = true;

            PendingLabelJump pendingJump;
            pendingJump.jump     = jump;
            pendingJump.labelRef = MicroLabelRef(static_cast<uint32_t>(ops[1].valueU64));
            pendingLabelJumps_.push_back(pendingJump);
            break;
        }
        case MicroInstrOpcode::JumpReg:
            encoder.encodeJumpReg(ops[0].reg);
            break;
        case MicroInstrOpcode::JumpTableData:
        {
            const uint64_t tableOffset = encoder.currentOffset();
            for (uint8_t operandIndex = 0; operandIndex < inst.numOperands; ++operandIndex)
            {
                uint8_t* tableEntryEnd = encoder.store_.pushU32(0);

                MicroJump jump;
                jump.patchOffsetAddr = tableEntryEnd - sizeof(uint32_t);
                jump.offsetStart     = tableOffset;
                jump.opBits          = MicroOpBits::B32;
                jump.valid           = true;

                PendingLabelJump pendingJump;
                pendingJump.jump     = jump;
                pendingJump.labelRef = MicroLabelRef(static_cast<uint32_t>(ops[operandIndex].valueU64));
                pendingLabelJumps_.push_back(pendingJump);
            }
            break;
        }
        case MicroInstrOpcode::LoadRegReg:
            encoder.encodeLoadRegReg(ops[0].reg, ops[1].reg, ops[2].opBits);
            break;
        case MicroInstrOpcode::LoadRegImm:
            encoder.encodeLoadRegImmCompact(ops[0].reg, ops[2].immediateValue(getNumBits(ops[1].opBits)), ops[1].opBits);
            break;
        case MicroInstrOpcode::LoadVolatileRegMem:
            encoder.encodeLoadRegMem(ops[0].reg, ops[1].reg, ops[3].valueU64, ops[2].opBits);
            break;
        case MicroInstrOpcode::StoreZero32MemReg:
        {
            const MicroInstrRef nextRef = context.instructions->findNextInstructionRef(instructionRef);
            const MicroInstr*   next    = nextRef.isValid() ? context.instructions->ptr(nextRef) : nullptr;
            encoder.encodeStoreZero32MemReg(ops[0].reg, ops[3].valueU64, ops[1].reg, !next || next->op != MicroInstrOpcode::StoreZero32MemReg);
            break;
        }
        case MicroInstrOpcode::StoreVolatileMemReg:
            encoder.encodeLoadMemReg(ops[0].reg, ops[3].valueU64, ops[1].reg, ops[2].opBits);
            break;
        case MicroInstrOpcode::LoadRegMem:
        {
            const uint32_t loadRegMemStart = encoder.size();
            encoder.encodeLoadRegMem(ops[0].reg, ops[1].reg, ops[3].valueU64, ops[2].opBits);
            // Only the instruction-pointer-relative form carries a relocation,
            // and its displacement is the last four bytes emitted.
            if (ops[1].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, loadRegMemStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::LoadVecRegMem:
            encoder.encodeLoadVecRegMem(ops[0].reg, ops[1].reg, ops[3].valueU64, ops[2].opBits);
            break;
        case MicroInstrOpcode::LoadRegTlsSlot:
            encoder.encodeLoadRegTlsSlot(ops[0].reg, ops[1].reg);
            break;
        case MicroInstrOpcode::LoadRegThreadMem:
            encoder.encodeLoadRegThreadMem(ops[0].reg, ops[1].reg);
            break;
        case MicroInstrOpcode::VecUnaryRegMem:
            encoder.encodeVecUnaryRegMem(ops[0].reg, ops[1].reg, ops[3].valueU64, ops[4].microOp, ops[2].opBits);
            break;
        case MicroInstrOpcode::VecInsertHigh64Amc:
            encoder.encodeVecInsertHigh64Amc(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[4].opBits);
            break;
        case MicroInstrOpcode::VecUnaryAmcRegMem:
            encoder.encodeVecUnaryAmcRegMem(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[4].opBits, ops[7].microOp, ops[3].opBits);
            break;
        case MicroInstrOpcode::StoreVecMemReg:
            encoder.encodeStoreVecMemReg(ops[0].reg, ops[3].valueU64, ops[1].reg, ops[2].opBits);
            break;
        case MicroInstrOpcode::VecShuffleRegRegImm:
            encoder.encodeVecShuffleRegRegImm(ops[0].reg, ops[1].reg, ops[3].valueU64, ops[2].opBits);
            break;
        case MicroInstrOpcode::VecGatherS32:
            encoder.encodeVecGatherS32(ops[0].reg, ops[1].reg, ops[2].reg);
            break;
        case MicroInstrOpcode::LoadSignedExtRegMem:
            encoder.encodeLoadSignedExtendRegMem(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[2].opBits, ops[3].opBits);
            break;
        case MicroInstrOpcode::LoadSignedExtRegReg:
            encoder.encodeLoadSignedExtendRegReg(ops[0].reg, ops[1].reg, ops[2].opBits, ops[3].opBits);
            break;
        case MicroInstrOpcode::LoadZeroExtRegMem:
            encoder.encodeLoadZeroExtendRegMem(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[2].opBits, ops[3].opBits);
            break;
        case MicroInstrOpcode::AddCarryRegImm:
            encoder.encodeAddCarryRegImm(ops[0].reg, ops[2].valueU64, ops[1].opBits);
            break;
        case MicroInstrOpcode::SubtractBorrowRegImm:
            encoder.encodeSubtractBorrowRegImm(ops[0].reg, ops[2].valueU64, ops[1].opBits);
            break;
        case MicroInstrOpcode::SubtractBorrowRegReg:
            encoder.encodeSubtractBorrowRegReg(ops[0].reg, ops[1].reg, ops[2].opBits);
            break;
        case MicroInstrOpcode::LoadHighByteRegReg:
            encoder.encodeLoadHighByteRegReg(ops[0].reg, ops[1].reg);
            break;
        case MicroInstrOpcode::LoadZeroExtRegReg:
            encoder.encodeLoadZeroExtendRegReg(ops[0].reg, ops[1].reg, ops[2].opBits, ops[3].opBits);
            break;
        case MicroInstrOpcode::LoadAddrRegMem:
            encoder.encodeLoadAddressRegMem(ops[0].reg, ops[1].reg, ops[3].valueU64, ops[2].opBits);
            break;
        case MicroInstrOpcode::LoadAmcMemReg:
            encoder.encodeLoadAmcMemReg(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, ops[3].opBits, ops[2].reg, ops[4].opBits);
            break;
        case MicroInstrOpcode::LoadAmcMemImm:
            encoder.encodeLoadAmcMemImm(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, ops[3].opBits, ops[7].immediateValue(getNumBits(ops[4].opBits)), ops[4].opBits);
            break;
        case MicroInstrOpcode::LoadAmcRegMem:
            encoder.encodeLoadAmcRegMem(ops[0].reg, ops[3].opBits, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[4].opBits);
            break;
        case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            encoder.encodeLoadSignedExtendAmcRegMem(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[3].opBits, ops[4].opBits);
            break;
        case MicroInstrOpcode::LoadZeroExtAmcRegMem:
            encoder.encodeLoadZeroExtendAmcRegMem(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[3].opBits, ops[4].opBits);
            break;
        case MicroInstrOpcode::LoadAddrAmcRegMem:
            encoder.encodeLoadAddressAmcRegMem(ops[0].reg, ops[3].opBits, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[4].opBits);
            break;
        case MicroInstrOpcode::LoadMemReg:
        {
            const uint32_t loadMemRegStart = encoder.size();
            encoder.encodeLoadMemReg(ops[0].reg, ops[3].valueU64, ops[1].reg, ops[2].opBits);
            // Only the instruction-pointer-relative form carries a relocation,
            // and its displacement is the last four bytes emitted.
            if (ops[0].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, loadMemRegStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::LoadMemImm:
        {
            const uint32_t loadMemImmStart = encoder.size();
            encoder.encodeLoadMemImm(ops[0].reg, ops[2].valueU64, ops[3].immediateValue(getNumBits(ops[1].opBits)), ops[1].opBits);
            if (ops[0].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, loadMemImmStart, encoder.size(),
                                          getNumBytes(std::min(ops[1].opBits, MicroOpBits::B32)));
            break;
        }
        case MicroInstrOpcode::TestRegReg:
            encoder.encodeTestRegReg(ops[0].reg, ops[1].reg, ops[2].opBits);
            break;
        case MicroInstrOpcode::VecTestReg:
            encoder.encodeVecTestReg(ops[0].reg);
            break;
        case MicroInstrOpcode::TestRegImm:
            encoder.encodeTestRegImm(ops[0].reg, ops[2].immediateValue(getNumBits(ops[1].opBits)), ops[1].opBits);
            break;
        case MicroInstrOpcode::CmpRegReg:
            encoder.encodeCmpRegReg(ops[0].reg, ops[1].reg, ops[2].opBits);
            break;
        case MicroInstrOpcode::CmpRegImm:
            encoder.encodeCmpRegImm(ops[0].reg, ops[2].immediateValue(getNumBits(ops[1].opBits)), ops[1].opBits);
            break;
        case MicroInstrOpcode::TestMemReg:
        {
            const uint32_t testStart = encoder.size();
            encoder.encodeTestMemReg(ops[0].reg, ops[3].valueU64, ops[1].reg, ops[2].opBits);
            if (ops[0].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, testStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::TestMemImm:
        {
            const uint32_t testStart = encoder.size();
            encoder.encodeTestMemImm(ops[0].reg, ops[2].valueU64, ops[3].immediateValue(getNumBits(ops[1].opBits)), ops[1].opBits);
            if (ops[0].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, testStart, encoder.size(),
                                          getNumBytes(std::min(ops[1].opBits, MicroOpBits::B32)));
            break;
        }
        case MicroInstrOpcode::CmpMemReg:
        {
            const uint32_t cmpStart = encoder.size();
            encoder.encodeCmpMemReg(ops[0].reg, ops[3].valueU64, ops[1].reg, ops[2].opBits);
            if (ops[0].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, cmpStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::CmpMemImm:
        {
            const uint32_t cmpStart = encoder.size();
            encoder.encodeCmpMemImm(ops[0].reg, ops[2].valueU64, ops[3].immediateValue(getNumBits(ops[1].opBits)), ops[1].opBits);
            if (ops[0].reg.isInstructionPointer())
            {
                const uint64_t    value         = ops[3].valueU64;
                const MicroOpBits bits          = ops[1].opBits;
                const bool        fits8         = value <= 0x7F || (bits == MicroOpBits::B16 && value >= 0xFF80) || (bits == MicroOpBits::B32 && value >= 0xFFFFFF80) || (bits == MicroOpBits::B64 && value >= 0xFFFFFFFFFFFFFF80);
                const uint32_t    trailingBytes = bits == MicroOpBits::B8 || fits8 ? 1 : getNumBytes(std::min(bits, MicroOpBits::B32));
                bindRel32RelocationOffset(context, instructionRef, cmpStart, encoder.size(), trailingBytes);
            }
            break;
        }
        case MicroInstrOpcode::CmpAmcImm:
            encoder.encodeCmpAmcImm(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[5].valueU64, ops[6].immediateValue(getNumBits(ops[2].opBits)), ops[2].opBits);
            break;
        case MicroInstrOpcode::CmpAmcReg:
            encoder.encodeCmpAmcReg(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, ops[2].reg, ops[4].opBits);
            break;
        case MicroInstrOpcode::CmpRegAmc:
            encoder.encodeCmpRegAmc(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[3].opBits);
            break;
        case MicroInstrOpcode::SetCondReg:
            encoder.encodeSetCondReg(ops[0].reg, ops[1].cpuCond);
            break;
        case MicroInstrOpcode::LoadCondRegReg:
            encoder.encodeLoadCondRegReg(ops[0].reg, ops[1].reg, ops[2].cpuCond, ops[3].opBits);
            break;
        case MicroInstrOpcode::ClearReg:
            encoder.encodeClearReg(ops[0].reg, ops[1].opBits);
            break;
        case MicroInstrOpcode::OpUnaryMem:
        {
            const uint32_t opStart = encoder.size();
            encoder.encodeOpUnaryMem(ops[0].reg, ops[3].valueU64, ops[2].microOp, ops[1].opBits);
            if (ops[0].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, opStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::OpUnaryAmcMem:
            encoder.encodeOpUnaryAmcMem(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, ops[7].microOp, ops[4].opBits);
            break;
        case MicroInstrOpcode::OpUnaryReg:
            encoder.encodeOpUnaryReg(ops[0].reg, ops[2].microOp, ops[1].opBits);
            break;
        case MicroInstrOpcode::OpBinaryRegReg:
            encoder.encodeOpBinaryRegReg(ops[0].reg, ops[1].reg, ops[3].microOp, ops[2].opBits);
            break;
        case MicroInstrOpcode::OpBinaryMemReg:
        {
            const uint32_t opStart = encoder.size();
            encoder.encodeOpBinaryMemReg(ops[0].reg, ops[4].valueU64, ops[1].reg, ops[3].microOp, ops[2].opBits);
            if (ops[0].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, opStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::OpBinaryRegImm:
            encoder.encodeOpBinaryRegImm(ops[0].reg, ops[3].immediateValue(getNumBits(ops[1].opBits)), ops[2].microOp, ops[1].opBits);
            break;
        case MicroInstrOpcode::OpBinaryMemImm:
        {
            const uint32_t opStart = encoder.size();
            encoder.encodeOpBinaryMemImm(ops[0].reg, ops[3].valueU64, ops[4].immediateValue(getNumBits(ops[1].opBits)), ops[2].microOp, ops[1].opBits);
            if (ops[0].reg.isInstructionPointer())
            {
                const uint64_t    value = ops[4].valueU64;
                const MicroOpBits bits  = ops[1].opBits;
                const bool        fits8 = value <= 0x7F || (bits == MicroOpBits::B16 && value >= 0xFF80) || (bits == MicroOpBits::B32 && value >= 0xFFFFFF80) || (bits == MicroOpBits::B64 && value >= 0xFFFFFFFFFFFFFF80);
                const MicroOp     op    = ops[2].microOp;

                const bool isShiftOrRotate = op == MicroOp::ShiftLeft || op == MicroOp::ShiftRight ||
                                             op == MicroOp::ShiftArithmeticLeft || op == MicroOp::ShiftArithmeticRight ||
                                             op == MicroOp::RotateLeft || op == MicroOp::RotateRight;

                const uint32_t trailingBytes = isShiftOrRotate ? (value == 1 ? 0 : 1) : (bits == MicroOpBits::B8 || fits8 ? 1 : getNumBytes(std::min(bits, MicroOpBits::B32)));
                bindRel32RelocationOffset(context, instructionRef, opStart, encoder.size(), trailingBytes);
            }
            break;
        }
        case MicroInstrOpcode::OpBinaryRegMem:
        {
            const uint32_t opStart = encoder.size();
            encoder.encodeOpBinaryRegMem(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[3].microOp, ops[2].opBits);
            if (ops[1].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, opStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::OpBinaryRegAmcMem:
            encoder.encodeOpBinaryRegAmcMem(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, ops[7].microOp, ops[3].opBits);
            break;
        case MicroInstrOpcode::OpBinaryRegRegAmcMem:
            encoder.encodeOpBinaryRegRegAmcMem(ops[0].reg, ops[1].reg, ops[2].reg, ops[3].reg, ops[6].valueU64, ops[7].valueU64, ops[5].microOp, ops[4].opBits);
            break;

        case MicroInstrOpcode::OpBinaryRegRegMem:
        {
            const uint32_t opStart = encoder.size();
            encoder.encodeOpBinaryRegRegMem(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[4].microOp, ops[3].opBits);
            if (ops[2].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, opStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::OpTernaryRegRegMem:
        {
            const uint32_t opStart = encoder.size();
            encoder.encodeOpTernaryRegRegMem(ops[0].reg, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[4].microOp, ops[3].opBits);
            if (ops[2].reg.isInstructionPointer())
                bindRel32RelocationOffset(context, instructionRef, opStart, encoder.size());
            break;
        }
        case MicroInstrOpcode::OpBinaryAmcMemReg:
            encoder.encodeOpBinaryAmcMemReg(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, ops[2].reg, ops[7].microOp, ops[4].opBits);
            break;
        case MicroInstrOpcode::OpBinaryAmcMemImm:
            encoder.encodeOpBinaryAmcMemImm(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[5].valueU64, ops[6].immediateValue(getNumBits(ops[2].opBits)), ops[7].microOp, ops[2].opBits);
            break;
        case MicroInstrOpcode::OpTernaryRegRegReg:
            encoder.encodeOpTernaryRegRegReg(ops[0].reg, ops[1].reg, ops[2].reg, ops[4].microOp, ops[3].opBits);
            break;
        case MicroInstrOpcode::CompareExchangeRegMemReg:
            encoder.encodeCompareExchangeRegMemReg(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[2].reg, ops[3].opBits);
            break;
        case MicroInstrOpcode::OpBinaryRegRegReg:
            encoder.encodeOpBinaryRegRegReg(ops[0].reg, ops[1].reg, ops[2].reg, ops[4].microOp, ops[3].opBits);
            break;
        case MicroInstrOpcode::OpBinaryRegRegImm:
            encoder.encodeOpBinaryRegRegImm(ops[0].reg, ops[1].reg, ops[3].microOp, ops[2].opBits, ops[4].valueU64);
            break;
        case MicroInstrOpcode::VecUnaryRegReg:
            encoder.encodeVecUnaryRegReg(ops[0].reg, ops[1].reg, ops[3].microOp, ops[2].opBits);
            break;
        case MicroInstrOpcode::OpTernaryRegRegRegImm:
            encoder.encodeOpTernaryRegRegRegImm(ops[0].reg, ops[1].reg, ops[2].reg, ops[4].microOp, ops[3].opBits, ops[5].valueU64);
            break;
        default:
            SWC_UNREACHABLE();
    }

    if (inst.op != MicroInstrOpcode::JumpTableData)
    {
        encoder.onInstructionEncoded(inst, ops, instructionCodeStartOffset, encoder.size());
        encoder.addDebugSourceRange(instructionCodeStartOffset, encoder.size(), inst.debugSourceInfo);
    }

    // A marker that encodes nothing sits between two instructions without separating them.
    if (encoder.size() != instructionCodeStartOffset)
    {
        prevInstrStart_ = instructionCodeStartOffset;
        prevInstrEnd_   = encoder.size();
        prevFusion_     = fusionKind(inst, ops);
    }
}

MicroEmitPass::FusionKind MicroEmitPass::fusionKind(const MicroInstr& inst, const MicroInstrOperand* ops)
{
    // LLVM's X86 classifyFirstOpcodeInMacroFusion: integer TEST, AND, CMP, ADD and SUB in their
    // register, immediate and single memory forms. A memory-immediate form never fuses, and
    // isFirstMacroFusibleInst refuses a RIP-relative memory operand.
    const auto binaryKind = [](const MicroOp op) {
        if (op == MicroOp::And)
            return FusionKind::And;
        if (op == MicroOp::Add || op == MicroOp::Subtract)
            return FusionKind::AddSub;
        return FusionKind::None;
    };

    switch (inst.op)
    {
        case MicroInstrOpcode::TestRegReg:
        case MicroInstrOpcode::TestRegImm:
            return ops[0].reg.isInt() ? FusionKind::Test : FusionKind::None;
        case MicroInstrOpcode::TestMemReg:
            return ops[0].reg.isInstructionPointer() ? FusionKind::None : FusionKind::Test;
        case MicroInstrOpcode::CmpRegReg:
        case MicroInstrOpcode::CmpRegImm:
            return ops[0].reg.isInt() ? FusionKind::Cmp : FusionKind::None;
        case MicroInstrOpcode::CmpMemReg:
            return ops[0].reg.isInstructionPointer() || !ops[1].reg.isInt() ? FusionKind::None : FusionKind::Cmp;
        case MicroInstrOpcode::CmpAmcReg:
            return ops[2].reg.isInt() ? FusionKind::Cmp : FusionKind::None;
        case MicroInstrOpcode::OpBinaryRegReg:
            return ops[0].reg.isInt() ? binaryKind(ops[3].microOp) : FusionKind::None;
        case MicroInstrOpcode::OpBinaryRegImm:
            return ops[0].reg.isInt() ? binaryKind(ops[2].microOp) : FusionKind::None;
        case MicroInstrOpcode::OpBinaryRegMem:
            return ops[0].reg.isInt() && !ops[1].reg.isInstructionPointer() ? binaryKind(ops[3].microOp) : FusionKind::None;
        default:
            return FusionKind::None;
    }
}

bool MicroEmitPass::isMacroFused(const FusionKind first, const MicroCond cond)
{
    // LLVM's X86 isMacroFused over classifySecondCondCodeInMacroFusion: TEST and AND fuse with
    // every condition, CMP, ADD and SUB only with the unsigned (AB) and the equality and
    // signed (ELG) families. An unconditional jump fuses with nothing.
    if (first == FusionKind::None || cond == MicroCond::Unconditional)
        return false;
    if (first == FusionKind::Test || first == FusionKind::And)
        return true;

    switch (cond)
    {
        case MicroCond::Above:
        case MicroCond::AboveOrEqual:
        case MicroCond::Below:
        case MicroCond::BelowOrEqual:
        case MicroCond::NotAbove:
        case MicroCond::Equal:
        case MicroCond::NotEqual:
        case MicroCond::Zero:
        case MicroCond::NotZero:
        case MicroCond::Greater:
        case MicroCond::GreaterOrEqual:
        case MicroCond::Less:
        case MicroCond::LessOrEqual:
            return true;
        default:
            return false;
    }
}

void MicroEmitPass::collectLoopHeaders(const MicroPassContext& context)
{
    if (!alignLoopHeaders_)
        return;

    // A jump to a label already seen closes a loop whose header is that label. The
    // blocks laid out behind the body also jump backward, to rejoin it once: aligning
    // what they return to would pad the straight-line path after every guard.
    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt && it.current != context.coldTailRef; ++it)
    {
        const MicroInstr&        inst = *it;
        const MicroInstrOperand* ops  = inst.ops(*context.operands);
        if (inst.op == MicroInstrOpcode::Label)
        {
            labelInfo(MicroLabelRef(static_cast<uint32_t>(ops[0].valueU64))).seenStamp = functionStamp_;
        }
        else if (inst.op == MicroInstrOpcode::JumpCond)
        {
            const auto target = static_cast<uint32_t>(ops[2].valueU64);
            if (target < labels_.size() && labels_[target].seenStamp == functionStamp_)
                labels_[target].loopHeaderStamp = functionStamp_;
        }
    }
}

namespace
{
    // Nothing executes the bytes right after this instruction.
    bool endsFallThrough(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        return inst.op == MicroInstrOpcode::Ret || inst.op == MicroInstrOpcode::TailCall || inst.op == MicroInstrOpcode::TailCallIndirect || inst.op == MicroInstrOpcode::Trap ||
               MicroInstrInfo::isUnconditionalJumpInstruction(inst, ops);
    }

    struct HeaderWindow
    {
        uint32_t alignment = K_LOOP_HEADER_ALIGNMENT;
        uint32_t phase     = 0;
    };
}

// Header padding is executed by every entry that falls into the loop: 15 nops per exponent-form
// token in `Atod.shortNumber`, whose five short loops each open behind 14 to 31 bytes of it. Placed
// behind the last return, jump or trap between the previous loop header and this one, the same
// bytes move the loop the same way and nothing runs them. A header with no such barrier keeps its
// padding in place: jumping over it cost more than the nops (bench `hash` 274 -> 292 ms, a 4-nop
// entry to a hash probe loop), and leaving those loops unaligned cost more still (bench3 `strcmp`
// 92 -> 108 ms, `utf8` 494 -> 534 ms).
void MicroEmitPass::collectHeaderEntries(const MicroPassContext& context)
{
    if (!alignLoopHeaders_)
        return;

    MicroInstrRef barrierRef   = MicroInstrRef::invalid();
    bool          fallsThrough = true;
    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt && it.current != context.coldTailRef; ++it)
    {
        const MicroInstr&        inst = *it;
        const MicroInstrOperand* ops  = inst.ops(*context.operands);
        switch (inst.op)
        {
            case MicroInstrOpcode::Label:
            {
                LabelInfo& label = labelInfo(MicroLabelRef(static_cast<uint32_t>(ops[0].valueU64)));
                if (label.loopHeaderStamp != functionStamp_)
                    break;
                if (fallsThrough && barrierRef.isValid())
                {
                    SlotInfo& slot    = slots_[barrierRef.get()];
                    slot.paddedLabel  = static_cast<uint32_t>(ops[0].valueU64);
                    slot.barrierStamp = functionStamp_;
                }
                barrierRef = MicroInstrRef::invalid();
                break;
            }
            case MicroInstrOpcode::End:
            case MicroInstrOpcode::SanityInvalidate:
            case MicroInstrOpcode::SanityRelease:
            case MicroInstrOpcode::SanityIntDivision:
                break;
            case MicroInstrOpcode::JumpTableData:
                // Padding after the last entry keeps the table with its dispatch.
                fallsThrough = false;
                barrierRef   = it.current;
                break;
            default:
                fallsThrough = !endsFallThrough(inst, ops);
                if (!fallsThrough)
                    barrierRef = it.current;
                break;
        }
    }
}

// The barrier pads for the distance its header had in the previous layout. Until that distance
// holds, the header pads the rest itself and the layout is redone.
void MicroEmitPass::encodeBarrierPadding(Encoder& encoder, const MicroInstrRef instructionRef)
{
    const uint32_t slotIndex = instructionRef.get();
    if (slotIndex >= slots_.size() || slots_[slotIndex].barrierStamp != functionStamp_)
        return;
    LabelInfo&         label   = labels_[slots_[slotIndex].paddedLabel];
    const HeaderWindow window  = label.pinnedStamp == functionStamp_ ? HeaderWindow{label.pinnedAlignment, label.pinnedPhase} : HeaderWindow{};
    uint32_t           padding = 0;
    if (label.distanceStamp == functionStamp_)
    {
        const auto offset = static_cast<uint32_t>(encoder.currentOffset());
        padding           = (window.phase - offset - label.barrierDistance) & (window.alignment - 1);
        if (padding)
            encoder.encodeNopPadding(padding);
    }

    paddingBudget_ += window.alignment - 1;
    label.barrierPadding = padding;
    label.barrierPadEnd  = static_cast<uint32_t>(encoder.currentOffset());
    label.barrierStamp   = layoutStamp_;
}

void MicroEmitPass::encodeHeaderPadding(Encoder& encoder, LabelInfo& label)
{
    // A pinned header keeps its place in the selected fetch window whatever moves
    // before it, so the loop that fixed its branch group stays fixed.
    const HeaderWindow window  = label.pinnedStamp == functionStamp_ ? HeaderWindow{label.pinnedAlignment, label.pinnedPhase} : HeaderWindow{};
    const auto         offset  = static_cast<uint32_t>(encoder.currentOffset());
    const uint32_t     padding = (window.phase - offset) & (window.alignment - 1);
    paddingBudget_ += window.alignment - 1;

    if (label.barrierStamp == layoutStamp_)
    {
        label.barrierDistance = offset - label.barrierPadEnd;
        label.distanceStamp   = functionStamp_;
        barrierMismatch_      = barrierMismatch_ || padding;
    }
    if (padding)
        encoder.encodeNopPadding(padding);
}

// LLVM pads right before a branch group that needs it (X86AsmBackend, -x86-align-branch=fused+jcc+jmp),
// which a loop's closing branch then executes on every iteration. Here the loop is known, so the
// whole loop moves instead. A group of at most 16 bytes that crosses or ends on a boundary lands
// inside the window once moved by 16. A short isolated loop can use its unpadded position when
// the whole body fits there. A loop that encloses another candidate waits
// for the next round: the inner loop runs more often, and moving it moves the outer branch.
bool MicroEmitPass::pinLoopBranchGroups()
{
    if (!alignLoopHeaders_)
        return false;

    pinCandidates_.clear();
    std::optional<PinCandidate> compactLoop;
    for (const PendingLabelJump& pending : pendingLabelJumps_)
    {
        if (pending.instructionRef.isInvalid())
            continue;
        const LabelInfo* label = findLabelInfo(pending.labelRef);
        if (!label || label->loopHeaderStamp != functionStamp_ || label->pinnedStamp == functionStamp_)
            continue;
        if (label->offset > pending.groupStart || pending.groupEnd - pending.groupStart > K_LOOP_HEADER_ALIGNMENT)
            continue;
        if (!needsBoundaryPadding(pending.groupStart, pending.groupEnd))
            continue;
        const auto     start   = static_cast<uint32_t>(label->offset);
        const uint32_t padding = label->paddingBytes;

        // A short loop whose unpadded position would clear the boundary only needs a few
        // bytes to stay aligned: it keeps its header on 16, as gcc's `.p2align 4,,10` does,
        // and its closing group across the boundary. Dropping the padding put the bench3
        // `strcmp` compare loop (`movzx; cmp mem; jne; add; cmp; jb`) at 7 mod 64 with
        // both its branches in one 32-byte block: 105 ms against 93 at 16 mod 64, where
        // gcc -O2 also places it; moving it by 16 instead gave 104-108 ms.
        const bool compactFits = padding && !needsBoundaryPadding(start - padding, pending.groupEnd - padding);
        if (compactFits && padding <= K_LOOP_HEADER_MAX_KEPT_PADDING)
            continue;
        pinCandidates_.push_back({.labelRef = pending.labelRef, .start = start, .end = pending.groupEnd, .alignment = K_BRANCH_BOUNDARY, .phaseShift = K_LOOP_HEADER_ALIGNMENT});

        // A short isolated loop may fit in the window it had before header
        // padding. This keeps both entry work and the closing group small.
        if (!compactFits || (compactLoop && compactLoop->start <= start))
            continue;

        const bool overlappingLoop = std::ranges::any_of(pendingLabelJumps_, [&](const PendingLabelJump& other) {
            if (&other == &pending || other.instructionRef.isInvalid() || other.groupEnd <= start)
                return false;
            const auto* header = findLabelInfo(other.labelRef);
            return header && header->loopHeaderStamp == functionStamp_ &&
                   header->offset <= other.groupStart && header->offset < pending.groupEnd;
        });
        if (!overlappingLoop)
            compactLoop = PinCandidate{.labelRef = pending.labelRef, .start = start, .end = pending.groupEnd, .alignment = K_BRANCH_BOUNDARY, .phaseShift = K_BRANCH_BOUNDARY - padding};
    }

    // Re-emit before taking another compact position. Removing entry padding
    // changes the raw offset of every later header.
    if (compactLoop)
    {
        pinCandidates_.clear();
        pinCandidates_.push_back(*compactLoop);
    }

    // The first branch in a loop can be hotter than its closing branch:
    // a character classifier executes on every byte. LLVM's branch alignment
    // also protects these internal forward groups. Move the header, keeping padding
    // outside the loop, only when either phase keeps its closing group safe.
    if (pinCandidates_.empty())
    {
        for (const PendingLabelJump& forward : pendingLabelJumps_)
        {
            const LabelInfo* destination = findLabelInfo(forward.labelRef);
            if (!destination || destination->offset <= forward.groupStart || forward.groupEnd - forward.groupStart > K_LOOP_HEADER_ALIGNMENT ||
                !needsBoundaryPadding(forward.groupStart, forward.groupEnd))
                continue;
            const PendingLabelJump* enclosing       = nullptr;
            const LabelInfo*        reusablePadding = nullptr;
            for (const PendingLabelJump& back : pendingLabelJumps_)
            {
                const LabelInfo* header = findLabelInfo(back.labelRef);
                if (!header || header->loopHeaderStamp != functionStamp_ || header->pinnedStamp == functionStamp_ ||
                    header->offset > forward.groupStart || back.groupStart < forward.groupEnd || destination->offset > back.groupStart ||
                    forward.groupEnd - header->offset > K_BRANCH_BOUNDARY ||
                    needsBoundaryPadding(back.groupStart + K_LOOP_HEADER_ALIGNMENT, back.groupEnd + K_LOOP_HEADER_ALIGNMENT))
                    continue;
                // Labels and earlier branches end the entry block. Do not
                // shift a cold arm laid out near an unrelated loop header.
                const bool split         = std::ranges::any_of(labels_, [&](const LabelInfo& label) {
                    return label.offsetStamp == layoutStamp_ && label.offset > header->offset && label.offset <= forward.groupStart;
                });
                const bool earlierBranch = std::ranges::any_of(pendingLabelJumps_, [&](const PendingLabelJump& other) {
                    return other.groupStart >= header->offset && other.groupStart < forward.groupStart;
                });
                const bool unsafeClosing = std::ranges::any_of(pendingLabelJumps_, [&](const PendingLabelJump& other) {
                    return other.labelRef == back.labelRef && other.groupStart >= header->offset &&
                           (needsBoundaryPadding(other.groupStart, other.groupEnd) ||
                            needsBoundaryPadding(other.groupStart + K_LOOP_HEADER_ALIGNMENT, other.groupEnd + K_LOOP_HEADER_ALIGNMENT));
                });
                // Moving existing padding from a nested entry to the outer
                // entry repays the shift on every repeated outer trip. Do not
                // grow entry work in a flat scan or an allocator retry loop.
                const LabelInfo* absorber = nullptr;
                for (const LabelInfo& label : labels_)
                    if (label.offsetStamp == layoutStamp_ && label.loopHeaderStamp == functionStamp_ &&
                        label.pinnedStamp == functionStamp_ && label.offset >= forward.groupEnd && label.offset < back.groupStart &&
                        (!absorber || label.offset < absorber->offset))
                        absorber = &label;
                if (split || earlierBranch || unsafeClosing || !absorber || absorber->paddingBytes < K_LOOP_HEADER_ALIGNMENT)
                    continue;
                if (!enclosing || header->offset > findLabelInfo(enclosing->labelRef)->offset)
                {
                    enclosing       = &back;
                    reusablePadding = absorber;
                }
            }
            if (enclosing)
            {
                const LabelInfo* header   = findLabelInfo(enclosing->labelRef);
                const LabelInfo* absorber = reusablePadding;
                SWC_ASSERT(absorber);
                uint32_t nestedBytes = 0;
                for (const PendingLabelJump& inner : pendingLabelJumps_)
                    if (findLabelInfo(inner.labelRef) == absorber && inner.groupStart >= absorber->offset)
                        nestedBytes = std::max(nestedBytes, inner.groupEnd - static_cast<uint32_t>(absorber->offset));
                uint32_t   alignment       = K_BRANCH_BOUNDARY;
                uint32_t   shift           = K_LOOP_HEADER_ALIGNMENT;
                const bool nestedWidePhase = std::ranges::any_of(labels_, [&](const LabelInfo& label) {
                    return label.offsetStamp == layoutStamp_ && label.pinnedStamp == functionStamp_ &&
                           label.pinnedAlignment > K_BRANCH_BOUNDARY && label.offset >= absorber->offset && label.offset < enclosing->groupStart;
                });
                if (nestedBytes > K_BRANCH_BOUNDARY && nestedBytes <= K_LOOP_FETCH_BOUNDARY && absorber->offset % K_BRANCH_BOUNDARY == 0 && !nestedWidePhase)
                {
                    // A further half-line shift happens before the outer loop,
                    // never on each nested entry. The nested header keeps its
                    // modulo-32 branch phase and gains a full cache-line phase.
                    alignment = K_LOOP_FETCH_BOUNDARY;
                    shift += static_cast<uint32_t>(absorber->offset) & (K_LOOP_FETCH_BOUNDARY - 1);
                }
                pinCandidates_.push_back({.labelRef = enclosing->labelRef, .start = static_cast<uint32_t>(header->offset), .end = enclosing->groupEnd, .alignment = alignment, .phaseShift = shift});
            }
        }
    }

    bool pinned = false;
    for (const PinCandidate& candidate : pinCandidates_)
    {
        const bool enclosesAnother = std::ranges::any_of(pinCandidates_, [&](const PinCandidate& other) {
            return other.start >= candidate.start && other.end <= candidate.end && (other.start != candidate.start || other.end != candidate.end);
        });
        if (enclosesAnother)
            continue;

        LabelInfo& label = labelInfo(candidate.labelRef);
        if (label.pinnedStamp == functionStamp_)
            continue;
        label.pinnedStamp     = functionStamp_;
        label.pinnedAlignment = candidate.alignment;
        label.pinnedPhase     = (candidate.start + candidate.phaseShift) & (candidate.alignment - 1);
        pinnedAlignment_      = std::max(pinnedAlignment_, candidate.alignment);
        pinned                = true;
    }

    return pinned;
}

// An innermost loop longer than half a line but within one runs fastest from the start of
// its line, even when it already fits where it is: the bench3 `atoi` digit loop (35 bytes)
// ran 115-117 ms at 16 modulo 64 and 112 ms at 0, and at 16 it also fell into the slow
// path-history placements (160 ms at 2 of 8 positions) that the line start avoided at all
// of them. The outer header moves the whole nest, padded outside it as below. A loop that
// fits a 32-byte window keeps its place (bench3 `strcmp` went from 92 to 106 ms with its
// compare loop moved too), and so does a loop around a call, whose time goes to the callee
// (the 45-byte `strcmp` word loop lost 2%).
bool MicroEmitPass::startLineWithLoop(const LoopSpan& loop, const LoopSpan& outer)
{
    const uint32_t phase = loop.start & (K_LOOP_FETCH_BOUNDARY - 1);
    const uint32_t size  = loop.end - loop.start;
    if (!phase || size <= K_BRANCH_BOUNDARY || size > K_LOOP_FETCH_BOUNDARY)
        return false;
    if (std::ranges::any_of(callOffsets_, [&](const uint32_t offset) { return offset >= loop.start && offset < loop.end; }))
        return false;

    // Every header between the two moves with them, so each keeps its own window.
    const uint32_t shift = K_LOOP_FETCH_BOUNDARY - phase;
    if (shift % K_LOOP_HEADER_ALIGNMENT)
        return false;
    for (const LabelInfo& label : labels_)
    {
        if (label.offsetStamp == layoutStamp_ && label.loopHeaderStamp == functionStamp_ && label.pinnedStamp == functionStamp_ &&
            label.offset >= outer.start && label.offset < loop.start && shift % label.pinnedAlignment)
            return false;
    }

    LabelInfo& outerLabel      = labelInfo(outer.labelRef);
    outerLabel.pinnedStamp     = functionStamp_;
    outerLabel.pinnedAlignment = K_LOOP_FETCH_BOUNDARY;
    outerLabel.pinnedPhase     = (outer.start + shift) & (K_LOOP_FETCH_BOUNDARY - 1);

    // The header is pinned too, so that a closing branch group now across a 32-byte boundary
    // does not pin it back: within one line that compare and branch still fuse.
    LabelInfo& loopLabel = labelInfo(loop.labelRef);
    if (loopLabel.pinnedStamp != functionStamp_)
        loopLabel.pinnedAlignment = K_BRANCH_BOUNDARY;
    loopLabel.pinnedStamp = functionStamp_;
    loopLabel.pinnedPhase = 0;
    return true;
}

// An innermost loop of at most two 64-byte lines runs fastest when it touches no more
// lines than its size needs: one extra line cost 9% on a 105-byte loop and 17% on a
// 35-byte one, with identical bytes. Which lines a loop touches depends on where the
// function lands, so a function with such a loop starts on a 64-byte boundary and its
// own layout decides. A loop touching an extra line moves forward, with the padding
// placed before the outermost loop around it: it executes once per entry to that loop,
// never per iteration of a nested one.
bool MicroEmitPass::fitInnerLoopsInFetchLines()
{
    if (!alignLoopHeaders_ || lineFitStamp_ == functionStamp_)
        return false;
    lineFitStamp_ = functionStamp_;

    loopSpans_.clear();
    for (const PendingLabelJump& pending : pendingLabelJumps_)
    {
        if (pending.instructionRef.isInvalid())
            continue;
        const LabelInfo* header = findLabelInfo(pending.labelRef);
        if (!header || header->loopHeaderStamp != functionStamp_ || header->offset > pending.groupStart)
            continue;
        const auto start = static_cast<uint32_t>(header->offset);
        const auto it    = std::ranges::find_if(loopSpans_, [&](const LoopSpan& span) { return span.labelRef == pending.labelRef; });
        if (it != loopSpans_.end())
            it->end = std::max(it->end, pending.groupEnd);
        else
            loopSpans_.push_back({.labelRef = pending.labelRef, .start = start, .end = pending.groupEnd});
    }

    bool moved = false;
    for (const LoopSpan& loop : loopSpans_)
    {
        const bool hasInner = std::ranges::any_of(loopSpans_, [&](const LoopSpan& other) {
            return other.start > loop.start && other.start < loop.end;
        });
        if (hasInner || loop.end - loop.start > K_LOOP_FIT_MAX_SIZE)
            continue;
        pinnedAlignment_ = std::max(pinnedAlignment_, K_LOOP_FETCH_BOUNDARY);

        const LoopSpan* outer = &loop;
        for (const LoopSpan& other : loopSpans_)
            if (other.start < outer->start && other.end >= loop.end)
                outer = &other;

        // A loop of more than half a line starts its line.
        if (startLineWithLoop(loop, *outer))
        {
            moved = true;
            continue;
        }

        const uint32_t shift = loopLineShift(loop.start, loop.end - loop.start);
        if (!shift)
            continue;

        // A header already pinned for its branch groups keeps its 32-byte phase.
        LabelInfo& label = labelInfo(outer->labelRef);
        if (label.pinnedStamp == functionStamp_ && (label.pinnedAlignment >= K_LOOP_FETCH_BOUNDARY || shift % label.pinnedAlignment))
            continue;
        label.pinnedStamp     = functionStamp_;
        label.pinnedAlignment = K_LOOP_FETCH_BOUNDARY;
        label.pinnedPhase     = (outer->start + shift) & (K_LOOP_FETCH_BOUNDARY - 1);
        moved                 = true;
    }

    return moved;
}

// A 256-bit write leaves the upper vector state dirty. Swag code is all VEX and pays nothing for
// it, but the first legacy-SSE instruction of a caller or foreign callee compiled for baseline
// x86-64 then pays a state transition (about 300 cycles measured on Granite Rapids). Such a
// function therefore cleans the state before it returns and before every call that may leave
// Swag code: foreign, indirect, and tail calls. Swag-to-Swag direct calls stay untouched, and
// 128-bit-only code never emits `vzeroupper`. Wide values never live across a call in a
// register, and returns use at most the low 128 bits, so the clear loses nothing.
bool MicroEmitPass::usesUpperVectorState(const MicroPassContext& context)
{
    if (context.usesWideVectorValues)
        return true;
    for (const MicroInstr& inst : context.instructions->view())
    {
        if (inst.packedOperandBits(inst.ops(*context.operands)) == MicroOpBits::B256)
            return true;
    }
    return false;
}

namespace
{
    // A jump to a bare return returns instead: `sete al ; jmp L ... L: ret` becomes
    // `sete al ; ret`, one instruction less on that path and a byte shorter. The return runs in
    // the frame state the jump had, so the unwind description of the path is the same.
    bool returnInsteadOfJumpingToReturn(const MicroPassContext& context)
    {
        auto& storage  = *context.instructions;
        auto& operands = *context.operands;

        std::unordered_map<uint64_t, MicroInstrRef> labels;
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            if (it->op == MicroInstrOpcode::Label)
                labels.emplace(it->ops(operands)[0].valueU64, it.current);
        }

        std::vector<MicroInstrRef> jumps;
        for (auto it = storage.view().begin(), end = storage.view().end(); it != end; ++it)
        {
            if (it->op != MicroInstrOpcode::JumpCond || it->ops(operands)[0].cpuCond != MicroCond::Unconditional)
                continue;
            const auto label = labels.find(it->ops(operands)[2].valueU64);
            if (label == labels.end())
                continue;
            MicroInstrRef ref = storage.findNextInstructionRef(label->second);
            while (ref.isValid() && storage.ptr(ref)->op == MicroInstrOpcode::Label)
                ref = storage.findNextInstructionRef(ref);
            if (ref.isValid() && storage.ptr(ref)->op == MicroInstrOpcode::Ret)
                jumps.push_back(it.current);
        }
        if (jumps.empty())
            return false;

        for (const MicroInstrRef jumpRef : jumps)
        {
            storage.insertDerivedBefore(operands, jumpRef, MicroInstrOpcode::Ret, std::span<const MicroInstrOperand>{});
            storage.erase(jumpRef);
        }
        context.builder->invalidateControlFlowGraph();
        return true;
    }
}

Result MicroEmitPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.encoder);
    SWC_ASSERT(context.instructions);
    SWC_ASSERT(context.operands);
    auto&       encoder     = *(context.encoder);
    const auto& relocations = context.builder->codeRelocations();

    nextFunctionStamp();
    nextShortJumpEpoch();
    pinnedAlignment_ = 0;
    (context.builder)->pruneDeadRelocations();
    if (context.builder->backendBuildCfg().optimizes() && returnInsteadOfJumpingToReturn(context))
        context.passChanged = true;

    if (slots_.size() < context.instructions->slotCount())
        slots_.resize(context.instructions->slotCount());
    if (boundRelocationStamps_.size() < relocations.size())
        boundRelocationStamps_.resize(relocations.size(), 0);

    // Build instruction->relocation lookup once so LoadRegPtrReloc can bind encoded offsets.
    for (uint32_t idx = 0; idx < relocations.size(); ++idx)
    {
        const MicroRelocation& reloc = relocations[idx];
        if (reloc.instructionRef.isInvalid())
            continue;
        SlotInfo& slot       = slots_[reloc.instructionRef.get()];
        slot.relocationIndex = idx;
        slot.relocationStamp = functionStamp_;
    }

    collectLoopHeaders(context);
    collectHeaderEntries(context);
    cleanUpperState_ = usesUpperVectorState(context);
    encoder.prepareUnwind(*context.builder, context.callConvKind);

    uint32_t barrierLayouts = 0;
    for (;;)
    {
        encoder.resetCode();
        context.windowsUnwindBeginOffset = 0;

        // The unwind builder has to tell the frame register from the other copies of
        // the stack pointer a prologue makes, and only the calling convention knows
        // which one that is.
        encoder.setUnwindFrameRegister(CallConv::get(context.callConvKind).framePointer);

        nextLayoutStamp();
        pendingLabelJumps_.clear();
        callOffsets_.clear();
        paddingBudget_   = 0;
        barrierMismatch_ = false;
        prevInstrStart_  = 0;
        prevInstrEnd_    = 0;
        prevFusion_      = FusionKind::None;

        // Emit with the short branches already proved by the preceding layout.
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            if (it.current == context.windowsUnwindBeginRef)
            {
                context.windowsUnwindBeginOffset = static_cast<uint32_t>(encoder.currentOffset());
                encoder.beginUnwindRange(context.windowsUnwindBeginOffset);
            }
            if (isReturningCall(it->op))
                callOffsets_.push_back(static_cast<uint32_t>(encoder.currentOffset()));
            encodeInstruction(context, it.current, *it);
            encodeBarrierPadding(encoder, it.current);
        }

        bool foundShorterJump = false;
        for (const auto& pending : pendingLabelJumps_)
        {
            const LabelInfo* label = findLabelInfo(pending.labelRef);
            SWC_ASSERT(label != nullptr);
            if (!label)
                continue;

            encoder.encodePatchJump(pending.jump, label->offset);

            const int64_t displacement = static_cast<int64_t>(label->offset) - static_cast<int64_t>(pending.jump.offsetStart);
            if (pending.jump.opBits == MicroOpBits::B8)
            {
                SWC_ASSERT(displacement >= std::numeric_limits<int8_t>::min() && displacement <= std::numeric_limits<int8_t>::max());
                continue;
            }

            // Only a conditional jump has a shorter encoding. A label address or a jump-table
            // entry names no instruction, and counting one as newly short only repeated the
            // layout to emit the same bytes.
            if (pending.instructionRef.isInvalid())
                continue;

            // Shrinking other branches moves the loop headers in between, and each
            // header's padding can then grow back to its full width. A branch is
            // made short only when it still fits with every such padding at its
            // widest, so no later layout can push it out of range.
            const uint32_t paddedBetween = label->paddingBefore > pending.paddingBefore ? label->paddingBefore - pending.paddingBefore : pending.paddingBefore - label->paddingBefore;
            const int64_t  worstCase     = static_cast<int64_t>(paddedBetween);
            if (displacement - worstCase < std::numeric_limits<int8_t>::min() || displacement + worstCase > std::numeric_limits<int8_t>::max())
                continue;

            SlotInfo& slot = slots_[pending.instructionRef.get()];
            if (slot.shortJumpStamp != shortJumpEpoch_)
            {
                slot.shortJumpStamp = shortJumpEpoch_;
                foundShorterJump    = true;
            }
        }

        // Shrinking a branch can only bring every intervening target closer. Repeat until
        // no remaining rel32 branch fits rel8; the last layout is the emitted one.
        if (foundShorterJump)
            continue;

        // Once the branches are settled, pin the headers of the loops whose closing branch
        // group sits badly. Each header is pinned at most once, so this ends.
        // A header padded behind a barrier is redone once the distance to it is known; the
        // same short branches give the same distance, so that layout is final.
        const bool pinLayout = pendingLabelJumps_.size() <= K_MAX_JUMPS_FOR_LOOP_PLACEMENT &&
                               (pinLoopBranchGroups() || fitInnerLoopsInFetchLines());
        if (!pinLayout)
        {
            if (!barrierMismatch_ || ++barrierLayouts > K_MAX_BARRIER_LAYOUTS)
                break;
            continue;
        }
        nextShortJumpEpoch();
        barrierLayouts = 0;
    }

    SWC_INTERNAL_CHECK(context.windowsUnwindBeginRef.isInvalid() || context.windowsUnwindBeginOffset != 0);

    // Offsets are relative to the function. Its final placement must preserve
    // the widest branch/fetch window used by a pinned header.
    if (pinnedAlignment_)
        context.codeAlignment = std::max(context.codeAlignment, pinnedAlignment_);

    // Every relocation the code still carries names an instruction that was
    // encoded, and encoding that instruction is what writes its patch site
    // down. One that nothing bound keeps the offset it was created with -
    // zero, the first bytes of the function - and the image writer patches
    // there, corrupting code that has nothing to do with the constant. That
    // is a silent wrong image, so it stops the compiler here instead: a rule
    // that rewrites a relocated access into an encoding whose displacement
    // this pass does not bind is a defect in the rule, and this is where it
    // becomes visible.
    for (uint32_t idx = 0; idx < relocations.size(); ++idx)
    {
        // Several relocations on one instruction share its patch site; the last one owns it.
        uint32_t owner = 0;
        if (findRelocationIndex(owner, relocations[idx].instructionRef) && owner == idx)
            SWC_INTERNAL_CHECK(boundRelocationStamps_[idx] == layoutStamp_);
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();

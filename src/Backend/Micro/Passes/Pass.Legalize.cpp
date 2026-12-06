#include "pch.h"
#include "Backend/Micro/Passes/Pass.Legalize.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroInstrInfo.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Main/TaskContext.h"
#include "Support/Math/ApInt.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

// Rewrites non-encodable instruction forms into legal encoder forms.
//
// The encoder publishes a `MicroConformanceIssue` for every micro-instruction
// it cannot emit as-is (oversized immediates, unsupported mem+imm patterns,
// fixed-register operand constraints like `cl` for variable shifts, ...).
// This pass walks the IR, queries the encoder for the next issue on the
// current instruction, and dispatches to a kind-specific rewrite (clamping
// an immediate, splitting a 64-bit store into two 32-bit stores, materializing
// a value into a scratch register, swapping operands to a fixed reg, ...).
// Each rewrite leaves the IR semantically equivalent; the inner loop keeps
// re-querying the same instruction until the encoder reports it conformant,
// so a single instruction may be rewritten through several intermediate forms.
//
// Two helpers underpin the rewrites:
//   - mustPreserveRegAfterInstruction / isRegUsedBeforeDefinitionWithinLocalFlow:
//     liveness probes used to decide whether a fixed register has to be
//     saved/restored around the rewrite. Preservation follows the exact CFG
//     when available; strictly local rewrites keep the cheaper linear probe.
//   - addVirtualForbiddenReg / addLiveConcreteForbiddenRegsAfterInstruction:
//     teach the register allocator to keep the freshly-introduced virtual
//     register away from physical registers that are still live, so the
//     rewrite cannot be undone by a later coalescing.
//
// Note: the scratch-frame scaffolding (stackScratchFrameSize / insertScratchFrame /
// computeStackScratchBaseOffset) is wired but currently unused — the float
// immediate rewrite uses push/pop around the scratch reg instead. The hooks
// stay in place because some encoder backends will need a function-wide
// scratch slot rather than a transient push.

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint64_t U32_MASK             = 0xFFFFFFFFu;
    constexpr uint64_t REG_STACK_SLOT_SIZE  = 8;
    constexpr uint64_t LEGALIZE_STACK_ALIGN = 16;

    bool hasOperand(const MicroInstr& inst, const MicroInstrOperand* ops, uint8_t operandIndex)
    {
        return ops && operandIndex < inst.numOperands;
    }

    // Scans forward from instRef looking for a use/def of reg.
    // Returns true on use (live), false on def (killed), false if reg invalid,
    // or fallbackResult if instRef is not found / a local dataflow barrier is hit
    // before any use/def — the two callers disagree on this conservative default.
    bool scanRegLivenessAfterInstruction(const MicroPassContext& context, MicroInstrRef instRef, MicroReg reg, bool fallbackResult)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        if (!reg.isValid())
            return false;

        if (!context.instructions->ptr(instRef))
            return fallbackResult;

        auto walker = MicroStorage::Iterator{context.instructions, instRef};
        for (++walker; walker.current.isValid(); ++walker)
        {
            const MicroInstr&    scanInst = *walker;
            const MicroInstrDef& info     = MicroInstr::info(scanInst.op);
            if (scanInst.op == MicroInstrOpcode::Label ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction))
                return fallbackResult;

            const MicroPassHelpers::RegTouch touch = MicroPassHelpers::regTouch(scanInst, *context.operands, reg, context.encoder);
            if (touch.use)
                return true;
            if (touch.def)
                return false;
        }

        return false;
    }

    bool mustPreserveRegAfterInstruction(const MicroPassContext& context, MicroInstrRef instRef, MicroReg reg)
    {
        const auto& cfg = context.builder->controlFlowGraph();
        if (!cfg.supportsDeadCodeLiveness() || cfg.hasUnsupportedControlFlowForCfgLiveness())
            return scanRegLivenessAfterInstruction(context, instRef, reg, true);
        return MicroPassHelpers::isRegisterLiveAfterInstruction(context, instRef, reg, true);
    }

    bool isRegUsedBeforeDefinitionWithinLocalFlowAfterInstruction(const MicroPassContext& context, MicroInstrRef instRef, MicroReg reg)
    {
        return scanRegLivenessAfterInstruction(context, instRef, reg, false);
    }

    void addVirtualForbiddenReg(const MicroPassContext& context, MicroReg virtualReg, MicroReg concreteReg)
    {
        SWC_ASSERT(context.builder);
        SWC_ASSERT(virtualReg.isVirtual());
        if (!concreteReg.isInt() && !concreteReg.isFloat())
            return;

        context.builder->addVirtualRegForbiddenPhysReg(virtualReg, concreteReg);
    }

    void addVirtualForbiddenRegIfNeeded(const MicroPassContext& context, MicroReg reg, MicroReg concreteReg)
    {
        if (reg.isVirtual())
            addVirtualForbiddenReg(context, reg, concreteReg);
    }

    void addLiveConcreteForbiddenRegsAfterInstruction(const MicroPassContext& context, MicroInstrRef instRef, MicroReg virtualReg)
    {
        SWC_ASSERT(virtualReg.isVirtual());
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);
        // After interval allocation every carried value has concrete uses.
        // The allocator protects that liveness and can save an untouched
        // register for a short borrow. Making liveness a permanent operand
        // prohibition would prevent that save/restore fallback as well.
        if (!context.isFirstAllocationSweep && context.intervalAllocated)
            return;
        if (!context.instructions->ptr(instRef))
            return;

        using MicroPassHelpers::MicroPhysLiveness;
        const CallConv& conv        = CallConv::get(context.callConvKind);
        uint64_t        pendingRegs = 0;
        for (const MicroRegSpan regs : {conv.intRegs.span(), conv.floatRegs.span()})
        {
            for (const MicroReg reg : regs)
            {
                const uint32_t bit = MicroPhysLiveness::bitOf(reg);
                if (bit < MicroPhysLiveness::K_INVALID_BIT)
                    pendingRegs |= 1ull << bit;
            }
        }

        // Every register asks the same first-touch question over this suffix.
        // Resolve them together, retaining the local probe's barrier-before-touch
        // and use-before-definition rules.
        uint64_t liveRegs = 0;
        auto     walker   = MicroStorage::Iterator{context.instructions, instRef};
        for (++walker; pendingRegs && walker.current.isValid(); ++walker)
        {
            const MicroInstr&    scanInst = *walker;
            const MicroInstrDef& info     = MicroInstr::info(scanInst.op);
            if (scanInst.op == MicroInstrOpcode::Label ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction))
                break;

            if (context.encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef))
            {
                const MicroInstrUseDef useDef = scanInst.collectUseDef(*context.operands, context.encoder);
                for (const MicroReg reg : useDef.uses)
                {
                    const uint32_t bit = MicroPhysLiveness::bitOf(reg);
                    if (bit >= MicroPhysLiveness::K_INVALID_BIT)
                        continue;
                    const uint64_t mask = 1ull << bit;
                    liveRegs |= pendingRegs & mask;
                    pendingRegs &= ~mask;
                }
                for (const MicroReg reg : useDef.defs)
                {
                    const uint32_t bit = MicroPhysLiveness::bitOf(reg);
                    if (bit < MicroPhysLiveness::K_INVALID_BIT)
                        pendingRegs &= ~(1ull << bit);
                }
                continue;
            }

            if (const MicroInstrOperand* ops = scanInst.ops(*context.operands))
            {
                const auto modes   = info.resolvedRegModes(ops);
                uint64_t   defined = 0;
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] == MicroInstrRegMode::None)
                        continue;
                    const uint32_t bit = MicroPhysLiveness::bitOf(ops[i].reg);
                    if (bit >= MicroPhysLiveness::K_INVALID_BIT)
                        continue;
                    const uint64_t mask = 1ull << bit;
                    if (modes[i] == MicroInstrRegMode::Use || modes[i] == MicroInstrRegMode::UseDef)
                        liveRegs |= pendingRegs & mask;
                    if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                        defined |= mask;
                }
                pendingRegs &= ~(liveRegs | defined);
            }
        }

        // Preserve ABI-list insertion order. Registers outside the mask retain
        // the original local query rather than silently losing an exclusion.
        for (const MicroRegSpan regs : {conv.intRegs.span(), conv.floatRegs.span()})
        {
            for (const MicroReg reg : regs)
            {
                const uint32_t bit  = MicroPhysLiveness::bitOf(reg);
                const bool     live = bit < MicroPhysLiveness::K_INVALID_BIT ? (liveRegs & (1ull << bit)) != 0 : isRegUsedBeforeDefinitionWithinLocalFlowAfterInstruction(context, instRef, reg);
                if (live)
                    addVirtualForbiddenReg(context, virtualReg, reg);
            }
        }
    }

    MicroReg allocateVirtualIntReg(const MicroPassContext& context, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
        const MicroReg result = MicroReg::virtualIntReg(nextVirtualIntRegIndex);
        ++nextVirtualIntRegIndex;
        SWC_UNUSED(context);
        return result;
    }

    MicroReg allocateVirtualFloatReg(const MicroPassContext& context, uint32_t& nextVirtualFloatRegIndex)
    {
        SWC_ASSERT(nextVirtualFloatRegIndex < MicroReg::K_MAX_INDEX);
        const MicroReg result = MicroReg::virtualFloatReg(nextVirtualFloatRegIndex);
        ++nextVirtualFloatRegIndex;
        SWC_UNUSED(context);
        return result;
    }

    uint64_t immediateValueU64(const MicroInstrOperand& operand)
    {
        if (!operand.hasWideImmediateValue())
            return operand.valueU64;

        const ApInt& value = operand.wideImmediateValue();
        if (!value.fit64())
            return 0;
        return value.as64();
    }

    uint64_t computeStackScratchBaseOffset(const MicroPassContext& context, const Encoder& encoder, MicroInstrRef instRef, uint64_t stackScratchFrameSize)
    {
        if (!stackScratchFrameSize)
            return 0;

        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        const MicroReg stackPointerReg = encoder.stackPointerReg();
        int64_t        stackDelta      = 0;

        const MicroStorage::View view  = context.instructions->view();
        const auto               endIt = view.end();
        for (auto it = view.begin(); it != endIt && it.current != instRef; ++it)
        {
            const MicroInstr&        scanInst = *it;
            const MicroInstrOperand* scanOps  = scanInst.ops(*context.operands);
            if (!scanOps)
                continue;

            if (scanInst.op == MicroInstrOpcode::Push)
            {
                stackDelta += static_cast<int64_t>(REG_STACK_SLOT_SIZE);
                continue;
            }

            if (scanInst.op == MicroInstrOpcode::Pop)
            {
                stackDelta -= static_cast<int64_t>(REG_STACK_SLOT_SIZE);
                continue;
            }

            if (scanInst.op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            if (scanOps[0].reg != stackPointerReg || scanOps[1].opBits != MicroOpBits::B64)
                continue;

            const uint64_t immValue = immediateValueU64(scanOps[3]);
            if (scanOps[2].microOp == MicroOp::Subtract)
                stackDelta += static_cast<int64_t>(immValue);
            else if (scanOps[2].microOp == MicroOp::Add)
                stackDelta -= static_cast<int64_t>(immValue);
        }

        if (std::cmp_less_equal(stackDelta, stackScratchFrameSize))
            return 0;
        return static_cast<uint64_t>(stackDelta - static_cast<int64_t>(stackScratchFrameSize));
    }

    void insertScratchFrame(const MicroPassContext& context, const Encoder& encoder, uint64_t frameSize)
    {
        if (!frameSize)
            return;

        const auto beginIt = context.instructions->view().begin();
        if (beginIt == context.instructions->view().end())
            return;

        const MicroReg      stackPointerReg = encoder.stackPointerReg();
        const MicroInstrRef firstRef        = beginIt.current;

        std::array<MicroInstrOperand, 4> stackAdjustOps;
        stackAdjustOps[0].reg      = stackPointerReg;
        stackAdjustOps[1].opBits   = MicroOpBits::B64;
        stackAdjustOps[2].microOp  = MicroOp::Subtract;
        stackAdjustOps[3].valueU64 = frameSize;
        context.instructions->insertSyntheticBefore(*context.operands, firstRef, MicroInstrOpcode::OpBinaryRegImm, stackAdjustOps);

        stackAdjustOps[2].microOp = MicroOp::Add;
        // Inserting before the current instruction preserves its successor and iterator.
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            if (it->op == MicroInstrOpcode::Ret)
                context.instructions->insertSyntheticBefore(*context.operands, it.current, MicroInstrOpcode::OpBinaryRegImm, stackAdjustOps);
        }
    }

    void removeInstruction(const MicroPassContext& context, MicroInstrRef instRef)
    {
        // Remove instruction after replacements have been inserted before its position.
        const bool erased = context.instructions->erase(instRef);
        SWC_ASSERT(erased);
    }

    void applyClampImmediate(const MicroInstr& inst, MicroInstrOperand* ops, const MicroConformanceIssue& issue)
    {
        SWC_ASSERT(hasOperand(inst, ops, issue.operandIndex));
        // Every limit is a low-bit mask: the operand width of an immediate, or 0x7F for a
        // shift count. Keeping the low bits keeps the result, since an immediate is truncated
        // to its width and a shift count is taken modulo 32 or 64. Saturating instead turned
        // a count of 0x84 (a shift by 4) into a shift by 31.
        SWC_ASSERT((issue.valueLimitU64 & (issue.valueLimitU64 + 1)) == 0);
        const uint64_t clampedValue = ops[issue.operandIndex].valueU64 & issue.valueLimitU64;
        ops[issue.operandIndex].setImmediateValue(ApInt(clampedValue, 64));
    }

    void applyNormalizeOpBits(const MicroInstr& inst, MicroInstrOperand* ops, const MicroConformanceIssue& issue)
    {
        SWC_ASSERT(hasOperand(inst, ops, issue.operandIndex));
        ops[issue.operandIndex].opBits = issue.normalizedOpBits;
    }

    void applySplitLoadMemImm64(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::LoadMemImm);
        SWC_ASSERT(inst.numOperands >= 4);

        const MicroReg memReg    = ops[0].reg;
        const uint64_t memOffset = ops[2].valueU64;
        const uint64_t value     = ops[3].valueU64;
        const auto     lowU32    = static_cast<uint32_t>(value & U32_MASK);
        const auto     highU32   = static_cast<uint32_t>((value >> 32) & U32_MASK);

        // Some encoders cannot store a 64-bit immediate to memory directly.
        // Rewrite as two 32-bit stores at [offset] and [offset + 4].
        std::array<MicroInstrOperand, 4> lowOps;
        lowOps[0].reg      = memReg;
        lowOps[1].opBits   = MicroOpBits::B32;
        lowOps[2].valueU64 = memOffset;
        lowOps[3].valueU64 = lowU32;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadMemImm, lowOps);

        std::array<MicroInstrOperand, 4> highOps;
        highOps[0].reg      = memReg;
        highOps[1].opBits   = MicroOpBits::B32;
        highOps[2].valueU64 = memOffset + 4;
        highOps[3].valueU64 = highU32;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadMemImm, highOps);
        removeInstruction(context, instRef);
    }

    void applySplitLoadAmcMemImm64(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::LoadAmcMemImm);
        SWC_ASSERT(inst.numOperands >= 8);

        const MicroReg    regBase       = ops[0].reg;
        const MicroReg    regMul        = ops[1].reg;
        const MicroOpBits opBitsBaseMul = ops[3].opBits;
        const uint64_t    mulValue      = ops[5].valueU64;
        const uint64_t    addValue      = ops[6].valueU64;
        const uint64_t    value         = ops[7].valueU64;
        const auto        lowU32        = static_cast<uint32_t>(value & U32_MASK);
        const auto        highU32       = static_cast<uint32_t>((value >> 32) & U32_MASK);

        // Same split strategy for address-mode-combined memory stores.
        std::array<MicroInstrOperand, 8> lowOps;
        lowOps[0].reg      = regBase;
        lowOps[1].reg      = regMul;
        lowOps[3].opBits   = opBitsBaseMul;
        lowOps[4].opBits   = MicroOpBits::B32;
        lowOps[5].valueU64 = mulValue;
        lowOps[6].valueU64 = addValue;
        lowOps[7].valueU64 = lowU32;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadAmcMemImm, lowOps);

        std::array<MicroInstrOperand, 8> highOps;
        highOps[0].reg      = regBase;
        highOps[1].reg      = regMul;
        highOps[3].opBits   = opBitsBaseMul;
        highOps[4].opBits   = MicroOpBits::B32;
        highOps[5].valueU64 = mulValue;
        highOps[6].valueU64 = addValue + 4;
        highOps[7].valueU64 = highU32;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadAmcMemImm, highOps);
        removeInstruction(context, instRef);
    }

    void applyRewriteLoadFloatRegImm(const MicroPassContext& context, const Encoder& encoder, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, uint64_t stackScratchBaseOffset, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_UNUSED(encoder);
        SWC_UNUSED(stackScratchBaseOffset);
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::LoadRegImm || inst.op == MicroInstrOpcode::LoadRegPtrImm || inst.op == MicroInstrOpcode::LoadRegPtrReloc);
        SWC_ASSERT(inst.numOperands >= 3);

        const MicroReg dstReg = ops[0].reg;
        MicroOpBits    opBits = ops[1].opBits;
        if (opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64)
            opBits = MicroOpBits::B64;

        // Positive zero needs no constant load or GP staging. Test its bits so
        // negative zero keeps its sign, and leave address relocations intact.
        if (inst.op == MicroInstrOpcode::LoadRegImm && ops[2].isImmediateZero())
        {
            std::array<MicroInstrOperand, 2> clearOps;
            clearOps[0].reg    = dstReg;
            clearOps[1].opBits = opBits;
            context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::ClearReg, clearOps);
            removeInstruction(context, instRef);
            return;
        }

        // A literal float constant is better read out of the constant segment
        // than rebuilt in a register. The instruction-pointer-relative load below
        // is one instruction; the general-purpose staging further down is two,
        // and it holds an integer register while it does it - in the middle of
        // whatever loop the constant happens to sit in. Only a plain immediate
        // qualifies: the relocated forms already name an address of their own.
        if (inst.op == MicroInstrOpcode::LoadRegImm && context.builder && context.taskContext && context.taskContext->hasCompiler())
        {
            const bool wideImmediate = ops[2].hasWideImmediateValue();
            if (!wideImmediate || ops[2].wideImmediateValue().fit64())
            {
                const uint64_t rawBits = wideImmediate ? ops[2].wideImmediateValue().as64() : ops[2].valueU64;

                // Always eight bytes, whatever the operand width: the JIT copies
                // whole slots into its constant island, and a four-byte entry
                // would have it read past the end of the segment allocation.
                char payload[8] = {};
                std::memcpy(payload, &rawBits, opBits == MicroOpBits::B64 ? sizeof(uint64_t) : sizeof(uint32_t));

                DataSegmentRef         segmentRef;
                const std::string_view stored = context.taskContext->cstMgr().addPayloadBuffer(std::string_view{payload, sizeof(payload)}, &segmentRef);

                std::array<MicroInstrOperand, 4> ripLoadOps;
                ripLoadOps[0].reg              = dstReg;
                ripLoadOps[1].reg              = MicroReg::instructionPointer();
                ripLoadOps[2].opBits           = opBits;
                ripLoadOps[3].valueU64         = 0;
                const MicroInstrRef ripLoadRef = context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegMem, ripLoadOps);

                MicroRelocation relocation;
                relocation.kind           = MicroRelocation::Kind::ConstantAddress;
                relocation.form           = MicroRelocation::Form::Relative32;
                relocation.instructionRef = ripLoadRef;
                relocation.targetAddress  = reinterpret_cast<uint64_t>(stored.data());
                relocation.constantShard  = segmentRef.shardIndex;
                relocation.constantOffset = segmentRef.offset;
                context.builder->addRelocation(relocation);

                removeInstruction(context, instRef);
                return;
            }
        }

        // Stage the constant in a fresh GP scratch, then move GP -> XMM through
        // LoadRegReg. The encoder is responsible for picking the right cross-class
        // move (movd/movq on x86, fmov on ARM, etc.); if some target can't encode
        // a direct GP-to-float move, it will report a follow-up conformance issue
        // on the LoadRegReg and the legalize loop will lower it further.
        const MicroReg scratchReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
        addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, scratchReg);

        std::array<MicroInstrOperand, 3> loadImmOps;
        loadImmOps[0].reg              = scratchReg;
        loadImmOps[1].opBits           = opBits;
        loadImmOps[2]                  = ops[2];
        const MicroInstrRef loadImmRef = context.instructions->insertDerivedBefore(*context.operands, instRef, inst.op, loadImmOps);

        // The replacement GP load now owns the address materialization.
        if (context.builder)
        {
            for (MicroRelocation& relocation : context.builder->codeRelocations())
            {
                if (relocation.instructionRef == instRef)
                    relocation.instructionRef = loadImmRef;
            }
        }

        std::array<MicroInstrOperand, 3> moveOps;
        moveOps[0].reg    = dstReg;
        moveOps[1].reg    = scratchReg;
        moveOps[2].opBits = opBits;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegReg, moveOps);

        removeInstruction(context, instRef);
    }

    struct AddressOperation
    {
        MicroReg    dstReg;
        MicroReg    baseReg;
        MicroReg    indexReg;
        MicroOpBits dstBits;
        MicroOpBits valueBits;
    };

    void insertAddressOperation(const MicroPassContext& context, MicroInstrRef instRef, const AddressOperation& operation, uint64_t scale, uint64_t addValue)
    {
        std::array<MicroInstrOperand, 8> ops = {};
        ops[0].reg                           = operation.dstReg;
        ops[1].reg                           = operation.baseReg;
        ops[2].reg                           = operation.indexReg;
        ops[3].opBits                        = operation.dstBits;
        ops[4].opBits                        = operation.valueBits;
        ops[5].valueU64                      = scale;
        ops[6].valueU64                      = addValue;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadAddrAmcRegMem, ops);
    }

    // Multiplies the index by the binary digits of the scale, most significant first: each one
    // bit is 'acc = index + acc * 2^k', each extra zero 'acc = acc + acc'. Only address operations,
    // so the flags of the instructions around survive, as they do around the original address.
    void rewriteLoadAddrAmcScaleKeepingFlags(const MicroPassContext& context, MicroInstrRef instRef, const AddressOperation& address, uint64_t mulValue, uint64_t addValue, uint32_t& nextVirtualIntRegIndex)
    {
        // The last step is the address itself: it absorbs up to three trailing zero bits.
        const uint64_t lowScale = 1ull << std::min(std::countr_zero(mulValue), 3);
        const uint64_t factor   = mulValue / lowScale;

        // The chain reads the index and the base after writing its accumulator.
        MicroReg accReg = address.dstReg;
        if (accReg == address.baseReg || accReg == address.indexReg)
        {
            accReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, accReg, address.baseReg);
            addVirtualForbiddenReg(context, accReg, address.indexReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, accReg);
        }

        std::array<MicroInstrOperand, 3> moveOps;
        moveOps[0].reg    = accReg;
        moveOps[1].reg    = address.indexReg;
        moveOps[2].opBits = MicroOpBits::B64;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegReg, moveOps);

        const AddressOperation addIndex = {accReg, address.indexReg, accReg, address.dstBits, address.valueBits};
        const AddressOperation doubling = {accReg, accReg, accReg, address.dstBits, address.valueBits};
        uint32_t               zeros    = 0;
        for (int bit = std::bit_width(factor) - 2; bit >= 0; --bit)
        {
            if (!((factor >> bit) & 1))
            {
                ++zeros;
                continue;
            }

            for (; zeros > 2; --zeros)
                insertAddressOperation(context, instRef, doubling, 1, 0);
            insertAddressOperation(context, instRef, addIndex, 2ull << zeros, 0);
            zeros = 0;
        }

        for (; zeros; --zeros)
            insertAddressOperation(context, instRef, doubling, 1, 0);
        insertAddressOperation(context, instRef, {address.dstReg, address.baseReg, accReg, address.dstBits, address.valueBits}, lowScale, addValue);
        removeInstruction(context, instRef);
    }

    void applyRewriteLoadAddrAmcScale(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::LoadAddrAmcRegMem);
        SWC_ASSERT(inst.numOperands >= 7);

        const MicroReg dstReg   = ops[0].reg;
        const MicroReg baseReg  = ops[1].reg;
        const MicroReg indexReg = ops[2].reg;
        const uint64_t mulValue = ops[5].valueU64;
        const uint64_t addValue = ops[6].valueU64;
        // Inserting may move the operand storage: keep the widths before.
        const MicroOpBits dstBits   = ops[3].opBits;
        const MicroOpBits valueBits = ops[4].opBits;

        // A scale of 3, 5 or 9 times an encodable one is two address operations: the index
        // times 3, 5 or 9, then the address with the remaining scale. Neither writes the
        // flags, as the original address does not, and neither multiplies.
        uint64_t lowFactor = 0;
        uint64_t lowScale  = 0;
        for (const uint64_t scale : {1ull, 2ull, 4ull, 8ull})
        {
            const uint64_t factor = mulValue / scale;
            if (mulValue % scale == 0 && (factor == 3 || factor == 5 || factor == 9))
            {
                lowFactor = factor;
                lowScale  = scale;
                break;
            }
        }

        // Any other scale multiplies and adds, which write the flags. While a later instruction
        // still reads them, the address operations must do the multiply themselves.
        if (!lowFactor && !MicroPassHelpers::areCpuFlagsDeadAfter(*context.instructions, *context.operands, instRef, context.builder))
        {
            rewriteLoadAddrAmcScaleKeepingFlags(context, instRef, {dstReg, baseReg, indexReg, dstBits, valueBits}, mulValue, addValue, nextVirtualIntRegIndex);
            return;
        }

        MicroReg scaledIndexReg = dstReg;
        if (dstReg == baseReg)
        {
            scaledIndexReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, scaledIndexReg, dstReg);
            addVirtualForbiddenReg(context, scaledIndexReg, indexReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, scaledIndexReg);
        }

        if (lowFactor)
        {
            insertAddressOperation(context, instRef, {scaledIndexReg, indexReg, indexReg, dstBits, valueBits}, lowFactor - 1, 0);
            insertAddressOperation(context, instRef, {dstReg, baseReg, scaledIndexReg, dstBits, valueBits}, lowScale, addValue);
            removeInstruction(context, instRef);
            return;
        }

        if (scaledIndexReg != indexReg)
        {
            std::array<MicroInstrOperand, 3> moveOps;
            moveOps[0].reg    = scaledIndexReg;
            moveOps[1].reg    = indexReg;
            moveOps[2].opBits = MicroOpBits::B64;
            context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegReg, moveOps);
        }

        if (mulValue != 1)
        {
            std::array<MicroInstrOperand, 4> mulOps;
            mulOps[0].reg      = scaledIndexReg;
            mulOps[1].opBits   = MicroOpBits::B64;
            mulOps[2].microOp  = MicroOp::MultiplySigned;
            mulOps[3].valueU64 = mulValue;
            context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::OpBinaryRegImm, mulOps);
        }

        std::array<MicroInstrOperand, 4> addBaseOps;
        addBaseOps[0].reg     = dstReg;
        addBaseOps[1].reg     = dstReg == baseReg ? scaledIndexReg : baseReg;
        addBaseOps[2].opBits  = MicroOpBits::B64;
        addBaseOps[3].microOp = MicroOp::Add;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::OpBinaryRegReg, addBaseOps);

        if (addValue)
        {
            std::array<MicroInstrOperand, 4> addImmOps;
            addImmOps[0].reg      = dstReg;
            addImmOps[1].opBits   = MicroOpBits::B64;
            addImmOps[2].microOp  = MicroOp::Add;
            addImmOps[3].valueU64 = addValue;
            context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::OpBinaryRegImm, addImmOps);
        }

        removeInstruction(context, instRef);
    }

    void insertMoveRegReg(const MicroPassContext& context, MicroInstrRef instRef, MicroReg dstReg, MicroReg srcReg, MicroOpBits opBits)
    {
        std::array<MicroInstrOperand, 3> ops;
        ops[0].reg    = dstReg;
        ops[1].reg    = srcReg;
        ops[2].opBits = opBits;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegReg, ops);
    }

    void insertLoadRegMem(const MicroPassContext& context, MicroInstrRef instRef, MicroReg dstReg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
    {
        std::array<MicroInstrOperand, 4> ops;
        ops[0].reg      = dstReg;
        ops[1].reg      = memReg;
        ops[2].opBits   = opBits;
        ops[3].valueU64 = memOffset;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegMem, ops);
    }

    void insertLoadMemReg(const MicroPassContext& context, MicroInstrRef instRef, MicroReg memReg, uint64_t memOffset, MicroReg srcReg, MicroOpBits opBits)
    {
        std::array<MicroInstrOperand, 4> ops;
        ops[0].reg      = memReg;
        ops[1].reg      = srcReg;
        ops[2].opBits   = opBits;
        ops[3].valueU64 = memOffset;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadMemReg, ops);
    }

    void insertBinaryRegReg(const MicroPassContext& context, MicroInstrRef instRef, MicroReg dstReg, MicroReg srcReg, MicroOp op, MicroOpBits opBits)
    {
        std::array<MicroInstrOperand, 4> ops;
        ops[0].reg     = dstReg;
        ops[1].reg     = srcReg;
        ops[2].opBits  = opBits;
        ops[3].microOp = op;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::OpBinaryRegReg, ops);
    }

    void insertBinaryMemReg(const MicroPassContext& context, MicroInstrRef instRef, MicroReg memReg, uint64_t memOffset, MicroReg srcReg, MicroOp op, MicroOpBits opBits)
    {
        std::array<MicroInstrOperand, 5> ops;
        ops[0].reg      = memReg;
        ops[1].reg      = srcReg;
        ops[2].opBits   = opBits;
        ops[3].microOp  = op;
        ops[4].valueU64 = memOffset;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::OpBinaryMemReg, ops);
    }

    void insertCmpRegReg(const MicroPassContext& context, MicroInstrRef instRef, MicroReg lhsReg, MicroReg rhsReg, MicroOpBits opBits)
    {
        std::array<MicroInstrOperand, 3> ops;
        ops[0].reg    = lhsReg;
        ops[1].reg    = rhsReg;
        ops[2].opBits = opBits;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::CmpRegReg, ops);
    }

    void insertCmpMemReg(const MicroPassContext& context, MicroInstrRef instRef, MicroReg memReg, uint64_t memOffset, MicroReg rhsReg, MicroOpBits opBits)
    {
        std::array<MicroInstrOperand, 4> ops;
        ops[0].reg      = memReg;
        ops[1].reg      = rhsReg;
        ops[2].opBits   = opBits;
        ops[3].valueU64 = memOffset;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::CmpMemReg, ops);
    }

    // Re-emits a three-register form with new registers and the rest of its
    // operands as they were: the ternary's width and operation, or the
    // compare-exchange's width and displacement.
    void insertThreeRegisterForm(const MicroPassContext& context, MicroInstrRef instRef, MicroInstrOpcode opcode, const MicroInstrOperand& tail3, const MicroInstrOperand& tail4, MicroReg reg0, MicroReg reg1, MicroReg reg2)
    {
        SWC_ASSERT(opcode == MicroInstrOpcode::OpTernaryRegRegReg || opcode == MicroInstrOpcode::CompareExchangeRegMemReg);

        std::array<MicroInstrOperand, 5> ops;
        ops[0].reg = reg0;
        ops[1].reg = reg1;
        ops[2].reg = reg2;
        ops[3]     = tail3;
        ops[4]     = tail4;
        context.instructions->insertDerivedBefore(*context.operands, instRef, opcode, ops);
    }

    void insertLoadRegImm(const MicroPassContext& context, MicroInstrRef instRef, MicroReg dstReg, MicroOpBits opBits, const MicroInstrOperand& immOperand)
    {
        std::array<MicroInstrOperand, 3> ops;
        ops[0].reg    = dstReg;
        ops[1].opBits = opBits;
        ops[2]        = immOperand;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegImm, ops);
    }

    void applyRewriteRegImmToRegReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpBinaryRegImm || inst.op == MicroInstrOpcode::OpBinaryMemImm || inst.op == MicroInstrOpcode::TestRegImm || inst.op == MicroInstrOpcode::TestMemImm || inst.op == MicroInstrOpcode::CmpRegImm || inst.op == MicroInstrOpcode::CmpMemImm);

        const MicroInstrOpcode originalOpcode = inst.op;
        const MicroReg         originalReg    = ops[0].reg;
        const MicroOpBits      opBits         = ops[1].opBits;
        const MicroOp          originalOp     = originalOpcode == MicroInstrOpcode::OpBinaryRegImm || originalOpcode == MicroInstrOpcode::OpBinaryMemImm ? ops[2].microOp : MicroOp::Move;
        uint64_t               originalOffset = 0;
        if (originalOpcode == MicroInstrOpcode::OpBinaryMemImm)
            originalOffset = ops[3].valueU64;
        else if (originalOpcode == MicroInstrOpcode::CmpMemImm || originalOpcode == MicroInstrOpcode::TestMemImm)
            originalOffset = ops[2].valueU64;
        MicroInstrOperand immOperand;
        if (originalOpcode == MicroInstrOpcode::OpBinaryRegImm)
            immOperand = ops[3];
        else if (originalOpcode == MicroInstrOpcode::OpBinaryMemImm)
            immOperand = ops[4];
        else if (originalOpcode == MicroInstrOpcode::CmpRegImm || originalOpcode == MicroInstrOpcode::TestRegImm)
            immOperand = ops[2];
        else
            immOperand = ops[3];

        const MicroReg scratchReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
        SWC_ASSERT(scratchReg.isValid());
        addVirtualForbiddenReg(context, scratchReg, originalReg);
        addVirtualForbiddenReg(context, scratchReg, issue.requiredReg);
        addVirtualForbiddenReg(context, scratchReg, issue.forbiddenReg);
        addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, scratchReg);

        insertLoadRegImm(context, instRef, scratchReg, opBits, immOperand);

        if (originalOpcode == MicroInstrOpcode::OpBinaryRegImm)
        {
            insertBinaryRegReg(context, instRef, originalReg, scratchReg, originalOp, opBits);
        }
        else if (originalOpcode == MicroInstrOpcode::OpBinaryMemImm)
        {
            insertBinaryMemReg(context, instRef, originalReg, originalOffset, scratchReg, originalOp, opBits);
        }
        else if (originalOpcode == MicroInstrOpcode::TestMemImm)
        {
            MicroInstrOperand test[4] = {};
            test[0].reg               = originalReg;
            test[1].reg               = scratchReg;
            test[2].opBits            = opBits;
            test[3].valueU64          = originalOffset;
            context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::TestMemReg, test);
        }
        else if (originalOpcode == MicroInstrOpcode::TestRegImm)
        {
            MicroInstrOperand test[3] = {};
            test[0].reg               = originalReg;
            test[1].reg               = scratchReg;
            test[2].opBits            = opBits;
            context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::TestRegReg, test);
        }
        else if (originalOpcode == MicroInstrOpcode::CmpRegImm)
        {
            insertCmpRegReg(context, instRef, originalReg, scratchReg, opBits);
        }
        else
        {
            insertCmpMemReg(context, instRef, originalReg, originalOffset, scratchReg, opBits);
        }

        removeInstruction(context, instRef);
    }

    void applyRewriteMemRegToRegReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, uint32_t& nextVirtualIntRegIndex, uint32_t& nextVirtualFloatRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpBinaryMemReg);

        const MicroReg    memReg    = ops[0].reg;
        const MicroReg    srcReg    = ops[1].reg;
        const MicroOpBits opBits    = ops[2].opBits;
        const MicroOp     op        = ops[3].microOp;
        const uint64_t    memOffset = ops[4].valueU64;

        MicroReg scratchReg = MicroReg::invalid();
        if (srcReg.isAnyFloat())
            scratchReg = allocateVirtualFloatReg(context, nextVirtualFloatRegIndex);
        else
            scratchReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
        SWC_ASSERT(scratchReg.isValid());

        addVirtualForbiddenReg(context, scratchReg, memReg);
        addVirtualForbiddenReg(context, scratchReg, srcReg);

        insertLoadRegMem(context, instRef, scratchReg, memReg, memOffset, opBits);
        insertBinaryRegReg(context, instRef, scratchReg, srcReg, op, opBits);
        insertLoadMemReg(context, instRef, memReg, memOffset, scratchReg, opBits);
        removeInstruction(context, instRef);
    }

    void applyRewriteRegRegOperandToFixedReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpBinaryRegReg);
        SWC_ASSERT(issue.operandIndex <= 1);

        const MicroReg    originalDstReg = ops[0].reg;
        const MicroReg    originalSrcReg = ops[1].reg;
        const MicroOpBits opBits         = ops[2].opBits;
        const MicroOp     op             = issue.replacementOp.value_or(ops[3].microOp);
        const MicroReg    requiredReg    = issue.requiredReg;
        SWC_ASSERT(requiredReg.isValid());

        const bool     operandIsDst              = issue.operandIndex == 0;
        const bool     conflict                  = operandIsDst ? originalSrcReg == requiredReg : originalDstReg == requiredReg;
        const bool     shouldPreserveRequiredReg = requiredReg != originalDstReg && mustPreserveRegAfterInstruction(context, instRef, requiredReg);
        const MicroReg nonFixedOperandReg        = operandIsDst ? originalSrcReg : originalDstReg;

        if (nonFixedOperandReg.isVirtual())
            addVirtualForbiddenReg(context, nonFixedOperandReg, requiredReg);

        MicroReg savedRequiredReg = MicroReg::invalid();
        if (shouldPreserveRequiredReg)
        {
            savedRequiredReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, savedRequiredReg, requiredReg);
            addVirtualForbiddenReg(context, savedRequiredReg, originalDstReg);
            addVirtualForbiddenReg(context, savedRequiredReg, originalSrcReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, savedRequiredReg);
            insertMoveRegReg(context, instRef, savedRequiredReg, requiredReg, MicroOpBits::B64);
        }

        MicroReg helperReg = MicroReg::invalid();
        if (conflict)
        {
            helperReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, helperReg, requiredReg);
            addVirtualForbiddenReg(context, helperReg, originalDstReg);
            addVirtualForbiddenReg(context, helperReg, originalSrcReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, helperReg);
            insertMoveRegReg(context, instRef, helperReg, requiredReg, MicroOpBits::B64);
        }

        const MicroReg    fixedOperandReg  = operandIsDst ? originalDstReg : originalSrcReg;
        const MicroOpBits fixedOperandBits = opBits == MicroOpBits::B32 ? MicroOpBits::B32 : MicroOpBits::B64;
        insertMoveRegReg(context, instRef, requiredReg, fixedOperandReg, fixedOperandBits);

        MicroReg rewrittenDstReg                           = originalDstReg;
        MicroReg rewrittenSrcReg                           = originalSrcReg;
        (operandIsDst ? rewrittenDstReg : rewrittenSrcReg) = requiredReg;

        if (conflict)
        {
            if (operandIsDst)
                rewrittenSrcReg = helperReg;
            else
                rewrittenDstReg = helperReg;
        }

        insertBinaryRegReg(context, instRef, rewrittenDstReg, rewrittenSrcReg, op, opBits);
        const MicroReg resultReg = issue.resultReg.isValid() ? issue.resultReg : rewrittenDstReg;
        if (resultReg != originalDstReg)
            insertMoveRegReg(context, instRef, originalDstReg, resultReg, opBits);

        if (savedRequiredReg.isValid())
            insertMoveRegReg(context, instRef, requiredReg, savedRequiredReg, MicroOpBits::B64);
        removeInstruction(context, instRef);
    }

    void applyRewriteRegMemOperandToFixedReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpBinaryRegMem);
        SWC_ASSERT(issue.operandIndex == 0);

        const MicroReg    originalDstReg = ops[0].reg;
        const MicroReg    originalMemReg = ops[1].reg;
        const MicroOpBits opBits         = ops[2].opBits;
        const MicroOp     op             = ops[3].microOp;
        const uint64_t    memOffset      = ops[4].valueU64;
        const MicroReg    requiredReg    = issue.requiredReg;
        SWC_ASSERT(requiredReg.isValid());

        const bool shouldPreserveRequiredReg = requiredReg != originalDstReg && mustPreserveRegAfterInstruction(context, instRef, requiredReg);
        MicroReg   savedRequiredReg          = MicroReg::invalid();
        if (shouldPreserveRequiredReg)
        {
            savedRequiredReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, savedRequiredReg, requiredReg);
            addVirtualForbiddenReg(context, savedRequiredReg, originalDstReg);
            addVirtualForbiddenReg(context, savedRequiredReg, originalMemReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, savedRequiredReg);
            insertMoveRegReg(context, instRef, savedRequiredReg, requiredReg, MicroOpBits::B64);
        }

        const MicroReg scratchReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
        addVirtualForbiddenReg(context, scratchReg, requiredReg);
        addVirtualForbiddenReg(context, scratchReg, originalDstReg);
        addVirtualForbiddenReg(context, scratchReg, originalMemReg);
        addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, scratchReg);

        insertLoadRegMem(context, instRef, scratchReg, originalMemReg, memOffset, opBits);
        if (originalDstReg != requiredReg)
            insertMoveRegReg(context, instRef, requiredReg, originalDstReg, MicroOpBits::B64);

        insertBinaryRegReg(context, instRef, requiredReg, scratchReg, op, opBits);
        if (originalDstReg != requiredReg)
            insertMoveRegReg(context, instRef, originalDstReg, requiredReg, opBits);

        if (savedRequiredReg.isValid())
            insertMoveRegReg(context, instRef, requiredReg, savedRequiredReg, MicroOpBits::B64);
        removeInstruction(context, instRef);
    }

    void applyRewriteMemRegOperandToFixedReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpBinaryMemReg);
        SWC_ASSERT(issue.operandIndex == 1);

        const MicroReg    originalMemReg = ops[0].reg;
        const MicroReg    originalSrcReg = ops[1].reg;
        const MicroOpBits opBits         = ops[2].opBits;
        const MicroOp     op             = ops[3].microOp;
        const uint64_t    memOffset      = ops[4].valueU64;
        const MicroReg    requiredReg    = issue.requiredReg;
        SWC_ASSERT(requiredReg.isValid());

        const bool mustPreserveRequiredReg = mustPreserveRegAfterInstruction(context, instRef, requiredReg);
        MicroReg   savedRequiredReg        = MicroReg::invalid();
        if (mustPreserveRequiredReg)
        {
            savedRequiredReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, savedRequiredReg, requiredReg);
            addVirtualForbiddenReg(context, savedRequiredReg, originalMemReg);
            addVirtualForbiddenReg(context, savedRequiredReg, originalSrcReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, savedRequiredReg);
            insertMoveRegReg(context, instRef, savedRequiredReg, requiredReg, MicroOpBits::B64);
        }

        MicroReg rewrittenMemReg = originalMemReg;
        if (originalMemReg == requiredReg)
        {
            rewrittenMemReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, rewrittenMemReg, requiredReg);
            addVirtualForbiddenReg(context, rewrittenMemReg, originalMemReg);
            addVirtualForbiddenReg(context, rewrittenMemReg, originalSrcReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, rewrittenMemReg);
            insertMoveRegReg(context, instRef, rewrittenMemReg, requiredReg, MicroOpBits::B64);
        }

        insertMoveRegReg(context, instRef, requiredReg, originalSrcReg, MicroOpBits::B64);
        insertBinaryMemReg(context, instRef, rewrittenMemReg, memOffset, requiredReg, op, opBits);

        if (savedRequiredReg.isValid())
            insertMoveRegReg(context, instRef, requiredReg, savedRequiredReg, MicroOpBits::B64);
        removeInstruction(context, instRef);
    }

    void applyRewriteAmcMemRegOperandToFixedReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpBinaryAmcMemReg);
        SWC_ASSERT(issue.operandIndex == 2);

        const MicroReg requiredReg = issue.requiredReg;
        SWC_ASSERT(requiredReg.isValid());

        // The moves inserted below can grow the operand storage under `ops`:
        // every operand is copied first.
        MicroInstrOperand rewritten[8]   = {ops[0], ops[1], ops[2], ops[3], ops[4], ops[5], ops[6], ops[7]};
        MicroReg          rewrittenBase  = rewritten[0].reg;
        MicroReg          rewrittenIndex = rewritten[1].reg;
        const MicroReg    source         = rewritten[2].reg;
        const bool        sameBaseIndex  = rewritten[1].reg == rewritten[0].reg;
        addVirtualForbiddenRegIfNeeded(context, rewrittenBase, requiredReg);
        addVirtualForbiddenRegIfNeeded(context, rewrittenIndex, requiredReg);

        MicroReg savedRequiredReg = MicroReg::invalid();
        if (mustPreserveRegAfterInstruction(context, instRef, requiredReg))
        {
            savedRequiredReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, savedRequiredReg, requiredReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, savedRequiredReg);
            insertMoveRegReg(context, instRef, savedRequiredReg, requiredReg, MicroOpBits::B64);
        }

        if (rewrittenBase == requiredReg)
        {
            rewrittenBase = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, rewrittenBase, requiredReg);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, rewrittenBase);
            insertMoveRegReg(context, instRef, rewrittenBase, requiredReg, MicroOpBits::B64);
        }
        if (rewrittenIndex == requiredReg)
        {
            if (sameBaseIndex)
                rewrittenIndex = rewrittenBase;
            else
            {
                rewrittenIndex = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
                addVirtualForbiddenReg(context, rewrittenIndex, requiredReg);
                addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, rewrittenIndex);
                insertMoveRegReg(context, instRef, rewrittenIndex, requiredReg, MicroOpBits::B64);
            }
        }

        insertMoveRegReg(context, instRef, requiredReg, source, MicroOpBits::B64);
        rewritten[0].reg = rewrittenBase;
        rewritten[1].reg = rewrittenIndex;
        rewritten[2].reg = requiredReg;
        context.instructions->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::OpBinaryAmcMemReg, rewritten);

        if (savedRequiredReg.isValid())
            insertMoveRegReg(context, instRef, requiredReg, savedRequiredReg, MicroOpBits::B64);
        removeInstruction(context, instRef);
    }

    void applyRewriteTernaryOperandToFixedReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::CompareExchangeRegMemReg);
        SWC_ASSERT(issue.operandIndex == 0);

        // The instruction and its operand block may move when the rewrite
        // inserts instructions, so everything it needs is read first.
        const MicroInstrOpcode  opcode         = inst.op;
        const MicroReg          originalReg0   = ops[0].reg;
        const MicroReg          originalReg1   = ops[1].reg;
        const MicroReg          originalReg2   = ops[2].reg;
        const MicroOpBits       opBits         = ops[3].opBits;
        const MicroInstrOperand tail3          = ops[3];
        const MicroInstrOperand tail4          = ops[4];
        const MicroReg          requiredReg    = issue.requiredReg;
        const bool              shouldPreserve = requiredReg != originalReg0 && mustPreserveRegAfterInstruction(context, instRef, requiredReg);
        SWC_ASSERT(requiredReg.isValid());

        addVirtualForbiddenRegIfNeeded(context, originalReg1, requiredReg);
        addVirtualForbiddenRegIfNeeded(context, originalReg2, requiredReg);

        MicroReg savedRequiredReg = MicroReg::invalid();
        if (shouldPreserve)
        {
            savedRequiredReg = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
            addVirtualForbiddenReg(context, savedRequiredReg, requiredReg);
            addVirtualForbiddenReg(context, savedRequiredReg, originalReg0);
            addVirtualForbiddenReg(context, savedRequiredReg, originalReg1);
            addVirtualForbiddenReg(context, savedRequiredReg, originalReg2);
            addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, savedRequiredReg);
            insertMoveRegReg(context, instRef, savedRequiredReg, requiredReg, MicroOpBits::B64);
        }

        MicroReg rewrittenReg1 = originalReg1;
        MicroReg rewrittenReg2 = originalReg2;

        if (originalReg0 != requiredReg)
        {
            if (originalReg1 == requiredReg)
            {
                rewrittenReg1 = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
                addVirtualForbiddenReg(context, rewrittenReg1, requiredReg);
                addVirtualForbiddenReg(context, rewrittenReg1, originalReg0);
                addVirtualForbiddenReg(context, rewrittenReg1, originalReg1);
                addVirtualForbiddenReg(context, rewrittenReg1, originalReg2);
                addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, rewrittenReg1);
                insertMoveRegReg(context, instRef, rewrittenReg1, requiredReg, MicroOpBits::B64);
            }

            if (originalReg2 == requiredReg)
            {
                if (originalReg1 == requiredReg)
                {
                    rewrittenReg2 = rewrittenReg1;
                }
                else
                {
                    rewrittenReg2 = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
                    addVirtualForbiddenReg(context, rewrittenReg2, requiredReg);
                    addVirtualForbiddenReg(context, rewrittenReg2, originalReg0);
                    addVirtualForbiddenReg(context, rewrittenReg2, originalReg1);
                    addVirtualForbiddenReg(context, rewrittenReg2, originalReg2);
                    addLiveConcreteForbiddenRegsAfterInstruction(context, instRef, rewrittenReg2);
                    insertMoveRegReg(context, instRef, rewrittenReg2, requiredReg, MicroOpBits::B64);
                }
            }

            insertMoveRegReg(context, instRef, requiredReg, originalReg0, MicroOpBits::B64);
        }

        insertThreeRegisterForm(context, instRef, opcode, tail3, tail4, requiredReg, rewrittenReg1, rewrittenReg2);
        if (originalReg0 != requiredReg)
            insertMoveRegReg(context, instRef, originalReg0, requiredReg, opBits);

        if (savedRequiredReg.isValid())
            insertMoveRegReg(context, instRef, requiredReg, savedRequiredReg, MicroOpBits::B64);
        removeInstruction(context, instRef);
    }

    void applyRewriteRegRegOperandAwayFromFixedReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpBinaryRegReg);
        SWC_ASSERT(issue.operandIndex <= 1);

        const MicroReg    originalDstReg = ops[0].reg;
        const MicroReg    originalSrcReg = ops[1].reg;
        const MicroOpBits opBits         = ops[2].opBits;
        const MicroOp     op             = ops[3].microOp;
        const MicroReg    forbiddenReg   = issue.forbiddenReg;
        const MicroReg    scratchReg     = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
        SWC_ASSERT(forbiddenReg.isValid());
        SWC_ASSERT(scratchReg.isValid());
        addVirtualForbiddenReg(context, scratchReg, forbiddenReg);
        addVirtualForbiddenReg(context, scratchReg, originalDstReg);
        addVirtualForbiddenReg(context, scratchReg, originalSrcReg);

        const MicroReg movedReg = (issue.operandIndex == 0) ? originalDstReg : originalSrcReg;
        insertMoveRegReg(context, instRef, scratchReg, movedReg, MicroOpBits::B64);

        MicroReg rewrittenDstReg                                      = originalDstReg;
        MicroReg rewrittenSrcReg                                      = originalSrcReg;
        (issue.operandIndex == 0 ? rewrittenDstReg : rewrittenSrcReg) = scratchReg;

        SWC_ASSERT((issue.operandIndex == 0 ? rewrittenDstReg : rewrittenSrcReg) != forbiddenReg);
        insertBinaryRegReg(context, instRef, rewrittenDstReg, rewrittenSrcReg, op, opBits);
        if (rewrittenDstReg != originalDstReg)
            insertMoveRegReg(context, instRef, originalDstReg, rewrittenDstReg, opBits);

        removeInstruction(context, instRef);
    }

    void applyRewriteTernaryOperandAwayFromFixedReg(const MicroPassContext& context, MicroInstrRef instRef, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint32_t& nextVirtualIntRegIndex)
    {
        SWC_ASSERT(ops);
        SWC_ASSERT(inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::CompareExchangeRegMemReg);
        SWC_ASSERT(issue.operandIndex <= 2);

        // The instruction and its operand block may move when the rewrite
        // inserts instructions, so everything it needs is read first.
        const MicroInstrOpcode  opcode       = inst.op;
        const MicroReg          originalReg0 = ops[0].reg;
        const MicroReg          originalReg1 = ops[1].reg;
        const MicroReg          originalReg2 = ops[2].reg;
        const MicroOpBits       opBits       = ops[3].opBits;
        const MicroInstrOperand tail3        = ops[3];
        const MicroInstrOperand tail4        = ops[4];
        const MicroReg          forbiddenReg = issue.forbiddenReg;
        const MicroReg          scratchReg   = allocateVirtualIntReg(context, nextVirtualIntRegIndex);
        SWC_ASSERT(forbiddenReg.isValid());
        SWC_ASSERT(scratchReg.isValid());
        addVirtualForbiddenReg(context, scratchReg, forbiddenReg);
        addVirtualForbiddenReg(context, scratchReg, originalReg0);
        addVirtualForbiddenReg(context, scratchReg, originalReg1);
        addVirtualForbiddenReg(context, scratchReg, originalReg2);

        const MicroReg movedReg = issue.operandIndex == 0 ? originalReg0 : issue.operandIndex == 1 ? originalReg1
                                                                                                   : originalReg2;
        insertMoveRegReg(context, instRef, scratchReg, movedReg, MicroOpBits::B64);

        MicroReg rewrittenReg0 = originalReg0;
        MicroReg rewrittenReg1 = originalReg1;
        MicroReg rewrittenReg2 = originalReg2;
        if (issue.operandIndex == 0)
            rewrittenReg0 = scratchReg;
        else if (issue.operandIndex == 1)
            rewrittenReg1 = scratchReg;
        else
            rewrittenReg2 = scratchReg;

        insertThreeRegisterForm(context, instRef, opcode, tail3, tail4, rewrittenReg0, rewrittenReg1, rewrittenReg2);
        if (rewrittenReg0 != originalReg0)
            insertMoveRegReg(context, instRef, originalReg0, rewrittenReg0, opBits);

        removeInstruction(context, instRef);
    }

    void applyLegalizeIssue(const MicroPassContext& context, const Encoder& encoder, MicroInstrRef instRef, const MicroInstr& inst, MicroInstrOperand* ops, const MicroConformanceIssue& issue, uint64_t stackScratchBaseOffset, uint32_t& nextVirtualIntRegIndex, uint32_t& nextVirtualFloatRegIndex)
    {
        // Encoder reports one issue at a time; apply one targeted rewrite/fix.
        switch (issue.kind)
        {
            case MicroConformanceIssueKind::ClampImmediate:
                applyClampImmediate(inst, ops, issue);
                return;
            case MicroConformanceIssueKind::NormalizeOpBits:
                applyNormalizeOpBits(inst, ops, issue);
                return;
            case MicroConformanceIssueKind::SplitLoadMemImm64:
                applySplitLoadMemImm64(context, instRef, inst, ops);
                return;
            case MicroConformanceIssueKind::SplitLoadAmcMemImm64:
                applySplitLoadAmcMemImm64(context, instRef, inst, ops);
                return;
            case MicroConformanceIssueKind::RewriteLoadAddrAmcScale:
                applyRewriteLoadAddrAmcScale(context, instRef, inst, ops, nextVirtualIntRegIndex);
                return;
            case MicroConformanceIssueKind::RewriteLoadFloatRegImm:
                applyRewriteLoadFloatRegImm(context, encoder, instRef, inst, ops, stackScratchBaseOffset, nextVirtualIntRegIndex);
                return;
            case MicroConformanceIssueKind::RewriteRegImmToRegReg:
                applyRewriteRegImmToRegReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                return;
            case MicroConformanceIssueKind::RewriteMemRegToRegReg:
                applyRewriteMemRegToRegReg(context, instRef, inst, ops, nextVirtualIntRegIndex, nextVirtualFloatRegIndex);
                return;
            case MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg:
                if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
                    applyRewriteRegRegOperandToFixedReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                else if (inst.op == MicroInstrOpcode::OpBinaryRegMem)
                    applyRewriteRegMemOperandToFixedReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                else if (inst.op == MicroInstrOpcode::OpBinaryMemReg)
                    applyRewriteMemRegOperandToFixedReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                else if (inst.op == MicroInstrOpcode::OpBinaryAmcMemReg)
                    applyRewriteAmcMemRegOperandToFixedReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                else if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::CompareExchangeRegMemReg)
                    applyRewriteTernaryOperandToFixedReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                else
                    SWC_UNREACHABLE();
                return;
            case MicroConformanceIssueKind::RewriteRegRegOperandAwayFromFixedReg:
                if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
                    applyRewriteRegRegOperandAwayFromFixedReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                else if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::CompareExchangeRegMemReg)
                    applyRewriteTernaryOperandAwayFromFixedReg(context, instRef, inst, ops, issue, nextVirtualIntRegIndex);
                else
                    SWC_UNREACHABLE();
                return;
            default:
                SWC_UNREACHABLE();
        }
    }
}

Result MicroLegalizePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.encoder);
    SWC_ASSERT(context.builder);
    SWC_ASSERT(context.instructions);
    SWC_ASSERT(context.operands);
    const auto& encoder                  = *(context.encoder);
    uint64_t    stackScratchFrameSize    = 0;
    uint32_t    nextVirtualIntRegIndex   = 0;
    uint32_t    nextVirtualFloatRegIndex = 0;
    bool        virtualRegIndicesReady   = false;

    if (stackScratchFrameSize)
    {
        stackScratchFrameSize = Math::alignUpU64(stackScratchFrameSize, LEGALIZE_STACK_ALIGN);
        insertScratchFrame(context, encoder, stackScratchFrameSize);
    }

    // Iterate once over instructions, but keep fixing a given instruction
    // until the encoder reports it conformant.
    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt;)
    {
        const MicroInstrRef instRef = it.current;
        ++it;

        const MicroInstr* instPtr = context.instructions->ptr(instRef);
        if (!instPtr)
            continue;
        const MicroInstr&  inst = *instPtr;
        MicroInstrOperand* ops  = inst.ops(*context.operands);

        MicroConformanceIssue issue;
        if (!encoder.queryConformanceIssue(issue, inst, ops))
            continue;

        // Discover both register files before the first mutation, so later
        // issues keep the same names even when high virtuals occur in the suffix.
        if (!virtualRegIndicesReady)
        {
            MicroPassHelpers::computeNextVirtualRegIndices(context, nextVirtualIntRegIndex, nextVirtualFloatRegIndex);
            virtualRegIndicesReady = true;
        }

        for (;;)
        {
            context.passChanged                   = true;
            const uint64_t stackScratchBaseOffset = computeStackScratchBaseOffset(context, encoder, instRef, stackScratchFrameSize);
            applyLegalizeIssue(context, encoder, instRef, inst, ops, issue, stackScratchBaseOffset, nextVirtualIntRegIndex, nextVirtualFloatRegIndex);

            const MicroInstr* currentInst = context.instructions->ptr(instRef);
            if (!currentInst)
                break;

            const MicroInstrOperand* currentOps = currentInst->ops(*context.operands);
            if (!encoder.queryConformanceIssue(issue, *currentInst, currentOps))
                break;
        }
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();

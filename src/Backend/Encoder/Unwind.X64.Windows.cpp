#include "pch.h"
#include "Backend/Encoder/Unwind.X64.Windows.h"
#include "Backend/Micro/MicroInstr.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr std::array<uint8_t, 16> K_UNWIND_REG_FROM_INT_REG_INDEX = {
        0,
        3,
        1,
        2,
        4,
        5,
        6,
        7,
        8,
        9,
        10,
        11,
        12,
        13,
        14,
        15,
    };

    constexpr uint8_t K_UWOP_PUSH_NONVOL = 0;
    constexpr uint8_t K_UWOP_ALLOC_LARGE = 1;
    constexpr uint8_t K_UWOP_ALLOC_SMALL = 2;
    constexpr uint8_t K_UWOP_SET_FPREG   = 3;
    constexpr uint8_t K_UWOP_SAVE_XMM128 = 8;

    bool isX64NonVolatileReg(const uint8_t reg)
    {
        switch (reg)
        {
            case 3:
            case 5:
            case 6:
            case 7:
            case 12:
            case 13:
            case 14:
            case 15:
                return true;
            default:
                return false;
        }
    }

    bool tryMapUnwindReg(uint8_t& outReg, const MicroReg reg)
    {
        outReg = 0;
        if (!reg.isInt() || reg.isVirtual())
            return false;

        const size_t regIndex = reg.index();
        if (regIndex >= K_UNWIND_REG_FROM_INT_REG_INDEX.size())
            return false;

        outReg = K_UNWIND_REG_FROM_INT_REG_INDEX[regIndex];
        return true;
    }

    uint16_t packUnwindCodeSlot(const uint8_t codeOffset, const uint8_t unwindOp, const uint8_t opInfo)
    {
        const uint8_t  opByte = static_cast<uint8_t>(((opInfo & 0x0F) << 4) | (unwindOp & 0x0F));
        const uint16_t value  = static_cast<uint16_t>(static_cast<uint16_t>(codeOffset) | (static_cast<uint16_t>(opByte) << 8));
        return value;
    }
}

void X64UnwindWindows::buildInfo(ByteArray& outUnwindInfo, const uint32_t codeSize) const
{
    SWC_ASSERT(codeSize > unwindBeginOffset_);

    SWC_UNUSED(codeSize);
    outUnwindInfo.clear();

    // Windows unwinds a function with no nonvolatile-register or stack-pointer changes as a leaf:
    // it simulates a return directly, so publishing an empty UNWIND_INFO and a RUNTIME_FUNCTION
    // record only wastes .xdata/.pdata space.
    if (unwindOps_.empty())
        return;

    // Count the final slots before allocating the output. This replaces the
    // temporary slot vector and its subsequent copy with one output buffer.
    uint32_t unwindSlotCount = static_cast<uint32_t>(unwindOps_.size());
    for (const UnwindOp& op : unwindOps_)
    {
        if (op.kind == UnwindOpKind::SaveXmm128)
            ++unwindSlotCount;
        else if (op.kind == UnwindOpKind::AllocateStack)
        {
            if (op.stackSize >= 8 && op.stackSize <= 128 && (op.stackSize % 8) == 0)
                continue;
            unwindSlotCount += (op.stackSize % 8) == 0 && op.stackSize / 8 <= std::numeric_limits<uint16_t>::max() ? 1 : 2;
        }
    }
    const uint32_t unwindSlotCountAligned = (unwindSlotCount + 1u) & ~1u;
    outUnwindInfo.resize(4 + unwindSlotCountAligned * sizeof(uint16_t));
    auto* outBytes = reinterpret_cast<uint8_t*>(outUnwindInfo.data());
    outBytes[0]    = 1;
    outBytes[1]    = unwindPrologSize_;
    outBytes[2]    = static_cast<uint8_t>(unwindSlotCount);
    outBytes[3]    = unwindHasFrameRegister_ ? static_cast<uint8_t>(((unwindFrameOffsetInSlots_ & 0x0F) << 4) | (unwindFrameRegister_ & 0x0F)) : 0;

    uint8_t*   cursor   = outBytes + 4;
    const auto emitSlot = [&](const uint16_t value) {
        *cursor++ = static_cast<uint8_t>(value & 0xFF);
        *cursor++ = static_cast<uint8_t>((value >> 8) & 0xFF);
    };
    // Encoding records one operation per instruction in increasing address order.
    for (auto it = unwindOps_.rbegin(); it != unwindOps_.rend(); ++it)
    {
        const UnwindOp& op = *it;
        switch (op.kind)
        {
            case UnwindOpKind::PushNonVol:
                emitSlot(packUnwindCodeSlot(op.codeOffset, K_UWOP_PUSH_NONVOL, op.reg));
                break;

            case UnwindOpKind::AllocateStack:
            {
                if (op.stackSize >= 8 && op.stackSize <= 128 && (op.stackSize % 8) == 0)
                {
                    const uint8_t opInfo = static_cast<uint8_t>(op.stackSize / 8 - 1);
                    emitSlot(packUnwindCodeSlot(op.codeOffset, K_UWOP_ALLOC_SMALL, opInfo));
                    break;
                }

                if ((op.stackSize % 8) == 0 && op.stackSize / 8 <= std::numeric_limits<uint16_t>::max())
                {
                    emitSlot(packUnwindCodeSlot(op.codeOffset, K_UWOP_ALLOC_LARGE, 0));
                    emitSlot(static_cast<uint16_t>(op.stackSize / 8));
                    break;
                }

                emitSlot(packUnwindCodeSlot(op.codeOffset, K_UWOP_ALLOC_LARGE, 1));
                emitSlot(static_cast<uint16_t>(op.stackSize & 0xFFFF));
                emitSlot(static_cast<uint16_t>((op.stackSize >> 16) & 0xFFFF));
                break;
            }

            case UnwindOpKind::SetFramePointer:
                emitSlot(packUnwindCodeSlot(op.codeOffset, K_UWOP_SET_FPREG, 0));
                break;

            case UnwindOpKind::SaveXmm128:
                emitSlot(packUnwindCodeSlot(op.codeOffset, K_UWOP_SAVE_XMM128, op.reg));
                emitSlot(static_cast<uint16_t>(op.stackSize / 16));
                break;

            default:
                SWC_UNREACHABLE();
        }
    }

    // resize value-initialized the optional alignment slot to zero.
    SWC_ASSERT(cursor == outBytes + 4 + unwindSlotCount * sizeof(uint16_t));
}

void X64UnwindWindows::beginRange(const uint32_t offset)
{
    SWC_ASSERT(unwindOps_.empty() && unwindBeginOffset_ == 0);
    unwindBeginOffset_  = offset;
    unwindPrologClosed_ = false;
}

void X64UnwindWindows::onInstructionEncoded(const MicroInstr& inst, const MicroInstrOperand* ops, const uint32_t codeStartOffset, const uint32_t codeEndOffset)
{
    if (codeEndOffset <= codeStartOffset)
        return;

    if (unwindPrologClosed_)
        return;

    SWC_ASSERT(codeStartOffset >= unwindBeginOffset_);
    const uint32_t endInRange = codeEndOffset - unwindBeginOffset_;
    if (!canTrackInstruction(endInRange))
        return;

    SWC_ASSERT(unwindOps_.empty() || codeStartOffset - unwindBeginOffset_ >= unwindOps_.back().codeOffset);
    bool didTrack = false;
    switch (inst.op)
    {
        case MicroInstrOpcode::Push:
            didTrack = tryTrackPush(ops, endInRange);
            break;

        case MicroInstrOpcode::LoadRegReg:
        case MicroInstrOpcode::LoadAddrRegMem:
            didTrack = tryTrackSetFramePointer(inst, ops, endInRange);
            break;

        case MicroInstrOpcode::OpBinaryRegImm:
            didTrack = tryTrackAllocateStack(ops, endInRange);
            break;

        case MicroInstrOpcode::LoadMemReg:
            didTrack = tryTrackSaveXmm128(ops, endInRange);
            break;

        default:
            didTrack = false;
            break;
    }

    if (didTrack)
    {
        unwindPrologSize_ = static_cast<uint8_t>(endInRange);
        return;
    }

    closeProlog();
}

bool X64UnwindWindows::tryTrackPush(const MicroInstrOperand* ops, const uint32_t codeEndOffset)
{
    if (!ops)
        return false;
    if (unwindHasStackAllocation_)
        return false;

    uint8_t reg = 0;
    if (!tryMapUnwindReg(reg, ops[0].reg))
        return false;
    if (!isX64NonVolatileReg(reg))
        return false;
    const uint16_t regMask = static_cast<uint16_t>(1u << reg);
    if (unwindPushedRegMask_ & regMask)
        return false;

    UnwindOp op;
    op.kind       = UnwindOpKind::PushNonVol;
    op.codeOffset = static_cast<uint8_t>(codeEndOffset);
    op.reg        = reg;
    unwindOps_.push_back(op);
    unwindPushedRegMask_ |= regMask;
    return true;
}

bool X64UnwindWindows::tryTrackSaveXmm128(const MicroInstrOperand* ops, const uint32_t codeEndOffset)
{
    // A prologue save of a nonvolatile xmm register: `movaps [rsp + off], xmmN`
    // after the fixed allocation, so the recorded offset is final-rsp-relative
    // as UWOP_SAVE_XMM128 requires.
    if (!ops)
        return false;
    if (!unwindHasStackAllocation_)
        return false;
    if (!ops[0].reg.isInt() || ops[0].reg.index() != 4)
        return false;
    if (!ops[1].reg.isFloat())
        return false;
    const uint32_t xmmIndex = ops[1].reg.index();
    if (xmmIndex < 6 || xmmIndex > 15)
        return false;
    if (ops[2].opBits != MicroOpBits::B128)
        return false;
    const uint64_t offset = ops[3].valueU64;
    if ((offset % 16) != 0 || offset / 16 > std::numeric_limits<uint16_t>::max())
        return false;

    UnwindOp op;
    op.kind       = UnwindOpKind::SaveXmm128;
    op.codeOffset = static_cast<uint8_t>(codeEndOffset);
    op.reg        = static_cast<uint8_t>(xmmIndex);
    op.stackSize  = static_cast<uint32_t>(offset);
    unwindOps_.push_back(op);
    return true;
}

bool X64UnwindWindows::tryTrackAllocateStack(const MicroInstrOperand* ops, const uint32_t codeEndOffset)
{
    if (!ops)
        return false;
    if (unwindHasStackAllocation_)
        return false;

    if (ops[0].reg != MicroReg::intReg(4))
        return false;
    if (ops[1].opBits != MicroOpBits::B64)
        return false;
    if (ops[2].microOp != MicroOp::Subtract)
        return false;
    if (!ops[3].valueU64 || ops[3].valueU64 > std::numeric_limits<uint32_t>::max())
        return false;

    UnwindOp op;
    op.kind       = UnwindOpKind::AllocateStack;
    op.codeOffset = static_cast<uint8_t>(codeEndOffset);
    op.stackSize  = static_cast<uint32_t>(ops[3].valueU64);
    unwindOps_.push_back(op);
    unwindHasStackAllocation_ = true;
    return true;
}

bool X64UnwindWindows::tryTrackSetFramePointer(const MicroInstr& inst, const MicroInstrOperand* ops, const uint32_t codeEndOffset)
{
    if (!ops)
        return false;
    if (unwindHasFrameRegister_)
        return false;
    // Only the register the calling convention dedicates to the frame may be
    // recorded here. A prologue holds more than one copy of the stack pointer:
    // a function without a frame pointer still takes a local stack base into a
    // callee-saved register, and it then moves that register wherever the
    // frame's layout wants it. Recording that one tells the unwinder to derive
    // the stack pointer from a register the body has since changed, so it
    // computes the wrong frame, fails to walk out, and an exception raised
    // underneath finds no handler at all - which took the compiler down with
    // exit 666 on every safety guard that fired under the JIT.
    if (!abiFrameRegister_.isValid())
        return false;

    MicroReg frameReg;
    uint64_t frameOffset = 0;
    if (inst.op == MicroInstrOpcode::LoadRegReg)
    {
        if (ops[2].opBits != MicroOpBits::B64)
            return false;
        if (ops[1].reg != MicroReg::intReg(4))
            return false;

        frameReg = ops[0].reg;
    }
    else if (inst.op == MicroInstrOpcode::LoadAddrRegMem)
    {
        if (ops[2].opBits != MicroOpBits::B64)
            return false;
        if (ops[1].reg != MicroReg::intReg(4))
            return false;
        if (ops[3].valueU64 > 240 || (ops[3].valueU64 % 16) != 0)
            return false;

        frameReg    = ops[0].reg;
        frameOffset = ops[3].valueU64;
    }
    else
    {
        return false;
    }

    if (frameReg != abiFrameRegister_)
        return false;

    uint8_t reg = 0;
    if (!tryMapUnwindReg(reg, frameReg))
        return false;
    if (!isX64NonVolatileReg(reg))
        return false;

    unwindHasFrameRegister_   = true;
    unwindFrameRegister_      = reg;
    unwindFrameOffsetInSlots_ = static_cast<uint8_t>(frameOffset / 16);
    UnwindOp op;
    op.kind       = UnwindOpKind::SetFramePointer;
    op.codeOffset = static_cast<uint8_t>(codeEndOffset);
    unwindOps_.push_back(op);
    return true;
}

void X64UnwindWindows::closeProlog()
{
    unwindPrologClosed_ = true;
}

bool X64UnwindWindows::canTrackInstruction(const uint32_t codeEndOffset)
{
    if (codeEndOffset <= std::numeric_limits<uint8_t>::max())
        return true;

    closeProlog();
    return false;
}

SWC_END_NAMESPACE();

#include "pch.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"

SWC_BEGIN_NAMESPACE();

MicroOpBits MicroInstr::packedOperandBits(const MicroInstrOperand* operands) const
{
    const MicroInstrDef& definition = info(op);
    MicroOpBits          bits       = definition.flags.has(MicroInstrFlagsE::Fixed128BitOperands) ? MicroOpBits::B128 : MicroOpBits::Zero;
    for (uint32_t remaining = definition.opBitsMask; remaining; remaining &= remaining - 1)
    {
        const auto index = std::countr_zero(remaining);
        SWC_ASSERT(index < numOperands);
        if (operands[index].opBits >= MicroOpBits::B128)
            bits = std::max(bits, operands[index].opBits);
    }
    return bits;
}

MicroOpBits MicroInstr::packedFloatInputBits(const MicroInstrOperand* operands) const
{
    if (op == MicroInstrOpcode::VecUnaryRegReg)
    {
        const MicroOp operation = operands[info(op).microOpIndex].microOp;
        if (operation == MicroOp::VecBroadcast32)
            return MicroOpBits::B32;
        if (operation == MicroOp::VecBroadcast64)
            return MicroOpBits::B64;
    }
    if (packedOperandBits(operands) == MicroOpBits::B256)
        return MicroOpBits::B256;

    switch (op)
    {
        case MicroInstrOpcode::OpBinaryRegReg:
        case MicroInstrOpcode::OpBinaryRegRegReg:
        {
            const MicroOp operation = operands[info(op).microOpIndex].microOp;
            // Every low-half interleave consumes eight bytes from each input,
            // regardless of the element width; only its result needs 16 bytes.
            if (operation >= MicroOp::VecUnpackLo8 && operation <= MicroOp::VecUnpackLo64)
                return MicroOpBits::B64;
            break;
        }
        case MicroInstrOpcode::VecShuffleRegRegImm:
            // The high bit of each two-bit selector chooses an upper dword.
            if (!(operands[3].valueU64 & 0xAA))
                return MicroOpBits::B64;
            break;
        default:
            break;
    }
    return MicroOpBits::B128;
}

void MicroInstrUseDef::addUse(MicroReg reg)
{
    if (reg.isValid() && !reg.isNoBase())
        uses.push_back(reg);
}

void MicroInstrUseDef::addDef(MicroReg reg)
{
    if (reg.isValid() && !reg.isNoBase())
        defs.push_back(reg);
}

void MicroInstrUseDef::addUseDef(MicroReg reg)
{
    if (reg.isValid() && !reg.isNoBase())
    {
        uses.push_back(reg);
        defs.push_back(reg);
    }
}

namespace
{
    void collectRegUseDefFromModes(MicroInstrUseDef& info, const MicroInstrOperand* ops, const std::array<MicroInstrRegMode, 4>& modes)
    {
        for (size_t i = 0; i < modes.size(); ++i)
        {
            switch (modes[i])
            {
                case MicroInstrRegMode::None:
                    break;
                case MicroInstrRegMode::Use:
                    info.addUse(ops[i].reg);
                    break;
                case MicroInstrRegMode::Def:
                    info.addDef(ops[i].reg);
                    break;
                case MicroInstrRegMode::UseDef:
                    info.addUseDef(ops[i].reg);
                    break;
            }
        }
    }

    uint8_t resolveCallArgMask(const MicroInstr& inst, const MicroInstrOperand* ops, const uint8_t maskOperandIndex)
    {
        if (!ops || inst.numOperands <= maskOperandIndex)
            return CallConv::K_CALL_ARG_MASK_ALL;

        return static_cast<uint8_t>(ops[maskOperandIndex].valueU32);
    }

    void addMaskedCallArgRegs(MicroInstrUseDef& useDef, const CallConv& callConv, const uint8_t mask)
    {
        const MicroRegSpan regs = callConv.intArgRegs;
        SWC_ASSERT(std::ranges::all_of(regs, &MicroReg::isInt));
        if (mask == CallConv::K_CALL_ARG_MASK_ALL)
        {
            const size_t count = std::min<size_t>(regs.size(), callConv.numArgRegisterSlots());
            useDef.uses.append(regs.data(), count);
            return;
        }

        const auto maskableCount = std::min<size_t>(regs.size(), 8);
        for (size_t i = 0; i < maskableCount; ++i)
        {
            if (mask & static_cast<uint8_t>(1u << i))
                useDef.uses.push_back(regs[i]);
        }
    }

    CallFloatArgs callFloatArgsFromOperands(const MicroInstr& inst, const MicroInstrDef& opcodeInfo, const MicroInstrOperand* ops)
    {
        // Both callers establish that this is a call instruction.
        const uint32_t index = opcodeInfo.callConvIndex + 2;
        CallFloatArgs  result(CallConv::K_CALL_ARG_MASK_ALL);
        if (inst.numOperands > index)
            result.widths = static_cast<uint16_t>(ops[index].valueU32);
        return result;
    }

    // Direct calls carry their clobbers after the float argument widths; any other call has none.
    uint32_t callClobbersOperandIndex(const MicroInstrDef& opcodeInfo)
    {
        return opcodeInfo.callConvIndex + 3;
    }

    uint64_t callClobbersFromOperands(const MicroInstr& inst, const MicroInstrDef& opcodeInfo, const MicroInstrOperand* ops)
    {
        const uint32_t index = callClobbersOperandIndex(opcodeInfo);
        return inst.numOperands > index ? ops[index].valueU64 : MicroInstr::K_CALL_CLOBBERS_ALL;
    }

    void addClobberedRegs(MicroInstrUseDef& useDef, const MicroRegSpan transientRegs, const uint64_t clobbers)
    {
        if (clobbers == MicroInstr::K_CALL_CLOBBERS_ALL)
        {
            useDef.defs.append(transientRegs.data(), transientRegs.size());
            return;
        }

        for (const MicroReg reg : transientRegs)
        {
            const uint32_t bit = MicroPassHelpers::MicroPhysLiveness::bitOf(reg);
            SWC_ASSERT(bit < MicroPassHelpers::MicroPhysLiveness::K_INVALID_BIT);
            if (clobbers & (1ull << bit))
                useDef.defs.push_back(reg);
        }
    }
}

MicroInstrUseDef MicroInstr::collectUseDef(const MicroOperandStorage& operands, const Encoder* encoder) const
{
    MicroInstrUseDef useDef;
    collectUseDef(useDef, operands, encoder);
    return useDef;
}

CallFloatArgs MicroInstr::callFloatArgs(const MicroOperandStorage& operands) const
{
    const MicroInstrDef& opcodeInfo = info(op);
    SWC_ASSERT(opcodeInfo.flags.has(MicroInstrFlagsE::IsCallInstruction));
    return callFloatArgsFromOperands(*this, opcodeInfo, ops(operands));
}

uint64_t MicroInstr::callClobbers(const MicroOperandStorage& operands) const
{
    const MicroInstrDef& opcodeInfo = info(op);
    SWC_ASSERT(opcodeInfo.flags.has(MicroInstrFlagsE::IsCallInstruction));
    return callClobbersFromOperands(*this, opcodeInfo, ops(operands));
}

void MicroInstr::setCallClobbers(MicroOperandStorage& operands, const uint64_t clobbers) const
{
    const MicroInstrDef& opcodeInfo = info(op);
    SWC_ASSERT(opcodeInfo.flags.has(MicroInstrFlagsE::IsCallInstruction));
    SWC_ASSERT(numOperands > callClobbersOperandIndex(opcodeInfo));
    ops(operands)[callClobbersOperandIndex(opcodeInfo)].valueU64 = clobbers;
}

void MicroInstr::collectUseDef(MicroInstrUseDef& useDef, const MicroOperandStorage& operands, const Encoder* encoder) const
{
    const MicroInstrDef&     opcodeInfo = info(op);
    const MicroInstrOperand* ops        = this->ops(operands);

    useDef.uses.clear();
    useDef.defs.clear();
    useDef.isCall   = false;
    useDef.callConv = CallConvKind::Swag;
    if (opcodeInfo.flags.has(MicroInstrFlagsE::IsCallInstruction))
    {
        useDef.isCall   = true;
        useDef.callConv = ops[opcodeInfo.callConvIndex].callConv;

        // Call instructions consume ABI argument registers implicitly. Keep them live so
        // register allocation and later rewrites cannot reuse them before the call.
        const CallConv& callConv = CallConv::get(useDef.callConv);
        // Every call stores its integer and float masks immediately after the convention.
        addMaskedCallArgRegs(useDef, callConv, resolveCallArgMask(*this, ops, opcodeInfo.callConvIndex + 1));
        const CallFloatArgs floatArgs = callFloatArgsFromOperands(*this, opcodeInfo, ops);
        SWC_ASSERT(std::ranges::all_of(callConv.floatArgRegs, &MicroReg::isFloat));
        for (uint32_t index = 0; index < std::min<size_t>(callConv.floatArgRegs.size(), 8); ++index)
        {
            if (floatArgs.widths & (3u << (index * 2)))
                useDef.uses.push_back(callConv.floatArgRegs[index]);
        }
        // System V variadic calls consume AL even though RAX is not an ordinary
        // argument lane. Keep its setup live through DCE and register allocation.
        if (callConv.isSystemVAMD64)
        {
            const uint32_t floatArgsIndex = opcodeInfo.callConvIndex + 2;
            if (numOperands <= floatArgsIndex || !(ops[floatArgsIndex].valueU32 & K_CALL_FIXED_SYSTEM_V_PROTOTYPE))
                useDef.addUse(callConv.intReturn);
        }

        // ABI tables contain physical registers, so no operand-sentinel filtering is needed.
        SWC_ASSERT(std::ranges::all_of(callConv.intTransientRegs, &MicroReg::isInt));
        SWC_ASSERT(std::ranges::all_of(callConv.floatTransientRegs, &MicroReg::isFloat));
        const uint64_t clobbers = callClobbersFromOperands(*this, opcodeInfo, ops);
        // The full ABI clobber set contains both register banks.
        if (clobbers == MicroInstr::K_CALL_CLOBBERS_ALL)
            useDef.defs.reserve(callConv.intTransientRegs.size() + callConv.floatTransientRegs.size());
        addClobberedRegs(useDef, callConv.intTransientRegs, clobbers);
        addClobberedRegs(useDef, callConv.floatTransientRegs, clobbers);
    }

    if (ops)
    {
        const auto modes = opcodeInfo.resolvedRegModes(ops);
        collectRegUseDefFromModes(useDef, ops, modes);
    }

    if (encoder && opcodeInfo.flags.has(MicroInstrFlagsE::EncoderRegUseDef))
        encoder->updateRegUseDef(*this, ops, useDef);
}

SWC_END_NAMESPACE();

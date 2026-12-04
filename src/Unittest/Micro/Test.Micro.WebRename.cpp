#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/Passes/Pass.WebRename.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result renameWebs(MicroBuilder& builder, X64Encoder& encoder)
    {
        MicroSsaState    ssa;
        MicroPassContext context;
        context.builder      = &builder;
        context.instructions = &builder.instructions();
        context.operands     = &builder.operands();
        context.encoder      = &encoder;
        context.ssaState     = &ssa;
        MicroWebRenamePass pass;
        return pass.run(context);
    }
}

SWC_TEST_BEGIN(WebRename_EmptyStreamIsUnchanged)
{
    MicroBuilder builder(ctx);
    X64Encoder   encoder(ctx);
    SWC_RESULT(renameWebs(builder, encoder));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(WebRename_SplitsOnlyStoredValuesHiddenByRegisterReuse)
{
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        const MicroReg sp       = encoder.stackPointerReg();
        const MicroReg value    = MicroReg::virtualFloatReg(1);
        const MicroReg readback = MicroReg::virtualFloatReg(2);
        builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x80, value, MicroOpBits::B64);
        builder.emitLoadRegMem(value, sp, 0x48, MicroOpBits::B64);
        const auto secondDefinition = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(sp, 0x88, value, MicroOpBits::B64);
        const auto secondStore = builder.instructions().lastInstructionRef();
        if (variant != 1)
            builder.emitLoadRegMem(readback, sp, 0x80, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadMemReg(sp, 0xA0, value, MicroOpBits::B128);
        if (variant == 3)
            builder.addVirtualRegForbiddenPhysReg(value, MicroReg::floatReg(0));
        builder.emitRet();
        SWC_RESULT(renameWebs(builder, encoder));
        const auto renamed = builder.instructions().ptr(secondDefinition)->ops(builder.operands())[0].reg;
        const auto stored  = builder.instructions().ptr(secondStore)->ops(builder.operands())[1].reg;
        if (renamed != stored || (renamed != value) != (variant == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(WebRename_PreservesLiveJoinsAndDestructiveUpdates)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    const MicroReg sp          = encoder.stackPointerReg();
    const MicroReg value       = MicroReg::virtualFloatReg(1);
    const MicroReg readback    = MicroReg::virtualFloatReg(2);
    const auto     alternative = builder.createLabel();
    const auto     join        = builder.createLabel();
    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, alternative);
    builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
    const auto firstDefinition = builder.instructions().lastInstructionRef();
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
    builder.placeLabel(alternative);
    builder.emitLoadRegMem(value, sp, 0x48, MicroOpBits::B64);
    const auto secondDefinition = builder.instructions().lastInstructionRef();
    builder.placeLabel(join);
    builder.emitOpBinaryRegReg(value, value, MicroOp::FloatMultiply, MicroOpBits::B64);
    const auto update = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(sp, 0x80, value, MicroOpBits::B64);
    builder.emitLoadRegMem(value, sp, 0x50, MicroOpBits::B64);
    const auto independent = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(readback, sp, 0x80, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(renameWebs(builder, encoder));
    const auto  first    = builder.instructions().ptr(firstDefinition)->ops(builder.operands())[0].reg;
    const auto  second   = builder.instructions().ptr(secondDefinition)->ops(builder.operands())[0].reg;
    const auto* updated  = builder.instructions().ptr(update)->ops(builder.operands());
    const auto  separate = builder.instructions().ptr(independent)->ops(builder.operands())[0].reg;
    if (first != second || updated[0].reg != first || updated[1].reg != first || separate == first)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(WebRename_DistinguishesStoredLocationsByBase)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    const MicroReg baseA    = MicroReg::virtualIntReg(1);
    const MicroReg baseB    = MicroReg::virtualIntReg(2);
    const MicroReg value    = MicroReg::virtualFloatReg(1);
    const MicroReg readback = MicroReg::virtualFloatReg(2);
    builder.emitLoadRegMem(value, baseA, 0x40, MicroOpBits::B64);
    const auto firstDefinition = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(baseA, 0x80, value, MicroOpBits::B64);
    builder.emitLoadRegMem(value, baseA, 0x48, MicroOpBits::B64);
    builder.emitLoadRegMem(readback, baseB, 0x80, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(renameWebs(builder, encoder));
    if (builder.instructions().ptr(firstDefinition)->ops(builder.operands())[0].reg != value)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(WebRename_RepeatedDoubleLoadsKeepStableBits)
{
    for (uint32_t variant = 0; variant < 14; ++variant)
    {
        MicroBuilder                 builder(ctx);
        X64Encoder                   encoder(ctx);
        const MicroReg               base   = variant == 9 ? encoder.stackPointerReg() : MicroReg::virtualIntReg(1);
        const MicroReg               value  = MicroReg::virtualFloatReg(1);
        const MicroReg               output = MicroReg::virtualFloatReg(2);
        std::array<MicroInstrRef, 2> loads;
        if (variant == 5)
            builder.addVirtualRegForbiddenPhysReg(value, MicroReg::floatReg(0));
        if (variant == 11)
            builder.emitLoadRegReg(base, encoder.stackPointerReg(), MicroOpBits::B64);
        if (variant == 12)
            builder.emitLoadAddressRegMem(base, encoder.stackPointerReg(), 32, MicroOpBits::B64);
        if (variant == 13)
        {
            const auto address = MicroReg::virtualIntReg(2);
            builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, encoder.stackPointerReg(), MicroReg::intReg(1), 8, 16, MicroOpBits::B64);
            builder.emitLoadRegReg(base, address, MicroOpBits::B64);
        }
        for (uint32_t index = 0; index < 2; ++index)
        {
            if (index && variant == 1)
                builder.emitLoadMemImm(base, 0, ApInt(0, 64), MicroOpBits::B64);
            if (index && variant == 2)
                builder.placeLabel(builder.createLabel());
            if (index && variant == 6)
                builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
            if (index && variant == 10)
                builder.emitLoadVolatileRegMem(output, base, 0, MicroOpBits::B64);
            if (index && variant == 7)
                builder.emitLoadVolatileRegMem(value, base, 0x40, MicroOpBits::B64);
            else
                builder.emitLoadRegMem(value, base, variant == 3 ? 0x40 + index * 8 : 0x40, MicroOpBits::B64);
            loads[index] = builder.instructions().lastInstructionRef();
            if (variant == 8)
                builder.emitOpBinaryRegRegReg(output, value, value, MicroOp::FloatMultiply, MicroOpBits::B64);
            else
                builder.emitOpBinaryRegReg(value, value, MicroOp::FloatMultiply, MicroOpBits::B64);
        }
        if (variant == 4)
            builder.emitLoadMemReg(base, 0x80, value, MicroOpBits::B128);
        builder.emitRet();
        SWC_RESULT(renameWebs(builder, encoder));
        for (const auto load : loads)
        {
            const auto reg = builder.instructions().ptr(load)->ops(builder.operands())[0].reg;
            if (reg.isVirtualInt() != (variant == 0))
                return Result::Error;
            if (variant != 0)
                continue;
            const auto* copy = builder.instructions().ptr(builder.instructions().findNextInstructionRef(load));
            const auto* ops  = copy->ops(builder.operands());
            if (copy->op != MicroInstrOpcode::LoadRegReg || ops[0].reg != value || ops[1].reg != reg || ops[2].opBits != MicroOpBits::B64)
                return Result::Error;
        }
        const auto first = builder.instructions().ptr(loads[0])->ops(builder.operands())[0].reg;
        SWC_RESULT(renameWebs(builder, encoder));
        if (builder.instructions().ptr(loads[0])->ops(builder.operands())[0].reg != first)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(WebRename_PreservesInterleavedRepeatedLocations)
{
    MicroBuilder                      builder(ctx);
    X64Encoder                        encoder(ctx);
    const MicroReg                    base  = MicroReg::virtualIntReg(1);
    const MicroReg                    value = MicroReg::virtualFloatReg(1);
    std::array<MicroInstrRef, 4>      loads;
    constexpr std::array<uint64_t, 4> offsets{0x40, 0x48, 0x40, 0x48};
    for (size_t index = 0; index < offsets.size(); ++index)
    {
        builder.emitLoadRegMem(value, base, offsets[index], MicroOpBits::B64);
        loads[index] = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegReg(value, value, MicroOp::FloatMultiply, MicroOpBits::B64);
    }
    builder.emitRet();

    SWC_RESULT(renameWebs(builder, encoder));
    for (const MicroInstrRef load : loads)
    {
        const auto reg = builder.instructions().ptr(load)->ops(builder.operands())[0].reg;
        if (!reg.isVirtualInt())
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A location whose every load feeds a commutative update with another register keeps its float
// loads, which instruction combining reads as memory operands. One subtraction among the
// readers still needs the loaded value in a register, so the location keeps its integer bits.
SWC_TEST_BEGIN(WebRename_RepeatedLoadsFoldIntoCommutativeReaders)
{
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder                 builder(ctx);
        X64Encoder                   encoder(ctx);
        const MicroReg               base  = MicroReg::virtualIntReg(1);
        const MicroReg               other = MicroReg::virtualFloatReg(3);
        std::array<MicroInstrRef, 2> loads;
        builder.emitLoadRegMem(other, base, 0x10, MicroOpBits::B64);
        for (uint32_t index = 0; index < 2; ++index)
        {
            const MicroReg value = MicroReg::virtualFloatReg(1 + index);
            builder.emitLoadRegMem(value, base, 0x40, MicroOpBits::B64);
            loads[index]     = builder.instructions().lastInstructionRef();
            const MicroOp op = variant == 1 && index == 1 ? MicroOp::FloatSubtract : MicroOp::FloatMultiply;
            builder.emitOpBinaryRegReg(value, other, op, MicroOpBits::B64);
        }
        builder.emitRet();

        SWC_RESULT(renameWebs(builder, encoder));
        for (const MicroInstrRef load : loads)
        {
            const auto reg = builder.instructions().ptr(load)->ops(builder.operands())[0].reg;
            if (reg.isVirtualInt() != (variant == 1))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

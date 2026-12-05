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

// A repeated scalar double load stays a float load, whatever reads it: a reload from memory
// costs no more than carrying the bits through an integer register and copying them back.
SWC_TEST_BEGIN(WebRename_RepeatedDoubleLoadsStayFloatLoads)
{
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder                      builder(ctx);
        X64Encoder                        encoder(ctx);
        const MicroReg                    base  = MicroReg::virtualIntReg(1);
        const MicroReg                    other = MicroReg::virtualFloatReg(3);
        std::array<MicroInstrRef, 4>      loads;
        constexpr std::array<uint64_t, 4> offsets{0x40, 0x48, 0x40, 0x48};
        builder.emitLoadRegMem(other, base, 0x10, MicroOpBits::B64);
        for (size_t index = 0; index < loads.size(); ++index)
        {
            const MicroReg value = variant == 0 ? MicroReg::virtualFloatReg(1) : MicroReg::virtualFloatReg(4 + static_cast<uint32_t>(index));
            builder.emitLoadRegMem(value, base, offsets[index], MicroOpBits::B64);
            loads[index] = builder.instructions().lastInstructionRef();
            if (variant == 0)
                builder.emitOpBinaryRegReg(value, value, MicroOp::FloatMultiply, MicroOpBits::B64);
            else
                builder.emitOpBinaryRegReg(value, other, variant == 1 ? MicroOp::FloatSubtract : MicroOp::FloatMultiply, MicroOpBits::B64);
        }
        builder.emitRet();

        const uint32_t count = builder.instructions().count();
        SWC_RESULT(renameWebs(builder, encoder));
        if (builder.instructions().count() != count)
            return Result::Error;
        for (const MicroInstrRef load : loads)
        {
            const auto* inst = builder.instructions().ptr(load);
            if (inst->op != MicroInstrOpcode::LoadRegMem || !inst->ops(builder.operands())[0].reg.isVirtualFloat())
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

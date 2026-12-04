#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/Passes/Pass.StoreForwardSplit.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

SWC_TEST_BEGIN(StoreForwardSplit_EmptyStreamIsUnchanged)
{
    MicroBuilder             builder(ctx);
    X64Encoder               encoder(ctx);
    Runtime::BuildCfgBackend backendCfg{};
    backendCfg.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
    builder.setBackendBuildCfg(backendCfg);

    MicroPassContext passContext;
    passContext.builder      = &builder;
    passContext.instructions = &builder.instructions();
    passContext.operands     = &builder.operands();
    passContext.encoder      = &encoder;
    MicroStoreForwardSplitPass pass;
    SWC_RESULT(pass.run(passContext));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StoreForwardSplit_SplitsWideLoadsBehindNarrowStoresOfTheLoop)
{
    // A loop reads sixteen bytes at [object + 0x18]. Variants:
    //   0 - two 8-byte stores of the same trip write both halves: split.
    //   1 - one 16-byte store writes them: forwards whole, kept.
    //   2 - four 4-byte stores: a half still waits on two stores, kept.
    //   3 - an 8-byte store straddles the halves: kept.
    //   4 - the stores precede the loop: only the first trip waits, kept.
    //   5 - the stores write another object: kept.
    //   6 - a pointer steps 0x38 bytes per trip and the stores write the next element's
    //       halves: they meet on the following trip, split.
    //   7 - the same stepped pointer, stores to a field the load never reads: kept.
    for (uint32_t variant = 0; variant < 8; ++variant)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend backendCfg{};
        backendCfg.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        builder.setBackendBuildCfg(backendCfg);

        const MicroReg object  = MicroReg::virtualIntReg(1);
        const MicroReg other   = MicroReg::virtualIntReg(2);
        const MicroReg element = MicroReg::virtualIntReg(3);
        const MicroReg counter = MicroReg::virtualIntReg(4);
        const MicroReg low     = MicroReg::virtualFloatReg(1);
        const MicroReg high    = MicroReg::virtualFloatReg(2);
        const MicroReg wide    = MicroReg::virtualFloatReg(3);
        const auto     header  = builder.createLabel();
        const bool     stepped = variant == 6 || variant == 7;

        builder.emitLoadRegReg(object, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(element, object, MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(low, object, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(high, object, 8, MicroOpBits::B64);
        if (variant == 4)
        {
            builder.emitLoadMemReg(object, 0x18, low, MicroOpBits::B64);
            builder.emitLoadMemReg(object, 0x20, high, MicroOpBits::B64);
        }

        builder.placeLabel(header);
        switch (variant)
        {
            case 0:
                builder.emitLoadMemReg(object, 0x18, low, MicroOpBits::B64);
                builder.emitLoadMemReg(object, 0x20, high, MicroOpBits::B64);
                break;
            case 1:
                builder.emitStoreVecMemReg(object, 0x18, wide, MicroOpBits::B128);
                break;
            case 2:
                for (uint64_t offset = 0x18; offset < 0x28; offset += 4)
                    builder.emitLoadMemReg(object, offset, low, MicroOpBits::B32);
                break;
            case 3:
                builder.emitLoadMemReg(object, 0x1C, low, MicroOpBits::B64);
                break;
            case 5:
                builder.emitLoadMemReg(other, 0x18, low, MicroOpBits::B64);
                builder.emitLoadMemReg(other, 0x20, high, MicroOpBits::B64);
                break;
            case 6:
                builder.emitLoadMemReg(object, 0x18 + 0x38, low, MicroOpBits::B64);
                builder.emitLoadMemReg(object, 0x20 + 0x38, high, MicroOpBits::B64);
                break;
            case 7:
                builder.emitLoadMemReg(object, 0x30 + 0x38, low, MicroOpBits::B64);
                break;
            default:
                break;
        }
        builder.emitLoadVecRegMem(wide, stepped ? element : object, 0x18, MicroOpBits::B128);
        builder.emitStoreVecMemReg(stepped ? element : object, 0, wide, MicroOpBits::B128);
        // A second reader keeps the wide value: the load splits and joins its halves.
        builder.emitStoreVecMemReg(other, 0x40, wide, MicroOpBits::B128);
        if (stepped)
            builder.emitOpBinaryRegImm(element, ApInt(0x38, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(5, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        MicroPassContext passContext;
        passContext.taskContext  = &ctx;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.encoder      = &encoder;
        MicroStoreForwardSplitPass pass;
        SWC_RESULT(pass.run(passContext));

        const bool split = variant == 0 || variant == 6;
        if (split != passContext.passChanged ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != (split ? 0u : 1u))
            return Result::Error;
        if (!split)
            continue;

        // The two halves are read where the wide load was, and joined in its register.
        uint32_t halves = 0;
        bool     joined = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == (stepped ? element : object) && ops[2].opBits == MicroOpBits::B64)
                halves += ops[3].valueU64 == 0x18 || ops[3].valueU64 == 0x20;
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecUnpackLo64)
                joined = ops[0].reg == wide;
        }
        if (halves != 2 || !joined)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StoreForwardSplit_SplitsWideLoadsBehindIndexedStores)
{
    // A loop stores one element of an array at an index it does not know, as the
    // pair loop of an n-body step updates `vx[i]`, and a packed update then reads
    // sixteen bytes of that array. Variants:
    //   0 - 8-byte elements: whichever element is written fills a half, split.
    //   1 - 4-byte elements: a half may still wait on two stores, kept.
    //   2 - 8-byte elements four bytes off the halves: one straddles them, kept.
    //   3 - the load reads through the stack pointer, the store through a copy of
    //       it: one frame, split.
    //   4 - the store writes another object: kept.
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend backendCfg{};
        backendCfg.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        builder.setBackendBuildCfg(backendCfg);

        const MicroReg stackPointer = encoder.stackPointerReg();
        const MicroReg object       = MicroReg::virtualIntReg(1);
        const MicroReg other        = MicroReg::virtualIntReg(2);
        const MicroReg index        = MicroReg::virtualIntReg(3);
        const MicroReg counter      = MicroReg::virtualIntReg(4);
        const MicroReg value        = MicroReg::virtualFloatReg(1);
        const MicroReg wide         = MicroReg::virtualFloatReg(2);
        const auto     header       = builder.createLabel();
        const bool     frame        = variant == 3;
        const MicroReg loadBase     = frame ? stackPointer : object;

        if (frame)
            builder.emitLoadRegReg(object, stackPointer, MicroOpBits::B64);
        else
            builder.emitLoadRegReg(object, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(value, other, 0, MicroOpBits::B64);

        builder.placeLabel(header);
        builder.emitLoadRegMem(index, other, 8, MicroOpBits::B64);
        switch (variant)
        {
            case 1:
                builder.emitLoadAmcMemReg(object, index, 4, 0x18, MicroOpBits::B64, value, MicroOpBits::B32);
                break;
            case 2:
                builder.emitLoadAmcMemReg(object, index, 8, 0x1C, MicroOpBits::B64, value, MicroOpBits::B64);
                break;
            case 4:
                builder.emitLoadAmcMemReg(other, index, 8, 0x18, MicroOpBits::B64, value, MicroOpBits::B64);
                break;
            default:
                builder.emitLoadAmcMemReg(object, index, 8, 0x18, MicroOpBits::B64, value, MicroOpBits::B64);
                break;
        }
        builder.emitLoadVecRegMem(wide, loadBase, 0x18, MicroOpBits::B128);
        builder.emitStoreVecMemReg(other, 0x40, wide, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(5, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        MicroPassContext passContext;
        passContext.taskContext  = &ctx;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.encoder      = &encoder;
        MicroStoreForwardSplitPass pass;
        SWC_RESULT(pass.run(passContext));

        const bool split = variant == 0 || variant == 3;
        if (split != passContext.passChanged ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != (split ? 0u : 1u))
            return Result::Error;
        if (!split)
            continue;

        uint32_t halves = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == loadBase && ops[2].opBits == MicroOpBits::B64)
                halves += ops[3].valueU64 == 0x18 || ops[3].valueU64 == 0x20;
        }
        if (halves != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StoreForwardSplit_CopiesAggregateHalvesBehindNarrowStores)
{
    // Two 8-byte stores write a 16-byte aggregate that a plain wide load then
    // reads, as a struct returned by an inlined call is copied into a local.
    // Variants:
    //   0 - the wide value is only stored: copied as two halves, no wide access left.
    //   1 - the wide value is also read later: split and joined, the store kept wide.
    //   2 - no narrow store writes the source: kept.
    //   3 - a pointer and a constant write the halves, as a slice is built: copied as
    //       two halves held in integer registers, so both forward as integers.
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend backendCfg{};
        backendCfg.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        builder.setBackendBuildCfg(backendCfg);

        const MicroReg stackPointer = encoder.stackPointerReg();
        const MicroReg frame        = MicroReg::virtualIntReg(1);
        const MicroReg low          = MicroReg::virtualFloatReg(1);
        const MicroReg high         = MicroReg::virtualFloatReg(2);
        const MicroReg wide         = MicroReg::virtualFloatReg(3);
        const MicroReg wider        = MicroReg::virtualFloatReg(4);

        builder.emitLoadRegReg(frame, stackPointer, MicroOpBits::B64);
        builder.emitLoadRegMem(low, MicroReg::intReg(1), 0, MicroOpBits::B64);
        builder.emitLoadRegMem(high, MicroReg::intReg(1), 8, MicroOpBits::B64);
        if (variant == 3)
        {
            builder.emitLoadMemReg(frame, 0x20, MicroReg::intReg(1), MicroOpBits::B64);
            builder.emitLoadMemImm(frame, 0x28, ApInt(10, 64), MicroOpBits::B64);
        }
        else if (variant != 2)
        {
            builder.emitLoadMemReg(frame, 0x20, low, MicroOpBits::B64);
            builder.emitLoadMemReg(frame, 0x28, high, MicroOpBits::B64);
        }
        builder.emitLoadRegMem(wide, frame, 0x20, MicroOpBits::B128);
        builder.emitLoadMemReg(frame, 0x40, wide, MicroOpBits::B128);
        if (variant == 1)
            builder.emitOpBinaryRegRegReg(wider, wide, wide, MicroOp::VecAddF64, MicroOpBits::B128);
        builder.emitLoadRegMem(low, frame, 0x40, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(1), 0, low, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadMemReg(MicroReg::intReg(1), 0x10, wider, MicroOpBits::B128);
        builder.emitRet();

        MicroPassContext passContext;
        passContext.taskContext  = &ctx;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.encoder      = &encoder;
        MicroStoreForwardSplitPass pass;
        SWC_RESULT(pass.run(passContext));

        if ((variant != 2) != passContext.passChanged)
            return Result::Error;
        uint32_t wideLoads   = 0;
        uint32_t wideStores  = 0;
        uint32_t halfStores  = 0;
        uint32_t floatHalves = 0;
        bool     joined      = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops[2].opBits == MicroOpBits::B128)
                ++wideLoads;
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == frame && ops[2].opBits == MicroOpBits::B128)
                ++wideStores;
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == frame && ops[2].opBits == MicroOpBits::B64)
            {
                halfStores += ops[3].valueU64 == 0x40 || ops[3].valueU64 == 0x48;
                floatHalves += (ops[3].valueU64 == 0x40 || ops[3].valueU64 == 0x48) && !ops[1].reg.isAnyInt();
            }
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecUnpackLo64)
                joined = ops[0].reg == wide;
        }
        switch (variant)
        {
            case 0:
            case 3:
                if (wideLoads || wideStores || halfStores != 2 || joined || floatHalves != (variant == 0 ? 2u : 0u))
                    return Result::Error;
                break;
            case 1:
                if (wideLoads || wideStores != 1 || halfStores || !joined)
                    return Result::Error;
                break;
            default:
                if (wideLoads != 1 || wideStores != 1)
                    return Result::Error;
                break;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

#include "pch.h"
#include "Backend/Micro/MicroOptimizerStats.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/Passes/Pass.Legalize.h"
#include "Backend/Micro/Passes/Pass.PrologEpilog.h"
#include "Backend/Micro/Passes/Pass.RegisterAllocation.h"
#include "Backend/Micro/Passes/Pass.SlpVectorize.Internal.h"
#include "Backend/Micro/Passes/Pass.SlpVectorize.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runSlpPass(MicroBuilder& builder, MicroSsaState& ssa, X64Encoder& encoder, TaskContext* taskContext = nullptr)
    {
        Runtime::BuildCfgBackend backendCfg{};
        backendCfg.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        backendCfg.vectorize  = true;
        builder.setBackendBuildCfg(backendCfg);

        MicroPassContext passContext;
        passContext.taskContext  = taskContext;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.encoder      = &encoder;
        passContext.ssaState     = &ssa;
        MicroSlpVectorizePass pass;
        return pass.run(passContext);
    }
}

SWC_TEST_BEGIN(SlpVectorize_PacksZeroStoresWithoutConstantLoads)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint32_t chunks : {1u, 2u})
        {
            MicroBuilder   builder(ctx);
            X64Encoder     encoder(ctx);
            MicroSsaState  ssa;
            const MicroReg sp    = encoder.stackPointerReg();
            const uint32_t bytes = getNumBytes(bits);
            for (uint32_t offset = 0; offset < chunks * 16; offset += bytes)
                builder.emitLoadMemImm(sp, 0x40 + offset, ApInt(0, getNumBits(bits)), bits);
            builder.emitRet();
            SWC_RESULT(runSlpPass(builder, ssa, encoder, &ctx));
            uint32_t clears = 0;
            uint32_t stores = 0;
            MicroReg zero   = MicroReg::invalid();
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::ClearReg)
                {
                    if (!ops[0].reg.isVirtualFloat() || ops[1].opBits != MicroOpBits::B128)
                        return Result::Error;
                    zero = ops[0].reg;
                    ++clears;
                }
                if (inst.op == MicroInstrOpcode::StoreVecMemReg)
                {
                    if (ops[0].reg != sp || ops[1].reg != zero || ops[2].opBits != MicroOpBits::B128 || ops[3].valueU64 != 0x40 + stores * 16)
                        return Result::Error;
                    ++stores;
                }
            }
            if (clears != 1 || stores != chunks || !builder.codeRelocations().empty() ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_ProfilesDepthRejectionsAndFailedTreeWork)
{
    for (const uint32_t maxDepth : {1u, 8u})
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimLevel                           = Runtime::BuildCfgBackendOptimLevel::O2;
        config.vectorize                            = true;
        config.optimizer.vectorization.maxTreeDepth = maxDepth;
        builder.setBackendBuildCfg(config);
        const auto sp = encoder.stackPointerReg();
        for (uint32_t lane = 0; lane < 2; ++lane)
        {
            const auto value = MicroReg::virtualFloatReg(lane + 1);
            builder.emitLoadRegMem(value, sp, 0x40 + lane * 8, MicroOpBits::B64);
            for (uint32_t stage = 0; stage < 4; ++stage)
                builder.emitOpBinaryRegReg(value, value, MicroOp::FloatSqrt, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, 0x80 + lane * 8, value, MicroOpBits::B64);
        }
        builder.emitRet();
        MicroSlpVectorizePass slp;
        MicroPassManager      manager;
        manager.addStartPass(slp);
        MicroOptimizerFunctionStats profile;
        MicroPassContext            passContext;
        passContext.optimizerStats = &profile;
        SWC_RESULT(builder.runPasses(manager, &encoder, passContext));
        const auto& pass  = profile.passes.front();
        const auto  depth = std::ranges::find(profile.budgets, "slp-tree-depth", &MicroOptimizerBudgetStats::name);
        if (depth == profile.budgets.end() || depth->minLimit != maxDepth || pass.treeCalls <= pass.seeds || !pass.seeds)
            return Result::Error;
        if ((maxDepth == 1) != (depth->stopped != 0) || (maxDepth == 1) != (pass.failedSeeds != 0))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != (maxDepth == 1 ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_ReusesExactTupleBeyondTreeDepth)
{
    MicroBuilder             builder(ctx);
    X64Encoder               encoder(ctx);
    Runtime::BuildCfgBackend config{};
    config.optimLevel                           = Runtime::BuildCfgBackendOptimLevel::O2;
    config.vectorize                            = true;
    config.optimizer.vectorization.maxTreeDepth = 1;
    builder.setBackendBuildCfg(config);

    // In x + sqrt(x), the left side builds the load tuple at depth one. The
    // right side can use that same register at depth two without building it again.
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        const MicroReg root  = MicroReg::virtualFloatReg(lane + 5);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(root, value, MicroOp::FloatSqrt, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(value, root, MicroOp::FloatAdd, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, value, MicroOpBits::B32);
    }
    builder.emitRet();

    MicroSlpVectorizePass       slp;
    MicroPassManager            manager;
    MicroOptimizerFunctionStats profile;
    MicroPassContext            passContext;
    manager.addStartPass(slp);
    passContext.optimizerStats = &profile;
    SWC_RESULT(builder.runPasses(manager, &encoder, passContext));

    const auto& pass  = profile.passes.front();
    const auto  depth = std::ranges::find(profile.budgets, "slp-tree-depth", &MicroOptimizerBudgetStats::name);
    if (depth == profile.budgets.end() || depth->minLimit != 1 || depth->peakWork != 2 || depth->stopped ||
        pass.treeMemoHits != 1 || pass.failedSeeds)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1)
        return Result::Error;
}
SWC_TEST_END()

namespace
{
    void emitSqrtGroup(MicroBuilder& builder, MicroReg root, uint32_t outputOffset, uint32_t depth, uint32_t firstRegister)
    {
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value = MicroReg::virtualFloatReg(firstRegister + lane);
            builder.emitLoadRegMem(value, root, 0x40 + lane * 4, MicroOpBits::B32);
            for (uint32_t stage = 0; stage < depth; ++stage)
                builder.emitOpBinaryRegReg(value, value, MicroOp::FloatSqrt, MicroOpBits::B32);
            builder.emitLoadMemReg(root, outputOffset + lane * 4, value, MicroOpBits::B32);
        }
    }
}

SWC_TEST_BEGIN(SlpVectorize_PlanBudgetCountsUnwindAndStore)
{
    for (const uint32_t cap : {5u, 6u})
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimLevel                                  = Runtime::BuildCfgBackendOptimLevel::O2;
        config.vectorize                                   = true;
        config.optimizer.vectorization.maxPlanInstructions = cap;
        builder.setBackendBuildCfg(config);
        emitSqrtGroup(builder, encoder.stackPointerReg(), 0x80, 4, 1);
        builder.emitRet();

        MicroSlpVectorizePass       slp;
        MicroPassManager            manager;
        MicroOptimizerFunctionStats profile;
        MicroPassContext            passContext;
        manager.addStartPass(slp);
        passContext.optimizerStats = &profile;
        SWC_RESULT(builder.runPasses(manager, &encoder, passContext));

        const auto budget = std::ranges::find(profile.budgets, "slp-plan-instructions", &MicroOptimizerBudgetStats::name);
        if (budget == profile.budgets.end() || budget->minLimit != cap || budget->peakWork != 6 || budget->stopped != (cap == 5))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != (cap == 6 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PlanBudgetRollbackKeepsOtherSeeds)
{
    MicroBuilder             builder(ctx);
    X64Encoder               encoder(ctx);
    Runtime::BuildCfgBackend config{};
    config.optimLevel                                  = Runtime::BuildCfgBackendOptimLevel::O2;
    config.vectorize                                   = true;
    config.optimizer.vectorization.maxPlanInstructions = 6;
    builder.setBackendBuildCfg(config);

    // Keep the first group, reject the long middle chain, and reuse the first
    // group's input and first sqrt in the last group without reusing stale memo entries.
    const MicroReg sp = encoder.stackPointerReg();
    emitSqrtGroup(builder, sp, 0x80, 1, 1);
    emitSqrtGroup(builder, sp, 0xA0, 8, 5);
    emitSqrtGroup(builder, sp, 0xC0, 2, 9);
    builder.emitRet();

    MicroSlpVectorizePass       slp;
    MicroPassManager            manager;
    MicroOptimizerFunctionStats profile;
    MicroPassContext            passContext;
    manager.addStartPass(slp);
    passContext.optimizerStats = &profile;
    SWC_RESULT(builder.runPasses(manager, &encoder, passContext));

    const auto budget = std::ranges::find(profile.budgets, "slp-plan-instructions", &MicroOptimizerBudgetStats::name);
    if (budget == profile.budgets.end() || budget->stopped != 1 || budget->peakWork != 7)
        return Result::Error;
    if (profile.passes.front().failedSeeds != 1 || profile.passes.front().treeMemoHits < 2)
        return Result::Error;

    std::vector<uint64_t> stores;
    for (const MicroInstr& instruction : builder.instructions().view())
        if (instruction.op == MicroInstrOpcode::StoreVecMemReg)
            stores.push_back(instruction.ops(builder.operands())[3].valueU64);
    if (stores != std::vector<uint64_t>{0x80, 0xC0})
        return Result::Error;
}
SWC_TEST_END()

// Variant 6 puts an atomic exchange between the two stores: another thread may observe the
// first one before it, so the second never moves above it.
SWC_TEST_BEGIN(SlpVectorize_ZeroStoresKeepObservableBoundaries)
{
    for (uint32_t variant = 0; variant < 7; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp       = encoder.stackPointerReg();
        const MicroReg observed = MicroReg::virtualIntReg(1);
        builder.emitLoadMemImm(sp, 0x40, ApInt(variant == 5 ? 7 : 0, 64), MicroOpBits::B64);
        if (variant == 2)
        {
            builder.emitLoadRegMem(observed, sp, 0x48, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, 0x80, observed, MicroOpBits::B64);
        }
        if (variant == 3)
            builder.placeLabel(builder.createLabel());
        if (variant == 4)
            builder.emitLoadVolatileRegMem(observed, sp, 0x48, MicroOpBits::B64);
        if (variant == 6)
        {
            builder.emitLoadRegImm(observed, ApInt(1, 64), MicroOpBits::B64);
            builder.emitOpBinaryMemReg(sp, 0x60, observed, MicroOp::Exchange, MicroOpBits::B64);
        }
        if (variant != 0)
            builder.emitLoadMemImm(sp, variant == 1 ? 0x50 : 0x48, ApInt(variant == 5 ? 7 : 0, 64), MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runSlpPass(builder, ssa, encoder, &ctx));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != (variant == 0 ? 1u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksDoubleArithmeticAndSqrt)
{
    for (const MicroOp operation : {MicroOp::FloatAdd, MicroOp::FloatSubtract, MicroOp::FloatMultiply, MicroOp::FloatDivide, MicroOp::FloatMin, MicroOp::FloatMax})
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp = encoder.stackPointerReg();
        for (uint32_t lane = 0; lane < 2; ++lane)
        {
            const MicroReg value = MicroReg::virtualFloatReg(lane * 2 + 1);
            const MicroReg root  = MicroReg::virtualFloatReg(lane * 2 + 2);
            builder.emitLoadRegMem(value, sp, 0x40 + lane * 8, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(root, value, MicroOp::FloatSqrt, MicroOpBits::B64);
            builder.emitOpBinaryRegMem(root, sp, 0x60 + lane * 8, operation, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, 0x80 + lane * 8, root, MicroOpBits::B64);
        }
        builder.emitRet();
        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        uint32_t sqrts      = 0;
        uint32_t arithmetic = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::VecUnaryRegReg && ops[3].microOp == MicroOp::VecSqrtF64)
                ++sqrts;
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg)
                ++arithmetic;
        }
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || sqrts != 1 || arithmetic != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_DoubleReversedLoadsShuffleWholeLanes)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 2; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + (1 - lane) * 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(value, value, MicroOp::FloatSqrt, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x80 + lane * 8, value, MicroOpBits::B64);
    }
    builder.emitRet();
    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t swaps = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::VecShuffleRegRegImm && ops[3].valueU64 == 0x4E)
            ++swaps;
    }
    return swaps == 1 && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_DoubleLiveReloadKeepsScalarStores)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 2; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(value, value, MicroOp::FloatSqrt, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x80 + lane * 8, value, MicroOpBits::B64);
    }
    const MicroReg observed = MicroReg::virtualFloatReg(3);
    builder.emitLoadRegMem(observed, sp, 0x88, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0xA0, observed, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_DoubleBroadcastRequiresLiveEntryValue)
{
    for (const bool overwrite : {false, true})
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp    = encoder.stackPointerReg();
        const MicroReg scale = MicroReg::virtualFloatReg(10);
        const MicroReg saved = MicroReg::virtualFloatReg(11);
        builder.emitLoadRegMem(scale, sp, 0x20, MicroOpBits::B64);
        builder.placeLabel(builder.createLabel());
        builder.emitLoadRegReg(saved, scale, MicroOpBits::B64);
        if (overwrite)
            builder.emitClearReg(scale, MicroOpBits::B64);
        for (uint32_t lane = 0; lane < 2; ++lane)
        {
            const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
            builder.emitLoadRegMem(value, sp, 0x40 + lane * 8, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(value, saved, MicroOp::FloatMultiply, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, 0x80 + lane * 8, value, MicroOpBits::B64);
        }
        builder.emitRet();
        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != (overwrite ? 0 : 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_RepeatedLoadReadsOnlyItsScalarWidth)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 5; ++variant)
        {
            MicroBuilder   builder(ctx);
            X64Encoder     encoder(ctx);
            MicroSsaState  ssa;
            const MicroReg sp     = encoder.stackPointerReg();
            const MicroReg factor = MicroReg::virtualFloatReg(10);
            const uint32_t bytes  = getNumBytes(bits);
            if (variant == 4)
                builder.emitLoadMemImm(sp, 0x20, ApInt(1, 8), MicroOpBits::B8);
            builder.emitLoadRegMem(factor, sp, 0x20, bits);
            if (variant && variant != 4)
            {
                const uint32_t offset = variant == 1 ? 0x20 : variant == 2 ? 0x20 + bytes
                                                                           : 0x20 + bytes - 1;
                builder.emitLoadMemImm(sp, offset, ApInt(1, 8), MicroOpBits::B8);
            }
            for (uint32_t lane = 0; lane < 16 / bytes; ++lane)
            {
                const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
                builder.emitLoadRegMem(value, sp, 0x40 + lane * bytes, bits);
                builder.emitOpBinaryRegReg(value, factor, MicroOp::FloatMultiply, bits);
                builder.emitLoadMemReg(sp, 0x80 + lane * bytes, value, bits);
            }
            builder.emitRet();
            SWC_RESULT(runSlpPass(builder, ssa, encoder));
            const bool vectorized = variant != 4;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != (vectorized ? 1 : 0))
                return Result::Error;
            uint32_t factorReads = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if ((inst.op == MicroInstrOpcode::LoadRegMem || inst.op == MicroInstrOpcode::LoadVecRegMem) && ops[1].reg == sp && ops[3].valueU64 == 0x20)
                {
                    if (ops[2].opBits != bits)
                        return Result::Error;
                    ++factorReads;
                }
            }
            if (factorReads != (vectorized ? 2 : 1))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_FullFloatCopiesPreserveScalarLanes)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp    = encoder.stackPointerReg();
        const uint32_t bytes = getNumBytes(bits);
        for (uint32_t lane = 0; lane < 16 / bytes; ++lane)
        {
            const MicroReg input = MicroReg::virtualFloatReg(lane + 1);
            const MicroReg value = MicroReg::virtualFloatReg(lane + 10);
            builder.emitLoadRegMem(input, sp, 0x40 + lane * bytes, bits);
            builder.emitLoadRegReg(value, input, MicroOpBits::B128);
            builder.emitOpBinaryRegReg(value, value, MicroOp::FloatSqrt, bits);
            builder.emitLoadMemReg(sp, 0x80 + lane * bytes, value, bits);
        }
        builder.emitRet();
        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PartialImmediateKeepsPreviousRegisterBits)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp    = encoder.stackPointerReg();
        const uint32_t bytes = getNumBytes(bits);
        for (uint32_t lane = 0; lane < 16 / bytes; ++lane)
        {
            const MicroReg integer = MicroReg::virtualIntReg(lane + 1);
            const MicroReg value   = MicroReg::virtualFloatReg(lane + 1);
            builder.emitLoadRegMem(integer, sp, 0x40 + lane * bytes, bits);
            builder.emitLoadRegImm(integer, ApInt(1, 8), MicroOpBits::B8);
            builder.emitLoadRegReg(value, integer, bits);
            builder.emitOpBinaryRegReg(value, value, MicroOp::FloatSqrt, bits);
            builder.emitLoadMemReg(sp, 0x80 + lane * bytes, value, bits);
        }
        builder.emitRet();
        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_UnpackableStores_DoesNotBuildSsa)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualIntReg(lane + 1);
        builder.emitLoadRegImm(value, ApInt(lane, 32), MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x40 + lane * 4, value, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    if (ssa.isValid() || !ssa.values().empty())
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksFloatMemoryArithmetic)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegMem(value, sp, 0x60 + lane * 4, MicroOp::FloatAdd, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, value, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t adds = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecAddF32)
            ++adds;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || adds != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksFloatMultiplyMemoryArithmetic)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegMem(value, sp, 0x60 + lane * 4, MicroOp::FloatMultiply, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, value, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t muls = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecMulF32)
            ++muls;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || muls != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksFloatDivideMemoryArithmetic)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegMem(value, sp, 0x60 + lane * 4, MicroOp::FloatDivide, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, value, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t divs = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecDivF32)
            ++divs;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || divs != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksFloatMinMemoryArithmetic)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegMem(value, sp, 0x60 + lane * 4, MicroOp::FloatMin, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, value, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t mins = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecMinF32)
            ++mins;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || mins != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksFloatSqrt)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualFloatReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(value, value, MicroOp::FloatSqrt, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, value, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t sqrts = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::VecUnaryRegReg && ops[3].microOp == MicroOp::VecSqrtF32)
            ++sqrts;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || sqrts != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksFloatTruncToS32)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg input  = MicroReg::virtualFloatReg(lane + 1);
        const MicroReg output = MicroReg::virtualIntReg(lane + 1);
        builder.emitLoadRegMem(input, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(output, input, MicroOp::ConvertFloatToInt, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, output, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t truncs = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::VecUnaryRegReg && ops[3].microOp == MicroOp::VecTruncF32ToS32)
            ++truncs;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || truncs != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PacksFloatAndWithScalarMask)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp   = encoder.stackPointerReg();
    const MicroReg mask = MicroReg::virtualFloatReg(20);
    builder.emitLoadRegImm(mask, ApInt(0x7FFFFFFF, 32), MicroOpBits::B32);
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg input  = MicroReg::virtualFloatReg(lane + 1);
        const MicroReg output = MicroReg::virtualFloatReg(lane + 5);
        builder.emitLoadRegMem(input, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitLoadRegReg(output, input, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(output, mask, MicroOp::FloatAnd, MicroOpBits::B32);
        builder.emitLoadMemReg(sp, 0x80 + lane * 4, output, MicroOpBits::B32);
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t splats = 0;
    uint32_t ands   = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::VecShuffleRegRegImm && ops[3].valueU64 == 0)
            ++splats;
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecAnd)
            ++ands;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 || splats != 1 || ands != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_SplatsSharedArithmeticImmediate)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t group = 0; group < 2; ++group)
    {
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value  = MicroReg::virtualIntReg(group * 4 + lane + 1);
            const uint64_t offset = group * 0x20 + lane * 4;
            builder.emitLoadRegMem(value, sp, 0x40 + offset, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(value, ApInt(5, 32), MicroOp::Add, MicroOpBits::B32);
            builder.emitLoadMemReg(sp, 0x80 + offset, value, MicroOpBits::B32);
        }
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t splats = 0;
    uint32_t adds   = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::VecShuffleRegRegImm && ops[3].valueU64 == 0)
            ++splats;
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecAdd32)
            ++adds;
    }
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 2 || splats != 1 || adds != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_ReadsRepeatedConstantFromItsOwnSixteenBytes)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t group = 0; group < 2; ++group)
    {
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value  = MicroReg::virtualIntReg(group * 4 + lane + 1);
            const uint64_t offset = group * 0x20 + lane * 4;
            builder.emitLoadRegMem(value, sp, 0x40 + offset, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(value, ApInt(0x80000005, 32), MicroOp::Add, MicroOpBits::B32);
            builder.emitLoadMemReg(sp, 0x80 + offset, value, MicroOpBits::B32);
        }
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder, &ctx));
    MicroInstrRef constantLoad = MicroInstrRef::invalid();
    uint32_t      adds         = 0;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        const auto* ops = it->ops(builder.operands());
        // No lane is staged through an integer register and shuffled.
        if (it->op == MicroInstrOpcode::VecShuffleRegRegImm || it->op == MicroInstrOpcode::LoadRegImm)
            return Result::Error;
        if (it->op == MicroInstrOpcode::LoadRegMem && ops[1].reg == MicroReg::instructionPointer())
        {
            if (constantLoad.isValid() || ops[2].opBits != MicroOpBits::B128)
                return Result::Error;
            constantLoad = it.current;
        }
        if (it->op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecAdd32)
            ++adds;
    }
    if (constantLoad.isInvalid() || adds != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 2)
        return Result::Error;

    // The relocation names an allocation of all sixteen bytes read.
    const auto& relocations = builder.codeRelocations();
    if (relocations.size() != 1)
        return Result::Error;
    const MicroRelocation& relocation = relocations.front();
    if (relocation.instructionRef != constantLoad || relocation.kind != MicroRelocation::Kind::ConstantAddress ||
        relocation.form != MicroRelocation::Form::Relative32 || relocation.constantCopySize != 16)
        return Result::Error;
    const auto*     stored = reinterpret_cast<const uint32_t*>(relocation.targetAddress);
    const std::span lanes{stored, 4};
    if (reinterpret_cast<uint64_t>(stored) % 16 != 0 || !std::ranges::all_of(lanes, [](const uint32_t lane) { return lane == 0x80000005; }))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_KeepsSeedOrderAcrossRejectedMiddleGroup)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    builder.emitClearReg(MicroReg::virtualFloatReg(100), MicroOpBits::B128);
    for (uint32_t group = 0; group < 3; ++group)
    {
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value = MicroReg::virtualIntReg(1 + group * 4 + lane);
            if (group == 1)
                builder.emitLoadRegImm(value, ApInt(lane + 1, 32), MicroOpBits::B32);
            else
            {
                builder.emitLoadRegMem(value, sp, 0x40 + group * 16 + lane * 4, MicroOpBits::B32);
                builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            }
            builder.emitLoadMemReg(sp, 0x100 + group * 16 + lane * 4, value, MicroOpBits::B32);
        }
    }
    builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    uint32_t packedStores = 0;
    uint32_t scalarStores = 0;
    uint32_t packedLoads  = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadVecRegMem)
        {
            if (packedLoads >= 2 || ops[3].valueU64 != 0x40 + packedLoads * 32 || ops[0].reg.index() <= 100)
                return Result::Error;
            ++packedLoads;
        }
        if (inst.op == MicroInstrOpcode::StoreVecMemReg)
        {
            if (packedStores >= 2 || ops[3].valueU64 != 0x100 + packedStores * 32)
                return Result::Error;
            ++packedStores;
        }
        if (inst.op == MicroInstrOpcode::LoadMemReg)
        {
            if (scalarStores >= 4 || ops[3].valueU64 != 0x110 + scalarStores * 4)
                return Result::Error;
            ++scalarStores;
        }
    }
    if (packedStores != 2 || packedLoads != 2 || scalarStores != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PermutationsKeepTheFirstMaterializedTuple)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    for (uint32_t lane = 0; lane < 4; ++lane)
    {
        const MicroReg value = MicroReg::virtualIntReg(lane + 1);
        builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
        builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
    }
    constexpr std::array<std::array<uint32_t, 4>, 3> permutations = {{{0, 1, 2, 3}, {1, 0, 3, 2}, {3, 2, 1, 0}}};
    for (uint32_t group = 0; group < permutations.size(); ++group)
    {
        for (uint32_t lane = 0; lane < 4; ++lane)
            builder.emitLoadMemReg(sp, 0x100 + group * 16 + lane * 4, MicroReg::virtualIntReg(permutations[group][lane] + 1), MicroOpBits::B32);
    }
    builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    std::array<MicroReg, 3>           storedRegs;
    std::array<MicroReg, 2>           shuffledRegs;
    uint32_t                          stores     = 0;
    uint32_t                          shuffles   = 0;
    MicroReg                          firstTuple = MicroReg::invalid();
    constexpr std::array<uint64_t, 2> controls   = {0xB1, 0x1B};
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::VecShuffleRegRegImm)
        {
            if (shuffles >= controls.size() || ops[3].valueU64 != controls[shuffles])
                return Result::Error;
            if (shuffles == 0)
                firstTuple = ops[1].reg;
            else if (ops[1].reg != firstTuple)
                return Result::Error;
            shuffledRegs[shuffles++] = ops[0].reg;
        }
        else if (inst.op == MicroInstrOpcode::StoreVecMemReg)
        {
            if (stores >= storedRegs.size() || ops[3].valueU64 != 0x100 + stores * 16)
                return Result::Error;
            storedRegs[stores++] = ops[1].reg;
        }
    }
    if (stores != 3 || shuffles != 2 || storedRegs[0] != firstTuple || storedRegs[1] != shuffledRegs[0] || storedRegs[2] != shuffledRegs[1])
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_PermutedLeafLoadsKeepCanonicalLaneOrder)
{
    for (const bool foldedRead : {false, true})
    {
        MicroBuilder                      builder(ctx);
        X64Encoder                        encoder(ctx);
        MicroSsaState                     ssa;
        const MicroReg                    sp    = encoder.stackPointerReg();
        constexpr std::array<uint32_t, 4> order = {2, 0, 3, 1};
        for (uint32_t lane = 0; lane < order.size(); ++lane)
        {
            const MicroReg value  = MicroReg::virtualIntReg(lane + 1);
            const uint64_t offset = 0x40 + order[lane] * 4;
            if (foldedRead)
            {
                builder.emitLoadRegMem(value, sp, 0x80 + lane * 4, MicroOpBits::B32);
                builder.emitOpBinaryRegMem(value, sp, offset, MicroOp::Add, MicroOpBits::B32);
            }
            else
            {
                builder.emitLoadRegMem(value, sp, offset, MicroOpBits::B32);
                builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            }
            builder.emitLoadMemReg(sp, 0x100 + lane * 4, value, MicroOpBits::B32);
        }
        builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        MicroReg permutedLoad = MicroReg::invalid();
        uint32_t loads        = 0;
        uint32_t shuffles     = 0;
        uint32_t stores       = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadVecRegMem)
            {
                const uint64_t expectedOffset = foldedRead && loads == 0 ? 0x80 : 0x40;
                if (loads >= (foldedRead ? 2u : 1u) || ops[1].reg != sp || ops[3].valueU64 != expectedOffset)
                    return Result::Error;
                if (expectedOffset == 0x40)
                    permutedLoad = ops[0].reg;
                ++loads;
            }
            else if (inst.op == MicroInstrOpcode::VecShuffleRegRegImm)
            {
                // Recreate lanes 2,0,3,1 from the canonical packed load.
                if (shuffles++ != 0 || !permutedLoad.isValid() || ops[1].reg != permutedLoad || ops[3].valueU64 != 0x72)
                    return Result::Error;
            }
            else if (inst.op == MicroInstrOpcode::StoreVecMemReg)
            {
                if (stores++ != 0 || ops[0].reg != sp || ops[3].valueU64 != 0x100)
                    return Result::Error;
            }
        }
        if (loads != (foldedRead ? 2u : 1u) || shuffles != 1 || stores != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_StackAndOneParameterAreTheRootLimit)
{
    for (const bool secondParameter : {false, true})
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp     = encoder.stackPointerReg();
        const MicroReg first  = MicroReg::virtualIntReg(100);
        const MicroReg second = MicroReg::virtualIntReg(101);
        builder.emitLoadRegReg(first, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(second, MicroReg::intReg(3), MicroOpBits::B64);
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value = MicroReg::virtualIntReg(lane + 1);
            builder.emitLoadRegMem(value, first, lane * 4, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            builder.emitLoadMemReg(sp, 0x60 + lane * 4, value, MicroOpBits::B32);
        }
        // This read does not feed the packed plan, but its root still counts.
        builder.emitLoadRegMem(MicroReg::virtualIntReg(99), secondParameter ? second : first, 0x80, MicroOpBits::B32);
        const auto extraRead = builder.instructions().lastInstructionRef();
        builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != (secondParameter ? 0u : 1u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != (secondParameter ? 4u : 0u))
            return Result::Error;
        const auto* extraInst = builder.instructions().ptr(extraRead);
        if (!extraInst || extraInst->op != MicroInstrOpcode::LoadRegMem ||
            extraInst->ops(builder.operands())[1].reg != (secondParameter ? second : first))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_SurvivingStoresRespectPackedLoadInsertion)
{
    // Preserve old leaves before an overlapping store; unrelated stores need no snapshot.
    for (uint32_t storeMode = 0; storeMode < 3; ++storeMode)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp = encoder.stackPointerReg();
        for (uint32_t lane = 0; lane < 4; ++lane)
            builder.emitLoadRegMem(MicroReg::virtualIntReg(lane + 1), sp, 0x40 + lane * 4, MicroOpBits::B32);

        MicroInstrRef survivingStore = MicroInstrRef::invalid();
        if (storeMode != 2)
        {
            builder.emitLoadMemImm(sp, storeMode == 0 ? 0x80 : 0x40, ApInt(7, 8), MicroOpBits::B8);
            survivingStore = builder.instructions().lastInstructionRef();
        }
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value = MicroReg::virtualIntReg(lane + 1);
            builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            builder.emitLoadMemReg(sp, 0x60 + lane * 4, value, MicroOpBits::B32);
        }
        if (storeMode == 2)
        {
            builder.emitLoadMemImm(sp, 0x40, ApInt(7, 8), MicroOpBits::B8);
            survivingStore = builder.instructions().lastInstructionRef();
        }
        builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        const bool vectorized = true;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != (vectorized ? 1u : 0u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != (vectorized ? 0u : 4u))
            return Result::Error;
        if (builder.instructions().ptr(survivingStore)->op != MicroInstrOpcode::LoadMemImm)
            return Result::Error;
        bool passedStore = false;
        for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        {
            if (it.current == survivingStore)
                passedStore = true;
            if (it->op == MicroInstrOpcode::LoadVecRegMem && storeMode == 1 && passedStore)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_RejectedBlockKeepsFollowingBlockVectorizable)
{
    // Reject a short store group, an unresolved read, and an unresolved write.
    for (uint32_t rejection = 0; rejection < 3; ++rejection)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp        = encoder.stackPointerReg();
        const MicroReg parameter = MicroReg::virtualIntReg(100);
        builder.emitLoadRegReg(parameter, MicroReg::intReg(2), MicroOpBits::B64);

        const uint32_t             laneCount = rejection == 0 ? 3 : 4;
        std::vector<MicroInstrRef> rejectedStores;
        for (uint32_t lane = 0; lane < laneCount; ++lane)
        {
            const MicroReg value = MicroReg::virtualIntReg(lane + 1);
            builder.emitLoadRegMem(value, parameter, 0x40 + lane * 4, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            builder.emitLoadMemReg(parameter, 0x60 + lane * 4, value, MicroOpBits::B32);
            rejectedStores.push_back(builder.instructions().lastInstructionRef());
        }
        if (rejection == 1)
            builder.emitLoadRegMem(MicroReg::virtualIntReg(99), MicroReg::intReg(10), 0, MicroOpBits::B32);
        else if (rejection == 2)
            builder.emitLoadMemReg(MicroReg::intReg(10), 0, MicroReg::virtualIntReg(1), MicroOpBits::B32);
        builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
        builder.placeLabel(builder.createLabel());

        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value = MicroReg::virtualIntReg(lane + 10);
            builder.emitLoadRegMem(value, sp, 0x40 + lane * 4, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            builder.emitLoadMemReg(sp, 0x60 + lane * 4, value, MicroOpBits::B32);
        }
        builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != laneCount + (rejection == 2 ? 1 : 0))
            return Result::Error;
        for (const MicroInstrRef storeRef : rejectedStores)
        {
            const MicroInstr* inst = builder.instructions().ptr(storeRef);
            if (!inst || inst->op != MicroInstrOpcode::LoadMemReg || inst->ops(builder.operands())[0].reg != parameter)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_UnmodeledMemoryAccessBlocksStorePacking)
{
    // An access between the first and second scalar stores may name the second
    // lane. Packing all four stores before it would change the observed value.
    for (uint32_t variant = 0; variant < 9; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg sp    = encoder.stackPointerReg();
        const MicroReg index = MicroReg::virtualIntReg(100);
        const MicroReg value = MicroReg::virtualIntReg(101);
        builder.emitLoadRegImm(index, ApInt(1, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(value, ApInt(5, 32), MicroOpBits::B32);

        MicroInstrRef secondLoadRef = MicroInstrRef::invalid();
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg source = MicroReg::virtualIntReg(lane + 1);
            builder.emitLoadRegMem(source, sp, 0x40 + lane * 4, MicroOpBits::B32);
            if (lane == 1)
                secondLoadRef = builder.instructions().lastInstructionRef();
            builder.emitOpBinaryRegImm(source, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            builder.emitLoadMemReg(sp, 0x60 + lane * 4, source, MicroOpBits::B32);
            if (lane == 0 && variant == 1)
                builder.emitOpBinaryRegAmcMem(value, sp, index, 4, 0x60, MicroOp::Xor, MicroOpBits::B32);
            if (lane == 0 && variant == 5)
                builder.emitCompareExchangeRegMemReg(value, sp, 0x64, source, MicroOpBits::B32);
            if (lane == 0 && variant == 6)
                builder.emitLoadVolatileRegMem(value, sp, 0x64, MicroOpBits::B32);
        }
        builder.emitLoadMemReg(sp, 0xA0, value, MicroOpBits::B32);
        builder.emitRet();

        if (variant >= 2 && variant <= 4)
        {
            MicroInstrOperand ops[8] = {};
            ops[0].reg               = sp;
            ops[1].reg               = index;
            ops[3].opBits            = MicroOpBits::B64;
            if (variant == 2)
            {
                ops[2].reg      = value;
                ops[4].opBits   = MicroOpBits::B32;
                ops[5].valueU64 = 4;
                ops[6].valueU64 = 0x60;
                ops[7].microOp  = MicroOp::Xor;
                builder.instructions().insertDerivedBefore(builder.operands(), secondLoadRef, MicroInstrOpcode::OpBinaryAmcMemReg, ops);
            }
            else if (variant == 3)
            {
                ops[2].opBits   = MicroOpBits::B32;
                ops[4].valueU64 = 4;
                ops[5].valueU64 = 0x60;
                ops[6].valueU64 = 1;
                ops[7].microOp  = MicroOp::Add;
                builder.instructions().insertDerivedBefore(builder.operands(), secondLoadRef, MicroInstrOpcode::OpBinaryAmcMemImm, ops);
            }
            else
            {
                ops[4].opBits   = MicroOpBits::B32;
                ops[5].valueU64 = 4;
                ops[6].valueU64 = 0x60;
                ops[7].microOp  = MicroOp::BitwiseNot;
                builder.instructions().insertDerivedBefore(builder.operands(), secondLoadRef, MicroInstrOpcode::OpUnaryAmcMem, ops);
            }
        }

        if (variant == 7 || variant == 8)
        {
            MicroInstrOperand ops[4] = {};
            ops[0].reg               = sp;
            if (variant == 7)
            {
                ops[1].reg      = value;
                ops[2].opBits   = MicroOpBits::B32;
                ops[3].valueU64 = 0x64;
                builder.instructions().insertDerivedBefore(builder.operands(), secondLoadRef, MicroInstrOpcode::TestMemReg, ops);
            }
            else
            {
                ops[1].opBits   = MicroOpBits::B32;
                ops[2].valueU64 = 0x64;
                ops[3].valueU64 = 1;
                builder.instructions().insertDerivedBefore(builder.operands(), secondLoadRef, MicroInstrOpcode::TestMemImm, ops);
            }
        }

        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        const uint32_t packedStores = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg);
        if (packedStores != (variant == 0 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_MultipleBlocks_PreservesSnapshotAndFreshRegisters)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    builder.emitClearReg(MicroReg::virtualFloatReg(100), MicroOpBits::B128);
    builder.placeLabel(builder.createLabel());
    for (uint32_t block = 0; block < 2; ++block)
    {
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value = MicroReg::virtualIntReg(1 + block * 4 + lane);
            builder.emitLoadRegMem(value, sp, 0x40 + block * 0x80 + lane * 4, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(value, ApInt(1, 8), MicroOp::ShiftLeft, MicroOpBits::B32);
            builder.emitLoadMemReg(sp, 0x60 + block * 0x80 + lane * 4, value, MicroOpBits::B32);
        }
        builder.emitClearReg(MicroReg::intReg(10), MicroOpBits::B64);
        builder.placeLabel(builder.createLabel());
    }
    builder.emitRet();

    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    if (!ssa.isValid())
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    std::unordered_set<uint32_t> vectorLoads;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op != MicroInstrOpcode::LoadVecRegMem)
            continue;
        const MicroReg reg     = it->ops(builder.operands())[0].reg;
        uint32_t       valueId = MicroSsaState::K_INVALID_VALUE;
        // Neither block's newly inserted values belong to the scalar snapshot.
        if (reg.index() <= 100 || !vectorLoads.insert(reg.packed).second || ssa.defValue(reg, it.current, valueId))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Indexed loads and stores of 32-bit lanes pack together. A load whose address wraps to
// 32 bits does not name the neighbouring element, and keeps the lanes apart.
SWC_TEST_BEGIN(SlpVectorize_IndexedLoadsPackDwordLanes)
{
    for (const bool wraps : {false, true})
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg base  = MicroReg::virtualIntReg(1);
        const MicroReg index = MicroReg::virtualIntReg(2);
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            const MicroReg value = MicroReg::virtualIntReg(10 + lane);
            builder.emitLoadAmcRegMem(value, MicroOpBits::B32, base, index, 4, lane * 4, wraps && lane == 2 ? MicroOpBits::B32 : MicroOpBits::B64);
            builder.emitOpBinaryRegImm(value, ApInt(5, 32), MicroOp::Add, MicroOpBits::B32);
            builder.emitLoadAmcMemReg(base, index, 4, lane * 4, MicroOpBits::B64, value, MicroOpBits::B32);
        }
        // The compare of the loop the lanes come from replaces the flags of the last sum.
        builder.emitCmpRegImm(index, ApInt(64, 64), MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        const uint32_t packed  = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg);
        const uint32_t scalars = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg);
        if (packed != (wraps ? 0u : 1u) || scalars != (wraps ? 4u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_IndexedReadModifyWriteProofs)
{
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        MicroSsaState  ssa;
        const MicroReg base  = MicroReg::virtualIntReg(1);
        const MicroReg index = MicroReg::virtualIntReg(2);
        const MicroReg mask  = MicroReg::virtualIntReg(3);
        const MicroReg other = MicroReg::virtualIntReg(4);
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(mask, MicroReg::intReg(8), MicroOpBits::B32);
        builder.emitLoadRegReg(other, MicroReg::intReg(9), MicroOpBits::B64);
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            // No emitter produces this read-modify-write form, so it is placed before an anchor
            // instruction that is then removed, which appends it through the public storage API.
            MicroInstrOperand ops[8] = {};
            ops[0].reg               = base;
            ops[1].reg               = index;
            ops[2].reg               = mask;
            ops[3].opBits            = MicroOpBits::B64;
            ops[4].opBits            = MicroOpBits::B32;
            ops[5].valueU64          = 4;
            ops[6].valueU64          = lane * 4;
            ops[7].microOp           = MicroOp::Xor;
            builder.emitRet();
            const MicroInstrRef anchor = builder.instructions().lastInstructionRef();
            builder.instructions().insertDerivedBefore(builder.operands(), anchor, MicroInstrOpcode::OpBinaryAmcMemReg, ops);
            builder.instructions().erase(anchor);
            if (variant == 1 && lane == 3)
                builder.emitSetCondReg(MicroReg::intReg(0), MicroCond::Equal);
            if (variant == 2 && lane == 1)
                builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            if (variant == 3 && lane == 1)
                builder.emitLoadMemReg(other, 0, mask, MicroOpBits::B32);
            if (variant == 4 && lane == 1)
                builder.emitLoadAmcMemImm(base, index, 4, 8, MicroOpBits::B64, ApInt(0xA7, 8), MicroOpBits::B8);
        }
        builder.emitRet();
        SWC_RESULT(runSlpPass(builder, ssa, encoder));
        SWC_ASSERT(Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) == (variant == 0 ? 1u : 0u));
        SWC_ASSERT(Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryAmcMemReg) == (variant == 0 ? 0u : 4u));
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_IndependentRootsRespectDependenciesAndObservations)
{
    for (uint32_t divide = 0; divide < 2; ++divide)
    {
        for (uint32_t variant = 0; variant < 12; ++variant)
        {
            MicroBuilder             builder(ctx);
            X64Encoder               encoder(ctx);
            Runtime::BuildCfgBackend config{};
            config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
            config.vectorize  = true;
            config.math.noNaN = variant != 4;
            config.math.noInf = true;
            builder.setBackendBuildCfg(config);
            const MicroReg sp           = encoder.stackPointerReg();
            const MicroReg firstInput   = MicroReg::virtualFloatReg(1);
            const MicroReg secondInput  = MicroReg::virtualFloatReg(2);
            const MicroReg firstResult  = MicroReg::virtualFloatReg(3);
            const MicroReg secondResult = MicroReg::virtualFloatReg(4);
            const MicroReg savedFrame   = MicroReg::virtualIntReg(1);
            if (variant >= 8)
                builder.emitLoadAddressRegMem(savedFrame, sp, 0, MicroOpBits::B64);
            builder.emitLoadRegMem(firstInput, sp, 0x40, MicroOpBits::B64);
            if (variant == 8 || variant == 11)
                builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
            if (variant == 11)
                builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
            if (variant == 7)
                builder.emitLoadRegMem(secondInput, variant >= 8 ? savedFrame : sp, 0x48, MicroOpBits::B64);
            if (divide)
                builder.emitOpBinaryRegRegReg(firstResult, firstInput, firstInput, MicroOp::FloatDivide, MicroOpBits::B64);
            else
                builder.emitOpBinaryRegReg(firstResult, firstInput, MicroOp::FloatSqrt, MicroOpBits::B64);
            if (variant == 9)
                builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
            if (variant >= 8)
                builder.emitLoadMemImm(sp, 0x58, ApInt(0, 64), MicroOpBits::B64);
            if (variant == 1)
                builder.emitLoadMemImm(sp, 0x48, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
            if (variant == 3)
                builder.emitStoreVecMemReg(sp, 0x90, firstResult, MicroOpBits::B128);
            if (variant == 5)
                builder.placeLabel(builder.createLabel());
            if (variant == 6)
                builder.emitLoadMemReg(MicroReg::intReg(11), 0, firstInput, MicroOpBits::B64);
            if (variant != 7)
                builder.emitLoadRegMem(secondInput, variant >= 8 ? savedFrame : sp, 0x48, MicroOpBits::B64);
            const MicroReg source = variant == 2 ? firstResult : secondInput;
            if (divide)
                builder.emitOpBinaryRegRegReg(secondResult, source, source, MicroOp::FloatDivide, MicroOpBits::B64);
            else
                builder.emitOpBinaryRegReg(secondResult, source, MicroOp::FloatSqrt, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, 0x80, firstResult, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, 0x88, secondResult, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, 0xA0, secondInput, MicroOpBits::B64);
            builder.emitRet();
            MicroPassContext context;
            context.taskContext  = &ctx;
            context.builder      = &builder;
            context.instructions = &builder.instructions();
            context.operands     = &builder.operands();
            context.encoder      = &encoder;
            const bool expected  = variant == 0 || variant == 7 || variant == 10 || variant == 11;
            if (SlpVectorize::packRoots(context) != expected)
                return Result::Error;
            uint32_t packed = 0;
            for (const auto& instruction : builder.instructions().view())
            {
                const auto* ops = instruction.ops(builder.operands());
                if ((instruction.op == MicroInstrOpcode::VecUnaryRegReg && ops[3].microOp == MicroOp::VecSqrtF64) ||
                    (instruction.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecDivF64))
                    ++packed;
            }
            if (packed != (expected ? 1u : 0u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_ConstantsStayAfterEntryFrameAllocation)
{
    MicroBuilder   builder(ctx);
    X64Encoder     encoder(ctx);
    MicroSsaState  ssa;
    const MicroReg sp = encoder.stackPointerReg();
    builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Subtract, MicroOpBits::B64);
    for (uint32_t lane = 0; lane < 4; ++lane)
        builder.emitLoadMemImm(sp, lane * 4, ApInt(0, 32), MicroOpBits::B32);
    builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runSlpPass(builder, ssa, encoder));
    const auto first = builder.instructions().view().begin();
    if (first->op != MicroInstrOpcode::OpBinaryRegImm || first->ops(builder.operands())[2].microOp != MicroOp::Subtract ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_ReusesPackedRootProductsOnlyForMatchingValues)
{
    for (uint32_t variant = 0; variant < 7; ++variant)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        config.vectorize  = true;
        config.math.noNaN = true;
        config.math.noInf = true;
        builder.setBackendBuildCfg(config);
        const MicroReg sp            = encoder.stackPointerReg();
        const MicroReg a             = MicroReg::virtualFloatReg(1);
        const MicroReg b             = MicroReg::virtualFloatReg(2);
        const MicroReg dt            = MicroReg::virtualFloatReg(3);
        const MicroReg inputs        = MicroReg::virtualFloatReg(4);
        const MicroReg roots         = MicroReg::virtualFloatReg(5);
        const MicroReg high          = MicroReg::virtualFloatReg(6);
        const MicroReg firstProduct  = MicroReg::virtualFloatReg(7);
        const MicroReg secondProduct = MicroReg::virtualFloatReg(8);
        const MicroReg firstResult   = MicroReg::virtualFloatReg(9);
        const MicroReg secondResult  = MicroReg::virtualFloatReg(10);
        builder.emitLoadRegMem(a, sp, 0x40, MicroOpBits::B64);
        builder.emitLoadRegMem(b, sp, 0x48, MicroOpBits::B64);
        builder.emitLoadRegMem(dt, sp, 0x50, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(inputs, variant == 5 ? b : a, variant == 5 ? a : b, MicroOp::VecUnpackLo64, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(roots, inputs, MicroOp::VecSqrtF64, MicroOpBits::B128);
        if (variant == 3)
            builder.emitLoadVecRegMem(inputs, sp, 0x60, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(firstProduct, a, roots, MicroOp::FloatMultiply, MicroOpBits::B64);
        if (variant == 4)
            builder.emitLoadMemReg(sp, 0x70, firstProduct, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(firstResult, variant == 6 ? firstProduct : dt, firstProduct, MicroOp::FloatDivide, MicroOpBits::B64);
        builder.emitOpBinaryRegRegImm(high, variant == 2 ? inputs : roots, ApInt(uint64_t{8}, 64), MicroOp::VecShiftRightBytes, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(secondProduct, variant == 1 ? a : b, high, MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(secondResult, dt, secondProduct, MicroOp::FloatDivide, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x80, firstResult, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x88, secondResult, MicroOpBits::B64);
        builder.emitRet();
        MicroPassContext context;
        context.taskContext  = &ctx;
        context.builder      = &builder;
        context.instructions = &builder.instructions();
        context.operands     = &builder.operands();
        context.encoder      = &encoder;
        if (!SlpVectorize::packRoots(context))
            return Result::Error;
        uint32_t products = 0;
        for (const auto& instruction : builder.instructions().view())
            if (instruction.op == MicroInstrOpcode::OpBinaryRegRegReg && instruction.ops(builder.operands())[4].microOp == MicroOp::VecMulF64)
                ++products;
        if (products != (variant == 0 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_FoldsOnlyMatchingWholeVectorLaneSubtracts)
{
    for (uint32_t variant = 0; variant < 20; ++variant)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        config.vectorize  = true;
        config.math.noNaN = variant != 7;
        config.math.noInf = true;
        builder.setBackendBuildCfg(config);
        const auto sp   = encoder.stackPointerReg();
        const auto a    = MicroReg::virtualFloatReg(1);
        const auto b    = MicroReg::virtualFloatReg(2);
        const auto ah   = MicroReg::virtualFloatReg(3);
        const auto bh   = MicroReg::virtualFloatReg(4);
        const auto x    = MicroReg::virtualFloatReg(5);
        const auto y    = MicroReg::virtualFloatReg(6);
        const auto pair = MicroReg::virtualFloatReg(7);
        builder.emitLoadVecRegMem(a, sp, 64, MicroOpBits::B128);
        builder.emitLoadVecRegMem(b, sp, 80, MicroOpBits::B128);
        builder.emitOpBinaryRegRegImm(ah, a, ApInt(uint64_t{variant == 11 ? 4u : 8u}, 64), MicroOp::VecShiftRightBytes, MicroOpBits::B128);
        builder.emitOpBinaryRegRegImm(bh, b, ApInt(uint64_t{8}, 64), MicroOp::VecShiftRightBytes, MicroOpBits::B128);
        if (variant == 2)
            builder.emitLoadVecRegMem(a, sp, 96, MicroOpBits::B128);
        auto lowLeft   = variant == 12 ? b : a;
        auto highLeft  = variant == 1 ? bh : ah;
        auto highRight = variant == 14 ? MicroReg::virtualFloatReg(8) : variant == 1 ? ah
                                                                                     : bh;
        if (variant >= 15)
        {
            lowLeft = MicroReg::virtualFloatReg(8);
            builder.emitLoadRegReg(lowLeft, a, variant == 19 ? MicroOpBits::B32 : MicroOpBits::B64);
        }
        if (variant >= 16)
        {
            highLeft = MicroReg::virtualFloatReg(9);
            builder.emitLoadRegReg(highLeft, ah, MicroOpBits::B64);
        }
        if (variant >= 17)
        {
            highRight = MicroReg::virtualFloatReg(10);
            builder.emitLoadRegReg(highRight, bh, MicroOpBits::B128);
        }
        if (variant == 18)
            builder.emitLoadVecRegMem(a, sp, 96, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(x, lowLeft, variant == 12 ? a : b, MicroOp::FloatSubtract, variant == 9 ? MicroOpBits::B32 : MicroOpBits::B64);
        const auto first = builder.instructions().lastInstructionRef();
        if (variant == 8)
            builder.emitCallReg(MicroReg::intReg(11), CallConvKind::Swag, 0, 0);
        builder.emitOpBinaryRegRegReg(y, highLeft, highRight, variant == 10 ? MicroOp::FloatAdd : MicroOp::FloatSubtract, MicroOpBits::B64);
        const auto second = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegRegReg(pair, variant == 13 ? MicroReg::virtualFloatReg(8) : x, y, MicroOp::VecUnpackLo64, MicroOpBits::B128);
        builder.emitStoreVecMemReg(sp, 128, pair, MicroOpBits::B128);
        if (variant == 3 || variant == 4)
            builder.emitStoreVecMemReg(sp, 144, variant == 3 ? x : y, MicroOpBits::B128);
        if (variant == 6)
            builder.emitOpBinaryRegReg(x, a, MicroOp::FloatMultiply, MicroOpBits::B64);
        if (variant == 5)
        {
            const auto join = builder.createLabel();
            builder.emitCmpRegImm(MicroReg::intReg(0), ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
            builder.emitLoadRegMem(x, sp, 160, MicroOpBits::B64);
            builder.placeLabel(join);
        }
        builder.emitLoadMemReg(sp, 176, x, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 184, y, MicroOpBits::B64);
        builder.emitRet();
        MicroPassContext context;
        context.taskContext  = &ctx;
        context.builder      = &builder;
        context.instructions = &builder.instructions();
        context.operands     = &builder.operands();
        context.encoder      = &encoder;
        const bool expected  = variant == 0 || (variant >= 15 && variant <= 17);
        if (SlpVectorize::foldPackedLaneSubtracts(context) != expected)
            return Result::Error;
        if (expected && (builder.instructions().ptr(first) || builder.instructions().ptr(second)))
            return Result::Error;
        uint32_t packed = 0;
        for (const auto& instruction : builder.instructions().view())
            if (instruction.op == MicroInstrOpcode::OpBinaryRegRegReg && instruction.ops(builder.operands())[4].microOp == MicroOp::VecSubF64)
                ++packed;
        if (packed != static_cast<uint32_t>(expected))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SlpVectorize_WholeVectorSubtractsPreserveScalarAndPackedResults)
{
    const std::array<double, 6> inputs = {0.0, -0.0, 1.25, -3.5, 1e-100, 1e100};
    for (const auto left : inputs)
    {
        for (const auto right : inputs)
        {
            for (const bool alias : {false, true})
            {
                for (const bool optimize : {false, true})
                {
                    uint64_t                 values[8] = {std::bit_cast<uint64_t>(left), std::bit_cast<uint64_t>(right), std::bit_cast<uint64_t>(right), std::bit_cast<uint64_t>(left), 0, 0, 0, 0};
                    MicroBuilder             builder(ctx);
                    X64Encoder               encoder(ctx);
                    Runtime::BuildCfgBackend config{};
                    config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
                    config.vectorize  = true;
                    config.math.noNaN = config.math.noInf = true;
                    builder.setBackendBuildCfg(config);
                    const auto data = CallConv::get(CallConvKind::C).intArgRegs[0];
                    const auto a    = MicroReg::virtualFloatReg(1);
                    const auto b    = MicroReg::virtualFloatReg(2);
                    const auto ah   = MicroReg::virtualFloatReg(3);
                    const auto bh   = MicroReg::virtualFloatReg(4);
                    const auto x    = alias ? a : MicroReg::virtualFloatReg(5);
                    const auto y    = alias ? ah : MicroReg::virtualFloatReg(6);
                    const auto pair = MicroReg::virtualFloatReg(7);
                    builder.emitLoadVecRegMem(a, data, 0, MicroOpBits::B128);
                    builder.emitLoadVecRegMem(b, data, 16, MicroOpBits::B128);
                    builder.emitOpBinaryRegRegImm(ah, a, ApInt(uint64_t{8}, 64), MicroOp::VecShiftRightBytes, MicroOpBits::B128);
                    builder.emitOpBinaryRegRegImm(bh, b, ApInt(uint64_t{8}, 64), MicroOp::VecShiftRightBytes, MicroOpBits::B128);
                    builder.emitOpBinaryRegRegReg(x, a, b, MicroOp::FloatSubtract, MicroOpBits::B64);
                    builder.emitOpBinaryRegRegReg(y, ah, bh, MicroOp::FloatSubtract, MicroOpBits::B64);
                    builder.emitOpBinaryRegRegReg(pair, x, y, MicroOp::VecUnpackLo64, MicroOpBits::B128);
                    builder.emitStoreVecMemReg(data, 32, pair, MicroOpBits::B128);
                    builder.emitLoadMemReg(data, 48, x, MicroOpBits::B64);
                    builder.emitLoadMemReg(data, 56, y, MicroOpBits::B64);
                    builder.emitRet();
                    if (optimize)
                    {
                        MicroPassContext context;
                        context.taskContext  = &ctx;
                        context.builder      = &builder;
                        context.instructions = &builder.instructions();
                        context.operands     = &builder.operands();
                        context.encoder      = &encoder;
                        if (!SlpVectorize::foldPackedLaneSubtracts(context))
                            return Result::Error;
                    }
                    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLegalizePass>(builder, &encoder, CallConvKind::C));
                    SWC_RESULT(Backend::Unittest::runMicroPass<MicroRegisterAllocationPass>(builder, &encoder, CallConvKind::C));
                    SWC_RESULT(Backend::Unittest::runMicroPass<MicroPrologEpilogPass>(builder, &encoder, CallConvKind::C));
                    SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
                    const auto low  = std::bit_cast<uint64_t>(left - right);
                    const auto high = std::bit_cast<uint64_t>(right - left);
                    if (values[4] != low || values[5] != high || values[6] != low || values[7] != high)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

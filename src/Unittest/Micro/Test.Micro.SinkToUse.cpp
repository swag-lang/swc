#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.SinkToUse.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

SWC_TEST_BEGIN(SinkToUse_MovesDefinitionToItsConsumer)
{
    constexpr MicroReg value  = MicroReg::virtualIntReg(1);
    constexpr MicroReg other  = MicroReg::virtualIntReg(2);
    constexpr MicroReg result = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
    const auto original = builder.instructions().lastInstructionRef();
    builder.emitLoadRegImm(other, ApInt(2, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(other, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(result, value, MicroOpBits::B64);
    const auto consumer = builder.instructions().lastInstructionRef();
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
    if (builder.instructions().ptr(original))
        return Result::Error;
    const auto  precedingRef = builder.instructions().findPreviousInstructionRef(consumer);
    const auto* preceding    = builder.instructions().ptr(precedingRef);
    if (!preceding || preceding->op != MicroInstrOpcode::LoadRegImm || preceding->ops(builder.operands())[0].reg != value)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_StraightlineDoesNotBuildCfg)
{
    constexpr MicroReg value  = MicroReg::virtualIntReg(1);
    constexpr MicroReg other  = MicroReg::virtualIntReg(2);
    constexpr MicroReg result = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(other, ApInt(2, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(other, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(result, value, MicroOpBits::B64);
    builder.emitRet();

    const uint64_t     cfgBuildId = builder.controlFlowGraphBuildId();
    MicroSinkToUsePass pass;
    MicroPassContext   context;
    context.builder      = &builder;
    context.instructions = &builder.instructions();
    context.operands     = &builder.operands();
    context.callConvKind = CallConvKind::Swag;
    SWC_RESULT(pass.run(context));
    if (builder.controlFlowGraphBuildId() != cfgBuildId)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_LoadCannotCrossBaseRedefinition)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg result = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(4096, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    const auto load = builder.instructions().lastInstructionRef();
    builder.emitLoadRegImm(base, ApInt(8192, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(result, value, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
    if (!builder.instructions().ptr(load))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_LoadCannotCrossMemoryWrite)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg result = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(4096, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    const auto load = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(base, 0, base, MicroOpBits::B64);
    builder.emitLoadRegReg(result, value, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
    if (!builder.instructions().ptr(load))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_ChainKeepsProducerOrderAcrossRounds)
{
    constexpr MicroReg first  = MicroReg::virtualIntReg(1);
    constexpr MicroReg second = MicroReg::virtualIntReg(2);
    constexpr MicroReg third  = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegImm(first, ApInt(7, 64), MicroOpBits::B64);
    builder.emitNop();
    builder.emitLoadRegReg(second, first, MicroOpBits::B64);
    builder.emitNop();
    builder.emitLoadRegReg(third, second, MicroOpBits::B64);
    builder.emitNop();
    builder.emitLoadMemReg(MicroReg::intReg(2), 0, third, MicroOpBits::B64);
    const auto store = builder.instructions().lastInstructionRef();
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
    auto previousRef = store;
    for (const auto reg : {third, second, first})
    {
        previousRef      = builder.instructions().findPreviousInstructionRef(previousRef);
        const auto* inst = builder.instructions().ptr(previousRef);
        if (!inst)
            return Result::Error;
        const auto* ops = inst->ops(builder.operands());
        if (!ops || ops[0].reg != reg)
            return Result::Error;
        if (reg == first)
        {
            if (inst->op != MicroInstrOpcode::LoadRegImm || ops[2].valueU64 != 7)
                return Result::Error;
        }
        else if (inst->op != MicroInstrOpcode::LoadRegReg || ops[1].reg != (reg == third ? second : first))
            return Result::Error;
    }

    std::vector<MicroInstrRef> settledRefs;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        settledRefs.push_back(it.current);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
    size_t index = 0;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (index >= settledRefs.size() || it.current != settledRefs[index++])
            return Result::Error;
    }
    return index == settledRefs.size() ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Two chains feed one consumer. A chain member crosses the other chain's members on its way to
// its own consumer, and each move would put the other chain's members in the way again: the
// members rotate past one another, round after round, and the pass never settles. Crossing a
// member of the same operand tree reorders it without bringing anything closer to its use.
SWC_TEST_BEGIN(SinkToUse_OperandTreesSettleWithoutRotating)
{
    // The shape of a byte extraction, `value >> (index * 8)`, with each operand of the shift
    // reaching it through its own chain.
    constexpr MicroReg index   = MicroReg::virtualIntReg(3);
    constexpr MicroReg shift   = MicroReg::virtualIntReg(9);
    constexpr MicroReg value   = MicroReg::virtualIntReg(2);
    constexpr MicroReg copied  = MicroReg::virtualIntReg(4);
    constexpr MicroReg shifted = MicroReg::virtualIntReg(13);
    constexpr MicroReg byte    = MicroReg::virtualIntReg(23);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(shift, MicroOpBits::B64, MicroReg::noBase(), index, 8, 0, MicroOpBits::B64);
    builder.emitLoadRegReg(value, MicroReg::intReg(2), MicroOpBits::B32);
    builder.emitLoadRegReg(copied, value, MicroOpBits::B64);
    builder.emitOpBinaryRegRegReg(shifted, copied, shift, MicroOp::ShiftRight, MicroOpBits::B32);
    builder.emitLoadRegReg(byte, shifted, MicroOpBits::B8);
    builder.emitLoadRegReg(MicroReg::intReg(0), byte, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder         encoder(ctx);
    MicroSinkToUsePass pass;
    MicroPassManager   passManager;
    passManager.addStartPass(pass);
    MicroOptimizerFunctionStats profile;
    MicroPassContext            passContext;
    passContext.callConvKind   = CallConvKind::Swag;
    passContext.optimizerStats = &profile;
    SWC_RESULT(builder.runPasses(passManager, &encoder, passContext));

    const auto  it     = std::ranges::find(profile.budgets, "sink-to-use-rounds", &MicroOptimizerBudgetStats::name);
    const auto* rounds = it == profile.budgets.end() ? nullptr : &*it;
    if (!rounds || rounds->stopped)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_OperandClusterKeepsStableOrder)
{
    constexpr MicroReg left  = MicroReg::virtualIntReg(1);
    constexpr MicroReg right = MicroReg::virtualIntReg(2);
    for (const bool hasGap : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(left, ApInt(7, 64), MicroOpBits::B64);
        const auto originalLeft = builder.instructions().lastInstructionRef();
        builder.emitLoadRegImm(right, ApInt(8, 64), MicroOpBits::B64);
        const auto originalRight = builder.instructions().lastInstructionRef();
        if (hasGap)
            builder.emitNop();
        builder.emitCmpRegReg(left, right, MicroOpBits::B64);
        const auto consumer = builder.instructions().lastInstructionRef();
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
        const auto  rightRef  = builder.instructions().findPreviousInstructionRef(consumer);
        const auto  leftRef   = builder.instructions().findPreviousInstructionRef(rightRef);
        const auto* leftInst  = builder.instructions().ptr(leftRef);
        const auto* rightInst = builder.instructions().ptr(rightRef);
        if (!leftInst || !rightInst || leftInst->op != MicroInstrOpcode::LoadRegImm || rightInst->op != MicroInstrOpcode::LoadRegImm)
            return Result::Error;
        if (leftInst->ops(builder.operands())[0].reg != left || rightInst->ops(builder.operands())[0].reg != right)
            return Result::Error;
        if (!hasGap && (leftRef != originalLeft || rightRef != originalRight))
            return Result::Error;

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
        if (builder.instructions().findPreviousInstructionRef(consumer) != rightRef || builder.instructions().findPreviousInstructionRef(rightRef) != leftRef)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_CopiesCrossOnlyIndependentCalls)
{
    for (uint32_t variant = 0; variant < 8; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg source      = variant == 3 ? MicroReg::intReg(0) : MicroReg::virtualIntReg(1);
        const MicroReg destination = variant == 4 ? MicroReg::intReg(8) : MicroReg::virtualIntReg(2);
        const MicroReg target      = variant == 1 ? source : variant == 2 ? destination
                                                                          : MicroReg::virtualIntReg(3);
        const MicroReg argument    = CallConv::get(CallConvKind::C).intArgRegs[0];
        builder.emitLoadRegImm(source, ApInt(7, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(destination, ApInt(11, 64), MicroOpBits::B64);
        if (variant != 1 && variant != 2)
            builder.emitLoadRegReg(target, MicroReg::intReg(11), MicroOpBits::B64);
        builder.emitLoadRegReg(CallConv::get(CallConvKind::C).intArgRegs[1], source, MicroOpBits::B64);
        builder.emitLoadRegReg(argument, destination, MicroOpBits::B64);
        const auto staging = builder.instructions().lastInstructionRef();
        builder.emitCallReg(target, CallConvKind::C, 3, 0);
        const auto call = builder.instructions().lastInstructionRef();
        if (variant == 6)
            builder.placeLabel(builder.createLabel());
        builder.emitLoadRegReg(destination, source, variant == 5 ? MicroOpBits::B32 : MicroOpBits::B64);
        const auto copy = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(MicroReg::intReg(1), 0, destination, MicroOpBits::B64);
        if (variant == 7)
            builder.emitLoadMemReg(MicroReg::intReg(1), 8, source, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
        if (variant)
        {
            if (!builder.instructions().ptr(copy))
                return Result::Error;
            continue;
        }
        if (builder.instructions().ptr(copy))
            return Result::Error;
        const auto  preceding   = builder.instructions().findPreviousInstructionRef(call);
        const auto* instruction = builder.instructions().ptr(preceding);
        if (!instruction || instruction->op != MicroInstrOpcode::LoadRegReg)
            return Result::Error;
        const auto* ops = instruction->ops(builder.operands());
        if (ops[0].reg != destination || ops[1].reg != source)
            return Result::Error;
        bool staged = false;
        for (auto it = builder.instructions().view().begin(); it.current != preceding; ++it)
            staged |= it.current == staging;
        if (!staged)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_FormsSingleUseAddressInCopiedRegister)
{
    const CallConv& conv = CallConv::get(CallConvKind::C);
    for (uint32_t variant = 0; variant < 10; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg base    = MicroReg::virtualIntReg(1);
        const MicroReg address = MicroReg::virtualIntReg(2);
        const MicroReg result  = variant == 9 ? MicroReg::virtualFloatReg(3) : conv.intArgRegs[1];
        builder.emitLoadRegReg(base, variant == 7 ? conv.intArgRegs[0] : conv.stackPointer, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(address, base, 48, MicroOpBits::B64);
        const auto definition = builder.instructions().lastInstructionRef();
        if (variant != 0)
        {
            const auto join = builder.createLabel();
            builder.emitCmpRegImm(conv.intArgRegs[0], ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
            builder.emitCallReg(conv.intReturn, CallConvKind::C, 0, 0);
            if (variant == 2)
                builder.emitOpBinaryRegImm(base, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
            builder.placeLabel(join);
        }
        if (variant == 4)
            builder.preserveVirtualCopy(address);
        if (variant == 5)
            builder.emitLoadMemReg(conv.stackPointer, 80, address, MicroOpBits::B64);
        if (variant == 6)
            builder.emitOpBinaryRegImm(base, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegReg(result, address, variant == 3 ? MicroOpBits::B32 : MicroOpBits::B64);
        const auto copy = builder.instructions().lastInstructionRef();
        if (variant == 8)
        {
            const auto loop = builder.createLabel();
            builder.placeLabel(loop);
            builder.emitCmpRegImm(conv.intArgRegs[0], ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        }
        builder.emitLoadMemReg(conv.stackPointer, 88, result, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
        const bool retargeted = variant == 0 || variant == 1 || variant == 4;
        if (retargeted != (builder.instructions().ptr(copy) == nullptr))
            return Result::Error;
        if (!retargeted)
            continue;
        if (builder.instructions().ptr(definition))
            return Result::Error;
        bool found = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[0].reg == result)
                found = ops[1].reg == base && ops[2].opBits == MicroOpBits::B64 && ops[3].valueU64 == 48;
        }
        if (!found)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    enum class InPlaceSumShape
    {
        SumOnlyCopied,
        SumAlsoRead,
        BaseRedefined,
    };

    struct InPlaceSumLoop
    {
        MicroInstrRef sum;
        MicroInstrRef copy;
        MicroInstrRef store;
    };

    // A shift loop: `j - 1` is formed at the header, the load reads `j` directly,
    // and the latch copies the sum back into `j`.
    //
    //   loop: lea v2, [v1 - 1]; v3 = [v1 - 8]; cmp v3, 0; je exit
    //         [v1] = v3; mov v1, v2; jmp loop
    //   exit: [r2] = v1; ret
    void emitInPlaceSumLoop(InPlaceSumLoop& out, MicroBuilder& builder, InPlaceSumShape shape)
    {
        constexpr MicroReg v1   = MicroReg::virtualIntReg(1);
        constexpr MicroReg v2   = MicroReg::virtualIntReg(2);
        constexpr MicroReg v3   = MicroReg::virtualIntReg(3);
        const auto         loop = builder.createLabel();
        const auto         exit = builder.createLabel();

        builder.emitLoadRegMem(v1, MicroReg::intReg(1), 0, MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadAddressRegMem(v2, v1, static_cast<uint64_t>(-1), MicroOpBits::B64);
        out.sum = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(v3, v1, static_cast<uint64_t>(-8), MicroOpBits::B64);
        builder.emitCmpRegImm(v3, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, exit);
        builder.emitLoadMemReg(v1, 0, v3, MicroOpBits::B64);
        out.store = builder.instructions().lastInstructionRef();
        if (shape == InPlaceSumShape::SumAlsoRead)
            builder.emitLoadMemReg(MicroReg::intReg(2), 8, v2, MicroOpBits::B64);
        if (shape == InPlaceSumShape::BaseRedefined)
            builder.emitLoadRegMem(v1, MicroReg::intReg(1), 8, MicroOpBits::B64);
        builder.emitLoadRegReg(v1, v2, MicroOpBits::B64);
        out.copy = builder.instructions().lastInstructionRef();
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, loop);
        builder.placeLabel(exit);
        builder.emitLoadMemReg(MicroReg::intReg(2), 0, v1, MicroOpBits::B64);
        builder.emitRet();
    }
}

// The latch copies `j - 1` back into `j` and nothing else reads the sum: the
// copy becomes `lea v1, [v1 - 1]`, inside the loop and across its blocks, and
// the header sum disappears, so one register carries `j` around the loop.
SWC_TEST_BEGIN(SinkToUse_FormsSumInPlaceOfCopyIntoItsBase)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    InPlaceSumLoop     loop;
    emitInPlaceSumLoop(loop, builder, InPlaceSumShape::SumOnlyCopied);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));

    if (builder.instructions().ptr(loop.sum) || builder.instructions().ptr(loop.copy))
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 1)
        return Result::Error;

    // The sum takes the copy's place, after the store that still reads the old `j`.
    const MicroInstr* sum = builder.instructions().ptr(builder.instructions().findNextInstructionRef(loop.store));
    if (!sum || sum->op != MicroInstrOpcode::LoadAddrRegMem)
        return Result::Error;
    const MicroInstrOperand* ops = sum->ops(builder.operands());
    if (ops[0].reg != v1 || ops[1].reg != v1 || ops[2].opBits != MicroOpBits::B64 || ops[3].valueU64 != static_cast<uint64_t>(-1))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Another reader of the sum, or a base that changes before the copy, keeps the
// sum and the copy: the base would no longer give the value the sum holds.
SWC_TEST_BEGIN(SinkToUse_KeepsCopyIntoBaseWhenSumIsNotItsOnlyValue)
{
    for (const InPlaceSumShape shape : {InPlaceSumShape::SumAlsoRead, InPlaceSumShape::BaseRedefined})
    {
        MicroBuilder   builder(ctx);
        InPlaceSumLoop loop;
        emitInPlaceSumLoop(loop, builder, shape);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));

        if (!builder.instructions().ptr(loop.sum) || !builder.instructions().ptr(loop.copy))
            return Result::Error;
        if (builder.instructions().ptr(loop.copy)->op != MicroInstrOpcode::LoadRegReg)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A scaled slot address can be rebuilt in the result register when the
// comparison's failure edge still needs both inputs. A compare using the full
// address, or a base refreshed before the next probe, keeps the original form.
SWC_TEST_BEGIN(SinkToUse_RebuildsIndexedReturnAfterLoopCall)
{
    const CallConv&    conv = CallConv::get(CallConvKind::Swag);
    SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg scaled  = MicroReg::virtualIntReg(3);
    constexpr MicroReg address = MicroReg::virtualIntReg(4);
    for (uint32_t mode = 0; mode < 3; ++mode)
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
        const auto loop = builder.createLabel();
        const auto miss = builder.createLabel();
        const auto done = builder.createLabel();
        if (mode != 2)
            builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        if (mode == 2)
            builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(scaled, MicroOpBits::B64, index, index, 4, 0, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, scaled, 8, 0, MicroOpBits::B64);
        const auto addressRef = builder.instructions().lastInstructionRef();
        if (mode == 1)
        {
            builder.emitCmpMemImm(address, 0, ApInt(0, 32), MicroOpBits::B32);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
        }
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitCmpRegImm(conv.intReturn, ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, miss);
        builder.emitLoadRegReg(conv.intReturn, address, MicroOpBits::B64);
        const auto copyRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();
        const auto returnRef = builder.instructions().lastInstructionRef();
        builder.placeLabel(miss);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(5, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, loop);
        builder.placeLabel(done);
        builder.emitLoadRegImm(conv.intReturn, ApInt(0, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));
        const auto& storage = builder.instructions();
        if (mode != 0)
        {
            if (!storage.ptr(addressRef) || !storage.ptr(copyRef))
                return Result::Error;
            continue;
        }
        if (storage.ptr(addressRef) || storage.ptr(copyRef))
            return Result::Error;
        const auto  restoreRef = storage.findPreviousInstructionRef(returnRef);
        const auto* restore    = storage.ptr(restoreRef);
        if (!restore || restore->op != MicroInstrOpcode::OpBinaryRegImm)
            return Result::Error;
        const auto* formed = storage.ptr(storage.findPreviousInstructionRef(restoreRef));
        if (!formed || formed->op != MicroInstrOpcode::LoadAddrAmcRegMem)
            return Result::Error;
        const auto* ops = formed->ops(builder.operands());
        if (ops[0].reg != conv.intReturn || ops[1].reg != base || ops[2].reg != conv.intReturn)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SinkToUse_SinksCopyOnlyTheColdBranchReads)
{
    const CallConv& conv = CallConv::get(CallConvKind::C);
    // 0: the copy is read only after the cold label and sinks there.
    // 1: the run reads the copy before leaving, so it stays.
    // 2: the cold label has another way in, so it stays.
    // 3: the unconditional exit reaches a read of the copy, so it stays.
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg value = MicroReg::virtualIntReg(1);
        const MicroReg home  = MicroReg::virtualIntReg(2);
        const auto     loop  = builder.createLabel();
        const auto     cold  = builder.createLabel();
        const auto     tail  = builder.createLabel();
        if (variant == 2)
        {
            builder.emitCmpRegImm(conv.intArgRegs[1], ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        }
        builder.placeLabel(loop);
        builder.emitLoadRegMem(value, conv.intArgRegs[0], 0, MicroOpBits::B64);
        builder.emitLoadRegReg(home, value, MicroOpBits::B64);
        const auto copy = builder.instructions().lastInstructionRef();
        builder.emitCmpRegImm(value, ApInt(15, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, cold);
        if (variant == 1)
            builder.emitLoadMemReg(conv.intArgRegs[0], 8, home, MicroOpBits::B64);
        builder.emitLoadMemReg(conv.intArgRegs[0], 16, value, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, variant == 3 ? tail : loop);
        builder.placeLabel(cold);
        builder.emitLoadMemReg(conv.intArgRegs[0], 24, home, MicroOpBits::B64);
        builder.emitRet();
        if (variant == 3)
        {
            builder.placeLabel(tail);
            builder.emitLoadMemReg(conv.intArgRegs[0], 32, home, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, loop);
        }

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroSinkToUsePass>(builder));

        const bool sunk = variant == 0;
        if (sunk == (builder.instructions().ptr(copy) != nullptr))
            return Result::Error;
        if (!sunk)
            continue;
        bool placed = false;
        for (auto it = builder.instructions().view().begin(), endIt = builder.instructions().view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::Label)
                continue;
            const auto  next = builder.instructions().findNextInstructionRef(it.current);
            const auto* inst = builder.instructions().ptr(next);
            if (inst && inst->op == MicroInstrOpcode::LoadRegReg && inst->ops(builder.operands())[0].reg == home)
                placed = true;
        }
        if (!placed)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

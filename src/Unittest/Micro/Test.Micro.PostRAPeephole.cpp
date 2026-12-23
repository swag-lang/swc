#include "pch.h"
#include "Backend/Micro/MicroOperands.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/MicroPrinter.h"
#include "Backend/Micro/Passes/Pass.Legalize.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.Internal.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.h"
#include "Backend/Micro/Passes/Pass.PrologEpilog.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Support/Core/DataSegment.h"
#include "Support/Report/Logger.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runPostRaPeepholePass(MicroBuilder& builder, Encoder* encoder = nullptr, MicroReg localStackBase = MicroReg::invalid(), const SymbolFunction* function = nullptr, uint64_t spillLo = 0, uint64_t spillHi = 0)
    {
        MicroPostRaPeepholePass pass;
        MicroPassManager        passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind          = CallConvKind::Swag;
        passContext.debugStackBasePhysReg = localStackBase;
        passContext.sanitizerFunction     = function;
        passContext.spillAreaLo           = spillLo;
        passContext.spillAreaHi           = spillHi;
        if (spillLo < spillHi)
        {
            passContext.spillFrameEntryLo = static_cast<int64_t>(spillLo);
            passContext.spillFrameEntryHi = static_cast<int64_t>(spillHi);
        }
        return builder.runPasses(passManager, encoder, passContext);
    }

    Result runFrameDwordSubtractPass(MicroBuilder& builder, Encoder& encoder, bool hasFrameObject)
    {
        MicroPostRaPeepholePass pass;
        MicroPassManager        passes;
        passes.addStartPass(pass);

        MicroPassContext context;
        context.callConvKind          = CallConvKind::C;
        context.debugStackBasePhysReg = CallConv::get(CallConvKind::C).stackPointer;
        context.localStackBaseFolded  = true;
        context.frameObjectsReady     = true;
        if (hasFrameObject)
            context.frameObjects.push_back({.offset = 8, .size = 4, .alignment = 4});
        return builder.runPasses(passes, &encoder, context);
    }

    // Execute physical, encoder-conforming IR directly so a wider reader observes
    // the upper bits that byte and word writes retain. No allocator or DCE pass
    // may remove that observation while this peephole is being tested.
    Result executeForwardingCase(TaskContext& ctx, MicroBuilder& builder, uint64_t* values, bool optimize)
    {
        X64Encoder encoder(ctx);
        for (const MicroInstr& inst : builder.instructions().view())
        {
            MicroConformanceIssue issue;
            if (encoder.queryConformanceIssue(issue, inst, inst.ops(builder.operands())))
                return Result::Error;
        }
        if (optimize)
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        return Backend::Unittest::executeMicroCase(ctx, builder, values);
    }

    Result runLegalizePass(MicroBuilder& builder, Encoder& encoder)
    {
        MicroLegalizePass pass;
        MicroPassManager  passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        return builder.runPasses(passManager, &encoder, passContext);
    }

    bool hasLoadRegReg(const MicroBuilder& builder, MicroReg dst, MicroReg src)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegReg)
                continue;

            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                continue;

            if (ops[0].reg == dst && ops[1].reg == src)
                return true;
        }

        return false;
    }

    bool hasBinaryRegRegDst(const MicroBuilder& builder, MicroReg dst, MicroOp op, MicroOpBits bits)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegReg)
                continue;

            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                continue;

            if (ops[0].reg == dst && ops[2].opBits == bits && ops[3].microOp == op)
                return true;
        }

        return false;
    }
}

SWC_TEST_BEGIN(PostRAPeephole_UpperHalfFlowPreservesStateWithoutLabels)
{
    constexpr MicroReg reg = MicroReg::intReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(reg, ApInt(7, 32), MicroOpBits::B32);
    builder.emitLoadRegReg(reg, reg, MicroOpBits::B32);
    const auto zeroedCopy = builder.instructions().lastInstructionRef();
    builder.emitLoadRegImm(reg, ApInt(UINT64_MAX, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(reg, reg, MicroOpBits::B32);
    const auto unknownCopy = builder.instructions().lastInstructionRef();
    builder.emitRet();

    PostRaPeephole::Context context;
    context.builder  = &builder;
    context.storage  = &builder.instructions();
    context.operands = &builder.operands();
    if (!context.isUpperHalfZeroBefore(zeroedCopy, reg) || context.isUpperHalfZeroBefore(unknownCopy, reg))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_UpperHalfFlowSkipsCfgWithoutLabels)
{
    constexpr MicroReg reg = MicroReg::intReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegImm(reg, ApInt(7, 32), MicroOpBits::B32);
    builder.emitLoadRegReg(reg, reg, MicroOpBits::B32);
    const auto copy = builder.instructions().lastInstructionRef();

    PostRaPeephole::Context context;
    context.builder           = &builder;
    context.storage           = &builder.instructions();
    context.operands          = &builder.operands();
    const uint64_t cfgBuildId = builder.controlFlowGraphBuildId();
    if (!context.isUpperHalfZeroBefore(copy, reg))
        return Result::Error;
    if (builder.controlFlowGraphBuildId() != cfgBuildId)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_GrowingRewritePreservesAdjacentOperands)
{
    constexpr MicroReg value    = MicroReg::intReg(0);
    constexpr MicroReg source   = MicroReg::intReg(3);
    constexpr MicroReg neighbor = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegReg(value, source, MicroOpBits::B64);
    const MicroInstrRef copyRef = builder.instructions().lastInstructionRef();
    builder.emitLoadRegReg(neighbor, value, MicroOpBits::B64);
    const MicroInstrRef neighborRef = builder.instructions().lastInstructionRef();

    PostRaPeephole::Context rewrite;
    rewrite.storage   = &builder.instructions();
    rewrite.operands  = &builder.operands();
    const auto extend = MicroOperands::regRegExtend(value, source, MicroOpBits::B32, MicroOpBits::B16);
    rewrite.emitRewrite(copyRef, MicroInstrOpcode::LoadZeroExtRegReg, extend);
    MicroPeephole::applyAction(rewrite, rewrite.actions.front());

    const auto* adjacent = builder.instructions().ptr(neighborRef)->ops(builder.operands());
    if (adjacent[0].reg != neighbor || adjacent[1].reg != value || adjacent[2].opBits != MicroOpBits::B64)
        return Result::Error;
    const auto* grown = builder.instructions().ptr(copyRef)->ops(builder.operands());
    if (builder.instructions().ptr(copyRef)->numOperands != 4 || grown[0].reg != value || grown[1].reg != source ||
        grown[2].opBits != MicroOpBits::B32 || grown[3].opBits != MicroOpBits::B16)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ReusesMemoryComparisonWithTwoFlagReaders)
{
    constexpr MicroReg base  = MicroReg::intReg(1);
    constexpr MicroReg value = MicroReg::intReg(2);
    constexpr MicroReg first = MicroReg::intReg(8);
    constexpr MicroReg last  = MicroReg::intReg(9);
    enum class Change : uint8_t
    {
        None,
        Store,
        Offset,
        RightOperand,
    };

    for (const auto change : {Change::None, Change::Store, Change::Offset, Change::RightOperand})
    {
        MicroBuilder builder(ctx);
        builder.emitCmpMemReg(base, 16, value, MicroOpBits::B32);
        builder.emitSetCondReg(first, MicroCond::Greater);
        if (change == Change::Store)
            builder.emitLoadMemReg(last, 0, value, MicroOpBits::B32);
        if (change == Change::RightOperand)
            builder.emitLoadRegReg(value, last, MicroOpBits::B64);
        builder.emitCmpMemReg(base, change == Change::Offset ? 12 : 16, value, MicroOpBits::B32);
        builder.emitSetCondReg(last, MicroCond::Less);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemReg) != (change == Change::None ? 1u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `xor rsi, [rdi]` sets ZF from rsi as its register form does, so a zero test of rsi right
// after it is erased. A test of another register is kept.
SWC_TEST_BEGIN(PostRAPeephole_ReusesFlagsOfMemorySourceBinary)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rsi = MicroReg::intReg(6);
    constexpr MicroReg rdi = MicroReg::intReg(7);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    for (const bool sameRegister : {true, false})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegMem(rsi, rdi, 8, MicroOp::Xor, MicroOpBits::B64);
        builder.emitCmpRegImm(sameRegister ? rsi : r8, ApInt(0, 64), MicroOpBits::B64);
        builder.emitSetCondReg(rax, MicroCond::Equal);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != (sameRegister ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `test r, r` after an operation that wrote r and set the flags from it is redundant.
SWC_TEST_BEGIN(PostRAPeephole_ReusesFlagsForSelfTest)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(2);
    constexpr MicroReg rdx = MicroReg::intReg(3);
    for (const bool sameRegister : {true, false})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegReg(rcx, rdx, MicroOp::Or, MicroOpBits::B32);
        builder.emitCmpRegReg(sameRegister ? rcx : rdx, sameRegister ? rcx : rdx, MicroOpBits::B32);
        builder.instructions().ptr(builder.instructions().lastInstructionRef())->op = MicroInstrOpcode::TestRegReg;
        builder.emitSetCondReg(rax, MicroCond::Equal);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::TestRegReg) != (sameRegister ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A boolean made by `setae` and tested again takes the compare's flags while they hold. A copy
// of the left operand minus the right one sets the same flags again; a copy minus something
// else does not, and the test stays.
SWC_TEST_BEGIN(PostRAPeephole_ReusesCompareFlagsForBooleanTest)
{
    constexpr MicroReg rcx = MicroReg::intReg(2);
    constexpr MicroReg rdx = MicroReg::intReg(3);
    constexpr MicroReg rsi = MicroReg::intReg(6);
    constexpr MicroReg rdi = MicroReg::intReg(7);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    constexpr MicroReg r9  = MicroReg::intReg(9);
    for (const bool sameOperands : {true, false})
    {
        MicroBuilder builder(ctx);
        builder.emitCmpRegReg(rcx, rdx, MicroOpBits::B64);
        builder.emitSetCondReg(rsi, MicroCond::AboveOrEqual);
        builder.emitLoadRegReg(r9, rcx, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(r9, sameOperands ? rdx : r8, MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(rsi, ApInt(0, 64), MicroOpBits::B8);
        builder.emitLoadCondRegReg(rdi, rcx, MicroCond::Equal, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != (sameOperands ? 0u : 1u))
            return Result::Error;

        bool readsBelow = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::LoadCondRegReg)
                readsBelow = inst.ops(builder.operands())[2].cpuCond == MicroCond::Below;
        }
        if (readsBelow != sameOperands)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CompareFlagsAcrossJump_Preserved)
{
    constexpr MicroReg value = MicroReg::intReg(0);
    constexpr MicroReg flag  = MicroReg::intReg(1);
    constexpr MicroReg base  = MicroReg::intReg(2);
    for (const bool reusableProducer : {false, true})
    {
        MicroBuilder builder(ctx);
        const auto   target = builder.createLabel();
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        if (reusableProducer)
            builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, target);
        builder.emitRet();
        builder.placeLabel(target);
        builder.emitSetCondReg(flag, MicroCond::Above);
        builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop header that starts the function is also entered from the caller:
// the backedge's comparison does not prove the flags on that first entry.
SWC_TEST_BEGIN(PostRAPeephole_CompareAtFunctionEntryLoopHeader_Preserved)
{
    constexpr MicroReg lo   = MicroReg::intReg(1);
    constexpr MicroReg hi   = MicroReg::intReg(2);
    constexpr MicroReg flag = MicroReg::intReg(8);
    constexpr MicroReg base = MicroReg::intReg(9);
    MicroBuilder       builder(ctx);
    const auto         header = builder.createLabel();
    builder.placeLabel(header);
    builder.emitCmpRegReg(lo, hi, MicroOpBits::B64);
    builder.emitSetCondReg(flag, MicroCond::LessOrEqual);
    builder.emitLoadMemReg(base, 0, flag, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(lo, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(lo, hi, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::LessOrEqual, MicroOpBits::B32, header);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A displacement names a slot only together with the stack pointer it is
// added to. A store issued between the adjustments around a call writes the
// slot below the one the same displacement names outside them: it is no
// earlier copy of the store ahead of the branch, and it stays where it is for
// the reload that reads its own slot.
SWC_TEST_BEGIN(PostRAPeephole_SpillStoreUnderAdjustedStackNamesAnotherSlot)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);

    MicroBuilder        builder(ctx);
    const MicroLabelRef cold = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();
    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
    const MicroInstrRef adjustedStore = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
    builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(cold);
    builder.emitLoadRegMem(flag, conv.stackPointer, 64, MicroOpBits::B64);
    builder.placeLabel(done);
    builder.emitLoadRegMem(conv.intReturn, conv.stackPointer, 56, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(conv.intReturn, flag, MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 56, 72));
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 56, 72));

    const MicroInstr* kept = builder.instructions().ptr(adjustedStore);
    if (!kept || kept->op != MicroInstrOpcode::LoadMemReg || kept->ops(builder.operands())[1].reg != value)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SinksPrivateSpillStoreToColdBranch)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);

    for (const uint32_t variant : {0u, 1u, 2u, 3u, 4u, 5u})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        const MicroLabelRef cold = builder.createLabel();
        const MicroLabelRef join = builder.createLabel();
        builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
        builder.placeLabel(loop);
        if (variant == 1)
            builder.emitLoadRegMem(flag, conv.stackPointer, 60, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadAmcRegMem(flag, MicroOpBits::B64, conv.stackPointer,
                                      MicroReg::intReg(9), 1, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(cold);
        if (variant == 4)
        {
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        }
        if (variant == 5)
        {
            builder.emitLoadRegReg(MicroReg::intReg(9), conv.stackPointer, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitLoadRegReg(conv.stackPointer, MicroReg::intReg(9), MicroOpBits::B64);
        }
        builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
        builder.placeLabel(join);
        builder.emitLoadRegMem(value, conv.stackPointer, 64, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (variant != 3)
            builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
        builder.emitCmpRegImm(flag, ApInt(1, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 64, 72));
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 64, 72));

        uint32_t stores      = 0;
        bool     seenCold    = false;
        bool     seenJoin    = false;
        bool     storeOnCold = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == cold.get())
                seenCold = true;
            if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == join.get())
                seenJoin = true;
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops && ops[0].reg == conv.stackPointer &&
                ops[1].reg == value && ops[3].valueU64 == 64)
            {
                ++stores;
                storeOnCold = seenCold && !seenJoin;
            }
        }
        const bool expectColdStore = variant == 0 || variant == 4;
        if (expectColdStore && (stores != 1 || !storeOnCold))
            return Result::Error;
        if (variant == 3 && (stores != 1 || storeOnCold))
            return Result::Error;
        if (!expectColdStore && variant != 3 && stores != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Equal stack displacements can name different slots around a call adjustment;
// different displacements can also name the same slot. Neither hides a reader.
SWC_TEST_BEGIN(PostRAPeephole_SpillStoreSinkingTracksStackDepth)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);

    for (const bool separateSlot : {true, false})
    {
        MicroBuilder  builder(ctx);
        const auto    loop = builder.createLabel();
        const auto    cold = builder.createLabel();
        const auto    join = builder.createLabel();
        MicroInstrRef observedStore;
        if (separateSlot)
        {
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
            observedStore = builder.instructions().lastInstructionRef();
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadRegMem(flag, conv.stackPointer, 56, MicroOpBits::B64);
        }
        builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
        if (!separateSlot)
            observedStore = builder.instructions().lastInstructionRef();
        builder.placeLabel(loop);
        if (!separateSlot)
        {
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitLoadRegMem(flag, conv.stackPointer, 72, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        }
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(cold);
        builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
        builder.placeLabel(join);
        builder.emitLoadRegMem(value, conv.stackPointer, 64, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
        builder.emitCmpRegImm(flag, ApInt(1, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 56, 80));
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 56, 80));
        const MicroInstr* store = builder.instructions().ptr(observedStore);
        if (!store || store->op != MicroInstrOpcode::LoadMemReg)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The first dominating target crosses a frame release and cannot own the
// store. A later target still uses the same reload's reverse reachability.
SWC_TEST_BEGIN(PostRAPeephole_SinksSpillStoreAfterRejectedEarlierTarget)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);
    MicroBuilder    builder(ctx);
    const auto      early = builder.createLabel();
    const auto      late  = builder.createLabel();
    builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
    builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, early);
    builder.emitRet();
    builder.placeLabel(early);
    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
    builder.emitCmpRegImm(flag, ApInt(1, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, late);
    builder.emitRet();
    builder.placeLabel(late);
    builder.emitLoadRegMem(conv.intReturn, conv.stackPointer, 64, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 64, 72));
    bool     seenLate = false;
    uint32_t stores   = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::Label && ops[0].valueU64 == late.get())
            seenLate = true;
        if (inst.op == MicroInstrOpcode::LoadMemReg)
        {
            if (!seenLate || ops[0].reg != conv.stackPointer || ops[1].reg != value || ops[3].valueU64 != 64)
                return Result::Error;
            ++stores;
        }
    }
    return stores == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SinksLoopBoundReloadPastIncrement)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  bound = MicroReg::intReg(13);
    const MicroReg  index = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);

    for (const uint32_t variant : {0u, 1u, 2u, 3u, 4u, 5u, 6u})
    {
        MicroBuilder builder(ctx);
        const auto   loop     = builder.createLabel();
        const auto   cold     = builder.createLabel();
        const auto   coldEdge = builder.createLabel();
        const auto   join     = builder.createLabel();
        if (variant == 6)
            builder.emitLoadAddressRegMem(MicroReg::intReg(8), conv.stackPointer, 64, MicroOpBits::B64);
        if (variant != 1)
            builder.emitLoadMemReg(conv.stackPointer, 64, bound, MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        if (variant == 2)
            builder.emitLoadRegImm(bound, ApInt(9, 64), MicroOpBits::B64);
        if (variant == 3)
        {
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitLoadMemReg(MicroReg::intReg(8), 0, index, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        }
        if (variant == 4)
            builder.emitLoadMemImm(conv.stackPointer, 64, ApInt(0, 64), MicroOpBits::B64);
        if (variant == 6)
            builder.emitLoadMemReg(MicroReg::intReg(8), 0, index, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(cold);
        builder.emitLoadRegImm(bound, ApInt(7, 64), MicroOpBits::B64);
        builder.placeLabel(coldEdge);
        builder.placeLabel(join);
        builder.emitOpUnaryReg(index, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegMem(bound, conv.stackPointer, 64, MicroOpBits::B64);
        builder.emitCmpRegReg(index, bound, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(conv.intReturn, index, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 64, variant == 5 ? 68 : 72));
        uint32_t reloads      = 0;
        bool     seenColdEdge = false;
        bool     seenJoin     = false;
        bool     reloadOnCold = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == coldEdge.get())
                seenColdEdge = true;
            if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == join.get())
                seenJoin = true;
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == bound &&
                ops[1].reg == conv.stackPointer && ops[3].valueU64 == 64)
            {
                ++reloads;
                reloadOnCold = seenColdEdge && !seenJoin;
            }
        }
        if (reloads != 1 || (variant == 0) != reloadOnCold)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FrameReloadCannotProveItselfAroundLoop)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);
    MicroBuilder    builder(ctx);
    const auto      loop = builder.createLabel();
    const auto      join = builder.createLabel();

    builder.emitLoadMemImm(conv.stackPointer, 64, ApInt(3, 64), MicroOpBits::B64);
    builder.placeLabel(loop);
    builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
    builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
    builder.placeLabel(join);
    builder.emitLoadRegMem(value, conv.stackPointer, 64, MicroOpBits::B64);
    builder.emitCmpRegImm(flag, ApInt(1, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
    builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    bool seenJoin = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == join.get())
            seenJoin = true;
        if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == value &&
            ops[1].reg == conv.stackPointer && ops[3].valueU64 == 64)
            return seenJoin ? Result::Continue : Result::Error;
    }
    return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SinksFrameReloadOnFallthroughOnly)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);

    for (const uint32_t variant : {0u, 1u, 2u})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef cold = builder.createLabel();
        const MicroLabelRef join = builder.createLabel();
        builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        builder.emitCmpRegImm(flag, ApInt(1, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
        if (variant == 1)
            builder.emitLoadRegImm(value, ApInt(9, 64), MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadMemImm(conv.stackPointer, 64, ApInt(9, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(cold);
        builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
        builder.placeLabel(join);
        builder.emitLoadRegMem(value, conv.stackPointer, 64, MicroOpBits::B64);
        builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        uint32_t labelIndex = 0;
        uint32_t loadIndex  = 0;
        uint32_t index      = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == join.get())
                labelIndex = index;
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == value &&
                ops[1].reg == conv.stackPointer && ops[3].valueU64 == 64)
                loadIndex = index;
            ++index;
        }
        if (!labelIndex || !loadIndex || (variant == 0) != (loadIndex < labelIndex))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The reload may sit behind a comparison of another register, and moves to the
// fallthrough edge ahead of it; a comparison of the reloaded register pins it.
SWC_TEST_BEGIN(PostRAPeephole_SinksFrameReloadPastIndependentCompare)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);

    for (const bool comparesValue : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef cold = builder.createLabel();
        const MicroLabelRef join = builder.createLabel();
        const MicroLabelRef out  = builder.createLabel();
        builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(cold);
        builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
        builder.placeLabel(join);
        builder.emitCmpRegImm(comparesValue ? value : flag, ApInt(2, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(value, conv.stackPointer, 64, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, out);
        builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
        builder.placeLabel(out);
        builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        uint32_t labelIndex = 0;
        uint32_t loadIndex  = 0;
        uint32_t index      = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == join.get())
                labelIndex = index;
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == value &&
                ops[1].reg == conv.stackPointer && ops[3].valueU64 == 64)
                loadIndex = index;
            ++index;
        }
        if (!labelIndex || !loadIndex || comparesValue == (loadIndex < labelIndex))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A spill store every path overwrites before reading, or abandons in the
// epilogue, goes; a path that reads the slot, reads part of it, or moves the
// stack pointer keeps it.
SWC_TEST_BEGIN(PostRAPeephole_ErasesSpillStoreOverwrittenOnEveryPath)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  value = MicroReg::intReg(12);
    const MicroReg  flag  = MicroReg::intReg(10);

    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        const MicroLabelRef cold = builder.createLabel();
        builder.placeLabel(loop);
        builder.emitLoadMemReg(conv.stackPointer, 64, value, MicroOpBits::B64);
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        if (variant == 1)
            builder.emitLoadRegMem(flag, conv.stackPointer, 64, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadRegMem(flag, conv.stackPointer, 68, MicroOpBits::B32);
        if (variant == 3)
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitOpUnaryReg(value, MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, loop);
        builder.placeLabel(cold);
        if (variant == 4)
        {
            builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(0x48, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitRet();
        }
        else
        {
            builder.emitLoadMemReg(conv.stackPointer, 64, flag, MicroOpBits::B64);
            builder.emitLoadRegMem(value, conv.stackPointer, 64, MicroOpBits::B64);
            builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
            builder.emitRet();
        }

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 64, 72));

        uint32_t valueStores = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops && ops[0].reg == conv.stackPointer && ops[1].reg == value)
                ++valueStores;
        }
        if (valueStores != (variant == 0 || variant == 4 ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An outgoing argument can have the same RSP displacement as a spill slot.
// The call reads it even when the following epilogue never reloads the slot.
SWC_TEST_BEGIN(PostRAPeephole_KeepsStackArgumentBeforeCallAndReturn)
{
    const MicroReg stack  = CallConv::get(CallConvKind::Swag).stackPointer;
    const MicroReg value  = MicroReg::intReg(12);
    const MicroReg target = MicroReg::intReg(10);
    for (const auto convention : {CallConvKind::Swag, CallConvKind::WindowsX64, CallConvKind::C})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(stack, ApInt(0x58, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(stack, 0x20, value, MicroOpBits::B64);
        builder.emitCallReg(target, convention);
        builder.emitOpBinaryRegImm(stack, ApInt(0x58, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 0x20, 0x28));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_KeepsAddressedOutgoingSlotWithSpillDisplacement)
{
    const auto&    conv    = CallConv::get(CallConvKind::Swag);
    const auto     stack   = conv.stackPointer;
    const auto     spill   = MicroReg::intReg(12);
    const auto     payload = MicroReg::intReg(13);
    SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable parameter(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    parameter.setTypeRef(ctx.typeMgr().typeBlockPtrU8());
    callee.addParameter(&parameter);
    callee.setReturnTypeRef(ctx.typeMgr().typeVoid());
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadMemReg(stack, 0x80, spill, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(stack, ApInt(0x100, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(conv.intArgRegs[0], stack, 0x80, MicroOpBits::B64);
        builder.emitLoadMemReg(stack, 0x80, payload, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadRegMem(conv.intReturn, conv.intArgRegs[0], 0, MicroOpBits::B64);
        else
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(stack, ApInt(0x100, 64), MicroOp::Add, MicroOpBits::B64);
        if (variant == 0)
            builder.emitLoadRegMem(conv.intReturn, stack, 0x80, MicroOpBits::B64);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 0x80, 0x88));
        uint32_t payloadStores = 0;
        for (const auto& inst : builder.instructions().view())
            if (inst.op == MicroInstrOpcode::LoadMemReg && inst.ops(builder.operands())[1].reg == payload)
                ++payloadStores;
        if (payloadStores != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PrivateSpillBoundsFollowPrologue)
{
    const auto&    conv  = CallConv::get(CallConvKind::Swag);
    const auto     stack = conv.stackPointer;
    const auto     value = MicroReg::intReg(12);
    SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable parameter(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    parameter.setTypeRef(ctx.typeMgr().typeBlockPtrU8());
    callee.addParameter(&parameter);
    callee.setReturnTypeRef(ctx.typeMgr().typeVoid());
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        if (variant & 1)
            builder.emitLoadRegImm(value, ApInt(42, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(stack, ApInt(0x100, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (!(variant & 1))
            builder.emitLoadRegImm(value, ApInt(42, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(stack, 0x80, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(stack, ApInt(0x100, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(conv.intArgRegs[0], stack, 0x80, MicroOpBits::B64);
        builder.emitLoadMemReg(stack, 0x80, value, MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(stack, ApInt(0x200, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();
        MicroPrologEpilogPass   prologue;
        MicroPostRaPeepholePass peephole;
        MicroPassManager        passes;
        passes.addStartPass(prologue);
        passes.addStartPass(peephole);
        MicroPassContext context;
        context.callConvKind           = CallConvKind::Swag;
        context.preservePersistentRegs = true;
        context.forceFramePointer      = (variant & 2) != 0;
        context.spillAreaLo            = 0x80;
        context.spillAreaHi            = 0x88;
        context.spillFrameEntryLo      = -0x100;
        context.spillFrameEntryHi      = 0;
        X64Encoder encoder(ctx);
        SWC_RESULT(builder.runPasses(passes, &encoder, context));
        uint32_t stores = 0;
        for (const auto& inst : builder.instructions().view())
            if (inst.op == MicroInstrOpcode::LoadMemReg && inst.ops(builder.operands())[0].reg == stack && inst.ops(builder.operands())[3].valueU64 == 0x80)
                ++stores;
        if (stores != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DeadSpillsUseEntryRelativeAddressesAcrossCalls)
{
    const auto& conv  = CallConv::get(CallConvKind::Swag);
    const auto  stack = conv.stackPointer;
    const auto  value = MicroReg::intReg(12);
    const auto  other = MicroReg::intReg(13);
    for (uint32_t variant = 0; variant < 18; ++variant)
    {
        SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        callee.setReturnTypeRef(variant == 11 ? ctx.typeMgr().typeString() : ctx.typeMgr().typeVoid());
        if (variant == 8)
            callee.addExtraFlag(SymbolFunctionFlagsE::Closure);
        if (variant == 9)
            callee.addExtraFlag(SymbolFunctionFlagsE::Fallible);
        if (variant == 10 || variant == 17)
            callee.addExtraFlag(SymbolFunctionFlagsE::Variadic);
        std::array<std::optional<SymbolVariable>, 12> parameters;
        uint32_t                                      parameterCount = 0;
        if (variant == 1 || variant == 17)
            parameterCount = 7;
        else if (variant == 12)
            parameterCount = 12;
        else if (variant == 10)
            parameterCount = 1;
        for (uint32_t i = 0; i < parameterCount; ++i)
        {
            auto&      parameter = parameters[i].emplace(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
            const bool variadic  = (variant == 10 || variant == 17) && i + 1 == parameterCount;
            TypeRef    type      = ctx.typeMgr().typeU64();
            if (variadic)
                type = ctx.typeMgr().typeVariadic();
            else if (variant == 12 && i >= 6)
                type = ctx.typeMgr().typeF64();
            parameter.setTypeRef(type);
            callee.addParameter(&parameter);
        }

        MicroBuilder builder(ctx);
        builder.emitLoadMemReg(stack, 0x80, value, MicroOpBits::B64);
        if (variant == 13 || variant == 14)
            builder.emitOpTernaryRegRegMem(MicroReg::floatReg(0), MicroReg::floatReg(1), stack, variant == 13 ? 0x50 : 0x7C, MicroOp::FloatAddProduct, MicroOpBits::B64);
        if (variant == 15)
            builder.emitOpBinaryRegRegMem(MicroReg::floatReg(0), MicroReg::floatReg(1), stack, 0x50, MicroOp::FloatAdd, MicroOpBits::B64);
        if (variant == 16)
            builder.emitOpBinaryRegMem(MicroReg::floatReg(0), stack, 0x50, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(stack, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (variant == 7)
            builder.emitLoadMemReg(stack, 0x88, other, MicroOpBits::B64);
        if (variant == 2)
            builder.emitCallReg(other, CallConvKind::Swag);
        else
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        if (variant == 3 || variant == 4)
            builder.emitLoadRegMem(conv.intReturn, stack, variant == 3 ? 0x88 : 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(stack, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        if (variant == 5)
        {
            builder.emitOpBinaryRegImm(stack, ApInt(0x80, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitPop(conv.intReturn);
        }
        if (variant == 6)
            builder.emitLoadRegReg(stack, other, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 0x80, 0x88));
        uint32_t sourceStores = 0;
        for (const auto& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::LoadMemReg && inst.ops(builder.operands())[1].reg == value)
                ++sourceStores;
        }
        const bool removable = variant == 0 || variant == 4 || variant == 7 || variant == 10 || variant == 12 || variant == 13 || variant == 15 || variant == 16;
        if (sourceStores != (removable ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A vector's sixteen-byte home follows the same rule with its own width: the
// overwrite has to cover both halves, a read of either half keeps the store,
// and a read of the slot beside it does not.
SWC_TEST_BEGIN(PostRAPeephole_ErasesVectorSpillStoreOverwrittenOnEveryPath)
{
    const CallConv&    conv   = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg vector = MicroReg::floatReg(6);
    constexpr MicroReg other  = MicroReg::floatReg(7);
    const MicroReg     flag   = MicroReg::intReg(10);

    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        const MicroLabelRef cold = builder.createLabel();
        builder.placeLabel(loop);
        builder.emitLoadMemReg(conv.stackPointer, 64, vector, MicroOpBits::B128);
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        if (variant == 1)
            builder.emitLoadRegMem(flag, conv.stackPointer, 72, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadRegMem(flag, conv.stackPointer, 80, MicroOpBits::B64);
        if (variant == 3)
            builder.emitLoadRegMem(flag, conv.stackPointer, 56, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(vector, other, MicroOp::VecAdd32, MicroOpBits::B128);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, loop);
        builder.placeLabel(cold);
        // Eight bytes rewrite half of the home; only sixteen retire it.
        builder.emitLoadMemReg(conv.stackPointer, 64, variant == 4 ? flag : other, variant == 4 ? MicroOpBits::B64 : MicroOpBits::B128);
        builder.emitLoadRegMem(vector, conv.stackPointer, 64, MicroOpBits::B128);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 56, 88));

        uint32_t vectorStores = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops && ops[0].reg == conv.stackPointer && ops[1].reg == vector)
                ++vectorStores;
        }
        if (vectorStores != (variant == 1 || variant == 4 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsDeadScalarIncrement)
{
    constexpr MicroReg value = MicroReg::intReg(0);
    constexpr MicroReg base  = MicroReg::intReg(1);
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(variant == 2 ? base : value, base, 8, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(variant == 2 ? base : value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(base, variant == 3 ? 16 : 8, variant == 2 ? base : value, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        else
            builder.emitLoadRegMem(value, base, 24, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const uint32_t expected = variant == 0 ? 1 : 0;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemImm) != expected)
            return Result::Error;
        if (variant == 0 && (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0 ||
                             Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsDeadFrameDwordSubtract)
{
    enum class Shape
    {
        Exact,
        LiveResult,
        PartialOverwrite,
        AliasedSource,
        DifferentOffset,
        NarrowStore,
        AtomicLoad,
        AtomicStore,
        EnteringLabel,
        UnknownFrame,
    };

    constexpr std::array shapes = {Shape::Exact, Shape::LiveResult, Shape::PartialOverwrite, Shape::AliasedSource,
                                   Shape::DifferentOffset, Shape::NarrowStore, Shape::AtomicLoad, Shape::AtomicStore,
                                   Shape::EnteringLabel, Shape::UnknownFrame};
    const MicroReg       stack  = CallConv::get(CallConvKind::C).stackPointer;
    constexpr MicroReg   value  = MicroReg::intReg(0);
    constexpr MicroReg   amount = MicroReg::intReg(10);
    for (const Shape shape : shapes)
    {
        MicroBuilder builder(ctx);
        if (shape == Shape::AtomicLoad)
            builder.emitLoadVolatileRegMem(value, stack, 8, MicroOpBits::B32);
        else
            builder.emitLoadRegMem(value, stack, 8, MicroOpBits::B32);
        if (shape == Shape::EnteringLabel)
        {
            auto target = builder.createLabel();
            builder.placeLabel(target);
        }
        builder.emitOpBinaryRegReg(value, shape == Shape::AliasedSource ? value : amount, MicroOp::Subtract, MicroOpBits::B32);
        if (shape == Shape::AtomicStore)
            builder.emitStoreVolatileMemReg(stack, 8, value, MicroOpBits::B32);
        else
            builder.emitLoadMemReg(stack, shape == Shape::DifferentOffset ? 12 : 8, value, shape == Shape::NarrowStore ? MicroOpBits::B16 : MicroOpBits::B32);

        if (shape == Shape::PartialOverwrite)
            builder.emitLoadRegReg(value, amount, MicroOpBits::B8);
        else if (shape != Shape::LiveResult)
            builder.emitLoadRegMem(value, stack, 8, MicroOpBits::B32);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runFrameDwordSubtractPass(builder, encoder, shape != Shape::UnknownFrame));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != (shape == Shape::Exact ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FrameDwordSubtractPreservesFlagsAndReload)
{
    const CallConv&    convention = CallConv::get(CallConvKind::C);
    const MicroReg     stack      = convention.stackPointer;
    const MicroReg     data       = convention.intArgRegs[0];
    constexpr MicroReg value      = MicroReg::intReg(0);
    constexpr MicroReg amount     = MicroReg::intReg(10);
    constexpr MicroReg borrow     = MicroReg::intReg(11);
    for (const bool optimize : {false, true})
    {
        for (const uint64_t first : {0ull, 1ull, 0x8000'0000ull, 0xffff'ffffull})
        {
            for (const uint64_t second : {0ull, 1ull, 0x8000'0000ull, 0xffff'ffffull})
            {
                MicroBuilder builder(ctx);
                builder.emitOpBinaryRegImm(stack, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.emitLoadRegMem(amount, data, 0, MicroOpBits::B32);
                builder.emitLoadMemReg(stack, 8, amount, MicroOpBits::B32);
                builder.emitLoadRegMem(amount, data, 8, MicroOpBits::B32);
                builder.emitClearReg(borrow, MicroOpBits::B32);
                builder.emitLoadRegMem(value, stack, 8, MicroOpBits::B32);
                builder.emitOpBinaryRegReg(value, amount, MicroOp::Subtract, MicroOpBits::B32);
                builder.emitLoadMemReg(stack, 8, value, MicroOpBits::B32);
                // This exact-width read also exercises store-to-load forwarding.
                builder.emitLoadRegMem(value, stack, 8, MicroOpBits::B32);
                builder.emitSetCondReg(borrow, MicroCond::Below);
                builder.emitLoadMemReg(data, 16, value, MicroOpBits::B64);
                builder.emitLoadMemReg(data, 24, borrow, MicroOpBits::B64);
                builder.emitLoadMemReg(data, 32, amount, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(stack, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitRet();
                if (optimize)
                {
                    X64Encoder encoder(ctx);
                    SWC_RESULT(runFrameDwordSubtractPass(builder, encoder, true));
                    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1)
                        return Result::Error;
                }

                uint64_t values[] = {first, second, 0, 0, 0};
                SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
                if (values[2] != static_cast<uint32_t>(first - second) || values[3] != static_cast<uint64_t>(first < second) || values[4] != second)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ErasesPrivateFrameReloadAfterBranch)
{
    constexpr MicroReg value     = MicroReg::intReg(0);
    constexpr MicroReg localBase = MicroReg::intReg(3);
    constexpr MicroReg otherBase = MicroReg::intReg(7);
    constexpr MicroReg index     = MicroReg::intReg(6);
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg base = variant == 1 ? otherBase : localBase;
        const auto     skip = builder.createLabel();
        builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(value, ApInt(0, 8), MicroOpBits::B8);
        const MicroInstrRef oldCompare     = builder.instructions().lastInstructionRef();
        const auto          indexedCompare = MicroOperands::amcImm(value, index, MicroOpBits::B8, MicroOpBits::B64, 1, 0, ApInt(0, 8));
        builder.instructions().insertDerivedBefore(builder.operands(), oldCompare, MicroInstrOpcode::CmpAmcImm, indexedCompare);
        builder.instructions().erase(oldCompare);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
        builder.emitLoadRegMem(value, base, variant == 2 ? 16 : 8, MicroOpBits::B64);
        builder.emitLoadMemImm(value, 0, ApInt(1, 8), MicroOpBits::B8);
        builder.placeLabel(skip);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, localBase));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != (variant == 0 ? 1u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ErasesReloadOnlyOnProvenGuardEdges)
{
    for (uint32_t variant = 0; variant < 10; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        const MicroReg value  = MicroReg::intReg(0);
        const MicroReg base   = MicroReg::intReg(7);
        const auto     target = builder.createLabel();
        const auto     bits   = variant == 9 ? MicroOpBits::B32 : MicroOpBits::B64;
        if (variant == 8)
            builder.emitLoadLabelAddress(MicroReg::intReg(6), target);
        if (variant == 2)
            builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, target);
        builder.emitLoadRegMem(value, base, 8, bits);
        builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, target);
        if (variant != 1)
        {
            builder.emitClearReg(value, MicroOpBits::B64);
            builder.emitRet();
        }
        builder.placeLabel(target);
        if (variant == 5)
            builder.placeLabel(builder.createLabel());
        if (variant == 4)
            builder.emitLoadMemImm(base, 8, ApInt(7, 64), MicroOpBits::B64);
        if (variant == 6)
            builder.emitClearReg(value, MicroOpBits::B64);
        if (variant == 7)
            builder.emitLoadVolatileRegMem(value, base, 8, bits);
        else
            builder.emitLoadRegMem(value, base, variant == 3 ? 16 : 8, bits);
        const auto reload = builder.instructions().lastInstructionRef();
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const bool removed = !builder.instructions().ptr(reload);
        if (removed != (variant == 0 || variant == 1 || variant == 5 || variant == 9))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_KeepsReloadForOutOfOrderAddressTakenLabels)
{
    MicroBuilder        builder(ctx);
    X64Encoder          encoder(ctx);
    const MicroReg      value     = MicroReg::intReg(0);
    const MicroReg      base      = MicroReg::intReg(7);
    const MicroLabelRef first     = builder.createLabel();
    const MicroLabelRef addressed = builder.createLabel();

    // The CFG records targets in LoadLabelAddress order, which is not their
    // instruction order here. Membership must still protect `addressed`.
    builder.emitLoadLabelAddress(MicroReg::intReg(6), addressed);
    builder.emitLoadLabelAddress(MicroReg::intReg(6), first);
    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, addressed);
    builder.emitClearReg(value, MicroOpBits::B64);
    builder.emitRet();
    builder.placeLabel(first);
    builder.emitRet();
    builder.placeLabel(addressed);
    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    const auto reload = builder.instructions().lastInstructionRef();
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return builder.instructions().ptr(reload) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ForwardsPrivateFrameReloadAcrossBranches)
{
    constexpr MicroReg localBase = MicroReg::intReg(3);
    constexpr MicroReg saved     = MicroReg::intReg(12);
    constexpr MicroReg result    = MicroReg::intReg(0);
    constexpr MicroReg index     = MicroReg::intReg(6);
    constexpr MicroReg other     = MicroReg::intReg(7);
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        const auto   join = builder.createLabel();
        const auto   done = builder.createLabel();
        if (variant == 3)
        {
            builder.emitCmpRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
        }
        builder.emitLoadRegMem(saved, localBase, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
        if (variant == 1)
            builder.emitLoadMemImm(other, 0, ApInt(1, 8), MicroOpBits::B8);
        if (variant == 2)
            builder.emitLoadRegImm(saved, ApInt(1, 64), MicroOpBits::B64);
        builder.placeLabel(join);
        builder.emitLoadRegMem(result, localBase, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(result, ApInt(0, 8), MicroOpBits::B8);
        const MicroInstrRef oldCompare     = builder.instructions().lastInstructionRef();
        const auto          indexedCompare = MicroOperands::amcImm(result, index, MicroOpBits::B8, MicroOpBits::B64, 1, 0, ApInt(0, 8));
        builder.instructions().insertDerivedBefore(builder.operands(), oldCompare, MicroInstrOpcode::CmpAmcImm, indexedCompare);
        builder.instructions().erase(oldCompare);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, done);
        builder.emitLoadRegMem(result, localBase, 8, MicroOpBits::B64);
        builder.emitLoadAmcMemImm(result, index, 1, 0, MicroOpBits::B64, ApInt(1, 8), MicroOpBits::B8);
        builder.placeLabel(done);
        builder.emitLoadRegImm(result, ApInt(0, 64), MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, localBase));
        const uint32_t expected = variant == 0 ? 1u : 2u;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != expected)
            return Result::Error;
        if (variant == 0)
        {
            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::CmpAmcImm && inst.op != MicroInstrOpcode::LoadAmcMemImm)
                    continue;
                const auto* ops = inst.ops(builder.operands());
                if (!ops || ops[0].reg != saved)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ReloadsDuplicatedSpillFromItsLocal)
{
    const MicroReg stack = CallConv::get(CallConvKind::Swag).stackPointer;
    const MicroReg local = MicroReg::intReg(3);
    const MicroReg alias = MicroReg::intReg(9);
    for (const bool floating : {false, true})
    {
        const MicroReg value  = floating ? MicroReg::floatReg(7) : MicroReg::intReg(8);
        const MicroReg result = floating ? MicroReg::floatReg(8) : MicroReg::intReg(10);
        // Cover aliases through either frame base, partial stores, unknown
        // pointers, changing stack depth, calls, and control-flow joins.
        for (uint32_t variant = 0; variant < 18; ++variant)
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegReg(local, stack, MicroOpBits::B64);
            if (variant == 9 || variant == 15 || variant == 16)
                builder.emitOpBinaryRegImm(stack, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
            if (variant == 17)
            {
                const auto join = builder.createLabel();
                builder.emitCmpRegImm(alias, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, join);
                builder.emitOpBinaryRegImm(stack, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.placeLabel(join);
            }
            builder.emitLoadMemReg(stack, 0x80, value, MicroOpBits::B64);
            builder.emitLoadMemReg(local, 16, variant == 8 ? result : value, MicroOpBits::B64);
            builder.emitClearReg(value, MicroOpBits::B64);
            if (variant == 1 || variant == 2 || variant == 6 || variant == 7 || variant == 13 || variant == 14)
            {
                const MicroReg base   = variant == 6 || variant == 7 || variant == 14 ? stack : local;
                uint64_t       offset = 16;
                if (variant == 2)
                    offset = 20;
                else if (variant == 7)
                    offset = 0x84;
                else if (variant == 13)
                    offset = 32;
                else if (variant == 14)
                    offset = 0x90;
                builder.emitLoadMemReg(base, offset, value, variant == 2 || variant == 7 ? MicroOpBits::B32 : MicroOpBits::B64);
            }
            if (variant == 15 || variant == 16)
                builder.emitLoadMemReg(stack, variant == 15 ? 32 : 16, value, MicroOpBits::B64);
            if (variant == 3)
                builder.emitLoadMemReg(alias, 0, value, MicroOpBits::B64);
            if (variant == 4)
                builder.emitOpBinaryRegImm(stack, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            if (variant == 5)
                builder.emitLoadRegReg(local, alias, MicroOpBits::B64);
            if (variant == 10)
                builder.emitLoadAmcMemReg(local, alias, 1, 0, MicroOpBits::B64, value, MicroOpBits::B64);
            if (variant == 11)
                builder.emitCallReg(alias, CallConvKind::Swag);
            if (variant == 12)
                builder.placeLabel(builder.createLabel());
            builder.emitLoadRegMem(result, stack, 0x80, MicroOpBits::B64);
            const MicroInstrRef reload = builder.instructions().lastInstructionRef();
            builder.emitLoadMemReg(local, 64, result, MicroOpBits::B64);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder, local, nullptr, 0x80, 0x98));
            const auto* inst   = builder.instructions().ptr(reload);
            const auto* ops    = inst && inst->op == MicroInstrOpcode::LoadRegMem ? inst->ops(builder.operands()) : nullptr;
            const bool  reused = variant == 0 || variant == 9 || variant == 13 || variant == 14 || variant == 16;
            if (!ops || ops[1].reg != (reused ? local : stack) || ops[3].valueU64 != (reused ? 16u : 0x80u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ForwardsLocalPointerAcrossDisjointSpill)
{
    SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable local(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    local.setTypeRef(ctx.typeMgr().typeU64());
    local.addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
    local.setOffset(8);
    local.setCodeGenLocalSize(16);
    function.addLocalVariable(ctx, &local);

    constexpr MicroReg localBase    = MicroReg::intReg(3);
    constexpr MicroReg saved        = MicroReg::intReg(12);
    constexpr MicroReg result       = MicroReg::intReg(2);
    constexpr MicroReg index        = MicroReg::intReg(6);
    constexpr MicroReg other        = MicroReg::intReg(7);
    const MicroReg     stackPointer = CallConv::get(CallConvKind::Swag).stackPointer;
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder builder(ctx);
        const auto   done = builder.createLabel();
        builder.emitLoadRegMem(saved, localBase, 8, MicroOpBits::B64);
        builder.emitLoadMemReg(stackPointer, variant == 2 ? 0x88 : 0x80, other, MicroOpBits::B64);
        builder.emitLoadRegMem(result, localBase, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(result, ApInt(0, 8), MicroOpBits::B8);
        const MicroInstrRef oldCompare     = builder.instructions().lastInstructionRef();
        const auto          indexedCompare = MicroOperands::amcImm(result, index, MicroOpBits::B8, MicroOpBits::B64, 1, 0, ApInt(0, 8));
        builder.instructions().insertDerivedBefore(builder.operands(), oldCompare, MicroInstrOpcode::CmpAmcImm, indexedCompare);
        builder.instructions().erase(oldCompare);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, done);
        builder.placeLabel(done);
        // Something reads the spilled value back, so the store stays.
        builder.emitOpBinaryRegMem(other, stackPointer, variant == 2 ? 0x88 : 0x80, MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, localBase,
                                         variant == 1 ? nullptr : &function, 0x80, 0x88));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != (variant == 0 ? 1u : 2u))
            return Result::Error;
        if (variant == 0)
        {
            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::CmpAmcImm)
                    continue;
                const auto* ops = inst.ops(builder.operands());
                if (!ops || ops[0].reg != saved)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ConstantBooleanSet_Folded)
{
    constexpr MicroReg value = MicroReg::intReg(0);
    constexpr MicroReg base  = MicroReg::intReg(8);
    for (const uint64_t input : {0ULL, 1ULL})
    {
        for (const MicroCond cond : {MicroCond::Equal, MicroCond::NotEqual})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(value, ApInt(input, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(value, ApInt(0, 8), MicroOpBits::B8);
            builder.emitSetCondReg(value, cond);
            builder.emitLoadMemReg(base, 0, value, MicroOpBits::B64);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 0)
                return Result::Error;
            const uint64_t expected    = cond == MicroCond::Equal ? uint64_t(input == 0) : uint64_t(input != 0);
            bool           foundResult = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::LoadRegImm)
                    continue;
                const auto* ops = inst.ops(builder.operands());
                foundResult     = ops && ops[0].reg == value && ops[2].valueU64 == expected;
            }
            if (!foundResult)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ConstantBooleanSet_LiveFlagsKept)
{
    constexpr MicroReg value = MicroReg::intReg(0);
    constexpr MicroReg other = MicroReg::intReg(1);
    constexpr MicroReg base  = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(0, 8), MicroOpBits::B8);
    builder.emitSetCondReg(value, MicroCond::NotEqual);
    builder.emitSetCondReg(other, MicroCond::Above);
    builder.emitLoadMemReg(base, 0, value, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 8, other, MicroOpBits::B8);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LoadedValueOffsetKeepsBothResults)
{
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value = MicroReg::intReg(8);
    constexpr MicroReg saved = MicroReg::intReg(9);
    constexpr MicroReg index = MicroReg::intReg(10);
    constexpr MicroReg flags = MicroReg::intReg(11);
    for (const bool indexed : {false, true})
    {
        for (const bool liveFlags : {false, true})
        {
            for (const uint64_t input : {0ull, 1ull, 0x7FFFFFFFFFFFFFFFull, 0xFFFFFFFFFFFFFFFFull})
            {
                for (const int64_t offset : {-1ll, 1ll, 0x7FFFFFFFll, -0x80000000ll})
                {
                    for (const bool optimize : {false, true})
                    {
                        MicroBuilder builder(ctx);
                        if (indexed)
                        {
                            builder.emitClearReg(index, MicroOpBits::B64);
                            builder.emitLoadAmcRegMem(value, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
                        }
                        else
                            builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
                        builder.emitLoadRegReg(saved, value, MicroOpBits::B64);
                        builder.emitOpBinaryRegImm(value, ApInt(static_cast<uint64_t>(offset), 64), MicroOp::Add, MicroOpBits::B64);
                        if (!liveFlags)
                            builder.emitCmpRegReg(value, saved, MicroOpBits::B64);
                        builder.emitSetCondReg(flags, MicroCond::Below);
                        builder.emitLoadMemReg(base, 8, saved, MicroOpBits::B64);
                        builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
                        builder.emitLoadMemReg(base, 24, flags, MicroOpBits::B8);
                        builder.emitRet();

                        uint64_t values[] = {input, 0, 0, 0};
                        SWC_RESULT(executeForwardingCase(ctx, builder, values, optimize));
                        const uint64_t result   = input + static_cast<uint64_t>(offset);
                        const bool     expected = result < input;
                        if (values[1] != input || values[2] != result || values[3] != static_cast<uint64_t>(expected))
                            return Result::Error;
                        if (optimize && !liveFlags && hasLoadRegReg(builder, saved, value))
                            return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_OffsetSelectionUpdatesItsBaseDirectly)
{
    const MicroReg     base      = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg result    = MicroReg::intReg(8);
    constexpr MicroReg other     = MicroReg::intReg(9);
    constexpr MicroReg temporary = MicroReg::intReg(10);
    constexpr MicroReg flags     = MicroReg::intReg(11);
    constexpr MicroReg index     = MicroReg::intReg(0);
    for (const MicroCond condition : {MicroCond::Below, MicroCond::Above, MicroCond::Less, MicroCond::Greater})
    {
        for (const bool swapCompare : {false, true})
        {
            for (uint32_t storeKind = 0; storeKind < 3; ++storeKind)
            {
                for (uint32_t liveValues = 0; liveValues < 4; ++liveValues)
                {
                    for (const uint64_t input : {0ull, 1ull, 0x7FFFFFFFFFFFFFFFull, 0xFFFFFFFFFFFFFFFFull})
                    {
                        std::array<uint64_t, 7> reference;
                        for (const bool optimize : {false, true})
                        {
                            MicroBuilder builder(ctx);
                            builder.emitLoadRegMem(result, base, 0, MicroOpBits::B64);
                            builder.emitLoadRegMem(other, base, 8, MicroOpBits::B64);
                            if (storeKind == 2)
                                builder.emitClearReg(index, MicroOpBits::B64);
                            builder.emitLoadAddressRegMem(temporary, result, 1, MicroOpBits::B64);
                            builder.emitCmpRegReg(swapCompare ? other : temporary, swapCompare ? temporary : other, MicroOpBits::B64);
                            builder.emitLoadCondRegReg(other, temporary, condition, MicroOpBits::B64);
                            if (storeKind == 1)
                                builder.emitLoadMemReg(base, 16, other, MicroOpBits::B64);
                            else if (storeKind == 2)
                                builder.emitLoadAmcMemReg(base, index, 8, 16, MicroOpBits::B64, other, MicroOpBits::B64);
                            builder.emitLoadRegReg(result, other, MicroOpBits::B64);
                            builder.emitSetCondReg(flags, MicroCond::Below);
                            builder.emitLoadMemReg(base, 24, result, MicroOpBits::B64);
                            if (liveValues & 1)
                                builder.emitLoadMemReg(base, 32, other, MicroOpBits::B64);
                            if (liveValues & 2)
                                builder.emitLoadMemReg(base, 40, temporary, MicroOpBits::B64);
                            builder.emitLoadMemReg(base, 48, flags, MicroOpBits::B8);
                            builder.emitRet();

                            std::array<uint64_t, 7> values = {input, 2};
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                            if (!optimize)
                                reference = values;
                            else if (values != reference || (!liveValues && hasLoadRegReg(builder, result, other)))
                                return Result::Error;
                        }
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LoadedValueOffsetPreservesPartialLoads)
{
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value = MicroReg::intReg(8);
    constexpr MicroReg saved = MicroReg::intReg(9);
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32})
    {
        for (const bool optimize : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(value, ApInt(0x123456789ABCDEF0ull, 64), MicroOpBits::B64);
            builder.emitLoadRegMem(value, base, 0, bits);
            builder.emitLoadRegReg(saved, value, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 8, saved, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
            builder.emitRet();

            uint64_t values[] = {0xFFFFFFFFFFFFFFFFull, 0, 0};
            SWC_RESULT(executeForwardingCase(ctx, builder, values, optimize));
            const uint64_t expected = bits == MicroOpBits::B32 ? 0xFFFFFFFFull : 0x123456789ABCDEF0ull | getBitsMask(bits);
            if (values[1] != expected || values[2] != expected + 1)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CommutesCopiedSumWithLaterCompare)
{
    constexpr MicroReg sum     = MicroReg::intReg(0);
    constexpr MicroReg result  = MicroReg::intReg(1);
    constexpr MicroReg other   = MicroReg::intReg(2);
    constexpr MicroReg scratch = MicroReg::intReg(8);
    const MicroReg     rsp     = CallConv::get(CallConvKind::Swag).stackPointer;

    for (const bool extraOldRead : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegReg(sum, result, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegReg(result, sum, MicroOpBits::B64);
        builder.emitLoadRegMem(other, rsp, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(other, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(other, sum, MicroOpBits::B64);
        builder.emitSetCondReg(scratch, MicroCond::Below);
        if (extraOldRead)
            builder.emitLoadMemReg(rsp, 24, sum, MicroOpBits::B64);
        builder.emitLoadRegImm(sum, ApInt(7, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 32, result, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 40, scratch, MicroOpBits::B8);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool binaryUsesResult  = false;
        bool compareUsesResult = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops && ops[3].microOp == MicroOp::Add)
                binaryUsesResult = ops[0].reg == result && ops[1].reg == sum;
            if (inst.op == MicroInstrOpcode::CmpRegReg && ops)
                compareUsesResult = ops[1].reg == result;
        }
        if (binaryUsesResult != !extraOldRead || compareUsesResult != !extraOldRead)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_NarrowCompareSkipsDeadSignExtend)
{
    constexpr MicroReg source  = MicroReg::intReg(0);
    constexpr MicroReg widened = MicroReg::intReg(1);
    constexpr MicroReg base    = MicroReg::intReg(9);

    for (const bool wideCompare : {false, true})
    {
        for (const bool useWideValue : {false, true})
        {
            for (const bool useWideValueOnTaken : {false, true})
            {
                MicroBuilder builder(ctx);
                const auto   taken = builder.createLabel();
                const auto   done  = builder.createLabel();
                builder.emitLoadSignedExtendRegReg(widened, source, MicroOpBits::B64, MicroOpBits::B32);
                builder.emitCmpRegImm(widened, ApInt(7, 64), wideCompare ? MicroOpBits::B64 : MicroOpBits::B32);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, taken);
                if (useWideValue)
                    builder.emitLoadMemReg(base, 8, widened, MicroOpBits::B64);
                builder.emitLoadRegImm(widened, ApInt(1, 64), MicroOpBits::B64);
                builder.emitLoadMemReg(base, 0, widened, MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
                builder.placeLabel(taken);
                if (useWideValueOnTaken)
                    builder.emitLoadMemReg(base, 16, widened, MicroOpBits::B64);
                builder.emitLoadRegImm(widened, ApInt(2, 64), MicroOpBits::B64);
                builder.emitLoadMemReg(base, 0, widened, MicroOpBits::B64);
                builder.placeLabel(done);
                builder.emitRet();

                SWC_RESULT(runPostRaPeepholePass(builder));
                const bool shouldFold = !wideCompare && !useWideValue && !useWideValueOnTaken;
                if ((Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegReg) == 0) != shouldFold)
                    return Result::Error;

                bool checkedCompare = false;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    if (inst.op != MicroInstrOpcode::CmpRegImm)
                        continue;
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (!ops || ops[0].reg != (shouldFold ? source : widened))
                        return Result::Error;
                    checkedCompare = true;
                }
                if (!checkedCompare)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScaledAddUsesAddressThenAdd)
{
    constexpr MicroReg result = MicroReg::intReg(0);
    constexpr MicroReg other  = MicroReg::intReg(1);
    constexpr MicroReg scaled = MicroReg::intReg(3);

    MicroBuilder builder(ctx);
    builder.emitOpBinaryRegImm(scaled, ApInt(5, 64), MicroOp::MultiplySigned, MicroOpBits::B32);
    builder.emitLoadAddressAmcRegMem(result, MicroOpBits::B32, other, scaled, 1, 0, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0 ||
        !hasBinaryRegRegDst(builder, result, MicroOp::Add, MicroOpBits::B32))
        return Result::Error;

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && ops &&
            ops[0].reg == result && ops[1].reg == scaled && ops[2].reg == scaled && ops[5].valueU64 == 4)
            return Result::Continue;
    }
    return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsDoubledAddressIntoAdd)
{
    constexpr MicroReg result = MicroReg::intReg(0);
    constexpr MicroReg source = MicroReg::intReg(8);
    constexpr MicroReg staged = MicroReg::intReg(10);
    const MicroReg     stack  = CallConv::get(CallConvKind::Swag).stackPointer;

    // 4 and 5 double the source in its own register, dead after the add in 4
    // and stored after it in 5.
    for (uint32_t variant = 0; variant < 6; ++variant)
    {
        const MicroReg doubled = variant >= 4 ? source : staged;
        MicroBuilder   builder(ctx);
        builder.emitLoadAddressAmcRegMem(doubled, MicroOpBits::B64, source, source, variant == 3 ? 2 : 1, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(result, doubled, MicroOp::Add, MicroOpBits::B64);
        if (variant == 1 || variant == 5)
            builder.emitLoadMemReg(stack, 16, doubled, MicroOpBits::B64);
        if (variant == 2)
        {
            const MicroLabelRef exit = builder.createLabel();
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.placeLabel(exit);
        }
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool folded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            folded |= ops && ops[0].reg == result && ops[1].reg == result &&
                      ops[2].reg == source && ops[5].valueU64 == 2;
        }
        const bool     foldable = variant == 0 || variant == 4;
        const uint32_t adds     = foldable ? 0u : variant == 5 ? 2u
                                                               : 1u;
        if (folded != foldable || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != adds)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CoalescesAddressCopyUsedByNextArithmetic)
{
    constexpr MicroReg result  = MicroReg::intReg(0);
    constexpr MicroReg input   = MicroReg::intReg(9);
    constexpr MicroReg other   = MicroReg::intReg(8);
    constexpr MicroReg scratch = MicroReg::intReg(10);
    for (const bool live : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressAmcRegMem(scratch, MicroOpBits::B32, result, input, 1, 0, MicroOpBits::B64);
        const auto address = builder.instructions().lastInstructionRef();
        builder.emitLoadRegReg(result, scratch, MicroOpBits::B32);
        const auto copy = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegReg(other, scratch, MicroOp::Add, MicroOpBits::B32);
        const auto arithmetic = builder.instructions().lastInstructionRef();
        if (live)
            builder.emitLoadMemReg(input, 0, scratch, MicroOpBits::B64);
        builder.emitLoadMemReg(input, 8, other, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const auto* lea      = builder.instructions().ptr(address);
        const auto* add      = builder.instructions().ptr(arithmetic);
        const auto  expected = live ? scratch : result;
        if (!lea || !add || lea->ops(builder.operands())[0].reg != expected ||
            add->ops(builder.operands())[1].reg != expected || (builder.instructions().ptr(copy) != nullptr) != live)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsIndexedAddressIntoNextLoad)
{
    constexpr MicroReg base    = MicroReg::intReg(8);
    constexpr MicroReg index   = MicroReg::intReg(9);
    constexpr MicroReg address = MicroReg::intReg(10);
    constexpr MicroReg other   = MicroReg::intReg(11);
    const MicroReg     stack   = CallConv::get(CallConvKind::Swag).stackPointer;

    // 0: the byte load overwrites the address; 1: the address stays live;
    // 2: a doubleword zero extension has no indexed encoding; 3: a plain load
    // into another register, the address dead after it.
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 2, 4, MicroOpBits::B64);
        if (variant == 0)
            builder.emitLoadZeroExtendRegMem(address, address, 3, MicroOpBits::B32, MicroOpBits::B8);
        else if (variant == 1)
            builder.emitLoadZeroExtendRegMem(other, address, 3, MicroOpBits::B32, MicroOpBits::B8);
        else if (variant == 2)
            builder.emitLoadZeroExtendRegMem(address, address, 3, MicroOpBits::B64, MicroOpBits::B32);
        else
            builder.emitLoadRegMem(other, address, 8, MicroOpBits::B64);
        builder.emitLoadMemReg(stack, 16, variant == 1 ? address : other, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const bool     expectFold = variant == 0 || variant == 3;
        const auto     indexedOp  = variant == 3 ? MicroInstrOpcode::LoadAmcRegMem : MicroInstrOpcode::LoadZeroExtAmcRegMem;
        const MicroReg result     = variant == 0 ? address : other;
        const uint64_t offset     = variant == 3 ? 12 : 7;
        bool           folded     = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != indexedOp)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            folded |= ops && ops[0].reg == result && ops[1].reg == base && ops[2].reg == index &&
                      ops[5].valueU64 == 2 && ops[6].valueU64 == offset;
        }
        if (folded != expectFold ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != (expectFold ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsMatchingByteSwapLoads)
{
    constexpr MicroReg base  = MicroReg::intReg(8);
    constexpr MicroReg index = MicroReg::intReg(9);
    constexpr MicroReg value = MicroReg::intReg(10);
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    for (const bool indexed : {false, true})
        for (const MicroOpBits bits : {MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
        {
            MicroBuilder builder(ctx);
            if (indexed)
                builder.emitLoadAmcRegMem(value, bits, base, index, 4, 5, MicroOpBits::B64);
            else
                builder.emitLoadRegMem(value, base, 5, bits);
            builder.emitOpUnaryReg(value, MicroOp::ByteSwap, bits);
            builder.emitLoadMemReg(stack, 16, value, bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            const auto folded = indexed ? MicroInstrOpcode::OpBinaryRegAmcMem : MicroInstrOpcode::OpBinaryRegMem;
            const bool narrow = bits == MicroOpBits::B16;
            if (Backend::Unittest::countOpcode(builder, folded) != (narrow ? 0u : 1u) ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryReg) != (narrow ? 1u : 0u))
                return Result::Error;

            for (const auto& inst : builder.instructions().view())
            {
                if (inst.op != folded)
                    continue;
                const auto* ops    = inst.ops(builder.operands());
                const auto  useDef = inst.collectUseDef(builder.operands(), &encoder);
                if (MicroPassHelpers::instructionActuallyDefinesCpuFlags(inst, ops) ||
                    std::ranges::contains(useDef.uses, value) || !std::ranges::contains(useDef.defs, value))
                    return Result::Error;
            }
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsIndexedVectorMemoryAcrossRegisterWork)
{
    constexpr MicroReg base    = MicroReg::intReg(8);
    constexpr MicroReg index   = MicroReg::intReg(9);
    constexpr MicroReg address = MicroReg::intReg(10);
    constexpr MicroReg result  = MicroReg::floatReg(0);
    constexpr MicroReg left    = MicroReg::floatReg(1);
    constexpr MicroReg right   = MicroReg::floatReg(2);
    const MicroReg     stack   = CallConv::get(CallConvKind::Swag).stackPointer;

    for (const bool store : {false, true})
        for (const bool clobber : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 2, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegRegReg(result, left, right, MicroOp::VecSub16, MicroOpBits::B128);
            if (clobber)
                builder.emitOpBinaryRegImm(index, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);

            if (store)
                builder.emitLoadMemReg(address, 5, result, MicroOpBits::B64);
            else
            {
                builder.emitVecUnaryRegMem(left, address, 5, MicroOp::VecWidenLoU8, MicroOpBits::B128);
                builder.emitLoadMemReg(stack, 16, left, MicroOpBits::B128);
                builder.emitLoadMemReg(stack, 32, result, MicroOpBits::B128);
            }
            if (clobber)
                builder.emitLoadMemReg(stack, 48, index, MicroOpBits::B64);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            const MicroInstrOpcode indexedOp = store ? MicroInstrOpcode::LoadAmcMemReg : MicroInstrOpcode::VecUnaryAmcRegMem;
            if (Backend::Unittest::countOpcode(builder, indexedOp) != (clobber ? 0u : 1u) ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != (clobber ? 1u : 0u))
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_KeepsIndexedAddressUnderNarrowLoad)
{
    constexpr MicroReg base    = MicroReg::intReg(8);
    constexpr MicroReg index   = MicroReg::intReg(9);
    constexpr MicroReg address = MicroReg::intReg(10);
    const MicroReg     stack   = CallConv::get(CallConvKind::Swag).stackPointer;

    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 2, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(address, address, 5, bits);
        builder.emitLoadMemReg(stack, 16, address, MicroOpBits::B64);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsSharedIndexedAddressWhenInputsStayLive)
{
    constexpr MicroReg base    = MicroReg::intReg(8);
    constexpr MicroReg index   = MicroReg::intReg(9);
    constexpr MicroReg address = MicroReg::intReg(10);
    constexpr MicroReg value   = MicroReg::intReg(11);
    constexpr MicroReg sum     = MicroReg::intReg(0);
    const MicroReg     stack   = CallConv::get(CallConvKind::Swag).stackPointer;

    for (const uint32_t variant : {0u, 1u, 2u})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 4, 0, MicroOpBits::B64);
        builder.emitLoadZeroExtendRegMem(value, address, 0, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(sum, value, MicroOp::Add, MicroOpBits::B64);
        if (variant == 1)
            builder.emitOpBinaryRegImm(base, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadZeroExtendRegMem(value, address, 1, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(sum, value, MicroOp::Add, MicroOpBits::B64);
        const MicroReg last = variant == 2 ? value : address;
        builder.emitLoadZeroExtendRegMem(last, address, 2, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(sum, last, MicroOp::Add, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadMemReg(stack, 8, address, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != (variant == 0 ? 0u : 1u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtAmcRegMem) != (variant == 0 ? 3u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsPointerAddIntoNextLoad)
{
    constexpr MicroReg table    = MicroReg::intReg(10);
    constexpr MicroReg position = MicroReg::intReg(11);
    constexpr MicroReg other    = MicroReg::intReg(9);
    const MicroReg     stack    = CallConv::get(CallConvKind::Swag).stackPointer;

    // 0: the load overwrites the pointer; 1: the advanced pointer stays live;
    // 2: a branch reads the add's flags; 3: a 32-bit add is not an address.
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegReg(table, position, MicroOp::Add, variant == 3 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitLoadZeroExtendRegMem(variant == 1 ? other : table, table, 5, MicroOpBits::B32, MicroOpBits::B8);
        if (variant == 2)
        {
            const MicroLabelRef exit = builder.createLabel();
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.placeLabel(exit);
        }
        builder.emitLoadMemReg(stack, 16, table, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool folded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadZeroExtAmcRegMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            folded |= ops && ops[0].reg == table && ops[1].reg == table && ops[2].reg == position &&
                      ops[5].valueU64 == 1 && ops[6].valueU64 == 5;
        }
        const bool     foldable = variant == 0 || variant == 4;
        const uint32_t adds     = foldable ? 0u : variant == 5 ? 2u
                                                               : 1u;
        if (folded != foldable || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != adds)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsTableAddressOverOneIndependentInstruction)
{
    enum class Shape
    {
        AddCopy,
        AddReadFlags,
        AddReadAddress,
        AddWriteIndex,
        AddLabel,
        AddCall,
        LeaLoad,
        LeaWriteIndex,
        LeaVolatile,
        LeaReadAddress,
        LeaPartialDefinition,
        LeaTwoFullDefinitions,
        LeaOpaqueExit,
    };

    constexpr std::array shapes = {Shape::AddCopy, Shape::AddReadFlags, Shape::AddReadAddress, Shape::AddWriteIndex, Shape::AddLabel, Shape::AddCall,
                                   Shape::LeaLoad, Shape::LeaWriteIndex, Shape::LeaVolatile, Shape::LeaReadAddress, Shape::LeaPartialDefinition, Shape::LeaTwoFullDefinitions, Shape::LeaOpaqueExit};
    constexpr MicroReg   table  = MicroReg::intReg(11);
    constexpr MicroReg   index  = MicroReg::intReg(9);
    constexpr MicroReg   value  = MicroReg::intReg(8);
    const MicroReg       stack  = CallConv::get(CallConvKind::Swag).stackPointer;
    for (const Shape shape : shapes)
    {
        MicroBuilder builder(ctx);
        const bool   subtract = shape >= Shape::LeaLoad;
        if (subtract)
        {
            builder.emitLoadAddressAmcRegMem(table, MicroOpBits::B64, table, index, 4, 0, MicroOpBits::B64);
            if (shape == Shape::LeaVolatile)
                builder.emitLoadVolatileRegMem(value, stack, 24, MicroOpBits::B32);
            else
                builder.emitLoadRegMem(shape == Shape::LeaWriteIndex ? index : value, stack, 24, MicroOpBits::B32);
            builder.emitOpBinaryRegMem(value, table, 0, MicroOp::Subtract, MicroOpBits::B32);
        }
        else
        {
            builder.emitOpBinaryRegReg(table, index, MicroOp::Add, MicroOpBits::B64);
            if (shape == Shape::AddLabel)
            {
                const auto label = builder.createLabel();
                builder.placeLabel(label);
            }
            else if (shape == Shape::AddCall)
                builder.emitCallReg(value, CallConvKind::Swag);
            else
                builder.emitLoadRegReg(shape == Shape::AddWriteIndex ? index : value, shape == Shape::AddReadAddress ? table : stack, MicroOpBits::B64);
            builder.emitLoadZeroExtendRegMem(table, table, 5, MicroOpBits::B32, MicroOpBits::B8);
        }

        if (shape == Shape::AddReadFlags)
            builder.emitSetCondReg(value, MicroCond::Below);
        if (shape == Shape::LeaReadAddress || shape == Shape::AddReadAddress)
            builder.emitLoadMemReg(stack, 16, subtract ? table : value, MicroOpBits::B64);
        if (shape == Shape::LeaPartialDefinition)
        {
            builder.emitLoadRegReg(table, value, MicroOpBits::B8);
            builder.emitLoadMemReg(stack, 16, table, MicroOpBits::B64);
        }
        if (shape == Shape::LeaTwoFullDefinitions)
        {
            const auto next = builder.createLabel();
            const auto done = builder.createLabel();
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, next);
            builder.emitLoadRegImm(table, ApInt(7, 32), MicroOpBits::B32);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
            builder.placeLabel(next);
            builder.emitLoadRegImm(table, ApInt(13, 64), MicroOpBits::B64);
            builder.placeLabel(done);
            builder.emitLoadMemReg(stack, 16, table, MicroOpBits::B64);
        }
        if (shape == Shape::LeaOpaqueExit)
            builder.emitJumpReg(index);
        builder.emitLoadMemReg(stack, 32, subtract ? value : table, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const auto indexed  = subtract ? MicroInstrOpcode::OpBinaryRegAmcMem : MicroInstrOpcode::LoadZeroExtAmcRegMem;
        const bool expected = shape == Shape::AddCopy || shape == Shape::LeaLoad || shape == Shape::LeaTwoFullDefinitions;
        uint32_t   matches  = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != indexed)
                continue;
            const auto* ops = inst.ops(builder.operands());
            if (subtract && (ops[0].reg != value || ops[3].opBits != MicroOpBits::B32 || ops[7].microOp != MicroOp::Subtract))
                return Result::Error;
            if (!subtract && (ops[0].reg != table || ops[3].opBits != MicroOpBits::B32 || ops[4].opBits != MicroOpBits::B8))
                return Result::Error;
            if (ops[1].reg != table || ops[2].reg != index || ops[5].valueU64 != (subtract ? 4u : 1u) ||
                ops[6].valueU64 != (subtract ? 0u : 5u))
                return Result::Error;
            ++matches;
        }
        if (matches != (expected ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedSubtractKeepsWidthAndCarry)
{
    const auto&        convention = CallConv::get(CallConvKind::C);
    const MicroReg     data       = convention.intArgRegs[0];
    const MicroReg     stack      = convention.stackPointer;
    constexpr MicroReg table      = MicroReg::intReg(11);
    constexpr MicroReg index      = MicroReg::intReg(9);
    constexpr MicroReg result     = MicroReg::intReg(0);
    constexpr MicroReg carry      = MicroReg::intReg(10);
    const uint32_t     known[]    = {0, 9, 0x8000'0000u, 0xffff'ffffu};
    for (const bool optimize : {false, true})
    {
        for (size_t offset = 0; offset < std::size(known); ++offset)
        {
            for (const uint32_t initial : known)
            {
                MicroBuilder builder(ctx);
                builder.emitOpBinaryRegImm(stack, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.emitLoadRegMem(table, data, 0, MicroOpBits::B64);
                builder.emitLoadRegMem(index, data, 8, MicroOpBits::B64);
                builder.emitLoadRegMem(carry, data, 16, MicroOpBits::B32);
                builder.emitLoadMemReg(stack, 8, carry, MicroOpBits::B32);
                builder.emitClearReg(carry, MicroOpBits::B32);
                builder.emitLoadAddressAmcRegMem(table, MicroOpBits::B64, table, index, 4, 0, MicroOpBits::B64);
                builder.emitLoadRegMem(result, stack, 8, MicroOpBits::B32);
                builder.emitOpBinaryRegMem(result, table, 0, MicroOp::Subtract, MicroOpBits::B32);
                builder.emitSetCondReg(carry, MicroCond::Below);
                builder.emitLoadMemReg(data, 24, result, MicroOpBits::B64);
                builder.emitLoadMemReg(data, 32, carry, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(stack, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitRet();
                if (optimize)
                {
                    X64Encoder encoder(ctx);
                    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegAmcMem) != 1)
                        return Result::Error;
                }

                uint64_t values[] = {reinterpret_cast<uintptr_t>(known), offset, initial, 0, 0};
                SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
                if (values[3] != static_cast<uint32_t>(initial - known[offset]) || values[4] != static_cast<uint64_t>(initial < known[offset]))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsFrameAddressPlusStackPointerIntoNextLoad)
{
    constexpr MicroReg table    = MicroReg::intReg(0);
    constexpr MicroReg position = MicroReg::intReg(10);
    const MicroReg     stack    = CallConv::get(CallConvKind::Swag).stackPointer;

    MicroBuilder builder(ctx);
    builder.emitLoadAddressRegMem(table, position, 0xFFFFFFFFFFFFFFFF, MicroOpBits::B64);
    builder.emitLoadRegReg(position, table, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(table, stack, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegMem(table, table, 0, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadMemReg(stack, 16, table, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    bool folded = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadZeroExtAmcRegMem)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        folded |= ops && ops[0].reg == table && ops[1].reg == stack && ops[2].reg == table &&
                  ops[5].valueU64 == 1 && ops[6].valueU64 == 0;
    }
    if (!folded || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
    {
        MicroPrinter::print(ctx, builder.instructions(), builder.operands(), MicroRegPrintMode::Concrete, &encoder, &builder);
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsPointerAddOfStackPointerIntoNextLoad)
{
    constexpr MicroReg table = MicroReg::intReg(10);
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;

    MicroBuilder builder(ctx);
    builder.emitOpBinaryRegReg(table, stack, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegMem(table, table, 5, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadMemReg(stack, 16, table, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    bool folded = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadZeroExtAmcRegMem)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        folded |= ops && ops[0].reg == table && ops[1].reg == stack && ops[2].reg == table &&
                  ops[5].valueU64 == 1 && ops[6].valueU64 == 5;
    }
    if (!folded || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsAddIntoFieldAddress)
{
    constexpr MicroReg object  = MicroReg::intReg(8);
    constexpr MicroReg address = MicroReg::intReg(10);
    constexpr MicroReg index   = MicroReg::intReg(11);
    constexpr MicroReg source  = MicroReg::intReg(2);
    const MicroReg     stack   = CallConv::get(CallConvKind::Swag).stackPointer;

    // 0: folds across an independent copy; 1: the middle reads the address;
    // 2: the middle rewrites the object; 3: a branch reads the add's flags.
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressRegMem(address, object, 0x98, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadRegReg(index, address, MicroOpBits::B32);
        else if (variant == 2)
            builder.emitLoadRegReg(object, source, MicroOpBits::B64);
        else
            builder.emitLoadRegReg(index, source, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(address, variant == 2 ? source : index, MicroOp::Add, MicroOpBits::B64);
        if (variant == 3)
        {
            const MicroLabelRef exit = builder.createLabel();
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.placeLabel(exit);
        }
        builder.emitLoadMemReg(stack, 16, address, MicroOpBits::B64);
        builder.emitLoadMemReg(stack, 24, object, MicroOpBits::B64);
        builder.emitLoadMemReg(stack, 32, index, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool folded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            folded |= ops && ops[0].reg == address && ops[1].reg == object && ops[2].reg == index &&
                      ops[5].valueU64 == 1 && ops[6].valueU64 == 0x98;
        }
        if (folded != (variant == 0) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != (variant == 0 ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsMaskedDoubleIntoScaledAddress)
{
    constexpr MicroReg value   = MicroReg::intReg(10);
    constexpr MicroReg pointer = MicroReg::intReg(8);
    const MicroReg     stack   = CallConv::get(CallConvKind::Swag).stackPointer;

    // 0: folds; 1: the mask leaves bit 31, so the doubling can wrap; 2: the
    // doubling is 64-bit; 3: a branch reads the final add's flags.
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(value, ApInt(variant == 1 ? 0x80000000u : 0xC0u, 32), MicroOp::And, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(value, value, MicroOp::Add, variant == 2 ? MicroOpBits::B64 : MicroOpBits::B32);
        builder.emitOpBinaryRegReg(value, pointer, MicroOp::Add, MicroOpBits::B64);
        if (variant == 3)
        {
            const MicroLabelRef exit = builder.createLabel();
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.placeLabel(exit);
        }
        builder.emitLoadMemReg(stack, 16, value, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool folded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            folded |= ops && ops[0].reg == value && ops[1].reg == pointer && ops[2].reg == value && ops[5].valueU64 == 2;
        }
        if (folded != (variant == 0) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != (variant == 0 ? 0u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsMaskedIndexIncrementOnlyWhenAddressIsIndependent)
{
    constexpr MicroReg index = MicroReg::intReg(13);
    constexpr MicroReg temp  = MicroReg::intReg(10);
    constexpr MicroReg base  = MicroReg::intReg(7);
    // Modes 4 and 5 mask on 32 bits with a register, as `(idx + 1) & (count - 1)` does;
    // the mask may not be the index itself.
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u})
    {
        MicroBuilder      builder(ctx);
        const MicroOpBits bits = mode >= 4 ? MicroOpBits::B32 : MicroOpBits::B64;
        builder.emitLoadAddressRegMem(temp, index, mode == 3 ? 2 : 1, bits);
        if (mode >= 4)
            builder.emitOpBinaryRegReg(temp, mode == 5 ? index : base, MicroOp::And, bits);
        else
            builder.emitOpBinaryRegMem(temp, mode == 1 ? index : base, 0x28, MicroOp::And, bits);
        builder.emitLoadRegReg(index, temp, bits);
        if (mode == 2)
            builder.emitLoadMemReg(MicroReg::intReg(4), 40, temp, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(4), 32, index, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool folded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpUnaryReg)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            folded |= ops && ops[0].reg == index && ops[1].opBits == bits && ops[2].microOp == MicroOp::Add;
        }
        if (folded != (mode == 0 || mode == 4))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ByteSubtractKeepsKnownZeroExtension)
{
    constexpr MicroReg value = MicroReg::intReg(10);
    constexpr MicroReg base  = MicroReg::intReg(7);
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u})
    {
        MicroBuilder builder(ctx);
        const auto   exit = builder.createLabel();
        if (mode == 1)
            builder.emitLoadRegMem(value, base, 0, MicroOpBits::B8);
        else
            builder.emitLoadZeroExtendRegMem(value, base, 0, MicroOpBits::B64, MicroOpBits::B8);
        if (mode == 5)
        {
            const MicroInstrRef oldLoad = builder.instructions().lastInstructionRef();
            const auto          indexed = MicroOperands::regAmc(value, base, MicroReg::intReg(8), MicroOpBits::B32, MicroOpBits::B8, 1, 0);
            builder.instructions().insertDerivedBefore(builder.operands(), oldLoad,
                                                       MicroInstrOpcode::LoadZeroExtAmcRegMem, indexed);
            builder.instructions().erase(oldLoad);
        }
        builder.emitCmpRegImm(value, ApInt(',', 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, exit);
        if (mode >= 3)
            builder.emitLoadAddressRegMem(mode == 4 ? value : MicroReg::intReg(8), base, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(value, ApInt('0', 64), MicroOp::Subtract,
                                   mode == 2 ? MicroOpBits::B32 : MicroOpBits::B8);
        builder.emitLoadZeroExtendRegReg(value, value, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
        builder.placeLabel(exit);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const uint32_t extensions = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg);
        if (extensions != (mode == 0 || mode == 3 || mode == 5 ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ByteLoadSubtractExtendsAtTheLoad)
{
    constexpr MicroReg value = MicroReg::intReg(10);
    constexpr MicroReg base  = MicroReg::intReg(7);
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B8, base, MicroReg::intReg(8), 1, 0, MicroOpBits::B64);
        if (mode == 2)
        {
            builder.emitLoadRegReg(MicroReg::intReg(9), value, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 16, MicroReg::intReg(9), MicroOpBits::B64);
        }
        builder.emitOpBinaryRegImm(value, ApInt('0', 64), MicroOp::Subtract,
                                   mode == 1 ? MicroOpBits::B32 : MicroOpBits::B8);
        builder.emitLoadZeroExtendRegReg(value, value, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const uint32_t extensions        = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg);
        const uint32_t indexedExtensions = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtAmcRegMem);
        if (extensions != (mode == 0 ? 0u : 1u) || indexedExtensions != (mode == 0 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop-carried product kept in its register: the copy out and back around a two-address
// multiply by a register constant goes, and the multiply runs where the value lives.
SWC_TEST_BEGIN(PostRAPeephole_MultiplyRoundTripThroughScratchRunsInPlace)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(2);
    constexpr MicroReg rdi = MicroReg::intReg(7);

    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(rdi, rax, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(rdi, rcx, MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitLoadRegReg(rax, rdi, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    // The copy left behind into the scratch register is dead, and dead-code elimination drops it.
    bool inPlace = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == rax)
            return Result::Error;
        if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops && ops[0].reg == rax && ops[1].reg == rcx && ops[3].microOp == MicroOp::MultiplySigned)
            inPlace = true;
    }
    if (!inPlace)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_MultiplyShiftResultUsesCopyDestination)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(2);

    MicroBuilder builder(ctx);
    builder.emitLoadRegImm(rax, ApInt(0xAAAAAAAB, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(rcx, rax, MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rcx, ApInt(33, 64), MicroOp::ShiftRight, MicroOpBits::B64);
    builder.emitLoadRegReg(rax, rcx, MicroOpBits::B32);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;

    bool retargetedMultiply = false;
    bool retargetedShift    = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops &&
            ops[0].reg == rax && ops[1].reg == rcx && ops[3].microOp == MicroOp::MultiplySigned)
            retargetedMultiply = true;
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops &&
            ops[0].reg == rax && ops[2].microOp == MicroOp::ShiftRight && ops[3].valueU64 == 33)
            retargetedShift = true;
    }
    if (!retargetedMultiply || !retargetedShift)
        return Result::Error;

    // A 31-bit shift can leave bit 32 set. Keep the narrowing copy that clears
    // the upper half instead of retargeting the 64-bit chain.
    MicroBuilder narrow(ctx);
    narrow.emitLoadRegImm(rax, ApInt(0xAAAAAAAB, 64), MicroOpBits::B64);
    narrow.emitOpBinaryRegReg(rcx, rax, MicroOp::MultiplySigned, MicroOpBits::B64);
    narrow.emitOpBinaryRegImm(rcx, ApInt(31, 64), MicroOp::ShiftRight, MicroOpBits::B64);
    narrow.emitLoadRegReg(rax, rcx, MicroOpBits::B32);
    narrow.emitRet();
    X64Encoder narrowEncoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(narrow, &narrowEncoder));
    return Backend::Unittest::countOpcode(narrow, MicroInstrOpcode::LoadRegReg) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_BooleanOrSelectUsesComparisonFlags)
{
    const MicroReg     rsp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg result  = MicroReg::intReg(0);
    constexpr MicroReg value   = MicroReg::intReg(2);
    constexpr MicroReg low     = MicroReg::intReg(3);
    constexpr MicroReg high    = MicroReg::intReg(8);
    constexpr MicroReg outside = MicroReg::intReg(9);

    MicroBuilder builder(ctx);
    builder.emitCmpRegReg(value, low, MicroOpBits::B32);
    builder.emitSetCondReg(result, MicroCond::Below);
    builder.emitCmpRegReg(value, high, MicroOpBits::B32);
    builder.emitSetCondReg(value, MicroCond::Above);
    builder.emitOpBinaryRegReg(result, value, MicroOp::Or, MicroOpBits::B8);
    builder.emitLoadRegMem(result, rsp, 40, MicroOpBits::B32);
    builder.emitLoadCondRegReg(result, outside, MicroCond::NotEqual, MicroOpBits::B32);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_Nop_Erased)
{
    MicroBuilder builder(ctx);
    builder.emitNop();
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Nop) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte or word reload changes only the low part of the physical register.
// It cannot prove the previous full-width immediate dead after its first store.
SWC_TEST_BEGIN(PostRAPeephole_ImmediateSurvivesPartialRedefinition)
{
    const MicroReg     base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value       = MicroReg::intReg(8);
    constexpr uint64_t original    = 0x12345678;
    constexpr uint64_t replacement = 0xABCDEFFEDCBA9876;
    bool               valid       = true;
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool optimize : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(value, ApInt(0x55555555, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(value, ApInt(original, 64), MicroOpBits::B64);
            builder.emitLoadMemReg(base, 0, value, MicroOpBits::B64);
            builder.emitLoadRegMem(value, base, 16, bits);
            builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
            builder.emitRet();

            uint64_t values[] = {0, 0, replacement};
            SWC_RESULT(executeForwardingCase(ctx, builder, values, optimize));
            const uint64_t mask     = getBitsMask(bits);
            const uint64_t expected = getNumBits(bits) < 32 ? (original & ~mask) | (replacement & mask) : replacement & mask;
            if (values[0] != original || values[1] != expected)
            {
                Logger::print(ctx, std::format("[partial-redefinition] bits={} optimized={} stores={:X},{:X} expected={:X},{:X}\n", getNumBits(bits), optimize, values[0], values[1], original, expected));
                valid = false;
            }
            if (optimize && getNumBits(bits) >= 32 && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) == 0)
                valid = false;
        }
    }
    return valid ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A narrow immediate does not describe the upper bits carried by a wider
// consumer. A dword producer does describe the whole value, through zeroing.
SWC_TEST_BEGIN(PostRAPeephole_ImmediateForwardingRespectsProducerWidth)
{
    const MicroReg     base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value       = MicroReg::intReg(8);
    constexpr uint64_t original    = 0x12345678;
    constexpr uint64_t replacement = 0x76;
    bool               valid       = true;
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const MicroOpBits readBits : {bits, MicroOpBits::B64})
        {
            for (const bool optimize : {false, true})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegImm(value, ApInt(original, 64), MicroOpBits::B64);
                builder.emitLoadRegImm(value, ApInt(replacement, getNumBits(bits)), bits);
                builder.emitLoadMemReg(base, 0, value, readBits);
                builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
                builder.emitRet();

                uint64_t values[] = {0};
                SWC_RESULT(executeForwardingCase(ctx, builder, values, optimize));
                const uint64_t fullValue = getNumBits(bits) < 32 ? (original & ~getBitsMask(bits)) | replacement : replacement;
                const uint64_t expected  = fullValue & getBitsMask(readBits);
                if (values[0] != expected)
                {
                    Logger::print(ctx, std::format("[producer-width] bits={} optimized={} store={:X} expected={:X}\n", getNumBits(bits), optimize, values[0], expected));
                    valid = false;
                }
                if (optimize && (readBits == bits || getNumBits(bits) >= 32) && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) == 0)
                    valid = false;
            }
        }
    }
    return valid ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Retargeting a producer into the copy destination must preserve source bits
// that a later partial write leaves observable through a full-width store.
SWC_TEST_BEGIN(PostRAPeephole_CopyProducerSurvivesPartialRedefinition)
{
    const MicroReg     base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value       = MicroReg::intReg(8);
    constexpr MicroReg copied      = MicroReg::intReg(9);
    constexpr uint64_t original    = 0x12345678;
    constexpr uint64_t replacement = 0xABCDEFFEDCBA9876;
    bool               valid       = true;
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool optimize : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(value, ApInt(0x55555555, 64), MicroOpBits::B64);
            builder.emitLoadRegMem(value, base, 24, MicroOpBits::B64);
            builder.emitLoadRegReg(copied, value, MicroOpBits::B64);
            builder.emitLoadRegMem(value, base, 16, bits);
            builder.emitLoadMemReg(base, 0, copied, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
            builder.emitRet();

            uint64_t values[] = {0, 0, replacement, original};
            SWC_RESULT(executeForwardingCase(ctx, builder, values, optimize));
            const uint64_t mask     = getBitsMask(bits);
            const uint64_t expected = getNumBits(bits) < 32 ? (original & ~mask) | (replacement & mask) : replacement & mask;
            if (values[0] != original || values[1] != expected)
            {
                Logger::print(ctx, std::format("[copy-partial-redefinition] bits={} optimized={} stores={:X},{:X} expected={:X},{:X}\n", getNumBits(bits), optimize, values[0], values[1], original, expected));
                valid = false;
            }
            if (optimize && getNumBits(bits) >= 32 && hasLoadRegReg(builder, copied, value))
                valid = false;
        }
    }
    return valid ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DoesNotForwardFromStoreClaimedByImmediateFold)
{
    const MicroReg     base = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg rbx  = MicroReg::intReg(3);
    constexpr MicroReg r9   = MicroReg::intReg(9);

    MicroBuilder builder(ctx);
    builder.emitLoadRegImm(rbx, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadMemReg(base, 24, rbx, MicroOpBits::B64);
    builder.emitLoadRegMem(r9, base, 24, MicroOpBits::B64);
    builder.emitLoadRegImm(rbx, ApInt(9, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    if (hasLoadRegReg(builder, r9, rbx))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CopyForward_DoesNotCrossClaimedStoreReload)
{
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg rax   = MicroReg::intReg(0);
    constexpr MicroReg rcx   = MicroReg::intReg(2);
    constexpr MicroReg r14   = MicroReg::intReg(14);
    constexpr MicroReg r15   = MicroReg::intReg(15);

    MicroBuilder builder(ctx);
    builder.emitLoadMemReg(stack, 24, r14, MicroOpBits::B64);
    builder.emitLoadRegReg(rax, r15, MicroOpBits::B64);
    builder.emitLoadRegMem(rcx, stack, 24, MicroOpBits::B64);
    builder.emitLoadRegReg(r14, rax, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (!hasLoadRegReg(builder, rcx, r14))
        return Result::Error;
    if (!hasLoadRegReg(builder, r14, rax))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ErasesStoreOverwrittenBeforeMemoryAccess)
{
    const MicroReg     base = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg r8   = MicroReg::intReg(8);
    constexpr MicroReg r9   = MicroReg::intReg(9);

    MicroBuilder builder(ctx);
    builder.emitLoadMemReg(base, 16, r8, MicroOpBits::B16);
    builder.emitOpBinaryRegImm(r8, ApInt(1, 16), MicroOp::Add, MicroOpBits::B16);
    builder.emitLoadMemReg(base, 16, r9, MicroOpBits::B16);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DoesNotEraseOverwrittenNonFrameStore)
{
    constexpr MicroReg base = MicroReg::intReg(12);
    constexpr MicroReg r8   = MicroReg::intReg(8);
    constexpr MicroReg r9   = MicroReg::intReg(9);

    MicroBuilder builder(ctx);
    builder.emitLoadMemReg(base, 16, r8, MicroOpBits::B16);
    builder.emitOpBinaryRegImm(r8, ApInt(1, 16), MicroOp::Add, MicroOpBits::B16);
    builder.emitLoadMemReg(base, 16, r9, MicroOpBits::B16);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ErasesOwnStoreReloadOnConditionalFallthrough)
{
    const MicroReg     base = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg r8   = MicroReg::intReg(8);

    MicroBuilder        builder(ctx);
    const MicroLabelRef doneLabel = builder.createLabel();
    builder.emitLoadMemReg(base, 24, r8, MicroOpBits::B16);
    builder.emitCmpRegImm(r8, ApInt(0, 16), MicroOpBits::B16);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);
    builder.emitLoadRegMem(r8, base, 24, MicroOpBits::B16);
    builder.placeLabel(doneLabel);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A register reloaded from a frame home and stored back unchanged writes what
// the home holds. A change to the register in between, or a call, keeps the store.
SWC_TEST_BEGIN(PostRAPeephole_ErasesStoreOfReloadedValue)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        const MicroReg     base = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg r8   = MicroReg::intReg(8);
        constexpr MicroReg r9   = MicroReg::intReg(9);

        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(r8, base, 40, MicroOpBits::B64);
        builder.emitLoadRegMem(r9, r8, 8, MicroOpBits::B64);
        if (mode == 1)
            builder.emitOpBinaryRegImm(r8, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (mode == 2)
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitLoadMemReg(base, 40, r8, MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitLoadRegMem(r8, base, 40, MicroOpBits::B64);
        builder.emitLoadMemReg(r8, 0, r9, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != (mode == 0 ? 1u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ForwardsStoredValueToReload)
{
    const MicroReg     base = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg r8   = MicroReg::intReg(8);
    constexpr MicroReg r9   = MicroReg::intReg(9);

    MicroBuilder builder(ctx);
    builder.emitLoadMemReg(base, 24, r8, MicroOpBits::B16);
    builder.emitCmpRegImm(r8, ApInt(0, 16), MicroOpBits::B16);
    builder.emitLoadRegMem(r9, base, 24, MicroOpBits::B16);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    if (!hasLoadRegReg(builder, r9, r8))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ForwardsStoredValueIntoIntegerArithmetic)
{
    constexpr MicroReg accumulator = MicroReg::intReg(0);
    constexpr MicroReg stored      = MicroReg::intReg(2);
    constexpr MicroReg base        = MicroReg::intReg(12);
    constexpr MicroReg otherBase   = MicroReg::intReg(13);
    enum class Change : uint8_t
    {
        None,
        Overwrite,
        MoveBase,
        ChangeValue,
        WidenRead,
        Branch,
    };

    for (const auto change : {Change::None, Change::Overwrite, Change::MoveBase, Change::ChangeValue, Change::WidenRead, Change::Branch})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadMemReg(base, 16, stored, MicroOpBits::B32);
        builder.emitOpBinaryRegImm(accumulator, ApInt(3, 32), MicroOp::ShiftLeft, MicroOpBits::B32);
        if (change == Change::Overwrite)
            builder.emitLoadMemImm(otherBase, 0, ApInt(5, 32), MicroOpBits::B32);
        if (change == Change::MoveBase)
            builder.emitLoadRegReg(base, otherBase, MicroOpBits::B64);
        if (change == Change::ChangeValue)
            builder.emitOpBinaryRegImm(stored, ApInt(3, 32), MicroOp::Add, MicroOpBits::B32);

        const auto label = builder.createLabel();
        if (change == Change::Branch)
            builder.placeLabel(label);

        const auto readWidth = change == Change::WidenRead ? MicroOpBits::B64 : MicroOpBits::B32;
        builder.emitOpBinaryRegMem(accumulator, base, 16, MicroOp::Add, readWidth);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 1)
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != (change == Change::None ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CopyForward_StopsAtEncoderImplicitDef)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rdx = MicroReg::intReg(3);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    constexpr MicroReg r9  = MicroReg::intReg(9);
    constexpr MicroReg r12 = MicroReg::intReg(12);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(r9, r12, 0, MicroOpBits::B64);
    builder.emitLoadRegImm(rax, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(r8, ApInt(11, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(rax, r8, MicroOp::MultiplyUnsigned, MicroOpBits::B64);
    builder.emitLoadRegReg(rdx, r9, MicroOpBits::B64);
    builder.emitLoadRegMem(r9, r12, 8, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (!hasLoadRegReg(builder, rdx, r9))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPassHelpers_PhysicalLivenessReuseReplacesInstructionEffectsAndExitRoots)
{
    using MicroPassHelpers::MicroPhysLiveness;
    const CallConv&   conv = CallConv::get(CallConvKind::WindowsX64);
    MicroPhysLiveness reused;
    const std::array  bodyLengths = {12u, 0u, 20u, 20u};
    for (uint32_t round = 0; round < bodyLengths.size(); ++round)
    {
        MicroBuilder builder(ctx);
        for (uint32_t i = 0; i < bodyLengths[round]; ++i)
        {
            if (i == 0)
            {
                if (round % 2 == 0)
                    builder.emitCallReg(conv.intReturn, CallConvKind::WindowsX64);
                else
                    builder.emitNop();
            }
            else if (round % 2 == 0)
                builder.emitLoadRegReg(MicroReg::intReg(8), MicroReg::intReg(9), MicroOpBits::B64);
            else
                builder.emitLoadRegReg(MicroReg::floatReg(8), MicroReg::floatReg(9), MicroOpBits::B64);
        }
        builder.emitRet();

        MicroPassContext passCtx;
        passCtx.builder                 = &builder;
        passCtx.instructions            = &builder.instructions();
        passCtx.operands                = &builder.operands();
        passCtx.callConvKind            = CallConvKind::WindowsX64;
        passCtx.usesIntReturnRegOnRet   = round == 0 || round == 2;
        passCtx.usesFloatReturnRegOnRet = round == 0 || round == 3;
        MicroPassHelpers::computePhysicalLiveness(reused, passCtx);
        MicroPhysLiveness fresh;
        MicroPassHelpers::computePhysicalLiveness(fresh, passCtx);
        if (!reused.valid || !fresh.valid || reused.useDefs.size() != bodyLengths[round] + 1 ||
            reused.liveIn != fresh.liveIn || reused.liveOut != fresh.liveOut)
            return Result::Error;
        for (size_t i = 0; i < reused.useDefs.size(); ++i)
        {
            const auto& actual   = reused.useDefs[i];
            const auto& expected = fresh.useDefs[i];
            if (actual.isCall != expected.isCall || actual.uses != expected.uses || actual.defs != expected.defs)
                return Result::Error;

            // The compact analysis must retain every physical effect reported
            // by the generic collector, including implicit call registers.
            const auto       ref = builder.controlFlowGraph().instructionRefs()[i];
            MicroInstrUseDef generic;
            builder.instructions().ptr(ref)->collectUseDef(generic, builder.operands(), nullptr);
            if (actual.isCall != generic.isCall)
                return Result::Error;
            for (uint32_t index = 0; index < MicroPhysLiveness::K_FLOAT_BIT_BASE; ++index)
            {
                for (const auto reg : {MicroReg::intReg(index), MicroReg::floatReg(index)})
                {
                    if (actual.usesReg(reg) != (std::ranges::find(generic.uses, reg) != generic.uses.end()) ||
                        actual.definesReg(reg) != (std::ranges::find(generic.defs, reg) != generic.defs.end()))
                        return Result::Error;
                }
            }
        }

        uint64_t exitRoots = (1ull << MicroPhysLiveness::bitOf(conv.stackPointer)) |
                             (1ull << MicroPhysLiveness::bitOf(conv.framePointer));
        for (const MicroReg reg : conv.intPersistentRegs)
            exitRoots |= 1ull << MicroPhysLiveness::bitOf(reg);
        for (const MicroReg reg : conv.floatPersistentRegs)
            exitRoots |= 1ull << MicroPhysLiveness::bitOf(reg);
        if (passCtx.usesIntReturnRegOnRet)
            exitRoots |= 1ull << MicroPhysLiveness::bitOf(conv.intReturn);
        if (passCtx.usesFloatReturnRegOnRet)
            exitRoots |= 1ull << MicroPhysLiveness::bitOf(conv.floatReturn);
        if (reused.liveOut.back() != exitRoots || reused.liveIn.back() != exitRoots)
            return Result::Error;

        // A jump to an unknown address defeats the analysis. The failed request must not expose
        // the previously valid result.
        MicroBuilder opaqueBuilder(ctx);
        opaqueBuilder.emitJumpReg(conv.intReturn);
        MicroPassContext opaqueCtx = passCtx;
        opaqueCtx.builder          = &opaqueBuilder;
        opaqueCtx.instructions     = &opaqueBuilder.instructions();
        opaqueCtx.operands         = &opaqueBuilder.operands();
        MicroPassHelpers::computePhysicalLiveness(reused, opaqueCtx);
        if (reused.valid || !reused.isLiveOut(0, conv.intReturn))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPassHelpers_CombinedFreshIndicesMatchSingleClassBounds)
{
    MicroBuilder     builder(ctx);
    MicroPassContext passCtx;
    passCtx.instructions = &builder.instructions();
    passCtx.operands     = &builder.operands();
    const auto matches   = [&](uint32_t expectedInt, uint32_t expectedFloat) {
        uint32_t nextInt   = 42;
        uint32_t nextFloat = 43;
        MicroPassHelpers::computeNextVirtualRegIndices(passCtx, nextInt, nextFloat);
        return nextInt == expectedInt && nextFloat == expectedFloat &&
               nextInt == MicroPassHelpers::computeNextVirtualIntRegIndex(passCtx) &&
               nextFloat == MicroPassHelpers::computeNextVirtualFloatRegIndex(passCtx);
    };
    if (!matches(1, 1))
        return Result::Error;

    builder.emitLoadRegReg(MicroReg::virtualIntReg(123456), MicroReg::intReg(MicroReg::K_MAX_INDEX), MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualFloatReg(345678), MicroReg::floatReg(3), MicroOpBits::B64);
    if (!matches(123457, 345679))
        return Result::Error;

    passCtx.builder = &builder;
    builder.addVirtualRegForbiddenPhysReg(MicroReg::virtualIntReg(900000), MicroReg::intReg(10));
    builder.addVirtualRegForbiddenPhysReg(MicroReg::virtualFloatReg(950000), MicroReg::floatReg(3));
    // Only integer allocation observes the builder's hint, including virtuals
    // that have restrictions but do not yet appear in the instruction stream.
    if (!matches(900001, 345679))
        return Result::Error;
    builder.addVirtualRegForbiddenPhysReg(MicroReg::virtualIntReg(MicroReg::K_MAX_INDEX), MicroReg::intReg(10));
    if (!matches(MicroReg::K_MAX_INDEX, 345679))
        return Result::Error;

    passCtx.builder = nullptr;
    builder.emitLoadRegReg(MicroReg::virtualIntReg(MicroReg::K_MAX_INDEX - 1), MicroReg::intReg(10), MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualFloatReg(MicroReg::K_MAX_INDEX), MicroReg::floatReg(3), MicroOpBits::B64);
    if (!matches(MicroReg::K_MAX_INDEX, MicroReg::K_MAX_INDEX))
        return Result::Error;
    builder.emitLoadRegReg(MicroReg::virtualIntReg(MicroReg::K_MAX_INDEX), MicroReg::intReg(10), MicroOpBits::B64);
    if (!matches(MicroReg::K_MAX_INDEX, MicroReg::K_MAX_INDEX))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Legalize_LateMixedIssuesPreserveScratchNames)
{
    constexpr auto r8   = MicroReg::intReg(8);
    constexpr auto r9   = MicroReg::intReg(9);
    constexpr auto r10  = MicroReg::intReg(10);
    constexpr auto xmm3 = MicroReg::floatReg(3);
    constexpr auto xmm4 = MicroReg::floatReg(4);
    for (const bool floatFirst : {false, true})
    {
        MicroBuilder builder(ctx);
        for (uint32_t i = 0; i < 24; ++i)
            builder.emitNop();
        for (uint32_t pair = 0; pair < 2; ++pair)
        {
            for (uint32_t kind = 0; kind < 2; ++kind)
            {
                if ((kind == 0) == floatFirst)
                    builder.emitOpBinaryMemReg(r10, pair * 8, xmm3, MicroOp::FloatAdd, MicroOpBits::B64);
                else
                    builder.emitOpBinaryRegImm(pair == 0 ? r8 : r9, ApInt(0x123456789ABCDEF0ull, 64), MicroOp::Add, MicroOpBits::B64);
            }
        }
        // Both maxima occur after every issue, regardless of which register
        // file needs the first scratch. Repeated issues must advance each file.
        builder.emitLoadRegReg(MicroReg::virtualIntReg(1000), r10, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::virtualFloatReg(2000), xmm4, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runLegalizePass(builder, encoder));
        const auto& exclusions = builder.virtualRegForbiddenPhysRegs();
        if (exclusions.size() != 4)
            return Result::Error;
        for (uint32_t pair = 0; pair < 2; ++pair)
        {
            const auto intScratch   = MicroReg::virtualIntReg(1001 + pair);
            const auto floatScratch = MicroReg::virtualFloatReg(2001 + pair);
            if (!exclusions.contains(intScratch) || !exclusions.contains(floatScratch))
                return Result::Error;
            if (!hasBinaryRegRegDst(builder, floatScratch, MicroOp::FloatAdd, MicroOpBits::B64))
                return Result::Error;

            bool foundIntUse = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::OpBinaryRegReg)
                    continue;
                const auto* ops = inst.ops(builder.operands());
                if (ops[0].reg == (pair == 0 ? r8 : r9) && ops[1].reg == intScratch && ops[3].microOp == MicroOp::Add)
                    foundIntUse = true;
            }
            if (!foundIntUse)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Legalize_ScratchExcludesFirstReadsInAbiOrder)
{
    constexpr MicroReg r8   = MicroReg::intReg(8);
    constexpr MicroReg r9   = MicroReg::intReg(9);
    constexpr MicroReg r10  = MicroReg::intReg(10);
    constexpr MicroReg r11  = MicroReg::intReg(11);
    constexpr MicroReg r12  = MicroReg::intReg(12);
    constexpr MicroReg xmm3 = MicroReg::floatReg(3);
    constexpr MicroReg xmm4 = MicroReg::floatReg(4);
    const MicroReg     sp   = CallConv::get(CallConvKind::Swag).stackPointer;
    MicroBuilder       builder(ctx);
    builder.emitNop();
    builder.emitOpBinaryRegImm(r8, ApInt(0x123456789ABCDEF0ull, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(r10, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(r12, r9, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(MicroReg::intReg(0), r9, MicroOp::DivideUnsigned, MicroOpBits::B64);
    builder.emitLoadRegReg(xmm4, xmm3, MicroOpBits::B64);
    builder.emitLoadRegImm(r11, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0, r11, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 8, r12, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runLegalizePass(builder, encoder));

    const auto& exclusions = builder.virtualRegForbiddenPhysRegs();
    if (exclusions.size() != 1)
        return Result::Error;
    const auto& regs = exclusions.begin()->second;
    // r10's read-modify-write needs its incoming value. r11/r12/xmm4 have
    // a definition first. r9 precedes r10 in ABI order despite the read order.
    // Division also consumes RDX implicitly through the encoder use/def contract.
    const MicroReg expected[] = {r8, MicroReg::intReg(0), MicroReg::intReg(3), r9, r10, xmm3};
    if (regs.size() != std::size(expected))
        return Result::Error;
    for (uint32_t i = 0; i < regs.size(); ++i)
    {
        if (regs[i] != expected[i])
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Legalize_ScratchExclusionsStopBeforeBarrierUses)
{
    constexpr MicroReg r8 = MicroReg::intReg(8);
    constexpr MicroReg r9 = MicroReg::intReg(9);
    for (const MicroInstrOpcode barrier : {MicroInstrOpcode::Label, MicroInstrOpcode::JumpCond, MicroInstrOpcode::CallIndirect})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef target = builder.createLabel();
        builder.emitOpBinaryRegImm(r8, ApInt(0x123456789ABCDEF0ull, 64), MicroOp::Add, MicroOpBits::B64);
        if (barrier == MicroInstrOpcode::Label)
            builder.placeLabel(target);
        else if (barrier == MicroInstrOpcode::JumpCond)
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, target);
        else
            builder.emitCallReg(r9, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(r9, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (barrier == MicroInstrOpcode::JumpCond)
            builder.placeLabel(target);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runLegalizePass(builder, encoder));

        const auto& exclusions = builder.virtualRegForbiddenPhysRegs();
        if (exclusions.size() != 1)
            return Result::Error;
        const auto& regs = exclusions.begin()->second;
        // Even the call's target and implicit ABI arguments are behind the barrier.
        if (regs.size() != 1 || regs[0] != r8)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Legalize_DoesNotPreserveDeadShiftRegisterAcrossJump)
{
    constexpr MicroReg rcx = MicroReg::intReg(2);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    constexpr MicroReg r9  = MicroReg::intReg(9);

    MicroBuilder        builder(ctx);
    const MicroLabelRef doneLabel = builder.createLabel();
    builder.emitLoadRegImm(rcx, ApInt(1, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(r8, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(r9, ApInt(3, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(r8, r9, MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
    builder.placeLabel(doneLabel);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runLegalizePass(builder, encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    if (!hasLoadRegReg(builder, rcx, r9))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Legalize_RewritesB8SignedMultiplyRegMemToRax)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r10 = MicroReg::intReg(10);
    constexpr MicroReg r14 = MicroReg::intReg(14);

    MicroBuilder builder(ctx);
    builder.emitOpBinaryRegMem(r14, r10, 0, MicroOp::MultiplySigned, MicroOpBits::B8);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runLegalizePass(builder, encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != 0)
        return Result::Error;
    if (!hasBinaryRegRegDst(builder, rax, MicroOp::MultiplySigned, MicroOpBits::B8))
        return Result::Error;
    if (!hasLoadRegReg(builder, r14, rax))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Legalize_ClearsPositiveFloatZero)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const MicroReg dst : {MicroReg::floatReg(2), MicroReg::virtualFloatReg(1)})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(dst, ApInt(0, 64), bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runLegalizePass(builder, encoder));

            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 1 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0 ||
                !builder.codeRelocations().empty())
                return Result::Error;

            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::ClearReg)
                    continue;
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (ops[0].reg != dst || ops[1].opBits != bits)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Legalize_KeepsNonzeroFloatBitsAndAddresses)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t negativeZero = bits == MicroOpBits::B32 ? 0x80000000ULL : 0x8000000000000000ULL;
        for (const uint64_t value : {negativeZero, uint64_t{1}})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(MicroReg::floatReg(2), ApInt(value, 64), bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runLegalizePass(builder, encoder));

            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
                return Result::Error;
        }
    }

    MicroBuilder builder(ctx);
    builder.emitLoadRegPtrImm(MicroReg::floatReg(2), 0);
    builder.emitLoadRegDataSegmentReloc(MicroReg::floatReg(3), DataSegmentKind::GlobalZero, 0);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runLegalizePass(builder, encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrImm) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A memory-destination operation on virtual registers reaches the encoder as
// it is: legalization used to read a virtual register as "not an integer" and
// rewrite every such form back into a load, a register operation and a store.
SWC_TEST_BEGIN(Legalize_KeepsMemoryDestinationAdd)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);

    MicroBuilder builder(ctx);
    builder.emitOpBinaryMemReg(base, 8, value, MicroOp::Add, MicroOpBits::B32);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runLegalizePass(builder, encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The atomic exchange in particular: its register rewrite is a plain
// read-modify-write, so it must stay `xchg [mem], reg`.
SWC_TEST_BEGIN(Legalize_KeepsMemoryExchange)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);

    MicroBuilder builder(ctx);
    builder.emitOpBinaryMemReg(base, 0, value, MicroOp::Exchange, MicroOpBits::B32);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runLegalizePass(builder, encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DoesNotForwardB8SignedMultiplyImmediate)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegImm(r8, ApInt(2, 64), MicroOpBits::B8);
    builder.emitOpBinaryRegReg(rax, r8, MicroOp::MultiplySigned, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScaledIndexAbsorbsBaseAddition)
{
    const MicroReg     buffer = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg base   = MicroReg::intReg(8);
    constexpr MicroReg index  = MicroReg::intReg(9);
    constexpr MicroReg result = MicroReg::intReg(10);
    constexpr MicroReg scaled = MicroReg::intReg(11);
    constexpr MicroReg flags  = MicroReg::intReg(0);
    for (const MicroOpBits width : {MicroOpBits::B32, MicroOpBits::B64})
        for (const uint64_t scale : {2ull, 4ull, 8ull})
            for (uint32_t control = 0; control < 4; ++control)
            {
                std::array<uint64_t, 5> expected{};
                for (const bool optimize : {false, true})
                {
                    MicroBuilder   builder(ctx);
                    const MicroReg actualIndex = control == 3 ? result : index;
                    builder.emitLoadRegMem(base, buffer, 24, width);
                    builder.emitLoadRegMem(index, buffer, 32, width);
                    builder.emitLoadRegReg(result, base, width);
                    builder.emitLoadAddressAmcRegMem(scaled, width, MicroReg::noBase(), actualIndex, scale, static_cast<uint64_t>(-32), MicroOpBits::B64);
                    builder.emitOpBinaryRegReg(result, scaled, MicroOp::Add, width);
                    if (control == 1)
                        builder.emitSetCondReg(flags, MicroCond::Overflow);
                    builder.emitLoadMemReg(buffer, 0, result, MicroOpBits::B64);
                    if (control == 1)
                        builder.emitLoadMemReg(buffer, 8, flags, MicroOpBits::B8);
                    if (control == 2)
                        builder.emitLoadMemReg(buffer, 16, scaled, MicroOpBits::B64);
                    builder.emitRet();

                    std::array<uint64_t, 5> values{0, 0, 0, 0x7FFFFFFFFFFFFFFF, 33};
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                    if (!optimize)
                        expected = values;
                    else
                    {
                        const uint32_t adds = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg);
                        if (values != expected || (control != 3 && adds != (control == 1 || control == 2 ? 1u : 0u)))
                        {
                            Logger::print(ctx, std::format("[scaled-address] width={} scale={} control={} valuesMatch={} adds={}\n", getNumBits(width), scale, control, values == expected, adds));
                            return Result::Error;
                        }
                    }
                }
            }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FoldsConstantMultiplyDestination)
{
    struct Case
    {
        MicroOpBits literalBits;
        MicroOpBits multiplyBits;
        uint64_t    literal;
        bool        folds;
    };
    constexpr Case cases[] = {
        {MicroOpBits::B32, MicroOpBits::B32, 77, true},
        {MicroOpBits::B32, MicroOpBits::B32, 0x7FFFFFFF, true},
        {MicroOpBits::B32, MicroOpBits::B64, 0x80000000, false},
        {MicroOpBits::B64, MicroOpBits::B64, 0xFFFFFFFF80000000, true},
        {MicroOpBits::B64, MicroOpBits::B64, 0x7FFFFFFFFFFFFFFF, false},
        {MicroOpBits::B16, MicroOpBits::B32, 29, false},
    };

    const MicroReg     buffer   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg product  = MicroReg::intReg(8);
    constexpr MicroReg factor   = MicroReg::intReg(9);
    constexpr MicroReg overflow = MicroReg::intReg(10);
    for (const Case& test : cases)
    {
        std::array<uint64_t, 3> expected{};
        for (const bool optimize : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(product, ApInt(0xABCD1234, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(product, ApInt(test.literal, getNumBits(test.literalBits)), test.literalBits);
            builder.emitLoadZeroExtendRegMem(factor, buffer, 16, test.multiplyBits, MicroOpBits::B16);
            builder.emitOpBinaryRegReg(product, factor, MicroOp::MultiplySigned, test.multiplyBits);
            builder.emitSetCondReg(overflow, MicroCond::Overflow);
            builder.emitLoadMemReg(buffer, 0, product, MicroOpBits::B64);
            builder.emitLoadMemReg(buffer, 8, overflow, MicroOpBits::B8);
            builder.emitRet();

            std::array<uint64_t, 3> values{0, 0, 3};
            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
            if (!optimize)
                expected = values;
            else if (values != expected ||
                     Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegImm) != (test.folds ? 1u : 0u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// An integer reload consumed once by an addition folds into the addition's
// memory operand, the way float reloads already do.
SWC_TEST_BEGIN(PostRAPeephole_FoldsIntegerReloadIntoBinary)
{
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg rax   = MicroReg::intReg(0);
    constexpr MicroReg r8    = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(r8, stack, 16, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(rax, r8, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegImm(r8, ApInt(1, 64), MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The reloaded register is read again after the consumer: the load stays.
SWC_TEST_BEGIN(PostRAPeephole_KeepsIntegerReloadReadAfterConsumer)
{
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg rax   = MicroReg::intReg(0);
    constexpr MicroReg r8    = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(r8, stack, 16, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(rax, r8, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(stack, 24, r8, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A reload compared on the left folds into `cmp [mem], reg`.
SWC_TEST_BEGIN(PostRAPeephole_FoldsIntegerReloadIntoCompare)
{
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg rax   = MicroReg::intReg(0);
    constexpr MicroReg rcx   = MicroReg::intReg(2);
    constexpr MicroReg r8    = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(r8, stack, 16, MicroOpBits::B32);
    builder.emitCmpRegReg(r8, rax, MicroOpBits::B32);
    builder.emitSetCondReg(rcx, MicroCond::Below);
    builder.emitLoadRegImm(r8, ApInt(1, 64), MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The byte multiply reads memory through rax alone; the fold would only hand
// the encoder a legalization nothing runs any more.
SWC_TEST_BEGIN(PostRAPeephole_KeepsByteMultiplyReload)
{
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg rax   = MicroReg::intReg(0);
    constexpr MicroReg r8    = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(r8, stack, 16, MicroOpBits::B8);
    builder.emitOpBinaryRegReg(rax, r8, MicroOp::MultiplySigned, MicroOpBits::B8);
    builder.emitLoadRegImm(r8, ApInt(1, 64), MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_RepeatedZeroExtendUsesKnownWidth)
{
    constexpr MicroReg value = MicroReg::intReg(8);
    constexpr MicroReg base  = MicroReg::intReg(2);
    constexpr MicroReg index = MicroReg::intReg(9);
    for (uint32_t kind = 0; kind < 3; ++kind)
    {
        for (const MicroOpBits sourceBits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32})
        {
            for (const MicroOpBits firstBits : {MicroOpBits::B32, MicroOpBits::B64})
            {
                if (getNumBits(firstBits) <= getNumBits(sourceBits))
                    continue;
                for (const MicroOpBits secondSource : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32})
                {
                    for (uint32_t mode = 0; mode < 4; ++mode)
                    {
                        const MicroOpBits resultBits = mode < 2 ? MicroOpBits::B32 : MicroOpBits::B64;
                        if (getNumBits(secondSource) >= getNumBits(resultBits))
                            continue;
                        const MicroReg result = mode & 1 ? value : MicroReg::intReg(10);
                        MicroBuilder   builder(ctx);
                        if (kind == 0)
                            builder.emitLoadZeroExtendRegReg(value, MicroReg::intReg(0), firstBits, sourceBits);
                        else
                            builder.emitLoadZeroExtendRegMem(value, base, 8, firstBits, sourceBits);
                        if (kind == 2)
                        {
                            const auto old     = builder.instructions().lastInstructionRef();
                            const auto indexed = MicroOperands::regAmc(value, base, index, firstBits, sourceBits, 2, 8);
                            builder.instructions().insertDerivedBefore(builder.operands(), old, MicroInstrOpcode::LoadZeroExtAmcRegMem, indexed);
                            builder.instructions().erase(old);
                        }
                        builder.emitLoadZeroExtendRegReg(result, value, resultBits, secondSource);
                        const auto second = builder.instructions().lastInstructionRef();
                        builder.emitLoadMemReg(base, 16, result, MicroOpBits::B64);
                        builder.emitRet();
                        SWC_RESULT(runPostRaPeepholePass(builder));
                        const auto* remaining = builder.instructions().ptr(second);
                        const bool  redundant = getNumBits(sourceBits) <= getNumBits(secondSource);
                        if (redundant && remaining && remaining->op == MicroInstrOpcode::LoadZeroExtRegReg)
                            return Result::Error;
                        if (!redundant && (!remaining || remaining->op != MicroInstrOpcode::LoadZeroExtRegReg))
                            return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ConstantZeroExtendPreservesTheRequestedWidth)
{
    constexpr MicroReg value = MicroReg::intReg(0);
    constexpr uint64_t raw   = 0xFEDCBA98;
    for (const auto written : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const auto read : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(value, ApInt(raw, getNumBits(written)), written);
            const auto source = builder.instructions().lastInstructionRef();
            builder.emitLoadZeroExtendRegReg(value, value, MicroOpBits::B64, read);
            const auto extension = builder.instructions().lastInstructionRef();
            builder.emitRet();

            SWC_RESULT(runPostRaPeepholePass(builder));
            const auto* after = builder.instructions().ptr(extension);
            if (getNumBits(written) < getNumBits(read))
            {
                if (!after || after->op != MicroInstrOpcode::LoadZeroExtRegReg)
                    return Result::Error;
                continue;
            }

            const auto* load = builder.instructions().ptr(source);
            if (after || !load || load->op != MicroInstrOpcode::LoadRegImm)
                return Result::Error;
            const auto* ops = load->ops(builder.operands());
            if (ops[0].reg != value || getNumBits(ops[1].opBits) < 32 || ops[2].valueU64 != (raw & getBitsMask(read)))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_RepeatedZeroExtendKeepsPartialAndChangedValues)
{
    constexpr MicroReg value = MicroReg::intReg(8);
    constexpr MicroReg base  = MicroReg::intReg(2);
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder builder(ctx);
        const auto   join = builder.createLabel();
        if (variant == 2)
        {
            builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, join);
        }
        if (variant == 0)
            builder.emitLoadSignedExtendRegMem(value, base, 0, MicroOpBits::B64, MicroOpBits::B8);
        else
            builder.emitLoadZeroExtendRegMem(value, base, 0, variant == 1 ? MicroOpBits::B16 : MicroOpBits::B32, MicroOpBits::B8);
        if (variant == 2)
            builder.placeLabel(join);
        if (variant == 3)
            builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (variant == 4)
            builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
        builder.emitLoadZeroExtendRegReg(value, value, MicroOpBits::B64, MicroOpBits::B8);
        const auto second = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));
        const auto* remaining = builder.instructions().ptr(second);
        if (!remaining || remaining->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SelfCopy_B64_Erased)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder    builder(ctx);

    builder.emitLoadRegReg(conv.intReturn, conv.intReturn, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SelfCopy_IntB32_Preserved)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder    builder(ctx);

    builder.emitLoadRegReg(conv.intReturn, conv.intReturn, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FallthroughJumpSkipsTrivialGap)
{
    const CallConv&     conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder        builder(ctx);
    const MicroLabelRef nextLabel = builder.createLabel();

    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, nextLabel);
    builder.emitNop();
    builder.emitLoadRegReg(conv.intReturn, conv.intReturn, MicroOpBits::B64);
    builder.placeLabel(nextLabel);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Nop) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SharesIdenticalReturnEpilogue)
{
    constexpr MicroReg value = MicroReg::intReg(13);
    constexpr MicroReg other = MicroReg::intReg(14);
    const MicroReg     ret   = CallConv::get(CallConvKind::Swag).intReturn;
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;

    MicroBuilder        builder(ctx);
    const MicroLabelRef collision = builder.createLabel();
    const MicroLabelRef exit      = builder.createLabel();
    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, collision);
    builder.emitLoadRegReg(ret, value, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(stack, ApInt(32, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitPop(value);
    builder.emitRet();
    builder.placeLabel(collision);
    builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.placeLabel(exit);
    builder.emitLoadRegReg(ret, value, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(stack, ApInt(32, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitPop(value);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Ret) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Pop) != 1)
        return Result::Error;
    bool redirected = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::JumpCond)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops && ops[0].cpuCond == MicroCond::Equal && ops[2].valueU64 == exit.get())
            redirected = true;
    }
    if (!redirected)
        return Result::Error;

    MicroBuilder        differentValue(ctx);
    const MicroLabelRef otherCollision = differentValue.createLabel();
    const MicroLabelRef otherExit      = differentValue.createLabel();
    differentValue.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    differentValue.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, otherCollision);
    differentValue.emitLoadRegReg(ret, value, MicroOpBits::B64);
    differentValue.emitRet();
    differentValue.placeLabel(otherCollision);
    differentValue.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    differentValue.placeLabel(otherExit);
    differentValue.emitLoadRegReg(ret, other, MicroOpBits::B64);
    differentValue.emitRet();
    X64Encoder differentValueEncoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(differentValue, &differentValueEncoder));
    if (Backend::Unittest::countOpcode(differentValue, MicroInstrOpcode::Ret) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DeadCompareBeforeRet_Erased)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder    builder(ctx);

    builder.emitCmpRegReg(conv.intRegs[0], conv.intRegs[1], MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DeadCompareAfterRedundantJump_Erased)
{
    const CallConv&     conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder        builder(ctx);
    const MicroLabelRef nextLabel = builder.createLabel();

    builder.emitCmpRegReg(conv.intRegs[0], conv.intRegs[1], MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, nextLabel);
    builder.placeLabel(nextLabel);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LiveCompareForBranch_Preserved)
{
    const CallConv&     conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder        builder(ctx);
    const MicroLabelRef takenLabel = builder.createLabel();

    builder.emitCmpRegReg(conv.intRegs[0], conv.intRegs[1], MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, takenLabel);
    builder.emitRet();
    builder.placeLabel(takenLabel);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LoadCondRegRegKeepsCopyBecauseDestinationIsUseDef)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder    builder(ctx);

    builder.emitLoadRegImm(conv.intRegs[0], ApInt(1, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(conv.intRegs[2], ApInt(2, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(conv.intRegs[1], ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadCondRegReg(conv.intRegs[0], conv.intRegs[1], MicroCond::AboveOrEqual, MicroOpBits::B64);
    builder.emitLoadRegReg(conv.intRegs[2], conv.intRegs[0], MicroOpBits::B64);
    builder.emitCmpRegImm(conv.intRegs[2], ApInt(0, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FlagReuse_SubThenCompareZero_CompareErased)
{
    const CallConv&     conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder        builder(ctx);
    const MicroLabelRef takenLabel = builder.createLabel();

    builder.emitOpBinaryRegImm(conv.intRegs[0], ApInt(5, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, takenLabel);
    builder.emitRet();
    builder.placeLabel(takenLabel);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    // The sub already set ZF; the redundant compare against zero is gone, but
    // the branch that consumes the flags stays.
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `used -= 1; if used == 0` on a field: the read-modify-write already set ZF from the
// value it stored. Variants:
//   0 - sub then compare of the same slot, read by je: erased.
//   1 - another slot is compared: kept.
//   2 - a different width: kept.
//   3 - the reader needs CF, which the compare clears and the sub may set: kept.
//   4 - add of a register to the slot, read by jne: erased.
SWC_TEST_BEGIN(PostRAPeephole_FlagReuse_MemorySubThenCompareZero)
{
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        const CallConv&     conv = CallConv::get(CallConvKind::Swag);
        MicroBuilder        builder(ctx);
        const MicroLabelRef takenLabel = builder.createLabel();
        const MicroReg      base       = conv.intRegs[0];

        if (variant == 4)
            builder.emitOpBinaryMemReg(base, 0x28, conv.intRegs[1], MicroOp::Add, MicroOpBits::B32);
        else
            builder.emitOpBinaryMemImm(base, 0x28, ApInt(1, 32), MicroOp::Subtract, MicroOpBits::B32);
        builder.emitCmpMemImm(base, variant == 1 ? 0x2C : 0x28, ApInt(0, variant == 2 ? 64 : 32), variant == 2 ? MicroOpBits::B64 : MicroOpBits::B32);
        builder.emitJumpToLabel(variant == 3 ? MicroCond::Below : variant == 4 ? MicroCond::NotEqual
                                                                               : MicroCond::Equal,
                                MicroOpBits::B32, takenLabel);
        builder.emitRet();
        builder.placeLabel(takenLabel);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));

        const bool erased = variant == 0 || variant == 4;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemImm) != (erased ? 0u : 1u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FlagReuse_UnsafeCondition_ComparePreserved)
{
    const CallConv&     conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder        builder(ctx);
    const MicroLabelRef takenLabel = builder.createLabel();

    builder.emitOpBinaryRegImm(conv.intRegs[0], ApInt(5, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    // 'Below' depends on CF, which `cmp r,0` clears but `sub` may set: not reusable.
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, takenLabel);
    builder.emitRet();
    builder.placeLabel(takenLabel);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FlagReuse_NonFlagProducer_ComparePreserved)
{
    const CallConv&     conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder        builder(ctx);
    const MicroLabelRef takenLabel = builder.createLabel();

    // A plain copy does not set CPU flags, so the compare is load-bearing.
    builder.emitLoadRegReg(conv.intRegs[0], conv.intRegs[1], MicroOpBits::B64);
    builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, takenLabel);
    builder.emitRet();
    builder.placeLabel(takenLabel);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ZeroToClear_LiveFlagsDead_Converted)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder    builder(ctx);

    // The zero is materialized then used as a memory base (not a foldable
    // immediate slot), so it stays genuinely live and flags are unused: it
    // becomes an xor-zeroing.
    builder.emitLoadRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(conv.intRegs[1], conv.intRegs[0], 0, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ZeroToClear_DeadReg_NotConverted)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder    builder(ctx);

    // The zero is never read before being overwritten: it must NOT become a
    // ClearReg (whose flag write would defeat dead-code elimination); leave it
    // as a plain mov-immediate for DCE to remove.
    builder.emitLoadRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(conv.intRegs[0], ApInt(5, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ZeroToClear_FlagsLive_NotConverted)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder    builder(ctx);

    // reg0 is live (used as a memory base below), but a setcc reads the flags
    // that xor-zeroing would clobber, so the mov-immediate must be preserved.
    builder.emitLoadRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    builder.emitSetCondReg(conv.intRegs[2], MicroCond::NotEqual);
    builder.emitLoadRegMem(conv.intRegs[1], conv.intRegs[0], 0, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SelfOperand_FoldsWhenDestinationHoldsTheSlot)
{
    const MicroReg     base = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg xmm3 = MicroReg::floatReg(3);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(xmm3, base, 0x54, MicroOpBits::B32);
    builder.emitOpBinaryRegMem(xmm3, base, 0x54, MicroOp::FloatMultiply, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The rule walks back a bounded number of instructions looking for the load
// of the slot into the destination. When the destination's last write sits
// beyond that window, nothing is known about what it holds: the memory
// operand has to stay.
SWC_TEST_BEGIN(PostRAPeephole_SelfOperand_KeepsMemoryOperandWhenWindowExhausted)
{
    const MicroReg     base = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg xmm3 = MicroReg::floatReg(3);
    constexpr MicroReg xmm4 = MicroReg::floatReg(4);
    constexpr MicroReg xmm5 = MicroReg::floatReg(5);
    constexpr MicroReg xmm6 = MicroReg::floatReg(6);

    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(xmm3, xmm4, MicroOpBits::B32);
    for (uint32_t i = 0; i < 16; ++i)
        builder.emitOpBinaryRegReg(xmm5, xmm6, MicroOp::FloatAdd, MicroOpBits::B32);
    builder.emitOpBinaryRegMem(xmm3, base, 0x54, MicroOp::FloatMultiply, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPostRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PartialFlagWritersPreserveIncomingZero)
{
    const auto& conv = CallConv::get(CallConvKind::Swag);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t width = getNumBits(bits);
        for (const auto op : {MicroOp::ShiftLeft, MicroOp::ShiftRight, MicroOp::ShiftArithmeticRight, MicroOp::RotateLeft, MicroOp::RotateRight})
        {
            for (const uint64_t count : std::array<uint64_t, 4>{0, 1, width, width + 1})
            {
                MicroBuilder builder(ctx);
                builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
                builder.emitOpBinaryRegImm(conv.intRegs[1], ApInt(count, 64), op, bits);
                builder.emitSetCondReg(conv.intRegs[2], MicroCond::Equal);
                builder.emitRet();
                SWC_RESULT(runPostRaPeepholePass(builder));
                const bool keepsZero = op == MicroOp::RotateLeft || op == MicroOp::RotateRight || (count & (width - 1)) == 0;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != (keepsZero ? 1u : 0u))
                    return Result::Error;
            }

            MicroBuilder builder(ctx);
            builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegReg(conv.intRegs[1], conv.intRegs[2], op, bits);
            builder.emitSetCondReg(conv.intRegs[3], MicroCond::Equal);
            builder.emitRet();
            SWC_RESULT(runPostRaPeepholePass(builder));
            // A register count can be zero at runtime.
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A copy's source is never forwarded into an exchange: its second operand is
// written as well, so `mov r12, rdx; xchg rdi, r12` must keep swapping r12.
SWC_TEST_BEGIN(PostRAPeephole_CopySourceNotForwardedIntoExchange)
{
    const auto&    conv = CallConv::get(CallConvKind::Swag);
    const MicroReg src  = conv.intRegs[0];
    const MicroReg dst  = conv.intRegs[1];
    const MicroReg peer = conv.intRegs[2];
    MicroBuilder   builder(ctx);
    builder.emitLoadRegReg(dst, src, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(peer, dst, MicroOp::Exchange, MicroOpBits::B64);
    builder.emitLoadRegReg(conv.intReturn, dst, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegReg && (ops[0].reg != peer || ops[1].reg != dst))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CopySourceNotForwardedIntoMemoryExchange)
{
    const auto&    conv = CallConv::get(CallConvKind::Swag);
    const MicroReg src  = conv.intRegs[0];
    const MicroReg dst  = conv.intRegs[1];
    const MicroReg base = conv.intRegs[2];
    for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(dst, src, bits);
        builder.emitOpBinaryMemReg(base, 0, dst, MicroOp::Exchange, bits);
        builder.emitLoadRegReg(conv.intReturn, src, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1)
            return Result::Error;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryMemReg && (ops[0].reg != base || ops[1].reg != dst))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// `a + b + K`, the step of every round of MD5 and SHA: the constant add after
// an add or lea, with an unrelated instruction between, becomes that lea's
// displacement. A 32-bit sum takes any 32-bit constant, since the lea wraps.
// The second input stays live, so its load is not folded into the add.
SWC_TEST_BEGIN(PostRAPeephole_FoldsOffsetIntoPriorSum)
{
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg sum   = MicroReg::intReg(8);
    constexpr MicroReg other = MicroReg::intReg(9);
    constexpr MicroReg spare = MicroReg::intReg(10);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool viaLea : {false, true})
        {
            for (const bool optimize : {false, true})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegMem(sum, base, 0, MicroOpBits::B64);
                builder.emitLoadRegMem(other, base, 8, MicroOpBits::B64);
                builder.emitLoadRegMem(spare, base, 24, MicroOpBits::B64);
                if (viaLea)
                    builder.emitLoadAddressAmcRegMem(sum, bits, sum, other, 4, 0x10, MicroOpBits::B64);
                else
                    builder.emitOpBinaryRegReg(sum, other, MicroOp::Add, bits);
                builder.emitOpBinaryRegImm(spare, ApInt(3, 64), MicroOp::Xor, MicroOpBits::B64);
                if (bits == MicroOpBits::B32)
                    builder.emitOpBinaryRegImm(sum, ApInt(0xD76AA478, 64), MicroOp::Add, bits);
                else
                    builder.emitOpBinaryRegImm(sum, ApInt(0x30, 64), MicroOp::Subtract, bits);
                builder.emitLoadMemReg(base, 16, sum, MicroOpBits::B64);
                builder.emitLoadMemReg(base, 24, spare, MicroOpBits::B64);
                builder.emitLoadMemReg(base, 8, other, MicroOpBits::B64);
                builder.emitRet();

                uint64_t values[] = {0x89ABCDEF12345678ull, 0x0123456700FEDCBAull, 0, 0x55};
                SWC_RESULT(executeForwardingCase(ctx, builder, values, optimize));
                const uint64_t scaled   = viaLea ? 0x0123456700FEDCBAull * 4 + 0x10 : 0x0123456700FEDCBAull;
                const uint64_t constant = bits == MicroOpBits::B32 ? 0xD76AA478ull : 0ull - 0x30;
                const uint64_t expected = (0x89ABCDEF12345678ull + scaled + constant) & getBitsMask(bits);
                if (values[2] != expected || values[3] != 0x56)
                    return Result::Error;
                if (optimize && (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1 ||
                                 Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != 1))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// The sum stays an add when something between reads it, when the flags of
// the constant add are tested, or when a 64-bit displacement would overflow.
SWC_TEST_BEGIN(PostRAPeephole_FoldOffsetIntoPriorSumKeepsObservedSums)
{
    const auto&        conv  = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg sum   = MicroReg::intReg(8);
    constexpr MicroReg other = MicroReg::intReg(9);
    constexpr MicroReg copy  = MicroReg::intReg(10);
    for (int shape = 0; shape < 3; ++shape)
    {
        MicroBuilder builder(ctx);
        const auto   label = builder.createLabel();
        if (shape == 2)
            builder.emitLoadAddressAmcRegMem(sum, MicroOpBits::B64, other, other, 1, 0x7FFFFFF0, MicroOpBits::B64);
        else
            builder.emitOpBinaryRegReg(sum, other, MicroOp::Add, MicroOpBits::B64);
        if (shape == 0)
            builder.emitLoadRegReg(copy, sum, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(sum, ApInt(0x100, 64), MicroOp::Add, MicroOpBits::B64);
        if (shape == 1)
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, label);
        builder.emitLoadRegReg(conv.intReturn, sum, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(conv.intReturn, copy, MicroOp::Add, MicroOpBits::B64);
        builder.placeLabel(label);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `mov r, a; add r, b; cmp r, 0; je` - either the compare goes and the add
// keeps setting the flags, or the add becomes a flag-free `lea` and the
// compare stays. Never both in one sweep.
SWC_TEST_BEGIN(PostRAPeephole_FlagReuseKeepsItsProducer)
{
    const auto&    conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg sum   = conv.intRegs[0];
    const MicroReg left  = conv.intRegs[1];
    const MicroReg right = conv.intRegs[2];
    MicroBuilder   builder(ctx);
    const auto     label = builder.createLabel();
    builder.emitLoadRegReg(sum, left, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(sum, right, MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, label);
    builder.emitLoadRegReg(conv.intReturn, left, MicroOpBits::B64);
    builder.placeLabel(label);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    const bool compareKept = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) == 1;
    const bool addKept     = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) == 1;
    if (!compareKept && !addKept)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    uint32_t countDwordSelfMoves(const MicroBuilder& builder, MicroReg reg)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == reg && ops[1].reg == reg && ops[2].opBits == MicroOpBits::B32)
                ++count;
        }
        return count;
    }
}

// Both paths into the join leave r8 a 32-bit result: the upper-half clear is
// a no-op there.
SWC_TEST_BEGIN(PostRAPeephole_UpperHalfClearAfterDwordJoin_Erased)
{
    const auto&        conv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg r8   = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);
    const auto         label = builder.createLabel();
    builder.emitLoadRegImm(r8, ApInt(0x811C9DC5, 64), MicroOpBits::B32);
    builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, label);
    builder.emitOpBinaryRegImm(r8, ApInt(0x1000193, 64), MicroOp::MultiplySigned, MicroOpBits::B32);
    builder.placeLabel(label);
    builder.emitLoadRegReg(r8, r8, MicroOpBits::B32);
    builder.emitLoadRegReg(conv.intReturn, r8, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (countDwordSelfMoves(builder, r8) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// One path widens r8 to a 64-bit sum: the join must still clear the upper half.
SWC_TEST_BEGIN(PostRAPeephole_UpperHalfClearAfterQwordPath_Kept)
{
    const auto&        conv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg r8   = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);
    const auto         label = builder.createLabel();
    builder.emitLoadRegImm(r8, ApInt(7, 64), MicroOpBits::B32);
    builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, label);
    builder.emitOpBinaryRegReg(r8, conv.intRegs[1], MicroOp::Add, MicroOpBits::B64);
    builder.placeLabel(label);
    builder.emitLoadRegReg(r8, r8, MicroOpBits::B32);
    builder.emitLoadRegReg(conv.intReturn, r8, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (countDwordSelfMoves(builder, r8) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The backedge can invalidate the entry path's known-zero upper half.
SWC_TEST_BEGIN(PostRAPeephole_UpperHalfClearAtLoopHeadUsesConvergedBackedge)
{
    const auto&        conv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg r8   = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        const auto   loop = builder.createLabel();
        builder.emitLoadRegImm(r8, ApInt(7, 64), MicroOpBits::B32);
        builder.placeLabel(loop);
        builder.emitLoadRegReg(r8, r8, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(r8, conv.intRegs[1], MicroOp::Add, bits);
        builder.emitCmpRegImm(conv.intRegs[0], ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(conv.intReturn, r8, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));

        if (countDwordSelfMoves(builder, r8) != (bits == MicroOpBits::B64 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A call forgets what the register held before it.
SWC_TEST_BEGIN(PostRAPeephole_UpperHalfClearAfterCall_Kept)
{
    const auto&        conv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg r10  = MicroReg::intReg(10);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegImm(conv.intReturn, ApInt(7, 64), MicroOpBits::B32);
    builder.emitCallReg(r10, CallConvKind::Swag);
    builder.emitLoadRegReg(conv.intReturn, conv.intReturn, MicroOpBits::B32);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (countDwordSelfMoves(builder, conv.intReturn) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// r9 holds a 32-bit result, so the 32-bit copy into rsi copies all of it and
// the full-width reader can take r9 directly.
SWC_TEST_BEGIN(PostRAPeephole_DwordCopyOfClearUpperHalf_ForwardsToWideReader)
{
    const auto&        conv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg r9   = MicroReg::intReg(9);
    constexpr MicroReg r10  = MicroReg::intReg(10);
    constexpr MicroReg rsi  = MicroReg::intReg(6);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegMem(r9, conv.intRegs[0], 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(r9, r10, MicroOp::Add, MicroOpBits::B32);
    builder.emitLoadRegReg(rsi, r9, MicroOpBits::B32);
    builder.emitLoadRegReg(conv.intReturn, rsi, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.intRegs[0], 8, r9, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.intRegs[0], 16, rsi, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (!hasLoadRegReg(builder, conv.intReturn, r9))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Without the 32-bit producer the upper half of r9 is unknown: the reader
// must keep the truncated copy.
SWC_TEST_BEGIN(PostRAPeephole_DwordCopyOfWideValue_NotForwardedToWideReader)
{
    const auto&        conv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg r9   = MicroReg::intReg(9);
    constexpr MicroReg rsi  = MicroReg::intReg(6);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegMem(r9, conv.intRegs[0], 0, MicroOpBits::B64);
    builder.emitLoadRegReg(rsi, r9, MicroOpBits::B32);
    builder.emitLoadRegReg(conv.intReturn, rsi, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.intRegs[0], 8, r9, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.intRegs[0], 16, rsi, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (hasLoadRegReg(builder, conv.intReturn, r9))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // Retargeting the producer of a copy at the copy's destination is only a
    // rename when the producer writes exactly the bits the copy moves: a
    // 32-bit copy clears the upper half, a byte or word copy keeps the rest of
    // its destination, and a byte or word producer keeps the rest of its own.
    // `rcx` is the base, `r9` the producer's register, and the copy's is the
    // return register, which the return reads whole.
    struct ForwardWidthCase
    {
        MicroOpBits producerBits;
        MicroOpBits copyBits;
        bool        destinationLive;
    };

    void emitForwardWidthCase(MicroBuilder& builder, const ForwardWidthCase& shape)
    {
        constexpr MicroReg rcx = MicroReg::intReg(2);
        constexpr MicroReg r9  = MicroReg::intReg(9);
        const MicroReg     rax = CallConv::get(CallConvKind::Swag).intReturn;
        if (shape.destinationLive)
            builder.emitLoadRegMem(rax, rcx, 16, MicroOpBits::B64);
        if (shape.producerBits == MicroOpBits::B8 || shape.producerBits == MicroOpBits::B16)
            builder.emitLoadRegMem(r9, rcx, 24, MicroOpBits::B64);
        builder.emitLoadRegMem(r9, rcx, 0, shape.producerBits);
        builder.emitLoadRegReg(rax, r9, shape.copyBits);
        // The forward needs r9 to die after the copy, which the linear scan
        // only sees at a redefinition.
        builder.emitLoadRegImm(r9, ApInt(uint64_t{1}, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(rcx, 8, r9, MicroOpBits::B64);
        builder.emitRet();
    }

    // Whether the load at offset 0 now writes the copy's destination at `bits`.
    bool loadsIntoCopyDestination(const MicroBuilder& builder, MicroOpBits bits)
    {
        const MicroReg rax = CallConv::get(CallConvKind::Swag).intReturn;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == rax && ops[3].valueU64 == 0 && ops[2].opBits == bits)
                return true;
        }
        return false;
    }
}

// mov r9, [rcx] ; mov eax, r9d: the copy drops the upper half the load wrote.
// `mov rax, [rcx]` would return all of it.
SWC_TEST_BEGIN(PostRAPeephole_DwordCopyOfQwordLoad_NotRetargeted)
{
    MicroBuilder builder(ctx);
    emitForwardWidthCase(builder, {.producerBits = MicroOpBits::B64, .copyBits = MicroOpBits::B32, .destinationLive = false});
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (loadsIntoCopyDestination(builder, MicroOpBits::B64))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// mov r9, [rcx] ; mov al, r9b: the copy keeps the upper bytes rax already
// held. `mov rax, [rcx]` would replace them.
SWC_TEST_BEGIN(PostRAPeephole_ByteCopyOfQwordLoad_NotRetargeted)
{
    MicroBuilder builder(ctx);
    emitForwardWidthCase(builder, {.producerBits = MicroOpBits::B64, .copyBits = MicroOpBits::B8, .destinationLive = true});
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (loadsIntoCopyDestination(builder, MicroOpBits::B64))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// mov r9b, [rcx] ; mov rax, r9: the copy takes the upper bytes r9 held
// before the load. `mov al, [rcx]` would keep those of rax instead.
SWC_TEST_BEGIN(PostRAPeephole_QwordCopyOfByteLoad_NotRetargeted)
{
    MicroBuilder builder(ctx);
    emitForwardWidthCase(builder, {.producerBits = MicroOpBits::B8, .copyBits = MicroOpBits::B64, .destinationLive = true});
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (loadsIntoCopyDestination(builder, MicroOpBits::B8))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The same widths on both sides are a rename: a 32-bit load copied at 32
// bits, a byte load copied as a byte, a qword copied whole.
SWC_TEST_BEGIN(PostRAPeephole_MatchingWidthCopies_Retargeted)
{
    const ForwardWidthCase shapes[] = {
        {.producerBits = MicroOpBits::B32, .copyBits = MicroOpBits::B32, .destinationLive = false},
        {.producerBits = MicroOpBits::B8, .copyBits = MicroOpBits::B8, .destinationLive = true},
        {.producerBits = MicroOpBits::B64, .copyBits = MicroOpBits::B64, .destinationLive = false},
    };
    for (const ForwardWidthCase& shape : shapes)
    {
        MicroBuilder builder(ctx);
        emitForwardWidthCase(builder, shape);
        SWC_RESULT(runPostRaPeepholePass(builder));
        if (!loadsIntoCopyDestination(builder, shape.producerBits))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A byte copy feeding a byte extension: the extension reads the source.
SWC_TEST_BEGIN(PostRAPeephole_ByteCopyForwardsIntoByteExtend)
{
    const auto&  conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(conv.intReturn, conv.intRegs[0], MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(conv.intReturn, conv.intReturn, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    bool extendsSource = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg && ops && ops[1].reg == conv.intRegs[0])
            extendsSource = true;
    }
    if (!extendsSource)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte copy read at 32 bits: the reader keeps the copy.
SWC_TEST_BEGIN(PostRAPeephole_ByteCopyNotForwardedToDwordReader)
{
    const auto&  conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(conv.intRegs[1], conv.intRegs[0], MicroOpBits::B8);
    builder.emitLoadRegReg(conv.intReturn, conv.intRegs[1], MicroOpBits::B32);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    if (hasLoadRegReg(builder, conv.intReturn, conv.intRegs[0]))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A copy used only as the value of a memory update: the update reads the source.
SWC_TEST_BEGIN(PostRAPeephole_CopyForwardsIntoMemoryUpdate)
{
    const auto&  conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(conv.intReturn, conv.intRegs[1], MicroOpBits::B32);
    builder.emitOpBinaryMemReg(conv.intRegs[0], 0, conv.intReturn, MicroOp::Add, MicroOpBits::B32);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    bool readsSource = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryMemReg && ops && ops[1].reg == conv.intRegs[1])
            readsSource = true;
    }
    if (!readsSource)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Two copies of one value, the source overwritten before the second copy's reader:
// that reader takes the first copy. Variants:
//   0 - the first copy still holds the value at the reader: the second copy is erased.
//   1 - the first copy is written before the reader: kept.
//   2 - the source is written between the two copies: they hold different values, kept.
//   3 - the second copy is 32 bits wide: kept.
SWC_TEST_BEGIN(PostRAPeephole_SiblingCopyReaderTakesTheFirstCopy)
{
    constexpr MicroReg base   = MicroReg::intReg(1);
    constexpr MicroReg source = MicroReg::intReg(2);
    constexpr MicroReg first  = MicroReg::intReg(8);
    constexpr MicroReg second = MicroReg::intReg(9);
    constexpr MicroReg next   = MicroReg::intReg(10);
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(first, source, MicroOpBits::B64);
        builder.emitLoadRegMem(next, base, 8, MicroOpBits::B64);
        if (variant == 2)
            builder.emitOpBinaryRegImm(source, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegReg(second, source, variant == 3 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitLoadRegReg(source, next, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(next, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (variant == 1)
            builder.emitOpBinaryRegImm(first, ApInt(5, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(next, second, MicroOpBits::B64);
        builder.emitLoadCondRegReg(first, next, MicroCond::Below, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, first, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 24, source, MicroOpBits::B64);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        bool secondCopied = false;
        bool readsFirst   = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == second)
                secondCopied = true;
            if (inst.op == MicroInstrOpcode::CmpRegReg && ops[1].reg == first)
                readsFirst = true;
        }
        const bool forwarded = variant == 0;
        if (forwarded == secondCopied || forwarded != readsFirst)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A whole-register vector result computed into a scratch register and moved home
// later. Variants:
//   0 - nothing in between touches the home or reads the scratch: the producer writes
//       home and the move goes.
//   1 - the home is read in between: kept.
//   2 - the scratch is read after the move: kept.
SWC_TEST_BEGIN(PostRAPeephole_VectorResultIsProducedInItsHome)
{
    constexpr MicroReg left    = MicroReg::floatReg(0);
    constexpr MicroReg right   = MicroReg::floatReg(1);
    constexpr MicroReg scratch = MicroReg::floatReg(2);
    constexpr MicroReg home    = MicroReg::floatReg(3);
    constexpr MicroReg other   = MicroReg::floatReg(4);
    constexpr MicroReg base    = MicroReg::intReg(1);
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadVecRegMem(home, base, 0, MicroOpBits::B128);
        builder.emitLoadVecRegMem(left, base, 16, MicroOpBits::B128);
        builder.emitLoadVecRegMem(right, base, 32, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(scratch, left, right, MicroOp::VecXor, MicroOpBits::B128);
        const MicroInstrRef producer = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegRegReg(other, left, variant == 1 ? home : right, MicroOp::VecXor, MicroOpBits::B128);
        builder.emitLoadRegReg(home, scratch, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 48, other, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 64, home, MicroOpBits::B128);
        if (variant == 2)
            builder.emitStoreVecMemReg(base, 80, scratch, MicroOpBits::B128);
        builder.emitClearReg(home, MicroOpBits::B128);
        builder.emitClearReg(scratch, MicroOpBits::B128);
        builder.emitClearReg(other, MicroOpBits::B128);
        builder.emitClearReg(left, MicroOpBits::B128);
        builder.emitClearReg(right, MicroOpBits::B128);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        bool moved = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == home && ops[1].reg == scratch)
                moved = true;
        }
        const MicroInstr* produced  = builder.instructions().ptr(producer);
        const bool        forwarded = variant == 0;
        if (forwarded == moved || !produced || (produced->ops(builder.operands())[0].reg == home) != forwarded)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A byte copy stored at 32 bits: the store keeps reading the copy.
SWC_TEST_BEGIN(PostRAPeephole_ByteCopyNotForwardedIntoDwordStore)
{
    const auto&  conv = CallConv::get(CallConvKind::Swag);
    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(conv.intReturn, conv.intRegs[1], MicroOpBits::B8);
    builder.emitLoadMemReg(conv.intRegs[0], 0, conv.intReturn, MicroOpBits::B32);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadMemReg && ops && ops[1].reg == conv.intRegs[1])
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatReturnSelectUsesAbiRegisterDirectly)
{
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);
    constexpr MicroReg xmm1 = MicroReg::floatReg(1);
    constexpr MicroReg xmm2 = MicroReg::floatReg(2);
    constexpr MicroReg xmm3 = MicroReg::floatReg(3);
    constexpr MicroReg r8   = MicroReg::intReg(4);

    for (const bool usesFloatReturn : {true, false})
    {
        MicroBuilder builder(ctx);
        builder.setRetUsesAbiRegs(false, usesFloatReturn);
        const MicroLabelRef falseLabel = builder.createLabel();
        const MicroLabelRef doneLabel  = builder.createLabel();
        builder.emitLoadRegReg(xmm2, xmm1, MicroOpBits::B32);
        builder.emitLoadRegReg(xmm3, xmm0, MicroOpBits::B32);
        builder.emitCmpRegImm(r8, ApInt(0, 8), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, falseLabel);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
        builder.placeLabel(falseLabel);
        builder.emitLoadRegReg(xmm3, xmm2, MicroOpBits::B32);
        builder.placeLabel(doneLabel);
        builder.emitLoadRegReg(xmm0, xmm3, MicroOpBits::B32);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const uint32_t copyCount = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg);
        const uint32_t jumpCount = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond);
        if (!usesFloatReturn)
        {
            // The select stays; only the jump over the jump may fold.
            if (copyCount != 4 || jumpCount == 0 || jumpCount > 2)
                return Result::Error;
            continue;
        }

        if (copyCount != 1 || jumpCount != 1 || !hasLoadRegReg(builder, xmm0, xmm1))
            return Result::Error;
        for (const MicroInstr& candidate : builder.instructions().view())
        {
            if (candidate.op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* copy = candidate.ops(builder.operands());
                if (!copy || copy[2].opBits != MicroOpBits::B128)
                    return Result::Error;
            }
            if (candidate.op != MicroInstrOpcode::JumpCond)
                continue;
            const MicroInstrOperand* jump = candidate.ops(builder.operands());
            if (!jump || jump[0].cpuCond != MicroCond::NotEqual || jump[2].valueU64 != doneLabel.get())
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatReturnMinMaxUsesScalarInstruction)
{
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);
    constexpr MicroReg xmm1 = MicroReg::floatReg(1);
    constexpr MicroReg xmm2 = MicroReg::floatReg(2);
    constexpr MicroReg xmm3 = MicroReg::floatReg(3);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool isMin : {true, false})
        {
            MicroBuilder builder(ctx);
            builder.setRetUsesAbiRegs(false, true);
            const MicroLabelRef falseLabel = builder.createLabel();
            const MicroLabelRef doneLabel  = builder.createLabel();
            builder.emitLoadRegReg(xmm2, xmm1, bits);
            builder.emitLoadRegReg(xmm3, xmm0, bits);
            builder.emitCmpRegReg(isMin ? xmm2 : xmm3, isMin ? xmm3 : xmm2, bits);
            builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, falseLabel);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
            builder.placeLabel(falseLabel);
            builder.emitLoadRegReg(xmm3, xmm2, bits);
            builder.placeLabel(doneLabel);
            builder.emitLoadRegReg(xmm0, xmm3, bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0 ||
                !hasBinaryRegRegDst(builder, xmm0, isMin ? MicroOp::FloatMin : MicroOp::FloatMax, bits))
                return Result::Error;

            for (const MicroInstr& candidate : builder.instructions().view())
            {
                if (candidate.op != MicroInstrOpcode::OpBinaryRegReg)
                    continue;
                const MicroInstrOperand* op = candidate.ops(builder.operands());
                if (!op || op[1].reg != xmm1)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatSwapPairRequiresUnobservedWholeValues)
{
    enum class Case
    {
        Straight,
        Reversed,
        DifferentScratch,
        NarrowFirstCopy,
        NarrowMiddleCopy,
        NarrowLastCopy,
        ObservedValue,
        ChangedValue,
        ObservedFirstScratch,
        PartialFirstScratchWrite,
        ObservedLastScratch,
        PartialLastScratchWrite,
        Label,
        Call,
        Branch,
        ClaimedInstruction,
        DifferentMiddleSource,
    };
    constexpr MicroReg first   = MicroReg::floatReg(0);
    constexpr MicroReg second  = MicroReg::floatReg(1);
    constexpr MicroReg scratch = MicroReg::floatReg(2);
    constexpr MicroReg other   = MicroReg::floatReg(3);
    constexpr MicroReg base    = MicroReg::intReg(2);
    for (const auto test : {Case::Straight, Case::Reversed, Case::DifferentScratch, Case::NarrowFirstCopy,
                            Case::NarrowMiddleCopy, Case::NarrowLastCopy, Case::ObservedValue, Case::ChangedValue,
                            Case::ObservedFirstScratch, Case::PartialFirstScratchWrite, Case::ObservedLastScratch,
                            Case::PartialLastScratchWrite, Case::Label, Case::Call, Case::Branch, Case::ClaimedInstruction, Case::DifferentMiddleSource})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(scratch, first, test == Case::NarrowFirstCopy ? MicroOpBits::B64 : MicroOpBits::B128);
        const auto start = builder.instructions().lastInstructionRef();
        builder.emitLoadRegReg(first, second, test == Case::NarrowMiddleCopy ? MicroOpBits::B64 : MicroOpBits::B128);
        builder.emitLoadRegReg(second, scratch, MicroOpBits::B128);
        if (test == Case::ObservedFirstScratch)
            builder.emitLoadMemReg(base, 0, scratch, MicroOpBits::B128);
        if (test == Case::PartialFirstScratchWrite)
            builder.emitLoadRegReg(scratch, other, MicroOpBits::B64);
        else
            builder.emitLoadRegMem(scratch, base, 0, MicroOpBits::B64);
        const auto scratchWrite = builder.instructions().lastInstructionRef();
        if (test == Case::ObservedValue)
            builder.emitLoadMemReg(base, 16, first, MicroOpBits::B128);
        else if (test == Case::ChangedValue)
            builder.emitClearReg(first, MicroOpBits::B128);
        else if (test == Case::Label)
            builder.placeLabel(builder.createLabel());
        else if (test == Case::Call)
            builder.emitCallReg(base, CallConvKind::Swag);
        else if (test == Case::Branch)
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, builder.createLabel());
        const auto nextFirst   = test == Case::Reversed ? second : first;
        const auto nextSecond  = test == Case::Reversed ? first : second;
        const auto nextScratch = test == Case::DifferentScratch ? other : scratch;
        builder.emitLoadRegReg(nextScratch, nextFirst, MicroOpBits::B128);
        builder.emitLoadRegReg(nextFirst, test == Case::DifferentMiddleSource ? other : nextSecond, MicroOpBits::B128);
        builder.emitLoadRegReg(nextSecond, nextScratch, test == Case::NarrowLastCopy ? MicroOpBits::B64 : MicroOpBits::B128);
        if (test == Case::ObservedLastScratch)
            builder.emitLoadMemReg(base, 32, nextScratch, MicroOpBits::B128);
        if (test == Case::PartialLastScratchWrite)
            builder.emitLoadRegReg(nextScratch, first, MicroOpBits::B64);
        else
            builder.emitClearReg(nextScratch, MicroOpBits::B128);
        builder.emitRet();

        X64Encoder              encoder(ctx);
        PostRaPeephole::Context rewrite;
        rewrite.storage  = &builder.instructions();
        rewrite.operands = &builder.operands();
        rewrite.encoder  = &encoder;
        if (test == Case::ClaimedInstruction)
            rewrite.claimAll({scratchWrite});
        const bool changed  = PostRaPeephole::tryEraseUnobservedFloatSwapPair(rewrite, start, *builder.instructions().ptr(start));
        const bool expected = test == Case::Straight || test == Case::Reversed || test == Case::DifferentScratch;
        if (changed != expected || (changed && rewrite.actions.size() != 6))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatSwapPairPreservesEveryLane)
{
    const auto         base    = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg first   = MicroReg::floatReg(0);
    constexpr MicroReg second  = MicroReg::floatReg(1);
    constexpr MicroReg scratch = MicroReg::floatReg(2);
    constexpr MicroReg other   = MicroReg::floatReg(3);
    for (const bool reverse : {false, true})
    {
        for (const bool differentScratch : {false, true})
        {
            std::array<uint64_t, 16> reference{};
            for (const bool optimize : {false, true})
            {
                std::array<uint64_t, 16> values = {0xFEDCBA9876543210, 0x0123456789ABCDEF,
                                                   0x8070605040302010, 0xFFEEDDCCBBAA9988,
                                                   0x7FF0000000000001, 0xFFFFFFFFFFFFFFFF};
                MicroBuilder             builder(ctx);
                builder.emitLoadRegMem(first, base, 0, MicroOpBits::B128);
                builder.emitLoadRegMem(second, base, 16, MicroOpBits::B128);
                builder.emitLoadRegReg(scratch, first, MicroOpBits::B128);
                builder.emitLoadRegReg(first, second, MicroOpBits::B128);
                builder.emitLoadRegReg(second, scratch, MicroOpBits::B128);
                builder.emitLoadRegMem(scratch, base, 32, MicroOpBits::B64);
                builder.emitLoadMemReg(base, 48, scratch, MicroOpBits::B128);
                const auto nextFirst   = reverse ? second : first;
                const auto nextSecond  = reverse ? first : second;
                const auto nextScratch = differentScratch ? other : scratch;
                builder.emitLoadRegReg(nextScratch, nextFirst, MicroOpBits::B128);
                builder.emitLoadRegReg(nextFirst, nextSecond, MicroOpBits::B128);
                builder.emitLoadRegReg(nextSecond, nextScratch, MicroOpBits::B128);
                builder.emitClearReg(nextScratch, MicroOpBits::B128);
                builder.emitLoadMemReg(base, 64, first, MicroOpBits::B128);
                builder.emitLoadMemReg(base, 80, second, MicroOpBits::B128);
                builder.emitLoadMemReg(base, 96, scratch, MicroOpBits::B128);
                builder.emitLoadMemReg(base, 112, nextScratch, MicroOpBits::B128);
                builder.emitRet();
                SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                if (!optimize)
                    reference = values;
                else if (values != reference)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SqrtResultCopyTracksTheWholeValue)
{
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg kept   = MicroReg::floatReg(1);
    constexpr MicroReg other  = MicroReg::floatReg(2);
    constexpr MicroReg base   = MicroReg::intReg(2);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 10; ++variant)
        {
            MicroBuilder builder(ctx);
            builder.emitOpBinaryRegReg(source, variant == 8 ? other : source, MicroOp::FloatSqrt, bits);
            const auto root = builder.instructions().lastInstructionRef();
            builder.emitLoadRegReg(kept, source, variant == 1 ? bits : MicroOpBits::B128);
            const auto copy = builder.instructions().lastInstructionRef();
            if (variant == 2)
                builder.emitClearReg(kept, MicroOpBits::B128);
            else if (variant == 3)
                builder.placeLabel(builder.createLabel());
            else if (variant == 4)
                builder.emitCallReg(base, CallConvKind::Swag);
            else if (variant == 5)
                builder.emitOpBinaryRegReg(source, other, MicroOp::FloatAdd, bits);
            else if (variant == 6)
                builder.emitLoadRegReg(source, other, bits);
            else if (variant == 7)
                builder.emitRet();
            else if (variant == 9)
                builder.emitLoadMemReg(base, 0, source, MicroOpBits::B128);
            builder.emitOpBinaryRegRegReg(source, other, source, MicroOp::FloatSubtract, bits);
            const auto calculation = builder.instructions().lastInstructionRef();
            builder.emitLoadMemReg(base, 16, kept, MicroOpBits::B128);
            builder.emitLoadMemReg(base, 32, source, MicroOpBits::B128);
            builder.emitRet();

            X64Encoder              encoder(ctx);
            PostRaPeephole::Context rewrite;
            rewrite.storage    = &builder.instructions();
            rewrite.operands   = &builder.operands();
            rewrite.encoder    = &encoder;
            const bool changed = PostRaPeephole::tryFoldFloatSqrtResultCopy(rewrite, copy, *builder.instructions().ptr(copy));
            if (changed != (variant == 0 || variant == 8 || variant == 9))
                return Result::Error;
            for (const auto& action : rewrite.actions)
                MicroPeephole::applyAction(rewrite, action);
            if (changed && (builder.instructions().ptr(root)->ops(builder.operands())[0].reg != kept ||
                            builder.instructions().ptr(calculation)->ops(builder.operands())[2].reg != kept))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SqrtResultCopyPreservesScalarAndUpperLanes)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg kept   = MicroReg::floatReg(1);
    constexpr MicroReg other  = MicroReg::floatReg(2);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const double value : {0.0, -0.0, 4.0, -4.0, 0.25, 1.0e20, std::numeric_limits<double>::infinity()})
        {
            std::array<uint64_t, 8> reference{};
            for (const bool optimize : {false, true})
            {
                std::array<uint64_t, 8> values = {0xA5A5A5A500000000, 0x123456789ABCDEF0, 0, 0xFEDCBA9876543210};
                if (bits == MicroOpBits::B64)
                {
                    values[0] = std::bit_cast<uint64_t>(value);
                    values[2] = std::bit_cast<uint64_t>(3.0);
                }
                else
                {
                    values[0] |= std::bit_cast<uint32_t>(static_cast<float>(value));
                    values[2] = 0x5A5A5A5A00000000 | std::bit_cast<uint32_t>(3.0f);
                }
                MicroBuilder builder(ctx);
                builder.emitLoadRegMem(source, base, 0, MicroOpBits::B128);
                builder.emitLoadRegMem(other, base, 16, MicroOpBits::B128);
                builder.emitOpBinaryRegReg(source, source, MicroOp::FloatSqrt, bits);
                builder.emitLoadRegReg(kept, source, MicroOpBits::B128);
                builder.emitOpBinaryRegRegReg(source, other, source, MicroOp::FloatSubtract, bits);
                builder.emitLoadMemReg(base, 32, source, MicroOpBits::B128);
                builder.emitLoadMemReg(base, 48, kept, MicroOpBits::B128);
                builder.emitRet();
                SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                if (!optimize)
                    reference = values;
                else if (values != reference || hasLoadRegReg(builder, kept, source))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarReturnConversionDropsUpperLaneClear)
{
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);
    constexpr MicroReg xmm1 = MicroReg::floatReg(1);
    constexpr MicroReg rcx  = MicroReg::intReg(2);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        builder.emitClearReg(xmm0, bits);
        builder.emitConvertIntToFloat(xmm0, rcx, bits, MicroOpBits::B64);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 0)
            return Result::Error;

        MicroBuilder nonReturn(ctx);
        nonReturn.emitClearReg(xmm1, bits);
        nonReturn.emitConvertIntToFloat(xmm1, rcx, bits, MicroOpBits::B64);
        nonReturn.emitRet();
        X64Encoder nonReturnEncoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(nonReturn, &nonReturnEncoder));
        if (Backend::Unittest::countOpcode(nonReturn, MicroInstrOpcode::ClearReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_NonDestructiveFloatMemoryPreservesEveryLane)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    for (const bool aliasResult : {false, true})
        for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
        {
            const MicroReg                result  = aliasResult ? loaded : MicroReg::floatReg(3);
            const std::array<uint64_t, 4> samples = bits == MicroOpBits::B32
                                                        ? std::array<uint64_t, 4>{0x40400000, 0x80000000, 0x7FC01234, 0x7F801234}
                                                        : std::array<uint64_t, 4>{0x4008000000000000, 0x8000000000000000, 0x7FF8000000001234, 0x7FF0000000001234};
            for (const auto op : {MicroOp::FloatAdd, MicroOp::FloatSubtract, MicroOp::FloatMultiply, MicroOp::FloatDivide, MicroOp::FloatMin, MicroOp::FloatMax})
            {
                for (const uint64_t first : samples)
                {
                    for (const uint64_t second : samples)
                    {
                        std::array<uint64_t, 8> reference{};
                        for (const bool optimize : {false, true})
                        {
                            std::array<uint64_t, 8> values = {first | (bits == MicroOpBits::B32 ? 0xFEDCBA9800000000 : 0), 0x89ABCDEF01234567, second, UINT64_MAX};
                            MicroBuilder            builder(ctx);
                            builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                            builder.emitLoadRegMem(loaded, base, 16, bits);
                            builder.emitOpBinaryRegRegReg(result, left, loaded, op, bits);
                            builder.emitLoadMemReg(base, 32, result, MicroOpBits::B128);
                            builder.emitLoadMemReg(base, 48, left, MicroOpBits::B128);
                            builder.emitClearReg(loaded, MicroOpBits::B128);
                            builder.emitRet();
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                            if (!optimize)
                                reference = values;
                            else if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem) != 1)
                                return Result::Error;
                        }
                    }
                }
            }
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedNonDestructiveFloatMemoryKeepsLanes)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg index  = MicroReg::intReg(10);
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    for (const bool aliasResult : {false, true})
        for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
        {
            const MicroReg                result  = aliasResult ? loaded : MicroReg::floatReg(3);
            const std::array<uint64_t, 4> samples = bits == MicroOpBits::B32
                                                        ? std::array<uint64_t, 4>{0x40400000, 0x80000000, 0x7FC01234, 0x7F801234}
                                                        : std::array<uint64_t, 4>{0x4008000000000000, 0x8000000000000000, 0x7FF8000000001234, 0x7FF0000000001234};
            for (const auto op : {MicroOp::FloatAdd, MicroOp::FloatSubtract, MicroOp::FloatMultiply, MicroOp::FloatDivide, MicroOp::FloatMin, MicroOp::FloatMax})
            {
                for (const uint64_t first : samples)
                {
                    for (const uint64_t second : samples)
                    {
                        std::array<uint64_t, 8> reference{};
                        for (const bool optimize : {false, true})
                        {
                            std::array<uint64_t, 8> values = {first | (bits == MicroOpBits::B32 ? 0xFEDCBA9800000000 : 0), 0x89ABCDEF01234567, second, UINT64_MAX};
                            MicroBuilder            builder(ctx);
                            builder.emitLoadRegImm(index, ApInt(4, 64), MicroOpBits::B64);
                            builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                            builder.emitLoadAmcRegMem(loaded, bits, base, index, 8, static_cast<uint64_t>(-16), MicroOpBits::B64);
                            builder.emitOpBinaryRegRegReg(result, left, loaded, op, bits);
                            builder.emitLoadMemReg(base, 32, result, MicroOpBits::B128);
                            builder.emitLoadMemReg(base, 48, left, MicroOpBits::B128);
                            builder.emitClearReg(loaded, MicroOpBits::B128);
                            builder.emitRet();
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                            if (!optimize)
                                reference = values;
                            else if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegAmcMem) != 1)
                                return Result::Error;
                        }
                    }
                }
            }
        }
    return Result::Continue;
}
SWC_TEST_END()

// A broadcast rewrites every lane of its destination, so the upper lanes a
// later full-width read observes do not keep the scalar copy in front of a
// non-destructive product. Without the broadcast, that read sees the lanes
// the copy preserved, and the copy stays.
SWC_TEST_BEGIN(PostRAPeephole_BroadcastReleasesCopiedUpperLanes)
{
    const auto         base    = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg scalar  = MicroReg::floatReg(1);
    constexpr MicroReg product = MicroReg::floatReg(2);
    for (const MicroOpBits width : {MicroOpBits::Zero, MicroOpBits::B128, MicroOpBits::B256})
    {
        std::array<uint64_t, 8> reference{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 8> values = {0x4008000000000000, 0xC000000000000000, 0x0123456789ABCDEF, 0xFEDCBA9876543210, 0, 0, 0, 0};
            MicroBuilder            builder(ctx);
            builder.emitLoadRegMem(product, base, 16, MicroOpBits::B128);
            builder.emitLoadRegMem(scalar, base, 0, MicroOpBits::B64);
            builder.emitLoadRegReg(product, scalar, MicroOpBits::B64);
            builder.emitOpBinaryRegMem(product, base, 8, MicroOp::FloatMultiply, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 16, product, MicroOpBits::B64);
            if (width != MicroOpBits::Zero)
                builder.emitVecUnaryRegReg(product, scalar, MicroOp::VecBroadcast64, width);
            builder.emitStoreVecMemReg(base, 32, product, width == MicroOpBits::B256 ? MicroOpBits::B256 : MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
            if (!optimize)
                reference = values;
            else if (values != reference || hasLoadRegReg(builder, product, scalar) != (width == MicroOpBits::Zero))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedScalarStoreReleasesCopiedUpperLanes)
{
    // A scalar copy merges the destination's upper lanes. An indexed store of
    // the scalar width reads none of them, so the copy may become a complete
    // one; a 128-bit indexed store observes them and keeps the merge.
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg index  = MicroReg::intReg(10);
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool wideStore : {false, true})
        {
            std::array<uint64_t, 8> reference{};
            for (const bool optimize : {false, true})
            {
                std::array<uint64_t, 8> values = {bits == MicroOpBits::B32 ? 0xFEDCBA9840400000 : 0x4008000000000000, 0x89ABCDEF01234567,
                                                  bits == MicroOpBits::B32 ? 0x4000000040000000u : 0x4000000000000000u, 0,
                                                  0, 0, 0x0123456789ABCDEF, 0x7654321076543210};
                MicroBuilder            builder(ctx);
                builder.emitLoadRegImm(index, ApInt(4, 64), MicroOpBits::B64);
                builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                builder.emitLoadRegMem(result, base, 48, MicroOpBits::B128);
                builder.emitLoadRegReg(result, left, bits);
                builder.emitOpBinaryRegAmcMem(result, base, index, 8, static_cast<uint64_t>(-16), MicroOp::FloatMultiply, bits);
                builder.emitLoadAmcMemReg(base, index, 8, 0, MicroOpBits::B64, result, wideStore ? MicroOpBits::B128 : bits);
                builder.emitLoadMemReg(base, 48, left, MicroOpBits::B128);
                builder.emitRet();
                SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                if (!optimize)
                {
                    reference = values;
                    continue;
                }

                bool mergedCopy = false;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == result && ops[2].opBits == bits)
                        mergedCopy = true;
                }
                if (values != reference || mergedCopy != wideStore)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatMemoryCopyPreservesEveryLane)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg index  = MicroReg::intReg(10);
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const std::array<uint64_t, 4> samples = bits == MicroOpBits::B32
                                                    ? std::array<uint64_t, 4>{0x40400000, 0x80000000, 0x7FC01234, 0x7F801234}
                                                    : std::array<uint64_t, 4>{0x4008000000000000, 0x8000000000000000, 0x7FF8000000001234, 0x7FF0000000001234};
        for (const bool indexed : {false, true})
        {
            for (const auto op : {MicroOp::FloatAdd, MicroOp::FloatSubtract, MicroOp::FloatMultiply, MicroOp::FloatDivide, MicroOp::FloatMin, MicroOp::FloatMax})
            {
                for (const uint64_t first : samples)
                {
                    for (const uint64_t second : samples)
                    {
                        std::array<uint64_t, 8> reference{};
                        for (const bool optimize : {false, true})
                        {
                            std::array<uint64_t, 8> values = {first | (bits == MicroOpBits::B32 ? 0xFEDCBA9800000000 : 0), 0x89ABCDEF01234567, second, UINT64_MAX};
                            MicroBuilder            builder(ctx);
                            builder.emitLoadRegImm(index, ApInt(4, 64), MicroOpBits::B64);
                            builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                            builder.emitLoadRegReg(result, left, MicroOpBits::B128);
                            if (indexed)
                                builder.emitOpBinaryRegAmcMem(result, base, index, 8, static_cast<uint64_t>(-16), op, bits);
                            else
                                builder.emitOpBinaryRegMem(result, base, 16, op, bits);
                            builder.emitLoadMemReg(base, 32, result, MicroOpBits::B128);
                            builder.emitLoadMemReg(base, 48, left, MicroOpBits::B128);
                            builder.emitRet();
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                            if (!optimize)
                                reference = values;
                            else if (values != reference || Backend::Unittest::countOpcode(builder, indexed ? MicroInstrOpcode::OpBinaryRegRegAmcMem : MicroInstrOpcode::OpBinaryRegRegMem) != 1)
                                return Result::Error;
                        }
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatMemoryCopyRespectsSourceAndUpperLanes)
{
    constexpr MicroReg base   = MicroReg::intReg(0);
    constexpr MicroReg index  = MicroReg::intReg(10);
    constexpr MicroReg source = MicroReg::floatReg(1);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (const bool indexed : {false, true})
    {
        for (uint32_t mode = 0; mode < 4; ++mode)
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegReg(result, source, mode == 3 ? MicroOpBits::B64 : MicroOpBits::B128);
            if (mode == 1)
                builder.emitLoadMemReg(base, 32, result, MicroOpBits::B128);
            if (mode == 2)
                builder.emitClearReg(source, MicroOpBits::B128);
            if (indexed)
                builder.emitOpBinaryRegAmcMem(result, base, index, 8, 16, MicroOp::FloatSubtract, MicroOpBits::B64);
            else
                builder.emitOpBinaryRegMem(result, base, 16, MicroOp::FloatSubtract, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            const auto expected = mode == 0 ? 1u : 0u;
            if (Backend::Unittest::countOpcode(builder, indexed ? MicroInstrOpcode::OpBinaryRegRegAmcMem : MicroInstrOpcode::OpBinaryRegRegMem) != expected)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PackedFloatMemoryPreservesEveryLane)
{
    const auto                                   base    = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg                           left    = MicroReg::floatReg(1);
    constexpr MicroReg                           loaded  = MicroReg::floatReg(2);
    const std::array<std::array<uint64_t, 4>, 4> samples = {{
        {0x8000000000000000, 0x7FF8000000001234, 0x3FF8000000000000, 0x7FF0000000004321},
        {0x800000007FC01234, 0x3F8000007F801234, 0x7F800000FF800000, 0x3F7FFFFE3F800001},
        {0x3FF0000000000001, 0x3FEFFFFFFFFFFFFE, 0xBFF0000000000000, 0x8000000000000000},
        {0x3F8000013F800001, 0x8000000000000000, 0x3F7FFFFE3F7FFFFE, 0xBF800000BF800000},
    }};
    for (const auto op : {MicroOp::VecAddF32, MicroOp::VecAddF64, MicroOp::VecSubF32, MicroOp::VecSubF64,
                          MicroOp::VecMulF32, MicroOp::VecMulF64, MicroOp::VecDivF32, MicroOp::VecDivF64,
                          MicroOp::VecMinF32, MicroOp::VecMinF64, MicroOp::VecMaxF32, MicroOp::VecMaxF64})
    {
        for (uint32_t destination = 0; destination < 3; ++destination)
        {
            const MicroReg result = destination == 1 ? left : destination == 2 ? loaded
                                                                               : MicroReg::floatReg(3);
            for (const auto& sample : samples)
            {
                std::array<uint64_t, 12> reference{};
                for (const bool optimize : {false, true})
                {
                    // The right vector starts at an eight-byte displacement:
                    // the fused memory operand must accept unaligned vectors.
                    std::array<uint64_t, 12> values = {sample[0], sample[1], UINT64_MAX, sample[2], sample[3]};
                    MicroBuilder             builder(ctx);
                    builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                    builder.emitLoadVecRegMem(loaded, base, 24, MicroOpBits::B128);
                    builder.emitOpBinaryRegRegReg(result, left, loaded, op, MicroOpBits::B128);
                    builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
                    builder.emitLoadMemReg(base, 64, left, MicroOpBits::B128);
                    builder.emitClearReg(loaded, MicroOpBits::B128);
                    builder.emitRet();
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                    if (!optimize)
                        reference = values;
                    else if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem) != 1)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PackedFloatMemoryKeepsReadWidthAndBarriers)
{
    constexpr MicroReg base   = MicroReg::intReg(0);
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(loaded, base, 24, mode == 1 ? MicroOpBits::B64 : MicroOpBits::B128);
        if (mode == 2)
            builder.emitLoadMemReg(base, 24, left, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(result, left, loaded, MicroOp::VecSubF64, MicroOpBits::B128);
        if (mode == 3)
            builder.emitLoadMemReg(base, 64, loaded, MicroOpBits::B128);
        builder.emitClearReg(loaded, MicroOpBits::B128);
        builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem) != (mode == 0 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CommutedFloatMemoryKeepsScalarBits)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const std::array<uint64_t, 3> samples = bits == MicroOpBits::B32
                                                    ? std::array<uint64_t, 3>{0, 0x80000000, 0xC0400000}
                                                    : std::array<uint64_t, 3>{0, 0x8000000000000000, 0xC008000000000000};
        for (const auto op : {MicroOp::FloatAdd, MicroOp::FloatMultiply})
        {
            for (const uint64_t first : samples)
            {
                for (const uint64_t second : samples)
                {
                    std::array<uint64_t, 8> reference{};
                    for (const bool optimize : {false, true})
                    {
                        std::array<uint64_t, 8> values = {first, 0x89ABCDEF01234567, second, UINT64_MAX};
                        MicroBuilder            builder(ctx);
                        auto                    cfg = builder.backendBuildCfg();
                        cfg.math.noNaN              = true;
                        builder.setBackendBuildCfg(cfg);
                        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                        builder.emitLoadRegMem(loaded, base, 16, bits);
                        builder.emitOpBinaryRegRegReg(result, loaded, left, op, bits);
                        builder.emitClearReg(loaded, MicroOpBits::B128);
                        builder.emitLoadMemReg(base, 32, result, bits);
                        builder.emitClearReg(result, MicroOpBits::B128);
                        builder.emitLoadMemReg(base, 48, left, MicroOpBits::B128);
                        builder.emitRet();
                        SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                        if (!optimize)
                            reference = values;
                        else if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem) != 1)
                            return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_NonDestructiveFloatMemoryChecksMotionAndLanes)
{
    enum class Case
    {
        Direct,
        Commute,
        StrictCommute,
        LiveUpper,
        LiveCarrier,
        AliasStore,
        ChangedBase,
        ClaimedGap,
        SubtractLeft,
        Indexed,
        IndexedChangedIndex,
        IndexedAliasStore,
        IndexedLiveCarrier,
        ProductToAccumulate
    };
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (const auto test : {Case::Direct, Case::Commute, Case::StrictCommute, Case::LiveUpper, Case::LiveCarrier, Case::AliasStore, Case::ChangedBase, Case::ClaimedGap, Case::SubtractLeft, Case::Indexed, Case::IndexedChangedIndex, Case::IndexedAliasStore, Case::IndexedLiveCarrier, Case::ProductToAccumulate})
    {
        MicroBuilder builder(ctx);
        auto         cfg = builder.backendBuildCfg();
        cfg.math.noNaN   = test != Case::StrictCommute;
        cfg.math.fma     = test == Case::ProductToAccumulate;
        builder.setBackendBuildCfg(cfg);
        if (test == Case::Indexed || test == Case::IndexedChangedIndex || test == Case::IndexedAliasStore || test == Case::IndexedLiveCarrier)
            builder.emitLoadAmcRegMem(loaded, MicroOpBits::B64, base, MicroReg::intReg(8), 8, 16, MicroOpBits::B64);
        else
            builder.emitLoadRegMem(loaded, base, 16, MicroOpBits::B64);
        const auto loadRef = builder.instructions().lastInstructionRef();
        builder.emitLoadRegImm(MicroReg::intReg(9), ApInt(17, 64), MicroOpBits::B64);
        const auto gapRef = builder.instructions().lastInstructionRef();
        if (test == Case::AliasStore || test == Case::IndexedAliasStore)
            builder.emitLoadMemReg(base, 16, left, MicroOpBits::B64);
        if (test == Case::IndexedChangedIndex)
            builder.emitOpBinaryRegImm(MicroReg::intReg(8), ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (test == Case::ChangedBase)
            builder.emitOpBinaryRegImm(base, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        const bool commute = test == Case::Commute || test == Case::StrictCommute || test == Case::LiveUpper || test == Case::SubtractLeft;
        builder.emitOpBinaryRegRegReg(result, commute ? loaded : left, commute ? left : loaded, test == Case::SubtractLeft ? MicroOp::FloatSubtract : test == Case::ProductToAccumulate ? MicroOp::FloatMultiply
                                                                                                                                                                                        : MicroOp::FloatAdd,
                                      MicroOpBits::B64);
        const auto opRef = builder.instructions().lastInstructionRef();
        if (test == Case::ProductToAccumulate)
            builder.emitOpBinaryRegReg(left, result, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 32, result, test == Case::LiveUpper ? MicroOpBits::B128 : MicroOpBits::B64);
        if (test == Case::LiveCarrier || test == Case::IndexedLiveCarrier)
            builder.emitLoadMemReg(base, 48, loaded, MicroOpBits::B128);
        builder.emitClearReg(loaded, MicroOpBits::B128);
        builder.emitClearReg(result, MicroOpBits::B128);
        builder.emitRet();

        X64Encoder              encoder(ctx);
        PostRaPeephole::Context context;
        context.builder     = &builder;
        context.storage     = &builder.instructions();
        context.operands    = &builder.operands();
        context.encoder     = &encoder;
        context.floatReturn = CallConv::get(CallConvKind::C).floatReturn;
        if (test == Case::ClaimedGap)
            context.claimAll({gapRef});
        PostRaPeephole::foldFloatMemoryOperands(context);
        const bool folded = context.isClaimed(loadRef);
        if (folded != (test == Case::Direct || test == Case::Commute || test == Case::Indexed))
            return Result::Error;
        if (folded && (!context.isClaimed(gapRef) || !context.isClaimed(opRef)))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_NonDestructiveFloatMemoryMovesOneRelocation)
{
    for (const bool duplicate : {false, true})
    {
        MicroBuilder       builder(ctx);
        constexpr MicroReg left   = MicroReg::floatReg(1);
        constexpr MicroReg loaded = MicroReg::floatReg(2);
        constexpr MicroReg result = MicroReg::floatReg(3);
        builder.emitLoadRegMem(loaded, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        const auto            loadRef = builder.instructions().lastInstructionRef();
        const MicroRelocation relocation{
            .kind           = MicroRelocation::Kind::GlobalInitAddress,
            .form           = MicroRelocation::Form::Relative32,
            .instructionRef = loadRef,
            .targetAddress  = 0x1000,
        };
        builder.addRelocation(relocation);
        if (duplicate)
            builder.addRelocation(relocation);
        builder.emitOpBinaryRegRegReg(result, left, loaded, MicroOp::FloatSubtract, MicroOpBits::B64);
        const auto opRef = builder.instructions().lastInstructionRef();
        builder.emitClearReg(loaded, MicroOpBits::B128);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem) != (duplicate ? 0u : 1u))
            return Result::Error;
        for (const auto& moved : builder.codeRelocations())
            if (moved.instructionRef != (duplicate ? loadRef : opRef) || !moved.hasSameTarget(relocation))
                return Result::Error;
        if (!duplicate)
        {
            const auto* op     = builder.instructions().ptr(opRef);
            const auto  useDef = op->collectUseDef(builder.operands(), &encoder);
            if (useDef.defs.size() != 1 || useDef.defs[0] != result ||
                std::ranges::find(useDef.uses, left) == useDef.uses.end() ||
                std::ranges::find(useDef.uses, loaded) != useDef.uses.end())
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_RipFloatLoadFoldsIntoThreeOperandOp)
{
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);
    constexpr MicroReg xmm1 = MicroReg::floatReg(1);
    const MicroReg     rip  = MicroReg::instructionPointer();

    MicroBuilder builder(ctx);
    builder.emitClearReg(xmm1, MicroOpBits::B32);
    builder.emitLoadRegMem(xmm1, rip, 0, MicroOpBits::B32);

    MicroInstrRef loadRef = MicroInstrRef::invalid();
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        if (it->op == MicroInstrOpcode::LoadRegMem)
            loadRef = it.current;
    if (loadRef.isInvalid())
        return Result::Error;

    builder.addRelocation({
        .kind           = MicroRelocation::Kind::ConstantAddress,
        .form           = MicroRelocation::Form::Relative32,
        .instructionRef = loadRef,
        .constantShard  = 0,
        .constantOffset = 0,
    });
    builder.emitOpBinaryRegRegReg(xmm0, xmm0, xmm1, MicroOp::FloatMultiply, MicroOpBits::B32);

    builder.emitLoadRegReg(xmm1, xmm0, MicroOpBits::B64);
    builder.emitLoadRegMem(xmm0, rip, 0, MicroOpBits::B64);
    MicroInstrRef restoredLoadRef = MicroInstrRef::invalid();
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        if (it->op == MicroInstrOpcode::LoadRegMem)
            restoredLoadRef = it.current;
    if (restoredLoadRef.isInvalid() || restoredLoadRef == loadRef)
        return Result::Error;
    builder.addRelocation({
        .kind           = MicroRelocation::Kind::ConstantAddress,
        .form           = MicroRelocation::Form::Relative32,
        .instructionRef = restoredLoadRef,
        .constantShard  = 0,
        .constantOffset = 8,
    });
    builder.emitOpBinaryRegRegReg(xmm0, xmm1, xmm0, MicroOp::FloatMultiply, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != 2)
        return Result::Error;

    for (const MicroRelocation& relocation : builder.codeRelocations())
    {
        const MicroInstr* relocated = builder.instructions().ptr(relocation.instructionRef);
        if (!relocated || relocated->op != MicroInstrOpcode::OpBinaryRegMem)
            return Result::Error;
        const MicroInstrOperand* ops = relocated->ops(builder.operands());
        if (!ops || ops[0].reg != xmm0 || !ops[1].reg.isInstructionPointer() ||
            (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
            ops[3].microOp != MicroOp::FloatMultiply)
            return Result::Error;
    }

    // ANDPS/ANDPD read an aligned full 128-bit memory operand. Neither a
    // relocated scalar constant nor an eight-byte stack spill promises that.
    MicroBuilder bitwise(ctx);
    bitwise.emitClearReg(xmm1, MicroOpBits::B64);
    bitwise.emitLoadRegMem(xmm1, rip, 0, MicroOpBits::B64);
    MicroInstrRef maskLoadRef = MicroInstrRef::invalid();
    for (auto it = bitwise.instructions().view().begin(); it != bitwise.instructions().view().end(); ++it)
        if (it->op == MicroInstrOpcode::LoadRegMem)
            maskLoadRef = it.current;
    if (maskLoadRef.isInvalid())
        return Result::Error;
    bitwise.addRelocation({
        .kind           = MicroRelocation::Kind::ConstantAddress,
        .form           = MicroRelocation::Form::Relative32,
        .instructionRef = maskLoadRef,
        .constantShard  = 0,
        .constantOffset = 16,
    });
    bitwise.emitOpBinaryRegRegReg(xmm0, xmm0, xmm1, MicroOp::FloatAnd, MicroOpBits::B64);
    bitwise.emitRet();
    X64Encoder bitwiseEncoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(bitwise, &bitwiseEncoder));
    if (Backend::Unittest::countOpcode(bitwise, MicroInstrOpcode::LoadRegMem) != 1 ||
        Backend::Unittest::countOpcode(bitwise, MicroInstrOpcode::OpBinaryRegRegReg) != 1 ||
        bitwise.codeRelocations().front().instructionRef != maskLoadRef)
        return Result::Error;

    for (const MicroOp op : {MicroOp::FloatAnd, MicroOp::FloatXor})
    {
        MicroBuilder spill(ctx);
        spill.emitLoadRegMem(xmm1, CallConv::get(CallConvKind::Swag).stackPointer, 8, MicroOpBits::B64);
        spill.emitOpBinaryRegRegReg(xmm0, xmm0, xmm1, op, MicroOpBits::B64);
        spill.emitRet();
        X64Encoder spillEncoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(spill, &spillEncoder));
        if (Backend::Unittest::countOpcode(spill, MicroInstrOpcode::LoadRegMem) != 1 ||
            Backend::Unittest::countOpcode(spill, MicroInstrOpcode::OpBinaryRegRegReg) != 1 ||
            Backend::Unittest::countOpcode(spill, MicroInstrOpcode::OpBinaryRegMem) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedFloatAccumulationUsesMemoryAdd)
{
    constexpr MicroReg base        = MicroReg::intReg(7);
    constexpr MicroReg index       = MicroReg::intReg(1);
    constexpr MicroReg accumulated = MicroReg::floatReg(3);
    constexpr MicroReg addend      = MicroReg::floatReg(4);

    MicroBuilder builder(ctx);
    builder.emitLoadAmcRegMem(accumulated, MicroOpBits::B64, base, index, 8, 16, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(accumulated, addend, MicroOp::FloatAdd, MicroOpBits::B64);
    builder.emitLoadAmcMemReg(base, index, 8, 16, MicroOpBits::B64, accumulated, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegAmcMem) != 1)
        return Result::Error;

    bool hasAdd   = false;
    bool hasStore = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegAmcMem && ops &&
            ops[0].reg == addend && ops[1].reg == base && ops[2].reg == index &&
            ops[3].opBits == MicroOpBits::B64 && ops[5].valueU64 == 8 &&
            ops[6].valueU64 == 16 && ops[7].microOp == MicroOp::FloatAdd)
            hasAdd = true;
        if (inst.op == MicroInstrOpcode::LoadAmcMemReg && ops &&
            ops[0].reg == base && ops[1].reg == index && ops[2].reg == addend &&
            ops[5].valueU64 == 8 && ops[6].valueU64 == 16)
            hasStore = true;
    }
    if (!hasAdd || !hasStore)
        return Result::Error;

    MicroBuilder differentSlot(ctx);
    differentSlot.emitLoadAmcRegMem(accumulated, MicroOpBits::B64, base, index, 8, 16, MicroOpBits::B64);
    differentSlot.emitOpBinaryRegReg(accumulated, addend, MicroOp::FloatAdd, MicroOpBits::B64);
    differentSlot.emitLoadAmcMemReg(base, index, 8, 24, MicroOpBits::B64, accumulated, MicroOpBits::B64);
    differentSlot.emitRet();
    X64Encoder differentSlotEncoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(differentSlot, &differentSlotEncoder));
    if (Backend::Unittest::countOpcode(differentSlot, MicroInstrOpcode::OpBinaryRegAmcMem) != 0)
        return Result::Error;

    MicroBuilder liveAddend(ctx);
    liveAddend.emitLoadAmcRegMem(accumulated, MicroOpBits::B64, base, index, 8, 16, MicroOpBits::B64);
    liveAddend.emitOpBinaryRegReg(accumulated, addend, MicroOp::FloatAdd, MicroOpBits::B64);
    liveAddend.emitLoadAmcMemReg(base, index, 8, 16, MicroOpBits::B64, accumulated, MicroOpBits::B64);
    liveAddend.emitLoadRegReg(MicroReg::floatReg(5), addend, MicroOpBits::B64);
    liveAddend.emitRet();
    X64Encoder liveAddendEncoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(liveAddend, &liveAddendEncoder));
    if (Backend::Unittest::countOpcode(liveAddend, MicroInstrOpcode::OpBinaryRegAmcMem) != 0)
        return Result::Error;

    MicroBuilder differentWidth(ctx);
    differentWidth.emitLoadAmcRegMem(accumulated, MicroOpBits::B64, base, index, 8, 16, MicroOpBits::B32);
    differentWidth.emitOpBinaryRegReg(accumulated, addend, MicroOp::FloatAdd, MicroOpBits::B64);
    differentWidth.emitLoadAmcMemReg(base, index, 8, 16, MicroOpBits::B64, accumulated, MicroOpBits::B64);
    differentWidth.emitRet();
    X64Encoder differentWidthEncoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(differentWidth, &differentWidthEncoder));
    if (Backend::Unittest::countOpcode(differentWidth, MicroInstrOpcode::OpBinaryRegAmcMem) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedFloatCompareUsesMemoryOperand)
{
    constexpr MicroReg base   = MicroReg::intReg(7);
    constexpr MicroReg index  = MicroReg::intReg(1);
    constexpr MicroReg result = MicroReg::intReg(8);
    constexpr MicroReg lhs    = MicroReg::floatReg(3);
    constexpr MicroReg loaded = MicroReg::floatReg(4);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool keepLoaded : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadAmcRegMem(loaded, bits, base, index, 8, 16, bits);
            builder.emitCmpRegReg(lhs, loaded, bits);
            builder.emitSetCondReg(result, MicroCond::Above);
            if (keepLoaded)
                builder.emitLoadMemReg(base, 24, loaded, bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegAmc) != (keepLoaded ? 0 : 1) ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != (keepLoaded ? 1 : 0))
                return Result::Error;

            if (!keepLoaded)
            {
                bool found = false;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    if (inst.op != MicroInstrOpcode::CmpRegAmc)
                        continue;
                    const auto* ops = inst.ops(builder.operands());
                    found           = ops && ops[0].reg == lhs && ops[1].reg == base && ops[2].reg == index && ops[3].opBits == bits && ops[5].valueU64 == 8 && ops[6].valueU64 == 16;
                }
                if (!found)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// An indexed qword inserted as the high half reads exactly eight bytes and
// preserves the first vector's low half. A live temporary or a different
// output register must keep the original sequence.
SWC_TEST_BEGIN(PostRAPeephole_IndexedQwordUnpackUsesMemoryInsert)
{
    constexpr MicroReg base   = MicroReg::intReg(7);
    constexpr MicroReg index  = MicroReg::intReg(1);
    constexpr MicroReg source = MicroReg::floatReg(3);
    constexpr MicroReg loaded = MicroReg::floatReg(4);
    constexpr MicroReg other  = MicroReg::floatReg(5);
    for (const uint32_t test : {0u, 1u, 2u, 3u})
    {
        MicroBuilder      builder(ctx);
        const MicroOpBits bits = test == 3 ? MicroOpBits::B32 : MicroOpBits::B64;
        builder.emitLoadAmcRegMem(loaded, bits, base, index, 8, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(test == 2 ? other : source, source, loaded, MicroOp::VecUnpackLo64, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 32, test == 2 ? other : source, MicroOpBits::B128);
        if (test == 1)
            builder.emitStoreVecMemReg(base, 48, loaded, MicroOpBits::B128);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecInsertHigh64Amc) != (test == 0 ? 1 : 0))
            return Result::Error;
        if (test == 0)
        {
            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::VecInsertHigh64Amc)
                    continue;
                const auto* ops = inst.ops(builder.operands());
                if (!ops || ops[0].reg != source || ops[1].reg != base || ops[2].reg != index ||
                    ops[3].opBits != MicroOpBits::B64 || ops[5].valueU64 != 8 || ops[6].valueU64 != 16)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A scalar float copied only as the second operand of a three-operand
// operation: the operation reads the source.
// A two-operand float operation whose result is copied away is widened to the
// three-operand form and computes into the destination: `xmm1 *= xmm2 ;
// movapd xmm0, xmm1` becomes `vmulsd xmm0, xmm1, xmm2`. The fixture's
// untyped return observes all lanes, so the result copy must cover them too.
SWC_TEST_BEGIN(PostRAPeephole_TwoOperandFloatResultCopy_TakesThreeOperands)
{
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);
    constexpr MicroReg xmm1 = MicroReg::floatReg(1);
    constexpr MicroReg xmm2 = MicroReg::floatReg(2);
    MicroBuilder       builder(ctx);
    X64Encoder         encoder(ctx);
    builder.emitOpBinaryRegReg(xmm1, xmm2, MicroOp::FloatMultiply, MicroOpBits::B64);
    builder.emitLoadRegReg(xmm0, xmm1, MicroOpBits::B128);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops &&
            ops[0].reg == xmm0 && ops[1].reg == xmm1 && ops[2].reg == xmm2)
            return Result::Continue;
    }
    return Result::Error;
}
SWC_TEST_END()

// A zero materialized in a scratch register and copied away is materialized in
// the destination instead; a scratch register still read afterwards keeps both.
SWC_TEST_BEGIN(PostRAPeephole_ClearThenCopy_ClearsTheDestination)
{
    constexpr MicroReg xmm0    = MicroReg::floatReg(0);
    constexpr MicroReg scratch = MicroReg::floatReg(3);
    constexpr MicroReg kept    = MicroReg::floatReg(4);

    for (const bool scratchStaysLive : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitClearReg(scratch, MicroOpBits::B64);
        builder.emitLoadRegReg(kept, scratch, MicroOpBits::B64);
        if (scratchStaysLive)
            builder.emitOpBinaryRegReg(xmm0, scratch, MicroOp::FloatAdd, MicroOpBits::B64);
        else
            builder.emitOpBinaryRegReg(xmm0, kept, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));

        const uint32_t copies = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg);
        if (copies != (scratchStaysLive ? 1u : 0u))
            return Result::Error;

        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::ClearReg)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (!ops || ops[0].reg != (scratchStaysLive ? scratch : kept))
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// A constant reloaded into a register that still holds it is erased; a write to
// that register in between keeps the second load.
SWC_TEST_BEGIN(PostRAPeephole_RepeatedImmediate_KeepsOnlyTheFirst)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg rdx = MicroReg::intReg(3);

    for (const bool clobbered : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(rax, ApInt(255, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(rcx, ApInt(255, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(rdx, rax, MicroCond::Greater, MicroOpBits::B64);
        if (clobbered)
            builder.emitLoadRegImm(rax, ApInt(7, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(rax, ApInt(255, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(rcx, rax, MicroCond::Greater, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));

        const uint32_t loads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm);
        if (loads != (clobbered ? 3u : 1u))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// A live register keeps its immediate value across an arbitrarily long
// straight-line sequence of stores to unrelated addresses.
SWC_TEST_BEGIN(PostRAPeephole_RepeatedImmediate_AcrossLongBlock)
{
    constexpr MicroReg rax  = MicroReg::intReg(0);
    constexpr MicroReg rcx  = MicroReg::intReg(1);
    constexpr MicroReg rdx  = MicroReg::intReg(3);
    constexpr MicroReg base = MicroReg::intReg(6);

    for (const bool clobbered : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(rax, ApInt(255, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(rcx, ApInt(255, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(rdx, rax, MicroCond::Greater, MicroOpBits::B64);
        for (uint32_t i = 0; i < 10; ++i)
        {
            builder.emitLoadMemReg(base, 8 * (i + 1), rcx, MicroOpBits::B64);
            if (clobbered && i == 4)
                builder.emitLoadRegImm(rax, ApInt(7, 64), MicroOpBits::B64);
        }
        builder.emitLoadRegImm(rax, ApInt(255, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(rcx, ApInt(255, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(rdx, rax, MicroCond::Greater, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 88, rdx, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));

        const uint32_t loads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm);
        if (loads != (clobbered ? 3u : 1u))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatCopyForwardsIntoThreeOperandOp)
{
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);
    constexpr MicroReg xmm1 = MicroReg::floatReg(1);
    constexpr MicroReg xmm2 = MicroReg::floatReg(2);
    for (const MicroOpBits copyBits : {MicroOpBits::B32, MicroOpBits::B64, MicroOpBits::B128})
    {
        for (const MicroOpBits readBits : {MicroOpBits::B32, MicroOpBits::B64})
        {
            for (const bool clobbered : {false, true})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegReg(xmm1, xmm2, copyBits);
                if (clobbered)
                    builder.emitLoadRegMem(xmm2, MicroReg::intReg(8), 0, MicroOpBits::B128);
                builder.emitOpBinaryRegRegReg(xmm0, xmm0, xmm1, MicroOp::FloatMultiply, readBits);
                const auto multiply = builder.instructions().lastInstructionRef();
                builder.emitRet();
                SWC_RESULT(runPostRaPeepholePass(builder));
                const auto* inst    = builder.instructions().ptr(multiply);
                const bool  forward = !clobbered && getNumBits(copyBits) >= getNumBits(readBits);
                if (!inst || inst->op != MicroInstrOpcode::OpBinaryRegRegReg ||
                    inst->ops(builder.operands())[2].reg != (forward ? xmm2 : xmm1))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp rcx, 0xF0 ; mov rax, K ; mov rdx, other ; cmov(cond) rax, rdx ;
    // [rdx read again] ; ret
    void emitCarrySelect(MicroBuilder& builder, uint64_t kept, uint64_t selected, MicroCond cond, bool otherLive)
    {
        constexpr MicroReg rax = MicroReg::intReg(0);
        constexpr MicroReg rcx = MicroReg::intReg(1);
        constexpr MicroReg rdx = MicroReg::intReg(3);
        constexpr MicroReg r8  = MicroReg::intReg(8);

        builder.emitCmpRegImm(rcx, ApInt(0xF0, 64), MicroOpBits::B8);
        builder.emitLoadRegImm(rax, ApInt(kept, 64), MicroOpBits::B32);
        builder.emitLoadRegImm(rdx, ApInt(selected, 64), MicroOpBits::B32);
        builder.emitLoadCondRegReg(rax, rdx, cond, MicroOpBits::B32);
        if (otherLive)
            builder.emitLoadMemReg(r8, 0, rdx, MicroOpBits::B32);
        builder.emitRet();
    }

    // The carry instruction left in place of the select, and the constant
    // loaded into rax.
    bool findCarryResult(const MicroBuilder& builder, MicroInstrOpcode& outOp, uint64_t& outBase)
    {
        constexpr MicroReg rax = MicroReg::intReg(0);
        outOp                  = MicroInstrOpcode::Nop;
        outBase                = UINT64_MAX;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegImm && ops[0].reg == rax)
                outBase = ops[2].valueU64;
            if (inst.op == MicroInstrOpcode::SubtractBorrowRegImm || inst.op == MicroInstrOpcode::AddCarryRegImm)
                outOp = inst.op;
            if (inst.op == MicroInstrOpcode::LoadCondRegReg)
                return false;
        }
        return outOp != MicroInstrOpcode::Nop;
    }
}

// `c < 0xF0 ? 3 : 4` subtracts the carry from 4.
SWC_TEST_BEGIN(PostRAPeephole_CarrySelectOfConstants_Borrows)
{
    MicroBuilder builder(ctx);
    emitCarrySelect(builder, 4, 3, MicroCond::Below, false);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    MicroInstrOpcode op   = MicroInstrOpcode::Nop;
    uint64_t         base = 0;
    if (!findCarryResult(builder, op, base) || op != MicroInstrOpcode::SubtractBorrowRegImm || base != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `c >= 0xF0 ? 8 : 7` subtracts the carry from 8, the constant selected
// without carry.
SWC_TEST_BEGIN(PostRAPeephole_CarrySelectOfConstants_BorrowsFromSelectedBase)
{
    MicroBuilder builder(ctx);
    emitCarrySelect(builder, 7, 8, MicroCond::AboveOrEqual, false);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    MicroInstrOpcode op   = MicroInstrOpcode::Nop;
    uint64_t         base = 0;
    if (!findCarryResult(builder, op, base) || op != MicroInstrOpcode::SubtractBorrowRegImm || base != 8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `c < 0xF0 ? 5 : 4` adds the carry to 4.
SWC_TEST_BEGIN(PostRAPeephole_CarrySelectOfConstants_Adds)
{
    MicroBuilder builder(ctx);
    emitCarrySelect(builder, 4, 5, MicroCond::Below, false);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    MicroInstrOpcode op   = MicroInstrOpcode::Nop;
    uint64_t         base = 0;
    if (!findCarryResult(builder, op, base) || op != MicroInstrOpcode::AddCarryRegImm || base != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Constants two apart, or a selected register still read, keep the select.
SWC_TEST_BEGIN(PostRAPeephole_CarrySelectOfConstants_Kept)
{
    for (const bool otherLive : {false, true})
    {
        MicroBuilder builder(ctx);
        emitCarrySelect(builder, 4, otherLive ? 3 : 2, MicroCond::Below, otherLive);
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        MicroInstrOpcode op   = MicroInstrOpcode::Nop;
        uint64_t         base = 0;
        if (findCarryResult(builder, op, base))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // xor eax, eax ; cmp ecx, <rhs> ; set(cond) al ; add eax, offset
    void emitCarryOffset(MicroBuilder& builder, MicroCond cond, bool compareWithZero, uint64_t offset)
    {
        constexpr MicroReg rax = MicroReg::intReg(0);
        constexpr MicroReg rcx = MicroReg::intReg(1);
        constexpr MicroReg rdx = MicroReg::intReg(3);
        constexpr MicroReg r8  = MicroReg::intReg(8);

        builder.emitClearReg(rax, MicroOpBits::B32);
        if (compareWithZero)
            builder.emitCmpRegImm(rcx, ApInt(uint64_t{0}, 64), MicroOpBits::B32);
        else
            builder.emitCmpRegReg(rcx, rdx, MicroOpBits::B32);
        builder.emitSetCondReg(rax, cond);
        builder.emitOpBinaryRegImm(rax, ApInt(offset, 64), MicroOp::Add, MicroOpBits::B32);
        builder.emitLoadMemReg(r8, 0, rax, MicroOpBits::B32);
        builder.emitRet();
    }

    bool hasCarryImmediate(const MicroBuilder& builder, MicroInstrOpcode op, uint64_t value)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == op && inst.ops(builder.operands())[2].valueU64 == value)
                return true;
        }
        return false;
    }
}

// setae al ; add eax, 9 is 10 - CF: SBB by -10, in the dword's own width.
SWC_TEST_BEGIN(PostRAPeephole_InverseCarryOffset_Borrows)
{
    MicroBuilder builder(ctx);
    emitCarryOffset(builder, MicroCond::AboveOrEqual, false, 9);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (!hasCarryImmediate(builder, MicroInstrOpcode::SubtractBorrowRegImm, 0xFFFFFFF6))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// sete al ; add eax, -10 turns into cmp ecx, 1 ; adc eax, -10, whose
// immediate stays within the dword the encoder takes.
SWC_TEST_BEGIN(PostRAPeephole_ZeroTestNegativeOffset_AddsDwordImmediate)
{
    MicroBuilder builder(ctx);
    emitCarryOffset(builder, MicroCond::Equal, true, 0xFFFFFFFFFFFFFFF6);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (!hasCarryImmediate(builder, MicroInstrOpcode::AddCarryRegImm, 0xFFFFFFF6))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// mov rax, rcx ; imul rax, K becomes the three-operand multiply.
SWC_TEST_BEGIN(PostRAPeephole_CopyIntoIntegerMultiply_TakesThreeOperands)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(rax, rcx, bits);
        builder.emitOpBinaryRegImm(rax, ApInt(16843010, 64), MicroOp::MultiplySigned, bits);
        builder.emitLoadMemReg(r8, 0, rax, bits);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        bool folded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::LoadRegReg)
                return Result::Error;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegImm && ops[0].reg == rax && ops[1].reg == rcx &&
                ops[2].opBits == bits && ops[4].valueU64 == 16843010)
                folded = true;
        }
        if (!folded)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A comparison repeated after a join goes when every path still carries its flags. The
// three-operand multiply writes them, unlike a load, so the comparison must stay.
SWC_TEST_BEGIN(PostRAPeephole_MultiplyBeforeJoin_KeepsRepeatedCompare)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg rdx = MicroReg::intReg(2);
    constexpr MicroReg rbx = MicroReg::intReg(3);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    for (const bool multiplies : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef labelElse = builder.createLabel();
        const MicroLabelRef labelJoin = builder.createLabel();
        builder.emitCmpRegImm(rax, ApInt(uint64_t{0}, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelElse);
        builder.emitLoadRegMem(rcx, r8, 0, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
        builder.placeLabel(labelElse);
        if (multiplies)
            builder.emitOpBinaryRegRegImm(rcx, rbx, ApInt(uint64_t{0x38}, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
        else
            builder.emitLoadRegMem(rcx, r8, 8, MicroOpBits::B64);
        builder.placeLabel(labelJoin);
        builder.emitCmpRegImm(rax, ApInt(uint64_t{0}, 32), MicroOpBits::B32);
        builder.emitSetCondReg(rdx, MicroCond::Equal);
        builder.emitLoadMemReg(r8, 16, rcx, MicroOpBits::B64);
        builder.emitLoadMemReg(r8, 24, rdx, MicroOpBits::B8);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != (multiplies ? 2u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An immediate past a signed dword has no three-operand form.
SWC_TEST_BEGIN(PostRAPeephole_WideMultiplyImmediate_Kept)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(rax, rcx, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rax, ApInt(0x123456789ull, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitLoadMemReg(r8, 0, rax, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// imul rcx, K ; mov rax, rcx names the product where it is wanted.
SWC_TEST_BEGIN(PostRAPeephole_MultiplyIntoResultCopy_TakesThreeOperands)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(rcx, r8, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rcx, ApInt(16843010, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitLoadRegReg(rax, rcx, MicroOpBits::B64);
    // The multiplied register is reloaded, so nothing can read the product
    // through it and the copy cannot be forwarded away.
    builder.emitLoadRegMem(rcx, r8, 16, MicroOpBits::B64);
    builder.emitLoadMemReg(r8, 8, rax, MicroOpBits::B64);
    builder.emitLoadMemReg(r8, 24, rcx, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    bool folded = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == rax && ops[1].reg == rcx)
            return Result::Error;
        if (inst.op == MicroInstrOpcode::OpBinaryRegRegImm && ops[0].reg == rax && ops[1].reg == rcx && ops[4].valueU64 == 16843010)
            folded = true;
    }
    return folded ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A multiplied register still read afterwards keeps its product.
SWC_TEST_BEGIN(PostRAPeephole_MultiplyStillRead_KeepsCopy)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(rcx, r8, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rcx, ApInt(16843010, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitLoadRegReg(rax, rcx, MicroOpBits::B64);
    builder.emitLoadMemReg(r8, 16, rcx, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp rcx, rdx ; je .L ; [cmp again] ; setae al ; .L: ret
    void emitCompareAroundBranch(MicroBuilder& builder, bool sameCompare)
    {
        constexpr MicroReg rax = MicroReg::intReg(0);
        constexpr MicroReg rcx = MicroReg::intReg(1);
        constexpr MicroReg rdx = MicroReg::intReg(3);
        constexpr MicroReg r8  = MicroReg::intReg(8);

        const MicroLabelRef exit = builder.createLabel();
        builder.emitCmpRegReg(rcx, rdx, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitCmpRegReg(rcx, sameCompare ? rdx : r8, MicroOpBits::B64);
        builder.emitSetCondReg(rax, MicroCond::AboveOrEqual);
        builder.placeLabel(exit);
        builder.emitRet();
    }
}

// The exit block reads the flags the loop's compare left.
SWC_TEST_BEGIN(PostRAPeephole_CompareRepeatedAfterBranch_Erased)
{
    MicroBuilder builder(ctx);
    emitCompareAroundBranch(builder, true);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A comparison of other values is its own.
SWC_TEST_BEGIN(PostRAPeephole_DifferentCompareAfterBranch_Kept)
{
    MicroBuilder builder(ctx);
    emitCompareAroundBranch(builder, false);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The first comparison's flags also cover a copied value after the branch.
SWC_TEST_BEGIN(PostRAPeephole_CopiedCompareAfterBranch_Erased)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    MicroBuilder       builder(ctx);
    const auto         exit = builder.createLabel();
    builder.emitLoadRegReg(rcx, rax, MicroOpBits::B64);
    builder.emitCmpRegImm(rax, ApInt(0, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
    builder.emitCmpRegImm(rcx, ApInt(0, 64), MicroOpBits::B32);
    builder.emitSetCondReg(rax, MicroCond::Less);
    builder.placeLabel(exit);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A join may reuse flags only when every path preserves the compared bits
// and reaches an identical producer. Observe signed, unsigned and overflow flags.
SWC_TEST_BEGIN(PostRAPeephole_JoinComparePreservesAllIncomingFlags)
{
    const CallConv&    conv     = CallConv::get(CallConvKind::C);
    const MicroReg     base     = conv.intArgRegs[0];
    const MicroReg     value    = conv.intReturn;
    constexpr MicroReg selector = MicroReg::intReg(8);
    constexpr MicroReg other    = MicroReg::intReg(9);
    constexpr MicroReg result   = MicroReg::intReg(10);
    for (uint32_t variant = 0; variant < 10; ++variant)
    {
        for (const uint64_t input : {0ull, 1ull, 2ull, 0xFFFFFFFFFFFFFFFFull, 0x8000000000000000ull, 0x7FFFFFFFFFFFFFFFull})
        {
            for (const uint64_t path : {0ull, 1ull})
            {
                std::array<uint64_t, 4> reference;
                for (const bool optimize : {false, true})
                {
                    MicroBuilder builder(ctx);
                    const auto   right            = builder.createLabel();
                    const auto   join             = builder.createLabel();
                    const auto   early            = builder.createLabel();
                    const auto   done             = builder.createLabel();
                    const auto   emitRegisterTest = [&](MicroReg left, MicroReg right, MicroOpBits bits) {
                        builder.emitCmpRegReg(left, right, bits);
                        builder.instructions().ptr(builder.instructions().lastInstructionRef())->op = MicroInstrOpcode::TestRegReg;
                    };
                    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
                    builder.emitLoadRegMem(selector, base, 8, MicroOpBits::B64);
                    builder.emitLoadRegImm(other, ApInt(1, 64), MicroOpBits::B64);
                    emitRegisterTest(selector, selector, MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, right);
                    const auto compare = [&](bool rightArm) {
                        const MicroOpBits width = rightArm && variant == 4 ? MicroOpBits::B32 : MicroOpBits::B64;
                        if (variant == 6)
                            builder.emitCmpRegReg(value, other, width);
                        else if (variant == 7)
                        {
                            builder.emitCmpRegImm(value, ApInt(1, 64), width);
                            builder.instructions().ptr(builder.instructions().lastInstructionRef())->op = MicroInstrOpcode::TestRegImm;
                        }
                        else if (variant == 8)
                            emitRegisterTest(value, other, width);
                        else
                            builder.emitCmpRegImm(value, ApInt(rightArm && variant == 1 ? 2 : 1, 64), width);
                    };
                    compare(false);
                    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, early);
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
                    builder.placeLabel(right);
                    if (variant != 9)
                        compare(true);
                    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, early);
                    if (variant == 2)
                        emitRegisterTest(selector, selector, MicroOpBits::B64);
                    if (variant == 3 || variant == 5)
                        builder.emitLoadRegImm(value, ApInt(7, 64), variant == 5 ? MicroOpBits::B8 : MicroOpBits::B64);
                    builder.placeLabel(join);
                    compare(false);
                    for (const auto& [condition, offset] : {std::pair{MicroCond::Less, 16ull}, {MicroCond::Below, 17ull}, {MicroCond::Overflow, 18ull}, {MicroCond::Zero, 19ull}})
                    {
                        builder.emitSetCondReg(result, condition);
                        builder.emitLoadMemReg(base, offset, result, MicroOpBits::B8);
                    }
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
                    builder.placeLabel(early);
                    builder.emitLoadMemImm(base, 16, ApInt(0, 32), MicroOpBits::B32);
                    builder.placeLabel(done);
                    builder.emitRet();

                    std::array<uint64_t, 4> values = {input, path, 0xFEDCBA9876543210ull, 0x0123456789ABCDEFull};
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                    if (!optimize)
                        reference = values;
                    else if (values != reference)
                        return Result::Error;
                    if (optimize && (variant == 0 || variant == 6 || variant == 7 || variant == 8))
                    {
                        MicroInstrOpcode opcode = MicroInstrOpcode::CmpRegImm;
                        if (variant == 6)
                            opcode = MicroInstrOpcode::CmpRegReg;
                        else if (variant == 7)
                            opcode = MicroInstrOpcode::TestRegImm;
                        else if (variant == 8)
                            opcode = MicroInstrOpcode::TestRegReg;
                        const uint32_t comparisons = Backend::Unittest::countOpcode(builder, opcode);
                        if (comparisons != (variant == 8 ? 3u : 2u))
                            return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ReusesSignedAddOverflowFlag)
{
    constexpr MicroReg left  = MicroReg::intReg(8);
    constexpr MicroReg right = MicroReg::intReg(9);
    constexpr MicroReg sum   = MicroReg::intReg(10);
    constexpr MicroReg mask  = MicroReg::intReg(11);
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;

    for (const MicroCond condition : {MicroCond::Sign, MicroCond::NotSign})
        for (const bool maskLive : {false, true})
        {
            MicroBuilder builder(ctx);
            const auto   done = builder.createLabel();
            builder.emitLoadAddressAmcRegMem(sum, MicroOpBits::B64, left, right, 1, 0, MicroOpBits::B64);
            builder.emitLoadRegReg(mask, sum, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(mask, left, MicroOp::Xor, MicroOpBits::B64);
            builder.emitLoadRegReg(left, sum, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(left, right, MicroOp::Xor, MicroOpBits::B64);
            builder.emitCmpRegReg(mask, left, MicroOpBits::B64);
            builder.instructions().ptr(builder.instructions().lastInstructionRef())->op = MicroInstrOpcode::TestRegReg;
            builder.emitJumpToLabel(condition, MicroOpBits::B32, done);
            builder.emitLoadMemReg(stack, 16, sum, MicroOpBits::B64);
            builder.placeLabel(done);
            if (maskLive)
                builder.emitLoadMemReg(stack, 24, left, MicroOpBits::B64);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::TestRegReg) != (maskLive ? 1u : 0u))
                return Result::Error;
            const auto flag     = condition == MicroCond::Sign ? MicroCond::Overflow : MicroCond::NotOverflow;
            const auto expected = maskLive ? condition : flag;
            uint32_t   branches = 0;
            for (const auto& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::JumpCond)
                    continue;
                if (inst.ops(builder.operands())[0].cpuCond != expected)
                    return Result::Error;
                ++branches;
            }
            if (branches != 1)
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PreservesCompareAcrossWordByteSwap)
{
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value = MicroReg::intReg(8);
    constexpr MicroReg left  = MicroReg::intReg(9);
    constexpr MicroReg right = MicroReg::intReg(10);
    constexpr MicroReg flag  = MicroReg::intReg(11);

    for (const bool below : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B16);
        builder.emitLoadRegMem(left, base, 8, MicroOpBits::B64);
        builder.emitLoadRegMem(right, base, 16, MicroOpBits::B64);
        builder.emitCmpRegReg(left, right, MicroOpBits::B64);
        builder.emitSetCondReg(flag, MicroCond::Below);
        builder.emitLoadMemReg(base, 24, flag, MicroOpBits::B8);
        builder.emitOpUnaryReg(value, MicroOp::ByteSwap, MicroOpBits::B16);
        builder.emitCmpRegReg(left, right, MicroOpBits::B64);
        builder.emitSetCondReg(flag, MicroCond::Below);
        builder.emitLoadMemReg(base, 32, flag, MicroOpBits::B8);
        builder.emitLoadMemReg(base, 40, value, MicroOpBits::B16);
        builder.emitRet();

        // ROL sets CF opposite to the ordered comparison for both cases.
        std::array<uint64_t, 6> values = {below ? 0x00FFull : 0xFF00ull, below ? 0ull : 2ull, 1, 0, 0, 0};
        SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), true));
        const uint64_t expectedFlag = below ? 1 : 0;
        if (values[3] != expectedFlag || values[4] != expectedFlag || values[5] != (below ? 0xFF00ull : 0x00FFull))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_JoinCompareRejectsUnknownFlagsAndCycles)
{
    constexpr MicroReg value = MicroReg::intReg(0);
    constexpr MicroReg other = MicroReg::intReg(8);
    for (uint32_t variant = 0; variant < 7; ++variant)
    {
        MicroBuilder builder(ctx);
        const auto   join = builder.createLabel();
        const auto   exit = builder.createLabel();
        if (variant == 5)
            builder.emitLoadLabelAddress(other, join);
        builder.emitCmpRegImm(value, ApInt(1, 64), variant == 3 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        if (variant == 1)
            builder.emitCallReg(other, CallConvKind::Swag, 0, 0);
        if (variant == 2)
            builder.emitLoadRegImm(value, ApInt(7, 8), MicroOpBits::B8);
        if (variant == 4)
        {
            const auto cycle = builder.createLabel();
            builder.placeLabel(cycle);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, cycle);
        }
        if (variant == 6)
            builder.emitOpUnaryReg(other, MicroOp::Add, MicroOpBits::B64);
        builder.placeLabel(join);
        builder.emitCmpRegImm(value, ApInt(1, 64), MicroOpBits::B64);
        const MicroInstrRef compare = builder.instructions().lastInstructionRef();
        builder.emitSetCondReg(other, MicroCond::Less);
        builder.placeLabel(exit);
        builder.emitRet();
        X64Encoder              encoder(ctx);
        PostRaPeephole::Context context;
        context.storage   = &builder.instructions();
        context.operands  = &builder.operands();
        context.encoder   = &encoder;
        context.builder   = &builder;
        const bool erased = PostRaPeephole::tryEraseCompareAtJoin(context, compare, *builder.instructions().ptr(compare));
        if (erased != (variant == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Wide stores must write exactly the two original chunks, with no assumption
// about nearby padding, alignment, volatile accesses or a changed source.
SWC_TEST_BEGIN(PostRAPeephole_WideZeroStoresPreserveBytesAndFlags)
{
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg zero  = MicroReg::floatReg(0);
    constexpr MicroReg other = MicroReg::intReg(8);
    constexpr MicroReg flag  = MicroReg::intReg(10);
    for (uint32_t variant = 0; variant < 16; ++variant)
    {
        std::array<uint64_t, 48> reference;
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 48> values;
            for (uint32_t i = 0; i < values.size(); ++i)
                values[i] = 0xFEDCBA9876543210ull ^ i;
            MicroBuilder builder(ctx);
            const auto   join = builder.createLabel();
            builder.emitLoadRegImm(other, ApInt(0x8000000000000000ull, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(other, ApInt(1, 64), MicroOpBits::B64);
            if (variant == 10)
                builder.emitLoadAddressRegMem(other, base, 64, MicroOpBits::B64);
            builder.emitLoadRegMem(MicroReg::floatReg(1), base, 128, MicroOpBits::B128);
            builder.emitLoadRegMem(zero, base, 128, MicroOpBits::B128);
            if (variant != 5)
                builder.emitClearReg(zero, variant == 14 ? MicroOpBits::B64 : MicroOpBits::B128);
            const uint64_t first  = variant == 13 ? 0ull - 16 : variant == 15 ? 0ull - 80
                                                                              : 8;
            uint64_t       second = first + 16;
            if (variant == 2)
                second = first + 24;
            else if (variant == 3)
                second = first + 8;
            else if (variant == 4)
                second = first - 16;
            builder.emitLoadMemReg(base, first, zero, variant == 9 ? MicroOpBits::B64 : MicroOpBits::B128);
            if (variant == 6)
                builder.emitLoadRegMem(zero, base, 128, MicroOpBits::B128);
            if (variant == 8)
                builder.placeLabel(join);
            if (variant == 11)
                builder.emitClearReg(MicroReg::floatReg(1), MicroOpBits::B128);
            if (variant == 7)
                builder.emitStoreVolatileMemReg(base, second, zero, MicroOpBits::B128);
            else
                builder.emitLoadMemReg(variant == 10 ? other : base, second, variant == 11 ? MicroReg::floatReg(1) : zero, MicroOpBits::B128);
            const uint32_t chunks = variant == 0 ? 6 : variant == 12 ? 5
                                                                     : 4;
            for (uint32_t i = 2; i < chunks; ++i)
                builder.emitLoadMemReg(base, first + i * 16, zero, MicroOpBits::B128);
            builder.emitLoadMemReg(base, 160, MicroReg::floatReg(1), MicroOpBits::B128);
            builder.emitSetCondReg(flag, MicroCond::Overflow);
            builder.emitLoadMemReg(base, 152, flag, MicroOpBits::B8);
            builder.emitRet();
            X64Encoder encoder(ctx);
            if (optimize)
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder, base));
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data() + 16));
            if (!optimize)
                reference = values;
            else
            {
                uint32_t expected = 0;
                if (variant == 0)
                    expected = 3;
                else if (variant == 1 || (variant >= 12 && variant != 13))
                    expected = 2;
                if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreZero32MemReg) != expected)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A narrow copy cannot stand in for a wider comparison.
SWC_TEST_BEGIN(PostRAPeephole_NarrowCopyBeforeCompare_KeepsTest)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    MicroBuilder       builder(ctx);
    const auto         exit = builder.createLabel();
    builder.emitLoadRegReg(rcx, rax, MicroOpBits::B8);
    builder.emitCmpRegImm(rax, ApInt(0, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
    builder.emitCmpRegImm(rcx, ApInt(0, 64), MicroOpBits::B32);
    builder.emitSetCondReg(rax, MicroCond::Less);
    builder.placeLabel(exit);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // [add eax, ecx (dword) | add rax, rcx (qword)] ; mov eax, eax ; store rax
    void emitSelfCopyAfter(MicroBuilder& builder, MicroOpBits writeBits)
    {
        constexpr MicroReg rax = MicroReg::intReg(0);
        constexpr MicroReg rcx = MicroReg::intReg(1);
        constexpr MicroReg r8  = MicroReg::intReg(8);

        builder.emitLoadRegMem(rax, r8, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(rcx, r8, 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(rax, rcx, MicroOp::Add, writeBits);
        builder.emitLoadRegReg(rax, rax, MicroOpBits::B32);
        builder.emitLoadMemReg(r8, 16, rax, MicroOpBits::B64);
        builder.emitRet();
    }

    uint32_t countSelfCopies(const MicroBuilder& builder)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == ops[1].reg)
                ++count;
        }
        return count;
    }
}

// After a dword write the upper half is clear: `mov eax, eax` goes.
SWC_TEST_BEGIN(PostRAPeephole_SelfCopyAfterDwordWrite_Erased)
{
    MicroBuilder builder(ctx);
    emitSelfCopyAfter(builder, MicroOpBits::B32);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return countSelfCopies(builder) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// After a qword write it still clears something.
SWC_TEST_BEGIN(PostRAPeephole_SelfCopyAfterQwordWrite_Kept)
{
    MicroBuilder builder(ctx);
    emitSelfCopyAfter(builder, MicroOpBits::B64);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return countSelfCopies(builder) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SelfCopyBeforeNarrowForeignCall_Erased)
{
    const CallConv& conv = CallConv::get(CallConvKind::SystemVAMD64);
    SymbolFunction  callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::SemaCompleted);
    AttributeList   attributes;
    attributes.hasForeign = true;
    callee.setAttributes(ctx, attributes);
    callee.setReturnTypeRef(ctx.typeMgr().typeVoid());
    SymbolVariable first(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable floating(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable last(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    first.setTypeRef(ctx.typeMgr().typeU64());
    floating.setTypeRef(ctx.typeMgr().typeF64());
    last.setTypeRef(ctx.typeMgr().typeU32());
    callee.addParameter(&first);
    callee.addParameter(&floating);
    callee.addParameter(&last);

    struct Case
    {
        uint32_t lane;
        bool     fixedPrototype;
        bool     interveningRead;
        bool     erased;
    };
    constexpr Case cases[] = {{1, true, false, true}, {0, true, false, false}, {1, false, false, false}, {1, true, true, false}};
    for (const Case& test : cases)
    {
        for (const bool signExtend : {false, true})
        {
            MicroBuilder   builder(ctx);
            const MicroReg reg = conv.intArgRegs[test.lane];
            if (signExtend)
                builder.emitLoadSignedExtendRegReg(reg, reg, MicroOpBits::B64, MicroOpBits::B32);
            else
                builder.emitLoadRegReg(reg, reg, MicroOpBits::B32);
            const auto extension = builder.instructions().lastInstructionRef();
            if (test.interveningRead)
                builder.emitLoadMemReg(MicroReg::intReg(8), 0, reg, MicroOpBits::B64);
            CallFloatArgs floats;
            floats.setWidth(0, 64);
            builder.emitCallExtern(&callee, CallConvKind::SystemVAMD64, 3, floats, test.fixedPrototype);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            if ((builder.instructions().ptr(extension) == nullptr) != test.erased)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // xorps xmm1, xmm1 ; [movss xmm1, [r8] | cvtsi2ss xmm1, eax] ; movss [r8 + 8], xmm1
    void emitFloatClearBefore(MicroBuilder& builder, bool fullWrite)
    {
        constexpr MicroReg rax  = MicroReg::intReg(0);
        constexpr MicroReg r8   = MicroReg::intReg(8);
        constexpr MicroReg xmm1 = MicroReg::floatReg(1);

        builder.emitLoadRegMem(rax, r8, 16, MicroOpBits::B32);
        builder.emitClearReg(xmm1, MicroOpBits::B32);
        if (fullWrite)
            builder.emitLoadRegMem(xmm1, r8, 0, MicroOpBits::B32);
        else
            builder.emitOpBinaryRegReg(xmm1, rax, MicroOp::ConvertIntToFloat, MicroOpBits::B32);
        builder.emitLoadMemReg(r8, 8, xmm1, MicroOpBits::B32);
        builder.emitRet();
    }
}

// A scalar load replaces the whole register the clear zeroed.
SWC_TEST_BEGIN(PostRAPeephole_FloatClearBeforeLoad_Erased)
{
    MicroBuilder builder(ctx);
    emitFloatClearBefore(builder, true);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A conversion writes only the low lane: its clear stays.
SWC_TEST_BEGIN(PostRAPeephole_FloatClearBeforeConversion_Kept)
{
    MicroBuilder builder(ctx);
    emitFloatClearBefore(builder, false);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // vmaxss xmm3, xmm0, xmm1 ; movss xmm0, xmm3 ; [movss [r8 + 8], xmm3] ; ret
    void emitFloatResultCopy(MicroBuilder& builder, bool temporaryReadAfter)
    {
        constexpr MicroReg r8   = MicroReg::intReg(8);
        constexpr MicroReg xmm0 = MicroReg::floatReg(0);
        constexpr MicroReg xmm1 = MicroReg::floatReg(1);
        constexpr MicroReg xmm3 = MicroReg::floatReg(3);

        builder.emitLoadRegMem(xmm0, r8, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(xmm1, r8, 4, MicroOpBits::B32);
        builder.emitOpBinaryRegRegReg(xmm3, xmm0, xmm1, MicroOp::FloatMax, MicroOpBits::B32);
        builder.emitLoadRegReg(xmm0, xmm3, MicroOpBits::B32);
        if (temporaryReadAfter)
            builder.emitLoadMemReg(r8, 8, xmm3, MicroOpBits::B32);
        builder.emitLoadMemReg(r8, 12, xmm0, MicroOpBits::B32);
        builder.emitRet();
    }
}

// The maximum is computed where it is returned.
SWC_TEST_BEGIN(PostRAPeephole_FloatBinaryResultCopy_Folded)
{
    MicroBuilder builder(ctx);
    emitFloatResultCopy(builder, false);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    // A load may first become the producer's memory operand. Its result copy
    // folds on the next sweep, including when the producer carries a relocation.
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
    {
        MicroPrinter::print(ctx, builder.instructions(), builder.operands(), MicroRegPrintMode::Concrete, &encoder, &builder);
        return Result::Error;
    }
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if ((inst.op == MicroInstrOpcode::OpBinaryRegRegReg || inst.op == MicroInstrOpcode::OpBinaryRegRegMem) && inst.ops(builder.operands())[0].reg != MicroReg::floatReg(0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The temporary is read again: the copy stays.
SWC_TEST_BEGIN(PostRAPeephole_FloatBinaryResultCopyLiveTemporary_Kept)
{
    MicroBuilder builder(ctx);
    emitFloatResultCopy(builder, true);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // cmp rcx, rdx ; set(less) al ; set(greater) cl ; sub cl, al ; movsx eax, cl ; ret
    void emitThreeWayBytes(MicroBuilder& builder, MicroCond less, MicroCond greater)
    {
        constexpr MicroReg rax = MicroReg::intReg(0);
        constexpr MicroReg rcx = MicroReg::intReg(1);
        constexpr MicroReg rdx = MicroReg::intReg(2);

        builder.emitCmpRegReg(rcx, rdx, MicroOpBits::B64);
        builder.emitSetCondReg(rax, less);
        builder.emitSetCondReg(rcx, greater);
        builder.emitOpBinaryRegReg(rcx, rax, MicroOp::Subtract, MicroOpBits::B8);
        builder.emitLoadSignedExtendRegReg(rax, rcx, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitRet();
    }
}

// The unsigned `a < b` byte is the carry: sbb subtracts it from the flags.
SWC_TEST_BEGIN(PostRAPeephole_UnsignedThreeWayUsesBorrow)
{
    MicroBuilder builder(ctx);
    emitThreeWayBytes(builder, MicroCond::Below, MicroCond::Above);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SubtractBorrowRegImm) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The signed `a < b` byte is not a flag: both bytes stay.
SWC_TEST_BEGIN(PostRAPeephole_SignedThreeWayKeepsBytes)
{
    MicroBuilder builder(ctx);
    emitThreeWayBytes(builder, MicroCond::Less, MicroCond::Greater);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SubtractBorrowRegImm) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A dword conversion writes the dword register: `mov eax, eax` after it goes.
SWC_TEST_BEGIN(PostRAPeephole_SelfCopyAfterDwordConversion_Erased)
{
    constexpr MicroReg rax  = MicroReg::intReg(0);
    constexpr MicroReg r8   = MicroReg::intReg(8);
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(xmm0, r8, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegReg(rax, xmm0, MicroOp::ConvertFloatToInt, MicroOpBits::B32);
    builder.emitLoadRegReg(rax, rax, MicroOpBits::B32);
    builder.emitLoadMemReg(r8, 8, rax, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_MovesSpillReloadBeforeRegisterOverwrite)
{
    const MicroReg     base     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg oldValue = MicroReg::floatReg(2);
    constexpr MicroReg newValue = MicroReg::floatReg(9);
    constexpr MicroReg saved    = MicroReg::floatReg(12);

    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadMemReg(base, 48, oldValue, MicroOpBits::B64);
        builder.emitLoadRegReg(oldValue, newValue, MicroOpBits::B64);
        builder.emitLoadRegMem(variant == 2 ? newValue : saved, base, variant == 1 ? 56 : 48, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholePass(builder));
        if (variant == 0)
        {
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0 ||
                !hasLoadRegReg(builder, saved, oldValue) || !hasLoadRegReg(builder, oldValue, newValue))
                return Result::Error;
        }
        else if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A converted value copied for a conditional selection can be produced in
// that destination when its old register is read only by the comparison.
SWC_TEST_BEGIN(PostRAPeephole_FloatConversionCopyBeforeCompare)
{
    constexpr MicroReg rax  = MicroReg::intReg(0);
    constexpr MicroReg rcx  = MicroReg::intReg(1);
    constexpr MicroReg r8   = MicroReg::intReg(8);
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);

    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(xmm0, r8, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(rax, xmm0, MicroOp::ConvertFloatToInt, MicroOpBits::B64);
        const MicroInstrRef conversionRef = builder.instructions().lastInstructionRef();
        builder.emitLoadRegReg(rcx, rax, MicroOpBits::B64);
        if (mode == 1)
            builder.emitLoadMemReg(r8, 8, rax, MicroOpBits::B64);
        if (mode == 2)
            builder.emitLoadRegImm(rcx, ApInt(7, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(rax, ApInt(255, 64), MicroOpBits::B64);
        const MicroInstrRef comparisonRef = builder.instructions().lastInstructionRef();
        if (mode == 3)
            builder.emitLoadMemReg(r8, 8, rax, MicroOpBits::B64);
        builder.emitLoadRegImm(rax, ApInt(255, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(rcx, rax, MicroCond::Greater, MicroOpBits::B64);
        builder.emitLoadMemReg(r8, 16, rcx, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const auto* conversion = builder.instructions().ptr(conversionRef);
        const auto* comparison = builder.instructions().ptr(comparisonRef);
        if (!conversion || !comparison || conversion->ops(builder.operands())[0].reg != (mode == 0 ? rcx : rax) ||
            comparison->ops(builder.operands())[0].reg != (mode == 0 ? rcx : rax))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `dec ; cmp 0 ; setge` reads the sign `dec` left: `dec ; setns`.
SWC_TEST_BEGIN(PostRAPeephole_SignedOrderAgainstZeroReadsSign)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(rax, r8, 0, MicroOpBits::B64);
    builder.emitOpUnaryReg(rax, MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCmpRegImm(rax, ApInt(0, 64), MicroOpBits::B64);
    builder.emitSetCondReg(rcx, MicroCond::GreaterOrEqual);
    builder.emitLoadMemReg(r8, 8, rcx, MicroOpBits::B8);
    builder.emitLoadMemReg(r8, 16, rax, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::SetCondReg && inst.ops(builder.operands())[1].cpuCond != MicroCond::NotSign)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `cmp r, 0` clears the carry and overflow flags, so after the arithmetic
// that produced `r` an unsigned order against zero reads ZF (`ja` is `jne`,
// `jbe` is `je`) and a signed one SF. Every condition after each producer, at
// each width and on the boundary values, runs the same as the unoptimized code;
// a widened dword result answers only the unsigned orders.
SWC_TEST_BEGIN(PostRAPeephole_OrderAgainstZeroReadsProducerFlags)
{
    const MicroReg     base    = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value   = MicroReg::intReg(8);
    constexpr MicroReg other   = MicroReg::intReg(9);
    const auto         execute = [&](MicroOpBits bits, bool widened, uint32_t producer, MicroCond condition, bool branch, uint64_t input) -> Result {
        const MicroOpBits       cmpBits = widened ? MicroOpBits::B64 : bits;
        std::array<uint64_t, 4> reference{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 4> values = {input, 0, 0, 0};
            MicroBuilder            builder(ctx);
            builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
            switch (producer)
            {
                case 0:
                    builder.emitOpUnaryReg(value, MicroOp::Subtract, bits);
                    break;
                case 1:
                    builder.emitOpUnaryReg(value, MicroOp::Add, bits);
                    break;
                case 2:
                    builder.emitOpUnaryReg(value, MicroOp::Negate, bits);
                    break;
                case 3:
                    builder.emitOpBinaryRegImm(value, ApInt(5, getNumBits(bits)), MicroOp::Subtract, bits);
                    break;
                default:
                    builder.emitOpBinaryRegReg(value, value, MicroOp::Add, bits);
                    break;
            }
            builder.emitCmpRegImm(value, ApInt(0, getNumBits(cmpBits)), cmpBits);
            if (branch)
            {
                const auto taken = builder.createLabel();
                const auto done  = builder.createLabel();
                builder.emitJumpToLabel(condition, MicroOpBits::B32, taken);
                builder.emitLoadMemImm(base, 16, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
                builder.placeLabel(taken);
                builder.emitLoadMemImm(base, 16, ApInt(1, 64), MicroOpBits::B64);
                builder.placeLabel(done);
            }
            else
            {
                builder.emitSetCondReg(other, condition);
                builder.emitLoadMemReg(base, 16, other, MicroOpBits::B8);
            }
            builder.emitLoadMemReg(base, 24, value, MicroOpBits::B64);
            builder.emitRet();
            if (optimize)
            {
                X64Encoder encoder(ctx);
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                const bool unsignedOrder = condition == MicroCond::Above || condition == MicroCond::BelowOrEqual || condition == MicroCond::NotAbove;
                const bool signedOrder   = condition == MicroCond::Less || condition == MicroCond::GreaterOrEqual;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != (unsignedOrder || (signedOrder && !widened) ? 0u : 1u))
                    return Result::Error;
            }
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
            if (!optimize)
                reference = values;
            else if (values != reference)
                return Result::Error;
        }
        return Result::Continue;
    };

    for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t sign = 1ull << (getNumBits(bits) - 1);
        for (const bool widened : {false, true})
        {
            if (widened && bits != MicroOpBits::B32)
                continue;
            for (uint32_t producer = 0; producer < 5; ++producer)
                for (const auto condition : {MicroCond::Above, MicroCond::BelowOrEqual, MicroCond::NotAbove, MicroCond::AboveOrEqual,
                                             MicroCond::Below, MicroCond::Less, MicroCond::GreaterOrEqual})
                    for (const bool branch : {false, true})
                    {
                        // The encoder spells that jump `jbe`, never `jna`.
                        if (branch && condition == MicroCond::NotAbove)
                            continue;
                        for (const uint64_t input : {uint64_t{0}, uint64_t{1}, uint64_t{2}, uint64_t{5}, sign - 1, sign, sign + 1,
                                                     getBitsMask(bits), uint64_t{0xFFFFFFFF00000001ull}, uint64_t{UINT64_MAX}})
                            SWC_RESULT(execute(bits, widened, producer, condition, branch, input));
                    }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop's unsigned high multiply needs rax, which holds nothing live: the
// legalized multiply loads it without saving it around the loop.
SWC_TEST_BEGIN(Legalize_LoopMultiplyHighDoesNotSaveDeadRax)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    constexpr MicroReg r9  = MicroReg::intReg(9);

    MicroBuilder        builder(ctx);
    const MicroLabelRef loop = builder.createLabel();
    builder.emitLoadRegMem(rcx, r8, 0, MicroOpBits::B64);
    builder.emitLoadRegImm(r9, ApInt(0xCCCCCCCCCCCCCCCDull, 64), MicroOpBits::B64);
    builder.placeLabel(loop);
    builder.emitOpBinaryRegReg(rcx, r9, MicroOp::MultiplyHighUnsigned, MicroOpBits::B64);
    builder.emitCmpRegImm(rcx, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, loop);
    builder.emitLoadMemReg(r8, 0, rcx, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runLegalizePass(builder, encoder));
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops[1].reg == rax && ops[0].reg != rcx)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // and eax, 1 (dword) ; cmp rax, 0 (qword) ; set(cond) cl ; store
    void emitWidenedZeroCompare(MicroBuilder& builder, MicroCond cond)
    {
        constexpr MicroReg rax = MicroReg::intReg(0);
        constexpr MicroReg rcx = MicroReg::intReg(1);
        constexpr MicroReg r8  = MicroReg::intReg(8);

        builder.emitLoadRegMem(rax, r8, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rax, ApInt(1, 64), MicroOp::And, MicroOpBits::B32);
        builder.emitCmpRegImm(rax, ApInt(0, 64), MicroOpBits::B64);
        builder.emitSetCondReg(rcx, cond);
        builder.emitLoadMemReg(r8, 8, rcx, MicroOpBits::B8);
        builder.emitRet();
    }
}

// The dword result is its own zero extension: its ZF answers the qword test.
SWC_TEST_BEGIN(PostRAPeephole_QwordZeroTestOfDwordResultErased)
{
    MicroBuilder builder(ctx);
    emitWidenedZeroCompare(builder, MicroCond::Equal);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Its SF is bit 31, not bit 63: a sign test keeps the compare.
SWC_TEST_BEGIN(PostRAPeephole_QwordSignTestOfDwordResultKept)
{
    MicroBuilder builder(ctx);
    emitWidenedZeroCompare(builder, MicroCond::Less);
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `jbe .L ; jmp .M ; .L:` is `ja .M`.
SWC_TEST_BEGIN(PostRAPeephole_BranchOverJumpInverted)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    MicroBuilder        builder(ctx);
    const MicroLabelRef over = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();
    builder.emitLoadRegMem(rax, r8, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(rax, ApInt(3, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, over);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(over);
    builder.emitLoadMemReg(r8, 8, rax, MicroOpBits::B64);
    builder.placeLabel(done);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    uint32_t jumps = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::JumpCond)
            continue;
        ++jumps;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops[0].cpuCond != MicroCond::Above || ops[2].valueU64 != done.get())
            return Result::Error;
    }
    return jumps == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `je .L1 ... .L1: jmp .L2` is `je .L2`; a jump to a jump to itself stays put.
SWC_TEST_BEGIN(PostRAPeephole_JumpToJumpThreaded)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r8  = MicroReg::intReg(8);

    MicroBuilder        builder(ctx);
    const MicroLabelRef join = builder.createLabel();
    const MicroLabelRef spin = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();
    builder.emitLoadRegMem(rax, r8, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(rax, ApInt(3, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
    builder.emitCmpRegImm(rax, ApInt(5, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, spin);
    builder.emitLoadMemReg(r8, 8, rax, MicroOpBits::B64);
    builder.emitRet();
    builder.placeLabel(join);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(spin);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, spin);
    builder.placeLabel(done);
    builder.emitLoadMemReg(r8, 16, rax, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    bool threaded = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::JumpCond)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops[0].cpuCond != MicroCond::Equal)
            continue;
        if (ops[2].valueU64 == join.get())
            return Result::Error;
        if (ops[2].valueU64 == done.get())
            threaded = true;
    }
    return threaded ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SinkRipLoadIntoOneBranchArm)
{
    constexpr MicroReg value = MicroReg::floatReg(0);
    constexpr MicroReg test  = MicroReg::intReg(0);
    constexpr MicroReg base  = MicroReg::intReg(8);
    const MicroReg     rip   = MicroReg::instructionPointer();

    for (uint32_t variant = 0; variant < 6; ++variant)
    {
        MicroBuilder builder(ctx);
        const auto   hit  = builder.createLabel();
        const auto   done = builder.createLabel();
        if (variant == 2)
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, hit);
        builder.emitLoadRegMem(value, variant == 3 ? base : rip, 0, MicroOpBits::B64);
        const MicroInstrRef original = builder.instructions().lastInstructionRef();
        if (variant != 3)
            builder.addRelocation({
                .kind           = MicroRelocation::Kind::GlobalZeroAddress,
                .form           = MicroRelocation::Form::Relative32,
                .instructionRef = original,
            });
        if (variant == 4)
            builder.emitLoadMemReg(base, 32, base, MicroOpBits::B64);
        if (variant == 5)
            builder.emitCallReg(base, CallConvKind::Swag, 0, 0);
        builder.emitLoadRegMem(test, base, 0, MicroOpBits::B32);
        builder.emitCmpRegImm(test, ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, hit);
        if (variant == 1)
            builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitClearReg(value, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
        builder.placeLabel(hit);
        builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
        builder.placeLabel(done);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

        const MicroInstrRef relocated = variant == 3 ? original : builder.codeRelocations()[0].instructionRef;
        if ((variant == 0) != (relocated != original))
            return Result::Error;
        if (!builder.instructions().ptr(relocated) || builder.instructions().ptr(relocated)->op != MicroInstrOpcode::LoadRegMem)
            return Result::Error;
        if (variant == 0)
        {
            const MicroInstrRef previous     = builder.instructions().findPreviousInstructionRef(relocated);
            const MicroInstr*   previousInst = builder.instructions().ptr(previous);
            if (!previousInst || previousInst->op != MicroInstrOpcode::Label)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A scalar register copy retains the old destination's other lanes. The first
// input of a VEX scalar operation carries those lanes into its full result.
SWC_TEST_BEGIN(PostRAPeephole_FloatCopyPreservesObservedUpperLanes)
{
    constexpr MicroReg copied = MicroReg::floatReg(1);
    constexpr MicroReg source = MicroReg::floatReg(2);
    constexpr MicroReg other  = MicroReg::floatReg(3);
    constexpr MicroReg result = MicroReg::floatReg(4);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool fullCopy : {false, true})
        {
            for (uint32_t form = 0; form < 4; ++form)
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegMem(copied, base, 0, MicroOpBits::B128);
                builder.emitLoadRegMem(source, base, 16, MicroOpBits::B128);
                builder.emitLoadRegMem(result, base, 64, MicroOpBits::B128);
                builder.emitLoadRegMem(other, base, 80, MicroOpBits::B128);
                builder.emitLoadRegReg(copied, source, fullCopy ? MicroOpBits::B128 : bits);
                if (form == 0)
                    builder.emitOpBinaryRegRegReg(result, copied, other, MicroOp::FloatAdd, bits);
                else if (form == 1)
                    builder.emitOpBinaryRegReg(result, copied, MicroOp::FloatSqrt, bits);
                else if (form == 2)
                    builder.emitOpBinaryRegReg(result, copied, MicroOp::FloatAnd, bits);
                else
                    builder.emitOpBinaryRegRegReg(result, other, copied, MicroOp::FloatXor, bits);
                const auto consumer = builder.instructions().lastInstructionRef();
                builder.emitLoadMemReg(base, 32, result, MicroOpBits::B128);
                builder.emitLoadMemReg(base, 48, copied, MicroOpBits::B128);
                builder.emitRet();
                X64Encoder encoder(ctx);
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                const auto* inst = builder.instructions().ptr(consumer);
                if (!inst || inst->ops(builder.operands())[form == 3 ? 2 : 1].reg != (fullCopy ? source : copied))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatCopyFoldsPreserveDestinationUpperLanes)
{
    constexpr MicroReg destination = MicroReg::floatReg(1);
    constexpr MicroReg source      = MicroReg::floatReg(2);
    constexpr MicroReg other       = MicroReg::floatReg(3);
    constexpr MicroReg temporary   = MicroReg::floatReg(4);
    constexpr MicroReg base        = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool resultCopy : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegMem(destination, base, 0, MicroOpBits::B128);
            builder.emitLoadRegMem(source, base, 16, MicroOpBits::B128);
            builder.emitLoadRegMem(other, base, 64, MicroOpBits::B128);
            MicroInstrRef copy;
            if (resultCopy)
            {
                builder.emitOpBinaryRegRegReg(temporary, source, other, MicroOp::FloatMultiply, bits);
                builder.emitLoadRegReg(destination, temporary, bits);
                copy = builder.instructions().lastInstructionRef();
            }
            else
            {
                builder.emitLoadRegReg(destination, source, bits);
                copy = builder.instructions().lastInstructionRef();
                builder.emitOpBinaryRegReg(destination, other, MicroOp::FloatMultiply, bits);
            }
            builder.emitLoadMemReg(base, 32, destination, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            if (!builder.instructions().ptr(copy))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A later scalar overwrite kills only the low lane. Retargeting the producer
// would lose the upper lanes subsequently read through the original register.
SWC_TEST_BEGIN(PostRAPeephole_FloatResultCopyKeepsPartiallyOverwrittenSource)
{
    constexpr MicroReg destination = MicroReg::floatReg(1);
    constexpr MicroReg source      = MicroReg::floatReg(2);
    constexpr MicroReg other       = MicroReg::floatReg(3);
    constexpr MicroReg temporary   = MicroReg::floatReg(4);
    constexpr MicroReg base        = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegMem(source, base, 0, MicroOpBits::B128);
    builder.emitLoadRegMem(other, base, 16, MicroOpBits::B128);
    builder.emitOpBinaryRegRegReg(temporary, source, other, MicroOp::FloatMultiply, MicroOpBits::B64);
    const auto producer = builder.instructions().lastInstructionRef();
    builder.emitLoadRegReg(destination, temporary, MicroOpBits::B128);
    builder.emitLoadRegReg(temporary, other, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 32, temporary, MicroOpBits::B128);
    builder.emitLoadMemReg(base, 48, destination, MicroOpBits::B128);
    builder.emitRet();
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    const auto* inst = builder.instructions().ptr(producer);
    if (!inst || inst->ops(builder.operands())[0].reg != temporary)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatCopyLaneProofCrossesBranches)
{
    constexpr MicroReg copied = MicroReg::floatReg(1);
    constexpr MicroReg source = MicroReg::floatReg(2);
    constexpr MicroReg other  = MicroReg::floatReg(3);
    constexpr MicroReg result = MicroReg::floatReg(4);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool wideBranch : {false, true})
        {
            MicroBuilder builder(ctx);
            const auto   done = builder.createLabel();
            builder.emitLoadRegMem(copied, base, 0, MicroOpBits::B128);
            builder.emitLoadRegMem(source, base, 16, MicroOpBits::B128);
            builder.emitLoadRegMem(other, base, 32, MicroOpBits::B128);
            builder.emitLoadRegReg(copied, source, bits);
            builder.emitOpBinaryRegRegReg(result, copied, other, MicroOp::FloatAdd, bits);
            const auto consumer = builder.instructions().lastInstructionRef();
            builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
            builder.emitLoadMemReg(base, 48, result, wideBranch ? MicroOpBits::B128 : bits);
            builder.placeLabel(done);
            builder.emitLoadMemReg(base, 64, result, bits);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            const auto* inst = builder.instructions().ptr(consumer);
            if (!inst || inst->ops(builder.operands())[1].reg != (wideBranch ? copied : source))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedScalarMemoryKeepsOnlyObservedLanes)
{
    constexpr MicroReg copied = MicroReg::floatReg(1);
    constexpr MicroReg source = MicroReg::floatReg(2);
    constexpr MicroReg base   = MicroReg::intReg(8);
    constexpr MicroReg index  = MicroReg::intReg(9);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool upperObserved : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegMem(copied, base, 0, MicroOpBits::B128);
            builder.emitLoadRegMem(source, base, 16, MicroOpBits::B128);
            builder.emitLoadRegReg(copied, source, bits);
            const auto copy = builder.instructions().lastInstructionRef();
            builder.emitLoadRegMem(source, base, 32, MicroOpBits::B128);
            builder.emitOpBinaryRegAmcMem(copied, base, index, 8, 0, MicroOp::FloatMultiply, bits);
            builder.emitLoadMemReg(base, 48, copied, upperObserved ? MicroOpBits::B128 : bits);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            const auto* inst = builder.instructions().ptr(copy);
            if (!inst || inst->ops(builder.operands())[2].opBits != (upperObserved ? bits : MicroOpBits::B128))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Contraction may remove a product only when none of its scalar or retained
// upper lanes survives. Partial overwrites and uses on either branch count.
SWC_TEST_BEGIN(PostRAPeephole_FusedProductRespectsPolicyAndLaneLiveness)
{
    constexpr MicroReg accumulator = MicroReg::floatReg(0);
    constexpr MicroReg first       = MicroReg::floatReg(1);
    constexpr MicroReg second      = MicroReg::floatReg(2);
    constexpr MicroReg product     = MicroReg::floatReg(3);
    constexpr MicroReg base        = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const MicroOp operation : {MicroOp::FloatAdd, MicroOp::FloatSubtract})
        {
            for (const bool threeOperandMultiply : {false, true})
            {
                for (const bool threeOperandAdd : {false, true})
                {
                    for (uint32_t variant = 0; variant < 8; ++variant)
                    {
                        MicroBuilder             builder(ctx);
                        Runtime::BuildCfgBackend config{};
                        config.math.fma = variant != 1;
                        builder.setBackendBuildCfg(config);
                        if (threeOperandMultiply)
                            builder.emitOpBinaryRegRegReg(product, first, second, MicroOp::FloatMultiply, bits);
                        else
                            builder.emitOpBinaryRegReg(product, second, MicroOp::FloatMultiply, bits);
                        const auto multiply = builder.instructions().lastInstructionRef();
                        if (threeOperandAdd)
                            builder.emitOpBinaryRegRegReg(accumulator, accumulator, product, operation, bits);
                        else
                            builder.emitOpBinaryRegReg(accumulator, product, operation, bits);
                        const auto add = builder.instructions().lastInstructionRef();
                        builder.emitLoadMemReg(base, 0, accumulator, MicroOpBits::B128);
                        if (variant == 2)
                            builder.emitLoadMemReg(base, 16, product, bits);
                        if (variant == 3 || variant == 4)
                        {
                            builder.emitLoadRegReg(product, second, bits);
                            if (variant == 4)
                            {
                                builder.emitLoadRegMem(second, base, 32, bits);
                                builder.emitOpBinaryRegRegReg(first, product, second, MicroOp::FloatAdd, bits);
                            }
                            builder.emitLoadMemReg(base, 16, variant == 4 ? first : product, MicroOpBits::B128);
                        }
                        if (variant == 5)
                        {
                            const auto done = builder.createLabel();
                            builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
                            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
                            builder.emitLoadMemReg(base, 16, product, bits);
                            builder.placeLabel(done);
                        }
                        if (variant == 6)
                        {
                            builder.emitLoadRegMem(product, base, 32, bits);
                            builder.emitLoadMemReg(base, 16, product, MicroOpBits::B128);
                        }
                        if (variant == 7)
                            builder.emitCallReg(MicroReg::intReg(9), CallConvKind::Swag);
                        builder.emitRet();
                        X64Encoder encoder(ctx);
                        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                        const bool  fused  = variant == 0 || variant == 6;
                        const auto* result = builder.instructions().ptr(add);
                        if (!result || (result->op == MicroInstrOpcode::OpTernaryRegRegReg) != fused)
                            return Result::Error;
                        if (!fused)
                            continue;
                        const auto* ops = result->ops(builder.operands());
                        if (ops[0].reg != accumulator || ops[1].reg != (threeOperandMultiply ? first : product) ||
                            ops[2].reg != second || ops[3].opBits != bits || ops[4].microOp != (operation == MicroOp::FloatAdd ? MicroOp::FloatAddProduct : MicroOp::FloatSubtractProduct) ||
                            builder.instructions().ptr(multiply) != nullptr)
                            return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Reusing a factor changes which register supplies the retained upper lanes.
// Cover both product positions, input aliases, and independent result observers.
SWC_TEST_BEGIN(PostRAPeephole_FusedProductReusesMultiplyInput)
{
    constexpr MicroReg left      = MicroReg::floatReg(0);
    constexpr MicroReg right     = MicroReg::floatReg(1);
    constexpr MicroReg addend    = MicroReg::floatReg(2);
    constexpr MicroReg temporary = MicroReg::floatReg(3);
    constexpr MicroReg base      = MicroReg::intReg(8);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const auto operation : {MicroOp::FloatAdd, MicroOp::FloatSubtract})
        {
            for (const auto output : {addend, left, right})
            {
                for (const bool productIsOutput : {false, true})
                {
                    for (const bool productFirst : {false, true})
                    {
                        for (uint32_t variant = 0; variant < 5; ++variant)
                        {
                            const auto               product         = productIsOutput ? output : temporary;
                            const bool               upperObserved   = variant == 2 || variant == 4;
                            const bool               productObserved = variant == 3 || variant == 4;
                            MicroBuilder             builder(ctx);
                            Runtime::BuildCfgBackend config{};
                            config.math.fma = variant != 1;
                            builder.setBackendBuildCfg(config);
                            builder.setRetUsesAbiRegs(false, false);
                            if (product == left)
                                builder.emitOpBinaryRegReg(product, right, MicroOp::FloatMultiply, bits);
                            else
                                builder.emitOpBinaryRegRegReg(product, left, right, MicroOp::FloatMultiply, bits);
                            const auto multiply = builder.instructions().lastInstructionRef();
                            builder.emitOpBinaryRegRegReg(output, productFirst ? product : addend, productFirst ? addend : product, operation, bits);
                            const auto accumulate = builder.instructions().lastInstructionRef();
                            builder.emitLoadMemReg(base, 0, output, upperObserved ? MicroOpBits::B128 : bits);
                            if (productObserved)
                                builder.emitLoadMemReg(base, 16, product, bits);
                            builder.emitRet();
                            X64Encoder encoder(ctx);
                            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

                            const auto upperSource = productFirst ? left : addend;

                            const bool expected = variant != 1 && product != addend &&
                                                  (operation != MicroOp::FloatSubtract || !productFirst) &&
                                                  (!productObserved || product == output) && (!upperObserved || upperSource == output);

                            const auto* result = builder.instructions().ptr(accumulate);
                            if (!result || (result->op == MicroInstrOpcode::OpTernaryRegRegReg) != expected)
                                return Result::Error;
                            if (!expected)
                                continue;
                            const auto* ops                    = result->ops(builder.operands());
                            const bool  accumulatorDestination = output == addend;
                            const auto  fusedOp                = accumulatorDestination ? (operation == MicroOp::FloatAdd ? MicroOp::FloatAddProduct : MicroOp::FloatSubtractProduct) : (operation == MicroOp::FloatAdd ? MicroOp::FloatProductAdd : MicroOp::FloatProductSubtractFrom);
                            const auto  first                  = accumulatorDestination || output == right ? left : right;
                            const auto  second                 = accumulatorDestination ? right : addend;
                            if (ops[0].reg != output || ops[1].reg != first || ops[2].reg != second ||
                                ops[3].opBits != bits || ops[4].microOp != fusedOp || builder.instructions().ptr(multiply))
                                return Result::Error;
                        }
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedProductPreservesAccumulatorAndExplicitMuladd)
{
    constexpr MicroReg accumulator = MicroReg::floatReg(0);
    constexpr MicroReg first       = MicroReg::floatReg(1);
    constexpr MicroReg second      = MicroReg::floatReg(2);
    constexpr MicroReg product     = MicroReg::floatReg(3);
    constexpr MicroReg base        = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 5; ++variant)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.math.fma = true;
            builder.setBackendBuildCfg(config);
            if (variant == 0)
                builder.emitOpTernaryRegRegReg(accumulator, first, second, MicroOp::MultiplyAdd, bits);
            else
            {
                const auto temporary = variant == 1 ? accumulator : product;
                builder.emitOpBinaryRegRegReg(temporary, first, second, MicroOp::FloatMultiply, bits);
                if (variant == 2)
                    builder.emitOpBinaryRegRegReg(accumulator, product, accumulator, MicroOp::FloatAdd, bits);
                else if (variant == 3)
                    builder.emitOpBinaryRegRegReg(accumulator, accumulator, product, MicroOp::FloatDivide, bits);
                else if (variant == 4)
                    builder.emitOpBinaryRegRegReg(accumulator, product, accumulator, MicroOp::FloatSubtract, bits);
                else
                    builder.emitOpBinaryRegReg(accumulator, second, MicroOp::FloatAdd, bits);
            }
            builder.emitLoadMemReg(base, 0, accumulator, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            for (const auto& inst : builder.instructions().view())
                if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg && (inst.ops(builder.operands())[4].microOp == MicroOp::FloatAddProduct || inst.ops(builder.operands())[4].microOp == MicroOp::FloatSubtractProduct))
                    return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedAccumulationKeepsContractibleProduct)
{
    // p = a * b; x = [base + index * 8]; x += p; [base + index * 8] = x, the
    // `vy[j] += dy * m * mag` of an n-body step. The fused form has no indexed
    // memory operand, so the accumulator stays in its register when the build
    // contracts: the product and the addition fuse. Without contraction the
    // addition reads memory as before.
    constexpr MicroReg base        = MicroReg::intReg(7);
    constexpr MicroReg index       = MicroReg::intReg(1);
    constexpr MicroReg accumulated = MicroReg::floatReg(3);
    constexpr MicroReg product     = MicroReg::floatReg(4);
    constexpr MicroReg first       = MicroReg::floatReg(5);
    constexpr MicroReg second      = MicroReg::floatReg(6);
    for (const bool fma : {true, false})
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.math.fma = fma;
        builder.setBackendBuildCfg(config);
        builder.emitOpBinaryRegRegReg(product, first, second, MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(accumulated, MicroOpBits::B64, base, index, 8, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(accumulated, product, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitLoadAmcMemReg(base, index, 8, 16, MicroOpBits::B64, accumulated, MicroOpBits::B64);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool fused = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg && ops && ops[0].reg == accumulated && ops[4].microOp == MicroOp::FloatAddProduct)
                fused = true;
        }
        if (fused != fma || (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegAmcMem) != 0) != !fma)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LoopCarriedAccumulationKeepsItsAddition)
{
    // A single-block loop computes p = [a] * [b] and accumulates acc += p, the inner loop
    // of a dot product. Fused, the accumulator would wait for a whole multiply-add each
    // iteration; separate, the product runs ahead and the recurrence is one addition.
    // Variants:
    //   0 - acc += p around the back edge: kept separate.
    //   1 - acc = p + acc around the back edge: kept separate.
    //   2 - acc -= p around the back edge: kept separate.
    //   3 - the product reads the accumulator: fused, the product is on the recurrence.
    //   4 - the accumulator restarts each iteration: fused.
    //   5 - no back edge, straight-line code: fused.
    constexpr MicroReg accumulator = MicroReg::floatReg(0);
    constexpr MicroReg first       = MicroReg::floatReg(1);
    constexpr MicroReg second      = MicroReg::floatReg(2);
    constexpr MicroReg product     = MicroReg::floatReg(3);
    constexpr MicroReg left        = MicroReg::intReg(8);
    constexpr MicroReg right       = MicroReg::intReg(9);
    constexpr MicroReg counter     = MicroReg::intReg(10);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 6; ++variant)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.math.fma = true;
            builder.setBackendBuildCfg(config);
            const auto top = builder.createLabel();
            builder.emitClearReg(accumulator, bits);
            builder.placeLabel(top);
            if (variant == 4)
                builder.emitClearReg(accumulator, bits);
            builder.emitLoadRegMem(first, left, 0, bits);
            builder.emitLoadRegMem(second, right, 0, bits);
            builder.emitOpBinaryRegRegReg(product, variant == 3 ? accumulator : first, second, MicroOp::FloatMultiply, bits);
            if (variant == 1)
                builder.emitOpBinaryRegRegReg(accumulator, product, accumulator, MicroOp::FloatAdd, bits);
            else
                builder.emitOpBinaryRegReg(accumulator, product, variant == 2 ? MicroOp::FloatSubtract : MicroOp::FloatAdd, bits);
            builder.emitOpBinaryRegImm(left, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(right, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            if (variant != 5)
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, top);
            builder.emitLoadMemReg(left, 0, accumulator, bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            bool fused = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if ((inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::OpTernaryRegRegMem) && ops && ops[0].reg == accumulator)
                    fused = true;
            }
            if (fused != (variant >= 3))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LoopRecurrenceContractsItsOwnProduct)
{
    // A single-block loop carries x and y and sums two products, s = x * [a] + y * [b], the
    // `dot(acc, p)` of a vector accumulator. Only one product fuses with the sum. The one
    // computed from the register the sum flows back into belongs in the FMA, whatever the
    // instruction order: left separate, its multiplication would add a step to the recurrence.
    // Variants: bit 0 puts the y product next to the sum instead of the x product; bit 1 feeds
    // the sum back into y instead of x.
    constexpr MicroReg x       = MicroReg::floatReg(0);
    constexpr MicroReg y       = MicroReg::floatReg(1);
    constexpr MicroReg sum     = MicroReg::floatReg(2);
    constexpr MicroReg product = MicroReg::floatReg(3);
    constexpr MicroReg factorX = MicroReg::floatReg(4);
    constexpr MicroReg step    = MicroReg::floatReg(5);
    constexpr MicroReg base    = MicroReg::intReg(8);
    constexpr MicroReg counter = MicroReg::intReg(10);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 4; ++variant)
        {
            const bool yNext  = (variant & 1) != 0;
            const bool feedsY = (variant & 2) != 0;

            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.math.fma = true;
            builder.setBackendBuildCfg(config);
            const auto top = builder.createLabel();
            builder.emitClearReg(x, bits);
            builder.emitClearReg(y, bits);
            builder.emitLoadRegMem(step, base, 16, bits);
            builder.placeLabel(top);
            builder.emitLoadRegMem(factorX, base, 0, bits);
            // product = x * factorX; sum = [b]; sum *= y, in the order of the variant.
            const auto emitX = [&] {
                builder.emitOpBinaryRegRegReg(product, x, factorX, MicroOp::FloatMultiply, bits);
            };
            const auto emitY = [&] {
                builder.emitLoadRegMem(sum, base, 8, bits);
                builder.emitOpBinaryRegReg(sum, y, MicroOp::FloatMultiply, bits);
            };
            if (yNext)
            {
                emitX();
                emitY();
            }
            else
            {
                emitY();
                emitX();
            }
            builder.emitOpBinaryRegRegReg(sum, product, sum, MicroOp::FloatAdd, bits);
            builder.emitOpBinaryRegReg(feedsY ? y : x, sum, MicroOp::FloatAdd, bits);
            builder.emitOpBinaryRegReg(feedsY ? x : y, step, MicroOp::FloatAdd, bits);
            builder.emitOpBinaryRegImm(base, ApInt(24, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, top);
            builder.emitLoadMemReg(base, 0, x, bits);
            builder.emitLoadMemReg(base, 8, y, bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

            // The FMA reads the carried register the sum feeds; the other product stays a multiply.
            const MicroReg onCycle  = feedsY ? y : x;
            const MicroReg offCycle = feedsY ? x : y;
            uint32_t       fused    = 0;
            bool           kept     = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg && ops[0].reg == sum)
                {
                    ++fused;
                    if (ops[1].reg != onCycle && ops[2].reg != onCycle)
                        return Result::Error;
                }
                else if ((inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[3].microOp == MicroOp::FloatMultiply && ops[1].reg == offCycle) ||
                         (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::FloatMultiply && ops[1].reg == offCycle))
                    kept = true;
            }
            if (fused != 1 || !kept)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LoopRecurrenceContractsOnlyItsOwnProduct)
{
    // A single-block loop with two float recurrences, x and y. Variants:
    //   0 - `x += a * b` where `a` is copied from a register the body reloads every
    //       iteration: `a` is no recurrence, the accumulation keeps its addition.
    //   1 - `s = y * c + x * a; x += s`: `x * a` lies on the recurrence of x through the
    //       sum and `y * c` does not. Contracting `y * c`, next to the sum, would put the
    //       whole fused operation on the recurrence of x: kept.
    //   2 - the sum also feeds y: `y * c` lies on a recurrence through it too, and the
    //       product next to the sum is contracted as without a loop.
    //   3 - as 1, the sum held in the register of `x * a`: `x * a` is contracted although
    //       `y * c` is next to the sum, and `y * c` stays a separate multiply.
    constexpr MicroReg x       = MicroReg::floatReg(0);
    constexpr MicroReg y       = MicroReg::floatReg(1);
    constexpr MicroReg a       = MicroReg::floatReg(2);
    constexpr MicroReg b       = MicroReg::floatReg(3);
    constexpr MicroReg p       = MicroReg::floatReg(4);
    constexpr MicroReg q       = MicroReg::floatReg(5);
    constexpr MicroReg carried = MicroReg::floatReg(6);
    constexpr MicroReg left    = MicroReg::intReg(8);
    constexpr MicroReg right   = MicroReg::intReg(9);
    constexpr MicroReg counter = MicroReg::intReg(10);
    constexpr auto     bits    = MicroOpBits::B64;
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.math.fma = true;
        builder.setBackendBuildCfg(config);
        const auto top = builder.createLabel();
        builder.emitClearReg(x, bits);
        builder.emitClearReg(y, bits);
        builder.emitLoadRegMem(carried, left, 0, bits);
        builder.placeLabel(top);
        if (variant == 0)
        {
            builder.emitLoadRegReg(a, carried, bits);
            builder.emitLoadRegMem(carried, left, 8, bits);
            builder.emitLoadRegMem(b, right, 0, bits);
            builder.emitOpBinaryRegRegReg(p, a, b, MicroOp::FloatMultiply, bits);
            builder.emitOpBinaryRegReg(x, p, MicroOp::FloatAdd, bits);
        }
        else
        {
            builder.emitLoadRegMem(b, right, 0, bits);
            builder.emitLoadRegMem(p, left, 0, bits);
            builder.emitOpBinaryRegReg(p, x, MicroOp::FloatMultiply, bits);
            builder.emitLoadRegMem(q, right, 8, bits);
            builder.emitOpBinaryRegReg(q, y, MicroOp::FloatMultiply, bits);
            const MicroReg sum   = variant == 3 ? p : q;
            const MicroReg other = variant == 3 ? q : p;
            builder.emitOpBinaryRegReg(sum, other, MicroOp::FloatAdd, bits);
            builder.emitOpBinaryRegReg(x, sum, MicroOp::FloatAdd, bits);
            builder.emitOpBinaryRegReg(y, variant == 2 ? sum : b, MicroOp::FloatAdd, bits);
        }
        builder.emitOpBinaryRegImm(left, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(right, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, top);
        builder.emitLoadMemReg(left, 0, x, bits);
        builder.emitLoadMemReg(right, 0, y, bits);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        bool fused     = false;
        bool keptOther = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            fused |= inst.op == MicroInstrOpcode::OpTernaryRegRegReg;
            keptOther |= inst.op == MicroInstrOpcode::OpBinaryRegReg && ops && ops[0].reg == q && ops[3].microOp == MicroOp::FloatMultiply;
        }
        if (fused != (variant >= 2) || (variant == 3 && !keptOther))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedProductTakesTheReloadedFactorAccumulation)
{
    // fmul a, a, m; load m, [b + 8]; accumulate into m. Variants:
    //   0 - m += a: fused into the product register, which hands the result to m.
    //   1 - m -= a: fused as a product subtracted from the load.
    //   2 - the product reads m first: fused.
    //   3 - a is read after the accumulation: kept.
    //   4 - m is stored whole, sixteen bytes: its upper lanes are observed, kept.
    //   5 - the build does not allow fused multiply-add: kept.
    //   6 - m = a - m: no fused form, kept.
    constexpr MicroReg product = MicroReg::floatReg(0);
    constexpr MicroReg factor  = MicroReg::floatReg(1);
    constexpr MicroReg base    = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 7; ++variant)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.math.fma = variant != 5;
            builder.setBackendBuildCfg(config);
            if (variant == 2)
                builder.emitOpBinaryRegRegReg(product, factor, product, MicroOp::FloatMultiply, bits);
            else
                builder.emitOpBinaryRegRegReg(product, product, factor, MicroOp::FloatMultiply, bits);
            builder.emitLoadRegMem(factor, base, 8, bits);
            if (variant == 1)
                builder.emitOpBinaryRegReg(factor, product, MicroOp::FloatSubtract, bits);
            else if (variant == 6)
                builder.emitOpBinaryRegRegReg(factor, product, factor, MicroOp::FloatSubtract, bits);
            else
                builder.emitOpBinaryRegReg(factor, product, MicroOp::FloatAdd, bits);
            builder.emitLoadMemReg(base, 16, factor, variant == 4 ? MicroOpBits::B128 : bits);
            if (variant == 3)
                builder.emitLoadMemReg(base, 32, product, bits);
            builder.emitClearReg(product, MicroOpBits::B128);
            builder.emitClearReg(factor, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

            const bool        fused     = variant <= 2;
            const MicroInstr* fusedInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpTernaryRegRegMem);
            if (fused != (fusedInst != nullptr))
                continue;
            if (!fused)
                continue;
            const auto* ops = fusedInst->ops(builder.operands());
            if (ops[0].reg != product || ops[1].reg != factor || ops[2].reg != base || ops[3].opBits != bits || ops[5].valueU64 != 8 ||
                ops[4].microOp != (variant == 1 ? MicroOp::FloatProductSubtractFrom : MicroOp::FloatProductAdd))
                return Result::Error;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
                return Result::Error;
            const MicroInstr* copy = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadRegReg);
            if (!copy || copy->ops(builder.operands())[0].reg != factor || copy->ops(builder.operands())[1].reg != product)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedProductKeepsTheReloadedFactorAccumulationInPlace)
{
    // fmul p, m, p; load m, [b + 8]; accumulate into p, the last `vz[j] += dz * m[i] * mag`
    // of an n-body pair once the allocator reloads the accumulator into the dying factor.
    // Variants:
    //   0 - p = m + p: fused into p, with neither the load nor a move left.
    //   1 - p = m - p: fused as a product subtracted from the load.
    //   2 - the product reads p first: fused.
    //   3 - m is read after the accumulation: kept.
    //   4 - p is stored whole, sixteen bytes: its upper lanes are observed, kept.
    //   5 - the build does not allow fused multiply-add: kept.
    //   6 - p = p - m: no fused form, kept.
    constexpr MicroReg product = MicroReg::floatReg(0);
    constexpr MicroReg factor  = MicroReg::floatReg(1);
    constexpr MicroReg base    = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 7; ++variant)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.math.fma = variant != 5;
            builder.setBackendBuildCfg(config);
            if (variant == 2)
                builder.emitOpBinaryRegRegReg(product, product, factor, MicroOp::FloatMultiply, bits);
            else
                builder.emitOpBinaryRegRegReg(product, factor, product, MicroOp::FloatMultiply, bits);
            builder.emitLoadRegMem(factor, base, 8, bits);
            if (variant == 1)
                builder.emitOpBinaryRegRegReg(product, factor, product, MicroOp::FloatSubtract, bits);
            else if (variant == 6)
                builder.emitOpBinaryRegRegReg(product, product, factor, MicroOp::FloatSubtract, bits);
            else
                builder.emitOpBinaryRegRegReg(product, factor, product, MicroOp::FloatAdd, bits);
            builder.emitLoadMemReg(base, 16, product, variant == 4 ? MicroOpBits::B128 : bits);
            if (variant == 3)
                builder.emitLoadMemReg(base, 32, factor, bits);
            builder.emitClearReg(product, MicroOpBits::B128);
            builder.emitClearReg(factor, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

            const bool        fused     = variant <= 2;
            const MicroInstr* fusedInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpTernaryRegRegMem);
            if (fused != (fusedInst != nullptr))
                return Result::Error;
            if (!fused)
                continue;
            const auto* ops = fusedInst->ops(builder.operands());
            if (ops[0].reg != product || ops[1].reg != factor || ops[2].reg != base || ops[3].opBits != bits || ops[5].valueU64 != 8 ||
                ops[4].microOp != (variant == 1 ? MicroOp::FloatProductSubtractFrom : MicroOp::FloatProductAdd))
                return Result::Error;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PackedUnaryEndsTheProductOfItsDestination)
{
    // t = a * a; s = s + t; t = sqrtpd(s), the `dz * dz` term of an n-body distance whose
    // register a packed square root takes over. The packed unary defines every lane of t,
    // so the product dies at the accumulation and contracts into it.
    constexpr MicroReg       term   = MicroReg::floatReg(4);
    constexpr MicroReg       sum    = MicroReg::floatReg(2);
    constexpr MicroReg       factor = MicroReg::floatReg(9);
    constexpr MicroReg       base   = MicroReg::intReg(8);
    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend config{};
    config.math.fma = true;
    builder.setBackendBuildCfg(config);
    builder.emitOpBinaryRegRegReg(term, factor, factor, MicroOp::FloatMultiply, MicroOpBits::B64);
    builder.emitOpBinaryRegRegReg(sum, sum, term, MicroOp::FloatAdd, MicroOpBits::B64);
    builder.emitVecUnaryRegReg(term, sum, MicroOp::VecSqrtF64, MicroOpBits::B128);
    builder.emitLoadMemReg(base, 0, term, MicroOpBits::B128);
    builder.emitLoadMemReg(base, 16, sum, MicroOpBits::B64);
    builder.emitRet();
    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

    const MicroInstr* fusedInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpTernaryRegRegReg);
    if (!fusedInst)
        return Result::Error;
    const auto* ops = fusedInst->ops(builder.operands());
    if (ops[0].reg != sum || ops[1].reg != factor || ops[2].reg != factor || ops[4].microOp != MicroOp::FloatAddProduct ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedProductTakesItsOwnRegisterAccumulation)
{
    // fmul p, a, b; load a, [m]; accumulate into a, the `vy[j] += dy * m[i] * mag` of an
    // n-body step once the allocator reuses the dying factor for the accumulator. Variants:
    //   0 - a += p through an indexed load: the product register takes the load and the
    //       fused operation, then hands the result to a.
    //   1 - a -= p through an indexed load: fused as a product subtracted from the load.
    //   2 - a = p + a through a plain load: fused.
    //   3 - p is read after the accumulation: kept.
    //   4 - the build does not allow fused multiply-add: kept.
    //   5 - a = p - a: no fused form, kept.
    constexpr MicroReg product = MicroReg::floatReg(0);
    constexpr MicroReg factor  = MicroReg::floatReg(1);
    constexpr MicroReg other   = MicroReg::floatReg(2);
    constexpr MicroReg base    = MicroReg::intReg(8);
    constexpr MicroReg index   = MicroReg::intReg(1);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 6; ++variant)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.math.fma = variant != 4;
            builder.setBackendBuildCfg(config);
            builder.emitOpBinaryRegRegReg(product, factor, other, MicroOp::FloatMultiply, bits);
            if (variant == 2)
                builder.emitLoadRegMem(factor, base, 8, bits);
            else
                builder.emitLoadAmcRegMem(factor, bits, base, index, 8, 16, bits);
            if (variant == 1)
                builder.emitOpBinaryRegReg(factor, product, MicroOp::FloatSubtract, bits);
            else if (variant == 2)
                builder.emitOpBinaryRegRegReg(factor, product, factor, MicroOp::FloatAdd, bits);
            else if (variant == 5)
                builder.emitOpBinaryRegRegReg(factor, product, factor, MicroOp::FloatSubtract, bits);
            else
                builder.emitOpBinaryRegReg(factor, product, MicroOp::FloatAdd, bits);
            builder.emitLoadMemReg(base, 32, factor, bits);
            if (variant == 3)
                builder.emitLoadMemReg(base, 48, product, bits);
            builder.emitClearReg(product, MicroOpBits::B128);
            builder.emitClearReg(factor, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

            const bool        fused     = variant <= 2;
            const MicroInstr* fusedInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpTernaryRegRegReg);
            if (fused != (fusedInst != nullptr))
                return Result::Error;
            if (!fused)
                continue;
            const auto* ops = fusedInst->ops(builder.operands());
            if (ops[1].reg != factor || ops[2].reg != other || ops[3].opBits != bits ||
                ops[4].microOp != (variant == 1 ? MicroOp::FloatSubtractProduct : MicroOp::FloatAddProduct))
                return Result::Error;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegAmcMem) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegAmcMem) != 0)
                return Result::Error;
            // The load precedes the fused operation and writes the register it accumulates into.
            bool loadSeen = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* instOps = inst.ops(builder.operands());
                if ((inst.op == MicroInstrOpcode::LoadRegMem || inst.op == MicroInstrOpcode::LoadAmcRegMem) && instOps[0].reg == ops[0].reg)
                    loadSeen = true;
                if (&inst == fusedInst)
                    break;
            }
            if (!loadSeen)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedProductTakesTheAccumulationInItsOwnRegister)
{
    // fmul p, a, b; load v, [m]; p = v + p, the `x += vx * dt` of an n-body step once the
    // allocator gives the reloaded accumulator a register of its own. The product register
    // takes the load and the fused operation, and nothing is moved. Variants:
    //   0 - p = v + p through a plain load: fused.
    //   1 - p = v - p through an indexed load: fused as a product subtracted from the load.
    //   2 - p = p + v: the load folds into the addition first, which keeps its memory form.
    //   3 - v is read after the accumulation: kept.
    //   4 - p = v + p with every lane of the result stored: fused, the upper lanes come
    //       from the load either way.
    //   5 - the build does not allow fused multiply-add: kept.
    //   6 - the accumulator is loaded into the first factor, which dies there: fused, and
    //       the factor keeps the value the fused operation reads.
    //   7 - as 6, but the factor is read after the accumulation: kept.
    constexpr MicroReg product = MicroReg::floatReg(0);
    constexpr MicroReg first   = MicroReg::floatReg(1);
    constexpr MicroReg second  = MicroReg::floatReg(2);
    constexpr MicroReg base    = MicroReg::intReg(8);
    constexpr MicroReg index   = MicroReg::intReg(1);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 8; ++variant)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.math.fma = variant != 5;
            builder.setBackendBuildCfg(config);
            const MicroReg loaded = variant >= 6 ? first : MicroReg::floatReg(3);
            builder.emitOpBinaryRegRegReg(product, first, second, MicroOp::FloatMultiply, bits);
            if (variant == 1)
                builder.emitLoadAmcRegMem(loaded, bits, base, index, 8, 16, bits);
            else
                builder.emitLoadRegMem(loaded, base, 8, bits);
            if (variant == 1)
                builder.emitOpBinaryRegRegReg(product, loaded, product, MicroOp::FloatSubtract, bits);
            else if (variant == 2)
                builder.emitOpBinaryRegRegReg(product, product, loaded, MicroOp::FloatAdd, bits);
            else
                builder.emitOpBinaryRegRegReg(product, loaded, product, MicroOp::FloatAdd, bits);
            builder.emitLoadMemReg(base, 32, product, variant == 4 ? MicroOpBits::B128 : bits);
            if (variant == 3 || variant == 7)
                builder.emitLoadMemReg(base, 48, loaded, bits);
            builder.emitClearReg(product, MicroOpBits::B128);
            builder.emitClearReg(loaded, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

            const bool        fused     = variant <= 1 || variant == 4 || variant == 6;
            const MicroInstr* fusedInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpTernaryRegRegReg);
            if (fused != (fusedInst != nullptr))
                return Result::Error;
            if (!fused)
                continue;
            const auto* ops = fusedInst->ops(builder.operands());
            if (ops[0].reg != product || ops[1].reg != first || ops[2].reg != second || ops[3].opBits != bits ||
                ops[4].microOp != (variant == 1 ? MicroOp::FloatSubtractProduct : MicroOp::FloatAddProduct))
                return Result::Error;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
                return Result::Error;
            // The load precedes the fused operation and writes the product register.
            bool loadSeen = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* instOps = inst.ops(builder.operands());
                if ((inst.op == MicroInstrOpcode::LoadRegMem || inst.op == MicroInstrOpcode::LoadAmcRegMem) && instOps[0].reg == product)
                    loadSeen = true;
                if (&inst == fusedInst)
                    break;
            }
            if (!loadSeen)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_WidensOnlyUnobservedScalarCopyLanes)
{
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg copied = MicroReg::floatReg(1);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool wideRead : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegReg(copied, source, bits);
            const MicroInstrRef copy = builder.instructions().lastInstructionRef();
            builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 16, copied, wideRead ? MicroOpBits::B128 : bits);
            builder.emitClearReg(copied, MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(runPostRaPeepholePass(builder));
            const MicroInstr* inst = builder.instructions().ptr(copy);
            if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
                inst->ops(builder.operands())[2].opBits != (wideRead ? bits : MicroOpBits::B128))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarCopyTracksVexUpperLaneConsumers)
{
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg copied = MicroReg::floatReg(1);
    constexpr MicroReg result = MicroReg::floatReg(2);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool wideRead : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegReg(copied, source, bits);
            const MicroInstrRef copy = builder.instructions().lastInstructionRef();
            builder.emitLoadRegMem(source, base, 0, bits);
            builder.emitOpBinaryRegRegReg(result, copied, source, MicroOp::FloatMultiply, bits);
            builder.emitLoadMemReg(base, 16, result, wideRead ? MicroOpBits::B128 : bits);
            builder.emitClearReg(result, MicroOpBits::B128);
            builder.emitClearReg(copied, MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(runPostRaPeepholePass(builder));
            const MicroInstr* inst = builder.instructions().ptr(copy);
            if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
                inst->ops(builder.operands())[2].opBits != (wideRead ? bits : MicroOpBits::B128))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarCopyTracksBitwiseLaneConsumers)
{
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg copied = MicroReg::floatReg(1);
    constexpr MicroReg result = MicroReg::floatReg(2);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const auto op : {MicroOp::FloatAnd, MicroOp::FloatXor})
        {
            for (uint32_t form = 0; form < 6; ++form)
            {
                for (const bool wideRead : {false, true})
                {
                    MicroBuilder builder(ctx);
                    builder.emitLoadRegReg(copied, source, bits);
                    const auto copy = builder.instructions().lastInstructionRef();
                    builder.emitLoadRegMem(source, base, 0, bits);
                    const MicroReg output = form == 2 || form == 5 ? result : copied;
                    if (form == 0)
                        builder.emitOpBinaryRegReg(copied, source, op, bits);
                    else if (form == 1)
                        builder.emitOpBinaryRegMem(copied, base, 16, op, bits);
                    else if (form == 2 || form == 3)
                        builder.emitOpBinaryRegRegReg(output, copied, source, op, bits);
                    else
                        builder.emitOpBinaryRegRegReg(output, source, copied, op, bits);
                    builder.emitLoadMemReg(base, 32, output, wideRead ? MicroOpBits::B128 : bits);
                    builder.emitClearReg(result, MicroOpBits::B128);
                    builder.emitClearReg(copied, MicroOpBits::B128);
                    builder.emitRet();
                    SWC_RESULT(runPostRaPeepholePass(builder));
                    const auto* inst = builder.instructions().ptr(copy);
                    if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
                        inst->ops(builder.operands())[2].opBits != (wideRead ? bits : MicroOpBits::B128))
                        return Result::Error;
                }
            }
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarCopyKeepsWiderAndBoundaryReads)
{
    constexpr MicroReg source = MicroReg::floatReg(2);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (uint32_t boundary = 0; boundary < 3; ++boundary)
    {
        const MicroReg copied = MicroReg::floatReg(boundary == 2 ? 0 : 1);
        MicroBuilder   builder(ctx);
        builder.emitLoadRegReg(copied, source, MicroOpBits::B32);
        const MicroInstrRef copy = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
        if (boundary == 1)
            builder.placeLabel(builder.createLabel());
        else if (boundary == 2)
            builder.emitRet();
        builder.emitLoadMemReg(base, 16, copied, MicroOpBits::B64);
        builder.emitClearReg(copied, MicroOpBits::B128);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));
        const MicroInstr* inst = builder.instructions().ptr(copy);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
            inst->ops(builder.operands())[2].opBits != MicroOpBits::B32)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarCopyJoinsBothBranchLaneDemands)
{
    constexpr MicroReg source    = MicroReg::floatReg(0);
    constexpr MicroReg copied    = MicroReg::floatReg(1);
    constexpr MicroReg base      = MicroReg::intReg(8);
    constexpr MicroReg condition = MicroReg::intReg(9);
    for (const bool wideRead : {false, true})
    {
        MicroBuilder builder(ctx);
        const auto   right = builder.createLabel();
        const auto   done  = builder.createLabel();
        builder.emitLoadRegReg(copied, source, MicroOpBits::B64);
        const MicroInstrRef copy = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(condition, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, right);
        builder.emitLoadMemReg(base, 16, copied, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
        builder.placeLabel(right);
        builder.emitLoadMemReg(base, 32, copied, wideRead ? MicroOpBits::B128 : MicroOpBits::B64);
        builder.placeLabel(done);
        builder.emitClearReg(copied, MicroOpBits::B128);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));
        const auto* inst = builder.instructions().ptr(copy);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
            inst->ops(builder.operands())[2].opBits != (wideRead ? MicroOpBits::B64 : MicroOpBits::B128))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarCopyPropagatesLoopCarriedLaneDemands)
{
    constexpr MicroReg source    = MicroReg::floatReg(0);
    constexpr MicroReg copied    = MicroReg::floatReg(1);
    constexpr MicroReg base      = MicroReg::intReg(8);
    constexpr MicroReg condition = MicroReg::intReg(9);
    for (const bool overwrite : {false, true})
    {
        MicroBuilder builder(ctx);
        const auto   loop = builder.createLabel();
        builder.placeLabel(loop);
        builder.emitLoadMemReg(base, 16, copied, MicroOpBits::B128);
        builder.emitLoadRegReg(copied, source, MicroOpBits::B64);
        const MicroInstrRef copy = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 32, copied, MicroOpBits::B64);
        if (overwrite)
            builder.emitClearReg(copied, MicroOpBits::B128);
        builder.emitCmpRegImm(condition, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        builder.emitClearReg(copied, MicroOpBits::B128);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholePass(builder));
        const auto* inst = builder.instructions().ptr(copy);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
            inst->ops(builder.operands())[2].opBits != (overwrite ? MicroOpBits::B128 : MicroOpBits::B64))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarCopyTransfersCallLaneDemands)
{
    constexpr MicroReg source = MicroReg::floatReg(2);
    constexpr MicroReg base   = MicroReg::intReg(8);
    SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolFunction     foreign(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    AttributeList      attributes;
    attributes.hasForeign = true;
    foreign.setAttributes(ctx, attributes);
    for (const auto convention : {CallConvKind::Swag, CallConvKind::WindowsX64, CallConvKind::C})
    {
        for (uint32_t callKind = 0; callKind < 3; ++callKind)
        {
            for (uint32_t variant = 0; variant < 8; ++variant)
            {
                for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
                {
                    // A transient value used before the call, explicit/default
                    // argument masks, and scalar/vector reads of a saved value.
                    const MicroReg copied = MicroReg::floatReg(variant == 3 || variant == 4 ? 6 : 1);
                    CallFloatArgs  argumentMask(variant == 1 ? 2 : variant == 2 ? MicroBuilder::K_CALL_ARG_MASK_ALL
                                                                                : 0);
                    if (variant >= 5)
                        argumentMask.setWidth(1, variant == 5 ? 32 : variant == 6 ? 64
                                                                                  : 128);
                    MicroBuilder builder(ctx);
                    builder.emitLoadRegReg(copied, source, bits);
                    const auto copy = builder.instructions().lastInstructionRef();
                    builder.emitLoadRegMem(source, base, 0, bits);
                    builder.emitLoadMemReg(base, 16, copied, bits);
                    if (callKind == 0)
                        builder.emitCallReg(base, convention, 0, argumentMask);
                    else if (callKind == 1)
                        builder.emitCallLocal(&callee, convention, 0, argumentMask);
                    else
                        builder.emitCallExtern(&foreign, convention, 0, argumentMask);
                    if (variant == 3 || variant == 4)
                        builder.emitLoadMemReg(base, 32, copied, variant == 4 ? MicroOpBits::B128 : bits);
                    builder.emitClearReg(copied, MicroOpBits::B128);
                    builder.emitRet();
                    SWC_RESULT(runPostRaPeepholePass(builder));
                    const auto* inst = builder.instructions().ptr(copy);
                    const bool  wide = variant == 0 || variant == 3 || variant == 5 || (variant == 6 && bits == MicroOpBits::B64) ||
                                      (variant == 4 && !CallConv::get(convention).isFloatPersistentReg(copied));
                    if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
                        inst->ops(builder.operands())[2].opBits != (wide ? MicroOpBits::B128 : bits))
                        return Result::Error;
                }
            }
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarCopyPreservesReturnAndCalleeSavedLanes)
{
    constexpr MicroReg source = MicroReg::floatReg(2);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const bool floatReturn : {false, true})
    {
        for (const uint32_t destination : {0, 1, 6})
        {
            const MicroReg copied = MicroReg::floatReg(destination);
            MicroBuilder   builder(ctx);
            builder.setRetUsesAbiRegs(true, floatReturn);
            builder.emitLoadRegReg(copied, source, MicroOpBits::B64);
            const MicroInstrRef copy = builder.instructions().lastInstructionRef();
            builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 16, copied, MicroOpBits::B64);
            builder.emitRet();
            SWC_RESULT(runPostRaPeepholePass(builder));
            const auto* inst     = builder.instructions().ptr(copy);
            const bool  keptLane = destination == 6 && CallConv::swag().isFloatPersistentReg(copied);
            const bool  wide     = !keptLane && (destination != 0 || !floatReturn);
            if (!inst || inst->op != MicroInstrOpcode::LoadRegReg ||
                inst->ops(builder.operands())[2].opBits != (wide ? MicroOpBits::B128 : MicroOpBits::B64))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_LoadFeedsFloatBeforeRetainedIntegerCopy)
{
    constexpr MicroReg base   = MicroReg::intReg(8);
    constexpr MicroReg cached = MicroReg::intReg(9);
    constexpr MicroReg value  = MicroReg::floatReg(0);
    constexpr MicroReg other  = MicroReg::floatReg(1);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 6; ++variant)
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegMem(cached, base, 0, bits);
            const MicroInstrRef load     = builder.instructions().lastInstructionRef();
            const MicroOpBits   copyBits = variant == 4 ? (bits == MicroOpBits::B32 ? MicroOpBits::B64 : MicroOpBits::B32) : bits;
            builder.emitLoadRegReg(value, cached, copyBits);
            const MicroInstrRef copy = builder.instructions().lastInstructionRef();
            if (variant == 1)
                builder.emitOpBinaryRegImm(cached, ApInt(1, 64), MicroOp::Add, bits);
            if (variant == 3)
                builder.placeLabel(builder.createLabel());
            if (variant == 2 || variant == 5)
                builder.emitOpBinaryRegMem(value, variant == 2 ? cached : base, 8, MicroOp::FloatAdd, bits);
            else
                builder.emitOpBinaryRegReg(value, other, MicroOp::FloatAdd, bits);
            builder.emitLoadMemReg(base, 16, cached, bits);
            builder.emitLoadMemReg(base, 32, value, bits);
            builder.emitRet();

            X64Encoder encoder(ctx);
            for (uint32_t sweep = 0; sweep < 2; ++sweep)
            {
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                const auto* loadInst = builder.instructions().ptr(load);
                const bool  direct   = variant == 0 || variant == 5;
                if (!loadInst || loadInst->op != MicroInstrOpcode::LoadRegMem ||
                    loadInst->ops(builder.operands())[0].reg != (direct ? value : cached))
                    return Result::Error;
                if (direct)
                {
                    const auto* copyInst = builder.instructions().ptr(copy);
                    if (!copyInst || copyInst->op != MicroInstrOpcode::LoadRegReg ||
                        copyInst->ops(builder.operands())[0].reg != cached ||
                        copyInst->ops(builder.operands())[1].reg != value)
                        return Result::Error;
                }
            }
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedFloatMemoryPreservesEveryLane)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg result = MicroReg::floatReg(0);
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const std::array<uint64_t, 5> samples = bits == MicroOpBits::B32
                                                    ? std::array<uint64_t, 5>{0x3FC00000, 0x80000000, 0x7FC01234, 0x7F801234, 0x7F800000}
                                                    : std::array<uint64_t, 5>{0x3FF8000000000000, 0x8000000000000000, 0x7FF8000000001234, 0x7FF0000000001234, 0x7FF0000000000000};
        for (const auto op : {MicroOp::FloatAddProduct, MicroOp::FloatSubtractProduct, MicroOp::FloatProductAdd, MicroOp::FloatProductSubtractFrom})
        {
            for (const uint64_t accumulator : samples)
            {
                for (const uint64_t factor : samples)
                {
                    for (const uint64_t memory : samples)
                    {
                        std::array<uint64_t, 10> reference{};
                        for (const bool optimize : {false, true})
                        {
                            std::array<uint64_t, 10> values = {accumulator | (bits == MicroOpBits::B32 ? 0xFEDCBA9800000000 : 0), 0x89ABCDEF01234567,
                                                               factor | (bits == MicroOpBits::B32 ? 0x7654321000000000 : 0), 0x0123456789ABCDEF, memory, UINT64_MAX};
                            MicroBuilder             builder(ctx);
                            builder.emitLoadRegMem(result, base, 0, MicroOpBits::B128);
                            builder.emitLoadRegMem(left, base, 16, MicroOpBits::B128);
                            builder.emitLoadRegMem(loaded, base, 32, bits);
                            builder.emitOpTernaryRegRegReg(result, left, loaded, op, bits);
                            builder.emitClearReg(loaded, MicroOpBits::B128);
                            builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
                            builder.emitLoadMemReg(base, 64, left, MicroOpBits::B128);
                            builder.emitRet();
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                            if (!optimize)
                                reference = values;
                            else if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpTernaryRegRegMem) != 1)
                                return Result::Error;
                        }
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedFloatMemoryChecksMotionAndLanes)
{
    for (const auto bits : {MicroOpBits::B64, MicroOpBits::B128})
    {
        enum class Case
        {
            Direct,
            LiveCarrier,
            LiveUpper,
            AliasStore,
            ChangedBase,
            ClaimedGap,
            LoadedDestination,
            LoadedLeft,
            Indexed,
            Branch,
            WidthMismatch
        };
        const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
        constexpr MicroReg left   = MicroReg::floatReg(1);
        constexpr MicroReg loaded = MicroReg::floatReg(2);
        constexpr MicroReg result = MicroReg::floatReg(3);
        for (const auto test : {Case::Direct, Case::LiveCarrier, Case::LiveUpper, Case::AliasStore, Case::ChangedBase, Case::ClaimedGap, Case::LoadedDestination, Case::LoadedLeft, Case::Indexed, Case::Branch, Case::WidthMismatch})
        {
            MicroBuilder builder(ctx);
            if (test == Case::Indexed)
                builder.emitLoadAmcRegMem(loaded, MicroOpBits::B64, base, MicroReg::intReg(8), 8, 16, MicroOpBits::B64);
            else
            {
                if (bits == MicroOpBits::B128)
                    builder.emitLoadVecRegMem(loaded, base, 16, bits);
                else
                    builder.emitLoadRegMem(loaded, base, 16, bits);
            }
            const auto loadRef = builder.instructions().lastInstructionRef();
            builder.emitLoadRegImm(MicroReg::intReg(9), ApInt(17, 64), MicroOpBits::B64);
            const auto gapRef = builder.instructions().lastInstructionRef();
            if (test == Case::AliasStore)
                builder.emitLoadMemReg(base, 16, left, MicroOpBits::B64);
            if (test == Case::ChangedBase)
                builder.emitOpBinaryRegImm(base, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
            if (test == Case::Branch)
                builder.placeLabel(builder.createLabel());
            builder.emitOpTernaryRegRegReg(test == Case::LoadedDestination ? loaded : result, test == Case::LoadedLeft ? loaded : left, loaded, bits == MicroOpBits::B128 ? MicroOp::VecProductAddF64 : MicroOp::FloatProductAdd, test == Case::WidthMismatch ? MicroOpBits::B32 : bits);
            const auto opRef = builder.instructions().lastInstructionRef();
            if (test == Case::LiveUpper)
                builder.emitLoadRegReg(loaded, left, MicroOpBits::B64);
            if (test == Case::LiveCarrier || test == Case::LiveUpper)
                builder.emitLoadMemReg(base, 48, loaded, MicroOpBits::B128);
            builder.emitClearReg(loaded, MicroOpBits::B128);
            builder.emitRet();

            X64Encoder              encoder(ctx);
            PostRaPeephole::Context context;
            context.builder     = &builder;
            context.storage     = &builder.instructions();
            context.operands    = &builder.operands();
            context.encoder     = &encoder;
            context.floatReturn = CallConv::get(CallConvKind::C).floatReturn;
            if (test == Case::ClaimedGap)
                context.claimAll({gapRef});
            PostRaPeephole::foldFloatMemoryOperands(context);
            const bool folded = context.isClaimed(loadRef);
            if (folded != (test == Case::Direct))
                return Result::Error;
            if (folded && (!context.isClaimed(gapRef) || !context.isClaimed(opRef)))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FusedFloatMemoryMovesOneRelocation)
{
    for (const auto bits : {MicroOpBits::B64, MicroOpBits::B128})
    {
        for (const bool duplicate : {false, true})
        {
            MicroBuilder       builder(ctx);
            constexpr MicroReg left   = MicroReg::floatReg(1);
            constexpr MicroReg loaded = MicroReg::floatReg(2);
            constexpr MicroReg result = MicroReg::floatReg(3);
            builder.emitLoadRegMem(loaded, MicroReg::instructionPointer(), 0, bits);
            const auto            loadRef = builder.instructions().lastInstructionRef();
            const MicroRelocation relocation{
                .kind           = MicroRelocation::Kind::GlobalInitAddress,
                .form           = MicroRelocation::Form::Relative32,
                .instructionRef = loadRef,
                .targetAddress  = 0x1000,
            };
            builder.addRelocation(relocation);
            if (duplicate)
                builder.addRelocation(relocation);
            builder.emitOpTernaryRegRegReg(result, left, loaded, bits == MicroOpBits::B128 ? MicroOp::VecProductSubtractFromF64 : MicroOp::FloatProductSubtractFrom, bits);
            const auto opRef = builder.instructions().lastInstructionRef();
            builder.emitClearReg(loaded, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpTernaryRegRegMem) != (duplicate ? 0u : 1u))
                return Result::Error;
            for (const auto& moved : builder.codeRelocations())
                if (moved.instructionRef != (duplicate ? loadRef : opRef) || !moved.hasSameTarget(relocation))
                    return Result::Error;
            if (!duplicate)
            {
                const auto* op     = builder.instructions().ptr(opRef);
                const auto  useDef = op->collectUseDef(builder.operands(), &encoder);
                if (useDef.defs.size() != 1 || useDef.defs[0] != result ||
                    std::ranges::find(useDef.uses, result) == useDef.uses.end() ||
                    std::ranges::find(useDef.uses, left) == useDef.uses.end() ||
                    std::ranges::find(useDef.uses, loaded) != useDef.uses.end())
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A reloaded multiply factor may feed an addition, but min/max cannot be rewritten as FMA subtraction.
SWC_TEST_BEGIN(PostRAPeephole_DoesNotContractReloadedFactorIntoMinMax)
{
    constexpr MicroReg factor = MicroReg::floatReg(1);
    constexpr MicroReg other  = MicroReg::floatReg(2);
    constexpr MicroReg temp   = MicroReg::floatReg(3);
    constexpr MicroReg result = MicroReg::floatReg(0);
    constexpr MicroReg base   = MicroReg::intReg(8);

    for (const auto accumulationOp : {MicroOp::FloatMax, MicroOp::FloatMin})
    {
        for (const bool multiplyInPlace : {false, true})
        {
            const MicroReg product            = multiplyInPlace ? result : temp;
            const MicroReg accumulationResult = multiplyInPlace ? result : factor;
            MicroBuilder   builder(ctx);
            auto           config = builder.backendBuildCfg();
            config.math.fma       = true;
            builder.setBackendBuildCfg(config);
            builder.emitOpBinaryRegRegReg(product, multiplyInPlace ? product : factor, multiplyInPlace ? factor : other,
                                          MicroOp::FloatMultiply, MicroOpBits::B32);
            builder.emitLoadRegMem(factor, base, 0, MicroOpBits::B32);
            builder.emitOpBinaryRegRegReg(accumulationResult, factor, product, accumulationOp, MicroOpBits::B32);
            if (!multiplyInPlace)
                builder.emitLoadRegReg(result, accumulationResult, MicroOpBits::B32);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

            bool hasMinMax = false;
            for (const MicroInstr& instruction : builder.instructions().view())
            {
                const auto* operands = instruction.ops(builder.operands());
                if (!operands)
                    continue;

                if (instruction.op == MicroInstrOpcode::OpBinaryRegReg && operands[3].microOp == accumulationOp)
                    hasMinMax = true;
                else if (instruction.op == MicroInstrOpcode::OpBinaryRegRegReg && operands[4].microOp == accumulationOp)
                    hasMinMax = true;
                else if (instruction.op == MicroInstrOpcode::OpBinaryRegMem && operands[3].microOp == accumulationOp)
                    hasMinMax = true;
                else if (instruction.op == MicroInstrOpcode::OpBinaryRegRegMem && operands[4].microOp == accumulationOp)
                    hasMinMax = true;

                if (instruction.op == MicroInstrOpcode::OpTernaryRegRegReg && isFusedFloatMicroOp(operands[4].microOp))
                    return Result::Error;
                if (instruction.op == MicroInstrOpcode::OpTernaryRegRegMem && isFusedFloatMicroOp(operands[4].microOp))
                    return Result::Error;
            }
            if (!hasMinMax)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_MemoryProductContractionRespectsMotionAndPolicy)
{
    enum class Case
    {
        Direct,
        Disabled,
        LiveProduct,
        LiveUpper,
        AliasStore,
        ChangedBase,
        ChangedFactor,
        ClaimedGap,
        ClaimMultiply,
        ClaimAccumulate,
        Branch,
        Rip,
        DuplicateRelocation
    };
    constexpr MicroReg accumulator = MicroReg::floatReg(0);
    constexpr MicroReg factor      = MicroReg::floatReg(1);
    constexpr MicroReg product     = MicroReg::floatReg(2);
    constexpr MicroReg base        = MicroReg::intReg(8);
    for (const auto test : {Case::Direct, Case::Disabled, Case::LiveProduct, Case::LiveUpper, Case::AliasStore, Case::ChangedBase, Case::ChangedFactor, Case::ClaimedGap, Case::ClaimMultiply, Case::ClaimAccumulate, Case::Branch, Case::Rip, Case::DuplicateRelocation})
    {
        MicroBuilder builder(ctx);
        auto         cfg = builder.backendBuildCfg();
        cfg.math.fma     = test != Case::Disabled;
        builder.setBackendBuildCfg(cfg);
        const bool rip = test == Case::Rip || test == Case::DuplicateRelocation;
        builder.emitOpBinaryRegRegMem(product, factor, rip ? MicroReg::instructionPointer() : base, rip ? 0 : 8, MicroOp::FloatMultiply, MicroOpBits::B64);
        const auto multiply = builder.instructions().lastInstructionRef();
        if (rip)
        {
            const MicroRelocation relocation{
                .kind           = MicroRelocation::Kind::GlobalInitAddress,
                .form           = MicroRelocation::Form::Relative32,
                .instructionRef = multiply,
                .targetAddress  = 0x1000,
            };
            builder.addRelocation(relocation);
            if (test == Case::DuplicateRelocation)
                builder.addRelocation(relocation);
        }
        builder.emitLoadRegMem(accumulator, base, 16, MicroOpBits::B128);
        const auto gap = builder.instructions().lastInstructionRef();
        if (test == Case::AliasStore)
            builder.emitLoadMemReg(base, 8, factor, MicroOpBits::B64);
        if (test == Case::ChangedBase)
            builder.emitOpBinaryRegImm(base, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        if (test == Case::ChangedFactor)
            builder.emitClearReg(factor, MicroOpBits::B128);
        if (test == Case::Branch)
        {
            const auto join = builder.createLabel();
            builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
            builder.emitNop();
            builder.placeLabel(join);
        }
        builder.emitOpBinaryRegReg(accumulator, product, MicroOp::FloatAdd, MicroOpBits::B64);
        const auto accumulate = builder.instructions().lastInstructionRef();
        if (test == Case::LiveUpper)
            builder.emitLoadRegReg(product, factor, MicroOpBits::B64);
        if (test == Case::LiveProduct || test == Case::LiveUpper)
            builder.emitLoadMemReg(base, 32, product, MicroOpBits::B128);
        builder.emitClearReg(product, MicroOpBits::B128);
        builder.emitLoadMemReg(base, 48, accumulator, MicroOpBits::B128);
        builder.emitRet();

        X64Encoder              encoder(ctx);
        PostRaPeephole::Context context;
        context.builder     = &builder;
        context.storage     = &builder.instructions();
        context.operands    = &builder.operands();
        context.encoder     = &encoder;
        context.floatReturn = CallConv::get(CallConvKind::C).floatReturn;
        if (test == Case::ClaimedGap)
            context.claimAll({gap});
        if (test == Case::ClaimMultiply)
            context.claimAll({multiply});
        if (test == Case::ClaimAccumulate)
            context.claimAll({accumulate});
        PostRaPeephole::optimizeFloatInstructions(context);
        const bool fused = std::ranges::any_of(context.actions, [accumulate](const auto& action) { return action.ref == accumulate && action.newOp == MicroInstrOpcode::OpTernaryRegRegMem; });
        if (fused != (test == Case::Direct || test == Case::Rip))
            return Result::Error;
        if (fused && (!context.isClaimed(multiply) || !context.isClaimed(gap) || !context.isClaimed(accumulate)))
            return Result::Error;
        if (rip)
            for (const auto& relocation : builder.codeRelocations())
                if (relocation.instructionRef != (fused ? accumulate : multiply))
                    return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_MemoryProductContractionMatchesFusedRounding)
{
    const auto         base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg accumulator = MicroReg::floatReg(0);
    constexpr MicroReg factor      = MicroReg::floatReg(1);
    constexpr MicroReg product     = MicroReg::floatReg(2);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        // The first product rounds to one when computed separately. FMA keeps
        // its small residual after adding minus one, so this detects contraction.
        const std::array<std::array<uint64_t, 3>, 4> samples = bits == MicroOpBits::B32
                                                                   ? std::array<std::array<uint64_t, 3>, 4>{{{0xBF800000, 0x3F800001, 0x3F7FFFFE}, {0x80000000, 0, 0x80000000}, {0x7FC01234, 0x3F800000, 0x40000000}, {0x7F800000, 0xBF800000, 0x7F800000}}}
                                                                   : std::array<std::array<uint64_t, 3>, 4>{{{0xBFF0000000000000, 0x3FF0000000000001, 0x3FEFFFFFFFFFFFFE}, {0x8000000000000000, 0, 0x8000000000000000}, {0x7FF8000000001234, 0x3FF0000000000000, 0x4000000000000000}, {0x7FF0000000000000, 0xBFF0000000000000, 0x7FF0000000000000}}};
        for (const auto op : {MicroOp::FloatAdd, MicroOp::FloatSubtract})
        {
            for (const bool independentProduct : {false, true})
            {
                for (const auto& sample : samples)
                {
                    std::array<uint64_t, 10> reference{};
                    for (const bool contract : {false, true})
                    {
                        std::array<uint64_t, 10> values = {sample[0] | (bits == MicroOpBits::B32 ? 0xFEDCBA9800000000 : 0), 0x89ABCDEF01234567, sample[1], 0x0123456789ABCDEF, sample[2], UINT64_MAX};
                        MicroBuilder             builder(ctx);
                        auto                     cfg = builder.backendBuildCfg();
                        cfg.math.fma                 = true;
                        builder.setBackendBuildCfg(cfg);
                        builder.emitLoadRegMem(factor, base, 16, MicroOpBits::B128);
                        if (contract)
                        {
                            if (independentProduct)
                                builder.emitOpBinaryRegRegMem(product, factor, base, 32, MicroOp::FloatMultiply, bits);
                            else
                            {
                                builder.emitLoadRegReg(product, factor, MicroOpBits::B128);
                                builder.emitOpBinaryRegMem(product, base, 32, MicroOp::FloatMultiply, bits);
                            }
                            builder.emitLoadRegMem(accumulator, base, 0, MicroOpBits::B128);
                            builder.emitOpBinaryRegReg(accumulator, product, op, bits);
                        }
                        else
                        {
                            builder.emitLoadRegMem(accumulator, base, 0, MicroOpBits::B128);
                            builder.emitLoadRegMem(product, base, 32, bits);
                            builder.emitOpTernaryRegRegReg(accumulator, factor, product, op == MicroOp::FloatAdd ? MicroOp::FloatAddProduct : MicroOp::FloatSubtractProduct, bits);
                        }
                        builder.emitClearReg(product, MicroOpBits::B128);
                        builder.emitLoadMemReg(base, 48, accumulator, MicroOpBits::B128);
                        builder.emitLoadMemReg(base, 64, factor, MicroOpBits::B128);
                        builder.emitRet();
                        SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), contract));
                        if (!contract)
                            reference = values;
                        else if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpTernaryRegRegMem) != 1)
                            return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PackedFusedMemoryPreservesEveryLane)
{
    const auto                                   base    = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg                           result  = MicroReg::floatReg(0);
    constexpr MicroReg                           left    = MicroReg::floatReg(1);
    constexpr MicroReg                           loaded  = MicroReg::floatReg(2);
    const std::array<std::array<uint64_t, 6>, 4> samples = {{
        {0x8000000000000000, 0x7FF8000000001234, 0x3FF8000000000000, 0x7FF0000000004321, 0x7FF0000000000000, 0xFFF0000000000000},
        {0x8000000000000000, 0x7FC012347F800000, 0x3FC000007F801234, 0xBF8000003F800001, 0xFF80000080000000, 0x3F7FFFFE00000000},
        {0xBFF0000000000000, 0x8000000000000000, 0x3FF0000000000001, 0x8000000000000000, 0x3FEFFFFFFFFFFFFE, 0},
        {0xBF800000BF800000, 0x8000000000000000, 0x3F8000013F800001, 0x8000000000000000, 0x3F7FFFFE3F7FFFFE, 0},
    }};
    for (const auto op : {MicroOp::VecAddProductF32, MicroOp::VecAddProductF64, MicroOp::VecSubtractProductF32, MicroOp::VecSubtractProductF64, MicroOp::VecProductAddF32, MicroOp::VecProductAddF64, MicroOp::VecProductSubtractFromF32, MicroOp::VecProductSubtractFromF64})
    {
        for (const auto& sample : samples)
        {
            for (const bool vectorLoad : {false, true})
            {
                std::array<uint64_t, 10> reference{};
                for (const bool optimize : {false, true})
                {
                    std::array<uint64_t, 10> values{};
                    std::ranges::copy(sample, values.begin());
                    MicroBuilder builder(ctx);
                    builder.emitLoadRegMem(result, base, 0, MicroOpBits::B128);
                    builder.emitLoadRegMem(left, base, 16, MicroOpBits::B128);
                    if (vectorLoad)
                        builder.emitLoadVecRegMem(loaded, base, 32, MicroOpBits::B128);
                    else
                        builder.emitLoadRegMem(loaded, base, 32, MicroOpBits::B128);
                    builder.emitOpTernaryRegRegReg(result, left, loaded, op, MicroOpBits::B128);
                    builder.emitClearReg(loaded, MicroOpBits::B128);
                    builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
                    builder.emitLoadMemReg(base, 64, left, MicroOpBits::B128);
                    builder.emitRet();
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                    if (!optimize)
                        reference = values;
                    else if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpTernaryRegRegMem) != 1)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Packed contraction in 128- and 256-bit registers rounds each lane like the
// scalar fused operation.
SWC_TEST_BEGIN(PostRAPeephole_PackedContractionMatchesScalarFusedRounding)
{
    const auto         base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg accumulator = MicroReg::floatReg(0);
    constexpr MicroReg left        = MicroReg::floatReg(1);
    constexpr MicroReg right       = MicroReg::floatReg(2);
    constexpr MicroReg temporary   = MicroReg::floatReg(3);
    for (const auto& [bits, vectorBits] : {std::pair{MicroOpBits::B32, MicroOpBits::B128}, std::pair{MicroOpBits::B64, MicroOpBits::B128},
                                           std::pair{MicroOpBits::B32, MicroOpBits::B256}, std::pair{MicroOpBits::B64, MicroOpBits::B256}})
    {
        // The first lane keeps the residual that separate multiplication loses.
        // Other lanes exercise signed zero and different finite operand signs.
        const std::array<std::array<uint64_t, 3>, 4> samples = bits == MicroOpBits::B32
                                                                   ? std::array<std::array<uint64_t, 3>, 4>{{{0xBF800000, 0x3F800001, 0x3F7FFFFE}, {0x80000000, 0, 0x80000000}, {0x3FC00000, 0xC0000000, 0x40400000}, {0x00800000, 0x40000000, 0xBF000000}}}
                                                                   : std::array<std::array<uint64_t, 3>, 4>{{{0xBFF0000000000000, 0x3FF0000000000001, 0x3FEFFFFFFFFFFFFE}, {0x8000000000000000, 0, 0x8000000000000000}, {0x3FF8000000000000, 0xC000000000000000, 0x4008000000000000}, {0x0010000000000000, 0x4000000000000000, 0xBFE0000000000000}}};
        const uint32_t                               stride  = vectorBits == MicroOpBits::B256 ? 32 : 16;
        const uint32_t                               bytes   = getNumBytes(bits);
        const uint32_t                               lanes   = stride / bytes;
        for (const bool subtract : {false, true})
        {
            for (const MicroReg destination : {accumulator, left, right})
            {
                for (const MicroReg product : {temporary, left, right})
                {
                    for (uint32_t rotation = 0; rotation < samples.size(); ++rotation)
                    {
                        std::array<uint64_t, 16> input{};
                        for (uint32_t lane = 0; lane < lanes; ++lane)
                            for (uint32_t operand = 0; operand < 3; ++operand)
                                std::memcpy(reinterpret_cast<uint8_t*>(input.data()) + operand * stride + lane * bytes, &samples[(rotation + lane) % samples.size()][operand], bytes);

                        std::array<uint64_t, 16> reference{};
                        for (const bool contract : {false, true})
                        {
                            auto         values = input;
                            MicroBuilder builder(ctx);
                            auto         cfg = builder.backendBuildCfg();
                            cfg.math.fma     = true;
                            cfg.math.noNaN   = true;
                            builder.setBackendBuildCfg(cfg);
                            if (contract)
                            {
                                builder.emitLoadVecRegMem(left, base, stride, vectorBits);
                                builder.emitLoadVecRegMem(right, base, 2 * stride, vectorBits);
                                builder.emitOpBinaryRegRegReg(product, left, right, bits == MicroOpBits::B32 ? MicroOp::VecMulF32 : MicroOp::VecMulF64, vectorBits);
                                builder.emitLoadVecRegMem(accumulator, base, 0, vectorBits);
                                const auto op = subtract ? (bits == MicroOpBits::B32 ? MicroOp::VecSubF32 : MicroOp::VecSubF64) : (bits == MicroOpBits::B32 ? MicroOp::VecAddF32 : MicroOp::VecAddF64);
                                builder.emitOpBinaryRegRegReg(destination, accumulator, product, op, vectorBits);
                                builder.emitStoreVecMemReg(base, 3 * stride, destination, vectorBits);
                            }
                            else
                            {
                                for (uint32_t lane = 0; lane < lanes; ++lane)
                                {
                                    builder.emitLoadRegMem(accumulator, base, lane * bytes, bits);
                                    builder.emitLoadRegMem(left, base, stride + lane * bytes, bits);
                                    builder.emitLoadRegMem(right, base, 2 * stride + lane * bytes, bits);
                                    builder.emitOpTernaryRegRegReg(accumulator, left, right, subtract ? MicroOp::FloatSubtractProduct : MicroOp::FloatAddProduct, bits);
                                    builder.emitLoadMemReg(base, 3 * stride + lane * bytes, accumulator, bits);
                                }
                            }
                            for (const MicroReg reg : {accumulator, left, right, temporary})
                                builder.emitClearReg(reg, MicroOpBits::B128);
                            builder.emitRet();
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), contract));
                            if (!contract)
                                reference = values;
                            else
                            {
                                if (values != reference)
                                    return Result::Error;
                                bool fused = false;
                                for (const MicroInstr& inst : builder.instructions().view())
                                    if ((inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::OpTernaryRegRegMem) && isFusedFloatMicroOp(inst.ops(builder.operands())[4].microOp) &&
                                        inst.ops(builder.operands())[3].opBits == vectorBits)
                                        fused = true;
                                if (!fused)
                                    return Result::Error;
                            }
                        }
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PackedContractionRespectsPolicyAndDependencies)
{
    enum class Case
    {
        Direct,
        Disabled,
        ObservableNaN,
        MixedElements,
        LiveProduct,
        ChangedFactor,
        ClaimedGap,
        ClaimedMultiply,
        ClaimedAccumulate,
        Branch,
    };
    constexpr MicroReg accumulator = MicroReg::floatReg(0);
    constexpr MicroReg left        = MicroReg::floatReg(1);
    constexpr MicroReg right       = MicroReg::floatReg(2);
    constexpr MicroReg product     = MicroReg::floatReg(3);
    constexpr MicroReg base        = MicroReg::intReg(8);
    for (const auto test : {Case::Direct, Case::Disabled, Case::ObservableNaN, Case::MixedElements, Case::LiveProduct, Case::ChangedFactor, Case::ClaimedGap, Case::ClaimedMultiply, Case::ClaimedAccumulate, Case::Branch})
    {
        MicroBuilder builder(ctx);
        auto         cfg = builder.backendBuildCfg();
        cfg.math.fma     = test != Case::Disabled;
        cfg.math.noNaN   = test != Case::ObservableNaN;
        builder.setBackendBuildCfg(cfg);
        builder.emitOpBinaryRegRegReg(product, left, right, MicroOp::VecMulF64, MicroOpBits::B128);
        const auto multiply = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(accumulator, base, 0, MicroOpBits::B128);
        const auto gap = builder.instructions().lastInstructionRef();
        if (test == Case::ChangedFactor)
            builder.emitClearReg(left, MicroOpBits::B128);
        if (test == Case::Branch)
        {
            const auto join = builder.createLabel();
            builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
            builder.emitNop();
            builder.placeLabel(join);
        }
        builder.emitOpBinaryRegRegReg(accumulator, accumulator, product, test == Case::MixedElements ? MicroOp::VecAddF32 : MicroOp::VecAddF64, MicroOpBits::B128);
        const auto accumulate = builder.instructions().lastInstructionRef();
        if (test == Case::LiveProduct)
            builder.emitLoadMemReg(base, 32, product, MicroOpBits::B128);
        builder.emitClearReg(product, MicroOpBits::B128);
        builder.emitLoadMemReg(base, 48, accumulator, MicroOpBits::B128);
        builder.emitRet();
        X64Encoder              encoder(ctx);
        PostRaPeephole::Context context;
        context.builder     = &builder;
        context.storage     = &builder.instructions();
        context.operands    = &builder.operands();
        context.encoder     = &encoder;
        context.floatReturn = CallConv::get(CallConvKind::C).floatReturn;
        if (test == Case::ClaimedGap)
            context.claimAll({gap});
        if (test == Case::ClaimedMultiply)
            context.claimAll({multiply});
        if (test == Case::ClaimedAccumulate)
            context.claimAll({accumulate});
        PostRaPeephole::optimizeFloatInstructions(context);
        const bool fused = std::ranges::any_of(context.actions, [accumulate](const auto& action) { return action.ref == accumulate && action.newOp == MicroInstrOpcode::OpTernaryRegRegReg; });
        if (fused != (test == Case::Direct))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_CanonicalMaskTestPreservesObservations)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg mask   = MicroReg::intReg(10);
    constexpr MicroReg result = MicroReg::intReg(3);
    constexpr MicroReg extra  = MicroReg::intReg(8);
    constexpr MicroReg left   = MicroReg::floatReg(0);
    constexpr MicroReg right  = MicroReg::floatReg(1);
    constexpr MicroReg vector = MicroReg::floatReg(2);
    for (uint32_t variant = 0; variant < 6; ++variant)
    {
        for (const uint64_t input : {0ull, 0x0001000200030004ull})
        {
            std::array<uint64_t, 6> expected{};
            for (const bool optimize : {false, true})
            {
                std::array<uint64_t, 6> values = {input, input, 0, 0, 0, 0};
                MicroBuilder            builder(ctx);
                builder.emitLoadVecRegMem(left, base, 0, MicroOpBits::B128);
                builder.emitLoadVecRegMem(right, base, 16, MicroOpBits::B128);
                const MicroOp compare = variant == 1 || variant == 5 ? MicroOp::VecXor : variant == 4 ? MicroOp::VecCmpEq8
                                                                                                      : MicroOp::VecCmpEq16;
                builder.emitOpBinaryRegRegReg(vector, left, right, compare, MicroOpBits::B128);
                builder.emitVecUnaryRegReg(mask, vector, MicroOp::VecMoveMaskB, MicroOpBits::B128);
                builder.emitSetCondReg(result, MicroCond::NotEqual);
                const auto setRef = builder.instructions().lastInstructionRef();
                const auto test   = MicroOperands::regImm(mask, MicroOpBits::B32, ApInt(variant >= 4 ? 0 : 0xAAAA, 32));
                builder.instructions().insertDerivedBefore(builder.operands(), setRef, variant >= 4 ? MicroInstrOpcode::CmpRegImm : MicroInstrOpcode::TestRegImm, test);
                if (variant == 2)
                    builder.emitLoadMemReg(base, 40, mask, MicroOpBits::B32);
                if (variant == 3)
                {
                    builder.emitSetCondReg(extra, MicroCond::Parity);
                    builder.emitLoadMemReg(base, 40, extra, MicroOpBits::B8);
                }
                builder.emitLoadMemReg(base, 32, result, MicroOpBits::B8);
                builder.emitRet();
                SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                if (!optimize)
                    expected = values;
                else if (values != expected || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecTestReg) != (variant == 0 || variant == 4 ? 1u : 0u))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_RepeatedVectorClearAfterStore)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg vector = MicroReg::floatReg(0);
    constexpr MicroReg other  = MicroReg::floatReg(1);
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        std::array<uint64_t, 8> expected{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 8> values = {1, 2, 3, 4, 5, 6, 7, 8};
            MicroBuilder            builder(ctx);
            builder.emitLoadVecRegMem(other, base, 0, MicroOpBits::B128);
            builder.emitLoadVecRegMem(vector, base, 0, MicroOpBits::B128);
            builder.emitClearReg(variant == 2 ? other : vector, MicroOpBits::B128);
            builder.emitLoadMemReg(base, 16, variant == 1 ? other : vector, MicroOpBits::B128);
            if (variant == 4)
                builder.emitLoadVecRegMem(vector, base, 0, MicroOpBits::B128);
            if (variant >= 3)
                builder.emitLoadMemReg(base, 48, vector, MicroOpBits::B128);
            builder.emitClearReg(vector, MicroOpBits::B128);
            builder.emitLoadMemReg(base, 32, vector, MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
            if (!optimize)
                expected = values;
            else if (values != expected || ((variant == 0 || variant == 3) && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 1))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_AllEqualVectorMaskPreservesObservations)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg mask   = MicroReg::intReg(10);
    constexpr MicroReg result = MicroReg::intReg(3);
    constexpr MicroReg extra  = MicroReg::intReg(8);
    constexpr MicroReg left   = MicroReg::floatReg(0);
    constexpr MicroReg right  = MicroReg::floatReg(1);
    constexpr MicroReg vector = MicroReg::floatReg(2);
    for (uint32_t variant = 0; variant < 8; ++variant)
    {
        for (const bool equal : {false, true})
        {
            std::array<uint64_t, 8> expected{};
            for (const bool optimize : {false, true})
            {
                std::array<uint64_t, 8> values = {0x1122334455667788ull, 0x99aabbccddeeff00ull,
                                                  equal ? 0x1122334455667788ull : 0x1122334455667789ull,
                                                  0x99aabbccddeeff00ull, 0, 0, 0, 0};
                MicroBuilder            builder(ctx);
                builder.emitLoadVecRegMem(left, base, 0, MicroOpBits::B128);
                builder.emitLoadVecRegMem(right, base, 16, MicroOpBits::B128);
                const MicroOp ops[]   = {MicroOp::VecCmpEq8, MicroOp::VecCmpEq16, MicroOp::VecCmpEq32, MicroOp::VecCmpEq64};
                const MicroOp compare = variant == 7 ? MicroOp::VecCmpGtS16 : ops[variant < 4 ? variant : 1];
                builder.emitOpBinaryRegRegReg(vector, left, right, compare, MicroOpBits::B128);
                builder.emitVecUnaryRegReg(mask, vector, MicroOp::VecMoveMaskB, MicroOpBits::B128);
                builder.emitSetCondReg(result, MicroCond::NotEqual);
                const auto setRef = builder.instructions().lastInstructionRef();
                const auto test   = MicroOperands::regImm(mask, MicroOpBits::B32, ApInt(0xFFFF, 32));
                builder.instructions().insertDerivedBefore(builder.operands(), setRef, MicroInstrOpcode::CmpRegImm, test);
                if (variant == 4)
                    builder.emitLoadMemReg(base, 48, vector, MicroOpBits::B128);
                if (variant == 5)
                    builder.emitLoadMemReg(base, 40, mask, MicroOpBits::B32);
                if (variant == 6)
                {
                    builder.emitSetCondReg(extra, MicroCond::Parity);
                    builder.emitLoadMemReg(base, 40, extra, MicroOpBits::B8);
                }
                builder.emitLoadMemReg(base, 32, result, MicroOpBits::B8);
                builder.emitRet();
                SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                if (!optimize)
                    expected = values;
                else if (values != expected || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecTestReg) != (variant < 4 ? 1u : 0u))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ScalarClearTracksPackedLaneReads)
{
    for (uint32_t variant = 0; variant < 6; ++variant)
    {
        std::array<uint64_t, 4> expected{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 4> values = {0x4008000000000000ULL, 0xF123456789ABCDEFULL, 0, 0};
            MicroBuilder            builder(ctx);
            const MicroReg          base   = CallConv::get(CallConvKind::C).intArgRegs[0];
            const MicroReg          source = MicroReg::floatReg(0);
            const MicroReg          copied = MicroReg::floatReg(1);
            const MicroReg          result = MicroReg::floatReg(2);
            builder.emitLoadVecRegMem(source, base, 0, MicroOpBits::B128);
            builder.emitClearReg(copied, MicroOpBits::B64);
            builder.emitLoadRegReg(copied, source, MicroOpBits::B64);
            MicroReg output = result;
            if (variant == 0)
                output = copied;
            else if (variant == 1)
                builder.emitOpBinaryRegRegReg(result, copied, source, MicroOp::VecUnpackLo64, MicroOpBits::B128);
            else if (variant == 2 || variant == 5)
                builder.emitVecShuffleRegRegImm(result, copied, variant == 2 ? 0xEE : 0x44, MicroOpBits::B128);
            else
                builder.emitOpBinaryRegRegImm(result, copied, ApInt(uint64_t{variant == 3 ? 8u : variant == 6 ? 256u
                                                                                                              : 16u},
                                                                    64),
                                              MicroOp::VecShiftRightBytes, MicroOpBits::B128);
            builder.emitStoreVecMemReg(base, 16, output, MicroOpBits::B128);
            builder.emitClearReg(copied, MicroOpBits::B128);
            builder.emitClearReg(result, MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
            if (optimize && values != expected)
                return Result::Error;
            expected = values;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A broadcast can disappear only when every observed lane stays in place.
SWC_TEST_BEGIN(PostRAPeephole_ShufflePreservesDemandedLanes)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg other  = MicroReg::floatReg(1);
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        std::array<uint64_t, 4> expected{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 4> values = {0x0123456789ABCDEF, 0xFEDCBA9876543210, 0, 0};
            MicroBuilder            builder(ctx);
            builder.emitLoadVecRegMem(source, base, 0, MicroOpBits::B128);
            builder.emitVecShuffleRegRegImm(source, source, variant == 2 ? 0x4E : 0x44, MicroOpBits::B128);
            if (variant >= 3)
            {
                builder.emitOpBinaryRegRegReg(other, source, source, MicroOp::VecUnpackLo64, MicroOpBits::B128);
                builder.emitOpBinaryRegRegReg(source, variant == 3 ? other : source, other, MicroOp::VecXor, MicroOpBits::B128);
                builder.emitStoreVecMemReg(base, 16, variant == 3 ? other : source, MicroOpBits::B128);
            }
            else if (variant != 1)
                builder.emitOpBinaryRegRegReg(source, source, source, MicroOp::VecUnpackLo64, MicroOpBits::B128);
            if (variant < 3)
                builder.emitStoreVecMemReg(base, 16, source, MicroOpBits::B128);
            builder.emitClearReg(other, MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
            if (!optimize)
                expected = values;
            else if (values != expected || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecShuffleRegRegImm) != (variant == 0 || variant == 3 ? 0u : 1u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_BooleanRetestPreservesResultsAndFlags)
{
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value = MicroReg::intReg(0);
    constexpr MicroReg flag  = MicroReg::intReg(3);
    for (const bool inverted : {false, true})
    {
        for (const bool flagsLive : {false, true})
        {
            for (const uint64_t input : {0ull, 1ull})
            {
                std::array<uint64_t, 3> expected{};
                for (const bool optimize : {false, true})
                {
                    std::array<uint64_t, 3> values = {input, 0, 0};
                    MicroBuilder            builder(ctx);
                    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
                    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
                    builder.emitSetCondReg(value, MicroCond::Equal);
                    builder.emitCmpRegImm(value, ApInt(0, 8), MicroOpBits::B8);
                    builder.emitSetCondReg(value, inverted ? MicroCond::Equal : MicroCond::NotEqual);
                    if (flagsLive)
                    {
                        builder.emitSetCondReg(flag, MicroCond::Equal);
                        builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
                    }
                    builder.emitLoadMemReg(base, 8, value, MicroOpBits::B8);
                    builder.emitRet();
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                    if (!optimize)
                        expected = values;
                    else if (values != expected)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Execute the full vector result: scalar copies preserve the cleared upper lanes,
// while a three-operand arithmetic result takes them from its first input.
SWC_TEST_BEGIN(PostRAPeephole_DeadFloatClearPreservesAllObservedLanes)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg left   = MicroReg::floatReg(0);
    constexpr MicroReg right  = MicroReg::floatReg(1);
    constexpr MicroReg result = MicroReg::floatReg(2);
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        std::array<uint64_t, 8> expected{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 8> values = {0x4000000000000000, 0x4010000000000000, 0x4020000000000000, 0x4030000000000000};
            MicroBuilder            builder(ctx);
            builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
            builder.emitLoadRegMem(right, base, 16, MicroOpBits::B128);
            builder.emitClearReg(result, MicroOpBits::B64);
            // A disjoint load separates the clear from its eventual replacement.
            builder.emitLoadRegMem(MicroReg::intReg(0), base, 48, MicroOpBits::B64);
            if (variant == 3)
                builder.emitLoadRegReg(result, left, MicroOpBits::B64);
            else
            {
                if (variant == 4)
                    builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
                builder.emitOpBinaryRegRegReg(result, variant == 1 ? result : left, variant == 2 ? result : right, MicroOp::FloatAdd, MicroOpBits::B64);
            }
            builder.emitLoadMemReg(base, 32, result, MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
            if (!optimize)
                expected = values;
            else if (values != expected || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != (variant == 0 ? 0u : 1u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DeadFloatClearRequiresEverySuccessorToOverwrite)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg result = MicroReg::floatReg(2);
    for (const bool bothPaths : {false, true})
    {
        for (const uint64_t taken : {0ull, 1ull})
        {
            std::array<uint64_t, 8> expected{};
            for (const bool optimize : {false, true})
            {
                std::array<uint64_t, 8> values = {0x4000000000000000, 0x4010000000000000, taken};
                MicroBuilder            builder(ctx);
                const auto              alternate = builder.createLabel();
                const auto              join      = builder.createLabel();
                builder.emitLoadRegMem(source, base, 0, MicroOpBits::B128);
                builder.emitClearReg(result, MicroOpBits::B64);
                builder.emitCmpMemImm(base, 16, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, alternate);
                builder.emitLoadRegReg(result, source, MicroOpBits::B128);
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
                builder.placeLabel(alternate);
                if (bothPaths)
                    builder.emitLoadRegMem(result, base, 0, MicroOpBits::B128);
                builder.placeLabel(join);
                builder.emitLoadMemReg(base, 32, result, MicroOpBits::B128);
                builder.emitRet();
                SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                if (!optimize)
                    expected = values;
                else if (values != expected || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != (bothPaths ? 0u : 1u))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_GuardedAdjacentValueExecutes)
{
    const MicroReg     base      = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg element   = MicroReg::intReg(8);
    constexpr MicroReg result    = MicroReg::intReg(9);
    constexpr MicroReg temporary = MicroReg::intReg(10);
    constexpr MicroReg bound     = MicroReg::intReg(11);
    constexpr MicroReg current   = MicroReg::intReg(0);
    enum class Case
    {
        Direct,
        NonAdjacentIndex,
        ComparedOtherAddress,
        ReloadOtherAddress,
        OppositeCondition,
        NarrowCompare,
        LiveFlags,
        ExternalEntry,
        PartialKill
    };
    for (const auto test : {Case::Direct, Case::NonAdjacentIndex, Case::ComparedOtherAddress, Case::ReloadOtherAddress, Case::OppositeCondition, Case::NarrowCompare, Case::LiveFlags, Case::ExternalEntry, Case::PartialKill})
        for (const uint64_t scale : {1, 2, 4, 8})
        {
            for (const uint64_t limit : {1, 2})
            {
                for (const uint64_t value : {0ull, 17ull, 0x8000000000000000ull, 0xFFFFFFFFFFFFFFFFull})
                {
                    std::array<uint64_t, 16> reference{};
                    for (const bool optimize : {false, true})
                    {
                        std::array<uint64_t, 16> values{};
                        values[8]  = value;
                        values[9]  = 17;
                        values[11] = 23;
                        MicroBuilder builder(ctx);
                        const auto   join = builder.createLabel();
                        builder.emitLoadRegImm(element, ApInt(0, 64), MicroOpBits::B64);
                        builder.emitLoadRegImm(bound, ApInt(limit, 64), MicroOpBits::B64);
                        builder.emitLoadRegImm(current, ApInt(88, 64), MicroOpBits::B64);
                        builder.emitLoadRegImm(temporary, ApInt(0x123456789ABCDEF0ull, 64), MicroOpBits::B64);
                        if (test == Case::ExternalEntry)
                        {
                            builder.emitLoadRegImm(result, ApInt(0, 64), MicroOpBits::B64);
                            builder.emitCmpRegImm(bound, ApInt(0, 64), MicroOpBits::B64);
                            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
                        }
                        builder.emitLoadAddressRegMem(result, element, test == Case::NonAdjacentIndex ? 2 : 1, MicroOpBits::B64);
                        builder.emitCmpRegReg(result, bound, MicroOpBits::B64);
                        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, join);
                        const MicroInstrRef branch = builder.instructions().lastInstructionRef();
                        builder.emitLoadAmcRegMem(temporary, MicroOpBits::B64, base, element, scale, 64, MicroOpBits::B64);
                        const MicroInstrRef left = builder.instructions().lastInstructionRef();
                        builder.emitCmpRegReg(temporary, result, MicroOpBits::B64);
                        const MicroInstrRef placeholder = builder.instructions().lastInstructionRef();
                        const auto          compare     = MicroOperands::regAmc(base, element, temporary, MicroOpBits::B64, test == Case::NarrowCompare ? MicroOpBits::B32 : MicroOpBits::B64, scale, 64 + scale * (test == Case::ComparedOtherAddress ? 2 : 1));
                        builder.instructions().insertDerivedBefore(builder.operands(), placeholder, MicroInstrOpcode::CmpAmcReg, compare);
                        builder.instructions().erase(placeholder);
                        builder.emitLoadCondRegReg(element, result, test == Case::OppositeCondition ? MicroCond::AboveOrEqual : MicroCond::Below, MicroOpBits::B64);
                        if (test == Case::LiveFlags)
                            builder.emitSetCondReg(current, MicroCond::Below);
                        builder.placeLabel(join);
                        builder.emitLoadAmcRegMem(result, MicroOpBits::B64, base, element, scale, test == Case::ReloadOtherAddress ? 72 : 64, MicroOpBits::B64);
                        builder.emitLoadAmcRegMem(temporary, test == Case::PartialKill ? MicroOpBits::B16 : MicroOpBits::B64, base, current, 1, 0, MicroOpBits::B64);
                        builder.emitCmpRegReg(temporary, result, MicroOpBits::B64);
                        builder.emitSetCondReg(current, MicroCond::BelowOrEqual);
                        builder.emitLoadMemReg(base, 0, element, MicroOpBits::B64);
                        builder.emitLoadMemReg(base, 8, result, MicroOpBits::B64);
                        builder.emitLoadMemReg(base, 16, temporary, MicroOpBits::B64);
                        builder.emitLoadMemReg(base, 24, current, MicroOpBits::B8);
                        builder.emitRet();
                        X64Encoder encoder(ctx);
                        if (optimize)
                        {
                            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::AddCarryRegImm) != (test == Case::Direct ? 1u : 0u) ||
                                (test == Case::Direct && builder.instructions().findNextInstructionRef(left) != branch))
                            {
                                Logger::print(ctx, std::format("selected shape case={} scale={} limit={} value={}\n", static_cast<int>(test), scale, limit, value));
                                return Result::Error;
                            }
                        }
                        SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
                        if (!optimize)
                            reference = values;
                        else if (values != reference)
                        {
                            Logger::print(ctx, std::format("selected value case={} scale={} limit={} value={} actual={},{},{},{} expected={},{},{},{}\n", static_cast<int>(test), scale, limit, value, values[0], values[1], values[2], values[3], reference[0], reference[1], reference[2], reference[3]));
                            return Result::Error;
                        }
                    }
                }
            }
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ConditionalSwapCarriesBothEdges)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg a      = MicroReg::intReg(8);
    constexpr MicroReg b      = MicroReg::intReg(9);
    constexpr MicroReg indexA = MicroReg::intReg(10);
    constexpr MicroReg indexB = MicroReg::intReg(11);
    constexpr MicroReg other  = MicroReg::intReg(0);
    enum class Case
    {
        Direct,
        PartialOverlap,
        ExternalEntry,
        NarrowLanes,
        OtherStore,
        LastStore
    };
    for (const auto test : {Case::Direct, Case::PartialOverlap, Case::ExternalEntry, Case::NarrowLanes, Case::OtherStore, Case::LastStore})
        for (const auto condition : {MicroCond::AboveOrEqual, MicroCond::GreaterOrEqual, MicroCond::Equal})
            for (const bool alias : {false, true})
                for (const bool retainsA : {false, true})
                    for (const bool gap : {false, true})
                        for (const uint64_t value : {0ull, 17ull, 0x8000000000000000ull, 0xFFFFFFFFFFFFFFFFull})
                        {
                            std::array<uint64_t, 16> reference{};
                            for (const bool optimize : {false, true})
                            {
                                std::array<uint64_t, 16> values{};
                                values[8]            = value;
                                values[9]            = 17;
                                values[10]           = 23;
                                const auto     bits  = test == Case::NarrowLanes ? MicroOpBits::B32 : MicroOpBits::B64;
                                const uint64_t scale = test == Case::PartialOverlap ? 4 : 8;
                                MicroBuilder   builder(ctx);
                                const auto     join = builder.createLabel();
                                builder.emitLoadRegImm(indexA, ApInt(0, 64), MicroOpBits::B64);
                                builder.emitLoadRegImm(indexB, ApInt(alias ? 0 : 1, 64), MicroOpBits::B64);
                                builder.emitLoadRegImm(other, ApInt(2, 64), MicroOpBits::B64);
                                if (test == Case::ExternalEntry)
                                {
                                    builder.emitCmpRegImm(other, ApInt(0, 64), MicroOpBits::B64);
                                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
                                }
                                if (test == Case::LastStore)
                                    builder.emitLoadAmcRegMem(b, bits, base, indexB, scale, 64, MicroOpBits::B64);
                                builder.emitLoadAmcRegMem(a, bits, base, indexA, scale, 64, MicroOpBits::B64);
                                if (test != Case::LastStore)
                                    builder.emitLoadAmcRegMem(b, bits, base, indexB, scale, 64, MicroOpBits::B64);
                                builder.emitCmpRegReg(a, b, bits);
                                builder.emitJumpToLabel(condition, MicroOpBits::B32, join);
                                builder.emitLoadAmcMemReg(base, indexB, scale, test == Case::OtherStore ? 72 : 64, MicroOpBits::B64, a, bits);
                                builder.emitLoadAmcMemReg(base, indexA, scale, 64, MicroOpBits::B64, b, bits);
                                builder.placeLabel(join);
                                if (gap)
                                    builder.emitLoadAmcRegMem(retainsA ? b : a, bits, base, other, 8, 64, MicroOpBits::B64);
                                builder.emitLoadAmcRegMem(retainsA ? a : b, bits, base, retainsA ? indexA : indexB, scale, 64, MicroOpBits::B64);
                                builder.emitSetCondReg(other, MicroCond::Below);
                                builder.emitLoadMemReg(base, 0, a, MicroOpBits::B64);
                                builder.emitLoadMemReg(base, 8, b, MicroOpBits::B64);
                                builder.emitLoadMemReg(base, 16, other, MicroOpBits::B8);
                                builder.emitRet();
                                X64Encoder encoder(ctx);
                                if (optimize)
                                {
                                    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                                    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) !=
                                        (test == Case::Direct || (test == Case::LastStore && retainsA && !gap) ? 2u : 3u) + (gap ? 1u : 0u))
                                        return Result::Error;
                                }
                                SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
                                if (!optimize)
                                    reference = values;
                                else if (values != reference)
                                    return Result::Error;
                            }
                        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedResultFlagsIgnoreOverflow)
{
    const MicroReg     base    = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg index   = MicroReg::intReg(8);
    constexpr MicroReg other   = MicroReg::intReg(9);
    const auto         execute = [&](MicroOpBits bits, MicroOp op, MicroCond condition, uint64_t value, uint32_t mode) -> Result {
        std::array<uint64_t, 16> reference{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 16> values{};
            const uint64_t           mask = getBitsMask(bits);
            values[8]                     = (value & mask) | (0xA5A55A5A12345678ull & ~mask);
            values[9]                     = 17;
            MicroBuilder builder(ctx);
            const auto   taken = builder.createLabel();
            const auto   done  = builder.createLabel();
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(other, ApInt(1, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(index, ApInt(1, 64), MicroOpBits::B64);
            builder.emitNop();
            const auto                       placeholder = builder.instructions().lastInstructionRef();
            std::array<MicroInstrOperand, 8> producer{};
            producer[0].reg      = base;
            producer[1].reg      = index;
            producer[3].opBits   = MicroOpBits::B64;
            producer[4].opBits   = bits;
            producer[5].valueU64 = 8;
            producer[6].valueU64 = 64;
            producer[7].microOp  = mode == 4 ? MicroOp::BitwiseNot : op;
            builder.instructions().insertDerivedBefore(builder.operands(), placeholder, MicroInstrOpcode::OpUnaryAmcMem, producer);
            std::array<MicroInstrOperand, 7> compare{};
            compare[0].reg      = base;
            compare[1].reg      = mode == 5 ? other : index;
            compare[2].opBits   = mode == 2 ? MicroOpBits::B32 : bits;
            compare[3].opBits   = MicroOpBits::B64;
            compare[4].valueU64 = 8;
            compare[5].valueU64 = mode == 1 ? 72 : 64;
            compare[6].setImmediateValue(ApInt(0, getNumBits(compare[2].opBits)));
            builder.instructions().insertDerivedBefore(builder.operands(), placeholder, MicroInstrOpcode::CmpAmcImm, compare);
            builder.instructions().erase(placeholder);
            builder.emitJumpToLabel(condition, MicroOpBits::B32, taken);
            if (mode == 3 || mode == 6)
            {
                builder.emitSetCondReg(other, mode == 3 ? MicroCond::Overflow : MicroCond::Below);
                builder.emitLoadMemReg(base, 8, other, MicroOpBits::B8);
            }
            builder.emitLoadMemImm(base, 0, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
            builder.placeLabel(taken);
            if (mode == 3 || mode == 6)
            {
                builder.emitSetCondReg(other, mode == 3 ? MicroCond::Overflow : MicroCond::Below);
                builder.emitLoadMemReg(base, 8, other, MicroOpBits::B8);
            }
            builder.emitLoadMemImm(base, 0, ApInt(1, 64), MicroOpBits::B64);
            builder.placeLabel(done);
            builder.emitRet();
            X64Encoder encoder(ctx);
            if (optimize)
            {
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcImm) != (mode ? 1u : 0u))
                    return Result::Error;
            }
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
            if (!optimize)
                reference = values;
            else if (values != reference)
                return Result::Error;
        }
        return Result::Continue;
    };
    for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t sign = 1ull << (getNumBits(bits) - 1);
        for (const auto op : {MicroOp::Add, MicroOp::Subtract, MicroOp::Negate})
            for (const auto condition : {MicroCond::Equal, MicroCond::NotEqual, MicroCond::Sign, MicroCond::NotSign,
                                         MicroCond::GreaterOrEqual, MicroCond::Less, MicroCond::Above, MicroCond::BelowOrEqual,
                                         MicroCond::Greater, MicroCond::LessOrEqual})
                for (const uint64_t value : {uint64_t{0}, uint64_t{1}, uint64_t{2}, sign - 1, sign, sign + 1, getBitsMask(bits)})
                    SWC_RESULT(execute(bits, op, condition, value, 0));
    }
    for (uint32_t mode = 1; mode < 7; ++mode)
        for (const auto condition : {MicroCond::Greater, MicroCond::LessOrEqual})
            SWC_RESULT(execute(MicroOpBits::B64, MicroOp::Subtract, condition, 0x8000000000000000ull, mode));
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PackedIntegerMemoryPreservesLanesAndOrder)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg index  = MicroReg::intReg(8);
    for (const auto op : {MicroOp::VecAdd8, MicroOp::VecAdd16, MicroOp::VecAdd32, MicroOp::VecAdd64,
                          MicroOp::VecSub8, MicroOp::VecSub16, MicroOp::VecSub32, MicroOp::VecSub64,
                          MicroOp::VecAnd, MicroOp::VecOr, MicroOp::VecXor})
        for (uint32_t destination = 0; destination < 3; ++destination)
            for (uint32_t address = 0; address < 3; ++address)
                for (const bool commute : {false, true})
                {
                    std::array<uint64_t, 12> reference{};
                    for (const bool optimize : {false, true})
                    {
                        std::array<uint64_t, 12> values = {0x80000000FFFFFFFFull, 0x7FFFFFFF01234567ull, UINT64_MAX,
                                                           0xFFFFFFFF00000001ull, 0x7654321080000000ull};
                        MicroBuilder             builder(ctx);
                        Runtime::BuildCfgBackend cfg{};
                        cfg.math.noNaN = false;
                        builder.setBackendBuildCfg(cfg);
                        const MicroReg result = destination == 1 ? left : destination == 2 ? loaded
                                                                                           : MicroReg::floatReg(3);
                        if (address == 1)
                            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
                        if (address == 2)
                        {
                            builder.emitLoadRegReg(index, base, MicroOpBits::B64);
                            builder.emitOpBinaryRegReg(index, CallConv::get(CallConvKind::C).stackPointer, MicroOp::Subtract, MicroOpBits::B64);
                        }
                        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                        if (address == 0)
                            builder.emitLoadVecRegMem(loaded, base, 24, MicroOpBits::B128);
                        else if (address == 2)
                            builder.emitLoadAmcRegMem(loaded, MicroOpBits::B128, index, CallConv::get(CallConvKind::C).stackPointer, 1, 24, MicroOpBits::B64);
                        else
                            builder.emitLoadAmcRegMem(loaded, MicroOpBits::B128, base, index, 8, 24, MicroOpBits::B64);
                        builder.emitOpBinaryRegRegReg(result, commute ? loaded : left, commute ? left : loaded, op, MicroOpBits::B128);
                        builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
                        builder.emitLoadMemReg(base, 64, left, MicroOpBits::B128);
                        builder.emitClearReg(loaded, MicroOpBits::B128);
                        builder.emitRet();
                        SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                        if (!optimize)
                            reference = values;
                        else
                        {
                            const bool     fold   = !commute || !isPackedIntegerSubtractMicroOp(op) || destination == 1;
                            const uint32_t folded = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegAmcMem) +
                                                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem);
                            if (values != reference || folded != (fold ? 1u : 0u))
                            {
                                Logger::print(ctx, std::format("packed-int op={} destination={} address={} commute={} equal={} folded={} expected={}\n", static_cast<int>(op), destination, address, commute, values == reference, folded, fold));
                                return Result::Error;
                            }
                        }
                    }
                }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_SharesFullLoadBetweenNarrowExtractAndReload)
{
    const MicroReg     base = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg low  = MicroReg::intReg(9);
    constexpr MicroReg wide = MicroReg::intReg(10);
    enum class Change : uint8_t
    {
        None,
        Store,
        ReadWide,
        OtherOffset,
    };

    for (const auto change : {Change::None, Change::Store, Change::ReadWide, Change::OtherOffset})
    {
        std::array<uint64_t, 8> expected{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 8> words = {0, 0, 0xFEDCABCD, 0x12345678, 0, 0, 0, 0};
            MicroBuilder            builder(ctx);
            builder.emitLoadRegImm(wide, ApInt(17, 32), MicroOpBits::B32);
            builder.emitLoadRegMem(low, base, 16, MicroOpBits::B32);
            builder.emitLoadZeroExtendRegReg(low, low, MicroOpBits::B32, MicroOpBits::B16);
            builder.emitOpBinaryRegImm(low, ApInt(3, 32), MicroOp::MultiplySigned, MicroOpBits::B32);
            if (change == Change::Store)
                builder.emitLoadMemReg(base, 16, low, MicroOpBits::B32);
            if (change == Change::ReadWide)
                builder.emitOpBinaryRegReg(low, wide, MicroOp::Add, MicroOpBits::B32);
            builder.emitLoadRegMem(wide, base, change == Change::OtherOffset ? 24 : 16, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(wide, ApInt(16, 32), MicroOp::ShiftRight, MicroOpBits::B32);
            builder.emitLoadMemReg(base, 32, low, MicroOpBits::B32);
            builder.emitLoadMemReg(base, 40, wide, MicroOpBits::B32);
            builder.emitRet();

            SWC_RESULT(executeForwardingCase(ctx, builder, words.data(), optimize));
            if (!optimize)
            {
                expected = words;
                continue;
            }

            if (words != expected)
                return Result::Error;
            const uint32_t remainingLoads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) +
                                            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegMem);
            if (change != Change::Store && remainingLoads != (change == Change::None ? 1u : 2u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_NarrowLoadConsumersPreserveFullResultsAndFlags)
{
    struct Widths
    {
        MicroOpBits load;
        MicroOpBits operation;
    };
    constexpr Widths widths[] = {
        {MicroOpBits::B64, MicroOpBits::B32},
        {MicroOpBits::B64, MicroOpBits::B16},
        {MicroOpBits::B32, MicroOpBits::B16},
        {MicroOpBits::B64, MicroOpBits::B8},
        {MicroOpBits::B32, MicroOpBits::B8},
        {MicroOpBits::B16, MicroOpBits::B8},
        {MicroOpBits::B8, MicroOpBits::B16},
        {MicroOpBits::B32, MicroOpBits::B64},
        {MicroOpBits::B16, MicroOpBits::B32},
    };
    const MicroReg base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    const MicroReg index       = MicroReg::intReg(8);
    const MicroReg flags       = MicroReg::intReg(9);
    const MicroReg loaded      = MicroReg::intReg(10);
    const MicroReg destination = MicroReg::intReg(11);
    for (const bool indexed : {false, true})
        for (const auto width : widths)
            for (const auto operation : {MicroOp::Add, MicroOp::Subtract, MicroOp::MultiplySigned, MicroOp::And, MicroOp::Or, MicroOp::Xor})
                for (uint32_t control = 0; control < 3; ++control)
                    for (const uint64_t input : {uint64_t{0}, uint64_t{0x80008000}, uint64_t{0xFEDCBA9876543210}, UINT64_MAX})
                    {
                        if (operation == MicroOp::MultiplySigned && width.operation == MicroOpBits::B8)
                            continue;
                        std::array<uint64_t, 8> expected{};
                        for (const bool optimize : {false, true})
                        {
                            std::array<uint64_t, 8> values = {0, 0, input, 0, 0, 0, 0, 0};
                            MicroBuilder            builder(ctx);
                            builder.emitLoadRegImm(destination, ApInt(0x8877665544332211, 64), MicroOpBits::B64);
                            builder.emitLoadRegImm(loaded, ApInt(0xAABBCCDDEEFF0011, 64), MicroOpBits::B64);
                            builder.emitLoadRegImm(index, ApInt(2, 64), MicroOpBits::B64);
                            if (indexed)
                                builder.emitLoadAmcRegMem(loaded, width.load, base, index, 8, 0, MicroOpBits::B64);
                            else
                                builder.emitLoadRegMem(loaded, base, 16, width.load);
                            if (control == 1)
                                builder.emitLoadMemImm(base, 16, ApInt(9, 64), MicroOpBits::B64);
                            builder.emitOpBinaryRegReg(destination, loaded, operation, width.operation);
                            builder.emitSetCondReg(flags, MicroCond::Overflow);
                            builder.emitLoadMemReg(base, 32, destination, MicroOpBits::B64);
                            builder.emitLoadMemReg(base, 40, flags, MicroOpBits::B8);
                            if (control == 2)
                                builder.emitLoadMemReg(base, 48, loaded, MicroOpBits::B64);
                            builder.emitRet();
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                            if (!optimize)
                                expected = values;
                            else
                            {
                                const bool folds  = control == 0 && getNumBits(width.operation) < getNumBits(width.load);
                                const auto opcode = indexed ? MicroInstrOpcode::OpBinaryRegAmcMem : MicroInstrOpcode::OpBinaryRegMem;
                                if (values != expected || Backend::Unittest::countOpcode(builder, opcode) != (folds ? 1u : 0u))
                                    return Result::Error;
                            }
                        }
                    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_NarrowMemoryKeepsFrameReloadsAvailable)
{
    const auto&    conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg local = MicroReg::intReg(12);
    for (const auto base : {conv.stackPointer, conv.framePointer, local})
        for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegMem(MicroReg::intReg(10), base, 48, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(MicroReg::intReg(11), MicroReg::intReg(10), MicroOp::Add, bits);
            builder.emitLoadMemReg(MicroReg::intReg(9), 0, MicroReg::intReg(11), MicroOpBits::B64);
            builder.emitRet();
            X64Encoder encoder(ctx);
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder, local));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem))
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedArithmeticReadsKeepPrecedingFrameStores)
{
    const auto         base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg index       = MicroReg::intReg(8);
    constexpr MicroReg left        = MicroReg::floatReg(1);
    constexpr MicroReg replacement = MicroReg::floatReg(2);
    constexpr MicroReg result      = MicroReg::floatReg(3);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64, MicroOpBits::B128})
    {
        std::array<uint64_t, 10> reference{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 10> values = bits == MicroOpBits::B32
                                                  ? std::array<uint64_t, 10>{0x3FC00000, 0, 0x40E00000, 0}
                                                  : std::array<uint64_t, 10>{0x3FF8000000000000, 0x4004000000000000,
                                                                             0x401C000000000000, 0x4022000000000000};
            MicroBuilder             builder(ctx);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
            builder.emitLoadRegMem(replacement, base, 16, MicroOpBits::B128);
            builder.emitLoadMemReg(base, 32, left, bits);
            builder.emitOpBinaryRegRegAmcMem(result, left, base, index, 8, 32,
                                             bits == MicroOpBits::B128 ? MicroOp::VecAddF64 : MicroOp::FloatAdd, bits);
            builder.emitLoadMemReg(base, 32, replacement, bits);
            builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
            builder.emitRet();
            X64Encoder encoder(ctx);
            if (optimize)
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder, base));
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
            if (!optimize)
                reference = values;
            else if (values != reference)
                return Result::Error;
        }
    }
    for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        constexpr MicroReg       accumulator = MicroReg::intReg(0);
        constexpr MicroReg       nextValue   = MicroReg::intReg(9);
        std::array<uint64_t, 10> reference{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 10> values = {0xFEDCBA987654FFFFull, 0x123456789ABCDEF0ull};
            MicroBuilder             builder(ctx);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegMem(accumulator, base, 0, MicroOpBits::B64);
            builder.emitLoadRegMem(nextValue, base, 8, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 32, accumulator, MicroOpBits::B64);
            builder.emitOpBinaryRegAmcMem(accumulator, base, index, 1, 32, MicroOp::Xor, bits);
            builder.emitLoadMemReg(base, 32, nextValue, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 48, accumulator, MicroOpBits::B64);
            builder.emitRet();
            X64Encoder encoder(ctx);
            if (optimize)
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder, base));
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
            if (!optimize)
                reference = values;
            else if (values != reference)
                return Result::Error;
        }
    }
    for (const auto opcode : {MicroInstrOpcode::CmpAmcReg, MicroInstrOpcode::CmpRegAmc, MicroInstrOpcode::CmpAmcImm})
    {
        constexpr MicroReg       compared  = MicroReg::intReg(9);
        constexpr MicroReg       nextValue = MicroReg::intReg(11);
        constexpr MicroReg       flags     = MicroReg::intReg(10);
        std::array<uint64_t, 10> reference{};
        for (const bool optimize : {false, true})
        {
            std::array<uint64_t, 10> values = {opcode == MicroInstrOpcode::CmpRegAmc ? 0x3FF0000000000000ull : 7ull, 11};
            MicroBuilder             builder(ctx);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(flags, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegMem(compared, base, 0, MicroOpBits::B64);
            builder.emitLoadRegMem(nextValue, base, 8, MicroOpBits::B64);
            if (opcode == MicroInstrOpcode::CmpRegAmc)
                builder.emitLoadRegMem(left, base, 0, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 32, compared, MicroOpBits::B64);
            builder.emitCmpRegReg(compared, compared, MicroOpBits::B64);
            const auto                       placeholder = builder.instructions().lastInstructionRef();
            std::array<MicroInstrOperand, 7> compare{};
            if (opcode == MicroInstrOpcode::CmpAmcImm)
            {
                compare[0].reg      = base;
                compare[1].reg      = index;
                compare[2].opBits   = MicroOpBits::B64;
                compare[3].opBits   = MicroOpBits::B64;
                compare[4].valueU64 = 1;
                compare[5].valueU64 = 32;
                compare[6].setImmediateValue(ApInt(7, 64));
            }
            else
            {
                compare[0].reg      = opcode == MicroInstrOpcode::CmpRegAmc ? left : base;
                compare[1].reg      = opcode == MicroInstrOpcode::CmpRegAmc ? base : index;
                compare[2].reg      = opcode == MicroInstrOpcode::CmpRegAmc ? index : compared;
                compare[3].opBits   = MicroOpBits::B64;
                compare[4].opBits   = MicroOpBits::B64;
                compare[5].valueU64 = 1;
                compare[6].valueU64 = 32;
            }
            builder.instructions().insertDerivedBefore(builder.operands(), placeholder, opcode, compare);
            builder.instructions().erase(placeholder);
            builder.emitLoadMemReg(base, 32, nextValue, MicroOpBits::B64);
            builder.emitSetCondReg(flags, MicroCond::Equal);
            builder.emitLoadMemReg(base, 48, flags, MicroOpBits::B64);
            builder.emitRet();
            X64Encoder encoder(ctx);
            if (optimize)
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder, base));
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
            if (!optimize)
                reference = values;
            else if (values != reference)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_ZeroExtendedBitwiseMemoryPreservesHighBitsAndFlags)
{
    const auto         base        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg accumulator = MicroReg::intReg(0);
    constexpr MicroReg index       = MicroReg::intReg(8);
    constexpr MicroReg loaded      = MicroReg::intReg(9);
    constexpr MicroReg flags       = MicroReg::intReg(10);
    for (const auto loadBits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const auto sourceBits : {MicroOpBits::B8, MicroOpBits::B16})
            for (const auto resultBits : {MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
                for (const auto op : {MicroOp::Xor, MicroOp::Or, MicroOp::And})
                    for (const bool indexed : {false, true})
                        for (uint32_t mode = 0; mode < 4; ++mode)
                            for (const uint64_t value : {0ull, 0xFFull, 0xFFFFull})
                            {
                                std::array<uint64_t, 10> reference{};
                                for (const bool optimize : {false, true})
                                {
                                    std::array<uint64_t, 10> values = {0xFEDCBA987654FF00ull, 0, value};
                                    MicroBuilder             builder(ctx);
                                    builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
                                    builder.emitLoadRegImm(flags, ApInt(0, 64), MicroOpBits::B64);
                                    builder.emitLoadRegMem(accumulator, base, 0, MicroOpBits::B64);
                                    if (indexed)
                                    {
                                        builder.emitLoadAmcRegMem(loaded, loadBits, base, index, 8, 16, MicroOpBits::B64);
                                        auto* load                              = builder.instructions().ptr(builder.instructions().lastInstructionRef());
                                        load->op                                = mode == 3 ? MicroInstrOpcode::LoadSignedExtAmcRegMem : MicroInstrOpcode::LoadZeroExtAmcRegMem;
                                        load->ops(builder.operands())[4].opBits = sourceBits;
                                    }
                                    else if (mode == 3)
                                        builder.emitLoadSignedExtendRegMem(loaded, base, 16, loadBits, sourceBits);
                                    else
                                        builder.emitLoadZeroExtendRegMem(loaded, base, 16, loadBits, sourceBits);
                                    builder.emitOpBinaryRegReg(accumulator, loaded, op, resultBits);
                                    if (mode != 1)
                                        builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
                                    builder.emitSetCondReg(flags, MicroCond::Equal);
                                    builder.emitLoadMemReg(base, 32, accumulator, MicroOpBits::B64);
                                    builder.emitLoadMemReg(base, 40, flags, MicroOpBits::B64);
                                    if (mode == 2)
                                        builder.emitLoadMemReg(base, 48, loaded, MicroOpBits::B64);
                                    builder.emitRet();
                                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                                    if (!optimize)
                                        reference = values;
                                    else
                                    {
                                        const uint32_t folded = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegAmcMem) +
                                                                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem);
                                        const bool fold = mode == 0 && resultBits != MicroOpBits::B32 && op != MicroOp::And;
                                        if (values != reference || folded != (fold ? 1u : 0u))
                                            return Result::Error;
                                    }
                                }
                            }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedFloatMemoryResultCopyPreservesLanes)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg source = MicroReg::floatReg(2);
    constexpr MicroReg result = MicroReg::floatReg(3);
    constexpr MicroReg index  = MicroReg::intReg(8);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const bool liveSource : {false, true})
        {
            std::array<uint64_t, 12> reference{};
            for (const bool optimize : {false, true})
            {
                const uint64_t           first  = bits == MicroOpBits::B64 ? 0x3FF8000000000000ull : 0x3FC00000ull;
                const uint64_t           second = bits == MicroOpBits::B64 ? 0x4008000000000000ull : 0x40400000ull;
                std::array<uint64_t, 12> values = {first | (bits == MicroOpBits::B32 ? 0xAABBCCDD00000000ull : 0),
                                                   0x0123456789ABCDEFull, UINT64_MAX, second};
                MicroBuilder             builder(ctx);
                builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
                builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                builder.emitOpBinaryRegRegAmcMem(source, left, base, index, 8, 24, MicroOp::FloatMultiply, bits);
                builder.emitLoadRegReg(result, source, MicroOpBits::B128);
                builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
                if (liveSource)
                    builder.emitLoadMemReg(base, 64, source, MicroOpBits::B128);
                builder.emitClearReg(source, MicroOpBits::B128);
                builder.emitRet();
                SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                if (!optimize)
                    reference = values;
                else if (values != reference || hasLoadRegReg(builder, result, source) != liveSource ||
                         Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegAmcMem) != 1)
                    return Result::Error;
            }
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DestructiveScalarMemoryRequiresDeadUpperLanesAndNoNaN)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg other  = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg index  = MicroReg::intReg(8);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const auto op : {MicroOp::FloatAdd, MicroOp::FloatSubtract, MicroOp::FloatMultiply, MicroOp::FloatDivide, MicroOp::FloatMin, MicroOp::FloatMax})
            for (const bool noNaN : {false, true})
                for (const bool liveUpper : {false, true})
                    for (const bool indexed : {false, true})
                    {
                        std::array<uint64_t, 12> reference{};
                        for (const bool optimize : {false, true})
                        {
                            const uint64_t           first  = bits == MicroOpBits::B64 ? 0x4010000000000000ull : 0x40800000ull;
                            const uint64_t           second = bits == MicroOpBits::B64 ? 0x8000000000000000ull : 0x80000000ull;
                            std::array<uint64_t, 12> values = {first | (bits == MicroOpBits::B32 ? 0xAABBCCDD00000000ull : 0),
                                                               0x0123456789ABCDEFull, UINT64_MAX, second};
                            MicroBuilder             builder(ctx);
                            auto                     cfg = builder.backendBuildCfg();
                            cfg.math.noNaN               = noNaN;
                            builder.setBackendBuildCfg(cfg);
                            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
                            builder.emitLoadRegMem(other, base, 0, MicroOpBits::B128);
                            if (indexed)
                                builder.emitLoadAmcRegMem(loaded, bits, base, index, 8, 24, MicroOpBits::B64);
                            else
                                builder.emitLoadRegMem(loaded, base, 24, bits);
                            builder.emitOpBinaryRegReg(loaded, other, op, bits);
                            builder.emitLoadMemReg(base, 48, loaded, liveUpper ? MicroOpBits::B128 : bits);
                            builder.emitLoadMemReg(base, 64, other, MicroOpBits::B128);
                            builder.emitClearReg(loaded, MicroOpBits::B128);
                            builder.emitRet();
                            SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                            if (!optimize)
                                reference = values;
                            else
                            {
                                const uint32_t folded = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegAmcMem) +
                                                        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem);
                                const bool fold = noNaN && !liveUpper && (op == MicroOp::FloatAdd || op == MicroOp::FloatMultiply);
                                if (values != reference || folded != (fold ? 1u : 0u))
                                    return Result::Error;
                            }
                        }
                    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_DestructivePackedIntegerMemoryPreservesLanesAndOrder)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg index  = MicroReg::intReg(8);
    for (const auto op : {MicroOp::VecAdd8, MicroOp::VecAdd16, MicroOp::VecAdd32, MicroOp::VecAdd64,
                          MicroOp::VecSub8, MicroOp::VecSub16, MicroOp::VecSub32, MicroOp::VecSub64,
                          MicroOp::VecAnd, MicroOp::VecOr, MicroOp::VecXor})
        for (const bool indexed : {false, true})
            for (uint32_t barrier = 0; barrier < 4; ++barrier)
            {
                std::array<uint64_t, 12> reference{};
                for (const bool optimize : {false, true})
                {
                    std::array<uint64_t, 12> values = {0x80000000FFFFFFFFull, 0x7FFFFFFF01234567ull, UINT64_MAX,
                                                       0xFFFFFFFF00000001ull, 0x7654321080000000ull};
                    MicroBuilder             builder(ctx);
                    builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
                    builder.emitLoadRegMem(left, base, 0, MicroOpBits::B128);
                    if (indexed)
                        builder.emitLoadAmcRegMem(loaded, MicroOpBits::B128, base, index, 8, 24, MicroOpBits::B64);
                    else
                        builder.emitLoadVecRegMem(loaded, base, 24, MicroOpBits::B128);
                    if (barrier == 1)
                        builder.emitLoadMemReg(base, 24, left, MicroOpBits::B128);
                    if (barrier == 2)
                        builder.emitLoadMemReg(base, 80, loaded, MicroOpBits::B128);
                    if (barrier == 3)
                        builder.emitLoadVolatileRegMem(index, base, 16, MicroOpBits::B64);
                    builder.emitOpBinaryRegReg(loaded, left, op, MicroOpBits::B128);
                    builder.emitLoadMemReg(base, 48, loaded, MicroOpBits::B128);
                    builder.emitLoadMemReg(base, 64, left, MicroOpBits::B128);
                    builder.emitRet();
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                    if (!optimize)
                        reference = values;
                    else
                    {
                        const uint32_t folded = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegAmcMem) +
                                                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem);
                        if (values != reference || folded != (barrier == 0 && !isPackedIntegerSubtractMicroOp(op) ? 1u : 0u))
                            return Result::Error;
                    }
                }
            }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_PackedIntegerMemoryKeepsBarriers)
{
    constexpr MicroReg base   = MicroReg::intReg(0);
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (uint32_t mode = 0; mode < 5; ++mode)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(loaded, base, 24, mode == 1 ? MicroOpBits::B64 : MicroOpBits::B128);
        if (mode == 2)
            builder.emitLoadMemReg(base, 24, left, MicroOpBits::B128);
        if (mode == 4)
            builder.emitOpBinaryRegImm(base, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(result, left, loaded, MicroOp::VecSub32, MicroOpBits::B128);
        if (mode == 3)
            builder.emitLoadMemReg(base, 64, loaded, MicroOpBits::B128);
        builder.emitClearReg(loaded, MicroOpBits::B128);
        builder.emitLoadMemReg(base, 48, result, MicroOpBits::B128);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem) != (mode == 0 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_IndexedScalarMemoryKeepsStackPointerIndex)
{
    const auto         base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    const auto         stack  = CallConv::get(CallConvKind::C).stackPointer;
    constexpr MicroReg offset = MicroReg::intReg(8);
    constexpr MicroReg left   = MicroReg::floatReg(1);
    constexpr MicroReg loaded = MicroReg::floatReg(2);
    constexpr MicroReg result = MicroReg::floatReg(3);
    for (const bool optimize : {false, true})
    {
        std::array<uint64_t, 8> values = {0x3FF8000000000000ull, 0, 0x4002000000000000ull};
        MicroBuilder            builder(ctx);
        builder.emitLoadRegReg(offset, base, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(offset, stack, MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(loaded, MicroOpBits::B64, offset, stack, 1, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(result, left, loaded, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 24, result, MicroOpBits::B64);
        builder.emitClearReg(loaded, MicroOpBits::B128);
        builder.emitRet();
        SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
        if (values[3] != 0x400E000000000000ull ||
            (optimize && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegAmcMem) != 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_FloatMemoryCrossesOnlyDisjointOrdinaryStores)
{
    const auto         base      = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg otherBase = MicroReg::intReg(8);
    constexpr MicroReg value     = MicroReg::intReg(9);
    constexpr MicroReg left      = MicroReg::floatReg(1);
    constexpr MicroReg loaded    = MicroReg::floatReg(2);
    enum class Case
    {
        Direct,
        RegisterStore,
        ImmediateStore,
        VectorStore,
        AdjacentAfter,
        AdjacentBefore,
        PartialOverlap,
        AliasedBase,
        AtomicLoad,
        AtomicStore,
        AtomicExchange,
        ChangedBase,
        LiveCarrier,
        NegativeOffsets,
        CarrierStore
    };
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64, MicroOpBits::B128})
        for (const bool aliasesCarrier : {false, true})
            for (const auto test : {Case::Direct, Case::RegisterStore, Case::ImmediateStore, Case::VectorStore,
                                    Case::AdjacentAfter, Case::AdjacentBefore, Case::PartialOverlap, Case::AliasedBase,
                                    Case::AtomicLoad, Case::AtomicStore, Case::AtomicExchange, Case::ChangedBase,
                                    Case::LiveCarrier, Case::NegativeOffsets, Case::CarrierStore})
            {
                if (aliasesCarrier && bits != MicroOpBits::B128)
                    continue;
                std::array<uint64_t, 32> reference{};
                for (const bool optimize : {false, true})
                {
                    std::array<uint64_t, 32> values = {0x3FF800003FC00000ull, 0x4008000040400000ull, UINT64_MAX,
                                                       0x4002000040100000ull, 0x4010000040800000ull};
                    values[20]                      = 0x1234;
                    MicroBuilder   builder(ctx);
                    const MicroReg result = aliasesCarrier ? loaded : MicroReg::floatReg(3);
                    builder.emitLoadRegMem(value, base, 160, MicroOpBits::B64);
                    builder.emitLoadAddressRegMem(otherBase, base, test == Case::NegativeOffsets ? 64 : 16, MicroOpBits::B64);
                    builder.emitLoadRegMem(left, base, 0, bits);
                    builder.emitLoadRegMem(loaded, test == Case::NegativeOffsets ? otherBase : base,
                                           test == Case::NegativeOffsets ? uint64_t(-40) : 24, bits);
                    switch (test)
                    {
                        case Case::Direct:
                            break;
                        case Case::RegisterStore:
                        case Case::LiveCarrier:
                            builder.emitLoadMemReg(base, 48, value, MicroOpBits::B64);
                            break;
                        case Case::ImmediateStore:
                            builder.emitLoadMemImm(base, 48, ApInt(0x1234, 64), MicroOpBits::B64);
                            break;
                        case Case::VectorStore:
                            builder.emitStoreVecMemReg(base, 48, left, MicroOpBits::B128);
                            break;
                        case Case::AdjacentAfter:
                            builder.emitLoadMemReg(base, 24 + getNumBytes(bits), value, MicroOpBits::B64);
                            break;
                        case Case::AdjacentBefore:
                            builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
                            break;
                        case Case::PartialOverlap:
                            builder.emitLoadMemImm(base, 24 + getNumBytes(bits) - 1, ApInt(0x5A, 8), MicroOpBits::B8);
                            break;
                        case Case::AliasedBase:
                            builder.emitLoadMemReg(otherBase, 8, value, MicroOpBits::B64);
                            break;
                        case Case::AtomicLoad:
                            builder.emitLoadVolatileRegMem(value, base, 48, MicroOpBits::B64);
                            break;
                        case Case::AtomicStore:
                            builder.emitStoreVolatileMemReg(base, 48, value, MicroOpBits::B64);
                            break;
                        case Case::AtomicExchange:
                            builder.emitOpBinaryMemReg(base, 48, value, MicroOp::Exchange, MicroOpBits::B64);
                            break;
                        case Case::ChangedBase:
                            builder.emitOpBinaryRegImm(base, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
                            break;
                        case Case::NegativeOffsets:
                            builder.emitLoadMemReg(otherBase, uint64_t(-16), value, MicroOpBits::B64);
                            break;
                        case Case::CarrierStore:
                            builder.emitLoadMemReg(base, 48, loaded, bits);
                            break;
                    }
                    builder.emitOpBinaryRegRegReg(result, left, loaded, bits == MicroOpBits::B128 ? MicroOp::VecAddF64 : MicroOp::FloatAdd, bits);
                    builder.emitLoadMemReg(base, 80, result, bits);
                    builder.emitLoadMemReg(base, 96, left, MicroOpBits::B128);
                    if (test == Case::LiveCarrier)
                        builder.emitLoadMemReg(base, 112, loaded, bits);
                    builder.emitClearReg(loaded, MicroOpBits::B128);
                    builder.emitRet();
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), optimize));
                    if (!optimize)
                        reference = values;
                    else
                    {
                        const bool fold = test <= Case::AdjacentBefore || test == Case::NegativeOffsets || (test == Case::LiveCarrier && aliasesCarrier);
                        if (values != reference || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem) != (fold ? 1u : 0u))
                            return Result::Error;
                    }
                }
            }
    return Result::Continue;
}
SWC_TEST_END()

// Some incoming edges preserve a spill's value, while other explicit and
// fallthrough edges need its reload. The join establishes equality on every trip.
SWC_TEST_BEGIN(PostRAPeephole_PartitionsDelayedSpillReloadEdges)
{
    const MicroReg     base    = CallConv::get(CallConvKind::C).intArgRegs[0];
    const MicroReg     sp      = CallConv::get(CallConvKind::C).stackPointer;
    constexpr MicroReg flag    = MicroReg::intReg(8);
    constexpr MicroReg counter = MicroReg::intReg(9);
    constexpr MicroReg sum     = MicroReg::intReg(10);
    constexpr MicroReg value   = MicroReg::intReg(11);
    constexpr MicroReg zero    = MicroReg::intReg(3);
    for (uint32_t variant = 0; variant < 11; ++variant)
    {
        for (const uint64_t selected : {0ull, 1ull, 2ull, 3ull})
        {
            for (const uint64_t payload : {0ull, 0x8000000000000000ull, 0x7FF0000000000001ull, 0xFFFFFFFFFFFFFFFFull})
            {
                std::array<uint64_t, 4> reference{};
                for (const bool optimize : {false, true})
                {
                    MicroBuilder   builder(ctx);
                    const auto     loop        = builder.createLabel();
                    const auto     join        = builder.createLabel();
                    const auto     exit        = builder.createLabel();
                    const auto     afterReload = builder.createLabel();
                    const uint64_t slot        = variant == 8 ? 24 : 8;
                    builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Subtract, MicroOpBits::B64);
                    builder.emitClearReg(zero, MicroOpBits::B64);
                    for (const uint64_t offset : {0ull, 8ull, 16ull, 24ull})
                        builder.emitLoadMemReg(sp, offset, zero, MicroOpBits::B64);
                    builder.emitLoadRegMem(flag, base, 0, MicroOpBits::B64);
                    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
                    builder.emitClearReg(counter, MicroOpBits::B64);
                    builder.emitClearReg(sum, MicroOpBits::B64);
                    if (variant == 6)
                    {
                        builder.emitCmpRegImm(flag, ApInt(3, 64), MicroOpBits::B64);
                        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
                    }
                    builder.emitLoadMemReg(sp, slot, value, MicroOpBits::B64);
                    if (variant == 9)
                        builder.emitLoadRegImm(value, ApInt(99, 64), MicroOpBits::B64);
                    builder.placeLabel(loop);
                    if (variant == 3 || variant == 5)
                        builder.emitLoadMemReg(sp, variant == 3 ? slot : 16, zero, MicroOpBits::B64);
                    if (variant == 4)
                        builder.emitLoadRegImm(value, ApInt(7, 8), MicroOpBits::B8);
                    if (variant == 7)
                        builder.emitLoadMemReg(base, 24, zero, MicroOpBits::B64);
                    builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
                    builder.emitLoadRegImm(value, ApInt(99, 64), MicroOpBits::B64);
                    builder.emitCmpRegImm(flag, ApInt(1, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
                    if (variant == 10)
                    {
                        builder.emitCmpRegImm(flag, ApInt(2, 64), MicroOpBits::B64);
                        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, afterReload);
                    }
                    else
                    {
                        builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
                        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, exit);
                    }
                    builder.placeLabel(join);
                    MicroReg prefix = counter;
                    if (variant == 1)
                        prefix = value;
                    if (variant == 10)
                        prefix = zero;
                    if (variant == 2)
                        builder.emitOpBinaryRegImm(sp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
                    else
                        builder.emitOpUnaryReg(prefix, MicroOp::Add, MicroOpBits::B64);
                    builder.emitLoadRegMem(value, sp, slot, MicroOpBits::B64);
                    const MicroInstrRef reload = builder.instructions().lastInstructionRef();
                    if (variant == 10)
                    {
                        builder.placeLabel(afterReload);
                        builder.emitClearReg(flag, MicroOpBits::B64);
                        builder.emitOpUnaryReg(counter, MicroOp::Add, MicroOpBits::B64);
                    }
                    if (variant == 2)
                        builder.emitOpBinaryRegImm(sp, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
                    if (variant == 1 || variant == 2)
                        builder.emitOpUnaryReg(counter, MicroOp::Add, MicroOpBits::B64);
                    builder.emitOpBinaryRegReg(sum, value, MicroOp::Add, MicroOpBits::B64);
                    builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
                    builder.placeLabel(exit);
                    builder.emitLoadMemReg(base, 16, sum, MicroOpBits::B64);
                    builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Add, MicroOpBits::B64);
                    builder.emitRet();
                    X64Encoder encoder(ctx);
                    if (optimize)
                    {
                        SWC_RESULT(runPostRaPeepholePass(builder, &encoder, MicroReg::invalid(), nullptr, 8, 16));
                        const bool moved = builder.instructions().ptr(reload) == nullptr;
                        // Negative cases compare executed results: independent
                        // dead-definition/slot forwarding may also erase their reload.
                        if ((variant == 0 || variant == 5 || variant == 6) && !moved)
                        {
                            Logger::print(ctx, std::format("spill edge shape variant={} moved={}\n", variant, moved));
                            return Result::Error;
                        }
                    }
                    std::array<uint64_t, 4> values = {selected, payload, 0, 0x123456789ABCDEF0ull};
                    SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
                    if (!optimize)
                        reference = values;
                    else if (values != reference)
                    {
                        Logger::print(ctx, std::format("spill edge value variant={} selected={} payload={}\n", variant, selected, payload));
                        return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // The pipeline repeats the pass until nothing changes. A copy claimed by
    // another rewrite in one sweep is only reconsidered in the next.
    Result runPostRaPeepholeSweeps(TaskContext& ctx, MicroBuilder& builder)
    {
        X64Encoder encoder(ctx);
        for (uint32_t sweep = 0; sweep < 4; ++sweep)
            SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        return Result::Continue;
    }

    bool hasNarrowCopy(const MicroBuilder& builder, MicroReg dst)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(operands);
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == dst &&
                (ops[2].opBits == MicroOpBits::B8 || ops[2].opBits == MicroOpBits::B16))
                return true;
        }
        return false;
    }

    enum class NarrowCopyReader : uint8_t
    {
        NarrowStore,
        WideStore,
        WideStoreOnOneBranch,
        DwordAdd,
        Multiply,
        NarrowStoreThroughCopy,
        NarrowStoreInLoop,
    };
}

// A byte or word copy becomes a zero-extending move only when no reader sees
// the destination's bits above the copied width before a complete definition.
SWC_TEST_BEGIN(PostRAPeephole_NarrowCopyZeroExtendsOnlyUnobservedUpperBits)
{
    const MicroReg     base   = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg dst    = MicroReg::intReg(8);
    constexpr MicroReg src    = MicroReg::intReg(9);
    constexpr MicroReg select = MicroReg::intReg(10);
    constexpr MicroReg other  = MicroReg::intReg(11);
    for (const NarrowCopyReader reader : {NarrowCopyReader::NarrowStore, NarrowCopyReader::WideStore, NarrowCopyReader::WideStoreOnOneBranch,
                                          NarrowCopyReader::DwordAdd, NarrowCopyReader::Multiply, NarrowCopyReader::NarrowStoreThroughCopy,
                                          NarrowCopyReader::NarrowStoreInLoop})
    {
        for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16})
        {
            for (const uint64_t branch : {0ull, 1ull})
            {
                std::array<uint64_t, 4> reference{};
                for (const bool optimize : {false, true})
                {
                    MicroBuilder        builder(ctx);
                    const MicroLabelRef wide = builder.createLabel();
                    const MicroLabelRef done = builder.createLabel();
                    const MicroLabelRef loop = builder.createLabel();
                    builder.emitLoadRegImm(dst, ApInt(0x1122334455667788ull, 64), MicroOpBits::B64);
                    builder.emitLoadRegMem(src, base, 0, MicroOpBits::B64);
                    builder.emitLoadRegMem(select, base, 8, MicroOpBits::B64);
                    if (reader == NarrowCopyReader::NarrowStoreInLoop)
                    {
                        // The destination's byte reaches the next iteration only
                        // through the narrow store, as in a cellular automaton step.
                        builder.emitLoadRegImm(other, ApInt(3, 64), MicroOpBits::B64);
                        builder.placeLabel(loop);
                        builder.emitOpBinaryRegReg(src, select, MicroOp::Add, MicroOpBits::B64);
                    }
                    builder.emitLoadRegReg(dst, src, bits);
                    switch (reader)
                    {
                        case NarrowCopyReader::NarrowStore:
                            builder.emitLoadMemReg(base, 16, dst, bits);
                            builder.emitOpBinaryRegReg(dst, select, MicroOp::Add, bits);
                            builder.emitLoadMemReg(base, 24, dst, bits);
                            break;
                        case NarrowCopyReader::WideStore:
                            builder.emitLoadMemReg(base, 16, dst, MicroOpBits::B64);
                            break;
                        case NarrowCopyReader::WideStoreOnOneBranch:
                            builder.emitCmpRegImm(select, ApInt(0, 64), MicroOpBits::B64);
                            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, wide);
                            builder.emitLoadMemReg(base, 16, dst, bits);
                            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
                            builder.placeLabel(wide);
                            builder.emitLoadMemReg(base, 16, dst, MicroOpBits::B64);
                            builder.placeLabel(done);
                            break;
                        case NarrowCopyReader::DwordAdd:
                            builder.emitOpBinaryRegImm(dst, ApInt(1, 64), MicroOp::Add, MicroOpBits::B32);
                            builder.emitLoadMemReg(base, 16, dst, MicroOpBits::B64);
                            break;
                        case NarrowCopyReader::Multiply:
                            builder.emitLoadRegImm(other, ApInt(3, 64), MicroOpBits::B64);
                            builder.emitOpBinaryRegReg(other, dst, MicroOp::MultiplySigned, MicroOpBits::B64);
                            builder.emitLoadMemReg(base, 16, other, MicroOpBits::B64);
                            break;
                        case NarrowCopyReader::NarrowStoreThroughCopy:
                            builder.emitLoadRegReg(other, dst, MicroOpBits::B64);
                            builder.emitLoadMemReg(base, 16, other, bits);
                            builder.emitLoadMemReg(base, 24, select, MicroOpBits::B64);
                            break;
                        case NarrowCopyReader::NarrowStoreInLoop:
                            builder.emitLoadMemReg(base, 16, dst, bits);
                            builder.emitOpBinaryRegImm(other, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
                            builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loop);
                            break;
                    }
                    builder.emitRet();

                    std::array<uint64_t, 4> values = {0xF0E1D2C3B4A59687ull, branch, 0x5555555555555555ull, 0x5555555555555555ull};
                    if (optimize)
                        SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), false));
                    if (!optimize)
                    {
                        reference = values;
                        continue;
                    }
                    if (values != reference)
                        return Result::Error;

                    const bool observed = reader == NarrowCopyReader::WideStore || reader == NarrowCopyReader::WideStoreOnOneBranch ||
                                          reader == NarrowCopyReader::DwordAdd || reader == NarrowCopyReader::Multiply;
                    if (hasNarrowCopy(builder, dst) != observed)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// SETcc right before a branch on the same flags has a known byte on each
// edge. It becomes a constant move only when one edge never reads the
// register and the other reads no more than that byte.
SWC_TEST_BEGIN(PostRAPeephole_BranchedConditionBecomesConstantOnlyWhenOneEdgeIsDead)
{
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value = MicroReg::intReg(8);
    constexpr MicroReg input = MicroReg::intReg(9);
    for (uint32_t kind = 0; kind < 4; ++kind)
    {
        for (const bool invert : {false, true})
        {
            for (const uint64_t sample : {3ull, 5ull})
            {
                std::array<uint64_t, 3> reference{};
                for (const bool optimize : {false, true})
                {
                    MicroBuilder        builder(ctx);
                    const MicroLabelRef taken = builder.createLabel();
                    const MicroLabelRef done  = builder.createLabel();
                    builder.emitLoadRegImm(value, ApInt(0x1122334455667788ull, 64), MicroOpBits::B64);
                    builder.emitLoadRegMem(input, base, 0, MicroOpBits::B64);
                    builder.emitCmpRegImm(input, ApInt(3, 64), MicroOpBits::B64);
                    builder.emitSetCondReg(value, MicroCond::Equal);
                    builder.emitJumpToLabel(invert ? MicroCond::NotEqual : MicroCond::Equal, MicroOpBits::B32, taken);
                    // Fallthrough edge: kinds 0 and 1 redefine the register first.
                    if (kind == 0 || kind == 1)
                        builder.emitLoadRegImm(value, ApInt(0x99, 64), MicroOpBits::B64);
                    builder.emitLoadMemReg(base, 8, value, kind == 2 ? MicroOpBits::B64 : MicroOpBits::B8);
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
                    // Taken edge: kind 3 redefines the register first.
                    builder.placeLabel(taken);
                    if (kind == 3)
                        builder.emitLoadRegImm(value, ApInt(0x77, 64), MicroOpBits::B64);
                    builder.emitLoadMemReg(base, 16, value, kind == 1 ? MicroOpBits::B64 : MicroOpBits::B8);
                    builder.placeLabel(done);
                    builder.emitRet();

                    if (optimize)
                        SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));
                    std::array<uint64_t, 3> values = {sample, 0x5555555555555555ull, 0x5555555555555555ull};
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), false));
                    if (!optimize)
                    {
                        reference = values;
                        continue;
                    }
                    if (values != reference)
                        return Result::Error;

                    // Kinds 0 and 3 read only the byte on one edge and nothing on
                    // the other. Kind 1 reads the kept upper bits, kind 2 both edges.
                    const bool rewritten = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) == 0;
                    if (rewritten != (kind == 0 || kind == 3))
                        return Result::Error;
                    // The constant moves above the compare, which stays next to its jump.
                    if (rewritten && Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::CmpRegImm) + 1 !=
                                         Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::JumpCond))
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_JoinedByteIsBuiltInJoinRegister)
{
    // Life's cell update after the width rewrite: one arm leaves a constant
    // in `flag`, which its own compare reads, the other a `setne flag`, and
    // the join copies the byte into `value`.
    const MicroReg     base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg value = MicroReg::intReg(8);
    constexpr MicroReg flag  = MicroReg::intReg(9);
    for (uint32_t kind = 0; kind < 5; ++kind)
    {
        for (const uint64_t count : {2ull, 3ull, 5ull})
        {
            for (const uint64_t cell : {0ull, 7ull})
            {
                std::array<uint64_t, 4> reference{};
                for (const bool optimize : {false, true})
                {
                    MicroBuilder        builder(ctx);
                    const MicroLabelRef join  = builder.createLabel();
                    const MicroLabelRef store = builder.createLabel();
                    builder.emitLoadRegImm(value, ApInt(0x1122334455667788ull, 64), MicroOpBits::B64);
                    builder.emitLoadRegMem(flag, base, 0, MicroOpBits::B64);
                    builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B32);
                    builder.emitCmpRegImm(flag, ApInt(3, 8), MicroOpBits::B8);
                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, store);
                    builder.emitCmpRegImm(flag, ApInt(2, 8), MicroOpBits::B8);
                    // Kind 4 builds the constant with a byte that does not fit.
                    builder.emitLoadRegImm(flag, ApInt(kind == 4 ? 0x100 : 0, 64), MicroOpBits::B32);
                    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, join);
                    // Kind 3 reads `value` on the other edge of the guarded arm.
                    if (kind == 3)
                        builder.emitLoadMemReg(base, 24, value, MicroOpBits::B64);
                    // As in Life, the arm reloads the byte register before its compare.
                    builder.emitLoadRegMem(flag, base, 8, MicroOpBits::B64);
                    builder.emitCmpRegImm(flag, ApInt(0, 8), MicroOpBits::B8);
                    builder.emitSetCondReg(flag, MicroCond::NotEqual);
                    builder.placeLabel(join);
                    builder.emitLoadZeroExtendRegReg(value, flag, MicroOpBits::B32, MicroOpBits::B8);
                    builder.placeLabel(store);
                    // Kind 1 reads every bit of the joined value, kind 2 the byte register after the join.
                    builder.emitLoadMemReg(base, 16, value, kind == 1 ? MicroOpBits::B64 : MicroOpBits::B8);
                    if (kind == 2)
                        builder.emitLoadMemReg(base, 24, flag, MicroOpBits::B8);
                    builder.emitRet();

                    if (optimize)
                        SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));
                    std::array<uint64_t, 4> values = {count, cell, 0x5555555555555555ull, 0x5555555555555555ull};
                    SWC_RESULT(executeForwardingCase(ctx, builder, values.data(), false));
                    if (!optimize)
                    {
                        reference = values;
                        continue;
                    }
                    const bool renamed = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) == 0;
                    if (values != reference || renamed != (kind == 0))
                    {
                        Logger::print(ctx, std::format("joined byte kind={} count={} cell={} renamed={} same={}\n", kind, count, cell, renamed, values == reference));
                        return Result::Error;
                    }
                    if (!renamed)
                        continue;
                    // Each constant now sits above its compare, which stays next to its jump.
                    const MicroInstr* previous = nullptr;
                    for (const MicroInstr& inst : builder.instructions().view())
                    {
                        if (inst.op == MicroInstrOpcode::JumpCond && inst.ops(builder.operands())[0].cpuCond != MicroCond::Unconditional &&
                            (!previous || !MicroInstr::isCompareOrTest(previous->op)))
                            return Result::Error;
                        previous = &inst;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRAPeephole_MaterializedConditionPreservesCompareRelocation)
{
    MicroBuilder        builder(ctx);
    const MicroReg      base  = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg  value = MicroReg::intReg(8);
    const MicroLabelRef taken = builder.createLabel();
    const MicroLabelRef done  = builder.createLabel();
    builder.emitCmpMemImm(MicroReg::instructionPointer(), 0, ApInt(0, 32), MicroOpBits::B32);
    const auto compareRef = builder.instructions().lastInstructionRef();
    builder.addRelocation({
        .kind           = MicroRelocation::Kind::GlobalInitAddress,
        .form           = MicroRelocation::Form::Relative32,
        .instructionRef = compareRef,
        .targetAddress  = 0x1000,
    });
    builder.emitSetCondReg(value, MicroCond::Equal);
    const auto setRef = builder.instructions().lastInstructionRef();
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, taken);
    builder.emitLoadRegImm(value, ApInt(0x99, 64), MicroOpBits::B64);
    builder.emitLoadMemReg(base, 8, value, MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(taken);
    builder.emitLoadMemReg(base, 16, value, MicroOpBits::B8);
    builder.placeLabel(done);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    const MicroInstr* compare      = builder.instructions().ptr(compareRef);
    const MicroInstr* materialized = builder.instructions().ptr(setRef);
    if (!compare || compare->op != MicroInstrOpcode::CmpMemImm ||
        !compare->ops(builder.operands())[0].reg.isInstructionPointer() ||
        !materialized || materialized->op != MicroInstrOpcode::LoadRegImm ||
        materialized->ops(builder.operands())[2].valueU64 != 1 ||
        builder.codeRelocations().size() != 1 || builder.codeRelocations()[0].instructionRef != compareRef)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A return keeps every bit of the return register and of the registers the
// caller preserves, so a narrow copy into one of them stays a merge.
SWC_TEST_BEGIN(PostRAPeephole_NarrowCopyKeepsRegistersLiveAcrossReturn)
{
    const CallConv&       conv = CallConv::get(CallConvKind::Swag);
    SmallVector<MicroReg> kept;
    kept.push_back(conv.intReturn);
    for (const MicroReg reg : conv.intPersistentRegs)
        if (reg != conv.stackPointer && reg != conv.framePointer)
            kept.push_back(reg);

    for (const MicroReg dst : kept)
    {
        const MicroReg src = dst == MicroReg::intReg(9) ? MicroReg::intReg(10) : MicroReg::intReg(9);
        MicroBuilder   builder(ctx);
        builder.emitLoadRegReg(dst, src, MicroOpBits::B8);
        builder.emitRet();
        SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));
        if (!hasNarrowCopy(builder, dst))
            return Result::Error;
    }

    // A transient register is dead at the return: its upper bits are free.
    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(MicroReg::intReg(10), MicroReg::intReg(9), MicroOpBits::B8);
    builder.emitLoadRegReg(conv.intReturn, MicroReg::intReg(10), MicroOpBits::B8);
    builder.emitRet();
    SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));
    if (hasNarrowCopy(builder, MicroReg::intReg(10)) || !hasNarrowCopy(builder, conv.intReturn))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Two arms compare against one zero register. The second arm's clear rebuilds
// what both paths into it already left there, unless something wrote the
// register in between.
SWC_TEST_BEGIN(PostRAPeephole_ErasesClearOfKnownFloatZero)
{
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg zero  = MicroReg::floatReg(0);
        const MicroReg value = MicroReg::floatReg(1);
        const MicroReg base  = MicroReg::intReg(7);
        const auto     skip  = builder.createLabel();
        builder.emitClearReg(zero, MicroOpBits::B32);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B32);
        builder.emitCmpRegReg(value, zero, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, skip);
        if (variant == 1)
            builder.emitLoadRegMem(zero, base, 8, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 16, zero, MicroOpBits::B32);
        builder.placeLabel(skip);
        if (variant == 2)
            builder.emitLoadRegMem(zero, base, 8, MicroOpBits::B32);
        builder.emitClearReg(zero, MicroOpBits::B32);
        builder.emitLoadRegMem(value, base, 4, MicroOpBits::B32);
        builder.emitCmpRegReg(value, zero, MicroOpBits::B32);
        builder.emitSetCondReg(MicroReg::intReg(0), MicroCond::Above);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));
        const uint32_t clears = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg);
        if (clears != (variant == 0 ? 1u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An integer clear also writes the flags: a repeated one goes only where
// nothing reads them.
SWC_TEST_BEGIN(PostRAPeephole_ErasesClearOfKnownIntegerZeroOnlyWithDeadFlags)
{
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg zero = MicroReg::intReg(1);
        const MicroReg base = MicroReg::intReg(7);
        const auto     done = builder.createLabel();
        builder.emitClearReg(zero, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 0, zero, MicroOpBits::B64);
        builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
        builder.emitClearReg(zero, MicroOpBits::B64);
        if (variant == 1)
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
        builder.emitLoadMemReg(base, 8, zero, MicroOpBits::B64);
        builder.placeLabel(done);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != (variant == 0 ? 1u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop that rebuilds a float zero on every iteration, in a register nothing
// else in the loop writes or reads on entry, builds it once before the loop.
SWC_TEST_BEGIN(PostRAPeephole_HoistsLoopFloatZeroToEntryEdge)
{
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg zero  = MicroReg::floatReg(0);
        const MicroReg value = MicroReg::floatReg(1);
        const MicroReg base  = MicroReg::intReg(7);
        const MicroReg end   = MicroReg::intReg(8);
        const auto     loop  = builder.createLabel();
        const auto     skip  = builder.createLabel();
        builder.emitLoadRegImm(MicroReg::intReg(0), ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        if (variant == 1)
            builder.emitLoadMemReg(base, 8, zero, MicroOpBits::B32);
        if (variant == 3)
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
        builder.emitClearReg(zero, MicroOpBits::B32);
        builder.placeLabel(skip);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B32);
        if (variant == 4)
            builder.emitOpBinaryRegReg(value, zero, MicroOp::FloatAdd, MicroOpBits::B32);
        builder.emitCmpRegReg(value, zero, MicroOpBits::B32);
        if (variant == 2)
            builder.emitLoadRegMem(zero, base, 8, MicroOpBits::B32);
        builder.emitSetCondReg(MicroReg::intReg(1), MicroCond::Above);
        builder.emitOpBinaryRegReg(MicroReg::intReg(0), MicroReg::intReg(1), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(base, ApInt(4, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(base, end, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();

        SWC_RESULT(runPostRaPeepholeSweeps(ctx, builder));

        // Hoisted, the clear stands before the loop label.
        bool clearBeforeLoop = false;
        bool clearInLoop     = false;
        bool inLoop          = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::Label && !inLoop)
                inLoop = true;
            else if (inst.op == MicroInstrOpcode::ClearReg && inst.ops(builder.operands())[0].reg == zero)
                (inLoop ? clearInLoop : clearBeforeLoop) = true;
        }

        // A read of the register before its clear, a write of something else
        // into it, or a clear that some iterations skip keeps it in the loop.
        const bool hoisted = variant == 0 || variant == 4;
        if (clearBeforeLoop != hoisted || clearInLoop == hoisted)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `movzx a, a8; movzx b, b8; or a, b` computes the byte first, in `b`. That
// leaves `b` holding something else, which is fine when the next access to
// `b` is a SETcc rebuilding it and widening it in place: liveness counts the
// SETcc as a reader for the upper bits it keeps, but the widening discards
// them. A reader of the whole register in between keeps the wide form.
SWC_TEST_BEGIN(PostRAPeephole_NarrowsBooleanOrBeforeRebuiltByte)
{
    constexpr MicroReg lhs    = MicroReg::intReg(1);
    constexpr MicroReg rhs    = MicroReg::intReg(2);
    constexpr MicroReg base   = MicroReg::intReg(3);
    constexpr MicroReg first  = MicroReg::intReg(8);
    constexpr MicroReg second = MicroReg::intReg(9);
    enum class Next : uint8_t
    {
        Rebuilt,
        ReadBeforeSet,
        NotWidened,
    };

    for (const auto next : {Next::Rebuilt, Next::ReadBeforeSet, Next::NotWidened})
    {
        MicroBuilder builder(ctx);
        builder.emitCmpRegReg(lhs, rhs, MicroOpBits::B64);
        builder.emitSetCondReg(first, MicroCond::Below);
        builder.emitCmpRegReg(rhs, lhs, MicroOpBits::B64);
        builder.emitSetCondReg(second, MicroCond::Below);
        builder.emitLoadZeroExtendRegReg(first, first, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitLoadZeroExtendRegReg(second, second, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(first, second, MicroOp::Or, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 0, first, MicroOpBits::B64);
        if (next == Next::ReadBeforeSet)
            builder.emitLoadMemReg(base, 8, second, MicroOpBits::B64);
        builder.emitCmpRegReg(lhs, base, MicroOpBits::B64);
        builder.emitSetCondReg(second, MicroCond::Below);
        if (next != Next::NotWidened)
            builder.emitLoadZeroExtendRegReg(second, second, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitLoadMemReg(base, 16, second, MicroOpBits::B64);
        builder.emitRet();

        // The encoder tells the liveness that a SETcc keeps the upper bits.
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        const bool narrowed = hasBinaryRegRegDst(builder, second, MicroOp::Or, MicroOpBits::B8);
        if (narrowed != (next == Next::Rebuilt) || hasBinaryRegRegDst(builder, first, MicroOp::Or, MicroOpBits::B64) == narrowed)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The vectorizer interleaves up to four copies of a loop: their products, then the loads of
// their accumulators, then their sums. Every product still contracts with its own sum, in few
// sweeps, unless a factor or the product is written in between.
SWC_TEST_BEGIN(PostRAPeephole_InterleavedPackedProductsContract)
{
    constexpr uint32_t K_COPIES = 4;
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        const MicroReg           base   = MicroReg::intReg(1);
        const MicroReg           factor = MicroReg::floatReg(0);
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.math.fma   = variant != 1;
        config.math.noNaN = true;
        config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        builder.setBackendBuildCfg(config);
        builder.emitLoadVecRegMem(factor, base, 512, MicroOpBits::B256);
        for (uint32_t copy = 0; copy < K_COPIES; ++copy)
            builder.emitLoadVecRegMem(MicroReg::floatReg(1 + copy), base, copy * 32, MicroOpBits::B256);
        for (uint32_t copy = 0; copy < K_COPIES; ++copy)
            builder.emitOpBinaryRegRegReg(MicroReg::floatReg(1 + copy), factor, MicroReg::floatReg(1 + copy), MicroOp::VecMulF32, MicroOpBits::B256);
        if (variant == 2)
            builder.emitLoadVecRegMem(factor, base, 544, MicroOpBits::B256);
        for (uint32_t copy = 0; copy < K_COPIES; ++copy)
            builder.emitLoadVecRegMem(MicroReg::floatReg(6 + copy), base, 256 + copy * 32, MicroOpBits::B256);
        for (uint32_t copy = 0; copy < K_COPIES; ++copy)
            builder.emitOpBinaryRegRegReg(MicroReg::floatReg(1 + copy), MicroReg::floatReg(6 + copy), MicroReg::floatReg(1 + copy), MicroOp::VecAddF32, MicroOpBits::B256);
        for (uint32_t copy = 0; copy < K_COPIES; ++copy)
            builder.emitStoreVecMemReg(base, 256 + copy * 32, MicroReg::floatReg(1 + copy), MicroOpBits::B256);
        builder.emitRet();

        X64Encoder              encoder(ctx);
        MicroPostRaPeepholePass pass;
        MicroPassManager        passManager;
        passManager.addPostRaOptimPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        SWC_RESULT(builder.runPasses(passManager, &encoder, passContext));

        uint32_t fused = 0;
        for (const MicroInstr& inst : builder.instructions().view())
            fused += inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::OpTernaryRegRegMem ? 1 : 0;
        if (fused != (variant == 0 ? K_COPIES : 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A long run of contractions settles within a few sweeps, not one site per sweep. The
// products share their registers like the unrolled tail of an accumulation loop, so a site
// can fuse only once the demand of the registers after it is known, and the copies that begin
// each site only widen once nothing after them reads their upper lanes.
SWC_TEST_BEGIN(PostRAPeephole_ContractionRunSettlesWithinFewSweeps)
{
    // More contractible sites than the sweep cap: every one fuses, and the loop reaches its fixed
    // point on its own instead of stopping at the cap with the tail of the run left unfused.
    constexpr uint32_t K_SITES = 40;
    const MicroReg     base    = MicroReg::intReg(1);
    const MicroReg     first   = MicroReg::floatReg(1);
    const MicroReg     second  = MicroReg::floatReg(2);
    const MicroReg     product = MicroReg::floatReg(11);
    const MicroReg     value   = MicroReg::floatReg(5);

    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend config{};
    config.math.fma   = true;
    config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
    builder.setBackendBuildCfg(config);
    for (uint32_t site = 0; site < K_SITES; ++site)
    {
        builder.emitLoadRegReg(product, first, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(product, first, second, MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitLoadRegMem(value, base, site * 16, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(product, value, product, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitLoadMemReg(base, site * 16 + 8, product, MicroOpBits::B64);
    }
    builder.emitRet();

    X64Encoder encoder(ctx);

    MicroPostRaPeepholePass pass;
    MicroPassManager        passManager;
    passManager.addPostRaOptimPass(pass);
    MicroOptimizerFunctionStats profile;
    MicroPassContext            passContext;
    passContext.callConvKind   = CallConvKind::Swag;
    passContext.optimizerStats = &profile;
    SWC_RESULT(builder.runPasses(passManager, &encoder, passContext));

    uint32_t fused = 0;
    for (const MicroInstr& inst : builder.instructions().view())
        fused += inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::OpTernaryRegRegMem ? 1 : 0;
    if (fused != K_SITES)
        return Result::Error;
    const auto  it     = std::ranges::find(profile.budgets, "post-ra-sweeps", &MicroOptimizerBudgetStats::name);
    const auto* sweeps = it == profile.budgets.end() ? nullptr : &*it;
    if (!sweeps || sweeps->stopped || sweeps->peakWork > 8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A product that reads a memory operand is fused through a claim over the product, the load
// between and the sum, and the walk that makes it goes on over those instructions. Each site
// starts with a narrow copy that keeps the upper lane of the product register, so the site above
// fuses only once that copy is widened and no longer passes the demand for the upper lane up. The
// demand the walk has already computed must survive both its own claim and its own widening;
// otherwise every site waits for the one under it and a run of them settles one per sweep.
SWC_TEST_BEGIN(PostRAPeephole_MemoryProductRunSettlesWithinFewSweeps)
{
    constexpr uint32_t K_SITES     = 40;
    const MicroReg     base        = MicroReg::intReg(8);
    const MicroReg     factor      = MicroReg::floatReg(0);
    const MicroReg     product     = MicroReg::floatReg(2);
    const MicroReg     accumulator = MicroReg::floatReg(3);

    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend config{};
    config.math.fma   = true;
    config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
    builder.setBackendBuildCfg(config);
    for (uint32_t site = 0; site < K_SITES; ++site)
    {
        builder.emitLoadRegReg(product, factor, MicroOpBits::B64);
        builder.emitOpBinaryRegMem(product, base, site * 8, MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitLoadRegMem(accumulator, base, 1024 + site * 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(accumulator, product, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 1024 + site * 8, accumulator, MicroOpBits::B64);
    }
    builder.emitRet();

    X64Encoder encoder(ctx);

    MicroPostRaPeepholePass pass;
    MicroPassManager        passManager;
    passManager.addPostRaOptimPass(pass);
    MicroOptimizerFunctionStats profile;
    MicroPassContext            passContext;
    passContext.callConvKind   = CallConvKind::Swag;
    passContext.optimizerStats = &profile;
    SWC_RESULT(builder.runPasses(passManager, &encoder, passContext));

    uint32_t fused = 0;
    for (const MicroInstr& inst : builder.instructions().view())
        fused += inst.op == MicroInstrOpcode::OpTernaryRegRegMem ? 1 : 0;
    if (fused != K_SITES)
        return Result::Error;
    const auto  it     = std::ranges::find(profile.budgets, "post-ra-sweeps", &MicroOptimizerBudgetStats::name);
    const auto* sweeps = it == profile.budgets.end() ? nullptr : &*it;
    if (!sweeps || sweeps->stopped || sweeps->peakWork > 8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A reload that repeats the guard's own load goes with every other such reload in one run. The
// graph rewrites share one invocation: the sweep that finds the first reload also finds the last.
SWC_TEST_BEGIN(PostRAPeephole_GuardedReloadsGoInOneRun)
{
    constexpr uint32_t K_SITES = 40;
    const MicroReg     value   = MicroReg::intReg(2);
    const MicroReg     base    = MicroReg::intReg(1);

    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend config{};
    config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
    builder.setBackendBuildCfg(config);
    for (uint32_t site = 0; site < K_SITES; ++site)
    {
        const MicroLabelRef join = builder.createLabel();
        builder.emitLoadRegMem(value, base, 0xC98, MicroOpBits::B64);
        builder.emitCmpRegImm(value, ApInt(2, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, join);
        builder.emitLoadRegMem(value, base, 0xC98, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 0x100 + site * 8, value, MicroOpBits::B64);
        builder.placeLabel(join);
    }
    builder.emitRet();

    X64Encoder encoder(ctx);

    MicroPostRaPeepholePass pass;
    MicroPassManager        passManager;
    passManager.addPostRaOptimPass(pass);
    MicroOptimizerFunctionStats profile;
    MicroPassContext            passContext;
    passContext.callConvKind   = CallConvKind::Swag;
    passContext.optimizerStats = &profile;
    SWC_RESULT(builder.runPasses(passManager, &encoder, passContext));

    uint32_t loads = 0;
    for (const MicroInstr& inst : builder.instructions().view())
        loads += inst.op == MicroInstrOpcode::LoadRegMem ? 1 : 0;
    if (loads != K_SITES)
        return Result::Error;
    const auto  it     = std::ranges::find(profile.budgets, "post-ra-sweeps", &MicroOptimizerBudgetStats::name);
    const auto* sweeps = it == profile.budgets.end() ? nullptr : &*it;
    if (!sweeps || sweeps->stopped || sweeps->peakWork > 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Clears of a register that is already zero go in one run, however many there are.
SWC_TEST_BEGIN(PostRAPeephole_RedundantClearsGoInOneRun)
{
    constexpr uint32_t K_SITES = 40;
    const MicroReg     zero    = MicroReg::intReg(0);

    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend config{};
    config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
    builder.setBackendBuildCfg(config);
    for (uint32_t site = 0; site < K_SITES; ++site)
    {
        builder.emitClearReg(zero, MicroOpBits::B32);
        builder.emitLoadRegReg(MicroReg::intReg(8), zero, MicroOpBits::B32);
        builder.emitClearReg(zero, MicroOpBits::B8);
        builder.emitLoadRegReg(MicroReg::intReg(9), zero, MicroOpBits::B64);
    }
    builder.emitRet();

    X64Encoder              encoder(ctx);
    MicroPostRaPeepholePass pass;
    MicroPassManager        passManager;
    passManager.addPostRaOptimPass(pass);
    MicroPassContext passContext;
    passContext.callConvKind = CallConvKind::Swag;
    SWC_RESULT(builder.runPasses(passManager, &encoder, passContext));

    uint32_t clears = 0;
    for (const MicroInstr& inst : builder.instructions().view())
        clears += inst.op == MicroInstrOpcode::ClearReg ? 1 : 0;
    if (clears != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `x += a > b` widened from its byte, by a zero extension after the setcc or
// a clear before the comparison, is the carry of the swapped comparison:
// below and above-or-equal keep the order, above and below-or-equal swap it,
// and the inverse conditions go through sbb or adc of all ones. An equality
// is not a carry and keeps its setcc.
SWC_TEST_BEGIN(PostRAPeephole_WidenedCarryArithmetic_AddsTheCarry)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg rdx = MicroReg::intReg(2);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    for (const MicroCond cond : {MicroCond::Below, MicroCond::AboveOrEqual, MicroCond::Above, MicroCond::BelowOrEqual, MicroCond::Equal})
    {
        for (const MicroOp op : {MicroOp::Add, MicroOp::Subtract})
            for (const bool cleared : {false, true})
            {
                MicroBuilder builder(ctx);
                if (cleared)
                    builder.emitClearReg(r8, MicroOpBits::B32);
                builder.emitCmpRegReg(rcx, rdx, MicroOpBits::B64);
                builder.emitSetCondReg(r8, cond);
                if (!cleared)
                    builder.emitLoadZeroExtendRegReg(r8, r8, MicroOpBits::B32, MicroOpBits::B8);
                builder.emitOpBinaryRegReg(rax, r8, op, MicroOpBits::B32);
                builder.emitRet();
                X64Encoder encoder(ctx);
                // The pipeline sweeps this pass more than once: the first sweep may
                // move the widening of a below or above-or-equal byte to a clear,
                // which the second folds.
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

                const bool     carry   = cond != MicroCond::Equal;
                const bool     inverse = cond == MicroCond::AboveOrEqual || cond == MicroCond::BelowOrEqual;
                const bool     swap    = cond == MicroCond::Above || cond == MicroCond::BelowOrEqual;
                const auto     expect  = (op == MicroOp::Subtract) != inverse ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm;
                const uint32_t carries = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::AddCarryRegImm) +
                                         Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SubtractBorrowRegImm);
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != (carry ? 0u : 1u) || carries != (carry ? 1u : 0u))
                    return Result::Error;
                if (!carry)
                    continue;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0 ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 0)
                    return Result::Error;
                bool found = false;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (inst.op == MicroInstrOpcode::CmpRegReg && (ops[0].reg != (swap ? rdx : rcx) || ops[1].reg != (swap ? rcx : rdx)))
                        return Result::Error;
                    if (inst.op == expect)
                    {
                        if (ops[0].reg != rax || ops[2].valueU64 != (inverse ? 0xFFFFFFFFull : 0))
                            return Result::Error;
                        found = true;
                    }
                }
                if (!found)
                    return Result::Error;
            }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Whether an addition or a subtraction wrapped is the carry it left. The comparison
// goes when each reader has a condition on those flags, past a store and a reload of
// the operand; a condition the carry does not answer keeps it, and so does a store
// that may change the memory it reads again.
SWC_TEST_BEGIN(PostRAPeephole_CompareAfterWrap_ReadsTheCarry)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg rdx = MicroReg::intReg(2);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    constexpr auto     B64 = MicroOpBits::B64;
    struct Shape
    {
        MicroOp   op;
        MicroReg  left;
        MicroReg  right;
        MicroCond cond;
        MicroCond expected;
        bool      erased;
    };
    const Shape shapes[] = {
        {MicroOp::Add, rax, rdx, MicroCond::Below, MicroCond::Below, true},
        {MicroOp::Add, rax, rcx, MicroCond::AboveOrEqual, MicroCond::AboveOrEqual, true},
        {MicroOp::Add, rdx, rax, MicroCond::Above, MicroCond::Below, true},
        {MicroOp::Add, rcx, rax, MicroCond::BelowOrEqual, MicroCond::AboveOrEqual, true},
        {MicroOp::Add, rax, rdx, MicroCond::Above, MicroCond::Above, false},
        {MicroOp::Add, rcx, rdx, MicroCond::Below, MicroCond::Below, false},
        {MicroOp::Subtract, rcx, rdx, MicroCond::Less, MicroCond::Less, true},
        {MicroOp::Subtract, rdx, rcx, MicroCond::Less, MicroCond::Greater, true},
        {MicroOp::Subtract, rax, rcx, MicroCond::Above, MicroCond::Below, true},
        {MicroOp::Subtract, rax, rdx, MicroCond::Below, MicroCond::Below, false},
    };
    for (const Shape& shape : shapes)
    {
        MicroBuilder builder(ctx);
        // The store in between keeps the copy and the addition from becoming one LEA.
        builder.emitLoadRegReg(rax, rcx, B64);
        builder.emitLoadMemReg(r8, 16, rdx, B64);
        builder.emitOpBinaryRegReg(rax, rdx, shape.op, B64);
        builder.emitLoadMemReg(r8, 0, rax, B64);
        builder.emitCmpRegReg(shape.left, shape.right, B64);
        builder.emitSetCondReg(rcx, shape.cond);
        builder.emitLoadMemReg(r8, 8, rcx, MicroOpBits::B8);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != (shape.erased ? 0u : 1u))
            return Result::Error;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::SetCondReg && inst.ops(builder.operands())[1].cpuCond != shape.expected)
                return Result::Error;
        }
    }

    for (const bool stored : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegMem(rax, rdx, 0, MicroOp::Add, B64);
        if (stored)
            builder.emitLoadMemReg(r8, 0, rax, B64);
        builder.emitCmpMemReg(rdx, 0, rax, B64);
        builder.emitSetCondReg(rcx, MicroCond::Above);
        builder.emitLoadMemReg(r8, 8, rcx, MicroOpBits::B8);
        builder.emitRet();
        X64Encoder encoder(ctx);
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemReg) != (stored ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A borrow chain subtracts twice before it compares: the first SETcc moves up to the
// subtraction it asks about, and the second byte is added as a carry.
SWC_TEST_BEGIN(PostRAPeephole_BorrowChain_SetsNextToTheSubtraction)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg rdx = MicroReg::intReg(2);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    constexpr MicroReg r9  = MicroReg::intReg(9);
    constexpr MicroReg r10 = MicroReg::intReg(10);
    constexpr MicroReg r11 = MicroReg::intReg(11);
    constexpr auto     B64 = MicroOpBits::B64;
    MicroBuilder       builder(ctx);
    builder.emitLoadRegReg(r10, r9, B64);
    builder.emitOpBinaryRegReg(r10, rdx, MicroOp::Subtract, B64);
    builder.emitLoadRegReg(r11, r10, B64);
    builder.emitOpBinaryRegReg(r11, rcx, MicroOp::Subtract, B64);
    builder.emitCmpRegReg(r9, rdx, B64);
    builder.emitSetCondReg(r9, MicroCond::Below);
    builder.emitCmpRegReg(r10, rcx, B64);
    builder.emitSetCondReg(r10, MicroCond::Below);
    builder.emitLoadZeroExtendRegReg(rax, r9, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(r9, r10, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitOpBinaryRegReg(rax, r9, MicroOp::Add, B64);
    builder.emitLoadMemReg(r8, 0, r11, B64);
    builder.emitRet();
    X64Encoder encoder(ctx);
    for (uint32_t sweep = 0; sweep < 3; ++sweep)
        SWC_RESULT(runPostRaPeepholePass(builder, &encoder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::AddCarryRegImm) != 1)
        return Result::Error;
    MicroInstrOpcode previous = MicroInstrOpcode::Nop;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::SetCondReg && previous != MicroInstrOpcode::OpBinaryRegReg)
            return Result::Error;
        previous = inst.op;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `x = a > b ? x - 1 : x` selected from `lea t, [x - 1]` steps x by the carry
// of the swapped comparison, whichever of the step and the comparison comes
// first. A step of two is not a carry and keeps the select.
SWC_TEST_BEGIN(PostRAPeephole_CarrySelectOfStep_StepsByTheCarry)
{
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(1);
    constexpr MicroReg rdx = MicroReg::intReg(2);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    for (const MicroCond cond : {MicroCond::Below, MicroCond::AboveOrEqual, MicroCond::Above, MicroCond::BelowOrEqual})
        for (const int64_t delta : {int64_t{1}, int64_t{-1}, int64_t{2}})
            for (const bool stepFirst : {false, true})
            {
                MicroBuilder builder(ctx);
                if (stepFirst)
                    builder.emitLoadAddressRegMem(r8, rax, static_cast<uint64_t>(delta), MicroOpBits::B32);
                builder.emitCmpRegReg(rcx, rdx, MicroOpBits::B64);
                if (!stepFirst)
                    builder.emitLoadAddressRegMem(r8, rax, static_cast<uint64_t>(delta), MicroOpBits::B32);
                builder.emitLoadCondRegReg(rax, r8, cond, MicroOpBits::B32);
                builder.emitRet();
                X64Encoder encoder(ctx);
                SWC_RESULT(runPostRaPeepholePass(builder, &encoder));

                const bool folded   = delta != 2;
                const bool inverse  = cond == MicroCond::AboveOrEqual || cond == MicroCond::BelowOrEqual;
                const bool swap     = cond == MicroCond::Above || cond == MicroCond::BelowOrEqual;
                const auto expected = (delta < 0) != inverse ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != (folded ? 0u : 1u) ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != (folded ? 0u : 1u) ||
                    Backend::Unittest::countOpcode(builder, expected) != (folded ? 1u : 0u))
                    return Result::Error;
                if (!folded)
                    continue;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (inst.op == MicroInstrOpcode::CmpRegReg && (ops[0].reg != (swap ? rdx : rcx) || ops[1].reg != (swap ? rcx : rdx)))
                        return Result::Error;
                    if (inst.op == expected && (ops[0].reg != rax || ops[2].valueU64 != (inverse ? 0xFFFFFFFFull : 0)))
                        return Result::Error;
                }
            }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

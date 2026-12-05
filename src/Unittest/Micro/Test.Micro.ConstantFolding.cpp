#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/Passes/Pass.ConstantFolding.h"
#include "Backend/Micro/Passes/Pass.SsaValuePropagation.Internal.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

SWC_TEST_BEGIN(ConstantFolding_EmptyStreamIsUnchanged)
{
    MicroBuilder builder(ctx);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A partial constant must not define bits its write preserved from an
// unknown input. Dword writes, in contrast, define a zero upper half.
SWC_TEST_BEGIN(ConstantFolding_PartialDefinitionsKeepUnknownBits)
{
    constexpr MicroReg value  = MicroReg::virtualIntReg(1);
    constexpr MicroReg other  = MicroReg::virtualIntReg(2);
    constexpr MicroReg result = MicroReg::virtualIntReg(3);
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool clear : {false, true})
        {
            for (uint32_t consumer = 0; consumer < 6; ++consumer)
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegReg(value, MicroReg::intReg(0), MicroOpBits::B64);
                if (clear)
                    builder.emitClearReg(value, bits);
                else
                    builder.emitLoadRegImm(value, ApInt(7, getNumBits(bits)), bits);
                builder.emitLoadRegImm(other, ApInt(3, 64), MicroOpBits::B64);
                switch (consumer)
                {
                    case 0: builder.emitLoadRegReg(result, value, MicroOpBits::B64); break;
                    case 1: builder.emitOpBinaryRegImm(value, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64); break;
                    case 2: builder.emitOpBinaryRegReg(value, other, MicroOp::Add, MicroOpBits::B64); break;
                    case 3: builder.emitOpBinaryRegReg(other, value, MicroOp::Add, MicroOpBits::B64); break;
                    case 4: builder.emitLoadAddressRegMem(result, value, 3, MicroOpBits::B64); break;
                    case 5: builder.emitLoadZeroExtendRegReg(result, value, MicroOpBits::B64, MicroOpBits::B32); break;
                }
                const auto use      = builder.instructions().lastInstructionRef();
                const auto original = builder.instructions().ptr(use)->op;
                builder.emitRet();
                SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
                const auto* folded = builder.instructions().ptr(use);
                if (!folded || folded->op != (getNumBits(bits) >= 32 ? MicroInstrOpcode::LoadRegImm : original))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_PartialDefinitionsStillFoldNarrowReads)
{
    constexpr MicroReg value  = MicroReg::virtualIntReg(1);
    constexpr MicroReg result = MicroReg::virtualIntReg(2);
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(value, ApInt(7, getNumBits(bits)), bits);
        builder.emitOpBinaryRegImm(value, ApInt(3, getNumBits(bits)), MicroOp::Add, bits);
        builder.emitLoadZeroExtendRegReg(result, value, MicroOpBits::B64, bits);
        const auto extend = builder.instructions().lastInstructionRef();
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
        const auto* inst = builder.instructions().ptr(extend);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegImm || inst->ops(builder.operands())[2].valueU64 != 10)
            return Result::Error;
    }
    MicroBuilder builder(ctx);
    builder.emitLoadRegImm(value, ApInt(1, 8), MicroOpBits::B8);
    builder.emitLoadRegImm(result, ApInt(0x100, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(result, value, MicroOp::ShiftLeft, MicroOpBits::B64);
    const auto shift = builder.instructions().lastInstructionRef();
    builder.emitRet();
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
    const auto* inst = builder.instructions().ptr(shift);
    return inst && inst->op == MicroInstrOpcode::LoadRegImm && inst->ops(builder.operands())[2].valueU64 == 0x200 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_ScalarFloatCopyDoesNotDefineUpperBits)
{
    constexpr MicroReg input  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg value  = MicroReg::virtualFloatReg(2);
    constexpr MicroReg result = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegMem(value, MicroReg::intReg(2), 0, MicroOpBits::B128);
    builder.emitClearReg(input, MicroOpBits::B32);
    builder.emitLoadRegReg(value, input, MicroOpBits::B32);
    builder.emitLoadRegReg(result, value, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(result, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    const auto add = builder.instructions().lastInstructionRef();
    builder.emitRet();
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
    const auto* inst = builder.instructions().ptr(add);
    return inst && inst->op == MicroInstrOpcode::OpBinaryRegImm ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// load v1, 5; add v1, 3  ->  load v1, 8 (folded semantically)
SWC_TEST_BEGIN(ConstantFolding_FoldBinaryRegImm)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(5, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

    // The add is folded into a LoadRegImm. The original load is now dead
    // (removed by DCE later). We expect: load v1,5; load v1,8; ret.
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A shift count is taken modulo 32, or 64 at 64 bits, as the processor does:
// instruction combining drops a source "& 31" on that basis. A count of 0x484
// is a shift by 4, and folding it as a shift past the width gave zero.
SWC_TEST_BEGIN(ConstantFolding_ShiftCountIsMasked)
{
    struct Case
    {
        MicroOp     op;
        MicroOpBits bits;
        uint64_t    value;
        uint64_t    count;
        uint64_t    expected;
    };

    constexpr Case cases[] = {
        {MicroOp::ShiftRight, MicroOpBits::B32, 0x80000000, 0x484, 0x08000000},
        {MicroOp::ShiftLeft, MicroOpBits::B32, 57, 0x484, 912},
        {MicroOp::ShiftRight, MicroOpBits::B64, 0x8000000000000000, 0x484, 0x0800000000000000},
        {MicroOp::ShiftArithmeticRight, MicroOpBits::B64, 0xFFFFFFFFFFFFF000, 0xC0, 0xFFFFFFFFFFFFF000},
        {MicroOp::ShiftRight, MicroOpBits::B8, 0x80, 0x29, 0},
    };

    for (const Case& test : cases)
    {
        constexpr MicroReg value = MicroReg::virtualIntReg(1);
        constexpr MicroReg count = MicroReg::virtualIntReg(2);
        MicroBuilder       builder(ctx);

        builder.emitLoadRegImm(value, ApInt(test.value, 64), test.bits);
        builder.emitLoadRegImm(count, ApInt(test.count, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegReg(value, count, test.op, test.bits);
        const MicroInstrRef shift = builder.instructions().lastInstructionRef();
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

        const MicroInstr* inst = builder.instructions().ptr(shift);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegImm || inst->ops(builder.operands())[2].valueU64 != test.expected)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// load v1, 42; mov v2, v1  ->  load v1, 42; load v2, 42
SWC_TEST_BEGIN(ConstantFolding_FoldCopyFromKnown)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    constexpr MicroReg v2 = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(42, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(v2, v1, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// load v1, 5; add v1, 3; shl v1, 2  ->  three LoadRegImm (5, 8, 32)
SWC_TEST_BEGIN(ConstantFolding_ChainedFold)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(5, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(2, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

    // Each binary op is folded into a LoadRegImm. Dead loads removed by DCE later.
    // Result: load v1,5; load v1,8; load v1,32; ret.
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 3)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// clear v1; add v1, 7  ->  load v1, 7  (ClearReg tracked as v1=0)
SWC_TEST_BEGIN(ConstantFolding_FoldFromClearReg)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitClearReg(v1, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(7, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Fold through a phi-like merge when both incoming branch values are the same constant.
SWC_TEST_BEGIN(ConstantFolding_FoldAcrossJoinSameConstant)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    const MicroLabelRef labelThen = builder.createLabel();
    const MicroLabelRef labelJoin = builder.createLabel();

    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, labelThen);
    builder.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, labelJoin);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitOpBinaryRegImm(v1, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 3)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_BinaryRequiresKnownInputsAndDeadFlags)
{
    for (const bool regOperand : {false, true})
    {
        for (const bool known : {false, true})
        {
            for (const bool liveFlags : {false, true})
            {
                constexpr MicroReg lhs = MicroReg::virtualIntReg(1);
                constexpr MicroReg rhs = MicroReg::virtualIntReg(2);
                MicroBuilder       builder(ctx);
                if (known)
                    builder.emitLoadRegImm(lhs, ApInt(5, 64), MicroOpBits::B64);
                else
                    builder.emitLoadRegReg(lhs, MicroReg::intReg(1), MicroOpBits::B64);
                if (regOperand)
                {
                    builder.emitLoadRegImm(rhs, ApInt(3, 64), MicroOpBits::B64);
                    builder.emitOpBinaryRegReg(lhs, rhs, MicroOp::Add, MicroOpBits::B64);
                }
                else
                    builder.emitOpBinaryRegImm(lhs, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
                if (liveFlags)
                    builder.emitSetCondReg(MicroReg::virtualIntReg(3), MicroCond::Zero);
                builder.emitRet();

                SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
                const auto opcode = regOperand ? MicroInstrOpcode::OpBinaryRegReg : MicroInstrOpcode::OpBinaryRegImm;
                if (Backend::Unittest::countOpcode(builder, opcode) != (known && !liveFlags ? 0 : 1))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_RegImmResultsKeepWidthsFailuresAndFlags)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(1);
    for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool liveFlags : {false, true})
        {
            MicroBuilder builder(ctx);
            // A narrow operation must use its own width, even though the
            // incoming definition was loaded at full width.
            builder.emitLoadRegImm(value, ApInt(0x123, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegImm(value, ApInt(3, 64), MicroOp::Add, bits);
            const auto add = builder.instructions().lastInstructionRef();
            if (liveFlags)
                builder.emitSetCondReg(MicroReg::virtualIntReg(2), MicroCond::Zero);
            builder.emitOpBinaryRegImm(value, ApInt(2, 64), MicroOp::MultiplySigned, bits);
            const auto multiply = builder.instructions().lastInstructionRef();
            builder.emitOpBinaryRegImm(value, ApInt(0, 64), MicroOp::DivideUnsigned, bits);
            const auto divide = builder.instructions().lastInstructionRef();
            builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, bits);
            const auto unknown = builder.instructions().lastInstructionRef();
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
            const auto* addInst      = builder.instructions().ptr(add);
            const auto* multiplyInst = builder.instructions().ptr(multiply);
            const auto* divideInst   = builder.instructions().ptr(divide);
            const auto* unknownInst  = builder.instructions().ptr(unknown);
            if (!addInst || !multiplyInst || !divideInst || !unknownInst)
                return Result::Error;
            const auto*    addOps      = addInst->ops(builder.operands());
            const auto*    multiplyOps = multiplyInst->ops(builder.operands());
            const uint64_t sum         = bits == MicroOpBits::B8 ? 0x26 : 0x126;
            if (addOps[1].opBits != bits || multiplyOps[1].opBits != bits)
                return Result::Error;
            if (liveFlags)
            {
                if (addInst->op != MicroInstrOpcode::OpBinaryRegImm || addOps[2].microOp != MicroOp::Add || addOps[3].valueU64 != 3)
                    return Result::Error;
            }
            else if (addInst->op != MicroInstrOpcode::LoadRegImm || addOps[2].valueU64 != sum)
                return Result::Error;
            if (multiplyInst->op != MicroInstrOpcode::LoadRegImm || multiplyOps[2].valueU64 != sum * 2)
                return Result::Error;
            // Division by zero is not a known result, and neither is its user.
            if (divideInst->op != MicroInstrOpcode::OpBinaryRegImm || divideInst->ops(builder.operands())[2].microOp != MicroOp::DivideUnsigned)
                return Result::Error;
            if (unknownInst->op != MicroInstrOpcode::OpBinaryRegImm || unknownInst->ops(builder.operands())[2].microOp != MicroOp::Add)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_RegRegResultsKeepAliasesWidthsAndUnknownInputs)
{
    constexpr MicroReg lhs = MicroReg::virtualIntReg(1);
    constexpr MicroReg rhs = MicroReg::virtualIntReg(2);
    for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        enum class Mode
        {
            DistinctSource,
            AliasedSource,
            DivisionByZero,
            UnknownSource,
        };
        for (const auto mode : {Mode::DistinctSource, Mode::AliasedSource, Mode::DivisionByZero, Mode::UnknownSource})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegImm(lhs, ApInt(0x123, 64), MicroOpBits::B64);
            if (mode == Mode::UnknownSource)
                builder.emitLoadRegReg(rhs, MicroReg::intReg(1), MicroOpBits::B64);
            else if (mode != Mode::AliasedSource)
                builder.emitLoadRegImm(rhs, ApInt(mode == Mode::DivisionByZero ? 0 : 3, 64), MicroOpBits::B64);
            const auto source = mode == Mode::AliasedSource ? lhs : rhs;
            const auto op     = mode == Mode::DivisionByZero ? MicroOp::DivideUnsigned : MicroOp::Add;
            builder.emitOpBinaryRegReg(lhs, source, op, bits);
            const auto result = builder.instructions().lastInstructionRef();
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
            const auto* inst = builder.instructions().ptr(result);
            if (!inst)
                return Result::Error;
            const auto* ops = inst->ops(builder.operands());
            if (mode == Mode::DivisionByZero || mode == Mode::UnknownSource)
            {
                if (inst->op != MicroInstrOpcode::OpBinaryRegReg || ops[0].reg != lhs || ops[1].reg != source || ops[2].opBits != bits || ops[3].microOp != op)
                    return Result::Error;
                continue;
            }
            const uint64_t input    = bits == MicroOpBits::B8 ? 0x23 : 0x123;
            const uint64_t expected = mode == Mode::AliasedSource ? input * 2 : input + 3;
            if (inst->op != MicroInstrOpcode::LoadRegImm || ops[0].reg != lhs || ops[1].opBits != bits || ops[2].valueU64 != expected)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_ExtendResultsKeepSignWidthAndAliases)
{
    struct TestCase
    {
        MicroOpBits srcBits;
        MicroOpBits dstBits;
        uint64_t    input;
        uint64_t    signedResult;
        uint64_t    unsignedResult;
    };
    constexpr TestCase cases[] = {
        {MicroOpBits::B8, MicroOpBits::B32, 0x180, 0xFFFFFF80, 0x80},
        {MicroOpBits::B8, MicroOpBits::B64, 0x180, 0xFFFFFFFFFFFFFF80, 0x80},
        {MicroOpBits::B16, MicroOpBits::B32, 0x18001, 0xFFFF8001, 0x8001},
        {MicroOpBits::B16, MicroOpBits::B64, 0x18001, 0xFFFFFFFFFFFF8001, 0x8001},
        {MicroOpBits::B32, MicroOpBits::B64, 0x180000001, 0xFFFFFFFF80000001, 0x80000001},
        {MicroOpBits::B8, MicroOpBits::B64, 0x101, 1, 1},
    };
    enum class Mode
    {
        Distinct,
        Aliased,
        Unknown,
    };
    constexpr MicroReg source = MicroReg::virtualIntReg(1);
    for (const auto& test : cases)
    {
        for (const bool isSigned : {false, true})
        {
            for (const auto mode : {Mode::Distinct, Mode::Aliased, Mode::Unknown})
            {
                MicroBuilder builder(ctx);
                const auto   dst = mode == Mode::Aliased ? source : MicroReg::virtualIntReg(2);
                if (mode == Mode::Unknown)
                    builder.emitLoadRegReg(source, MicroReg::intReg(1), MicroOpBits::B64);
                else
                    builder.emitLoadRegImm(source, ApInt(test.input, 64), MicroOpBits::B64);
                builder.emitCmpRegImm(MicroReg::intReg(1), ApInt(0, 64), MicroOpBits::B64);
                if (isSigned)
                    builder.emitLoadSignedExtendRegReg(dst, source, test.dstBits, test.srcBits);
                else
                    builder.emitLoadZeroExtendRegReg(dst, source, test.dstBits, test.srcBits);
                const auto result = builder.instructions().lastInstructionRef();
                // Extensions preserve the compare's live flags, as does the
                // immediate load that replaces them.
                builder.emitSetCondReg(MicroReg::virtualIntReg(3), MicroCond::Zero);
                builder.emitRet();

                SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
                const auto* inst = builder.instructions().ptr(result);
                if (!inst)
                    return Result::Error;
                const auto* ops = inst->ops(builder.operands());
                if (mode == Mode::Unknown)
                {
                    const auto opcode = isSigned ? MicroInstrOpcode::LoadSignedExtRegReg : MicroInstrOpcode::LoadZeroExtRegReg;
                    if (inst->op != opcode || ops[0].reg != dst || ops[1].reg != source || ops[2].opBits != test.dstBits || ops[3].opBits != test.srcBits)
                        return Result::Error;
                }
                else if (inst->op != MicroInstrOpcode::LoadRegImm || ops[0].reg != dst || ops[1].opBits != test.dstBits || ops[2].valueU64 != (isSigned ? test.signedResult : test.unsignedResult))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_PropagatesInDominatorOrderWithoutPhis)
{
    constexpr MicroReg source = MicroReg::virtualIntReg(1);
    constexpr MicroReg copy1  = MicroReg::virtualIntReg(2);
    constexpr MicroReg copy2  = MicroReg::virtualIntReg(3);
    constexpr MicroReg orphan = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);
    const auto         body  = builder.createLabel();
    const auto         setup = builder.createLabel();
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, setup);
    builder.placeLabel(body);
    builder.emitLoadRegReg(copy1, source, MicroOpBits::B64);
    const auto firstCopy = builder.instructions().lastInstructionRef();
    builder.emitLoadRegReg(copy2, copy1, MicroOpBits::B64);
    const auto secondCopy = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(MicroReg::intReg(2), 0, copy2, MicroOpBits::B64);
    const auto store = builder.instructions().lastInstructionRef();
    builder.emitRet();
    builder.placeLabel(setup);
    builder.emitLoadRegImm(source, ApInt(42, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, body);
    // This separate root must not inherit the definition from the first one.
    builder.emitLoadRegReg(orphan, source, MicroOpBits::B64);
    const auto orphanCopy = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(MicroReg::intReg(2), 8, orphan, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));
    for (const auto ref : {firstCopy, secondCopy})
    {
        const auto* inst = builder.instructions().ptr(ref);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegImm || inst->ops(builder.operands())[2].valueU64 != 42)
            return Result::Error;
    }
    if (builder.instructions().ptr(store)->ops(builder.operands())[1].reg != copy2)
        return Result::Error;
    const auto* unresolved = builder.instructions().ptr(orphanCopy);
    if (!unresolved || unresolved->op != MicroInstrOpcode::LoadRegReg || unresolved->ops(builder.operands())[1].reg != source)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_ZeroVectorRequiresWholeImmutableAllocation)
{
    for (uint32_t variant = 0; variant < 6; ++variant)
    {
        std::array<std::byte, 16> source{};
        if (variant % 3 == 1)
            source[15] = std::byte{1};
        std::array           dims{source.size()};
        const TypeRef        type = ctx.typeMgr().addType(TypeInfo::makeArray(std::span<uint64_t>{dims}, ctx.typeMgr().typeU8()));
        const ConstantRef    ref  = ctx.cstMgr().addConstant(ctx, ConstantValue::makeArrayBorrowed(ctx, type, std::span{source.data(), source.size()}));
        const ConstantValue& cst  = ctx.cstMgr().get(ref);
        const uint64_t       ptr  = reinterpret_cast<uint64_t>(cst.getArray().data());
        constexpr MicroReg   base = MicroReg::virtualIntReg(1);
        constexpr MicroReg   dst  = MicroReg::virtualFloatReg(1);
        MicroBuilder         builder(ctx);
        builder.emitLoadRegPtrReloc(base, ptr, ref);
        if (variant < 3)
            builder.emitLoadRegMem(dst, base, variant % 3 == 2 ? 1 : 0, MicroOpBits::B128);
        else
            builder.emitLoadVecRegMem(dst, base, variant % 3 == 2 ? 1 : 0, MicroOpBits::B128);
        const auto load = builder.instructions().lastInstructionRef();
        builder.emitRet();
        MicroSsaValueScratch scratch;
        MicroPassContext     passContext;
        passContext.taskContext     = &ctx;
        passContext.builder         = &builder;
        passContext.instructions    = &builder.instructions();
        passContext.operands        = &builder.operands();
        passContext.callConvKind    = CallConvKind::Swag;
        passContext.ssaValueScratch = &scratch;
        MicroConstantFoldingPass pass;
        SWC_RESULT(pass.run(passContext));
        const auto*            inst     = builder.instructions().ptr(load);
        const MicroInstrOpcode expected = variant % 3 == 0 ? MicroInstrOpcode::ClearReg : variant < 3 ? MicroInstrOpcode::LoadRegMem
                                                                                                      : MicroInstrOpcode::LoadVecRegMem;
        if (!inst || inst->op != expected)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_LazyAddressesKeepFilteredRelocationOrder)
{
    enum class Case
    {
        KnownAddress,
        RejectedRelocations,
        NoRelocations,
    };
    std::array<std::byte, 16> source{};
    source[0] = std::byte{0x11};
    source[4] = std::byte{0x80};
    source[5] = std::byte{0x12};
    source[6] = std::byte{0x34};
    source[7] = std::byte{0x56};
    source[8] = std::byte{0x22};
    std::array           dims{source.size()};
    const TypeRef        arrayType    = ctx.typeMgr().addType(TypeInfo::makeArray(std::span<uint64_t>{dims}, ctx.typeMgr().typeU8()));
    const ConstantRef    constantRef  = ctx.cstMgr().addConstant(ctx, ConstantValue::makeArrayBorrowed(ctx, arrayType, std::span{source.data(), source.size()}));
    const ConstantValue& constant     = ctx.cstMgr().get(constantRef);
    const uint64_t       addressValue = reinterpret_cast<uint64_t>(constant.getArray().data());
    constexpr MicroReg   address      = MicroReg::virtualIntReg(1);

    for (const Case test : {Case::KnownAddress, Case::RejectedRelocations, Case::NoRelocations})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(MicroReg::virtualIntReg(10), ApInt(42, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::virtualIntReg(11), MicroReg::virtualIntReg(10), MicroOpBits::B64);
        const auto copy = builder.instructions().lastInstructionRef();
        builder.emitLoadRegPtrReloc(address, addressValue, constantRef);
        MicroRelocation relocation = builder.codeRelocations().back();
        relocation.targetAddress += 4;
        relocation.constantOffset += 4;
        builder.addRelocation(relocation);
        // Later entries rejected by the collector must not replace offset 4.
        relocation.targetAddress += 4;
        relocation.constantOffset += 4;
        relocation.form = MicroRelocation::Form::Relative32;
        builder.addRelocation(relocation);
        relocation.form          = MicroRelocation::Form::Absolute64;
        relocation.targetAddress = 0;
        builder.addRelocation(relocation);
        if (test == Case::RejectedRelocations)
        {
            for (auto& entry : builder.codeRelocations())
                entry.form = MicroRelocation::Form::Relative32;
        }
        else if (test == Case::NoRelocations)
            builder.codeRelocations().clear();

        builder.emitLoadRegMem(MicroReg::virtualFloatReg(1), address, 0, MicroOpBits::B128);
        const auto packed = builder.instructions().lastInstructionRef();
        // The first admissible load has no constant address. Later loads must
        // still see the table initialized at this failed candidate.
        builder.emitLoadRegMem(MicroReg::virtualIntReg(12), MicroReg::intReg(2), 0, MicroOpBits::B32);
        const auto unknown = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(MicroReg::virtualIntReg(2), address, 0, MicroOpBits::B8);
        const auto byte = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(MicroReg::virtualIntReg(3), address, 0, MicroOpBits::B32);
        const auto dword = builder.instructions().lastInstructionRef();
        builder.emitLoadSignedExtendRegMem(MicroReg::virtualIntReg(4), address, 0, MicroOpBits::B64, MicroOpBits::B8);
        const auto signedByte = builder.instructions().lastInstructionRef();
        builder.emitLoadZeroExtendRegMem(MicroReg::virtualIntReg(5), address, 0, MicroOpBits::B32, MicroOpBits::B8);
        const auto unsignedByte = builder.instructions().lastInstructionRef();
        builder.emitRet();

        // Duplicate and absent relocations deliberately exercise the collector;
        // they do not satisfy the full pipeline's one-relocation invariant.
        MicroSsaValueScratch scratch;
        MicroPassContext     passContext;
        passContext.taskContext     = &ctx;
        passContext.builder         = &builder;
        passContext.instructions    = &builder.instructions();
        passContext.operands        = &builder.operands();
        passContext.callConvKind    = CallConvKind::Swag;
        passContext.ssaValueScratch = &scratch;
        MicroConstantFoldingPass pass;
        SWC_RESULT(pass.run(passContext));
        const auto* copyInst = builder.instructions().ptr(copy);
        if (!copyInst || copyInst->op != MicroInstrOpcode::LoadRegImm || copyInst->ops(builder.operands())[2].valueU64 != 42)
            return Result::Error;
        const auto* packedInst  = builder.instructions().ptr(packed);
        const auto* unknownInst = builder.instructions().ptr(unknown);
        if (!packedInst || packedInst->op != MicroInstrOpcode::LoadRegMem || packedInst->ops(builder.operands())[2].opBits != MicroOpBits::B128 ||
            !unknownInst || unknownInst->op != MicroInstrOpcode::LoadRegMem)
            return Result::Error;

        const std::array              refs{byte, dword, signedByte, unsignedByte};
        const std::array              widths{MicroOpBits::B8, MicroOpBits::B32, MicroOpBits::B64, MicroOpBits::B32};
        const std::array<uint64_t, 4> expected{0x80, 0x56341280, 0xFFFFFFFFFFFFFF80, 0x80};
        const std::array              originalOps{MicroInstrOpcode::LoadRegMem, MicroInstrOpcode::LoadRegMem, MicroInstrOpcode::LoadSignedExtRegMem, MicroInstrOpcode::LoadZeroExtRegMem};
        for (size_t i = 0; i < refs.size(); ++i)
        {
            const auto* inst = builder.instructions().ptr(refs[i]);
            if (!inst)
                return Result::Error;
            if (test == Case::KnownAddress)
            {
                const auto* ops = inst->ops(builder.operands());
                if (inst->op != MicroInstrOpcode::LoadRegImm || ops[1].opBits != widths[i] || ops[2].valueU64 != expected[i])
                    return Result::Error;
            }
            else if (inst->op != originalOps[i])
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_ConstantAddressLoadsWithoutKnownValues)
{
    std::array<std::byte, 4> source{std::byte{0x34}, std::byte{0x12}, std::byte{0x00}, std::byte{0x00}};
    std::array               dims{source.size()};
    const TypeRef            arrayType   = ctx.typeMgr().addType(TypeInfo::makeArray(std::span<uint64_t>{dims}, ctx.typeMgr().typeU8()));
    const ConstantRef        constantRef = ctx.cstMgr().addConstant(ctx, ConstantValue::makeArrayBorrowed(ctx, arrayType, source));
    const ConstantValue&     constant    = ctx.cstMgr().get(constantRef);
    const uint64_t           address     = reinterpret_cast<uint64_t>(constant.getArray().data());
    constexpr MicroReg       base        = MicroReg::virtualIntReg(1);
    constexpr MicroReg       value       = MicroReg::virtualIntReg(2);

    MicroBuilder builder(ctx);
    builder.emitLoadRegPtrReloc(base, address, constantRef);
    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B16);
    const MicroInstrRef load = builder.instructions().lastInstructionRef();
    builder.emitRet();

    MicroSsaValueScratch scratch;
    MicroPassContext     passContext;
    passContext.taskContext     = &ctx;
    passContext.builder         = &builder;
    passContext.instructions    = &builder.instructions();
    passContext.operands        = &builder.operands();
    passContext.callConvKind    = CallConvKind::Swag;
    passContext.ssaValueScratch = &scratch;
    MicroConstantFoldingPass pass;
    SWC_RESULT(pass.run(passContext));

    const auto* folded = builder.instructions().ptr(load);
    return std::ranges::none_of(scratch.flags, [](const uint8_t flag) { return flag != 0; }) && folded && folded->op == MicroInstrOpcode::LoadRegImm &&
                   folded->ops(builder.operands())[2].valueU64 == 0x1234
               ? Result::Continue
               : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_ConstantReadRespectsRelocatedPointerSlotAndSourceBounds)
{
    DataSegment& segment          = ctx.cstMgr().shardDataSegment(0);
    const auto [rootOffset, root] = segment.reserve<std::array<uint64_t, 2>>();
    const auto [nextOffset, next] = segment.reserve<uint64_t>();
    (*root)[0]                    = reinterpret_cast<uint64_t>(next);
    (*root)[1]                    = 0x1234;
    *next                         = 0x5678;
    segment.addRelocation(rootOffset, nextOffset);

    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    const uint64_t     start = reinterpret_cast<uint64_t>(root);
    const uint64_t     cross = reinterpret_cast<uint64_t>(next) - start;
    MicroBuilder       builder(ctx);
    builder.emitLoadRegPtrReloc(base, start, ctx.cstMgr().addS32(ctx, 1));
    builder.emitLoadRegMem(MicroReg::virtualIntReg(2), base, 4, MicroOpBits::B32);
    const MicroInstrRef pointerTail = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(MicroReg::virtualIntReg(3), base, 8, MicroOpBits::B64);
    const MicroInstrRef scalar = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(MicroReg::virtualIntReg(4), base, cross, MicroOpBits::B64);
    const MicroInstrRef unrelated = builder.instructions().lastInstructionRef();
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

    const auto* tailInst    = builder.instructions().ptr(pointerTail);
    const auto* scalarInst  = builder.instructions().ptr(scalar);
    const auto* outsideInst = builder.instructions().ptr(unrelated);
    if (!tailInst || tailInst->op != MicroInstrOpcode::LoadRegMem ||
        !outsideInst || outsideInst->op != MicroInstrOpcode::LoadRegMem ||
        !scalarInst || scalarInst->op != MicroInstrOpcode::LoadRegImm ||
        scalarInst->ops(builder.operands())[2].valueU64 != 0x1234)
        return Result::Error;
}
SWC_TEST_END()

// A chain of address steps from a constant, as an unrolled counter leaves it,
// folds whole in one run.
SWC_TEST_BEGIN(ConstantFolding_AddressChainFromConstantFolds)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg start = MicroReg::virtualIntReg(2);
    constexpr MicroReg count = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(start, ApInt(10, 64), MicroOpBits::B32);
    builder.emitLoadRegReg(count, start, MicroOpBits::B32);
    for (uint32_t i = 0; i < 20; ++i)
    {
        const MicroReg step = MicroReg::virtualIntReg(10 + i);
        builder.emitLoadAddressRegMem(step, count, 1, MicroOpBits::B32);
        builder.emitLoadRegReg(count, step, MicroOpBits::B32);
    }
    builder.emitLoadMemReg(base, 0, count, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

    uint32_t steps = 0;
    bool     last  = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadAddrRegMem)
            ++steps;
        if (inst.op == MicroInstrOpcode::LoadRegImm && ops[0].reg == MicroReg::virtualIntReg(29) && ops[2].valueU64 == 30)
            last = true;
    }
    return steps == 0 && last ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ConstantFolding_IndexedConstantFloatComparisonIsUniform)
{
    enum class Case
    {
        AllAbove,
        NoneAbove,
        Mixed,
        MutableBase,
        Float32AllAbove,
        NanBelowOrEqual,
    };
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualFloatReg(1);
    constexpr MicroReg zero  = MicroReg::virtualFloatReg(2);

    for (const Case test : {Case::AllAbove, Case::NoneAbove, Case::Mixed, Case::MutableBase, Case::Float32AllAbove, Case::NanBelowOrEqual})
    {
        const bool            float32   = test == Case::Float32AllAbove;
        const MicroOpBits     bits      = float32 ? MicroOpBits::B32 : MicroOpBits::B64;
        const MicroCond       condition = test == Case::NanBelowOrEqual ? MicroCond::BelowOrEqual : MicroCond::Above;
        std::array<double, 4> values{-0.25, 0.5, 1.0, 2.0};
        if (test == Case::AllAbove)
            values = {0.25, 0.5, 1.0, 2.0};
        else if (test == Case::NoneAbove)
            values = {-0.25, 0.0, -1.0, -2.0};
        else if (test == Case::NanBelowOrEqual)
            values = {std::numeric_limits<double>::quiet_NaN(), -0.5, 0.0, -2.0};
        const std::array<float, 4> floatValues{0.25f, 0.5f, 1.0f, 2.0f};
        std::span<const std::byte> bytes = std::as_bytes(std::span{values});
        if (float32)
            bytes = std::as_bytes(std::span{floatValues});
        std::array           dims{bytes.size()};
        const TypeRef        arrayType   = ctx.typeMgr().addType(TypeInfo::makeArray(std::span<uint64_t>{dims}, ctx.typeMgr().typeU8()));
        const ConstantRef    constantRef = ctx.cstMgr().addConstant(ctx, ConstantValue::makeArrayBorrowed(ctx, arrayType, bytes));
        const ConstantValue& constant    = ctx.cstMgr().get(constantRef);
        const uint64_t       address     = reinterpret_cast<uint64_t>(constant.getArray().data());

        MicroBuilder builder(ctx);
        if (test == Case::MutableBase)
            builder.emitLoadRegImm(base, ApInt(address, 64), MicroOpBits::B64);
        else
            builder.emitLoadRegPtrReloc(base, address, constantRef);
        builder.emitLoadAmcRegMem(value, bits, base, index, float32 ? 4 : 8, 0, MicroOpBits::B64);
        builder.emitClearReg(zero, bits);
        builder.emitCmpRegReg(value, zero, bits);
        const MicroLabelRef done = builder.createLabel();
        builder.emitJumpToLabel(condition, MicroOpBits::B32, done);
        const MicroInstrRef jumpRef = builder.instructions().lastInstructionRef();
        builder.placeLabel(done);
        builder.emitRet();

        MicroSsaValueScratch scratch;
        MicroPassContext     passContext;
        passContext.taskContext     = &ctx;
        passContext.builder         = &builder;
        passContext.instructions    = &builder.instructions();
        passContext.operands        = &builder.operands();
        passContext.callConvKind    = CallConvKind::Swag;
        passContext.ssaValueScratch = &scratch;
        MicroConstantFoldingPass pass;
        SWC_RESULT(pass.run(passContext));

        const MicroInstr* jump = builder.instructions().ptr(jumpRef);
        if (test == Case::NoneAbove)
        {
            if (jump)
                return Result::Error;
        }
        else if (!jump || jump->op != MicroInstrOpcode::JumpCond ||
                 jump->ops(builder.operands())[0].cpuCond !=
                     (test == Case::AllAbove || test == Case::Float32AllAbove || test == Case::NanBelowOrEqual ? MicroCond::Unconditional : MicroCond::Above))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// `(-x) * c` folds to `x * (-c)` and `(-x) / c` to `x / (-c)` once the build has no NaNs: the
// negation is the front end's xor with the sign mask, and the product its only reader. A
// strict build, a second reader, another mask, or a NaN constant keeps the negation.
SWC_TEST_BEGIN(ConstantFolding_NegationMovesIntoKnownFactor)
{
    enum class Case : uint8_t
    {
        Multiply,
        Divide64,
        ThroughCopy,
        ThreeOperand,
        StrictNaN,
        SharedNegation,
        OtherMask,
        NaNConstant,
    };

    alignas(16) static constexpr std::array<std::byte, 16> FOREIGN_MASK = {std::byte{0}, std::byte{0}, std::byte{0}, std::byte{0x80}};
    constexpr MicroReg                                     base         = MicroReg::intReg(2);
    constexpr MicroReg                                     value        = MicroReg::virtualFloatReg(1);
    constexpr MicroReg                                     factor       = MicroReg::virtualFloatReg(2);
    constexpr MicroReg                                     copy         = MicroReg::virtualFloatReg(3);
    for (const Case test : {Case::Multiply, Case::Divide64, Case::ThroughCopy, Case::ThreeOperand, Case::StrictNaN, Case::SharedNegation, Case::OtherMask, Case::NaNConstant})
    {
        const bool        is64     = test == Case::Divide64;
        const MicroOpBits bits     = is64 ? MicroOpBits::B64 : MicroOpBits::B32;
        const MicroOp     op       = is64 ? MicroOp::FloatDivide : MicroOp::FloatMultiply;
        const uint64_t    constant = test == Case::NaNConstant ? 0x7FC00001 : (is64 ? 0x3FECCCCCCCCCCCCDull : 0x3F666666);
        const uint64_t    negated  = constant ^ (is64 ? 0x8000000000000000ull : 0x80000000ull);

        MicroBuilder builder(ctx);
        auto         cfg = builder.backendBuildCfg();
        cfg.math.noNaN   = test != Case::StrictNaN;
        builder.setBackendBuildCfg(cfg);

        DataSegmentRef   maskRef;
        const std::byte* mask = ctx.cstMgr().floatSignMask(is64, maskRef);
        if (test == Case::OtherMask)
            mask = FOREIGN_MASK.data();

        builder.emitLoadRegMem(value, base, 0, bits);
        builder.emitOpBinaryRegMem(value, MicroReg::instructionPointer(), 0, MicroOp::FloatXor, bits);
        const MicroInstrRef negation = builder.instructions().lastInstructionRef();
        builder.addRelocation({
            .kind             = MicroRelocation::Kind::ConstantAddress,
            .form             = MicroRelocation::Form::Relative32,
            .instructionRef   = negation,
            .targetAddress    = reinterpret_cast<uint64_t>(mask),
            .constantShard    = maskRef.shardIndex,
            .constantOffset   = maskRef.offset,
            .constantCopySize = 16,
        });
        builder.emitLoadRegImm(factor, ApInt(constant, getNumBits(bits)), bits);
        if (test == Case::SharedNegation)
            builder.emitLoadMemReg(base, 16, value, bits);
        MicroReg result = value;
        if (test == Case::ThroughCopy)
        {
            result = copy;
            builder.emitLoadRegReg(copy, value, MicroOpBits::B128);
        }
        if (test == Case::ThreeOperand)
        {
            result = copy;
            builder.emitOpBinaryRegRegReg(copy, value, factor, op, bits);
        }
        else
            builder.emitOpBinaryRegReg(result, factor, op, bits);
        const MicroInstrRef product = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(base, 8, result, bits);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroConstantFoldingPass>(builder));

        const MicroInstr* productInst = builder.instructions().ptr(product);
        const bool        threeOp     = test == Case::ThreeOperand;
        if (!productInst || productInst->op != (threeOp ? MicroInstrOpcode::OpBinaryRegRegReg : MicroInstrOpcode::OpBinaryRegReg))
            return Result::Error;
        const MicroInstrOperand* productOps = productInst->ops(builder.operands());
        const MicroReg           rhs        = productOps[threeOp ? 2 : 1].reg;
        const bool               folded     = test == Case::Multiply || test == Case::Divide64 || test == Case::ThroughCopy || threeOp;
        if (productOps[0].reg != result || productOps[threeOp ? 4 : 3].microOp != op || productOps[threeOp ? 3 : 2].opBits != bits)
            return Result::Error;
        if (!folded)
        {
            if (!builder.instructions().ptr(negation) || rhs != factor)
                return Result::Error;
            continue;
        }

        if (builder.instructions().ptr(negation) || rhs == factor || !rhs.isVirtualFloat())
            return Result::Error;
        bool found = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.op == MicroInstrOpcode::LoadRegImm ? inst.ops(builder.operands()) : nullptr;
            if (ops && ops[0].reg == rhs)
                found = ops[1].opBits == bits && ops[2].valueU64 == negated;
        }
        if (!found)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

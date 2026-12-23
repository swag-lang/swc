#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.StrengthReduction.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    MicroOp getFirstBinaryOp(const MicroBuilder& builder)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops)
                return ops[2].microOp;
        }

        return MicroOp::Add;
    }

    uint64_t getFirstBinaryImm(const MicroBuilder& builder)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops)
                return ops[3].valueU64;
        }

        return 0;
    }

    uint32_t countBinaryRegImmOp(const MicroBuilder& builder, MicroOp op)
    {
        const MicroOperandStorage& operands = builder.operands();
        uint32_t                   count    = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops && ops[2].microOp == op)
                ++count;
        }

        return count;
    }

    bool hasBinaryRegImm(const MicroBuilder& builder, MicroOp op, uint64_t value)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops && ops[2].microOp == op && ops[3].valueU64 == value)
                return true;
        }

        return false;
    }

    bool hasLoadRegImmValue(const MicroBuilder& builder, uint64_t value)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops && ops[2].valueU64 == value)
                return true;
        }

        return false;
    }
}

SWC_TEST_BEGIN(StrengthReduction_EmptyStreamIsUnchanged)
{
    MicroBuilder builder(ctx);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// mul r, 8 -> shl r, 3
SWC_TEST_BEGIN(StrengthReduction_MultiplyPowerOfTwo)
{
    constexpr MicroReg r8 = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(r8, ApInt(8, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (getFirstBinaryOp(builder) != MicroOp::ShiftLeft)
        return Result::Error;
    if (getFirstBinaryImm(builder) != 3)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_MultiplyShiftRespectsOperandWidth)
{
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint32_t bitCount = getNumBits(bits);
        for (const uint32_t shift : {1u, bitCount - 1, bitCount})
        {
            if (shift >= 64)
                continue;
            const uint64_t immediate = uint64_t{1} << shift;
            MicroBuilder   builder(ctx);
            builder.emitOpBinaryRegImm(MicroReg::intReg(8), ApInt(immediate, 64), MicroOp::MultiplySigned, bits);
            builder.emitRet();
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

            const bool fits = shift < bitCount;
            if (getFirstBinaryOp(builder) != (fits ? MicroOp::ShiftLeft : MicroOp::MultiplySigned))
                return Result::Error;
            if (getFirstBinaryImm(builder) != (fits ? shift : immediate))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

// mul r, 8 is not reduced when the following branch still reads OF.
SWC_TEST_BEGIN(StrengthReduction_MultiplyPowerOfTwoKeepsLiveFlags)
{
    constexpr MicroReg r8 = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);

    const MicroLabelRef done = builder.createLabel();

    builder.emitOpBinaryRegImm(r8, ApInt(8, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotOverflow, MicroOpBits::B32, done);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (getFirstBinaryOp(builder) != MicroOp::MultiplyUnsigned)
        return Result::Error;
    if (getFirstBinaryImm(builder) != 8)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// mul r, 0 -> and r, 0
SWC_TEST_BEGIN(StrengthReduction_MultiplyByZero)
{
    constexpr MicroReg r8 = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(r8, ApInt(uint64_t{0}, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (getFirstBinaryOp(builder) != MicroOp::And)
        return Result::Error;
    if (getFirstBinaryImm(builder) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// mul r, 1 -> add r, 0
SWC_TEST_BEGIN(StrengthReduction_MultiplyByOne)
{
    constexpr MicroReg r8 = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(r8, ApInt(1, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (getFirstBinaryOp(builder) != MicroOp::Add)
        return Result::Error;
    if (getFirstBinaryImm(builder) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// An unused high product and dead flags permit the unconstrained signed form.
SWC_TEST_BEGIN(StrengthReduction_MultiplyNonPowerOfTwoUsesSignedForm)
{
    constexpr MicroReg r8 = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(r8, ApInt(7, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (getFirstBinaryOp(builder) != MicroOp::MultiplySigned)
        return Result::Error;
    if (getFirstBinaryImm(builder) != 7)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// div_u v1, 10 -> mulhi with the canonical magic constant, then shr 3.
SWC_TEST_BEGIN(StrengthReduction_UnsignedDivideMagicNoFixup)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(10, 64), MicroOp::DivideUnsigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideUnsigned) != 0)
        return Result::Error;
    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighUnsigned) != 1)
        return Result::Error;
    if (!hasLoadRegImmValue(builder, 0xCCCCCCCCCCCCCCCDull))
        return Result::Error;
    if (!hasBinaryRegImm(builder, MicroOp::ShiftRight, 3))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A 32-bit div_u v1, 10 multiplies at 64 bits and shifts the high half down:
// no mulhi, so no rax/rdx.
SWC_TEST_BEGIN(StrengthReduction_DwordUnsignedDivideUsesWideProduct)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(10, 64), MicroOp::DivideUnsigned, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideUnsigned) != 0)
        return Result::Error;
    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighUnsigned) != 0 || Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplySigned) != 1)
        return Result::Error;
    if (!hasLoadRegImmValue(builder, 0xCCCCCCCDull) || !hasBinaryRegImm(builder, MicroOp::ShiftRight, 35))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A 32-bit divisor whose multiplier needs the fixup takes its high half from
// the wide product too.
SWC_TEST_BEGIN(StrengthReduction_DwordUnsignedDivideFixupUsesWideProduct)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(7, 64), MicroOp::DivideUnsigned, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighUnsigned) != 0 || Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplySigned) != 1 ||
        Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Subtract) != 1 || !hasBinaryRegImm(builder, MicroOp::ShiftRight, 32))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// div_u v1, 7 needs the add-fixup sequence: mulhi, sub, shr 1, add, shr.
SWC_TEST_BEGIN(StrengthReduction_UnsignedDivideMagicFixup)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(7, 64), MicroOp::DivideUnsigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideUnsigned) != 0)
        return Result::Error;
    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighUnsigned) != 1)
        return Result::Error;
    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Subtract) != 1)
        return Result::Error;
    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// idiv v1, 8 -> selected rounding bias: add 7, cmp, cmovge, sar 3.
SWC_TEST_BEGIN(StrengthReduction_SignedDividePow2)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(8, 64), MicroOp::DivideSigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideSigned) != 0)
        return Result::Error;
    if (!hasBinaryRegImm(builder, MicroOp::ShiftArithmeticRight, 3))
        return Result::Error;
    if (!hasBinaryRegImm(builder, MicroOp::Add, 7))
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::LoadCondRegReg && inst.ops(builder.operands())[2].cpuCond == MicroCond::GreaterOrEqual)
            return Result::Continue;
    }
    return Result::Error;
}
SWC_TEST_END()

// idiv v1, 2 -> sign-bit bias: shr 31, add, sar 1.
SWC_TEST_BEGIN(StrengthReduction_SignedDivideByTwo)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(2, 64), MicroOp::DivideSigned, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideSigned) != 0)
        return Result::Error;
    if (!hasBinaryRegImm(builder, MicroOp::ShiftArithmeticRight, 1) || !hasBinaryRegImm(builder, MicroOp::ShiftRight, 31))
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// idiv v1, 7 -> signed multiply-high expansion.
SWC_TEST_BEGIN(StrengthReduction_SignedDivideMagic)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(7, 64), MicroOp::DivideSigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideSigned) != 0)
        return Result::Error;
    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighSigned) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A 32-bit idiv v1, 7 multiplies the sign-extended dividend at 64 bits.
SWC_TEST_BEGIN(StrengthReduction_DwordSignedDivideUsesWideProduct)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(7, 64), MicroOp::DivideSigned, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighSigned) != 0 || Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplySigned) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegReg) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A remainder only compared with zero becomes a divisibility test.
SWC_TEST_BEGIN(StrengthReduction_DwordRemainderEqualityBecomesDivisibilityTest)
{
    constexpr MicroReg v1   = MicroReg::virtualIntReg(1);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(2);
    constexpr MicroReg base = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(v1, ApInt(100, 64), MicroOp::ModuloUnsigned, MicroOpBits::B32);
    builder.emitCmpRegImm(v1, ApInt(uint64_t{0}, 64), MicroOpBits::B32);
    builder.emitSetCondReg(v2, MicroCond::Equal);
    builder.emitLoadMemReg(base, 8, v2, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighUnsigned) != 0 || !hasBinaryRegImm(builder, MicroOp::RotateRight, 2))
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::SetCondReg && ops[1].cpuCond != MicroCond::BelowOrEqual)
            return Result::Error;
        if (inst.op == MicroInstrOpcode::CmpRegImm && ops[2].valueU64 != 0xFFFFFFFFu / 100)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A signed remainder or quotient of a dividend a dominating test proved
// non-negative takes the unsigned form: a mask, a shift. The test must be on
// the value divided, at the width divided, and on every path to the division.
SWC_TEST_BEGIN(StrengthReduction_SignedDivisionOfTestedDividendIsUnsigned)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u})
    {
        constexpr MicroReg  value = MicroReg::virtualIntReg(1);
        constexpr MicroReg  other = MicroReg::virtualIntReg(2);
        constexpr MicroReg  work  = MicroReg::virtualIntReg(3);
        MicroBuilder        builder(ctx);
        const MicroLabelRef skip = builder.createLabel();
        builder.emitLoadRegReg(value, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitCmpRegImm(mode == 1 ? other : value, ApInt(uint64_t{0}, 64), mode == 2 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, skip);
        if (mode == 3)
            builder.placeLabel(skip);
        if (mode == 4)
            builder.emitOpBinaryRegImm(value, ApInt(20, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegReg(work, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(work, ApInt(8, 64), MicroOp::ModuloSigned, MicroOpBits::B64);
        builder.emitLoadMemReg(other, 0, work, MicroOpBits::B64);
        builder.emitLoadRegReg(work, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(work, ApInt(4, 64), MicroOp::DivideSigned, MicroOpBits::B64);
        builder.emitLoadMemReg(other, 8, work, MicroOpBits::B64);
        if (mode != 3)
            builder.placeLabel(skip);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

        // The signed expansions correct the sign with an arithmetic shift.
        const bool proven = mode == 0;
        if (hasBinaryRegImm(builder, MicroOp::ShiftRight, 2) != proven || (countBinaryRegImmOp(builder, MicroOp::ShiftArithmeticRight) == 0) != proven)
            return Result::Error;
        if (proven && !hasBinaryRegImm(builder, MicroOp::And, 7))
            return Result::Error;
        if (countBinaryRegImmOp(builder, MicroOp::ModuloSigned) != 0 || countBinaryRegImmOp(builder, MicroOp::DivideSigned) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// What defines the dividend can prove it too: a zero extension, a mask.
SWC_TEST_BEGIN(StrengthReduction_SignedDivisionOfMaskedDividendIsUnsigned)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        constexpr MicroReg value = MicroReg::virtualIntReg(1);
        constexpr MicroReg work  = MicroReg::virtualIntReg(2);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(value, MicroReg::intReg(2), MicroOpBits::B64);
        if (mode == 0)
            builder.emitLoadZeroExtendRegReg(work, value, MicroOpBits::B64, MicroOpBits::B16);
        else
        {
            builder.emitLoadRegReg(work, value, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(work, ApInt(mode == 1 ? 0xFFFF : 0xFFFFFFFFFFFF0000ull, 64), MicroOp::And, MicroOpBits::B64);
        }
        builder.emitOpBinaryRegImm(work, ApInt(16, 64), MicroOp::ModuloSigned, MicroOpBits::B64);
        builder.emitLoadMemReg(value, 0, work, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
        if ((Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) == 0) != (mode != 2) || countBinaryRegImmOp(builder, MicroOp::ModuloSigned) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_SignedModuloSelectUsesEncodableBias)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint32_t shift : {1u, 2u, 15u, 30u, 31u, 32u, 62u})
        {
            if (shift >= getNumBits(bits) - 1)
                continue;
            constexpr MicroReg value = MicroReg::virtualIntReg(1);
            MicroBuilder       builder(ctx);
            builder.emitLoadRegReg(value, MicroReg::intReg(2), bits);
            builder.emitOpBinaryRegImm(value, ApInt(uint64_t{1} << shift, getNumBits(bits)), MicroOp::ModuloSigned, bits);
            builder.emitLoadMemReg(MicroReg::intReg(3), 0, value, bits);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
            const bool select = shift > 1 && shift < 32;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != (select ? 1u : 0u))
                return Result::Error;
            if (select && (!hasBinaryRegImm(builder, MicroOp::And, getBitsMask(bits) & ~((uint64_t{1} << shift) - 1)) ||
                           countBinaryRegImmOp(builder, MicroOp::ShiftArithmeticRight) != 0 ||
                           countBinaryRegImmOp(builder, MicroOp::ShiftRight) != 0))
                return Result::Error;
            if (countBinaryRegImmOp(builder, MicroOp::ModuloSigned) != 0)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A signed remainder keeps its low divisor bits even for negative dividends.
// Keep the result as those bits, but retain signed remainder semantics whenever
// the full result or higher bits remain observable.
SWC_TEST_BEGIN(StrengthReduction_NarrowSignedRemainderKeepsLowBits)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u, 6u, 7u})
    {
        constexpr MicroReg dividend = MicroReg::virtualIntReg(1);
        constexpr MicroReg result   = MicroReg::virtualIntReg(2);
        constexpr MicroReg copy     = MicroReg::virtualIntReg(3);
        constexpr MicroReg sink     = MicroReg::intReg(3);
        const uint64_t     divisor  = mode == 1 ? 128 : 256;
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(dividend, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(dividend, ApInt(divisor, 64), MicroOp::ModuloSigned, MicroOpBits::B64);
        MicroReg narrowedSrc = dividend;
        if (mode == 4 || mode == 5)
        {
            builder.emitLoadRegReg(copy, dividend, mode == 4 ? MicroOpBits::B64 : MicroOpBits::B32);
            narrowedSrc = copy;
        }
        if (mode < 2 || mode == 4 || mode == 5)
            builder.emitLoadZeroExtendRegReg(result, narrowedSrc, MicroOpBits::B64, MicroOpBits::B8);
        else if (mode == 3)
            builder.emitLoadZeroExtendRegReg(result, dividend, MicroOpBits::B64, MicroOpBits::B16);
        else if (mode != 6 && mode != 7)
            builder.emitLoadRegReg(result, dividend, MicroOpBits::B64);
        if (mode == 6)
            builder.emitLoadAmcMemReg(sink, MicroReg::intReg(4), 1, 0, MicroOpBits::B64, dividend, MicroOpBits::B8);
        else if (mode == 7)
            builder.emitLoadMemReg(dividend, 0, dividend, MicroOpBits::B8);
        else
            builder.emitLoadMemReg(sink, 0, result, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

        const bool     narrowed       = mode == 0 || mode == 4 || mode == 5 || mode == 6;
        const bool     hasMask        = hasBinaryRegImm(builder, MicroOp::And, divisor - 1);
        const uint32_t signSelections = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg);
        const uint32_t remainders     = countBinaryRegImmOp(builder, MicroOp::ModuloSigned);
        if ((narrowed && !hasMask) || (signSelections != 0) == narrowed || remainders != 0)
        {
            return Result::Error;
        }
    }

    constexpr MicroReg  dividend = MicroReg::virtualIntReg(1);
    constexpr MicroReg  result   = MicroReg::virtualIntReg(2);
    constexpr MicroReg  sink     = MicroReg::intReg(3);
    MicroBuilder        builder(ctx);
    const MicroLabelRef alternate = builder.createLabel();
    const MicroLabelRef join      = builder.createLabel();
    builder.emitCmpRegImm(MicroReg::intReg(4), ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, alternate);
    builder.emitLoadRegReg(dividend, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(dividend, ApInt(256, 64), MicroOp::ModuloSigned, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
    builder.placeLabel(alternate);
    builder.emitLoadRegImm(dividend, ApInt(17, 64), MicroOpBits::B64);
    builder.placeLabel(join);
    builder.emitLoadZeroExtendRegReg(result, dividend, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(sink, 0, result, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
    if (!hasBinaryRegImm(builder, MicroOp::And, 255) || countBinaryRegImmOp(builder, MicroOp::ShiftArithmeticRight) != 0 ||
        countBinaryRegImmOp(builder, MicroOp::ModuloSigned) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The instance inside the optimization loop leaves an unproved signed division
// for the late one, which expands it.
SWC_TEST_BEGIN(StrengthReduction_LoopInstanceDefersSignedDivision)
{
    for (const bool deferred : {true, false})
    {
        constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(v1, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(v1, ApInt(8, 64), MicroOp::DivideSigned, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(3), 0, v1, MicroOpBits::B64);
        builder.emitRet();

        MicroStrengthReductionPass pass(deferred);
        MicroPassManager           passManager;
        passManager.addStartPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));

        if (countBinaryRegImmOp(builder, MicroOp::DivideSigned) != (deferred ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_SignedDivisionAndRemainderRespectFlagsAndDeferral)
{
    constexpr std::array cases = {
        std::pair{MicroOp::DivideSigned, uint64_t{3}},
        std::pair{MicroOp::DivideSigned, uint64_t{8}},
        std::pair{MicroOp::ModuloSigned, uint64_t{3}},
        std::pair{MicroOp::ModuloSigned, uint64_t{8}},
    };
    for (const auto& [operation, divisor] : cases)
    {
        for (const bool deferred : {false, true})
        {
            for (const bool liveFlags : {false, true})
            {
                constexpr MicroReg value     = MicroReg::virtualIntReg(1);
                constexpr MicroReg condition = MicroReg::virtualIntReg(2);
                constexpr MicroReg base      = MicroReg::virtualIntReg(3);
                MicroBuilder       builder(ctx);
                builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(value, ApInt(divisor, 64), operation, MicroOpBits::B64);
                if (liveFlags)
                {
                    builder.emitSetCondReg(condition, MicroCond::Equal);
                    builder.emitLoadMemReg(base, 8, condition, MicroOpBits::B8);
                }
                builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
                builder.emitRet();

                MicroStrengthReductionPass pass(deferred);
                MicroPassManager           passManager;
                passManager.addStartPass(pass);
                MicroPassContext passContext;
                passContext.callConvKind = CallConvKind::Swag;
                SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));

                if (countBinaryRegImmOp(builder, operation) != (deferred || liveFlags ? 1u : 0u))
                    return Result::Error;
            }
        }
    }
}
SWC_TEST_END()

// A signed remainder by a power of two that is only tested for zero reads
// the low bits, whatever the sign. One that is read as a value keeps its sign.
SWC_TEST_BEGIN(StrengthReduction_SignedRemainderZeroTestBecomesMask)
{
    for (const bool readAfter : {false, true})
    {
        constexpr MicroReg v1   = MicroReg::virtualIntReg(1);
        constexpr MicroReg v2   = MicroReg::virtualIntReg(2);
        constexpr MicroReg base = MicroReg::virtualIntReg(3);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(v1, ApInt(8, 64), MicroOp::ModuloSigned, MicroOpBits::B64);
        builder.emitCmpRegImm(v1, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitSetCondReg(v2, MicroCond::Equal);
        builder.emitLoadMemReg(base, 8, v2, MicroOpBits::B8);
        if (readAfter)
            builder.emitLoadMemReg(base, 16, v1, MicroOpBits::B64);
        builder.emitRet();

        MicroStrengthReductionPass pass(true);
        MicroPassManager           passManager;
        passManager.addStartPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));

        if (hasBinaryRegImm(builder, MicroOp::And, 7) == readAfter || countBinaryRegImmOp(builder, MicroOp::ModuloSigned) != (readAfter ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The highest operand bit and discarded stored bits keep the same low-bit test.
SWC_TEST_BEGIN(StrengthReduction_SignedRemainderMaskCoversOperandWidth)
{
    for (const MicroOpBits opBits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint32_t bits = getNumBits(opBits);
        for (const uint64_t divisor : {uint64_t{2}, uint64_t{8}, uint64_t{1} << (bits - 1)})
        {
            constexpr MicroReg value  = MicroReg::virtualIntReg(1);
            constexpr MicroReg result = MicroReg::virtualIntReg(2);
            constexpr MicroReg base   = MicroReg::virtualIntReg(3);
            MicroBuilder       builder(ctx);
            builder.emitLoadRegMem(value, base, 0, opBits);
            // High stored bits are discarded by the 32-bit operation.
            const uint64_t stored = opBits == MicroOpBits::B32 ? divisor | (uint64_t{1} << 40) : divisor;
            builder.emitOpBinaryRegImm(value, ApInt(stored, 64), MicroOp::ModuloSigned, opBits);
            builder.emitCmpRegImm(value, ApInt(uint64_t{0}, 64), opBits);
            builder.emitSetCondReg(result, MicroCond::Equal);
            builder.emitLoadMemReg(base, 8, result, MicroOpBits::B8);
            builder.emitRet();

            MicroStrengthReductionPass pass(true);
            MicroPassManager           passManager;
            passManager.addStartPass(pass);
            MicroPassContext passContext;
            passContext.callConvKind = CallConvKind::Swag;
            SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));

            if (!hasBinaryRegImm(builder, MicroOp::And, divisor - 1) || countBinaryRegImmOp(builder, MicroOp::ModuloSigned))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

// A remainder read after the compare keeps its full expansion.
SWC_TEST_BEGIN(StrengthReduction_RemainderReadAfterCompareKept)
{
    constexpr MicroReg v1   = MicroReg::virtualIntReg(1);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(2);
    constexpr MicroReg base = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(v1, ApInt(10, 64), MicroOp::ModuloUnsigned, MicroOpBits::B32);
    builder.emitCmpRegImm(v1, ApInt(uint64_t{0}, 64), MicroOpBits::B32);
    builder.emitSetCondReg(v2, MicroCond::NotEqual);
    builder.emitLoadMemReg(base, 8, v1, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::SetCondReg && ops[1].cpuCond != MicroCond::NotEqual)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// mod_u v1, 10 -> divide expansion followed by r = n - q * 10.
SWC_TEST_BEGIN(StrengthReduction_UnsignedModuloMagic)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(10, 64), MicroOp::ModuloUnsigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::ModuloUnsigned) != 0)
        return Result::Error;
    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighUnsigned) != 1)
        return Result::Error;
    if (!hasBinaryRegImm(builder, MicroOp::MultiplySigned, 10))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A negative signed divisor divides by its magnitude, and negates the quotient. The divisor -1
// traps on the lowest dividend, and the lowest divisor has no magnitude: both keep the hardware
// divide.
SWC_TEST_BEGIN(StrengthReduction_SignedDivideNegativeConstant)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t lowest = uint64_t{1} << (getNumBits(bits) - 1);
        for (const uint64_t divisor : {static_cast<uint64_t>(-3), static_cast<uint64_t>(-8), static_cast<uint64_t>(-2), static_cast<uint64_t>(-1), lowest})
        {
            for (const MicroOp operation : {MicroOp::DivideSigned, MicroOp::ModuloSigned})
            {
                MicroBuilder builder(ctx);
                builder.emitOpBinaryRegImm(v1, ApInt(divisor & getBitsMask(bits), getNumBits(bits)), operation, bits);
                builder.emitRet();

                SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

                const bool keeps   = divisor == static_cast<uint64_t>(-1) || divisor == lowest;
                const bool negates = !keeps && operation == MicroOp::DivideSigned;
                if (countBinaryRegImmOp(builder, operation) != (keeps ? 1u : 0u) || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryReg) != (negates ? 1u : 0u))
                    return Result::Error;
            }
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// Division by zero keeps the hardware divide (and its trap).
SWC_TEST_BEGIN(StrengthReduction_DivideByZeroUnchanged)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{0}, 64), MicroOp::DivideUnsigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideUnsigned) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Narrow operand widths are not expanded.
SWC_TEST_BEGIN(StrengthReduction_NarrowDivideUnchanged)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(v1, ApInt(10, 16), MicroOp::DivideUnsigned, MicroOpBits::B16);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (countBinaryRegImmOp(builder, MicroOp::DivideUnsigned) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// add v1, 0 in one branch should be removed when the defined value is dead at the join.
SWC_TEST_BEGIN(StrengthReduction_RemoveAddZeroDeadAcrossJoin)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    const MicroLabelRef labelThen = builder.createLabel();
    const MicroLabelRef labelJoin = builder.createLabel();

    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, labelThen);
    builder.emitLoadRegImm(v1, ApInt(1, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(0, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, labelJoin);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(v1, ApInt(2, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_UnsignedMultiplyRequiresDeadFlags)
{
    for (const bool regOperand : {false, true})
    {
        for (uint32_t boundary = 0; boundary < 4; ++boundary)
        {
            MicroBuilder builder(ctx);
            if (regOperand)
                builder.emitOpBinaryRegReg(MicroReg::intReg(8), MicroReg::intReg(9), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
            else
                builder.emitOpBinaryRegImm(MicroReg::intReg(8), ApInt(3, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
            const auto multiply = builder.instructions().lastInstructionRef();
            if (boundary == 1)
                builder.placeLabel(builder.createLabel());
            if (boundary == 2)
                builder.emitSetCondReg(MicroReg::virtualIntReg(1), MicroCond::Overflow);
            if (boundary != 3)
                builder.emitCmpRegImm(MicroReg::intReg(10), ApInt(0, 64), MicroOpBits::B64);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
            const auto* inst = builder.instructions().ptr(multiply);
            if (!inst || inst->ops(builder.operands())[regOperand ? 3 : 2].microOp !=
                             (boundary == 2 ? MicroOp::MultiplyUnsigned : MicroOp::MultiplySigned))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_UnsignedPowerOfTwoKeepsBothFlagPolicies)
{
    for (uint32_t boundary = 0; boundary < 4; ++boundary)
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(MicroReg::intReg(8), ApInt(8, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
        const MicroInstrRef multiply = builder.instructions().lastInstructionRef();
        if (boundary == 1)
            builder.placeLabel(builder.createLabel());
        if (boundary == 2)
            builder.emitSetCondReg(MicroReg::virtualIntReg(1), MicroCond::Overflow);
        if (boundary != 3)
            builder.emitCmpRegImm(MicroReg::intReg(10), ApInt(0, 64), MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
        const MicroInstr* inst = builder.instructions().ptr(multiply);
        if (!inst)
            return Result::Error;
        const MicroInstrOperand* ops = inst->ops(builder.operands());
        // Neither the signed rewrite nor strength reduction may change live flags.
        if (ops[2].microOp != (boundary == 2 ? MicroOp::MultiplyUnsigned : MicroOp::ShiftLeft) ||
            ops[3].valueU64 != (boundary == 2 ? 8 : 3))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_AddSubZeroPreservesLiveResultsAndFlags)
{
    for (const MicroOp op : {MicroOp::Add, MicroOp::Subtract})
    {
        for (const bool liveResult : {false, true})
        {
            for (const bool liveFlags : {false, true})
            {
                constexpr MicroReg value = MicroReg::virtualIntReg(1);
                MicroBuilder       builder(ctx);
                builder.emitLoadRegImm(value, ApInt(17, 64), MicroOpBits::B64);
                builder.emitOpBinaryRegImm(value, ApInt(0, 64), op, MicroOpBits::B64);
                if (liveFlags)
                    builder.emitSetCondReg(MicroReg::virtualIntReg(2), MicroCond::Zero);
                if (liveResult)
                    builder.emitLoadMemReg(MicroReg::intReg(8), 0, value, MicroOpBits::B64);
                builder.emitRet();

                SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != (liveResult || liveFlags ? 1 : 0))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_PreshiftsEvenDivisorsThatNeedCorrection)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t divisor  = bits == MicroOpBits::B32 ? 14 : 1000;
        const uint64_t preShift = bits == MicroOpBits::B32 ? 1 : 3;
        for (const bool remainder : {false, true})
        {
            for (const bool liveFlags : {false, true})
            {
                const MicroReg value  = MicroReg::virtualIntReg(10);
                const MicroReg output = MicroReg::virtualIntReg(11);
                const MicroReg flags  = MicroReg::virtualIntReg(12);
                MicroBuilder   builder(ctx);
                builder.emitLoadRegReg(value, MicroReg::intReg(2), bits);
                const MicroOp operation = remainder ? MicroOp::ModuloUnsigned : MicroOp::DivideUnsigned;
                builder.emitOpBinaryRegImm(value, ApInt(divisor, getNumBits(bits)), operation, bits);
                if (liveFlags)
                {
                    builder.emitSetCondReg(flags, MicroCond::Overflow);
                    builder.emitLoadMemReg(output, 8, flags, MicroOpBits::B8);
                }
                builder.emitLoadMemReg(output, 0, value, bits);
                builder.emitRet();
                SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
                if (countBinaryRegImmOp(builder, operation) != (liveFlags ? 1u : 0u))
                    return Result::Error;
                if (liveFlags)
                    continue;
                if (!hasBinaryRegImm(builder, MicroOp::ShiftRight, preShift) ||
                    Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 0 ||
                    Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Subtract) != (remainder ? 1u : 0u))
                    return Result::Error;
                if (remainder && !hasBinaryRegImm(builder, MicroOp::MultiplySigned, divisor))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Constant signed induction ranges. Use a power-of-two
// remainder so the mask distinguishes a proved value from signed biasing.
SWC_TEST_BEGIN(StrengthReduction_ProvesFiniteSignedCounterRemainders)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t mode = 0; mode < 18; ++mode)
        {
            const MicroReg counter = MicroReg::virtualIntReg(10);
            const MicroReg work    = MicroReg::virtualIntReg(11);
            const MicroReg base    = MicroReg::virtualIntReg(12);
            const MicroReg other   = MicroReg::virtualIntReg(13);
            MicroBuilder   builder(ctx);
            const auto     loop      = builder.createLabel();
            const auto     skip      = builder.createLabel();
            const auto     exit      = builder.createLabel();
            const uint64_t signedMax = getBitsMask(bits) >> 1;
            const uint64_t seed      = mode == 1 ? getBitsMask(bits) : (mode == 2 ? signedMax - 1 : 0);
            const uint64_t limit     = mode == 2 ? signedMax : 40;
            if (mode == 14)
            {
                builder.emitCmpRegImm(other, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
            }
            if (mode == 17)
                builder.emitLoadRegReg(counter, other, bits);
            else
                builder.emitLoadRegImm(counter, ApInt(seed, getNumBits(bits)), bits);
            if (mode == 13)
            {
                builder.emitLoadLabelAddress(other, skip);
                builder.emitLoadMemReg(base, 24, other, MicroOpBits::B64);
            }
            if (mode == 10)
            {
                builder.emitCmpRegImm(counter, ApInt(limit, getNumBits(bits)), bits);
                builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, exit);
            }
            builder.placeLabel(loop);
            if (mode == 13 || mode == 14)
                builder.placeLabel(skip);
            builder.emitLoadRegReg(work, counter, mode == 15 ? MicroOpBits::B8 : bits);
            if (mode == 16)
                builder.emitLoadRegReg(work, other, bits);
            builder.emitOpBinaryRegImm(work, ApInt(8, getNumBits(bits)), MicroOp::ModuloSigned, bits);
            if (mode == 8)
            {
                builder.emitSetCondReg(other, MicroCond::Overflow);
                builder.emitLoadMemReg(base, 8, other, MicroOpBits::B8);
            }
            builder.emitLoadMemReg(base, 0, work, bits);
            if (mode == 5)
            {
                builder.emitCmpRegImm(other, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
            }
            if (mode == 6)
                builder.emitLoadRegReg(counter, other, bits);
            builder.emitOpBinaryRegImm(counter, ApInt(mode == 2 ? 2 : (mode == 3 ? 0 : (mode == 4 ? getBitsMask(bits) : 1)), getNumBits(bits)), MicroOp::Add, mode == 7 ? MicroOpBits::B8 : bits);
            if (mode == 5)
                builder.placeLabel(skip);
            if (mode == 11)
            {
                builder.emitLoadRegReg(work, counter, bits);
                builder.emitOpBinaryRegImm(work, ApInt(8, getNumBits(bits)), MicroOp::ModuloSigned, bits);
                builder.emitLoadMemReg(base, 16, work, bits);
                builder.emitOpBinaryRegImm(counter, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
            }
            if (mode == 12)
                builder.emitCmpRegReg(counter, other, bits);
            else
                builder.emitCmpRegImm(counter, ApInt(limit, getNumBits(bits)), bits);
            builder.emitJumpToLabel(mode == 9 ? MicroCond::Below : MicroCond::Less, MicroOpBits::B32, loop);
            builder.placeLabel(exit);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
            // A zero step may loop forever, but its nonnegative value cannot change.
            const bool proved = mode == 0 || mode == 3 || mode == 10 || mode == 11;
            if (hasBinaryRegImm(builder, MicroOp::And, 7) != proved)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_GuardedCountersKeepVariableStepsInRange)
{
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (uint32_t mode = 0; mode < 20; ++mode)
        {
            const MicroReg counter = MicroReg::virtualIntReg(10);
            const MicroReg inner   = MicroReg::virtualIntReg(11);
            const MicroReg limit   = MicroReg::virtualIntReg(12);
            const MicroReg cap     = MicroReg::virtualIntReg(13);
            const MicroReg other   = MicroReg::virtualIntReg(14);
            const MicroReg work    = MicroReg::virtualIntReg(15);
            const MicroReg base    = MicroReg::virtualIntReg(16);
            MicroBuilder   builder(ctx);
            const auto     outerLoop = builder.createLabel();
            const auto     innerLoop = builder.createLabel();
            const auto     matched   = builder.createLabel();
            const auto     unitStep  = builder.createLabel();
            const auto     latch     = builder.createLabel();
            const auto     exit      = builder.createLabel();
            const uint64_t signedMax = getBitsMask(bits) >> 1;
            builder.emitLoadRegMem(other, base, 8, bits);
            builder.emitLoadRegImm(counter, ApInt(mode == 1 ? getBitsMask(bits) : mode == 11 ? signedMax - 1
                                                                                             : 0,
                                                  getNumBits(bits)),
                                   bits);
            if (mode == 8)
            {
                builder.emitLoadLabelAddress(work, outerLoop);
                builder.emitLoadMemReg(base, 24, work, MicroOpBits::B64);
            }
            if (mode == 14)
            {
                builder.emitCmpRegImm(other, ApInt(7, getNumBits(bits)), bits);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, unitStep);
            }
            builder.placeLabel(outerLoop);
            MicroReg tested = counter;
            if (mode >= 10 && mode <= 13)
            {
                builder.emitLoadRegReg(work, counter, bits);
                builder.emitOpBinaryRegImm(work, ApInt(4, getNumBits(bits)), MicroOp::Add, bits);
                tested = work;
            }
            builder.emitCmpRegImm(tested, ApInt(mode == 2 || mode == 11 || mode == 12 || mode == 13 ? signedMax : 40, getNumBits(bits)), bits);
            builder.emitJumpToLabel(mode == 10 ? MicroCond::Greater : MicroCond::GreaterOrEqual, MicroOpBits::B32, exit);
            builder.emitClearReg(inner, bits);
            builder.emitLoadRegReg(limit, other, bits);
            builder.emitLoadRegImm(cap, ApInt(mode == 2 ? 2 : mode == 11 || mode == 12 ? 1
                                                          : mode == 16                 ? 0
                                                                                       : 8,
                                              getNumBits(bits)),
                                   bits);
            builder.emitCmpRegReg(limit, cap, bits);
            builder.emitLoadCondRegReg(limit, cap, mode == 3 ? MicroCond::Less : mode == 18 ? MicroCond::Above
                                                                                            : MicroCond::Greater,
                                       bits);
            builder.placeLabel(innerLoop);
            builder.emitCmpRegReg(inner, limit, bits);
            builder.emitJumpToLabel(mode == 4 ? MicroCond::AboveOrEqual : MicroCond::GreaterOrEqual, MicroOpBits::B32, matched);
            builder.emitCmpRegImm(other, ApInt(3, getNumBits(bits)), bits);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, matched);
            builder.emitOpBinaryRegImm(inner, ApInt(1, getNumBits(bits)), MicroOp::Add, mode == 5 ? MicroOpBits::B8 : bits);
            if (mode == 17)
                builder.emitOpBinaryRegImm(inner, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, innerLoop);
            builder.placeLabel(matched);
            if (mode == 15)
            {
                builder.emitCmpRegImm(other, ApInt(5, getNumBits(bits)), bits);
                builder.emitLoadCondRegReg(inner, other, MicroCond::Equal, bits);
            }
            builder.emitLoadRegReg(work, counter, mode == 9 ? MicroOpBits::B8 : bits);
            builder.emitOpBinaryRegImm(work, ApInt(8, getNumBits(bits)), MicroOp::ModuloSigned, bits);
            if (mode == 6)
                builder.emitSetCondReg(cap, MicroCond::Overflow);
            builder.emitLoadMemReg(base, 0, work, bits);
            builder.emitCmpRegImm(other, ApInt(0, getNumBits(bits)), bits);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, unitStep);
            if (mode == 7)
                builder.emitOpUnaryReg(inner, MicroOp::Negate, bits);
            builder.emitOpBinaryRegReg(counter, inner, MicroOp::Add, bits);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, latch);
            builder.placeLabel(unitStep);
            builder.emitOpBinaryRegImm(counter, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
            builder.placeLabel(latch);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, outerLoop);
            builder.placeLabel(exit);
            if (mode == 19)
                builder.emitJumpReg(other);
            builder.emitRet();
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
            if (hasBinaryRegImm(builder, MicroOp::And, 7) != (mode == 0 || mode == 10 || mode == 12))
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_GuardedRangeSumsNeedBoundsAndNoWrap)
{
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (uint32_t scenario = 0; scenario < 37; ++scenario)
        {
            const uint32_t mode     = scenario < 30 ? scenario % 15 : 0;
            const bool     rotated  = scenario >= 15;
            const MicroReg counter  = MicroReg::virtualIntReg(10);
            const MicroReg inner    = MicroReg::virtualIntReg(11);
            const MicroReg limit    = MicroReg::virtualIntReg(12);
            const MicroReg amount   = MicroReg::virtualIntReg(13);
            const MicroReg previous = MicroReg::virtualIntReg(14);
            const MicroReg other    = MicroReg::virtualIntReg(15);
            const MicroReg work     = MicroReg::virtualIntReg(16);
            const MicroReg base     = MicroReg::virtualIntReg(17);
            MicroBuilder   builder(ctx);
            const auto     outerLoop = builder.createLabel();
            const auto     innerLoop = builder.createLabel();
            const auto     next      = builder.createLabel();
            const auto     exit      = builder.createLabel();
            const uint64_t signedMax = getBitsMask(bits) >> 1;
            const bool     large     = mode == 3 || mode == 4 || scenario == 34;
            builder.emitLoadRegImm(counter, ApInt(scenario == 34 ? signedMax - 1600 : large ? signedMax - 16
                                                                                            : 0,
                                                  getNumBits(bits)),
                                   bits);
            builder.emitClearReg(previous, bits);
            builder.emitLoadRegMem(other, base, 8, bits);
            builder.placeLabel(outerLoop);
            builder.emitCmpRegImm(counter, ApInt(scenario == 34 ? signedMax - 1400 : large ? signedMax - 8
                                                                                           : 40,
                                                 getNumBits(bits)),
                                  bits);
            builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, exit);
            if (mode == 1)
                builder.emitLoadRegReg(amount, other, bits);
            else if (mode == 13)
                builder.emitLoadSignedExtendRegMem(amount, base, 16, bits, MicroOpBits::B8);
            else
                builder.emitLoadZeroExtendRegMem(amount, base, 16, bits, MicroOpBits::B8);
            if (mode == 4)
                builder.emitClearReg(amount, bits);
            if (mode == 10)
            {
                builder.emitCmpRegReg(amount, previous, bits);
                builder.emitLoadCondRegReg(previous, amount, MicroCond::Greater, bits);
                builder.emitLoadRegReg(amount, previous, bits);
            }
            if (mode == 11)
            {
                builder.emitOpBinaryRegReg(previous, amount, MicroOp::Add, bits);
                builder.emitLoadRegReg(amount, previous, bits);
            }
            if (mode == 14 || scenario >= 34)
                builder.emitLoadAddressAmcRegMem(limit, bits, counter, amount, 8, scenario == 35 ? UINT64_MAX : scenario == 36 ? signedMax
                                                                                                                               : 0,
                                                 bits);
            else
            {
                builder.emitLoadRegReg(limit, counter, bits);
                builder.emitOpBinaryRegReg(limit, amount, MicroOp::Add, bits);
            }
            if (mode == 8 || mode == 9 || mode == 12)
            {
                if (mode == 9)
                    builder.emitLoadRegReg(work, other, bits);
                else
                    builder.emitLoadRegImm(work, ApInt(mode == 12 ? getBitsMask(bits) : 40, getNumBits(bits)), bits);
                builder.emitCmpRegImm(other, ApInt(0, getNumBits(bits)), bits);
                builder.emitLoadCondRegReg(limit, work, MicroCond::Equal, bits);
            }
            if (scenario == 31)
                builder.emitLoadRegImm(inner, ApInt(signedMax, getNumBits(bits)), bits);
            else if (mode == 2)
                builder.emitLoadRegImm(inner, ApInt(getBitsMask(bits), getNumBits(bits)), bits);
            else if (mode == 7)
                builder.emitLoadRegReg(inner, counter, MicroOpBits::B8);
            else
                builder.emitLoadAddressRegMem(inner, counter, mode == 4 ? 32 : 1, bits);
            if (rotated)
            {
                builder.emitCmpRegReg(inner, limit, bits);
                builder.emitJumpToLabel(mode == 5 ? MicroCond::AboveOrEqual : MicroCond::GreaterOrEqual, MicroOpBits::B32, next);
            }
            builder.placeLabel(innerLoop);
            if (!rotated)
            {
                builder.emitCmpRegReg(inner, limit, bits);
                builder.emitJumpToLabel(mode == 5 ? MicroCond::AboveOrEqual : MicroCond::GreaterOrEqual, MicroOpBits::B32, next);
            }
            builder.emitLoadRegReg(work, inner, bits);
            builder.emitOpBinaryRegImm(work, ApInt(8, getNumBits(bits)), MicroOp::ModuloSigned, bits);
            if (mode == 6)
                builder.emitSetCondReg(amount, MicroCond::Overflow);
            builder.emitLoadMemReg(base, 0, work, bits);
            if (scenario == 30)
                builder.emitLoadRegReg(other, inner, bits);
            builder.emitOpBinaryRegImm(inner, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
            if (scenario == 32)
                builder.emitOpBinaryRegImm(inner, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
            if (rotated)
            {
                if (scenario == 33)
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, innerLoop);
                else
                {
                    builder.emitCmpRegReg(scenario == 30 ? other : inner, limit, bits);
                    builder.emitJumpToLabel(mode == 5 ? MicroCond::Below : MicroCond::Less, MicroOpBits::B32, innerLoop);
                }
            }
            else
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, innerLoop);
            builder.placeLabel(next);
            builder.emitOpBinaryRegImm(counter, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, outerLoop);
            builder.placeLabel(exit);
            builder.emitRet();
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
            const bool proved = scenario < 30 && (mode == 0 || mode == 8 || mode == 10 || mode == 12 || mode == 14);
            if (hasBinaryRegImm(builder, MicroOp::And, 7) != proved)
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(StrengthReduction_UsesFiniteCounterPrecisionForDivision)
{
    struct Case
    {
        uint64_t seed;
        uint64_t limit;
        uint64_t divisor;
    };
    constexpr Case cases[] = {
        {0, 40, 7},
        {0, 40, 1000},
        {0, uint64_t{UINT32_MAX} + 32, 7},
        {0, 40, uint64_t{UINT32_MAX} + 2},
        {uint64_t{UINT32_MAX} - 96, uint64_t{UINT32_MAX} - 32, uint64_t{UINT32_MAX} - 64},
    };
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const Case& test : cases)
        {
            if (bits == MicroOpBits::B32 && std::max({test.seed, test.limit, test.divisor}) > INT32_MAX)
                continue;
            for (const bool remainder : {false, true})
            {
                const MicroReg counter = MicroReg::virtualIntReg(10);
                const MicroReg work    = MicroReg::virtualIntReg(11);
                const MicroReg output  = MicroReg::virtualIntReg(12);
                MicroBuilder   builder(ctx);
                const auto     loop = builder.createLabel();
                builder.emitLoadRegImm(counter, ApInt(test.seed, getNumBits(bits)), bits);
                builder.placeLabel(loop);
                builder.emitLoadRegReg(work, counter, bits);
                builder.emitOpBinaryRegImm(work, ApInt(test.divisor, getNumBits(bits)), remainder ? MicroOp::ModuloSigned : MicroOp::DivideSigned, bits);
                builder.emitLoadMemReg(output, 0, work, bits);
                builder.emitOpBinaryRegImm(counter, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
                builder.emitCmpRegImm(counter, ApInt(test.limit, getNumBits(bits)), bits);
                builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, loop);
                builder.emitRet();

                SWC_RESULT(Backend::Unittest::runMicroPass<MicroStrengthReductionPass>(builder));
                const uint32_t wide = test.limit > UINT32_MAX && test.divisor <= test.limit ? 1u : 0u;
                if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighSigned) != 0 ||
                    Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyHighUnsigned) != wide)
                    return Result::Error;
                if (test.divisor > test.limit)
                {
                    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplySigned) != 0 ||
                        Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::MultiplyUnsigned) != 0)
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

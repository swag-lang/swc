#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/Passes/Pass.BranchSimplify.h"
#include "Backend/Micro/Passes/Pass.Legalize.h"
#include "Backend/Micro/Passes/Pass.PrologEpilog.h"
#include "Backend/Micro/Passes/Pass.RegisterAllocation.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_STEP_BITS   = 0x3C23D70A; // 0.01f
    constexpr uint32_t K_DAMP_BITS   = 0x3F666666; // 0.9f
    constexpr uint32_t K_SIGN_BITS   = 0x80000000;
    constexpr uint32_t K_QNAN_BITS   = 0x7FC00001;
    constexpr uint32_t K_NEG_NAN     = 0xFFC00002;
    constexpr uint32_t K_NEG_ZERO    = 0x80000000;
    constexpr uint32_t K_DENORMAL    = 0x00000003;
    constexpr uint32_t K_POS_INF     = 0x7F800000;
    constexpr uint32_t K_ONE_BITS    = 0x3F800000;
    constexpr uint32_t K_MINUS_ONE   = 0xBF800000;
    constexpr uint32_t K_HALF_BITS   = 0x3F000000;
    constexpr uint32_t K_CANCEL_BITS = 0x3C23D70A; // 0.01f: with vy = 0, y + (vy - 0.01) is exactly +0

    enum class ArmShape : uint8_t
    {
        Canonical,      // the arm rewrites two locations the block stored
        ForeignStore,   // a store through another pointer follows the block's stores
        UnstoredTarget, // the arm writes a location the block never wrote
        ArmValueLive,   // a register the arm defines is read after the join
        ValueRedefined, // the block redefines a stored value after storing it
    };

    MicroReg dataReg()
    {
        return CallConv::get(CallConvKind::C).intArgRegs[0];
    }

    // f[0] = y, f[1] = vy, f[2] = a, f[3] = spare, f[4..6] = 0.01, 0.9, sign:
    //
    //     vy = f[1] - 0.01; f[1] = vy
    //     y  = f[0] + vy;   f[0] = y
    //     a  = f[2]
    //     cmp a, y ; j<cond> join
    //     f[0] = f[0] ^ sign
    //     f[1] = f[1] * 0.9
    //   join:
    void buildParticleStep(MicroBuilder& builder, MicroCond cond, ArmShape shape)
    {
        const MicroReg data  = dataReg();
        const MicroReg other = MicroReg::virtualIntReg(1);
        const MicroReg step  = MicroReg::virtualFloatReg(1);
        const MicroReg damp  = MicroReg::virtualFloatReg(2);
        const MicroReg sign  = MicroReg::virtualFloatReg(3);
        const MicroReg vy    = MicroReg::virtualFloatReg(4);
        const MicroReg y     = MicroReg::virtualFloatReg(5);
        const MicroReg a     = MicroReg::virtualFloatReg(6);
        const MicroReg t1    = MicroReg::virtualFloatReg(7);
        const MicroReg t2    = MicroReg::virtualFloatReg(8);

        const MicroLabelRef join = builder.createLabel();
        builder.emitLoadRegMem(step, data, 16, MicroOpBits::B32);
        builder.emitLoadRegMem(damp, data, 20, MicroOpBits::B32);
        builder.emitLoadRegMem(sign, data, 24, MicroOpBits::B32);
        builder.emitLoadRegReg(other, data, MicroOpBits::B64);

        builder.emitLoadRegMem(vy, data, 4, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(vy, step, MicroOp::FloatSubtract, MicroOpBits::B32);
        builder.emitLoadMemReg(data, 4, vy, MicroOpBits::B32);
        builder.emitLoadRegMem(y, data, 0, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(y, vy, MicroOp::FloatAdd, MicroOpBits::B32);
        builder.emitLoadMemReg(data, 0, y, MicroOpBits::B32);
        if (shape == ArmShape::ForeignStore)
            builder.emitLoadMemReg(other, 12, y, MicroOpBits::B32);
        if (shape == ArmShape::ValueRedefined)
            builder.emitOpBinaryRegReg(vy, step, MicroOp::FloatAdd, MicroOpBits::B32);
        builder.emitLoadRegMem(a, data, 8, MicroOpBits::B32);
        builder.emitCmpRegReg(a, y, MicroOpBits::B32);
        builder.emitJumpToLabel(cond, MicroOpBits::B32, join);

        builder.emitLoadRegMem(t1, data, 0, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(t1, sign, MicroOp::FloatXor, MicroOpBits::B32);
        builder.emitLoadMemReg(data, 0, t1, MicroOpBits::B32);
        builder.emitLoadRegMem(t2, data, 4, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(t2, damp, MicroOp::FloatMultiply, MicroOpBits::B32);
        builder.emitLoadMemReg(data, shape == ArmShape::UnstoredTarget ? 12 : 4, t2, MicroOpBits::B32);
        builder.placeLabel(join);
        if (shape == ArmShape::ArmValueLive)
            builder.emitLoadMemReg(data, 12, t1, MicroOpBits::B32);
        builder.emitRet();
    }

    // The same step in a loop of f[7] iterations. The compare reads a = f[2] against the
    // stored y, which changes on every iteration, or against limit = f[3], loaded once before
    // the loop, which makes the condition loop-invariant.
    void buildParticleLoop(MicroBuilder& builder, MicroCond cond, bool invariant)
    {
        const MicroReg data  = dataReg();
        const MicroReg count = MicroReg::virtualIntReg(1);
        const MicroReg step  = MicroReg::virtualFloatReg(1);
        const MicroReg damp  = MicroReg::virtualFloatReg(2);
        const MicroReg sign  = MicroReg::virtualFloatReg(3);
        const MicroReg vy    = MicroReg::virtualFloatReg(4);
        const MicroReg y     = MicroReg::virtualFloatReg(5);
        const MicroReg a     = MicroReg::virtualFloatReg(6);
        const MicroReg t1    = MicroReg::virtualFloatReg(7);
        const MicroReg t2    = MicroReg::virtualFloatReg(8);
        const MicroReg limit = MicroReg::virtualFloatReg(9);

        const MicroLabelRef top  = builder.createLabel();
        const MicroLabelRef join = builder.createLabel();
        builder.emitLoadRegMem(step, data, 16, MicroOpBits::B32);
        builder.emitLoadRegMem(damp, data, 20, MicroOpBits::B32);
        builder.emitLoadRegMem(sign, data, 24, MicroOpBits::B32);
        builder.emitLoadRegMem(a, data, 8, MicroOpBits::B32);
        builder.emitLoadRegMem(limit, data, 12, MicroOpBits::B32);
        builder.emitLoadRegMem(count, data, 28, MicroOpBits::B32);
        builder.placeLabel(top);

        builder.emitLoadRegMem(vy, data, 4, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(vy, step, MicroOp::FloatSubtract, MicroOpBits::B32);
        builder.emitLoadMemReg(data, 4, vy, MicroOpBits::B32);
        builder.emitLoadRegMem(y, data, 0, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(y, vy, MicroOp::FloatAdd, MicroOpBits::B32);
        builder.emitLoadMemReg(data, 0, y, MicroOpBits::B32);
        builder.emitCmpRegReg(a, invariant ? limit : y, MicroOpBits::B32);
        builder.emitJumpToLabel(cond, MicroOpBits::B32, join);

        builder.emitLoadRegMem(t1, data, 0, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(t1, sign, MicroOp::FloatXor, MicroOpBits::B32);
        builder.emitLoadMemReg(data, 0, t1, MicroOpBits::B32);
        builder.emitLoadRegMem(t2, data, 4, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(t2, damp, MicroOp::FloatMultiply, MicroOpBits::B32);
        builder.emitLoadMemReg(data, 4, t2, MicroOpBits::B32);
        builder.placeLabel(join);
        builder.emitOpBinaryRegImm(count, ApInt(1, 32), MicroOp::Subtract, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, top);
        builder.emitRet();
    }

    uint32_t countConditionalJumps(const MicroBuilder& builder)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.op == MicroInstrOpcode::JumpCond ? inst.ops(builder.operands()) : nullptr;
            if (ops && ops[0].cpuCond != MicroCond::Unconditional)
                ++count;
        }
        return count;
    }

    uint32_t countBlends(const MicroBuilder& builder)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.op == MicroInstrOpcode::OpTernaryRegRegReg ? inst.ops(builder.operands()) : nullptr;
            if (ops && ops[4].microOp == MicroOp::VecBlendVB)
                ++count;
        }
        return count;
    }

    float bitsToFloat(uint32_t bits)
    {
        return std::bit_cast<float>(bits);
    }

    uint32_t floatToBits(float value)
    {
        return std::bit_cast<uint32_t>(value);
    }

    // The flags of `comiss a, b` and the jump they decide.
    bool jumpTaken(MicroCond cond, float a, float b)
    {
        const bool unordered = std::isnan(a) || std::isnan(b);
        const bool zf        = unordered || a == b;
        const bool cf        = unordered || a < b;
        switch (cond)
        {
            case MicroCond::BelowOrEqual: return cf || zf;
            case MicroCond::Below: return cf;
            case MicroCond::Above: return !cf && !zf;
            case MicroCond::AboveOrEqual: return !cf;
            case MicroCond::Equal: return zf;
            case MicroCond::NotEqual: return !zf;
            default: return false;
        }
    }

    void referenceStep(uint32_t* f, MicroCond cond)
    {
        // volatile keeps the host compiler from contracting or reordering the float steps.
        volatile float vy = bitsToFloat(f[1]) - bitsToFloat(K_STEP_BITS);
        f[1]              = floatToBits(vy);
        volatile float y  = bitsToFloat(f[0]) + vy;
        f[0]              = floatToBits(y);
        if (jumpTaken(cond, bitsToFloat(f[2]), y))
            return;
        f[0] ^= K_SIGN_BITS;
        volatile float damped = bitsToFloat(f[1]) * bitsToFloat(K_DAMP_BITS);
        f[1]                  = floatToBits(damped);
    }

    Result runStep(TaskContext& ctx, MicroCond cond, bool convert, uint32_t* f)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        builder.setBackendBuildCfg(config);
        buildParticleStep(builder, cond, ArmShape::Canonical);
        if (convert)
        {
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder, &encoder, CallConvKind::C));
            if (countConditionalJumps(builder) != 0 || countBlends(builder) != 1)
                return Result::Error;
        }
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLegalizePass>(builder, &encoder, CallConvKind::C));
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroRegisterAllocationPass>(builder, &encoder, CallConvKind::C));
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroPrologEpilogPass>(builder, &encoder, CallConvKind::C));

        uint64_t values[4];
        std::memcpy(values, f, sizeof(values));
        SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
        std::memcpy(f, values, sizeof(values));
        return Result::Continue;
    }

    Result runLoop(TaskContext& ctx, MicroCond cond, bool convert, uint32_t* f)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        builder.setBackendBuildCfg(config);
        buildParticleLoop(builder, cond, true);
        if (convert)
        {
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder, &encoder, CallConvKind::C));
            if (countConditionalJumps(builder) != 2 || countBlends(builder) != 0)
                return Result::Error;
        }
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLegalizePass>(builder, &encoder, CallConvKind::C));
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroRegisterAllocationPass>(builder, &encoder, CallConvKind::C));
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroPrologEpilogPass>(builder, &encoder, CallConvKind::C));

        uint64_t values[4];
        std::memcpy(values, f, sizeof(values));
        SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
        std::memcpy(f, values, sizeof(values));
        return Result::Continue;
    }
}

// The arm's two stores become selects; the block's stores of the same locations go. The sign
// flip of y selects through `y ^ (sign & mask)`, the damped vy through a blend.
SWC_TEST_BEGIN(BranchSimplify_ConvertsFloatStoreTriangleToSelects)
{
    MicroBuilder builder(ctx);
    buildParticleStep(builder, MicroCond::BelowOrEqual, ArmShape::Canonical);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    if (countConditionalJumps(builder) != 0 || countBlends(builder) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 2)
        return Result::Error;
    // The arm reads the stored values from their registers, not from memory.
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 6)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Each shape whose memory or register proof fails keeps its branch.
SWC_TEST_BEGIN(BranchSimplify_KeepsFloatStoreTriangleWithoutProof)
{
    for (const ArmShape shape : {ArmShape::ForeignStore, ArmShape::UnstoredTarget, ArmShape::ArmValueLive, ArmShape::ValueRedefined})
    {
        MicroBuilder builder(ctx);
        buildParticleStep(builder, MicroCond::BelowOrEqual, shape);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        if (countConditionalJumps(builder) != 1 || countBlends(builder) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The selects keep every bit of the value the branch would have left: each jump condition,
// both orders around zero, signed zeros, infinities, denormals, and NaNs on either side.
SWC_TEST_BEGIN(BranchSimplify_FloatStoreSelectsMatchTheBranch)
{
    static constexpr MicroCond CONDITIONS[] = {MicroCond::BelowOrEqual, MicroCond::Below, MicroCond::Above, MicroCond::AboveOrEqual, MicroCond::Equal, MicroCond::NotEqual};
    static constexpr uint32_t  INPUTS[]     = {0, K_NEG_ZERO, K_ONE_BITS, K_MINUS_ONE, K_HALF_BITS, K_QNAN_BITS, K_NEG_NAN, K_DENORMAL, K_POS_INF, K_CANCEL_BITS};
    for (const MicroCond cond : CONDITIONS)
    {
        for (const uint32_t y : INPUTS)
        {
            for (const uint32_t vy : {uint32_t{0}, K_NEG_ZERO, K_MINUS_ONE, K_QNAN_BITS})
            {
                for (const uint32_t a : {uint32_t{0}, K_NEG_ZERO, K_HALF_BITS, K_QNAN_BITS})
                {
                    uint32_t expected[8] = {y, vy, a, 0, K_STEP_BITS, K_DAMP_BITS, K_SIGN_BITS, 0};
                    uint32_t branchy[8]  = {y, vy, a, 0, K_STEP_BITS, K_DAMP_BITS, K_SIGN_BITS, 0};
                    uint32_t selected[8] = {y, vy, a, 0, K_STEP_BITS, K_DAMP_BITS, K_SIGN_BITS, 0};
                    referenceStep(expected, cond);
                    SWC_RESULT(runStep(ctx, cond, false, branchy));
                    SWC_RESULT(runStep(ctx, cond, true, selected));
                    // Which NaN payload an operation passes on is the hardware's choice, made
                    // the same way on both machine paths but not by the host reference.
                    const bool nanInput = std::isnan(bitsToFloat(y)) || std::isnan(bitsToFloat(vy));
                    if (std::memcmp(branchy, selected, sizeof(branchy)) != 0 || (!nanInput && std::memcmp(expected, branchy, sizeof(expected)) != 0))
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A condition that changes on every iteration of the loop keeps the select.
SWC_TEST_BEGIN(BranchSimplify_KeepsFloatStoreSelectForLoopVaryingCondition)
{
    MicroBuilder builder(ctx);
    buildParticleLoop(builder, MicroCond::BelowOrEqual, false);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    if (countConditionalJumps(builder) != 1 || countBlends(builder) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A loop-invariant condition predicts, so no select forms: the branch stays, the arm reads
// the stored values from their registers and stores each location once, and the block's
// two stores move to the path that skips the arm.
SWC_TEST_BEGIN(BranchSimplify_SinksFloatStoresUnderLoopInvariantCondition)
{
    MicroBuilder builder(ctx);
    buildParticleLoop(builder, MicroCond::BelowOrEqual, true);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    if (countConditionalJumps(builder) != 2 || countBlends(builder) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpTernaryRegRegRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 4)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The sunk stores leave every bit the branch would have left, on either outcome of the
// invariant condition, unordered operands included.
SWC_TEST_BEGIN(BranchSimplify_SunkFloatStoresMatchTheBranch)
{
    static constexpr MicroCond CONDITIONS[] = {MicroCond::BelowOrEqual, MicroCond::Below, MicroCond::Above, MicroCond::AboveOrEqual, MicroCond::Equal, MicroCond::NotEqual};
    for (const MicroCond cond : CONDITIONS)
    {
        for (const uint32_t a : {uint32_t{0}, K_NEG_ZERO, K_HALF_BITS, K_MINUS_ONE, K_QNAN_BITS})
        {
            for (const uint32_t y : {uint32_t{0}, K_ONE_BITS, K_MINUS_ONE, K_NEG_NAN})
            {
                uint32_t branchy[8] = {y, K_HALF_BITS, a, 0, K_STEP_BITS, K_DAMP_BITS, K_SIGN_BITS, 3};
                uint32_t sunk[8]    = {y, K_HALF_BITS, a, 0, K_STEP_BITS, K_DAMP_BITS, K_SIGN_BITS, 3};
                SWC_RESULT(runLoop(ctx, cond, false, branchy));
                SWC_RESULT(runLoop(ctx, cond, true, sunk));
                if (std::memcmp(branchy, sunk, sizeof(branchy)) != 0)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

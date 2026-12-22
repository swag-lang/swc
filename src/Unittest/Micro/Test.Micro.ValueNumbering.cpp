#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.ValueNumbering.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runValueNumberingPass(MicroBuilder& builder, const SymbolFunction* function = nullptr)
    {
        MicroValueNumberingPass pass;
        MicroPassManager        passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind      = CallConvKind::Swag;
        passContext.sanitizerFunction = function;
        return builder.runPasses(passManager, nullptr, passContext);
    }
}

SWC_TEST_BEGIN(ValueNumbering_EmptyStreamIsUnchanged)
{
    MicroBuilder builder(ctx);
    SWC_RESULT(runValueNumberingPass(builder));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Two identical adds on the same values: the second becomes a plain copy.
SWC_TEST_BEGIN(ValueNumbering_DedupIdenticalCompute)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg v1 = MicroReg::virtualIntReg(12);
    const MicroReg v2 = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vA, ApInt(5, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vB, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(v1, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, vB, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(v2, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v2, vB, MicroOp::Add, MicroOpBits::B64);
    // Redefine the flags so dropping the duplicate's definition is provably
    // safe before the terminator boundary.
    builder.emitOpBinaryRegImm(v2, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The address of one element of an array of wide structs, `&[index*4]` before its base is
// added, is built once per straight line; across a call the index is rebuilt instead of kept.
SWC_TEST_BEGIN(ValueNumbering_SharesAnIndexProductWithoutBaseUntilACall)
{
    for (const uint32_t mode : {0u, 1u})
    {
        const MicroReg vIndex  = MicroReg::virtualIntReg(10);
        const MicroReg vFirst  = MicroReg::virtualIntReg(11);
        const MicroReg vSecond = MicroReg::virtualIntReg(12);
        MicroBuilder   builder(ctx);

        builder.emitLoadRegMem(vIndex, MicroReg::intReg(1), 0, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(vFirst, MicroOpBits::B64, MicroReg::noBase(), vIndex, 4, 0, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(1), 8, vFirst, MicroOpBits::B64);
        if (mode == 1)
            builder.emitCallReg(MicroReg::intReg(3), CallConvKind::Swag, 0, 0);
        builder.emitLoadAddressAmcRegMem(vSecond, MicroOpBits::B64, MicroReg::noBase(), vIndex, 4, 0, MicroOpBits::B64);
        const MicroInstrRef repeated = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(MicroReg::intReg(1), 16, vSecond, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runValueNumberingPass(builder));

        const bool shared = mode == 0;
        if (builder.instructions().ptr(repeated)->op != (shared ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadAddrAmcRegMem))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_DistinctShaMessageWordsAreNotUnified)
{
    constexpr MicroReg seedA  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg seedB  = MicroReg::virtualFloatReg(2);
    constexpr MicroReg left   = MicroReg::virtualFloatReg(3);
    constexpr MicroReg right  = MicroReg::virtualFloatReg(4);
    constexpr MicroReg result = MicroReg::virtualFloatReg(5);
    constexpr MicroReg other  = MicroReg::virtualFloatReg(6);
    constexpr MicroReg words  = MicroReg::floatReg(0);
    constexpr MicroReg input  = MicroReg::intReg(2);
    constexpr MicroReg output = MicroReg::intReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadVecRegMem(seedA, input, 0, MicroOpBits::B128);
    builder.emitLoadVecRegMem(seedB, input, 16, MicroOpBits::B128);
    builder.emitLoadVecRegMem(left, input, 32, MicroOpBits::B128);
    builder.emitLoadVecRegMem(right, input, 48, MicroOpBits::B128);
    builder.emitLoadRegReg(words, left, MicroOpBits::B128);
    builder.emitLoadRegReg(result, seedA, MicroOpBits::B128);
    builder.emitOpBinaryRegReg(result, seedB, MicroOp::VecSha256Rounds2, MicroOpBits::B128);
    builder.emitLoadRegReg(words, right, MicroOpBits::B128);
    builder.emitLoadRegReg(other, seedA, MicroOpBits::B128);
    builder.emitOpBinaryRegReg(other, seedB, MicroOp::VecSha256Rounds2, MicroOpBits::B128);
    builder.emitStoreVecMemReg(output, 0, result, MicroOpBits::B128);
    builder.emitStoreVecMemReg(output, 16, other, MicroOpBits::B128);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));
    return Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::VecSha256Rounds2) == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `n % k` then `n / k`: one high multiply of `n`, its result overwritten in place
// before the second. The first result is kept in a register of its own and the
// second multiply becomes a copy of it. A cheap operation in the same position
// stays: keeping it would cost a register for nothing.
SWC_TEST_BEGIN(ValueNumbering_KeepsAnOverwrittenHighMultiplyForItsRepeat)
{
    for (const MicroOp op : {MicroOp::MultiplyHighUnsigned, MicroOp::Add})
    {
        const MicroReg vN  = MicroReg::virtualIntReg(10);
        const MicroReg vC1 = MicroReg::virtualIntReg(11);
        const MicroReg vC2 = MicroReg::virtualIntReg(12);
        const MicroReg v1  = MicroReg::virtualIntReg(13);
        const MicroReg v2  = MicroReg::virtualIntReg(14);
        MicroBuilder   builder(ctx);

        builder.emitLoadRegMem(vN, MicroReg::intReg(1), 0, MicroOpBits::B64);
        builder.emitLoadRegImm(vC1, ApInt(0x4EC4EC4EC4EC4EC5, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(v1, vN, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(v1, vC1, op, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::ShiftRight, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(1), 8, v1, MicroOpBits::B64);
        builder.emitLoadRegImm(vC2, ApInt(0x4EC4EC4EC4EC4EC5, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(v2, vN, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(v2, vC2, op, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(v2, ApInt(3, 64), MicroOp::ShiftRight, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(1), 16, v2, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runValueNumberingPass(builder));

        const bool kept = op == MicroOp::MultiplyHighUnsigned;
        if (Backend::Unittest::countBinaryRegRegOp(builder, op) != (kept ? 1u : 2u))
            return Result::Error;
        if (!kept)
            continue;

        // The kept copy follows the multiply directly, and the repeat reads it.
        MicroReg keptReg;
        bool     afterMultiply = false;
        bool     repeatReads   = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (afterMultiply)
            {
                if (inst.op != MicroInstrOpcode::LoadRegReg || ops[1].reg != v1)
                    return Result::Error;
                keptReg       = ops[0].reg;
                afterMultiply = false;
            }
            else if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[3].microOp == op)
                afterMultiply = true;
            else if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == v2 && keptReg.isValid() && ops[1].reg == keptReg)
                repeatReads = true;
        }
        if (!repeatReads)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// Different right-hand values: both adds must stay.
SWC_TEST_BEGIN(ValueNumbering_KeepsDifferentInputs)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg vC = MicroReg::virtualIntReg(12);
    const MicroReg v1 = MicroReg::virtualIntReg(13);
    const MicroReg v2 = MicroReg::virtualIntReg(14);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vA, ApInt(5, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vB, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vC, ApInt(9, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(v1, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, vB, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(v2, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v2, vC, MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The duplicate compute feeds a conditional jump: dropping its flag
// definition would change the branch, so it must stay.
SWC_TEST_BEGIN(ValueNumbering_KeepsComputeWithLiveFlags)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg v1 = MicroReg::virtualIntReg(12);
    const MicroReg v2 = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    const MicroLabelRef done = builder.createLabel();

    builder.emitLoadRegImm(vA, ApInt(5, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vB, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(v1, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, vB, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(v2, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v2, vB, MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, done);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The duplicate's flags cross a jump and a label but are redefined by a
// compare on every path before any read: the duplicate becomes a copy.
SWC_TEST_BEGIN(ValueNumbering_DedupComputeWithFlagsDeadAcrossLabel)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg v1 = MicroReg::virtualIntReg(12);
    const MicroReg v2 = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    const MicroLabelRef next = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();

    builder.emitLoadRegImm(vA, ApInt(5, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vB, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(v1, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, vB, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(v2, vA, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v2, vB, MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, next);
    builder.placeLabel(next);
    builder.emitCmpRegImm(v2, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, done);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Two identical address computations collapse into one lea plus a copy.
SWC_TEST_BEGIN(ValueNumbering_DedupLoadAddress)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg v1    = MicroReg::virtualIntReg(11);
    const MicroReg v2    = MicroReg::virtualIntReg(12);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadAddressRegMem(v1, vBase, 0x40, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(v2, vBase, 0x40, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The first result's register is overwritten before the duplicate, so the
// duplicate cannot be rewritten into a copy of it.
SWC_TEST_BEGIN(ValueNumbering_KeepsComputeWhenSourceClobbered)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg v1    = MicroReg::virtualIntReg(11);
    const MicroReg v2    = MicroReg::virtualIntReg(12);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadAddressRegMem(v1, vBase, 0x40, MicroOpBits::B64);
    builder.emitLoadRegImm(v1, ApInt(0, 64), MicroOpBits::B64); // clobber the first result
    builder.emitLoadAddressRegMem(v2, vBase, 0x40, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Two loads of one indexed address with nothing written in between: the
// second becomes a copy of the first.
SWC_TEST_BEGIN(ValueNumbering_DedupRepeatedLoad)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg vIdx  = MicroReg::virtualIntReg(11);
    const MicroReg v1    = MicroReg::virtualIntReg(12);
    const MicroReg v2    = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vIdx, ApInt(3, 64), MicroOpBits::B64);
    builder.emitLoadAmcRegMem(v1, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(v2, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The same for a plain base+offset load, which mem2reg left in memory.
SWC_TEST_BEGIN(ValueNumbering_DedupRepeatedFieldLoad)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg v1    = MicroReg::virtualIntReg(12);
    const MicroReg v2    = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(v1, vBase, 8, MicroOpBits::B64);
    builder.emitLoadRegMem(v2, vBase, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A store in between may have changed the cell, whatever it wrote through:
// both loads stay.
SWC_TEST_BEGIN(ValueNumbering_KeepsLoadAcrossStore)
{
    const MicroReg vBase  = MicroReg::virtualIntReg(10);
    const MicroReg vIdx   = MicroReg::virtualIntReg(11);
    const MicroReg v1     = MicroReg::virtualIntReg(12);
    const MicroReg v2     = MicroReg::virtualIntReg(13);
    const MicroReg vOther = MicroReg::virtualIntReg(14);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vIdx, ApInt(3, 64), MicroOpBits::B64);
    builder.emitLoadAmcRegMem(v1, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitLoadMemReg(vOther, 0, v1, MicroOpBits::B32);
    builder.emitLoadAmcRegMem(v2, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Every path to the label left memory alone: the load after it repeats the one before, whose
// register still holds the value. It stays when one path overwrote that register or wrote to
// memory, and when a later jump comes back to the label.
SWC_TEST_BEGIN(ValueNumbering_LoadAfterJoinRepeatsUnwrittenMemory)
{
    enum class Path : uint8_t
    {
        Untouched,
        OverwritesValue,
        Stores,
        ComesBack,
    };
    for (const Path path : {Path::Untouched, Path::OverwritesValue, Path::Stores, Path::ComesBack})
    {
        const MicroReg vBase = MicroReg::virtualIntReg(10);
        const MicroReg vIdx  = MicroReg::virtualIntReg(11);
        const MicroReg v1    = MicroReg::virtualIntReg(12);
        const MicroReg v2    = MicroReg::virtualIntReg(13);
        const MicroReg sum   = MicroReg::virtualIntReg(14);
        MicroBuilder   builder(ctx);

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(vIdx, ApInt(3, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(sum, ApInt(5, 64), MicroOpBits::B64);
        const MicroLabelRef label = builder.createLabel();
        builder.emitLoadAmcRegMem(v1, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(v1, ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, label);
        if (path == Path::OverwritesValue)
            builder.emitOpBinaryRegImm(v1, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
        else if (path == Path::Stores)
            builder.emitLoadMemReg(sum, 0, v1, MicroOpBits::B32);
        else
            builder.emitOpBinaryRegImm(sum, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
        builder.placeLabel(label);
        builder.emitLoadAmcRegMem(v2, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(sum, v2, MicroOp::Add, MicroOpBits::B32);
        if (path == Path::ComesBack)
        {
            builder.emitLoadMemReg(vBase, 12, sum, MicroOpBits::B32);
            builder.emitCmpRegImm(sum, ApInt(100, 32), MicroOpBits::B32);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, label);
        }
        builder.emitRet();

        SWC_RESULT(runValueNumberingPass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != (path == Path::Untouched ? 1u : 2u))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// A conditional jump does not end the straight line for the fall-through
// path: the load after it still repeats the one before.
SWC_TEST_BEGIN(ValueNumbering_DedupLoadAcrossFallthroughBranch)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg vIdx  = MicroReg::virtualIntReg(11);
    const MicroReg v1    = MicroReg::virtualIntReg(12);
    const MicroReg v2    = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vIdx, ApInt(3, 64), MicroOpBits::B64);
    const MicroLabelRef exit = builder.createLabel();
    builder.emitLoadAmcRegMem(v1, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(v1, ApInt(0, 32), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
    builder.emitLoadAmcRegMem(v2, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B32);
    builder.placeLabel(exit);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The arm a conditional jump skips to has that jump as its only way in, so it
// sees memory as the jump left it: its load repeats the one the test read.
SWC_TEST_BEGIN(ValueNumbering_DedupLoadInSinglePredecessorArm)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg vIdx  = MicroReg::virtualIntReg(11);
    const MicroReg v1    = MicroReg::virtualIntReg(12);
    const MicroReg v2    = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vIdx, ApInt(3, 64), MicroOpBits::B64);
    const MicroLabelRef arm  = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();
    builder.emitLoadAmcRegMem(v1, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(v1, ApInt(0, 32), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, arm);
    builder.emitOpUnaryReg(v1, MicroOp::Negate, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(arm);
    builder.emitLoadAmcRegMem(v2, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B32);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Two jumps reach the arm, and the second follows a store: the arm's load
// stays.
SWC_TEST_BEGIN(ValueNumbering_KeepsLoadInArmReachedTwice)
{
    const MicroReg vBase  = MicroReg::virtualIntReg(10);
    const MicroReg vIdx   = MicroReg::virtualIntReg(11);
    const MicroReg v1     = MicroReg::virtualIntReg(12);
    const MicroReg v2     = MicroReg::virtualIntReg(13);
    const MicroReg vOther = MicroReg::virtualIntReg(14);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vIdx, ApInt(3, 64), MicroOpBits::B64);
    const MicroLabelRef arm  = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();
    builder.emitLoadAmcRegMem(v1, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(v1, ApInt(0, 32), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, arm);
    builder.emitLoadMemReg(vOther, 0, v1, MicroOpBits::B32);
    builder.emitCmpRegImm(v1, ApInt(1, 32), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, arm);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(arm);
    builder.emitLoadAmcRegMem(v2, MicroOpBits::B32, vBase, vIdx, 4, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B32);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A compare against memory reads its cell like a load: a later compare or load of the cell takes
// the register the first one leaves it in. A store in between, another width, or a first read
// that only one path runs keeps both.
SWC_TEST_BEGIN(ValueNumbering_MemoryCompareSharesItsCell)
{
    enum class Second : uint8_t
    {
        Compare,
        Load,
        LoadFirst,
        AfterStore,
        OtherWidth,
        OnePathOnly,
    };
    for (uint32_t form = 0; form < 4; ++form)
    {
        const bool indexed      = form & 1;
        const bool withRegister = form & 2;
        for (const Second second : {Second::Compare, Second::Load, Second::LoadFirst, Second::AfterStore, Second::OtherWidth, Second::OnePathOnly})
        {
            const MicroReg vBase = MicroReg::virtualIntReg(10);
            const MicroReg vIdx  = MicroReg::virtualIntReg(11);
            const MicroReg v1    = MicroReg::virtualIntReg(12);
            const MicroReg v2    = MicroReg::virtualIntReg(13);
            MicroBuilder   builder(ctx);

            const auto compare = [&](const uint64_t value, const MicroOpBits bits) {
                if (indexed)
                {
                    std::array<MicroInstrOperand, 7> ops;
                    ops[0].reg    = vBase;
                    ops[1].reg    = vIdx;
                    ops[3].opBits = MicroOpBits::B64;
                    if (withRegister)
                    {
                        ops[2].reg      = v2;
                        ops[4].opBits   = bits;
                        ops[5].valueU64 = 1;
                        ops[6].valueU64 = 0;
                    }
                    else
                    {
                        ops[2].opBits   = bits;
                        ops[4].valueU64 = 1;
                        ops[5].valueU64 = 0;
                        ops[6].setImmediateValue(ApInt(value, getNumBits(bits)));
                    }
                    // The builder has no emitter for the form passes fold into.
                    builder.emitCmpRegImm(v2, ApInt(value, getNumBits(bits)), bits);
                    const MicroInstrRef ref = builder.instructions().lastInstructionRef();
                    builder.instructions().insertDerivedBefore(builder.operands(), ref, withRegister ? MicroInstrOpcode::CmpAmcReg : MicroInstrOpcode::CmpAmcImm, ops);
                    builder.instructions().erase(ref);
                }
                else if (withRegister)
                    builder.emitCmpMemReg(vBase, 8, v2, bits);
                else
                    builder.emitCmpMemImm(vBase, 8, ApInt(value, getNumBits(bits)), bits);
            };
            const auto load = [&](const MicroReg dst) {
                if (indexed)
                    builder.emitLoadAmcRegMem(dst, MicroOpBits::B8, vBase, vIdx, 1, 0, MicroOpBits::B64);
                else
                    builder.emitLoadZeroExtendRegMem(dst, vBase, 8, MicroOpBits::B32, MicroOpBits::B8);
            };

            builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(vIdx, ApInt(3, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(v1, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(v2, ApInt(1, 64), MicroOpBits::B64);
            const MicroLabelRef out  = builder.createLabel();
            const MicroLabelRef join = builder.createLabel();
            if (second == Second::OnePathOnly)
            {
                builder.emitCmpRegImm(vIdx, ApInt(9, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
            }
            if (second == Second::LoadFirst)
                load(v1);
            else
                compare('0', MicroOpBits::B8);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, out);
            if (second == Second::AfterStore)
                builder.emitLoadMemReg(vBase, 0, v2, MicroOpBits::B32);
            builder.placeLabel(join);
            if (second == Second::Load)
                load(v1);
            else
                compare('9', second == Second::OtherWidth ? MicroOpBits::B16 : MicroOpBits::B8);
            builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, out);
            builder.emitOpBinaryRegReg(v2, v1, MicroOp::Add, MicroOpBits::B32);
            builder.placeLabel(out);
            builder.emitLoadRegReg(CallConv::get(CallConvKind::Swag).intReturn, v2, MicroOpBits::B32);
            builder.emitRet();

            SWC_RESULT(runValueNumberingPass(builder));

            uint32_t reads = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (MicroPassHelpers::instructionReadsMemory(inst))
                    ++reads;
            }
            const bool shared = second == Second::Compare || second == Second::Load || second == Second::LoadFirst;
            if (reads != (shared ? 1u : 2u))
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// The byte a scanner compares is the byte it consumes: a zero-extending load
// and a plain byte load of the same cell share one read, and the plain one
// becomes a byte copy of the extended register.
SWC_TEST_BEGIN(ValueNumbering_DedupPlainLoadAfterExtendingLoad)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg v1    = MicroReg::virtualIntReg(12);
    const MicroReg v2    = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadZeroExtendRegMem(v1, vBase, 8, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadRegMem(v2, vBase, 8, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(v2, ApInt(48, 8), MicroOp::Subtract, MicroOpBits::B8);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegMem) != 1)
        return Result::Error;

    uint32_t byteCopies = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == v2 && ops[1].reg == v1 && ops[2].opBits == MicroOpBits::B8)
            ++byteCopies;
    }
    if (byteCopies != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The other way round: the plain byte load came first, so the extending load
// becomes the same extension of the register that holds the byte.
SWC_TEST_BEGIN(ValueNumbering_ExtendsEarlierPlainLoad)
{
    const MicroReg vBase = MicroReg::virtualIntReg(10);
    const MicroReg v1    = MicroReg::virtualIntReg(12);
    const MicroReg v2    = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(v1, vBase, 8, MicroOpBits::B8);
    builder.emitLoadSignedExtendRegMem(v2, vBase, 8, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitOpBinaryRegReg(v2, v1, MicroOp::Add, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegMem) != 0)
        return Result::Error;

    uint32_t extensions = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadSignedExtRegReg && ops && ops[0].reg == v2 && ops[1].reg == v1 && ops[2].opBits == MicroOpBits::B64 && ops[3].opBits == MicroOpBits::B8)
            ++extensions;
    }
    if (extensions != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A local's slot belongs to mem2reg: reloads through the frame are not
// numbered, so promotion does not find a copy chain in its way.
SWC_TEST_BEGIN(ValueNumbering_KeepsFrameLoadsForMemToReg)
{
    const MicroReg sp  = CallConv::get(CallConvKind::Swag).stackPointer;
    const MicroReg vFb = MicroReg::virtualIntReg(10);
    const MicroReg v1  = MicroReg::virtualIntReg(12);
    const MicroReg v2  = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    builder.emitLoadAddressRegMem(vFb, sp, 0x20, MicroOpBits::B64);
    builder.emitLoadRegMem(v1, vFb, 8, MicroOpBits::B64);
    builder.emitLoadRegMem(v2, vFb, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_RipRelocationSharesOnlyIdenticalMemory)
{
    MicroBuilder                 builder(ctx);
    const auto                   sp = CallConv::get(CallConvKind::Swag).stackPointer;
    const std::array             bases{sp, MicroReg::intReg(3), MicroReg::instructionPointer()};
    std::array<MicroInstrRef, 6> opaqueLoads;
    uint32_t                     loadIndex = 0;
    for (const auto base : bases)
    {
        for (uint32_t i = 0; i < 2; ++i)
        {
            builder.emitLoadRegMem(MicroReg::virtualIntReg(loadIndex + 1), base, 0, MicroOpBits::B64);
            opaqueLoads[loadIndex++] = builder.instructions().lastInstructionRef();
            if (base.isInstructionPointer())
            {
                MicroRelocation relocation;
                relocation.kind           = MicroRelocation::Kind::GlobalInitAddress;
                relocation.form           = MicroRelocation::Form::Relative32;
                relocation.instructionRef = opaqueLoads[loadIndex - 1];
                relocation.targetAddress  = 8;
                builder.addRelocation(relocation);
            }
        }
    }
    constexpr MicroReg base   = MicroReg::virtualIntReg(10);
    constexpr MicroReg first  = MicroReg::virtualIntReg(11);
    constexpr MicroReg second = MicroReg::virtualIntReg(12);
    builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(first, base, 8, MicroOpBits::B64);
    builder.emitLoadRegMem(second, base, 8, MicroOpBits::B64);
    const auto duplicate = builder.instructions().lastInstructionRef();
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));
    for (uint32_t i = 0; i < opaqueLoads.size(); ++i)
    {
        const auto* inst = builder.instructions().ptr(opaqueLoads[i]);
        if (!inst || inst->op != (i == 5 ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
            return Result::Error;
        if (i != 5 && inst->ops(builder.operands())[1].reg != bases[i / 2])
            return Result::Error;
    }
    const auto* ripCopy = builder.instructions().ptr(opaqueLoads[5]);
    if (ripCopy->ops(builder.operands())[1].reg != builder.instructions().ptr(opaqueLoads[4])->ops(builder.operands())[0].reg)
        return Result::Error;
    const auto* copy = builder.instructions().ptr(duplicate);
    if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || copy->ops(builder.operands())[0].reg != second || copy->ops(builder.operands())[1].reg != first)
        return Result::Error;
    const auto& relocations = builder.codeRelocations();
    if (relocations.size() != 1 || relocations[0].instructionRef != opaqueLoads[4])
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 6 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_PrivateGlobalCrossesOnlyDisjointWrites)
{
    for (uint32_t mode = 0; mode < 9; ++mode)
    {
        constexpr MicroReg pointer = MicroReg::virtualIntReg(10);
        constexpr MicroReg first   = MicroReg::virtualIntReg(11);
        constexpr MicroReg second  = MicroReg::virtualIntReg(12);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(pointer, MicroReg::intReg(2), MicroOpBits::B64);
        const auto relocate = [&](uint64_t address, bool isPrivate) {
            MicroRelocation relocation;
            relocation.kind           = MicroRelocation::Kind::GlobalInitAddress;
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.instructionRef = builder.instructions().lastInstructionRef();
            relocation.targetAddress  = address;
            relocation.privateGlobal  = isPrivate;
            builder.addRelocation(relocation);
        };
        builder.emitLoadRegMem(first, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        relocate(0x100, mode != 5);
        builder.emitLoadMemReg(pointer, 0, first, MicroOpBits::B64);
        if (mode == 1 || mode == 2 || mode == 6 || mode == 7 || mode == 8)
        {
            builder.emitLoadMemReg(MicroReg::instructionPointer(), 0, first, mode == 7 ? MicroOpBits::B32 : MicroOpBits::B64);
            if (mode != 6)
            {
                const uint64_t address = mode == 1 ? 0x200 : mode == 7 ? 0x104
                                                         : mode == 8   ? 0x108
                                                                       : 0x100;
                relocate(address, true);
            }
        }
        if (mode == 4)
            builder.emitLoadRegDataSegmentReloc(MicroReg::virtualIntReg(13), DataSegmentKind::GlobalInit, 0x100, true);
        builder.emitLoadRegMem(second, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        relocate(0x100, mode != 5);
        const MicroInstrRef repeated = builder.instructions().lastInstructionRef();
        if (mode == 3)
            builder.emitCallReg(MicroReg::intReg(3), CallConvKind::Swag, 0, 0);
        builder.emitRet();
        SWC_RESULT(runValueNumberingPass(builder));
        const bool reused = mode == 0 || mode == 1 || mode == 8;
        if (builder.instructions().ptr(repeated)->op != (reused ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An atomic operation is where another thread publishes a new value, so a private global the
// function never writes is read again after one. Mode 0, a plain store, is the control.
SWC_TEST_BEGIN(ValueNumbering_PrivateGlobalIsReadAgainAfterAtomic)
{
    for (uint32_t mode = 0; mode < 5; ++mode)
    {
        constexpr MicroReg pointer = MicroReg::virtualIntReg(10);
        constexpr MicroReg first   = MicroReg::virtualIntReg(11);
        constexpr MicroReg second  = MicroReg::virtualIntReg(12);
        constexpr MicroReg flag    = MicroReg::virtualIntReg(13);
        constexpr MicroReg raised  = MicroReg::virtualIntReg(14);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(pointer, MicroReg::intReg(2), MicroOpBits::B64);
        const auto relocate = [&] {
            MicroRelocation relocation;
            relocation.kind           = MicroRelocation::Kind::GlobalInitAddress;
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.instructionRef = builder.instructions().lastInstructionRef();
            relocation.targetAddress  = 0x100;
            relocation.privateGlobal  = true;
            builder.addRelocation(relocation);
        };
        builder.emitLoadRegMem(first, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        relocate();
        builder.emitLoadRegImm(flag, ApInt(0, 64), MicroOpBits::B32);
        builder.emitLoadRegImm(raised, ApInt(1, 64), MicroOpBits::B32);
        switch (mode)
        {
            case 0:
                builder.emitLoadMemReg(pointer, 0, raised, MicroOpBits::B32);
                break;
            case 1:
                builder.emitLoadVolatileRegMem(flag, pointer, 0, MicroOpBits::B32);
                break;
            case 2:
                builder.emitOpBinaryMemReg(pointer, 0, raised, MicroOp::Exchange, MicroOpBits::B32);
                break;
            case 4:
                builder.emitStoreVolatileMemReg(pointer, 0, raised, MicroOpBits::B32);
                break;
            default:
                builder.emitCompareExchangeRegMemReg(flag, pointer, 0, raised, MicroOpBits::B32);
                break;
        }
        builder.emitLoadRegMem(second, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        relocate();
        const MicroInstrRef repeated = builder.instructions().lastInstructionRef();
        builder.emitRet();
        SWC_RESULT(runValueNumberingPass(builder));
        if (builder.instructions().ptr(repeated)->op != (mode == 0 ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_RipRelocationKeepsDifferentTargetsAndStores)
{
    constexpr MicroReg pointer = MicroReg::virtualIntReg(10);
    constexpr MicroReg first   = MicroReg::virtualIntReg(11);
    constexpr MicroReg other   = MicroReg::virtualIntReg(12);
    constexpr MicroReg after   = MicroReg::virtualIntReg(13);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegReg(pointer, MicroReg::intReg(2), MicroOpBits::B64);
    const auto emitGlobalLoad = [&](const MicroReg dst, const uint64_t target) {
        builder.emitLoadRegMem(dst, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        MicroRelocation relocation;
        relocation.kind           = MicroRelocation::Kind::GlobalInitAddress;
        relocation.form           = MicroRelocation::Form::Relative32;
        relocation.instructionRef = builder.instructions().lastInstructionRef();
        relocation.targetAddress  = target;
        builder.addRelocation(relocation);
    };
    emitGlobalLoad(first, 8);
    emitGlobalLoad(other, 16);
    builder.emitLoadMemReg(pointer, 0, first, MicroOpBits::B64);
    emitGlobalLoad(after, 8);
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 3)
        return Result::Error;
    for (const MicroRelocation& relocation : builder.codeRelocations())
    {
        if (!relocation.instructionRef.isValid())
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A constant-pool sign mask can be reused across a branch when its input
// value dominates both operations. Mutable and different masks stay distinct.
SWC_TEST_BEGIN(ValueNumbering_ConstantFloatXorAcrossBranch)
{
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        const MicroOpBits bits   = mode == 3 ? MicroOpBits::B32 : MicroOpBits::B64;
        const MicroReg    source = MicroReg::virtualFloatReg(1);
        const MicroReg    first  = MicroReg::virtualFloatReg(2);
        const MicroReg    second = MicroReg::virtualFloatReg(3);
        const MicroReg    flag   = MicroReg::virtualIntReg(1);
        MicroBuilder      builder(ctx);
        const auto        join = builder.createLabel();

        builder.emitLoadRegImm(source, ApInt(mode == 3 ? 0x3F800000 : 0x3FF0000000000000, mode == 3 ? 32 : 64), bits);
        const auto emitNegation = [&](const MicroReg dst, const uint32_t offset) {
            builder.emitLoadRegReg(dst, source, bits);
            builder.emitOpBinaryRegMem(dst, MicroReg::instructionPointer(), 0, MicroOp::FloatXor, bits);
            MicroRelocation relocation;
            relocation.kind           = mode == 1 ? MicroRelocation::Kind::GlobalInitAddress : MicroRelocation::Kind::ConstantAddress;
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.instructionRef = builder.instructions().lastInstructionRef();
            if (mode == 1)
                relocation.targetAddress = 8;
            else
            {
                relocation.constantShard  = 0;
                relocation.constantOffset = offset;
            }
            builder.addRelocation(relocation);
        };
        emitNegation(first, 0);
        builder.emitLoadRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B32, join);
        builder.emitLoadRegImm(flag, ApInt(1, 64), MicroOpBits::B64);
        builder.placeLabel(join);
        emitNegation(second, mode == 2 ? 8 : 0);
        const MicroInstrRef secondRef = builder.instructions().lastInstructionRef();
        builder.emitRet();

        SWC_RESULT(runValueNumberingPass(builder));
        const MicroInstr* secondInst = builder.instructions().ptr(secondRef);
        if (!secondInst || secondInst->op != (mode == 0 || mode == 3 ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::OpBinaryRegMem))
            return Result::Error;
        if ((mode == 0 || mode == 3) && secondInst->ops(builder.operands())[1].reg != first)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_ConstantPoolReadCrossesCallAndStore)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg pointer = MicroReg::virtualIntReg(1);
        constexpr MicroReg first   = MicroReg::virtualFloatReg(1);
        constexpr MicroReg second  = MicroReg::virtualFloatReg(2);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(pointer, MicroReg::intReg(2), MicroOpBits::B64);
        const auto emitRead = [&](const MicroReg dst, const uint32_t offset) {
            builder.emitLoadRegMem(dst, MicroReg::instructionPointer(), 0, MicroOpBits::B128);
            MicroRelocation relocation;
            relocation.kind           = mode == 1 ? MicroRelocation::Kind::GlobalInitAddress : MicroRelocation::Kind::ConstantAddress;
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.instructionRef = builder.instructions().lastInstructionRef();
            if (mode == 1)
                relocation.targetAddress = 8;
            else
            {
                relocation.constantShard  = 0;
                relocation.constantOffset = offset;
            }
            builder.addRelocation(relocation);
        };
        emitRead(first, 0);
        builder.emitLoadMemReg(pointer, 0, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        emitRead(second, mode == 2 ? 16 : 0);
        const auto secondRef = builder.instructions().lastInstructionRef();
        builder.emitRet();

        SWC_RESULT(runValueNumberingPass(builder));
        const MicroInstr* inst = builder.instructions().ptr(secondRef);
        if (!inst || inst->op != (mode == 0 ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
            return Result::Error;
        if (mode == 0 && inst->ops(builder.operands())[1].reg != first)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A read through the incoming address of a by-value parameter repeats an earlier one across a
// store. It stays across a call, without the mark, and once the address is written through or
// copied where the scan cannot follow it. A value handle may be placed in an argument register
// on the way; any other parameter may not.
SWC_TEST_BEGIN(ValueNumbering_ImmutableParameterReadCrossesStoreOnly)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u, 6u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg parameter = MicroReg::virtualIntReg(1);
        constexpr MicroReg output    = MicroReg::virtualIntReg(2);
        constexpr MicroReg first     = MicroReg::virtualIntReg(3);
        constexpr MicroReg second    = MicroReg::virtualIntReg(4);
        constexpr MicroReg alias     = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(parameter, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(output, MicroReg::intReg(3), MicroOpBits::B64);
        if (mode != 1)
            builder.markImmutableStorageBase(parameter, mode == 5);
        builder.emitLoadRegMem(first, parameter, 8, MicroOpBits::B64);
        builder.emitLoadMemReg(mode == 2 ? parameter : output, 0, first, MicroOpBits::B64);
        if (mode >= 5)
            builder.emitLoadRegReg(MicroReg::intReg(2), parameter, MicroOpBits::B64);
        if (mode == 3)
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        if (mode == 4)
            builder.emitLoadRegReg(alias, parameter, MicroOpBits::B64);
        builder.emitLoadRegMem(second, parameter, 8, MicroOpBits::B64);
        const auto secondRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegReg(first, second, MicroOp::Add, MicroOpBits::B64);
        if (mode == 4)
            builder.emitOpBinaryRegReg(first, alias, MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runValueNumberingPass(builder));
        const MicroInstr* inst   = builder.instructions().ptr(secondRef);
        const bool        shared = mode == 0 || mode == 5;
        if (!inst || inst->op != (shared ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
            return Result::Error;
        if (shared && inst->ops(builder.operands())[1].reg != first)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_AddressWidthsStayDistinctBeforeAcceptedLoads)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(10);
    constexpr MicroReg index = MicroReg::virtualIntReg(11);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(index, ApInt(2, 64), MicroOpBits::B64);
    std::array<MicroInstrRef, 4> loads;
    for (uint32_t i = 0; i < loads.size(); ++i)
    {
        builder.emitLoadAmcRegMem(MicroReg::virtualIntReg(i + 1), MicroOpBits::B32, base, index, 4, 0, i < 2 ? MicroOpBits::B32 : MicroOpBits::B64);
        loads[i] = builder.instructions().lastInstructionRef();
    }
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));
    for (uint32_t i = 0; i < loads.size(); ++i)
    {
        const auto* inst = builder.instructions().ptr(loads[i]);
        if (!inst)
            return Result::Error;
        const auto* ops = inst->ops(builder.operands());
        if (i < 3)
        {
            if (inst->op != MicroInstrOpcode::LoadAmcRegMem || ops[3].opBits != MicroOpBits::B32 || ops[4].opBits != (i < 2 ? MicroOpBits::B32 : MicroOpBits::B64))
                return Result::Error;
        }
        else if (inst->op != MicroInstrOpcode::LoadRegReg || ops[0].reg != MicroReg::virtualIntReg(4) || ops[1].reg != MicroReg::virtualIntReg(3) || ops[2].opBits != MicroOpBits::B32)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_FrameClassificationIncludesLaterDefinitions)
{
    for (const bool attachToFrame : {false, true})
    {
        const MicroReg sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        const MicroReg base   = MicroReg::virtualIntReg(10);
        const MicroReg middle = MicroReg::virtualIntReg(11);
        const MicroReg tail   = MicroReg::virtualIntReg(12);
        const MicroReg first  = MicroReg::virtualIntReg(13);
        const MicroReg second = MicroReg::virtualIntReg(14);
        MicroBuilder   builder(ctx);
        builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(middle, ApInt(0x2000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(tail, ApInt(0x3000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(first, base, 8, MicroOpBits::B64);
        builder.emitLoadRegMem(second, base, 8, MicroOpBits::B64);
        // Classification is flow-insensitive: this reversed chain must keep
        // both earlier loads when its final source is the stack pointer.
        builder.emitLoadRegReg(base, middle, MicroOpBits::B64);
        builder.emitLoadRegReg(middle, tail, MicroOpBits::B64);
        builder.emitLoadRegReg(tail, attachToFrame ? sp : base, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runValueNumberingPass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != (attachToFrame ? 2 : 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_SharesScalarFloatLiteralBits)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t sign = bits == MicroOpBits::B32 ? 0x80000000ULL : 0x8000000000000000ULL;
        const uint64_t nan  = bits == MicroOpBits::B32 ? 0x7FC00123ULL : 0x7FF8000000000123ULL;
        for (const uint64_t raw : {uint64_t{1}, sign, nan})
        {
            constexpr MicroReg first  = MicroReg::virtualFloatReg(1);
            constexpr MicroReg second = MicroReg::virtualFloatReg(2);
            MicroBuilder       builder(ctx);
            builder.emitLoadRegImm(first, ApInt(raw, 64), bits);
            builder.emitLoadMemReg(MicroReg::intReg(2), 0, first, bits);
            builder.emitLoadRegImm(second, ApInt(raw, 64), bits);
            builder.emitLoadMemReg(MicroReg::intReg(2), 8, second, bits);
            builder.emitRet();
            SWC_RESULT(runValueNumberingPass(builder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 1)
                return Result::Error;
            bool found = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                if (inst.op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (ops[0].reg == second && ops[1].reg == first && ops[2].opBits == bits)
                    found = true;
            }
            if (!found)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_KeepsCheapOrDistinctLiterals)
{
    struct Case
    {
        bool        floating;
        MicroOpBits firstBits;
        MicroOpBits secondBits;
        uint64_t    firstRaw;
        uint64_t    secondRaw;
    };
    constexpr Case CASES[] = {
        {false, MicroOpBits::B64, MicroOpBits::B64, 1, 1},
        {true, MicroOpBits::B64, MicroOpBits::B64, 0, 0},
        {true, MicroOpBits::B64, MicroOpBits::B64, 0, 0x8000000000000000ULL},
        {true, MicroOpBits::B32, MicroOpBits::B64, 1, 1},
        {true, MicroOpBits::B64, MicroOpBits::B64, 0x7FF8000000000001ULL, 0x7FF8000000000002ULL},
    };
    for (const Case& test : CASES)
    {
        const MicroReg first  = test.floating ? MicroReg::virtualFloatReg(1) : MicroReg::virtualIntReg(1);
        const MicroReg second = test.floating ? MicroReg::virtualFloatReg(2) : MicroReg::virtualIntReg(2);
        MicroBuilder   builder(ctx);
        builder.emitLoadRegImm(first, ApInt(test.firstRaw, 64), test.firstBits);
        builder.emitLoadRegImm(second, ApInt(test.secondRaw, 64), test.secondBits);
        builder.emitRet();
        SWC_RESULT(runValueNumberingPass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_KeepsSiblingComputesAndReusesJoinDefinition)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    const auto         right = builder.createLabel();
    const auto         join  = builder.createLabel();
    builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(MicroReg::intReg(0), ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, right);
    builder.emitLoadAddressRegMem(MicroReg::virtualIntReg(2), base, 0x40, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, join);
    builder.placeLabel(right);
    // The first matching key comes from the other branch and does not dominate.
    builder.emitLoadAddressRegMem(MicroReg::virtualIntReg(3), base, 0x40, MicroOpBits::B64);
    builder.placeLabel(join);
    builder.emitLoadAddressRegMem(MicroReg::virtualIntReg(4), base, 0x40, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(MicroReg::virtualIntReg(5), base, 0x40, MicroOpBits::B64);
    const auto duplicate = builder.instructions().lastInstructionRef();
    builder.emitRet();

    SWC_RESULT(runValueNumberingPass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 3 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    const auto* copy = builder.instructions().ptr(duplicate);
    if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
        return Result::Error;
    const auto* ops = copy->ops(builder.operands());
    if (ops[0].reg != MicroReg::virtualIntReg(5) || ops[1].reg != MicroReg::virtualIntReg(4))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_LazyRelocationsPreserveBothLookupsAndLastTarget)
{
    for (const bool memoryFirst : {false, true})
    {
        constexpr MicroReg base = MicroReg::virtualIntReg(10);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
        std::array<MicroInstrRef, 4> pointers;
        std::array<MicroInstrRef, 4> loads;
        for (uint32_t phase = 0; phase < 2; ++phase)
        {
            if ((phase == 0) == memoryFirst)
            {
                for (uint32_t i = 0; i < loads.size(); ++i)
                {
                    builder.emitLoadRegMem(MicroReg::virtualIntReg(i + 11), base, 8, MicroOpBits::B64);
                    loads[i] = builder.instructions().lastInstructionRef();
                    if (i >= 2)
                    {
                        MicroRelocation relocation;
                        relocation.kind           = MicroRelocation::Kind::GlobalInitAddress;
                        relocation.form           = MicroRelocation::Form::Relative32;
                        relocation.instructionRef = loads[i];
                        relocation.targetAddress  = i;
                        builder.addRelocation(relocation);
                    }
                }
            }
            else
            {
                for (uint32_t i = 0; i < pointers.size(); ++i)
                {
                    builder.emitLoadRegDataSegmentReloc(MicroReg::virtualIntReg(i + 1), DataSegmentKind::GlobalInit, 32);
                    pointers[i] = builder.instructions().lastInstructionRef();
                    if (i < 2)
                    {
                        // The final relocation wins, while the instruction's
                        // raw target word remains identical across all four keys.
                        MicroRelocation relocation = builder.codeRelocations().back();
                        relocation.targetAddress   = 48;
                        builder.addRelocation(relocation);
                    }
                }
            }
        }
        builder.emitRet();

        // These synthetic relocation keys include duplicates and non-RIP
        // memory anchors to exercise the collector independently of verification.
        MicroPassContext passContext;
        passContext.taskContext  = &ctx;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.callConvKind = CallConvKind::Swag;
        MicroValueNumberingPass pass;
        SWC_RESULT(pass.run(passContext));
        for (uint32_t i = 0; i < pointers.size(); ++i)
        {
            const MicroInstr* inst = builder.instructions().ptr(pointers[i]);
            if (!inst || inst->op != (i % 2 ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegPtrReloc))
                return Result::Error;
            if (i % 2 && inst->ops(builder.operands())[1].reg != MicroReg::virtualIntReg(i))
                return Result::Error;
        }
        for (uint32_t i = 0; i < loads.size(); ++i)
        {
            const MicroInstr* inst = builder.instructions().ptr(loads[i]);
            if (!inst || inst->op != (i == 1 ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ValueNumbering_SelfCallsNeedWholeBodyReadOnlyProof)
{
    for (uint32_t variant = 0; variant < 8; ++variant)
    {
        SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolFunction other(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        MicroBuilder   builder(ctx);
        const MicroReg base   = MicroReg::virtualIntReg(1);
        const MicroReg first  = MicroReg::virtualIntReg(2);
        const MicroReg second = MicroReg::virtualIntReg(3);
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegMem(first, base, 8, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadMemReg(base, 0, first, MicroOpBits::B64);
        builder.emitCallLocal(variant == 1 ? &other : &function, CallConvKind::Swag);
        if (variant == 6)
            builder.emitClearReg(first, MicroOpBits::B64);
        builder.emitLoadRegMem(second, base, 8, MicroOpBits::B64);
        const auto readback = builder.instructions().lastInstructionRef();
        if (variant == 3)
            builder.emitCallLocal(&other, CallConvKind::Swag);
        if (variant == 4)
            builder.emitLoadVolatileRegMem(second, base, 0, MicroOpBits::B64);
        if (variant == 5)
            builder.emitLoadMemReg(base, 0, second, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runValueNumberingPass(builder, variant == 7 ? nullptr : &function));
        const auto* inst = builder.instructions().ptr(readback);
        if (inst->op != (variant == 0 ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

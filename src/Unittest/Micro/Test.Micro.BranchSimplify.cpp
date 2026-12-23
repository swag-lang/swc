#include "pch.h"
#include "Backend/Micro/MicroOperands.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.BranchSimplify.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    uint32_t countConditionalJumps(const MicroBuilder& builder)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::JumpCond)
                continue;

            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (ops && ops[0].cpuCond != MicroCond::Unconditional)
                ++count;
        }

        return count;
    }

    uint32_t countLoadImmValue(const MicroBuilder& builder, const uint64_t value)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegImm)
                continue;

            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (ops && ops[2].valueU64 == value)
                ++count;
        }

        return count;
    }

    bool anyJumpTargetsLabel(const MicroBuilder& builder, const MicroLabelRef labelRef)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::JumpCond)
                continue;

            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (ops && ops[2].valueU64 == labelRef.get())
                return true;
        }

        return false;
    }

    // Where a table dispatch placed ahead of a shape can jump: only past its own
    // table, or also to a label inside the shape.
    enum class TableDispatch : uint8_t
    {
        None,
        Ahead,
        IntoShape,
    };

    void emitTableDispatch(MicroBuilder& builder, const TableDispatch dispatch, const MicroLabelRef shapeLabel)
    {
        if (dispatch == TableDispatch::None)
            return;
        constexpr MicroReg  table      = MicroReg::virtualIntReg(120);
        const MicroLabelRef tableLabel = builder.createLabel();
        const MicroLabelRef entry      = builder.createLabel();
        const MicroLabelRef targets[]  = {entry, dispatch == TableDispatch::IntoShape ? shapeLabel : entry};
        builder.emitLoadLabelAddress(table, tableLabel);
        builder.emitJumpReg(table, targets);
        builder.placeLabel(tableLabel);
        builder.emitJumpTableData(targets);
        builder.placeLabel(entry);
    }

    bool isLabelPlaced(const MicroBuilder& builder, const MicroLabelRef labelRef)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Label && ops && ops[0].valueU64 == labelRef.get())
                return true;
        }
        return false;
    }

    // The dispatch and its table stay, and so does the label of the shape the table names.
    bool keepsTableDispatch(const MicroBuilder& builder, const TableDispatch dispatch, const MicroLabelRef shapeLabel)
    {
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpTableData) != 1)
            return false;
        return dispatch != TableDispatch::IntoShape || isLabelPlaced(builder, shapeLabel);
    }
}

SWC_TEST_BEGIN(BranchSimplify_EmptyStreamIsUnchanged)
{
    MicroBuilder builder(ctx);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A physical integer clear decides flags even when the function has no SSA values.
SWC_TEST_BEGIN(BranchSimplify_FoldsPhysicalClearWithoutSsaValues)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef label = builder.createLabel();

    builder.emitClearReg(MicroReg::intReg(0), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, label);
    builder.emitLoadRegImm(MicroReg::intReg(1), ApInt(1, 64), MicroOpBits::B64);
    builder.placeLabel(label);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return countConditionalJumps(builder) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// je L0 ; L0: -> erase jump.
SWC_TEST_BEGIN(BranchSimplify_ErasesJumpToImmediateLabel)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelDone = builder.createLabel();

    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelDone);
    builder.placeLabel(labelDone);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// je Alias ; ... ; Alias: jmp Then  -> retarget to Then, then drop dead Alias block.
SWC_TEST_BEGIN(BranchSimplify_ThreadsJumpThroughEmptyBlock)
{
    constexpr MicroReg  v1 = MicroReg::virtualIntReg(1);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelAlias = builder.createLabel();
    const MicroLabelRef labelThen  = builder.createLabel();
    const MicroLabelRef labelJoin  = builder.createLabel();

    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelAlias);
    builder.emitLoadRegImm(v1, ApInt(1, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
    builder.placeLabel(labelAlias);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelThen);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(v1, ApInt(2, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (anyJumpTargetsLabel(builder, labelAlias))
        return Result::Error;
    if (!anyJumpTargetsLabel(builder, labelThen))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// `b ? 1 : 0`, `if b { x += 1 }` and `if b { x -= 1 }` on a setcc byte take the byte itself;
// a byte that may hold another value is never taken as 0 or 1.
SWC_TEST_BEGIN(BranchSimplify_SelectsBooleanByteForOneOrZero)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(3);
    constexpr MicroReg pick  = MicroReg::virtualIntReg(4);
    constexpr MicroReg acc   = MicroReg::virtualIntReg(5);
    constexpr MicroReg temp  = MicroReg::virtualIntReg(6);
    for (const MicroOp step : {MicroOp::Move, MicroOp::Add, MicroOp::Subtract})
    {
        for (const bool boolean : {true, false})
        {
            MicroBuilder        builder(ctx);
            const MicroLabelRef skip = builder.createLabel();
            const MicroLabelRef join = builder.createLabel();
            builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
            builder.emitLoadRegMem(acc, base, 16, MicroOpBits::B64);
            if (boolean)
            {
                builder.emitCmpRegImm(value, ApInt(5, 64), MicroOpBits::B64);
                builder.emitSetCondReg(flag, MicroCond::Equal);
            }
            else
            {
                builder.emitLoadRegMem(flag, base, 8, MicroOpBits::B8);
            }
            builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B8);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
            if (step != MicroOp::Move)
            {
                builder.emitLoadRegReg(temp, acc, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(temp, ApInt(1, 64), step, MicroOpBits::B64);
                builder.emitLoadRegReg(acc, temp, MicroOpBits::B64);
                builder.placeLabel(skip);
            }
            else
            {
                builder.emitLoadRegImm(pick, ApInt(1, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
                builder.placeLabel(skip);
                builder.emitLoadRegImm(pick, ApInt(0, 64), MicroOpBits::B64);
                builder.placeLabel(join);
                builder.emitOpBinaryRegReg(acc, pick, MicroOp::Add, MicroOpBits::B64);
            }
            builder.emitLoadMemReg(base, 16, acc, MicroOpBits::B64);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

            const uint32_t extends = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg);
            if (extends != (boolean ? 1u : 0u) || (boolean && countConditionalJumps(builder) != 0))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// The result of an `and` keeps its own forms: adding it as a byte would keep
// the branch of its left test, where those forms leave none.
SWC_TEST_BEGIN(BranchSimplify_LeavesAndResultToItsOwnForms)
{
    constexpr MicroReg  base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg  value = MicroReg::virtualIntReg(2);
    constexpr MicroReg  left  = MicroReg::virtualIntReg(3);
    constexpr MicroReg  right = MicroReg::virtualIntReg(4);
    constexpr MicroReg  flag  = MicroReg::virtualIntReg(5);
    constexpr MicroReg  acc   = MicroReg::virtualIntReg(6);
    constexpr MicroReg  temp  = MicroReg::virtualIntReg(7);
    MicroBuilder        builder(ctx);
    const MicroLabelRef join = builder.createLabel();
    const MicroLabelRef skip = builder.createLabel();
    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(acc, base, 16, MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(5, 64), MicroOpBits::B64);
    builder.emitSetCondReg(left, MicroCond::AboveOrEqual);
    builder.emitLoadRegReg(flag, left, MicroOpBits::B8);
    builder.emitCmpRegImm(left, ApInt(0, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
    builder.emitCmpRegImm(value, ApInt(9, 64), MicroOpBits::B64);
    builder.emitSetCondReg(right, MicroCond::BelowOrEqual);
    builder.emitLoadRegReg(flag, right, MicroOpBits::B8);
    builder.placeLabel(join);
    builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
    builder.emitLoadRegReg(temp, acc, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(temp, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(acc, temp, MicroOpBits::B64);
    builder.placeLabel(skip);
    builder.emitLoadMemReg(base, 16, acc, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `if n == 0 return` before a loop guarded by `n <= 0`: the guard never jumps.
SWC_TEST_BEGIN(BranchSimplify_ErasesBranchImpliedFalseByDominatingTest)
{
    constexpr MicroReg  vBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vN    = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelRet  = builder.createLabel();
    const MicroLabelRef labelSkip = builder.createLabel();

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vN, vBase, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(vN, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelRet);
    builder.emitCmpRegImm(vN, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, labelSkip);
    builder.emitLoadMemReg(vBase, 8, vN, MicroOpBits::B64);
    builder.placeLabel(labelSkip);
    builder.placeLabel(labelRet);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Taken past `n < 10` (signed), `n > 3` always holds: the test becomes a jump.
SWC_TEST_BEGIN(BranchSimplify_JumpsOnBranchImpliedTrueByDominatingTest)
{
    constexpr MicroReg  vBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vN    = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelRet  = builder.createLabel();
    const MicroLabelRef labelBody = builder.createLabel();

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vN, vBase, 0, MicroOpBits::B32);
    builder.emitCmpRegImm(vN, ApInt(10, 32), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, labelRet);
    builder.emitCmpRegImm(vN, ApInt(3, 32), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Greater, MicroOpBits::B32, labelBody);
    builder.emitLoadMemReg(vBase, 8, vN, MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(labelBody);
    builder.emitLoadMemReg(vBase, 16, vN, MicroOpBits::B32);
    builder.placeLabel(labelRet);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A dominating `n >= 5` says nothing of `n < 7`, and a rewritten `n` says
// nothing at all: both tests stay.
SWC_TEST_BEGIN(BranchSimplify_KeepsBranchesNotImplied)
{
    constexpr MicroReg  vBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vN    = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelRet  = builder.createLabel();
    const MicroLabelRef labelSkip = builder.createLabel();

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vN, vBase, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(vN, ApInt(5, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelRet);
    builder.emitCmpRegImm(vN, ApInt(7, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelSkip);
    builder.emitLoadMemReg(vBase, 8, vN, MicroOpBits::B64);
    builder.emitLoadRegMem(vN, vBase, 24, MicroOpBits::B64);
    builder.emitCmpRegImm(vN, ApInt(5, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelSkip);
    builder.emitLoadMemReg(vBase, 16, vN, MicroOpBits::B64);
    builder.placeLabel(labelSkip);
    builder.placeLabel(labelRet);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 3)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// `a == null or b == null`: the test of `a` says nothing of `b`.
SWC_TEST_BEGIN(BranchSimplify_KeepsBranchOnAnotherRegister)
{
    constexpr MicroReg  vBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vA    = MicroReg::virtualIntReg(2);
    constexpr MicroReg  vB    = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelRet = builder.createLabel();

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vA, vBase, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(vB, vBase, 8, MicroOpBits::B64);
    builder.emitCmpRegImm(vA, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelRet);
    builder.emitCmpRegImm(vB, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelRet);
    builder.emitLoadMemReg(vBase, 16, vA, MicroOpBits::B64);
    builder.placeLabel(labelRet);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A copy carries the value it was made from: testing the copy repeats the test of `n`.
SWC_TEST_BEGIN(BranchSimplify_ErasesBranchImpliedThroughCopy)
{
    constexpr MicroReg  vBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vN    = MicroReg::virtualIntReg(2);
    constexpr MicroReg  vCopy = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelRet  = builder.createLabel();
    const MicroLabelRef labelSkip = builder.createLabel();

    builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vN, vBase, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(vN, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelRet);
    builder.emitLoadRegReg(vCopy, vN, MicroOpBits::B64);
    builder.emitCmpRegImm(vCopy, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelSkip);
    builder.emitLoadMemReg(vBase, 8, vCopy, MicroOpBits::B64);
    builder.placeLabel(labelSkip);
    builder.placeLabel(labelRet);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `cmp a, b ; j<cond> ret ; a -= b ; jb panic`: the borrow test of the subtraction.
    void emitGuardedSubtraction(MicroBuilder& builder, const MicroCond earlier)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vA         = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vB         = MicroReg::virtualIntReg(3);
        const MicroLabelRef labelRet   = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vA, vBase, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(vB, vBase, 8, MicroOpBits::B64);
        builder.emitCmpRegReg(vA, vB, MicroOpBits::B64);
        builder.emitJumpToLabel(earlier, MicroOpBits::B32, labelRet);
        builder.emitOpBinaryRegReg(vA, vB, MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 16, vA, MicroOpBits::B64);
        builder.placeLabel(labelRet);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 24, vA, MicroOpBits::B64);
        builder.emitRet();
    }

    // `v >= 0x80 and v <= high ; i = v - 0x80 ; i >= 32 jumps to panic`.
    MicroLabelRef emitOffsetIndex(MicroBuilder& builder, const uint64_t high)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vV         = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vI         = MicroReg::virtualIntReg(3);
        const MicroLabelRef labelRet   = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vV, vBase, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(vV, ApInt(0x80, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelRet);
        builder.emitCmpRegImm(vV, ApInt(high, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, labelRet);
        builder.emitLoadRegReg(vI, vV, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(vI, ApInt(0x80, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(vI, ApInt(32, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 16, vI, MicroOpBits::B64);
        builder.placeLabel(labelRet);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 24, vI, MicroOpBits::B64);
        builder.emitRet();
        return labelPanic;
    }
}

// Past `a < b` jumping away, `a - b` cannot borrow: its borrow test never jumps.
SWC_TEST_BEGIN(BranchSimplify_ErasesBorrowImpliedByEarlierCompare)
{
    MicroBuilder builder(ctx);
    emitGuardedSubtraction(builder, MicroCond::Below);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return countConditionalJumps(builder) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Past `a > b` jumping away, `a - b` still borrows when `a < b`: the borrow test stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBorrowNotImplied)
{
    MicroBuilder builder(ctx);
    emitGuardedSubtraction(builder, MicroCond::Above);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return countConditionalJumps(builder) == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `v >= 0x80 and v <= 0x9F` keeps `v - 0x80` below 32: the index test never jumps.
SWC_TEST_BEGIN(BranchSimplify_ErasesBoundImpliedThroughOffset)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitOffsetIndex(builder, 0x9F);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `v >= 0x80 and v <= 0xA0` lets `v - 0x80` reach 32: the index test stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBoundNotImpliedThroughOffset)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitOffsetIndex(builder, 0xA0);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // `w = [base] ; i = 0 ; if w > 64 return ; if w == 0 return ; loop: if i >= 64 panic ;
    // [base + 8] = i ; i += 1 ; if i < w goto loop`. With 'bypass', a jump taken when
    // `w == 0x1000` enters the loop below its header, around the test of `w`.
    MicroLabelRef emitCountedLoop(MicroBuilder& builder, const bool bypass)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vW         = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vI         = MicroReg::virtualIntReg(3);
        const MicroLabelRef labelRet   = builder.createLabel();
        const MicroLabelRef labelLoop  = builder.createLabel();
        const MicroLabelRef labelNext  = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vW, vBase, 0, MicroOpBits::B64);
        builder.emitLoadRegImm(vI, ApInt(0, 64), MicroOpBits::B64);
        if (bypass)
        {
            builder.emitCmpRegImm(vW, ApInt(0x1000, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelNext);
        }
        builder.emitCmpRegImm(vW, ApInt(64, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, labelRet);
        builder.emitCmpRegImm(vW, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, labelRet);
        builder.placeLabel(labelLoop);
        builder.emitCmpRegImm(vI, ApInt(64, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 8, vI, MicroOpBits::B64);
        builder.placeLabel(labelNext);
        builder.emitOpBinaryRegImm(vI, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(vI, vW, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelLoop);
        builder.placeLabel(labelRet);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 16, vI, MicroOpBits::B64);
        builder.emitRet();
        return labelPanic;
    }
}

// The counter starts at 0 and only goes on while below `w`, which the tests before the loop
// keep at most 64: the counter is below 64 on every turn.
SWC_TEST_BEGIN(BranchSimplify_ErasesBoundImpliedByLoopCount)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitCountedLoop(builder, false);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A way into the loop around its header skips the test of `w`: the counter test stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBoundWhenLoopIsEnteredAroundHeader)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitCountedLoop(builder, true);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // `m = min(x, minConstant)` joined from the test of `x` and the constant, then the guard
    // `m > limit`. Returns the guard's panic label.
    MicroLabelRef emitMinThenGuard(MicroBuilder& builder, const uint64_t minConstant, const uint64_t limit)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vX         = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vM         = MicroReg::virtualIntReg(3);
        const MicroLabelRef labelJoin  = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vX, vBase, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(vM, vX, MicroOpBits::B64);
        builder.emitCmpRegImm(vX, ApInt(minConstant, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, labelJoin);
        builder.emitLoadRegImm(vM, ApInt(minConstant, 64), MicroOpBits::B64);
        builder.placeLabel(labelJoin);
        builder.emitCmpRegImm(vM, ApInt(limit, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 8, vM, MicroOpBits::B64);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 16, vM, MicroOpBits::B64);
        builder.emitRet();
        return labelPanic;
    }

    // `v = 1 << (x & mask)` in 32 bits, read in 64 bits by the guard `v > 0xFF`.
    MicroLabelRef emitShiftThenGuard(MicroBuilder& builder, const uint64_t mask)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vX         = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vOne       = MicroReg::virtualIntReg(3);
        constexpr MicroReg  vWide      = MicroReg::virtualIntReg(4);
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vX, vBase, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(vX, ApInt(mask, 64), MicroOp::And, MicroOpBits::B32);
        builder.emitLoadRegImm(vOne, ApInt(1, 64), MicroOpBits::B32);
        builder.emitOpBinaryRegReg(vOne, vX, MicroOp::ShiftLeft, MicroOpBits::B32);
        builder.emitLoadRegReg(vWide, vOne, MicroOpBits::B64);
        builder.emitCmpRegImm(vWide, ApInt(0xFF, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 8, vWide, MicroOpBits::B64);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 16, vWide, MicroOpBits::B64);
        builder.emitRet();
        return labelPanic;
    }
}

namespace
{
    // `m = (constant << x) - 1` after `x < 64`, with the borrow guard of the subtraction.
    MicroLabelRef emitShiftedMaskGuard(MicroBuilder& builder, const uint64_t constant)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vX         = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vM         = MicroReg::virtualIntReg(3);
        const MicroLabelRef labelRet   = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vX, vBase, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(vX, ApInt(64, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, labelRet);
        builder.emitLoadRegImm(vM, ApInt(constant, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegReg(vM, vX, MicroOp::ShiftLeft, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(vM, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 8, vM, MicroOpBits::B64);
        builder.placeLabel(labelRet);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 16, vM, MicroOpBits::B64);
        builder.emitRet();
        return labelPanic;
    }
}

// `1 << x` with `x < 64` is never zero: the borrow guard of `- 1` goes.
SWC_TEST_BEGIN(BranchSimplify_ErasesBorrowOfShiftedOne)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitShiftedMaskGuard(builder, 1);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `2 << 63` is zero: the borrow guard stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBorrowOfShiftedTwo)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitShiftedMaskGuard(builder, 2);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // `v = [p + 8]; v >= 3` decides the later read `w = [p + 8]` against 2, with a store to
    // the cell between the first read and its compare when `storeBetween` is set.
    MicroLabelRef emitLoadedCellGuard(MicroBuilder& builder, const bool storeBetween)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vFirst     = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vSecond    = MicroReg::virtualIntReg(3);
        constexpr MicroReg  vOther     = MicroReg::virtualIntReg(4);
        const MicroLabelRef labelRet   = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(vOther, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vFirst, vBase, 8, MicroOpBits::B64);
        if (storeBetween)
            builder.emitLoadMemReg(vBase, 8, vOther, MicroOpBits::B64);
        builder.emitCmpRegImm(vFirst, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelRet);
        builder.emitLoadRegMem(vSecond, vBase, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(vSecond, ApInt(2, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 16, vSecond, MicroOpBits::B64);
        builder.placeLabel(labelRet);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 24, vSecond, MicroOpBits::B64);
        builder.emitRet();
        return labelPanic;
    }
}

// Both reads of the cell see the same value: the test of the first decides the second.
SWC_TEST_BEGIN(BranchSimplify_ErasesBoundOfRereadCell)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitLoadedCellGuard(builder, false);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A store to the cell after the first read: the second read may differ, the guard stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBoundOfCellStoredAfterRead)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitLoadedCellGuard(builder, true);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // `p = [sp + 0x40]; [p + 8] >= 3` decides `q = [sp + 0x40]; [q + 8]` against 2: both
    // pointers come from one frame slot. `storeBetween` writes memory between the first read
    // of the slot and the test of the cell.
    MicroLabelRef emitSlotCellGuard(MicroBuilder& builder, const bool storeBetween)
    {
        const MicroReg      sp         = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg  vFirstPtr  = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vFirst     = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vSecondPtr = MicroReg::virtualIntReg(3);
        constexpr MicroReg  vSecond    = MicroReg::virtualIntReg(4);
        constexpr MicroReg  vOther     = MicroReg::virtualIntReg(5);
        const MicroLabelRef labelRet   = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vOther, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vFirstPtr, sp, 0x40, MicroOpBits::B64);
        if (storeBetween)
            builder.emitLoadMemReg(sp, 0x48, vOther, MicroOpBits::B64);
        builder.emitLoadRegMem(vFirst, vFirstPtr, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(vFirst, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelRet);
        builder.emitLoadRegMem(vSecondPtr, sp, 0x40, MicroOpBits::B64);
        builder.emitLoadRegMem(vSecond, vSecondPtr, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(vSecond, ApInt(2, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vSecondPtr, 16, vSecond, MicroOpBits::B64);
        builder.placeLabel(labelRet);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vSecondPtr, 24, vSecond, MicroOpBits::B64);
        builder.emitRet();
        return labelPanic;
    }
}

// Both pointers come from the same untouched frame slot: the test through the first decides
// the access through the second.
SWC_TEST_BEGIN(BranchSimplify_ErasesBoundOfCellBehindFrameSlot)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitSlotCellGuard(builder, false);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A store after the first read of the slot: the pointer or its cell may change, the guard stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBoundOfCellBehindStoredFrameSlot)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitSlotCellGuard(builder, true);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // `cmp dword [b + i * 4], 0; je ret` decides the borrow guard of `[b + i * 4] - 1` read
    // again at the same address, with a store to the array between when `storeBetween` is set.
    MicroLabelRef emitIndexedCellDecrement(MicroBuilder& builder, const bool storeBetween)
    {
        constexpr MicroReg  vBase      = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vIndex     = MicroReg::virtualIntReg(2);
        constexpr MicroReg  vValue     = MicroReg::virtualIntReg(3);
        constexpr MicroReg  vOther     = MicroReg::virtualIntReg(4);
        const MicroLabelRef labelRet   = builder.createLabel();
        const MicroLabelRef labelPanic = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(vIndex, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(vOther, ApInt(0, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(vIndex, ApInt(0, 32), MicroOpBits::B32);
        const MicroInstrRef placeholder = builder.instructions().lastInstructionRef();
        const auto          compare     = MicroOperands::amcImm(vBase, vIndex, MicroOpBits::B32, MicroOpBits::B64, 4, 0, ApInt(0, 32));
        builder.instructions().insertDerivedBefore(builder.operands(), placeholder, MicroInstrOpcode::CmpAmcImm, compare);
        builder.instructions().erase(placeholder);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelRet);
        if (storeBetween)
            builder.emitLoadMemReg(vBase, 0, vOther, MicroOpBits::B32);
        builder.emitLoadAmcRegMem(vValue, MicroOpBits::B32, vBase, vIndex, 4, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(vValue, ApInt(1, 32), MicroOp::Subtract, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelPanic);
        builder.emitLoadMemReg(vBase, 16, vValue, MicroOpBits::B32);
        builder.placeLabel(labelRet);
        builder.emitRet();
        builder.placeLabel(labelPanic);
        builder.emitLoadMemReg(vBase, 24, vValue, MicroOpBits::B32);
        builder.emitRet();
        return labelPanic;
    }
}

// The element read again at the tested address is nonzero: the borrow guard goes.
SWC_TEST_BEGIN(BranchSimplify_ErasesBorrowOfTestedIndexedCell)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitIndexedCellDecrement(builder, false);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A store between the test and the read may change the element: the guard stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBorrowOfIndexedCellStoredAfterTest)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitIndexedCellDecrement(builder, true);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Each way into the join of `min(x, 4096)` brings a bound of 4096: the dword guard goes.
SWC_TEST_BEGIN(BranchSimplify_ErasesBoundImpliedByJoinedMin)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitMinThenGuard(builder, 4096, 0xFFFFFFFF);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// The constant of the `min` is past the guard's limit: the guard stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBoundPastJoinedMin)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitMinThenGuard(builder, 4096, 0xFF);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `1 << (x & 7)` is at most 128: the byte guard goes.
SWC_TEST_BEGIN(BranchSimplify_ErasesBoundOfMaskedShift)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitShiftThenGuard(builder, 7);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return !anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `1 << (x & 15)` reaches 0x8000: the byte guard stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsBoundOfWideShift)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelPanic = emitShiftThenGuard(builder, 15);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return anyJumpTargetsLabel(builder, labelPanic) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// load 0 ; cmp 0 ; je Then -> keep only taken path.
SWC_TEST_BEGIN(BranchSimplify_FoldsKnownTrueBranch)
{
    constexpr MicroReg  vCond = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vOut  = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelThen = builder.createLabel();
    const MicroLabelRef labelJoin = builder.createLabel();

    builder.emitLoadRegImm(vCond, ApInt(0, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(vCond, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelThen);
    builder.emitLoadRegImm(vOut, ApInt(1, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(vOut, ApInt(2, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 1) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 2) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Equal SSA values also keep the register-to-register compare path eligible.
SWC_TEST_BEGIN(BranchSimplify_FoldsKnownRegRegBranch)
{
    constexpr MicroReg  vA = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vB = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelThen = builder.createLabel();

    builder.emitLoadRegImm(vA, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vB, ApInt(7, 64), MicroOpBits::B64);
    builder.emitCmpRegReg(vA, vB, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelThen);
    builder.emitRet();
    builder.placeLabel(labelThen);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    return countConditionalJumps(builder) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// load 5 ; cmp 0 ; je Then -> erase branch and dead taken path.
SWC_TEST_BEGIN(BranchSimplify_FoldsKnownFalseBranch)
{
    constexpr MicroReg  vCond = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vOut  = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelThen = builder.createLabel();
    const MicroLabelRef labelJoin = builder.createLabel();

    builder.emitLoadRegImm(vCond, ApInt(5, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(vCond, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelThen);
    builder.emitLoadRegImm(vOut, ApInt(1, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(vOut, ApInt(2, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 1) != 1)
        return Result::Error;
    if (countLoadImmValue(builder, 2) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Clearing an XMM register preserves the dynamic comparison's integer flags.
SWC_TEST_BEGIN(BranchSimplify_KeepsDynamicBranchAcrossFloatClear)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64, MicroOpBits::B128})
    {
        const MicroReg vA    = MicroReg::virtualIntReg(1);
        const MicroReg vB    = MicroReg::virtualIntReg(2);
        const MicroReg vZero = MicroReg::virtualFloatReg(1);
        MicroBuilder   builder(ctx);

        const MicroLabelRef skip = builder.createLabel();
        builder.emitCmpRegReg(vA, vB, MicroOpBits::B64);
        builder.emitClearReg(vZero, bits);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
        // A guarded store cannot be converted to a conditional move or speculated.
        builder.emitLoadMemImm(vA, 0, ApInt(17, 64), MicroOpBits::B64);
        builder.placeLabel(skip);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        if (countConditionalJumps(builder) != 1)
            return Result::Error;
        if (!anyJumpTargetsLabel(builder, skip))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// An integer clear does replace the comparison's flags with the known zero result.
SWC_TEST_BEGIN(BranchSimplify_FoldsKnownBranchAfterIntegerClear)
{
    const MicroReg vA    = MicroReg::virtualIntReg(1);
    const MicroReg vB    = MicroReg::virtualIntReg(2);
    const MicroReg vZero = MicroReg::virtualIntReg(3);
    const MicroReg vOut  = MicroReg::virtualIntReg(4);
    MicroBuilder   builder(ctx);

    const MicroLabelRef labelThen = builder.createLabel();
    const MicroLabelRef labelJoin = builder.createLabel();
    builder.emitCmpRegReg(vA, vB, MicroOpBits::B64);
    builder.emitClearReg(vZero, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelThen);
    builder.emitLoadRegImm(vOut, ApInt(17, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(vOut, ApInt(23, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 17) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 23) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A dword constant has a zero upper half, so a qword compare of it is decided. A word
// constant leaves the upper bits unknown and keeps the branch.
SWC_TEST_BEGIN(BranchSimplify_FoldsQwordCompareOfDwordConstant)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B16})
    {
        constexpr MicroReg  vCond = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vOut  = MicroReg::virtualIntReg(2);
        MicroBuilder        builder(ctx);
        const MicroLabelRef labelThen = builder.createLabel();
        const MicroLabelRef labelJoin = builder.createLabel();

        builder.emitLoadRegImm(vCond, ApInt(5, 64), bits);
        builder.emitCmpRegImm(vCond, ApInt(1, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelThen);
        builder.emitLoadRegImm(vOut, ApInt(1, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
        builder.placeLabel(labelThen);
        builder.emitLoadRegImm(vOut, ApInt(2, 64), MicroOpBits::B64);
        builder.placeLabel(labelJoin);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool decided = bits == MicroOpBits::B32;
        if (countConditionalJumps(builder) != (decided ? 0u : 1u))
            return Result::Error;
        if (countLoadImmValue(builder, 2) != (decided ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// cmp -1, 0 ; jl Neg -> signed compare must fold to taken path.
SWC_TEST_BEGIN(BranchSimplify_FoldsKnownSignedLessBranch)
{
    constexpr MicroReg  vCond = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vOut  = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelThen = builder.createLabel();
    const MicroLabelRef labelJoin = builder.createLabel();

    builder.emitLoadRegImm(vCond, ApInt(int64_t{-1}, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(vCond, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, labelThen);
    builder.emitLoadRegImm(vOut, ApInt(1, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(vOut, ApInt(2, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countLoadImmValue(builder, 1) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 2) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// cmp 1, 2 ; jb Then -> unsigned compare must fold to taken path.
SWC_TEST_BEGIN(BranchSimplify_FoldsKnownUnsignedBelowBranch)
{
    constexpr MicroReg  vCond = MicroReg::virtualIntReg(1);
    constexpr MicroReg  vOut  = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef labelThen = builder.createLabel();
    const MicroLabelRef labelJoin = builder.createLabel();

    builder.emitLoadRegImm(vCond, ApInt(1, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(vCond, ApInt(2, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, labelThen);
    builder.emitLoadRegImm(vOut, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, labelJoin);
    builder.placeLabel(labelThen);
    builder.emitLoadRegImm(vOut, ApInt(20, 64), MicroOpBits::B64);
    builder.placeLabel(labelJoin);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countLoadImmValue(builder, 10) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 20) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// ret ; dead ; dead -> erase dead tail.
SWC_TEST_BEGIN(BranchSimplify_ErasesDeadTailAfterRet)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(1, 64), MicroOpBits::B64);
    builder.emitRet();
    builder.emitLoadRegImm(v1, ApInt(2, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(v1, ApInt(3, 64), MicroOpBits::B64);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countLoadImmValue(builder, 1) != 1)
        return Result::Error;
    if (countLoadImmValue(builder, 2) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 3) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// jcc over a single register copy becomes a conditional move on the
// inverted condition; the label survives.
SWC_TEST_BEGIN(BranchSimplify_ConvertsMinPatternToCmov)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const MicroLabelRef skip = builder.createLabel();

    builder.emitCmpRegReg(vB, vA, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, skip);
    builder.emitLoadRegReg(vA, vB, MicroOpBits::B64);
    builder.placeLabel(skip);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    uint32_t cmovCount = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadCondRegReg)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops && ops[2].cpuCond == MicroCond::Below)
            ++cmovCount;
    }

    if (cmovCount != 1)
        return Result::Error;
    if (countConditionalJumps(builder) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// jcc over a single immediate load materializes the immediate above the
// branch and selects it conditionally.
SWC_TEST_BEGIN(BranchSimplify_ConvertsConditionalConstantToCmov)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vC = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const MicroLabelRef skip = builder.createLabel();

    builder.emitCmpRegImm(vC, ApInt(9, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, skip);
    builder.emitLoadRegImm(vA, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(skip);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    uint32_t cmovCount = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadCondRegReg)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops && ops[2].cpuCond == MicroCond::Equal)
            ++cmovCount;
    }

    if (cmovCount != 1)
        return Result::Error;
    if (countConditionalJumps(builder) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// jcc over several copies, a heap selecting a child index and its value
// together, becomes one conditional move per copy, in the body's order.
SWC_TEST_BEGIN(BranchSimplify_ConvertsCopyRunToCmovs)
{
    const MicroReg vIndex  = MicroReg::virtualIntReg(10);
    const MicroReg vValue  = MicroReg::virtualIntReg(11);
    const MicroReg vRight  = MicroReg::virtualIntReg(12);
    const MicroReg vRightD = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    const MicroLabelRef skip = builder.createLabel();

    builder.emitCmpRegReg(vRightD, vValue, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, skip);
    builder.emitLoadRegReg(vIndex, vRight, MicroOpBits::B64);
    builder.emitLoadRegReg(vValue, vRightD, MicroOpBits::B64);
    builder.placeLabel(skip);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0)
        return Result::Error;

    const std::pair<MicroReg, MicroReg> expected[] = {{vIndex, vRight}, {vValue, vRightD}};
    size_t                              seen       = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadCondRegReg)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (seen >= std::size(expected) || !ops || ops[2].cpuCond != MicroCond::Below)
            return Result::Error;
        if (ops[0].reg != expected[seen].first || ops[1].reg != expected[seen].second)
            return Result::Error;
        ++seen;
    }

    return seen == std::size(expected) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A body that writes memory cannot run on the path that skipped it.
SWC_TEST_BEGIN(BranchSimplify_KeepsBranchBodyWithStore)
{
    const MicroReg vA    = MicroReg::virtualIntReg(10);
    const MicroReg vB    = MicroReg::virtualIntReg(11);
    const MicroReg vBase = MicroReg::virtualIntReg(12);
    MicroBuilder   builder(ctx);

    const MicroLabelRef skip = builder.createLabel();

    builder.emitCmpRegReg(vB, vA, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, skip);
    builder.emitLoadRegReg(vA, vB, MicroOpBits::B64);
    builder.emitLoadMemReg(vBase, 8, vB, MicroOpBits::B64);
    builder.placeLabel(skip);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A short-circuit `and` exit is threaded straight to the join's target and
// the join label, once unreferenced, is erased.
SWC_TEST_BEGIN(BranchSimplify_ThreadsShortCircuitExit)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg vC = MicroReg::virtualIntReg(12);
    const MicroReg vT = MicroReg::virtualIntReg(13);
    const MicroReg vR = MicroReg::virtualIntReg(14);
    MicroBuilder   builder(ctx);

    const MicroLabelRef join = builder.createLabel();
    const MicroLabelRef exit = builder.createLabel();

    builder.emitCmpRegReg(vA, vB, MicroOpBits::B64);
    builder.emitSetCondReg(vT, MicroCond::Below);
    builder.emitLoadZeroExtendRegReg(vT, vT, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadRegReg(vR, vT, MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, join);
    builder.emitCmpRegImm(vC, ApInt(0x2C, 64), MicroOpBits::B32);
    builder.emitSetCondReg(vT, MicroCond::NotEqual);
    builder.emitLoadZeroExtendRegReg(vT, vT, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadRegReg(vR, vT, MicroOpBits::B8);
    builder.placeLabel(join);
    builder.emitCmpRegImm(vR, ApInt(0, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
    builder.emitOpBinaryRegImm(vA, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.placeLabel(exit);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    // Every remaining conditional jump lands on the exit label; the join is gone.
    const MicroOperandStorage& operands = builder.operands();
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::JumpCond)
        {
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops && ops[0].cpuCond != MicroCond::Unconditional && ops[2].valueU64 != exit.get())
                return Result::Error;
        }
        if (inst.op == MicroInstrOpcode::Label)
        {
            const MicroInstrOperand* ops = inst.ops(operands);
            if (ops && ops[0].valueU64 == join.get())
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// A branch on a float `==` jumps on the compare's own flags: parity, then
// inequality, both to the branch's target. Taken when equal, the parity jump
// steps over the equality jump instead. The boolean chain goes only when
// nothing else reads its registers.
SWC_TEST_BEGIN(BranchSimplify_SplitsFloatEqualityBranch)
{
    for (const auto& [boolReadLater, takenWhenEqual] : {std::pair{false, false}, std::pair{true, false}, std::pair{false, true}})
    {
        const MicroReg vX = MicroReg::virtualFloatReg(10);
        const MicroReg vY = MicroReg::virtualFloatReg(11);
        const MicroReg vA = MicroReg::virtualIntReg(12);
        const MicroReg vT = MicroReg::virtualIntReg(13);
        const MicroReg vU = MicroReg::virtualIntReg(14);
        MicroBuilder   builder(ctx);

        const MicroLabelRef other = builder.createLabel();
        builder.emitCmpRegReg(vX, vY, MicroOpBits::B32);
        builder.emitSetCondReg(vT, MicroCond::Equal);
        builder.emitLoadZeroExtendRegReg(vT, vT, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitSetCondReg(vU, MicroCond::NotParity);
        builder.emitLoadZeroExtendRegReg(vU, vU, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(vT, vU, MicroOp::And, MicroOpBits::B32);
        builder.emitCmpRegImm(vT, ApInt(0, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(takenWhenEqual ? MicroCond::NotEqual : MicroCond::Equal, MicroOpBits::B32, other);
        builder.emitOpBinaryRegImm(vA, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.placeLabel(other);
        if (boolReadLater)
            builder.emitOpBinaryRegReg(vA, vT, MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        bool parityJump  = false;
        bool primaryJump = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op != MicroInstrOpcode::JumpCond || !ops)
                continue;
            const bool toOther = ops[2].valueU64 == other.get();
            parityJump |= ops[0].cpuCond == MicroCond::Parity && toOther != takenWhenEqual;
            primaryJump |= ops[0].cpuCond == (takenWhenEqual ? MicroCond::Equal : MicroCond::NotEqual) && toOther;
        }

        const bool split = parityJump && primaryJump && countConditionalJumps(builder) == 2 &&
                           Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) == 0;
        if (split == boolReadLater)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// A boolean negated on its way to a branch, `setcc; cmp 0; sete; je`, reads
// the compare that produced it: the test goes and both readers take the
// predicate's condition.
SWC_TEST_BEGIN(BranchSimplify_FusesNegatedBooleanBranch)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg vT = MicroReg::virtualIntReg(12);
    MicroBuilder   builder(ctx);

    const MicroLabelRef other = builder.createLabel();
    builder.emitCmpRegImm(vA, ApInt(0x7F800000, 64), MicroOpBits::B32);
    builder.emitSetCondReg(vT, MicroCond::NotEqual);
    builder.emitCmpRegImm(vT, ApInt(0, 64), MicroOpBits::B8);
    builder.emitSetCondReg(vT, MicroCond::Equal);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, other);
    builder.emitOpBinaryRegImm(vB, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.placeLabel(other);
    builder.emitOpBinaryRegReg(vB, vT, MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (!ops)
            continue;
        if (inst.op == MicroInstrOpcode::JumpCond && ops[0].cpuCond != MicroCond::Equal)
            return Result::Error;
        if (inst.op == MicroInstrOpcode::SetCondReg && ops[0].reg == vT && ops[1].cpuCond != MicroCond::Equal && ops[1].cpuCond != MicroCond::NotEqual)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_ThreadsConstantIncomingEdges)
{
    for (const uint64_t highBits : {0ull, 0x100ull})
    {
        const MicroReg input  = MicroReg::virtualIntReg(10);
        const MicroReg output = MicroReg::virtualIntReg(11);
        const MicroReg value  = MicroReg::virtualIntReg(12);
        const MicroReg copied = MicroReg::virtualIntReg(13);
        MicroBuilder   builder(ctx);
        const auto     other = builder.createLabel();
        const auto     join  = builder.createLabel();
        const auto     zero  = builder.createLabel();

        builder.emitCmpRegImm(input, ApInt(7, 64), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, other);
        builder.emitLoadMemImm(output, 0, ApInt(10, 64), MicroOpBits::B32);
        builder.emitLoadRegImm(copied, ApInt(highBits | 1, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(value, copied, MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(other);
        builder.emitLoadMemImm(output, 0, ApInt(20, 64), MicroOpBits::B32);
        builder.emitLoadRegImm(value, ApInt(highBits, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(join);
        builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, zero);
        builder.emitLoadMemReg(output, 4, value, MicroOpBits::B8);
        builder.emitRet();
        builder.placeLabel(zero);
        builder.emitLoadMemReg(output, 8, value, MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        if (countConditionalJumps(builder) != 1 || anyJumpTargetsLabel(builder, join))
            return Result::Error;
        // The merge value remains live after the branch, and all stores must survive.
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 2 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_ConstantEdgeKeepsEffectsAndLiveFlags)
{
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        const MicroReg input  = MicroReg::virtualIntReg(10);
        const MicroReg output = MicroReg::virtualIntReg(11);
        const MicroReg value  = MicroReg::virtualIntReg(12);
        const MicroReg flags  = MicroReg::virtualIntReg(13);
        MicroBuilder   builder(ctx);
        const auto     other = builder.createLabel();
        const auto     join  = builder.createLabel();
        const auto     zero  = builder.createLabel();

        builder.emitCmpRegImm(input, ApInt(7, 64), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, other);
        builder.emitLoadMemImm(output, 0, ApInt(10, 64), MicroOpBits::B32);
        builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(other);
        builder.emitLoadMemImm(output, 0, ApInt(20, 64), MicroOpBits::B32);
        builder.emitLoadRegReg(value, input, MicroOpBits::B64);
        builder.placeLabel(join);
        if (mode == 0)
            builder.emitLoadMemImm(output, 12, ApInt(30, 64), MicroOpBits::B32);
        builder.emitCmpRegImm(value, ApInt(0, 64), mode == 3 ? MicroOpBits::B64 : MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, zero);
        if (mode == 1)
        {
            builder.emitSetCondReg(flags, MicroCond::Below);
            builder.emitLoadMemReg(output, 4, flags, MicroOpBits::B8);
        }
        builder.emitRet();
        builder.placeLabel(zero);
        if (mode == 2)
        {
            builder.emitSetCondReg(flags, MicroCond::Below);
            builder.emitLoadMemReg(output, 8, flags, MicroOpBits::B8);
        }
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        if (!anyJumpTargetsLabel(builder, join))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_ThreadsInlinedBooleanReturnToSoleBranch)
{
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        const MicroReg a      = MicroReg::virtualIntReg(10);
        const MicroReg b      = MicroReg::virtualIntReg(11);
        const MicroReg c      = MicroReg::virtualIntReg(12);
        const MicroReg first  = MicroReg::virtualIntReg(13);
        const MicroReg second = MicroReg::virtualIntReg(14);
        const MicroReg merged = MicroReg::virtualIntReg(15);
        const MicroReg flag   = MicroReg::virtualIntReg(16);
        MicroBuilder   builder(ctx);
        const auto     equal = builder.createLabel();
        const auto     join  = builder.createLabel();
        const auto     exit  = builder.createLabel();

        builder.emitCmpRegReg(a, b, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, equal);
        builder.emitCmpRegReg(a, b, MicroOpBits::B64);
        builder.emitSetCondReg(first, MicroCond::Above);
        builder.emitLoadRegReg(merged, first, MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(equal);
        builder.emitCmpRegReg(a, c, MicroOpBits::B64);
        builder.emitSetCondReg(second, MicroCond::Below);
        builder.emitLoadRegReg(merged, second, MicroOpBits::B8);
        builder.placeLabel(join);
        builder.emitCmpRegImm(merged, ApInt(0, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(mode == 3 ? MicroCond::NotEqual : MicroCond::Equal, MicroOpBits::B32, exit);
        if (mode == 2)
            builder.emitSetCondReg(flag, MicroCond::Equal);
        builder.emitOpBinaryRegImm(a, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.placeLabel(exit);
        if (mode == 1)
            builder.emitLoadMemReg(c, 0, merged, MicroOpBits::B8);
        if (mode == 2)
            builder.emitLoadMemReg(c, 0, flag, MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        bool threaded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::JumpCond && inst.ops(builder.operands())[0].cpuCond == MicroCond::Above)
                threaded = true;
        }
        if (threaded != (mode == 0 || mode == 3))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp a, b; setb t; r = t; jae .join; <rhs>; .join: cmp r, 0; jne .exit;
    // <fall-through, reading the flags first when `readsFlags`>; .exit: ret
    // The join falls through on the early exit, where r is zero.
    void emitFallThroughJoin(MicroBuilder& builder, MicroLabelRef join, MicroLabelRef exit, bool readsFlags)
    {
        const MicroReg vA = MicroReg::virtualIntReg(10);
        const MicroReg vB = MicroReg::virtualIntReg(11);
        const MicroReg vC = MicroReg::virtualIntReg(12);
        const MicroReg vT = MicroReg::virtualIntReg(13);
        const MicroReg vR = MicroReg::virtualIntReg(14);
        const MicroReg vF = MicroReg::virtualIntReg(15);

        builder.emitCmpRegReg(vA, vB, MicroOpBits::B64);
        builder.emitSetCondReg(vT, MicroCond::Below);
        builder.emitLoadRegReg(vR, vT, MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, join);
        builder.emitCmpRegImm(vC, ApInt(0x2C, 64), MicroOpBits::B32);
        builder.emitSetCondReg(vT, MicroCond::NotEqual);
        builder.emitLoadRegReg(vR, vT, MicroOpBits::B8);
        builder.placeLabel(join);
        builder.emitCmpRegImm(vR, ApInt(0, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, exit);
        if (readsFlags)
            builder.emitSetCondReg(vF, MicroCond::Equal);
        builder.emitOpBinaryRegImm(vA, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.placeLabel(exit);
        builder.emitLoadMemReg(vB, 0, vR, MicroOpBits::B8);
        builder.emitRet();
    }

    uint64_t earlyExitTarget(const MicroBuilder& builder)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::JumpCond && ops[0].cpuCond == MicroCond::AboveOrEqual)
                return ops[2].valueU64;
        }
        return UINT64_MAX;
    }
}

// The early exit of an `and` whose join falls through for it goes past the
// join's test.
SWC_TEST_BEGIN(BranchSimplify_ThreadsShortCircuitExitPastJoin)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef join = builder.createLabel();
    const MicroLabelRef exit = builder.createLabel();
    emitFallThroughJoin(builder, join, exit, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    const uint64_t target = earlyExitTarget(builder);
    if (target == UINT64_MAX || target == join.get() || target == exit.get())
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A fall-through that reads the join's flags keeps the exit on the join.
SWC_TEST_BEGIN(BranchSimplify_KeepsShortCircuitExitWhenFallThroughReadsFlags)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef join = builder.createLabel();
    const MicroLabelRef exit = builder.createLabel();
    emitFallThroughJoin(builder, join, exit, true);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (earlyExitTarget(builder) != join.get())
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp a, b; setge t; r = t; jl .join; <rhs>; .join: o = r; cmp r, 0; je .exit
    void emitNestedShortCircuit(MicroBuilder& builder, MicroLabelRef join, MicroLabelRef exit, bool rhsReadsOuter)
    {
        const MicroReg vA = MicroReg::virtualIntReg(10);
        const MicroReg vB = MicroReg::virtualIntReg(11);
        const MicroReg vC = MicroReg::virtualIntReg(12);
        const MicroReg vT = MicroReg::virtualIntReg(13);
        const MicroReg vR = MicroReg::virtualIntReg(14);
        const MicroReg vO = MicroReg::virtualIntReg(15);
        const MicroReg vU = MicroReg::virtualIntReg(16);

        builder.emitCmpRegReg(vA, vB, MicroOpBits::B32);
        builder.emitSetCondReg(vT, MicroCond::GreaterOrEqual);
        builder.emitLoadRegReg(vR, vT, MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, join);
        if (rhsReadsOuter)
            builder.emitLoadRegReg(vU, vO, MicroOpBits::B8);
        builder.emitCmpRegImm(vC, ApInt(0, 64), MicroOpBits::B32);
        builder.emitSetCondReg(vT, MicroCond::NotEqual);
        builder.emitLoadRegReg(vR, vT, MicroOpBits::B8);
        builder.placeLabel(join);
        builder.emitLoadRegReg(vO, vR, MicroOpBits::B8);
        builder.emitCmpRegImm(vR, ApInt(0, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitOpBinaryRegImm(vA, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.placeLabel(exit);
        builder.emitLoadZeroExtendRegReg(CallConv::get(CallConvKind::Swag).intReturn, vO, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitRet();
    }
}

// The join first copies the boolean for an enclosing `and`: both results
// share one register, and the early exit goes straight to the join's target.
SWC_TEST_BEGIN(BranchSimplify_ThreadsShortCircuitExitThroughJoinCopy)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef join = builder.createLabel();
    const MicroLabelRef exit = builder.createLabel();
    emitNestedShortCircuit(builder, join, exit, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (anyJumpTargetsLabel(builder, join))
        return Result::Error;
    uint32_t outerCopies = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == MicroReg::virtualIntReg(15))
            ++outerCopies;
    }
    if (outerCopies != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The rhs reads the register the join copy writes: the two results cannot
// share one register, so the exit keeps going through the join.
SWC_TEST_BEGIN(BranchSimplify_KeepsShortCircuitExitWhenRhsReadsJoinCopy)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef join = builder.createLabel();
    const MicroLabelRef exit = builder.createLabel();
    emitNestedShortCircuit(builder, join, exit, true);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (!anyJumpTargetsLabel(builder, join))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A table dispatch elsewhere in the function leaves the nested `and` free to share
// one result register; a table that can jump to the join keeps the join's copy.
//   0 - the table names a label ahead of the chain: coalesced.
//   1 - the table also names the join: kept.
SWC_TEST_BEGIN(BranchSimplify_TableDispatch_CoalescesOnlyJoinsTheTableCannotEnter)
{
    const MicroReg table = MicroReg::virtualIntReg(20);
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef join       = builder.createLabel();
        const MicroLabelRef exit       = builder.createLabel();
        const MicroLabelRef tableLabel = builder.createLabel();
        const MicroLabelRef start      = builder.createLabel();
        const MicroLabelRef targets[]  = {start, variant == 1 ? join : start};
        builder.emitLoadLabelAddress(table, tableLabel);
        builder.emitJumpReg(table, targets);
        builder.placeLabel(tableLabel);
        builder.emitJumpTableData(targets);
        builder.placeLabel(start);
        emitNestedShortCircuit(builder, join, exit, false);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        uint32_t outerCopies = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == MicroReg::virtualIntReg(15))
                ++outerCopies;
        }
        if (outerCopies != (variant == 0 ? 0u : 1u))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpTableData) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A label some jump still targets is never collected.
SWC_TEST_BEGIN(BranchSimplify_KeepsReferencedLabel)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const MicroLabelRef target = builder.createLabel();

    builder.emitCmpRegReg(vA, vB, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, target);
    builder.emitOpBinaryRegImm(vA, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.placeLabel(target);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    uint32_t labelCount = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::Label)
            ++labelCount;
    }
    if (labelCount != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// cmov has no 8/16-bit forms: a narrow select keeps its branch.
SWC_TEST_BEGIN(BranchSimplify_KeepsByteSelectBranch)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const MicroLabelRef skip = builder.createLabel();

    builder.emitCmpRegReg(vB, vA, MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, skip);
    builder.emitLoadRegReg(vA, vB, MicroOpBits::B8);
    builder.placeLabel(skip);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    uint32_t countConditionalMoves(const MicroBuilder& builder, const MicroCond cond)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadCondRegReg)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (ops && ops[2].cpuCond == cond)
                ++count;
        }

        return count;
    }

    // The ternary diamond the code generator emits for `c ? a : b`, with the
    // caller choosing what each arm does and a reader after the join.
    struct DiamondShape
    {
        MicroReg      result   = MicroReg::virtualIntReg(12);
        MicroLabelRef armLabel = MicroLabelRef::invalid();
        MicroLabelRef join     = MicroLabelRef::invalid();
    };

    DiamondShape openDiamond(MicroBuilder& builder, const MicroReg lhs, const MicroReg rhs, const MicroCond cond)
    {
        DiamondShape shape;
        shape.armLabel = builder.createLabel();
        shape.join     = builder.createLabel();
        builder.emitCmpRegReg(lhs, rhs, MicroOpBits::B32);
        builder.emitJumpToLabel(cond, MicroOpBits::B32, shape.armLabel);
        return shape;
    }

    void switchDiamondArm(MicroBuilder& builder, const DiamondShape& shape)
    {
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, shape.join);
        builder.placeLabel(shape.armLabel);
    }

    void closeDiamond(MicroBuilder& builder, const DiamondShape& shape)
    {
        builder.placeLabel(shape.join);
        builder.emitLoadRegReg(MicroReg::virtualIntReg(13), shape.result, MicroOpBits::B32);
        builder.emitRet();
    }
}

// A ternary whose arms are one copy each: the jump arm's result is renamed,
// selected by the branch condition, and no branch is left.
SWC_TEST_BEGIN(BranchSimplify_ConvertsDiamondSelectToCmov)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vA, vB, MicroCond::GreaterOrEqual);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitLoadRegReg(shape.result, vB, MicroOpBits::B32);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalMoves(builder, MicroCond::GreaterOrEqual) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Label) != 1)
        return Result::Error;

    // The jump arm's copy writes a fresh register, and the move reads it.
    MicroReg renamed = MicroReg::invalid();
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[1].reg == vB)
            renamed = ops[0].reg;
        if (inst.op == MicroInstrOpcode::LoadCondRegReg && ops && (ops[0].reg != shape.result || ops[1].reg != renamed))
            return Result::Error;
    }
    if (!renamed.isValid() || renamed == shape.result)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A table dispatch elsewhere in the function leaves a diamond free to become a
// conditional move; a table that can jump into the diamond's arm keeps the branch.
//   0 - the table names a label ahead of the diamond: converted.
//   1 - the table also names the jump arm's label: kept.
SWC_TEST_BEGIN(BranchSimplify_TableDispatch_ConvertsOnlyDiamondsTheTableCannotEnter)
{
    const MicroReg vA    = MicroReg::virtualIntReg(10);
    const MicroReg vB    = MicroReg::virtualIntReg(11);
    const MicroReg table = MicroReg::virtualIntReg(14);
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder       builder(ctx);
        const auto         tableLabel = builder.createLabel();
        const auto         start      = builder.createLabel();
        const DiamondShape shape{.armLabel = builder.createLabel(), .join = builder.createLabel()};

        const MicroLabelRef targets[] = {start, variant == 1 ? shape.armLabel : start};
        builder.emitLoadLabelAddress(table, tableLabel);
        builder.emitJumpReg(table, targets);
        builder.placeLabel(tableLabel);
        builder.emitJumpTableData(targets);
        builder.placeLabel(start);
        builder.emitCmpRegReg(vA, vB, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, shape.armLabel);
        builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
        switchDiamondArm(builder, shape);
        builder.emitLoadRegReg(shape.result, vB, MicroOpBits::B32);
        closeDiamond(builder, shape);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool converted = variant == 0;
        if (countConditionalMoves(builder, MicroCond::GreaterOrEqual) != (converted ? 1u : 0u))
            return Result::Error;
        if (countConditionalJumps(builder) != (converted ? 0u : 1u))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpTableData) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A binary search step, `if a < k do lo = mid + 1 else hi = mid`: each arm
// leaves its own register. Both run, each into a copy, and two moves pick the
// results, the fall-through arm's on the inverted condition. When an arm's add
// writes the flags, both arms move above the compare so the moves still read it.
SWC_TEST_BEGIN(BranchSimplify_ConvertsTwoResultDiamondToCmovPair)
{
    const MicroReg vA   = MicroReg::virtualIntReg(8);
    const MicroReg vK   = MicroReg::virtualIntReg(9);
    const MicroReg vMid = MicroReg::virtualIntReg(10);
    const MicroReg vLo  = MicroReg::virtualIntReg(11);
    const MicroReg vHi  = MicroReg::virtualIntReg(12);
    const MicroReg vT   = MicroReg::virtualIntReg(13);
    for (const bool armWritesFlags : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef armLabel  = builder.createLabel();
        const MicroLabelRef joinLabel = builder.createLabel();
        builder.emitLoadRegReg(vA, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(vK, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(vMid, MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitLoadRegReg(vLo, MicroReg::intReg(9), MicroOpBits::B64);
        builder.emitLoadRegReg(vHi, MicroReg::intReg(10), MicroOpBits::B64);
        builder.emitCmpRegReg(vA, vK, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, armLabel);
        builder.emitLoadRegReg(vT, vMid, MicroOpBits::B64);
        if (armWritesFlags)
            builder.emitOpBinaryRegImm(vT, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegReg(vLo, vT, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, joinLabel);
        builder.placeLabel(armLabel);
        builder.emitLoadRegReg(vHi, vMid, MicroOpBits::B64);
        builder.placeLabel(joinLabel);
        builder.emitLoadRegReg(MicroReg::intReg(0), vLo, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::intReg(1), vHi, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        if (countConditionalJumps(builder) != 0)
            return Result::Error;
        if (countConditionalMoves(builder, MicroCond::Below) != 1 || countConditionalMoves(builder, MicroCond::AboveOrEqual) != 1)
            return Result::Error;

        // The moves write the two results and come after the compare, with no
        // flag writer in between.
        bool seenCompare = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::CmpRegReg)
                seenCompare = true;
            else if (inst.op == MicroInstrOpcode::OpBinaryRegImm && seenCompare)
                return Result::Error;
            if (inst.op == MicroInstrOpcode::LoadCondRegReg &&
                (!seenCompare || (ops[0].reg != (ops[2].cpuCond == MicroCond::Below ? vLo : vHi))))
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// The jump arm reads a temporary the fall-through arm writes: running both in
// sequence would hand it the wrong value, so the branch stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsTwoResultDiamondSharingATemporary)
{
    const MicroReg vA   = MicroReg::virtualIntReg(8);
    const MicroReg vK   = MicroReg::virtualIntReg(9);
    const MicroReg vMid = MicroReg::virtualIntReg(10);
    const MicroReg vLo  = MicroReg::virtualIntReg(11);
    const MicroReg vHi  = MicroReg::virtualIntReg(12);
    const MicroReg vT   = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    const MicroLabelRef armLabel  = builder.createLabel();
    const MicroLabelRef joinLabel = builder.createLabel();
    builder.emitLoadRegReg(vA, MicroReg::intReg(1), MicroOpBits::B64);
    builder.emitLoadRegReg(vK, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(vMid, MicroReg::intReg(8), MicroOpBits::B64);
    builder.emitLoadRegReg(vLo, MicroReg::intReg(9), MicroOpBits::B64);
    builder.emitLoadRegReg(vHi, MicroReg::intReg(10), MicroOpBits::B64);
    builder.emitLoadRegReg(vT, MicroReg::intReg(11), MicroOpBits::B64);
    builder.emitCmpRegReg(vA, vK, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, armLabel);
    builder.emitLoadRegReg(vT, vMid, MicroOpBits::B64);
    builder.emitLoadRegReg(vLo, vT, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, joinLabel);
    builder.placeLabel(armLabel);
    builder.emitLoadRegReg(vHi, vT, MicroOpBits::B64);
    builder.placeLabel(joinLabel);
    builder.emitLoadRegReg(MicroReg::intReg(0), vLo, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::intReg(1), vHi, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Two adjacent comparison guards reject to the same select arm. The shared
// arm is intentional here: both guards become conditional moves and no branch
// or arm label remains.
SWC_TEST_BEGIN(BranchSimplify_ConvertsGuardedSelectToCmovChain)
{
    const MicroReg vX       = MicroReg::virtualIntReg(8);
    const MicroReg vLow     = MicroReg::virtualIntReg(9);
    const MicroReg vHigh    = MicroReg::virtualIntReg(10);
    const MicroReg vInside  = MicroReg::virtualIntReg(11);
    const MicroReg vOutside = MicroReg::virtualIntReg(12);
    const MicroReg vResult  = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    const MicroLabelRef outsideLabel = builder.createLabel();
    const MicroLabelRef joinLabel    = builder.createLabel();
    builder.emitCmpRegReg(vX, vLow, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, outsideLabel);
    builder.emitCmpRegReg(vX, vHigh, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, outsideLabel);
    builder.emitLoadRegReg(vResult, vInside, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, joinLabel);
    builder.placeLabel(outsideLabel);
    builder.emitLoadRegReg(vResult, vOutside, MicroOpBits::B32);
    builder.placeLabel(joinLabel);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(14), vResult, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0)
        return Result::Error;
    if (countConditionalMoves(builder, MicroCond::Above) != 1 ||
        countConditionalMoves(builder, MicroCond::Below) != 1)
        return Result::Error;
    if (anyJumpTargetsLabel(builder, outsideLabel))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// `c ? 7 : 9`: both arms load an immediate, both loads stay and feed the move.
SWC_TEST_BEGIN(BranchSimplify_ConvertsDiamondConstantsToCmov)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vA, vB, MicroCond::NotEqual);
    builder.emitLoadRegImm(shape.result, ApInt(7, 32), MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitLoadRegImm(shape.result, ApInt(9, 32), MicroOpBits::B32);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalMoves(builder, MicroCond::NotEqual) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    if (countLoadImmValue(builder, 7) != 1 || countLoadImmValue(builder, 9) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A nested select: the jump arm carries its own compare and move, so the
// outer compare is re-issued right before the outer move.
SWC_TEST_BEGIN(BranchSimplify_SinksCompareBelowFlagWritingArm)
{
    const MicroReg vX = MicroReg::virtualIntReg(8);
    const MicroReg vY = MicroReg::virtualIntReg(9);
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vX, vY, MicroCond::Less);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitCmpRegReg(vA, vB, MicroOpBits::B32);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    builder.emitLoadCondRegReg(shape.result, vB, MicroCond::Greater, MicroOpBits::B32);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalMoves(builder, MicroCond::Less) != 1 || countConditionalMoves(builder, MicroCond::Greater) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 2)
        return Result::Error;

    // The outer compare now sits right before the outer move.
    bool previousWasOuterCompare = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadCondRegReg && ops && ops[2].cpuCond == MicroCond::Less && !previousWasOuterCompare)
            return Result::Error;
        previousWasOuterCompare = inst.op == MicroInstrOpcode::CmpRegReg && ops && ops[0].reg == vX && ops[1].reg == vY;
    }

    return Result::Continue;
}
SWC_TEST_END()

// NOT preserves the entry flags. A later conditional move still needs them,
// so an arithmetic sibling arm cannot be speculated before it.
SWC_TEST_BEGIN(BranchSimplify_KeepsDiamondWithFlagReadAfterBitwiseNot)
{
    const MicroReg vX = MicroReg::virtualIntReg(8);
    const MicroReg vY = MicroReg::virtualIntReg(9);
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vX, vY, MicroCond::Equal);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(shape.result, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitLoadRegReg(shape.result, vB, MicroOpBits::B32);
    builder.emitOpUnaryReg(shape.result, MicroOp::BitwiseNot, MicroOpBits::B32);
    builder.emitLoadCondRegReg(shape.result, vA, MicroCond::Equal, MicroOpBits::B32);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;
    if (countConditionalMoves(builder, MicroCond::Equal) != 1)
        return Result::Error;
    if (!anyJumpTargetsLabel(builder, shape.armLabel))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The same entry-flag dependency must survive the early-return conversion.
SWC_TEST_BEGIN(BranchSimplify_KeepsEarlyReturnWithFlagReadAfterBitwiseNot)
{
    const MicroReg returnReg = CallConv::get(CallConvKind::Swag).intReturn;
    const MicroReg vX        = MicroReg::virtualIntReg(8);
    const MicroReg vY        = MicroReg::virtualIntReg(9);
    const MicroReg vA        = MicroReg::virtualIntReg(10);
    const MicroReg vB        = MicroReg::virtualIntReg(11);
    const MicroReg early     = MicroReg::virtualIntReg(12);
    const MicroReg tail      = MicroReg::virtualIntReg(13);
    MicroBuilder   builder(ctx);

    const MicroLabelRef restLabel = builder.createLabel();
    builder.emitCmpRegReg(vX, vY, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, restLabel);
    builder.emitLoadRegReg(early, vA, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(early, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
    builder.emitLoadRegReg(returnReg, early, MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(restLabel);
    builder.emitLoadRegReg(tail, vB, MicroOpBits::B32);
    builder.emitOpUnaryReg(tail, MicroOp::BitwiseNot, MicroOpBits::B32);
    builder.emitLoadCondRegReg(tail, vA, MicroCond::Equal, MicroOpBits::B32);
    builder.emitLoadRegReg(returnReg, tail, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;
    if (countConditionalMoves(builder, MicroCond::Equal) != 1)
        return Result::Error;
    if (!anyJumpTargetsLabel(builder, restLabel))
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// An arm that reads memory may fault on the path that used to skip it: the
// branch stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsDiamondWithGuardedLoad)
{
    const MicroReg vP = MicroReg::virtualIntReg(10);
    const MicroReg vZ = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vP, vZ, MicroCond::Equal);
    builder.emitLoadRegMem(shape.result, vP, 0, MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitLoadRegImm(shape.result, ApInt(0, 32), MicroOpBits::B32);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The jump arm's label is also reached from elsewhere: folding the arm into
// the straight line would strand that other path.
SWC_TEST_BEGIN(BranchSimplify_KeepsDiamondWithSharedArmLabel)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vA, vB, MicroCond::GreaterOrEqual);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitLoadRegReg(shape.result, vB, MicroOpBits::B32);
    builder.placeLabel(shape.join);
    builder.emitCmpRegReg(vA, vB, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, shape.armLabel);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(13), shape.result, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The jump arm reads the result before writing it. Its renamed register starts
// as a copy of the result taken before the other arm runs, so the diamond
// still becomes a select.
SWC_TEST_BEGIN(BranchSimplify_ConvertsDiamondWhenArmReadsResultFirst)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vA, vB, MicroCond::GreaterOrEqual);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitLoadRegReg(shape.result, shape.result, MicroOpBits::B32);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A flag-writing arm that also overwrites a compare input: the compare cannot
// be re-issued after it, so the branch stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsDiamondWhenArmClobbersCompareInput)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vA, vB, MicroCond::GreaterOrEqual);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    switchDiamondArm(builder, shape);
    builder.emitOpBinaryRegImm(vA, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B32);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// cmov has no 8/16-bit forms: a narrow diamond keeps its branch.
SWC_TEST_BEGIN(BranchSimplify_KeepsByteDiamond)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const DiamondShape shape = openDiamond(builder, vA, vB, MicroCond::GreaterOrEqual);
    builder.emitLoadRegReg(shape.result, vA, MicroOpBits::B8);
    switchDiamondArm(builder, shape);
    builder.emitLoadRegReg(shape.result, vB, MicroOpBits::B8);
    closeDiamond(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `if v < lo { return lo }` followed by `return v`, the way the lowering
    // writes it: a compare, a jump over the early return, each return
    // materializing its value in the ABI's return register.
    void emitEarlyReturn(MicroBuilder& builder, const MicroReg v, const MicroReg lo, const MicroReg returnReg)
    {
        const MicroLabelRef restLabel = builder.createLabel();
        builder.emitCmpRegReg(v, lo, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, restLabel);
        builder.emitLoadRegReg(returnReg, lo, MicroOpBits::B32);
        builder.emitRet();
        builder.placeLabel(restLabel);
    }
}

// The early return and the final return fold into one return fed by a move
// taken when the jump would not have been.
SWC_TEST_BEGIN(BranchSimplify_ConvertsEarlyReturnToCmov)
{
    const MicroReg returnReg = CallConv::get(CallConvKind::Swag).intReturn;
    const MicroReg v         = MicroReg::virtualIntReg(10);
    const MicroReg lo        = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    emitEarlyReturn(builder, v, lo, returnReg);
    builder.emitLoadRegReg(returnReg, v, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalMoves(builder, MicroCond::Less) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Ret) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Label) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A chain of two early returns folds from the bottom, one per sweep.
SWC_TEST_BEGIN(BranchSimplify_ConvertsEarlyReturnChainToCmovs)
{
    const MicroReg returnReg = CallConv::get(CallConvKind::Swag).intReturn;
    const MicroReg v         = MicroReg::virtualIntReg(10);
    const MicroReg lo        = MicroReg::virtualIntReg(11);
    const MicroReg hi        = MicroReg::virtualIntReg(12);
    MicroBuilder   builder(ctx);

    emitEarlyReturn(builder, v, lo, returnReg);
    emitEarlyReturn(builder, hi, v, returnReg);
    builder.emitLoadRegReg(returnReg, v, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalMoves(builder, MicroCond::Less) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Ret) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The early return's value comes from memory the condition guards: the branch
// stays, or the load would run on the path that never reached it.
SWC_TEST_BEGIN(BranchSimplify_KeepsEarlyReturnWithGuardedLoad)
{
    const MicroReg      returnReg = CallConv::get(CallConvKind::Swag).intReturn;
    const MicroReg      v         = MicroReg::virtualIntReg(10);
    const MicroReg      lo        = MicroReg::virtualIntReg(11);
    const MicroReg      table     = MicroReg::virtualIntReg(12);
    MicroBuilder        builder(ctx);
    const MicroLabelRef restLabel = builder.createLabel();

    builder.emitCmpRegReg(v, lo, MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, restLabel);
    builder.emitLoadRegMem(returnReg, table, 8, MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(restLabel);
    builder.emitLoadRegReg(returnReg, v, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Ret) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The early path negates its value, which writes the flags: the compare is
// re-issued before the move.
SWC_TEST_BEGIN(BranchSimplify_SinksCompareBelowFlagWritingEarlyReturn)
{
    const MicroReg      returnReg = CallConv::get(CallConvKind::Swag).intReturn;
    const MicroReg      v         = MicroReg::virtualIntReg(10);
    const MicroReg      negated   = MicroReg::virtualIntReg(11);
    MicroBuilder        builder(ctx);
    const MicroLabelRef restLabel = builder.createLabel();

    builder.emitCmpRegImm(v, ApInt(uint64_t{0}, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, restLabel);
    builder.emitLoadRegReg(negated, v, MicroOpBits::B32);
    builder.emitOpUnaryReg(negated, MicroOp::Negate, MicroOpBits::B32);
    builder.emitLoadRegReg(returnReg, negated, MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(restLabel);
    builder.emitLoadRegReg(returnReg, v, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalMoves(builder, MicroCond::Less) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;

    // The compare now sits right before the move, after the negation.
    bool seenNegate         = false;
    bool compareAfterNegate = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::OpUnaryReg)
            seenNegate = true;
        if (inst.op == MicroInstrOpcode::CmpRegImm && seenNegate)
            compareAfterNegate = true;
    }
    if (!compareAfterNegate)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_EarlyReturnChecksBothCompareInputs)
{
    constexpr MicroReg lhs     = MicroReg::virtualIntReg(10);
    constexpr MicroReg rhs     = MicroReg::virtualIntReg(11);
    constexpr MicroReg negated = MicroReg::virtualIntReg(12);
    constexpr MicroReg scratch = MicroReg::virtualIntReg(13);
    const MicroReg     result  = CallConv::get(CallConvKind::Swag).intReturn;
    for (const MicroReg tailDef : {scratch, lhs, rhs})
    {
        MicroBuilder builder(ctx);
        const auto   rest = builder.createLabel();
        builder.emitCmpRegReg(lhs, rhs, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, rest);
        builder.emitLoadRegReg(negated, lhs, MicroOpBits::B32);
        builder.emitOpUnaryReg(negated, MicroOp::Negate, MicroOpBits::B32);
        builder.emitLoadRegReg(result, negated, MicroOpBits::B32);
        builder.emitRet();
        builder.placeLabel(rest);
        builder.emitLoadRegImm(tailDef, ApInt(0, 64), MicroOpBits::B32);
        builder.emitLoadRegReg(result, lhs, MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        // The negation requires reissuing the compare. Either operand being
        // overwritten by the tail prevents that, even if it is the second one.
        const bool canConvert = tailDef == scratch;
        if (countConditionalMoves(builder, MicroCond::Less) != (canConvert ? 1 : 0))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != (canConvert ? 0 : 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_InvertsJumpPairAfterImmediateJumpErasure)
{
    constexpr MicroReg  input = MicroReg::virtualIntReg(1);
    constexpr MicroReg  base  = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef next = builder.createLabel();
    const MicroLabelRef far  = builder.createLabel();
    builder.emitCmpRegImm(input, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, next);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, far);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, next);
    builder.placeLabel(next);
    builder.emitLoadMemImm(base, 0, ApInt(1, 64), MicroOpBits::B64);
    builder.emitRet();
    builder.placeLabel(far);
    builder.emitLoadMemImm(base, 0, ApInt(2, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    if (countConditionalJumps(builder) != 1 || anyJumpTargetsLabel(builder, next))
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::JumpCond)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops[0].cpuCond != MicroCond::NotEqual || ops[2].valueU64 != far.get())
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TriangleScratchPreservesAcceptedPlanOrder)
{
    for (const bool includeImmediate : {false, true})
    {
        constexpr MicroReg input = MicroReg::virtualIntReg(1);
        MicroBuilder       builder(ctx);
        const auto         rejected = builder.createLabel();
        builder.emitCmpRegImm(input, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, rejected);
        // An 8-bit immediate body is not a cmov candidate.
        builder.emitLoadRegImm(MicroReg::virtualIntReg(900), ApInt(17, 8), MicroOpBits::B8);
        builder.placeLabel(rejected);

        const auto copied = builder.createLabel();
        builder.emitCmpRegImm(input, ApInt(1, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, copied);
        builder.emitLoadRegReg(MicroReg::virtualIntReg(11), MicroReg::virtualIntReg(12), MicroOpBits::B64);
        builder.placeLabel(copied);
        if (includeImmediate)
        {
            const auto loaded = builder.createLabel();
            builder.emitCmpRegImm(input, ApInt(2, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, loaded);
            builder.emitLoadRegImm(MicroReg::virtualIntReg(13), ApInt(23, 64), MicroOpBits::B64);
            builder.placeLabel(loaded);
        }
        builder.emitLoadRegImm(MicroReg::virtualIntReg(1000), ApInt(99, 64), MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        if (countConditionalMoves(builder, MicroCond::NotEqual) != (includeImmediate ? 2 : 1))
            return Result::Error;
        bool foundScratch = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadCondRegReg)
            {
                if (ops[0].reg == MicroReg::virtualIntReg(11) && ops[1].reg != MicroReg::virtualIntReg(12))
                    return Result::Error;
                if (ops[0].reg == MicroReg::virtualIntReg(13) && ops[1].reg != MicroReg::virtualIntReg(1001))
                    return Result::Error;
            }
            if (inst.op == MicroInstrOpcode::LoadRegImm && ops[0].reg.isVirtualInt() && ops[0].reg.index() > 1000)
            {
                if (foundScratch || ops[0].reg != MicroReg::virtualIntReg(1001) || ops[2].valueU64 != 23)
                    return Result::Error;
                foundScratch = true;
            }
        }
        if (foundScratch != includeImmediate)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_BooleanFusionChecksTakenFlags)
{
    for (const bool readsFlags : {false, true})
    {
        MicroBuilder       builder(ctx);
        constexpr MicroReg input   = MicroReg::virtualIntReg(1);
        constexpr MicroReg boolean = MicroReg::virtualIntReg(2);
        constexpr MicroReg output  = MicroReg::virtualIntReg(3);
        const auto         target  = builder.createLabel();
        const auto         next    = builder.createLabel();
        builder.emitCmpRegImm(input, ApInt(7, 64), MicroOpBits::B64);
        builder.emitSetCondReg(boolean, MicroCond::Below);
        builder.emitCmpRegImm(boolean, ApInt(0, 8), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B64, target);
        builder.emitRet();
        builder.placeLabel(target);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, next);
        builder.placeLabel(next);
        if (!readsFlags)
            builder.emitCmpRegImm(input, ApInt(9, 64), MicroOpBits::B64);
        builder.emitSetCondReg(output, MicroCond::Above);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        bool hasBooleanCompare = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::CmpRegImm && inst.ops(builder.operands())[0].reg == boolean)
                hasBooleanCompare = true;
        }
        if (hasBooleanCompare != readsFlags)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_BooleanMoveFusionPreservesLaterFlags)
{
    for (const bool readsFlags : {false, true})
    {
        MicroBuilder       builder(ctx);
        constexpr MicroReg input   = MicroReg::virtualIntReg(1);
        constexpr MicroReg boolean = MicroReg::virtualIntReg(2);
        constexpr MicroReg output  = MicroReg::virtualIntReg(3);
        builder.emitCmpRegImm(input, ApInt(7, 64), MicroOpBits::B64);
        builder.emitSetCondReg(boolean, MicroCond::Below);
        builder.emitCmpRegImm(boolean, ApInt(0, 8), MicroOpBits::B8);
        builder.emitLoadCondRegReg(output, input, MicroCond::NotEqual, MicroOpBits::B64);
        if (!readsFlags)
            builder.emitCmpRegImm(input, ApInt(9, 64), MicroOpBits::B64);
        builder.emitSetCondReg(MicroReg::virtualIntReg(4), MicroCond::Above);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        bool hasBooleanCompare = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::CmpRegImm && ops[0].reg == boolean)
                hasBooleanCompare = true;
            if (inst.op == MicroInstrOpcode::LoadCondRegReg &&
                ops[2].cpuCond != (readsFlags ? MicroCond::NotEqual : MicroCond::Below))
                return Result::Error;
        }
        if (hasBooleanCompare != readsFlags)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_RepeatedBooleanMovesStillFuse)
{
    MicroBuilder       builder(ctx);
    constexpr MicroReg input   = MicroReg::virtualIntReg(1);
    constexpr MicroReg boolean = MicroReg::virtualIntReg(2);
    builder.emitCmpRegImm(input, ApInt(7, 64), MicroOpBits::B64);
    builder.emitSetCondReg(boolean, MicroCond::Below);
    for (uint32_t i = 0; i < 3; ++i)
    {
        builder.emitCmpRegImm(boolean, ApInt(0, 8), MicroOpBits::B8);
        builder.emitLoadCondRegReg(MicroReg::virtualIntReg(3 + i), input, MicroCond::NotEqual, MicroOpBits::B64);
    }
    builder.emitRet();
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    uint32_t moves = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::CmpRegImm && ops[0].reg == boolean)
            return Result::Error;
        if (inst.op == MicroInstrOpcode::LoadCondRegReg)
        {
            ++moves;
            if (ops[2].cpuCond != MicroCond::Below)
                return Result::Error;
        }
    }
    return moves == 3 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // `c = 0; if a > b { <arm on c> }` - the arm updates c and falls into the join.
    struct TriangleShape
    {
        MicroReg      result = MicroReg::virtualIntReg(12);
        MicroLabelRef join   = MicroLabelRef::invalid();
    };

    TriangleShape openTriangle(MicroBuilder& builder, const MicroReg lhs, const MicroReg rhs)
    {
        TriangleShape shape;
        shape.join = builder.createLabel();
        builder.emitLoadRegImm(shape.result, ApInt(5, 64), MicroOpBits::B64);
        builder.emitCmpRegReg(lhs, rhs, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::LessOrEqual, MicroOpBits::B32, shape.join);
        return shape;
    }

    void closeTriangle(MicroBuilder& builder, const TriangleShape& shape)
    {
        builder.placeLabel(shape.join);
        builder.emitLoadRegReg(MicroReg::virtualIntReg(13), shape.result, MicroOpBits::B64);
        builder.emitRet();
    }
}

// `if a > b { c += 1 }` written as an address step and a copy: the arm runs on
// a renamed register and one move picks it when the skipped branch would not
// have been taken.
SWC_TEST_BEGIN(BranchSimplify_ConvertsConditionalUpdateToCmov)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg vT = MicroReg::virtualIntReg(14);
    MicroBuilder   builder(ctx);

    const TriangleShape shape = openTriangle(builder, vA, vB);
    builder.emitLoadAddressRegMem(vT, shape.result, 1, MicroOpBits::B64);
    builder.emitLoadRegReg(shape.result, vT, MicroOpBits::B64);
    closeTriangle(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || countConditionalMoves(builder, MicroCond::Greater) != 1)
        return Result::Error;

    // Nothing in the arm writes the result any more; only the move does.
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if ((inst.op == MicroInstrOpcode::LoadRegReg || inst.op == MicroInstrOpcode::LoadAddrRegMem) && ops && ops[0].reg == shape.result)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// `if c == '-' { neg = 1; i += 1 }`: two results, one an address step. The
// address runs above the branch into a scratch register, and each result
// gets its move in arm order.
SWC_TEST_BEGIN(BranchSimplify_ConvertsTwoResultArmWithAddressToCmovs)
{
    const MicroReg vA   = MicroReg::virtualIntReg(10);
    const MicroReg vB   = MicroReg::virtualIntReg(11);
    const MicroReg vNeg = MicroReg::virtualIntReg(14);
    const MicroReg vT   = MicroReg::virtualIntReg(15);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vNeg, ApInt(0, 64), MicroOpBits::B32);
    const TriangleShape shape = openTriangle(builder, vA, vB);
    builder.emitLoadRegImm(vNeg, ApInt(1, 64), MicroOpBits::B32);
    builder.emitLoadAddressRegMem(vT, shape.result, 1, MicroOpBits::B64);
    builder.emitLoadRegReg(shape.result, vT, MicroOpBits::B64);
    builder.placeLabel(shape.join);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(13), shape.result, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(16), vNeg, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || countConditionalMoves(builder, MicroCond::Greater) != 3)
        return Result::Error;

    // The address is computed before any move, from the result's old value.
    bool seenMove = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadCondRegReg)
            seenMove = true;
        else if (inst.op == MicroInstrOpcode::LoadAddrRegMem && (seenMove || ops[1].reg != shape.result))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// An address step that reads a register the arm wrote earlier cannot run
// above the branch: the arm stays a branch.
SWC_TEST_BEGIN(BranchSimplify_AddressReadingArmResultKeepsBranch)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    const MicroReg vC = MicroReg::virtualIntReg(14);
    const MicroReg vD = MicroReg::virtualIntReg(15);
    const MicroReg vT = MicroReg::virtualIntReg(16);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(vC, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vD, ApInt(9, 64), MicroOpBits::B64);
    const TriangleShape shape = openTriangle(builder, vA, vB);
    builder.emitLoadRegReg(vC, vD, MicroOpBits::B64);
    builder.emitLoadRegImm(vD, ApInt(3, 64), MicroOpBits::B64);
    builder.emitLoadAddressRegMem(vT, vC, 1, MicroOpBits::B64);
    builder.emitLoadRegReg(shape.result, vT, MicroOpBits::B64);
    builder.placeLabel(shape.join);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(13), shape.result, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(17), vC, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(18), vD, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// An arm that writes the flags gets the compare re-issued in front of the move.
SWC_TEST_BEGIN(BranchSimplify_ConditionalUpdateReissuesCompare)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const TriangleShape shape = openTriangle(builder, vA, vB);
    builder.emitOpBinaryRegImm(shape.result, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    closeTriangle(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || countConditionalMoves(builder, MicroCond::Greater) != 1)
        return Result::Error;

    // add, then compare, then move.
    bool sawAdd     = false;
    bool sawCompare = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm)
            sawAdd = true;
        else if (inst.op == MicroInstrOpcode::CmpRegReg)
            sawCompare = sawAdd;
        else if (inst.op == MicroInstrOpcode::LoadCondRegReg && !sawCompare)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// Both updates escape the arm: best is read again on the loop backedge.
SWC_TEST_BEGIN(BranchSimplify_KeepsConditionalLoopStateReadInNextIteration)
{
    const MicroReg      value   = MicroReg::virtualIntReg(8);
    const MicroReg      best    = MicroReg::virtualIntReg(9);
    const MicroReg      index   = MicroReg::virtualIntReg(10);
    const MicroReg      current = MicroReg::virtualIntReg(11);
    MicroBuilder        builder(ctx);
    const MicroLabelRef loop = builder.createLabel();
    const MicroLabelRef join = builder.createLabel();
    builder.emitLoadRegImm(best, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(loop);
    builder.emitCmpRegImm(value, ApInt(UINT64_MAX, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, join);
    builder.emitCmpRegReg(value, best, MicroOpBits::B64);
    builder.emitLoadCondRegReg(best, value, MicroCond::AboveOrEqual, MicroOpBits::B64);
    builder.emitLoadCondRegReg(index, current, MicroCond::AboveOrEqual, MicroOpBits::B64);
    builder.placeLabel(join);
    builder.emitOpBinaryRegImm(current, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(current, ApInt(4, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
    builder.emitLoadRegReg(MicroReg::virtualIntReg(12), index, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    return anyJumpTargetsLabel(builder, join) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A load may fault on the path that skipped it: the branch stays.
SWC_TEST_BEGIN(BranchSimplify_KeepsConditionalUpdateWithGuardedLoad)
{
    const MicroReg vA = MicroReg::virtualIntReg(10);
    const MicroReg vB = MicroReg::virtualIntReg(11);
    MicroBuilder   builder(ctx);

    const TriangleShape shape = openTriangle(builder, vA, vB);
    builder.emitLoadRegMem(shape.result, vA, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(shape.result, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    closeTriangle(builder, shape);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp v, C; sete t; r = t; je .end ... for each constant, the last one falling into .end.
    // Returns .end, the label a table dispatch may name.
    MicroLabelRef emitEqualityChain(MicroBuilder& builder, std::span<const uint64_t> constants, TableDispatch dispatch = TableDispatch::None)
    {
        const MicroReg base   = MicroReg::virtualIntReg(9);
        const MicroReg value  = MicroReg::virtualIntReg(10);
        const MicroReg result = MicroReg::virtualIntReg(11);
        const auto     end    = builder.createLabel();
        emitTableDispatch(builder, dispatch, end);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B32);
        for (size_t i = 0; i < constants.size(); ++i)
        {
            const MicroReg flag = MicroReg::virtualIntReg(static_cast<uint32_t>(20 + i));
            builder.emitCmpRegImm(value, ApInt(constants[i], 64), MicroOpBits::B32);
            builder.emitSetCondReg(flag, MicroCond::Equal);
            builder.emitLoadRegReg(result, flag, MicroOpBits::B8);
            if (i + 1 < constants.size())
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, end);
        }
        builder.placeLabel(end);
        builder.emitLoadZeroExtendRegReg(CallConv::get(CallConvKind::Swag).intReturn, result, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitRet();
        return end;
    }
}

SWC_TEST_BEGIN(BranchSimplify_EqualityChainBecomesBitTest)
{
    MicroBuilder                  builder(ctx);
    const std::array<uint64_t, 4> constants = {32, 9, 10, 13};
    emitEqualityChain(builder, constants);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || countLoadImmValue(builder, (1ULL << 32) | (1ULL << 9) | (1ULL << 10) | (1ULL << 13)) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    enum class BranchChainShape
    {
        ExitsWhenOther, // The last link jumps away and falls into the shared target.
        JumpsWhenEqual, // Every link jumps to the shared target.
        ReadsCopy,      // The code past the chain reads the copy made inside it.
        RedefinedCopy,  // The copy made inside the chain has another definition.
    };

    // cmp.b8 v, C0; je .hit; w = zext v; cmp.b32 w, Ci; je .hit ...
    void emitEqualityBranchChain(MicroBuilder& builder, std::span<const uint64_t> constants, BranchChainShape shape)
    {
        const MicroReg base   = MicroReg::virtualIntReg(9);
        const MicroReg value  = MicroReg::virtualIntReg(10);
        const MicroReg wide   = MicroReg::virtualIntReg(11);
        const MicroReg result = CallConv::get(CallConvKind::Swag).intReturn;
        const auto     hit    = builder.createLabel();
        const auto     other  = builder.createLabel();
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B8);
        if (shape == BranchChainShape::RedefinedCopy)
            builder.emitLoadRegImm(wide, ApInt(uint64_t{7}, 64), MicroOpBits::B64);
        for (size_t i = 0; i < constants.size(); ++i)
        {
            if (i == 1)
                builder.emitLoadZeroExtendRegReg(wide, value, MicroOpBits::B32, MicroOpBits::B8);
            if (i == 0)
                builder.emitCmpRegImm(value, ApInt(constants[i], 64), MicroOpBits::B8);
            else
                builder.emitCmpRegImm(wide, ApInt(constants[i], 64), MicroOpBits::B32);
            if (i + 1 == constants.size() && shape != BranchChainShape::JumpsWhenEqual)
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, other);
            else
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, hit);
        }

        const auto emitHit = [&] {
            builder.placeLabel(hit);
            if (shape == BranchChainShape::RedefinedCopy)
                builder.emitLoadMemReg(base, 8, wide, MicroOpBits::B32);
            builder.emitLoadMemImm(base, 4, ApInt(uint64_t{1}, 32), MicroOpBits::B32);
            builder.emitLoadRegImm(result, ApInt(uint64_t{1}, 64), MicroOpBits::B64);
            builder.emitRet();
        };
        const auto emitOther = [&] {
            builder.placeLabel(other);
            if (shape == BranchChainShape::ReadsCopy)
                builder.emitLoadMemReg(base, 8, wide, MicroOpBits::B32);
            builder.emitLoadMemImm(base, 4, ApInt(uint64_t{2}, 32), MicroOpBits::B32);
            builder.emitLoadRegImm(result, ApInt(uint64_t{2}, 64), MicroOpBits::B64);
            builder.emitRet();
        };
        if (shape == BranchChainShape::JumpsWhenEqual)
        {
            emitOther();
            emitHit();
        }
        else
        {
            emitHit();
            emitOther();
        }
    }

    // Program order of the only instruction of `op`, or SIZE_MAX.
    size_t ordinalOfOpcode(const MicroBuilder& builder, const MicroInstrOpcode op)
    {
        size_t ordinal = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == op)
                return ordinal;
            ++ordinal;
        }
        return SIZE_MAX;
    }
}

// Exits that reach the selected code become a range test and one bit test, whether
// the last link leaves or jumps like the others.
SWC_TEST_BEGIN(BranchSimplify_EqualityBranchesBecomeBitTest)
{
    const std::array<uint64_t, 4> constants = {32, 9, 10, 13};
    for (const BranchChainShape shape : {BranchChainShape::ExitsWhenOther, BranchChainShape::JumpsWhenEqual, BranchChainShape::ReadsCopy})
    {
        MicroBuilder builder(ctx);
        emitEqualityBranchChain(builder, constants, shape);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        if (countConditionalJumps(builder) != 2 || countLoadImmValue(builder, (1ULL << 32) | (1ULL << 9) | (1ULL << 10) | (1ULL << 13)) != 1)
            return Result::Error;
        // Both exits may read the copy, so it runs before the first of them.
        if (ordinalOfOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) > ordinalOfOpcode(builder, MicroInstrOpcode::JumpCond))
            return Result::Error;
    }

    // A byte never holds 269, whose low bits are 13: the compare goes and the mask leaves it out.
    MicroBuilder builder(ctx);
    emitEqualityBranchChain(builder, std::array<uint64_t, 4>{32, 269, 9, 10}, BranchChainShape::ExitsWhenOther);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    if (countConditionalJumps(builder) != 2 || countLoadImmValue(builder, (1ULL << 32) | (1ULL << 9) | (1ULL << 10)) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Constants wider apart than a word, repeated constants and a copy whose older value the
// target reads all keep their compares.
SWC_TEST_BEGIN(BranchSimplify_EqualityBranchesKept)
{
    struct Case
    {
        std::array<uint64_t, 4> constants;
        BranchChainShape        shape;
    };
    constexpr std::array cases = {
        Case{.constants = {1, 40, 100, 200}, .shape = BranchChainShape::ExitsWhenOther},
        Case{.constants = {9, 10, 9, 10}, .shape = BranchChainShape::JumpsWhenEqual},
        Case{.constants = {32, 9, 10, 9}, .shape = BranchChainShape::RedefinedCopy},
    };
    for (const Case& test : cases)
    {
        MicroBuilder builder(ctx);
        emitEqualityBranchChain(builder, test.constants, test.shape);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && inst.ops(builder.operands())[4].microOp == MicroOp::ShiftRight)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    uint32_t countBinaryRegRegOps(const MicroBuilder& builder, MicroOp op)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && inst.ops(builder.operands())[3].microOp == op)
                ++count;
        }
        return count;
    }

    // `c - '0' <= 9 or c - 'a' <= 5 or c - 'A' <= 5` once its ranges fold.
    // `storeInSecond` makes the second link write memory.
    // Returns .end, the label a table dispatch may name.
    MicroLabelRef emitRangeChain(MicroBuilder& builder, bool storeInSecond, TableDispatch dispatch = TableDispatch::None)
    {
        constexpr uint64_t lows[]  = {0x30, 0x61, 0x41};
        constexpr uint64_t spans[] = {9, 5, 5};
        const MicroReg     base    = MicroReg::virtualIntReg(9);
        const MicroReg     value   = MicroReg::virtualIntReg(10);
        const MicroReg     result  = MicroReg::virtualIntReg(11);
        const auto         end     = builder.createLabel();
        emitTableDispatch(builder, dispatch, end);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B32);
        for (uint32_t i = 0; i < 3; ++i)
        {
            const MicroReg index = MicroReg::virtualIntReg(20 + i);
            const MicroReg flag  = MicroReg::virtualIntReg(30 + i);
            builder.emitLoadAddressRegMem(index, value, (0 - lows[i]), MicroOpBits::B32);
            if (storeInSecond && i == 1)
                builder.emitLoadMemReg(base, 8, index, MicroOpBits::B32);
            builder.emitCmpRegImm(index, ApInt(spans[i], 64), MicroOpBits::B32);
            builder.emitSetCondReg(flag, MicroCond::BelowOrEqual);
            builder.emitLoadRegReg(result, flag, MicroOpBits::B8);
            if (i < 2)
                builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, end);
        }
        builder.placeLabel(end);
        builder.emitLoadZeroExtendRegReg(CallConv::get(CallConvKind::Swag).intReturn, result, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitRet();
        return end;
    }
}

// Constants farther apart than a word are no bit test, but the short chain of
// compares still folds into one byte OR.
SWC_TEST_BEGIN(BranchSimplify_WideEqualityChainBecomesOr)
{
    MicroBuilder                  builder(ctx);
    const std::array<uint64_t, 3> constants = {1, 40, 200};
    emitEqualityChain(builder, constants);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || countBinaryRegRegOps(builder, MicroOp::Or) != 2 || ordinalOfOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) != SIZE_MAX)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Range tests OR-ed by early exits run unconditionally.
SWC_TEST_BEGIN(BranchSimplify_RangeChainBecomesBranchless)
{
    MicroBuilder builder(ctx);
    emitRangeChain(builder, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || countBinaryRegRegOps(builder, MicroOp::Or) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A link that writes memory must not run on the path that already left.
SWC_TEST_BEGIN(BranchSimplify_RangeChainWithStoreKept)
{
    MicroBuilder builder(ctx);
    emitRangeChain(builder, true);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `n == 3 or (n == 2 and cell[0] != 0)` as the `or` lowering leaves it, with
    // the two tests of `n` given by `first` and `second`.
    void emitExclusiveOr(MicroBuilder& builder, MicroCond firstCond, uint64_t firstImm, MicroCond secondCond, uint64_t secondImm)
    {
        const MicroReg base   = MicroReg::virtualIntReg(9);
        const MicroReg count  = MicroReg::virtualIntReg(10);
        const MicroReg cell   = MicroReg::virtualIntReg(11);
        const MicroReg first  = MicroReg::virtualIntReg(20);
        const MicroReg second = MicroReg::virtualIntReg(21);
        const MicroReg loaded = MicroReg::virtualIntReg(22);
        const MicroReg alive  = MicroReg::virtualIntReg(23);
        const MicroReg result = MicroReg::virtualIntReg(30);
        const MicroReg inner  = MicroReg::virtualIntReg(31);
        const auto     join   = builder.createLabel();
        const auto     end    = builder.createLabel();
        MicroCond      failed = MicroCond::Unconditional;
        if (!MicroPassHelpers::invertCondition(failed, secondCond))
            return;

        builder.emitLoadRegMem(count, base, 0, MicroOpBits::B8);
        builder.emitLoadRegMem(cell, base, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(firstImm, 64), MicroOpBits::B8);
        builder.emitSetCondReg(first, firstCond);
        builder.emitLoadRegReg(result, first, MicroOpBits::B8);
        builder.emitJumpToLabel(firstCond, MicroOpBits::B32, end);
        builder.emitCmpRegImm(count, ApInt(secondImm, 64), MicroOpBits::B8);
        builder.emitSetCondReg(second, secondCond);
        builder.emitLoadRegReg(inner, second, MicroOpBits::B8);
        builder.emitJumpToLabel(failed, MicroOpBits::B32, join);
        builder.emitLoadRegMem(loaded, cell, 0, MicroOpBits::B8);
        builder.emitCmpRegImm(loaded, ApInt(0, 64), MicroOpBits::B8);
        builder.emitSetCondReg(alive, MicroCond::NotEqual);
        builder.emitLoadRegReg(inner, alive, MicroOpBits::B8);
        builder.placeLabel(join);
        builder.emitLoadRegReg(result, inner, MicroOpBits::B8);
        builder.placeLabel(end);
        builder.emitLoadZeroExtendRegReg(CallConv::get(CallConvKind::Swag).intReturn, result, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitRet();
    }

    // Whether the load of the cell still comes after every conditional jump.
    bool loadStaysGuarded(const MicroBuilder& builder)
    {
        bool jumpSeen = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::JumpCond && ops && ops[0].cpuCond != MicroCond::Unconditional)
                jumpSeen = true;
            else if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == MicroReg::virtualIntReg(22))
                return jumpSeen;
        }
        return false;
    }
}

// `n == 3` excludes `n == 2`: the early exit goes, the test of 2 keeps the load guarded.
SWC_TEST_BEGIN(BranchSimplify_ExclusiveOrExitMerges)
{
    MicroBuilder builder(ctx);
    emitExclusiveOr(builder, MicroCond::Equal, 3, MicroCond::Equal, 2);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1 || !loadStaysGuarded(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `n < 10` excludes `n > 20`: ranges merge as values do.
SWC_TEST_BEGIN(BranchSimplify_ExclusiveRangeOrExitMerges)
{
    MicroBuilder builder(ctx);
    emitExclusiveOr(builder, MicroCond::Below, 10, MicroCond::Above, 20);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 1 || !loadStaysGuarded(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `n <= 5` and `n >= 5` both hold at 5, where the right side must not run: both exits stay.
SWC_TEST_BEGIN(BranchSimplify_OverlappingOrExitKept)
{
    MicroBuilder builder(ctx);
    emitExclusiveOr(builder, MicroCond::BelowOrEqual, 5, MicroCond::AboveOrEqual, 5);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 2 || !loadStaysGuarded(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // x > y ? 1 : -zext(x < y), the diamond `x > y ? 1 : (x < y ? -1 : 0)`
    // leaves. `plainElse` replaces the negated byte with a loaded value. Returns
    // the else label, the one a table dispatch may name.
    MicroLabelRef emitSignDiamond(MicroBuilder& builder, MicroCond branchCond, MicroCond lessCond, bool plainElse, bool mirrored = false, TableDispatch dispatch = TableDispatch::None)
    {
        const MicroReg base   = MicroReg::virtualIntReg(9);
        const MicroReg value  = MicroReg::virtualIntReg(10);
        const MicroReg other  = MicroReg::virtualIntReg(11);
        const MicroReg result = MicroReg::virtualIntReg(12);
        const MicroReg flag   = MicroReg::virtualIntReg(13);
        const MicroReg wide   = MicroReg::virtualIntReg(14);
        const auto     other_ = builder.createLabel();
        const auto     end    = builder.createLabel();
        emitTableDispatch(builder, dispatch, other_);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(other, base, 8, MicroOpBits::B64);
        builder.emitCmpRegReg(value, other, MicroOpBits::B64);
        builder.emitJumpToLabel(branchCond, MicroOpBits::B32, other_);
        builder.emitLoadRegImm(result, ApInt(mirrored ? 0xFFFFFFFFFFFFFFFF : 1, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, end);
        builder.placeLabel(other_);
        builder.emitCmpRegReg(value, other, MicroOpBits::B64);
        builder.emitSetCondReg(flag, lessCond);
        builder.emitLoadZeroExtendRegReg(wide, flag, MicroOpBits::B64, MicroOpBits::B8);
        if (plainElse)
            builder.emitLoadRegMem(wide, base, 16, MicroOpBits::B64);
        if (!mirrored)
            builder.emitOpUnaryReg(wide, MicroOp::Negate, MicroOpBits::B64);
        builder.emitLoadRegReg(result, wide, MicroOpBits::B64);
        builder.placeLabel(end);
        builder.emitLoadMemReg(base, 24, result, MicroOpBits::B64);
        builder.emitRet();
        return other_;
    }

    bool hasSignedByteExtend(const MicroBuilder& builder)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::LoadSignedExtRegReg && inst.ops(builder.operands())[3].opBits == MicroOpBits::B8)
                return true;
        }
        return false;
    }
}

// The signed three-way sign becomes setg - setl.
SWC_TEST_BEGIN(BranchSimplify_SignDiamondBecomesByteDifference)
{
    MicroBuilder builder(ctx);
    emitSignDiamond(builder, MicroCond::LessOrEqual, MicroCond::Less, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || !hasSignedByteExtend(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The unsigned one becomes seta - setb.
SWC_TEST_BEGIN(BranchSimplify_UnsignedSignDiamondBecomesByteDifference)
{
    MicroBuilder builder(ctx);
    emitSignDiamond(builder, MicroCond::BelowOrEqual, MicroCond::Below, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || !hasSignedByteExtend(builder))
        return Result::Error;
    bool above = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::SetCondReg && inst.ops(builder.operands())[1].cpuCond == MicroCond::Above)
            above = true;
    }
    return above ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A mixed signed branch and unsigned byte is no sign.
SWC_TEST_BEGIN(BranchSimplify_MixedSignDiamondKept)
{
    MicroBuilder builder(ctx);
    emitSignDiamond(builder, MicroCond::LessOrEqual, MicroCond::Below, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (hasSignedByteExtend(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An arm that negates something else is no sign either.
SWC_TEST_BEGIN(BranchSimplify_SignDiamondWithOtherValueKept)
{
    MicroBuilder builder(ctx);
    emitSignDiamond(builder, MicroCond::LessOrEqual, MicroCond::Less, true);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (hasSignedByteExtend(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // switch on a loaded key: `values[i]` for `keys[i]`, the default otherwise.
    // `returns` makes every arm return; otherwise they join after loading.
    // Returns the second case's label, the one a table dispatch may name.
    MicroLabelRef emitConstantSwitch(MicroBuilder& builder, std::span<const uint64_t> keys, std::span<const uint64_t> values, uint64_t fallback, bool returns, bool readArm, MicroOpBits keyBits = MicroOpBits::B32, TableDispatch dispatch = TableDispatch::None)
    {
        const MicroReg             base   = MicroReg::virtualIntReg(9);
        const MicroReg             key    = MicroReg::virtualIntReg(10);
        const MicroReg             result = returns ? CallConv::get(CallConvKind::Swag).intReturn : MicroReg::virtualIntReg(11);
        SmallVector<MicroLabelRef> arms;
        for (size_t i = 0; i < keys.size(); ++i)
            arms.push_back(builder.createLabel());
        const auto fallbackLabel = builder.createLabel();
        const auto end           = builder.createLabel();
        emitTableDispatch(builder, dispatch, arms[1]);

        builder.emitLoadRegMem(key, base, 0, keyBits);
        if (!returns)
            builder.emitLoadRegImm(result, ApInt(fallback, 64), MicroOpBits::B32);
        for (size_t i = 0; i < keys.size(); ++i)
        {
            builder.emitCmpRegImm(key, ApInt(keys[i], 64), keyBits);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, arms[i]);
        }
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, returns ? fallbackLabel : end);
        for (size_t i = 0; i < keys.size(); ++i)
        {
            builder.placeLabel(arms[i]);
            if (readArm && i == 1)
                builder.emitLoadRegMem(result, base, 4, MicroOpBits::B32);
            else
                builder.emitLoadRegImm(result, ApInt(values[i], 64), MicroOpBits::B32);
            if (returns)
                builder.emitRet();
            else if (i + 1 < keys.size())
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, end);
        }
        if (returns)
        {
            builder.placeLabel(fallbackLabel);
            builder.emitLoadRegImm(result, ApInt(fallback, 64), MicroOpBits::B32);
            builder.emitRet();
        }
        builder.placeLabel(end);
        if (!returns)
            builder.emitLoadMemReg(base, 8, result, MicroOpBits::B32);
        builder.emitRet();
        return arms[1];
    }
}

// Returning a small constant per case reads a constant table at the index.
SWC_TEST_BEGIN(BranchSimplify_ReturningSwitchBecomesLookupTable)
{
    MicroBuilder                  builder(ctx);
    const std::array<uint64_t, 3> keys   = {0, 1, 2};
    const std::array<uint64_t, 3> values = {1, 4, 9};
    emitConstantSwitch(builder, keys, values, 16, true, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Cases that join after their loads take the default from before the chain;
// the negative entries are sign-extended from their packed width.
SWC_TEST_BEGIN(BranchSimplify_JoiningSwitchBecomesPackedTable)
{
    MicroBuilder                  builder(ctx);
    const std::array<uint64_t, 4> keys   = {0x30, 0x31, 0x35, 0x37};
    const std::array<uint64_t, 4> values = {0, 1, 5, 70};
    emitConstantSwitch(builder, keys, values, 0xFFFFFFFF, false, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An arm that loads from memory is no table entry.
SWC_TEST_BEGIN(BranchSimplify_SwitchWithLoadedArmKept)
{
    MicroBuilder                  builder(ctx);
    const std::array<uint64_t, 3> keys   = {0, 1, 2};
    const std::array<uint64_t, 3> values = {1, 4, 9};
    emitConstantSwitch(builder, keys, values, 16, true, true);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0 || countConditionalJumps(builder) == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Keys spread over the whole word are no table, even when their span wraps.
SWC_TEST_BEGIN(BranchSimplify_WholeWordSwitchKept)
{
    MicroBuilder                  builder(ctx);
    const std::array<uint64_t, 3> keys   = {0, 1, 0xFFFFFFFFFFFFFFFF};
    const std::array<uint64_t, 3> values = {1, 2, 3};
    emitConstantSwitch(builder, keys, values, 0, true, false, MicroOpBits::B64);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0 || countConditionalJumps(builder) == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Entries too wide for one register still make a table, in memory.
SWC_TEST_BEGIN(BranchSimplify_WideSwitchBecomesLookupTable)
{
    MicroBuilder                  builder(ctx);
    const std::array<uint64_t, 4> keys   = {0, 1, 2, 3};
    const std::array<uint64_t, 4> values = {0x10000, 0x20000, 0x30000, 0x40000};
    emitConstantSwitch(builder, keys, values, 0x50000, true, false);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `case 'a' to 'z'` enters its arm on the value inside and falls to the next case otherwise: one
// unsigned compare of the offset. Two bounds of another order or another register stay.
SWC_TEST_BEGIN(BranchSimplify_RangeThatEntersAnArmIsOneCompare)
{
    enum class Kind : uint8_t
    {
        LowFirst,
        HighFirst,
        Signed,
        Empty,
        OtherRegister,
    };
    for (const Kind kind : {Kind::LowFirst, Kind::HighFirst, Kind::Signed, Kind::Empty, Kind::OtherRegister})
    {
        const MicroReg base  = MicroReg::virtualIntReg(9);
        const MicroReg key   = MicroReg::virtualIntReg(10);
        const MicroReg other = MicroReg::virtualIntReg(11);
        MicroBuilder   builder(ctx);
        const auto     arm  = builder.createLabel();
        const auto     next = builder.createLabel();

        builder.emitLoadRegMem(key, base, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(other, base, 4, MicroOpBits::B32);
        const bool highFirst = kind == Kind::HighFirst;
        builder.emitCmpRegImm(key, ApInt(highFirst || kind == Kind::Empty ? 'z' : 'a', 64), MicroOpBits::B32);
        builder.emitJumpToLabel(kind == Kind::Signed ? MicroCond::Less : highFirst ? MicroCond::Above
                                                                                   : MicroCond::Below,
                                MicroOpBits::B32, next);
        builder.emitCmpRegImm(kind == Kind::OtherRegister ? other : key, ApInt(highFirst || kind == Kind::Empty ? 'a' : 'z', 64), MicroOpBits::B32);
        builder.emitJumpToLabel(kind == Kind::Signed ? MicroCond::LessOrEqual : highFirst ? MicroCond::AboveOrEqual
                                                                                          : MicroCond::BelowOrEqual,
                                MicroOpBits::B32, arm);
        builder.placeLabel(next);
        builder.emitLoadMemReg(base, 8, other, MicroOpBits::B32);
        builder.placeLabel(arm);
        builder.emitLoadMemReg(base, 12, key, MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const uint32_t jumps = countConditionalJumps(builder);
        uint32_t       subs  = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && inst.ops(builder.operands())[2].microOp == MicroOp::Subtract)
                ++subs;
        }
        const bool folds = kind == Kind::LowFirst || kind == Kind::HighFirst || kind == Kind::Signed;
        if (folds && (jumps != 1 || subs != 1))
            return Result::Error;
        if (!folds && subs != 0)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// `case 3, 4, 5` lowered as a range joins the table.
SWC_TEST_BEGIN(BranchSimplify_SwitchWithCaseRangeBecomesPackedTable)
{
    const MicroReg base   = MicroReg::virtualIntReg(9);
    const MicroReg key    = MicroReg::virtualIntReg(10);
    const MicroReg result = CallConv::get(CallConvKind::Swag).intReturn;
    MicroBuilder   builder(ctx);
    const auto     first    = builder.createLabel();
    const auto     second   = builder.createLabel();
    const auto     skip     = builder.createLabel();
    const auto     fallback = builder.createLabel();

    builder.emitLoadRegMem(key, base, 0, MicroOpBits::B32);
    builder.emitCmpRegImm(key, ApInt(1, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, first);
    builder.emitCmpRegImm(key, ApInt(2, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, second);
    builder.emitCmpRegImm(key, ApInt(3, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, skip);
    builder.emitCmpRegImm(key, ApInt(5, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, first);
    builder.placeLabel(skip);
    builder.emitCmpRegImm(key, ApInt(8, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, second);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, fallback);
    builder.placeLabel(first);
    builder.emitLoadRegImm(result, ApInt(31, 64), MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(second);
    builder.emitLoadRegImm(result, ApInt(28, 64), MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(fallback);
    builder.emitLoadRegImm(result, ApInt(30, 64), MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The last case may leave for the default on inequality and fall into its arm.
SWC_TEST_BEGIN(BranchSimplify_SwitchFallingIntoLastCaseBecomesPackedTable)
{
    const MicroReg base   = MicroReg::virtualIntReg(9);
    const MicroReg key    = MicroReg::virtualIntReg(10);
    const MicroReg result = CallConv::get(CallConvKind::Swag).intReturn;
    MicroBuilder   builder(ctx);
    const auto     first    = builder.createLabel();
    const auto     second   = builder.createLabel();
    const auto     fallback = builder.createLabel();

    builder.emitLoadRegMem(key, base, 0, MicroOpBits::B32);
    builder.emitCmpRegImm(key, ApInt(1, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, first);
    builder.emitCmpRegImm(key, ApInt(2, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, second);
    builder.emitCmpRegImm(key, ApInt(4, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, fallback);
    builder.placeLabel(first);
    builder.emitLoadRegImm(result, ApInt(31, 64), MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(second);
    builder.emitLoadRegImm(result, ApInt(28, 64), MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(fallback);
    builder.emitLoadRegImm(result, ApInt(30, 64), MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// x < y ? -1 : (x > y ? 1 : 0) branches the other way and becomes the same
// byte difference.
SWC_TEST_BEGIN(BranchSimplify_MirroredSignDiamondBecomesByteDifference)
{
    MicroBuilder builder(ctx);
    emitSignDiamond(builder, MicroCond::GreaterOrEqual, MicroCond::Greater, false, true);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (countConditionalJumps(builder) != 0 || !hasSignedByteExtend(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The mirrored arm must test `x > y`: `x < y` there is another function.
SWC_TEST_BEGIN(BranchSimplify_MirroredSignDiamondWithLessKept)
{
    MicroBuilder builder(ctx);
    emitSignDiamond(builder, MicroCond::GreaterOrEqual, MicroCond::Less, false, true);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

    if (hasSignedByteExtend(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // comiss x, y ; j(cond) .E ; d = p ; jmp .J ; .E: d = q ; .J: ret
    // Returns .E, the label a table dispatch may name.
    MicroLabelRef emitFloatSelect(MicroBuilder& builder, MicroCond cond, bool fallTakesLeft, TableDispatch dispatch = TableDispatch::None)
    {
        const MicroReg x = MicroReg::virtualFloatReg(10);
        const MicroReg y = MicroReg::virtualFloatReg(11);
        const MicroReg d = MicroReg::virtualFloatReg(12);

        const MicroLabelRef elseLabel = builder.createLabel();
        const MicroLabelRef joinLabel = builder.createLabel();
        emitTableDispatch(builder, dispatch, elseLabel);
        builder.emitCmpRegReg(x, y, MicroOpBits::B32);
        builder.emitJumpToLabel(cond, MicroOpBits::B32, elseLabel);
        builder.emitLoadRegReg(d, fallTakesLeft ? x : y, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, joinLabel);
        builder.placeLabel(elseLabel);
        builder.emitLoadRegReg(d, fallTakesLeft ? y : x, MicroOpBits::B32);
        builder.placeLabel(joinLabel);
        builder.emitLoadRegReg(CallConv::get(CallConvKind::Swag).floatReturn, d, MicroOpBits::B32);
        builder.emitRet();
        return elseLabel;
    }

    MicroOp floatSelectOp(const MicroBuilder& builder)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && (ops[3].microOp == MicroOp::FloatMax || ops[3].microOp == MicroOp::FloatMin))
                return ops[3].microOp;
        }
        return MicroOp::Move;
    }
}

// x > y ? x : y is maxss, x > y ? y : x minss.
SWC_TEST_BEGIN(BranchSimplify_FloatSelectOfComparedValues_BecomesMinMax)
{
    {
        MicroBuilder builder(ctx);
        emitFloatSelect(builder, MicroCond::BelowOrEqual, true);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        if (floatSelectOp(builder) != MicroOp::FloatMax || countConditionalJumps(builder) != 0)
            return Result::Error;
    }
    {
        MicroBuilder builder(ctx);
        emitFloatSelect(builder, MicroCond::BelowOrEqual, false);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        if (floatSelectOp(builder) != MicroOp::FloatMin || countConditionalJumps(builder) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// if (v > bound) v = bound is minss bound, v, whether the arm copies the compared register or loads the
// constant again. A value that enters the line from elsewhere may be carried by a loop, and keeps its
// branch, as does the test that equality passes.
SWC_TEST_BEGIN(BranchSimplify_FloatClamp_BecomesMinMax)
{
    struct Shape
    {
        MicroCond skip;
        bool      boundFirst;
        bool      reloads;
        uint64_t  armConstant;
        bool      definesValue;
        MicroOp   expected; // Move when the branch must stay
    };
    constexpr Shape shapes[] = {
        {MicroCond::BelowOrEqual, false, false, 0, true, MicroOp::FloatMin},
        {MicroCond::BelowOrEqual, true, false, 0, true, MicroOp::FloatMax},
        {MicroCond::Above, false, false, 0, true, MicroOp::FloatMax},
        {MicroCond::Above, true, false, 0, true, MicroOp::FloatMin},
        {MicroCond::BelowOrEqual, false, true, 0x437F0000, true, MicroOp::FloatMin},
        {MicroCond::BelowOrEqual, false, true, 0x437E0000, true, MicroOp::Move},
        {MicroCond::Below, false, false, 0, true, MicroOp::Move},
        {MicroCond::BelowOrEqual, false, false, 0, false, MicroOp::Move},
    };
    constexpr MicroReg value  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg bound  = MicroReg::virtualFloatReg(2);
    constexpr MicroReg loaded = MicroReg::virtualFloatReg(3);
    const auto&        conv   = CallConv::get(CallConvKind::Swag);
    for (const Shape& shape : shapes)
    {
        MicroBuilder builder(ctx);
        const auto   join = builder.createLabel();
        const auto   loop = builder.createLabel();
        builder.emitLoadRegReg(value, conv.floatArgRegs[0], MicroOpBits::B32);
        if (!shape.definesValue)
            builder.placeLabel(loop);
        builder.emitLoadRegImm(bound, ApInt(0x437F0000, 32), MicroOpBits::B32);
        builder.emitCmpRegReg(shape.boundFirst ? bound : value, shape.boundFirst ? value : bound, MicroOpBits::B32);
        builder.emitJumpToLabel(shape.skip, MicroOpBits::B32, join);
        if (shape.reloads)
            builder.emitLoadRegImm(loaded, ApInt(shape.armConstant, 32), MicroOpBits::B32);
        builder.emitLoadRegReg(value, shape.reloads ? loaded : bound, MicroOpBits::B32);
        builder.placeLabel(join);
        if (!shape.definesValue)
        {
            builder.emitOpBinaryRegImm(conv.intArgRegs[1], ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        }
        builder.emitLoadRegReg(conv.floatReturn, value, MicroOpBits::B32);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        MicroOp found = MicroOp::Move;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op != MicroInstrOpcode::OpBinaryRegRegReg)
                continue;
            found = ops[4].microOp;
            // The first operand is the one a strict order keeps, and the second the answer to a NaN.
            if (ops[0].reg != value || ops[1].reg != (shape.skip == MicroCond::Above ? value : bound))
                return Result::Error;
        }
        const uint32_t jumps = (shape.expected == MicroOp::Move ? 1u : 0u) + (shape.definesValue ? 0u : 1u);
        if (found != shape.expected || countConditionalJumps(builder) != jumps)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// x >= y ? x : y keeps x on equal values, which maxss would not.
SWC_TEST_BEGIN(BranchSimplify_FloatSelectOnNonStrictTest_Kept)
{
    MicroBuilder builder(ctx);
    emitFloatSelect(builder, MicroCond::Below, true);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    if (floatSelectOp(builder) != MicroOp::Move)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `links` short-circuit `and` links, each `cmp ; setge T ; D = T ; jl .J`,
    // a last `cmp ; setl T ; D = T`, and `.J: rax = D ; ret`.
    void emitAndChainReturn(MicroBuilder& builder, uint32_t links)
    {
        constexpr MicroReg  result = MicroReg::virtualIntReg(1);
        const MicroLabelRef join   = builder.createLabel();
        for (uint32_t link = 0; link < links; ++link)
        {
            const MicroReg left  = MicroReg::virtualIntReg(10 + link * 3);
            const MicroReg right = MicroReg::virtualIntReg(11 + link * 3);
            const MicroReg flag  = MicroReg::virtualIntReg(12 + link * 3);
            builder.emitLoadRegMem(left, MicroReg::intReg(1), link * 8, MicroOpBits::B32);
            builder.emitLoadRegMem(right, MicroReg::intReg(1), link * 8 + 4, MicroOpBits::B32);
            builder.emitCmpRegReg(left, right, MicroOpBits::B32);
            builder.emitSetCondReg(flag, MicroCond::GreaterOrEqual);
            builder.emitLoadRegReg(result, flag, MicroOpBits::B8);
            builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, join);
        }
        constexpr MicroReg lastFlag = MicroReg::virtualIntReg(99);
        builder.emitCmpRegReg(MicroReg::intReg(2), MicroReg::intReg(8), MicroOpBits::B32);
        builder.emitSetCondReg(lastFlag, MicroCond::Less);
        builder.emitLoadRegReg(result, lastFlag, MicroOpBits::B8);
        builder.placeLabel(join);
        builder.emitLoadRegReg(MicroReg::intReg(0), result, MicroOpBits::B8);
        builder.emitRet();
    }

    Result runLateBranchSimplifyPass(MicroBuilder& builder)
    {
        MicroBranchSimplifyPass pass(true);
        MicroPassManager        passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        return builder.runPasses(passManager, nullptr, passContext);
    }
}

// Two exits pin the result to zero: they go to one block that sets it.
SWC_TEST_BEGIN(BranchSimplify_ShortCircuitExitsTakeTheirConstant)
{
    MicroBuilder builder(ctx);
    emitAndChainReturn(builder, 2);
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    if (countLoadImmValue(builder, 0) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// One exit does not pay for the block.
SWC_TEST_BEGIN(BranchSimplify_SingleShortCircuitExitKept)
{
    MicroBuilder builder(ctx);
    emitAndChainReturn(builder, 1);
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    if (countLoadImmValue(builder, 0) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp ; jae .E ; D = [base] (or D += [base]) ; jmp .J ; .E: D = 0 (or clear D) ; .J: store D ; ret
    // Returns .E, the label a table dispatch may name.
    MicroLabelRef emitLoadOrZeroDiamond(MicroBuilder& builder, bool thenReadsResult, bool clearElse = false, TableDispatch dispatch = TableDispatch::None)
    {
        constexpr MicroReg  result = MicroReg::virtualIntReg(1);
        constexpr MicroReg  base   = MicroReg::virtualIntReg(2);
        const MicroLabelRef other  = builder.createLabel();
        const MicroLabelRef join   = builder.createLabel();
        emitTableDispatch(builder, dispatch, other);
        builder.emitLoadRegMem(base, MicroReg::intReg(1), 0, MicroOpBits::B64);
        builder.emitLoadRegMem(result, MicroReg::intReg(1), 8, MicroOpBits::B64);
        builder.emitCmpRegReg(MicroReg::intReg(2), MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, other);
        if (thenReadsResult)
            builder.emitOpBinaryRegMem(result, base, 0, MicroOp::Add, MicroOpBits::B32);
        else
            builder.emitLoadRegMem(result, base, 0, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(other);
        if (clearElse)
            builder.emitClearReg(result, MicroOpBits::B64);
        else
            builder.emitLoadRegImm(result, ApInt(0, 64), MicroOpBits::B32);
        builder.placeLabel(join);
        builder.emitLoadMemReg(MicroReg::intReg(1), 16, result, MicroOpBits::B32);
        builder.emitRet();
        return other;
    }

    uint32_t countUnconditionalJumps(const MicroBuilder& builder)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::JumpCond && inst.ops(builder.operands())[0].cpuCond == MicroCond::Unconditional)
                ++count;
        }
        return count;
    }
}

// The zero arm runs before the branch, and the jump over it goes.
SWC_TEST_BEGIN(BranchSimplify_CheapElseArmSpeculated)
{
    MicroBuilder builder(ctx);
    emitLoadOrZeroDiamond(builder, false);
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    return countUnconditionalJumps(builder) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A cleared else arm moves as a zero load: an xor between the compare and its
// jump would decide the jump.
SWC_TEST_BEGIN(BranchSimplify_SpeculatedClearKeepsFlags)
{
    MicroBuilder builder(ctx);
    emitLoadOrZeroDiamond(builder, false, true);
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    if (countUnconditionalJumps(builder) != 0)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::ClearReg)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A setcc reads the compare right above it, not the integer clear before the
// compare: `xor` leaves ZF set, and taking it as the flag source decided
// `setne` to 0 whatever the compared values.
SWC_TEST_BEGIN(BranchSimplify_DecidedBooleanReadsLatestCompare)
{
    MicroBuilder   builder(ctx);
    const MicroReg vZero = MicroReg::virtualIntReg(1);
    const MicroReg vFlag = MicroReg::virtualIntReg(2);
    const MicroReg vLhs  = MicroReg::virtualFloatReg(3);
    const MicroReg vRhs  = MicroReg::virtualFloatReg(4);
    builder.emitLoadRegMem(vLhs, MicroReg::intReg(1), 0, MicroOpBits::B64);
    builder.emitLoadRegMem(vRhs, MicroReg::intReg(1), 8, MicroOpBits::B64);
    builder.emitClearReg(vZero, MicroOpBits::B64);
    builder.emitLoadMemReg(MicroReg::intReg(1), 16, vZero, MicroOpBits::B64);
    builder.emitCmpRegReg(vLhs, vRhs, MicroOpBits::B64);
    builder.emitSetCondReg(vFlag, MicroCond::NotEqual);
    builder.emitLoadMemReg(MicroReg::intReg(1), 24, vFlag, MicroOpBits::B8);
    builder.emitRet();
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::SetCondReg)
            return Result::Continue;
    }
    return Result::Error;
}
SWC_TEST_END()

// A then arm that reads the result needs it untouched: the diamond stays.
SWC_TEST_BEGIN(BranchSimplify_ElseArmKeptWhenThenReadsResult)
{
    MicroBuilder builder(ctx);
    emitLoadOrZeroDiamond(builder, true);
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    return countUnconditionalJumps(builder) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // cmp C, D ; seta ; R = T ; jbe .J ; cmp D, N ; seta ; R = T' ; .J: rax = R ; ret
    // Returns .J, the label a table dispatch may name.
    MicroLabelRef emitFloatRangeAnd(MicroBuilder& builder, uint64_t negatedBits, TableDispatch dispatch = TableDispatch::None)
    {
        constexpr MicroReg  value    = MicroReg::virtualFloatReg(1);
        constexpr MicroReg  limit    = MicroReg::virtualFloatReg(2);
        constexpr MicroReg  negLimit = MicroReg::virtualFloatReg(3);
        constexpr MicroReg  result   = MicroReg::virtualIntReg(1);
        constexpr MicroReg  first    = MicroReg::virtualIntReg(2);
        constexpr MicroReg  second   = MicroReg::virtualIntReg(3);
        const MicroLabelRef join     = builder.createLabel();
        emitTableDispatch(builder, dispatch, join);
        builder.emitLoadRegMem(value, MicroReg::intReg(1), 0, MicroOpBits::B32);
        builder.emitLoadRegImm(limit, ApInt(0x3A83126F, 64), MicroOpBits::B32);
        builder.emitCmpRegReg(limit, value, MicroOpBits::B32);
        builder.emitSetCondReg(first, MicroCond::Above);
        builder.emitLoadRegReg(result, first, MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, join);
        builder.emitLoadRegImm(negLimit, ApInt(negatedBits, 64), MicroOpBits::B32);
        builder.emitCmpRegReg(value, negLimit, MicroOpBits::B32);
        builder.emitSetCondReg(second, MicroCond::Above);
        builder.emitLoadRegReg(result, second, MicroOpBits::B8);
        builder.placeLabel(join);
        builder.emitLoadRegReg(MicroReg::intReg(0), result, MicroOpBits::B8);
        builder.emitRet();
        return join;
    }

    bool hasFloatAnd(const MicroBuilder& builder)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::OpBinaryRegMem && inst.ops(builder.operands())[3].microOp == MicroOp::FloatAnd)
                return true;
        }
        return false;
    }
}

// `d < c and d > -c` tests |d| once.
SWC_TEST_BEGIN(BranchSimplify_FloatRangeBecomesAbsoluteTest)
{
    MicroBuilder builder(ctx);
    emitFloatRangeAnd(builder, 0xBA83126F);
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    return hasFloatAnd(builder) && countConditionalJumps(builder) == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Bounds that are not each other's negation keep both tests.
SWC_TEST_BEGIN(BranchSimplify_UnbalancedFloatRangeKept)
{
    MicroBuilder builder(ctx);
    emitFloatRangeAnd(builder, 0xBA000000);
    SWC_RESULT(runLateBranchSimplifyPass(builder));
    return !hasFloatAnd(builder) && countConditionalJumps(builder) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TrapEndsTheFailurePath)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef success = builder.createLabel();
    builder.emitCmpRegImm(MicroReg::intReg(1), ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, success);
    builder.emitTrap();
    builder.emitBreakpoint();
    builder.placeLabel(success);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Trap) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Breakpoint) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::Ret) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Raw copied truth can bypass a repeated zero test without assuming that
// a nonzero integer is one. Width, copy and flag boundaries remain exact: a
// copy at least as wide as the test carries the tested bits, a narrower one
// does not.
SWC_TEST_BEGIN(BranchSimplify_ThreadsCopiedZeroTestsAtTheirExactWidth)
{
    for (const MicroOpBits width : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool nonzero : {false, true})
        {
            for (uint32_t mode = 0; mode < 10; ++mode)
            {
                const MicroReg    input  = MicroReg::virtualIntReg(10);
                const MicroReg    copied = MicroReg::virtualIntReg(11);
                const MicroReg    rhs    = MicroReg::virtualIntReg(12);
                const MicroReg    output = MicroReg::virtualIntReg(13);
                const MicroReg    flags  = MicroReg::virtualIntReg(14);
                MicroBuilder      builder(ctx);
                const auto        join       = builder.createLabel();
                const auto        exit       = builder.createLabel();
                const MicroOpBits otherWidth = width == MicroOpBits::B8 ? MicroOpBits::B64 : MicroOpBits::B8;
                builder.emitLoadRegReg(copied, mode == 2 ? rhs : input, mode == 1 ? otherWidth : width);
                if (mode == 3)
                    builder.emitLoadRegReg(input, rhs, width);
                builder.emitCmpRegImm(input, ApInt(mode == 5 ? 1 : 0, 64), width);
                if (mode == 6)
                    builder.emitOpBinaryRegImm(rhs, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                if (mode == 7)
                    builder.emitLoadRegReg(copied, rhs, width);
                builder.emitJumpToLabel(nonzero ? MicroCond::NotEqual : MicroCond::Equal, MicroOpBits::B32, join);
                const auto firstJump = builder.instructions().lastInstructionRef();
                builder.emitLoadRegReg(copied, rhs, width);
                builder.placeLabel(join);
                builder.emitCmpRegImm(copied, ApInt(0, 64), mode == 4 ? otherWidth : width);
                const bool exitOnNonzero = nonzero != (mode == 9);
                builder.emitJumpToLabel(exitOnNonzero ? MicroCond::NotEqual : MicroCond::Equal, MicroOpBits::B32, exit);
                if (mode == 9)
                {
                    builder.emitSetCondReg(flags, MicroCond::Overflow);
                    builder.emitLoadMemReg(output, 8, flags, MicroOpBits::B8);
                }
                builder.emitOpBinaryRegImm(rhs, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitLoadMemReg(output, 16, rhs, MicroOpBits::B64);
                builder.placeLabel(exit);
                if (mode == 8)
                {
                    builder.emitSetCondReg(flags, MicroCond::Overflow);
                    builder.emitLoadMemReg(output, 8, flags, MicroOpBits::B8);
                }
                builder.emitLoadMemReg(output, 0, copied, width);
                builder.emitRet();

                SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
                const auto* jump      = builder.instructions().ptr(firstJump);
                const auto* ops       = jump && jump->op == MicroInstrOpcode::JumpCond ? jump->ops(builder.operands()) : nullptr;
                const bool  threaded  = ops && ops[2].valueU64 == exit.get();
                const bool  widerCopy = mode == 1 && getNumBits(otherWidth) > getNumBits(width);
                if (threaded != (mode == 0 || mode == 8 || widerCopy))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A canonical boolean's join comparison clears carry, unlike the original
// unsigned comparison. A direct exit must preserve that flag definition.
SWC_TEST_BEGIN(BranchSimplify_KeepsCanonicalJoinWhenExitReadsFlags)
{
    for (uint32_t mode = 0; mode < 3; ++mode)
    {
        const MicroReg left    = MicroReg::virtualIntReg(10);
        const MicroReg right   = MicroReg::virtualIntReg(11);
        const MicroReg other   = MicroReg::virtualIntReg(12);
        const MicroReg boolean = MicroReg::virtualIntReg(13);
        const MicroReg result  = MicroReg::virtualIntReg(14);
        const MicroReg output  = MicroReg::virtualIntReg(15);
        MicroBuilder   builder(ctx);
        const auto     join = builder.createLabel();
        const auto     exit = builder.createLabel();
        builder.emitCmpRegReg(left, right, MicroOpBits::B64);
        builder.emitSetCondReg(boolean, MicroCond::Above);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, join);
        const auto early = builder.instructions().lastInstructionRef();
        builder.emitCmpRegImm(other, ApInt(0, 64), MicroOpBits::B64);
        builder.emitSetCondReg(boolean, MicroCond::NotEqual);
        builder.placeLabel(join);
        builder.emitCmpRegImm(boolean, ApInt(0, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitOpBinaryRegImm(left, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(output, 16, left, MicroOpBits::B64);
        builder.placeLabel(exit);
        if (mode == 1)
            builder.emitOpBinaryRegImm(other, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (mode != 2)
        {
            builder.emitSetCondReg(result, MicroCond::Below);
            builder.emitLoadMemReg(output, 0, result, MicroOpBits::B8);
        }
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));
        const auto* jump = builder.instructions().ptr(early);
        const auto* ops  = jump && jump->op == MicroInstrOpcode::JumpCond ? jump->ops(builder.operands()) : nullptr;
        if (!ops || (ops[2].valueU64 == exit.get()) != (mode != 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A table dispatch ahead of a shape leaves each branch rewrite free to take
// that shape; one that names a label inside the shape keeps the shape, and
// every label the table names stays where it is.
//   Ahead     - the table names a label ahead of the shape: rewritten.
//   IntoShape - the table also names a label of the shape: kept.
SWC_TEST_BEGIN(BranchSimplify_TableDispatch_BitTestsOnlyChainsTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder                  builder(ctx);
        const std::array<uint64_t, 4> constants = {32, 9, 10, 13};
        const MicroLabelRef           named     = emitEqualityChain(builder, constants, dispatch);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool bitTest = countLoadImmValue(builder, (1ULL << 32) | (1ULL << 9) | (1ULL << 10) | (1ULL << 13)) == 1;
        if (bitTest != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TableDispatch_OrsOnlyChainsTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef named = emitRangeChain(builder, false, dispatch);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool branchless = countConditionalJumps(builder) == 0 && countBinaryRegRegOps(builder, MicroOp::Or) == 2;
        if (branchless != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TableDispatch_SignsOnlyDiamondsTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef named = emitSignDiamond(builder, MicroCond::LessOrEqual, MicroCond::Less, false, false, dispatch);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        if (hasSignedByteExtend(builder) != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TableDispatch_PacksOnlySwitchesTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder                  builder(ctx);
        const std::array<uint64_t, 3> keys   = {0, 1, 2};
        const std::array<uint64_t, 3> values = {1, 4, 9};
        const MicroLabelRef           named  = emitConstantSwitch(builder, keys, values, 16, true, false, MicroOpBits::B32, dispatch);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool table = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) == 1;
        if (table != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TableDispatch_MinMaxesOnlySelectsTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef named = emitFloatSelect(builder, MicroCond::BelowOrEqual, true, dispatch);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool minMax = floatSelectOp(builder) == MicroOp::FloatMax;
        if (minMax != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TableDispatch_SpeculatesOnlyElseArmsTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef named = emitLoadOrZeroDiamond(builder, false, false, dispatch);

        SWC_RESULT(runLateBranchSimplifyPass(builder));

        const bool speculated = countUnconditionalJumps(builder) == 0;
        if (speculated != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(BranchSimplify_TableDispatch_AbsolutesOnlyRangesTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef named = emitFloatRangeAnd(builder, 0xBA83126F, dispatch);

        SWC_RESULT(runLateBranchSimplifyPass(builder));

        if (hasFloatAnd(builder) != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp a, b ; jl .ARM ; t = x ; t *= c ; r = t ; jmp .J ; .ARM: u = x ; u *= d ; r = u ; .J: store r ; ret
    // with byte multiplies. Returns .ARM, the label a table dispatch may name.
    MicroLabelRef emitByteMultiplyDiamond(MicroBuilder& builder, TableDispatch dispatch)
    {
        constexpr MicroReg  base = MicroReg::virtualIntReg(1);
        constexpr MicroReg  x    = MicroReg::virtualIntReg(2);
        constexpr MicroReg  c    = MicroReg::virtualIntReg(3);
        constexpr MicroReg  d    = MicroReg::virtualIntReg(4);
        constexpr MicroReg  a    = MicroReg::virtualIntReg(5);
        constexpr MicroReg  b    = MicroReg::virtualIntReg(6);
        constexpr MicroReg  t    = MicroReg::virtualIntReg(7);
        constexpr MicroReg  u    = MicroReg::virtualIntReg(8);
        constexpr MicroReg  r    = MicroReg::virtualIntReg(9);
        const MicroLabelRef arm  = builder.createLabel();
        const MicroLabelRef join = builder.createLabel();
        emitTableDispatch(builder, dispatch, arm);
        builder.emitLoadRegMem(x, base, 0, MicroOpBits::B8);
        builder.emitLoadRegMem(c, base, 1, MicroOpBits::B8);
        builder.emitLoadRegMem(d, base, 2, MicroOpBits::B8);
        builder.emitLoadRegMem(a, base, 8, MicroOpBits::B32);
        builder.emitLoadRegMem(b, base, 16, MicroOpBits::B32);
        builder.emitCmpRegReg(a, b, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, arm);
        builder.emitLoadRegReg(t, x, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(t, c, MicroOp::MultiplyUnsigned, MicroOpBits::B8);
        builder.emitLoadRegReg(r, t, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(arm);
        builder.emitLoadRegReg(u, x, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(u, d, MicroOp::MultiplyUnsigned, MicroOpBits::B8);
        builder.emitLoadRegReg(r, u, MicroOpBits::B64);
        builder.placeLabel(join);
        builder.emitLoadMemReg(base, 24, r, MicroOpBits::B8);
        builder.emitRet();
        return arm;
    }

    // cmp a, b ; jge .F ; cmp c, d ; jne .F ; r = 1 ; jmp .J ; .F: r = 0 ; .J: store r ; ret.
    // Returns .F, the label a table dispatch may name.
    MicroLabelRef emitBooleanGuardPair(MicroBuilder& builder, TableDispatch dispatch)
    {
        constexpr MicroReg  base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg  a      = MicroReg::virtualIntReg(2);
        constexpr MicroReg  b      = MicroReg::virtualIntReg(3);
        constexpr MicroReg  c      = MicroReg::virtualIntReg(4);
        constexpr MicroReg  d      = MicroReg::virtualIntReg(5);
        constexpr MicroReg  result = MicroReg::virtualIntReg(6);
        const MicroLabelRef fail   = builder.createLabel();
        const MicroLabelRef join   = builder.createLabel();
        emitTableDispatch(builder, dispatch, fail);
        builder.emitLoadRegMem(a, base, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(b, base, 4, MicroOpBits::B32);
        builder.emitLoadRegMem(c, base, 8, MicroOpBits::B32);
        builder.emitLoadRegMem(d, base, 12, MicroOpBits::B32);
        builder.emitCmpRegReg(a, b, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, fail);
        builder.emitCmpRegReg(c, d, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, fail);
        builder.emitLoadRegImm(result, ApInt(1, 64), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(fail);
        builder.emitLoadRegImm(result, ApInt(0, 64), MicroOpBits::B32);
        builder.placeLabel(join);
        builder.emitLoadMemReg(base, 16, result, MicroOpBits::B32);
        builder.emitRet();
        return fail;
    }
}

// The byte multiply diamond erases both of its labels.
SWC_TEST_BEGIN(BranchSimplify_TableDispatch_FactorsOnlyByteMultipliesTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef named = emitByteMultiplyDiamond(builder, dispatch);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool factored = countBinaryRegRegOps(builder, MicroOp::MultiplyUnsigned) == 1;
        if (factored != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A guard pair erases the label both guards leave for.
SWC_TEST_BEGIN(BranchSimplify_TableDispatch_CombinesOnlyGuardPairsTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef named = emitBooleanGuardPair(builder, dispatch);

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool combined = countConditionalJumps(builder) == 0;
        if (combined != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, named))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The walk that proves `n <= 0` false after `n == 0` was left climbs through a
// label nothing else reaches; a table that names it reaches it with any `n`.
SWC_TEST_BEGIN(BranchSimplify_TableDispatch_ImpliesOnlyThroughLabelsTheTableCannotEnter)
{
    for (const TableDispatch dispatch : {TableDispatch::Ahead, TableDispatch::IntoShape})
    {
        constexpr MicroReg  vBase = MicroReg::virtualIntReg(1);
        constexpr MicroReg  vN    = MicroReg::virtualIntReg(2);
        MicroBuilder        builder(ctx);
        const MicroLabelRef labelRet  = builder.createLabel();
        const MicroLabelRef labelMid  = builder.createLabel();
        const MicroLabelRef labelSkip = builder.createLabel();

        builder.emitLoadRegImm(vBase, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(vN, vBase, 0, MicroOpBits::B64);
        emitTableDispatch(builder, dispatch, labelMid);
        builder.emitCmpRegImm(vN, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, labelRet);
        builder.placeLabel(labelMid);
        builder.emitCmpRegImm(vN, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, labelSkip);
        builder.emitLoadMemReg(vBase, 8, vN, MicroOpBits::B64);
        builder.placeLabel(labelSkip);
        builder.placeLabel(labelRet);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool folded = countConditionalJumps(builder) == 1;
        if (folded != (dispatch == TableDispatch::Ahead) || !keepsTableDispatch(builder, dispatch, labelMid))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A select between two cells at adjacent offsets of one base becomes one indexed load. Cells of
// the stack frame are separate locals that stack promotion takes one by one, so a frame base
// keeps its diamond; a base of any other memory forms the indexed load.
SWC_TEST_BEGIN(BranchSimplify_AdjacentCellSelectKeepsFrameLocalsApart)
{
    const MicroReg value = MicroReg::virtualIntReg(10);
    const MicroReg flag  = MicroReg::virtualIntReg(11);
    const MicroReg heap  = MicroReg::virtualIntReg(12);
    const MicroReg frame = MicroReg::virtualIntReg(13);
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg base = variant == 0 ? heap : frame;
        if (variant == 1)
            builder.emitLoadAddressRegMem(frame, CallConv::get(CallConvKind::Swag).stackPointer, 0x38, MicroOpBits::B64);

        const MicroLabelRef arm  = builder.createLabel();
        const MicroLabelRef join = builder.createLabel();
        builder.emitCmpRegImm(flag, ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, arm);
        builder.emitLoadRegMem(value, base, 0x3C, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(arm);
        builder.emitLoadRegMem(value, base, 0x38, MicroOpBits::B32);
        builder.placeLabel(join);
        builder.emitLoadMemReg(base, 0x80, value, MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroBranchSimplifyPass>(builder));

        const bool indexed = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) == 1;
        if (indexed != (variant == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

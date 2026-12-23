#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/Passes/Pass.StackAdjustNormalize.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool sameSourceCodeRef(const SourceCodeRef& left, const SourceCodeRef& right)
    {
        return left.srcViewRef == right.srcViewRef && left.tokRef == right.tokRef;
    }

    bool findStoreOffsetForSourceReg(const MicroBuilder& builder, MicroReg srcReg, uint64_t& outOffset)
    {
        outOffset = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadMemReg)
                continue;

            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (!ops || inst.numOperands < 4)
                continue;
            if (ops[1].reg != srcReg)
                continue;

            outOffset = ops[3].valueU64;
            return true;
        }

        return false;
    }
}

SWC_TEST_BEGIN(MicroStackAdjustNormalize_RemovesBodyAdjustsAndRebasesOffsets)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r10 = MicroReg::intReg(10);
    constexpr MicroReg r11 = MicroReg::intReg(11);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(rsp, 0, r10, MicroOpBits::B64);
    builder.emitLoadRegMem(rax, rsp, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Add, MicroOpBits::B64);

    builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(rsp, 32, r11, MicroOpBits::B64);
    builder.emitLoadRegMem(rax, rsp, 32, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Add, MicroOpBits::B64);

    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));

    const MicroOperandStorage& operands = builder.operands();
    if (builder.instructions().count() != 7)
        return Result::Error;

    uint32_t stackAdjustCount = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(operands);
        if (Backend::Unittest::isStackAdjust(inst, ops, rsp, MicroOp::Subtract, 56) || Backend::Unittest::isStackAdjust(inst, ops, rsp, MicroOp::Add, 56))
            ++stackAdjustCount;
    }

    if (stackAdjustCount != 2)
        return Result::Error;

    const auto beginIt = builder.instructions().view().begin();
    if (beginIt == builder.instructions().view().end())
        return Result::Error;

    if (!Backend::Unittest::isStackAdjust(*beginIt, beginIt->ops(operands), rsp, MicroOp::Subtract, 56))
        return Result::Error;

    MicroInstrRef retRef = MicroInstrRef::invalid();
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op == MicroInstrOpcode::Ret)
        {
            retRef = it.current;
            break;
        }
    }

    if (retRef.isInvalid())
        return Result::Error;

    const MicroInstrRef beforeRetRef = builder.instructions().findPreviousInstructionRef(retRef);
    const MicroInstr*   beforeRet    = builder.instructions().ptr(beforeRetRef);
    if (!beforeRet)
        return Result::Error;

    if (!Backend::Unittest::isStackAdjust(*beforeRet, beforeRet->ops(operands), rsp, MicroOp::Add, 56))
        return Result::Error;

    uint64_t firstStoreOffset  = 0;
    uint64_t secondStoreOffset = 0;
    if (!findStoreOffsetForSourceReg(builder, r10, firstStoreOffset))
        return Result::Error;
    if (!findStoreOffsetForSourceReg(builder, r11, secondStoreOffset))
        return Result::Error;

    if (firstStoreOffset != 16)
        return Result::Error;
    if (secondStoreOffset != 32)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroStackAdjustNormalize_HandlesBranchingDepths)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r10 = MicroReg::intReg(10);
    constexpr MicroReg r11 = MicroReg::intReg(11);
    MicroBuilder       builder(ctx);

    const MicroLabelRef elseLabel = builder.createLabel();
    const MicroLabelRef doneLabel = builder.createLabel();

    builder.emitCmpRegReg(rax, rax, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, elseLabel);

    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(rsp, 0, r10, MicroOpBits::B64);
    builder.emitLoadRegMem(rax, rsp, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

    builder.placeLabel(elseLabel);
    builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(rsp, 8, r11, MicroOpBits::B64);
    builder.emitLoadRegMem(rax, rsp, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Add, MicroOpBits::B64);

    builder.placeLabel(doneLabel);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));

    const MicroOperandStorage& operands = builder.operands();

    uint32_t      stackAdjustCount = 0;
    MicroInstrRef firstAdjustRef   = MicroInstrRef::invalid();
    MicroInstrRef lastAdjustRef    = MicroInstrRef::invalid();
    MicroInstrRef retRef           = MicroInstrRef::invalid();
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op == MicroInstrOpcode::Ret)
            retRef = it.current;

        const MicroInstrOperand* ops = it->ops(operands);
        if (!Backend::Unittest::isStackAdjust(*it, ops, rsp, MicroOp::Subtract, 56) && !Backend::Unittest::isStackAdjust(*it, ops, rsp, MicroOp::Add, 56))
            continue;

        if (firstAdjustRef.isInvalid())
            firstAdjustRef = it.current;
        lastAdjustRef = it.current;
        ++stackAdjustCount;
    }

    if (stackAdjustCount != 2)
        return Result::Error;
    if (firstAdjustRef.isInvalid() || lastAdjustRef.isInvalid() || retRef.isInvalid())
        return Result::Error;

    const MicroInstr* firstAdjust = builder.instructions().ptr(firstAdjustRef);
    const MicroInstr* lastAdjust  = builder.instructions().ptr(lastAdjustRef);
    if (!firstAdjust || !lastAdjust)
        return Result::Error;

    if (!Backend::Unittest::isStackAdjust(*firstAdjust, firstAdjust->ops(operands), rsp, MicroOp::Subtract, 56))
        return Result::Error;
    if (!Backend::Unittest::isStackAdjust(*lastAdjust, lastAdjust->ops(operands), rsp, MicroOp::Add, 56))
        return Result::Error;

    if (builder.instructions().findPreviousInstructionRef(retRef) != lastAdjustRef)
        return Result::Error;

    uint64_t thenStoreOffset = 0;
    uint64_t elseStoreOffset = 0;
    if (!findStoreOffsetForSourceReg(builder, r10, thenStoreOffset))
        return Result::Error;
    if (!findStoreOffsetForSourceReg(builder, r11, elseStoreOffset))
        return Result::Error;

    if (thenStoreOffset != 16)
        return Result::Error;
    if (elseStoreOffset != 8)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroStorage_InsertedInstructionsUseExplicitDebugInsertionKinds)
{
    MicroStorage        storage;
    MicroOperandStorage operands;

    auto [anchorRef, anchor]                    = storage.emplaceUninit();
    constexpr SourceCodeRef anchorSourceCodeRef = {.srcViewRef = SourceViewRef(17), .tokRef = TokenRef(42)};
    anchor->op                                  = MicroInstrOpcode::Ret;
    anchor->debugSourceInfo.sourceCodeRef       = anchorSourceCodeRef;

    const MicroInstrRef derivedRef    = storage.insertDerivedBefore(operands, anchorRef, MicroInstrOpcode::Nop, {});
    const MicroInstrRef syntheticRef  = storage.insertSyntheticBefore(operands, anchorRef, MicroInstrOpcode::Breakpoint, {});
    const MicroInstr*   derivedInst   = storage.ptr(derivedRef);
    const MicroInstr*   syntheticInst = storage.ptr(syntheticRef);
    if (!derivedInst || !syntheticInst)
        return Result::Error;

    if (!sameSourceCodeRef(derivedInst->debugSourceInfo.sourceCodeRef, anchorSourceCodeRef))
        return Result::Error;
    if (derivedInst->debugSourceInfo.debugNoStep)
        return Result::Error;

    if (!sameSourceCodeRef(syntheticInst->debugSourceInfo.sourceCodeRef, anchorSourceCodeRef))
        return Result::Error;
    if (!syntheticInst->debugSourceInfo.debugNoStep)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroStorage_InsertBeforePreservesExplicitNoStepWhenSourceIsInherited)
{
    MicroStorage storage;

    auto [anchorRef, anchor]                    = storage.emplaceUninit();
    constexpr SourceCodeRef anchorSourceCodeRef = {.srcViewRef = SourceViewRef(23), .tokRef = TokenRef(99)};
    anchor->op                                  = MicroInstrOpcode::Ret;
    anchor->debugSourceInfo.sourceCodeRef       = anchorSourceCodeRef;

    MicroInstr insertedInst;
    insertedInst.op                          = MicroInstrOpcode::Breakpoint;
    insertedInst.debugSourceInfo.debugNoStep = true;

    const MicroInstrRef insertedRef = storage.insertBefore(anchorRef, insertedInst);
    const MicroInstr*   resultInst  = storage.ptr(insertedRef);
    if (!resultInst)
        return Result::Error;

    if (!resultInst->debugSourceInfo.debugNoStep)
        return Result::Error;
    if (!sameSourceCodeRef(resultInst->debugSourceInfo.sourceCodeRef, anchorSourceCodeRef))
        return Result::Error;
}
SWC_TEST_END()

// Two calls with stack arguments at different depths share one allocation: the outgoing
// area of the shallower one moves to the bottom of the frame, so its stores keep their
// offsets while a local read between them follows the frame.
SWC_TEST_BEGIN(MicroStackAdjustNormalize_MovesCallsWithTheirArguments)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r10 = MicroReg::intReg(10);
    constexpr MicroReg r11 = MicroReg::intReg(11);
    constexpr MicroReg r8  = MicroReg::intReg(8);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegMem(r8, rsp, 48, MicroOpBits::B64);
    builder.emitLoadMemReg(rsp, 0, r10, MicroOpBits::B64);
    builder.emitCallReg(rax, CallConvKind::Swag);
    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Add, MicroOpBits::B64);

    builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(rsp, 32, r11, MicroOpBits::B64);
    builder.emitCallReg(rax, CallConvKind::Swag);
    builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Add, MicroOpBits::B64);

    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));

    const MicroOperandStorage& operands = builder.operands();
    if (builder.instructions().count() != 8)
        return Result::Error;

    uint32_t countOther = 0;
    uint32_t countSub56 = 0;
    uint32_t countAdd56 = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(operands);
        if (inst.op == MicroInstrOpcode::LoadRegMem && ops[3].valueU64 != 64)
            return Result::Error;
        if (Backend::Unittest::isStackAdjust(inst, ops, rsp, MicroOp::Subtract, 56))
            ++countSub56;
        else if (Backend::Unittest::isStackAdjust(inst, ops, rsp, MicroOp::Add, 56))
            ++countAdd56;
        else if (inst.op == MicroInstrOpcode::OpBinaryRegImm)
            ++countOther;
    }

    if (countSub56 != 1 || countAdd56 != 1 || countOther)
        return Result::Error;

    uint64_t firstStoreOffset  = 0;
    uint64_t secondStoreOffset = 0;
    if (!findStoreOffsetForSourceReg(builder, r10, firstStoreOffset))
        return Result::Error;
    if (!findStoreOffsetForSourceReg(builder, r11, secondStoreOffset))
        return Result::Error;

    if (firstStoreOffset != 0)
        return Result::Error;
    if (secondStoreOffset != 32)
        return Result::Error;
}
SWC_TEST_END()

// A loop body that picks between a call passing stack arguments and one whose
// reservation is only alignment padding (System V and Swag) or shadow space and
// padding (Windows). The padding-only call can run at the deeper frame, so the
// whole body keeps one allocation and the stack arguments keep their slots.
SWC_TEST_BEGIN(MicroStackAdjustNormalize_HoistsPaddingOnlyCallBesideStackArgumentCall)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r10 = MicroReg::intReg(10);
    constexpr MicroReg r11 = MicroReg::intReg(11);

    struct Shape
    {
        uint64_t paddingFrame;
        uint64_t argsFrame;
        uint64_t firstArgOffset;
    };

    for (const Shape shape : {Shape{8, 24, 0}, Shape{40, 56, 32}})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef elseLabel = builder.createLabel();
        const MicroLabelRef doneLabel = builder.createLabel();

        builder.emitCmpRegReg(rax, rax, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, elseLabel);

        builder.emitOpBinaryRegImm(rsp, ApInt(shape.argsFrame, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, shape.firstArgOffset, r10, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, shape.firstArgOffset + 8, r11, MicroOpBits::B64);
        builder.emitCallReg(rax, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(rsp, ApInt(shape.argsFrame, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        builder.placeLabel(elseLabel);
        builder.emitLoadRegImm(r10, ApInt(7, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(shape.paddingFrame, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCallReg(rax, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(rsp, ApInt(shape.paddingFrame, 64), MicroOp::Add, MicroOpBits::B64);

        builder.placeLabel(doneLabel);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));

        const MicroOperandStorage& operands    = builder.operands();
        uint32_t                   adjustCount = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && inst.ops(operands)[0].reg == rsp)
                ++adjustCount;
        }

        if (adjustCount != 2)
            return Result::Error;

        const auto first = builder.instructions().view().begin();
        if (!Backend::Unittest::isStackAdjust(*first, first->ops(operands), rsp, MicroOp::Subtract, shape.argsFrame))
            return Result::Error;

        uint64_t firstArgOffset  = 0;
        uint64_t secondArgOffset = 0;
        if (!findStoreOffsetForSourceReg(builder, r10, firstArgOffset) || !findStoreOffsetForSourceReg(builder, r11, secondArgOffset))
            return Result::Error;
        if (firstArgOffset != shape.firstArgOffset || secondArgOffset != shape.firstArgOffset + 8)
            return Result::Error;
    }
}
SWC_TEST_END()

// A call below the frame keeps its own adjustments when moving it would break its
// alignment, when a copied address may name its outgoing area, or when another path
// can enter between the reservation and the call.
SWC_TEST_BEGIN(MicroStackAdjustNormalize_KeepsCallsThatCannotMove)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg r10 = MicroReg::intReg(10);
    constexpr MicroReg r11 = MicroReg::intReg(11);

    enum class Obstacle
    {
        Alignment,
        CopiedAddress,
        Label,
    };

    for (const Obstacle obstacle : {Obstacle::Alignment, Obstacle::CopiedAddress, Obstacle::Label})
    {
        MicroBuilder   builder(ctx);
        const uint64_t amount = obstacle == Obstacle::Alignment ? 16 : 8;

        builder.emitOpBinaryRegImm(rsp, ApInt(amount, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (obstacle == Obstacle::CopiedAddress)
            builder.emitLoadRegReg(r11, rsp, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 0, r10, MicroOpBits::B64);
        if (obstacle == Obstacle::Label)
            builder.placeLabel(builder.createLabel());
        builder.emitCallReg(rax, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(rsp, ApInt(amount, 64), MicroOp::Add, MicroOpBits::B64);

        builder.emitOpBinaryRegImm(rsp, ApInt(24, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 8, r10, MicroOpBits::B64);
        builder.emitCallReg(rax, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(rsp, ApInt(24, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        const uint32_t countBefore = builder.instructions().count();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));
        if (builder.instructions().count() != countBefore)
            return Result::Error;

        const auto first = builder.instructions().view().begin();
        if (!Backend::Unittest::isStackAdjust(*first, first->ops(builder.operands()), rsp, MicroOp::Subtract, amount))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroStackAdjustNormalize_RebasesAdjacentCopiesWithRecycledRefs)
{
    constexpr auto rsp = MicroReg::intReg(4);
    constexpr auto rax = MicroReg::intReg(0);
    constexpr auto r10 = MicroReg::intReg(10);
    constexpr auto r11 = MicroReg::intReg(11);
    MicroBuilder   builder(ctx);

    builder.emitLoadRegImm(rax, ApInt(0, 64), MicroOpBits::B64);
    const auto removed = builder.instructions().lastInstructionRef();
    builder.emitLoadRegReg(r10, rsp, MicroOpBits::B64);
    const auto firstCopy = builder.instructions().lastInstructionRef();
    builder.instructions().erase(removed);
    builder.instructions().releaseErasedRefs();
    builder.emitLoadRegReg(r11, rsp, MicroOpBits::B64);
    const auto secondCopy = builder.instructions().lastInstructionRef();
    if (secondCopy != removed)
        return Result::Error;
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCallReg(rax, CallConvKind::Swag);
    builder.emitCallReg(rax, CallConvKind::Swag);
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));
    if (builder.instructions().count() != 7)
        return Result::Error;

    // Original order differs from slot order. Both copies keep their identity
    // and become single address definitions, without clobbering CPU flags.
    for (const auto ref : {firstCopy, secondCopy})
    {
        const MicroInstr* inst = builder.instructions().ptr(ref);
        const auto*       ops  = inst->ops(builder.operands());
        if (inst->op != MicroInstrOpcode::LoadAddrRegMem || ops[1].reg != rsp || ops[3].valueU64 != 32 ||
            ops[0].reg != (ref == firstCopy ? r10 : r11))
            return Result::Error;
    }
    if (builder.instructions().findNextInstructionRef(firstCopy) != secondCopy)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroStackAdjustNormalize_HandlesMaximumDepthWithAndWithoutCalls)
{
    constexpr auto     rsp      = MicroReg::intReg(4);
    constexpr auto     rax      = MicroReg::intReg(0);
    constexpr uint64_t maxDepth = std::numeric_limits<uint64_t>::max();
    for (const bool hasCall : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(rsp, ApInt(maxDepth, 64), MicroOp::Subtract, MicroOpBits::B64);
        const auto originalAdjust = builder.instructions().lastInstructionRef();
        if (hasCall)
            builder.emitCallReg(rax, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(rsp, ApInt(maxDepth, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));
        if (builder.instructions().ptr(originalAdjust))
            return Result::Error;
        const auto first = builder.instructions().view().begin();
        if (!Backend::Unittest::isStackAdjust(*first, first->ops(builder.operands()), rsp, MicroOp::Subtract, maxDepth))
            return Result::Error;
        if (builder.instructions().count() != (hasCall ? 4u : 3u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroStackAdjustNormalize_RestoresEveryReturnInOriginalOrder)
{
    constexpr auto rsp = MicroReg::intReg(4);
    constexpr auto rax = MicroReg::intReg(0);
    MicroBuilder   builder(ctx);
    const auto     alternate = builder.createLabel();

    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCmpRegReg(rax, rax, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, alternate);
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();
    const auto firstRet = builder.instructions().lastInstructionRef();
    builder.placeLabel(alternate);
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();
    const auto secondRet = builder.instructions().lastInstructionRef();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroStackAdjustNormalizePass>(builder));
    if (builder.instructions().count() != 8)
        return Result::Error;

    const auto& operands = builder.operands();
    const auto  first    = builder.instructions().view().begin();
    if (!Backend::Unittest::isStackAdjust(*first, first->ops(operands), rsp, MicroOp::Subtract, 32))
        return Result::Error;

    uint32_t returnCount = 0;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op != MicroInstrOpcode::Ret)
            continue;
        if (returnCount >= 2 || it.current != (returnCount ? secondRet : firstRet))
            return Result::Error;
        const auto  restoreRef = builder.instructions().findPreviousInstructionRef(it.current);
        const auto* restore    = builder.instructions().ptr(restoreRef);
        if (!restore || !Backend::Unittest::isStackAdjust(*restore, restore->ops(operands), rsp, MicroOp::Add, 32))
            return Result::Error;
        ++returnCount;
    }
    return returnCount == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroLabelHelpers.h"
#include "Backend/Micro/Passes/Pass.TailMerge.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Main/TaskContext.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr MicroReg K_VALUE = MicroReg::intReg(0);

    SymbolFunction makeCallee()
    {
        return SymbolFunction(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    }

    // The listing as text: 'add<imm>', 'cmp', 'call<index in callees>', 'ret', 'trap', a label as its
    // number and a colon, a jump as its condition and the number of its target. Labels are numbered
    // in listing order.
    std::string listing(const MicroBuilder& builder, const std::span<const SymbolFunction* const> callees)
    {
        const MicroOperandStorage&             operands = builder.operands();
        std::unordered_map<uint32_t, uint32_t> labelNumbers;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            uint32_t labelId = 0;
            if (MicroLabelHelpers::tryGetLabelId(labelId, inst, inst.ops(operands)))
                labelNumbers.emplace(labelId, static_cast<uint32_t>(labelNumbers.size()));
        }

        std::unordered_map<uint32_t, const Symbol*> targets;
        for (const MicroRelocation& relocation : builder.codeRelocations())
        {
            if (relocation.instructionRef.isValid())
                targets.emplace(relocation.instructionRef.get(), relocation.targetSymbol);
        }

        std::string text;
        for (auto it = builder.instructions().view().begin(), end = builder.instructions().view().end(); it != end; ++it)
        {
            const MicroInstrOperand* ops     = it->ops(operands);
            uint32_t                 labelId = 0;
            if (!text.empty())
                text += ' ';

            if (MicroLabelHelpers::tryGetLabelId(labelId, *it, ops))
                text += std::format("{}:", labelNumbers[labelId]);
            else if (MicroLabelHelpers::tryGetJumpTargetLabelId(labelId, *it, ops))
            {
                const char* condition = "j?";
                if (ops[0].cpuCond == MicroCond::Unconditional)
                    condition = "jmp";
                else if (ops[0].cpuCond == MicroCond::Equal)
                    condition = "je";
                else if (ops[0].cpuCond == MicroCond::NotEqual)
                    condition = "jne";
                text += std::format("{}{}", condition, labelNumbers[labelId]);
            }
            else if (it->op == MicroInstrOpcode::OpBinaryRegImm)
                text += std::format("add{}", ops[3].valueU64);
            else if (it->op == MicroInstrOpcode::CmpRegImm)
                text += "cmp";
            else if (it->op == MicroInstrOpcode::CallLocal)
                text += std::format("call{}", std::ranges::find(callees, targets[it.current.get()]) - callees.begin());
            else if (it->op == MicroInstrOpcode::Ret)
                text += "ret";
            else if (it->op == MicroInstrOpcode::Trap)
                text += "trap";
            else
                text += "?";
        }
        return text;
    }

    void emitAdd(MicroBuilder& builder, const uint64_t amount)
    {
        builder.emitOpBinaryRegImm(K_VALUE, ApInt(amount, 64), MicroOp::Add, MicroOpBits::B64);
    }

    void emitTest(MicroBuilder& builder, const MicroCond condition, const MicroLabelRef target)
    {
        builder.emitCmpRegImm(K_VALUE, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(condition, MicroOpBits::B32, target);
    }

    void emitJump(MicroBuilder& builder, const MicroLabelRef target)
    {
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, target);
    }

    Result expectListing(MicroBuilder& builder, const std::span<const SymbolFunction* const> callees, const std::string_view expected)
    {
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroTailMergePass>(builder));
        return listing(builder, callees) == expected ? Result::Continue : Result::Error;
    }
}

// Two arms end with the same instructions: the copy that falls into the meeting point stays,
// and the other arm jumps to the first instruction they share.
SWC_TEST_BEGIN(TailMerge_KeepsOneCopyBeforeLabel)
{
    const SymbolFunction  drop      = makeCallee();
    const SymbolFunction* callees[] = {&drop};
    MicroBuilder          builder(ctx);
    const MicroLabelRef   other = builder.createLabel();
    const MicroLabelRef   done  = builder.createLabel();

    emitTest(builder, MicroCond::Equal, other);
    emitAdd(builder, 1);
    emitAdd(builder, 9);
    builder.emitCallLocal(&drop, CallConvKind::Swag);
    emitJump(builder, done);
    builder.placeLabel(other);
    emitAdd(builder, 2);
    emitAdd(builder, 9);
    builder.emitCallLocal(&drop, CallConvKind::Swag);
    builder.placeLabel(done);
    builder.emitRet();

    return expectListing(builder, callees, "cmp je0 add1 jmp1 0: add2 1: add9 call0 2: ret");
}
SWC_TEST_END()

// The same call instruction to another function is another instruction.
SWC_TEST_BEGIN(TailMerge_ComparesRelocationTargets)
{
    const SymbolFunction  first     = makeCallee();
    const SymbolFunction  second    = makeCallee();
    const SymbolFunction* callees[] = {&first, &second};
    MicroBuilder          builder(ctx);
    const MicroLabelRef   other = builder.createLabel();
    const MicroLabelRef   done  = builder.createLabel();

    emitTest(builder, MicroCond::Equal, other);
    emitAdd(builder, 1);
    builder.emitCallLocal(&first, CallConvKind::Swag);
    emitJump(builder, done);
    builder.placeLabel(other);
    emitAdd(builder, 1);
    builder.emitCallLocal(&second, CallConvKind::Swag);
    builder.placeLabel(done);
    builder.emitRet();

    return expectListing(builder, callees, "cmp je0 add1 call0 jmp1 0: add1 call1 1: ret");
}
SWC_TEST_END()

// Returning paths gain a jump, so only a run that holds a call is worth it.
SWC_TEST_BEGIN(TailMerge_MergesReturnsThatCall)
{
    for (const bool hasCall : {true, false})
    {
        const SymbolFunction  drop      = makeCallee();
        const SymbolFunction* callees[] = {&drop};
        MicroBuilder          builder(ctx);
        const MicroLabelRef   other = builder.createLabel();

        emitTest(builder, MicroCond::Equal, other);
        emitAdd(builder, 1);
        if (hasCall)
            builder.emitCallLocal(&drop, CallConvKind::Swag);
        emitAdd(builder, 9);
        builder.emitRet();
        builder.placeLabel(other);
        emitAdd(builder, 2);
        if (hasCall)
            builder.emitCallLocal(&drop, CallConvKind::Swag);
        emitAdd(builder, 9);
        builder.emitRet();

        const char* expected = hasCall ? "cmp je1 add1 0: call0 add9 ret 1: add2 jmp0" : "cmp je0 add1 add9 ret 0: add2 add9 ret";
        SWC_RESULT(expectListing(builder, callees, expected));
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(TailMerge_MergesTraps)
{
    const SymbolFunction  report    = makeCallee();
    const SymbolFunction* callees[] = {&report};
    MicroBuilder          builder(ctx);
    const MicroLabelRef   other = builder.createLabel();

    emitTest(builder, MicroCond::Equal, other);
    emitAdd(builder, 1);
    builder.emitCallLocal(&report, CallConvKind::Swag);
    builder.emitTrap();
    builder.placeLabel(other);
    emitAdd(builder, 2);
    builder.emitCallLocal(&report, CallConvKind::Swag);
    builder.emitTrap();

    return expectListing(builder, callees, "cmp je1 add1 0: call0 trap 1: add2 jmp0");
}
SWC_TEST_END()

// A run entered only through its labels leaves nothing behind: the labels name the matching
// instruction of the copy that stays, and the jump that closed the run goes with it.
SWC_TEST_BEGIN(TailMerge_MovesLabelsOfDroppedRun)
{
    const SymbolFunction drop = makeCallee();
    MicroBuilder         builder(ctx);
    const MicroLabelRef  outer = builder.createLabel();
    const MicroLabelRef  inner = builder.createLabel();
    const MicroLabelRef  done  = builder.createLabel();
    const MicroLabelRef  last  = builder.createLabel();

    emitTest(builder, MicroCond::Equal, outer);
    emitTest(builder, MicroCond::NotEqual, inner);
    emitJump(builder, last);
    builder.placeLabel(outer);
    emitAdd(builder, 8);
    builder.placeLabel(inner);
    builder.emitCallLocal(&drop, CallConvKind::Swag);
    emitJump(builder, done);
    builder.placeLabel(last);
    emitAdd(builder, 1);
    emitAdd(builder, 8);
    builder.emitCallLocal(&drop, CallConvKind::Swag);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroTailMergePass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CallLocal) != 1 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 2)
        return Result::Error;

    // Both labels sit in front of the instruction they named, whatever else shares the place.
    const auto positionOf = [&](const MicroLabelRef label) {
        uint32_t position = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            uint32_t labelId = 0;
            if (MicroLabelHelpers::tryGetLabelId(labelId, inst, inst.ops(builder.operands())))
            {
                if (labelId == label.get())
                    break;
                continue;
            }
            ++position;
        }
        return position;
    };

    // cmp je cmp jne jmp add1 add8 call ret
    return positionOf(outer) == 6 && positionOf(inner) == 7 && positionOf(done) == 8 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A branch around the dropped run becomes the branch to the retained copy.
SWC_TEST_BEGIN(TailMerge_InvertsBranchAroundDroppedRun)
{
    const SymbolFunction  drop      = makeCallee();
    const SymbolFunction* callees[] = {&drop};
    MicroBuilder          builder(ctx);
    const MicroLabelRef   next = builder.createLabel();
    const MicroLabelRef   done = builder.createLabel();

    emitTest(builder, MicroCond::Equal, next);
    emitAdd(builder, 9);
    builder.emitCallLocal(&drop, CallConvKind::Swag);
    emitJump(builder, done);
    builder.placeLabel(next);
    emitAdd(builder, 1);
    emitAdd(builder, 9);
    builder.emitCallLocal(&drop, CallConvKind::Swag);
    builder.placeLabel(done);
    builder.emitRet();

    return expectListing(builder, callees, "cmp jne1 0: add1 1: add9 call0 2: ret");
}
SWC_TEST_END()

// A shared run may hold a conditional jump, as long as every copy jumps to one place.
SWC_TEST_BEGIN(TailMerge_CrossesBranchesToOnePlace)
{
    for (const bool sameTarget : {true, false})
    {
        const SymbolFunction  drop      = makeCallee();
        const SymbolFunction* callees[] = {&drop};
        MicroBuilder          builder(ctx);
        const MicroLabelRef   other = builder.createLabel();
        const MicroLabelRef   done  = builder.createLabel();
        const MicroLabelRef   exit  = builder.createLabel();

        emitTest(builder, MicroCond::Equal, other);
        emitAdd(builder, 1);
        emitTest(builder, MicroCond::NotEqual, done);
        builder.emitCallLocal(&drop, CallConvKind::Swag);
        emitJump(builder, done);
        builder.placeLabel(other);
        emitAdd(builder, 2);
        emitTest(builder, MicroCond::NotEqual, sameTarget ? done : exit);
        builder.emitCallLocal(&drop, CallConvKind::Swag);
        builder.placeLabel(done);
        emitAdd(builder, 3);
        builder.placeLabel(exit);
        builder.emitRet();

        const char* expected = sameTarget ? "cmp je0 add1 jmp1 0: add2 1: cmp jne2 call0 2: add3 3: ret" : "cmp je0 add1 cmp jne2 jmp1 0: add2 cmp jne3 1: call0 2: add3 3: ret";
        SWC_RESULT(expectListing(builder, callees, expected));
    }
    return Result::Continue;
}
SWC_TEST_END()

// Two paths may share more with each other than with the copy that falls into the meeting point.
SWC_TEST_BEGIN(TailMerge_MergesEndingsOfMergedRuns)
{
    const SymbolFunction first  = makeCallee();
    const SymbolFunction second = makeCallee();
    MicroBuilder         builder(ctx);
    const MicroLabelRef  pathB = builder.createLabel();
    const MicroLabelRef  pathC = builder.createLabel();
    const MicroLabelRef  done  = builder.createLabel();

    emitTest(builder, MicroCond::Equal, pathB);
    emitTest(builder, MicroCond::NotEqual, pathC);
    emitAdd(builder, 1);
    builder.emitCallLocal(&second, CallConvKind::Swag);
    builder.emitCallLocal(&first, CallConvKind::Swag);
    emitJump(builder, done);
    builder.placeLabel(pathB);
    emitAdd(builder, 2);
    builder.emitCallLocal(&second, CallConvKind::Swag);
    builder.emitCallLocal(&first, CallConvKind::Swag);
    emitJump(builder, done);
    builder.placeLabel(pathC);
    emitAdd(builder, 3);
    builder.emitCallLocal(&first, CallConvKind::Swag);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroTailMergePass>(builder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CallLocal) == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Inside a loop a merge without a call would trade a few bytes for a jump on every turn,
// and a return may not gain one.
SWC_TEST_BEGIN(TailMerge_LeavesLoopRunsWithoutCalls)
{
    for (const bool inLoop : {true, false})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef head  = builder.createLabel();
        const MicroLabelRef other = builder.createLabel();
        const MicroLabelRef done  = builder.createLabel();

        if (inLoop)
            builder.placeLabel(head);
        emitTest(builder, MicroCond::Equal, other);
        emitAdd(builder, 1);
        emitAdd(builder, 9);
        emitJump(builder, done);
        builder.placeLabel(other);
        emitAdd(builder, 2);
        emitAdd(builder, 9);
        builder.placeLabel(done);
        if (inLoop)
            emitTest(builder, MicroCond::NotEqual, head);
        builder.emitRet();

        const char* expected = inLoop ? "0: cmp je1 add1 add9 jmp2 1: add2 add9 2: cmp jne0 ret" : "cmp je0 add1 jmp1 0: add2 1: add9 2: ret";
        SWC_RESULT(expectListing(builder, {}, expected));
    }
    return Result::Continue;
}
SWC_TEST_END()

// Every copy keeps its own source lines in code compiled with debug records.
SWC_TEST_BEGIN(TailMerge_KeepsCopiesWithDebugRecords)
{
    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend backendCfg = builder.backendBuildCfg();
    const MicroLabelRef      other      = builder.createLabel();
    const MicroLabelRef      done       = builder.createLabel();
    backendCfg.debugInfo                = true;
    builder.setBackendBuildCfg(backendCfg);

    emitTest(builder, MicroCond::Equal, other);
    emitAdd(builder, 9);
    emitJump(builder, done);
    builder.placeLabel(other);
    emitAdd(builder, 9);
    builder.placeLabel(done);
    builder.emitRet();

    return expectListing(builder, {}, "cmp je0 add9 jmp1 0: add9 1: ret");
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

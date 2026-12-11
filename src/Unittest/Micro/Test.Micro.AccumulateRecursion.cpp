#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.AccumulateRecursion.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

SWC_TEST_BEGIN(MicroAccumulateRecursion_ExpandsTheRemainingSelfCallIntoALoop)
{
    enum class Shape
    {
        Fibonacci,
        GreaterThreshold,
        ReversedSteps,
        DifferentBaseResult,
        ResultOverwritesInput,
        Debug,
    };
    for (const Shape shape : {Shape::Fibonacci, Shape::GreaterThreshold, Shape::ReversedSteps, Shape::DifferentBaseResult, Shape::ResultOverwritesInput, Shape::Debug})
    {
        const CallConv&    conv       = CallConv::swag();
        const MicroReg     arg        = conv.intArgRegs[0];
        const MicroReg     ret        = conv.intReturn;
        constexpr MicroReg n          = MicroReg::virtualIntReg(1);
        constexpr MicroReg leftArg    = MicroReg::virtualIntReg(2);
        const MicroReg     leftValue  = shape == Shape::ResultOverwritesInput ? n : MicroReg::virtualIntReg(3);
        constexpr MicroReg rightArg   = MicroReg::virtualIntReg(4);
        constexpr MicroReg rightValue = MicroReg::virtualIntReg(5);
        constexpr MicroReg sum        = MicroReg::virtualIntReg(6);
        constexpr auto     bits       = MicroOpBits::B64;
        SymbolFunction     self(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        MicroBuilder       builder(ctx);
        auto               config = builder.backendBuildCfg();
        config.optimLevel         = Runtime::BuildCfgBackendOptimLevel::O2;
        config.debugInfo          = shape == Shape::Debug;
        builder.setBackendBuildCfg(config);

        const bool greater = shape == Shape::GreaterThreshold;
        const bool reverse = shape == Shape::ReversedSteps;
        const auto body    = builder.createLabel();
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, bits);
        builder.emitLoadRegReg(n, arg, bits);
        builder.emitCmpRegImm(n, ApInt(greater ? 3 : 2, 64), bits);
        builder.emitJumpToLabel(greater ? MicroCond::Greater : MicroCond::GreaterOrEqual, MicroOpBits::B32, body);
        if (shape == Shape::DifferentBaseResult)
            builder.emitLoadRegImm(ret, ApInt(7, 64), bits);
        else
            builder.emitLoadRegReg(ret, n, bits);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, bits);
        builder.emitRet();
        builder.placeLabel(body);
        builder.emitLoadAddressRegMem(leftArg, n, static_cast<uint64_t>(reverse ? -2 : -1), bits);
        builder.emitLoadRegReg(arg, leftArg, bits);
        builder.emitCallLocal(&self, CallConvKind::Swag, 1, 0);
        const MicroInstrRef remainingCall = builder.instructions().lastInstructionRef();
        builder.emitLoadRegReg(leftValue, ret, bits);
        builder.emitLoadAddressRegMem(rightArg, n, static_cast<uint64_t>(greater ? -3 : reverse ? -1
                                                                                                : -2),
                                      bits);
        builder.emitLoadRegReg(arg, rightArg, bits);
        builder.emitCallLocal(&self, CallConvKind::Swag, 1, 0);
        builder.emitLoadRegReg(rightValue, ret, bits);
        builder.emitLoadRegReg(sum, leftValue, bits);
        builder.emitOpBinaryRegReg(sum, rightValue, MicroOp::Add, bits);
        builder.emitLoadRegReg(ret, sum, bits);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, bits);
        builder.emitRet();

        X64Encoder                   encoder(ctx);
        MicroAccumulateRecursionPass pass;
        MicroPassManager             manager;
        MicroPassContext             context;
        manager.addStartPass(pass);
        context.callConvKind      = CallConvKind::Swag;
        context.sanitizerFunction = &self;
        SWC_RESULT(builder.runPasses(manager, &encoder, context));

        const bool nested       = shape == Shape::Fibonacci || shape == Shape::GreaterThreshold;
        const auto instructions = builder.instructions().view();
        const auto comparisons  = std::ranges::count(instructions, MicroInstrOpcode::CmpRegImm, &MicroInstr::op);
        if (comparisons != (nested ? 4 : 1) || builder.codeRelocations().size() != 1 ||
            builder.codeRelocations().front().instructionRef != remainingCall)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();
#endif

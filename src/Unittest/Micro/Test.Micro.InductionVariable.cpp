#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/Passes/Pass.InductionVariable.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

SWC_TEST_BEGIN(InductionVariable_CountsDefinitionsAndUsesForCarriedSums)
{
    for (const bool adjacentCopy : {false, true})
    {
        // A single definition/use is eligible; an extra definition or use is not.
        for (uint32_t extra = 0; extra < 3; ++extra)
        {
            constexpr MicroReg induction = MicroReg::virtualIntReg(1);
            constexpr MicroReg base      = MicroReg::virtualIntReg(2);
            constexpr MicroReg count     = MicroReg::virtualIntReg(3);
            constexpr MicroReg copy      = MicroReg::virtualIntReg(4);
            constexpr MicroReg address   = MicroReg::virtualIntReg(5);
            const MicroReg     sp        = CallConv::get(CallConvKind::Swag).stackPointer;
            MicroBuilder       builder(ctx);
            const auto         header = builder.createLabel();
            builder.emitLoadRegImm(induction, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
            builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            MicroInstrRef copyRef = MicroInstrRef::invalid();
            if (adjacentCopy)
            {
                builder.emitLoadRegReg(copy, induction, MicroOpBits::B64);
                copyRef = builder.instructions().lastInstructionRef();
            }
            builder.emitOpBinaryRegRegReg(address, base, adjacentCopy ? copy : induction, MicroOp::Add, MicroOpBits::B64);
            const auto sumRef = builder.instructions().lastInstructionRef();
            builder.emitLoadMemReg(sp, 0x40, address, MicroOpBits::B64);
            if (extra == 2)
                builder.emitLoadMemReg(sp, 0x48, adjacentCopy ? copy : induction, MicroOpBits::B64);
            if (extra == 1)
                builder.emitLoadRegImm(adjacentCopy ? copy : induction, ApInt(9, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegImm(induction, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            const auto stepRef = builder.instructions().lastInstructionRef();
            builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.emitRet();

            MicroPassContext passContext;
            passContext.builder      = &builder;
            passContext.instructions = &builder.instructions();
            passContext.operands     = &builder.operands();
            passContext.callConvKind = CallConvKind::Swag;
            MicroInductionVariablePass pass;
            SWC_RESULT(pass.run(passContext));
            const auto* sum = builder.instructions().ptr(sumRef);
            if (extra == 0)
            {
                if (!sum || sum->op != MicroInstrOpcode::LoadRegReg ||
                    sum->ops(builder.operands())[1].reg != MicroReg::virtualIntReg(6) || builder.instructions().ptr(stepRef))
                    return Result::Error;
                if (adjacentCopy && builder.instructions().ptr(copyRef))
                    return Result::Error;
            }
            else if (!sum || sum->op != MicroInstrOpcode::OpBinaryRegRegReg || !builder.instructions().ptr(stepRef))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InductionVariable_CarriesAddressesWithUnencodableScales)
{
    // `p = &[base + i * 56 + 8]`: no addressing mode or lea pair scales by
    // 56, so the address costs a multiply on every trip. It is carried
    // instead: the address becomes a copy of a register stepped by 56, and
    // the counter, read by nothing else, dies with its step. Scales the
    // address arithmetic or a shift computes stay (8, 24 = 3 * 8, 16), and
    // so does a counter stepped by a register.
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        constexpr MicroReg induction = MicroReg::virtualIntReg(1);
        constexpr MicroReg base      = MicroReg::virtualIntReg(2);
        constexpr MicroReg count     = MicroReg::virtualIntReg(3);
        constexpr MicroReg address   = MicroReg::virtualIntReg(4);
        constexpr MicroReg step      = MicroReg::virtualIntReg(5);
        const uint64_t     scale     = variant == 1 ? 8 : variant == 3 ? 24
                                                      : variant == 4   ? 16
                                                                       : 56;
        const MicroReg     sp        = CallConv::get(CallConvKind::Swag).stackPointer;
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        builder.emitLoadRegImm(induction, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(step, ApInt(1, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, induction, scale, 8, MicroOpBits::B64);
        const auto addressRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(sp, 0x40, address, MicroOpBits::B64);
        if (variant == 2)
            builder.emitOpBinaryRegReg(induction, step, MicroOp::Add, MicroOpBits::B64);
        else
            builder.emitOpBinaryRegImm(induction, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        const auto stepRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        MicroPassContext passContext;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.callConvKind = CallConvKind::Swag;
        MicroInductionVariablePass pass;
        SWC_RESULT(pass.run(passContext));

        const auto* addressInst = builder.instructions().ptr(addressRef);
        if (variant != 0)
        {
            if (!addressInst || addressInst->op != MicroInstrOpcode::LoadAddrAmcRegMem || !builder.instructions().ptr(stepRef))
                return Result::Error;
            continue;
        }

        if (!addressInst || addressInst->op != MicroInstrOpcode::LoadRegReg || builder.instructions().ptr(stepRef))
            return Result::Error;
        const MicroReg carrier       = addressInst->ops(builder.operands())[1].reg;
        uint32_t       carrierSteps  = 0;
        uint32_t       carrierScales = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm || ops[0].reg != carrier)
                continue;
            if (ops[2].microOp == MicroOp::Add && ops[3].valueU64 == 56)
                ++carrierSteps;
            if (ops[2].microOp == MicroOp::MultiplySigned && ops[3].valueU64 == 56)
                ++carrierScales;
        }
        if (carrierSteps != 1 || carrierScales != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InductionVariable_ProductsKeepPriorityWhenCarrierIsRejected)
{
    // Without a product both sums can be carried. An accepted product takes
    // priority over sums before and after it, even if its delta is too wide.
    for (uint32_t mode = 0; mode < 3; ++mode)
    {
        constexpr MicroReg productInduction = MicroReg::virtualIntReg(1);
        constexpr MicroReg sumInduction     = MicroReg::virtualIntReg(2);
        constexpr MicroReg base             = MicroReg::virtualIntReg(3);
        constexpr MicroReg count            = MicroReg::virtualIntReg(4);
        constexpr MicroReg product          = MicroReg::virtualIntReg(5);
        constexpr MicroReg firstSum         = MicroReg::virtualIntReg(6);
        constexpr MicroReg lastSum          = MicroReg::virtualIntReg(7);
        constexpr MicroReg carrier          = MicroReg::virtualIntReg(8);
        const MicroReg     sp               = CallConv::get(CallConvKind::Swag).stackPointer;
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        builder.emitLoadRegImm(productInduction, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(sumInduction, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitOpBinaryRegRegReg(firstSum, base, sumInduction, MicroOp::Add, MicroOpBits::B64);
        const auto firstSumRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(sp, 0x40, firstSum, MicroOpBits::B64);
        MicroInstrRef productRef  = MicroInstrRef::invalid();
        MicroInstrRef multiplyRef = MicroInstrRef::invalid();
        if (mode != 0)
        {
            builder.emitLoadRegReg(product, productInduction, MicroOpBits::B64);
            productRef                = builder.instructions().lastInstructionRef();
            const uint64_t multiplier = mode == 1 ? 101 : 0x40000000;
            builder.emitOpBinaryRegImm(product, ApInt(multiplier, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
            multiplyRef = builder.instructions().lastInstructionRef();
            builder.emitLoadMemReg(sp, 0x48, product, MicroOpBits::B64);
        }
        builder.emitOpBinaryRegRegReg(lastSum, base, sumInduction, MicroOp::Add, MicroOpBits::B64);
        const auto lastSumRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(sp, 0x50, lastSum, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(productInduction, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(sumInduction, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        const auto sumStepRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();
        const auto originalCount = builder.instructions().count();

        MicroPassContext passContext;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.callConvKind = CallConvKind::Swag;
        MicroInductionVariablePass pass;
        SWC_RESULT(pass.run(passContext));
        for (const auto sumRef : {firstSumRef, lastSumRef})
        {
            const auto* sum = builder.instructions().ptr(sumRef);
            if (!sum)
                return Result::Error;
            if (mode == 0)
            {
                if (sum->op != MicroInstrOpcode::LoadRegReg || sum->ops(builder.operands())[1].reg != carrier)
                    return Result::Error;
            }
            else if (sum->op != MicroInstrOpcode::OpBinaryRegRegReg || sum->ops(builder.operands())[2].reg != sumInduction)
                return Result::Error;
        }
        if ((builder.instructions().ptr(sumStepRef) == nullptr) != (mode == 0) || passContext.passChanged != (mode != 2))
            return Result::Error;
        if (mode != 0)
        {
            const auto* copy = builder.instructions().ptr(productRef);
            if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || copy->ops(builder.operands())[1].reg != (mode == 1 ? carrier : productInduction))
                return Result::Error;
            if ((builder.instructions().ptr(multiplyRef) == nullptr) != (mode == 1))
                return Result::Error;
        }
        if (mode == 2 && builder.instructions().count() != originalCount)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InductionVariable_CopyThenOpUsesLiveLayoutAdjacency)
{
    constexpr MicroReg induction = MicroReg::virtualIntReg(1);
    constexpr MicroReg base      = MicroReg::virtualIntReg(2);
    constexpr MicroReg count     = MicroReg::virtualIntReg(3);
    constexpr MicroReg address   = MicroReg::virtualIntReg(4);
    const MicroReg     sp        = CallConv::get(CallConvKind::Swag).stackPointer;
    for (const bool keepGap : {false, true})
    {
        MicroBuilder builder(ctx);
        const auto   header = builder.createLabel();
        builder.emitLoadRegImm(induction, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitNop();
        const auto preheaderHole = builder.instructions().lastInstructionRef();
        builder.placeLabel(header);
        builder.emitLoadRegReg(address, base, MicroOpBits::B64);
        const auto copyRef = builder.instructions().lastInstructionRef();
        builder.emitNop();
        const auto gapRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegReg(address, induction, MicroOp::Add, MicroOpBits::B64);
        const auto addRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(sp, 0x40, address, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(induction, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        const auto stepRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();
        // References are storage slots, while adjacency follows live links.
        builder.instructions().erase(preheaderHole);
        if (!keepGap)
            builder.instructions().erase(gapRef);
        const auto originalCount = builder.instructions().count();

        MicroPassContext passContext;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.callConvKind = CallConvKind::Swag;
        MicroInductionVariablePass pass;
        SWC_RESULT(pass.run(passContext));
        const auto* copy = builder.instructions().ptr(copyRef);
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
            return Result::Error;
        if (keepGap)
        {
            if (passContext.passChanged || builder.instructions().count() != originalCount ||
                !builder.instructions().ptr(addRef) || !builder.instructions().ptr(stepRef) || copy->ops(builder.operands())[1].reg != base)
                return Result::Error;
        }
        else if (!passContext.passChanged || builder.instructions().ptr(addRef) || builder.instructions().ptr(stepRef) ||
                 copy->ops(builder.operands())[1].reg != MicroReg::virtualIntReg(5))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InductionVariable_CarriesProductOfInductionPlusConstant)
{
    // `j = &[i + 1] / t = j * k / i = j`: value numbering steps the counter
    // by a copy of the sum the body reads. The counter is still an induction
    // stepped by one, and `t` reads `(i + 1) * k` before the step, so it
    // becomes a copy of a register that starts at `(i + 1) * k` and is
    // stepped by `k` behind the copy. Read after the step, `j` holds the new
    // counter and the product stays.
    for (const bool afterStep : {false, true})
    {
        constexpr MicroReg induction = MicroReg::virtualIntReg(1);
        constexpr MicroReg stride    = MicroReg::virtualIntReg(2);
        constexpr MicroReg count     = MicroReg::virtualIntReg(3);
        constexpr MicroReg next      = MicroReg::virtualIntReg(4);
        constexpr MicroReg product   = MicroReg::virtualIntReg(5);
        const MicroReg     sp        = CallConv::get(CallConvKind::Swag).stackPointer;
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        builder.emitLoadRegImm(induction, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(stride, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAddressRegMem(next, induction, 1, MicroOpBits::B64);
        MicroInstrRef stepRef = MicroInstrRef::invalid();
        if (afterStep)
        {
            builder.emitLoadRegReg(induction, next, MicroOpBits::B64);
            stepRef = builder.instructions().lastInstructionRef();
        }
        builder.emitLoadRegReg(product, next, MicroOpBits::B64);
        const auto copyRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegReg(product, stride, MicroOp::MultiplySigned, MicroOpBits::B64);
        const auto mulRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(sp, 0x40, product, MicroOpBits::B64);
        if (!afterStep)
        {
            builder.emitLoadRegReg(induction, next, MicroOpBits::B64);
            stepRef = builder.instructions().lastInstructionRef();
        }
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        MicroPassContext passContext;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.callConvKind = CallConvKind::Swag;
        MicroInductionVariablePass pass;
        SWC_RESULT(pass.run(passContext));

        const auto* copy = builder.instructions().ptr(copyRef);
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || !builder.instructions().ptr(stepRef))
            return Result::Error;
        if (afterStep)
        {
            if (passContext.passChanged || !builder.instructions().ptr(mulRef) || copy->ops(builder.operands())[1].reg != next)
                return Result::Error;
            continue;
        }

        const MicroReg carrier = copy->ops(builder.operands())[1].reg;
        if (!passContext.passChanged || builder.instructions().ptr(mulRef) || carrier == next || !carrier.isVirtualInt())
            return Result::Error;

        // Behind the copy that steps the counter: carrier += k.
        const auto  carrierStepRef = builder.instructions().findNextInstructionRef(stepRef);
        const auto* carrierStep    = builder.instructions().ptr(carrierStepRef);
        if (!carrierStep || carrierStep->op != MicroInstrOpcode::OpBinaryRegReg)
            return Result::Error;
        const auto* stepOps = carrierStep->ops(builder.operands());
        if (stepOps[0].reg != carrier || stepOps[1].reg != stride || stepOps[3].microOp != MicroOp::Add)
            return Result::Error;

        // Before the loop: carrier = i, carrier += 1, carrier *= k.
        bool sawOffset = false;
        for (auto ref = builder.instructions().findPreviousInstructionRef(builder.instructions().findPreviousInstructionRef(copyRef)); ref.isValid();
             ref      = builder.instructions().findPreviousInstructionRef(ref))
        {
            const auto* inst = builder.instructions().ptr(ref);
            const auto* ops  = inst ? inst->ops(builder.operands()) : nullptr;
            if (ops && inst->op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == carrier && ops[2].microOp == MicroOp::Add && ops[3].valueU64 == 1)
                sawOffset = true;
        }
        if (!sawOffset)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InductionVariable_LateCarriesPointerForUnencodableScales)
{
    // `&[base + i * scale]` and `&[base + i * scale + scale]`, the addresses of
    // `p[i]` and `p[i + 1]`, with a scale no x86 address encodes: the late
    // instance replaces both with one pointer stepped by `scale * step`, even
    // when the counter stays read by the loop test. It leaves alone an
    // encodable scale, a counter stepped by a register, a single lea pair sum
    // beside a live counter, a body with a call, and the early instance.
    struct Variant
    {
        uint64_t scale        = 24;
        uint64_t step         = 1;
        bool     twoSums      = true;
        bool     liveCounter  = true;
        bool     registerStep = false;
        bool     copyStep     = false;
        bool     call         = false;
        bool     late         = true;
        bool     carried      = true;
    };

    const Variant variants[] = {
        {.scale = 24},
        {.scale = 12},
        {.scale = 40, .step = 3},
        {.scale = 56, .twoSums = false},
        {.scale = 104, .twoSums = false, .copyStep = true},
        {.scale = 24, .liveCounter = false},
        {.scale = 8, .carried = false},
        {.scale = 24, .registerStep = true, .carried = false},
        {.scale = 24, .twoSums = false, .carried = false},
        {.scale = 24, .call = true, .carried = false},
        {.scale = 24, .late = false, .carried = false},
    };

    for (const Variant& variant : variants)
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg induction = MicroReg::virtualIntReg(1);
        constexpr MicroReg base      = MicroReg::virtualIntReg(2);
        constexpr MicroReg count     = MicroReg::virtualIntReg(3);
        constexpr MicroReg current   = MicroReg::virtualIntReg(4);
        constexpr MicroReg next      = MicroReg::virtualIntReg(5);
        constexpr MicroReg stepReg   = MicroReg::virtualIntReg(6);
        constexpr MicroReg updated   = MicroReg::virtualIntReg(7);
        const MicroReg     sp        = CallConv::get(CallConvKind::Swag).stackPointer;
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        builder.emitLoadRegImm(induction, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(stepReg, ApInt(variant.step, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAddressAmcRegMem(current, MicroOpBits::B64, base, induction, variant.scale, 0, MicroOpBits::B64);
        const auto currentRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(sp, 0x40, current, MicroOpBits::B64);
        MicroInstrRef nextRef = MicroInstrRef::invalid();
        if (variant.twoSums)
        {
            builder.emitLoadAddressAmcRegMem(next, MicroOpBits::B64, base, induction, variant.scale, variant.scale, MicroOpBits::B64);
            nextRef = builder.instructions().lastInstructionRef();
            builder.emitLoadMemReg(sp, 0x48, next, MicroOpBits::B64);
        }
        if (variant.call)
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        if (variant.copyStep)
        {
            builder.emitLoadAddressRegMem(updated, induction, variant.step, MicroOpBits::B64);
            builder.emitLoadRegReg(induction, updated, MicroOpBits::B64);
        }
        else if (variant.registerStep)
            builder.emitOpBinaryRegReg(induction, stepReg, MicroOp::Add, MicroOpBits::B64);
        else
            builder.emitOpBinaryRegImm(induction, ApInt(variant.step, 64), MicroOp::Add, MicroOpBits::B64);
        const auto stepRef = builder.instructions().lastInstructionRef();
        if (variant.liveCounter)
            builder.emitCmpRegImm(variant.copyStep ? updated : induction, ApInt(64, 64), MicroOpBits::B64);
        else
        {
            builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        }
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        MicroPassContext passContext;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.callConvKind = CallConvKind::Swag;
        MicroInductionVariablePass pass(variant.late);
        SWC_RESULT(pass.run(passContext));

        const auto* currentInst = builder.instructions().ptr(currentRef);
        const auto* nextInst    = nextRef.isValid() ? builder.instructions().ptr(nextRef) : nullptr;
        if (!currentInst || (variant.twoSums && !nextInst))
            return Result::Error;
        if (!variant.carried)
        {
            if (passContext.passChanged || currentInst->op != MicroInstrOpcode::LoadAddrAmcRegMem || !builder.instructions().ptr(stepRef))
                return Result::Error;
            continue;
        }

        // p[i] is the pointer, p[i + 1] the pointer plus one element.
        if (currentInst->op != MicroInstrOpcode::LoadRegReg)
            return Result::Error;
        const MicroReg carrier = currentInst->ops(builder.operands())[1].reg;
        if (nextInst)
        {
            const auto* nextOps = nextInst->ops(builder.operands());
            if (nextInst->op != MicroInstrOpcode::LoadAddrRegMem || nextOps[1].reg != carrier || nextOps[3].valueU64 != variant.scale)
                return Result::Error;
        }

        // The counter keeps its step while the loop test reads it.
        if ((builder.instructions().ptr(stepRef) != nullptr) != variant.liveCounter)
            return Result::Error;

        // The preheader scales once; the loop steps the pointer by a lea.
        uint32_t carrierScales = 0;
        uint32_t carrierSteps  = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == carrier && ops[2].microOp == MicroOp::MultiplySigned && ops[3].valueU64 == variant.scale)
                ++carrierScales;
            if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[0].reg == carrier && ops[1].reg == carrier && ops[3].valueU64 == variant.scale * variant.step)
                ++carrierSteps;
        }
        if (carrierScales != 1 || carrierSteps != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

#include "pch.h"
#include "Backend/Micro/MicroOperands.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/Passes/Pass.LoopUnroll.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Support/Core/PointerSet.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    void emitCountedLoop(MicroBuilder& builder, MicroLabelRef header)
    {
        constexpr MicroReg counter = MicroReg::virtualIntReg(1);
        constexpr MicroReg value   = MicroReg::virtualIntReg(2);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
    }
}

// Ordinary loops stop at sixteen trips; an unrelated seventeen-trip copy
// remains a loop.
SWC_TEST_BEGIN(MicroLoopUnroll_UsesConfiguredTripBudget)
{
    for (const uint32_t maxTrips : {2u, 4u})
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimizer.unroll.maxTrips = maxTrips;
        builder.setBackendBuildCfg(config);
        const MicroReg counter = MicroReg::virtualIntReg(1);
        const auto     header  = builder.createLabel();
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadMemReg(CallConv::get(CallConvKind::Swag).stackPointer, 0x20, counter, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        const uint32_t expectedBranches = maxTrips < 3 ? 1 : 0;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != expectedBranches)
            return Result::Error;
        const uint32_t expectedStores = maxTrips < 3 ? 1 : 3;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != expectedStores)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_ScalarRemainderLabelsAreFunctionLocal)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg index = MicroReg::virtualIntReg(3);
    constexpr MicroReg acc   = MicroReg::virtualIntReg(4);
    constexpr MicroReg value = MicroReg::virtualIntReg(5);
    const auto&        conv  = CallConv::get(CallConvKind::Swag);

    MicroLoopUnrollPass vectorize(true);
    MicroPassManager    manager;
    // The first pass leaves a scalar remainder that the second visit keeps.
    manager.addVectorizePass(vectorize);
    manager.addVectorizePass(vectorize);
    MicroPassContext passContext;

    for (uint32_t function = 0; function < 2; ++function)
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.vectorize = true;
        builder.setBackendBuildCfg(config);
        const auto header = builder.createLabel();
        const auto exit   = builder.createLabel();
        builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(count, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadRegReg(acc, conv.intArgRegs[2], MicroOpBits::B32);
        builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B32, base, index, 4, 0, MicroOpBits::B64);
        builder.emitCmpRegReg(value, acc, MicroOpBits::B32);
        builder.emitLoadCondRegReg(acc, value, MicroCond::Less, MicroOpBits::B32);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(index, count, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitLoadRegReg(conv.intReturn, acc, MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(builder.runPasses(manager, nullptr, passContext));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecUnaryRegReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroLoopUnroll_VectorizesFilteredSumAndPreservesScalarPath)
{
    constexpr MicroReg base      = MicroReg::virtualIntReg(1);
    constexpr MicroReg index     = MicroReg::virtualIntReg(2);
    constexpr MicroReg count     = MicroReg::virtualIntReg(3);
    constexpr MicroReg threshold = MicroReg::virtualIntReg(4);
    constexpr MicroReg value     = MicroReg::virtualIntReg(5);
    constexpr MicroReg sum       = MicroReg::virtualIntReg(6);
    constexpr MicroReg updated   = MicroReg::virtualIntReg(7);

    for (const auto condition : {MicroCond::Below, MicroCond::BelowOrEqual, MicroCond::Above,
                                 MicroCond::AboveOrEqual, MicroCond::Equal, MicroCond::NotEqual, MicroCond::Less})
    {
        for (uint32_t control = 0; control < 3; ++control)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = control != 1;
            builder.setBackendBuildCfg(config);

            const auto& conv   = CallConv::get(CallConvKind::Swag);
            const auto  header = builder.createLabel();
            const auto  exit   = builder.createLabel();
            builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(threshold, conv.intArgRegs[2], MicroOpBits::B32);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(sum, ApInt(42, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.placeLabel(header);
            builder.emitLoadAmcRegMem(value, MicroOpBits::B32, base, index, 4, 0, MicroOpBits::B64);
            builder.emitLoadRegReg(updated, sum, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(updated, value, MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(value, threshold, MicroOpBits::B32);
            builder.emitLoadCondRegReg(sum, updated, condition, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            if (control == 2)
                builder.emitLoadRegReg(sum, value, MicroOpBits::B64);
            builder.placeLabel(exit);
            builder.emitLoadRegReg(conv.intReturn, sum, MicroOpBits::B64);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            const uint32_t vectors = control == 0 && condition != MicroCond::Less ? 1 : 0;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != vectors ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroLoopUnroll_VectorizesSignedWideningSum)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);
    constexpr MicroReg count = MicroReg::virtualIntReg(3);
    constexpr MicroReg input = MicroReg::virtualIntReg(4);
    constexpr MicroReg sum   = MicroReg::virtualIntReg(5);

    struct Shape
    {
        MicroOpBits sourceBits;
        uint64_t    displacement;
        bool        vectorize;
        bool        inputLiveAfter;
        bool        expected;
    };
    constexpr uint64_t maxOffset = 0x7FFFFFFF;
    const Shape        shapes[]  = {
        {MicroOpBits::B32, 0, true, false, true},
        {MicroOpBits::B32, maxOffset - 24, true, false, true},
        {MicroOpBits::B32, maxOffset - 23, true, false, false},
        {MicroOpBits::B32, 0, false, false, false},
        {MicroOpBits::B32, 0, true, true, false},
        {MicroOpBits::B16, 0, true, false, false},
    };

    for (const Shape& shape : shapes)
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.vectorize = shape.vectorize;
        builder.setBackendBuildCfg(config);

        const auto& conv   = CallConv::get(CallConvKind::Swag);
        const auto  header = builder.createLabel();
        const auto  exit   = builder.createLabel();
        builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(count, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadRegReg(sum, conv.intArgRegs[2], MicroOpBits::B64);
        builder.emitClearReg(index, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(input, MicroOpBits::B64, base, index, getNumBytes(shape.sourceBits), shape.displacement, MicroOpBits::B64);
        MicroInstr* load                        = builder.instructions().ptr(builder.instructions().lastInstructionRef());
        load->op                                = MicroInstrOpcode::LoadSignedExtAmcRegMem;
        load->ops(builder.operands())[4].opBits = shape.sourceBits;
        builder.emitOpBinaryRegReg(sum, input, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(index, count, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        if (shape.inputLiveAfter)
            builder.emitLoadRegReg(sum, input, MicroOpBits::B64);
        builder.placeLabel(exit);
        builder.emitLoadRegReg(conv.intReturn, sum, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        uint32_t widened = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::VecUnaryAmcRegMem)
                continue;
            const auto* ops = inst.ops(builder.operands());
            if (!ops || ops[3].opBits != MicroOpBits::B128 || ops[5].valueU64 != 4 || ops[7].microOp != MicroOp::VecWidenLoS32)
                return Result::Error;
            ++widened;
        }
        if (widened != (shape.expected ? 6 : 0) || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtAmcRegMem) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `c[j] = c[j] + s * b[j]` over doubles or floats gains, in front of the
// original loop, a vector loop over groups of four 256-bit registers and one
// over single registers, both fed by a broadcast of the scalar and addressed
// like the scalar accesses. The original loop stays as the short-row, overlap
// and remainder path.
// A second run leaves the scalar loop alone. Vectorization off, a scalar
// temporary read after the loop, a store to another slot than the one
// loaded, and a counter that does not start at zero all keep the scalar loop
// as it is.
SWC_TEST_BEGIN(LoopUnroll_IndexedStreamVectorizesAndKeepsScalarLoop)
{
    constexpr MicroReg baseB   = MicroReg::virtualIntReg(1);
    constexpr MicroReg baseC   = MicroReg::virtualIntReg(2);
    constexpr MicroReg count   = MicroReg::virtualIntReg(3);
    constexpr MicroReg index   = MicroReg::virtualIntReg(4);
    constexpr MicroReg scalar  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg product = MicroReg::virtualFloatReg(2);
    constexpr MicroReg element = MicroReg::virtualFloatReg(3);
    constexpr MicroReg target  = MicroReg::virtualFloatReg(4);

    for (const MicroOpBits bits : {MicroOpBits::B64, MicroOpBits::B32})
    {
        const uint64_t elementSize = bits == MicroOpBits::B64 ? 8 : 4;
        const MicroOp  broadcastOp = bits == MicroOpBits::B64 ? MicroOp::VecBroadcast64 : MicroOp::VecBroadcast32;
        for (uint32_t control = 0; control < 5; ++control)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = control != 1;
            builder.setBackendBuildCfg(config);

            const auto& conv   = CallConv::get(CallConvKind::Swag);
            const auto  header = builder.createLabel();
            const auto  exit   = builder.createLabel();
            builder.emitLoadRegReg(baseB, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(baseC, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[2], MicroOpBits::B64);
            builder.emitLoadRegReg(scalar, conv.floatArgRegs[0], bits);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.emitLoadRegImm(index, ApInt(control == 4 ? 0x10000000 : 0, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            builder.emitLoadRegReg(product, scalar, bits);
            builder.emitLoadAmcRegMem(element, bits, baseB, index, elementSize, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(product, element, MicroOp::FloatMultiply, bits);
            builder.emitLoadAmcRegMem(target, bits, baseC, index, elementSize, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(target, product, MicroOp::FloatAdd, bits);
            builder.emitLoadAmcMemReg(baseC, index, elementSize, control == 3 ? elementSize : 0, MicroOpBits::B64, target, bits);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            if (control == 2)
                builder.emitLoadRegReg(conv.floatReturn, target, bits);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            const bool     vectorized = control == 0;
            const uint32_t loads      = vectorized ? 2 + 2 * (4 + 1) : 2;
            const uint32_t stores     = vectorized ? 1 + 4 + 1 : 1;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != loads ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != stores)
                return Result::Error;

            // Every packed access, operation and the broadcast span 256 bits;
            // each register of a group sits one register further on.
            uint32_t broadcasts = 0;
            uint32_t operations = 0;
            uint32_t packed     = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (!ops)
                    continue;
                const bool load  = inst.op == MicroInstrOpcode::LoadAmcRegMem;
                const bool store = inst.op == MicroInstrOpcode::LoadAmcMemReg;
                if ((load || store) && ops[load ? 3 : 4].opBits == MicroOpBits::B256)
                {
                    if (ops[5].valueU64 != elementSize || ops[6].valueU64 % 32 != 0 || ops[6].valueU64 > 96)
                        return Result::Error;
                    ++packed;
                }
                else if (inst.op == MicroInstrOpcode::VecUnaryRegReg)
                {
                    if (ops[2].opBits != MicroOpBits::B256 || ops[3].microOp != broadcastOp || ops[1].reg != scalar)
                        return Result::Error;
                    ++broadcasts;
                }
                else if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg)
                {
                    if (ops[3].opBits != MicroOpBits::B256)
                        return Result::Error;
                    ++operations;
                }
                else if (inst.op == MicroInstrOpcode::CmpRegImm && ops[0].reg == count && ops[2].valueU64 != 0 &&
                         ops[2].valueU64 != 32 / elementSize && ops[2].valueU64 != 128 / elementSize)
                    return Result::Error;
            }
            if (broadcasts != (vectorized ? 1u : 0u) || operations != (vectorized ? 2 * (4u + 1u) : 0u) || packed != (vectorized ? 3 * (4u + 1u) : 0u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// `for index in count { colors[index] = Table[offset + coded[index]] }`: the loop copies the
// invariant `offset` into a temporary, adds the packed lane `coded[index]` to it, and uses the sum
// as the index of a table lookup. The temporary stops being an invariant at the add, so the lookup
// is a gather that cannot be packed: the loop must stay scalar. Control 1 stores the sum itself,
// `colors[index] = offset + coded[index]`, which does pack.
SWC_TEST_BEGIN(LoopUnroll_LaneRedefinedFromInvariantIsNotAnInvariantAddress)
{
    constexpr MicroReg coded   = MicroReg::virtualIntReg(1);
    constexpr MicroReg colors  = MicroReg::virtualIntReg(2);
    constexpr MicroReg count   = MicroReg::virtualIntReg(3);
    constexpr MicroReg table   = MicroReg::virtualIntReg(4);
    constexpr MicroReg offset  = MicroReg::virtualIntReg(5);
    constexpr MicroReg index   = MicroReg::virtualIntReg(6);
    constexpr MicroReg widened = MicroReg::virtualIntReg(7);
    constexpr MicroReg sum     = MicroReg::virtualIntReg(8);
    constexpr MicroReg address = MicroReg::virtualIntReg(9);
    constexpr MicroReg value   = MicroReg::virtualIntReg(10);

    for (uint32_t control = 0; control < 2; ++control)
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.vectorize = true;
        builder.setBackendBuildCfg(config);

        const auto& conv   = CallConv::get(CallConvKind::Swag);
        const auto  header = builder.createLabel();
        const auto  exit   = builder.createLabel();
        builder.emitLoadRegReg(coded, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(colors, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadRegReg(count, conv.intArgRegs[2], MicroOpBits::B64);
        builder.emitLoadRegReg(table, conv.intArgRegs[3], MicroOpBits::B64);
        builder.emitLoadRegReg(offset, conv.intArgRegs[4], MicroOpBits::B32);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.placeLabel(header);
        builder.emitLoadZeroExtendRegReg(widened, index, MicroOpBits::B64, MicroOpBits::B32);
        builder.emitLoadRegReg(sum, offset, MicroOpBits::B64);
        builder.emitOpBinaryRegAmcMem(sum, coded, widened, 4, 0, MicroOp::Add, MicroOpBits::B32);
        if (control == 0)
        {
            builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, table, sum, 4, 0, MicroOpBits::B64);
            builder.emitLoadRegMem(value, address, 0, MicroOpBits::B32);
            builder.emitLoadAmcMemReg(colors, widened, 4, 0, MicroOpBits::B64, value, MicroOpBits::B32);
        }
        else
            builder.emitLoadAmcMemReg(colors, widened, 4, 0, MicroOpBits::B64, sum, MicroOpBits::B32);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(index, count, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        uint32_t packedAccesses = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadAmcMemReg && ops[4].opBits == MicroOpBits::B256)
                ++packedAccesses;
        }

        // The gather keeps its scalar loop and the one store it had; the plain sum packs.
        if (control == 0 && (packedAccesses != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 2 ||
                             Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != 1))
            return Result::Error;
        if (control == 1 && packedAccesses == 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `d[j] = a[j] * b[j] + c[j]` has no fixed instruction shape the stream pattern knows, yet every
// access walks the counter with a unit stride, so the loop gains packed groups in front of the
// original loop. The packed loops differ from the scalar loop only in width: the vector path
// stays out when a scalar temporary is read after the loop, a value is carried between
// iterations, the store lands within one group of a load of its own base, vectorization is off,
// or the counter does not start at zero.
SWC_TEST_BEGIN(LoopUnroll_FloatElementwiseVectorizesAnyExpressionShape)
{
    constexpr MicroReg baseA   = MicroReg::virtualIntReg(1);
    constexpr MicroReg baseB   = MicroReg::virtualIntReg(2);
    constexpr MicroReg baseC   = MicroReg::virtualIntReg(3);
    constexpr MicroReg baseD   = MicroReg::virtualIntReg(4);
    constexpr MicroReg count   = MicroReg::virtualIntReg(5);
    constexpr MicroReg index   = MicroReg::virtualIntReg(6);
    constexpr MicroReg left    = MicroReg::virtualFloatReg(1);
    constexpr MicroReg right   = MicroReg::virtualFloatReg(2);
    constexpr MicroReg addend  = MicroReg::virtualFloatReg(3);
    constexpr MicroReg carried = MicroReg::virtualFloatReg(4);

    for (const MicroOpBits bits : {MicroOpBits::B64, MicroOpBits::B32})
    {
        const uint64_t elementSize = bits == MicroOpBits::B64 ? 8 : 4;
        for (uint32_t control = 0; control < 7; ++control)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = control != 1;
            builder.setBackendBuildCfg(config);

            const auto& conv   = CallConv::get(CallConvKind::Swag);
            const auto  header = builder.createLabel();
            const auto  exit   = builder.createLabel();
            builder.emitLoadRegReg(baseA, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(baseB, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(baseC, conv.intArgRegs[2], MicroOpBits::B64);
            builder.emitLoadRegReg(baseD, conv.intArgRegs[3], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[4], MicroOpBits::B64);
            builder.emitLoadRegReg(carried, conv.floatArgRegs[0], bits);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.emitLoadRegImm(index, ApInt(control == 6 ? 0x10000000 : 0, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            builder.emitLoadAmcRegMem(left, bits, baseA, index, elementSize, 0, MicroOpBits::B64);
            builder.emitLoadAmcRegMem(right, bits, baseB, index, elementSize, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(left, right, MicroOp::FloatMultiply, bits);
            builder.emitLoadAmcRegMem(addend, bits, baseC, index, elementSize, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(left, addend, MicroOp::FloatAdd, bits);
            if (control == 5)
                builder.emitOpBinaryRegReg(carried, left, MicroOp::FloatAdd, bits);
            // Control 4 stores one element above the first input's own row, within one group;
            // control 3 stores one element above another row, which a runtime check covers.
            const uint64_t storeDisp = control == 3 || control == 4 ? elementSize : 0;
            builder.emitLoadAmcMemReg(control == 4 ? baseA : baseD, index, elementSize, storeDisp, MicroOpBits::B64, left, bits);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            if (control == 2)
                builder.emitLoadRegReg(conv.floatReturn, left, bits);
            if (control == 5)
                builder.emitLoadRegReg(conv.floatReturn, carried, bits);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            const bool     vectorized = control == 0 || control == 3;
            const uint32_t groups     = 4 + 1;
            const uint32_t loads      = vectorized ? 3 + 3 * groups : 3;
            const uint32_t stores     = vectorized ? 1 + groups : 1;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != loads ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != stores)
                return Result::Error;

            uint32_t packedAccesses = 0;
            uint32_t operations     = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (!ops)
                    continue;
                const bool load  = inst.op == MicroInstrOpcode::LoadAmcRegMem;
                const bool store = inst.op == MicroInstrOpcode::LoadAmcMemReg;
                if ((load || store) && ops[load ? 3 : 4].opBits == MicroOpBits::B256)
                {
                    if (ops[5].valueU64 != elementSize || (ops[6].valueU64 - (store && control == 3 ? elementSize : 0)) % 32 != 0 || ops[6].valueU64 > 96 + elementSize)
                        return Result::Error;
                    ++packedAccesses;
                }
                else if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg)
                {
                    if (ops[3].opBits != MicroOpBits::B256)
                        return Result::Error;
                    ++operations;
                }
            }
            if (packedAccesses != (vectorized ? 4 * groups : 0u) || operations != (vectorized ? 2 * groups : 0u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop indexed by three times its counter walks an array of three-element groups. Three copies
// of one computation, one per element and each on its own element, are the elementwise loop over
// the flattened array: three packed registers carry whole groups and the original loop stays for
// the rest. Bodies that differ between the copies or cross elements, and a build without
// vectorization, keep the scalar loop alone.
SWC_TEST_BEGIN(LoopUnroll_GroupsOfThreeFlattenIntoPackedLoop)
{
    constexpr MicroReg baseA = MicroReg::virtualIntReg(1);
    constexpr MicroReg baseB = MicroReg::virtualIntReg(2);
    constexpr MicroReg baseC = MicroReg::virtualIntReg(3);
    constexpr MicroReg count = MicroReg::virtualIntReg(4);
    constexpr MicroReg index = MicroReg::virtualIntReg(5);
    constexpr MicroReg group = MicroReg::virtualIntReg(6);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t elementSize = bits == MicroOpBits::B64 ? 8 : 4;
        for (uint32_t control = 0; control < 5; ++control)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = control != 1;
            builder.setBackendBuildCfg(config);

            const auto& conv   = CallConv::get(CallConvKind::Swag);
            const auto  header = builder.createLabel();
            const auto  exit   = builder.createLabel();
            builder.emitLoadRegReg(baseA, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(baseB, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(baseC, conv.intArgRegs[2], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[3], MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            builder.emitLoadAddressAmcRegMem(group, MicroOpBits::B64, index, index, 2, 0, MicroOpBits::B64);
            for (uint32_t element = 0; element < 3; ++element)
            {
                const MicroReg left  = MicroReg::virtualFloatReg(1 + 2 * element);
                const MicroReg right = MicroReg::virtualFloatReg(2 + 2 * element);
                // Control 3 reads the first input from the next element of the group.
                const uint32_t first = control == 3 ? (element + 1) % 3 : element;
                builder.emitLoadAmcRegMem(left, bits, baseA, group, elementSize, first * elementSize, MicroOpBits::B64);
                builder.emitLoadAmcRegMem(right, bits, baseB, group, elementSize, element * elementSize, MicroOpBits::B64);
                // Control 2 multiplies where the last element adds.
                builder.emitOpBinaryRegReg(left, right, control == 2 && element == 2 ? MicroOp::FloatMultiply : MicroOp::FloatAdd, bits);
                // Control 4 stores into the first input's own array.
                builder.emitLoadAmcMemReg(control == 4 ? baseA : baseC, group, elementSize, element * elementSize, MicroOpBits::B64, left, bits);
            }
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            const bool vectorized = control == 0 || control == 4;

            uint32_t packedLoads  = 0;
            uint32_t packedStores = 0;
            uint32_t operations   = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (!ops)
                    continue;
                const bool load  = inst.op == MicroInstrOpcode::LoadAmcRegMem;
                const bool store = inst.op == MicroInstrOpcode::LoadAmcMemReg;
                if ((load || store) && ops[load ? 3 : 4].opBits == MicroOpBits::B256)
                {
                    // Three registers per pass, each one register above the last.
                    if (ops[5].valueU64 != elementSize || ops[6].valueU64 % 32 != 0 || ops[6].valueU64 > 64)
                        return Result::Error;
                    load ? ++packedLoads : ++packedStores;
                }
                else if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg)
                {
                    if (ops[3].opBits != MicroOpBits::B256)
                        return Result::Error;
                    ++operations;
                }
            }
            if (packedLoads != (vectorized ? 6u : 0u) || packedStores != (vectorized ? 3u : 0u) || operations != (vectorized ? 3u : 0u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Two stores in one body vectorize when no pair of accesses can meet at different iterations of
// one group: the second store goes to its own row, to the first store's address, or a whole
// group above it, or the row of an input at the same index. It stays scalar one element above or
// below the first store.
SWC_TEST_BEGIN(LoopUnroll_FloatElementwiseVectorizesSeveralStores)
{
    constexpr MicroReg baseA = MicroReg::virtualIntReg(1);
    constexpr MicroReg baseB = MicroReg::virtualIntReg(2);
    constexpr MicroReg baseC = MicroReg::virtualIntReg(3);
    constexpr MicroReg baseD = MicroReg::virtualIntReg(4);
    constexpr MicroReg count = MicroReg::virtualIntReg(5);
    constexpr MicroReg index = MicroReg::virtualIntReg(6);
    constexpr MicroReg left  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg right = MicroReg::virtualFloatReg(2);

    for (const MicroOpBits bits : {MicroOpBits::B64, MicroOpBits::B32})
    {
        const uint64_t elementSize = bits == MicroOpBits::B64 ? 8 : 4;
        for (uint32_t control = 0; control < 7; ++control)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = true;
            builder.setBackendBuildCfg(config);

            const auto& conv   = CallConv::get(CallConvKind::Swag);
            const auto  header = builder.createLabel();
            const auto  exit   = builder.createLabel();
            builder.emitLoadRegReg(baseA, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(baseB, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(baseC, conv.intArgRegs[2], MicroOpBits::B64);
            builder.emitLoadRegReg(baseD, conv.intArgRegs[3], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[4], MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            builder.emitLoadAmcRegMem(left, bits, baseA, index, elementSize, 0, MicroOpBits::B64);
            builder.emitLoadAmcRegMem(right, bits, baseB, index, elementSize, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(left, right, MicroOp::FloatAdd, bits);
            // Control 0: the second store is another row. 1: one element above the first.
            // 2: one element below. 3: the first store's address. 4: one group above. 5: the
            // second input's row. 6: the first input's row.
            builder.emitLoadAmcMemReg(baseC, index, elementSize, control == 1 ? elementSize : 0, MicroOpBits::B64, left, bits);
            builder.emitOpBinaryRegReg(right, right, MicroOp::FloatMultiply, bits);
            const MicroReg secondBase = control == 0 || control == 4 ? baseD : (control == 5 ? baseB : (control == 6 ? baseA : baseC));
            uint64_t       secondDisp = 0;
            if (control == 2)
                secondDisp = static_cast<uint64_t>(-static_cast<int64_t>(elementSize));
            else if (control == 4)
                secondDisp = 4 * 32;
            builder.emitLoadAmcMemReg(secondBase, index, elementSize, secondDisp, MicroOpBits::B64, right, bits);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

            // Controls 1 and 2 are rejected statically: the stores meet within a group.
            const bool vectorized  = control != 1 && control != 2;
            uint32_t   packedLoads = 0, packedStores = 0, packedOps = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (!ops)
                    continue;
                const bool load  = inst.op == MicroInstrOpcode::LoadAmcRegMem;
                const bool store = inst.op == MicroInstrOpcode::LoadAmcMemReg;
                if ((load || store) && ops[load ? 3 : 4].opBits == MicroOpBits::B256)
                {
                    ++(load ? packedLoads : packedStores);
                    if (ops[5].valueU64 != elementSize)
                        return Result::Error;
                }
                else if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == MicroOpBits::B256)
                    ++packedOps;
            }
            if (vectorized ? (packedStores < 4 || packedStores % 2 != 0 || packedLoads < 4 || packedOps < 4) : (packedStores || packedLoads || packedOps))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// An integer register that takes `acc op= element` through a temporary becomes packed partial
// results folded back into the register before the scalar remainder. The loop stays scalar when
// the running value is stored each iteration, or the temporary escapes.
SWC_TEST_BEGIN(LoopUnroll_FloatSumsNeedReassociationPermission)
{
    constexpr MicroReg left    = MicroReg::virtualIntReg(1);
    constexpr MicroReg right   = MicroReg::virtualIntReg(2);
    constexpr MicroReg count   = MicroReg::virtualIntReg(3);
    constexpr MicroReg index   = MicroReg::virtualIntReg(4);
    constexpr MicroReg sum     = MicroReg::virtualFloatReg(1);
    constexpr MicroReg term    = MicroReg::virtualFloatReg(2);
    constexpr MicroReg factor  = MicroReg::virtualFloatReg(3);
    constexpr MicroReg updated = MicroReg::virtualFloatReg(4);
    const auto&        conv    = CallConv::get(CallConvKind::Swag);
    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool allowed : {false, true})
        {
            Runtime::BuildCfgBackend config{};
            config.vectorize         = true;
            config.math.fma          = true;
            config.math.noNaN        = true;
            config.math.noInf        = true;
            config.math.noSignedZero = true;
            config.math.unsafe       = allowed;
            MicroBuilder builder(ctx);
            builder.setBackendBuildCfg(config);
            const auto header = builder.createLabel();
            const auto exit   = builder.createLabel();
            builder.emitLoadRegReg(left, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(right, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[2], MicroOpBits::B64);
            builder.emitLoadRegReg(sum, conv.floatReturn, bits);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.placeLabel(header);
            builder.emitLoadAmcRegMem(term, bits, left, index, getNumBytes(bits), 0, MicroOpBits::B64);
            if (bits == MicroOpBits::B32)
            {
                builder.emitLoadAmcRegMem(factor, bits, right, index, getNumBytes(bits), 0, MicroOpBits::B64);
                builder.emitOpBinaryRegReg(term, factor, MicroOp::FloatMultiply, bits);
                builder.emitOpBinaryRegRegReg(sum, sum, term, MicroOp::FloatAdd, bits);
            }
            else
            {
                builder.emitLoadRegReg(updated, sum, bits);
                builder.emitOpBinaryRegReg(updated, term, MicroOp::FloatAdd, bits);
                builder.emitLoadRegReg(sum, updated, bits);
            }
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            builder.emitLoadRegReg(conv.floatReturn, sum, bits);
            builder.emitRet();

            MicroLoopUnrollPass vectorize(true);
            MicroPassManager    manager;
            MicroPassContext    passContext;
            manager.addVectorizePass(vectorize);
            SWC_RESULT(builder.runPasses(manager, nullptr, passContext));
            const auto packed = bits == MicroOpBits::B32 ? MicroOp::VecAddF32 : MicroOp::VecAddF64;
            bool       group  = false;
            bool       fold   = false;
            bool       tail   = false;
            for (const MicroInstr& instruction : builder.instructions().view())
            {
                const auto* ops = instruction.ops(builder.operands());
                if (instruction.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == packed)
                {
                    group |= ops[3].opBits == MicroOpBits::B256;
                    fold |= ops[3].opBits == MicroOpBits::B128;
                }
                if (instruction.op == MicroInstrOpcode::LoadAmcRegMem && ops[0].reg == term && ops[3].opBits == bits)
                    tail = true;
            }
            if (group != allowed || fold != allowed || !tail)
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_IntegerReductionKeepsRunningValuesScalar)
{
    constexpr MicroReg base      = MicroReg::virtualIntReg(1);
    constexpr MicroReg count     = MicroReg::virtualIntReg(2);
    constexpr MicroReg index     = MicroReg::virtualIntReg(3);
    constexpr MicroReg acc       = MicroReg::virtualIntReg(4);
    constexpr MicroReg temporary = MicroReg::virtualIntReg(5);
    constexpr MicroReg out       = MicroReg::virtualIntReg(6);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t elementSize = bits == MicroOpBits::B64 ? 8 : 4;
        for (uint32_t control = 0; control < 3; ++control)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = true;
            builder.setBackendBuildCfg(config);

            const auto& conv   = CallConv::get(CallConvKind::Swag);
            const auto  header = builder.createLabel();
            const auto  exit   = builder.createLabel();
            builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(out, conv.intArgRegs[2], MicroOpBits::B64);
            builder.emitLoadRegImm(acc, ApInt(0, 64), bits);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            builder.emitLoadRegReg(temporary, acc, bits);
            builder.emitOpBinaryRegAmcMem(temporary, base, index, elementSize, 0, MicroOp::Add, bits);
            builder.emitLoadRegReg(acc, temporary, bits);
            // Control 1 stores the running value; control 2 reads the temporary after the loop.
            if (control == 1)
                builder.emitLoadAmcMemReg(out, index, elementSize, 0, MicroOpBits::B64, acc, bits);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            builder.emitLoadRegReg(conv.intReturn, control == 2 ? temporary : acc, bits);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

            uint32_t packedOps = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (ops && inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == MicroOpBits::B256)
                    ++packedOps;
            }

            // 64-bit sums are already claimed by the dedicated sum vectorizer, which emits other forms.
            if (control == 0 ? (bits == MicroOpBits::B32 && packedOps < 2) : packedOps != 0)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A compare and the conditional move that keeps the smaller or larger of a loaded lane and a
// carried register become a packed minimum or maximum folded into the register. Signed and
// unsigned orders, either operand order and both comparison senses pick the matching packed
// operation. Qwords use a compare and blend, with sign bias for unsigned order.
// A compare separated from its conditional move stays scalar.
SWC_TEST_BEGIN(LoopUnroll_MinMaxSelectBecomesPackedReduction)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg index = MicroReg::virtualIntReg(3);
    constexpr MicroReg acc   = MicroReg::virtualIntReg(4);
    constexpr MicroReg value = MicroReg::virtualIntReg(5);
    constexpr MicroReg other = MicroReg::virtualIntReg(6);

    struct Shape
    {
        MicroCond cond;
        bool      valueFirst;
        MicroOp   expected;
    };
    const Shape shapes[] = {
        {MicroCond::Less, true, MicroOp::VecMinS32},
        {MicroCond::Greater, false, MicroOp::VecMinS32},
        {MicroCond::Greater, true, MicroOp::VecMaxS32},
        {MicroCond::Less, false, MicroOp::VecMaxS32},
        {MicroCond::GreaterOrEqual, false, MicroOp::VecMinS32},
        {MicroCond::LessOrEqual, false, MicroOp::VecMaxS32},
        {MicroCond::Below, true, MicroOp::VecMinU32},
        {MicroCond::Above, true, MicroOp::VecMaxU32},
        {MicroCond::AboveOrEqual, false, MicroOp::VecMinU32},
        {MicroCond::BelowOrEqual, false, MicroOp::VecMaxU32},
    };

    // Exercise both widths with and without adjacency between the compare and the move.
    for (const Shape& shape : shapes)
    {
        for (uint32_t control = 0; control < 4; ++control)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = true;
            builder.setBackendBuildCfg(config);

            const MicroOpBits width  = control >= 2 ? MicroOpBits::B64 : MicroOpBits::B32;
            const auto&       conv   = CallConv::get(CallConvKind::Swag);
            const auto        header = builder.createLabel();
            const auto        exit   = builder.createLabel();
            builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegMem(acc, base, 0, width);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            builder.emitLoadAmcRegMem(value, width, base, index, width == MicroOpBits::B64 ? 8 : 4, 0, MicroOpBits::B64);
            if (shape.valueFirst)
                builder.emitCmpRegReg(value, acc, width);
            else
                builder.emitCmpRegReg(acc, value, width);
            if (control % 2 != 0)
                builder.emitLoadRegImm(other, ApInt(7, 64), MicroOpBits::B32);
            builder.emitLoadCondRegReg(acc, value, shape.cond, width);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            builder.emitLoadRegReg(conv.intReturn, acc, width);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

            const bool    wide        = width == MicroOpBits::B64;
            const bool    signedOrder = shape.expected == MicroOp::VecMinS32 || shape.expected == MicroOp::VecMaxS32;
            const MicroOp expected    = wide ? MicroOp::VecCmpGtS64 : shape.expected;
            uint32_t      wanted      = 0;
            uint32_t      packed      = 0;
            uint32_t      blends      = 0;
            uint32_t      biasOps     = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (ops && inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == MicroOpBits::B256)
                {
                    ++packed;
                    if (ops[4].microOp == expected)
                        ++wanted;
                    if (ops[4].microOp == MicroOp::VecXor || ops[4].microOp == MicroOp::VecCmpEq64)
                        ++biasOps;
                }
                if (ops && inst.op == MicroInstrOpcode::OpTernaryRegRegReg && ops[3].opBits == MicroOpBits::B256 && ops[4].microOp == MicroOp::VecBlendVB)
                    ++blends;
            }

            const bool vectorized = control % 2 == 0;
            if (vectorized ? (wanted < 2 || packed != wanted + biasOps || blends != (wide ? wanted : 0)) : (packed != 0 || blends != 0))
                return Result::Error;
            if ((biasOps != 0) != (vectorized && wide && !signedOrder))
                return Result::Error;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// `count += condition`: the condition of each element is a lane of ones or zeros, and the count
// adds them up on lanes. The condition byte read by anything else keeps the loop scalar.
SWC_TEST_BEGIN(LoopUnroll_ConditionalCountBecomesPackedCompare)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg count  = MicroReg::virtualIntReg(2);
    constexpr MicroReg index  = MicroReg::virtualIntReg(3);
    constexpr MicroReg acc    = MicroReg::virtualIntReg(4);
    constexpr MicroReg value  = MicroReg::virtualIntReg(5);
    constexpr MicroReg limit  = MicroReg::virtualIntReg(6);
    constexpr MicroReg holds  = MicroReg::virtualIntReg(7);
    constexpr MicroReg addend = MicroReg::virtualIntReg(8);

    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        const MicroOpBits        width   = variant & 1 ? MicroOpBits::B64 : MicroOpBits::B32;
        const bool               escapes = variant >= 2;
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.vectorize = true;
        builder.setBackendBuildCfg(config);

        const auto& conv   = CallConv::get(CallConvKind::Swag);
        const auto  header = builder.createLabel();
        const auto  exit   = builder.createLabel();
        builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(count, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadRegReg(limit, conv.intArgRegs[2], MicroOpBits::B32);
        builder.emitLoadRegImm(acc, ApInt(0, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B32, base, index, 4, 0, MicroOpBits::B64);
        builder.emitCmpRegReg(value, limit, MicroOpBits::B32);
        builder.emitSetCondReg(holds, MicroCond::Less);
        builder.emitLoadZeroExtendRegReg(addend, holds, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(acc, addend, MicroOp::Add, width);
        if (escapes)
            builder.emitLoadMemReg(base, 0, holds, MicroOpBits::B8);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(index, count, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitLoadRegReg(conv.intReturn, acc, width);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        uint32_t compares = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (ops && inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecCmpGtS32)
                ++compares;
        }
        if ((compares != 0) == escapes)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A sum of products of extended words adds them in pairs. A 64-bit sum cannot: two products of the
// lowest word exceed a dword. It keeps the products apart, and one that reads a sign-extended 32-bit
// product through its zero-extended register multiplies doublewords.
SWC_TEST_BEGIN(LoopUnroll_SumOfWordProductsAddsInPairs)
{
    constexpr MicroReg left  = MicroReg::virtualIntReg(1);
    constexpr MicroReg right = MicroReg::virtualIntReg(2);
    constexpr MicroReg count = MicroReg::virtualIntReg(3);
    constexpr MicroReg index = MicroReg::virtualIntReg(4);
    constexpr MicroReg acc   = MicroReg::virtualIntReg(5);
    constexpr MicroReg a     = MicroReg::virtualIntReg(6);
    constexpr MicroReg b     = MicroReg::virtualIntReg(7);

    struct Shape
    {
        MicroOpBits product;
        MicroOpBits sum;
        MicroOp     expected;
    };
    for (const Shape& shape : {Shape{MicroOpBits::B32, MicroOpBits::B32, MicroOp::VecMaddS16}, Shape{MicroOpBits::B64, MicroOpBits::B64, MicroOp::VecMul32}, Shape{MicroOpBits::B32, MicroOpBits::B64, MicroOp::VecMul32}})
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.vectorize = true;
        builder.setBackendBuildCfg(config);

        const auto& conv   = CallConv::get(CallConvKind::Swag);
        const auto  header = builder.createLabel();
        const auto  exit   = builder.createLabel();
        builder.emitLoadRegReg(left, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(right, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadRegReg(count, conv.intArgRegs[2], MicroOpBits::B64);
        builder.emitLoadRegImm(acc, ApInt(0, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        for (const auto& [value, base, address] : {std::tuple{a, left, MicroReg::virtualIntReg(8)}, std::tuple{b, right, MicroReg::virtualIntReg(9)}})
        {
            builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 2, 0, MicroOpBits::B64);
            builder.emitLoadSignedExtendRegMem(value, address, 0, shape.product, MicroOpBits::B16);
        }
        builder.emitOpBinaryRegReg(a, b, MicroOp::MultiplySigned, shape.product);
        builder.emitOpBinaryRegReg(acc, a, MicroOp::Add, shape.sum);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(index, count, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitLoadRegReg(conv.intReturn, acc, shape.sum);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        bool pairs  = false;
        bool wanted = false;
        bool packed = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (!ops || inst.op != MicroInstrOpcode::OpBinaryRegRegReg || ops[3].opBits != MicroOpBits::B256)
                continue;
            packed = true;
            pairs |= ops[4].microOp == MicroOp::VecMaddS16;
            wanted |= ops[4].microOp == shape.expected;
        }
        if (!packed || !wanted || (pairs && shape.expected != MicroOp::VecMaddS16))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A lane clamped against an invariant bound or another lane is a packed minimum or maximum per
// element, stored to the output. The clamp keeps the order of the two bounds.
SWC_TEST_BEGIN(LoopUnroll_ClampSelectsBecomePackedMinMax)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg out   = MicroReg::virtualIntReg(2);
    constexpr MicroReg count = MicroReg::virtualIntReg(3);
    constexpr MicroReg low   = MicroReg::virtualIntReg(4);
    constexpr MicroReg high  = MicroReg::virtualIntReg(5);
    constexpr MicroReg index = MicroReg::virtualIntReg(6);
    constexpr MicroReg value = MicroReg::virtualIntReg(7);

    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend config{};
    config.vectorize = true;
    builder.setBackendBuildCfg(config);

    const auto& conv   = CallConv::get(CallConvKind::Swag);
    const auto  header = builder.createLabel();
    const auto  exit   = builder.createLabel();
    builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
    builder.emitLoadRegReg(out, conv.intArgRegs[1], MicroOpBits::B64);
    builder.emitLoadRegReg(count, conv.intArgRegs[2], MicroOpBits::B64);
    builder.emitLoadRegReg(low, conv.intArgRegs[3], MicroOpBits::B32);
    builder.emitLoadRegReg(high, conv.intArgRegs[4], MicroOpBits::B32);
    builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
    builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B32, base, index, 4, 0, MicroOpBits::B64);
    builder.emitCmpRegReg(value, low, MicroOpBits::B32);
    builder.emitLoadCondRegReg(value, low, MicroCond::Less, MicroOpBits::B32);
    builder.emitCmpRegReg(value, high, MicroOpBits::B32);
    builder.emitLoadCondRegReg(value, high, MicroCond::Greater, MicroOpBits::B32);
    builder.emitLoadAmcMemReg(out, index, 4, 0, MicroOpBits::B64, value, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(index, count, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
    builder.placeLabel(exit);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

    uint32_t maxes = 0;
    uint32_t mins  = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (ops && inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == MicroOpBits::B256)
        {
            maxes += ops[4].microOp == MicroOp::VecMaxS32;
            mins += ops[4].microOp == MicroOp::VecMinS32;
        }
    }

    if (maxes == 0 || mins == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Two bytes or words extended to 32 bits, added or subtracted there and clamped to the range of the
// element are one packed saturating operation. Another bound, or an unsigned clamp of a difference
// that may be negative, computes and clamps on doublewords, and saturates nothing.
SWC_TEST_BEGIN(LoopUnroll_ClampedNarrowSumBecomesSaturatingLanes)
{
    constexpr MicroReg out   = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    constexpr MicroReg count = MicroReg::virtualIntReg(4);
    constexpr MicroReg low   = MicroReg::virtualIntReg(5);
    constexpr MicroReg high  = MicroReg::virtualIntReg(6);
    constexpr MicroReg index = MicroReg::virtualIntReg(7);
    constexpr MicroReg a     = MicroReg::virtualIntReg(8);
    constexpr MicroReg b     = MicroReg::virtualIntReg(9);

    struct Shape
    {
        MicroOpBits width;
        bool        isSigned;
        MicroOp     operation;
        int64_t     low;
        int64_t     high;
        MicroCond   below;    // Equal leaves the low clamp out
        MicroCond   above;    // Equal leaves the high clamp out
        MicroOp     expected; // Move when no saturating operation is exact
    };
    const Shape shapes[] = {
        {MicroOpBits::B16, true, MicroOp::Add, -32768, 32767, MicroCond::Less, MicroCond::Greater, MicroOp::VecSatAddS16},
        {MicroOpBits::B16, true, MicroOp::Subtract, -32768, 32767, MicroCond::LessOrEqual, MicroCond::GreaterOrEqual, MicroOp::VecSatSubS16},
        {MicroOpBits::B8, true, MicroOp::Add, -128, 127, MicroCond::Less, MicroCond::Greater, MicroOp::VecSatAddS8},
        {MicroOpBits::B8, false, MicroOp::Add, 0, 255, MicroCond::Equal, MicroCond::Greater, MicroOp::VecSatAddU8},
        {MicroOpBits::B8, false, MicroOp::Add, 0, 255, MicroCond::Equal, MicroCond::Above, MicroOp::VecSatAddU8},
        {MicroOpBits::B8, false, MicroOp::Subtract, 0, 255, MicroCond::Less, MicroCond::Equal, MicroOp::VecSatSubU8},
        {MicroOpBits::B16, false, MicroOp::Subtract, 0, 65535, MicroCond::Less, MicroCond::Greater, MicroOp::VecSatSubU16},
        {MicroOpBits::B16, true, MicroOp::Add, -32768, 32766, MicroCond::Less, MicroCond::Greater, MicroOp::Move},
        {MicroOpBits::B16, true, MicroOp::Add, -32768, 32767, MicroCond::Equal, MicroCond::Greater, MicroOp::Move},
        {MicroOpBits::B16, true, MicroOp::Add, -32768, 32767, MicroCond::Less, MicroCond::Above, MicroOp::Move},
        {MicroOpBits::B8, false, MicroOp::Subtract, 0, 255, MicroCond::Equal, MicroCond::Above, MicroOp::Move},
        {MicroOpBits::B8, false, MicroOp::Subtract, 0, 255, MicroCond::Below, MicroCond::Equal, MicroOp::Move},
    };

    for (const Shape& shape : shapes)
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.vectorize = true;
        builder.setBackendBuildCfg(config);

        const auto&    conv     = CallConv::get(CallConvKind::Swag);
        const auto     header   = builder.createLabel();
        const auto     exit     = builder.createLabel();
        const uint64_t scale    = getNumBytes(shape.width);
        const ApInt    lowBound = ApInt(static_cast<uint32_t>(shape.low), 32);
        const ApInt    upBound  = ApInt(static_cast<uint32_t>(shape.high), 32);
        builder.emitLoadRegReg(out, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(left, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadRegReg(right, conv.intArgRegs[2], MicroOpBits::B64);
        builder.emitLoadRegReg(count, conv.intArgRegs[3], MicroOpBits::B64);
        builder.emitLoadRegImm(low, lowBound, MicroOpBits::B32);
        builder.emitLoadRegImm(high, upBound, MicroOpBits::B32);
        builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        for (const auto& [value, base] : {std::pair{a, left}, std::pair{b, right}})
        {
            const MicroReg address = MicroReg::virtualIntReg(value == a ? 10 : 11);
            builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, scale, 0, MicroOpBits::B64);
            if (shape.isSigned)
                builder.emitLoadSignedExtendRegMem(value, address, 0, MicroOpBits::B32, shape.width);
            else
                builder.emitLoadZeroExtendRegMem(value, address, 0, MicroOpBits::B32, shape.width);
        }

        builder.emitOpBinaryRegReg(a, b, shape.operation, MicroOpBits::B32);
        if (shape.below != MicroCond::Equal)
        {
            builder.emitCmpRegImm(a, lowBound, MicroOpBits::B32);
            builder.emitLoadCondRegReg(a, low, shape.below, MicroOpBits::B32);
        }
        if (shape.above != MicroCond::Equal)
        {
            builder.emitCmpRegImm(a, upBound, MicroOpBits::B32);
            builder.emitLoadCondRegReg(a, high, shape.above, MicroOpBits::B32);
        }

        builder.emitLoadAmcMemReg(out, index, scale, 0, MicroOpBits::B64, a, shape.width);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(index, count, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        uint32_t saturating = 0;
        uint32_t wanted     = 0;
        uint32_t packed     = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (!ops || inst.op != MicroInstrOpcode::OpBinaryRegRegReg || ops[3].opBits != MicroOpBits::B256)
                continue;
            ++packed;
            saturating += ops[4].microOp >= MicroOp::VecSatAddS8 && ops[4].microOp <= MicroOp::VecSatSubU16;
            wanted += ops[4].microOp == shape.expected;
        }

        if (shape.expected == MicroOp::Move ? !packed || saturating : !wanted || packed != wanted)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An extremum and its index run on eight lanes whose bests keep the trip that gave them. The
// scalar loop stays alone when the two moves test different conditions, when the condition is an
// equality, and when the last element is read after the loop.
SWC_TEST_BEGIN(LoopUnroll_ExtremumWithItsIndexRunsOnLanes)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg index = MicroReg::virtualIntReg(3);
    constexpr MicroReg value = MicroReg::virtualIntReg(4);
    constexpr MicroReg best  = MicroReg::virtualIntReg(5);
    constexpr MicroReg at    = MicroReg::virtualIntReg(6);

    struct Shape
    {
        MicroCond select;
        MicroCond keep;
        bool      readsValueAfter;
        MicroOp   expected; // the packed pick, Move when the loop must stay scalar
    };
    const Shape shapes[] = {
        {MicroCond::Less, MicroCond::Less, false, MicroOp::VecMinS32},
        {MicroCond::GreaterOrEqual, MicroCond::GreaterOrEqual, false, MicroOp::VecMaxS32},
        {MicroCond::BelowOrEqual, MicroCond::BelowOrEqual, false, MicroOp::VecMinU32},
        {MicroCond::Above, MicroCond::Above, false, MicroOp::VecMaxU32},
        {MicroCond::Less, MicroCond::LessOrEqual, false, MicroOp::Move},
        {MicroCond::Equal, MicroCond::Equal, false, MicroOp::Move},
        {MicroCond::Less, MicroCond::Less, true, MicroOp::Move},
    };
    for (const Shape& shape : shapes)
    {
        MicroBuilder             builder(ctx);
        Runtime::BuildCfgBackend config{};
        config.vectorize = true;
        builder.setBackendBuildCfg(config);

        const auto& conv   = CallConv::get(CallConvKind::Swag);
        const auto  header = builder.createLabel();
        const auto  exit   = builder.createLabel();
        builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(count, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadRegMem(best, base, 0, MicroOpBits::B32);
        builder.emitClearReg(at, MicroOpBits::B64);
        builder.emitClearReg(value, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, exit);
        builder.emitClearReg(index, MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B32, base, index, 4, 0, MicroOpBits::B64);
        builder.emitCmpRegReg(value, best, MicroOpBits::B32);
        builder.emitLoadCondRegReg(best, value, shape.select, MicroOpBits::B32);
        builder.emitLoadCondRegReg(at, index, shape.keep, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(index, count, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitLoadMemReg(base, 0, best, MicroOpBits::B32);
        if (shape.readsValueAfter)
            builder.emitLoadMemReg(base, 4, value, MicroOpBits::B32);
        builder.emitLoadRegReg(conv.intReturn, at, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        uint32_t blends = 0;
        uint32_t picks  = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg && ops[4].microOp == MicroOp::VecBlendVB)
                ++blends;
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == MicroOpBits::B256 && ops[4].microOp == shape.expected)
                ++picks;
        }
        const uint32_t expected = shape.expected == MicroOp::Move ? 0 : 1;
        if (blends != expected || picks != expected)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// Bytes and words extended to 32 bits, computed on there and stored back run on lanes of twice
// their width while an interval shows the lanes hold every value the result depends on. A byte
// computation that leaves a word before a right shift, or that needs the sign bits of a negative
// dword, runs on doublewords, whose packing goes through words.
SWC_TEST_BEGIN(LoopUnroll_ExtendedElementsRunOnWiderLanes)
{
    constexpr MicroReg out   = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    constexpr MicroReg count = MicroReg::virtualIntReg(4);
    constexpr MicroReg index = MicroReg::virtualIntReg(5);
    constexpr MicroReg a     = MicroReg::virtualIntReg(6);
    constexpr MicroReg b     = MicroReg::virtualIntReg(7);

    struct Shape
    {
        MicroOpBits width;
        bool        isSigned;
        MicroOp     operation; // a = a operation b
        uint64_t    factor;    // then a *= factor
        MicroOp     shift;     // then a shifted right by eight
        MicroOp     expected;  // the first packing of the result
    };
    const Shape shapes[] = {
        {MicroOpBits::B8, false, MicroOp::Add, 100, MicroOp::ShiftRight, MicroOp::VecPackUS16},
        {MicroOpBits::B8, false, MicroOp::Subtract, 100, MicroOp::ShiftArithmeticRight, MicroOp::VecPackSS16},
        {MicroOpBits::B8, true, MicroOp::Add, 100, MicroOp::ShiftArithmeticRight, MicroOp::VecPackSS16},
        {MicroOpBits::B16, true, MicroOp::MultiplySigned, 1, MicroOp::ShiftArithmeticRight, MicroOp::VecPackUS32},
        {MicroOpBits::B16, false, MicroOp::MultiplySigned, 1, MicroOp::ShiftRight, MicroOp::VecPackUS32},
        {MicroOpBits::B8, false, MicroOp::Add, 129, MicroOp::ShiftRight, MicroOp::VecPackUS32},
        {MicroOpBits::B8, false, MicroOp::Subtract, 129, MicroOp::ShiftArithmeticRight, MicroOp::VecPackUS32},
        {MicroOpBits::B8, false, MicroOp::Subtract, 1, MicroOp::ShiftRight, MicroOp::VecPackUS32},
        {MicroOpBits::B8, true, MicroOp::Xor, 1, MicroOp::ShiftArithmeticRight, MicroOp::VecPackUS32},
    };

    // The counter starts at zero, and at a small constant as in a loop over the interior of a row.
    for (const uint64_t start : {uint64_t{0}, uint64_t{3}})
        for (const Shape& shape : shapes)
        {
            MicroBuilder             builder(ctx);
            Runtime::BuildCfgBackend config{};
            config.vectorize = true;
            builder.setBackendBuildCfg(config);

            const auto&    conv   = CallConv::get(CallConvKind::Swag);
            const auto     header = builder.createLabel();
            const auto     exit   = builder.createLabel();
            const uint64_t scale  = getNumBytes(shape.width);
            builder.emitLoadRegReg(out, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(left, conv.intArgRegs[1], MicroOpBits::B64);
            builder.emitLoadRegReg(right, conv.intArgRegs[2], MicroOpBits::B64);
            builder.emitLoadRegReg(count, conv.intArgRegs[3], MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(start, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, exit);
            builder.emitLoadRegImm(index, ApInt(start, 64), MicroOpBits::B64);
            builder.placeLabel(header);
            for (const auto& [value, base] : {std::pair{a, left}, std::pair{b, right}})
            {
                const MicroReg address = MicroReg::virtualIntReg(value == a ? 10 : 11);
                builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, scale, 0, MicroOpBits::B64);
                if (shape.isSigned)
                    builder.emitLoadSignedExtendRegMem(value, address, 0, MicroOpBits::B32, shape.width);
                else
                    builder.emitLoadZeroExtendRegMem(value, address, 0, MicroOpBits::B32, shape.width);
            }

            builder.emitOpBinaryRegReg(a, b, shape.operation, MicroOpBits::B32);
            if (shape.factor != 1)
                builder.emitOpBinaryRegImm(a, ApInt(shape.factor, 64), MicroOp::MultiplySigned, MicroOpBits::B32);
            builder.emitOpBinaryRegImm(a, ApInt(8, 64), shape.shift, MicroOpBits::B32);
            builder.emitLoadAmcMemReg(out, index, scale, 0, MicroOpBits::B64, a, shape.width);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(index, count, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
            builder.placeLabel(exit);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

            uint32_t packs = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (!ops || inst.op != MicroInstrOpcode::OpBinaryRegRegReg || ops[3].opBits != MicroOpBits::B256)
                    continue;
                packs += ops[4].microOp == shape.expected;
            }

            if (!packs)
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

// A byte loop `c[i] = a[i] + b[i]` over u8 arrays runs in the native 8-bit width. Its lanes
// are single bytes, so the vector loop uses the packed byte add.
SWC_TEST_BEGIN(LoopUnroll_ByteLanesBecomePackedByteAdd)
{
    constexpr MicroReg out   = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    constexpr MicroReg count = MicroReg::virtualIntReg(4);
    constexpr MicroReg index = MicroReg::virtualIntReg(5);
    constexpr MicroReg a     = MicroReg::virtualIntReg(6);
    constexpr MicroReg b     = MicroReg::virtualIntReg(7);

    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend config{};
    config.vectorize = true;
    builder.setBackendBuildCfg(config);

    const auto& conv   = CallConv::get(CallConvKind::Swag);
    const auto  header = builder.createLabel();
    const auto  exit   = builder.createLabel();
    builder.emitLoadRegReg(out, conv.intArgRegs[0], MicroOpBits::B64);
    builder.emitLoadRegReg(left, conv.intArgRegs[1], MicroOpBits::B64);
    builder.emitLoadRegReg(right, conv.intArgRegs[2], MicroOpBits::B64);
    builder.emitLoadRegReg(count, conv.intArgRegs[3], MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
    builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadAmcRegMem(a, MicroOpBits::B8, left, index, 1, 0, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(b, MicroOpBits::B8, right, index, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(a, b, MicroOp::Add, MicroOpBits::B8);
    builder.emitLoadAmcMemReg(out, index, 1, 0, MicroOpBits::B64, a, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(index, count, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
    builder.placeLabel(exit);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

    uint32_t adds = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (ops && inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == MicroOpBits::B256 && ops[4].microOp == MicroOp::VecAdd8)
            ++adds;
    }

    if (adds == 0)
    {
        builder.printInstructions();
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_NewlineScanVectorizesExactShapeAndKeepsScalarFallback)
{
    const auto build = [](MicroBuilder& builder, const MicroCond boundCond, const MicroCond byteCond,
                          const MicroReg byteBase, const MicroReg byteIndex, const uint64_t byteValue,
                          const uint64_t scale, const bool badIncrementCopy) {
        constexpr MicroReg base    = MicroReg::virtualIntReg(1);
        constexpr MicroReg counter = MicroReg::virtualIntReg(2);
        constexpr MicroReg bound   = MicroReg::virtualIntReg(3);
        constexpr MicroReg temp    = MicroReg::virtualIntReg(4);
        const auto         header  = builder.createLabel();
        const auto         exit    = builder.createLabel();
        builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(bound, ApInt(40, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitCmpRegReg(counter, bound, MicroOpBits::B64);
        builder.emitJumpToLabel(boundCond, MicroOpBits::B32, exit);
        builder.emitCmpRegImm(temp, ApInt(0, 8), MicroOpBits::B8);
        const MicroInstrRef oldCompare     = builder.instructions().lastInstructionRef();
        const auto          indexedCompare = MicroOperands::amcImm(byteBase, byteIndex, MicroOpBits::B8, MicroOpBits::B64, scale, 0, ApInt(byteValue, 8));
        builder.instructions().insertDerivedBefore(builder.operands(), oldCompare, MicroInstrOpcode::CmpAmcImm, indexedCompare);
        builder.instructions().erase(oldCompare);
        builder.emitJumpToLabel(byteCond, MicroOpBits::B32, exit);
        builder.emitLoadAddressRegMem(temp, counter, 1, MicroOpBits::B64);
        builder.emitLoadRegReg(badIncrementCopy ? bound : counter, temp, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitRet();
        return header.get();
    };

    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg counter = MicroReg::virtualIntReg(2);
    for (const auto& [boundCond, byteCond, cmpBase, cmpIndex, byte, scale, badCopy] : {
             std::tuple{MicroCond::AboveOrEqual, MicroCond::Equal, base, counter, uint64_t{'\n'}, uint64_t{1}, false},
             std::tuple{MicroCond::Below, MicroCond::Equal, base, counter, uint64_t{'\n'}, uint64_t{1}, false},
             std::tuple{MicroCond::AboveOrEqual, MicroCond::NotEqual, base, counter, uint64_t{'\n'}, uint64_t{1}, false},
             std::tuple{MicroCond::AboveOrEqual, MicroCond::Equal, counter, counter, uint64_t{'\n'}, uint64_t{1}, false},
             std::tuple{MicroCond::AboveOrEqual, MicroCond::Equal, base, MicroReg::virtualIntReg(5), uint64_t{'\n'}, uint64_t{1}, false},
             std::tuple{MicroCond::AboveOrEqual, MicroCond::Equal, base, counter, uint64_t{','}, uint64_t{1}, false},
             std::tuple{MicroCond::AboveOrEqual, MicroCond::Equal, base, counter, uint64_t{'\n'}, uint64_t{2}, false},
             std::tuple{MicroCond::AboveOrEqual, MicroCond::Equal, base, counter, uint64_t{'\n'}, uint64_t{1}, true}})
    {
        MicroBuilder   builder(ctx);
        const uint64_t originalHeaderId = build(builder, boundCond, byteCond, cmpBase, cmpIndex, byte, scale, badCopy);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        const bool accepted = boundCond == MicroCond::AboveOrEqual && byteCond == MicroCond::Equal &&
                              cmpBase == base && cmpIndex == counter && byte == '\n' && scale == 1 && !badCopy;
        const MicroInstr* vectorCompare = nullptr;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (ops && inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecCmpEq8)
                vectorCompare = &inst;
        }
        const uint32_t indexedCompares = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcImm);
        if ((vectorCompare != nullptr) != accepted ||
            (accepted ? indexedCompares < 1 : indexedCompares != 1))
        {
            return Result::Error;
        }
        if (accepted)
        {
            bool     sawMask = false, sawFirstMatch = false, saw16Guard = false;
            uint32_t jumpsToScalarHeader = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (!ops)
                    continue;
                sawMask |= inst.op == MicroInstrOpcode::VecUnaryRegReg && ops[3].microOp == MicroOp::VecMoveMaskB;
                sawFirstMatch |= inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[3].microOp == MicroOp::BitScanForward;
                saw16Guard |= inst.op == MicroInstrOpcode::LoadRegImm && ops[1].opBits == MicroOpBits::B64 && ops[2].valueU64 == 16;
                if (inst.op == MicroInstrOpcode::JumpCond && ops[0].cpuCond == MicroCond::Unconditional &&
                    ops[2].valueU64 == originalHeaderId)
                    ++jumpsToScalarHeader;
            }
            if (!sawMask || !sawFirstMatch || !saw16Guard || jumpsToScalarHeader < 2)
            {
                return Result::Error;
            }
        }
    }

    // A movemask's least significant set bit is the first matching byte. The
    // scalar fallback covers every span shorter than one complete vector.
    for (const auto& [mask, expected] : {std::pair{uint32_t{1}, uint32_t{0}},
                                         std::pair{uint32_t{1} << 15, uint32_t{15}},
                                         std::pair{(uint32_t{1} << 15) | 1u, uint32_t{0}},
                                         std::pair{(uint32_t{1} << 4) | (uint32_t{1} << 11), uint32_t{4}},
                                         std::pair{uint32_t{0}, uint32_t{16}}})
    {
        const uint32_t actual = mask ? std::countr_zero(mask) : 16;
        if (actual != expected)
        {
            return Result::Error;
        }
    }
    for (uint32_t length = 0; length <= 32; ++length)
    {
        const uint64_t remaining   = length;
        const bool     vectorGuard = remaining >= 16;
        const bool     scalarTail  = remaining < 16;
        if (vectorGuard == scalarTail)
        {
            return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_TripDistanceRespectsCounterDomain)
{
    struct Case
    {
        MicroOpBits bits;
        MicroCond   cond;
        uint64_t    start;
        uint64_t    bound;
        uint64_t    step;
        uint32_t    trips;
    };
    // A zero expected count means the proof must refuse the loop. In particular,
    // wrapping across the signed maximum does not reach a negative bound in
    // ascending signed order, even when unsigned subtraction suggests two trips.
    constexpr Case cases[] = {
        {MicroOpBits::B64, MicroCond::Below, 1'000'000'000, 1'000'000'004, 1, 4},
        {MicroOpBits::B32, MicroCond::Below, UINT32_MAX - 4, UINT32_MAX, 1, 4},
        {MicroOpBits::B64, MicroCond::Below, UINT64_MAX - 6, UINT64_MAX, 2, 3},
        {MicroOpBits::B32, MicroCond::Less, INT32_MAX - 6, INT32_MAX, 2, 3},
        {MicroOpBits::B64, MicroCond::Less, INT64_MAX - 6, INT64_MAX, 2, 3},
        {MicroOpBits::B32, MicroCond::Less, UINT32_MAX - 3, 4, 2, 4},
        {MicroOpBits::B64, MicroCond::Less, UINT64_MAX - 3, 4, 2, 4},
        {MicroOpBits::B64, MicroCond::Less, uint64_t{1} << 63, (uint64_t{1} << 63) + 6, 2, 3},
        {MicroOpBits::B32, MicroCond::Less, INT32_MAX - 1, uint64_t{1} << 31, 1, 0},
        {MicroOpBits::B64, MicroCond::Less, INT64_MAX - 1, uint64_t{1} << 63, 1, 0},
        {MicroOpBits::B32, MicroCond::Below, UINT32_MAX - 1, 0, 1, 0},
        {MicroOpBits::B64, MicroCond::Below, UINT64_MAX - 1, 0, 1, 0},
        {MicroOpBits::B32, MicroCond::Below, UINT32_MAX - 3, UINT32_MAX, 2, 0},
        {MicroOpBits::B64, MicroCond::Below, UINT64_MAX - 3, UINT64_MAX, 2, 0},
        {MicroOpBits::B32, MicroCond::Less, UINT32_MAX - 3, 3, 2, 0},
        {MicroOpBits::B64, MicroCond::Below, 7, 7, 1, 0},
    };
    for (const Case& test : cases)
    {
        const uint32_t width   = getNumBits(test.bits);
        const uint64_t mask    = test.bits == MicroOpBits::B32 ? UINT32_MAX : UINT64_MAX;
        const MicroReg counter = MicroReg::virtualIntReg(1);
        const MicroReg base    = CallConv::get(CallConvKind::Swag).stackPointer;
        MicroBuilder   builder(ctx);
        const auto     header = builder.createLabel();
        builder.emitLoadRegImm(counter, ApInt(test.start, width), test.bits);
        builder.placeLabel(header);
        builder.emitLoadMemReg(base, 0x20, counter, test.bits);
        builder.emitOpBinaryRegImm(counter, ApInt(test.step, width), MicroOp::Add, test.bits);
        builder.emitCmpRegImm(counter, ApInt(test.bound, width), test.bits);
        builder.emitJumpToLabel(test.cond, test.bits, header);
        builder.emitLoadMemReg(base, 0x28, counter, test.bits);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != (test.trips ? 0u : 1u))
            return Result::Error;
        if (!test.trips)
            continue;

        // Check the value seen by every original/cloned store, including a
        // post-loop reader, rather than only counting removed branches.
        std::unordered_map<MicroReg, uint64_t> constants;
        uint32_t                               stores = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegImm)
                constants[ops[0].reg] = ops[2].valueU64;
            if (inst.op != MicroInstrOpcode::LoadMemReg)
                continue;
            const uint64_t expected = stores < test.trips ? (test.start + stores * test.step) & mask : test.bound;
            if (constants.at(ops[1].reg) != expected)
                return Result::Error;
            ++stores;
        }
        if (stores != test.trips + 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_NarrowClearDoesNotProveInitialCounter)
{
    for (const MicroOpBits clearBits : {MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        const auto   counter = MicroReg::virtualIntReg(1);
        const auto   header  = builder.createLabel();
        builder.emitClearReg(counter, clearBits);
        builder.placeLabel(header);
        builder.emitLoadMemReg(CallConv::get(CallConvKind::Swag).stackPointer, 0x20, counter, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != (clearBits == MicroOpBits::B16 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_SixteenTrips_Flattens)
{
    for (const uint64_t bound : {uint64_t{16}, uint64_t{17}})
    {
        constexpr MicroReg  counter = MicroReg::virtualIntReg(1);
        constexpr MicroReg  value   = MicroReg::virtualIntReg(2);
        MicroBuilder        builder(ctx);
        const MicroLabelRef header = builder.createLabel();
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(bound, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        const bool     flattened = bound == 16;
        const uint32_t jumps     = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond);
        if (jumps != (flattened ? 0u : 1u))
            return Result::Error;
        if (flattened && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 16)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_ConstantIndexSumUsesClosedForm)
{
    struct Case
    {
        MicroOpBits counterBits;
        MicroOpBits sumBits;
        uint64_t    start;
        uint64_t    step;
        uint64_t    bound;
        uint64_t    initialSum;
        uint64_t    expectedSum;
        MicroOp     reductionOp = MicroOp::Add;
    };
    constexpr Case cases[] = {
        {MicroOpBits::B64, MicroOpBits::B64, 0, 1, 17, 0, 136},
        {MicroOpBits::B64, MicroOpBits::B64, 2, 3, 17, 7, 47},
        {MicroOpBits::B64, MicroOpBits::B64, 0, 1, 17, UINT64_MAX, 135},
        {MicroOpBits::B64, MicroOpBits::B32, 0, 1, 17, 0, 136},
        {MicroOpBits::B64, MicroOpBits::B32, 2, 3, 17, 7, 47},
        {MicroOpBits::B64, MicroOpBits::B32, 0, 1, 17, UINT32_MAX, 135},
        {MicroOpBits::B32, MicroOpBits::B32, 0, 1, 17, 0, 136},
        {MicroOpBits::B64, MicroOpBits::B64, 0, 1, 17, 0, UINT64_MAX - 135, MicroOp::Subtract},
        {MicroOpBits::B64, MicroOpBits::B32, 0, 1, 17, 0, UINT32_MAX - 135, MicroOp::Subtract},
        {MicroOpBits::B64, MicroOpBits::B32, 2, 3, 17, 100, 60, MicroOp::Subtract},
    };
    for (const Case& test : cases)
    {
        constexpr MicroReg counter     = MicroReg::virtualIntReg(1);
        constexpr MicroReg accumulator = MicroReg::virtualIntReg(2);
        MicroBuilder       builder(ctx);
        const auto         header       = builder.createLabel();
        const uint32_t     counterWidth = test.counterBits == MicroOpBits::B32 ? 32 : 64;
        const uint32_t     sumWidth     = test.sumBits == MicroOpBits::B32 ? 32 : 64;
        builder.emitLoadRegImm(accumulator, ApInt(test.initialSum, sumWidth), test.sumBits);
        builder.emitLoadRegImm(counter, ApInt(test.start, counterWidth), test.counterBits);
        builder.placeLabel(header);
        builder.emitOpBinaryRegReg(accumulator, counter, test.reductionOp, test.sumBits);
        builder.emitOpBinaryRegImm(counter, ApInt(test.step, counterWidth), MicroOp::Add, test.counterBits);
        builder.emitCmpRegImm(counter, ApInt(test.bound, counterWidth), test.counterBits);
        builder.emitJumpToLabel(MicroCond::Below, test.counterBits, header);
        builder.emitLoadMemReg(CallConv::get(CallConvKind::Swag).stackPointer, 0x20, accumulator, test.sumBits);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0 ||
            Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 0 ||
            Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Subtract) != 0)
            return Result::Error;
        bool foundResult = false;
        bool foundExit   = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegImm)
                continue;
            const auto* ops = inst.ops(builder.operands());
            foundResult     = foundResult || (ops[0].reg == accumulator && ops[2].valueU64 == test.expectedSum);
            foundExit       = foundExit || (ops[0].reg == counter && ops[2].valueU64 == test.bound);
        }
        if (!foundResult || !foundExit)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_ConstantIndexSumRejectsDynamicInputAndLiveFlags)
{
    for (const bool liveFlags : {false, true})
    {
        constexpr MicroReg counter     = MicroReg::virtualIntReg(1);
        constexpr MicroReg accumulator = MicroReg::virtualIntReg(2);
        constexpr MicroReg input       = MicroReg::virtualIntReg(3);
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        const auto         done   = builder.createLabel();
        builder.emitLoadRegReg(input, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegImm(accumulator, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitOpBinaryRegReg(accumulator, liveFlags ? counter : input, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(17, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
        if (liveFlags)
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, done);
        builder.placeLabel(done);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != (liveFlags ? 2u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_IndexedXorReduction_VectorizesFullGroupsAndKeepsScalarTail)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg counter = MicroReg::virtualIntReg(2);
    constexpr MicroReg loaded  = MicroReg::virtualIntReg(3);
    constexpr MicroReg value   = MicroReg::virtualIntReg(4);
    constexpr MicroReg accum   = MicroReg::virtualIntReg(5);
    for (const auto& [bound, escapedValue] : {std::pair<uint64_t, bool>{64, false}, {128, false}, {66, false}, {129, false}, {130, false}, {131, false}, {64, true}})
    {
        MicroBuilder builder(ctx);
        const auto   header = builder.createLabel();
        builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(accum, ApInt(17, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(loaded, MicroOpBits::B32, base, counter, 4, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(value, loaded, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(value, counter, MicroOp::Add, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(accum, value, MicroOp::Xor, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(bound, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        if (escapedValue)
            builder.emitLoadMemReg(CallConv::get(CallConvKind::Swag).stackPointer, 0x20, value, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        const bool     vectorized  = bound >= 64 && !escapedValue;
        const uint64_t vectorWidth = bound >= 128 ? 8 : 4;
        const bool     hasTail     = bound % vectorWidth != 0;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != (vectorized ? (vectorWidth == 8 ? 2u : 1u) : 0u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != (vectorized && !hasTail ? 0u : 1u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != (vectorized && hasTail ? 3u : 1u))
            return Result::Error;
        bool sawVectorStep = false;
        bool sawScalarStep = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const auto* ops = inst.ops(builder.operands());
            if (ops[0].reg != counter)
                continue;
            sawVectorStep |= vectorized && ops[3].valueU64 == vectorWidth;
            sawScalarStep |= ops[3].valueU64 == 1;
        }
        if (sawVectorStep != vectorized || sawScalarStep != (!vectorized || hasTail))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Four constant-table reads can repay a larger branched body: each copy gets
// a fixed table index, while an equally large dynamic body keeps its loop.
SWC_TEST_BEGIN(LoopUnroll_LargeBranchedConstantTable_Flattens)
{
    std::array<std::byte, 4> source{};
    std::array               dims{source.size()};
    const TypeRef            arrayType = ctx.typeMgr().addType(TypeInfo::makeArray(std::span<uint64_t>{dims}, ctx.typeMgr().typeU8()));
    const ConstantRef        cstRef    = ctx.cstMgr().addConstant(ctx, ConstantValue::makeArrayBorrowed(ctx, arrayType, std::span{source.data(), source.size()}));
    const ConstantValue&     constant  = ctx.cstMgr().get(cstRef);
    const uint64_t           address   = reinterpret_cast<uint64_t>(constant.getArray().data());

    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg base    = MicroReg::virtualIntReg(2);
    constexpr MicroReg value   = MicroReg::virtualIntReg(3);
    constexpr MicroReg work    = MicroReg::virtualIntReg(4);
    for (const bool constantTable : {true, false})
    {
        MicroBuilder builder(ctx);
        const auto   header = builder.createLabel();
        const auto   skip   = builder.createLabel();
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        if (constantTable)
            builder.emitLoadRegPtrReloc(base, address, cstRef);
        else
            builder.emitLoadRegImm(base, ApInt(1, 64), MicroOpBits::B64);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B8, base, counter, 1, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(value, ApInt(0, 8), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B8, skip);
        for (uint32_t i = 0; i < 100; ++i)
            builder.emitLoadRegReg(work, base, MicroOpBits::B64);
        builder.placeLabel(skip);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        const uint32_t expectedJumps = constantTable ? 4 : 2;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != expectedJumps ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != (constantTable ? 4u : 1u) ||
            builder.codeRelocations().size() != (constantTable ? 4u : 0u))
            return Result::Error;
        if (constantTable)
        {
            // Each copy must branch to its own following label, even when
            // the remapping table keeps its nodes between copies.
            FlatKey64Set targets;
            uint32_t     matchedTargets = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::JumpCond && !targets.insert(ops[2].valueU64))
                    return Result::Error;
                if (inst.op == MicroInstrOpcode::Label && targets.contains(ops[0].valueU64))
                    ++matchedTargets;
            }
            if (matchedTargets != expectedJumps)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_SeventeenConstantTableTrips_FlattenWithinSizeBudget)
{
    std::array<std::byte, 17> source{};
    std::array                dims{source.size()};
    const TypeRef             arrayType = ctx.typeMgr().addType(TypeInfo::makeArray(std::span<uint64_t>{dims}, ctx.typeMgr().typeU8()));
    const ConstantRef         cstRef    = ctx.cstMgr().addConstant(ctx, ConstantValue::makeArrayBorrowed(ctx, arrayType, std::span{source.data(), source.size()}));
    const ConstantValue&      constant  = ctx.cstMgr().get(cstRef);
    const uint64_t            address   = reinterpret_cast<uint64_t>(constant.getArray().data());

    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg base    = MicroReg::virtualIntReg(2);
    constexpr MicroReg value   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    const auto         header = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadRegPtrReloc(base, address, cstRef);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B8, base, counter, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(counter, ApInt(17, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 17 ||
        builder.codeRelocations().size() != 17)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_DynamicIndexedRead_GroupsFourAndKeepsTail)
{
    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg bound   = MicroReg::virtualIntReg(2);
    constexpr MicroReg base    = MicroReg::virtualIntReg(3);
    constexpr MicroReg value   = MicroReg::virtualIntReg(4);
    constexpr MicroReg sum     = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);
    const auto         header = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B8, base, counter, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(sum, value, MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(counter, bound, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    std::array<uint32_t, 4> displacements{};
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadAmcRegMem)
            continue;
        const auto* ops = inst.ops(builder.operands());
        if (ops[6].valueU64 >= displacements.size())
            return Result::Error;
        ++displacements[ops[6].valueU64];
    }
    if (displacements != std::array<uint32_t, 4>{2, 1, 1, 1} ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_DynamicIndexedCopy_GroupsFourAndKeepsTail)
{
    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg bound   = MicroReg::virtualIntReg(2);
    constexpr MicroReg base    = MicroReg::virtualIntReg(3);
    constexpr MicroReg value   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);
    const auto         header = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B64, base, counter, 8, 0, MicroOpBits::B64);
    builder.emitLoadAmcMemReg(base, counter, 8, 0, MicroOpBits::B64, value, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(counter, bound, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    std::array<uint32_t, 4> readDisplacements{};
    std::array<uint32_t, 4> writeDisplacements{};
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadAmcRegMem)
        {
            if (ops[6].valueU64 % 8 != 0 || ops[6].valueU64 / 8 >= readDisplacements.size())
                return Result::Error;
            ++readDisplacements[ops[6].valueU64 / 8];
        }
        else if (inst.op == MicroInstrOpcode::LoadAmcMemReg)
        {
            if (ops[6].valueU64 % 8 != 0 || ops[6].valueU64 / 8 >= writeDisplacements.size())
                return Result::Error;
            ++writeDisplacements[ops[6].valueU64 / 8];
        }
    }
    if (readDisplacements != std::array<uint32_t, 4>{2, 1, 1, 1} ||
        writeDisplacements != std::array<uint32_t, 4>{2, 1, 1, 1} ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_DynamicIndexedRead_RejectsOtherCounterUses)
{
    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg bound   = MicroReg::virtualIntReg(2);
    constexpr MicroReg base    = MicroReg::virtualIntReg(3);
    constexpr MicroReg value   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);
    const auto         header = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B8, base, counter, 1, 0, MicroOpBits::B64);
    builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(counter, bound, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_DynamicIndexedRead_RejectsChangingBase)
{
    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg bound   = MicroReg::virtualIntReg(2);
    constexpr MicroReg base    = MicroReg::virtualIntReg(3);
    constexpr MicroReg value   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);
    const auto         header = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B8, base, counter, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(base, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(counter, bound, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_MultipleLoops_RebuildsIncomingJumpRanges)
{
    MicroBuilder builder(ctx);
    emitCountedLoop(builder, builder.createLabel());
    emitCountedLoop(builder, builder.createLabel());
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 6)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A table dispatch elsewhere in the function leaves a counted loop free to unroll. A
// table that names the header, or a dispatch inside the loop, keeps the loop.
//   0 - dispatch before the loop, to the loop's preheader: unrolled.
//   1 - dispatch after the loop, to a label behind it: unrolled.
//   2 - dispatch after the loop, also naming the header: kept.
//   3 - dispatch inside the body, to the latch: kept.
SWC_TEST_BEGIN(LoopUnroll_TableDispatch_UnrollsOnlyLoopsTheTableCannotEnter)
{
    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg value   = MicroReg::virtualIntReg(2);
    constexpr MicroReg table   = MicroReg::virtualIntReg(3);
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        const auto   header     = builder.createLabel();
        const auto   latch      = builder.createLabel();
        const auto   tableLabel = builder.createLabel();
        const auto   other      = builder.createLabel();
        const auto   emitTable  = [&](const MicroLabelRef first, const MicroLabelRef second) {
            const MicroLabelRef targets[] = {first, second};
            builder.emitLoadLabelAddress(table, tableLabel);
            builder.emitJumpReg(table, targets);
            builder.placeLabel(tableLabel);
            builder.emitJumpTableData(targets);
        };

        if (variant == 0)
        {
            emitTable(other, other);
            builder.placeLabel(other);
        }
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadMemReg(CallConv::get(CallConvKind::Swag).stackPointer, 0x20, counter, MicroOpBits::B64);
        if (variant == 3)
            emitTable(latch, latch);
        builder.placeLabel(latch);
        builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B64, header);
        if (variant == 1 || variant == 2)
        {
            emitTable(other, variant == 2 ? header : other);
            builder.placeLabel(other);
        }
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        const bool     unrolled = variant <= 1;
        const uint32_t branches = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond);
        const uint32_t stores   = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg);
        if (branches != (unrolled ? 0u : 1u) || stores != (unrolled ? 3u : 1u))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpTableData) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// One trip copies nothing: the latch goes and the body stays where it is.
SWC_TEST_BEGIN(LoopUnroll_SingleTrip_LosesItsLatch)
{
    constexpr MicroReg  counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg  value   = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef header = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(2, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An inner loop that starts one past the outer counter gets a constant trip
// count in every copy of the outer body, so the outer loop unrolls although
// its body branches. It stays a nest when the inner start is unrelated to the
// outer counter, and when the flattened nest would be too large.
SWC_TEST_BEGIN(LoopUnroll_TriangularNest_UnrollsOuterLoop)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        constexpr MicroReg  outer = MicroReg::virtualIntReg(1);
        constexpr MicroReg  start = MicroReg::virtualIntReg(2);
        constexpr MicroReg  inner = MicroReg::virtualIntReg(3);
        constexpr MicroReg  sum   = MicroReg::virtualIntReg(4);
        constexpr MicroReg  other = MicroReg::virtualIntReg(5);
        const uint64_t      bound = mode == 2 ? 16 : 4;
        MicroBuilder        builder(ctx);
        const MicroLabelRef outerHeader = builder.createLabel();
        const MicroLabelRef innerHeader = builder.createLabel();
        const MicroLabelRef innerExit   = builder.createLabel();
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(outer, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(outerHeader);
        builder.emitLoadAddressRegMem(start, mode == 1 ? other : outer, 1, MicroOpBits::B64);
        builder.emitLoadRegReg(inner, start, MicroOpBits::B64);
        builder.emitCmpRegImm(start, ApInt(bound, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, innerExit);
        builder.placeLabel(innerHeader);
        for (uint32_t i = 0; i < 24; ++i)
            builder.emitOpBinaryRegReg(sum, inner, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(inner, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(inner, ApInt(bound, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, innerHeader);
        builder.placeLabel(innerExit);
        builder.emitOpBinaryRegImm(outer, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(outer, ApInt(bound, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, outerHeader);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        // Every copy keeps its guard and its inner latch until the constants fold.
        const bool     unrolled = mode == 0;
        const uint32_t jumps    = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond);
        const uint32_t bodies   = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg);
        if (jumps != (unrolled ? 8u : 3u) || bodies != (unrolled ? 96u : 24u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_OutsideReadsAndCarriedValuesKeepTheirNames)
{
    for (const bool hasPrivateTemporary : {false, true})
    {
        const MicroReg     sp      = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg counter = MicroReg::virtualIntReg(1);
        constexpr MicroReg before  = MicroReg::virtualIntReg(2);
        constexpr MicroReg after   = MicroReg::virtualIntReg(3);
        constexpr MicroReg carried = MicroReg::virtualIntReg(4);
        constexpr MicroReg local   = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        builder.emitLoadRegImm(MicroReg::virtualIntReg(1000), ApInt(7, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(before, ApInt(9, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x20, before, MicroOpBits::B64);
        builder.emitLoadRegImm(carried, ApInt(7, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadRegReg(before, counter, MicroOpBits::B64);
        builder.emitLoadRegReg(after, counter, MicroOpBits::B64);
        if (hasPrivateTemporary)
            builder.emitLoadRegReg(local, counter, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(carried, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x40, before, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x48, after, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x50, carried, MicroOpBits::B64);
        if (hasPrivateTemporary)
            builder.emitLoadMemReg(sp, 0x58, local, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
        builder.emitLoadMemReg(sp, 0x70, after, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
            return Result::Error;
        std::array<uint32_t, 4> copies{};
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadMemReg)
                continue;
            const auto*    ops    = inst.ops(builder.operands());
            const uint64_t offset = ops[3].valueU64;
            if (offset < 0x40 || offset > 0x58)
                continue;
            const auto slot     = static_cast<uint32_t>((offset - 0x40) / 8);
            uint32_t   expected = slot + 2;
            if (slot == 3 && copies[slot] != 0)
                expected = 1002 + copies[slot];
            if (ops[1].reg != MicroReg::virtualIntReg(expected))
                return Result::Error;
            ++copies[slot];
        }
        if (copies[0] != 3 || copies[1] != 3 || copies[2] != 3 || copies[3] != (hasPrivateTemporary ? 3u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_FreshRegisterFilesRespectRenamingEligibility)
{
    // Integer-only temporaries, then a renamable and a preserved float temporary.
    for (uint32_t floatMode = 0; floatMode < 3; ++floatMode)
    {
        const MicroReg     sp        = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg counter   = MicroReg::virtualIntReg(1);
        constexpr MicroReg integer   = MicroReg::virtualIntReg(2);
        constexpr MicroReg packed    = MicroReg::virtualFloatReg(2);
        constexpr MicroReg highFloat = MicroReg::virtualFloatReg(900);
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        builder.emitLoadRegImm(MicroReg::virtualIntReg(1000), ApInt(7, 64), MicroOpBits::B64);
        builder.emitClearReg(highFloat, MicroOpBits::B128);
        if (floatMode == 2)
            builder.preserveVirtualCopy(packed);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadRegReg(integer, counter, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x40, integer, MicroOpBits::B64);
        if (floatMode != 0)
        {
            builder.emitLoadRegReg(packed, highFloat, MicroOpBits::B128);
            builder.emitStoreVecMemReg(sp, 0x60, packed, MicroOpBits::B128);
        }
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0)
            return Result::Error;
        uint32_t integerCopies = 0;
        uint32_t floatCopies   = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegReg)
                continue;
            const auto* ops = inst.ops(builder.operands());
            if (ops[0].reg.isVirtualFloat())
            {
                const uint32_t expected = floatCopies == 0 || floatMode == 2 ? 2 : 900 + floatCopies;
                if (ops[0].reg.index() != expected || ops[1].reg != highFloat)
                    return Result::Error;
                ++floatCopies;
            }
            else
            {
                const uint32_t expectedDst = integerCopies == 0 ? 2 : 1002 + integerCopies;
                const uint32_t expectedSrc = integerCopies == 0 ? 1 : 1000 + integerCopies;
                if (ops[0].reg.index() != expectedDst || ops[1].reg.index() != expectedSrc)
                    return Result::Error;
                ++integerCopies;
            }
        }
        if (integerCopies != 3 || floatCopies != (floatMode == 0 ? 0u : 3u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_MultipleIncomingJumps_PreservesLoop)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef header = builder.createLabel();
    builder.emitCmpRegImm(MicroReg::virtualIntReg(3), ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, header);
    emitCountedLoop(builder, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_ExternalJumpToBody_PreservesLoop)
{
    constexpr MicroReg  counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg  value   = MicroReg::virtualIntReg(2);
    MicroBuilder        builder(ctx);
    const MicroLabelRef header = builder.createLabel();
    const MicroLabelRef inner  = builder.createLabel();
    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, inner);
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
    builder.placeLabel(inner);
    builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopUnroll_RejectedCandidateKeepsRelocationsForFollowingLoop)
{
    constexpr MicroReg counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg value   = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);
    const auto         rejectedHeader = builder.createLabel();
    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, rejectedHeader);
    emitCountedLoop(builder, rejectedHeader);
    const auto rejectedLatch = builder.instructions().lastInstructionRef();

    const auto header = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadRegMem(value, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
    const auto loadRef = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
    const auto unrolledLatch = builder.instructions().lastInstructionRef();
    builder.emitRet();

    // A real RIP-relative global load exercises the shared index after the
    // first backward candidate was rejected for its extra incoming jump.
    MicroRelocation expected;
    expected.kind           = MicroRelocation::Kind::GlobalInitAddress;
    expected.form           = MicroRelocation::Form::Relative32;
    expected.instructionRef = loadRef;
    expected.targetAddress  = 0x1000;
    builder.addRelocation(expected);

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));
    if (!builder.instructions().ptr(rejectedLatch) || builder.instructions().ptr(unrolledLatch) ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 2 || builder.codeRelocations().size() != 3)
        return Result::Error;
    size_t relocationIndex = 0;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op != MicroInstrOpcode::LoadRegMem)
            continue;
        if (relocationIndex >= builder.codeRelocations().size())
            return Result::Error;
        const auto& relocation = builder.codeRelocations()[relocationIndex++];
        if (relocation.instructionRef != it.current || !relocation.hasSameTarget(expected) || relocation.form != expected.form ||
            it->ops(builder.operands())[1].reg != MicroReg::instructionPointer())
            return Result::Error;
    }
    return relocationIndex == 3 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A walk counts the remaining trips down next to its index. The index alone decides once nothing
// else reads the remainder; a body or an exit that reads it, or an index that does not start at
// zero, keeps the two.
SWC_TEST_BEGIN(LoopUnroll_RemainingCountGivesWayToTheIndex)
{
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        constexpr MicroReg  remaining = MicroReg::virtualIntReg(1);
        constexpr MicroReg  index     = MicroReg::virtualIntReg(2);
        constexpr MicroReg  value     = MicroReg::virtualIntReg(3);
        constexpr MicroReg  base      = MicroReg::virtualIntReg(4);
        MicroBuilder        builder(ctx);
        const MicroLabelRef header = builder.createLabel();
        const MicroLabelRef exit   = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(remaining, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(variant == 3 ? 1 : 0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitCmpRegImm(remaining, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
        if (variant == 1)
            builder.emitOpBinaryRegReg(value, remaining, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 0, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(remaining, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        if (variant == 2)
            builder.emitLoadMemReg(base, 8, remaining, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        const uint32_t compares = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg);
        const uint32_t steps    = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm);
        if (compares != (variant == 0 ? 1u : 0u) || steps != (variant == 0 ? 1u : 2u))
            return Result::Error;
    }
}
SWC_TEST_END()

// `for &x in slice` over a constant length counts down and tests at the top. Variants:
//   0 - five trips over a stepped pointer: flattened, the copies address the
//       pointer the loop started from through their own address operations.
//   1 - the body reads the counter: kept.
//   2 - another jump leaves for the exit label: kept.
//   3 - no trip: kept.
//   4 - seventeen trips: kept.
SWC_TEST_BEGIN(LoopUnroll_ConstantCountdown_FlattensWithItsPointerSteps)
{
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        constexpr MicroReg  counter = MicroReg::virtualIntReg(1);
        constexpr MicroReg  pointer = MicroReg::virtualIntReg(2);
        constexpr MicroReg  value   = MicroReg::virtualIntReg(3);
        constexpr MicroReg  base    = MicroReg::virtualIntReg(4);
        const uint64_t      trips   = variant == 3 ? 0 : variant == 4 ? 17
                                                                      : 5;
        MicroBuilder        builder(ctx);
        const MicroLabelRef header = builder.createLabel();
        const MicroLabelRef exit   = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        if (variant == 2)
        {
            builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        }
        builder.emitLoadRegImm(counter, ApInt(trips, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(pointer, base, MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitCmpRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        if (variant == 1)
            builder.emitLoadRegReg(value, counter, MicroOpBits::B64);
        else
            builder.emitLoadRegMem(value, pointer, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(pointer, 0, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(pointer, ApInt(0x38, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        const bool     flattened = variant == 0;
        const uint32_t jumps     = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond);
        if (jumps != (flattened ? 0u : variant == 2 ? 3u
                                                    : 2u))
            return Result::Error;
        if (!flattened)
            continue;

        // One store per trip; the first copy steps the pointer in place, the others
        // each take an address one element further.
        uint32_t steps = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == pointer)
                ++steps;
            if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[3].valueU64 != 0x38)
                return Result::Error;
        }
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 5 || steps != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 4)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop tested at the top whose counter starts at a constant below its bound
// runs at least once, so it is rotated into the counted form and flattened. A
// counter from a register, an uneven distance, or a body that reads the stepped
// copy keeps the loop. A start at the bound never enters the body: the top test
// becomes an unconditional exit, and the body is left unreachable. A negative
// start under a signed test is below the bound, so it keeps its test.
SWC_TEST_BEGIN(LoopUnroll_ConstantCountUp_FlattensTopTestedLoop)
{
    for (uint32_t variant = 0; variant < 7; ++variant)
    {
        constexpr MicroReg  counter   = MicroReg::virtualIntReg(1);
        constexpr MicroReg  temporary = MicroReg::virtualIntReg(2);
        constexpr MicroReg  sum       = MicroReg::virtualIntReg(3);
        constexpr MicroReg  other     = MicroReg::virtualIntReg(4);
        const bool          stepCopy  = variant == 1 || variant == 2;
        const uint64_t      start     = variant == 4 ? 5 : variant == 6 ? ~0ull
                                                                        : 1;
        const uint64_t      step      = variant == 5 ? 3 : 1;
        MicroBuilder        builder(ctx);
        const MicroLabelRef header = builder.createLabel();
        const MicroLabelRef exit   = builder.createLabel();
        builder.emitLoadRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        if (variant == 3)
            builder.emitLoadRegReg(counter, MicroReg::intReg(1), MicroOpBits::B64);
        else
            builder.emitLoadRegImm(counter, ApInt(start, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitCmpRegImm(counter, ApInt(5, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(variant == 6 ? MicroCond::GreaterOrEqual : MicroCond::AboveOrEqual, MicroOpBits::B32, exit);
        builder.emitOpBinaryRegReg(sum, variant == 2 ? temporary : other, MicroOp::Add, MicroOpBits::B64);
        if (stepCopy)
        {
            builder.emitLoadAddressRegMem(temporary, counter, step, MicroOpBits::B64);
            builder.emitLoadRegReg(counter, temporary, MicroOpBits::B64);
        }
        else
            builder.emitOpBinaryRegImm(counter, ApInt(step, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, header);
        builder.placeLabel(exit);
        builder.emitLoadRegReg(MicroReg::intReg(0), stepCopy ? temporary : sum, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        const bool     flattened = variant <= 1;
        const uint32_t jumps     = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond);
        const uint32_t bodies    = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg);
        if (jumps != (flattened ? 0u : 2u) || bodies != (flattened ? 4u : 1u))
            return Result::Error;
        if (!flattened)
        {
            const MicroInstr* test = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::JumpCond);
            if ((test->ops(builder.operands())[0].cpuCond == MicroCond::Unconditional) != (variant == 4))
                return Result::Error;
        }
        if (variant != 1)
            continue;

        // The stepped copy still holds the final counter on the way out.
        bool copied = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == temporary && ops[1].reg == counter)
                copied = true;
        }
        if (!copied)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `for i in N { for var j = i + 1; j < N; j += 1 {...} }`: the inner loop is
// tested at the top, so the last copy of the outer body runs no trip. The nest
// flattens whole: every copy keeps exactly the trips of its start.
SWC_TEST_BEGIN(LoopUnroll_TopTestedTriangularNest_CopiesOuterLoop)
{
    constexpr MicroReg  outer = MicroReg::virtualIntReg(1);
    constexpr MicroReg  start = MicroReg::virtualIntReg(2);
    constexpr MicroReg  inner = MicroReg::virtualIntReg(3);
    constexpr MicroReg  sum   = MicroReg::virtualIntReg(4);
    MicroBuilder        builder(ctx);
    const MicroLabelRef outerHeader = builder.createLabel();
    const MicroLabelRef innerHeader = builder.createLabel();
    const MicroLabelRef innerExit   = builder.createLabel();
    builder.emitLoadRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(outer, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(outerHeader);
    builder.emitLoadAddressRegMem(start, outer, 1, MicroOpBits::B64);
    builder.emitLoadRegReg(inner, start, MicroOpBits::B64);
    builder.placeLabel(innerHeader);
    builder.emitCmpRegImm(inner, ApInt(4, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, innerExit);
    for (uint32_t i = 0; i < 24; ++i)
        builder.emitOpBinaryRegReg(sum, inner, MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(inner, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, innerHeader);
    builder.placeLabel(innerExit);
    builder.emitOpBinaryRegImm(outer, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(outer, ApInt(4, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, outerHeader);
    builder.emitLoadRegReg(MicroReg::intReg(0), sum, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

    // Four copies of the outer body, each with its own top-tested inner loop:
    // copied whole, the outer body is over the branched budget; flattened, it
    // is not.
    const uint32_t bodies = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg);
    const uint32_t jumps  = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond);
    if (bodies != 96 || jumps != 8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The same nest written with both loops tested at the top. The outer step is an
// in-place add, or the copy of the next counter the body computed for the inner
// start. The outer loop is copied only when the whole nest then flattens: an
// inner loop that stops at a register keeps it, and so does a next counter that
// is written again before the latch or computed under a condition.
SWC_TEST_BEGIN(LoopUnroll_TopTestedNest_CopiesTopTestedOuterLoop)
{
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        constexpr MicroReg  outer = MicroReg::virtualIntReg(1);
        constexpr MicroReg  next  = MicroReg::virtualIntReg(2);
        constexpr MicroReg  inner = MicroReg::virtualIntReg(3);
        constexpr MicroReg  sum   = MicroReg::virtualIntReg(4);
        constexpr MicroReg  limit = MicroReg::virtualIntReg(5);
        MicroBuilder        builder(ctx);
        const MicroLabelRef outerHeader = builder.createLabel();
        const MicroLabelRef innerHeader = builder.createLabel();
        const MicroLabelRef innerExit   = builder.createLabel();
        const MicroLabelRef outerExit   = builder.createLabel();
        const MicroLabelRef skip        = builder.createLabel();
        builder.emitLoadRegReg(limit, MicroReg::intReg(1), MicroOpBits::B32);
        builder.emitLoadRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(outer, ApInt(0, 32), MicroOpBits::B32);
        builder.placeLabel(outerHeader);
        builder.emitCmpRegImm(outer, ApInt(4, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, outerExit);
        if (variant == 4)
        {
            builder.emitCmpRegImm(outer, ApInt(2, 32), MicroOpBits::B32);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
        }
        builder.emitLoadAddressRegMem(next, outer, 1, MicroOpBits::B32);
        if (variant == 4)
            builder.placeLabel(skip);
        builder.emitLoadRegReg(inner, next, MicroOpBits::B32);
        builder.placeLabel(innerHeader);
        if (variant == 2)
            builder.emitCmpRegReg(inner, limit, MicroOpBits::B32);
        else
            builder.emitCmpRegImm(inner, ApInt(4, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, innerExit);
        for (uint32_t i = 0; i < 24; ++i)
            builder.emitOpBinaryRegReg(sum, inner, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(inner, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, innerHeader);
        builder.placeLabel(innerExit);
        if (variant == 3)
            builder.emitOpBinaryRegImm(next, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
        if (variant == 0)
            builder.emitOpBinaryRegImm(outer, ApInt(1, 32), MicroOp::Add, MicroOpBits::B32);
        else
            builder.emitLoadRegReg(outer, next, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, outerHeader);
        builder.placeLabel(outerExit);
        builder.emitLoadRegReg(MicroReg::intReg(0), sum, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopUnrollPass>(builder));

        const uint32_t bodies = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg);
        if (bodies != (variant <= 1 ? 96u : 24u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

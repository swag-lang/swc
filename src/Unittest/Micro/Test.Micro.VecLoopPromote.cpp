#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.VecLoopPromote.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runVecLoopPromotePass(MicroBuilder& builder)
    {
        // The pass shares the vectorizer's build-configuration gate.
        Runtime::BuildCfgBackend backendCfg{};
        backendCfg.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        backendCfg.vectorize  = true;
        builder.setBackendBuildCfg(backendCfg);

        MicroVecLoopPromotePass pass;
        MicroPassManager        passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        return builder.runPasses(passManager, nullptr, passContext);
    }

    uint32_t lastPosition(const MicroBuilder& builder, const MicroInstrOpcode opcode)
    {
        uint32_t position = 0;
        uint32_t found    = std::numeric_limits<uint32_t>::max();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == opcode)
                found = position;
            ++position;
        }

        return found;
    }
}

// The canonical post-SLP loop: one packed load of a frame chunk at the top of
// the body, one packed store at the bottom. The load must move before the loop
// label, the store after the back-jump, and both body accesses must become
// 128-bit register copies of the promoted register.
SWC_TEST_BEGIN(VecLoopPromote_LoadStorePair_HoistsAndSinks)
{
    const MicroReg     sp   = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vCnt = MicroReg::virtualIntReg(1);
    constexpr MicroReg vVec = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    // A frame adjustment outside the loop must not prevent promotion.
    builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegImm(vCnt, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadVecRegMem(vVec, sp, 0x40, MicroOpBits::B128);
    builder.emitOpBinaryRegReg(vVec, vVec, MicroOp::VecXor, MicroOpBits::B128);
    builder.emitStoreVecMemReg(sp, 0x40, vVec, MicroOpBits::B128);
    builder.emitOpBinaryRegImm(vCnt, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(vCnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runVecLoopPromotePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 2)
        return Result::Error;

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadVecRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    const uint32_t posStore = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::StoreVecMemReg);
    const uint32_t posRet   = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Ret);
    if (posLoad > posLabel)
        return Result::Error;
    if (posStore + 1 != posRet)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(VecLoopPromote_BackwardJumpWithoutCycleLeavesPackedAccesses)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);
    const auto         body = builder.createLabel();
    const auto         exit = builder.createLabel();
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, body);
    builder.placeLabel(exit);
    builder.emitRet();
    builder.placeLabel(body);
    builder.emitLoadVecRegMem(packed, sp, 0x40, MicroOpBits::B128);
    const auto load = builder.instructions().lastInstructionRef();
    builder.emitStoreVecMemReg(sp, 0x40, packed, MicroOpBits::B128);
    const auto store = builder.instructions().lastInstructionRef();
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, exit);
    // Execution jumps forward into the body, then backward to a return. The
    // conservative flag sees a backward edge, although no node repeats.
    if (!builder.controlFlowGraph().hasLoop())
        return Result::Error;
    const uint32_t count = builder.instructions().count();

    SWC_RESULT(runVecLoopPromotePass(builder));
    if (builder.instructions().count() != count ||
        builder.instructions().ptr(load)->op != MicroInstrOpcode::LoadVecRegMem ||
        builder.instructions().ptr(store)->op != MicroInstrOpcode::StoreVecMemReg)
        return Result::Error;
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadVecRegMem) != 4 ||
        Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::StoreVecMemReg) != 5)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(VecLoopPromote_StackAndOneParameterAreTheRootLimit)
{
    for (const bool secondParameter : {false, true})
    {
        const MicroReg     sp      = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg counter = MicroReg::virtualIntReg(1);
        constexpr MicroReg first   = MicroReg::virtualIntReg(2);
        constexpr MicroReg second  = MicroReg::virtualIntReg(3);
        constexpr MicroReg scalar  = MicroReg::virtualIntReg(4);
        constexpr MicroReg packed  = MicroReg::virtualFloatReg(1);
        MicroBuilder       builder(ctx);
        const auto         header = builder.createLabel();
        builder.emitLoadRegReg(first, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(second, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadVecRegMem(packed, sp, 0x40, MicroOpBits::B128);
        const auto bodyLoad = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(scalar, first, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(scalar, first, 4, MicroOpBits::B32);
        if (secondParameter)
            builder.emitLoadRegMem(scalar, second, 0, MicroOpBits::B32);
        builder.emitStoreVecMemReg(sp, 0x40, packed, MicroOpBits::B128);
        const auto bodyStore = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
        builder.emitRet();

        SWC_RESULT(runVecLoopPromotePass(builder));
        const auto expectedLoad  = secondParameter ? MicroInstrOpcode::LoadVecRegMem : MicroInstrOpcode::LoadRegReg;
        const auto expectedStore = secondParameter ? MicroInstrOpcode::StoreVecMemReg : MicroInstrOpcode::LoadRegReg;
        if (builder.instructions().ptr(bodyLoad)->op != expectedLoad || builder.instructions().ptr(bodyStore)->op != expectedStore)
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 1)
            return Result::Error;
        if ((Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadVecRegMem) < Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label)) == secondParameter)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A scalar store into the middle of the chunk makes the packed pair
// non-exclusive: nothing may move.
SWC_TEST_BEGIN(VecLoopPromote_OverlappingScalarStore_Blocks)
{
    const MicroReg     sp   = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vCnt = MicroReg::virtualIntReg(1);
    constexpr MicroReg vVec = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(vCnt, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadVecRegMem(vVec, sp, 0x40, MicroOpBits::B128);
    builder.emitOpBinaryRegReg(vVec, vVec, MicroOp::VecXor, MicroOpBits::B128);
    builder.emitLoadMemImm(sp, 0x44, ApInt(5, 32), MicroOpBits::B32);
    builder.emitStoreVecMemReg(sp, 0x40, vVec, MicroOpBits::B128);
    builder.emitOpBinaryRegImm(vCnt, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(vCnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runVecLoopPromotePass(builder));

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadVecRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLoad < posLabel)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A chunk the loop only reads is a pure hoist: the packed load moves to the
// preheader, no store is materialized on the exit.
SWC_TEST_BEGIN(VecLoopPromote_LoadOnlyChunk_HoistsWithoutStore)
{
    const MicroReg     sp   = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vCnt = MicroReg::virtualIntReg(1);
    constexpr MicroReg vVec = MicroReg::virtualFloatReg(1);
    constexpr MicroReg vAcc = MicroReg::virtualFloatReg(2);
    MicroBuilder       builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(vCnt, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadVecRegMem(vAcc, sp, 0x60, MicroOpBits::B128);
    builder.placeLabel(top);
    builder.emitLoadVecRegMem(vVec, sp, 0x40, MicroOpBits::B128);
    builder.emitOpBinaryRegReg(vAcc, vVec, MicroOp::VecXor, MicroOpBits::B128);
    builder.emitOpBinaryRegImm(vCnt, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(vCnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runVecLoopPromotePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVecMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;

    const uint32_t posLastLoad = lastPosition(builder, MicroInstrOpcode::LoadVecRegMem);
    const uint32_t posLabel    = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLastLoad > posLabel)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The body reads the chunk through the frame base defined before the loop. The
// hoisted load keeps that address: a read off the bare stack pointer is not
// seen by the passes that look for the readers of a frame slot through its
// base, and they removed the stores that built the chunk.
SWC_TEST_BEGIN(VecLoopPromote_HoistedLoadKeepsFrameBase)
{
    const MicroReg     sp    = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg vCnt  = MicroReg::virtualIntReg(2);
    constexpr MicroReg vVec  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg vAcc  = MicroReg::virtualFloatReg(2);
    MicroBuilder       builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadAddressRegMem(vBase, sp, 0x20, MicroOpBits::B64);
    builder.emitLoadRegImm(vCnt, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadVecRegMem(vAcc, vBase, 0x40, MicroOpBits::B128);
    builder.placeLabel(top);
    builder.emitLoadVecRegMem(vVec, vBase, 0x10, MicroOpBits::B128);
    builder.emitOpBinaryRegReg(vAcc, vVec, MicroOp::VecXor, MicroOpBits::B128);
    builder.emitOpBinaryRegImm(vCnt, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(vCnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitStoreVecMemReg(vBase, 0x40, vAcc, MicroOpBits::B128);
    builder.emitRet();

    SWC_RESULT(runVecLoopPromotePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    const MicroOperandStorage& operands = builder.operands();
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadVecRegMem)
            continue;
        const MicroInstrOperand* ops = inst.ops(operands);
        if (!ops || ops[1].reg != vBase)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(VecLoopPromote_StackPointerDefinitionInBody_Blocks)
{
    const MicroReg      sp      = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg  counter = MicroReg::virtualIntReg(1);
    constexpr MicroReg  packed  = MicroReg::virtualFloatReg(1);
    MicroBuilder        builder(ctx);
    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadVecRegMem(packed, sp, 0x40, MicroOpBits::B128);
    builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitStoreVecMemReg(sp, 0x40, packed, MicroOpBits::B128);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(counter, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runVecLoopPromotePass(builder));
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadVecRegMem) < Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(VecLoopPromote_ScalarLaneReadsKeepZeroUpperHalves)
{
    for (uint32_t lane = 0; lane < 2; ++lane)
    {
        MicroBuilder   builder(ctx);
        const MicroReg sp      = CallConv::get(CallConvKind::Swag).stackPointer;
        const MicroReg counter = MicroReg::virtualIntReg(1);
        const MicroReg packed  = MicroReg::virtualFloatReg(1);
        const MicroReg scalar  = MicroReg::virtualFloatReg(2);
        const auto     header  = builder.createLabel();
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadVecRegMem(packed, sp, 0x40, MicroOpBits::B128);
        builder.emitLoadRegMem(scalar, sp, 0x40 + lane * 8, MicroOpBits::B64);
        builder.emitStoreVecMemReg(sp, 0x80, scalar, MicroOpBits::B128);
        builder.emitStoreVecMemReg(sp, 0x40, packed, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
        builder.emitRet();
        SWC_RESULT(runVecLoopPromotePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem))
            return Result::Error;
        bool          extracted = false;
        MicroInstrRef previous  = MicroInstrRef::invalid();
        for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        {
            const auto* ops = it->ops(builder.operands());
            if (lane == 0 && it->op == MicroInstrOpcode::LoadRegReg && ops[0].reg == scalar)
            {
                const auto* clear = builder.instructions().ptr(previous);
                extracted         = ops[2].opBits == MicroOpBits::B64 && clear && clear->op == MicroInstrOpcode::ClearReg && clear->ops(builder.operands())[0].reg == scalar;
            }
            if (lane == 1 && it->op == MicroInstrOpcode::OpBinaryRegRegImm && ops[0].reg == scalar)
                extracted = ops[2].opBits == MicroOpBits::B128 && ops[3].microOp == MicroOp::VecShiftRightBytes && ops[4].valueU64 == 8;
            previous = it.current;
        }
        if (!extracted)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

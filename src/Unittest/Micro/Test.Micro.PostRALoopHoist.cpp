#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.PostRALoopHoist.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runPostRaLoopHoistPass(MicroBuilder& builder, uint64_t spillLo = 0, uint64_t spillHi = 0, MicroReg protectedBase = MicroReg::invalid(), uint32_t savedFloatRegMask = 0, int64_t entryLo = 0, int64_t entryHi = 0, CallConvKind callConvKind = CallConvKind::Swag)
    {
        MicroPostRaLoopHoistPass pass;
        MicroPassManager         passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind          = callConvKind;
        passContext.spillAreaLo           = spillLo;
        passContext.spillAreaHi           = spillHi;
        passContext.debugStackBasePhysReg = protectedBase;
        passContext.savedFloatRegMask     = savedFloatRegMask;
        passContext.spillFrameEntryLo     = entryLo || entryHi ? entryLo : static_cast<int64_t>(spillLo);
        passContext.spillFrameEntryHi     = entryLo || entryHi ? entryHi : static_cast<int64_t>(spillHi);
        return builder.runPasses(passManager, nullptr, passContext);
    }

}

// The shape the register allocator leaves behind: a base pointer reloaded from
// its stack home on every iteration of a loop that never writes the slot. The
// load must end up before the loop label and stay there alone.
SWC_TEST_BEGIN(PostRALoopHoist_InvariantReload_MovesToPreheader)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp   = conv.stackPointer;
    const MicroReg  base = conv.intTransientRegs[3];
    const MicroReg  cnt  = conv.intTransientRegs[4];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadRegMem(base, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(cnt, base, MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLoad > posLabel)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A prior read makes the folded operand safe to materialize before a loop.
// Calls that can write, body stores, a changing base, a live scratch register,
// and an absent ABI save each prevent the rewrite.
SWC_TEST_BEGIN(PostRALoopHoist_FoldedBitwiseOperandNeedsStableSavedRegister)
{
    constexpr MicroReg base    = MicroReg::intReg(1);
    constexpr MicroReg value   = MicroReg::intReg(12);
    constexpr MicroReg other   = MicroReg::intReg(13);
    constexpr MicroReg counter = MicroReg::intReg(14);
    constexpr MicroReg scratch = MicroReg::intReg(15);
    for (uint32_t mode = 0; mode < 9; ++mode)
    {
        SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        if (mode != 2)
        {
            AttributeList attributes;
            attributes.addRtFlag(RtAttributeFlagsE::ReadOnly);
            callee.setAttributes(ctx, attributes);
        }
        MicroBuilder builder(ctx);
        const auto   top  = builder.createLabel();
        const auto   done = builder.createLabel();
        if (mode != 6)
            builder.emitPush(scratch);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        const MicroOp     bitwise = mode == 1 ? MicroOp::Or : MicroOp::And;
        const MicroOpBits bits    = mode == 8 ? MicroOpBits::B32 : MicroOpBits::B64;
        MicroInstrRef     entryReadRef;
        if (mode != 4)
        {
            builder.emitOpBinaryRegMem(value, base, 0x20, bitwise, bits);
            entryReadRef = builder.instructions().lastInstructionRef();
        }
        if (mode == 7)
            builder.emitOpBinaryRegReg(value, scratch, MicroOp::Xor, MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B64, done);
        if (mode == 0 || mode == 2)
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegMem(value, base, 0x20, bitwise, bits);
        const MicroInstrRef foldedRef = builder.instructions().lastInstructionRef();
        MicroInstrRef       secondFoldedRef;
        if (mode == 1)
        {
            builder.emitOpBinaryRegMem(value, base, 0x20, MicroOp::Xor, MicroOpBits::B64);
            secondFoldedRef = builder.instructions().lastInstructionRef();
        }
        if (mode == 3)
            builder.emitLoadMemReg(base, 0x20, other, MicroOpBits::B64);
        if (mode == 5)
            builder.emitLoadRegReg(base, other, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, top);
        builder.placeLabel(done);
        if (mode != 6)
            builder.emitPop(scratch);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder));
        const MicroInstr* folded   = builder.instructions().ptr(foldedRef);
        const bool        expected = mode == 0 || mode == 1 || mode == 8;
        if (!folded || (folded->op == MicroInstrOpcode::OpBinaryRegReg) != expected ||
            (folded->op == MicroInstrOpcode::OpBinaryRegMem) == expected)
            return Result::Error;
        if (expected && folded->ops(builder.operands())[1].reg != scratch)
            return Result::Error;
        if (expected && (!builder.instructions().ptr(entryReadRef) ||
                         builder.instructions().ptr(entryReadRef)->op != MicroInstrOpcode::OpBinaryRegReg))
            return Result::Error;
        if (mode == 1 && (!builder.instructions().ptr(secondFoldedRef) ||
                          builder.instructions().ptr(secondFoldedRef)->op != MicroInstrOpcode::OpBinaryRegReg))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The register already holds the initial frame value and remains current on
// every exit. Only the final value needs to reach its frame home.
SWC_TEST_BEGIN(PostRALoopHoist_LoopStore_WritesBackAtExit)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  value = conv.intTransientRegs[3];
    const MicroReg  init  = conv.intTransientRegs[4];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top  = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();
    builder.emitLoadRegImm(init, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(value, init, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x40, init, MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitCmpRegImm(value, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B64, done);
    builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x40, value, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, top);
    builder.placeLabel(done);
    builder.emitLoadRegMem(init, sp, 0x40, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    uint32_t position   = 0;
    uint32_t labelCount = 0;
    uint32_t storeCount = 0;
    uint32_t exitStore  = std::numeric_limits<uint32_t>::max();
    uint32_t exitLoad   = std::numeric_limits<uint32_t>::max();
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::Label)
            ++labelCount;
        if (inst.op == MicroInstrOpcode::LoadMemReg)
        {
            ++storeCount;
            if (labelCount == 2)
                exitStore = position;
        }
        if (inst.op == MicroInstrOpcode::LoadRegMem && labelCount == 2)
            exitLoad = position;
        ++position;
    }

    if (storeCount != 2 || exitStore == std::numeric_limits<uint32_t>::max() || exitStore + 1 != exitLoad)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A zero-trip loop must keep the preheader's value. A later register rewrite
// must not replace the value that the loop stored on its last iteration.
SWC_TEST_BEGIN(PostRALoopHoist_LoopStore_UnsafeSourcesStayInLoop)
{
    for (const bool mismatchedInitial : {false, true})
    {
        const CallConv& conv  = CallConv::get(CallConvKind::Swag);
        const MicroReg  sp    = conv.stackPointer;
        const MicroReg  value = conv.intTransientRegs[3];
        const MicroReg  init  = conv.intTransientRegs[4];
        MicroBuilder    builder(ctx);

        const MicroLabelRef top  = builder.createLabel();
        const MicroLabelRef done = builder.createLabel();
        builder.emitLoadRegImm(init, ApInt(0, 64), MicroOpBits::B64);
        if (mismatchedInitial)
            builder.emitLoadRegImm(value, ApInt(10, 64), MicroOpBits::B64);
        else
            builder.emitLoadRegReg(value, init, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x40, init, MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitCmpRegImm(value, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B64, done);
        builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x40, value, MicroOpBits::B64);
        if (!mismatchedInitial)
            builder.emitLoadRegImm(value, ApInt(20, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, top);
        builder.placeLabel(done);
        builder.emitLoadRegMem(init, sp, 0x40, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder));

        uint32_t labelCount   = 0;
        uint32_t storesInLoop = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::Label)
                ++labelCount;
            if (inst.op == MicroInstrOpcode::LoadMemReg && labelCount == 1)
                ++storesInLoop;
        }
        if (storesInLoop != 1)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// A write to the same slot inside the body makes the reload variant: it reads
// something different on the next iteration and must not move.
SWC_TEST_BEGIN(PostRALoopHoist_SlotWrittenInBody_Blocks)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp   = conv.stackPointer;
    const MicroReg  base = conv.intTransientRegs[3];
    const MicroReg  cnt  = conv.intTransientRegs[4];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadRegMem(base, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(cnt, base, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x40, cnt, MicroOpBits::B64);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLoad < posLabel)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A store through a register the pass cannot resolve to a frame slot could alias
// anything, so nothing moves - provided a pointer into the frame exists at all.
// The function has to hand one out for that to be true: with a frame no address
// is ever taken of, the pass proves no program pointer can reach a slot and
// hoists regardless, which is the case the test after this one covers.
SWC_TEST_BEGIN(PostRALoopHoist_OpaqueStoreInBody_Blocks)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  base  = conv.intTransientRegs[3];
    const MicroReg  cnt   = conv.intTransientRegs[4];
    const MicroReg  other = conv.intTransientRegs[5];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadAddressRegMem(other, sp, 0x80, MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadRegMem(base, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(cnt, base, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(other, 0, cnt, MicroOpBits::B64);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLoad < posLabel)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The same body over a frame whose address is never taken. No program pointer
// can reach a slot of it, so the opaque store cannot alias the reload however
// unresolvable its base is, and the load leaves the loop.
SWC_TEST_BEGIN(PostRALoopHoist_OpaqueStoreOverPrivateFrame_Hoists)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  base  = conv.intTransientRegs[3];
    const MicroReg  cnt   = conv.intTransientRegs[4];
    const MicroReg  other = conv.intTransientRegs[5];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(other, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadRegMem(base, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(cnt, base, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(other, 0, cnt, MicroOpBits::B64);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLoad > posLabel)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Two locals whose addresses the function hands out, one written in the loop. A plain store lets
// the reload of the other leave the loop. An atomic exchange is where another thread publishes
// what the loop reads next, so the reload stays.
SWC_TEST_BEGIN(PostRALoopHoist_AtomicExchangeKeepsEscapedReload)
{
    for (const bool atomic : {false, true})
    {
        const CallConv& conv   = CallConv::get(CallConvKind::Swag);
        const MicroReg  sp     = conv.stackPointer;
        const MicroReg  base   = conv.intTransientRegs[3];
        const MicroReg  cnt    = conv.intTransientRegs[4];
        const MicroReg  ticket = conv.intTransientRegs[5];
        const MicroReg  data   = conv.intTransientRegs[6];
        const MicroReg  flag   = conv.intTransientRegs[2];
        MicroBuilder    builder(ctx);

        const MicroLabelRef top = builder.createLabel();
        builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadAddressRegMem(ticket, sp, 0x80, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(data, sp, 0x40, MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitLoadRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
        if (atomic)
            builder.emitOpBinaryMemReg(sp, 0x80, flag, MicroOp::Exchange, MicroOpBits::B64);
        else
            builder.emitLoadMemReg(sp, 0x80, flag, MicroOpBits::B64);
        builder.emitLoadRegMem(base, sp, 0x40, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(cnt, base, MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder));

        const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        if ((posLoad > posLabel) != atomic)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// A second reload of the same slot into a different register reads a value the
// hoisted register already holds: it becomes a register copy, not a memory
// access.
SWC_TEST_BEGIN(PostRALoopHoist_SecondReload_BecomesCopy)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  base  = conv.intTransientRegs[3];
    const MicroReg  cnt   = conv.intTransientRegs[4];
    const MicroReg  other = conv.intTransientRegs[5];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadRegMem(base, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(cnt, base, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegMem(other, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(cnt, other, MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLoad > posLabel)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The destination carries a value into the loop, so overwriting it in the
// preheader would destroy it.
SWC_TEST_BEGIN(PostRALoopHoist_DestinationLiveAtPreheader_Blocks)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp   = conv.stackPointer;
    const MicroReg  base = conv.intTransientRegs[3];
    const MicroReg  cnt  = conv.intTransientRegs[4];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(base, ApInt(7, 64), MicroOpBits::B64);
    // No otherwise unused SIMD register can hold this invariant either.
    for (const MicroReg reg : conv.floatTransientRegs)
        builder.emitClearReg(reg, MicroOpBits::B128);
    builder.placeLabel(top);
    builder.emitOpBinaryRegReg(cnt, base, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegMem(base, sp, 0x40, MicroOpBits::B64);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (posLoad < posLabel)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// The accumulator shape: the body loads a slot, computes, and stores it back on
// every iteration because the allocator gave the value a memory home. The load
// and the store must leave the loop, replaced by one seeding load before it and
// one write-back after it.
SWC_TEST_BEGIN(PostRALoopHoist_CarriedSlot_LeavesTheLoop)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp   = conv.stackPointer;
    const MicroReg  acc  = conv.intTransientRegs[3];
    const MicroReg  cnt  = conv.intTransientRegs[4];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top  = builder.createLabel();
    const MicroLabelRef done = builder.createLabel();
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B64, done);
    builder.emitLoadRegMem(acc, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(acc, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x40, acc, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(cnt, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, top);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));

    // One load and one store remain, and both are outside the loop: the load
    // before the loop label, the write-back after the exit label.
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 1)
        return Result::Error;

    const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
    const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    const uint32_t posStore = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadMemReg);
    const uint32_t posRet   = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Ret);
    if (posLoad > posLabel)
        return Result::Error;
    if (posStore + 1 != posRet)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A dense switch in the loop body: the computed jump has an edge to its table
// label so the table stays reachable, but that label only leads to data. It is
// not a way out of the loop, and no write-back may land between the label and
// the table, where it would become the first entry the jump reads.
SWC_TEST_BEGIN(PostRALoopHoist_JumpTableLabelIsNotALoopExit)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  acc   = conv.intTransientRegs[3];
    const MicroReg  cnt   = conv.intTransientRegs[4];
    const MicroReg  table = conv.intTransientRegs[5];
    MicroBuilder    builder(ctx);

    const MicroLabelRef top        = builder.createLabel();
    const MicroLabelRef done       = builder.createLabel();
    const MicroLabelRef tableLabel = builder.createLabel();
    const MicroLabelRef targets[]  = {top, top};
    builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B64, done);
    builder.emitLoadRegMem(acc, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(acc, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x40, acc, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(cnt, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadLabelAddress(table, tableLabel);
    builder.emitJumpReg(table, targets);
    builder.placeLabel(tableLabel);
    builder.emitJumpTableData(targets);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder, 0x40, 0x48));

    bool afterTableLabel = false;
    bool sawTable        = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (afterTableLabel && inst.op != MicroInstrOpcode::JumpTableData)
            return Result::Error;
        if (inst.op == MicroInstrOpcode::JumpTableData)
            sawTable = true;
        afterTableLabel = inst.op == MicroInstrOpcode::Label && inst.ops(builder.operands())[0].valueU64 == tableLabel.get();
    }
    if (!sawTable)
        return Result::Error;

    // The slot still reaches memory once the loop is done.
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The same shape, except the register also carries something across the
// iteration outside the load/store window. Promoting it would lose that value.
SWC_TEST_BEGIN(PostRALoopHoist_CarriedRegisterReusedElsewhere_Blocks)
{
    for (const bool beforeLoad : {false, true})
    {
        const CallConv& conv = CallConv::get(CallConvKind::Swag);
        const MicroReg  sp   = conv.stackPointer;
        const MicroReg  acc  = conv.intTransientRegs[3];
        const MicroReg  cnt  = conv.intTransientRegs[4];
        MicroBuilder    builder(ctx);

        const MicroLabelRef top  = builder.createLabel();
        const MicroLabelRef done = builder.createLabel();
        builder.emitLoadRegImm(cnt, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitCmpRegImm(cnt, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B64, done);
        // The scratch lifetime sits immediately outside either boundary.
        if (beforeLoad)
        {
            builder.emitLoadRegImm(acc, ApInt(1, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegReg(cnt, acc, MicroOp::Add, MicroOpBits::B64);
        }
        builder.emitLoadRegMem(acc, sp, 0x40, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(acc, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x40, acc, MicroOpBits::B64);
        if (!beforeLoad)
        {
            builder.emitLoadRegImm(acc, ApInt(1, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegReg(cnt, acc, MicroOp::Add, MicroOpBits::B64);
        }
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, top);
        builder.placeLabel(done);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder));

        // The load and the store stay where they were, inside the loop.
        const uint32_t posLoad  = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        const uint32_t posLabel = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        if (posLoad < posLabel)
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRALoopHoist_SecondDefinitionOfDestinationBlocks)
{
    const CallConv&     conv    = CallConv::get(CallConvKind::Swag);
    const MicroReg      base    = conv.intTransientRegs[3];
    const MicroReg      counter = conv.intTransientRegs[4];
    MicroBuilder        builder(ctx);
    const MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
    // No otherwise unused SIMD register can hold this invariant either.
    for (const MicroReg reg : conv.floatTransientRegs)
        builder.emitClearReg(reg, MicroOpBits::B128);
    builder.placeLabel(top);
    builder.emitLoadRegMem(base, conv.stackPointer, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(counter, base, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegImm(base, ApInt(1, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(counter, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();

    SWC_RESULT(runPostRaLoopHoistPass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) < Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRALoopHoist_TransientFloatArgumentCopyStaysInLoop)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    // A call clobbers its transient float argument register, so every iteration needs the copy.
    for (const bool changesSource : {false, true})
    {
        MicroBuilder   builder(ctx);
        const MicroReg source  = MicroReg::floatReg(12);
        const MicroReg arg     = conv.floatArgRegs[0];
        const MicroReg counter = conv.intPersistentRegs[2];
        const auto     top     = builder.createLabel();
        builder.emitLoadRegMem(source, conv.stackPointer, 0x40, MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitLoadRegReg(arg, source, MicroOpBits::B64);
        const auto copy = builder.instructions().lastInstructionRef();
        builder.emitCallReg(conv.intReturn, CallConvKind::Swag, 0, 1);
        if (changesSource)
            builder.emitLoadRegMem(source, conv.stackPointer, 0x48, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
        builder.emitLoadRegMem(arg, conv.stackPointer, 0x50, MicroOpBits::B128);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder));
        if (builder.instructions().ptr(copy) == nullptr)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A reused GP destination does not prevent caching in an otherwise unused SIMD
// register. Calls, writes, narrow values, and register liveness still bar the move.
SWC_TEST_BEGIN(PostRALoopHoist_IntegerReloadUsesUnusedFloatRegister)
{
    const CallConv& conv    = CallConv::get(CallConvKind::Swag);
    const MicroReg  base    = conv.intTransientRegs[3];
    const MicroReg  counter = conv.intTransientRegs[4];
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t mode = 0; mode < 7; ++mode)
        {
            MicroBuilder      builder(ctx);
            const auto        top      = builder.createLabel();
            const MicroOpBits loadBits = mode == 6 ? MicroOpBits::B16 : bits;
            builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(base, ApInt(7, 64), MicroOpBits::B64);
            if (mode == 2)
            {
                for (const MicroReg reg : conv.floatTransientRegs)
                    builder.emitClearReg(reg, MicroOpBits::B128);
            }
            builder.placeLabel(top);
            if (mode == 1)
                builder.emitOpBinaryRegReg(counter, base, MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadRegMem(base, conv.stackPointer, 0x40, loadBits);
            builder.emitOpBinaryRegReg(counter, base, MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadRegImm(base, ApInt(1, 64), MicroOpBits::B64);
            if (mode == 3)
                builder.emitLoadMemReg(conv.stackPointer, 0x40, counter, loadBits);
            builder.emitLoadRegMem(base, conv.stackPointer, 0x40, loadBits);
            builder.emitOpBinaryRegReg(counter, base, MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadRegImm(base, ApInt(2, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(counter, ApInt(100, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
            if (mode == 4)
                builder.emitCallReg(conv.intReturn, CallConvKind::Swag, 0);
            if (mode == 5)
                builder.emitClearReg(conv.floatTransientRegs[0], MicroOpBits::B128);
            builder.emitRet();
            SWC_RESULT(runPostRaLoopHoistPass(builder));
            // A call after the loop reads every float argument register, so only a register
            // outside that set can carry the value past it; the Swag convention on Linux has one.
            const bool spareFloatRegister = conv.floatTransientRegs.size() > conv.floatArgRegs.size();
            const bool cached             = mode == 0 || mode == 1 || mode == 5 || (mode == 4 && spareFloatRegister);
            uint32_t   loads              = 0;
            uint32_t   transfers          = 0;
            bool       inLoop             = false;
            MicroReg   cache;
            for (const auto& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::Label)
                    inLoop = true;
                if (inst.op == MicroInstrOpcode::LoadRegMem)
                {
                    ++loads;
                    if (cached)
                    {
                        if (inLoop || !ops[0].reg.isFloat() || ops[2].opBits != bits)
                            return Result::Error;
                        cache = ops[0].reg;
                        if (mode == 5 && cache == conv.floatTransientRegs[0])
                            return Result::Error;
                    }
                    else if (!inLoop || ops[0].reg != base)
                        return Result::Error;
                }
                if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == base && ops[1].reg.isFloat())
                {
                    if (!cached || !inLoop || ops[1].reg != cache || ops[2].opBits != bits)
                        return Result::Error;
                    ++transfers;
                }
            }
            if (loads != (cached ? 1u : 2u) || transfers != (cached ? 2u : 0u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRALoopHoist_CarriedSpillCacheAcrossArmsAndExits)
{
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        const CallConv& conv  = CallConv::get(CallConvKind::Swag);
        const MicroReg  sp    = conv.stackPointer;
        const MicroReg  value = conv.intTransientRegs[3];
        const MicroReg  count = conv.intTransientRegs[4];
        MicroBuilder    builder(ctx);
        const auto      top        = builder.createLabel();
        const auto      arm        = builder.createLabel();
        const auto      latch      = builder.createLabel();
        const auto      firstExit  = builder.createLabel();
        const auto      secondExit = builder.createLabel();
        if (variant == 2 || variant == 4)
            builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, secondExit);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        if (variant == 3)
            builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, top);
        builder.placeLabel(top);
        builder.emitCmpRegImm(count, ApInt(20, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B64, firstExit);
        if (variant != 4)
            builder.emitLoadRegMem(value, sp, 0x80, MicroOpBits::B64);
        builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, arm);
        builder.emitOpBinaryRegImm(value, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x80, value, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, latch);
        builder.placeLabel(arm);
        if (variant != 4)
            builder.emitLoadRegMem(value, sp, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x80, value, MicroOpBits::B64);
        builder.placeLabel(latch);
        if (variant == 1)
            builder.emitLoadMemReg(sp, 0x84, count, MicroOpBits::B32);
        builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegReg(count, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, secondExit);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, top);
        builder.placeLabel(firstExit);
        builder.emitRet();
        builder.placeLabel(secondExit);
        builder.emitRet();
        SWC_RESULT(runPostRaLoopHoistPass(builder, 0x80, 0x88));
        const uint32_t loads  = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem);
        const uint32_t copies = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg);
        if (variant == 0 || variant == 2 || variant == 3)
        {
            SWC_ASSERT(loads == 1 && copies == 4);
            SWC_ASSERT(Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) == 2);
            SWC_ASSERT(Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) <
                       Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label));
        }
        else
            SWC_ASSERT(loads == (variant == 4 ? 0 : 2) && copies == 0);
    }
    return Result::Continue;
}
SWC_TEST_END()

// Source-object aliases must never make an allocator home observable. A
// bounded read-only copy may die before the loop or inside its body.
SWC_TEST_BEGIN(PostRALoopHoist_PrivateSpillWithBoundedLocalReadCopy)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  base  = MicroReg::intReg(1);
    const MicroReg  alias = conv.intTransientRegs[0];
    const MicroReg  count = conv.intTransientRegs[3];
    const MicroReg  value = MicroReg::floatReg(0);
    for (uint32_t variant = 0; variant < 14; ++variant)
    {
        SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        MicroBuilder   builder(ctx);
        const auto     loop = builder.createLabel();
        builder.emitLoadRegReg(base, sp, MicroOpBits::B64);
        builder.emitClearReg(count, MicroOpBits::B64);
        if (variant == 5)
            builder.placeLabel(loop);
        if (variant == 11)
            builder.emitLoadAmcMemReg(base, count, 8, 0, MicroOpBits::B64, value, MicroOpBits::B64);
        builder.emitLoadRegReg(alias, base, MicroOpBits::B64);
        if (variant == 10)
            builder.emitOpBinaryRegImm(alias, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        const uint64_t offset = variant == 1 ? 12 : variant == 6 ? 0x40
                                                                 : 0;
        builder.emitLoadRegMem(value, alias, offset, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadMemReg(base, 0, alias, MicroOpBits::B64);
        if (variant == 4)
            builder.emitCallLocal(&function, CallConvKind::Swag);
        if (variant == 7)
            builder.emitOpBinaryRegReg(alias, count, MicroOp::Add, MicroOpBits::B64);
        if (variant == 9)
            builder.placeLabel(builder.createLabel());
        builder.emitClearReg(alias, variant == 3 ? MicroOpBits::B16 : MicroOpBits::B64);
        if (variant != 5)
            builder.placeLabel(loop);
        if (variant == 12 || variant == 13)
            builder.emitLoadAmcMemReg(base, count, 8, 0, MicroOpBits::B64, variant == 13 ? base : value, MicroOpBits::B64);
        builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x40, value, MicroOpBits::B64);
        builder.emitClearReg(value, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(20, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();

        MicroPostRaLoopHoistPass pass;
        MicroPassManager         manager;
        manager.addStartPass(pass);
        MicroPassContext context;
        context.callConvKind          = CallConvKind::Swag;
        context.sanitizerFunction     = &function;
        context.debugStackBasePhysReg = base;
        context.spillAreaLo           = 0x40;
        context.spillAreaHi           = 0x48;
        context.spillFrameEntryLo     = 0x40;
        context.spillFrameEntryHi     = 0x48;
        context.frameObjectsReady     = true;
        if (variant != 8)
            context.frameObjects.push_back({.offset = 0, .size = 16});
        SWC_RESULT(builder.runPasses(manager, nullptr, context));
        bool     inLoop = false;
        uint32_t loads  = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::Label)
                inLoop = true;
            const auto* ops = inst.ops(builder.operands());
            if (inLoop && inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == sp && ops[3].valueU64 == 0x40)
                ++loads;
        }
        const bool cached = variant == 0 || variant == 5 || variant == 10 || variant == 11;
        if (loads != (cached ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A 32-byte zero write must block promotion in its upper half as well as its
// lower half, while an adjacent disjoint slot remains promotable.
SWC_TEST_BEGIN(PostRALoopHoist_WideZeroStoreCoversItsUpperHalf)
{
    const auto&    conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg sp    = conv.stackPointer;
    const MicroReg value = conv.intReturn;
    const MicroReg count = conv.intTransientRegs[3];
    const MicroReg zero  = MicroReg::floatReg(0);
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder   builder(ctx);
        const auto     loop   = builder.createLabel();
        const uint64_t offset = variant == 3 ? 48 : 32;
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitClearReg(value, MicroOpBits::B64);
        builder.emitClearReg(count, MicroOpBits::B64);
        builder.emitLoadMemImm(sp, offset, ApInt(7, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadMemReg(sp, 8, zero, MicroOpBits::B128);
        builder.instructions().ptr(builder.instructions().lastInstructionRef())->op = MicroInstrOpcode::StoreZero32MemReg;
        if (variant != 2)
            builder.emitLoadRegMem(value, sp, offset, MicroOpBits::B64);
        if (variant == 1 || variant == 2)
        {
            builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, offset, value, MicroOpBits::B64);
        }
        builder.emitOpBinaryRegReg(count, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(20, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitLoadRegMem(value, sp, offset, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runPostRaLoopHoistPass(builder, offset, offset + 8));
        uint32_t bodyLoads  = 0;
        uint32_t bodyStores = 0;
        bool     inLoop     = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::Label)
                inLoop = true;
            if (inst.op == MicroInstrOpcode::JumpCond)
                inLoop = false;
            const auto* ops = inst.ops(builder.operands());
            if (inLoop && inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == sp && ops[3].valueU64 == offset)
                ++bodyLoads;
            if (inLoop && inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == sp && ops[3].valueU64 == offset)
                ++bodyStores;
        }
        if (bodyLoads != (variant == 0 || variant == 1 ? 1u : 0u) || bodyStores != (variant == 1 || variant == 2 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRALoopHoist_FloatingSpillCachePreservesBitsAndUpperLanes)
{
    const CallConv&    conv    = CallConv::get(CallConvKind::C);
    const MicroReg     base    = conv.intArgRegs[0];
    const MicroReg     sp      = conv.stackPointer;
    constexpr MicroReg counter = MicroReg::intReg(8);
    constexpr MicroReg value   = MicroReg::floatReg(0);
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        for (const uint64_t input : {0ull, 0x8000000000000000ull, 0x7FF8000000000123ull, 0x7FF0000000000001ull, 0xFFFFFFFFFFFFFFFFull})
        {
            std::array<uint64_t, 6> reference;
            for (const bool optimize : {false, true})
            {
                MicroBuilder builder(ctx);
                const auto   loop = builder.createLabel();
                builder.emitOpBinaryRegImm(sp, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
                builder.emitLoadMemReg(sp, 8, value, MicroOpBits::B64);
                builder.emitClearReg(counter, MicroOpBits::B64);
                builder.placeLabel(loop);
                // A full observation after the scalar reload exposes its upper-lane contract.
                builder.emitLoadRegMem(value, base, 32, MicroOpBits::B128);
                builder.emitLoadRegMem(value, sp, 8, MicroOpBits::B64);
                builder.emitLoadMemReg(base, 16, value, MicroOpBits::B128);
                builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
                builder.emitLoadMemReg(sp, 8, value, variant == 1 ? MicroOpBits::B32 : MicroOpBits::B64);
                if (variant == 2)
                    for (const MicroReg reg : CallConv::get(CallConvKind::Swag).intTransientRegs)
                        builder.emitCmpRegReg(reg, reg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitCmpRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
                builder.emitLoadRegMem(conv.intReturn, sp, 8, MicroOpBits::B64);
                builder.emitLoadMemReg(base, 40, conv.intReturn, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(sp, ApInt(32, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitRet();
                if (optimize)
                    SWC_RESULT(runPostRaLoopHoistPass(builder, 8, 16, MicroReg::invalid(), 0, -24, -16));
                std::array<uint64_t, 6> values = {input, input ^ 0x0123456789ABCDEFull, 0, 0, 0xFEDCBA9876543210ull, 0x1234567890ABCDEFull};
                SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
                if (!optimize)
                    reference = values;
                else if (values != reference)
                    return Result::Error;
                if (optimize)
                {
                    bool     inLoop = false;
                    uint32_t reads  = 0;
                    for (const MicroInstr& inst : builder.instructions().view())
                    {
                        if (inst.op == MicroInstrOpcode::Label)
                            inLoop = true;
                        const auto* ops = inst.ops(builder.operands());
                        if (inLoop && inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == sp && ops[3].valueU64 == 8)
                            ++reads;
                    }
                    if (reads != (variant == 0 ? 1u : 2u))
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// No idle register is needed when the stored payload already lives in an
// unchanged integer register. Entry reads and exits must still see memory.
SWC_TEST_BEGIN(PostRALoopHoist_InvariantSpillSourcePreservesBitsAndDominance)
{
    const auto&        conv   = CallConv::get(CallConvKind::C);
    const MicroReg     base   = conv.intArgRegs[0];
    const MicroReg     sp     = conv.stackPointer;
    constexpr MicroReg count  = MicroReg::intReg(8);
    constexpr MicroReg source = MicroReg::intReg(9);
    constexpr MicroReg stop   = MicroReg::intReg(10);
    constexpr MicroReg value  = MicroReg::floatReg(0);
    constexpr MicroReg stored = MicroReg::floatReg(1);
    for (uint32_t variant = 0; variant < 10; ++variant)
    {
        for (const uint64_t input : {0ull, 0x8000000000000000ull, 0x7FF8000000000123ull, 0x7FF0000000000001ull, 0xFFFFFFFFFFFFFFFFull})
        {
            for (const uint64_t stopAt : {0ull, 1ull, 3ull})
            {
                std::array<uint64_t, 10> reference;
                for (const bool optimize : {false, true})
                {
                    MicroBuilder builder(ctx);
                    const auto   loop = builder.createLabel();
                    const auto   exit = builder.createLabel();
                    builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Subtract, MicroOpBits::B64);
                    builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
                    builder.emitLoadRegMem(conv.intReturn, base, 8, MicroOpBits::B64);
                    builder.emitLoadRegMem(stop, base, 40, MicroOpBits::B64);
                    builder.emitLoadMemReg(sp, 8, conv.intReturn, MicroOpBits::B64);
                    builder.emitClearReg(count, MicroOpBits::B64);
                    if (variant == 7)
                    {
                        builder.emitCmpRegImm(stop, ApInt(0, 64), MicroOpBits::B64);
                        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
                    }
                    builder.placeLabel(loop);
                    if (variant == 4)
                    {
                        builder.emitCmpRegReg(count, stop, MicroOpBits::B64);
                        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
                    }
                    if (variant == 2)
                    {
                        builder.emitLoadRegMem(value, sp, 8, MicroOpBits::B64);
                        builder.emitLoadMemReg(base, 64, value, MicroOpBits::B128);
                    }
                    builder.emitLoadRegReg(stored, source, variant == 3 ? MicroOpBits::B32 : MicroOpBits::B64);
                    if (variant == 5)
                        builder.emitLoadRegMem(stored, base, 8, MicroOpBits::B64);
                    if (variant == 8)
                        builder.emitLoadRegReg(MicroReg::floatReg(2), stored, MicroOpBits::B128);
                    builder.emitLoadMemReg(sp, 8, variant == 8 ? MicroReg::floatReg(2) : stored, MicroOpBits::B64);
                    if (variant == 1)
                        builder.emitOpBinaryRegImm(source, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                    if (variant == 9)
                        builder.emitLoadRegImm(source, ApInt(7, 8), MicroOpBits::B8);
                    if (variant == 6)
                    {
                        const auto keepFirst = builder.createLabel();
                        builder.emitCmpRegImm(count, ApInt(1, 64), MicroOpBits::B64);
                        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, keepFirst);
                        builder.emitLoadMemReg(sp, 8, stop, MicroOpBits::B64);
                        builder.placeLabel(keepFirst);
                    }
                    builder.emitLoadRegMem(value, base, 48, MicroOpBits::B128);
                    builder.emitLoadRegMem(value, sp, 8, MicroOpBits::B64);
                    builder.emitLoadMemReg(base, 16, value, MicroOpBits::B128);
                    // Occupy both register banks without changing their incoming bits.
                    for (const MicroReg reg : CallConv::get(CallConvKind::Swag).intTransientRegs)
                        builder.emitCmpRegReg(reg, reg, MicroOpBits::B64);
                    for (uint32_t index = 0; index < 16; ++index)
                        builder.emitLoadRegReg(MicroReg::floatReg(index), MicroReg::floatReg(index), MicroOpBits::B128);
                    builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                    const uint64_t trips = variant == 1 || variant == 2 || variant == 9 ? 1 : 3;
                    builder.emitCmpRegImm(count, ApInt(trips, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
                    builder.placeLabel(exit);
                    builder.emitLoadRegMem(conv.intReturn, sp, 8, MicroOpBits::B64);
                    builder.emitLoadMemReg(base, 32, conv.intReturn, MicroOpBits::B64);
                    builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Add, MicroOpBits::B64);
                    builder.emitRet();
                    if (optimize)
                        SWC_RESULT(runPostRaLoopHoistPass(builder, 8, 16, MicroReg::invalid(), 0, -56, -48));
                    std::array<uint64_t, 10> values = {input, input ^ 0x0123456789ABCDEFull, 0, 0, 0, stopAt, 0xFEDCBA9876543210ull, 0x1234567890ABCDEFull, 0, 0};
                    SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
                    if (!optimize)
                        reference = values;
                    else if (values != reference)
                        return Result::Error;
                    if (optimize)
                    {
                        bool     inLoop = false;
                        uint32_t reads  = 0;
                        for (const MicroInstr& inst : builder.instructions().view())
                        {
                            if (inst.op == MicroInstrOpcode::Label)
                                inLoop = true;
                            const auto* ops = inst.ops(builder.operands());
                            if (inLoop && inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == sp && ops[3].valueU64 == 8)
                                ++reads;
                        }
                        uint32_t expected = 2;
                        if (variant == 0 || variant == 8)
                            expected = 1;
                        else if (variant == 2)
                            expected = 3;
                        if (reads != expected)
                            return Result::Error;
                    }
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A mandatory call may be crossed only with an already saved, idle register.
SWC_TEST_BEGIN(PostRALoopHoist_PrivateSpillUsesSavedIntegerRegister)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    for (uint32_t mode = 0; mode < 6; ++mode)
    {
        MicroBuilder   builder(ctx);
        const MicroReg scratch = mode == 4 ? conv.framePointer : conv.intPersistentRegs.back();
        const MicroReg counter = conv.intPersistentRegs[0];
        const MicroReg value   = conv.intTransientRegs[0];
        const auto     top     = builder.createLabel();
        if (mode != 1)
            builder.emitPush(scratch);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitCallReg(conv.intArgRegs[0], CallConvKind::Swag, 0, 0);
        builder.emitLoadRegMem(value, conv.stackPointer, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(counter, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegMem(value, conv.stackPointer, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(counter, value, MicroOp::Xor, MicroOpBits::B64);
        if (mode == 2)
            builder.emitOpBinaryRegReg(counter, scratch, MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(20, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
        if (mode == 5)
            builder.emitOpBinaryRegReg(counter, scratch, MicroOp::Add, MicroOpBits::B64);
        if (mode != 1)
            builder.emitPop(scratch);
        builder.emitLoadRegReg(conv.intReturn, counter, MicroOpBits::B64);
        builder.emitRet();
        const int64_t spillEntry = mode == 1 ? 0x80 : 0x78;
        SWC_RESULT(runPostRaLoopHoistPass(builder, 0x80, 0x88, mode == 3 ? scratch : MicroReg::invalid(), 0, spillEntry, spillEntry + 8));
        SWC_ASSERT(Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) == (mode == 0 ? 1 : 2));
        if (mode == 0)
        {
            bool seeded = false;
            for (const MicroInstr& inst : builder.instructions().view())
                if (inst.op == MicroInstrOpcode::LoadRegMem && inst.ops(builder.operands())[0].reg == scratch)
                    seeded = true;
            SWC_ASSERT(seeded);
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRALoopHoist_PrivateSpillUsesRecordedSavedFloatRegister)
{
    // Only a convention with nonvolatile float registers records saved float registers; the Swag
    // convention keeps them volatile on Linux.
    const CallConv& conv    = CallConv::get(CallConvKind::WindowsX64);
    const MicroReg  scratch = conv.floatPersistentRegs[0];
    const MicroReg  counter = conv.intPersistentRegs[0];
    const MicroReg  value   = conv.intTransientRegs[0];
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        MicroBuilder builder(ctx);
        const auto   top = builder.createLabel();
        builder.emitLoadMemReg(conv.stackPointer, 0x20, scratch, MicroOpBits::B128);
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitCallReg(conv.intArgRegs[0], CallConvKind::WindowsX64, 0, 0);
        builder.emitLoadRegMem(value, conv.stackPointer, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(counter, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegMem(value, conv.stackPointer, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(counter, value, MicroOp::Xor, MicroOpBits::B64);
        if (mode == 2)
            builder.emitLoadRegReg(value, scratch, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(20, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
        if (mode == 3)
            builder.emitLoadRegReg(value, scratch, MicroOpBits::B64);
        builder.emitLoadRegMem(scratch, conv.stackPointer, 0x20, MicroOpBits::B128);
        builder.emitLoadRegReg(conv.intReturn, counter, MicroOpBits::B64);
        builder.emitRet();
        const uint32_t mask = mode == 1 ? 0 : 1u << scratch.index();
        SWC_RESULT(runPostRaLoopHoistPass(builder, 0x80, 0x88, MicroReg::invalid(), mask, 0, 0, CallConvKind::WindowsX64));
        SWC_ASSERT(Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) == (mode == 0 ? 2 : 3));
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PostRALoopHoist_PrivateSpillCacheAcrossConditionalCall)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder   builder(ctx);
        const MicroReg value     = conv.intTransientRegs[3];
        const MicroReg counter   = conv.intPersistentRegs[2];
        const auto     top       = builder.createLabel();
        const auto     afterCall = builder.createLabel();
        builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitLoadRegMem(value, conv.stackPointer, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(counter, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(10, 64), MicroOpBits::B64);
        if (variant != 1)
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B64, afterCall);
        builder.emitCallReg(conv.intReturn, CallConvKind::Swag, 0, 1);
        builder.placeLabel(afterCall);
        builder.emitLoadRegMem(value, conv.stackPointer, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(counter, value, MicroOp::Add, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadMemReg(conv.stackPointer, 0x80, counter, MicroOpBits::B64);
        builder.emitLoadRegMem(value, conv.stackPointer, 0x80, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(counter, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegImm(value, ApInt(0, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(100, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
        builder.emitRet();
        SWC_RESULT(runPostRaLoopHoistPass(builder, 0x80, 0x88));
        const uint32_t copies = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg);
        SWC_ASSERT(copies == (variant == 0 ? 3u : variant == 2 ? 4u
                                                               : 0u));
        if (variant != 1)
        {
            for (const MicroInstr& inst : builder.instructions().view())
                if (inst.op == MicroInstrOpcode::LoadRegMem)
                    SWC_ASSERT(inst.ops(builder.operands())[0].reg == conv.floatTransientRegs[1]);
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop latch needs the reload only after the guarded call or indirect write.
// A use of the clobbered register, a fixed overlapping store or an aliasing write
// on every trip makes the original placement necessary.
SWC_TEST_BEGIN(PostRALoopHoist_LatchReloadMovesAfterGuardedEffects)
{
    enum class Case
    {
        GuardedCall,
        GuardedIndirectWrite,
        GuardedWriteWithoutCall,
        ClobberedValueRead,
        SlotOverwritten,
        CopiedBaseSlotOverwritten,
        IndirectStackWrite,
        IndirectLocalWrite,
        CallEveryTrip,
    };
    constexpr uint64_t slot  = 0x80;
    const CallConv&    conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg     reg   = conv.intTransientRegs.back();
    const MicroReg     sp    = conv.stackPointer;
    const MicroReg     step  = conv.intPersistentRegs.front();
    const MicroReg     alias = conv.intPersistentRegs.back();
    const MicroReg     local = conv.intPersistentRegs[conv.intPersistentRegs.size() - 2];
    for (const Case variant : {Case::GuardedCall, Case::GuardedIndirectWrite, Case::GuardedWriteWithoutCall, Case::ClobberedValueRead, Case::SlotOverwritten,
                               Case::CopiedBaseSlotOverwritten, Case::IndirectStackWrite, Case::IndirectLocalWrite, Case::CallEveryTrip})
    {
        MicroBuilder builder(ctx);
        const auto   top  = builder.createLabel();
        const auto   join = builder.createLabel();
        const auto   done = builder.createLabel();
        if (variant == Case::CopiedBaseSlotOverwritten || variant == Case::IndirectLocalWrite)
            builder.emitLoadRegReg(local, sp, MicroOpBits::B64);
        if (variant == Case::GuardedIndirectWrite || variant == Case::GuardedWriteWithoutCall || variant == Case::IndirectStackWrite || variant == Case::IndirectLocalWrite)
            builder.emitLoadAddressRegMem(alias, variant == Case::IndirectLocalWrite ? local : sp, slot, MicroOpBits::B64);
        builder.emitLoadRegMem(reg, sp, slot, MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitOpBinaryRegReg(step, reg, MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(step, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, done);
        if (variant != Case::CallEveryTrip)
        {
            builder.emitCmpRegImm(step, ApInt(5, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, join);
        }
        if (variant != Case::GuardedWriteWithoutCall)
            builder.emitCallReg(conv.intReturn, CallConvKind::Swag, 0);
        if (variant == Case::GuardedIndirectWrite || variant == Case::GuardedWriteWithoutCall)
            builder.emitLoadMemReg(alias, 0, step, MicroOpBits::B64);
        const auto lastEffect = builder.instructions().lastInstructionRef();
        if (variant == Case::SlotOverwritten || variant == Case::CopiedBaseSlotOverwritten)
            builder.emitLoadMemReg(variant == Case::CopiedBaseSlotOverwritten ? local : sp, slot + 4, step, MicroOpBits::B32);
        builder.placeLabel(join);
        if (variant == Case::IndirectStackWrite || variant == Case::IndirectLocalWrite)
            builder.emitLoadMemReg(alias, 0, step, MicroOpBits::B64);
        if (variant == Case::ClobberedValueRead)
            builder.emitLoadMemReg(sp, slot + 16, reg, MicroOpBits::B64);
        builder.emitLoadRegMem(reg, sp, slot, MicroOpBits::B64);
        const auto reload = builder.instructions().lastInstructionRef();
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, top);
        builder.placeLabel(done);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder, slot, slot + sizeof(uint64_t)));
        const auto* oldReload = builder.instructions().ptr(reload);
        if (variant != Case::GuardedCall && variant != Case::GuardedIndirectWrite)
        {
            if (!oldReload || oldReload->op != MicroInstrOpcode::LoadRegMem)
                return Result::Error;
            continue;
        }
        if (oldReload && oldReload->op == MicroInstrOpcode::LoadRegMem)
            return Result::Error;
        const auto* restored = builder.instructions().ptr(builder.instructions().findNextInstructionRef(lastEffect));
        const auto* ops      = restored && restored->op == MicroInstrOpcode::LoadRegMem ? restored->ops(builder.operands()) : nullptr;
        if (!ops || ops[0].reg != reg || ops[1].reg != sp || ops[2].opBits != MicroOpBits::B64 || ops[3].valueU64 != slot)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A joined return needs the spill value on either arm. The loop can bypass
// the reload when the other arm has stored the same value to the same home.
SWC_TEST_BEGIN(PostRALoopHoist_SpillReloadSinksToReturnEdge)
{
    enum class Case
    {
        StoredValue,
        DifferentValue,
        ReadBeforeJump,
        ReadInTest,
        ReadOnContinue,
        SharedReturn,
        IndirectOverwrite,
        CopiedBaseOverwrite,
        PartialOverwrite,
    };
    constexpr uint64_t slot      = 0x80;
    const CallConv&    conv      = CallConv::get(CallConvKind::Swag);
    const MicroReg     sp        = conv.stackPointer;
    const MicroReg     reg       = conv.intTransientRegs.back();
    const MicroReg     alias     = conv.intTransientRegs[3];
    const MicroReg     tag       = conv.intPersistentRegs[0];
    const MicroReg     step      = conv.intPersistentRegs[2];
    const MicroReg     local     = conv.intPersistentRegs[conv.intPersistentRegs.size() - 2];
    const MicroReg     escapedTo = conv.intPersistentRegs.back();
    for (const Case variant : {Case::StoredValue, Case::DifferentValue, Case::ReadBeforeJump, Case::ReadInTest, Case::ReadOnContinue,
                               Case::SharedReturn, Case::IndirectOverwrite, Case::CopiedBaseOverwrite, Case::PartialOverwrite})
    {
        MicroBuilder builder(ctx);
        const auto   top    = builder.createLabel();
        const auto   tagged = builder.createLabel();
        const auto   join   = builder.createLabel();
        const auto   exit   = builder.createLabel();
        const auto   resume = builder.createLabel();
        if (variant == Case::CopiedBaseOverwrite)
            builder.emitLoadRegReg(local, sp, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(alias, sp, slot, MicroOpBits::B64);
        builder.emitLoadMemReg(escapedTo, 0, alias, MicroOpBits::B64);
        builder.placeLabel(top);
        // A possibly aliasing write before both arms prevents preheader caching.
        builder.emitLoadMemReg(escapedTo, 0, tag, MicroOpBits::B64);
        builder.emitCmpRegImm(tag, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, tagged);
        builder.emitLoadRegMem(reg, sp, slot, MicroOpBits::B64);
        const auto load = builder.instructions().lastInstructionRef();
        if (variant == Case::ReadBeforeJump)
            builder.emitLoadMemReg(sp, slot + 16, reg, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);

        builder.placeLabel(tagged);
        builder.emitLoadRegReg(reg, step, MicroOpBits::B64);
        if (variant == Case::SharedReturn)
        {
            builder.emitCmpRegImm(step, ApInt(13, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
        }
        if (variant != Case::DifferentValue)
            builder.emitLoadMemReg(sp, slot, reg, MicroOpBits::B64);
        if (variant == Case::IndirectOverwrite)
            builder.emitLoadMemReg(alias, 0, tag, MicroOpBits::B64);
        if (variant == Case::CopiedBaseOverwrite || variant == Case::PartialOverwrite)
            builder.emitLoadMemReg(variant == Case::CopiedBaseOverwrite ? local : sp, slot + 4, tag, MicroOpBits::B32);
        builder.placeLabel(join);
        builder.emitCmpRegImm(variant == Case::ReadInTest ? reg : step, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, resume);
        const auto branch = builder.instructions().lastInstructionRef();
        builder.placeLabel(exit);
        builder.emitLoadRegReg(conv.intReturn, reg, MicroOpBits::B64);
        builder.emitRet();
        builder.placeLabel(resume);
        if (variant == Case::ReadOnContinue)
            builder.emitLoadMemReg(sp, slot + 16, reg, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(step, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, top);

        SWC_RESULT(runPostRaLoopHoistPass(builder, slot, slot + sizeof(uint64_t)));
        const auto* oldLoad = builder.instructions().ptr(load);
        if (variant != Case::StoredValue)
        {
            if (!oldLoad || oldLoad->op != MicroInstrOpcode::LoadRegMem)
                return Result::Error;
            continue;
        }
        if (oldLoad && oldLoad->op == MicroInstrOpcode::LoadRegMem)
            return Result::Error;
        const auto* sunk = builder.instructions().ptr(builder.instructions().findNextInstructionRef(branch));
        const auto* ops  = sunk && sunk->op == MicroInstrOpcode::LoadRegMem ? sunk->ops(builder.operands()) : nullptr;
        if (!ops || ops[0].reg != reg || ops[1].reg != sp || ops[2].opBits != MicroOpBits::B64 || ops[3].valueU64 != slot)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Only the bypass may replace its frame read. The refill still needs the
// guard flags and must read the frame slot after a potentially aliasing store.
SWC_TEST_BEGIN(PostRALoopHoist_GuardedDwordSubtractKeepsRefillEffects)
{
    enum class Case
    {
        Refill,
        WidePosition,
        DifferentSlot,
        NoRefillStore,
        OtherMergeEntry,
        OtherRefillEntry,
        RefillJumpsToMerge,
    };

    constexpr uint64_t slot     = 0x80;
    const CallConv&    conv     = CallConv::get(CallConvKind::Swag);
    const MicroReg     sp       = conv.stackPointer;
    constexpr MicroReg position = MicroReg::intReg(10);
    constexpr MicroReg start    = MicroReg::intReg(11);
    constexpr MicroReg alias    = MicroReg::intReg(12);
    constexpr MicroReg step     = MicroReg::intReg(13);
    constexpr MicroReg flags    = MicroReg::intReg(14);

    for (const Case variant : {Case::Refill, Case::WidePosition, Case::DifferentSlot, Case::NoRefillStore,
                               Case::OtherMergeEntry, Case::OtherRefillEntry, Case::RefillJumpsToMerge})
    {
        MicroBuilder builder(ctx);
        const auto   top    = builder.createLabel();
        const auto   refill = builder.createLabel();
        const auto   join   = builder.createLabel();

        builder.emitLoadAddressRegMem(alias, sp, slot, MicroOpBits::B64);
        builder.placeLabel(top);
        if (variant == Case::OtherMergeEntry || variant == Case::OtherRefillEntry)
        {
            builder.emitCmpRegImm(step, ApInt(5, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, variant == Case::OtherMergeEntry ? join : refill);
        }

        builder.emitOpBinaryRegReg(position, step, MicroOp::Subtract, variant == Case::WidePosition ? MicroOpBits::B64 : MicroOpBits::B32);
        builder.emitLoadRegMem(start, sp, slot, MicroOpBits::B32);
        const auto load = builder.instructions().lastInstructionRef();
        builder.emitCmpRegReg(position, start, MicroOpBits::B32);
        const auto compare = builder.instructions().lastInstructionRef();
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, join);
        const auto guard = builder.instructions().lastInstructionRef();

        if (variant == Case::OtherRefillEntry)
            builder.placeLabel(refill);
        builder.emitSetCondReg(flags, MicroCond::Overflow);
        const auto flagsRead = builder.instructions().lastInstructionRef();
        if (variant != Case::NoRefillStore)
            builder.emitLoadMemReg(sp, slot, step, MicroOpBits::B32);
        builder.emitLoadMemReg(alias, 0, flags, MicroOpBits::B32);
        const auto aliasedStore = builder.instructions().lastInstructionRef();
        if (variant == Case::RefillJumpsToMerge)
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
        builder.placeLabel(join);
        const auto merge = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegMem(position, sp, variant == Case::DifferentSlot ? slot + 4 : slot, MicroOp::Subtract, MicroOpBits::B32);
        const auto    folded = builder.instructions().lastInstructionRef();
        MicroInstrRef nearbyCompare;
        if (variant == Case::Refill)
        {
            // The neighboring guard's prefix includes the first subtraction,
            // which is no longer present when the first guard is folded.
            const auto nearbyMerge = builder.createLabel();
            builder.emitCmpRegReg(position, start, MicroOpBits::B32);
            nearbyCompare = builder.instructions().lastInstructionRef();
            builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, nearbyMerge);
            builder.emitLoadMemReg(sp, slot, step, MicroOpBits::B32);
            builder.placeLabel(nearbyMerge);
            builder.emitOpBinaryRegMem(position, sp, slot, MicroOp::Subtract, MicroOpBits::B32);
        }
        builder.emitOpBinaryRegImm(step, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, top);
        builder.emitLoadRegReg(conv.intReturn, position, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder));

        const auto& storage   = builder.instructions();
        const auto& operands  = builder.operands();
        const auto* oldCmp    = storage.ptr(compare);
        const auto* oldFolded = storage.ptr(folded);
        if (variant != Case::Refill)
        {
            if (!oldCmp || oldCmp->op != MicroInstrOpcode::CmpRegReg || !oldFolded || oldFolded->op != MicroInstrOpcode::OpBinaryRegMem)
                return Result::Error;
            continue;
        }

        const auto* nearby = storage.ptr(nearbyCompare);
        if (!nearby || nearby->op != MicroInstrOpcode::CmpRegReg)
            return Result::Error;
        if ((oldCmp && oldCmp->op == MicroInstrOpcode::CmpRegReg) || (oldFolded && oldFolded->op == MicroInstrOpcode::OpBinaryRegMem))
            return Result::Error;
        const auto hotSub = storage.findNextInstructionRef(load);
        if (storage.findNextInstructionRef(hotSub) != guard)
            return Result::Error;
        const auto* hot    = storage.ptr(hotSub);
        const auto* hotOps = hot && hot->op == MicroInstrOpcode::OpBinaryRegReg ? hot->ops(operands) : nullptr;
        if (!hotOps || hotOps[0].reg != position || hotOps[1].reg != start || hotOps[2].opBits != MicroOpBits::B32 || hotOps[3].microOp != MicroOp::Subtract)
            return Result::Error;

        const auto recovery = storage.findNextInstructionRef(guard);
        if (storage.findNextInstructionRef(recovery) != flagsRead)
            return Result::Error;
        const auto* lea    = storage.ptr(recovery);
        const auto* leaOps = lea && lea->op == MicroInstrOpcode::LoadAddrAmcRegMem ? lea->ops(operands) : nullptr;
        if (!leaOps || leaOps[0].reg != position || leaOps[1].reg != position || leaOps[2].reg != start ||
            leaOps[3].opBits != MicroOpBits::B32 || leaOps[4].opBits != MicroOpBits::B64 || leaOps[5].valueU64 != 1 || leaOps[6].valueU64 != 0)
            return Result::Error;

        const auto coldSub = storage.findNextInstructionRef(aliasedStore);
        if (storage.findNextInstructionRef(coldSub) != merge)
            return Result::Error;
        const auto* cold    = storage.ptr(coldSub);
        const auto* coldOps = cold && cold->op == MicroInstrOpcode::OpBinaryRegMem ? cold->ops(operands) : nullptr;
        if (!coldOps || coldOps[0].reg != position || coldOps[1].reg != sp || coldOps[2].opBits != MicroOpBits::B32 ||
            coldOps[3].microOp != MicroOp::Subtract || coldOps[4].valueU64 != slot)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A copied stack base and the stack pointer can address the same slot.
SWC_TEST_BEGIN(PostRALoopHoist_CopiedStackBaseMustAliasStackPointer)
{
    for (const bool loadFromStack : {false, true})
    {
        const CallConv& conv  = CallConv::get(CallConvKind::Swag);
        const MicroReg  sp    = conv.stackPointer;
        const MicroReg  local = conv.intPersistentRegs[0];
        const MicroReg  value = conv.intTransientRegs[3];
        const MicroReg  count = conv.intTransientRegs[4];
        MicroBuilder    builder(ctx);

        const MicroLabelRef top = builder.createLabel();
        builder.emitLoadRegReg(local, sp, MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitLoadRegMem(value, loadFromStack ? sp : local, 0x40, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(count, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(loadFromStack ? local : sp, 0x40, count, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
        builder.emitRet();

        SWC_RESULT(runPostRaLoopHoistPass(builder));
        if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) <
            Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A pointer derived from the local base can also reach stack-pointer slots.
SWC_TEST_BEGIN(PostRALoopHoist_DerivedLocalPointerMayAliasStackSlot)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  local = conv.intPersistentRegs[0];
    const MicroReg  other = conv.intTransientRegs[1];
    const MicroReg  value = conv.intTransientRegs[3];
    const MicroReg  count = conv.intTransientRegs[4];
    MicroBuilder    builder(ctx);
    const auto      top = builder.createLabel();
    builder.emitLoadRegReg(local, sp, MicroOpBits::B64);
    builder.emitLoadRegReg(other, local, MicroOpBits::B64);
    builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(count, value, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(other, 0x40, count, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();
    SWC_RESULT(runPostRaLoopHoistPass(builder));
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) <
        Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A carried slot cannot be promoted across another base that may name it.
SWC_TEST_BEGIN(PostRALoopHoist_CarriedSlotMustAliasCopiedStackBase)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  local = conv.intPersistentRegs[0];
    const MicroReg  value = conv.intTransientRegs[3];
    const MicroReg  count = conv.intTransientRegs[4];
    MicroBuilder    builder(ctx);
    const auto      top = builder.createLabel();
    builder.emitLoadRegReg(local, sp, MicroOpBits::B64);
    builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(top);
    builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x40, value, MicroOpBits::B64);
    builder.emitLoadMemReg(local, 0x40, count, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
    builder.emitRet();
    SWC_RESULT(runPostRaLoopHoistPass(builder));
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) <
        Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An escape after a loop is harmless only when it cannot reach the loop and
// the access is within an entry-relative private spill, not just its raw offset.
SWC_TEST_BEGIN(PostRALoopHoist_SpillBeforeStackEscape)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    for (uint32_t mode = 0; mode < 5; ++mode)
    {
        const MicroReg sp      = conv.stackPointer;
        const MicroReg pointer = conv.intTransientRegs[1];
        const MicroReg value   = conv.intTransientRegs[3];
        const MicroReg count   = conv.intTransientRegs[4];
        const MicroReg address = conv.intTransientRegs[5];
        MicroBuilder   builder(ctx);
        const auto     top = builder.createLabel();
        builder.emitLoadRegImm(pointer, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        if (mode == 1)
            builder.emitLoadAddressRegMem(address, sp, 0x80, MicroOpBits::B64);
        if (mode == 4)
            builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(count, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(pointer, 0, count, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, top);
        builder.emitLoadAddressRegMem(address, sp, 0x80, MicroOpBits::B64);
        if (mode == 2)
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, top);
        builder.emitRet();
        const int64_t spillEnd = mode == 3 ? 0x44 : 0x48;
        SWC_RESULT(runPostRaLoopHoistPass(builder, 0x40, 0x48, MicroReg::invalid(), 0, 0x40, spillEnd));
        const bool hoisted = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) <
                             Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        if (hoisted != (mode == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A floating reload can use an idle integer register only when every stack
// write is disjoint after both frame bases are expressed in the same space.
SWC_TEST_BEGIN(PostRALoopHoist_FloatReloadAcrossStackBases)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t mode = 0; mode < 5; ++mode)
        {
            const MicroReg sp      = conv.stackPointer;
            const MicroReg local   = conv.intPersistentRegs[0];
            const MicroReg scratch = conv.intTransientRegs[0];
            const MicroReg count   = conv.intTransientRegs[1];
            const MicroReg value   = conv.floatTransientRegs[0];
            MicroBuilder   builder(ctx);
            const auto     top = builder.createLabel();
            builder.emitLoadRegReg(local, sp, MicroOpBits::B64);
            builder.emitLoadRegReg(scratch, sp, MicroOpBits::B64);
            builder.emitLoadRegImm(scratch, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            if (mode == 2 || mode == 3)
                builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.placeLabel(top);
            builder.emitLoadRegMem(value, local, 0x40, bits);
            builder.emitClearReg(value, MicroOpBits::B128);
            builder.emitLoadRegMem(value, sp, mode == 2 || mode == 3 ? 0x50 : 0x40, bits);
            builder.emitClearReg(value, MicroOpBits::B128);
            if (mode == 4)
                for (const MicroReg reg : conv.intTransientRegs)
                    builder.emitOpBinaryRegReg(count, reg, MicroOp::Add, MicroOpBits::B64);
            builder.emitLoadMemReg(sp, mode == 1 ? 0x40 : mode == 3 ? 0x50
                                                                    : 0x80,
                                   count, bits);
            builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
            if (mode == 2 || mode == 3)
                builder.emitOpBinaryRegImm(sp, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitPop(local);
            builder.emitRet();

            SWC_RESULT(runPostRaLoopHoistPass(builder));
            const bool cached    = mode == 0 || mode == 2;
            uint32_t   loads     = 0;
            uint32_t   transfers = 0;
            bool       inLoop    = false;
            for (const auto& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::Label)
                    inLoop = true;
                if (inst.op == MicroInstrOpcode::LoadRegMem)
                {
                    ++loads;
                    if (cached && (inLoop || !ops[0].reg.isInt()))
                        return Result::Error;
                }
                if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == value && ops[1].reg.isInt())
                    ++transfers;
            }
            if (loads != (cached ? 1u : 2u) || transfers != (cached ? 2u : 0u))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A bypassed or partial stack copy is not a proven frame base.
SWC_TEST_BEGIN(PostRALoopHoist_StackCopyMustDominateUses)
{
    for (const bool partial : {false, true})
    {
        const CallConv& conv  = CallConv::get(CallConvKind::Swag);
        const MicroReg  local = conv.intPersistentRegs[0];
        const MicroReg  count = conv.intTransientRegs[1];
        const MicroReg  value = conv.floatTransientRegs[0];
        MicroBuilder    builder(ctx);
        const auto      skip = builder.createLabel();
        const auto      top  = builder.createLabel();
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        if (!partial)
        {
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
        }
        builder.emitLoadRegReg(local, conv.stackPointer, partial ? MicroOpBits::B32 : MicroOpBits::B64);
        if (!partial)
            builder.placeLabel(skip);
        builder.placeLabel(top);
        builder.emitLoadRegMem(value, local, 0x40, MicroOpBits::B64);
        builder.emitClearReg(value, MicroOpBits::B128);
        builder.emitLoadRegMem(value, local, 0x40, MicroOpBits::B64);
        builder.emitClearReg(value, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, top);
        builder.emitRet();
        SWC_RESULT(runPostRaLoopHoistPass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Execute the transformed cross-bank loads on arbitrary bit patterns.
SWC_TEST_BEGIN(PostRALoopHoist_FloatReloadCachePreservesBits)
{
    const CallConv& conv  = CallConv::get(CallConvKind::Swag);
    const MicroReg  arg   = CallConv::get(CallConvKind::C).intArgRegs[0];
    const MicroReg  sp    = conv.stackPointer;
    const MicroReg  local = conv.intPersistentRegs[0];
    const MicroReg  count = conv.intTransientRegs[2];
    const MicroReg  data  = conv.intTransientRegs[3];
    const MicroReg  value = conv.floatTransientRegs[0];
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint64_t input : {0ull, 0xFEDCBA9876543210ull, 0x7FF8000000000001ull})
        {
            for (const bool optimize : {false, true})
            {
                uint64_t     values[2] = {input, 0};
                MicroBuilder builder(ctx);
                const auto   top = builder.createLabel();
                builder.emitPush(local);
                builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.emitLoadRegReg(local, sp, MicroOpBits::B64);
                builder.emitLoadRegMem(data, arg, 0, bits);
                builder.emitLoadMemReg(sp, 0x20, data, bits);
                builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
                builder.placeLabel(top);
                builder.emitLoadRegMem(value, local, 0x20, bits);
                builder.emitLoadRegReg(data, value, bits);
                builder.emitClearReg(value, MicroOpBits::B128);
                builder.emitLoadRegMem(value, sp, 0x20, bits);
                builder.emitLoadRegReg(data, value, bits);
                builder.emitLoadMemReg(arg, 8, data, MicroOpBits::B64);
                builder.emitClearReg(value, MicroOpBits::B128);
                builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitCmpRegImm(count, ApInt(3, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, top);
                builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitPop(local);
                builder.emitRet();
                if (optimize)
                {
                    X64Encoder encoder(ctx);
                    SWC_RESULT(Backend::Unittest::runMicroPass<MicroPostRaLoopHoistPass>(builder, &encoder, CallConvKind::Swag));
                }
                if (optimize)
                {
                    uint32_t transfers = 0;
                    for (const MicroInstr& inst : builder.instructions().view())
                    {
                        const auto* ops = inst.ops(builder.operands());
                        if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == value && ops[1].reg.isInt())
                            ++transfers;
                    }
                    if (transfers != 2)
                        return Result::Error;
                }
                SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
                const uint64_t expected = bits == MicroOpBits::B32 ? static_cast<uint32_t>(input) : input;
                if (values[1] != expected)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A spill cache may cross another stack-derived base only when its accesses
// are proven disjoint from the entry-relative spill slot.
SWC_TEST_BEGIN(PostRALoopHoist_SpillCacheMustRespectOtherFrameBase)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        const MicroReg sp      = conv.stackPointer;
        const MicroReg pointer = mode == 3 ? conv.framePointer : conv.intTransientRegs[1];
        const MicroReg value   = conv.intTransientRegs[3];
        const MicroReg count   = conv.intTransientRegs[4];
        MicroBuilder   builder(ctx);
        const auto     top = builder.createLabel();
        builder.emitLoadRegReg(pointer, sp, MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(count, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(pointer, mode == 0 ? 0x80 : mode == 2 ? 0x44
                                                                     : 0x40,
                               count, mode == 2 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitLoadRegMem(value, sp, 0x40, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(count, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, top);
        builder.emitRet();
        SWC_RESULT(runPostRaLoopHoistPass(builder, 0x40, 0x48));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != (mode ? 2u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The allocator materializes a wide multiplier at each reader inside a loop.
// A register the loop never touches carries it from the preheader instead;
// a three-operand shift reads its constant count the same way. With every
// transient register busy, only a register the prologue saves can take a
// constant, and a reader past a join keeps its own load.
SWC_TEST_BEGIN(PostRALoopHoist_LoopConstantMovesToFreeRegister)
{
    constexpr uint64_t multiplier = 0xC6A4A7935BD1E995ull;
    constexpr uint64_t shift      = 47;
    const MicroReg     arg        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg acc        = MicroReg::intReg(0);
    constexpr MicroReg saved      = MicroReg::intReg(1);
    constexpr MicroReg count      = MicroReg::intReg(3);
    constexpr MicroReg factor     = MicroReg::intReg(10);
    constexpr MicroReg bits       = MicroReg::intReg(9);
    // Every register the loop may use for the hoisted constant is busy, including the System V
    // argument register that the Swag convention treats as volatile on Linux.
    SmallVector<MicroReg> busy{MicroReg::intReg(2), MicroReg::intReg(8), MicroReg::intReg(11)};
    if (!CallConv::swag().isIntPersistentReg(MicroReg::intReg(6)))
        busy.push_back(MicroReg::intReg(6));
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        uint64_t     values[2] = {0x0123456789ABCDEFull, 0};
        MicroBuilder builder(ctx);
        const auto   top  = builder.createLabel();
        const auto   join = builder.createLabel();
        if (mode == 2)
            builder.emitPush(saved);
        builder.emitLoadRegMem(acc, arg, 0, MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(top);
        builder.emitLoadRegImm(factor, ApInt(multiplier, 64), MicroOpBits::B64);
        if (mode == 3)
        {
            // The join reached with another value in the factor register.
            builder.emitCmpRegImm(count, ApInt(1, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, join);
            builder.emitLoadRegImm(factor, ApInt(multiplier, 64), MicroOpBits::B64);
            builder.placeLabel(join);
        }
        builder.emitOpBinaryRegReg(acc, factor, MicroOp::MultiplySigned, MicroOpBits::B64);
        builder.emitLoadRegImm(bits, ApInt(shift, 64), MicroOpBits::B32);
        builder.emitOpBinaryRegRegReg(bits, acc, bits, MicroOp::ShiftRight, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(acc, bits, MicroOp::Xor, MicroOpBits::B64);
        builder.emitLoadRegImm(factor, ApInt(multiplier, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegReg(acc, factor, MicroOp::MultiplySigned, MicroOpBits::B64);
        if (mode == 1 || mode == 2)
        {
            for (const MicroReg reg : busy)
            {
                if (reg == arg)
                    continue;
                builder.emitOpBinaryRegImm(reg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            }
        }
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, top);
        builder.emitLoadMemReg(arg, 8, acc, MicroOpBits::B64);
        if (mode == 2)
            builder.emitPop(saved);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroPostRaLoopHoistPass>(builder, &encoder, CallConvKind::Swag));

        // Constant loads left after the loop label, by value.
        uint32_t loopMultipliers = 0;
        uint32_t loopShifts      = 0;
        bool     inLoop          = false;
        bool     savedReads      = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Label)
                inLoop = true;
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[1].reg == saved)
                savedReads = true;
            if (!inLoop || inst.op != MicroInstrOpcode::LoadRegImm)
                continue;
            if (ops[2].valueU64 == multiplier)
                ++loopMultipliers;
            else if (ops[2].valueU64 == shift)
                ++loopShifts;
        }

        // Without a free register the second load still reads the first one's
        // register; past the join only the hoisted register and that one remain.
        const uint32_t expectedMultipliers = mode == 1 || mode == 3 ? 1 : 0;
        // Once the saved register carries the multiplier, the register its
        // loads used is free for the shift count.
        const uint32_t expectedShifts = mode == 1 ? 1 : 0;
        if (loopMultipliers != expectedMultipliers || loopShifts != expectedShifts || savedReads != (mode == 2))
            return Result::Error;

        SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
        uint64_t expected = 0x0123456789ABCDEFull;
        for (uint32_t i = 0; i < 3; ++i)
        {
            expected *= multiplier;
            expected ^= expected >> shift;
            expected *= multiplier;
        }
        if (values[1] != expected)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A constant load whose value a register holds on every path reads that
// register instead; a load into the register already holding the value goes.
// A path that arrives without the value, or a redefinition of the holder
// before the reader, keeps the load.
SWC_TEST_BEGIN(PostRALoopHoist_HeldConstantReplacesLaterLoad)
{
    constexpr uint64_t multiplier = 0xC6A4A7935BD1E995ull;
    const MicroReg     arg        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg acc        = MicroReg::intReg(0);
    constexpr MicroReg holder     = MicroReg::intReg(10);
    constexpr MicroReg other      = MicroReg::intReg(9);
    constexpr MicroReg flag       = MicroReg::intReg(3);
    for (uint32_t mode = 0; mode < 4; ++mode)
    {
        for (const uint64_t input : {0ull, 1ull})
        {
            uint64_t      values[2] = {input, 0};
            MicroBuilder  builder(ctx);
            MicroLabelRef skip;
            if (mode == 2)
                skip = builder.createLabel();
            builder.emitLoadRegMem(flag, arg, 0, MicroOpBits::B64);
            builder.emitLoadRegReg(acc, flag, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(acc, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
            if (mode == 2)
            {
                // Only one path loads the value before the join.
                builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skip);
            }
            builder.emitLoadRegImm(holder, ApInt(multiplier, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegReg(acc, holder, MicroOp::MultiplySigned, MicroOpBits::B64);
            if (mode == 2)
                builder.placeLabel(skip);
            if (mode == 3)
                builder.emitOpBinaryRegImm(holder, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            const MicroReg reload = mode == 1 ? holder : other;
            builder.emitLoadRegImm(reload, ApInt(multiplier, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegReg(acc, reload, MicroOp::MultiplySigned, MicroOpBits::B64);
            builder.emitLoadMemReg(arg, 8, acc, MicroOpBits::B64);
            builder.emitRet();

            X64Encoder encoder(ctx);
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroPostRaLoopHoistPass>(builder, &encoder, CallConvKind::Swag));

            uint32_t loads   = 0;
            uint32_t readers = 0;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::LoadRegImm && ops[2].valueU64 == multiplier)
                    ++loads;
                if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[1].reg == holder)
                    ++readers;
            }
            const bool forwarded = mode == 0 || mode == 1;
            if (loads != (forwarded ? 1u : 2u) || (forwarded && readers != 2))
                return Result::Error;

            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));
            uint64_t expected = input + 3;
            if (mode != 2 || input)
                expected *= multiplier;
            expected *= multiplier;
            if (values[1] != expected)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// The loop reloads the constant at its head and again at the end of its body,
// overwriting the register in between. The head reload is redundant only while
// the end one writes the register; redirecting the end one to another register
// that holds the value removes that write. One round used to do both, and every
// trip after the first multiplied by the overwritten value.
SWC_TEST_BEGIN(PostRALoopHoist_HeldConstantKeepsTheReloadItRelies)
{
    constexpr uint64_t multiplier = 0x100000001B3ull;
    const MicroReg     arg        = CallConv::get(CallConvKind::C).intArgRegs[0];
    constexpr MicroReg acc        = MicroReg::intReg(0);
    constexpr MicroReg holder     = MicroReg::intReg(10);
    constexpr MicroReg other      = MicroReg::intReg(9);
    constexpr MicroReg counter    = MicroReg::intReg(11);
    constexpr uint64_t input      = 5;

    uint64_t      values[2] = {input, 0};
    MicroBuilder  builder(ctx);
    MicroLabelRef top = builder.createLabel();
    builder.emitLoadRegImm(acc, ApInt(1, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(holder, ApInt(multiplier, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
    builder.placeLabel(top);

    // Every other free register is busy, so no fresh one can carry the value.
    for (const MicroReg reg : CallConv::get(CallConvKind::Swag).intTransientRegs)
    {
        if (reg != acc && reg != holder && reg != other && reg != counter && reg != arg)
            builder.emitLoadRegImm(reg, ApInt(0, 64), MicroOpBits::B64);
    }

    builder.emitOpBinaryRegImm(acc, ApInt(13, 64), MicroOp::Xor, MicroOpBits::B64);
    builder.emitLoadRegImm(holder, ApInt(multiplier, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(acc, holder, MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitLoadRegMem(holder, arg, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(acc, holder, MicroOp::Xor, MicroOpBits::B64);
    builder.emitLoadRegImm(other, ApInt(multiplier, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(acc, other, MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitLoadRegMem(holder, arg, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(acc, holder, MicroOp::Xor, MicroOpBits::B64);
    builder.emitLoadRegImm(holder, ApInt(multiplier, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(acc, holder, MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, top);
    builder.emitLoadMemReg(arg, 8, acc, MicroOpBits::B64);
    builder.emitRet();

    X64Encoder encoder(ctx);
    SWC_RESULT(Backend::Unittest::runMicroPass<MicroPostRaLoopHoistPass>(builder, &encoder, CallConvKind::Swag));
    SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values));

    uint64_t expected = 1;
    for (uint32_t trip = 0; trip < 3; ++trip)
    {
        expected = ((expected ^ 13) * multiplier ^ input) * multiplier;
        expected = (expected ^ input) * multiplier;
    }

    return values[1] == expected ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.DeadCodeElimination.h"
#include "Backend/Micro/Passes/Pass.FrameCompact.h"
#include "Backend/Micro/Passes/Pass.StackAdjustNormalize.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // The register the code generator names for its locals, as MachineCode::emit passes it.
    constexpr MicroReg K_FRAME = MicroReg::virtualIntReg(1);

    struct FrameLocal
    {
        SymbolVariable symbol{nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero};
        uint32_t       offset = 0;
        uint32_t       size   = 0;
    };

    // A lowered function whose locals sit at the given offsets in a frame of 'frameSize' bytes.
    void declareLocals(TaskContext& ctx, SymbolFunction& function, std::span<FrameLocal> locals, uint32_t frameSize)
    {
        for (FrameLocal& local : locals)
        {
            local.symbol.setTypeRef(ctx.typeMgr().typeU64());
            local.symbol.addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
            local.symbol.setCodeGenLocalSize(local.size);
            function.addLocalVariable(ctx, &local.symbol);
            local.symbol.setOffset(local.offset);
        }
        function.setDebugStackFrameSize(frameSize);
    }

    Result runFrameCompactPass(MicroBuilder& builder, const SymbolFunction& function, const bool keepLocalStackBase = false)
    {
        MicroFrameCompactPass pass;
        MicroPassManager      passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind             = CallConvKind::Swag;
        passContext.sanitizerFunction        = &function;
        passContext.debugStackBaseVirtualReg = K_FRAME;
        passContext.keepLocalStackBase       = keepLocalStackBase;
        return builder.runPasses(passManager, nullptr, passContext);
    }

    // The displacement of a memory-form instruction, or the immediate of a stack adjustment.
    uint64_t displacementOf(MicroBuilder& builder, const MicroInstrRef ref)
    {
        const MicroInstr&    inst  = *builder.instructions().ptr(ref);
        const MicroInstrDef& info  = MicroInstr::info(inst.op);
        const uint8_t        index = inst.op == MicroInstrOpcode::OpBinaryRegImm ? 3 : info.memOffsetOperandIndex;
        return inst.ops(builder.operands())[index].valueU64;
    }

    MicroInstrRef emitFrameEntry(MicroBuilder& builder, const uint64_t frameSize)
    {
        const MicroReg sp = CallConv::get(CallConvKind::Swag).stackPointer;
        builder.emitOpBinaryRegImm(sp, ApInt(frameSize, 64), MicroOp::Subtract, MicroOpBits::B64);
        const MicroInstrRef entryRef = builder.instructions().lastInstructionRef();
        builder.emitLoadAddressRegMem(K_FRAME, sp, 0, MicroOpBits::B64);
        return entryRef;
    }

    // The entry subtract alone: the base definition went with the last local it addressed.
    MicroInstrRef emitBaselessFrameEntry(MicroBuilder& builder, const uint64_t frameSize)
    {
        const MicroReg sp = CallConv::get(CallConvKind::Swag).stackPointer;
        builder.emitOpBinaryRegImm(sp, ApInt(frameSize, 64), MicroOp::Subtract, MicroOpBits::B64);
        return builder.instructions().lastInstructionRef();
    }

    // The stack-pointer adjustments left in the body, in order.
    SmallVector<uint64_t> stackAdjustments(MicroBuilder& builder)
    {
        const MicroReg        sp = CallConv::get(CallConvKind::Swag).stackPointer;
        SmallVector<uint64_t> result;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == sp)
                result.push_back(ops[3].valueU64);
        }
        return result;
    }

    MicroInstrRef emitFrameExit(MicroBuilder& builder, const uint64_t frameSize)
    {
        const MicroReg sp = CallConv::get(CallConvKind::Swag).stackPointer;
        builder.emitOpBinaryRegImm(sp, ApInt(frameSize, 64), MicroOp::Add, MicroOpBits::B64);
        const MicroInstrRef releaseRef = builder.instructions().lastInstructionRef();
        builder.emitRet();
        return releaseRef;
    }
}

// A local nothing reaches any more leaves the frame: the others close up, busiest first,
// every displacement follows, and the entry subtract and release shrink together.
SWC_TEST_BEGIN(FrameCompact_DeadObjectsRemoved)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 3> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x10, .size = 16}, FrameLocal{.offset = 0x20, .size = 8}};
    declareLocals(ctx, function, locals, 0x30);

    constexpr MicroReg  address = MicroReg::virtualIntReg(2);
    constexpr MicroReg  value   = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x30);
    builder.emitLoadAddressRegMem(address, K_FRAME, 0x0, MicroOpBits::B64);
    const MicroInstrRef addressRef = builder.instructions().lastInstructionRef();
    builder.emitCmpRegImm(address, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadMemImm(K_FRAME, 0x20, ApInt(7, 64), MicroOpBits::B64);
    const MicroInstrRef storeRef = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, K_FRAME, 0x20, MicroOpBits::B64);
    const MicroInstrRef loadRef    = builder.instructions().lastInstructionRef();
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x30);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x10 || displacementOf(builder, releaseRef) != 0x10)
        return Result::Error;
    if (displacementOf(builder, addressRef) != 0x8)
        return Result::Error;
    if (displacementOf(builder, storeRef) != 0x0 || displacementOf(builder, loadRef) != 0x0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A packed access covering two locals cannot be mapped to one object: the frame stays as lowered.
SWC_TEST_BEGIN(FrameCompact_StraddlingAccessKeepsFrame)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 3> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x8, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    constexpr MicroReg  vector = MicroReg::virtualFloatReg(1);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
    builder.emitLoadMemReg(K_FRAME, 0x0, vector, MicroOpBits::B128);
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x20 || displacementOf(builder, releaseRef) != 0x20)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An indexed frame access can reach neighboring locals, so compaction cannot move their slots.
SWC_TEST_BEGIN(FrameCompact_DynamicFrameIndexKeepsFrame)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 16}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    constexpr MicroReg  index = MicroReg::virtualIntReg(2);
    constexpr MicroReg  value = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
    builder.emitLoadRegImm(index, ApInt(2, 64), MicroOpBits::B64);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B64, K_FRAME, index, 8, 0, MicroOpBits::B64);
    const MicroInstrRef loadRef    = builder.instructions().lastInstructionRef();
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x20 || displacementOf(builder, releaseRef) != 0x20)
        return Result::Error;
    if (builder.instructions().ptr(loadRef)->op != MicroInstrOpcode::LoadAmcRegMem)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An indexed local address can cross into another frame region, even when the first two
// elements share the same region.
SWC_TEST_BEGIN(FrameCompact_DynamicTrackedIndexKeepsFrame)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 16}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    constexpr MicroReg  address = MicroReg::virtualIntReg(2);
    constexpr MicroReg  index   = MicroReg::virtualIntReg(3);
    constexpr MicroReg  value   = MicroReg::virtualIntReg(4);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
    builder.emitLoadAddressRegMem(address, K_FRAME, 0x0, MicroOpBits::B64);
    builder.emitLoadRegImm(index, ApInt(2, 64), MicroOpBits::B64);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B64, address, index, 8, 0, MicroOpBits::B64);
    const MicroInstrRef loadRef    = builder.instructions().lastInstructionRef();
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x20 || displacementOf(builder, releaseRef) != 0x20)
        return Result::Error;
    if (builder.instructions().ptr(loadRef)->op != MicroInstrOpcode::LoadAmcRegMem)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Outgoing argument slots below the frame keep their stack-pointer displacement; a local
// read through the moved stack pointer follows its object.
SWC_TEST_BEGIN(FrameCompact_CallAreaBelowFrameStays)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    const MicroReg      sp    = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg  value = MicroReg::virtualIntReg(2);
    constexpr MicroReg  other = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
    builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(sp, ApInt(0x20, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x8, value, MicroOpBits::B64);
    const MicroInstrRef argumentRef = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(other, sp, 0x30, MicroOpBits::B64);
    const MicroInstrRef localRef = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(sp, ApInt(0x20, 64), MicroOp::Add, MicroOpBits::B64);
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x10 || displacementOf(builder, releaseRef) != 0x10)
        return Result::Error;
    if (displacementOf(builder, argumentRef) != 0x8)
        return Result::Error;
    if (displacementOf(builder, localRef) != 0x20)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An incoming stack argument sits above the locals: its displacement from the base
// follows the frame size.
SWC_TEST_BEGIN(FrameCompact_IncomingArgumentFollowsFrameSize)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    constexpr MicroReg  value    = MicroReg::virtualIntReg(2);
    constexpr MicroReg  argument = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
    builder.emitLoadRegMem(argument, K_FRAME, 0x28, MicroOpBits::B64);
    const MicroInstrRef argumentRef = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(K_FRAME, 0x10, argument, MicroOpBits::B64);
    const MicroInstrRef storeRef = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, K_FRAME, 0x10, MicroOpBits::B64);
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x10 || displacementOf(builder, releaseRef) != 0x10)
        return Result::Error;
    if (displacementOf(builder, argumentRef) != 0x18)
        return Result::Error;
    if (displacementOf(builder, storeRef) != 0x0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A frame address redefined by register arithmetic no longer names an object: nothing moves.
SWC_TEST_BEGIN(FrameCompact_AddressArithmeticKeepsFrame)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    constexpr MicroReg  address = MicroReg::virtualIntReg(2);
    constexpr MicroReg  index   = MicroReg::virtualIntReg(3);
    constexpr MicroReg  value   = MicroReg::virtualIntReg(4);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
    builder.emitLoadAddressRegMem(address, K_FRAME, 0x10, MicroOpBits::B64);
    builder.emitLoadRegImm(index, ApInt(8, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(address, index, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegMem(value, address, 0x0, MicroOpBits::B64);
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x20 || displacementOf(builder, releaseRef) != 0x20)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A frame address passed as a plain copy of the base pins the first object; the dead
// local behind it still leaves and the later one moves down.
SWC_TEST_BEGIN(FrameCompact_BaseCopyPinsFirstObject)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 3> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x8, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    constexpr MicroReg  address = MicroReg::virtualIntReg(2);
    constexpr MicroReg  value   = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
    builder.emitLoadRegReg(address, K_FRAME, MicroOpBits::B64);
    builder.emitCmpRegImm(address, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(value, K_FRAME, 0x10, MicroOpBits::B64);
    const MicroInstrRef loadRef    = builder.instructions().lastInstructionRef();
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x10 || displacementOf(builder, releaseRef) != 0x10)
        return Result::Error;
    if (displacementOf(builder, loadRef) != 0x8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The locals with the most accesses per byte come first, whatever their original order.
// Two locals that share a boundary address keep their spacing.
SWC_TEST_BEGIN(FrameCompact_DenseObjectsComeFirst)
{
    for (const bool sharedBoundary : {false, true})
    {
        SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 0x100}, FrameLocal{.offset = 0x100, .size = 8}};
        declareLocals(ctx, function, locals, 0x110);

        constexpr MicroReg  value = MicroReg::virtualIntReg(2);
        MicroBuilder        builder(ctx);
        const MicroInstrRef entryRef = emitFrameEntry(builder, 0x110);
        builder.emitLoadMemImm(K_FRAME, 0x40, ApInt(1, 64), MicroOpBits::B64);
        const MicroInstrRef largeRef = builder.instructions().lastInstructionRef();
        if (sharedBoundary)
        {
            builder.emitLoadAddressRegMem(value, K_FRAME, 0x100, MicroOpBits::B64);
            builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
        }
        builder.emitLoadMemImm(K_FRAME, 0x100, ApInt(7, 64), MicroOpBits::B64);
        const MicroInstrRef smallRef   = builder.instructions().lastInstructionRef();
        const MicroInstrRef releaseRef = emitFrameExit(builder, 0x110);

        SWC_RESULT(runFrameCompactPass(builder, function));
        if (displacementOf(builder, entryRef) != 0x110 || displacementOf(builder, releaseRef) != 0x110)
            return Result::Error;
        if (displacementOf(builder, smallRef) != (sharedBoundary ? 0x100 : 0x0) || displacementOf(builder, largeRef) != (sharedBoundary ? 0x40 : 0x48))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An address formed at the start of a local may be the end of the local before it. When
// that one survives, the two stay adjacent; when it is dead, the address follows its local.
SWC_TEST_BEGIN(FrameCompact_BoundaryAddressFollowsLivePredecessor)
{
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        const bool                predecessorLive = variant == 0;
        SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        std::array<FrameLocal, 3> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x8, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}};
        declareLocals(ctx, function, locals, 0x20);

        constexpr MicroReg  address = MicroReg::virtualIntReg(2);
        constexpr MicroReg  value   = MicroReg::virtualIntReg(3);
        MicroBuilder        builder(ctx);
        const MicroInstrRef entryRef = emitFrameEntry(builder, 0x20);
        if (predecessorLive)
            builder.emitLoadMemImm(K_FRAME, 0x0, ApInt(1, 64), MicroOpBits::B64);
        builder.emitLoadAddressRegMem(address, K_FRAME, 0x8, MicroOpBits::B64);
        const MicroInstrRef addressRef = builder.instructions().lastInstructionRef();
        builder.emitCmpRegImm(address, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(value, K_FRAME, 0x8, MicroOpBits::B64);
        const MicroInstrRef releaseRef = emitFrameExit(builder, 0x20);

        SWC_RESULT(runFrameCompactPass(builder, function));
        const uint64_t expectedAddress = predecessorLive ? 0x8 : 0x0;
        if (displacementOf(builder, entryRef) != 0x10 || displacementOf(builder, releaseRef) != 0x10)
            return Result::Error;
        if (displacementOf(builder, addressRef) != expectedAddress)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Several inlined expansions whose locals all became registers: the base definition is
// dead, nothing addresses the frame any more, and the entry subtract and its release go.
SWC_TEST_BEGIN(FrameCompact_PromotedExpansionsLeaveNoFrame)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 4> locals = {FrameLocal{.offset = 0x0, .size = 32}, FrameLocal{.offset = 0x20, .size = 32}, FrameLocal{.offset = 0x40, .size = 8}, FrameLocal{.offset = 0x50, .size = 32}};
    declareLocals(ctx, function, locals, 0x70);

    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    emitBaselessFrameEntry(builder, 0x70);
    builder.emitLoadRegImm(left, ApInt(3, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(right, ApInt(4, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(left, right, MicroOp::Add, MicroOpBits::B64);
    emitFrameExit(builder, 0x70);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (!stackAdjustments(builder).empty())
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Without a base, an address formed from the stack pointer still names its object: an
// escaping one keeps its local, and the dead ones around it leave.
SWC_TEST_BEGIN(FrameCompact_BaselessEscapingAddressKeepsObject)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 3> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}, FrameLocal{.offset = 0x20, .size = 8}};
    declareLocals(ctx, function, locals, 0x30);

    const MicroReg      sp      = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg  address = MicroReg::virtualIntReg(2);
    constexpr MicroReg  target  = MicroReg::virtualIntReg(3);
    MicroBuilder        builder(ctx);
    const MicroInstrRef entryRef = emitBaselessFrameEntry(builder, 0x30);
    builder.emitLoadRegImm(target, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadAddressRegMem(address, sp, 0x10, MicroOpBits::B64);
    const MicroInstrRef addressRef = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(target, 0, address, MicroOpBits::B64);
    const MicroInstrRef releaseRef = emitFrameExit(builder, 0x30);

    SWC_RESULT(runFrameCompactPass(builder, function));
    if (displacementOf(builder, entryRef) != 0x10 || displacementOf(builder, releaseRef) != 0x10)
        return Result::Error;
    if (displacementOf(builder, addressRef) != 0x0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A stack-pointer copy moved by arithmetic may reach any local: the frame stays as lowered.
SWC_TEST_BEGIN(FrameCompact_BaselessAddressArithmeticKeepsFrame)
{
    SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}};
    declareLocals(ctx, function, locals, 0x20);

    const MicroReg     sp      = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg address = MicroReg::virtualIntReg(2);
    constexpr MicroReg index   = MicroReg::virtualIntReg(3);
    constexpr MicroReg target  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);
    emitBaselessFrameEntry(builder, 0x20);
    builder.emitLoadRegImm(target, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(address, sp, MicroOpBits::B64);
    builder.emitLoadRegImm(index, ApInt(0x10, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(address, index, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(target, 0, address, MicroOpBits::B64);
    emitFrameExit(builder, 0x20);

    SWC_RESULT(runFrameCompactPass(builder, function));
    const SmallVector<uint64_t> adjustments = stackAdjustments(builder);
    if (adjustments.size() != 2 || adjustments[0] != 0x20 || adjustments[1] != 0x20)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Debug records locate every local by its lowering offset, and a realigned base sat at an
// unknown displacement inside its padding: either keeps an unaddressed frame as lowered.
SWC_TEST_BEGIN(FrameCompact_BaselessFrameKeptForDebugRecordsAndRealignment)
{
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        const bool                debugRecords = variant == 0;
        const uint64_t            allocation   = debugRecords ? 0x40 : 0x60;
        SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        std::array<FrameLocal, 2> locals = {FrameLocal{.offset = 0x0, .size = 32}, FrameLocal{.offset = 0x20, .size = 32}};
        declareLocals(ctx, function, locals, 0x40);

        constexpr MicroReg value = MicroReg::virtualIntReg(2);
        MicroBuilder       builder(ctx);
        emitBaselessFrameEntry(builder, allocation);
        builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
        emitFrameExit(builder, allocation);

        SWC_RESULT(runFrameCompactPass(builder, function, debugRecords));
        const SmallVector<uint64_t> adjustments = stackAdjustments(builder);
        if (adjustments.size() != 2 || adjustments[0] != allocation || adjustments[1] != allocation)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Normalization merges a call frame into the entry subtract below the locals, and the base
// it rebased above that frame goes dead once its locals become registers. The dead locals
// still leave: the outgoing area keeps the bottom of the frame and its argument offsets
// under the Windows x64 shadow space and under System V, a live local follows its object,
// and the call keeps its stack alignment.
SWC_TEST_BEGIN(FrameCompact_DeadBaseAboveCallFrame)
{
    for (const CallConvKind kind : {CallConvKind::WindowsX64, CallConvKind::SystemVAMD64})
    {
        const bool                windows   = kind == CallConvKind::WindowsX64;
        const uint64_t            callFrame = windows ? 0x28 : 0x18;
        const uint64_t            argument  = windows ? 0x20 : 0x0;
        SymbolFunction            function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        std::array<FrameLocal, 3> locals = {FrameLocal{.offset = 0x0, .size = 8}, FrameLocal{.offset = 0x10, .size = 8}, FrameLocal{.offset = 0x20, .size = 32}};
        declareLocals(ctx, function, locals, 0x40);

        const MicroReg     sp     = CallConv::get(kind).stackPointer;
        constexpr MicroReg value  = MicroReg::virtualIntReg(2);
        constexpr MicroReg loaded = MicroReg::virtualIntReg(3);
        constexpr MicroReg target = MicroReg::virtualIntReg(4);
        constexpr MicroReg callee = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);

        // The lowered shape: the locals' frame, a base nothing reads, a local addressed
        // through the stack pointer, then one call frame with a stack argument.
        builder.emitOpBinaryRegImm(sp, ApInt(0x40, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegReg(K_FRAME, sp, MicroOpBits::B64);
        builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(target, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(callee, ApInt(0x2000, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0x10, value, MicroOpBits::B64);
        builder.emitLoadRegMem(loaded, sp, 0x10, MicroOpBits::B64);
        builder.emitLoadMemReg(target, 0, loaded, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(sp, ApInt(callFrame, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, argument, value, MicroOpBits::B64);
        const MicroInstrRef argumentRef = builder.instructions().lastInstructionRef();
        builder.emitCallReg(callee, kind, 0, 0);
        builder.emitOpBinaryRegImm(sp, ApInt(callFrame, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(sp, ApInt(0x40, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroStackAdjustNormalizePass normalize;
        MicroDeadCodeEliminationPass  deadCode;
        MicroFrameCompactPass         compact;
        MicroPassManager              passManager;
        passManager.addStartPass(normalize);
        passManager.addStartPass(deadCode);
        passManager.addStartPass(compact);

        MicroPassContext passContext;
        passContext.callConvKind             = kind;
        passContext.sanitizerFunction        = &function;
        passContext.debugStackBaseVirtualReg = K_FRAME;
        SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));
        if (passContext.localStackBaseSpOffset != callFrame)
            return Result::Error;

        // Only the live local stays: 0x10 bytes of locals above the call frame.
        const SmallVector<uint64_t> adjustments = stackAdjustments(builder);
        if (adjustments.size() != 2 || adjustments[0] != callFrame + 0x10 || adjustments[1] != callFrame + 0x10)
            return Result::Error;
        if (displacementOf(builder, argumentRef) != argument)
            return Result::Error;

        uint32_t localAccesses = 0;
        for (auto it = builder.instructions().view().begin(), end = builder.instructions().view().end(); it != end; ++it)
        {
            const MicroInstrDef&     info = MicroInstr::info(it->op);
            const MicroInstrOperand* ops  = it->ops(builder.operands());
            if (it.current == argumentRef || !info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) || ops[info.memBaseOperandIndex].reg != sp)
                continue;
            if (ops[info.memOffsetOperandIndex].valueU64 != callFrame)
                return Result::Error;
            ++localAccesses;
        }
        if (localAccesses != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

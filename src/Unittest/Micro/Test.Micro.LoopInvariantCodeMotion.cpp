#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/Passes/Pass.LoopInvariantCodeMotion.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    std::vector<uint8_t> reachableWithoutInstruction(const MicroControlFlowGraph& cfg, const uint32_t excluded, const uint32_t entry = 0)
    {
        std::vector<uint8_t>  reachable(cfg.instructionCount(), 0);
        std::vector<uint32_t> pending;
        if (excluded != entry && entry < reachable.size())
        {
            reachable[entry] = 1;
            pending.push_back(entry);
        }
        while (!pending.empty())
        {
            const uint32_t current = pending.back();
            pending.pop_back();
            for (const uint32_t successor : cfg.successors(current))
            {
                if (successor != excluded && !reachable[successor])
                {
                    reachable[successor] = 1;
                    pending.push_back(successor);
                }
            }
        }
        return reachable;
    }

    // A counted loop reading one word through a pointer parameter. The load
    // is emitted with `emitLoad`, so the same shape can carry a plain or a
    // volatile load.
    template<typename EmitLoad>
    void buildPollingLoop(MicroBuilder& builder, EmitLoad emitLoad)
    {
        constexpr MicroReg rcx   = MicroReg::intReg(2);
        constexpr MicroReg rax   = MicroReg::intReg(0);
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg count = MicroReg::virtualIntReg(2);
        constexpr MicroReg value = MicroReg::virtualIntReg(3);
        constexpr MicroReg acc   = MicroReg::virtualIntReg(4);

        const MicroLabelRef loopLabel = builder.createLabel();
        builder.emitLoadRegReg(base, rcx, MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(acc, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        emitLoad(builder, value, base);
        builder.emitOpBinaryRegReg(acc, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loopLabel);
        builder.emitLoadRegReg(rax, acc, MicroOpBits::B64);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(LICM_HoistsGlobalLoadAcrossReadOnlyCall)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        if (mode != 0)
        {
            AttributeList attributes;
            attributes.addRtFlag(RtAttributeFlagsE::ReadOnly);
            callee.setAttributes(ctx, attributes);
        }

        constexpr MicroReg count = MicroReg::virtualIntReg(1);
        constexpr MicroReg value = MicroReg::virtualIntReg(2);
        constexpr MicroReg sum   = MicroReg::virtualIntReg(3);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadRegMem(value, mode == 2 ? MicroReg::intReg(2) : MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        if (mode != 2)
        {
            MicroRelocation relocation;
            relocation.kind           = MicroRelocation::Kind::GlobalZeroAddress;
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.instructionRef = builder.instructions().lastInstructionRef();
            builder.addRelocation(relocation);
        }
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegReg(sum, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(MicroReg::intReg(0), sum, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_HoistsVectorConstantAcrossCallAndPointerStore)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg base     = MicroReg::virtualIntReg(1);
        constexpr MicroReg count    = MicroReg::virtualIntReg(2);
        constexpr MicroReg constant = MicroReg::virtualFloatReg(1);
        constexpr MicroReg row      = MicroReg::virtualFloatReg(2);
        constexpr MicroReg sum      = MicroReg::virtualFloatReg(3);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadRegMem(constant, MicroReg::instructionPointer(), 0, MicroOpBits::B128);
        if (mode != 2)
        {
            MicroRelocation relocation;
            relocation.kind           = mode == 0 ? MicroRelocation::Kind::ConstantAddress : MicroRelocation::Kind::GlobalInitAddress;
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.instructionRef = builder.instructions().lastInstructionRef();
            if (mode == 0)
            {
                relocation.constantShard  = 0;
                relocation.constantOffset = 0;
            }
            builder.addRelocation(relocation);
        }
        builder.emitLoadVecRegMem(row, base, 0, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(sum, row, constant, MicroOp::VecAdd32, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 0, sum, MicroOpBits::B128);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The length of a by-value slice parameter leaves a loop that stores through another pointer
// and calls. An unmarked address keeps it in the loop, and so does a marked one that escapes.
SWC_TEST_BEGIN(LICM_HoistsImmutableParameterReadAcrossStoreAndCall)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg parameter = MicroReg::virtualIntReg(1);
        constexpr MicroReg output    = MicroReg::virtualIntReg(2);
        constexpr MicroReg count     = MicroReg::virtualIntReg(3);
        constexpr MicroReg length    = MicroReg::virtualIntReg(4);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(parameter, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(output, MicroReg::intReg(3), MicroOpBits::B64);
        if (mode != 1)
            builder.markImmutableStorageBase(parameter);
        if (mode == 2)
            builder.emitLoadMemReg(output, 8, parameter, MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadRegMem(length, parameter, 8, MicroOpBits::B64);
        builder.emitLoadMemReg(output, 0, length, MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(count, length, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A field of a by-value struct parameter is read through an address formed from the
// parameter; that address names the same frozen storage, so the read leaves a loop that
// stores and calls. Modes:
//   0 - the field address is only read through: hoisted.
//   1 - the field address is stored: it escapes, and the base with it, so the read stays.
SWC_TEST_BEGIN(LICM_HoistsImmutableParameterFieldReadThroughItsAddress)
{
    for (const uint32_t mode : {0u, 1u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg parameter = MicroReg::virtualIntReg(1);
        constexpr MicroReg output    = MicroReg::virtualIntReg(2);
        constexpr MicroReg count     = MicroReg::virtualIntReg(3);
        constexpr MicroReg value     = MicroReg::virtualIntReg(4);
        constexpr MicroReg field     = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(parameter, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(output, MicroReg::intReg(3), MicroOpBits::B64);
        builder.markImmutableStorageBase(parameter);
        builder.emitLoadAddressRegMem(field, parameter, 8, MicroOpBits::B64);
        if (mode == 1)
            builder.emitLoadMemReg(output, 8, field, MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadRegMem(value, field, 0, MicroOpBits::B64);
        builder.emitLoadMemReg(output, 0, value, MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(count, value, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A zeroed vector register read by several stores leaves a call-free loop, but stays in a loop
// that calls: the clear is free to repeat, and hoisted it would have to survive every call in
// a callee-saved register.
SWC_TEST_BEGIN(LICM_KeepsZeroingClearInLoopThatCalls)
{
    for (const bool calls : {false, true})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg count = MicroReg::virtualIntReg(2);
        constexpr MicroReg zero  = MicroReg::virtualFloatReg(1);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 0, zero, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 16, zero, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 32, zero, MicroOpBits::B128);
        if (calls)
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(base, ApInt(48, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t clear     = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::ClearReg);
        if (clear == std::numeric_limits<uint32_t>::max() || (clear < loopStart) == calls)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A vector constant read in an arm only some iterations take still leaves the loop: the
// read-only pool cannot fault or change. A mutable global in the same position stays.
SWC_TEST_BEGIN(LICM_HoistsVectorConstantOutOfConditionalArm)
{
    for (const uint32_t mode : {0u, 1u})
    {
        constexpr MicroReg base     = MicroReg::virtualIntReg(1);
        constexpr MicroReg count    = MicroReg::virtualIntReg(2);
        constexpr MicroReg constant = MicroReg::virtualFloatReg(1);
        constexpr MicroReg row      = MicroReg::virtualFloatReg(2);
        constexpr MicroReg sum      = MicroReg::virtualFloatReg(3);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        const auto         skip = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(2, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, skip);
        builder.emitLoadRegMem(constant, MicroReg::instructionPointer(), 0, MicroOpBits::B128);
        MicroRelocation relocation;
        relocation.kind           = mode == 0 ? MicroRelocation::Kind::ConstantAddress : MicroRelocation::Kind::GlobalInitAddress;
        relocation.form           = MicroRelocation::Form::Relative32;
        relocation.instructionRef = builder.instructions().lastInstructionRef();
        if (mode == 0)
        {
            relocation.constantShard  = 0;
            relocation.constantOffset = 0;
        }
        builder.addRelocation(relocation);
        builder.emitLoadVecRegMem(row, base, 0, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(sum, row, constant, MicroOp::VecAdd32, MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 0, sum, MicroOpBits::B128);
        builder.placeLabel(skip);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_HoistsIndexedLoadOnlyAcrossReadOnlyCallWithoutAlias)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        if (mode != 0)
        {
            AttributeList attributes;
            attributes.addRtFlag(RtAttributeFlagsE::ReadOnly);
            callee.setAttributes(ctx, attributes);
        }

        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg index = MicroReg::virtualIntReg(2);
        constexpr MicroReg count = MicroReg::virtualIntReg(3);
        constexpr MicroReg value = MicroReg::virtualIntReg(4);
        constexpr MicroReg sum   = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(1, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitOpBinaryRegReg(sum, value, MicroOp::Add, MicroOpBits::B64);
        if (mode == 2)
            builder.emitLoadAmcMemReg(base, index, 8, 0, MicroOpBits::B64, sum, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(MicroReg::intReg(0), sum, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadAmcRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_HoistsInvariantStructureFieldAcrossReadOnlyCall)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        if (mode != 0)
        {
            AttributeList attributes;
            attributes.addRtFlag(RtAttributeFlagsE::ReadOnly);
            callee.setAttributes(ctx, attributes);
        }

        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg count = MicroReg::virtualIntReg(2);
        constexpr MicroReg value = MicroReg::virtualIntReg(3);
        constexpr MicroReg sum   = MicroReg::virtualIntReg(4);
        constexpr MicroReg item  = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(sum, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::Swag);
        builder.emitLoadRegMem(item, value, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(sum, item, MicroOp::Add, MicroOpBits::B64);
        if (mode == 2)
            builder.emitLoadMemReg(base, 8, sum, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(MicroReg::intReg(0), sum, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroDominators_MatchReachabilityWithANodeRemoved)
{
    constexpr MicroReg  value = MicroReg::virtualIntReg(1);
    MicroBuilder        builder(ctx);
    const MicroLabelRef left  = builder.createLabel();
    const MicroLabelRef right = builder.createLabel();
    const MicroLabelRef join  = builder.createLabel();
    builder.emitLoadRegImm(value, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, right);
    builder.placeLabel(left);
    builder.emitOpBinaryRegImm(value, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
    builder.placeLabel(right);
    builder.emitOpBinaryRegImm(value, ApInt(uint64_t{2}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, left);
    builder.placeLabel(join);
    builder.emitCmpRegImm(value, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, right);
    builder.emitRet();
    builder.emitLoadRegImm(value, ApInt(uint64_t{42}, 64), MicroOpBits::B64);
    builder.emitRet();

    const MicroControlFlowGraph& cfg       = builder.controlFlowGraph();
    const auto                   dom       = MicroPassHelpers::computeInstructionDominators(cfg, 0);
    const auto                   reachable = reachableWithoutInstruction(cfg, UINT32_MAX);
    for (uint32_t candidate = 0; candidate <= cfg.instructionCount(); ++candidate)
    {
        const auto without = reachableWithoutInstruction(cfg, candidate);
        for (uint32_t node = 0; node < cfg.instructionCount(); ++node)
        {
            const bool expected = reachable[node] && !without[node];
            if (dom.dominates(candidate, node) != expected)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_RetargetsDuplicateRelocationsAndKeepsUnhoistedOnes)
{
    constexpr MicroReg count  = MicroReg::virtualIntReg(1);
    constexpr MicroReg acc    = MicroReg::virtualIntReg(2);
    constexpr MicroReg first  = MicroReg::virtualIntReg(3);
    constexpr MicroReg second = MicroReg::virtualIntReg(4);
    constexpr MicroReg kept   = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);
    const auto         header = builder.createLabel();
    builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(acc, ApInt(0, 64), MicroOpBits::B64);
    builder.placeLabel(header);
    builder.emitLoadRegMem(first, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
    const auto firstRef = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(second, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
    const auto secondRef = builder.instructions().lastInstructionRef();
    builder.emitLoadRegPtrImm(kept, 0x3000);
    const auto keptRef = builder.instructions().lastInstructionRef();
    for (const auto value : {first, second, kept})
        builder.emitOpBinaryRegReg(acc, value, MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
    builder.emitLoadRegReg(MicroReg::intReg(0), acc, MicroOpBits::B64);
    builder.emitRet();

    const std::array               originalRefs{firstRef, keptRef, secondRef, firstRef, secondRef};
    std::array<MicroRelocation, 5> expected;
    for (size_t index = 0; index < expected.size(); ++index)
    {
        auto& reloc          = expected[index];
        reloc.kind           = MicroRelocation::Kind::GlobalInitAddress;
        reloc.instructionRef = originalRefs[index];
        reloc.targetAddress  = 0x1000 + index * 0x100;
        reloc.form           = index == 1 ? MicroRelocation::Form::Absolute64 : MicroRelocation::Form::Relative32;
        reloc.codeOffset     = static_cast<uint32_t>(index * 8);
        builder.addRelocation(reloc);
    }

    // Exercise relocation collection directly with synthetic duplicate metadata.
    MicroLoopInvariantCodeMotionPass pass;
    MicroPassContext                 passContext;
    passContext.taskContext  = &ctx;
    passContext.builder      = &builder;
    passContext.instructions = &builder.instructions();
    passContext.operands     = &builder.operands();
    passContext.callConvKind = CallConvKind::Swag;
    SWC_RESULT(pass.run(passContext));
    MicroInstrRef firstHoisted  = MicroInstrRef::invalid();
    MicroInstrRef secondHoisted = MicroInstrRef::invalid();
    bool          inLoop        = false;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op == MicroInstrOpcode::Label)
            inLoop = true;
        if (it->op != MicroInstrOpcode::LoadRegMem)
            continue;
        if (inLoop)
            return Result::Error;
        const auto reg = it->ops(builder.operands())[0].reg;
        if (reg == first)
            firstHoisted = it.current;
        else if (reg == second)
            secondHoisted = it.current;
    }
    const auto* keptInst = builder.instructions().ptr(keptRef);
    if (firstHoisted.isInvalid() || secondHoisted.isInvalid() || firstHoisted == secondHoisted ||
        builder.instructions().ptr(firstRef) || builder.instructions().ptr(secondRef) ||
        !keptInst || keptInst->op != MicroInstrOpcode::LoadRegPtrImm)
        return Result::Error;
    const auto&      relocations = builder.codeRelocations();
    const std::array finalRefs{firstHoisted, keptRef, secondHoisted, firstHoisted, secondHoisted};
    if (relocations.size() != expected.size())
        return Result::Error;
    for (size_t index = 0; index < expected.size(); ++index)
    {
        const auto& reloc = relocations[index];
        if (reloc.instructionRef != finalRefs[index] || !reloc.hasSameTarget(expected[index]) ||
            reloc.form != expected[index].form || reloc.codeOffset != expected[index].codeOffset)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_FramePrivacyResolvesBackwardLayoutChainsBeforeEscapeChecks)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg count  = MicroReg::virtualIntReg(2);
    constexpr MicroReg value  = MicroReg::virtualIntReg(3);
    constexpr MicroReg acc    = MicroReg::virtualIntReg(4);
    constexpr MicroReg root   = MicroReg::virtualIntReg(5);
    constexpr MicroReg middle = MicroReg::virtualIntReg(6);
    constexpr MicroReg leaf   = MicroReg::virtualIntReg(7);
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    for (const bool escape : {false, true})
    {
        MicroBuilder builder(ctx);
        const auto   leafBlock   = builder.createLabel();
        const auto   middleBlock = builder.createLabel();
        const auto   rootBlock   = builder.createLabel();
        const auto   preheader   = builder.createLabel();
        const auto   loop        = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(acc, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, rootBlock);
        // Execution follows root -> middle -> leaf, opposite to their listing
        // order, so closure must revisit unresolved chains before escape checks.
        builder.placeLabel(leafBlock);
        builder.emitLoadRegReg(leaf, middle, MicroOpBits::B64);
        if (escape)
            builder.emitLoadMemReg(sp, 0x80, leaf, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, preheader);
        builder.placeLabel(middleBlock);
        builder.emitLoadRegReg(middle, root, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, leafBlock);
        builder.placeLabel(rootBlock);
        builder.emitLoadAddressRegMem(root, sp, 0x40, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, middleBlock);
        builder.placeLabel(preheader);
        builder.emitNop();
        builder.placeLabel(loop);
        const auto headerRef = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        const auto loadRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(leaf, 0, acc, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(acc, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(CallConv::get(CallConvKind::Swag).intReturn, acc, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));
        if ((builder.instructions().ptr(loadRef) != nullptr) != escape)
            return Result::Error;
        bool     insideLoop = false;
        uint32_t loadCount  = 0;
        for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        {
            if (it.current == headerRef)
                insideLoop = true;
            if (it->op != MicroInstrOpcode::LoadRegMem)
                continue;
            if (insideLoop != escape || it->ops(builder.operands())[1].reg != base)
                return Result::Error;
            ++loadCount;
        }
        if (loadCount != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A private global no store of the loop reaches still stays in a loop that holds an atomic
// operation: that is where another thread publishes its next value. Mode 0 is the control.
SWC_TEST_BEGIN(LICM_KeepsPrivateGlobalReadInLoopWithAtomic)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u})
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg count  = MicroReg::virtualIntReg(2);
        constexpr MicroReg value  = MicroReg::virtualIntReg(3);
        constexpr MicroReg acc    = MicroReg::virtualIntReg(4);
        constexpr MicroReg flag   = MicroReg::virtualIntReg(5);
        constexpr MicroReg raised = MicroReg::virtualIntReg(6);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(acc, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadRegImm(flag, ApInt(0, 64), MicroOpBits::B32);
        builder.emitLoadRegImm(raised, ApInt(1, 64), MicroOpBits::B32);
        if (mode == 1)
            builder.emitLoadVolatileRegMem(flag, base, 0, MicroOpBits::B32);
        else if (mode == 2)
            builder.emitOpBinaryMemReg(base, 0, raised, MicroOp::Exchange, MicroOpBits::B32);
        else if (mode == 3)
            builder.emitCompareExchangeRegMemReg(flag, base, 0, raised, MicroOpBits::B32);
        else if (mode == 4)
            builder.emitStoreVolatileMemReg(base, 0, raised, MicroOpBits::B32);
        builder.emitLoadRegMem(value, MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        MicroRelocation relocation;
        relocation.kind           = MicroRelocation::Kind::GlobalZeroAddress;
        relocation.form           = MicroRelocation::Form::Relative32;
        relocation.instructionRef = builder.instructions().lastInstructionRef();
        relocation.targetAddress  = 0x40;
        relocation.privateGlobal  = true;
        builder.addRelocation(relocation);
        builder.emitOpBinaryRegReg(acc, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(acc, flag, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(CallConv::get(CallConvKind::Swag).intReturn, acc, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t loopStart = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint32_t load      = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem);
        if (load == std::numeric_limits<uint32_t>::max() || (load < loopStart) != (mode == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Control: a load nothing in the loop can alias moves to the preheader.
SWC_TEST_BEGIN(LICM_HoistsInvariantLoad)
{
    MicroBuilder builder(ctx);
    buildPollingLoop(builder, [](MicroBuilder& b, MicroReg value, MicroReg base) {
        b.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    });

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) > Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_UsesCurrentSsaUseDefCache)
{
    MicroBuilder builder(ctx);
    buildPollingLoop(builder, [](MicroBuilder& b, MicroReg value, MicroReg base) {
        b.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    });

    MicroSsaState ssa;
    ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
    if (!ssa.isValidFor(builder.instructions()))
        return Result::Error;

    MicroPassContext passContext;
    passContext.builder      = &builder;
    passContext.instructions = &builder.instructions();
    passContext.operands     = &builder.operands();
    passContext.ssaState     = &ssa;

    MicroLoopInvariantCodeMotionPass pass;
    SWC_RESULT(pass.run(passContext));
    if (!passContext.passChanged || ssa.isValid())
        return Result::Error;
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadRegMem) > Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A scalar broadcast into a vector register, from a value the loop never
// writes, moves to the preheader even with one reader: rebuilding it costs a
// lane move and a shuffle per iteration.
SWC_TEST_BEGIN(LICM_HoistsSingleUseLaneBroadcast)
{
    constexpr MicroReg rcx   = MicroReg::intReg(2);
    constexpr MicroReg rdx   = MicroReg::intReg(3);
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg word  = MicroReg::virtualIntReg(3);
    constexpr MicroReg lane  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg lanes = MicroReg::virtualFloatReg(2);
    constexpr MicroReg row   = MicroReg::virtualFloatReg(3);
    constexpr MicroReg sum   = MicroReg::virtualFloatReg(4);
    MicroBuilder       builder(ctx);

    const MicroLabelRef loopLabel = builder.createLabel();
    builder.emitLoadRegReg(base, rcx, MicroOpBits::B64);
    builder.emitLoadRegReg(word, rdx, MicroOpBits::B32);
    builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.placeLabel(loopLabel);
    builder.emitLoadVecRegMem(row, base, 0, MicroOpBits::B128);
    builder.emitLoadRegReg(lane, word, MicroOpBits::B32);
    builder.emitVecShuffleRegRegImm(lanes, lane, 0, MicroOpBits::B128);
    builder.emitOpBinaryRegRegReg(sum, row, lanes, MicroOp::VecAdd32, MicroOpBits::B128);
    builder.emitStoreVecMemReg(base, 0, sum, MicroOpBits::B128);
    builder.emitOpBinaryRegImm(base, ApInt(uint64_t{16}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loopLabel);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

    const uint32_t labelPosition = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::VecShuffleRegRegImm) > labelPosition)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecShuffleRegRegImm) != 1)
        return Result::Error;
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadVecRegMem) < labelPosition)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A volatile load reads memory on every iteration: the same loop keeps it.
SWC_TEST_BEGIN(LICM_KeepsVolatileLoadInLoop)
{
    MicroBuilder builder(ctx);
    buildPollingLoop(builder, [](MicroBuilder& b, MicroReg value, MicroReg base) {
        b.emitLoadVolatileRegMem(value, base, 8, MicroOpBits::B64);
    });

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVolatileRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadVolatileRegMem) < Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_HoistsFloatConversionAcrossCallWithLiveIntegerFlags)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        constexpr MicroReg  base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg  count = MicroReg::virtualIntReg(2);
        constexpr MicroReg  word  = MicroReg::virtualIntReg(3);
        constexpr MicroReg  flag  = MicroReg::virtualIntReg(4);
        constexpr MicroReg  value = MicroReg::virtualFloatReg(1);
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(word, MicroReg::intReg(3), bits);
        builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(word, ApInt(uint64_t{0}, 64), bits);
        builder.placeLabel(loop);
        builder.emitClearReg(value, bits);
        builder.emitOpBinaryRegReg(value, word, MicroOp::ConvertIntToFloat, bits);
        builder.emitSetCondReg(flag, MicroCond::Equal);
        builder.emitLoadMemReg(base, 0, value, bits);
        builder.emitLoadMemReg(base, 8, value, bits);
        builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
        builder.emitCallReg(MicroReg::intReg(0), CallConvKind::Swag);
        builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));
        const uint32_t label = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::ClearReg) >= label ||
            Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::OpBinaryRegReg) >= label ||
            Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::SetCondReg) <= label)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_KeepsIntegerClearWhenFlagsAreLiveAtEitherSite)
{
    for (const bool liveAtEntry : {false, true})
    {
        constexpr MicroReg  base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg  count = MicroReg::virtualIntReg(2);
        constexpr MicroReg  value = MicroReg::virtualIntReg(3);
        constexpr MicroReg  flag  = MicroReg::virtualIntReg(4);
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(base, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        if (liveAtEntry)
            builder.emitSetCondReg(flag, MicroCond::Equal);
        builder.emitClearReg(value, MicroOpBits::B64);
        if (!liveAtEntry)
            builder.emitSetCondReg(flag, MicroCond::Equal);
        builder.emitLoadMemReg(base, 0, value, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
        builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));
        if (Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::ClearReg) <= Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Even when x86 arithmetic could fold a scalar constant-pool read into its
// memory operand, hoisting the literal lets the loop read the retained register
// instead. Both operand positions must leave the materialization in the preheader.
SWC_TEST_BEGIN(LICM_HoistsScalarFloatLiteralsWithFoldableAndNonfoldableReaders)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool foldable : {true, false})
        {
            constexpr MicroReg  base    = MicroReg::virtualIntReg(1);
            constexpr MicroReg  count   = MicroReg::virtualIntReg(2);
            constexpr MicroReg  value   = MicroReg::virtualFloatReg(1);
            constexpr MicroReg  literal = MicroReg::virtualFloatReg(2);
            constexpr MicroReg  scaled  = MicroReg::virtualFloatReg(3);
            const uint64_t      half    = bits == MicroOpBits::B32 ? 0x3F000000ULL : 0x3FE0000000000000ULL;
            MicroBuilder        builder(ctx);
            const MicroLabelRef loop = builder.createLabel();
            builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
            builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.placeLabel(loop);
            builder.emitLoadRegMem(value, base, 0, bits);
            builder.emitLoadRegImm(literal, ApInt(half, 64), bits);
            if (foldable)
            {
                // `value *= literal`: the literal is the source a memory
                // operand replaces.
                builder.emitOpBinaryRegReg(value, literal, MicroOp::FloatMultiply, bits);
                builder.emitLoadMemReg(base, 0, value, bits);
            }
            else
            {
                // `scaled = literal - value`: the literal is the left operand,
                // which the memory form cannot hold.
                builder.emitOpBinaryRegRegReg(scaled, literal, value, MicroOp::FloatSubtract, bits);
                builder.emitLoadMemReg(base, 0, scaled, bits);
            }
            builder.emitOpBinaryRegImm(base, ApInt(getNumBits(bits) / 8, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(4, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
            builder.emitRet();
            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

            const uint32_t header   = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
            uint32_t       position = 0;
            bool           found    = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::LoadRegImm && ops[0].reg == literal)
                {
                    found = true;
                    if (position >= header)
                        return Result::Error;
                }
                ++position;
            }
            if (!found)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroDomTree_MatchesPathsThroughDiamondAndLoop)
{
    for (const bool withLoop : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop  = builder.createLabel();
        const MicroLabelRef right = builder.createLabel();
        const MicroLabelRef join  = builder.createLabel();
        builder.placeLabel(loop);
        builder.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B64, right);
        builder.emitClearReg(MicroReg::virtualIntReg(1), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B64, join);
        builder.placeLabel(right);
        builder.emitClearReg(MicroReg::virtualIntReg(2), MicroOpBits::B64);
        builder.placeLabel(join);
        if (withLoop)
            builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B64, loop);
        builder.emitRet();
        builder.emitClearReg(MicroReg::virtualIntReg(3), MicroOpBits::B64);
        builder.emitRet();

        const auto& cfg = builder.controlFlowGraph();
        const auto  n   = cfg.instructionCount();
        if (cfg.hasLoop() != withLoop)
            return Result::Error;
        for (uint32_t entry = 0; entry < n; ++entry)
        {
            const auto dom       = MicroPassHelpers::computeInstructionDominators(cfg, entry);
            const auto reachable = reachableWithoutInstruction(cfg, n, entry);
            for (uint32_t a = 0; a < n; ++a)
            {
                // A dominates B precisely when removing A leaves no entry-to-B path.
                // Try every entry, including roots after unreachable instructions.
                const auto without = reachableWithoutInstruction(cfg, a, entry);
                if (dom.reachable(a) != (reachable[a] != 0))
                    return Result::Error;
                for (uint32_t b = 0; b < n; ++b)
                {
                    const bool expected = reachable[a] && reachable[b] && !without[b];
                    if (dom.dominates(a, b) != expected)
                        return Result::Error;
                }
            }
            if (dom.dominates(n, entry) || dom.dominates(entry, n))
                return Result::Error;
        }
        const auto invalid = MicroPassHelpers::computeInstructionDominators(cfg, n);
        if (invalid.reachable(0) || invalid.dominates(0, 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_ReassociatesThreeRegisterAddressInCurrentLoopPreheader)
{
    constexpr MicroReg outerBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg fixed     = MicroReg::virtualIntReg(2);
    constexpr MicroReg induction = MicroReg::virtualIntReg(3);
    constexpr MicroReg nested    = MicroReg::virtualIntReg(4);
    constexpr MicroReg value     = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);

    const MicroLabelRef loop = builder.createLabel();
    builder.emitLoadRegReg(outerBase, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(fixed, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadRegImm(induction, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.placeLabel(loop);
    builder.emitLoadAddressAmcRegMem(nested, MicroOpBits::B64, fixed, induction, 1, 0, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B64, outerBase, nested, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(induction, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(induction, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

    const uint32_t labelPosition = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    uint32_t       position      = 0;
    MicroReg       rooted        = MicroReg::invalid();
    bool           rewroteLoad   = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && position < labelPosition && ops && ops[1].reg == outerBase && ops[2].reg == fixed)
            rooted = ops[0].reg;
        if (inst.op == MicroInstrOpcode::LoadAmcRegMem && ops && rooted.isValid() && ops[1].reg == rooted && ops[2].reg == induction)
            rewroteLoad = true;
        ++position;
    }
    if (!rooted.isValid() || !rewroteLoad)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_ReassociatesCopyAddAddressInCurrentLoopPreheader)
{
    constexpr MicroReg outerBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg fixed     = MicroReg::virtualIntReg(2);
    constexpr MicroReg induction = MicroReg::virtualIntReg(3);
    constexpr MicroReg nested    = MicroReg::virtualIntReg(4);
    constexpr MicroReg value     = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);

    const MicroLabelRef loop = builder.createLabel();
    builder.emitLoadRegReg(outerBase, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(fixed, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadRegImm(induction, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.placeLabel(loop);
    builder.emitLoadRegReg(nested, fixed, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(nested, induction, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B64, outerBase, nested, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(induction, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(induction, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

    const uint32_t labelPosition = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    uint32_t       position      = 0;
    MicroReg       rooted        = MicroReg::invalid();
    bool           rewroteLoad   = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && position < labelPosition && ops && ops[1].reg == outerBase && ops[2].reg == fixed)
            rooted = ops[0].reg;
        if (inst.op == MicroInstrOpcode::LoadAmcRegMem && ops && rooted.isValid() && ops[1].reg == rooted && ops[2].reg == induction)
            rewroteLoad = true;
        ++position;
    }
    if (!rooted.isValid() || !rewroteLoad)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The row of a matrix, `c[i * n + j]`, reads `[base + (row + j) * 8]`: the
// row start roots with its scale, `&[base + row * 8]`, and the reader keeps
// the scale on the induction. Other reads may sit between the sum and it.
SWC_TEST_BEGIN(LICM_ReassociatesScaledAddressInCurrentLoopPreheader)
{
    constexpr MicroReg outerBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg fixed     = MicroReg::virtualIntReg(2);
    constexpr MicroReg induction = MicroReg::virtualIntReg(3);
    constexpr MicroReg nested    = MicroReg::virtualIntReg(4);
    constexpr MicroReg value     = MicroReg::virtualIntReg(5);
    constexpr MicroReg other     = MicroReg::virtualIntReg(6);
    for (const bool copyAdd : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        builder.emitLoadRegReg(outerBase, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(fixed, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegImm(induction, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        if (copyAdd)
        {
            builder.emitLoadRegReg(nested, fixed, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(nested, induction, MicroOp::Add, MicroOpBits::B64);
        }
        else
            builder.emitLoadAddressAmcRegMem(nested, MicroOpBits::B64, fixed, induction, 1, 3, MicroOpBits::B64);
        builder.emitLoadRegMem(other, MicroReg::intReg(2), 0, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B64, outerBase, nested, 8, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(induction, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(induction, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const uint32_t labelPosition = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        const uint64_t rootedAdd     = copyAdd ? 16 : 16 + 3 * 8;
        uint32_t       position      = 0;
        MicroReg       rooted        = MicroReg::invalid();
        bool           rewroteLoad   = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && position < labelPosition && ops && ops[1].reg == outerBase &&
                ops[2].reg == fixed && ops[5].valueU64 == 8 && ops[6].valueU64 == 0)
                rooted = ops[0].reg;
            if (inst.op == MicroInstrOpcode::LoadAmcRegMem && ops && rooted.isValid() && ops[1].reg == rooted && ops[2].reg == induction &&
                ops[5].valueU64 == 8 && ops[6].valueU64 == rootedAdd)
                rewroteLoad = true;
            ++position;
        }
        if (!rooted.isValid() || !rewroteLoad)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The reader must see the parts the sum was made of. Once the induction moves
// on before the read, or control can reach the read without passing the sum,
// the rewritten address would differ from the one the loop reads.
SWC_TEST_BEGIN(LICM_LeavesAddressWhenItsPartsChangeBeforeTheReader)
{
    constexpr MicroReg outerBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg fixed     = MicroReg::virtualIntReg(2);
    constexpr MicroReg induction = MicroReg::virtualIntReg(3);
    constexpr MicroReg nested    = MicroReg::virtualIntReg(4);
    constexpr MicroReg value     = MicroReg::virtualIntReg(5);
    for (const bool branch : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        const MicroLabelRef read = builder.createLabel();
        builder.emitLoadRegReg(outerBase, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(fixed, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegImm(induction, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        if (branch)
            builder.emitLoadRegImm(nested, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        if (branch)
        {
            builder.emitCmpRegImm(induction, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, read);
            builder.emitLoadAddressAmcRegMem(nested, MicroOpBits::B64, fixed, induction, 1, 0, MicroOpBits::B64);
            builder.placeLabel(read);
        }
        else
        {
            builder.emitLoadAddressAmcRegMem(nested, MicroOpBits::B64, fixed, induction, 1, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(induction, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        }
        builder.emitLoadAmcRegMem(value, MicroOpBits::B64, outerBase, nested, 8, 0, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(2), 0, value, MicroOpBits::B64);
        if (branch)
            builder.emitOpBinaryRegImm(induction, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(induction, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadAmcRegMem && ops && (ops[1].reg != outerBase || ops[2].reg != nested))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_LeavesCopyAddAddressWhenBothInputsVary)
{
    constexpr MicroReg outerBase = MicroReg::virtualIntReg(1);
    constexpr MicroReg fixed     = MicroReg::virtualIntReg(2);
    constexpr MicroReg induction = MicroReg::virtualIntReg(3);
    constexpr MicroReg nested    = MicroReg::virtualIntReg(4);
    constexpr MicroReg value     = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);

    const MicroLabelRef loop = builder.createLabel();
    builder.emitLoadRegReg(outerBase, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(fixed, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadRegImm(induction, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.placeLabel(loop);
    builder.emitLoadRegReg(nested, fixed, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(nested, induction, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(value, MicroOpBits::B64, outerBase, nested, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(fixed, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(induction, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(induction, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && ops && ops[1].reg == outerBase && ops[2].reg == fixed)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An invariant address read twice moves to the preheader when every iteration
// computes it, and stays in the loop when only one arm of a branch does: there
// it would hold a register across the iterations that never take the arm.
SWC_TEST_BEGIN(LICM_HoistsMultiplyUsedAddressOnlyWhenEveryIterationComputesIt)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg count   = MicroReg::virtualIntReg(2);
    constexpr MicroReg address = MicroReg::virtualIntReg(3);
    constexpr MicroReg first   = MicroReg::virtualIntReg(4);
    constexpr MicroReg second  = MicroReg::virtualIntReg(5);
    constexpr MicroReg acc     = MicroReg::virtualIntReg(6);

    for (const bool conditional : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        const MicroLabelRef skip = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(acc, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        if (conditional)
        {
            builder.emitCmpRegImm(count, ApInt(uint64_t{2}, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, skip);
        }
        builder.emitLoadAddressRegMem(address, base, 0x88, MicroOpBits::B64);
        builder.emitLoadRegMem(first, address, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(second, address, 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(acc, first, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(acc, second, MicroOp::Add, MicroOpBits::B64);
        builder.placeLabel(skip);
        builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitLoadRegReg(MicroReg::intReg(0), acc, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

        const bool hoisted = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::LoadAddrRegMem) < Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        if (hoisted == conditional)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LICM_HoistsAddressWithOneReaderInNestedLoop)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg offset  = MicroReg::virtualIntReg(2);
    constexpr MicroReg output  = MicroReg::virtualIntReg(3);
    constexpr MicroReg outer   = MicroReg::virtualIntReg(4);
    constexpr MicroReg inner   = MicroReg::virtualIntReg(5);
    constexpr MicroReg address = MicroReg::virtualIntReg(6);
    constexpr MicroReg value   = MicroReg::virtualIntReg(7);

    for (const bool indexed : {false, true})
    {
        for (uint32_t variant = 0; variant < 4; ++variant)
        {
            MicroBuilder   builder(ctx);
            SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
            const auto     outerLoop = builder.createLabel();
            const auto     innerLoop = builder.createLabel();
            builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
            builder.emitLoadRegReg(offset, MicroReg::intReg(3), MicroOpBits::B64);
            builder.emitLoadRegReg(output, MicroReg::intReg(8), MicroOpBits::B64);
            builder.emitLoadRegImm(outer, ApInt(0, 64), MicroOpBits::B64);
            builder.placeLabel(outerLoop);
            if (indexed)
                builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, offset, 1, 0, MicroOpBits::B64);
            else
                builder.emitLoadAddressRegMem(address, base, 0x30, MicroOpBits::B64);
            builder.emitLoadRegImm(inner, ApInt(0, 64), MicroOpBits::B64);
            if (variant != 1)
                builder.placeLabel(innerLoop);
            builder.emitLoadAmcRegMem(value, MicroOpBits::B64, address, inner, 8, 0, MicroOpBits::B64);
            builder.emitLoadMemReg(output, 0, value, MicroOpBits::B64);
            if (variant == 3)
                builder.emitCallLocal(&callee, CallConvKind::Swag, 0, 0);
            if (variant != 1)
            {
                builder.emitOpBinaryRegImm(inner, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitCmpRegImm(inner, ApInt(3, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, innerLoop);
            }
            if (variant == 2)
                builder.emitOpBinaryRegImm(base, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(outer, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegImm(outer, ApInt(8, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, outerLoop);
            builder.emitRet();

            SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));
            const auto opcode  = indexed ? MicroInstrOpcode::LoadAddrAmcRegMem : MicroInstrOpcode::LoadAddrRegMem;
            const bool hoisted = Backend::Unittest::firstOpcodePosition(builder, opcode) < Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
            if (hoisted != (variant == 0))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NaturalLoop_CollectBody_CountsMembersOnceAcrossTailsAndRebuilds)
{
    MicroBuilder        builder(ctx);
    const MicroLabelRef header = builder.createLabel();
    builder.placeLabel(header);
    builder.emitCmpRegImm(MicroReg::virtualIntReg(1), ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, header);
    builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B64, header);
    builder.emitRet();

    const MicroControlFlowGraph&  cfg = builder.controlFlowGraph();
    MicroPassHelpers::NaturalLoop loop;
    loop.header = 0;
    loop.tails.push_back(2);
    loop.tails.push_back(3);
    loop.tails.push_back(2);
    for (uint32_t rebuild = 0; rebuild < 2; ++rebuild)
    {
        loop.collectBody(cfg);
        if (loop.bodySize != 4 || loop.inBody.size() != 5)
            return Result::Error;
        for (uint32_t i = 0; i < loop.inBody.size(); ++i)
        {
            if (loop.inBody[i] != (i < 4))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// `grid[p - w - 1]` and `grid[p - w + 1]` root the same address: each read
// keeps its constant in the displacement, so the two hoisted addresses are
// identical and value numbering leaves the loop one register for the row.
SWC_TEST_BEGIN(LICM_NeighbourReadsRootTheSameAddress)
{
    constexpr MicroReg  row       = MicroReg::virtualIntReg(1);
    constexpr MicroReg  fixed     = MicroReg::virtualIntReg(2);
    constexpr MicroReg  induction = MicroReg::virtualIntReg(3);
    constexpr MicroReg  left      = MicroReg::virtualIntReg(4);
    constexpr MicroReg  right     = MicroReg::virtualIntReg(5);
    constexpr MicroReg  a         = MicroReg::virtualIntReg(6);
    constexpr MicroReg  b         = MicroReg::virtualIntReg(7);
    MicroBuilder        builder(ctx);
    const MicroLabelRef loop = builder.createLabel();

    builder.emitLoadRegReg(row, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(fixed, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadRegImm(induction, ApInt(uint64_t{1}, 64), MicroOpBits::B64);
    builder.placeLabel(loop);
    builder.emitLoadAddressAmcRegMem(left, MicroOpBits::B64, fixed, induction, 1, static_cast<uint64_t>(-1), MicroOpBits::B64);
    builder.emitLoadAmcRegMem(a, MicroOpBits::B8, row, left, 1, 0, MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(right, MicroOpBits::B64, fixed, induction, 1, 1, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(b, MicroOpBits::B8, row, right, 1, 0, MicroOpBits::B64);
    builder.emitLoadMemReg(MicroReg::intReg(2), 0, a, MicroOpBits::B8);
    builder.emitLoadMemReg(MicroReg::intReg(2), 1, b, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(induction, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(induction, ApInt(uint64_t{8}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
    builder.emitRet();

    for (uint32_t round = 0; round < 2; ++round)
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));

    const uint32_t labelPosition = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
    uint32_t       position      = 0;
    uint32_t       rootedCount   = 0;
    uint32_t       displacements = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && position < labelPosition && ops && ops[1].reg == row && ops[2].reg == fixed)
        {
            if (ops[6].valueU64 != 0)
                return Result::Error;
            ++rootedCount;
        }
        if (inst.op == MicroInstrOpcode::LoadAmcRegMem && ops && ops[2].reg == induction &&
            (ops[6].valueU64 == static_cast<uint64_t>(-1) || ops[6].valueU64 == 1))
            ++displacements;
        ++position;
    }
    if (rootedCount != 2 || displacements != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Root [base + (induction - fixed)] at base - fixed. A reversed
// subtraction, live flags, changing inputs and a bypass of the body keep
// the original address computation at its use.
SWC_TEST_BEGIN(LICM_ReassociatesSubtractedInvariantAddressWithFlagsAndPathProofs)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u, 6u, 7u, 8u, 9u, 10u, 11u})
    {
        constexpr MicroReg outerBase = MicroReg::virtualIntReg(1);
        constexpr MicroReg fixed     = MicroReg::virtualIntReg(2);
        constexpr MicroReg induction = MicroReg::virtualIntReg(3);
        constexpr MicroReg nested    = MicroReg::virtualIntReg(4);
        constexpr MicroReg value     = MicroReg::virtualIntReg(5);
        constexpr MicroReg flags     = MicroReg::virtualIntReg(6);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        const auto         done = builder.createLabel();
        const auto         skip = builder.createLabel();
        builder.emitLoadRegReg(outerBase, MicroReg::intReg(2), MicroOpBits::B64);
        if (mode == 10)
            builder.emitLoadRegImm(fixed, ApInt(2, 64), MicroOpBits::B64);
        else
            builder.emitLoadRegReg(fixed, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegImm(induction, ApInt(0, 64), MicroOpBits::B64);
        if (mode == 3)
            builder.emitCmpRegImm(induction, ApInt(8, 64), MicroOpBits::B64);
        if (mode == 11)
        {
            builder.emitLoadLabelAddress(flags, loop);
            builder.emitLoadMemReg(outerBase, 16, flags, MicroOpBits::B64);
        }
        builder.placeLabel(loop);
        if (mode == 3)
        {
            builder.emitSetCondReg(flags, MicroCond::Overflow);
            builder.emitLoadMemReg(outerBase, 0, flags, MicroOpBits::B8);
        }
        if (mode == 8 || mode == 9)
        {
            builder.emitCmpRegImm(induction, ApInt(8, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, mode == 8 ? done : skip);
        }
        builder.emitLoadRegReg(nested, mode == 1 ? fixed : induction, mode == 5 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitOpBinaryRegReg(nested, mode == 1 ? induction : fixed, MicroOp::Subtract, MicroOpBits::B64);
        if (mode == 4)
        {
            builder.emitSetCondReg(flags, MicroCond::Overflow);
            builder.emitLoadMemReg(outerBase, 0, flags, MicroOpBits::B8);
        }
        builder.emitLoadAmcRegMem(value, MicroOpBits::B8, outerBase, nested, mode == 6 ? 2 : 1, mode == 7 ? 8 : 0, MicroOpBits::B64);
        if (mode == 9)
            builder.placeLabel(skip);
        if (mode == 2)
            builder.emitOpBinaryRegImm(fixed, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(induction, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(induction, ApInt(8, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.placeLabel(done);
        builder.emitRet();

        SWC_RESULT(Backend::Unittest::runMicroPass<MicroLoopInvariantCodeMotionPass>(builder));
        const uint32_t labelPosition = Backend::Unittest::firstOpcodePosition(builder, MicroInstrOpcode::Label);
        uint32_t       position      = 0;
        MicroReg       rooted        = MicroReg::invalid();
        bool           rewroteLoad   = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && position < labelPosition && ops &&
                ops[3].microOp == MicroOp::Subtract && ops[1].reg == fixed && ops[0].reg != nested)
                rooted = ops[0].reg;
            if (inst.op == MicroInstrOpcode::LoadAmcRegMem && rooted.isValid() && ops &&
                ops[1].reg == rooted && ops[2].reg == induction && ops[6].valueU64 == (mode == 7 ? 8u : 0u))
                rewroteLoad = true;
            ++position;
        }
        const bool hoisted = mode == 0 || mode == 7;
        if (rooted.isValid() != hoisted || rewroteLoad != hoisted)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

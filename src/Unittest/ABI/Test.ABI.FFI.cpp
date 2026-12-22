#include "pch.h"
#include "Support/Report/Assert.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/JIT/JIT.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Native/NativeBackendBuilder.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/Command/Command.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/CompilerInstance.h"
#include "Main/Stats.h"
#include "Support/Core/SmallVector.h"
#include "Unittest/ABI/AbiTestTypes.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestSource.h"

SWC_BEGIN_NAMESPACE();
#ifdef _M_X64

namespace
{
    using Backend::Unittest::makeStructType;

    Result callCaseTyped(TaskContext& ctx, void* targetFn, std::span<const JITArgument> args, TypeRef retTypeRef, void* outRetValue)
    {
        const Result jitResult = JIT::emitAndCall(ctx, targetFn, args, {.typeRef = retTypeRef, .valuePtr = outRetValue});
        if (jitResult != Result::Continue)
            return jitResult;
        return Result::Continue;
    }

    uint64_t* nativeInterfaceElement(uint64_t* values, uint64_t index)
    {
        return values + index;
    }

    uint64_t nativeInterfaceConstant() { return 42; }

    uint64_t nativeInterfaceIncrement(uint64_t value)
    {
        volatile uint64_t* home = &value;
        *home                   = *home + 1;
        return *home;
    }

    uint64_t nativeInterfaceParameterHomes(uint64_t first, uint64_t second)
    {
        volatile uint64_t* firstHome  = &first;
        volatile uint64_t* secondHome = &second;
        *firstHome                    = *firstHome + 1;
        *secondHome                   = *secondHome + 2;
        return *firstHome + *secondHome;
    }
}

SWC_TEST_BEGIN(ABI_NativeInterfaceAdapterSurvivesCompilerInstance)
{
    void* adapter = nullptr;
    {
        CompilerInstance compiler(ctx.global(), ctx.cmdLine());
        TaskContext      localCtx(compiler);
        adapter = JIT::getNativeInterfaceAdapter(localCtx, reinterpret_cast<void*>(&nativeInterfaceElement), 2);
    }

    // Imported DLLs may retain this entry after the module's CompilerInstance has gone away.
    SWC_ASSERT(adapter == JIT::getNativeInterfaceAdapter(ctx, reinterpret_cast<void*>(&nativeInterfaceElement), 2));
    const TypeManager&      typeMgr = ctx.typeMgr();
    std::array<uint64_t, 3> values  = {11, 22, 33};
    uint64_t*               base    = values.data();
    constexpr uint64_t      index   = 2;
    const std::array        args    = {
        JITArgument{.typeRef = typeMgr.typeValuePtrVoid(), .valuePtr = &base},
        JITArgument{.typeRef = typeMgr.typeU64(), .valuePtr = &index},
    };
    uint64_t* result = nullptr;
    SWC_RESULT(JIT::emitAndCall(ctx, adapter, args, {.typeRef = typeMgr.typeValuePtrVoid(), .valuePtr = &result}, CallConvKind::Swag));
    SWC_ASSERT(result == &values[2]);
}
SWC_TEST_END()

SWC_TEST_BEGIN(ABI_NativeInterfaceAdaptersReserveParameterHomes)
{
    const std::array targets = {
        reinterpret_cast<void*>(&nativeInterfaceConstant),
        reinterpret_cast<void*>(&nativeInterfaceIncrement),
        reinterpret_cast<void*>(&nativeInterfaceParameterHomes),
    };
    std::array<uint64_t, 2> values = {17, 22};
    const std::array        args   = {
        JITArgument{.typeRef = ctx.typeMgr().typeU64(), .valuePtr = &values[0]},
        JITArgument{.typeRef = ctx.typeMgr().typeU64(), .valuePtr = &values[1]},
    };
    constexpr std::array<uint64_t, 3> expected = {42, 18, 42};
    for (uint32_t arity = 0; arity < targets.size(); ++arity)
    {
        void*    adapter = JIT::getNativeInterfaceAdapter(ctx, targets[arity], arity);
        uint64_t result  = 0;
        SWC_RESULT(JIT::emitAndCall(ctx, adapter, std::span(args.data(), arity), {.typeRef = ctx.typeMgr().typeU64(), .valuePtr = &result}, CallConvKind::Swag));
        SWC_ASSERT(result == expected[arity]);
        SWC_ASSERT(values[0] == 17 && values[1] == 22);
    }
}
SWC_TEST_END()

// An addressed narrow integer may need a register home slot when another argument travels on the
// stack. Loading the ABI-sized home must not widen the source memory access past the integer itself.
#endif

SWC_TEST_BEGIN(ABI_AddressedNarrowIntegerHomeUsesNarrowLoad)
{
    constexpr MicroReg narrowAddress = MicroReg::virtualIntReg(100);
    const std::array   args          = {
        ABICall::PreparedArg{.srcReg = narrowAddress, .isSigned = true, .isAddressed = true, .numBits = 32},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualIntReg(101), .numBits = 64},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualIntReg(102), .numBits = 64},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualIntReg(103), .numBits = 64},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualIntReg(104), .numBits = 64},
    };

    MicroBuilder builder(ctx);
    ABICall::prepareArgs(builder, CallConvKind::Swag, args);

    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadSignedExtRegMem)
            continue;

        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops[1].reg == narrowAddress && ops[2].opBits == MicroOpBits::B64 && ops[3].opBits == MicroOpBits::B32)
            return Result::Continue;
    }

    return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ABI_SwagUsesIndependentArgumentBanksWithoutShadowSpace)
{
    const CallConv&                         swag = CallConv::swag();
    const std::array<ABICall::ArgLayout, 9> args = {{{64, true}, {64, true}, {64, true}, {64, false}, {64, false}, {64, false}, {64, false}, {64, false}, {64, false}}};

    if (swag.stackShadowSpace != 0 || swag.intArgRegs.size() != 6 || swag.floatArgRegs.size() != 6)
        return Result::Error;
    for (uint32_t i = 0; i < swag.floatArgRegs.size(); ++i)
    {
        if (swag.floatArgRegs[i] != MicroReg::floatReg(i) || swag.floatTransientRegs[i] != swag.floatArgRegs[i] || swag.isFloatPersistentReg(swag.floatArgRegs[i]))
            return Result::Error;
    }
    for (uint32_t i = 0; i < args.size(); ++i)
    {
        const uint32_t expected = i < 3 ? i : i - 3;
        if (ABICall::argumentRegisterIndex(swag, args, i) != expected)
            return Result::Error;
    }
    if (ABICall::computeCallStackAdjust(CallConvKind::Swag, args) != 8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ABI_SwagStackArgumentsFollowRegisterExhaustion)
{
    const CallConv&                          swag = CallConv::swag();
    const std::array<ABICall::ArgLayout, 16> args = {{{64, false}, {64, true}, {64, false}, {64, true}, {64, false}, {64, true}, {64, false}, {64, true}, {64, false}, {64, true}, {64, false}, {64, true}, {64, false}, {128, true}, {64, false}, {64, true}}};

    if (ABICall::argumentRegisterIndex(swag, args, 12) != UINT32_MAX || ABICall::argumentRegisterIndex(swag, args, 13) != UINT32_MAX)
        return Result::Error;
    if (ABICall::callArgStackOffset(swag, args, 12) != 0 || ABICall::callArgStackOffset(swag, args, 13) != 16 || ABICall::callArgStackOffset(swag, args, 14) != 32 || ABICall::callArgStackOffset(swag, args, 15) != 40)
        return Result::Error;
    if (ABICall::computeCallStackAdjust(CallConvKind::Swag, args) != 56)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // The only instruction a builder holds, or nullptr.
    const MicroInstr* singleInstruction(const MicroBuilder& builder)
    {
        const MicroInstr* found = nullptr;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (found)
                return nullptr;
            found = &inst;
        }
        return found;
    }
}

SWC_TEST_BEGIN(ABI_AddressCallStackStoresMatchLayoutQueries)
{
    constexpr std::array<uint8_t, 3> floatWidths = {32, 64, 128};
    for (uint32_t pattern : {0u, 1u, 2u})
    {
        std::array<ABICall::Arg, 30>       args;
        std::array<ABICall::ArgLayout, 30> layouts;
        for (size_t index = 0; index < args.size(); ++index)
        {
            const bool    isFloat = pattern == 1 || (pattern == 0 && index % 3 != 0);
            const uint8_t bits    = isFloat ? floatWidths[index % floatWidths.size()] : index % 2 ? 0
                                                                                                  : 64;
            args[index]           = {.isFloat = isFloat, .numBits = bits};
            layouts[index]        = {.numBits = static_cast<uint8_t>(bits ? bits : 64), .isFloat = isFloat};
        }

        for (const CallConvKind kind : {CallConvKind::Swag, CallConvKind::WindowsX64, CallConvKind::C, CallConvKind::SystemVAMD64})
        {
            const CallConv& conv = CallConv::get(kind);
            for (const size_t count : {0u, 1u, 4u, 7u, 16u, 30u})
            {
                const std::span<const ABICall::Arg>           input(args.data(), count);
                const std::span<const ABICall::ArgLayout>     layout(layouts.data(), count);
                std::vector<std::pair<uint64_t, MicroOpBits>> expected;
                for (uint32_t index = 0; index < count; ++index)
                {
                    if (ABICall::argumentRegisterIndex(conv, layout, index) != UINT32_MAX)
                        continue;
                    const MicroOpBits bits = input[index].isFloat ? microOpBitsFromBitWidth(input[index].numBits) : MicroOpBits::B64;
                    expected.emplace_back(ABICall::callArgStackOffset(conv, layout, index), bits);
                }

                MicroBuilder builder(ctx);
                ABICall::callAddress(builder, kind, 0x1234, input, {});
                size_t next = 0;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    if (inst.op != MicroInstrOpcode::LoadMemReg)
                        continue;
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (ops[0].reg != conv.stackPointer)
                        continue;
                    if (next >= expected.size() || ops[3].valueU64 != expected[next].first || ops[2].opBits != expected[next].second)
                        return Result::Error;
                    ++next;
                }
                if (next != expected.size())
                    return Result::Error;
            }
        }
    }
}
SWC_TEST_END()

// A callee moves a narrow result into the return register without extending
// it: every call site canonicalizes it again. Bytes and words move as a whole
// register, dwords with their zero-extending move.
SWC_TEST_BEGIN(ABI_ReturnedNarrowIntegerMovesWithoutExtension)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(100);
    for (const auto& [numBits, moveBits] : {std::pair{uint8_t{8}, MicroOpBits::B64}, std::pair{uint8_t{16}, MicroOpBits::B64}, std::pair{uint8_t{32}, MicroOpBits::B32}})
    {
        MicroBuilder                           builder(ctx);
        const ABITypeNormalize::NormalizedType ret{.isVoid = false, .isSigned = true, .numBits = numBits};
        ABICall::materializeValueToReturnRegs(builder, CallConvKind::Swag, value, false, ret);

        const MicroInstr* inst = singleInstruction(builder);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegReg)
            return Result::Error;
        const MicroInstrOperand* ops = inst->ops(builder.operands());
        if (ops[0].reg != CallConv::get(CallConvKind::Swag).intReturn || ops[1].reg != value || ops[2].opBits != moveBits)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A register argument read through an address pinned to its lane loads
// straight into that lane; an unpinned one still goes through its home slot.
SWC_TEST_BEGIN(ABI_AddressedRegisterArgumentLoadsIntoItsLane)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(100);
    for (const bool pinned : {true, false})
    {
        const std::array args = {
            ABICall::PreparedArg{.srcReg = MicroReg::virtualIntReg(101), .numBits = 64},
            ABICall::PreparedArg{.srcReg = address, .isAddressed = true, .constrainToArgLane = pinned, .numBits = 8},
        };

        MicroBuilder builder(ctx);
        ABICall::prepareArgs(builder, CallConvKind::Swag, args);

        bool stored = false;
        bool loaded = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadMemReg)
                stored = true;
            if (inst.op == MicroInstrOpcode::LoadZeroExtRegMem && ops[0].reg == CallConv::get(CallConvKind::Swag).intArgRegs[1] && ops[1].reg == address)
                loaded = true;
        }
        if (pinned ? (stored || !loaded) : !stored)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ABI_CallPreservesFloatingArgumentWidths)
{
    const std::array args = {
        ABICall::PreparedArg{.srcReg = MicroReg::virtualIntReg(100), .numBits = 64},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualFloatReg(100), .isFloat = true, .numBits = 32},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualFloatReg(101), .isFloat = true, .numBits = 64},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualFloatReg(102), .isFloat = true, .numBits = 128},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualFloatReg(103), .isFloat = true, .numBits = 32},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualFloatReg(104), .isFloat = true, .numBits = 64},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualFloatReg(105), .isFloat = true, .numBits = 128},
        ABICall::PreparedArg{.srcReg = MicroReg::virtualFloatReg(106), .isFloat = true, .numBits = 64},
    };
    for (const CallConvKind kind : {CallConvKind::Swag, CallConvKind::WindowsX64, CallConvKind::C})
    {
        MicroBuilder builder(ctx);
        const auto   prepared = ABICall::prepareArgs(builder, kind, args);
        builder.emitCallReg(MicroReg::intReg(8), kind, prepared.intArgMask, prepared.floatArgMask);
        const auto&                  call      = *builder.instructions().ptr(builder.instructions().lastInstructionRef());
        const auto                   floatArgs = call.callFloatArgs(builder.operands());
        const auto                   useDef    = call.collectUseDef(builder.operands(), nullptr);
        const auto&                  conv      = CallConv::get(kind);
        const std::array<uint8_t, 8> expected  = conv.isSystemVAMD64
                                                     ? std::array<uint8_t, 8>{1, 3, 15, 1, 3, 15, 3, 0}
                                                 : kind == CallConvKind::Swag
                                                     ? std::array<uint8_t, 8>{1, 3, 15, 1, 3, 15, 0, 0}
                                                     : std::array<uint8_t, 8>{0, 1, 3, 15, 0, 0, 0, 0};
        for (uint32_t index = 0; index < expected.size(); ++index)
        {
            if (floatArgs.laneMask(index) != expected[index])
                return Result::Error;
            if (index < conv.floatArgRegs.size() &&
                (std::ranges::find(useDef.uses, conv.floatArgRegs[index]) != useDef.uses.end()) != (expected[index] != 0))
                return Result::Error;
        }
        if (prepared.intArgMask != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A C callee gets its narrow result extended, as the platform ABI has it.
SWC_TEST_BEGIN(ABI_CReturnedNarrowIntegerIsExtended)
{
    constexpr MicroReg                     value = MicroReg::virtualIntReg(100);
    MicroBuilder                           builder(ctx);
    const ABITypeNormalize::NormalizedType ret{.isVoid = false, .isSigned = false, .numBits = 8};
    ABICall::materializeValueToReturnRegs(builder, CallConvKind::C, value, false, ret);

    const MicroInstr* inst = singleInstruction(builder);
    if (!inst || inst->op != MicroInstrOpcode::LoadZeroExtRegReg)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ABI_MaterializesDwordReturnWithoutWidening)
{
    constexpr MicroReg                     value = MicroReg::virtualIntReg(100);
    const ABITypeNormalize::NormalizedType ret{.isVoid = false, .isSigned = true, .numBits = 32};
    for (const auto kind : {CallConvKind::Swag, CallConvKind::SystemVAMD64, CallConvKind::WindowsX64})
        for (const bool address : {false, true})
        {
            MicroBuilder builder(ctx);
            ABICall::materializeValueToReturnRegs(builder, kind, value, address, ret);
            const MicroInstr* inst = singleInstruction(builder);
            if (!inst || inst->op != (address ? MicroInstrOpcode::LoadRegMem : MicroInstrOpcode::LoadRegReg))
                return Result::Error;

            const auto* ops = inst->ops(builder.operands());
            if (ops[0].reg != CallConv::get(kind).intReturn || ops[1].reg != value || ops[2].opBits != MicroOpBits::B32)
                return Result::Error;
        }

    return Result::Continue;
}
SWC_TEST_END()

// A Swag callee canonicalizes its parameters, so the call site moves a narrow
// argument as it is; a C callee gets it extended.
SWC_TEST_BEGIN(ABI_NarrowArgumentExtendedForCCalleesOnly)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(100);
    const std::array   args  = {ABICall::PreparedArg{.srcReg = value, .isSigned = true, .numBits = 16}};
    for (const CallConvKind kind : {CallConvKind::Swag, CallConvKind::C})
    {
        MicroBuilder builder(ctx);
        ABICall::prepareArgs(builder, kind, args);

        bool extended = false;
        bool moved    = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadSignedExtRegReg && ops[1].reg == value)
                extended = true;
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[1].reg == value && ops[2].opBits == MicroOpBits::B64)
                moved = true;
        }
        if (kind == CallConvKind::Swag ? (extended || !moved) : (!extended || moved))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The call site extends what it receives, which the callee relies on.
SWC_TEST_BEGIN(ABI_ReceivedNarrowIntegerIsCanonicalized)
{
    constexpr MicroReg                     result = MicroReg::virtualIntReg(100);
    MicroBuilder                           builder(ctx);
    const ABITypeNormalize::NormalizedType ret{.isVoid = false, .isSigned = true, .numBits = 16};
    ABICall::materializeReturnToReg(builder, result, CallConvKind::Swag, ret);

    const MicroInstr* inst = singleInstruction(builder);
    if (!inst || inst->op != MicroInstrOpcode::LoadSignedExtRegReg)
        return Result::Error;
    const MicroInstrOperand* ops = inst->ops(builder.operands());
    if (ops[0].reg != result || ops[2].opBits != MicroOpBits::B64 || ops[3].opBits != MicroOpBits::B16)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(ABI_SwagSimdArgsUseExtendedRegistersThenWideStackSlots)
{
    const CallConv&                         swag       = CallConv::swag();
    const std::array<ABICall::ArgLayout, 8> argLayouts = {{{128, true}, {128, true}, {128, true}, {128, true}, {128, true}, {128, true}, {128, true}, {128, true}}};

    if (ABICall::argumentRegisterIndex(swag, argLayouts, 4) != 4 || ABICall::argumentRegisterIndex(swag, argLayouts, 5) != 5)
        return Result::Error;
    if (ABICall::argumentRegisterIndex(swag, argLayouts, 6) != UINT32_MAX)
        return Result::Error;
    if (ABICall::callArgStackOffset(swag, argLayouts, 6) != swag.stackShadowSpace)
        return Result::Error;
    if (ABICall::callArgStackOffset(swag, argLayouts, 7) != swag.stackShadowSpace + 16)
        return Result::Error;

    const uint32_t expectedFrameBaseSize = swag.stackShadowSpace + 32;
    const uint32_t expectedAdjust        = expectedFrameBaseSize + (swag.stackAlignment + sizeof(void*) - expectedFrameBaseSize % swag.stackAlignment) % swag.stackAlignment;
    if (ABICall::computeCallStackAdjust(CallConvKind::Swag, argLayouts) != expectedAdjust)
        return Result::Error;
}
SWC_TEST_END()

#ifdef _M_X64

namespace
{
    struct FFIStructPair32
    {
        uint32_t a;
        uint32_t b;
    };

    struct FFIStructTriple64
    {
        uint64_t a;
        uint64_t b;
        uint64_t c;
    };

    bool ffiNativeReturnTrue()
    {
        return true;
    }

    uint8_t ffiNativeAddU8(uint8_t a, uint8_t b)
    {
        return static_cast<uint8_t>(a + b);
    }

    int32_t ffiNativeAddI32(int32_t a, int32_t b)
    {
        return a + b;
    }

    int32_t ffiNativeSubtractI32(int32_t a, int32_t b)
    {
        return a - b;
    }

    uint64_t ffiNativeReenterJit(TaskContext* ctx, uint64_t depth)
    {
        if (!depth)
            return 11;

        const uint64_t   nextDepth = depth - 1;
        const std::array args      = {
            JITArgument{.typeRef = ctx->typeMgr().typeValuePtrVoid(), .valuePtr = &ctx},
            JITArgument{.typeRef = ctx->typeMgr().typeU64(), .valuePtr = &nextDepth},
        };
        uint64_t result = 0;
        SWC_ASSERT(callCaseTyped(*ctx, reinterpret_cast<void*>(&ffiNativeReenterJit), args, ctx->typeMgr().typeU64(), &result) == Result::Continue);
        return result + depth;
    }

    float ffiNativeAddF32(float a, float b)
    {
        return a + b;
    }

    double ffiNativeAddF64(double a, double b)
    {
        return a + b;
    }

    double ffiNativeSum5F64(double a, double b, double c, double d, double e)
    {
        return a + b + c + d + e;
    }

    uint64_t ffiNativeMixArgs(uint8_t a, uint16_t b, uint32_t c, uint64_t d)
    {
        return static_cast<uint64_t>(a) + static_cast<uint64_t>(b) + static_cast<uint64_t>(c) + d;
    }

    int64_t ffiNativeStackArgs(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f)
    {
        return a + b + c + d + e + f;
    }

    bool ffiNativeConsumePtr(const void* ptr)
    {
        return ptr != nullptr;
    }

    uint64_t ffiNativeStructPair32Sum(FFIStructPair32 value)
    {
        return static_cast<uint64_t>(value.a) + value.b;
    }

    uint64_t ffiNativeStructPair32Stack(uint64_t a, uint64_t b, uint64_t c, uint64_t d, FFIStructPair32 value)
    {
        return a + b + c + d + value.a + value.b;
    }

    uint64_t ffiNativeStructTriple64Mutate(FFIStructTriple64 value)
    {
        volatile uint64_t* valueA = &value.a;
        *valueA                   = *valueA + 5;
        return value.a + value.b + value.c;
    }

    uint64_t ffiNativeFifthFloat(uint64_t a, uint64_t b, uint64_t c, uint64_t d, float ratio, uint64_t tail)
    {
        return a == 11 && b == 22 && c == 33 && d == 44 && ratio == 2.0f && tail == 55 ? 12345 : 0;
    }

    struct FFIFloatVTable
    {
        decltype(&ffiNativeFifthFloat) invoke;
    };

    FFIStructPair32 ffiNativeReturnStructPair32(uint32_t a, uint32_t b)
    {
        return {.a = a, .b = b};
    }

    FFIStructTriple64 ffiNativeReturnStructTriple64(uint64_t seed)
    {
        return {.a = seed + 1, .b = seed + 2, .c = seed + 3};
    }

}

SWC_TEST_BEGIN(FFI_CallNativeNoArgBool)
{
    const TypeManager& typeMgr = ctx.typeMgr();
    bool               result  = false;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeReturnTrue), std::span<const JITArgument>{}, typeMgr.typeBool(), &result));
    if (!result)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeU8)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    constexpr uint8_t a = 19;
    constexpr uint8_t b = 23;

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeU8(), .valuePtr = &a},
        {.typeRef = typeMgr.typeU8(), .valuePtr = &b},
    };

    uint8_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeAddU8), args, typeMgr.typeU8(), &result));
    if (result != 42)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeI32)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    constexpr int32_t a = -1200;
    constexpr int32_t b = -137;

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeS32(), .valuePtr = &a},
        {.typeRef = typeMgr.typeS32(), .valuePtr = &b},
    };

    int32_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeAddI32), args, typeMgr.typeS32(), &result));
    if (result != -1337)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_ReusedInvokerReadsEachCallFrame)
{
    const TypeManager&      typeMgr = ctx.typeMgr();
    std::array<int32_t, 12> results{};
    for (uint32_t i = 0; i < results.size(); ++i)
    {
        const int32_t    a    = static_cast<int32_t>(i) * 7 - 31;
        const int32_t    b    = static_cast<int32_t>(i) + 5;
        const std::array args = {
            JITArgument{.typeRef = typeMgr.typeS32(), .valuePtr = &a},
            JITArgument{.typeRef = typeMgr.typeS32(), .valuePtr = &b},
        };
        const auto target = i % 2 ? &ffiNativeAddI32 : &ffiNativeSubtractI32;
        SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(target), args, typeMgr.typeS32(), &results[i]));
    }

    for (uint32_t i = 0; i < results.size(); ++i)
    {
        const int32_t a = static_cast<int32_t>(i) * 7 - 31;
        const int32_t b = static_cast<int32_t>(i) + 5;
        SWC_ASSERT(results[i] == (i % 2 ? a + b : a - b));
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_ReusedInvokerSupportsNestedCalls)
{
    TaskContext*     ctxPtr = &ctx;
    const uint64_t   depth  = 5;
    const std::array args   = {
        JITArgument{.typeRef = ctx.typeMgr().typeValuePtrVoid(), .valuePtr = &ctxPtr},
        JITArgument{.typeRef = ctx.typeMgr().typeU64(), .valuePtr = &depth},
    };
    uint64_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeReenterJit), args, ctx.typeMgr().typeU64(), &result));
    SWC_ASSERT(result == 26);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeF32)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    constexpr float a = 0.5f;
    constexpr float b = 1.25f;

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeF32(), .valuePtr = &a},
        {.typeRef = typeMgr.typeF32(), .valuePtr = &b},
    };

    float result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeAddF32), args, typeMgr.typeF32(), &result));
    if (result != 1.75f)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeF64)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    constexpr double a = 1.5;
    constexpr double b = 2.5;

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeF64(), .valuePtr = &a},
        {.typeRef = typeMgr.typeF64(), .valuePtr = &b},
    };

    double result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeAddF64), args, typeMgr.typeF64(), &result));
    if (result != 4.0)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeF64StackArg)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    constexpr double a = 1.0;
    constexpr double b = 2.0;
    constexpr double c = 3.0;
    constexpr double d = 4.0;
    constexpr double e = 5.0;

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeF64(), .valuePtr = &a},
        {.typeRef = typeMgr.typeF64(), .valuePtr = &b},
        {.typeRef = typeMgr.typeF64(), .valuePtr = &c},
        {.typeRef = typeMgr.typeF64(), .valuePtr = &d},
        {.typeRef = typeMgr.typeF64(), .valuePtr = &e},
    };

    double result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeSum5F64), args, typeMgr.typeF64(), &result));
    if (result != 15.0)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeMixedArgs)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    constexpr uint8_t  a = 1;
    constexpr uint16_t b = 2;
    constexpr uint32_t c = 70000;
    constexpr uint64_t d = 0;

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeU8(), .valuePtr = &a},
        {.typeRef = typeMgr.typeU16(), .valuePtr = &b},
        {.typeRef = typeMgr.typeU32(), .valuePtr = &c},
        {.typeRef = typeMgr.typeU64(), .valuePtr = &d},
    };

    uint64_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeMixArgs), args, typeMgr.typeU64(), &result));
    if (result != 70003ULL)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeStackArgs)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    constexpr int64_t a = 1;
    constexpr int64_t b = 2;
    constexpr int64_t c = 3;
    constexpr int64_t d = 4;
    constexpr int64_t e = 5;
    constexpr int64_t f = 6;

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeS64(), .valuePtr = &a},
        {.typeRef = typeMgr.typeS64(), .valuePtr = &b},
        {.typeRef = typeMgr.typeS64(), .valuePtr = &c},
        {.typeRef = typeMgr.typeS64(), .valuePtr = &d},
        {.typeRef = typeMgr.typeS64(), .valuePtr = &e},
        {.typeRef = typeMgr.typeS64(), .valuePtr = &f},
    };

    int64_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeStackArgs), args, typeMgr.typeS64(), &result));
    if (result != 21)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativePointerArg)
{
    const TypeManager& typeMgr = ctx.typeMgr();

    const void* ptr = reinterpret_cast<void*>(0x10);

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeConstValuePtrVoid(), .valuePtr = static_cast<const void*>(&ptr)},
    };

    bool result = false;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeConsumePtr), args, typeMgr.typeBool(), &result));
    if (!result)
        return Result::Error;
}
SWC_TEST_END()

// Value classification for the current small aggregate widths is shared by both conventions.
// A hook on a field counts for every type that holds it. An argument is borrowed and keeps its
// register, and a C signature keeps the platform rule.
SWC_TEST_BEGIN(ABI_SwagReturnsLifecycleStructThroughStorage)
{
    const auto&      conv    = CallConv::get(CallConvKind::Swag);
    TypeManager&     types   = ctx.typeMgr();
    constexpr auto   returns = ABITypeNormalize::Usage::Return;
    const std::array scalarField{types.typeU64()};
    const TypeRef    plain = makeStructType(ctx, scalarField);
    if (ABITypeNormalize::normalize(ctx, conv, types.get(plain), returns).isIndirect)
        return Result::Error;

    for (const auto kind : {SpecOpKind::OpDrop, SpecOpKind::OpPostCopy, SpecOpKind::OpPostMove})
    {
        const TypeRef hooked = makeStructType(ctx, scalarField);
        auto*         hook   = Symbol::make<SymbolFunction>(ctx, nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SWC_RESULT(types.get(hooked).payloadSymStruct().registerSpecOp(*hook, kind));

        const std::array holderField{hooked};
        const TypeRef    holder = makeStructType(ctx, holderField);
        for (const TypeRef typeRef : {hooked, holder})
        {
            const auto result = ABITypeNormalize::normalize(ctx, conv, types.get(typeRef), returns);
            if (!result.isIndirect || result.indirectSize != sizeof(uint64_t))
                return Result::Error;

            const auto argument = ABITypeNormalize::normalize(ctx, conv, types.get(typeRef), ABITypeNormalize::Usage::Argument);
            if (argument.isIndirect != ABITypeNormalize::normalize(ctx, conv, types.get(plain), ABITypeNormalize::Usage::Argument).isIndirect)
                return Result::Error;
            if (ABITypeNormalize::normalize(ctx, CallConv::get(CallConvKind::WindowsX64), types.get(typeRef), returns).isIndirect)
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(ABI_SwagStructArgPassingMatchesNative)
{
    const CallConv& swag = CallConv::swag();
    const CallConv& c    = CallConv::get(CallConvKind::C);

    for (const uint32_t size : {1u, 2u, 4u, 8u, 3u, 16u, 24u})
    {
        if (swag.classifyStructArgPassing(size) != c.classifyStructArgPassing(size))
            return Result::Error;
    }

    if (swag.classifyStructArgPassing(sizeof(FFIStructPair32)) != StructArgPassingKind::ByValue)
        return Result::Error;
    if (swag.classifyStructArgPassing(sizeof(FFIStructTriple64)) != StructArgPassingKind::ByReference)
        return Result::Error;
    if (swag.structArgPassing.passByReferenceNeedsCopy)
        return Result::Error;
    if (!c.structArgPassing.passByReferenceNeedsCopy)
        return Result::Error;
}
SWC_TEST_END()

namespace
{
    struct FFITinyPair8
    {
        uint8_t a;
        uint8_t b;
    };

    struct FFIPointL
    {
        int32_t x;
        int32_t y;
    };

    // The native harness calls C-entry functions; their function-pointer parameters and
    // table entries also use C so the test exercises both native interop directions.
    Result runSwagFunctionValueInterop(const TaskContext& ctx, std::string_view buildCfg)
    {
        static constexpr std::string_view SOURCE     = R"(#global private

struct Pair
{
    x: u32
    y: u32
}

struct Tiny
{
    a: u8
    b: u8
}

struct PtL
{
    x: s32
    y: s32
}

struct Triple
{
    a: u64
    b: u64
    c: u64
}

#[Swag.CallingConvention(.C)]
alias NativePairReg = func(u64, Pair, u64)->u64
#[Swag.CallingConvention(.C)]
alias NativePairStack = func(u64, u64, u64, u64, Pair)->u64
#[Swag.CallingConvention(.C)]
alias NativeTinyReg = func(u64, Tiny)->u64
#[Swag.CallingConvention(.C)]
alias NativeDragEnter = func(u64, u64, u32, PtL, *u32)->s32
#[Swag.CallingConvention(.C)]
alias NativeTripleCallback = func(Triple)->u64
#[Swag.CallingConvention(.C)]
alias NativeLargeOutbound = func(NativeTripleCallback)->u64

#[Swag.CallingConvention(.C)]
func probePairReg(a: u64, p: Pair, b: u64)->u64
{
    return a * 1000000 + cast(u64, p.x) * 1000 + cast(u64, p.y) + b
}

#[Swag.CallingConvention(.C)]
func probePairStack(a: u64, b: u64, c: u64, d: u64, p: Pair)->u64
{
    return a + b + c + d + cast(u64, p.x) * 3 + cast(u64, p.y)
}

#[Swag.CallingConvention(.C)]
func probeTinyReg(a: u64, t: Tiny)->u64
{
    return a + cast(u64, t.a) * 100 + cast(u64, t.b)
}

// The exact shape of IDropTarget.DragEnter/Drop: the aggregate rides the fourth register
// slot and a pointer argument follows on the stack.
#[Swag.CallingConvention(.C)]
func probeDragEnter(itf: u64, dataObj: u64, keyState: u32, pt: PtL, effect: *u32)->s32
{
    deref effect = cast(u32, pt.x + pt.y) + keyState
    return cast(s32, itf + dataObj) + pt.x * 1000 + pt.y
}

#[Swag.CallingConvention(.C)]
func probeLargeOutbound(target: NativeTripleCallback)->u64
{
    var value: Triple = {a: 10, b: 20, c: 30}
    let original = ref value
    let result = target(value)
    return result * 100 + original.a
}

#[Swag.CallingConvention(.C)]
alias NativeFloatCallback = func(u64, u64, u64, u64, f32, u64)->u64

#[Swag.CallingConvention(.C)]
func probeFloatInbound(a: u64, b: u64, c: u64, d: u64, ratio: f32, tail: u64)->u64
{
    return a == 11 and b == 22 and c == 33 and d == 44 and ratio == 2.0_f32 and tail == 55 ? 12345 : 0
}

#[Swag.CallingConvention(.C)]
func probeFloatOutbound(target: NativeFloatCallback)->u64
{
    return target(11, 22, 33, 44, 2.0_f32, 55)
}

#[Swag.CallingConvention(.C)]
struct NativeFloatVtbl
{
    invoke: NativeFloatCallback
}

#[Swag.CallingConvention(.C)]
func probeFloatVtbl(vtbl: *NativeFloatVtbl)->u64
{
    return vtbl.invoke(11, 22, 33, 44, 2.0_f32, 55)
}

var GProbePairReg: NativePairReg = ref probePairReg
var GProbePairStack: NativePairStack = ref probePairStack
var GProbeTinyReg: NativeTinyReg = ref probeTinyReg
var GProbeDragEnter: NativeDragEnter = ref probeDragEnter
var GProbeLargeOutbound: NativeLargeOutbound = ref probeLargeOutbound
var GProbeFloatInbound: NativeFloatCallback = ref probeFloatInbound
#[Swag.CallingConvention(.C)]
alias NativeFloatOutbound = func(NativeFloatCallback)->u64
#[Swag.CallingConvention(.C)]
alias NativeFloatVtblProbe = func(*NativeFloatVtbl)->u64
var GProbeFloatOutbound: NativeFloatOutbound = ref probeFloatOutbound
var GProbeFloatVtbl: NativeFloatVtblProbe = ref probeFloatVtbl
)";
        const fs::path                    sourcePath = Unittest::makeTestSourcePath("ABI", std::format("CallSwagFunctionValueInterop_{}", buildCfg));

        CommandLine cmdLine;
        cmdLine.command     = CommandKind::Test;
        cmdLine.buildCfg    = Utf8(buildCfg);
        cmdLine.backendKind = Runtime::BuildCfgBackendKind::Executable;
        cmdLine.name        = std::format("abi_function_value_interop_{}", buildCfg);
        cmdLine.files.insert(sourcePath);
        CommandLineParser::refreshBuildCfg(cmdLine);

        const uint64_t   errorsBefore = Stats::getNumErrors();
        CompilerInstance compiler(ctx.global(), cmdLine);
        Unittest::registerTestSource(compiler, sourcePath, SOURCE);
        Command::sema(compiler);
        if (Stats::getNumErrors() != errorsBefore)
        {
            std::println(stderr, "FFI interop [{}]: errors after sema", buildCfg);
            return Result::Error;
        }

        NativeBackendBuilder nativeBuilder(compiler, false);
        if (nativeBuilder.prepare() != Result::Continue || Stats::getNumErrors() != errorsBefore)
        {
            std::println(stderr, "FFI interop [{}]: native builder cannot prepare", buildCfg);
            return Result::Error;
        }

        TaskContext compilerCtx(compiler);

        const auto                   initTargets = compiler.nativeGlobalFunctionInitTargetsSnapshot();
        SmallVector<SymbolFunction*> probes;
        for (const std::string_view name : {"probePairReg", "probePairStack", "probeTinyReg", "probeDragEnter", "probeLargeOutbound", "probeFloatInbound", "probeFloatOutbound", "probeFloatVtbl"})
        {
            SymbolFunction* probe = nullptr;
            for (SymbolFunction* function : initTargets)
            {
                if (function && function->name(compilerCtx) == name)
                {
                    probe = function;
                    break;
                }
            }

            if (!probe)
            {
                std::println(stderr, "FFI interop [{}]: probe '{}' not found in {} init targets", buildCfg, name, initTargets.size());
                return Result::Error;
            }
            probes.push_back(probe);
        }

        while (true)
        {
            const Result jitBatchResult = SymbolFunction::jitBatch(compilerCtx, probes.span());
            if (jitBatchResult == Result::Continue)
                break;
            if (jitBatchResult == Result::Error)
            {
                std::println(stderr, "FFI interop [{}]: jitBatch returned error", buildCfg);
                return Result::Error;
            }

            Sema::waitDone(compilerCtx, compilerCtx.compiler().jobClientId());
            if (Stats::hasError() || compilerCtx.state().jitEmissionError)
            {
                std::println(stderr, "FFI interop [{}]: jitBatch wait reported an error", buildCfg);
                return Result::Error;
            }
        }

        const auto pairReg = reinterpret_cast<uint64_t (*)(uint64_t, FFIStructPair32, uint64_t)>(probes[0]->jitEntryAddress());
        if (!pairReg)
        {
            std::println(stderr, "FFI interop [{}]: probePairReg has no jit entry", buildCfg);
            return Result::Error;
        }
        if (const uint64_t got = pairReg(7, {.a = 18, .b = 24}, 3); got != 7018027ULL)
        {
            std::println(stderr, "FFI interop [{}]: probePairReg answered {}", buildCfg, got);
            return Result::Error;
        }

        const auto pairStack = reinterpret_cast<uint64_t (*)(uint64_t, uint64_t, uint64_t, uint64_t, FFIStructPair32)>(probes[1]->jitEntryAddress());
        if (!pairStack)
        {
            std::println(stderr, "FFI interop [{}]: probePairStack has no jit entry", buildCfg);
            return Result::Error;
        }
        if (const uint64_t got = pairStack(1, 2, 3, 4, {.a = 10, .b = 20}); got != 60ULL)
        {
            std::println(stderr, "FFI interop [{}]: probePairStack answered {}", buildCfg, got);
            return Result::Error;
        }

        const auto tinyReg = reinterpret_cast<uint64_t (*)(uint64_t, FFITinyPair8)>(probes[2]->jitEntryAddress());
        if (!tinyReg)
        {
            std::println(stderr, "FFI interop [{}]: probeTinyReg has no jit entry", buildCfg);
            return Result::Error;
        }
        if (const uint64_t got = tinyReg(5, {.a = 2, .b = 9}); got != 214ULL)
        {
            std::println(stderr, "FFI interop [{}]: probeTinyReg answered {}", buildCfg, got);
            return Result::Error;
        }

        const auto dragEnter = reinterpret_cast<int32_t (*)(uint64_t, uint64_t, uint32_t, FFIPointL, uint32_t*)>(probes[3]->jitEntryAddress());
        if (!dragEnter)
        {
            std::println(stderr, "FFI interop [{}]: probeDragEnter has no jit entry", buildCfg);
            return Result::Error;
        }

        uint32_t effect = 0;
        if (const int32_t got = dragEnter(1, 2, 5, {.x = 30, .y = 12}, &effect); got != 30015 || effect != 47)
        {
            std::println(stderr, "FFI interop [{}]: probeDragEnter answered {} with effect {}", buildCfg, got, effect);
            return Result::Error;
        }

        const auto largeOutbound = reinterpret_cast<uint64_t (*)(uint64_t (*)(FFIStructTriple64))>(probes[4]->jitEntryAddress());
        if (!largeOutbound)
        {
            std::println(stderr, "FFI interop [{}]: probeLargeOutbound has no jit entry", buildCfg);
            return Result::Error;
        }
        if (const uint64_t got = largeOutbound(&ffiNativeStructTriple64Mutate); got != 6510)
        {
            std::println(stderr, "FFI interop [{}]: probeLargeOutbound answered {}", buildCfg, got);
            return Result::Error;
        }

        const auto floatInbound = reinterpret_cast<uint64_t (*)(uint64_t, uint64_t, uint64_t, uint64_t, float, uint64_t)>(probes[5]->jitEntryAddress());
        if (!floatInbound || floatInbound(11, 22, 33, 44, 2.0f, 55) != 12345)
        {
            std::println(stderr, "FFI interop [{}]: fifth float was not received from native code", buildCfg);
            return Result::Error;
        }

        const auto floatOutbound = reinterpret_cast<uint64_t (*)(uint64_t (*)(uint64_t, uint64_t, uint64_t, uint64_t, float, uint64_t))>(probes[6]->jitEntryAddress());
        if (!floatOutbound || floatOutbound(&ffiNativeFifthFloat) != 12345)
        {
            std::println(stderr, "FFI interop [{}]: fifth float was not passed to native code", buildCfg);
            return Result::Error;
        }

        const auto           floatVtbl = reinterpret_cast<uint64_t (*)(const FFIFloatVTable*)>(probes[7]->jitEntryAddress());
        const FFIFloatVTable nativeVtbl{&ffiNativeFifthFloat};
        if (!floatVtbl || floatVtbl(&nativeVtbl) != 12345)
        {
            std::println(stderr, "FFI interop [{}]: vtable call used the wrong convention", buildCfg);
            return Result::Error;
        }

        return Result::Continue;
    }
}

SWC_TEST_BEGIN(FFI_CallSwagFunctionValueInteropDevMode)
{
    SWC_RESULT(runSwagFunctionValueInterop(ctx, "devmode"));
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallSwagFunctionValueInteropRelease)
{
    SWC_RESULT(runSwagFunctionValueInterop(ctx, "release"));
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeStructByValueRegister)
{
    if (CallConv::get(CallConvKind::C).classifyStructArgPassing(sizeof(FFIStructPair32)) != StructArgPassingKind::ByValue)
        return Result::Continue;

    const TypeManager& typeMgr = ctx.typeMgr();

    const std::array fieldTypes = {
        typeMgr.typeU32(),
        typeMgr.typeU32(),
    };
    const TypeRef structTypeRef = makeStructType(ctx, fieldTypes);

    constexpr FFIStructPair32      value = {.a = 18, .b = 24};
    const SmallVector<JITArgument> args  = {
        {.typeRef = structTypeRef, .valuePtr = &value},
    };

    uint64_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeStructPair32Sum), args, typeMgr.typeU64(), &result));
    if (result != 42)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeStructByValueStack)
{
    if (CallConv::get(CallConvKind::C).classifyStructArgPassing(sizeof(FFIStructPair32)) != StructArgPassingKind::ByValue)
        return Result::Continue;

    const TypeManager& typeMgr = ctx.typeMgr();

    const std::array fieldTypes = {
        typeMgr.typeU32(),
        typeMgr.typeU32(),
    };
    const TypeRef structTypeRef = makeStructType(ctx, fieldTypes);

    constexpr uint64_t        a     = 1;
    constexpr uint64_t        b     = 2;
    constexpr uint64_t        c     = 3;
    constexpr uint64_t        d     = 4;
    constexpr FFIStructPair32 value = {.a = 10, .b = 20};

    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeU64(), .valuePtr = &a},
        {.typeRef = typeMgr.typeU64(), .valuePtr = &b},
        {.typeRef = typeMgr.typeU64(), .valuePtr = &c},
        {.typeRef = typeMgr.typeU64(), .valuePtr = &d},
        {.typeRef = structTypeRef, .valuePtr = &value},
    };

    uint64_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeStructPair32Stack), args, typeMgr.typeU64(), &result));
    if (result != 40)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeStructByReferenceCopy)
{
    if (CallConv::get(CallConvKind::C).classifyStructArgPassing(sizeof(FFIStructTriple64)) != StructArgPassingKind::ByReference)
        return Result::Continue;

    const TypeManager& typeMgr = ctx.typeMgr();

    const std::array fieldTypes = {
        typeMgr.typeU64(),
        typeMgr.typeU64(),
        typeMgr.typeU64(),
    };
    const TypeRef structTypeRef = makeStructType(ctx, fieldTypes);

    FFIStructTriple64              value = {.a = 10, .b = 20, .c = 30};
    const SmallVector<JITArgument> args  = {
        {.typeRef = structTypeRef, .valuePtr = &value},
    };

    uint64_t result = 0;
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeStructTriple64Mutate), args, typeMgr.typeU64(), &result));
    if (result != 65)
        return Result::Error;
    if (value.a != 10 || value.b != 20 || value.c != 30)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeStructReturnByValueRegister)
{
    if (CallConv::get(CallConvKind::C).classifyStructReturnPassing(sizeof(FFIStructPair32)) != StructArgPassingKind::ByValue)
        return Result::Continue;

    const TypeManager& typeMgr = ctx.typeMgr();

    const std::array fieldTypes = {
        typeMgr.typeU32(),
        typeMgr.typeU32(),
    };
    const TypeRef structTypeRef = makeStructType(ctx, fieldTypes);

    constexpr uint32_t             a    = 11;
    constexpr uint32_t             b    = 31;
    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeU32(), .valuePtr = &a},
        {.typeRef = typeMgr.typeU32(), .valuePtr = &b},
    };

    FFIStructPair32 result = {};
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeReturnStructPair32), args, structTypeRef, &result));
    if (result.a != a || result.b != b)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FFI_CallNativeStructReturnByReference)
{
    if (CallConv::get(CallConvKind::C).classifyStructReturnPassing(sizeof(FFIStructTriple64)) != StructArgPassingKind::ByReference)
        return Result::Continue;

    const TypeManager& typeMgr = ctx.typeMgr();

    const std::array fieldTypes = {
        typeMgr.typeU64(),
        typeMgr.typeU64(),
        typeMgr.typeU64(),
    };
    const TypeRef structTypeRef = makeStructType(ctx, fieldTypes);

    constexpr uint64_t             seed = 39;
    const SmallVector<JITArgument> args = {
        {.typeRef = typeMgr.typeU64(), .valuePtr = &seed},
    };

    FFIStructTriple64 result = {};
    SWC_RESULT(callCaseTyped(ctx, reinterpret_cast<void*>(&ffiNativeReturnStructTriple64), args, structTypeRef, &result));
    if (result.a != 40 || result.b != 41 || result.c != 42)
        return Result::Error;
}
SWC_TEST_END()

#endif
SWC_END_NAMESPACE();

#endif

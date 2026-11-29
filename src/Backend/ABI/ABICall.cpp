#include "pch.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABICall.SystemV.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_CALL_PUSH_SIZE  = sizeof(void*);
    constexpr uint32_t K_NO_ARG_REGISTER = UINT32_MAX;

    bool requiresRegisterArgHomeSlot(const ABICall::PreparedArg& arg);

    bool needsRegisterHome(const ABICall::Arg&)
    {
        return false;
    }

    bool needsRegisterHome(const ABICall::PreparedArg& arg)
    {
        return requiresRegisterArgHomeSlot(arg);
    }

    struct CallArgMasks
    {
        uint8_t       ints = 0;
        CallFloatArgs floats;

        bool hasStackArgs        = false;
        bool hasRegisterHomeSlot = false;
    };

    CallArgMasks computeCallArgMasks(const CallConv& conv, std::span<const ABICall::ArgLayout> argLayouts)
    {
        CallArgMasks              result;
        ABICall::ArgRegisterState registerState;

        for (uint32_t i = 0; i < argLayouts.size(); ++i)
        {
            const ABICall::ArgLayout& arg      = argLayouts[i];
            const uint32_t            regIndex = registerState.next(conv, i, arg.isFloat);
            if (regIndex == K_NO_ARG_REGISTER)
            {
                result.hasStackArgs = true;
                continue;
            }

            if (arg.needsHome)
                result.hasRegisterHomeSlot = true;

            if (regIndex >= 8)
                continue;

            const uint8_t mask = static_cast<uint8_t>(1u << regIndex);
            if (arg.isFloat)
                result.floats.setWidth(regIndex, arg.numBits);
            else
                result.ints |= mask;
        }

        return result;
    }

    struct PreparedCallStackAdjust
    {
        uint32_t before  = 0;
        uint32_t restore = 0;
    };

    template<typename T>
    SmallVector<ABICall::ArgLayout> collectArgLayouts(std::span<const T> args)
    {
        SmallVector<ABICall::ArgLayout> result;
        result.reserve(args.size());
        for (const T& arg : args)
            result.push_back({.numBits = static_cast<uint8_t>(arg.numBits ? arg.numBits : 64), .isFloat = arg.isFloat, .needsHome = needsRegisterHome(arg)});

        return result;
    }

    bool hasWideStackArg(const CallConv& conv, std::span<const ABICall::ArgLayout> argLayouts, uint32_t firstStackIndex)
    {
        for (uint32_t i = firstStackIndex; i < argLayouts.size(); ++i)
        {
            const ABICall::ArgLayout& arg = argLayouts[i];
            if (arg.isFloat && arg.numBits == 128 && !conv.canPassArgInRegister(i, arg.isFloat))
                return true;
        }

        return false;
    }

    void emitCallArgs(MicroBuilder& builder, const CallConv& conv, std::span<const ABICall::Arg> args, MicroReg regBase, MicroReg regTmp)
    {
        // The JIT bridge expands the packed argument array into ABI locations.
        if (args.empty())
            return;

        const auto numArgs = static_cast<uint32_t>(args.size());
        builder.emitLoadRegPtrImm(regBase, reinterpret_cast<uint64_t>(args.data()));

        // Store stack arguments first, while scratch registers can still be used freely.
        ABICall::ArgRegisterState registerState;
        ABICall::ArgStackState    stackState;
        for (uint32_t i = 0; i < numArgs; ++i)
        {
            const ABICall::Arg& arg = args[i];
            if (registerState.next(conv, i, arg.isFloat) != K_NO_ARG_REGISTER)
                continue;

            const uint64_t    argAddr     = static_cast<uint64_t>(i) * sizeof(ABICall::Arg);
            const MicroOpBits argBits     = arg.isFloat ? microOpBitsFromBitWidth(arg.numBits) : MicroOpBits::B64;
            const uint64_t    stackOffset = stackState.next(conv, arg.numBits ? arg.numBits : 64);
            if (argBits == MicroOpBits::B128)
            {
                builder.emitLoadRegMem(conv.floatReturn, regBase, argAddr, argBits);
                builder.emitLoadMemReg(conv.stackPointer, stackOffset, conv.floatReturn, argBits);
                continue;
            }

            builder.emitLoadRegMem(regTmp, regBase, argAddr, argBits);
            builder.emitLoadMemReg(conv.stackPointer, stackOffset, regTmp, argBits);
        }

        registerState = {};
        for (uint32_t i = 0; i < numArgs; ++i)
        {
            const ABICall::Arg& arg      = args[i];
            const uint32_t      regIndex = registerState.next(conv, i, arg.isFloat);
            if (regIndex == K_NO_ARG_REGISTER)
                continue;

            const uint64_t    argAddr = static_cast<uint64_t>(i) * sizeof(ABICall::Arg);
            const MicroOpBits argBits = arg.isFloat ? microOpBitsFromBitWidth(arg.numBits) : MicroOpBits::B64;
            if (arg.isFloat)
                builder.emitLoadRegMem(conv.floatArgRegs[regIndex], regBase, argAddr, argBits);
            else
                builder.emitLoadRegMem(conv.intArgRegs[regIndex], regBase, argAddr, argBits);
        }
    }

    MicroOpBits preparedArgBits(const ABICall::PreparedArg& arg)
    {
        if (arg.isFloat)
        {
            const MicroOpBits bits = microOpBitsFromBitWidth(arg.numBits);
            SWC_ASSERT(bits != MicroOpBits::Zero);
            return bits;
        }

        return MicroOpBits::B64;
    }

    bool needsCanonicalIntExtension(uint8_t numBits)
    {
        return numBits && numBits < 64;
    }

    // In the Swag convention the receiver canonicalizes a narrow integer: the
    // callee its parameters on entry, the call site the value it gets back.
    // The sender then moves only the value's own bits. A C convention keeps
    // the platform ABI's extension on both sides.
    bool senderExtendsNarrowInts(CallConvKind callConvKind)
    {
        return callConvKind != CallConvKind::Swag;
    }

    // Moves an integer value's own bits into a register: bytes and words as a
    // whole register, which the allocator merges, dwords with the move that
    // clears the upper half, free after a 32-bit write.
    void loadIntValueToReg(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint8_t numBits)
    {
        const MicroOpBits valueBits = ABICall::valueBits(numBits);
        builder.emitLoadRegReg(dstReg, srcReg, valueBits == MicroOpBits::B32 ? MicroOpBits::B32 : MicroOpBits::B64);
    }

    void loadIntArgToReg(MicroBuilder& builder, CallConvKind callConvKind, MicroReg dstReg, const ABICall::PreparedArg& arg)
    {
        if (senderExtendsNarrowInts(callConvKind))
            ABICall::loadCanonicalIntToReg(builder, dstReg, arg.srcReg, arg.numBits, arg.isSigned);
        else
            loadIntValueToReg(builder, dstReg, arg.srcReg, arg.numBits);
    }

    MicroReg prepareSystemVCall(MicroBuilder& builder, const CallConv& conv, const CallFloatArgs floats, MicroReg targetReg = MicroReg::invalid())
    {
        if (!conv.isSystemVAMD64)
            return targetReg;

        // AL carries the number of vector argument registers on a variadic call.
        // Calls without a known prototype prepare it conservatively.
        if (targetReg == conv.intReturn)
        {
            MicroReg scratch, unused;
            SWC_INTERNAL_CHECK(conv.tryPickIntScratchRegs(scratch, unused));
            builder.emitLoadRegReg(scratch, targetReg, MicroOpBits::B64);
            targetReg = scratch;
        }
        uint32_t count = 0;
        for (uint32_t index = 0; index < 8; ++index)
        {
            if (floats.laneMask(index))
                count = index + 1;
        }
        builder.emitLoadRegImm(conv.intReturn, ApInt(count, 32), MicroOpBits::B32);
        return targetReg;
    }

    void emitReturnWriteBack(MicroBuilder& builder, const CallConv& conv, const ABICall::Return& ret, MicroReg regBase)
    {
        if (ret.isVoid || ret.isIndirect)
            return;

        if (conv.isSystemVAMD64)
        {
            ABICall::storeSystemVReturn(builder, ret);
            return;
        }
        SWC_ASSERT(ret.valuePtr != nullptr);
        const MicroOpBits retBits = ABICall::valueBits(ret.numBits);
        builder.emitLoadRegPtrImm(regBase, reinterpret_cast<uint64_t>(ret.valuePtr));
        if (ret.isFloat)
            builder.emitLoadMemReg(regBase, 0, conv.floatReturn, retBits);
        else
            builder.emitLoadMemReg(regBase, 0, conv.intReturn, retBits);
    }

    PreparedCallStackAdjust computePreparedCallStackAdjust(CallConvKind callConvKind, const ABICall::PreparedCall& preparedCall)
    {
        // prepareArgs may already have reserved call space; restore it without reserving twice.
        PreparedCallStackAdjust result;
        if (preparedCall.stackAlreadyAdjusted)
        {
            result.restore = preparedCall.stackAdjust;
            return result;
        }

        // An unadjusted independent-bank call contains only register arguments;
        // its total count does not describe how many arguments spill to the stack.
        result.before  = CallConv::get(callConvKind).independentArgBanks ? ABICall::computeCallStackAdjust(callConvKind, 0) : ABICall::computeCallStackAdjust(callConvKind, preparedCall.numPreparedArgs);
        result.restore = result.before;
        return result;
    }

    void forbidOtherArgRegs(MicroBuilder& builder, MicroReg virtualReg, MicroRegSpan argRegs, uint32_t allowedIndex)
    {
        if (!virtualReg.isVirtual())
            return;

        SWC_ASSERT(allowedIndex < argRegs.size());
        SmallVector<MicroReg> forbiddenRegs;
        forbiddenRegs.reserve(!argRegs.empty() ? argRegs.size() - 1 : 0);
        forbiddenRegs.append(argRegs.data(), allowedIndex);
        forbiddenRegs.append(argRegs.data() + allowedIndex + 1, argRegs.size() - allowedIndex - 1);

        builder.addVirtualRegForbiddenPhysRegs(virtualReg, forbiddenRegs);
    }

    void emitCallStackAdjust(MicroBuilder& builder, const CallConv& conv, uint32_t stackAdjust, MicroOp op)
    {
        if (stackAdjust)
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(stackAdjust, 64), op, MicroOpBits::B64);
    }

    void callAlignedSymbol(MicroBuilder& builder, const CallConvKind callConvKind, const Symbol* targetSymbol, const ABICall::PreparedCall& preparedCall, const ABICall::Return& ret)
    {
        const MicroReg target = MicroReg::intReg(11);
        builder.emitLoadRegPtrReloc(target, 0, ConstantRef::invalid(), targetSymbol);
        ABICall::callReg(builder, callConvKind, target, preparedCall, ret);
    }

    void forbidFloatBitCarrierIntArgRegs(MicroBuilder& builder, const CallConv& conv, const ABICall::PreparedArg& arg)
    {
        if (!arg.isFloat || !arg.srcReg.isVirtualInt())
            return;

        // Float immediates can be lowered through integer virtual regs that carry raw IEEE bits.
        // Those temporaries must stay out of integer ABI arg lanes or they can clobber live int args.
        builder.addVirtualRegForbiddenPhysRegs(arg.srcReg, conv.intArgRegs);
    }

    // An integer loaded from memory goes straight into its lane when its
    // address is pinned to that lane, as the call lowering pins it: no other
    // lane's load can overwrite the address first.
    bool requiresRegisterArgHomeSlot(const ABICall::PreparedArg& arg)
    {
        if (arg.isFloat && arg.numBits == 128)
            return false;

        if (arg.isAddressed)
            return arg.isFloat || !arg.constrainToArgLane || !arg.srcReg.isVirtualInt();

        if (arg.isFloat)
            return !arg.srcReg.isVirtualFloat();

        return !arg.srcReg.isVirtualInt();
    }

    void emitReturnWriteBackIfNeeded(MicroBuilder& builder, const CallConv& conv, const ABICall::Return& ret)
    {
        if (ret.isVoid || ret.isIndirect)
            return;

        MicroReg   regBase, regTmp;
        const bool hasScratchRegs = conv.tryPickIntScratchRegs(regBase, regTmp);
        SWC_INTERNAL_CHECK(hasScratchRegs);
        SWC_INTERNAL_CHECK(regBase.isValid());
        SWC_INTERNAL_CHECK(regTmp.isValid());

        emitReturnWriteBack(builder, conv, ret, regBase);
    }

    template<auto EmitCall>
    SWC_FORCE_INLINE void emitPreparedSymbolCall(MicroBuilder& builder, const CallConvKind callConvKind, const Symbol* targetSymbol, const MicroReg targetReg, const ABICall::PreparedCall& preparedCall, const ABICall::Return& ret)
    {
        SWC_ASSERT(targetSymbol != nullptr);
        SWC_UNUSED(targetReg);
        if (preparedCall.stackAlignmentLog2)
            return callAlignedSymbol(builder, callConvKind, targetSymbol, preparedCall, ret);

        const PreparedCallStackAdjust stackAdjust = computePreparedCallStackAdjust(callConvKind, preparedCall);
        const CallConv&               conv        = CallConv::get(callConvKind);

        const auto& targetFunction        = targetSymbol->cast<SymbolFunction>();
        const bool  fixedSystemVPrototype = conv.isSystemVAMD64 && targetFunction.isSemaCompleted() && !targetFunction.hasVariadicParam();

        emitCallStackAdjust(builder, conv, stackAdjust.before, MicroOp::Subtract);
        if (!fixedSystemVPrototype)
            prepareSystemVCall(builder, conv, preparedCall.floatArgMask);
        (builder.*EmitCall)(targetSymbol, callConvKind, preparedCall.intArgMask, preparedCall.floatArgMask, fixedSystemVPrototype);
        emitReturnWriteBackIfNeeded(builder, conv, ret);
        emitCallStackAdjust(builder, conv, stackAdjust.restore, MicroOp::Add);
    }
}

void ABICall::loadCanonicalIntFromMemToReg(MicroBuilder& builder, MicroReg dstReg, MicroReg srcBaseReg, uint64_t srcOffset, uint8_t numBits, bool isSigned)
{
    const MicroOpBits srcBits = ABICall::valueBits(numBits);
    if (!needsCanonicalIntExtension(numBits))
    {
        builder.emitLoadRegMem(dstReg, srcBaseReg, srcOffset, srcBits);
        return;
    }

    if (isSigned)
        builder.emitLoadSignedExtendRegMem(dstReg, srcBaseReg, srcOffset, MicroOpBits::B64, srcBits);
    else
        builder.emitLoadZeroExtendRegMem(dstReg, srcBaseReg, srcOffset, MicroOpBits::B64, srcBits);
}

void ABICall::loadCanonicalIntToReg(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint8_t numBits, bool isSigned)
{
    const MicroOpBits srcBits = ABICall::valueBits(numBits);
    if (!needsCanonicalIntExtension(numBits))
    {
        builder.emitLoadRegReg(dstReg, srcReg, srcBits);
        return;
    }

    if (isSigned)
        builder.emitLoadSignedExtendRegReg(dstReg, srcReg, MicroOpBits::B64, srcBits);
    else
        builder.emitLoadZeroExtendRegReg(dstReg, srcReg, MicroOpBits::B64, srcBits);
}

uint32_t ABICall::argumentIndexForFunctionParameter(TaskContext& ctx, CallConvKind callConvKind, TypeRef returnTypeRef, uint32_t parameterIndex)
{
    const CallConv&                        callConv      = CallConv::get(callConvKind);
    const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(ctx, callConv, ctx.typeMgr().get(returnTypeRef), ABITypeNormalize::Usage::Return);
    if (normalizedRet.isIndirect)
        return parameterIndex + 1;

    return parameterIndex;
}

uint32_t ABICall::argumentRegisterIndex(const CallConv& conv, std::span<const ArgLayout> argLayouts, uint32_t argIndex)
{
    SWC_ASSERT(argIndex < argLayouts.size());

    const bool isFloat = argLayouts[argIndex].isFloat;
    if (!conv.independentArgBanks)
        return conv.canPassArgInRegister(argIndex, isFloat) ? argIndex : K_NO_ARG_REGISTER;

    uint32_t laneIndex = 0;
    for (uint32_t i = 0; i < argIndex; ++i)
        laneIndex += argLayouts[i].isFloat == isFloat ? 1u : 0u;

    const size_t laneCount = isFloat ? conv.floatArgRegs.size() : conv.intArgRegs.size();
    return laneIndex < laneCount ? laneIndex : K_NO_ARG_REGISTER;
}

uint64_t ABICall::callArgStackOffset(const CallConv& conv, uint32_t argIndex)
{
    // Register arguments also get home slots so the same offset rule works for all args.
    const uint32_t stackSlotSize = conv.stackSlotSize();
    const uint32_t numRegArgs    = conv.numArgRegisterSlots();
    if (argIndex < numRegArgs)
        return static_cast<uint64_t>(argIndex) * stackSlotSize;

    return conv.stackShadowSpace + static_cast<uint64_t>(argIndex - numRegArgs) * stackSlotSize;
}

uint64_t ABICall::callArgStackOffset(const CallConv& conv, std::span<const ArgLayout> argLayouts, uint32_t argIndex)
{
    SWC_ASSERT(argIndex < argLayouts.size());
    if (conv.independentArgBanks)
    {
        const uint32_t   stackSlotSize = conv.stackSlotSize();
        uint64_t         stackBytes    = 0;
        uint64_t         homeBytes     = 0;
        ArgRegisterState registerState;

        for (uint32_t i = 0; i < argLayouts.size(); ++i)
        {
            const ArgLayout& arg = argLayouts[i];
            if (registerState.nextIndependent(conv, arg.isFloat) != K_NO_ARG_REGISTER)
            {
                if (i < argIndex && arg.needsHome)
                    homeBytes += stackSlotSize;

                continue;
            }

            const uint32_t argBytes = std::max(stackSlotSize, static_cast<uint32_t>(arg.numBits) / 8);
            if (argBytes > stackSlotSize)
                stackBytes = (stackBytes + argBytes - 1) & ~static_cast<uint64_t>(argBytes - 1);

            if (i == argIndex)
                return stackBytes;

            stackBytes += argBytes;
        }

        return stackBytes + homeBytes;
    }

    const uint32_t numRegArgs = conv.numArgRegisterSlots();
    if (!hasWideStackArg(conv, argLayouts, numRegArgs))
        return callArgStackOffset(conv, argIndex);

    const uint32_t stackSlotSize = conv.stackSlotSize();
    if (conv.canPassArgInRegister(argIndex, argLayouts[argIndex].isFloat))
        return static_cast<uint64_t>(argIndex) * stackSlotSize;

    uint64_t result = conv.stackShadowSpace;
    for (uint32_t i = numRegArgs; i < argIndex; ++i)
    {
        if (conv.canPassArgInRegister(i, argLayouts[i].isFloat))
            continue;

        const uint32_t argSize = std::max(stackSlotSize, static_cast<uint32_t>(argLayouts[i].numBits) / 8);
        result += argSize;
    }

    return result;
}

uint64_t ABICall::incomingArgStackOffset(const CallConv& conv, uint32_t argIndex)
{
    // Callee incoming frame adds return address above the ABI argument area.
    return sizeof(void*) + callArgStackOffset(conv, argIndex);
}

uint64_t ABICall::incomingArgStackOffset(const CallConv& conv, std::span<const ArgLayout> argLayouts, uint32_t argIndex)
{
    return sizeof(void*) + callArgStackOffset(conv, argLayouts, argIndex);
}

uint64_t ABICall::incomingArgFrameOffset(const CallConv& conv, uint32_t argIndex)
{
    // With a frame pointer prolog (`push rbp; mov rbp, rsp`), incoming args are above saved rbp + return address.
    return sizeof(void*) + incomingArgStackOffset(conv, argIndex);
}

uint64_t ABICall::incomingArgFrameOffset(const CallConv& conv, std::span<const ArgLayout> argLayouts, uint32_t argIndex)
{
    return sizeof(void*) + incomingArgStackOffset(conv, argLayouts, argIndex);
}

uint32_t ABICall::computeCallStackAdjust(CallConvKind callConvKind, uint32_t numArgs)
{
    // Reserve shadow space + stack args, then restore call-site alignment before CALL pushes RIP.
    const CallConv& conv = CallConv::get(callConvKind);
    SWC_ASSERT(!conv.independentArgBanks || numArgs == 0);

    const uint32_t numRegArgs    = conv.numArgRegisterSlots();
    const uint32_t stackSlotSize = conv.stackSlotSize();
    const uint32_t numStackArgs  = numArgs > numRegArgs ? numArgs - numRegArgs : 0;
    const uint32_t stackArgsSize = numStackArgs * stackSlotSize;
    const uint32_t frameBaseSize = conv.stackShadowSpace + stackArgsSize;

    const uint32_t stackAlign = conv.stackAlignment ? conv.stackAlignment : 16;
    const uint32_t alignPad   = (stackAlign + K_CALL_PUSH_SIZE - (frameBaseSize % stackAlign)) % stackAlign;
    return frameBaseSize + alignPad;
}

uint32_t ABICall::computeCallStackAdjust(CallConvKind callConvKind, std::span<const ArgLayout> argLayouts)
{
    const CallConv& conv = CallConv::get(callConvKind);
    if (conv.independentArgBanks)
    {
        const uint32_t   stackSlotSize = conv.stackSlotSize();
        uint64_t         frameBaseSize = 0;
        uint64_t         homeBytes     = 0;
        ArgRegisterState registerState;

        for (const ArgLayout& arg : argLayouts)
        {
            const bool inRegister = registerState.nextIndependent(conv, arg.isFloat) != K_NO_ARG_REGISTER;
            if (inRegister)
            {
                if (arg.needsHome)
                    homeBytes += stackSlotSize;

                continue;
            }

            const uint32_t argBytes = std::max(stackSlotSize, static_cast<uint32_t>(arg.numBits) / 8);
            if (argBytes > stackSlotSize)
                frameBaseSize = (frameBaseSize + argBytes - 1) & ~static_cast<uint64_t>(argBytes - 1);

            frameBaseSize += argBytes;
        }

        frameBaseSize += homeBytes;

        const uint32_t stackAlign = conv.stackAlignment;
        const uint32_t alignPad   = (stackAlign + K_CALL_PUSH_SIZE - (frameBaseSize % stackAlign)) % stackAlign;
        SWC_ASSERT(frameBaseSize + alignPad <= UINT32_MAX);
        return static_cast<uint32_t>(frameBaseSize + alignPad);
    }

    if (!hasWideStackArg(conv, argLayouts, conv.numArgRegisterSlots()))
        return computeCallStackAdjust(callConvKind, static_cast<uint32_t>(argLayouts.size()));

    const uint32_t numRegArgs    = conv.numArgRegisterSlots();
    const uint32_t stackSlotSize = conv.stackSlotSize();
    uint32_t       stackArgsSize = 0;
    for (uint32_t i = numRegArgs; i < argLayouts.size(); ++i)
    {
        if (conv.canPassArgInRegister(i, argLayouts[i].isFloat))
            continue;

        stackArgsSize += std::max(stackSlotSize, static_cast<uint32_t>(argLayouts[i].numBits) / 8);
    }

    const uint32_t frameBaseSize = conv.stackShadowSpace + stackArgsSize;
    const uint32_t stackAlign    = conv.stackAlignment ? conv.stackAlignment : 16;
    const uint32_t alignPad      = (stackAlign + K_CALL_PUSH_SIZE - (frameBaseSize % stackAlign)) % stackAlign;
    return frameBaseSize + alignPad;
}

ABICall::PreparedCall ABICall::prepareArgs(MicroBuilder& builder, CallConvKind callConvKind, std::span<const PreparedArg> args)
{
    PreparedCall preparedCall;
    if (args.empty())
        return preparedCall;

    const CallConv& conv = CallConv::get(callConvKind);
    if (conv.isSystemVAMD64 && std::ranges::any_of(args, [](const PreparedArg& arg) { return arg.hasSystemVStorage(); }))
        return prepareSystemVStorageArgs(builder, callConvKind, args);
    const auto numPreparedArgs   = static_cast<uint32_t>(args.size());
    const auto argLayouts        = collectArgLayouts(args);
    preparedCall.numPreparedArgs = numPreparedArgs;

    const CallArgMasks argMasks = computeCallArgMasks(conv, argLayouts.span());
    preparedCall.intArgMask     = argMasks.ints;
    preparedCall.floatArgMask   = argMasks.floats;

    if (argMasks.hasStackArgs || argMasks.hasRegisterHomeSlot)
    {
        const uint32_t stackAdjust = computeCallStackAdjust(callConvKind, argLayouts);
        MicroReg       regBase, regTmp;
        const bool     hasScratchRegs = conv.tryPickIntScratchRegs(regBase, regTmp);
        SWC_INTERNAL_CHECK(hasScratchRegs);

        for (const PreparedArg& arg : args)
        {
            if (!arg.srcReg.isVirtualInt())
                continue;

            builder.addVirtualRegForbiddenPhysReg(arg.srcReg, regTmp);
            forbidFloatBitCarrierIntArgRegs(builder, conv, arg);
        }

        if (stackAdjust)
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(stackAdjust, 64), MicroOp::Subtract, MicroOpBits::B64);

        ABICall::ArgRegisterState registerState;
        ABICall::ArgStackState    stackState;
        for (uint32_t i = 0; i < numPreparedArgs; ++i)
        {
            const PreparedArg& arg      = args[i];
            const uint32_t     regIndex = registerState.next(conv, i, argLayouts[i].isFloat);
            const bool         isRegArg = regIndex != K_NO_ARG_REGISTER;

            if (isRegArg)
            {
                // Only values that cannot be moved directly into their ABI lane need register home slots.
                if (!argLayouts[i].needsHome)
                {
                    if (arg.constrainToArgLane)
                    {
                        if (arg.isFloat)
                        {
                            forbidOtherArgRegs(builder, arg.srcReg, conv.floatArgRegs, regIndex);
                        }
                        else
                        {
                            forbidOtherArgRegs(builder, arg.srcReg, conv.intArgRegs, regIndex);
                        }
                    }

                    continue;
                }
            }

            const MicroOpBits argBits     = preparedArgBits(arg);
            const uint64_t    stackOffset = isRegArg ? callArgStackOffset(conv, argLayouts, i) : stackState.next(conv, argLayouts[i].numBits);

            switch (arg.kind)
            {
                case PreparedArgKind::Direct:
                    if (argBits == MicroOpBits::B128)
                    {
                        if (arg.isAddressed)
                        {
                            builder.emitLoadRegMem(conv.floatReturn, arg.srcReg, 0, argBits);
                            builder.emitLoadMemReg(conv.stackPointer, stackOffset, conv.floatReturn, argBits);
                        }
                        else
                        {
                            builder.emitLoadMemReg(conv.stackPointer, stackOffset, arg.srcReg, argBits);
                        }

                        break;
                    }

                    if (arg.isAddressed)
                    {
                        if (arg.isFloat)
                        {
                            builder.emitLoadRegMem(regTmp, arg.srcReg, 0, argBits);
                            builder.emitLoadMemReg(conv.stackPointer, stackOffset, regTmp, argBits);
                        }
                        else
                        {
                            loadCanonicalIntFromMemToReg(builder, regTmp, arg.srcReg, 0, arg.numBits, arg.isSigned);
                            builder.emitLoadMemReg(conv.stackPointer, stackOffset, regTmp, MicroOpBits::B64);
                        }
                    }
                    else
                    {
                        builder.emitLoadMemReg(conv.stackPointer, stackOffset, arg.srcReg, argBits);
                    }
                    break;

                case PreparedArgKind::InterfaceObject:
                    SWC_ASSERT(!arg.isFloat);
                    builder.emitLoadRegMem(regTmp, arg.srcReg, offsetof(Runtime::Interface, obj), MicroOpBits::B64);
                    builder.emitLoadMemReg(conv.stackPointer, stackOffset, regTmp, MicroOpBits::B64);
                    break;

                default:
                    SWC_UNREACHABLE();
            }
        }

        // Fill register lanes after stack stores can no longer clobber them.
        registerState = {};
        for (uint32_t i = 0; i < numPreparedArgs; ++i)
        {
            const PreparedArg& arg      = args[i];
            const uint32_t     regIndex = registerState.next(conv, i, argLayouts[i].isFloat);
            if (regIndex == K_NO_ARG_REGISTER)
                continue;

            if (argLayouts[i].needsHome)
            {
                const MicroOpBits argBits    = preparedArgBits(arg);
                const uint64_t    homeOffset = callArgStackOffset(conv, argLayouts, i);
                if (arg.isFloat)
                {
                    builder.emitLoadRegMem(conv.floatArgRegs[regIndex], conv.stackPointer, homeOffset, argBits);
                }
                else
                {
                    if (arg.kind == PreparedArgKind::Direct)
                        loadCanonicalIntFromMemToReg(builder, conv.intArgRegs[regIndex], conv.stackPointer, homeOffset, arg.numBits, arg.isSigned);
                    else
                        builder.emitLoadRegMem(conv.intArgRegs[regIndex], conv.stackPointer, homeOffset, argBits);
                }

                continue;
            }

            if (arg.isFloat)
            {
                SWC_ASSERT(arg.kind == PreparedArgKind::Direct);
                if (arg.isAddressed)
                    builder.emitLoadRegMem(conv.floatArgRegs[regIndex], arg.srcReg, 0, preparedArgBits(arg));
                else
                    builder.emitLoadRegReg(conv.floatArgRegs[regIndex], arg.srcReg, preparedArgBits(arg));

                continue;
            }

            switch (arg.kind)
            {
                case PreparedArgKind::Direct:
                    if (arg.isAddressed)
                        loadCanonicalIntFromMemToReg(builder, conv.intArgRegs[regIndex], arg.srcReg, 0, arg.numBits, arg.isSigned);
                    else
                        loadIntArgToReg(builder, callConvKind, conv.intArgRegs[regIndex], arg);
                    break;

                case PreparedArgKind::InterfaceObject:
                    builder.emitLoadRegMem(conv.intArgRegs[regIndex], arg.srcReg, offsetof(Runtime::Interface, obj), MicroOpBits::B64);
                    break;

                default:
                    SWC_UNREACHABLE();
            }
        }

        preparedCall.stackAlreadyAdjusted = stackAdjust != 0;
        if (preparedCall.stackAlreadyAdjusted)
            preparedCall.stackAdjust = stackAdjust;

        return preparedCall;
    }

    // Without stack or home slots, arguments can go straight to their register lanes.
    ArgRegisterState registerState;
    for (uint32_t i = 0; i < numPreparedArgs; ++i)
    {
        const PreparedArg& arg      = args[i];
        const uint32_t     regIndex = registerState.next(conv, i, argLayouts[i].isFloat);
        SWC_ASSERT(regIndex != K_NO_ARG_REGISTER);
        forbidFloatBitCarrierIntArgRegs(builder, conv, arg);

        if (arg.constrainToArgLane)
        {
            if (arg.isFloat)
            {
                forbidOtherArgRegs(builder, arg.srcReg, conv.floatArgRegs, regIndex);
            }
            else
            {
                forbidOtherArgRegs(builder, arg.srcReg, conv.intArgRegs, regIndex);
            }
        }

        switch (arg.kind)
        {
            case PreparedArgKind::Direct:
            {
                const MicroOpBits argBits = preparedArgBits(arg);
                if (arg.isFloat)
                {
                    if (arg.isAddressed)
                        builder.emitLoadRegMem(conv.floatArgRegs[regIndex], arg.srcReg, 0, argBits);
                    else
                        builder.emitLoadRegReg(conv.floatArgRegs[regIndex], arg.srcReg, argBits);
                }
                else
                {
                    if (arg.isAddressed)
                        loadCanonicalIntFromMemToReg(builder, conv.intArgRegs[regIndex], arg.srcReg, 0, arg.numBits, arg.isSigned);
                    else
                        loadIntArgToReg(builder, callConvKind, conv.intArgRegs[regIndex], arg);
                }
                break;
            }

            case PreparedArgKind::InterfaceObject:
            {
                SWC_ASSERT(!arg.isFloat);
                builder.emitLoadRegMem(conv.intArgRegs[regIndex], arg.srcReg, offsetof(Runtime::Interface, obj), MicroOpBits::B64);
                break;
            }

            default:
                SWC_UNREACHABLE();
        }
    }

    return preparedCall;
}

ABICall::PreparedCall ABICall::prepareArgs(MicroBuilder& builder, CallConvKind callConvKind, std::span<const PreparedArg> args, const ABITypeNormalize::NormalizedType& ret, MicroReg hiddenRetStorageReg)
{
    if (!ret.isIndirect)
        return prepareArgs(builder, callConvKind, args);

    // Indirect returns consume a hidden first argument pointing to return storage.
    const CallConv& conv = CallConv::get(callConvKind);
    SWC_ASSERT(!conv.intArgRegs.empty());
    SWC_ASSERT(ret.indirectSize != 0);

    MicroReg hiddenRetArgSrcReg = hiddenRetStorageReg;
    if (!hiddenRetArgSrcReg.isValid())
    {
        const auto [indirectRetStorageOffset, indirectRetStorage] = builder.ctx().compiler().compilerSegment().reserveSpan<uint8_t>(ret.indirectSize);
        SWC_INTERNAL_CHECK(indirectRetStorageOffset != INVALID_REF);
        SWC_INTERNAL_CHECK(indirectRetStorage != nullptr);

        MicroReg   hiddenRetArgTmpReg;
        const bool hasScratchRegs = conv.tryPickIntScratchRegs(hiddenRetArgSrcReg, hiddenRetArgTmpReg);
        SWC_INTERNAL_CHECK(hasScratchRegs);
        builder.emitLoadRegDataSegmentReloc(hiddenRetArgSrcReg, DataSegmentKind::Compiler, indirectRetStorageOffset);
    }

    SmallVector<PreparedArg> preparedArgsWithHiddenRetArg;
    preparedArgsWithHiddenRetArg.reserve(args.size() + 1);

    PreparedArg hiddenRetArg;
    hiddenRetArg.srcReg  = hiddenRetArgSrcReg;
    hiddenRetArg.kind    = PreparedArgKind::Direct;
    hiddenRetArg.isFloat = false;
    hiddenRetArg.numBits = 64;
    preparedArgsWithHiddenRetArg.push_back(hiddenRetArg);

    preparedArgsWithHiddenRetArg.append(args.data(), args.size());

    return prepareArgs(builder, callConvKind, preparedArgsWithHiddenRetArg);
}

void ABICall::storeValueToReturnBuffer(MicroBuilder& builder, CallConvKind callConvKind, MicroReg outputStorageReg, MicroReg valueReg, bool valueIsLValue, const ABITypeNormalize::NormalizedType& ret)
{
    if (ret.isVoid)
        return;

    materializeValueToReturnRegs(builder, callConvKind, valueReg, valueIsLValue, ret);
    storeReturnRegsToReturnBuffer(builder, callConvKind, outputStorageReg, ret);
}

void ABICall::storeReturnRegsToReturnBuffer(MicroBuilder& builder, CallConvKind callConvKind, MicroReg outputStorageReg, const ABITypeNormalize::NormalizedType& ret)
{
    if (ret.isVoid)
        return;

    SWC_ASSERT(!ret.isIndirect);
    if (ret.isSystemVStorage())
    {
        storeSystemVReturn(builder, outputStorageReg, ret.systemVStorageType());
        return;
    }

    const CallConv&   conv    = CallConv::get(callConvKind);
    const MicroOpBits retBits = ABICall::valueBits(ret.numBits);

    if (ret.isFloat)
        builder.emitLoadMemReg(outputStorageReg, 0, conv.floatReturn, retBits);
    else
        builder.emitLoadMemReg(outputStorageReg, 0, conv.intReturn, retBits);
}

void ABICall::materializeValueToReturnRegs(MicroBuilder& builder, CallConvKind callConvKind, MicroReg valueReg, bool valueIsLValue, const ABITypeNormalize::NormalizedType& ret)
{
    if (ret.isVoid)
        return;

    SWC_ASSERT(!ret.isIndirect);
    if (ret.isSystemVStorage())
    {
        SWC_ASSERT(valueIsLValue);
        loadSystemVReturn(builder, valueReg, ret.systemVStorageType());
        return;
    }

    const CallConv& conv = CallConv::get(callConvKind);

    if (ret.isFloat)
    {
        const MicroOpBits retBits = ABICall::valueBits(ret.numBits);

        if (valueIsLValue)
            builder.emitLoadRegMem(conv.floatReturn, valueReg, 0, retBits);
        else
            builder.emitLoadRegReg(conv.floatReturn, valueReg, retBits);

        return;
    }

    // A 32-bit integer result occupies EAX under both x64 C ABIs. Swag
    // callers also extend the declared result width after the call.
    if (ret.numBits == 32)
    {
        if (valueIsLValue)
            builder.emitLoadRegMem(conv.intReturn, valueReg, 0, MicroOpBits::B32);
        else
            builder.emitLoadRegReg(conv.intReturn, valueReg, MicroOpBits::B32);
        return;
    }

    if (valueIsLValue)
    {
        loadCanonicalIntFromMemToReg(builder, conv.intReturn, valueReg, 0, ret.numBits, ret.isSigned);
        return;
    }

    // A Swag call site canonicalizes the returned integer, so the callee only
    // moves the value's own bits: the copy then vanishes when the value already
    // sits in the return register, as a `u8` or `s32` result does in clang's
    // code.
    if (senderExtendsNarrowInts(callConvKind))
        loadCanonicalIntToReg(builder, conv.intReturn, valueReg, ret.numBits, ret.isSigned);
    else
        loadIntValueToReg(builder, conv.intReturn, valueReg, ret.numBits);
}

void ABICall::materializeReturnToReg(MicroBuilder& builder, MicroReg dstReg, CallConvKind callConvKind, const ABITypeNormalize::NormalizedType& ret, MicroReg directStorageReg)
{
    if (ret.isVoid)
        return;

    if (ret.isSystemVStorage() && !ret.isIndirect)
    {
        SWC_ASSERT(directStorageReg.isValid());
        storeSystemVReturn(builder, directStorageReg, ret.systemVStorageType());
        builder.emitLoadRegReg(dstReg, directStorageReg, MicroOpBits::B64);
        return;
    }
    const CallConv& conv = CallConv::get(callConvKind);
    if (ret.isIndirect)
    {
        // For indirect returns, the return register carries the storage pointer.
        builder.emitLoadRegReg(dstReg, conv.intReturn, MicroOpBits::B64);
        return;
    }

    if (ret.isFloat)
    {
        const MicroOpBits retBits = ABICall::valueBits(ret.numBits);
        builder.emitLoadRegReg(dstReg, conv.floatReturn, retBits);
    }
    else
        loadCanonicalIntToReg(builder, dstReg, conv.intReturn, ret.numBits, ret.isSigned);
}

void ABICall::callAddress(MicroBuilder& builder, CallConvKind callConvKind, uint64_t targetAddress, std::span<const Arg> args, const Return& ret)
{
    if (CallConv::get(callConvKind).isSystemVAMD64)
    {
        callSystemVAddress(builder, callConvKind, targetAddress, args, ret);
        return;
    }

    // Fully self-contained call helper for runtime/JIT address calls.
    const CallConv&    conv        = CallConv::get(callConvKind);
    const auto         argLayouts  = collectArgLayouts(args);
    const CallArgMasks argMasks    = computeCallArgMasks(conv, argLayouts.span());
    const uint32_t     stackAdjust = computeCallStackAdjust(callConvKind, argLayouts);

    emitCallStackAdjust(builder, conv, stackAdjust, MicroOp::Subtract);

    MicroReg   regBase, regTmp;
    const bool hasScratchRegs = conv.tryPickIntScratchRegs(regBase, regTmp);
    SWC_INTERNAL_CHECK(hasScratchRegs);

    emitCallArgs(builder, conv, args, regBase, regTmp);
    builder.emitLoadRegPtrImm(regTmp, targetAddress);
    regTmp = prepareSystemVCall(builder, conv, argMasks.floats, regTmp);
    builder.emitCallReg(regTmp, callConvKind, argMasks.ints, argMasks.floats);

    emitReturnWriteBack(builder, conv, ret, regBase);
    emitCallStackAdjust(builder, conv, stackAdjust, MicroOp::Add);
}

void ABICall::callLocal(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, MicroReg targetReg, const PreparedCall& preparedCall, const Return& ret)
{
    emitPreparedSymbolCall<&MicroBuilder::emitCallLocal>(builder, callConvKind, targetSymbol, targetReg, preparedCall, ret);
}

void ABICall::callLocal(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, const PreparedCall& preparedCall, const Return& ret)
{
    callLocal(builder, callConvKind, targetSymbol, MicroReg::invalid(), preparedCall, ret);
}

void ABICall::callExtern(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, MicroReg targetReg, const PreparedCall& preparedCall, const Return& ret)
{
    emitPreparedSymbolCall<&MicroBuilder::emitCallExtern>(builder, callConvKind, targetSymbol, targetReg, preparedCall, ret);
}

void ABICall::callExtern(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, const PreparedCall& preparedCall, const Return& ret)
{
    callExtern(builder, callConvKind, targetSymbol, MicroReg::invalid(), preparedCall, ret);
}

void ABICall::callExtern(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, MicroReg targetReg, const PreparedCall& preparedCall)
{
    callExtern(builder, callConvKind, targetSymbol, targetReg, preparedCall, Return{});
}

void ABICall::callExtern(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, const PreparedCall& preparedCall)
{
    callExtern(builder, callConvKind, targetSymbol, MicroReg::invalid(), preparedCall, Return{});
}

void ABICall::callReg(MicroBuilder& builder, CallConvKind callConvKind, MicroReg targetReg, const PreparedCall& preparedCall, const Return& ret)
{
    const PreparedCallStackAdjust stackAdjust = computePreparedCallStackAdjust(callConvKind, preparedCall);

    const CallConv& conv = CallConv::get(callConvKind);
    if (targetReg.isVirtualInt())
    {
        builder.addVirtualRegForbiddenPhysRegs(targetReg, conv.intArgRegs);
        builder.addVirtualRegForbiddenPhysReg(targetReg, conv.intReturn);
    }

    emitCallStackAdjust(builder, conv, stackAdjust.before, MicroOp::Subtract);
    targetReg = prepareSystemVCall(builder, conv, preparedCall.floatArgMask, targetReg);
    if (preparedCall.stackAlignmentLog2)
    {
        SWC_ASSERT(preparedCall.stackAlreadyAdjusted && preparedCall.stackAdjust >= AlignedCallStack::K_SAVE_SIZE);
        const AlignedCallStack stack{preparedCall.stackAdjust - AlignedCallStack::K_SAVE_SIZE, 1u << preparedCall.stackAlignmentLog2};
        builder.emitAlignedCallReg(targetReg, callConvKind, stack, preparedCall.intArgMask, preparedCall.floatArgMask);
    }
    else
        builder.emitCallReg(targetReg, callConvKind, preparedCall.intArgMask, preparedCall.floatArgMask);
    emitReturnWriteBackIfNeeded(builder, conv, ret);
    emitCallStackAdjust(builder, conv, stackAdjust.restore, MicroOp::Add);
}

void ABICall::callReg(MicroBuilder& builder, CallConvKind callConvKind, MicroReg targetReg, const PreparedCall& preparedCall)
{
    callReg(builder, callConvKind, targetReg, preparedCall, Return{});
}

void ABICall::callLocal(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, MicroReg targetReg, const PreparedCall& preparedCall)
{
    callLocal(builder, callConvKind, targetSymbol, targetReg, preparedCall, Return{});
}

void ABICall::callLocal(MicroBuilder& builder, CallConvKind callConvKind, const Symbol* targetSymbol, const PreparedCall& preparedCall)
{
    callLocal(builder, callConvKind, targetSymbol, MicroReg::invalid(), preparedCall, Return{});
}

SWC_END_NAMESPACE();

#include "pch.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/TaskContext.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    ABITypeNormalize::NormalizedType makeNormalizedType(bool isVoid, bool isFloat, bool isSigned, uint8_t numBits)
    {
        return ABITypeNormalize::NormalizedType{.isVoid = isVoid, .isFloat = isFloat, .isSigned = isSigned, .numBits = numBits};
    }

    ABITypeNormalize::NormalizedType makeIndirectStructType(uint32_t copySize, uint32_t copyAlign, bool needsCopy)
    {
        ABITypeNormalize::NormalizedType outType = makeNormalizedType(false, false, false, 64);
        outType.isIndirect                       = true;
        outType.needsIndirectCopy                = needsCopy;
        outType.indirectSize                     = copySize;
        outType.indirectAlign                    = copyAlign;
        return outType;
    }

    bool hasLifecycleHook(const TaskContext& ctx, const TypeInfo& type)
    {
        const TypeManager& types = ctx.typeMgr();
        return types.hasLifecycleOperator(ctx, type.typeRef(), &SymbolStruct::opDrop) ||
               types.hasLifecycleOperator(ctx, type.typeRef(), &SymbolStruct::opPostCopy) ||
               types.hasLifecycleOperator(ctx, type.typeRef(), &SymbolStruct::opPostMove);
    }
}

ABITypeNormalize::NormalizedType ABITypeNormalize::normalize(TaskContext& ctx, const CallConv& conv, const TypeInfo& type, Usage usage)
{
    // Convert semantic types into scalar, indirect-pointer or classified storage transfers.
    const TypeInfo& ty = type.unwrapAliasEnumTypeOrSelf(ctx);
    if (ty.isVoid())
        return makeNormalizedType(true, false, false, 0);

    if (ty.isBool())
        return makeNormalizedType(false, false, false, 8);

    if (ty.isCharRune())
        return makeNormalizedType(false, false, false, 32);

    if (ty.isInt() && ty.payloadIntBits() <= 64 && ty.payloadIntBits() != 0)
        return makeNormalizedType(false, false, ty.payloadIntSign() == TypeInfo::Sign::Signed, static_cast<uint8_t>(ty.payloadIntBits()));

    if (ty.isFloat() && (ty.payloadFloatBits() == 32 || ty.payloadFloatBits() == 64))
        return makeNormalizedType(false, true, false, static_cast<uint8_t>(ty.payloadFloatBits()));

    if (ty.isPointerOrReference() || ty.isNull() || ty.isAnyPointerOrCString() || (ty.isFunction() && !ty.isLambdaClosure()) || ty.isTypeInfo())
        return makeNormalizedType(false, false, false, 64);

    if (ty.isVariadic())
        return makeNormalizedType(false, false, false, 64);

    if (ty.isTypedVariadic())
        return makeNormalizedType(false, false, false, 64);

    // The native Swag convention transfers wide vectors through value storage.
    // The 128-bit register convention still applies to narrow vectors.
    if (ty.isSimd() && ty.sizeOf(ctx) == 32)
    {
        const bool needsCopy = usage == Usage::Argument && conv.structArgPassing.passByReferenceNeedsCopy;
        return makeIndirectStructType(32, ty.alignOf(ctx), needsCopy);
    }

    if (conv.isSystemVAMD64)
    {
        // Array parameters retain the language's borrowed-storage contract. Embedded
        // arrays still participate in the enclosing value's eightbyte classification.
        if (usage == Usage::Argument && (ty.isArray() || ty.isAggregateArray()))
        {
            SWC_ASSERT(ty.sizeOf(ctx) <= UINT32_MAX);
            return makeIndirectStructType(static_cast<uint32_t>(ty.sizeOf(ctx)), std::max(ty.alignOf(ctx), 1u), false);
        }
        if (ty.isSimd() || (ty.isFloat() && ty.payloadFloatBits() == 128))
            return makeNormalizedType(false, true, false, 128);
        const auto storage = SystemVAbi::classify(ctx, ty);
        SWC_FORCE_ASSERT(storage.has_value() && "unsupported System V storage type");
        NormalizedType result = makeNormalizedType(false, false, false, 64);
        result.systemVClasses = 0x80 | static_cast<uint8_t>(storage->classes[0]) | (static_cast<uint8_t>(storage->classes[1]) << 3);
        result.indirectSize   = storage->size;
        result.indirectAlign  = storage->alignment;
        // MEMORY arguments are copied by value onto the stack. Only a MEMORY
        // result consumes an implicit pointer in the first integer argument lane.
        result.isIndirect = usage == Usage::Return && storage->memory();
        return result;
    }

    if ((ty.isFunction() && ty.isLambdaClosure()) || ty.isStringOrSlice() || ty.isInterface() || ty.isAny())
    {
        const uint64_t rawSize = ty.sizeOf(ctx);
        SWC_ASSERT(rawSize <= std::numeric_limits<uint32_t>::max());
        const auto size = static_cast<uint32_t>(rawSize);

        const uint32_t align     = std::max(ty.alignOf(ctx), uint32_t{1});
        const bool     needsCopy = usage == Usage::Argument && conv.structArgPassing.passByReferenceNeedsCopy;
        return makeIndirectStructType(size, align, needsCopy);
    }

    // A simd vector is one 16-byte value riding a float register. The C
    // convention has no such rule (Win64 passes vectors indirectly by
    // default), so sema rejects simd in non-Swag foreign signatures.
    if (ty.isSimd())
        return makeNormalizedType(false, true, false, 128);

    if (ty.isStructOrArray() || ty.isAggregate())
    {
        const uint64_t rawSize = ty.sizeOf(ctx);
        SWC_ASSERT(rawSize <= std::numeric_limits<uint32_t>::max());
        const auto size = static_cast<uint32_t>(rawSize);

        // An array parameter is a view of the caller's storage: writes through it are the
        // language contract, and C decays an array parameter to a pointer rather than pass it
        // by value. So only value-semantic aggregates ride the by-value rule for arguments.
        const bool hasValueSemantics = ty.isStructOrAggregateStruct();

        auto passingKind = StructArgPassingKind::ByReference;
        if (usage == Usage::Return)
        {
            passingKind = conv.classifyStructReturnPassing(size);
            if (passingKind == StructArgPassingKind::ByValue && conv.structReturnPassing.passLifecycleByReference && hasLifecycleHook(ctx, ty))
                passingKind = StructArgPassingKind::ByReference;
        }
        else if (hasValueSemantics)
            passingKind = conv.classifyStructArgPassing(size);

        if (passingKind == StructArgPassingKind::ByValue)
        {
            // Current supported by-value aggregate widths match the platform ABI slots.
            SWC_ASSERT(size == 1 || size == 2 || size == 4 || size == 8);
            return makeNormalizedType(false, false, false, static_cast<uint8_t>(size * 8));
        }

        // Non-by-value aggregates are passed/returned through an ABI-managed pointer.
        const uint32_t align     = std::max(ty.alignOf(ctx), uint32_t{1});
        const bool     needsCopy = usage == Usage::Argument && conv.structArgPassing.passByReferenceNeedsCopy;
        return makeIndirectStructType(size, align, needsCopy);
    }

    SWC_ASSERT(false);
    return makeNormalizedType(true, false, false, 0);
}

SWC_END_NAMESPACE();

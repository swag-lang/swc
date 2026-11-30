#include "pch.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaClone.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Support/Math/ApFloat.h"
#include "Support/Math/ApsInt.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool bitCastSourceUnsigned(const TypeInfo& srcType, const ApsInt& value)
    {
        if (srcType.isIntUnsized() && srcType.payloadIntSign() == TypeInfo::Sign::Unknown)
            return !value.isNegative();

        return srcType.isIntLikeUnsigned();
    }

    AstNodeRef makeSyntheticConstantNode(Sema& sema, const ConstantRef cstRef, const TypeRef srcTypeRef, const AstNodeRef errorNodeRef)
    {
        UserDefinedLiteralSuffixInfo suffixInfo;
        if (errorNodeRef.isValid() && Cast::resolveUserDefinedLiteralSuffix(sema, errorNodeRef, suffixInfo))
        {
            const SemaClone::CloneContext noBindings{std::span<const SemaClone::ParamBinding>{}};
            const AstNodeRef              sourceRef = suffixInfo.exprRef.isValid() ? suffixInfo.exprRef : errorNodeRef;
            const AstNodeRef              cloneRef  = SemaClone::cloneAst(sema, sourceRef, noBindings);
            if (cloneRef.isValid())
            {
                sema.setIsValue(cloneRef);
                sema.setType(cloneRef, srcTypeRef);
                sema.setConstant(cloneRef, cstRef);

                UserDefinedLiteralSuffixInfo clonedSuffixInfo;
                if (Cast::resolveUserDefinedLiteralSuffix(sema, cloneRef, clonedSuffixInfo) && clonedSuffixInfo.literalRef.isValid())
                {
                    sema.setIsValue(clonedSuffixInfo.literalRef);
                    sema.setType(clonedSuffixInfo.literalRef, srcTypeRef);
                    sema.setConstant(clonedSuffixInfo.literalRef, cstRef);
                }

                return cloneRef;
            }
        }

        const TokenRef tokRef = errorNodeRef.isValid() ? Cast::userDefinedLiteralValueTokRef(sema, errorNodeRef) : sema.curNode().tokRef();
        auto [nodeRef, node]  = sema.ast().makeNode<AstNodeId::Identifier>(tokRef);
        sema.setIsValue(*node);
        sema.setType(nodeRef, srcTypeRef);
        sema.setConstant(nodeRef, cstRef);

        return nodeRef;
    }

    // Untyped array elements share the literal's deduced scalar type. An invalid
    // ref leaves aggregates, nested arrays, and type-like values to normal deduction.
    TypeRef unifiedArrayLiteralElemTypeRef(Sema& sema, ConstantRef cstRef, TypeRef aggregateTypeRef)
    {
        if (!aggregateTypeRef.isValid() || !sema.typeMgr().get(aggregateTypeRef).isAggregateArray())
            return TypeRef::invalid();

        const TypeRef concretizedTypeRef = SemaHelpers::deduceConcretizedAggregateArrayType(sema, aggregateTypeRef, cstRef);
        if (!concretizedTypeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& concretizedType = sema.typeMgr().get(concretizedTypeRef);
        if (!concretizedType.isArray())
            return TypeRef::invalid();

        const TypeRef elemTypeRef = concretizedType.payloadArrayElemTypeRef();
        return sema.typeMgr().get(elemTypeRef).isScalarNumeric() ? elemTypeRef : TypeRef::invalid();
    }

    // Retarget untyped elements together: [1_u8, 2, 3] must stay u8 rather than
    // defaulting its untyped siblings to s32 and widening the whole array.
    // castAllowed records failures silently, letting unsuitable targets fall
    // back to ordinary concretization without emitting an error.
    bool concretizeUntypedArrayElement(Sema& sema, ConstantRef& result, ConstantRef valueRef, TypeRef unifiedElemTypeRef)
    {
        if (!unifiedElemTypeRef.isValid())
            return false;

        const TypeRef valueTypeRef = sema.cstMgr().get(valueRef).typeRef();
        if (!sema.typeMgr().get(valueTypeRef).isScalarUnsized())
            return false;

        CastRequest castRequest(CastKind::Implicit);
        castRequest.setConstantFoldingSrc(valueRef);
        if (Cast::castAllowed(sema, castRequest, valueTypeRef, unifiedElemTypeRef) != Result::Continue)
            return false;

        result = castRequest.constantFoldingResult();
        return result.isValid() && sema.cstMgr().get(result).typeRef() == unifiedElemTypeRef;
    }
}

void Cast::foldConstantIdentity(CastRequest& castRequest)
{
    castRequest.setConstantFoldingResult(castRequest.constantFoldingSrc());
}

bool Cast::foldConstantBitCast(Sema& sema, CastRequest& castRequest, TypeRef dstTypeRef, const TypeInfo& dstType, const TypeInfo& srcType)
{
    const TaskContext& ctx = sema.ctx();

    // Resolve unsized literals before reinterpreting their bits.
    if (dstType.isInt())
    {
        TypeInfo::Sign hintSign = dstType.payloadIntSign();
        if (srcType.isIntUnsized() && srcType.payloadIntSign() == TypeInfo::Sign::Unknown)
        {
            const ConstantValue& unsizedValue = sema.cstMgr().get(castRequest.constantFoldingSrc());
            hintSign                          = unsizedValue.getIntLike().isNegative() ? TypeInfo::Sign::Signed : TypeInfo::Sign::Unsigned;
        }

        ConstantRef newCstRef;
        if (!concretizeConstant(sema, newCstRef, castRequest.constantFoldingSrc(), hintSign))
        {
            castRequest.fail(DiagnosticId::sema_err_literal_too_big, sema.cstMgr().get(castRequest.constantFoldingSrc()).typeRef(), TypeRef::invalid());
            return false;
        }

        castRequest.setConstantFoldingSrc(newCstRef);
    }
    else if (dstType.isFloat())
    {
        auto hintSign = TypeInfo::Sign::Signed;
        if (srcType.isIntUnsized() && srcType.payloadIntSign() == TypeInfo::Sign::Unknown)
        {
            const ConstantValue& unsizedValue = sema.cstMgr().get(castRequest.constantFoldingSrc());
            hintSign                          = unsizedValue.getIntLike().isNegative() ? TypeInfo::Sign::Signed : TypeInfo::Sign::Unsigned;
        }

        ConstantRef newCstRef;
        if (!concretizeConstant(sema, newCstRef, castRequest.constantFoldingSrc(), hintSign))
        {
            castRequest.fail(DiagnosticId::sema_err_literal_too_big, sema.cstMgr().get(castRequest.constantFoldingSrc()).typeRef(), TypeRef::invalid());
            return false;
        }

        castRequest.setConstantFoldingSrc(newCstRef);
    }

    const ConstantValue& src = sema.cstMgr().get(castRequest.constantFoldingSrc());

    const bool srcInt   = srcType.isIntLike();
    const bool srcFloat = srcType.isFloat();
    const bool dstInt   = dstType.isIntLike();
    const bool dstFloat = dstType.isFloat();

    SWC_ASSERT(srcInt || srcFloat);
    SWC_ASSERT(dstInt || dstFloat);

    const uint32_t srcBits = srcType.payloadScalarNumericBits();
    const uint32_t dstBits = dstType.payloadScalarNumericBits();
    SWC_ASSERT(srcBits == dstBits || !srcBits || (srcType.isIntLike() && dstType.isIntLike()));

    if (srcInt && dstInt)
    {
        ApsInt value = src.getIntLike();
        if (srcType.isIntUnsized())
        {
            const bool srcUnsigned = bitCastSourceUnsigned(srcType, value);
            value.setUnsigned(srcUnsigned);
            value.resize(dstBits);
        }
        else if (srcBits != dstBits)
        {
            value.resize(dstBits);
        }

        if (value.isUnsigned() != dstType.isIntLikeUnsigned())
            value.setUnsigned(dstType.isIntLikeUnsigned());

        const ConstantValue result = ConstantValue::makeFromIntLike(ctx, value, dstType);
        castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

        return true;
    }

    if (srcFloat && dstFloat)
    {
        const ApFloat&      value  = src.getFloat();
        const ConstantValue result = ConstantValue::makeFloat(ctx, value, dstBits);
        castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

        return true;
    }

    if (srcFloat && dstInt)
    {
        const ApsInt        i      = Math::bitCastToApInt(src.getFloat(), dstType.isIntLikeUnsigned());
        const ConstantValue result = ConstantValue::makeFromIntLike(ctx, i, dstType);
        castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

        return true;
    }

    if (srcInt && dstFloat)
    {
        ApsInt value = src.getIntLike();
        if (srcType.isIntUnsized())
        {
            const bool srcUnsigned = bitCastSourceUnsigned(srcType, value);
            value.setUnsigned(srcUnsigned);
            value.resize(dstBits);
        }

        const ApFloat       f      = Math::bitCastToApFloat(value, dstBits);
        const ConstantValue result = ConstantValue::makeFloat(ctx, f, dstBits);
        castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

        return true;
    }

    // Keep failure handling defined even when assertions are disabled.
    castRequest.fail(DiagnosticId::sema_err_cannot_cast, src.typeRef(), dstTypeRef);
    return false;
}

bool Cast::foldConstantBoolToIntLike(Sema& sema, CastRequest& castRequest, TypeRef dstTypeRef)
{
    const TaskContext& ctx = sema.ctx();

    const TypeInfo&      dstType        = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src            = sema.cstMgr().get(castRequest.constantFoldingSrc());
    const bool           b              = src.getBool();
    const auto           targetBits     = dstType.payloadIntLikeBits();
    const bool           targetUnsigned = dstType.isIntLikeUnsigned();

    const ApsInt        value(b ? 1 : 0, targetBits, targetUnsigned);
    const ConstantValue result = ConstantValue::makeFromIntLike(ctx, value, dstType);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantBoolToFloat(Sema& sema, CastRequest& castRequest, TypeRef dstTypeRef)
{
    const TaskContext& ctx = sema.ctx();

    const TypeInfo&      dstType    = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src        = sema.cstMgr().get(castRequest.constantFoldingSrc());
    const uint32_t       targetBits = dstType.payloadFloatBits();

    ApFloat value;
    bool    isExact  = false;
    bool    overflow = false;
    value.set(ApsInt(src.getBool() ? 1 : 0, 1, true), targetBits, isExact, overflow);
    SWC_ASSERT(!overflow);

    const ConstantValue result = ConstantValue::makeFloat(ctx, value, targetBits);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantIntLikeToBool(Sema& sema, CastRequest& castRequest)
{
    const TaskContext&   ctx   = sema.ctx();
    const ConstantValue& src   = sema.cstMgr().get(castRequest.constantFoldingSrc());
    const ApsInt         value = src.getIntLike();
    const bool           b     = !value.isZero();

    const ConstantValue result = ConstantValue::makeBool(ctx, b);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantFloatToBool(Sema& sema, CastRequest& castRequest)
{
    const TaskContext&   ctx   = sema.ctx();
    const ConstantValue& src   = sema.cstMgr().get(castRequest.constantFoldingSrc());
    const bool           value = !src.getFloat().isZero();

    const ConstantValue result = ConstantValue::makeBool(ctx, value);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantIntLikeToIntLike(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TaskContext& ctx = sema.ctx();

    const TypeInfo&      dstType = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src     = sema.cstMgr().get(castRequest.constantFoldingSrc());
    ApsInt               value   = src.getIntLike();

    const uint32_t targetBits     = dstType.payloadIntLikeBits();
    const bool     targetUnsigned = dstType.isIntLikeUnsigned();
    const uint32_t valueBits      = value.bitWidth();

    const uint32_t checkBits = (valueBits > targetBits + 1) ? valueBits : (targetBits + 1);
    bool           overflow  = false;

    if (targetUnsigned)
    {
        // Explicit casts wrap negative bit patterns just like runtime casts,
        // including when inlining makes a previously runtime operand constant.
        // Negative unsigned suffixes (-1_u32) remain errors: LiteralSuffix is
        // distinct from FromExplicitNode. Promotion also retains overflow checks
        // so folding cannot change behavior compared with runtime operands.
        const bool explicitWrap = castRequest.flags.has(CastFlagsE::FromExplicitNode);
        if (!value.isUnsigned() && value.isNegative() && !castRequest.flags.has(CastFlagsE::NoOverflow) && !explicitWrap && targetBits != 0)
        {
            castRequest.fail(DiagnosticId::sema_err_signed_unsigned, srcTypeRef, dstTypeRef, value.toString(), DiagnosticId::sema_note_signed_unsigned);
            return false;
        }

        ApsInt vCheck = value;
        if (!vCheck.isUnsigned())
            vCheck.setUnsigned(true);

        vCheck.resize(checkBits);

        ApsInt maxCheck = ApsInt::maxValue(targetBits, true);
        maxCheck.resize(checkBits);

        if (vCheck.gt(maxCheck))
            overflow = true;
    }
    else
    {
        const ApsInt minSigned = ApsInt::minValue(targetBits, false);
        const ApsInt maxSigned = ApsInt::maxValue(targetBits, false);

        if (!value.isUnsigned())
        {
            ApsInt vCheck = value;
            vCheck.resize(checkBits);

            ApsInt minCheck = minSigned;
            ApsInt maxCheck = maxSigned;
            minCheck.resize(checkBits);
            maxCheck.resize(checkBits);

            if (vCheck.lt(minCheck) || vCheck.gt(maxCheck))
                overflow = true;
        }
        else
        {
            ApsInt vCheck = value;
            vCheck.resize(checkBits);

            ApsInt maxBits = ApsInt::maxValue(targetBits, true);
            maxBits.resize(checkBits);

            ApsInt maxSignedU = maxSigned;
            if (!maxSignedU.isUnsigned())
                maxSignedU.setUnsigned(true);

            maxSignedU.resize(checkBits);

            if (vCheck.gt(maxBits))
            {
                overflow = true;
            }
            else if (vCheck.gt(maxSignedU))
            {
                if (!castRequest.flags.has(CastFlagsE::NoOverflow))
                {
                    castRequest.fail(DiagnosticId::sema_err_signed_unsigned, srcTypeRef, dstTypeRef, value.toString(), DiagnosticId::sema_note_unsigned_signed);
                    return false;
                }
            }
        }
    }

    if (overflow && !castRequest.flags.has(CastFlagsE::NoOverflow))
    {
        castRequest.fail(DiagnosticId::sema_err_literal_overflow, srcTypeRef, dstTypeRef, value.toString());
        return false;
    }

    if (value.isUnsigned() != targetUnsigned)
    {
        if (value.isUnsigned() && !targetUnsigned)
        {
            if (targetBits)
                value.resize(targetBits + 1);
            value.setUnsigned(false);
            if (targetBits)
                value.resize(targetBits);
        }
        else
        {
            if (targetBits)
                value.resize(targetBits);
            value.setUnsigned(true);
        }
    }
    else
    {
        if (targetBits)
            value.resize(targetBits);
    }

    const ConstantValue result = ConstantValue::makeFromIntLike(ctx, value, dstType);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantIntLikeToFloat(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TaskContext&   ctx        = sema.ctx();
    const TypeInfo&      dstType    = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src        = sema.cstMgr().get(castRequest.constantFoldingSrc());
    const ApsInt         intVal     = src.getIntLike();
    const uint32_t       targetBits = dstType.payloadFloatBits();

    ApFloat value;
    bool    isExact  = false;
    bool    overflow = false;
    value.set(intVal, targetBits, isExact, overflow);

    if (overflow && !castRequest.flags.has(CastFlagsE::NoOverflow))
    {
        castRequest.fail(DiagnosticId::sema_err_literal_overflow, srcTypeRef, dstTypeRef, intVal.toString());
        return false;
    }

    const ConstantValue result = ConstantValue::makeFloat(ctx, value, targetBits);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantFloatToIntLike(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TaskContext&   ctx        = sema.ctx();
    const TypeInfo&      dstType    = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src        = sema.cstMgr().get(castRequest.constantFoldingSrc());
    const ApFloat&       srcVal     = src.getFloat();
    const uint32_t       targetBits = dstType.payloadIntLikeBits();
    const bool           isUnsigned = dstType.isIntLikeUnsigned();

    bool         isExact  = false;
    bool         overflow = false;
    const ApsInt value    = srcVal.toInt(targetBits, isUnsigned, isExact, overflow);

    if (overflow && !castRequest.flags.has(CastFlagsE::NoOverflow))
    {
        castRequest.fail(DiagnosticId::sema_err_literal_overflow, srcTypeRef, dstTypeRef, srcVal.toString());
        return false;
    }

    const ConstantValue result = ConstantValue::makeFromIntLike(ctx, value, dstType);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantFloatToFloat(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TaskContext&   ctx        = sema.ctx();
    const TypeInfo&      dstType    = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src        = sema.cstMgr().get(castRequest.constantFoldingSrc());
    const ApFloat&       floatVal   = src.getFloat();
    const uint32_t       targetBits = dstType.payloadFloatBits();

    bool          isExact  = false;
    bool          overflow = false;
    const ApFloat value    = floatVal.toFloat(targetBits, isExact, overflow);

    if (overflow && !castRequest.flags.has(CastFlagsE::NoOverflow))
    {
        castRequest.fail(DiagnosticId::sema_err_literal_overflow, srcTypeRef, dstTypeRef, floatVal.toString());
        return false;
    }

    const ConstantValue result = ConstantValue::makeFloat(ctx, value, targetBits);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantIntLikeToPointer(Sema& sema, CastRequest& castRequest, TypeRef dstTypeRef)
{
    TaskContext&         ctx     = sema.ctx();
    const TypeInfo&      dstType = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src     = sema.cstMgr().get(castRequest.constantFoldingSrc());

    ApsInt value = src.getIntLike();
    value.resize(64);
    value.setUnsigned(true);

    const uint64_t ptrValue = value.as64();
    ConstantValue  result;
    if (dstType.isValuePointer())
        result = ConstantValue::makeValuePointer(ctx, dstType.payloadTypeRef(), ptrValue, dstType.flags());
    else
        result = ConstantValue::makeBlockPointer(ctx, dstType.payloadTypeRef(), ptrValue, dstType.flags());

    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

bool Cast::foldConstantPointerToIntLike(Sema& sema, CastRequest& castRequest, TypeRef dstTypeRef)
{
    const TaskContext&   ctx     = sema.ctx();
    const TypeInfo&      dstType = sema.typeMgr().get(dstTypeRef);
    const ConstantValue& src     = sema.cstMgr().get(castRequest.constantFoldingSrc());

    // A relocatable address has no integer value until the program is loaded.
    // Keep the pointer operand so native lowering can relocate it before the cast.
    if (src.dataSegmentRef().isValid())
    {
        castRequest.setConstantFoldingResult(ConstantRef::invalid());
        return true;
    }

    uint64_t ptrValue = 0;
    if (src.isValuePointer())
        ptrValue = src.getValuePointer();
    else if (src.isBlockPointer())
        ptrValue = src.getBlockPointer();
    else
    {
        ApsInt value = src.getIntLike();
        value.resize(64);
        value.setUnsigned(true);
        ptrValue = value.as64();
    }

    const ApsInt        intValue = ApsInt::makeUnsigned64(ptrValue);
    const ConstantValue result   = ConstantValue::makeFromIntLike(ctx, intValue, dstType);
    castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(ctx, result));

    return true;
}

Result Cast::castConstant(Sema& sema, ConstantRef& result, CastRequest& castRequest, ConstantRef cstRef, TypeRef targetTypeRef)
{
    const ConstantValue& cst        = sema.cstMgr().get(cstRef);
    const TypeRef        srcTypeRef = cst.typeRef();
    castRequest.srcConstRef         = cstRef;
    castRequest.outConstRef         = ConstantRef::invalid();

    const auto res = castAllowed(sema, castRequest, srcTypeRef, targetTypeRef);
    if (res != Result::Continue)
    {
        if (res == Result::Error)
            return emitCastFailure(sema, castRequest.failure);

        return res;
    }

    result = castRequest.outConstRef;
    if (result.isValid() && sema.cstMgr().get(result).typeRef() == targetTypeRef)
        return Result::Continue;

    if (srcTypeRef == targetTypeRef)
    {
        result = cstRef;
        return Result::Continue;
    }

    // Struct literals fold field by field in castAllowed. An incomplete fold
    // needs the original field expressions for runtime construction; a synthetic
    // stored-value node would lose them and reject valid literal conversions.
    if (sema.typeMgr().get(srcTypeRef).isAggregateStruct() && sema.typeMgr().get(targetTypeRef).isStruct())
    {
        result = ConstantRef::invalid();
        return Result::Continue;
    }

    const AstNodeRef syntheticNodeRef = makeSyntheticConstantNode(sema, cstRef, srcTypeRef, castRequest.errorNodeRef);
    SemaNodeView     syntheticView(sema, syntheticNodeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
    SWC_RESULT(cast(sema, syntheticView, targetTypeRef, castRequest.kind, castRequest.flags));

    result = syntheticView.cstRef();
    return Result::Continue;
}

Result Cast::castConstant(Sema& sema, ConstantRef& result, ConstantRef cstRef, TypeRef targetTypeRef, AstNodeRef errorNodeRef, CastKind castKind)
{
    CastRequest castRequest(castKind);
    castRequest.errorNodeRef = errorNodeRef;

    return castConstant(sema, result, castRequest, cstRef, targetTypeRef);
}

Result Cast::promoteConstants(Sema& sema, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView, ConstantRef& leftCstRef, ConstantRef& rightCstRef, bool force32BitInts, bool signUnificationOnly)
{
    TypeRef leftTypeRef  = nodeLeftView.typeRef();
    TypeRef rightTypeRef = nodeRightView.typeRef();
    if (!force32BitInts && leftTypeRef == rightTypeRef)
        return Result::Continue;

    const TypeInfo* leftType  = nodeLeftView.type();
    const TypeInfo* rightType = nodeRightView.type();
    SWC_ASSERT(leftType->isScalarNumeric() && rightType->isScalarNumeric());

    const bool leftConcrete  = leftType->isConcreteScalar();
    const bool rightConcrete = rightType->isConcreteScalar();

    leftCstRef  = nodeLeftView.cstRef();
    rightCstRef = nodeRightView.cstRef();

    // Offer the left type to a contextually typed right operand, matching
    // binary-expression analysis before the operator is finalized.
    if (leftType->isFloat() && rightType->isFloatUnsized() && SemaHelpers::canUseContextualBinding(sema, nodeRightView.nodeRef()))
    {
        CastRequest castRequest(CastKind::Implicit);
        castRequest.errorNodeRef = nodeRightView.nodeRef();
        SWC_RESULT(castConstant(sema, rightCstRef, castRequest, rightCstRef, leftTypeRef));
        rightTypeRef = sema.cstMgr().get(rightCstRef).typeRef();
    }

    // Concretize against a concrete sibling; keep two unsized values flexible
    // until their final destination is known.
    if (leftConcrete != rightConcrete)
    {
        const SemaNodeView& unsizedView = leftConcrete ? nodeRightView : nodeLeftView;
        const TypeInfo&     peerType    = leftConcrete ? *leftType : *rightType;
        ConstantRef&        constant    = leftConcrete ? rightCstRef : leftCstRef;
        TypeRef&            typeRef     = leftConcrete ? rightTypeRef : leftTypeRef;

        if (unsizedView.type()->isIntUnsized() && peerType.isCharRune())
        {
            SWC_RESULT(castConstant(sema, constant, constant, peerType.typeRef(), unsizedView.nodeRef(), CastKind::Promotion));
        }
        else
        {
            const TypeInfo::Sign hintSign = peerType.isInt() ? peerType.payloadIntSign() : TypeInfo::Sign::Signed;
            SWC_RESULT(concretizeConstant(sema, constant, unsizedView.nodeRef(), constant, hintSign));
        }

        typeRef = sema.cstMgr().get(constant).typeRef();
    }

    const TypeRef promotedTypeRef = sema.typeMgr().promote(leftTypeRef, rightTypeRef, force32BitInts);

    // Shifts use promotion only to widen operands, then restore the left sign.
    // Range-checking that intermediate type would reject valid negative left
    // operands paired with unsigned counts.
    CastRequest leftRequest(CastKind::Promotion);
    leftRequest.errorNodeRef = nodeLeftView.nodeRef();

    CastRequest rightRequest(CastKind::Promotion);
    rightRequest.errorNodeRef = nodeRightView.nodeRef();

    if (signUnificationOnly)
    {
        leftRequest.flags.add(CastFlagsE::NoOverflow);
        rightRequest.flags.add(CastFlagsE::NoOverflow);
    }

    SWC_RESULT(castConstant(sema, leftCstRef, leftRequest, leftCstRef, promotedTypeRef));
    SWC_RESULT(castConstant(sema, rightCstRef, rightRequest, rightCstRef, promotedTypeRef));

    return Result::Continue;
}

Result Cast::concretizeConstant(Sema& sema, ConstantRef& result, AstNodeRef nodeOwnerRef, ConstantRef cstRef, TypeInfo::Sign hintSign)
{
    if (!concretizeConstant(sema, result, cstRef, hintSign))
        return SemaError::raiseLiteralTooBig(sema, nodeOwnerRef, sema.cstMgr().get(cstRef));

    return Result::Continue;
}

bool Cast::concretizeConstant(Sema& sema, ConstantRef& result, ConstantRef cstRef, TypeInfo::Sign hintSign)
{
    TaskContext&         ctx     = sema.ctx();
    const ConstantValue& srcCst  = sema.cstMgr().get(cstRef);
    const TypeManager&   typeMgr = ctx.typeMgr();
    const TypeInfo&      ty      = typeMgr.get(srcCst.typeRef());

    if (ty.isIntUnsized())
    {
        TypeInfo::Sign sign = ty.payloadIntSign();
        if (sign == TypeInfo::Sign::Unknown)
            sign = hintSign;
        const bool allowUnsignedDefault = sign == TypeInfo::Sign::Unknown;
        if (sign == TypeInfo::Sign::Unknown)
            sign = TypeInfo::Sign::Signed;

        ApsInt value = srcCst.getIntLike();
        value.setSigned(sign == TypeInfo::Sign::Signed);

        bool     overflow = false;
        uint32_t destBits = TypeManager::chooseConcreteScalarWidth(value.minBits(), overflow);
        if (overflow && allowUnsignedDefault && sign == TypeInfo::Sign::Signed && !srcCst.getIntLike().isNegative())
        {
            sign = TypeInfo::Sign::Unsigned;
            value.setUnsigned(true);
            destBits = TypeManager::chooseConcreteScalarWidth(value.minBits(), overflow);
        }
        if (overflow)
            return false;

        value.resize(destBits);
        value.setSigned(sign == TypeInfo::Sign::Signed);

        const TypeRef       concreteTypeRef = typeMgr.typeInt(destBits, sign);
        const TypeInfo&     concreteTy      = typeMgr.get(concreteTypeRef);
        const ConstantValue intVal          = ConstantValue::makeFromIntLike(ctx, value, concreteTy);
        result                              = sema.cstMgr().addConstant(ctx, intVal);

        return true;
    }

    // Runtime reflection expects rune, not the compile-time character type,
    // when untyped characters become standalone or variadic values.
    if (ty.isChar())
    {
        result = sema.cstMgr().addConstant(ctx, ConstantValue::makeRune(ctx, srcCst.getChar()));
        return true;
    }

    if (ty.isFloatUnsized())
    {
        const ApFloat& srcF     = srcCst.getFloat();
        bool           overflow = false;
        const uint32_t destBits = TypeManager::chooseConcreteScalarWidth(srcF.minBits(), overflow);
        if (overflow)
            return false;

        bool                isExact   = false;
        const ApFloat       concreteF = srcF.toFloat(destBits, isExact, overflow);
        const ConstantValue floatVal  = ConstantValue::makeFloat(ctx, concreteF, destBits);
        result                        = sema.cstMgr().addConstant(ctx, floatVal);

        return true;
    }

    if (srcCst.isAggregate())
    {
        const auto&   values             = srcCst.getAggregate();
        const TypeRef unifiedElemTypeRef = unifiedArrayLiteralElemTypeRef(sema, cstRef, srcCst.typeRef());

        SmallVector<ConstantRef> concretizedValues;
        concretizedValues.reserve(values.size());

        bool changed = false;
        for (const ConstantRef valueRef : values)
        {
            ConstantRef concretizedValueRef = ConstantRef::invalid();
            if (concretizeUntypedArrayElement(sema, concretizedValueRef, valueRef, unifiedElemTypeRef))
            {
                concretizedValues.push_back(concretizedValueRef);
                changed = changed || concretizedValueRef != valueRef;
                continue;
            }

            if (!concretizeConstant(sema, concretizedValueRef, valueRef, hintSign))
                return false;

            concretizedValues.push_back(concretizedValueRef);
            changed = changed || concretizedValueRef != valueRef;
        }

        if (!changed)
        {
            result = cstRef;
            return true;
        }

        ConstantValue concretizedAggregate;
        if (srcCst.isAggregateArray())
            concretizedAggregate = ConstantValue::makeAggregateArray(ctx, concretizedValues);
        else
            concretizedAggregate = ConstantValue::makeAggregateStruct(ctx, ty.payloadAggregate().names, concretizedValues);

        result = sema.cstMgr().addConstant(ctx, concretizedAggregate);

        return true;
    }

    result = cstRef;
    return true;
}

SWC_END_NAMESPACE();

#include "pch.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/CastConstant.h"
#include "Compiler/Sema/Cast/CastElementHelpers.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantLower.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaEscape.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaJIT.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/CompilerInstance.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool hasTypedIntegerSuffix(const Sema& sema, AstNodeRef nodeRef)
    {
        while (nodeRef.isValid())
        {
            const AstNode& node = sema.node(nodeRef);
            if (node.is(AstNodeId::SuffixLiteral))
                return true;

            if (node.is(AstNodeId::UnaryExpr))
                nodeRef = node.cast<AstUnaryExpr>().nodeExprRef;
            else if (node.is(AstNodeId::CastExpr))
                nodeRef = node.cast<AstCastExpr>().nodeExprRef;
            else if (node.is(AstNodeId::InitializerExpr))
                nodeRef = node.cast<AstInitializerExpr>().nodeExprRef;
            else if (node.is(AstNodeId::NamedArgument))
                nodeRef = node.cast<AstNamedArgument>().nodeArgRef;
            else
                return false;
        }

        return false;
    }

    Result adaptIntegerConstantToPeer(Sema& sema, SemaNodeView& candidate, const SemaNodeView& peer, CastKind castKind, AstNodeRef sourceRef)
    {
        const TypeInfo* candidateType = candidate.type();
        const TypeInfo* peerType      = peer.type();
        if (!candidateType || !candidateType->isInt() || !candidate.cstRef().isValid() ||
            !peerType->isInt() || !peerType->payloadIntBits())
            return Result::Continue;

        // Preserve width promotion even when inlining makes a sized operand constant.
        if (candidateType->payloadIntBits() && candidateType->isIntUnsigned() == peerType->isIntUnsigned())
            return Result::Continue;

        if (hasTypedIntegerSuffix(sema, sourceRef.isValid() ? sourceRef : candidate.nodeRef()))
            return Result::Continue;

        const ConstantValue& constant   = sema.cstMgr().get(candidate.cstRef());
        ApsInt               value      = constant.getIntLike();
        const bool           isNegative = !value.isUnsigned() && value.isNegative();
        if (peerType->isIntUnsigned() && isNegative)
            return Result::Continue;

        if (peerType->isIntSigned() && !isNegative)
        {
            value.setUnsigned(true);
            value.resize(ApInt::maxBitWidth());
        }
        value.setUnsigned(peerType->isIntUnsigned());
        if (value.minBits() > peerType->payloadIntBits())
            return Result::Continue;

        return Cast::castIfNeeded(sema, candidate, peer.typeRef(), castKind);
    }

    AstNodeRef unwrapStructSpecCastSourceArgRef(const Sema& sema, AstNodeRef nodeRef)
    {
        while (nodeRef.isValid())
        {
            const AstNode& node = sema.node(nodeRef);
            if (node.is(AstNodeId::NamedArgument))
            {
                nodeRef = node.cast<AstNamedArgument>().nodeArgRef;
                continue;
            }

            if (node.is(AstNodeId::InitializerExpr))
            {
                nodeRef = node.cast<AstInitializerExpr>().nodeExprRef;
                continue;
            }

            return nodeRef;
        }

        return AstNodeRef::invalid();
    }

    bool isProvablyNullRuntimeAnyConstant(const ConstantValue& cst)
    {
        if (!cst.isStruct())
            return false;

        const std::span anyBytes = cst.getStruct();
        if (anyBytes.size() != sizeof(Runtime::Any))
            return false;

        Runtime::Any runtimeAny{};
        std::memcpy(&runtimeAny, anyBytes.data(), sizeof(runtimeAny));
        return !runtimeAny.value && !runtimeAny.type;
    }

    bool isProvablyNullConstant(Sema& sema, const TypeRef srcTypeRef, const ConstantValue& cst)
    {
        if (cst.isNull())
            return true;
        if (cst.isValuePointer())
            return !cst.getValuePointer();
        if (cst.isBlockPointer())
            return !cst.getBlockPointer();
        if (cst.isSlice())
            return !cst.getSlice().data();
        if (cst.isString())
            return !cst.getString().data();

        const TypeInfo& unwrappedType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), srcTypeRef);
        if (unwrappedType.isAny())
            return isProvablyNullRuntimeAnyConstant(cst);

        if (cst.isInt())
        {
            const bool hasScalarNullRepresentation = unwrappedType.isAnyPointer() ||
                                                     unwrappedType.isCString() ||
                                                     unwrappedType.isTypeInfo() ||
                                                     (unwrappedType.isFunction() && !unwrappedType.isLambdaClosure());
            return hasScalarNullRepresentation && cst.getInt().isZero();
        }

        return false;
    }

    Result validateNonNullableConstant(Sema& sema, CastRequest& castRequest, const TypeRef constantTypeRef, const TypeRef srcTypeRef, const TypeRef dstTypeRef, const ConstantRef cstRef)
    {
        if (cstRef.isInvalid() || !sema.typeMgr().get(dstTypeRef).isNonNullable())
            return Result::Continue;

        // The release store of a 'late' slot carries the one null a non-null destination accepts.
        if (castRequest.flags.has(CastFlagsE::LateRelease))
            return Result::Continue;
        if (!isProvablyNullConstant(sema, constantTypeRef, sema.cstMgr().get(cstRef)))
            return Result::Continue;

        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
    }

    Result waitEnumCompletion(Sema& sema, const CastRequest& castRequest, const TypeInfo& typeInfo)
    {
        if (!typeInfo.isEnum())
            return Result::Continue;

        const AstNodeRef waitNodeRef = castRequest.errorNodeRef.isValid() ? castRequest.errorNodeRef : sema.curNodeRef();
        return sema.waitSemaCompleted(&typeInfo, waitNodeRef);
    }

    Result collectAggregateStructConstantFieldValues(Sema& sema, SmallVector<ConstantRef>& outValues, ConstantRef srcCstRef, const TypeInfo& srcType)
    {
        const size_t         count  = srcType.isStruct() ? srcType.payloadSymStruct().fields().size() : srcType.payloadAggregate().types.size();
        const ConstantValue& srcCst = sema.cstMgr().get(srcCstRef);
        if (srcCst.isAggregateStruct())
        {
            for (const ConstantRef valueRef : srcCst.getAggregateStruct())
                outValues.push_back(valueRef);

            return Result::Continue;
        }

        SWC_ASSERT(srcCst.isStruct());

        const std::span<const std::byte> srcBytes = srcCst.getStruct();
        uint64_t                         offset   = 0;
        outValues.reserve(count);

        for (size_t i = 0; i < count; ++i)
        {
            const TypeRef   elemTypeRef = srcType.isStruct() ? srcType.payloadSymStruct().fields()[i]->typeRef() : srcType.payloadAggregate().types[i];
            const TypeInfo& elemType    = sema.typeMgr().get(elemTypeRef);
            uint32_t        align       = elemType.alignOf(sema.ctx());
            const uint64_t  elemSize    = elemType.sizeOf(sema.ctx());
            if (!align)
                align = 1;

            offset = srcType.isStruct() ? srcType.payloadSymStruct().fields()[i]->offset() : Math::alignUpU64(offset, align);
            if (!elemSize)
            {
                outValues.push_back(sema.cstMgr().addZeroPayloadConstant(sema.ctx(), elemTypeRef));
                continue;
            }

            SWC_ASSERT(offset + elemSize <= srcBytes.size());
            const std::span   elemBytes{srcBytes.data() + offset, elemSize};
            const ConstantRef el = ConstantHelpers::materializeStaticPayloadConstant(sema, elemTypeRef, elemBytes);
            SWC_INTERNAL_CHECK(el.isValid());
            outValues.push_back(el);
            offset += elemSize;
        }

        return Result::Continue;
    }

    Result castRecordOrTupleToAggregate(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef, const TypeInfo& srcType, const TypeInfo& dstType)
    {
        SmallVector<TypeRef>     structTypes;
        std::span<const TypeRef> sourceTypes;
        if (srcType.isStruct())
        {
            SWC_RESULT(sema.waitSemaCompleted(&srcType, castRequest.errorNodeRef));
            if (srcType.payloadSymStruct().isUnion() || !srcType.payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous))
                return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            for (const SymbolVariable* field : srcType.payloadSymStruct().fields())
                structTypes.push_back(field->typeRef());
            sourceTypes = structTypes.span();
        }
        else
            sourceTypes = srcType.payloadAggregate().types;
        const auto& dstAggregate = dstType.payloadAggregate();
        if (sourceTypes.size() != dstAggregate.types.size())
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        if (srcType.isPositionalTuple() != dstType.isPositionalTuple())
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        SmallVector<size_t> sourceIndices;
        for (size_t i = 0; i < dstAggregate.types.size(); ++i)
        {
            size_t sourceIndex = i;
            if (!dstType.isPositionalTuple())
            {
                if (dstAggregate.names[i].isInvalid())
                    return castRequest.fail(DiagnosticId::sema_err_record_needs_field_name, srcTypeRef, dstTypeRef);

                const bool found = srcType.isStruct() ? srcType.payloadSymStruct().tryGetFieldIndexByName(sourceIndex, dstAggregate.names[i]) : srcType.tryGetAggregateMemberIndexByName(sourceIndex, sema.ctx(), dstAggregate.names[i]);
                if (!found)
                    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            }
            sourceIndices.push_back(sourceIndex);
            CastRequest  elemRequest = castRequest.makeNested();
            const Result res         = Cast::castAllowed(sema, elemRequest, sourceTypes[sourceIndex], dstAggregate.types[i]);
            if (res != Result::Continue)
            {
                castRequest.failure = elemRequest.failure;
                return res;
            }
        }

        if (!castRequest.materializeConstantResult())
            return Result::Continue;

        SmallVector<ConstantRef> values;
        SWC_RESULT(collectAggregateStructConstantFieldValues(sema, values, castRequest.constantFoldingSrc(), srcType));
        SWC_ASSERT(values.size() == sourceTypes.size());

        SmallVector<ConstantRef> reordered;
        for (size_t i = 0; i < values.size(); ++i)
        {
            const size_t sourceIndex = sourceIndices[i];
            CastRequest  elemRequest = castRequest.makeNested();
            elemRequest.setConstantFoldingSrc(values[sourceIndex]);
            const Result res = Cast::castAllowed(sema, elemRequest, sourceTypes[sourceIndex], dstAggregate.types[i]);
            if (res != Result::Continue)
            {
                castRequest.failure = elemRequest.failure;
                return res;
            }
            const ConstantRef castedRef = elemRequest.constantFoldingResult();
            reordered.push_back(castedRef.isValid() ? castedRef : values[sourceIndex]);
        }

        const ConstantValue result = ConstantValue::makeAggregateStruct(sema.ctx(), dstAggregate.names, reordered.span());
        castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(sema.ctx(), result));

        return Result::Continue;
    }

    // Convert the fields of a tuple or record literal in place. The literal keeps its own field
    // order: 'outHandled' tells whether it now has the destination type.
    Result castRuntimeRecordLiteralFields(Sema& sema, bool& outHandled, SemaNodeView& view, TypeRef dstTypeRef, CastKind kind, CastFlags flags)
    {
        outHandled = false;
        if (view.hasConstant() || view.typeRef() == dstTypeRef || !view.type()->isAggregateStruct() || flags.hasAny({CastFlagsE::BitCast, CastFlagsE::ForceConstEval}))
            return Result::Continue;

        const TypeInfo& source = *view.type();
        const TypeInfo& target = sema.typeMgr().get(dstTypeRef);
        if (!target.isAggregateStruct())
            return Result::Continue;

        const bool isExplicit = flags.has(CastFlagsE::FromExplicitNode);
        AstNodeRef literalRef = view.nodeRef();
        if (isExplicit)
            literalRef = sema.resolvedNodeRef(sema.node(literalRef).cast<AstCastExpr>().nodeExprRef);
        SmallVector<AstNodeRef> wrappers;
        while (const auto* paren = sema.node(literalRef).safeCast<AstParenExpr>())
        {
            wrappers.push_back(literalRef);
            literalRef = sema.resolvedNodeRef(paren->nodeExprRef);
        }

        const auto* literal = sema.node(literalRef).safeCast<AstStructLiteral>();
        if (!literal)
            return Result::Continue;

        SmallVector<AstNodeRef> fields;
        literal->collectChildren(fields, sema.ast());
        const auto& targetTypes = target.payloadAggregate().types;
        const auto& fieldNames  = source.payloadAggregate().names;
        SWC_ASSERT(fields.size() == targetTypes.size());

        SmallVector<TypeRef> fieldTypes;
        for (size_t i = 0; i < fields.size(); ++i)
        {
            size_t targetIndex = i;
            if (!target.isPositionalTuple())
            {
                const bool found = target.tryGetAggregateMemberIndexByName(targetIndex, sema.ctx(), fieldNames[i]);
                SWC_ASSERT(found);
            }
            fieldTypes.push_back(targetTypes[targetIndex]);
        }

        // An unsized constant has no slot in the inferred record. Convert the field
        // expressions before materializing the literal so every store uses its final layout.
        flags.remove(CastFlagsE::FromExplicitNode | CastFlagsE::ConstSource);
        for (size_t i = 0; i < fields.size(); ++i)
        {
            SemaNodeView field = sema.viewNodeTypeConstant(CastElementHelpers::fieldValueNodeRef(sema, fields[i]));
            SWC_RESULT(Cast::castIfNeeded(sema, field, fieldTypes[i], kind, flags));
            CastElementHelpers::refreshNamedArgumentPayload(sema, fields[i]);
        }

        const TypeRef   literalTypeRef = sema.typeMgr().addType(TypeInfo::makeAggregateStruct(fieldNames, fieldTypes.span()));
        const TypeInfo& literalType    = sema.typeMgr().get(literalTypeRef);

        auto* lowering = sema.loweringPayload<CodeGenLoweringPayload>(literalRef);
        if (lowering && lowering->runtimeStorageSym)
        {
            SWC_RESULT(sema.waitSemaCompleted(&literalType, literalRef));
            lowering->runtimeStorageSym->setTypeRef(literalTypeRef);
        }
        sema.setType(literalRef, literalTypeRef);
        for (const AstNodeRef wrapper : wrappers)
            sema.setType(wrapper, literalTypeRef);

        outHandled = literalTypeRef == dstTypeRef;
        if (outHandled || isExplicit)
            sema.setType(view.nodeRef(), dstTypeRef);
        view.recompute(sema);
        return Result::Continue;
    }

    bool isImplicitNullableQualificationCast(const TypeInfo& srcType, const TypeInfo& dstType)
    {
        if (srcType.isNullable() == dstType.isNullable())
            return false;
        if (!srcType.isSupportsNullableQualifier() || !dstType.isSupportsNullableQualifier())
            return false;
        if (srcType.kind() != dstType.kind())
            return false;
        if (srcType.isConst() != dstType.isConst())
            return false;

        switch (srcType.kind())
        {
            case TypeInfoKind::ValuePointer:
            case TypeInfoKind::BlockPointer:
            case TypeInfoKind::Slice:
                return srcType.payloadTypeRef() == dstType.payloadTypeRef();

            case TypeInfoKind::String:
            case TypeInfoKind::CString:
            case TypeInfoKind::Any:
            case TypeInfoKind::TypeInfo:
                return true;

            case TypeInfoKind::Function:
                return &srcType.payloadSymFunction() == &dstType.payloadSymFunction();

            case TypeInfoKind::Interface:
                return &srcType.payloadSymInterface() == &dstType.payloadSymInterface();

            default:
                return false;
        }
    }

    Result castChangeNullableQualifier(Sema& sema, CastRequest& castRequest, const TypeRef dstTypeRef)
    {
        if (!castRequest.materializeConstantResult())
            return Result::Continue;

        ConstantValue result = sema.cstMgr().get(castRequest.constantFoldingSrc());
        result.setTypeRef(dstTypeRef);
        castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(sema.ctx(), result));

        return Result::Continue;
    }

    // Conditions test presence; strings and slices test data, not length.
    // Reject types declared non-null, but use the declared type rather than
    // flow facts so nullable guards remain valid after narrowing.
    bool isBoolTestAlwaysTrue(Sema& sema, const CastRequest& castRequest, TypeRef srcTypeRef)
    {
        const TypeInfo& srcType = sema.typeMgr().get(srcTypeRef);
        if (!srcType.isSupportsNullableQualifier() || srcType.isNullable())
            return false;

        if (castRequest.errorNodeRef.isInvalid())
            return true;

        // Inlined guards retain the nullable parameter's declared contract,
        // even when the caller substitutes a non-null argument.
        if (const SymbolVariable* sourceParam = sema.constAssignSourceParameter(castRequest.errorNodeRef); sourceParam != nullptr)
        {
            const TypeRef paramTypeRef = sema.typeMgr().unwrapAliasEnumOrSelf(sema.ctx(), sourceParam->typeRef());
            if (paramTypeRef.isValid() && sema.typeMgr().get(paramTypeRef).isNullable())
                return false;
        }

        const TypeRef storedTypeRef = sema.viewStored(castRequest.errorNodeRef, SemaNodeViewPartE::Type).typeRef();
        if (storedTypeRef.isInvalid())
            return true;

        const TypeRef concreteStoredTypeRef = sema.typeMgr().unwrapAliasEnumOrSelf(sema.ctx(), storedTypeRef);
        return !sema.typeMgr().get(concreteStoredTypeRef).isNullable();
    }

    // Suggest dereferencing pointers, testing string/slice length, or declaring
    // other presence-tested values nullable, as appropriate to the type.
    DiagnosticId boolTestAlwaysTrueDiagId(const TypeInfo& srcType)
    {
        if (srcType.isAnyPointer())
            return DiagnosticId::sema_err_bool_test_not_nullable;
        if (srcType.isStringOrSlice())
            return DiagnosticId::sema_err_bool_test_not_nullable_emptiness;

        return DiagnosticId::sema_err_bool_test_not_nullable_absence;
    }

    bool isTruthyBoolCastKind(const CastKind castKind)
    {
        return castKind == CastKind::Condition ||
               castKind == CastKind::BoolExpr ||
               castKind == CastKind::Parameter ||
               castKind == CastKind::Initialization ||
               castKind == CastKind::Assignment;
    }

    bool isImplicitValueBoolCastKind(const CastKind castKind)
    {
        return castKind == CastKind::Parameter ||
               castKind == CastKind::Initialization ||
               castKind == CastKind::Assignment;
    }

    bool isStrictBoolExprCastKind(const CastKind castKind)
    {
        return castKind == CastKind::BoolExpr;
    }

    bool isConstSourceBinding(Sema& sema, const SemaNodeView& view, ConstantRef cstRef)
    {
        if (view.sym())
            return view.sym()->isConstant();

        if (SemaCheck::isConstAssignmentTarget(sema, view.nodeRef(), view))
            return true;

        return cstRef.isValid() && !view.hasSymbol();
    }

    bool castNeedsOverflowRuntimeSafety(Sema& sema, TypeRef srcTypeRef, TypeRef dstTypeRef, CastFlags castFlags)
    {
        if (castFlags.hasAny({CastFlagsE::BitCast, CastFlagsE::NoOverflow}))
            return false;
        if (!sema.frame().currentAttributes().hasRuntimeSafety(sema.runtimeSafetyGuards(), Runtime::SafetyWhat::Overflow))
            return false;

        if (!srcTypeRef.isValid() || !dstTypeRef.isValid())
            return false;

        const TypeInfo& srcType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), srcTypeRef);
        const TypeInfo& dstType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstTypeRef);
        if (srcType.typeRef() == dstType.typeRef())
            return false;

        if (srcType.isNumericIntLike() && dstType.isNumericIntLike())
        {
            if (srcType.isBool() || dstType.isBool())
                return false;

            const bool     srcUnsigned = srcType.isIntLikeUnsigned();
            const bool     dstUnsigned = dstType.isIntLikeUnsigned();
            const uint32_t srcBits     = srcType.payloadIntLikeBits();
            const uint32_t dstBits     = dstType.payloadIntLikeBits();

            if (srcUnsigned == dstUnsigned)
                return srcBits > dstBits;

            if (srcUnsigned && !dstUnsigned)
                return srcBits >= dstBits;

            return true;
        }

        if (srcType.isFloat() && dstType.isNumericIntLike() && !dstType.isBool())
            return true;

        return false;
    }

    Result foldConstantPointerLikeToBool(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef)
    {
        const TypeInfo& srcType = sema.typeMgr().get(srcTypeRef);
        const uint64_t  sizeOf  = srcType.sizeOf(sema.ctx());
        if (!sizeOf)
        {
            castRequest.setConstantFoldingResult(sema.cstMgr().cstFalse());
            return Result::Continue;
        }

        std::vector valueBytes(sizeOf, std::byte{0});
        SWC_RESULT(ConstantLower::lowerToBytes(sema, std::span{valueBytes.data(), valueBytes.size()}, castRequest.constantFoldingSrc(), srcType));

        uint64_t       rawValue = 0;
        const uint64_t offset   = srcType.isInterface() ? offsetof(Runtime::Interface, itable) : 0;
        std::memcpy(&rawValue, valueBytes.data() + offset, std::min<uint64_t>(sizeof(rawValue), valueBytes.size() - offset));
        castRequest.setConstantFoldingResult(rawValue ? sema.cstMgr().cstTrue() : sema.cstMgr().cstFalse());

        return Result::Continue;
    }

    ConstantRef readIndirectValueConstant(Sema& sema, ConstantRef refCstRef, TypeRef valueTypeRef)
    {
        if (refCstRef.isInvalid() || !valueTypeRef.isValid())
            return ConstantRef::invalid();

        const ConstantValue& refCst = sema.cstMgr().get(refCstRef);
        if (!refCst.isValuePointer() || !refCst.getValuePointer())
            return ConstantRef::invalid();

        const auto      valuePtr             = reinterpret_cast<const void*>(refCst.getValuePointer());
        const TypeRef   aliasResolvedTypeRef = sema.typeMgr().get(valueTypeRef).unwrap(sema.ctx(), valueTypeRef, TypeExpandE::Alias);
        const TypeRef   valueNoAliasTypeRef  = aliasResolvedTypeRef.isValid() ? aliasResolvedTypeRef : valueTypeRef;
        const TypeInfo& valueNoAliasType     = sema.typeMgr().get(valueNoAliasTypeRef);
        if (valueNoAliasType.isEnum())
        {
            const TypeRef       underlyingTypeRef = valueNoAliasType.payloadSymEnum().underlyingTypeRef();
            const ConstantValue underlyingCst     = ConstantValue::make(sema.ctx(), valuePtr, underlyingTypeRef, ConstantValue::PayloadOwnership::Borrowed);
            if (!underlyingCst.isValid())
                return ConstantRef::invalid();

            const ConstantRef   underlyingCstRef = sema.cstMgr().addConstant(sema.ctx(), underlyingCst);
            const ConstantValue enumCst          = ConstantValue::makeEnumValue(sema.ctx(), underlyingCstRef, valueNoAliasTypeRef);
            return sema.cstMgr().addConstant(sema.ctx(), enumCst);
        }

        const ConstantValue valueCst = ConstantValue::make(sema.ctx(), valuePtr, valueNoAliasTypeRef, ConstantValue::PayloadOwnership::Borrowed);
        if (!valueCst.isValid())
            return ConstantRef::invalid();

        return sema.cstMgr().addConstant(sema.ctx(), valueCst);
    }

    Result setupCastOverflowRuntimeSafety(Sema& sema, AstNodeRef nodeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, CastFlags castFlags)
    {
        if (!castNeedsOverflowRuntimeSafety(sema, srcTypeRef, dstTypeRef, castFlags))
            return Result::Continue;

        return SemaHelpers::setupRuntimeSafetyPanic(sema, nodeRef, Runtime::SafetyWhat::Overflow, sema.node(nodeRef).codeRef());
    }

    Result setupCastFromAnyRuntime(Sema& sema, AstNodeRef nodeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, CastFlags castFlags)
    {
        if (castFlags.has(CastFlagsE::BitCast))
            return Result::Continue;
        if (!srcTypeRef.isValid() || !dstTypeRef.isValid())
            return Result::Continue;

        const TypeInfo& srcType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), srcTypeRef);
        if (!srcType.isAny())
            return Result::Continue;

        const TypeInfo& dstType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstTypeRef);
        if (dstType.isAny())
            return Result::Continue;

        const bool fromExplicitNode = castFlags.has(CastFlagsE::FromExplicitNode);
        if (!fromExplicitNode && !Cast::isImplicitNullableAnyStringCast(srcType, dstType))
            return Result::Continue;

        const bool assumedCast          = castFlags.has(CastFlagsE::Assume) && !castFlags.has(CastFlagsE::Fallible);
        const auto typeSafety           = assumedCast ? Runtime::SafetyWhat::Assume : Runtime::SafetyWhat::DynCast;
        const auto nullSafety           = assumedCast ? Runtime::SafetyWhat::Assume : Runtime::SafetyWhat::Null;
        const bool hasDynCastSafety     = sema.frame().currentAttributes().hasRuntimeSafety(sema.runtimeSafetyGuards(), typeSafety);
        const bool dstUsesTypeInfoMatch = dstType.isStruct() || dstType.isPointerOrReference() || (!dstType.isInterface() && !dstType.isAnyVariadic());
        if (!dstUsesTypeInfoMatch)
            return Result::Continue;

        // The 'any' payload may hold a null value: extracting it into a bare (non-null)
        // destination is guarded like an implicit 'notnull'.
        const bool hasNullExtractSafety = dstType.isNonNullable() &&
                                          sema.frame().currentAttributes().hasRuntimeSafety(sema.runtimeSafetyGuards(), nullSafety);

        auto& payload = SemaHelpers::ensureCodeGenLoweringPayload(sema, nodeRef);

        if (hasDynCastSafety)
            payload.addRuntimeSafety(typeSafety);
        if (hasNullExtractSafety)
            payload.addRuntimeSafety(nullSafety);

        if (!sema.isCurrentFunction())
            return Result::Continue;

        // Unchecked assume extraction reads boxed values directly, so runtime
        // lookup would add dead dependencies. Pointer, reference, and interface
        // destinations still need lookup to adjust borrowed addresses.
        const bool directAssumedValue = castFlags.has(CastFlagsE::Assume) &&
                                        !castFlags.hasAny({CastFlagsE::Try, CastFlagsE::NoOverflow, CastFlagsE::UnConst, CastFlagsE::Fallible}) &&
                                        !dstType.isPointerOrReference() &&
                                        !dstType.isInterface() && !dstType.isTypeInfo();
        if (directAssumedValue && !hasDynCastSafety)
        {
            if (hasNullExtractSafety)
                SWC_RESULT(SemaHelpers::requireRuntimeSafetyPanicDependency(sema, sema.node(nodeRef).codeRef()));

            return Result::Continue;
        }

        const auto& codeRef = sema.node(nodeRef).codeRef();
        SWC_RESULT(SemaHelpers::attachRuntimeAsFunctionToNode(sema, nodeRef, codeRef));

        if (hasDynCastSafety || hasNullExtractSafety)
            SWC_RESULT(SemaHelpers::requireRuntimeSafetyPanicDependency(sema, codeRef));

        return Result::Continue;
    }

    Result setupExplicitInterfaceToStructPointerCastRuntime(Sema& sema, AstNodeRef nodeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, CastFlags castFlags)
    {
        if (castFlags.has(CastFlagsE::BitCast))
            return Result::Continue;
        if (!castFlags.has(CastFlagsE::FromExplicitNode))
            return Result::Continue;
        if (!srcTypeRef.isValid() || !dstTypeRef.isValid())
            return Result::Continue;

        const TypeInfo& srcType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), srcTypeRef);
        if (!srcType.isInterface())
            return Result::Continue;

        const TypeInfo& dstType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstTypeRef);
        if (!dstType.isAnyPointer())
            return Result::Continue;

        const TypeRef dstPointeeTypeRef = dstType.payloadTypeRef();
        if (!dstPointeeTypeRef.isValid())
            return Result::Continue;

        const TypeInfo& dstPointee = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstPointeeTypeRef);
        if (!dstPointee.isStruct())
            return Result::Continue;

        return SemaHelpers::attachRuntimeAsFunctionToNode(sema, nodeRef, sema.node(nodeRef).codeRef());
    }

    AstNodeRef sourceArgRefForStructSpecCast(const Sema& sema, const SemaNodeView& view, const CastFlags castFlags)
    {
        AstNodeRef sourceRef = view.nodeRef();
        if (!castFlags.has(CastFlagsE::FromExplicitNode))
            return unwrapStructSpecCastSourceArgRef(sema, sourceRef);

        if (!view.node())
            return AstNodeRef::invalid();

        if (view.node()->is(AstNodeId::CastExpr))
            sourceRef = view.node()->cast<AstCastExpr>().nodeExprRef;
        else
            return AstNodeRef::invalid();

        return unwrapStructSpecCastSourceArgRef(sema, sourceRef);
    }

    struct StructOpCastData
    {
        SymbolFunction* calledFn       = nullptr;
        AstNodeRef      sourceArgRef   = AstNodeRef::invalid();
        bool            forceConstEval = false;
    };

    // References bind values directly. A non-null pointer receiver instead
    // takes the value's address as UFCS does; otherwise the call would mistake
    // the value's first bytes for its receiver pointer.
    bool structOpCastReceiverBindsValue(Sema& sema, const SymbolFunction& calledFn, AstNodeRef sourceArgRef, bool (TypeInfo::*receiverKind)() const noexcept)
    {
        if (sourceArgRef.isInvalid() || calledFn.parameters().empty())
            return false;

        const TypeRef receiverTypeRef = calledFn.parameters().front()->typeRef();
        if (!receiverTypeRef.isValid())
            return false;

        const TypeInfo& receiverType = sema.typeMgr().get(receiverTypeRef);
        if (!(receiverType.*receiverKind)())
            return false;

        const SemaNodeView sourceView = sema.viewStored(sourceArgRef, SemaNodeViewPartE::Type);
        if (!sourceView.typeRef().isValid())
            return true;

        return !SemaHelpers::aliasEnumType(sema, sourceView).isPointerOrReference();
    }

    Result buildStructOpCastResolvedArgs(Sema& sema, SmallVector<ResolvedCallArgument>& outResolvedArgs, AstNodeRef sourceArgRef, const SymbolFunction& calledFn)
    {
        ResolvedCallArgument resolvedArg;
        resolvedArg.argRef                   = sourceArgRef;
        resolvedArg.bindsReferenceToValue    = structOpCastReceiverBindsValue(sema, calledFn, sourceArgRef, &TypeInfo::isReference);
        resolvedArg.passUfcsAddressAsPointer = structOpCastReceiverBindsValue(sema, calledFn, sourceArgRef, &TypeInfo::isNonNullValuePointer);

        if (!calledFn.parameters().empty())
            SWC_RESULT(SemaHelpers::attachBorrowedAggregateArgumentRuntimeStorageIfNeeded(sema, calledFn, calledFn.parameters().front()->typeRef(), sourceArgRef));

        if (resolvedArg.passUfcsAddressAsPointer)
        {
            // The receiver's address escapes into the pointer parameter, so a
            // register-allocated scalar or enum source must land in memory first.
            const SemaNodeView sourceView = sema.viewNodeTypeSymbol(SemaHelpers::resolveTransparentExprSourceRef(sema, sourceArgRef));
            if (sourceView.sym() && sourceView.sym()->isVariable())
            {
                auto& symVar = sourceView.sym()->cast<SymbolVariable>();
                symVar.markAddressableIfLocalOrParameter();
            }
        }

        outResolvedArgs.push_back(resolvedArg);
        return Result::Continue;
    }

    Result prepareStructOpCast(Sema& sema, StructOpCastData& outData, const SemaNodeView& view, const CastRequest& castRequest, CastFlags castFlags)
    {
        outData.calledFn       = castRequest.selectedStructOpCast;
        outData.sourceArgRef   = sourceArgRefForStructSpecCast(sema, view, castFlags);
        outData.forceConstEval = castFlags.has(CastFlagsE::ForceConstEval);
        if (!outData.calledFn || outData.sourceArgRef.isInvalid())
            return Result::Continue;

        SWC_RESULT(sema.waitSemaCompleted(outData.calledFn, sema.node(outData.sourceArgRef).codeRef()));
        return Result::Continue;
    }

    Result tryConstantFoldStructOpCast(Sema& sema, AstNodeRef callRef, const StructOpCastData& castData, ConstantRef& outConstRef)
    {
        outConstRef = ConstantRef::invalid();
        if (!castData.calledFn || castData.sourceArgRef.isInvalid())
            return Result::Continue;

        SmallVector<ResolvedCallArgument> resolvedArgs;
        SWC_RESULT(buildStructOpCastResolvedArgs(sema, resolvedArgs, castData.sourceArgRef, *castData.calledFn));

        const bool forceConstEval = castData.forceConstEval || castData.calledFn->attributes().hasRtFlag(RtAttributeFlagsE::ConstExpr);
        SWC_RESULT(SemaJIT::tryRunConstCall(sema, *castData.calledFn, callRef, resolvedArgs.span(), forceConstEval));

        const SemaNodeView callView(sema, callRef, SemaNodeViewPartE::Constant);
        if (callView.cstRef().isValid() &&
            callView.cst()->typeRef() == castData.calledFn->returnTypeRef())
            outConstRef = callView.cstRef();

        return Result::Continue;
    }

    Result finalizeRuntimeStructOpCast(Sema& sema, AstNodeRef castNodeRef, const StructOpCastData& castData)
    {
        if (castNodeRef.isInvalid() || castData.sourceArgRef.isInvalid() || !castData.calledFn || sema.isGlobalScope())
            return Result::Continue;

        SmallVector<ResolvedCallArgument> resolvedArgs;
        SWC_RESULT(buildStructOpCastResolvedArgs(sema, resolvedArgs, castData.sourceArgRef, *castData.calledFn));

        sema.setResolvedCallArguments(castNodeRef, resolvedArgs);
        sema.setIsValue(castNodeRef);
        sema.unsetIsLValue(castNodeRef);

        auto& payload    = sema.ensureSemaPayload<CastSpecOpPayload>(castNodeRef);
        payload.kind     = CastSpecialOpPayloadKind::OpCast;
        payload.calledFn = castData.calledFn;

        SemaHelpers::addCurrentFunctionCallDependency(sema, castData.calledFn);
        return SemaHelpers::attachIndirectReturnRuntimeStorageIfNeeded(sema, castNodeRef, sema.node(castNodeRef), *castData.calledFn, "__cast_runtime_storage");
    }

    Result computeStructSetReceiverInit(Sema& sema, TypeRef dstTypeRef, const SymbolFunction& calledFn, ConstantRef& outInitCstRef)
    {
        outInitCstRef = ConstantRef::invalid();
        if (calledFn.hasFullInitialization())
            return Result::Continue;

        const TypeInfo& dstType = sema.typeMgr().get(dstTypeRef);
        SWC_RESULT(sema.waitSemaCompleted(&dstType, sema.curNodeRef()));

        if (SymbolStruct::typeRequiresExplicitInitialization(sema, dstTypeRef))
            return SemaError::raiseTypeArgumentError(sema, DiagnosticId::sema_err_type_requires_init, sema.curNode().codeRef(), dstTypeRef);

        SWC_RESULT(dstType.payloadSymStruct().resolveImplicitDefaultValueRef(sema, dstTypeRef, outInitCstRef));
        SWC_RESULT(SemaSpecOp::addDefaultInitCallDependencies(sema, dstTypeRef));

        return Result::Continue;
    }

    struct StructSetCastData
    {
        SymbolFunction* calledFn           = nullptr;
        ConstantRef     receiverInitCstRef = ConstantRef::invalid();
        AstNodeRef      sourceArgRef       = AstNodeRef::invalid();
    };

    CastFlags structSetParamCastFlags(const Sema& sema, AstNodeRef sourceArgRef)
    {
        UserDefinedLiteralSuffixInfo suffixInfo;
        if (!Cast::resolveUserDefinedLiteralSuffix(sema, sourceArgRef, suffixInfo))
            return CastFlagsE::Zero;

        CastFlags castFlags = CastFlagsE::Zero;
        castFlags.add(CastFlagsE::LiteralSuffixConsume);

        return castFlags;
    }

    AstNodeRef makeStructSetReceiverRef(Sema& sema, TypeRef dstTypeRef, AstNodeRef sourceArgRef, SymbolVariable* storageSym, ConstantRef initCstRef)
    {
        const TokenRef tokRef            = sourceArgRef.isValid() ? Cast::userDefinedLiteralValueTokRef(sema, sourceArgRef) : sema.curNode().tokRef();
        auto [receiverRef, receiverNode] = sema.ast().makeNode<AstNodeId::Identifier>(tokRef);
        if (storageSym)
            sema.setSymbol(receiverRef, storageSym);
        else if (initCstRef.isValid())
            sema.setConstant(receiverRef, initCstRef);
        else
            sema.setType(receiverRef, dstTypeRef);

        sema.setIsValue(*receiverNode);
        sema.setIsLValue(*receiverNode);

        return receiverRef;
    }

    Result buildStructSetResolvedArgs(Sema& sema, SmallVector<ResolvedCallArgument>& outResolvedArgs, const SymbolFunction& calledFn, TypeRef dstTypeRef, AstNodeRef sourceArgRef, SymbolVariable* storageSym, ConstantRef receiverInitCstRef)
    {
        const AstNodeRef receiverRef = makeStructSetReceiverRef(sema, dstTypeRef, sourceArgRef, storageSym, receiverInitCstRef);

        outResolvedArgs.push_back(
            {.argRef                   = receiverRef,
             .bindsReferenceToValue    = true,
             .passUfcsAddressAsPointer = structOpCastReceiverBindsValue(sema, calledFn, receiverRef, &TypeInfo::isNonNullValuePointer)});
        outResolvedArgs.push_back({.argRef = sourceArgRef});

        if (calledFn.parameters().size() > 1)
            SWC_RESULT(SemaHelpers::attachBorrowedAggregateArgumentRuntimeStorageIfNeeded(sema, calledFn, calledFn.parameters()[1]->typeRef(), sourceArgRef));

        return Result::Continue;
    }

    Result prepareStructSetCast(Sema& sema, StructSetCastData& outData, SemaNodeView& view, TypeRef dstTypeRef, CastKind castKind, CastFlags castFlags)
    {
        outData              = {};
        outData.sourceArgRef = sourceArgRefForStructSpecCast(sema, view, castFlags);
        if (outData.sourceArgRef.isInvalid())
            return Result::Continue;

        const SourceCodeRef codeRef = sema.node(outData.sourceArgRef).codeRef();
        TypeRef             paramTypeRef;
        SWC_RESULT(Cast::resolveStructSetCastCandidate(sema, codeRef, view.typeRef(), dstTypeRef, castKind, outData.calledFn, paramTypeRef, outData.sourceArgRef));
        if (!outData.calledFn)
            return Result::Continue;

        SWC_RESULT(sema.waitSemaCompleted(outData.calledFn, codeRef));

        if (paramTypeRef.isValid() && view.typeRef() != paramTypeRef)
        {
            SemaNodeView    sourceView(sema, outData.sourceArgRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            const CastFlags paramCastFlags = structSetParamCastFlags(sema, outData.sourceArgRef);
            SWC_RESULT(Cast::cast(sema, sourceView, paramTypeRef, CastKind::Parameter, paramCastFlags));
            outData.sourceArgRef = sourceView.nodeRef();
            if (!castFlags.has(CastFlagsE::FromExplicitNode))
                view = sourceView;
        }

        return computeStructSetReceiverInit(sema, dstTypeRef, *outData.calledFn, outData.receiverInitCstRef);
    }

    Result tryConstantFoldStructSetCast(Sema& sema, AstNodeRef callRef, const StructSetCastData& castData, TypeRef dstTypeRef, ConstantRef& outConstRef)
    {
        outConstRef = ConstantRef::invalid();
        if (castData.sourceArgRef.isInvalid())
            return Result::Continue;

        SmallVector<ResolvedCallArgument> resolvedArgs;
        SWC_ASSERT(castData.calledFn != nullptr);
        SWC_RESULT(buildStructSetResolvedArgs(sema, resolvedArgs, *castData.calledFn, dstTypeRef, castData.sourceArgRef, nullptr, castData.receiverInitCstRef));

        SWC_RESULT(SemaJIT::tryRunConstSetCall(sema, *castData.calledFn, callRef, resolvedArgs.span(), dstTypeRef, castData.receiverInitCstRef, true));

        const SemaNodeView callView(sema, callRef, SemaNodeViewPartE::Constant);
        if (callView.cstRef().isValid() &&
            callView.cst()->typeRef() == dstTypeRef)
            outConstRef = callView.cstRef();

        return Result::Continue;
    }

    Result finalizeRuntimeStructSetCast(Sema& sema, AstNodeRef castNodeRef, const StructSetCastData& castData, TypeRef dstTypeRef)
    {
        if (castNodeRef.isInvalid() || castData.sourceArgRef.isInvalid() || sema.isGlobalScope())
            return Result::Continue;

        auto& storageSym = SemaHelpers::getOrCreateRuntimeStorageSymbol(sema, castNodeRef, sema.node(castNodeRef), dstTypeRef, "__cast_runtime_storage");
        SWC_RESULT(SemaHelpers::ensureRuntimeStorageDeclaredAndCompleted(sema, storageSym, dstTypeRef));

        // opSet results transfer ownership through opPostMove like call results.
        // Copying instead would leave self-pointers targeting cast storage and
        // leak the value owned by that storage.
        SemaHelpers::ensureCodeGenLoweringPayload(sema, castNodeRef).ownsValue = true;

        SmallVector<ResolvedCallArgument> resolvedArgs;
        SWC_ASSERT(castData.calledFn != nullptr);
        SWC_RESULT(buildStructSetResolvedArgs(sema, resolvedArgs, *castData.calledFn, dstTypeRef, castData.sourceArgRef, &storageSym, ConstantRef::invalid()));

        sema.setResolvedCallArguments(castNodeRef, resolvedArgs);
        sema.setIsValue(castNodeRef);
        sema.unsetIsLValue(castNodeRef);

        auto& payload              = sema.ensureSemaPayload<CastSetPayload>(castNodeRef);
        payload.kind               = CastSpecialOpPayloadKind::Set;
        payload.calledFn           = castData.calledFn;
        payload.receiverInitCstRef = castData.receiverInitCstRef;
        SemaEscape::noteOwningSetConversion(sema, castNodeRef, dstTypeRef, *castData.calledFn);

        SWC_ASSERT(castData.calledFn != nullptr);
        SemaHelpers::addCurrentFunctionCallDependency(sema, castData.calledFn);

        return Result::Continue;
    }

    void setEnumUnderlyingCastNote(CastRequest& castRequest, TypeRef enumTypeRef, TypeRef underlyingTypeRef)
    {
        castRequest.failure.srcTypeRef = enumTypeRef;
        castRequest.failure.noteId     = DiagnosticId::sema_note_enum_underlying_cast;
        castRequest.failure.optTypeRef = underlyingTypeRef;
    }

    bool shouldRouteEnumViaUnderlying(const CastRequest& castRequest, TypeRef srcTypeRef, const TypeInfo& srcType, const TypeInfo& dstType)
    {
        if (!srcType.isEnum())
            return false;
        if (dstType.isStruct())
            return false;
        if (dstType.isEnum() && castRequest.kind != CastKind::Explicit)
            return false;
        if (dstType.isReference())
            return false;

        // An enum UFCS receiver binds the enum object, not its underlying scalar.
        if (dstType.isAnyPointer() && dstType.payloadTypeRef() == srcTypeRef)
            return false;
        if (dstType.isAny())
            return false;

        if (dstType.isBool() && isTruthyBoolCastKind(castRequest.kind))
            return false;

        return true;
    }

    TypeRef arrayFillLeafTypeRef(Sema& sema, TypeRef arrayTypeRef)
    {
        if (!arrayTypeRef.isValid())
            return TypeRef::invalid();

        TypeRef leafTypeRef = arrayTypeRef;
        while (leafTypeRef.isValid())
        {
            const TypeInfo& typeInfo = sema.typeMgr().get(leafTypeRef);
            if (!typeInfo.isArray())
                return leafTypeRef;

            leafTypeRef = typeInfo.payloadArrayElemTypeRef();
        }

        return TypeRef::invalid();
    }

    Result setupRuntimeArrayScalarFillIfNeeded(Sema& sema, AstNodeRef nodeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, ConstantRef srcConstRef, CastKind castKind, bool& outNeedsRuntimeStorage)
    {
        outNeedsRuntimeStorage = false;
        if (castKind != CastKind::Initialization)
            return Result::Continue;
        if (!srcTypeRef.isValid() || !dstTypeRef.isValid() || !srcConstRef.isValid())
            return Result::Continue;

        const TypeInfo& srcType = sema.typeMgr().get(srcTypeRef);
        const TypeInfo& dstType = sema.typeMgr().get(dstTypeRef);
        if (!dstType.isArray())
            return Result::Continue;
        if (srcType.isAggregate() || srcType.isArray())
            return Result::Continue;

        const TypeRef fillTypeRef = arrayFillLeafTypeRef(sema, dstTypeRef);
        if (!fillTypeRef.isValid())
            return Result::Continue;

        CastRequest fillRequest(castKind);
        fillRequest.errorNodeRef = nodeRef;
        fillRequest.setConstantFoldingSrc(srcConstRef);

        const Result fillResult = Cast::castAllowed(sema, fillRequest, srcTypeRef, fillTypeRef);
        if (fillResult == Result::Error)
            return Cast::emitCastFailure(sema, fillRequest.failure);

        SWC_RESULT(fillResult);

        ConstantRef fillCstRef = fillRequest.constantFoldingResult();
        if (fillCstRef.isInvalid())
            fillCstRef = srcConstRef;
        if (fillCstRef.isInvalid())
            return Result::Continue;

        auto& payload                   = SemaHelpers::ensureCodeGenLoweringPayload(sema, nodeRef);
        payload.runtimeArrayFillTypeRef = fillTypeRef;
        payload.runtimeArrayFillCstRef  = fillCstRef;
        outNeedsRuntimeStorage          = true;

        return Result::Continue;
    }

    template<auto FoldConstant>
    Result castExplicitBool(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
    {
        if (castRequest.kind != CastKind::Explicit)
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        if (castRequest.isConstantFolding())
        {
            if (!FoldConstant(sema, castRequest, dstTypeRef))
                return Result::Error;
        }

        return Result::Continue;
    }
}

bool Cast::isImplicitNullableAnyStringCast(const TypeInfo& srcType, const TypeInfo& dstType)
{
    return srcType.isAny() && srcType.isNullable() && dstType.isString() && dstType.isNullable();
}

Result Cast::castIdentity(const Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    SWC_UNUSED(sema);
    SWC_UNUSED(srcTypeRef);
    SWC_UNUSED(dstTypeRef);

    if (castRequest.isConstantFolding())
        foldConstantIdentity(castRequest);

    return Result::Continue;
}

Result Cast::castBit(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    SWC_ASSERT(castRequest.kind == CastKind::Explicit);

    TaskContext&       ctx     = sema.ctx();
    const TypeManager& typeMgr = ctx.typeMgr();
    const TypeInfo*    srcType = &typeMgr.get(srcTypeRef);
    const TypeInfo&    dstType = typeMgr.get(dstTypeRef);

    // Enum bit casts use the underlying representation.
    const bool    isEnum        = srcType->isEnum();
    const TypeRef orgSrcTypeRef = srcTypeRef;
    if (isEnum)
    {
        SWC_RESULT(waitEnumCompletion(sema, castRequest, *srcType));
        srcTypeRef = srcType->payloadSymEnum().underlyingTypeRef();
        srcType    = &typeMgr.get(srcTypeRef);
        if (castRequest.isConstantFolding())
        {
            const ConstantValue& cst = sema.cstMgr().get(castRequest.srcConstRef);
            castRequest.srcConstRef  = cst.getEnumValue();
        }
    }

    // A simd vector reinterprets bit for bit into another simd shape, or into
    // the fixed-size array carrying the same storage (and back).
    if (srcType->isSimd() || dstType.isSimd())
    {
        const bool srcFits = srcType->isSimd() || srcType->isArray();
        const bool dstFits = dstType.isSimd() || dstType.isArray();
        if (!srcFits || !dstFits || srcType->sizeOf(ctx) != dstType.sizeOf(ctx))
            return castRequest.fail(DiagnosticId::sema_err_bit_cast_invalid_type, orgSrcTypeRef, dstTypeRef);

        CastConstant::materializeArrayPayload(sema, castRequest, dstTypeRef);
        return Result::Continue;
    }

    const bool srcScalar = srcType->isScalarNumeric();
    const bool dstScalar = dstType.isScalarNumeric();
    if (!srcScalar || !dstScalar)
    {
        const Result res = castRequest.fail(DiagnosticId::sema_err_bit_cast_invalid_type, orgSrcTypeRef, dstTypeRef);
        if (isEnum)
            setEnumUnderlyingCastNote(castRequest, orgSrcTypeRef, srcTypeRef);

        return res;
    }

    const uint32_t sb          = srcType->payloadScalarNumericBits();
    const uint32_t db          = dstType.payloadScalarNumericBits();
    const bool     bothIntLike = srcType->isIntLike() && dstType.isIntLike();
    if (!(sb == db || !sb || bothIntLike))
    {
        const Result res = castRequest.fail(DiagnosticId::sema_err_bit_cast_size, orgSrcTypeRef, dstTypeRef);
        castRequest.failure.addArgument(Diagnostic::ARG_LEFT, sb);
        castRequest.failure.addArgument(Diagnostic::ARG_RIGHT, db);
        if (isEnum)
            setEnumUnderlyingCastNote(castRequest, orgSrcTypeRef, srcTypeRef);

        return res;
    }

    if (castRequest.isConstantFolding())
    {
        if (!foldConstantBitCast(sema, castRequest, dstTypeRef, dstType, *srcType))
            return Result::Error;
    }

    return Result::Continue;
}

Result Cast::castBoolToIntLike(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    return castExplicitBool<foldConstantBoolToIntLike>(sema, castRequest, srcTypeRef, dstTypeRef);
}

Result Cast::castBoolToFloat(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    return castExplicitBool<foldConstantBoolToFloat>(sema, castRequest, srcTypeRef, dstTypeRef);
}

Result Cast::castToBool(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    if (castRequest.kind != CastKind::Explicit && !isTruthyBoolCastKind(castRequest.kind))
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    const TypeManager& typeMgr = sema.typeMgr();
    const TypeInfo&    srcType = typeMgr.get(srcTypeRef);
    if (!srcType.isConvertibleToBool())
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    // Bool parameters, initializers, and assignments use value conversion;
    // reject unsupported sources before applying condition-specific rules.
    if (isImplicitValueBoolCastKind(castRequest.kind) && !srcType.isNumericIntLike() && !srcType.isFloat() && !srcType.isEnumFlags())
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    if (isBoolTestAlwaysTrue(sema, castRequest, srcTypeRef))
    {
        // late slots can start empty despite their non-null type. Recommend
        // comparison with null; making the declaration nullable changes its contract.
        const DiagnosticId diagId = SemaHelpers::isLateInitAccess(sema, castRequest.errorNodeRef) ? DiagnosticId::sema_err_bool_test_late_slot : boolTestAlwaysTrueDiagId(srcType);
        const Result       res    = castRequest.fail(diagId, srcTypeRef, dstTypeRef);
        castRequest.failure.addArgument(Diagnostic::ARG_A_TYPE_FAM, srcType.toArticleFamily(sema.ctx()));

        return res;
    }

    if (castRequest.isConstantFolding())
    {
        const ConstantValue* cv = &sema.cstMgr().get(castRequest.constantFoldingSrc());
        if (srcType.isEnumFlags())
        {
            castRequest.setConstantFoldingSrc(cv->getEnumValue());
            cv = &sema.cstMgr().get(castRequest.constantFoldingSrc());
        }

        if (isStrictBoolExprCastKind(castRequest.kind) && srcType.isAnyString() && !cv->isNull())
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        if (cv->isNull())
            castRequest.setConstantFoldingResult(sema.cstMgr().cstFalse());
        else if (srcType.isIntLike())
        {
            if (!foldConstantIntLikeToBool(sema, castRequest))
                return Result::Error;
        }
        else if (srcType.isEnumFlags())
        {
            if (!foldConstantIntLikeToBool(sema, castRequest))
                return Result::Error;
        }
        else if (srcType.isFloat())
        {
            if (!foldConstantFloatToBool(sema, castRequest))
                return Result::Error;
        }
        else if (srcType.isPointerLike())
        {
            if (castRequest.materializeConstantResult())
                SWC_RESULT(foldConstantPointerLikeToBool(sema, castRequest, srcTypeRef));
        }
        else
            SWC_UNREACHABLE();
    }

    return Result::Continue;
}

Result Cast::castIntLikeToIntLike(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeManager& typeMgr = sema.typeMgr();
    const TypeInfo&    srcType = typeMgr.get(srcTypeRef);
    const TypeInfo&    dstType = typeMgr.get(dstTypeRef);
    const uint32_t     srcBits = srcType.payloadIntLikeBits();
    const uint32_t     dstBits = dstType.payloadIntLikeBits();

    switch (castRequest.kind)
    {
        case CastKind::LiteralSuffix:
            if (srcType.isChar())
            {
                if (!(dstType.isIntUnsigned() || dstType.isRune()))
                    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            }
            else
            {
                if (!(srcType.isInt() && (dstType.isInt() || dstType.isRune())))
                    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            }
            break;

        case CastKind::Promotion:
        case CastKind::Implicit:
        case CastKind::Parameter:
        case CastKind::Initialization:
        case CastKind::Assignment:
            if (!castRequest.isConstantFolding() || castRequest.flags.has(CastFlagsE::FoldedTypedConst))
            {
                const bool srcUnsized = srcType.isIntUnsized();
                const bool dstUnsized = dstType.isIntUnsized();
                if (!srcUnsized && !dstUnsized && srcBits && dstBits && dstBits < srcBits)
                    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            }
            break;

        case CastKind::Explicit:
            break;

        default:
            SWC_UNREACHABLE();
    }

    if (castRequest.isConstantFolding())
    {
        if (!foldConstantIntLikeToIntLike(sema, castRequest, srcTypeRef, dstTypeRef))
            return Result::Error;
    }

    return Result::Continue;
}

Result Cast::castIntLikeToFloat(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeManager& typeMgr     = sema.typeMgr();
    const TypeInfo&    srcType     = typeMgr.get(srcTypeRef);
    const TypeInfo&    dstType     = typeMgr.get(dstTypeRef);
    const uint32_t     dstBits     = dstType.payloadFloatBits();
    const uint32_t     srcBits     = srcType.payloadIntLikeBits();
    const bool         srcIsInt    = srcType.isInt();
    const bool         coerceToF32 = srcIsInt && srcBits <= 32;
    const bool         coerceToF64 = srcIsInt;
    const bool         allowCoerce = (dstBits == 32) ? coerceToF32 : coerceToF64;

    switch (castRequest.kind)
    {
        case CastKind::LiteralSuffix:
            if (!srcType.isIntUnsized())
                return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            break;

        case CastKind::Promotion:
        case CastKind::Implicit:
        case CastKind::Parameter:
        case CastKind::Initialization:
        case CastKind::Assignment:
            if (!allowCoerce)
                return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            break;

        case CastKind::Explicit:
            break;

        default:
            SWC_UNREACHABLE();
    }

    if (castRequest.isConstantFolding())
    {
        if (!foldConstantIntLikeToFloat(sema, castRequest, srcTypeRef, dstTypeRef))
            return Result::Error;
    }

    return Result::Continue;
}

Result Cast::castFloatToIntLike(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    if (castRequest.kind != CastKind::Explicit)
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    if (castRequest.isConstantFolding())
    {
        if (!foldConstantFloatToIntLike(sema, castRequest, srcTypeRef, dstTypeRef))
            return Result::Error;
    }

    return Result::Continue;
}

Result Cast::castToIntLike(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeManager& typeMgr = sema.typeMgr();
    const TypeInfo&    srcType = typeMgr.get(srcTypeRef);

    if (srcType.isBool())
        return castBoolToIntLike(sema, castRequest, srcTypeRef, dstTypeRef);
    if (srcType.isIntLike())
        return castIntLikeToIntLike(sema, castRequest, srcTypeRef, dstTypeRef);
    if (srcType.isFloat())
        return castFloatToIntLike(sema, castRequest, srcTypeRef, dstTypeRef);

    // Reject address narrowing: it would silently discard high pointer bits.
    if (castRequest.kind == CastKind::Explicit && srcType.isAnyPointer())
    {
        if (typeMgr.get(dstTypeRef).sizeOf(sema.ctx()) < sizeof(void*))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast_pointer_narrowing, srcTypeRef, dstTypeRef);

        if (castRequest.isConstantFolding())
        {
            if (!foldConstantPointerToIntLike(sema, castRequest, dstTypeRef))
                return Result::Error;
        }

        return Result::Continue;
    }

    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
}

Result Cast::castFloatToFloat(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeManager& typeMgr = sema.typeMgr();
    const TypeInfo&    srcType = typeMgr.get(srcTypeRef);
    const TypeInfo&    dstType = typeMgr.get(dstTypeRef);

    const uint32_t sb        = srcType.payloadFloatBits();
    const uint32_t db        = dstType.payloadFloatBits();
    const bool     narrowing = db < sb;

    switch (castRequest.kind)
    {
        case CastKind::LiteralSuffix:
            break;

        case CastKind::Promotion:
            break;

        case CastKind::Implicit:
        case CastKind::Parameter:
        case CastKind::Initialization:
        case CastKind::Assignment:
            if (narrowing && castRequest.kind != CastKind::Parameter)
                return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
            break;

        case CastKind::Explicit:
            break;

        default:
            SWC_UNREACHABLE();
    }

    if (castRequest.isConstantFolding())
    {
        if (!foldConstantFloatToFloat(sema, castRequest, srcTypeRef, dstTypeRef))
            return Result::Error;
    }

    return Result::Continue;
}

Result Cast::castToFloat(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeManager& typeMgr = sema.typeMgr();
    const TypeInfo&    srcType = typeMgr.get(srcTypeRef);

    if (srcType.isBool())
        return castBoolToFloat(sema, castRequest, srcTypeRef, dstTypeRef);
    if (srcType.isFloat())
        return castFloatToFloat(sema, castRequest, srcTypeRef, dstTypeRef);
    if (srcType.isIntLike())
        return castIntLikeToFloat(sema, castRequest, srcTypeRef, dstTypeRef);

    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
}

Result Cast::castToEnum(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    if (castRequest.kind != CastKind::Explicit)
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    const TypeInfo& dstType = sema.typeMgr().get(dstTypeRef);
    SWC_RESULT(waitEnumCompletion(sema, castRequest, dstType));

    const TypeRef underlyingTypeRef = dstType.payloadSymEnum().underlyingTypeRef();

    CastRequest underlyingRequest(castRequest.kind);
    underlyingRequest.flags        = castRequest.flags;
    underlyingRequest.errorNodeRef = castRequest.errorNodeRef;
    underlyingRequest.errorCodeRef = castRequest.errorCodeRef;
    underlyingRequest.probing      = castRequest.probing;
    underlyingRequest.setConstantFoldingSrc(castRequest.constantFoldingSrc());

    const Result res = castAllowed(sema, underlyingRequest, srcTypeRef, underlyingTypeRef);
    if (res != Result::Continue)
    {
        castRequest.failure = underlyingRequest.failure;
        setEnumUnderlyingCastNote(castRequest, dstTypeRef, underlyingTypeRef);
        return res;
    }

    if (underlyingRequest.constantFoldingResult().isValid())
    {
        bool castIsAttributeArgument = false;
        for (size_t up = 0;; ++up)
        {
            const AstNodeRef parentRef = sema.visit().parentNodeRef(up);
            if (!parentRef.isValid())
                break;
            if (sema.node(parentRef).is(AstNodeId::Attribute))
            {
                castIsAttributeArgument = true;
                break;
            }
        }

        // Attribute validators need to report their own, more specific diagnostic
        // for invalid enum payloads such as a calling convention value.
        if (!castRequest.probing && !castIsAttributeArgument && !dstType.isEnumFlags() &&
            !dstType.payloadSymEnum().isIncomplete())
        {
            const ConstantValue&          castValue = sema.cstMgr().get(underlyingRequest.constantFoldingResult());
            SmallVector<const Symbol*, 4> enumMembers;
            dstType.payloadSymEnum().getAllSymbols(enumMembers);

            bool foundValue = false;
            for (const Symbol* member : enumMembers)
            {
                if (!member || member->kind() != SymbolKind::EnumValue)
                    continue;

                const auto*          enumMember = static_cast<const SymbolEnumValue*>(member);
                const ConstantValue& enumValue  = sema.cstMgr().get(enumMember->cstRef());
                if (!enumValue.isEnumValue())
                    continue;

                if (sema.cstMgr().get(enumValue.getEnumValue()) == castValue)
                {
                    foundValue = true;
                    break;
                }
            }

            if (!foundValue)
                return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
        }

        const ConstantValue enumCst = ConstantValue::makeEnumValue(sema.ctx(), underlyingRequest.constantFoldingResult(), dstTypeRef);
        castRequest.setConstantFoldingResult(sema.cstMgr().addConstant(sema.ctx(), enumCst));
    }
    else if (!dstType.isEnumFlags() && !dstType.payloadSymEnum().isIncomplete())
    {
        // Ordinary enums can only be constructed from a value whose member
        // identity was proven during semantic analysis. Runtime integers need
        // a future checked conversion API; accepting them here creates invalid
        // enum values even when runtime safety guards are disabled.
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
    }

    return Result::Continue;
}

Result Cast::castFromEnum(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeInfo& srcType = sema.typeMgr().get(srcTypeRef);
    const TypeInfo& dstType = sema.typeMgr().get(dstTypeRef);
    SWC_RESULT(waitEnumCompletion(sema, castRequest, srcType));
    SWC_RESULT(waitEnumCompletion(sema, castRequest, dstType));

    const SymbolEnum& enumSym = srcType.payloadSymEnum();
    if (castRequest.kind != CastKind::Explicit)
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    // Only enum flags (or enums already backed by bool) can be cast to bool.
    if (dstType.isBool() && !srcType.isEnumFlags() && enumSym.underlyingTypeRef() != dstTypeRef)
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    if (castRequest.isConstantFolding())
    {
        const ConstantValue& cst = sema.cstMgr().get(castRequest.srcConstRef);
        if (cst.isEnumValue())
            castRequest.srcConstRef = cst.getEnumValue();
    }

    const TypeRef dstUnderlyingTypeRef = dstType.isEnum() ? dstType.payloadSymEnum().underlyingTypeRef() : dstTypeRef;
    const auto    res                  = castAllowed(sema, castRequest, enumSym.underlyingTypeRef(), dstUnderlyingTypeRef);
    if (res != Result::Continue)
    {
        setEnumUnderlyingCastNote(castRequest, srcTypeRef, enumSym.underlyingTypeRef());
        return res;
    }

    return Result::Continue;
}

Result Cast::castFromNull(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeInfo& dstType = sema.typeMgr().get(dstTypeRef);
    if (dstType.isPointerLike() && !dstType.isNonNullable())
        return Result::Continue;

    // Writing null releases a late slot back to unset, allowing containers to
    // transfer storage. Later reads use the same guard as before the first fill.
    if (dstType.isPointerLike() && castRequest.flags.has(CastFlagsE::LateRelease))
        return Result::Continue;

    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
}

Result Cast::castFromIndirectValue(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeRef valueTypeRef = indirectValueCastTypeRef(sema, srcTypeRef, dstTypeRef);
    if (!valueTypeRef.isValid())
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    if (!castRequest.isConstantFolding())
        return Result::Continue;

    const ConstantRef valueCstRef = readIndirectValueConstant(sema, castRequest.constantFoldingSrc(), valueTypeRef);
    if (!valueCstRef.isValid())
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    castRequest.setConstantFoldingResult(valueCstRef);

    return Result::Continue;
}

Result Cast::castToReference(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeManager& typeMgr = sema.typeMgr();
    const TypeInfo&    srcType = typeMgr.get(srcTypeRef);
    const TypeInfo&    dstType = typeMgr.get(dstTypeRef);

    const auto      dstPointeeTypeRef = dstType.payloadTypeRef();
    const TypeInfo& dstPointeeType    = typeMgr.get(dstPointeeTypeRef);

    // Move references normally require #move. Call arguments can also copy a
    // copyable plain value into a temporary, sharing one callee for both styles.
    // Structs use the copy-to-move materializer; scalars use reference binding.
    // Raw pointers stay rejected because moving pointer versus pointee is ambiguous.
    if (dstType.isMoveReference() && !srcType.isMoveReference())
    {
        if (!castRequest.flags.has(CastFlagsE::AllowCopyToMoveRef))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        // The copy keeps the type of the value. An enum is a type of its own, so neither another
        // enum nor the integer that stores it can take its place, as for a by-value parameter.
        if (typeMgr.unwrapAlias(sema.ctx(), srcTypeRef) != typeMgr.unwrapAlias(sema.ctx(), dstPointeeTypeRef))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        const TypeInfo& srcCheckType = srcType.unwrapAliasEnumTypeOrSelf(sema.ctx());
        if (!srcCheckType.isStruct() && !srcCheckType.isScalarNumeric() && !srcCheckType.isBool() && !srcCheckType.isRune())
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        // A temporary nobody else owns is handed over as it is, so it needs no copy.
        if (!castRequest.flags.has(CastFlagsE::FreshTemporary) && !TypeGen::lifecycleFlagsOfTypeRef(sema.ctx(), srcCheckType.typeRef()).canCopy)
            return castRequest.fail(DiagnosticId::sema_err_move_arg_not_copyable, srcTypeRef, dstTypeRef);

        castRequest.usedCopyToMoveRef = true;

        if (castRequest.materializeConstantResult())
        {
            const ConstantValue& srcCst = sema.cstMgr().get(castRequest.constantFoldingSrc());
            if (!srcCst.isStruct())
                return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

            const uint64_t ptr = reinterpret_cast<uint64_t>(srcCst.getStruct().data());
            castRequest.setConstantFoldingResult(CastConstant::addValuePointerConstant(sema, dstPointeeTypeRef, dstType.flags(), ptr));
        }

        return Result::Continue;
    }

    if (srcType.isReference())
    {
        if (srcType.isConst() && !dstType.isConst() && !castRequest.flags.has(CastFlagsE::UnConst))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast_const, srcTypeRef, dstTypeRef);

        const auto      srcPointeeTypeRef = srcType.payloadTypeRef();
        const TypeInfo& srcPointeeType    = typeMgr.get(srcPointeeTypeRef);

        if (srcPointeeTypeRef == dstPointeeTypeRef)
            return Result::Continue;

        if (srcPointeeType.isStruct() && dstPointeeType.isInterface())
        {
            const auto& fromStruct = srcPointeeType.payloadSymStruct();
            const auto& toItf      = dstPointeeType.payloadSymInterface();
            if (fromStruct.implementsInterfaceOrUsingFields(sema, toItf))
                return Result::Continue;

            return castRequest.fail(DiagnosticId::sema_err_cannot_cast_to_interface, srcTypeRef, dstTypeRef);
        }

        bool hasCompatibleUsingPath = false;
        SWC_RESULT(resolveUsingStructCastPathWithoutPointerStep(sema, castRequest, srcPointeeTypeRef, dstPointeeTypeRef, hasCompatibleUsingPath));
        if (hasCompatibleUsingPath)
            return Result::Continue;
    }

    if (srcType.isAnyPointer())
    {
        // Nullable pointers cannot silently bind non-null move references.
        // UFCS is the exception: the method call dereferences its receiver and
        // may fault at runtime when null, without a separate guard here.
        if (srcType.isNullable() && !castRequest.flags.has(CastFlagsE::UfcsArgument))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        if (srcType.isConst() && !dstType.isConst() && !castRequest.flags.has(CastFlagsE::UnConst))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast_const, srcTypeRef, dstTypeRef);

        if (srcType.payloadTypeRef() == dstPointeeTypeRef)
            return Result::Continue;

        bool hasCompatibleUsingPath = false;
        SWC_RESULT(resolveUsingStructCastPathWithoutPointerStep(sema, castRequest, srcType.payloadTypeRef(), dstPointeeTypeRef, hasCompatibleUsingPath));
        if (hasCompatibleUsingPath)
            return Result::Continue;
    }

    if (srcType.isStruct() && dstType.isConst())
    {
        if (dstPointeeTypeRef == srcTypeRef)
        {
            if (castRequest.materializeConstantResult())
            {
                const ConstantValue& srcCst = sema.cstMgr().get(castRequest.constantFoldingSrc());
                SWC_ASSERT(srcCst.isStruct());

                const uint64_t ptr = reinterpret_cast<uint64_t>(srcCst.getStruct().data());
                castRequest.setConstantFoldingResult(CastConstant::addValuePointerConstant(sema, dstPointeeTypeRef, dstType.flags(), ptr));
            }

            return Result::Continue;
        }

        bool hasCompatibleUsingPath = false;
        SWC_RESULT(resolveUsingStructCastPathWithoutPointerStep(sema, castRequest, srcTypeRef, dstPointeeTypeRef, hasCompatibleUsingPath));
        if (hasCompatibleUsingPath)
            return Result::Continue;
    }

    // UFCS can bind a value's address; Cast::cast checks addressability later.
    if (castRequest.flags.has(CastFlagsE::UfcsArgument) && !srcType.isPointerOrReference())
    {
        bool receiverMatches = dstPointeeTypeRef == srcTypeRef;
        if (!receiverMatches && srcType.isStruct())
        {
            SWC_RESULT(resolveUsingStructCastPathWithoutPointerStep(sema, castRequest, srcTypeRef, dstPointeeTypeRef, receiverMatches));
        }

        if (!receiverMatches)
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

        const bool sourceIsConst = srcType.isConst() || castRequest.flags.has(CastFlagsE::ConstSource) || castRequest.isConstantFolding();
        if (sourceIsConst && !dstType.isConst() && !castRequest.flags.has(CastFlagsE::UnConst))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast_const, srcTypeRef, dstTypeRef);

        if (castRequest.materializeConstantResult())
        {
            const uint64_t valueSize = srcType.sizeOf(sema.ctx());
            uint64_t       ptr       = 0;
            if (valueSize)
            {
                std::vector valueBytes(valueSize, std::byte{0});
                SWC_RESULT(ConstantLower::lowerToBytes(sema, std::span{valueBytes.data(), valueBytes.size()}, castRequest.constantFoldingSrc(), srcType));

                const std::string_view rawValueData = sema.cstMgr().addPayloadBuffer(std::string_view{reinterpret_cast<const char*>(valueBytes.data()), valueBytes.size()});
                ptr                                 = reinterpret_cast<uint64_t>(rawValueData.data());
            }

            castRequest.setConstantFoldingResult(CastConstant::addValuePointerConstant(sema, dstPointeeTypeRef, dstType.flags(), ptr));
        }

        return Result::Continue;
    }

    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
}

Result Cast::castAllowed(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    castRequest.selectedStructOpCast = nullptr;

    UserDefinedLiteralSuffixInfo suffixInfo;
    const bool                   hasUserDefinedLiteralSuffix = dstTypeRef.isValid() && resolveUserDefinedLiteralSuffix(sema, castRequest.errorNodeRef, suffixInfo);
    if (hasUserDefinedLiteralSuffix && !castRequest.flags.has(CastFlagsE::LiteralSuffixConsume))
    {
        const TypeInfo& literalDstType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstTypeRef);
        if (!literalDstType.isStruct())
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
    }

    // A positional value in braces takes its field from the struct being initialized. A tuple,
    // a record or 'any' gives it none, so '(...)' stays the only tuple spelling.
    if (srcTypeRef.isValid() && dstTypeRef.isValid() && sema.typeMgr().get(srcTypeRef).isAggregateStruct())
    {
        const AstNodeRef repeatedRef = SemaHelpers::repeatedBraceField(sema, castRequest.errorNodeRef);
        if (repeatedRef.isValid() && !sema.typeMgr().get(SemaHelpers::unwrapBindingType(sema.ctx(), dstTypeRef)).isStruct())
        {
            castRequest.errorCodeRef = sema.node(repeatedRef).codeRef();
            const IdentifierRef name = sema.idMgr().addIdentifier(sema.ctx(), castRequest.errorCodeRef);
            return castRequest.fail(DiagnosticId::sema_err_record_duplicate_field, srcTypeRef, dstTypeRef, sema.idMgr().get(name).name);
        }

        const TypeInfo&  literalDstType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstTypeRef);
        const AstNodeRef positionalRef  = literalDstType.isAggregateStruct() || literalDstType.isAny() ? SemaHelpers::bracePositionalElement(sema, castRequest.errorNodeRef) : AstNodeRef::invalid();
        if (positionalRef.isValid())
        {
            castRequest.errorCodeRef = sema.node(positionalRef).codeRef();
            return castRequest.fail(DiagnosticId::sema_err_record_needs_field_name, srcTypeRef, dstTypeRef);
        }
    }

    if (srcTypeRef == dstTypeRef)
    {
        SWC_RESULT(validateNonNullableConstant(sema, castRequest, srcTypeRef, srcTypeRef, dstTypeRef, castRequest.constantFoldingSrc()));
        return castIdentity(sema, castRequest, srcTypeRef, dstTypeRef);
    }

    const TypeManager& typeMgr              = sema.typeMgr();
    const TypeInfo&    srcType              = typeMgr.get(srcTypeRef);
    const TypeInfo&    dstType              = typeMgr.get(dstTypeRef);
    const TypeRef      indirectValueTypeRef = indirectValueCastTypeRef(sema, srcTypeRef, dstTypeRef);

    const bool preservesNullableRepresentation = srcType.isNull() || isImplicitNullableQualificationCast(srcType, dstType);
    if (preservesNullableRepresentation)
        SWC_RESULT(validateNonNullableConstant(sema, castRequest, srcTypeRef, srcTypeRef, dstTypeRef, castRequest.constantFoldingSrc()));

    // A UFCS receiver is exempt from the nullable boundary: member accesses through a
    // still-nullable value are rejected upstream at the use site, so a nullable receiver
    // reaching this cast is either flow-narrowed or guarded by a '?.' chain link.
    const bool boxesTypedValueIntoAny = dstType.isAny() && !srcType.isAny();
    if (srcType.isNullable() && dstType.isNonNullable() && !boxesTypedValueIntoAny && !castRequest.flags.hasAny({CastFlagsE::UfcsArgument, CastFlagsE::NonNullChecked}))
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    if (isImplicitNullableQualificationCast(srcType, dstType))
        return castChangeNullableQualifier(sema, castRequest, dstTypeRef);

    if (isImplicitNullableAnyStringCast(srcType, dstType))
        return castFromAny(sema, castRequest, srcTypeRef, dstTypeRef);

    if (srcType.isAlias() || dstType.isAlias())
    {
        const TypeInfo& resolvedSrcType = srcType.unwrapAliasEnumTypeOrSelf(sema.ctx());
        const TypeInfo& resolvedDstType = dstType.unwrapAliasEnumTypeOrSelf(sema.ctx());

        const bool allowAliasBoolCast               = isTruthyBoolCastKind(castRequest.kind) && dstType.isBool();
        const bool allowAliasNullCast               = resolvedSrcType.isNull() && resolvedDstType.isPointerLike();
        const bool allowAliasAnyCast                = dstType.isAny();
        const bool allowAliasNullableCast           = isImplicitNullableQualificationCast(resolvedSrcType, resolvedDstType);
        const bool allowAliasUfcsReceiverCast       = castRequest.flags.has(CastFlagsE::UfcsArgument) && resolvedSrcType.isAnyPointer() && resolvedDstType.isReference();
        const bool allowAliasIndirectValueCast      = indirectValueTypeRef.isValid();
        const bool allowAliasUnderlyingToStrictCast = !srcType.isAlias() && dstType.isAlias() && resolvedSrcType.typeRef() == resolvedDstType.typeRef();
        if (castRequest.kind != CastKind::Explicit && !allowAliasBoolCast && !allowAliasNullCast && !allowAliasAnyCast && !allowAliasNullableCast && !allowAliasUfcsReceiverCast && !allowAliasIndirectValueCast && !allowAliasUnderlyingToStrictCast)
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
    }

    auto res = Result::Error;
    if (srcType.isAny() && dstType.isAny())
    {
        if (srcType.isConst() && !dstType.isConst() && !castRequest.flags.has(CastFlagsE::UnConst))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast_const, srcTypeRef, dstTypeRef);

        res = castIdentity(sema, castRequest, srcTypeRef, dstTypeRef);
    }
    else if (dstType.isAny())
    {
        if (srcType.isConst() && !dstType.isConst() && !castRequest.flags.has(CastFlagsE::UnConst))
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast_const, srcTypeRef, dstTypeRef);

        res = castToAny(sema, castRequest, srcTypeRef, dstTypeRef);
    }
    else if (indirectValueTypeRef.isValid())
        res = castFromIndirectValue(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (srcType.isAlias())
        res = castAllowed(sema, castRequest, srcType.payloadSymAlias().underlyingTypeRef(), dstTypeRef);
    else if (srcType.isAny() && dstType.isBool() && castRequest.kind == CastKind::BoolExpr)
        res = castToBool(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (srcType.isAny())
        res = castFromAny(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isAlias())
        res = castAllowed(sema, castRequest, srcTypeRef, dstType.payloadSymAlias().underlyingTypeRef());
    else if (srcType.isStructOrAggregateStruct() && dstType.isAggregateStruct())
        res = castRecordOrTupleToAggregate(sema, castRequest, srcTypeRef, dstTypeRef, srcType, dstType);
    else if (castRequest.flags.has(CastFlagsE::BitCast))
        res = castBit(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (shouldRouteEnumViaUnderlying(castRequest, srcTypeRef, srcType, dstType))
        res = castFromEnum(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (srcType.isNull())
        res = castFromNull(sema, castRequest, srcTypeRef, dstTypeRef);
    // A reference reads as its pointee for scalar conversions: dereference first,
    // then convert (the codegen numeric path already unwraps reference payloads).
    else if (srcType.isReference() && (dstType.isEnum() || dstType.isBool() || dstType.isScalarNumeric()))
        res = castAllowed(sema, castRequest, srcType.payloadTypeRef(), dstTypeRef);
    else if (dstType.isEnum())
        res = castToEnum(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isBool())
        res = castToBool(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isIntLike())
        res = castToIntLike(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isFloat())
        res = castToFloat(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (srcType.isTypeValue())
        res = castFromTypeValue(sema, castRequest, srcTypeRef, dstTypeRef);
    else if ((srcType.isAnyTypeInfo(sema.ctx()) || typeMgr.isRuntimeTypeInfoPointer(sema.ctx(), srcTypeRef)) &&
             (dstType.isAnyTypeInfo(sema.ctx()) || typeMgr.isRuntimeTypeInfoPointer(sema.ctx(), dstTypeRef)))
        res = castToFromTypeInfo(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isFunction())
        res = castToFunction(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isSimd())
        res = castToSimd(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (srcType.isSimd())
        res = castFromSimd(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isArray())
        res = castToArray(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isSlice())
        res = castToSlice(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isAnyPointer())
        res = castToPointer(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isReference())
        res = castToReference(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isInterface())
        res = castToInterface(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isAnyVariadic())
        res = castToVariadic(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isString())
        res = castToString(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isCString())
        res = castToCString(sema, castRequest, srcTypeRef, dstTypeRef);
    else if (dstType.isStruct())
        res = castToStruct(sema, castRequest, srcTypeRef, dstTypeRef);
    else
    {
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
    }

    // #move transfers storage, while opCast operates on a value. Falling back
    // to the pointee's operator would leave codegen with no receiver to pass.
    if (res != Result::Continue && srcType.isMoveReference())
        return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);

    if (res != Result::Continue)
    {
        SymbolFunction* calledFn = nullptr;

        const SourceCodeRef codeRef = castRequest.errorCodeRef.isValid()
                                          ? castRequest.errorCodeRef
                                      : castRequest.errorNodeRef.isValid()
                                          ? sema.node(castRequest.errorNodeRef).codeRef()
                                          : sema.node(sema.curNodeRef()).codeRef();

        SWC_RESULT(resolveStructOpCastCandidate(sema, codeRef, srcTypeRef, dstTypeRef, castRequest.kind, calledFn, castRequest.errorNodeRef));
        if (calledFn)
        {
            castRequest.selectedStructOpCast = calledFn;
            return Result::Continue;
        }
    }

    if (res == Result::Continue &&
        castRequest.isConstantFolding() &&
        castRequest.outConstRef.isValid())
    {
        const ConstantValue& source = sema.cstMgr().get(castRequest.outConstRef);
        if (source.typeRef() != dstTypeRef)
        {
            ConstantValue resCst = source;
            resCst.setTypeRef(dstTypeRef);
            castRequest.outConstRef = sema.cstMgr().addConstant(sema.ctx(), resCst);
        }

        SWC_RESULT(validateNonNullableConstant(sema, castRequest, dstTypeRef, srcTypeRef, dstTypeRef, castRequest.outConstRef));
    }

    return res;
}

TypeRef Cast::castAllowedBothWays(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    if (castAllowed(sema, castRequest, srcTypeRef, dstTypeRef) == Result::Continue)
        return dstTypeRef;
    if (castAllowed(sema, castRequest, dstTypeRef, srcTypeRef) == Result::Continue)
        return srcTypeRef;

    return TypeRef::invalid();
}

TypeRef Cast::castAllowedBothWays(Sema& sema, TypeRef srcTypeRef, TypeRef dstTypeRef, CastKind castKind)
{
    CastRequest castRequest(castKind);
    return castAllowedBothWays(sema, castRequest, srcTypeRef, dstTypeRef);
}

DiagnosticArguments Cast::callSiteErrorArguments(const TaskContext& ctx, const CastCallSite& callSite)
{
    // Omit absent declarations and unwritten argument positions so diagnostics
    // can use their fallback wording without empty names or synthetic indices.
    DiagnosticArguments arguments;
    if (callSite.initialized)
    {
        const std::string_view name = callSite.initialized->name(ctx);
        if (!name.empty() && !name.starts_with("__"))
            arguments.push_back(DiagnosticArgument{Diagnostic::ARG_INIT_SYM, Utf8{name}});

        return arguments;
    }

    if (callSite.returnValue)
    {
        // A closure or a lambda has a generated name the reader never wrote.
        if (callSite.function && !callSite.function->name(ctx).empty() && !callSite.function->name(ctx).starts_with("__"))
            arguments.push_back(DiagnosticArgument{Diagnostic::ARG_RETURN_FN, Utf8{callSite.function->name(ctx)}});

        return arguments;
    }

    if (!callSite.function || callSite.function->name(ctx).empty())
        return arguments;

    // Receivers have no argument index; name their method instead.
    if (!callSite.argNumber)
    {
        if (!callSite.function->name(ctx).starts_with("__"))
            arguments.push_back(DiagnosticArgument{Diagnostic::ARG_RECEIVER_FN, Utf8{callSite.function->name(ctx)}});

        return arguments;
    }

    arguments.push_back(DiagnosticArgument{Diagnostic::ARG_INDEX, callSite.argNumber});
    arguments.push_back(DiagnosticArgument{Diagnostic::ARG_SYM, Utf8{callSite.function->name(ctx)}});

    return arguments;
}

Result Cast::cast(Sema& sema, SemaNodeView& view, TypeRef dstTypeRef, CastKind castKind, CastFlags castFlags, const CastCallSite* callSite)
{
    CastFlags     effectiveFlags = castFlags;
    const TypeRef srcTypeRef     = view.typeRef();
    const auto    srcCstRef      = view.cstRef();

    if (effectiveFlags.hasAny({CastFlagsE::Try, CastFlagsE::Assume}))
    {
        bool assumedValueCast = false;
        if (effectiveFlags.has(CastFlagsE::Assume) && !effectiveFlags.hasAny({CastFlagsE::Try, CastFlagsE::BitCast, CastFlagsE::NoOverflow, CastFlagsE::UnConst}))
        {
            // A folded assumption may be cast again by its binding.
            // Keep that identity from reopening the operand as a dynamic type query.
            assumedValueCast           = srcTypeRef == dstTypeRef;
            const TypeInfo& sourceType = SemaHelpers::aliasEnumType(sema, view);
            if (sourceType.isAny())
            {
                const TypeInfo& targetType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), dstTypeRef);
                assumedValueCast |= !targetType.isValuePointer() && !targetType.isInterface() && !targetType.isTypeInfo();
            }
        }

        if (!assumedValueCast)
            return castDynamic(sema, view, dstTypeRef, effectiveFlags);
    }

    if (view.cstRef().isValid() && sema.isFoldedTypedConst(view.nodeRef()))
        effectiveFlags.add(CastFlagsE::FoldedTypedConst);

    const SemaNodeView sourceBindingView(sema, view.nodeRef(), SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
    if (isConstSourceBinding(sema, sourceBindingView, view.cstRef()))
        effectiveFlags.add(CastFlagsE::ConstSource);

    CastRequest castRequest(castKind);
    castRequest.flags        = effectiveFlags;
    castRequest.errorNodeRef = view.nodeRef();
    castRequest.setConstantFoldingSrc(view.cstRef());
    if (callSite)
        castRequest.signalOwnerTypeRef = callSite->signalOwnerTypeRef;

    if (srcTypeRef == dstTypeRef && effectiveFlags == CastFlagsE::Zero)
    {
        // Only an identity cast asks whether the source carries a literal suffix.
        UserDefinedLiteralSuffixInfo suffixInfo;
        if (!resolveUserDefinedLiteralSuffix(sema, view.nodeRef(), suffixInfo))
        {
            const Result validationResult = validateNonNullableConstant(sema, castRequest, srcTypeRef, srcTypeRef, dstTypeRef, view.cstRef());
            if (validationResult != Result::Continue)
                return emitCastFailure(sema, castRequest.failure);

            return Result::Continue;
        }
    }

    // A bare literal has no runtime type to fall back on, so its range error always stands.
    const bool typedConstant = effectiveFlags.has(CastFlagsE::FromExplicitNode) || !sema.typeMgr().get(srcTypeRef).isIntUnsized();

    Result result = castAllowed(sema, castRequest, view.typeRef(), dstTypeRef);
    if (result == Result::Error && srcCstRef.isValid() && typedConstant &&
        (castRequest.failure.diagId == DiagnosticId::sema_err_literal_overflow || castRequest.failure.diagId == DiagnosticId::sema_err_signed_unsigned))
    {
        const auto* inlinePayload = sema.frame().currentInlinePayload();
        if (inlinePayload && inlinePayload->narrowFactsBodyStartRef.isValid())
        {
            // Inlining substitutes arguments into typed runtime conversions and can
            // expose an out-of-range constant in a branch that never runs; retain the
            // runtime cast and its safety guard instead of rejecting the inline expansion.
            castRequest.setConstantFoldingSrc(ConstantRef::invalid());
            castRequest.failure = {};

            // An explicit cast holds the folded constant itself. An implicit one wraps its
            // source, which keeps the constant and materializes it as the runtime operand.
            if (effectiveFlags.has(CastFlagsE::FromExplicitNode))
            {
                sema.clearConstant(view.nodeRef());
                sema.setType(view.nodeRef(), srcTypeRef);
                view.recompute(sema);
            }
            else
                sema.setFoldedTypedConst(view.nodeRef());

            result = castAllowed(sema, castRequest, srcTypeRef, dstTypeRef);
        }
    }

    if (result == Result::Pause)
        return result;

    if (result == Result::Continue)
    {
        bool hasTargetType = false;
        SWC_RESULT(castRuntimeRecordLiteralFields(sema, hasTargetType, view, dstTypeRef, castKind, effectiveFlags));
        if (hasTargetType)
            return Result::Continue;

        StructOpCastData structOpCastData;
        SWC_RESULT(prepareStructOpCast(sema, structOpCastData, view, castRequest, effectiveFlags));

        StructSetCastData structSetData;
        if (!structOpCastData.calledFn)
            SWC_RESULT(prepareStructSetCast(sema, structSetData, view, dstTypeRef, castKind, effectiveFlags));

        if (structOpCastData.calledFn && castRequest.constantFoldingResult() == srcCstRef)
            castRequest.setConstantFoldingResult(ConstantRef::invalid());
        if (structOpCastData.calledFn && castRequest.constantFoldingResult().isInvalid())
        {
            ConstantRef structOpCastConstRef = ConstantRef::invalid();
            SWC_RESULT(tryConstantFoldStructOpCast(sema, view.nodeRef(), structOpCastData, structOpCastConstRef));
            if (structOpCastConstRef.isValid())
            {
                if (structOpCastData.calledFn->returnTypeRef() != dstTypeRef)
                {
                    ConstantValue opCastCst = sema.cstMgr().get(structOpCastConstRef);
                    opCastCst.setTypeRef(dstTypeRef);
                    structOpCastConstRef = sema.cstMgr().addConstant(sema.ctx(), opCastCst);
                }

                castRequest.setConstantFoldingResult(structOpCastConstRef);
            }
        }

        if (structSetData.calledFn && srcCstRef.isValid())
            castRequest.setConstantFoldingResult(ConstantRef::invalid());

        if (structSetData.calledFn && castRequest.constantFoldingResult().isInvalid())
        {
            ConstantRef structSetConstRef = ConstantRef::invalid();
            SWC_RESULT(tryConstantFoldStructSetCast(sema, view.nodeRef(), structSetData, dstTypeRef, structSetConstRef));
            if (structSetConstRef.isValid())
                castRequest.setConstantFoldingResult(structSetConstRef);
        }

        const Result validationResult = validateNonNullableConstant(sema, castRequest, dstTypeRef, srcTypeRef, dstTypeRef, castRequest.constantFoldingResult());
        if (validationResult != Result::Continue)
            return emitCastFailure(sema, castRequest.failure);

        if (castRequest.constantFoldingResult().isInvalid())
        {
            if (effectiveFlags.has(CastFlagsE::ForceConstEval))
                return Result::Continue;

            // The interface table needs the selected methods. Record them before the caller
            // completes sema so optional JIT metadata cannot pull in a cast with unfinished methods.
            SymbolFunction* owner = sema.currentFunction();
            if (const SymbolImpl* impl = castRequest.selectedInterfaceImpl; owner && impl)
            {
                for (const SymbolFunction* method : impl->symInterface()->functions())
                {
                    if (const SymbolFunction* target = impl->resolveInterfaceMethodTarget(sema.ctx(), *method))
                        owner->addLoweringDependency(target, false);
                }
            }

            AstNodeRef runtimeCastNodeRef = view.nodeRef();

            // Nullable widening keeps the same representation. An extra cast
            // would create a redundant node identity that confuses inlining,
            // escape analysis, and code generation without changing runtime data.
            bool nullableIdentityWiden = false;
            if (srcTypeRef != dstTypeRef && dstTypeRef.isValid())
            {
                const TypeInfo& dstType = sema.typeMgr().get(dstTypeRef);
                if (dstType.isNullable())
                {
                    TypeInfo nonNullType = dstType;
                    nonNullType.removeFlag(TypeInfoFlagsE::Nullable);
                    nullableIdentityWiden = sema.typeMgr().addType(nonNullType) == srcTypeRef;
                }
            }

            // A conversion can carry flags like `UfcsArgument` even when the
            // source is already of the requested type. Re-wrapping the same node
            // in that case causes reentrant cast growth on revisits.
            if (srcTypeRef == dstTypeRef || nullableIdentityWiden)
            {
                if (castFlags.has(CastFlagsE::FromExplicitNode))
                    sema.setType(view.nodeRef(), dstTypeRef);
            }
            else if (castFlags.has(CastFlagsE::FromExplicitNode))
                sema.setType(view.nodeRef(), dstTypeRef);
            else
            {
                // castAllowed may drop aggregate constants after field conversions.
                // Re-read the payload so runtime storage is created even when the
                // source originally looked constant.
                const ConstantRef constRef   = sema.viewStored(view.nodeRef(), SemaNodeViewPartE::Constant).cstRef();
                const AstNodeRef  srcNodeRef = view.nodeRef();
                SWC_RESULT(Cast::retargetLiteralRuntimeStorageIfNeeded(sema, srcNodeRef, srcTypeRef, dstTypeRef, srcCstRef.isValid() || constRef.isValid()));
                view.nodeRef() = createCast(sema, dstTypeRef, srcNodeRef);
                SWC_RESULT(attachCastRuntimeStorageIfNeeded(sema, view.nodeRef(), srcTypeRef, dstTypeRef, constRef));
                runtimeCastNodeRef = view.nodeRef();
            }

            SWC_RESULT(setupCastOverflowRuntimeSafety(sema, runtimeCastNodeRef, srcTypeRef, dstTypeRef, effectiveFlags));
            SWC_RESULT(setupCastFromAnyRuntime(sema, runtimeCastNodeRef, srcTypeRef, dstTypeRef, effectiveFlags));
            SWC_RESULT(setupExplicitInterfaceToStructPointerCastRuntime(sema, runtimeCastNodeRef, srcTypeRef, dstTypeRef, effectiveFlags));

            if (structOpCastData.calledFn)
                SWC_RESULT(finalizeRuntimeStructOpCast(sema, runtimeCastNodeRef, structOpCastData));
            else if (structSetData.calledFn)
                SWC_RESULT(finalizeRuntimeStructSetCast(sema, runtimeCastNodeRef, structSetData, dstTypeRef));
        }
        else
        {
            sema.setType(view.nodeRef(), dstTypeRef);
            sema.setConstant(view.nodeRef(), castRequest.constantFoldingResult());

            bool needsRuntimeStorage = false;
            SWC_RESULT(setupRuntimeArrayScalarFillIfNeeded(sema, view.nodeRef(), srcTypeRef, dstTypeRef, srcCstRef, castKind, needsRuntimeStorage));
            if (needsRuntimeStorage)
                SWC_RESULT(attachCastRuntimeStorageIfNeeded(sema, view.nodeRef(), srcTypeRef, dstTypeRef, srcCstRef));
            else
            {
                // Inline clones can retain runtime buffers from the callee after
                // constant folding removes their need. Drop the stale buffer: its
                // old size can exceed the constant payload and make codegen assert.
                if (auto* payload = sema.loweringPayload<CodeGenLoweringPayload>(view.nodeRef()))
                    payload->runtimeStorageSym = nullptr;
            }
        }

        view.recompute(sema);

        return Result::Continue;
    }

    if (castKind != CastKind::Explicit)
    {
        CastRequest explicitCtx(CastKind::Explicit);
        explicitCtx.errorNodeRef = view.nodeRef();
        explicitCtx.setConstantFoldingSrc(view.cstRef());
        if (castAllowed(sema, explicitCtx, view.typeRef(), dstTypeRef) == Result::Continue)
            castRequest.failure.noteId = DiagnosticId::sema_note_cast_explicit;
    }

    // Contextual typing also casts individual aggregate elements. Their destination is not
    // the function's return type, so keep the element conversion's own wording in that case.
    const bool matchesReturnType = !callSite || !callSite->returnValue || !callSite->function || castRequest.failure.dstTypeRef == callSite->function->returnTypeRef();
    if (callSite && matchesReturnType)
        castRequest.failure.mergeArguments(callSiteErrorArguments(sema.ctx(), *callSite));

    return emitCastFailure(sema, castRequest.failure);
}

Result Cast::castIfNeeded(Sema& sema, SemaNodeView& view, TypeRef dstTypeRef, CastKind castKind, CastFlags castFlags, const CastCallSite* callSite)
{
    return cast(sema, view, dstTypeRef, castKind, castFlags, callSite);
}

Result Cast::castPromote(Sema& sema, SemaNodeView& nodeLeftView, SemaNodeView& nodeRightView, CastKind castKind, AstNodeRef leftSourceRef, AstNodeRef rightSourceRef)
{
    if (!nodeLeftView.type() || !nodeRightView.type())
        return Result::Continue;

    if (!nodeLeftView.type()->isScalarNumeric() || !nodeRightView.type()->isScalarNumeric())
        return Result::Continue;

    SWC_RESULT(adaptIntegerConstantToPeer(sema, nodeLeftView, nodeRightView, castKind, leftSourceRef));
    SWC_RESULT(adaptIntegerConstantToPeer(sema, nodeRightView, nodeLeftView, castKind, rightSourceRef));

    const TypeRef   leftTypeRef  = SemaHelpers::unwrapAliasRefType(sema.ctx(), nodeLeftView.typeRef());
    const TypeRef   rightTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), nodeRightView.typeRef());
    const TypeInfo& leftType     = sema.typeMgr().get(leftTypeRef);
    const TypeInfo& rightType    = sema.typeMgr().get(rightTypeRef);
    if (leftType.isInt() && rightType.isInt() && leftType.payloadIntBits() && rightType.payloadIntBits() &&
        !sema.typeMgr().hasCommonIntegerType(leftTypeRef, rightTypeRef))
        return SemaError::raiseBinaryOperandType(sema, sema.curNodeRef(), nodeRightView.nodeRef(), nodeLeftView.typeRef(), nodeRightView.typeRef());

    const TypeRef promotedTypeRef = sema.typeMgr().promote(nodeLeftView.typeRef(), nodeRightView.typeRef(), false);
    SWC_RESULT(castIfNeeded(sema, nodeLeftView, promotedTypeRef, castKind));
    SWC_RESULT(castIfNeeded(sema, nodeRightView, promotedTypeRef, castKind));

    return Result::Continue;
}

SWC_END_NAMESPACE();

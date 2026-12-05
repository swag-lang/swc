#include "pch.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Cast/CastAggregateArgs.h"
#include "Compiler/Sema/Cast/CastElementHelpers.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantLower.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Helpers/SemaAccess.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/CompilerInstance.h"
#include "Support/Core/ByteArray.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    enum class OpCastRank : uint8_t
    {
        Bad,
        ConstReceiver,
        MutableReceiver,
    };

    AstNodeRef unwrapLiteralSuffixCarrier(const Sema& sema, AstNodeRef nodeRef)
    {
        while (nodeRef.isValid() && sema.ast().hasNode(nodeRef))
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

            if (node.is(AstNodeId::ParenExpr))
            {
                nodeRef = node.cast<AstParenExpr>().nodeExprRef;
                continue;
            }

            if (node.is(AstNodeId::CastExpr))
            {
                nodeRef = node.cast<AstCastExpr>().nodeExprRef;
                continue;
            }

            return nodeRef;
        }

        return AstNodeRef::invalid();
    }

    AstNodeRef aggregateFieldValueNodeRef(const Sema& sema, AstNodeRef nodeRef)
    {
        while (nodeRef.isValid() && sema.ast().hasNode(nodeRef))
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

    // Named arguments inherit their value before field conversion. A later
    // runtime cast can leave a stale constant on the wrapper, causing codegen
    // to skip the converted child. Refresh from the substituted value.
    void refreshNamedArgumentPayload(Sema& sema, AstNodeRef fieldNodeRef)
    {
        if (fieldNodeRef.isInvalid() || !sema.ast().hasNode(fieldNodeRef))
            return;

        AstNode& fieldNode = sema.node(fieldNodeRef);
        if (fieldNode.isNot(AstNodeId::NamedArgument))
            return;

        const AstNodeRef resolvedArgRef = sema.resolvedNodeRef(fieldNode.cast<AstNamedArgument>().nodeArgRef);
        sema.inheritPayload(fieldNode, resolvedArgRef);
        sema.copyResolvedCallArguments(fieldNodeRef, resolvedArgRef);
    }

    const Token* safeToken(const Sema& sema, const SourceCodeRef& codeRef, const SourceView** outSrcView = nullptr)
    {
        SourceCodeRange codeRange;
        if (!sema.compiler().tryTokenCodeRange(sema.ctx(), codeRange, codeRef))
            return nullptr;

        if (outSrcView)
            *outSrcView = codeRange.srcView;

        return &codeRange.srcView->token(codeRef.tokRef);
    }

    const AstSuffixLiteral* customLiteralSuffixNode(const Sema& sema, AstNodeRef nodeRef, AstNodeRef& outExprRef)
    {
        outExprRef = AstNodeRef::invalid();
        nodeRef    = unwrapLiteralSuffixCarrier(sema, nodeRef);
        if (nodeRef.isInvalid() || !sema.ast().hasNode(nodeRef))
            return nullptr;

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::SuffixLiteral))
        {
            const auto& suffixLiteral = node.cast<AstSuffixLiteral>();
            if (suffixLiteral.nodeSuffixRef.isValid() && sema.ast().hasNode(suffixLiteral.nodeSuffixRef) && sema.node(suffixLiteral.nodeSuffixRef).is(AstNodeId::Identifier))
            {
                outExprRef = nodeRef;
                return &suffixLiteral;
            }

            return nullptr;
        }

        if (!node.is(AstNodeId::UnaryExpr))
            return nullptr;

        const SourceCodeRef codeRef = node.codeRef();
        if (!codeRef.isValid() || !sema.ast().hasSourceView() || sema.ast().srcView().ref() != codeRef.srcViewRef)
            return nullptr;

        const Token* tok = safeToken(sema, codeRef);
        if (!tok || !tok->isAny({TokenId::SymPlus, TokenId::SymMinus}))
            return nullptr;

        const AstNodeRef operandRef = unwrapLiteralSuffixCarrier(sema, node.cast<AstUnaryExpr>().nodeExprRef);
        if (operandRef.isInvalid())
            return nullptr;
        if (!sema.ast().hasNode(operandRef))
            return nullptr;
        if (sema.node(operandRef).isNot(AstNodeId::SuffixLiteral))
            return nullptr;

        const auto& suffixLiteral = sema.node(operandRef).cast<AstSuffixLiteral>();
        if (suffixLiteral.nodeSuffixRef.isInvalid() || !sema.ast().hasNode(suffixLiteral.nodeSuffixRef) || sema.node(suffixLiteral.nodeSuffixRef).isNot(AstNodeId::Identifier))
            return nullptr;

        outExprRef = nodeRef;
        return &suffixLiteral;
    }

    Result failStructFieldCount(const CastAggregateArgs& args, size_t srcCount, size_t dstCount)
    {
        const Result res = args.castRequest->fail(DiagnosticId::sema_err_struct_cast_field_count, args.srcTypeRef, args.dstTypeRef);
        if (args.srcType->isAggregateStruct())
            args.castRequest->failure.addArgument(Diagnostic::ARG_WHAT, "struct literal");
        args.castRequest->failure.addArgument(Diagnostic::ARG_COUNT, static_cast<uint32_t>(srcCount));
        args.castRequest->failure.addArgument(Diagnostic::ARG_VALUE, static_cast<uint32_t>(dstCount));

        return res;
    }

    Result failStructFieldType(const CastAggregateArgs& ctx, TypeRef srcFieldTypeRef, const SymbolVariable& dstField)
    {
        const Result res                    = ctx.castRequest->fail(DiagnosticId::sema_err_struct_cast_field_type, ctx.srcTypeRef, ctx.dstTypeRef, dstField.name(ctx.sema->ctx()));
        ctx.castRequest->failure.optTypeRef = srcFieldTypeRef;
        ctx.castRequest->failure.addArgument(Diagnostic::ARG_FIELD_TYPE, dstField.typeRef());

        return res;
    }

    Result failStructMissingFieldNoDefault(const CastAggregateArgs& args, const SymbolVariable& field)
    {
        const std::string_view fieldName = field.name(args.sema->ctx());
        const Result           res       = args.castRequest->fail(DiagnosticId::sema_err_struct_cast_missing_field_no_default, args.srcTypeRef, args.dstTypeRef, fieldName);
        if (args.srcType->isAggregateStruct())
            args.castRequest->failure.addArgument(Diagnostic::ARG_WHAT, "struct literal");

        args.castRequest->failure.noteId      = DiagnosticId::sema_note_required_struct_field_declared_here;
        args.castRequest->failure.noteCodeRef = field.codeRef();
        args.castRequest->failure.addArgument(Diagnostic::ARG_VALUE, fieldName);

        return res;
    }

    void setStructFieldFailureNote(CastRequest& castRequest, DiagnosticId noteId, AstNodeRef noteNodeRef, std::string_view fieldName)
    {
        castRequest.failure.noteId      = noteId;
        castRequest.failure.noteNodeRef = noteNodeRef;
        castRequest.failure.addArgument(Diagnostic::ARG_VALUE, fieldName);
    }

    AstNodeRef aggregateFieldNodeRef(const CastAggregateArgs& args, size_t fieldIndex, size_t expectedCount)
    {
        const AstNodeRef literalRef = unwrapLiteralSuffixCarrier(*args.sema, args.castRequest->errorNodeRef);
        if (literalRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNode& node         = args.sema->node(literalRef);
        SpanRef        fieldSpanRef = SpanRef::invalid();
        if (node.is(AstNodeId::StructLiteral))
            fieldSpanRef = node.cast<AstStructLiteral>().spanChildrenRef;
        else if (node.is(AstNodeId::StructInitializerList))
            fieldSpanRef = node.cast<AstStructInitializerList>().spanArgsRef;
        else
            return AstNodeRef::invalid();

        if (fieldSpanRef.isInvalid())
            return AstNodeRef::invalid();

        if (args.sema->ast().spanSize(fieldSpanRef) != expectedCount)
            return AstNodeRef::invalid();

        return args.sema->ast().nthNode(fieldSpanRef, fieldIndex);
    }

    SourceCodeRef aggregateFieldRef(const CastAggregateArgs& args, size_t fieldIndex, size_t expectedCount)
    {
        const AstNodeRef nodeRef = aggregateFieldNodeRef(args, fieldIndex, expectedCount);
        if (nodeRef.isInvalid())
            return SourceCodeRef::invalid();

        return args.sema->node(nodeRef).codeRef();
    }

    Result failStructField(const CastAggregateArgs& args, size_t fieldIndex, size_t expectedCount, DiagnosticId id, std::string_view value = "")
    {
        const SourceCodeRef previous = args.castRequest->errorCodeRef;
        const SourceCodeRef fieldRef = aggregateFieldRef(args, fieldIndex, expectedCount);
        if (fieldRef.isValid())
            args.castRequest->errorCodeRef = fieldRef;

        const Result res = args.castRequest->fail(id, args.srcTypeRef, args.dstTypeRef, value);
        if (id == DiagnosticId::sema_err_unnamed_parameter && args.srcType->isAggregateStruct())
            args.castRequest->failure.addArgument(Diagnostic::ARG_WHAT, "struct literal");
        if (id == DiagnosticId::sema_err_missing_struct_member)
        {
            const Utf8 availableFields = SemaError::formatStructFieldList(args.sema->ctx(), args.dstType->payloadSymStruct());
            if (!availableFields.empty())
            {
                args.castRequest->failure.noteId = DiagnosticId::sema_note_available_struct_fields;
                args.castRequest->failure.addArgument(Diagnostic::ARG_VALUES, availableFields);
            }
        }

        args.castRequest->errorCodeRef = previous;
        return res;
    }

    Result failStructFieldCountAt(const CastAggregateArgs& args, size_t fieldIndex, size_t expectedCount, size_t srcCount, size_t dstCount)
    {
        const SourceCodeRef previous = args.castRequest->errorCodeRef;
        const SourceCodeRef fieldRef = aggregateFieldRef(args, fieldIndex, expectedCount);
        if (fieldRef.isValid())
            args.castRequest->errorCodeRef = fieldRef;

        const Result res               = failStructFieldCount(args, srcCount, dstCount);
        args.castRequest->errorCodeRef = previous;
        return res;
    }

    CastRequest makeFieldCastRequest(const CastAggregateArgs& args, AstNodeRef fieldNodeRef, const SourceCodeRef& fieldRef)
    {
        // Target the wrapped value so nested literal casts can retarget child
        // storage and report failures at the innermost field expression.
        const AstNodeRef valueNodeRef = aggregateFieldValueNodeRef(*args.sema, fieldNodeRef);
        const bool       ownValue     = valueNodeRef.isValid() && fieldNodeRef != args.castRequest->errorNodeRef;

        CastRequest elemCtx(args.castRequest->kind);
        elemCtx.flags        = args.castRequest->flags;
        elemCtx.errorNodeRef = valueNodeRef.isValid() ? valueNodeRef : args.castRequest->errorNodeRef;
        if (!ownValue)
            elemCtx.errorCodeRef = fieldRef.isValid() ? fieldRef : args.castRequest->errorCodeRef;
        elemCtx.probing = args.castRequest->probing;

        return elemCtx;
    }

    Result checkElemCast(const CastAggregateArgs& args, TypeRef srcElemType, TypeRef dstElemType, AstNodeRef fieldNodeRef, const SourceCodeRef& fieldRef)
    {
        CastRequest  elemCtx = makeFieldCastRequest(args, fieldNodeRef, fieldRef);
        const Result res     = CastElementHelpers::allowed(*args.sema, *args.castRequest, elemCtx, srcElemType, dstElemType);
        if (res != Result::Continue)
            return res;

        const AstNodeRef valueNodeRef = aggregateFieldValueNodeRef(*args.sema, fieldNodeRef);
        if (valueNodeRef.isInvalid())
            return Result::Continue;
        if (args.castRequest->probing || srcElemType == dstElemType)
            return Result::Continue;

        // A scalar-to-single-field-struct cast shares its source node with the outer
        // conversion. Only actual literal fields have independent nodes to rewrite.
        if (!args.srcType->isAggregateStruct())
        {
            SymbolFunction*     setFn       = nullptr;
            TypeRef             setParamRef = TypeRef::invalid();
            const SourceCodeRef codeRef     = fieldRef.isValid() ? fieldRef : args.castRequest->errorCodeRef;
            SWC_RESULT(Cast::resolveStructSetCastCandidate(*args.sema, codeRef, srcElemType, dstElemType, elemCtx.kind, setFn, setParamRef, valueNodeRef));
            if (!setFn && !elemCtx.selectedStructOpCast)
                return Cast::retargetLiteralRuntimeStorageIfNeeded(*args.sema, valueNodeRef, srcElemType, dstElemType, false);
        }

        // Validation alone does not construct representation-changing values such as interfaces.
        // Materialize each field conversion through the same path as an ordinary initializer.
        SemaNodeView valueView(*args.sema, valueNodeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
        SWC_RESULT(Cast::castIfNeeded(*args.sema, valueView, dstElemType, elemCtx.kind, elemCtx.flags));
        refreshNamedArgumentPayload(*args.sema, fieldNodeRef);

        return Result::Continue;
    }

    Result foldElemCast(const CastAggregateArgs& args, TypeRef srcElemType, TypeRef dstElemType, AstNodeRef fieldNodeRef, const SourceCodeRef& fieldRef, ConstantRef valueRef, ConstantRef& outRef)
    {
        CastRequest elemCtx = makeFieldCastRequest(args, fieldNodeRef, fieldRef);
        return CastElementHelpers::foldConstant(*args.sema, *args.castRequest, elemCtx, srcElemType, dstElemType, valueRef, outRef);
    }

    enum class SetCastRank : uint8_t
    {
        Bad,
        Standard,
        Exact,
    };

    bool allowsStructSetCast(const SymbolFunction& calledFn, const CastKind castKind)
    {
        switch (castKind)
        {
            // Assignment calls opSet without requiring implicit; whole-value
            // conversions and literal field initialization follow the same rule.
            case CastKind::Explicit:
            case CastKind::Initialization:
            case CastKind::Assignment:
                return true;

            case CastKind::Implicit:
            case CastKind::Parameter:
            case CastKind::Promotion:
                return calledFn.attributes().hasRtFlag(RtAttributeFlagsE::Implicit);

            default:
                return false;
        }
    }

    bool allowsStructOpCast(const SymbolFunction& calledFn, const CastKind castKind)
    {
        if (castKind == CastKind::Explicit)
            return true;

        return calledFn.attributes().hasRtFlag(RtAttributeFlagsE::Implicit);
    }

    bool opCastReturnTypeMatches(Sema& sema, TypeRef returnTypeRef, TypeRef dstTypeRef)
    {
        if (returnTypeRef == dstTypeRef)
            return true;

        if (!returnTypeRef.isValid() || !dstTypeRef.isValid())
            return false;

        const TypeManager& typeMgr = sema.typeMgr();
        returnTypeRef              = typeMgr.get(returnTypeRef).unwrap(sema.ctx(), returnTypeRef, TypeExpandE::Alias);
        dstTypeRef                 = typeMgr.get(dstTypeRef).unwrap(sema.ctx(), dstTypeRef, TypeExpandE::Alias);

        const TypeInfo& returnType = typeMgr.get(returnTypeRef);
        const TypeInfo& dstType    = typeMgr.get(dstTypeRef);
        if (returnType.isNullable() && dstType.isNonNullable())
            return false;
        if (!returnType.isSupportsNullableQualifier() || !dstType.isSupportsNullableQualifier())
            return false;
        if (returnType.kind() != dstType.kind())
            return false;
        if (returnType.isConst() != dstType.isConst())
            return false;

        switch (returnType.kind())
        {
            case TypeInfoKind::ValuePointer:
            case TypeInfoKind::BlockPointer:
            case TypeInfoKind::Slice:
                return returnType.payloadTypeRef() == dstType.payloadTypeRef();

            case TypeInfoKind::String:
            case TypeInfoKind::CString:
            case TypeInfoKind::Any:
            case TypeInfoKind::TypeInfo:
                return true;

            default:
                return false;
        }
    }

    OpCastRank rankStructOpCastCandidate(Sema& sema, const SourceCodeRef& codeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, const SymbolFunction& calledFn, AstNodeRef srcNodeRef)
    {
        if (calledFn.parameters().size() != 1)
            return OpCastRank::Bad;
        if (!opCastReturnTypeMatches(sema, calledFn.returnTypeRef(), dstTypeRef))
            return OpCastRank::Bad;

        const TypeRef receiverTypeRef = calledFn.parameters()[0]->typeRef();
        if (!receiverTypeRef.isValid())
            return OpCastRank::Bad;

        CastRequest castRequest(CastKind::Parameter);
        castRequest.errorCodeRef = codeRef;
        castRequest.errorNodeRef = srcNodeRef;
        castRequest.flags.add(CastFlagsE::UfcsArgument);

        if (srcNodeRef.isValid())
        {
            const ConstantRef srcCstRef = sema.viewConstant(srcNodeRef).cstRef();
            if (srcCstRef.isValid())
                castRequest.setConstantFoldingSrc(srcCstRef);
        }

        if (Cast::castAllowed(sema, castRequest, srcTypeRef, receiverTypeRef) != Result::Continue)
            return OpCastRank::Bad;

        const TypeInfo& receiverType = sema.typeMgr().get(receiverTypeRef);
        if (!receiverType.isReferenceOrNonNullValuePointer())
            return OpCastRank::Bad;

        if (!receiverType.isConst())
        {
            if (srcNodeRef.isInvalid() || !sema.isLValue(srcNodeRef))
                return OpCastRank::Bad;

            return OpCastRank::MutableReceiver;
        }

        return OpCastRank::ConstReceiver;
    }

    SetCastRank rankStructSetCandidate(Sema& sema, const SourceCodeRef& codeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, const SymbolFunction& calledFn)
    {
        if (calledFn.parameters().size() < 2)
            return SetCastRank::Bad;

        const TypeRef paramTypeRef = calledFn.parameters()[1]->typeRef();
        if (!paramTypeRef.isValid())
            return SetCastRank::Bad;
        if (paramTypeRef == dstTypeRef && srcTypeRef != paramTypeRef)
            return SetCastRank::Bad;
        if (srcTypeRef == paramTypeRef)
            return SetCastRank::Exact;

        CastRequest castRequest(CastKind::Parameter);
        castRequest.errorCodeRef = codeRef;

        const Result castResult = Cast::castAllowed(sema, castRequest, srcTypeRef, paramTypeRef);
        if (castResult != Result::Continue)
            return SetCastRank::Bad;

        return SetCastRank::Standard;
    }

    Result castStructToStruct(const CastAggregateArgs& args)
    {
        const auto& srcFields = args.srcType->payloadSymStruct().fields();
        const auto& dstFields = args.dstType->payloadSymStruct().fields();
        if (srcFields.size() != dstFields.size())
            return failStructFieldCount(args, srcFields.size(), dstFields.size());

        const bool named = args.srcType->payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous) ||
                            args.dstType->payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous);
        bool sameFieldOrder = named && dstFields.size() >= 8;
        if (sameFieldOrder)
        {
            for (size_t i = 0; i < dstFields.size(); ++i)
            {
                const IdentifierRef srcName = srcFields[i]->idRef();
                const IdentifierRef dstName = dstFields[i]->idRef();
                if (!srcName.isValid() || srcName != dstName)
                {
                    sameFieldOrder = false;
                    break;
                }
            }
        }
        SmallVector<size_t> sourceIndices;
        for (size_t i = 0; i < dstFields.size(); ++i)
        {
            size_t sourceIndex = i;
            if (named && !sameFieldOrder && !args.srcType->payloadSymStruct().tryGetFieldIndexByName(sourceIndex, dstFields[i]->idRef()))
                return args.castRequest->fail(DiagnosticId::sema_err_cannot_cast, args.srcTypeRef, args.dstTypeRef);
            sourceIndices.push_back(sourceIndex);
            if (srcFields[sourceIndex]->typeRef() != dstFields[i]->typeRef())
            {
                if (!named)
                    return failStructFieldType(args, srcFields[sourceIndex]->typeRef(), *dstFields[i]);
                CastRequest fieldRequest = args.castRequest->makeNested();
                SWC_RESULT(CastElementHelpers::allowed(*args.sema, *args.castRequest, fieldRequest, srcFields[sourceIndex]->typeRef(), dstFields[i]->typeRef()));
            }
        }

        if (named && args.castRequest->materializeConstantResult())
        {
            const ConstantValue&                               constant = args.sema->cstMgr().get(args.castRequest->constantFoldingSrc());
            SmallVector<ConstantHelpers::ConstantPayloadWrite> writes;
            for (size_t i = 0; i < dstFields.size(); ++i)
            {
                const SymbolVariable& sourceField = *srcFields[sourceIndices[i]];
                ConstantRef           value;
                if (constant.isAggregateStruct())
                    value = constant.getAggregateStruct()[sourceIndices[i]];
                else
                {
                    const uint64_t size = args.sema->typeMgr().get(sourceField.typeRef()).sizeOf(args.sema->ctx());
                    value               = ConstantHelpers::materializeStaticPayloadConstant(*args.sema, sourceField.typeRef(), constant.getStruct().subspan(sourceField.offset(), size));
                }
                CastRequest fieldRequest = args.castRequest->makeNested();
                ConstantRef converted;
                SWC_RESULT(CastElementHelpers::foldConstant(*args.sema, *args.castRequest, fieldRequest, sourceField.typeRef(), dstFields[i]->typeRef(), value, converted));
                writes.push_back({dstFields[i]->offset(), dstFields[i]->typeRef(), converted});
            }
            args.castRequest->setConstantFoldingResult(ConstantHelpers::materializeAggregateConstructionConstant(*args.sema, args.dstTypeRef, writes.span()));
        }
        return Result::Continue;
    }

    Result mapAggregateStructFields(const CastAggregateArgs& args, std::vector<size_t>& srcToDst)
    {
        const auto& aggregate = args.srcType->payloadAggregate();
        const auto& srcTypes  = aggregate.types;
        const auto& srcNames  = aggregate.names;
        const auto& dstStruct = args.dstType->payloadSymStruct();
        const auto& dstFields = dstStruct.fields();

        dstStruct.computeImplicitDefaultFlags(*args.sema);
        if (dstStruct.attributes().hasRtFlag(RtAttributeFlagsE::Opaque) && dstStruct.requiresExplicitInitialization() &&
            std::ranges::none_of(dstFields, [&](const SymbolVariable* field) { return field && SymbolStruct::fieldRequiresExplicitInitialization(*args.sema, *field); }))
            return args.castRequest->fail(DiagnosticId::sema_err_type_requires_init, args.dstTypeRef, args.dstTypeRef);

        SWC_RESULT(SemaSpecOp::addDefaultInitCallDependencies(*args.sema, args.dstTypeRef));

        SWC_ASSERT(srcNames.size() == srcTypes.size());

        constexpr size_t K_INVALID_FIELD_INDEX = std::numeric_limits<size_t>::max();
        srcToDst.assign(srcTypes.size(), K_INVALID_FIELD_INDEX);
        std::vector dstUsed(dstFields.size(), false);
        std::vector dstFieldInitRefs(dstFields.size(), AstNodeRef::invalid());

        // In an initializer, a bare identifier that names a destination field always lands in that
        // field, so a reordered '{y, x}' cannot swap them. Any other bare identifier is a value
        // taken by position. Tuples keep their positions.
        const AstNodeRef literalRef      = unwrapLiteralSuffixCarrier(*args.sema, args.castRequest->errorNodeRef);
        const bool       identifierNames = literalRef.isValid() &&
                                     (args.sema->node(literalRef).is(AstNodeId::StructInitializerList) ||
                                      (args.sema->node(literalRef).is(AstNodeId::StructLiteral) && args.sema->token(args.sema->node(literalRef).codeRef()).is(TokenId::SymLeftCurly)));
        bool             sameFieldOrder = !identifierNames && srcTypes.size() >= 8 && srcTypes.size() == dstFields.size();
        if (sameFieldOrder)
        {
            for (size_t i = 0; i < srcTypes.size(); ++i)
            {
                if (!dstFields[i] || !srcNames[i].isValid() || srcNames[i] != dstFields[i]->idRef())
                {
                    sameFieldOrder = false;
                    break;
                }
            }
        }

        bool   seenNamed = false;
        size_t nextPos   = 0;

        for (size_t i = 0; i < srcTypes.size(); ++i)
        {
            IdentifierRef    name         = srcNames[i];
            const AstNodeRef fieldNodeRef = aggregateFieldNodeRef(args, i, srcTypes.size());
            size_t           dstIndex     = 0;

            bool             byIdentifier  = false;
            const AstNodeRef identifierRef = identifierNames && fieldNodeRef.isValid() ? SemaHelpers::fieldShorthandIdentifier(args.sema->ast(), fieldNodeRef) : AstNodeRef::invalid();
            if (identifierRef.isValid())
            {
                name         = args.sema->idMgr().addIdentifier(args.sema->ctx(), args.sema->node(fieldNodeRef).codeRef());
                byIdentifier = dstStruct.tryGetFieldIndexByName(dstIndex, name);
                if (!byIdentifier)
                    name = IdentifierRef::invalid();
            }

            if (name.isInvalid() || byIdentifier)
            {
                // Positional values follow their position, so a value after a matched identifier
                // still takes its own slot.
                while (nextPos < dstFields.size() && !dstFields[nextPos])
                    ++nextPos;
            }

            if (name.isInvalid())
            {
                if (seenNamed)
                    return failStructField(args, i, srcTypes.size(), DiagnosticId::sema_err_unnamed_parameter);
                if (nextPos >= dstFields.size())
                    return failStructFieldCountAt(args, i, srcTypes.size(), srcTypes.size(), dstFields.size());
                dstIndex = nextPos++;
                name     = dstFields[dstIndex]->idRef();
            }
            else if (byIdentifier)
                ++nextPos;
            else
            {
                seenNamed = true;
                if (sameFieldOrder)
                    dstIndex = i;
                else if (!dstStruct.tryGetFieldIndexByName(dstIndex, name))
                    return failStructField(args, i, srcTypes.size(), DiagnosticId::sema_err_missing_struct_member, args.sema->idMgr().get(name).name);
            }

            if (dstUsed[dstIndex])
            {
                const Result res = failStructField(args, i, srcTypes.size(), DiagnosticId::sema_err_struct_cast_duplicate_field, args.sema->idMgr().get(name).name);
                if (dstFieldInitRefs[dstIndex].isValid())
                    setStructFieldFailureNote(*args.castRequest, DiagnosticId::sema_note_previous_struct_field_initializer, dstFieldInitRefs[dstIndex], args.sema->idMgr().get(name).name);

                return res;
            }

            srcToDst[i]                = dstIndex;
            dstUsed[dstIndex]          = true;
            dstFieldInitRefs[dstIndex] = fieldNodeRef;
        }

        // Literal initializers write fields, so use ordinary member access
        // and write permissions.
        const SourceViewRef siteViewRef = args.castRequest->errorNodeRef.isValid() ? args.sema->node(args.castRequest->errorNodeRef).srcViewRef() : SourceViewRef::invalid();

        for (size_t i = 0; i < srcTypes.size(); ++i)
        {
            const size_t dstIndex = srcToDst[i];
            if (dstIndex == K_INVALID_FIELD_INDEX || !dstFields[dstIndex])
                continue;

            if (!SemaAccess::canAccessMember(*args.sema, *dstFields[dstIndex], siteViewRef) || !SemaAccess::canWriteMember(*args.sema, *dstFields[dstIndex], siteViewRef))
                return failStructField(args, i, srcTypes.size(), DiagnosticId::sema_err_struct_cast_field_access, dstFields[dstIndex]->name(args.sema->ctx()));
        }

        if (dstStruct.isUnion() && !srcTypes.empty())
            return Result::Continue;

        for (size_t i = 0; i < dstFields.size(); ++i)
        {
            const SymbolVariable* field = dstFields[i];
            if (!field || dstUsed[i])
                continue;

            if (SymbolStruct::fieldRequiresExplicitInitialization(*args.sema, *field))
                return failStructMissingFieldNoDefault(args, *field);
        }

        return Result::Continue;
    }

    // Stored aggregates copy as values; their fields have no expressions to convert.
    bool isStoredAggregateValue(const Sema& sema, AstNodeRef nodeRef)
    {
        while (sema.node(nodeRef).is(AstNodeId::ParenExpr))
            nodeRef = sema.node(nodeRef).cast<AstParenExpr>().nodeExprRef;

        const AstNode& node = sema.node(nodeRef);
        return node.is(AstNodeId::Identifier) || node.is(AstNodeId::MemberAccessExpr) || node.is(AstNodeId::IndexExpr) || node.is(AstNodeId::CallExpr);
    }

    // Runtime copies need matching field types. Only literals with independent
    // expressions or constants folded field by field can convert their fields.
    Result checkAggregateValueFieldTypes(const CastAggregateArgs& args, const std::vector<TypeRef>& srcTypes, const std::vector<SymbolVariable*>& dstFields, const std::vector<size_t>& srcToDst)
    {
        if (args.castRequest->constantFoldingResult().isValid() || args.castRequest->errorNodeRef.isInvalid())
            return Result::Continue;
        if (!isStoredAggregateValue(*args.sema, args.castRequest->errorNodeRef))
            return Result::Continue;

        for (size_t i = 0; i < srcTypes.size(); ++i)
        {
            const SymbolVariable& dstField = *dstFields[srcToDst[i]];
            if (srcTypes[i] != dstField.typeRef())
                return failStructFieldType(args, srcTypes[i], dstField);
        }

        return Result::Continue;
    }

    // Preserve an inner literal's more precise failure; otherwise name this field.
    void nameFailedField(const CastAggregateArgs& args, const SymbolVariable& dstField)
    {
        CastFailure& failure = args.castRequest->failure;
        if (failure.diagId != DiagnosticId::sema_err_cannot_cast || failure.hasArgument(Diagnostic::ARG_VALUE))
            return;

        failure.addArgument(Diagnostic::ARG_VALUE, dstField.name(args.sema->ctx()));
        failure.addArgument(Diagnostic::ARG_DECL_SYM, args.dstTypeRef);
    }

    Result validateAggregateStructElementCasts(const CastAggregateArgs& args, const std::vector<TypeRef>& srcTypes, const std::vector<SymbolVariable*>& dstFields, const std::vector<size_t>& srcToDst)
    {
        for (size_t i = 0; i < srcTypes.size(); ++i)
        {
            const SymbolVariable& dstField  = *dstFields[srcToDst[i]];
            const AstNodeRef      fieldNode = aggregateFieldNodeRef(args, i, srcTypes.size());
            const SourceCodeRef   fieldRef  = fieldNode.isValid() ? args.sema->node(fieldNode).codeRef() : SourceCodeRef::invalid();

            const Result res = checkElemCast(args, srcTypes[i], dstField.typeRef(), fieldNode, fieldRef);
            if (res == Result::Error)
                nameFailedField(args, dstField);

            SWC_RESULT(res);
        }

        return Result::Continue;
    }

    // A runtime-valid pointer can be impossible to relocate into compiler static storage. In that
    // case the fold deliberately produces no constant and code generation constructs the value.
    Result foldAggregateStructConstant(const CastAggregateArgs& args, const std::vector<size_t>& srcToDst)
    {
        if (!args.castRequest->isConstantFolding())
            return Result::Continue;

        const ConstantValue& cst       = args.sema->cstMgr().get(args.castRequest->constantFoldingSrc());
        const auto&          values    = cst.getAggregateStruct();
        const auto&          srcTypes  = args.srcType->payloadAggregate().types;
        const auto&          dstFields = args.dstType->payloadSymStruct().fields();
        std::vector          castedByDst(dstFields.size(), ConstantRef::invalid());

        for (size_t i = 0; i < values.size(); ++i)
        {
            const size_t        dstIndex = srcToDst[i];
            ConstantRef         castedRef;
            const AstNodeRef    fieldNode = aggregateFieldNodeRef(args, i, values.size());
            const SourceCodeRef fieldRef  = fieldNode.isValid() ? args.sema->node(fieldNode).codeRef() : SourceCodeRef::invalid();
            SWC_RESULT(foldElemCast(args, srcTypes[i], dstFields[dstIndex]->typeRef(), fieldNode, fieldRef, values[i], castedRef));
            if (castedRef.isInvalid())
            {
                args.castRequest->outConstRef = ConstantRef::invalid();
                return Result::Continue;
            }

            castedByDst[dstIndex] = castedRef;
        }

        if (ConstantHelpers::typeHasUnionStorage(args.sema->ctx(), *args.dstType))
        {
            SmallVector<ConstantHelpers::ConstantPayloadWrite> writes;
            writes.reserve(values.size());

            // Defaults precede explicit writes. Reapplying an omitted alternative's
            // default here could overwrite the selected member of a union.
            for (size_t i = 0; i < values.size(); ++i)
            {
                const size_t          dstIndex = srcToDst[i];
                const SymbolVariable& field    = *dstFields[dstIndex];
                writes.push_back({field.offset(), field.typeRef(), castedByDst[dstIndex]});
            }

            args.castRequest->outConstRef = ConstantHelpers::materializeAggregateConstructionConstant(*args.sema, args.dstTypeRef, writes.span());
            return Result::Continue;
        }

        if (SymbolStruct::typeHasRuntimeImplicitDefault(*args.sema, args.dstTypeRef))
        {
            args.castRequest->outConstRef = ConstantRef::invalid();
            return Result::Continue;
        }

        for (size_t i = 0; i < dstFields.size(); ++i)
        {
            if (castedByDst[i].isValid())
                continue;

            const SymbolVariable* field = dstFields[i];
            if (!field)
                continue;

            castedByDst[i] = field->defaultValueRef();
        }

        const uint64_t structSize = args.dstType->sizeOf(args.sema->ctx());
        SWC_ASSERT(structSize);

        ByteArray                  buffer(structSize);
        const std::span<std::byte> bytes = buffer.span();
        SWC_RESULT(SymbolStruct::lowerTypeImplicitDefaultBytes(*args.sema, bytes, args.dstTypeRef));

        for (size_t i = 0; i < dstFields.size(); ++i)
        {
            if (!castedByDst[i].isValid())
                continue;

            const TypeRef   fieldTypeRef = dstFields[i]->typeRef();
            const TypeInfo& fieldType    = args.sema->typeMgr().get(fieldTypeRef);
            const uint64_t  fieldSize    = fieldType.sizeOf(args.sema->ctx());
            const uint64_t  fieldOffset  = dstFields[i]->offset();
            SWC_ASSERT(fieldOffset + fieldSize <= bytes.size());
            SWC_RESULT(ConstantLower::lowerToBytes(*args.sema, std::span{bytes.data() + fieldOffset, fieldSize}, castedByDst[i], fieldType));
        }

        args.castRequest->outConstRef = ConstantHelpers::materializeStaticPayloadConstant(*args.sema, args.dstTypeRef, buffer.span());

        return Result::Continue;
    }

    // Single-field structs follow the same best-effort static-materialization rule.
    Result foldSingleFieldStructConstant(const CastAggregateArgs& args, const SymbolVariable& field, ConstantRef fieldValueRef)
    {
        if (ConstantHelpers::typeHasUnionStorage(args.sema->ctx(), *args.dstType))
        {
            const ConstantHelpers::ConstantPayloadWrite write{field.offset(), field.typeRef(), fieldValueRef};
            args.castRequest->outConstRef = ConstantHelpers::materializeAggregateConstructionConstant(*args.sema, args.dstTypeRef, std::span{&write, 1});
            return Result::Continue;
        }

        if (SymbolStruct::typeHasRuntimeImplicitDefault(*args.sema, args.dstTypeRef))
        {
            args.castRequest->outConstRef = ConstantRef::invalid();
            return Result::Continue;
        }

        const uint64_t structSize = args.dstType->sizeOf(args.sema->ctx());
        SWC_ASSERT(structSize);

        ByteArray                  buffer(structSize);
        const std::span<std::byte> bytes = buffer.span();
        SWC_RESULT(SymbolStruct::lowerTypeImplicitDefaultBytes(*args.sema, bytes, args.dstTypeRef));

        const TypeRef   fieldTypeRef = field.typeRef();
        const TypeInfo& fieldType    = args.sema->typeMgr().get(fieldTypeRef);
        const uint64_t  fieldSize    = fieldType.sizeOf(args.sema->ctx());
        const uint64_t  fieldOffset  = field.offset();
        SWC_ASSERT(fieldOffset + fieldSize <= bytes.size());
        SWC_RESULT(ConstantLower::lowerToBytes(*args.sema, std::span{bytes.data() + fieldOffset, fieldSize}, fieldValueRef, fieldType));

        args.castRequest->outConstRef = ConstantHelpers::materializeStaticPayloadConstant(*args.sema, args.dstTypeRef, buffer.span());

        return Result::Continue;
    }

    Result castToSingleFieldStruct(const CastAggregateArgs& args)
    {
        const auto& dstFields = args.dstType->payloadSymStruct().fields();
        if (dstFields.size() != 1 || !dstFields.front())
            return args.castRequest->fail(DiagnosticId::sema_err_cannot_cast, args.srcTypeRef, args.dstTypeRef);

        const SymbolVariable& field        = *dstFields.front();
        const AstNodeRef      fieldNodeRef = args.castRequest->errorNodeRef;
        const SourceCodeRef   fieldRef     = args.castRequest->errorCodeRef;
        SWC_RESULT(checkElemCast(args, args.srcTypeRef, field.typeRef(), fieldNodeRef, fieldRef));

        if (!args.castRequest->isConstantFolding())
            return Result::Continue;

        ConstantRef castedRef;
        SWC_RESULT(foldElemCast(args, args.srcTypeRef, field.typeRef(), fieldNodeRef, fieldRef, args.castRequest->constantFoldingSrc(), castedRef));
        if (castedRef.isInvalid())
        {
            args.castRequest->outConstRef = ConstantRef::invalid();
            return Result::Continue;
        }

        return foldSingleFieldStructConstant(args, field, castedRef);
    }
}

bool Cast::resolveUserDefinedLiteralSuffix(const Sema& sema, AstNodeRef nodeRef, UserDefinedLiteralSuffixInfo& outInfo)
{
    outInfo = {};

    AstNodeRef              exprRef       = AstNodeRef::invalid();
    const AstSuffixLiteral* suffixLiteral = customLiteralSuffixNode(sema, nodeRef, exprRef);
    if (!suffixLiteral)
        return false;

    const AstNode&    suffixNode = sema.node(suffixLiteral->nodeSuffixRef);
    const SourceView* srcView    = nullptr;
    const Token*      tok        = safeToken(sema, suffixNode.codeRef(), &srcView);
    if (!tok || !srcView)
        return false;

    const std::string_view suffix = tok->string(*srcView);
    if (suffix.empty())
        return false;

    outInfo.exprRef    = exprRef;
    outInfo.literalRef = suffixLiteral->nodeLiteralRef;
    outInfo.suffix     = suffix;

    if (exprRef.isValid() && sema.node(exprRef).is(AstNodeId::UnaryExpr))
    {
        const Token* unaryTok = safeToken(sema, sema.node(exprRef).codeRef());
        if (!unaryTok)
            return false;

        outInfo.unaryOp = unaryTok->id;
    }

    return true;
}

TokenRef Cast::userDefinedLiteralValueTokRef(const Sema& sema, AstNodeRef nodeRef)
{
    UserDefinedLiteralSuffixInfo suffixInfo;
    if (resolveUserDefinedLiteralSuffix(sema, nodeRef, suffixInfo) && suffixInfo.literalRef.isValid())
        return sema.node(suffixInfo.literalRef).tokRef();
    if (nodeRef.isValid())
        return sema.node(nodeRef).tokRef();

    return TokenRef::invalid();
}

Result Cast::castToStruct(Sema& sema, CastRequest& castRequest, TypeRef srcTypeRef, TypeRef dstTypeRef)
{
    const TypeInfo&         srcType = sema.typeMgr().get(srcTypeRef);
    const TypeInfo&         dstType = sema.typeMgr().get(dstTypeRef);
    const CastAggregateArgs ctx{&sema, &castRequest, srcTypeRef, dstTypeRef, &srcType, &dstType};

    const SourceCodeRef codeRef = castRequest.errorCodeRef.isValid()
                                      ? castRequest.errorCodeRef
                                  : castRequest.errorNodeRef.isValid()
                                      ? sema.node(castRequest.errorNodeRef).codeRef()
                                      : sema.node(sema.curNodeRef()).codeRef();

    SWC_RESULT(sema.waitSemaCompleted(&dstType.payloadSymStruct(), codeRef));

    if (srcType.isStruct())
    {
        SWC_RESULT(ctx.sema->waitSemaCompleted(&srcType.payloadSymStruct(), codeRef));
        return castStructToStruct(ctx);
    }

    if (srcType.isAggregateStruct())
    {
        const AstNodeRef literalRef  = unwrapLiteralSuffixCarrier(sema, castRequest.errorNodeRef);
        const bool       constructor = literalRef.isValid() && sema.node(literalRef).is(AstNodeId::StructInitializerList);
        const bool       initializer = constructor || SemaHelpers::bracePositionalElement(sema, literalRef).isValid();
        if (srcType.isPositionalTuple() && !initializer)
            return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
        if (!constructor && dstType.payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous) && srcType.payloadAggregate().types.size() != dstType.payloadSymStruct().fields().size())
            return failStructFieldCount(ctx, srcType.payloadAggregate().types.size(), dstType.payloadSymStruct().fields().size());
        std::vector<size_t> srcToDst;
        const auto&         srcTypes  = srcType.payloadAggregate().types;
        const auto&         dstFields = dstType.payloadSymStruct().fields();

        SWC_RESULT(mapAggregateStructFields(ctx, srcToDst));
        SWC_RESULT(validateAggregateStructElementCasts(ctx, srcTypes, dstFields, srcToDst));
        SWC_RESULT(foldAggregateStructConstant(ctx, srcToDst));

        return checkAggregateValueFieldTypes(ctx, srcTypes, dstFields, srcToDst);
    }

    SymbolFunction* calledFn     = nullptr;
    TypeRef         paramTypeRef = TypeRef::invalid();
    SWC_RESULT(resolveStructSetCastCandidate(sema, codeRef, srcTypeRef, dstTypeRef, castRequest.kind, calledFn, paramTypeRef, castRequest.errorNodeRef));
    if (calledFn)
        return Result::Continue;

    const auto& dstFields = dstType.payloadSymStruct().fields();
    if (dstFields.size() == 1 && dstFields.front() && castRequest.kind != CastKind::Parameter)
        return castToSingleFieldStruct(ctx);

    return castRequest.fail(DiagnosticId::sema_err_cannot_cast, srcTypeRef, dstTypeRef);
}

Result Cast::resolveStructOpCastCandidate(Sema& sema, const SourceCodeRef& codeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, const CastKind castKind, SymbolFunction*& outCalledFn, AstNodeRef srcNodeRef)
{
    outCalledFn = nullptr;

    if (!srcTypeRef.isValid() || !dstTypeRef.isValid())
        return Result::Continue;

    const TypeManager& typeMgr   = sema.typeMgr();
    const TypeInfo*    ownerType = &typeMgr.get(srcTypeRef);
    if (const TypeInfo* unwrappedType = ownerType->unwrapAliasEnumType(sema.ctx()))
        ownerType = unwrappedType;

    if (ownerType->isReference())
    {
        ownerType = &typeMgr.get(ownerType->payloadTypeRef());
        if (const TypeInfo* unwrappedType = ownerType->unwrapAliasEnumType(sema.ctx()))
            ownerType = unwrappedType;
    }

    if (!ownerType->isStruct())
        return Result::Continue;

    const SymbolStruct& ownerStruct = ownerType->payloadSymStruct();
    SWC_RESULT(sema.waitSemaCompleted(&ownerStruct, codeRef));

    const IdentifierRef                opCastId   = sema.idMgr().predefined(IdentifierManager::PredefinedName::OpCast);
    const SmallVector<SymbolFunction*> candidates = ownerStruct.getSpecOp(opCastId);
    if (candidates.empty())
        return Result::Continue;

    auto            bestRank = OpCastRank::Bad;
    SymbolFunction* bestFn   = nullptr;

    for (SymbolFunction* calledFn : candidates)
    {
        if (!calledFn)
            continue;

        SWC_RESULT(sema.waitTyped(calledFn, codeRef));

        if (!allowsStructOpCast(*calledFn, castKind))
            continue;

        const OpCastRank rank = rankStructOpCastCandidate(sema, codeRef, srcTypeRef, dstTypeRef, *calledFn, srcNodeRef);
        if (rank == OpCastRank::Bad)
            continue;

        if (bestFn == nullptr || rank > bestRank)
        {
            bestRank = rank;
            bestFn   = calledFn;
        }
    }

    outCalledFn = bestFn;
    return Result::Continue;
}

Result Cast::resolveStructSetCastCandidate(Sema& sema, const SourceCodeRef& codeRef, TypeRef srcTypeRef, TypeRef dstTypeRef, const CastKind castKind, SymbolFunction*& outCalledFn, TypeRef& outParamTypeRef, AstNodeRef srcNodeRef)
{
    outCalledFn     = nullptr;
    outParamTypeRef = TypeRef::invalid();

    if (!srcTypeRef.isValid() || !dstTypeRef.isValid())
        return Result::Continue;

    const TypeInfo& srcType = sema.typeMgr().get(srcTypeRef);
    const TypeInfo& dstType = sema.typeMgr().get(dstTypeRef);
    if (srcType.isStructOrAggregateStruct() || !dstType.isStruct())
        return Result::Continue;

    SWC_RESULT(sema.waitSemaCompleted(&dstType.payloadSymStruct(), codeRef));

    SmallVector<Symbol*> candidates;
    SWC_RESULT(SemaSpecOp::collectSetCandidates(sema, dstType.payloadSymStruct(), codeRef, srcNodeRef, candidates));
    if (candidates.empty())
        return Result::Continue;

    auto            bestRank = SetCastRank::Bad;
    SymbolFunction* bestFn   = nullptr;

    for (Symbol* candidate : candidates)
    {
        auto* calledFn = candidate ? candidate->safeCast<SymbolFunction>() : nullptr;
        if (!calledFn)
            continue;

        // Only the operator signature is needed here. Waiting on its body can
        // cycle when that body needs the same conversion machinery.
        SWC_RESULT(sema.waitTyped(calledFn, codeRef));

        if (!allowsStructSetCast(*calledFn, castKind))
            continue;

        const SetCastRank rank = rankStructSetCandidate(sema, codeRef, srcTypeRef, dstTypeRef, *calledFn);
        if (rank == SetCastRank::Bad)
            continue;

        if (bestFn == nullptr || rank > bestRank)
        {
            bestRank = rank;
            bestFn   = calledFn;
        }
    }

    if (!bestFn)
        return Result::Continue;

    outCalledFn     = bestFn;
    outParamTypeRef = bestFn->parameters().size() >= 2 ? bestFn->parameters()[1]->typeRef() : TypeRef::invalid();

    return Result::Continue;
}

SWC_END_NAMESPACE();

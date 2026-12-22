#include "pch.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Cast/CastFailure.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Generic/SemaGeneric.ArgNodes.h"
#include "Compiler/Sema/Generic/SemaGenericStoredType.h"
#include "Compiler/Sema/Helpers/SemaDeclHelpers.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Match/Match.h"
#include "Compiler/Sema/Match/MatchContext.h"
#include "Compiler/Sema/Match/NamedArgumentLookup.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    using SemaGeneric::Internal::genericStructDeclNode;
    using DeductionMode = SemaGeneric::Internal::GenericDeductionMode;

    SpanRef genericStructParamSpan(const AstNode& declNode)
    {
        if (const auto* structDecl = declNode.safeCast<AstStructDecl>())
            return structDecl->spanGenericParamsRef;

        if (const auto* unionDecl = declNode.safeCast<AstUnionDecl>())
            return unionDecl->spanGenericParamsRef;

        return SpanRef::invalid();
    }

    AstNodeRef genericStructBodyRef(const AstNode& declNode)
    {
        if (const auto* structDecl = declNode.safeCast<AstStructDecl>())
            return structDecl->nodeBodyRef;

        if (const auto* unionDecl = declNode.safeCast<AstUnionDecl>())
            return unionDecl->nodeBodyRef;

        return AstNodeRef::invalid();
    }

    Result deduceFromTypePattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, AstNodeRef patternRef, TypeRef rawArgTypeRef, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode);

    void setGenericTypeDeductionFailure(Sema& sema, CastFailure& outFailure, IdentifierRef idRef, const SemaGeneric::GenericResolvedArg& previousArg, AstNodeRef currentArgRef, TypeRef newTypeRef)
    {
        outFailure = {};

        outFailure.diagId     = DiagnosticId::sema_err_generic_type_deduction_conflict;
        outFailure.srcTypeRef = previousArg.typeRef;
        outFailure.dstTypeRef = newTypeRef;
        outFailure.addArgument(Diagnostic::ARG_VALUE, Utf8{sema.idMgr().get(idRef).name});

        if (previousArg.callArgIndex != UINT32_MAX)
            outFailure.addArgument(SemaGeneric::K_ARG_PREV_INDEX, previousArg.callArgIndex + 1);

        if (previousArg.diagRef.isValid())
        {
            outFailure.noteId      = DiagnosticId::sema_note_generic_previous_deduction;
            outFailure.noteNodeRef = previousArg.diagRef;
        }

        outFailure.nodeRef = currentArgRef;
    }

    void setGenericValueDeductionFailure(Sema& sema, CastFailure& outFailure, IdentifierRef idRef, const SemaGeneric::GenericResolvedArg& previousArg, AstNodeRef currentArgRef, ConstantRef newCstRef)
    {
        outFailure = {};

        outFailure.diagId = DiagnosticId::sema_err_generic_value_deduction_conflict;
        outFailure.addArgument(Diagnostic::ARG_VALUE, Utf8{sema.idMgr().get(idRef).name});
        outFailure.addArgument(Diagnostic::ARG_LEFT, sema.cstMgr().get(previousArg.cstRef).toString(sema.ctx()));
        outFailure.addArgument(Diagnostic::ARG_RIGHT, sema.cstMgr().get(newCstRef).toString(sema.ctx()));

        if (previousArg.callArgIndex != UINT32_MAX)
            outFailure.addArgument(SemaGeneric::K_ARG_PREV_INDEX, previousArg.callArgIndex + 1);

        if (previousArg.diagRef.isValid())
        {
            outFailure.noteId      = DiagnosticId::sema_note_generic_previous_deduction;
            outFailure.noteNodeRef = previousArg.diagRef;
        }

        outFailure.nodeRef = currentArgRef;
    }

    AstNodeRef applyImplicitAddressBindingPattern(Sema& sema, AstNodeRef patternRef, TypeRef argTypeRef)
    {
        if (patternRef.isInvalid() || !argTypeRef.isValid())
            return patternRef;

        // UFCS and operator receivers can bind through an implicit address operation.
        // Compare the value type with the pointee pattern when that operation applies.
        const TypeRef   effectiveArgTypeRef = SemaGeneric::unwrapGenericDeductionType(sema.ctx(), argTypeRef);
        const TypeInfo& argType             = sema.typeMgr().get(effectiveArgTypeRef);
        if (argType.isPointerOrReference())
            return patternRef;

        while (patternRef.isValid())
        {
            const AstNode& patternNode = sema.node(patternRef);
            if (const auto* qualifiedType = patternNode.safeCast<AstQualifiedType>())
            {
                patternRef = qualifiedType->nodeTypeRef;
                continue;
            }

            if (const auto* moveRefType = patternNode.safeCast<AstMoveRefType>())
                return moveRefType->nodePointeeTypeRef;
            if (const auto* valuePtrType = patternNode.safeCast<AstValuePointerType>())
                return valuePtrType->nodePointeeTypeRef;
            if (const auto* blockPtrType = patternNode.safeCast<AstBlockPointerType>())
                return blockPtrType->nodePointeeTypeRef;

            return patternRef;
        }

        return patternRef;
    }

    void appendFunctionParamNodes(Sema& sema, AstNodeRef nodeParamsRef, SmallVector<AstNodeRef>& outParams)
    {
        if (nodeParamsRef.isInvalid())
            return;

        const AstNode& paramsNode = sema.node(nodeParamsRef);
        if (paramsNode.is(AstNodeId::FunctionParamList))
        {
            sema.ast().appendNodes(outParams, paramsNode.cast<AstFunctionParamList>().spanChildrenRef);
            return;
        }

        paramsNode.collectChildrenFromAst(outParams, sema.ast());
    }

    void appendFunctionParamDesc(Sema& sema, AstNodeRef paramRef, SmallVector<SemaGeneric::GenericFunctionParamDesc>& outParams)
    {
        if (paramRef.isInvalid())
            return;

        const AstNode* paramNode = &sema.node(paramRef);
        while (paramNode->is(AstNodeId::AttributeList))
        {
            paramRef  = paramNode->cast<AstAttributeList>().nodeBodyRef;
            paramNode = &sema.node(paramRef);
        }

        if (paramNode->is(AstNodeId::VarDeclList))
        {
            const auto vars = sema.ast().nodeSpan(paramNode->cast<AstVarDeclList>().spanChildrenRef);
            for (auto chunk = vars.chunksBegin(); chunk != vars.chunksEnd(); ++chunk)
            {
                for (const AstNodeRef varRef : std::span(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count))
                    appendFunctionParamDesc(sema, varRef, outParams);
            }
            return;
        }

        if (paramNode->is(AstNodeId::SingleVarDecl))
        {
            const auto& varDecl = paramNode->cast<AstSingleVarDecl>();

            SemaGeneric::GenericFunctionParamDesc desc;
            desc.idRef           = SemaHelpers::resolveIdentifier(sema, {varDecl.srcViewRef(), varDecl.tokNameRef});
            desc.typeRef         = varDecl.typeOrInitRef();
            desc.resolvedTypeRef = SemaHelpers::structuralTypeRefFromTypeNode(sema, desc.typeRef);
            desc.defaultRef      = varDecl.nodeInitRef;
            desc.isVariadic      = SemaHelpers::isVariadicTypeNode(sema, desc.typeRef);
            desc.hasExplicitType = varDecl.nodeTypeRef.isValid();

            outParams.push_back(desc);
            return;
        }

        if (paramNode->is(AstNodeId::MultiVarDecl))
        {
            const auto&           multiVar = paramNode->cast<AstMultiVarDecl>();
            SmallVector<TokenRef> tokNames;
            sema.ast().appendTokens(tokNames, multiVar.spanNamesRef);

            for (const TokenRef tokNameRef : tokNames)
            {
                SemaGeneric::GenericFunctionParamDesc desc;
                desc.idRef           = SemaHelpers::resolveIdentifier(sema, {multiVar.srcViewRef(), tokNameRef});
                desc.typeRef         = multiVar.typeOrInitRef();
                desc.resolvedTypeRef = SemaHelpers::structuralTypeRefFromTypeNode(sema, desc.typeRef);
                desc.defaultRef      = multiVar.nodeInitRef;
                desc.isVariadic      = SemaHelpers::isVariadicTypeNode(sema, desc.typeRef);
                desc.hasExplicitType = multiVar.nodeTypeRef.isValid();

                outParams.push_back(desc);
            }

            return;
        }

        if (paramNode->is(AstNodeId::FunctionParamMe))
        {
            SemaGeneric::GenericFunctionParamDesc desc;
            desc.idRef      = sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
            desc.isVariadic = false;

            outParams.push_back(desc);
        }
    }

    bool genericFunctionParamsExposeReceiver(const Sema& sema, std::span<const SemaGeneric::GenericFunctionParamDesc> params)
    {
        return !params.empty() && params.front().idRef == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
    }

    bool isMissingGenericParam(std::span<const SemaGeneric::GenericParamDesc> params, std::span<const SemaGeneric::GenericResolvedArg> resolvedArgs, IdentifierRef idRef)
    {
        for (size_t i = 0; i < params.size(); ++i)
        {
            if (params[i].idRef == idRef && !resolvedArgs[i].present)
                return true;
        }

        return false;
    }

    void collectConcreteArrayShape(const TypeManager& typeMgr, TypeRef typeRef, SmallVector<uint64_t>& outDims, TypeRef& outFinalElemTypeRef)
    {
        outFinalElemTypeRef = typeRef;
        while (outFinalElemTypeRef.isValid())
        {
            const TypeInfo& typeInfo = typeMgr.get(outFinalElemTypeRef);
            if (!typeInfo.isArray())
                return;

            const auto& dims = typeInfo.payloadArrayDims();
            outDims.append(dims.data(), dims.size());
            outFinalElemTypeRef = typeInfo.payloadArrayElemTypeRef();
        }
    }

    bool patternCanDeduceMissingGenericParam(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<const SemaGeneric::GenericResolvedArg> resolvedArgs, AstNodeRef patternRef)
    {
        if (patternRef.isInvalid())
            return false;

        const AstNode& patternNode = sema.node(patternRef);
        if (const auto* ident = patternNode.safeCast<AstIdentifier>())
        {
            const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
            return isMissingGenericParam(params, resolvedArgs, idRef);
        }

        SmallVector<AstNodeRef> children;
        patternNode.collectChildrenFromAst(children, sema.ast());

        for (const AstNodeRef childRef : children)
        {
            if (patternCanDeduceMissingGenericParam(sema, params, resolvedArgs, childRef))
                return true;
        }

        return false;
    }

    bool typeMentionsErasedParam(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, AstNodeRef typeRef)
    {
        if (typeRef.isInvalid())
            return false;

        const AstNode& typeNode = sema.node(typeRef);
        if (const auto* ident = typeNode.safeCast<AstIdentifier>())
        {
            const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
            return std::ranges::any_of(params, [&](const SemaGeneric::GenericParamDesc& param) { return param.isErased() && param.idRef == idRef; });
        }

        SmallVector<AstNodeRef> children;
        typeNode.collectChildrenFromAst(children, sema.ast());
        return std::ranges::any_of(children, [&](AstNodeRef childRef) { return typeMentionsErasedParam(sema, params, childRef); });
    }

    // A callback written for a base of 'T' accepts every 'T': a pointer to 'T' is a pointer to
    // that base, so the shared instance may hand it one.
    bool erasedCallbackAcceptsBase(Sema& sema, TypeRef argTypeRef, TypeRef expectedTypeRef)
    {
        const TypeManager& typeMgr      = sema.typeMgr();
        const TypeInfo&    argType      = typeMgr.get(argTypeRef);
        const TypeInfo&    expectedType = typeMgr.get(expectedTypeRef);
        if (!argType.isFunction() || !expectedType.isFunction())
            return false;

        const SymbolFunction& argFunc      = argType.payloadSymFunction();
        const SymbolFunction& expectedFunc = expectedType.payloadSymFunction();
        if (argFunc.isClosure() && !expectedFunc.isClosure())
            return false;
        if (argFunc.returnTypeRef() != expectedFunc.returnTypeRef() ||
            argFunc.callConvKind() != expectedFunc.callConvKind() ||
            argFunc.isMethod() != expectedFunc.isMethod() ||
            argFunc.isFallible() != expectedFunc.isFallible() ||
            argFunc.hasVariadicParam() != expectedFunc.hasVariadicParam() ||
            argFunc.parameters().size() != expectedFunc.parameters().size())
            return false;

        for (size_t i = 0; i < argFunc.parameters().size(); ++i)
        {
            const TypeRef argParamRef      = argFunc.parameters()[i]->typeRef();
            const TypeRef expectedParamRef = expectedFunc.parameters()[i]->typeRef();
            if (argParamRef == expectedParamRef)
                continue;

            const TypeInfo& argParam      = typeMgr.get(argParamRef);
            const TypeInfo& expectedParam = typeMgr.get(expectedParamRef);
            if (!argParam.isValuePointer() || !expectedParam.isValuePointer() || argParam.flags() != expectedParam.flags())
                return false;

            const TypeInfo& argPointee      = typeMgr.unwrapAliasEnumTypeOrSelf(sema.ctx(), argParam.payloadTypeRef());
            const TypeInfo& expectedPointee = typeMgr.unwrapAliasEnumTypeOrSelf(sema.ctx(), expectedParam.payloadTypeRef());
            if (!argPointee.isStruct() || !expectedPointee.isStruct())
                return false;

            if (!expectedPointee.payloadSymStruct().startsWith(sema.ctx(), argPointee.payloadSymStruct()))
                return false;
        }

        return true;
    }

    // A deduction records the node it came from, which is a call argument in the caller's tree
    // or a default cloned in the declaration's tree. Name that tree beside each new record.
    void setDeducedDiagAst(std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, const Ast& ast)
    {
        for (SemaGeneric::GenericResolvedArg& arg : resolvedArgs)
        {
            if (arg.diagRef.isValid() && !arg.diagAst)
                arg.diagAst = &ast;
        }
    }

    struct GenericCallArgMapping
    {
        SmallVector<SemaGeneric::GenericCallArgEntry> paramArgs;
        SmallVector<SemaGeneric::GenericCallArgEntry> variadicArgs;
    };

    bool canPassAsAlreadyDeducedGenericType(Sema& sema, TypeRef argTypeRef, TypeRef deducedTypeRef)
    {
        const TypeInfo& argType     = sema.typeMgr().get(argTypeRef);
        const TypeInfo& deducedType = sema.typeMgr().get(deducedTypeRef);
        if (!argType.isScalarNumeric() || !deducedType.isScalarNumeric())
            return false;

        CastRequest castRequest(CastKind::Parameter);
        return Cast::castAllowed(sema, castRequest, argTypeRef, deducedTypeRef) == Result::Continue;
    }

    bool bindGenericTypeParamImpl(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, IdentifierRef idRef, AstNodeRef exprRef, uint32_t callArgIndex, TypeRef typeRef, CastFailure* outFailure, DeductionMode mode)
    {
        for (size_t i = 0; i < params.size(); ++i)
        {
            if (params[i].kind != SemaGeneric::GenericParamKind::Type || params[i].idRef != idRef)
                continue;

            SemaGeneric::GenericResolvedArg& arg = resolvedArgs[i];
            if (!arg.present)
            {
                arg.present      = true;
                arg.diagRef      = exprRef;
                arg.typeRef      = typeRef;
                arg.callArgIndex = callArgIndex;

                return true;
            }

            if (mode == DeductionMode::MissingOnly)
                return true;

            if (arg.typeRef == typeRef)
                return true;

            const TypeInfo& previousType = sema.typeMgr().get(arg.typeRef);
            const TypeInfo& newType      = sema.typeMgr().get(typeRef);
            if (previousType.isScalarUnsized() && !newType.isScalarUnsized())
            {
                arg.typeRef = typeRef;
                return true;
            }

            if (!previousType.isScalarUnsized() && newType.isScalarUnsized())
                return true;

            if (canPassAsAlreadyDeducedGenericType(sema, typeRef, arg.typeRef))
                return true;

            if (outFailure)
                setGenericTypeDeductionFailure(sema, *outFailure, idRef, arg, exprRef, typeRef);

            return false;
        }

        return true;
    }

    bool bindGenericValueParamImpl(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, IdentifierRef idRef, AstNodeRef exprRef, uint32_t callArgIndex, ConstantRef cstRef, TypeRef typeRef, CastFailure* outFailure, DeductionMode mode)
    {
        for (size_t i = 0; i < params.size(); ++i)
        {
            if (params[i].kind != SemaGeneric::GenericParamKind::Value || params[i].idRef != idRef)
                continue;

            SemaGeneric::GenericResolvedArg& arg = resolvedArgs[i];
            if (!arg.present)
            {
                arg.present      = true;
                arg.diagRef      = exprRef;
                arg.typeRef      = typeRef;
                arg.cstRef       = cstRef;
                arg.callArgIndex = callArgIndex;

                return true;
            }

            if (mode == DeductionMode::MissingOnly)
                return true;

            if (arg.cstRef == cstRef)
                return true;

            if (outFailure)
                setGenericValueDeductionFailure(sema, *outFailure, idRef, arg, exprRef, cstRef);

            return false;
        }

        return true;
    }

    Result tryGetStructPatternGenericArgs(Sema& sema, AstNodeRef identRef, const SymbolStruct*& outGenericRoot, IdentifierRef& outGenericRootIdRef, SmallVector<AstNodeRef>& outGenericArgs, bool& outFound)
    {
        outFound            = false;
        outGenericRoot      = nullptr;
        outGenericRootIdRef = IdentifierRef::invalid();

        if (identRef.isInvalid())
            return Result::Continue;

        bool qualified = false;
        while (const auto* member = sema.node(identRef).safeCast<AstMemberAccessExpr>())
        {
            qualified = true;
            identRef  = member->nodeRightRef;
        }

        AstNodeRef     exprRef   = AstNodeRef::invalid();
        const AstNode& identNode = sema.node(identRef);
        if (const auto* quotedExpr = identNode.safeCast<AstQuotedExpr>())
        {
            exprRef = quotedExpr->nodeExprRef;
            SemaGeneric::appendExplicitGenericArgs(*quotedExpr, outGenericArgs);
        }
        else if (const auto* genericArgList = identNode.safeCast<AstGenericArgListExpr>())
        {
            exprRef = genericArgList->nodeExprRef;
            SemaGeneric::appendExplicitGenericArgs(sema.ast(), *genericArgList, outGenericArgs);
        }
        else
        {
            return Result::Continue;
        }

        if (const auto* ident = sema.node(exprRef).safeCast<AstIdentifier>())
            outGenericRootIdRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());

        const SemaNodeView baseView(sema, exprRef, SemaNodeViewPartE::Symbol, SemaNodeViewResolveE::Stored);
        for (auto* sym : baseView.symbols())
        {
            if (!sym || !sym->isStruct())
                continue;

            auto& symStruct = sym->cast<SymbolStruct>();
            if (!symStruct.isGenericRoot())
                continue;

            outGenericRoot      = &symStruct;
            outGenericRootIdRef = symStruct.idRef();
            break;
        }

        // A qualified member is not a lexical name in the declaration's enclosing scope. The
        // instantiated parameter type checks the namespace after its arguments have been deduced.
        if (!qualified && !outGenericRoot && outGenericRootIdRef.isValid())
        {
            MatchContext lookUpCxt;
            lookUpCxt.codeRef = sema.node(exprRef).codeRef();
            SWC_RESULT(Match::match(sema, lookUpCxt, outGenericRootIdRef));

            for (const Symbol* sym : lookUpCxt.symbols())
            {
                if (!sym || !sym->isStruct())
                    continue;

                const auto& symStruct = sym->cast<SymbolStruct>();
                if (!symStruct.isGenericRoot())
                    continue;

                outGenericRoot      = &symStruct;
                outGenericRootIdRef = symStruct.idRef();
                break;
            }
        }

        outFound = outGenericRoot != nullptr || outGenericRootIdRef.isValid();
        return Result::Continue;
    }

    Result deduceFromValuePattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, AstNodeRef patternRef, ConstantRef cstRef, TypeRef typeRef, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode)
    {
        if (patternRef.isInvalid() || !cstRef.isValid())
            return Result::Continue;

        const AstNode& patternNode = sema.node(patternRef);
        if (const auto* ident = patternNode.safeCast<AstIdentifier>())
        {
            const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
            if (!bindGenericValueParamImpl(sema, params, resolvedArgs, idRef, argExprRef, callArgIndex, cstRef, typeRef, outFailure, mode))
                return Result::Error;

            return Result::Continue;
        }

        const SemaNodeView patternView = sema.viewNodeTypeConstant(patternRef);
        if (patternView.cstRef().isValid())
            return patternView.cstRef() == cstRef ? Result::Continue : Result::Error;

        return Result::Continue;
    }

    bool buildAggregateFieldOrder(std::span<const SemaGeneric::GenericFunctionParamDesc> patternFields, const auto& actualAggregate, SmallVector<size_t>& outOrder, bool allowPartial = false)
    {
        if (actualAggregate.types.size() > patternFields.size())
            return false;

        if (!allowPartial && patternFields.size() != actualAggregate.types.size())
            return false;

        // Named aggregate fields are matched first, then unnamed entries fill the
        // remaining pattern slots in order. This mirrors initializer semantics and lets
        // partially named aggregate literals participate in generic deduction.
        outOrder.resize(patternFields.size(), SIZE_MAX);

        for (size_t actualIndex = 0; actualIndex < actualAggregate.types.size(); ++actualIndex)
        {
            const IdentifierRef actualIdRef = actualIndex < actualAggregate.names.size() ? actualAggregate.names[actualIndex] : IdentifierRef::invalid();
            if (!actualIdRef.isValid())
                continue;

            size_t patternIndex = 0;
            for (; patternIndex < patternFields.size(); ++patternIndex)
            {
                if (patternFields[patternIndex].idRef == actualIdRef)
                    break;
            }

            if (patternIndex == patternFields.size() || outOrder[patternIndex] != SIZE_MAX)
                return false;

            outOrder[patternIndex] = actualIndex;
        }

        size_t nextUnnamedActualIndex = 0;
        for (size_t patternIndex = 0; patternIndex < patternFields.size(); ++patternIndex)
        {
            if (outOrder[patternIndex] != SIZE_MAX)
                continue;

            while (nextUnnamedActualIndex < actualAggregate.types.size())
            {
                const IdentifierRef actualIdRef = nextUnnamedActualIndex < actualAggregate.names.size() ? actualAggregate.names[nextUnnamedActualIndex] : IdentifierRef::invalid();
                if (!actualIdRef.isValid())
                    break;

                ++nextUnnamedActualIndex;
            }

            if (nextUnnamedActualIndex == actualAggregate.types.size())
            {
                if (allowPartial)
                    break;

                return false;
            }

            outOrder[patternIndex] = nextUnnamedActualIndex;
            ++nextUnnamedActualIndex;
        }

        return true;
    }

    void collectStructFieldDescs(Sema& sema, const SymbolStruct& root, const AstNode& declNode, SmallVector<SemaGeneric::GenericFunctionParamDesc>& outFields)
    {
        const auto& symbolFields = root.fields();
        if (!symbolFields.empty())
        {
            outFields.reserve(symbolFields.size());
            for (const SymbolVariable* symField : symbolFields)
            {
                if (!symField || !symField->decl())
                    continue;

                if (const auto* varDecl = symField->decl()->safeCast<AstSingleVarDecl>())
                {
                    SemaGeneric::GenericFunctionParamDesc desc;
                    desc.idRef           = symField->idRef();
                    desc.typeRef         = varDecl->typeOrInitRef();
                    desc.defaultRef      = varDecl->nodeInitRef;
                    desc.isVariadic      = SemaHelpers::isVariadicTypeRefOrAlias(sema, symField->typeRef()) || SemaHelpers::isVariadicTypeNode(sema, desc.typeRef);
                    desc.hasExplicitType = varDecl->nodeTypeRef.isValid();

                    outFields.push_back(desc);
                }
            }

            if (!outFields.empty())
                return;
        }

        const AstNodeRef bodyRef = genericStructBodyRef(declNode);
        if (bodyRef.isInvalid())
            return;

        SmallVector<AstNodeRef> fields;
        sema.node(bodyRef).collectChildrenFromAst(fields, sema.ast());
        outFields.reserve(fields.size());

        for (const AstNodeRef fieldRef : fields)
            appendFunctionParamDesc(sema, fieldRef, outFields);
    }

    Result deduceFromAggregateStructPattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, const AstNamedType& namedType, const TypeInfo& argType, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode)
    {
        if (!argType.isAggregateStruct())
            return Result::Continue;

        // Aggregate literals do not carry a concrete generic instance yet. Deduce through
        // the generic root declaration field-by-field, then map the root deductions back
        // onto the explicit generic arguments written in the call pattern.
        const SymbolStruct*     patternRoot      = nullptr;
        IdentifierRef           patternRootIdRef = IdentifierRef::invalid();
        SmallVector<AstNodeRef> patternArgs;
        bool                    hasPattern = false;
        SWC_RESULT(tryGetStructPatternGenericArgs(sema, namedType.nodeIdentRef, patternRoot, patternRootIdRef, patternArgs, hasPattern));

        if (!hasPattern || !patternRoot)
            return Result::Continue;

        const auto* rootDecl = genericStructDeclNode(*patternRoot);
        if (!rootDecl)
            return Result::Continue;

        std::unique_ptr<Sema> rootSemaHolder;
        Sema*                 rootSema = SemaDeclHelpers::tryCreateForSymbol(sema, *patternRoot, rootSemaHolder);
        if (!rootSema)
            rootSema = &sema;

        SmallVector<SemaGeneric::GenericParamDesc> rootParams;

        const SpanRef rootParamSpan = genericStructParamSpan(*rootDecl);
        SemaGeneric::appendGenericParams(*rootSema, *rootDecl, rootParamSpan, rootParams);
        if (rootParams.size() != patternArgs.size())
            return Result::Continue;

        SmallVector<SemaGeneric::GenericFunctionParamDesc> rootFields;
        collectStructFieldDescs(*rootSema, *patternRoot, *rootDecl, rootFields);

        const auto&         actualAggregate = argType.payloadAggregate();
        SmallVector<size_t> actualFieldOrder;
        if (!buildAggregateFieldOrder(rootFields.span(), actualAggregate, actualFieldOrder, patternRoot->isUnion()))
            return Result::Continue;

        SmallVector<SemaGeneric::GenericResolvedArg> rootResolvedArgs(rootParams.size());
        CastFailure                                  trialFailure{};

        for (size_t i = 0; i < rootFields.size(); ++i)
        {
            if (rootFields[i].typeRef.isInvalid())
                return Result::Continue;

            const size_t actualFieldIndex = actualFieldOrder[i];
            if (actualFieldIndex == SIZE_MAX)
                continue;

            const Result fieldResult = deduceFromTypePattern(*rootSema, rootParams.span(), rootResolvedArgs.span(), rootFields[i].typeRef, actualAggregate.types[actualFieldIndex], argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
            if (fieldResult == Result::Pause)
                return Result::Pause;

            if (fieldResult == Result::Error)
                return Result::Continue;
        }

        SmallVector<SemaGeneric::GenericResolvedArg> trialResolvedArgs;
        trialResolvedArgs.assign(resolvedArgs.begin(), resolvedArgs.end());

        for (size_t i = 0; i < rootResolvedArgs.size(); ++i)
        {
            const auto& rootArg = rootResolvedArgs[i];
            if (!rootArg.present)
                continue;

            auto result = Result::Continue;
            if (rootParams[i].kind == SemaGeneric::GenericParamKind::Value && rootArg.cstRef.isValid())
                result = deduceFromValuePattern(sema, params, trialResolvedArgs.span(), patternArgs[i], rootArg.cstRef, rootArg.typeRef, argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
            else if (rootArg.typeRef.isValid())
                result = deduceFromTypePattern(sema, params, trialResolvedArgs.span(), patternArgs[i], rootArg.typeRef, argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);

            if (result == Result::Pause)
                return Result::Pause;

            if (result == Result::Error)
                return Result::Continue;
        }

        std::ranges::copy(trialResolvedArgs, resolvedArgs.begin());
        return Result::Continue;
    }

    Result deduceFromStructPattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, const AstNamedType& namedType, const TypeInfo& argType, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode)
    {
        if (argType.isAggregateStruct())
            return deduceFromAggregateStructPattern(sema, params, resolvedArgs, namedType, argType, argExprRef, callArgIndex, outFailure, mode);

        if (!argType.isStruct())
            return Result::Continue;

        const SymbolStruct& argStruct = argType.payloadSymStruct();
        if (!argStruct.isGenericInstance())
            return Result::Continue;

        const SymbolStruct*     patternRoot      = nullptr;
        IdentifierRef           patternRootIdRef = IdentifierRef::invalid();
        SmallVector<AstNodeRef> patternArgs;
        bool                    hasPattern = false;
        SWC_RESULT(tryGetStructPatternGenericArgs(sema, namedType.nodeIdentRef, patternRoot, patternRootIdRef, patternArgs, hasPattern));
        if (!hasPattern)
            return Result::Continue;

        const SymbolStruct* actualRoot = argStruct.genericRootSym();
        if (!actualRoot)
            return Result::Continue;

        if (patternRoot && actualRoot != patternRoot)
            return Result::Continue;

        if (!patternRoot && (!patternRootIdRef.isValid() || actualRoot->idRef() != patternRootIdRef))
            return Result::Continue;

        SmallVector<GenericInstanceKey> actualArgs;
        if (!argStruct.tryGetGenericInstanceArgs(actualArgs))
            return Result::Continue;

        if (patternArgs.size() != actualArgs.size())
            return Result::Continue;

        SmallVector<SemaGeneric::GenericResolvedArg> trialResolvedArgs;
        trialResolvedArgs.assign(resolvedArgs.begin(), resolvedArgs.end());
        CastFailure trialFailure{};

        for (size_t i = 0; i < actualArgs.size(); ++i)
        {
            auto result = Result::Continue;
            if (actualArgs[i].typeRef.isValid())
                result = deduceFromTypePattern(sema, params, trialResolvedArgs.span(), patternArgs[i], actualArgs[i].typeRef, argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
            else if (actualArgs[i].cstRef.isValid())
                result = deduceFromValuePattern(sema, params, trialResolvedArgs.span(), patternArgs[i], actualArgs[i].cstRef, actualArgs[i].typeRef, argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);

            if (result == Result::Pause)
                return Result::Pause;

            if (result == Result::Error)
                return Result::Continue;
        }

        std::ranges::copy(trialResolvedArgs, resolvedArgs.begin());
        return Result::Continue;
    }

    Result deduceFromFunctionPattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, const AstLambdaType& lambdaType, const TypeInfo& argType, AstNodeRef argExprRef, uint32_t callArgIndex, const CastFailure* outFailure, DeductionMode mode)
    {
        if (!argType.isFunction())
            return Result::Continue;

        const SymbolFunction& argFunction = argType.payloadSymFunction();

        SmallVector<AstNodeRef> patternParams;
        sema.ast().appendNodes(patternParams, lambdaType.spanParamsRef);

        const auto& argParams = argFunction.parameters();
        if (patternParams.size() != argParams.size())
            return Result::Continue;

        SmallVector<SemaGeneric::GenericResolvedArg> trialResolvedArgs;
        trialResolvedArgs.assign(resolvedArgs.begin(), resolvedArgs.end());
        CastFailure trialFailure{};

        for (size_t i = 0; i < patternParams.size(); ++i)
        {
            const AstLambdaParam& patternParam = sema.node(patternParams[i]).cast<AstLambdaParam>();
            if (patternParam.nodeTypeRef.isInvalid())
                continue;

            const Result paramResult = deduceFromTypePattern(sema, params, trialResolvedArgs.span(), patternParam.nodeTypeRef, argParams[i]->typeRef(), argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
            if (paramResult == Result::Pause)
                return Result::Pause;

            if (paramResult == Result::Error)
                return Result::Continue;
        }

        if (lambdaType.nodeReturnTypeRef.isValid())
        {
            const Result returnResult = deduceFromTypePattern(sema, params, trialResolvedArgs.span(), lambdaType.nodeReturnTypeRef, argFunction.returnTypeRef(), argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
            if (returnResult == Result::Pause)
                return Result::Pause;

            if (returnResult == Result::Error)
                return Result::Continue;
        }

        std::ranges::copy(trialResolvedArgs, resolvedArgs.begin());
        return Result::Continue;
    }

    void collectAnonymousAggregateFieldDescs(Sema& sema, AstNodeRef patternRef, SmallVector<SemaGeneric::GenericFunctionParamDesc>& outFields)
    {
        AstNodeRef     bodyRef     = AstNodeRef::invalid();
        const AstNode& patternNode = sema.node(patternRef);
        if (const auto* structDecl = patternNode.safeCast<AstAnonymousStructDecl>())
            bodyRef = structDecl->nodeBodyRef;
        else if (const auto* unionDecl = patternNode.safeCast<AstAnonymousUnionDecl>())
            bodyRef = unionDecl->nodeBodyRef;

        if (bodyRef.isInvalid())
            return;

        const auto& body = sema.node(bodyRef).cast<AstAggregateBody>();
        if (!sema.ast().hasSpan(body.spanChildrenRef))
            return;

        const auto fields = sema.ast().nodeSpan(body.spanChildrenRef);
        auto       chunk  = fields.chunksBegin();
        outFields.reserve(chunk.total);
        for (; chunk != fields.chunksEnd(); ++chunk)
        {
            for (const AstNodeRef fieldRef : std::span(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count))
                appendFunctionParamDesc(sema, fieldRef, outFields);
        }
    }

    Result deduceFromAnonymousStructPattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, AstNodeRef patternRef, const TypeInfo& argType, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode)
    {
        SmallVector<SemaGeneric::GenericFunctionParamDesc> patternFields;
        collectAnonymousAggregateFieldDescs(sema, patternRef, patternFields);
        if (patternFields.empty())
            return Result::Continue;

        if (argType.isStruct())
        {
            SWC_RESULT(sema.waitSemaCompleted(&argType, argExprRef));
            const auto& actualFields = argType.payloadSymStruct().fields();
            if (patternFields.size() != actualFields.size())
                return Result::Continue;

            SmallVector<SemaGeneric::GenericResolvedArg> trialResolvedArgs;
            trialResolvedArgs.assign(resolvedArgs.begin(), resolvedArgs.end());
            CastFailure trialFailure{};

            for (size_t i = 0; i < patternFields.size(); ++i)
            {
                const SymbolVariable* actualField = actualFields[i];
                if (!actualField || patternFields[i].idRef != actualField->idRef() || patternFields[i].typeRef.isInvalid())
                    return Result::Continue;

                const Result fieldResult = deduceFromTypePattern(sema, params, trialResolvedArgs.span(), patternFields[i].typeRef, actualField->typeRef(), argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
                if (fieldResult == Result::Pause)
                    return Result::Pause;

                if (fieldResult == Result::Error)
                    return Result::Continue;
            }

            std::ranges::copy(trialResolvedArgs, resolvedArgs.begin());
            return Result::Continue;
        }

        if (!argType.isAggregateStruct())
            return Result::Continue;

        const auto&         actualAggregate = argType.payloadAggregate();
        SmallVector<size_t> actualFieldOrder;
        const bool          allowPartial = sema.node(patternRef).is(AstNodeId::AnonymousUnionDecl);
        if (!buildAggregateFieldOrder(patternFields.span(), actualAggregate, actualFieldOrder, allowPartial))
            return Result::Continue;

        SmallVector<SemaGeneric::GenericResolvedArg> trialResolvedArgs;
        trialResolvedArgs.assign(resolvedArgs.begin(), resolvedArgs.end());
        CastFailure trialFailure{};

        for (size_t i = 0; i < patternFields.size(); ++i)
        {
            if (patternFields[i].typeRef.isInvalid())
                return Result::Continue;

            const size_t actualFieldIndex = actualFieldOrder[i];
            if (actualFieldIndex == SIZE_MAX)
                continue;

            const Result fieldResult = deduceFromTypePattern(sema, params, trialResolvedArgs.span(), patternFields[i].typeRef, actualAggregate.types[actualFieldIndex], argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
            if (fieldResult == Result::Pause)
                return Result::Pause;

            if (fieldResult == Result::Error)
                return Result::Continue;
        }

        std::ranges::copy(trialResolvedArgs, resolvedArgs.begin());
        return Result::Continue;
    }

    bool tryDeduceAggregateArrayDimension(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, AstNodeRef dimRef, size_t actualSize, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode)
    {
        if (dimRef.isInvalid())
            return true;

        const ConstantRef actualSizeRef = sema.cstMgr().addInt(sema.ctx(), actualSize);
        const AstNode&    dimNode       = sema.node(dimRef);
        if (const auto* ident = dimNode.safeCast<AstIdentifier>())
        {
            const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
            return bindGenericValueParamImpl(sema, params, resolvedArgs, idRef, argExprRef, callArgIndex, actualSizeRef, sema.cstMgr().get(actualSizeRef).typeRef(), outFailure, mode);
        }

        const SemaNodeView dimView = sema.viewNodeTypeConstant(dimRef);
        if (dimView.cstRef().isValid())
            return *dimView.cst() == sema.cstMgr().get(actualSizeRef);

        return true;
    }

    Result deduceFromAggregateArrayPatternRec(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, std::span<const AstNodeRef> dims, size_t dimIndex, AstNodeRef elemPatternRef, const TypeInfo& argType, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode)
    {
        if (!argType.isAggregateArray())
            return Result::Error;

        const auto& aggregate = argType.payloadAggregate();
        if (aggregate.types.empty())
            return Result::Error;

        if (dimIndex < dims.size() && !tryDeduceAggregateArrayDimension(sema, params, resolvedArgs, dims[dimIndex], aggregate.types.size(), argExprRef, callArgIndex, outFailure, mode))
            return Result::Error;

        const bool hasNestedDims     = dimIndex + 1 < dims.size();
        bool       directTypeBinding = false;
        if (!hasNestedDims && elemPatternRef.isValid())
        {
            const AstNode& elemPattern = sema.node(elemPatternRef);
            const auto*    namedType   = elemPattern.safeCast<AstNamedType>();

            directTypeBinding = elemPattern.is(AstNodeId::Identifier) || (namedType && namedType->nodeIdentRef.isValid() && sema.node(namedType->nodeIdentRef).is(AstNodeId::Identifier));
        }

        TypeRef previousTypeRef = TypeRef::invalid();
        for (const TypeRef elemTypeRef : aggregate.types)
        {
            if (hasNestedDims)
            {
                const TypeInfo& elemType     = sema.typeMgr().get(SemaGeneric::unwrapGenericDeductionType(sema.ctx(), elemTypeRef));
                const Result    nestedResult = deduceFromAggregateArrayPatternRec(sema, params, resolvedArgs, dims, dimIndex + 1, elemPatternRef, elemType, argExprRef, callArgIndex, outFailure, mode);
                if (nestedResult != Result::Continue)
                    return nestedResult;

                continue;
            }

            // A successful direct binding is idempotent for the same type. Composite
            // patterns can roll back a partial deduction, so they must still run again.
            if (directTypeBinding && previousTypeRef.isValid() && elemTypeRef == previousTypeRef)
                continue;

            const Result elemResult = deduceFromTypePattern(sema, params, resolvedArgs, elemPatternRef, elemTypeRef, argExprRef, callArgIndex, outFailure, mode);
            if (elemResult != Result::Continue)
                return elemResult;

            previousTypeRef = elemTypeRef;
        }

        return Result::Continue;
    }

    Result deduceFromAggregateArrayElementsPattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, std::span<const AstNodeRef> dims, AstNodeRef elemPatternRef, const TypeInfo& argType, AstNodeRef argExprRef, uint32_t callArgIndex, const CastFailure* outFailure, DeductionMode mode)
    {
        if (!argType.isAggregateArray())
            return Result::Continue;

        SmallVector<SemaGeneric::GenericResolvedArg> trialResolvedArgs;
        trialResolvedArgs.assign(resolvedArgs.begin(), resolvedArgs.end());
        CastFailure  trialFailure{};
        const Result aggregateResult = deduceFromAggregateArrayPatternRec(sema, params, trialResolvedArgs.span(), dims, 0, elemPatternRef, argType, argExprRef, callArgIndex, outFailure ? &trialFailure : nullptr, mode);
        if (aggregateResult == Result::Pause)
            return Result::Pause;

        if (aggregateResult != Result::Continue)
            return Result::Continue;

        std::ranges::copy(trialResolvedArgs, resolvedArgs.begin());
        return Result::Continue;
    }

    Result deduceFromAggregateArrayPattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, const AstArrayType& arrayType, const TypeInfo& argType, AstNodeRef argExprRef, uint32_t callArgIndex, const CastFailure* outFailure, DeductionMode mode)
    {
        SmallVector<AstNodeRef> dims;
        sema.ast().appendNodes(dims, arrayType.spanDimensionsRef);
        return deduceFromAggregateArrayElementsPattern(sema, params, resolvedArgs, dims.span(), arrayType.nodePointeeTypeRef, argType, argExprRef, callArgIndex, outFailure, mode);
    }

    Result deduceFromTypePattern(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<SemaGeneric::GenericResolvedArg> resolvedArgs, AstNodeRef patternRef, TypeRef rawArgTypeRef, AstNodeRef argExprRef, uint32_t callArgIndex, CastFailure* outFailure, DeductionMode mode)
    {
        if (patternRef.isInvalid() || !rawArgTypeRef.isValid())
            return Result::Continue;

        // Shape mismatches only stop deduction for this overload. Report through
        // outFailure only when deductions conflict on the same generic parameter.
        const AstNode& patternNode = sema.node(patternRef);
        if (const auto* ident = patternNode.safeCast<AstIdentifier>())
        {
            const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
            if (!bindGenericTypeParamImpl(sema, params, resolvedArgs, idRef, argExprRef, callArgIndex, rawArgTypeRef, outFailure, mode))
                return Result::Error;

            return Result::Continue;
        }

        const auto* namedType = patternNode.safeCast<AstNamedType>();
        if (namedType)
        {
            const AstNode& identNode = sema.node(namedType->nodeIdentRef);
            if (const auto* ident = identNode.safeCast<AstIdentifier>())
            {
                const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
                if (!bindGenericTypeParamImpl(sema, params, resolvedArgs, idRef, argExprRef, callArgIndex, rawArgTypeRef, outFailure, mode))
                    return Result::Error;

                return Result::Continue;
            }
        }

        const TypeRef      argTypeRef = SemaGeneric::unwrapGenericDeductionType(sema.ctx(), rawArgTypeRef);
        const TypeInfo&    argType    = sema.typeMgr().get(argTypeRef);
        const TaskContext& ctx        = sema.ctx();

        if (namedType)
        {
            return deduceFromStructPattern(sema, params, resolvedArgs, *namedType, argType, argExprRef, callArgIndex, outFailure, mode);
        }

        if (const auto* lambdaType = patternNode.safeCast<AstLambdaType>())
            return deduceFromFunctionPattern(sema, params, resolvedArgs, *lambdaType, argType, argExprRef, callArgIndex, outFailure, mode);

        if (const auto* codeType = patternNode.safeCast<AstCodeType>())
        {
            if (!argType.isCodeBlock())
                return Result::Continue;

            return deduceFromTypePattern(sema, params, resolvedArgs, codeType->nodeTypeRef, argType.payloadTypeRef(), argExprRef, callArgIndex, outFailure, mode);
        }

        if (patternNode.is(AstNodeId::AnonymousStructDecl) || patternNode.is(AstNodeId::AnonymousUnionDecl))
            return deduceFromAnonymousStructPattern(sema, params, resolvedArgs, patternRef, argType, argExprRef, callArgIndex, outFailure, mode);

        if (const auto* arrayType = patternNode.safeCast<AstArrayType>())
        {
            if (argType.isAggregateArray())
                return deduceFromAggregateArrayPattern(sema, params, resolvedArgs, *arrayType, argType, argExprRef, callArgIndex, outFailure, mode);

            if (!argType.isArray())
                return Result::Continue;

            // Multi-dimensional concrete arrays can be represented either as one array
            // type with several dimensions or as nested array element types. Flatten both
            // sides before binding dimension value parameters.
            SmallVector<AstNodeRef> dims;
            sema.ast().appendNodes(dims, arrayType->spanDimensionsRef);

            SmallVector<uint64_t> actualDims;
            TypeRef               actualElemTypeRef = argTypeRef;
            collectConcreteArrayShape(sema.typeMgr(), argTypeRef, actualDims, actualElemTypeRef);
            if (arrayType->spanDimensionsRef.isValid() && dims.size() == actualDims.size())
            {
                for (size_t i = 0; i < dims.size(); ++i)
                {
                    const AstNode& dimNode = sema.node(dims[i]);
                    if (const auto* ident = dimNode.safeCast<AstIdentifier>())
                    {
                        const IdentifierRef idRef  = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
                        const ConstantRef   cstRef = sema.cstMgr().addInt(ctx, actualDims[i]);
                        if (!bindGenericValueParamImpl(sema, params, resolvedArgs, idRef, argExprRef, callArgIndex, cstRef, sema.cstMgr().get(cstRef).typeRef(), outFailure, mode))
                            return Result::Error;
                    }
                }

                return deduceFromTypePattern(sema, params, resolvedArgs, arrayType->nodePointeeTypeRef, actualElemTypeRef, argExprRef, callArgIndex, outFailure, mode);
            }

            const auto& argDims = argType.payloadArrayDims();
            if (arrayType->spanDimensionsRef.isValid() && dims.size() != argDims.size())
                return Result::Continue;

            for (size_t i = 0; i < dims.size(); ++i)
            {
                const AstNode& dimNode = sema.node(dims[i]);
                if (const auto* ident = dimNode.safeCast<AstIdentifier>())
                {
                    const IdentifierRef idRef  = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
                    const ConstantRef   cstRef = sema.cstMgr().addInt(ctx, argDims[i]);
                    if (!bindGenericValueParamImpl(sema, params, resolvedArgs, idRef, argExprRef, callArgIndex, cstRef, sema.cstMgr().get(cstRef).typeRef(), outFailure, mode))
                        return Result::Error;
                }
            }

            return deduceFromTypePattern(sema, params, resolvedArgs, arrayType->nodePointeeTypeRef, argType.payloadArrayElemTypeRef(), argExprRef, callArgIndex, outFailure, mode);
        }

        if (const auto* sliceType = patternNode.safeCast<AstSliceType>())
        {
            if (argType.isAggregateArray())
                return deduceFromAggregateArrayElementsPattern(sema, params, resolvedArgs, {}, sliceType->nodePointeeTypeRef, argType, argExprRef, callArgIndex, outFailure, mode);

            if (argType.isArray())
                return deduceFromTypePattern(sema, params, resolvedArgs, sliceType->nodePointeeTypeRef, sema.typeMgr().arrayElementTypeRef(argType), argExprRef, callArgIndex, outFailure, mode);

            if (argType.isString())
                return deduceFromTypePattern(sema, params, resolvedArgs, sliceType->nodePointeeTypeRef, sema.typeMgr().typeU8(), argExprRef, callArgIndex, outFailure, mode);

            if (!argType.isSlice())
                return Result::Continue;

            return deduceFromTypePattern(sema, params, resolvedArgs, sliceType->nodePointeeTypeRef, argType.payloadTypeRef(), argExprRef, callArgIndex, outFailure, mode);
        }

        if (const auto* moveRefType = patternNode.safeCast<AstMoveRefType>())
        {
            if (!argType.isMoveReference())
                return Result::Continue;

            return deduceFromTypePattern(sema, params, resolvedArgs, moveRefType->nodePointeeTypeRef, argType.payloadTypeRef(), argExprRef, callArgIndex, outFailure, mode);
        }

        if (const auto* valuePtrType = patternNode.safeCast<AstValuePointerType>())
        {
            if (!argType.isAnyPointer())
                return Result::Continue;

            return deduceFromTypePattern(sema, params, resolvedArgs, valuePtrType->nodePointeeTypeRef, argType.payloadTypeRef(), argExprRef, callArgIndex, outFailure, mode);
        }

        if (const auto* blockPtrType = patternNode.safeCast<AstBlockPointerType>())
        {
            if (!argType.isAnyPointer())
                return Result::Continue;

            return deduceFromTypePattern(sema, params, resolvedArgs, blockPtrType->nodePointeeTypeRef, argType.payloadTypeRef(), argExprRef, callArgIndex, outFailure, mode);
        }

        if (const auto* qualifiedType = patternNode.safeCast<AstQualifiedType>())
            return deduceFromTypePattern(sema, params, resolvedArgs, qualifiedType->nodeTypeRef, rawArgTypeRef, argExprRef, callArgIndex, outFailure, mode);

        if (const auto* variadicType = patternNode.safeCast<AstTypedVariadicType>())
        {
            if (!argType.isTypedVariadic())
                return Result::Continue;

            return deduceFromTypePattern(sema, params, resolvedArgs, variadicType->nodeTypeRef, argType.payloadTypeRef(), argExprRef, callArgIndex, outFailure, mode);
        }

        return Result::Continue;
    }

    void collectFunctionParamDescsImpl(Sema& sema, const SymbolFunction& root, const AstFunctionDecl& decl, SmallVector<SemaGeneric::GenericFunctionParamDesc>& outParams)
    {
        SmallVector<SemaGeneric::GenericFunctionParamDesc> symbolParamDescs;

        const auto& symbolParams = root.parameters();
        if (!symbolParams.empty())
        {
            symbolParamDescs.reserve(symbolParams.size());
            for (const SymbolVariable* symParam : symbolParams)
            {
                if (!symParam || !symParam->decl())
                    continue;

                const AstNode* paramNode = symParam->decl();
                if (paramNode->is(AstNodeId::SingleVarDecl))
                {
                    const auto& varDecl = paramNode->cast<AstSingleVarDecl>();

                    SemaGeneric::GenericFunctionParamDesc desc;
                    desc.idRef           = symParam->idRef();
                    desc.typeRef         = varDecl.typeOrInitRef();
                    desc.resolvedTypeRef = symParam->typeRef().isValid() ? symParam->typeRef() : SemaHelpers::structuralTypeRefFromTypeNode(sema, desc.typeRef);
                    desc.defaultRef      = varDecl.nodeInitRef;
                    desc.isVariadic      = SemaHelpers::isVariadicTypeRefOrAlias(sema, symParam->typeRef()) || SemaHelpers::isVariadicTypeNode(sema, desc.typeRef);
                    desc.hasExplicitType = varDecl.nodeTypeRef.isValid();

                    symbolParamDescs.push_back(desc);
                }
                else if (paramNode->is(AstNodeId::FunctionParamMe))
                {
                    SemaGeneric::GenericFunctionParamDesc desc;
                    desc.idRef      = sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
                    desc.isVariadic = false;

                    symbolParamDescs.push_back(desc);
                }
            }
        }

        if (decl.nodeParamsRef.isInvalid())
        {
            outParams = std::move(symbolParamDescs);
            return;
        }

        SmallVector<AstNodeRef> params;

        SmallVector<SemaGeneric::GenericFunctionParamDesc> declaredParamDescs;
        appendFunctionParamNodes(sema, decl.nodeParamsRef, params);
        declaredParamDescs.reserve(params.size());

        for (const AstNodeRef paramRef : params)
            appendFunctionParamDesc(sema, paramRef, declaredParamDescs);

        if (declaredParamDescs.empty())
        {
            outParams = std::move(symbolParamDescs);
            return;
        }

        outParams.reserve(std::max(declaredParamDescs.size(), symbolParamDescs.size()));

        size_t              symbolIndex = 0;
        const IdentifierRef meId        = sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
        if (root.isMethod() && declaredParamDescs.front().idRef != meId)
        {
            // Function declarations omit the implicit receiver, but UFCS/method call shape
            // consumers still need that leading slot to keep positional and named arguments aligned.
            if (!symbolParamDescs.empty() && symbolParamDescs.front().idRef == meId)
            {
                outParams.push_back(symbolParamDescs.front());
                symbolIndex = 1;
            }
            else
            {
                SemaGeneric::GenericFunctionParamDesc desc;
                desc.idRef = meId;
                outParams.push_back(desc);
            }
        }

        for (auto desc : declaredParamDescs)
        {
            if (symbolIndex < symbolParamDescs.size() && symbolParamDescs[symbolIndex].idRef == desc.idRef)
            {
                if (!desc.resolvedTypeRef.isValid())
                    desc.resolvedTypeRef = symbolParamDescs[symbolIndex].resolvedTypeRef;

                desc.isVariadic = desc.isVariadic || symbolParamDescs[symbolIndex].isVariadic;
                ++symbolIndex;
            }

            outParams.push_back(desc);
        }
    }

    AstNodeRef typedVariadicElementTypeRef(Sema& sema, AstNodeRef typeRef)
    {
        if (typeRef.isInvalid())
            return AstNodeRef::invalid();

        if (const auto* variadicType = sema.node(typeRef).safeCast<AstTypedVariadicType>())
            return variadicType->nodeTypeRef;

        return AstNodeRef::invalid();
    }

    Result resolveCallArgTypeForGenericDeduction(Sema& sema, TypeRef& outTypeRef, AstNodeRef valueArgRef)
    {
        SemaNodeView argView = sema.viewNodeTypeConstant(valueArgRef);
        outTypeRef           = argView.typeRef();
        if (!argView.cstRef().isValid())
            return Result::Continue;

        if (!outTypeRef.isValid())
            outTypeRef = argView.cst()->typeRef();

        if (!outTypeRef.isValid())
        {
            ConstantRef newCstRef = ConstantRef::invalid();
            SWC_RESULT(Cast::concretizeConstant(sema, newCstRef, valueArgRef, argView.cstRef(), TypeInfo::Sign::Unknown));

            if (!newCstRef.isValid())
                return Result::Continue;

            sema.setConstant(valueArgRef, newCstRef);
            argView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            outTypeRef = argView.typeRef();
        }

        if (outTypeRef.isValid())
        {
            const TypeInfo& argType = sema.typeMgr().get(outTypeRef);
            if (argType.isIntUnsized())
            {
                ConstantRef newCstRef = ConstantRef::invalid();
                SWC_RESULT(Cast::concretizeConstant(sema, newCstRef, valueArgRef, argView.cstRef(), TypeInfo::Sign::Unknown));

                if (newCstRef.isValid())
                {
                    sema.setConstant(valueArgRef, newCstRef);
                    outTypeRef = sema.cstMgr().get(newCstRef).typeRef();
                }
            }
        }

        if (outTypeRef.isValid())
            outTypeRef = SemaHelpers::deduceConcretizedAggregateLiteralType(sema, outTypeRef, argView.cstRef());

        return Result::Continue;
    }

    bool buildGenericCallArgMapping(Sema& sema, std::span<const SemaGeneric::GenericFunctionParamDesc> params, std::span<AstNodeRef> args, AstNodeRef ufcsArg, bool prependUfcsArg, GenericCallArgMapping& outMapping)
    {
        const uint32_t numParams  = static_cast<uint32_t>(params.size());
        const uint32_t paramStart = prependUfcsArg && ufcsArg.isValid() ? 1u : 0u;
        outMapping.paramArgs.resize(numParams);

        if (prependUfcsArg && ufcsArg.isValid() && numParams > 0)
        {
            outMapping.paramArgs[0].argRef                      = ufcsArg;
            outMapping.paramArgs[0].callArgIndex                = 0;
            outMapping.paramArgs[0].allowImplicitAddressBinding = true;
        }

        bool     seenNamed = false;
        uint32_t nextPos   = paramStart;

        Match::NamedArgumentLookup namedParamLookup;

        for (uint32_t userIndex = 0; userIndex < args.size(); ++userIndex)
        {
            const AstNodeRef argRef  = args[userIndex];
            const AstNode&   argNode = sema.node(argRef);

            if (argNode.is(AstNodeId::NamedArgument))
            {
                seenNamed = true;

                const IdentifierRef idRef = sema.idMgr().addIdentifier(sema.ctx(), argNode.codeRef());
                uint32_t            found = 0;
                if (!namedParamLookup.tryFind(found, params, idRef, paramStart) || outMapping.paramArgs[found].argRef.isValid())
                    return false;

                outMapping.paramArgs[found].argRef       = argRef;
                outMapping.paramArgs[found].callArgIndex = SemaGeneric::callArgIndexFromUserIndex(userIndex, ufcsArg, prependUfcsArg);

                continue;
            }

            if (seenNamed)
                return false;

            while (nextPos < numParams && outMapping.paramArgs[nextPos].argRef.isValid())
                ++nextPos;

            if (nextPos >= numParams)
            {
                if (numParams == 0 || !params[numParams - 1].isVariadic)
                    return false;

                outMapping.variadicArgs.push_back({argRef, SemaGeneric::callArgIndexFromUserIndex(userIndex, ufcsArg, prependUfcsArg)});
                continue;
            }

            outMapping.paramArgs[nextPos].argRef       = argRef;
            outMapping.paramArgs[nextPos].callArgIndex = SemaGeneric::callArgIndexFromUserIndex(userIndex, ufcsArg, prependUfcsArg);
            ++nextPos;
        }

        return true;
    }

    Result resolveBoundTypeNode(Sema& sema, const SymbolFunction& function, AstNodeRef sourceRef, std::span<const SemaClone::ParamBinding> bindings, TypeRef& outTypeRef)
    {
        outTypeRef = TypeRef::invalid();

        AstNodeRef clonedTypeRef = AstNodeRef::invalid();
        SWC_RESULT(SemaGeneric::Internal::evalGenericClonedNode(sema, function, sourceRef, bindings, SemaGeneric::Internal::GenericEvalReadyKind::TypeOrSymbol, clonedTypeRef));
        SemaGenericStoredType::resolve(sema, clonedTypeRef, outTypeRef);
        return Result::Continue;
    }

    Result buildPartialLambdaBindingType(Sema& sema, const SymbolFunction& function, const AstLambdaType& lambdaType, std::span<const SemaClone::ParamBinding> bindings, TypeRef& outTypeRef)
    {
        outTypeRef = TypeRef::invalid();

        TaskContext& ctx = sema.ctx();

        auto* symFunc = Symbol::make<SymbolFunction>(ctx, &lambdaType, lambdaType.tokRef(), IdentifierRef::invalid(), SymbolFlagsE::Zero);

        SmallVector<AstNodeRef> params;
        sema.ast().appendNodes(params, lambdaType.spanParamsRef);

        for (const AstNodeRef paramRef : params)
        {
            const AstLambdaParam& param = sema.node(paramRef).cast<AstLambdaParam>();
            if (param.nodeTypeRef.isInvalid())
                return Result::Continue;

            TypeRef paramTypeRef = TypeRef::invalid();
            SWC_RESULT(resolveBoundTypeNode(sema, function, param.nodeTypeRef, bindings, paramTypeRef));
            if (!paramTypeRef.isValid())
                return Result::Continue;

            IdentifierRef idRef = IdentifierRef::invalid();
            if (param.hasFlag(AstLambdaParamFlagsE::Named) && sema.token(param.codeRef()).id != TokenId::KwdUnnamed)
                idRef = sema.idMgr().addIdentifier(ctx, param.codeRef());

            auto* symVar = Symbol::make<SymbolVariable>(ctx, &param, param.tokRef(), idRef, SymbolFlagsE::Zero);
            symVar->setTypeRef(paramTypeRef);
            symFunc->addParameter(symVar);

            if (idRef.isValid())
                symFunc->addSymbol(ctx, symVar, false);
        }

        symFunc->setVariadicParamFlag(ctx);

        const TypeRef returnTypeRef = lambdaType.nodeReturnTypeRef.isValid() ? TypeRef::invalid() : ctx.typeMgr().typeVoid();

        symFunc->setReturnTypeRef(returnTypeRef);
        symFunc->setExtraFlags(lambdaType.flags());

        outTypeRef = sema.typeMgr().addType(TypeInfo::makeFunction(symFunc, TypeInfoFlagsE::Zero));
        symFunc->setTypeRef(outTypeRef);
        symFunc->setDeclared(ctx);
        symFunc->setTyped(ctx);
        symFunc->setSemaCompleted(ctx);

        return Result::Continue;
    }

    // The declared parameters of a generic root, and the call arguments each of them receives.
    struct GenericCallShape
    {
        std::unique_ptr<Sema>                              declSemaHolder;
        Sema*                                              declSema = nullptr; // The declaring context, or the caller's when it is the same.
        SmallVector<SemaGeneric::GenericFunctionParamDesc> params;
        GenericCallArgMapping                              mapping;
    };

    bool buildGenericCallShape(Sema& sema, GenericCallShape& outShape, const SymbolFunction& root, const AstFunctionDecl& decl, std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        outShape.declSema = SemaDeclHelpers::tryCreateForSymbol(sema, root, outShape.declSemaHolder);
        if (!outShape.declSema)
            outShape.declSema = &sema;

        collectFunctionParamDescsImpl(*outShape.declSema, root, decl, outShape.params);

        const bool prependUfcsArg = ufcsArg.isValid() && (!root.isMethod() || genericFunctionParamsExposeReceiver(sema, outShape.params.span()));
        return buildGenericCallArgMapping(sema, outShape.params.span(), args, ufcsArg, prependUfcsArg, outShape.mapping);
    }
}

namespace SemaGeneric::Internal
{
    bool bindGenericTypeParam(Sema& sema, std::span<const GenericParamDesc> params, std::span<GenericResolvedArg> resolvedArgs, IdentifierRef idRef, AstNodeRef exprRef, uint32_t callArgIndex, TypeRef typeRef, CastFailure* outFailure, GenericDeductionMode mode)
    {
        return bindGenericTypeParamImpl(sema, params, resolvedArgs, idRef, exprRef, callArgIndex, typeRef, outFailure, mode);
    }

    bool bindGenericValueParam(Sema& sema, std::span<const GenericParamDesc> params, std::span<GenericResolvedArg> resolvedArgs, IdentifierRef idRef, AstNodeRef exprRef, uint32_t callArgIndex, ConstantRef cstRef, TypeRef typeRef, CastFailure* outFailure, GenericDeductionMode mode)
    {
        return bindGenericValueParamImpl(sema, params, resolvedArgs, idRef, exprRef, callArgIndex, cstRef, typeRef, outFailure, mode);
    }
}

namespace SemaGeneric
{
    void collectFunctionParamDescs(Sema& sema, const SymbolFunction& function, SmallVector<GenericFunctionParamDesc>& outParams)
    {
        const auto* decl = function.declAs<AstFunctionDecl>();
        if (!decl)
            return;

        std::unique_ptr<Sema> declSemaHolder;
        Sema*                 declSema = SemaDeclHelpers::tryCreateForSymbol(sema, function, declSemaHolder);
        if (!declSema)
            declSema = &sema;

        collectFunctionParamDescsImpl(*declSema, function, *decl, outParams);
    }

    Result deduceGenericFunctionArgs(Sema& sema, const SymbolFunction& root, std::span<const GenericParamDesc> genericParams, SmallVector<GenericResolvedArg>& ioResolvedArgs, std::span<AstNodeRef> args, AstNodeRef ufcsArg, CastFailure* outFailure, uint32_t* outFailureArgIndex)
    {
        if (outFailure)
            *outFailure = {};
        if (outFailureArgIndex)
            *outFailureArgIndex = UINT32_MAX;

        const auto* decl = root.declAs<AstFunctionDecl>();
        if (!decl)
            return Result::Continue;

        GenericCallShape shape;
        if (!buildGenericCallShape(sema, shape, root, *decl, args, ufcsArg))
            return Result::Continue;

        Sema*       declSema = shape.declSema;
        const auto& params   = shape.params;
        const auto& mapping  = shape.mapping;

        // Deduce from explicit arguments first. Defer any failure diagnostic until
        // overload resolution decides which candidate failure to report.
        for (uint32_t i = 0; i < mapping.paramArgs.size(); ++i)
        {
            const GenericCallArgEntry& entry = mapping.paramArgs[i];
            if (entry.argRef.isInvalid() || params[i].typeRef.isInvalid())
                continue;

            const AstNodeRef valueArgRef = Match::resolveCallArgumentValueRef(sema, entry.argRef);
            TypeRef          argTypeRef  = TypeRef::invalid();
            SWC_RESULT(resolveCallArgTypeForGenericDeduction(sema, argTypeRef, valueArgRef));

            if (!argTypeRef.isValid())
                return Result::Continue;

            AstNodeRef patternRef = params[i].typeRef;
            if (params[i].isVariadic)
            {
                const TypeInfo& argType = sema.typeMgr().get(argTypeRef);
                if (!argType.isTypedVariadic())
                    patternRef = typedVariadicElementTypeRef(*declSema, params[i].typeRef);

                if (patternRef.isInvalid())
                    continue;
            }

            if (entry.allowImplicitAddressBinding)
                patternRef = applyImplicitAddressBindingPattern(*declSema, patternRef, argTypeRef);

            // Braces with positional values or repeated names need a destination struct
            // before they can initialize fields. They cannot deduce a generic parameter.
            const AstNodeRef repeatedRef   = SemaHelpers::repeatedBraceField(sema, valueArgRef);
            const AstNodeRef positionalRef = repeatedRef.isInvalid() ? SemaHelpers::bracePositionalElement(sema, valueArgRef) : AstNodeRef::invalid();
            if ((repeatedRef.isValid() || positionalRef.isValid()) && patternCanDeduceMissingGenericParam(*declSema, genericParams, ioResolvedArgs.span(), patternRef))
            {
                if (outFailure)
                {
                    if (repeatedRef.isValid())
                    {
                        const IdentifierRef name = sema.idMgr().addIdentifier(sema.ctx(), sema.node(repeatedRef).codeRef());
                        outFailure->set(repeatedRef, DiagnosticId::sema_err_record_duplicate_field, argTypeRef, TypeRef::invalid(), sema.idMgr().get(name).name, DiagnosticId::None);
                    }
                    else
                        outFailure->set(positionalRef, DiagnosticId::sema_err_record_needs_field_name, argTypeRef, TypeRef::invalid(), "", DiagnosticId::None);
                }
                if (outFailureArgIndex)
                    *outFailureArgIndex = entry.callArgIndex;

                return Result::Continue;
            }

            const Result paramResult = deduceFromTypePattern(*declSema, genericParams, ioResolvedArgs.span(), patternRef, argTypeRef, valueArgRef, entry.callArgIndex, outFailure, DeductionMode::Normal);
            setDeducedDiagAst(ioResolvedArgs.span(), sema.ast());
            if (paramResult == Result::Pause)
                return Result::Pause;
            if (paramResult == Result::Error)
            {
                if (outFailureArgIndex)
                    *outFailureArgIndex = entry.callArgIndex;

                return Result::Continue;
            }
        }

        if (!params.empty() && params.back().isVariadic)
        {
            const AstNodeRef patternRef = typedVariadicElementTypeRef(*declSema, params.back().typeRef);
            if (patternRef.isValid())
            {
                // Variadic tails deduce against the element pattern, not the packed
                // variadic parameter type that codegen will eventually materialize.
                for (const GenericCallArgEntry& entry : mapping.variadicArgs)
                {
                    const AstNodeRef valueArgRef = Match::resolveCallArgumentValueRef(sema, entry.argRef);
                    TypeRef          argTypeRef  = TypeRef::invalid();
                    SWC_RESULT(resolveCallArgTypeForGenericDeduction(sema, argTypeRef, valueArgRef));

                    if (!argTypeRef.isValid())
                        return Result::Continue;

                    const Result variadicResult = deduceFromTypePattern(*declSema, genericParams, ioResolvedArgs.span(), patternRef, argTypeRef, valueArgRef, entry.callArgIndex, outFailure, DeductionMode::Normal);
                    setDeducedDiagAst(ioResolvedArgs.span(), sema.ast());
                    if (variadicResult == Result::Pause)
                        return Result::Pause;
                    if (variadicResult == Result::Error)
                    {
                        if (outFailureArgIndex)
                            *outFailureArgIndex = entry.callArgIndex;

                        return Result::Continue;
                    }
                }
            }
        }

        // Defaults may fill missing generic parameters, while MissingOnly preserves
        // deductions already fixed by explicit arguments.
        for (uint32_t i = 0; i < mapping.paramArgs.size(); ++i)
        {
            const GenericCallArgEntry& entry = mapping.paramArgs[i];
            if (entry.argRef.isValid() || params[i].typeRef.isInvalid() || params[i].defaultRef.isInvalid() || params[i].isVariadic || !params[i].hasExplicitType)
                continue;

            if (!patternCanDeduceMissingGenericParam(*declSema, genericParams, ioResolvedArgs.span(), params[i].typeRef))
                continue;

            AstNodeRef defaultRef = AstNodeRef::invalid();
            SWC_RESULT(SemaGeneric::evalGenericFunctionParamDefault(*declSema, root, genericParams, ioResolvedArgs.span(), params[i].defaultRef, defaultRef));

            if (defaultRef.isInvalid())
                continue;

            TypeRef defaultTypeRef = TypeRef::invalid();
            SWC_RESULT(resolveCallArgTypeForGenericDeduction(*declSema, defaultTypeRef, defaultRef));

            if (!defaultTypeRef.isValid())
                continue;

            const Result defaultResult = deduceFromTypePattern(*declSema, genericParams, ioResolvedArgs.span(), params[i].typeRef, defaultTypeRef, defaultRef, UINT32_MAX, outFailure, DeductionMode::MissingOnly);
            setDeducedDiagAst(ioResolvedArgs.span(), declSema->ast());
            if (defaultResult == Result::Pause)
                return Result::Pause;
            if (defaultResult == Result::Error)
                return Result::Continue;
        }

        return Result::Continue;
    }

    Result checkErasedCallArgs(Sema& sema, const SymbolFunction& root, std::span<const GenericParamDesc> genericParams, std::span<const GenericResolvedArg> resolvedArgs, std::span<AstNodeRef> args, AstNodeRef ufcsArg, CastFailure* outFailure, uint32_t* outFailureArgIndex, bool& outFits)
    {
        outFits = true;
        if (std::ranges::none_of(genericParams, [](const GenericParamDesc& param) { return param.isErased(); }))
            return Result::Continue;

        const auto* decl = root.declAs<AstFunctionDecl>();
        if (!decl)
            return Result::Continue;

        GenericCallShape shape;
        if (!buildGenericCallShape(sema, shape, root, *decl, args, ufcsArg))
            return Result::Continue;

        Sema*       declSema = shape.declSema;
        const auto& params   = shape.params;
        const auto& mapping  = shape.mapping;

        const Internal::ResolvedGenericBindingSource source{genericParams, resolvedArgs};
        SmallVector<SemaClone::ParamBinding>         bindings;
        Internal::buildPartialGenericContextBindings(sema, root, source, genericParams.size(), bindings);

        for (uint32_t i = 0; i < mapping.paramArgs.size(); ++i)
        {
            const GenericCallArgEntry& entry = mapping.paramArgs[i];
            if (entry.argRef.isInvalid() || entry.allowImplicitAddressBinding || params[i].isVariadic)
                continue;
            if (!typeMentionsErasedParam(*declSema, genericParams, params[i].typeRef))
                continue;

            TypeRef expectedTypeRef = TypeRef::invalid();
            if (const auto* lambdaType = declSema->node(params[i].typeRef).safeCast<AstLambdaType>())
                SWC_RESULT(buildPartialLambdaBindingType(*declSema, root, *lambdaType, bindings.span(), expectedTypeRef));
            else
                SWC_RESULT(resolveBoundTypeNode(*declSema, root, params[i].typeRef, bindings.span(), expectedTypeRef));

            const AstNodeRef valueArgRef = Match::resolveCallArgumentValueRef(sema, entry.argRef);
            TypeRef          argTypeRef  = TypeRef::invalid();
            SWC_RESULT(resolveCallArgTypeForGenericDeduction(sema, argTypeRef, valueArgRef));
            if (!expectedTypeRef.isValid() || !argTypeRef.isValid())
                continue;

            CastRequest castRequest(CastKind::Parameter);
            castRequest.errorNodeRef = valueArgRef;
            castRequest.probing      = true;
            const Result castResult  = Cast::castAllowed(sema, castRequest, argTypeRef, expectedTypeRef);
            if (castResult == Result::Pause)
                return Result::Pause;
            if (castResult == Result::Continue || erasedCallbackAcceptsBase(sema, argTypeRef, expectedTypeRef))
                continue;

            outFits = false;
            if (outFailure)
                *outFailure = castRequest.failure;
            if (outFailureArgIndex)
                *outFailureArgIndex = entry.callArgIndex;
            return Result::Continue;
        }

        return Result::Continue;
    }

    Result resolveFunctionCallParamType(Sema& sema, const SymbolFunction& function, AstNodeRef calleeRef, std::span<AstNodeRef> args, AstNodeRef ufcsArg, AstNodeRef childRef, TypeRef& outTypeRef, bool requireCompleteGenericArgs)
    {
        outTypeRef = TypeRef::invalid();

        const auto* decl = function.declAs<AstFunctionDecl>();
        if (!decl)
            return Result::Continue;

        GenericCallShape shape;
        if (!buildGenericCallShape(sema, shape, function, *decl, args, ufcsArg))
            return Result::Continue;

        Sema*       declSema = shape.declSema;
        const auto& params   = shape.params;
        const auto& mapping  = shape.mapping;

        int32_t paramIndex = -1;
        for (uint32_t i = 0; i < mapping.paramArgs.size(); ++i)
        {
            if (mapping.paramArgs[i].argRef == childRef)
            {
                paramIndex = static_cast<int32_t>(i);
                break;
            }
        }

        if (paramIndex < 0)
            return Result::Continue;

        const GenericFunctionParamDesc& param = params[paramIndex];
        if (param.typeRef.isInvalid())
            return Result::Continue;

        if (!decl->spanGenericParamsRef.isValid() || function.isGenericInstance())
        {
            outTypeRef = declSema->viewType(param.typeRef).typeRef();
            return Result::Continue;
        }

        SmallVector<GenericParamDesc> genericParams;
        appendGenericParams(*declSema, *decl, decl->spanGenericParamsRef, genericParams);
        if (genericParams.empty())
        {
            outTypeRef = declSema->viewType(param.typeRef).typeRef();
            return Result::Continue;
        }

        SmallVector<GenericResolvedArg> resolvedArgs(genericParams.size());
        SmallVector<AstNodeRef>         explicitGenericArgNodes;
        SemaGeneric::appendExplicitGenericArgs(sema.node(calleeRef), sema.ast(), explicitGenericArgNodes);
        if (explicitGenericArgNodes.size() > genericParams.size())
            return Result::Continue;

        for (size_t i = 0; i < explicitGenericArgNodes.size(); ++i)
            SWC_RESULT(resolveExplicitGenericArg(sema, genericParams[i], explicitGenericArgNodes[i], resolvedArgs[i]));

        SWC_RESULT(deduceGenericFunctionArgs(sema, function, genericParams.span(), resolvedArgs, args, ufcsArg));
        if (requireCompleteGenericArgs && hasMissingGenericArgs(resolvedArgs.span()))
            return Result::Continue;

        const Internal::ResolvedGenericBindingSource source{genericParams.span(), resolvedArgs.span()};
        SmallVector<SemaClone::ParamBinding>         bindings;
        Internal::buildPartialGenericContextBindings(sema, function, source, genericParams.size(), bindings);

        if (const auto* lambdaType = declSema->node(param.typeRef).safeCast<AstLambdaType>())
            return buildPartialLambdaBindingType(*declSema, function, *lambdaType, bindings.span(), outTypeRef);

        SWC_RESULT(resolveBoundTypeNode(*declSema, function, param.typeRef, bindings.span(), outTypeRef));
        return Result::Continue;
    }
}

SWC_END_NAMESPACE();

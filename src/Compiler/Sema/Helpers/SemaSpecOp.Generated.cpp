#include "pch.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Lexer/Lexer.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Parser/Parser/Parser.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaJob.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Main/Global.h"
#include "Main/Stats.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    const SymbolFunction* findDeclaredLifecycleMethod(const TaskContext& ctx, const SymbolStruct& ownerStruct, const SpecOpKind kind)
    {
        const std::string_view expectedName = SemaSpecOp::specOpFunctionName(kind);
        for (const SymbolFunction* symFunc : ownerStruct.declaredMethods())
        {
            if (!symFunc || symFunc->isIgnored() || symFunc->attributes().hasRtFlag(RtAttributeFlagsE::Implicit))
                continue;
            if (const SymbolImpl* symImpl = symFunc->declImplContext(); symImpl && symImpl->isForInterface())
                continue;
            if (symFunc->specOpKind() == kind || symFunc->name(ctx) == expectedName)
                return symFunc;
        }

        return nullptr;
    }

    Result runGeneratedImplPass(TaskContext& ctx, Sema& sema, AstNodeRef generatedRoot, SymbolImpl& symImpl, const AttributeList& attributes, const bool declPass)
    {
        Sema generatedSema(ctx, sema, generatedRoot, declPass);
        SemaGeneric::prepareGenericInstantiationContext(generatedSema, symImpl.asSymMap(), &symImpl, nullptr, attributes);
        const Result result = generatedSema.execResult();
        SWC_ASSERT(result != Result::Pause);
        return result;
    }

    bool hasDirectLifecycle(const TaskContext& ctx, const SymbolStruct& ownerStruct, const SpecOpKind kind)
    {
        if (findDeclaredLifecycleMethod(ctx, ownerStruct, kind))
            return true;

        switch (kind)
        {
            case SpecOpKind::OpDrop:
                return ownerStruct.opDrop() != nullptr;
            case SpecOpKind::OpPostCopy:
                return ownerStruct.opPostCopy() != nullptr;
            case SpecOpKind::OpPostMove:
                return ownerStruct.opPostMove() != nullptr;
            default:
                return false;
        }
    }

    bool typeHasLifecycleRec(TaskContext& ctx, TypeRef typeRef, const SpecOpKind kind, WalkPath<TypeRef>& visiting)
    {
        if (typeRef.isInvalid())
            return false;

        const TypeInfo& declaredType = ctx.typeMgr().get(typeRef);
        const TypeInfo& type         = declaredType.unwrapAliasTypeOrSelf(ctx);
        typeRef                      = type.typeRef();
        if (!visiting.insert(typeRef))
            return false;

        if (type.isVoid() || type.isNull())
        {
            visiting.erase(typeRef);
            return false;
        }

        if (type.isArray())
        {
            uint64_t   totalCount = type.arrayTotalElementCount();
            const bool result     = totalCount && typeHasLifecycleRec(ctx, type.payloadArrayElemTypeRef(), kind, visiting);
            visiting.erase(typeRef);
            return result;
        }

        if (type.isAggregateStruct() || type.isAggregateArray())
        {
            for (const TypeRef fieldTypeRef : type.payloadAggregate().types)
            {
                if (typeHasLifecycleRec(ctx, fieldTypeRef, kind, visiting))
                {
                    visiting.erase(typeRef);
                    return true;
                }
            }

            visiting.erase(typeRef);
            return false;
        }

        if (!type.isStruct())
        {
            visiting.erase(typeRef);
            return false;
        }

        const SymbolStruct& ownerStruct = type.payloadSymStruct();
        if (hasDirectLifecycle(ctx, ownerStruct, kind))
        {
            visiting.erase(typeRef);
            return true;
        }

        for (const SymbolVariable* field : ownerStruct.fields())
        {
            if (field && typeHasLifecycleRec(ctx, field->typeRef(), kind, visiting))
            {
                visiting.erase(typeRef);
                return true;
            }
        }

        visiting.erase(typeRef);
        return false;
    }

    // A struct whose lifecycle runs at least this many calls is dropped, copied and moved through
    // its wrapper. Every place that ends the life of a value holds the whole expansion otherwise,
    // and a function has one such place per exit. Below that, the wrapper costs as much as it saves.
    constexpr uint32_t K_SHARED_LIFECYCLE_MIN_CALLS = 3;

    // Counts the calls the expanded lifecycle of a type makes, up to K_SHARED_LIFECYCLE_MIN_CALLS.
    uint32_t countLifecycleCalls(const TaskContext& ctx, TypeRef typeRef, const SpecOpKind kind)
    {
        if (typeRef.isInvalid())
            return 0;

        const TypeInfo& type = ctx.typeMgr().get(typeRef).unwrapAliasTypeOrSelf(ctx);
        if (type.isArray())
        {
            const uint64_t elements = std::min<uint64_t>(type.arrayTotalElementCount(), K_SHARED_LIFECYCLE_MIN_CALLS);
            const uint64_t calls    = elements ? elements * countLifecycleCalls(ctx, type.payloadArrayElemTypeRef(), kind) : 0;
            return static_cast<uint32_t>(std::min<uint64_t>(calls, K_SHARED_LIFECYCLE_MIN_CALLS));
        }

        uint32_t calls = 0;
        if (type.isAggregate())
        {
            for (const TypeRef fieldTypeRef : type.payloadAggregate().types)
                calls = std::min(calls + countLifecycleCalls(ctx, fieldTypeRef, kind), K_SHARED_LIFECYCLE_MIN_CALLS);
        }
        else if (type.isStruct())
        {
            const SymbolStruct& ownerStruct = type.payloadSymStruct();
            calls                           = hasDirectLifecycle(ctx, ownerStruct, kind) ? 1 : 0;
            for (const SymbolVariable* field : ownerStruct.fields())
            {
                if (calls == K_SHARED_LIFECYCLE_MIN_CALLS)
                    break;
                if (field)
                    calls = std::min(calls + countLifecycleCalls(ctx, field->typeRef(), kind), K_SHARED_LIFECYCLE_MIN_CALLS);
            }
        }

        return calls;
    }

    Result addTypeCallDependenciesRec(Sema& sema, TypeRef typeRef, const SpecOpKind kind, RefSet<TypeRef>& visited, const bool observesEffects = true)
    {
        // None denotes implicit default initialization, which has no special operator.
        const bool defaultInit = kind == SpecOpKind::None;
        if (typeRef.isInvalid())
            return Result::Continue;

        const TypeInfo& declaredType  = sema.typeMgr().get(typeRef);
        const TypeInfo* unwrappedType = defaultInit ? declaredType.unwrapAliasEnumType(sema.ctx()) : declaredType.unwrapAliasType(sema.ctx());
        const TypeInfo& type          = unwrappedType ? *unwrappedType : declaredType;
        typeRef                       = type.typeRef();
        if (!type.isArray() && !type.isStruct())
            return Result::Continue;
        if (!visited.insert(typeRef))
            return Result::Continue;

        if (type.isArray())
        {
            for (const uint64_t dimension : type.payloadArrayDims())
            {
                if (!dimension)
                    return Result::Continue;
            }

            return addTypeCallDependenciesRec(sema, type.payloadArrayElemTypeRef(), kind, visited, observesEffects);
        }

        const SymbolStruct& owner   = type.payloadSymStruct();
        const SourceCodeRef codeRef = sema.node(sema.curNodeRef()).codeRef();
        SWC_RESULT(sema.waitSemaCompleted(&owner, codeRef));
        if (defaultInit && !SymbolStruct::typeHasRuntimeImplicitDefault(sema, typeRef))
            return Result::Continue;

        if (!defaultInit && owner.attributes().hasRtFlag(RtAttributeFlagsE::Opaque))
        {
            const SourceFile* ownerFile = sema.compiler().sourceViewFile(owner);
            if (!ownerFile)
                ownerFile = sema.ownerSourceFile(owner.srcViewRef());

            const bool imported = ownerFile && ownerFile->isImportedApi();
            if (imported)
                SWC_RESULT(owner.waitPendingImplMembers(sema, codeRef));

            const std::string_view wrapperName = SemaSpecOp::generatedLifecycleWrapperName(kind);
            for (const SymbolFunction* method : owner.declaredMethods())
            {
                if (!method || method->isIgnored() || method->name(sema.ctx()) != wrapperName)
                    continue;

                // Source wrappers may be collecting their own dependencies. Only
                // imported declarations can be awaited here without a recursive wait.
                if (!imported && !method->isSemaCompleted())
                    continue;

                SWC_RESULT(sema.waitTyped(method, codeRef));
                SWC_RESULT(sema.waitSemaCompleted(method, codeRef));
                if (!method->isForeign() || !method->attributes().hasRtFlag(RtAttributeFlagsE::Implicit))
                    continue;

                if (sema.isCurrentFunction())
                    sema.currentFunction()->addLoweringDependency(method, observesEffects);
                return Result::Continue;
            }
        }

        const SymbolFunction* direct = nullptr;
        switch (kind)
        {
            case SpecOpKind::None:
                if (owner.attributes().hasRtFlag(RtAttributeFlagsE::Opaque))
                {
                    // Only the foreign provider is a default-init dependency. Waiting
                    // on the generated Swag.init wrapper here would wait on ourselves.
                    SWC_RESULT(owner.waitPendingImplMembers(sema, codeRef));
                    for (const SymbolFunction* method : owner.declaredMethods())
                    {
                        if (!method || method->name(sema.ctx()) != "swagOpaqueInit")
                            continue;

                        SWC_RESULT(sema.waitTyped(method, codeRef));
                        SWC_RESULT(sema.waitSemaCompleted(method, codeRef));
                    }

                    direct = owner.opaqueInit(sema.ctx());
                }
                break;
            case SpecOpKind::OpDrop: direct = owner.opDrop(); break;
            case SpecOpKind::OpPostCopy: direct = owner.opPostCopy(); break;
            case SpecOpKind::OpPostMove: direct = owner.opPostMove(); break;
            default: SWC_UNREACHABLE();
        }

        if (direct && sema.isCurrentFunction())
            sema.currentFunction()->addLoweringDependency(direct, observesEffects);

        // Lowering may call the wrapper in place of the operators, which stay the ones whose
        // effects the caller observes.
        if (!defaultInit && sema.isCurrentFunction())
            sema.currentFunction()->addLoweringDependency(SemaSpecOp::sharedLifecycleWrapper(sema.ctx(), owner, kind), false);

        for (const SymbolVariable* field : owner.fields())
        {
            if (field && (!defaultInit || field->defaultValueRef().isInvalid()))
                SWC_RESULT(addTypeCallDependenciesRec(sema, field->typeRef(), kind, visited, observesEffects));
        }

        return Result::Continue;
    }

    SourceCodeRef operatorGenerationErrorCodeRef(const SymbolStruct& ownerStruct)
    {
        const AttributeList& attributes = ownerStruct.attributes();
        if (attributes.generatedOperatorsCodeRef.isValid())
            return attributes.generatedOperatorsCodeRef;
        return ownerStruct.codeRef();
    }

    std::string_view predefinedName(Sema& sema, IdentifierManager::PredefinedName name)
    {
        return sema.idMgr().get(sema.idMgr().predefined(name)).name;
    }

    IdentifierRef specOpIdFromKind(Sema& sema, SpecOpKind kind)
    {
        switch (kind)
        {
            case SpecOpKind::OpEquals:
                return sema.idMgr().predefined(IdentifierManager::PredefinedName::OpEquals);
            case SpecOpKind::OpCompare:
                return sema.idMgr().predefined(IdentifierManager::PredefinedName::OpCompare);
            default:
                return IdentifierRef::invalid();
        }
    }

    const SymbolFunction* findDeclaredOperatorOverload(Sema& sema, const SymbolStruct& ownerStruct, SpecOpKind kind)
    {
        const IdentifierRef idRef = specOpIdFromKind(sema, kind);
        if (!idRef.isValid())
            return nullptr;

        for (const SymbolImpl* impl : ownerStruct.impls())
        {
            if (!impl)
                continue;

            for (const SymbolFunction* function : impl->specOps())
            {
                if (function && function->idRef() == idRef)
                    return function;
            }
        }

        return nullptr;
    }

    GeneratedOperatorFlags generatedOperatorFlagFromKind(SpecOpKind kind)
    {
        switch (kind)
        {
            case SpecOpKind::OpEquals:
                return GeneratedOperatorFlagsE::OpEquals;
            case SpecOpKind::OpCompare:
                return GeneratedOperatorFlagsE::OpCompare;
            default:
                return GeneratedOperatorFlagsE::Zero;
        }
    }

    const TypeInfo* generatedOperatorFieldType(Sema& sema, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return nullptr;

        const TypeInfo* fieldType = &sema.typeMgr().get(typeRef);
        if (fieldType->isReference())
        {
            typeRef = fieldType->payloadTypeRef();
            if (!typeRef.isValid())
                return nullptr;
            fieldType = &sema.typeMgr().get(typeRef);
        }

        const TypeInfo* unwrappedType = fieldType->unwrapAliasEnumType(sema.ctx());
        return unwrappedType ? unwrappedType : fieldType;
    }

    const SymbolStruct* generatedOperatorFieldStruct(Sema& sema, TypeRef typeRef)
    {
        const TypeInfo* type = generatedOperatorFieldType(sema, typeRef);
        if (!type || !type->isStruct())
            return nullptr;

        return &type->payloadSymStruct();
    }

    bool structSupportsGeneratedOperator(Sema& sema, const SymbolStruct& ownerStruct, SpecOpKind kind)
    {
        if (findDeclaredOperatorOverload(sema, ownerStruct, kind))
            return true;

        const GeneratedOperatorFlags flag = generatedOperatorFlagFromKind(kind);
        return flag.any() && ownerStruct.attributes().generatedOperators.has(flag);
    }

    bool builtinTypeSupportsGeneratedOperator(const TypeInfo& type, SpecOpKind kind)
    {
        switch (kind)
        {
            case SpecOpKind::OpEquals:
                return type.isBool() || type.isScalarNumeric() || type.isPointerLike();
            case SpecOpKind::OpCompare:
                return type.isScalarNumeric() || type.isAnyPointer();
            default:
                return false;
        }
    }

    bool fieldSupportsGeneratedOperator(Sema& sema, const SymbolVariable& field, SpecOpKind kind)
    {
        const TypeInfo* type = generatedOperatorFieldType(sema, field.typeRef());
        if (!type)
            return false;
        if (type->isStruct())
            return structSupportsGeneratedOperator(sema, type->payloadSymStruct(), kind);

        return builtinTypeSupportsGeneratedOperator(*type, kind);
    }

    bool isGeneratedOperatorField(const SymbolVariable& field)
    {
        return !field.isIgnored() && !field.attributes().hasRtFlag(RtAttributeFlagsE::OperatorIgnore);
    }

    Result reportGeneratedOperatorUnsupportedField(Sema& sema, const SymbolStruct& ownerStruct, const SymbolVariable& field, SpecOpKind kind)
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_operator_generation_field_unsupported, field);
        diag.addArgument(Diagnostic::ARG_SPEC_OP, SemaSpecOp::specOpFunctionName(kind));
        diag.addArgument(Diagnostic::ARG_DECL_SYM, ownerStruct.name(sema.ctx()));
        diag.addArgument(Diagnostic::ARG_SYM, field.name(sema.ctx()));

        if (const SymbolStruct* fieldStruct = generatedOperatorFieldStruct(sema, field.typeRef()))
            SemaSpecOp::addMissingDeclarationHelp(sema, diag, *fieldStruct, kind);

        diag.report(sema.ctx());
        return Result::Error;
    }

    Result validateGeneratedOperatorFieldSupport(Sema& sema, const SymbolStruct& ownerStruct, GeneratedOperatorFlags flags)
    {
        for (const SymbolVariable* field : ownerStruct.fields())
        {
            if (!field || !isGeneratedOperatorField(*field))
                continue;

            if (flags.has(GeneratedOperatorFlagsE::OpEquals) && !fieldSupportsGeneratedOperator(sema, *field, SpecOpKind::OpEquals))
                return reportGeneratedOperatorUnsupportedField(sema, ownerStruct, *field, SpecOpKind::OpEquals);

            if (flags.has(GeneratedOperatorFlagsE::OpCompare) && !fieldSupportsGeneratedOperator(sema, *field, SpecOpKind::OpCompare))
                return reportGeneratedOperatorUnsupportedField(sema, ownerStruct, *field, SpecOpKind::OpCompare);
        }

        return Result::Continue;
    }

    Result reportGeneratedOperatorDuplicate(Sema& sema, const SymbolStruct& ownerStruct, SpecOpKind kind, const SymbolFunction& existing)
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_operator_generation_duplicate, operatorGenerationErrorCodeRef(ownerStruct));
        diag.addArgument(Diagnostic::ARG_SPEC_OP, SemaSpecOp::specOpFunctionName(kind));
        diag.addArgument(Diagnostic::ARG_DECL_SYM, ownerStruct.name(sema.ctx()));
        diag.addNote(DiagnosticId::sema_note_other_definition);
        diag.last().addSpan(existing.codeRange(sema.ctx()));
        diag.report(sema.ctx());
        return Result::Error;
    }

    Result validateGeneratedOperatorDuplicates(Sema& sema, const SymbolStruct& ownerStruct, GeneratedOperatorFlags flags)
    {
        if (flags.has(GeneratedOperatorFlagsE::OpEquals))
        {
            if (const SymbolFunction* existing = findDeclaredOperatorOverload(sema, ownerStruct, SpecOpKind::OpEquals))
                return reportGeneratedOperatorDuplicate(sema, ownerStruct, SpecOpKind::OpEquals, *existing);
        }

        if (flags.has(GeneratedOperatorFlagsE::OpCompare))
        {
            if (const SymbolFunction* existing = findDeclaredOperatorOverload(sema, ownerStruct, SpecOpKind::OpCompare))
                return reportGeneratedOperatorDuplicate(sema, ownerStruct, SpecOpKind::OpCompare, *existing);
        }

        return Result::Continue;
    }

    void collectGeneratedOperatorFieldNamesFromSymbols(const TaskContext& ctx, const SymbolStruct& ownerStruct, SmallVector<std::string_view>& outFields)
    {
        for (const SymbolVariable* field : ownerStruct.fields())
        {
            if (!field || !isGeneratedOperatorField(*field))
                continue;
            outFields.push_back(field->name(ctx));
        }
    }

    bool generatedOperatorAttributeMatches(Sema& sema, AstNodeRef nodeRef, IdentifierManager::PredefinedName attributeName)
    {
        if (nodeRef.isInvalid())
            return false;

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::Identifier))
            return sema.idMgr().addIdentifier(sema.ctx(), node.codeRef()) == sema.idMgr().predefined(attributeName);

        if (const auto* memberAccess = node.safeCast<AstMemberAccessExpr>())
            return generatedOperatorAttributeMatches(sema, memberAccess->nodeRightRef, attributeName);

        if (const auto* call = node.safeCast<AstCallExpr>())
            return generatedOperatorAttributeMatches(sema, call->nodeExprRef, attributeName);

        return false;
    }

    bool hasOperatorIgnoreAttribute(Sema& sema, const AstAttributeList& attrList)
    {
        SmallVector<AstNodeRef> attributes;
        sema.ast().appendNodes(attributes, attrList.spanChildrenRef);
        for (const AstNodeRef attrRef : attributes)
        {
            const AstNode& attrNode = sema.node(attrRef);
            const auto*    attr     = attrNode.safeCast<AstAttribute>();
            if (attr && generatedOperatorAttributeMatches(sema, attr->nodeCallRef, IdentifierManager::PredefinedName::OperatorIgnore))
                return true;
        }

        return false;
    }

    void collectGeneratedOperatorFieldNamesFromNode(Sema& sema, AstNodeRef nodeRef, SmallVector<std::string_view>& outFields)
    {
        if (nodeRef.isInvalid())
            return;

        const AstNode& node = sema.node(nodeRef);
        if (const auto* attrList = node.safeCast<AstAttributeList>())
        {
            if (hasOperatorIgnoreAttribute(sema, *attrList))
                return;
            collectGeneratedOperatorFieldNamesFromNode(sema, attrList->nodeBodyRef, outFields);
            return;
        }

        if (const auto* access = node.safeCast<AstAccessModifier>())
        {
            collectGeneratedOperatorFieldNamesFromNode(sema, access->nodeWhatRef, outFields);
            return;
        }

        if (const auto* singleVar = node.safeCast<AstSingleVarDecl>())
        {
            if (!singleVar->hasFlag(AstVarDeclFlagsE::Const))
                outFields.push_back(sema.tokenString({singleVar->srcViewRef(), singleVar->tokNameRef}));
            return;
        }

        if (const auto* multiVar = node.safeCast<AstMultiVarDecl>())
        {
            if (multiVar->hasFlag(AstVarDeclFlagsE::Const))
                return;

            SmallVector<TokenRef> names;
            sema.ast().appendTokens(names, multiVar->spanNamesRef);
            for (const TokenRef nameRef : names)
                outFields.push_back(sema.tokenString({multiVar->srcViewRef(), nameRef}));
        }
    }

    void collectGeneratedOperatorFieldNamesFromAst(Sema& sema, const SymbolStruct& ownerStruct, SmallVector<std::string_view>& outFields)
    {
        const AstNode* decl = ownerStruct.decl();
        const auto*    node = decl ? decl->safeCast<AstStructDecl>() : nullptr;
        if (!node || node->nodeBodyRef.isInvalid())
            return;

        for (const AstNodeRef childRef : sema.ast().childrenOf(node->nodeBodyRef))
            collectGeneratedOperatorFieldNamesFromNode(sema, childRef, outFields);
    }

    void collectGeneratedOperatorFieldNames(Sema& sema, const SymbolStruct& ownerStruct, SmallVector<std::string_view>& outFields)
    {
        outFields.clear();
        if (ownerStruct.isGenericRoot() && !ownerStruct.isGenericInstance())
            collectGeneratedOperatorFieldNamesFromAst(sema, ownerStruct, outFields);
        else
            collectGeneratedOperatorFieldNamesFromSymbols(sema.ctx(), ownerStruct, outFields);
    }

    void appendGeneratedAccess(Utf8& source, const SymbolStruct& ownerStruct)
    {
        source += "    ";
        if (ownerStruct.isPublic())
            source += "public ";
    }

    void appendGeneratedCompareOperator(Sema& sema, Utf8& source, const SymbolStruct& ownerStruct, std::span<const std::string_view> fields)
    {
        appendGeneratedAccess(source, ownerStruct);
        source += "mtd const ";
        source += predefinedName(sema, IdentifierManager::PredefinedName::OpCompare);
        source += "(other: ";
        source += ownerStruct.name(sema.ctx());
        source += ")->s32\n";
        source += "    {\n";
        for (size_t i = 0; i < fields.size(); ++i)
        {
            const Utf8 tempName = Utf8("swagCmp") + std::to_string(i);
            source += "        let ";
            source += tempName;
            source += " = .";
            source += fields[i];
            source += " <=> other.";
            source += fields[i];
            source += "\n";
            source += "        if ";
            source += tempName;
            source += " != 0\n";
            source += "        {\n";
            source += "            return ";
            source += tempName;
            source += "\n";
            source += "        }\n";
        }

        source += "        return 0\n";
        source += "    }\n";
    }

    void appendGeneratedEqualsFieldComparison(Utf8& source, std::span<const std::string_view> fields)
    {
        if (fields.empty())
        {
            source += "        return true\n";
            return;
        }

        source += "        return ";
        for (size_t i = 0; i < fields.size(); ++i)
        {
            if (i != 0)
                source += " and ";
            source += ".";
            source += fields[i];
            source += " == other.";
            source += fields[i];
        }
        source += "\n";
    }

    void appendGeneratedEqualsOperator(Sema& sema, Utf8& source, const SymbolStruct& ownerStruct, std::span<const std::string_view> fields, std::string_view selfTypeName)
    {
        appendGeneratedAccess(source, ownerStruct);
        source += "mtd const ";
        source += predefinedName(sema, IdentifierManager::PredefinedName::OpEquals);
        source += "(other: ";
        source += selfTypeName;
        source += ")->bool\n";
        source += "    {\n";
        appendGeneratedEqualsFieldComparison(source, fields);
        source += "    }\n";
    }

    // Only an overload accepting the struct itself answers 'a == b' between two of its values. An
    // 'opEquals' declared against another type — a 'nullable string' the struct compares itself
    // against, say — adds a comparison beside the built-in one instead of replacing it, so it
    // neither stands in for a generated overload nor stops the struct from receiving one.
    bool declaredEqualityTargetsOwner(Sema& sema, const SymbolFunction& function, const SymbolStruct& ownerStruct)
    {
        const auto* decl = function.declAs<AstFunctionDecl>();
        if (!decl || decl->nodeParamsRef.isInvalid())
            return false;

        const Ast* declAst = SemaHelpers::owningAst(sema, *decl);
        if (!declAst)
            return false;

        const SpanRef paramsRef = declAst->node(decl->nodeParamsRef).cast<AstFunctionParamList>().spanChildrenRef;
        if (!declAst->hasSpan(paramsRef))
            return false;

        const auto params = declAst->nodeRefs(paramsRef);
        if (params.empty())
            return false;

        const auto* param = declAst->node(SemaHelpers::skipAttributeLists(*declAst, params[0])).safeCast<AstSingleVarDecl>();
        if (!param || param->nodeTypeRef.isInvalid())
            return false;

        const AstNode* typeNode = &declAst->node(param->nodeTypeRef);
        while (true)
        {
            if (const auto* qualified = typeNode->safeCast<AstQualifiedType>())
                typeNode = &declAst->node(qualified->nodeTypeRef);
            else if (const auto* pointer = typeNode->safeCast<AstValuePointerType>())
                typeNode = &declAst->node(pointer->nodePointeeTypeRef);
            else
                break;
        }

        const auto* namedType = typeNode->safeCast<AstNamedType>();
        if (!namedType || namedType->nodeIdentRef.isInvalid())
            return false;

        AstNodeRef nameRef = namedType->nodeIdentRef;
        while (const auto* memberAccess = declAst->node(nameRef).safeCast<AstMemberAccessExpr>())
            nameRef = memberAccess->nodeRightRef;
        const AstNode& nameNode = declAst->node(nameRef);
        return nameNode.is(AstNodeId::Identifier) && sema.tokenString(nameNode.codeRef()) == ownerStruct.name(sema.ctx());
    }

    bool declaresSelfEquality(Sema& sema, const SymbolStruct& declaringStruct, const SymbolStruct& ownerStruct)
    {
        const IdentifierRef idRef = specOpIdFromKind(sema, SpecOpKind::OpEquals);
        for (const SymbolImpl* impl : declaringStruct.impls())
        {
            if (!impl)
                continue;

            for (const SymbolFunction* function : impl->specOps())
            {
                if (!function || function->idRef() != idRef)
                    continue;
                // Signature construction can still reallocate the parameter vector. The
                // Typed publication acquires it; until then, inspect only the declaration.
                const bool typedSelfTarget = function->isTyped() && function->parameters().size() >= 2 &&
                                             function->parameters()[1]->typeRef().isValid() &&
                                             SemaSpecOp::isOwnerStructType(sema.ctx(), ownerStruct, function->parameters()[1]->typeRef());
                if (typedSelfTarget || declaredEqualityTargetsOwner(sema, *function, ownerStruct))
                    return true;
            }
        }

        return false;
    }

    Result structHasSelfEqualityOverload(Sema& sema, bool& outResult, const SymbolStruct& ownerStruct)
    {
        outResult = false;
        if (ownerStruct.attributes().generatedOperators.has(GeneratedOperatorFlagsE::OpEquals))
        {
            outResult = true;
            return Result::Continue;
        }

        // An instance receives its impl blocks after its fields are complete, and equality is
        // decided in between: until then, only the generic declaration shows the overload.
        const SymbolStruct* genericRoot = ownerStruct.isGenericInstance() ? ownerStruct.genericRootSym() : nullptr;
        outResult                       = declaresSelfEquality(sema, ownerStruct, ownerStruct) ||
                    (genericRoot && declaresSelfEquality(sema, *genericRoot, ownerStruct));
        return Result::Continue;
    }

    Result typeComparesAsBytesRec(Sema& sema, bool& outResult, TypeRef typeRef, WalkPath<TypeRef>& visiting);

    // A struct answers '==' member by member. Comparing its storage instead is only the same
    // question when every member itself compares as bytes, which is what this decides. It never
    // filters '#[Swag.OperatorIgnore]' fields: an ignored field still makes the struct generate
    // an 'opEquals', and the generated body is where the field drops out.
    Result structComparesAsBytes(Sema& sema, bool& outResult, const SymbolStruct& ownerStruct, WalkPath<TypeRef>& visiting)
    {
        bool hasSelfEqualityOverload = false;
        SWC_RESULT(structHasSelfEqualityOverload(sema, hasSelfEqualityOverload, ownerStruct));
        if (hasSelfEqualityOverload)
        {
            outResult = false;
            return Result::Continue;
        }

        // Union members share one storage, so there is no member-wise answer to give. A tagged
        // union keeps the bytes of its inactive storage zero, so its members answer instead.
        if (ownerStruct.isUnion() && !ownerStruct.isTagged())
        {
            outResult = true;
            return Result::Continue;
        }

        for (const SymbolVariable* field : ownerStruct.fields())
        {
            if (!field)
                continue;

            bool fieldComparesAsBytes = true;
            SWC_RESULT(typeComparesAsBytesRec(sema, fieldComparesAsBytes, field->typeRef(), visiting));
            if (!fieldComparesAsBytes)
            {
                outResult = false;
                return Result::Continue;
            }
        }

        outResult = true;
        return Result::Continue;
    }

    // A 'string' or a slice compares the content it views rather than the view itself, and a
    // struct carrying an 'opEquals' compares whatever that method decides. An array is left out
    // on purpose: code generation compares an array element by element inside the byte walk, so
    // a member-wise struct comparison and a byte comparison give it the same answer, and forcing
    // a generated 'opEquals' on every holder of an array would inline a comparison of the whole
    // array into it.
    Result typeComparesAsBytesRec(Sema& sema, bool& outResult, TypeRef typeRef, WalkPath<TypeRef>& visiting)
    {
        outResult = true;
        if (typeRef.isInvalid())
            return Result::Continue;

        const TypeInfo& declaredType = sema.typeMgr().get(typeRef);
        const TypeInfo& type         = declaredType.unwrapAliasTypeOrSelf(sema.ctx());
        typeRef                      = type.typeRef();
        if (!visiting.insert(typeRef))
            return Result::Continue;

        bool result = true;
        if (type.isString() || type.isSlice())
            result = false;
        else if (type.isStruct())
        {
            const auto& nestedStruct = type.payloadSymStruct();
            SWC_RESULT(sema.waitSemaCompleted(&nestedStruct, sema.curNode().codeRef()));
            SWC_RESULT(structComparesAsBytes(sema, result, nestedStruct, visiting));
        }
        else if (type.isAggregateStruct() || type.isAggregateArray())
        {
            for (const TypeRef memberTypeRef : type.payloadAggregate().types)
            {
                bool memberComparesAsBytes = true;
                SWC_RESULT(typeComparesAsBytesRec(sema, memberComparesAsBytes, memberTypeRef, visiting));
                if (!memberComparesAsBytes)
                {
                    result = false;
                    break;
                }
            }
        }

        visiting.erase(typeRef);
        outResult = result;
        return Result::Continue;
    }

    // Code generation compares an aggregate part by part, and a 'string' or a slice among those
    // parts is answered by '__sliceCmp'. This walks a type the way that lowering does, so Sema
    // makes the helper a dependency exactly when lowering will call it: a struct answering with
    // its own 'opEquals' hides whatever it holds behind that call.
    Result typeCompareNeedsContentHelperRec(Sema& sema, bool& outResult, TypeRef typeRef, WalkPath<TypeRef>& visiting)
    {
        outResult = false;
        if (typeRef.isInvalid())
            return Result::Continue;

        const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
        typeRef              = type.typeRef();
        if (!visiting.insert(typeRef))
            return Result::Continue;

        bool result = false;
        if (type.isString())
            result = true;
        else if (type.isSlice())
        {
            // Lowering compares the elements in place, so their type has to be complete as well.
            SWC_RESULT(typeCompareNeedsContentHelperRec(sema, result, type.payloadTypeRef(), visiting));
            result = true;
        }
        else if (type.isArray())
            SWC_RESULT(typeCompareNeedsContentHelperRec(sema, result, type.payloadArrayElemTypeRef(), visiting));
        else if (type.isStruct())
        {
            const auto& nestedStruct = type.payloadSymStruct();
            SWC_RESULT(sema.waitSemaCompleted(&nestedStruct, sema.curNode().codeRef()));
            if (!nestedStruct.selfEqualsFunction(sema.ctx()))
            {
                for (const SymbolVariable* field : nestedStruct.fields())
                {
                    if (!field)
                        continue;
                    bool fieldNeedsHelper = false;
                    SWC_RESULT(typeCompareNeedsContentHelperRec(sema, fieldNeedsHelper, field->typeRef(), visiting));
                    result = result || fieldNeedsHelper;
                }
            }
        }
        else if (type.isAggregateStruct() || type.isAggregateArray())
        {
            for (const TypeRef memberTypeRef : type.payloadAggregate().types)
            {
                bool memberNeedsHelper = false;
                SWC_RESULT(typeCompareNeedsContentHelperRec(sema, memberNeedsHelper, memberTypeRef, visiting));
                result = result || memberNeedsHelper;
            }
        }

        visiting.erase(typeRef);
        outResult = result;
        return Result::Continue;
    }

    Result shouldGenerateEqualityOperator(Sema& sema, bool& outResult, const SymbolStruct& ownerStruct)
    {
        outResult = false;
        if ((ownerStruct.isUnion() && !ownerStruct.isTagged()) || ownerStruct.fields().empty())
            return Result::Continue;

        // A struct already answering '==' with an overload of its own needs nothing generated,
        // which is the other reason 'structComparesAsBytes' says no.
        bool hasSelfEqualityOverload = false;
        SWC_RESULT(structHasSelfEqualityOverload(sema, hasSelfEqualityOverload, ownerStruct));
        if (hasSelfEqualityOverload)
            return Result::Continue;

        WalkPath<TypeRef> visiting;
        bool              comparesAsBytes = true;
        SWC_RESULT(structComparesAsBytes(sema, comparesAsBytes, ownerStruct, visiting));
        outResult = !comparesAsBytes;
        return Result::Continue;
    }

    void appendTaggedCaseLabel(Sema& sema, Utf8& source, const SymbolStruct& tagged, std::span<const ConstantRef> values)
    {
        source += "case ";
        for (size_t i = 0; i < values.size(); ++i)
        {
            if (i != 0)
                source += ", ";
            source += ".";
            source += SemaTagged::caseShortName(sema, tagged, values[i]);
        }

        source += ":\n";
    }

    // Two tagged unions are equal when they hold the same case and its payloads are equal. Each
    // payload is read under a switch on its own side, which is the proof its access needs.
    void appendGeneratedTaggedEqualsOperator(Sema& sema, Utf8& source, const SymbolStruct& tagged, std::string_view selfTypeName)
    {
        appendGeneratedAccess(source, tagged);
        source += "mtd const ";
        source += predefinedName(sema, IdentifierManager::PredefinedName::OpEquals);
        source += "(other: ";
        source += selfTypeName;
        source += ")->bool\n";
        source += "    {\n";
        source += "        if Swag.kindOf(me) != Swag.kindOf(other)\n";
        source += "        {\n";
        source += "            return false\n";
        source += "        }\n";
        source += "        switch Swag.kindOf(me)\n";
        source += "        {\n";
        for (const SymbolStructTaggedCase& taggedCase : tagged.taggedCases())
        {
            const std::string_view memberName = taggedCase.member->name(sema.ctx());
            source += "        ";
            appendTaggedCaseLabel(sema, source, tagged, taggedCase.values);
            source += "            switch Swag.kindOf(other)\n";
            source += "            {\n";
            source += "            ";
            appendTaggedCaseLabel(sema, source, tagged, taggedCase.values);
            source += "                return .";
            source += memberName;
            source += " == other.";
            source += memberName;
            source += "\n";
            source += "            default:\n";
            source += "                return false\n";
            source += "            }\n";
        }

        source += "        default:\n";
        source += "            return true\n";
        source += "        }\n";
        source += "    }\n";
    }

    Utf8 makeGeneratedEqualityMethodSource(Sema& sema, const SymbolStruct& ownerStruct, std::string_view selfTypeName)
    {
        if (ownerStruct.isTagged())
        {
            Utf8 source;
            source += "// Generated case-wise equality.\n";
            source += "    #[Swag.NoInline]\n";
            appendGeneratedTaggedEqualsOperator(sema, source, ownerStruct, selfTypeName);
            return source;
        }

        SmallVector<std::string_view> fields;
        collectGeneratedOperatorFieldNames(sema, ownerStruct, fields);

        Utf8 source;
        source += "// Generated member-wise equality.\n";
        // The implicit method takes aggregate references and its body can itself dispatch to a
        // member's equality operator. The ordinary inline materializer cannot preserve that
        // nested aggregate receiver yet, so keep the generated bridge on the regular call path.
        source += "    #[Swag.NoInline]\n";
        appendGeneratedEqualsOperator(sema, source, ownerStruct, fields.span(), selfTypeName);
        return source;
    }

    Utf8 makeGeneratedEqualitySource(Sema& sema, const SymbolStruct& ownerStruct)
    {
        Utf8 source;
        source += "impl ";
        source += ownerStruct.typeInfo(sema.ctx()).toName(sema.ctx());
        source += "\n{\n";
        source += makeGeneratedEqualityMethodSource(sema, ownerStruct, ownerStruct.name(sema.ctx()));
        source += "}\n";
        return source;
    }

    Utf8 makeGeneratedOperatorsSource(Sema& sema, const SymbolStruct& ownerStruct, GeneratedOperatorFlags flags)
    {
        SmallVector<std::string_view> fields;
        collectGeneratedOperatorFieldNames(sema, ownerStruct, fields);
        const Utf8 ownerTypeName = ownerStruct.typeInfo(sema.ctx()).toName(sema.ctx());

        Utf8 source;
        source += "// Generated by #[Swag.Operators].\n";
        source += "impl ";
        source += ownerTypeName;
        source += "\n{\n";

        const bool generateCompare = flags.has(GeneratedOperatorFlagsE::OpCompare);
        if (generateCompare)
        {
            appendGeneratedCompareOperator(sema, source, ownerStruct, fields.span());
            if (flags.has(GeneratedOperatorFlagsE::OpEquals))
                source += "\n";
        }

        if (flags.has(GeneratedOperatorFlagsE::OpEquals))
            appendGeneratedEqualsOperator(sema, source, ownerStruct, fields.span(), ownerStruct.name(sema.ctx()));

        source += "}\n";
        return source;
    }

    bool hasGeneratedLifecycleWrapper(const TaskContext& ctx, const SymbolStruct& ownerStruct)
    {
        for (const SymbolFunction* symFunc : ownerStruct.declaredMethods())
        {
            if (!symFunc || !symFunc->attributes().hasRtFlag(RtAttributeFlagsE::Implicit))
                continue;

            const std::string_view name = symFunc->name(ctx);
            if (SemaSpecOp::isGeneratedLifecycleWrapperName(name))
                return true;
        }

        return false;
    }

    std::string_view lifecycleIntrinsicName(const SpecOpKind kind)
    {
        switch (kind)
        {
            case SpecOpKind::OpDrop:
                return "Swag.drop";
            case SpecOpKind::OpPostCopy:
                return "Swag.postCopy";
            case SpecOpKind::OpPostMove:
                return "Swag.postMove";
            default:
                return {};
        }
    }

    bool shouldGenerateLifecycleWrapper(Sema& sema, const SymbolStruct& ownerStruct, const SpecOpKind kind)
    {
        if (ownerStruct.isGenericRoot() && !ownerStruct.isGenericInstance())
            return !ownerStruct.fields().empty();

        for (const SymbolVariable* field : ownerStruct.fields())
        {
            if (field && SemaSpecOp::typeHasLifecycle(sema.ctx(), field->typeRef(), kind))
                return true;
        }

        return false;
    }

    struct GeneratedLifecyclePlan
    {
        bool init     = false;
        bool drop     = false;
        bool postCopy = false;
        bool postMove = false;

        bool any() const
        {
            return init || drop || postCopy || postMove;
        }
    };

    struct PreparedGeneratedSourceView
    {
        SourceView* sourceView = nullptr;
        bool        hasError   = false;
    };

    GeneratedLifecyclePlan makeGeneratedLifecyclePlan(Sema& sema, const SymbolStruct& ownerStruct)
    {
        GeneratedLifecyclePlan plan;
        if (ownerStruct.isGenericRoot() && !ownerStruct.isGenericInstance())
            plan.init = true;
        else
        {
            ownerStruct.computeImplicitDefaultFlags(sema);
            // A union whose default is all zero bytes is initialized by clearing its storage, and
            // its type info publishes no init hook for that case. An opaque union keeps one: its
            // importers initialize it through the exported hook alone.
            const bool zeroUnion = ownerStruct.isUnion() && !ownerStruct.attributes().hasRtFlag(RtAttributeFlagsE::Opaque) && ownerStruct.hasImplicitAllZeroDefault();
            plan.init            = !ownerStruct.requiresExplicitInitialization() && !zeroUnion;
        }
        plan.drop     = shouldGenerateLifecycleWrapper(sema, ownerStruct, SpecOpKind::OpDrop);
        plan.postCopy = shouldGenerateLifecycleWrapper(sema, ownerStruct, SpecOpKind::OpPostCopy);
        plan.postMove = shouldGenerateLifecycleWrapper(sema, ownerStruct, SpecOpKind::OpPostMove);
        return plan;
    }

    void collectGeneratedLifecycleFieldNames(const TaskContext& ctx, const SymbolStruct& ownerStruct, SmallVector<std::string_view>& outFields)
    {
        outFields.clear();
        for (const SymbolVariable* field : ownerStruct.fields())
        {
            if (field)
                outFields.push_back(field->name(ctx));
        }
    }

    void appendGeneratedLifecycleFieldCalls(Utf8& source, std::span<const std::string_view> fields, const SpecOpKind kind)
    {
        const std::string_view intrinsicName = lifecycleIntrinsicName(kind);
        if (intrinsicName.empty())
            return;

        if (kind == SpecOpKind::OpDrop)
        {
            for (size_t i = fields.size(); i != 0; --i)
            {
                source += "        ";
                source += intrinsicName;
                source += "(ref .";
                source += fields[i - 1];
                source += ")\n";
            }

            return;
        }

        for (const std::string_view fieldName : fields)
        {
            source += "        ";
            source += intrinsicName;
            source += "(ref .";
            source += fieldName;
            source += ")\n";
        }
    }

    void appendGeneratedInitWrapper(Utf8& source)
    {
        source += "    #[Swag.Implicit]\n";
        source += "    private mtd ";
        source += SemaSpecOp::generatedInitWrapperName();
        source += "()\n";
        source += "    {\n";
        source += "        Swag.init(me, 1)\n";
        source += "    }\n";
    }

    void appendGeneratedLifecycleWrapper(const TaskContext& ctx, Utf8& source, const SymbolStruct& ownerStruct, std::span<const std::string_view> fields, const SpecOpKind kind)
    {
        const std::string_view wrapperName = SemaSpecOp::generatedLifecycleWrapperName(kind);
        SWC_ASSERT(!wrapperName.empty());

        source += "    #[Swag.Implicit]\n";
        source += "    private mtd ";
        source += wrapperName;
        source += "()\n";
        source += "    {\n";

        // A tagged union reaches only its active member. The intrinsic on the whole union already
        // dispatches on the tag, around the union's own lifecycle method.
        if (ownerStruct.isTagged())
        {
            source += "        ";
            source += lifecycleIntrinsicName(kind);
            source += "(me)\n";
            source += "    }\n";
            return;
        }

        if (kind == SpecOpKind::OpDrop && hasDirectLifecycle(ctx, ownerStruct, kind))
        {
            source += "        .";
            source += SemaSpecOp::specOpFunctionName(kind);
            source += "()\n";
        }

        appendGeneratedLifecycleFieldCalls(source, fields, kind);

        if (kind != SpecOpKind::OpDrop && hasDirectLifecycle(ctx, ownerStruct, kind))
        {
            source += "        .";
            source += SemaSpecOp::specOpFunctionName(kind);
            source += "()\n";
        }

        source += "    }\n";
    }

    void appendGeneratedLifecycleWrappers(const TaskContext& ctx, Utf8& source, const SymbolStruct& ownerStruct, std::span<const std::string_view> fields, const GeneratedLifecyclePlan& plan)
    {
        bool addSeparator = false;
        if (plan.init)
        {
            appendGeneratedInitWrapper(source);
            addSeparator = true;
        }

        if (plan.drop)
        {
            if (addSeparator)
                source += "\n";
            appendGeneratedLifecycleWrapper(ctx, source, ownerStruct, fields, SpecOpKind::OpDrop);
            addSeparator = true;
        }

        if (plan.postCopy)
        {
            if (addSeparator)
                source += "\n";
            appendGeneratedLifecycleWrapper(ctx, source, ownerStruct, fields, SpecOpKind::OpPostCopy);
            addSeparator = true;
        }

        if (plan.postMove)
        {
            if (addSeparator)
                source += "\n";
            appendGeneratedLifecycleWrapper(ctx, source, ownerStruct, fields, SpecOpKind::OpPostMove);
        }
    }

    Utf8 makeGeneratedLifecycleSource(Sema& sema, const SymbolStruct& ownerStruct, const GeneratedLifecyclePlan& plan)
    {
        if (!plan.any())
            return {};

        SmallVector<std::string_view> fields;
        collectGeneratedLifecycleFieldNames(sema.ctx(), ownerStruct, fields);
        const Utf8 ownerTypeName = ownerStruct.typeInfo(sema.ctx()).toName(sema.ctx());

        Utf8 source;
        source += "// Generated lifecycle wrappers.\n";
        source += "impl ";
        source += ownerTypeName;
        source += "\n{\n";
        appendGeneratedLifecycleWrappers(sema.ctx(), source, ownerStruct, fields.span(), plan);
        source += "}\n";
        return source;
    }

    Utf8 makeGeneratedLifecycleMethodsSource(Sema& sema, const SymbolStruct& ownerStruct, const GeneratedLifecyclePlan& plan)
    {
        if (!plan.any())
            return {};

        SmallVector<std::string_view> fields;
        collectGeneratedLifecycleFieldNames(sema.ctx(), ownerStruct, fields);

        Utf8 source;
        source += "// Generated lifecycle wrappers.\n";
        appendGeneratedLifecycleWrappers(sema.ctx(), source, ownerStruct, fields.span(), plan);
        return source;
    }

    Result attachDeclaredGeneratedImpls(Sema& sema, Sema& generatedSema, AstNodeRef nodeRef, SymbolStruct& ownerStruct, bool& outAttached)
    {
        if (nodeRef.isInvalid())
            return Result::Continue;

        const SemaNodeView view = generatedSema.viewSymbol(nodeRef);
        if (view.hasSymbol() && view.sym() && view.sym()->isImpl())
        {
            auto&               symImpl    = view.sym()->cast<SymbolImpl>();
            const SymbolStruct* implStruct = symImpl.isForStruct() ? symImpl.symStruct() : nullptr;
            if (symImpl.idRef() == ownerStruct.idRef() && (!implStruct || implStruct == &ownerStruct))
            {
                if (!implStruct)
                    symImpl.setSymStruct(&ownerStruct);
                ownerStruct.addImpl(sema, symImpl);
                if (!symImpl.isPendingRegistrationResolved())
                {
                    symImpl.setPendingRegistrationResolved();
                    sema.compiler().decPendingImplRegistrations(symImpl.pendingRegistrationTargetIdRef());
                }
                outAttached = true;
            }
        }

        for (const AstNodeRef childRef : generatedSema.ast().childrenOf(nodeRef))
            SWC_RESULT(attachDeclaredGeneratedImpls(sema, generatedSema, childRef, ownerStruct, outAttached));

        return Result::Continue;
    }

    Result prepareGeneratedSourceView(Sema& sema, const std::string_view source, const SourceCodeRef& debugSourceCodeRef, PreparedGeneratedSourceView& outPrepared)
    {
        CompilerInstance& compiler        = sema.compiler();
        const SourceView& ownerSrcView    = sema.ast().srcView();
        const SourceFile* ownerSourceFile = compiler.owningSourceFile(ownerSrcView);
        SWC_ASSERT(ownerSourceFile != nullptr);

        SourceView& sourceView = compiler.addBufferedSourceView(ownerSourceFile->ref(), source);
        sourceView.setDebugSourceCodeRef(debugSourceCodeRef);
        const uint64_t errorsBefore = Stats::getNumErrors();
        Lexer          lexer;
        lexer.tokenize(sema.ctx(), sourceView, LexerFlagsE::Default);

        outPrepared.sourceView = &sourceView;
        outPrepared.hasError   = Stats::getNumErrors() != errorsBefore;
        return Result::Continue;
    }

    // Parses generated declarations into the current AST. `outRoot` stays invalid when the source
    // view is not to be analyzed or its text did not parse.
    Result parseGeneratedDeclarations(AstNodeRef& outRoot, Sema& sema, const SymbolStruct& ownerStruct, std::string_view source, bool equality)
    {
        outRoot = AstNodeRef::invalid();

        PreparedGeneratedSourceView prepared;
        SWC_RESULT(prepareGeneratedSourceView(sema, source, ownerStruct.codeRef(), prepared));
        SourceView& srcView = *prepared.sourceView;
        if (equality)
            srcView.setGeneratedEqualitySource();
        if (prepared.hasError || srcView.mustSkip() || !srcView.runsSema())
            return Result::Continue;

        const uint64_t   errorsBefore = Stats::getNumErrors();
        Parser           parser;
        const AstNodeRef generatedRoot = parser.parseGenerated(sema.ctx(), sema.ast(), srcView, ParserGeneratedMode::TopLevel);
        if (Stats::getNumErrors() == errorsBefore)
            outRoot = generatedRoot;
        return Result::Continue;
    }

    Result declareGeneratedOperatorSource(Sema& sema, SymbolStruct& ownerStruct, std::string_view source, const bool equality = false)
    {
        if (source.empty())
            return Result::Continue;

        TaskContext&      ctx      = sema.ctx();
        CompilerInstance& compiler = sema.compiler();

        AstNodeRef generatedRoot = AstNodeRef::invalid();
        SWC_RESULT(parseGeneratedDeclarations(generatedRoot, sema, ownerStruct, source, equality));
        if (generatedRoot.isInvalid())
            return Result::Continue;

        Sema         generatedDeclSema(ctx, sema, generatedRoot, true);
        const Result declResult = generatedDeclSema.execResult();
        SWC_ASSERT(declResult != Result::Pause);
        SWC_RESULT(declResult);

        bool attached = false;
        SWC_RESULT(attachDeclaredGeneratedImpls(sema, generatedDeclSema, generatedRoot, ownerStruct, attached));
        SWC_ASSERT(attached);

        auto* job = sema.compiler().makeJob<SemaJob>(ctx, sema, generatedRoot);
        compiler.global().jobMgr().enqueue(*job, JobPriority::Normal, compiler.jobClientId());
        compiler.notifyAlive();
        return Result::Continue;
    }

    // A generated impl block is built from a symbol rather than from an 'impl <Name>' line, so the
    // struct's name is not in scope inside it — and for a struct declared in a function body there
    // is no scope where it would be. A transparent alias registered in the block gives the
    // generated source one name for the type it belongs to, which is what lets a method there
    // declare a parameter of that type at all. Only the block that needs it registers one: every
    // generated block of a struct shares one lookup, so a second alias of the same name would be
    // found beside the first and reported as ambiguous.
    void addGeneratedSelfTypeAlias(TaskContext& ctx, SymbolImpl& symImpl, const SymbolStruct& ownerStruct)
    {
        const IdentifierRef idRef    = ctx.idMgr().addIdentifier(SemaSpecOp::generatedSelfTypeName());
        auto*               symAlias = Symbol::make<SymbolAlias>(ctx, ownerStruct.decl(), ownerStruct.tokRef(), idRef, SymbolFlagsE::Zero);
        symAlias->setAliasedSymbol(&ownerStruct);
        symAlias->setUnderlyingTypeRef(ownerStruct.typeRef());
        symAlias->setTypeRef(ownerStruct.typeRef());
        symImpl.addSymbol(ctx, symAlias, false);
        symAlias->setDeclared(ctx);
        symAlias->setTyped(ctx);
        symAlias->setSemaCompleted(ctx);
    }

    Result declareGeneratedImplBlockSource(Sema& sema, SymbolStruct& ownerStruct, std::string_view source, const bool equality)
    {
        if (source.empty())
            return Result::Continue;

        TaskContext& ctx = sema.ctx();

        AstNodeRef generatedRoot = AstNodeRef::invalid();
        SWC_RESULT(parseGeneratedDeclarations(generatedRoot, sema, ownerStruct, source, equality));
        if (generatedRoot.isInvalid())
            return Result::Continue;

        auto* symImpl = Symbol::make<SymbolImpl>(ctx, ownerStruct.decl(), ownerStruct.tokRef(), ownerStruct.idRef(), SymbolFlagsE::Zero);
        symImpl->setOwnerSymMap(ownerStruct.ownerSymMap());
        symImpl->setSymStruct(&ownerStruct);
        ownerStruct.addImpl(sema, *symImpl);
        if (equality)
            addGeneratedSelfTypeAlias(ctx, *symImpl, ownerStruct);

        SWC_RESULT(runGeneratedImplPass(ctx, sema, generatedRoot, *symImpl, ownerStruct.attributes(), true));
        SWC_RESULT(runGeneratedImplPass(ctx, sema, generatedRoot, *symImpl, ownerStruct.attributes(), false));
        symImpl->setDeclared(ctx);
        symImpl->setTyped(ctx);
        symImpl->setSemaCompleted(ctx);
        return Result::Continue;
    }
}

std::string_view SemaSpecOp::generatedLifecycleWrapperName(const SpecOpKind kind)
{
    switch (kind)
    {
        case SpecOpKind::OpDrop:
            return "swagLifecycleDropWrapper";
        case SpecOpKind::OpPostCopy:
            return "swagLifecyclePostcopyWrapper";
        case SpecOpKind::OpPostMove:
            return "swagLifecyclePostmoveWrapper";
        default:
            return {};
    }
}

std::string_view SemaSpecOp::generatedInitWrapperName()
{
    return "swagLifecycleInitWrapper";
}

// The name a generated impl block gives the type it belongs to. Nothing a user writes can collide
// with it, and it is the only spelling a generated method has for its own struct.
std::string_view SemaSpecOp::generatedSelfTypeName()
{
    return "swagSelfType";
}

bool SemaSpecOp::isGeneratedLifecycleWrapperName(const std::string_view name)
{
    if (name == generatedInitWrapperName())
        return true;

    return name == generatedLifecycleWrapperName(SpecOpKind::OpDrop) ||
           name == generatedLifecycleWrapperName(SpecOpKind::OpPostCopy) ||
           name == generatedLifecycleWrapperName(SpecOpKind::OpPostMove);
}

Result SemaSpecOp::typeCompareNeedsContentHelper(Sema& sema, bool& outResult, TypeRef typeRef)
{
    WalkPath<TypeRef> visiting;
    return typeCompareNeedsContentHelperRec(sema, outResult, typeRef, visiting);
}

bool SemaSpecOp::typeHasLifecycle(TaskContext& ctx, TypeRef typeRef, SpecOpKind kind)
{
    WalkPath<TypeRef> visiting;
    return typeHasLifecycleRec(ctx, typeRef, kind, visiting);
}

const SymbolFunction* SemaSpecOp::sharedLifecycleWrapper(const TaskContext& ctx, const SymbolStruct& ownerStruct, const SpecOpKind kind)
{
    const SymbolFunction* direct  = nullptr;
    const SymbolFunction* wrapper = nullptr;
    switch (kind)
    {
        case SpecOpKind::OpDrop:
            direct  = ownerStruct.opDrop();
            wrapper = ownerStruct.effectiveOpDrop(ctx);
            break;
        case SpecOpKind::OpPostCopy:
            direct  = ownerStruct.opPostCopy();
            wrapper = ownerStruct.effectiveOpPostCopy(ctx);
            break;
        case SpecOpKind::OpPostMove:
            direct  = ownerStruct.opPostMove();
            wrapper = ownerStruct.effectiveOpPostMove(ctx);
            break;
        default:
            SWC_UNREACHABLE();
    }

    // Without a field to run, the operator is its own wrapper.
    if (!wrapper || wrapper == direct)
        return nullptr;

    uint32_t            calls     = direct ? 1 : 0;
    uint32_t            members   = calls;
    const SymbolStruct* onlyChild = nullptr;
    for (const SymbolVariable* field : ownerStruct.fields())
    {
        const uint32_t fieldCalls = field ? countLifecycleCalls(ctx, field->typeRef(), kind) : 0;
        if (!fieldCalls)
            continue;

        const TypeInfo& fieldType = ctx.typeMgr().get(field->typeRef()).unwrapAliasTypeOrSelf(ctx);
        onlyChild                 = fieldType.isStruct() ? &fieldType.payloadSymStruct() : nullptr;
        calls += fieldCalls;
        members++;
    }

    // A struct that only holds another one runs the wrapper of that one.
    if (calls < K_SHARED_LIFECYCLE_MIN_CALLS || (members == 1 && onlyChild && !ownerStruct.isTagged()))
        return nullptr;
    return wrapper;
}

Result SemaSpecOp::addLifecycleCallDependencies(Sema& sema, TypeRef typeRef, SpecOpKind kind)
{
    // A conditional operator may disappear when its impl finishes. Record the candidates
    // now; CodeGenJob resolves them before publishing ordinary calls and emitting the caller.
    RefSet<TypeRef> visited;
    return addTypeCallDependenciesRec(sema, typeRef, kind, visited);
}

Result SemaSpecOp::addDefaultInitCallDependencies(Sema& sema, TypeRef typeRef)
{
    if (!sema.isCurrentFunction())
        return Result::Continue;
    RefSet<TypeRef> visited;
    return addTypeCallDependenciesRec(sema, typeRef, SpecOpKind::None, visited);
}

Result SemaSpecOp::addImplicitLifecycleCallDependencies(Sema& sema, const SymbolFunction& function)
{
    // A prototype owns no runtime storage. Completing its parameter types here can
    // wait on a later declaration in the same source walk.
    if (function.isForeign() || function.isEmpty())
        return Result::Continue;
    SWC_ASSERT(sema.currentFunction() == &function);
    for (const SpecOpKind kind : {SpecOpKind::OpDrop, SpecOpKind::OpPostCopy, SpecOpKind::OpPostMove})
    {
        RefSet<TypeRef> readinessVisited;
        RefSet<TypeRef> effectsVisited;
        // Runtime aggregate temporaries are registered as locals too. Pointer and
        // reference parameters are ignored by the same concrete-value type walk.
        for (const SymbolVariable* parameter : function.parameters())
        {
            if (parameter)
                SWC_RESULT(addTypeCallDependenciesRec(sema, parameter->typeRef(), kind, readinessVisited, false));
        }
        for (const SymbolVariable* local : function.localVariables())
        {
            if (local)
            {
                const bool observesEffects = kind == SpecOpKind::OpDrop &&
                                             local->hasExtraFlag(SymbolVariableFlagsE::Initialized) &&
                                             !local->hasExtraFlag(SymbolVariableFlagsE::RetVal | SymbolVariableFlagsE::Parameter) &&
                                             !local->isClosureCapture();
                auto& visited = observesEffects ? effectsVisited : readinessVisited;
                SWC_RESULT(addTypeCallDependenciesRec(sema, local->typeRef(), kind, visited, observesEffects));
            }
        }
    }
    return Result::Continue;
}

Result SemaSpecOp::addValueTransferCallDependencies(Sema& sema, const AstNodeRef sourceRef, TypeRef destinationTypeRef, const AstModifierFlags modifiers, const bool destinationBindsReference)
{
    if (!sema.isCurrentFunction() || sourceRef.isInvalid() || destinationTypeRef.isInvalid())
        return Result::Continue;
    const TypeInfo* valueType = &sema.typeMgr().get(destinationTypeRef);
    if (const TypeInfo* unwrappedType = valueType->unwrapAliasEnumType(sema.ctx()))
        valueType = unwrappedType;
    if (valueType->isReference())
    {
        if (destinationBindsReference)
            return Result::Continue;
        valueType = &sema.typeMgr().get(valueType->payloadTypeRef());
        if (const TypeInfo* unwrappedType = valueType->unwrapAliasEnumType(sema.ctx()))
            valueType = unwrappedType;
    }
    if (!valueType->isStruct() && !valueType->isArray())
        return Result::Continue;

    destinationTypeRef = valueType->typeRef();
    // Assignment destroys the previous destination even when the replacement is
    // a constant. Declarations and conditional/literal storage have no old value.
    if (sema.curNode().is(AstNodeId::AssignStmt) && !modifiers.has(AstModifierFlagsE::NoDrop))
        SWC_RESULT(addLifecycleCallDependencies(sema, destinationTypeRef, SpecOpKind::OpDrop));
    const bool borrowsStorage = SemaHelpers::expressionBorrowsStorage(sema, sourceRef);
    if (sema.viewConstant(sourceRef).hasConstant() && !borrowsStorage)
        return Result::Continue;

    const bool moves = modifiers.hasAny({AstModifierFlagsE::Move, AstModifierFlagsE::Relocate}) ||
                       !borrowsStorage;
    return addLifecycleCallDependencies(sema, destinationTypeRef, moves ? SpecOpKind::OpPostMove : SpecOpKind::OpPostCopy);
}

Result SemaSpecOp::ensureGeneratedLifecycleFunctions(Sema& sema, SymbolStruct& ownerStruct)
{
    if (ownerStruct.generatedLifecyclePublished())
        return Result::Continue;

    const std::scoped_lock lock(ownerStruct.generatedLifecycleMutex());
    if (ownerStruct.generatedLifecyclePublished())
        return Result::Continue;

    if (hasGeneratedLifecycleWrapper(sema.ctx(), ownerStruct))
    {
        ownerStruct.publishGeneratedLifecycle();
        return Result::Continue;
    }

    if (!ownerStruct.tryMarkGeneratedLifecycleFunctions())
    {
        ownerStruct.publishGeneratedLifecycle();
        return Result::Continue;
    }

    const GeneratedLifecyclePlan plan = makeGeneratedLifecyclePlan(sema, ownerStruct);
    if (!plan.any())
    {
        ownerStruct.publishGeneratedLifecycle();
        return Result::Continue;
    }

    if (ownerStruct.isGenericInstance())
    {
        const Utf8 source = makeGeneratedLifecycleMethodsSource(sema, ownerStruct, plan);
        SWC_RESULT(declareGeneratedImplBlockSource(sema, ownerStruct, source.view(), false));
        ownerStruct.publishGeneratedLifecycle();
        return Result::Continue;
    }

    const Utf8 source = makeGeneratedLifecycleSource(sema, ownerStruct, plan);
    SWC_RESULT(declareGeneratedOperatorSource(sema, ownerStruct, source.view()));
    ownerStruct.publishGeneratedLifecycle();
    return Result::Continue;
}

// '==' on a struct that declares no 'opEquals' is lowered to a comparison of its storage, which
// answers a different question than its members do as soon as one of them compares its content
// instead of its bytes. Give that struct the member-wise 'opEquals' it needs, the same way a
// field owning an 'opDrop' gives its holder a drop wrapper, so the two answers cannot disagree.
Result SemaSpecOp::ensureGeneratedEquality(Sema& sema, SymbolStruct& ownerStruct)
{
    if (ownerStruct.generatedEqualityPublished())
        return Result::Continue;

    const std::scoped_lock lock(ownerStruct.generatedEqualityMutex());
    if (ownerStruct.generatedEqualityPublished())
        return Result::Continue;

    bool shouldGenerate = false;
    SWC_RESULT(shouldGenerateEqualityOperator(sema, shouldGenerate, ownerStruct));
    if (!ownerStruct.tryMarkGeneratedEquality() || !shouldGenerate)
    {
        ownerStruct.publishGeneratedEquality();
        return Result::Continue;
    }

    // A tagged union may be anonymous: its generated block is attached to the symbol, which names
    // the type through the generated alias rather than through a name it may not have.
    if (ownerStruct.isGenericInstance() || ownerStruct.isTagged())
    {
        const Utf8 source = makeGeneratedEqualityMethodSource(sema, ownerStruct, SemaSpecOp::generatedSelfTypeName());
        SWC_RESULT(declareGeneratedImplBlockSource(sema, ownerStruct, source.view(), true));
        ownerStruct.publishGeneratedEquality();
        return Result::Continue;
    }

    const Utf8 source = makeGeneratedEqualitySource(sema, ownerStruct);
    SWC_RESULT(declareGeneratedOperatorSource(sema, ownerStruct, source.view(), true));
    ownerStruct.publishGeneratedEquality();
    return Result::Continue;
}

Result SemaSpecOp::ensureGeneratedOperators(Sema& sema, SymbolStruct& ownerStruct)
{
    const GeneratedOperatorFlags flags = ownerStruct.attributes().generatedOperators;
    if (flags.none())
        return Result::Continue;

    if (ownerStruct.isGenericInstance())
        return validateGeneratedOperatorFieldSupport(sema, ownerStruct, flags);

    if (ownerStruct.generatedOperatorsPublished())
        return Result::Continue;

    const std::scoped_lock lock(ownerStruct.generatedOperatorsMutex());
    if (ownerStruct.generatedOperatorsPublished())
        return Result::Continue;

    if (!ownerStruct.tryMarkGeneratedOperators())
    {
        ownerStruct.publishGeneratedOperators();
        return Result::Continue;
    }

    SWC_RESULT(validateGeneratedOperatorDuplicates(sema, ownerStruct, flags));
    if (!ownerStruct.isGenericRoot())
        SWC_RESULT(validateGeneratedOperatorFieldSupport(sema, ownerStruct, flags));

    const Utf8 source = makeGeneratedOperatorsSource(sema, ownerStruct, flags);
    SWC_RESULT(declareGeneratedOperatorSource(sema, ownerStruct, source.view()));
    ownerStruct.publishGeneratedOperators();
    return Result::Continue;
}

SWC_END_NAMESPACE();

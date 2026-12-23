#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantIntrinsic.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaEscape.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaJIT.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Helpers/SemaSymbolLookup.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Match/Match.h"
#include "Compiler/Sema/Match/MatchContext.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool isNestedUfcsReceiverValue(Sema& sema, AstNodeRef nodeRef, const SemaNodeView& view)
    {
        if (view.sym())
        {
            if (view.sym()->isNamespace() || view.sym()->isModule())
                return false;
            if (view.sym()->isVariable())
                return true;
        }

        if (sema.isValue(nodeRef))
            return true;

        // The resolved expression type is the most reliable signal here. Some receiver
        // expressions (for example enum-value member accesses or inlined clones) can still
        // carry a type symbol on the node while already having a concrete non-type result.
        if (view.type() && !view.type()->isType())
            return true;

        return false;
    }

    bool isNestedUfcsReceiverValue(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return false;

        return isNestedUfcsReceiverValue(sema, nodeRef, sema.viewTypeSymbol(nodeRef));
    }

    AstNodeRef resolvedUfcsReceiverArg(Sema& sema, AstNodeRef nodeRef)
    {
        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        return resolvedRef.isValid() ? resolvedRef : nodeRef;
    }

    AstNodeRef resolveUfcsReceiverArg(Sema& sema, AstNodeRef calleeExprRef)
    {
        AstNodeRef resolvedCalleeRef = calleeExprRef;
        if (resolvedCalleeRef.isValid() && sema.node(resolvedCalleeRef).isNot(AstNodeId::MemberAccessExpr))
            resolvedCalleeRef = SemaHelpers::unwrapCallCalleeRef(sema, calleeExprRef);
        if (resolvedCalleeRef.isInvalid() || sema.node(resolvedCalleeRef).isNot(AstNodeId::MemberAccessExpr))
            return AstNodeRef::invalid();

        // A function-valued field is already the callable. Its containing object is
        // not an implicit argument, even when the written arguments fail to match.
        // Retrying it as UFCS can hide a nullable argument behind a false arity error.
        const SemaNodeView calleeView = sema.viewTypeSymbol(resolvedCalleeRef);
        if (calleeView.sym() && calleeView.sym()->isVariable() && calleeView.typeRef().isValid())
        {
            const TypeRef calleeTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), calleeView.typeRef());
            if (calleeTypeRef.isValid() && sema.typeMgr().get(calleeTypeRef).isFunction())
                return AstNodeRef::invalid();
        }

        const auto& outerMember = sema.node(resolvedCalleeRef).cast<AstMemberAccessExpr>();
        if (outerMember.nodeLeftRef.isInvalid())
            return AstNodeRef::invalid();

        // A leading-dot qualifier ('.IThing.setup()' inside 'with') is substituted by the
        // member access it stands for: the receiver is read from that resolved node.
        const AstNodeRef   outerLeftRef  = resolvedUfcsReceiverArg(sema, outerMember.nodeLeftRef);
        const SemaNodeView outerLeftView = sema.viewTypeSymbol(outerMember.nodeLeftRef);
        if (isNestedUfcsReceiverValue(sema, outerMember.nodeLeftRef, outerLeftView))
        {
            if (outerLeftView.type() && outerLeftView.type()->isInterface())
                return AstNodeRef::invalid();

            if (sema.node(outerLeftRef).is(AstNodeId::MemberAccessExpr))
            {
                const auto& innerMember = sema.node(outerLeftRef).cast<AstMemberAccessExpr>();
                if ((outerLeftView.sym() && outerLeftView.sym()->isImpl()) ||
                    (outerLeftView.type() && outerLeftView.type()->isInterface()))
                {
                    if (isNestedUfcsReceiverValue(sema, innerMember.nodeLeftRef))
                        return resolvedUfcsReceiverArg(sema, innerMember.nodeLeftRef);
                }
            }

            return resolvedUfcsReceiverArg(sema, outerMember.nodeLeftRef);
        }

        if (sema.node(outerLeftRef).isNot(AstNodeId::MemberAccessExpr))
            return AstNodeRef::invalid();

        const auto& innerMember = sema.node(outerLeftRef).cast<AstMemberAccessExpr>();
        if (isNestedUfcsReceiverValue(sema, innerMember.nodeLeftRef))
            return resolvedUfcsReceiverArg(sema, innerMember.nodeLeftRef);

        return AstNodeRef::invalid();
    }

    template<typename T>
    bool isAttributeContextCall(const T& node)
    {
        return node.hasFlag(AstCallExprFlagsE::AttributeContext);
    }

    bool isCallResultIgnored(const Sema& sema)
    {
        const AstNode* parent = sema.visit().parentNode();
        if (!parent)
            return false;

        if (parent->is(AstNodeId::DiscardExpr))
            return false;

        switch (parent->id())
        {
            case AstNodeId::EmbeddedBlock:
            case AstNodeId::FunctionBody:
            case AstNodeId::SwitchCaseBody:
            case AstNodeId::TopLevelBlock:
            case AstNodeId::ErrorManagementStmt:
                return true;

            default:
                return false;
        }
    }

    struct ErrorManagementPayload
    {
        bool containsFallible    = false;
        bool containsAssumedCast = false;
        bool isFallibleResult    = false;

        // Do not recheck a proof this node recorded before a dependency pause:
        // on re-entry it would make its own assertion appear redundant.
        bool notNullProofRecorded = false;
    };

    void attachFallibleWrapper(Sema& sema, AstNodeRef ownerRef, AstNodeRef targetRef, TokenId tokenId)
    {
        if (!targetRef.isValid())
            return;

        CodeGenLoweringPayload& payload = SemaHelpers::ensureCodeGenLoweringPayload(sema, targetRef);

        payload.fallibleWrapperOwnerRef = ownerRef;
        payload.fallibleWrapperTokenId  = tokenId;
    }

    void attachInlineRootFallibleWrapperIfCallLike(Sema& sema, AstNodeRef ownerRef, AstNodeRef targetRef, TokenId tokenId)
    {
        if (!targetRef.isValid())
            return;

        const AstNodeId nodeId = sema.node(targetRef).id();
        if (nodeId == AstNodeId::CallExpr)
            attachFallibleWrapper(sema, ownerRef, targetRef, tokenId);
    }

    void attachFallibleWrapperToManagedChild(Sema& sema, AstNodeRef ownerRef, AstNodeRef managedChildRef, TokenId tokenId)
    {
        switch (tokenId)
        {
            case TokenId::KwdCatch:
            case TokenId::KwdExpect:
            case TokenId::KwdAssume:
                break;

            default:
                return;
        }

        attachFallibleWrapper(sema, ownerRef, ownerRef, tokenId);
        attachInlineRootFallibleWrapperIfCallLike(sema, ownerRef, managedChildRef, tokenId);
        attachInlineRootFallibleWrapperIfCallLike(sema, ownerRef, sema.resolvedNodeRef(managedChildRef), tokenId);
    }

    SemaFrame::ErrorContextMode errorContextMode(TokenId tokenId)
    {
        switch (tokenId)
        {
            case TokenId::KwdTry:
                return SemaFrame::ErrorContextMode::Try;

            case TokenId::KwdCatch:
                return SemaFrame::ErrorContextMode::Catch;

            case TokenId::KwdExpect:
            case TokenId::KwdAssume:
                return SemaFrame::ErrorContextMode::Expect;

            default:
                return SemaFrame::ErrorContextMode::None;
        }
    }

    bool isFallibleFunctionContext(const Sema& sema)
    {
        const auto* currentFn = sema.currentFunction();
        return currentFn && currentFn->isFallible();
    }

    bool isNativeArtifactCompilerEntryContext(const Sema& sema)
    {
        const auto* currentFn = sema.currentFunction();
        if (!currentFn)
            return false;

        const AstNode* decl = currentFn->decl();
        if (!decl || decl->id() != AstNodeId::CompilerFunc)
            return false;

        switch (sema.token(decl->codeRef()).id)
        {
            case TokenId::CompilerFuncInit:
            case TokenId::CompilerFuncDrop:
            case TokenId::CompilerFuncMain:
            case TokenId::CompilerFuncPreMain:
                return true;

            default:
                return false;
        }
    }

    bool isErrorManagementResultDiscarded(const Sema& sema)
    {
        const AstNode* parent = sema.visit().parentNode();
        return parent && parent->is(AstNodeId::DiscardExpr);
    }

    bool canPropagateFallibleResult(const Sema& sema)
    {
        return isFallibleFunctionContext(sema) ||
               isNativeArtifactCompilerEntryContext(sema) ||
               sema.frame().currentErrorContextMode() != SemaFrame::ErrorContextMode::None;
    }

    bool hasExplicitCallErrorHandler(Sema& sema)
    {
        const AstNodeRef scopeRef = sema.frame().currentErrorScope();
        if (scopeRef.isInvalid())
            return false;

        const AstNode& scope = sema.node(scopeRef);

        // A block chooses where errors go; each call still spells that it can fail.
        if (const auto* stmt = scope.safeCast<AstErrorManagementStmt>())
            return sema.node(stmt->nodeBodyRef).isNot(AstNodeId::EmbeddedBlock) &&
                   sema.node(stmt->nodeBodyRef).isNot(AstNodeId::ParallelForStmt);

        return true;
    }

    // The function whose body wrote the code being analyzed. An ordinary inline expansion keeps
    // its callee's error handling, while a macro or mixin body is code the caller owns.
    const SymbolFunction* errorHandlingOwner(const Sema& sema)
    {
        for (const auto* payload = SemaHelpers::effectiveInlinePayload(sema); payload; payload = payload->parentInlinePayload)
        {
            const auto* sourceFunction = payload->sourceFunction;
            if (sourceFunction && !sourceFunction->attributes().hasMacroOrMixin())
                return sourceFunction;
        }

        return sema.currentFunction();
    }

    bool propagatesImplicitly(const Sema& sema)
    {
        const SymbolFunction* owner = errorHandlingOwner(sema);
        return owner && owner->attributes().hasRtFlag(RtAttributeFlagsE::Propagate);
    }

    // Swag.Propagate accepts an unmarked fallible expression as an implicit try.
    // Codegen already targets the nearest handler.
    bool acceptFallibleExpression(Sema& sema)
    {
        return hasExplicitCallErrorHandler(sema) || propagatesImplicitly(sema);
    }

    // In a 'Swag.Propagate' body a written 'try' does what the unmarked call already does.
    // Only the body's own analysis reports it, not each inline expansion of that body.
    void reportRedundantTry(Sema& sema)
    {
        // Check the attribute before searching for an inline context.
        const SymbolFunction* owner = sema.currentFunction();
        if (!owner || !owner->attributes().hasRtFlag(RtAttributeFlagsE::Propagate))
            return;
        if (SemaHelpers::effectiveInlinePayload(sema))
            return;

        auto diag = SemaError::report(sema, DiagnosticId::sema_warn_redundant_try, sema.curNode().codeRef());
        diag.addArgument(Diagnostic::ARG_SYM, sema.currentFunction()->name(sema.ctx()));
        diag.report(sema.ctx());
    }

    Result reportOutsideFallibleContext(Sema& sema, AstNodeRef errorRef, DiagnosticId id)
    {
        auto diag = SemaError::report(sema, id, errorRef);
        if (const auto* currentFn = sema.currentFunction())
        {
            const AstNode* decl = currentFn->decl();
            if (decl && decl->is(AstNodeId::CompilerFunc))
            {
                const std::string_view hook = Token::toName(sema.token(decl->codeRef()).id);
                diag.addArgument(Diagnostic::ARG_WHAT, hook);
                diag.addNote(DiagnosticId::sema_note_function_declared_here);
                diag.last().addArgument(Diagnostic::ARG_WHAT, hook);
                diag.last().addSpan(decl->codeRange(sema.ctx()));
            }
            else if (decl)
            {
                SemaError::addSymbolNote(sema.ctx(), diag, DiagnosticId::sema_note_function_declared_here, *currentFn);
            }
        }
        diag.report(sema.ctx());

        return Result::Error;
    }

    Result reportFallibleCallRequiresContext(Sema& sema, const SymbolFunction& fn, AstNodeRef errorRef)
    {
        const Symbol* callable = &fn;
        if (const auto* call = sema.node(errorRef).safeCast<AstCallExpr>())
        {
            const Symbol* callee = sema.viewSymbol(call->nodeExprRef).sym();
            if (callee && callee->isVariable())
                callable = callee;
        }

        auto diag = SemaError::report(sema, DiagnosticId::sema_err_fallible_call_requires_handler, errorRef);
        diag.addArgument(Diagnostic::ARG_SYM, callable->name(sema.ctx()));
        SemaError::addSymbolNote(sema.ctx(), diag, DiagnosticId::sema_note_function_declared_here, *callable);
        diag.report(sema.ctx());

        return Result::Error;
    }

    const SymbolFunction* calledFunctionFromNode(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return nullptr;

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
        if (resolvedRef.isInvalid())
            return nullptr;

        const AstNode& resolvedNode = sema.node(resolvedRef);
        if (resolvedNode.isNot(AstNodeId::CallExpr) &&
            resolvedNode.isNot(AstNodeId::IntrinsicCallExpr))
            return nullptr;

        const Symbol* sym = sema.viewSymbol(resolvedRef).sym();
        if (!sym || !sym->isFunction())
            return nullptr;

        return &sym->cast<SymbolFunction>();
    }

    Result reportErrorManagementOperandNotFallible(Sema& sema, AstNodeRef errorRef, AstNodeRef childRef)
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_error_mgmt_operand_not_fallible, errorRef);
        diag.addArgument(Diagnostic::ARG_TOK, Diagnostic::tokenErrorString(sema.ctx(), sema.curNode().codeRef()));

        const auto* fn = calledFunctionFromNode(sema, childRef);
        if (fn && !fn->isFallible())
            SemaError::addSymbolNote(sema.ctx(), diag, DiagnosticId::sema_note_function_declared_here, *fn);

        diag.report(sema.ctx());

        return Result::Error;
    }

    void markCurrentErrorScopeFallible(Sema& sema)
    {
        const AstNodeRef errorScopeRef = sema.frame().currentErrorScope();
        if (errorScopeRef.isInvalid())
            return;

        sema.ensureSemaPayload<ErrorManagementPayload>(errorScopeRef).containsFallible = true;
    }

    // A `fail` in expression position produces the value its binding expects; in statement
    // position nothing consumes it.
    TypeRef preferredFailResultType(Sema& sema)
    {
        const std::span<const TypeRef> bindingTypes = sema.frame().bindingTypes();
        return bindingTypes.empty() ? sema.typeMgr().typeVoid() : bindingTypes.back();
    }

    TypeRef notNullUnwrappedTypeRef(Sema& sema, AstNodeRef managedChildRef)
    {
        if (managedChildRef.isInvalid())
            return TypeRef::invalid();

        const AstNodeRef resolvedChildRef = sema.resolvedNodeRef(managedChildRef);
        if (resolvedChildRef.isInvalid())
            return TypeRef::invalid();

        SemaNodeView childView = sema.viewStored(resolvedChildRef, SemaNodeViewPartE::Type);
        if (!childView.typeRef().isValid())
            childView = sema.viewType(resolvedChildRef);
        if (!childView.typeRef().isValid())
            return TypeRef::invalid();

        // Remove nullability inside a reference while preserving its move-reference
        // shape and qualifiers; dropping the reference would change its payload.
        const TypeInfo& outerType = SemaHelpers::aliasEnumType(sema, childView);
        if (outerType.isReference())
        {
            const TypeInfo& pointeeType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), outerType.payloadTypeRef());
            if (!pointeeType.isNullable())
                return TypeRef::invalid();

            TypeInfo nonNullPointee = pointeeType;
            nonNullPointee.removeFlag(TypeInfoFlagsE::Nullable);
            return sema.typeMgr().addType(TypeInfo::makeMoveReference(sema.typeMgr().addType(nonNullPointee), outerType.flags()));
        }

        if (!outerType.isNullable())
            return TypeRef::invalid();

        TypeInfo resultType = outerType;
        resultType.removeFlag(TypeInfoFlagsE::Nullable);
        return sema.typeMgr().addType(resultType);
    }

    Result setupNotNullUnwrap(Sema& sema, AstNodeRef managedChildRef, ErrorManagementPayload& payload)
    {
        const AstNodeRef resolvedChildRef = sema.resolvedNodeRef(managedChildRef);
        SWC_RESULT(SemaCheck::isValue(sema, resolvedChildRef));

        auto& codeGenPayload = SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef());

        codeGenPayload.notNullUnwrap = true;

        // Every conditional operand has its own frame, so the proof lasts only for the region
        // where the assertion is guaranteed to execute.
        SemaHelpers::killNarrowPathAfterStatement(sema, managedChildRef, true);
        payload.notNullProofRecorded = true;

        return SemaHelpers::setupRuntimeSafetyPanic(sema, sema.curNodeRef(), Runtime::SafetyWhat::Expect, sema.curNode().codeRef());
    }

    Result semaErrorManagementPreNodeCommon(Sema& sema)
    {
        sema.ensureSemaPayload<ErrorManagementPayload>(sema.curNodeRef());
        return Result::Continue;
    }

    Result registerCatchOwner(Sema& sema, const AstNode& node, SymbolVariable*& ownerSym, IdentifierManager::RuntimeFunctionKind helperKind, size_t parameterIndex)
    {
        SymbolFunction* helper = nullptr;
        SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(helper, sema, helperKind, node.codeRef()));
        SWC_ASSERT(parameterIndex < helper->parameters().size());
        if (parameterIndex >= helper->parameters().size())
            return Result::Error;

        const TypeInfo& parameterType = sema.typeMgr().get(helper->parameters()[parameterIndex]->typeRef());
        SWC_ASSERT(parameterType.isValuePointer());
        if (!parameterType.isValuePointer())
            return Result::Error;

        if (!ownerSym)
            ownerSym = &SemaHelpers::registerUniqueRuntimeStorageSymbol(sema, node, "__catch_owner");

        return SemaHelpers::ensureRuntimeStorageDeclaredAndCompleted(sema, *ownerSym, parameterType.payloadTypeRef());
    }

    // 'as name' declares a new name. When a variable already carries it, the program most
    // likely meant the former retention spelling, which is 'into name' now.
    Result checkCatchBindingIsNewName(Sema& sema, const AstNode& node, TokenRef errNameTokRef)
    {
        const SourceCodeRef nameRef{node.srcViewRef(), errNameTokRef};

        MatchContext lookUpCxt;
        lookUpCxt.codeRef                = nameRef;
        lookUpCxt.noWaitOnEmpty          = true;
        lookUpCxt.noWaitOnPendingSymbols = true;
        if (Match::match(sema, lookUpCxt, SemaHelpers::resolveIdentifier(sema, nameRef)) != Result::Continue)
            return Result::Continue;

        for (const Symbol* other : lookUpCxt.symbols())
        {
            if (!other->isVariable())
                continue;

            auto diag = SemaError::report(sema, DiagnosticId::sema_err_catch_as_names_variable, nameRef);
            diag.addNote(DiagnosticId::sema_note_other_definition);
            diag.last().addSpan(other->codeRange(sema.ctx()));
            diag.report(sema.ctx());
            return Result::Error;
        }

        return Result::Continue;
    }

    // The public any is a view. Its hidden owner lives only for this failure handler.
    Result registerCatchErrCapture(Sema& sema, const AstNode& node, TokenRef errNameTokRef)
    {
        // Dependency waits may pause this node. Cache its symbol before any yield,
        // then repeat only the idempotent storage and dependency steps on resume.
        auto&           lowering = SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef());
        SymbolVariable* errSym   = lowering.errBindingSym;
        if (!errSym)
        {
            // A fresh local in the handler scope: clear any caller lookup override.
            errSym = &SemaHelpers::withoutLookupOverride(sema, [&]() -> SymbolVariable& { return SemaHelpers::registerSymbol<SymbolVariable>(sema, node, errNameTokRef); });

            // registerSymbol attaches err to this node, which would leak any
            // into its type view. Name lookup uses scope storage, so detach the symbol.
            sema.setSymbolList(sema.curNodeRef(), std::span<Symbol*>{});
            lowering.errBindingSym = errSym;
        }

        const TypeRef errTypeRef = sema.typeMgr().typeAny();
        SWC_RESULT(SemaHelpers::ensureRuntimeStorageDeclaredAndCompleted(sema, *errSym, errTypeRef));

        SWC_RESULT(registerCatchOwner(sema, node, lowering.errOwnerSym, IdentifierManager::RuntimeFunctionKind::BindErr, 1));

        SemaEscapeInfo borrow;
        borrow.kind = SemaEscapeKind::Local;

        // The visible binding has exactly the hidden owner's lexical lifetime. Use its name
        // and source token in diagnostics rather than exposing compiler-generated storage.
        borrow.sourceVar        = errSym;
        borrow.sourceRef        = sema.curNodeRef();
        borrow.typeRef          = errTypeRef;
        borrow.viaOwnedPayload  = true;
        borrow.viaErasedPayload = true;

        sema.setVariableEscapeInfo(*errSym, borrow);

        return SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::ClearErr, node.codeRef());
    }

    // 'into owner' names the 'Swag.Error' place itself; the runtime stores through its address.
    Result checkPersistentCatchOwner(Sema& sema, AstNodeRef captureRef)
    {
        if (captureRef.isInvalid())
            return Result::Continue;

        SymbolFunction* storeErr = nullptr;
        SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(storeErr, sema, IdentifierManager::RuntimeFunctionKind::StoreErr, sema.curNode().codeRef()));
        SWC_RESULT(SemaCheck::isValue(sema, captureRef));

        const TypeInfo&    ownerPointerType = sema.typeMgr().get(storeErr->parameters()[0]->typeRef());
        const SemaNodeView owner            = sema.viewNodeTypeConstant(captureRef);
        const TypeRef      ownerTypeRef     = owner.typeRef();
        if (sema.isLValue(captureRef) && ownerTypeRef.isValid() && sema.typeMgr().get(ownerTypeRef).unwrapAliasTypeOrSelf(sema.ctx()).typeRef() == ownerPointerType.payloadTypeRef())
            return Result::Continue;

        return SemaError::raiseTypeArgumentError(sema, DiagnosticId::sema_err_catch_owner_not_error_variable, captureRef, ownerTypeRef);
    }

    Result notePersistentCatchMutation(Sema& sema, AstNodeRef captureRef)
    {
        if (captureRef.isInvalid())
            return Result::Continue;
        SymbolFunction* storeErr = nullptr;
        SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(storeErr, sema, IdentifierManager::RuntimeFunctionKind::StoreErr, sema.curNode().codeRef()));
        SemaEscape::noteBorrowInvalidation(sema, sema.curNodeRef(), captureRef, *storeErr);
        return Result::Continue;
    }

    Result semaErrorManagementPreNodeChildCommon(Sema& sema, AstNodeRef managedChildRef, const AstNodeRef& childRef)
    {
        if (childRef != managedChildRef || childRef.isInvalid())
            return Result::Continue;

        auto          frame   = sema.frame();
        const TokenId tokenId = sema.token(sema.curNode().codeRef()).id;

        // A presence assertion is not an error handler: fallibles inside its operand keep the
        // surrounding error context (`try`/`catch`/... must be spelled explicitly).
        if (Token::isPresenceAssertion(tokenId))
            return Result::Continue;

        frame.setCurrentErrorContext(sema.curNodeRef(), errorContextMode(tokenId));
        sema.pushFramePopOnPostChild(std::move(frame), childRef);

        return Result::Continue;
    }

    // Report a redundant assertion only in its original source context. Generic
    // instances, inline clones and macro expansions may become non-null at a call
    // site even when the source needs the assertion.
    Result reportNotNullAlreadyProven(Sema& sema, AstNodeRef operandRef, const SemaNodeView& operandView)
    {
        // An argument clone can deliberately restore the caller's non-inline lookup
        // context. It is still a clone, and its original expression was already checked.
        if (sema.frame().currentInlinePayload() || SemaHelpers::effectiveInlinePayload(sema))
            return Result::Continue;

        const SymbolFunction* fn = sema.currentFunction();
        if (fn && (fn->isGenericInstance() || fn->isGenericRoot()))
            return Result::Continue;
        if (fn && fn->ownerStruct() && (fn->ownerStruct()->isGenericInstance() || fn->ownerStruct()->isGenericRoot()))
            return Result::Continue;

        auto diag = SemaError::report(sema, DiagnosticId::sema_err_notnull_already_proven, operandRef);
        diag.addArgument(Diagnostic::ARG_TYPE, operandView.typeRef());
        diag.addArgument(Diagnostic::ARG_TOK, Token::toName(sema.token(sema.curNode().codeRef()).id));
        diag.report(sema.ctx());

        return Result::Error;
    }

    Result semaErrorManagementPostNodeCommon(Sema& sema, AstNodeRef managedChildRef)
    {
        auto&         payload = sema.ensureSemaPayload<ErrorManagementPayload>(sema.curNodeRef());
        const Token&  tok     = sema.token(sema.curNode().codeRef());
        const TokenId tokenId = tok.id;

        if (tokenId == TokenId::KwdTry && !canPropagateFallibleResult(sema))
            return reportOutsideFallibleContext(sema, sema.curNodeRef(), DiagnosticId::sema_err_try_outside_fallible_context);
        if (tok.id == TokenId::KwdTry)
            reportRedundantTry(sema);

        // Presence assertions unwrap nullable values and install a safety panic for null.
        // It preserves the surrounding error context, so fallible operands still
        // need their own handler.
        if (Token::isPresenceAssertion(tokenId))
        {
            // On a tagged-union payload, '!' asserts the case instead of presence.
            bool taggedAssertion = false;
            SWC_RESULT(SemaTagged::checkCaseAssertion(sema, managedChildRef, taggedAssertion));
            if (taggedAssertion)
                return Result::Continue;

            if (notNullUnwrappedTypeRef(sema, managedChildRef).isValid())
            {
                // The declared type permits unwrapping, but live flow facts may
                // already prove non-null. Check once: on re-entry the proof may
                // come from this assertion itself.
                const AstNodeRef narrowedRef = payload.notNullProofRecorded ? AstNodeRef::invalid() : sema.resolvedNodeRef(managedChildRef);
                if (narrowedRef.isValid())
                {
                    const SemaNodeView liveView = sema.viewType(narrowedRef);
                    if (liveView.type() && !liveView.type()->unwrapAliasEnumTypeOrSelf(sema.ctx()).isNullable())
                        SWC_RESULT(reportNotNullAlreadyProven(sema, narrowedRef, liveView));
                }

                return setupNotNullUnwrap(sema, managedChildRef, payload);
            }

            const AstNodeRef resolvedChildRef = sema.resolvedNodeRef(managedChildRef);
            if (resolvedChildRef.isValid())
            {
                const SemaNodeView childView = sema.viewType(resolvedChildRef);
                if (childView.typeRef().isValid())
                {
                    SWC_RESULT(SemaCheck::isValue(sema, resolvedChildRef));
                    SWC_RESULT(reportNotNullAlreadyProven(sema, resolvedChildRef, childView));

                    SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef()).notNullUnwrap = true;

                    return Result::Continue;
                }
            }

            // A generic function, or an overload set, has no type before a call selects an instance.
            // Asserting its presence is an error of its own: 'apply!(4)' is not a call of 'apply'.
            const SemaNodeView symbolView = sema.viewNodeSymbolList(managedChildRef);
            for (const Symbol* symbol : symbolView.symbols())
            {
                if (!symbol || !symbol->isFunction())
                    continue;

                auto diag = SemaError::report(sema, DiagnosticId::sema_err_notnull_operand_function, managedChildRef);
                diag.addArgument(Diagnostic::ARG_TOK, Token::toName(tokenId));
                diag.addArgument(Diagnostic::ARG_VALUE, symbol->name(sema.ctx()));
                diag.report(sema.ctx());
                return Result::Error;
            }

            // An invalid or untyped child already emitted its own diagnostic. Avoid
            // adding a secondary "notnull operand" error that hides the root cause.
            return Result::Error;
        }

        // Cast invariants use their own lowering; a cast-only assumption needs no error frame.
        if (tokenId == TokenId::KwdAssume && payload.containsAssumedCast && !payload.containsFallible)
            return Result::Continue;
        if (!payload.containsFallible)
            return reportErrorManagementOperandNotFallible(sema, sema.curNodeRef(), managedChildRef);

        payload.isFallibleResult = tokenId == TokenId::KwdTry;
        if (payload.isFallibleResult)
            markCurrentErrorScopeFallible(sema);

        switch (tokenId)
        {
            case TokenId::KwdCatch:
            {
                auto& lowering = SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef());
                SWC_RESULT(registerCatchOwner(sema, sema.curNode(), lowering.errHandlerOwnerSym, IdentifierManager::RuntimeFunctionKind::CatchErr, 0));
                SWC_RESULT(SemaHelpers::requireRuntimeCatchScopeDependencies(sema, sema.curNode().codeRef()));

                break;
            }

            case TokenId::KwdAssume:
                if (!sema.frame().currentAttributes().hasRuntimeSafety(sema.runtimeSafetyGuards(), Runtime::SafetyWhat::Assume))
                    break;

                SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef()).addRuntimeSafety(Runtime::SafetyWhat::Assume);
                [[fallthrough]];
            case TokenId::KwdExpect:
                SWC_RESULT(SemaHelpers::requireRuntimePopScopeDependencies(sema, sema.curNode().codeRef()));
                SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::FailedExpect, sema.curNode().codeRef()));
                break;

            default:
                break;
        }

        attachFallibleWrapperToManagedChild(sema, sema.curNodeRef(), managedChildRef, tokenId);

        return Result::Continue;
    }
}

namespace
{
    using SemaHelpers::unwrapBindingType;

    const SymbolFunction* resolveCalledFunction(Sema& sema, Symbol* sym)
    {
        if (!sym)
            return nullptr;
        if (sym->isFunction())
            return &sym->cast<SymbolFunction>();
        if (sym->isAlias())
            return resolveCalledFunction(sema, const_cast<Symbol*>(sym->cast<SymbolAlias>().aliasedSymbol()));
        if (sym->isVariable())
            return SemaHelpers::callableTypeFunction(sema.ctx(), sym->typeRef());

        return nullptr;
    }

    bool hasCallableCalleeSymbols(Sema& sema, std::span<Symbol* const> symbols)
    {
        for (Symbol* sym : symbols)
        {
            if (resolveCalledFunction(sema, sym))
                return true;
        }

        return false;
    }

    bool canConsumeTrailingCodeBlockSyntax(Sema& sema, const SymbolFunction& fn)
    {
        if (fn.isClosure() || fn.isForeign())
            return false;

        const AttributeList& attributes = fn.attributes();
        if (attributes.hasMacroOrMixin())
            return true;

        return SemaInline::canInlineCall(sema, fn);
    }

    void collectQuotedCalleeBaseSymbols(Sema& sema, const AstNode& calleeNode, SmallVector<Symbol*>& outSymbols)
    {
        AstNodeRef baseRef = AstNodeRef::invalid();
        if (const auto* quotedExpr = calleeNode.safeCast<AstQuotedExpr>())
            baseRef = quotedExpr->nodeExprRef;
        else if (const auto* genericArgList = calleeNode.safeCast<AstGenericArgListExpr>())
            baseRef = genericArgList->nodeExprRef;
        else
            return;

        if (baseRef.isInvalid())
            return;

        SemaNodeView baseView(sema, baseRef, SemaNodeViewPartE::Symbol);
        baseView.getSymbols(outSymbols);
        if (!outSymbols.empty())
            return;

        baseView.compute(sema, baseRef, SemaNodeViewPartE::Symbol, SemaNodeViewResolveE::Stored);
        baseView.getSymbols(outSymbols);
    }

    void collectMemberCalleeSymbols(Sema& sema, const AstNode& calleeNode, SmallVector<Symbol*>& outSymbols)
    {
        AstNodeRef memberNameRef = AstNodeRef::invalid();
        if (const auto* memberAccess = calleeNode.safeCast<AstMemberAccessExpr>())
            memberNameRef = SemaHelpers::unwrapCallCalleeRef(sema, memberAccess->nodeRightRef);
        else if (const auto* autoMemberAccess = calleeNode.safeCast<AstAutoMemberAccessExpr>())
            memberNameRef = SemaHelpers::unwrapCallCalleeRef(sema, autoMemberAccess->nodeIdentRef);
        else
            return;

        if (memberNameRef.isInvalid())
            return;

        SemaNodeView memberView(sema, memberNameRef, SemaNodeViewPartE::Symbol);
        memberView.getSymbols(outSymbols);
        if (!outSymbols.empty())
            return;

        memberView.compute(sema, memberNameRef, SemaNodeViewPartE::Symbol, SemaNodeViewResolveE::Stored);
        memberView.getSymbols(outSymbols);
    }

    void collectCalleeSymbolsWithFallback(Sema& sema, const SemaNodeView& nodeCallee, SmallVector<Symbol*>& outSymbols)
    {
        nodeCallee.getSymbols(outSymbols);
        if (hasCallableCalleeSymbols(sema, outSymbols))
            return;

        {
            SmallVector<Symbol*> quotedSymbols;
            collectQuotedCalleeBaseSymbols(sema, *nodeCallee.node(), quotedSymbols);
            if (hasCallableCalleeSymbols(sema, quotedSymbols.span()))
            {
                outSymbols = std::move(quotedSymbols);
                return;
            }
        }

        SmallVector<Symbol*> memberSymbols;
        collectMemberCalleeSymbols(sema, *nodeCallee.node(), memberSymbols);
        if (hasCallableCalleeSymbols(sema, memberSymbols.span()))
            outSymbols = std::move(memberSymbols);

        if (outSymbols.empty() && sema.isValue(nodeCallee.nodeRef()))
        {
            if (auto* symFunc = SemaHelpers::callableTypeFunction(sema.ctx(), nodeCallee.typeRef()))
                outSymbols.push_back(symFunc);
        }
    }

    bool isVoidCodeBlockParameter(Sema& sema, const SymbolVariable& param)
    {
        const TypeInfo& paramType = param.type(sema.ctx());
        return paramType.isCodeBlock() && paramType.payloadTypeRef() == sema.typeMgr().typeVoid();
    }

    bool isVoidCodeBlockParameter(Sema& sema, const SemaGeneric::GenericFunctionParamDesc& param)
    {
        if (!param.resolvedTypeRef.isValid())
            return false;

        const TypeInfo& paramType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), param.resolvedTypeRef);
        return paramType.isCodeBlock() && paramType.payloadTypeRef() == sema.typeMgr().typeVoid();
    }

    template<typename FindParamIndex>
    bool hasExplicitLastArgumentBinding(Sema& sema, size_t paramCount, std::span<const AstNodeRef> args, AstNodeRef ufcsArg, FindParamIndex findParamIndex)
    {
        if (paramCount == 0)
            return false;
        if (args.empty())
            return ufcsArg.isValid() && paramCount == 1;

        std::vector<uint8_t> assigned;
        size_t               positionalCount = 0;
        size_t               unassignedCount = paramCount - (ufcsArg.isValid() ? 1 : 0);

        for (const AstNodeRef argRef : args)
        {
            const AstNode& argNode = sema.node(argRef);
            if (!argNode.is(AstNodeId::NamedArgument))
            {
                ++positionalCount;
                continue;
            }

            const IdentifierRef idRef      = sema.idMgr().addIdentifier(sema.ctx(), argNode.codeRef());
            size_t              paramIndex = 0;
            if (findParamIndex(idRef, paramIndex))
            {
                if (assigned.empty())
                {
                    assigned.resize(paramCount, 0);
                    if (ufcsArg.isValid())
                        assigned[0] = 1;
                }

                if (!assigned[paramIndex])
                {
                    assigned[paramIndex] = 1;
                    --unassignedCount;
                }
            }
        }

        // An unnamed argument reaches the last parameter only after filling every remaining slot.
        return (!assigned.empty() && assigned.back() != 0) || positionalCount >= unassignedCount;
    }

    bool hasExplicitLastArgumentBinding(Sema& sema, const SymbolFunction& fn, std::span<const AstNodeRef> args, AstNodeRef ufcsArg)
    {
        const auto& params = fn.parameters();
        return hasExplicitLastArgumentBinding(sema, params.size(), args, ufcsArg, [&fn](IdentifierRef idRef, size_t& outIndex) {
            return fn.tryGetParameterIndexByName(outIndex, idRef);
        });
    }

    bool hasExplicitLastArgumentBinding(Sema& sema, std::span<const SemaGeneric::GenericFunctionParamDesc> params, std::span<const AstNodeRef> args, AstNodeRef ufcsArg)
    {
        return hasExplicitLastArgumentBinding(sema, params.size(), args, ufcsArg, [params](IdentifierRef idRef, size_t& outIndex) {
            for (size_t paramIndex = 0; paramIndex < params.size(); ++paramIndex)
            {
                if (params[paramIndex].idRef == idRef)
                {
                    outIndex = paramIndex;
                    return true;
                }
            }

            return false;
        });
    }

    TypeRef consumableTrailingCodeBlockPayloadType(Sema& sema, const SymbolFunction& fn, std::span<const AstNodeRef> args, AstNodeRef ufcsArg)
    {
        if (!canConsumeTrailingCodeBlockSyntax(sema, fn))
            return TypeRef::invalid();

        SmallVector<SemaGeneric::GenericFunctionParamDesc> paramDescs;
        SemaGeneric::collectFunctionParamDescs(sema, fn, paramDescs);
        if (!paramDescs.empty())
        {
            if (isVoidCodeBlockParameter(sema, paramDescs.back()))
            {
                if (hasExplicitLastArgumentBinding(sema, paramDescs.span(), args, ufcsArg))
                    return TypeRef::invalid();

                return sema.typeMgr().typeVoid();
            }
        }

        const auto& params = fn.parameters();
        if (!params.empty())
        {
            if (!isVoidCodeBlockParameter(sema, *params.back()))
                return TypeRef::invalid();
            if (hasExplicitLastArgumentBinding(sema, fn, args, ufcsArg))
                return TypeRef::invalid();

            return params.back()->type(sema.ctx()).payloadTypeRef();
        }

        return TypeRef::invalid();
    }

    AstNodeRef findTrailingCodeBlockSibling(Sema& sema, AstNodeRef callRef)
    {
        AstNodeRef searchRef = callRef;
        for (size_t up = 0;; ++up)
        {
            const AstNode* parentNode = sema.visit().parentNode(up);
            if (!parentNode)
                return AstNodeRef::invalid();

            SpanRef childrenRef;
            switch (parentNode->id())
            {
                case AstNodeId::EmbeddedBlock:
                    childrenRef = parentNode->cast<AstEmbeddedBlock>().spanChildrenRef;
                    break;
                case AstNodeId::FunctionBody:
                    childrenRef = parentNode->cast<AstFunctionBody>().spanChildrenRef;
                    break;
                case AstNodeId::SwitchCaseBody:
                    childrenRef = parentNode->cast<AstSwitchCaseBody>().spanChildrenRef;
                    break;
                case AstNodeId::TopLevelBlock:
                    childrenRef = parentNode->cast<AstTopLevelBlock>().spanChildrenRef;
                    break;

                case AstNodeId::ErrorManagementStmt:
                case AstNodeId::ErrorManagementExpr:
                case AstNodeId::DiscardExpr:
                    // 'expect call(args) { ... }': the prefix wraps the call, so the block
                    // follows the wrapped statement rather than the call itself.
                    searchRef = sema.visit().parentNodeRef(up);
                    if (searchRef.isInvalid())
                        return AstNodeRef::invalid();

                    continue;

                default:
                    return AstNodeRef::invalid();
            }

            const Ast& ast = sema.ast();
            if (!ast.hasSpan(childrenRef))
                return AstNodeRef::invalid();

            const auto children   = ast.nodeSpan(childrenRef);
            auto       chunk      = children.chunksBegin();
            const auto childCount = chunk.total;
            size_t     nextIndex  = 0;
            for (; chunk != children.chunksEnd(); ++chunk)
            {
                const std::span nodes(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count);
                const auto      found = std::ranges::find(nodes, searchRef);
                if (found == nodes.end())
                    continue;
                nextIndex = static_cast<size_t>(found - nodes.begin()) + 1;
                break;
            }
            if (chunk == children.chunksEnd())
                return AstNodeRef::invalid();

            for (; chunk != children.chunksEnd(); ++chunk)
            {
                const std::span nodes(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count);
                for (; nextIndex < nodes.size(); ++nextIndex)
                {
                    const AstNodeRef siblingRef = nodes[nextIndex];
                    if (siblingRef.isInvalid() || siblingRef == searchRef)
                        continue;

                    // A trailing '{ ... }' block or an explicit trailing code literal
                    // 'call(args) #code(a, b) { ... }' both bind to the call.
                    const AstNode& siblingNode = sema.node(siblingRef);
                    if (siblingNode.is(AstNodeId::EmbeddedBlock) || siblingNode.is(AstNodeId::CompilerCodeBlock))
                        return siblingRef;

                    return AstNodeRef::invalid();
                }
                nextIndex = 0;
            }

            if (parentNode->isNot(AstNodeId::EmbeddedBlock) || childCount != 1)
                return AstNodeRef::invalid();

            searchRef = sema.visit().parentNodeRef(up);
            if (searchRef.isInvalid())
                return AstNodeRef::invalid();
        }
    }

    AstNodeRef makeTrailingCodeBlockArgument(Sema& sema, AstNodeRef siblingRef, TypeRef payloadTypeRef)
    {
        if (auto* codeBlock = sema.node(siblingRef).safeCast<AstCompilerCodeBlock>())
        {
            codeBlock->payloadTypeRef = payloadTypeRef;
            return siblingRef;
        }

        auto [wrappedRef, wrappedPtr] = sema.ast().makeNode<AstNodeId::CompilerCodeBlock>(sema.node(siblingRef).tokRef());
        wrappedPtr->setCodeRef(sema.node(siblingRef).codeRef());
        wrappedPtr->nodeBodyRef    = siblingRef;
        wrappedPtr->payloadTypeRef = payloadTypeRef;

        return wrappedRef;
    }

    AstNodeRef resolveTrailingCodeBlockArgument(Sema& sema, const SemaNodeView& nodeCallee, std::span<Symbol* const> symbols, std::span<const AstNodeRef> args, AstNodeRef ufcsArg, AstNodeRef& outSiblingRef)
    {
        outSiblingRef = findTrailingCodeBlockSibling(sema, sema.curNodeRef());
        if (outSiblingRef.isInvalid())
            return AstNodeRef::invalid();

        for (Symbol* sym : symbols)
        {
            const SymbolFunction* fn = resolveCalledFunction(sema, sym);
            if (!fn)
                continue;

            const TypeRef payloadTypeRef = consumableTrailingCodeBlockPayloadType(sema, *fn, args, ufcsArg);
            if (payloadTypeRef.isValid())
                return makeTrailingCodeBlockArgument(sema, outSiblingRef, payloadTypeRef);
        }

        if (symbols.empty() && sema.isValue(nodeCallee.nodeRef()))
        {
            const auto* fn = SemaHelpers::callableTypeFunction(sema.ctx(), nodeCallee.typeRef());
            if (fn)
            {
                const TypeRef payloadTypeRef = consumableTrailingCodeBlockPayloadType(sema, *fn, args, ufcsArg);
                if (payloadTypeRef.isValid())
                    return makeTrailingCodeBlockArgument(sema, outSiblingRef, payloadTypeRef);
            }
        }

        outSiblingRef.setInvalid();
        return AstNodeRef::invalid();
    }

    const SymbolFunction* uniqueInlineFunctionForCodeArgs(Sema& sema, AstNodeRef calleeRef)
    {
        const AstNode& calleeNode = sema.node(calleeRef);
        if (calleeNode.is(AstNodeId::MemberAccessExpr) || calleeNode.is(AstNodeId::AutoMemberAccessExpr))
            return nullptr;

        const SemaNodeView   nodeCallee = sema.view(calleeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol);
        SmallVector<Symbol*> symbols;
        collectCalleeSymbolsWithFallback(sema, nodeCallee, symbols);

        if (symbols.size() != 1)
            return nullptr;

        const SymbolFunction* fn = resolveCalledFunction(sema, symbols.front());
        if (!fn || !SemaInline::canInlineCall(sema, *fn))
            return nullptr;

        return fn;
    }

    const SymbolVariable* mappedCallParameter(Sema& sema, std::span<const AstNodeRef> args, const SymbolFunction& fn, AstNodeRef childRef, AstNodeRef ufcsArg)
    {
        const auto& params = fn.parameters();
        if (params.empty())
            return nullptr;

        uint32_t paramStart = 0;
        if (ufcsArg.isValid())
        {
            if (childRef == ufcsArg)
                return params[0];

            paramStart = 1;
        }

        const AstNode& childNode = sema.node(childRef);
        if (childNode.is(AstNodeId::NamedArgument))
        {
            const IdentifierRef idRef      = sema.idMgr().addIdentifier(sema.ctx(), childNode.codeRef());
            size_t              paramIndex = 0;
            if (fn.tryGetParameterIndexByName(paramIndex, idRef, paramStart))
                return params[paramIndex];

            return nullptr;
        }

        uint32_t positionalIndex = paramStart;
        bool     seenNamed       = false;
        for (const AstNodeRef argRef : args)
        {
            const AstNode& argNode = sema.node(argRef);
            if (argNode.is(AstNodeId::NamedArgument))
            {
                seenNamed = true;
                continue;
            }

            if (seenNamed)
                return nullptr;

            if (argRef != childRef)
            {
                ++positionalIndex;
                continue;
            }

            if (positionalIndex >= params.size())
                return nullptr;

            return params[positionalIndex];
        }

        return nullptr;
    }

    template<typename T>
    const SymbolVariable* mappedCodeParameter(Sema& sema, const T& call, const SymbolFunction& fn, AstNodeRef childRef)
    {
        SmallVector<AstNodeRef> args;
        call.collectArguments(args, sema.ast());

        const AstNodeRef      ufcsArg = resolveUfcsReceiverArg(sema, call.nodeExprRef);
        const SymbolVariable* param   = mappedCallParameter(sema, args.span(), fn, childRef, ufcsArg);
        return param && param->type(sema.ctx()).isCodeBlock() ? param : nullptr;
    }

    bool isLambdaBindingExpr(Sema& sema, AstNodeRef childRef)
    {
        if (childRef.isInvalid())
            return false;

        const AstNode& childNode = sema.node(childRef);
        if (childNode.is(AstNodeId::FunctionExpr) || childNode.is(AstNodeId::ClosureExpr))
            return true;
        if (childNode.is(AstNodeId::NamedArgument))
            return isLambdaBindingExpr(sema, childNode.cast<AstNamedArgument>().nodeArgRef);
        if (childNode.is(AstNodeId::ParenExpr))
            return isLambdaBindingExpr(sema, childNode.cast<AstParenExpr>().nodeExprRef);

        return false;
    }

    bool childCanConsumeContextualBinding(Sema& sema, AstNodeRef childRef)
    {
        if (childRef.isInvalid())
            return false;

        const AstNode& childNode = sema.node(childRef);
        if (childNode.is(AstNodeId::NamedArgument))
            return childCanConsumeContextualBinding(sema, childNode.cast<AstNamedArgument>().nodeArgRef);

        return SemaHelpers::canUseContextualBinding(sema, childRef);
    }

    bool isEnumContextualBindingType(Sema& sema, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return false;

        const TypeRef enumTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), typeRef);
        if (!enumTypeRef.isValid())
            return false;

        return sema.typeMgr().get(enumTypeRef).isEnum();
    }

    // '.Case{...}' can only build a case of a tagged union, so an overload whose parameter is
    // another type does not compete for the argument.
    bool isTaggedCaseArgument(Sema& sema, AstNodeRef childRef)
    {
        const AstNode* node = &sema.node(childRef);
        if (const auto* named = node->safeCast<AstNamedArgument>())
            node = &sema.node(named->nodeArgRef);
        const auto* init = node->safeCast<AstStructInitializerList>();
        return init && sema.node(init->nodeWhatRef).is(AstNodeId::AutoMemberAccessExpr);
    }

    template<typename T>
    Result resolveCallArgumentContextBindingType(Sema& sema, const T& call, AstNodeRef childRef, TypeRef& outBindingTypeRef)
    {
        outBindingTypeRef = TypeRef::invalid();
        if (!childCanConsumeContextualBinding(sema, childRef))
            return Result::Continue;

        const SemaNodeView   nodeCallee = sema.view(call.nodeExprRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol);
        SmallVector<Symbol*> symbols;
        collectCalleeSymbolsWithFallback(sema, nodeCallee, symbols);

        SmallVector<AstNodeRef> args;
        call.collectArguments(args, sema.ast());

        const AstNodeRef ufcsArg            = resolveUfcsReceiverArg(sema, call.nodeExprRef);
        const bool       taggedCaseArgument = isTaggedCaseArgument(sema, childRef);
        for (Symbol* sym : symbols)
        {
            const SymbolFunction* fn = resolveCalledFunction(sema, sym);
            if (!fn)
                continue;

            TypeRef               paramTypeRef = TypeRef::invalid();
            const SymbolVariable* param        = mappedCallParameter(sema, args.span(), *fn, childRef, ufcsArg);
            if (param)
                paramTypeRef = param->typeRef();
            else if (fn->parameters().empty() || fn->isGenericRoot())
            {
                if (fn->isGenericRoot() && isLambdaBindingExpr(sema, childRef))
                    continue;

                SWC_RESULT(SemaGeneric::resolveFunctionCallParamType(sema, *fn, call.nodeExprRef, args.span(), ufcsArg, childRef, paramTypeRef, true));
            }

            if (!paramTypeRef.isValid())
                continue;
            if (taggedCaseArgument && !SemaTagged::unionOf(sema.ctx(), paramTypeRef))
                continue;
            // An erased root has a single signature once 'T' is deduced, so its parameters
            // type a literal as a plain function's would.
            if (fn->isGenericRoot() && !fn->isErasedGenericRoot() && !isEnumContextualBindingType(sema, paramTypeRef))
                continue;

            if (outBindingTypeRef.isInvalid())
            {
                outBindingTypeRef = paramTypeRef;
                continue;
            }

            if (outBindingTypeRef != paramTypeRef)
            {
                outBindingTypeRef = TypeRef::invalid();
                return Result::Continue;
            }
        }

        return Result::Continue;
    }

    template<typename T>
    Result resolveCallArgumentLambdaBindingType(Sema& sema, const T& call, AstNodeRef childRef, TypeRef& outBindingTypeRef)
    {
        outBindingTypeRef = TypeRef::invalid();

        // Named and parenthesized values need lambda context only when they wrap a lambda.
        // Resolving an ordinary value's dependent parameter type here precedes deduction.
        if (!isLambdaBindingExpr(sema, childRef))
            return Result::Continue;

        const SemaNodeView   nodeCallee = sema.view(call.nodeExprRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol);
        SmallVector<Symbol*> symbols;
        collectCalleeSymbolsWithFallback(sema, nodeCallee, symbols);

        SmallVector<AstNodeRef> args;
        call.collectArguments(args, sema.ast());

        const AstNodeRef ufcsArg        = resolveUfcsReceiverArg(sema, call.nodeExprRef);
        TypeRef          compareTypeRef = TypeRef::invalid();

        for (Symbol* sym : symbols)
        {
            const SymbolFunction* fn = resolveCalledFunction(sema, sym);
            if (!fn)
                continue;

            TypeRef               paramTypeRef = TypeRef::invalid();
            const SymbolVariable* param        = mappedCallParameter(sema, args.span(), *fn, childRef, ufcsArg);
            if (param)
                paramTypeRef = param->typeRef();
            else if (fn->parameters().empty())
                SWC_RESULT(SemaGeneric::resolveFunctionCallParamType(sema, *fn, call.nodeExprRef, args.span(), ufcsArg, childRef, paramTypeRef));

            if (!paramTypeRef.isValid())
                continue;

            // A callback connected to a signal receives the owner of the field it is called on.
            const SymbolStruct* signalStruct = fn->ownerStruct();
            if (signalStruct && signalStruct->attributes().hasRtFlag(RtAttributeFlagsE::Signal))
            {
                const TypeRef signalOwnerTypeRef = SemaHelpers::signalOwnerTypeRef(sema, ufcsArg);
                if (signalOwnerTypeRef.isValid())
                    SWC_RESULT(SemaHelpers::signalCallbackTypeForOwner(sema, paramTypeRef, signalOwnerTypeRef, childRef, paramTypeRef));
            }

            const TypeRef resolvedTypeRef = unwrapBindingType(sema.ctx(), paramTypeRef);
            if (!resolvedTypeRef.isValid() || !sema.typeMgr().get(resolvedTypeRef).isFunction())
                continue;

            if (!SemaHelpers::mergeCompatibleFunctionBindingType(paramTypeRef, resolvedTypeRef, outBindingTypeRef, compareTypeRef))
                return Result::Continue;
        }

        return Result::Continue;
    }

    bool isCallAliasChild(const AstCallExpr&, const Ast&, AstNodeRef)
    {
        return false;
    }

    bool isCallAliasChild(const AstIntrinsicCallExpr&, const Ast&, AstNodeRef)
    {
        return false;
    }

    template<typename T>
    Result semaCallExprPreNodeChildCommon(Sema& sema, const T& node, AstNodeRef childRef)
    {
        if (childRef == node.nodeExprRef)
        {
            if constexpr (std::is_same_v<T, AstIntrinsicCallExpr>)
            {
                Utf8 intrinsicName = "Swag.";
                intrinsicName += Token::intrinsicName(node.intrinsicId);

                const IdentifierRef idRef = sema.idMgr().addIdentifierOwned(intrinsicName);

                MatchContext lookUpCxt;
                lookUpCxt.codeRef = node.codeRef();
                SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
                SWC_RESULT(SemaSymbolLookup::bindResolvedSymbols(sema, childRef, true, lookUpCxt.symbols().span()));

                return Result::SkipChildren;
            }

            return Result::Continue;
        }

        if (isCallAliasChild(node, sema.ast(), childRef))
            return Result::SkipChildren;

        if (const SymbolFunction* fn = uniqueInlineFunctionForCodeArgs(sema, node.nodeExprRef))
        {
            if (mappedCodeParameter(sema, node, *fn, childRef))
                return Result::SkipChildren;
        }

        if (isAttributeContextCall(node))
            SemaHelpers::pushConstExprRequirement(sema, childRef);

        TypeRef bindingTypeRef = TypeRef::invalid();
        SWC_RESULT(resolveCallArgumentContextBindingType(sema, node, childRef, bindingTypeRef));
        if (!bindingTypeRef.isValid())
            SWC_RESULT(resolveCallArgumentLambdaBindingType(sema, node, childRef, bindingTypeRef));

        if (bindingTypeRef.isValid())
        {
            auto frame = sema.frame();
            frame.pushBindingType(bindingTypeRef);
            sema.pushFramePopOnPostChild(std::move(frame), childRef);
        }

        return Result::Continue;
    }

    Result setupIntrinsicGetContextRuntimeCall(Sema& sema, const AstIntrinsicCallExpr& node)
    {
        if (sema.isNativeBuild())
        {
            SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::TlsAlloc, node.codeRef()));
            return SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::TlsGetPtr, node.codeRef());
        }

        return Result::Continue;
    }

    Result setupIntrinsicSetContextRuntimeCall(Sema& sema, const AstIntrinsicCallExpr& node)
    {
        // The installed context outlives the statement, so a frame-local one is only sound
        // while the frame lives.
        const AstNodeRef contextRef = sema.ast().nthNode(node.spanChildrenRef, 0);
        if (contextRef.isValid())
            SWC_RESULT(SemaEscape::checkSetContext(sema, sema.curNodeRef(), contextRef));

        if (sema.isNativeBuild())
        {
            SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::TlsAlloc, node.codeRef()));
            return SemaHelpers::attachRuntimeFunctionToNode(sema, sema.curNodeRef(), IdentifierManager::RuntimeFunctionKind::TlsSetValue, node.codeRef());
        }
        return Result::Continue;
    }

    Result setupIntrinsicAssertRuntimeCall(Sema& sema, const AstIntrinsicCallExpr& node)
    {
        if (!sema.frame().currentAttributes().hasRuntimeSafety(sema.runtimeSafetyGuards(), Runtime::SafetyWhat::Assert))
            return Result::Continue;

        SWC_RESULT(SemaHelpers::attachRuntimeFunctionToNode(sema, sema.curNodeRef(), IdentifierManager::RuntimeFunctionKind::RaiseException, node.codeRef()));
        SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef()).addRuntimeSafety(Runtime::SafetyWhat::Assert);

        return Result::Continue;
    }

    // A test verdict is not a programmer invariant: no safety setting removes it.
    Result setupIntrinsicVerdictRuntimeCall(Sema& sema, const AstIntrinsicCallExpr& node)
    {
        return SemaHelpers::attachRuntimeFunctionToNode(sema, sema.curNodeRef(), IdentifierManager::RuntimeFunctionKind::RaiseException, node.codeRef());
    }

    // An assertion written in a '#test' body states what the test verifies, which a safety
    // setting can remove. A function or closure declared in that body keeps its own invariants,
    // and only the body's own analysis reports it, not each inline expansion of that body.
    void reportAssertInTest(Sema& sema)
    {
        const SymbolFunction* owner = sema.currentFunction();
        if (!owner || !owner->decl())
            return;
        const auto* compilerFunc = owner->decl()->safeCast<AstCompilerFunc>();
        if (!compilerFunc || sema.token(compilerFunc->codeRef()).id != TokenId::CompilerFuncTest)
            return;
        if (SemaHelpers::effectiveInlinePayload(sema))
            return;

        SemaError::report(sema, DiagnosticId::sema_warn_assert_in_test, sema.curNode().codeRef()).report(sema.ctx());
    }

    // Once assert succeeds, its condition's true facts hold for the rest of the
    // enclosing block, like a guard whose false branch exits.
    void setupIntrinsicAssertNarrowFacts(Sema& sema, const AstIntrinsicCallExpr& node)
    {
        const AstNodeRef conditionRef = sema.ast().nthNode(node.spanChildrenRef, 0);
        if (conditionRef.isInvalid())
            return;

        SemaHelpers::NarrowGuards guards;
        SemaHelpers::collectNarrowGuards(sema, conditionRef, guards);
        if (guards.whenTrue.empty())
            return;

        const AstNodeRef parentRef = sema.visit().parentNodeRef();
        if (parentRef.isInvalid())
            return;

        SemaFrame frame = sema.frame();
        SemaHelpers::addNarrowFacts(frame, {guards.whenTrue.data(), guards.whenTrue.size()});
        sema.pushFramePopOnPostNode(std::move(frame), parentRef);
    }

    bool intrinsicNeedsMathRuntimeSafety(const TokenId tokenId)
    {
        switch (tokenId)
        {
            case TokenId::IntrinsicSqrt:
            case TokenId::IntrinsicASin:
            case TokenId::IntrinsicACos:
            case TokenId::IntrinsicLog:
            case TokenId::IntrinsicLog2:
            case TokenId::IntrinsicLog10:
            case TokenId::IntrinsicPow:
                return true;

            default:
                return false;
        }
    }

    Result setupIntrinsicMathRuntimeSafety(Sema& sema, const AstIntrinsicCallExpr& node)
    {
        if (sema.viewConstant(sema.curNodeRef()).hasConstant())
            return Result::Continue;
        if (!intrinsicNeedsMathRuntimeSafety(node.intrinsicId))
            return Result::Continue;

        return SemaHelpers::setupRuntimeSafetyPanic(sema, sema.curNodeRef(), Runtime::SafetyWhat::Math, node.codeRef());
    }

    TypeRef aliasStorageTypeRef(Sema& sema, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& typeInfo = sema.typeMgr().get(typeRef);
        if (!typeInfo.isAlias())
            return TypeRef::invalid();

        return typeInfo.unwrap(sema.ctx(), typeRef, TypeExpandE::Alias);
    }

    TypeRef intrinsicAliasOperandResultTypeRef(Sema& sema, AstNodeRef operandRef, TypeRef selectedReturnTypeRef)
    {
        const TypeRef operandTypeRef = sema.viewType(operandRef).typeRef();
        const TypeRef storageTypeRef = aliasStorageTypeRef(sema, operandTypeRef);
        if (!storageTypeRef.isValid() || storageTypeRef != selectedReturnTypeRef)
            return TypeRef::invalid();

        const TypeInfo& storageType = sema.typeMgr().get(storageTypeRef);
        if (!storageType.isScalarNumeric())
            return TypeRef::invalid();

        return operandTypeRef;
    }

    Result applyAliasPreservingIntrinsicResultType(Sema& sema, const AstIntrinsicCallExpr& node, std::span<AstNodeRef> args)
    {
        const TokenId tokenId = node.intrinsicId;
        if (!SemaHelpers::isAliasPreservingNumericIntrinsic(tokenId) || args.empty())
            return Result::Continue;

        const TypeRef selectedReturnTypeRef = sema.viewType(sema.curNodeRef()).typeRef();
        if (!selectedReturnTypeRef.isValid())
            return Result::Continue;

        TypeRef resultTypeRef = TypeRef::invalid();
        switch (tokenId)
        {
            case TokenId::IntrinsicMin:
            case TokenId::IntrinsicMax:
            {
                if (args.size() != 2)
                    return Result::Continue;

                resultTypeRef = intrinsicAliasOperandResultTypeRef(sema, args[0], selectedReturnTypeRef);
                if (!resultTypeRef.isValid())
                    return Result::Continue;

                const TypeRef rightStorageTypeRef = aliasStorageTypeRef(sema, sema.viewType(args[1]).typeRef());
                if (rightStorageTypeRef.isValid() && rightStorageTypeRef != selectedReturnTypeRef)
                    return Result::Continue;

                break;
            }

            case TokenId::IntrinsicAtomicAdd:
            case TokenId::IntrinsicAtomicAnd:
            case TokenId::IntrinsicAtomicOr:
            case TokenId::IntrinsicAtomicXor:
            case TokenId::IntrinsicAtomicXchg:
            case TokenId::IntrinsicAtomicCmpXchg:
            {
                if (args.size() < 2)
                    return Result::Continue;

                resultTypeRef = intrinsicAliasOperandResultTypeRef(sema, args[1], selectedReturnTypeRef);
                break;
            }

            default:
                resultTypeRef = intrinsicAliasOperandResultTypeRef(sema, args[0], selectedReturnTypeRef);
                break;
        }

        if (resultTypeRef.isValid())
            sema.setType(sema.curNodeRef(), resultTypeRef);

        return Result::Continue;
    }

    template<typename T>
    Result semaCallExprCommon(Sema& sema, const T& node, bool tryIntrinsicFold)
    {
        const SemaNodeView nodeCallee = sema.view(node.nodeExprRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol);

        // Calling a function value reads its code pointer, including through a
        // reference to a nullable slot. The live view already includes narrowing,
        // so a remaining nullable qualifier needs a dominating presence check.
        if (nodeCallee.typeRef().isValid())
        {
            const TypeRef calleeTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), nodeCallee.typeRef());
            if (calleeTypeRef.isValid())
            {
                const TypeInfo& calleeType = sema.typeMgr().get(calleeTypeRef);
                if (calleeType.isFunction() && calleeType.isNullable() && !SemaHelpers::nullabilityValidatedBeforeInlining(sema))
                    return SemaError::raiseTypeArgumentError(sema, DiagnosticId::sema_err_nullable_call, node.nodeExprRef, nodeCallee.typeRef());
            }
        }

        SmallVector<AstNodeRef> args;
        node.collectArguments(args, sema.ast());

        SmallVector<AstNodeRef> sourceArgs;
        if (!tryIntrinsicFold)
            sourceArgs = args;

        for (auto& arg : args)
            arg = Match::resolveCandidateArgumentRef(sema, arg);

        SmallVector<Symbol*> symbols;
        collectCalleeSymbolsWithFallback(sema, nodeCallee, symbols);

        AstNodeRef ufcsArg = resolveUfcsReceiverArg(sema, node.nodeExprRef);

        AstNodeRef       trailingBlockSiblingRef = AstNodeRef::invalid();
        const AstNodeRef trailingBlockArgRef     = resolveTrailingCodeBlockArgument(sema, nodeCallee, symbols, args.span(), ufcsArg, trailingBlockSiblingRef);
        if (trailingBlockArgRef.isValid())
        {
            if (trailingBlockSiblingRef.isValid())
                sema.markImplicitCodeBlockArg(sema.visit().parentNodeRef(), trailingBlockSiblingRef);

            args.push_back(trailingBlockArgRef);
            if (!tryIntrinsicFold)
                sourceArgs.push_back(trailingBlockArgRef);
        }

        SmallVector<ResolvedCallArgument> resolvedArgs;

        auto resolveMode = isAttributeContextCall(node) ? Match::ResolveCallMode::AttributeOnly : Match::ResolveCallMode::Normal;
        if constexpr (std::is_same_v<T, AstIntrinsicCallExpr>)
            resolveMode = Match::ResolveCallMode::Intrinsic;

        const Result resolveResult = Match::resolveFunctionCandidates(sema, nodeCallee, symbols, args, ufcsArg, &resolvedArgs, resolveMode);
        SWC_RESULT(resolveResult);
        sema.setResolvedCallArguments(sema.curNodeRef(), resolvedArgs);

        const SemaNodeView nodeSymView = sema.curViewSymbol();
        if (!nodeSymView.hasSymbol() && sema.viewConstant(sema.curNodeRef()).hasConstant())
            return Result::Continue;
        SWC_ASSERT(nodeSymView.hasSymbol());

        auto& calledFn = nodeSymView.sym()->cast<SymbolFunction>();
        SWC_RESULT(sema.completeLazyFunction(calledFn));

        const AttributeList& attributes  = calledFn.attributes();
        const bool           isMixinCall = attributes.hasRtFlag(RtAttributeFlagsE::Mixin);
        const bool           isMacroCall = attributes.hasRtFlag(RtAttributeFlagsE::Macro);

        auto* currentFn = sema.currentFunction();
        if (currentFn &&
            currentFn->decl() &&
            calledFn.decl() &&
            calledFn.declNodeRef().isValid() &&
            !calledFn.isForeign() &&
            !calledFn.isEmpty() &&
            !isMixinCall &&
            !isMacroCall)
            currentFn->addCallDependency(&calledFn);

        if (calledFn.isFallible())
        {
            markCurrentErrorScopeFallible(sema);
            if (!acceptFallibleExpression(sema))
                return reportFallibleCallRequiresContext(sema, calledFn, sema.curNodeRef());

            SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::HasErr, sema.curNode().codeRef()));
        }

        // Check iterator invalidation before inline or constant-fold expansion
        // replaces mutating calls such as Array.add or remove.
        SWC_RESULT(SemaEscape::checkIterationMutation(sema, sema.curNodeRef(), calledFn));

        // The same rule outside a loop: a view of storage this call can move or free,
        // judged once the body is resolved.
        SemaEscape::noteBorrowInvalidation(sema, sema.curNodeRef(), calledFn);

        const TypeInfo& returnType = sema.typeMgr().get(calledFn.returnTypeRef());
        if (!returnType.isVoid() &&
            !calledFn.attributes().hasRtFlag(RtAttributeFlagsE::Discardable) &&
            isCallResultIgnored(sema))
        {
            auto diag = SemaError::report(sema, DiagnosticId::sema_err_return_value_must_be_used, sema.curNodeRef());
            if (calledFn.name(sema.ctx()).empty())
                diag.removeArgument(Diagnostic::ARG_SYM);
            diag.report(sema.ctx());

            return Result::Error;
        }

        if (tryIntrinsicFold)
        {
            if constexpr (std::is_same_v<T, AstIntrinsicCallExpr>)
                SWC_RESULT(applyAliasPreservingIntrinsicResultType(sema, node, args));

            SWC_RESULT(ConstantIntrinsic::tryConstantFoldCall(sema, calledFn, args, resolvedArgs.span()));
        }
        else
        {
            SWC_RESULT(SemaJIT::tryRunConstCall(sema, calledFn, sema.curNodeRef(), resolvedArgs.span()));
            if (sema.viewConstant(sema.curNodeRef()).hasConstant())
                return Result::Continue;

            // Record argument borrows before inlining replaces the call; the callee
            // summary still determines whether one argument is stored through another.
            SemaEscape::noteCallArguments(sema, sema.curNodeRef());
            SWC_RESULT(SemaInline::tryInlineCall(sema, sema.curNodeRef(), calledFn, args, ufcsArg, sourceArgs.span()));
        }

        if (sema.viewConstant(sema.curNodeRef()).hasConstant())
            return Result::Continue;
        if (sema.hasSubstitute(sema.curNodeRef()))
            return Result::Continue;

        SWC_RESULT(SemaHelpers::attachIndirectReturnRuntimeStorageIfNeeded(sema, node, calledFn, "__call_runtime_storage"));

        if (!returnType.isVoid())
        {
            sema.setIsValue(sema.curNodeRef());
            if (returnType.isReference())
                sema.setIsLValue(sema.curNodeRef());
            else
                sema.unsetIsLValue(sema.curNodeRef());
        }

        return Result::Continue;
    }
}

bool SemaHelpers::isAssumedCast(Sema& sema)
{
    const AstNodeRef scopeRef = sema.frame().currentErrorScope();
    if (scopeRef.isInvalid() || sema.token(sema.node(scopeRef).codeRef()).id != TokenId::KwdAssume)
        return false;

    sema.ensureSemaPayload<ErrorManagementPayload>(scopeRef).containsAssumedCast = true;
    return true;
}

Result SemaHelpers::prepareFallibleCast(Sema& sema)
{
    markCurrentErrorScopeFallible(sema);
    if (!acceptFallibleExpression(sema))
        return SemaError::raise(sema, DiagnosticId::sema_err_fallible_cast_requires_handler, sema.curNodeRef());

    auto& lowering = ensureCodeGenLoweringPayload(sema, sema.curNodeRef());

    lowering.fallibleDynamicCast = true;

    // This is a language error, independent of optional runtime safety guards.
    lowering.addRuntimeSafety(Runtime::SafetyWhat::DynCast);

    return requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::FailedCast, sema.curNode().codeRef());
}

Result AstCallExpr::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    return semaCallExprPreNodeChildCommon(sema, *this, childRef);
}

Result AstCallExpr::semaPostNode(Sema& sema) const
{
    return semaCallExprCommon(sema, *this, false);
}

Result AstIntrinsicCallExpr::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    return semaCallExprPreNodeChildCommon(sema, *this, childRef);
}

Result AstIntrinsicCallExpr::semaPostNode(Sema& sema) const
{
    SWC_RESULT(semaCallExprCommon(sema, *this, true));

    if (intrinsicId == TokenId::IntrinsicGetContext)
    {
        // The intrinsic yields the current TLS context storage, not a by-value context snapshot.
        sema.setIsLValue(sema.curNodeRef());
        SWC_RESULT(setupIntrinsicGetContextRuntimeCall(sema, *this));
    }
    else if (intrinsicId == TokenId::IntrinsicSetContext)
        SWC_RESULT(setupIntrinsicSetContextRuntimeCall(sema, *this));
    else if (intrinsicId == TokenId::IntrinsicAssert)
    {
        SWC_RESULT(setupIntrinsicAssertRuntimeCall(sema, *this));
        setupIntrinsicAssertNarrowFacts(sema, *this);
        reportAssertInTest(sema);
    }
    else if (intrinsicId == TokenId::IntrinsicRequire)
    {
        SWC_RESULT(setupIntrinsicVerdictRuntimeCall(sema, *this));
        setupIntrinsicAssertNarrowFacts(sema, *this);
    }
    else if (intrinsicId == TokenId::IntrinsicCheck)
    {
        // A failed check lets the test go on, so its condition proves nothing afterwards.
        SWC_RESULT(setupIntrinsicVerdictRuntimeCall(sema, *this));
    }
    else if (intrinsicId == TokenId::IntrinsicGlobalsToDrop)
    {
        if (SymbolFunction* fn = sema.currentFunction())
            fn->setUsesGlobalsToDrop();
    }

    SWC_RESULT(setupIntrinsicMathRuntimeSafety(sema, *this));

    return Result::Continue;
}

Result AstErrorManagementExpr::semaPreNode(Sema& sema)
{
    return semaErrorManagementPreNodeCommon(sema);
}

Result AstErrorManagementExpr::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodeFallbackRef && errNameTokRef.isValid())
    {
        if (!sema.loweringPayload<CodeGenLoweringPayload>(sema.curNodeRef()) || !sema.loweringPayload<CodeGenLoweringPayload>(sema.curNodeRef())->errBindingSym)
            sema.pushScopePopOnPostChild(SemaScopeFlagsE::Local, childRef);
        SWC_RESULT(registerCatchErrCapture(sema, *this, errNameTokRef));
    }

    if (childRef == nodeFallbackRef)
    {
        // The error is captured before the fallback runs, so a view the fallback takes is valid.
        SWC_RESULT(notePersistentCatchMutation(sema, nodeCaptureRef));

        auto frame = sema.frame();
        frame.clearBindingScoped();
        // The fallback runs only on failure. Facts proved inside it cannot narrow
        // the successful path after the catch, even when it is a braced handler.
        if (sema.node(childRef).isNot(AstNodeId::EmbeddedBlock))
            frame.pushBindingType(sema.viewType(nodeExprRef).typeRef());
        sema.pushFramePopOnPostChild(std::move(frame), childRef);
    }

    if (childRef == nodeExprRef)
    {
        if (errNameTokRef.isValid())
            SWC_RESULT(checkCatchBindingIsNewName(sema, *this, errNameTokRef));
        SWC_RESULT(checkPersistentCatchOwner(sema, nodeCaptureRef));
    }
    return semaErrorManagementPreNodeChildCommon(sema, nodeExprRef, childRef);
}

Result AstErrorManagementExpr::semaPostNode(Sema& sema) const
{
    SWC_RESULT(semaErrorManagementPostNodeCommon(sema, nodeExprRef));

    const SemaNodeView exprView        = sema.viewNodeTypeConstant(nodeExprRef);
    const AstNodeRef   resolvedExprRef = exprView.nodeRef();
    sema.inheritPayloadFlags(sema.curNode(), resolvedExprRef);

    TypeRef     resultTypeRef  = exprView.typeRef();
    const auto* codeGenPayload = sema.loweringPayload<CodeGenLoweringPayload>(sema.curNodeRef());
    if (codeGenPayload && codeGenPayload->notNullUnwrap)
    {
        // A pass-through `notnull` (operand already non-null) keeps the operand's type.
        const TypeRef narrowedTypeRef = notNullUnwrappedTypeRef(sema, nodeExprRef);
        if (narrowedTypeRef.isValid())
            resultTypeRef = narrowedTypeRef;
    }

    sema.setType(sema.curNodeRef(), resultTypeRef);

    // Folding this node to a constant bypasses its fallible-wrapper lowering.
    // Keep the wrapper for notnull checks and scoped error handlers.
    const bool requiresNotNullRuntimeCheck = codeGenPayload && codeGenPayload->notNullUnwrap && codeGenPayload->hasRuntimeSafety(Runtime::SafetyWhat::Expect);
    const bool requiresRuntimeLowering     = requiresNotNullRuntimeCheck || errNameTokRef.isValid() || nodeCaptureRef.isValid();
    if (exprView.cstRef().isValid() && !requiresRuntimeLowering)
    {
        // Views derive type from a stored constant. Retype a narrowed constant
        // so notnull cannot revert to the operand's nullable type.
        ConstantRef resultCstRef = exprView.cstRef();
        if (codeGenPayload && codeGenPayload->notNullUnwrap && resultTypeRef.isValid())
        {
            const ConstantValue& cst = sema.cstMgr().get(resultCstRef);
            if (cst.typeRef().isValid() && cst.typeRef() != resultTypeRef)
            {
                ConstantValue narrowedCst = cst;
                narrowedCst.setTypeRef(resultTypeRef);
                resultCstRef = sema.cstMgr().addConstant(sema.ctx(), narrowedCst);
            }
        }

        sema.setConstant(sema.curNodeRef(), resultCstRef);
    }

    sema.copyResolvedCallArguments(sema.curNodeRef(), resolvedExprRef);
    if (nodeFallbackRef.isInvalid())
        SWC_RESULT(notePersistentCatchMutation(sema, nodeCaptureRef));

    const bool    isNotNullUnwrap = codeGenPayload && codeGenPayload->notNullUnwrap;
    const TokenId tokenId         = sema.token(codeRef()).id;
    const bool    hasResult       = resultTypeRef.isValid() && resultTypeRef != sema.typeMgr().typeVoid();
    if (nodeFallbackRef.isValid())
    {
        if (sema.node(nodeFallbackRef).is(AstNodeId::EmbeddedBlock))
        {
            if (hasResult && !isErrorManagementResultDiscarded(sema) && !SemaHelpers::stopsLocalFlow(sema, nodeFallbackRef))
                return SemaError::raise(sema, DiagnosticId::sema_err_catch_handler_needs_exit, nodeFallbackRef);
        }
        else
        {
            if (!hasResult)
                return SemaError::raise(sema, DiagnosticId::sema_err_catch_fallback_without_result, nodeFallbackRef);

            SemaNodeView fallbackView = sema.viewNodeTypeConstant(nodeFallbackRef);
            SWC_RESULT(SemaCheck::isValue(sema, fallbackView.nodeRef()));
            SWC_RESULT(Cast::cast(sema, fallbackView, resultTypeRef, CastKind::Implicit));

            // A value with hooks ends in a slot that 'catch' owns, whichever side gave it. A side
            // that names a place is therefore copied.
            SWC_RESULT(SemaCheck::noCopyOfNonCopyable(sema, resolvedExprRef, resultTypeRef, resultTypeRef, AstModifierFlagsE::Zero, false));
            SWC_RESULT(SemaCheck::noCopyOfNonCopyable(sema, nodeFallbackRef, resultTypeRef, resultTypeRef, AstModifierFlagsE::Zero, false));
            if (SemaHelpers::typeHasLifecycle(sema.ctx(), resultTypeRef))
                sema.unsetIsLValue(sema.curNodeRef());
        }
    }
    else if (!isNotNullUnwrap && hasResult && tokenId == TokenId::KwdCatch && !isErrorManagementResultDiscarded(sema))
    {
        return SemaError::raiseTypeArgumentError(sema, DiagnosticId::sema_err_catch_value_needs_fallback, codeRef(), resultTypeRef);
    }

    if (tokenId != TokenId::KwdTry && resultTypeRef.isValid() && resultTypeRef != sema.typeMgr().typeVoid())
        SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, resolvedExprRef, *this, resultTypeRef, "__errmgmt_runtime_storage"));

    return Result::Continue;
}

Result AstErrorManagementStmt::semaPreNode(Sema& sema)
{
    return semaErrorManagementPreNodeCommon(sema);
}

Result AstErrorManagementStmt::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodeHandlerRef && errNameTokRef.isValid())
    {
        if (!sema.loweringPayload<CodeGenLoweringPayload>(sema.curNodeRef()) || !sema.loweringPayload<CodeGenLoweringPayload>(sema.curNodeRef())->errBindingSym)
            sema.pushScopePopOnPostChild(SemaScopeFlagsE::Local, childRef);
        SWC_RESULT(registerCatchErrCapture(sema, *this, errNameTokRef));
    }

    // The error is captured before the handler runs, so a view the handler takes is valid.
    if (childRef == nodeHandlerRef)
        SWC_RESULT(notePersistentCatchMutation(sema, nodeCaptureRef));

    if (childRef == nodeBodyRef)
    {
        if (errNameTokRef.isValid())
            SWC_RESULT(checkCatchBindingIsNewName(sema, *this, errNameTokRef));
        SWC_RESULT(checkPersistentCatchOwner(sema, nodeCaptureRef));
    }
    return semaErrorManagementPreNodeChildCommon(sema, nodeBodyRef, childRef);
}

Result AstErrorManagementStmt::semaPostNode(Sema& sema) const
{
    const AstNode& body = sema.node(nodeBodyRef);
    if (body.is(AstNodeId::ParallelForStmt) && body.cast<AstParallelForStmt>().hasFlag(AstParallelForStmtFlagsE::Fallible))
    {
        sema.ensureSemaPayload<ErrorManagementPayload>(sema.curNodeRef()).containsFallible = true;
        SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::ParallelRangeFallible, codeRef()));
        SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::HasErr, codeRef()));
    }

    SWC_RESULT(semaErrorManagementPostNodeCommon(sema, nodeBodyRef));
    return nodeHandlerRef.isValid() ? Result::Continue : notePersistentCatchMutation(sema, nodeCaptureRef);
}

Result AstFailExpr::semaPostNode(Sema& sema) const
{
    SemaNodeView exprView = sema.viewNodeTypeConstant(nodeExprRef);
    SWC_RESULT(SemaCheck::isValue(sema, exprView.nodeRef()));

    if (!canPropagateFallibleResult(sema))
        return reportOutsideFallibleContext(sema, sema.curNodeRef(), DiagnosticId::sema_err_fail_outside_fallible_context);

    SWC_RESULT(SemaEscape::checkRaisedError(sema, sema.curNodeRef(), nodeExprRef));

    // A failed value needs concrete storage and runtime type information, just
    // like a constant boxed into 'any'; unsized literals have no runtime size.
    if (exprView.hasConstant())
    {
        ConstantRef concreteCstRef = ConstantRef::invalid();
        SWC_RESULT(Cast::concretizeConstant(sema, concreteCstRef, exprView.nodeRef(), exprView.cstRef(), TypeInfo::Sign::Unknown));
        if (concreteCstRef != exprView.cstRef())
        {
            sema.setConstant(exprView.nodeRef(), concreteCstRef);
            exprView = sema.viewNodeTypeConstant(nodeExprRef);
        }
    }

    auto& payload = sema.ensureSemaPayload<ErrorManagementPayload>(sema.curNodeRef());

    payload.containsFallible = true;
    payload.isFallibleResult = true;
    markCurrentErrorScopeFallible(sema);

    SWC_RESULT(SemaHelpers::requireRuntimeFunctionDependency(sema, IdentifierManager::RuntimeFunctionKind::SetErrRaw, codeRef()));

    // The error passed to __setErrRaw shares storage with the typed payload of
    // an unreachable enclosing expression. Reserve the larger of their layouts.
    const TypeRef resultTypeRef  = preferredFailResultType(sema);
    TypeRef       storageTypeRef = exprView.typeRef();
    if (resultTypeRef.isValid() && resultTypeRef != sema.typeMgr().typeVoid() && storageTypeRef.isValid())
    {
        const TypeInfo& resultType = sema.typeMgr().get(resultTypeRef);
        SWC_RESULT(sema.waitSemaCompleted(&resultType, sema.curNodeRef()));
        if (resultType.sizeOf(sema.ctx()) > sema.typeMgr().get(storageTypeRef).sizeOf(sema.ctx()))
            storageTypeRef = resultTypeRef;
    }

    SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, sema.curNodeRef(), *this, storageTypeRef, "__fail_runtime_storage"));

    sema.setType(sema.curNodeRef(), resultTypeRef);
    sema.setIsValue(sema.curNodeRef());
    sema.unsetIsLValue(sema.curNodeRef());

    return Result::Continue;
}

Result AstDiscardExpr::semaPostNode(Sema& sema)
{
    sema.setType(sema.curNodeRef(), sema.typeMgr().typeVoid());
    return Result::Continue;
}

SWC_END_NAMESPACE();

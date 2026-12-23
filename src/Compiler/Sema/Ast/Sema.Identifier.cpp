#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Lexer/LangSpec.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Generic/SemaGeneric.ArgNodes.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Helpers/SemaClone.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaSymbolLookup.h"
#include "Compiler/Sema/Match/Match.h"
#include "Compiler/Sema/Match/MatchContext.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Main/CompilerInstance.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool lookupCanUsePendingTypeScopeSymbol(Sema& sema, AstNodeRef parentRef)
    {
        if (parentRef.isInvalid())
            return false;

        const AstNode& parentNode = sema.node(parentRef);
        return parentNode.is(AstNodeId::UsingDecl) || parentNode.is(AstNodeId::NamedType);
    }

    bool symbolMayBeExcludedByGlobalCompilerIf(Sema& sema, const Symbol& symbol)
    {
        const SourceView&         sourceView = sema.compiler().srcView(symbol.srcViewRef());
        const std::vector<Token>& tokens     = sourceView.tokens();
        const size_t              end        = std::min<size_t>(symbol.tokRef().get(), tokens.size());
        for (size_t index = 0; index + 1 < end; ++index)
        {
            if (tokens[index].id == TokenId::CompilerGlobal && tokens[index + 1].id == TokenId::KwdIf)
                return true;
        }

        return false;
    }

    bool isUnconditionalForwardType(Sema& sema, const Symbol& symbol, const SourceCodeRef& codeRef)
    {
        if (!symbol.isType() || symbolMayBeExcludedByGlobalCompilerIf(sema, symbol))
            return false;

        if (symbol.srcViewRef() != codeRef.srcViewRef)
            return false;

        return symbol.tokRef().get() > codeRef.tokRef.get();
    }

    bool isMemberAccessLeftOperand(Sema& sema, AstNodeRef parentRef, AstNodeRef nodeRef)
    {
        if (parentRef.isInvalid())
            return false;

        const auto* parentNode = sema.node(parentRef).safeCast<AstMemberAccessExpr>();
        return parentNode && parentNode->nodeLeftRef == nodeRef;
    }

    const Symbol* resolveAliasedBaseSymbol(const Symbol* symbol)
    {
        const Symbol* current = symbol;
        while (current && current->isAlias())
        {
            const Symbol* next = current->cast<SymbolAlias>().aliasedSymbol();
            if (!next || next == current)
                break;

            current = next;
        }

        return current;
    }

    bool appendFunctionSymbols(std::span<Symbol* const> baseSymbols, SmallVector<Symbol*>& outSymbols)
    {
        for (Symbol* baseSym : baseSymbols)
        {
            if (!baseSym)
                continue;

            if (baseSym->isFunction())
            {
                outSymbols.push_back(baseSym);
                continue;
            }

            if (!baseSym->isAlias())
                continue;

            const auto* aliased = baseSym->cast<SymbolAlias>().aliasedSymbol();
            if (aliased && aliased->isFunction())
                outSymbols.push_back(baseSym);
        }

        return !outSymbols.empty();
    }

    bool hasMacroInjectCallerShadowingLocalSymbol(Sema& sema, IdentifierRef idRef, const Symbol& preResolvedSymbol)
    {
        const Symbol* const targetSymbol = resolveAliasedBaseSymbol(&preResolvedSymbol);
        for (const SemaScope* scope = sema.lookupScope(); scope; scope = scope->lookupParent())
        {
            if (!scope->mayHaveSymbolNamed(idRef))
                continue;

            for (const Symbol* symbol : scope->symbols())
            {
                if (!symbol || sema.frame().isLookupSymbolHidden(symbol) || symbol->idRef() != idRef)
                    continue;

                return resolveAliasedBaseSymbol(symbol) != targetSymbol;
            }
        }

        return false;
    }

    using SemaHelpers::resolveLambdaBindingFunction;

    bool requiresExplicitCaptureList(Sema&, const SymbolFunction& function)
    {
        const AstNode* decl = function.decl();
        if (!decl)
            return false;

        if (decl->is(AstNodeId::ClosureExpr))
            return true;

        return decl->is(AstNodeId::FunctionExpr) && function.hasExtraFlag(SymbolFunctionFlagsE::BoundToClosure);
    }

    bool isTypeOnlyCompilerIdentifierUse(Sema& sema);

    bool requiresExplicitClosureCapture(Sema& sema, const Symbol& symbol)
    {
        const SymbolFunction* currentFn = sema.currentFunction();
        if (!currentFn)
            return false;

        // A function literal without a capture list reaches no capture of the closure around
        // it: nothing carries that closure's context into the plain function.
        const bool explicitList = requiresExplicitCaptureList(sema, *currentFn);
        const bool plainLambda  = currentFn->decl() && currentFn->decl()->is(AstNodeId::FunctionExpr);
        if (!explicitList && !plainLambda)
            return false;

        const AstIdentifier& node = sema.curNode().cast<AstIdentifier>();
        if (node.hasFlag(AstIdentifierFlagsE::InClosureCapture))
            return false;

        // Type-only compiler introspection needs no captured storage. Defer the
        // full visit-path check until this symbol would otherwise need capture.
        if (node.hasFlag(AstIdentifierFlagsE::InCompilerDefined))
            return false;

        if (!symbol.isVariable())
            return false;

        const auto& symVar = symbol.cast<SymbolVariable>();
        if (symVar.ownerSymMap() == currentFn)
            return false;
        if (!explicitList)
            return symVar.isClosureCapture() && !isTypeOnlyCompilerIdentifierUse(sema);
        if (symVar.hasGlobalStorage())
            return false;

        // Block-local variables may lack ownerSymMap, so ownerFunction cannot find
        // them through scope ownership. Check the current function's locals directly.
        if (symVar.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal))
        {
            if (currentFn->containsLocalVariable(symVar))
                return false;
        }

        if (symVar.isFunctionLocalVariable(*currentFn))
            return false;

        return symVar.isFrameVariable() && !isTypeOnlyCompilerIdentifierUse(sema);
    }

    // A bare instance field reads the current receiver. Only a function whose 'me' belongs to the
    // field's struct has one: a static function, a local function or a closure does not.
    Result checkInstanceFieldReceiver(Sema& sema, const SymbolVariable& symVar)
    {
        const SymbolMap* owner = symVar.ownerSymMap();
        if (!owner || !owner->isStruct() || symVar.hasGlobalStorage())
            return Result::Continue;

        const SymbolFunction* function = sema.currentFunction();
        if (!function)
            return Result::Continue;

        const AstNodeRef parentRef = sema.visit().parentNodeRef();
        if (parentRef.isValid())
        {
            const auto* memberAccess = sema.node(parentRef).safeCast<AstMemberAccessExpr>();
            if (memberAccess && memberAccess->nodeRightRef == sema.curNodeRef())
                return Result::Continue;
        }

        const auto&         fieldStruct = owner->cast<SymbolStruct>();
        const SymbolStruct* ownerStruct = function->ownerStruct();
        const auto&         parameters  = function->parameters();
        const bool          hasReceiver = !parameters.empty() && parameters.front() &&
                                 parameters.front()->idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
        if (hasReceiver && ownerStruct && ownerStruct->sameGenericFamily(fieldStruct))
            return Result::Continue;

        if (isTypeOnlyCompilerIdentifierUse(sema))
            return Result::Continue;

        auto diag = SemaError::report(sema, DiagnosticId::sema_err_instance_field_needs_receiver, sema.curNodeRef());
        diag.addArgument(Diagnostic::ARG_SYM, symVar.name(sema.ctx()));
        diag.addArgument(Diagnostic::ARG_TYPE, fieldStruct.typeRef());
        const AstNode* decl = function->decl();
        if (decl && (decl->is(AstNodeId::ClosureExpr) || decl->is(AstNodeId::FunctionExpr)))
            diag.addArgument(Diagnostic::ARG_WHAT, Utf8{"function literal"});
        diag.report(sema.ctx());
        return Result::Error;
    }

    bool inlinePayloadOwnsVariable(const SemaInlinePayload* inlinePayload, const SymbolFunction& function, const SymbolVariable& symVar)
    {
        while (inlinePayload)
        {
            if (inlinePayload->sourceFunction == &function &&
                std::ranges::find_if(inlinePayload->localVariables, [&symVar](const SymbolVariable* localVar) { return localVar == &symVar; }) != inlinePayload->localVariables.end())
                return true;

            inlinePayload = inlinePayload->parentInlinePayload;
        }

        return false;
    }

    bool inlinePayloadBindsSourceVariable(const SemaInlinePayload* inlinePayload, const SymbolVariable& symVar)
    {
        if (!symVar.isInlineBound())
            return false;

        while (inlinePayload)
        {
            for (const auto& binding : inlinePayload->argMappings)
            {
                if (binding.sourceParam == &symVar)
                    return true;
            }

            inlinePayload = inlinePayload->parentInlinePayload;
        }

        return false;
    }

    bool functionOrLexicalParentUsesCallerScope(const SymbolFunction* function)
    {
        while (function)
        {
            if (function->attributes().hasMacroOrMixin())
                return true;

            function = function->parentLexicalFunction();
        }

        return false;
    }

    const SymbolFunction* localFunctionBoundaryForOuterVariable(Sema& sema, const SymbolFunction& currentFn, const SymbolVariable& symVar)
    {
        if (symVar.hasGlobalStorage())
            return nullptr;

        if (!symVar.isFrameVariable())
            return nullptr;

        // Variables owned here have no outer-function boundary. Answer before
        // the more expensive search for inline context.
        if (currentFn.ownsVariable(symVar))
            return nullptr;

        const SymbolFunction*    fn                 = &currentFn;
        const SemaInlinePayload* frameInlinePayload = sema.frame().currentInlinePayload();
        if (inlinePayloadBindsSourceVariable(frameInlinePayload, symVar))
            return nullptr;

        const SemaInlinePayload* inlinePayload = SemaHelpers::effectiveInlinePayload(sema);
        if (inlinePayload != frameInlinePayload && inlinePayloadBindsSourceVariable(inlinePayload, symVar))
            return nullptr;

        if (SemaInline::usesCallerScope(inlinePayload))
        {
            const SymbolFunction* callerFn = sema.currentFunction();
            if (callerFn && callerFn->ownsVariable(symVar))
                return nullptr;
        }

        while (fn)
        {
            if (fn->ownsVariable(symVar))
                return nullptr;
            if (inlinePayloadOwnsVariable(inlinePayload, *fn, symVar))
                return nullptr;

            const AstNode* decl = fn->decl();
            if (decl && decl->is(AstNodeId::FunctionDecl))
                return fn;

            fn = fn->parentLexicalFunction();
        }

        return nullptr;
    }

    bool isTypeOnlyCompilerIntrinsic(TokenId tokenId)
    {
        switch (tokenId)
        {
            case TokenId::CompilerTypeOf:
            case TokenId::CompilerKindOf:
            case TokenId::CompilerDeclType:
            case TokenId::CompilerSizeOf:
            case TokenId::CompilerAlignOf:
                return true;

            default:
                return false;
        }
    }

    bool isTypeOnlyCompilerIdentifierUse(Sema& sema)
    {
        for (size_t up = 0;; ++up)
        {
            const AstNode* parentNode = sema.visit().parentNode(up);
            if (!parentNode)
                return false;

            if (parentNode->is(AstNodeId::CompilerTypeExpr))
                return true;

            if (const auto* compilerCall = parentNode->safeCast<AstCompilerCallOne>())
            {
                if (isTypeOnlyCompilerIntrinsic(sema.token(compilerCall->codeRef()).id))
                    return true;
            }
        }
    }

    bool isCurrentImplFamilySymbol(const SymbolImpl& currentImpl, const Symbol& symbol)
    {
        const SymbolMap* owner = symbol.ownerSymMap();
        if (!owner)
            return false;
        if (owner == static_cast<const SymbolMap*>(&currentImpl))
            return true;

        if (currentImpl.isForStruct())
        {
            const SymbolStruct* target = currentImpl.symStruct();
            if (!target)
                return false;
            if (owner->isStruct())
                return &owner->cast<SymbolStruct>() == target;
            if (!owner->isImpl())
                return false;

            const auto& ownerImpl = owner->cast<SymbolImpl>();
            return ownerImpl.isForStruct() && ownerImpl.symStruct() == target;
        }

        if (currentImpl.isForEnum())
        {
            const SymbolEnum* target = currentImpl.symEnum();
            if (!target)
                return false;
            if (owner->isEnum())
                return &owner->cast<SymbolEnum>() == target;
            if (!owner->isImpl())
                return false;

            const auto& ownerImpl = owner->cast<SymbolImpl>();
            return ownerImpl.isForEnum() && ownerImpl.symEnum() == target;
        }

        return false;
    }

    bool subtreeContains(Sema& sema, AstNodeRef rootRef, AstNodeRef needleRef)
    {
        if (rootRef.isInvalid())
            return false;
        if (rootRef == needleRef)
            return true;

        SmallVector<AstNodeRef> children;
        sema.node(rootRef).collectChildrenFromAst(children, sema.ast());

        for (const AstNodeRef childRef : children)
        {
            if (subtreeContains(sema, childRef, needleRef))
                return true;
        }

        return false;
    }

    bool isSwagOperatorsAttributeCall(Sema& sema, const AstCallExpr& call)
    {
        if (!call.hasFlag(AstCallExprFlagsE::AttributeContext))
            return false;

        const SemaNodeView  calleeView  = sema.viewNodeSymbolList(call.nodeExprRef);
        const IdentifierRef operatorsId = sema.idMgr().predefined(IdentifierManager::PredefinedName::Operators);
        for (const Symbol* symbol : calleeView.symbols())
        {
            if (!symbol || !symbol->isFunction())
                continue;

            const auto& function = symbol->cast<SymbolFunction>();
            if (function.idRef() == operatorsId && function.isAttribute() && function.inSwagNamespace(sema.ctx()))
                return true;
        }

        return false;
    }

    bool isBareSwagOperatorsArgument(Sema& sema)
    {
        const AstNodeRef currentRef = sema.curNodeRef();
        for (size_t up = 0;; ++up)
        {
            const AstNodeRef parentRef = sema.visit().parentNodeRef(up);
            if (parentRef.isInvalid())
                return false;

            const AstNode& parent = sema.node(parentRef);
            if (const auto* call = parent.safeCast<AstCallExpr>())
            {
                if (subtreeContains(sema, call->nodeExprRef, currentRef))
                    return false;

                return isSwagOperatorsAttributeCall(sema, *call);
            }
        }
    }

    bool trySetSwagOperatorsNameConstant(Sema& sema, const AstIdentifier& node)
    {
        if (!node.codeRef().isValid())
            return false;

        const std::string_view operatorName = sema.tokenString(node.codeRef());
        if (!LangSpec::isSpecOpName(operatorName))
            return false;
        if (!isBareSwagOperatorsArgument(sema))
            return false;

        const ConstantValue constant = ConstantValue::makeString(sema.ctx(), operatorName);
        const ConstantRef   cstRef   = sema.cstMgr().addConstant(sema.ctx(), constant);

        sema.setType(sema.curNodeRef(), sema.typeMgr().typeString());
        sema.setConstant(sema.curNodeRef(), cstRef);
        sema.setIsValue(sema.curNode());
        sema.unsetIsLValue(sema.curNodeRef());

        return true;
    }

    IdentifierRef currentImplRegistrationTargetId(const SymbolImpl& currentImpl)
    {
        if (currentImpl.isForStruct())
            return currentImpl.symStruct()->idRef();
        if (currentImpl.isForEnum())
            return currentImpl.symEnum()->idRef();

        return IdentifierRef::invalid();
    }

    template<typename T>
    IdentifierRef pendingImplOverloadTargetId(Sema& sema, const bool allowOverloadSet, std::span<T> symbols)
    {
        if (!allowOverloadSet)
            return IdentifierRef::invalid();

        const SymbolImpl* currentImpl = sema.frame().currentImpl();
        if (!currentImpl)
            return IdentifierRef::invalid();

        const IdentifierRef targetIdRef = currentImplRegistrationTargetId(*currentImpl);
        if (!targetIdRef.isValid())
            return IdentifierRef::invalid();
        if (sema.compiler().pendingImplRegistrations(targetIdRef) == 0)
            return IdentifierRef::invalid();

        bool hasCurrentImplFamilyCandidate = false;
        for (const Symbol* symbol : symbols)
        {
            if (!symbol || !symbol->acceptOverloads())
                return IdentifierRef::invalid();
            if (isCurrentImplFamilySymbol(*currentImpl, *symbol))
                hasCurrentImplFamilyCandidate = true;
        }

        if (!hasCurrentImplFamilyCandidate)
            return IdentifierRef::invalid();

        return targetIdRef;
    }

    template<typename T>
    Result semaQuotedGenericCommon(Sema& sema, const T& node)
    {
        SmallVector<AstNodeRef> genericArgs;
        genericArgs.clear();
        if constexpr (std::is_same_v<T, AstQuotedExpr>)
            SemaGeneric::appendExplicitGenericArgs(node, genericArgs);
        else
            SemaGeneric::appendExplicitGenericArgs(sema.ast(), node, genericArgs);

        const SemaNodeView baseView    = sema.viewNodeSymbolList(node.nodeExprRef);
        const auto         baseSymbols = baseView.symbols();

        SmallVector<Symbol*> specializedFunctions;
        SymbolStruct*        specializedStruct = nullptr;

        // A failed 'where' constraint only rejects its own overload. It is reported when it rejected every function.
        SymbolFunction* firstWhereRejected = nullptr;
        bool            allWhereRejected   = true;

        bool sawFunction = false;
        bool sawStruct   = false;

        for (const Symbol* baseSym : baseSymbols)
        {
            if (!baseSym)
                continue;

            const Symbol* resolvedSym = resolveAliasedBaseSymbol(baseSym);
            if (!resolvedSym)
                continue;

            if (resolvedSym->isFunction())
            {
                sawFunction = true;
                auto& fn    = const_cast<Symbol*>(resolvedSym)->cast<SymbolFunction>();

                SymbolFunction* instance = nullptr;
                CastFailure     whereFailure;
                SWC_RESULT(SemaGeneric::instantiateFunctionExplicit(sema, fn, genericArgs.span(), instance, &whereFailure));
                if (instance)
                    specializedFunctions.push_back(instance);

                if (whereFailure.diagId == DiagnosticId::None)
                    allWhereRejected = false;
                else if (!firstWhereRejected)
                    firstWhereRejected = &fn;
            }
            else if (resolvedSym->isStruct())
            {
                sawStruct = true;
                auto& st  = const_cast<Symbol*>(resolvedSym)->cast<SymbolStruct>();
                if (!st.isGenericRoot())
                    continue;

                SymbolStruct* instance = nullptr;
                SWC_RESULT(SemaGeneric::instantiateStructExplicit(sema, st, genericArgs.span(), instance, true));
                if (instance)
                {
                    if (specializedStruct && specializedStruct != instance)
                    {
                        SmallVector<const Symbol*> ambiguous;
                        ambiguous.push_back(specializedStruct);
                        ambiguous.push_back(instance);

                        return SemaError::raiseAmbiguousSymbol(sema, sema.curNodeRef(), ambiguous.span());
                    }

                    specializedStruct = instance;
                }
            }
        }

        if (!specializedFunctions.empty())
        {
            if (specializedFunctions.size() == 1)
            {
                sema.setSymbol(sema.curNodeRef(), specializedFunctions.front());
            }
            else
            {
                sema.setSymbolList(sema.curNodeRef(), specializedFunctions.span());
            }

            return Result::Continue;
        }

        if (specializedStruct)
        {
            const TypeRef specializedTypeRef = SemaHelpers::ensureStructTypeRef(sema, *specializedStruct);

            sema.setSymbol(sema.curNodeRef(), specializedStruct);
            sema.setType(sema.curNodeRef(), specializedTypeRef);
            return Result::Continue;
        }

        if (firstWhereRejected && allWhereRejected)
        {
            SymbolFunction* instance = nullptr;
            return SemaGeneric::instantiateFunctionExplicit(sema, *firstWhereRejected, genericArgs.span(), instance);
        }

        if (sawFunction)
        {
            SmallVector<Symbol*> functions;
            if (appendFunctionSymbols(baseSymbols, functions))
            {
                if (functions.size() == 1)
                    sema.setSymbol(sema.curNodeRef(), functions.front());
                else
                    sema.setSymbolList(sema.curNodeRef(), functions.span());

                return Result::Continue;
            }
        }

        if (sawStruct)
            return SemaError::raise(sema, DiagnosticId::sema_err_not_type, sema.curNodeRef());
        if (sawFunction)
            return SemaError::raise(sema, DiagnosticId::sema_err_not_callable, sema.curNodeRef());

        return SemaError::raise(sema, DiagnosticId::sema_err_not_type, sema.curNodeRef());
    }

    // Late globals start as zero storage behind a non-null exposed type, so a read is guarded
    // at runtime; pure stores, address-taking and null tests clear the guard. No cross-function
    // proof exists, but the flow post-pass drops a guard that an earlier store or read settles.
    Result setupLateGlobalReadGuard(Sema& sema, const SourceCodeRef& codeRef)
    {
        SWC_RESULT(SemaHelpers::setupRuntimeSafetyPanic(sema, sema.curNodeRef(), Runtime::SafetyWhat::Null, codeRef));
        if (sema.isCurrentFunction())
            sema.noteInitFlowCandidate();
        return Result::Continue;
    }
}

Result AstIdentifier::semaPostNode(Sema& sema) const
{
    // An unresolved identifier inside #defined can already be folded to false.
    const SemaNodeView view = sema.curViewConstant();

    // Macro injection pre-resolves caller names before declarations in the injected
    // block exist. A caller constant still needs the local-shadow check below.
    if (view.cstRef().isValid() && !hasFlag(AstIdentifierFlagsE::MacroInjectCallerBinding))
        return Result::Continue;

    if (hasFlag(AstIdentifierFlagsE::ConstantBinding))
    {
        const SemaNodeView storedView = sema.viewStored(sema.curNodeRef(), SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        if (storedView.cstRef().isValid())
        {
            if (storedView.typeRef().isValid())
                sema.setType(sema.curNodeRef(), storedView.typeRef());
            sema.setConstant(sema.curNodeRef(), storedView.cstRef());
            sema.setIsValue(sema.curNodeRef());
            sema.unsetIsLValue(sema.curNodeRef());

            return Result::Continue;
        }
    }

    // Nothing below mutates this node's payload before the lookup binds it, so the one view
    // serves every symbol test up to there.
    const SemaNodeView  symbolView   = sema.curViewSymbol();
    const Symbol* const storedSymbol = symbolView.sym();
    if (!codeRef().isValid() && storedSymbol)
        return Result::Continue;

    const Symbol* macroInjectStoredSymbol = nullptr;
    if (hasFlag(AstIdentifierFlagsE::PreResolvedSymbol) && storedSymbol)
    {
        if (!hasFlag(AstIdentifierFlagsE::MacroInjectCallerBinding))
        {
            // Pre-resolved late globals skip ordinary lookup. Install their read guard
            // here as well, including when an inline clone preserves the symbol.
            if (storedSymbol->isVariable() && storedSymbol->cast<SymbolVariable>().hasExtraFlag(SymbolVariableFlagsE::LateInit))
                SWC_RESULT(setupLateGlobalReadGuard(sema, codeRef()));

            return Result::Continue;
        }

        const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, codeRef());
        if (!hasMacroInjectCallerShadowingLocalSymbol(sema, idRef, *storedSymbol))
            macroInjectStoredSymbol = storedSymbol;
    }

    const AstNodeRef parentRef = sema.visit().parentNodeRef();
    if (parentRef.isValid() && sema.node(parentRef).is(AstNodeId::SuffixLiteral))
        return Result::Continue;

    if (codeRef().isValid() && sema.token(codeRef()).id == TokenId::SymDot)
    {
        if (symbolView.sym() || symbolView.hasSymbolList())
            return Result::Continue;
    }

    if (trySetSwagOperatorsNameConstant(sema, *this))
        return Result::Continue;

    if (sema.curViewType().typeRef().isValid())
    {
        if (parentRef.isValid())
        {
            const AstNode& parentNode = sema.node(parentRef);
            if (parentNode.is(AstNodeId::NamedType))
                return Result::Continue;

            // A cross-AST clone may retain the resolved type of T{...} without its
            // symbol, since a node stores either. Reusing that type avoids looking
            // up namespace-private T again in the destination scope.
            if (const auto* structInit = parentNode.safeCast<AstStructInitializerList>();
                structInit && structInit->nodeWhatRef == sema.curNodeRef())
                return Result::Continue;

            if (!symbolView.sym() && !symbolView.hasSymbolList())
            {
                // An inline clone carries the resolved destination type across scopes,
                // including aliases that are private to the function's namespace.
                if (const auto* cast = parentNode.safeCast<AstCastExpr>(); cast && cast->nodeTypeRef == sema.curNodeRef())
                    return Result::Continue;
            }

            if (parentNode.is(AstNodeId::QuotedExpr) || parentNode.is(AstNodeId::GenericArgListExpr))
            {
                if (symbolView.sym() || symbolView.hasSymbolList())
                    return Result::Continue;
            }

            // Generic clones may seed a type on an identifier such as #sizeof(T).
            // Type-only operands can skip lookup, while declarations still need
            // symbol binding even after their final type is known.
            if (!symbolView.sym() && !symbolView.hasSymbolList())
            {
                if (hasFlag(AstIdentifierFlagsE::GenericTypeBinding))
                    return Result::Continue;

                if (const auto* compilerCall = parentNode.safeCast<AstCompilerCallOne>())
                {
                    if (isTypeOnlyCompilerIntrinsic(sema.token(compilerCall->codeRef()).id))
                        return Result::Continue;
                }
            }
        }
    }

    const Symbol* sym = macroInjectStoredSymbol;
    if (!sym)
    {
        const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, codeRef());
        // Parser tags the callee expression when building a call: `foo()`.
        const bool allowOverloadSet = hasFlag(AstIdentifierFlagsE::CallCallee) || hasFlag(AstIdentifierFlagsE::InCompilerDefined);

        MatchContext lookUpCxt;
        lookUpCxt.codeRef = codeRef();
        if (lookupCanUsePendingTypeScopeSymbol(sema, parentRef))
            lookUpCxt.noWaitOnPendingSymbols = true;

        const Result ret = Match::match(sema, lookUpCxt, idRef);
        if (ret == Result::Pause && hasFlag(AstIdentifierFlagsE::InCompilerDefined))
            return sema.waitCompilerDefined(idRef, codeRef());

        SWC_RESULT(ret);

        // A forward type can be used before its layout is ready, but only after its
        // declaration has passed the enclosing compiler conditions. Otherwise a lone
        // inactive candidate can escape lookup and silently poison its field owner.
        while (lookUpCxt.noWaitOnPendingSymbols && lookUpCxt.count() == 1)
        {
            const Symbol* candidate = lookUpCxt.symbols().front();
            if (isUnconditionalForwardType(sema, *candidate, codeRef()))
                break;

            const Result ready = sema.waitDeclared(candidate, codeRef());
            if (!candidate->isExcludedByCondition())
            {
                SWC_RESULT(ready);
                break;
            }

            SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        }

        // A named type may use one unfinished declaration to support recursive types.
        // With homonyms, first resolve conditional declarations before deciding ambiguity.
        if (lookUpCxt.noWaitOnPendingSymbols && lookUpCxt.count() > 1)
        {
            lookUpCxt.noWaitOnPendingSymbols = false;
            SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        }

        // A call inside an impl can see the current impl before sibling impls have
        // finished registering. Wait once so overload resolution sees the whole set.
        const IdentifierRef pendingImplTargetIdRef = pendingImplOverloadTargetId(sema, allowOverloadSet, lookUpCxt.symbols().span());
        if (pendingImplTargetIdRef.isValid())
            return sema.waitImplRegistrations(pendingImplTargetIdRef, codeRef());

        const bool deferAmbiguityToMemberAccess = lookUpCxt.count() > 1 && isMemberAccessLeftOperand(sema, parentRef, sema.curNodeRef());
        if (deferAmbiguityToMemberAccess)
            SWC_RESULT(SemaSymbolLookup::bindSymbolList(sema, sema.curNodeRef(), false, lookUpCxt.symbols().span()));
        else
            SWC_RESULT(SemaSymbolLookup::bindResolvedSymbols(sema, sema.curNodeRef(), allowOverloadSet, lookUpCxt.symbols().span()));

        sym = sema.curViewSymbol().sym();
    }

    if (sym && sym->isVariable())
    {
        const SymbolVariable& symVar = sym->cast<SymbolVariable>();
        symVar.markReferenced();
        if (symVar.hasExtraFlag(SymbolVariableFlagsE::Parameter) && symVar.isInlineBound())
        {
            // A name resolved after inlining may still resolve to the callee parameter.
            // Rebind this node's stored symbol to the caller binding: a substitute alone
            // leaves ABI-parameter references in clones and codegen, where the caller
            // has no such incoming argument.
            for (const auto* payload = SemaHelpers::effectiveInlinePayload(sema); payload; payload = payload->parentInlinePayload)
            {
                if (!payload->sourceFunction || SemaInline::usesCallerScope(payload))
                    continue;

                const SemaClone::ParamBinding* binding = nullptr;
                for (const auto& candidate : payload->argMappings)
                {
                    if (candidate.sourceParam == sym)
                    {
                        binding = &candidate;
                        break;
                    }
                }
                if (!binding)
                    continue;

                const AstNodeRef curRef = sema.curNodeRef();

                // A constant binding - a folded typed argument - is the constant itself.
                if (binding->cstRef.isValid())
                {
                    if (binding->typeRef.isValid())
                        sema.setType(curRef, binding->typeRef);
                    sema.setConstant(curRef, binding->cstRef);
                    sema.setIsValue(curRef);
                    sema.unsetIsLValue(curRef);
                    return Result::Continue;
                }

                // Use the pre-resolved home of an ordinary inline parameter.
                // A binding that still carries a type, such as a variadic pack, uses
                // the clone-time cast below to retain its parameter type.
                if (binding->exprRef.isValid() && !binding->typeRef.isValid())
                {
                    const AstNode& bound = sema.node(binding->exprRef);
                    const Symbol*  home  = bound.is(AstNodeId::Identifier) && bound.cast<AstIdentifier>().hasFlag(AstIdentifierFlagsE::PreResolvedSymbol)
                                               ? sema.viewStored(binding->exprRef, SemaNodeViewPartE::Symbol).sym()
                                               : nullptr;
                    if (home && home->isVariable())
                    {
                        sema.setSymbol(curRef, home);
                        return Result::Continue;
                    }
                }

                // Not homed - a caller expression bound in place: substitute the bound expression.
                const SemaClone::CloneContext context{std::span{binding, 1}};
                const AstNodeRef              replacement = SemaClone::cloneAst(sema, curRef, context);
                if (replacement.isInvalid())
                    return Result::Error;

                sema.setSubstitute(curRef, replacement);
                sema.restartCurrentNode(replacement);
                return Result::Continue;
            }
        }

        const IdentifierRef meId = sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);

        const bool isMacroInjectClosureCapture = macroInjectStoredSymbol == sym && hasFlag(AstIdentifierFlagsE::InClosureCapture);
        const bool isCallerScopeClosureCapture = hasFlag(AstIdentifierFlagsE::InClosureCapture) && (SemaInline::usesCallerScope(sema.frame().currentInlinePayload()) || functionOrLexicalParentUsesCallerScope(sema.currentFunction()));
        const bool isImplicitReceiver          = symVar.idRef() == meId;
        const bool isCompilerDefined           = hasFlag(AstIdentifierFlagsE::InCompilerDefined);

        const SymbolFunction* localFnBoundary = !isMacroInjectClosureCapture && !isCallerScopeClosureCapture && !isImplicitReceiver && !isCompilerDefined && sema.currentFunction() ? localFunctionBoundaryForOuterVariable(sema, *sema.currentFunction(), symVar) : nullptr;

        // A name only asked for its type ('#typeof(x)') crosses no boundary either. That test
        // walks the visit path to its root, so it is asked only of a name that would cross one.
        if (localFnBoundary && isTypeOnlyCompilerIdentifierUse(sema))
            localFnBoundary = nullptr;
        if (localFnBoundary)
        {
            auto diag = SemaError::report(sema, DiagnosticId::sema_err_local_function_outer_scope_variable, sema.curNodeRef());
            diag.addArgument(Diagnostic::ARG_SYM, symVar.name(sema.ctx()));

            if (localFnBoundary->decl())
            {
                diag.addNote(DiagnosticId::sema_note_function_declared_here);
                diag.last().addArgument(Diagnostic::ARG_SYM, localFnBoundary->name(sema.ctx()));
                diag.last().addSpan(localFnBoundary->codeRange(sema.ctx()));
            }

            if (symVar.decl())
            {
                diag.addNote(DiagnosticId::sema_note_capture_source_declared_here);
                diag.last().addArgument(Diagnostic::ARG_SYM, symVar.name(sema.ctx()));
                diag.last().addSpan(symVar.codeRange(sema.ctx()));
            }

            diag.report(sema.ctx());

            return Result::Error;
        }

        SWC_RESULT(checkInstanceFieldReceiver(sema, symVar));

        if (symVar.hasExtraFlag(SymbolVariableFlagsE::LateInit))
            SWC_RESULT(setupLateGlobalReadGuard(sema, codeRef()));
    }

    if (sym && requiresExplicitClosureCapture(sema, *sym))
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_closure_capture_missing, sema.curNodeRef());
        diag.addArgument(Diagnostic::ARG_SYM, sym->name(sema.ctx()));
        if (sym->decl())
        {
            diag.addNote(DiagnosticId::sema_note_capture_source_declared_here);
            diag.last().addArgument(Diagnostic::ARG_SYM, sym->name(sema.ctx()));
            diag.last().addSpan(sym->codeRange(sema.ctx()));
        }
        diag.report(sema.ctx());

        return Result::Error;
    }

    return Result::Continue;
}

Result AstQuotedExpr::semaPostNode(Sema& sema) const
{
    if (sema.hasSubstitute(sema.curNodeRef()))
        return Result::Continue;

    return semaQuotedGenericCommon(sema, *this);
}

Result AstGenericArgListExpr::semaPostNode(Sema& sema) const
{
    return semaQuotedGenericCommon(sema, *this);
}

SWC_END_NAMESPACE();

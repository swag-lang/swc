#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Ast/Sema.Loop.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaEscape.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // Loop locals are lexical declarations and must not inherit a caller lookup override.
    template<typename T>
    T& registerLoopScopeSymbol(Sema& sema, const AstNode& node, TokenRef tokNameRef)
    {
        return SemaHelpers::withoutLookupOverride(sema, [&]() -> T& { return SemaHelpers::registerSymbol<T>(sema, node, tokNameRef); });
    }

    SymbolVariable& registerLoopTemporary(Sema& sema, const AstNode& node, std::string_view name)
    {
        auto& symbol = SemaHelpers::withoutLookupOverride(sema, [&]() -> SymbolVariable& { return SemaHelpers::registerUniqueSymbol<SymbolVariable>(sema, node, name); });
        symbol.markCompilerTemporary();
        return symbol;
    }

    bool assignmentWritesSymbol(Sema& sema, AstNodeRef targetRef, const SymbolVariable& symbol)
    {
        while (targetRef.isValid())
        {
            const AstNodeRef resolvedRef = sema.resolvedNodeRef(targetRef);
            if (resolvedRef.isValid())
                targetRef = resolvedRef;

            const AstNode& target = sema.node(targetRef);
            if (target.is(AstNodeId::Identifier))
                return sema.viewSymbol(targetRef).sym() == &symbol;
            if (target.is(AstNodeId::MemberAccessExpr))
                targetRef = target.cast<AstMemberAccessExpr>().nodeLeftRef;
            else if (target.is(AstNodeId::IndexExpr))
                targetRef = target.cast<AstIndexExpr>().nodeExprRef;
            else if (target.is(AstNodeId::IndexListExpr))
                targetRef = target.cast<AstIndexListExpr>().nodeExprRef;
            else if (target.is(AstNodeId::AssignList))
                return true;
            else
                return false;
        }

        return true;
    }

    bool loopIndexCanBeWritten(Sema& sema, AstNodeRef loopRef, AstNodeRef bodyRef)
    {
        const Symbol* symbol = sema.viewSymbol(loopRef).sym();
        if (!symbol || !symbol->isVariable())
            return true;

        const auto& index = symbol->cast<SymbolVariable>();
        if (index.hasExtraFlag(SymbolVariableFlagsE::NeedsAddressableStorage) || index.closureCaptureByRef())
            return true;

        SmallVector<AstNodeRef> pending;
        pending.push_back(bodyRef);
        uint32_t budget = 16384;
        while (!pending.empty() && budget--)
        {
            const AstNodeRef nodeRef = pending.back();
            pending.pop_back();
            if (nodeRef.isInvalid())
                continue;

            const AstNode& node = sema.node(nodeRef);
            if (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
                continue;
            if (node.is(AstNodeId::AssignStmt) && assignmentWritesSymbol(sema, node.cast<AstAssignStmt>().nodeLeftRef, index))
                return true;

            node.collectChildrenFromAst(pending, sema.ast());
        }

        return !pending.empty();
    }

    template<typename Node>
    SWC_FORCE_INLINE Result finishConditionalLoopChild(Sema& sema, const Node& node, const AstNodeRef& childRef)
    {
        if (childRef == node.nodeExprRef)
        {
            SemaNodeView view = sema.viewNodeTypeConstant(node.nodeExprRef);
            SWC_RESULT(SemaCheck::castToBool(sema, view));
        }

        // The body runs zero or more times: union its borrow effects with the entry state.
        if (childRef == node.nodeBodyRef)
            sema.popEscapeBranch(true);

        return Result::Continue;
    }

    Result reportScopeStatement(Sema& sema, DiagnosticId diagId, AstNodeRef scopeRef)
    {
        const AstNode& scopeNode = sema.node(scopeRef);
        auto           diag      = SemaError::report(sema, diagId, sema.curNodeRef());

        if (const TokenRef tokNameRef = scopeNode.cast<AstScopeStmt>().tokNameRef; tokNameRef.isValid())
        {
            const SourceCodeRef nameCodeRef{scopeNode.srcViewRef(), tokNameRef};
            diag.addArgument(Diagnostic::ARG_SYM, sema.token(nameCodeRef).string(sema.srcView(nameCodeRef.srcViewRef)));
        }

        diag.addNote(DiagnosticId::sema_note_enclosing_scope_here);
        diag.last().addSpan(scopeNode.codeRange(sema.ctx()));
        diag.report(sema.ctx());

        return Result::Error;
    }

    Result concretizeForRangeBounds(Sema& sema, AstNodeRef rangeRef)
    {
        const auto& range        = sema.node(rangeRef).cast<AstRangeExpr>();
        TypeRef     indexTypeRef = TypeRef::invalid();
        for (const AstNodeRef boundRef : {range.nodeExprDownRef, range.nodeExprUpRef})
        {
            if (boundRef.isInvalid())
                continue;

            SemaNodeView bound = sema.viewNodeTypeConstant(boundRef);
            if (bound.type()->isIntUnsized())
            {
                ConstantRef concreteRef;
                SWC_RESULT(Cast::concretizeConstant(sema, concreteRef, boundRef, bound.cstRef(), TypeInfo::Sign::Unknown));
                sema.setConstant(boundRef, concreteRef);
                bound.recompute(sema, SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            }

            indexTypeRef = indexTypeRef.isValid() ? sema.typeMgr().promote(indexTypeRef, bound.typeRef(), false) : bound.typeRef();
        }

        for (const AstNodeRef boundRef : {range.nodeExprDownRef, range.nodeExprUpRef})
        {
            if (boundRef.isInvalid())
                continue;

            SemaNodeView bound = sema.viewNodeTypeConstant(boundRef);
            SWC_RESULT(Cast::castIfNeeded(sema, bound, indexTypeRef, CastKind::Implicit));
        }

        // A loop index needs runtime storage, even when both bounds were flexible literals.
        sema.setType(rangeRef, indexTypeRef);
        return Result::Continue;
    }

    Result resolveForStmtIndexTypeRef(Sema& sema, TypeRef& outTypeRef, AstNodeRef forRef, const AstForStmt& node)
    {
        outTypeRef = TypeRef::invalid();
        if (sema.node(node.nodeExprRef).is(AstNodeId::RangeExpr))
        {
            outTypeRef = sema.viewType(node.nodeExprRef).typeRef();
            return Result::Continue;
        }

        if (const auto* payload = sema.semaPayload<LoopSemaPayload>(forRef))
        {
            outTypeRef = payload->indexTypeRef;
            return Result::Continue;
        }

        SemaHelpers::CountOfResultInfo countResult;
        SWC_RESULT(SemaHelpers::resolveCountOfResult(sema, countResult, node.nodeExprRef));
        outTypeRef = countResult.typeRef;
        return Result::Continue;
    }

    TypeRef foreachInternalArrayType(Sema& sema, TypeRef elemTypeRef, uint64_t count)
    {
        const std::array<uint64_t, 1> dims = {count};
        return sema.typeMgr().addArrayType(dims, elemTypeRef);
    }

    const SymbolEnum* enumTypeExprSymbol(Sema& sema, const SemaNodeView& exprView)
    {
        if (exprView.typeRef().isValid())
        {
            if (const SymbolEnum* symEnum = SemaHelpers::enumSymbolFromType(sema, *exprView.type()))
                return symEnum;
        }

        const SemaNodeView symView = sema.viewSymbol(exprView.nodeRef());
        if (symView.sym() && symView.sym()->isEnum())
            return &symView.sym()->cast<SymbolEnum>();
        if (symView.sym() && symView.sym()->isAlias())
        {
            const auto& symAlias = symView.sym()->cast<SymbolAlias>();
            if (symAlias.aliasedSymbol() && symAlias.aliasedSymbol()->isEnum())
                return &symAlias.aliasedSymbol()->cast<SymbolEnum>();

            return SemaHelpers::enumSymbolFromTypeRef(sema, symAlias.underlyingTypeRef());
        }

        return nullptr;
    }

    bool isEnumTypeExpr(Sema& sema, const SemaNodeView& exprView)
    {
        return enumTypeExprSymbol(sema, exprView) != nullptr;
    }

    const SymbolStruct* foreachVisitOwnerStruct(Sema& sema, const SemaNodeView& exprView)
    {
        if (!exprView.type())
            return nullptr;

        TypeRef typeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), exprView.typeRef());
        if (!typeRef.isValid())
            typeRef = exprView.typeRef();

        const TypeInfo& type = sema.typeMgr().get(typeRef);
        if (!type.isStruct())
            return nullptr;

        return &type.payloadSymStruct();
    }

    Result raiseForeachTypeNotVisitable(Sema& sema, const AstForeachStmt& node, TypeRef typeRef)
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_type_not_visitable, node.nodeExprRef, SemaError::ReportLocation::Children);
        diag.addArgument(Diagnostic::ARG_TYPE, typeRef);
        diag.report(sema.ctx());

        return Result::Error;
    }

    TokenRef forStmtNameRef(Sema& sema, const AstForStmt& node)
    {
        if (node.spanNamesRef.isInvalid())
            return TokenRef::invalid();

        SmallVector<TokenRef> tokNames;
        sema.ast().appendTokens(tokNames, node.spanNamesRef);
        return tokNames.empty() ? TokenRef::invalid() : tokNames.front();
    }

    // A named 'for' over a collection iterates the element values: retype the node into
    // a ForeachStmt in place (same layout) and resume with the foreach semantics.
    Result retypeForAsForeach(Sema& sema, const AstNodeRef& childRef)
    {
        AstNode& node = sema.node(sema.curNodeRef());
        node.setId(AstNodeId::ForeachStmt);
        return node.cast<AstForeachStmt>().semaPostNodeChild(sema, childRef);
    }

    bool isForCountIntExpr(Sema& sema, const SemaNodeView& exprView)
    {
        if (exprView.cst() && exprView.cst()->isInt())
            return true;

        if (!exprView.type())
            return false;

        TypeRef typeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), exprView.typeRef());
        if (!typeRef.isValid())
            typeRef = exprView.typeRef();

        return sema.typeMgr().get(typeRef).isInt();
    }

    Result setupForLoopBoundCheck(Sema& sema, const AstForStmt& node, const LoopSemaPayload& payload)
    {
        // Range loops test bounds on entry, so an inverted dynamic range is empty.
        // Sema.Range rejects proven constant inversions; slicing still needs a
        // length check rather than an iteration predicate.
        if (payload.isRangeLoop)
            return Result::Continue;

        const TypeRef countTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), payload.indexTypeRef);
        if (!countTypeRef.isValid())
            return Result::Continue;

        const TypeInfo& countType = sema.typeMgr().get(countTypeRef);
        if (!countType.isIntSigned() || payload.countCstRef.isValid())
            return Result::Continue;

        return SemaHelpers::setupRuntimeSafetyPanic(sema, node.nodeExprRef, Runtime::SafetyWhat::BoundCheck, sema.node(node.nodeExprRef).codeRef(), IdentifierManager::RuntimeFunctionKind::LoopCountPanic);
    }

    Result validateForeachAliasCount(Sema& sema, const AstForeachStmt& node)
    {
        SmallVector<TokenRef> tokNames;
        sema.ast().appendTokens(tokNames, node.spanNamesRef);
        if (tokNames.size() <= 2)
            return Result::Continue;

        const TokenRef errorTokRef = tokNames[2].isValid() ? tokNames[2] : node.tokRef();
        auto           diag        = SemaError::report(sema, DiagnosticId::sema_err_foreach_too_many_names, SourceCodeRef{node.srcViewRef(), errorTokRef});
        diag.addArgument(Diagnostic::ARG_VALUE, static_cast<uint32_t>(tokNames.size()));
        diag.report(sema.ctx());

        return Result::Error;
    }

    void pushLoopFrame(Sema& sema, AstNodeRef loopRef, const SymbolVariable* iterationRoot = nullptr, AstNodeRef iterationSourceRef = AstNodeRef::invalid(), AstNodeRef iterationBodyRef = AstNodeRef::invalid())
    {
        SemaFrame frame = sema.frame();
        frame.setCurrentBreakContent(loopRef, SemaFrame::BreakContextKind::Loop);
        if (iterationBodyRef.isValid())
            SemaHelpers::killNarrowFactsForLoopBody(sema, iterationBodyRef, frame);

        // A collection iterated by this loop: a structural mutation of that same storage
        // in the body (Array.add / remove / ...) invalidates the snapshot the loop reads.
        if (iterationRoot)
            frame.pushIterationBorrow({iterationRoot, iterationSourceRef, iterationBodyRef});

        sema.pushFramePopOnPostNode(std::move(frame));
    }

    Result ensureLoopLocalStorage(Sema& sema, SymbolVariable& symVar, TypeRef typeRef)
    {
        SemaHelpers::ensureCurrentLocalScopeSymbol(sema, &symVar);
        return SemaHelpers::ensureRuntimeStorageDeclaredAndCompleted(sema, symVar, typeRef);
    }

    template<typename F>
    SymbolVariable& getOrCreateLoopLocalSymbol(LoopSemaPayload& payload, size_t index, const F& createSymbol)
    {
        if (payload.localSymbols.size() > index)
            return payload.localSymbols[index]->cast<SymbolVariable>();

        SWC_ASSERT(payload.localSymbols.size() == index);
        auto& symVar = createSymbol();
        payload.localSymbols.push_back(&symVar);

        return symVar;
    }

    Result appendForeachAliasSymbols(Sema& sema, SmallVector<Symbol*>& outSymbols, LoopSemaPayload& payload, const AstForeachStmt& node, TypeRef valueTypeRef, TypeRef indexTypeRef)
    {
        SmallVector<TokenRef> tokNames;
        sema.ast().appendTokens(tokNames, node.spanNamesRef);

        // Position zero is the element and position one the index; a discarded position
        // carries no token and declares nothing.
        const size_t count = std::min<size_t>(tokNames.size(), 2);
        size_t       index = 0;
        for (size_t i = 0; i < count; ++i)
        {
            const TokenRef tokNameRef = tokNames[i];
            if (tokNameRef.isInvalid())
                continue;

            auto&         symVar         = getOrCreateLoopLocalSymbol(payload, index, [&]() -> SymbolVariable& { return registerLoopScopeSymbol<SymbolVariable>(sema, node, tokNameRef); });
            const TypeRef bindingTypeRef = i == 1 ? indexTypeRef : valueTypeRef;
            SWC_RESULT(ensureLoopLocalStorage(sema, symVar, bindingTypeRef));
            outSymbols.push_back(&symVar);
            index += 1;
        }

        return Result::Continue;
    }

    Result concretizeForeachAggregateArraySource(Sema& sema, AstNodeRef exprRef)
    {
        SemaNodeView exprView(sema, exprRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        if (!exprView.type() || !exprView.type()->isAggregateArray())
            return Result::Continue;

        if (exprView.cst())
        {
            ConstantRef newCstRef = ConstantRef::invalid();
            SWC_RESULT(Cast::concretizeConstant(sema, newCstRef, exprView.nodeRef(), exprView.cstRef(), TypeInfo::Sign::Unknown));

            sema.setConstant(exprView.nodeRef(), newCstRef);
            exprView = SemaNodeView(sema, exprRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        }

        const TypeRef concreteArrayTypeRef = SemaHelpers::deduceConcretizedAggregateArrayType(sema, exprView.typeRef(), exprView.cstRef());
        if (concreteArrayTypeRef == exprView.typeRef())
            return Result::Continue;

        const AstNodeRef sourceNodeRef = exprView.nodeRef();
        SWC_RESULT(Cast::cast(sema, exprView, concreteArrayTypeRef, CastKind::Implicit));
        if (exprView.nodeRef() != sourceNodeRef)
            sema.setSubstitute(exprRef, exprView.nodeRef());

        return Result::Continue;
    }

    Result foreachElementTypes(Sema& sema, const AstForeachStmt& node, const SemaNodeView& exprView, TypeRef& valueTypeRef, TypeRef& indexTypeRef, bool& outBindsValueAddress)
    {
        outBindsValueAddress = false;

        bool sourceIsConst = false;
        bool sourceIsEnum  = false;

        if (const SymbolEnum* symEnum = enumTypeExprSymbol(sema, exprView))
        {
            valueTypeRef = symEnum->typeRef();
            indexTypeRef = sema.typeMgr().typeU64();
            sourceIsEnum = true;
        }
        else
        {
            if (!exprView.type())
                return SemaError::raise(sema, DiagnosticId::sema_err_not_value_expr, exprView.nodeRef());

            const TypeRef   sourceTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), exprView.typeRef());
            const TypeInfo& sourceType    = sema.typeMgr().get(sourceTypeRef);

            if (sourceType.isArray())
            {
                valueTypeRef = sourceType.payloadArrayElemTypeRef();
                indexTypeRef = sourceType.payloadArrayIndexTypeRef();
                if (indexTypeRef.isInvalid())
                    indexTypeRef = sema.typeMgr().typeU64();
            }
            else if (sourceType.isSlice())
            {
                valueTypeRef = sourceType.payloadTypeRef();
                indexTypeRef = sema.typeMgr().typeU64();
            }
            else if (sourceType.isAnyString())
            {
                valueTypeRef = sema.typeMgr().typeU8();
                indexTypeRef = sema.typeMgr().typeU64();
            }
            else if (sourceType.isVariadic())
            {
                valueTypeRef = sema.typeMgr().typeAny();
                indexTypeRef = sema.typeMgr().typeU64();
            }
            else if (sourceType.isTypedVariadic())
            {
                valueTypeRef = sourceType.payloadTypeRef();
                indexTypeRef = sema.typeMgr().typeU64();
            }
            else
                return SemaError::raiseTypeNotIndexable(sema, exprView.nodeRef(), exprView.typeRef());

            sourceIsConst = exprView.type()->isConst() || sourceType.isConst() || sourceType.isAnyString();

            // Arrays store elements in the binding, so immutable bindings imply const
            // element addresses. Slices and variadics only freeze their handles; their
            // referenced elements may remain mutable.
            if (!sourceIsConst && sourceType.isArray())
                sourceIsConst = SemaCheck::isConstAssignmentTarget(sema, exprView.nodeRef(), exprView) || SemaCheck::isImmutableBinding(sema, exprView.nodeRef());
        }

        if (node.hasFlag(AstForeachStmtFlagsE::ByAddress))
        {
            // '&name' binds the element's address (const when the source is).
            TypeInfoFlags typeFlags = TypeInfoFlagsE::Zero;
            if (sourceIsConst || sourceIsEnum)
                typeFlags.add(TypeInfoFlagsE::Const);

            valueTypeRef = sema.typeMgr().addType(TypeInfo::makeValuePointer(valueTypeRef, typeFlags));
        }
        else if (valueTypeRef.isValid())
        {
            // A struct element never binds by copy: the by-value form aliases the
            // element through its const address (mutation goes through '&name').
            TypeRef rawValueTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), valueTypeRef);
            if (!rawValueTypeRef.isValid())
                rawValueTypeRef = valueTypeRef;

            if (sema.typeMgr().get(rawValueTypeRef).isStruct())
            {
                valueTypeRef         = sema.typeMgr().addType(TypeInfo::makeValuePointer(valueTypeRef, TypeInfoFlagsE::Const));
                outBindsValueAddress = true;
            }
        }

        return Result::Continue;
    }
}

Result AstForCStyleStmt::semaPreNode(Sema& sema)
{
    sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local);
    return Result::Continue;
}

Result AstForCStyleStmt::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodePostStmtRef || (childRef == nodeBodyRef && nodePostStmtRef.isInvalid()))
        pushLoopFrame(sema, sema.curNodeRef());

    if (childRef == nodeBodyRef)
        sema.pushEscapeBranch();

    return Result::Continue;
}

Result AstForCStyleStmt::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    return finishConditionalLoopChild(sema, *this, childRef);
}

Result AstForStmt::semaPreNode(Sema& sema) const
{
    return SemaCheck::modifiers(sema, *this, modifierFlags, AstModifierFlagsE::Zero);
}

Result AstForeachStmt::semaPreNode(Sema& sema) const
{
    return SemaCheck::modifiers(sema, *this, modifierFlags, AstModifierFlagsE::Zero);
}

Result AstForeachStmt::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    const auto* payload = sema.semaPayload<LoopSemaPayload>(sema.curNodeRef());
    if (payload &&
        payload->usesCustomVisit &&
        (childRef == nodeWhereRef || childRef == nodeBodyRef))
        return Result::SkipChildren;

    if (childRef == nodeWhereRef || (childRef == nodeBodyRef && nodeWhereRef.isInvalid()))
    {
        SWC_RESULT(validateForeachAliasCount(sema, *this));

        const SemaNodeView exprView          = sema.viewTypeConstant(nodeExprRef);
        TypeRef            valueTypeRef      = TypeRef::invalid();
        TypeRef            indexTypeRef      = TypeRef::invalid();
        bool               bindsValueAddress = false;

        auto& pl = sema.ensureSemaPayload<LoopSemaPayload>(sema.curNodeRef());
        SWC_RESULT(foreachElementTypes(sema, *this, exprView, valueTypeRef, indexTypeRef, bindsValueAddress));

        pl.indexTypeRef = indexTypeRef;
        if (bindsValueAddress)
            sema.node(sema.curNodeRef()).cast<AstForeachStmt>().addFlag(AstForeachStmtFlagsE::BindsValueAddress);

        // Track the iterated storage so a structural mutation of it inside the body is
        // flagged (iterator invalidation). Null for ranges/temporaries with no storage root.
        const SymbolVariable* iterationRoot = SemaEscape::iterationSourceRoot(sema, nodeExprRef);
        pushLoopFrame(sema, sema.curNodeRef(), iterationRoot, nodeExprRef, nodeBodyRef);
        sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local);

        SmallVector<Symbol*> symbols;
        symbols.reserve(4);
        SWC_RESULT(appendForeachAliasSymbols(sema, symbols, pl, *this, valueTypeRef, indexTypeRef));

        // A '&it' value alias points into the iterated storage; a struct by-value
        // binding is a const-reference alias into the same storage.
        if (!hasFlag(AstForeachStmtFlagsE::IndexOnly) && !symbols.empty() && symbols.front()->isVariable())
        {
            auto& valueVar = symbols.front()->cast<SymbolVariable>();
            if (hasFlag(AstForeachStmtFlagsE::ByAddress) || bindsValueAddress || sema.typeMgr().get(valueVar.typeRef()).isReference())
            {
                // Keep the address alias immutable: assigning its slot would retarget
                // it instead of modifying an element. Use [] for element writes.
                valueVar.addExtraFlag(SymbolVariableFlagsE::Let);
                SemaEscape::bindForeachAddressAlias(sema, valueVar, nodeExprRef);
            }
            else
                SWC_RESULT(SemaSpecOp::addLifecycleCallDependencies(sema, valueVar.typeRef(), SpecOpKind::OpPostCopy));
        }

        const size_t stateIndex = symbols.size();
        auto&        stateSym   = getOrCreateLoopLocalSymbol(pl, stateIndex, [&]() -> SymbolVariable& { return registerLoopTemporary(sema, *this, "foreach_state"); });
        SWC_RESULT(ensureLoopLocalStorage(sema, stateSym, foreachInternalArrayType(sema, sema.typeMgr().typeU64(), 3)));
        symbols.push_back(&stateSym);

        auto& sourceSpillSym = getOrCreateLoopLocalSymbol(pl, stateIndex + 1, [&]() -> SymbolVariable& { return registerLoopTemporary(sema, *this, "foreach_source_spill"); });
        SWC_RESULT(ensureLoopLocalStorage(sema, sourceSpillSym, foreachInternalArrayType(sema, sema.typeMgr().typeU8(), 8)));
        symbols.push_back(&sourceSpillSym);

        SWC_ASSERT(pl.localSymbols.size() == symbols.size());
        sema.setSymbolList(sema.curNodeRef(), pl.localSymbols.span());
    }

    // The body only sees elements the 'where' guard accepted, so what the guard proves holds there.
    if (childRef == nodeBodyRef && nodeWhereRef.isValid())
    {
        SemaHelpers::NarrowGuards guards;
        SemaHelpers::collectNarrowGuards(sema, nodeWhereRef, guards);
        if (!guards.whenTrue.empty())
        {
            SemaFrame frame = sema.frame();
            SemaHelpers::addNarrowFacts(frame, {guards.whenTrue.data(), guards.whenTrue.size()});
            sema.pushFramePopOnPostChild(std::move(frame), childRef);
        }
    }

    if (childRef == nodeBodyRef)
        sema.pushEscapeBranch();

    return Result::Continue;
}

Result AstForeachStmt::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodeExprRef)
    {
        SWC_RESULT(concretizeForeachAggregateArraySource(sema, nodeExprRef));

        bool canResolveVisit = false;
        SWC_RESULT(SemaSpecOp::canResolveVisit(sema, *this, canResolveVisit));
        if (canResolveVisit)
        {
            sema.ensureSemaPayload<LoopSemaPayload>(sema.curNodeRef()).usesCustomVisit = true;

            // Custom opVisit skips these children and expands the body in postNode.
            // Keep the iteration borrow on a frame that survives through expansion;
            // the normal frame pop also handles errors.
            const SymbolVariable* iterationRoot = SemaEscape::iterationSourceRoot(sema, nodeExprRef);
            if (iterationRoot)
            {
                SemaFrame frame = sema.frame();
                frame.pushIterationBorrow({iterationRoot, nodeExprRef, nodeBodyRef});
                sema.pushFramePopOnPostNode(std::move(frame));
            }

            return Result::Continue;
        }

        const SemaNodeView exprView = sema.viewType(nodeExprRef);
        if (foreachVisitOwnerStruct(sema, exprView))
            return raiseForeachTypeNotVisitable(sema, *this, exprView.typeRef());

        if (!isEnumTypeExpr(sema, exprView))
            SWC_RESULT(SemaCheck::isValue(sema, exprView.nodeRef()));

        SWC_RESULT(validateForeachAliasCount(sema, *this));

        TypeRef valueTypeRef      = TypeRef::invalid();
        TypeRef indexTypeRef      = TypeRef::invalid();
        bool    bindsValueAddress = false;
        SWC_RESULT(foreachElementTypes(sema, *this, exprView, valueTypeRef, indexTypeRef, bindsValueAddress));
    }

    if (childRef == nodeWhereRef)
    {
        SemaNodeView view = sema.viewNodeTypeConstant(nodeWhereRef);
        SWC_RESULT(SemaCheck::castToBool(sema, view));
    }

    // The body runs zero or more times: union its borrow effects with the entry state.
    // Mirror the custom-visit skip from semaPreNodeChild (no branch was pushed there).
    if (childRef == nodeBodyRef)
    {
        const auto* pl = sema.semaPayload<LoopSemaPayload>(sema.curNodeRef());
        if (!pl || !pl->usesCustomVisit)
            sema.popEscapeBranch(true);
    }

    return Result::Continue;
}

Result AstForeachStmt::semaPostNode(Sema& sema) const
{
    const auto* payload = sema.semaPayload<LoopSemaPayload>(sema.curNodeRef());
    if (!payload || !payload->usesCustomVisit)
        return Result::Continue;

    SymbolFunction* visitFn = nullptr;
    bool            handled = false;
    SWC_RESULT(SemaSpecOp::tryResolveVisit(sema, *this, visitFn, handled));
    SWC_ASSERT(handled);
    SWC_ASSERT(visitFn != nullptr);

    sema.ensureSemaPayload<LoopSemaPayload>(sema.curNodeRef()).visitFn = visitFn;

    return Result::Continue;
}

Result AstForStmt::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodeWhereRef || (childRef == nodeBodyRef && nodeWhereRef.isInvalid()))
    {
        TypeRef indexTypeRef = TypeRef::invalid();
        SWC_RESULT(resolveForStmtIndexTypeRef(sema, indexTypeRef, sema.curNodeRef(), *this));

        pushLoopFrame(sema, sema.curNodeRef());
        sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local);

        const TokenRef tokNameRef = forStmtNameRef(sema, *this);
        if (tokNameRef.isValid())
        {
            auto&   symVar   = registerLoopScopeSymbol<SymbolVariable>(sema, *this, tokNameRef);
            TypeRef indexRef = TypeRef::invalid();
            SWC_RESULT(resolveForStmtIndexTypeRef(sema, indexRef, sema.curNodeRef(), *this));
            SWC_RESULT(SemaHelpers::declareGhostAndCompleteStorage(sema, symVar, indexRef));
        }
    }

    if (childRef == nodeBodyRef)
        sema.pushEscapeBranch();

    return Result::Continue;
}

Result AstForStmt::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    // The body runs zero or more times: union its borrow effects with the entry state.
    if (childRef == nodeBodyRef)
    {
        sema.popEscapeBranch(true);
        auto& payload             = sema.ensureSemaPayload<LoopSemaPayload>(sema.curNodeRef());
        payload.indexCanBeWritten = loopIndexCanBeWritten(sema, sema.curNodeRef(), nodeBodyRef);
    }

    if (childRef == nodeExprRef)
    {
        if (sema.node(nodeExprRef).is(AstNodeId::RangeExpr) && sema.viewType(nodeExprRef).type()->isIntUnsized())
            SWC_RESULT(concretizeForRangeBounds(sema, nodeExprRef));

        const SemaNodeView view  = sema.viewNodeType(nodeExprRef);
        const bool         named = forStmtNameRef(sema, *this).isValid();
        if (const SymbolEnum* symEnum = enumTypeExprSymbol(sema, view))
        {
            // A named binding over an enum type iterates the enum values.
            if (named)
                return retypeForAsForeach(sema, childRef);

            SWC_RESULT(sema.waitSemaCompleted(symEnum, view.node()->codeRef()));

            auto& payload = sema.ensureSemaPayload<LoopSemaPayload>(sema.curNodeRef());

            payload.indexTypeRef = sema.typeMgr().typeU64();
            payload.countCstRef  = sema.cstMgr().addInt(sema.ctx(), symEnum->countSymbols(SymbolKind::EnumValue));
        }
        else
        {
            // A named binding over a collection iterates the element values.
            if (named && view.node()->isNot(AstNodeId::RangeExpr))
            {
                const SemaNodeView cstView = sema.viewTypeConstant(nodeExprRef);
                if (!isForCountIntExpr(sema, cstView))
                    return retypeForAsForeach(sema, childRef);
            }

            SWC_RESULT(SemaCheck::isValue(sema, view.nodeRef()));
            if (view.node()->isNot(AstNodeId::RangeExpr))
            {
                SemaHelpers::CountOfResultInfo countResult;
                SWC_RESULT(SemaHelpers::resolveCountOfResult(sema, countResult, nodeExprRef));

                auto& payload = sema.ensureSemaPayload<LoopSemaPayload>(sema.curNodeRef());

                payload.indexTypeRef = countResult.typeRef;
                payload.countCstRef  = countResult.cstRef;
                payload.countFn      = countResult.calledFn;
                if (countResult.calledFn != nullptr)
                {
                    payload.countResolvedArgs.clear();
                    sema.appendResolvedCallArguments(sema.curNodeRef(), payload.countResolvedArgs);

                    // A loop statement is not the count expression itself. Restore it to statement
                    // semantics after borrowing the synthetic call metadata for `opCount`.
                    sema.setType(sema.curNodeRef(), sema.typeMgr().typeVoid());
                    sema.unsetIsValue(sema.curNodeRef());
                    sema.unsetIsLValue(sema.curNodeRef());
                    sema.unsetFoldedTypedConst(sema.curNodeRef());
                }
            }
            else if (!sema.typeMgr().get(SemaHelpers::unwrapAliasRefType(sema.ctx(), view.typeRef())).isInt())
            {
                auto diag = SemaError::report(sema, DiagnosticId::sema_err_invalid_countof_type, view.nodeRef());
                diag.addArgument(Diagnostic::ARG_TYPE, view.typeRef());
                diag.report(sema.ctx());

                return Result::Error;
            }
            else
            {
                const auto& rangeExpr = sema.node(nodeExprRef).cast<AstRangeExpr>();
                auto&       payload   = sema.ensureSemaPayload<LoopSemaPayload>(sema.curNodeRef());

                payload.isRangeLoop   = true;
                payload.indexTypeRef  = view.typeRef();
                payload.inclusive     = rangeExpr.hasFlag(AstRangeExprFlagsE::Inclusive);
                payload.lowerBoundRef = rangeExpr.nodeExprDownRef;
                payload.upperBoundRef = rangeExpr.nodeExprUpRef;
            }
        }

        if (const auto* payload = sema.semaPayload<LoopSemaPayload>(sema.curNodeRef()))
            SWC_RESULT(setupForLoopBoundCheck(sema, *this, *payload));
    }

    if (childRef == nodeWhereRef)
    {
        SemaNodeView view = sema.viewNodeTypeConstant(nodeWhereRef);
        SWC_RESULT(SemaCheck::castToBool(sema, view));
    }

    return Result::Continue;
}

Result AstWhileStmt::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodeBodyRef)
    {
        SemaFrame frame = sema.frame();
        frame.setCurrentBreakContent(sema.curNodeRef(), SemaFrame::BreakContextKind::Loop);

        // The condition re-establishes its narrowing facts at each iteration, but facts
        // coming from outside the loop must not survive a body that reassigns their root.
        SemaHelpers::killNarrowFactsForLoopBody(sema, nodeBodyRef, frame);

        SemaHelpers::NarrowGuards guards;
        SemaHelpers::collectNarrowGuards(sema, nodeExprRef, guards);
        SemaHelpers::addNarrowFacts(frame, {guards.whenTrue.data(), guards.whenTrue.size()});

        sema.pushFramePopOnPostChild(std::move(frame), childRef);
        sema.pushScopePopOnPostChild(SemaScopeFlagsE::Local, childRef);
        sema.pushEscapeBranch();
    }

    return Result::Continue;
}

Result AstInfiniteLoopStmt::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodeBodyRef)
    {
        SemaFrame frame = sema.frame();
        frame.setCurrentBreakContent(sema.curNodeRef(), SemaFrame::BreakContextKind::Loop);
        SemaHelpers::killNarrowFactsForLoopBody(sema, nodeBodyRef, frame);

        sema.pushFramePopOnPostChild(std::move(frame), childRef);
        sema.pushScopePopOnPostChild(SemaScopeFlagsE::Local, childRef);
        sema.pushEscapeBranch();
    }

    return Result::Continue;
}

Result AstInfiniteLoopStmt::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    // A break can leave the body at any point: union its borrow effects with the entry state.
    if (childRef == nodeBodyRef)
        sema.popEscapeBranch(true);

    return Result::Continue;
}

Result AstWhileStmt::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    return finishConditionalLoopChild(sema, *this, childRef);
}

// A parallel range is expressed in non-negative indices, whatever the bounds were written as.
Result AstParallelForStmt::semaPostNode(Sema& sema) const
{
    const TypeRef indexTypeRef = sema.typeMgr().typeU64();

    if (nodeBeginRef.isValid())
    {
        SWC_RESULT(SemaCheck::isValue(sema, nodeBeginRef));
        SemaNodeView beginView = sema.viewNodeTypeConstant(nodeBeginRef);
        SWC_RESULT(Cast::castIfNeeded(sema, beginView, indexTypeRef, CastKind::Implicit));
    }

    SWC_RESULT(SemaCheck::isValue(sema, nodeEndRef));
    SemaNodeView endView = sema.viewNodeTypeConstant(nodeEndRef);
    SWC_RESULT(Cast::castIfNeeded(sema, endView, indexTypeRef, CastKind::Implicit));

    return Result::Continue;
}

namespace
{
    Result reportControlFlowLeavesDefer(Sema& sema)
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_control_flow_leaves_defer, sema.curNodeRef());
        diag.addArgument(Diagnostic::ARG_TOK, Token::toName(sema.token(sema.curNode().codeRef()).id));
        diag.report(sema.ctx());

        return Result::Error;
    }
}

Result AstBreakStmt::semaPreNode(Sema& sema)
{
    if (sema.frame().currentBreakableKind() != SemaFrame::BreakContextKind::None)
    {
        const SemaFrame::BreakContext& breakContext = sema.frame().currentBreakContext();
        if (breakContext.kind == SemaFrame::BreakContextKind::Loop && breakContext.nodeRef.isValid())
        {
            const AstNode& loopNode = sema.node(breakContext.nodeRef);

            const bool partition = (loopNode.is(AstNodeId::ForStmt) && loopNode.cast<AstForStmt>().hasFlag(AstForeachStmtFlagsE::ParallelPartition)) ||
                                   (loopNode.is(AstNodeId::ForeachStmt) && loopNode.cast<AstForeachStmt>().hasFlag(AstForeachStmtFlagsE::ParallelPartition));
            if (partition)
                return SemaError::raise(sema, DiagnosticId::sema_err_break_leaves_parallel_for, sema.curNodeRef());
        }

        return Result::Continue;
    }

    if (sema.frame().deferBody())
        return reportControlFlowLeavesDefer(sema);

    // Inside a 'scope' the reader almost certainly meant to leave that scope, which only
    // 'break to <name>' does. Point at the scope instead of reporting a bare absence.
    if (const AstNodeRef scopeRef = sema.frame().currentScopeStmt(); scopeRef.isValid())
        return reportScopeStatement(sema, DiagnosticId::sema_err_break_targets_scope, scopeRef);

    return SemaError::raise(sema, DiagnosticId::sema_err_break_outside_breakable, sema.curNodeRef());
}

Result AstUnreachableStmt::semaPreNode(Sema& sema)
{
    return SemaHelpers::setupRuntimeSafetyPanic(sema, sema.curNodeRef(), Runtime::SafetyWhat::Unreachable, sema.curNode().codeRef());
}

Result AstContinueStmt::semaPreNode(Sema& sema)
{
    const SemaFrame::BreakContextKind continueKind = sema.frame().currentContinuableKind();
    if (continueKind == SemaFrame::BreakContextKind::Loop)
        return Result::Continue;

    SWC_ASSERT(continueKind == SemaFrame::BreakContextKind::None);
    if (sema.frame().currentBreakableKind() != SemaFrame::BreakContextKind::None)
        return SemaError::raise(sema, DiagnosticId::sema_err_continue_not_in_loop, sema.curNodeRef());
    if (sema.frame().deferBody())
        return reportControlFlowLeavesDefer(sema);

    // A 'scope' is not a loop, so there is nothing to restart. Say which construct was
    // mistaken for one rather than reporting that no loop encloses the statement.
    if (const AstNodeRef scopeRef = sema.frame().currentScopeStmt(); scopeRef.isValid())
        return reportScopeStatement(sema, DiagnosticId::sema_err_continue_in_scope, scopeRef);

    return SemaError::raise(sema, DiagnosticId::sema_err_continue_outside_breakable, sema.curNodeRef());
}

SWC_END_NAMESPACE();

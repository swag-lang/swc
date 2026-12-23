#include "pch.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/RuntimeName.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Ast/Sema.Index.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/NodePayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Helpers/SemaAstLookup.h"
#include "Compiler/Sema/Helpers/SemaCallArgument.h"
#include "Compiler/Sema/Helpers/SemaClone.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaReexpandExpr.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Module.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/SymbolOwnerFunction.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/OptimizerRemarks.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    void recordInliningRemark(OptimizerRemarks& report, Sema& sema, const AstNodeRef callRef, const SymbolFunction& callee, const OptimizerRemarks::Kind kind, const std::string_view reason)
    {
        constexpr std::string_view pass   = "inlining";
        const SymbolFunction*      caller = sema.currentFunction();
        if (!caller)
            return;

        const Utf8 callerName = caller->getFullScopedName(sema.ctx());
        if (callerName.empty() || !report.selects(callerName.view(), pass))
            return;

        const bool  applied    = kind == OptimizerRemarks::Kind::Applied;
        const Utf8  calleeName = callee.getFullScopedName(sema.ctx());
        std::string detail     = std::format("{} '{}' {}", applied ? "inlined" : "call to", calleeName, reason);
        if (applied)
        {
            if (const SourceFile* source = sema.compiler().sourceViewFile(callee))
                detail += std::format(" from '{}'", source->formattedFileName());
        }
        report.record(sema.ctx(), sema.node(callRef).codeRef(), callerName.view(), {.pass = pass, .kind = kind, .detail = detail});
    }

    bool isInlineRecursion(Sema& sema, const SymbolFunction& fn)
    {
        // A body that makes no call of its own cannot recurse, whatever stands above it. The test
        // below asks a different question - whether the function already appears anywhere in the
        // chain of expansions in progress - and those two are not the same. Writing `f(g(a), b)`
        // puts f on that chain while g is analyzed, so g's own calls to f read as recursion and
        // stayed calls. A packed operation is one machine instruction wearing a name, and every
        // kernel that wraps its work in helpers has exactly that shape, which is how calls to one
        // appeared in the middle of a filter that had asked for none.
        const AstNode* declNode = fn.decl();
        if (declNode)
        {
            const auto* decl = declNode->safeCast<AstFunctionDecl>();
            if (decl && !decl->hasFlag(AstFunctionFlagsE::AutoInlineHasCalls))
                return false;
        }

        const SemaInlinePayload* frameInlinePayload     = sema.frame().currentInlinePayload();
        const SemaInlinePayload* effectiveInlinePayload = SemaHelpers::effectiveInlinePayload(sema);

        // Inline recursion can be direct through the current sema frame or indirect
        // through a payload chain created by previous expansions. Check both before
        // cloning so recursion is rejected without allocating another body.
        if (effectiveInlinePayload == frameInlinePayload && sema.currentFunction() == &fn)
            return true;

        const SemaInlinePayload* inlinePayload = effectiveInlinePayload;
        while (inlinePayload)
        {
            if (inlinePayload->sourceFunction == &fn)
                return true;
            inlinePayload = inlinePayload->parentInlinePayload;
        }

        return false;
    }

    bool isBindingAssigned(const SemaClone::ParamBinding& binding)
    {
        return binding.exprRef.isValid() || binding.cstRef.isValid();
    }

    // A `character`/`bool` literal argument is a coercible constant just like an integer literal: a
    // real call coerces it to the parameter type (e.g. `'A'` -> `u8`). The shared
    // canUseContextualBinding does not list them (to stay conservative at its other, non-inline call
    // sites), so an inline binding recognizes them here. Without this, the materialized body sees the
    // raw `character`/`bool` type and, e.g., rejects `arr[vkey]` as a non-integer index.
    // A suffixed literal such as '5_s' converts through the parameter type's 'opSetLiteral',
    // so the inlined body must read it with that type, as the call would.
    bool isInlineCoercibleLiteralArg(const AstNode& node)
    {
        return node.is(AstNodeId::CharacterLiteral) || node.is(AstNodeId::BoolLiteral) || node.is(AstNodeId::SuffixLiteral);
    }

    bool isInlineContextualLambdaArg(Sema& sema, AstNodeRef exprRef)
    {
        for (uint32_t depth = 0; depth < 8 && exprRef.isValid(); ++depth)
        {
            const AstNode& node = sema.node(exprRef);
            if (node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
                return true;
            if (const auto* castNode = node.safeCast<AstCastExpr>())
                exprRef = castNode->nodeExprRef;
            else if (const auto* parenNode = node.safeCast<AstParenExpr>())
                exprRef = parenNode->nodeExprRef;
            else
                return false;
        }

        return false;
    }

    TypeRef inlineContextualBindingTypeRef(Sema& sema, const SymbolVariable& param, AstNodeRef exprRef)
    {
        const TypeRef paramTypeRef = param.typeRef();
        if (paramTypeRef.isInvalid() || exprRef.isInvalid())
            return TypeRef::invalid();

        // Inline substitution should mirror the real call conversion closely enough that
        // literals and transparent expressions keep the parameter type inside the cloned
        // body, but avoid contextualizing references/code blocks where storage identity
        // matters more than expression type.
        const TypeInfo& paramType = param.type(sema.ctx());
        if (paramType.isCodeBlock() || paramType.isAnyVariadic() || paramType.isReference())
            return TypeRef::invalid();
        // A call can convert a single-value pointer to a block pointer. The inline
        // body must see the declared parameter type, including for indexed uses.
        if (paramType.isBlockPointer())
            return paramTypeRef;
        const AstNode& exprNode   = sema.node(exprRef);
        const bool     isCastExpr = exprNode.is(AstNodeId::CastExpr);
        if (!isCastExpr && !isInlineCoercibleLiteralArg(exprNode) && !isInlineContextualLambdaArg(sema, exprRef) && !SemaHelpers::canUseContextualBinding(sema, exprRef))
            return TypeRef::invalid();

        return paramTypeRef;
    }

    void assignInlineBindingExpr(Sema& sema, SemaClone::ParamBinding& binding, const SymbolVariable& param, AstNodeRef exprRef)
    {
        binding.idRef       = param.idRef();
        binding.sourceParam = &param;

        const TypeRef paramTypeRef = param.typeRef();
        if (paramTypeRef.isValid() && exprRef.isValid())
        {
            const TypeInfo&    paramType = param.type(sema.ctx());
            const SemaNodeView exprView(sema, exprRef, SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            if (paramType.isAnyTypeInfo(sema.ctx()))
            {
                if (exprView.cstRef().isValid() && exprView.type() && exprView.type()->isAnyTypeInfo(sema.ctx()))
                {
                    binding.typeRef = paramTypeRef;
                    binding.cstRef  = exprView.cstRef();
                    return;
                }
            }
        }

        binding.exprRef = exprRef;
        binding.typeRef = inlineContextualBindingTypeRef(sema, param, exprRef);
    }

    const SymbolFunction* localFunctionBoundaryForOuterVariable(const SymbolFunction& currentFn, const SymbolVariable& symVar)
    {
        if (symVar.hasGlobalStorage())
            return nullptr;

        // Inlining a local function body must not smuggle captures from an outer lexical
        // function that the original local function could not legally access.
        if (!symVar.isFrameVariable())
            return nullptr;

        const SymbolFunction* fn = &currentFn;
        while (fn)
        {
            if (fn->ownsVariable(symVar))
                return nullptr;

            const AstNode* decl = fn->decl();
            if (decl && decl->is(AstNodeId::FunctionDecl))
                return fn;

            fn = fn->parentLexicalFunction();
        }

        return nullptr;
    }

    const SymbolFunction* inlineBindingValidationFunction(Sema& sema, AstNodeRef nodeRef, const SymbolFunction& currentFn)
    {
        const AstNode& node = sema.node(nodeRef);
        if (node.isNot(AstNodeId::FunctionExpr) && node.isNot(AstNodeId::ClosureExpr) && node.isNot(AstNodeId::FunctionDecl))
            return &currentFn;

        const Symbol* sym = sema.viewStored(nodeRef, SemaNodeViewPartE::Symbol).sym();
        if (!sym || !sym->isFunction())
            return &currentFn;

        return &sym->cast<SymbolFunction>();
    }

    struct InlineBindingVisitedNodes
    {
        SmallVector<AstNodeRef>   small;
        std::optional<FlatKeySet> large;

        static_assert(sizeof(std::optional<FlatKeySet>) <= sizeof(std::optional<std::unordered_set<AstNodeRef>>));

        bool insert(AstNodeRef nodeRef)
        {
            if (large)
                return large->insert(nodeRef.get());
            if (std::ranges::find(small, nodeRef) != small.end())
                return false;
            if (small.size() < small.capacity())
            {
                small.push_back(nodeRef);
                return true;
            }

            // The vector has only used its inline storage. At the first overflow,
            // switch to a flat membership table instead of growing a quadratic scan or
            // allocating one hash node per visited AST node. Traversal order stays in pending.
            large.emplace();
            large->reserve(small.size() * 2);
            for (const AstNodeRef seen : small)
                large->insert(seen.get());
            return large->insert(nodeRef.get());
        }
    };

    Result validateInlineBindingOuterScopeVariables(Sema& sema, const SymbolFunction& currentFn, AstNodeRef exprRef, InlineBindingVisitedNodes& visited)
    {
        if (exprRef.isInvalid())
            return Result::Continue;

        // Validate the expression tree after substitutions too. A binding expression can
        // be syntactically local but resolve to a cloned node that captures a forbidden
        // outer variable.
        SmallVector<AstNodeRef> pending;
        pending.push_back(exprRef);
        while (!pending.empty())
        {
            const AstNodeRef nodeRef = pending.back();
            pending.pop_back();
            if (nodeRef.isInvalid())
                continue;
            if (!visited.insert(nodeRef))
                continue;

            const AstNode& node = sema.node(nodeRef);
            if (node.is(AstNodeId::Identifier))
            {
                const auto*   identifier = node.safeCast<AstIdentifier>();
                const Symbol* sym        = identifier && identifier->hasFlag(AstIdentifierFlagsE::InClosureCapture) ? nullptr : sema.viewStored(nodeRef, SemaNodeViewPartE::Symbol).sym();
                if (sym && sym->isVariable())
                {
                    const auto&           symVar        = sym->cast<SymbolVariable>();
                    const SymbolFunction* localBoundary = localFunctionBoundaryForOuterVariable(currentFn, symVar);
                    if (localBoundary)
                    {
                        const std::string_view symName = node.codeRef().isValid() ? sema.tokenString(node.codeRef()) : symVar.name(sema.ctx());
                        auto                   diag    = SemaError::report(sema, DiagnosticId::sema_err_local_function_outer_scope_variable, nodeRef);
                        diag.addArgument(Diagnostic::ARG_SYM, symName);

                        if (localBoundary->decl())
                        {
                            diag.addNote(DiagnosticId::sema_note_function_declared_here);
                            diag.last().addArgument(Diagnostic::ARG_SYM, localBoundary->name(sema.ctx()));
                            diag.last().addSpan(localBoundary->codeRange(sema.ctx()));
                        }

                        if (symVar.decl())
                        {
                            diag.addNote(DiagnosticId::sema_note_capture_source_declared_here);
                            diag.last().addArgument(Diagnostic::ARG_SYM, symName);
                            diag.last().addSpan(symVar.codeRange(sema.ctx()));
                        }

                        diag.report(sema.ctx());
                        return Result::Error;
                    }
                }
            }

            const AstNodeRef resolvedRef = sema.resolvedNodeRef(nodeRef);
            if (resolvedRef.isValid() && resolvedRef != nodeRef)
                pending.push_back(resolvedRef);

            const SymbolFunction* childCurrentFn = inlineBindingValidationFunction(sema, nodeRef, currentFn);
            if (childCurrentFn != &currentFn)
            {
                SmallVector<AstNodeRef> children;
                node.collectChildrenFromAst(children, sema.ast());
                for (const AstNodeRef childRef : children)
                    SWC_RESULT(validateInlineBindingOuterScopeVariables(sema, *childCurrentFn, childRef, visited));
                continue;
            }

            SmallVector<AstNodeRef> children;
            node.collectChildrenFromAst(children, sema.ast());
            for (const AstNodeRef childRef : children)
                pending.push_back(childRef);
        }

        return Result::Continue;
    }

    Result validateInlineBindingOuterScopeVariables(Sema& sema, AstNodeRef exprRef)
    {
        const SymbolFunction* currentFn = sema.currentFunction();
        if (!currentFn)
            return Result::Continue;

        InlineBindingVisitedNodes visited;
        return validateInlineBindingOuterScopeVariables(sema, *currentFn, exprRef, visited);
    }

    bool shouldValidateInlineBindingOuterScope(Sema& sema, const SemaClone::ParamBinding& binding, bool callerScopeInline)
    {
        if (!callerScopeInline)
            return true;

        if (binding.sourceParam && binding.sourceParam->type(sema.ctx()).isCodeBlock())
            return false;

        if (binding.exprRef.isInvalid())
            return true;

        const AstNode& exprNode = sema.node(binding.exprRef);
        return !exprNode.is(AstNodeId::CompilerCodeExpr) &&
               !exprNode.is(AstNodeId::CompilerCodeBlock);
    }

    struct InlineVariadicBinding
    {
        const SymbolVariable*   param           = nullptr;
        bool                    untypedVariadic = false;
        bool                    allArgsConstant = false;
        SmallVector<AstNodeRef> argRefs;
    };

    struct InlineArgumentMapContext
    {
        AstNodeRef                            callRef      = AstNodeRef::invalid();
        const SymbolFunction*                 fn           = nullptr;
        const Ast*                            sourceAst    = nullptr;
        std::span<AstNodeRef>                 args         = {};
        std::span<AstNodeRef>                 sourceArgs   = {};
        AstNodeRef                            ufcsArg      = AstNodeRef::invalid();
        std::span<const ResolvedCallArgument> resolvedArgs = {};
    };

    AstNodeRef cloneSourceArgumentToCallerAst(Sema& sema, AstNodeRef argRef, const Ast* sourceAst)
    {
        if (argRef.isInvalid() || !sourceAst || sourceAst == &sema.ast())
            return argRef;

        const SemaClone::CloneContext cloneContext{std::span<const SemaClone::ParamBinding>{}, std::span<const SemaClone::NodeReplacement>{}, false, sourceAst};
        return SemaClone::cloneAst(sema, argRef, cloneContext);
    }

    SymbolVariable* receiverBinding(Sema& sema, const SymbolFunction& fn)
    {
        const IdentifierRef meId = sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
        for (SymbolVariable* param : fn.parameters())
        {
            if (param && param->idRef() == meId)
                return param;
        }

        return nullptr;
    }

    SymbolVariable* materializedReceiverBinding(Sema& sema, const SymbolVariable& receiver, std::span<const SemaClone::ParamBinding> bindings)
    {
        for (const SemaClone::ParamBinding& binding : bindings)
        {
            if (binding.idRef != receiver.idRef() || !binding.exprRef.isValid())
                continue;

            // A castless receiver expression can carry an instance field as its stored
            // symbol; a binding var must be nameable standalone, so keep the raw
            // receiver parameter in that case.
            Symbol* sym = sema.viewSymbol(binding.exprRef).sym();
            if (sym && sym->isVariable() && SemaHelpers::bindingSymbolResolvesStandalone(sema, sym->cast<SymbolVariable>()))
                return &sym->cast<SymbolVariable>();
        }

        return nullptr;
    }

    void appendGenericBindingsFromKeys(Sema& sema, std::span<const SemaGeneric::GenericParamDesc> params, std::span<const GenericInstanceKey> args, SmallVector<SemaClone::ParamBinding>& outBindings)
    {
        if (params.size() != args.size())
            return;

        for (size_t i = 0; i < args.size(); ++i)
        {
            SemaGeneric::GenericResolvedArg resolvedArg;
            resolvedArg.present = args[i].typeRef.isValid() || args[i].cstRef.isValid();
            resolvedArg.typeRef = args[i].typeRef;
            resolvedArg.cstRef  = args[i].cstRef;
            if (resolvedArg.cstRef.isValid() && !resolvedArg.typeRef.isValid())
                resolvedArg.typeRef = sema.cstMgr().get(resolvedArg.cstRef).typeRef();
            SemaGeneric::appendResolvedGenericBinding(params[i], resolvedArg, outBindings);
        }
    }

    using GenericArgsLoader = bool (*)(Sema&, const SymbolFunction&, SmallVector<SemaGeneric::GenericParamDesc>&, SmallVector<GenericInstanceKey>&);

    void appendLoadedGenericBindings(Sema& sema, const SymbolFunction& fn, SmallVector<SemaClone::ParamBinding>& outBindings, GenericArgsLoader loadGenericArgs)
    {
        SmallVector<SemaGeneric::GenericParamDesc> params;
        SmallVector<GenericInstanceKey>            args;
        if (!loadGenericArgs(sema, fn, params, args))
            return;

        appendGenericBindingsFromKeys(sema, params.span(), args.span(), outBindings);
    }

    void appendGenericInstanceBindings(Sema& sema, const SymbolFunction& fn, SmallVector<SemaClone::ParamBinding>& outBindings)
    {
        appendLoadedGenericBindings(sema, fn, outBindings, SemaGeneric::Internal::loadFunctionInstanceGenericArgs);
        appendLoadedGenericBindings(sema, fn, outBindings, SemaGeneric::Internal::loadOwnerStructGenericArgs);
    }

    // A null target is the function itself, outside every expansion.
    bool directInlineContextOverrideTarget(const Sema& sema, const SemaInlinePayload*& outTarget, AstNodeRef nodeRef)
    {
        const auto* overridePayload = sema.inlineContextOverride<SemaInlineContextOverride>(nodeRef);
        if (!overridePayload)
            return false;

        outTarget = overridePayload->targetInlinePayload;
        return true;
    }

    AstNodeRef compilerCodeInnerRef(const AstNode& node)
    {
        if (node.is(AstNodeId::CompilerCodeExpr))
            return node.cast<AstCompilerCodeExpr>().nodeExprRef;
        if (node.is(AstNodeId::CompilerCodeBlock))
            return node.cast<AstCompilerCodeBlock>().nodeBodyRef;
        return AstNodeRef::invalid();
    }

    const SemaClone::ParamBinding* findInlineBinding(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return nullptr;

        const auto* identifier = sema.node(nodeRef).safeCast<AstIdentifier>();
        if (!identifier)
            return nullptr;

        const IdentifierRef      idRef         = sema.idMgr().addIdentifier(sema.ctx(), identifier->codeRef());
        const SemaInlinePayload* inlinePayload = sema.frame().currentInlinePayload();
        if (!inlinePayload)
            inlinePayload = SemaHelpers::effectiveInlinePayload(sema);
        return SemaInline::findArgumentBinding(inlinePayload, idRef);
    }

    bool codeArgumentInlineContextTarget(Sema& sema, const SemaInlinePayload*& outTarget, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return false;

        if (directInlineContextOverrideTarget(sema, outTarget, argRef))
            return true;

        if (const auto* binding = findInlineBinding(sema, argRef); binding && binding->exprRef.isValid() && binding->exprRef != argRef)
        {
            if (codeArgumentInlineContextTarget(sema, outTarget, binding->exprRef))
                return true;
        }

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(argRef);
        if (resolvedRef.isValid() && resolvedRef != argRef && codeArgumentInlineContextTarget(sema, outTarget, resolvedRef))
            return true;

        const AstNodeRef innerRef = compilerCodeInnerRef(sema.node(argRef));
        if (innerRef.isValid() && innerRef != argRef)
            return codeArgumentInlineContextTarget(sema, outTarget, innerRef);

        return false;
    }

    AstNodeRef setCodeArgumentContext(Sema& sema, AstNodeRef wrappedRef, AstNodeRef argRef)
    {
        const SemaInlinePayload* targetInlinePayload = nullptr;
        if (!codeArgumentInlineContextTarget(sema, targetInlinePayload, argRef))
            targetInlinePayload = sema.frame().currentInlinePayload();

        auto* inlineOverridePayload                = sema.compiler().allocate<SemaInlineContextOverride>();
        inlineOverridePayload->targetInlinePayload = targetInlinePayload;
        sema.setInlineContextOverride(wrappedRef, inlineOverridePayload);
        return wrappedRef;
    }

    AstNodeRef wrapCodeArgument(Sema& sema, const SymbolVariable& param, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return AstNodeRef::invalid();

        const TypeRef  payloadTypeRef = param.type(sema.ctx()).payloadTypeRef();
        const AstNode& argNode        = sema.node(argRef);
        if (argNode.is(AstNodeId::CompilerCodeBlock))
        {
            auto [wrappedRef, wrappedPtr] = sema.ast().makeNode<AstNodeId::CompilerCodeBlock>(argNode.tokRef());
            wrappedPtr->setCodeRef(argNode.codeRef());
            wrappedPtr->nodeBodyRef    = argNode.cast<AstCompilerCodeBlock>().nodeBodyRef;
            wrappedPtr->payloadTypeRef = payloadTypeRef;
            return setCodeArgumentContext(sema, wrappedRef, argRef);
        }

        if (argNode.is(AstNodeId::CompilerCodeExpr))
        {
            auto [wrappedRef, wrappedPtr] = sema.ast().makeNode<AstNodeId::CompilerCodeExpr>(argNode.tokRef());
            wrappedPtr->setCodeRef(argNode.codeRef());
            wrappedPtr->nodeExprRef    = argNode.cast<AstCompilerCodeExpr>().nodeExprRef;
            wrappedPtr->payloadTypeRef = payloadTypeRef;
            return setCodeArgumentContext(sema, wrappedRef, argRef);
        }

        if (argNode.is(AstNodeId::EmbeddedBlock))
        {
            auto [wrappedRef, wrappedPtr] = sema.ast().makeNode<AstNodeId::CompilerCodeBlock>(argNode.tokRef());
            wrappedPtr->setCodeRef(argNode.codeRef());
            wrappedPtr->nodeBodyRef    = argRef;
            wrappedPtr->payloadTypeRef = payloadTypeRef;
            return setCodeArgumentContext(sema, wrappedRef, argRef);
        }

        auto [wrappedRef, wrappedPtr] = sema.ast().makeNode<AstNodeId::CompilerCodeExpr>(argNode.tokRef());
        wrappedPtr->setCodeRef(argNode.codeRef());
        wrappedPtr->nodeExprRef    = argRef;
        wrappedPtr->payloadTypeRef = payloadTypeRef;
        return setCodeArgumentContext(sema, wrappedRef, argRef);
    }

    AstNodeRef bindingValueArgumentRef(Sema& sema, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNode& argNode = sema.node(argRef);
        if (argNode.is(AstNodeId::CastExpr))
            return argRef;

        if (const auto* inlinePayload = SemaInline::expansionPayload(sema, argRef))
        {
            if (inlinePayload->callRef.isValid())
                return inlinePayload->callRef;
        }

        const AstNodeRef resolvedRef = sema.resolvedNodeRef(argRef);
        if (resolvedRef.isInvalid())
            return argRef;

        // Preserve call syntax for already-inlined value arguments. Cloning the substituted
        // inline block into a new inline context would orphan its `return` statements from the
        // payload that gives that block expression semantics, so let the cloned call re-inline.
        if (resolvedRef != argRef &&
            SemaInline::expansionPayload(sema, resolvedRef) &&
            SemaReexpandExpr::isReexpandableExpr(sema.node(argRef)))
            return argRef;

        return resolvedRef;
    }

    // A cast around an expanded call reads the call again, so that its clone expands on its own.
    // The implicit casts met on the way are left out: the clone is converted to the parameter type.
    // A cast written in the source changes the value, by its type or by a modifier such as '#bit',
    // and stays around the call.
    AstNodeRef castInlinedValueSourceRef(Sema& sema, AstNodeRef castRef, uint32_t depth = 0)
    {
        constexpr uint32_t MAX_NESTED_CASTS = 8;

        const AstCastExpr& castNode = sema.node(castRef).cast<AstCastExpr>();
        const AstNodeRef   exprRef  = castNode.nodeExprRef;
        if (exprRef.isInvalid() || depth == MAX_NESTED_CASTS)
            return AstNodeRef::invalid();

        AstNodeRef sourceRef = AstNodeRef::invalid();
        if (const auto* inlinePayload = SemaInline::expansionPayload(sema, exprRef))
        {
            sourceRef = inlinePayload->callRef;
        }
        else if (SemaReexpandExpr::isReexpandableExpr(sema.node(exprRef)))
        {
            const AstNodeRef resolvedRef = sema.resolvedNodeRef(exprRef);
            if (resolvedRef.isValid() && resolvedRef != exprRef && SemaInline::expansionPayload(sema, resolvedRef))
                sourceRef = exprRef;
        }
        else if (sema.node(exprRef).is(AstNodeId::CastExpr))
        {
            sourceRef = castInlinedValueSourceRef(sema, exprRef, depth + 1);
        }

        if (sourceRef.isInvalid() || castNode.nodeTypeRef.isInvalid())
            return sourceRef;
        if (sourceRef == exprRef)
            return castRef;

        auto [sourceCastRef, sourceCastPtr] = sema.ast().makeNode<AstNodeId::CastExpr>(castNode.tokRef());
        sourceCastPtr->setCodeRef(castNode.codeRef());
        sourceCastPtr->flags()       = castNode.flags();
        sourceCastPtr->modifierFlags = castNode.modifierFlags;
        sourceCastPtr->nodeTypeRef   = castNode.nodeTypeRef;
        sourceCastPtr->nodeExprRef   = sourceRef;
        sema.setType(sourceCastRef, sema.viewType(castRef).typeRef());
        sema.setIsValue(*sourceCastPtr);
        return sourceCastRef;
    }

    AstNodeRef referenceBindingArgumentRef(Sema& sema, AstNodeRef argRef)
    {
        const AstNodeRef sourceRef = SemaHelpers::resolveTransparentExprSourceRef(sema, argRef);
        if (sourceRef.isValid())
        {
            const AstNode& sourceNode = sema.node(sourceRef);
            if (sourceNode.is(AstNodeId::UnaryExpr) && sourceNode.codeRef().isValid())
            {
                const auto&   unary = sourceNode.cast<AstUnaryExpr>();
                const TokenId op    = sema.token(sourceNode.codeRef()).id;
                if (op == TokenId::KwdRef)
                    return unary.nodeExprRef;

                if ((op == TokenId::ModifierMove || op == TokenId::ModifierFwd) && unary.nodeExprRef.isValid())
                {
                    const AstNodeRef moveSourceRef = SemaHelpers::resolveTransparentExprSourceRef(sema, unary.nodeExprRef);
                    return moveSourceRef.isValid() ? moveSourceRef : unary.nodeExprRef;
                }
            }
        }

        const AstNodeRef valueRef = bindingValueArgumentRef(sema, argRef);
        if (valueRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNode& node = sema.node(valueRef);
        if (!node.is(AstNodeId::UnaryExpr) || !node.codeRef().isValid())
            return valueRef;

        const auto&   unary = node.cast<AstUnaryExpr>();
        const TokenId op    = sema.token(node.codeRef()).id;
        if (op == TokenId::KwdRef)
            return unary.nodeExprRef;

        if ((op != TokenId::ModifierMove && op != TokenId::ModifierFwd) || unary.nodeExprRef.isInvalid())
            return valueRef;

        return unary.nodeExprRef;
    }

    AstNodeRef moveReferenceBindingArgumentRef(Sema& sema, AstNodeRef argRef)
    {
        const AstNodeRef sourceRef = SemaHelpers::resolveTransparentExprSourceRef(sema, argRef);
        if (sourceRef.isValid())
        {
            const AstNode& sourceNode = sema.node(sourceRef);
            if (sourceNode.is(AstNodeId::UnaryExpr) && sourceNode.codeRef().isValid())
            {
                const TokenId op = sema.token(sourceNode.codeRef()).id;
                if (op == TokenId::ModifierMove || op == TokenId::ModifierFwd)
                    return sourceRef;
            }
        }

        return bindingValueArgumentRef(sema, argRef);
    }

    AstNodeRef sourceArgRefAt(const InlineArgumentMapContext& context, size_t index, AstNodeRef fallbackArgRef)
    {
        if (context.sourceArgs.size() == context.args.size() && index < context.sourceArgs.size())
            return context.sourceArgs[index];
        return fallbackArgRef;
    }

    AstNodeRef bindingArgumentRef(Sema& sema, const SymbolVariable& param, AstNodeRef argRef, AstNodeRef sourceArgRef = AstNodeRef::invalid())
    {
        if (argRef.isInvalid())
            return AstNodeRef::invalid();

        const TypeInfo& paramType = param.type(sema.ctx());
        if (paramType.isMoveReference())
            return moveReferenceBindingArgumentRef(sema, sourceArgRef.isValid() ? sourceArgRef : argRef);
        if (paramType.isReference())
            return referenceBindingArgumentRef(sema, sourceArgRef.isValid() ? sourceArgRef : argRef);

        if (paramType.isCodeBlock())
        {
            if (sourceArgRef.isValid())
                return wrapCodeArgument(sema, param, sourceArgRef);

            const AstNode& argNode = sema.node(argRef);
            if (argNode.is(AstNodeId::CompilerCodeExpr) || argNode.is(AstNodeId::CompilerCodeBlock))
                return wrapCodeArgument(sema, param, argRef);

            const AstNodeRef resolvedRef = sema.resolvedNodeRef(argRef);
            if (resolvedRef.isValid() && resolvedRef != argRef)
            {
                const AstNode& resolvedNode = sema.node(resolvedRef);
                if (resolvedNode.is(AstNodeId::CompilerCodeExpr) || resolvedNode.is(AstNodeId::CompilerCodeBlock))
                    return wrapCodeArgument(sema, param, resolvedRef);
            }

            return wrapCodeArgument(sema, param, argRef);
        }

        return bindingValueArgumentRef(sema, argRef);
    }

    AstNodeRef bindingResolvedArgumentRef(Sema& sema, const SymbolVariable& param, std::span<const ResolvedCallArgument> resolvedArgs, size_t paramIndex, AstNodeRef fallbackArgRef)
    {
        if (paramIndex < resolvedArgs.size() && resolvedArgs[paramIndex].argRef.isValid())
            return bindingArgumentRef(sema, param, resolvedArgs[paramIndex].argRef);
        return bindingArgumentRef(sema, param, fallbackArgRef);
    }

    AstNodeRef stripUserDefinedLiteralInlineValue(Sema& sema, AstNodeRef argRef)
    {
        UserDefinedLiteralSuffixInfo suffixInfo;
        if (!Cast::resolveUserDefinedLiteralSuffix(sema, argRef, suffixInfo) || !suffixInfo.literalRef.isValid())
            return argRef;

        const SemaClone::CloneContext noBindings{std::span<const SemaClone::ParamBinding>{}};
        const AstNodeRef              literalRef = SemaClone::cloneAst(sema, suffixInfo.literalRef, noBindings);
        if (literalRef.isInvalid())
            return argRef;

        if (suffixInfo.unaryOp != TokenId::SymPlus && suffixInfo.unaryOp != TokenId::SymMinus)
            return literalRef;

        auto [unaryRef, unaryPtr] = sema.ast().makeNode<AstNodeId::UnaryExpr>(sema.node(suffixInfo.exprRef).tokRef());
        unaryPtr->setCodeRef(sema.node(suffixInfo.exprRef).codeRef());
        unaryPtr->nodeExprRef = literalRef;
        return unaryRef;
    }

    bool shouldStripLiteralSuffixInlineValue(const SymbolFunction& fn, size_t paramIndex, size_t numFixed)
    {
        return fn.specOpKind() == SpecOpKind::OpSetLiteral && paramIndex + 1 == numFixed;
    }

    AstNodeRef bindingInlineArgumentRef(Sema& sema, const InlineArgumentMapContext& context, const SymbolVariable& param, size_t paramIndex, size_t numFixed, AstNodeRef argRef, AstNodeRef sourceArgRef = AstNodeRef::invalid())
    {
        AstNodeRef argValueRef = bindingArgumentRef(sema, param, argRef, sourceArgRef);

        const TypeInfo& paramType = param.type(sema.ctx());
        if (!paramType.isCodeBlock() && !paramType.isReference())
        {
            const AstNodeRef resolvedArgRef = bindingResolvedArgumentRef(sema, param, context.resolvedArgs, paramIndex, argRef);
            if (resolvedArgRef.isValid())
            {
                if (sema.node(resolvedArgRef).is(AstNodeId::CastExpr))
                {
                    const AstNodeRef inlinedSourceRef = castInlinedValueSourceRef(sema, resolvedArgRef);
                    if (inlinedSourceRef.isValid() && param.typeRef().isValid())
                        argValueRef = Cast::createCastNode(sema, param.typeRef(), inlinedSourceRef);
                    else
                        argValueRef = resolvedArgRef;
                }
            }
        }

        if (!shouldStripLiteralSuffixInlineValue(*context.fn, paramIndex, numFixed))
            return argValueRef;

        argValueRef = bindingResolvedArgumentRef(sema, param, context.resolvedArgs, paramIndex, argRef);
        return stripUserDefinedLiteralInlineValue(sema, argValueRef);
    }

    bool tryGetSimpleInlineConstant(Sema& sema, AstNodeRef inlineRootRef, ConstantRef& outConstant)
    {
        outConstant = ConstantRef::invalid();
        if (inlineRootRef.isInvalid())
            return false;

        const AstNode& rootNode = sema.node(inlineRootRef);
        SpanRef        statementsRef;
        if (rootNode.is(AstNodeId::EmbeddedBlock))
        {
            statementsRef = rootNode.cast<AstEmbeddedBlock>().spanChildrenRef;
        }
        else if (rootNode.is(AstNodeId::FunctionBody))
        {
            statementsRef = rootNode.cast<AstFunctionBody>().spanChildrenRef;
        }
        else
        {
            return false;
        }

        if (sema.ast().spanSize(statementsRef) != 1)
            return false;

        const AstNode& stmtNode = sema.node(sema.ast().nthNode(statementsRef, 0));
        if (!stmtNode.is(AstNodeId::ReturnStmt))
            return false;

        const AstNodeRef exprRef = stmtNode.cast<AstReturnStmt>().nodeExprRef;
        if (exprRef.isInvalid())
            return false;

        const SemaNodeView exprView = sema.viewConstant(exprRef);
        if (!exprView.hasConstant())
            return false;

        outConstant = exprView.cstRef();
        return outConstant.isValid();
    }

    void normalizeInlineConstantType(Sema& sema, ConstantRef& ioConstant, TypeRef targetTypeRef)
    {
        if (!ioConstant.isValid() || !targetTypeRef.isValid())
            return;

        const ConstantValue& source = sema.cstMgr().get(ioConstant);
        if (source.typeRef() == targetTypeRef)
            return;

        ConstantValue constantValue = source;
        constantValue.setTypeRef(targetTypeRef);
        ioConstant = sema.cstMgr().addConstant(sema.ctx(), constantValue);
    }

    bool resolveFunctionDecl(const Sema& sema, const SymbolFunction& fn, const AstFunctionDecl*& outDecl, const Ast*& outDeclAst)
    {
        outDecl    = nullptr;
        outDeclAst = nullptr;

        const AstNode* declNode = fn.decl();
        if (!declNode || !declNode->is(AstNodeId::FunctionDecl))
            return false;

        // Every reference the inline analysis follows is an index into one node store, so the
        // declaration's Ast must be the store that really holds it. Where it was WRITTEN does not
        // answer that: an expansion clones a body - a local function, a generic instance - into
        // the Ast it expands in, and the clone keeps the source location of the text it came
        // from. Reading such a clone against the file that owns its tokens resolves every child
        // reference in the wrong store, which lands on whatever node that index happens to hit.
        // A generic instance is cloned into the Ast of whichever caller instantiated it first, so
        // its declaration's payload context names that store; without it, inlining an instance
        // would depend on which file got there first.
        const Ast*         declAst        = nullptr;
        const NodePayload* payloadContext = fn.declNodePayloadContext();
        if (sema.ast().tryFindNodeRef(declNode).isValid())
            declAst = &sema.ast();
        else if (const Ast* instanceAst = payloadContext ? payloadContext->storeOf(declNode) : nullptr)
            declAst = instanceAst;
        else if (const Ast* writtenAst = declNode->sourceAst(sema.ctx()); writtenAst && writtenAst->tryFindNodeRef(declNode).isValid())
            declAst = writtenAst;
        if (!declAst)
            return false;

        outDecl    = &declNode->cast<AstFunctionDecl>();
        outDeclAst = declAst;
        return true;
    }

    struct InlineFunctionDecl
    {
        const AstFunctionDecl* decl    = nullptr;
        const Ast*             declAst = nullptr;
        bool                   valid   = false;
    };

    bool resolveInlineFunctionDecl(const Sema& sema, const SymbolFunction& fn, InlineFunctionDecl& info)
    {
        if (info.valid)
            return true;

        const AstFunctionDecl* decl    = nullptr;
        const Ast*             declAst = nullptr;
        if (!resolveFunctionDecl(sema, fn, decl, declAst))
            return false;

        info.decl    = decl;
        info.declAst = declAst;
        info.valid   = true;

        return true;
    }

    using AliasIdentifierArray = std::array<IdentifierRef, 10>;
    using AliasNameRefArray    = std::array<SourceCodeRef, 10>;

    // An exact copy in the compiler arena: a published payload's lists never grow.
    template<typename RANGE>
    auto copyToArena(Sema& sema, const RANGE& values) -> std::span<const std::ranges::range_value_t<RANGE>>
    {
        using T = std::ranges::range_value_t<RANGE>;
        if (std::ranges::empty(values))
            return {};

        const size_t count = std::ranges::size(values);
        T*           data  = sema.compiler().allocateArray<T>(count);
        std::ranges::copy(values, data);
        return {data, count};
    }

    struct DeclaredCodeParam
    {
        SourceCodeRef nameRef;
        AstNodeRef    typeRef = AstNodeRef::invalid();
        bool          isVar   = false;
    };

    // Collects the declared '#code' block parameters of the callee, e.g.
    // 'stmt: #code(v, var dbl)' yields 'v' and 'dbl' (mutable). The first '#code'
    // parameter with declared names wins. Names map positionally to alias slots.
    void appendDeclaredCodeParams(const Ast& sourceAst, const AstFunctionDecl& decl, SmallVector<DeclaredCodeParam>& outParams)
    {
        if (decl.nodeParamsRef.isInvalid() || !sourceAst.hasNode(decl.nodeParamsRef))
            return;

        // A comma-separated parameter list parses as a single VarDeclList child:
        // flatten it so each parameter is visited individually.
        const SpanRef rawParamsRef = sourceAst.node(decl.nodeParamsRef).cast<AstFunctionParamList>().spanChildrenRef;
        if (!sourceAst.hasSpan(rawParamsRef))
            return;

        const auto              rawParams = sourceAst.nodeRefs(rawParamsRef);
        SmallVector<AstNodeRef> params;
        for (const AstNodeRef rawRef : rawParams)
        {
            if (rawRef.isValid() && sourceAst.hasNode(rawRef) && sourceAst.node(rawRef).is(AstNodeId::VarDeclList))
                sourceAst.node(rawRef).collectChildrenFromAst(params, sourceAst);
            else
                params.push_back(rawRef);
        }

        for (AstNodeRef paramRef : params)
        {
            while (paramRef.isValid() && sourceAst.hasNode(paramRef) && sourceAst.node(paramRef).is(AstNodeId::AttributeList))
                paramRef = sourceAst.node(paramRef).cast<AstAttributeList>().nodeBodyRef;
            if (paramRef.isInvalid() || !sourceAst.hasNode(paramRef))
                continue;

            const auto* varDecl = sourceAst.node(paramRef).safeCast<AstSingleVarDecl>();
            if (!varDecl || varDecl->nodeTypeRef.isInvalid() || !sourceAst.hasNode(varDecl->nodeTypeRef))
                continue;

            const auto* codeType = sourceAst.node(varDecl->nodeTypeRef).safeCast<AstCodeType>();
            if (!codeType || codeType->spanParamsRef.isInvalid())
                continue;

            const auto codeParams = sourceAst.nodeRefs(codeType->spanParamsRef);
            for (const AstNodeRef codeParamRef : codeParams)
            {
                const auto* codeParam = sourceAst.node(codeParamRef).safeCast<AstCodeParam>();
                if (codeParam)
                    outParams.push_back({SourceCodeRef{codeParam->srcViewRef(), codeParam->tokNameRef}, codeParam->nodeTypeRef, codeParam->hasFlag(AstCodeParamFlagsE::Var)});
            }

            if (!outParams.empty())
                return;
        }
    }

    // Finds the binder names of a code-literal argument ('#code(a, b) { ... }').
    // Returns the owning node so error locations can point at it.
    const AstNode* findCodeArgumentBinder(Sema& sema, std::span<const AstNodeRef> args, SmallVector<TokenRef>& outNames)
    {
        for (const AstNodeRef argRef : args)
        {
            if (argRef.isInvalid())
                continue;

            AstNodeRef nodeRef = argRef;
            while (nodeRef.isValid() && sema.node(nodeRef).is(AstNodeId::NamedArgument))
                nodeRef = sema.node(nodeRef).cast<AstNamedArgument>().nodeArgRef;
            if (nodeRef.isInvalid())
                continue;

            const AstNode& node = sema.node(nodeRef);
            SpanRef        binderRef;
            if (const auto* codeBlock = node.safeCast<AstCompilerCodeBlock>())
                binderRef = codeBlock->spanBinderNamesRef;
            else if (const auto* codeExpr = node.safeCast<AstCompilerCodeExpr>())
                binderRef = codeExpr->spanBinderNamesRef;
            else
                continue;

            if (binderRef.isInvalid())
                continue;

            sema.ast().appendTokens(outNames, binderRef);
            if (!outNames.empty())
                return &node;
        }

        return nullptr;
    }

    Result collectAliasIdentifiers(Sema& sema, AliasIdentifierArray& outAliasIdentifiers, AliasNameRefArray& outAliasNameRefs, AstNodeRef callRef, std::span<const AstNodeRef> args, std::span<const DeclaredCodeParam> declaredParams)
    {
        // The sole caller supplies fresh, value-initialized alias arrays.

        SmallVector<TokenRef> foreachNames;
        bool                  isForeachCall = false;
        if (callRef.isValid())
        {
            const auto* foreachStmt = sema.node(callRef).safeCast<AstForeachStmt>();
            if (foreachStmt)
            {
                isForeachCall = true;
                sema.ast().appendTokens(foreachNames, foreachStmt->spanNamesRef);
            }
        }

        // Binder names on a code-literal argument ('#code(a, b) { ... }') rename the
        // declared block parameters positionally.
        SmallVector<TokenRef> binderNames;
        const AstNode*        binderNode = findCodeArgumentBinder(sema, args, binderNames);

        // The declared '#code' parameters are the arity contract.
        const uint32_t slotCount = static_cast<uint32_t>(std::min(declaredParams.size(), outAliasIdentifiers.size()));

        // A loop binds the declared positions in order, and a discarded one holds no token.
        size_t providedCount = foreachNames.size();
        if (!binderNames.empty())
            providedCount = binderNames.size();
        if (providedCount > slotCount)
        {
            SourceCodeRef errorRef;
            if (!binderNames.empty())
            {
                errorRef = SourceCodeRef{binderNode->srcViewRef(), binderNames[slotCount].isValid() ? binderNames[slotCount] : binderNode->tokRef()};
            }
            else
            {
                const TokenRef errorTokRef = foreachNames[slotCount].isValid() ? foreachNames[slotCount] : sema.node(callRef).tokRef();
                errorRef                   = SourceCodeRef{sema.node(callRef).srcViewRef(), errorTokRef};
            }
            auto diag = SemaError::report(sema, DiagnosticId::sema_err_too_many_aliases, errorRef);
            diag.addArgument(Diagnostic::ARG_COUNT, slotCount);
            diag.addArgument(Diagnostic::ARG_VALUE, static_cast<uint32_t>(providedCount));
            diag.report(sema.ctx());
            return Result::Error;
        }

        for (size_t slot = 0; slot < foreachNames.size(); ++slot)
        {
            if (foreachNames[slot].isInvalid())
                continue;
            outAliasNameRefs[slot]    = SourceCodeRef{sema.node(callRef).srcViewRef(), foreachNames[slot]};
            outAliasIdentifiers[slot] = sema.idMgr().addIdentifier(sema.ctx(), outAliasNameRefs[slot]);
        }

        // A '?' binder holds its position with no name: the slot gets one nothing can write.
        for (size_t slot = 0; slot < binderNames.size() && slot < outAliasIdentifiers.size(); ++slot)
        {
            if (binderNames[slot].isInvalid())
            {
                outAliasIdentifiers[slot] = SemaHelpers::getUniqueIdentifier(sema, "__code_alias");
                continue;
            }

            outAliasNameRefs[slot]    = SourceCodeRef{binderNode->srcViewRef(), binderNames[slot]};
            outAliasIdentifiers[slot] = sema.idMgr().addIdentifier(sema.ctx(), outAliasNameRefs[slot]);
        }

        if (isForeachCall)
        {
            for (uint32_t slot = 0; slot < slotCount; ++slot)
            {
                if (!outAliasIdentifiers[slot].isValid())
                    outAliasIdentifiers[slot] = SemaHelpers::getUniqueIdentifier(sema, "__foreach_alias");
            }
        }

        return Result::Continue;
    }

    template<AstNodeId BLOCK_ID>
    AstNodeRef makeBodyFromShort(Sema& sema, const AstFunctionDecl& decl, const SemaClone::CloneContext& cloneContext)
    {
        if (decl.nodeBodyRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNodeRef clonedExprRef = SemaClone::cloneInlineReturnExpr(sema, decl.nodeBodyRef, cloneContext);
        if (clonedExprRef.isInvalid())
            return AstNodeRef::invalid();

        auto [returnRef, returnPtr] = sema.ast().makeNode<AstNodeId::ReturnStmt>(decl.tokRef());
        returnPtr->nodeExprRef      = clonedExprRef;

        auto [blockRef, blockPtr]   = sema.ast().makeNode<BLOCK_ID>(decl.tokRef());
        const std::array statements = {returnRef};
        blockPtr->spanChildrenRef   = sema.ast().pushSpan(std::span<const AstNodeRef>{statements});
        return blockRef;
    }

    TokenRef materializedInlineBindingTokRef(Sema& sema, const SymbolVariable& sourceParam, AstNodeRef exprRef)
    {
        const AstNode* const paramDecl = sourceParam.decl();
        if (paramDecl &&
            paramDecl->srcViewRef() == sema.curNode().srcViewRef() &&
            sourceParam.tokRef().isValid())
        {
            return sourceParam.tokRef();
        }

        if (exprRef.isValid() && sema.node(exprRef).tokRef().isValid())
            return sema.node(exprRef).tokRef();
        if (sema.curNodeRef().isValid())
            return sema.node(sema.curNodeRef()).tokRef();
        return TokenRef::invalid();
    }

    SymbolVariable* makeMaterializedInlineBindingSymbol(Sema& sema, const SymbolVariable& sourceParam, TokenRef tokRef, const AstSingleVarDecl& materializedDecl, const bool materializedAsLet)
    {
        SWC_UNUSED(sourceParam);
        const IdentifierRef idRef  = SemaHelpers::getUniqueIdentifier(sema, "__inline_arg");
        const SymbolFlags   flags  = sema.frame().flagsForCurrentAccess();
        auto*               symVar = Symbol::make<SymbolVariable>(sema.ctx(), &materializedDecl, tokRef, idRef, flags);
        if (materializedAsLet)
            symVar->addExtraFlag(SymbolVariableFlagsE::Let);
        symVar->addExtraFlag(SymbolVariableFlagsE::RuntimeStorage);
        return symVar;
    }

    AstNodeRef makeMaterializedInlineBindingUse(Sema& sema, TokenRef tokRef, SymbolVariable& materializedSym)
    {
        auto [identRef, identPtr] = sema.ast().makeNode<AstNodeId::Identifier>(tokRef);
        identPtr->addFlag(AstIdentifierFlagsE::PreResolvedSymbol);
        sema.setSymbol(identRef, &materializedSym);
        return identRef;
    }

    void appendInlineLocalIdentifier(Sema& sema, const AstNode& node, TokenRef tokNameRef, SmallVector<IdentifierRef>& outIdentifiers)
    {
        if (!tokNameRef.isValid())
            return;

        const TokenId tokenId = sema.token({node.srcViewRef(), tokNameRef}).id;
        if (Token::isCompilerUniq(tokenId))
            return;

        outIdentifiers.push_back(SemaHelpers::resolveIdentifier(sema, {node.srcViewRef(), tokNameRef}));
    }

    void appendInlineLocalIdentifiers(Sema& sema, const Ast& sourceAst, const AstNode& node, SpanRef spanNamesRef, SmallVector<IdentifierRef>& outIdentifiers)
    {
        SmallVector<TokenRef> tokNames;
        sourceAst.appendTokens(tokNames, spanNamesRef);
        for (const TokenRef tokNameRef : tokNames)
            appendInlineLocalIdentifier(sema, node, tokNameRef, outIdentifiers);
    }

    // The callee body is read through the declaration's Ast, which owns every child reference.
    void collectInlineAnalysisChildren(const Ast& sourceAst, const AstNode& node, SmallVector<AstNodeRef>& outChildren)
    {
        if (const auto* inject = node.safeCast<AstCompilerInject>())
        {
            AstNode::collectChildren(outChildren, {inject->nodeExprRef});
            if (const Ast* replaceAst = SemaAstLookup::ownerSpanAst(sourceAst, inject->spanReplaceNodeRef))
                AstNode::collectChildren(outChildren, *replaceAst, inject->spanReplaceNodeRef);
            return;
        }

        node.collectChildrenFromAst(outChildren, sourceAst);
    }

    void collectInlineLocalIdentifiers(Sema& sema, const Ast& sourceAst, AstNodeRef nodeRef, SmallVector<IdentifierRef>& outIdentifiers)
    {
        const Ast* nodeAst = SemaAstLookup::ownerNodeAst(sourceAst, nodeRef);
        if (!nodeAst)
            return;

        const AstNode& node = nodeAst->node(nodeRef);
        if (const auto* singleVar = node.safeCast<AstSingleVarDecl>())
            appendInlineLocalIdentifier(sema, node, singleVar->tokNameRef, outIdentifiers);
        else if (const auto* multiVar = node.safeCast<AstMultiVarDecl>())
            appendInlineLocalIdentifiers(sema, *nodeAst, node, multiVar->spanNamesRef, outIdentifiers);
        else if (const auto* destructuring = node.safeCast<AstVarDeclDestructuring>())
            appendInlineLocalIdentifiers(sema, *nodeAst, node, destructuring->spanNamesRef, outIdentifiers);
        else if (const auto* forStmt = node.safeCast<AstForStmt>())
            appendInlineLocalIdentifiers(sema, *nodeAst, node, forStmt->spanNamesRef, outIdentifiers);
        else if (const auto* foreachStmt = node.safeCast<AstForeachStmt>())
            appendInlineLocalIdentifiers(sema, *nodeAst, node, foreachStmt->spanNamesRef, outIdentifiers);

        SmallVector<AstNodeRef> children;
        collectInlineAnalysisChildren(sourceAst, node, children);
        for (const AstNodeRef childRef : children)
            collectInlineLocalIdentifiers(sema, sourceAst, childRef, outIdentifiers);
    }

    IdentifierRef collectResolvedIdentifier(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return IdentifierRef::invalid();

        if (const Symbol* symbol = sema.viewStored(nodeRef, SemaNodeViewPartE::Symbol).sym())
            return symbol->idRef();

        const AstNode&      node    = sema.node(nodeRef);
        const SourceCodeRef codeRef = node.codeRef();
        if (!codeRef.isValid())
            return IdentifierRef::invalid();

        const TokenId tokenId = sema.token(codeRef).id;
        if (tokenId == TokenId::Identifier || Token::isCompilerUniq(tokenId))
            return SemaHelpers::resolveIdentifier(sema, codeRef);

        return IdentifierRef::invalid();
    }

    void checkInlineLocalIdentifierUses(Sema& sema, AstNodeRef nodeRef, const RefSet<IdentifierRef>& localIdentifiers, bool& found)
    {
        if (nodeRef.isInvalid())
            return;

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::Identifier))
        {
            const IdentifierRef idRef = collectResolvedIdentifier(sema, nodeRef);
            if (!found && idRef.isValid())
                found = localIdentifiers.contains(idRef);
        }

        // Resolve the remaining identifiers even after a match: compiler-unique names can
        // be allocated by that resolution, and their order must stay unchanged.
        SmallVector<AstNodeRef> children;
        node.collectChildrenFromAst(children, sema.ast());
        for (const AstNodeRef childRef : children)
            checkInlineLocalIdentifierUses(sema, childRef, localIdentifiers, found);
    }

    void collectSourceIdentifierUses(Sema& sema, const Ast& sourceAst, AstNodeRef nodeRef, SmallVector<IdentifierRef>& outIdentifiers)
    {
        const Ast* nodeAst = SemaAstLookup::ownerNodeAst(sourceAst, nodeRef);
        if (!nodeAst)
            return;

        const AstNode& node = nodeAst->node(nodeRef);
        if (node.is(AstNodeId::Identifier))
            outIdentifiers.push_back(SemaHelpers::resolveIdentifier(sema, node.codeRef()));

        SmallVector<AstNodeRef> children;
        collectInlineAnalysisChildren(sourceAst, node, children);
        for (const AstNodeRef childRef : children)
            collectSourceIdentifierUses(sema, sourceAst, childRef, outIdentifiers);
    }

    void collectInlineClosureCaptureIdentifiers(Sema& sema, const Ast& sourceAst, AstNodeRef nodeRef, SmallVector<IdentifierRef>& outIdentifiers, const bool byRefOnly)
    {
        const Ast* nodeAst = SemaAstLookup::ownerNodeAst(sourceAst, nodeRef);
        if (!nodeAst)
            return;

        const AstNode& node = nodeAst->node(nodeRef);
        if (const auto* closureArg = node.safeCast<AstClosureArgument>())
        {
            if (!byRefOnly || closureArg->hasFlag(AstClosureArgumentFlagsE::Address))
                collectSourceIdentifierUses(sema, sourceAst, closureArg->nodeIdentifierRef, outIdentifiers);
            return;
        }

        SmallVector<AstNodeRef> children;
        collectInlineAnalysisChildren(sourceAst, node, children);
        for (const AstNodeRef childRef : children)
            collectInlineClosureCaptureIdentifiers(sema, sourceAst, childRef, outIdentifiers, byRefOnly);
    }

    bool inlineBindingIsCaptured(IdentifierRef idRef, const RefSet<IdentifierRef>& capturedIdentifiers)
    {
        return idRef.isValid() && capturedIdentifiers.contains(idRef);
    }

    bool inlineBindingNeedsMaterialization(Sema& sema, AstNodeRef exprRef, const RefSet<IdentifierRef>& localIdentifiers)
    {
        if (exprRef.isInvalid() || localIdentifiers.empty())
            return false;

        bool found = false;
        checkInlineLocalIdentifierUses(sema, exprRef, localIdentifiers, found);
        return found;
    }

    struct InlineBindingUse
    {
        uint8_t count                    = 0;
        bool    nonCountOf               = false;
        bool    address                  = false;
        bool    buffer                   = false;
        bool    mutableUse               = false;
        bool    indexOrFor               = false;
        bool    pointerLevel             = false;
        bool    otherThanReturnedElement = false;
    };

    // Keyed by the binding's identifier. Every identifier of the inlined body is looked up here,
    // and only the bindings are ever inserted: a flat table instead of a node per binding.
    using InlineBindingUses = FlatKeyMap<InlineBindingUse>;

    struct InlineBindingUseContext
    {
        const AstNode* parent          = nullptr;
        bool           mutableUse      = false;
        bool           foreachUse      = false;
        bool           bufferUse       = false;
        bool           returnedElement = false;
    };

    bool inlineMemberProjectsBuffer(Sema& sema, const Ast& sourceAst, const AstMemberAccessExpr& member)
    {
        if (member.projectionId == TokenId::IntrinsicDataOf)
            return true;
        if (member.projectionId != TokenId::Invalid)
            return false;

        // Explicit same-AST inlining can inspect a body before its projections resolve.
        const Ast* rightAst = SemaAstLookup::ownerNodeAst(sourceAst, member.nodeRightRef);
        if (!rightAst)
            return false;
        const AstNode& right = rightAst->node(member.nodeRightRef);
        return right.is(AstNodeId::Identifier) && sema.idMgr().get(sema.idMgr().addIdentifier(sema.ctx(), right.codeRef())).name == "buffer";
    }

    void collectInlineBindingUses(Sema& sema, InlineBindingUses& outUses, const Ast& sourceAst, AstNodeRef nodeRef, const InlineBindingUseContext& context = {})
    {
        const Ast* nodeAst = SemaAstLookup::ownerNodeAst(sourceAst, nodeRef);
        if (!nodeAst)
            return;

        const AstNode& node = nodeAst->node(nodeRef);
        if (node.is(AstNodeId::Identifier))
        {
            const IdentifierRef idRef = sema.idMgr().addIdentifier(sema.ctx(), node.codeRef());
            if (InlineBindingUse* found = idRef.isValid() ? outUses.find(idRef.get()) : nullptr)
            {
                InlineBindingUse& use = *found;
                // Only the distinction between one and repeated use affects materialization.
                if (use.count < 2)
                    ++use.count;
                use.mutableUse |= context.mutableUse;
                use.indexOrFor |= context.foreachUse;
                use.buffer |= context.bufferUse;
                use.otherThanReturnedElement |= !context.returnedElement;

                bool countOf = false;
                if (context.parent)
                {
                    const AstNode& parent     = *context.parent;
                    const auto*    member     = parent.safeCast<AstMemberAccessExpr>();
                    const bool     memberBase = member && member->nodeLeftRef == nodeRef;
                    countOf                   = parent.is(AstNodeId::CountOfExpr) || (memberBase && member->projectionId == TokenId::IntrinsicCountOf);
                    use.address |= parent.is(AstNodeId::UnaryExpr) && parent.codeRef().isValid() && sema.token(parent.codeRef()).id == TokenId::KwdRef;
                    use.indexOrFor |= parent.is(AstNodeId::IndexExpr);
                    use.pointerLevel |= !memberBase;
                }
                use.nonCountOf |= !countOf;
            }
        }

        const auto* assignStmt      = node.safeCast<AstAssignStmt>();
        const auto* foreachStmt     = node.safeCast<AstForeachStmt>();
        const auto* indexExpr       = node.safeCast<AstIndexExpr>();
        const auto* unary           = node.safeCast<AstUnaryExpr>();
        const bool  takesAddress    = unary && sema.token(node.codeRef()).id == TokenId::KwdRef;
        const auto* member          = node.safeCast<AstMemberAccessExpr>();
        const auto* intrinsic       = node.safeCast<AstIntrinsicCall>();
        const bool  memberBuffer    = member && inlineMemberProjectsBuffer(sema, sourceAst, *member);
        const bool  intrinsicBuffer = intrinsic && intrinsic->intrinsicId == TokenId::IntrinsicDataOf;

        SmallVector<AstNodeRef> children;
        collectInlineAnalysisChildren(sourceAst, node, children);
        for (const AstNodeRef childRef : children)
        {
            // Assignment and address-taking apply to the whole operand subtree; an
            // index expression in that subtree can itself refer to another parameter.
            InlineBindingUseContext childContext;
            childContext.parent          = &node;
            childContext.mutableUse      = context.mutableUse || (assignStmt && assignStmt->nodeLeftRef == childRef) || (takesAddress && unary->nodeExprRef == childRef);
            childContext.foreachUse      = context.foreachUse || (foreachStmt && foreachStmt->nodeExprRef == childRef);
            childContext.bufferUse       = context.bufferUse || (memberBuffer && member->nodeLeftRef == childRef) || intrinsicBuffer;
            childContext.returnedElement = indexExpr && indexExpr->nodeExprRef == childRef && context.parent && context.parent->is(AstNodeId::ReturnStmt);
            collectInlineBindingUses(sema, outUses, sourceAst, childRef, childContext);
        }
    }

    // Count-only packs answer from their type and need no runtime home.
    bool forceMaterializeInlineVariadicBinding(const SemaClone::ParamBinding& binding, const TypeInfo& paramType, const InlineBindingUse& use)
    {
        return binding.forceMaterialize && binding.exprRef.isValid() && binding.typeRef.isValid() && paramType.isAnyVariadic() && use.nonCountOf;
    }

    // Resolves through transparent cast/paren wrappers to decide whether an expression is
    // ultimately a direct reference to a stable storage variable (a local, parameter, or `me`).
    bool inlineBindingExprIsStableVariableRef(Sema& sema, AstNodeRef exprRef)
    {
        AstNodeRef ref = exprRef;
        for (uint32_t depth = 0; depth < 8 && ref.isValid(); ++depth)
        {
            if (const Symbol* sym = sema.viewStored(ref, SemaNodeViewPartE::Symbol).sym(); sym && sym->isVariable())
                return true;

            const AstNode& node = sema.node(ref);
            if (const auto* castNode = node.safeCast<AstCastExpr>())
            {
                ref = castNode->nodeExprRef;
                continue;
            }
            if (const auto* parenNode = node.safeCast<AstParenExpr>())
            {
                ref = parenNode->nodeExprRef;
                continue;
            }
            break;
        }

        return false;
    }

    bool inlineBindingNeedsRepeatedRValueMaterialization(Sema& sema, const SemaClone::ParamBinding& binding, const InlineBindingUse& use)
    {
        if (!binding.exprRef.isValid() || !binding.idRef.isValid() || use.count <= 1)
            return false;
        if (sema.viewConstant(binding.exprRef).hasConstant())
            return false;
        if (sema.isLValue(binding.exprRef))
            return false;

        // Aggregate parameters are passed by reference, so a value-copy materialization of the
        // argument is read back through the by-reference access convention of the inlined body
        // (a dereference). When the argument is a plain variable reference such as `me`, that is
        // both unnecessary (re-evaluating a stable storage reference is free and side effect
        // free) and incorrect (the copied value would be dereferenced as a pointer). Substitute
        // the reference directly instead of materializing a mismatched value local.
        if (binding.sourceParam)
        {
            const TypeInfo& paramType = binding.sourceParam->type(sema.ctx());
            if (SemaHelpers::isByValueAggregateType(paramType) &&
                inlineBindingExprIsStableVariableRef(sema, binding.exprRef))
                return false;
        }

        return true;
    }

    bool inlineBindingExprIsDirectStableLValue(Sema& sema, AstNodeRef exprRef)
    {
        AstNodeRef ref = exprRef;
        for (uint32_t depth = 0; depth < 8 && ref.isValid(); ++depth)
        {
            const AstNode& node = sema.node(ref);
            if (node.is(AstNodeId::Identifier))
                return true;
            if (const auto* castNode = node.safeCast<AstCastExpr>())
            {
                ref = castNode->nodeExprRef;
                continue;
            }
            if (const auto* parenNode = node.safeCast<AstParenExpr>())
            {
                ref = parenNode->nodeExprRef;
                continue;
            }
            return false;
        }

        return false;
    }

    // Whether evaluating this argument expression runs a call. Substituting a binding hands the
    // expression itself to the callee body, so it is re-evaluated once per use there: free for a
    // storage reference (`a`, `a.b`, `p[]`), but not for anything that calls.
    bool inlineBindingExprCalls(Sema& sema, AstNodeRef exprRef)
    {
        if (exprRef.isInvalid())
            return false;

        const AstNode& node = sema.node(exprRef);
        if (node.is(AstNodeId::CallExpr) || node.is(AstNodeId::IntrinsicCallExpr))
            return true;

        SmallVector<AstNodeRef> children;
        node.collectChildrenFromAst(children, sema.ast());
        for (const AstNodeRef childRef : children)
        {
            if (inlineBindingExprCalls(sema, childRef))
                return true;
        }

        return false;
    }

    bool inlineBindingNeedsRepeatedLValueMaterialization(Sema& sema, const SemaClone::ParamBinding& binding, const InlineBindingUse& use)
    {
        if (!binding.exprRef.isValid() || !binding.idRef.isValid() || use.count <= 1)
            return false;
        if (!sema.isLValue(binding.exprRef))
            return false;
        if (inlineBindingExprIsDirectStableLValue(sema, binding.exprRef))
            return false;
        return true;
    }

    // A by-address parameter bound to an expression that types as its POINTEE: the call
    // passed the expression's address implicitly (a UFCS receiver, a castless 'me'), so
    // the binding must restore the pointer level a raw substitution would drop.
    bool inlineBindingSourceTypesAsPointee(Sema& sema, AstNodeRef exprRef)
    {
        const SemaNodeView sourceView = sema.viewType(exprRef);
        if (!sourceView.type())
            return false;

        const TypeInfo& resolvedSourceType = SemaHelpers::aliasEnumType(sema, sourceView);
        return !resolvedSourceType.isPointerOrReference() && !resolvedSourceType.isNull();
    }

    // A subtree whose resolved typing carries a flow proof: a variable or member access
    // DECLARED nullable that the live view resolved NON-null (a narrowing fact, or a
    // `with` binding's narrowed base). A detached re-clone re-derives from bare syntax
    // and cannot reconstruct that proof.
    bool inlineBindingCarriesFlowProvenNonNull(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return false;

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::MemberAccessExpr) || node.is(AstNodeId::AutoMemberAccessExpr) || node.is(AstNodeId::Identifier))
        {
            const SemaNodeView resolvedView = sema.viewType(nodeRef);
            if (const TypeInfo* resolvedType = resolvedView.type())
            {
                if (resolvedType->isNonNullValuePointer())
                {
                    const Symbol* sym = sema.viewSymbol(nodeRef).sym();
                    if (sym && sym->isVariable())
                    {
                        const TypeRef declaredTypeRef = sym->cast<SymbolVariable>().typeRef();
                        if (declaredTypeRef.isValid() && sema.typeMgr().get(declaredTypeRef).isNullable())
                            return true;
                    }
                }
            }
        }

        SmallVector<AstNodeRef> children;
        node.collectChildrenFromAst(children, sema.ast());
        for (const AstNodeRef childRef : children)
        {
            if (inlineBindingCarriesFlowProvenNonNull(sema, childRef))
                return true;
        }

        return false;
    }

    // A non-null pointer parameter, which a flow-narrowed nullable pointer argument can
    // initialize once in the caller.
    bool isNonNullValuePointerParam(Sema& sema, const SymbolVariable& param)
    {
        const TypeInfo& paramType = param.type(sema.ctx());
        return paramType.isNonNullValuePointer();
    }

    // A method whose receiver `me` is a non-null pointer.
    bool hasPointerReceiverParam(Sema& sema, const SymbolFunction& fn)
    {
        const auto& params = fn.parameters();
        if (params.empty() || !params.front() || params.front()->idRef() != sema.idMgr().predefined(IdentifierManager::PredefinedName::Me))
            return false;
        return isNonNullValuePointerParam(sema, *params.front());
    }

    AstNodeRef makeInlineMaterializedTypeNode(Sema& sema, TokenRef tokRef, TypeRef typeRef)
    {
        if (typeRef.isInvalid())
            return AstNodeRef::invalid();

        auto [typeNodeRef, typeNodePtr] = sema.ast().makeNode<AstNodeId::Identifier>(tokRef);
        typeNodePtr->addFlag(AstIdentifierFlagsE::GenericTypeBinding);
        sema.setType(typeNodeRef, typeRef);
        return typeNodeRef;
    }

    void appendBodyStatements(Sema& sema, AstNodeRef bodyRef, SmallVector<AstNodeRef>& outStatements, const AstNodeId transparentBodyId)
    {
        if (bodyRef.isInvalid())
            return;

        const AstNode& bodyNode = sema.node(bodyRef);
        if (bodyNode.is(transparentBodyId))
        {
            if (transparentBodyId == AstNodeId::EmbeddedBlock)
                sema.ast().appendNodes(outStatements, bodyNode.cast<AstEmbeddedBlock>().spanChildrenRef);
            else
                sema.ast().appendNodes(outStatements, bodyNode.cast<AstFunctionBody>().spanChildrenRef);
            return;
        }

        if (transparentBodyId == AstNodeId::FunctionBody && bodyNode.is(AstNodeId::EmbeddedBlock))
        {
            sema.ast().appendNodes(outStatements, bodyNode.cast<AstEmbeddedBlock>().spanChildrenRef);
            return;
        }

        outStatements.push_back(bodyRef);
    }

    AstNodeRef buildInlineRoot(Sema& sema, const AstFunctionDecl& decl, const AstNodeId rootId, std::span<const AstNodeRef> prefixStatements, AstNodeRef bodyRef)
    {
        SmallVector<AstNodeRef> statements;
        statements.reserve(prefixStatements.size() + 1);
        for (const AstNodeRef stmtRef : prefixStatements)
            statements.push_back(stmtRef);
        appendBodyStatements(sema, bodyRef, statements, rootId);

        if (rootId == AstNodeId::EmbeddedBlock)
        {
            auto [blockRef, blockPtr] = sema.ast().makeNode<AstNodeId::EmbeddedBlock>(decl.tokRef());
            blockPtr->spanChildrenRef = sema.ast().pushSpan(statements.span());
            return blockRef;
        }

        auto [bodyRootRef, bodyRootPtr] = sema.ast().makeNode<AstNodeId::FunctionBody>(decl.tokRef());
        bodyRootPtr->spanChildrenRef    = sema.ast().pushSpan(statements.span());
        return bodyRootRef;
    }

    // Home an argument's ADDRESS rather than its value. Homing the value would move the
    // temporary into the inline scope, whose exit drops it while the enclosing statement
    // may still consume storage borrowed from it, and a mutation through the binding would
    // write the copy. With the address home, the temporary keeps its call-site registration
    // and drops at the caller's statement boundary, exactly as the reference world's
    // cast-to-reference home behaved. The cast carries the receiver-address lowering so
    // codegen never treats it as a value cast; an rvalue payload that lives in a register
    // gets a call-site home for the address to point into.
    Result makeInlineAddressHome(Sema& sema, AstNodeRef& ioInitRef, TypeRef paramTypeRef, TypeRef sourceTypeRef, bool attachStorage)
    {
        ioInitRef                                                                      = Cast::createCastNode(sema, paramTypeRef, ioInitRef);
        SemaHelpers::ensureCodeGenLoweringPayload(sema, ioInitRef).ufcsReceiverAddress = true;
        if (attachStorage && !sema.isGlobalScope())
            SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, ioInitRef, sema.node(ioInitRef), sourceTypeRef, "__call_arg_ptr_storage"));
        return Result::Continue;
    }

    // A materialized argument initializer is caller code even though the declaration that owns it
    // is inserted into the callee's inline root. Preserve the caller's nearest inline payload so
    // auto-members inside a nested macro receiver do not resolve against the macro's own `me`.
    void setInlineInitializerCallerContext(Sema& sema, AstNodeRef initRef)
    {
        const SemaInlinePayload* callerPayload = SemaHelpers::effectiveInlinePayload(sema);
        if (!callerPayload || initRef.isInvalid())
            return;

        auto* overridePayload                = sema.compiler().allocate<SemaInlineContextOverride>();
        overridePayload->targetInlinePayload = callerPayload;
        sema.setInlineContextOverride(initRef, overridePayload);
    }

    bool inlineReceiverContainsIndex(Sema& sema, AstNodeRef exprRef)
    {
        if (exprRef.isInvalid())
            return false;

        SmallVector<AstNodeRef> worklist;
        worklist.push_back(exprRef);
        while (!worklist.empty())
        {
            const AstNodeRef nodeRef = worklist.back();
            worklist.pop_back();
            if (nodeRef.isInvalid())
                continue;

            const AstNode& node = sema.node(nodeRef);
            if (node.is(AstNodeId::IndexExpr) || node.is(AstNodeId::IndexListExpr))
                return true;

            node.collectChildrenFromAst(worklist, sema.ast());
        }

        return false;
    }

    Result materializeInlineReceiverBinding(Sema& sema, SmallVector<SemaClone::ParamBinding>& ioBindings, SmallVector<AstNodeRef>& outStatements, bool narrowedReceiver)
    {
        const IdentifierRef meId = sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
        for (SemaClone::ParamBinding& binding : ioBindings)
        {
            if (binding.idRef != meId || !binding.exprRef.isValid() || binding.sourceParam == nullptr)
                continue;
            const bool isLValue      = sema.isLValue(binding.exprRef);
            const bool indexedLValue = isLValue && inlineReceiverContainsIndex(sema, binding.exprRef);
            if (sema.viewConstant(binding.exprRef).hasConstant() || (isLValue && !indexedLValue && !narrowedReceiver))
                return Result::Continue;

            const TypeInfo& paramType = binding.sourceParam->type(sema.ctx());
            if (paramType.isCodeBlock() || paramType.isAnyVariadic())
                return Result::Continue;

            const TokenRef tokRef = materializedInlineBindingTokRef(sema, *binding.sourceParam, binding.exprRef);
            // The receiver is an already-resolved CALLER expression (e.g. `me.slab[i]`, where
            // `.slab` resolved against the caller's `me`). An indexed lvalue also needs one stable
            // home: repeated auto-member uses in the body must share the same narrowing root and
            // must not evaluate the index again. Preserve the resolved identifier symbols so a
            // clone never re-resolves caller auto-members in the callee's inline frame.
            const SemaClone::CloneContext noBindings{std::span<const SemaClone::ParamBinding>{}};
            AstNodeRef                    clonedInitRef = SemaClone::cloneAstPreservingResolvedIdentifierSymbols(sema, binding.exprRef, noBindings);
            if (clonedInitRef.isInvalid())
                return Result::Error;
            setInlineInitializerCallerContext(sema, clonedInitRef);

            // A castless by-address receiver types as its pointee, so its home holds the
            // receiver's ADDRESS.
            const bool paramBindsByAddress = paramType.isReferenceOrNonNullValuePointer();
            if (paramBindsByAddress && binding.sourceParam->typeRef().isValid() && inlineBindingSourceTypesAsPointee(sema, binding.exprRef))
            {
                const TypeRef sourceTypeRef = sema.viewType(binding.exprRef).typeRef();
                SWC_RESULT(makeInlineAddressHome(sema, clonedInitRef, binding.sourceParam->typeRef(), sourceTypeRef, true));
            }

            // A narrowed nullable receiver keeps its proof only in the caller's frame: convert it
            // to the non-null receiver type there, so the body never sees the nullable.
            if (narrowedReceiver)
                clonedInitRef = Cast::createCastNode(sema, binding.sourceParam->typeRef(), clonedInitRef);

            auto [declRef, declPtr] = sema.ast().makeNode<AstNodeId::SingleVarDecl>(tokRef);
            declPtr->flags()        = AstVarDeclFlagsE::Let;
            declPtr->tokNameRef     = tokRef;
            declPtr->nodeInitRef    = clonedInitRef;

            SymbolVariable* materializedSym = makeMaterializedInlineBindingSymbol(sema, *binding.sourceParam, tokRef, *declPtr, true);
            sema.setSymbol(declRef, materializedSym);
            outStatements.push_back(declRef);

            binding.exprRef          = makeMaterializedInlineBindingUse(sema, tokRef, *materializedSym);
            binding.typeRef          = TypeRef::invalid();
            binding.forceMaterialize = false;
            return Result::Continue;
        }

        return Result::Continue;
    }

    // An argument expression whose typing depends on a live flow-narrowing fact (a
    // narrowed nullable local anywhere in its subtree). Substituted into the callee body
    // it would be re-sema'd with the facts dropped and lose the narrowing it had at the
    // call site, so such a binding must materialize into a prefix `let` instead.
    bool inlineBindingDependsOnNarrowFact(Sema& sema, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return false;

        SmallVector4<const Symbol*> path;
        if (SemaHelpers::extractNarrowPath(sema, nodeRef, path) && sema.frame().queryNarrowFact({path.data(), path.size()}, SemaNarrowFactKind::NonNull))
            return true;

        // A tagged-union payload read rests on the case proof of the caller's flow.
        const Symbol* symbol = sema.viewSymbol(nodeRef).singleSymbol();
        if (symbol && symbol->isVariable() && SemaTagged::ownerUnion(symbol->cast<SymbolVariable>()))
            return true;

        SmallVector<AstNodeRef> children;
        sema.node(nodeRef).collectChildrenFromAst(children, sema.ast());
        for (const AstNodeRef childRef : children)
        {
            if (inlineBindingDependsOnNarrowFact(sema, childRef))
                return true;
        }

        return false;
    }

    bool inlineBindingDependsOnErrorContext(Sema& sema, AstNodeRef nodeRef)
    {
        bool dependsOnErrorContext = false;
        Ast::visit(sema.ast(), nodeRef, [&](AstNodeRef ref, const AstNode& node) {
            if (node.is(AstNodeId::ErrorManagementExpr) || node.is(AstNodeId::ErrorManagementStmt))
                dependsOnErrorContext = true;
            else if (node.is(AstNodeId::CallExpr) || node.is(AstNodeId::IntrinsicCallExpr))
            {
                const Symbol* called  = sema.viewStored(ref, SemaNodeViewPartE::Symbol).singleSymbol();
                dependsOnErrorContext = called && called->isFunction() && called->cast<SymbolFunction>().isFallible();
            }

            const auto* lowering = sema.loweringPayload<CodeGenLoweringPayload>(ref);
            if (lowering && lowering->fallibleDynamicCast)
                dependsOnErrorContext = true;
            return dependsOnErrorContext ? Ast::VisitResult::Stop : Ast::VisitResult::Continue;
        });
        return dependsOnErrorContext;
    }

    // The identifiers an inline body declares or captures. Collected once per expansion,
    // then queried for every binding.
    struct InlineBodyIdentifiers
    {
        RefSet<IdentifierRef> locals;
        RefSet<IdentifierRef> captured;
        RefSet<IdentifierRef> capturedByRef;
    };

    // What evaluating an argument depends on, beyond constants and immutable locals.
    struct InlineArgumentReads
    {
        bool calls   = false; // it runs a call
        bool storage = false; // it reads storage the inlined body could change
    };

    void collectInlineArgumentReads(Sema& sema, AstNodeRef exprRef, InlineArgumentReads& outReads);

    // The address of a variable, or of a field of one, never changes. An address reached
    // through a pointer or an index depends on the values that lead to it.
    void collectInlineAddressReads(Sema& sema, AstNodeRef exprRef, InlineArgumentReads& outReads)
    {
        const AstNode& node = sema.node(exprRef);
        if (node.is(AstNodeId::Identifier))
            return;

        if (const auto* member = node.safeCast<AstMemberAccessExpr>())
        {
            const TypeRef baseTypeRef = sema.viewType(member->nodeLeftRef).typeRef();
            if (baseTypeRef.isValid() && sema.typeMgr().get(baseTypeRef).isStruct())
            {
                collectInlineAddressReads(sema, member->nodeLeftRef, outReads);
                return;
            }
        }

        collectInlineArgumentReads(sema, exprRef, outReads);
    }

    void collectInlineArgumentReads(Sema& sema, AstNodeRef exprRef, InlineArgumentReads& outReads)
    {
        if (exprRef.isInvalid() || sema.viewConstant(exprRef).hasConstant())
            return;

        const AstNode& node = sema.node(exprRef);
        switch (node.id())
        {
            case AstNodeId::CallExpr:
            case AstNodeId::IntrinsicCall:
            case AstNodeId::IntrinsicCallExpr:
                outReads.calls   = true;
                outReads.storage = true;
                break;

            case AstNodeId::Identifier:
            {
                const Symbol* symbol = sema.viewSymbol(exprRef).singleSymbol();
                if (symbol && symbol->isVariable())
                {
                    const bool receiver = symbol->idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
                    const bool fixed    = symbol->isLetVariable() && symbol->cast<SymbolVariable>().hasExtraFlag(SymbolVariableFlagsE::FunctionLocal);
                    outReads.storage |= !receiver && !fixed;
                }
                return;
            }

            case AstNodeId::AutoMemberAccessExpr:
            case AstNodeId::IndexExpr:
            case AstNodeId::MemberAccessExpr:
                outReads.storage = true;
                break;

            case AstNodeId::UnaryExpr:
                if (node.codeRef().isValid() && sema.token(node.codeRef()).id == TokenId::KwdRef)
                {
                    collectInlineAddressReads(sema, node.cast<AstUnaryExpr>().nodeExprRef, outReads);
                    return;
                }
                outReads.storage = true;
                break;

            default:
                break;
        }

        SmallVector<AstNodeRef> children;
        node.collectChildrenFromAst(children, sema.ast());
        for (const AstNodeRef childRef : children)
            collectInlineArgumentReads(sema, childRef, outReads);
    }

    // What running a body can do before, or instead of, reading a parameter.
    struct InlineBodyEffects
    {
        bool writes   = false; // it may change storage an argument was read from
        bool branches = false; // it may skip a read, or repeat it
    };

    bool inlineIntrinsicWrites(const TokenId intrinsicId)
    {
        switch (intrinsicId)
        {
            case TokenId::IntrinsicMemCpy:
            case TokenId::IntrinsicMemMove:
            case TokenId::IntrinsicMemSet:
            case TokenId::IntrinsicAtomicAdd:
            case TokenId::IntrinsicAtomicAnd:
            case TokenId::IntrinsicAtomicCmpXchg:
            case TokenId::IntrinsicAtomicOr:
            case TokenId::IntrinsicAtomicSet:
            case TokenId::IntrinsicAtomicXchg:
            case TokenId::IntrinsicAtomicXor:
                return true;
            default:
                return false;
        }
    }

    void collectInlineBodyEffects(const Ast& sourceAst, AstNodeRef nodeRef, InlineBodyEffects& outEffects)
    {
        const Ast* nodeAst = SemaAstLookup::ownerNodeAst(sourceAst, nodeRef);
        if (!nodeAst || (outEffects.writes && outEffects.branches))
            return;

        const AstNode& node = nodeAst->node(nodeRef);
        switch (node.id())
        {
            case AstNodeId::CallExpr:
            case AstNodeId::AssignStmt:
            case AstNodeId::IntrinsicInit:
            case AstNodeId::IntrinsicDrop:
            case AstNodeId::IntrinsicPostCopy:
            case AstNodeId::IntrinsicPostMove:
            case AstNodeId::CompilerInject:
                outEffects.writes = true;
                break;

            case AstNodeId::IntrinsicCall:
                outEffects.writes |= inlineIntrinsicWrites(node.cast<AstIntrinsicCall>().intrinsicId);
                break;

            case AstNodeId::IntrinsicCallExpr:
                outEffects.writes |= inlineIntrinsicWrites(node.cast<AstIntrinsicCallExpr>().intrinsicId);
                break;

            case AstNodeId::ConditionalExpr:
            case AstNodeId::NullCoalescingExpr:
            case AstNodeId::LogicalExpr:
            case AstNodeId::IfStmt:
            case AstNodeId::ForStmt:
            case AstNodeId::ForCStyleStmt:
            case AstNodeId::ForeachStmt:
            case AstNodeId::WhileStmt:
            case AstNodeId::SwitchStmt:
            case AstNodeId::DeferStmt:
                outEffects.branches = true;
                break;

            default:
                break;
        }

        SmallVector<AstNodeRef> children;
        collectInlineAnalysisChildren(sourceAst, node, children);
        for (const AstNodeRef childRef : children)
            collectInlineBodyEffects(sourceAst, childRef, outEffects);
    }

    // The callee side of an expansion: what every binding is classified against.
    struct InlineBindingContext
    {
        const SymbolFunction*            fn        = nullptr;
        const Ast*                       sourceAst = nullptr;
        const AstFunctionDecl*           decl      = nullptr;
        InlineBodyIdentifiers            identifiers;
        std::optional<InlineBindingUses> uses;
        bool                             isOrdinaryInline = false;
        std::optional<bool>              stableArrayArguments;
        bool                             requiresReturnedArrayElement = false;
        InlineBodyEffects                effects;
        uint32_t                         callingArguments = 0; // arguments whose evaluation runs a call
        uint32_t                         readingArguments = 0; // arguments that read changeable storage
    };

    void insertIdentifiers(RefSet<IdentifierRef>& outSet, const SmallVector<IdentifierRef>& identifiers)
    {
        for (const IdentifierRef idRef : identifiers)
            outSet.insert(idRef);
    }

    void collectInlineBodyIdentifiers(Sema& sema, const Ast& sourceAst, AstNodeRef bodyRef, InlineBodyIdentifiers& outIdentifiers)
    {
        SmallVector<IdentifierRef> identifiers;
        collectInlineLocalIdentifiers(sema, sourceAst, bodyRef, identifiers);
        insertIdentifiers(outIdentifiers.locals, identifiers);

        identifiers.clear();
        collectInlineClosureCaptureIdentifiers(sema, sourceAst, bodyRef, identifiers, false);
        // By-reference captures are a subset: an empty full scan needs no second walk.
        if (identifiers.empty())
            return;
        insertIdentifiers(outIdentifiers.captured, identifiers);

        identifiers.clear();
        collectInlineClosureCaptureIdentifiers(sema, sourceAst, bodyRef, identifiers, true);
        insertIdentifiers(outIdentifiers.capturedByRef, identifiers);
    }

    const SymbolVariable* inlineBindingParameter(const SymbolFunction& fn, IdentifierRef idRef)
    {
        for (const SymbolVariable* param : fn.parameters())
        {
            if (param && param->idRef() == idRef)
                return param;
        }

        return nullptr;
    }

    // This initial borrowing boundary excludes user-defined copy/drop behavior,
    // even when a function's explicit statements were classified as pure.
    bool isPlainInlineValue(Sema& sema, TypeRef typeRef)
    {
        if (typeRef.isInvalid())
            return false;
        const TypeInfo& type = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), typeRef);
        if (type.isArray())
            return isPlainInlineValue(sema, type.payloadArrayElemTypeRef());
        return type.isScalarNumeric() || type.isBool() || type.isSimd() || type.isAnyPointer();
    }

    bool canShareInlineArrayArguments(Sema& sema, InlineBindingContext& context, std::span<const SemaClone::ParamBinding> bindings)
    {
        const SymbolFunction& fn = *context.fn;
        if (!context.isOrdinaryInline || !fn.isSemaCompleted())
            return false;
        const bool pureLeaf = fn.isPure() && !context.decl->hasFlag(AstFunctionFlagsE::AutoInlineHasCalls);
        if (!pureLeaf)
        {
            // This expansion already waited for the other AST's body. A
            // declaration in this AST could still be under analysis in another job.
            if (context.sourceAst == &sema.ast() || !fn.writesNothingVisibleWithDeclaredCallees())
                return false;
            context.requiresReturnedArrayElement = true;
        }
        if (fn.returnTypeRef().isInvalid() ||
            (!sema.typeMgr().get(fn.returnTypeRef()).isVoid() && !isPlainInlineValue(sema, fn.returnTypeRef())))
            return false;
        for (const SymbolVariable* local : fn.localVariables())
            if (local && !isPlainInlineValue(sema, local->typeRef()))
                return false;
        for (const SemaClone::ParamBinding& binding : bindings)
        {
            if (!binding.sourceParam || !isPlainInlineValue(sema, binding.sourceParam->typeRef()))
                return false;
            if (binding.exprRef.isInvalid())
            {
                if (!binding.cstRef.isValid())
                    return false;
                continue;
            }
            // Earlier by-value arguments must also survive evaluation of later
            // arguments. Bare variables and constants cannot mutate their storage;
            // calls, overloaded expressions and conversions keep the snapshot copy.
            if (sema.viewType(binding.exprRef).typeRef() != binding.sourceParam->typeRef())
                return false;
            if (sema.viewConstant(binding.exprRef).hasConstant())
                continue;
            if (!sema.node(binding.exprRef).is(AstNodeId::Identifier) || !sema.isLValue(binding.exprRef))
                return false;
        }
        return true;
    }

    // Why a binding cannot be substituted into the cloned body as it stands, and what
    // shape the prefix `let` that replaces it must take.
    struct InlineBindingMaterialization
    {
        bool borrowedValue    = false; // indirect value argument: home only its address
        bool required         = false; // a prefix `let` has to be emitted at all
        bool bindsByAddress   = false; // the parameter aliases the caller's storage
        bool homesAddress     = false; // the home holds the argument's ADDRESS, not its value
        bool hasAddressUse    = false; // the body takes the binding's address
        bool needsMutableHome = false; // the body assigns through the binding
        bool capturedByRef    = false; // a closure in the body captures the binding by reference
        bool narrowDependent  = false; // the argument's typing rests on a caller flow proof
        bool forRuntimeSafety = false;
        bool forVariadic      = false;
        bool forAddress       = false;
        bool forNarrowFact    = false;
        bool forNullableType  = false;
        bool forContextLambda = false;
    };

    InlineBindingMaterialization classifyInlineBinding(Sema& sema, const InlineBindingContext& context, const SemaClone::ParamBinding& binding, const SymbolVariable& param)
    {
        const TypeInfo& paramType  = param.type(sema.ctx());
        const bool      isCaptured = inlineBindingIsCaptured(binding.idRef, context.identifiers.captured);
        SWC_ASSERT(!paramType.isCodeBlock());

        const InlineBindingUse* found = binding.idRef.isValid() ? context.uses->find(binding.idRef.get()) : nullptr;
        const InlineBindingUse  use   = found ? *found : InlineBindingUse{};

        InlineBindingMaterialization mat;
        mat.capturedByRef = inlineBindingIsCaptured(binding.idRef, context.identifiers.capturedByRef);
        // A non-null pointer parameter binds by address exactly like a reference did:
        // its binding aliases the caller's storage and must not be re-homed.
        mat.bindsByAddress = paramType.isReferenceOrNonNullValuePointer();
        // A buffer projection exposes element storage. A synthetic 'let' must not
        // make a mutable slice or array parameter's buffer const.
        mat.hasAddressUse = use.address || (use.buffer && paramType.isArrayOrSlice());
        // A non-null pointer parameter CAN bind a flow-narrowed nullable argument. A
        // by-address binding is pinned in place with a typed cast instead of being
        // re-homed into a local.
        mat.narrowDependent = context.isOrdinaryInline && !isCaptured && !paramType.isAnyVariadic() &&
                              inlineBindingDependsOnNarrowFact(sema, binding.exprRef);

        // The call passed the argument's ADDRESS implicitly (a UFCS receiver, a castless
        // 'me'): the bound expression types as the pointee, and any use that consumes the
        // pointer level itself needs that address restored.
        const bool bindsPointeeByAddress = mat.bindsByAddress && param.typeRef().isValid() && inlineBindingSourceTypesAsPointee(sema, binding.exprRef);

        // A macro or mixin receiver becomes a frame binding var that later names the
        // receiver standalone (auto-member elision, `with` ranking). Only a variable that
        // resolves standalone at codegen can play that role; any other receiver expression
        // - a member chain, an indexed element - is homed into a prefix `let` holding the
        // receiver's address, exactly as the reference world homed its cast-wrapped
        // receivers.
        bool needsStandaloneHome = false;
        if (!context.isOrdinaryInline && !isCaptured && mat.bindsByAddress && param.typeRef().isValid() &&
            param.idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me))
        {
            const Symbol* boundSym = sema.viewSymbol(binding.exprRef).sym();
            needsStandaloneHome    = !(boundSym && boundSym->isVariable() && SemaHelpers::bindingSymbolResolvesStandalone(sema, boundSym->cast<SymbolVariable>()));
        }

        // A castless by-address binding types as its pointee, so its home holds the
        // argument's ADDRESS (see makeInlineAddressHome). This holds for 'me' and for any
        // pointer parameter fed by an implicit UFCS address alike.
        mat.homesAddress = needsStandaloneHome || (!isCaptured && bindsPointeeByAddress);

        // An RVALUE receiver must be homed as a materialized binding: bound in place, its
        // temporary registers its drop inside the callee's cloned body, where the statement
        // boundary sits before the enclosing expression has consumed the receiver (its
        // elided uses do not count as 'me' identifier uses, so the repeated-rvalue rule
        // does not see it). The reference world's cast-wrapped receiver always went through
        // materialization; this restores that route.
        const bool forReceiverHome = mat.homesAddress && !isCaptured && !sema.isLValue(binding.exprRef) && !sema.viewConstant(binding.exprRef).hasConstant();

        mat.forRuntimeSafety = !isCaptured && context.fn->attributes().hasRuntimeSafetyOverrides() && !mat.bindsByAddress && !paramType.isAnyVariadic();
        mat.forVariadic      = !isCaptured && forceMaterializeInlineVariadicBinding(binding, paramType, use);
        mat.forAddress       = !isCaptured && mat.hasAddressUse && (!mat.bindsByAddress || !sema.isLValue(binding.exprRef));
        // A pointer parameter fed by a narrowed nullable pointer binds a value, not a place: its
        // home pins the non-null parameter type while the caller's fact is still live.
        const bool narrowedPointer = mat.narrowDependent && paramType.isNonNullValuePointer() && !bindsPointeeByAddress;
        mat.forNarrowFact          = mat.narrowDependent && (!mat.bindsByAddress || narrowedPointer);
        mat.forContextLambda       = isInlineContextualLambdaArg(sema, binding.exprRef);
        // A nullable parameter needs storage on which its body can record a narrowing
        // fact. Look through argument casts: a nullable cast of a non-null variable
        // still names storage whose declaration cannot carry that fact. A constant
        // has no such storage either, even when its expression retains a symbol.
        if (context.isOrdinaryInline && !isCaptured && paramType.isNullable() && binding.exprRef.isValid())
        {
            const TypeRef sourceTypeRef = sema.viewType(binding.exprRef).typeRef();
            if (paramType.isValuePointer())
            {
                // A by-value nullable pointer is read at the call site. Only a direct
                // immutable local of the declared type can replace that snapshot.
                const Symbol* source      = sema.viewSymbol(binding.exprRef).singleSymbol();
                const bool    stableLocal = sema.node(binding.exprRef).is(AstNodeId::Identifier) && source &&
                                         source->isLetVariable() && source->cast<SymbolVariable>().hasExtraFlag(SymbolVariableFlagsE::FunctionLocal);
                mat.forNullableType = sourceTypeRef != param.typeRef() || !stableLocal || use.mutableUse || sema.viewConstant(binding.exprRef).hasConstant();
            }
            else if (sourceTypeRef.isValid())
            {
                const TypeInfo& sourceType       = sema.typeMgr().get(sourceTypeRef);
                const bool      sourceIsNullable = sourceType.isNullable();
                const bool      isConstant       = sourceIsNullable && sema.viewConstant(binding.exprRef).hasConstant();
                mat.forNullableType              = !sourceIsNullable || isConstant;

                const AstCastExpr* explicitCast = sema.node(binding.exprRef).safeCast<AstCastExpr>();
                if (sourceIsNullable && explicitCast && explicitCast->hasFlag(AstCastExprFlagsE::Explicit))
                {
                    SmallVector4<const Symbol*> sourcePath;
                    const bool                  hasSourcePath      = SemaHelpers::extractNarrowPath(sema, binding.exprRef, sourcePath);
                    const bool                  hasNullableStorage = hasSourcePath && sourcePath.back()->typeRef().isValid() && sema.typeMgr().get(sourcePath.back()->typeRef()).isNullable();
                    mat.forNullableType                            = !hasNullableStorage || isConstant;
                }
            }
        }

        // A reference or proven stable plain array can survive indexed/foreach
        // reads directly; other by-value uses retain their snapshot home.
        const bool canBindReferenceDirectly = mat.bindsByAddress && inlineBindingExprIsDirectStableLValue(sema, binding.exprRef);

        bool canShareArrayDirectly = paramType.isArray() && context.stableArrayArguments.value_or(false) &&
                                     !use.mutableUse && !use.address && !use.buffer && !isCaptured &&
                                     inlineBindingExprIsDirectStableLValue(sema, binding.exprRef);
        if (canShareArrayDirectly && context.requiresReturnedArrayElement)
        {
            // The body and its calls cannot change the storage. The new non-leaf
            // case reads an element directly as a numeric result, so no call can
            // observe the identity of the snapshot or take an element's address.
            const TypeRef elementTypeRef = paramType.payloadArrayElemTypeRef();
            canShareArrayDirectly        = !use.otherThanReturnedElement && elementTypeRef == context.fn->returnTypeRef() &&
                                    sema.typeMgr().get(elementTypeRef).isScalarNumeric();
        }

        // A call evaluates every argument once, in order, before it enters the callee. A read
        // left in the body would see what the body, or a later argument, has written since,
        // and a call left there could run late, or not at all.
        bool forEvaluationOrder = false;
        if (context.isOrdinaryInline && !isCaptured && !paramType.isArray() && !paramType.isAnyVariadic() &&
            !paramType.isReference() && !bindsPointeeByAddress)
        {
            InlineArgumentReads reads;
            collectInlineArgumentReads(sema, binding.exprRef, reads);
            const bool otherCalls = context.callingArguments > (reads.calls ? 1U : 0U);
            const bool otherReads = context.readingArguments > 1;
            forEvaluationOrder    = (reads.storage && (context.effects.writes || otherCalls)) ||
                                 (reads.calls && (context.effects.branches || otherReads || !use.count));
        }

        const bool forced = needsStandaloneHome ||
                            forEvaluationOrder ||
                            forReceiverHome ||
                            mat.forRuntimeSafety ||
                            mat.forVariadic ||
                            mat.forAddress ||
                            mat.forNarrowFact ||
                            mat.forNullableType ||
                            mat.forContextLambda ||
                            (!isCaptured && binding.forceMaterialize && !paramType.isAnyVariadic()) ||
                            (!isCaptured && !canBindReferenceDirectly && !canShareArrayDirectly && use.indexOrFor) ||
                            (!isCaptured && inlineBindingNeedsRepeatedRValueMaterialization(sema, binding, use)) ||
                            (!isCaptured && inlineBindingNeedsRepeatedLValueMaterialization(sema, binding, use)) ||
                            (!isCaptured && bindsPointeeByAddress && use.pointerLevel);

        const TypeInfo& valueType      = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), param.typeRef());
        const bool      valueAggregate = valueType.isStructOrAggregateStruct() || valueType.isStringOrSlice() || valueType.isInterface() || valueType.isAny() || valueType.isLambdaClosure();
        if (context.isOrdinaryInline && valueAggregate)
        {
            const auto abi = ABITypeNormalize::normalize(sema.ctx(), CallConv::get(context.fn->callConvKind()), paramType, ABITypeNormalize::Usage::Argument);

            // A value the language refuses to copy has no local copy to make: the body reads the
            // caller's storage through the same address home an indirect argument gets, whatever
            // register image the ABI would pass it in.
            const bool cannotCopy = !TypeGen::lifecycleFlagsOfTypeRef(sema.ctx(), param.typeRef()).canCopy;
            mat.borrowedValue     = (abi.isIndirect || cannotCopy) && context.fn->callConvKind() == CallConvKind::Swag;
        }
        if (mat.borrowedValue)
            mat.homesAddress = true;
        mat.required = mat.borrowedValue || forced || isCaptured || inlineBindingNeedsMaterialization(sema, binding.exprRef, context.identifiers.locals);
        if (mat.required)
            mat.needsMutableHome = use.mutableUse;
        return mat;
    }

    // Emit the prefix `let` that homes the argument, and rebind the binding to it.
    Result emitInlineBindingHome(Sema& sema, const InlineBindingContext& context, SmallVector<AstNodeRef>& outStatements, SemaClone::ParamBinding& ioBinding, const SymbolVariable& param, const InlineBindingMaterialization& mat)
    {
        const TypeInfo& paramType        = param.type(sema.ctx());
        const TokenRef  paramNameRef     = materializedInlineBindingTokRef(sema, param, ioBinding.exprRef);
        const bool      contextualLambda = isInlineContextualLambdaArg(sema, ioBinding.exprRef);

        // An array passed as a slice gets a header built for this call alone: no other code can
        // name, let alone write, the storage the parameter borrows.
        // The argument already carries its conversion to the parameter: read the type under it.
        AstNodeRef argSourceRef = ioBinding.exprRef;
        while (sema.node(argSourceRef).is(AstNodeId::CastExpr))
            argSourceRef = sema.node(argSourceRef).cast<AstCastExpr>().nodeExprRef;
        const TypeRef argTypeRef         = SemaNodeView(sema, argSourceRef, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
        const bool    borrowsFreshHeader = mat.borrowedValue && argTypeRef.isValid() &&
                                        sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), argTypeRef).isArray() &&
                                        sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), param.typeRef()).isSlice();
        AstNodeRef clonedInitRef = SemaClone::cloneDetachedExpr(sema, ioBinding.exprRef);
        if (clonedInitRef.isInvalid())
            return Result::Error;
        setInlineInitializerCallerContext(sema, clonedInitRef);

        // Every cast below wraps the detached clone, never the caller's expression.
        if (mat.homesAddress)
        {
            TypeRef homeSourceTypeRef = sema.viewType(ioBinding.exprRef).typeRef();
            if (mat.borrowedValue)
            {
                // Materialize conversions before taking the address. In particular, null
                // needs a full nullable descriptor, and an array needs a slice header.
                clonedInitRef     = Cast::createCastNode(sema, param.typeRef(), clonedInitRef);
                homeSourceTypeRef = param.typeRef();
            }
            const bool    attachStorage = !sema.isLValue(ioBinding.exprRef) && homeSourceTypeRef.isValid();
            const TypeRef homeType      = mat.borrowedValue ? sema.typeMgr().addType(TypeInfo::makeBlockPointer(param.typeRef())) : param.typeRef();
            SWC_RESULT(makeInlineAddressHome(sema, clonedInitRef, homeType, homeSourceTypeRef, attachStorage));
        }
        // The home initializer re-runs sema inside the inline frame, where the caller's
        // flow proofs are gone. The call site already validated the argument against the
        // parameter, so pin the parameter's declared non-null pointer type onto the clone:
        // a proof carried by a narrowing fact or by a `with` binding's narrowed base cannot
        // be re-derived from bare syntax.
        else if (paramType.isNonNullValuePointer() && param.typeRef().isValid())
        {
            clonedInitRef = Cast::createCastNode(sema, param.typeRef(), clonedInitRef);
        }

        auto [declRef, declPtr] = sema.ast().makeNode<AstNodeId::SingleVarDecl>(paramNameRef);

        // A by-value parameter is a mutable local of the callee, so a home whose address
        // the body takes must be a 'var': a 'let' home would answer 'const *T' where the
        // parameter answered '*T'.
        const bool materializedAsLet = !mat.forRuntimeSafety && !mat.needsMutableHome && !(mat.hasAddressUse && !mat.bindsByAddress) && !mat.capturedByRef;
        declPtr->flags()             = materializedAsLet ? AstVarDeclFlagsE::Let : AstVarDeclFlagsE::Zero;
        declPtr->tokNameRef          = paramNameRef;

        if (mat.forAddress && paramType.isReference())
        {
            declPtr->nodeTypeRef = makeInlineMaterializedTypeNode(sema, paramNameRef, paramType.payloadTypeRef());
        }
        // A narrow-fact materialization is pinned to the PARAMETER type: the binding exists
        // precisely because its value was proven non-null by flow narrowing at the call site
        // (inlineBindingDependsOnNarrowFact). Inferring the `let` type from the un-narrowed
        // argument would relabel it 'nullable' inside the callee body, where the parameter is
        // non-null - a false use-site nullability error. A block-pointer parameter likewise
        // must not be inferred as a single-value pointer from `&array[0]`. Pinning to the
        // parameter type preserves the conversion validated at the call site.
        else if (!mat.homesAddress && !paramType.isAnyVariadic() &&
                 (mat.forRuntimeSafety || mat.forNarrowFact || mat.forNullableType || paramType.isBlockPointer() ||
                  isInlineCoercibleLiteralArg(sema.node(ioBinding.exprRef)) || contextualLambda || SemaHelpers::canUseContextualBinding(sema, ioBinding.exprRef)))
        {
            AstNodeRef materializedTypeRef = AstNodeRef::invalid();

            // A synthesized receiver has no declaration to clone a type node from. Parameters
            // declared together ('a, b: T') share the type node of their declaration.
            const AstNode* paramDecl    = param.decl();
            AstNodeRef     declaredType = AstNodeRef::invalid();
            if (const auto* single = paramDecl ? paramDecl->safeCast<AstSingleVarDecl>() : nullptr)
                declaredType = single->nodeTypeRef;
            else if (const auto* multi = paramDecl ? paramDecl->safeCast<AstMultiVarDecl>() : nullptr)
                declaredType = multi->nodeTypeRef;
            if (declaredType.isValid())
            {
                // The parameter belongs to the declaration read through 'context.sourceAst'.
                SWC_ASSERT(context.sourceAst && context.sourceAst->tryFindNodeRef(paramDecl).isValid());
                const SemaClone::CloneContext noBindingsSource{std::span<const SemaClone::ParamBinding>{}, std::span<const SemaClone::NodeReplacement>{}, false, context.sourceAst};
                materializedTypeRef = SemaClone::cloneAst(sema, declaredType, noBindingsSource);
            }

            if (materializedTypeRef.isInvalid())
            {
                if (contextualLambda)
                    declPtr->nodeTypeRef = makeInlineMaterializedTypeNode(sema, paramNameRef, param.typeRef());
                else
                    clonedInitRef = Cast::createCastNode(sema, param.typeRef(), clonedInitRef);
            }
            else
                declPtr->nodeTypeRef = materializedTypeRef;
        }

        declPtr->nodeInitRef            = clonedInitRef;
        SymbolVariable* materializedSym = makeMaterializedInlineBindingSymbol(sema, param, paramNameRef, *declPtr, materializedAsLet);
        sema.setSymbol(declRef, materializedSym);
        outStatements.push_back(declRef);

        // The home is synthetic storage. Every cloned read names its use in the
        // callee body, regardless of why the argument needed a home.
        ioBinding.exprRef = makeMaterializedInlineBindingUse(sema, paramNameRef, *materializedSym);
        if (mat.borrowedValue)
        {
            auto [loadRef, load]   = sema.ast().makeNode<AstNodeId::IndexExpr>(paramNameRef);
            load->nodeExprRef      = ioBinding.exprRef;
            auto [indexRef, index] = sema.ast().makeNode<AstNodeId::Identifier>(paramNameRef);
            index->addFlag(AstIdentifierFlagsE::ConstantBinding);
            sema.setType(indexRef, sema.typeMgr().typeU64());
            sema.setConstant(indexRef, sema.cstMgr().addConstant(sema.ctx(), ConstantValue::makeIntSized<uint64_t>(sema.ctx(), 0)));
            sema.setIsValue(*index);
            load->nodeArgRef = indexRef;
            // Keep a distinct semantic identity for the value, separate from its address
            // home. Flow narrowing uses the declared value type and must not narrow the
            // implementation pointer or conflate two expansions of the same parameter.
            auto* valueIdentity = Symbol::make<SymbolVariable>(sema.ctx(), load, paramNameRef, SemaHelpers::getUniqueIdentifier(sema, "__inline_value"), sema.frame().flagsForCurrentAccess());
            valueIdentity->setTypeRef(param.typeRef());
            valueIdentity->addExtraFlag(SymbolVariableFlagsE::Let);
            auto* valuePayload     = sema.compiler().allocate<InlineValueBorrowSemaPayload>();
            valuePayload->identity = valueIdentity;
            sema.setSemaPayload(loadRef, valuePayload);
            ioBinding.exprRef                 = loadRef;
            ioBinding.valueBorrowHomeRef      = declRef;
            ioBinding.valueBorrowFreshStorage = borrowsFreshHeader;
        }
        ioBinding.preserveUseCodeRef = true;
        ioBinding.mutableHomeUse     = context.isOrdinaryInline && !materializedAsLet && !mat.homesAddress;
        if (!mat.forVariadic)
            ioBinding.typeRef = TypeRef::invalid();
        return Result::Continue;
    }

    Result materializeInlineBindings(Sema& sema, const SymbolFunction& fn, const Ast& sourceAst, const AstFunctionDecl& decl, SmallVector<SemaClone::ParamBinding>& ioBindings, SmallVector<AstNodeRef>& outStatements, bool isOrdinaryInline)
    {
        if (ioBindings.empty())
            return Result::Continue;

        InlineBindingContext context{&fn, &sourceAst, &decl, {}, {}, isOrdinaryInline};
        collectInlineBodyIdentifiers(sema, sourceAst, decl.nodeBodyRef, context.identifiers);

        SmallVector<SemaClone::ParamBinding> remainingBindings;
        remainingBindings.reserve(ioBindings.size());
        for (SemaClone::ParamBinding& binding : ioBindings)
        {
            if (!binding.exprRef.isValid())
            {
                remainingBindings.push_back(binding);
                continue;
            }

            // A binding naming no parameter of this function is dropped: nothing in the
            // cloned body can refer to it.
            const SymbolVariable* param = inlineBindingParameter(fn, binding.idRef);
            if (!param)
                continue;

            // A '#code' parameter is injected where the body asks for it, never homed.
            const TypeInfo& paramType = param->type(sema.ctx());
            if (paramType.isCodeBlock())
            {
                remainingBindings.push_back(binding);
                continue;
            }

            // Code-only expansions need no usage scan. Before the first argument home,
            // gather the body's syntax facts once for all bindings that may need one.
            if (!context.uses)
            {
                context.uses.emplace();
                for (const SemaClone::ParamBinding& candidate : ioBindings)
                {
                    if (candidate.idRef.isValid() && candidate.exprRef.isValid())
                        context.uses->getOrInsert(candidate.idRef.get());
                }
                collectInlineBindingUses(sema, *context.uses, sourceAst, decl.nodeBodyRef);
                if (isOrdinaryInline)
                {
                    collectInlineBodyEffects(sourceAst, decl.nodeBodyRef, context.effects);
                    for (const SemaClone::ParamBinding& candidate : ioBindings)
                    {
                        InlineArgumentReads reads;
                        collectInlineArgumentReads(sema, candidate.exprRef, reads);
                        context.callingArguments += reads.calls;
                        context.readingArguments += reads.storage;
                    }
                }
            }

            if (paramType.isArray() && !context.stableArrayArguments)
                context.stableArrayArguments = canShareInlineArrayArguments(sema, context, ioBindings.span());

            const InlineBindingMaterialization mat = classifyInlineBinding(sema, context, binding, *param);
            if (!mat.required)
            {
                // Pin the parameter's non-null pointer type onto a by-address binding whose
                // argument was proven by flow narrowing: the clone must not re-type it
                // 'nullable'. The cast wraps a detached clone, never the caller's expression.
                if (mat.narrowDependent && mat.bindsByAddress && param->typeRef().isValid())
                {
                    const AstNodeRef detachedRef = SemaClone::cloneDetachedExpr(sema, binding.exprRef);
                    if (detachedRef.isValid())
                        binding.exprRef = Cast::createCastNode(sema, param->typeRef(), detachedRef);
                }
                remainingBindings.push_back(binding);
                continue;
            }

            SWC_RESULT(emitInlineBindingHome(sema, context, outStatements, binding, *param, mat));
            remainingBindings.push_back(binding);
        }

        ioBindings = std::move(remainingBindings);
        return Result::Continue;
    }

    template<AstNodeId BLOCK_ID>
    AstNodeRef bodyRefForInline(Sema& sema, const AstFunctionDecl& decl, const SemaClone::CloneContext& cloneContext, std::span<const AstNodeRef> prefixStatements)
    {
        if (decl.hasFlag(AstFunctionFlagsE::Short))
        {
            const AstNodeRef shortBodyRef = makeBodyFromShort<BLOCK_ID>(sema, decl, cloneContext);
            if (shortBodyRef.isInvalid())
                return AstNodeRef::invalid();
            return buildInlineRoot(sema, decl, BLOCK_ID, prefixStatements, shortBodyRef);
        }

        if (decl.nodeBodyRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNodeRef clonedBodyRef = SemaClone::cloneAst(sema, decl.nodeBodyRef, cloneContext);
        if (clonedBodyRef.isInvalid())
            return AstNodeRef::invalid();

        return buildInlineRoot(sema, decl, BLOCK_ID, prefixStatements, clonedBodyRef);
    }

    void setInlinePayloadRecursive(Sema& sema, AstNodeRef nodeRef, SemaInlinePayload* inlinePayload)
    {
        if (nodeRef.isInvalid())
            return;

        // An override roots a caller-owned argument subtree inside this inline body. Assigning the
        // callee payload to its descendants would outrank that ancestor override during the visit.
        if (sema.inlineContextOverride<SemaInlineContextOverride>(nodeRef))
            return;

        sema.setInlinePayload(nodeRef, inlinePayload);

        SmallVector<AstNodeRef> children;
        sema.node(nodeRef).collectChildrenFromAst(children, sema.ast());
        for (const AstNodeRef childRef : children)
            setInlinePayloadRecursive(sema, childRef, inlinePayload);
    }

    void collectInlineLocalFunctionDecls(Sema& sema, AstNodeRef nodeRef, SmallVector<AstNodeRef>& outFunctionRefs)
    {
        if (nodeRef.isInvalid())
            return;

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::FunctionDecl))
        {
            outFunctionRefs.push_back(nodeRef);
            return;
        }

        if (node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
            return;

        // '#code' values are not injected yet: a macro body referencing its code
        // parameter several times (one '#inject' per '#if' branch) embeds several
        // copies of the caller's code. Their local functions are declared when the
        // surviving '#inject' clones the code for real, not here.
        if (node.is(AstNodeId::CompilerCodeBlock) || node.is(AstNodeId::CompilerCodeExpr))
            return;

        SmallVector<AstNodeRef> children;
        node.collectChildrenFromAst(children, sema.ast());
        for (const AstNodeRef childRef : children)
            collectInlineLocalFunctionDecls(sema, childRef, outFunctionRefs);
    }

    Result predeclareInlineLocalFunctions(Sema& sema, AstNodeRef inlineRootRef, SemaInlinePayload& inlinePayload)
    {
        if (inlineRootRef.isInvalid())
            return Result::Continue;

        SmallVector<AstNodeRef> functionRefs;
        collectInlineLocalFunctionDecls(sema, inlineRootRef, functionRefs);
        for (const AstNodeRef childRef : functionRefs)
        {
            const auto* functionDecl = sema.node(childRef).safeCast<AstFunctionDecl>();
            if (!functionDecl)
                continue;

            if (const auto* existingPayload = sema.inlinePayload(childRef))
                SWC_ASSERT(existingPayload == &inlinePayload);
            else
                sema.setInlinePayload(childRef, &inlinePayload);

            if (!sema.viewSymbol(childRef).hasSymbol())
            {
                Sema         declSema(sema.ctx(), sema, childRef, true);
                const Result declResult = declSema.execResult();
                if (declResult != Result::Continue)
                    return declResult;
            }

            if (Symbol* sym = sema.viewSymbol(childRef).sym())
            {
                SemaHelpers::ensureCurrentLocalScopeSymbol(sema, sym);
                if (!sym->isDeclared())
                {
                    sym->registerAttributes(sema);
                    sym->setDeclared(sema.ctx());
                }

                // Mark local functions inside inline macro expansions so the native backend
                // assigns them a unique private symbol name instead of a shared public API
                // name. Without this, the same macro expanded at multiple call sites in
                // different translation units produces functions with identical public
                // symbol names, causing multiply-defined-symbol linker errors.
                if (sym->isFunction())
                    sym->cast<SymbolFunction>().addExtraFlag(SymbolFunctionFlagsE::InlineLocalFunction);
            }

            SWC_RESULT(sema.prepareFunctionSignature(childRef));
        }

        return Result::Continue;
    }

    Result createInlineResultVariable(Sema& sema, AstNodeRef callRef, TypeRef typeRef, SymbolVariable*& outResultVar)
    {
        outResultVar = nullptr;
        if (typeRef.isInvalid() || typeRef == sema.typeMgr().typeVoid())
            return Result::Continue;

        const AstNode&      callNode = sema.node(callRef);
        TaskContext&        ctx      = sema.ctx();
        const SymbolFlags   flags    = sema.frame().flagsForCurrentAccess();
        const IdentifierRef idRef    = SemaHelpers::getUniqueIdentifier(sema, "__inline_result");
        auto*               symVar   = Symbol::make<SymbolVariable>(ctx, &callNode, callNode.tokRef(), idRef, flags);
        symVar->markCompilerTemporary();
        symVar->addExtraFlag(SymbolVariableFlagsE::Initialized);
        symVar->setTypeRef(typeRef);
        symVar->setDeclared(ctx);
        symVar->setTyped(ctx);
        symVar->setSemaCompleted(ctx);

        SWC_RESULT(SemaHelpers::addCurrentFunctionLocalVariable(sema, *symVar, typeRef));

        outResultVar = symVar;
        return Result::Continue;
    }

    Result waitInlineResultTypeIfNeeded(Sema& sema, AstNodeRef callRef, TypeRef returnTypeRef)
    {
        if (returnTypeRef.isInvalid() || returnTypeRef == sema.typeMgr().typeVoid())
            return Result::Continue;

        if (!sema.isCurrentFunction())
            return Result::Continue;

        const TypeInfo& resultType = sema.typeMgr().get(returnTypeRef);
        return sema.waitSemaCompleted(&resultType, callRef);
    }

    Result finalizeInlineBlock(Sema& sema, AstNodeRef inlineRootRef, const SemaInlinePayload& payload)
    {
        SWC_ASSERT(inlineRootRef.isValid());
        SWC_ASSERT(payload.returnTypeRef.isValid());
        sema.setType(inlineRootRef, payload.returnTypeRef);
        const TypeInfo& returnType = sema.typeMgr().get(payload.returnTypeRef);
        if (!returnType.isVoid())
        {
            sema.setIsValue(inlineRootRef);
            if (returnType.isReference())
                sema.setIsLValue(inlineRootRef);
        }

        if (!returnType.isVoid())
        {
            ConstantRef cstRef = ConstantRef::invalid();
            if (tryGetSimpleInlineConstant(sema, inlineRootRef, cstRef))
            {
                normalizeInlineConstantType(sema, cstRef, payload.returnTypeRef);
                sema.setFoldedTypedConst(inlineRootRef);
                sema.setConstant(inlineRootRef, cstRef);
                sema.setFoldedTypedConst(payload.callRef);
                sema.setConstant(payload.callRef, cstRef);
            }
        }

        return Result::Continue;
    }

    Result createVariadicInlineExpression(Sema& sema, AstNodeRef callRef, InlineVariadicBinding& variadicBinding, AstNodeRef& outExprRef, TypeRef& outExprTypeRef)
    {
        outExprRef                      = AstNodeRef::invalid();
        outExprTypeRef                  = TypeRef::invalid();
        variadicBinding.allArgsConstant = false;
        if (!variadicBinding.param)
            return Result::Continue;
        if (variadicBinding.argRefs.empty())
            return Result::Continue;

        TypeRef targetElemTypeRef = TypeRef::invalid();
        if (variadicBinding.untypedVariadic)
            targetElemTypeRef = sema.typeMgr().typeAny();
        else
            targetElemTypeRef = variadicBinding.param->type(sema.ctx()).payloadTypeRef();

        if (targetElemTypeRef.isInvalid())
            return Result::Continue;

        const SemaClone::CloneContext noBindings{std::span<const SemaClone::ParamBinding>{}};
        if (!variadicBinding.untypedVariadic && variadicBinding.argRefs.size() == 1)
        {
            const AstNodeRef argRef = bindingValueArgumentRef(sema, variadicBinding.argRefs.front());
            if (argRef.isInvalid())
                return Result::Continue;

            const TypeRef argTypeRef = sema.viewType(argRef).typeRef();
            if (argTypeRef.isValid())
            {
                const TypeInfo& argType = sema.typeMgr().get(argTypeRef);
                if (argType.isTypedVariadic() && argType.payloadTypeRef() == targetElemTypeRef)
                {
                    // Preserve resolved symbols so the code gen can resolve the caller variable
                    // directly instead of relying on the implicit-cast substitute chain, which
                    // can cycle when copyImplicitCastSubstitute wraps the identifier back in itself.
                    outExprRef = SemaClone::cloneAstPreservingResolvedIdentifierSymbols(sema, argRef, noBindings);
                    if (outExprRef.isInvalid())
                        return Result::Continue;
                    outExprTypeRef = argTypeRef;
                    return Result::Continue;
                }
            }
        }

        SmallVector<AstNodeRef> clonedValues;
        clonedValues.reserve(variadicBinding.argRefs.size());

        for (const AstNodeRef rawArgRef : variadicBinding.argRefs)
        {
            AstNodeRef argRef = bindingValueArgumentRef(sema, rawArgRef);
            if (argRef.isInvalid())
                return Result::Continue;
            variadicBinding.allArgsConstant = (clonedValues.empty() ? true : variadicBinding.allArgsConstant) && sema.viewConstant(argRef).hasConstant();

            AstNodeRef clonedArgRef = SemaClone::cloneAst(sema, argRef, noBindings);
            if (clonedArgRef.isInvalid())
                return Result::Continue;

            // A captured pack may be cloned without its array's contextual type.
            // Keep real boxing expressions: a type-only pin would label scalar bits
            // as an Any descriptor without constructing its value/type pair.
            const TypeInfo& elementType = sema.typeMgr().get(targetElemTypeRef);
            if (elementType.isAny())
            {
                const AstNode& argument  = sema.node(clonedArgRef);
                auto [typeRef, typeNode] = sema.ast().makeNode<AstNodeId::BuiltinType>(argument.tokRef());
                typeNode->setCodeRef(argument.codeRef());
                typeNode->typeTokenId    = TokenId::TypeAny;
                AstNodeRef targetNodeRef = typeRef;
                if (elementType.isConst() || elementType.isNullable())
                {
                    auto [qualifiedRef, qualifiedNode] = sema.ast().makeNode<AstNodeId::QualifiedType>(argument.tokRef());
                    qualifiedNode->setCodeRef(argument.codeRef());
                    qualifiedNode->nodeTypeRef = typeRef;
                    if (elementType.isConst())
                        qualifiedNode->addFlag(AstQualifiedTypeFlagsE::Const);
                    if (elementType.isNullable())
                        qualifiedNode->addFlag(AstQualifiedTypeFlagsE::Nullable);
                    targetNodeRef = qualifiedRef;
                }
                auto [castRef, castNode] = sema.ast().makeNode<AstNodeId::CastExpr>(argument.tokRef());
                castNode->setCodeRef(argument.codeRef());
                castNode->addFlag(AstCastExprFlagsE::Explicit);
                castNode->nodeTypeRef = targetNodeRef;
                castNode->nodeExprRef = clonedArgRef;
                clonedArgRef          = castRef;
            }

            clonedValues.push_back(clonedArgRef);
        }

        const TokenRef callTokRef = sema.node(callRef).tokRef();

        auto [arrayRef, arrayPtr] = sema.ast().makeNode<AstNodeId::ArrayLiteral>(callTokRef);
        arrayPtr->spanChildrenRef = sema.ast().pushSpan(clonedValues.span());

        const std::array<uint64_t, 1> dims = {clonedValues.size()};
        outExprTypeRef                     = sema.typeMgr().addArrayType(dims, targetElemTypeRef);
        outExprRef                         = arrayRef;
        return Result::Continue;
    }

    Result mapArguments(Sema& sema, bool& outMapped, const InlineArgumentMapContext& context, SmallVector<SemaClone::ParamBinding>& outBindings, InlineVariadicBinding& outVariadic)
    {
        outMapped   = false;
        outVariadic = {};

        SWC_ASSERT(context.fn != nullptr);
        const SymbolFunction& fn     = *context.fn;
        const auto&           params = fn.parameters();
        const auto            args   = context.args;
        if (params.empty())
        {
            outMapped = !context.ufcsArg.isValid() && args.empty();
            return Result::Continue;
        }

        const TypeInfo& lastParamType  = params.back()->type(sema.ctx());
        const bool      hasAnyVariadic = lastParamType.isAnyVariadic();
        const size_t    numFixed       = hasAnyVariadic ? params.size() - 1 : params.size();

        if (hasAnyVariadic)
        {
            outVariadic.param           = params.back();
            outVariadic.untypedVariadic = lastParamType.isVariadic();
        }

        std::vector<SemaClone::ParamBinding> bound(numFixed);
        size_t                               nextParam = 0;

        if (context.ufcsArg.isValid())
        {
            AstNodeRef ufcsRef = bindingArgumentRef(sema, *params[0], context.ufcsArg);
            if (numFixed > 0)
            {
                // A conversion of an expanded call holds an expansion that belongs to its place.
                // Bind the call again, as any other argument does.
                if (sema.node(ufcsRef).is(AstNodeId::CastExpr) && !params[0]->type(sema.ctx()).isReference())
                {
                    const AstNodeRef inlinedSourceRef = castInlinedValueSourceRef(sema, ufcsRef);
                    if (inlinedSourceRef.isValid() && params[0]->typeRef().isValid())
                        ufcsRef = Cast::createCastNode(sema, params[0]->typeRef(), inlinedSourceRef);
                }

                assignInlineBindingExpr(sema, bound[0], *params[0], ufcsRef);
                // UFCS receivers are consumed through implicit `.member` accesses, so clone-time
                // identifier scans cannot see every use of `me`, and the use counts driving the
                // repeated-binding rules read as zero for a body that only says `.count`. A
                // receiver expression must therefore be free to re-expand on its own: a non-lvalue
                // temporary is not, and neither is anything that calls. `for x in makeIt()` over an
                // `opVisit` macro is the extreme case - the body never names `me`, so the receiver
                // is expanded nowhere and the call is simply never made.
                bound[0].forceMaterialize = !sema.viewConstant(ufcsRef).hasConstant() &&
                                            (!sema.isLValue(ufcsRef) || inlineBindingExprCalls(sema, ufcsRef));
                nextParam = 1;
            }
            else if (hasAnyVariadic)
            {
                outVariadic.argRefs.push_back(ufcsRef);
            }
            else
            {
                return Result::Continue;
            }
        }

        for (size_t argIndex = 0; argIndex < args.size(); ++argIndex)
        {
            const AstNodeRef argRef  = args[argIndex];
            const AstNode&   argNode = sema.node(argRef);
            if (!argNode.is(AstNodeId::NamedArgument))
                continue;

            const auto&         namedArg = argNode.cast<AstNamedArgument>();
            const IdentifierRef idRef    = sema.idMgr().addIdentifier(sema.ctx(), namedArg.codeRef());

            size_t paramIndex = params.size();
            if (!fn.tryGetParameterIndexByName(paramIndex, idRef))
                return Result::Continue;

            AstNodeRef       sourceValueRef = AstNodeRef::invalid();
            const AstNodeRef sourceArgRef   = sourceArgRefAt(context, argIndex, argRef);
            if (sourceArgRef.isValid())
            {
                const AstNode& sourceArgNode = sema.node(sourceArgRef);
                if (sourceArgNode.is(AstNodeId::NamedArgument))
                    sourceValueRef = sourceArgNode.cast<AstNamedArgument>().nodeArgRef;
            }

            AstNodeRef argValueRef = bindingInlineArgumentRef(sema, context, *params[paramIndex], paramIndex, numFixed, namedArg.nodeArgRef, sourceValueRef);
            if (hasAnyVariadic && paramIndex == numFixed)
            {
                outVariadic.argRefs.push_back(argValueRef);
                continue;
            }

            if (paramIndex >= numFixed)
                return Result::Continue;
            if (isBindingAssigned(bound[paramIndex]))
                return Result::Continue;

            assignInlineBindingExpr(sema, bound[paramIndex], *params[paramIndex], argValueRef);
        }

        for (size_t argIndex = 0; argIndex < args.size(); ++argIndex)
        {
            const AstNodeRef argRef       = args[argIndex];
            const AstNodeRef sourceArgRef = sourceArgRefAt(context, argIndex, argRef);
            const AstNode&   argNode      = sema.node(argRef);
            if (argNode.is(AstNodeId::NamedArgument))
                continue;

            if (numFixed &&
                SemaCallArgument::isImplicitTrailingCodeBlockArg(sema, argNode) &&
                params[numFixed - 1]->type(sema.ctx()).isCodeBlock() &&
                !isBindingAssigned(bound[numFixed - 1]))
            {
                const size_t trailingParamIndex = numFixed - 1;
                assignInlineBindingExpr(sema, bound[trailingParamIndex], *params[trailingParamIndex], bindingInlineArgumentRef(sema, context, *params[trailingParamIndex], trailingParamIndex, numFixed, argRef, sourceArgRef));
                continue;
            }

            while (nextParam < numFixed && isBindingAssigned(bound[nextParam]))
                nextParam++;

            AstNodeRef argValueRef = nextParam < numFixed ? bindingInlineArgumentRef(sema, context, *params[nextParam], nextParam, numFixed, argRef, sourceArgRef) : bindingValueArgumentRef(sema, argRef);
            if (nextParam < numFixed)
            {
                assignInlineBindingExpr(sema, bound[nextParam], *params[nextParam], argValueRef);
                nextParam++;
                continue;
            }

            if (hasAnyVariadic)
            {
                outVariadic.argRefs.push_back(argValueRef);
                continue;
            }

            if (nextParam >= numFixed)
                return Result::Continue;
        }

        if (bound.size() != numFixed)
            return Result::Continue;

        for (size_t i = 0; i < numFixed; i++)
        {
            if (!isBindingAssigned(bound[i]))
            {
                const SymbolVariable* param = params[i];
                SWC_ASSERT(param != nullptr);
                if (!param->hasExtraFlag(SymbolVariableFlagsE::Initialized))
                    return Result::Continue;

                bound[i].idRef = param->idRef();
                if (SemaHelpers::isDirectCallerLocationDefault(sema, *param))
                {
                    const SourceCodeRange codeRange = sema.node(context.callRef).codeRangeWithChildren(sema.ctx(), sema.ast());
                    bound[i].typeRef                = param->typeRef();
                    SWC_RESULT(ConstantHelpers::makeSourceCodeLocation(sema, bound[i].cstRef, codeRange, SemaHelpers::currentLocationFunction(sema)));
                }
                else
                {
                    // Use the signature's constant default, as the ordinary call path does.
                    // Cloning its source would resolve names in the caller's scope, where
                    // private cross-module names may not exist. A '#code' parameter is the
                    // exception: its default has no constant payload.
                    const ConstantRef defaultCstRef = param->defaultValueRef();
                    if (defaultCstRef.isValid())
                    {
                        bound[i].typeRef = param->typeRef();
                        bound[i].cstRef  = defaultCstRef;
                    }
                    else
                    {
                        const AstNodeRef defaultArgRef = cloneSourceArgumentToCallerAst(sema, SemaHelpers::defaultArgumentExprRef(*param), context.sourceAst);
                        const AstNodeRef defaultRef    = bindingArgumentRef(sema, *param, defaultArgRef);
                        if (defaultRef.isInvalid())
                            return Result::Continue;

                        assignInlineBindingExpr(sema, bound[i], *param, defaultRef);
                    }
                }
            }

            if (bound[i].idRef.isValid())
                outBindings.push_back(bound[i]);
        }

        outMapped = true;
        return Result::Continue;
    }

    // Auto mode candidate selection. Beyond canInlineCall's structural guards:
    //  - skip generics (cross-Ast generic inlining re-binds generic params in the caller, not
    //    handled here);
    //  - only volunteer same-module callees. A same-module body in another Ast is immutable after
    //    parsing, and tryInlineCall waits for its sema job before cloning it. An imported callee
    //    belongs to another module and remains an explicit-inline contract;
    //  - use the parser's cost/shape verdict to keep code growth in check and reject constructs
    //    whose lexical context the materializer cannot preserve.
    // An aggregate/by-value-struct type whose inline materialization is not yet reliable
    // (struct-typed constant payloads, the `#returntype` placeholder of a struct-returning callee,
    // by-value aggregate parameters). Auto-inline accepts scalar/pointer signatures and borrowed
    // slice parameters; owning aggregate values still need stronger materialization support.
    bool isInlineAggregateType(const TypeInfo& ti)
    {
        return ti.isStructOrArray() || ti.isAggregate() ||
               ti.isAny() || ti.isInterface() || ti.isStringOrSlice() || ti.isFunction();
    }

    // A named struct whose fields are all scalars is a plain value: copying it is a copy of its
    // bytes and it has no drop, so a leaf body can read and build it after inlining as it
    // would scalars.
    bool isAutoInlineScalarStructType(Sema& sema, const TypeInfo& ti)
    {
        if (!ti.isStruct())
            return false;
        // A completed struct has registered every 'impl' and its lifecycle operators, so the
        // answer below cannot change once given.
        const SymbolStruct& st = ti.payloadSymStruct();
        if (!st.isSemaCompleted() || !st.hasConcreteLayout() || st.isGenericRoot() || st.isGenericInstance() || st.isUnion() || st.isTagged() ||
            st.isDynamic() || st.hasDynamicStorage() || st.mayHaveUsingField() || st.requiresExplicitInitialization())
            return false;
        if (st.opDrop() || st.opPostCopy() || st.opPostMove())
            return false;
        if (st.fields().empty())
            return false;
        for (const SymbolVariable* field : st.fields())
        {
            if (!field || !field->typeRef().isValid())
                return false;
            const TypeInfo& fieldType = field->type(sema.ctx());
            if (!fieldType.isInt() && !fieldType.isFloat() && !fieldType.isBool() && !fieldType.isRune())
                return false;
        }
        return true;
    }

    // Reports whether the callee's body declares storage that must exist exactly once.
    //
    // A cross-module callee's declaration belongs to another Ast, which may be under analysis on
    // another thread; the parser's verdict is written before any of that and never changes, so it
    // is the one thing safe to read from here.
    bool declaresStaticStorage(const Sema& sema, const SymbolFunction& fn, InlineFunctionDecl& info)
    {
        if (!resolveInlineFunctionDecl(sema, fn, info))
            return false;
        return info.decl->ownsStaticStorage;
    }

    bool shouldAutoInline(Sema& sema, const SymbolFunction& fn, InlineFunctionDecl& info)
    {
        if (fn.isGenericRoot() || fn.isGenericInstance())
            return false;
        // Everything below reads the callee's SIGNATURE, which a matched call site necessarily
        // has: overload resolution needed the parameter types to get here. The callee's BODY is
        // not consulted at all - the parser already ruled on its shape - so this answer no longer
        // depends on how far the callee's own analysis happens to have progressed.
        if (!fn.isTyped())
            return false;

        // A typed variadic (`T...`) callee packs its trailing call-site args into a typed slice.
        // Auto-inlining it materializes that packing into the caller and drops the per-argument
        // coercion (e.g. a `null` arg to a `*void...` is no longer coerced to `*void`, leaving an
        // un-lowerable `null`-typed constant tuple element). Explicit #[Inline]/macro/mixin callees
        // opt into this deliberately and keep working; the auto heuristic must not volunteer it.
        if (fn.hasVariadicParam())
        {
            const auto& params = fn.parameters();
            if (!params.empty() && params.back()->type(sema.ctx()).isAnyVariadic())
                return false;
        }

        // Keep fallible callees out of automatic selection. Explicit inline calls
        // use the call site's fallible wrapper for failure routing.
        if (fn.isFallible())
            return false;

        if (!resolveInlineFunctionDecl(sema, fn, info))
            return false;
        const AstFunctionDecl* decl    = info.decl;
        const Ast*             declAst = info.declAst;
        if (declAst != &sema.ast())
        {
            const SourceFile* sourceFile = sema.compiler().sourceViewFile(fn);
            if (!sourceFile || sourceFile->moduleNamespace() != &sema.moduleNamespace())
                return false;
        }
        if (decl->nodeBodyRef.isInvalid())
            return false;
        const bool bodyHasCalls = decl->hasFlag(AstFunctionFlagsE::AutoInlineHasCalls);
        const bool repeatedCall = decl->autoInlineRepeatedCall;

        // The large budget is a last-call-to-static bonus: it only applies where this module owns
        // every possible caller and can truly eliminate the remaining call edge. Public helpers
        // may still be called by another module, so they keep only the former small leaf policy.
        if (fn.isPublic() && (bodyHasCalls || decl->autoInlineCost > K_AUTO_INLINE_MAX_BODY_TOKENS))
            return false;

        // Scalar/pointer returns only - see isInlineAggregateType.
        if (fn.returnTypeRef().isValid())
        {
            const TypeInfo& returnType = sema.ctx().typeMgr().get(fn.returnTypeRef());
            if ((bodyHasCalls && !repeatedCall && returnType.isNullable()) ||
                (isInlineAggregateType(returnType) && (bodyHasCalls || !isAutoInlineScalarStructType(sema, returnType))))
                return false;
        }

        for (const SymbolVariable* param : fn.parameters())
        {
            if (!param)
                continue;

            // `me` is the method receiver, not an aggregate value copied into the inline body.
            // Ordinary inline materialization binds its address, including indexed and rvalue
            // receivers. Any implicit body members must resolve to that receiver.
            if (param->idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me))
                continue;

            const TypeInfo& paramType = param->type(sema.ctx());

            // Nullable pointer bindings retain the declared type even when the argument
            // widens from a non-null value. Only a single repeated site earns the
            // nullable exception for a body with calls or an assertion.
            const bool repeatedPointer = repeatedCall && paramType.isAnyPointer();
            // A non-null slice is a borrowed pointer/count descriptor. It does
            // not move or own the elements, and ordinary inline argument homes
            // already preserve its view conversion and single evaluation.
            const bool sliceView = paramType.isSlice() && !paramType.isNullable() &&
                                   !sema.ctx().typeMgr().get(paramType.payloadTypeRef()).isAggregate();
            if (((bodyHasCalls || decl->autoInlineHasNotNull) && paramType.isNullable() && !repeatedPointer) ||
                (isInlineAggregateType(paramType) && !sliceView && (bodyHasCalls || !isAutoInlineScalarStructType(sema, paramType))))
                return false;

            // References to aggregates share the same auto-inline boundary as by-value
            // aggregates. Re-resolving a cloned access against an anonymous aggregate can
            // also race publication of its member-symbol map.
            if (paramType.isReference() && paramType.payloadTypeRef().isValid() &&
                isInlineAggregateType(sema.ctx().typeMgr().get(paramType.payloadTypeRef())))
                return false;
        }

        // Body cost and unsupported constructs (a local function or `#offsetof`) were settled by
        // the parser, on an immutable body. The module-wide parser finalization also applies the
        // single-call-site bonus before any sema job can observe the flag.
        // See AstFunctionFlagsE::AutoInlineBody.
        return decl->hasFlag(AstFunctionFlagsE::AutoInlineBody);
    }

    bool isDynamicInterfaceDispatchCall(Sema& sema, const SymbolFunction& fn, AstNodeRef ufcsArg, std::span<const ResolvedCallArgument> resolvedArgs)
    {
        if (!fn.hasInterfaceMethodSlot())
            return false;

        if (ufcsArg.isValid())
        {
            const SemaNodeView receiverView = sema.viewType(ufcsArg);
            if (receiverView.type() && receiverView.type()->isInterface())
                return true;
        }

        for (const ResolvedCallArgument& arg : resolvedArgs)
            if (arg.passKind == CallArgumentPassKind::InterfaceObject)
                return true;

        return false;
    }

    bool isInsideDefer(const Sema& sema)
    {
        for (uint32_t up = 0;; ++up)
        {
            const AstNodeRef parentRef = sema.visit().parentNodeRef(up);
            if (parentRef.isInvalid())
                return false;
            if (sema.node(parentRef).is(AstNodeId::DeferStmt))
                return true;
        }
    }

}

const SemaInlinePayload* SemaInline::expansionPayload(Sema& sema, AstNodeRef nodeRef)
{
    // Argument coercion can wrap an already-expanded index. The conversion must
    // not hide the expansion from callers that rebuild its original syntax.
    while (const auto* cast = sema.node(nodeRef).safeCast<AstCastExpr>())
    {
        if (cast->hasFlag(AstCastExprFlagsE::Explicit))
            return nullptr;
        nodeRef = cast->nodeExprRef;
    }
    const AstNode& node = sema.node(nodeRef);
    if (const auto* index = node.safeCast<AstIndexExpr>())
        nodeRef = index->nodeExprRef;
    const SemaInlinePayload* payload = sema.inlinePayload(nodeRef);
    return payload && payload->inlineRootRef == nodeRef ? payload : nullptr;
}

bool SemaInline::canInlineCall(Sema& sema, const SymbolFunction& fn, const AstFunctionDecl** outDecl, const Ast** outDeclAst)
{
    if (outDecl)
        *outDecl = nullptr;
    if (outDeclAst)
        *outDeclAst = nullptr;

    // Keep the runtime TLS lookup as a call until native lowering can select
    // the platform's direct slot load, with the function as its slow fallback.
    const IdentifierRef tlsGetValueId = sema.idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::TlsGetValue);
    if (sema.isNativeBuild() && sema.ctx().cmdLine().targetOs == Runtime::TargetOs::Windows &&
        fn.idRef() == tlsGetValueId && sema.compiler().runtimeFunctionSymbol(tlsGetValueId) == &fn)
        return false;

    // Across OS targets these runtime calls bind to compiler-host services in the
    // JIT. Preserve that boundary instead of copying the target's foreign calls
    // into their callers. Native host builds retain their ordinary inline policy.
    if (sema.ctx().cmdLine().targetOs != hostTargetOs())
    {
        using Kind = IdentifierManager::RuntimeFunctionKind;
        for (const auto kind : {Kind::TlsGetPtr, Kind::HostProcessStorage, Kind::HostCurrentThreadId})
            if (sema.compiler().runtimeFunctionSymbol(kind) == &fn)
                return false;
    }

    // Structural guards that hold in every inline mode.
    if (fn.isClosure() || fn.isEmpty() || fn.isForeign())
        return false;
    if (fn.attributes().hasRtFlag(RtAttributeFlagsE::NoInline))
        return false;

    // An untyped (`...`) variadic callee can never be inlined in any mode: there is no materialized
    // arg pack. (A TYPED `T...` variadic is fine for macros/mixins and explicit #[Inline], and is
    // gated out of the AUTO heuristic separately in shouldAutoInline.)
    if (fn.hasVariadicParam())
    {
        const auto& params = fn.parameters();
        if (!params.empty() && params.back()->type(sema.ctx()).isVariadic())
            return false;
    }

    const AttributeList& attributes = fn.attributes();

    // Macros and mixins are not ordinary functions: they must always be expanded, regardless
    // of the inline mode. A macro's `global` is one storage per expansion by construction, which
    // is what splicing means; the guard below is about a function that is CALLED.
    if (attributes.hasMacroOrMixin())
        return true;

    // A body declaring `global` or `tls` owns one storage for the whole program, and inlining
    // clones a body rather than sharing it: each copy would allocate a storage of its own, so a
    // counter kept in a function-local `global` answered 1 at every call site.
    InlineFunctionDecl declInfo;
    if (declaresStaticStorage(sema, fn, declInfo))
        return false;

    const Runtime::BuildCfgBackendInlineMode mode = sema.buildCfgBackend().inlineMode;
    if (mode == Runtime::BuildCfgBackendInlineMode::Never)
        return false;

    // Explicitly tagged functions inline in both MarkedOnly and Auto.
    if (attributes.hasRtFlag(RtAttributeFlagsE::Inline))
    {
        if (outDecl && declInfo.valid)
            *outDecl = declInfo.decl;
        if (outDeclAst && declInfo.valid)
            *outDeclAst = declInfo.declAst;
        return true;
    }

    // Auto additionally lets the compiler pick small, cheap callees.
    if (mode == Runtime::BuildCfgBackendInlineMode::Auto)
    {
        if (!shouldAutoInline(sema, fn, declInfo))
            return false;
        if (outDecl)
            *outDecl = declInfo.decl;
        if (outDeclAst)
            *outDeclAst = declInfo.declAst;
        return true;
    }

    return false;
}

// Runs when the walk enters the expansion root, after tryInlineCall has substituted it for the
// call. A signature that waits pauses this entry only: the resumed walk re-enters the same root and
// retries, keeping the clone and the symbols already declared, so an unresolved name reaches the
// wait checker instead of restarting the whole expansion with fresh symbols.
Result SemaInline::predeclareLocalFunctions(Sema& sema, AstNodeRef nodeRef)
{
    SemaInlinePayload* inlinePayload = sema.inlinePayload(nodeRef);
    if (!inlinePayload || inlinePayload->inlineRootRef != nodeRef)
        return Result::Continue;
    return predeclareInlineLocalFunctions(sema, nodeRef, *inlinePayload);
}

Result SemaInline::tryInlineCall(Sema& sema, AstNodeRef callRef, const SymbolFunction& fn, std::span<AstNodeRef> args, AstNodeRef ufcsArg, std::span<AstNodeRef> sourceArgs)
{
    if (sema.hasSubstitute(callRef))
        return Result::Continue;
    if (isInlineRecursion(sema, fn))
        return Result::Continue;
    const AstFunctionDecl* decl    = nullptr;
    const Ast*             declAst = nullptr;
    if (!canInlineCall(sema, fn, &decl, &declAst))
        return Result::Continue;

    SmallVector<ResolvedCallArgument> resolvedArgs;
    sema.appendResolvedCallArguments(callRef, resolvedArgs);
    if (isDynamicInterfaceDispatchCall(sema, fn, ufcsArg, resolvedArgs.span()))
        return Result::Continue;

    // Overload resolution can select the regular call shape for a symbol reached through
    // member syntax. In that case the written arguments already include parameter zero; the
    // syntactic receiver is not part of the resolved call. The inline mapper cannot replay that
    // shape as a method body, whose implicit member accesses still require the real receiver.
    // Keep an ordinary function call instead of shifting every written argument by one.
    if (ufcsArg.isValid() &&
        (resolvedArgs.empty() || !resolvedArgs[0].isUfcsReceiver) &&
        !fn.attributes().hasMacroOrMixin())
        return Result::Continue;

    // A flow-proven argument - a nullable-declared place the caller's flow narrowed
    // non-null (a narrowing fact, a `with` binding's narrowed base) - cannot be
    // substituted faithfully: the inlined body re-runs sema with the caller's proofs
    // deliberately dropped, and a re-derivation from bare syntax cannot reconstruct
    // them. The real call validated the argument once and needs no replay, so keep the
    // call. Macros and mixins cannot fall back to a real call and keep their behavior.
    // A method receiver is the exception: it gets a home typed as `me`, initialized in
    // the caller's frame where the proof still holds (materializeInlineReceiverBinding).
    bool narrowedReceiver = false;
    if (!fn.attributes().hasMacroOrMixin())
    {
        narrowedReceiver             = ufcsArg.isValid() && inlineBindingCarriesFlowProvenNonNull(sema, ufcsArg);
        bool        carriesFlowProof = narrowedReceiver && !hasPointerReceiverParam(sema, fn);
        const auto& params           = fn.parameters();
        for (size_t i = 0; !carriesFlowProof && i < resolvedArgs.size(); ++i)
        {
            const AstNodeRef argRef = resolvedArgs[i].argRef;
            if (resolvedArgs[i].isUfcsReceiver || argRef.isInvalid() || !inlineBindingCarriesFlowProvenNonNull(sema, argRef))
                continue;
            // A non-null pointer parameter fed by a live narrowing fact gets a home typed as the
            // parameter, initialized in the caller's frame (see materializeInlineBinding).
            if (i < params.size() && params[i] && isNonNullValuePointerParam(sema, *params[i]) && inlineBindingDependsOnNarrowFact(sema, argRef))
                continue;
            carriesFlowProof = true;
        }
        if (carriesFlowProof)
            return Result::Continue;
    }

    // A call reached through '?.' is guarded: its receiver's null test must skip the
    // whole call. Inlining replaces the call node itself, so the member access that
    // carries the guard is never lowered and the body runs on a null receiver. The
    // real call keeps the short circuit. Macros and mixins cannot fall back to one and
    // expand as before.
    if (!fn.attributes().hasMacroOrMixin())
    {
        const AstNodeRef guardedRef         = sema.node(callRef).is(AstNodeId::CallExpr) ? sema.node(callRef).cast<AstCallExpr>().nodeExprRef : AstNodeRef::invalid();
        const AstNodeRef resolvedGuardedRef = guardedRef.isValid() ? sema.resolvedNodeRef(guardedRef) : AstNodeRef::invalid();
        for (const AstNodeRef candidateRef : {guardedRef, resolvedGuardedRef})
        {
            if (candidateRef.isValid() &&
                sema.node(candidateRef).is(AstNodeId::MemberAccessExpr) &&
                sema.node(candidateRef).cast<AstMemberAccessExpr>().hasFlag(AstMemberAccessExprFlagsE::OptionalAccess))
                return Result::Continue;
        }
    }

    // A plain value bound to a '#move' parameter (copy-to-move), and an explicit '#move'
    // argument bound to a by-value parameter (move-to-value), are materialized as call-site
    // temporaries by the real call path; the inline binder has no equivalent, so keep those
    // calls out of inlining. Macros and mixins cannot fall back to a real call.
    {
        const auto& params = fn.parameters();
        for (size_t i = 0; i < resolvedArgs.size() && i < params.size(); ++i)
        {
            const ResolvedCallArgument& resolvedArg = resolvedArgs[i];
            if (resolvedArg.argRef.isInvalid())
                continue;
            SWC_ASSERT(params[i] != nullptr);

            const bool bindsCopyToMove = resolvedArg.bindsReferenceToValue && params[i]->type(sema.ctx()).isMoveReference();
            if (!bindsCopyToMove && !resolvedArg.movesValueToParam)
                continue;
            if (fn.attributes().hasMacroOrMixin())
                return SemaError::raise(sema, bindsCopyToMove ? DiagnosticId::sema_err_move_arg_macro : DiagnosticId::sema_err_move_arg_macro_value, resolvedArg.argRef);
            if (auto* report = sema.compiler().optimizerRemarks())
            {
                const std::string_view reason = bindsCopyToMove ? "needs a temporary to copy a '#move' argument" : "needs a temporary to pass a '#move' argument by value";
                recordInliningRemark(*report, sema, callRef, fn, OptimizerRemarks::Kind::Legality, reason);
            }
            return Result::Continue;
        }
    }

    if ((!decl || !declAst) && !resolveFunctionDecl(sema, fn, decl, declAst))
        return Result::Continue;
    SWC_ASSERT(declAst != nullptr);

    const AttributeList& attributes       = fn.attributes();
    const bool           isMacro          = attributes.hasRtFlag(RtAttributeFlagsE::Macro);
    const bool           isMixin          = attributes.hasRtFlag(RtAttributeFlagsE::Mixin);
    const bool           isCrossAstInline = declAst != &sema.ast();

    // An "ordinary" inline is any inline that is not a macro/mixin expansion: an explicit
    // #[Inline] callee or an auto-selected one. Macros/mixins keep their established re-resolving
    // materialization; ordinary inlines use the hardened (preserved-resolved-symbol) path.
    const bool isOrdinaryInline = !isMacro && !isMixin;

    // Auto-selected = inlined purely by the size/shape heuristic, not by an explicit #[Inline]
    // tag, macro or mixin. Auto candidates opt into the hardened same-Ast materialization
    // (callee-completion wait, preserved resolved symbols, isolated inline scope). Marked /
    // macro / mixin inlines keep their established behavior to avoid any regression.
    const bool isAutoSelected = isOrdinaryInline &&
                                !attributes.hasRtFlag(RtAttributeFlagsE::Inline) &&
                                sema.buildCfgBackend().inlineMode == Runtime::BuildCfgBackendInlineMode::Auto;

    // A defer body is emitted again at each control-flow exit where it applies. Auto-inlining an
    // ordinary body containing a return would make those emissions share inline nodes whose done
    // labels belong to different MicroBuilders. Keep deferred calls out of the heuristic until
    // deferred emission clones or remaps those labels per destination. Explicit inlining remains
    // an intentional opt-in.
    if (isAutoSelected && isInsideDefer(sema))
        return Result::Continue;

    // Wait for the callee to be sema-completed before materializing its body. A cross-Ast inline
    // needs this so its identifiers carry resolved symbols (they cannot be re-resolved by name in
    // another file); an auto-selected same-Ast inline that pins resolved symbols needs it for the
    // same reason - a not-yet-resolved reference (e.g. a file-scope const used in the body) would
    // otherwise be cloned with nothing to pin and fail to re-resolve. Self-recursive callees are
    // already filtered out above, so this does not wait on the function being expanded.
    //
    // A function declared inside another function's body is analyzed by the job walking that
    // body, and every call to it sits inside that same body. Meeting such a call before the
    // declaration - a local function of a macro calling a sibling declared after it - would make
    // the job wait on a completion only it can produce. The walk settles local declarations in
    // source order, so a nested callee is a candidate once its own analysis is done and stays a
    // call before that. A local function of an expansion is owned by the scope the expansion
    // opened, not by a function, so it is known by its flag rather than by its lexical parent.
    if (isAutoSelected && !fn.isSemaCompleted() && (fn.hasExtraFlag(SymbolFunctionFlagsE::InlineLocalFunction) || fn.parentLexicalFunction()))
        return Result::Continue;
    if ((isCrossAstInline || isAutoSelected) && isOrdinaryInline)
        SWC_RESULT(sema.waitSemaCompleted(&fn, sema.node(callRef).codeRef()));

    const SymbolVariable* implicitFieldReceiver = nullptr;
    if (isAutoSelected && decl->autoInlineHasImplicitMembers)
    {
        // The newly qualified body must not replay a receiver projection whose
        // type depends on a caller-only narrowing fact.
        if (narrowedReceiver || inlineBindingDependsOnNarrowFact(sema, ufcsArg))
            return Result::Continue;

        // A cloned binding would be analyzed outside its caller's error context.
        if (inlineBindingDependsOnErrorContext(sema, ufcsArg))
            return Result::Continue;
        for (const AstNodeRef sourceArgRef : sourceArgs)
        {
            if (inlineBindingDependsOnErrorContext(sema, sourceArgRef))
                return Result::Continue;
        }

        if (fn.parameters().empty())
            return Result::Continue;
        implicitFieldReceiver = fn.parameters().front();
        if (!implicitFieldReceiver || implicitFieldReceiver->idRef() != sema.idMgr().predefined(IdentifierManager::PredefinedName::Me) ||
            !SemaClone::canQualifyImplicitReceiverFields(sema, *declAst, decl->nodeBodyRef, *implicitFieldReceiver))
            return Result::Continue;
    }

    const InlineArgumentMapContext context{
        .callRef      = callRef,
        .fn           = &fn,
        .sourceAst    = declAst,
        .args         = args,
        .sourceArgs   = sourceArgs,
        .ufcsArg      = ufcsArg,
        .resolvedArgs = resolvedArgs.span(),
    };

    SmallVector<SemaClone::ParamBinding> bindings;
    InlineVariadicBinding                variadicBinding;
    bool                                 mapped = false;
    SWC_RESULT(mapArguments(sema, mapped, context, bindings, variadicBinding));
    if (!mapped)
        return Result::Continue;

    if (isCrossAstInline || isMacro || isMixin)
        appendGenericInstanceBindings(sema, fn, bindings);

    for (const SemaClone::ParamBinding& binding : bindings)
    {
        if (shouldValidateInlineBindingOuterScope(sema, binding, isMacro || isMixin))
            SWC_RESULT(validateInlineBindingOuterScopeVariables(sema, binding.exprRef));
    }

    SmallVector<DeclaredCodeParam> declaredCodeParams;
    appendDeclaredCodeParams(*declAst, *decl, declaredCodeParams);

    AliasIdentifierArray aliasIdentifiers = {};
    AliasNameRefArray    aliasNameRefs    = {};
    SWC_RESULT(collectAliasIdentifiers(sema, aliasIdentifiers, aliasNameRefs, callRef, args, declaredCodeParams.span()));

    AstNodeRef variadicExprRef     = AstNodeRef::invalid();
    TypeRef    variadicExprTypeRef = TypeRef::invalid();
    SWC_RESULT(createVariadicInlineExpression(sema, callRef, variadicBinding, variadicExprRef, variadicExprTypeRef));
    if (variadicBinding.param)
    {
        if (variadicExprRef.isInvalid() || variadicExprTypeRef.isInvalid())
            return Result::Continue;
        if (variadicBinding.param->idRef().isValid())
            bindings.push_back({variadicBinding.param->idRef(), variadicExprRef, variadicExprTypeRef, ConstantRef::invalid(), variadicBinding.allArgsConstant, false, false, variadicBinding.param});
    }

    TypeRef returnTypeRef = fn.returnTypeRef();
    if (!returnTypeRef.isValid())
        returnTypeRef = sema.typeMgr().typeVoid();

    SWC_RESULT(waitInlineResultTypeIfNeeded(sema, callRef, returnTypeRef));

    SmallVector<AstNodeRef> materializedBindings;
    materializedBindings.clear();
    SWC_RESULT(materializeInlineReceiverBinding(sema, bindings, materializedBindings, narrowedReceiver));
    // Inline functions, mixins, and macros all substitute runtime bindings into the caller body.
    // Closure captures and non-addressable aggregate uses still need concrete locals before
    // cloning, while #code parameters are explicitly skipped inside materializeInlineBindings.
    SWC_RESULT(materializeInlineBindings(sema, fn, *declAst, *decl, bindings, materializedBindings, isOrdinaryInline));
    // The clone root is the callee body, so every function declaration met while cloning is a
    // local function: it keeps its own generic parameters and constraints.
    SemaClone::CloneContext cloneContext{bindings.span(), std::span<const SemaClone::NodeReplacement>{}, true, declAst, false, true};
    // An auto-selected inline body resolves in the callee's context: pin its already-resolved
    // identifier symbols so a same-Ast inline does not re-resolve the callee's private
    // references by name in the caller. Marked / macro / mixin inlines keep their established
    // (re-resolving) behavior to avoid regressing intrinsic-argument and overload handling.
    cloneContext.preserveResolvedSymbols    = isAutoSelected;
    cloneContext.rebindInlineReturnLiterals = isOrdinaryInline && !isCrossAstInline && !isAutoSelected && !attributes.hasRtFlag(RtAttributeFlagsE::CalleeReturn);
    cloneContext.implicitFieldReceiver      = implicitFieldReceiver;
    const AstNodeRef inlineRootRef          = isMixin
                                                  ? bodyRefForInline<AstNodeId::FunctionBody>(sema, *decl, cloneContext, materializedBindings.span())
                                                  : bodyRefForInline<AstNodeId::EmbeddedBlock>(sema, *decl, cloneContext, materializedBindings.span());
    if (inlineRootRef.isInvalid())
        return Result::Continue;
    sema.node(inlineRootRef).setCodeRef(sema.node(callRef).codeRef());

    SymbolVariable* resultVar = nullptr;
    SWC_RESULT(createInlineResultVariable(sema, callRef, returnTypeRef, resultVar));

    // Create payload
    auto*      inlinePayload = sema.compiler().allocate<SemaInlinePayload>();
    auto       frame         = sema.frame();
    SemaScope* callerScope   = sema.curScopePtr();

    inlinePayload->callRef             = callRef;
    inlinePayload->inlineRootRef       = inlineRootRef;
    inlinePayload->callSite            = sema.node(callRef).codeRef();
    inlinePayload->sourceFunction      = &fn;
    inlinePayload->parentInlinePayload = sema.frame().currentInlinePayload();
    inlinePayload->callerScope         = callerScope;
    inlinePayload->callerImpl          = sema.frame().currentImpl();
    inlinePayload->crossAstInline      = isCrossAstInline;
    inlinePayload->resultVar           = resultVar;
    inlinePayload->returnTypeRef       = returnTypeRef;
    inlinePayload->materializedArgRefs = copyToArena(sema, materializedBindings.span());

    if (isOrdinaryInline)
    {
        SmallVector<AstNodeRef> rootChildren;
        sema.node(inlineRootRef).collectChildrenFromAst(rootChildren, sema.ast());
        if (materializedBindings.size() < rootChildren.size())
            inlinePayload->narrowFactsBodyStartRef = rootChildren[materializedBindings.size()];
    }

    // Aliases exist only for declared '#code' parameters; '#uniq' names only in mixins.
    if (!declaredCodeParams.empty() || isMixin)
    {
        auto* codeData             = sema.compiler().allocate<SemaInlineCodeData>();
        codeData->aliasIdentifiers = aliasIdentifiers;
        codeData->aliasNameRefs    = aliasNameRefs;

        if (!declaredCodeParams.empty())
        {
            const uint32_t numCodeParams = declaredCodeParams.size32();
            auto*          names         = sema.compiler().allocateArray<IdentifierRef>(numCodeParams);
            auto*          typeNodes     = sema.compiler().allocateArray<AstNodeRef>(numCodeParams);
            for (uint32_t paramIndex = 0; paramIndex < numCodeParams; ++paramIndex)
            {
                names[paramIndex]     = sema.idMgr().addIdentifier(sema.ctx(), declaredCodeParams[paramIndex].nameRef);
                typeNodes[paramIndex] = declaredCodeParams[paramIndex].typeRef;
                if (declaredCodeParams[paramIndex].isVar && paramIndex < 32)
                    codeData->codeParamVarMask |= 1u << paramIndex;
            }

            codeData->codeParamSourceAst = declAst;
            codeData->codeParamNames     = {names, numCodeParams};
            codeData->codeParamTypeNodes = {typeNodes, numCodeParams};
        }

        inlinePayload->codeData = codeData;
    }

    for (const SemaClone::ParamBinding& binding : bindings)
    {
        if (binding.sourceParam)
            binding.sourceParam->markInlineBound();
    }

    inlinePayload->argMappings = copyToArena(sema, bindings.span());

    // A nested expansion often starts from its parent's binding stacks: share equal lists.
    const SemaInlinePayload* parentPayload = inlinePayload->parentInlinePayload;
    if (parentPayload && std::ranges::equal(parentPayload->callerBindingVars, frame.bindingVars()))
        inlinePayload->callerBindingVars = parentPayload->callerBindingVars;
    else
        inlinePayload->callerBindingVars = copyToArena(sema, frame.bindingVars());
    if (parentPayload && std::ranges::equal(parentPayload->callerBindingTypes, frame.bindingTypes()))
        inlinePayload->callerBindingTypes = parentPayload->callerBindingTypes;
    else
        inlinePayload->callerBindingTypes = copyToArena(sema, frame.bindingTypes());
    inlinePayload->callerScopeBindingCount = frame.scopeBindingCount();

    setInlinePayloadRecursive(sema, inlineRootRef, inlinePayload);

    // Lookup-scope overrides are expression-local. A fresh inline body must start from
    // its own lexical scope so nested macro locals do not inherit a caller #inject scope.
    frame.setLookupScope(nullptr);
    frame.setLookupScopeOverrideNodes(nullptr);

    // A '#static if' branch publishes its declarations to the enclosing scope once it is
    // analyzed. The locals of an inline body belong to that body's own scope, so they must
    // not join the branch of a caller expanded inside one. A mixin declares into its caller
    // and keeps the branch.
    if (!isMixin)
        frame.setCurrentCompilerIf(nullptr);

    // Likewise, the enum of a caller 'switch' and the type its expression expects are not a
    // context of the names this body writes. Injected caller code gets them back.
    if (!isMixin)
        frame.resetBindingTypes();

    if (returnTypeRef != sema.typeMgr().typeVoid())
        frame.pushBindingType(returnTypeRef);
    frame.setCurrentInlinePayload(inlinePayload);
    frame.setInlineContextRootRef(inlineRootRef);
    inlinePayload->callerRuntimeSafetyMask = frame.currentAttributes().effectiveRuntimeSafetyMask(sema.runtimeSafetyGuards());
    if (isOrdinaryInline)
    {
        // Caller flow-narrowing facts stay live inside an ordinary-inline expansion:
        // substituted argument expressions are caller code and must keep the narrowing
        // they had at the call site (an auto-inlined call must typecheck exactly like
        // the non-inlined call). Callee-origin references use the callee's own symbols,
        // which never match caller fact paths, so the body itself is not narrowed.

        const auto callerSafetyDisables = frame.currentAttributes().runtimeSafetyDisables();
        frame.currentAttributes()       = fn.attributes();
        SemaHelpers::keepFunctionAttributesOutOfBody(frame.currentAttributes());
        // Inlining is transparent to the call site's disabled safety guards: a guard turned OFF at
        // the call site (e.g. an `#[Swag.Safety(.Overflow, false)]` caller) must stay off in the
        // materialized body, otherwise an inlined helper re-introduces overflow/bound checks the
        // caller deliberately suppressed for its own argument expressions (e.g. CityHash's wrapping
        // `fetch(...) * C1` once `Math.ror` is inlined into it). Re-apply the caller's disable
        // overrides on top of the callee attributes - the union of disabled guards. The callee's
        // own deliberate disables are preserved untouched; enables are not propagated so a wrapping
        // callee body never starts trapping when inlined into a safety-on caller.
        if (callerSafetyDisables)
            frame.currentAttributes().addRuntimeSafetyOverride(static_cast<Runtime::SafetyWhat>(*callerSafetyDisables), false);
        frame.setCurrentImpl(fn.declImplContext());
        frame.setCurrentInterface(fn.declInterfaceContext());
    }
    if (isMacro || isMixin)
    {
        if (SymbolVariable* receiver = receiverBinding(sema, fn))
        {
            if (SymbolVariable* materializedReceiver = materializedReceiverBinding(sema, *receiver, bindings.span()))
                frame.pushBindingVar(materializedReceiver);
            else
                frame.pushBindingVar(receiver);
        }
    }

    inlinePayload->runtimeSafetyMask = frame.currentAttributes().effectiveRuntimeSafetyMask(sema.runtimeSafetyGuards());
    inlinePayload->sanityMask        = fn.attributes().effectiveSanityMask(sema.buildCfg().sanityGuards);

    const bool needsOwnerScope = isMacro || (isOrdinaryInline && !isCrossAstInline && !isAutoSelected);
    SemaScope* ownerScope      = nullptr;
    if (needsOwnerScope)
    {
        // The body is looked up again at the call site. Reopen the scopes its function is declared
        // in, including outer namespaces, before considering caller scopes. Expansions of a local
        // macro see the names around its declaration through their call site.
        const bool                    isLocalMacro = isMacro && (!fn.ownerSymMap() || SymbolOwnerFunction::nearest(fn.ownerSymMap()));
        const SymbolMap*              importRoot   = sema.compiler().importRootNamespace();
        SmallVector<const SymbolMap*> owners;
        for (const SymbolMap* owner = fn.ownerSymMap(); owner; owner = owner->ownerSymMap())
        {
            // The sibling modules under the import root rank behind the expanded module's own names.
            if (isLocalMacro ? !owners.empty() : owner == importRoot && !owners.empty())
                break;
            owners.push_back(owner);
        }

        for (auto it = owners.rbegin(); it != owners.rend(); ++it)
        {
            SemaScope* scope = sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local, inlineRootRef);
            scope->setSymMap(const_cast<SymbolMap*>(*it));
            scope->setLookupParent(ownerScope ? ownerScope : callerScope);
            if (!isLocalMacro)
                scope->setExpansionOwner(!ownerScope);
            ownerScope = scope;
        }

        if (isMacro && !ownerScope)
        {
            ownerScope = sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local, inlineRootRef);
            ownerScope->setLookupParent(callerScope);
        }
    }

    inlinePayload->upLookupScope = isMacro && ownerScope ? ownerScope : callerScope;
    if (isMacro)
        frame.setUpLookupScope(inlinePayload->upLookupScope);
    sema.pushFramePopOnPostNode(frame, inlineRootRef);
    if (!isMixin)
    {
        if (needsOwnerScope)
        {
            SemaScope* inlineScope = sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local, inlineRootRef);
            inlineScope->setSymMap(const_cast<SymbolFunction*>(&fn));
            inlineScope->setLookupParent(ownerScope);
        }
        else
        {
            SemaScope* inlineScope = sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local, inlineRootRef);

            // An inline body is its own function body materialized at the caller site. Keep the
            // caller lookup chain reachable for nested inline expressions, but bind declarations
            // in the cloned body to the callee function so local names do not collide with caller
            // parameters at the same lookup priority.
            inlineScope->setSymMap(const_cast<SymbolFunction*>(&fn));
        }
    }

    sema.deferPostNodeAction(inlineRootRef, [inlinePayload](Sema& inSema, AstNodeRef nodeRef) {
        SWC_ASSERT(inlinePayload != nullptr);
        SWC_RESULT(finalizeInlineBlock(inSema, nodeRef, *inlinePayload));
        if (const auto* existingPayload = inSema.inlinePayload(nodeRef))
            SWC_ASSERT(existingPayload == inlinePayload);
        else
            inSema.setInlinePayload(nodeRef, inlinePayload);
        return Result::Continue;
    });

    // Nested expansions keep the frame's function, so the whole expanded body is charged to the
    // function that will be generated with it.
    const SymbolFunction* owner = sema.currentFunction();
    if (owner && decl->autoInlineCost != UINT32_MAX)
        owner->noteInlinedCost(decl->autoInlineCost);

    sema.setSubstitute(callRef, inlineRootRef);
    if (isOrdinaryInline)
    {
        if (auto* report = sema.compiler().optimizerRemarks())
            recordInliningRemark(*report, sema, callRef, fn, OptimizerRemarks::Kind::Applied, isAutoSelected ? "by automatic selection" : "by explicit request");
    }
    sema.restartCurrentNode(inlineRootRef);
    return Result::Continue;
}

SWC_END_NAMESPACE();

#include "pch.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Generic/SemaGenericRootAlias.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Module.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Main/CompilerInstance.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    SymbolStruct* genericRootStructFromExplicitTypeArg(Sema& sema, AstNodeRef nodeRef, TypeRef typeRef)
    {
        const SemaNodeView view = sema.viewSymbol(nodeRef);
        if (auto* genericRoot = SemaGenericRootAlias::resolve(view.sym()))
        {
            if (!genericRoot->isGenericInstance())
                return genericRoot;
        }

        if (typeRef.isInvalid())
            return nullptr;

        const TypeInfo* representedType = &sema.typeMgr().get(typeRef);
        if (representedType->isTypeValue())
        {
            const TypeRef representedTypeRef = representedType->payloadTypeRef();
            if (representedTypeRef.isInvalid())
                return nullptr;

            representedType = &sema.typeMgr().get(representedTypeRef);
        }
        else if (!representedType->isStruct())
            return nullptr;

        auto* genericRoot = SemaGenericRootAlias::resolve(representedType->getSymbol());
        return genericRoot && !genericRoot->isGenericInstance() ? genericRoot : nullptr;
    }

    Result specializeExplicitGenericTypeArgFromContext(Sema& sema, AstNodeRef nodeRef, TypeRef& ioTypeRef)
    {
        auto* genericRoot = genericRootStructFromExplicitTypeArg(sema, nodeRef, ioTypeRef);
        if (!genericRoot)
            return Result::Continue;

        SymbolStruct* instance = nullptr;
        SWC_RESULT(SemaGeneric::instantiateStructFromContext(sema, *genericRoot, instance));
        if (!instance)
            return Result::Continue;

        const TypeRef specializedTypeRef = SemaHelpers::ensureStructTypeRef(sema, *instance);
        if (specializedTypeRef.isValid())
        {
            ioTypeRef = specializedTypeRef;
            sema.setSymbol(nodeRef, instance);
        }

        return Result::Continue;
    }

    const SymbolMap* namespacePathOwner(const SymbolMap* current)
    {
        const SymbolMap* next = current->ownerSymMap();
        if (!next && current->isImpl())
        {
            const auto& impl = current->cast<SymbolImpl>();
            if (impl.isForStruct())
                next = impl.symStruct()->ownerSymMap();
            else if (impl.isForEnum())
                next = impl.symEnum()->ownerSymMap();
        }

        return next;
    }

    SymbolAccess collectSymbolMapNamespacePath(const SymbolMap* symMap, const SymbolMap* moduleRoot, SmallVector<IdentifierRef>& outPath)
    {
        // Rebuilding a sema context for generic instantiation must restore the
        // namespace path as source code would see it. Impl maps are transparent and
        // route through their owning type's namespace. A source group's namespace is
        // the lookup root of its files, so the path stops there as it does at a module.
        SymbolAccess access = SymbolAccess::Private;
        for (const SymbolMap* current = symMap; current;)
        {
            if (current == moduleRoot)
            {
                access = SymbolAccess::Internal;
                break;
            }

            const SymbolMap* owner = current->ownerSymMap();
            if (current->isNamespace() && (!owner || !owner->isModule()))
                outPath.push_back(current->idRef());

            if (current->isModule())
                access = SymbolAccess::Internal;

            current = namespacePathOwner(current);
        }

        // Namespace order and default access describe the same declaration context;
        // collect both before the instantiation worker replaces its current frames.
        std::ranges::reverse(outPath);
        return access;
    }

    void appendCollectedGenericParam(Sema& sema, const AstNode& paramNode, AstNodeRef paramRef, SmallVector<SemaGeneric::GenericParamDesc>& outParams)
    {
        SemaGeneric::GenericParamDesc desc;
        desc.paramRef = paramRef;
        desc.idRef    = SemaHelpers::resolveIdentifier(sema, paramNode.codeRef());

        if (const auto* nodeType = paramNode.safeCast<AstGenericParamType>())
        {
            desc.kind        = SemaGeneric::GenericParamKind::Type;
            desc.defaultRef  = nodeType->nodeAssignRef;
            desc.erasedBound = nodeType->nodeBoundRef;
        }
        else
        {
            const auto& nodeValue = paramNode.cast<AstGenericParamValue>();

            desc.kind         = SemaGeneric::GenericParamKind::Value;
            desc.explicitType = nodeValue.nodeTypeRef;
            desc.defaultRef   = nodeValue.nodeAssignRef;
        }

        outParams.push_back(desc);
    }
}

namespace SemaGeneric
{
    void appendGenericParams(Sema& sema, const AstNode& declNode, SpanRef spanRef, SmallVector<GenericParamDesc>& outParams)
    {
        if (spanRef.isInvalid())
            return;

        // Generic roots may live in the current worker AST or in their original
        // source-file AST. Resolve the span against whichever AST owns the decl.
        const Ast* ast = nullptr;
        if (sema.ast().tryFindNodeRef(&declNode).isValid())
        {
            ast = &sema.ast();
        }
        else
        {
            const SourceView& srcView = sema.compiler().srcView(declNode.srcViewRef());
            if (const SourceFile* sourceFile = srcView.file())
                ast = &sourceFile->ast();
        }

        if (!ast)
            return;

        const auto params = ast->nodeSpan(spanRef);
        auto       chunk  = params.chunksBegin();
        outParams.reserve(outParams.size() + chunk.total);

        for (; chunk != params.chunksEnd(); ++chunk)
        {
            for (const AstNodeRef paramRef : std::span(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count))
                appendCollectedGenericParam(sema, ast->node(paramRef), paramRef, outParams);
        }
    }

    void prepareGenericInstantiationContext(Sema& sema, SymbolMap* startSymMap, const SymbolImpl* impl, const SymbolInterface* itf, const AttributeList& attrs)
    {
        if (startSymMap)
            sema.startSymMap_ = startSymMap;

        // The instantiation worker starts with a clean scope/frame stack, then
        // reconstructs just the declaration environment required for lookup and
        // diagnostics. Runtime state from the caller must not leak into the clone.
        SmallVector<IdentifierRef> nsPath;
        SymbolAccess               access;
        if (startSymMap)
            access = collectSymbolMapNamespacePath(startSymMap, sema.moduleNamespace().asSymMap(), nsPath);
        else
        {
            const auto scopePath = sema.frame().nsPath();
            nsPath.append(scopePath.data(), scopePath.size());
            access = sema.frame().currentAccess();
        }

        const bool globalCompilerIfEnabled = sema.frame().globalCompilerIfEnabled();

        sema.scopes_.clear();
        SemaScopeFlags scopeFlags = SemaScopeFlagsE::TopLevel;
        if (impl)
            scopeFlags.add(SemaScopeFlagsE::Impl);

        // Source opens a top-level scope for the file's root namespace, then one per enclosing
        // namespace segment, so a body sees what each of them declares. Restore those scopes,
        // outermost first.
        SmallVector<SymbolMap*> outerNamespaces;
        if (startSymMap)
        {
            const SymbolMap* moduleRoot = sema.moduleNamespace().asSymMap();
            for (const SymbolMap* current = namespacePathOwner(startSymMap); current && !current->isModule(); current = namespacePathOwner(current))
            {
                if (current->isNamespace())
                    outerNamespaces.push_back(const_cast<SymbolMap*>(current));

                const SymbolMap* owner = current->ownerSymMap();
                if (current == moduleRoot || (owner && owner->isModule()))
                    break;
            }
        }

        SemaScope* parentScope = nullptr;
        for (size_t index = outerNamespaces.size(); index > 0; --index)
        {
            sema.scopes_.emplace_back(sema.scopeArena_.create(SemaScopeFlags{SemaScopeFlagsE::TopLevel}, parentScope));
            parentScope = sema.scopes_.back().get();
            parentScope->setSymMap(outerNamespaces[index - 1]);
        }

        sema.scopes_.emplace_back(sema.scopeArena_.create(scopeFlags, parentScope));
        sema.curScope_ = sema.scopes_.back().get();
        sema.curScope_->setSymMap(sema.startSymMap_);

        sema.frames_.clear();
        sema.pushFrame({});

        for (const IdentifierRef idRef : nsPath)
            sema.frame().pushNs(idRef);

        sema.frame().setCurrentAccess(access);
        sema.frame().setGlobalCompilerIfEnabled(globalCompilerIfEnabled);
        sema.frame().setCurrentImpl(impl);
        sema.frame().setCurrentInterface(itf);
        sema.frame().currentAttributes() = attrs;
    }

    // Record the local scopes a generic is declared in, innermost first, up to the enclosing
    // top-level scope: the instantiation context rebuilds everything above it on its own.
    std::vector<SemaLexicalScope> captureLexicalScopes(Sema& sema)
    {
        std::vector<SemaLexicalScope> scopes;
        if (!SemaHelpers::currentLocalSymbolScope(sema))
            return scopes;

        for (const SemaScope* scope = sema.lookupScope(); scope && !scope->isTopLevel(); scope = scope->lookupParent())
        {
            SemaLexicalScope& captured = scopes.emplace_back();
            captured.symMap            = const_cast<SymbolMap*>(scope->symMap());
            captured.symbols           = scope->symbols();
            captured.usingSymMaps      = scope->usingSymMaps();
        }

        return scopes;
    }

    // Put the recorded local scopes back between the enclosing namespaces and the declaration
    // scope, so an instance resolves a name to the same local type, constant or function as a
    // non-generic declaration in the same body.
    void restoreLexicalScopes(Sema& sema, std::span<const SemaLexicalScope> scopes)
    {
        if (scopes.empty())
            return;

        SWC_ASSERT(!sema.scopes_.empty() && sema.scopes_.back().get() == sema.curScope_);
        SemaScopePtr declScope = std::move(sema.scopes_.back());
        sema.scopes_.pop_back();

        SemaScope* parentScope = declScope->parent();
        for (size_t index = scopes.size(); index > 0; --index)
        {
            const SemaLexicalScope& captured = scopes[index - 1];
            sema.scopes_.emplace_back(sema.scopeArena_.create(SemaScopeFlags{SemaScopeFlagsE::Zero}, parentScope));
            parentScope = sema.scopes_.back().get();
            parentScope->setSymMap(captured.symMap);
            for (Symbol* symbol : captured.symbols)
                parentScope->addSymbol(symbol);
            for (SymbolMap* usingSymMap : captured.usingSymMaps)
                parentScope->addUsingSymMap(usingSymMap);
        }

        declScope->setParent(parentScope);
        declScope->setLookupParent(parentScope);
        sema.scopes_.push_back(std::move(declScope));
    }

    TypeRef unwrapGenericDeductionType(TaskContext& ctx, TypeRef typeRef)
    {
        return ctx.typeMgr().unwrapAliasEnumOrSelf(ctx, typeRef);
    }

    void appendGenericParams(Sema& sema, SpanRef spanRef, SmallVector<GenericParamDesc>& outParams)
    {
        if (spanRef.isInvalid())
            return;

        const auto params = sema.ast().nodeSpan(spanRef);
        auto       chunk  = params.chunksBegin();
        outParams.reserve(outParams.size() + chunk.total);

        for (; chunk != params.chunksEnd(); ++chunk)
        {
            for (const AstNodeRef paramRef : std::span(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count))
                appendCollectedGenericParam(sema, sema.node(paramRef), paramRef, outParams);
        }
    }

    void appendResolvedGenericBinding(const GenericParamDesc& param, const GenericResolvedArg& arg, SmallVector<SemaClone::ParamBinding>& outBindings)
    {
        if (!arg.present)
            return;

        SemaClone::ParamBinding binding;
        binding.idRef = param.idRef;
        if (param.kind == GenericParamKind::Type)
        {
            binding.exprRef = arg.exprRef;
            if (binding.exprRef.isInvalid())
                binding.typeRef = arg.typeRef;
        }
        else
        {
            binding.exprRef = arg.exprRef;
            binding.typeRef = arg.typeRef;
            binding.cstRef  = arg.cstRef;
        }

        outBindings.push_back(binding);
    }

    void appendResolvedGenericBindings(std::span<const GenericParamDesc> params, std::span<const GenericResolvedArg> resolvedArgs, size_t count, SmallVector<SemaClone::ParamBinding>& outBindings)
    {
        const size_t n = std::min(count, params.size());
        outBindings.reserve(outBindings.size() + n);

        for (size_t i = 0; i < n; ++i)
            appendResolvedGenericBinding(params[i], resolvedArgs[i], outBindings);
    }

    Result resolveGenericTypeArg(Sema& sema, AstNodeRef nodeRef, GenericResolvedArg& outArg)
    {
        outArg = {};

        const SemaNodeView typedView = sema.viewNodeTypeConstantSymbol(nodeRef);
        if (typedView.typeRef().isValid() && SemaHelpers::isTypeLikeTypeRef(sema.ctx(), typedView.typeRef()))
        {
            TypeRef representedTypeRef = SemaHelpers::resolveRepresentedTypeRef(sema, typedView);
            SWC_RESULT(specializeExplicitGenericTypeArgFromContext(sema, nodeRef, representedTypeRef));

            if (representedTypeRef.isValid())
            {
                outArg.typeRef = representedTypeRef;
                outArg.present = true;
                return Result::Continue;
            }
        }

        const SemaNodeView typeView = sema.viewNodeType(nodeRef);
        if (typeView.typeRef().isValid())
        {
            TypeRef typeRef = typeView.typeRef();
            SWC_RESULT(specializeExplicitGenericTypeArgFromContext(sema, nodeRef, typeRef));

            if (!sema.isValue(nodeRef) || sema.typeMgr().get(typeRef).isAggregate())
            {
                // Explicit type arguments only need the resolved type. Avoid forcing symbol payload
                // queries on complex type syntax such as quoted generic specializations or
                // anonymous aggregate type expressions.
                outArg.typeRef = typeRef;
                outArg.present = true;
                return Result::Continue;
            }
        }

        const SemaNodeView view = sema.viewNodeTypeSymbol(nodeRef);
        if (view.sym() && view.sym()->isType())
        {
            TypeRef typeRef = view.typeRef();
            if (!typeRef.isValid())
                typeRef = view.sym()->typeRef();

            if (!typeRef.isValid())
                return SemaError::raise(sema, DiagnosticId::sema_err_not_type, nodeRef);

            SWC_RESULT(specializeExplicitGenericTypeArgFromContext(sema, nodeRef, typeRef));

            outArg.typeRef = typeRef;
            outArg.present = true;
            return Result::Continue;
        }

        return SemaError::raise(sema, DiagnosticId::sema_err_not_type, nodeRef);
    }

    Result normalizeGenericConstantArg(Sema& sema, AstNodeRef nodeRef, GenericResolvedArg& outArg)
    {
        const SemaNodeView view = sema.viewNodeTypeConstant(nodeRef);
        if (!view.cstRef().isValid())
            return SemaError::raiseExprNotConst(sema, nodeRef);

        outArg = {};

        outArg.exprRef = nodeRef;
        outArg.typeRef = view.typeRef();
        outArg.cstRef  = view.cstRef();
        outArg.present = true;

        if (outArg.typeRef.isValid())
        {
            const TypeInfo& typeInfo = *view.type();
            if (typeInfo.isScalarUnsized())
            {
                ConstantRef newCstRef = ConstantRef::invalid();
                SWC_RESULT(Cast::concretizeConstant(sema, newCstRef, nodeRef, outArg.cstRef, TypeInfo::Sign::Unknown));

                if (newCstRef.isValid())
                {
                    sema.setConstant(nodeRef, newCstRef);
                    outArg.cstRef  = newCstRef;
                    outArg.typeRef = sema.cstMgr().get(newCstRef).typeRef();
                }
            }
        }

        return Result::Continue;
    }

    Result resolveExplicitGenericArg(Sema& sema, const GenericParamDesc& param, AstNodeRef nodeRef, GenericResolvedArg& outArg)
    {
        if (param.kind == GenericParamKind::Type)
            return resolveGenericTypeArg(sema, nodeRef, outArg);

        return normalizeGenericConstantArg(sema, nodeRef, outArg);
    }

    bool hasMissingGenericArgs(std::span<const GenericResolvedArg> resolvedArgs)
    {
        for (const auto& arg : resolvedArgs)
        {
            if (!arg.present)
                return true;
        }

        return false;
    }
}

SWC_END_NAMESPACE();

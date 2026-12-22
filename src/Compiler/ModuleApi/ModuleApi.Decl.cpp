#include "pch.h"
#include "Compiler/ModuleApi/ModuleApi.h"
#include "Compiler/ModuleApi/ModuleApi.Internal.h"
#include "Compiler/ModuleApi/ModuleApi.Source.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    enum class NodePathTraversal
    {
        Declarations,
        All,
    };

    bool isModuleApiForbiddenContainer(const AstNode& node)
    {
        return node.is(AstNodeId::FunctionDecl) ||
               node.is(AstNodeId::StructDecl) ||
               node.is(AstNodeId::EnumDecl) ||
               node.is(AstNodeId::InterfaceDecl) ||
               node.is(AstNodeId::Impl);
    }

    bool collectModuleApiNodePath(SmallVector<AstNodeRef>& outPath, const Ast& ast, const AstNodeRef targetRef, const NodePathTraversal traversal)
    {
        if (!ast.collectReachableNodePath(outPath, targetRef))
            return false;

        for (const AstNodeRef nodeRef : outPath)
        {
            if (ast.isAdditionalNode(nodeRef))
            {
                outPath.clear();
                return false;
            }

            if (traversal == NodePathTraversal::Declarations && nodeRef != targetRef && ast.node(nodeRef).is(AstNodeId::FunctionBody))
            {
                outPath.clear();
                return false;
            }
        }

        return true;
    }

    bool extractNamespacePathFromOwner(const SymbolMap* symMap, std::vector<IdentifierRef>& outNamespacePath)
    {
        outNamespacePath.clear();
        while (symMap)
        {
            if (symMap->isModule())
                break;

            if (symMap->isImpl() || symMap->isStruct() || symMap->isEnum() || symMap->isInterface())
            {
                symMap = symMap->ownerSymMap();
                continue;
            }

            if (!symMap->isNamespace())
                return false;

            const SymbolMap* ownerSymMap = symMap->ownerSymMap();
            if (ownerSymMap && ownerSymMap->isModule())
            {
                symMap = ownerSymMap;
                continue;
            }

            if (symMap->idRef().isValid())
                outNamespacePath.push_back(symMap->idRef());

            symMap = ownerSymMap;
        }

        std::ranges::reverse(outNamespacePath);
        return true;
    }

    const SymbolImpl* implContextForPublicSymbol(const Symbol& symbol)
    {
        const SymbolMap* symMap = symbol.ownerSymMap();
        if (const auto* symbolFunction = symbol.safeCast<SymbolFunction>())
            return symbolFunction->declImplContext();

        if (symMap && symMap->isImpl())
            return &symMap->cast<SymbolImpl>();

        return nullptr;
    }

    const SymbolMap* namespaceOwnerSymMapForPublicSymbol(TaskContext& ctx, const Symbol& symbol)
    {
        const SymbolMap*  symMap  = symbol.ownerSymMap();
        const SymbolImpl* symImpl = implContextForPublicSymbol(symbol);

        if (symImpl)
        {
            const SymbolMap* targetSymMap = symImpl->targetSymbolMap();
            if (targetSymMap && ModuleApi::isCurrentModuleSymbol(ctx.compiler(), *targetSymMap))
                symMap = targetSymMap;
        }

        return symMap;
    }

    void appendNamespacePathTokens(TaskContext& ctx, const Ast& ast, SpanRef spanNameRef, IdentifierRef moduleNamespaceIdRef, std::vector<IdentifierRef>& outNamespacePath)
    {
        SmallVector<TokenRef> nameRefs;
        ast.appendTokens(nameRefs, spanNameRef);

        for (const TokenRef nameRef : nameRefs)
        {
            if (!nameRef.isValid())
                continue;

            const std::string_view name = ast.srcView().tokenString(nameRef);
            if (name.empty() || name == ".")
                continue;

            const IdentifierRef idRef = ctx.idMgr().addIdentifier(name);
            if (outNamespacePath.empty() && idRef == moduleNamespaceIdRef)
                continue;

            outNamespacePath.push_back(idRef);
        }
    }

    bool extractLexicalNamespacePath(TaskContext& ctx, const SourceFile& file, AstNodeRef declRef, std::vector<IdentifierRef>& outNamespacePath)
    {
        outNamespacePath.clear();

        const AstNodeRef rootRef = file.ast().root();
        if (rootRef.isInvalid())
            return false;

        SmallVector<AstNodeRef> nodePath;
        if (!collectModuleApiNodePath(nodePath, file.ast(), declRef, NodePathTraversal::Declarations))
            return false;

        IdentifierRef moduleNamespaceIdRef = IdentifierRef::invalid();
        if (const SymbolNamespace* moduleNamespace = file.moduleNamespace())
            moduleNamespaceIdRef = moduleNamespace->idRef();

        for (const SpanRef nameRef : ModuleApi::globalNamespaceNames(file.ast()))
            appendNamespacePathTokens(ctx, file.ast(), nameRef, moduleNamespaceIdRef, outNamespacePath);

        for (const AstNodeRef nodeRef : nodePath)
        {
            const AstNode& node = file.ast().node(nodeRef);
            if (node.is(AstNodeId::NamespaceDecl))
                appendNamespacePathTokens(ctx, file.ast(), node.cast<AstNamespaceDecl>().spanNameRef, moduleNamespaceIdRef, outNamespacePath);
        }

        return true;
    }

    bool shouldUseLexicalNamespacePath(TaskContext& ctx, const Symbol& symbol)
    {
        const SymbolImpl* symImpl = implContextForPublicSymbol(symbol);
        if (!symImpl)
            return false;

        const SymbolMap* targetSymMap = symImpl->targetSymbolMap();
        return targetSymMap && !ModuleApi::isCurrentModuleSymbol(ctx.compiler(), *targetSymMap);
    }
}

namespace ModuleApi
{
    SmallVector<SpanRef> globalNamespaceNames(const Ast& ast)
    {
        SmallVector<SpanRef> result;
        const AstNodeRef     rootRef = ast.root();
        if (rootRef.isInvalid())
            return result;

        const AstNode& rootNode = ast.node(rootRef);
        if (rootNode.isNot(AstNodeId::File))
            return result;

        SmallVector<AstNodeRef> globalRefs;
        ast.appendNodes(globalRefs, rootNode.cast<AstFile>().spanGlobalsRef);
        for (const AstNodeRef globalRef : globalRefs)
        {
            const auto* global = globalRef.isValid() ? ast.node(globalRef).safeCast<AstCompilerGlobal>() : nullptr;
            if (global && global->mode == AstCompilerGlobal::Mode::Namespace)
                result.push_back(global->spanNameRef);
        }

        return result;
    }

    bool isDeclarationWrapper(const AstNode& node)
    {
        return node.is(AstNodeId::AccessModifier) ||
               node.is(AstNodeId::AttributeList) ||
               node.is(AstNodeId::VarDeclList);
    }

    bool isCurrentModuleSourceFile(const SourceFile& sourceFile)
    {
        if (sourceFile.isImportedApi())
            return false;

        if (sourceFile.hasFlag(FileFlagsE::ModuleSrc))
            return true;

        return sourceFile.hasFlag(FileFlagsE::CustomSrc) && sourceFile.moduleNamespace() != nullptr;
    }

    bool isCurrentModuleSymbol(const CompilerInstance& compiler, const Symbol& symbol)
    {
        const SourceFile* sourceFile = compiler.sourceViewFile(symbol);
        return sourceFile && isCurrentModuleSourceFile(*sourceFile);
    }

    bool isGeneratedSourceDecl(const SourceFile& file, const AstNodeRef declRef)
    {
        if (declRef.isInvalid() || !file.ast().hasSourceView())
            return false;

        const AstNode& node = file.ast().node(declRef);
        return node.srcViewRef().isValid() && node.srcViewRef() != file.ast().srcView().ref();
    }

    bool tryFindReachableNodeRef(const Ast& ast, const AstNode* targetNode, AstNodeRef& outNodeRef)
    {
        outNodeRef = ast.reachableNodeRef(targetNode);
        return outNodeRef.isValid();
    }

    // Prefer the reachable declaration. Symbols from another source view can
    // still reference a declaration stored outside the reachable tree.
    AstNodeRef findSymbolDeclRef(const Ast& ast, const Symbol& symbol)
    {
        AstNodeRef declRef;
        if (tryFindReachableNodeRef(ast, symbol.decl(), declRef))
            return declRef;

        if (ast.hasSourceView() && symbol.srcViewRef() != ast.srcView().ref())
            return ast.tryFindNodeRef(symbol.decl());

        return AstNodeRef::invalid();
    }

    AstNodeRef findExportDeclRoot(const SourceFile& file, const AstNodeRef declRef)
    {
        const AstNodeRef rootRef = file.ast().root();
        if (rootRef.isInvalid())
            return AstNodeRef::invalid();

        if (isGeneratedSourceDecl(file, declRef))
            return declRef;

        SmallVector<AstNodeRef> nodePath;
        if (!collectModuleApiNodePath(nodePath, file.ast(), declRef, NodePathTraversal::Declarations))
            return AstNodeRef::invalid();

        AstNodeRef exportRootRef = declRef;
        for (size_t i = nodePath.size(); i > 1; --i)
        {
            const AstNodeRef parentRef = nodePath[i - 2];
            const AstNode&   parent    = file.ast().node(parentRef);
            if (!isDeclarationWrapper(parent))
                break;

            exportRootRef = parentRef;
        }

        return exportRootRef;
    }

    AstNodeRef findEnclosingImplRef(const SourceFile& file, const AstNodeRef declRef)
    {
        const AstNodeRef rootRef = file.ast().root();
        if (rootRef.isInvalid())
            return AstNodeRef::invalid();

        SmallVector<AstNodeRef> nodePath;
        if (!collectModuleApiNodePath(nodePath, file.ast(), declRef, NodePathTraversal::All))
            return AstNodeRef::invalid();

        for (size_t i = 0; i + 1 < nodePath.size(); ++i)
        {
            const AstNodeRef nodeRef = nodePath[i];
            if (file.ast().node(nodeRef).is(AstNodeId::Impl))
                return nodeRef;
        }

        return AstNodeRef::invalid();
    }

    bool hasExplicitPublicAccessModifier(const SourceFile& file, const AstNodeRef declRef)
    {
        const AstNodeRef rootRef = file.ast().root();
        if (rootRef.isInvalid() || !file.ast().hasSourceView())
            return false;

        SmallVector<AstNodeRef> nodePath;
        if (!collectModuleApiNodePath(nodePath, file.ast(), declRef, NodePathTraversal::Declarations))
            return false;

        for (size_t i = nodePath.size(); i > 1; --i)
        {
            const AstNodeRef parentRef = nodePath[i - 2];
            const AstNode&   parent    = file.ast().node(parentRef);
            if (!isDeclarationWrapper(parent))
                break;

            if (parent.is(AstNodeId::AccessModifier) && parent.tokRef().isValid() && file.ast().srcView().token(parent.tokRef()).id == TokenId::KwdPublic)
                return true;
        }

        return false;
    }

    bool isExportedPublicDeclScope(const SourceFile& file, const AstNodeRef declRef, const Symbol& symbol)
    {
        const AstNodeRef rootRef = file.ast().root();
        if (rootRef.isInvalid())
            return false;

        if (isGeneratedSourceDecl(file, declRef))
            return true;

        SmallVector<AstNodeRef> nodePath;
        if (!collectModuleApiNodePath(nodePath, file.ast(), declRef, NodePathTraversal::Declarations))
            return false;

        for (size_t i = 0; i + 1 < nodePath.size(); ++i)
        {
            const AstNode& node = file.ast().node(nodePath[i]);
            if (node.is(AstNodeId::Impl))
            {
                if (symbol.isFunction() || symbol.isConstant() || symbol.isAlias() || symbol.isStruct() || symbol.isEnum() || symbol.isInterface())
                    continue;

                return false;
            }

            if (isModuleApiForbiddenContainer(node))
                return false;
        }

        return true;
    }

    bool extractPublicNamespacePath(TaskContext& ctx, const SourceFile& file, AstNodeRef declRef, const Symbol& symbol, std::vector<IdentifierRef>& outNamespacePath)
    {
        if (shouldUseLexicalNamespacePath(ctx, symbol))
        {
            if (extractLexicalNamespacePath(ctx, file, declRef, outNamespacePath))
                return true;
        }

        return extractNamespacePathFromOwner(namespaceOwnerSymMapForPublicSymbol(ctx, symbol), outNamespacePath);
    }

    bool isModuleApiOpaqueType(const Symbol& symbol)
    {
        return symbol.attributes().hasRtFlag(RtAttributeFlagsE::Opaque);
    }
}

SWC_END_NAMESPACE();

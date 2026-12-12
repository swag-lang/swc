#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/RuntimeName.h"
#include "Compiler/Lexer/Lexer.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Core/NodePayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaFrame.h"
#include "Compiler/Sema/Helpers/SemaClone.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Module.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/Command/Command.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/CompilerInstance.h"
#include "Main/Stats.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestSource.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    class NodePayloadTestAccess : public NodePayload
    {
    public:
        using NodePayload::addPayloadFlags;
        using NodePayload::ast;
        using NodePayload::clearSemaPayload;
        using NodePayload::getInlineContext;
        using NodePayload::getLoweringPayload;
        using NodePayload::getSemaPayload;
        using NodePayload::getSubstituteRef;
        using NodePayload::getSymbol;
        using NodePayload::getSymbolList;
        using NodePayload::setInlineContextOverride;
        using NodePayload::setInlinePayload;
        using NodePayload::setLoweringPayload;
        using NodePayload::setSemaPayload;
        using NodePayload::setSubstitute;
        using NodePayload::setSymbol;
        using NodePayload::setSymbolList;

        static void addValueFlag(AstNode& node) { addPayloadFlags(node, NodePayloadFlags::Value); }
        static void setTypeKind(AstNode& node) { setPayloadKind(node, NodePayloadKind::TypeRef); }
    };
}

SWC_TEST_BEGIN(NodePayload_ConcurrentUpdatesPreserveDisjointState)
{
    static constexpr uint32_t ITERATION_COUNT = 10'000;

    AstNode          node;
    std::barrier     rendezvous(2);
    std::atomic_bool valid = true;

    std::thread flagWriter([&] {
        for (uint32_t i = 0; i < ITERATION_COUNT; ++i)
        {
            node.storePayloadState(0, std::memory_order_relaxed);
            rendezvous.arrive_and_wait();
            NodePayloadTestAccess::addValueFlag(node);
            rendezvous.arrive_and_wait();

            const uint16_t bits = node.payloadBits();
            if ((bits & static_cast<uint16_t>(NodePayloadFlags::Value)) == 0 ||
                (bits & NODE_PAYLOAD_KIND_MASK) != static_cast<uint16_t>(NodePayloadKind::TypeRef))
                valid.store(false, std::memory_order_relaxed);
        }
    });

    for (uint32_t i = 0; i < ITERATION_COUNT; ++i)
    {
        rendezvous.arrive_and_wait();
        NodePayloadTestAccess::setTypeKind(node);
        rendezvous.arrive_and_wait();
    }

    flagWriter.join();
    if (!valid.load(std::memory_order_relaxed))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NodePayload_SideTablesPublishPointersDuringGrowth)
{
    SourceView            sourceView(SourceViewRef{0}, nullptr);
    NodePayloadTestAccess payload;
    payload.ast().setSourceView(sourceView);

    std::array<AstNodeRef, 1024> nodes;
    std::array<int, 1024>        values{};
    for (AstNodeRef& node : nodes)
        node = payload.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid()).first;

    std::atomic<size_t> published = 0;
    std::atomic<bool>   reading   = false;
    std::atomic<bool>   failed    = false;
    std::jthread        reader([&] {
        reading.store(true, std::memory_order_release);
        size_t count = 0;
        do
        {
            count = published.load(std::memory_order_acquire);
            for (size_t i = 0; i < count; ++i)
            {
                void* inlinePayload  = nullptr;
                void* inlineOverride = nullptr;
                payload.getInlineContext(nodes[i], inlinePayload, inlineOverride);
                if (inlinePayload != &values[i] || inlineOverride != &nodes[i])
                    failed.store(true, std::memory_order_relaxed);
            }
        } while (count != nodes.size());
    });

    while (!reading.load(std::memory_order_acquire))
        std::this_thread::yield();
    for (size_t i = 0; i < nodes.size(); ++i)
    {
        payload.setInlinePayload(nodes[i], &values[i]);
        payload.setInlineContextOverride(nodes[i], &nodes[i]);
        published.store(i + 1, std::memory_order_release);
    }
    reader.join();

    const AstNodeRef first = nodes.front();
    payload.setLoweringPayload(first, &values[0]);
    payload.setLoweringPayload(first, &values[1]);
    if (failed.load(std::memory_order_relaxed) || payload.getLoweringPayload(first) != &values[1])
        return Result::Error;

    payload.setSemaPayload(first, &values[0]);
    payload.clearSemaPayload(first);
    if (payload.getSemaPayload(first))
        return Result::Error;
    payload.setSemaPayload(first, &values[1]);
    if (payload.getSemaPayload(first) != &values[1])
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NodePayload_CompilerIfBranchesSnapshotWhileDeclarationsRegister)
{
    static constexpr uint32_t SYMBOL_COUNT = 20'000;

    // A method's receiver registers along the chain from its own job while the enclosing
    // directive's post-node reads the branch. Every snapshot must be a published prefix.
    SemaCompilerIf outer;
    SemaCompilerIf inner;
    inner.parent = &outer;

    std::vector<std::byte> identities(SYMBOL_COUNT);
    std::atomic<bool>      writing = true;
    std::atomic<bool>      failed  = false;
    std::jthread           reader([&] {
        size_t previousSize = 0;
        while (writing.load(std::memory_order_acquire))
        {
            const std::vector<Symbol*> snapshot = outer.snapshotSymbols();
            if (snapshot.size() < previousSize)
                failed.store(true, std::memory_order_relaxed);
            for (size_t i = 0; i < snapshot.size(); ++i)
            {
                if (snapshot[i] != reinterpret_cast<Symbol*>(&identities[i]))
                    failed.store(true, std::memory_order_relaxed);
            }
            previousSize = snapshot.size();
        }
    });

    for (uint32_t i = 0; i < SYMBOL_COUNT; ++i)
        inner.addSymbolToChain(reinterpret_cast<Symbol*>(&identities[i]));
    writing.store(false, std::memory_order_release);
    reader.join();

    if (failed.load(std::memory_order_relaxed))
        return Result::Error;
    if (outer.snapshotSymbols().size() != SYMBOL_COUNT || inner.snapshotSymbols().size() != SYMBOL_COUNT)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NodePayload_CompilerIfMethodsRegisterWhileTheDirectiveCompletes)
{
    // Methods in a static branch analyze their receivers in separate jobs. Before branch
    // reads were snapshotted, the directive's post-node walked the vector those jobs grew
    // and crashed about once in a few hundred multi-threaded runs.
    std::string source = "#global private\nconst Enabled = true\n";
    for (uint32_t block = 0; block < 4; ++block)
    {
        source += "#static if Enabled\n{\n";
        for (uint32_t index = 0; index < 24; ++index)
        {
            source += std::format("    struct S{0}_{1}\n    {{\n        v: s32\n    }}\n", block, index);
            source += std::format("    impl S{0}_{1}\n    {{\n", block, index);
            source += "        mtd get()->s32 { return .v }\n        mtd add(x: s32)->s32 { return .v + x }\n    }\n";
        }
        source += "    #static if Enabled\n    {\n";
        source += std::format("        struct Inner{0}\n        {{\n            v: s32\n        }}\n", block);
        source += std::format("        impl Inner{0}\n        {{\n            mtd get()->s32 {{ return .v }}\n        }}\n", block);
        source += "    }\n}\nelse\n{\n";
        source += std::format("    struct Disabled{0}\n    {{\n        v: s32\n    }}\n", block);
        source += std::format("    impl Disabled{0}\n    {{\n        mtd get()->s32 {{ return .v }}\n    }}\n}}\n", block);
    }

    for (uint32_t run = 0; run < 6; ++run)
    {
        const fs::path sourcePath = Unittest::makeTestSourcePath("Compiler", std::format("CompilerIfMethodsRegisterWhileTheDirectiveCompletes_{}", run));

        CommandLine cmdLine;
        cmdLine.command  = CommandKind::Sema;
        cmdLine.targetOs = hostTargetOs();
        cmdLine.name     = std::format("node_payload_compiler_if_methods_{}", run);
        cmdLine.silent   = true;
        cmdLine.numCores = Unittest::compilerWorkerCount(ctx);
        cmdLine.files.insert(sourcePath);
        CommandLineParser::refreshBuildCfg(cmdLine);

        const uint64_t                          errorsBefore = Stats::getNumErrors();
        const Unittest::ScopedErrorCountRestore restoreErrors{errorsBefore};
        CompilerInstance                        compiler(ctx.global(), cmdLine);
        Unittest::registerTestSource(compiler, sourcePath, source);
        if (compiler.run() != ExitCode::Success || Stats::getNumErrors() != errorsBefore)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NodePayload_SubstituteChainsRestoreCanonicalDebugPointers)
{
    SourceView            sourceView(SourceViewRef{0}, nullptr);
    NodePayloadTestAccess payload;
    payload.ast().setSourceView(sourceView);
    const AstNodeRef first      = payload.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid()).first;
    const AstNodeRef middle     = payload.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid()).first;
    const auto [last, lastNode] = payload.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid());

    // Strip debug metadata so every read must recover the owning AST's address.
    payload.setSubstitute(AstNodeRef{first.get()}, AstNodeRef{middle.get()});
    payload.setSubstitute(AstNodeRef{middle.get()}, AstNodeRef{last.get()});
    for (const uint32_t raw : {first.get(), middle.get(), last.get()})
    {
        const AstNodeRef resolved = payload.getSubstituteRef(AstNodeRef{raw});
        if (resolved != last)
            return Result::Error;
#if SWC_HAS_REF_DEBUG_INFO
        if (resolved.dbgPtr != lastNode)
            return Result::Error;
#endif
    }
    if (payload.getSubstituteRef(AstNodeRef::invalid()).isValid())
        return Result::Error;
}
SWC_TEST_END()

// Re-cloning an analyzed identifier must read its current AST's payload even
// though both clones retain the token location of the original source file.
SWC_TEST_BEGIN(NodePayload_RecloneReadsOwningAstWithBorrowedSourceLocation)
{
    SourceFile& original = Unittest::addTestSource(ctx, "NodePayload", "RecloneOriginal", "kept decoy");
    SourceFile& middle   = Unittest::addTestSource(ctx, "NodePayload", "RecloneMiddle", "");
    SourceFile& target   = Unittest::addTestSource(ctx, "NodePayload", "RecloneTarget", "");
    Lexer       lexer;
    lexer.tokenize(ctx, original.ast().srcView(), LexerFlagsE::Default);
    if (original.ast().srcView().mustSkip())
        return Result::Error;

    constexpr SymbolFlags namespaceFlags  = SymbolFlagsE::Declared | SymbolFlagsE::Typed | SymbolFlagsE::SemaCompleted;
    auto*                 module          = Symbol::make<SymbolModule>(ctx, nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    const IdentifierRef   namespaceId     = ctx.idMgr().addIdentifierOwned("NodePayloadReclone");
    auto*                 moduleNamespace = Symbol::make<SymbolNamespace>(ctx, nullptr, TokenRef::invalid(), namespaceId, namespaceFlags);
    module->addSingleSymbol(ctx, moduleNamespace);
    for (SourceFile* file : {&original, &middle, &target})
    {
        auto [rootRef, root] = file->ast().makeNode<AstNodeId::File>(TokenRef::invalid());
        SWC_UNUSED(root);
        file->ast().setRoot(rootRef);
        file->setModuleNamespace(*moduleNamespace);
        file->setFileNamespace(*moduleNamespace);
    }

    Sema originalSema(ctx, original.nodePayloadContext(), false);
    Sema middleSema(ctx, middle.nodePayloadContext(), false);
    Sema targetSema(ctx, target.nodePayloadContext(), false);
    auto [keptRef, keptNode]   = original.ast().makeNode<AstNodeId::Identifier>(TokenRef{0});
    auto [decoyRef, decoyNode] = original.ast().makeNode<AstNodeId::Identifier>(TokenRef{1});
    SymbolVariable kept(nullptr, TokenRef{0}, ctx.idMgr().addIdentifierOwned("kept"), {});
    SymbolVariable decoy(nullptr, TokenRef{1}, ctx.idMgr().addIdentifierOwned("decoy"), {});
    kept.setTypeRef(ctx.typeMgr().typeU64());
    decoy.setTypeRef(ctx.typeMgr().typeU64());
    originalSema.setSymbol(keptRef, &kept);
    originalSema.setSymbol(decoyRef, &decoy);

    // Make the middle clone's AST-local index name the decoy in the original
    // AST, so reading the borrowed source file yields a valid but wrong symbol.
    middle.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid());
    const SemaClone::CloneContext firstContext({}, {}, false, &original.ast());
    const AstNodeRef              middleRef = SemaClone::cloneAst(middleSema, keptRef, firstContext);
    if (middleRef.get() != decoyRef.get() || middleSema.viewSymbol(middleRef).sym() != &kept)
        return Result::Error;
    if (middle.ast().node(middleRef).codeRef() != keptNode->codeRef())
        return Result::Error;

    const SemaClone::CloneContext secondContext({}, {}, false, &middle.ast());
    const AstNodeRef              targetRef = SemaClone::cloneAst(targetSema, middleRef, secondContext);
    if (targetSema.viewSymbol(targetRef).sym() != &kept)
        return Result::Error;
    if (target.ast().node(targetRef).codeRef() != keptNode->codeRef())
        return Result::Error;
    if (originalSema.viewSymbol(decoyRef).sym() != &decoy)
        return Result::Error;
    SWC_UNUSED(decoyNode);

    for (const size_t count : {0u, 1u, 2'049u})
    {
        std::vector<TokenRef> names;
        for (size_t index = 0; index < count; ++index)
            names.push_back(TokenRef{static_cast<uint32_t>(index % 2)});
        const auto [declRef, decl]   = original.ast().makeNode<AstNodeId::MultiVarDecl>(TokenRef{0});
        decl->spanNamesRef           = original.ast().pushSpan(std::span<const TokenRef>(names));
        const AstNodeRef sameDeclRef = SemaClone::cloneAst(originalSema, declRef, firstContext);

        // Different contents at local indices catch a span borrowed from another owner.
        const std::vector<TokenRef> padding(count + 17, TokenRef{1});
        middle.ast().pushSpan(std::span<const TokenRef>(padding));
        const AstNodeRef middleDeclRef = SemaClone::cloneAst(middleSema, sameDeclRef, firstContext);
        original.ast().pushSpan(std::span<const TokenRef>(padding));
        target.ast().pushSpan(std::span<const TokenRef>(padding));
        const AstNodeRef targetDeclRef = SemaClone::cloneAst(targetSema, middleDeclRef, secondContext);
        middle.ast().pushSpan(std::span<const TokenRef>(padding));

        const std::array clones = {std::pair{&original.ast(), sameDeclRef}, std::pair{&middle.ast(), middleDeclRef}, std::pair{&target.ast(), targetDeclRef}};
        for (const auto& [ast, cloneRef] : clones)
        {
            if (cloneRef.isInvalid())
                return Result::Error;
            const auto&           clone = ast->node(cloneRef).cast<AstMultiVarDecl>();
            SmallVector<TokenRef> actual;
            ast->appendTokens(actual, clone.spanNamesRef);
            if (!std::ranges::equal(actual, names))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

// An expansion spells a method's bare field read as 'me.field', and makes that 'me' in the
// caller's Ast. The callee's Ast is larger, so the new identifier's index also names a node of
// the callee: the identifier must be cloned through the caller's Ast, which owns it.
SWC_TEST_BEGIN(NodePayload_ImplicitReceiverIsClonedThroughCallerAst)
{
    SourceFile& callee = Unittest::addTestSource(ctx, "NodePayload", "ReceiverCallee", "count decoy");
    SourceFile& caller = Unittest::addTestSource(ctx, "NodePayload", "ReceiverCaller", "");
    Lexer       lexer;
    lexer.tokenize(ctx, callee.ast().srcView(), LexerFlagsE::Default);
    if (callee.ast().srcView().mustSkip())
        return Result::Error;

    constexpr SymbolFlags namespaceFlags  = SymbolFlagsE::Declared | SymbolFlagsE::Typed | SymbolFlagsE::SemaCompleted;
    auto*                 module          = Symbol::make<SymbolModule>(ctx, nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    const IdentifierRef   namespaceId     = ctx.idMgr().addIdentifierOwned("NodePayloadReceiver");
    auto*                 moduleNamespace = Symbol::make<SymbolNamespace>(ctx, nullptr, TokenRef::invalid(), namespaceId, namespaceFlags);
    module->addSingleSymbol(ctx, moduleNamespace);
    for (SourceFile* file : {&callee, &caller})
    {
        file->ast().setRoot(file->ast().makeNode<AstNodeId::File>(TokenRef::invalid()).first);
        file->setModuleNamespace(*moduleNamespace);
        file->setFileNamespace(*moduleNamespace);
    }

    Sema           calleeSema(ctx, callee.nodePayloadContext(), false);
    Sema           callerSema(ctx, caller.nodePayloadContext(), false);
    SymbolVariable decoy(nullptr, TokenRef{1}, ctx.idMgr().addIdentifierOwned("decoy"), {});
    decoy.setTypeRef(ctx.typeMgr().typeU64());
    for (uint32_t index = 0; index < 64; ++index)
        calleeSema.setSymbol(callee.ast().makeNode<AstNodeId::Identifier>(TokenRef{1}).first, &decoy);

    SymbolStruct   owner(nullptr, TokenRef::invalid(), ctx.idMgr().addIdentifierOwned("ReceiverOwner"), {});
    SymbolVariable field(nullptr, TokenRef{0}, ctx.idMgr().addIdentifierOwned("count"), {});
    field.setTypeRef(ctx.typeMgr().typeU64());
    field.setOwnerSymMap(&owner);
    const AstNodeRef fieldRef = callee.ast().makeNode<AstNodeId::Identifier>(TokenRef{0}).first;
    calleeSema.setSymbol(fieldRef, &field);

    SymbolVariable me(nullptr, TokenRef::invalid(), ctx.idMgr().predefined(IdentifierManager::PredefinedName::Me), {});
    SymbolVariable holder(nullptr, TokenRef::invalid(), ctx.idMgr().addIdentifierOwned("holder"), {});
    me.setTypeRef(ctx.typeMgr().typeU64());
    holder.setTypeRef(ctx.typeMgr().typeU64());
    const AstNodeRef holderRef = caller.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid()).first;
    callerSema.setSymbol(holderRef, &holder);

    const SemaClone::ParamBinding binding{.idRef = me.idRef(), .exprRef = holderRef, .sourceParam = &me};
    const SemaClone::CloneContext context({&binding, 1}, {}, false, &callee.ast());
    const AstNodeRef              accessRef = SemaClone::cloneAst(callerSema, fieldRef, context);
    if (accessRef.isInvalid())
        return Result::Error;

    const auto* access = caller.ast().node(accessRef).safeCast<AstMemberAccessExpr>();
    if (!access)
        return Result::Error;
    if (callerSema.viewSymbol(access->nodeLeftRef).sym() != &holder)
        return Result::Error;
    if (callerSema.viewSymbol(access->nodeRightRef).sym() != &field)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NodePayload_SymbolGettersPreserveIdentity)
{
    SourceView            sourceView(SourceViewRef{0}, nullptr);
    NodePayloadTestAccess payload;
    payload.ast().setSourceView(sourceView);
    SymbolVariable                              first(nullptr, TokenRef::invalid(), IdentifierRef{1}, {});
    SymbolVariable                              second(nullptr, TokenRef::invalid(), IdentifierRef{2}, {});
    std::vector<std::pair<AstNodeRef, Symbol*>> bindings;
    for (uint32_t index = 0; index < 257; ++index)
    {
        const AstNodeRef nodeRef = payload.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid()).first;
        Symbol*          symbol  = index % 2 ? &first : &second;
        payload.setSymbol(nodeRef, symbol);
        bindings.emplace_back(nodeRef, symbol);
    }

    const NodePayloadTestAccess& constPayload = payload;
    for (const auto& [nodeRef, symbol] : bindings)
    {
        if (&payload.getSymbol(ctx, nodeRef) != symbol || &constPayload.getSymbol(ctx, nodeRef) != symbol)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NodePayload_MutableAndConstSymbolListsPreserveFlagsAndOrder)
{
    SourceView            sourceView(SourceViewRef{0}, nullptr);
    NodePayloadTestAccess payload;
    payload.ast().setSourceView(sourceView);
    SymbolVariable variable(nullptr, TokenRef::invalid(), IdentifierRef{1}, {});
    SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef{2}, {});
    SymbolAlias    alias(nullptr, TokenRef::invalid(), IdentifierRef{3}, {});
    SymbolAlias    unresolvedAlias(nullptr, TokenRef::invalid(), IdentifierRef{4}, {});
    alias.setAliasedSymbol(&variable);

    constexpr uint16_t valueFlag  = static_cast<uint16_t>(NodePayloadFlags::Value);
    constexpr uint16_t lvalueFlag = static_cast<uint16_t>(NodePayloadFlags::LValue);
    constexpr uint16_t markerFlag = static_cast<uint16_t>(NodePayloadFlags::ConstAssignBinding);
    struct TestCase
    {
        std::vector<Symbol*> symbols;
        uint16_t             flags;
    };
    const std::array cases = {
        TestCase{{}, valueFlag | lvalueFlag},
        TestCase{{&variable, &alias}, valueFlag | lvalueFlag},
        TestCase{{&variable, &function, &alias}, lvalueFlag},
        TestCase{{&unresolvedAlias, &variable}, 0},
        TestCase{std::vector<Symbol*>(40, &alias), valueFlag | lvalueFlag},
    };
    for (const TestCase& test : cases)
    {
        const auto [mutableRef, mutableNode] = payload.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid());
        const auto [constRef, constNode]     = payload.ast().makeNode<AstNodeId::Identifier>(TokenRef::invalid());
        NodePayloadTestAccess::addPayloadFlags(*mutableNode, NodePayloadFlags::ConstAssignBinding);
        NodePayloadTestAccess::addPayloadFlags(*constNode, NodePayloadFlags::ConstAssignBinding);
        {
            auto                       mutableSymbols = test.symbols;
            std::vector<const Symbol*> constSymbols(test.symbols.begin(), test.symbols.end());
            payload.setSymbolList(mutableRef, std::span<Symbol*>(mutableSymbols));
            payload.setSymbolList(constRef, std::span<const Symbol*>(constSymbols));
            std::ranges::fill(mutableSymbols, nullptr);
            std::ranges::fill(constSymbols, nullptr);
        }
        if (!std::ranges::equal(payload.resolveSymbols(mutableRef).symbols, test.symbols))
            return Result::Error;
        if (!std::ranges::equal(payload.resolveSymbols(constRef).symbols, test.symbols))
            return Result::Error;
        const NodePayloadTestAccess& constPayload = payload;
        if (!std::ranges::equal(payload.getSymbolList(mutableRef), test.symbols) ||
            !std::ranges::equal(constPayload.getSymbolList(constRef), test.symbols))
            return Result::Error;
        if ((mutableNode->payloadBits() & NODE_PAYLOAD_FLAGS_MASK) != (test.flags | markerFlag))
            return Result::Error;
        if ((constNode->payloadBits() & NODE_PAYLOAD_FLAGS_MASK) != (test.flags | markerFlag))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NodePayload_InlineAggregateReturnRebindsItsImplicitCast)
{
    SourceFile& source = Unittest::addTestSource(ctx, "NodePayload", "InlineAggregateReturn", "");
    Ast&        ast    = source.ast();
    auto*       module = Symbol::make<SymbolModule>(ctx, nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    auto*       scope  = Symbol::make<SymbolNamespace>(ctx, nullptr, TokenRef::invalid(), ctx.idMgr().addIdentifierOwned("NodePayloadInlineReturn"), SymbolFlagsE::Zero);
    module->addSingleSymbol(ctx, scope);
    source.setModuleNamespace(*scope);
    source.setFileNamespace(*scope);
    ast.setRoot(ast.makeNode<AstNodeId::File>(TokenRef::invalid()).first);

    Sema sema(ctx, source.nodePayloadContext(), false);
    auto [returnRef, returnNode] = ast.makeNode<AstNodeId::ReturnStmt>(TokenRef::invalid());
    const AstNodeRef literalRef  = ast.makeNode<AstNodeId::StructLiteral>(TokenRef::invalid()).first;
    returnNode->nodeExprRef      = literalRef;

    SemaClone::CloneContext context({});
    context.rebindInlineReturnLiterals = true;
    const AstNodeRef earlyRef          = SemaClone::cloneAst(sema, returnRef, context);
    const AstNodeRef earlyExprRef      = ast.node(earlyRef).cast<AstReturnStmt>().nodeExprRef;

    // Publish the callee's implicit cast between two expansions of the same return.
    const AstNodeRef castRef      = Cast::createCast(sema, ctx.typeMgr().typeU32(), literalRef);
    const AstNodeRef lateRef      = SemaClone::cloneAst(sema, returnRef, context);
    const AstNodeRef lateExprRef  = ast.node(lateRef).cast<AstReturnStmt>().nodeExprRef;
    if (sema.resolvedNodeRef(earlyExprRef) != earlyExprRef || sema.resolvedNodeRef(lateExprRef) != lateExprRef)
        return Result::Error;
    if (sema.resolvedNodeRef(literalRef) != castRef)
        return Result::Error;

    context.nestedCallableDepth        = 1;
    const AstNodeRef nestedRef         = SemaClone::cloneAst(sema, returnRef, context);
    const AstNodeRef nestedExprRef     = ast.node(nestedRef).cast<AstReturnStmt>().nodeExprRef;
    const AstNodeRef nestedResolvedRef = sema.resolvedNodeRef(nestedExprRef);
    if (nestedResolvedRef == nestedExprRef || ast.node(nestedResolvedRef).cast<AstCastExpr>().nodeExprRef != nestedExprRef)
        return Result::Error;
}
SWC_TEST_END()

// A call argument that folds to a constant aggregate keeps one runtime storage. The cast that
// folds detaches the storage from the argument node, and sema runs the call again while it
// waits for the callee declared further down: every rerun reattached a new storage and
// reserved another frame slot, so the frame grew with the number of reruns and depended on
// scheduling.
SWC_TEST_BEGIN(NodePayload_FoldedAggregateArgumentKeepsOneRuntimeStorage)
{
    static constexpr std::string_view SOURCE     = R"(#[Swag.NoInline]
func foldedLocationCaller()->u32 => lateLocationLine(#curlocation)

#[Swag.NoInline]
func lateLocationLine(loc: Swag.SourceCodeLocation)->u32 => loc.lineStart + 1

#test
{
    Swag.require(foldedLocationCaller() != 0)
}
)";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NodePayload", "FoldedAggregateArgumentKeepsOneRuntimeStorage");

    CommandLine cmdLine;
    cmdLine.command  = CommandKind::Test;
    cmdLine.targetOs = hostTargetOs();
    cmdLine.buildCfg = "release";
    cmdLine.name     = "compiler_test_folded_argument_storage";
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    const TaskContext     compilerCtx(compiler);
    const SymbolFunction* caller = nullptr;
    for (const SymbolFunction* function : compiler.nativeCodeSegment())
    {
        if (function && function->name(compilerCtx) == "foldedLocationCaller")
            caller = function;
    }

    if (!caller)
        return Result::Error;

    uint32_t argumentStorages = 0;
    for (const SymbolVariable* local : caller->localVariables())
    {
        if (local && local->name(compilerCtx).starts_with("__call_arg_ref_storage"))
            argumentStorages++;
    }

    if (argumentStorages != 1)
        return Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

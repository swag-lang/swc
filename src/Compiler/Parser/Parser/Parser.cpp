#include "pch.h"
#include "Compiler/Parser/Parser/Parser.h"
#include "Support/Core/StringMap.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    template<typename Depth>
    inline void updateDelimiterDepth(TokenId tokenId, Depth& parenDepth, Depth& bracketDepth, Depth& curlyDepth)
    {
        switch (tokenId)
        {
            case TokenId::SymLeftParen:
                ++parenDepth;
                break;
            case TokenId::SymRightParen:
                --parenDepth;
                break;
            case TokenId::SymLeftBracket:
            case TokenId::SymAttrStart:
                ++bracketDepth;
                break;
            case TokenId::SymRightBracket:
                --bracketDepth;
                break;
            case TokenId::SymLeftCurly:
                ++curlyDepth;
                break;
            case TokenId::SymRightCurly:
                --curlyDepth;
                break;
            default:
                break;
        }
    }

    // A function or callee name with its content hash. An identifier token carries the hash the
    // lexer already computed, so the module-wide walk below keys its tables without hashing the
    // bytes of every name it meets again.
    struct AutoInlineName
    {
        std::string_view text;
        uint32_t         hash = 0;

        bool empty() const noexcept { return text.empty(); }
        bool operator==(const AutoInlineName& other) const noexcept { return text == other.text; }
    };

    struct AutoInlineCallInfo
    {
        uint32_t count       = 0;
        bool     inLoop      = false;
        bool     inRecursion = false;
    };

    // The module walk counts every identifier it meets. Names view source buffers that outlive
    // the walk, so these flat tables key them as they are, with the hash they already carry.
    class AutoInlineNameSet
    {
    public:
        void insert(const AutoInlineName& name) { names_.try_emplace(name.text, name.hash, true); }
        bool contains(const AutoInlineName& name) const { return names_.contains(name.text, name.hash); }
        bool empty() const noexcept { return names_.empty(); }

    private:
        StringMap<bool> names_;
    };

    template<typename V>
    class AutoInlineNameMap
    {
    public:
        V&       operator[](const AutoInlineName& name) { return values_.get_or_insert(name.text, name.hash); }
        const V* find(const AutoInlineName& name) const { return values_.find(name.text, name.hash); }

    private:
        StringMap<V> values_;
    };

    AutoInlineName autoInlineName(const SourceView& srcView, const TokenRef tokRef)
    {
        const Token&           token = srcView.token(tokRef);
        const std::string_view text  = token.string(srcView);
        return {.text = text, .hash = token.id == TokenId::Identifier ? token.crc(srcView) : Math::hash(text)};
    }

    AutoInlineName autoInlineCallName(const Ast& ast, AstNodeRef nodeRef)
    {
        while (nodeRef.isValid() && ast.hasNode(nodeRef))
        {
            const AstNode& node = ast.node(nodeRef);
            if (const auto* call = node.safeCast<AstCallExpr>())
            {
                nodeRef = call->nodeExprRef;
                continue;
            }

            if (node.is(AstNodeId::Identifier))
                return autoInlineName(ast.srcView(), node.tokRef());

            if (const auto* member = node.safeCast<AstMemberAccessExpr>())
            {
                nodeRef = member->nodeRightRef;
                continue;
            }

            if (const auto* member = node.safeCast<AstAutoMemberAccessExpr>())
            {
                nodeRef = member->nodeIdentRef;
                continue;
            }

            break;
        }

        return {};
    }

    class AutoInlineCallGraph
    {
    public:
        // A call belongs to the function whose body holds it, not counting the bodies of the
        // functions declared inside that one. The module walk already reaches every call with
        // its callee name in hand, so it names the function here and hands each call over as it
        // meets it, instead of every function walking its own body a second time.
        static constexpr uint32_t K_NO_FUNCTION = UINT32_MAX;

        enum class InlineConstraint : uint8_t
        {
            None,
            BlockedCall,
            Cycle,
        };

        uint32_t addFunction(const Ast& ast, const AstFunctionDecl& decl)
        {
            if (decl.tokNameRef.isInvalid())
                return K_NO_FUNCTION;

            return indexOf(autoInlineName(ast.srcView(), decl.tokNameRef));
        }

        void addCall(const uint32_t sourceIndex, const AutoInlineName& targetName)
        {
            const uint32_t targetIndex = indexOf(targetName);
            if (std::ranges::find(edges_[sourceIndex], targetIndex) == edges_[sourceIndex].end())
                edges_[sourceIndex].push_back(targetIndex);
        }

        void findCycles()
        {
            indices_.assign(edges_.size(), UINT32_MAX);
            onStack_.assign(edges_.size(), false);
            cyclic_.assign(edges_.size(), false);

            for (uint32_t i = 0; i < edges_.size(); ++i)
            {
                if (indices_[i] == UINT32_MAX)
                    connect(i);
            }
        }

        void findBlockedCalls(const AutoInlineNameSet& metaNames, const AutoInlineNameSet* unsupportedNames)
        {
            blockedCalls_.reset();
            if (edges_.empty() || (metaNames.empty() && (!unsupportedNames || unsupportedNames->empty())))
                return;

            // Every name owns one graph row and receives its final target flag below.
            blockedCalls_ = std::make_unique_for_overwrite<uint8_t[]>(edges_.size());
            for (size_t index = 0; index < names_.size(); ++index)
            {
                const AutoInlineName& name = names_[index];
                blockedCalls_[index]       = metaNames.contains(name) || (unsupportedNames && unsupportedNames->contains(name)) ? BLOCKED_TARGET : 0;
            }

            for (size_t source = 0; source < edges_.size(); ++source)
            {
                for (const uint32_t target : edges_[source])
                {
                    // Only direct edges count. A blocked caller does not itself become
                    // an unsupported target for the next wrapper in a call chain.
                    if (blockedCalls_[target] & BLOCKED_TARGET)
                    {
                        blockedCalls_[source] |= BLOCKED_CALLER;
                        break;
                    }
                }
            }
        }

        void prepareConstraints(const AutoInlineNameSet& metaNames, const AutoInlineNameSet* unsupportedNames)
        {
            if (constraintsPrepared_)
                return;

            findCycles();
            findBlockedCalls(metaNames, unsupportedNames);
            constraintsPrepared_ = true;
        }

        InlineConstraint inlineConstraint(const AutoInlineName& name) const
        {
            const uint32_t* index = nameIndices_.find(name.text, name.hash);
            if (!index)
                return InlineConstraint::None;

            // A blocked call leaves the existing flags alone, even when its caller is cyclic.
            if (blockedCalls_ && (blockedCalls_[*index] & BLOCKED_CALLER))
                return InlineConstraint::BlockedCall;

            return cyclic_[*index] ? InlineConstraint::Cycle : InlineConstraint::None;
        }

        // A call directly inside a recursive component is repeated like a loop
        // body. Keep this name-based fact as a cost heuristic, never a type proof.
        void markRecursiveCallees(AutoInlineNameMap<AutoInlineCallInfo>& callInfo)
        {
            // Tarjan removed every node from its stack. Its membership bits are
            // all clear and no longer queried, so reuse them for the callees.
            SWC_ASSERT(stack_.empty());
            auto& repeated = onStack_;
            for (uint32_t source = 0; source < edges_.size(); ++source)
                if (cyclic_[source])
                    for (const uint32_t target : edges_[source])
                        repeated[target] = true;

            for (size_t index = 0; index < names_.size(); ++index)
                if (repeated[index])
                    callInfo[names_[index]].inRecursion = true;
        }

    private:
        static constexpr uint8_t BLOCKED_TARGET = 1;
        static constexpr uint8_t BLOCKED_CALLER = 2;

        uint32_t indexOf(const AutoInlineName& name)
        {
            const auto [index, inserted] = nameIndices_.try_emplace(name.text, name.hash, static_cast<uint32_t>(edges_.size()));
            if (inserted)
            {
                edges_.emplace_back();
                names_.push_back(name);
            }

            return *index;
        }

        uint32_t connect(const uint32_t nodeIndex)
        {
            // Only this invocation and its parent consume the low link.
            const uint32_t index = nextIndex_++;
            indices_[nodeIndex]  = index;
            uint32_t lowLink     = index;
            stack_.push_back(nodeIndex);
            onStack_[nodeIndex] = true;

            for (const uint32_t targetIndex : edges_[nodeIndex])
            {
                if (indices_[targetIndex] == UINT32_MAX)
                {
                    lowLink = std::min(lowLink, connect(targetIndex));
                }
                else if (onStack_[targetIndex])
                    lowLink = std::min(lowLink, indices_[targetIndex]);
            }

            if (lowLink != index)
                return lowLink;

            // The root is the only member exactly when it is already on top of the stack.
            const bool isCycle = stack_.back() != nodeIndex || std::ranges::find(edges_[nodeIndex], nodeIndex) != edges_[nodeIndex].end();
            for (;;)
            {
                const uint32_t memberIndex = stack_.back();
                stack_.pop_back();
                onStack_[memberIndex] = false;
                if (isCycle)
                    cyclic_[memberIndex] = true;
                if (memberIndex == nodeIndex)
                    break;
            }
            return lowLink;
        }

        StringMap<uint32_t>                nameIndices_;
        std::vector<AutoInlineName>        names_;
        std::vector<SmallVector<uint32_t>> edges_;
        std::vector<uint32_t>              indices_;
        std::vector<bool>                  onStack_;
        std::vector<bool>                  cyclic_;
        std::unique_ptr<uint8_t[]>         blockedCalls_;
        bool                               constraintsPrepared_ = false;
        SmallVector<uint32_t>              stack_;
        uint32_t                           nextIndex_ = 0;
    };

    // Generated snippets arrive after the module-wide parse barrier, while sema may already be
    // reading the owner Ast. Preserve the former leaf-only decision within the fresh root instead
    // of consulting or mutating the concurrently analysed module graph.
    void finalizeGeneratedAutoInlineCandidates(Ast& ast, const AstNodeRef rootRef)
    {
        Ast::visit(ast, rootRef, [&](AstNodeRef nodeRef, const AstNode& node) {
            const auto* decl = node.safeCast<AstFunctionDecl>();
            if (!decl || decl->autoInlineCost > K_AUTO_INLINE_MAX_BODY_TOKENS || decl->autoInlineHasNotNull)
                return Ast::VisitResult::Continue;

            if (!decl->hasFlag(AstFunctionFlagsE::AutoInlineHasCalls))
                ast.node<AstNodeId::FunctionDecl>(nodeRef)->addFlag(AstFunctionFlagsE::AutoInlineBody);
            return Ast::VisitResult::Continue;
        });
    }

    void collectMetaFunctionName(const Ast& ast, const AstNode& node, AutoInlineNameSet& outNames)
    {
        const auto* attributes = node.safeCast<AstAttributeList>();
        if (!attributes || attributes->nodeBodyRef.isInvalid() || !ast.hasNode(attributes->nodeBodyRef))
            return;

        const auto* decl = ast.node(attributes->nodeBodyRef).safeCast<AstFunctionDecl>();
        if (!decl || decl->tokNameRef.isInvalid())
            return;

        const auto attributesView = ast.nodeSpan(attributes->spanChildrenRef);
        for (auto chunk = attributesView.chunksBegin(); chunk != attributesView.chunksEnd(); ++chunk)
        {
            const std::span attributeRefs(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count);
            for (const AstNodeRef attributeRef : attributeRefs)
            {
                if (attributeRef.isInvalid() || !ast.hasNode(attributeRef))
                    continue;
                const auto* attribute = ast.node(attributeRef).safeCast<AstAttribute>();
                if (!attribute)
                    continue;

                const std::string_view attributeName = autoInlineCallName(ast, attribute->nodeCallRef).text;
                if (attributeName == "Macro" || attributeName == "Mixin")
                {
                    outNames.insert(autoInlineName(ast.srcView(), decl->tokNameRef));
                    return;
                }
            }
        }
    }
}

void Parser::finalizeAutoInlineCandidates(const std::span<Ast* const> moduleAsts)
{
    AutoInlineNameSet                                   metaFunctionNames;
    AutoInlineNameMap<AutoInlineCallInfo>               callInfo;
    AutoInlineNameMap<uint32_t>                         useCounts;
    std::unordered_map<const Ast*, AutoInlineCallGraph> callGraphs;
    std::unordered_map<const Ast*, AutoInlineNameSet>   unsupportedFunctionNames;
    // Every function declaration this walk meets, per Ast. The decisions below are taken
    // declaration by declaration, so they read this list instead of walking each tree again.
    std::vector<std::vector<AstNodeRef>> functionDecls(moduleAsts.size());
    for (size_t astIndex = 0; astIndex < moduleAsts.size(); ++astIndex)
    {
        const Ast* ast = moduleAsts[astIndex];
        if (!ast || ast->root().isInvalid())
            continue;

        struct PendingNode
        {
            AstNodeRef nodeRef;
            bool       inLoop = false;
            // The function whose body this node is part of, for the call graph.
            uint32_t bodyOf = AutoInlineCallGraph::K_NO_FUNCTION;
        };

        AutoInlineCallGraph*     callGraph = nullptr;
        SmallVector<PendingNode> pending;
        SmallVector<AstNodeRef>  children;
        pending.push_back({.nodeRef = ast->root()});
        while (!pending.empty())
        {
            const auto [nodeRef, parentInLoop, bodyOf] = pending.back();
            pending.pop_back();
            const AstNode& node = ast->node(nodeRef);
            collectMetaFunctionName(*ast, node, metaFunctionNames);
            const bool inLoop = parentInLoop || node.is(AstNodeId::WhileStmt) || node.is(AstNodeId::ForeachStmt) ||
                                node.is(AstNodeId::ForStmt) || node.is(AstNodeId::ParallelForStmt) || node.is(AstNodeId::InfiniteLoopStmt);

            // A declaration starts over: only its own body belongs to it, and nothing under it
            // belongs to the function it is declared in.
            uint32_t    childrenBodyOf = bodyOf;
            AstNodeRef  ownBodyRef     = AstNodeRef::invalid();
            uint32_t    ownIndex       = AutoInlineCallGraph::K_NO_FUNCTION;
            const auto* decl           = node.safeCast<AstFunctionDecl>();
            if (decl)
            {
                const bool inlineCandidate = decl->autoInlineCost <= K_AUTO_INLINE_LAST_CALL_COST && decl->tokNameRef.isValid();
                if (inlineCandidate)
                    functionDecls[astIndex].push_back(nodeRef);
                childrenBodyOf = AutoInlineCallGraph::K_NO_FUNCTION;
                ownBodyRef     = decl->nodeBodyRef;
                // Bodyless declarations have no outgoing edges. A call creates its
                // target row on demand, retaining the same unsupported-call checks.
                if (ownBodyRef.isValid())
                {
                    if (!callGraph)
                        callGraph = &callGraphs[ast];
                    ownIndex = callGraph->addFunction(*ast, *decl);
                }
                if (decl->autoInlineCost == UINT32_MAX && decl->tokNameRef.isValid())
                    unsupportedFunctionNames[ast].insert(autoInlineName(ast->srcView(), decl->tokNameRef));
            }

            if (node.is(AstNodeId::Identifier))
                useCounts[autoInlineName(ast->srcView(), node.tokRef())]++;

            const auto* call = node.safeCast<AstCallExpr>();
            if (call)
            {
                const AutoInlineName name = autoInlineCallName(*ast, call->nodeExprRef);
                if (!name.empty())
                {
                    auto& info = callInfo[name];
                    info.count++;
                    if (inLoop)
                        info.inLoop = true;
                    if (bodyOf != AutoInlineCallGraph::K_NO_FUNCTION)
                        callGraph->addCall(bodyOf, name);
                }
            }

            children.clear();
            node.collectChildrenFromAst(children, *ast);
            for (const AstNodeRef childRef : std::ranges::reverse_view(children))
            {
                if (childRef.isValid())
                    pending.push_back({.nodeRef = childRef, .inLoop = inLoop, .bodyOf = decl && childRef == ownBodyRef ? ownIndex : childrenBodyOf});
            }
        }
    }

    // Recursive callers can live in a different source file from their small
    // helper. Prepare every graph before selecting declarations in any Ast.
    // Cyclic candidates stay out: waiting for their analyzed bodies would
    // otherwise turn runtime recursion into a semantic-analysis wait cycle.
    for (auto& [ast, graph] : callGraphs)
    {
        const auto unsupportedIt = unsupportedFunctionNames.find(ast);
        graph.prepareConstraints(metaFunctionNames, unsupportedIt == unsupportedFunctionNames.end() ? nullptr : &unsupportedIt->second);
        graph.markRecursiveCallees(callInfo);
    }

    for (size_t astIndex = 0; astIndex < moduleAsts.size(); ++astIndex)
    {
        Ast* ast = moduleAsts[astIndex];
        if (!ast || ast->root().isInvalid() || functionDecls[astIndex].empty())
            continue;

        const auto callGraphIt = callGraphs.find(ast);

        for (const AstNodeRef nodeRef : functionDecls[astIndex])
        {
            auto*       mutableDecl = ast->node<AstNodeId::FunctionDecl>(nodeRef);
            const auto& decl        = *mutableDecl;

            const AutoInlineName name        = autoInlineName(ast->srcView(), decl.tokNameRef);
            const bool           bodyHasCall = decl.hasFlag(AstFunctionFlagsE::AutoInlineHasCalls);
            // Calls to macros and mixins keep their existing expansion context. Re-sema of an
            // inlined wrapper can also expand an explicitly-inline callee. If that
            // callee owns a closure, local function, error-management scope, or another construct
            // the parser already rejected, moving the wrapper merely hides the same unsupported
            // materialization one call deeper.
            if (bodyHasCall && callGraphIt != callGraphs.end())
            {
                const auto constraint = callGraphIt->second.inlineConstraint(name);
                if (constraint == AutoInlineCallGraph::InlineConstraint::BlockedCall)
                    continue;
                if (constraint == AutoInlineCallGraph::InlineConstraint::Cycle)
                {
                    mutableDecl->flags().remove(AstFunctionFlagsE::AutoInlineBody);
                    continue;
                }
            }

            const AutoInlineCallInfo* info             = callInfo.find(name);
            bool                      hasLastCallBonus = false;
            if (info && info->count == 1)
            {
                const uint32_t* useCount = useCounts.find(name);
                hasLastCallBonus         = useCount && *useCount == 1;
            }
            const bool repeatedLastCall = hasLastCallBonus && (info->inLoop || info->inRecursion);
            if (repeatedLastCall)
                mutableDecl->autoInlineRepeatedCall = true;
            if (decl.autoInlineHasNotNull && !repeatedLastCall)
                continue;

            // Volunteer a small wrapper with calls when at least one site is in a loop.
            // Bound total duplication, including its cold call sites.
            const bool hotCallBody = bodyHasCall && decl.autoInlineCost <= K_AUTO_INLINE_MAX_BODY_TOKENS &&
                                     info &&
                                     uint64_t{decl.autoInlineCost} * info->count <= 2 * K_AUTO_INLINE_MAX_BODY_TOKENS &&
                                     info->inLoop;
            if ((!bodyHasCall && decl.autoInlineCost <= K_AUTO_INLINE_MAX_BODY_TOKENS) || hotCallBody || hasLastCallBonus)
                mutableDecl->addFlag(AstFunctionFlagsE::AutoInlineBody);
        }
    }
}

AstNodeRef Parser::parseGeneratedValue(const ParserGeneratedMode mode)
{
    switch (mode)
    {
        case ParserGeneratedMode::TopLevel:
            return parseTopLevelStmt();

        case ParserGeneratedMode::Embedded:
            return parseStatementInBlock();

        case ParserGeneratedMode::Aggregate:
            return parseAggregateValue();

        case ParserGeneratedMode::Enum:
            return parseEnumValue();
    }

    SWC_UNREACHABLE();
}

AstNodeRef Parser::parseGeneratedContent(const ParserGeneratedMode mode)
{
    SmallVector<AstNodeRef> childrenRefs;
    const TokenRef          containerTokRef = ref();
    const AstNodeId         separatorNodeId = mode == ParserGeneratedMode::Aggregate ? AstNodeId::AggregateBody : mode == ParserGeneratedMode::Enum ? AstNodeId::EnumBody
                                                                                                                                                    : AstNodeId::TopLevelBlock;

    // Generated snippets are parsed without an explicit enclosing token pair. Stop
    // on EOF or on a recovered closing delimiter that belongs to the caller.
    while (!atEnd() && isNot(TokenId::EndOfFile))
    {
        const Token*     loopStartToken = curToken_;
        const AstNodeRef childRef       = parseGeneratedValue(mode);
        if (childRef.isValid())
            childrenRefs.push_back(childRef);

        if (parseCompoundSeparator(separatorNodeId, TokenId::EndOfFile) == Result::Error)
        {
            if (isRecoveryClosingDelimiter())
                break;
        }

        if (loopStartToken == curToken_)
            consume();
    }

    const SpanRef spanChildrenRef = ast_->pushSpan(childrenRefs.span());
    switch (mode)
    {
        case ParserGeneratedMode::TopLevel:
        case ParserGeneratedMode::Embedded:
        {
            auto [nodeRef, nodePtr]  = ast_->makeNode<AstNodeId::TopLevelBlock>(containerTokRef);
            nodePtr->spanChildrenRef = spanChildrenRef;
            return nodeRef;
        }

        case ParserGeneratedMode::Aggregate:
        {
            auto [nodeRef, nodePtr]  = ast_->makeNode<AstNodeId::AggregateBody>(containerTokRef);
            nodePtr->spanChildrenRef = spanChildrenRef;
            return nodeRef;
        }

        case ParserGeneratedMode::Enum:
        {
            auto [nodeRef, nodePtr]  = ast_->makeNode<AstNodeId::EnumBody>(containerTokRef);
            nodePtr->spanChildrenRef = spanChildrenRef;
            return nodeRef;
        }
    }

    SWC_UNREACHABLE();
}

AstNodeRef Parser::parseGenerated(TaskContext& ctx, Ast& ast, SourceView& srcView, const ParserGeneratedMode mode, const TokenRef startTokRef)
{
    ctx_ = &ctx;
    ast_ = &ast;

    // Generated parsing temporarily swaps the owner AST source view so token/code
    // locations are wired to the generated snippet. That state lives on the shared
    // AST, so concurrent generated parses for the same source file must serialize here.
    const std::scoped_lock generatedParseLock(ast_->generatedParseMutex());

    firstToken_                     = &srcView.tokens().front();
    lastToken_                      = &srcView.tokens().back();
    curToken_                       = startTokRef.isValid() ? &srcView.tokens()[startTokRef.get()] : firstToken_;
    depthParen_                     = 0;
    depthBracket_                   = 0;
    depthCurly_                     = 0;
    lastErrorToken_                 = TokenRef::invalid();
    fwdPassMode_                    = FwdParseMode::Copy;
    fwdCurMode_                     = FwdParseMode::Copy;
    fwdDeclActive_                  = false;
    fwdSeenParam_                   = false;
    fwdStmtTrigger_                 = false;
    fwdReparseDepth_                = 0;
    closureCaptureStopDepthParen_   = 0xFFFFFFFFu;
    closureCaptureStopDepthBracket_ = 0xFFFFFFFFu;
    closureCaptureStopDepthCurly_   = 0xFFFFFFFFu;
    lastStatementRef_               = AstNodeRef::invalid();
    blockHeaderDepthParen_          = 0xFFFFFFFFu;
    blockHeaderDepthBracket_        = 0xFFFFFFFFu;
    blockHeaderDepthCurly_          = 0xFFFFFFFFu;

    SourceView*      previousSrcView = Ast::setThreadSourceViewOverride(&srcView);
    const AstNodeRef result          = parseGeneratedContent(mode);
    finalizeGeneratedAutoInlineCandidates(*ast_, result);
    Ast::setThreadSourceViewOverride(previousSrcView);

    return result;
}

void Parser::setReportArguments(Diagnostic& diag, TokenRef tokRef) const
{
    const Token& token = ast_->srcView().token(tokRef);

    // Parser diagnostics include neighboring token families so messages can explain
    // both what was seen and the local context without re-walking the token stream.
    if (token.is(TokenId::EndOfFile))
    {
        diag.addArgument(Diagnostic::ARG_TOK_FAM, Token::toFamily(token.id));
        diag.addArgument(Diagnostic::ARG_A_TOK_FAM, Token::toFamily(token.id));
    }
    else
    {
        diag.addArgument(Diagnostic::ARG_TOK, Diagnostic::tokenErrorString(*ctx_, {ast_->srcView().ref(), tokRef}));
        diag.addArgument(Diagnostic::ARG_TOK_FAM, Token::toFamily(token.id));
        diag.addArgument(Diagnostic::ARG_A_TOK_FAM, Utf8Helper::addArticleAAn(Token::toFamily(token.id)));
    }

    // Get the last non-trivia token
    if (tokRef.get() != 0)
    {
        const Token& tokenPrev = ast_->srcView().token(tokRef.offset(-1));
        diag.addArgument(Diagnostic::ARG_PREV_TOK, Diagnostic::tokenErrorString(*ctx_, {ast_->srcView().ref(), tokRef.offset(-1)}));
        diag.addArgument(Diagnostic::ARG_PREV_TOK_FAM, Token::toFamily(tokenPrev.id));
        diag.addArgument(Diagnostic::ARG_PREV_A_TOK_FAM, Utf8Helper::addArticleAAn(Token::toFamily(tokenPrev.id)));
    }

    if (tokRef.get() < ast_->srcView().tokens().size() - 1)
    {
        const Token& tokenNext = ast_->srcView().token(tokRef.offset(1));
        diag.addArgument(Diagnostic::ARG_NEXT_TOK, Diagnostic::tokenErrorString(*ctx_, {ast_->srcView().ref(), tokRef.offset(1)}));
        diag.addArgument(Diagnostic::ARG_NEXT_TOK_FAM, Token::toFamily(tokenNext.id));
        diag.addArgument(Diagnostic::ARG_NEXT_A_TOK_FAM, Utf8Helper::addArticleAAn(Token::toFamily(tokenNext.id)));
    }
}

void Parser::setReportExpected(Diagnostic& diag, TokenId expectedTknId)
{
    diag.addArgument(Diagnostic::ARG_EXPECT_TOK, Token::toName(expectedTknId));
    diag.addArgument(Diagnostic::ARG_EXPECT_TOK_FAM, Token::toFamily(expectedTknId));
    diag.addArgument(Diagnostic::ARG_EXPECT_A_TOK_FAM, Utf8Helper::addArticleAAn(Token::toFamily(expectedTknId)));
}

void Parser::setReportSymbol(Diagnostic& diag, TokenRef tokRef) const
{
    if (!tokRef.isValid())
        return;

    diag.addArgument(Diagnostic::ARG_SYM, Diagnostic::tokenErrorString(*ctx_, {ast_->srcView().ref(), tokRef}));
}

Diagnostic Parser::reportExpectedControlBlock(TokenRef tknRefAfterHeader)
{
    // 'if x = 1' is a comparison written with the assignment operator, not a missing block.
    if (id() == TokenId::SymEqual)
        return reportError(DiagnosticId::parser_err_assign_in_condition, ref());

    Diagnostic diag = reportError(DiagnosticId::parser_err_expected_control_block, tknRefAfterHeader);
    diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, ref()), DiagnosticId::parser_note_controlled_statement, DiagnosticSeverity::Note);
    return diag;
}

void Parser::reportEmptySwitchCase(AstNodeRef caseRef, TokenRef boundaryRef, DiagnosticId noteId)
{
    Diagnostic diag = reportError(DiagnosticId::parser_err_empty_case, caseRef);
    if (boundaryRef.isValid() && ast_->srcView().token(boundaryRef).id != TokenId::EndOfFile)
        diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, boundaryRef), noteId, DiagnosticSeverity::Note);
    diag.report(*ctx_);
}

void Parser::reportEmptySwitchBody(TokenRef openRef, TokenRef closeRef)
{
    Diagnostic diag = reportError(DiagnosticId::parser_err_switch_missing_case, openRef);
    if (closeRef.isValid() && ast_->srcView().token(closeRef).id != TokenId::EndOfFile)
        diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, closeRef), DiagnosticId::parser_note_switch_body_ends_here, DiagnosticSeverity::Note);
    diag.report(*ctx_);
}

void Parser::setReportArgumentCount(Diagnostic& diag, TokenRef calleeRef, uint32_t expectedCount, uint32_t actualCount, bool atLeast) const
{
    setReportSymbol(diag, calleeRef);
    diag.addArgument(Diagnostic::ARG_COUNT, expectedCount);
    diag.addArgument(Diagnostic::ARG_VALUE, actualCount);
    Utf8 expectedWhat = atLeast ? Utf8("at least ") : Utf8{};
    expectedWhat += std::to_string(expectedCount);
    expectedWhat += expectedCount == 1 ? " argument" : " arguments";
    diag.addArgument(Diagnostic::ARG_WHAT, expectedWhat);
}

Diagnostic Parser::reportArgumentCountError(DiagnosticId id, TokenRef calleeRef, TokenRef errorRef, uint32_t expectedCount, uint32_t actualCount, bool atLeast)
{
    Diagnostic diag = reportError(id, errorRef);
    setReportArgumentCount(diag, calleeRef, expectedCount, actualCount, atLeast);
    return diag;
}

Diagnostic Parser::reportArgumentCountError(DiagnosticId id, TokenRef calleeRef, AstNodeRef errorRef, uint32_t expectedCount, uint32_t actualCount, bool atLeast)
{
    Diagnostic diag = reportError(id, errorRef);
    setReportArgumentCount(diag, calleeRef, expectedCount, actualCount, atLeast);
    return diag;
}

void Parser::tryEnhanceUnexpectedToken(Diagnostic& diag, TokenRef tknRef) const
{
    auto expectedOpening = TokenId::Invalid;

    // A stray closing delimiter is usually clearer as "no matching opening" than as
    // a generic unexpected-token error. Depth counters tell whether we are inside a
    // matching construct at the current recovery point.
    switch (ast_->srcView().token(tknRef).id)
    {
        case TokenId::SymRightParen:
            if (!depthParen_)
                expectedOpening = TokenId::SymLeftParen;
            break;

        case TokenId::SymRightBracket:
            if (!depthBracket_)
                expectedOpening = TokenId::SymLeftBracket;
            break;

        case TokenId::SymRightCurly:
            if (!depthCurly_)
                expectedOpening = TokenId::SymLeftCurly;
            break;

        default:
            break;
    }

    if (expectedOpening == TokenId::Invalid)
        return;

    setReportExpected(diag, expectedOpening);
    if (diag.last().hasSpans())
        diag.last().span(0).messageId = DiagnosticId::parser_note_no_matching_opening;
}

void Parser::enhanceReportError(Diagnostic& diag, DiagnosticId id, TokenRef tknRef) const
{
    if (id == DiagnosticId::parser_err_unexpected_token)
        tryEnhanceUnexpectedToken(diag, tknRef);
    else if (id == DiagnosticId::parser_err_cstyle_logical_op)
    {
        std::string_view op;
        const TokenId    tokId = ast_->srcView().token(tknRef).id;
        if (tokId == TokenId::SymAmpersandAmpersand)
        {
            diag.addArgument(Diagnostic::ARG_VALUE, "and");
            op = "&&";
        }
        else if (tokId == TokenId::SymPipePipe)
        {
            diag.addArgument(Diagnostic::ARG_VALUE, "or");
            op = "||";
        }
        else if (tokId == TokenId::SymBang)
        {
            diag.addArgument(Diagnostic::ARG_VALUE, "not");
            op = "!";
        }
        if (!op.empty())
            diag.addReplaceEdit(op, tokId == TokenId::SymBang ? "not " : tokId == TokenId::SymPipePipe ? "or"
                                                                                                       : "and");
    }
    else if (id == DiagnosticId::parser_err_var_struct)
        diag.addRemoveEdit("var");
    else if (id == DiagnosticId::parser_err_interface_method_must_use_mtd)
        diag.addReplaceEdit("func", "mtd");
}

void Parser::finishReportError(Diagnostic& diag, TokenRef tknRef)
{
    if (tknRef == lastErrorToken_ || fwdReparseDepth_ > 0)
        diag.setSilent(true);
    lastErrorToken_ = tknRef;
}

Diagnostic Parser::reportError(DiagnosticId id, TokenRef tknRef)
{
    Diagnostic diag = Diagnostic::get(id, ast_->srcView().fileRef());
    setReportArguments(diag, tknRef);
    diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, tknRef), "");
    enhanceReportError(diag, id, tknRef);
    finishReportError(diag, tknRef);

    return diag;
}

Diagnostic Parser::reportError(DiagnosticId id, AstNodeRef nodeRef)
{
    Diagnostic diag = Diagnostic::get(id, ast_->srcView().fileRef());
    if (!nodeRef.isValid())
    {
        const TokenRef tknRef = ref();
        setReportArguments(diag, tknRef);
        diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, tknRef), "");

        finishReportError(diag, tknRef);
        return diag;
    }

    const AstNode& node   = ast_->node(nodeRef);
    const TokenRef tknRef = node.tokRef();
    setReportArguments(diag, tknRef);
    const SourceCodeRange codeRange = node.codeRangeWithChildren(*ctx_, *ast_);
    diag.last().addSpan(codeRange, "");
    enhanceReportError(diag, id, tknRef);
    finishReportError(diag, tknRef);

    return diag;
}

void Parser::raiseError(DiagnosticId id, TokenRef tknRef)
{
    const Diagnostic diag = reportError(id, tknRef);
    diag.report(*ctx_);
}

// Points at the modifier `tknRef` conflicts with. An exact repetition can simply be removed.
void Parser::reportRepeatedModifier(DiagnosticId id, TokenRef tknRef, TokenRef previousRef)
{
    Diagnostic diag = reportError(id, tknRef);
    if (id == DiagnosticId::parser_err_duplicated_modifier)
        diag.addRemoveEdit(ast_->srcView().tokenString(tknRef));
    diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, previousRef), DiagnosticId::parser_note_other_def, DiagnosticSeverity::Note);
    diag.report(*ctx_);
}

// A '{' left open is usually not the one the end of file reports: an inner block that lost its
// '}' takes the one meant for its parent, so the outermost brace is the one found unclosed. The
// inner brace shows itself by a '}' that does not line up with the line that opened it.
TokenRef Parser::findMisalignedInnerOpening(TokenRef openRef) const
{
    const SourceView&     srcView = ast_->srcView();
    const uint32_t        count   = static_cast<uint32_t>(srcView.tokens().size());
    SmallVector<TokenRef> opens;
    SmallVector<uint32_t> indents;
    uint32_t              indent = 0;
    for (uint32_t i = openRef.get() + 1; i < count; ++i)
    {
        const TokenRef tokRef{i};
        const Token&   tok = srcView.token(tokRef);
        if (tok.startsLine())
            indent = tok.codeRange(*ctx_, srcView).column;

        if (tok.id == TokenId::SymLeftCurly)
        {
            opens.push_back(tokRef);
            indents.push_back(indent);
        }
        else if (tok.id == TokenId::SymRightCurly && !opens.empty())
        {
            const TokenRef innerRef    = opens.back();
            const uint32_t innerIndent = indents.back();
            opens.pop_back();
            indents.pop_back();
            if (tok.startsLine() && tok.codeRange(*ctx_, srcView).column != innerIndent)
                return innerRef;
        }
    }

    return TokenRef::invalid();
}

void Parser::raiseExpected(DiagnosticId id, TokenRef tknRef, TokenId tknExpected)
{
    Diagnostic diag = reportError(id, tknRef);
    setReportExpected(diag, tknExpected);
    if (id == DiagnosticId::parser_err_expected_closing && diag.last().hasSpans())
    {
        diag.last().span(0).messageId = DiagnosticId::parser_note_opening;
        if (tknExpected == TokenId::SymRightCurly && is(TokenId::EndOfFile))
        {
            if (const TokenRef innerRef = findMisalignedInnerOpening(tknRef); innerRef.isValid())
            {
                diag.addNote(DiagnosticId::parser_note_unclosed_candidate);
                diag.last().setSrcView(&ast_->srcView());
                diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, innerRef), "");
            }
        }
    }
    diag.report(*ctx_);
}

bool Parser::skipTo(const SmallVector<TokenId>& targets, SkipUntilFlags flags)
{
    return skip(targets, flags);
}

bool Parser::skipAfter(const SmallVector<TokenId>& targets, SkipUntilFlags flags)
{
    return skip(targets, flags | SkipUntilFlagsE::Consume);
}

bool Parser::skip(const SmallVector<TokenId>& targets, SkipUntilFlags flags)
{
    int            parenDepth   = 0;
    int            bracketDepth = 0;
    int            curlyDepth   = 0;
    const TokenRef refStart     = ref();

    while (!atEnd())
    {
        if (flags.has(SkipUntilFlagsE::EolBefore) && tok().startsLine() && refStart != ref())
            break;

        const bool atTopLevel = (parenDepth | bracketDepth | curlyDepth) == 0;

        if (atTopLevel)
        {
            // Stop at any target token (top level only).
            if (std::ranges::find(targets, id()) != targets.end())
            {
                if (flags.has(SkipUntilFlagsE::Consume))
                    consume();
                return true;
            }
        }

        // Update delimiter depths first (so we won't prematurely stop
        // on a target that appears inside a nested construct).
        updateDelimiterDepth(id(), parenDepth, bracketDepth, curlyDepth);

        // Never let depths go negative (keeps recovery robust even on stray closers).
        parenDepth   = std::max(parenDepth, 0);
        bracketDepth = std::max(bracketDepth, 0);
        curlyDepth   = std::max(curlyDepth, 0);

        consume();
    }

    // Hit EOF without finding a sync point.
    return false;
}

TokenRef Parser::consumeAssert(TokenId id)
{
    SWC_ASSERT(is(id));
    return consume();
}

TokenRef Parser::consume()
{
    if (atEnd())
        return TokenRef::invalid();
    const TokenRef result = ref();
    updateDelimiterDepth(id(), depthParen_, depthBracket_, depthCurly_);

    curToken_++;
    return result;
}

TokenRef Parser::consumeIf(TokenId id)
{
    if (atEnd() || isNot(id))
        return TokenRef::invalid();
    return consume();
}

TokenRef Parser::expectAndConsume(TokenId id, DiagnosticId diagId)
{
    if (is(id))
        return consume();

    Diagnostic diag = reportError(diagId, ref());
    setReportExpected(diag, id);

    if (id == TokenId::Identifier && tok().id == TokenId::KwdUnnamed)
    {
        diag.last().span(0).messageId = DiagnosticId::parser_note_unnamed_not_a_name;
        diag.addElement(DiagnosticId::parser_help_unnamed_not_a_name);
    }
    else if (id == TokenId::Identifier && tok().id == TokenId::SymQuestion)
    {
        diag.last().span(0).messageId = DiagnosticId::parser_note_question_not_a_binding;
        diag.addElement(DiagnosticId::parser_help_question_not_a_binding);
    }
    else if (id == TokenId::Identifier && Token::isSpecialWord(tok().id))
        diag.last().span(0).messageId = DiagnosticId::parser_note_reserved_identifier;

    diag.report(*ctx_);
    return TokenRef::invalid();
}

TokenRef Parser::expectAndConsumeClosing(TokenId closeId, TokenRef openRef, std::initializer_list<TokenId> skipIds, bool skipToEol)
{
    if (is(closeId))
        return consume();

    const TokenId openId = Token::toRelated(closeId);
    const Token&  tok    = ast_->srcView().token(openRef);

    if (tok.id == openId)
    {
        Diagnostic diag = reportError(DiagnosticId::parser_err_expected_closing_before, ref());
        setReportExpected(diag, closeId);
        if (diag.last().hasSpans())
            diag.last().span(0).messageId = DiagnosticId::parser_note_insert_missing_closing;
        diag.last().addSpan(tok.codeRange(*ctx_, ast_->srcView()), DiagnosticId::parser_note_opening, DiagnosticSeverity::Note);
        diag.report(*ctx_);
    }

    SmallVector<TokenId> skip(skipIds);
    if (skip.empty())
    {
        skip.push_back(TokenId::SymSemiColon);
        skip.push_back(TokenId::SymLeftCurly);
    }

    skip.push_back(closeId);
    skipTo(skip, skipToEol ? SkipUntilFlagsE::EolBefore : SkipUntilFlagsE::Zero);

    consumeIf(closeId);
    return TokenRef::invalid();
}

void Parser::expectEndStatement()
{
    if (tok().startsLine() || is(TokenId::EndOfFile))
        return;
    if (isAny(TokenId::SymRightCurly, TokenId::SymRightParen, TokenId::SymRightBracket))
        return;
    // Trailing code literal of the preceding call: 'call(args) #code(a, b) { ... }'
    if (is(TokenId::CompilerCode))
        return;
    if (consumeIf(TokenId::SymSemiColon).isValid())
        return;

    // A comma cannot start a statement, so inserting ';' cannot repair this boundary.
    if (is(TokenId::SymComma))
        raiseError(DiagnosticId::parser_err_unexpected_token, ref());
    else
    {
        const Diagnostic diag      = reportError(DiagnosticId::parser_err_expected_sep_stmt, ref().offset(-1));
        SourceCodeRange  codeRange = curToken_[-1].codeRange(*ctx_, ast_->srcView());
        codeRange.column += codeRange.len;
        codeRange.offset += codeRange.len;
        codeRange.len = 1;
        diag.last().addSpan(codeRange, "");
        diag.last().addSpan(ast_->srcView().tokenCodeRange(*ctx_, ref()), DiagnosticId::parser_note_next_statement, DiagnosticSeverity::Note);
        diag.report(*ctx_);
    }
    skipTo({TokenId::SymRightCurly, TokenId::SymRightParen, TokenId::SymRightBracket, TokenId::SymSemiColon}, SkipUntilFlagsE::EolBefore);
}

void Parser::parse(TaskContext& ctx, Ast& ast)
{
    ctx_ = &ctx;
    ast_ = &ast;

    firstToken_                     = &ast_->srcView().tokens().front();
    lastToken_                      = &ast_->srcView().tokens().back();
    curToken_                       = firstToken_;
    closureCaptureStopDepthParen_   = 0xFFFFFFFFu;
    closureCaptureStopDepthBracket_ = 0xFFFFFFFFu;
    closureCaptureStopDepthCurly_   = 0xFFFFFFFFu;
    lastStatementRef_               = AstNodeRef::invalid();
    blockHeaderDepthParen_          = 0xFFFFFFFFu;
    blockHeaderDepthBracket_        = 0xFFFFFFFFu;
    blockHeaderDepthCurly_          = 0xFFFFFFFFu;

    // Force the first node to be invalid, so that AstNodeRef 0 is invalid
    (void) ast_->makeNode<AstNodeId::Invalid>(TokenRef::invalid());

    ast_->setRoot(parseFile());
    ast_->captureParsedNodeBoundary();
}

SWC_END_NAMESPACE();

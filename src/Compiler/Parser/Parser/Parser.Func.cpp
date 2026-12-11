#include "pch.h"
#include "Compiler/Parser/Parser/Parser.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    struct AutoInlineBodyShape
    {
        uint32_t numCalls        = 0;
        bool     blocked         = false;
        bool     staticStorage   = false;
        bool     hasNotNull      = false;
        bool     implicitMembers = false;
    };

    // Local functions and closures rebind outer-scope accesses and own distinct code symbols.
    // Inlining shifts locals into the caller's frame and changes `#offsetof(local)`.
    // A method can be considered for implicit member access after its receiver is resolved.
    void measureAutoInlineBody(AutoInlineBodyShape& result, const Ast& ast, AstNodeRef nodeRef, const Token* firstToken, bool isMethod)
    {
        if (nodeRef.isInvalid() || !ast.hasNode(nodeRef))
            return;

        const AstNode& node = ast.node(nodeRef);
        if (node.is(AstNodeId::AutoMemberAccessExpr))
        {
            result.implicitMembers = true;
            if (!isMethod)
            {
                result.blocked = true;
                return;
            }
        }

        // `try`/`catch`/`expect` record fallibility on their lexical owner while their managed
        // child is analysed. Moving the whole construct into a caller can make that owner finish
        // before the cloned fallible call publishes its state, so leave error-management scopes
        // to explicit inlining until their payload is remapped with the clone.
        if (node.is(AstNodeId::ErrorManagementExpr) || node.is(AstNodeId::ErrorManagementStmt))
        {
            if (node.is(AstNodeId::ErrorManagementExpr) && Token::isPresenceAssertion(firstToken[node.tokRef().get()].id))
                result.hasNotNull = true;
            else
            {
                result.blocked = true;
                return;
            }
        }

        // A `global` or `tls` declaration owns one storage for the whole program, and cloning
        // the body gives every copy a storage of its own.
        const AstVarDeclBase* varDecl = node.safeCast<AstSingleVarDecl>();
        if (!varDecl)
            varDecl = node.safeCast<AstMultiVarDecl>();
        if (varDecl && (varDecl->hasStorageFlag(AstVarStorageFlagsE::Global) || varDecl->hasStorageFlag(AstVarStorageFlagsE::Tls)))
        {
            result.staticStorage = true;
            result.blocked       = true;
            return;
        }

        if (node.is(AstNodeId::CallExpr))
            result.numCalls++;
        else if (const auto* intrinsic = node.safeCast<AstIntrinsicCallExpr>())
        {
            // A runtime-sized memory intrinsic becomes a call during code generation.
            // The size is unknown at parse time, so price the possible call here.
            switch (intrinsic->intrinsicId)
            {
                case TokenId::IntrinsicMemCpy:
                case TokenId::IntrinsicMemMove:
                case TokenId::IntrinsicMemSet:
                case TokenId::IntrinsicMemCmp:
                    result.numCalls++;
                    break;
                default:
                    break;
            }
        }
        else if (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
        {
            result.blocked = true;
            return;
        }

        if (node.is(AstNodeId::CompilerCallOne) && firstToken[node.tokRef().get()].id == TokenId::CompilerOffsetOf)
        {
            result.blocked = true;
            return;
        }

        SmallVector<AstNodeRef> children;
        node.collectChildrenFromAst(children, ast);
        for (const AstNodeRef childRef : children)
        {
            measureAutoInlineBody(result, ast, childRef, firstToken, isMethod);
            if (result.blocked)
                break;
        }
    }
}

// Measure the body's stable parse-time cost. Sema rewrites body nodes in place, so the same walk
// run during analysis can read nodes whose id and payload disagree.
void Parser::classifyAutoInlineBody(AstFunctionDecl& decl, TokenRef bodyStartRef) const
{
    if (decl.nodeBodyRef.isInvalid() || bodyStartRef.isInvalid())
        return;

    const TokenRef bodyEndRef = ref();
    if (bodyEndRef.isInvalid() || bodyEndRef.get() < bodyStartRef.get())
        return;

    AutoInlineBodyShape shape;
    measureAutoInlineBody(shape, *ast_, decl.nodeBodyRef, firstToken_, decl.hasFlag(AstFunctionFlagsE::Method));
    decl.ownsStaticStorage            = shape.staticStorage;
    decl.autoInlineHasNotNull         = shape.hasNotNull;
    decl.autoInlineHasImplicitMembers = shape.implicitMembers;
    if (shape.numCalls)
        decl.addFlag(AstFunctionFlagsE::AutoInlineHasCalls);
    if (shape.blocked)
        return;

    const uint64_t cost = static_cast<uint64_t>(bodyEndRef.get() - bodyStartRef.get()) +
                          static_cast<uint64_t>(shape.numCalls) * K_AUTO_INLINE_CALL_PENALTY;
    // Resolving all implicit members costs a body walk per expansion. Keep
    // those methods within the small leaf budget.
    if (shape.implicitMembers && (shape.numCalls || cost > K_AUTO_INLINE_MAX_BODY_TOKENS))
        return;
    if (cost <= UINT32_MAX)
        decl.autoInlineCost = static_cast<uint32_t>(cost);
}

AstNodeRef Parser::parseClosureArg()
{
    EnumFlags flags = AstClosureArgumentFlagsE::Zero;

    // `var` marks the captured copy writable. Without it the copy is read-only, so a closure
    // that keeps state says so at the capture rather than at the first assignment.
    const TokenRef tokStart = ref();
    if (consumeIf(TokenId::KwdVar).isValid())
        flags.add(AstClosureArgumentFlagsE::Var);
    if (consumeIf(TokenId::KwdRef).isValid())
        flags.add(AstClosureArgumentFlagsE::Address);

    auto [nodeRef, nodePtr]    = ast_->makeNode<AstNodeId::ClosureArgument>(tokStart);
    nodePtr->flags()           = flags;
    nodePtr->tokAliasNameRef   = TokenRef::invalid();
    nodePtr->nodeIdentifierRef = AstNodeRef::invalid();

    if (is(TokenId::Identifier) && nextIs(TokenId::SymEqual))
    {
        // Capture alias form: `name = expr`. During the expression parse, stop at
        // the capture-list delimiter depth instead of letting commas/pipes inside
        // nested calls or aggregates prematurely end the capture.
        nodePtr->tokAliasNameRef = consume();
        consumeAssert(TokenId::SymEqual);
        const PushContextFlags pushContext(this, ParserContextFlagsE::InClosureCapture);

        const uint32_t savedStopDepthParen   = closureCaptureStopDepthParen_;
        const uint32_t savedStopDepthBracket = closureCaptureStopDepthBracket_;
        const uint32_t savedStopDepthCurly   = closureCaptureStopDepthCurly_;

        closureCaptureStopDepthParen_   = depthParen_;
        closureCaptureStopDepthBracket_ = depthBracket_;
        closureCaptureStopDepthCurly_   = depthCurly_;
        nodePtr->nodeIdentifierRef      = parseExpression();

        closureCaptureStopDepthParen_   = savedStopDepthParen;
        closureCaptureStopDepthBracket_ = savedStopDepthBracket;
        closureCaptureStopDepthCurly_   = savedStopDepthCurly;

        return nodeRef;
    }

    const PushContextFlags pushContext(this, ParserContextFlagsE::InClosureCapture);
    nodePtr->nodeIdentifierRef = parseQualifiedIdentifier();

    return nodeRef;
}

AstNodeRef Parser::parseLambdaParam(bool isType)
{
    AstNodeRef     nodeType;
    TokenRef       tokName  = TokenRef::invalid();
    EnumFlags      flags    = AstLambdaParamFlagsE::Zero;
    const TokenRef tokStart = ref();

    if (is(TokenId::CompilerType))
    {
        nodeType = parseCompilerTypeExpr();
    }
    else if (isAny(TokenId::Identifier, TokenId::KwdUnnamed) && nextIs(TokenId::SymColon))
    {
        // '_: T' declares a parameter the body leaves unnamed.
        tokName = consume();
        flags.add(AstLambdaParamFlagsE::Named);
        consumeAssert(TokenId::SymColon);
        nodeType = parseType();
    }
    else if (isType && is(TokenId::Identifier) && nextIs(TokenId::SymEqual))
    {
        tokName = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_before);
        flags.add(AstLambdaParamFlagsE::Named);
        nodeType = AstNodeRef::invalid();
    }
    else if (isType && is(TokenId::KwdUnnamed) && nextIs(TokenId::SymEqual))
    {
        tokName = consume();
        flags.add(AstLambdaParamFlagsE::Named);
        nodeType = AstNodeRef::invalid();
    }
    else if (isType)
    {
        nodeType = parseType();
    }
    else
    {
        nodeType = AstNodeRef::invalid();

        if (is(TokenId::Identifier))
        {
            tokName = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_before);
            flags.add(AstLambdaParamFlagsE::Named);
        }
        else if (is(TokenId::KwdUnnamed))
        {
            tokName = consume();
            flags.add(AstLambdaParamFlagsE::Named);
        }
        else if (!is(TokenId::SymEqual))
        {
            nodeType = parseType();
        }
    }

    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::LambdaParam>(flags.has(AstLambdaParamFlagsE::Named) ? tokName : tokStart);
    nodePtr->flags()        = flags;
    nodePtr->nodeTypeRef    = nodeType;

    const TokenRef tokAssign = consumeIf(TokenId::SymEqual);
    if (tokAssign.isValid())
        nodePtr->nodeDefaultValueRef = parseInitializerExpression(tokAssign);
    else
        nodePtr->nodeDefaultValueRef = AstNodeRef::invalid();

    return nodeRef;
}

AstNodeRef Parser::parseLambdaArgumentExpr()
{
    return parseLambdaParam(false);
}

AstNodeRef Parser::parseLambdaExpression()
{
    EnumFlags      flags    = AstFunctionFlagsE::Zero;
    const TokenRef tokStart = ref();

    if (consumeIf(TokenId::KwdMtd).isValid())
        flags.add(AstFunctionFlagsE::Method);
    else
        consumeAssert(TokenId::KwdFunc);

    // Capture
    SpanRef captureArgs = SpanRef::invalid();
    if (is(TokenId::SymPipe))
    {
        flags.add(AstFunctionFlagsE::Closure);
        captureArgs = parseCompoundContent(AstNodeId::ClosureExpr, TokenId::SymPipe);
    }
    else if (consumeIf(TokenId::SymPipePipe).isValid())
    {
        flags.add(AstFunctionFlagsE::Closure);
    }
    else if (flags.has(AstFunctionFlagsE::Method))
    {
        // A method lambda needs a capture list so sema can bind the receiver. Keep
        // producing a closure node after the diagnostic to preserve recovery shape.
        raiseError(DiagnosticId::parser_err_mtd_missing_capture, tokStart);
        flags.add(AstFunctionFlagsE::Closure);
    }

    // Arguments
    const SpanRef args = parseCompoundContent(AstNodeId::FunctionExpr, TokenId::SymLeftParen);

    // Return type
    AstNodeRef returnType = AstNodeRef::invalid();
    if (consumeIf(TokenId::SymMinusGreater).isValid())
        returnType = parseType();

    // Can raise errors
    if (consumeIf(TokenId::KwdFail).isValid())
        flags.add(AstFunctionFlagsE::Fallible);

    // Body
    AstNodeRef body = AstNodeRef::invalid();
    if (is(TokenId::SymLeftCurly))
        body = parseFunctionBody();
    else
    {
        expectAndConsume(TokenId::SymEqualGreater, DiagnosticId::parser_err_expected_token_before);
        body = parseExpression();
    }

    if (flags.has(AstFunctionFlagsE::Closure))
    {
        auto [nodeRef, nodePtr]     = ast_->makeNode<AstNodeId::ClosureExpr>(tokStart);
        nodePtr->flags()            = flags;
        nodePtr->nodeCaptureArgsRef = captureArgs;
        nodePtr->spanArgsRef        = args;
        nodePtr->nodeReturnTypeRef  = returnType;
        nodePtr->nodeBodyRef        = body;
        return nodeRef;
    }

    auto [nodeRef, nodePtr]    = ast_->makeNode<AstNodeId::FunctionExpr>(tokStart);
    nodePtr->flags()           = flags;
    nodePtr->spanArgsRef       = args;
    nodePtr->nodeReturnTypeRef = returnType;
    nodePtr->nodeBodyRef       = body;
    return nodeRef;
}

AstNodeRef Parser::parseFunctionDecl(const bool isInterfaceDefinition)
{
    EnumFlags      flags      = AstFunctionFlagsE::Zero;
    const TokenRef tokKeyword = ref();
    if (consumeIf(TokenId::KwdMtd).isValid())
        flags.add(AstFunctionFlagsE::Method);
    else
    {
        // A foreign function keyword ('fn') has been reported by the caller and stands for 'func'.
        const TokenRef tokFunc = is(TokenId::Identifier) ? consume() : consumeAssert(TokenId::KwdFunc);
        if (isInterfaceDefinition)
        {
            raiseError(DiagnosticId::parser_err_interface_method_must_use_mtd, tokFunc);
            flags.add(AstFunctionFlagsE::Method);
        }
    }

    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::FunctionDecl>(ref());
    nodePtr->flags()        = flags;

    // A generic list before the name is the previous spelling: read it, report it after the name.
    TokenRef legacyOpenRef;
    TokenRef legacyCloseRef;
    nodePtr->spanGenericParamsRef = parseLegacyGenericParams(legacyOpenRef, legacyCloseRef);

    // Modifiers
    Utf8 modifiers;
    if (consumeIf(TokenId::KwdConst).isValid())
    {
        flags.add(AstFunctionFlagsE::Const);
        modifiers += "const ";
    }
    if (consumeIf(TokenId::KwdImpl).isValid())
    {
        flags.add(AstFunctionFlagsE::Impl);
        modifiers += "impl ";
    }

    // Name
    nodePtr->tokNameRef = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_fam_before);

    // Generic parameters
    if (isGenericParamListStart())
        nodePtr->spanGenericParamsRef = parseGenericParamsAfterName();
    if (legacyOpenRef.isValid())
        reportLegacyGenericParams(tokKeyword, legacyOpenRef, legacyCloseRef, nodePtr->tokNameRef, modifiers, true);
    if (ast_->srcView().isRuntimeFile() && !hasContextFlag(ParserContextFlagsE::InNamespace) && nodePtr->tokNameRef.isValid())
    {
        const Token& tok     = ast_->srcView().token(nodePtr->tokNameRef);
        nodePtr->intrinsicId = Token::intrinsicFromName(tok.string(ast_->srcView()));
    }

    // Parameters. A '#fwd' parameter makes this declaration dual-instantiated: the
    // enclosing statement is re-parsed to emit a copy variant and a move variant.
    const bool         savedFwdSeen   = fwdSeenParam_;
    const bool         savedFwdActive = fwdDeclActive_;
    const FwdParseMode savedFwdMode   = fwdCurMode_;
    fwdSeenParam_                     = false;
    nodePtr->nodeParamsRef            = parseFunctionParamList();
    if (fwdSeenParam_)
    {
        // '#fwd' is implemented by reparsing the enclosing declaration twice. The
        // parser records the trigger here; the statement-level driver performs the
        // second pass with the move-reference mode enabled.
        fwdDeclActive_  = true;
        fwdCurMode_     = fwdPassMode_;
        fwdStmtTrigger_ = true;
    }

    // Return type
    if (consumeIf(TokenId::SymMinusGreater).isValid())
        nodePtr->nodeReturnTypeRef = parseType();
    else
        nodePtr->nodeReturnTypeRef = AstNodeRef::invalid();

    // Fallible marker
    if (consumeIf(TokenId::KwdFail).isValid())
        flags.add(AstFunctionFlagsE::Fallible);
    nodePtr->flags() = flags;

    // Constraints
    SmallVector<AstNodeRef> whereRefs;
    parseConstraintList(whereRefs);

    if (whereRefs.empty())
        nodePtr->spanConstraintsRef = SpanRef::invalid();
    else
        nodePtr->spanConstraintsRef = ast_->pushSpan(whereRefs.span());

    // Body
    const TokenRef bodyStartRef = ref();
    if (consumeIf(TokenId::SymEqualGreater).isValid())
    {
        nodePtr->addFlag(AstFunctionFlagsE::Short);
        nodePtr->nodeBodyRef = parseExpression();
    }
    else if (is(TokenId::SymLeftCurly))
    {
        nodePtr->nodeBodyRef = parseFunctionBody();
    }
    else
    {
        nodePtr->nodeBodyRef = AstNodeRef::invalid();
    }

    classifyAutoInlineBody(*nodePtr, bodyStartRef);

    fwdSeenParam_  = savedFwdSeen;
    fwdDeclActive_ = savedFwdActive;
    fwdCurMode_    = savedFwdMode;
    return nodeRef;
}

AstNodeRef Parser::parseAttrDecl()
{
    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::AttrDecl>(consume());
    nodePtr->tokNameRef     = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_fam_before);

    const bool savedFwdSeen = fwdSeenParam_;
    fwdSeenParam_           = false;
    nodePtr->nodeParamsRef  = parseFunctionParamList();
    if (fwdSeenParam_)
        raiseError(DiagnosticId::parser_err_fwd_param_only, nodePtr->tokNameRef);
    fwdSeenParam_ = savedFwdSeen;
    return nodeRef;
}

AstNodeRef Parser::parseFunctionParam()
{
    if (is(TokenId::SymAttrStart))
    {
        const AstNodeRef  nodeRef = parseCompound<AstNodeId::AttributeList>(TokenId::SymAttrStart);
        AstAttributeList* nodePtr = ast_->node<AstNodeId::AttributeList>(nodeRef);
        nodePtr->nodeBodyRef      = parseFunctionParam();
        return nodeRef;
    }

    if (is(TokenId::KwdConst))
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::FunctionParamMe>(consume());
        nodePtr->addFlag(AstFunctionParamMeFlagsE::Const);
        expectAndConsume(TokenId::KwdMe, DiagnosticId::parser_err_expected_token_before);
        return nodeRef;
    }

    if (is(TokenId::KwdMe))
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::FunctionParamMe>(consume());
        return nodeRef;
    }

    const PushContextFlags ctx(this, ParserContextFlagsE::InFunctionParam);
    return parseVarDecl(true);
}

AstNodeRef Parser::parseFunctionParamList()
{
    return parseCompound<AstNodeId::FunctionParamList>(TokenId::SymLeftParen);
}

AstNodeRef Parser::parseFunctionBody()
{
    return parseCompound<AstNodeId::EmbeddedBlock>(TokenId::SymLeftCurly);
}

AstNodeRef Parser::parseFunctionArguments(AstNodeRef nodeExpr)
{
    // Tag the callee expression so sema can allow overload sets without walking parent nodes.
    // Only a few node kinds need this context.
    markCallCalleeNode(nodeExpr);

    const TokenRef         tokCallRef = ref();
    const PushContextFlags ctxFlags(this, ParserContextFlagsE::InCallArgument);
    const SpanRef          spanArgsRef = parseCompoundContent(AstNodeId::NamedArgumentList, TokenId::SymLeftParen);
    return lowerSwagIntrinsicCall(nodeExpr, spanArgsRef, tokCallRef);
}

TokenId Parser::swagIntrinsicId(const AstNodeRef nodeExpr) const
{
    if (nodeExpr.isInvalid())
        return TokenId::Invalid;

    const auto* member = ast_->node(nodeExpr).safeCast<AstMemberAccessExpr>();
    if (!member)
        return TokenId::Invalid;

    const auto* left  = ast_->node(member->nodeLeftRef).safeCast<AstIdentifier>();
    const auto* right = ast_->node(member->nodeRightRef).safeCast<AstIdentifier>();
    if (!left || !right)
        return TokenId::Invalid;

    const SourceView& srcView  = ast_->srcView();
    const Token&      leftTok  = srcView.token(left->tokRef());
    const Token&      rightTok = srcView.token(right->tokRef());
    if (leftTok.string(srcView) != "Swag")
        return TokenId::Invalid;

    return Token::intrinsicFromName(rightTok.string(srcView));
}

AstNodeRef Parser::lowerSwagIntrinsicCall(const AstNodeRef nodeExpr, const SpanRef spanArgsRef, const TokenRef tokCallRef)
{
    const TokenId intrinsicId = swagIntrinsicId(nodeExpr);
    if (intrinsicId == TokenId::Invalid)
    {
        const auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::CallExpr>(tokCallRef);
        nodePtr->nodeExprRef          = nodeExpr;
        nodePtr->spanChildrenRef      = spanArgsRef;
        if (hasContextFlag(ParserContextFlagsE::InAttribute))
            nodePtr->addFlag(AstCallExprFlagsE::AttributeContext);
        return nodeRef;
    }

    SmallVector<AstNodeRef> args;
    ast_->appendNodes(args, spanArgsRef);
    const auto&    member     = ast_->node(nodeExpr).cast<AstMemberAccessExpr>();
    const TokenRef tokNameRef = ast_->node(member.nodeRightRef).tokRef();

    auto requireArgs = [&](const uint32_t count) {
        if (args.size() == count)
            return;
        const DiagnosticId id       = args.size() < count ? DiagnosticId::parser_err_too_few_arguments : DiagnosticId::parser_err_too_many_arguments;
        const AstNodeRef   errorRef = args.size() > count ? args[count] : AstNodeRef::invalid();
        const TokenRef     endRef   = errorRef.isValid() ? ast_->node(errorRef).tokRef() : tokCallRef;
        reportArgumentCountError(id, tokNameRef, endRef, count, static_cast<uint32_t>(args.size())).report(*ctx_);
    };

    switch (intrinsicId)
    {
        case TokenId::IntrinsicCountOf:
        {
            requireArgs(1);
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::CountOfExpr>(tokNameRef);
            nodePtr->nodeExprRef    = args.empty() ? AstNodeRef::invalid() : args[0];
            return nodeRef;
        }

        case TokenId::IntrinsicKindOf:
        case TokenId::IntrinsicDataOf:
        case TokenId::IntrinsicMakeAny:
        case TokenId::IntrinsicMakeSlice:
        case TokenId::IntrinsicMakeString:
        case TokenId::IntrinsicMakeInterface:
        case TokenId::IntrinsicTableOf:
        {
            uint32_t count = 1;
            if (intrinsicId == TokenId::IntrinsicMakeAny || intrinsicId == TokenId::IntrinsicMakeSlice ||
                intrinsicId == TokenId::IntrinsicMakeString || intrinsicId == TokenId::IntrinsicTableOf)
                count = 2;
            else if (intrinsicId == TokenId::IntrinsicMakeInterface)
                count = 3;
            requireArgs(count);
            auto [nodeRef, nodePtr]  = ast_->makeNode<AstNodeId::IntrinsicCall>(tokNameRef);
            nodePtr->intrinsicId     = intrinsicId;
            nodePtr->spanChildrenRef = spanArgsRef;
            return nodeRef;
        }

        case TokenId::IntrinsicInit:
        {
            if (args.empty() || args.size() > 2)
                requireArgs(args.empty() ? 1 : 2);
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::IntrinsicInit>(tokNameRef);
            nodePtr->nodeWhatRef    = args.empty() ? AstNodeRef::invalid() : args[0];
            nodePtr->nodeCountRef   = args.size() > 1 ? args[1] : AstNodeRef::invalid();
            if (is(TokenId::SymLeftParen))
                nodePtr->spanArgsRef = parseCompoundContent(AstNodeId::UnnamedArgumentList, TokenId::SymLeftParen);
            else
                nodePtr->spanArgsRef.setInvalid();
            return nodeRef;
        }

        case TokenId::IntrinsicDrop:
        case TokenId::IntrinsicPostCopy:
        case TokenId::IntrinsicPostMove:
        {
            if (args.empty() || args.size() > 2)
                requireArgs(args.empty() ? 1 : 2);

            if (intrinsicId == TokenId::IntrinsicDrop)
            {
                auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::IntrinsicDrop>(tokNameRef);
                nodePtr->nodeWhatRef    = args.empty() ? AstNodeRef::invalid() : args[0];
                nodePtr->nodeCountRef   = args.size() > 1 ? args[1] : AstNodeRef::invalid();
                return nodeRef;
            }
            if (intrinsicId == TokenId::IntrinsicPostCopy)
            {
                auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::IntrinsicPostCopy>(tokNameRef);
                nodePtr->nodeWhatRef    = args.empty() ? AstNodeRef::invalid() : args[0];
                nodePtr->nodeCountRef   = args.size() > 1 ? args[1] : AstNodeRef::invalid();
                return nodeRef;
            }

            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::IntrinsicPostMove>(tokNameRef);
            nodePtr->nodeWhatRef    = args.empty() ? AstNodeRef::invalid() : args[0];
            nodePtr->nodeCountRef   = args.size() > 1 ? args[1] : AstNodeRef::invalid();
            return nodeRef;
        }

        default:
        {
            uint32_t numRequiredArgs = UINT32_MAX;
            switch (intrinsicId)
            {
                case TokenId::IntrinsicBreakpoint:
                case TokenId::IntrinsicGetContext:
                case TokenId::IntrinsicX64ReadXcr0:
                case TokenId::IntrinsicCompiler:
                case TokenId::IntrinsicRtFlags:
                case TokenId::IntrinsicProcessInfo:
                case TokenId::IntrinsicArgs:
                case TokenId::IntrinsicModules:
                case TokenId::IntrinsicGlobalsToDrop:
                case TokenId::IntrinsicJit:
                    numRequiredArgs = 0;
                    break;

                case TokenId::IntrinsicAssert:
                case TokenId::IntrinsicRequire:
                case TokenId::IntrinsicCheck:
                    if (args.empty() || args.size() > 3)
                        requireArgs(args.empty() ? 1 : 3);
                    break;

                case TokenId::IntrinsicSetContext:
                case TokenId::IntrinsicAbs:
                case TokenId::IntrinsicSqrt:
                case TokenId::IntrinsicSin:
                case TokenId::IntrinsicCos:
                case TokenId::IntrinsicTan:
                case TokenId::IntrinsicSinh:
                case TokenId::IntrinsicCosh:
                case TokenId::IntrinsicTanh:
                case TokenId::IntrinsicASin:
                case TokenId::IntrinsicACos:
                case TokenId::IntrinsicATan:
                case TokenId::IntrinsicLog:
                case TokenId::IntrinsicLog2:
                case TokenId::IntrinsicLog10:
                case TokenId::IntrinsicFloor:
                case TokenId::IntrinsicCeil:
                case TokenId::IntrinsicTrunc:
                case TokenId::IntrinsicRound:
                case TokenId::IntrinsicExp:
                case TokenId::IntrinsicExp2:
                case TokenId::IntrinsicByteSwap:
                case TokenId::IntrinsicCountOnes:
                case TokenId::IntrinsicTrailingZeros:
                case TokenId::IntrinsicLeadingZeros:
                case TokenId::IntrinsicVecSplat:
                case TokenId::IntrinsicVecSplatWide:
                case TokenId::IntrinsicVecWidenLo:
                case TokenId::IntrinsicVecWidenHi:
                case TokenId::IntrinsicVecHalfLo:
                case TokenId::IntrinsicVecHalfHi:
                case TokenId::IntrinsicVecMask:
                case TokenId::IntrinsicVecAny:
                case TokenId::IntrinsicVecAll:
                case TokenId::IntrinsicVecReduceAdd:
                case TokenId::IntrinsicVecReduceMin:
                case TokenId::IntrinsicVecReduceMax:
                case TokenId::IntrinsicVecReduceAnd:
                case TokenId::IntrinsicVecReduceOr:
                case TokenId::IntrinsicVecReduceXor:
                case TokenId::IntrinsicVecTruncS32:
                case TokenId::IntrinsicVecAesInverseMixColumns:
                case TokenId::IntrinsicAtomicGet:
                case TokenId::IntrinsicPrefetch:
                    numRequiredArgs = 1;
                    break;

                case TokenId::IntrinsicCompilerError:
                case TokenId::IntrinsicCompilerWarning:
                case TokenId::IntrinsicPanic:
                case TokenId::IntrinsicSafetyPanic:
                case TokenId::IntrinsicStringCmp:
                case TokenId::IntrinsicMin:
                case TokenId::IntrinsicMax:
                case TokenId::IntrinsicRol:
                case TokenId::IntrinsicRor:
                case TokenId::IntrinsicPow:
                case TokenId::IntrinsicATan2:
                case TokenId::IntrinsicAtomicXchg:
                case TokenId::IntrinsicAtomicXor:
                case TokenId::IntrinsicAtomicOr:
                case TokenId::IntrinsicAtomicAnd:
                case TokenId::IntrinsicAtomicAdd:
                case TokenId::IntrinsicVecSatAdd:
                case TokenId::IntrinsicVecSatSub:
                case TokenId::IntrinsicVecPackUS:
                case TokenId::IntrinsicVecPackSS:
                case TokenId::IntrinsicVecInterleaveLo:
                case TokenId::IntrinsicVecInterleaveHi:
                case TokenId::IntrinsicVecJoin:
                case TokenId::IntrinsicVecAvgR:
                case TokenId::IntrinsicVecMadd:
                case TokenId::IntrinsicVecSha1Schedule1:
                case TokenId::IntrinsicVecSha1Schedule2:
                case TokenId::IntrinsicVecSha1NextE:
                case TokenId::IntrinsicVecSha256Schedule1:
                case TokenId::IntrinsicVecSha256Schedule2:
                case TokenId::IntrinsicVecMaddUBS:
                case TokenId::IntrinsicVecSad:
                case TokenId::IntrinsicVecMulHi:
                case TokenId::IntrinsicVecMulRoundQ15:
                case TokenId::IntrinsicVecGather:
                case TokenId::IntrinsicVecPerm:
                case TokenId::IntrinsicVecRotateRight:
                case TokenId::IntrinsicVecShuffle:
                case TokenId::IntrinsicVecAesEncryptRound:
                case TokenId::IntrinsicVecAesEncryptLastRound:
                case TokenId::IntrinsicVecAesDecryptRound:
                case TokenId::IntrinsicVecAesDecryptLastRound:
                case TokenId::IntrinsicAtomicSet:
                    numRequiredArgs = 2;
                    break;

                case TokenId::IntrinsicMemCpy:
                case TokenId::IntrinsicMemMove:
                case TokenId::IntrinsicMemSet:
                case TokenId::IntrinsicMemCmp:
                case TokenId::IntrinsicTypeCmp:
                case TokenId::IntrinsicX64CpuId:
                case TokenId::IntrinsicAtomicCmpXchg:
                case TokenId::IntrinsicMulAdd:
                case TokenId::IntrinsicVecShuffle2:
                case TokenId::IntrinsicVecAlign:
                case TokenId::IntrinsicVecSelect:
                case TokenId::IntrinsicVecMultiplyAdd52Low:
                case TokenId::IntrinsicVecMultiplyAdd52High:
                case TokenId::IntrinsicVecDotAddPairs:
                case TokenId::IntrinsicVecClmul:
                case TokenId::IntrinsicVecSha1Rounds4:
                case TokenId::IntrinsicVecSha256Rounds2:
                    numRequiredArgs = 3;
                    break;

                case TokenId::IntrinsicMulWide:
                    numRequiredArgs = args.size() == 5 ? 5 : 3;
                    break;

                case TokenId::IntrinsicVecCarrylessProductSum16:
                case TokenId::IntrinsicVecWeightedByteSums:
                    numRequiredArgs = 4;
                    break;

                case TokenId::IntrinsicVecClmul2XorPair:
                    numRequiredArgs = 5;
                    break;

                case TokenId::IntrinsicVecClmul2XorQuad:
                    numRequiredArgs = args.size() == 3 ? 3 : 5;
                    break;

                default:
                    break;
            }

            if (numRequiredArgs != UINT32_MAX)
                requireArgs(numRequiredArgs);
            else if (intrinsicId == TokenId::IntrinsicPrint && args.empty())
                reportArgumentCountError(DiagnosticId::parser_err_too_few_arguments, tokNameRef, tokCallRef, 1, 0, true).report(*ctx_);

            auto [nodeRef, nodePtr]  = ast_->makeNode<AstNodeId::IntrinsicCallExpr>(tokNameRef);
            nodePtr->intrinsicId     = intrinsicId;
            nodePtr->nodeExprRef     = member.nodeRightRef;
            nodePtr->spanChildrenRef = spanArgsRef;
            ast_->node(member.nodeRightRef).cast<AstIdentifier>().addFlag(AstIdentifierFlagsE::CallCallee);
            if (hasContextFlag(ParserContextFlagsE::InAttribute))
                nodePtr->addFlag(AstCallExprFlagsE::AttributeContext);
            return nodeRef;
        }
    }
}

SWC_END_NAMESPACE();

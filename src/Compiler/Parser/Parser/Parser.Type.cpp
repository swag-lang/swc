#include "pch.h"
#include "Compiler/Parser/Parser/Parser.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

AstNodeRef Parser::parseIdentifierType()
{
    const TokenRef   tokRef = ref();
    const AstNodeRef idRef  = parseQualifiedIdentifier();

    // Outside an explicit variable type, `Foo{...}` is an initializer expression
    // glued to a named type. A blank before `{` keeps it as a standalone block.
    if (!hasContextFlag(ParserContextFlagsE::InVarDeclType) && is(TokenId::SymLeftCurly) && !tok().hasFlag(TokenFlagsE::BlankBefore))
        return parseInitializerList(idRef);

    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::NamedType>(tokRef);
    nodePtr->nodeIdentRef   = idRef;
    return nodeRef;
}

AstNodeRef Parser::parseCurrentReturnType()
{
    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::CurrentReturnType>(consume());

    if (!hasContextFlag(ParserContextFlagsE::InVarDeclType) && is(TokenId::SymLeftCurly) && !tok().hasFlag(TokenFlagsE::BlankBefore))
        return parseInitializerList(nodeRef);

    return nodeRef;
}

AstNodeRef Parser::parseAnonymousAggregateTypeBody()
{
    // Anonymous aggregate type bodies reuse the aggregate declaration parser, but
    // `using` member rules are declaration-specific and must not leak from the
    // surrounding parse context.
    const ParserContextFlags savedFlags = contextFlags_;
    contextFlags_.remove(ParserContextFlagsE::InUsingMemberDecl);
    const AstNodeRef bodyRef = parseAggregateBody();
    contextFlags_            = savedFlags;
    return bodyRef;
}

AstNodeRef Parser::parseSingleType()
{
    if (Token::isType(tok().id))
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::BuiltinType>(consume());
        return nodeRef;
    }

    switch (id())
    {
        case TokenId::Identifier:
            return parseIdentifierType();

        case TokenId::KwdStruct:
        {
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::AnonymousStructDecl>(consume());
            nodePtr->nodeBodyRef    = parseAnonymousAggregateTypeBody();
            return nodeRef;
        }

        case TokenId::KwdUnion:
        {
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::AnonymousUnionDecl>(consume());
            nodePtr->nodeTagTypeRef = parseTaggedUnionTag();
            nodePtr->nodeBodyRef    = parseAnonymousAggregateTypeBody();
            return nodeRef;
        }

        case TokenId::SymLeftCurly:
        {
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::AnonymousStructDecl>(ref());
            nodePtr->nodeBodyRef    = parseAnonymousAggregateTypeBody();
            return nodeRef;
        }

        case TokenId::KwdFunc:
        case TokenId::KwdMtd:
            return parseLambdaType();

        case TokenId::CompilerDeclType:
            return parseCompilerCallOne();

        case TokenId::SymLeftParen:
        {
            const TokenRef openRef     = consume();
            const TokenRef savedParen  = parenTypeInnerRef_;
            parenTypeInnerRef_         = ref();
            const AstNodeRef firstRef  = parseType();
            parenTypeInnerRef_         = savedParen;
            if (consumeIf(TokenId::SymComma).isValid())
            {
                SmallVector<AstNodeRef> children;
                children.push_back(firstRef);
                while (!is(TokenId::SymRightParen) && !atEnd())
                {
                    children.push_back(parseType());
                    if (consumeIf(TokenId::SymComma).isInvalid())
                        break;
                }
                expectAndConsumeClosing(TokenId::SymRightParen, openRef);
                const auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::TupleType>(openRef);
                nodePtr->spanChildrenRef      = ast_->pushSpan(children.span());
                return nodeRef;
            }
            if (expectAndConsumeClosing(TokenId::SymRightParen, openRef).isInvalid())
                return AstNodeRef::invalid();
            return firstRef;
        }

        default:
            break;
    }

    raiseError(DiagnosticId::parser_err_invalid_type, ref());
    return AstNodeRef::invalid();
}

TokenRef Parser::lastConsumedRef() const
{
    auto result = static_cast<TokenRef>(static_cast<uint32_t>(curToken_ - firstToken_) - 1);
#if SWC_HAS_REF_DEBUG_INFO
    result.dbgPtr = curToken_ - 1;
#endif

    return result;
}

// 'maybe' is a contextual prefix: it starts a type only when a type follows it on the same
// line, so it stays an ordinary identifier everywhere else. In an expression, '*' and '['
// are also binary and index operators, so they count only in their type-looking spellings.
bool Parser::isMaybeType(const bool inExpression) const
{
    if (!is(TokenId::Identifier) || curToken_ + 1 >= lastToken_)
        return false;

    const Token& next = curToken_[1];
    if (next.hasFlag(TokenFlagsE::EolBefore))
        return false;

    bool startsType = Token::isType(next.id);
    if (!startsType)
    {
        switch (next.id)
        {
            case TokenId::Identifier:
            case TokenId::KwdConst:
            case TokenId::KwdFunc:
            case TokenId::KwdMtd:
            case TokenId::KwdStruct:
            case TokenId::KwdUnion:
            case TokenId::CompilerDeclType:
            case TokenId::ModifierMove:
            case TokenId::ModifierSimd:
                startsType = true;
                break;

            case TokenId::SymLeftCurly:
            case TokenId::SymLeftParen:
                startsType = !inExpression;
                break;

            case TokenId::SymAsterisk:
                startsType = !inExpression || (next.hasFlag(TokenFlagsE::BlankBefore) && curToken_ + 2 < lastToken_ && !curToken_[2].hasFlag(TokenFlagsE::BlankBefore));
                break;

            case TokenId::SymLeftBracket:
                startsType = !inExpression || (curToken_ + 2 < lastToken_ && (curToken_[2].id == TokenId::SymDotDot || curToken_[2].id == TokenId::SymQuestion || curToken_[2].id == TokenId::SymAsterisk));
                break;

            default:
                break;
        }
    }

    return startsType && ast_->srcView().tokenString(ref()) == "maybe";
}

// A token that opens a type constructor: '*T', '[N] T', '[..] T', '[*] T' or '#move T'.
bool Parser::isTypeConstructorStart() const
{
    return isAny(TokenId::SymAsterisk, TokenId::SymLeftBracket, TokenId::ModifierMove);
}

AstNodeRef Parser::wrapConstType(const AstNodeRef typeRef, const TokenRef constRef)
{
    if (constRef.isInvalid())
        return typeRef;

    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::QualifiedType>(constRef);
    nodePtr->nodeTypeRef    = typeRef;
    nodePtr->addFlag(AstQualifiedTypeFlagsE::Const);
    return nodeRef;
}

// The suffix '?' was replaced by the prefix 'maybe'. The notes give the exact edit:
// 'maybe' goes in front of the type that starts at 'startRef', and the parentheses
// that only wrapped that type go away.
void Parser::reportNullableSuffix(const TokenRef startRef, const TokenRef questionRef)
{
    Diagnostic diag = reportError(DiagnosticId::parser_err_nullable_suffix, questionRef);

    const SourceView& srcView = ast_->srcView();
    diag.addElement(DiagnosticId::parser_note_maybe_goes_here);
    diag.last().addSpan(srcView.tokenCodeRange(*ctx_, startRef), "");

    // Parentheses that only wrapped the nullable type: '*(T?)', '(func())?' or '((func())?)'. A
    // comma at the top of a group makes it a tuple, which keeps its parentheses.
    SmallVector<TokenRef> parens;
    if (parenTypeInnerRef_.isValid() && parenTypeInnerRef_ == startRef && is(TokenId::SymRightParen))
    {
        parens.push_back(static_cast<TokenRef>(startRef.get() - 1));
        parens.push_back(ref());
    }

    if (srcView.token(startRef).id == TokenId::SymLeftParen)
    {
        uint32_t depth    = 0;
        bool     tuple    = false;
        uint32_t closeIdx = 0;
        for (uint32_t i = startRef.get(); i < questionRef.get(); ++i)
        {
            const TokenId id = srcView.token(static_cast<TokenRef>(i)).id;
            if (id == TokenId::SymLeftParen || id == TokenId::SymLeftBracket || id == TokenId::SymLeftCurly)
                ++depth;
            else if (id == TokenId::SymRightParen || id == TokenId::SymRightBracket || id == TokenId::SymRightCurly)
            {
                if (--depth == 0)
                {
                    closeIdx = i;
                    break;
                }
            }
            else if (id == TokenId::SymComma && depth == 1)
                tuple = true;
        }

        if (!tuple && closeIdx && closeIdx + 1 == questionRef.get())
        {
            parens.push_back(startRef);
            parens.push_back(static_cast<TokenRef>(closeIdx));
        }
    }

    for (const TokenRef parenRef : parens)
    {
        diag.addElement(DiagnosticId::parser_note_maybe_parens);
        diag.last().addSpan(srcView.tokenCodeRange(*ctx_, parenRef), "");
    }

    diag.report(*ctx_);
}

// 'const' written in front of a type constructor. The notes give the exact edit: 'const'
// moves in front of the operand type of that constructor, which is the type it makes
// read-only, and the operand gets parentheses when it is a constructor itself.
void Parser::reportConstBeforeConstructor(const TokenRef constRef)
{
    Diagnostic diag = reportError(DiagnosticId::parser_err_const_before_constructor, constRef);

    const SourceView& srcView = ast_->srcView();
    diag.addElement(DiagnosticId::parser_note_const_moves_here);
    diag.last().addSpan(srcView.tokenCodeRange(*ctx_, typeOperandStartRef_), "");
    diag.addElement(DiagnosticId::parser_note_const_operand_ends_here);
    diag.last().addSpan(srcView.tokenCodeRange(*ctx_, typeOperandEndRef_), "");
    diag.report(*ctx_);
}

// The operand of a type constructor. A 'const' written right after the constructor makes the
// operand read-only, which the type carries as a flag on the constructor itself: the caller
// wraps the constructor type it builds with 'wrapConstType'.
AstNodeRef Parser::parseTypeOperand(TokenRef& outConstRef)
{
    outConstRef = consumeIf(TokenId::KwdConst);
    while (is(TokenId::KwdConst))
    {
        const Diagnostic diag = reportError(DiagnosticId::parser_err_duplicate_type_qualifier, ref());
        diag.report(*ctx_);
        consume();
    }

    const bool     beforeConstructor = outConstRef.isValid() && isTypeConstructorStart();
    const TokenRef startRef          = ref();
    const AstNodeRef child           = parseSubType(false);
    if (child.isInvalid())
        return AstNodeRef::invalid();

    const TokenRef endRef = lastConsumedRef();
    if (beforeConstructor)
    {
        // The old order: 'const' sat in front of the constructor it was meant to qualify.
        reportConstBeforeConstructor(outConstRef);
        const AstNodeRef wrapped = wrapConstType(child, outConstRef);
        outConstRef              = TokenRef::invalid();
        typeOperandStartRef_     = startRef;
        typeOperandEndRef_       = endRef;
        return wrapped;
    }

    typeOperandStartRef_ = startRef;
    typeOperandEndRef_   = endRef;
    return child;
}

AstNodeRef Parser::parseSubType()
{
    return parseSubType(true);
}

AstNodeRef Parser::parseSubType(const bool allowNullableSuffix)
{
    const TokenRef startRef = ref();

    // 'maybe T': nullability is a prefix on the type that follows, like every other
    // type constructor, so '*maybe T' and 'maybe *T' need no precedence rule.
    if (isMaybeType(false))
    {
        const TokenRef maybeRef = consume();
        while (isMaybeType(false))
        {
            const Diagnostic diag = reportError(DiagnosticId::parser_err_duplicate_type_qualifier, ref());
            diag.report(*ctx_);
            consume();
        }

        const AstNodeRef child = parseSubType(false);
        if (child.isInvalid())
            return AstNodeRef::invalid();

        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::QualifiedType>(maybeRef);
        nodePtr->nodeTypeRef    = child;
        nodePtr->addFlag(AstQualifiedTypeFlagsE::Nullable);
        return nodeRef;
    }

    const TokenRef constRef = consumeIf(TokenId::KwdConst);
    while (is(TokenId::KwdConst))
    {
        const Diagnostic diag = reportError(DiagnosticId::parser_err_duplicate_type_qualifier, ref());
        diag.report(*ctx_);
        consume();
    }

    const bool constBeforeConstructor = constRef.isValid() && isTypeConstructorStart();

    AstNodeRef subNodeRef = parseSubTypeNoQualifiers();
    if (subNodeRef.isInvalid())
        return AstNodeRef::invalid();

    // The old order: 'const' sat in front of the constructor it was meant to qualify.
    if (constBeforeConstructor)
        reportConstBeforeConstructor(constRef);

    subNodeRef = wrapConstType(subNodeRef, constRef);

    // The old nullable suffix: '*T?' made the whole type nullable. It stays parsed so the
    // report can name the exact edit.
    if (allowNullableSuffix && is(TokenId::SymQuestion) && !tok().flags.has(TokenFlagsE::BlankBefore))
    {
        const TokenRef nullableRef = consume();
        auto [nodeRef, nodePtr]    = ast_->makeNode<AstNodeId::QualifiedType>(nullableRef);
        nodePtr->nodeTypeRef       = subNodeRef;
        nodePtr->addFlag(AstQualifiedTypeFlagsE::Nullable);
        subNodeRef = nodeRef;

        reportNullableSuffix(startRef, nullableRef);

        while (is(TokenId::SymQuestion) && !tok().flags.has(TokenFlagsE::BlankBefore))
        {
            const Diagnostic diag = reportError(DiagnosticId::parser_err_duplicate_type_qualifier, ref());
            diag.report(*ctx_);
            consume();
        }
    }

    return subNodeRef;
}

AstNodeRef Parser::parseSubTypeNoQualifiers()
{
    // Move parameter type
    const TokenRef tokMoveRef = consumeIf(TokenId::ModifierMove);
    if (tokMoveRef.isValid())
    {
        TokenRef         constRef;
        const AstNodeRef child = parseTypeOperand(constRef);
        if (child.isInvalid())
            return AstNodeRef::invalid();

        auto [nodeRef, nodePtr]     = ast_->makeNode<AstNodeId::MoveRefType>(tokMoveRef);
        nodePtr->nodePointeeTypeRef = child;
        return wrapConstType(nodeRef, constRef);
    }

    // Forwarding parameter type: '#fwd T' declares a parameter emitted in two variants,
    // one taking a copy ('T') and one taking a move reference ('#move T').
    const TokenRef tokFwd = consumeIf(TokenId::ModifierFwd);
    if (tokFwd.isValid())
    {
        const bool inParam = hasContextFlag(ParserContextFlagsE::InFunctionParam);
        if (!inParam)
            raiseError(DiagnosticId::parser_err_fwd_param_only, tokFwd);
        else
            fwdSeenParam_ = true;

        const AstNodeRef child = parseSubType(false);
        if (child.isInvalid())
            return AstNodeRef::invalid();

        if (inParam && fwdPassMode_ == FwdParseMode::Move)
        {
            auto [nodeRef, nodePtr]     = ast_->makeNode<AstNodeId::MoveRefType>(tokFwd);
            nodePtr->nodePointeeTypeRef = child;
            return nodeRef;
        }

        return child;
    }

    // Packed vector type: '#simd [N] T'. The wrapped type must be written as a
    // fixed-size array; sema then restricts the shape to one 16-byte machine
    // vector of native numeric lanes.
    const TokenRef tokSimdRef = consumeIf(TokenId::ModifierSimd);
    if (tokSimdRef.isValid())
    {
        // Recover on the written type alone so one focused diagnostic comes
        // out instead of a cascade.
        if (!is(TokenId::SymLeftBracket))
        {
            raiseError(DiagnosticId::parser_err_simd_expected_array, ref());
            return parseSubType();
        }

        const AstNodeRef child = parseSubType(false);
        if (child.isInvalid())
            return AstNodeRef::invalid();
        auto [nodeRef, nodePtr]   = ast_->makeNode<AstNodeId::SimdType>(tokSimdRef);
        nodePtr->nodeArrayTypeRef = child;
        return nodeRef;
    }

    // Value pointer
    const TokenRef tokStarRef = consumeIf(TokenId::SymAsterisk);
    if (tokStarRef.isValid())
    {
        TokenRef         constRef;
        const AstNodeRef child = parseTypeOperand(constRef);
        if (child.isInvalid())
            return AstNodeRef::invalid();
        auto [nodeRef, nodePtr]     = ast_->makeNode<AstNodeId::ValuePointerType>(tokStarRef);
        nodePtr->nodePointeeTypeRef = child;
        return wrapConstType(nodeRef, constRef);
    }

    // Array or slice
    const TokenRef leftBracket = consumeIf(TokenId::SymLeftBracket);
    if (leftBracket.isValid())
    {
        const TokenRef startTok = ref();

        // [*] Block pointer
        if (consumeIf(TokenId::SymAsterisk).isValid())
        {
            if (expectAndConsumeClosing(TokenId::SymRightBracket, leftBracket).isInvalid())
                return AstNodeRef::invalid();
            TokenRef         constRef;
            const AstNodeRef child = parseTypeOperand(constRef);
            if (child.isInvalid())
                return AstNodeRef::invalid();
            auto [nodeRef, nodePtr]     = ast_->makeNode<AstNodeId::BlockPointerType>(startTok);
            nodePtr->nodePointeeTypeRef = child;
            return wrapConstType(nodeRef, constRef);
        }

        // [..] Slice
        if (consumeIf(TokenId::SymDotDot).isValid())
        {
            if (expectAndConsumeClosing(TokenId::SymRightBracket, leftBracket).isInvalid())
                return AstNodeRef::invalid();
            TokenRef         constRef;
            const AstNodeRef child = parseTypeOperand(constRef);
            if (child.isInvalid())
                return AstNodeRef::invalid();
            auto [nodeRef, nodePtr]     = ast_->makeNode<AstNodeId::SliceType>(startTok);
            nodePtr->nodePointeeTypeRef = child;
            return wrapConstType(nodeRef, constRef);
        }

        // [?] Static array deduced size
        if (consumeIf(TokenId::SymQuestion).isValid())
        {
            if (expectAndConsumeClosing(TokenId::SymRightBracket, leftBracket).isInvalid())
                return AstNodeRef::invalid();
            TokenRef         constRef;
            const AstNodeRef child = parseTypeOperand(constRef);
            if (child.isInvalid())
                return AstNodeRef::invalid();
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::ArrayType>(startTok);
            nodePtr->spanDimensionsRef.setInvalid();
            nodePtr->nodePointeeTypeRef = child;
            return wrapConstType(nodeRef, constRef);
        }

        // []
        if (is(TokenId::SymRightBracket))
        {
            Diagnostic diag = reportError(DiagnosticId::parser_err_expected_array_dim, consume());
            diag.addElement(DiagnosticId::parser_help_empty_array_dim);
            diag.report(*ctx_);
            return AstNodeRef::invalid();
        }

        // Array with a dimension
        SmallVector4<AstNodeRef> dimensions;
        const AstNodeRef         firstDim = parseExpression();
        if (firstDim.isInvalid())
            return AstNodeRef::invalid();
        dimensions.push_back(firstDim);

        // Dimensions are expressions at parse time; sema later restricts them to
        // compile-time integer values and resolves aliases/constants.
        // Parse additional dimensions separated by commas
        while (consumeIf(TokenId::SymComma).isValid())
        {
            const AstNodeRef dim = parseExpression();
            if (dim.isInvalid())
                return AstNodeRef::invalid();
            dimensions.push_back(dim);
        }

        if (expectAndConsumeClosing(TokenId::SymRightBracket, leftBracket).isInvalid())
            return AstNodeRef::invalid();

        // Recursively parse the rest of the type (handles chaining like [X][Y])
        TokenRef         constRef;
        const AstNodeRef child = parseTypeOperand(constRef);
        if (child.isInvalid())
            return AstNodeRef::invalid();

        auto [nodeRef, nodePtr]     = ast_->makeNode<AstNodeId::ArrayType>(startTok);
        nodePtr->spanDimensionsRef  = ast_->pushSpan(dimensions.span());
        nodePtr->nodePointeeTypeRef = child;
        return wrapConstType(nodeRef, constRef);
    }

    return parseSingleType();
}

AstNodeRef Parser::parseType()
{
    // Explicit generic arguments are parsed through the expression grammar. Keep the
    // enclosing type context so a suffix '?' attaches to the complete type rather
    // than accidentally to that generic argument.
    const PushContextFlags context(this, ParserContextFlagsE::InType);

    // '#returntype'
    if (is(TokenId::CompilerReturnType))
        return parseCurrentReturnType();

    // '#code' declares like a function, with 'func' replaced by '#code':
    // - '#code'              statement block, no parameters
    // - '#code(a, b: T)'     statement block with named parameters
    // - '#code->T'           expression block of type T
    // - '#code(a: T)->T2'    parameters and expression type
    if (is(TokenId::CompilerCode))
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::CodeType>(consume());
        nodePtr->nodeTypeRef    = AstNodeRef::invalid();

        if (is(TokenId::SymLeftParen))
            nodePtr->spanParamsRef = parseCodeTypeParams();

        if (consumeIf(TokenId::SymMinusGreater).isValid())
            nodePtr->nodeTypeRef = parseType();

        return nodeRef;
    }

    // '...'
    if (is(TokenId::SymDotDotDot))
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::VariadicType>(consume());
        return nodeRef;
    }

    const AstNodeRef nodeSubType = parseSubType();

    // 'type...'
    if (is(TokenId::SymDotDotDot))
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::TypedVariadicType>(consume());
        nodePtr->nodeTypeRef    = nodeSubType;
        return nodeRef;
    }

    return nodeSubType;
}

AstNodeRef Parser::parseLambdaParam()
{
    return parseLambdaParam(true);
}

AstNodeRef Parser::parseLambdaType()
{
    EnumFlags      flags    = AstFunctionFlagsE::Zero;
    const TokenRef tokStart = ref();

    if (consumeIf(TokenId::KwdMtd).isValid())
        flags.add(AstFunctionFlagsE::Method);
    else
        consumeAssert(TokenId::KwdFunc);

    if (consumeIf(TokenId::SymPipePipe).isValid())
        flags.add(AstFunctionFlagsE::Closure);
    else if (flags.has(AstFunctionFlagsE::Method))
    {
        raiseError(DiagnosticId::parser_err_mtd_missing_capture, tokStart);
        flags.add(AstFunctionFlagsE::Closure);
    }

    const SpanRef params = parseCompoundContent(AstNodeId::LambdaType, TokenId::SymLeftParen);

    // Return type
    AstNodeRef returnType = AstNodeRef::invalid();
    if (consumeIf(TokenId::SymMinusGreater).isValid())
        returnType = parseType();

    // Can raise errors
    if (consumeIf(TokenId::KwdFail).isValid())
        flags.add(AstFunctionFlagsE::Fallible);

    auto [nodeRef, nodePtr]    = ast_->makeNode<AstNodeId::LambdaType>(tokStart);
    nodePtr->flags()           = flags;
    nodePtr->spanParamsRef     = params;
    nodePtr->nodeReturnTypeRef = returnType;
    return nodeRef;
}

SpanRef Parser::parseCodeTypeParams()
{
    const TokenRef openRef = consumeAssert(TokenId::SymLeftParen);

    SmallVector<AstNodeRef> params;
    while (!atEnd() && isNot(TokenId::SymRightParen))
    {
        const bool     isVar   = consumeIf(TokenId::KwdVar).isValid();
        const TokenRef nameRef = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_before);
        if (nameRef.isInvalid())
            break;

        auto [paramRef, paramPtr] = ast_->makeNode<AstNodeId::CodeParam>(nameRef);
        paramPtr->tokNameRef      = nameRef;
        if (isVar)
            paramPtr->addFlag(AstCodeParamFlagsE::Var);
        if (consumeIf(TokenId::SymColon).isValid())
            paramPtr->nodeTypeRef = parseType();
        params.push_back(paramRef);

        if (isNot(TokenId::SymRightParen) &&
            expectAndConsume(TokenId::SymComma, DiagnosticId::parser_err_expected_token_before).isInvalid())
            break;
    }

    expectAndConsumeClosing(TokenId::SymRightParen, openRef);
    return params.empty() ? SpanRef::invalid() : ast_->pushSpan(params.span());
}

SWC_END_NAMESPACE();

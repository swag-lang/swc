#include "pch.h"
#include "Compiler/Parser/Parser/Parser.h"

SWC_BEGIN_NAMESPACE();

// 'name!{' starts the generic list of a declaration, with the delimiter an instantiation uses.
bool Parser::isGenericParamListStart() const
{
    return is(TokenId::SymBang) && !tok().flags.hasAny({TokenFlagsE::EolBefore, TokenFlagsE::BlankBefore}) && nextIs(TokenId::SymLeftCurly);
}

// Reads the generic list that follows the declared name: `name!{T, Count: s32 = 4}`.
SpanRef Parser::parseGenericParamsAfterName()
{
    consume();
    return parseCompoundContent(AstNodeId::GenericParamList, TokenId::SymLeftCurly);
}

// A generic list written between the keyword and the name ('func(T) name') is the previous
// spelling. It is still read as a list so the rest of the declaration parses; the caller reports it
// once the name is known.
SpanRef Parser::parseLegacyGenericParams(TokenRef& outOpenRef, TokenRef& outCloseRef)
{
    outOpenRef  = TokenRef::invalid();
    outCloseRef = TokenRef::invalid();
    if (isNot(TokenId::SymLeftParen))
        return SpanRef::invalid();

    outOpenRef = ref();

    const bool savedLegacy = legacyGenericParams_;
    legacyGenericParams_   = true;
    const SpanRef result   = parseCompoundContent(AstNodeId::GenericParamList, TokenId::SymLeftParen);
    legacyGenericParams_   = savedLegacy;

    outCloseRef = ref().offset(-1);
    return result;
}

// The tokens of [firstRef, endRef) as source text, single-spaced where the source has blanks.
// 'var' and 'const' that open a generic parameter are left out when 'dropMarkers' is set.
Utf8 Parser::sourceTokensText(const TokenRef firstRef, const TokenRef endRef, const bool dropMarkers) const
{
    Utf8     result;
    uint32_t depth          = 0;
    bool     atElementStart = true;
    for (uint32_t i = firstRef.get(); i < endRef.get(); ++i)
    {
        const TokenRef tokRef = TokenRef(i);
        const Token&   token  = ast_->srcView().token(tokRef);
        if (dropMarkers && atElementStart && (token.id == TokenId::KwdVar || token.id == TokenId::KwdConst))
            continue;

        if (!result.empty() && token.flags.hasAny({TokenFlagsE::EolBefore, TokenFlagsE::BlankBefore}))
            result += ' ';
        result += ast_->srcView().tokenString(tokRef);

        atElementStart = false;
        switch (token.id)
        {
            case TokenId::SymLeftParen:
            case TokenId::SymLeftBracket:
            case TokenId::SymLeftCurly:
                depth++;
                break;
            case TokenId::SymRightParen:
            case TokenId::SymRightBracket:
            case TokenId::SymRightCurly:
                depth--;
                break;
            case TokenId::SymComma:
                atElementStart = depth == 0;
                break;
            default:
                break;
        }
    }

    return result;
}

// Reports 'func(T) name' and shows the spelling with the list after the name.
void Parser::reportLegacyGenericParams(const TokenRef keywordRef, const TokenRef openRef, const TokenRef closeRef, const TokenRef nameRef, const std::string_view modifiers, const bool isFunction)
{
    Utf8 spelling = ast_->srcView().tokenString(keywordRef);
    spelling += ' ';
    spelling += modifiers;
    spelling += nameRef.isValid() ? ast_->srcView().tokenString(nameRef) : std::string_view{"name"};
    spelling += "!{";
    spelling += sourceTokensText(TokenRef(openRef.get() + 1), closeRef, true);
    spelling += '}';
    if (isFunction)
        spelling += "(...)";

    Diagnostic diag = reportError(DiagnosticId::parser_err_generic_params_before_name, openRef);
    diag.addArgument(Diagnostic::ARG_VALUE, spelling);
    diag.report(*ctx_);
}

AstNodeRef Parser::parseGenericParam()
{
    // 'var' and 'const' do not mark a generic parameter: a bare name is a type parameter and
    // 'Name: Type' a value parameter. The marker is read so the rest of the list still parses.
    const TokenRef tokMarker = isAny(TokenId::KwdVar, TokenId::KwdConst) ? consume() : TokenRef::invalid();

    const TokenRef tknName = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_fam_before);

    // 'T is Bound' declares an erased type parameter: one compiled body for every 'T'.
    AstNodeRef nodeBound = AstNodeRef::invalid();
    if (consumeIf(TokenId::KwdIs).isValid())
        nodeBound = parseType();

    bool       isConstant = false;
    AstNodeRef nodeType   = AstNodeRef::invalid();
    if (nodeBound.isInvalid() && consumeIf(TokenId::SymColon).isValid())
    {
        isConstant = true;
        nodeType   = parseType();
    }

    AstNodeRef nodeAssign = AstNodeRef::invalid();
    if (consumeIf(TokenId::SymEqual).isValid())
    {
        if (isConstant)
            nodeAssign = parseExpression();
        else
            nodeAssign = parseType();
    }

    // A list before the name is reported as a whole, with the markers already left out.
    if (tokMarker.isValid() && !legacyGenericParams_)
    {
        Diagnostic diag = reportError(DiagnosticId::parser_err_generic_param_marker, tokMarker);
        diag.addArgument(Diagnostic::ARG_VALUE, sourceTokensText(TokenRef(tokMarker.get() + 1), ref(), false));
        diag.report(*ctx_);
    }

    if (isConstant)
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::GenericParamValue>(tknName);
        nodePtr->nodeAssignRef  = nodeAssign;
        nodePtr->nodeTypeRef    = nodeType;
        return nodeRef;
    }

    auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::GenericParamType>(tknName);
    nodePtr->nodeAssignRef  = nodeAssign;
    nodePtr->nodeBoundRef   = nodeBound;
    return nodeRef;
}

AstNodeRef Parser::parseDestructuringPattern(bool declaration, SmallVector<TokenRef>* bindings)
{
    const bool     named             = is(TokenId::SymLeftCurly);
    const TokenId  closeId           = named ? TokenId::SymRightCurly : TokenId::SymRightParen;
    const TokenRef openRef           = consume();
    const auto [patternRef, pattern] = ast_->makeNode<AstNodeId::AssignList>(openRef);
    pattern->addFlag(AstAssignListFlagsE::Destructuring);
    if (named)
        pattern->addFlag(AstAssignListFlagsE::NamedDestructuring);
    if (declaration)
        pattern->addFlag(AstAssignListFlagsE::DeclarationPattern);

    SmallVector<AstNodeRef> children;
    SmallVector<TokenRef>   fieldNames;
    bool                    comma = false;
    while (!is(closeId) && !atEnd())
    {
        parseDestructuringFieldName(fieldNames, named);
        if (isAny(TokenId::SymLeftParen, TokenId::SymLeftCurly))
            children.push_back(parseDestructuringPattern(declaration, bindings));
        else if (is(TokenId::KwdUnnamed))
        {
            const auto [ignoreRef, ignore] = ast_->makeNode<AstNodeId::AssignIgnore>(consume());
            SWC_UNUSED(ignore);
            children.push_back(ignoreRef);
            if (bindings)
                bindings->push_back(TokenRef::invalid());
        }
        else if (declaration)
        {
            const TokenRef nameRef = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_fam);
            if (bindings)
                bindings->push_back(nameRef);
            const auto [bindingRef, binding] = ast_->makeNode<AstNodeId::Identifier>(nameRef);
            SWC_UNUSED(binding);
            children.push_back(bindingRef);
        }
        else
            children.push_back(parseExpression());
        if (consumeIf(TokenId::SymComma).isInvalid())
            break;
        comma = true;
    }
    if (!named && children.size() == 1 && !comma && is(closeId))
    {
        const Diagnostic diag = reportError(DiagnosticId::parser_err_tuple_pattern_comma, ref());
        diag.report(*ctx_);
    }
    expectAndConsumeClosing(closeId, openRef, {TokenId::SymEqual});
    pattern->spanChildrenRef   = ast_->pushSpan(children.span());
    pattern->spanFieldNamesRef = ast_->pushSpan(fieldNames.span());
    return patternRef;
}

AstNodeRef Parser::parseVarDeclDecomposition()
{
    const TokenRef declarationRef = ref();
    EnumFlags      flags          = AstVarDeclFlagsE::Zero;
    if (consumeIf(TokenId::KwdConst).isValid())
        flags.add(AstVarDeclFlagsE::Const);
    else if (consumeIf(TokenId::KwdVar).isValid())
        flags.add(AstVarDeclFlagsE::Var);
    else
    {
        consumeAssert(TokenId::KwdLet);
        flags.add(AstVarDeclFlagsE::Let);
    }

    SmallVector<TokenRef> names;
    const AstNodeRef      patternRef = parseDestructuringPattern(true, &names);
    const TokenRef        assignRef  = expectAndConsume(TokenId::SymEqual, DiagnosticId::parser_err_expected_token_before);
    const auto [nodeRef, node]       = ast_->makeNode<AstNodeId::VarDeclDestructuring>(declarationRef);
    node->flags()                    = flags;
    node->spanNamesRef               = ast_->pushSpan(names.span());
    node->nodePatternRef             = patternRef;
    node->nodeInitRef                = parseInitializerExpression(assignRef);
    return nodeRef;
}

AstNodeRef Parser::parseVarDecl(bool isParameter)
{
    EnumFlags<AstVarDeclFlagsE>    flags        = AstVarDeclFlagsE::Zero;
    const TokenRef                 tokStart     = ref();
    EnumFlags<AstVarStorageFlagsE> storageFlags = parseStorageModifiers();

    if (consumeIf(TokenId::KwdConst).isValid())
        flags.add(AstVarDeclFlagsE::Const);
    else if (consumeIf(TokenId::KwdVar).isValid())
        flags.add(AstVarDeclFlagsE::Var);
    else if (consumeIf(TokenId::KwdLet).isValid())
        flags.add(AstVarDeclFlagsE::Let);

    if (hasContextFlag(ParserContextFlagsE::InUsingMemberDecl))
        flags.add(AstVarDeclFlagsE::Using);

    storageFlags.add(topLevelStorageFlags_);
    storageFlags.add(aggregateStorageFlags_);

    SmallVector<AstNodeRef> vars;
    while (true)
    {
        // All names
        SmallVector<TokenRef> tokNames;
        while (true)
        {
            // A parameter named '_' is one the body leaves unnamed.
            TokenRef tokName = TokenRef::invalid();
            if (Token::isCompilerUniq(id()) || (isParameter && is(TokenId::KwdUnnamed)))
                tokName = consume();
            else
                tokName = expectAndConsume(TokenId::Identifier, DiagnosticId::parser_err_expected_token_fam_before);
            if (tokName.isInvalid())
                skipTo({TokenId::SymComma, TokenId::SymColon, TokenId::SymEqual});

            tokNames.push_back(tokName);

            if (consumeIf(TokenId::SymComma).isInvalid())
                break;
        }

        if (isNot(TokenId::SymColon) && isNot(TokenId::SymEqual))
            raiseError(DiagnosticId::parser_err_empty_var_decl, ref().offset(-1));

        // Type
        AstNodeRef nodeType     = AstNodeRef::invalid();
        bool       fwdCopyParam = false;
        if (consumeIf(TokenId::SymColon).isValid())
        {
            const PushContextFlags scopedContext{this, ParserContextFlagsE::InVarDeclType};
            const bool             prevFwdSeen = fwdSeenParam_;
            nodeType                           = parseType();
            fwdCopyParam                       = fwdSeenParam_ && !prevFwdSeen && fwdPassMode_ == FwdParseMode::Copy;
        }

        // Initialization
        AstNodeRef     nodeInit  = AstNodeRef::invalid();
        const TokenRef tokAssign = consumeIf(TokenId::SymEqual);
        if (tokAssign.isValid())
        {
            if (isParameter && tokNames.size() > 1)
                raiseError(DiagnosticId::parser_err_grouped_parameter_default, tokAssign);

            nodeInit = parseInitializerExpression(tokAssign);
        }

        // What a single and a multiple declaration share, everything but their names.
        const auto setDeclCommon = [&](auto* nodePtr) {
            nodePtr->flags()      = flags;
            nodePtr->storageFlags = storageFlags;
            if (isParameter)
                nodePtr->addFlag(AstVarDeclFlagsE::Parameter);
            if (fwdCopyParam)
                nodePtr->addFlag(AstVarDeclFlagsE::FwdCopy);

            nodePtr->nodeTypeRef = nodeType;
            nodePtr->nodeInitRef = nodeInit;
        };

        if (tokNames.size() == 1)
        {
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::SingleVarDecl>(tokStart);
            setDeclCommon(nodePtr);
            nodePtr->tokNameRef = tokNames[0];
            vars.push_back(nodeRef);
        }
        else
        {
            auto [nodeRef, nodePtr] = ast_->makeNode<AstNodeId::MultiVarDecl>(tokStart);
            setDeclCommon(nodePtr);
            nodePtr->spanNamesRef = ast_->pushSpan(tokNames.span());
            vars.push_back(nodeRef);
        }

        if (!is(TokenId::SymComma))
            break;

        // An attribute opens the next parameter: the list of parameters takes it from here.
        if (isParameter && nextId() == TokenId::SymAttrStart)
            break;

        consume();
    }

    // One single variable
    if (vars.size() == 1)
        return vars.front();

    // Multiple variables
    auto [nodeRef, nodePtr]  = ast_->makeNode<AstNodeId::VarDeclList>(ref());
    nodePtr->spanChildrenRef = ast_->pushSpan(vars.span());
    return nodeRef;
}

SWC_END_NAMESPACE();

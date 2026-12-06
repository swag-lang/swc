#pragma once
#include "Compiler/Lexer/Lexer.h"
#include "Compiler/Lexer/Token.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/Parser/Ast/AstNode.h"
#include "Support/Core/Flags.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/SmallVector.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

class SourceFile;
class TaskContext;

enum class SkipUntilFlagsE : uint32_t
{
    Zero      = 0,
    Consume   = 1 << 0,
    EolBefore = 1 << 1,
};
using SkipUntilFlags = EnumFlags<SkipUntilFlagsE>;

enum class ParserContextFlagsE : uint32_t
{
    Zero              = 0,
    InCompilerDefined = 1 << 0,
    InFunctionParam   = 1 << 1,
    InUsingMemberDecl = 1 << 2,
    InCallArgument    = 1 << 3,
    InVarDeclType     = 1 << 4,
    InAttribute       = 1 << 5,
    InClosureCapture  = 1 << 6,
    InNamespace       = 1 << 7,
    InType            = 1 << 8,
};
using ParserContextFlags = EnumFlags<ParserContextFlagsE>;

enum class ParserGeneratedMode : uint8_t
{
    TopLevel,
    Embedded,
    Aggregate,
    Enum,
};

// A function with a '#fwd' parameter is parsed twice: once as the copy variant
// ('#fwd' erased) and once as the move variant ('#fwd' behaves like '#move').
enum class FwdParseMode : uint8_t
{
    Copy,
    Move,
};

class Parser
{
public:
    void       parse(TaskContext& ctx, Ast& ast);
    AstNodeRef parseGenerated(TaskContext& ctx, Ast& ast, SourceView& srcView, ParserGeneratedMode mode, TokenRef startTokRef = TokenRef::invalid());

    static void finalizeAutoInlineCandidates(std::span<Ast* const> moduleAsts);

private:
    ParserContextFlags contextFlags_ = ParserContextFlagsE::Zero;

    TaskContext* ctx_ = nullptr;
    Ast*         ast_ = nullptr;

    const Token* firstToken_ = nullptr;
    const Token* curToken_   = nullptr;
    const Token* lastToken_  = nullptr;

    uint32_t depthParen_   = 0;
    uint32_t depthBracket_ = 0;
    uint32_t depthCurly_   = 0;

    uint32_t closureCaptureStopDepthParen_   = 0xFFFFFFFFu;
    uint32_t closureCaptureStopDepthBracket_ = 0xFFFFFFFFu;
    uint32_t closureCaptureStopDepthCurly_   = 0xFFFFFFFFu;

    // The statement parsed just before in the current statement list. Only a call there
    // can own a '{' that follows it, as its trailing code block.
    AstNodeRef lastStatementRef_ = AstNodeRef::invalid();

    // Depths of the control-statement header being parsed. At those depths, a '{' opens
    // the statement body, never a 'catch' handler.
    uint32_t blockHeaderDepthParen_   = 0xFFFFFFFFu;
    uint32_t blockHeaderDepthBracket_ = 0xFFFFFFFFu;
    uint32_t blockHeaderDepthCurly_   = 0xFFFFFFFFu;

    TokenRef lastErrorToken_ = TokenRef::invalid();

    TokenRef topLevelAccessRef_ = TokenRef::invalid();

    EnumFlags<AstVarStorageFlagsE> topLevelStorageFlags_ = AstVarStorageFlagsE::Zero;

    TokenRef aggregateAccessModifierRef_ = TokenRef::invalid();
    TokenRef aggregateReadOnlyRef_       = TokenRef::invalid();

    EnumFlags<AstVarStorageFlagsE> aggregateStorageFlags_ = AstVarStorageFlagsE::Zero;

    FwdParseMode fwdPassMode_ = FwdParseMode::Copy; // Variant emitted by this statement pass.
    FwdParseMode fwdCurMode_  = FwdParseMode::Copy; // Mode of the innermost function declaring #fwd.

    // Type-grammar bookkeeping used to describe the exact edit that migrates an old spelling.
    TokenRef typeOperandStartRef_ = TokenRef::invalid(); // First token of the operand parsed last by a type constructor.
    TokenRef typeOperandEndRef_   = TokenRef::invalid(); // Last token of that operand.
    TokenRef parenTypeInnerRef_   = TokenRef::invalid(); // First token inside the parentheses of the type being parsed.

    bool fwdDeclActive_         = false; // Inside a function declaring #fwd.
    bool fwdSeenParam_          = false; // The current parameter list contains #fwd.
    bool legacyGenericParams_   = false; // Reading a generic list written before the declared name.
    bool fwdStmtTrigger_        = false; // This statement needs a second parse for its #fwd function.

    uint32_t fwdReparseDepth_ = 0; // Move replay depth; suppresses duplicate diagnostics.

    const Token* tokPtr() const { return curToken_; }
    const Token& tok() const { return *(curToken_); }
    TokenId      id() const { return curToken_->id; }
    TokenId      nextId() const { return atEnd() ? TokenId::EndOfFile : curToken_[1].id; }
    bool         is(TokenId id0) const { return curToken_->id == id0; }
    bool         nextIs(TokenId id0) const { return atEnd() ? false : curToken_[1].id == id0; }
    bool         isNot(TokenId nid) const { return curToken_->id != nid; }
    bool         atEnd() const { return curToken_ >= lastToken_; }
    bool         isClosureCaptureEndPipe() const;
    bool         isBlockHeaderBodyStart() const;
    bool         isSwagErrAhead(AstNodeRef leftRef) const;
    bool         isCatchIntoAhead() const;

    bool isRecoveryClosingDelimiter() const
    {
        return (depthParen_ && is(TokenId::SymRightParen)) ||
               (depthBracket_ && is(TokenId::SymRightBracket)) ||
               (depthCurly_ && is(TokenId::SymRightCurly));
    }

    TokenRef ref() const
    {
        auto result = static_cast<TokenRef>(static_cast<uint32_t>(curToken_ - firstToken_));
#if SWC_HAS_REF_DEBUG_INFO
        result.dbgPtr = curToken_;
#endif

        return result;
    }

    template<typename... IDS>
    bool isAny(IDS... ids) const
    {
        return ((curToken_->id == ids) || ...);
    }

    template<typename... IDS>
    bool nextIsAny(IDS... ids) const
    {
        return ((curToken_[1].id == ids) || ...);
    }

    TokenRef consumeAssert(TokenId id);
    TokenRef consume();
    TokenRef consumeIf(TokenId id);
    TokenRef expectAndConsumeClosing(TokenId closeId, TokenRef openRef, std::initializer_list<TokenId> skipIds = {}, bool skipToEol = true);
    TokenRef expectAndConsume(TokenId id, DiagnosticId diagId);
    bool     prepareNextArgument();
    void     expectEndStatement();

    AstNodeRef parseCompoundValue(AstNodeId blockNodeId);
    Result     parseCompoundSeparator(AstNodeId blockNodeId, TokenId tokenEndId);
    Result     parseCompoundSeparatorUntil(AstNodeId blockNodeId, std::span<const TokenId> tokenEndIds);
    SpanRef    parseCompoundContent(AstNodeId blockNodeId, TokenId tokenStartId);
    SpanRef    parseCompoundContentInside(AstNodeId blockNodeId, TokenRef openTokRef, TokenId tokenStartId);
    SpanRef    parseCompoundContentUntil(AstNodeId blockNodeId, std::span<const TokenId> tokenEndIds);

    AstNodeRef parseGeneratedValue(ParserGeneratedMode mode);
    AstNodeRef parseGeneratedContent(ParserGeneratedMode mode);

    AstNodeRef parseInitializerList(AstNodeRef nodeWhat);
    AstNodeRef parseFunctionArguments(AstNodeRef nodeExpr);
    void       markCallCalleeNode(AstNodeRef nodeRef);
    TokenId    swagIntrinsicId(AstNodeRef nodeExpr) const;
    AstNodeRef lowerSwagIntrinsicCall(AstNodeRef nodeExpr, SpanRef spanArgsRef, TokenRef tokCallRef);
    AstNodeRef parseArraySlicingIndex(AstNodeRef nodeRef);

    AstModifierFlags parseModifiers();

    AstNodeRef parseBinaryExpr(int minPrecedence);
    SpanRef    parseQualifiedName();
    AstNodeRef parseLambdaParam(bool isType);

    template<AstNodeId ID>
    AstNodeRef parseAttributeList();

    template<AstNodeId ID>
    AstNodeRef parseAggregateDecl();

    template<AstNodeId ID>
    AstNodeRef parseCompilerIfStmt();

    template<AstNodeId ID>
    AstNodeRef parseCompilerIfBody(TokenRef tokRef);

    template<AstNodeId ID>
    AstNodeRef parseCompilerStatic();

    template<AstNodeId ID>
    AstNodeRef parseCompilerSwitch(TokenRef staticTokRef);

    template<AstNodeId ID>
    AstNodeRef parseCompound(TokenId tokenStartId)
    {
        auto [nodeRef, nodePtr] = ast_->makeNode<ID>(ref());

        nodePtr->spanChildrenRef = parseCompoundContent(ID, tokenStartId);

        return nodeRef;
    }

    AstNodeRef parseAssignStmt();
    AstNodeRef parseAggregateAccessModifier();
    AstNodeRef parseAggregateBody();
    AstNodeRef parseAnonymousAggregateTypeBody();
    AstNodeRef parseAggregateValue();
    AstNodeRef parseTaggedUnionCase();
    AstNodeRef parseTaggedUnionTag();
    AstNodeRef parseAlias();
    AstNodeRef parseAttrDecl();
    AstNodeRef parseAttributeValue();
    AstNodeRef parseBinaryExpr();
    AstNodeRef parseBreak();
    AstNodeRef parseCast();
    AstNodeRef parseClosureArg();

    AstNodeRef parseCompilerExpression();
    AstNodeRef parseCompilerDiagnostic();
    void       parseCompilerArgumentList(TokenRef tokRef, uint32_t minCount, uint32_t maxCount, bool asCompilerExpressions, SmallVector<AstNodeRef>& outArgs);
    AstNodeRef parseCompilerCall(uint32_t minCount, uint32_t maxCount);
    AstNodeRef parseCompilerCallOne();
    AstNodeRef parseCompilerRun();
    AstNodeRef parseCompilerCode();
    bool       isCodeLiteralBinderAhead() const;
    SpanRef    parseCodeBinderNames();
    SpanRef    parseCodeTypeParams();
    AstNodeRef parseCompilerFunc();
    AstNodeRef parseCompilerGlobal();
    AstNodeRef parseCompilerImport();
    AstNodeRef parseCompilerInject();
    AstNodeRef parseCompilerMessageFunc();
    AstNodeRef parseScope();
    AstNodeRef parseCompilerTypeExpr();
    AstNodeRef parseCompilerTypeOf();

    AstNodeRef parseConstraint();
    void       parseConstraintList(SmallVector<AstNodeRef>& outRefs);

    AstNodeRef parseContinue();
    AstNodeRef parseVarDeclDecomposition();
    AstNodeRef parseDestructuringPattern(bool declaration, SmallVector<TokenRef>* bindings = nullptr);
    void       parseDestructuringFieldName(SmallVector<TokenRef>& fieldNames, bool named);
    bool       isDestructuringAssignmentAhead() const;
    AstNodeRef parseDefer();
    AstNodeRef parseDiscard();
    AstNodeRef parseControlBlock();
    AstNodeRef parseEmbeddedStmt();
    AstNodeRef parseStatementInBlock();
    AstNodeRef parseEnumDecl();
    AstNodeRef parseEnumValue();

    AstNodeRef parseErrorManagementExpr();
    void       parseCatchBinding(TokenRef& outErrNameTokRef, AstNodeRef& outCaptureRef);
    void       parseCatchHandlerOrFallback(AstNodeRef& outHandlerRef, bool statement);
    AstNodeRef parseBlockHeaderExpression();
    AstNodeRef parseErrorManagementStmt();
    AstNodeRef parseExpression();
    bool       isForeignFunctionKeyword() const;
    TokenRef   findMisalignedInnerOpening(TokenRef openRef) const;
    AstNodeRef parseRangeExpression();

    AstNodeRef parseFail();
    AstNodeRef parseFallThrough();
    AstNodeRef parseFile();
    AstNodeRef parseFor();
    AstNodeRef parseParallelFor(bool fallible = false);
    AstNodeRef makeParallelBoundParam(TokenRef tokName);
    AstNodeRef parseForLoop();
    AstNodeRef parseForCpp();
    AstNodeRef parseForInfinite();

    AstNodeRef parseFunctionDecl(bool isInterfaceDefinition = false);
    AstNodeRef parseFunctionBody();
    void       classifyAutoInlineBody(AstFunctionDecl& decl, TokenRef bodyStartRef) const;

    AstNodeRef parseFunctionParam();
    AstNodeRef parseFunctionParamList();

    AstNodeRef parseGenericParam();
    bool       isGenericParamListStart() const;
    SpanRef    parseGenericParamsAfterName();
    SpanRef    parseLegacyGenericParams(TokenRef& outOpenRef, TokenRef& outCloseRef);
    void       reportLegacyGenericParams(TokenRef keywordRef, TokenRef openRef, TokenRef closeRef, TokenRef nameRef, std::string_view modifiers, bool isFunction);
    Utf8       sourceTokensText(TokenRef firstRef, TokenRef endRef, bool dropMarkers) const;
    AstNodeRef parseAccessModifier();
    AstNodeRef parseIdentifierWithGenericArguments();
    AstNodeRef parseIdentifierType();
    AstNodeRef parseIf();
    AstNodeRef parseImpl();
    AstNodeRef parseInitializerExpression(TokenRef tokAssign);
    AstNodeRef parseInterfaceDecl();
    AstNodeRef parseInterfaceValue();
    AstNodeRef parseIntrinsicCall(uint32_t numParams);
    AstNodeRef parseIntrinsicCallConstantExpr();
    AstNodeRef parseIntrinsicCallExpr(uint32_t numParams);

    // 'Swag.drop', 'Swag.postCopy' and 'Swag.postMove' share one syntax: a target and an optional count.
    template<AstNodeId NODE_ID>
    AstNodeRef parseLifecycleIntrinsic();
    AstNodeRef parseIntrinsicInit();

    AstNodeRef parseLogicalExpr(int minPrecedence);

    AstNodeRef parseLambdaExpression();
    AstNodeRef parseLambdaType();
    AstNodeRef parseLambdaParam();
    AstNodeRef parseLambdaArgumentExpr();

    AstNodeRef parseLiteral();
    AstNodeRef parseRawStringLiteral();
    AstNodeRef parseLiteralArray();
    AstNodeRef parseLiteralExpression();
    AstNodeRef parseLiteralStruct();

    AstNodeRef parseLogicalExpr();
    AstNodeRef parseNamedArg();
    AstNodeRef parseNamespace();
    AstNodeRef parseParenExpr();
    void       skipMisplacedTypePatternBinding();
    AstNodeRef parsePostFixExpression();
    AstNodeRef parseIdentifierSuffixValue();
    AstNodeRef parseGenericArgumentSuffix(AstNodeRef nodeRef);
    TokenRef   parseParenArgumentExpressions(SmallVector<AstNodeRef>& outArgs);
    AstNodeRef parseDynamicTypeTarget();
    AstNodeRef parseIdentifier();
    AstNodeRef parseAutoMemberAccessExpr();
    AstNodeRef parsePrefixExpr();
    AstNodeRef parsePrimaryExpression();
    AstNodeRef parseQualifiedIdentifier();
    AstNodeRef parseRelationalExpr(int minPrecedence);
    AstNodeRef parseRelationalExpr();
    AstNodeRef parseCurrentReturnType();
    AstNodeRef parseReturn();
    AstNodeRef parseSingleType();

    EnumFlags<AstVarStorageFlagsE> parseStorageModifiers();

    AstNodeRef parseStructDecl();
    AstNodeRef parseSubType();
    AstNodeRef parseSubType(bool allowNullableSuffix);
    AstNodeRef parseSubTypeNoQualifiers();
    AstNodeRef parseTypeOperand(TokenRef& outConstRef);
    AstNodeRef wrapConstType(AstNodeRef typeRef, TokenRef constRef);
    bool       isMaybeType(bool inExpression) const;
    bool       isTypeConstructorStart() const;
    TokenRef   lastConsumedRef() const;
    void       reportNullableSuffix(TokenRef startRef, TokenRef questionRef);
    void       reportConstBeforeConstructor(TokenRef constRef);

    AstNodeRef parseSwitch();
    AstNodeRef parseSwitchCaseDefault();

    AstNodeRef parseTopLevelCall();
    AstNodeRef parseTopLevelStorageModifier();
    AstNodeRef parseTopLevelDeclOrBlock();
    AstNodeRef parseTopLevelStmt();
    AstNodeRef parseType();
    AstNodeRef parseUnionDecl();
    AstNodeRef parseUnreachable();
    AstNodeRef parseUsing();
    AstNodeRef parseVarDecl(bool isParameter = false);
    AstNodeRef parseWhile();
    AstNodeRef parseWith();

    bool skipTo(const SmallVector<TokenId>& targets, SkipUntilFlags flags = SkipUntilFlagsE::Zero);
    bool skipAfter(const SmallVector<TokenId>& targets, SkipUntilFlags flags = SkipUntilFlagsE::Zero);
    bool skip(const SmallVector<TokenId>& targets, SkipUntilFlags flags);

    void        setReportArguments(Diagnostic& diag, TokenRef tokRef) const;
    static void setReportExpected(Diagnostic& diag, TokenId expectedTknId);
    void        setReportSymbol(Diagnostic& diag, TokenRef tokRef) const;
    void        setReportArgumentCount(Diagnostic& diag, TokenRef calleeRef, uint32_t expectedCount, uint32_t actualCount, bool atLeast) const;

    Diagnostic reportExpectedControlBlock(TokenRef tknRefAfterHeader);
    void       reportEmptySwitchCase(AstNodeRef caseRef, TokenRef boundaryRef, DiagnosticId noteId);
    void       reportEmptySwitchBody(TokenRef openRef, TokenRef closeRef);
    Diagnostic reportArgumentCountError(DiagnosticId id, TokenRef calleeRef, TokenRef errorRef, uint32_t expectedCount, uint32_t actualCount, bool atLeast = false);
    Diagnostic reportArgumentCountError(DiagnosticId id, TokenRef calleeRef, AstNodeRef errorRef, uint32_t expectedCount, uint32_t actualCount, bool atLeast = false);
    void       reportArgumentCountForList(TokenRef calleeRef, const SmallVector<AstNodeRef>& args, uint32_t minCount, uint32_t maxCount, bool atLeastWhenUnbounded);

    void       enhanceReportError(Diagnostic& diag, DiagnosticId id, TokenRef tknRef) const;
    void       finishReportError(Diagnostic& diag, TokenRef tknRef);
    Diagnostic reportError(DiagnosticId id, TokenRef tknRef);
    Diagnostic reportError(DiagnosticId id, AstNodeRef nodeRef);

    void raiseError(DiagnosticId id, TokenRef tknRef);
    void raiseExpected(DiagnosticId id, TokenRef tknRef, TokenId tknExpected);
    void tryEnhanceUnexpectedToken(Diagnostic& diag, TokenRef tknRef) const;

    bool hasContextFlag(ParserContextFlags flags) const { return contextFlags_.has(flags); }

    struct PushContextFlags
    {
        Parser*            parser;
        ParserContextFlags oldFlags;

        PushContextFlags(Parser* p, ParserContextFlags flags)
        {
            parser   = p;
            oldFlags = p->contextFlags_;

            p->contextFlags_.add(flags);
        }

        ~PushContextFlags()
        {
            parser->contextFlags_ = oldFlags;
        }
    };

    // Starts a statement list: its first statement follows nothing.
    struct PushStatementList
    {
        Parser*    parser;
        AstNodeRef oldLastStatement;

        explicit PushStatementList(Parser* p)
        {
            parser               = p;
            oldLastStatement     = p->lastStatementRef_;
            p->lastStatementRef_ = AstNodeRef::invalid();
        }

        ~PushStatementList()
        {
            parser->lastStatementRef_ = oldLastStatement;
        }
    };

    // Marks what is parsed during its lifetime as the header of a control statement,
    // whose body follows at the current nesting depths.
    struct PushBlockHeader
    {
        Parser*  parser;
        uint32_t oldParen;
        uint32_t oldBracket;
        uint32_t oldCurly;

        explicit PushBlockHeader(Parser* p)
        {
            parser     = p;
            oldParen   = p->blockHeaderDepthParen_;
            oldBracket = p->blockHeaderDepthBracket_;
            oldCurly   = p->blockHeaderDepthCurly_;

            p->blockHeaderDepthParen_   = p->depthParen_;
            p->blockHeaderDepthBracket_ = p->depthBracket_;
            p->blockHeaderDepthCurly_   = p->depthCurly_;
        }

        ~PushBlockHeader()
        {
            parser->blockHeaderDepthParen_   = oldParen;
            parser->blockHeaderDepthBracket_ = oldBracket;
            parser->blockHeaderDepthCurly_   = oldCurly;
        }
    };
};

inline EnumFlags<AstVarStorageFlagsE> Parser::parseStorageModifiers()
{
    EnumFlags<AstVarStorageFlagsE> storageFlags = AstVarStorageFlagsE::Zero;

    for (;;)
    {
        AstVarStorageFlagsE storageFlag = AstVarStorageFlagsE::Zero;
        switch (id())
        {
            case TokenId::KwdLate:
                storageFlag = AstVarStorageFlagsE::Late;
                break;

            case TokenId::KwdTls:
                storageFlag = AstVarStorageFlagsE::Tls;
                break;

            case TokenId::KwdGlobal:
                storageFlag = AstVarStorageFlagsE::Global;
                break;

            default:
                break;
        }

        if (storageFlag == AstVarStorageFlagsE::Zero)
            break;

        if (storageFlags.has(storageFlag))
        {
            const Diagnostic diag = reportError(DiagnosticId::parser_err_duplicate_storage_modifier, ref());
            diag.report(*ctx_);
        }

        storageFlags.add(storageFlag);
        consume();
    }

    return storageFlags;
}

inline void Parser::parseDestructuringFieldName(SmallVector<TokenRef>& fieldNames, bool named)
{
    TokenRef fieldNameRef = TokenRef::invalid();
    if (named)
    {
        if (is(TokenId::KwdUnnamed))
        {
            const Diagnostic diag = reportError(DiagnosticId::parser_err_named_pattern_field, ref());
            diag.report(*ctx_);
        }
        fieldNameRef = ref();
        if (is(TokenId::Identifier) && nextIs(TokenId::SymColon))
        {
            consume();
            consumeAssert(TokenId::SymColon);
        }
    }
    else if (is(TokenId::Identifier) && nextIs(TokenId::SymColon))
    {
        const Diagnostic diag = reportError(DiagnosticId::parser_err_mixed_destructuring, ref());
        diag.report(*ctx_);
        consume();
        consumeAssert(TokenId::SymColon);
    }
    fieldNames.push_back(fieldNameRef);
}

inline bool Parser::prepareNextArgument()
{
    // Leave an enclosing container closer for the closing-delimiter diagnostic.
    if (isAny(TokenId::SymRightCurly, TokenId::SymRightBracket))
        return false;

    if (expectAndConsume(TokenId::SymComma, DiagnosticId::parser_err_expected_token).isInvalid())
        skipTo({TokenId::SymComma, TokenId::SymRightParen});

    return !is(TokenId::SymRightParen);
}

inline void Parser::reportArgumentCountForList(TokenRef calleeRef, const SmallVector<AstNodeRef>& args, uint32_t minCount, uint32_t maxCount, bool atLeastWhenUnbounded)
{
    if (args.size() < minCount)
    {
        const Diagnostic diag = reportArgumentCountError(DiagnosticId::parser_err_too_few_arguments, calleeRef, ref(), minCount, static_cast<uint32_t>(args.size()), atLeastWhenUnbounded && maxCount == UINT32_MAX);
        diag.report(*ctx_);
    }
    else if (args.size() > maxCount)
    {
        const Diagnostic diag = reportArgumentCountError(DiagnosticId::parser_err_too_many_arguments, calleeRef, args[maxCount], maxCount, static_cast<uint32_t>(args.size()));
        diag.report(*ctx_);
    }
}

inline void Parser::parseConstraintList(SmallVector<AstNodeRef>& outRefs)
{
    while (is(TokenId::KwdWhere))
    {
        const Token*     loopStartToken = curToken_;
        const AstNodeRef whereRef       = parseConstraint();
        if (whereRef.isValid())
            outRefs.push_back(whereRef);

        if (loopStartToken == curToken_)
            consume();
    }
}

SWC_END_NAMESPACE();

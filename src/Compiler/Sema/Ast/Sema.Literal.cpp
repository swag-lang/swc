#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Lexer/LangSpec.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Main/CompilerInstance.h"
#include "Main/Global.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Report/Assert.h"
#include "Support/Report/DiagnosticTypes.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result raiseNumberTooBig(Sema& sema, const SourceCodeRef& codeRef, std::string_view value)
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_number_too_big, codeRef);
        diag.addArgument(Diagnostic::ARG_VALUE, value);
        diag.report(sema.ctx());

        return Result::Error;
    }

    uint32_t stringDelimiterSize(TokenId id)
    {
        switch (id)
        {
            case TokenId::StringLine:
                return 1;

            case TokenId::StringMultiLine:
                return 3;

            default:
                SWC_UNREACHABLE();
        }
    }

    uint32_t stringAlignColumn(const Token& tok, const SourceView& srcView)
    {
        SWC_ASSERT(tok.id == TokenId::StringMultiLine);

        const auto it = std::ranges::upper_bound(srcView.lines(), tok.byteStart);
        SWC_ASSERT(it != srcView.lines().begin());

        return tok.byteStart - *std::prev(it) + stringDelimiterSize(tok.id);
    }

    // Trim continuation-line indentation up to the opening delimiter column
    // but never invent padding when a line starts earlier on purpose.
    Utf8 normalizeMultilineLiteral(std::string_view str, uint32_t alignColumn, const LangSpec& langSpec)
    {
        Utf8 result;
        result.reserve(str.size());

        bool atLineStart = false;
        for (size_t i = 0; i < str.size();)
        {
            if (atLineStart)
            {
                uint32_t eat = 0;
                while (eat < alignColumn && i < str.size() && langSpec.isBlank(static_cast<unsigned char>(str[i])))
                {
                    ++i;
                    ++eat;
                }

                atLineStart = false;
                if (i >= str.size())
                    break;
            }

            if (str[i] == '\r')
            {
                result += '\n';
                ++i;
                if (i < str.size() && str[i] == '\n')
                    ++i;

                atLineStart = true;
                continue;
            }

            if (str[i] == '\n')
            {
                result += '\n';
                ++i;
                atLineStart = true;
                continue;
            }

            result += str[i];
            ++i;
        }

        return result;
    }

    Utf8 foldEscapedEols(std::string_view str)
    {
        Utf8 result;
        result.reserve(str.size());

        for (size_t i = 0; i < str.size(); ++i)
        {
            if (str[i] != '\\' || i + 1 >= str.size())
            {
                result += str[i];
                continue;
            }

            if (str[i + 1] == '\n')
            {
                ++i;
                continue;
            }

            if (str[i + 1] == '\r')
            {
                ++i;
                if (i + 1 < str.size() && str[i + 1] == '\n')
                    ++i;

                continue;
            }

            // An escaped backslash does not escape the end of the line that follows it.
            result += str[i];
            if (str[i + 1] == '\\')
                result += str[++i];
        }

        return result;
    }

    void parseHexEscape(const Utf8& str, size_t& index, size_t maxDigits, char32_t& valueOut, const LangSpec& langSpec)
    {
        char32_t value  = 0;
        size_t   digits = 0;

        do
        {
            SWC_ASSERT(index + 1 < str.size());
            const auto h = static_cast<unsigned char>(str[++index]);
            SWC_ASSERT(langSpec.isHexNumber(h));

            value <<= 4;
            if (langSpec.isHexNumber(h))
            {
                const unsigned char c = (h >= 'A' && h <= 'F') ? (h + 32) : h;
                value += (c <= '9') ? (c - '0') : (10u + (c - 'a'));
            }

            ++digits;
        } while (digits < maxDigits && index + 1 < str.size() && langSpec.isHexNumber(static_cast<unsigned char>(str[index + 1])));

        valueOut = value;
    }

    char32_t decodeEscapeSequence(const Utf8& str, size_t& index, const LangSpec& langSpec)
    {
        SWC_ASSERT(index < str.size());
        SWC_ASSERT(str[index] == '\\');
        SWC_ASSERT(index + 1 < str.size());

        const char esc = str[++index];

        switch (esc)
        {
            case '0': return '\0';
            case 'a': return '\a';
            case 'b': return '\b';
            case '\\': return '\\';
            case 't': return '\t';
            case 'n': return '\n';
            case 'f': return '\f';
            case 'r': return '\r';
            case 'v': return '\v';
            case '\'': return '\'';
            case '\"': return '\"';

            case 'x':
            {
                char32_t cp = 0;
                parseHexEscape(str, index, 2, cp, langSpec);
                return cp;
            }

            case 'u':
            {
                char32_t cp = 0;
                parseHexEscape(str, index, 4, cp, langSpec);
                return cp;
            }

            case 'U':
            {
                char32_t cp = 0;
                parseHexEscape(str, index, 8, cp, langSpec);
                return cp;
            }

            default:
                SWC_UNREACHABLE();
        }
    }

    enum class LiteralChildBindingKind : uint8_t
    {
        StructLike,
        ArrayLike,
    };

    Result resolveLiteralChildBindingType(Sema& sema, LiteralChildBindingKind kind, std::span<const AstNodeRef> children, AstNodeRef childRef, TypeRef targetTypeRef, TypeRef& outBindingTypeRef)
    {
        if (kind == LiteralChildBindingKind::StructLike)
            return SemaHelpers::resolveStructLikeChildBindingType(sema, children, childRef, targetTypeRef, outBindingTypeRef);

        return SemaHelpers::resolveArrayLikeChildBindingType(sema, sema.visit().preChildIndex(), targetTypeRef, outBindingTypeRef);
    }

    Result pushLiteralChildBindingType(Sema& sema, LiteralChildBindingKind kind, std::span<const AstNodeRef> children, AstNodeRef childRef, bool* outPushed = nullptr)
    {
        if (outPushed)
            *outPushed = false;

        const std::span<const TypeRef> bindingTypes = sema.frame().bindingTypes();
        for (size_t bindingIndex = bindingTypes.size(); bindingIndex > 0; --bindingIndex)
        {
            TypeRef bindingTypeRef = TypeRef::invalid();
            SWC_RESULT(resolveLiteralChildBindingType(sema, kind, children, childRef, bindingTypes[bindingIndex - 1], bindingTypeRef));
            if (!bindingTypeRef.isValid())
                continue;

            auto frame = sema.frame();
            frame.pushBindingType(bindingTypeRef);
            sema.pushFramePopOnPostChild(std::move(frame), childRef);
            if (outPushed)
                *outPushed = true;

            break;
        }

        return Result::Continue;
    }

    // Without an expected type, an earlier element supplies the scope for
    // auto-members: [E.A, .B, .C] resolves .B and .C against E.
    Result pushArrayLiteralSiblingBindingType(Sema& sema, std::span<const AstNodeRef> children, AstNodeRef childRef)
    {
        if (sema.node(childRef).isNot(AstNodeId::AutoMemberAccessExpr))
            return Result::Continue;

        for (const AstNodeRef siblingRef : children)
        {
            if (siblingRef == childRef)
                break;

            const TypeRef siblingTypeRef = sema.viewType(siblingRef).typeRef();
            if (!siblingTypeRef.isValid())
                continue;

            auto frame = sema.frame();
            frame.pushBindingType(siblingTypeRef);
            sema.pushFramePopOnPostChild(std::move(frame), childRef);
            break;
        }

        return Result::Continue;
    }

    // Unsized elements have no runtime width and would be skipped by aggregate
    // layout. Prefer an existing common concrete scalar type; otherwise give
    // each constant its default width. Defaulting before checking siblings
    // could widen an otherwise narrow array to s32.
    Result sizeUnsizedArrayElements(Sema& sema, std::span<const AstNodeRef> elements, SmallVector<TypeRef>& elemTypes)
    {
        TypeRef sizedTypeRef = TypeRef::invalid();
        bool    oneWidth     = true;
        bool    anyUnsized   = false;

        for (const TypeRef elemTypeRef : elemTypes)
        {
            if (sema.typeMgr().get(elemTypeRef).isScalarUnsized())
            {
                anyUnsized = true;
                continue;
            }

            if (!sizedTypeRef.isValid())
                sizedTypeRef = elemTypeRef;
            else if (sizedTypeRef != elemTypeRef)
                oneWidth = false;
        }

        if (!anyUnsized)
            return Result::Continue;

        TypeRef targetTypeRef = TypeRef::invalid();
        if (sizedTypeRef.isValid() && oneWidth && sema.typeMgr().get(sizedTypeRef).isConcreteScalar())
            targetTypeRef = sizedTypeRef;

        for (size_t index = 0; index < elements.size(); ++index)
        {
            if (!sema.typeMgr().get(elemTypes[index]).isScalarUnsized())
                continue;

            SemaNodeView view = sema.viewNodeTypeConstant(elements[index]);
            if (targetTypeRef.isValid())
                SWC_RESULT(Cast::castIfNeeded(sema, view, targetTypeRef, CastKind::Implicit));
            else
            {
                ConstantRef concretizedRef;
                SWC_RESULT(Cast::concretizeConstant(sema, concretizedRef, view.nodeRef(), view.cstRef(), TypeInfo::Sign::Unknown));

                sema.setConstant(view.nodeRef(), concretizedRef);
                view.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            }

            elemTypes[index] = view.typeRef();
        }

        return Result::Continue;
    }

}

Result AstBoolLiteral::semaPreNode(Sema& sema) const
{
    const Token& tok = sema.token(codeRef());
    if (tok.is(TokenId::KwdTrue))
        sema.setConstant(sema.curNodeRef(), sema.cstMgr().cstTrue());
    else if (tok.is(TokenId::KwdFalse))
        sema.setConstant(sema.curNodeRef(), sema.cstMgr().cstFalse());
    else
        SWC_UNREACHABLE();

    return Result::SkipChildren;
}

Result AstNullLiteral::semaPreNode(Sema& sema)
{
    sema.setConstant(sema.curNodeRef(), sema.cstMgr().cstNull());
    return Result::SkipChildren;
}

Result AstCharacterLiteral::semaPreNode(Sema& sema) const
{
    const TaskContext& ctx     = sema.ctx();
    const Token&       tok     = sema.token(codeRef());
    const SourceView&  srcView = sema.compiler().srcView(srcViewRef());
    std::string_view   str     = tok.string(srcView);

    str = str.substr(1, str.size() - 2);

    char32_t value = 0;

    if (!tok.hasFlag(TokenFlagsE::Escaped))
    {
        auto [buf, wc, eat] = Utf8Helper::decodeOneChar(reinterpret_cast<const char8_t*>(str.data()), reinterpret_cast<const char8_t*>(str.data() + str.size()));

        value = wc;
    }
    else
    {
        const LangSpec& langSpec = sema.compiler().global().langSpec();

        SWC_ASSERT(!str.empty());
        SWC_ASSERT(str[0] == '\\');

        size_t i = 0;
        value    = decodeEscapeSequence(str, i, langSpec);

        SWC_ASSERT(i + 1 == str.size());
    }

    const auto val = ConstantValue::makeChar(ctx, value);
    sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(ctx, val));

    return Result::SkipChildren;
}

Result AstStringLiteral::semaPreNode(Sema& sema) const
{
    const TaskContext& ctx     = sema.ctx();
    const Token&       tok     = sema.token(codeRef());
    const SourceView&  srcView = sema.compiler().srcView(srcViewRef());
    std::string_view   str     = tok.string(srcView);

    switch (tok.id)
    {
        case TokenId::StringLine:
            str = str.substr(1, str.size() - 2);
            break;

        case TokenId::StringMultiLine:
            str = str.substr(3, str.size() - 6);
            break;

        default:
            SWC_UNREACHABLE();
    }

    const LangSpec& langSpec = sema.compiler().global().langSpec();
    const bool      isRaw    = tok.hasFlag(TokenFlagsE::Raw);

    Utf8             normalized;
    std::string_view value = str;

    if (tok.id == TokenId::StringMultiLine && tok.hasFlag(TokenFlagsE::EolInside))
    {
        // Re-indentation is layout, not escaping, so it still applies to a raw literal. Folding
        // an escaped end-of-line is an escape, so it does not.
        normalized = normalizeMultilineLiteral(str, stringAlignColumn(tok, srcView), langSpec);
        if (!isRaw)
            normalized = foldEscapedEols(normalized);

        value = normalized;
    }

    if (isRaw || !tok.hasFlag(TokenFlagsE::Escaped))
    {
        auto val = ConstantValue::makeString(ctx, value);
        val.setTypeRef(sema.typeMgr().addType(TypeInfo::makeString()));
        sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(ctx, val));

        return Result::SkipChildren;
    }

    Utf8 result;
    result.reserve(value.size());

    for (size_t i = 0; i < value.size(); ++i)
    {
        const char ch = value[i];

        if (ch != '\\')
        {
            result += ch;
            continue;
        }

        const char32_t cp = decodeEscapeSequence(value, i, langSpec);
        result += cp;
    }

    auto val = ConstantValue::makeString(ctx, result);
    val.setTypeRef(sema.typeMgr().addType(TypeInfo::makeString()));
    sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(ctx, val));

    return Result::SkipChildren;
}

Result AstBinaryLiteral::semaPreNode(Sema& sema) const
{
    const TaskContext& ctx    = sema.ctx();
    const Token&       tok    = sema.token(codeRef());
    const auto         tokStr = tok.string(sema.compiler().srcView(srcViewRef()));
    auto               str    = tokStr;

    SWC_ASSERT(str.size() > 2);
    SWC_ASSERT(str[0] == '0' && (str[1] == 'b' || str[1] == 'B'));

    str = str.substr(2);

    const LangSpec& langSpec = sema.compiler().global().langSpec();
    ApsInt          value;
    for (const char c : str)
    {
        if (langSpec.isNumberSep(c))
            continue;

        bool over = false;
        value.logicalShiftLeft(1, over);
        if (over)
            return raiseNumberTooBig(sema, codeRef(), tokStr);

        value.bitwiseOr((c == '1') ? 1 : 0);
    }

    value.setUnsigned(true);
    const auto val = ConstantValue::makeIntUnsized(ctx, value, TypeInfo::Sign::Unknown);
    sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(ctx, val));

    return Result::SkipChildren;
}

Result AstHexaLiteral::semaPreNode(Sema& sema) const
{
    const TaskContext& ctx    = sema.ctx();
    const Token&       tok    = sema.token(codeRef());
    const auto         tokStr = tok.string(sema.compiler().srcView(srcViewRef()));
    auto               str    = tokStr;

    SWC_ASSERT(str.size() > 2);
    SWC_ASSERT(str[0] == '0' && (str[1] == 'x' || str[1] == 'X'));

    str = str.substr(2);

    const LangSpec& langSpec = sema.compiler().global().langSpec();
    ApsInt          value;
    for (const char c : str)
    {
        if (langSpec.isNumberSep(c))
            continue;

        bool over = false;
        value.logicalShiftLeft(4, over);
        if (over)
        {
            raiseNumberTooBig(sema, codeRef(), tokStr);

            return Result::Error;
        }

        const unsigned char h     = (c >= 'A' && c <= 'F') ? (c + 32) : c;
        const size_t        digit = (c <= '9') ? (c - '0') : (10u + (h - 'a'));
        value.bitwiseOr(digit & 0xF);
    }

    value.setUnsigned(true);
    const auto val = ConstantValue::makeIntUnsized(ctx, value, TypeInfo::Sign::Unknown);
    sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(ctx, val));

    return Result::SkipChildren;
}

Result AstIntegerLiteral::semaPreNode(Sema& sema) const
{
    const TaskContext& ctx = sema.ctx();
    const Token&       tok = sema.token(codeRef());
    const auto         str = tok.string(sema.compiler().srcView(srcViewRef()));

    SWC_ASSERT(!str.empty());

    const LangSpec& langSpec = sema.compiler().global().langSpec();

    ApInt value;
    for (const char c : str)
    {
        if (langSpec.isNumberSep(c))
            continue;

        if (c < '0' || c > '9')
        {
            SWC_ASSERT(false && "decimal literal contains a non-decimal digit");
            continue;
        }

        const auto digit = static_cast<size_t>(c - '0');

        bool over = false;
        value.mul(10, over);
        if (over)
        {
            raiseNumberTooBig(sema, codeRef(), str);

            return Result::Error;
        }

        value.add(digit, over);
        if (over)
        {
            raiseNumberTooBig(sema, codeRef(), str);

            return Result::Error;
        }
    }

    const auto val = ConstantValue::makeIntUnsized(ctx, ApsInt{value, false}, TypeInfo::Sign::Unknown);
    sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(ctx, val));

    return Result::SkipChildren;
}

Result AstFloatLiteral::semaPreNode(Sema& sema) const
{
    const TaskContext& ctx = sema.ctx();
    const Token&       tok = sema.token(codeRef());
    const auto         str = tok.string(sema.compiler().srcView(srcViewRef()));

    SWC_ASSERT(!str.empty());

    const LangSpec& langSpec = sema.compiler().global().langSpec();

    ApInt intValue;

    bool seenDot      = false;
    bool seenExp      = false;
    bool expNegative  = false;
    bool expSignSeen  = false;
    bool expDigitSeen = false;

    size_t  fracDigits = 0; // Fractional digits.
    int64_t expValue   = 0; // Explicit exponent.

    for (const char c : str)
    {
        // Skip separators while parsing to avoid a temporary cleaned string.
        if (langSpec.isNumberSep(c))
            continue;

        if (langSpec.isDigit(c))
        {
            const auto digit = static_cast<uint32_t>(c - '0');

            if (!seenExp)
            {
                bool over = false;
                intValue.mul(10, over);
                if (over)
                {
                    raiseNumberTooBig(sema, codeRef(), str);

                    return Result::Error;
                }

                intValue.add(digit, over);
                if (over)
                {
                    raiseNumberTooBig(sema, codeRef(), str);

                    return Result::Error;
                }

                if (seenDot)
                    ++fracDigits;
            }
            else
            {
                expDigitSeen = true;

                // Avoid overflow of expValue
                if (expValue <= (INT64_MAX - digit) / 10)
                {
                    expValue = expValue * 10 + digit;
                }
                else
                {
                    raiseNumberTooBig(sema, codeRef(), str);

                    return Result::Error;
                }
            }

            continue;
        }

        if (c == '.' && !seenExp)
        {
            if (seenDot)
            {
                SWC_ASSERT(false && "Multiple '.' in float literal");
                continue;
            }

            seenDot = true;
            continue;
        }

        if ((c == 'e' || c == 'E') && !seenExp)
        {
            seenExp = true;
            continue;
        }

        if ((c == '+' || c == '-') && seenExp && !expSignSeen && !expDigitSeen)
        {
            expSignSeen = true;
            expNegative = (c == '-');
            continue;
        }

        SWC_UNREACHABLE();
    }

    int64_t totalExp10 = 0;

    if (seenExp)
    {
        SWC_ASSERT(expDigitSeen);
        totalExp10 = expNegative ? -expValue : expValue;
    }

    // Apply fractional shift: e.g., 1.234e2  => 1234 * 10^(2 - 3) = 1234 * 10^-1
    if (fracDigits > 0)
    {
        if (totalExp10 < (std::numeric_limits<int64_t>::min)() + static_cast<int64_t>(fracDigits))
        {
            raiseNumberTooBig(sema, codeRef(), str);

            return Result::Error;
        }

        totalExp10 -= static_cast<int64_t>(fracDigits);
    }

    ApFloat value;
    value.set(intValue, totalExp10);

    const ConstantValue val = ConstantValue::makeFloatUnsized(ctx, value);
    sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(ctx, val));

    return Result::SkipChildren;
}

Result AstStructLiteral::semaPostNode(Sema& sema) const
{
    SmallVector<AstNodeRef> children;
    collectChildren(children, sema.ast());

    // A positional value in braces is resolved against the struct the literal initializes, so
    // the literal itself accepts it. A destination that is not a struct rejects it.
    const bool autoName = sema.token(codeRef()).is(TokenId::SymLeftCurly);
    SWC_RESULT(SemaHelpers::finalizeAggregateStruct(sema, children, autoName));

    const SemaNodeView literalView = sema.curViewNodeTypeConstant();
    return SemaHelpers::attachLiteralRuntimeStorageIfNeeded(sema, *this, literalView);
}

Result AstStructLiteral::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    return pushLiteralChildBindingType(sema, LiteralChildBindingKind::StructLike, sema.visit().currentChildren(), childRef);
}

Result AstArrayLiteral::semaPostNode(Sema& sema)
{
    SmallVector<AstNodeRef> elements;
    collectChildren(elements, sema.ast());
    if (elements.empty())
    {
        const auto bindingTypes = sema.frame().bindingTypes();
        for (size_t index = bindingTypes.size(); index != 0; --index)
        {
            const TypeRef bindingTypeRef = bindingTypes[index - 1];
            if (bindingTypeRef.isInvalid())
                continue;

            const TypeInfo& target = sema.typeMgr().get(bindingTypeRef).unwrapAliasTypeOrSelf(sema.ctx());
            if (!target.isSlice())
                continue;

            static constexpr std::array      emptySliceStorage{std::byte{}};
            const std::span<const std::byte> emptySlice{emptySliceStorage.data(), 0};
            ConstantValue                    value = ConstantValue::makeSliceCounted(sema.ctx(), target.payloadTypeRef(), emptySlice, 0, target.flags());
            value.setTypeRef(bindingTypeRef);
            sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(sema.ctx(), value));
            sema.setIsValue(*this);
            return Result::Continue;
        }

        return SemaError::raise(sema, DiagnosticId::sema_err_empty_array_literal, sema.curNodeRef());
    }

    bool allConstant = true;

    SmallVector<ConstantRef> values;
    SmallVector<TypeRef>     elemTypes;
    values.reserve(elements.size());
    elemTypes.reserve(elements.size());

    for (const auto& child : elements)
    {
        SemaNodeView view = sema.viewTypeConstant(child);
        if (!view.typeRef().isValid())
        {
            if (sema.node(child).is(AstNodeId::AutoMemberAccessExpr))
                return SemaError::raise(sema, DiagnosticId::sema_err_cannot_compute_auto_scope, child);
            return Result::Error;
        }

        // A bare type expression ('MyStruct') becomes a TypeValue constant, exactly
        // like in a scalar initialization, so it can later cast to a 'typeinfo' element.
        SWC_RESULT(SemaCheck::isValueOrType(sema, view));

        SWC_RESULT(SemaHelpers::materializeMovedValue(sema, view));
        if (SemaHelpers::ownsExpressionValue(sema, view.nodeRef()))
            SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef()).ownsValue = true;

        SWC_RESULT(SemaCheck::noCopyOfNonCopyable(sema, view.nodeRef(), view.typeRef(), view.typeRef(), AstModifierFlagsE::Zero, true));

        values.push_back(view.cstRef());
        elemTypes.push_back(view.typeRef());
        allConstant = allConstant && view.cstRef().isValid();
    }

    if (allConstant)
    {
        const auto val = ConstantValue::makeAggregateArray(sema.ctx(), values);
        sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(sema.ctx(), val));
    }
    else
    {
        SWC_RESULT(sizeUnsizedArrayElements(sema, elements.span(), elemTypes));
        sema.setType(sema.curNodeRef(), sema.typeMgr().addAggregateArrayType(elemTypes));
    }

    sema.setIsValue(*this);
    const SemaNodeView literalView = sema.curViewNodeTypeConstant();
    SWC_RESULT(SemaHelpers::attachLiteralRuntimeStorageIfNeeded(sema, *this, literalView));

    return Result::Continue;
}

Result AstArrayLiteral::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    const auto children = sema.visit().currentChildren();

    bool pushed = false;
    SWC_RESULT(pushLiteralChildBindingType(sema, LiteralChildBindingKind::ArrayLike, children, childRef, &pushed));
    if (!pushed)
        SWC_RESULT(pushArrayLiteralSiblingBindingType(sema, children, childRef));

    return Result::Continue;
}

SWC_END_NAMESPACE();

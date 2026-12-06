#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Format/FormatOptions.h"
#include "Format/Formatter.h"
#include "Main/TaskContext.h"
#include "Unittest/Format/FormatRewriteCheck.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();
SWC_TEST_BEGIN(FormatAttributes_OwnLine)
{
    static constexpr std::string_view SOURCE =
        "#[Swag.Inline] func foo() {}\n";

    static constexpr std::string_view EXPECTED =
        "#[Swag.Inline]\n"
        "func foo() {}\n";

    FormatOptions options;
    options.attributePlacement = FormatAttributePlacement::OwnLine;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

// An attribute on a parameter stays in front of its parameter, whatever the placement of the others.
SWC_TEST_BEGIN(FormatAttributes_ParameterStaysInline)
{
    static constexpr std::string_view SOURCE =
        "func foo(a: s32, #[Swag.Named] b: s32) {}\n";

    FormatOptions options;
    options.attributePlacement = FormatAttributePlacement::OwnLine;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatAttributes_Inline)
{
    static constexpr std::string_view SOURCE =
        "#[Swag.Inline]\n"
        "func foo() {}\n";

    static constexpr std::string_view EXPECTED =
        "#[Swag.Inline] func foo() {}\n";

    FormatOptions options;
    options.attributePlacement = FormatAttributePlacement::Inline;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatAttributes_BreakAfterAttribute)
{
    static constexpr std::string_view SOURCE =
        "#[Swag.Inline] func foo() {}\n";

    static constexpr std::string_view EXPECTED =
        "#[Swag.Inline]\n"
        "func foo() {}\n";

    FormatOptions options;
    options.breakAfterAttribute = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatAttributes_Grouped)
{
    static constexpr std::string_view SOURCE =
        "#[Swag.Inline]\n"
        "#[Swag.ConstExpr]\n"
        "func foo() {}\n";

    static constexpr std::string_view EXPECTED =
        "#[Swag.Inline, Swag.ConstExpr]\n"
        "func foo() {}\n";

    FormatOptions options;
    options.attributePlacement = FormatAttributePlacement::Grouped;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatAttributes_SortArguments)
{
    static constexpr std::string_view SOURCE =
        "#[Swag.Overload, Swag.ConstExpr]\n"
        "func foo() {}\n"
        "func foo(x: s32) {}\n";

    static constexpr std::string_view EXPECTED =
        "#[Swag.ConstExpr, Swag.Overload]\n"
        "func foo() {}\n"
        "func foo(x: s32) {}\n";

    FormatOptions options;
    options.sortAttributeArguments = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatAttributes_SortArgumentsWithDifferentPieceCounts)
{
    static constexpr std::string_view SOURCE =
        "#[Long.Namespace.Attribute, A]\n"
        "func foo() {}\n";

    static constexpr std::string_view EXPECTED =
        "#[A, Long.Namespace.Attribute]\n"
        "func foo() {}\n";

    FormatOptions options;
    options.sortAttributeArguments = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatAttributes_SpaceAfterAttributeComma)
{
    static constexpr std::string_view SOURCE =
        "#[Swag.ConstExpr,Swag.Inline]\n"
        "func foo() {}\n";

    static constexpr std::string_view EXPECTED =
        "#[Swag.ConstExpr, Swag.Inline]\n"
        "func foo() {}\n";

    FormatOptions options;
    options.spaceAfterAttributeComma = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

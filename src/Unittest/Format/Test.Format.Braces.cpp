#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Format/FormatOptions.h"
#include "Format/Formatter.h"
#include "Main/TaskContext.h"
#include "Unittest/Format/FormatRewriteCheck.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();
SWC_TEST_BEGIN(FormatBraces_AllmanMovesBraceToOwnLine)
{
    static constexpr std::string_view SOURCE =
        "func foo() {\n"
        "    return\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo()\n"
        "{\n"
        "    return\n"
        "}\n";

    FormatOptions options;
    options.braceStyle = FormatBraceStyle::Allman;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatStatements_OneStatementPerLine)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "    var first = 1;var second = 2\n"
        "    first += 1; second += 2\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo()\n"
        "{\n"
        "    var first = 1\n"
        "    var second = 2\n"
        "    first += 1\n"
        "    second += 2\n"
        "}\n";

    FormatOptions options;
    options.oneStatementPerLine       = true;
    options.removeRedundantSemicolons = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

// A named tagged union keeps each case's member on the line of its label.
SWC_TEST_BEGIN(FormatBraces_TaggedUnionCaseStaysOnOneLine)
{
    static constexpr std::string_view SOURCE =
        "union U(Kind)\n"
        "{\n"
        "    case .A: a: s32\n"
        "    case .B, .C: b: {w, h: f32}\n"
        "}\n";

    FormatOptions options;
    options.oneStructFieldPerLine = true;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatStatements_UsingFieldPrefixStaysTogether)
{
    static constexpr std::string_view SOURCE =
        "struct Derived\n"
        "{\n"
        "    using\n"
        "    base: Base\n"
        "    value: s32\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "struct Derived\n"
        "{\n"
        "    using base: Base\n"
        "    value:      s32\n"
        "}\n";

    FormatOptions options;
    options.oneStructFieldPerLine = true;
    options.alignStructFields     = FormatAlignMode::Consecutive;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatStatements_OneEnumValuePerLine)
{
    static constexpr std::string_view SOURCE =
        "enum AuditMode { First, Second\n"
        "    Third, Fourth }\n";

    static constexpr std::string_view EXPECTED =
        "enum AuditMode {\n"
        "    First\n"
        "    Second\n"
        "    Third\n"
        "    Fourth\n"
        "}\n";

    FormatOptions options;
    options.oneEnumValuePerLine         = true;
    options.allowShortEnumsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatStatements_EnumKeepsAuthoredGroups)
{
    static constexpr std::string_view SOURCE =
        "enum Filter\n"
        "{\n"
        "    Blur, Soften\n"
        "\n"
        "    Sobel, Laplacian\n"
        "\n"
        "    // Supplied by the caller.\n"
        "    Custom\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "enum Filter\n"
        "{\n"
        "    Blur\n"
        "    Soften\n"
        "\n"
        "    Sobel\n"
        "    Laplacian\n"
        "\n"
        "    // Supplied by the caller.\n"
        "    Custom\n"
        "}\n";

    FormatOptions options;
    options.oneEnumValuePerLine = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortBracedControlBodiesSplit)
{
    static constexpr std::string_view SOURCE =
        "func foo(flag: bool)\n"
        "{\n"
        "    if flag { return; }\n"
        "    while flag { return; }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(flag: bool)\n"
        "{\n"
        "    if flag {\n"
        "        return;\n"
        "    }\n"
        "    while flag {\n"
        "        return;\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.allowShortIfStatementsOnSingleLine = false;
    options.allowShortLoopsOnSingleLine        = false;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_DestructuringPatternsStayInlineAndIndentAsStatements)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "        let {a, b} = value\n"
        "        var {x: left, y: right} = value\n"
        "        const {x: first} = value\n"
        "        {a, b} = value\n"
        "        {x: a, y: b} = value\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo()\n"
        "{\n"
        "    let {a, b} = value\n"
        "    var {x: left, y: right} = value\n"
        "    const {x: first} = value\n"
        "    {a, b} = value\n"
        "    {x: a, y: b} = value\n"
        "}\n";

    FormatOptions options;
    options.indentStyle                  = FormatIndentStyle::Spaces;
    options.indentWidth                  = 4;
    options.allowShortBlocksOnSingleLine = FormatShortBlockStyle::Never;
    options.alignConsecutiveAssignments  = FormatAlignMode::None;
    options.alignConsecutiveDeclarations = FormatAlignMode::None;
    options.alignConsecutiveConstants    = FormatAlignMode::None;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_TuplesAndNestedRecordPatterns)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "        let (a, b) = value\n"
        "        var (x, {y: left}) = value\n"
        "        const (first,) = value\n"
        "        (a, b) = value\n"
        "        ({x: left}, (first, second)) = value\n"
        "        let single = (42,)\n"
        "        var pair: (s32, s32) = (1, 2)\n"
        "}\n";
    static constexpr std::string_view EXPECTED =
        "func foo()\n"
        "{\n"
        "    let (a, b) = value\n"
        "    var (x, {y: left}) = value\n"
        "    const (first,) = value\n"
        "    (a, b) = value\n"
        "    ({x: left}, (first, second)) = value\n"
        "    let single = (42,)\n"
        "    var pair: (s32, s32) = (1, 2)\n"
        "}\n";
    FormatOptions options;
    options.indentStyle                  = FormatIndentStyle::Spaces;
    options.indentWidth                  = 4;
    options.allowShortBlocksOnSingleLine = FormatShortBlockStyle::Never;
    options.alignConsecutiveAssignments  = FormatAlignMode::None;
    options.alignConsecutiveDeclarations = FormatAlignMode::None;
    options.alignConsecutiveConstants    = FormatAlignMode::None;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_AttachJoinsBrace)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "    return\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo() {\n"
        "    return\n"
        "}\n";

    FormatOptions options;
    options.braceStyle = FormatBraceStyle::Attach;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_AllmanOnControlBlocks)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: bool)\n"
        "{\n"
        "    if x {\n"
        "        return\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: bool)\n"
        "{\n"
        "    if x\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.braceStyle = FormatBraceStyle::Allman;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_BreakBeforeElse)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: bool)\n"
        "{\n"
        "    if x\n"
        "    {\n"
        "        return\n"
        "    } else\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: bool)\n"
        "{\n"
        "    if x\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "    else\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.breakBeforeElse = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_JoinElseToBrace)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: bool)\n"
        "{\n"
        "    if x\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "    else\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: bool)\n"
        "{\n"
        "    if x\n"
        "    {\n"
        "        return\n"
        "    } else\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.breakBeforeElse = false;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_CompactEmptyBraces)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo() {}\n";

    FormatOptions options;
    options.compactEmptyBraces = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortFunctionsNeverSplits)
{
    static constexpr std::string_view SOURCE =
        "func bar() {}\n"
        "func foo() { bar() }\n";

    static constexpr std::string_view EXPECTED =
        "func bar() {}\n"
        "func foo() {\n"
        "    bar()\n"
        "}\n";

    FormatOptions options;
    options.allowShortFunctionsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortFunctionsNeverKeepsEmpty)
{
    static constexpr std::string_view SOURCE =
        "func foo() {}\n";

    FormatOptions options;
    options.allowShortFunctionsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_SourceSelectsDefinitionLayout)
{
    static constexpr std::string_view SOURCE =
        "enum InlineEnum { A, Longer }\n"
        "enum BlockEnum { A,\n"
        "    Longer }\n"
        "struct InlineStruct { x: s32, longer: s32 }\n"
        "struct BlockStruct { x: s32,\n"
        "    longer: s32 }\n"
        "struct MultiNameStruct { const Before = 1\n"
        "    x, y: s32,\n"
        "    z: s32 }\n"
        "var inlineTuple: { x: s32, y: s32 }\n"
        "func inline() { first(); second() }\n"
        "func block()\n"
        "{ first() }\n";

    static constexpr std::string_view EXPECTED =
        "enum InlineEnum { A, Longer }\n"
        "enum BlockEnum\n"
        "{\n"
        "    A\n"
        "    Longer\n"
        "}\n"
        "struct InlineStruct { x: s32, longer: s32 }\n"
        "struct BlockStruct\n"
        "{\n"
        "    x: s32\n"
        "    longer: s32\n"
        "}\n"
        "struct MultiNameStruct\n"
        "{\n"
        "    const Before = 1\n"
        "    x, y: s32\n"
        "    z: s32\n"
        "}\n"
        "var inlineTuple: { x: s32, y: s32 }\n"
        "func inline() { first(); second() }\n"
        "func block()\n"
        "{\n"
        "    first()\n"
        "}\n";

    FormatOptions options;
    options.braceStyle                      = FormatBraceStyle::Allman;
    options.allowShortEnumsOnSingleLine     = FormatShortBlockStyle::Source;
    options.allowShortStructsOnSingleLine   = FormatShortBlockStyle::Source;
    options.allowShortFunctionsOnSingleLine = FormatShortBlockStyle::Source;
    options.oneEnumValuePerLine             = true;
    options.oneStructFieldPerLine           = true;
    options.oneStatementPerLine             = true;
    options.removeRedundantSemicolons       = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortBlocksInlineJoins)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: bool)\n"
        "{\n"
        "    if x\n"
        "    {\n"
        "        bar()\n"
        "    }\n"
        "}\n"
        "func bar() {}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: bool)\n"
        "{\n"
        "    if x { bar() }\n"
        "}\n"
        "func bar() {}\n";

    FormatOptions options;
    options.allowShortBlocksOnSingleLine = FormatShortBlockStyle::Inline;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortIfNeverSplits)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: bool)\n"
        "{\n"
        "    if x { bar() }\n"
        "}\n"
        "func bar() {}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: bool)\n"
        "{\n"
        "    if x {\n"
        "        bar()\n"
        "    }\n"
        "}\n"
        "func bar() {}\n";

    FormatOptions options;
    options.allowShortIfStatementsOnSingleLine = false;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortLoopsJoin)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "    for i in 3\n"
        "    {\n"
        "        bar()\n"
        "    }\n"
        "}\n"
        "func bar() {}\n";

    static constexpr std::string_view EXPECTED =
        "func foo()\n"
        "{\n"
        "    for i in 3 { bar() }\n"
        "}\n"
        "func bar() {}\n";

    FormatOptions options;
    options.allowShortLoopsOnSingleLine = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortEnumsSplit)
{
    static constexpr std::string_view SOURCE =
        "enum E { A }\n";

    static constexpr std::string_view EXPECTED =
        "enum E {\n"
        "    A\n"
        "}\n";

    FormatOptions options;
    options.allowShortEnumsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortCaseSplits)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1: bar()\n"
        "    default: bar()\n"
        "    }\n"
        "}\n"
        "func bar() {}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: s32)\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1:\n"
        "        bar()\n"
        "    default:\n"
        "        bar()\n"
        "    }\n"
        "}\n"
        "func bar() {}\n";

    FormatOptions options;
    options.caseBodyStyle = FormatCaseBodyStyle::NextLine;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortCaseJoins)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1:\n"
        "        bar()\n"
        "    }\n"
        "}\n"
        "func bar() {}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: s32)\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1: bar()\n"
        "    }\n"
        "}\n"
        "func bar() {}\n";

    FormatOptions options;
    options.caseBodyStyle = FormatCaseBodyStyle::SameLine;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_CaseUniformJoinsJumpTable)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1:\n"
        "        return 8\n"
        "    case 2:\n"
        "        return 16\n"
        "    default:\n"
        "        return 0\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1: return 8\n"
        "    case 2: return 16\n"
        "    default: return 0\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.caseBodyStyle = FormatCaseBodyStyle::Uniform;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_UniformKeepsCommentedCaseFamiliesCompact)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    // First family\n"
        "    case 1: return 8\n"
        "    case 2: return 16\n"
        "\n"
        "    // Second family\n"
        "    // The next label owns both header lines.\n"
        "    case 3: return 32\n"
        "    default: return 0\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.caseBodyStyle = FormatCaseBodyStyle::Uniform;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_UniformKeepsCaseFamilyParagraphs)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    // First family\n"
        "    case 1: return 8\n"
        "    case 2: return 16\n"
        "\n"
        "    // Second family\n"
        "    // The next label owns both header lines.\n"
        "    case 3: return 32\n"
        "    default: return 0\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.caseBodyStyle               = FormatCaseBodyStyle::Uniform;
    options.blankLineBetweenCases       = FormatCaseBlankStyle::MultiLine;
    options.blankLineBeforeCommentBlock = FormatBlankLineStyle::Always;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_UniformPreservesBodyCommentBoundary)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1: return 8\n"
        "        // Explain the preceding operation.\n"
        "    case 2: return 16\n"
        "    }\n"
        "    return 0\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1:\n"
        "        return 8\n"
        "        // Explain the preceding operation.\n"
        "    case 2:\n"
        "        return 16\n"
        "    }\n"
        "    return 0\n"
        "}\n";

    FormatOptions options;
    options.caseBodyStyle = FormatCaseBodyStyle::Uniform;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_UniformPreservesTrailingCommentBoundary)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1: return 8 // Keep this note.\n"
        "    case 2: return 16\n"
        "    }\n"
        "    return 0\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1:\n"
        "        return 8 // Keep this note.\n"
        "    case 2:\n"
        "        return 16\n"
        "    }\n"
        "    return 0\n"
        "}\n";

    FormatOptions options;
    options.caseBodyStyle = FormatCaseBodyStyle::Uniform;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_CaseUniformExpandsMixedSwitch)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1: return 8\n"
        "    case 2:\n"
        "        bar()\n"
        "        return 16\n"
        "    }\n"
        "    return 0\n"
        "}\n"
        "func bar() {}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: s32)->s32\n"
        "{\n"
        "    switch x\n"
        "    {\n"
        "    case 1:\n"
        "        return 8\n"
        "    case 2:\n"
        "        bar()\n"
        "        return 16\n"
        "    }\n"
        "    return 0\n"
        "}\n"
        "func bar() {}\n";

    FormatOptions options;
    options.caseBodyStyle = FormatCaseBodyStyle::Uniform;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_StaticIfChainAlignsAndBreaks)
{
    static constexpr std::string_view SOURCE =
        "#static if X\n"
        "{\n"
        "    const A = 1\n"
        "} else if Y\n"
        "{\n"
        "    const A = 2\n"
        "}\n"
        "    else\n"
        "{\n"
        "    const A = 3\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "#static if X\n"
        "{\n"
        "    const A = 1\n"
        "}\n"
        "else if Y\n"
        "{\n"
        "    const A = 2\n"
        "}\n"
        "else\n"
        "{\n"
        "    const A = 3\n"
        "}\n";

    FormatOptions options;
    options.braceStyle      = FormatBraceStyle::Allman;
    options.breakBeforeElse = true;
    options.indentStyle     = FormatIndentStyle::Spaces;
    options.indentWidth     = 4;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_StaticControl)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "    #static if X\n"
        "    {\n"
        "        return 1\n"
        "    } else if Y\n"
        "    {\n"
        "        return 2\n"
        "    } else\n"
        "    {\n"
        "        return 3\n"
        "    }\n"
        "    #static switch 2 {\n"
        "    case 1: return 1\n"
        "    case 2: return 2\n"
        "    default: return 3\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo()\n"
        "{\n"
        "    #static if X\n"
        "    {\n"
        "        return 1\n"
        "    }\n"
        "    else if Y\n"
        "    {\n"
        "        return 2\n"
        "    }\n"
        "    else\n"
        "    {\n"
        "        return 3\n"
        "    }\n"
        "    #static switch 2\n"
        "    {\n"
        "    case 1: return 1\n"
        "    case 2: return 2\n"
        "    default: return 3\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.braceStyle      = FormatBraceStyle::Allman;
    options.breakBeforeElse = true;
    options.caseBodyStyle   = FormatCaseBodyStyle::Uniform;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_StaticIfSingleLineChainStaysInline)
{
    static constexpr std::string_view SOURCE =
        "#static if X { const A = 1 } else if Y { const A = 2 } else { const A = 3 }\n";

    FormatOptions options;
    options.braceStyle      = FormatBraceStyle::Allman;
    options.breakBeforeElse = true;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_MultiLineBlockContentLeavesBraceLines)
{
    static constexpr std::string_view SOURCE =

        "func foo(x: bool)\n"
        "{\n"
        "    #static if SOME {\n"
        "        if x\n"
        "        {\n"
        "            return\n"
        "        }\n"
        "    }\n"
        "    if x { a()\n"
        "        b() }\n"
        "}\n"
        "func a() {}\n"
        "func b() {}\n";

    static constexpr std::string_view EXPECTED =

        "func foo(x: bool)\n"
        "{\n"
        "    #static if SOME\n"
        "    {\n"
        "        if x\n"
        "        {\n"
        "            return\n"
        "        }\n"
        "    }\n"
        "    if x\n"
        "    {\n"
        "        a()\n"
        "        b()\n"
        "    }\n"
        "}\n"
        "func a() {}\n"
        "func b() {}\n";

    FormatOptions options;
    options.braceStyle = FormatBraceStyle::Allman;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_AllmanOnStaticIfBlocks)
{
    static constexpr std::string_view SOURCE =
        "func foo(x: bool)\n"
        "{\n"
        "    #static if SOME {\n"
        "        return\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo(x: bool)\n"
        "{\n"
        "    #static if SOME\n"
        "    {\n"
        "        return\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.braceStyle = FormatBraceStyle::Allman;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortStructsKeepTupleTypes)
{
    static constexpr std::string_view SOURCE =
        "func foo()->{ x: f32, y: f32 }\n"
        "{\n"
        "    var result: #returntype\n"
        "    return result\n"
        "}\n"
        "var g: { a: s32, b: s32 }\n";

    FormatOptions options;
    options.allowShortStructsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortStructsStillSplitDeclarations)
{
    static constexpr std::string_view SOURCE =
        "struct Point { x: f32, y: f32 }\n";

    static constexpr std::string_view EXPECTED =
        "struct Point {\n"
        "    x: f32, y: f32\n"
        "}\n";

    FormatOptions options;
    options.allowShortStructsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortFunctionsKeepClosureArguments)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "    bar(func(x: s32) { baz(x) })\n"
        "    bar(func|v = 1|(x: s32) { baz(v) })\n"
        "}\n"
        "func bar(cb: func(s32)) {}\n"
        "func baz(x: s32) {}\n";

    FormatOptions options;
    options.allowShortFunctionsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortBlocksKeepInitializerLiterals)
{
    static constexpr std::string_view SOURCE =
        "struct Box!{T}\n"
        "{\n"
        "    values: [2] T\n"
        "}\n"
        "func foo()\n"
        "{\n"
        "    var a = Box!{s32}{values: [21, 34]}\n"
        "    var b = struct { field: u16 }{field: 12_u16}\n"
        "}\n";

    FormatOptions options;
    options.allowShortBlocksOnSingleLine  = FormatShortBlockStyle::Never;
    options.allowShortStructsOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortFunctionsInlineKeepsClosureBodies)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "    bar(func(x: s32)\n"
        "    {\n"
        "        baz(x)\n"
        "    })\n"
        "}\n"
        "func bar(cb: func(s32)) {}\n"
        "func baz(x: s32) {}\n";

    FormatOptions options;
    options.allowShortFunctionsOnSingleLine = FormatShortBlockStyle::Inline;
    return FormatRewriteCheck::check(ctx, SOURCE, SOURCE, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatStatements_RemoveRedundantSemicolons)
{
    static constexpr std::string_view SOURCE =
        "interface IFoo\n"
        "{\n"
        "    mtd one();\n"
        "    mtd two()->bool fail;\n"
        "}\n"
        "func foo()\n"
        "{\n"
        "    a = 1;\n"
        "    b = 2; c = 3;\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "interface IFoo\n"
        "{\n"
        "    mtd one()\n"
        "    mtd two()->bool fail\n"
        "}\n"
        "func foo()\n"
        "{\n"
        "    a = 1\n"
        "    b = 2; c = 3\n"
        "}\n";

    FormatOptions options;
    options.removeRedundantSemicolons = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatStatements_RemoveConditionParentheses)
{
    static constexpr std::string_view SOURCE =

        "func foo(x: bool)\n"
        "{\n"
        "    if (x) {\n"
        "        return\n"
        "    }\n"
        "    if (x) and x {\n"
        "        return\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =

        "func foo(x: bool)\n"
        "{\n"
        "    if x {\n"
        "        return\n"
        "    }\n"
        "    if (x) and x {\n"
        "        return\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.removeConditionParentheses = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_BreakBeforeWhere)
{
    static constexpr std::string_view SOURCE =
        "func foo!{T}(x: T) where T == s32\n"
        "{\n"
        "    return\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func foo!{T}(x: T)\n"
        "    where T == s32\n"
        "{\n"
        "    return\n"
        "}\n";

    FormatOptions options;
    options.breakBeforeWhere = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_ShortClosuresNeverSplits)
{
    static constexpr std::string_view SOURCE =
        "func foo()\n"
        "{\n"
        "    bar(func() { baz() })\n"
        "}\n"
        "func bar(cb: func()) {}\n"
        "func baz() {}\n";

    static constexpr std::string_view EXPECTED =
        "func foo()\n"
        "{\n"
        "    bar(func() {\n"
        "        baz()\n"
        "    })\n"
        "}\n"
        "func bar(cb: func()) {}\n"
        "func baz() {}\n";

    FormatOptions options;
    options.allowShortClosuresOnSingleLine = FormatShortBlockStyle::Never;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_UniformKeepsArmsWhoseCallIsWrapped)
{
    // Whether the call inside an arm is wrapped is the wrapping pass's decision,
    // taken after this one: an arm holding a single statement counts as short
    // whatever line the source broke it on. The blank between the arms then has
    // to be decided on the layout wrapping actually produced.
    static constexpr std::string_view SOURCE =
        "func bar(v: s32)\n"
        "{\n"
        "    switch v\n"
        "    {\n"
        "    case 1: doIt(a,\n"
        "b)\n"
        "    case 2: doOther(x)\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func bar(v: s32)\n"
        "{\n"
        "    switch v\n"
        "    {\n"
        "    case 1: doIt(a,\n"
        "                 b)\n"
        "\n"
        "    case 2: doOther(x)\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.indentStyle           = FormatIndentStyle::Spaces;
    options.indentWidth           = 4;
    options.indentCaseLabels      = false;
    options.caseBodyStyle         = FormatCaseBodyStyle::Uniform;
    options.blankLineBetweenCases = FormatCaseBlankStyle::MultiLine;
    options.binPackArguments      = FormatBinPackStyle::OnePerLine;
    options.argumentListLayout    = FormatListLayout::HangingAlign;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_UniformExpandsWhenAnArmCarriesABlock)
{
    // A `{ ... }` body is not a short arm, and no later pass can make it one.
    static constexpr std::string_view SOURCE =
        "func baz(v: s32)\n"
        "{\n"
        "    switch v\n"
        "    {\n"
        "    case 1: if v > 0\n"
        "        {\n"
        "            doIt(a)\n"
        "        }\n"
        "    case 2: doOther(x)\n"
        "    }\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func baz(v: s32)\n"
        "{\n"
        "    switch v\n"
        "    {\n"
        "    case 1:\n"
        "        if v > 0\n"
        "        {\n"
        "            doIt(a)\n"
        "        }\n"
        "\n"
        "    case 2:\n"
        "        doOther(x)\n"
        "    }\n"
        "}\n";

    FormatOptions options;
    options.indentStyle           = FormatIndentStyle::Spaces;
    options.indentWidth           = 4;
    options.indentCaseLabels      = false;
    options.indentCaseBlocks      = true;
    options.caseBodyStyle         = FormatCaseBodyStyle::Uniform;
    options.blankLineBetweenCases = FormatCaseBlankStyle::MultiLine;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_SemicolonPushedToEndOfLineByWrappingIsRemoved)
{
    static constexpr std::string_view SOURCE =
        "func qux()\n"
        "{\n"
        "    call(one,\n"
        "two);\n"
        "}\n";

    static constexpr std::string_view EXPECTED =
        "func qux()\n"
        "{\n"
        "    call(one,\n"
        "         two)\n"
        "}\n";

    FormatOptions options;
    options.indentStyle               = FormatIndentStyle::Spaces;
    options.indentWidth               = 4;
    options.removeRedundantSemicolons = true;
    options.binPackArguments          = FormatBinPackStyle::OnePerLine;
    options.argumentListLayout        = FormatListLayout::HangingAlign;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_TEST_BEGIN(FormatBraces_AnonymousStructTypeKeepsItsShape)
{
    // The braces of a type are not a definition body: expanding them into a
    // block and dropping the separator commas rewrites the type.
    static constexpr std::string_view SOURCE =
        "var id: HashTable!{string, Array!{{ count: u32,\n"
        "name: string }}}\n";

    static constexpr std::string_view EXPECTED =
        "var id: HashTable!{string, Array!{{ count: u32,\n"
        "    name: string }}}\n";

    FormatOptions options;
    options.indentStyle                   = FormatIndentStyle::Spaces;
    options.indentWidth                   = 4;
    options.braceStyle                    = FormatBraceStyle::Allman;
    options.oneStructFieldPerLine         = true;
    options.allowShortStructsOnSingleLine = FormatShortBlockStyle::Source;
    options.alignAfterOpenBracket         = true;
    return FormatRewriteCheck::check(ctx, SOURCE, EXPECTED, options);
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif

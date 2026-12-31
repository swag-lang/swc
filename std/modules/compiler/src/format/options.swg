#global public
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Answers one yes or no question of the style, or leaves the source as it is.
enum Toggle: u8
{
    Preserve     // Keep what the source has
    No           // Never
    Yes          // Always
}

// Selects the characters that indent a line.
enum IndentStyle: u8
{
    Preserve
    Spaces
    Tabs
}

// Selects the characters that end a line.
enum EndOfLineStyle: u8
{
    Preserve
    Lf
    Crlf
}

// Places the brace that opens a body.
enum BraceStyle: u8
{
    Preserve
    Attach         // At the end of the previous line
    Allman         // On its own line
    Stroustrup     // At the end of the previous line, while `else` and `catch` start one
}

// Selects the neighbours that share a column.
enum AlignMode: u8
{
    Preserve
    None             // Remove the padding
    Consecutive      // Lines that follow each other
    AcrossBlanks     // Same, one blank line accepted between two of them
    All              // Every line of the enclosing block
}

// Selects the bodies that stay on one line.
enum ShortBlockStyle: u8
{
    Preserve
    Source     // The bodies written on one line
    Never
    Empty      // `{}` only
    Inline     // Bodies of one statement
    Always
}

// Places an attribute list relative to its declaration.
enum AttributePlacement: u8
{
    Preserve
    OwnLine     // The list on its own line, above the declaration
    Inline      // On the line of the declaration
}

// Places the line break of an operator.
enum OperatorWrapStyle: u8
{
    Preserve
    Before     // The operator starts the next line
    After      // The operator ends the line
    None       // No break at an operator
}

// Selects the opening parentheses that follow a space.
enum SpaceBeforeParens: u8
{
    Preserve
    Never
    Always
    ControlStatements     // After `if`, `while`, `for` and their family
    Functions             // After the name of a function
    NonEmpty              // Before a list that holds something
}

// Selects the case of the letters of a number.
enum LiteralCase: u8
{
    Preserve
    Upper
    Lower
}

// States how much a comment may be rewritten.
enum CommentReflow: u8
{
    Preserve
    Normalize     // The space after `//`
    Reflow        // The line breaks too, to fit the column limit
}

// Orders the `using` statements of a run.
enum SortOrder: u8
{
    Preserve
    Ascending
    AscendingCi     // Ignores the case
}

// Distributes the items of a list over several lines.
enum BinPackStyle: u8
{
    Preserve
    Pack     // As many as fit on each line
    OnePerLine
}

// Shapes a list that spans several lines.
enum ListLayout: u8
{
    Preserve
    HangingIndent     // First item after the bracket, the others indented by a fixed amount
    HangingAlign      // First item after the bracket, the others under it
    Vertical          // Items below the bracket, which closes after the last one
    Block             // Items below the bracket, which closes on its own line
}

// Shapes a logical expression that spans several lines.
enum LogicalLayout: u8
{
    Preserve
    HangingIndent     // Continuations indented by a fixed amount
    HangingAlign      // Continuations under the first operand
}

// Selects where a logical expression breaks.
enum LogicalBreakStyle: u8
{
    Preserve
    Before     // Before `and` or `or`
    After      // After `and` or `or`
}

// Distributes the operands of a logical expression over several lines.
enum LogicalPacking: u8
{
    Preserve
    Pack             // As many as fit on each line
    ByPrecedence     // Breaks at each `or`
    OnePerLine
}

// Places the body of a `case`.
enum CaseBodyStyle: u8
{
    Preserve
    NextLine     // Below its label
    SameLine     // After its label when it is a single statement
    Uniform      // After its label when every body of the switch can be
}

// States when the values of a `case` span several lines.
enum CaseValuesWrap: u8
{
    Preserve
    ColumnLimit     // When they do not fit their column limit
    Always
}

// Distributes the values of a `case` over several lines.
enum CaseValuesPacking: u8
{
    Preserve
    Pack         // As many as fit on each line
    Balanced     // The fewest lines, then the most even widths
    OnePerLine
}

// Selects the sections of a `switch` that a blank line separates.
enum CaseBlankStyle: u8
{
    Preserve
    Never
    Always
    MultiLine     // The ones that span several lines
}

// States whether a blank line stands at one place.
enum BlankLineStyle: u8
{
    Preserve
    Never
    Always
}

// Names the styles that hold a value for every option.
enum Style: u8
{
    Preserve     // Rewrites nothing
    Swag         // The canonical style, which is the default
}

// Reports a line of a configuration that cannot be read.
struct ConfigError
{
    public
    {
        using base: Swag.BaseError     // Holds the message
        line:       u32     // Line number, from one
    }
}

// Selects what the formatter rewrites.
//
// The default values are the canonical Swag style. [[Compiler.Formatting.Options.of]] gives the
// style that rewrites nothing, and [[Compiler.Formatting.Options.load]] reads a configuration.
struct Options
{
    public
    {
        preserveBom:                          Toggle         = .Yes        // Preserve UTF-8 BOM markers already present in the file
        preserveTrailingWhitespace:           Toggle         = .No         // Keep trailing whitespace on existing lines unchanged
        insertFinalNewline:                   Toggle         = .Yes        // Ensure the file ends with a single newline
        trimTrailingNewlines:                 Toggle         = .Yes        // Collapse multiple trailing newlines to one
        trimLeadingBlankLines:                Toggle         = .Yes        // Remove blank lines at the very start of the file
        maxConsecutiveEmptyLines:             u32            = 1           // Max blank lines in a row (0 = no limit)
        blankLineAfterOpeningBrace:           BlankLineStyle = .Never      // Blank line immediately after a multi-line `{`
        blankLineBeforeClosingBrace:          BlankLineStyle = .Never      // Blank line immediately before a multi-line `}`
        blankLineBeforeFunctionDefinition:    BlankLineStyle = .Always     // Blank line before a multi-line function definition
        blankLineBeforeTypeDefinition:        BlankLineStyle = .Always     // Blank line before a multi-line type / impl / namespace definition
        blankLineBeforeCommentBlock:          BlankLineStyle = .Always     // Blank line before a whole-line comment block that follows code
        blankLineAfterStandaloneClosingBrace: BlankLineStyle = .Always     // Blank line after a standalone `}` followed by code
        blankLineBeforeAccessBlock:           BlankLineStyle = .Always     // Blank line before a braced access group
        blankLineAfterAccessBlock:            BlankLineStyle = .Always     // Blank line after a braced access group

        endOfLineStyle: EndOfLineStyle     // Line-ending style written back to the file

        indentStyle:             IndentStyle = .Spaces     // Use spaces, tabs, or keep the existing style
        indentWidth:             u32         = 4           // Width of one indent level when using spaces
        tabWidth:                u32         = 4           // Visual width assumed for a tab character
        continuationIndentWidth: u32         = 4           // Extra indent for wrapped statements
        indentNamespaceBody:     Toggle      = .Yes        // Indent content inside `namespace { ... }`
        indentImplBody:          Toggle      = .Yes        // Indent content inside `impl ... { ... }`
        indentStructBody:        Toggle      = .Yes        // Indent content inside `struct { ... }`
        indentEnumBody:          Toggle      = .Yes        // Indent content inside `enum { ... }`
        indentCaseLabels:        Toggle      = .No         // Indent `case X:` one extra level under `switch`
        indentCaseBlocks:        Toggle      = .Yes        // Indent the block inside a case
        indentAttributes:        Toggle      = .Yes        // Attributes follow the declaration's indent
        indentInsideParens:      Toggle      = .No         // Indent wrapped args relative to the open paren

        columnLimit:                   u32     // Soft column limit (0 disables wrapping)
        bitwiseChainColumnLimit:       u32               = 100               // Split long bitwise chains into operands (0 disables)
        logicalChainColumnLimit:       u32               = 100               // Split long homogeneous logical chains (0 disables)
        breakBeforeBinaryOperators:    OperatorWrapStyle = .After            // Where to wrap around binary operators
        breakBeforeTernaryOperators:   Toggle            = .No               // Break before `?` and `:` in `cond ? a : b`
        breakAfterReturnType:          Toggle            = .No               // Newline before `->` in `func foo(...)->T`
        breakBeforeElse:               Toggle            = .Yes              // Place `else` on its own line
        breakBeforeWhere:              Toggle            = .Yes              // Place `where` clauses on their own line
        binPackArguments:              BinPackStyle      = .OnePerLine       // Call argument layout when wrapping
        binPackParameters:             BinPackStyle      = .OnePerLine       // Declaration parameter layout when wrapping
        forceSingleLineArgumentLists:  Toggle            = .No               // Place editable call argument lists on one line, regardless of the column limit
        forceSingleLineParameterLists: Toggle            = .No               // Place editable declaration parameter lists on one line, regardless of the column limit
        sourceSelectsArgumentLayout:   Toggle            = .Yes              // Let the first two call arguments select single-line or multiline layout
        singleLineArgumentColumnLimit: u32               = 100               // Break an authored single-line call when its full line exceeds this width
        sourceSelectsParameterLayout:  Toggle            = .Yes              // Let the first two declaration parameters select single-line or multiline layout
        argumentListLayout:            ListLayout        = .HangingAlign     // Layout of multiline call argument lists
        parameterListLayout:           ListLayout        = .HangingAlign     // Layout of multiline declaration parameter lists
        binPackLiteralItems:           BinPackStyle     // Literal item layout when wrapping
        forceSingleLineLiteralLists:   Toggle            = .No               // Place editable literal item lists on one line, regardless of the column limit
        sourceSelectsLiteralLayout:    Toggle            = .Yes              // Let the literal's source shape select single-line or multiline layout
        literalListLayout:             ListLayout        = .HangingAlign     // Layout of multiline array / struct literal item lists
        hugTrailingBlockArgument:      Toggle            = .Yes              // Keep the arguments before a trailing multiline block argument on the call line
        hugTrailingBlockItem:          Toggle            = .Yes              // Keep the items before a trailing multiline block item on the literal's opening line

        forceSingleLineLogicalExpressions:    Toggle            = .No               // Place editable logical expressions on one line, regardless of the column limit
        sourceSelectsLogicalExpressionLayout: Toggle            = .Yes              // Let the first two logical operands select single-line or multiline layout
        logicalExpressionLayout:              LogicalLayout     = .HangingAlign     // Alignment of multiline logical expressions
        logicalOperatorBreakPosition:         LogicalBreakStyle = .After            // Side of `and` / `or` that owns the line break
        logicalOperandPacking:                LogicalPacking    = .OnePerLine       // Packing of operands in multiline logical expressions

        braceStyle:                         BraceStyle      = .Allman     // Opening brace placement policy
        compactEmptyBraces:                 Toggle          = .Yes        // Keep `{}` inline on the opening line
        allowShortFunctionsOnSingleLine:    ShortBlockStyle = .Source     // When to keep function bodies on one line
        allowShortBlocksOnSingleLine:       ShortBlockStyle = .Source     // When to keep generic `{ ... }` blocks on one line
        allowShortEnumsOnSingleLine:        ShortBlockStyle = .Source     // When to keep `enum` bodies on one line
        allowShortStructsOnSingleLine:      ShortBlockStyle = .Source     // When to keep `struct` bodies on one line
        allowShortClosuresOnSingleLine:     ShortBlockStyle = .Source     // When to keep closure bodies embedded in expressions on one line
        allowShortIfStatementsOnSingleLine: Toggle          = .No         // Allow short braced if bodies on one line
        allowShortLoopsOnSingleLine:        Toggle          = .No         // Allow short `while`/`for` bodies on one line

        caseValuesWrap:        CaseValuesWrap    = .ColumnLimit     // When the values of a `case` list wrap
        caseValuesColumnLimit: u32               = 100              // Width of `case` value lists, including indentation (0 disables the limit)
        binPackCaseValues:     CaseValuesPacking = .Balanced        // How values share lines once a `case` list wraps
        caseBodyStyle:         CaseBodyStyle     = .Uniform         // How `case` bodies are laid out
        blankLineBetweenCases: CaseBlankStyle    = .MultiLine       // Blank lines between `case` arms
        alignCaseBodies:       AlignMode         = .Consecutive     // Align the bodies of consecutive one-line `case` arms

        uniformGuardBodies:    AlignMode = .Consecutive      // Align consecutive `if` blocks without `else`
        uniformClosureBodies:  AlignMode = .AcrossBlanks     // Give sibling closures one body layout: all on one line, or all expanded
        uniformFunctionBodies: AlignMode = .None             // Put sibling single-statement functions on one line when some already are

        removeTrailingCommas:       Toggle = .Yes     // Drop a `,` sitting directly before its closing bracket
        removeConditionParentheses: Toggle = .Yes     // Drop `( ... )` wrapping a whole control condition
        oneEnumValuePerLine:        Toggle = .Yes     // Put every value of a multi-value enum on its own line
        oneStructFieldPerLine:      Toggle = .Yes     // Put every field declaration of a multi-field struct on its own line
        inlineAccessModifiers:      Toggle = .Yes     // Join an unbraced access modifier to the declaration it governs

        alignConsecutiveAssignments:  AlignMode = .Consecutive      // Align `=` in adjacent assignments
        alignConsecutiveDeclarations: AlignMode = .Consecutive      // Align names/types of adjacent `let`/`var` declarations
        alignConsecutiveConstants:    AlignMode = .Consecutive      // Align values of adjacent `const` declarations
        alignConsecutiveAliases:      AlignMode = .AcrossBlanks     // Align `=` in adjacent `alias` declarations
        alignStructFields:            AlignMode = .Consecutive      // Align `:` and types of adjacent struct fields
        alignEnumValues:              AlignMode = .Consecutive      // Align `=` on enum value definitions

        alignDeclarationInitializers: Toggle    = .Yes             // Also align the `=` column of `let`/`var` declarations (needs alignConsecutiveDeclarations)
        alignStructFieldInitializers: Toggle    = .Yes             // Also align the `=` column of struct fields (needs alignStructFields)
        alignConstantTypes:           Toggle    = .Yes             // Also align the type column of `const` declarations (needs alignConsecutiveConstants)
        alignAttributes:              AlignMode = .Consecutive     // Align adjacent `#[...]` attributes
        alignFatArrows:               AlignMode = .Consecutive     // Align `=>` of adjacent short function bodies
        alignTrailingComments:        Toggle    = .Yes             // Align `//` trailing comments into a shared column
        trailingCommentMinSpaces:     u32       = 5                // Minimum spaces before a trailing `//`
        trailingCommentMaxColumn:     u32     // 0 = no limit on trailing comment column
        alignOutlierGap:              u32       = 8                // Column distance past which a line is an outlier its alignment group leaves alone; 0 = never
        alignOperands:                Toggle    = .Yes             // Align operands of wrapped binary expressions
        alignAfterOpenBracket:        Toggle    = .Yes             // Align wrapped lines with the item the opening `(` / `[` / `{` carries on its own line
        alignArrayColumns:            Toggle    = .Yes             // Align the columns of multi-line array-of-struct literals

        normalizeHorizontalWhitespace:    Toggle = .Yes     // Collapse non-semantic same-line whitespace and enforce exact configured spacing
        spaceBeforeColonInDeclarations:   Toggle = .No      // `a : u8`
        spaceAfterColonInDeclarations:    Toggle = .Yes     // `a: u8`
        spaceBeforeColonInNamedArguments: Toggle = .No      // `field : value`
        spaceAfterColonInNamedArguments:  Toggle = .Yes     // `field: value`
        spaceBeforeColonInBaseClause:     Toggle = .No      // `enum E: u32`
        spaceAroundAssignmentOperator:    Toggle = .Yes     // `a = 1`
        spaceAroundBinaryOperators:       Toggle = .Yes     // `a + b`
        spaceAroundArrow:                 Toggle = .No      // `func()->int` vs `func() -> int`
        spaceAroundFatArrow:              Toggle = .Yes     // `func() => x` vs `func()=>x`
        spaceAroundRangeOperator:         Toggle = .No      // No effect: ranges have words, which keep their spaces
        spaceAfterComma:                  Toggle = .Yes     // `a, b`
        spaceBeforeComma:                 Toggle = .No      // `a ,b`
        spaceAfterKeyword:                Toggle = .Yes     // `if (x)` vs `if(x)`
        spaceAfterUnaryOperator:          Toggle = .No      // `- x` vs `-x`
        spaceInsideParentheses:           Toggle = .No      // `( a, b )`
        spaceInsideBrackets:              Toggle = .No      // `[ 0 ]`
        spaceInsideBraces:                Toggle = .No      // `{ 1, 2 }`
        spaceInEmptyParentheses:          Toggle = .No      // `( )`
        spaceInEmptyBraces:               Toggle = .No      // `{ }`
        spaceBeforeAttributeBracket:      Toggle = .Yes     // `foo #[attr]`
        spaceBeforeParentheses:           SpaceBeforeParens = .ControlStatements     // When to insert a space between an identifier and `(`

        attributePlacement:       AttributePlacement = .OwnLine     // How to place `#[Attr]` relative to its declaration
        breakAfterAttribute:      Toggle = .Yes     // Force a line break between attribute and declaration
        spaceAfterAttributeComma: Toggle = .Yes     // Insert a space after `,` inside `#[A, B, C]`
        sortAttributeArguments:   Toggle = .No      // Sort attribute argument lists alphabetically

        commentReflow:               CommentReflow = .Normalize     // How aggressively to rewrite comments for the column limit
        normalizeSectionSeparators:  Toggle        = .No            // Rewrite `// ####...` banners to a common width
        sectionSeparatorWidth:       u32           = 78             // Target column count for `// ### ... ###` banners
        spaceAfterLineCommentPrefix: Toggle        = .Yes           // `// text` vs `//text`

        sortUsingStatements:       SortOrder      = .Ascending     // Sort order for top-of-file `using` statements
        mergeUsingStatements:      Toggle         = .No            // Collapse adjacent `using` onto one line
        blankLineAfterUsingBlock:  BlankLineStyle = .Always        // Blank line after the initial `using` block
        blankLineAfterGlobalBlock: BlankLineStyle = .Always        // Blank line after the leading `#global` directives

        hexLiteralCase:                 LiteralCase = .Upper     // Case of hex digits (`0xABCD` vs `0xabcd`)
        normalizeDigitSeparators:       Toggle      = .No        // Rewrite literals to use canonical `_` digit separators
        hexDigitSeparatorGroupSize:     u32         = 4          // Group size for `0x` / `0b` literals when normalizing separators
        decimalDigitSeparatorGroupSize: u32         = 3          // Group size for decimal and float literals when normalizing separators

        formatOffComment: string = "swc-format off"     // Comment marker that disables formatting until the matching on-comment
        formatOnComment:  string = "swc-format on"      // Comment marker that re-enables formatting after a format-off marker
    }
}

// Visits the fields as typed references in their declaration order.
#[Swag.Mixin]
private func visitOptions!{P}(options: P, visit: #code(field, name))
{
    #inject(visit, field = ref options.preserveBom, name = #nameof(options.preserveBom))
    #inject(visit, field = ref options.preserveTrailingWhitespace, name = #nameof(options.preserveTrailingWhitespace))
    #inject(visit, field = ref options.insertFinalNewline, name = #nameof(options.insertFinalNewline))
    #inject(visit, field = ref options.trimTrailingNewlines, name = #nameof(options.trimTrailingNewlines))
    #inject(visit, field = ref options.trimLeadingBlankLines, name = #nameof(options.trimLeadingBlankLines))
    #inject(visit, field = ref options.maxConsecutiveEmptyLines, name = #nameof(options.maxConsecutiveEmptyLines))
    #inject(visit, field = ref options.blankLineAfterOpeningBrace, name = #nameof(options.blankLineAfterOpeningBrace))
    #inject(visit, field = ref options.blankLineBeforeClosingBrace, name = #nameof(options.blankLineBeforeClosingBrace))
    #inject(visit, field = ref options.blankLineBeforeFunctionDefinition, name = #nameof(options.blankLineBeforeFunctionDefinition))
    #inject(visit, field = ref options.blankLineBeforeTypeDefinition, name = #nameof(options.blankLineBeforeTypeDefinition))
    #inject(visit, field = ref options.blankLineBeforeCommentBlock, name = #nameof(options.blankLineBeforeCommentBlock))
    #inject(visit, field = ref options.blankLineAfterStandaloneClosingBrace, name = #nameof(options.blankLineAfterStandaloneClosingBrace))
    #inject(visit, field = ref options.blankLineBeforeAccessBlock, name = #nameof(options.blankLineBeforeAccessBlock))
    #inject(visit, field = ref options.blankLineAfterAccessBlock, name = #nameof(options.blankLineAfterAccessBlock))
    #inject(visit, field = ref options.endOfLineStyle, name = #nameof(options.endOfLineStyle))
    #inject(visit, field = ref options.indentStyle, name = #nameof(options.indentStyle))
    #inject(visit, field = ref options.indentWidth, name = #nameof(options.indentWidth))
    #inject(visit, field = ref options.tabWidth, name = #nameof(options.tabWidth))
    #inject(visit, field = ref options.continuationIndentWidth, name = #nameof(options.continuationIndentWidth))
    #inject(visit, field = ref options.indentNamespaceBody, name = #nameof(options.indentNamespaceBody))
    #inject(visit, field = ref options.indentImplBody, name = #nameof(options.indentImplBody))
    #inject(visit, field = ref options.indentStructBody, name = #nameof(options.indentStructBody))
    #inject(visit, field = ref options.indentEnumBody, name = #nameof(options.indentEnumBody))
    #inject(visit, field = ref options.indentCaseLabels, name = #nameof(options.indentCaseLabels))
    #inject(visit, field = ref options.indentCaseBlocks, name = #nameof(options.indentCaseBlocks))
    #inject(visit, field = ref options.indentAttributes, name = #nameof(options.indentAttributes))
    #inject(visit, field = ref options.indentInsideParens, name = #nameof(options.indentInsideParens))
    #inject(visit, field = ref options.columnLimit, name = #nameof(options.columnLimit))
    #inject(visit, field = ref options.bitwiseChainColumnLimit, name = #nameof(options.bitwiseChainColumnLimit))
    #inject(visit, field = ref options.logicalChainColumnLimit, name = #nameof(options.logicalChainColumnLimit))
    #inject(visit, field = ref options.breakBeforeBinaryOperators, name = #nameof(options.breakBeforeBinaryOperators))
    #inject(visit, field = ref options.breakBeforeTernaryOperators, name = #nameof(options.breakBeforeTernaryOperators))
    #inject(visit, field = ref options.breakAfterReturnType, name = #nameof(options.breakAfterReturnType))
    #inject(visit, field = ref options.breakBeforeElse, name = #nameof(options.breakBeforeElse))
    #inject(visit, field = ref options.breakBeforeWhere, name = #nameof(options.breakBeforeWhere))
    #inject(visit, field = ref options.binPackArguments, name = #nameof(options.binPackArguments))
    #inject(visit, field = ref options.binPackParameters, name = #nameof(options.binPackParameters))
    #inject(visit, field = ref options.forceSingleLineArgumentLists, name = #nameof(options.forceSingleLineArgumentLists))
    #inject(visit, field = ref options.forceSingleLineParameterLists, name = #nameof(options.forceSingleLineParameterLists))
    #inject(visit, field = ref options.sourceSelectsArgumentLayout, name = #nameof(options.sourceSelectsArgumentLayout))
    #inject(visit, field = ref options.singleLineArgumentColumnLimit, name = #nameof(options.singleLineArgumentColumnLimit))
    #inject(visit, field = ref options.sourceSelectsParameterLayout, name = #nameof(options.sourceSelectsParameterLayout))
    #inject(visit, field = ref options.argumentListLayout, name = #nameof(options.argumentListLayout))
    #inject(visit, field = ref options.parameterListLayout, name = #nameof(options.parameterListLayout))
    #inject(visit, field = ref options.binPackLiteralItems, name = #nameof(options.binPackLiteralItems))
    #inject(visit, field = ref options.forceSingleLineLiteralLists, name = #nameof(options.forceSingleLineLiteralLists))
    #inject(visit, field = ref options.sourceSelectsLiteralLayout, name = #nameof(options.sourceSelectsLiteralLayout))
    #inject(visit, field = ref options.literalListLayout, name = #nameof(options.literalListLayout))
    #inject(visit, field = ref options.hugTrailingBlockArgument, name = #nameof(options.hugTrailingBlockArgument))
    #inject(visit, field = ref options.hugTrailingBlockItem, name = #nameof(options.hugTrailingBlockItem))
    #inject(visit, field = ref options.forceSingleLineLogicalExpressions, name = #nameof(options.forceSingleLineLogicalExpressions))
    #inject(visit, field = ref options.sourceSelectsLogicalExpressionLayout, name = #nameof(options.sourceSelectsLogicalExpressionLayout))
    #inject(visit, field = ref options.logicalExpressionLayout, name = #nameof(options.logicalExpressionLayout))
    #inject(visit, field = ref options.logicalOperatorBreakPosition, name = #nameof(options.logicalOperatorBreakPosition))
    #inject(visit, field = ref options.logicalOperandPacking, name = #nameof(options.logicalOperandPacking))
    #inject(visit, field = ref options.braceStyle, name = #nameof(options.braceStyle))
    #inject(visit, field = ref options.compactEmptyBraces, name = #nameof(options.compactEmptyBraces))
    #inject(visit, field = ref options.allowShortFunctionsOnSingleLine, name = #nameof(options.allowShortFunctionsOnSingleLine))
    #inject(visit, field = ref options.allowShortBlocksOnSingleLine, name = #nameof(options.allowShortBlocksOnSingleLine))
    #inject(visit, field = ref options.allowShortEnumsOnSingleLine, name = #nameof(options.allowShortEnumsOnSingleLine))
    #inject(visit, field = ref options.allowShortStructsOnSingleLine, name = #nameof(options.allowShortStructsOnSingleLine))
    #inject(visit, field = ref options.allowShortClosuresOnSingleLine, name = #nameof(options.allowShortClosuresOnSingleLine))
    #inject(visit, field = ref options.allowShortIfStatementsOnSingleLine, name = #nameof(options.allowShortIfStatementsOnSingleLine))
    #inject(visit, field = ref options.allowShortLoopsOnSingleLine, name = #nameof(options.allowShortLoopsOnSingleLine))
    #inject(visit, field = ref options.caseValuesWrap, name = #nameof(options.caseValuesWrap))
    #inject(visit, field = ref options.caseValuesColumnLimit, name = #nameof(options.caseValuesColumnLimit))
    #inject(visit, field = ref options.binPackCaseValues, name = #nameof(options.binPackCaseValues))
    #inject(visit, field = ref options.caseBodyStyle, name = #nameof(options.caseBodyStyle))
    #inject(visit, field = ref options.blankLineBetweenCases, name = #nameof(options.blankLineBetweenCases))
    #inject(visit, field = ref options.alignCaseBodies, name = #nameof(options.alignCaseBodies))
    #inject(visit, field = ref options.uniformGuardBodies, name = #nameof(options.uniformGuardBodies))
    #inject(visit, field = ref options.uniformClosureBodies, name = #nameof(options.uniformClosureBodies))
    #inject(visit, field = ref options.uniformFunctionBodies, name = #nameof(options.uniformFunctionBodies))
    #inject(visit, field = ref options.removeTrailingCommas, name = #nameof(options.removeTrailingCommas))
    #inject(visit, field = ref options.removeConditionParentheses, name = #nameof(options.removeConditionParentheses))
    #inject(visit, field = ref options.oneEnumValuePerLine, name = #nameof(options.oneEnumValuePerLine))
    #inject(visit, field = ref options.oneStructFieldPerLine, name = #nameof(options.oneStructFieldPerLine))
    #inject(visit, field = ref options.inlineAccessModifiers, name = #nameof(options.inlineAccessModifiers))
    #inject(visit, field = ref options.alignConsecutiveAssignments, name = #nameof(options.alignConsecutiveAssignments))
    #inject(visit, field = ref options.alignConsecutiveDeclarations, name = #nameof(options.alignConsecutiveDeclarations))
    #inject(visit, field = ref options.alignConsecutiveConstants, name = #nameof(options.alignConsecutiveConstants))
    #inject(visit, field = ref options.alignConsecutiveAliases, name = #nameof(options.alignConsecutiveAliases))
    #inject(visit, field = ref options.alignStructFields, name = #nameof(options.alignStructFields))
    #inject(visit, field = ref options.alignEnumValues, name = #nameof(options.alignEnumValues))
    #inject(visit, field = ref options.alignDeclarationInitializers, name = #nameof(options.alignDeclarationInitializers))
    #inject(visit, field = ref options.alignStructFieldInitializers, name = #nameof(options.alignStructFieldInitializers))
    #inject(visit, field = ref options.alignConstantTypes, name = #nameof(options.alignConstantTypes))
    #inject(visit, field = ref options.alignAttributes, name = #nameof(options.alignAttributes))
    #inject(visit, field = ref options.alignFatArrows, name = #nameof(options.alignFatArrows))
    #inject(visit, field = ref options.alignTrailingComments, name = #nameof(options.alignTrailingComments))
    #inject(visit, field = ref options.trailingCommentMinSpaces, name = #nameof(options.trailingCommentMinSpaces))
    #inject(visit, field = ref options.trailingCommentMaxColumn, name = #nameof(options.trailingCommentMaxColumn))
    #inject(visit, field = ref options.alignOutlierGap, name = #nameof(options.alignOutlierGap))
    #inject(visit, field = ref options.alignOperands, name = #nameof(options.alignOperands))
    #inject(visit, field = ref options.alignAfterOpenBracket, name = #nameof(options.alignAfterOpenBracket))
    #inject(visit, field = ref options.alignArrayColumns, name = #nameof(options.alignArrayColumns))
    #inject(visit, field = ref options.normalizeHorizontalWhitespace, name = #nameof(options.normalizeHorizontalWhitespace))
    #inject(visit, field = ref options.spaceBeforeColonInDeclarations, name = #nameof(options.spaceBeforeColonInDeclarations))
    #inject(visit, field = ref options.spaceAfterColonInDeclarations, name = #nameof(options.spaceAfterColonInDeclarations))
    #inject(visit, field = ref options.spaceBeforeColonInNamedArguments, name = #nameof(options.spaceBeforeColonInNamedArguments))
    #inject(visit, field = ref options.spaceAfterColonInNamedArguments, name = #nameof(options.spaceAfterColonInNamedArguments))
    #inject(visit, field = ref options.spaceBeforeColonInBaseClause, name = #nameof(options.spaceBeforeColonInBaseClause))
    #inject(visit, field = ref options.spaceAroundAssignmentOperator, name = #nameof(options.spaceAroundAssignmentOperator))
    #inject(visit, field = ref options.spaceAroundBinaryOperators, name = #nameof(options.spaceAroundBinaryOperators))
    #inject(visit, field = ref options.spaceAroundArrow, name = #nameof(options.spaceAroundArrow))
    #inject(visit, field = ref options.spaceAroundFatArrow, name = #nameof(options.spaceAroundFatArrow))
    #inject(visit, field = ref options.spaceAroundRangeOperator, name = #nameof(options.spaceAroundRangeOperator))
    #inject(visit, field = ref options.spaceAfterComma, name = #nameof(options.spaceAfterComma))
    #inject(visit, field = ref options.spaceBeforeComma, name = #nameof(options.spaceBeforeComma))
    #inject(visit, field = ref options.spaceAfterKeyword, name = #nameof(options.spaceAfterKeyword))
    #inject(visit, field = ref options.spaceAfterUnaryOperator, name = #nameof(options.spaceAfterUnaryOperator))
    #inject(visit, field = ref options.spaceInsideParentheses, name = #nameof(options.spaceInsideParentheses))
    #inject(visit, field = ref options.spaceInsideBrackets, name = #nameof(options.spaceInsideBrackets))
    #inject(visit, field = ref options.spaceInsideBraces, name = #nameof(options.spaceInsideBraces))
    #inject(visit, field = ref options.spaceInEmptyParentheses, name = #nameof(options.spaceInEmptyParentheses))
    #inject(visit, field = ref options.spaceInEmptyBraces, name = #nameof(options.spaceInEmptyBraces))
    #inject(visit, field = ref options.spaceBeforeAttributeBracket, name = #nameof(options.spaceBeforeAttributeBracket))
    #inject(visit, field = ref options.spaceBeforeParentheses, name = #nameof(options.spaceBeforeParentheses))
    #inject(visit, field = ref options.attributePlacement, name = #nameof(options.attributePlacement))
    #inject(visit, field = ref options.breakAfterAttribute, name = #nameof(options.breakAfterAttribute))
    #inject(visit, field = ref options.spaceAfterAttributeComma, name = #nameof(options.spaceAfterAttributeComma))
    #inject(visit, field = ref options.sortAttributeArguments, name = #nameof(options.sortAttributeArguments))
    #inject(visit, field = ref options.commentReflow, name = #nameof(options.commentReflow))
    #inject(visit, field = ref options.normalizeSectionSeparators, name = #nameof(options.normalizeSectionSeparators))
    #inject(visit, field = ref options.sectionSeparatorWidth, name = #nameof(options.sectionSeparatorWidth))
    #inject(visit, field = ref options.spaceAfterLineCommentPrefix, name = #nameof(options.spaceAfterLineCommentPrefix))
    #inject(visit, field = ref options.sortUsingStatements, name = #nameof(options.sortUsingStatements))
    #inject(visit, field = ref options.mergeUsingStatements, name = #nameof(options.mergeUsingStatements))
    #inject(visit, field = ref options.blankLineAfterUsingBlock, name = #nameof(options.blankLineAfterUsingBlock))
    #inject(visit, field = ref options.blankLineAfterGlobalBlock, name = #nameof(options.blankLineAfterGlobalBlock))
    #inject(visit, field = ref options.hexLiteralCase, name = #nameof(options.hexLiteralCase))
    #inject(visit, field = ref options.normalizeDigitSeparators, name = #nameof(options.normalizeDigitSeparators))
    #inject(visit, field = ref options.hexDigitSeparatorGroupSize, name = #nameof(options.hexDigitSeparatorGroupSize))
    #inject(visit, field = ref options.decimalDigitSeparatorGroupSize, name = #nameof(options.decimalDigitSeparatorGroupSize))
    #inject(visit, field = ref options.formatOffComment, name = #nameof(options.formatOffComment))
    #inject(visit, field = ref options.formatOnComment, name = #nameof(options.formatOnComment))
}

private const PreservedOptions = #run
{
    var result: Options
    let fields = #typeof(Options).fields
    var index:  u64
    visitOptions(ref result)
    {
        Swag.require(fields[index].name() == name and fields[index].pointedType() == #typeof(deref field))
        index += 1

        #static if #typeof(deref field) != string
        {
            var initial: #decltype(deref field)
            deref field = initial
        }
    }

    Swag.require(index == fields.count)
    result.indentWidth                    = 4
    result.tabWidth                       = 4
    result.continuationIndentWidth        = 4
    result.trailingCommentMinSpaces       = 5
    result.sectionSeparatorWidth          = 57
    result.hexDigitSeparatorGroupSize     = 4
    result.decimalDigitSeparatorGroupSize = 3
    return result
}

private struct OptionCase!{E}
{
    name:  string = ""
    value: E
}

// Copies the compiler's enum constants into a typed table during compilation.
private func optionCases!{E}()->[..] const OptionCase!{E}
    where result from nothing
{
    const Cases = #run
    {
        let type = assume cast(*const Swag.TypeInfoEnum, #typeof(E))
        var result: [#typeof(E).values.count] OptionCase!{E}
        for ref item, i in type.values
        {
            result[i] = {unwrap item.name, deref cast(*const E, unwrap item.value)}
        }

        return result
    }

    return Cases
}

impl Options
{
    // Returns the options of a named style.
    func of(style: Style)->Options => style == .Swag ? Options{} : PreservedOptions

    // Applies the `name = value` lines of a `.swc-format` file, given as its text.
    //
    // The names are these of the fields, written `indent-width` for `indentWidth`, and so are the
    // values of an enum. A `style` line first replaces every option, wherever it stands. `#` starts a
    // comment. The options keep views of `text`, which must outlive them.
    // Fails with [[Compiler.Formatting.ConfigError]] at the first line that is wrong. The lines before
    // it are applied.
    mtd load(text: string) fail
        where me keeps text
    {
        var styles: ConfigReader
        for
        {
            let entry = try styles.next(text)
            if entry.isEmpty()
            {
                break
            }

            if entry.name == "style"
            {
                deref me = .of(try entry.styleValue())
            }
        }

        var reader: ConfigReader
        for
        {
            let entry = try reader.next(text)
            if entry.isEmpty()
            {
                break
            }

            if entry.name != "style"
            {
                try entry.store(me)
            }
        }
    }

    // Returns whether these options leave every source as it is, as `style = preserve` does.
    mtd const keepsSource()->bool
    {
        let other = Options.of(.Preserve)
        return .toText() == other.toText()
    }

    // Returns the text of a `.swc-format` file that gives every option its value.
    mtd const toText()->String
    {
        var text = String.from("# Every option has its value here, so no 'style' is needed.\n")
        visitOptions(me)
        {
            appendOption(ref text, name, deref field)
        }

        return text
    }
}

internal impl ConfigLine
{
    // Stores the value in the field that the entry names.
    mtd const store(options: *Options) fail
        where options keeps me.value
    {
        visitOptions(options)
        {
            if isSpelled(me.name, name)
            {
                #static if #typeof(deref field) == string
                {
                    deref field = me.value
                }
                else if #typeof(deref field) == u32
                {
                    deref field = try .numberValue()
                }
                else
                {
                    deref field = try .enumValue!{#decltype(deref field)}()
                }

                return
            }
        }

        fail .errorOf("unknown option")
    }

    // Returns the enum case that the entry spells.
    mtd const enumValue!{E}()->E fail
    {
        for ref item in optionCases!{E}() where isSpelled(.value, item.name)
        {
            return item.value
        }

        #static if E == Toggle
        {
            switch String.toLower(.value).toString()
            {
            case "preserve": return Toggle.Preserve
            case "true", "yes", "on", "1":  return Toggle.Yes
            case "false", "no", "off", "0": return Toggle.No
            }
        }

        fail .errorOf("this option does not accept this value")
    }
}

private func appendOption!{T}(text: *String, name: string, value: T)
{
    text.append("\n")
    #static if T == string
    {
        appendSpelled(text, name)
        text.appendFormat(" = \"%\"\n", value)
    }
    else if T == u32
    {
        appendSpelled(text, name)
        text.appendFormat(" = %\n", value)
    }
    else
    {
        let cases = optionCases!{T}()
        text.append("# Possible values: ")
        for ref item, i in cases
        {
            text.append(i ? ", " : "")
            appendValue(text, #typeof(T), item.name)
        }

        text.append("\n")
        appendSpelled(text, name)
        text.append(" = ")
        for ref item in cases where item.value == value
        {
            appendValue(text, #typeof(T), item.name)
            break
        }

        text.append("\n")
    }
}

// Appends the identifier `name` in lowercase words joined by dashes.
private func appendSpelled(text: *String, name: maybe string)
{
    for c, i in name orelse ""
    {
        let isUpper = c >= 'A' and c <= 'Z'
        text.append(isUpper and i ? "-" : "")
        text.append(isUpper ? c + 32 : c)
    }
}

private func appendValue(text: *String, type: typeinfo, name: maybe string)
{
    if type == Toggle and name != "Preserve"
    {
        text.append(name == "Yes" ? "true" : "false")
        return
    }

    appendSpelled(text, name)
}

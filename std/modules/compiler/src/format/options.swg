#global public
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
    OwnLine     // Each list on its own line, above the declaration
    Grouped     // One list that holds them all, above the declaration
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

        removeRedundantSemicolons:  Toggle = .Yes     // Legacy option, accepted for existing configuration files
        removeTrailingCommas:       Toggle = .Yes     // Drop a `,` sitting directly before its closing bracket
        removeConditionParentheses: Toggle = .Yes     // Drop `( ... )` wrapping a whole control condition
        oneStatementPerLine:        Toggle = .Yes     // Legacy option, accepted for existing configuration files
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
        hexLiteralPrefixCase:           LiteralCase = .Lower     // `0x` vs `0X` (also applies to `0b` / `0B`)
        floatExponentCase:              LiteralCase = .Lower     // `1e10` vs `1E10`
        normalizeDigitSeparators:       Toggle      = .No        // Rewrite literals to use canonical `_` digit separators
        hexDigitSeparatorGroupSize:     u32         = 4          // Group size for `0x` / `0b` literals when normalizing separators
        decimalDigitSeparatorGroupSize: u32         = 3          // Group size for decimal and float literals when normalizing separators

        formatOffComment: string = "swc-format off"     // Comment marker that disables formatting until the matching on-comment
        formatOnComment:  string = "swc-format on"      // Comment marker that re-enables formatting after a format-off marker
    }
}

impl Options
{
    // Returns the options of a named style.
    func of(style: Style)->Options
    {
        var result: Options
        if style == .Swag
        {
            return result
        }

        // The first value of each option leaves the source alone, widths excepted.
        for ref field in #typeof(Options).fields
        {
            let type = unwrap field.pointedType()
            if type.kind == .Enum or type == u32
            {
                Memory.clear(cast([*] u8, ref result) + field.offset, type.sizeof)
            }
        }

        result.indentWidth                    = 4
        result.tabWidth                       = 4
        result.continuationIndentWidth        = 4
        result.trailingCommentMinSpaces       = 5
        result.sectionSeparatorWidth          = 57
        result.hexDigitSeparatorGroupSize     = 4
        result.decimalDigitSeparatorGroupSize = 3
        return result
    }

    // Applies the `name = value` lines of a `.swc-format` file, given as its text.
    //
    // The names are these of the fields, written `indent-width` for `indentWidth`, and so are the
    // values of an enum. A `style` line first replaces every option, wherever it stands. `#` starts a
    // comment. The options keep views of `text`, which must outlive them.
    // Fails with [[Compiler.Formatting.ConfigError]] at the first line that is wrong. The lines before
    // it are applied.
    mtd load(text: string) fail
    {
        var styles = ConfigReader{rest: text}
        while try styles.next()
        {
            if styles.name == "style"
            {
                deref me = .of(try styles.styleValue())
            }
        }

        var reader = ConfigReader{rest: text}
        while try reader.next()
        {
            if reader.name != "style"
            {
                try reader.store(me)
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
        for ref field in #typeof(Options).fields
        {
            let type   = unwrap field.pointedType()
            let source = cast([*] const u8, me) + field.offset
            text.append("\n")
            if type == string
            {
                appendSpelled(ref text, field.name())
                text.appendFormat(" = \"%\"\n", deref cast(*const string, source))
                continue
            }

            if type == u32
            {
                appendSpelled(ref text, field.name())
                text.appendFormat(" = %\n", deref cast(*const u32, source))
                continue
            }

            let values = (assume cast(*const Swag.TypeInfoEnum, type)).values
            text.append("# Possible values: ")
            for ref value, i in values
            {
                text.append(i ? ", " : "")
                appendValue(ref text, type, value.name)
            }

            text.append("\n")
            appendSpelled(ref text, field.name())
            text.append(" = ")
            for ref value in values where source[0] == deref cast(*const u8, unwrap value.value)
            {
                appendValue(ref text, type, value.name)
                break
            }

            text.append("\n")
        }

        return text
    }
}

// Reads the entries of a configuration one by one.
internal struct ConfigReader
{
    rest:  string          // Lines not read yet
    line:  u32             // Line of the entry, from one
    name:  string = ""     // Name of the entry
    value: string = ""     // Value of the entry, without its quotes
}

internal impl ConfigReader
{
    // Goes to the next entry, and returns false past the last one.
    mtd next()->bool fail
    {
        if .line == 0 and Utf8.startsWith(.rest, "\uFEFF")
        {
            .rest = .rest[3 until .rest.count]
        }

        while .rest.count != 0
        {
            .line += 1
            let end   = Math.min(Utf8.indexOf(.rest, '\n'_u8), .rest.count)
            let entry = try .withoutComment(.rest[0 until end])
            .rest = end < .rest.count ? .rest[end + 1 until .rest.count] : ""
            if entry.count == 0
            {
                continue
            }

            let assign = findUnquoted(entry, '=')
            if assign == Swag.U64.Max
            {
                fail .errorOf("expected 'name = value'")
            }

            .name  = Latin1.trim(entry[0 until assign])
            .value = Latin1.trim(entry[assign + 1 until entry.count])
            if .name.count == 0
            {
                fail .errorOf("missing option name")
            }

            let quote = .value.count >= 2 ? .value[0] : 0_u8
            if (quote == '\'' or quote == '"') and .value[.value.count - 1] == quote
            {
                .value = .value[1 until .value.count - 1]
            }

            return true
        }

        return false
    }

    mtd const withoutComment(text: string)->string fail
        where result from text
    {
        // An odd number of quotes leaves the end of the line inside one.
        let comment = findUnquoted(text, '#')
        if comment == InsideQuotes
        {
            fail .errorOf("unterminated quoted value")
        }

        return Latin1.trim(comment == Swag.U64.Max ? text : text[0 until comment])
    }

    // Stores the value in the field that the entry names.
    mtd const store(options: *Options) fail
    {
        for ref field in #typeof(Options).fields
        {
            if not isSpelled(.name, field.name())
            {
                continue
            }

            let type   = unwrap field.pointedType()
            let target = cast([*] u8, options) + field.offset
            if type == string
            {
                deref cast(*string, target) = .value
            }
            else if type == u32
            {
                deref cast(*u32, target) = try .numberValue()
            }
            else
            {
                target[0] = try .enumValue(type)
            }

            return
        }

        fail .errorOf("unknown option")
    }

    mtd const styleValue()->Style fail => try .enumValue(Style) == cast(u8, Style.Swag) ? Style.Swag : Style.Preserve

    mtd const numberValue()->u32 fail
    {
        let number = catch StrConv.parseU32(.value)
        {
            fail .errorOf("expected a number")
        }

        if number.ovf or number.eat != .value.count
        {
            fail .errorOf("expected a number")
        }

        return number.value
    }

    // Returns the value of the enum `type` that the entry spells.
    mtd const enumValue(type: typeinfo)->u8 fail
    {
        for ref item in (assume cast(*const Swag.TypeInfoEnum, type)).values
        {
            if isSpelled(.value, item.name)
            {
                return deref cast(*const u8, unwrap item.value)
            }
        }

        if type == Toggle
        {
            switch String.toLower(.value).toString()
            {
            case "preserve": return cast(u8, Toggle.Preserve)
            case "true", "yes", "on", "1":  return cast(u8, Toggle.Yes)
            case "false", "no", "off", "0": return cast(u8, Toggle.No)
            }
        }

        fail .errorOf("this option does not accept this value")
    }

    mtd const errorOf(message: string)->ConfigError
        where result from message =>
    {base: {message}, line: .line}
}

private const InsideQuotes = Swag.U64.Max - 1     // The text ends inside quotes

// Returns the position of `what` outside quotes, `Swag.U64.Max` when there is none.
private func findUnquoted(text: string, what: u8)->u64
{
    var quote = 0_u8
    for i in text.count
    {
        let c = text[i]
        if quote != 0
        {
            quote = c == quote ? 0_u8 : quote
        }
        else if c == what
        {
            return i
        }
        else if c == '\'' or c == '"'
        {
            quote = c
        }
    }

    return quote != 0 ? InsideQuotes : Swag.U64.Max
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

// Returns whether `text` spells the identifier `name` in lowercase words joined by dashes.
private func isSpelled(text: string, name: maybe string)->bool
{
    var at = 0_u64
    for i in name.count
    {
        let c = name![i]
        if c >= 'A' and c <= 'Z' and i != 0
        {
            if at >= text.count or text[at] != '-'
            {
                return false
            }

            at += 1
        }

        let lower = c >= 'A' and c <= 'Z' ? c + 32 : c
        if at >= text.count or text[at] != lower
        {
            return false
        }

        at += 1
    }

    return at == text.count
}

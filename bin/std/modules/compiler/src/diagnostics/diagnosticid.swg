#global public

// Names every message the front end can report.
//
// `Lex` messages concern characters, `Parser` messages concern the grammar.
enum DiagnosticId: u16
{
    LexErrNotUtf8
    LexErrUnclosedComment
    LexErrStringEol
    LexErrUnclosedString
    LexErrConsecutiveNumSep
    LexErrLeadingNumSep
    LexErrTrailingNumSep
    LexErrMissingHexDigit
    LexErrMissingBinDigit
    LexErrMissingExponent
    LexErrInvalidBinDigit
    LexErrInvalidEscape
    LexErrEmptyChar
    LexErrUnclosedChar
    LexErrInvalidHexDigit
    LexErrIncompleteHexEscape
    LexErrEmptyHexEscape
    LexErrNonAsciiStringEscape
    LexErrTooManyCharChar
    LexErrInvalidNumberSuffix
    LexErrInvalidChar
    LexErrReservedIdentifier
    ParserErrTerminalBang
    ParserErrUnexpectedToken
    ParserErrReturnValueBeforeClosing
    ParserErrExpectedToken
    ParserErrExpectedTokenFam
    ParserErrExpectedTokenBefore
    ParserErrExpectedTokenFamBefore
    ParserErrExpectedClosing
    ParserErrExpectedClosingBefore
    ParserErrInvalidType
    ParserErrExpectedArrayDim
    ParserErrExpectedSepStmt
    ParserErrEmptyLiteralSuffix
    ParserErrInvalidLiteralSuffix
    ParserErrCstyleLogicalOp
    ParserErrPrefixAmpersand
    ParserErrPostfixDeref
    ParserErrUnnamedRead
    ParserErrForRangeMissingLowerBound
    ParserErrDuplicatedModifier
    ParserErrExpectedControlBlock
    ParserErrForeignFunctionKeyword
    ParserErrAssignInCondition
    ParserErrGenericParamsBeforeName
    ParserErrGenericParamMarker
    ParserErrTypePatternBindingPosition
    ParserErrVarStruct
    ParserErrInterfaceMethodMustUseMtd
    ParserErrFwdParamOnly
    ParserErrFwdOutside
    ParserErrMtdMissingCapture
    ParserErrInvalidCompiler
    ParserErrStaticControl
    ParserErrMisplacedGlobal
    ParserErrGroupedParameterDefault
    ParserErrEmptyVarDecl
    ParserErrRawNeedsString
    ParserErrInjectInstructionDone
    ParserErrInjectInvalidInstruction
    ParserErrDuplicateModifier
    ParserErrDuplicateStorageModifier
    ParserErrNestedMemberAccess
    ParserErrReadonlyOutsideAggregate
    ParserErrReadonlyBeforeAccess
    ParserErrDuplicateTypeQualifier
    ParserErrNullableSuffix
    ParserErrConstBeforeConstructor
    ParserErrExpectedTypeOrSymbol
    ParserErrTooManyArguments
    ParserErrTooFewArguments
    ParserErrEmptyCase
    ParserErrSwitchExpectedCase
    ParserErrSwitchMissingCase
    ParserErrGuardedSwitchDefault
    ParserErrTuplePatternComma
    ParserErrNamedPatternField
    ParserErrMixedDestructuring
    ParserErrBareScope
    ParserErrNestingTooDeep
    ParserErrCatchElse
    ParserErrCatchAsOwner
    ParserErrSwagErrRemoved
    ParserErrDiscardListNotVariable
    ParserErrSimdExpectedArray
    ParserErrKeywordCastAsName
    ParserErrCastRequiresTarget
    ParserNoteReservedIdentifier
    ParserNoteOtherDef
    ParserNoteOpening
    ParserNoteUnclosedCandidate
    ParserNoteInsertMissingClosing
    ParserNoteControlledStatement
    ParserNoteNoMatchingOpening
    ParserNoteNextStatement
    ParserNoteBlockStartsHere
    ParserNoteSwitchBodyStartsHere
    ParserNoteNextSwitchSectionStartsHere
    ParserNoteSwitchSectionEndsHere
    ParserNoteSwitchBodyEndsHere
    ParserHelpEmptyArrayDim
    ParserNoteUnnamedNotAName
    ParserHelpUnnamedNotAName
    ParserNoteQuestionNotABinding
    ParserHelpQuestionNotABinding
    ParserNoteConstMovesHere
    ParserNoteConstOperandEndsHere
    ParserNoteMaybeGoesHere
    ParserNoteMaybeParens
}

// Holds the English text of one message.
internal struct DiagnosticTemplate
{
    id:       DiagnosticId           // Message this text belongs to
    name:     string                 // Stable textual name
    severity: DiagnosticSeverity     // How much it matters
    text:     string                 // Text, with `{name}` placeholders
}

// Lists the templates of one message from the most to the least specific.
internal const DiagnosticTemplates: [?] DiagnosticTemplate = [
    {.LexErrNotUtf8,                         "lex_err_not_utf8",                            .Error, "source file is not valid UTF-8; [help] save the file using UTF-8 encoding"},
    {.LexErrUnclosedComment,                 "lex_err_unclosed_comment",                    .Error, "unclosed block comment; [help] add '*/' to close it before the end of the file"},
    {.LexErrStringEol,                       "lex_err_string_eol",                          .Error, "newline inside a single-line string literal; [help] close the string with '\"' on the same line, or use a multi-line string '\"\"\" ... \"\"\"'"},
    {.LexErrUnclosedString,                  "lex_err_unclosed_string",                     .Error, "unclosed string literal; [help] add the closing quote"},
    {.LexErrConsecutiveNumSep,               "lex_err_consecutive_num_sep",                 .Error, "consecutive '_' separators in numeric literal; [help] use at most one '_' between digits"},
    {.LexErrLeadingNumSep,                   "lex_err_leading_num_sep",                     .Error, "leading '_' before the fractional or exponent digits; [help] place '_' only between digits"},
    {.LexErrTrailingNumSep,                  "lex_err_trailing_num_sep",                    .Error, "trailing '_' in numeric literal; [help] remove it, or place it between two digits"},
    {.LexErrMissingHexDigit,                 "lex_err_missing_hex_digit",                   .Error, "hexadecimal literal '0x' has no digits; [help] add at least one digit in 0-9, a-f, or A-F"},
    {.LexErrMissingBinDigit,                 "lex_err_missing_bin_digit",                   .Error, "binary literal '0b' has no digits; [help] add at least one binary digit (0 or 1)"},
    {.LexErrMissingExponent,                 "lex_err_missing_exponent",                    .Error, "exponent has no digits; [help] write the exponent as 'e' or 'E' followed by an optional sign and one or more digits, e.g. '1e10' or '2.5E-3'"},
    {.LexErrInvalidBinDigit,                 "lex_err_invalid_bin_digit",                   .Error, "digit '{tok}' does not belong in a binary literal; [help] use only '0' or '1'"},
    {.LexErrInvalidEscape,                   "lex_err_invalid_escape",                      .Error, "escape sequence '{tok}' is not recognized; [help] use '{value}' instead"},
    {.LexErrInvalidEscape,                   "lex_err_invalid_escape",                      .Error, "escape sequence '{tok}' is not recognized; [help] after a backslash, use one of: 0 a b f n r t v x u U or the literal characters backslash, single-quote, or double-quote"},
    {.LexErrEmptyChar,                       "lex_err_empty_char",                          .Error, "empty character literal; [help] write exactly one character or escape between the quotes, e.g. 'a' or '\\n'"},
    {.LexErrUnclosedChar,                    "lex_err_unclosed_char",                       .Error, "unclosed character literal; [help] add the closing quote"},
    {.LexErrInvalidHexDigit,                 "lex_err_invalid_hex_digit",                   .Error, "digit '{tok}' does not belong in a hexadecimal literal; [help] use 0-9, a-f, or A-F"},
    {.LexErrIncompleteHexEscape,             "lex_err_incomplete_hex_escape",               .Error, "incomplete hexadecimal escape '{tok}'; [help] '\\x' takes 2 digits, '\\u' takes 4, '\\U' takes 8 (expected {value})"},
    {.LexErrEmptyHexEscape,                  "lex_err_empty_hex_escape",                    .Error, "empty hexadecimal escape '{tok}'; [help] add the expected hex digits after '\\x', '\\u', or '\\U'"},
    {.LexErrNonAsciiStringEscape,            "lex_err_non_ascii_string_escape",             .Error, "string escape '{tok}' is outside ASCII; [help] use '{value}' for Unicode text, or a 'u8' array for bytes"},
    {.LexErrTooManyCharChar,                 "lex_err_too_many_char_char",                  .Error, "character literal contains {value} characters; [help] use a string literal \"...\" for multiple characters"},
    {.LexErrTooManyCharChar,                 "lex_err_too_many_char_char",                  .Error, "character literal contains more than one character; [help] use a string literal \"...\" for multiple characters"},
    {.LexErrInvalidNumberSuffix,             "lex_err_invalid_number_suffix",               .Error, "identifier '{tok}' is attached to a numeric literal; [help] separate it with a space, or write a literal suffix after '_' as in '10_u32'"},
    {.LexErrInvalidChar,                     "lex_err_invalid_char",                        .Error, "character U+{value} is not allowed in source code; [help] remove this character, or enclose it in a comment or literal"},
    {.LexErrReservedIdentifier,              "lex_err_reserved_identifier",                 .Error, "identifier '{tok}' is reserved; [help] rename it without the '__' prefix, which belongs to compiler and runtime internals"},
    {.ParserErrTerminalBang,                 "parser_err_terminal_bang",                    .Error, "postfix '!' needs a member access, index, or call; [help] write 'unwrap <expression>' to extract a value"},
    {.ParserErrUnexpectedToken,              "parser_err_unexpected_token",                 .Error, "closing {tok-fam} '{tok}' has no matching '{expect-tok}'; [help] remove it, or add that opener before it"},
    {.ParserErrUnexpectedToken,              "parser_err_unexpected_token",                 .Error, "{tok-fam} '{tok}' does not belong here"},
    {.ParserErrReturnValueBeforeClosing,     "parser_err_return_value_before_closing",      .Error, "'return' needs a value or ';' before '}' on the same line; [help] write 'return;' or put '}' on the next line"},
    {.ParserErrExpectedToken,                "parser_err_expected_token",                   .Error, "expected '{expect-tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenFam,             "parser_err_expected_token_fam",               .Error, "expected {expect-a-tok-fam}; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenBefore,          "parser_err_expected_token_before",            .Error, "expected '{expect-tok}' before '{tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenBefore,          "parser_err_expected_token_before",            .Error, "expected '{expect-tok}' before {tok-fam}"},
    {.ParserErrExpectedTokenFamBefore,       "parser_err_expected_token_fam_before",        .Error, "expected {expect-a-tok-fam} before '{tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenFamBefore,       "parser_err_expected_token_fam_before",        .Error, "expected {expect-a-tok-fam} before {tok-fam}"},
    {.ParserErrExpectedClosing,              "parser_err_expected_closing",                 .Error, "expected closing '{expect-tok}'; [help] add '{expect-tok}' to complete this construct"},
    {.ParserErrExpectedClosingBefore,        "parser_err_expected_closing_before",          .Error, "expected closing '{expect-tok}' before {tok-fam} '{tok}'; [help] insert '{expect-tok}' to close the current construct"},
    {.ParserErrInvalidType,                  "parser_err_invalid_type",                     .Error, "expected a type here; found {tok-fam} '{tok}'; [help] types can start with a builtin type, identifier or qualified name, pointer, array, 'func', 'mtd', 'struct', or 'union'"},
    {.ParserErrExpectedArrayDim,             "parser_err_expected_array_dim",               .Error, "expected an array dimension or array specifier inside '[]'"},
    {.ParserErrExpectedSepStmt,              "parser_err_expected_sep_stmt",                .Error, "expected ';' to separate statements; [help] insert ';' before the next statement, or move it to a new line"},
    {.ParserErrEmptyLiteralSuffix,           "parser_err_empty_literal_suffix",             .Error, "empty literal suffix after '_'; [help] remove the '_', or add a suffix such as 's32', 'u64', 'f64', 'bool', or 'rune'"},
    {.ParserErrInvalidLiteralSuffix,         "parser_err_invalid_literal_suffix",           .Error, "literal suffix '{tok}' is not supported; [help] use a scalar numeric type, 'bool', or 'rune'"},
    {.ParserErrCstyleLogicalOp,              "parser_err_cstyle_logical_op",                .Error, "C-style boolean operator '{tok}' is not part of Swag; [help] use '{value}' instead"},
    {.ParserErrCstyleLogicalOp,              "parser_err_cstyle_logical_op",                .Error, "C-style boolean operator '{tok}' is not part of Swag; [help] use 'and', 'or', or 'not' instead"},
    {.ParserErrPrefixAmpersand,              "parser_err_prefix_ampersand",                 .Error, "'&' is the bitwise AND operator and takes no address; [help] write 'ref <operand>' to take an address"},
    {.ParserErrPostfixDeref,                 "parser_err_postfix_deref",                    .Error, "'[]' after an expression is not a dereference; [help] write 'deref <operand>' to read or write the pointed value"},
    {.ParserErrUnnamedRead,                  "parser_err_unnamed_read",                     .Error, "'_' is the unnamed binding and holds no value; [help] give the binding a name to read it"},
    {.ParserErrForRangeMissingLowerBound,    "parser_err_for_range_missing_lower_bound",    .Error, "range in 'for' is missing its lower bound; [help] write '0 to ...' or '0 until ...'"},
    {.ParserErrDuplicatedModifier,           "parser_err_duplicated_modifier",              .Error, "modifier '{tok}' is already specified; [help] remove the repeated modifier"},
    {.ParserErrExpectedControlBlock,         "parser_err_expected_control_block",           .Error, "controlled statement needs a '{ ... }' block; [help] enclose the controlled statement in braces"},
    {.ParserErrForeignFunctionKeyword,       "parser_err_foreign_function_keyword",         .Error, "'{tok}' does not declare a function in Swag; [help] write 'func name(parameters)->ReturnType' for a function declaration"},
    {.ParserErrAssignInCondition,            "parser_err_assign_in_condition",              .Error, "'=' assigns a value and cannot end a condition; [help] use '==' to compare"},
    {.ParserErrGenericParamsBeforeName,      "parser_err_generic_params_before_name",       .Error, "generic parameters follow the declared name, not the keyword; [help] write '{value}'"},
    {.ParserErrGenericParamMarker,           "parser_err_generic_param_marker",             .Error, "a generic parameter takes no '{tok}' marker; [help] write '{value}': a bare name declares a type parameter and 'Name: Type' declares a value parameter"},
    {.ParserErrTypePatternBindingPosition,   "parser_err_type_pattern_binding_position",    .Error, "'as' can only bind the value of 'if value is T' or 'case T', where the test is the whole condition; [help] to leave early instead, write 'let name = catch cast(maybe *T, value) orelse null' then 'if name == null { return }'"},
    {.ParserErrVarStruct,                    "parser_err_var_struct",                       .Error, "field declarations in structs and unions do not use 'var' before '{next-tok}'; [help] remove 'var' and keep the field name and type"},
    {.ParserErrVarStruct,                    "parser_err_var_struct",                       .Error, "field declarations in structs and unions do not use 'var'; [help] remove 'var' and keep the field name and type"},
    {.ParserErrInterfaceMethodMustUseMtd,    "parser_err_interface_method_must_use_mtd",    .Error, "interface methods use 'mtd', not 'func'; [help] replace 'func' with 'mtd'"},
    {.ParserErrFwdParamOnly,                 "parser_err_fwd_param_only",                   .Error, "'#fwd' is only allowed on a function parameter type; [help] declare the parameter type as '#fwd <type>' in a function declaration"},
    {.ParserErrFwdOutside,                   "parser_err_fwd_outside",                      .Error, "'#fwd' can only be used inside a function that declares a '#fwd' parameter; [help] declare a parameter with '#fwd', or use '#move'"},
    {.ParserErrMtdMissingCapture,            "parser_err_mtd_missing_capture",              .Error, "expected a capture list after 'mtd'; [help] write 'mtd||(...)' for no captures, or 'mtd|a, b|(...)' to capture values"},
    {.ParserErrInvalidCompiler,              "parser_err_invalid_compiler",                 .Error, "unknown compiler instruction: '{tok}'; [help] use '{value}' instead"},
    {.ParserErrInvalidCompiler,              "parser_err_invalid_compiler",                 .Error, "unknown compiler instruction: '{tok}'; [help] check the spelling of the instruction name"},
    {.ParserErrStaticControl,                "parser_err_static_control",                   .Error, "'#static' needs 'if' or 'switch' after it; found {tok-fam} '{tok}'"},
    {.ParserErrMisplacedGlobal,              "parser_err_misplaced_global",                 .Error, "misplaced '#global' directive; [help] move it before the first declaration or 'using' statement in this file"},
    {.ParserErrGroupedParameterDefault,      "parser_err_grouped_parameter_default",        .Error, "each optional parameter needs its own default; [help] split the group into separate parameter declarations"},
    {.ParserErrEmptyVarDecl,                 "parser_err_empty_var_decl",                   .Error, "expected a type annotation or initializer after declaration name '{tok}'; found {next-tok-fam} '{next-tok}'; [help] add ': <type>' or '= <value>' after the declaration name"},
    {.ParserErrEmptyVarDecl,                 "parser_err_empty_var_decl",                   .Error, "expected a type annotation or initializer after declaration name '{tok}'; [help] add ': <type>' or '= <value>' after the declaration name"},
    {.ParserErrRawNeedsString,               "parser_err_raw_needs_string",                 .Error, "'#raw' applies to a string literal; found {tok-fam} '{tok}'; [help] write '#raw \"...\"', or '#raw \"\"\"...\"\"\"' when the text contains a quote"},
    {.ParserErrInjectInstructionDone,        "parser_err_inject_instruction_done",          .Error, "replacement instruction '{sym}' is already defined; [help] each instruction can be replaced at most once"},
    {.ParserErrInjectInstructionDone,        "parser_err_inject_instruction_done",          .Error, "replacement instruction '{tok}' is already defined; [help] each instruction can be replaced at most once"},
    {.ParserErrInjectInvalidInstruction,     "parser_err_inject_invalid_instruction",       .Error, "'#inject' cannot replace instruction '{tok}'; [help] only 'break' and 'continue' can be replaced"},
    {.ParserErrDuplicateModifier,            "parser_err_duplicate_modifier",               .Error, "access modifier '{tok}' conflicts with an earlier one; [help] write a single access level"},
    {.ParserErrDuplicateStorageModifier,     "parser_err_duplicate_storage_modifier",       .Error, "storage modifier '{tok}' is already specified; [help] write each storage modifier only once"},
    {.ParserErrNestedMemberAccess,           "parser_err_nested_member_access",             .Error, "member visibility modifier '{tok}' cannot be nested inside another member access block; [help] move it outside the enclosing block"},
    {.ParserErrReadonlyOutsideAggregate,     "parser_err_readonly_outside_aggregate",       .Error, "'readonly' can only be used on a struct or union field; [help] use 'private' or 'internal' for a top-level declaration"},
    {.ParserErrReadonlyBeforeAccess,         "parser_err_readonly_before_access",           .Error, "'readonly' can only be the last access modifier; [help] write '{tok} readonly'"},
    {.ParserErrDuplicateTypeQualifier,       "parser_err_duplicate_type_qualifier",         .Error, "type qualifier '{tok}' is already specified; [help] keep each type qualifier only once"},
    {.ParserErrNullableSuffix,               "parser_err_nullable_suffix",                  .Error, "a nullable type is written with the prefix 'maybe', not the suffix '?'; [help] write 'maybe' before the type"},
    {.ParserErrConstBeforeConstructor,       "parser_err_const_before_constructor",         .Error, "'const' belongs directly before the type it makes read-only, not before the '*', '[..]' or '[N]' that holds it; [help] write 'const' after that sigil, in front of the pointee or element type"},
    {.ParserErrExpectedTypeOrSymbol,         "parser_err_expected_type_or_symbol",          .Error, "expected a type or qualified name after '=' in an alias declaration; found {tok-fam} '{tok}'; [help] aliases can only target a type or a qualified name"},
    {.ParserErrTooManyArguments,             "parser_err_too_many_arguments",               .Error, "'{sym}' accepts {what}, found {value}"},
    {.ParserErrTooManyArguments,             "parser_err_too_many_arguments",               .Error, "construct accepts {what}, found {value}"},
    {.ParserErrTooFewArguments,              "parser_err_too_few_arguments",                .Error, "'{sym}' needs {what}, found {value}"},
    {.ParserErrTooFewArguments,              "parser_err_too_few_arguments",                .Error, "construct needs {what}, found {value}"},
    {.ParserErrEmptyCase,                    "parser_err_empty_case",                       .Error, "empty switch section; [help] add a statement after ':', use 'fallthrough', or remove the section"},
    {.ParserErrSwitchExpectedCase,           "parser_err_switch_expected_case",             .Error, "statement in switch body has no 'case' or 'default' section; [help] add a section label before the statement"},
    {.ParserErrSwitchMissingCase,            "parser_err_switch_missing_case",              .Error, "switch body has no 'case' or 'default' section; [help] add at least one 'case' or 'default' section"},
    {.ParserErrGuardedSwitchDefault,         "parser_err_guarded_switch_default",           .Error, "'default' does not accept a guard; [help] replace 'default' with 'case' to write 'case where'"},
    {.ParserErrTuplePatternComma,            "parser_err_tuple_pattern_comma",              .Error, "one-element tuple pattern needs a trailing comma; [help] write '(binding,)'"},
    {.ParserErrNamedPatternField,            "parser_err_named_pattern_field",              .Error, "named pattern needs a field name; [help] write 'field: _' to ignore a named field"},
    {.ParserErrMixedDestructuring,           "parser_err_mixed_destructuring",              .Error, "positional tuple pattern does not accept a field name; [help] use '{field: binding}' for named destructuring"},
    {.ParserErrNestingTooDeep,               "parser_err_nesting_too_deep",                 .Error, "source nests too deeply here; [help] split this construct into named parts"},
    {.ParserErrBareScope,                    "parser_err_bare_scope",                       .Error, "a '{' cannot open a scope by itself; [help] write 'scope { ... }' to open a scope"},
    {.ParserErrCatchElse,                    "parser_err_catch_else",                       .Error, "'catch' does not accept 'else'; [help] write 'orelse <value>' for a replacement value, or put a handler block directly after the operand"},
    {.ParserErrCatchAsOwner,                 "parser_err_catch_as_owner",                   .Error, "'as' gives the error a new name and cannot name an existing place; [help] write 'into <owner>' to retain the error in an existing 'Swag.Error' variable"},
    {.ParserErrSwagErrRemoved,               "parser_err_swag_err_removed",                 .Error, "'Swag.err' no longer exists; [help] name the error with 'catch ... as e' and read 'e' in the handler"},
    {.ParserErrDiscardListNotVariable,       "parser_err_discard_list_not_variable",        .Error, "a 'discard' list can only hold variable names; [help] discard this expression with its own 'discard'"},
    {.ParserErrSimdExpectedArray,            "parser_err_simd_expected_array",              .Error, "'#simd' needs a fixed-size array type; [help] write the vector shape as '#simd [16] u8', '#simd [4] f32', or '#simd [8] u32'"},
    {.ParserErrKeywordCastAsName,            "parser_err_keyword_cast_as_name",             .Error, "keyword 'cast' cannot name a value; [help] rename the value, or write 'cast(Type, value)' to convert one"},
    {.ParserErrCastRequiresTarget,           "parser_err_cast_requires_target",             .Error, "'cast' needs an explicit destination type; [help] write 'cast(Type, value)'"},
    {.ParserNoteReservedIdentifier,          "parser_note_reserved_identifier",             .Note,  "{a-tok-fam} cannot be used as an identifier"},
    {.ParserNoteOtherDef,                    "parser_note_other_def",                       .Note,  "previous occurrence is here"},
    {.ParserNoteOpening,                     "parser_note_opening",                         .Note,  "this opening delimiter needs a closing '{expect-tok}'"},
    {.ParserNoteUnclosedCandidate,           "parser_note_unclosed_candidate",              .Note,  "this block may be the one left open: the closing brace that ends it is not aligned with it"},
    {.ParserNoteInsertMissingClosing,        "parser_note_insert_missing_closing",          .Note,  "insert '{expect-tok}' before this {tok-fam}"},
    {.ParserNoteControlledStatement,         "parser_note_controlled_statement",            .Note,  "the controlled statement starts here"},
    {.ParserNoteNoMatchingOpening,           "parser_note_no_matching_opening",             .Note,  "no matching '{expect-tok}' is open in this scope"},
    {.ParserNoteNextStatement,               "parser_note_next_statement",                  .Note,  "next statement starts here"},
    {.ParserNoteBlockStartsHere,             "parser_note_block_starts_here",               .Note,  "block starts here"},
    {.ParserNoteSwitchBodyStartsHere,        "parser_note_switch_body_starts_here",         .Note,  "switch body starts here"},
    {.ParserNoteNextSwitchSectionStartsHere, "parser_note_next_switch_section_starts_here", .Note,  "next switch section starts here"},
    {.ParserNoteSwitchSectionEndsHere,       "parser_note_switch_section_ends_here",        .Note,  "this switch section ends here"},
    {.ParserNoteSwitchBodyEndsHere,          "parser_note_switch_body_ends_here",           .Note,  "switch body ends here"},
    {.ParserHelpEmptyArrayDim,               "parser_help_empty_array_dim",                 .Help,  "use '[*]' for a pointer, '[..]' for a slice, '[?]' for an inferred array, or provide a numeric dimension"},
    {.ParserNoteUnnamedNotAName,             "parser_note_unnamed_not_a_name",              .Note,  "'_' is the unnamed binding, which declares no name"},
    {.ParserHelpUnnamedNotAName,             "parser_help_unnamed_not_a_name",              .Help,  "give the value a name, or write 'discard <value>' to evaluate it without keeping it"},
    {.ParserNoteQuestionNotABinding,         "parser_note_question_not_a_binding",          .Note,  "'?' is not a name"},
    {.ParserHelpQuestionNotABinding,         "parser_help_question_not_a_binding",          .Help,  "write '_' for a binding that has no name"},
    {.ParserNoteConstMovesHere,              "parser_note_const_moves_here",                .Note,  "'const' goes here, in front of this type"},
    {.ParserNoteConstOperandEndsHere,        "parser_note_const_operand_ends_here",         .Note,  "the type that 'const' makes read-only ends here"},
    {.ParserNoteMaybeGoesHere,               "parser_note_maybe_goes_here",                 .Note,  "'maybe' goes here, in front of this type"},
    {.ParserNoteMaybeParens,                 "parser_note_maybe_parens",                    .Note,  "this parenthesis is no longer needed around a 'maybe' type"}]

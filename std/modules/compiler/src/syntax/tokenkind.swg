#global #[Swag.StrictSafety]
#global public

// Names every token the lexer can produce.
//
// The members are grouped by family, and each family is one contiguous range: the predicates of
// [[Compiler.TokenKind]] are range tests, so a family must never be split.
// Words such as `location` or `link`, which mean something only after one instruction, are plain
// identifiers. So are the intrinsic names of the `Swag` namespace: the parser resolves them with
// [[Compiler.IntrinsicKind]].
enum TokenKind: u8
{
    // No token.
    Invalid     // No token; also the kind of a missing token

    // Trivia. Only the end marker reaches a token stream.
    EndOfFile     // End of the source

    // Literals.
    StringLine          // "text"
    StringMultiLine     // """text"""
    Character           // 'c'
    NumberHex           // 0xFF
    NumberBin           // 0b01
    NumberInteger       // 10
    NumberFloat         // 1.5

    // Names.
    Identifier          // A plain name
    SharpIdentifier     // A user name starting with #, as in #MyWord

    // Symbols.
    SymLiteralSuffixStart      // _ between a literal and its suffix
    SymBackSlash               // `\`
    SymLeftParen               // `(`
    SymRightParen              // `)`
    SymLeftBracket             // `[`
    SymRightBracket            // `]`
    SymLeftCurly               // `{`
    SymRightCurly              // `}`
    SymSemiColon               // `;`
    SymComma                   // `,`
    SymAt                      // `@`
    SymQuestion                // `?`
    SymQuestionDot             // `?.`
    SymTilde                   // `~`
    SymEqual                   // `=`
    SymEqualEqual              // `==`
    SymEqualGreater            // `=>`
    SymColon                   // `:`
    SymBang                    // `!`
    SymBangEqual               // `!=`
    SymMinus                   // `-`
    SymMinusEqual              // `-=`
    SymMinusGreater            // `->`
    SymPlus                    // `+`
    SymPlusEqual               // `+=`
    SymAsterisk                // `*`
    SymAsteriskEqual           // `*=`
    SymSlash                   // `/`
    SymSlashEqual              // `/=`
    SymAmpersand               // `&`
    SymAmpersandEqual          // `&=`
    SymAmpersandAmpersand      // `&&`
    SymPipe                    // `|`
    SymPipeEqual               // `|=`
    SymPipePipe                // `||`
    SymCircumflex              // `^`
    SymCircumflexEqual         // `^=`
    SymPercent                 // `%`
    SymPercentEqual            // `%=`
    SymDot                     // `.`
    SymDotDot                  // `..`
    SymDotDotDot               // `...`
    SymLess                    // `<`
    SymLessEqual               // `<=`
    SymLessEqualGreater        // `<=>`
    SymLowerLower              // `<<`
    SymLowerLowerEqual         // `<<=`
    SymGreater                 // `>`
    SymGreaterEqual            // `>=`
    SymGreaterGreater          // `>>`
    SymGreaterGreaterEqual     // `>>=`
    SymAttrStart               // `#[`

    // Keywords.
    KwdMe              // `me`
    KwdUnnamed         // `_`
    KwdIf              // `if`
    KwdElse            // `else`
    KwdFor             // `for`
    KwdWhile           // `while`
    KwdParallel        // `parallel`
    KwdSwitch          // `switch`
    KwdDefer           // `defer`
    KwdScope           // `scope`
    KwdWhere           // `where`
    KwdBreak           // `break`
    KwdFallThrough     // `fallthrough`
    KwdUnreachable     // `unreachable`
    KwdReturn          // `return`
    KwdCase            // `case`
    KwdContinue        // `continue`
    KwdDefault         // `default`
    KwdAnd             // `and`
    KwdOr              // `or`
    KwdOrElse          // `orelse`
    KwdNot             // `not`
    KwdTo              // `to`
    KwdUntil           // `until`
    KwdIn              // `in`
    KwdAs              // `as`
    KwdIs              // `is`
    KwdUsing           // `using`
    KwdWith            // `with`
    KwdCast            // `cast`
    KwdAssume          // `assume`
    KwdTry             // `try`
    KwdCatch           // `catch`
    KwdExpect          // `expect`
    KwdUnwrap          // `unwrap`
    KwdFail            // `fail`
    KwdDiscard         // `discard`
    KwdDestructure     // `destructure`
    KwdMaybe           // `maybe`
    KwdRef             // `ref`
    KwdDeref           // `deref`
    KwdTrue            // `true`
    KwdFalse           // `false`
    KwdNull            // `null`
    KwdPublic          // `public`
    KwdPrivate         // `private`
    KwdInternal        // `internal`
    KwdReadOnly        // `readonly`
    KwdEnum            // `enum`
    KwdStruct          // `struct`
    KwdUnion           // `union`
    KwdImpl            // `impl`
    KwdInterface       // `interface`
    KwdFunc            // `func`
    KwdMtd             // `mtd`
    KwdNamespace       // `namespace`
    KwdAlias           // `alias`
    KwdAttr            // `attr`
    KwdVar             // `var`
    KwdLet             // `let`
    KwdConst           // `const`
    KwdLate            // `late`
    KwdTls             // `tls`
    KwdGroupShared     // `groupshared`
    KwdGlobal          // `global`

    // Native types.
    TypeAny          // `any`
    TypeVoid         // `void`
    TypeRune         // `rune`
    TypeF32          // `f32`
    TypeF64          // `f64`
    TypeS8           // `s8`
    TypeS16          // `s16`
    TypeS32          // `s32`
    TypeS64          // `s64`
    TypeU8           // `u8`
    TypeU16          // `u16`
    TypeU32          // `u32`
    TypeU64          // `u64`
    TypeBool         // `bool`
    TypeString       // `string`
    TypeCString      // `cstring`
    TypeTypeInfo     // `typeinfo`

    // Compiler words.
    CompilerGlobal             // `#global`
    CompilerRun                // `#run`
    CompilerFuncTest           // `#test`
    CompilerFuncInit           // `#init`
    CompilerFuncDrop           // `#drop`
    CompilerFuncMain           // `#main`
    CompilerFuncPreMain        // `#premain`
    CompilerInclude            // `#include`
    CompilerLoad               // `#load`
    CompilerAssert             // `#assert`
    CompilerPrint              // `#print`
    CompilerError              // `#error`
    CompilerWarning            // `#warning`
    CompilerForeignLib         // `#foreignlib`
    CompilerImport             // `#import`
    CompilerInject             // `#inject`
    CompilerStatic             // `#static`
    CompilerCode               // `#code`
    CompilerType               // `#type`
    CompilerUniq0              // `#uniq0`
    CompilerUniq1              // `#uniq1`
    CompilerUniq2              // `#uniq2`
    CompilerUniq3              // `#uniq3`
    CompilerUniq4              // `#uniq4`
    CompilerUniq5              // `#uniq5`
    CompilerUniq6              // `#uniq6`
    CompilerUniq7              // `#uniq7`
    CompilerUniq8              // `#uniq8`
    CompilerUniq9              // `#uniq9`
    CompilerBuildCfg           // `#cfg`
    CompilerCommand            // `#command`
    CompilerOs                 // `#os`
    CompilerArch               // `#arch`
    CompilerCpu                // `#cpu`
    CompilerGpu                // `#gpu`
    CompilerModule             // `#module`
    CompilerFile               // `#file`
    CompilerLine               // `#line`
    CompilerScopeName          // `#scopename`
    CompilerCurLocation        // `#curlocation`
    CompilerCallerLocation     // `#callerlocation`
    CompilerSwcVersion         // `#swcversion`
    CompilerSwcRevision        // `#swcrevision`
    CompilerSwcBuildNum        // `#swcbuildnum`
    CompilerSwagOs             // `#swagos`
    CompilerDefined            // `#defined`
    CompilerOffsetOf           // `#offsetof`
    CompilerAlignOf            // `#alignof`
    CompilerSizeOf             // `#sizeof`
    CompilerTypeOf             // `#typeof`
    CompilerKindOf             // `#kindof`
    CompilerStringOf           // `#stringof`
    CompilerNameOf             // `#nameof`
    CompilerFullNameOf         // `#fullnameof`
    CompilerIsConstExpr        // `#isconstexpr`
    CompilerLocation           // `#location`
    CompilerDeclType           // `#decltype`
    CompilerReturnType         // `#returntype`
    CompilerHasTag             // `#hastag`
    CompilerGetTag             // `#gettag`
    CompilerRunes              // `#runes`
    CompilerSafety             // `#safety`
    CompilerSanity             // `#sanity`

    // Modifiers.
    ModifierPromote      // `#prom`
    ModifierWrap         // `#wrap`
    ModifierNoDrop       // `#nodrop`
    ModifierCopy         // `#copy`
    ModifierMove         // `#move`
    ModifierRelocate     // `#relocate`
    ModifierFwd          // `#fwd`
    ModifierComplete     // `#complete`
    ModifierFail         // `#fail`
    ModifierNoFail       // `#nofail`
    ModifierBit          // `#bit`
    ModifierUnConst      // `#unconst`
    ModifierRaw          // `#raw`
    ModifierSimd         // `#simd`
}

impl TokenKind
{
    #[Swag.Inline]
    {
        // Returns whether the kind is a literal, its suffix excluded.
        mtd isLiteral()->bool => me >= .StringLine and me <= .NumberFloat

        // Returns whether the kind is a punctuation mark or an operator.
        mtd isSymbol()->bool => me >= .SymLiteralSuffixStart and me <= .SymAttrStart

        // Returns whether the kind is a reserved word written without `#`.
        mtd isKeyword()->bool => me >= .KwdMe and me <= .KwdGlobal

        // Returns whether the kind is a control or logic word, from `if` to `is`.
        mtd isLogic()->bool => me >= .KwdIf and me <= .KwdIs

        // Returns whether the kind names a native type.
        mtd isType()->bool => me >= .TypeAny and me <= .TypeTypeInfo

        // Returns whether the kind is a `#` word, user words included and modifiers excluded.
        mtd isCompiler()->bool => me == .SharpIdentifier or (me >= .CompilerGlobal and me <= .CompilerSanity)

        // Returns whether the kind is one of the `#uniq` names.
        mtd isCompilerUniq()->bool => me >= .CompilerUniq0 and me <= .CompilerUniq9

        // Returns whether the kind is a `#` modifier.
        mtd isModifier()->bool => me >= .ModifierPromote and me <= .ModifierSimd
    }

    // Returns the source spelling of a fixed token, or an empty string when the text varies.
    mtd spelling()->string => TokenSpellings.at(me) orelse ""
}

private func buildTokenSpellings()->KindTable!{TokenKind, maybe string, TokenKind.count}
{
    var table: KindTable!{TokenKind, maybe string, TokenKind.count}
    table.set(.SymLiteralSuffixStart, "_")
    table.set(.SymBackSlash, "\\")
    table.set(.SymLeftParen, "(")
    table.set(.SymRightParen, ")")
    table.set(.SymLeftBracket, "[")
    table.set(.SymRightBracket, "]")
    table.set(.SymLeftCurly, "{")
    table.set(.SymRightCurly, "}")
    table.set(.SymSemiColon, ";")
    table.set(.SymComma, ",")
    table.set(.SymAt, "@")
    table.set(.SymQuestion, "?")
    table.set(.SymQuestionDot, "?.")
    table.set(.SymTilde, "~")
    table.set(.SymEqual, "=")
    table.set(.SymEqualEqual, "==")
    table.set(.SymEqualGreater, "=>")
    table.set(.SymColon, ":")
    table.set(.SymBang, "!")
    table.set(.SymBangEqual, "!=")
    table.set(.SymMinus, "-")
    table.set(.SymMinusEqual, "-=")
    table.set(.SymMinusGreater, "->")
    table.set(.SymPlus, "+")
    table.set(.SymPlusEqual, "+=")
    table.set(.SymAsterisk, "*")
    table.set(.SymAsteriskEqual, "*=")
    table.set(.SymSlash, "/")
    table.set(.SymSlashEqual, "/=")
    table.set(.SymAmpersand, "&")
    table.set(.SymAmpersandEqual, "&=")
    table.set(.SymAmpersandAmpersand, "&&")
    table.set(.SymPipe, "|")
    table.set(.SymPipeEqual, "|=")
    table.set(.SymPipePipe, "||")
    table.set(.SymCircumflex, "^")
    table.set(.SymCircumflexEqual, "^=")
    table.set(.SymPercent, "%")
    table.set(.SymPercentEqual, "%=")
    table.set(.SymDot, ".")
    table.set(.SymDotDot, "..")
    table.set(.SymDotDotDot, "...")
    table.set(.SymLess, "<")
    table.set(.SymLessEqual, "<=")
    table.set(.SymLessEqualGreater, "<=>")
    table.set(.SymLowerLower, "<<")
    table.set(.SymLowerLowerEqual, "<<=")
    table.set(.SymGreater, ">")
    table.set(.SymGreaterEqual, ">=")
    table.set(.SymGreaterGreater, ">>")
    table.set(.SymGreaterGreaterEqual, ">>=")
    table.set(.SymAttrStart, "#[")
    table.set(.KwdMe, "me")
    table.set(.KwdUnnamed, "_")
    table.set(.KwdIf, "if")
    table.set(.KwdElse, "else")
    table.set(.KwdFor, "for")
    table.set(.KwdWhile, "while")
    table.set(.KwdParallel, "parallel")
    table.set(.KwdSwitch, "switch")
    table.set(.KwdDefer, "defer")
    table.set(.KwdScope, "scope")
    table.set(.KwdWhere, "where")
    table.set(.KwdBreak, "break")
    table.set(.KwdFallThrough, "fallthrough")
    table.set(.KwdUnreachable, "unreachable")
    table.set(.KwdReturn, "return")
    table.set(.KwdCase, "case")
    table.set(.KwdContinue, "continue")
    table.set(.KwdDefault, "default")
    table.set(.KwdAnd, "and")
    table.set(.KwdOr, "or")
    table.set(.KwdOrElse, "orelse")
    table.set(.KwdNot, "not")
    table.set(.KwdTo, "to")
    table.set(.KwdUntil, "until")
    table.set(.KwdIn, "in")
    table.set(.KwdAs, "as")
    table.set(.KwdIs, "is")
    table.set(.KwdUsing, "using")
    table.set(.KwdWith, "with")
    table.set(.KwdCast, "cast")
    table.set(.KwdAssume, "assume")
    table.set(.KwdTry, "try")
    table.set(.KwdCatch, "catch")
    table.set(.KwdExpect, "expect")
    table.set(.KwdUnwrap, "unwrap")
    table.set(.KwdFail, "fail")
    table.set(.KwdDiscard, "discard")
    table.set(.KwdDestructure, "destructure")
    table.set(.KwdMaybe, "maybe")
    table.set(.KwdRef, "ref")
    table.set(.KwdDeref, "deref")
    table.set(.KwdTrue, "true")
    table.set(.KwdFalse, "false")
    table.set(.KwdNull, "null")
    table.set(.KwdPublic, "public")
    table.set(.KwdPrivate, "private")
    table.set(.KwdInternal, "internal")
    table.set(.KwdReadOnly, "readonly")
    table.set(.KwdEnum, "enum")
    table.set(.KwdStruct, "struct")
    table.set(.KwdUnion, "union")
    table.set(.KwdImpl, "impl")
    table.set(.KwdInterface, "interface")
    table.set(.KwdFunc, "func")
    table.set(.KwdMtd, "mtd")
    table.set(.KwdNamespace, "namespace")
    table.set(.KwdAlias, "alias")
    table.set(.KwdAttr, "attr")
    table.set(.KwdVar, "var")
    table.set(.KwdLet, "let")
    table.set(.KwdConst, "const")
    table.set(.KwdLate, "late")
    table.set(.KwdTls, "tls")
    table.set(.KwdGroupShared, "groupshared")
    table.set(.KwdGlobal, "global")
    table.set(.TypeAny, "any")
    table.set(.TypeVoid, "void")
    table.set(.TypeRune, "rune")
    table.set(.TypeF32, "f32")
    table.set(.TypeF64, "f64")
    table.set(.TypeS8, "s8")
    table.set(.TypeS16, "s16")
    table.set(.TypeS32, "s32")
    table.set(.TypeS64, "s64")
    table.set(.TypeU8, "u8")
    table.set(.TypeU16, "u16")
    table.set(.TypeU32, "u32")
    table.set(.TypeU64, "u64")
    table.set(.TypeBool, "bool")
    table.set(.TypeString, "string")
    table.set(.TypeCString, "cstring")
    table.set(.TypeTypeInfo, "typeinfo")
    table.set(.CompilerGlobal, "#global")
    table.set(.CompilerRun, "#run")
    table.set(.CompilerFuncTest, "#test")
    table.set(.CompilerFuncInit, "#init")
    table.set(.CompilerFuncDrop, "#drop")
    table.set(.CompilerFuncMain, "#main")
    table.set(.CompilerFuncPreMain, "#premain")
    table.set(.CompilerInclude, "#include")
    table.set(.CompilerLoad, "#load")
    table.set(.CompilerAssert, "#assert")
    table.set(.CompilerPrint, "#print")
    table.set(.CompilerError, "#error")
    table.set(.CompilerWarning, "#warning")
    table.set(.CompilerForeignLib, "#foreignlib")
    table.set(.CompilerImport, "#import")
    table.set(.CompilerInject, "#inject")
    table.set(.CompilerStatic, "#static")
    table.set(.CompilerCode, "#code")
    table.set(.CompilerType, "#type")
    table.set(.CompilerUniq0, "#uniq0")
    table.set(.CompilerUniq1, "#uniq1")
    table.set(.CompilerUniq2, "#uniq2")
    table.set(.CompilerUniq3, "#uniq3")
    table.set(.CompilerUniq4, "#uniq4")
    table.set(.CompilerUniq5, "#uniq5")
    table.set(.CompilerUniq6, "#uniq6")
    table.set(.CompilerUniq7, "#uniq7")
    table.set(.CompilerUniq8, "#uniq8")
    table.set(.CompilerUniq9, "#uniq9")
    table.set(.CompilerBuildCfg, "#cfg")
    table.set(.CompilerCommand, "#command")
    table.set(.CompilerOs, "#os")
    table.set(.CompilerArch, "#arch")
    table.set(.CompilerCpu, "#cpu")
    table.set(.CompilerGpu, "#gpu")
    table.set(.CompilerModule, "#module")
    table.set(.CompilerFile, "#file")
    table.set(.CompilerLine, "#line")
    table.set(.CompilerScopeName, "#scopename")
    table.set(.CompilerCurLocation, "#curlocation")
    table.set(.CompilerCallerLocation, "#callerlocation")
    table.set(.CompilerSwcVersion, "#swcversion")
    table.set(.CompilerSwcRevision, "#swcrevision")
    table.set(.CompilerSwcBuildNum, "#swcbuildnum")
    table.set(.CompilerSwagOs, "#swagos")
    table.set(.CompilerDefined, "#defined")
    table.set(.CompilerOffsetOf, "#offsetof")
    table.set(.CompilerAlignOf, "#alignof")
    table.set(.CompilerSizeOf, "#sizeof")
    table.set(.CompilerTypeOf, "#typeof")
    table.set(.CompilerKindOf, "#kindof")
    table.set(.CompilerStringOf, "#stringof")
    table.set(.CompilerNameOf, "#nameof")
    table.set(.CompilerFullNameOf, "#fullnameof")
    table.set(.CompilerIsConstExpr, "#isconstexpr")
    table.set(.CompilerLocation, "#location")
    table.set(.CompilerDeclType, "#decltype")
    table.set(.CompilerReturnType, "#returntype")
    table.set(.CompilerHasTag, "#hastag")
    table.set(.CompilerGetTag, "#gettag")
    table.set(.CompilerRunes, "#runes")
    table.set(.CompilerSafety, "#safety")
    table.set(.CompilerSanity, "#sanity")
    table.set(.ModifierPromote, "#prom")
    table.set(.ModifierWrap, "#wrap")
    table.set(.ModifierNoDrop, "#nodrop")
    table.set(.ModifierCopy, "#copy")
    table.set(.ModifierMove, "#move")
    table.set(.ModifierRelocate, "#relocate")
    table.set(.ModifierFwd, "#fwd")
    table.set(.ModifierComplete, "#complete")
    table.set(.ModifierFail, "#fail")
    table.set(.ModifierNoFail, "#nofail")
    table.set(.ModifierBit, "#bit")
    table.set(.ModifierUnConst, "#unconst")
    table.set(.ModifierRaw, "#raw")
    table.set(.ModifierSimd, "#simd")
    return table
}

private const TokenSpellings: KindTable!{TokenKind, maybe string, TokenKind.count} = #run buildTokenSpellings()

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
        func isLiteral(me)->bool => me >= .StringLine and me <= .NumberFloat

        // Returns whether the kind is a punctuation mark or an operator.
        func isSymbol(me)->bool => me >= .SymLiteralSuffixStart and me <= .SymAttrStart

        // Returns whether the kind is a reserved word written without `#`.
        func isKeyword(me)->bool => me >= .KwdMe and me <= .KwdGlobal

        // Returns whether the kind is a control or logic word, from `if` to `is`.
        func isLogic(me)->bool => me >= .KwdIf and me <= .KwdIs

        // Returns whether the kind names a native type.
        func isType(me)->bool => me >= .TypeAny and me <= .TypeTypeInfo

        // Returns whether the kind is a `#` word, user words included and modifiers excluded.
        func isCompiler(me)->bool => me == .SharpIdentifier or (me >= .CompilerGlobal and me <= .CompilerSanity)

        // Returns whether the kind is one of the `#uniq` names.
        func isCompilerUniq(me)->bool => me >= .CompilerUniq0 and me <= .CompilerUniq9

        // Returns whether the kind is a `#` modifier.
        func isModifier(me)->bool => me >= .ModifierPromote and me <= .ModifierSimd
    }

    // Returns the source spelling of a fixed token, or an empty string when the text varies.
    func spelling(me)->string => TokenSpellings[me] orelse ""
}

private func buildTokenSpellings()->[TokenKind] maybe string
{
    var table: [TokenKind] maybe string
    table[.SymLiteralSuffixStart]  = "_"
    table[.SymBackSlash]           = "\\"
    table[.SymLeftParen]           = "("
    table[.SymRightParen]          = ")"
    table[.SymLeftBracket]         = "["
    table[.SymRightBracket]        = "]"
    table[.SymLeftCurly]           = "{"
    table[.SymRightCurly]          = "}"
    table[.SymSemiColon]           = ";"
    table[.SymComma]               = ","
    table[.SymAt]                  = "@"
    table[.SymQuestion]            = "?"
    table[.SymQuestionDot]         = "?."
    table[.SymTilde]               = "~"
    table[.SymEqual]               = "="
    table[.SymEqualEqual]          = "=="
    table[.SymEqualGreater]        = "=>"
    table[.SymColon]               = ":"
    table[.SymBang]                = "!"
    table[.SymBangEqual]           = "!="
    table[.SymMinus]               = "-"
    table[.SymMinusEqual]          = "-="
    table[.SymMinusGreater]        = "->"
    table[.SymPlus]                = "+"
    table[.SymPlusEqual]           = "+="
    table[.SymAsterisk]            = "*"
    table[.SymAsteriskEqual]       = "*="
    table[.SymSlash]               = "/"
    table[.SymSlashEqual]          = "/="
    table[.SymAmpersand]           = "&"
    table[.SymAmpersandEqual]      = "&="
    table[.SymAmpersandAmpersand]  = "&&"
    table[.SymPipe]                = "|"
    table[.SymPipeEqual]           = "|="
    table[.SymPipePipe]            = "||"
    table[.SymCircumflex]          = "^"
    table[.SymCircumflexEqual]     = "^="
    table[.SymPercent]             = "%"
    table[.SymPercentEqual]        = "%="
    table[.SymDot]                 = "."
    table[.SymDotDot]              = ".."
    table[.SymDotDotDot]           = "..."
    table[.SymLess]                = "<"
    table[.SymLessEqual]           = "<="
    table[.SymLessEqualGreater]    = "<=>"
    table[.SymLowerLower]          = "<<"
    table[.SymLowerLowerEqual]     = "<<="
    table[.SymGreater]             = ">"
    table[.SymGreaterEqual]        = ">="
    table[.SymGreaterGreater]      = ">>"
    table[.SymGreaterGreaterEqual] = ">>="
    table[.SymAttrStart]           = "#["
    table[.KwdMe]                  = "me"
    table[.KwdUnnamed]             = "_"
    table[.KwdIf]                  = "if"
    table[.KwdElse]                = "else"
    table[.KwdFor]                 = "for"
    table[.KwdWhile]               = "while"
    table[.KwdParallel]            = "parallel"
    table[.KwdSwitch]              = "switch"
    table[.KwdDefer]               = "defer"
    table[.KwdScope]               = "scope"
    table[.KwdWhere]               = "where"
    table[.KwdBreak]               = "break"
    table[.KwdFallThrough]         = "fallthrough"
    table[.KwdUnreachable]         = "unreachable"
    table[.KwdReturn]              = "return"
    table[.KwdCase]                = "case"
    table[.KwdContinue]            = "continue"
    table[.KwdDefault]             = "default"
    table[.KwdAnd]                 = "and"
    table[.KwdOr]                  = "or"
    table[.KwdOrElse]              = "orelse"
    table[.KwdNot]                 = "not"
    table[.KwdTo]                  = "to"
    table[.KwdUntil]               = "until"
    table[.KwdIn]                  = "in"
    table[.KwdAs]                  = "as"
    table[.KwdIs]                  = "is"
    table[.KwdUsing]               = "using"
    table[.KwdWith]                = "with"
    table[.KwdCast]                = "cast"
    table[.KwdAssume]              = "assume"
    table[.KwdTry]                 = "try"
    table[.KwdCatch]               = "catch"
    table[.KwdExpect]              = "expect"
    table[.KwdUnwrap]              = "unwrap"
    table[.KwdFail]                = "fail"
    table[.KwdDiscard]             = "discard"
    table[.KwdMaybe]               = "maybe"
    table[.KwdRef]                 = "ref"
    table[.KwdDeref]               = "deref"
    table[.KwdTrue]                = "true"
    table[.KwdFalse]               = "false"
    table[.KwdNull]                = "null"
    table[.KwdPublic]              = "public"
    table[.KwdPrivate]             = "private"
    table[.KwdInternal]            = "internal"
    table[.KwdReadOnly]            = "readonly"
    table[.KwdEnum]                = "enum"
    table[.KwdStruct]              = "struct"
    table[.KwdUnion]               = "union"
    table[.KwdImpl]                = "impl"
    table[.KwdInterface]           = "interface"
    table[.KwdFunc]                = "func"
    table[.KwdMtd]                 = "mtd"
    table[.KwdNamespace]           = "namespace"
    table[.KwdAlias]               = "alias"
    table[.KwdAttr]                = "attr"
    table[.KwdVar]                 = "var"
    table[.KwdLet]                 = "let"
    table[.KwdConst]               = "const"
    table[.KwdLate]                = "late"
    table[.KwdTls]                 = "tls"
    table[.KwdGlobal]              = "global"
    table[.TypeAny]                = "any"
    table[.TypeVoid]               = "void"
    table[.TypeRune]               = "rune"
    table[.TypeF32]                = "f32"
    table[.TypeF64]                = "f64"
    table[.TypeS8]                 = "s8"
    table[.TypeS16]                = "s16"
    table[.TypeS32]                = "s32"
    table[.TypeS64]                = "s64"
    table[.TypeU8]                 = "u8"
    table[.TypeU16]                = "u16"
    table[.TypeU32]                = "u32"
    table[.TypeU64]                = "u64"
    table[.TypeBool]               = "bool"
    table[.TypeString]             = "string"
    table[.TypeCString]            = "cstring"
    table[.TypeTypeInfo]           = "typeinfo"
    table[.CompilerGlobal]         = "#global"
    table[.CompilerRun]            = "#run"
    table[.CompilerFuncTest]       = "#test"
    table[.CompilerFuncInit]       = "#init"
    table[.CompilerFuncDrop]       = "#drop"
    table[.CompilerFuncMain]       = "#main"
    table[.CompilerFuncPreMain]    = "#premain"
    table[.CompilerInclude]        = "#include"
    table[.CompilerLoad]           = "#load"
    table[.CompilerAssert]         = "#assert"
    table[.CompilerPrint]          = "#print"
    table[.CompilerError]          = "#error"
    table[.CompilerWarning]        = "#warning"
    table[.CompilerForeignLib]     = "#foreignlib"
    table[.CompilerImport]         = "#import"
    table[.CompilerInject]         = "#inject"
    table[.CompilerStatic]         = "#static"
    table[.CompilerCode]           = "#code"
    table[.CompilerType]           = "#type"
    table[.CompilerUniq0]          = "#uniq0"
    table[.CompilerUniq1]          = "#uniq1"
    table[.CompilerUniq2]          = "#uniq2"
    table[.CompilerUniq3]          = "#uniq3"
    table[.CompilerUniq4]          = "#uniq4"
    table[.CompilerUniq5]          = "#uniq5"
    table[.CompilerUniq6]          = "#uniq6"
    table[.CompilerUniq7]          = "#uniq7"
    table[.CompilerUniq8]          = "#uniq8"
    table[.CompilerUniq9]          = "#uniq9"
    table[.CompilerBuildCfg]       = "#cfg"
    table[.CompilerCommand]        = "#command"
    table[.CompilerOs]             = "#os"
    table[.CompilerArch]           = "#arch"
    table[.CompilerCpu]            = "#cpu"
    table[.CompilerModule]         = "#module"
    table[.CompilerFile]           = "#file"
    table[.CompilerLine]           = "#line"
    table[.CompilerScopeName]      = "#scopename"
    table[.CompilerCurLocation]    = "#curlocation"
    table[.CompilerCallerLocation] = "#callerlocation"
    table[.CompilerSwcVersion]     = "#swcversion"
    table[.CompilerSwcRevision]    = "#swcrevision"
    table[.CompilerSwcBuildNum]    = "#swcbuildnum"
    table[.CompilerSwagOs]         = "#swagos"
    table[.CompilerDefined]        = "#defined"
    table[.CompilerOffsetOf]       = "#offsetof"
    table[.CompilerAlignOf]        = "#alignof"
    table[.CompilerSizeOf]         = "#sizeof"
    table[.CompilerTypeOf]         = "#typeof"
    table[.CompilerKindOf]         = "#kindof"
    table[.CompilerStringOf]       = "#stringof"
    table[.CompilerNameOf]         = "#nameof"
    table[.CompilerFullNameOf]     = "#fullnameof"
    table[.CompilerIsConstExpr]    = "#isconstexpr"
    table[.CompilerLocation]       = "#location"
    table[.CompilerDeclType]       = "#decltype"
    table[.CompilerReturnType]     = "#returntype"
    table[.CompilerHasTag]         = "#hastag"
    table[.CompilerGetTag]         = "#gettag"
    table[.CompilerRunes]          = "#runes"
    table[.CompilerSafety]         = "#safety"
    table[.CompilerSanity]         = "#sanity"
    table[.ModifierPromote]        = "#prom"
    table[.ModifierWrap]           = "#wrap"
    table[.ModifierNoDrop]         = "#nodrop"
    table[.ModifierCopy]           = "#copy"
    table[.ModifierMove]           = "#move"
    table[.ModifierRelocate]       = "#relocate"
    table[.ModifierFwd]            = "#fwd"
    table[.ModifierComplete]       = "#complete"
    table[.ModifierFail]           = "#fail"
    table[.ModifierNoFail]         = "#nofail"
    table[.ModifierBit]            = "#bit"
    table[.ModifierUnConst]        = "#unconst"
    table[.ModifierRaw]            = "#raw"
    table[.ModifierSimd]           = "#simd"
    return table
}

private const TokenSpellings: [TokenKind] maybe string = #run buildTokenSpellings()

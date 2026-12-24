#global internal
#global namespace Vulkan.Shader.Glsl

using Core

enum TokenKind: u8
{
    EndOfFile

    Identifier     // `value` is the [[NameId]].
    Keyword        // `value` is the `K_` [[Word]].
    TypeName       // `value` is the `T_` [[Word]].

    // Literals. `value` holds the bits of a type of at most 32 bits. For a 64-bit integer, and for a
    // float of any type, it is the index in [[TokenStream.wide]] of 64 bits: a float keeps the
    // correctly rounded `f64` until it becomes a constant, as in glslang.
    IntLiteral
    UIntLiteral
    FloatLiteral
    BoolLiteral
    DoubleLiteral
    Int64Literal
    UInt64Literal
    Int16Literal
    UInt16Literal
    Float16Literal
    StringLiteral     // `value` is the [[NameId]] of the text between the quotes.

    // Punctuation.
    LeftParen
    RightParen
    LeftBracket
    RightBracket
    LeftBrace     // `value` is the index of the matching right brace.
    RightBrace
    Dot
    Comma
    Colon
    Semicolon
    Question
    Tilde
    Bang

    // Binary operators, contiguous.
    Plus
    Minus
    Star
    Slash
    Percent
    LeftShift
    RightShift
    Less
    Greater
    LessEqual
    GreaterEqual
    EqualEqual
    BangEqual
    Ampersand
    Caret
    Pipe
    AndAnd
    XorXor
    OrOr

    // Assignments, contiguous, the compound ones in the order of their operators.
    Equal
    PlusEqual
    MinusEqual
    StarEqual
    SlashEqual
    PercentEqual
    LeftShiftEqual
    RightShiftEqual
    AndEqual
    XorEqual
    OrEqual

    PlusPlus
    MinusMinus

    // Only inside the preprocessor.
    Newline
    Hash
    Paste         // `##`
    Parameter     // `value` is the place of a macro parameter.
    Marker        // End of a macro argument being expanded.
    Unknown       // `value` is a character GLSL has no use for.
}

// What the preprocessor knows of a token.
#[Swag.EnumFlags]
enum TokenFlags: u8
{
    Spaced       // White space precedes it.
    Expanded     // A name that must not expand again.
}

// One token of the preprocessed shader.
struct Token
{
    kind:  TokenKind
    flags: TokenFlags     // Always zero in a [[TokenStream]].
    value: u32
    line:  u32     // Line for diagnostics, after `#line`.
}

const WordCount = cast(u32, Word.Count)
private const WordMaskCount = WordCount / 64 + 1

// A change of extensions between two tokens.
struct ExtensionChange
{
    at:     u32            // The first token after it.
    before: Extensions     // The extensions until there.
}

// From which token on the text belongs to another file, by a `#line`.
struct FileChange
{
    at:   u32        // The first token after it.
    name: NameId     // Zero for the shader itself.
}

// The preprocessed shader: directives are gone, macros are expanded, literals are decoded.
//
// The array ends with an `EndOfFile` token, and the tokens past it that a parser may look at are
// `EndOfFile` too.
struct TokenStream
{
    tokens:     Array!{Token}
    wide:       Array!{u64}     // Bits of the 64-bit integers, and of all floats as `f64`.
    names:      NameTable
    extensions: Extensions     // Those of the end of the text.
    changes:    Array!{ExtensionChange}     // The `#extension` lines that follow the first token.
    version:    u32 = 110
    words:      [WordMaskCount] u64     // One bit per [[Word]] the tokens hold.
    files:      Array!{FileChange}      // The `#line` lines that name a file.
    storage:    PreprocessorStorage

    invariantFrom: u32 = Swag.U32.Max     // The first token after `#pragma STDGL invariant(all)`.
}

impl TokenStream
{
    // Returns the extensions in force at the token `at`.
    mtd const extensionsAt(at: u32)->Extensions
    {
        for ref change in .changes where at < change.at
        {
            return change.before
        }

        return .extensions
    }

    // Returns whether a token spells `word`.
    #[Swag.Inline]
    mtd const uses(word: u32)->bool => .words[word >> 6] & (1_u64 << (word & 63)) != 0
}

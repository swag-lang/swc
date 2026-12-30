#global #[Swag.StrictSafety]
#global public

// States what surrounds a token or how its text is spelled.
#[Swag.EnumFlags]
enum TokenFlags: u8
{
    Zero        = 0x00     // The token touches the previous one and needs no decoding
    BlankBefore = 0x01     // Whitespace or a comment directly precedes the token
    EolBefore   = 0x02     // A line ends between the previous token and this one
    EolInside   = 0x04     // The token itself spans several lines
    Escaped     = 0x08     // The literal holds at least one escape sequence
    Raw         = 0x10     // `#raw` arms the string literal: its backslashes are plain text
}

// Locates one token in its [[Compiler.SourceFile]].
//
// A token holds no text. Eight bytes per token keep eight of them on one cache line.
struct Token
{
    public start:       u32            // Byte offset of the first character
    public shortLength: u16            // Byte length, or [[Compiler.Token.LongLength]]
    public kind:        TokenKind      // What the token is
    public flags:       TokenFlags     // Spacing and spelling facts
}

impl Token
{
    // Marks a token of 65535 bytes or more, whose length lives in the source.
    const LongLength = 0xFFFF_u16
}

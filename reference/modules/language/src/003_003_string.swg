#global #[Swag.StrictSafety]
#global private

/**
# UTF-8 Encoding

Swag uses UTF-8 encoding for strings. A 'string' is a non-owning view with a
data pointer and a byte count. Copying it copies the view, not the text; keep the
backing storage alive for as long as the view is used. String literals have
static storage, while a view into an allocated buffer borrows that buffer.

'.count' measures bytes, not Unicode code points or displayed characters.
Strings may contain embedded zero bytes. The zero-terminated 'cstring' type
and explicit conversions at a C boundary are described in the interoperability
chapter.
*/

/**
# String Comparison

Strings can be compared directly for equality using the '==' operator.
*/
#test
{
    const a = "this is a Chinese character: 是"
    #assert(a == "this is a Chinese character: 是")

    const b = "these are some Cyrillic characters: ӜИ"
    #assert(b == "these are some Cyrillic characters: ӜИ")
}

/**
# The 'rune' Type

A 'rune' represents a Unicode code point and is stored as a 32-bit value,
ensuring it can accommodate any Unicode character.
*/
#test
{
    const a: rune = '是'
    #assert(a == '是')
    #assert(#sizeof(a) == #sizeof(u32))
}

/**
> WARNING:
> String indexing always returns a byte. For ASCII, that byte also represents
> the code point; a multibyte character requires UTF-8 decoding. The standard
> 'core' module provides text-processing utilities in the 'Core' namespace.
*/

/**
# String Indexing

When indexing a string, Swag returns a byte ('u8'), not a 'rune'. This reflects
the underlying UTF-8 encoding.
*/
#test
{
    const a = "this is a Chinese character: 是"

    // Retrieve the first byte ('t')
    const b = a[0]
    #assert(b == 't')
    #assert(#typeof(b) == #typeof(u8))

    // Multibyte UTF-8 affects indexing
    const c = "是X是"
    #assert(c[1] != 'X')
}

/**
# Compile-Time String Building

There is no string concatenation operator: '+' is not defined on 'string', and
runtime text is built with the standard 'core' module ('Core.String',
'Core.ConcatBuffer', 'Core.Format').
At compile time, '#stringof' takes any number of constant parts and writes them
one after the other, each shown the way a constant prints.

> WARNING:
> Every part must be a constant expression. The 'let' bindings below hold a value
> the compiler already folded, not a runtime concatenation; a part that needs a
> runtime value reports that the expression needs a compile-time value.
*/
#test
{
    const a = #stringof("the devil's number is ", 666)
    #assert(a == "the devil's number is 666")

    const b = 666
    let c = #stringof("the devil's number is not ", b + 1, "!")
    Swag.require(c == "the devil's number is not 667!")

    let d = #stringof("there are ", 4, " apples in ", 2 * 2, " baskets")
    Swag.require(d == "there are 4 apples in 4 baskets")
}

/**
# Null Strings

A 'maybe string' can be 'null' and defaults to that absent state. A bare 'string'
is non-null and requires an initializer. The empty literal '""' is a present
string with zero bytes; it is different from an absent string.
*/
#test
{
    var a: maybe string
    Swag.require(a == null)
    a = "not null"
    Swag.require(a != null)
    a = null
    Swag.require(a == null)

    let empty: maybe string = ""
    Swag.require(empty != null)
    Swag.require(empty.count == 0)
    Swag.require((empty orelse "fallback") == "")
}

/**
# Character Literals

Character literals are enclosed in quotes and can represent any Unicode character,
not just ASCII.

> NOTE:
> Apostrophes always delimit character literals. Literal suffixes use an underscore,
> as in `5_s32`, while generic arguments use `!{...}`.
*/
#test
{
    let char0 = 'a'
    let char1 = '我'
    let value = 5_s32     // Type suffix example
    Swag.require(char0 != char1)

    // The same literal, with the blank the lexer ignores.
    let spaced = 5_s32
    #assert(#typeof(spaced) == s32)
    Swag.require(spaced == value)
}

/**
# Default Type of Character Literals

A character literal initially has an adaptable character-literal type. Its context
can select any integer type or 'rune' when the value fits the target type.
*/
#test
{
    scope
    {
        let a: u8   = 'a'
        let b: u16  = 'a'
        let c: u32  = '我'
        let d: u64  = '我'
        let e: rune = '我'
        Swag.require(a == 'a' and b == 'a' and c == '我' and d == '我' and e == '我')
    }

    scope
    {
        let a: s8  = 'a'
        let b: s16 = 'a'
        let c: s32 = '我'
        let d: s64 = '我'
        Swag.require(a == 'a' and b == 'a' and c == '我' and d == '我')
    }
}

/**
# Specifying Character Literal Types

Character literals remain adaptable until their context selects a concrete type. To
select one explicitly, place an unsigned integer type or 'rune' directly after the
closing quote. The literal is already closed by that quote, so it is the quote that
separates the literal from its suffix and the suffix follows it immediately.

```swag
let letter = '0'_u8      // a '_u8'
let space  = ' '_u32     // the literal is a space, the suffix still follows the quote
```
*/
#test
{
    let a = '0'_u8
    Swag.require(a == 48)
    Swag.require(#typeof(a) == u8)

    let b = '1'_u16
    Swag.require(b == 49)
    Swag.require(#typeof(b) == u16)

    let c = '2'_u32
    Swag.require(c == 50)
    Swag.require(#typeof(c) == u32)

    let d = '3'_u64
    Swag.require(d == 51)
    Swag.require(#typeof(d) == u64)

    let e = '4'_rune
    Swag.require(e == 52)
    Swag.require(#typeof(e) == rune)

    // The literal itself can be a space: the closing quote still ends it.
    let f = ' '_u32
    Swag.require(f == 32)
    Swag.require(#typeof(f) == u32)
}

/**
# Escape Sequences

Swag supports escape sequences in strings and character literals to represent
special characters.
*/

/**
An escape sequence starts with a backslash ('\') followed by a specific character.
*/
#test
{
    const a = "this is ASCII code 0x00:   \0"
    const b = "this is ASCII code 0x07:   \a"
    const c = "this is ASCII code 0x08:   \b"
    const d = "this is ASCII code 0x09:   \t"
    const e = "this is ASCII code 0x0A:   \n"
    const f = "this is ASCII code 0x0B:   \v"
    const g = "this is ASCII code 0x0C:   \f"
    const h = "this is ASCII code 0x0D:   \r"
    const i = "this is ASCII code 0x22:   \""
    const j = "this is ASCII code 0x27:   \'"
    const k = "this is ASCII code 0x5C:   \\"
}

/**
# ASCII and Unicode Escape Sequences

In ordinary strings, '\x' takes two hexadecimal digits from '\x00' through
'\x7F' and encodes one ASCII byte. Use '\u' with four digits or '\U' with
eight digits to encode a Unicode code point as UTF-8. For example, '\u00FF'
encodes U+00FF as two bytes in a string. Use a 'u8' array for binary data.

In a character literal, '\x' accepts the full range from '\x00' through '\xFF'.
*/
#test
{
    scope
    {
        const a = "\x26"
        const b = "\u2626"
        const c = "\U00101234"
        #assert(a == "&")
        #assert("\x7F".count == 1)
        #assert("\u00FF" == "ÿ")
        #assert("\u00FF".count == 2)
        #assert('\xFF'_u8 == 255)
    }

    scope
    {
        const d = "\u2F46\u2F46"
        #assert(d == "⽆⽆")

        const e = '\u2F46'
        #assert(e == '⽆')
    }
}

/**
# Raw Strings

A raw string is one where escape sequences are not processed. This is useful when
working with many backslashes or special symbols.

The '#raw' modifier applies to the string literal that follows, so a raw string uses
the ordinary delimiters: '#raw "..."' on one line, and '#raw """..."""' when the text
itself contains a quote. The delimiter is what ends the literal, so a raw string
cannot end with a quote: keep the text going past it, or use an ordinary string with
escapes.
*/
#test
{
    const a = #raw "\u2F46"     // Raw string containing a Unicode escape
    #assert(a != "⽆")
    #assert(a == #raw "\u2F46")
}

/**
Equivalent strings can be written using escape sequences or raw notation.
*/
#test
{
    const a = "\\hello \\world"
    const b = #raw "\hello \world"
    #assert(a == b)
}

/**
# Multiline Strings

A string that spans several lines uses the '"""' delimiters. The opening quotes end their
line, and the closing ones stand alone on theirs. The value is made of the lines between them:

* each line loses the indentation of the closing quotes, and spaces beyond it are kept, which
  is how a nested block keeps its own indentation;
* the line ending after the opening quotes and the one before the closing quotes are not part
  of the value, so a value that ends with a newline has an empty line before the closing quotes.

The column of the opening quotes plays no part: renaming what holds the string changes
nothing. A line that holds only blanks may be indented less. Text on the line of either
delimiter, or a line that does not start with the indentation of the closing quotes, is an
error. Escape sequences are processed.

A '"""' literal that stays on one line holds what is between the quotes, which is convenient
for a text that contains quotes.
*/
#test
{
    const a = """
        this is
        a
          string
        """
    #assert(a == "this is\na\n  string")

    const b = """
        one line, then a newline

        """
    #assert(b == "one line, then a newline\n")

    const c = """say "hi" twice"""
    #assert(c == "say \"hi\" twice")
}

/**
In an ordinary multiline string, ending a line with '\' prevents the following
end-of-line from being included.
*/
#test
{
    const a = """
        this \
        is one \
        line
        """
    #assert(a == "this is one line")
}

/**
# Multiline Raw Strings

A '#raw' string follows the same layout, since re-indentation is layout and not escaping.
It keeps a backslash and the line break after it, because escape sequences are disabled.
*/
#test
{
    const a = #raw """
        C:\temp \
          next
        """
    #assert(a == "C:\\temp \\\n  next")
}

/**
# The '#stringof' and '#nameof' Intrinsics

The '#stringof' intrinsic returns the string representation of a constant
expression at compile time. Given several arguments, it writes their
representations one after the other.
*/
#test
{
    const X = 1
    #assert(#stringof(X) == "1")
    #assert(#stringof(X + 10) == "11")
    #assert(#stringof("x = ", X, ";") == "x = 1;")
}

/**
The '#nameof' intrinsic returns the name of a variable, function, etc., as a string.
*/
#test
{
    const X = 1
    #assert(#nameof(X) == "X")
}

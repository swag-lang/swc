#global #[Swag.StrictSafety]
#global private

using Swag

#[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states"),
    Swag.Trusted("The address shows a value of the type that comes with it: the caller answers for it")]
func checkParseValue(addr: *void, type: typeinfo, text: string) fail { discard try StrConv.parseValue(addr, type, text) }

struct ParseInner
{
    x, y: f32
    w, h: f32
}

struct ParseOuter
{
    rect:   ParseInner
    corner: f32
    keep = true
}

#[Swag.EnumFlags]
enum ParseValueFlags: u32
{
    Read  = 1
    Write = 2
    Exec  = 4
}

// Reading flags replaces the previous value before combining the names in this text.
#test
{
    var flags = ParseValueFlags.Exec
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        discard expect StrConv.parseValue(ref flags, #typeof(ParseValueFlags), "Read | Write")
    }

    Swag.require(flags == ParseValueFlags.Read | ParseValueFlags.Write)

    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        discard expect StrConv.parseValue(ref flags, #typeof(ParseValueFlags), "Read")
    }

    Swag.require(flags == ParseValueFlags.Read)
}

// A struct decodes as a brace-enclosed field list in declaration order, nesting included.
#test
{
    var value: ParseOuter
    var rest:  string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        rest = expect StrConv.parseValue(ref value, #typeof(ParseOuter), "{{1 29 27 27} 13 false} tail")
    }

    Swag.require(value.rect.x == 1)
    Swag.require(value.rect.y == 29)
    Swag.require(value.rect.w == 27)
    Swag.require(value.rect.h == 27)
    Swag.require(value.corner == 13)
    Swag.require(not value.keep)
    Swag.require(Tokenize.eatSpaces(rest) == "tail")
}

// Commas between field values are accepted, and an early '}' keeps the remaining defaults.
#test
{
    var value: ParseOuter
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        discard expect StrConv.parseValue(ref value, #typeof(ParseOuter), "{{1, 2, 3, 4} 5}")
    }

    Swag.require(value.rect.h == 4)
    Swag.require(value.corner == 5)
    Swag.require(value.keep)
}

// A missing opening or closing brace is a decoding error.
#test
{
    var value: ParseOuter
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        requireError(try checkParseValue(ref value, #typeof(ParseOuter), "1 2 3"), Errors.InvalidFormatError)
    }

    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        requireError(try checkParseValue(ref value, #typeof(ParseOuter), "{{1 2 3 4} 5"), Errors.InvalidFormatError)
    }
}

// A struct field parses from a tweak line, which is what theme sheets rely on.
#test
{
    struct TweakRects
    {
        first:  ParseOuter
        second: ParseOuter
    }

    var rects: TweakRects
    var tweak: File.TweakFile
    tweak.registerFolder!{TweakRects}(ref rects)

    discard expect tweak.parse("/TweakRects\nfirst {{1 29 27 27} 0}\nsecond $first\n")
    Swag.require(rects.first.rect.y == 29)
    Swag.require(rects.first.corner == 0)
    Swag.require(rects.second.rect.y == 29)
}

func expectParsedNumber!{T}(text: string, expected: T)
{
    var value: T
    var rest:  string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        rest = expect StrConv.parseValue(ref value, #typeof(T), text)
    }

    Swag.require(value == expected)
    Swag.require(rest == " tail")
}

// Every numeric kind writes its own representation and leaves the trailing text untouched.
#test
{
    expectParsedNumber("-128 tail", Swag.S8.Min)
    expectParsedNumber("-32768 tail", Swag.S16.Min)
    expectParsedNumber("-2147483648 tail", Swag.S32.Min)
    expectParsedNumber("-9223372036854775808 tail", Swag.S64.Min)
    expectParsedNumber("255 tail", Swag.U8.Max)
    expectParsedNumber("65535 tail", Swag.U16.Max)
    expectParsedNumber("4294967295 tail", Swag.U32.Max)
    expectParsedNumber("18446744073709551615 tail", Swag.U64.Max)
    expectParsedNumber("1.25 tail", 1.25_f32)
    expectParsedNumber("-2.5 tail", -2.5_f64)
}

func expectNumericOverflow!{T}(text: string, initial: T)
{
    var value = initial
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        requireError(try checkParseValue(ref value, #typeof(T), text), Errors.OverflowError)
    }

    Swag.require(value == initial)
}

// Failed numeric conversion preserves an already initialized destination.
#test
{
    expectNumericOverflow("128", 7_s8)
    expectNumericOverflow("32768", 7_s16)
    expectNumericOverflow("2147483648", 7_s32)
    expectNumericOverflow("9223372036854775808", 7_s64)
    expectNumericOverflow("256", 7_u8)
    expectNumericOverflow("65536", 7_u16)
    expectNumericOverflow("4294967296", 7_u32)
    expectNumericOverflow("18446744073709551616", 7_u64)
    expectNumericOverflow("1e39", 7_f32)
    expectNumericOverflow("1e309", 7_f64)
}

// Array parsing appends dynamic elements, fills static slots, and stops before a '#'.
#test
{
    var dynamic: Array!{s32}
    dynamic.add(9)
    var dynamicRest: string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        dynamicRest = expect StrConv.parseValue(ref dynamic, #typeof(dynamic), "1 2 3 # palette")
    }

    Swag.require(Slice.equals(dynamic.toSlice(), [9, 1, 2, 3]))
    Swag.require(dynamicRest == "# palette")

    var fixed:     [3] u8
    var fixedRest: string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        fixedRest = expect StrConv.parseValue(ref fixed, #typeof(fixed), "4 5 6 #next")
    }

    Swag.require(Slice.equals(fixed, [4, 5, 6]))
    Swag.require(fixedRest == "#next")

    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        requireError(try StrConv.parseValue(ref fixed, #typeof(fixed), "1 2 3 4"), Errors.InvalidFormatError)
    }
}

// Basic dispatch also parses strings, booleans and a multibyte rune without consuming its suffix.
#test
{
    var text:     String
    var textRest: string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        textRest = expect StrConv.parseValue(ref text, #typeof(String), "\"hello\" tail")
    }

    Swag.require(text == "hello")
    Swag.require(textRest == " tail")

    var enabled = false
    var boolRest: string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        boolRest = expect StrConv.parseValue(ref enabled, #typeof(bool), "True,rest")
    }

    Swag.require(enabled and boolRest == ",rest")

    var character: rune
    var runeRest:  string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        runeRest = expect StrConv.parseValue(ref character, #typeof(rune), "😀tail")
    }

    Swag.require(character == '\U0001F600'_rune)
    Swag.require(runeRest == "tail")
}

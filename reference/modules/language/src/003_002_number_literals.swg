#global #[Swag.StrictSafety]
#global private

/**
# Number Representations

Integers can be written in multiple formats: *decimal*, *hexadecimal*, or *binary*.
These representations allow you to express numbers in the format that best fits
your use case or domain requirements.

Write base prefixes as `0x` and `0b`. Start the integer part of a decimal
literal with its first nonzero digit, or write one zero when that part is zero.
*/
#test
{
    const a: u32 = 123456         // Decimal format
    const b: u32 = 0xFFFF         // Hexadecimal, prefixed with '0x' (represents 65535)
    const c: u32 = 0b00001111     // Binary, prefixed with '0b' (represents 15)

    Swag.require(a == 123456)
    Swag.require(b == 65535)
    Swag.require(c == 15)
}

/**
# Digit Separators

Numeric literals can use the underscore ('_') as a digit separator for better
readability. Separators do not affect the numeric value.
*/
#test
{
    const a: u32 = 123_456         // Decimal with separators
    const b: u32 = 0xF_F_F_F       // Hexadecimal with separators
    const c: u32 = 0b0000_1111     // Binary with separators

    Swag.require(a == 123456)
    Swag.require(b == 65535)
    Swag.require(c == 15)
}

/**
# Default Integer Types

Without a suffix or an imposed type, an integer literal uses the same default type
regardless of whether it is written in decimal, hexadecimal, or binary. Values that fit
in 's32' use 's32'; larger values through 's64' use 's64'; values that do not fit in
's64' use 'u64' when they fit there. A value outside 'u64' is rejected.

A bare literal can still adapt to the type required by its context. A 'const' or 'let'
name has the type inferred by its declaration. Compile-time integer constants can adapt
to an expression's peer type when their value fits. Add a suffix when a specific signed
or unsigned representation matters.
*/
#test
{
    const a = 0xFF
    const b = 255
    const c = 0b11111111
    #assert(#typeof(a) == s32)
    #assert(#typeof(b) == s32)
    #assert(#typeof(c) == s32)

    const d = 0x80000000
    const e = 2147483648
    #assert(#typeof(d) == s64)
    #assert(#typeof(e) == s64)

    const f = 0x8000000000000000
    const g = 9223372036854775808
    #assert(#typeof(f) == u64)
    #assert(#typeof(g) == u64)

    const h = 0x7FFFFFFFFFFFFFFF
    const i = 9223372036854775807
    const j = 0xFFFFFFFFFFFFFFFF
    const k = 18446744073709551615
    #assert(#typeof(h) == s64)
    #assert(#typeof(i) == s64)
    #assert(#typeof(j) == u64)
    #assert(#typeof(k) == u64)
}

/**
# Booleans

A 'bool' type can hold either 'true' or 'false'. Since constants are known at compile
time, you can use '#assert' to verify their values during compilation.
*/
#test
{
    const a = true
    #assert(a == true)
    const b, c = false
    #assert(b == false)
    #assert(c == false)
}

/**
# Floating-Point Values

A decimal point in a numeric literal needs a digit immediately after it. Write
`1.0` for a value with a decimal point and use lowercase `e` for an exponent,
as in `2.0e3`. A dot followed by a name
starts member access, as in `1.limit(2)`.
*/
#test
{
    let a = 1.5
    Swag.require(a == 1.5)
    #assert(#typeof(a) == f32)     // This value fits exactly in 'f32'

    let b = 0.11
    Swag.require(b == 0.11)
    #assert(#typeof(b) == f64)

    let c = 15e2
    Swag.require(c == 15e2)     // Equivalent to 1500

    let d = 15e+2
    Swag.require(d == 15e2)

    let e = -1e-1
    Swag.require(e == -0.1)

    func limit(value, ceiling: s32)->s32 => value < ceiling ? value : ceiling
    Swag.require(1.limit(2) == 1)
    Swag.require(2.0e3 == 2000.0)
}

/**
# Default Floating-Point Type

Without a suffix or an imposed type, a floating-point literal becomes 'f32' when its
parsed value can be represented in 'f32' without further rounding, and 'f64' otherwise.
For example, '1.5' infers 'f32', while '0.1' infers 'f64'. This differs from C and C++,
where an unsuffixed floating-point literal has type 'double'.

Use a type annotation or a suffix when the width matters. An explicit 'f32' accepts
rounding to that width; an explicit 'f64' keeps that width even for an exact small value.
*/
#test
{
    let a = 1.5
    Swag.require(a == 1.5)
    #assert(#typeof(a) == f32)
    #assert(#typeof(a) != f64)

    let b = 0.1
    #assert(#typeof(b) == f64)

    let c = 16777216.0
    let d = 16777217.0
    #assert(#typeof(c) == f32)
    #assert(#typeof(d) == f64)

    let rounded: f32 = 0.1
    #assert(#typeof(rounded) == f32)
}

/**
# Literal Suffix

You can specify the type of a literal explicitly by adding a **suffix** to it. This
is useful when a specific type is required, such as 'f64' or '_u8'.
*/
#test
{
    let a = 1.5_f64     // Explicitly declare 'a' as 'f64'
    Swag.require(a == 1.5)
    Swag.require(a == 1.5_f64)
    #assert(#typeof(a) == f64)

    let b = 10_u8     // Declare 'b' as '_u8'
    Swag.require(b == 10)
    #assert(#typeof(b) == u8)

    let c = 1_u32     // Explicitly typed as 'u32'
    #assert(#typeof(c) == u32)
}

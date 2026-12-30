#global #[Swag.StrictSafety]
#global private

/**
# Signed Integers

Swag provides various signed integer types: 's8', 's16', 's32', and 's64'.
These types represent signed integers with different bit widths, allowing both
positive and negative values within their respective ranges. Each type is designed
for efficient integer operations at varying levels of precision.
*/
#test
{
    let a: s8  = -1     // 8-bit signed integer, range: -128 to 127
    let b: s16 = -2     // 16-bit signed integer, range: -32,768 to 32,767
    let c: s32 = -3     // 32-bit signed integer, range: -2^31 to 2^31-1
    let d: s64 = -4     // 64-bit signed integer, range: -2^63 to 2^63-1

    Swag.require(a == -1)
    Swag.require(b == -2)
    Swag.require(c == -3)
    Swag.require(d == -4)

    Swag.require(#sizeof(a) == 1)     // 'a' is an 's8' → 1 byte
    Swag.require(#sizeof(b) == 2)     // 'b' is an 's16' → 2 bytes
    Swag.require(#sizeof(c) == 4)     // 'c' is an 's32' → 4 bytes
    Swag.require(#sizeof(d) == 8)     // 'd' is an 's64' → 8 bytes
}

/**
# Unsigned Integers

Swag also supports unsigned integer types: 'u8', '_u16', '_u32', and '_u64'.
These types can only represent non-negative values, making them ideal for
counting, indexing, and other operations where negative numbers are not applicable.
*/
#test
{
    let a: u8  = 1     // 8-bit unsigned integer, range: 0 to 255
    let b: u16 = 2     // 16-bit unsigned integer, range: 0 to 65,535
    let c: u32 = 3     // 32-bit unsigned integer, range: 0 to 2^32-1
    let d: u64 = 4     // 64-bit unsigned integer, range: 0 to 2^64-1

    Swag.require(a == 1)
    Swag.require(b == 2)
    Swag.require(c == 3)
    Swag.require(d == 4)

    Swag.require(#sizeof(a) == 1)     // 'a' is a '_u8' → 1 byte
    Swag.require(#sizeof(b) == 2)     // 'b' is a '_u16' → 2 bytes
    Swag.require(#sizeof(c) == 4)     // 'c' is a '_u32' → 4 bytes
    Swag.require(#sizeof(d) == 8)     // 'd' is a '_u64' → 8 bytes
}

/**
# Floating-Point Types

Swag supports floating-point types 'f32' and 'f64'. These represent single-
and double-precision floating-point numbers, suitable for calculations requiring
fractional values or higher precision.
*/
#test
{
    let a: f32 = 3.14        // 32-bit float (single precision)
    let b: f64 = 3.14159     // 64-bit float (double precision)

    Swag.require(a == 3.14)
    Swag.require(b == 3.14159)

    Swag.require(#sizeof(a) == 4)     // 'a' is an 'f32' → 4 bytes
    Swag.require(#sizeof(b) == 8)     // 'b' is an 'f64' → 8 bytes
}

/**
# Boolean Type

The boolean type 'bool' represents logical true or false values. In Swag,
a boolean occupies 1 byte of memory.
*/
#test
{
    let a: bool = true
    let b: bool = false

    Swag.require(a == true)
    Swag.require(b == false)

    Swag.require(#sizeof(a) == 1)     // 'bool' → 1 byte
    Swag.require(#sizeof(b) == 1)
}

/**
# String Type

The 'string' type represents text. Strings in Swag are UTF-8 encoded and stored
as two 64-bit values: one for the data pointer and one for the length in bytes.
This structure ensures efficient text manipulation and full Unicode compatibility.
*/
#test
{
    let a: string = "string 是"     // UTF-8 encoded string

    Swag.require(a == "string 是")
    Swag.require(#sizeof(a) == 2 * #sizeof(maybe *void))     // Pointer + length
}

/**
# Rune Type

The 'rune' type represents a 32-bit Unicode code point. It stores a single
Unicode character and is ideal for per-character text operations across languages.
*/
#test
{
    let a: rune = '是'     // Single Unicode code point

    Swag.require(a == '是')
    Swag.require(#sizeof(a) == 4)     // 'rune' → 4 bytes (32 bits)
}

/**
# Type Reflection

Swag supports **type reflection** at both **compile time** and **runtime**.
This allows inspection and manipulation of types dynamically, enabling powerful
and introspective programming techniques.

Further details about type reflection are explored in later sections.
*/

/**
# Type Creation with '#decltype'

Use '#decltype' to name the type of an existing expression in a type position.
The result is determined at compile time; it does not change a variable's type
at runtime. It can also materialize a type from compile-time type information,
as shown in the reflection chapter.
*/
#test
{
    let a = 0     // Type of 'a' inferred as 's32'
    let b: #decltype(a) = 1     // 'b' declared with same type as 'a'

    Swag.require(#typeof(a) == #typeof(b))
    Swag.require(#typeof(a) == s32)

    #assert(#typeof(a) == #typeof(b))
    #assert(#typeof(a) == s32)
}

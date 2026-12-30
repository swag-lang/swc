#global #[Swag.StrictSafety]
#global private

/**
# Arithmetic Operators

Arithmetic operators perform basic mathematical operations such as addition,
subtraction, multiplication, division, and modulus (remainder).

They apply to integers and floating-point numbers, except modulus, which needs integers on both
sides.
*/
#test
{
    var x: s32 = 10

    // Addition
    x = x + 1

    // Subtraction
    x = x - 1

    // Multiplication
    x = x * 2

    // Division
    x = x / 2

    // Modulus
    x = x % 2
}

/**
# Bitwise Operators

Bitwise operators manipulate individual bits of integral types. They include
bitwise AND, OR, XOR, and bit shifting.
*/
#test
{
    var x: s32 = 10

    x = x ^ 2                     // XOR
    x = x & 0b0000_0001_s32       // AND
    x = x | cast(s32, 0b0001)     // OR
    x = x << 1                    // Shift left
    x = x >> 1                    // Shift right
}

/**
## Shift Semantics

The result of 'value << count' or 'value >> count' has exactly the type and bit
width of 'value'. The count is an independent integer operand: it keeps its own
width and signedness and is never narrowed to the value's type.

A left shift discards bits that leave the value's width. This truncation is the
ordinary meaning of '<<' and is not an overflow, even when overflow safety is
enabled. A right shift fills with zero for an unsigned value and copies the sign
bit for a signed value.

A shift amount is valid when it is not negative and below the value's bit width.
A constant amount outside that range is an error at compile time. A runtime
amount outside it panics when overflow safety is enabled, and produces an
unspecified value otherwise: the shift is then the processor's own instruction,
which is what makes it as cheap as in C. '#wrap' is accepted on a shift for
source compatibility, but it changes nothing, because ordinary left shift
already truncates discarded bits.
*/
#test
{
    let count: u64 = 7

    Swag.require(0x81_u8 << 1 == 0x02_u8)
    Swag.require(0x81_u8 << count == 0x80_u8)
    Swag.require(0x81_u8 >> count == 0x01_u8)
    Swag.require(-128_s8 >> count == -1_s8)
    #assert(#typeof(1_u8 << count) == u8)
}

/**
# Assignment Operators

Assignment operators perform an operation and immediately assign the result to
the left operand, creating concise expressions.
*/
#test
{
    var x: s32 = 10

    x += 1
    x -= 1
    x *= 2
    x /= 2
    x %= 2
    x ^= 2
    x |= 0b0001
    x &= 0b0001
    x <<= 1
    x >>= 1
}

/**
# Unary Operators

Unary operators operate on a single operand. These include logical NOT, bitwise
NOT, and negation. Logical NOT is the keyword 'not', beside 'and' and 'or'; a
prefix '!' is rejected. Use 'unwrap value' to extract a non-null value, or a
postfix asserted access such as 'value!.field', 'buffer![index]', or 'handler!()'.
'ref value' takes an address and 'deref pointer' reads or writes through one; '&' is
the binary bit-AND only, and a prefix '&' or an empty '[]' after an expression is rejected.
*/
#test
{
    var x = true
    var y = 0b0000_0001_u8
    var z = 1

    x = not x     // Logical NOT
    y = ~y        // Bitwise NOT
    z = -z        // Negation

    Swag.require(z == -1)
    Swag.require(x == false)
    Swag.require(y == 0b1111_1110)
}

/**
# Comparison Operators

Comparison operators compare two values and return a boolean result. They include
equality, inequality, and relational comparisons.
*/
#test
{
    scope
    {
        var a = false
        a = 1 == 1 ? true : false
        a = 1 != 1 ? true : false
        a = 1 <= 1 ? true : false
        a = 1 >= 1 ? true : false
        a = 1 < 1 ? true : false
        a = 1 > 1 ? true : false
    }

    scope
    {
        let x = 5
        let y = 10
        Swag.require(x == 5)
        Swag.require(x != y)
        Swag.require(x <= 5)
        Swag.require(x < y)
        Swag.require(x >= 5)
        Swag.require(x > 0)
    }
}

/**
# Struct Comparison

'==' on a struct compares it member by member, and each member compares the way its own type
does. A 'string' or a slice member therefore compares the content it views rather than the
view itself, and a member owning an 'opEquals' has that method called.

The compiler compares the bytes in one go whenever every member gives the same answer its bytes
give, as with integer, pointer and enum members. Float members use numeric equality: positive
and negative zero compare equal, and a NaN compares unequal, including to itself. This also
applies to float arrays and nested aggregates. It compares the bytes the
members occupy and no others: the padding a layout inserts between them is not a member, so two
values whose every member is equal are equal whatever those bytes hold. A union is the exception
and compares all of its storage, because its members share it and there is no member-wise answer
to give.

Declare an 'opEquals' to decide the comparison yourself, or ask for a generated one with
'#[Swag.Operators(opEquals)]'. Declaring one against *another* type — a struct that answers
'count == "text"' — adds that comparison beside the built-in one rather than replacing it, so two
values of the struct still compare the way they did.
*/

struct Tolerance
{
    value: s32
}

impl Tolerance
{
    // Two readings one unit apart count as the same reading.
    mtd const opEquals(other: Tolerance)->bool
    {
        return .value == other.value or .value + 1 == other.value or .value == other.value + 1
    }
}

struct Measure
{
    reading: Tolerance
    label:   s32
}

#test
{
    let a = Measure{reading: {value: 10}, label: 7}
    let b = Measure{reading: {value: 11}, label: 7}
    let c = Measure{reading: {value: 10}, label: 8}

    Swag.require(a.reading == b.reading)     // the member decides these readings are equal
    Swag.require(a == b)     // so the two measures are equal too
    Swag.require(a != c)     // 'label' still compares as the number it is
}

/**
# Array Comparison

An array compares element by element, and each element compares the way its own type does, so an
array and its elements never disagree. An array of 'string' compares the text its elements view,
and an array whose element owns an 'opEquals' has that method called once per element. Elements
with nothing of their own to say — numbers, pointers, enums — are still compared as one
contiguous run of bytes. A struct member that is an array follows the same rule.

A slice compares the elements it views in the same way, after the two counts: a slice over
an array never disagrees with that array.
*/

#test
{
    var readings: [2] Tolerance = [{value: 10}, {value: 20}]
    var nearby:   [2] Tolerance = [{value: 11}, {value: 21}]
    var distant:  [2] Tolerance = [{value: 11}, {value: 30}]

    Swag.require(readings == nearby)     // every element decides it is the same reading
    Swag.require(readings != distant)

    let readingView: [..] const Tolerance = readings
    let nearbyView:  [..] const Tolerance = nearby
    Swag.require(readingView == nearbyView)
    Swag.require(readingView != nearbyView[0 to 0])
}

/**
# Logical Operators

Logical operators evaluate expressions and return a boolean result. Swag uses
'and', 'or' and 'not' instead of '&&', '||' and prefix '!' from C/C++.

Both short-circuit: 'and' evaluates its right operand only when the left is
true, and 'or' evaluates it only when the left is false. This lets the first
operand guard an access in the second, including a nullable pointer access.
*/
#test
{
    var a = false
    a = (1 > 10) and (10 < 1)
    a = (1 > 10) or (10 < 1)
}

/**
# Ternary Operator

The ternary operator tests an expression and returns one of two values depending
on whether the condition is true or false. Only the selected branch is evaluated.

An identifier can touch the `?`, as in `ready? a : b`. If the true branch starts with a
dot, leave a space between the `?` and the dot because `?.` is an optional access operator.

Syntax:
`A = Condition ? B : C`
*/
#test
{
    let x = true ? 1 : 666
    Swag.require(x == 1)

    let y = (x == 52) ? 1 : 666
    Swag.require(y == 666)
}

/**
# Spaceship Operator

The '<=>' operator returns -1, 0, or 1 depending on whether the left operand is
less than, equal to, or greater than the right operand. The result type is 's32'.

```swag
A <=> B == -1 if A < B
A <=> B ==  0 if A == B
A <=> B ==  1 if A > B
```

*/
#test
{
    scope
    {
        let a = -1.5 <=> 2.31
        #assert(#typeof(a) == s32)
        Swag.require(a == -1)

        Swag.require((-10 <=> 10) == -1)
        Swag.require((10 <=> -10) == 1)
        Swag.require((10 <=> 10) == 0)
    }

    scope
    {
        let x1 = 10 <=> 20
        Swag.require(x1 == -1)

        let x2 = 20 <=> 10
        Swag.require(x2 == 1)

        let x3 = 20 <=> 20
        Swag.require(x3 == 0)
    }
}

/**

# Null-Coalescing Operator

The 'orelse' operator returns the left-hand expression when it is present, and
the right-hand one when it is null. It substitutes a **missing** value, never a
zero one. A non-null fallback makes the result non-null even when the left operand
was nullable; a nullable fallback can still produce null. When narrowing the left
operand gives exactly the fallback's underlying type, the result retains the
fallback's strict alias, if it has one.

Write 'value orelse return', 'value orelse break', 'value orelse continue',
or 'value orelse fail error' to leave instead of substituting a value. The
left operand is evaluated once. Its successful result is non-null and any
binding that receives it is initialized only on that path. An exit runs the
same cleanup as the corresponding statement.

A 'return' can give a value to the enclosing function. 'break to Name' exits
a named scope, and 'fail' requires a context that can handle the error.

In 'catch operation() orelse fallback', the fallback handles an error. To also
replace a successful null, put the null-coalescing operator after the parenthesized
'catch' expression.
*/
#test
{
    var a: maybe string = "string1"
    let b = "string2"

    var c = a orelse b
    Swag.require(c == "string1")
    #assert(#typeof(c) == string)     // the result drops '?'

    a = null
    c = a orelse b
    Swag.require(c == "string2")
}

/**
The left operand must therefore be of a type that can carry null: a pointer,
'string', 'cstring', a slice, an interface, or a function. A type that can never
be null is rejected, because 'orelse' would have nothing to substitute:

```swag
let count = 0
let n = count orelse 10     // error: 's32' can never be null
```

To substitute a **zero**, ask that question explicitly. It is a different test,
and the ternary already expresses it:
*/
#test
{
    let count = 0
    let n     = count != 0 ? count : 10
    Swag.require(n == 10)
}

/**
> NOTE:
> For a pointer-like operand the test is on the POINTER, not on emptiness. An
> empty 'string' is present, so it is returned as-is; only a null one falls back.
*/
#test
{
    var empty = ""
    Swag.require((empty orelse "fallback") == "")

    var missing: maybe string = null
    Swag.require((missing orelse "fallback") == "fallback")
}

func coalescingLength(text: maybe string)->u64
{
    let present = text orelse return 0
    return present.count
}

#test
{
    Swag.require(coalescingLength("ready") == 5)
    Swag.require(coalescingLength(null) == 0)
}

/**

# Type Promotion

Unlike C, Swag does not automatically promote small integer types (8-bit or
16-bit) to 32 bits. When operands differ in type, promotion follows the wider
type when both have the same signedness. For mixed signed and unsigned operands,
Swag chooses a signed type that can represent both complete value ranges. For example,
's8 + u8' is computed as 's16', and 's32 + u32' as 's64'. If no builtin integer type
can represent both ranges, such as 's32 + u64', the expression is rejected. Relational
operators use the same promotion, so negative signed values compare as negative values.
Compound assignments keep their destination type, and a compile-time integer RHS must fit
that type before the update.
*/
#test
{
    #assert(#typeof(0_u8 + 1_u8) == u8)
    #assert(#typeof(0_u8 + 1_u16) == u16)
    #assert(#typeof(0_u8 + 1_u32) == u32)
    #assert(#typeof(0_u8 + 1_u64) == u64)
    #assert(#typeof(0_u8 + 1_s8) == s16)
    #assert(#typeof(0_u8 + 1_s16) == s16)
    #assert(#typeof(0_u8 + 1_s32) == s32)
    #assert(#typeof(0_u8 + 1_s64) == s64)
    #assert(#typeof(0_u8 + 1_f32) == f32)
    #assert(#typeof(0_u8 + 1_f64) == f64)
    #assert(#typeof(0_s8 + 1_u16) == s32)
    #assert(#typeof(0_s16 + 1_u8) == s16)
    #assert(#typeof(0_s32 + 1_u32) == s64)
    #assert(#typeof(0_s64 + 1_u32) == s64)
    #assert(#typeof(0xF0) == #typeof(240))
    #assert(#typeof(0b11110000) == #typeof(240))
    #assert((-2_s8 + 1_u8) == -1_s16)
    #assert((-2_s8 < 1_u8) == true)
}

/**
To prevent overflow during small integer operations, you can apply the '#prom'
modifier to promote operands to at least 32 bits before the operation.
*/
#test
{
    #assert(#typeof(255_u8 + #prom 1_u8) == u32)
    #assert(255_u8 + #prom 1_u8 == 256)
}

/**

# Membership Tests

'value in (a, b, low to high)' checks whether the value equals a listed item or lies inside
one of the ranges. 'not in' gives the opposite result. The subject is evaluated once.
The parenthesized list has one or more items. Each value and range bound is a compile-time
constant in the subject's type, so an enum member can use a leading dot. A tagged union
compares its tag. Use 'is' or a tagged union 'case' to bind a matching value.

A range ending in 'to high' includes 'high'. A range ending in 'until high' excludes it.
Either form can omit the lower bound. This syntax tests a finite list written in the program.
Use a collection's lookup operation to test membership in a runtime collection.

The membership operators bind after arithmetic and bitwise operators, and before 'and'
and 'or'. Like the other comparisons, they need parentheses when the result is compared.
*/

enum Signal
{
    Stop
    Yield
    Go
}

func mustPause(signal: Signal)->bool => signal in (.Stop, .Yield)

#test
{
    Swag.require(mustPause(.Yield) and not mustPause(.Go))
    #assert(3 + 4 in (0, 2 to 7, 9 until 12))
    #assert(12 not in (0, 2 to 7, 9 until 12))
    #assert(-2 in (until 0))
}

/**

# Operator Precedence

Precedence runs from tightest (top) to loosest (bottom). Operators listed on the
same line share a level.

```swag
unwrap ref deref not ~ - +    (prefix)
* / %
+ -
>> <<
&
^
|
<=> < <= > >= is is not in not in
== !=
and
or
orelse  ? :
```

The prefix operators bind tighter than every binary operator, so '-a * b' parses as
'(-a) * b'.

When two operators share the same precedence level, they group from left to
right. This describes parsing, not a general promise about operand evaluation
order. The loosest level, 'orelse' and the ternary, groups to the right.

Unlike C, the bitwise operators '& ^ |' all bind **tighter** than the comparison
operators. This makes 'flags & Mask == 0' parse as '(flags & Mask) == 0', which is
almost always the intent, so the classic C footgun is avoided by design.

### Forms That Need Parentheses

Some forms follow the table but read as something else. The compiler rejects them,
and its message gives the parentheses that keep the reading of the table:

| Rejected | Write | Or |
| --- | --- | --- |
| 'not a == b' | '(not a) == b' | 'not (a == b)' |
| 'a orelse b > 5' | 'a orelse (b > 5)' | '(a orelse b) > 5' |
| 'a == b == c' | '(a == b) == c' | 'a == b and b == c' |
| '1 << a + 1' | '1 << (a + 1)' | '(1 << a) + 1' |

- 'not' cannot be the left operand of a comparison, of 'is', or of an arithmetic or bit
  operator. It needs no parentheses beside 'and' and 'or', or on the right side.
- The fallback of 'orelse', also after 'catch', cannot be a comparison, 'and', 'or' or a
  ternary.
- A comparison, including a type or membership test, needs parentheses as the operand of another comparison.
- `value is not T` means `not (value is T)`. A negated test cannot bind a name with `as`.
- A shift or a bit operator cannot take an arithmetic operation as an operand. Shifts and
  bit operators mix with each other as the table says.
*/
#test
{
    Swag.require(10 + 2 * 3 == 16)
    Swag.require((10 + 2) * 3 == 36)
    Swag.require((5 + 3 < 10 - 2) == false)
    Swag.require((false and false or true) == true)
    Swag.require((10 & 2 << 1) == 0)
    Swag.require(((10 & 2) << 1) == 4)

    // '^' binds tighter than '|': parses as 1 | (2 ^ 3) == 1 | 1 == 1.
    Swag.require((1 | 2 ^ 3) == 1)

    // Bitwise binds tighter than comparison: parses as (2 & 3) == 2.
    // Under the C ordering this would be 2 & (3 == 2) and would not even compile.
    Swag.require(2 & 3 == 2)

    // A comparison is compared again only between parentheses.
    Swag.require((1 < 2) == true)
    Swag.require((1 <=> 2) == -1)
    let boxed: const any = 42_s32
    Swag.require(boxed is not string)
    Swag.require((boxed is not s32) == false)

    // Shifts and arithmetic mix only between parentheses.
    Swag.require(1 << (2 + 1) == 8)
    Swag.require((1 << 2) + 1 == 5)

    // Prefix operators bind tighter than any binary operator.
    Swag.require((not false) == true)
    Swag.require(-2 * 3 == -6)
    Swag.require(~0_u8 == 255)

    // 'orelse' and the ternary sit at the loosest level and group to the right.
    let a: maybe string = null
    Swag.require((a orelse (false ? "x" : "y")) == "y")
}

/**
# Operand Order

The operands of an operator are read from left to right. The value on the left is read before
the code on the right runs, so a call on the right that changes a variable does not change what
the left side already gave. The arguments of a call and the elements of a literal follow the
same order.

- An operator that writes, such as '+=', computes its right side first, then reads and writes
  its target.
- A struct goes to its operator by address, as the receiver of a method. It is not copied, so
  the operator sees what the right side changed in it.
- 'and', 'or', 'orelse' and the ternary only run the side that they need, after their first
  operand.
*/
#test
{
    var total = 1

    let addTo = func|ref total|(value: s32)->s32
    {
        total += value
        return value
    }

    // 'total' is read before the call changes it.
    Swag.require(total + addTo(10) == 11)
    Swag.require(total == 11)

    // The call runs first, then 'total' is read.
    Swag.require(addTo(10) + total == 31)

    // The right side runs before the target is read: 21 + 5 + 5.
    total += addTo(5)
    Swag.require(total == 31)
}

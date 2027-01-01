#global private
#global #[Swag.StrictSafety]

/**
# Explicit Cast with 'cast'

Write 'cast(type, value)' to convert a value to the specified type.
Every explicit cast names its destination, including in a context that already
supplies a type.
*/
#test
{
    let x = 1.0     // Defaults to 'f32'
    #assert(#typeof(x) == f32)

    let y = cast(s32, x)     // Explicit cast to 's32'
    #assert(#typeof(y) == s32)
    Swag.require(y == 1)
}

/**
## Casts to Closed Enums

An ordinary enum can only be constructed from a compile-time value that matches one
of its declared members. Runtime values cannot be cast to an ordinary enum, including
with `try cast`; this keeps invalid discriminants out of enum values.
Use an enum marked `#[Swag.EnumFlags]` when runtime bit combinations are intended.
An enum marked `#[Swag.Incomplete]` may also carry values outside its declared members.
*/

enum CastSeverity: s32
{
    Low  = 1
    High = 4
}

#[Swag.EnumFlags]
enum CastPermission: u32
{
    Read
    Write
}

#test
{
    let severity:    CastSeverity   = cast(CastSeverity, 4_s32)
    let permissions: CastPermission = cast(CastPermission, 3_u32)
    Swag.require(severity == .High)
    Swag.require(permissions == (CastPermission.Read | CastPermission.Write))
}

/**
# Interface Conversion
`cast(IFoo, value)` produces an 'IFoo' interface value when the source type
implements that interface. The compiler establishes this conversion statically.
Pass a pointer when borrowing an existing object. A type alias for an interface
works as the target too.
*/

interface ICount
{
    mtd count()->s32
}

struct Counter { value: s32 }

impl ICount for Counter
{
    mtd count()->s32 => .value
}

#test
{
    var counter = Counter{42}
    let view    = cast(ICount, ref counter)
    Swag.require(view.count() == 42)
    #assert(#typeof(view) == ICount)
}

/**
# Dynamic Casts

The conversion stays `cast(Type, value)`. Its prefix states how to handle a
validity condition that the compiler cannot establish statically:

- `try cast(*T, value)` checks compatibility and propagates a conversion error.
- `expect cast(*T, value)` checks compatibility and panics on failure in every build configuration.
- `assume cast(*T, value)` asserts an invariant established by the caller. The '.Assume'
  safety flag checks the assertion; disabling that safety removes the check.

An ordinary dynamic cast needs one of these policies, or a surrounding `catch`.
A numeric conversion or a statically known conversion to an embedded parent does
not gain a dynamic type lookup. An assumed downcast along a known by-value `using`
path needs only its fixed address adjustment when '.Assume' safety is disabled.
Other representations can still require work to locate their borrowed view.

The destination also states the presence contract. `*T` requires a present value;
`maybe *T` accepts null. There is no separate trailing `!` to add to the operand.
When only nullability changes, the checked conversion tests presence without a
dynamic type lookup. An assumed presence conversion follows `.Assume` safety.

Use `catch cast(maybe *T, value) orelse null` when a failed conversion should produce
null. A handler or fallback reads the conversion error through the name `as e` gives it.

These forms apply to `any`, interfaces, and pointers to dynamic structs. A plain
struct pointer can expose a concrete enclosing type only when its struct is marked
`#[Swag.DynCast]`, or inherits that capability through a by-value `using` field.
The attribute adds a compiler-managed metadata pointer to object storage; pointers
to the object retain their ordinary size. A pointer-valued `using` field does not
make its pointee part of the enclosing object's storage.

Use `value is T` for a boolean compatibility test, or `if value is T as name`
to test and borrow the matching value without constructing a conversion error.
Expression `as` is not a conversion operator; it introduces a binding in a type
pattern or a caught error.
*/

#[Swag.DynCast]
struct CastNode { id: s32 }

struct CastButton
{
    using node: CastNode
    label:      string = "Apply"
}

#test
{
    var button: CastButton
    let node:   *CastNode = ref button
    let found = catch cast(maybe *CastButton, node) orelse null
    if found != null
    {
        Swag.require(found.label == "Apply")
    }

    Swag.require(found != null)
    Swag.require(assume cast(*CastButton, node) == ref button)
    Swag.require(expect cast(*CastButton, node) == ref button)
}

/**
## Testing and Using the Same Result

A type pattern tests compatibility and gives the branch a non-null borrowed view.
`if value is T as name` borrows a `*T`, or an interface view when `T` is an interface.
Constness follows the source. The source is evaluated once; the name belongs only
to the successful branch and its optional `where` guard. A false guard continues
to `else if` or `else`. No pattern copies the object or extends its lifetime.

Prefer `is` when the purpose is selecting a branch by type. Use a checked cast
when failure belongs to the operation's error contract, and `assume cast` when
the caller already guarantees compatibility.
*/
#test
{
    var counter = Counter{42}
    let view    = cast(ICount, ref counter)
    if view is Counter as found
    {
        Swag.require(found.value == 42)
    }

    switch view
    {
    case Counter as found where found.value > 0: Swag.require(found == ref counter)
    default: Swag.require(false)
    }
}

/**
## Leaving Early on Another Type

A pattern binding lives only in its branch. When a function returns early for the other
types, bind with `catch cast(maybe *T, value) orelse null`. The early return narrows the name to
`*T` for the rest of the function.
*/
func countOf(view: ICount)->s32
{
    let counter = catch cast(maybe *Counter, view) orelse null
    if not counter
    {
        return -1
    }

    return counter.value
}

#test
{
    var counter = Counter{42}
    Swag.require(countOf(cast(ICount, ref counter)) == 42)
}

/**
## Values Stored in `any`

`try cast(*T, boxed)` borrows mutable storage of type `T`; use
`try cast(*const T, boxed)` when the stored value may be constant-backed. A
literal or constant value cannot provide a mutable pointer. A stored pointer can
also expose the object it points to, subject to that pointer's constness. A
mismatching type raises a conversion error in either case.

`assume cast(T, boxed)` extracts a value when its type is an invariant. For a
pointer or interface destination, it produces the corresponding borrowed view.
Neither mode extends the lifetime of the boxed value or its pointee.
*/
#test
{
    var boxed: any = 42_s32
    if boxed is s32 as value
    {
        Swag.require(deref value == 42)
    }

    Swag.require(not (boxed is s64))
    Swag.require(assume cast (s32, boxed) == 42)
}

/**
## Compile-Time Compatibility

`Source is Target` tests whether `Source` exposes a view of type `Target` and
returns a boolean. This relation also works in generic `when` constraints.
Exact type equality remains `Source == Target`.

Write `where Source is Target` for a generic compatibility constraint.
The same relation applies when the source is a `typeinfo` value evaluated at runtime.
Numeric widening does not establish type compatibility: `s32` and `s64` are
different dynamic types. Non-strict aliases are transparent; strict aliases and
enumerations retain their identity.
*/
#assert(Counter is ICount)
#assert(not (s32 is ICount))
#assert(not (s32 is s64))

func supportsCounterType(source: typeinfo)->bool
{
    return source is ICount
}

/**
## Targets Chosen at Runtime

Both `value is target` and explicit dynamic casts accept a 'typeinfo' target,
including a function result. With a type-information operand, a successful cast
returns the source descriptor. With a value operand, it borrows a value of the
requested type and returns an 'any'. The target must be a descriptor emitted
by the compiler; constructing or copying a descriptor does not create a type.

The value result borrows its source and can also refer to an interface view in
the current function. It does not allocate and must not escape that function.
`assume cast` checks compatibility when the `Swag.SafetyWhat.Assume` safety is
enabled, like every other `assume`. `try` and `expect` keep their checks even when
that safety is disabled.
*/
func supportsRuntimeType(target, source: typeinfo)->bool
{
    return source is target
}

#test
{
    Swag.require(supportsRuntimeType(ICount, Counter))
    Swag.require(not supportsRuntimeType(ICount, s32))
    Swag.require(supportsCounterType(Counter))
    Swag.require(not supportsCounterType(s32))

    var value = 42_s32
    let target: typeinfo = s32
    let view  = expect cast(target, ref value)
    if view is s32 as number
    {
        Swag.require(deref number == 42)
    }

    Swag.require(view != null)
}

/**
# Explicit Casts in Typed Contexts

The destination in a cast determines the conversion before the result is
passed to a function. Casting a float to 's32' drops its fractional part.
*/
func checkIntegerArgument(value: s32)
{
    Swag.require(value == 1)
}

#test
{
    checkIntegerArgument(cast(s32, 1.4))
}

/**
Write the destination in a cast used to initialize a structure field or array
element.
*/
struct CastCount { value: u16 }

#test
{
    var count:  u64     = 42
    let field           = CastCount{value: cast(u16, count)}
    let values: [2] u16 = [cast(u16, count), cast(u16, count)]
    Swag.require(field.value == 42)
    Swag.require(values == [42_u16, 42_u16])
}

/**
## Casts Between Structures

Two declared structures are two types, even when their fields are the same: a place is not a
speed, and the number of a texture is not the one of a buffer. When their fields have the same
types at the same places, 'cast' copies one into the other.
*/
struct CastPlace { x, y: f32 }
struct CastSpeed { x, y: f32 }

#test
{
    let speed = CastSpeed{1, 2}
    let place = cast(CastPlace, speed)
    Swag.require(place.x == 1 and place.y == 2)
}

/**
A literal and a structure without a name have no meaning of their own, so they need no cast.
*/
#test
{
    let place: CastPlace   = {x: 1, y: 2}
    let pair:  struct {x, y: f32} = place
    Swag.require(pair.x == 1 and pair.y == 2)
}

/**
# Bit Cast

The '#bit' cast mode performs a **bit-level reinterpretation** of a value’s
type without altering its underlying bit pattern. Source and destination types
must have the same size.
*/
#test
{
    let x: f32 = 1.0
    let y: u32 = cast #bit (u32, x)
    Swag.require(y == 0x3F800000)     // 1.0 in IEEE 754 format

    #assert(cast #bit (u32, 1.0) == 0x3F800000)
    #assert(cast #bit (f32, 0x3F800000) == 1.0)
}

/**
Bitcasting also allows reinterpreting an integer’s bit pattern as a floating-point
value, or vice versa.
*/
#test
{
    let rawBits: u32 = 0x40490FDB
    let pi:      f32 = cast #bit (f32, rawBits)
    Swag.require(pi == 3.1415927)

    let backToBits: u32 = cast #bit (u32, pi)
    Swag.require(backToBits == 0x40490FDB)
}

/**
# Implicit Casts

Swag supports **implicit casts**, automatically converting between compatible
types when no data loss or precision loss can occur. These conversions happen
without requiring an explicit 'cast' statement.
*/

/**
## Implicit Cast Rules

1. **Widening conversions** — Allowed when converting from smaller to larger
   types, such as 's8' → 's16' or 'f32' → 'f64'.
2. **Sign preservation** — Implicit signed/unsigned conversions occur only if
   the value fits in the destination type.
3. **No narrowing conversions** — Conversions that could lose precision or range
   require an explicit cast.
*/
#test
{
    let x: s16 = 1_s8
    let y: s32 = 1_s16
    let z: s64 = 1_s32
    Swag.require(x == 1 and y == 1 and z == 1)

    let a: u16 = 255_u8
    let b: u32 = 65535_u16
    let c: u64 = 4294967295_u32
    Swag.require(a == 255 and b == 65535 and c == 4294967295)

    let d: f64 = 1.23_f32
    Swag.require(d > 1.22 and d < 1.24)
}

/**
# Disallowed Implicit Casts

Swag forbids implicit casts that may lose data or precision. In such cases, an
explicit cast is required. The '#wrap' cast mode can be used to
acknowledge potential data loss.
*/
#test
{
    // Explicit cast from 's16' to 's8' required
    let z0: s16 = 256
    let z1: s8  = cast #wrap (s8, z0)
    Swag.require(z1 == 0)

    // Explicit cast from 'u16' to 's16' required
    let u_val: u16 = 65535
    let s_val: s16 = cast #wrap (s16, u_val)
    Swag.require(s_val == -1)

    // Explicit cast from 'f64' to 'f32' required
    let large_float:   f64 = 1.23456789012345611111
    let smaller_float: f32 = cast(f32, large_float)
    Swag.require(smaller_float > 1.23 and smaller_float < 1.24)
}

/**
# Casting Between Pointers and Integers

An address is an integer, so one explicit cast crosses in either direction. Towards a
pointer, any integer type that fits in an address is accepted, and a narrower one is
zero-extended; an enum crosses through its underlying type. Towards an integer, the
destination has to be able to hold an address: 'u64' and 's64' do, and a narrower type
is refused rather than silently losing the high half of the address.
*/
enum CastPointerTag: u64
{
    First  = 7
    Second = 9
}

#test
{
    var storage: [16] u8
    let base = storage.buffer

    let address = cast(u64, base)
    Swag.require(cast([*] u8, address) == base)
    Swag.require(cast(s64, base) == cast(s64, address))

    #[Swag.Trusted("These synthetic addresses are compared only and are never dereferenced")]
    {
        // A narrower integer needs no second step towards a pointer.
        Swag.require(cast(*void, 0xBEEF_u16) == cast(*void, 0xBEEF_u64))
        Swag.require(cast(*void, CastPointerTag.First) == cast(*void, 7_u64))
        Swag.require(cast(CastPointerTag, cast(*void, 9_u64)) == CastPointerTag.Second)
    }

    // 'cast(u32, base)' is refused. Widen the address first, then narrow that value with
    // '#wrap' to say that dropping its high half is intended.
    Swag.require(cast #wrap (u32, address) == cast #wrap (u32, cast(u64, base)))
}

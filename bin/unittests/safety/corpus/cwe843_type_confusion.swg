#global private

using Swag
using Corpus

// -----------------------------------------------------------------------------
// CWE-843 - Access of resource using incompatible type
//
// Storage is read as a type it does not hold. The read is in bounds for the type it claims
// and out of bounds for the object that is really there, which is why this class turns a
// small object into a large one and an integer into a pointer.
//
// Swag: 'any', interfaces and dynamic structs carry their concrete type. A mismatched
// 'assume cast' conversion panics under '.Assume'; 'catch cast' can return null.
// A checked downcast needs explicit error handling. Deliberate reinterpretation
// through '*void', and reading a union member that was not written, remain unchecked.
// -----------------------------------------------------------------------------

#[Swag.DynCast]
struct Small
{
    a: s32
}

struct Large
{
    a, b, c, d: s64
}

union Bits
{
    number:  u64
    pointer: maybe *s32
}

// --- Faults ---

// The dynamic form: 'any' carries its type and the extraction is checked. The value arrives
// as a parameter so the concrete type is only known through the box.
#[Swag.Safety(.Assume, true)]
func extractWrongTypeFromAny(boxed: any)->s32
{
    return assume cast(s32, boxed)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run extractWrongTypeFromAny("text")
}

// Rejected at the cast, before a read can overrun the smaller object.
func readSmallAsLarge()->s64
{
    var small: Small
    let wide = cast(*Large, ref small)     // swc-expected-error {{sema_err_fallible_cast_requires_handler}}
    return wide.d
}

// The rule is about the type relationship, not just the destination's size.
func readLargeAsSmall(large: *Large)->*Small
{
    return cast(*Small, large)     // swc-expected-error {{sema_err_fallible_cast_requires_handler}}
}

// GAP compiler.safety.033 - '*void' explicitly bypasses that relationship. Observe the
// address only: dereferencing this result as Large would really overrun Small.
func reinterpretSmallAddress()->bool
{
    var small: Small
    let wide = cast(*Large, cast(*void, ref small))
    return cast(*void, wide) == cast(*void, ref small)
}

#test
{
    Swag.require(reinterpretSmallAddress())
}

// GAP compiler.safety.033 - reading the union member that was not written turns an integer
// into a pointer with no cast at all: the widest route on the unsafe surface, and the one
// that needs no ceremony whatsoever. See language.design.055 for the tagged form that would
// remove it rather than gate it. Left commented because it really does forge a pointer.
//
// func forgePointerThroughUnion()->s32
// {
//     var bits: Bits
//     bits.number = 0x4142434445
//     return bits.pointer![]     // dereferences an address that was never an address
// }

// --- Sound ---

struct Derived
{
    using small: Small
    extra:       s32
}

func relatedPointerRoundTrip()->s32
{
    var derived: Derived
    derived.extra = 17
    let base      = cast(*Small, ref derived)
    let recovered = assume cast(*Derived, base)
    return recovered.extra
}

// The matching extraction is what the guard lets through.
#[Swag.Safety(.Assume, true)]
func extractRightTypeFromAny(boxed: any)->s32
{
    return assume cast(s32, boxed)
}

// The nullable result supports a type test without asserting success.
func tryAnyType()->bool
{
    var value      = 42_s32
    let boxed: any = Swag.makeAny(ref value, s32)
    return boxed is s32
}

// Reading the union member that WAS written is the defined use, and must stay silent.
func readWrittenUnionMember()->u64
{
    var bits: Bits
    bits.number = 0x4142434445
    return bits.number
}

#test
{
    Swag.require(extractRightTypeFromAny(42_s32) == 42)
    Swag.require(tryAnyType())
    Swag.require(readWrittenUnionMember() == 0x4142434445)
    Swag.require(relatedPointerRoundTrip() == 17)
}

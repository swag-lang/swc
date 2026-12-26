#global #[Swag.StrictSafety]
#global #[Swag.Safety(.BoundCheck, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
#global private
using Core

// Strict code cannot turn off a test on which the memory depends: a mistake would then be silent. This is the same in each configuration, also
// in one that makes no test. Trusted code answers for the tests that it leaves out, and so for those of the inline functions that it calls.

#[Swag.Safety(.BoundCheck, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func writesPast(items: [..] u64, index: u64)
{
    items[index] = 0
}

#[Swag.Inline]
func first(items: [..] const u64)->u64 => items[0]

// Wrong: the function that is called loses its test too.
func callsInline(items: [..] const u64)->u64
{
    #[Swag.Safety(.BoundCheck, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
    {
        return first(items)
    }
}

// Wrong: one of them is enough.
func turnsOffTwo(items: [..] u64, index: u64)
{
    #[Swag.Safety(.Overflow | .BoundCheck, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
    items[index + 1] = 0
}

const IsTested = false

// Wrong: the value is not read here, so that it can be false.
#[Swag.Safety(.BoundCheck, IsTested)]     // swc-expected-error {{strict_err_untrusted_operation}}
func byName(items: [..] const u64, index: u64)->u64 => items[index]

#[Swag.Safety(.All, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
struct Reader
{
    count: u64
}

#[Swag.Safety(.DynCast, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func dynCast() {}

#[Swag.Safety(.Switch, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func switches() {}

#[Swag.Safety(.Bool, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func bools() {}

#[Swag.Safety(.Unreachable, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func unreachables() {}

#[Swag.Safety(.Null, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func nulls() {}

#[Swag.Safety(.Memory, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func memories() {}

#[Swag.Safety(.Expect, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func expects() {}

#[Swag.Safety(.Lifecycle, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func lifecycles() {}

#[Swag.Safety(.Assume, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func assumes() {}

#[Swag.Safety(.ValueBorrow, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func borrows() {}

// Right: a number is wrong, and no address.
#[Swag.Safety(.Overflow | .Math | .NaN | .Assert, false)]
func mix(seed: u64)->u64 => (seed ^ seed >> 30) * 0xBF58476D1CE4E5B9

// Right: more tests than the configuration.
#[Swag.Safety(.All, true)]
func readsTested(items: [..] const u64, index: u64)->u64 => items[index]

// Right: the block says why.
func readsTrusted(items: [..] const u64, index: u64)->u64
{
    if index < items.count
    {
        #[Swag.Trusted("'index' was tested above"), Swag.Safety(.BoundCheck, false)]
        return items[index]
    }

    return 0
}

// Right: the order of the attributes says nothing.
#[Swag.Safety(.BoundCheck, false), Swag.Trusted("Each call gives an index of the slice")]
func readsKnown(items: [..] const u64, index: u64)->u64 => items[index]

#[Swag.Trusted("Each call gives an index of the slice")]
func readsInside(items: [..] const u64, index: u64)->u64
{
    #[Swag.Safety(.All, false)]
    {
        return items[index]
    }
}

// A generic is judged by its instances.
#[Swag.Safety(.BoundCheck, false)]     // swc-expected-error {{strict_err_untrusted_operation}}
func ofType!{T}(items: [..] const T, index: u64)->T => items[index]

func readsNumber(items: [..] const u32, index: u64)->u32 => ofType(items, index)

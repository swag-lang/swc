#global #[Swag.StrictSafety]
#global private
using Core

// A function that only exchanges what its two parameters point to changes nothing for a caller that cannot tell the two places apart, such
// as two elements of one slice at unknown positions. Elsewhere its call is read as any other one.

struct Item
{
    bytes: Array!{u8}
    label: maybe string
}

func exchange!{T}(x, y: *T)
    where x keeps y
    where y keeps x
    where drops T
{
    var tmp = #relocate deref x
    deref x = #relocate deref y
    deref y = #relocate tmp
}

// Right: two elements of one slice, whichever they are.
internal func inSlice(values: [..] Item, i, j: u64)
{
    exchange(ref values[i], ref values[j])
}

// Right: and in a loop, as a sort does.
internal func reverse(values: [..] Item)
{
    var i = 0_u64
    var j = values.count
    while i + 1 < j
    {
        j -= 1
        exchange(ref values[i], ref values[j])
        i += 1
    }
}

// Wrong: two objects of the caller, which each keep what they show.
internal func between(a, b: *Item)
{
    exchange(a, b)     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
}

// Wrong: two fields that the checker tells apart are not one place.
struct Pair
{
    left, right: Item
}

internal func fields(pair: *Pair)
{
    exchange(ref pair.left, ref pair.right)     // swc-expected-error {{strict_err_ended_view}} {{strict_err_escaping_view}} {{strict_err_shared_argument}}
}

// Wrong: a view of what an element owns still ends with it, whichever element has it after the exchange.
internal func stale(values: *Array!{Item}, i, j: u64)->u8
    where ends values
{
    let view = values.toSlice()[i].bytes.toSlice()
    let all  = values.toSlice()
    exchange(ref all[i], ref all[j])
    values.toSlice()[j].bytes.add(1)
    return view[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: this one releases a value, and is judged as any function.
func overwrite!{T}(x, y: *T)
    where x keeps y
    where drops T
{
    var tmp = #relocate deref y     // swc-expected-error {{strict_err_ended_view}}
    deref x = #relocate tmp
}

internal func lose(values: [..] Item, i, j: u64)
{
    overwrite(ref values[i], ref values[j])     // swc-expected-error {{strict_err_ended_view}} {{strict_err_escaping_view}} {{strict_err_shared_argument}}
}

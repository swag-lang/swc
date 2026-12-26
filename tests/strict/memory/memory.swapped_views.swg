#global #[Swag.StrictSafety]
#global private
using Core

// Right: two elements of a list change places, and each one still shows what it did. An address of the characters of a text does not
// show the place of the text itself.

func swap!{T}(left, right: *T)
    where left keeps right
    where right keeps left
{
    let value = deref left
    deref left  = deref right
    deref right = value
}

public func swapsNumbers(values: [..] u32)
{
    swap(ref values[0], ref values[1])
}

public func swapsTexts(values: [..] string)
    where values keeps values
{
    swap(ref values[0], ref values[1])
}

public func leavesAnAddress(values: [..] string, kept: *Array!{*string})
    where ends kept
{
    kept.add(ref values[0])     // swc-expected-error {{strict_err_missing_clause}}
}

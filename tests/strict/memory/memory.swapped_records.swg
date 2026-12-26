#global #[Swag.StrictSafety]
#global private
using Core

// Right: the text of a record does not show the small number that is beside it: only trusted code makes a text from the address of one
// number. So nothing of a record goes to the other with its text.

struct Item
{
    #[Swag.View]
    text: string
    kind: u8
}

func swap!{T}(left, right: *T)
    where left keeps right
    where right keeps left
{
    let value = deref left
    deref left  = deref right
    deref right = value
}

public func swapsItems(values: [..] Item)
    where values keeps values
{
    swap(ref values[0], ref values[1])
}

struct Inline
{
    #[Swag.View]
    text:  string
    bytes: [16] u8
}

// The bytes of a field can be the ones of a text.
public func swapsInline(values: [..] Inline)
    where values keeps values
{
    swap(ref values[0], ref values[1])     // swc-expected-error {{strict_err_escaping_view}}
}

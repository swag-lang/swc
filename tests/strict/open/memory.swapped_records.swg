#global #[Swag.StrictSafety]
#global private
using Core

// Right: the text of a record does not show the small number that is beside it. A number of 8 bits has the type of what a text shows, so
// that the exchange seems to leave the address of one record in the other.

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
{
    swap(ref values[0], ref values[1])
}

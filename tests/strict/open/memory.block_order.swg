#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a call that changes a list can change the order of its elements, and says nothing of it. The caller still tells
// them apart through a slice that it took before.

struct Record
{
    #[Swag.View]
    text: string
}

internal func swaps(list: *Array!{Record})
{
    #[Swag.Trusted("The list has two elements")]
    {
        let buffer = unwrap list.buffer
        let first  = buffer[0]
        buffer[0] = buffer[1]
        buffer[1] = first
    }
}

func readsOther()->u8
{
    var name = String.from("name")
    var list: Array!{Record}
    list.add({text: ""})
    list.add({text: ""})
    let shown = list.toSlice()
    shown[0].text = name.toString()
    swaps(ref list)
    name = String.from("other")
    return shown[1].text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the function leaves the list alone.
func readsSame()->u8
{
    var name = String.from("name")
    var list: Array!{Record}
    list.add({text: ""})
    list.add({text: "a"})
    let shown = list.toSlice()
    shown[0].text = name.toString()
    name = String.from("other")
    return shown[1].text[0]
}

#global #[Swag.StrictSafety]
#global private
using Core

// A `defer` runs after the returned value was read: a text that it ends leaves the function with nothing behind it.

struct Box
{
    name:  String
    items: Array!{u32}
}

func givesAText(box: *Box)->string
    where result from box
    where ends box.name
{
    defer box.name.clear()
    return box.name.toString()     // swc-expected-error {{strict_err_ended_view}}
}

func givesAVariable(box: *Box)->string
    where result from box
    where ends box.name
{
    let text = box.name.toString()
    defer box.name.clear()
    return text     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the count is a copy.
func givesACount(box: *Box)->u64
    where ends box.name
{
    defer box.name.clear()
    return box.name.toString().count
}

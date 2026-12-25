#global #[Swag.StrictSafety]
using Core

// A place of the caller whose content was moved out has another value when the function ends.

struct Thing
{
    value: u32
}

struct Entry
{
    owner: Own!{Thing}
    size:  u64
}

struct Model
{
    all: Array!{Entry}
}

func exchange!{T}(left, right: *T)
    where left keeps right
    where right keeps left
    where drops T
{
    let value = #move deref left
    deref left  = #move deref right
    deref right = #move value
}

// Wrong: the element stays, and the caller finds nothing in it.
func takenFromAnElement(model: *Model, index: u64)->Own!{Thing}
    where ends model.all
{
    let result = #move model.all[index].owner     // swc-expected-error {{strict_err_moved_value}}
    return result
}

// Right: the element has another owner.
func exchanged(model: *Model, index: u64)->Own!{Thing}
    where ends model.all
{
    var result = Own!{Thing}.create(Thing{1})
    exchange(ref model.all[index].owner, ref result)
    return result
}

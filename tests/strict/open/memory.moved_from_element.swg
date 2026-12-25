#global #[Swag.StrictSafety]
using Core

// Wrong refusal: the owner that leaves an element keeps its object, and the variable that takes it is good.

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

func takenFromAnElement(model: *Model, index: u64)->Own!{Thing}
    where ends model.all
{
    let result = #move model.all[index].owner
    return result
}

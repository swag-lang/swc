#global #[Swag.StrictSafety]
#global public
using Core

// A flag that says whether the value left is what the block at the end reads.

struct EmptyError
{
    count: u32
}

struct Box
{
    items: Array!{u32}
    owner: Own!{u32}
}

impl Box
{
    mtd close()
        where ends .items
    {
        .items.clear()
    }
}

func check(count: u32) fail
{
    if count == 0
    {
        fail EmptyError{count}
    }
}

// Right: the flag is true where the value leaves, so that nothing closes it after.
func make(count: u32)->Box fail
{
    var result: Box
    var isDone = false
    defer
    {
        if not isDone
        {
            result.close()
        }
    }

    try check(count)
    result.items.add(count)
    isDone = true
    return result
}

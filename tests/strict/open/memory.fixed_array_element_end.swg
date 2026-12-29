#global #[Swag.StrictSafety]
#global private
using Core

// A clause that ends a field covers the elements of the fixed array that this field is.

struct Grid
{
    lists: [4] Array!{u32}
}

impl Grid
{
    // Right: the list that ends is one of 'lists', whatever its index.
    mtd clearAt(index: u64)
        where ends .lists
    {
        .lists[index].clear()
    }
}

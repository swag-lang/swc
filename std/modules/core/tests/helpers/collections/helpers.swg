#global #[Swag.StrictSafety]
#global namespace CoreTests

using Swag

func assertIntList(values: *List!{s32}, expected: [..] const s32)->bool
{
    if values.count != expected.count
    {
        return false
    }

    var idx: u64 = 0
    for value in deref values
    {
        if value != expected[idx]
        {
            return false
        }

        idx += 1
    }

    return true
}

var g_ApDropCount: AtomicValue!{s32}

struct ApTracked
{
    id: s32 = 0
}

impl ApTracked
{
    mtd opDrop()
    {
        discard g_ApDropCount.add(1)
    }

    // The drop counts releases rather than owning one, so the type keeps its copy: an
    // element that states no copy takes the copy away from the array that holds it.
    mtd opPostCopy() {}
}

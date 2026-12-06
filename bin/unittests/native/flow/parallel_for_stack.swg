#global private

func nestedParallelStack(depth: u64)->u64
{
    var location = 0_u64
    parallel for |ref location, depth| 1
    {
        if depth == 0
        {
            location = cast(u64, ref location)
        }
        else
        {
            location = nestedParallelStack(depth - 1)
        }
    }
    return location
}

// Seventeen serial partitions must not each reserve the full worker array. Address differences
// measure native stack use without dereferencing returned addresses or asserting a duration.
#test
{
    if Swag.jit()
    {
        return
    }

    var marker   = 0_u64
    let anchor   = cast(u64, ref marker)
    let leaf     = nestedParallelStack(16)
    let distance = anchor > leaf ? anchor - leaf : leaf - anchor
    Swag.require(distance < 64 * 1024)
}

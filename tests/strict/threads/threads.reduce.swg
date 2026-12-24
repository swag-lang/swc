#global #[Swag.StrictSafety]
#global private
using Core

// Each partition has its own part of a reduction. A read of this part is an error in any source: `sema_err_reduction_read`.

func sharesTheSum(values: [..] const u32)->u64
{
    var sum = 0_u64
    parallel for |values, ref sum| index in values.count
    {
        sum += values[index]     // swc-expected-error {{strict_err_shared_write}}
    }

    return sum
}

func readInAChild(values: [..] const u32)->u64 fail
{
    var sum = 0_u64
    var group: Swag.TaskGroup
    group.spawn(func|ref sum|() { sum = 1; })
    parallel for |values, reduce sum with +| index in values.count     // swc-expected-error {{strict_err_shared_write}}
    {
        sum += values[index]
    }

    try group.join()
    return sum
}

// Right.
func sums(values: [..] const u32)->u64
{
    var sum = 0_u64
    parallel for |values, reduce sum with +| index in values.count
    {
        sum += values[index]
    }

    return sum
}

// Right.
func marks(values: [..] const u32, result: *u32)
{
    var some = deref result
    parallel for |values, reduce some with | | index in values.count
    {
        some |= values[index]
    }

    deref result = some
}

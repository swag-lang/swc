#global #[Swag.StrictSafety]
#global private
using Core

// Each partition has its own part of a reduction.

func sums(values: [..] const u32)->u64
{
    var sum = 0_u64
    parallel for |values, reduce sum with +| index in values.count
    {
        sum += values[index]
    }

    return sum
}

func readsItsPart(values: [..] const u32)->u64
{
    var sum = 0_u64
    parallel for |values, reduce sum with +| index in values.count
    {
        sum += values[index] + (sum & 1)     // swc-expected-error {{strict_err_shared_write}}
    }

    return sum
}

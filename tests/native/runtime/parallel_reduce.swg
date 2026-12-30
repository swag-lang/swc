#global private

// The parts of a reduction are joined at the end of each partition.

#test
{
    var sum = 5_u64
    parallel for |reduce sum with +| index in 100_000
    {
        sum += index
    }

    Swag.require(sum == 5 + 100_000 * 99_999 / 2)
}

#test
{
    var all  = 0xFF_u8
    var some = 0_u32
    var odd  = 0_s64
    parallel for |reduce all with &, reduce some with |, reduce odd with ^| index in 64
    {
        all  &= cast #wrap (u8, ~(index & 2))
        some |= cast(u32, 1) << cast(u32, index % 32)
        odd  ^= cast(s64, index)
    }

    Swag.require(all == 0xFD and some == Swag.U32.Max and odd == 0)
}

// A loop without a turn changes nothing.
#test
{
    var sum  = 3_u32
    var mask = 9_s16
    parallel for |reduce sum with +, reduce mask with &| 0
    {
        sum  += 1
        mask &= 1
    }

    Swag.require(sum == 3 and mask == 9)
}

// `reduce` is a name anywhere else.
#test
{
    let reduce = 2_u64
    var values: [4] u64
    parallel for |ref values, reduce| index in 4
    {
        values[index] = reduce
    }

    Swag.require(values[3] == 2)
}

func mayFail(index: u64) fail
{
    if index == 1000
    {
        fail Swag.BaseError{"stop"}
    }
}

#test
{
    var sum = 0_u64
    expect parallel for |reduce sum with +| index in 500
    {
        try mayFail(index)
        sum += 1
    }

    Swag.require(sum == 500)
}

// A racing partition cannot replace a better result. Repeated extrema and empty
// partitions exercise the two identities without relying on the scheduler's grain.
#test
{
    var lo = Swag.U32.Max
    var hi = 0_u32
    parallel for |reduce lo with min, reduce hi with max| i in 200_003
    {
        let value = cast(u32, i % 100_001) + 37
        lo = Swag.min(lo, value)
        hi = Swag.max(hi, value)
    }

    Swag.require(lo == 37 and hi == 100_037)
    parallel for |reduce lo with min, reduce hi with max| i in 0
    {
        lo = Swag.min(lo, cast(u32, i))
        hi = Swag.max(hi, Swag.U32.Max)
    }

    parallel for |reduce lo with min, reduce hi with max| i in 123
    {
        let value = cast(u32, i) + 90
        lo = Swag.min(lo, value)
        hi = Swag.max(hi, value)
    }

    Swag.require(lo == 37 and hi == 100_037)
}

#test
{
    var lo = Swag.U32.Max
    var hi = 0_u32
    parallel for |reduce lo with min, reduce hi with max| i in 1
    {
        lo = Swag.min(lo, Swag.U32.Max)
        hi = Swag.max(hi, cast(u32, i))
    }

    Swag.require(lo == Swag.U32.Max and hi == 0)
    catch parallel for |reduce lo with min, reduce hi with max| i in 1
    {
        lo = Swag.min(lo, cast(u32, i))
        hi = Swag.max(hi, Swag.U32.Max)
        fail Swag.BaseError{"stop"}
    }
        as error { Swag.require(error is Swag.BaseError) }

    Swag.require(lo == Swag.U32.Max and hi == 0)
}

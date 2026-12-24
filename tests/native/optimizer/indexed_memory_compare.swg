#global private

// A compare of an indexed element against a constant or a register reads the element in the
// compare itself. Each width is checked on matching and mismatching elements, with a
// displacement, and with an immediate that only fits sign-extended.

#[Swag.NoInline]
func countClear(flags: [*] const u8, count: u64)->u64
{
    var total = 0_u64
    for i in count
    {
        if flags[i] == 0
        {
            total += 1
        }
    }

    return total
}

#[Swag.NoInline]
func countNext(values: [*] const u32, count: u64, limit: u32)->u64
{
    var total = 0_u64
    for i in count
    {
        if values[i + 1] > limit
        {
            total += 1
        }
    }

    return total
}

#[Swag.NoInline]
func countNegative(values: [*] const s64, count: u64)->u64
{
    var total = 0_u64
    for i in count
    {
        if values[i] == -2
        {
            total += 1
        }
    }

    return total
}

#test
{
    let flags = [0_u8, 1, 0, 0, 255, 0, 7, 0]
    Swag.require(countClear(ref flags[0], 8) == 5)
    Swag.require(countClear(ref flags[1], 1) == 0)

    let values = [9_u32, 1, 50, 0xFFFFFFFF, 3, 40]
    Swag.require(countNext(ref values[0], 5, 39) == 3)
    Swag.require(countNext(ref values[0], 5, 0xFFFFFFFF) == 0)

    let signed = [-2_s64, 2, 0xFFFFFFFE, -2, -3]
    Swag.require(countNegative(ref signed[0], 5) == 2)
}

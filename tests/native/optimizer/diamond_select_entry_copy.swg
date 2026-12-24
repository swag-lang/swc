#global private

// Both arms of an `if` that update the same variable from its own value become a select: the
// arm taken on the jump starts from a copy of the value the other arm then overwrites. Each
// result is checked on both arms, at 64 and 32 bits, and with arms that also read another value.

#[Swag.NoInline]
func collatzSteps(start: u64)->u64
{
    var x     = start
    var steps = 0_u64
    while x != 1
    {
        if (x & 1) == 1
        {
            x = 3 * x + 1
        }
        else
        {
            x = x >> 1
        }

        steps += 1
    }

    return steps
}

#[Swag.NoInline]
func stepNarrow(x: u32, flag: bool)->u32
{
    var y = x
    if flag
    {
        y = y * 5 + 7
    }
    else
    {
        y = (y ^ 0x55) - 3
    }

    return y
}

#[Swag.NoInline]
func stepMixed(x, k: s64)->s64
{
    var y = x
    if y < k
    {
        y = y + k * 2
    }
    else
    {
        y = y - k
    }

    return y * 10 + k
}

#test
{
    Swag.require(collatzSteps(1) == 0)
    Swag.require(collatzSteps(2) == 1)
    Swag.require(collatzSteps(3) == 7)
    Swag.require(collatzSteps(27) == 111)
    Swag.require(collatzSteps(837799) == 524)

    Swag.require(stepNarrow(10, true) == 57)
    Swag.require(stepNarrow(10, false) == 92)
    Swag.require(stepNarrow(0x10000000, true) == 0x50000007)
    Swag.require(stepNarrow(0, false) == 82)

    Swag.require(stepMixed(1, 5) == 115)
    Swag.require(stepMixed(9, 5) == 45)
    Swag.require(stepMixed(-20, -30) == 70)
    Swag.require(stepMixed(-40, -30) == -1030)
}

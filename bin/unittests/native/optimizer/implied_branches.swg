#global private

// A test a dominating one already decides goes away: the guard a loop puts
// before its first iteration after `if n == 0 return`, a bound implied by a
// wider one, signed and unsigned. Tests the dominating one leaves open stay.

#[Swag.Optimize(true), Swag.NoInline]
func sumGuarded(p: [*] const u32, n: u64)->u64
{
    if n == 0
    {
        return 0
    }
    var s = 0_u64
    for i in n
    {
        s += p[i]
    }
    return s
}

#[Swag.Optimize(true), Swag.NoInline]
func sumFromTwo(p: [*] const u32, n: u64)->u64
{
    if n < 2
    {
        return 0
    }
    var s = 0_u64
    for i in n
    {
        s += p[i]
    }
    return s
}

#[Swag.Optimize(true), Swag.NoInline]
func signedBands(x: s32)->s32
{
    if x < 10
    {
        return -1
    }
    if x > 3
    {
        return 1
    }
    return 0
}

#[Swag.Optimize(true), Swag.NoInline]
func openBands(x: u64)->u32
{
    if x < 5
    {
        return 0
    }
    if x < 7
    {
        return 1
    }
    return 2
}

#[Swag.Optimize(true), Swag.NoInline]
func negativeBands(x: s64)->s32
{
    if x >= 0
    {
        return 0
    }
    if x < 0
    {
        return 1
    }
    return 2
}

#[Swag.Optimize(true), Swag.NoInline]
func sumBoth(a, b: maybe *const u32)->u32
{
    if a == null or b == null
    {
        return 0
    }
    return deref a + deref b
}

#test
{
    let one = 1_u32
    let two = 2_u32
    Swag.require(sumBoth(ref one, ref two) == 3)
    Swag.require(sumBoth(ref one, null) == 0)
    Swag.require(sumBoth(null, ref two) == 0)

    let values: [4] u32 = [1, 2, 3, 4]
    Swag.require(sumGuarded(ref values[0], 0) == 0)
    Swag.require(sumGuarded(ref values[0], 1) == 1)
    Swag.require(sumGuarded(ref values[0], 4) == 10)
    Swag.require(sumFromTwo(ref values[0], 1) == 0)
    Swag.require(sumFromTwo(ref values[0], 2) == 3)
    Swag.require(sumFromTwo(ref values[0], 4) == 10)

    Swag.require(signedBands(-50) == -1)
    Swag.require(signedBands(9) == -1)
    Swag.require(signedBands(10) == 1)
    Swag.require(signedBands(2147483647) == 1)

    Swag.require(openBands(4) == 0)
    Swag.require(openBands(5) == 1)
    Swag.require(openBands(6) == 1)
    Swag.require(openBands(7) == 2)
    Swag.require(openBands(0xFFFFFFFFFFFFFFFF) == 2)

    Swag.require(negativeBands(0) == 0)
    Swag.require(negativeBands(-1) == 1)
    Swag.require(negativeBands(-9223372036854775807 - 1) == 1)
}

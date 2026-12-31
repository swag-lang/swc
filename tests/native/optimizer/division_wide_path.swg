#global private
using Swag

// A division of 64-bit integers takes the 32-bit form when both operands fit, and leaves the way of
// the code otherwise. Both ways give the same results, also when they follow one another.

#[Swag.NoInline]
func unsignedSums(a: [*] const u64, b: [*] const u64, n: u64)->u64
{
    var sum = 0_u64
    for i in n
    {
        sum = sum * #wrap 31 + #wrap (a[i] / b[i])
        sum = sum * #wrap 31 + #wrap (a[i] % b[i])
    }

    return sum
}

#[Swag.NoInline]
func signedSums(a: [*] const s64, b: [*] const s64, n: u64)->u64
{
    var sum = 0_u64
    for i in n
    {
        sum = sum * #wrap 31 + #wrap cast #bit(u64, a[i] / b[i])
        sum = sum * #wrap 31 + #wrap cast #bit(u64, a[i] % b[i])
    }

    return sum
}

#test
{
    const Values  = [1_u64, 7, 1000, 0xFFFF_FFFF, 0x1_0000_0000, 0x1234_5678_9ABC_DEF0, 0xFFFF_FFFF_FFFF_FFFF]
    const Signeds = [1_s64, -1, 7, -7, 0x7FFF_FFFF, -0x8000_0000, 0x1234_5678_9ABC, -0x1234_5678_9ABC]
    for i in 7
    {
        for k in 7
        {
            var a: [1] u64 = [Values[i]]
            var b: [1] u64 = [Values[k]]
            let x = Values[i]
            let y = Values[k]
            let q = x / y
            Swag.require(q * y <= x and x - q * y < y)
            Swag.require(unsignedSums(ref a[0], ref b[0], 1) == q * #wrap 31 + #wrap (x - q * y))
        }
    }

    for i in 8
    {
        for k in 8
        {
            var a: [1] s64 = [Signeds[i]]
            var b: [1] s64 = [Signeds[k]]
            let x = Signeds[i]
            let y = Signeds[k]
            let q = x / y
            let r = x - q * y
            Swag.require((x >= 0 ? r >= 0 : r <= 0) and Swag.abs(r) < Swag.abs(y))
            Swag.require(signedSums(ref a[0], ref b[0], 1) == cast #bit(u64, q) * #wrap 31 + #wrap cast #bit(u64, r))
        }
    }
}

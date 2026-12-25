#global private
#global #[Swag.Safety(.Overflow, false)]
using Swag

// Elementwise loops over 32 and 64-bit integers may run in vector groups: add, subtract, bitwise
// operations, 32-bit products and constant shifts wrap in the lane width exactly like the scalar
// loop. Short rows, remainders and stores that overlap an input must keep the scalar order. The
// expected values come from a loop that calls a function per element, which stays scalar.

const N = 203

#[Swag.NoInline]
func addTo(c, a, b: [*] s32, n: u64)
{
    for i in n
    {
        c[i] = a[i] + b[i]
    }
}

#[Swag.NoInline]
func addToOne(c, a, b: [*] s32, i: u64)
{
    c[i] = a[i] + b[i]
}

#[Swag.NoInline]
func mix(c, a, b: [*] u32, k: u32, n: u64)
{
    for i in n
    {
        c[i] = (((a[i] * 3 + k) ^ (b[i] >> 2)) - (a[i] << 3)) | 0x101
    }
}

#[Swag.NoInline]
func mixOne(c, a, b: [*] u32, k: u32, i: u64)
{
    c[i] = (((a[i] * 3 + k) ^ (b[i] >> 2)) - (a[i] << 3)) | 0x101
}

#[Swag.NoInline]
func arithShift(c, a: [*] s32, n: u64)
{
    for i in n
    {
        c[i] = (a[i] >> 3) - a[i]
    }
}

#[Swag.NoInline]
func arithShiftOne(c, a: [*] s32, i: u64)
{
    c[i] = (a[i] >> 3) - a[i]
}

#[Swag.NoInline]
func wide(c, a, b: [*] u64, n: u64)
{
    for i in n
    {
        c[i] = (a[i] + b[i]) ^ (a[i] << 7) & b[i]
    }
}

#[Swag.NoInline]
func wideOne(c, a, b: [*] u64, i: u64)
{
    c[i] = (a[i] + b[i]) ^ (a[i] << 7) & b[i]
}

// Two stores: a sum and a difference of the same inputs.
#[Swag.NoInline]
func sumAndDifference(s, d, a, b: [*] s32, n: u64)
{
    for i in n
    {
        s[i] = a[i] + b[i]
        d[i] = a[i] - b[i]
    }
}

#[Swag.NoInline]
func sumAndDifferenceOne(s, d, a, b: [*] s32, i: u64)
{
    s[i] = a[i] + b[i]
    d[i] = a[i] - b[i]
}

var g_A: [N] s32
var g_B: [N] s32
var g_C: [N] s32

#[Swag.NoInline]
func globalLoop()
{
    for i in N
    {
        g_C[i] = g_A[i] * 5 - g_B[i]
    }
}

func fill(values: [*] s32, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(s32, (cast(s64, i) * 7919 + seed * 104729) % 100003 - 50000)
    }
}

func fill(values: [*] u32, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(u32, (cast(s64, i) * 7919 + seed * 104729) % 1000003) * 4001
    }
}

func fill(values: [*] u64, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(u64, (cast(s64, i) * 7919 + seed * 104729) % 1000003) * 0x1_0000_0001_u64 * 40_503
    }
}

// Every length around the group sizes; the output is separate, then overlaps an input.
#test
{
    for n in 70_u64
    {
        for offset in 0_u64 until 12
        {
            var buffer, expected: [220] s32
            fill(buffer.buffer, 220, cast(s64, n))
            for i in 220
            {
                expected[i] = buffer[i]
            }

            for i in n
            {
                addToOne(expected.buffer + 100 + offset, expected.buffer, expected.buffer + 50, i)
            }

            addTo(buffer.buffer + 100 + offset, buffer.buffer, buffer.buffer + 50, n)
            for i in 220
            {
                Swag.require(buffer[i] == expected[i])
            }
        }
    }
}

#test
{
    for n in 70_u64
    {
        for offset in 0_u64 until 6
        {
            var buffer, expected: [220] s32
            fill(buffer.buffer, 220, cast(s64, n))
            for i in 220
            {
                expected[i] = buffer[i]
            }

            // The output starts below or above its input.
            for i in n
            {
                addToOne(expected.buffer + 40 + offset, expected.buffer + 43, expected.buffer + 120, i)
            }

            addTo(buffer.buffer + 40 + offset, buffer.buffer + 43, buffer.buffer + 120, n)
            for i in 220
            {
                Swag.require(buffer[i] == expected[i])
            }
        }
    }
}

#test
{
    for n in 70_u64
    {
        var a, b, c, e: [100] u32
        fill(a.buffer, 100, cast(s64, n))
        fill(b.buffer, 100, cast(s64, n) + 5)
        for i in n
        {
            mixOne(e.buffer, a.buffer, b.buffer, 12345, i)
        }

        mix(c.buffer, a.buffer, b.buffer, 12345, n)
        for i in 100
        {
            Swag.require(c[i] == e[i])
        }
    }
}

#test
{
    for n in 70_u64
    {
        var a, c, e: [100] s32
        fill(a.buffer, 100, cast(s64, n))
        for i in n
        {
            arithShiftOne(e.buffer, a.buffer, i)
        }

        arithShift(c.buffer, a.buffer, n)
        for i in 100
        {
            Swag.require(c[i] == e[i])
        }
    }
}

#test
{
    for n in 70_u64
    {
        var a, b, c, e: [100] u64
        fill(a.buffer, 100, cast(s64, n))
        fill(b.buffer, 100, cast(s64, n) + 9)
        for i in n
        {
            wideOne(e.buffer, a.buffer, b.buffer, i)
        }

        wide(c.buffer, a.buffer, b.buffer, n)
        for i in 100
        {
            Swag.require(c[i] == e[i])
        }
    }
}

#test
{
    for n in 70_u64
    {
        for shift in 0_u64 until 10
        {
            var buffer, expected: [300] s32
            fill(buffer.buffer, 300, cast(s64, n))
            for i in 300
            {
                expected[i] = buffer[i]
            }

            for i in n
            {
                sumAndDifferenceOne(expected.buffer + 100, expected.buffer + 100 + shift, expected.buffer, expected.buffer + 200, i)
            }

            sumAndDifference(buffer.buffer + 100, buffer.buffer + 100 + shift, buffer.buffer, buffer.buffer + 200, n)
            for i in 300
            {
                Swag.require(buffer[i] == expected[i])
            }
        }
    }
}

#test
{
    fill(g_A.buffer, N, 1)
    fill(g_B.buffer, N, 2)
    var expected: [N] s32
    for i in N
    {
        expected[i] = g_A[i] * 5 - g_B[i]
    }

    globalLoop()
    for i in N
    {
        Swag.require(g_C[i] == expected[i])
    }
}

// Reductions: an accumulator that takes `acc op= element` is summed in vector lanes and folded
// into the register before the scalar remainder. Wrapping sums, bitwise folds, two updates per
// iteration, a store next to the reduction, and a running value that is stored each iteration
// (which must stay scalar) give the scalar results.
#[Swag.NoInline]
func sumS32(a: [*] const s32, n: u64)->s32
{
    var s = 0_s32
    for i in n
    {
        s += a[i]
    }

    return s
}

#[Swag.NoInline]
func sumS64(a: [*] const s64, n: u64, start: s64)->s64
{
    var s = start
    for i in n
    {
        s += a[i]
    }

    return s
}

#[Swag.NoInline]
func andOrXor(a: [*] const u32, n: u64)->u32
{
    var x = 0xFFFF_FFFF_u32
    var o = 0_u32
    var e = 7_u32
    for i in n
    {
        x &= a[i]
        o |= a[i]
        e ^= a[i]
    }

    return x + o * 3 + e * 5
}

#[Swag.NoInline]
func sumTwice(a, b: [*] const s32, n: u64)->s32
{
    var s = 100_s32
    for i in n
    {
        s += a[i]
        s += b[i] * 3
    }

    return s
}

#[Swag.NoInline]
func copyAndSum(c: [*] s32, a: [*] const s32, n: u64)->s32
{
    var s = 0_s32
    for i in n
    {
        c[i] = a[i] * 2
        s    += a[i]
    }

    return s
}

#[Swag.NoInline]
func runningSum(c: [*] s32, a: [*] const s32, n: u64)->s32
{
    var s = 0_s32
    for i in n
    {
        s    += a[i]
        c[i] = s
    }

    return s
}

#test
{
    for n in 90_u64
    {
        for offset in 0_u64 until 5
        {
            var a: [100] s32
            fill(a.buffer, 100, cast(s64, n) + 2)
            var expected = 0_s32
            for i in n
            {
                expected += a[offset + i]
            }

            Swag.require(sumS32(a.buffer + offset, n) == expected)

            var wideValues: [100] s64
            var wideExpected = 77_s64
            for i in 100
            {
                wideValues[i] = cast(s64, a[i]) * 40_000_000_001 + cast(s64, i)
            }

            for i in n
            {
                wideExpected += wideValues[offset + i]
            }

            Swag.require(sumS64(wideValues.buffer + offset, n, 77) == wideExpected)
        }
    }
}

#test
{
    for n in 90_u64
    {
        var a: [100] u32
        fill(a.buffer, 100, cast(s64, n))
        var x = 0xFFFF_FFFF_u32
        var o = 0_u32
        var e = 7_u32
        for i in n
        {
            x &= a[i]
            o |= a[i]
            e ^= a[i]
        }

        Swag.require(andOrXor(a.buffer, n) == x + o * 3 + e * 5)
    }
}

#test
{
    for n in 90_u64
    {
        var a, b, c, e: [100] s32
        fill(a.buffer, 100, cast(s64, n))
        fill(b.buffer, 100, cast(s64, n) + 4)
        var twice = 100_s32
        var plain = 0_s32
        for i in n
        {
            twice += a[i]
            twice += b[i] * 3
            e[i]  = a[i] * 2
            plain += a[i]
        }

        Swag.require(sumTwice(a.buffer, b.buffer, n) == twice)
        Swag.require(copyAndSum(c.buffer, a.buffer, n) == plain)
        for i in 100
        {
            Swag.require(c[i] == e[i])
        }

        var running, runningExpected: [100] s32
        var s = 0_s32
        for i in n
        {
            s += a[i]
            runningExpected[i] = s
        }

        Swag.require(runningSum(running.buffer, a.buffer, n) == s)
        for i in 100
        {
            Swag.require(running[i] == runningExpected[i])
        }
    }
}

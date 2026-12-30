#global private
using Swag

// Loops over elements whose first index is only known when the program runs, as in the inner loop of a
// triangular nest. Each loop is compared with its unoptimized twin on every pair of a start and an end,
// including the empty and reversed ranges, and on windows of one array that overlap.

const Longest = 70

#[Swag.Optimize(true), Swag.NoInline]
func eliminate(row: [..] s32, pivot: [..] const s32, first, last: u64, factor: s32)
{
    var j = first
    while j < last
    {
        row[j] = row[j] - factor * pivot[j]
        j      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func eliminatePlain(row: [..] s32, pivot: [..] const s32, first, last: u64, factor: s32)
{
    var j = first
    while j < last
    {
        row[j] = row[j] - factor * pivot[j]
        j      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func sumRange(a: [..] const u32, first, last: u32)->u32
{
    var sum = 0_u32
    for j in first until last
    {
        sum ^= a[j]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumRangePlain(a: [..] const u32, first, last: u32)->u32
{
    var sum = 0_u32
    for j in first until last
    {
        sum ^= a[j]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func fillTail(a: [..] u64, b: [..] const u64, first: u64)
{
    var j = first
    while j < 48
    {
        a[j] = b[j] ^ 0x5A5A
        j    += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func fillTailPlain(a: [..] u64, b: [..] const u64, first: u64)
{
    var j = first
    while j < 48
    {
        a[j] = b[j] ^ 0x5A5A
        j    += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func triangle(m: [*] u32, n: u64)
{
    for k in n
    {
        for i in k + 1 until n
        {
            let factor = m[i * n + k]
            for j in k + 1 until n
            {
                m[i * n + j] = m[i * n + j] - #wrap factor * #wrap m[k * n + j]
            }
        }
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func trianglePlain(m: [*] u32, n: u64)
{
    for k in n
    {
        for i in k + 1 until n
        {
            let factor = m[i * n + k]
            for j in k + 1 until n
            {
                m[i * n + j] = m[i * n + j] - #wrap factor * #wrap m[k * n + j]
            }
        }
    }
}

// More constants than the initializer of the counter used to be searched through.
#[Swag.Optimize(true), Swag.NoInline]
func polynomial(a: [..] f64, b: [..] const f64)
{
    for i in Swag.min(a.count, b.count)
    {
        let x = b[i]
        a[i] = ((((((((x * 0.5 + 1.5) * x + 2.5) * x + 3.5) * x + 4.5) * x + 5.5) * x + 6.5) * x + 7.5) * x + 8.5) * x + 9.5
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func polynomialPlain(a: [..] f64, b: [..] const f64)
{
    for i in Swag.min(a.count, b.count)
    {
        let x = b[i]
        a[i] = ((((((((x * 0.5 + 1.5) * x + 2.5) * x + 3.5) * x + 4.5) * x + 5.5) * x + 6.5) * x + 7.5) * x + 8.5) * x + 9.5
    }
}

#test
{
    var pivot: [Longest] s32
    var words: [Longest] u32
    for i in Longest
    {
        pivot[i] = (cast(s32, i) - 30) * 7
        words[i] = cast(u32, i) * 40503 + 17
    }

    for first in Longest
    {
        for last in Longest + 1
        {
            var a: [Longest] s32
            var b: [Longest] s32
            for i in Longest
            {
                a[i] = cast(s32, i) * 3 - 11
                b[i] = a[i]
            }

            eliminate(a, pivot, first, last, -5)
            eliminatePlain(b, pivot, first, last, -5)
            Swag.require(a == b)

            if first <= last
            {
                Swag.require(sumRange(words, cast(u32, first), cast(u32, last)) == sumRangePlain(words, cast(u32, first), cast(u32, last)))
            }
        }
    }
}

// The row and the pivot are windows of one array, from a few elements behind to a few ahead.
#test
{
    for shift in 24
    {
        for first in 9
        {
            var a: [100] s32
            var b: [100] s32
            for i in 100
            {
                a[i] = cast(s32, i % 7) - 3
                b[i] = a[i]
            }

            let row   = 12
            let other = shift
            eliminate(a[row until row + 64], a[other until other + 64], first, 64, 1)
            eliminatePlain(b[row until row + 64], b[other until other + 64], first, 64, 1)
            Swag.require(a == b)
        }
    }
}

#test
{
    var source: [48] u64
    for i in 48_u32
    {
        source[i] = i * 0x1_0000_0001_u64
    }

    for first in 60_u64
    {
        var a, b: [48] u64
        fillTail(a, source, first)
        fillTailPlain(b, source, first)
        Swag.require(a == b)
    }
}

#test
{
    for n in 24_u64
    {
        var a, b: [24 * 24] u32
        for i in 24 * 24
        {
            a[i] = cast(u32, (i * 31) % 17)
            b[i] = a[i]
        }

        triangle(ref a[0], n)
        trianglePlain(ref b[0], n)
        Swag.require(a == b)
    }
}

#test
{
    var source: [Longest] f64
    for i in Longest
    {
        source[i] = cast(f64, i) * 0.125 - 4
    }

    for n in Longest + 1
    {
        var a, b: [Longest] f64
        polynomial(a[0 until n], source)
        polynomialPlain(b[0 until n], source)
        Swag.require(a == b)
    }
}

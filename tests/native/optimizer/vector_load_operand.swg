#global private
using Swag

// A loaded vector that one operation reads may stay in memory. That holds for either operand of a
// commutative operation and for a factor or the addend of a fused one, but not past a store that
// overlaps it, nor when two operations read it. Lengths cover whole groups and short tails.

const Size = 96

#[Swag.NoInline]
func loadedSum(out, a, b: [*] s32, n: u64)
{
    for i in n
    {
        out[i] = a[i] + b[i] * 3
    }
}

#[Swag.NoInline]
func loadedDifference(out, a, b: [*] s32, n: u64)
{
    for i in n
    {
        out[i] = 100 - a[i] - b[i]
    }
}

#[Swag.NoInline]
func loadedSquare(out, a: [*] s32, n: u64)
{
    for i in n
    {
        out[i] = a[i] * a[i] + a[i]
    }
}

#[Swag.NoInline]
func loadedFused(y, x: [*] f64, scale: f64, n: u64)
{
    for i in n
    {
        y[i] += scale * x[i]
    }
}

// The element read after the store is the one that the store wrote when `b` is `out`.
#[Swag.NoInline]
func storedFirst(out, a, b: [*] s32, n: u64)
{
    for i in n
    {
        let before = b[i]
        out[i]     = a[i] + 1
        a[i]       = before + out[i]
    }
}

#test
{
    for n in Size + 1
    {
        var a, b, out, c, d, expected: [Size] s32
        var x, y: [Size] f64
        for i in Size
        {
            a[i] = cast(s32, i * 7 - 40)
            b[i] = cast(s32, i * 3 + 5)
            x[i] = cast(f64, cast(s32, i) - 9)
            y[i] = cast(f64, i * 2)
        }

        loadedSum(ref out[0], ref a[0], ref b[0], n)
        loadedDifference(ref c[0], ref a[0], ref b[0], n)
        loadedSquare(ref d[0], ref a[0], n)
        loadedFused(ref y[0], ref x[0], 3, n)
        for i in n
        {
            Swag.require(out[i] == a[i] + b[i] * 3)
            Swag.require(c[i] == 100 - a[i] - b[i])
            Swag.require(d[i] == a[i] * a[i] + a[i])
            Swag.require(y[i] == cast(f64, i * 2) + 3 * x[i])
        }

        expected = a
        storedFirst(ref b[0], ref a[0], ref b[0], n)
        for i in n
        {
            Swag.require(b[i] == expected[i] + 1)
            Swag.require(a[i] == cast(s32, i * 3 + 5) + expected[i] + 1)
        }
    }
}

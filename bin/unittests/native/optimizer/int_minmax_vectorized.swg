#global private
#global #[Swag.Safety(.Overflow, false)]
using Swag

// A loop that keeps the smallest or largest of 32-bit elements, signed or unsigned, runs in vector
// lanes and folds them into the register before the scalar remainder. The starting value, a
// second reduction in the same loop, a store next to it, short rows and every remainder must give
// the results of a loop that calls a function per element, which stays scalar.

#[Swag.NoInline]
func smaller(x, y: s32)->s32
{
    return x < y ? x : y
}

#[Swag.NoInline]
func larger(x, y: s32)->s32
{
    return x > y ? x : y
}

#[Swag.NoInline]
func smallerU(x, y: u32)->u32
{
    return x < y ? x : y
}

#[Swag.NoInline]
func largerU(x, y: u32)->u32
{
    return x > y ? x : y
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
        values[i] = cast(u32, (cast(s64, i) * 7919 + seed * 104729) % 1000003) * 4001 + 0x8000_0000
    }
}

#[Swag.NoInline]
func minMaxS32(a: [*] const s32, n: u64, start: s32)->s32
{
    var lo = start
    var hi = start
    for i in n
    {
        let v = a[i]
        if v < lo
        {
            lo = v
        }

        if v > hi
        {
            hi = v
        }
    }

    return lo * 3 + hi
}

#[Swag.NoInline]
func minMaxU32(a: [*] const u32, n: u64, start: u32)->u32
{
    var lo = start
    var hi = start
    for i in n
    {
        let v = a[i]
        if v < lo
        {
            lo = v
        }

        if v > hi
        {
            hi = v
        }
    }

    return lo * 3 + hi
}

#[Swag.NoInline]
func intrinsicMin(a: [*] const s32, n: u64)->s32
{
    var lo = 0x7FFF_FFFF_s32
    for i in n
    {
        lo = Swag.min(lo, a[i])
    }

    return lo
}

#[Swag.NoInline]
func intrinsicMaxU(a: [*] const u32, n: u64)->u32
{
    var hi = 0_u32
    for i in n
    {
        hi = Swag.max(hi, a[i])
    }

    return hi
}

// The comparison written the other way round, with equality, and a bound on a different array.
#[Swag.NoInline]
func reversed(a, b: [*] const s32, n: u64)->s32
{
    var lo = 0x7FFF_FFFF_s32
    var hi = -0x7FFF_FFFF_s32
    for i in n
    {
        let v = a[i] - b[i]
        if lo > v
        {
            lo = v
        }

        if hi <= v
        {
            hi = v
        }
    }

    return lo * 5 + hi
}

#[Swag.NoInline]
func copyAndMax(c: [*] s32, a: [*] const s32, n: u64)->s32
{
    var hi = -0x7FFF_FFFF_s32
    for i in n
    {
        c[i] = a[i] * 3
        if a[i] > hi
        {
            hi = a[i]
        }
    }

    return hi
}

#[Swag.NoInline]
func sumAndMin(a: [*] const s32, n: u64)->s32
{
    var s  = 0_s32
    var lo = 0x7FFF_FFFF_s32
    for i in n
    {
        s += a[i]
        if a[i] < lo
        {
            lo = a[i]
        }
    }

    return s + lo
}

// A running minimum that is stored each iteration depends on the previous value of each lane.
#[Swag.NoInline]
func runningMin(c: [*] s32, a: [*] const s32, n: u64)->s32
{
    var lo = 0x7FFF_FFFF_s32
    for i in n
    {
        if a[i] < lo
        {
            lo = a[i]
        }

        c[i] = lo
    }

    return lo
}

#test
{
    for n in 100_u64
    {
        for offset in 0_u64 until 5
        {
            for start in 3_s32
            {
                var a: [110] s32
                fill(a.buffer, 110, cast(s64, n) + 2)
                let origin = start == 0 ? a[offset] : (start == 1 ? -100_000 : 100_000)
                var lo     = origin
                var hi     = origin
                for i in n
                {
                    lo = smaller(lo, a[offset + i])
                    hi = larger(hi, a[offset + i])
                }

                Swag.require(minMaxS32(a.buffer + offset, n, origin) == lo * 3 + hi)

                var b: [110] u32
                fill(b.buffer, 110, cast(s64, n) + 5)
                let originU = start == 0 ? b[offset] : (start == 1 ? 0_u32 : 0xFFFF_FFFF_u32)
                var loU     = originU
                var hiU     = originU
                for i in n
                {
                    loU = smallerU(loU, b[offset + i])
                    hiU = largerU(hiU, b[offset + i])
                }

                Swag.require(minMaxU32(b.buffer + offset, n, originU) == loU * 3 + hiU)
            }
        }
    }
}

#test
{
    for n in 100_u64
    {
        var a: [110] s32
        fill(a.buffer, 110, cast(s64, n) + 9)
        var b: [110] s32
        fill(b.buffer, 110, cast(s64, n) + 11)
        var c: [110] u32
        fill(c.buffer, 110, cast(s64, n) + 4)

        var lo  = 0x7FFF_FFFF_s32
        var hi  = -0x7FFF_FFFF_s32
        var dlo = 0x7FFF_FFFF_s32
        var dhi = -0x7FFF_FFFF_s32
        var hiU = 0_u32
        var sum = 0_s32
        for i in n
        {
            lo  = smaller(lo, a[i])
            hi  = larger(hi, a[i])
            dlo = smaller(dlo, a[i] - b[i])
            dhi = larger(dhi, a[i] - b[i])
            hiU = largerU(hiU, c[i])
            sum += a[i]
        }

        Swag.require(intrinsicMin(a.buffer, n) == lo)
        Swag.require(intrinsicMaxU(c.buffer, n) == hiU)
        Swag.require(reversed(a.buffer, b.buffer, n) == dlo * 5 + dhi)
        Swag.require(sumAndMin(a.buffer, n) == sum + lo)

        var out: [110] s32
        Swag.require(copyAndMax(out.buffer, a.buffer, n) == (n == 0 ? -0x7FFF_FFFF : hi))
        for i in n
        {
            Swag.require(out[i] == a[i] * 3)
        }

        var running: [110] s32
        var runningExpected = 0x7FFF_FFFF_s32
        let result          = runningMin(running.buffer, a.buffer, n)
        for i in n
        {
            runningExpected = smaller(runningExpected, a[i])
            Swag.require(running[i] == runningExpected)
        }

        Swag.require(result == runningExpected)
    }
}

// Elementwise selects: a clamp against invariant bounds, a floor at zero, and the larger of two
// arrays, signed and unsigned, with the result stored.
#[Swag.NoInline]
func clampS32(c: [*] s32, a: [*] const s32, lo, hi: s32, n: u64)
{
    for i in n
    {
        var v = a[i]
        if v < lo
        {
            v = lo
        }

        if v > hi
        {
            v = hi
        }

        c[i] = v
    }
}

#[Swag.NoInline]
func clampU32(c: [*] u32, a: [*] const u32, lo, hi: u32, n: u64)
{
    for i in n
    {
        c[i] = Swag.min(Swag.max(a[i], lo), hi)
    }
}

#[Swag.NoInline]
func relu(c: [*] s32, a: [*] const s32, n: u64)
{
    for i in n
    {
        c[i] = Swag.max(a[i], 0)
    }
}

#[Swag.NoInline]
func largerOf(c: [*] s32, a, b: [*] const s32, n: u64)
{
    for i in n
    {
        c[i] = Swag.max(a[i], b[i])
    }
}

#[Swag.NoInline]
func smallerOfU(c: [*] u32, a, b: [*] const u32, n: u64)
{
    for i in n
    {
        c[i] = Swag.min(a[i], b[i])
    }
}

// Both bounds read from the array written, so the window check keeps this scalar when they meet.
#[Swag.NoInline]
func clampInPlace(a: [*] s32, lo, hi: s32, n: u64)
{
    for i in n
    {
        a[i] = Swag.min(Swag.max(a[i], lo), hi)
    }
}

#test
{
    for n in 100_u64
    {
        for bounds in 3_u32
        {
            var a: [110] s32
            fill(a.buffer, 110, cast(s64, n) + 21)
            var b: [110] s32
            fill(b.buffer, 110, cast(s64, n) + 23)
            let lo = bounds == 0 ? -1000_s32 : (bounds == 1 ? 7_s32 : -0x7FFF_FFFF_s32)
            let hi = bounds == 0 ? 20_000_s32 : (bounds == 1 ? 7_s32 : 0x7FFF_FFFF_s32)

            var out: [110] s32
            clampS32(out.buffer, a.buffer, lo, hi, n)
            var reluOut: [110] s32
            relu(reluOut.buffer, a.buffer, n)
            var largerOut: [110] s32
            largerOf(largerOut.buffer, a.buffer, b.buffer, n)
            var inPlace = a
            clampInPlace(inPlace.buffer, lo, hi, n)
            for i in n
            {
                Swag.require(out[i] == smaller(larger(a[i], lo), hi))
                Swag.require(reluOut[i] == larger(a[i], 0))
                Swag.require(largerOut[i] == larger(a[i], b[i]))
                Swag.require(inPlace[i] == smaller(larger(a[i], lo), hi))
            }

            // Nothing past the row is written.
            for i in n until 110
            {
                Swag.require(out[i] == 0)
                Swag.require(largerOut[i] == 0)
            }

            var c: [110] u32
            fill(c.buffer, 110, cast(s64, n) + 25)
            var d: [110] u32
            fill(d.buffer, 110, cast(s64, n) + 27)
            let loU = bounds == 0 ? 0x4000_0000_u32 : (bounds == 1 ? 9_u32 : 0_u32)
            let hiU = bounds == 0 ? 0xC000_0000_u32 : (bounds == 1 ? 9_u32 : 0xFFFF_FFFF_u32)
            var clampedU: [110] u32
            clampU32(clampedU.buffer, c.buffer, loU, hiU, n)
            var lowerU: [110] u32
            smallerOfU(lowerU.buffer, c.buffer, d.buffer, n)
            for i in n
            {
                Swag.require(clampedU[i] == smallerU(largerU(c[i], loU), hiU))
                Swag.require(lowerU[i] == smallerU(c[i], d[i]))
            }
        }
    }
}

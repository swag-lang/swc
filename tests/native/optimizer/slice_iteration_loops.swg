#global private
using Swag

// 'for v in a' counts its remaining trips down next to the index of the element. The loop keeps
// one counter and takes the counted form, which the packed loops recognize: the sums, minima and
// early exits below must match the indexed loop left unoptimized for every length, the empty one
// included.

#[Swag.Optimize(true), Swag.NoInline]
func xorAll(a: [..] const s32)->s32
{
    var result = 0_s32
    for v in a
    {
        result ^= v
    }

    return result
}

#[Swag.Optimize(true), Swag.NoInline]
func smallest(a: [..] const s32)->s32
{
    var result = 0x7FFFFFFF_s32
    for v in a
    {
        if v < result
        {
            result = v
        }
    }

    return result
}

// Leaves early, skips elements, and reads the index after the loop.
#[Swag.Optimize(true), Swag.NoInline]
func skipAndStop(a: [..] const s32, stop: s32, visited: *u64)->s32
{
    var result = 0_s32
    for v, i in a
    {
        if v == stop
        {
            deref visited = i
            break
        }

        if v & 1
        {
            continue
        }

        result        = (result * 3) ^ v
        deref visited = i + 100
    }

    return result
}

// Two nested walks: the inner remainder is set again on every outer trip.
#[Swag.Optimize(true), Swag.NoInline]
func pairs(a, b: [..] const s32)->u64
{
    var result = 0_u64
    for x in a
    {
        for y in b
        {
            if x == y
            {
                result += 1
            }
        }
    }

    return result
}

#[Swag.Optimize(false), Swag.NoInline]
func check(a: [..] const s32)
{
    var bits     = 0_s32
    var least    = 0x7FFFFFFF_s32
    var kept     = 0_s32
    var seen     = 0_u64
    var stopped  = false
    var matching = 0_u64
    for i in a.count
    {
        bits ^= a[i]
        if a[i] < least
        {
            least = a[i]
        }

        if a[i] == 40
        {
            if not stopped
            {
                seen = i
            }

            stopped = true
        }

        if not stopped and (a[i] & 1) == 0
        {
            kept = (kept * 3) ^ a[i]
            seen = i + 100
        }

        for j in a.count
        {
            if a[i] == a[j]
            {
                matching += 1
            }
        }
    }

    var visited = 0_u64
    Swag.require(xorAll(a) == bits)
    Swag.require(smallest(a) == least)
    Swag.require(skipAndStop(a, 40, ref visited) == kept)
    Swag.require(visited == seen)
    Swag.require(pairs(a, a) == matching)
}

#test
{
    var values: [70] s32
    for i in 70
    {
        values[i] = cast(s32, (i * 29 + 7) % 53) - 9
    }

    for count in 0 to 70
    {
        check(Swag.makeSlice(values.buffer, count))
    }
}

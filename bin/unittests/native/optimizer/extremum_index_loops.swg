#global private
using Swag

// The smallest or largest element of an array with its index runs on eight lanes. A strict
// compare gives the first of equal elements, the others give the last one, and an array that never
// improves on the initial value leaves the index alone. Every length around the lane count and the
// scalar remainder is compared with the same search left unoptimized.

struct Found
{
    best: s64
    at:   u64
}

#[Swag.Optimize(true), Swag.NoInline]
func fastLessS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] < best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainLessS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] < best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(true), Swag.NoInline]
func fastLessEqualS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] <= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainLessEqualS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] <= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(true), Swag.NoInline]
func fastGreaterS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] > best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainGreaterS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] > best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(true), Swag.NoInline]
func fastGreaterEqualS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] >= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainGreaterEqualS(values: [..] const s32, initial: s32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] >= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(true), Swag.NoInline]
func fastLessU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] < best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainLessU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] < best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(true), Swag.NoInline]
func fastLessEqualU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] <= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainLessEqualU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] <= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(true), Swag.NoInline]
func fastGreaterU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] > best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainGreaterU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] > best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(true), Swag.NoInline]
func fastGreaterEqualU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] >= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

#[Swag.Optimize(false), Swag.NoInline]
func plainGreaterEqualU(values: [..] const u32, initial: u32)->Found
{
    var best = initial
    var at   = 0xFFFFFFFFFF_u64
    for i in values.count
    {
        if values[i] >= best
        {
            best = values[i]
            at   = i
        }
    }

    return {cast(s64, best), at}
}

// The search starts from the first element and its loop from the second one.
#[Swag.Optimize(true), Swag.NoInline]
func fastFromSecond(values: [..] const s32)->u64
{
    var best = values[0]
    var at   = 0_u64
    for i in 1 until values.count
    {
        if best > values[i]
        {
            best = values[i]
            at   = i
        }
    }

    return at
}

#[Swag.Optimize(false), Swag.NoInline]
func plainFromSecond(values: [..] const s32)->u64
{
    var best = values[0]
    var at   = 0_u64
    for i in 1 until values.count
    {
        if best > values[i]
        {
            best = values[i]
            at   = i
        }
    }

    return at
}

func same(a, b: Found)->bool => a.best == b.best and a.at == b.at

func fill(values: [*] s32, count, seed, shape: u64)
{
    var state = 0x9E3779B97F4A7C15 ^ (seed * 7919)
    for i in count
    {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        switch shape
        {
        case 0:  values[i] = (state & 0x80000000) ? -cast(s32, state & 0x7FFFFFFF) : cast(s32, state & 0x7FFFFFFF)
        case 1:  values[i] = cast(s32, state % 5) - 2
        case 2:  values[i] = 7
        case 3:  values[i] = cast(s32, count - i)
        default: values[i] = cast(s32, i) - 40
        }
    }
}

#test
{
    var storage:          [140] s32
    let initials:         [5] s32 = [0, 7, -2, 0x7FFFFFFF, -0x7FFFFFFF - 1]
    let unsignedInitials: [5] u32 = [0, 7, 0xFFFFFFFE, 0x7FFFFFFF, 0x80000000]
    for shape in 5
    {
        for count in 1 until 140
        {
            fill(storage.buffer, count, count + shape * 1000, shape)
            let signed   = Swag.makeSlice(storage.buffer, count)
            let unsigned = cast([..] const u32, signed)
            for k in 5
            {
                let initial         = initials[k]
                let unsignedInitial = unsignedInitials[k]
                Swag.require(same(fastLessS(signed, initial), plainLessS(signed, initial)))
                Swag.require(same(fastLessEqualS(signed, initial), plainLessEqualS(signed, initial)))
                Swag.require(same(fastGreaterS(signed, initial), plainGreaterS(signed, initial)))
                Swag.require(same(fastGreaterEqualS(signed, initial), plainGreaterEqualS(signed, initial)))
                Swag.require(same(fastLessU(unsigned, unsignedInitial), plainLessU(unsigned, unsignedInitial)))
                Swag.require(same(fastLessEqualU(unsigned, unsignedInitial), plainLessEqualU(unsigned, unsignedInitial)))
                Swag.require(same(fastGreaterU(unsigned, unsignedInitial), plainGreaterU(unsigned, unsignedInitial)))
                Swag.require(same(fastGreaterEqualU(unsigned, unsignedInitial), plainGreaterEqualU(unsigned, unsignedInitial)))
            }

            Swag.require(fastFromSecond(signed) == plainFromSecond(signed))
        }
    }
}

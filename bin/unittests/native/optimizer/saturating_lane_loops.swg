#global private
#global #[Swag.Safety(.Overflow, false)]
using Swag

// The 32-bit sum or difference of two bytes or words, clamped to the range of the element, runs in
// packed saturating lanes. Every remainder, both clamp orders, constants and overlapping rows give
// the results of a loop that calls a function per element, which stays scalar. A clamp to another
// range, or of the wrong sign, is not the saturating operation.

const N = 100

#[Swag.NoInline]
func clampOne(value, low, high: s32)->s32
{
    if value < low
    {
        return low
    }

    return value > high ? high : value
}

func fill(values: [*] u8, seed: s64)
{
    for i in N
    {
        values[i] = cast(u8, (cast(s64, i) * 7919 + seed * 104729) % 256)
    }
}

func fill(values: [*] s16, seed: s64)
{
    for i in N
    {
        values[i] = cast(s16, (cast(s64, i) * 7919 + seed * 104729) % 65536 - 32768)
    }
}

#[Swag.NoInline]
func addWords(c, a, b: [*] s16, n: u64)
{
    for i in n
    {
        let sum = cast(s32, a[i]) + cast(s32, b[i])
        c[i] = cast(s16, Swag.min(Swag.max(sum, -32768), 32767))
    }
}

#[Swag.NoInline]
func subWords(c, a, b: [*] s16, n: u64)
{
    for i in n
    {
        let sum = cast(s32, a[i]) - cast(s32, b[i])
        c[i] = cast(s16, Swag.max(Swag.min(sum, 32767), -32768))
    }
}

#[Swag.NoInline]
func gainWords(c, a: [*] s16, n: u64)
{
    for i in n
    {
        c[i] = cast(s16, Swag.min(Swag.max(cast(s32, a[i]) + 5000, -32768), 32767))
    }
}

#[Swag.NoInline]
func narrowerWords(c, a, b: [*] s16, n: u64)
{
    for i in n
    {
        let sum = cast(s32, a[i]) + cast(s32, b[i])
        c[i] = cast(s16, Swag.min(Swag.max(sum, -32768), 32766))
    }
}

#[Swag.NoInline]
func addBytes(c, a, b: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = cast(u8, Swag.min(cast(s32, a[i]) + cast(s32, b[i]), 255))
    }
}

#[Swag.NoInline]
func addBytesUnsigned(c, a, b: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = cast(u8, Swag.min(cast(u32, a[i]) + cast(u32, b[i]), 255))
    }
}

#[Swag.NoInline]
func subBytes(c, a, b: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = cast(u8, Swag.max(cast(s32, a[i]) - cast(s32, b[i]), 0))
    }
}

#[Swag.NoInline]
func darkenBytes(c, a: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = cast(u8, Swag.max(cast(s32, a[i]) - 40, 0))
    }
}

#[Swag.NoInline]
func brightenBytes(c, a: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = cast(u8, Swag.min(Swag.max(cast(s32, a[i]) + 40, 0), 255))
    }
}

// The wrapped difference is large and unsigned, so the clamp keeps 255 instead of zero.
#[Swag.NoInline]
func wrappedBytes(c, a, b: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = cast(u8, Swag.min(cast(u32, a[i]) - cast(u32, b[i]), 255))
    }
}

#test
{
    var a: [N] s16
    var b: [N] s16
    var c: [N] s16
    fill(a.buffer, 3)
    fill(b.buffer, 11)
    for n in 0 to N
    {
        addWords(c.buffer, a.buffer, b.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) + cast(s32, b[i]), -32768, 32767))
        }

        subWords(c.buffer, a.buffer, b.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) - cast(s32, b[i]), -32768, 32767))
        }

        gainWords(c.buffer, a.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) + 5000, -32768, 32767))
        }

        narrowerWords(c.buffer, a.buffer, b.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) + cast(s32, b[i]), -32768, 32766))
        }
    }

    // Each element reads the one the previous trip stored.
    let first = a
    addWords(a.buffer + 1, a.buffer, b.buffer, N - 1)
    var last = cast(s32, first[0])
    for i in N - 1
    {
        last = clampOne(last + cast(s32, b[i]), -32768, 32767)
        Swag.require(a[i + 1] == last)
    }
}

#test
{
    var a: [N] u8
    var b: [N] u8
    var c: [N] u8
    fill(a.buffer, 3)
    fill(b.buffer, 11)
    for n in 0 to N
    {
        addBytes(c.buffer, a.buffer, b.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) + cast(s32, b[i]), 0, 255))
        }

        addBytesUnsigned(c.buffer, a.buffer, b.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) + cast(s32, b[i]), 0, 255))
        }

        subBytes(c.buffer, a.buffer, b.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) - cast(s32, b[i]), 0, 255))
        }

        darkenBytes(c.buffer, a.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) - 40, 0, 255))
        }

        brightenBytes(c.buffer, a.buffer, n)
        for i in n
        {
            Swag.require(c[i] == clampOne(cast(s32, a[i]) + 40, 0, 255))
        }

        wrappedBytes(c.buffer, a.buffer, b.buffer, n)
        for i in n
        {
            Swag.require(c[i] == (a[i] < b[i] ? 255_u8 : a[i] - b[i]))
        }
    }
}

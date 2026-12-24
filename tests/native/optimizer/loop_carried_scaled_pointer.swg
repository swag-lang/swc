#global private

// A loop that reads `p[i]` and `p[i + 1]` from elements of 12, 24 or 40 bytes
// carries the pointer `p + i * size` instead of scaling the index on every
// trip, because no x86 address encodes those scales. The pointer must start
// again from the index at each entry into the loop, follow a step other than
// one, and leave the index intact where the body reads it for something else
// or leaves the loop early. Every optimized function is compared with the
// same code built without optimization.

struct Small { a, b, c: u32 }
struct Words { a, b, c: u64 }
struct Wide { a, b, c, d, e: u64 }

// The index is also part of the sum.
#[Swag.Optimize(true), Swag.NoInline]
func pairs24(p: [*] const Words, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += (p[i].a ^ p[i + 1].b) + p[i].c * p[i + 1].a + i
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func pairs24Ref(p: [*] const Words, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += (p[i].a ^ p[i + 1].b) + p[i].c * p[i + 1].a + i
    }
    return s
}

#[Swag.Optimize(true), Swag.NoInline]
func pairs12(p: [*] const Small, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += cast(u64, (p[i].a ^ p[i + 1].b) + p[i].c * p[i + 1].a)
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func pairs12Ref(p: [*] const Small, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += cast(u64, (p[i].a ^ p[i + 1].b) + p[i].c * p[i + 1].a)
    }
    return s
}

#[Swag.Optimize(true), Swag.NoInline]
func pairs40(p: [*] const Wide, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += (p[i].a ^ p[i + 1].e) + p[i].d * p[i + 1].b
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func pairs40Ref(p: [*] const Wide, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += (p[i].a ^ p[i + 1].e) + p[i].d * p[i + 1].b
    }
    return s
}

// The inner loop starts at the outer counter: each entry recomputes the
// pointer from it.
#[Swag.Optimize(true), Swag.NoInline]
func triangle24(p: [*] const Words, n: u64)->u64
{
    var s = 0_u64
    for r in n
    {
        for i in r until n
        {
            s += p[i].a * (r + 1) + p[i + 1].c
        }
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func triangle24Ref(p: [*] const Words, n: u64)->u64
{
    var s = 0_u64
    for r in n
    {
        for i in r until n
        {
            s += p[i].a * (r + 1) + p[i + 1].c
        }
    }
    return s
}

// The index of the first match leaves the loop.
#[Swag.Optimize(true), Swag.NoInline]
func find24(p: [*] const Words, n, key: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        if p[i].b == key
        {
            return i * 1000 + s
        }
        s += p[i].a + p[i + 1].c
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func find24Ref(p: [*] const Words, n, key: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        if p[i].b == key
        {
            return i * 1000 + s
        }
        s += p[i].a + p[i + 1].c
    }
    return s
}

// A step of three elements.
#[Swag.Optimize(true), Swag.NoInline]
func stride3x40(p: [*] const Wide, n: u64)->u64
{
    var s = 0_u64
    var i = 0_u64
    while i < n
    {
        s += p[i].b * 3 + (p[i + 1].d ^ p[i].e)
        i += 3
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func stride3x40Ref(p: [*] const Wide, n: u64)->u64
{
    var s = 0_u64
    var i = 0_u64
    while i < n
    {
        s += p[i].b * 3 + (p[i + 1].d ^ p[i].e)
        i += 3
    }
    return s
}

// The index is stored as well.
#[Swag.Optimize(true), Swag.NoInline]
func indexed12(out: [*] u64, p: [*] const Small, n: u64)
{
    for i in n
    {
        out[i] = cast(u64, p[i].b + p[i + 1].c) * 100 + i
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func indexed12Ref(out: [*] u64, p: [*] const Small, n: u64)
{
    for i in n
    {
        out[i] = cast(u64, p[i].b + p[i + 1].c) * 100 + i
    }
}

#[Swag.NoInline]
func weigh(v: Small)->u64 => cast(u64, v.a * 10 + v.c)

// The elements live in the frame, stored just before the loop that passes
// each one to a call: the stores must stay.
#[Swag.Optimize(true), Swag.NoInline]
func local12()->u64
{
    var items: [4] Small = [{1, 2, 3}, {4, 5, 6}, {7, 8, 9}, {10, 11, 12}]
    var s = 0_u64
    for v in items
    {
        s += weigh(v)
    }
    return s
}

#test
{
    Swag.require(local12() == 13 + 46 + 79 + 112)
}

#test
{
    var small: [24] Small
    var words: [24] Words
    var wide:  [24] Wide
    for i in 24
    {
        let u = cast(u64, i)
        small[i] = {cast(u32, u * 7 + 1), cast(u32, u * u), cast(u32, 0xF0F ^ (u << 3))}
        words[i] = {u * 11 + 3, u * u, 0xF0F0 ^ (u << 5)}
        wide[i]  = {u + 1, u * 3, u * u + 2, 0x55 ^ u, u << 4}
    }

    for n in 23_u64
    {
        Swag.require(pairs24(ref words[0], n) == pairs24Ref(ref words[0], n))
        Swag.require(pairs12(ref small[0], n) == pairs12Ref(ref small[0], n))
        Swag.require(pairs40(ref wide[0], n) == pairs40Ref(ref wide[0], n))
        Swag.require(triangle24(ref words[0], n) == triangle24Ref(ref words[0], n))
        Swag.require(stride3x40(ref wide[0], n) == stride3x40Ref(ref wide[0], n))
        for key in 30_u64
        {
            Swag.require(find24(ref words[0], n, key) == find24Ref(ref words[0], n, key))
        }

        var out, outRef: [24] u64
        indexed12(ref out[0], ref small[0], n)
        indexed12Ref(ref outRef[0], ref small[0], n)
        for i in 24
        {
            Swag.require(out[i] == outRef[i])
        }
    }

    // `words[i].b` is `i * i`: 16 is found at index 4.
    Swag.require(find24(ref words[0], 23, 16) == 4 * 1000 + find24Ref(ref words[0], 4, 1000))
}

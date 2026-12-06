#global private

// A loop that reads lanes of `p[i]` and `p[i + 1]` keeps the lanes of the
// next element in registers for the next trip, whatever the element size and
// whichever element the body reads first. Every optimized function is
// compared with the same code built without optimization, on zero, one and
// many trips. Lane values are small integers, so every sum is exact in both
// builds. A store through a second pointer that overlaps the next element
// must keep the loop reading memory.

struct One { x: f64 }
struct Two { x, y: f64 }
struct Three { x, y, z: f64 }
struct Words { a, b, c: u64 }

#[Swag.Optimize(true), Swag.NoInline]
func pairs16(p: [*] const Two, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x + p[i].y
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func pairs16Ref(p: [*] const Two, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x + p[i].y
    }
    return s
}

#[Swag.Optimize(true), Swag.NoInline]
func pairs24(p: [*] const Three, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func pairs24Ref(p: [*] const Three, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x
    }
    return s
}

// The next element is read before the current one.
#[Swag.Optimize(true), Swag.NoInline]
func reversed8(p: [*] const One, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i + 1].x * p[i].x
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func reversed8Ref(p: [*] const One, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i + 1].x * p[i].x
    }
    return s
}

// The current element is read twice.
#[Swag.Optimize(true), Swag.NoInline]
func twice8(p: [*] const One, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x + p[i].x
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func twice8Ref(p: [*] const One, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x + p[i].x
    }
    return s
}

// Every lane of both elements, crossed as in a vector product.
#[Swag.Optimize(true), Swag.NoInline]
func cross24(p: [*] const Three, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        let a = p[i]
        let b = p[i + 1]
        s += (a.y * b.z - a.z * b.y) + (a.z * b.x - a.x * b.z) * 2.0 + (a.x * b.y - a.y * b.x) * 3.0
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func cross24Ref(p: [*] const Three, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        let a = p[i]
        let b = p[i + 1]
        s += (a.y * b.z - a.z * b.y) + (a.z * b.x - a.x * b.z) * 2.0 + (a.x * b.y - a.y * b.x) * 3.0
    }
    return s
}

// Integer lanes, the next element read first.
#[Swag.Optimize(true), Swag.NoInline]
func words24(p: [*] const Words, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += (p[i + 1].c ^ p[i].a) + p[i + 1].a * p[i].c + p[i].b
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func words24Ref(p: [*] const Words, n: u64)->u64
{
    var s = 0_u64
    for i in n
    {
        s += (p[i + 1].c ^ p[i].a) + p[i + 1].a * p[i].c + p[i].b
    }
    return s
}

// `other` may overlap `p`: its store may overwrite the lane the next trip reads.
#[Swag.Optimize(true), Swag.NoInline]
func aliased24(p: [*] Three, other: [*] f64, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x
        other[i * 3] = s
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func aliased24Ref(p: [*] Three, other: [*] f64, n: u64)->f64
{
    var s = 0.0_f64
    for i in n
    {
        s += p[i].x * p[i + 1].x
        other[i * 3] = s
    }
    return s
}

#test
{
    var ones:   [16] One
    var twos:   [16] Two
    var threes: [16] Three
    var words:  [16] Words
    for i in 16
    {
        let f = cast(f64, i % 7) - 2.0
        ones[i].x   = f
        twos[i].x   = f
        twos[i].y   = f * 3.0
        threes[i].x = f
        threes[i].y = 4.0 - f
        threes[i].z = f * 2.0 + 1.0
        let u = cast(u64, i)
        words[i].a = u * 11 + 3
        words[i].b = u * u
        words[i].c = 0xF0F0 ^ (u << 5)
    }

    for n in 15_u64
    {
        Swag.require(pairs16(ref twos[0], n) == pairs16Ref(ref twos[0], n))
        Swag.require(pairs24(ref threes[0], n) == pairs24Ref(ref threes[0], n))
        Swag.require(reversed8(ref ones[0], n) == reversed8Ref(ref ones[0], n))
        Swag.require(twice8(ref ones[0], n) == twice8Ref(ref ones[0], n))
        Swag.require(cross24(ref threes[0], n) == cross24Ref(ref threes[0], n))
        Swag.require(words24(ref words[0], n) == words24Ref(ref words[0], n))
    }

    // Fixed checksums over all fifteen trips.
    Swag.require(pairs24(ref threes[0], 15) == 30.0)
    Swag.require(cross24(ref threes[0], 15) == cross24Ref(ref threes[0], 15))
}

#test
{
    for n in 9_u64
    {
        var a, b: [10] Three
        for i in 10
        {
            a[i].x = cast(f64, i) + 1.0
            b[i].x = a[i].x
        }

        // other[i * 3] is p[i + 1].x: each trip overwrites the next element.
        Swag.require(aliased24(ref a[0], ref a[1].x, n) == aliased24Ref(ref b[0], ref b[1].x, n))
        for i in 10
        {
            Swag.require(a[i].x == b[i].x)
        }

        // Disjoint buffers.
        var c, d: [10] Three
        var e, f: [30] f64
        for i in 10
        {
            c[i].x = cast(f64, i) * 2.0
            d[i].x = c[i].x
        }
        Swag.require(aliased24(ref c[0], ref e[0], n) == aliased24Ref(ref d[0], ref f[0], n))
    }
}

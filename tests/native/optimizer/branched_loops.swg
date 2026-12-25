#global private
using Swag

// Short loops with branches run copies of their body behind one latch, and end in the original loop.

#[Swag.Optimize(true), Swag.NoInline]
func keepEven(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    for v in a
    {
        if (v & 1) == 0
        {
            o[k] = v
            k    += 1
        }
    }
    return k
}

#[Swag.Optimize(false), Swag.NoInline]
func keepEvenPlain(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    for v in a
    {
        if (v & 1) == 0
        {
            o[k] = v
            k    += 1
        }
    }
    return k
}

#[Swag.Optimize(true), Swag.NoInline]
func lowerWhere(a: [..] const u32, o: [..] u32)->u64
{
    var changed = 0_u64
    for i in a.count
    {
        let t = a[i] >> 1
        if t < o[i]
        {
            o[i]    = t
            changed += i
        }
    }
    return changed
}

#[Swag.Optimize(false), Swag.NoInline]
func lowerWherePlain(a: [..] const u32, o: [..] u32)->u64
{
    var changed = 0_u64
    for i in a.count
    {
        let t = a[i] >> 1
        if t < o[i]
        {
            o[i]    = t
            changed += i
        }
    }
    return changed
}

#[Swag.Optimize(true), Swag.NoInline]
func fromThird(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    for i in 3 until a.count
    {
        if a[i] > a[i - 3]
        {
            o[k] = cast #wrap (u32, i)
            k    += 1
        }
    }
    return k
}

#[Swag.Optimize(false), Swag.NoInline]
func fromThirdPlain(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    for i in 3 until a.count
    {
        if a[i] > a[i - 3]
        {
            o[k] = cast #wrap (u32, i)
            k    += 1
        }
    }
    return k
}

#[Swag.Optimize(true), Swag.NoInline]
func fromAny(a: [..] const u32, o: [..] u32)->u64
{
    var total = 0_u64
    for i in a.count
    {
        for j in i + 1 until a.count
        {
            if a[j] < a[i]
            {
                o[j]  = o[j] + #wrap 1
                total += #wrap j
            }
        }
    }
    return total
}

#[Swag.Optimize(false), Swag.NoInline]
func fromAnyPlain(a: [..] const u32, o: [..] u32)->u64
{
    var total = 0_u64
    for i in a.count
    {
        for j in i + 1 until a.count
        {
            if a[j] < a[i]
            {
                o[j]  = o[j] + #wrap 1
                total += #wrap j
            }
        }
    }
    return total
}

#[Swag.Optimize(true), Swag.NoInline]
func leavesEarly(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    var i = 0_u64
    while i < a.count
    {
        if a[i] % 23 == 5 { break }
        if (a[i] & 2) != 0
        {
            o[k] = a[i]
            k    += 1
        }
        i += 1
    }
    return k * 1000 + i
}

#[Swag.Optimize(false), Swag.NoInline]
func leavesEarlyPlain(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    var i = 0_u64
    while i < a.count
    {
        if a[i] % 23 == 5 { break }
        if (a[i] & 2) != 0
        {
            o[k] = a[i]
            k    += 1
        }
        i += 1
    }
    return k * 1000 + i
}

#[Swag.Optimize(true), Swag.NoInline]
func twoWays(a: [..] const u32, o: [..] u32)->u64
{
    var low  = 0_u64
    var high = a.count
    for v in a
    {
        if v < 0x8000
        {
            o[low] = v
            low    += 1
        }
        else
        {
            high    -= 1
            o[high] = v
        }
    }
    return low
}

#[Swag.Optimize(false), Swag.NoInline]
func twoWaysPlain(a: [..] const u32, o: [..] u32)->u64
{
    var low  = 0_u64
    var high = a.count
    for v in a
    {
        if v < 0x8000
        {
            o[low] = v
            low    += 1
        }
        else
        {
            high    -= 1
            o[high] = v
        }
    }
    return low
}

#[Swag.Optimize(true), Swag.NoInline]
func strides(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    var i = 0_u64
    while i < a.count
    {
        if a[i] > 0x7000
        {
            o[k] = a[i] + #wrap cast #wrap (u32, i)
            k    += 1
        }
        i += 3
    }
    return k
}

#[Swag.Optimize(false), Swag.NoInline]
func stridesPlain(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    var i = 0_u64
    while i < a.count
    {
        if a[i] > 0x7000
        {
            o[k] = a[i] + #wrap cast #wrap (u32, i)
            k    += 1
        }
        i += 3
    }
    return k
}

#[Swag.Optimize(true), Swag.NoInline]
func hundred(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    for i in 100
    {
        if (a[i] & 4) != 0
        {
            o[k] = a[i]
            k    += 1
        }
    }
    return k
}

#[Swag.Optimize(false), Swag.NoInline]
func hundredPlain(a: [..] const u32, o: [..] u32)->u64
{
    var k = 0_u64
    for i in 100
    {
        if (a[i] & 4) != 0
        {
            o[k] = a[i]
            k    += 1
        }
    }
    return k
}

#[Swag.NoInline]
func fill(a, o: [..] u32, seed: u32)
{
    var s = seed
    for i in a.count
    {
        s    = s * #wrap 1664525 + #wrap 1013904223
        a[i] = (s >> 8) & 0xFFFF
        o[i] = (s >> 12) & 0x7FFF
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 1 until 30
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = keepEven(a[0 until n], o[0 until n])
            let slow = keepEvenPlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 1 until 30
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = lowerWhere(a[0 until n], o[0 until n])
            let slow = lowerWherePlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 1 until 30
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = fromThird(a[0 until n], o[0 until n])
            let slow = fromThirdPlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 1 until 30
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = fromAny(a[0 until n], o[0 until n])
            let slow = fromAnyPlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 1 until 30
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = leavesEarly(a[0 until n], o[0 until n])
            let slow = leavesEarlyPlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 1 until 30
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = twoWays(a[0 until n], o[0 until n])
            let slow = twoWaysPlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 1 until 30
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = strides(a[0 until n], o[0 until n])
            let slow = stridesPlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

#test
{
    var a: [104] u32
    var o: [104] u32
    var p: [104] u32
    for n in 100 to 104
    {
        for seed in 3_u32
        {
            fill(a, o, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            fill(a, p, seed * #wrap 977 + #wrap cast #wrap (u32, n))
            let fast = hundred(a[0 until n], o[0 until n])
            let slow = hundredPlain(a[0 until n], p[0 until n])
            Swag.require(fast == slow)
            for i in o.count { Swag.require(o[i] == p[i]) }
        }
    }
}

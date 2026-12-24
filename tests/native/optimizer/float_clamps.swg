#global private
using Swag

// A float held between bounds by branches. The packed and the scalar forms keep what the branches
// answer for a NaN, for either zero and for a value equal to a bound.

#[Swag.Optimize(true), Swag.NoInline]
func clampOne(value: f32)->f32
{
    var v = value
    if v < 0
    {
        v = 0
    }

    if v > 255
    {
        v = 255
    }

    return v
}

#[Swag.Optimize(false), Swag.NoInline]
func clampOnePlain(value: f32)->f32
{
    var v = value
    if v < 0
    {
        v = 0
    }

    if v > 255
    {
        v = 255
    }

    return v
}

#[Swag.Optimize(true), Swag.NoInline]
func clampDouble(value: f64)->f64
{
    var v = value
    if v < 0
    {
        v = 0
    }

    if v > 255
    {
        v = 255
    }

    return v
}

#[Swag.Optimize(false), Swag.NoInline]
func clampDoublePlain(value: f64)->f64
{
    var v = value
    if v < 0
    {
        v = 0
    }

    if v > 255
    {
        v = 255
    }

    return v
}

#[Swag.Optimize(true), Swag.NoInline]
func clampBetween(value, low, high: f32)->f32
{
    var v = value * 1.0
    if v < low
    {
        v = low
    }

    if high < v
    {
        v = high
    }

    return v
}

#[Swag.Optimize(false), Swag.NoInline]
func clampBetweenPlain(value, low, high: f32)->f32
{
    var v = value * 1.0
    if v < low
    {
        v = low
    }

    if high < v
    {
        v = high
    }

    return v
}

#[Swag.Optimize(true), Swag.NoInline]
func clampLoose(value: f32)->f32
{
    var v = value * 1.0
    if v <= 0
    {
        v = 0
    }

    if v >= 1
    {
        v = 1
    }

    return v
}

#[Swag.Optimize(false), Swag.NoInline]
func clampLoosePlain(value: f32)->f32
{
    var v = value * 1.0
    if v <= 0
    {
        v = 0
    }

    if v >= 1
    {
        v = 1
    }

    return v
}

#[Swag.Optimize(true), Swag.NoInline]
func clampToBytes(a: [..] const f32, o: [..] u8)
{
    for i in o.count
    {
        var v = a[i] * 255 + 0.5
        if v < 0
        {
            v = 0
        }

        if v > 255
        {
            v = 255
        }

        o[i] = cast(u8, v)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func clampToBytesPlain(a: [..] const f32, o: [..] u8)
{
    for i in o.count
    {
        var v = a[i] * 255 + 0.5
        if v < 0
        {
            v = 0
        }

        if v > 255
        {
            v = 255
        }

        o[i] = cast(u8, v)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func clampAll(a: [..] const f32, o: [..] f32)
{
    for i in o.count
    {
        var v = a[i] * 1
        if v > 0.5
        {
            v = 0.5
        }

        if v < -0.5
        {
            v = -0.5
        }

        o[i] = v
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func clampAllPlain(a: [..] const f32, o: [..] f32)
{
    for i in o.count
    {
        var v = a[i] * 1
        if v > 0.5
        {
            v = 0.5
        }

        if v < -0.5
        {
            v = -0.5
        }

        o[i] = v
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func largest(a: [..] const f32)->f32
{
    var best = -1_f32
    for value in a
    {
        if value > best
        {
            best = value
        }
    }

    return best
}

#[Swag.Optimize(false), Swag.NoInline]
func largestPlain(a: [..] const f32)->f32
{
    var best = -1_f32
    for value in a
    {
        if value > best
        {
            best = value
        }
    }

    return best
}

func bitsOf(value: f32)->u32 => cast #bit (u32, value)

const NaN      = cast #bit (f32, 0x7FC0_0001_u32)
const Infinity = Swag.F32.Inf

#test
{
    for value in [0_f32, -0.0, 1, 0.5, -0.5, 254.5, 255, 255.5, -1, 1e30, -1e30, NaN, Infinity, -Infinity]
    {
        Swag.require(bitsOf(clampOne(value)) == bitsOf(clampOnePlain(value)))
        Swag.require(bitsOf(clampLoose(value)) == bitsOf(clampLoosePlain(value)))
        Swag.require(cast #bit (u64, clampDouble(value)) == cast #bit (u64, clampDoublePlain(value)))
        for low in [0_f32, -0.0, -1, NaN]
        {
            for high in [0_f32, -0.0, 1, NaN]
            {
                Swag.require(bitsOf(clampBetween(value, low, high)) == bitsOf(clampBetweenPlain(value, low, high)))
            }
        }
    }
}

#test
{
    var a: [70] f32
    for i in 70_u64
    {
        a[i] = cast(f32, cast(s32, i * 37 % 83) - 20) * 0.03125
    }

    a[5]  = -0.0
    a[20] = Infinity
    a[21] = -Infinity
    for n in 71_u64
    {
        var x, y: [70] u8
        var p, q: [70] f32
        clampToBytes(a, x[0 until n])
        clampToBytesPlain(a, y[0 until n])
        clampAll(a, p[0 until n])
        clampAllPlain(a, q[0 until n])
        Swag.require(x == y)
        Swag.require(p == q)
        Swag.require(largest(a[0 until n]) == largestPlain(a[0 until n]))
    }

    // A NaN goes through both tests.
    a[33] = NaN
    var p, q: [70] f32
    clampAll(a, p)
    clampAllPlain(a, q)
    for i in 70_u64
    {
        Swag.require(bitsOf(p[i]) == bitsOf(q[i]))
    }
}

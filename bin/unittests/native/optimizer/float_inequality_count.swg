#global private

// A count of float comparisons adds each comparison's boolean, or the mask of
// a packed compare, instead of selecting `count + 1`. A select on the same
// boolean reads the float compare's flags. Every form must answer as the
// unoptimized comparison does on NaN, on both zeros and on ordinary values:
// `!=` holds for an unordered pair, `==` and the ordered relations do not.

#[Swag.NoInline]
func countNotEqualZero(values: [*] const f32)->u32
{
    var result = 0_u32
    for i in 0 until 8
    {
        if values[i] != 0.0
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceNotEqualZero(values: [*] const f32)->u32
{
    var result = 0_u32
    for i in 0 until 8
    {
        if values[i] != 0.0
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline]
func countEqualZero(values: [*] const f32)->u32
{
    var result = 0_u32
    for i in 0 until 8
    {
        if values[i] == 0.0
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceEqualZero(values: [*] const f32)->u32
{
    var result = 0_u32
    for i in 0 until 8
    {
        if values[i] == 0.0
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline]
func countNotEqual(values: [*] const f64, x: f64, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] != x
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceNotEqual(values: [*] const f64, x: f64, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] != x
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline]
func countEqual(values: [*] const f64, x: f64, count: u64)->u32
{
    var result = 0_u32
    for i in count
    {
        if values[i] == x
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceEqual(values: [*] const f64, x: f64, count: u64)->u32
{
    var result = 0_u32
    for i in count
    {
        if values[i] == x
        {
            result += 1
        }
    }
    return result
}

// An f32 lane counted into 64 bits, downwards.
#[Swag.NoInline]
func countDownNotEqual(values: [*] const f32, x: f32, count: u64)->s64
{
    var result = 0_s64
    for i in count
    {
        if values[i] != x
        {
            result -= 1
        }
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceDownNotEqual(values: [*] const f32, x: f32, count: u64)->s64
{
    var result = 0_s64
    for i in count
    {
        if values[i] != x
        {
            result -= 1
        }
    }
    return result
}

// The boolean itself added, and an ordered relation joined with NaN.
#[Swag.NoInline]
func sumNotEqual(values: [*] const f32, x: f32, count: u64)->u32
{
    var result = 0_u32
    for i in count
    {
        result += cast(u32, values[i] != x)
        result += cast(u32, values[i] > x or values[i] != values[i])
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceSumNotEqual(values: [*] const f32, x: f32, count: u64)->u32
{
    var result = 0_u32
    for i in count
    {
        result += cast(u32, values[i] != x)
        result += cast(u32, values[i] > x or values[i] != values[i])
    }
    return result
}

// An integer comparison counted the same way.
#[Swag.NoInline]
func countIntegerNotEqual(values: [*] const s32, x: s32, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] != x
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceIntegerNotEqual(values: [*] const s32, x: s32, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] != x
        {
            result += 1
        }
    }
    return result
}

#[Swag.NoInline]
func selectNotEqual(a, b: f64, x, y: u64)->u64 => a != b ? x : y
#[Swag.NoInline, Swag.Optimize(false)]
func referenceSelectNotEqual(a, b: f64, x, y: u64)->u64 => a != b ? x : y
#[Swag.NoInline]
func selectEqual(a, b: f32, x: u32)->u32 => a == b ? x + 1 : x
#[Swag.NoInline, Swag.Optimize(false)]
func referenceSelectEqual(a, b: f32, x: u32)->u32 => a == b ? x + 1 : x

#test
{
    let nan32   = cast #bit (f32, 0x7FC00000_u32)
    let negZero = cast #bit (f32, 0x80000000_u32)
    let floats: [12] f32 = [0.0, negZero, 1.0, -1.0, nan32, 0.0, 2.5, -0.5, 0.0, 3.0, negZero, nan32]
    for start in 0 until 5
    {
        let p = ref floats[start]
        Swag.require(countNotEqualZero(p) == referenceNotEqualZero(p))
        Swag.require(countEqualZero(p) == referenceEqualZero(p))
    }
    Swag.require(countNotEqualZero(ref floats[0]) == 5)
    Swag.require(countEqualZero(ref floats[0]) == 3)

    let nan64                = cast #bit (f64, 0x7FF8000000000000_u64)
    let negZero64            = cast #bit (f64, 0x8000000000000000_u64)
    let doubles:    [10] f64 = [0.0, negZero64, 1.0, nan64, -1.0, 0.0, 1.0, nan64, 2.0, negZero64]
    let doubleKeys: [5] f64  = [0.0, negZero64, 1.0, nan64, 3.0]
    for x in doubleKeys
    {
        Swag.require(countNotEqual(ref doubles[0], x, 10) == referenceNotEqual(ref doubles[0], x, 10))
        Swag.require(countEqual(ref doubles[0], x, 10) == referenceEqual(ref doubles[0], x, 10))
    }
    Swag.require(countNotEqual(ref doubles[0], nan64, 10) == 10)
    Swag.require(countEqual(ref doubles[0], nan64, 10) == 0)
    Swag.require(countEqual(ref doubles[0], negZero64, 10) == 4)

    let floatKeys: [5] f32 = [0.0, negZero, 1.0, nan32, -0.5]
    for x in floatKeys
    {
        Swag.require(countDownNotEqual(ref floats[0], x, 12) == referenceDownNotEqual(ref floats[0], x, 12))
        Swag.require(sumNotEqual(ref floats[0], x, 12) == referenceSumNotEqual(ref floats[0], x, 12))
    }
    Swag.require(countDownNotEqual(ref floats[0], negZero, 12) == -7)

    let integers: [8] s32 = [3, 0, -3, 3, 7, 3, -1, 3]
    Swag.require(countIntegerNotEqual(ref integers[0], 3, 8) == referenceIntegerNotEqual(ref integers[0], 3, 8))
    Swag.require(countIntegerNotEqual(ref integers[0], 3, 8) == 4)

    for a in doubleKeys
    {
        for b in doubleKeys
        {
            Swag.require(selectNotEqual(a, b, 3, 5) == referenceSelectNotEqual(a, b, 3, 5))
        }
    }
    for a in floatKeys
    {
        for b in floatKeys
        {
            Swag.require(selectEqual(a, b, 7) == referenceSelectEqual(a, b, 7))
        }
    }
    Swag.require(selectNotEqual(nan64, nan64, 3, 5) == 3)
    Swag.require(selectNotEqual(0.0, negZero64, 3, 5) == 5)
    Swag.require(selectEqual(nan32, nan32, 7) == 7)
    Swag.require(selectEqual(0.0, negZero, 7) == 8)
}

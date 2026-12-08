#global private

// A branch on a float `==` or `!=` jumps on the compare's own flags, one jump
// on parity and one on equality, instead of testing the boolean the two
// flags were folded into. Every sense must answer as the unoptimized
// comparison does on NaN, on both zeros and on ordinary values.

#[Swag.NoInline]
func equalArm(a, b: f32)->u32
{
    if a == b
    {
        return 1
    }
    return 2
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceEqualArm(a, b: f32)->u32
{
    if a == b
    {
        return 1
    }
    return 2
}

#[Swag.NoInline]
func notEqualArm(a, b: f64)->u32
{
    if a != b
    {
        return 3
    }
    return 4
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceNotEqualArm(a, b: f64)->u32
{
    if a != b
    {
        return 3
    }
    return 4
}

// The length of a vector scaled by its largest component, which guards a
// zero scale before dividing by it.
#[Swag.NoInline]
func scaledLength(x, y: f32)->f32
{
    let scale = Swag.max(Swag.abs(x), Swag.abs(y))
    if scale == 0
    {
        return 0
    }
    return scale * Swag.sqrt(((x / scale) * (x / scale)) + ((y / scale) * (y / scale)))
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceScaledLength(x, y: f32)->f32
{
    let scale = Swag.max(Swag.abs(x), Swag.abs(y))
    if scale == 0
    {
        return 0
    }
    return scale * Swag.sqrt(((x / scale) * (x / scale)) + ((y / scale) * (y / scale)))
}

#[Swag.NoInline]
func countEqualOrSkip(values: [*] const f64, x: f64, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] != x
        {
            continue
        }
        result += i + 1
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceCountEqualOrSkip(values: [*] const f64, x: f64, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] != x
        {
            continue
        }
        result += i + 1
    }
    return result
}

#[Swag.NoInline]
func sumUnequal(values: [*] const f32, x: f32, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] == x
        {
            continue
        }
        result += i + 1
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceSumUnequal(values: [*] const f32, x: f32, count: u64)->u64
{
    var result = 0_u64
    for i in count
    {
        if values[i] == x
        {
            continue
        }
        result += i + 1
    }
    return result
}

#test
{
    let nan32             = cast #bit (f32, 0x7FC00000_u32)
    let negZero32         = cast #bit (f32, 0x80000000_u32)
    let floats:  [6] f32  = [0.0, negZero32, 1.0, -1.0, nan32, 2.5]
    for a in floats
    {
        for b in floats
        {
            Swag.require(equalArm(a, b) == referenceEqualArm(a, b))
            if a == a and b == b
            {
                Swag.require(scaledLength(a, b) == referenceScaledLength(a, b))
            }
        }
    }
    for x in floats
    {
        Swag.require(sumUnequal(ref floats[0], x, 6) == referenceSumUnequal(ref floats[0], x, 6))
    }
    Swag.require(sumUnequal(ref floats[0], nan32, 6) == 21)
    Swag.require(sumUnequal(ref floats[0], 0.0, 6) == 18)
    Swag.require(equalArm(nan32, nan32) == 2)
    Swag.require(equalArm(0.0, negZero32) == 1)
    Swag.require(scaledLength(0.0, negZero32) == 0)
    Swag.require(scaledLength(3.0, -4.0) == 5)

    let nan64            = cast #bit (f64, 0x7FF8000000000000_u64)
    let negZero64        = cast #bit (f64, 0x8000000000000000_u64)
    let doubles: [6] f64 = [0.0, negZero64, 1.0, nan64, -1.0, 1.0]
    for a in doubles
    {
        for b in doubles
        {
            Swag.require(notEqualArm(a, b) == referenceNotEqualArm(a, b))
        }
        Swag.require(countEqualOrSkip(ref doubles[0], a, 6) == referenceCountEqualOrSkip(ref doubles[0], a, 6))
    }
    Swag.require(notEqualArm(nan64, nan64) == 3)
    Swag.require(notEqualArm(negZero64, 0.0) == 4)
    Swag.require(countEqualOrSkip(ref doubles[0], 1.0, 6) == 9)
    Swag.require(countEqualOrSkip(ref doubles[0], nan64, 6) == 0)
    Swag.require(countEqualOrSkip(ref doubles[0], negZero64, 6) == 3)
}

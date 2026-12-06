#global private

// Each unrolled arm compares against the same zero. Register allocation can
// give every arm's zero one register, and the later arms must still see zero
// there even when a comparison reads it from the other side.
#[Swag.NoInline]
func countNonZero(values: [*] f32)->u32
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
func referenceNonZero(values: [*] f32)->u32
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

// The zero is built once per loop entry and stays in its register across
// iterations, including the ones that store it.
#[Swag.NoInline]
func clampNegative(values: [*] f64, count: u64)
{
    for i in 0 until count
    {
        if values[i] < 0.0
        {
            values[i] = 0.0
        }
    }
}

#[Swag.NoInline]
func scaled(x: f64)->f64
{
    return x * 2.0 - 1.0
}

// A call between two comparisons may clobber the register holding zero.
#[Swag.NoInline]
func sumScaledPositive(values: [*] f64, count: u64)->f64
{
    var total = 0.0_f64
    for i in 0 until count
    {
        if values[i] > 0.0
        {
            total += scaled(values[i])
        }
    }
    return total
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceScaledPositive(values: [*] f64, count: u64)->f64
{
    var total = 0.0_f64
    for i in 0 until count
    {
        if values[i] > 0.0
        {
            total += scaled(values[i])
        }
    }
    return total
}

// The zero register also carries a running value in some iterations.
#[Swag.NoInline]
func signChanges(values: [*] f32, count: u64)->u32
{
    var result   = 0_u32
    var previous = 0.0_f32
    for i in 0 until count
    {
        let value = values[i]
        if (value < 0.0) != (previous < 0.0)
        {
            result += 1
        }
        previous = value
    }
    return result
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceSignChanges(values: [*] f32, count: u64)->u32
{
    var result   = 0_u32
    var previous = 0.0_f32
    for i in 0 until count
    {
        let value = values[i]
        if (value < 0.0) != (previous < 0.0)
        {
            result += 1
        }
        previous = value
    }
    return result
}

#test
{
    let nan     = cast #bit (f32, 0x7FC00000_u32)
    let negZero = cast #bit (f32, 0x80000000_u32)
    let samples: [12] f32 = [0.0, negZero, 1.0, -1.0, nan, 0.0, 2.5, -0.5, 0.0, 3.0, negZero, -7.0]
    for start in 0 until 5
    {
        Swag.require(countNonZero(ref samples[start]) == referenceNonZero(ref samples[start]))
        Swag.require(signChanges(ref samples[start], 8) == referenceSignChanges(ref samples[start], 8))
    }

    var values: [9] f64 = [1.5, -2.0, 0.0, -0.25, 4.0, -8.0, 3.0, 0.5, -1.0]
    Swag.require(sumScaledPositive(ref values[0], 9) == referenceScaledPositive(ref values[0], 9))
    clampNegative(ref values[0], 9)
    for v in values
    {
        Swag.require(v >= 0.0)
    }
    Swag.require(values[0] == 1.5 and values[1] == 0.0 and values[4] == 4.0 and values[8] == 0.0)
    clampNegative(ref values[0], 0)
    Swag.require(sumScaledPositive(ref values[0], 9) == referenceScaledPositive(ref values[0], 9))
}

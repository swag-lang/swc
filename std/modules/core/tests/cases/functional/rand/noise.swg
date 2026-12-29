#global #[Swag.StrictSafety]
#global private

using Swag

func assertNoise(value, expected: f32)
{
    Swag.require(Math.isEqualEpsilon(value, expected, 0.00001_f32))
    Swag.require(value >= -1_f32 and value <= 1_f32)
}

#test
{
    assertNoise(Noise.perlin(0.25, 0.75, 1337), -0.20206681_f32)
    assertNoise(Noise.perlin(-1.25, 2.5, -42), 0.11906130_f32)
    assertNoise(Noise.perlin(0.25, 0.75, 1.5, 1337), 0.15634045_f32)
    assertNoise(Noise.perlin(-1.25, 2.5, -3.75, -42), 0.59066623_f32)

    assertNoise(Noise.value(0.25, 0.75, 1337), -0.09263688_f32)
    assertNoise(Noise.value(-1.25, 2.5, -42), 0.06757706_f32)
    assertNoise(Noise.value(0.25, 0.75, 1.5, 1337), 0.01064112_f32)
    assertNoise(Noise.value(-1.25, 2.5, -3.75, -42), 0.05278684_f32)

    Swag.require(Noise.perlin(0_f32, 0_f32, 1337) == 0_f32)
    Swag.require(Noise.perlin(0_f32, 0_f32, 0_f32, 1337) == 0_f32)
}

// The packed forms give the noise of their components.
#test
{
    Swag.require(Noise.perlin([0.25, 0.75]) == Noise.perlin(0.25, 0.75))
    Swag.require(Noise.perlin([0.25, 0.75, 1.5], 7) == Noise.perlin(0.25, 0.75, 1.5, 7))
    Swag.require(Noise.value([0.25, 0.75]) == Noise.value(0.25, 0.75))
    Swag.require(Noise.value([0.25, 0.75, 1.5], 7) == Noise.value(0.25, 0.75, 1.5, 7))
}

// The numbers without state are in their range, spread over it, and change with each argument.
#test
{
    var sum = 0.0_f32
    for i in 1000_u32
    {
        let number = Noise.random(i, 3)
        Swag.require(number >= 0 and number <= 1)
        sum += number
    }

    Swag.require(Math.isEqualEpsilon(sum / 1000, 0.5, 0.03))
    Swag.require(Noise.random(1, 2, 3) == Noise.random(1, 2, 3))
    Swag.require(Noise.random(1, 2, 3) != Noise.random(2, 1, 3) and Noise.random(1, 2, 3) != Noise.random(1, 2, 4))
}

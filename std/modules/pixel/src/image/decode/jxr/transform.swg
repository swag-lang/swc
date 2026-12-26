#global #[Swag.StrictSafety, Swag.NeverLocks]

//! JPEG XR inverse lifting and quantizer scaling (ITU-T T.832 clauses 9.8–9.10).
#global namespace Jxr

using Swag, Core, Core.Errors

internal const TransformOrder: [16]u8 = [0, 8, 4, 13, 2, 15, 3, 14, 1, 12, 5, 9, 7, 11, 6, 10]

internal func dequantizationStep(quantizer: u8, scaled: bool, shift: u32)->s64
{
    let value = cast(u32, quantizer)
    if not value
    {
        return 1
    }

    let mantissa = 16 + (value & 15)
    let exponent = value >> 4
    if scaled
    {
        return cast(s64, value < 16 ? value << shift : mantissa << (exponent - 1 + shift))
    }

    if value < 32
    {
        return cast(s64, (value + 3) >> 2)
    }

    return cast(s64, value < 48 ? (mantissa + 1) >> 1 : mantissa << (exponent - 3))
}

#[Swag.Inline]
internal func quantizeCoefficient(value, step: s64)->s64 fail
{
    let bound = 0x7FFFFFFF_s64 / step
    if value < -bound or value > bound
    {
        fail InvalidFormatError{"JPEG XR coefficient exceeds the supported range"}
    }

    return value * step
}

#[Swag.Inline]
internal func liftEven(samples: *[16] s64, i, j, k, l: u64, round: s64)
{
    let a    = (deref samples)[i] + (deref samples)[l]
    let b    = (deref samples)[j] - (deref samples)[k]
    let half = (a - b + round) >> 1
    let c    = half - (deref samples)[l]
    let d    = half - (deref samples)[k]
    (deref samples)[i] = a - d
    (deref samples)[j] = b + c
    (deref samples)[k] = c
    (deref samples)[l] = d
}

#[Swag.Inline]
private func liftOdd(samples: *[16] s64, i, j, k, l: u64)
{
    var a = (deref samples)[i] - (deref samples)[k]
    var b = (deref samples)[j] + (deref samples)[l]
    var c = (deref samples)[k] + ((a + 1) >> 1)
    var d = (deref samples)[l] - (b >> 1)
    a                  -= (3 * b + 4) >> 3
    b                  += (3 * a + 4) >> 3
    c                  -= (3 * d + 4) >> 3
    d                  += (3 * c + 4) >> 3
    c                  -= (b + 1) >> 1
    d                  = ((a + 1) >> 1) - d
    (deref samples)[i] = a - d
    (deref samples)[j] = b + c
    (deref samples)[k] = c
    (deref samples)[l] = d
}

#[Swag.Inline]
private func liftOddOdd(samples: *[16] s64)
{
    let pairA = (deref samples)[15] + (deref samples)[10]
    let pairB = (deref samples)[14] - (deref samples)[11]
    let halfA = pairA >> 1
    let halfB = pairB >> 1
    var a     = (deref samples)[10] - halfA
    var b     = (deref samples)[11] + halfB
    a                   -= (b * 3 + 3) >> 3
    b                   += (a * 3 + 3) >> 2
    a                   -= (b * 3 + 4) >> 3
    a                   += halfA
    b                   -= halfB
    (deref samples)[10] = a
    (deref samples)[11] = -b
    (deref samples)[14] = -pairB - b
    (deref samples)[15] = pairA - a
}

internal func inverse4x4(input: *const ([16] s64))->[16] s64
{
    var samples: [16] s64
    for index in TransformOrder.count
    {
        samples[TransformOrder[index]] = (deref input)[index]
    }

    liftEven(ref samples, 0, 1, 4, 5, 1)
    liftOdd(ref samples, 2, 3, 6, 7)
    liftOdd(ref samples, 8, 12, 9, 13)
    liftOddOdd(ref samples)
    liftEven(ref samples, 0, 3, 12, 15, 0)
    liftEven(ref samples, 5, 6, 9, 10, 0)
    liftEven(ref samples, 1, 2, 13, 14, 0)
    liftEven(ref samples, 4, 7, 8, 11, 0)
    return samples
}

internal func inverseLow(input: *const ([16]s64), width, height: u32)->[16]s64
{
    if width == 4
    {
        return inverse4x4(input)
    }

    var values = deref input
    if height == 4
    {
        values[0] -= (values[4] + 1) >> 1
        values[4] += values[0]
        liftEven(ref values, 4, 6, 5, 7, 0)
        let middle = values[5]
        values[5] = values[6]
        values[6] = middle
    }

    liftEven(ref values, 0, 1, 2, 3, 0)
    let middle = values[1]
    values[1] = values[2]
    values[2] = middle
    return values
}

internal func inverseColor(luma, first, second: s64)->[3] s64
{
    let green = luma - ((-first) >> 1)
    let red   = green - first - ((second + 1) >> 1)
    return [red, green, red + second]
}

internal func sampleByte(value: s64, scaled: bool)->u8
{
    let sample = scaled ? (value + 3) >> 3 : value
    return cast(u8, Math.clamp(sample + 128, 0, 255))
}

#[Swag.Inline]
internal func sampleWord(value: s64, shift: u32, scaled: bool)->u16
{
    let sample = scaled ? (value + 4) >> 3 : value
    return cast(u16, Math.clamp((sample + (32768_s64 >> shift)) << shift, 0, 65535))
}

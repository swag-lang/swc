#global #[Swag.StrictSafety, Swag.NeverLocks]

//! Format: High dynamic range part of the ASTC block decoder.
//! Supported: The six HDR endpoint modes, and conversion of interpolated samples to half floats.
//! Role: This file expands logarithmic endpoints for the shared ASTC block reader.
//
#global namespace TextureBlocks

using Core, Core.Math

const AstcLargest   = 0xFFF_s32
const AstcOneInLogs = 0x780_s32     // Twelve-bit code of the value one.

#[Swag.Inline]
private func bitOf(value, index: s32)->s32 => (value >> index) & 1

// Scales both endpoints from twelve to sixteen bits.
private func widenAstcEndpoints(first, second: [4] s32)->[2] Simd.U32x4
{
    var result: #returntype
    for channel in 4
    {
        result[0][channel] = cast(u32, Math.clamp(first[channel], 0, AstcLargest)) << 4
        result[1][channel] = cast(u32, Math.clamp(second[channel], 0, AstcLargest)) << 4
    }

    return result
}

// Exchanges red with the channel that holds the largest component.
private func swapMajorComponent(color: *[4] s32, major: s32)
{
    if major
    {
        swap(ref (deref color)[0], ref (deref color)[major])
    }
}

// Mode 7: one color and a common subtraction for the darker endpoint.
private func astcScaledHdrEndpoints(v: [8] s32)->[2] Simd.U32x4
{
    const Shifts: [6] s32 = [1, 1, 2, 3, 4, 5]
    let packed = ((v[0] & 0xC0) >> 6) | ((v[1] & 0x80) >> 5) | ((v[2] & 0x80) >> 4)
    var major: s32
    var mode   = 5_s32
    if (packed & 0xC) != 0xC
    {
        major = packed >> 2
        mode  = packed & 3
    }
    else if packed != 0xF
    {
        major = packed & 3
        mode  = 4
    }

    // Spread the free bits over the components as the mode directs.
    let bit0  = bitOf(v[1], 6)
    let bit1  = bitOf(v[1], 5)
    let bit2  = bitOf(v[2], 6)
    let bit3  = bitOf(v[2], 5)
    let bit4  = bitOf(v[3], 7)
    let bit5  = bitOf(v[3], 6)
    let bit6  = bitOf(v[3], 5)
    let hot   = 1_s32 << cast(u32, mode)
    var red   = v[0] & 0x3F
    var green = v[1] & 0x1F
    var blue  = v[2] & 0x1F
    var scale = v[3] & 0x1F
    if hot & 0x30
    {
        green |= bit0 << 6
    }

    if hot & 0x3A
    {
        green |= bit1 << 5
    }

    if hot & 0x30
    {
        blue |= bit2 << 6
    }

    if hot & 0x3A
    {
        blue |= bit3 << 5
    }

    if hot & 0x3D
    {
        scale |= bit6 << 5
    }

    if hot & 0x2D
    {
        scale |= bit5 << 6
    }

    if hot & 0x04
    {
        scale |= bit4 << 7
    }

    if hot & 0x3B
    {
        red |= bit4 << 6
    }

    if hot & 0x04
    {
        red |= bit3 << 6
    }

    if hot & 0x10
    {
        red |= bit5 << 7
    }

    if hot & 0x0F
    {
        red |= bit2 << 7
    }

    if hot & 0x05
    {
        red |= bit1 << 8
    }

    if hot & 0x0A
    {
        red |= bit0 << 8
    }

    if hot & 0x05
    {
        red |= bit0 << 9
    }

    if hot & 0x02
    {
        red |= bit6 << 9
    }

    if hot & 0x01
    {
        red |= bit3 << 10
    }

    if hot & 0x02
    {
        red |= bit5 << 10
    }

    let shift = cast(u32, Shifts[mode])
    red   <<= shift
    green <<= shift
    blue  <<= shift
    scale <<= shift
    if mode != 5
    {
        green = red - green
        blue  = red - blue
    }

    var second: [4] s32 = [red, green, blue, AstcOneInLogs]
    swapMajorComponent(ref second, major)
    return widenAstcEndpoints([second[0] - scale, second[1] - scale, second[2] - scale, AstcOneInLogs], second)
}

// Modes 11, 14 and 15: two colors, coded as offsets from their largest component.
private func astcDirectHdrEndpoints(v: [8] s32)->[2] Simd.U32x4
{
    const OffsetBits: [8] s32 = [7, 6, 7, 6, 5, 6, 5, 6]
    let major = ((v[4] & 0x80) >> 7) | ((v[5] & 0x80) >> 6)
    if major == 3
    {
        return widenAstcEndpoints([v[0] << 4, v[2] << 4, (v[4] & 0x7F) << 5, AstcOneInLogs], [v[1] << 4, v[3] << 4, (v[5] & 0x7F) << 5, AstcOneInLogs])
    }

    let mode = ((v[1] & 0x80) >> 7) | ((v[2] & 0x80) >> 6) | ((v[3] & 0x80) >> 5)
    let bit0 = bitOf(v[2], 6)
    let bit1 = bitOf(v[3], 6)
    let bit2 = bitOf(v[4], 6)
    let bit3 = bitOf(v[5], 6)
    let bit4 = bitOf(v[4], 5)
    let bit5 = bitOf(v[5], 5)
    let hot  = 1_s32 << cast(u32, mode)
    var a    = v[0] | ((v[1] & 0x40) << 2)
    var b0   = v[2] & 0x3F
    var b1   = v[3] & 0x3F
    var c    = v[1] & 0x3F
    var d0   = v[4] & 0x7F
    var d1   = v[5] & 0x7F
    if hot & 0xA4
    {
        a |= bit0 << 9
    }

    if hot & 0x08
    {
        a |= bit2 << 9
    }

    if hot & 0x50
    {
        a |= bit4 << 9
    }

    if hot & 0x50
    {
        a |= bit5 << 10
    }

    if hot & 0xA0
    {
        a |= bit1 << 10
    }

    if hot & 0xC0
    {
        a |= bit2 << 11
    }

    if hot & 0x04
    {
        c |= bit1 << 6
    }

    if hot & 0xE8
    {
        c |= bit3 << 6
    }

    if hot & 0x20
    {
        c |= bit2 << 7
    }

    if hot & 0x5B
    {
        b0 |= bit0 << 6
        b1 |= bit1 << 6
    }

    if hot & 0x12
    {
        b0 |= bit2 << 7
        b1 |= bit3 << 7
    }

    // The offsets keep their low bits, whose highest one is a sign.
    let sign = 1_s32 << cast(u32, OffsetBits[mode] - 1)
    d0 = ((d0 & (2 * sign - 1)) ^ sign) - sign
    d1 = ((d1 & (2 * sign - 1)) ^ sign) - sign

    let scale = 1_s32 << cast(u32, (mode >> 1) ^ 3)
    a  *= scale
    b0 *= scale
    b1 *= scale
    c  *= scale
    d0 *= scale
    d1 *= scale
    var first:  [4] s32 = [a - c, a - b0 - c - d0, a - b1 - c - d1, AstcOneInLogs]
    var second: [4] s32 = [a, a - b0, a - b1, AstcOneInLogs]
    swapMajorComponent(ref first, major)
    swapMajorComponent(ref second, major)
    return widenAstcEndpoints(first, second)
}

// Expands the values of an HDR endpoint mode to two RGBA endpoints of sixteen bits. They are
// logarithmic, except the alpha of mode 14.
func astcHdrEndpoints(mode: u32, v: [8] s32)->[2] Simd.U32x4
{
    switch mode
    {
    case 2:
        let ordered = v[1] >= v[0]
        let low     = ordered ? v[0] << 4 : (v[1] << 4) + 8
        let high    = ordered ? v[1] << 4 : (v[0] << 4) - 8
        return widenAstcEndpoints([low, low, low, AstcOneInLogs], [high, high, high, AstcOneInLogs])

    case 3:
        let wide = (v[0] & 0x80) != 0
        let low  = wide ? ((v[1] & 0xE0) << 4) | ((v[0] & 0x7F) << 2) : ((v[1] & 0xF0) << 4) | ((v[0] & 0x7F) << 1)
        let high = low + (wide ? (v[1] & 0x1F) << 2 : (v[1] & 0x0F) << 1)
        return widenAstcEndpoints([low, low, low, AstcOneInLogs], [high, high, high, AstcOneInLogs])

    case 7:
        return astcScaledHdrEndpoints(v)
    }

    var result = astcDirectHdrEndpoints(v)
    if mode == 14
    {
        result[0][3] = cast(u32, v[6]) * 257
        result[1][3] = cast(u32, v[7]) * 257
    }
    else if mode == 15
    {
        let selector = cast(u32, ((v[6] >> 7) & 1) | ((v[7] >> 6) & 2))
        var low      = v[6] & 0x7F
        var high     = v[7] & 0x7F
        if selector == 3
        {
            low  <<= 5
            high <<= 5
        }
        else
        {
            let sign = 32_s32 >> selector
            low  |= (high << (selector + 1)) & 0x780
            high = ((high & (0x3F >> selector)) ^ sign) - sign
            low  <<= 4 - selector
            high = low + high * (1_s32 << (4 - selector))
        }

        result[0][3] = cast(u32, Math.clamp(low, 0, AstcLargest)) << 4
        result[1][3] = cast(u32, Math.clamp(high, 0, AstcLargest)) << 4
    }

    return result
}

// Converts sixteen-bit logarithmic samples, five exponent bits above a piecewise linear mantissa.
#[Swag.Inline]
func astcLogarithmsToHalves(values: Simd.U32x4)->Simd.U32x4
{
    const LargestHalf = cast(Simd.S32x4, [0x7BFF_s32, 0x7BFF, 0x7BFF, 0x7BFF])

    // Each piece of the mantissa is steeper than the one before it, so the highest line holds.
    let mantissa = cast #bit(Simd.S32x4, values & 0x7FF)
    let linear   = Math.max(Math.max(mantissa * 3_s32, mantissa * 4_s32 - 512_s32), mantissa * 5_s32 - 2048_s32)
    let halves   = cast #bit(Simd.S32x4, (values >> 11) << 10) | (linear >> 3)
    return cast #bit(Simd.U32x4, Math.min(halves, LargestHalf))
}

// Converts UNORM16 samples, truncating the bits that a half float cannot hold.
#[Swag.Inline]
func astcNormalizedToHalves(values: Simd.U32x4)->Simd.U32x4
{
    // A 32-bit float holds each sample over 65536 exactly, and its exponent is 112 above the one of a half float.
    let floats = cast(Simd.F32x4, cast #bit(Simd.S32x4, values)) * (1.0_f32 / 65536.0_f32)
    let normal = (cast #bit(Simd.U32x4, floats) >> 13) - (112_u32 << 10)
    const Four = cast(Simd.U32x4, [4_u32, 4, 4, 4])
    const Full = cast(Simd.U32x4, [0xFFFF_u32, 0xFFFF, 0xFFFF, 0xFFFF])
    const One = cast(Simd.U32x4, [0x3C00_u32, 0x3C00, 0x3C00, 0x3C00])
    let halves = Simd.select(values < Four, values << 8, normal)
    return Simd.select(values == Full, One, halves)
}

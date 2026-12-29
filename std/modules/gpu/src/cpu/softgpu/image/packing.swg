#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global export

using Core

// Converts a float to the nearest 16-bit half float, ties to even.
//
// Overflow gives infinity, magnitudes below half the smallest subnormal give a signed zero, and a
// NaN gives a quiet NaN of the same sign. The result is the half float bit pattern.
func floatToHalf(value: f32)->u32
{
    let bits = cast #bit (u32, value)
    return ((bits >> 16) & 0x8000) | encodeSmallFloat(bits & 0x7FFFFFFF, 10)
}

// Converts a 16-bit half float bit pattern, in its low 16 bits, to the `f32` of the same value.
public func halfToFloat(half: u32)->f32
{
    // A normal half float only needs its exponent rebased and its fields moved.
    let magnitudeBits = half & 0x7FFF
    if magnitudeBits >= 0x400 and magnitudeBits < 0x7C00
    {
        return cast #bit (f32, ((half & 0x8000) << 16) | ((magnitudeBits + 0x1C000) << 13))
    }

    let magnitude = decodeSmallFloat(half & 0x7FFF, 10)
    return (half & 0x8000) != 0 ? -magnitude : magnitude
}

// Returns the four lanes of `value`, read at once.
#[Swag.Trusted("the four fields of a 'Vector4' are one after the other")]
internal func vectorLanes(value: Math.Vector4)->Math.Simd.F32x4 => Math.Simd.load(ref value.x)

// Returns the vector made of the four lanes.
#[Swag.Trusted("the four fields of a 'Vector4' are one after the other")]
internal func lanesVector(lanes: Math.Simd.F32x4)->Math.Vector4
{
    var result: Math.Vector4
    Math.Simd.store(ref result.x, lanes)
    return result
}

// Converts four 16-bit half floats, the first one in the low bits of `source`, as
// [[Gpu.SoftGpu.Image.halfToFloat]] does.
internal func halvesToFloats(source: u64)->Math.Vector4
{
    // Normal half floats and zeros only need their exponents rebased and their fields moved.
    let packed    = Math.Simd.splat(source)
    let halves    = Swag.vecWidenLo(cast #bit(Math.Simd.U16x8, packed))
    let magnitude = halves & 0x7FFF_u32
    let zero      = magnitude == Math.Simd.splat(0_u32)
    let normal    = (magnitude - 0x400_u32) < Math.Simd.splat(0x7800_u32)
    if Swag.vecAll(zero | normal)
    {
        let bits = ((halves & 0x8000_u32) << 16) | (((magnitude + 0x1C000_u32) << 13) & ~zero)
        return lanesVector(cast #bit(Math.Simd.F32x4, bits))
    }

    return {
        halfToFloat(cast(u32, source & 0xFFFF)),
        halfToFloat(cast(u32, (source >> 16) & 0xFFFF)),
        halfToFloat(cast(u32, (source >> 32) & 0xFFFF)),
        halfToFloat(cast(u32, source >> 48))}
}

// Packs two floats as half floats: `value.x` in the low 16 bits (GLSL.std.450 `PackHalf2x16`).
func packHalf2x16(value: Math.Vector2)->u32 => floatToHalf(value.x) | (floatToHalf(value.y) << 16)

// Unpacks two half floats, the low 16 bits first (GLSL.std.450 `UnpackHalf2x16`).
func unpackHalf2x16(packed: u32)->Math.Vector2 => {halfToFloat(packed & 0xFFFF), halfToFloat(packed >> 16)}

// Packs four floats as unsigned normalized bytes: `value.x` in the lowest byte (GLSL.std.450 `PackUnorm4x8`).
//
// Each component is clamped to zero to one and rounded to nearest even after scaling by 255; NaN
// reads as zero.
func packUnorm4x8(value: Math.Vector4)->u32
{
    return toUnorm(value.x, 255) |
           (toUnorm(value.y, 255) << 8) |
           (toUnorm(value.z, 255) << 16) |
           (toUnorm(value.w, 255) << 24)
}

// Unpacks four unsigned normalized bytes, the lowest first, as `byte / 255` (GLSL.std.450 `UnpackUnorm4x8`).
func unpackUnorm4x8(packed: u32)->Math.Vector4
{
    return {
        cast(f32, packed & 0xFF) / 255,
        cast(f32, (packed >> 8) & 0xFF) / 255,
        cast(f32, (packed >> 16) & 0xFF) / 255,
        cast(f32, packed >> 24) / 255}
}

// Packs four floats as signed normalized bytes: `value.x` in the lowest byte (GLSL.std.450 `PackSnorm4x8`).
//
// Each component is clamped to minus one to one and rounded to nearest even after scaling by 127.
func packSnorm4x8(value: Math.Vector4)->u32
{
    let x = cast(u32, cast #wrap (u8, toSnorm(value.x, 127)))
    let y = cast(u32, cast #wrap (u8, toSnorm(value.y, 127)))
    let z = cast(u32, cast #wrap (u8, toSnorm(value.z, 127)))
    let w = cast(u32, cast #wrap (u8, toSnorm(value.w, 127)))
    return x | (y << 8) | (z << 16) | (w << 24)
}

// Unpacks four signed normalized bytes, the lowest first, as `max(byte / 127, -1)` (GLSL.std.450 `UnpackSnorm4x8`).
func unpackSnorm4x8(packed: u32)->Math.Vector4
{
    return {
        Math.max(cast(f32, cast #wrap (s8, packed & 0xFF)) / 127, -1),
        Math.max(cast(f32, cast #wrap (s8, (packed >> 8) & 0xFF)) / 127, -1),
        Math.max(cast(f32, cast #wrap (s8, (packed >> 16) & 0xFF)) / 127, -1),
        Math.max(cast(f32, cast #wrap (s8, packed >> 24)) / 127, -1)}
}

// Packs two floats as unsigned normalized 16-bit integers: `value.x` in the low half (GLSL.std.450 `PackUnorm2x16`).
func packUnorm2x16(value: Math.Vector2)->u32 => toUnorm(value.x, 65535) | (toUnorm(value.y, 65535) << 16)

// Unpacks two unsigned normalized 16-bit integers, the low half first, as `value / 65535` (GLSL.std.450 `UnpackUnorm2x16`).
func unpackUnorm2x16(packed: u32)->Math.Vector2
{
    return {cast(f32, packed & 0xFFFF) / 65535, cast(f32, packed >> 16) / 65535}
}

// Packs two floats as signed normalized 16-bit integers: `value.x` in the low half (GLSL.std.450 `PackSnorm2x16`).
func packSnorm2x16(value: Math.Vector2)->u32
{
    let x = cast(u32, cast #wrap (u16, toSnorm(value.x, 32767)))
    let y = cast(u32, cast #wrap (u16, toSnorm(value.y, 32767)))
    return x | (y << 16)
}

// Unpacks two signed normalized 16-bit integers, the low half first, as `max(value / 32767, -1)` (GLSL.std.450 `UnpackSnorm2x16`).
func unpackSnorm2x16(packed: u32)->Math.Vector2
{
    return {
        Math.max(cast(f32, cast #wrap (s16, packed & 0xFFFF)) / 32767, -1),
        Math.max(cast(f32, cast #wrap (s16, packed >> 16)) / 32767, -1)}
}

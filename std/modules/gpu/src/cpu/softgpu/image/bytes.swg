#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// Little-endian access to texel bytes and the float to integer conversions of stored texels.

#[Swag.Inline]
func readU16(source: [..] const u8, offset: u64)->u32 => cast(u32, Math.readLittleEndian!{u16}(source, offset))

#[Swag.Inline]
func readF32(source: [..] const u8, offset: u64)->f32 => cast #bit (f32, Math.readLittleEndian!{u32}(source, offset))

#[Swag.Inline]
func writeU16(destination: [..] u8, offset: u64, value: u32)
{
    Math.writeLittleEndian!{u16}(destination, offset, cast #wrap (u16, value))
}

// Converts a float to a texture integer: negative and NaN values become zero and large ones saturate.
func toUint(value: f32)->u32
{
    if Math.isNaN(value) or value <= 0
    {
        return 0
    }

    if value >= 4294967040.0
    {
        return 0xFFFFFFFF
    }

    return cast(u32, value)
}

// Converts a float to an unsigned normalized integer of `scale` + 1 steps, ties to even.
func toUnorm(value: f32, scale: f32)->u32 => cast(u32, Math.roundEven(Math.saturate(value) * scale))

// Converts a float to a signed normalized integer in `-scale` to `scale`, ties to even.
func toSnorm(value: f32, scale: f32)->s32 => cast(s32, Math.roundEven(Math.clamp(value, -1, 1) * scale))

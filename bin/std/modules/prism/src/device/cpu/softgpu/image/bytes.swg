#global namespace SoftGpu.Image
#global internal

// Little-endian access to texel bytes and the float to integer conversions of stored texels.

#[Swag.Inline]
func readU16(source: [*] const u8)->u32 => cast(u32, source[0]) | (cast(u32, source[1]) << 8)

#[Swag.Inline]
func readU32(source: [*] const u8)->u32
{
    return cast(u32, source[0]) |
           (cast(u32, source[1]) << 8) |
           (cast(u32, source[2]) << 16) |
           (cast(u32, source[3]) << 24)
}

#[Swag.Inline]
func writeU16(destination: [*] u8, value: u32)
{
    destination[0] = cast #wrap (u8, value & 0xFF)
    destination[1] = cast #wrap (u8, (value >> 8) & 0xFF)
}

#[Swag.Inline]
func writeU32(destination: [*] u8, value: u32)
{
    destination[0] = cast #wrap (u8, value & 0xFF)
    destination[1] = cast #wrap (u8, (value >> 8) & 0xFF)
    destination[2] = cast #wrap (u8, (value >> 16) & 0xFF)
    destination[3] = cast #wrap (u8, value >> 24)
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

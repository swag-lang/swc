#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Two packed samples per pixel, ordered by unsigned depth followed by color for depth ties.
struct AlphaLayers { nearest, second: u64 }

// The two samples of a pixel that has none.
const EmptyAlphaLayer = 0xFFFFFFFFFFFFFFFF_u64

func unpackAlphaLayer(key: u64)->F32x4
{
    let color = cast(u32, key)
    let mantissa: F32x3 = [cast(f32, color & 255), cast(f32, (color >> 8) & 255), cast(f32, (color >> 16) & 255)]
    let scale = cast #bit (f32, (((color >> 24) & 31) + 104) << 23)
    let alpha = cast(f32, cast(u32, key >> 29) & 2047) / 2047
    return withAlpha(mantissa * scale, alpha * alpha)
}

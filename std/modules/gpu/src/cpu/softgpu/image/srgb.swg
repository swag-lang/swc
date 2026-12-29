#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// Conversion between 8-bit sRGB codes and linear light.
//
// Decoding reads [[CpuTexel.SrgbToLinear]], the exact IEC 61966-2-1 curve rounded once to `f32`. Encoding is
// defined by that table: the code whose decoded value is nearest to the linear input, a tie going
// to the higher code, with the input clamped to zero to one and NaN read as zero. The two are
// therefore exact inverses on every code, and the encoder needs no power function.

// Returns the linear value of an 8-bit sRGB code from zero to 255.
#[Swag.Inline]
func srgbToLinear(code: u32)->f32 => CpuTexel.SrgbToLinear[code]

// Returns the 8-bit sRGB code nearest to a linear value.
func linearToSrgb(value: f32)->u32
{
    if Math.isNaN(value) or value <= 0
    {
        return 0
    }

    if value >= 1
    {
        return 255
    }

    var low:  u32 = 0
    var high: u32 = 255
    while low < high
    {
        let middle    = (low + high + 1) / 2
        let threshold = (srgbToLinear(middle - 1) + srgbToLinear(middle)) * 0.5
        if value >= threshold
        {
            low = middle
        }
        else
        {
            high = middle - 1
        }
    }

    return low
}

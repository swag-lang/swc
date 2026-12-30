//! Applies SVG mask coverage to the sampled picture.
#global #[Swag.StrictSafety]
#global namespace Svg

using Core

// Multiplies the alpha of `target` by the alpha or the luminance that `mask` painted.
internal func applyMask(target: *Image, mask: *const Image, alphaOnly: bool)
{
    const AlphaOffset = Core.BIG_ENDIAN ? 0_u64 : 3_u64
    let targetPixels = target.pixels.toSlice()
    let maskPixels   = mask.pixels.toSlice()
    for y in cast(u64, target.height)
    {
        let targetRow = y * cast(u64, target.rowStride)
        let maskRow   = y * cast(u64, mask.rowStride)
        let output    = targetPixels[targetRow until targetRow + cast(u64, target.rowStride)]
        let source    = maskPixels[maskRow until maskRow + cast(u64, mask.rowStride)]
        for x in cast(u64, target.width)
        {
            let offset   = x * 4
            let color    = Slice.loadAt!{Color}(source, offset)
            var coverage = cast(f32, color.a)
            if not alphaOnly
            {
                coverage *= (0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b) / 255
            }

            output[offset + AlphaOffset] = cast(u8, output[offset + AlphaOffset] * coverage / 255 + 0.5)
        }
    }
}

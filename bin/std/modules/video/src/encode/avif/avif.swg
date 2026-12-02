//! Format: AVIF still image with a single native AV1 palette key frame.
//! Role: Adapts the fixed SDR palette encoder to Pixel's image encoder registry.
#global namespace Avif
#global internal

using Core, Core.Errors, Pixel

private const EncodeFormat = ImageFormat{"AVIF - AV1 Image File Format", ".avif"}

// Registers the native `.avif` still encoder with [[Pixel.Image]].
//
// The encoder accepts untagged Gray8 and RGB8 sRGB samples and dimensions
// up to 4096 pixels per axis and 8,912,896 pixels in one tile. Its 8×8
// palettes preserve blocks with no more
// than eight luma values and, for RGB8, up to eight blue-red pairs. More
// complex blocks are quantized. Gray8 uses AV1 Main monochrome and RGB8
// uses AV1 High with full-range identity samples and adaptive probabilities.
// [[Video.Avif.EncodeOptions]] controls the compact RGB8 palette search.
// Call during startup before encoding from worker threads. Registration is idempotent.
public func registerImageEncoder()
{
    Image.registerEncoder!{Encoder}()
}

// Configures the native AVIF image writer.
public struct EncodeOptions
{
    // Spend more encoding time selecting RGB8 palettes across the picture.
    // The total squared RGB error stays within the default palette encoder's
    // error for the same source. Blocks already represented exactly remain exact.
    public compact = false
}

private struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => EncodeFormat

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: any?) fail
    {
        let color = image.pixelFormat == .RGB8
        if (image.pixelFormat != .Gray8 and not color) or image.metadata.count
        {
            fail UnsupportedFormatError{"AVIF still encoding requires untagged Gray8 or RGB8 samples"}
        }
        var compact: bool
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail UnsupportedFormatError{"AVIF encoder options must be Avif.EncodeOptions"}
            }
            let settings = cast(const *EncodeOptions, options.buffer)
            compact = settings.compact
        }
        if compact and not color
        {
            fail UnsupportedFormatError{"AVIF compact palette encoding requires RGB8 samples"}
        }

        let width  = cast(u32, image.width)
        let height = cast(u32, image.height)
        let pixels  = image.pixels.toSlice()
        var payload: Array!{u8}
        if compact
        {
            payload = try encodeCompactAv1(width, height, pixels, bottomUp: true)
        }
        else if color
        {
            payload = try encodeAv1!{true, true}(width, height, pixels, bottomUp: true)
        }
        else
        {
            payload = try encodeAv1(width, height, pixels, bottomUp: true)
        }
        try Heif.writeAvif(buffer, width, height, cast(u8, imageLevel(width, height)), payload.toSlice(), color)
    }
}

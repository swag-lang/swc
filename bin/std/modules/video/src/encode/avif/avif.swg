//! Format: AVIF still image with a single native AV1 palette key frame.
//! Role: Adapts the fixed SDR palette encoder to Pixel's image encoder registry.
#global namespace Avif
#global internal

using Core, Core.Errors, Pixel

private const EncodeFormat = ImageFormat{"AVIF - AV1 Image File Format", ".avif"}

// Registers the native `.avif` still encoder with [[Pixel.Image]].
//
// The encoder accepts untagged Gray8 and RGB8 sRGB samples and dimensions
// from 1 to 1024 pixels each. Its 8×8 palettes preserve blocks with no more
// than eight luma values and, for RGB8, up to eight blue-red pairs. More
// complex blocks are quantized. Gray8 uses AV1 Main monochrome and RGB8
// uses AV1 High with full-range identity samples. No format options are used.
// Call during startup before encoding from worker threads. Registration is idempotent.
public func registerImageEncoder()
{
    Image.registerEncoder!{Encoder}()
}

private struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => EncodeFormat

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: any?) fail
    {
        let color = image.pixelFormat == .RGB8
        if (image.pixelFormat != .Gray8 and not color) or image.metadata.count or options
        {
            fail UnsupportedFormatError{"AVIF still encoding requires untagged Gray8 or RGB8 samples and no format options"}
        }

        let width  = cast(u32, image.width)
        let height = cast(u32, image.height)
        let pixels  = image.pixels.toSlice()
        let payload = color ? (try encodeAv1!{true}(width, height, pixels, bottomUp: true)) :
                              (try encodeAv1(width, height, pixels, bottomUp: true))
        try Heif.writeAvif(buffer, width, height, cast(u8, imageLevel(width, height)), payload.toSlice(), color)
    }
}

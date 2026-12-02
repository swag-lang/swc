//! Format: AVIF still image with a single native AV1 monochrome key frame.
//! Role: Adapts the fixed SDR palette encoder to Pixel's image encoder registry.
#global namespace Avif
#global internal

using Core, Core.Errors, Pixel

private const EncodeFormat = ImageFormat{"AVIF - AV1 Image File Format", ".avif"}

// Registers the native `.avif` still encoder with [[Pixel.Image]].
//
// The encoder accepts untagged Gray8 sRGB samples and dimensions from 1 to 1024
// pixels each. The single AV1 Main monochrome key frame uses a local palette
// of up to eight values per 8×8 block. Blocks with eight or fewer source values
// are exact and more complex blocks are quantized. No format options are used.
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
        if image.pixelFormat != .Gray8 or image.metadata.count or options
        {
            fail UnsupportedFormatError{"AVIF still encoding requires untagged Gray8 samples and no format options"}
        }

        let width  = cast(u32, image.width)
        let height = cast(u32, image.height)
        let payload = try encodeAv1(width, height, image.pixels.toSlice(), bottomUp: true)
        try Heif.writeAvif(buffer, width, height, cast(u8, imageLevel(width, height)), payload.toSlice())
    }
}

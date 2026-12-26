//! Format: X11 X Window Dump encoder.
//! Supported: Gray8, RGB8, and BGR8 written as 32-bit TrueColor ZPixmap.
//! Not supported: Alpha, indexed images, and encoder options.
//! Role: Writes big-endian XWD headers and a little-endian, top-down RGB raster.
#global #[Swag.StrictSafety]
#global namespace Xwd

using Core, Core.Errors

private const OutputHeaderWords = 25_u64
private const OutputHeaderSize  = OutputHeaderWords * 4 + 1

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"XWD - X Window Dump", ".xwd"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        if options
        {
            fail BadParameterError{"XWD encoder does not take options"}
        }

        if image.width <= 0 or image.height <= 0 or not image.isValid()
        {
            fail InvalidFormatError{"XWD encoding requires a valid image"}
        }

        if image.pixelFormat != .Gray8 and image.pixelFormat != .RGB8 and image.pixelFormat != .BGR8
        {
            fail UnsupportedFormatError{"XWD encoding accepts Gray8, RGB8, and BGR8; alpha and indexed formats are unsupported"}
        }

        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        if width > cast(u64, Swag.U32.Max) / 4 or height > cast(u64, Swag.U32.Max)
        {
            fail UnsupportedFormatError{"XWD dimensions exceed the 32-bit raster limits"}
        }

        let stride = width * 4
        if height > (cast(u64, Swag.U32.Max) - OutputHeaderSize) / stride
        {
            fail UnsupportedFormatError{"XWD raster exceeds the 32-bit file size limit"}
        }

        let rasterBytes = stride * height
        result.grow(OutputHeaderSize + rasterBytes)

        // XWD header fields are always big-endian. Pixel words use little-endian
        // storage so the masks describe bytes [B, G, R, unused].
        var words: [25] u32 = [
            cast(u32, OutputHeaderSize), 7, 2, 24,
            cast(u32, width), cast(u32, height), 0, 0,
            32, 0, 32, 32,
            cast(u32, stride), 4, 0x00FF0000, 0x0000FF00, 0x000000FF,
            8, 256, 0,
            cast(u32, width), cast(u32, height), 0, 0, 0]
        for index in words.count
        {
            words[index] = Math.nativeToBigEndian(words[index])
        }

        Slice.copy(result.reserveInPlace(OutputHeaderWords * 4), Slice.asBytes(words[0 until OutputHeaderWords]))
        result.reserveInPlace(1)[0] = 0

        let target       = result.reserveInPlace(rasterBytes)
        let source       = image.pixels.toSlice()
        let sourceStride = cast(u64, image.rowStride)
        let gray         = image.pixelFormat == .Gray8
        let bgr          = image.pixelFormat == .BGR8
        for y in height
        {
            let src = source[(height - y - 1) * sourceStride until (height - y) * sourceStride]
            let dst = target[y * stride until (y + 1) * stride]
            if gray
            {
                for x in width
                {
                    Math.writeLittleEndian(dst, x * 4, cast(u32, src[x]) * 0x0001_0101)
                }

                continue
            }

            for x in width
            {
                let pixel = src[x * 3 until x * 3 + 3]
                let first = cast(u32, pixel[0])
                let last  = cast(u32, pixel[2])
                let blue  = bgr ? first : last
                let red   = bgr ? last : first
                Math.writeLittleEndian(dst, x * 4, blue | cast(u32, pixel[1]) << 8 | red << 16)
            }
        }
    }
}

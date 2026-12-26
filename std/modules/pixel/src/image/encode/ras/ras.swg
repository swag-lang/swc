//! Format: Sun Rasterfile encoder.
//! Supported: Uncompressed Gray8 and RGB8/BGR8 images without a color map.
//! Not supported: Alpha, indexed data, and RLE output.
//! Role: Writes standard Sun Rasterfile headers and 16-bit-aligned rows.
#global #[Swag.StrictSafety]
#global namespace Ras

using Core, Core.Errors

private const EncoderHeaderSize = 32_u64
private const EncoderMagic      = 0x59A6_6A95_u32

// Selects optional Sun Rasterfile encoder features.
public struct EncodeOptions
{
    public rle = false     // Byte-run encoding is not currently supported.
}

// Encodes one Gray8, RGB8, or BGR8 image as an uncompressed Sun Rasterfile.
internal struct Encoder {}

private func writeHeader(result: *ConcatBuffer, width, height, depth, dataLength, kind: u32)
    where ends result.firstBucket
{
    var words: [8] u32 = [EncoderMagic, width, height, depth, dataLength, kind, 0, 0]
    for index in words.count
    {
        words[index] = Math.nativeToBigEndian(words[index])
    }

    Slice.copy(result.reserveInPlace(EncoderHeaderSize), Slice.asBytes(words[0 to]))
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"RAS - Sun Rasterfile", ".ras;.sun;.sunras"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result
    {
        var encodeOptions: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"Sun Raster encoder options must be Ras.EncodeOptions"}
            }

            encodeOptions = assume cast(EncodeOptions, options)
        }

        if encodeOptions.rle
        {
            fail UnsupportedFormatError{"Sun Raster RLE encoding is not supported"}
        }

        if image.width <= 0 or
           image.height <= 0 or
           not image.pixels.buffer or
           not image.isValid()
        {
            fail InvalidFormatError{"Sun Raster encoding requires a valid image"}
        }

        let grayscale = image.pixelFormat == .Gray8
        if not grayscale and image.pixelFormat != .RGB8 and image.pixelFormat != .BGR8
        {
            fail UnsupportedFormatError{"Sun Raster encoding accepts Gray8, RGB8, and BGR8; alpha and indexed formats are unsupported"}
        }

        let channels  = grayscale ? 1_u64 : 3_u64
        let rowBytes  = cast(u64, image.width) * channels
        let rowStride = (rowBytes + 1) & ~1_u64
        let height    = cast(u64, image.height)
        if rowStride > cast(u64, Swag.U32.Max) or height > cast(u64, Swag.U32.Max) / rowStride
        {
            fail UnsupportedFormatError{"Sun Raster image exceeds the 32-bit data length"}
        }

        let rasterBytes = rowStride * height
        result.grow(EncoderHeaderSize + rasterBytes)
        writeHeader(result,
                    cast(u32, image.width),
                    cast(u32, image.height),
                    grayscale ? 8_u32 : 24_u32,
                    cast(u32, rasterBytes),
                    grayscale ? 1_u32 : 3_u32)

        let target = result.reserveInPlace(rasterBytes)
        Slice.clear(target)
        let source = image.pixels.toSlice()
        for y in height
        {
            let src = source[(height - y - 1) * cast(u64, image.rowStride) to][until rowBytes]
            let dst = target[y * rowStride to][until rowBytes]
            if grayscale
            {
                Slice.copy(dst, src)
            }
            else if image.pixelFormat == .RGB8
            {
                Slice.copy(dst, src)
            }
            else
            {
                for x in cast(u64, image.width)
                {
                    dst[x * 3]     = src[x * 3 + 2]
                    dst[x * 3 + 1] = src[x * 3 + 1]
                    dst[x * 3 + 2] = src[x * 3]
                }
            }
        }
    }
}

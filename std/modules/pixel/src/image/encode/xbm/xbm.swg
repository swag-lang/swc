#global #[Swag.StrictSafety]

//! Format: X BitMap (XBM) source encoder.
//! Supported: Monochrome output thresholded from Gray8 pixels.
//! Role: Writes LSB-first, byte-padded rows as an X11 C initializer.
#global namespace Xbm

using Core, Core.Errors

// Encodes one Gray8 image as an XBM source header.
internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"XBM - X BitMap", ".xbm"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        if options
        {
            fail BadParameterError{"XBM encoder does not take options"}
        }

        if image.width <= 0 or
           image.height <= 0 or
           not image.pixels.buffer or
           image.rowStride < image.width or
           image.pixels.count < image.byteCount
        {
            fail InvalidFormatError{"XBM encoding requires a valid Gray8 image"}
        }

        if image.pixelFormat != .Gray8
        {
            fail UnsupportedFormatError{"XBM encoding accepts only Gray8 images"}
        }

        let width    = cast(u32, image.width)
        let height   = cast(u32, image.height)
        let rowBytes = (cast(u64, width) + 7) / 8
        Format.append(result, "#define swag_width %\n#define swag_height %\nstatic unsigned char swag_bits[] = {\n", width, height)

        let source = image.pixels.toSlice()
        for y in height
        {
            let row = source[cast(u64, height - y - 1) * cast(u64, image.rowStride) to]
            result.addBytes("    ")
            for byteIndex in rowBytes
            {
                var packed: u8
                for bit in 8_u32
                {
                    let x = byteIndex * 8 + bit
                    if x < width and row[x] < 128
                    {
                        packed |= 1_u8 << cast(u8, bit)
                    }
                }

                if byteIndex
                {
                    result.addBytes(", ")
                }

                Format.append(result, "%", packed)
            }

            result.addBytes(",\n")
        }

        result.addBytes("};\n")
    }
}

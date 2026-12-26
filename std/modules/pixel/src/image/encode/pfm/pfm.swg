#global #[Swag.StrictSafety]

//! Format: Portable FloatMap (PFM).
//! Supported: GrayF32 and RGBF32 in either byte order.
//! Role: Writes binary32 samples in bottom-up order and declares their byte order.
#global namespace Pfm
#global private

using Swag, Core, Core.Errors

// Selects the byte order of the encoded IEEE binary32 samples.
public struct EncodeOptions
{
    public bigEndian: bool
}

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"PFM - Portable FloatMap", ".pfm"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: maybe any) fail
        where ends buf.firstBucket
    {
        if img.pixelFormat != .GrayF32 and img.pixelFormat != .RGBF32
        {
            fail UnsupportedFormatError{"PFM encoding requires GrayF32 or RGBF32 pixels"}
        }

        var settings: EncodeOptions
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"PFM encoder options must be Pfm.EncodeOptions"}
            }

            settings = assume cast(EncodeOptions, options)
        }

        // Maximum header length for two positive s32 dimensions and a signed unit scale.
        const HeaderCapacity = 30_u64
        buf.grow(img.byteCount + HeaderCapacity)
        buf.addBytes(img.pixelFormat == .GrayF32 ? "Pf\n" : "PF\n")
        Format.append(buf, "% %\n", cast(u32, img.width), cast(u32, img.height))
        buf.addBytes(settings.bigEndian ? "1.0\n" : "-1.0\n")

        // Pixel and PFM both start with the bottom row. Copy bit patterns, including
        // signed zeros, infinities and NaNs, without floating-point operations.
        let source = img.pixels.toSlice()[until img.byteCount]
        let target = buf.reserveInPlace(img.byteCount)
        if settings.bigEndian == Core.BIG_ENDIAN
        {
            Slice.copy(target, source)
        }
        else
        {
            Dpx.swapSampleBytes!{32}(source.buffer, target.buffer, img.byteCount / 4)
        }
    }
}

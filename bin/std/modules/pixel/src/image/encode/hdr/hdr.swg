#global #[Swag.Proven(.BoundCheck)]
//! Format: Radiance RGBE HDR encoder.
//! Supported: GrayF32 and RGBF32, written as raw or planar RLE RGBE scanlines.
//! Not supported: Alpha, negative values, non-finite samples, and dimensions above 32767.
//! Role: Writes a top-down Radiance image using Swag's native RGBE conversion.
#global namespace Hdr

using Core, Core.Errors

internal struct Encoder {}

private func encodePixel(red, green, blue: f32, target: [*] u8) fail
{
    if not Math.isFinite(red) or not Math.isFinite(green) or not Math.isFinite(blue)
    {
        fail UnsupportedFormatError{"Radiance HDR encoding does not support non-finite samples"}
    }

    if red < 0 or green < 0 or blue < 0
    {
        fail UnsupportedFormatError{"Radiance HDR encoding does not support negative samples"}
    }

    let maximum = Math.max(red, Math.max(green, blue))
    if maximum == 0
    {
        target[0] = 0
        target[1] = 0
        target[2] = 0
        target[3] = 0
        return
    }

    // The highest set bit of a subnormal supplies its missing leading 1.
    let bits     = cast #bit(u32, maximum)
    let field    = cast(s32, bits >> Swag.F32.MantBits)
    var exponent = field + Swag.F32.Bias + 1
    if not field
    {
        let significandBits = cast(s32, 32 - Math.leadingZeros(bits))
        exponent += significandBits - Swag.F32.MantBits
    }

    let biasedExponent = exponent + 128
    if biasedExponent < 1 or biasedExponent > 255
    {
        fail UnsupportedFormatError{"Radiance HDR sample is outside the RGBE exponent range"}
    }

    let scale = Math.pow(2.0_f64, cast(f64, 8 - exponent))
    target[0] = cast(u8, Math.min(255.0_f64, Math.floor(cast(f64, red) * scale)))
    target[1] = cast(u8, Math.min(255.0_f64, Math.floor(cast(f64, green) * scale)))
    target[2] = cast(u8, Math.min(255.0_f64, Math.floor(cast(f64, blue) * scale)))
    target[3] = cast(u8, biasedExponent)
}

private func writePlaneRle(result: *ConcatBuffer, row: [*] const u8, width: u64, channel: u64)
{
    var x: u64
    while x < width
    {
        var run = 1_u64
        while x + run < width and run < 127 and row[(x + run) * 4 + channel] == row[x * 4 + channel]
        {
            run += 1
        }

        if run >= 3
        {
            result.addBytes([cast(u8, 128 + run), row[x * 4 + channel]])
            x += run
            continue
        }

        let start = x
        x += run
        while x < width and x - start < 128
        {
            run = 1
            while x + run < width and run < 3 and row[(x + run) * 4 + channel] == row[x * 4 + channel]
            {
                run += 1
            }

            if run >= 3
            {
                break
            }

            let available = 128 - (x - start)
            x += Math.min(run, available)
        }

        let count = x - start
        result.addBytes([cast(u8, count)])
        for i in count
        {
            result.addBytes([row[(start + i) * 4 + channel]])
        }
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"Radiance HDR - RGBE", ".hdr;.rgbe"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
    {
        if options
        {
            fail BadParameterError{"Radiance HDR encoder does not take options"}
        }

        if image.width <= 0 or image.height <= 0 or not image.isValid()
        {
            fail InvalidFormatError{"Radiance HDR encoding requires a valid image"}
        }

        if image.pixelFormat != .GrayF32 and image.pixelFormat != .RGBF32
        {
            fail UnsupportedFormatError{"Radiance HDR encoding accepts GrayF32 and RGBF32; alpha is unsupported"}
        }

        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        if width > 32767 or height > cast(u64, Swag.U32.Max)
        {
            fail UnsupportedFormatError{"Radiance HDR encoding supports widths up to 32767"}
        }

        result.addBytes("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n")
        Format.append(result, "-Y % +X %\n", cast(u32, height), cast(u32, width))
        let source       = cast([*] const f32, image.pixels.storage())
        let sourceStride = cast(u64, image.rowStride) / 4
        let channels     = image.pixelFormat == .GrayF32 ? 1_u64 : 3_u64
        var rowBytes: Array!{u8}
        rowBytes.resize(width * 4)
        let rowStorage = unwrap rowBytes.buffer

        for y in height
        {
            let src = source + (height - y - 1) * sourceStride
            for x in width
            {
                let red   = src[x * channels]
                let green = channels == 1 ? red : src[x * channels + 1]
                let blue  = channels == 1 ? red : src[x * channels + 2]
                try encodePixel(red, green, blue, rowStorage + x * 4)
            }

            if width < 8
            {
                result.addBytes(rowBytes.toSlice())
            }
            else
            {
                result.addBytes([2_u8, 2, cast(u8, width >> 8), cast(u8, width)])
                for channel in 4
                {
                    writePlaneRle(result, rowStorage, width, channel)
                }
            }
        }
    }
}

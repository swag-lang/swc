//! Format: Radiance RGBE HDR encoder.
//! Supported: GrayF32 and RGBF32, written as raw or planar RLE RGBE scanlines.
//! Not supported: Alpha, negative values, non-finite samples, and dimensions above 32767.
//! Role: Writes a top-down Radiance image using Swag's native RGBE conversion.
#global namespace Hdr

using Core, Core.Errors

internal struct Encoder {}

// Rows encoded by one worker cover at most this many RGBE bytes.
private const BandBytes = 512_u64 * 1024

private const MaxBandWorkers = 16_u64

private struct EncodeSource
{
    pixels:   [*] const f32
    stride:   u64
    width:    u64
    height:   u64
    channels: u64
}

// Writes the RGBE bytes of one pixel, each in its own plane of `width` bytes.
#[Swag.Inline]
private func encodePixel(red, green, blue: f32, target: [*] u8, width: u64) fail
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
        target[0]         = 0
        target[width]     = 0
        target[width * 2] = 0
        target[width * 3] = 0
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

    // Build the power of two directly. Every product is exact and below 256.
    let scale = cast #bit(f64, cast(u64, 8 - exponent - Swag.F64.Bias) << Swag.F64.MantBits)
    target[0]         = cast(u8, cast(u32, cast(f64, red) * scale))
    target[width]     = cast(u8, cast(u32, cast(f64, green) * scale))
    target[width * 2] = cast(u8, cast(u32, cast(f64, blue) * scale))
    target[width * 3] = cast(u8, biasedExponent)
}

// Compresses one plane of a row and returns the end of the written bytes.
//
// The output needs at most `maxPlaneBytes(width)` bytes.
private func writePlaneRle(output: [*] u8, plane: [*] const u8, width: u64)->[*] u8
{
    var target = output
    var x: u64
    while x < width
    {
        var run = 1_u64
        while x + run < width and run < 127 and plane[x + run] == plane[x]
        {
            run += 1
        }

        if run >= 3
        {
            target[0] = cast(u8, 128 + run)
            target[1] = plane[x]
            target    += 2
            x         += run
            continue
        }

        let start = x
        x += run
        while x < width and x - start < 128
        {
            run = 1
            while x + run < width and run < 3 and plane[x + run] == plane[x]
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
        target[0] = cast(u8, count)
        Memory.copy(target + 1, plane + start, count)
        target += count + 1
    }

    return target
}

// A literal adds one byte for up to 128 samples, and a run never costs more than its samples.
#[Swag.Inline]
private func maxPlaneBytes(width: u64)->u64 => width + width / 128 + 2

// Encodes the rows from `first` until `end`, counted from the top of the image.
private func encodeBand(source: *const EncodeSource, first, end: u64, result: *Array!{u8}) fail
{
    let width    = source.width
    let channels = source.channels
    let rowBytes = width < 8 ? width * 4 : 4 + 4 * maxPlaneBytes(width)
    result.reserve((end - first) * rowBytes)
    let output = unwrap result.buffer
    var target = output

    var planes: Array!{u8}
    planes.reserve(width * 4)
    let row = unwrap planes.buffer
    for y in first until end
    {
        let src = source.pixels + (source.height - y - 1) * source.stride
        for x in width
        {
            let pixel = src + x * channels
            let red   = pixel[0]
            let green = channels == 1 ? red : pixel[1]
            let blue  = channels == 1 ? red : pixel[2]
            try encodePixel(red, green, blue, row + x, width)
        }

        if width < 8
        {
            for x in width
            {
                for channel in 4
                {
                    target[x * 4 + channel] = row[channel * width + x]
                }
            }

            target += width * 4
            continue
        }

        target[0] = 2
        target[1] = 2
        target[2] = cast(u8, width >> 8)
        target[3] = cast(u8, width & 0xFF)
        target    += 4
        for channel in 4
        {
            target = writePlaneRle(target, row + channel * width, width)
        }
    }

    result.resizeUninitialized(cast(u64, target - output))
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

        if image.colorEncoding == .Srgb
        {
            var light = image
            light.convertColorEncoding(.Linear)
            try .encode(result, light, options)
            return
        }

        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        if width > 32767 or height > cast(u64, Swag.U32.Max)
        {
            fail UnsupportedFormatError{"Radiance HDR encoding supports widths up to 32767"}
        }

        result.addBytes("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n")
        Format.append(result, "-Y % +X %\n", cast(u32, height), cast(u32, width))
        var source = EncodeSource{
            pixels: cast([*] const f32, image.pixels.storage()),
            stride: cast(u64, image.rowStride) / 4,
            width: width,
            height: height,
            channels: image.pixelFormat == .GrayF32 ? 1_u64 : 3_u64}

        let allocator = Swag.getContext().allocator
        let allocatorType: typeinfo = Swag.Allocator
        let shared    = allocator and Swag.kindOf(allocator) == allocatorType
        let workers   = shared ? Math.clamp(cast(u64, Swag.workerCount()), 1_u64, MaxBandWorkers) : 1_u64
        let rows      = Math.max(1_u64, BandBytes / (width * 4))
        var bands:         [MaxBandWorkers] Array!{u8}
        let output    = cast([*] Array!{u8}, bands)

        // One band per worker bounds the memory held besides the result.
        for var start = 0_u64; start < height; start += rows * workers
        {
            let count = Math.min(workers, (height - start + rows - 1) / rows)
            if count == 1
            {
                try encodeBand(ref source, start, Math.min(height, start + rows), output)
            }
            else
            {
                // Report the failure that comes first in the image.
                var errors: [MaxBandWorkers] Swag.Error
                parallel for |ref source, output, start, rows, allocator, ref errors| index in count
                {
                    Memory.withAllocator(unwrap allocator)
                    {
                        let first = start + index * rows
                        catch encodeBand(ref source, first, Math.min(source.height, first + rows), output + index) as e
                        {
                            errors[index].capture(e)
                        }
                    }
                }

                for index in count
                {
                    try errors[index].raise()
                }
            }

            for index in count
            {
                result.addBytes(output[index].toSlice())
            }
        }
    }
}

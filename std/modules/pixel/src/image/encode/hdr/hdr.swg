//! Format: Radiance RGBE HDR encoder.
//! Supported: GrayF32 and RGBF32, written as raw or planar RLE RGBE scanlines.
//! Not supported: Alpha, negative values, non-finite samples, and dimensions above 32767.
//! Role: Writes a top-down Radiance image using Swag's native RGBE conversion.
#global #[Swag.StrictSafety]
#global namespace Hdr

using Core, Core.Errors

internal struct Encoder {}

// Rows encoded by one worker cover at most this many RGBE bytes.
private const BandBytes = 512_u64 * 1024

private const MaxBandWorkers = 16_u64

private struct EncodeSource
{
    #[Swag.View]
    pixels:   [..] const u8
    stride:   u64     // Bytes from a row to the next one.
    width:    u64
    height:   u64
    channels: u64
    rows:     u64     // Rows of a band.
}

// What one worker made of its band.
private struct BandResult
{
    size:  u64
    error: Swag.Error
}

// Returns the RGBE bytes of one pixel, red in the lowest one.
#[Swag.Inline]
private func encodePixel(red, green, blue: f32)->u32 fail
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
        return 0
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
    return cast(u32, cast(f64, red) * scale) |
           (cast(u32, cast(f64, green) * scale) << 8) |
           (cast(u32, cast(f64, blue) * scale) << 16) |
           (cast(u32, biasedExponent) << 24)
}

// Compresses one plane of a row and returns the count of the written bytes.
//
// The output needs at most `maxPlaneBytes(plane.count)` bytes.
private func writePlaneRle(output: [..] u8, plane: [..] const u8)->u64
{
    let width = plane.count
    var at, x: u64
    while x < width
    {
        var run    = 1_u64
        let rest   = plane[x until Math.min(width, x + 127)]
        let sample = rest[0]
        while run < rest.count and rest[run] == sample
        {
            run += 1
        }

        if run >= 3
        {
            output[at]     = cast(u8, 128 + run)
            output[at + 1] = sample
            at             += 2
            x              += run
            continue
        }

        let start = x
        x += run
        while x < width and x - start < 128
        {
            let next = plane[x until Math.min(width, x + 3)]
            run = next.count > 1 and next[1] == next[0] ? 2 : 1
            if run == 2 and next.count > 2 and next[2] == next[0]
            {
                break
            }

            let available = 128 - (x - start)
            x += Math.min(run, available)
        }

        let count   = x - start
        let literal = output[at until at + 1 + count]
        literal[0] = cast(u8, count)
        Slice.copy(literal[1 to], plane[start until x])
        at += count + 1
    }

    return at
}

// A literal adds one byte for up to 128 samples, and a run never costs more than its samples.
#[Swag.Inline]
private func maxPlaneBytes(width: u64)->u64 => width + width / 128 + 2

// The most bytes that one row takes.
private func maxRowBytes(width: u64)->u64 => width < 8 ? width * 4 : 4 + 4 * maxPlaneBytes(width)

// Encodes the rows from `first` until `end`, counted from the top of the image, and returns the count of the written bytes.
//
// `output` has `maxRowBytes` bytes for each row, and `planes` four bytes for each pixel of a row.
private func encodeBand(source: *const EncodeSource, first, end: u64, output, planes: [..] u8)->u64 fail
{
    let width    = source.width
    let channels = source.channels
    let red      = planes[0 until width]
    let green    = planes[width until width * 2]
    let blue     = planes[width * 2 until width * 3]
    let exponent = planes[width * 3 until width * 4]
    var at: u64
    for y in first until end
    {
        let start = (source.height - y - 1) * source.stride
        let row   = source.pixels[start until start + width * channels * 4]
        for x in width
        {
            var value: u32
            if channels == 1
            {
                let gray = Slice.loadAt!{f32}(row, x * 4)
                value = try encodePixel(gray, gray, gray)
            }
            else
            {
                let pixel = row[x * 12 until x * 12 + 12]
                value = try encodePixel(Slice.loadAt!{f32}(pixel, 0), Slice.loadAt!{f32}(pixel, 4), Slice.loadAt!{f32}(pixel, 8))
            }

            red[x]      = cast(u8, value & 255)
            green[x]    = cast(u8, (value >> 8) & 255)
            blue[x]     = cast(u8, (value >> 16) & 255)
            exponent[x] = cast(u8, value >> 24)
        }

        if width < 8
        {
            for x in width
            {
                output[at + x * 4]     = red[x]
                output[at + x * 4 + 1] = green[x]
                output[at + x * 4 + 2] = blue[x]
                output[at + x * 4 + 3] = exponent[x]
            }

            at += width * 4
            continue
        }

        output[at]     = 2
        output[at + 1] = 2
        output[at + 2] = cast(u8, width >> 8)
        output[at + 3] = cast(u8, width & 0xFF)
        at             += 4
        for channel in 4_u64
        {
            at += writePlaneRle(output[at to], planes[channel * width until (channel + 1) * width])
        }
    }

    return at
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"Radiance HDR - RGBE", ".hdr;.rgbe"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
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
        let rows  = Math.max(1_u64, BandBytes / (width * 4))
        let shape = EncodeSource{
            pixels: image.pixels.toSlice(),
            stride: cast(u64, image.rowStride),
            width: width,
            height: height,
            channels: image.pixelFormat == .GrayF32 ? 1_u64 : 3_u64,
            rows: rows}

        let source: *const EncodeSource = ref shape
        let workers   = Math.clamp(cast(u64, Swag.workerCount()), 1_u64, MaxBandWorkers)
        let bandBytes = Math.min(rows, height) * maxRowBytes(width)
        let workBytes = bandBytes + width * 4

        // One band per worker bounds the memory held besides the result.
        var work: Array!{u8}
        work.resizeUninitialized(Math.min(workers, (height + rows - 1) / rows) * workBytes)
        let parts = Swag.partsOf(work.toSlice(), workBytes)
        for var start = 0_u64; start < height; start += rows * workers
        {
            let count = Math.min(workers, (height - start + rows - 1) / rows)
            var bands: [MaxBandWorkers] BandResult
            if count == 1
            {
                let part = parts[0]
                bands[0].size = try encodeBand(source, start, Math.min(height, start + rows), part[until bandBytes], part[bandBytes to])
            }
            else
            {
                // Report the failure that comes first in the image.
                parallel for |source, parts, start, bandBytes, ref bands| index in count
                {
                    let rows  = source.rows
                    let first = start + index * rows
                    let part  = parts[index]
                    bands[index].size = catch encodeBand(source, first, Math.min(source.height, first + rows), part[until bandBytes], part[bandBytes to]) as e
                    {
                        bands[index].error.capture(e)
                        continue
                    }
                }

                for index in count
                {
                    try bands[index].error.raise()
                }
            }

            for index in count
            {
                result.addBytes(parts[index][until bands[index].size])
            }
        }
    }
}

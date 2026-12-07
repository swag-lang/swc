//! Format: Radiance high-dynamic-range image.
//! Supported: RGBE pixels, planar scanline RLE, legacy runs and all axis orientations.
//! Role: Decodes linear RGB samples into floating-point Pixel images.
//
#global namespace Hdr

using Core, Core.Errors

private const HeaderLimit       = 64_u64 * 1024
private const MetadataSignature = 0x4542_4752_u32     // RGBE

private const ExponentScale = #run
{
    var scales: [256] f32
    for exponent in 1 until 256
    {
        if exponent < 10
        {
            // The scale 2^(E - 136) is subnormal for exponents 1 to 9.
            scales[exponent] = cast #bit(f32, 1_u32 << (exponent + 13))
        }
        else
        {
            scales[exponent] = cast #bit(f32, cast(u32, exponent - 9) << 23)
        }
    }

    return scales
}

private struct Axis
{
    horizontal: bool
    increasing: bool
    length:     s32
}

private struct Input
{
    bytes:  [..] const u8
    offset: u64
}

private impl Input
{
    mtd read(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count - .offset
        {
            fail InvalidFormatError{"Radiance pixel data is truncated"}
        }

        let start = .offset
        .offset += count
        return .bytes[start until .offset]
    }

    mtd readLine()->string fail
    {
        let start = .offset
        let end   = Math.min(.bytes.count, HeaderLimit)
        while .offset < end and .bytes[.offset] != 10
        {
            .offset += 1
        }

        if .offset == end
        {
            fail InvalidFormatError{"Radiance header exceeds its limit or has an unterminated line"}
        }

        let stop = .offset
        .offset += 1
        if stop > start and .bytes[stop - 1] == 13
        {
            return cast(string, .bytes[start until stop - 1])
        }

        return cast(string, .bytes[start until stop])
    }
}

private func readAxis(line: string, offset: *u64)->Axis fail
{
    while deref offset < line.count and Latin1.isSpace(line[deref offset])
    {
        deref offset += 1
    }

    let start = deref offset
    if line.count - start < 3 or
       (line[start] != '+' and line[start] != '-') or
       (line[start + 1] != 'X' and line[start + 1] != 'Y') or
       not Latin1.isSpace(line[start + 2])
    {
        fail InvalidFormatError{"Radiance resolution is missing an axis"}
    }

    deref offset += 3
    while deref offset < line.count and Latin1.isSpace(line[deref offset])
    {
        deref offset += 1
    }

    var length: s32
    while deref offset < line.count
    {
        let byte = line[deref offset]
        if byte < '0' or byte > '9'
        {
            break
        }

        let digit = cast(s32, byte - '0')
        if length > (Swag.S32.Max - digit) / 10
        {
            fail UnsupportedFormatError{"Radiance dimension exceeds the image limits"}
        }

        length       = length * 10 + digit
        deref offset += 1
    }

    if not length or (deref offset < line.count and not Latin1.isSpace(line[deref offset]))
    {
        fail InvalidFormatError{"Radiance dimension is invalid"}
    }

    return {line[start + 1] == 'X', line[start] == '+', length}
}

#[Swag.Inline]
private func writePixel(dst: [*] f32, red, green, blue, exponent: u8)
{
    // RGBE mantissas record the lower edge of each bin. Radiance restores its center.
    let scale = ExponentScale[exponent]
    dst[0] = (cast(f32, red) + 0.5_f32) * scale
    dst[1] = (cast(f32, green) + 0.5_f32) * scale
    dst[2] = (cast(f32, blue) + 0.5_f32) * scale
}

private func decodePlane(input: *Input, dst: [*] u8, width: u64) fail
{
    let bytes  = input.bytes
    var cursor = input.offset
    var written: u64
    while written < width
    {
        if bytes.count - cursor < 2
        {
            fail InvalidFormatError{"Radiance pixel data is truncated"}
        }

        let code   = bytes[cursor]
        let repeat = code > 128
        let count  = cast(u64, repeat ? code - 128 : code)
        cursor += 1
        if not count or count > width - written
        {
            fail InvalidFormatError{"Radiance scanline packet exceeds its plane"}
        }

        if repeat
        {
            Memory.set(dst + written, bytes[cursor], count)
            cursor += 1
        }
        else
        {
            if count > bytes.count - cursor
            {
                fail InvalidFormatError{"Radiance pixel data is truncated"}
            }

            Memory.copy(dst + written, bytes.buffer + cursor, count)
            cursor += count
        }

        written += count
    }

    input.offset = cursor
}

private func decodeScanline(input: *Input, first: [..] const u8, dst: [*] f32, step: s64, width: u64) fail
{
    var pixel = first
    var index, shift: u64
    while true
    {
        if pixel[0] == 1 and pixel[1] == 1 and pixel[2] == 1
        {
            if not index or shift > 24
            {
                fail InvalidFormatError{"Radiance legacy run has no predecessor or has too many digits"}
            }

            // Successive legacy run markers supply the count from low byte to high byte.
            let count = cast(u64, pixel[3]) << shift
            if count > width - index
            {
                fail InvalidFormatError{"Radiance legacy run exceeds its scanline"}
            }

            let previous = dst + cast(s64, index - 1) * step
            for sample in count
            {
                let target = dst + cast(s64, index + sample) * step
                target[0] = previous[0]
                target[1] = previous[1]
                target[2] = previous[2]
            }

            index += count
            shift += 8
        }
        else
        {
            writePixel(dst + cast(s64, index) * step, pixel[0], pixel[1], pixel[2], pixel[3])
            index += 1
            shift = 0
        }

        if index == width
        {
            break
        }

        pixel = try input.read(4)
    }
}

struct Decoder {}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"HDR - Radiance", ".hdr;.rgbe"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var input = Input{bytes: buffer}
        let magic = try input.readLine()
        if magic != "#?RADIANCE" and magic != "#?RGBE"
        {
            fail InvalidFormatError{"invalid Radiance header signature"}
        }

        var metadata:  Array!{ImageMetadata}
        var rgbFormat: bool
        while true
        {
            let line = try input.readLine()
            if not line.count
            {
                break
            }

            var equals: u64
            while equals < line.count and line[equals] != '='
            {
                equals += 1
            }

            if equals == line.count
            {
                continue
            }

            let key   = Latin1.trim(line[until equals])
            let value = Latin1.trim(line[equals + 1 to])
            if key == "FORMAT"
            {
                if value != "32-bit_rle_rgbe"
                {
                    fail UnsupportedFormatError{"Radiance image does not use RGBE encoding"}
                }

                rgbFormat = true
            }

            if options.decodeMetadata and key.count
            {
                var property: ImageMetadata
                property.signature = MetadataSignature
                property.tag       = key
                property.value     = value
                metadata.add(#move property)
            }
        }

        if not rgbFormat
        {
            fail InvalidFormatError{"Radiance header has no FORMAT field"}
        }

        let resolution = try input.readLine()
        var at: u64
        let major      = try readAxis(resolution, ref at)
        let minor      = try readAxis(resolution, ref at)
        while at < resolution.count and Latin1.isSpace(resolution[at])
        {
            at += 1
        }

        if major.horizontal == minor.horizontal or at != resolution.count
        {
            fail InvalidFormatError{"Radiance resolution must contain one X and one Y axis"}
        }

        let width  = major.horizontal ? major.length : minor.length
        let height = major.horizontal ? minor.length : major.length
        if width > Swag.S32.Max / 12
        {
            fail UnsupportedFormatError{"Radiance image row is too large"}
        }

        try options.checkImage(width, height, .RGBF32)
        var result: Image
        result.init(width, height, .RGBF32)
        result.metadata = #move metadata

        if not options.decodePixels
        {
            return result
        }

        if cast(u64, major.length) > (buffer.count - input.offset) / 4
        {
            fail InvalidFormatError{"Radiance image has fewer scanlines than expected"}
        }

        result.allocPixels()

        // Axis coordinates start at the lower left, the same origin as Pixel storage.
        let stride         = cast(s64, result.rowStride / 4)
        let majorStep      = major.horizontal ? 3_s64 : stride
        let minorStep      = minor.horizontal ? 3_s64 : stride
        let minorStart     = minor.increasing ? 0_s64 : cast(s64, minor.length - 1) * minorStep
        let step           = minor.increasing ? minorStep : -minorStep
        let scanWidth      = cast(u64, minor.length)
        let supportsPlanar = scanWidth >= 8 and scanWidth <= 0x7FFF
        var planes: Array!{u8}
        let output         = cast([*] f32, result.pixels.storage())
        for line in cast(u64, major.length)
        {
            let position = major.increasing ? line : cast(u64, major.length - 1) - line
            let dst      = output + cast(s64, position) * majorStep + minorStart
            let first    = try input.read(4)
            if supportsPlanar and first[0] == 2 and first[1] == 2 and first[2] < 128
            {
                let actual = (cast(u64, first[2]) << 8) | first[3]
                if actual != scanWidth
                {
                    fail InvalidFormatError{"Radiance scanline width differs from its resolution"}
                }

                if planes.isEmpty()
                {
                    planes.resize(4 * scanWidth)
                }

                let packed = planes.storage()
                for channel in 4
                {
                    try decodePlane(ref input, packed + channel * scanWidth, scanWidth)
                }

                let green     = packed + scanWidth
                let blue      = green + scanWidth
                let exponents = blue + scanWidth
                for index in scanWidth
                {
                    writePixel(dst + cast(s64, index) * step, packed[index], green[index], blue[index], exponents[index])
                }
            }
            else
            {
                try decodeScanline(ref input, first, dst, step, scanWidth)
            }
        }

        return result
    }
}

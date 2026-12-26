//! Format: Radiance high-dynamic-range image.
//! Supported: RGBE pixels, planar scanline RLE, legacy runs and all axis orientations.
//! Role: Decodes linear RGB samples into floating-point Pixel images.

#global #[Swag.StrictSafety]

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

#[Swag.Trusted("Each caller gives a pixel of its scanline, which has 3 samples")]
#[Swag.Inline]
private func writePixel(dst: [*] f32, red, green, blue, exponent: u8)
{
    // RGBE mantissas record the lower edge of each bin. Radiance restores its center.
    let scale = ExponentScale[exponent]
    dst[0] = (cast(f32, red) + 0.5_f32) * scale
    dst[1] = (cast(f32, green) + 0.5_f32) * scale
    dst[2] = (cast(f32, blue) + 0.5_f32) * scale
}

// Converts four byte planes of `width` samples into adjacent pixels. Returns the number of pixels
// written, which leaves at least one, because each vector also covers the sample behind its pixel.
#[Swag.Trusted("'decodeLines' gives 4 rows of 'width' bytes, and 'width' adjacent pixels. More than 16 are left, so the vector of the last one covers the next pixel")]
private func writePixels(dst: [*] f32, planes: [*] const u8, width: u64)->u64
{
    using Math

    // A byte in the low mantissa bits of 2^23 adds its value to that number.
    const FloatBits = Simd.splat(0x4B00_0000_u32)
    const Center    = Simd.splat(8388607.5_f32)
    const Zero      = Simd.splat(0_u8)
    let exponents = planes + 3 * width
    var index: u64
    while width - index > 16
    {
        let red    = Simd.load(planes + index)
        let green  = Simd.load(planes + width + index)
        let blue   = Simd.load(planes + 2 * width + index)
        let lowRg  = cast #bit(Simd.U16x8, Simd.interleaveLow(red, green))
        let highRg = cast #bit(Simd.U16x8, Simd.interleaveHigh(red, green))
        let lowB   = cast #bit(Simd.U16x8, Simd.interleaveLow(blue, Zero))
        let highB  = cast #bit(Simd.U16x8, Simd.interleaveHigh(blue, Zero))
        let quads: [4] Simd.U8x16 = [
            cast #bit(Simd.U8x16, Simd.interleaveLow(lowRg, lowB)),
            cast #bit(Simd.U8x16, Simd.interleaveHigh(lowRg, lowB)),
            cast #bit(Simd.U8x16, Simd.interleaveLow(highRg, highB)),
            cast #bit(Simd.U8x16, Simd.interleaveHigh(highRg, highB))]

        #[Swag.Inline]
        func writeQuad(target: [*] f32, words: Simd.U16x8, first, second: u8)
        {
            let left  = cast #bit(Simd.F32x4, Simd.widenLow(words) | FloatBits) - Center
            let right = cast #bit(Simd.F32x4, Simd.widenHigh(words) | FloatBits) - Center
            Simd.store(target, left * Simd.splat(ExponentScale[first]))
            Simd.store(target + 3, right * Simd.splat(ExponentScale[second]))
        }

        let target = dst + index * 3
        let scales = exponents + index
        for group in 4_u64
        {
            let output = target + group * 12
            let source = scales + group * 4
            writeQuad(output, Simd.widenLow(quads[group]), source[0], source[1])
            writeQuad(output + 6, Simd.widenHigh(quads[group]), source[2], source[3])
        }

        index += 16
    }

    return index
}

private func decodePlane(input: *Input, plane: [..] u8) fail
{
    let bytes  = input.bytes
    var cursor = input.offset
    var written: u64
    while written < plane.count
    {
        if bytes.count - cursor < 2
        {
            fail InvalidFormatError{"Radiance pixel data is truncated"}
        }

        let code   = bytes[cursor]
        let repeat = code > 128
        let count  = cast(u64, repeat ? code - 128 : code)
        cursor += 1
        if not count or count > plane.count - written
        {
            fail InvalidFormatError{"Radiance scanline packet exceeds its plane"}
        }

        if repeat
        {
            Slice.fill(plane[written until written + count], bytes[cursor])
            cursor += 1
        }
        else
        {
            if count > bytes.count - cursor
            {
                fail InvalidFormatError{"Radiance pixel data is truncated"}
            }

            Slice.copy(plane[written until written + count], bytes[cursor until cursor + count])
            cursor += count
        }

        written += count
    }

    input.offset = cursor
}

#[Swag.Trusted("'decodeLines' gives a scanline of 'width' pixels, 'step' samples apart. 'index' is below 'width', and a run fits in the pixels that are left")]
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

// Places the scanlines of a file in the image.
private struct ScanlineTarget
{
    #[Swag.View]
    pixels:         [*] f32     // First sample of the first scanline.
    lines:          u64
    width:          u64
    lineStep:       s64     // Distance between scanlines, in samples.
    step:           s64     // Distance between the pixels of a scanline, in samples.
    supportsPlanar: bool
}

private impl ScanlineTarget
{
    #[Swag.Inline]
    mtd const isPlanar(first: [..] const u8)->bool =>
        .supportsPlanar and first[0] == 2 and first[1] == 2 and first[2] < 128

    // Decodes consecutive scanlines from the current position of `input`.
    mtd const decodeLines(input: *Input, firstLine, endLine: u64) fail
    {
        var planes: Array!{u8}
        for line in firstLine until endLine
        {
            let dst   = .pixels + cast(s64, line) * .lineStep
            let first = try input.read(4)
            if not .isPlanar(first)
            {
                try decodeScanline(input, first, dst, .step, .width)
                continue
            }

            let actual = (cast(u64, first[2]) << 8) | first[3]
            if actual != .width
            {
                fail InvalidFormatError{"Radiance scanline width differs from its resolution"}
            }

            if planes.isEmpty()
            {
                planes.resize(4 * .width)
            }

            let packed = planes.storage()
            for channel in 4
            {
                try decodePlane(input, planes[channel * .width until (channel + 1) * .width])
            }

            for index in (.step == 3 ? writePixels(dst, packed, .width) : 0) until .width
            {
                writePixel(dst + cast(s64, index) * .step, planes[index], planes[.width + index], planes[2 * .width + index], planes[3 * .width + index])
            }
        }
    }

    // Moves over one planar scanline. Returns false at a scanline of another kind or a damaged one.
    mtd const skipLine(input: *Input)->bool
    {
        let bytes  = input.bytes
        var cursor = input.offset
        if bytes.count - cursor < 4
        {
            return false
        }

        let first = bytes[cursor until cursor + 4]
        if not .isPlanar(first) or ((cast(u64, first[2]) << 8) | first[3]) != .width
        {
            return false
        }

        cursor += 4
        for 4
        {
            var written: u64
            while written < .width
            {
                if cursor >= bytes.count
                {
                    return false
                }

                let code = cast(u64, bytes[cursor])
                cursor  += code > 128 ? 2 : code + 1
                written += code > 128 ? code - 128 : code
                if not code or written > .width
                {
                    return false
                }
            }
        }

        if cursor > bytes.count
        {
            return false
        }

        input.offset = cursor
        return true
    }

    // Decodes the leading planar scanlines of a large image on several workers.
    //
    // Returns the number of decoded lines and leaves `input` behind them. The caller decodes the
    // others in order, including the first damaged one.
    mtd const decodeIndexed(input: *Input)->u64 fail
    {
        const MinParallelPixels = 64 * 1024
        const MaxBatches        = 64
        if not .supportsPlanar or .lines * .width < MinParallelPixels or Swag.workerCount() < 2
        {
            return 0
        }

        // The packets give the length of a scanline, so only a walk over them finds the next one.
        let batches = Math.min(cast(u64, Swag.workerCount()) * 4, MaxBatches, .lines)
        var offsets: [MaxBatches] u64
        var ends:    [MaxBatches] u64
        var line:    u64
        for batch in batches
        {
            offsets[batch] = input.offset
            ends[batch]    = (batch + 1) * .lines / batches
            while line < ends[batch] and .skipLine(input)
            {
                line += 1
            }

            ends[batch] = Math.min(ends[batch], line)
        }

        let target: *const ScanlineTarget = me
        let bytes = input.bytes
        try parallel for |target, bytes, ref offsets, ref ends| batch in batches
        {
            var part = Input{bytes, offsets[batch]}
            try target.decodeLines(ref part, batch ? ends[batch - 1] : 0, ends[batch])
        }

        return line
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
        result.setColorEncoding(.Linear)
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
        var target         = ScanlineTarget{
            pixels: cast([*] f32, result.pixels.storage()) + minorStart,
            lines: cast(u64, major.length),
            width: scanWidth,
            lineStep: major.increasing ? majorStep : -majorStep,
            step: step,
            supportsPlanar: supportsPlanar}
        if not major.increasing
        {
            target.pixels += cast(s64, major.length - 1) * majorStep
        }

        let indexed = try target.decodeIndexed(ref input)
        try target.decodeLines(ref input, indexed, target.lines)
        return result
    }
}

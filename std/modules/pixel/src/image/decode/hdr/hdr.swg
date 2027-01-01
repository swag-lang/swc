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

    #[Swag.Inline]
    mtd readPixel()->[4] u8 fail
    {
        if .bytes.count - .offset < 4
        {
            fail InvalidFormatError{"Radiance pixel data is truncated"}
        }

        let pixel = Slice.loadAt!{#type [4] u8}(.bytes, .offset)
        .offset += 4
        return pixel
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

// Writes the pixel `index` of a scanline.
#[Swag.Inline]
private func writePixel(row: [..] f32, index: u64, red, green, blue, exponent: u8)
{
    // RGBE mantissas record the lower edge of each bin. Radiance restores its center.
    let scale = ExponentScale[exponent]
    let pixel = [
        (cast(f32, red) + 0.5_f32) * scale,
        (cast(f32, green) + 0.5_f32) * scale,
        (cast(f32, blue) + 0.5_f32) * scale]
    Slice.storeAt(row, index * 3, pixel)
}

// Converts four byte planes of `width` samples into the adjacent pixels of `row`. Returns the number of pixels written, which leaves at
// least one, because each vector also covers the sample behind its pixel.
private func writePixels(row: [..] f32, planes: [..] const u8, width: u64)->u64
{
    using Math

    // A byte in the low mantissa bits of 2^23 adds its value to that number.
    const FloatBits = Simd.splat(0x4B00_0000_u32)
    const Center    = Simd.splat(8388607.5_f32)
    const Zero      = Simd.splat(0_u8)
    let reds      = planes[until width]
    let greens    = planes[width until 2 * width]
    let blues     = planes[2 * width until 3 * width]
    let exponents = planes[3 * width until 4 * width]
    var index: u64
    while width - index > 16
    {
        let red    = Slice.loadAt!{Simd.U8x16}(reds, index)
        let green  = Slice.loadAt!{Simd.U8x16}(greens, index)
        let blue   = Slice.loadAt!{Simd.U8x16}(blues, index)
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
        func writeQuad(target: [..] f32, offset: u64, words: Simd.U16x8, first, second: u8)
        {
            let left  = cast #bit(Simd.F32x4, Simd.widenLow(words) | FloatBits) - Center
            let right = cast #bit(Simd.F32x4, Simd.widenHigh(words) | FloatBits) - Center
            Slice.storeAt(target, offset, left * Simd.splat(ExponentScale[first]))
            Slice.storeAt(target, offset + 3, right * Simd.splat(ExponentScale[second]))
        }

        // The last vector covers one sample of the next pixel, and more than 16 pixels are left.
        let target = row[index * 3 until index * 3 + 49]
        let scales = exponents[index until index + 16]
        for group in 4_u64
        {
            writeQuad(target, group * 12, Simd.widenLow(quads[group]), scales[group * 4], scales[group * 4 + 1])
            writeQuad(target, group * 12 + 6, Simd.widenHigh(quads[group]), scales[group * 4 + 2], scales[group * 4 + 3])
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

// Decodes a scanline without planes, whose first four bytes were read already.
private func decodeScanline(input: *Input, first: [4] u8, row: [..] f32, width: u64) fail
{
    var pixel = first
    var index, shift: u64
    for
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

            let previous = Slice.loadAt!{#type [3] f32}(row, (index - 1) * 3)
            for sample in count
            {
                Slice.storeAt(row, (index + sample) * 3, previous)
            }

            index += count
            shift += 8
        }
        else
        {
            writePixel(row, index, pixel[0], pixel[1], pixel[2], pixel[3])
            index += 1
            shift = 0
        }

        if index == width
        {
            break
        }

        pixel = try input.readPixel()
    }
}

// Copies the pixel `from` of `source` to the pixel `at` of `target`.
#[Swag.Inline]
private func copyPixel(target: [..] f32, at: u64, source: [..] const f32, from: u64)
{
    let pixel = target[at * 3 until at * 3 + 3]
    let other = source[from * 3 until from * 3 + 3]
    pixel[0] = other[0]
    pixel[1] = other[1]
    pixel[2] = other[2]
}

// Places the scanlines of a file in the image.
private struct ScanlineLayout
{
    lines:          u64
    width:          u64
    vertical:       bool     // Whether each scanline is a column of the image.
    reverseLines:   bool     // Whether the first scanline is the last row or column.
    reversePixels:  bool     // Whether a scanline starts at the end of its row or column.
    supportsPlanar: bool
}

private impl ScanlineLayout
{
    #[Swag.Inline]
    mtd const isPlanar(first: [4] u8)->bool =>
        .supportsPlanar and first[0] == 2 and first[1] == 2 and first[2] < 128

    // Returns the samples of the image that the scanlines from `first` until `end` fill.
    mtd const placeOf(first, end: u64)->Swag.Rect2
    {
        let start = cast(u32, .reverseLines ? .lines - end : first)
        let count = cast(u32, end - first)
        let width = cast(u32, .width)
        return .vertical ? Swag.Rect2{left: start * 3, top: 0, width: count * 3, height: width} : Swag.Rect2{left: 0, top: start, width: width * 3, height: count}
    }

    // Copies a scanline that is not a row of the image from its left to its right.
    mtd const turn(output: Swag.Tile!{f32}, place: u64, row: [..] const f32)
    {
        if not .vertical
        {
            let target = output[place]
            for index in .width
            {
                copyPixel(target, .width - 1 - index, row, index)
            }

            return
        }

        for index in .width
        {
            copyPixel(output[.reversePixels ? .width - 1 - index : index], place, row, index)
        }
    }

    // Decodes `lines` consecutive scanlines from the current position of `input` into the place that they fill.
    mtd const decodeLines(input: *Input, output: Swag.Tile!{f32}, lines: u64) fail
    {
        var planes: Array!{u8}
        var turned: Array!{f32}
        if .supportsPlanar
        {
            planes.resize(4 * .width)
        }

        let direct = not .vertical and not .reversePixels
        if not direct
        {
            turned.resize(.width * 3)
        }

        for line in lines
        {
            let place = .reverseLines ? lines - 1 - line : line
            if direct
            {
                try .decodeLine(input, output[place], planes.toSlice())
            }
            else
            {
                try .decodeLine(input, turned.toSlice(), planes.toSlice())
                .turn(output, place, turned.toSlice())
            }
        }
    }

    // Decodes one scanline into `row`. `planes` has room for its four planes when the layout supports them.
    mtd const decodeLine(input: *Input, row: [..] f32, planes: [..] u8) fail
    {
        let first = try input.readPixel()
        if not .isPlanar(first)
        {
            try decodeScanline(input, first, row, .width)
            return
        }

        let actual = (cast(u64, first[2]) << 8) | first[3]
        if actual != .width
        {
            fail InvalidFormatError{"Radiance scanline width differs from its resolution"}
        }

        for channel in 4_u32
        {
            try decodePlane(input, planes[channel * .width until (channel + 1) * .width])
        }

        for index in writePixels(row, planes, .width) until .width
        {
            writePixel(row, index, planes[index], planes[.width + index], planes[2 * .width + index], planes[3 * .width + index])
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

        let first = Slice.loadAt!{#type [4] u8}(bytes, cursor)
        if not .isPlanar(first) or ((cast(u64, first[2]) << 8) | first[3]) != .width
        {
            return false
        }

        cursor += 4
        for _ in 4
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
    mtd const decodeIndexed(input: *Input, samples: [..] f32, stride: u64)->u64 fail
        where lends samples
    {
        const MinParallelPixels = 64 * 1024
        if not .supportsPlanar or .lines * .width < MinParallelPixels or Swag.workerCount() < 2
        {
            return 0
        }

        // The packets give the length of a scanline, so only a walk over them finds the next one.
        let batches = Math.min(cast(u64, Swag.workerCount()) * 4, .lines)
        var offsets: Array!{u64}
        var ends:    Array!{u64}
        var line:    u64
        offsets.resize(batches)
        ends.resize(batches)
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

        var places: Array!{Swag.Rect2}
        places.resize(batches)
        for batch in batches
        {
            places[batch] = .placeOf(batch ? ends[batch - 1] : 0, ends[batch])
        }

        let rects = try placeRects(samples, stride, places.toSlice(), "Radiance scanlines meet or exceed the image")
        let layout: *const ScanlineLayout = me
        let bytes = input.bytes
        let firsts = offsets.toSlice()
        let lasts  = ends.toSlice()
        try parallel for |const rects, layout, bytes, firsts, lasts| batch in batches
        {
            var part = Input{bytes, firsts[batch]}
            try layout.decodeLines(ref part, rects[batch], lasts[batch] - (batch ? lasts[batch - 1] : 0))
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
        for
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
        let scanWidth = cast(u64, minor.length)
        let layout    = ScanlineLayout{
            lines: cast(u64, major.length),
            width: scanWidth,
            vertical: major.horizontal,
            reverseLines: not major.increasing,
            reversePixels: not minor.increasing,
            supportsPlanar: scanWidth >= 8 and scanWidth <= 0x7FFF}
        let stride  = cast(u64, result.rowStride) / #sizeof(f32)
        let samples = samplesOf(ref result)
        let indexed = try layout.decodeIndexed(ref input, samples, stride)
        let rest    = try placeRects(samples, stride, [layout.placeOf(indexed, layout.lines)], "Radiance scanlines exceed the image")
        try layout.decodeLines(ref input, rest[0], layout.lines - indexed)
        return result
    }
}

// Returns the samples of an image whose pixels were allocated.
private func samplesOf(image: *Image)->[..] f32
    where result from image.pixels
{
    let pixels = image.pixels.toSlice()
    #[Swag.Trusted("The format has samples of four bytes, and the storage of the pixels has the alignment of any number")]
    {
        return Swag.makeSlice(cast([*] f32, pixels.buffer), pixels.count / #sizeof(f32))
    }
}

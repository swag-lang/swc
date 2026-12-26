//! Format: Alias/Wavefront Run-Length Encoded image (RLA).
//! Supported: Active grayscale and RGB images with optional matte at integer precision up to 16 bits and 32-bit floating point.
//! Role: Reads the active window and decodes the color and matte scanline records.
#global #[Swag.StrictSafety]
#global namespace Rla
#global private

using Swag, Core, Core.Errors

const HeaderSize = 740_u64

struct Layout
{
    width, height:     s32
    channels, pixels:  u64
    format:            PixelFormat
    depths:            [4] u8
    sampleBytes:       u64
    tableEnd, dataEnd: u64
}

internal struct Decoder {}

func coordinate(value: [*] const u8)->s32 => cast(s32, cast #bit(s16, Math.readBigEndian!{u16}(value)))

func sampleDepth(kind, bits: u16)->u8 fail
{
    if kind == 4 and bits == 32
    {
        return 32
    }

    // Some writers report BYTE as the storage kind for 10- and 16-bit integers.
    if kind > 2 or not bits or bits > 16
    {
        fail UnsupportedFormatError{"unsupported RLA sample precision"}
    }

    return cast(u8, bits)
}

func readLayout(bytes: [..] const u8, options: DecodeOptions)->Layout fail
{
    if bytes.count < HeaderSize
    {
        fail InvalidFormatError{"RLA header is truncated"}
    }

    let header   = bytes.buffer
    let revision = Math.readBigEndian!{u16}(header + 26)
    if revision != 0xFFFE and revision != 0
    {
        fail UnsupportedFormatError{"unsupported RLA revision"}
    }

    let width  = coordinate(header + 10) - coordinate(header + 8) + 1
    let height = coordinate(header + 14) - coordinate(header + 12) + 1
    if width <= 0 or height <= 0
    {
        fail InvalidFormatError{"RLA active window is invalid"}
    }

    let colors = cast(u64, Math.readBigEndian!{u16}(header + 20))
    let matte  = cast(u64, Math.readBigEndian!{u16}(header + 22))
    if (colors != 1 and colors != 3) or matte > 1 or Math.readBigEndian!{u16}(header + 612)
    {
        fail UnsupportedFormatError{"unsupported RLA channel layout or field-rendered image"}
    }

    let colorBits  = Math.readBigEndian!{u16}(header + 658)
    let colorDepth = try sampleDepth(Math.readBigEndian!{u16}(header + 18), colorBits ? colorBits : 8)
    var matteDepth: u8
    if matte
    {
        matteDepth = try sampleDepth(Math.readBigEndian!{u16}(header + 660), Math.readBigEndian!{u16}(header + 662))
    }

    let depth       = Math.max(colorDepth, matteDepth)
    let sampleBytes = depth == 32 ? 4_u64 : (depth > 8 ? 2_u64 : 1_u64)
    let channels    = colors + matte
    const Formats: [4][3] PixelFormat = [
        [.Gray8, .Gray16, .GrayF32], [.GrayAlpha8, .GrayAlpha16, .GrayAlphaF32],
        [.RGB8, .RGB16, .RGBF32], [.RGBA8, .RGBA16, .RGBAF32]]
    let format = Formats[channels - 1][sampleBytes == 4 ? 2 : sampleBytes - 1]
    try options.checkImage(width, height, format)
    if cast(u64, width) * cast(u64, height) > cast(u64, Swag.S32.Max) / (channels * sampleBytes)
    {
        fail UnsupportedFormatError{"RLA image needs more than 2 GiB of decoded pixel memory"}
    }

    let tableEnd = HeaderSize + cast(u64, height) * 4
    let next     = cast(u64, Math.readBigEndian!{u32}(header + 736))
    let end      = next ? next : bytes.count
    if end > bytes.count or end <= tableEnd or (next and bytes.count - next < HeaderSize)
    {
        fail InvalidFormatError{"RLA scanline table or next image offset is invalid"}
    }

    var depths: [4] u8
    for channel in colors
    {
        depths[channel] = colorDepth
    }

    if matte
    {
        depths[colors] = matteDepth
    }

    return {width, height, channels, cast(u64, width), format, depths, sampleBytes, tableEnd, end}
}

func readRuns(record: [..] const u8, cursor: *u64, target: [..] u8, width: u64) fail
{
    let input = record
    var at    = deref cursor
    var out: u64
    while out < width
    {
        if at >= record.count
        {
            fail InvalidFormatError{"RLA scanline has an incomplete bit plane"}
        }

        let code = cast(u64, input[at])
        at += 1
        let literal = code >= 128
        let length  = literal ? 256 - code : code + 1
        let needed  = literal ? length : 1
        if length > width - out or needed > record.count - at
        {
            fail InvalidFormatError{"RLA run exceeds its scanline or record"}
        }

        let source = input[at to]
        if literal
        {
            Slice.copy(target[out until out + length], source[0 until length])
        }
        else
        {
            Slice.fill(target[out until out + length], source[0])
        }

        at  += needed
        out += length
    }

    deref cursor = at
}

func readChannel(bytes: [..] const u8, cursor: *u64, target: [..] u8, width: u64, depth: u8) fail
{
    if bytes.count - deref cursor < 2
    {
        fail InvalidFormatError{"RLA scanline lacks a channel record length"}
    }

    let count = cast(u64, Math.readBigEndian!{u16}(bytes, deref cursor))
    deref cursor += 2
    if count > bytes.count - deref cursor
    {
        fail InvalidFormatError{"RLA channel record is truncated"}
    }

    let record = bytes[deref cursor until deref cursor + count]
    deref cursor += count
    if depth == 32
    {
        if record.count != width * 4
        {
            fail InvalidFormatError{"RLA float channel size does not match the scanline width"}
        }

        // IMGLIB and OpenImageIO write the floating values in native little-endian order.
        Slice.copy(target[0 until record.count], record)
        return
    }

    var at: u64
    try readRuns(record, ref at, target, width)
    if depth > 8
    {
        try readRuns(record, ref at, target[width to], width)
    }

    if at != record.count
    {
        fail InvalidFormatError{"RLA channel contains bytes after its bit planes"}
    }
}

func normalizeBytes(plane: [..] u8, width: u64, depth: u8) fail
{
    let max = (1_u32 << depth) - 1
    for x in width
    {
        let v = cast(u32, plane[x])
        if v > max
        {
            fail InvalidFormatError{"RLA sample exceeds its declared precision"}
        }

        plane[x] = cast(u8, (v * 255 + max / 2) / max)
    }
}

func normalizeWords!{Depth: u32}(high, low: [..] const u8, destination: [..] u8, width: u64) fail
{
    using Math.Simd
    const Max = (1_u32 << Depth) - 1
    var x:        u64
    var observed: U16x8
    while width - x >= 16
    {
        let msb   = Slice.loadAt!{U8x16}(high, x)
        let lsb   = Slice.loadAt!{U8x16}(low, x)
        let first = cast #bit(U16x8, interleaveLow(lsb, msb))
        let last  = cast #bit(U16x8, interleaveHigh(lsb, msb))
        #static if Depth == 16
        {
            Slice.storeAt(destination, x * 2, first)
            Slice.storeAt(destination, x * 2 + 16, last)
        }
        else
        {
            observed |= first | last
            Slice.storeAt(destination, x * 2, Dpx.normalizeWords!{Depth}(first))
            Slice.storeAt(destination, x * 2 + 16, Dpx.normalizeWords!{Depth}(last))
        }

        x += 16
    }

    #static if Depth != 16
    {
        if maximum(observed) > Max
        {
            fail InvalidFormatError{"RLA sample exceeds its declared precision"}
        }
    }

    for i in x until width
    {
        let code = cast(u32, high[i]) << 8 | low[i]
        if code > Max
        {
            fail InvalidFormatError{"RLA sample exceeds its declared precision"}
        }

        Slice.storeAt(destination, i * 2, cast(u16, (code * 65535 + Max / 2) / Max))
    }
}

func wordsFromPlanes(raw: [..] const u8, target: [..] u8, width: u64, depth: u8) fail
{
    let low = raw[width to]
    switch depth
    {
    case 10:
        try normalizeWords!{10}(raw, low, target, width)

    case 12:
        try normalizeWords!{12}(raw, low, target, width)

    case 16:
        try normalizeWords!{16}(raw, low, target, width)

    default:
        let max = (1_u32 << depth) - 1
        for i in width
        {
            let code = depth <= 8 ? cast(u32, raw[i]) : (cast(u32, raw[i]) << 8 | low[i])
            if code > max
            {
                fail InvalidFormatError{"RLA sample exceeds its declared precision"}
            }

            Slice.storeAt(target, i * 2, cast(u16, (code * 65535 + max / 2) / max))
        }
    }
}

func floatsFromPlanes(raw: [..] const u8, target: [..] u8, width: u64, depth: u8) fail
{
    let max   = (1_u32 << depth) - 1
    let scale = 1.0_f32 / cast(f32, max)
    let low   = raw[width to]
    for i in width
    {
        let code = depth <= 8 ? cast(u32, raw[i]) : (cast(u32, raw[i]) << 8 | low[i])
        if code > max
        {
            fail InvalidFormatError{"RLA sample exceeds its declared precision"}
        }

        Slice.storeAt(target, i * 4, cast(f32, code) * scale)
    }
}

func packPlanes!{Bytes: u64, Channels: u64}(planes: [..] const u8, out: [..] u8, width: u64)
{
    using Math.Simd
    let step = width * Bytes

    #static if Channels == 1
    {
        Slice.copy(out[0 until step], planes[0 until step])
    }
    else
    {
        let first  = planes[0 until step]
        let second = planes[step until 2 * step]
        let third  = planes[Math.min(2_u64, Channels - 1) * step to]
        let fourth = planes[Math.min(3_u64, Channels - 1) * step to]
        var x: u64
        while step - x >= 16
        {
            let a   = Slice.loadAt!{U8x16}(first, x)
            let b   = Slice.loadAt!{U8x16}(second, x)
            let dst = out[x * Channels until (x + 16) * Channels]
            #static if Channels == 3
            {
                PackedPixel.storeTriplets!{Bytes}(dst, a, b, Slice.loadAt!{U8x16}(third, x))
            }
            else if Channels == 4
            {
                #static if Bytes == 1
                {
                    PackedPixel.storeQuads16(dst, a, b, Slice.loadAt!{U8x16}(third, x), Slice.loadAt!{U8x16}(fourth, x))
                }
                else if Bytes == 2
                {
                    PackedPixel.storeQuads!{U16x8, U32x4}(dst, a, b, Slice.loadAt!{U8x16}(third, x), Slice.loadAt!{U8x16}(fourth, x))
                }
                else
                {
                    PackedPixel.storeQuads!{U32x4, U64x2}(dst, a, b, Slice.loadAt!{U8x16}(third, x), Slice.loadAt!{U8x16}(fourth, x))
                }
            }
            else
            {
                #static if Bytes == 1
                {
                    Slice.storeAt(dst, 0, interleaveLow(a, b))
                    Slice.storeAt(dst, 16, interleaveHigh(a, b))
                }
                else if Bytes == 2
                {
                    let lo = interleaveLow(cast #bit(U16x8, a), cast #bit(U16x8, b))
                    let hi = interleaveHigh(cast #bit(U16x8, a), cast #bit(U16x8, b))
                    Slice.storeAt(dst, 0, cast #bit(U8x16, lo))
                    Slice.storeAt(dst, 16, cast #bit(U8x16, hi))
                }
                else
                {
                    let lo = interleaveLow(cast #bit(U32x4, a), cast #bit(U32x4, b))
                    let hi = interleaveHigh(cast #bit(U32x4, a), cast #bit(U32x4, b))
                    Slice.storeAt(dst, 0, cast #bit(U8x16, lo))
                    Slice.storeAt(dst, 16, cast #bit(U8x16, hi))
                }
            }

            x += 16
        }

        while x < step
        {
            for channel in Channels
            {
                let at   = x * Channels + channel * Bytes
                let from = channel * step + x
                Slice.copy(out[at until at + Bytes], planes[from until from + Bytes])
            }

            x += Bytes
        }
    }
}

func writeRow!{Bytes: u64}(planes: [..] const u8, row: [..] u8, width, channels: u64)
{
    switch channels
    {
    case 1: packPlanes!{Bytes, 1}(planes, row, width)
    case 2: packPlanes!{Bytes, 2}(planes, row, width)
    case 3: packPlanes!{Bytes, 3}(planes, row, width)
    case 4: packPlanes!{Bytes, 4}(planes, row, width)
    }
}

func readPixels(bytes: [..] const u8, image: *Image, layout: *const Layout) fail
{
    let width       = layout.pixels
    let rowStride   = cast(u64, image.rowStride)
    let planeStride = width * layout.sampleBytes
    var planes: Array!{u8}
    if layout.channels > 1
    {
        planes.resize(planeStride * layout.channels)
    }

    var raw: Array!{u8}
    if layout.sampleBytes > 1
    {
        raw.resize(width * 2)
    }

    let limit = bytes[until layout.dataEnd]
    for y in cast(u64, layout.height)
    {
        var offset = cast(u64, Math.readBigEndian!{u32}(bytes, HeaderSize + y * 4))
        if offset < layout.tableEnd or offset >= layout.dataEnd
        {
            fail InvalidFormatError{"RLA scanline offset is out of bounds"}
        }

        let row = image.pixels[y * rowStride until (y + 1) * rowStride]
        for channel in layout.channels
        {
            let depth  = layout.depths[channel]
            let target = layout.channels == 1 ? row : planes[channel * planeStride until (channel + 1) * planeStride]
            if layout.sampleBytes == 1 or depth == 32
            {
                try readChannel(limit, ref offset, target, width, depth)
                if depth < 8
                {
                    try normalizeBytes(target, width, depth)
                }
            }
            else
            {
                try readChannel(limit, ref offset, raw.toSlice(), width, depth)
                if layout.sampleBytes == 2
                {
                    try wordsFromPlanes(raw.toSlice(), target, width, depth)
                }
                else
                {
                    try floatsFromPlanes(raw.toSlice(), target, width, depth)
                }
            }
        }

        if layout.channels == 1
        {
            continue
        }

        switch layout.sampleBytes
        {
        case 1: writeRow!{1}(planes.toSlice(), row, width, layout.channels)
        case 2: writeRow!{2}(planes.toSlice(), row, width, layout.channels)
        case 4: writeRow!{4}(planes.toSlice(), row, width, layout.channels)
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"RLA - Wavefront Run-Length Encoded", ".rla"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let layout = try readLayout(buffer, options)
        if not options.decodePixels
        {
            return Image.describe(layout.width, layout.height, layout.format)
        }

        var image = Image.create(layout.width, layout.height, layout.format)
        try readPixels(buffer, ref image, ref layout)
        return #move image
    }
}

//! Format: Kodak Cineon 4.5 film images.
//! Supported: Unsigned, pixel-interleaved grayscale and RGB at 8, 10, 12 and 16 bits.
//! Sample codes are scaled to the output precision without a display transfer function.
#global namespace Cineon
#global private

using Swag, Core, Core.Errors

internal const GenericHeaderSize = 1024
internal const ChannelOffset     = 196
internal const ChannelSize       = 28

struct Layout
{
    columns, rows:               u64
    width, height:               s32
    format:                      PixelFormat
    offset, pitch:               u64
    channels, rowSamples:        u64
    depth, packing, orientation: u8
    bigEndian, spanPixels:       bool
}

internal struct Decoder {}

func padding(value: u32)->u64 => value == Swag.U32.Max ? 0_u64 : value

func readLayout(bytes: [..] const u8, options: DecodeOptions)->Layout fail
{
    if bytes.count < GenericHeaderSize
    {
        fail InvalidFormatError{"Cineon header is truncated"}
    }

    let header = bytes.buffer
    let magic  = Dpx.read32(header, true)
    let big    = magic == 0x802A_5FD7
    if not big and magic != 0xD75F_2A80
    {
        fail InvalidFormatError{"Cineon signature is invalid"}
    }

    if Dpx.read32(header + 24, true) != 0x5634_2E35
    {
        fail UnsupportedFormatError{"unsupported Cineon version"}
    }

    let channels = cast(u64, header[193])
    if not channels or channels > 8
    {
        fail InvalidFormatError{"Cineon channel count is invalid"}
    }

    if (channels != 1 and channels != 3) or
       header[680] != 0 or
       (header[682] != 0 and header[682] != Swag.U8.Max)
    {
        fail UnsupportedFormatError{"unsupported Cineon channels, interleaving or sample sign"}
    }

    let depth = header[ChannelOffset + 2]
    if depth != 8 and depth != 10 and depth != 12 and depth != 16
    {
        fail UnsupportedFormatError{"unsupported Cineon sample depth"}
    }

    let columns = cast(u64, Dpx.read32(header + ChannelOffset + 4, big))
    let rows    = cast(u64, Dpx.read32(header + ChannelOffset + 8, big))
    if not columns or not rows or columns > Swag.S32.Max or rows > Swag.S32.Max
    {
        fail InvalidFormatError{"Cineon image dimensions are invalid"}
    }

    let firstMetric = header[ChannelOffset + 1]
    if channels == 1 ? firstMetric > 6 : (firstMetric != 0 and firstMetric != 1 and firstMetric != 4)
    {
        fail UnsupportedFormatError{"unsupported Cineon channel designators"}
    }

    for channel in channels
    {
        let field = header + ChannelOffset + channel * ChannelSize
        if field[2] != depth or
           Dpx.read32(field + 4, big) != columns or
           Dpx.read32(field + 8, big) != rows
        {
            fail UnsupportedFormatError{"Cineon channels must have matching dimensions and depth"}
        }

        // Some ImageMagick writers leave every channel designator at zero.
        let metric = channels == 1 or firstMetric == 0 ? firstMetric : firstMetric + cast(u8, channel)
        if field[0] != 0 or field[1] != metric
        {
            fail UnsupportedFormatError{"unsupported Cineon channel designators"}
        }
    }

    var orientation = header[192]
    if orientation == Swag.U8.Max
    {
        orientation = 0
    }

    if orientation > 7
    {
        fail InvalidFormatError{"Cineon orientation is invalid"}
    }

    if orientation < 4
    {
        // Cineon lists bottom-up before right-to-left. In transposed images the
        // low bit already reverses the output X axis.
        orientation = (orientation & 1) << 1 | (orientation & 2) >> 1
    }

    let width  = cast(s32, orientation & 4 ? rows : columns)
    let height = cast(s32, orientation & 4 ? columns : rows)
    let format = Dpx.outputFormat(channels, depth)
    try options.checkImage(width, height, format)
    if columns * rows > cast(u64, Swag.S32.Max) / cast(u64, format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"Cineon image needs more than 2 GiB of decoded pixel memory"}
    }

    let offset  = cast(u64, Dpx.read32(header + 4, big))
    let linePad = padding(Dpx.read32(header + 684, big))
    let endPad  = padding(Dpx.read32(header + 688, big))
    if offset < GenericHeaderSize or offset > bytes.count or endPad > bytes.count - offset
    {
        fail InvalidFormatError{"Cineon raster offset or padding is invalid"}
    }

    let available  = bytes.count - offset - endPad
    let spanPixels = channels == 1 or header[681] & 0x80 != 0
    let samples    = columns * channels
    var packing    = header[681] & 0x7F
    var rowBytes: u64
    if packing == 0
    {
        rowBytes = depth == 8 or depth == 16 ? samples * (depth / 8) : ((samples * depth + 31) / 32) * 4
    }
    else
    {
        if packing > 6
        {
            fail UnsupportedFormatError{"unsupported Cineon packing"}
        }

        let cellBytes = 1_u64 << ((packing - 1) / 2)
        let slots     = cellBytes * 8 / depth
        if not slots
        {
            fail InvalidFormatError{"Cineon sample does not fit its packing cell"}
        }

        let cells = spanPixels ? (samples + slots - 1) / slots : columns * ((channels + slots - 1) / slots)
        rowBytes = cells * cellBytes

        // ImageMagick advertises longword cells at every depth but emits tightly
        // interleaved 8/16-bit samples and 12-bit samples in 16-bit cells.
        if packing == 5 and firstMetric == 0 and channels == 3 and depth != 10 and not linePad
        {
            let alternate = depth == 8 ? (samples + 3) & ~3_u64 : samples * 2
            if alternate < rowBytes and available == alternate * rows
            {
                rowBytes = alternate
                packing  = depth == 12 ? 3 : 0
            }
        }
    }

    let pitch = rowBytes + linePad
    if pitch > available / rows
    {
        fail InvalidFormatError{"Cineon raster or row padding is truncated"}
    }

    return {columns, rows, width, height, format, offset, pitch, channels, samples,
            depth, packing, orientation, big, spanPixels}
}

func decodeCells!{Big: bool, CellBytes: u32, Depth: u32, Left: bool}(layout: *const Layout, source: [*] const u8, target: [*] u8)
{
    const CellBits = CellBytes * 8
    const Slots    = CellBits / Depth
    const Mask     = (1_u32 << Depth) - 1
    let perGroup  = layout.spanPixels ? layout.rowSamples : layout.channels
    var remaining = perGroup
    var written:  u64
    var position: u64
    while written < layout.rowSamples
    {
        let fields = cast(u32, Math.min(remaining, cast(u64, Slots)))
        let cell   = CellBytes == 2 ? cast(u32, Dpx.read16(source + position, Big)) : Dpx.read32(source + position, Big)
        let first  = Left ? CellBits - Depth : (fields - 1) * Depth
        for index in fields
        {
            let sample = (cell >> (first - cast(u32, index) * Depth)) & Mask
            #static if Depth == 8
            {
                target[written + index] = cast(u8, sample)
            }
            else if Depth == 16
            {
                cast([*] u16, target)[written + index] = cast(u16, sample)
            }
            else
            {
                cast([*] u16, target)[written + index] = Dpx.normalize!{Depth}(sample)
            }
        }

        position  += CellBytes
        written   += fields
        remaining -= fields
        if not remaining
        {
            remaining = perGroup
        }
    }
}

func decodeWideCells!{Big: bool, Depth: u32}(layout: *const Layout, source: [*] const u8, target: [*] u8)
{
    if layout.packing == 5
    {
        decodeCells!{Big, 4, Depth, true}(layout, source, target)
    }
    else
    {
        decodeCells!{Big, 4, Depth, false}(layout, source, target)
    }
}

func decodeRow!{Big: bool}(layout: *const Layout, source: [*] const u8, target: [*] u8)
{
    let samples = layout.rowSamples
    let words   = cast([*] u16, target)
    switch layout.depth
    {
    case 8:
        switch layout.packing
        {
        case 0, 1, 2: Memory.copy(target, source, samples)
        case 3:       decodeCells!{Big, 2, 8, true}(layout, source, target)
        case 4:       decodeCells!{Big, 2, 8, false}(layout, source, target)
        default:      decodeWideCells!{Big, 8}(layout, source, target)
        }

    case 10:
        switch layout.packing
        {
        case 0:
            Dpx.decodePacked!{Big, 10}(source, words, samples)

        case 3:
            decodeCells!{Big, 2, 10, true}(layout, source, target)

        case 4:
            decodeCells!{Big, 2, 10, false}(layout, source, target)

        case 5:
            Dpx.decodeFilled10!{Big, 2, false}(source, words, samples)

        default:
            if samples % 3
            {
                // In the final right-justified cell the first field shifts with
                // the number of fields actually present.
                let full = samples - samples % 3
                Dpx.decodeFilled10!{Big, 0, false}(source, words, full)
                let tail = Dpx.read32(source + full / 3 * 4, Big)
                if samples - full == 2
                {
                    words[full] = Dpx.normalize!{10}((tail >> 10) & 1023)
                }

                words[samples - 1] = Dpx.normalize!{10}(tail & 1023)
            }
            else
            {
                Dpx.decodeFilled10!{Big, 0, false}(source, words, samples)
            }
        }

    case 12:
        switch layout.packing
        {
        case 0:  Dpx.decodePacked!{Big, 12}(source, words, samples)
        case 3:  Dpx.decodeFilled12!{Big, 4}(source, words, samples)
        case 4:  Dpx.decodeFilled12!{Big, 0}(source, words, samples)
        default: decodeWideCells!{Big, 12}(layout, source, target)
        }

    case 16:
        if layout.packing <= 4
        {
            #static if Big != (Math.bigEndianToNative(1_u16) == 1)
            {
                Dpx.swapSampleBytes!{16}(source, target, samples)
            }
            else
            {
                Memory.copy(target, source, samples * 2)
            }
        }
        else
        {
            decodeWideCells!{Big, 16}(layout, source, target)
        }
    }
}

func decodePixels!{Big: bool}(layout: *const Layout, bytes: [..] const u8, image: *Image)
{
    let target        = image.pixels.storage()
    let source        = bytes.buffer + layout.offset
    let stride        = cast(u64, image.rowStride)
    let bytesPerPixel = cast(u64, image.bytesPerPixel)
    let orientation   = layout.orientation
    if not (orientation & 5)
    {
        for y in layout.rows
        {
            let toY = orientation & 2 ? y : layout.rows - 1 - y
            decodeRow!{Big}(layout, source + y * layout.pitch, target + toY * stride)
        }

        return
    }

    let width  = cast(u64, layout.width)
    let height = cast(u64, layout.height)
    var scratch: Array!{u8}
    scratch.resize(layout.columns * bytesPerPixel)
    let line = scratch.storage()
    for y in layout.rows
    {
        decodeRow!{Big}(layout, source + y * layout.pitch, line)
        for x in layout.columns
        {
            let axisX = orientation & 4 ? y : x
            let axisY = orientation & 4 ? x : y
            let toX   = orientation & 1 ? width - 1 - axisX : axisX
            let toY   = orientation & 2 ? axisY : height - 1 - axisY
            Memory.copy(target + toY * stride + toX * bytesPerPixel, line + x * bytesPerPixel, bytesPerPixel)
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"Cineon - Kodak Cineon", ".cin"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let layout = try readLayout(buffer, options)
        if not options.decodePixels
        {
            return Image.describe(layout.width, layout.height, layout.format)
        }

        // Printing density and image sense describe the codes; neither changes
        // which values are stored in the decoded image.
        var image = Image.create(layout.width, layout.height, layout.format)
        if layout.bigEndian
        {
            decodePixels!{true}(ref layout, buffer, ref image)
        }
        else
        {
            decodePixels!{false}(ref layout, buffer, ref image)
        }

        return #move image
    }
}

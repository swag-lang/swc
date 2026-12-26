#global #[Swag.StrictSafety, Swag.NeverLocks]

//! JPEG XR codestream geometry and coding options from ITU-T T.832 clauses 8.2–8.6.
#global namespace Jxr

using Swag, Core, Core.Errors

internal enum ColorModel: u8
{
    Gray
    Yuv420
    Yuv422
    Yuv444
    Yuvk
    Channels = 6
}

internal func subsampled(model: ColorModel)->bool => model == .Yuv420 or model == .Yuv422
internal func blockColumns(model: ColorModel, component: u64)->u32 => component and subsampled(model) ? 2 : 4
internal func blockRows(model: ColorModel, component: u64)->u32    => component and model == .Yuv420 ? 2 : 4

internal struct PlaneHeader
{
    model:        ColorModel
    scaled:       bool
    bands:        u8
    channels:     u8
    centeringX, centeringY: u8
    sampleShift:  u8
    mantissaBits: u8
    exponentBias: s8
    uniform:      [3] bool
    quant:        [3] [16] u8
}

internal func retainedChannels(plane: *const PlaneHeader)->u8 => plane.model == .Channels ? Math.min(plane.channels, 3_u8) : plane.channels

internal struct StreamHeader
{
    width, height:  u32
    columns, rows:  u32
    left, top:      u32
    tailBytes:      u64
    tileWidths, tileHeights: Array!{u32}
    offsets:        Array!{u64}
    packetEnds:     Array!{u64}
    fileData:       [..] const u8 = []
    frequency:      bool
    hardTiles:      bool
    trimFlexbits:   bool
    alphaPlane:     bool
    swapRedBlue:    bool
    premultiplied:  bool
    orientation:    u8
    overlap:        u8
    outputModel:    u8
    depth:          ComponentDepth
    primary, alpha: PlaneHeader
}

internal func readQuantizers(input: *BitInput, channels: u8, quantizers: *[16] u8) fail
{
    let mode = channels == 1 ? 0_u32 : try input.read(2)
    switch mode
    {
    case 0:
        let quant = cast(u8, try input.read(8))
        for channel in channels
        {
            (deref quantizers)[channel] = quant
        }

    case 1:
        let luminance = cast(u8, try input.read(8))
        let chroma    = cast(u8, try input.read(8))
        (deref quantizers)[0] = luminance
        for channel in 1 until channels
        {
            (deref quantizers)[channel] = chroma
        }

    case 2:
        for channel in channels
        {
            (deref quantizers)[channel] = cast(u8, try input.read(8))
        }

    default:
        fail InvalidFormatError{"invalid JPEG XR quantizer component mode"}
    }
}

private func readPlaneHeader(input: *BitInput, depth: ComponentDepth, alpha: bool)->PlaneHeader fail
{
    var result: PlaneHeader
    let format = try input.read(3)
    if format == 5 or format == 7 or (alpha and format)
    {
        fail InvalidFormatError{"invalid JPEG XR internal color format"}
    }

    const Colors: [8] ColorModel = [.Gray, .Yuv420, .Yuv422, .Yuv444, .Yuvk, .Gray, .Channels, .Gray]
    result.model  = Colors[format]
    result.scaled = try input.flag()
    let bands = try input.read(4)
    if bands > 3
    {
        fail InvalidFormatError{"invalid JPEG XR band count"}
    }

    result.bands = cast(u8, 4 - bands)
    switch result.model
    {
    case .Gray:
        result.channels = 1

    case .Yuvk:
        result.channels = 4

    case .Yuv420, .Yuv422, .Yuv444:
        result.channels = 3
        let centers = try input.read(8)
        if result.model != .Yuv444
        {
            result.centeringX = cast(u8, (centers >> 4) & 7)
        }

        if result.model == .Yuv420
        {
            result.centeringY = cast(u8, centers & 7)
        }

    case .Channels:
        let channels = try input.read(4)
        if channels == 15
        {
            let extra = try input.read(12)
            if extra
            {
                fail UnsupportedFormatError{"JPEG XR has too many components"}
            }
        }
        else
        {
            discard try input.read(4)
        }

        result.channels = cast(u8, channels + 1)
    }

    if depth == .Word or depth == .SignedWord or depth == .SignedDword
    {
        let shift = try input.read(8)
        if shift >= 32
        {
            fail InvalidFormatError{"invalid JPEG XR component shift"}
        }

        result.sampleShift = cast(u8, shift)
    }
    else if depth == .Float
    {
        result.mantissaBits = cast(u8, try input.read(8))
        result.exponentBias = cast #bit(s8, cast(u8, try input.read(8)))
    }

    for band in Math.min(result.bands, 3_u8)
    {
        if band
        {
            discard try input.flag()
        }

        result.uniform[band] = try input.flag()
        if result.uniform[band]
        {
            try readQuantizers(input, result.channels, ref result.quant[band])
        }
    }

    input.align()
    return result
}

private func readTileExtents(input: *BitInput, count, bits, size: u32)->Array!{u32} fail
{
    var extents: Array!{u32}
    var remaining = size
    for count - 1
    {
        let extent = try input.read(bits)
        if not extent or extent >= remaining
        {
            fail InvalidFormatError{"JPEG XR tile extents exceed the padded image"}
        }

        extents.add(extent)
        remaining -= extent
    }

    extents.add(remaining)
    return #move extents
}

internal const MissingPacket = Swag.U64.Max

private struct PacketPosition
{
    offset, index: u64
}

private func indexPacketEnds(stream: *StreamHeader) fail
{
    var positions: Array!{PacketPosition}
    let bands = stream.primary.bands
    let size  = stream.fileData.count - stream.tailBytes
    stream.packetEnds.resize(stream.offsets.count)
    for offset, index in stream.offsets
    {
        if offset == MissingPacket and stream.frequency and bands == 4 and index % 4 == 3
        {
            continue
        }

        if offset >= size
        {
            fail InvalidFormatError{"JPEG XR tile packet is outside its codestream"}
        }

        positions.add({offset, index})
    }

    positions.sort(func(left, right) => left.offset <=> right.offset)
    for position, index in positions
    {
        let end = index + 1 == positions.count ? size : positions[index + 1].offset
        if end - position.offset < 4
        {
            fail InvalidFormatError{"JPEG XR tile packets have invalid bounds"}
        }

        stream.packetEnds[position.index] = stream.tailBytes + end
    }
}

internal func readStreamHeader(data: [..] const u8)->StreamHeader fail
{
    if data.count < 16 or cast(string, data[until 8]) != "WMPHOTO\0"
    {
        fail InvalidFormatError{"invalid JPEG XR codestream signature"}
    }

    var input: BitInput = {data: data, at: 8}
    if (try input.read(4)) != 1
    {
        fail UnsupportedFormatError{"unsupported JPEG XR codestream version"}
    }

    var result: StreamHeader
    Swag.init(ref result)
    result.fileData  = data
    result.hardTiles = try input.flag()
    discard try input.read(3)
    let tiled = try input.flag()
    result.frequency   = try input.flag()
    result.orientation = cast(u8, try input.read(3))
    let indexed = try input.flag()
    result.overlap = cast(u8, try input.read(2))
    let shortHeader = try input.flag()
    discard try input.flag()
    let windowing = try input.flag()
    result.trimFlexbits = try input.flag()
    discard try input.flag()
    result.swapRedBlue   = not (try input.flag())
    result.premultiplied = try input.flag()
    result.alphaPlane    = try input.flag()
    result.outputModel   = cast(u8, try input.read(4))
    let depth = try input.read(4)
    if result.overlap == 3 or result.outputModel > 8 or depth == 5 or (depth > 10 and depth != 15)
    {
        fail InvalidFormatError{"invalid JPEG XR codestream flags"}
    }

    const Depths: [16] ComponentDepth = [.Bilevel, .Byte, .Word, .SignedWord, .Half, .Byte, .SignedDword, .Float, .Packed555, .Packed101010, .Packed565, .Byte, .Byte, .Byte, .Byte, .BilevelInverted]
    result.depth = Depths[depth]
    let sizeBits = shortHeader ? 16_u32 : 32_u32
    let width    = try input.read(sizeBits)
    let height   = try input.read(sizeBits)
    if width >= Swag.S32.Max or height >= Swag.S32.Max
    {
        fail UnsupportedFormatError{"JPEG XR dimensions exceed image limits"}
    }

    result.width  = width + 1
    result.height = height + 1
    let columns = tiled ? (try input.read(12)) + 1 : 1_u32
    let rows    = tiled ? (try input.read(12)) + 1 : 1_u32
    if (not indexed and (result.frequency or columns > 1 or rows > 1)) or columns * rows > 65536
    {
        fail UnsupportedFormatError{"unsupported JPEG XR tile indexing"}
    }

    let extentBits = shortHeader ? 8_u32 : 16_u32

    // Explicit windows are read after the tile extents, so defer their bounds check.
    let maximumPadding = windowing ? 126_u32 : 15_u32
    result.tileWidths  = try readTileExtents(ref input, columns, extentBits, (result.width + maximumPadding) / 16)
    result.tileHeights = try readTileExtents(ref input, rows, extentBits, (result.height + maximumPadding) / 16)
    var bottom, right: u32
    if windowing
    {
        result.top  = try input.read(6)
        result.left = try input.read(6)
        bottom      = try input.read(6)
        right       = try input.read(6)
    }
    else
    {
        bottom = (16 - result.height % 16) % 16
        right  = (16 - result.width % 16) % 16
    }

    let paddedWidth  = result.width + result.left + right
    let paddedHeight = result.height + result.top + bottom
    if (paddedWidth & 15) or (paddedHeight & 15)
    {
        fail InvalidFormatError{"JPEG XR window does not align to macroblocks"}
    }

    result.columns = paddedWidth / 16
    result.rows    = paddedHeight / 16
    let extraColumns = (result.width + maximumPadding) / 16 - result.columns
    let extraRows    = (result.height + maximumPadding) / 16 - result.rows
    if result.tileWidths[columns - 1] <= extraColumns or result.tileHeights[rows - 1] <= extraRows
    {
        fail InvalidFormatError{"JPEG XR tile extents exceed the coded window"}
    }

    result.tileWidths[columns - 1] -= extraColumns
    result.tileHeights[rows - 1]   -= extraRows
    result.primary = try readPlaneHeader(ref input, result.depth, false)
    if result.alphaPlane
    {
        result.alpha = try readPlaneHeader(ref input, result.depth, true)
        if result.alpha.bands > result.primary.bands
        {
            fail InvalidFormatError{"JPEG XR alpha has more bands than its color plane"}
        }
    }

    if indexed
    {
        if (try input.read(16)) != 1
        {
            fail InvalidFormatError{"missing JPEG XR tile index marker"}
        }

        let packets = columns * rows * (result.frequency ? result.primary.bands : 1)
        for packets
        {
            result.offsets.add(try input.variable(MissingPacket))
        }
    }
    else
    {
        result.offsets.add(0)
    }

    let intervening = try input.variable()
    if (intervening and intervening < 4) or intervening > data.count - input.at
    {
        fail InvalidFormatError{"invalid JPEG XR profile record size"}
    }

    result.tailBytes = input.at + intervening
    try indexPacketEnds(ref result)

    return #move result
}

//! Format: JPEG 2000 Part 1 and Part 15 boxes, main headers and tile-part ranges.
//! Role: Validates component and tile geometry before packet and coefficient decoding.
//

#global namespace Jp2

using Core, Core.Errors

private const Signature: [12] u8 = [0, 0, 0, 12, 'j', 'P', ' ', ' ', 13, 10, 0x87, 10]
private const ImageBox           = 0x6A70_3268_u32
private const CodestreamBox      = 0x6A70_3263_u32
private const HeaderBox          = 0x6968_6472_u32
private const ColorBox           = 0x636F_6C72_u32
private const DefinitionBox      = 0x6364_6566_u32
private const PaletteBox         = 0x7063_6C72_u32
private const MappingBox         = 0x636D_6170_u32

internal struct Cursor
{
    bytes:  [..] const u8
    offset: u64
}

internal impl Cursor
{
    mtd const remaining()->u64 => .bytes.count - .offset

    mtd take(count: u64)->[..] const u8 fail
    {
        if count > .remaining()
        {
            fail InvalidFormatError{"JPEG 2000 data is truncated"}
        }

        let start = .offset
        .offset += count
        return .bytes[start until .offset]
    }

    mtd byte()->u8 fail
    {
        let field = try .take(1)
        return field[0]
    }

    mtd word()->u16 fail
    {
        let field = try .take(2)
        return (cast(u16, field[0]) << 8) | field[1]
    }

    mtd long()->u32 fail
    {
        let high = try .word()
        let low  = try .word()
        return (cast(u32, high) << 16) | low
    }

    mtd marker()->u16 fail
    {
        if (try .byte()) != 0xFF
        {
            fail InvalidFormatError{"JPEG 2000 marker prefix is missing"}
        }

        var code = try .byte()
        while code == 0xFF
        {
            code = try .byte()
        }

        if code < 0x30
        {
            fail InvalidFormatError{"JPEG 2000 marker code is invalid"}
        }

        return 0xFF00 | cast(u16, code)
    }

    mtd segment()->[..] const u8 fail
    {
        let length = try .word()
        if length < 2
        {
            fail InvalidFormatError{"JPEG 2000 marker length is invalid"}
        }

        return try .take(length - 2)
    }
}

internal struct Rect
{
    x0, y0, x1, y1: u32
}

internal impl Rect
{
    mtd const width()->u32  => .x1 - .x0
    mtd const height()->u32 => .y1 - .y0
}

internal struct Geometry
{
    canvas:               Rect
    tileX0, tileY0, tileWidth, tileHeight: u32
    tilesX, tilesY:       u32
    count:                u32
    precisions:           Array!{u32}
    samplingX, samplingY: Array!{u32}
    signedSamples:        Array!{bool}
}

internal impl Geometry
{
    mtd const tileBounds(which: u32)->Rect
    {
        let x = cast(u64, .tileX0) + cast(u64, which % .tilesX) * .tileWidth
        let y = cast(u64, .tileY0) + cast(u64, which / .tilesX) * .tileHeight
        return {cast(u32, Math.max(x, .canvas.x0)),
                cast(u32, Math.max(y, .canvas.y0)),
                cast(u32, Math.min(x + .tileWidth, .canvas.x1)),
                cast(u32, Math.min(y + .tileHeight, .canvas.y1))}
    }

    mtd const componentBounds(bounds: Rect, component: u32)->Rect
    {
        let dx = .samplingX[component]
        let dy = .samplingY[component]
        return {divideCeiling(bounds.x0, dx), divideCeiling(bounds.y0, dy),
                divideCeiling(bounds.x1, dx), divideCeiling(bounds.y1, dy)}
    }
}

internal enum PacketOrder: u8
{
    LRCP
    RLCP
    RPCL
    PCRL
    CPRL
}

internal struct Progression
{
    firstResolution, endResolution, firstComponent, endComponent, endLayer: u32
    order: PacketOrder
}

internal struct PocHeader
{
    offset:  u64
    records: [..] const u8
}

private const PacketOrders: [5] PacketOrder = [.LRCP, .RLCP, .RPCL, .PCRL, .CPRL]

internal func readProgression(input: *Cursor)->Progression fail
{
    let firstResolution = cast(u32, try input.byte())
    let firstComponent  = cast(u32, try input.byte())
    let endLayer        = cast(u32, try input.word())
    let endResolution   = cast(u32, try input.byte())
    let componentByte   = cast(u32, try input.byte())
    let endComponent    = componentByte ? componentByte : 256_u32
    let order           = try input.byte()
    if firstResolution >= endResolution or
       endResolution > 33 or
       firstComponent >= endComponent or
       not endLayer or
       order >= PacketOrders.count
    {
        fail InvalidFormatError{"JPEG 2000 progression bounds or order are invalid"}
    }

    return {firstResolution, endResolution, firstComponent, endComponent, endLayer, PacketOrders[order]}
}

private func checkProgressionRecords(records: [..] const u8) fail
{
    // The supported component count uses the one-byte component form from T.800 A.6.6.
    if not records.count or records.count % 7
    {
        fail InvalidFormatError{"JPEG 2000 progression marker has an invalid length"}
    }

    var input = Cursor{records}
    while input.remaining()
    {
        discard try readProgression(ref input)
    }
}

internal struct Coding
{
    order:     PacketOrder
    layers:    u32
    multipleComponent, sop, eph, reversible: bool
    levels:    u32
    blockX, blockY, style: u8
    precincts: [33] u8
}

internal const DirectChannel = Swag.U32.Max

// Code block style of Part 15 high-throughput coding.
internal const HighThroughput = 0x40_u8

internal struct Palette
{
    entries, columns: u32
    precision:        [4] u32
    samples:          Array!{u16}
}

internal const NoTransform = Swag.U32.Max

// Part 2 nonlinear point transform, applied to the samples after every other step.
internal struct PointTransform
{
    complement:       bool            // Negative samples have complemented magnitudes.
    points:           Array!{f32}     // Lookup of normalized samples, empty when they are linear.
    minimum, maximum: f32             // Range of the input that the lookup covers.
}

internal struct Stream
{
    bytes:            [..] const u8
    geometry:         Geometry
    coding:           Coding
    planar:           bool     // Components are read as independent rasters.
    quantization:     Array!{[..] const u8}
    codings:          Array!{Coding}     // The common coding with the overrides of each component.
    transforms:       Array!{PointTransform}
    transformOf:      Array!{u32}     // Point transform of each component, or `NoTransform`.
    waveletOverrides: u32
    roiShifts:        Array!{u32}
    channels:         [5] u32
    channelCount:     u32
    paletteColumns:   [5] u32
    palette:          Palette
    sycc:             bool
    tilesOffset:      u64
    progression:      [..] const u8 = ""
    icc:              [..] const u8
}

private struct Box
{
    kind: u32
    body: [..] const u8
}

private impl Box
{
    func read(input: *Cursor)->Box fail
    {
        let available = input.remaining()
        var bytes     = cast(u64, (try input.long()))
        let kind      = try input.long()
        if bytes == 1
        {
            let high = try input.long()
            let low  = try input.long()
            bytes = (cast(u64, high) << 32) | low
        }
        else if not bytes
        {
            bytes = available
        }

        let headerSize = available - input.remaining()
        if bytes < headerSize or bytes > available
        {
            fail InvalidFormatError{"JPEG 2000 box length is invalid"}
        }

        return {kind, try input.take(bytes - headerSize)}
    }
}

private struct Header
{
    width, height, count, color: u32
    channelCount:   u32
    channels:       [5] u32 = [0, 1, 2, 3, 4]
    sources:        [5] u32 = [0, 1, 2, 3, 4]
    paletteColumns: [5] u32 = [DirectChannel, DirectChannel, DirectChannel, DirectChannel, DirectChannel]
    palette:        Palette
    hasAlpha:       bool
    icc:            [..] const u8
}

private func readDefinitions(box: [..] const u8, header: *Header) fail
{
    var input = Cursor{box}
    let count = cast(u32, (try input.word()))
    if not count or count > header.channelCount or input.remaining() != count * 6
    {
        fail InvalidFormatError{"JPEG 2000 channel definitions have an invalid size"}
    }

    let colors = header.color == 12 ? 4_u32 : (header.channelCount <= 2 ? 1_u32 : 3_u32)
    var mapping: [5] u32 = [Swag.U32.Max, Swag.U32.Max, Swag.U32.Max, Swag.U32.Max, Swag.U32.Max]
    var seen:    u32
    for count
    {
        let channel = cast(u32, (try input.word()))
        let kind    = try input.word()
        let role    = try input.word()
        if channel >= header.channelCount or (seen & (1_u32 << channel))
        {
            fail InvalidFormatError{"JPEG 2000 channel definition index is invalid"}
        }

        seen |= 1_u32 << channel
        var position: u32
        if kind == 1 and role == 0 and colors < 4
        {
            header.hasAlpha = true
            position        = colors
        }
        else if kind == 0 and role >= 1 and role <= colors
        {
            position = role - 1
        }
        else
        {
            fail UnsupportedFormatError{"JPEG 2000 uses unsupported channel mapping"}
        }

        if mapping[position] != Swag.U32.Max
        {
            fail UnsupportedFormatError{"JPEG 2000 has multiple channels with the same role"}
        }

        mapping[position] = channel
    }

    var source: u32
    for position in colors where mapping[position] == Swag.U32.Max
    {
        while source < header.channelCount and (seen & (1_u32 << source))
        {
            source += 1
        }

        if source >= header.channelCount
        {
            fail InvalidFormatError{"JPEG 2000 channel definitions omit a color plane"}
        }

        mapping[position] = source
        source += 1
    }

    header.channels = mapping
}

private func readPalette(bytes: [..] const u8)->Palette fail
{
    var input   = Cursor{bytes}
    let entries = cast(u32, (try input.word()))
    let columns = cast(u32, (try input.byte()))
    if not entries or entries > 1024 or not columns
    {
        fail InvalidFormatError{"JPEG 2000 palette has an invalid shape"}
    }

    if columns > 4
    {
        fail UnsupportedFormatError{"JPEG 2000 palette needs at most four columns"}
    }

    var result = Palette{entries: entries, columns: columns}
    let depths = try input.take(columns)
    var rowBytes: u32
    for column in columns
    {
        let precision = cast(u32, depths[column] & 127) + 1
        if precision > 16
        {
            fail UnsupportedFormatError{"JPEG 2000 palette needs a precision up to 16 bits"}
        }

        result.precision[column] = precision
        rowBytes += (precision + 7) / 8
    }

    if input.remaining() != entries * rowBytes
    {
        fail InvalidFormatError{"JPEG 2000 palette entries have an invalid size"}
    }

    result.samples.reserve(entries * columns)
    for entries
    {
        for column in columns
        {
            let precision = result.precision[column]
            let range     = (1_u32 << precision) - 1
            var level     = precision <= 8 ? cast(u32, (try input.byte())) : cast(u32, (try input.word()))

            // A signed table uses two's complement. Bias it into the display range.
            if depths[column] & 128
            {
                level ^= 1_u32 << (precision - 1)
            }

            result.samples.add(cast(u16, level & range))
        }
    }

    return #move result
}

private func readMappings(bytes: [..] const u8, header: *Header) fail
{
    if bytes.count % 4 or bytes.count < 4
    {
        fail InvalidFormatError{"JPEG 2000 component mappings have an invalid size"}
    }

    if bytes.count > 16
    {
        fail UnsupportedFormatError{"JPEG 2000 supports at most four output channels"}
    }

    var source = Cursor{bytes}
    header.channelCount = cast(u32, bytes.count / 4)
    for channel in header.channelCount
    {
        let component = try source.word()
        let method    = try source.byte()
        let column    = try source.byte()
        if component >= header.count or
           method > 1 or
           (method == 0 and column) or
           (method == 1 and column >= header.palette.columns)
        {
            fail InvalidFormatError{"JPEG 2000 component mapping is invalid"}
        }

        header.sources[channel]        = component
        header.paletteColumns[channel] = method == 0 ? DirectChannel : column
    }
}

private func readImageHeader(bytes: [..] const u8, width: u32 = 0, height: u32 = 0, count: u32 = 0)->Header fail
{
    var input  = Cursor{bytes}
    var header = Header{width, height, count, icc: ""}
    var definitions, mappings: maybe [..] const u8
    while input.remaining()
    {
        let box = try Box.read(ref input)
        if not header.count and box.kind != HeaderBox
        {
            fail InvalidFormatError{"JPEG 2000 image header must precede its properties"}
        }

        var body = Cursor{box.body}
        switch box.kind
        {
        case HeaderBox:
            if header.count or box.body.count != 14
            {
                fail InvalidFormatError{"JPEG 2000 image header is duplicated or malformed"}
            }

            header.height = try body.long()
            header.width  = try body.long()
            header.count  = try body.word()
            if not header.width or not header.height or not header.count or header.count > 5
            {
                fail UnsupportedFormatError{"JPEG 2000 image header dimensions or channel count are unsupported"}
            }

            discard try body.byte()     // Bits per component, verified in the codestream.
            if (try body.byte()) != 7
            {
                fail UnsupportedFormatError{"JPEG 2000 image box does not contain a Part 1 codestream"}
            }

        case ColorBox:
            let method = try body.byte()
            discard try body.take(2)     // Precedence and approximation are zero in baseline JP2.
            if method == 1
            {
                let color = try body.long()
                if color != 12 and color != 16 and color != 17 and color != 18
                {
                    fail UnsupportedFormatError{"JPEG 2000 color space is unsupported"}
                }

                header.color = color
            }
            else if method == 2
            {
                header.icc = try body.take(body.remaining())
            }
            else
            {
                fail UnsupportedFormatError{"JPEG 2000 color specification is unsupported"}
            }

        case DefinitionBox:
            if definitions
            {
                fail InvalidFormatError{"JPEG 2000 channel definitions are duplicated"}
            }

            definitions = box.body

        case PaletteBox:
            if header.palette.entries
            {
                fail InvalidFormatError{"JPEG 2000 palette is duplicated"}
            }

            header.palette = try readPalette(box.body)

        case MappingBox:
            if mappings
            {
                fail InvalidFormatError{"JPEG 2000 component mappings are duplicated"}
            }

            mappings = box.body
        }
    }

    if not header.count
    {
        fail InvalidFormatError{"JPEG 2000 image header is missing"}
    }

    header.channelCount = header.count
    if (header.palette.entries != 0) != (mappings != null)
    {
        fail InvalidFormatError{"JPEG 2000 palette and component mappings must occur together"}
    }

    if let mapping = mappings
    {
        try readMappings(mapping, ref header)
    }

    if let definition = definitions
    {
        try readDefinitions(definition, ref header)
    }

    return #move header
}

private func divideCeiling(value, divisor: u32)->u32 => value / divisor + cast(u32, value % divisor != 0)

private const MaxImageComponents = 5_u32
private const MaxComponents      = 16384_u32

private func readSize(bytes: [..] const u8, planar = false)->Geometry fail
{
    var input = Cursor{bytes}
    var result: Geometry
    discard try input.word()     // Rsiz capabilities. Unsupported coding features have their own markers.
    result.canvas.x1  = try input.long()
    result.canvas.y1  = try input.long()
    result.canvas.x0  = try input.long()
    result.canvas.y0  = try input.long()
    result.tileWidth  = try input.long()
    result.tileHeight = try input.long()
    result.tileX0     = try input.long()
    result.tileY0     = try input.long()
    result.count      = try input.word()
    let canvas = result.canvas
    if canvas.x0 >= canvas.x1 or
       canvas.y0 >= canvas.y1 or
       canvas.x1 > Swag.S32.Max or
       canvas.y1 > Swag.S32.Max or
       not result.tileWidth or
       not result.tileHeight or
       result.tileX0 > canvas.x0 or
       result.tileY0 > canvas.y0 or
       canvas.x0 - result.tileX0 >= result.tileWidth or
       canvas.y0 - result.tileY0 >= result.tileHeight
    {
        fail InvalidFormatError{"JPEG 2000 canvas or tile grid is invalid"}
    }

    result.tilesX = divideCeiling(canvas.x1 - result.tileX0, result.tileWidth)
    result.tilesY = divideCeiling(canvas.y1 - result.tileY0, result.tileHeight)
    if cast(u64, result.tilesX) * result.tilesY > Swag.U16.Max or result.count > (planar ? MaxComponents : MaxImageComponents)
    {
        fail UnsupportedFormatError{"JPEG 2000 tile or component count exceeds the supported range"}
    }

    if not result.count or input.remaining() != 3 * result.count
    {
        fail InvalidFormatError{"JPEG 2000 component table has an invalid length"}
    }

    for result.count
    {
        let bits      = try input.byte()
        let dx        = try input.byte()
        let dy        = try input.byte()
        let precision = cast(u32, bits & 0x7F) + 1
        if not dx or not dy
        {
            fail InvalidFormatError{"JPEG 2000 component sampling must be positive"}
        }

        if precision > (planar ? 32_u32 : 16_u32)
        {
            fail UnsupportedFormatError{"JPEG 2000 needs a precision up to 16 bits"}
        }

        result.precisions.add(precision)
        result.samplingX.add(dx)
        result.samplingY.add(dy)
        result.signedSamples.add((bits & 0x80) != 0)
    }

    return result
}

private func readCodingParameters(input: *Cursor, result: *Coding, explicit: bool) fail
{
    let levels  = try input.byte()
    let blockX  = cast(u32, (try input.byte())) + 2
    let blockY  = cast(u32, (try input.byte())) + 2
    let style   = try input.byte()
    let wavelet = try input.byte()
    if levels > 32 or blockX > 10 or blockY > 10 or blockX + blockY > 12 or wavelet > 1
    {
        fail InvalidFormatError{"JPEG 2000 coding style is invalid"}
    }

    // High-throughput blocks replace every other mode except vertically causal contexts.
    if (style & 0x80) or ((style & HighThroughput) and (style & ~(HighThroughput | 8)))
    {
        fail UnsupportedFormatError{"JPEG 2000 coding style needs an unimplemented code block mode"}
    }

    let resolutions = cast(u32, levels) + 1
    if input.remaining() != (explicit ? resolutions : 0_u32)
    {
        fail InvalidFormatError{"JPEG 2000 resolution precinct table has an invalid length"}
    }

    result.reversible = wavelet != 0
    result.levels     = levels
    result.blockX     = cast(u8, blockX)
    result.blockY     = cast(u8, blockY)
    result.style      = style
    for r in resolutions
    {
        let dimensions = explicit ? (try input.byte()) : 0xFF
        if r and (not (dimensions & 15) or not (dimensions >> 4))
        {
            fail InvalidFormatError{"JPEG 2000 high-resolution precinct cannot have a zero exponent"}
        }

        result.precincts[r] = dimensions
    }
}

private func readCoding(bytes: [..] const u8)->Coding fail
{
    var input  = Cursor{bytes}
    let flags  = try input.byte()
    let order  = try input.byte()
    let layers = try input.word()
    let mct    = try input.byte()
    if not layers or order > 4 or mct > 1
    {
        fail InvalidFormatError{"JPEG 2000 coding style is invalid"}
    }

    if flags & 0xF8
    {
        fail UnsupportedFormatError{"JPEG 2000 coding style needs an unimplemented packet mode"}
    }

    var result = Coding{order: PacketOrders[order], layers: layers,
                        multipleComponent: mct != 0, sop: (flags & 2) != 0, eph: (flags & 4) != 0}
    try readCodingParameters(ref input, ref result, (flags & 1) != 0)
    return result
}

// Reads the coding of a component, which can change its code blocks, precincts and wavelet.
private func readComponentCoding(bytes: [..] const u8, common: *const Coding)->Coding fail
{
    var input = Cursor{bytes}
    let flags = try input.byte()
    if flags & 0xFE
    {
        fail UnsupportedFormatError{"JPEG 2000 component coding style needs an unimplemented mode"}
    }

    var result = deref common
    try readCodingParameters(ref input, ref result, (flags & 1) != 0)
    if result.levels != common.levels
    {
        fail UnsupportedFormatError{"JPEG 2000 components need the same number of resolutions"}
    }

    return result
}

private func checkComponentSampling(stream: *const Stream) fail
{
    let geometry = ref stream.geometry
    if not stream.sycc
    {
        for c in geometry.count
        {
            if geometry.samplingX[c] != 1 or geometry.samplingY[c] != 1
            {
                fail UnsupportedFormatError{"JPEG 2000 component subsampling requires sYCC"}
            }
        }

        return
    }

    let y  = stream.channels[0]
    let cb = stream.channels[1]
    let cr = stream.channels[2]
    let dx = geometry.samplingX[cb]
    let dy = geometry.samplingY[cb]
    if geometry.samplingX[y] != 1 or
       geometry.samplingY[y] != 1 or
       geometry.samplingX[cr] != dx or
       geometry.samplingY[cr] != dy or
       dx > 2 or
       dy > dx
    {
        fail UnsupportedFormatError{"JPEG 2000 sYCC requires 4:4:4, 4:2:2, or 4:2:0 sampling"}
    }

    if geometry.signedSamples[y] or geometry.signedSamples[cb] or geometry.signedSamples[cr]
    {
        fail UnsupportedFormatError{"JPEG 2000 sYCC color needs unsigned components"}
    }

    if geometry.count == 4
    {
        let alpha = stream.channels[3]
        if geometry.samplingX[alpha] != 1 or geometry.samplingY[alpha] != 1
        {
            fail UnsupportedFormatError{"JPEG 2000 sYCC alpha requires full sampling"}
        }
    }
}

// Only raw codestreams let the caller supply the interpretation of independent samples.
internal func rawSubsampling(bytes: [..] const u8)->bool fail
{
    if bytes.count < 2 or bytes[0] != 0xFF or bytes[1] != 0x4F
    {
        return false
    }

    var input = Cursor{bytes, 2}
    if (try input.marker()) != 0xFF51
    {
        return false
    }

    let geometry = try readSize(try input.segment())
    for c in geometry.count
    {
        if geometry.samplingX[c] != 1 or geometry.samplingY[c] != 1
        {
            return true
        }
    }

    return false
}

internal struct EmbeddedHeader
{
    width, height: u32
    boxes:         [..] const u8
    sycc:          bool
}

// Reads the component of a marker, whose field widens beyond 256 components.
private func readComponentIndex(input: *Cursor, count: u32)->u32 fail
{
    let index = count > 256 ? cast(u32, try input.word()) : cast(u32, try input.byte())
    if index >= count
    {
        fail InvalidFormatError{"JPEG 2000 marker names a missing component"}
    }

    return index
}

// Reads the lookup of a point transform. Its points and range are fractions of their largest value.
private func readPointLookup(input: *Cursor, transform: *PointTransform) fail
{
    const FullRange = 4294967295.0_f64
    let last    = cast(u64, try input.word())
    let minimum = try input.long()
    let maximum = try input.long()
    let bits    = cast(u32, try input.byte())
    if not last or last > 8191 or minimum >= maximum or not bits or bits > 32
    {
        fail InvalidFormatError{"JPEG 2000 point transform lookup is invalid"}
    }

    let bytes  = bits <= 8 ? 1_u64 : (bits <= 16 ? 2_u64 : 4_u64)
    let scale  = 1.0_f64 / cast(f64, 1_u64 << cast(u32, bytes * 8))
    let points = try input.take((last + 1) * bytes)
    transform.minimum = cast(f32, minimum / FullRange)
    transform.maximum = cast(f32, maximum / FullRange)
    transform.points.reserve(last + 1)
    for i in last + 1
    {
        var value: u32
        for byte in points[i * bytes until (i + 1) * bytes]
        {
            value = (value << 8) | byte
        }

        transform.points.add(cast(f32, value * scale))
    }
}

// Reads a Part 2 nonlinear point transform. Types 3 and 4 complement the magnitude of negative
// samples, so that sign-and-magnitude floating-point patterns are ordered integers.
private func readPointTransform(segment: [..] const u8, stream: *Stream, fallback: *u32) fail
{
    const AllComponents = 0xFFFF_u16
    var input = Cursor{segment}
    let which = try input.word()
    discard try input.byte()     // Repeats the sample depth of the size marker.
    let kind = try input.byte()
    if kind == 1 or kind > 4
    {
        fail UnsupportedFormatError{"JPEG 2000 point transform is unsupported"}
    }

    var transform = PointTransform{complement: kind >= 3}
    if kind == 2 or kind == 4
    {
        try readPointLookup(ref input, ref transform)
    }

    if input.remaining() or (which != AllComponents and which >= stream.geometry.count)
    {
        fail InvalidFormatError{"JPEG 2000 point transform has an invalid length or component"}
    }

    let index = cast(u32, stream.transforms.count)
    stream.transforms.add(#move transform)
    if which == AllComponents
    {
        deref fallback = index
    }
    else
    {
        stream.transformOf[which] = index
    }
}

// Reads the markers from the size to the first tile part.
private func readMainHeader(data: *Cursor, result: *Stream) fail
{
    let count = result.geometry.count
    var defaultQuant:    [..] const u8 = ""
    var componentCoding: Array!{[..] const u8}
    var roiSeen:         Array!{bool}
    for count
    {
        result.quantization.add("")
        result.transformOf.add(NoTransform)
        componentCoding.add("")
    }

    roiSeen.resize(count)
    result.roiShifts.resize(count)
    var commonTransform: u32 = NoTransform
    while true
    {
        let marker = try data.marker()
        if marker == 0xFF90
        {
            result.tilesOffset = data.offset - 2
            break
        }

        let segment = try data.segment()
        switch marker
        {
        case 0xFF52:
            if result.coding.layers
            {
                fail InvalidFormatError{"JPEG 2000 main coding style is duplicated"}
            }

            result.coding = try readCoding(segment)

        case 0xFF53:
            var input = Cursor{segment}
            let which = try readComponentIndex(ref input, count)
            if not input.remaining() or componentCoding[which].count
            {
                fail InvalidFormatError{"JPEG 2000 component coding style is invalid or duplicated"}
            }

            componentCoding[which] = segment[input.offset to]

        case 0xFF5C:
            if defaultQuant.count
            {
                fail InvalidFormatError{"JPEG 2000 default quantization is duplicated"}
            }

            defaultQuant = segment

        case 0xFF5D:
            var input = Cursor{segment}
            let which = try readComponentIndex(ref input, count)
            if not input.remaining() or result.quantization[which].count
            {
                fail InvalidFormatError{"JPEG 2000 component quantization is invalid"}
            }

            result.quantization[which] = segment[input.offset to]

        case 0xFF5E:
            var input = Cursor{segment}
            let which = try readComponentIndex(ref input, count)
            let style = try input.byte()
            let shift = try input.byte()
            if input.remaining() or roiSeen[which]
            {
                fail InvalidFormatError{"JPEG 2000 region-of-interest marker is invalid or duplicated"}
            }

            if style or shift > 30
            {
                fail UnsupportedFormatError{"JPEG 2000 region-of-interest coding needs a supported maximum shift"}
            }

            roiSeen[which] = true
            result.roiShifts[which] = shift

        case 0xFF5F:
            if result.progression.count
            {
                fail InvalidFormatError{"JPEG 2000 main progression marker is duplicated"}
            }

            if count > 256
            {
                fail UnsupportedFormatError{"JPEG 2000 progression changes support at most 256 components"}
            }

            try checkProgressionRecords(segment)
            result.progression = segment

        case 0xFF50:

            // Part 15 is the only extension. Its own field repeats what the coding style tells.
            var capabilities = Cursor{segment}
            if (try capabilities.long()) != 0x0002_0000
            {
                fail UnsupportedFormatError{"JPEG 2000 codestream requires unsupported capabilities"}
            }

        case 0xFF76:
            if not result.planar
            {
                fail UnsupportedFormatError{"JPEG 2000 images do not support a nonlinear point transform"}
            }

            try readPointTransform(segment, result, ref commonTransform)

        case 0xFF55, 0xFF56, 0xFF57, 0xFF59, 0xFF64:

            // Tile/packet lengths are verified from the tile-part bounds and packet headers.
            // Profiles only restrict what the other markers may hold.
            discard segment

        default:
            fail UnsupportedFormatError{"JPEG 2000 main header contains an unsupported marker"}
        }
    }

    if not result.coding.layers or not defaultQuant.count
    {
        fail InvalidFormatError{"JPEG 2000 coding style or quantization is missing"}
    }

    for ref payload in result.quantization where not (deref payload).count
    {
        deref payload = defaultQuant
    }

    for ref transform in result.transformOf where (deref transform) == NoTransform
    {
        deref transform = commonTransform
    }

    for c in count
    {
        let coded = componentCoding[c]
        result.codings.add(coded.count ? try readComponentCoding(coded, ref result.coding) : result.coding)
        if result.roiShifts[c] and (result.codings[c].style & HighThroughput)
        {
            fail UnsupportedFormatError{"JPEG 2000 high-throughput blocks do not support regions of interest"}
        }
    }
}

internal func readStream(input: [..] const u8, options: DecodeOptions, cmyk = false, embedded: maybe *const EmbeddedHeader = null, directComponents = 0_u32)->Stream fail
{
    if options.maxInputBytes and input.count > options.maxInputBytes
    {
        fail UnsupportedFormatError{"JPEG 2000 exceeds the encoded byte limit"}
    }

    var result = Stream{bytes: "", icc: ""}
    var header = Header{icc: ""}
    if not embedded and
       input.count >= Signature.count and
       Slice.equals(input[until Signature.count], Signature)
    {
        var boxes = Cursor{input, Signature.count}
        while boxes.remaining()
        {
            let box = try Box.read(ref boxes)
            if box.kind == ImageBox
            {
                if header.count
                {
                    fail InvalidFormatError{"JPEG 2000 image header box is duplicated"}
                }

                header = try readImageHeader(box.body)
            }
            else if box.kind == CodestreamBox
            {
                if result.bytes.count
                {
                    fail UnsupportedFormatError{"JPEG 2000 container holds multiple codestreams"}
                }

                result.bytes = box.body
            }
        }

        if not header.count or not result.bytes.count
        {
            fail InvalidFormatError{"JPEG 2000 container has no image header or codestream"}
        }
    }
    else
    {
        result.bytes = input
    }

    var data = Cursor{result.bytes}
    if (try data.word()) != 0xFF4F or (try data.marker()) != 0xFF51
    {
        fail InvalidFormatError{"JPEG 2000 codestream has no start or size marker"}
    }

    result.geometry = try readSize(try data.segment())
    if embedded
    {
        let canvas = result.geometry.canvas
        if canvas.width() != embedded.width or canvas.height() != embedded.height
        {
            fail InvalidFormatError{"JPEG 2000 codestream does not match its embedded image size"}
        }

        header = try readImageHeader(embedded.boxes, embedded.width, embedded.height, result.geometry.count)
        if embedded.sycc and result.geometry.count >= 3
        {
            if header.color and header.color != 18
            {
                fail InvalidFormatError{"JPEG 2000 embedded color and image properties disagree"}
            }

            header.color = 18
        }
    }

    try readMainHeader(ref data, ref result)
    let count = result.geometry.count
    if header.count and
       (header.count != count or
        header.width != result.geometry.canvas.width() or
        header.height != result.geometry.canvas.height())
    {
        fail InvalidFormatError{"JPEG 2000 image and codestream headers disagree"}
    }

    result.sycc = header.color == 18
    for c in count where result.codings[c].reversible != result.coding.reversible
    {
        result.waveletOverrides |= 1_u32 << c
    }

    if (result.sycc and result.waveletOverrides) or
       (result.coding.multipleComponent and
        (result.waveletOverrides & 7) != 0 and
        (result.waveletOverrides & 7) != 7)
    {
        fail UnsupportedFormatError{"JPEG 2000 color transform needs compatible wavelets"}
    }

    if directComponents
    {
        if header.count or
           count != directComponents or
           result.coding.multipleComponent or
           result.waveletOverrides or
           result.geometry.tilesX != 1 or
           result.geometry.tilesY != 1
        {
            fail UnsupportedFormatError{"JPEG 2000 sampled colors need one raw tile with independent components"}
        }

        for c in count
        {
            let geometry = ref result.geometry
            let bounds   = geometry.componentBounds(geometry.canvas, c)
            if geometry.precisions[c] != 8 or
               geometry.signedSamples[c] or
               geometry.samplingX[c] > 2 or
               geometry.samplingY[c] > 2 or
               not bounds.width() or
               not bounds.height()
            {
                fail UnsupportedFormatError{"JPEG 2000 sampled colors need nonempty unsigned eight-bit planes at step one or two"}
            }
        }

        return #move result
    }

    if result.geometry.count > 4
    {
        fail UnsupportedFormatError{"JPEG 2000 decoded images support at most four components"}
    }

    result.channelCount = header.count ? header.channelCount : count
    let colors = result.channelCount <= 2 ? 1_u32 : 3_u32
    let alpha  = result.channelCount == 2 or result.channelCount == 4
    for c in result.channelCount
    {
        let position = header.channels[c]
        result.channels[c]       = header.sources[position]
        result.paletteColumns[c] = header.paletteColumns[position]
    }

    result.palette = #move header.palette
    if cmyk
    {
        if result.channelCount != 4 or
           (header.count and header.color != 12) or
           header.hasAlpha or
           header.icc.count or
           result.palette.entries
        {
            fail UnsupportedFormatError{"JPEG 2000 CMYK requires four ink components without a palette or alpha channel"}
        }

        for c in count
        {
            if result.geometry.precisions[c] != 8 or result.geometry.signedSamples[c]
            {
                fail UnsupportedFormatError{"JPEG 2000 CMYK needs unsigned eight-bit components"}
            }
        }
    }
    else if header.color == 12 or
            alpha != header.hasAlpha or
            ((header.color == 16 or result.sycc) and colors != 3) or
            (header.color == 17 and colors != 1)
    {
        fail UnsupportedFormatError{"JPEG 2000 needs grayscale or RGB with explicitly identified straight alpha"}
    }

    if result.palette.entries and (result.sycc or result.coding.multipleComponent)
    {
        fail UnsupportedFormatError{"JPEG 2000 palette needs independent RGB or gray components"}
    }

    if result.coding.multipleComponent and
       (colors != 3 or
        result.sycc or
        result.channels[0] != 0 or
        result.channels[1] != 1 or
        result.channels[2] != 2)
    {
        fail UnsupportedFormatError{"JPEG 2000 component transform needs the original first three channels"}
    }

    result.icc = header.icc
    try checkComponentSampling(ref result)
    return #move result
}

// Reads a raw codestream whose components are rasters of any count, sampling and precision up to
// 32 bits, without an interpretation as colors.
internal func readPlanarStream(input: [..] const u8)->Stream fail
{
    var result = Stream{bytes: input, icc: "", planar: true}
    var data   = Cursor{input}
    if (try data.word()) != 0xFF4F or (try data.marker()) != 0xFF51
    {
        fail InvalidFormatError{"JPEG 2000 codestream has no start or size marker"}
    }

    result.geometry = try readSize(try data.segment(), planar: true)
    try readMainHeader(ref data, ref result)
    return #move result
}

internal struct TilePart
{
    index, number, total: u32
    data:        [..] const u8
    progression: [..] const u8 = ""
}

internal func readTilePart(input: *Cursor, stream: *const Stream)->TilePart fail
{
    if (try input.marker()) != 0xFF90
    {
        fail InvalidFormatError{"JPEG 2000 tile-part start marker is invalid"}
    }

    let start = input.offset - 2
    if (try input.word()) != 10
    {
        fail InvalidFormatError{"JPEG 2000 tile-part header length is invalid"}
    }

    let index = try input.word()
    var size  = cast(u64, (try input.long()))
    let part  = try input.byte()
    let total = try input.byte()
    if not size
    {
        // Psot zero is permitted on the final tile part, which ends at EOC.
        let end = input.bytes.count
        if input.remaining() < 4 or input.bytes[end - 2] != 0xFF or input.bytes[end - 1] != 0xD9
        {
            fail InvalidFormatError{"JPEG 2000 final tile part has no codestream end marker"}
        }

        size = end - start - 2
    }

    if index >= stream.geometry.tilesX * stream.geometry.tilesY or
       (total and part >= total) or
       size < 14 or
       size > input.bytes.count - start
    {
        fail InvalidFormatError{"JPEG 2000 tile-part index or size is invalid"}
    }

    var tile = Cursor{try input.take(size - 12)}
    var progression: [..] const u8 = ""
    while true
    {
        let marker = try tile.marker()
        if marker == 0xFF93
        {
            return {index, part, total, tile.bytes[tile.offset to], progression}
        }

        if marker == 0xFF5F
        {
            if progression.count
            {
                fail InvalidFormatError{"JPEG 2000 tile-part progression marker is duplicated"}
            }

            progression = try tile.segment()
            try checkProgressionRecords(progression)
            continue
        }

        if marker != 0xFF58 and marker != 0xFF64
        {
            fail UnsupportedFormatError{"JPEG 2000 tile header overrides are unsupported"}
        }

        discard try tile.segment()
    }
}

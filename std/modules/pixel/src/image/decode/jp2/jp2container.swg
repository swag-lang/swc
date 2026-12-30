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
    mtd const remaining()->u64
        where never writes => .bytes.count - .offset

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

    // Some encoders leave out the end marker, and others write padding around it. The tile parts
    // therefore end at the first other marker, and the caller checks that none is missing.
    mtd const isAtTilePart()->bool
    {
        return .remaining() >= 2 and .bytes[.offset] == 0xFF and .bytes[.offset + 1] == 0x90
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
    stepX, stepY:         u32     // Reference grid steps between image pixels, shared by every component.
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

    // Bounds of an image whose pixels follow the common step of the components.
    mtd const imageBounds()->Rect => divided(.canvas, .stepX, .stepY)

    // Whether some components have fewer samples than the image has pixels.
    mtd const isSubsampled()->bool
    {
        for c in .count
        {
            if .samplingX[c] != .stepX or .samplingY[c] != .stepY
            {
                return true
            }
        }

        return false
    }

    private func divided(bounds: Rect, dx, dy: u32)->Rect
    {
        return {divideCeiling(bounds.x0, dx), divideCeiling(bounds.y0, dy),
                divideCeiling(bounds.x1, dx), divideCeiling(bounds.y1, dy)}
    }

    mtd const componentBounds(bounds: Rect, component: u32)->Rect
    {
        return divided(bounds, .samplingX[component], .samplingY[component])
    }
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

internal const DirectChannel = Swag.U32.Max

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

// Colors that decoded samples still need to be converted from. Color differences are handled apart,
// since their planes can be subsampled.
internal enum SampleColors
{
    Display     // Gray or RGB.
    Cmyk
    Lab
}

// The L*, a* and b* values of a sample at full scale and at zero. The offsets are in sample units.
internal struct LabEncoding
{
    ranges, offsets: [3] f32
    isExplicit:      bool
}

internal struct Stream
{
    bytes:            [..] const u8
    geometry:         Geometry
    using parameters: Parameters     // Parameters of the main header, which tiles can replace.
    planar:           bool           // Components are read as independent rasters.
    transforms:       Array!{PointTransform}
    transformOf:      Array!{u32}     // Point transform of each component, or `NoTransform`.
    channels:         [5] u32
    channelCount:     u32
    paletteColumns:   [5] u32
    palette:          Palette
    sycc:             bool
    colors:           SampleColors
    lab:              LabEncoding
    tilesOffset:      u64
    hasPacketHeaders: bool     // Packet headers of every tile part are in `packetHeaders`.
    packetHeaders:    Array!{u8}
    progression:      [..] const u8 = ""
    icc:              [..] const u8
}

internal impl Stream
{
    // Precision of the samples of a channel, after the palette.
    mtd const precisionOf(channel: u32)->u32
    {
        let column = .paletteColumns[channel]
        return column == DirectChannel ? .geometry.precisions[.channels[channel]] : .palette.precision[column]
    }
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

        // A codestream delimits its own data, even when its box announces more than the file holds.
        if kind == CodestreamBox
        {
            bytes = Math.min(bytes, available)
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
    lab:            LabEncoding
    icc:            [..] const u8
}

// Enumerated color spaces of a color specification box.
private const ColorCmyk  = 12_u32
private const ColorLab   = 14_u32
private const ColorSrgb  = 16_u32
private const ColorGray  = 17_u32
private const ColorSycc  = 18_u32
private const ColorEsycc = 24_u32

// Reads the optional parameters of the L*a*b* color space. Its illuminant is the white of the image,
// which displays as white.
private func readLabEncoding(input: *Cursor)->LabEncoding fail
{
    var result: #returntype
    if not input.remaining()
    {
        return result
    }

    for channel in 3
    {
        result.ranges[channel]  = cast(f32, try input.long())
        result.offsets[channel] = cast(f32, try input.long())
    }

    result.isExplicit = true
    return result
}

private func defaultLabEncoding(precisions: [3] u32)->LabEncoding
{
    // T.801 M.11.7.4: a* is centered, and b* keeps more room for yellow.
    return {[100, 170, 200],
            [0, cast(f32, 1_u32 << (precisions[1] - 1)), 0.375 * cast(f32, 1_u32 << precisions[2])]}
}

private func readDefinitions(box: [..] const u8, header: *Header) fail
{
    var input = Cursor{box}
    let count = cast(u32, (try input.word()))
    if not count or input.remaining() != count * 6
    {
        fail InvalidFormatError{"JPEG 2000 channel definitions have an invalid size"}
    }

    if count > header.channelCount
    {
        fail InvalidFormatError{"JPEG 2000 has more channel definitions than channels"}
    }

    let colors = header.color == ColorCmyk ? 4_u32 : (header.channelCount <= 2 ? 1_u32 : 3_u32)
    var mapping: [5] u32 = [Swag.U32.Max, Swag.U32.Max, Swag.U32.Max, Swag.U32.Max, Swag.U32.Max]
    var seen:    u32
    for _ in count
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
        else if kind == 0 and role == 0 and colors == 1
        {
            // The only color can describe the image as a whole.
            position = 0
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

    // A channel without a definition can only add opacity to the colors.
    if header.channelCount > colors and mapping[colors] == Swag.U32.Max
    {
        fail UnsupportedFormatError{"JPEG 2000 has a channel without a definition"}
    }

    header.channels = mapping
}

private func storedBits(precision: u32)->u32 => precision <= 8 ? 8 : 16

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
        rowBytes += storedBits(precision) / 8
    }

    if input.remaining() != entries * rowBytes
    {
        fail InvalidFormatError{"JPEG 2000 palette entries have an invalid size"}
    }

    result.samples.reserve(entries * columns)
    for _ in entries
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
                level &= range
            }
            else if level > range
            {
                // Some encoders declare the depth of the indices instead of the depth of the colors.
                result.precision[column] = storedBits(precision)
            }

            result.samples.add(cast(u16, level))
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
    var usedColumns: u32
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
        usedColumns |= method == 0 ? 0_u32 : 1_u32 << column
    }

    // Some encoders map every channel of an indexed image to the first column of a color palette.
    let columns = header.palette.columns
    if header.count == 1 and header.channelCount == columns and usedColumns != (1_u32 << columns) - 1
    {
        for channel in columns
        {
            header.paletteColumns[channel] = channel
        }
    }
}

// `outerMappings` holds the component mappings that some encoders write outside of the header.
private func readImageHeader(bytes, outerMappings: [..] const u8, width: u32 = 0, height: u32 = 0, count: u32 = 0)->Header fail
{
    var input  = Cursor{bytes}
    var header = Header{width, height, count, icc: ""}
    var definitions, mappings: maybe [..] const u8
    while input.remaining()
    {
        let box = try Box.read(ref input)
        if box.kind == HeaderBox and header.count
        {
            continue     // Readers use the first of several headers.
        }

        if not header.count and box.kind != HeaderBox
        {
            fail InvalidFormatError{"JPEG 2000 image header must precede its properties"}
        }

        var body = Cursor{box.body}
        switch box.kind
        {
        case HeaderBox:
            if box.body.count != 14
            {
                fail InvalidFormatError{"JPEG 2000 image header is malformed"}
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

            // Readers use the first specification that they support and ignore the others.
            if header.color or header.icc.count
            {
                continue
            }

            let method = try body.byte()
            discard try body.take(2)     // Precedence and approximation are zero in baseline JP2.
            if method == 1
            {
                let color = try body.long()
                switch color
                {
                case ColorLab:
                    header.lab = try readLabEncoding(ref body)

                case ColorCmyk, ColorSrgb, ColorGray, ColorSycc, ColorEsycc:

                    // The extended sYCC colors have the matrix of sYCC.
                    break

                default:
                    fail UnsupportedFormatError{"JPEG 2000 color space is unsupported"}
                }

                header.color = color == ColorEsycc ? ColorSycc : color
            }
            else if method == 2
            {
                header.icc = try body.take(body.remaining())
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

    if header.palette.entries and not mappings and outerMappings.count
    {
        mappings = outerMappings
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

    for _ in result.count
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
        result.stepX = cast(u32, try Math.gcd(result.stepX, dx))
        result.stepY = cast(u32, try Math.gcd(result.stepY, dy))
        result.signedSamples.add((bits & 0x80) != 0)
    }

    return result
}

// Checks that the color transform of the main header or of a tile can apply to the image.
internal func checkColorTransform(stream: *const Stream, parameters: *const Parameters) fail
{
    if not parameters.coding.multipleComponent
    {
        return
    }

    let geometry = ref stream.geometry
    let colors   = stream.channelCount <= 2 ? 1_u32 : 3_u32
    if stream.palette.entries
    {
        fail UnsupportedFormatError{"JPEG 2000 palette needs independent RGB or gray components"}
    }

    if colors != 3 or
       stream.sycc or
       stream.channels[0] != 0 or
       stream.channels[1] != 1 or
       stream.channels[2] != 2
    {
        fail UnsupportedFormatError{"JPEG 2000 component transform needs the original first three channels"}
    }

    let overrides = parameters.waveletOverrides & 7
    if overrides != 0 and overrides != 7
    {
        fail UnsupportedFormatError{"JPEG 2000 color transform needs compatible wavelets"}
    }

    for c in 1_u32 to 2
    {
        if geometry.samplingX[c] != geometry.samplingX[0] or geometry.samplingY[c] != geometry.samplingY[0]
        {
            fail InvalidFormatError{"JPEG 2000 color transform needs components with the same sampling"}
        }
    }
}

// A raw codestream names no color space. Its last two components are color differences when they
// share a coarser sampling than the first one, unless a color transform restores RGB.
private func hasChromaSampling(stream: *const Stream)->bool
{
    let geometry = ref stream.geometry
    if geometry.count != 3 or stream.coding.multipleComponent
    {
        return false
    }

    for signed in geometry.signedSamples where signed
    {
        return false
    }

    let dx = geometry.samplingX[1]
    let dy = geometry.samplingY[1]
    return dx == geometry.samplingX[2] and
           dy == geometry.samplingY[2] and
           dx >= geometry.samplingX[0] and
           dy >= geometry.samplingY[0] and
           dx * dy > geometry.samplingX[0] * geometry.samplingY[0]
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

// Joins the packed packet headers of a header, whose segments start with their position.
private func joinPacketHeaders(segments: *Array!{#type [..] const u8})->Array!{u8} fail
{
    var result: #returntype
    segments.sort(func(a, b) => a[0] <=> b[0])
    for segment, index in deref segments
    {
        if index and segment[0] == segments[index - 1][0]
        {
            fail InvalidFormatError{"JPEG 2000 packed packet headers are duplicated"}
        }

        result.add(segment[1 to])
    }

    return result
}

private func addPacketHeaders(segments: *Array!{#type [..] const u8}, segment: [..] const u8) fail
{
    if not segment.count
    {
        fail InvalidFormatError{"JPEG 2000 packed packet headers have no position"}
    }

    segments.add(segment)
}

// Reads the markers from the size to the first tile part.
private func readMainHeader(data: *Cursor, result: *Stream) fail
{
    let count = result.geometry.count
    var markers:       ParameterMarkers
    var packetHeaders: Array!{#type [..] const u8}
    for _ in count
    {
        result.transformOf.add(NoTransform)
    }

    var commonTransform: u32 = NoTransform
    for
    {
        let marker = try data.marker()
        if marker == 0xFF90
        {
            result.tilesOffset = data.offset - 2
            break
        }

        // These markers are reserved for later extensions and have no segment.
        if marker >= 0xFF30 and marker <= 0xFF3F
        {
            continue
        }

        let segment = try data.segment()
        if try markers.read(marker, segment, count)
        {
            continue
        }

        switch marker
        {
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

        case 0xFF60:
            try addPacketHeaders(ref packetHeaders, segment)

        case 0xFF55, 0xFF56, 0xFF57, 0xFF59, 0xFF63, 0xFF64:

            // Tile/packet lengths are verified from the tile-part bounds and packet headers.
            // Profiles only restrict what the other markers may hold. Component registration is
            // a display hint below the size of a sample.
            discard segment

        default:
            fail UnsupportedFormatError{"JPEG 2000 main header contains an unsupported marker"}
        }
    }

    result.parameters       = try markers.resolve(null, count)
    result.hasPacketHeaders = not packetHeaders.isEmpty()
    result.packetHeaders    = try joinPacketHeaders(ref packetHeaders)
    for ref transform in result.transformOf where (deref transform) == NoTransform
    {
        deref transform = commonTransform
    }
}

internal func readStream(input: [..] const u8, options: DecodeOptions, cmyk = false, embedded: maybe *const EmbeddedHeader = null, directComponents = 0_u32)->Stream fail
    where result from input or embedded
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
        // Boxes after the first codestream hold annotations and further images.
        var boxes = Cursor{input, Signature.count}
        var properties, mappings: maybe [..] const u8
        while boxes.remaining() and not result.bytes.count
        {
            let box = try Box.read(ref boxes)
            switch box.kind
            {
            case ImageBox:
                if properties
                {
                    fail InvalidFormatError{"JPEG 2000 image header box is duplicated"}
                }

                properties = box.body

            case MappingBox:
                mappings = box.body

            case CodestreamBox:
                result.bytes = box.body
            }
        }

        if not properties or not result.bytes.count
        {
            fail InvalidFormatError{"JPEG 2000 container has no image header before a codestream"}
        }

        header = try readImageHeader(properties, mappings orelse "")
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

        header = try readImageHeader(embedded.boxes, "", embedded.width, embedded.height, result.geometry.count)
        if embedded.sycc and result.geometry.count >= 3
        {
            if header.color and header.color != ColorSycc
            {
                fail InvalidFormatError{"JPEG 2000 embedded color and image properties disagree"}
            }

            header.color = ColorSycc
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

    result.sycc = header.color == ColorSycc or (not header.count and not embedded and hasChromaSampling(ref result))
    if directComponents
    {
        if header.count or
           count != directComponents or
           result.coding.multipleComponent or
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
    let colors = header.color == ColorCmyk ? 4_u32 : (result.channelCount <= 2 ? 1_u32 : 3_u32)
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
           (header.count and header.color != ColorCmyk) or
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
    else if (header.color == ColorCmyk and result.channelCount != 4) or
            ((header.color == ColorSrgb or header.color == ColorLab or result.sycc) and colors != 3) or
            (header.color == ColorGray and colors != 1)
    {
        fail UnsupportedFormatError{"JPEG 2000 channel count does not match its color space"}
    }
    else if header.color == ColorCmyk
    {
        result.colors = .Cmyk
    }
    else if header.color == ColorLab
    {
        result.colors = .Lab
        result.lab    = header.lab
        if not header.lab.isExplicit
        {
            result.lab = defaultLabEncoding([result.precisionOf(0), result.precisionOf(1), result.precisionOf(2)])
        }
    }

    if result.palette.entries and result.sycc
    {
        fail UnsupportedFormatError{"JPEG 2000 palette needs independent RGB or gray components"}
    }

    let geometry = ref result.geometry
    if result.sycc
    {
        // Signed color differences have the same zero as unsigned ones.
        if geometry.signedSamples[result.channels[0]]
        {
            fail UnsupportedFormatError{"JPEG 2000 sYCC color needs unsigned luma"}
        }
    }

    // These callers state the interpretation of the components and expect the size of the canvas.
    if (embedded or cmyk) and
       (geometry.stepX != 1 or geometry.stepY != 1 or (not result.sycc and geometry.isSubsampled()))
    {
        fail UnsupportedFormatError{"JPEG 2000 component subsampling requires sYCC in this container"}
    }

    result.icc = header.icc
    try checkColorTransform(ref result, ref result.parameters)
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
    data:                 [..] const u8 = ""
    progression:          [..] const u8 = ""
    parameters:           ParameterMarkers
    hasPacketHeaders:     bool     // Packet headers are in `packetHeaders` instead of `data`.
    packetHeaders:        Array!{u8}
}

internal func readTilePart(input: *Cursor, stream: *const Stream)->TilePart fail
    where result from input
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
        // Psot zero is permitted on the final tile part, which ends at EOC or with the data.
        let end    = input.bytes.count
        let hasEnd = input.remaining() >= 4 and input.bytes[end - 2] == 0xFF and input.bytes[end - 1] == 0xD9
        size = end - start - (hasEnd ? 2 : 0)
    }

    if index >= stream.geometry.tilesX * stream.geometry.tilesY or
       (total and part > total) or
       size < 14 or
       size > input.bytes.count - start
    {
        fail InvalidFormatError{"JPEG 2000 tile-part index or size is invalid"}
    }

    var tile   = Cursor{try input.take(size - 12)}
    var result = TilePart{index: index, number: part, total: total}
    var packetHeaders: Array!{#type [..] const u8}
    for
    {
        let marker = try tile.marker()
        if marker == 0xFF93
        {
            result.data = tile.bytes[tile.offset to]
            result.hasPacketHeaders = not packetHeaders.isEmpty()
            result.packetHeaders    = try joinPacketHeaders(ref packetHeaders)
            return result
        }

        let segment = try tile.segment()
        if try result.parameters.read(marker, segment, stream.geometry.count)
        {
            continue
        }

        switch marker
        {
        case 0xFF5F:
            if result.progression.count
            {
                fail InvalidFormatError{"JPEG 2000 tile-part progression marker is duplicated"}
            }

            try checkProgressionRecords(segment)
            result.progression = segment

        case 0xFF61:
            try addPacketHeaders(ref packetHeaders, segment)

        case 0xFF58, 0xFF64:
            discard segment

        default:
            fail UnsupportedFormatError{"JPEG 2000 tile header contains an unsupported marker"}
        }
    }
}

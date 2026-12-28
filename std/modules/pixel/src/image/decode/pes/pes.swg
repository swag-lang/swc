//! Format: Brother PES and PEC embroidery preview.
//! Supported: PEC stitch programs, the built-in Brother thread chart, and PES 5–10 custom thread charts.
//! Role: Rasterizes contiguous stitches at one pixel per 0.1 mm, with transparent unstitched areas.
//
#global #[Swag.StrictSafety]
#global namespace Pes

using Swag, Core, Core.Errors

internal struct Decoder {}

private const PecHeaderSize    = 512_u64
private const StitchHeaderSize = 16_u64
private const ColorCountOffset = 48_u64
private const Border           = 1

private struct Pattern
{
    stitches:   [..] const u8
    colors:     [255] u32
    colorCount: u32
}

private struct Bounds
{
    minX = Swag.S64.Max
    minY = Swag.S64.Max
    maxX = Swag.S64.Min
    maxY = Swag.S64.Min
}

private struct Raster
{
    #[Swag.View]
    pixels: [..] u8
    width:  s32
    height: s32
    minX:   s64
    minY:   s64
}

private enum Command
{
    Stitch
    Move
    ColorChange
    End
}

private struct StitchReader
{
    bytes:  [..] const u8
    offset: u64
}

#[Swag.Inline]
private func little24(bytes: [..] const u8)->u32 => cast(u32, bytes[0]) | (cast(u32, bytes[1]) << 8) | (cast(u32, bytes[2]) << 16)

private func skipString(source: *ByteSource) fail
{
    let size = try source.readNative!{u8}()
    try source.skip(size)
}

private func readCustomThreads(header: [..] const u8, version: string, colors: [..] u32)->u32 fail
{
    var source = ByteSource.openMemory(header)
    var offsets: struct {afterMetadata: u64, afterImage: u64, hasHoop: bool}
    switch version
    {
    case "0050", "0055", "0056": offsets = {24, 24, false}
    case "0060", "0070":         offsets = {36, 24, false}
    case "0080":                 offsets = {38, 26, false}
    case "0090":                 offsets = {30, 34, true}
    case "0100":                 offsets = {38, 34, true}
    default:                     return 0
    }

    try source.skip(4)
    for _ in 5
    {
        try skipString(ref source)
    }

    if offsets.hasHoop
    {
        try source.skip(14)
        try skipString(ref source)
    }

    try source.skip(offsets.afterMetadata)
    try skipString(ref source)
    try source.skip(offsets.afterImage)

    // These optional design objects precede the custom threads. Their colors can still
    // be represented by the mandatory Brother chart in the PEC block.
    for _ in 3
    {
        if (try source.readLittleEndian!{u16}()) != 0
        {
            return 0
        }
    }

    let count  = cast(u32, (try source.readLittleEndian!{u16}()))
    let needed = Math.min(cast(u64, count), colors.count)
    for i in needed
    {
        try skipString(ref source)
        let red   = cast(u32, (try source.readNative!{u8}()))
        let green = cast(u32, (try source.readNative!{u8}()))
        let blue  = cast(u32, (try source.readNative!{u8}()))
        colors[i] = Math.littleEndianToNative(0xFF00_0000 | (blue << 16) | (green << 8) | red)
        try source.skip(5)
        for _ in 3
        {
            try skipString(ref source)
        }
    }

    return count
}

private func readPattern(bytes: [..] const u8)->Pattern fail
{
    if bytes.count < 8
    {
        fail InvalidFormatError{"PES or PEC signature is truncated"}
    }

    let signature       = cast(string, bytes[until 8])
    var offset          = 8_u64
    var version: string = ""
    if signature != "#PEC0001"
    {
        if bytes.count < 12 or cast(string, bytes[until 4]) != "#PES"
        {
            fail InvalidFormatError{"PES or PEC signature is invalid"}
        }

        for byte in bytes[4 until 8]
        {
            if not Latin1.isDigit(byte)
            {
                fail InvalidFormatError{"PES version is invalid"}
            }
        }

        version = cast(string, bytes[4 until 8])
        offset  = little24(bytes[8 to ]) | (cast(u32, bytes[11]) << 24)
        if offset < 12 or offset > bytes.count
        {
            fail InvalidFormatError{"PES offset to the PEC block is invalid"}
        }
    }

    if bytes.count - offset < PecHeaderSize + StitchHeaderSize or
       cast(string, bytes[offset until offset + 3]) != "LA:"
    {
        fail InvalidFormatError{"PEC header is invalid or truncated"}
    }

    let block     = offset + PecHeaderSize
    let blockSize = little24(bytes[block + 2 to])
    if blockSize <= StitchHeaderSize or blockSize > bytes.count - block
    {
        fail InvalidFormatError{"PEC stitch block length is invalid"}
    }

    let colorsOffset = offset + ColorCountOffset
    let colorField   = bytes[colorsOffset]
    var pattern      = Pattern{
        stitches: bytes[block + StitchHeaderSize until block + blockSize],
        colorCount: colorField == 255 ? 0_u32 : cast(u32, colorField) + 1}
    if not pattern.colorCount
    {
        return pattern
    }

    var custom: [255] u32
    var count:  u32
    if version.count
    {
        count = try readCustomThreads(bytes[12 until offset], version, custom[until pattern.colorCount])
    }

    var colorMap: [BrotherColors.count] u32
    var next:     u32
    for i in pattern.colorCount
    {
        let code = cast(u32, bytes[colorsOffset + 1 + i]) % cast(u32, BrotherColors.count)
        if count >= pattern.colorCount
        {
            pattern.colors[i] = custom[i]
        }
        else if count
        {
            // Some writers store one RGB value per unique PEC index instead of per stitch block.
            if not colorMap[code]
            {
                colorMap[code] = next < count ? custom[next] : Math.littleEndianToNative(BrotherColors[code])
                next += 1
            }

            pattern.colors[i] = colorMap[code]
        }
        else
        {
            pattern.colors[i] = Math.littleEndianToNative(BrotherColors[code])
        }
    }

    return pattern
}

impl StitchReader
{
    #[Swag.Inline]
    mtd readByte()->u32 fail
    {
        if .offset == .bytes.count
        {
            fail InvalidFormatError{"PEC stitch stream ends before its command is complete"}
        }

        let byte = cast(u32, .bytes[.offset])
        .offset += 1
        return byte
    }

    #[Swag.Inline]
    mtd readAxis(first: u32, kind: *Command)->s32 fail
    {
        if first < 0x80
        {
            return cast(s32, first ^ 0x40) - 0x40
        }

        if first & 0x30
        {
            // Both the jump and trim flags describe needle travel without a stitch.
            deref kind = .Move
        }

        let second = try .readByte()
        let value  = ((first & 0x0F) << 8) | second
        return cast(s32, value ^ 0x800) - 0x800
    }

    #[Swag.Inline]
    mtd read()->struct {dx: s32, dy: s32, kind: Command} fail
    {
        let first = try .readByte()
        if first == 0xFF
        {
            return {0, 0, .End}
        }

        if first == 0xFE and .offset < .bytes.count and .bytes[.offset] == 0xB0
        {
            .offset += 1
            discard try .readByte()     // Machine-specific alternating color-change marker.
            return {0, 0, .ColorChange}
        }

        var kind = Command.Stitch
        let dx   = try .readAxis(first, ref kind)
        let dy   = try .readAxis(try .readByte(), ref kind)
        return {dx, dy, kind}
    }
}

impl Bounds
{
    #[Swag.Inline]
    mtd add(x, y: s64)
    {
        .minX = Math.min(.minX, x)
        .minY = Math.min(.minY, y)
        .maxX = Math.max(.maxX, x)
        .maxY = Math.max(.maxY, y)
    }
}

// Draw an inclusive three-pixel thread on the major axis. The one-pixel image border
// keeps the minor-axis neighbors in bounds, including points on the design boundary.
private func drawStitch(raster: *const Raster, x, y: s64, dx, dy: s32, color: u32)
{
    let stride    = raster.width
    let column    = cast(s32, x - raster.minX) + Border
    let row       = raster.height - 1 - (cast(s32, y - raster.minY) + Border)
    let pixels    = raster.pixels
    var pixel     = cast(s64, row) * stride + column
    let stepX     = dx < 0 ? -1 : 1
    let stepY     = dy < 0 ? stride : -stride
    let adx       = Math.abs(dx)
    let ady       = Math.abs(dy)
    let xMajor    = adx > ady
    let length    = xMajor ? adx : ady
    let minor     = xMajor ? ady : adx
    let majorStep = xMajor ? stepX : stepY
    let minorStep = xMajor ? stepY : stepX
    let span      = xMajor ? stride : 1
    var error     = 2 * minor - length

    for _ in length
    {
        Slice.storeAt(pixels, cast(u64, pixel - span) * 4, color)
        Slice.storeAt(pixels, cast(u64, pixel) * 4, color)
        Slice.storeAt(pixels, cast(u64, pixel + span) * 4, color)
        if error >= 0
        {
            pixel += minorStep
            error -= 2 * length
        }

        pixel += majorStep
        error += 2 * minor
    }

    Slice.storeAt(pixels, cast(u64, pixel - span) * 4, color)
    Slice.storeAt(pixels, cast(u64, pixel) * 4, color)
    Slice.storeAt(pixels, cast(u64, pixel + span) * 4, color)
}

private func walkStitches!{Draw: bool}(pattern: *const Pattern, bounds: *Bounds, raster: maybe *const Raster = null) fail
{
    var reader = StitchReader{pattern.stitches, 0}
    var x, y:        s64
    var thread:      u32
    var autoConnect: bool
    var work:        u64
    for
    {
        let stitch = try reader.read()
        switch stitch.kind
        {
        case .End:
            return

        case .ColorChange:
            thread += 1
            if thread >= pattern.colorCount
            {
                fail InvalidFormatError{"PEC stitch stream changes to an undeclared thread"}
            }

            autoConnect = false

        case .Move:
            x += stitch.dx
            y += stitch.dy
            #static if not Draw
            {
                bounds.add(x, y)
            }

            autoConnect = false

        case .Stitch:
            if not pattern.colorCount
            {
                fail InvalidFormatError{"PEC stitches require a thread color"}
            }

            if autoConnect
            {
                #static if Draw
                {
                    drawStitch(unwrap raster, x, y, stitch.dx, stitch.dy, pattern.colors[thread])
                }
                else
                {
                    work += 1 + cast(u64, Math.max(Math.abs(stitch.dx), Math.abs(stitch.dy)))
                    if work > 64_u64 * 1024 * 1024
                    {
                        fail UnsupportedFormatError{"PEC rasterization exceeds the stitch work limit"}
                    }
                }
            }

            x += stitch.dx
            y += stitch.dy
            #static if not Draw
            {
                bounds.add(x, y)
            }

            autoConnect = true
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"Brother Embroidery", ".pes;.pec"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let pattern = try readPattern(buffer)
        var bounds: Bounds
        try walkStitches!{false}(ref pattern, ref bounds)
        if bounds.minX > bounds.maxX
        {
            bounds.add(0, 0)
        }

        let width  = bounds.maxX - bounds.minX + 1 + 2 * Border
        let height = bounds.maxY - bounds.minY + 1 + 2 * Border
        if width > Swag.S32.Max / 4 or height > Swag.S32.Max
        {
            fail UnsupportedFormatError{"PEC stitch bounds exceed the supported image dimensions"}
        }

        let imageWidth  = cast(s32, width)
        let imageHeight = cast(s32, height)
        try options.checkImage(imageWidth, imageHeight, .RGBA8)
        if not options.decodePixels
        {
            return Image.describe(imageWidth, imageHeight, .RGBA8)
        }

        var image  = Image.create(imageWidth, imageHeight, .RGBA8)
        let pixels = image.pixels.toSlice()
        Slice.clear(pixels)
        let raster = Raster{pixels, imageWidth, imageHeight, bounds.minX, bounds.minY}
        try walkStitches!{true}(ref pattern, ref bounds, ref raster)
        return #move image
    }
}

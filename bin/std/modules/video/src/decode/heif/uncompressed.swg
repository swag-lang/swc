//! Format: Uncompressed HEIF image item (ISO/IEC 23001-17).
//! Supported: 8-bit RGB, RGBA and ABGR packed and planar layouts, including tiled items.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private const RedComponent = 4_u16

private enum UncompressedInterleave
{
    Pixels
    Components
    Rows
    Tiles
}

struct UncompressedLayout
{
    channels:   u8
    order:      [4] u8
    rowAlign:   u32
    tileAlign:  u32
    columns:    u32 = 1
    rows:       u32 = 1
    interleave: UncompressedInterleave
}

func readUncompressedLayout(configuration, definitions: const [..] u8)->UncompressedLayout fail
{
    if not configuration.count
    {
        fail InvalidFormatError{"HEIF uncompressed image has no configuration"}
    }

    var source = ByteStream.openRead(configuration)
    let version = try source.readBigEndian!{u32}()
    let profile = try source.readBigEndian!{u32}()
    if version == 0x01000000
    {
        if source.remainingBytes().count
        {
            fail InvalidFormatError{"HEIF compact uncompressed configuration has extra fields"}
        }

        switch profile
        {
        case boxType("rgb3"): return {channels: 3, order: [0_u8, 1, 2, 0]}
        case boxType("rgba"): return {channels: 4, order: [0_u8, 1, 2, 3]}
        case boxType("abgr"): return {channels: 4, order: [3_u8, 2, 1, 0]}
        }

        fail UnsupportedFormatError{"HEIF uses an unsupported compact uncompressed profile"}
    }

    if version != 0
    {
        fail UnsupportedFormatError{"HEIF uses an unsupported uncompressed configuration version"}
    }

    var channels = ByteStream.openRead(definitions)
    let count = try channels.readBigEndian!{u32}()
    if count < 3 or count > 4 or channels.remainingBytes().count != cast(u64, count) * 2
    {
        fail UnsupportedFormatError{"HEIF packed uncompressed image requires RGB or RGBA components"}
    }

    var componentTypes: [4] u16
    for index in count
    {
        componentTypes[index] = try channels.readBigEndian!{u16}()
    }

    let stored = try source.readBigEndian!{u32}()
    if stored != count
    {
        fail UnsupportedFormatError{"HEIF packed uncompressed image requires each component once"}
    }

    var result: UncompressedLayout
    result.channels = cast(u8, count)
    var seen = 0_u32
    for index in count
    {
        let field = try source.readBigEndian!{u16}()
        let depth = try source.readNative!{u8}()
        let format = try source.readNative!{u8}()
        let alignment = try source.readNative!{u8}()
        if field >= count
        {
            fail InvalidFormatError{"HEIF uncompressed component index is out of range"}
        }

        let kind = componentTypes[field]
        if kind < RedComponent or kind >= RedComponent + count or depth != 7 or format or alignment > 1
        {
            fail UnsupportedFormatError{"HEIF packed uncompressed image requires unsigned 8-bit RGB or RGBA"}
        }

        let channel = cast(u32, kind - RedComponent)
        let bit = 1_u32 << channel
        if seen & bit
        {
            fail InvalidFormatError{"HEIF uncompressed component is repeated"}
        }

        seen |= bit
        result.order[channel] = cast(u8, index)
    }

    let sampling = try source.readNative!{u8}()
    let interleave = try source.readNative!{u8}()
    let block = try source.readNative!{u8}()
    let flags = try source.readNative!{u8}()
    let pixel = try source.readBigEndian!{u32}()
    result.rowAlign = try source.readBigEndian!{u32}()
    result.tileAlign = try source.readBigEndian!{u32}()
    let extraColumns = try source.readBigEndian!{u32}()
    let extraRows = try source.readBigEndian!{u32}()
    if sampling or block or (flags & 0x77) != 0 or (pixel and (interleave != 1 or pixel != count))
    {
        fail UnsupportedFormatError{"HEIF uncompressed image uses unsupported RGB packing"}
    }

    switch interleave
    {
    case 0: result.interleave = .Components
    case 1: result.interleave = .Pixels
    case 3: result.interleave = .Rows
    case 4: result.interleave = .Tiles
    default:
        fail UnsupportedFormatError{"HEIF uncompressed image uses an unsupported interleave mode"}
    }

    if extraColumns == U32.Max or extraRows == U32.Max
    {
        fail UnsupportedFormatError{"HEIF uncompressed tile count is out of range"}
    }
    result.columns = extraColumns + 1
    result.rows    = extraRows + 1

    if source.remainingBytes().count
    {
        fail InvalidFormatError{"HEIF uncompressed configuration has extra fields"}
    }

    return result
}

private func alignedUncompressedSize(size: u64, alignment: u32)->u64
{
    if not alignment
    {
        return size
    }

    let divisor = cast(u64, alignment)
    let extra = size % divisor
    return extra ? size + divisor - extra : size
}

impl Container
{
    mtd const decodeUncompressed(item: const *Item, layout: const *UncompressedLayout, width, height: s32)->Image fail
    {
        let columns = cast(u64, layout.columns)
        let rows    = cast(u64, layout.rows)
        if cast(u64, width) % columns or cast(u64, height) % rows
        {
            fail InvalidFormatError{"HEIF uncompressed tiles do not divide the image dimensions"}
        }

        var storage: Array!{u8}
        let input = try .itemBytes(item, &storage)
        let tileWidth  = cast(u64, width) / columns
        let tileHeight = cast(u64, height) / rows
        let tileCount  = columns * rows
        let channels   = cast(u64, layout.channels)
        let planar     = layout.interleave != .Pixels
        let byComponent = layout.interleave == .Tiles
        let byRow      = layout.interleave == .Rows
        let rowBytes   = tileWidth * (planar ? 1 : channels)
        let stride     = alignedUncompressedSize(rowBytes, layout.rowAlign)
        let unitChannels = planar and not byComponent ? channels : 1_u64
        if stride > input.count / tileHeight / unitChannels
        {
            fail InvalidFormatError{"HEIF uncompressed tile exceeds its payload"}
        }

        let planeBytes = stride * tileHeight
        let tileBytes  = alignedUncompressedSize(planeBytes * unitChannels, layout.tileAlign)
        let units      = tileCount * (byComponent ? channels : 1)
        if input.count / units != tileBytes or input.count % units
        {
            fail InvalidFormatError{"HEIF uncompressed payload does not match its image geometry"}
        }

        // Component layout groups planes inside each tile. Row layout groups component
        // rows inside each tile row. Tile layout groups all tiles of each component.
        let lineStride      = byRow ? stride * channels : stride
        let componentStride = byRow ? stride : byComponent ? tileBytes * tileCount : planeBytes
        var image = Image.create(width, height, layout.channels == 4 ? PixelFormat.RGBA8 : PixelFormat.RGB8)
        let source = input.buffer
        let target = image.pixels.storage()
        let targetStride = cast(u64, image.rowStride)
        let direct = layout.order[0] == 0 and layout.order[1] == 1 and layout.order[2] == 2
        let reverse = layout.channels == 4 and layout.order[0] == 3 and layout.order[1] == 2 and layout.order[2] == 1
        for tileY in rows
        {
            for tileX in columns
            {
                try checkDecodeCancellation()
                let sourceTile = source + (tileY * columns + tileX) * tileBytes
                let targetX = tileX * tileWidth * channels
                for y in tileHeight
                {
                    let sourceRow = sourceTile + y * lineStride
                    let targetY = cast(u64, height - 1) - (tileY * tileHeight + y)
                    let output = target + targetY * targetStride + targetX
                    if planar
                    {
                        let red   = sourceRow + layout.order[0] * componentStride
                        let green = sourceRow + layout.order[1] * componentStride
                        let blue  = sourceRow + layout.order[2] * componentStride
                        if channels == 3
                        {
                            packIdentityRow!{u8, false}(output, red, green, blue, cast(s32, tileWidth), 0)
                        }
                        else
                        {
                            let alpha = sourceRow + layout.order[3] * componentStride
                            packUncompressedRgba(output, red, green, blue, alpha, tileWidth)
                        }
                    }
                    else if direct
                    {
                        Memory.copy(output, sourceRow, rowBytes)
                    }
                    else
                    {
                        copyPackedUncompressedRow(output, sourceRow, rowBytes, layout, reverse)
                    }
                }
            }
        }

        return #move image
    }
}

private func copyPackedUncompressedRow(output: [*] u8, input: const [*] u8, count: u64,
                                       layout: const *UncompressedLayout, reverse: bool)
{
    const Swap = cast(Math.Simd.U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
    var index = 0_u64
    if reverse
    {
        while index + 16 <= count
        {
            Math.Simd.store(output + index, Math.Simd.shuffle(Math.Simd.load(input + index), Swap))
            index += 16
        }
    }

    while index < count
    {
        for channel in layout.channels
        {
            output[index + channel] = input[index + layout.order[channel]]
        }
        index += layout.channels
    }
}

private func packUncompressedRgba(output: [*] u8, red, green, blue, alpha: const [*] u8, width: u64)
{
    using Math.Simd

    var index = 0_u64
    while index + 16 <= width
    {
        let r = load(red + index)
        let g = load(green + index)
        let b = load(blue + index)
        let a = load(alpha + index)
        let rg0 = cast #bit(U16x8, interleaveLow(r, g))
        let rg1 = cast #bit(U16x8, interleaveHigh(r, g))
        let ba0 = cast #bit(U16x8, interleaveLow(b, a))
        let ba1 = cast #bit(U16x8, interleaveHigh(b, a))
        let target = output + 4 * index
        store(target,      cast #bit(U8x16, interleaveLow(rg0, ba0)))
        store(target + 16, cast #bit(U8x16, interleaveHigh(rg0, ba0)))
        store(target + 32, cast #bit(U8x16, interleaveLow(rg1, ba1)))
        store(target + 48, cast #bit(U8x16, interleaveHigh(rg1, ba1)))
        index += 16
    }

    while index < width
    {
        let target = output + 4 * index
        target[0] = red[index]
        target[1] = green[index]
        target[2] = blue[index]
        target[3] = alpha[index]
        index += 1
    }
}

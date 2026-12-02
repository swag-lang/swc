//! Format: Uncompressed HEIF image item (ISO/IEC 23001-17).
//! Supported: 8-bit packed RGB, RGBA and ABGR profiles, including explicit component layouts.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private const RedComponent = 4_u16

struct UncompressedLayout
{
    channels:  u8
    order:     [4] u8
    rowAlign:  u32
    tileAlign: u32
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
    if sampling or interleave != 1 or block or (flags & 0x77) != 0 or (pixel and pixel != count) or extraColumns or extraRows
    {
        fail UnsupportedFormatError{"HEIF uncompressed image requires a single pixel-interleaved RGB tile"}
    }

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
        var storage: Array!{u8}
        let input = try .itemBytes(item, &storage)
        let rowBytes = cast(u64, width) * layout.channels
        let stride = alignedUncompressedSize(rowBytes, layout.rowAlign)
        if input.count != alignedUncompressedSize(stride * cast(u64, height), layout.tileAlign)
        {
            fail InvalidFormatError{"HEIF uncompressed payload does not match its image geometry"}
        }

        var image = Image.create(width, height, layout.channels == 4 ? PixelFormat.RGBA8 : PixelFormat.RGB8)
        let source = input.buffer
        let target = image.pixels.storage()
        let direct = layout.order[0] == 0 and layout.order[1] == 1 and layout.order[2] == 2
        let reverse = layout.channels == 4 and layout.order[0] == 3 and layout.order[1] == 2 and layout.order[2] == 1
        const Swap = cast(Math.Simd.U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
        for row in cast(u64, height)
        {
            let inputRow = source + row * stride
            let outputRow = target + (cast(u64, height - 1) - row) * rowBytes
            if direct
            {
                Memory.copy(outputRow, inputRow, rowBytes)
                continue
            }

            var index = 0_u64
            if reverse
            {
                while index + 16 <= rowBytes
                {
                    Math.Simd.store(outputRow + index, Math.Simd.shuffle(Math.Simd.load(inputRow + index), Swap))
                    index += 16
                }
            }

            while index < rowBytes
            {
                for channel in layout.channels
                {
                    outputRow[index + channel] = inputRow[index + layout.order[channel]]
                }
                index += layout.channels
            }
        }

        return #move image
    }
}

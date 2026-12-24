//! Format: Uncompressed HEIF image item (ISO/IEC 23001-17).
//! Supported: 8- and 16-bit RGB and RGBA packed and planar layouts, including tiled items.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private const MonochromeComponent = 0_u16
private const LumaComponent       = 1_u16
private const ChromaRComponent    = 3_u16
private const RedComponent        = 4_u16
private const AlphaComponent      = 7_u16

private enum UncompressedInterleave
{
    Pixels
    Components
    Mixed
    Packed422
    Rows
    Tiles
}

enum UncompressedYuv10
{
    None
    Y210
    V210
    V410
}

struct UncompressedLayout
{
    channels:     u8
    order:        [4] u8
    rowAlign:     u32
    tileAlign:    u32
    columns:      u32 = 1
    rows:         u32 = 1
    interleave:   UncompressedInterleave
    sampleBytes:  u8  = 1
    littleEndian: bool
    yuv:          bool
    sampling:     u8
    compactYuv10: UncompressedYuv10
    compression:  UncompressedCompression
}

impl UncompressedLayout
{
    mtd const pixelFormat()->PixelFormat
    {
        if .channels == 1
        {
            return .sampleBytes == 2 ? .Gray16 : .Gray8
        }

        if .sampleBytes == 2
        {
            return .channels == 4 or .channels == 2 ? .RGBA16 : .RGB16
        }

        return .channels == 4 or .channels == 2 ? .RGBA8 : .RGB8
    }
}

func readUncompressedLayout(configuration, definitions: [..] const u8)->UncompressedLayout fail
    where result from nothing
{
    if not configuration.count
    {
        fail InvalidFormatError{"HEIF uncompressed image has no configuration"}
    }

    var source  = ByteStream.openRead(configuration)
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
        case boxType("v308"): return {channels: 3, order: [1_u8, 2, 0, 0], yuv: true}
        case boxType("v408"): return {channels: 4, order: [1_u8, 0, 2, 3], yuv: true}
        case boxType("y210"): return {channels: 3, order: [0_u8, 1, 2, 0], yuv: true, sampleBytes: 2, sampling: 1, compactYuv10: .Y210}
        case boxType("v210"): return {channels: 3, order: [0_u8, 1, 2, 0], yuv: true, sampleBytes: 2, sampling: 1, compactYuv10: .V210}
        case boxType("v410"): return {channels: 3, order: [0_u8, 1, 2, 0], yuv: true, sampleBytes: 2, compactYuv10: .V410}
        case boxType("i420"): return {channels: 3, order: [0_u8, 1, 2, 0], yuv: true, sampling: 2, interleave: .Components}
        case boxType("yv20"): return {channels: 3, order: [0_u8, 2, 1, 0], yuv: true, sampling: 2, interleave: .Components}
        case boxType("yu22"): return {channels: 3, order: [0_u8, 1, 2, 0], yuv: true, sampling: 1, interleave: .Components}
        case boxType("yv22"): return {channels: 3, order: [0_u8, 2, 1, 0], yuv: true, sampling: 1, interleave: .Components}
        case boxType("nv12"): return {channels: 3, order: [0_u8, 1, 2, 0], yuv: true, sampling: 2, interleave: .Mixed}
        case boxType("nv21"): return {channels: 3, order: [0_u8, 2, 1, 0], yuv: true, sampling: 2, interleave: .Mixed}
        case boxType("2vuy"): return {channels: 3, order: [1_u8, 0, 2, 3], yuv: true, sampling: 1, interleave: .Packed422}
        case boxType("yuv2"): return {channels: 3, order: [0_u8, 1, 3, 2], yuv: true, sampling: 1, interleave: .Packed422}
        case boxType("yvyu"): return {channels: 3, order: [0_u8, 3, 1, 2], yuv: true, sampling: 1, interleave: .Packed422}
        case boxType("vyuy"): return {channels: 3, order: [1_u8, 2, 0, 3], yuv: true, sampling: 1, interleave: .Packed422}
        }

        fail UnsupportedFormatError{"HEIF uses an unsupported compact uncompressed profile"}
    }

    if version != 0
    {
        fail UnsupportedFormatError{"HEIF uses an unsupported uncompressed configuration version"}
    }

    var channels = ByteStream.openRead(definitions)
    let count    = try channels.readBigEndian!{u32}()
    if (count < 1 or count > 4) or channels.remainingBytes().count != cast(u64, count) * 2
    {
        fail UnsupportedFormatError{"HEIF uncompressed image requires monochrome, RGB, or YCbCr with optional alpha"}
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
    let monochrome = count <= 2
    var yuv        = false
    if not monochrome
    {
        for index in count
        {
            let component = componentTypes[index]
            yuv = yuv or (component >= LumaComponent and component <= ChromaRComponent)
        }
    }

    let first = yuv ? LumaComponent : RedComponent
    result.yuv      = yuv
    result.channels = cast(u8, count)
    var seen = 0_u32
    for index in count
    {
        let field     = try source.readBigEndian!{u16}()
        let depth     = try source.readNative!{u8}()
        let format    = try source.readNative!{u8}()
        let alignment = try source.readNative!{u8}()
        if field >= count
        {
            fail InvalidFormatError{"HEIF uncompressed component index is out of range"}
        }

        let kind      = componentTypes[field]
        let bytes     = (depth + 1_u32) / 8
        let validKind = monochrome ? (kind == MonochromeComponent or
                                      kind == LumaComponent or
                                      (count == 2 and kind == AlphaComponent)) :
                        yuv ? ((kind >= LumaComponent and kind <= ChromaRComponent) or (count == 4 and kind == AlphaComponent)) :
                        (kind >= first and kind < first + count)
        if not validKind or
           (depth != 7 and depth != 15) or
           format or
           (alignment and alignment != bytes) or
           (index and result.sampleBytes != bytes)
        {
            fail UnsupportedFormatError{"HEIF uncompressed image requires matching 8- or 16-bit unsigned components"}
        }

        result.sampleBytes = cast(u8, bytes)

        let channel = kind == AlphaComponent ? (monochrome ? 1_u32 : 3_u32) : monochrome ? 0_u32 : cast(u32, kind - first)
        let bit     = 1_u32 << channel
        if seen & bit
        {
            fail InvalidFormatError{"HEIF uncompressed component is repeated"}
        }

        seen |= bit
        result.order[channel] = cast(u8, index)
    }

    let sampling   = try source.readNative!{u8}()
    let interleave = try source.readNative!{u8}()
    let block      = try source.readNative!{u8}()
    let flags      = try source.readNative!{u8}()
    let pixel      = try source.readBigEndian!{u32}()
    result.rowAlign  = try source.readBigEndian!{u32}()
    result.tileAlign = try source.readBigEndian!{u32}()
    let extraColumns = try source.readBigEndian!{u32}()
    let extraRows    = try source.readBigEndian!{u32}()
    result.littleEndian = (flags & 0x80) != 0
    result.sampling     = sampling
    let subsampled = sampling != 0
    if (subsampled and (not yuv or count != 3 or sampling > 2 or (interleave != 0 and interleave != 2))) or
       (interleave == 2 and (not subsampled or result.rowAlign)) or
       block or
       (flags & 0x77) != 0 or
       (pixel and (interleave != 1 or pixel != count * result.sampleBytes))
    {
        fail UnsupportedFormatError{"HEIF uncompressed image uses unsupported sample packing"}
    }

    switch interleave
    {
    case 0:  result.interleave = .Components
    case 1:  result.interleave = .Pixels
    case 2:  result.interleave = .Mixed
    case 3:  result.interleave = .Rows
    case 4:  result.interleave = .Tiles
    default: fail UnsupportedFormatError{"HEIF uncompressed image uses an unsupported interleave mode"}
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

internal func alignedUncompressedSize(size: u64, alignment: u32)->u64
{
    if not alignment
    {
        return size
    }

    let divisor = cast(u64, alignment)
    let extra   = size % divisor
    return extra ? size + divisor - extra : size
}

impl Container
{
    mtd const decodeUncompressed(item: *const Item, image: *const Layout, maxDecodedBytes: u64)->Image fail
    {
        if image.uncompressed.sampleBytes == 2
        {
            return try .decodeUncompressedData!{2}(item, image, maxDecodedBytes)
        }

        return try .decodeUncompressedData!{1}(item, image, maxDecodedBytes)
    }

    private mtd const decodeUncompressedData!{SampleBytes: u64}(item: *const Item, raster: *const Layout, maxDecodedBytes: u64)->Image fail
    {
        let layout  = ref raster.uncompressed
        let width   = raster.width
        let height  = raster.height
        let columns = cast(u64, layout.columns)
        let rows    = cast(u64, layout.rows)
        if cast(u64, width) % columns or cast(u64, height) % rows
        {
            fail InvalidFormatError{"HEIF uncompressed tiles do not divide the image dimensions"}
        }

        var storage: Array!{u8}
        var input:   [..] const u8 = ""
        var origin:  u64
        let index = ref layout.compression.index
        if index.kind == .Legacy and index.count
        {
            let data = try .legacyCompressedData(item, index)
            input  = data.bytes
            origin = data.origin
        }
        else
        {
            input = try .itemBytes(item, ref storage)
        }

        let budget = layout.compression.method ? (maxDecodedBytes ? Math.min(maxDecodedBytes, cast(u64, S64.Max)) : cast(u64, S64.Max)) : input.count
        if layout.compactYuv10 != .None
        {
            return try decodeUncompressedCompactYuv10(input, origin, raster, budget)
        }

        if layout.sampling
        {
            return try decodeUncompressedYuvSubsampled!{SampleBytes}(input, origin, raster, budget)
        }

        let tileWidth    = cast(u64, width) / columns
        let tileHeight   = cast(u64, height) / rows
        let tileCount    = columns * rows
        let channels     = cast(u64, layout.channels)
        let planar       = channels > 1 and layout.interleave != .Pixels
        let byComponent  = planar and layout.interleave == .Tiles
        let byRow        = planar and layout.interleave == .Rows
        let rowBytes     = tileWidth * SampleBytes * (planar ? 1 : channels)
        let stride       = alignedUncompressedSize(rowBytes, layout.rowAlign)
        let unitChannels = planar and not byComponent ? channels : 1_u64
        if stride > budget / tileHeight / unitChannels
        {
            fail InvalidFormatError{"HEIF uncompressed tile exceeds its payload"}
        }

        let planeBytes = stride * tileHeight
        let tileBytes  = alignedUncompressedSize(planeBytes * unitChannels, layout.tileAlign)
        let units      = tileCount * (byComponent ? channels : 1)
        if tileBytes > budget / units
        {
            fail InvalidFormatError{"HEIF uncompressed payload exceeds its image or storage limits"}
        }

        let size = tileBytes * units
        var expanded: Array!{u8}
        if layout.compression.method
        {
            var compressedUnits = 1_u64
            switch layout.compression.unit
            {
            case 2:
                if byComponent
                {
                    fail UnsupportedFormatError{"HEIF compressed tile units require contiguous image tiles"}
                }

                compressedUnits = tileCount

            case 3:
                if tileCount != 1
                {
                    fail UnsupportedFormatError{"HEIF compressed row units require one image tile"}
                }

                compressedUnits = cast(u64, height)
            }

            if size % compressedUnits
            {
                fail InvalidFormatError{"HEIF compressed units do not divide the expanded image"}
            }

            try expandUncompressedPayload(ref expanded, input, origin, ref layout.compression, compressedUnits, size / compressedUnits)
            input = expanded.toSlice()
        }

        if input.count != size
        {
            fail InvalidFormatError{"HEIF uncompressed payload does not match its image geometry"}
        }

        // Component layout groups planes inside each tile. Row layout groups component
        // rows inside each tile row. Tile layout groups all tiles of each component.
        let lineStride      = byRow ? stride * channels : stride
        let componentStride = byRow ? stride : byComponent ? tileBytes * tileCount : planeBytes
        if channels == 2
        {
            let tiling = UncompressedYuvTiles{tileWidth, tileHeight, tileBytes, lineStride, componentStride, planar}
            return try decodeUncompressedGrayAlpha!{SampleBytes}(input, raster, ref tiling)
        }

        if layout.yuv
        {
            let tiling = UncompressedYuvTiles{tileWidth, tileHeight, tileBytes, lineStride, componentStride, planar}
            #static if SampleBytes == 2
            {
                return try decodeUncompressedYuv444Words(input, raster, ref tiling)
            }
            else
            {
                return try decodeUncompressedYuv444(input, raster, ref tiling)
            }
        }

        var image        = Image.create(width, height, layout.pixelFormat())
        let source       = input.buffer
        let target       = image.pixels.storage()
        let targetStride = cast(u64, image.rowStride)
        let direct       = channels == 1 or (layout.order[0] == 0 and layout.order[1] == 1 and layout.order[2] == 2)
        let reverse      = layout.channels == 4 and
                           layout.order[0] == 3 and
                           layout.order[1] == 2 and
                           layout.order[2] == 1
        let swap = SampleBytes == 2 and layout.littleEndian == Core.BIG_ENDIAN
        var wordOrder: PackedWordOrder
        #static if SampleBytes == 2
        {
            if not planar and not direct
            {
                wordOrder = preparePackedWordOrder(layout, swap)
            }
        }

        for tileY in rows
        {
            for tileX in columns
            {
                try checkDecodeCancellation()
                let sourceTile = source + (tileY * columns + tileX) * tileBytes
                let targetX    = tileX * tileWidth * channels * SampleBytes
                for y in tileHeight
                {
                    let sourceRow = sourceTile + y * lineStride
                    let targetY   = cast(u64, height - 1) - (tileY * tileHeight + y)
                    let output    = target + targetY * targetStride + targetX
                    if planar
                    {
                        #static if SampleBytes == 2
                        {
                            packPlanarUncompressedWords(output, sourceRow, componentStride, tileWidth, layout, swap)
                        }
                        else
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
                    }
                    else if direct and not swap
                    {
                        Memory.copy(output, sourceRow, rowBytes)
                    }
                    else
                    {
                        #static if SampleBytes == 2
                        {
                            copyPackedUncompressedWords(output, sourceRow, rowBytes, layout, ref wordOrder, direct, swap)
                        }
                        else
                        {
                            copyPackedUncompressedRow(output, sourceRow, rowBytes, layout, reverse)
                        }
                    }
                }
            }
        }

        return #move image
    }
}

private func copyPackedUncompressedRow(output: [*] u8, input: [*] const u8, count: u64, layout: *const UncompressedLayout, reverse: bool)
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

private func packUncompressedRgba(output: [*] u8, red, green, blue, alpha: [*] const u8, width: u64)
{
    using Math.Simd

    var index = 0_u64
    while index + 16 <= width
    {
        let r      = load(red + index)
        let g      = load(green + index)
        let b      = load(blue + index)
        let a      = load(alpha + index)
        let rg0    = cast #bit(U16x8, interleaveLow(r, g))
        let rg1    = cast #bit(U16x8, interleaveHigh(r, g))
        let ba0    = cast #bit(U16x8, interleaveLow(b, a))
        let ba1    = cast #bit(U16x8, interleaveHigh(b, a))
        let target = output + 4 * index
        store(target, cast #bit(U8x16, interleaveLow(rg0, ba0)))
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
        index     += 1
    }
}

private const SwapWordBytes = cast(Math.Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])

func swapUncompressedWordBytes(output: [*] u8, input: [*] const u8, count: u64)
{
    using Math.Simd
    var index = 0_u64
    while index + 16 <= count
    {
        store(output + index, shuffle(load(input + index), SwapWordBytes))
        index += 16
    }

    while index < count
    {
        output[index]     = input[index + 1]
        output[index + 1] = input[index]
        index             += 2
    }
}

private struct PackedWordOrder
{
    // One byte mask for each source vector contributing to a destination vector.
    masks: [3, 3, 16] u8
}

private func preparePackedWordOrder(layout: *const UncompressedLayout, swap: bool)->PackedWordOrder
{
    var result: PackedWordOrder
    Memory.set(ref result.masks[0, 0, 0], 128, #sizeof(result.masks))
    let channels = cast(u64, layout.channels)
    let group    = channels == 4 ? 16_u64 : 48_u64
    let first    = swap ? 1_u64 : 0_u64
    for target in group
    {
        let pixel   = target / (channels * 2)
        let channel = (target / 2) % channels
        let byte    = (target & 1) ^ first
        let source  = (pixel * channels + layout.order[channel]) * 2 + byte
        result.masks[target / 16, source / 16, target % 16] = cast(u8, source % 16)
    }

    return result
}

private func copyPackedUncompressedWords(output: [*] u8, input: [*] const u8, count: u64, layout: *const UncompressedLayout, order: *const PackedWordOrder, direct, swap: bool)
{
    using Math.Simd
    let first  = swap ? 1_u64 : 0_u64
    let second = first ^ 1
    var index  = 0_u64
    if direct
    {
        swapUncompressedWordBytes(output, input, count)
        return
    }

    if layout.channels == 4
    {
        let mask = load(ref order.masks[0, 0, 0])
        while index + 16 <= count
        {
            store(output + index, shuffle(load(input + index), mask))
            index += 16
        }
    }
    else
    {
        let into0a = load(ref order.masks[0, 0, 0])
        let into0b = load(ref order.masks[0, 1, 0])
        let into1a = load(ref order.masks[1, 0, 0])
        let into1b = load(ref order.masks[1, 1, 0])
        let into1c = load(ref order.masks[1, 2, 0])
        let into2b = load(ref order.masks[2, 1, 0])
        let into2c = load(ref order.masks[2, 2, 0])
        while index + 48 <= count
        {
            let a = load(input + index)
            let b = load(input + index + 16)
            let c = load(input + index + 32)
            store(output + index, shuffle(a, into0a) | shuffle(b, into0b))
            store(output + index + 16, shuffle(a, into1a) | shuffle(b, into1b) | shuffle(c, into1c))
            store(output + index + 32, shuffle(b, into2b) | shuffle(c, into2c))
            index += 48
        }
    }

    let pixelBytes = cast(u64, layout.channels) * 2
    while index < count
    {
        for channel in layout.channels
        {
            let fromPixel = index + cast(u64, layout.order[channel]) * 2
            let toPixel   = index + channel * 2
            output[toPixel]     = input[fromPixel + first]
            output[toPixel + 1] = input[fromPixel + second]
        }

        index += pixelBytes
    }
}

private func packPlanarUncompressedWords(output: [*] u8, input: [*] const u8, componentStride, width: u64, layout: *const UncompressedLayout, swap: bool)
{
    using Math.Simd
    let channels = cast(u64, layout.channels)
    let first    = swap ? 1_u64 : 0_u64
    let second   = first ^ 1
    let red      = input + layout.order[0] * componentStride
    let green    = input + layout.order[1] * componentStride
    let blue     = input + layout.order[2] * componentStride
    var index    = 0_u64
    if channels == 4
    {
        let alpha = input + layout.order[3] * componentStride
        const Identity = cast(U8x16, [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
        let byteOrder = Identity ^ cast(u8, first)
        while index + 8 <= width
        {
            let r      = cast #bit(U16x8, load(red + 2 * index))
            let g      = cast #bit(U16x8, load(green + 2 * index))
            let b      = cast #bit(U16x8, load(blue + 2 * index))
            let a      = cast #bit(U16x8, load(alpha + 2 * index))
            let rg0    = cast #bit(U32x4, interleaveLow(r, g))
            let rg1    = cast #bit(U32x4, interleaveHigh(r, g))
            let ba0    = cast #bit(U32x4, interleaveLow(b, a))
            let ba1    = cast #bit(U32x4, interleaveHigh(b, a))
            let target = output + 8 * index
            store(target, shuffle(cast #bit(U8x16, interleaveLow(rg0, ba0)), byteOrder))
            store(target + 16, shuffle(cast #bit(U8x16, interleaveHigh(rg0, ba0)), byteOrder))
            store(target + 32, shuffle(cast #bit(U8x16, interleaveLow(rg1, ba1)), byteOrder))
            store(target + 48, shuffle(cast #bit(U8x16, interleaveHigh(rg1, ba1)), byteOrder))
            index += 8
        }
    }
    else
    {
        let byteOrder = cast(u8, first)
        while index + 8 <= width
        {
            let r = cast #bit(U16x8, load(red + 2 * index))
            let g = cast #bit(U16x8, load(green + 2 * index))
            let b = load(blue + 2 * index)
            storeEightRgbWords(output + 6 * index, r, g, b, byteOrder)
            index += 8
        }
    }

    for channel in channels
    {
        let source = input + layout.order[channel] * componentStride
        let target = output + 2 * channel
        for x in index until width
        {
            let fromPixel = x * 2
            let toPixel   = fromPixel * channels
            target[toPixel]     = source[fromPixel + first]
            target[toPixel + 1] = source[fromPixel + second]
        }
    }
}

#[Swag.Inline]
func storeEightRgbWords(target: [*] u8, r, g: Math.Simd.U16x8, b: Math.Simd.U8x16, byteOrder: u8)
{
    using Math.Simd

    // Each shuffle places complete words, with the low bit selecting byte order.
    const Rg0 = cast(U8x16, [0_u8, 1, 2, 3, 128, 128, 4, 5, 6, 7, 128, 128, 8, 9, 10, 11])
    const Rg1 = cast(U8x16, [128_u8, 128, 0, 1, 2, 3, 128, 128, 4, 5, 6, 7, 128, 128, 8, 9])
    const Rg2 = cast(U8x16, [6_u8, 7, 128, 128, 8, 9, 10, 11, 128, 128, 12, 13, 14, 15, 128, 128])
    const B0  = cast(U8x16, [128_u8, 128, 128, 128, 0, 1, 128, 128, 128, 128, 2, 3, 128, 128, 128, 128])
    const B1  = cast(U8x16, [4_u8, 5, 128, 128, 128, 128, 6, 7, 128, 128, 128, 128, 8, 9, 128, 128])
    const B2  = cast(U8x16, [128_u8, 128, 10, 11, 128, 128, 128, 128, 12, 13, 128, 128, 128, 128, 14, 15])
    let rgLow    = cast #bit(U8x16, interleaveLow(r, g))
    let rgHigh   = cast #bit(U8x16, interleaveHigh(r, g))
    let rgMiddle = align(rgLow, rgHigh, 12)
    store(target, shuffle(rgLow, Rg0 ^ byteOrder) | shuffle(b, B0 ^ byteOrder))
    store(target + 16, shuffle(rgMiddle, Rg1 ^ byteOrder) | shuffle(b, B1 ^ byteOrder))
    store(target + 32, shuffle(rgHigh, Rg2 ^ byteOrder) | shuffle(b, B2 ^ byteOrder))
}

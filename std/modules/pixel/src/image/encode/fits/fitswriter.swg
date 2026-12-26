//! Format: FITS primary and tiled images.
//! Supported: 8-bit and unsigned 16-bit grayscale or RGB, and binary32 grayscale or RGB.
//! Role: Writes FITS cards, planar image samples and lossless tile heaps.

#global namespace Fits
#global private

using Swag, Core, Core.Errors

const WriteBlockBytes = 2880_u64
const WriteCardBytes  = 80_u64

struct CardWriter
{
    next: [*] u8
}

impl CardWriter
{
    mtd card(key: string)->[*] u8
    {
        let start = .next
        Memory.copy(start, key.buffer, key.count)
        .next += WriteCardBytes
        return start
    }

    mtd assignment(key: string)->[*] u8
    {
        let at = .card(key)
        at[8] = '='
        return at
    }

    mtd logical(key: string, value: bool)
    {
        .assignment(key)[29] = value ? 'T'_u8 : 'F'_u8
    }

    mtd integer(key: string, value: s64)
    {
        let at        = .assignment(key)
        var magnitude = cast(u64, Math.abs(value))
        var column    = 29_u64
        at[column] = '0'
        while magnitude
        {
            at[column] = '0'_u8 + cast(u8, magnitude % 10)
            magnitude  /= 10
            if magnitude
            {
                column -= 1
            }
        }

        if value < 0
        {
            at[column - 1] = '-'
        }
    }

    mtd text(key, value: string)
    {
        let at = .assignment(key)
        at[10] = '\''
        Memory.copy(at + 11, value.buffer, value.count)
        at[11 + value.count] = '\''
    }
}

struct WriteLayout
{
    bitpix:   s32
    planes:   u64
    reversed: bool
}

func writeLayout(format: PixelFormat)->WriteLayout fail
{
    switch format
    {
    case .Gray8:   return {8, 1}
    case .Gray16:  return {16, 1}
    case .RGB8:    return {8, 3}
    case .BGR8:    return {8, 3, true}
    case .RGB16:   return {16, 3}
    case .GrayF32: return {-32, 1}
    case .RGBF32:  return {-32, 3}
    default:       fail UnsupportedFormatError{"FITS requires grayscale or RGB samples with 8-bit, 16-bit or binary32 precision"}
    }
}

func writeImageCards(writer: *CardWriter, image: *const Image, layout: WriteLayout, tiled = false)
{
    writer.integer(tiled ? "ZBITPIX" : "BITPIX", layout.bitpix)
    writer.integer(tiled ? "ZNAXIS" : "NAXIS", layout.planes == 3 ? 3 : 2)
    writer.integer(tiled ? "ZNAXIS1" : "NAXIS1", image.width)
    writer.integer(tiled ? "ZNAXIS2" : "NAXIS2", image.height)
    if layout.planes == 3
    {
        writer.integer(tiled ? "ZNAXIS3" : "NAXIS3", 3)
        writer.text("CTYPE3", "RGB")
    }

    if layout.bitpix == 16
    {
        writer.integer("BSCALE", 1)
        writer.integer("BZERO", 32768)
    }
}

func writePrimary(header: [*] u8, image: *const Image, layout: WriteLayout)
{
    Memory.set(header, ' ', WriteBlockBytes)
    var writer = CardWriter{header}
    writer.logical("SIMPLE", true)
    writeImageCards(ref writer, image, layout)
    discard writer.card("END")
}

#[Swag.Inline]
func wireSample!{Sample}(value: Sample)->Sample
{
    #static if Sample == u16
    {
        return Math.nativeToBigEndian(value ^ 0x8000_u16)
    }
    else
    {
        return Math.nativeToBigEndian(value)
    }
}

func writePlane!{Sample}(output: [*] Sample, input: [*] const Sample, count, step: u64)
{
    for sample in count
    {
        output[sample] = wireSample(input[sample * step])
    }
}

func makePlaneMasks!{Bytes: u64}()->[3][3] Math.Simd.U8x16
{
    var result: #returntype
    for channel in 3_u64
    {
        var shuffle: [3][16] u8
        for input in 3_u64
        {
            for byte in 16_u64
            {
                shuffle[input][byte] = 128
            }
        }

        for byte in 16_u64
        {
            let at    = byte % Bytes
            let wire  = BIG_ENDIAN ? at : Bytes - at - 1
            let input = (byte / Bytes * 3 + channel) * Bytes + wire
            shuffle[input / 16][byte] = cast(u8, input % 16)
        }

        for input in 3_u64
        {
            result[channel][input] = cast #bit(Math.Simd.U8x16, shuffle[input])
        }
    }

    return result
}

#[Swag.Inline]
func gatherPlane(first, middle, last: Math.Simd.U8x16, masks: [3] Math.Simd.U8x16)->Math.Simd.U8x16
{
    using Math.Simd
    return shuffle(first, masks[0]) | shuffle(middle, masks[1]) | shuffle(last, masks[2])
}

func writeGrayWords(output: [*] u8, input: [*] const u16, count: u64)
{
    using Math.Simd
    const Reverse = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    let bias = splat(0x8000_u16)
    var index: u64
    while count - index >= 8
    {
        let value = cast #bit(U8x16, load(input + index) ^ bias)
        store(output + index * 2, BIG_ENDIAN ? value : shuffle(value, Reverse))
        index += 8
    }

    writePlane(cast([*] u16, output) + index, input + index, count - index, 1)
}

func writePlanar!{Sample}(output: [*] u8, input: [*] const u8, count: u64, reversed: bool)
{
    using Math.Simd

    const Bytes = #sizeof(Sample)
    const PixelsPerVector = 16 / Bytes
    const Masks = #run makePlaneMasks!{Bytes}()
    let planeBytes = count * Bytes
    let first      = reversed ? output + planeBytes * 2 : output
    let third      = reversed ? output : output + planeBytes * 2
    let middle     = output + planeBytes
    let bias       = cast(U8x16, [0x80_u8, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0])
    var pixel: u64
    while count - pixel >= PixelsPerVector
    {
        let src = input + pixel * 3 * Bytes
        let a   = load(src)
        let b   = load(src + 16)
        let c   = load(src + 32)
        var r   = gatherPlane(a, b, c, Masks[0])
        var g   = gatherPlane(a, b, c, Masks[1])
        var b0  = gatherPlane(a, b, c, Masks[2])
        #static if Bytes == 2
        {
            r  ^= bias
            g  ^= bias
            b0 ^= bias
        }

        let offset = pixel * Bytes
        store(first + offset, r)
        store(middle + offset, g)
        store(third + offset, b0)
        pixel += PixelsPerVector
    }

    let tail   = count - pixel
    let source = cast([*] const Sample, input) + pixel * 3
    writePlane(cast([*] Sample, first) + pixel, source, tail, 3)
    writePlane(cast([*] Sample, middle) + pixel, source + 1, tail, 3)
    writePlane(cast([*] Sample, third) + pixel, source + 2, tail, 3)
}

func writeRaster(output: [*] u8, image: *const Image, layout: WriteLayout)
{
    let input = image.pixels.storage()
    let count = cast(u64, image.width) * cast(u64, image.height)
    if layout.planes == 1
    {
        switch layout.bitpix
        {
        case 8:
            Memory.copy(output, input, count)

        case 16:
            writeGrayWords(output, cast([*] const u16, input), count)

        case -32:
            if BIG_ENDIAN
            {
                Memory.copy(output, input, count * 4)
            }
            else
            {
                Dpx.swapSampleBytes!{32}(Swag.makeSlice(input, count * 4), Swag.makeSlice(output, count * 4), count)
            }
        }

        return
    }

    switch layout.bitpix
    {
    case 8:   writePlanar!{u8}(output, input, count, layout.reversed)
    case 16:  writePlanar!{u16}(output, input, count, false)
    case -32: writePlanar!{u32}(output, input, count, false)
    }
}

func writePadding(bytes: u64)->u64
{
    let remaining = bytes % WriteBlockBytes
    return remaining ? WriteBlockBytes - remaining : 0_u64
}

func writeUncompressed(buffer: *ConcatBuffer, image: *const Image, layout: WriteLayout) fail
{
    let padding = writePadding(image.byteCount)
    if image.byteCount > U64.Max - WriteBlockBytes - padding
    {
        fail UnsupportedFormatError{"FITS image exceeds the file size range"}
    }

    let target = buffer.reserveInPlace(WriteBlockBytes + image.byteCount + padding).buffer
    writePrimary(target, image, layout)
    let pixels = target + WriteBlockBytes
    writeRaster(pixels, image, layout)
    if padding
    {
        Memory.set(pixels + image.byteCount, 0, padding)
    }
}

// Selects the lossless byte representation stored in an encoded FITS image.
public enum Compression: u32
{
    Default         // Writes a primary HDU or, for `.fz`, tiled integers with Rice and tiled floats with gzip.
    None            // Writes the image as a primary HDU.
    Rice            // Writes RICE_1 tiles for integer samples.
    Gzip            // Writes GZIP_1 tiles without byte shuffling.
    GzipShuffle     // Writes GZIP_2 tiles with byte shuffling.
    Plio            // Writes PLIO_1 tiles for integer masks.
    HCompress       // Writes lossless HCOMPRESS_1 tiles for integer samples.
}

// Controls the layout of a FITS image stored using [[Pixel.Image.encode]].
public struct EncodeOptions
{
    public
    {
        compression: Compression     // Selects a primary image or a tiled image extension.
        tileRows:    u32             // Rows per tile. HCOMPRESS defaults to 16 and adjusts tiles shorter than four rows. Other modes default to one.
    }
}

func writeEmptyPrimary(header: [*] u8)
{
    Memory.set(header, ' ', WriteBlockBytes)
    var writer = CardWriter{header}
    writer.logical("SIMPLE", true)
    writer.integer("BITPIX", 8)
    writer.integer("NAXIS", 0)
    writer.logical("EXTEND", true)
    discard writer.card("END")
}

func writeTileHeader(header: [*] u8, image: *const Image, layout: WriteLayout, options: EncodeOptions, tileRows, tileCount, heapBytes: u64, wide: bool)
{
    Memory.set(header, ' ', WriteBlockBytes)
    var writer = CardWriter{header}
    writer.text("XTENSION", "BINTABLE")
    writer.integer("BITPIX", 8)
    writer.integer("NAXIS", 2)
    writer.integer("NAXIS1", wide ? 16 : 8)
    writer.integer("NAXIS2", cast(s64, tileCount))
    writer.integer("PCOUNT", cast(s64, heapBytes))
    writer.integer("GCOUNT", 1)
    writer.integer("TFIELDS", 1)
    writer.text("TTYPE1", "COMPRESSED_DATA")
    let plio = options.compression == .Plio
    writer.text("TFORM1", plio ? (wide ? "1QI" : "1PI") : (wide ? "1QB" : "1PB"))
    writer.logical("ZIMAGE", true)
    writer.logical("ZSIMPLE", true)
    writer.text("ZCMPTYPE",
                options.compression == .Rice ? "RICE_1" :
                options.compression == .GzipShuffle ? "GZIP_2" :
                plio ? "PLIO_1" :
                options.compression == .HCompress ? "HCOMPRESS_1" : "GZIP_1")
    writer.integer("ZTILE1", image.width)
    writer.integer("ZTILE2", cast(s64, tileRows))
    if layout.planes == 3
    {
        writer.integer("ZTILE3", 1)
    }

    writeImageCards(ref writer, image, layout, tiled: true)
    if options.compression == .Rice
    {
        writer.text("ZNAME1", "BLOCKSIZE")
        writer.integer("ZVAL1", cast(s64, RiceWriteBlock))
        writer.text("ZNAME2", "BYTEPIX")
        writer.integer("ZVAL2", layout.bitpix / 8)
    }
    else if options.compression == .HCompress
    {
        writer.text("ZNAME1", "SCALE")
        writer.integer("ZVAL1", 0)
        writer.text("ZNAME2", "SMOOTH")
        writer.integer("ZVAL2", 0)
    }
    else if layout.bitpix < 0
    {
        writer.text("ZQUANTIZ", "NONE")
    }

    discard writer.card("END")
}

func shuffleTile(output: [*] u8, input: [*] const u8, samples, bytes: u64)
{
    for byte in bytes
    {
        let target = output + byte * samples
        for index in samples
        {
            target[index] = input[index * bytes + byte]
        }
    }
}

// GZIP_2 records the big-endian byte planes, with the FITS unsigned offset in the high byte.
func shuffleGrayWords(output: [*] u8, input: [*] const u16, count: u64)
{
    using Math.Simd
    const EvenLower: U8x16 = [0, 2, 4, 6, 8, 10, 12, 14, 128, 128, 128, 128, 128, 128, 128, 128]
    const EvenUpper: U8x16 = [128, 128, 128, 128, 128, 128, 128, 128, 0, 2, 4, 6, 8, 10, 12, 14]
    const OddLower:  U8x16 = [1, 3, 5, 7, 9, 11, 13, 15, 128, 128, 128, 128, 128, 128, 128, 128]
    const OddUpper:  U8x16 = [128, 128, 128, 128, 128, 128, 128, 128, 1, 3, 5, 7, 9, 11, 13, 15]
    let source = cast([*] const u8, input)
    let low    = output + count
    let bias   = splat(128_u8)
    var index: u64
    while count - index >= 16
    {
        let first  = load(source + index * 2)
        let second = load(source + index * 2 + 16)
        let even   = shuffle(first, EvenLower) | shuffle(second, EvenUpper)
        let odd    = shuffle(first, OddLower) | shuffle(second, OddUpper)
        store(output + index, (BIG_ENDIAN ? even : odd) ^ bias)
        store(low + index, BIG_ENDIAN ? odd : even)
        index += 16
    }

    while index < count
    {
        let word = input[index]
        output[index] = cast #wrap(u8, (word >> 8) ^ 128)
        low[index]    = cast #wrap(u8, word)
        index         += 1
    }
}

#[Swag.Inline]
func gatherFloatByte!{WireByte: u8}(first, second, third, fourth: Math.Simd.U8x16)->Math.Simd.U8x16
{
    using Math.Simd
    const Offset   = BIG_ENDIAN ? WireByte : 3 - WireByte
    const Disabled = 128_u8
    const A        = Offset
    const B        = Offset + 4
    const C        = Offset + 8
    const D        = Offset + 12
    const First    = cast(U8x16, [A, B, C, D, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled])
    const Second   = cast(U8x16, [Disabled, Disabled, Disabled, Disabled, A, B, C, D, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled])
    const Third    = cast(U8x16, [Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, A, B, C, D, Disabled, Disabled, Disabled, Disabled])
    const Fourth   = cast(U8x16, [Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, Disabled, A, B, C, D])
    return shuffle(first, First) | shuffle(second, Second) | shuffle(third, Third) | shuffle(fourth, Fourth)
}

func shuffleGrayFloats(output: [*] u8, input: [*] const u32, count: u64)
{
    using Math.Simd
    let byte1  = output + count
    let byte2  = byte1 + count
    let byte3  = byte2 + count
    let source = cast([*] const u8, input)
    var index: u64
    while count - index >= 16
    {
        let at     = source + index * 4
        let first  = load(at)
        let second = load(at + 16)
        let third  = load(at + 32)
        let fourth = load(at + 48)
        store(output + index, gatherFloatByte!{0}(first, second, third, fourth))
        store(byte1 + index, gatherFloatByte!{1}(first, second, third, fourth))
        store(byte2 + index, gatherFloatByte!{2}(first, second, third, fourth))
        store(byte3 + index, gatherFloatByte!{3}(first, second, third, fourth))
        index += 16
    }

    for tail in index until count
    {
        let word = input[tail]
        output[tail] = Math.byteAt(word, 3)
        byte1[tail]  = Math.byteAt(word, 2)
        byte2[tail]  = Math.byteAt(word, 1)
        byte3[tail]  = Math.byteAt(word, 0)
    }
}

func writeDescriptor(output: [*] u8, count, offset: u64, wide: bool) fail
{
    if wide
    {
        let pair = cast([*] u64, output)
        pair[0] = Math.nativeToBigEndian(count)
        pair[1] = Math.nativeToBigEndian(offset)
    }
    else
    {
        if count > S32.Max or offset > S32.Max
        {
            fail UnsupportedFormatError{"FITS tile heap exceeds the descriptor range"}
        }

        let pair = cast([*] u32, output)
        pair[0] = Math.nativeToBigEndian(cast(u32, count))
        pair[1] = Math.nativeToBigEndian(cast(u32, offset))
    }
}

struct TileRaster
{
    data:         [..] const u8
    height, rowsPerTile, rowBytes, tilesPerPlane, planeBytes, sampleBytes: u64
    shuffled:     bool
    nativeBitpix: s32
}

impl TileRaster
{
    mtd const tile(index: u64)->[..] const u8
    {
        let plane  = index / .tilesPerPlane
        let y      = (index % .tilesPerPlane) * .rowsPerTile
        let length = Math.min(.rowsPerTile, .height - y) * .rowBytes
        let start  = plane * .planeBytes + y * .rowBytes
        return .data[start until start + length]
    }

    mtd const largestPacket()->u64
    {
        return .rowsPerTile * .rowBytes
    }
}

struct PackedTile
{
    data: [*] const u8
    rows: u64
}

struct PackedTileRaster
{
    data:   [..] const u8
    layout: WriteLayout
    width, height, rowsPerTile, tilesPerPlane, sampleBytes: u64
}

impl PackedTileRaster
{
    mtd const tile(index: u64)->PackedTile
    {
        let plane   = index / .tilesPerPlane
        let channel = .layout.reversed ? 2 - plane : plane
        let row     = (index % .tilesPerPlane) * .rowsPerTile
        let start   = (row * .width * .layout.planes + channel) * .sampleBytes
        return {.data.buffer + start, Math.min(.rowsPerTile, .height - row)}
    }

    mtd const largestPacket()->u64
    {
        // Bound each worker's H-transform and quadtree workspaces.
        let samples = .width * .rowsPerTile
        return samples <= 64 * 1024 ? samples * 5 + 128 : 0
    }
}

struct ParallelHCompressWriter
{
    codec: HCompressTileWriter
}

impl ParallelHCompressWriter
{
    mtd encode(raster: *const PackedTileRaster, index: u64)->Array!{u8} fail
    {
        let tile = raster.tile(index)
        discard try encodeHCompress(ref .codec, tile.data, raster.width, tile.rows, raster.layout.planes, raster.sampleBytes)
        return #move .codec.packet
    }
}

struct GzipTileWriter
{
    gzip:     Compress.Gzip
    prepared: Array!{u8}
}

impl GzipTileWriter
{
    mtd encode(raster: *const TileRaster, index: u64)->Array!{u8} fail
    {
        var source = raster.tile(index)
        if raster.shuffled or raster.nativeBitpix
        {
            .prepared.reserve(source.count)
            .prepared.resizeUninitialized(source.count)
            let output = .prepared.storage()
            switch raster.nativeBitpix
            {
            case 16:
                let words = cast([*] const u16, source.buffer)
                if raster.shuffled
                {
                    shuffleGrayWords(output, words, source.count / 2)
                }
                else
                {
                    writeGrayWords(output, words, source.count / 2)
                }

            case -32:
                shuffleGrayFloats(output, cast([*] const u32, source.buffer), source.count / 4)

            default:
                shuffleTile(output, source.buffer, source.count / raster.sampleBytes, raster.sampleBytes)
            }

            source = .prepared.toSlice()
        }

        return try .gzip.compress(source, .BestSpeed, .FastMatches)
    }
}

func appendTile(buffer: *ConcatBuffer, entry: [*] u8, heapStart: u64, packet: [..] const u8, wide: bool, elementBytes = 1_u64) fail
{
    try writeDescriptor(entry, packet.count / elementBytes, buffer.count() - heapStart, wide)
    buffer.addBytes(packet)
}

// Encodes the tiles from `start` on, one for each element of `output`.
func encodeFitsLane!{Writer, Raster}(output: [..] Array!{u8}, raster: *const Raster, start: u64) fail
{
    var writer: Writer
    for index in output.count
    {
        output[index] = try writer.encode(raster, start + index)
    }
}

// Shares the tiles from `start` on between `workers` lanes.
func encodeFitsBatch!{Writer, Raster}(packets: [..] Array!{u8}, raster: *const Raster, start, workers: u64) fail
{
    var lanes = Swag.lanesOf(packets, 1, workers)
    let mine  = lanes.take()
    var tasks: Swag.TaskGroup
    for lane in 1 until lanes.count()
    {
        let part  = lanes.take()
        let first = start + lanes.firstRow(lane)
        tasks.spawn(func|part, raster, first|() fail { try encodeFitsLane!{Writer, Raster}(part, raster, first) })
    }

    try encodeFitsLane!{Writer, Raster}(mine, raster, start)
    try tasks.join()
}

func tryWriteParallelFits!{Writer, Raster}(buffer: *ConcatBuffer, entries: [*] u8, heapStart: u64, raster: *const Raster, tiles, descriptorBytes: u64, wide: bool)->bool fail
{
    const MaxWorkers       = 4_u32
    const MaxBatchTiles    = 128_u64
    const BatchBytes       = 8_u64 * 1024 * 1024
    const MinParallelBytes = 512_u64 * 1024
    let allocator = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    if raster.data.count < MinParallelBytes or
       not allocator or
       Swag.kindOf(allocator) != defaultAllocator or
       Swag.jit()
    {
        return false
    }

    // Bound the bytes waiting to be appended to the tile heap, even for wide tiles.
    let largest = raster.largestPacket()
    if not largest
    {
        return false
    }

    let batch = Math.min(MaxBatchTiles, BatchBytes / largest)
    if Math.min(batch, tiles) < 2
    {
        return false
    }

    let workers = Math.min(Swag.workerCount(), MaxWorkers)
    if workers < 2
    {
        return false
    }

    var packets: [MaxBatchTiles] Array!{u8}
    for var start = 0_u64; start < tiles; start += batch
    {
        let count = Math.min(batch, tiles - start)
        try encodeFitsBatch!{Writer, Raster}(packets[until count], raster, start, workers)

        for index in count
        {
            try appendTile(buffer, entries + (start + index) * descriptorBytes, heapStart, packets[index].toSlice(), wide)
            packets[index].free()
        }
    }

    return true
}

func writeTiled(buffer: *ConcatBuffer, image: *const Image, layout: WriteLayout, options: EncodeOptions) fail
{
    if options.compression == .Rice and layout.bitpix < 0
    {
        fail UnsupportedFormatError{"FITS Rice encoding requires integer samples"}
    }

    let plio = options.compression == .Plio
    if plio and layout.bitpix < 0
    {
        fail UnsupportedFormatError{"FITS PLIO encoding requires integer samples"}
    }

    let hcompress = options.compression == .HCompress
    if hcompress and layout.bitpix < 0
    {
        fail UnsupportedFormatError{"FITS HCOMPRESS encoding requires integer samples"}
    }

    let height = cast(u64, image.height)
    var rows   = Math.min(height, Math.max(1_u64, cast(u64, options.tileRows)))
    if hcompress
    {
        if image.width < 4 or height < 4
        {
            fail UnsupportedFormatError{"FITS HCOMPRESS needs at least four pixels on each image axis"}
        }

        let requested = options.tileRows ? cast(u64, options.tileRows) : 16_u64
        rows = Math.clamp(requested, 4, height)
        while height % rows and height % rows < 4
        {
            rows += 1
        }
    }

    let tilesPerPlane = 1 + (height - 1) / rows
    let tiles         = tilesPerPlane * layout.planes
    let bytes         = cast(u64, Math.abs(layout.bitpix) / 8)
    let rowBytes      = cast(u64, image.width) * bytes
    let planeBytes    = rowBytes * height
    let heapFactor    = hcompress ? 5_u64 : plio ? 3 : 2
    let tileOverhead  = hcompress ? 128_u64 : 32
    let wide          = image.byteCount > S32.Max / heapFactor or
                        tiles > (cast(u64, S32.Max) - image.byteCount * heapFactor) / tileOverhead
    let descriptorBytes = wide ? 16_u64 : 8_u64
    let tableBytes      = tiles * descriptorBytes
    let header          = buffer.reserveInPlace(2 * WriteBlockBytes + tableBytes).buffer
    let entries         = header + 2 * WriteBlockBytes
    writeEmptyPrimary(header)
    let heapStart = buffer.count()

    let gray               = layout.planes == 1
    let grayWords          = gray and layout.bitpix == 16
    let grayShuffledFloats = gray and layout.bitpix == -32 and options.compression == .GzipShuffle
    let nativeBitpix       = grayWords or grayShuffledFloats ? layout.bitpix : 0
    var prepared: Array!{u8}
    var raster             = cast([..] const u8, image.pixels.toSlice())
    let packed             = plio or hcompress
    if not packed and (not gray or (layout.bitpix != 8 and not nativeBitpix))
    {
        prepared.reserve(image.byteCount)
        prepared.resizeUninitialized(image.byteCount)
        writeRaster(prepared.storage(), image, layout)
        raster = prepared.toSlice()
    }

    let rasterPlan = TileRaster{raster, height, rows, rowBytes, tilesPerPlane, planeBytes, bytes,
                                options.compression == .GzipShuffle and bytes > 1,
                                nativeBitpix}
    if packed
    {
        let nativeRaster = PackedTileRaster{raster, layout, cast(u64, image.width), height, rows, tilesPerPlane, bytes}
        if not hcompress or not try tryWriteParallelFits!{ParallelHCompressWriter, PackedTileRaster}(buffer, entries, heapStart, ref nativeRaster, tiles, descriptorBytes, wide)
        {
            var packet:  Array!{u16}
            var encoder: HCompressTileWriter
            for index in tiles
            {
                let tile       = nativeRaster.tile(index)
                let descriptor = entries + index * descriptorBytes
                if hcompress
                {
                    let payload = try encodeHCompress(ref encoder, tile.data, nativeRaster.width, tile.rows, layout.planes, bytes)
                    try appendTile(buffer, descriptor, heapStart, payload, wide)
                }
                else
                {
                    try encodePlio(ref packet, Swag.makeSlice(tile.data, tile.rows * nativeRaster.width * layout.planes * bytes), tile.rows * nativeRaster.width, layout.planes, bytes)
                    let payload = Swag.makeSlice(cast([*] const u8, packet.storage()), packet.count * 2)
                    try appendTile(buffer, descriptor, heapStart, payload, wide, 2)
                }
            }
        }
    }
    else if options.compression == .Rice
    {
        var packet: Array!{u8}
        for index in tiles
        {
            encodeRice(ref packet, rasterPlan.tile(index), layout.bitpix, grayWords)
            try appendTile(buffer, entries + index * descriptorBytes, heapStart, packet.toSlice(), wide)
        }
    }
    else if not try tryWriteParallelFits!{GzipTileWriter, TileRaster}(buffer, entries, heapStart, ref rasterPlan, tiles, descriptorBytes, wide)
    {
        var writer: GzipTileWriter
        for index in tiles
        {
            let packet = try writer.encode(ref rasterPlan, index)
            try appendTile(buffer, entries + index * descriptorBytes, heapStart, packet.toSlice(), wide)
        }
    }

    let heapBytes = buffer.count() - heapStart
    if heapBytes > S64.Max
    {
        fail UnsupportedFormatError{"FITS tile heap exceeds the header range"}
    }

    writeTileHeader(header + WriteBlockBytes, image, layout, options, rows, tiles, heapBytes, wide)
    let padding = writePadding(tableBytes + heapBytes)
    if padding
    {
        Slice.fill(buffer.reserveInPlace(padding), 0)
    }
}

internal struct Encoder!{CompressedName: bool} {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat
    {
        #static if CompressedName
        {
            return {"FITS - Tiled image compression", ".fz"}
        }
        else
        {
            return {"FITS - Flexible Image Transport System", ".fits;.fit;.fts"}
        }
    }

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends buffer.firstBucket
    {
        var settings: EncodeOptions
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"FITS encoder options must be Fits.EncodeOptions"}
            }

            settings = deref cast(*const EncodeOptions, options.buffer)
        }

        if cast(u32, settings.compression) > cast(u32, Compression.HCompress)
        {
            fail BadParameterError{"invalid FITS compression method"}
        }

        let layout = try writeLayout(image.pixelFormat)
        if settings.compression == .Default
        {
            #static if CompressedName
            {
                settings.compression = layout.bitpix < 0 ? .Gzip : .Rice
            }
            else
            {
                settings.compression = .None
            }
        }

        if settings.compression == .None
        {
            if CompressedName
            {
                fail BadParameterError{"an .fz file needs a FITS tile compression method"}
            }

            try writeUncompressed(buffer, ref image, layout)
        }
        else
        {
            try writeTiled(buffer, ref image, layout, settings)
        }
    }
}

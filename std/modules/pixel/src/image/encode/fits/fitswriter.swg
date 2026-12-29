//! Format: FITS primary and tiled images.
//! Supported: 8-bit and unsigned 16-bit grayscale or RGB, and binary32 grayscale or RGB.
//! Role: Writes FITS cards, planar image samples and lossless tile heaps.

#global #[Swag.StrictSafety]
#global namespace Fits
#global private

using Swag, Core, Core.Errors

const WriteBlockBytes = 2880_u64
const WriteCardBytes  = 80_u64

// Writes the cards of a header one after the other.
struct CardWriter
{
    #[Swag.View]
    cards: [..] u8     // Bytes of the header, filled with spaces.

    next: u64     // Position of the next card.
}

impl CardWriter
{
    // Fills a header with spaces and starts it.
    func start(header: [..] u8)->CardWriter
    {
        Slice.fill(header, ' ')
        return {header, 0}
    }

    mtd card(key: string)->[..] u8
        where result from .cards
    {
        let result = .cards[.next until .next + WriteCardBytes]
        Slice.copy(result[until key.count], key)
        .next += WriteCardBytes
        return result
    }

    mtd assignment(key: string)->[..] u8
        where result from .cards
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
        Slice.copy(at[11 until 11 + value.count], value)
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

func writePrimary(header: [..] u8, image: *const Image, layout: WriteLayout)
{
    var writer = CardWriter.start(header)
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

// Writes the samples of a plane, given by the bytes of the picture from its first one.
func writePlane!{Sample}(output: [..] u8, input: [..] const u8, step: u64)
{
    for sample in output.count / #sizeof(Sample)
    {
        Slice.storeAt(output, sample * #sizeof(Sample), wireSample(Slice.loadAt!{Sample}(input, sample * step * #sizeof(Sample))))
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

func writeGrayWords(output: [..] u8, input: [..] const u8)
{
    using Math.Simd
    const Reverse = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    let bias = splat(0x8000_u16)
    var at: u64
    while input.count - at >= 16
    {
        let value = cast #bit(U8x16, Slice.loadAt!{U16x8}(input, at) ^ bias)
        Slice.storeAt(output, at, BIG_ENDIAN ? value : shuffle(value, Reverse))
        at += 16
    }

    writePlane!{u16}(output[at to], input[at to], 1)
}

func writePlanar!{Sample}(output: [..] u8, input: [..] const u8, count: u64, reversed: bool)
{
    using Math.Simd

    const Bytes = #sizeof(Sample)
    const PixelsPerVector = 16 / Bytes
    const Masks = #run makePlaneMasks!{Bytes}()
    let planeBytes = count * Bytes
    let last       = output[planeBytes * 2 until planeBytes * 3]
    let first      = reversed ? last : output[until planeBytes]
    let third      = reversed ? output[until planeBytes] : last
    let middle     = output[planeBytes until planeBytes * 2]
    let bias       = cast(U8x16, [0x80_u8, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0])
    var pixel: u64
    while count - pixel >= PixelsPerVector
    {
        let src = input[pixel * 3 * Bytes until pixel * 3 * Bytes + 48]
        let a   = Slice.loadAt!{U8x16}(src, 0)
        let b   = Slice.loadAt!{U8x16}(src, 16)
        let c   = Slice.loadAt!{U8x16}(src, 32)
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
        Slice.storeAt(first, offset, r)
        Slice.storeAt(middle, offset, g)
        Slice.storeAt(third, offset, b0)
        pixel += PixelsPerVector
    }

    if pixel < count
    {
        let source = input[pixel * 3 * Bytes until count * 3 * Bytes]
        writePlane!{Sample}(first[pixel * Bytes to], source, 3)
        writePlane!{Sample}(middle[pixel * Bytes to], source[Bytes to], 3)
        writePlane!{Sample}(third[pixel * Bytes to], source[2 * Bytes to], 3)
    }
}

func writeRaster(output: [..] u8, image: *const Image, layout: WriteLayout)
{
    let input = image.pixels.toSlice()[until image.byteCount]
    let count = cast(u64, image.width) * cast(u64, image.height)
    if layout.planes == 1
    {
        switch layout.bitpix
        {
        case 8:
            Slice.copy(output, input)

        case 16:
            writeGrayWords(output, input)

        case -32:
            if BIG_ENDIAN
            {
                Slice.copy(output, input)
            }
            else
            {
                Dpx.swapSampleBytes!{32}(input, output, count)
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
    where ends buffer.firstBucket
{
    let padding = writePadding(image.byteCount)
    if image.byteCount > U64.Max - WriteBlockBytes - padding
    {
        fail UnsupportedFormatError{"FITS image exceeds the file size range"}
    }

    let target = buffer.reserveInPlace(WriteBlockBytes + image.byteCount + padding)
    let end    = WriteBlockBytes + image.byteCount
    writePrimary(target[until WriteBlockBytes], image, layout)
    writeRaster(target[WriteBlockBytes until end], image, layout)
    Slice.clear(target[end to])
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

func writeEmptyPrimary(header: [..] u8)
{
    var writer = CardWriter.start(header)
    writer.logical("SIMPLE", true)
    writer.integer("BITPIX", 8)
    writer.integer("NAXIS", 0)
    writer.logical("EXTEND", true)
    discard writer.card("END")
}

func writeTileHeader(header: [..] u8, image: *const Image, layout: WriteLayout, options: EncodeOptions, tileRows, tileCount, heapBytes: u64, wide: bool)
{
    var writer = CardWriter.start(header)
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

func shuffleTile(output: [..] u8, input: [..] const u8, bytes: u64)
{
    let samples = input.count / bytes
    for byte in bytes
    {
        let target = output[byte * samples until (byte + 1) * samples]
        for index in samples
        {
            target[index] = input[index * bytes + byte]
        }
    }
}

// GZIP_2 records the big-endian byte planes, with the FITS unsigned offset in the high byte.
func shuffleGrayWords(output: [..] u8, input: [..] const u8)
{
    using Math.Simd
    const EvenLower: U8x16 = [0, 2, 4, 6, 8, 10, 12, 14, 128, 128, 128, 128, 128, 128, 128, 128]
    const EvenUpper: U8x16 = [128, 128, 128, 128, 128, 128, 128, 128, 0, 2, 4, 6, 8, 10, 12, 14]
    const OddLower:  U8x16 = [1, 3, 5, 7, 9, 11, 13, 15, 128, 128, 128, 128, 128, 128, 128, 128]
    const OddUpper:  U8x16 = [128, 128, 128, 128, 128, 128, 128, 128, 1, 3, 5, 7, 9, 11, 13, 15]
    let count = input.count / 2
    let high  = output[until count]
    let low   = output[count until count * 2]
    let bias  = splat(128_u8)
    var index: u64
    while count - index >= 16
    {
        let first  = Slice.loadAt!{U8x16}(input, index * 2)
        let second = Slice.loadAt!{U8x16}(input, index * 2 + 16)
        let even   = shuffle(first, EvenLower) | shuffle(second, EvenUpper)
        let odd    = shuffle(first, OddLower) | shuffle(second, OddUpper)
        Slice.storeAt(high, index, (BIG_ENDIAN ? even : odd) ^ bias)
        Slice.storeAt(low, index, BIG_ENDIAN ? odd : even)
        index += 16
    }

    while index < count
    {
        let word = Slice.loadAt!{u16}(input, index * 2)
        high[index] = cast #wrap(u8, (word >> 8) ^ 128)
        low[index]  = cast #wrap(u8, word)
        index       += 1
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

func shuffleGrayFloats(output: [..] u8, input: [..] const u8)
{
    using Math.Simd
    let count = input.count / 4
    let byte0 = output[until count]
    let byte1 = output[count until count * 2]
    let byte2 = output[count * 2 until count * 3]
    let byte3 = output[count * 3 until count * 4]
    var index: u64
    while count - index >= 16
    {
        let at     = input[index * 4 until index * 4 + 64]
        let first  = Slice.loadAt!{U8x16}(at, 0)
        let second = Slice.loadAt!{U8x16}(at, 16)
        let third  = Slice.loadAt!{U8x16}(at, 32)
        let fourth = Slice.loadAt!{U8x16}(at, 48)
        Slice.storeAt(byte0, index, gatherFloatByte!{0}(first, second, third, fourth))
        Slice.storeAt(byte1, index, gatherFloatByte!{1}(first, second, third, fourth))
        Slice.storeAt(byte2, index, gatherFloatByte!{2}(first, second, third, fourth))
        Slice.storeAt(byte3, index, gatherFloatByte!{3}(first, second, third, fourth))
        index += 16
    }

    for tail in index until count
    {
        let word = Slice.loadAt!{u32}(input, tail * 4)
        byte0[tail] = Math.byteAt(word, 3)
        byte1[tail] = Math.byteAt(word, 2)
        byte2[tail] = Math.byteAt(word, 1)
        byte3[tail] = Math.byteAt(word, 0)
    }
}

func writeDescriptor(output: [..] u8, count, offset: u64, wide: bool) fail
{
    if wide
    {
        Math.writeBigEndian(output, 0, count)
        Math.writeBigEndian(output, 8, offset)
    }
    else
    {
        if count > S32.Max or offset > S32.Max
        {
            fail UnsupportedFormatError{"FITS tile heap exceeds the descriptor range"}
        }

        Math.writeBigEndian(output, 0, cast(u32, count))
        Math.writeBigEndian(output, 4, cast(u32, offset))
    }
}

// What a writer knows of a tile besides its bytes.
struct TileShape
{
    width, rows, planes, sampleBytes: u64
    shuffled:     bool     // Whether the bytes of equal weight are together in the file.
    nativeBitpix: s32      // Sample type to put in the order of the file, 0 when it is done.
}

struct PackedTile
{
    #[Swag.View]
    data: [..] const u8     // From the first sample of the tile to its last one.

    shape: TileShape
}

struct TileRaster
{
    #[Swag.View]
    data:         [..] const u8
    height, rowsPerTile, rowBytes, tilesPerPlane, planeBytes, sampleBytes: u64
    shuffled:     bool
    nativeBitpix: s32
}

impl TileRaster
{
    mtd const tile(index: u64)->PackedTile
    {
        let plane  = index / .tilesPerPlane
        let y      = (index % .tilesPerPlane) * .rowsPerTile
        let length = Math.min(.rowsPerTile, .height - y) * .rowBytes
        let start  = plane * .planeBytes + y * .rowBytes
        return {.data[start until start + length], {sampleBytes: .sampleBytes, shuffled: .shuffled, nativeBitpix: .nativeBitpix}}
    }

    mtd const largestPacket()->u64
    {
        return .rowsPerTile * .rowBytes
    }
}

struct PackedTileRaster
{
    #[Swag.View]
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
        let rows    = Math.min(.rowsPerTile, .height - row)
        let samples = rows * .width
        return {.data[start until start + ((samples - 1) * .layout.planes + 1) * .sampleBytes], {.width, rows, .layout.planes, .sampleBytes}}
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
    mtd encode(tile: [..] const u8, shape: TileShape)->Array!{u8} fail
        where ends .codec
    {
        try encodeHCompress(ref .codec, tile, shape.width, shape.rows, shape.planes, shape.sampleBytes)
        return #move .codec.packet
    }
}

struct GzipTileWriter
{
    gzip: Compress.Gzip
}

impl GzipTileWriter
{
    mtd encode(tile: [..] const u8, shape: TileShape)->Array!{u8} fail
    {
        if not shape.shuffled and not shape.nativeBitpix
        {
            return try .gzip.compress(tile, .BestSpeed, .FastMatches)
        }

        var prepared: Array!{u8}
        prepared.resize(tile.count)
        let output = prepared.toSlice()
        switch shape.nativeBitpix
        {
        case 16:
            if shape.shuffled
            {
                shuffleGrayWords(output, tile)
            }
            else
            {
                writeGrayWords(output, tile)
            }

        case -32:
            shuffleGrayFloats(output, tile)

        default:
            shuffleTile(output, tile, shape.sampleBytes)
        }

        return try .gzip.compress(output, .BestSpeed, .FastMatches)
    }
}

func appendTile(buffer: *ConcatBuffer, entry: [..] u8, heapStart: u64, packet: [..] const u8, wide: bool, elementBytes = 1_u64) fail
    where ends buffer.firstBucket
{
    try writeDescriptor(entry, packet.count / elementBytes, buffer.count() - heapStart, wide)
    buffer.addBytes(packet)
}

// Encodes the tiles from `start` on, one for each element of `output`.
func encodeFitsLane!{Writer, Raster}(output: [..] Array!{u8}, raster: *const Raster, start: u64) fail
    where drops Writer
    where ends output
    where output apart from raster
{
    var writer: Writer
    for index in output.count
    {
        let tile = raster.tile(start + index)
        output[index] = try writer.encode(tile.data, tile.shape)
    }
}

// Shares the tiles from `start` on between `workers` lanes.
func encodeFitsBatch!{Writer, Raster}(packets: [..] Array!{u8}, raster: *const Raster, start, workers: u64) fail
    where ends packets
    where packets apart from raster
    where drops Writer
{
    var lanes = Swag.lanesOf(packets, 1, workers)
    let mine  = lanes.take()
    var tasks: Swag.TaskGroup
    for lane in 1 until lanes.count()
    {
        let part  = lanes.take()
        let first = start + lanes.firstRow(lane)
        tasks.spawn(func|part, raster, first|() fail
        {
            #[Swag.Trusted("'part' is a lane of 'packets', which a clause says is apart from 'raster'")]
            {
                try encodeFitsLane!{Writer, Raster}(part, raster, first)
            }
        })
    }

    try encodeFitsLane!{Writer, Raster}(mine, raster, start)
    try tasks.join()
}

func tryWriteParallelFits!{Writer, Raster}(buffer: *ConcatBuffer, entries: [..] u8, heapStart: u64, raster: *const Raster, tiles, descriptorBytes: u64, wide: bool)->bool fail
    where ends buffer.firstBucket
    where drops Writer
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
            try appendTile(buffer, entries[(start + index) * descriptorBytes until (start + index + 1) * descriptorBytes], heapStart, packets[index].toSlice(), wide)
            packets[index].free()
        }
    }

    return true
}

func writeTiled(buffer: *ConcatBuffer, image: *const Image, layout: WriteLayout, options: EncodeOptions) fail
    where ends buffer.firstBucket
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

    // The second header and the table are known after the heap, which follows them.
    let headerStart = buffer.count() + WriteBlockBytes
    writeEmptyPrimary(buffer.reserveInPlace(WriteBlockBytes))
    Slice.clear(buffer.reserveInPlace(WriteBlockBytes + tableBytes))
    let heapStart = buffer.count()
    var table: Array!{u8}
    table.resize(tableBytes)
    let entries = table.toSlice()

    let gray               = layout.planes == 1
    let grayWords          = gray and layout.bitpix == 16
    let grayShuffledFloats = gray and layout.bitpix == -32 and options.compression == .GzipShuffle
    let nativeBitpix       = grayWords or grayShuffledFloats ? layout.bitpix : 0
    var prepared: Array!{u8}
    var raster             = cast([..] const u8, image.pixels.toSlice())
    let packed             = plio or hcompress
    if not packed and (not gray or (layout.bitpix != 8 and not nativeBitpix))
    {
        #[Swag.Trusted("'writeRaster' writes each sample of the image")]
        {
            prepared.resizeUninitialized(image.byteCount)
            writeRaster(prepared.toSlice(), image, layout)
        }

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
                let descriptor = entries[index * descriptorBytes until (index + 1) * descriptorBytes]
                if hcompress
                {
                    try encodeHCompress(ref encoder, tile.data, nativeRaster.width, tile.shape.rows, layout.planes, bytes)
                    try appendTile(buffer, descriptor, heapStart, encoder.packet.toSlice(), wide)
                }
                else
                {
                    try encodePlio(ref packet, tile.data, tile.shape.rows * nativeRaster.width, layout.planes, bytes)
                    let payload = Slice.asBytes(packet.toSlice())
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
            encodeRice(ref packet, rasterPlan.tile(index).data, layout.bitpix, grayWords)
            try appendTile(buffer, entries[index * descriptorBytes until (index + 1) * descriptorBytes], heapStart, packet.toSlice(), wide)
        }
    }
    else if not try tryWriteParallelFits!{GzipTileWriter, TileRaster}(buffer, entries, heapStart, ref rasterPlan, tiles, descriptorBytes, wide)
    {
        var writer: GzipTileWriter
        for index in tiles
        {
            let tile   = rasterPlan.tile(index)
            let packet = try writer.encode(tile.data, tile.shape)
            try appendTile(buffer, entries[index * descriptorBytes until (index + 1) * descriptorBytes], heapStart, packet.toSlice(), wide)
        }
    }

    let heapBytes = buffer.count() - heapStart
    if heapBytes > S64.Max
    {
        fail UnsupportedFormatError{"FITS tile heap exceeds the header range"}
    }

    var header: [WriteBlockBytes] u8
    writeTileHeader(header, image, layout, options, rows, tiles, heapBytes, wide)
    buffer.overwrite(headerStart, header)
    buffer.overwrite(headerStart + WriteBlockBytes, entries)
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

            settings = assume cast(EncodeOptions, options)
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

//! Format: FITS tiled image data in a binary table.
//! Role: Bounds tile heap references, decompresses tiles and restores the raw image sample order.
#global #[Swag.StrictSafety]

#global namespace Fits

using Swag, Core, Core.Errors

private func compressedTile(table: [..] const u8, layout: *const TiledLayout, entry: TileReference, row: u64, allowEmpty = false)->[..] const u8 fail
    where result from table
{
    let address = table[row * layout.rowSize + entry.column to]
    var length, start: u64
    if entry.descriptorBytes == 8
    {
        length = Math.readBigEndian!{u32}(address, 0)
        start  = Math.readBigEndian!{u32}(address, 4)
        if length > S32.Max or start > S32.Max
        {
            fail InvalidFormatError{"FITS tile descriptor fields must be nonnegative"}
        }
    }
    else
    {
        length = Math.readBigEndian!{u64}(address, 0)
        start  = Math.readBigEndian!{u64}(address, 8)
        if length > S64.Max or start > S64.Max
        {
            fail InvalidFormatError{"FITS tile descriptor fields must be nonnegative"}
        }
    }

    if not length and allowEmpty
    {
        return table[until 0]
    }

    let heapSize  = table.count - layout.heap
    let byteCount = length * entry.elementBytes
    if not length or start > heapSize or byteCount > heapSize - start
    {
        fail InvalidFormatError{"FITS compressed tile exceeds the table heap"}
    }

    let offset = layout.heap + start
    return table[offset until offset + byteCount]
}

private func unshuffleTile(output: [..] u8, input: [..] const u8, count, planeSamples, bytesPerSample: u64)
{
    using Math.Simd
    var pixel: u64
    if bytesPerSample == 2
    {
        let second = input[planeSamples to]
        while count - pixel >= 16
        {
            let firstBytes  = Slice.loadAt!{U8x16}(input, pixel)
            let secondBytes = Slice.loadAt!{U8x16}(second, pixel)
            let target      = output[pixel * 2 to][until 32]
            Slice.storeAt(target, 0, interleaveLow(firstBytes, secondBytes))
            Slice.storeAt(target, 16, interleaveHigh(firstBytes, secondBytes))
            pixel += 16
        }
    }
    else if bytesPerSample == 4
    {
        let second = input[planeSamples to]
        let third  = input[2 * planeSamples to]
        let fourth = input[3 * planeSamples to]
        while count - pixel >= 16
        {
            PackedPixel.storeQuads16(output[pixel * 4 to][until 64], Slice.loadAt!{U8x16}(input, pixel), Slice.loadAt!{U8x16}(second, pixel), Slice.loadAt!{U8x16}(third, pixel), Slice.loadAt!{U8x16}(fourth, pixel))
            pixel += 16
        }
    }
    else if bytesPerSample == 8
    {
        let second  = input[planeSamples to]
        let third   = input[2 * planeSamples to]
        let fourth  = input[3 * planeSamples to]
        let fifth   = input[4 * planeSamples to]
        let sixth   = input[5 * planeSamples to]
        let seventh = input[6 * planeSamples to]
        let eighth  = input[7 * planeSamples to]
        while count - pixel >= 16
        {
            let firstBytes   = Slice.loadAt!{U8x16}(input, pixel)
            let secondBytes  = Slice.loadAt!{U8x16}(second, pixel)
            let thirdBytes   = Slice.loadAt!{U8x16}(third, pixel)
            let fourthBytes  = Slice.loadAt!{U8x16}(fourth, pixel)
            let fifthBytes   = Slice.loadAt!{U8x16}(fifth, pixel)
            let sixthBytes   = Slice.loadAt!{U8x16}(sixth, pixel)
            let seventhBytes = Slice.loadAt!{U8x16}(seventh, pixel)
            let eighthBytes  = Slice.loadAt!{U8x16}(eighth, pixel)
            let target       = output[pixel * 8 to][until 128]
            PackedPixel.storeQuads!{U16x8, U32x4}(target[until 64], interleaveLow(firstBytes, secondBytes), interleaveLow(thirdBytes, fourthBytes),
                                                  interleaveLow(fifthBytes, sixthBytes), interleaveLow(seventhBytes, eighthBytes))
            PackedPixel.storeQuads!{U16x8, U32x4}(target[64 to], interleaveHigh(firstBytes, secondBytes), interleaveHigh(thirdBytes, fourthBytes),
                                                  interleaveHigh(fifthBytes, sixthBytes), interleaveHigh(seventhBytes, eighthBytes))
            pixel += 16
        }
    }

    for byte in bytesPerSample
    {
        let plane = input[byte * planeSamples to]
        for index in pixel until count
        {
            output[index * bytesPerSample + byte] = plane[index]
        }
    }
}

private const DoubleBlockSamples = 512_u64

// Converts `count` samples. With `wire`, the bytes of the samples are in planes, and this scratch receives them in order.
private func decodeDoubleSpan!{Stride: u64}(output: [..] u8, input: [..] const u8, count, planeSamples: u64, wire: [..] u8, layout: *const Layout)
{
    if not wire.count
    {
        decodeDoubleSamples!{Stride}(output[until ((count - 1) * Stride + 1) * 4], input[until count * 8], count, layout.scale, layout.zero)
        return
    }

    for var first = 0_u64; first < count; first += DoubleBlockSamples
    {
        let span = Math.min(DoubleBlockSamples, count - first)
        unshuffleTile(wire, input[first to], span, planeSamples, 8)
        decodeDoubleSamples!{Stride}(output[first * Stride * 4 to][until ((span - 1) * Stride + 1) * 4], wire[until span * 8], span, layout.scale, layout.zero)
    }
}

internal func readTileTable(buffer: [..] const u8, layout: *const Layout)->[..] const u8 fail
    where result from buffer
{
    if layout.tile.dataBytes > buffer.count - layout.offset
    {
        fail InvalidFormatError{"FITS compressed image table is truncated"}
    }

    return buffer[layout.offset until layout.offset + layout.tile.dataBytes]
}

private func unpackGzipTile(output: [..] u8, encoded: [..] const u8) fail
{
    var codec: Compress.Gzip
    let actual = try codec.decompressInto(output, encoded)
    if actual != output.count
    {
        fail InvalidFormatError{"FITS gzip tile does not match the declared tile dimensions"}
    }
}

// Early writers stored the integers of a tile as 32-bit words, whatever the depth of the image.
private func unpackGzipIntegers(output: [..] u8, bytesPerSample: u64, encoded: [..] const u8, words: [..] u8) fail
{
    var codec: Compress.Gzip
    let actual = try codec.decompressInto(words, encoded)
    if actual == output.count
    {
        Slice.copy(output, words[until actual])
        return
    }

    if actual != words.count
    {
        fail InvalidFormatError{"FITS gzip tile does not match the declared tile dimensions"}
    }

    for sample in words.count / 4
    {
        Slice.copy(output[sample * bytesPerSample to][until bytesPerSample], words[(sample + 1) * 4 - bytesPerSample to][until bytesPerSample])
    }
}

// What the tiles of a compressed image have in common.
private struct TileGrid
{
    width, height, planes: u64
    bytesPerSample:        u64
    outputBytes:           u64     // Bytes from a pixel of a row of the target to the next one.
    rowBytes:              u64
    across, down, layers:  u64     // Tiles along each axis.
    quantized:             bool
    quantizedFloats:       bool     // The tiles of measurements become floats at once.
    shuffled:              bool     // The bytes of the samples are in planes.
    doubleTiles:           bool     // The samples of 64 bits become floats, with the planes beside each other.
    nativeWords:           bool
}

private impl TileGrid
{
    func create(layout: *const Layout, nativeWords, doubleTiles: bool)->TileGrid
    {
        var result: #returntype
        let tiles = ref layout.tile
        result.width           = cast(u64, layout.width)
        result.height          = cast(u64, layout.height)
        result.planes          = cast(u64, layout.planes)
        result.bytesPerSample  = cast(u64, Math.abs(layout.bitpix) / 8)
        result.quantized       = tiles.quantized.mode != .None
        result.quantizedFloats = result.quantized and result.planes == 1
        result.shuffled        = not result.quantized and tiles.compression == .ShuffledGzip and result.bytesPerSample > 1
        result.outputBytes     = doubleTiles ? result.planes * 4 : result.quantizedFloats ? 4 : result.bytesPerSample
        result.rowBytes        = result.width * result.outputBytes
        result.across          = 1 + (result.width - 1) / tiles.size[0]
        result.down            = 1 + (result.height - 1) / tiles.size[1]
        result.layers          = 1 + (result.planes - 1) / tiles.size[2]
        result.doubleTiles     = doubleTiles
        result.nativeWords     = nativeWords
        return result
    }

    // Returns the place of the tile `row` of the table.
    mtd const place(layout: *const Layout, row: u64)->TilePlace
    {
        let step = layout.tile.size
        let tilesPerLayer = .across * .down
        var result: #returntype
        result.x = (row % .across) * step[0]
        result.y = ((row / .across) % .down) * step[1]
        result.z = (row / tilesPerLayer) * step[2]
        result.w = Math.min(step[0], .width - result.x)
        result.h = Math.min(step[1], .height - result.y)
        result.d = Math.min(step[2], .planes - result.z)
        return result
    }

    // Returns the bytes of the samples of a tile, once they are in the type of the target.
    mtd const tileBytes(place: TilePlace)->u64 => place.w * place.h * place.d * (.quantizedFloats ? 4_u64 : .bytesPerSample)
}

// The first sample of a tile, and its size.
private struct TilePlace
{
    x, y, z: u64
    w, h, d: u64
}

// The memory that the tiles of one worker use again.
private struct TileScratch
{
    samples, reordered, integers, doubles: Array!{u8}
    hcompress: HCompressDecoder
}

// Returns the first `count` bytes of a buffer, which grows when it is too short.
#[Swag.Inline]
private func scratchBytes(buffer: *Array!{u8}, count: u64)->[..] u8
    where ends buffer
    where result from buffer
{
    if buffer.count < count
    {
        buffer.resize(count)
    }

    return buffer.toSlice()[until count]
}

// Decompresses the tile `row` in `decoded`, which has its exact size. The bytes of shuffled samples stay in planes.
private func decodeTileSamples(decoded: [..] u8, scratch: *TileScratch, data: [..] const u8, layout: *const Layout, grid: *const TileGrid, row: u64) fail
    where ends scratch
{
    let tiles          = ref layout.tile
    let place          = grid.place(layout, row)
    let w              = place.w
    let h              = place.h
    let sampleCount    = w * h * place.d
    let bytesPerSample = grid.bytesPerSample
    let encoded        = try compressedTile(data, tiles, tiles.payload, row, grid.quantized)
    if grid.quantized and encoded.count
    {
        let entry = data[row * tiles.rowSize until (row + 1) * tiles.rowSize]
        if tiles.compression == .ShuffledGzip
        {
            let planes = scratchBytes(ref scratch.reordered, sampleCount * 4)
            try unpackGzipTile(planes, encoded)
        }

        let integers = scratchBytes(ref scratch.integers, sampleCount * 4)
        switch tiles.compression
        {
        case .Rice:         try decodeRice(integers, encoded, 32, tiles)
        case .HCompress:    try decodeHCompress(ref scratch.hcompress, integers, w, h, encoded, 4, tiles.hSmooth)
        case .Plio:         try decodePlio(integers, sampleCount, encoded, 4, false, false)
        case .ShuffledGzip: unshuffleTile(integers, scratch.reordered.toSlice(), sampleCount, sampleCount, 4)
        default:            try unpackGzipTile(integers, encoded)
        }

        try reconstructQuantized(decoded, integers, entry, row, layout, grid.quantizedFloats)
        return
    }

    if not grid.quantized
    {
        switch tiles.compression
        {
        case .Rice:
            try decodeRice(decoded, encoded, layout.bitpix, tiles, grid.nativeWords)
            return

        case .HCompress:
            try decodeHCompress(ref scratch.hcompress, decoded[until w * h * bytesPerSample], w, h, encoded, bytesPerSample, tiles.hSmooth)
            return

        case .Plio:
            try decodePlio(decoded, sampleCount, encoded, bytesPerSample, tiles.plioUnsigned, grid.nativeWords, nativePlioFloats(layout))
            return

        default:
            break
        }
    }

    var packet = encoded
    if not packet.count
    {
        if not tiles.quantized.gzip.descriptorBytes
        {
            fail InvalidFormatError{"FITS quantized tile has no pixel data"}
        }

        packet = try compressedTile(data, tiles, tiles.quantized.gzip, row)
    }

    if grid.quantizedFloats and bytesPerSample == 8
    {
        let raw = scratchBytes(ref scratch.integers, sampleCount * 8)
        try unpackGzipTile(raw, packet)
        decodeDoubleSamples!{1}(decoded, raw, sampleCount, 1, 0)
    }
    else if tiles.compression == .Gzip and not grid.quantized and bytesPerSample < 4
    {
        let words = scratchBytes(ref scratch.integers, sampleCount * 4)
        try unpackGzipIntegers(decoded, bytesPerSample, packet, words)
    }
    else
    {
        try unpackGzipTile(decoded, packet)
        if grid.quantizedFloats and not BIG_ENDIAN
        {
            Dpx.swapSampleBytes!{32}(decoded, decoded, sampleCount)
        }
    }
}

// Decompresses the tile `row` in `output`, which has its exact size, with the bytes of its samples in order.
private func decodeWholeTile(output: [..] u8, samples: *Array!{u8}, scratch: *TileScratch, data: [..] const u8, layout: *const Layout, grid: *const TileGrid, row: u64) fail
    where ends samples
    where ends scratch
{
    if not grid.shuffled
    {
        try decodeTileSamples(output, scratch, data, layout, grid, row)
        return
    }

    let planes = scratchBytes(samples, output.count)
    try decodeTileSamples(planes, scratch, data, layout, grid, row)
    let count = output.count / grid.bytesPerSample
    unshuffleTile(output, planes, count, count, grid.bytesPerSample)
}

// Converts the samples of 64 bits of a tile to floats. `rows` has all its rows when they follow each other, and one of them otherwise.
private func storeDoubles!{Stride: u64}(rows: [..] u8, samples: [..] const u8, place: TilePlace, first, count: u64, wire: [..] u8, layout: *const Layout)
{
    let planeSamples = place.w * place.h
    let sampleStep   = wire.count ? 1_u64 : 8
    for plane in place.d
    {
        let source = samples[(plane * planeSamples + first) * sampleStep to]
        decodeDoubleSpan!{Stride}(rows[(place.z + plane) * 4 to], source, count, planeSamples * place.d, wire, layout)
    }
}

// Decodes the tiles from `firstRow` on, each of which fills the width of the target. `bands` has their rows.
private func decodeBands(bands: [..] u8, data: [..] const u8, layout: *const Layout, grid: *const TileGrid, firstRow: u64) fail
{
    var samples, wire: Array!{u8}
    var scratch:       TileScratch
    let tiles = Swag.partsOf(bands, grid.rowBytes * layout.tile.size[1])
    for index in tiles.count()
    {
        let row    = firstRow + index
        let output = tiles[index]
        if not grid.doubleTiles
        {
            try decodeWholeTile(output, ref samples, ref scratch, data, layout, grid, row)
            continue
        }

        let place   = grid.place(layout, row)
        let count   = place.w * place.h
        let decoded = scratchBytes(ref samples, grid.tileBytes(place))
        try decodeTileSamples(decoded, ref scratch, data, layout, grid, row)
        let words = scratchBytes(ref wire, grid.shuffled ? Math.min(DoubleBlockSamples, count) * 8 : 0)
        if grid.planes == 1
        {
            storeDoubles!{1}(output, decoded, place, 0, count, words, layout)
        }
        else
        {
            storeDoubles!{3}(output, decoded, place, 0, count, words, layout)
        }
    }
}

// Decodes a run of the tiles of a layer that has several of them beside each other.
private func decodeTileRun(run: Swag.TileRun!{u8}, data: [..] const u8, layout: *const Layout, grid: *const TileGrid, firstRow: u64) fail
{
    var samples, planes, wire: Array!{u8}
    var scratch: TileScratch
    for index in run.count()
    {
        let tile    = run[index]
        let row     = firstRow + run.first() + index
        let place   = grid.place(layout, row)
        let decoded = scratchBytes(ref samples, grid.tileBytes(place))
        if not grid.doubleTiles
        {
            try decodeWholeTile(decoded, ref planes, ref scratch, data, layout, grid, row)
            let source = Swag.partsOf(decoded, tile.width())
            for line in tile.count()
            {
                Slice.copy(tile[line], source[line])
            }

            continue
        }

        try decodeTileSamples(decoded, ref scratch, data, layout, grid, row)
        let words = scratchBytes(ref wire, grid.shuffled ? Math.min(DoubleBlockSamples, place.w) * 8 : 0)
        for line in tile.count()
        {
            if grid.planes == 1
            {
                storeDoubles!{1}(tile[line], decoded, place, line * place.w, place.w, words, layout)
            }
            else
            {
                storeDoubles!{3}(tile[line], decoded, place, line * place.w, place.w, words, layout)
            }
        }
    }
}

// Decodes tiles that have samples in several planes, which `raster` keeps one after another.
private func decodeCubes(raster: [..] u8, data: [..] const u8, layout: *const Layout, grid: *const TileGrid) fail
{
    var samples, planes: Array!{u8}
    var scratch:         TileScratch
    let planeBytes = grid.rowBytes * grid.height
    for row in grid.across * grid.down * grid.layers
    {
        let place   = grid.place(layout, row)
        let decoded = scratchBytes(ref samples, grid.tileBytes(place))
        try decodeWholeTile(decoded, ref planes, ref scratch, data, layout, grid, row)
        let lineBytes = place.w * grid.outputBytes
        let first     = place.z * planeBytes + place.y * grid.rowBytes + place.x * grid.outputBytes
        for plane in place.d
        {
            for line in place.h
            {
                Slice.copy(raster[first + plane * planeBytes + line * grid.rowBytes to][until lineBytes],
                           decoded[(plane * place.h + line) * lineBytes to][until lineBytes])
            }
        }
    }
}

// Decodes the tiles of a layer, whose rows `target` has. Errors are raised in the order of the tiles.
private func decodeLayer(target: [..] u8, data: [..] const u8, layout: *const Layout, grid: *const TileGrid, layer, jobs: u64) fail
    where lends target
{
    let step     = layout.tile.size
    let firstRow = layer * grid.across * grid.down
    var errors: [MaxTileWorkers] Swag.Error
    let failures = Swag.partsOf(errors[0 to], 1)
    let shared   = {data: data, layout: layout, grid: deref grid, firstRow: firstRow}
    if grid.across == 1
    {
        if jobs < 2
        {
            try decodeBands(target, data, layout, grid, firstRow)
            return
        }

        let lanes = Swag.lanesOf(target, grid.rowBytes * step[1], jobs)
        parallel for |const lanes, const shared, failures| index in lanes.count()
        {
            catch decodeBands(lanes[index], shared.data, shared.layout, ref shared.grid, shared.firstRow + lanes.firstRow(index)) as e
            {
                failures[index][0].capture(e)
            }
        }
    }
    else
    {
        let height = cast(u32, Math.min(step[1], grid.height))
        let tiles  = Swag.tilesOf(target, grid.rowBytes, cast(u32, step[0] * grid.outputBytes), height)
        let runs   = tiles.runs(jobs)
        if jobs < 2
        {
            try decodeTileRun(runs[0], data, layout, grid, firstRow)
            return
        }

        parallel for |const runs, const shared, failures| index in runs.count()
        {
            catch decodeTileRun(runs[index], shared.data, shared.layout, ref shared.grid, shared.firstRow) as e
            {
                failures[index][0].capture(e)
            }
        }
    }

    for index in jobs
    {
        try errors[index].raise()
    }
}

private const MaxTileWorkers = 4_u32

internal func decodeTiles(raster: [..] u8, data: [..] const u8, layout: *const Layout, nativeWords = false, doubleTiles = false) fail
    where lends raster
{
    const MinEncodedBytes = 512_u64 * 1024
    const MinRasterBytes  = 4_u64 * 1024 * 1024
    const MinHRasterBytes = 1_u64 * 1024 * 1024

    // Includes 64-bit coefficients, one inverse level, the trees and the tile raster.
    const MaxHTileSamples = 64_u64 * 1024

    // The inflated, shuffled and quantized tile buffers each fit this bound.
    const MaxTileBytes = 1024_u64 * 1024
    let tiles       = ref layout.tile
    let step        = tiles.size
    let planes      = cast(u64, layout.planes)
    let grid        = TileGrid.create(layout, nativeWords, doubleTiles)
    let allocator   = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    let bytes       = cast(u64, Math.abs(layout.bitpix) / 8)
    let tileSamples = step[0] * step[1] * step[2]
    let rasterBytes = layout.samples * planes * bytes
    let hcompress   = tiles.compression == .HCompress
    let gzip        = tiles.compression == .Gzip or tiles.compression == .ShuffledGzip
    let eligible    = hcompress ? rasterBytes >= MinHRasterBytes and tileSamples <= MaxHTileSamples :
                      gzip and rasterBytes >= MinRasterBytes and tileSamples * bytes <= MaxTileBytes
    if not doubleTiles and planes > 1 and step[2] > 1
    {
        try decodeCubes(raster, data, layout, ref grid)
        return
    }

    // Each layer has a job for each worker, so that few layers with many tiles use them all.
    let perLayer = grid.across * grid.down
    var jobs     = 1_u64
    if eligible and
       perLayer >= 2 and
       data.count >= MinEncodedBytes and
       allocator and
       Swag.kindOf(allocator) == defaultAllocator and
       not Swag.jit()
    {
        jobs = Math.min(perLayer, cast(u64, Math.clamp(Swag.workerCount(), 1, MaxTileWorkers)))
    }

    for layer in grid.layers
    {
        // The planes of measurements that become floats are beside each other, and the others are one after another.
        let target = doubleTiles or planes == 1 ? raster : raster[layer * grid.rowBytes * grid.height to][until grid.rowBytes * grid.height]
        try decodeLayer(target, data, layout, ref grid, layer, jobs)
    }
}

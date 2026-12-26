//! Format: FITS tiled image data in a binary table.
//! Role: Bounds tile heap references, decompresses tiles and restores the raw image sample order.

#global namespace Fits

using Swag, Core, Core.Errors

private func compressedTile(table: [..] const u8, layout: *const TiledLayout, entry: TileReference, row: u64, allowEmpty = false)->[..] const u8 fail
{
    let address = table.buffer + row * layout.rowSize + entry.column
    var length, start: u64
    if entry.descriptorBytes == 8
    {
        let words = cast([*] const u32, address)
        length = Math.bigEndianToNative(words[0])
        start  = Math.bigEndianToNative(words[1])
        if length > S32.Max or start > S32.Max
        {
            fail InvalidFormatError{"FITS tile descriptor fields must be nonnegative"}
        }
    }
    else
    {
        let words = cast([*] const u64, address)
        length = Math.bigEndianToNative(words[0])
        start  = Math.bigEndianToNative(words[1])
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

private func unshuffleTile(output, input: [*] u8, count, planeSamples, bytesPerSample: u64)
{
    using Math.Simd
    var pixel: u64
    if bytesPerSample == 2
    {
        let second = input + planeSamples
        while count - pixel >= 16
        {
            let firstBytes  = load(input + pixel)
            let secondBytes = load(second + pixel)
            let target      = output + pixel * 2
            store(target, interleaveLow(firstBytes, secondBytes))
            store(target + 16, interleaveHigh(firstBytes, secondBytes))
            pixel += 16
        }
    }
    else if bytesPerSample == 4
    {
        let second = input + planeSamples
        let third  = second + planeSamples
        let fourth = third + planeSamples
        while count - pixel >= 16
        {
            PackedPixel.storeQuads16(Swag.makeSlice(output + pixel * 4, 64), load(input + pixel), load(second + pixel), load(third + pixel), load(fourth + pixel))
            pixel += 16
        }
    }
    else if bytesPerSample == 8
    {
        let second  = input + planeSamples
        let third   = second + planeSamples
        let fourth  = third + planeSamples
        let fifth   = fourth + planeSamples
        let sixth   = fifth + planeSamples
        let seventh = sixth + planeSamples
        let eighth  = seventh + planeSamples
        while count - pixel >= 16
        {
            let firstBytes   = load(input + pixel)
            let secondBytes  = load(second + pixel)
            let thirdBytes   = load(third + pixel)
            let fourthBytes  = load(fourth + pixel)
            let fifthBytes   = load(fifth + pixel)
            let sixthBytes   = load(sixth + pixel)
            let seventhBytes = load(seventh + pixel)
            let eighthBytes  = load(eighth + pixel)
            let target       = output + pixel * 8
            PackedPixel.storeQuads!{U16x8, U32x4}(Swag.makeSlice(target, 64), interleaveLow(firstBytes, secondBytes), interleaveLow(thirdBytes, fourthBytes),
                                                  interleaveLow(fifthBytes, sixthBytes), interleaveLow(seventhBytes, eighthBytes))
            PackedPixel.storeQuads!{U16x8, U32x4}(Swag.makeSlice(target + 64, 64), interleaveHigh(firstBytes, secondBytes), interleaveHigh(thirdBytes, fourthBytes),
                                                  interleaveHigh(fifthBytes, sixthBytes), interleaveHigh(seventhBytes, eighthBytes))
            pixel += 16
        }
    }

    for byte in bytesPerSample
    {
        let plane = input + byte * planeSamples
        for index in pixel until count
        {
            output[index * bytesPerSample + byte] = plane[index]
        }
    }
}

private const DoubleBlockSamples = 512_u64

private func decodeDoubleSpan!{Stride: u64}(output, input: [*] u8, count, planeSamples: u64, wire: maybe [*] u8, layout: *const Layout)
{
    if not wire
    {
        decodeDoubleSamples!{Stride}(Swag.makeSlice(output, ((count - 1) * Stride + 1) * 4), Swag.makeSlice(input, count * 8), count, layout.scale, layout.zero)
        return
    }

    for var first = 0_u64; first < count; first += DoubleBlockSamples
    {
        let span = Math.min(DoubleBlockSamples, count - first)
        unshuffleTile(wire, input + first, span, planeSamples, 8)
        decodeDoubleSamples!{Stride}(Swag.makeSlice(output + first * Stride * 4, ((span - 1) * Stride + 1) * 4), Swag.makeSlice(wire, span * 8), span, layout.scale, layout.zero)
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

private func unpackGzipTile(codec: *Compress.Gzip, output: [*] u8, count: u64, encoded: [..] const u8) fail
{
    let actual = try codec.decompressInto(Swag.makeSlice(output, count), encoded)
    if actual != count
    {
        fail InvalidFormatError{"FITS gzip tile does not match the declared tile dimensions"}
    }
}

// Early writers stored the integers of a tile as 32-bit words, whatever the depth of the image.
private func unpackGzipIntegers(codec: *Compress.Gzip, output: [*] u8, count, bytesPerSample: u64, encoded: [..] const u8, wide: *Array!{u8}) fail
{
    wide.reserve(count * 4)
    let words  = wide.storage()
    let actual = try codec.decompressInto(Swag.makeSlice(words, count * 4), encoded)
    if actual == count * bytesPerSample
    {
        Memory.copy(output, words, actual)
        return
    }

    if actual != count * 4
    {
        fail InvalidFormatError{"FITS gzip tile does not match the declared tile dimensions"}
    }

    for sample in count
    {
        Memory.copy(output + sample * bytesPerSample, words + (sample + 1) * 4 - bytesPerSample, bytesPerSample)
    }
}

private func decodeDoubleTile!{Stride: u64}(output, decoded: [*] u8, w, h, d: u64, wire: maybe [*] u8, layout: *const Layout)
{
    let width            = cast(u64, layout.width)
    let tilePlaneSamples = w * h
    let sampleCount      = tilePlaneSamples * d
    let sampleStep       = wire ? 1_u64 : 8
    for plane in d
    {
        let pixels  = output + plane * 4
        let samples = decoded + plane * tilePlaneSamples * sampleStep
        if w == width
        {
            decodeDoubleSpan!{Stride}(pixels, samples, tilePlaneSamples, sampleCount, wire, layout)
        }
        else
        {
            let tileRow  = w * sampleStep
            let rowBytes = width * Stride * 4
            for line in h
            {
                decodeDoubleSpan!{Stride}(pixels + line * rowBytes, samples + line * tileRow, w, sampleCount, wire, layout)
            }
        }
    }
}

private func decodeTileRange(target: [*] u8, data: [..] const u8, layout: *const Layout, nativeWords, doubleTiles: bool, first, end: u64) fail
{
    let tiles           = ref layout.tile
    let width           = cast(u64, layout.width)
    let height          = cast(u64, layout.height)
    let planes          = cast(u64, layout.planes)
    let bytesPerSample  = cast(u64, Math.abs(layout.bitpix) / 8)
    let plioFloats      = nativePlioFloats(layout)
    let quantized       = tiles.quantized.mode != .None
    let shuffled        = not quantized and tiles.compression == .ShuffledGzip and bytesPerSample > 1
    let quantizedFloats = quantized and planes == 1
    let outputBytes     = doubleTiles ? planes * 4 : quantizedFloats ? 4 : bytesPerSample
    let rowBytes        = width * outputBytes
    let planeBytes      = rowBytes * height
    var scratch, reordered, storedIntegers, doubleWords, fallbackWords: Array!{u8}
    var gzip:      Compress.Gzip
    var hcompress: HCompressDecoder
    let step            = tiles.size
    let across          = 1 + (width - 1) / step[0]
    let down            = 1 + (height - 1) / step[1]
    let tilesPerLayer   = across * down
    for row in first until end
    {
        let z       = (row / tilesPerLayer) * step[2]
        let d       = Math.min(step[2], planes - z)
        let y       = ((row / across) % down) * step[1]
        let h       = Math.min(step[1], height - y)
        let x       = (row % across) * step[0]
        let w       = Math.min(step[0], width - x)
        let encoded = try compressedTile(data, tiles, tiles.payload, row, quantized)

        let sampleCount  = w * h * d
        let decodedBytes = sampleCount * bytesPerSample
        let output       = target + (doubleTiles ? z * 4 : z * planeBytes) + y * rowBytes + x * outputBytes
        let contiguous   = not doubleTiles and w == width and (d == 1 or h == height)
        var decoded      = output
        if not contiguous or shuffled
        {
            scratch.reserve(quantizedFloats ? sampleCount * 4 : decodedBytes)
            decoded = scratch.storage()
        }

        if quantized and encoded.count
        {
            storedIntegers.reserve(sampleCount * 4)
            var integers = storedIntegers.storage()
            if tiles.compression == .Rice
            {
                try decodeRice(Swag.makeSlice(integers, sampleCount * 4), encoded, 32, tiles)
            }
            else if tiles.compression == .HCompress
            {
                try decodeHCompress(ref hcompress, Swag.makeSlice(integers, sampleCount * 4), w, h, encoded, 4, tiles.hSmooth)
            }
            else if tiles.compression == .Plio
            {
                try decodePlio(Swag.makeSlice(integers, sampleCount * 4), sampleCount, encoded, 4, false, false)
            }
            else
            {
                try unpackGzipTile(ref gzip, integers, sampleCount * 4, encoded)
                if tiles.compression == .ShuffledGzip
                {
                    reordered.reserve(sampleCount * 4)
                    unshuffleTile(reordered.storage(), integers, sampleCount, sampleCount, 4)
                    integers = reordered.storage()
                }
            }

            let entry = data[row * tiles.rowSize until (row + 1) * tiles.rowSize]
            try reconstructQuantized(Swag.makeSlice(decoded, sampleCount * (quantizedFloats ? 4 : bytesPerSample)), Swag.makeSlice(integers, sampleCount * 4), entry, row, layout, quantizedFloats)
        }
        else if tiles.compression == .Rice and not quantized
        {
            try decodeRice(Swag.makeSlice(decoded, sampleCount * bytesPerSample), encoded, layout.bitpix, tiles, nativeWords)
        }
        else if tiles.compression == .HCompress and not quantized
        {
            try decodeHCompress(ref hcompress, Swag.makeSlice(decoded, w * h * bytesPerSample), w, h, encoded, bytesPerSample, tiles.hSmooth)
        }
        else if tiles.compression == .Plio and not quantized
        {
            try decodePlio(Swag.makeSlice(decoded, decodedBytes), sampleCount, encoded, bytesPerSample, tiles.plioUnsigned, nativeWords, plioFloats)
        }
        else
        {
            var packet = encoded
            if not packet.count
            {
                if not tiles.quantized.gzip.descriptorBytes
                {
                    fail InvalidFormatError{"FITS quantized tile has no pixel data"}
                }

                packet = try compressedTile(data, tiles, tiles.quantized.gzip, row)
            }

            if quantizedFloats and bytesPerSample == 8
            {
                fallbackWords.reserve(decodedBytes)
                let raw = fallbackWords.storage()
                try unpackGzipTile(ref gzip, raw, decodedBytes, packet)
                decodeDoubleSamples!{1}(Swag.makeSlice(decoded, sampleCount * 4), Swag.makeSlice(raw, decodedBytes), sampleCount, 1, 0)
            }
            else if tiles.compression == .Gzip and not quantized and bytesPerSample < 4
            {
                try unpackGzipIntegers(ref gzip, decoded, sampleCount, bytesPerSample, packet, ref storedIntegers)
            }
            else
            {
                try unpackGzipTile(ref gzip, decoded, decodedBytes, packet)
                if quantizedFloats and not BIG_ENDIAN
                {
                    Dpx.swapSampleBytes!{32}(Swag.makeSlice(decoded, sampleCount * 4), Swag.makeSlice(decoded, sampleCount * 4), sampleCount)
                }
            }
        }

        if shuffled and not doubleTiles
        {
            if contiguous
            {
                unshuffleTile(output, decoded, sampleCount, sampleCount, bytesPerSample)
            }
            else
            {
                reordered.reserve(decodedBytes)
                unshuffleTile(reordered.storage(), decoded, sampleCount, sampleCount, bytesPerSample)
                decoded = reordered.storage()
            }
        }

        if doubleTiles
        {
            var wire: maybe [*] u8
            if shuffled
            {
                doubleWords.reserve(Math.min(DoubleBlockSamples, w * h) * 8)
                wire = doubleWords.storage()
            }

            if planes == 1
            {
                decodeDoubleTile!{1}(output, decoded, w, h, d, wire, layout)
            }
            else
            {
                decodeDoubleTile!{3}(output, decoded, w, h, d, wire, layout)
            }
        }
        else if not contiguous
        {
            let tileRow = w * outputBytes
            for plane in d
            {
                let top = output + plane * planeBytes
                for line in h
                {
                    Memory.copy(top + line * rowBytes, decoded, tileRow)
                    decoded += tileRow
                }
            }
        }
    }
}

internal func decodeTiles(raster: [..] u8, data: [..] const u8, layout: *const Layout, nativeWords = false, doubleTiles = false) fail
    where lends raster
{
    let target = raster.buffer
    const MaxWorkers      = 4_u32
    const MinEncodedBytes = 512_u64 * 1024
    const MinRasterBytes  = 4_u64 * 1024 * 1024
    const MinHRasterBytes = 1_u64 * 1024 * 1024

    // Includes 64-bit coefficients, one inverse level, the trees and the tile raster.
    const MaxHTileSamples = 64_u64 * 1024

    // The inflated, shuffled and quantized tile buffers each fit this bound.
    const MaxTileBytes = 1024_u64 * 1024
    let tiles       = ref layout.tile
    let step        = tiles.size
    let width       = cast(u64, layout.width)
    let height      = cast(u64, layout.height)
    let planes      = cast(u64, layout.planes)
    let across      = 1 + (width - 1) / step[0]
    let rows        = 1 + (height - 1) / step[1]
    let layers      = 1 + (planes - 1) / step[2]
    let count       = across * rows * layers
    let allocator   = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    let bytes       = cast(u64, Math.abs(layout.bitpix) / 8)
    let tileSamples = step[0] * step[1] * step[2]
    let rasterBytes = layout.samples * planes * bytes
    let hcompress   = tiles.compression == .HCompress
    let gzip        = tiles.compression == .Gzip or tiles.compression == .ShuffledGzip
    let eligible    = hcompress ? rasterBytes >= MinHRasterBytes and tileSamples <= MaxHTileSamples :
                      gzip and rasterBytes >= MinRasterBytes and tileSamples * bytes <= MaxTileBytes
    if eligible and
       count >= 2 and
       data.count >= MinEncodedBytes and
       allocator and
       Swag.kindOf(allocator) == defaultAllocator and
       not Swag.jit()
    {
        let jobs = Math.min(count, cast(u64, Math.min(Swag.workerCount(), MaxWorkers)))
        if jobs >= 2
        {
            var errors: [MaxWorkers] Swag.Error
            let failure = cast([*] Swag.Error, errors)
            parallel for |target, data, layout, count, jobs, failure, doubleTiles| index in jobs
            {
                let first = index * count / jobs
                let end   = (index + 1) * count / jobs
                catch decodeTileRange(target, data, layout, false, doubleTiles, first, end) as e
                {
                    failure[index].capture(e)
                }
            }

            // Raise errors in tile order after all workers have finished writing.
            for index in jobs
            {
                try errors[index].raise()
            }

            return
        }
    }

    try decodeTileRange(target, data, layout, nativeWords, doubleTiles, 0, count)
}

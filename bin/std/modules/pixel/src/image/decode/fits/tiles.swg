//! Format: FITS tiled image data in a binary table.
//! Role: Bounds tile heap references, decompresses tiles and restores the raw image sample order.

#global namespace Fits

using Swag, Core, Core.Errors

private func compressedTile(table: const [..] u8, layout: const *TiledLayout, entry: TileReference, row: u64, allowEmpty = false)->const [..] u8 fail
{
    let address = table.buffer + row * layout.rowSize + entry.column
    var length, start: u64
    if entry.descriptorBytes == 8
    {
        let words = cast(const [*] u32, address)
        length = Math.bigEndianToNative(words[0])
        start  = Math.bigEndianToNative(words[1])
        if length > S32.Max or start > S32.Max
        {
            fail InvalidFormatError{"FITS tile descriptor fields must be nonnegative"}
        }
    }
    else
    {
        let words = cast(const [*] u64, address)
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

    let heapSize = table.count - layout.heap
    if not length or start > heapSize or length > heapSize - start
    {
        fail InvalidFormatError{"FITS compressed tile exceeds the table heap"}
    }

    let offset = layout.heap + start
    return table[offset until offset + length]
}

private func unshuffleTile(output, input: [*] u8, count, bytesPerSample: u64)
{
    using Math.Simd
    var pixel: u64
    if bytesPerSample == 2
    {
        let second = input + count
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
        let second = input + count
        let third  = second + count
        let fourth = third + count
        while count - pixel >= 16
        {
            PackedPixel.storeQuads16(output + pixel * 4, load(input + pixel), load(second + pixel), load(third + pixel), load(fourth + pixel))
            pixel += 16
        }
    }

    for byte in bytesPerSample
    {
        let plane = input + byte * count
        for index in pixel until count
        {
            output[index * bytesPerSample + byte] = plane[index]
        }
    }
}

internal func readTileTable(buffer: const [..] u8, layout: const *Layout)->const [..] u8 fail
{
    if layout.tile.dataBytes > buffer.count - layout.offset
    {
        fail InvalidFormatError{"FITS compressed image table is truncated"}
    }

    return buffer[layout.offset until layout.offset + layout.tile.dataBytes]
}

private func unpackGzipTile(codec: *Compress.Gzip, output: [*] u8, count: u64, encoded: const [..] u8) fail
{
    let actual = try codec.decompressInto(Swag.makeSlice(output, count), encoded)
    if actual != count
    {
        fail InvalidFormatError{"FITS gzip tile does not match the declared tile dimensions"}
    }
}

internal func decodeTiles(target: [*] u8, data: const [..] u8, layout: const *Layout, riceWords = false) fail
{
    let tiles          = &layout.tile
    let width          = cast(u64, layout.width)
    let height         = cast(u64, layout.height)
    let planes         = cast(u64, layout.planes)
    let bytesPerSample = cast(u64, Math.abs(layout.bitpix) / 8)
    let quantized      = tiles.quantized.mode != .None
    let shuffled       = not quantized and tiles.compression == .ShuffledGzip and bytesPerSample > 1
    let rowBytes       = width * bytesPerSample
    let planeBytes     = rowBytes * height
    var scratch, reordered, storedIntegers: Array!{u8}
    var gzip: Compress.Gzip
    var row:  u64
    let step           = tiles.size
    for layer in 1 + (planes - 1) / step[2]
    {
        let z = layer * step[2]
        let d = Math.min(step[2], planes - z)
        for acrossY in 1 + (height - 1) / step[1]
        {
            let y = acrossY * step[1]
            let h = Math.min(step[1], height - y)
            for acrossX in 1 + (width - 1) / step[0]
            {
                let x       = acrossX * step[0]
                let w       = Math.min(step[0], width - x)
                let encoded = try compressedTile(data, tiles, tiles.payload, row, quantized)

                let sampleCount  = w * h * d
                let decodedBytes = sampleCount * bytesPerSample
                let output       = target + z * planeBytes + y * rowBytes + x * bytesPerSample
                let contiguous   = w == width and (d == 1 or h == height)
                var decoded      = output
                if not contiguous or shuffled
                {
                    scratch.reserve(decodedBytes)
                    decoded = scratch.storage()
                }

                if quantized and encoded.count
                {
                    storedIntegers.reserve(sampleCount * 4)
                    var integers = storedIntegers.storage()
                    if tiles.compression == .Rice
                    {
                        try decodeRice(integers, sampleCount, encoded, 32, tiles)
                    }
                    else
                    {
                        try unpackGzipTile(&gzip, integers, sampleCount * 4, encoded)
                        if tiles.compression == .ShuffledGzip
                        {
                            reordered.reserve(sampleCount * 4)
                            unshuffleTile(reordered.storage(), integers, sampleCount, 4)
                            integers = reordered.storage()
                        }
                    }

                    let entry = data.buffer + row * tiles.rowSize
                    try reconstructQuantized(decoded, integers, sampleCount, entry, row, layout)
                }
                else if tiles.compression == .Rice and not quantized
                {
                    try decodeRice(decoded, sampleCount, encoded, layout.bitpix, tiles, riceWords)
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

                    try unpackGzipTile(&gzip, decoded, decodedBytes, packet)
                }

                row += 1
                if shuffled
                {
                    if contiguous
                    {
                        unshuffleTile(output, decoded, sampleCount, bytesPerSample)
                    }
                    else
                    {
                        reordered.reserve(decodedBytes)
                        unshuffleTile(reordered.storage(), decoded, sampleCount, bytesPerSample)
                        decoded = reordered.storage()
                    }
                }

                if not contiguous
                {
                    let tileRow = w * bytesPerSample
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
    }
}

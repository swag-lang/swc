//! Format: FITS tiled image data in a binary table.
//! Role: Bounds tile heap references, decompresses tiles and restores the raw image sample order.

#global namespace Fits

using Swag, Core, Core.Errors

private func compressedTile(table: const [..] u8, layout: const *TiledLayout, row: u64)->const [..] u8 fail
{
    let address = table.buffer + row * layout.rowSize + layout.column
    var length, start: u64
    if layout.descriptorBytes == 8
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
    for byte in bytesPerSample
    {
        let plane = input + byte * count
        for index in count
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

internal func decodeTiles(target: [*] u8, data: const [..] u8, layout: const *Layout, riceWords = false) fail
{
    let tiles          = &layout.tile
    let width          = cast(u64, layout.width)
    let height         = cast(u64, layout.height)
    let planes         = cast(u64, layout.planes)
    let bytesPerSample = cast(u64, Math.abs(layout.bitpix) / 8)
    let shuffled       = tiles.compression == .ShuffledGzip and bytesPerSample > 1
    let rowBytes       = width * bytesPerSample
    let planeBytes     = rowBytes * height
    var scratch, reordered: Array!{u8}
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
                let encoded = try compressedTile(data, tiles, row)
                row += 1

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

                if tiles.compression == .Rice
                {
                    try decodeRice(decoded, sampleCount, encoded, layout, riceWords)
                }
                else
                {
                    let actual = try gzip.decompressInto(Swag.makeSlice(decoded, decodedBytes), encoded)
                    if actual != decodedBytes
                    {
                        fail InvalidFormatError{"FITS gzip tile does not match the declared tile dimensions"}
                    }
                }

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

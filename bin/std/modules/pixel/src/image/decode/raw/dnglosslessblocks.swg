//! Format: DNG Bayer strips and tiles encoded as independent lossless JPEG images.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct DngLosslessBlocks
{
    ranges:       Array!{ByteRange}
    encodedBytes: u64
    rows:         u32
    tileWidth:    u32
    tilesAcross:  u32
}

internal func readDngLosslessBlocks(reader: const *Reader, offsets, lengths: DngSensorField, rows: u32)->DngLosslessBlocks fail
{
    var result: #returntype
    result.rows = rows
    result.ranges.reserve(offsets.count)
    for index in offsets.count
    {
        let offset = try offsets.readInteger(index)
        let length = try lengths.readInteger(index)
        if offset < reader.headerBytes or not length
        {
            fail InvalidFormatError{"DNG lossless JPEG block has no valid byte range"}
        }

        discard try reader.checkedRange(offset, length)
        result.ranges.add({offset, length})
        result.encodedBytes += length
    }

    return #move result
}

internal func readDngLosslessTiles(reader: const *Reader, sensor: const *DngSensorIfd, offsets, lengths: DngSensorField, layout: const *DngSensorPreview)->DngLosslessBlocks fail
{
    const MaxTiles = 16_384_u32
    let width  = try sensor.integer(322)
    let height = try sensor.integer(323)
    if not width or not height or width > 131_070 or height > 65_535
    {
        fail InvalidFormatError{"DNG lossless JPEG tile dimensions are out of range"}
    }

    let across = 1 + (layout.rawWidth - 1) / width
    let down   = 1 + (layout.rawHeight - 1) / height
    let count  = cast(u64, across) * down
    if count > MaxTiles
    {
        fail UnsupportedFormatError{"DNG sensor preview has too many tiles"}
    }

    if offsets.count != count or lengths.count != count
    {
        fail InvalidFormatError{"DNG sensor tile tables do not cover the image"}
    }

    var result = try readDngLosslessBlocks(reader, offsets, lengths, height)
    result.tileWidth   = width
    result.tilesAcross = across
    return #move result
}

private func decodeDngLosslessTileRange(destination: [..] u16, bytes: const [..] u8, layout: const *DngSensorPreview, first, last: u32) fail
{
    let tiles  = &layout.compressedBlocks
    let width  = tiles.tileWidth
    let height = tiles.rows
    var scratch: Array!{u16}
    scratch.reserve(cast(u64, width) * height)
    scratch.count = cast(u64, width) * height
    let samples = scratch.toSlice()

    for index in first until last
    {
        let input = tiles.ranges[index]
        try decodeDngLosslessJpegInto(samples, bytes[input.offset until input.offset + input.length], layout.bits, width)

        // TIFF tiles include the padded right and bottom edges. Copy only sensor samples.
        let firstRow    = index / tiles.tilesAcross * height
        let firstColumn = index % tiles.tilesAcross * width
        let rows        = Math.min(height, layout.rawHeight - firstRow)
        let columns     = Math.min(width, layout.rawWidth - firstColumn)
        let target      = destination.buffer + cast(u64, firstRow) * layout.rawWidth + firstColumn
        for row in rows
        {
            Memory.copy(target + cast(u64, row) * layout.rawWidth,
                        samples.buffer + cast(u64, row) * width,
                        cast(u64, columns) * 2)
        }
    }
}

private func decodeDngLosslessBlockRange(destination: [..] u16, bytes: const [..] u8, layout: const *DngSensorPreview, first, last: u32) fail
{
    let strips = &layout.compressedBlocks
    if strips.tileWidth
    {
        try decodeDngLosslessTileRange(destination, bytes, layout, first, last)
        return
    }

    for index in first until last
    {
        let firstRow = index * strips.rows
        let lastRow  = firstRow + Math.min(strips.rows, layout.rawHeight - firstRow)
        let output   = destination[cast(u64, firstRow) * layout.rawWidth until cast(u64, lastRow) * layout.rawWidth]
        let input    = strips.ranges[index]
        try decodeDngLosslessJpegInto(output, bytes[input.offset until input.offset + input.length], layout.bits, layout.rawWidth)
    }
}

internal func decodeDngLosslessBlocks(bytes: const [..] u8, layout: const *DngSensorPreview, sampleCount: u64)->Array!{u16} fail
{
    let blocks = &layout.compressedBlocks
    let count  = cast(u32, blocks.ranges.count)
    if count == 1 and blocks.tileWidth == layout.rawWidth and blocks.rows == layout.rawHeight
    {
        let input = blocks.ranges[0]
        return try decodeDngLosslessJpeg(bytes[input.offset until input.offset + input.length], sampleCount, layout.bits, layout.rawWidth)
    }

    var result: #returntype
    result.reserve(sampleCount)
    result.count = sampleCount
    let destination = result.toSlice()

    // Each block resets JPEG prediction and writes a disjoint part of the final sample buffer.
    // Share substantial decodes across at most four tasks. The calling thread can join a task.
    let lanes = sampleCount >= 1_000_000 ? Math.min(count, Math.min(4_u32, Swag.workerCount())) : 1_u32
    if lanes < 2
    {
        try decodeDngLosslessBlockRange(destination, bytes, layout, 0, count)
        return #move result
    }

    let chunk = (count + lanes - 1) / lanes
    var group: Swag.TaskGroup
    for lane in (count + chunk - 1) / chunk
    {
        let first = lane * chunk
        let last  = Math.min(count, first + chunk)
        group.spawn(func|destination, bytes, layout, first, last|() fail
        {
            try decodeDngLosslessBlockRange(destination, bytes, layout, first, last)
        })
    }

    try group.join()
    return #move result
}

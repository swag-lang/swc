//! Format: DNG Bayer tiles and independent lossless JPEG strips.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct DngSensorBlocks
{
    ranges:       Array!{ByteRange}
    encodedBytes: u64
    rows:         u32
    tileWidth:    u32
    tilesAcross:  u32
    tileRowBytes: u64
}

internal func readDngSensorBlocks(reader: const *Reader, offsets, lengths: DngSensorField, rows: u32, minimumBytes: u64 = 1)->DngSensorBlocks fail
{
    var result: #returntype
    result.rows = rows
    result.ranges.reserve(offsets.count)
    for index in offsets.count
    {
        let offset = try offsets.readInteger(index)
        let length = try lengths.readInteger(index)
        if offset < reader.headerBytes or length < minimumBytes
        {
            fail InvalidFormatError{"DNG sensor block does not cover its declared samples"}
        }

        discard try reader.checkedRange(offset, length)
        result.ranges.add({offset, length})
        result.encodedBytes += length
    }

    return #move result
}

internal func readDngSensorTiles(reader: const *Reader, sensor: const *DngSensorIfd, offsets, lengths: DngSensorField, layout: const *DngSensorPreview)->DngSensorBlocks fail
{
    const MaxTiles = 16_384_u32
    let width  = try sensor.integer(322)
    let height = try sensor.integer(323)
    if not width or not height or (layout.compression == 7 and (width > 131_070 or height > 65_535))
    {
        fail InvalidFormatError{"DNG sensor tile dimensions are out of range"}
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

    var rowBytes: u64
    var minimumBytes = 1_u64
    if layout.compression == 1
    {
        rowBytes = (cast(u64, width) * layout.bits + 7) / 8
        if rowBytes > Swag.U32.Max / height
        {
            fail InvalidFormatError{"DNG sensor tile byte size is out of range"}
        }

        minimumBytes = rowBytes * height
    }

    var result = try readDngSensorBlocks(reader, offsets, lengths, height, minimumBytes)
    result.tileWidth   = width
    result.tilesAcross = across
    result.tileRowBytes = rowBytes
    return #move result
}

private func decodeDngLosslessTileRange(destination: [..] u16, bytes: const [..] u8, layout: const *DngSensorPreview, first, last: u32) fail
{
    let tiles       = &layout.blocks
    let width       = tiles.tileWidth
    let height      = tiles.rows
    let tileSamples = cast(u64, width) * height
    var scratch: Array!{u16}

    for index in first until last
    {
        let input    = tiles.ranges[index]
        let encoded  = bytes[input.offset until input.offset + input.length]
        let firstRow = index / tiles.tilesAcross * height
        let rows     = Math.min(height, layout.rawHeight - firstRow)
        let start    = cast(u64, firstRow) * layout.rawWidth
        if width == layout.rawWidth and rows == height
        {
            try decodeDngLosslessJpegInto(destination[start until start + tileSamples], encoded, layout.bits, width)
            continue
        }

        if scratch.isEmpty()
        {
            scratch.reserve(tileSamples)
            scratch.count = tileSamples
        }

        let samples = scratch.toSlice()
        try decodeDngLosslessJpegInto(samples, encoded, layout.bits, width)

        // TIFF tiles include the padded right and bottom edges. Copy only sensor samples.
        let firstColumn = index % tiles.tilesAcross * width
        let columns     = Math.min(width, layout.rawWidth - firstColumn)
        let target      = destination.buffer + start + firstColumn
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
    let strips = &layout.blocks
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
    let blocks = &layout.blocks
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
    var maxLanes = 4_u32
    if blocks.tileWidth and blocks.tileWidth != layout.rawWidth
    {
        // Full-width tiles only need temporary storage for the final padded tile.
        // Other tilings reserve one temporary raster per lane.
        const ScratchBudget = 16_u64 * 1024 * 1024
        let tileBytes = cast(u64, blocks.tileWidth) * blocks.rows * 2
        maxLanes = cast(u32, Math.clamp(ScratchBudget / tileBytes, 1_u64, 4_u64))
    }

    let lanes = sampleCount >= 1_000_000 ? Math.min(count, Math.min(maxLanes, Swag.workerCount())) : 1_u32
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

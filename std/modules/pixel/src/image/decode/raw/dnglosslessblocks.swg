//! Format: DNG Bayer tiles and independent lossless JPEG strips.

#global namespace Raw
#global #[Swag.StrictSafety]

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

internal func readDngSensorBlocks(reader: *const Reader, offsets, lengths: DngSensorField, rows: u32, minimumBytes: u64 = 1)->DngSensorBlocks fail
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

internal func readDngSensorTiles(reader: *const Reader, sensor: *const DngSensorIfd, offsets, lengths: DngSensorField, rawWidth, rawHeight, compression, bits: u32)->DngSensorBlocks fail
{
    const MaxTiles = 16_384_u32
    let width  = try sensor.integer(322)
    let height = try sensor.integer(323)
    if not width or not height or (compression == 7 and (width > 131_070 or height > 65_535))
    {
        fail InvalidFormatError{"DNG sensor tile dimensions are out of range"}
    }

    let across = 1 + (rawWidth - 1) / width
    let down   = 1 + (rawHeight - 1) / height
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
    if compression == 1
    {
        rowBytes = (cast(u64, width) * bits + 7) / 8
        if rowBytes > Swag.U32.Max / height
        {
            fail InvalidFormatError{"DNG sensor tile byte size is out of range"}
        }

        minimumBytes = rowBytes * height
    }

    var result = try readDngSensorBlocks(reader, offsets, lengths, height, minimumBytes)
    result.tileWidth    = width
    result.tilesAcross  = across
    result.tileRowBytes = rowBytes
    return #move result
}

// What the tasks that decode the tiles of a sensor share.
private struct DngTileWork
{
    #[Swag.View]
    bytes: [..] const u8

    #[Swag.View]
    layout: *const DngSensorPreview
}

private func decodeDngLosslessTileRun(run: Swag.TileRun!{u16}, bytes: [..] const u8, layout: *const DngSensorPreview) fail
{
    let tiles = ref layout.blocks
    let width = tiles.tileWidth
    var scratch: Array!{u16}
    scratch.resize(cast(u64, width) * tiles.rows)
    let samples = scratch.toSlice()
    for index in run.count()
    {
        // TIFF tiles include the padded right and bottom edges. Copy only sensor samples.
        let input = tiles.ranges[run.first() + index]
        try decodeDngLosslessJpegInto(samples, bytes[input.offset until input.offset + input.length], layout.bits, width)
        let tile = run[index]
        for row in tile.count()
        {
            let target = tile[row]
            Slice.copy(target, samples[row * width until row * width + target.count])
        }
    }
}

// Decodes the blocks from `first` that `target` has. Each one has whole rows of the sensor.
private func decodeDngLosslessStrips(target: [..] u16, bytes: [..] const u8, layout: *const DngSensorPreview, first: u64) fail
{
    let strips     = ref layout.blocks
    let stripCount = cast(u64, strips.rows) * layout.rawWidth
    var index      = first
    var rest       = target
    while rest.count
    {
        let input   = strips.ranges[index]
        let encoded = bytes[input.offset until input.offset + input.length]
        let count   = Math.min(rest.count, stripCount)
        if strips.tileWidth and count != stripCount
        {
            // The last tile has the rows below the sensor too.
            var scratch: Array!{u16}
            scratch.resize(stripCount)
            try decodeDngLosslessJpegInto(scratch.toSlice(), encoded, layout.bits, layout.rawWidth)
            Slice.copy(rest, scratch.toSlice()[until count])
        }
        else
        {
            try decodeDngLosslessJpegInto(rest[until count], encoded, layout.bits, layout.rawWidth)
        }

        rest  = rest[count until rest.count]
        index += 1
    }
}

internal func decodeDngLosslessBlocks(bytes: [..] const u8, layout: *const DngSensorPreview, sampleCount: u64)->Array!{u16} fail
    where lends bytes
    where lends layout
{
    let blocks = ref layout.blocks
    if blocks.ranges.count == 1 and
       blocks.tileWidth == layout.rawWidth and
       blocks.rows == layout.rawHeight
    {
        let input = blocks.ranges[0]
        return try decodeDngLosslessJpeg(bytes[input.offset until input.offset + input.length], sampleCount, layout.bits, layout.rawWidth)
    }

    var result: #returntype
    #[Swag.Trusted("the blocks cover the sensor, and each one writes all its samples, or the function fails")]
    {
        result.resizeUninitialized(sampleCount)
    }

    try decodeDngLosslessRaster(result.toSlice(), bytes, layout)
    return #move result
}

// Decodes every block to its place in the samples of the sensor.
private func decodeDngLosslessRaster(destination: [..] u16, bytes: [..] const u8, layout: *const DngSensorPreview) fail
    where lends destination
    where lends bytes
    where lends layout
{
    let blocks = ref layout.blocks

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

    let count = destination.count >= 1_000_000 ? cast(u64, Math.min(maxLanes, Swag.workerCount())) : 1_u64
    if blocks.tileWidth and blocks.tileWidth != layout.rawWidth
    {
        var runs   = Swag.tilesOf(destination, layout.rawWidth, blocks.tileWidth, blocks.rows).runs(count)
        let shared = DngTileWork{bytes, layout}
        let work   = ref shared
        var group: Swag.TaskGroup
        for _ in 1 until runs.count()
        {
            let run = runs.take()
            group.spawn(func|run, work|() fail
            {
                try decodeDngLosslessTileRun(run, work.bytes, work.layout)
            })
        }

        try decodeDngLosslessTileRun(runs.take(), bytes, layout)
        try group.join()
        return
    }

    var lanes = Swag.lanesOf(destination, cast(u64, blocks.rows) * layout.rawWidth, count)
    var group: Swag.TaskGroup
    for index in lanes.count() - 1
    {
        let lane  = lanes.take()
        let first = lanes.firstRow(index)
        group.spawn(func|lane, first, bytes, layout|() fail
        {
            try decodeDngLosslessStrips(lane, bytes, layout, first)
        })
    }

    try decodeDngLosslessStrips(lanes.take(), bytes, layout, lanes.firstRow(lanes.count() - 1))
    try group.join()
}

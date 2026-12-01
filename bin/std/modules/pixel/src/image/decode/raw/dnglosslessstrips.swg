//! Format: DNG Bayer strips encoded as independent lossless JPEG images.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct DngLosslessStrips
{
    ranges:       Array!{ByteRange}
    encodedBytes: u64
    rows:         u32
}

internal func readDngLosslessStrips(reader: const *Reader, offsets, lengths: DngSensorField, rows: u32)->DngLosslessStrips fail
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
            fail InvalidFormatError{"DNG lossless JPEG strip has no valid byte range"}
        }

        discard try reader.checkedRange(offset, length)
        result.ranges.add({offset, length})
        result.encodedBytes += length
    }

    return #move result
}

private func decodeDngLosslessStripRange(destination: [..] u16, bytes: const [..] u8, layout: const *DngSensorPreview, first, last: u32) fail
{
    let strips = &layout.compressedStrips
    for index in first until last
    {
        let firstRow = index * strips.rows
        let lastRow  = firstRow + Math.min(strips.rows, layout.rawHeight - firstRow)
        let output   = destination[cast(u64, firstRow) * layout.rawWidth until cast(u64, lastRow) * layout.rawWidth]
        let input    = strips.ranges[index]
        try decodeDngLosslessJpegInto(output, bytes[input.offset until input.offset + input.length], layout.bits, layout.rawWidth)
    }
}

internal func decodeDngLosslessStrips(bytes: const [..] u8, layout: const *DngSensorPreview, sampleCount: u64)->Array!{u16} fail
{
    let count = cast(u32, layout.compressedStrips.ranges.count)
    var result: #returntype
    result.reserve(sampleCount)
    result.count = sampleCount
    let destination = result.toSlice()

    // Each strip resets JPEG prediction and writes a disjoint span of the final sample buffer.
    // Share substantial decodes across at most four tasks. The calling thread can join a task.
    let lanes = sampleCount >= 1_000_000 ? Math.min(count, Math.min(4_u32, Swag.workerCount())) : 1_u32
    if lanes < 2
    {
        try decodeDngLosslessStripRange(destination, bytes, layout, 0, count)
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
            try decodeDngLosslessStripRange(destination, bytes, layout, first, last)
        })
    }

    try group.join()
    return #move result
}

//! Writes named OpenEXR channels of any sample format, in one or several parts.
//
#global namespace Exr
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

// Borrows the samples of one channel to write.
public struct ChannelSource
{
    public
    {
        name:       string        = ""     // Complete name. Dots separate a layer from its channel, as in `diffuse.R`.
        sampleType: SampleType             // Format of the values in `bytes`.
        bytes:      [..] const u8 = []     // Samples in native byte order, tightly packed with the top row first.
    }
}

// Describes one part to write. The data window sets the size of its channels.
public struct PartSource
{
    public
    {
        name:     string = ""       // Part name; required and unique when a file holds several parts.
        windows:  Windows           // Bounds of the samples and of the display canvas.
        channels: [..] const ChannelSource = []     // Channels in any order. The file sorts them by name.
        options:  EncodeOptions     // Compression of the part.
    }
}

// Work that the threads compressing a part share.
private struct PartJob
{
    source:    PartSource
    order:     Array!{u64}     // Channels sorted by name, as the file lists them.
    sources:   Array!{[..] const u8}     // Samples of each plane.
    planes:    Array!{ChunkPlane}
    blocks:    Array!{CompressedBlock}
    rowBytes:  u64
    height:    u64
    blockRows: u64
    channels:  Array!{Channel}     // Names borrow from the caller.
    dwa:       DwaPlan
}

private impl PartJob
{
    // Gathers the rows of a block and compresses them.
    mtd const compress(block: u64, scratch: *CompressScratch)->Array!{u8} fail
        where result from nothing
        where ends scratch
    {
        let firstRow = block * .blockRows
        let rows     = Math.min(.blockRows, .height - firstRow)
        var bytes: Array!{u8}
        bytes.resizeUninitialized(rows * .rowBytes)
        for ref plane, index in .planes
        {
            let count  = plane.width * plane.sampleBytes
            let source = .sources[index][firstRow * count until (firstRow + rows) * count]
            for row in rows
            {
                let start = row * .rowBytes + plane.offset
                Slice.copy(bytes.toSlice()[start until start + count], source[row * count until (row + 1) * count])
            }
        }

        return try compressBlock(bytes.toSlice(), .planes.toSlice(), rows, .source.options, .channels.toSlice(), ref .dwa, scratch)
    }
}

private func checkText(text: string) fail
{
    if not text.count or text.count > 255 or Slice.contains(text, 0_u8)
    {
        fail BadParameterError{"OpenEXR channel or part name must have 1 to 255 bytes without a zero"}
    }
}

private func checkWindow(window: Window) fail
{
    const Limit = 1_s32 << 30
    if window.width() < 1 or
       window.height() < 1 or
       window.width() > Swag.S32.Max or
       window.height() > Swag.S32.Max or
       window.xMin < -Limit or
       window.yMin < -Limit or
       window.xMax > Limit or
       window.yMax > Limit
    {
        fail BadParameterError{"OpenEXR window is empty or outside the coordinate range"}
    }
}

private func preparePart(part: *const PartSource)->PartJob fail
{
    try checkWindow(part.windows.data)
    try checkWindow(part.windows.display)
    var job    = PartJob{source: deref part}
    let width  = cast(u64, part.windows.data.width())
    let height = cast(u64, part.windows.data.height())
    for ref channel, index in part.channels
    {
        try checkText(channel.name)
        job.order.add(index)
    }

    if job.order.isEmpty()
    {
        fail BadParameterError{"OpenEXR part needs a channel"}
    }

    let channels = part.channels
    job.order.sort(func|channels|(a, b) => Utf8.compare(channels[a].name, channels[b].name))
    for index, position in job.order
    {
        let channel = ref part.channels[index]
        if position and part.channels[job.order[position - 1]].name == channel.name
        {
            fail BadParameterError{"OpenEXR part has two channels with the same name"}
        }

        let half        = channel.sampleType == .Half
        let sampleBytes = half ? 2_u64 : 4_u64
        let pixelType   = half ? HalfSamples : (channel.sampleType == .Uint ? 0_u32 : 2_u32)
        if channel.bytes.count / sampleBytes / width != height or channel.bytes.count != width * height * sampleBytes
        {
            fail BadParameterError{"OpenEXR channel does not match its data window"}
        }

        job.channels.add({name: channel.name, pixelType: pixelType})
        job.sources.add(channel.bytes)
        job.planes.add({pixelType: pixelType, ySampling: 1, sampleBytes: sampleBytes, width: width, rows: 0, firstRow: 0, offset: job.rowBytes, stride: 0})
        job.rowBytes += width * sampleBytes
    }

    if isDwa(cast(u8, part.options.compression))
    {
        try planDwa(ref job.dwa, part.options.dwaLevel)
    }

    job.height    = height
    job.blockRows = scanlinesPerChunk(cast(u8, part.options.compression))
    if job.rowBytes * job.blockRows > Swag.S32.Max
    {
        fail UnsupportedFormatError{"OpenEXR part has rows too large for one block"}
    }

    for ref plane in job.planes
    {
        plane.rows   = job.blockRows
        plane.stride = job.rowBytes
    }

    return #move job
}

private func writeWindow(result: *ConcatBuffer, name: string, window: Window)
{
    var box: ConcatBuffer
    for coordinate in [window.xMin, window.yMin, window.xMax, window.yMax]
    {
        writeU32(ref box, cast #bit(u32, coordinate))
    }

    writeAttribute(result, name, "box2i", unwrap box.toSlice())
}

private func writePartHeader(result: *ConcatBuffer, name: string, channels: [..] const Channel, windows: Windows, compression: Compression, blocks: u64, multipart: bool)
    where ends result
{
    var list: ConcatBuffer
    for ref channel in channels
    {
        channelEntry(ref list, channel.name, channel.pixelType)
    }

    list.addNative(0_u8)
    writeAttribute(result, "channels", "chlist", unwrap list.toSlice())
    let method: [1] u8 = [cast(u8, compression)]
    writeAttribute(result, "compression", "compression", method)
    writeWindow(result, "dataWindow", windows.data)
    writeWindow(result, "displayWindow", windows.display)
    const IncreasingY: [1] u8 = [0]
    const One:         [4] u8 = [0, 0, 0x80, 0x3F]
    const Origin:      [8] u8 = [0, 0, 0, 0, 0, 0, 0, 0]
    writeAttribute(result, "lineOrder", "lineOrder", IncreasingY)
    writeAttribute(result, "pixelAspectRatio", "float", One)
    writeAttribute(result, "screenWindowCenter", "v2f", Origin)
    writeAttribute(result, "screenWindowWidth", "float", One)
    if name.count
    {
        writeAttribute(result, "name", "string", name)
    }

    if multipart
    {
        writeAttribute(result, "type", "string", "scanlineimage")
        var count: ConcatBuffer
        writeU32(ref count, cast(u32, blocks))
        writeAttribute(result, "chunkCount", "int", unwrap count.toSlice())
    }

    result.addNative(0_u8)
}

// Encodes named channels as OpenEXR and returns an owned, segmented [[Core.ConcatBuffer]].
//
// Each part keeps its channels exactly as given, including integer identifiers, unless its
// compression rounds samples. Readers see `layer.R`, `layer.G` and `layer.B` as one colored layer.
// Several parts need distinct names and the same display window. Empty or repeated names, channels
// that do not fill their data window, and invalid windows fail with [[Core.Errors.BadParameterError]].
public func encodeChannels(parts: [..] const PartSource)->ConcatBuffer fail
{
    if not parts.count
    {
        fail BadParameterError{"OpenEXR file needs a part"}
    }

    let multipart = parts.count > 1
    var longNames: bool
    var jobs:      Array!{PartJob}
    for ref part, index in parts
    {
        if multipart
        {
            try checkText(part.name)
            if part.windows.display != parts[0].windows.display
            {
                fail BadParameterError{"OpenEXR parts need the same display window"}
            }

            for other in index where parts[other].name == part.name
            {
                fail BadParameterError{"OpenEXR file has two parts with the same name"}
            }
        }

        var job = try preparePart(part)
        for ref channel in part.channels
        {
            longNames = longNames or channel.name.count > 31
        }

        longNames = longNames or part.name.count > 31
        jobs.add(#move job)
    }

    for ref job in jobs
    {
        const ParallelBytes = 128_u64 * 1024
        let count   = (job.height + job.blockRows - 1) / job.blockRows
        let batches = Math.min(count, cast(u64, Swag.workerCount()) * 4)
        var blocks: Array!{CompressedBlock}
        blocks.resize(count)
        if batches > 4 and job.height * job.rowBytes >= ParallelBytes
        {
            let part: *const PartJob = job
            let lanes = Swag.lanesOf(blocks.toSlice(), 1, batches)
            parallel for |part, lanes| lane in lanes.count()
            {
                var scratch: CompressScratch
                for ref block, index in lanes[lane]
                {
                    catch { block.bytes = try part.compress(lanes.firstRow(lane) + index, ref scratch) } into block.error
                }
            }
        }
        else
        {
            var scratch: CompressScratch
            for ref block, index in blocks
            {
                catch { block.bytes = try job.compress(index, ref scratch) } into block.error
            }
        }

        job.blocks = #move blocks

        for ref block in job.blocks
        {
            try block.error.raise()
        }
    }

    const LongNamesFlag = 0x400_u32
    var result: ConcatBuffer
    writeU32(ref result, Magic)
    writeU32(ref result, 2 | (multipart ? MultipartFlag : 0) | (longNames ? LongNamesFlag : 0))
    var tables: u64
    for ref job in jobs
    {
        writePartHeader(ref result, job.source.name, job.channels.toSlice(), job.source.windows, job.source.options.compression, job.blocks.count, multipart)
        tables += job.blocks.count * 8
    }

    if multipart
    {
        result.addNative(0_u8)
    }

    // The offset tables of every part come before the first block.
    var offset = result.count() + tables
    let prefix = multipart ? 12_u64 : 8_u64
    for ref job in jobs
    {
        for ref block in job.blocks
        {
            result.addLittleEndian(offset)
            offset += prefix + block.bytes.count
        }
    }

    for ref job, number in jobs
    {
        for ref block, index in job.blocks
        {
            if multipart
            {
                writeU32(ref result, cast(u32, number))
            }

            let row = job.source.windows.data.yMin + cast(s32, index * job.blockRows)
            writeU32(ref result, cast #bit(u32, row))
            writeU32(ref result, cast(u32, block.bytes.count))
            result.addBytes(block.bytes.toSlice())
        }
    }

    return result
}

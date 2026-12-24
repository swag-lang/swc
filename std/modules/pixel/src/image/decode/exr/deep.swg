//! Reads deep OpenEXR parts, whose pixels hold any number of samples.
//! Each chunk stores a table of sample counts, then its samples by row and channel.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

// Owns the samples read from the channels of a deep part.
//
// The samples of the pixel at column `x` and row `y`, counted from the top-left corner, have the
// indices from `offsets[y * width + x]` up to, but not including, the next offset, in every channel.
public struct DeepSamples
{
    public
    {
        width, height: s32                 // Size of the region that was read.
        offsets:       Array!{u64}         // Index of each pixel's first sample, followed by the total count.
        channels:      Array!{Samples}     // One entry per requested channel, with one value per sample.
    }
}

struct DeepChunk
{
    counts:       [..] const u8     // Packed table of cumulative sample counts.
    storedCounts: u64               // Size of a table that is not compressed.
    samples:      [..] const u8     // Packed samples.
    expected:     u64               // Size of the samples once unpacked.
    left, top:    u64
    width, rows:  u64
}

struct DeepScratch
{
    planes:    ScanlineScratch
    table:     Array!{u8}
    ends:      Array!{u32}     // Cumulative counts, restarting at each row.
    rowStarts: Array!{u64}     // Samples that precede each row in the chunk, then the total.
    order:     Array!{u32}
    depths:    Array!{f32}
}

// Unpacks a table or a set of samples. Deflate cannot expand its input by more than about 1032 times,
// which bounds the memory a small file can claim. Zstandard needs `scratch.runs`.
private func unpackDeepBytes(packed: [..] const u8, expected: u64, compression: u8, scratch: *ScanlineScratch)->[..] const u8 fail
{
    if compression == ZstdCompression
    {
        try decodeZstdSamples(packed, expected, scratch.runs.toSlice(), ref scratch.reordered)
        return scratch.reordered.toSlice()
    }

    if not compression or expected / 1100 > packed.count
    {
        fail InvalidFormatError{"OpenEXR deep chunk has an invalid size"}
    }

    scratch.unpacked.clear()
    if compression == RleCompression
    {
        try decodeRleScanline(packed, expected, ref scratch.unpacked)
    }
    else
    {
        try scratch.zlib.decompress(ref scratch.unpacked, packed, expected, maxOutputSize: expected)
        if scratch.unpacked.count != expected
        {
            fail InvalidFormatError{"OpenEXR deep chunk has an invalid decoded size"}
        }
    }

    undoZipPredictor(scratch.unpacked.toSlice(), ref scratch.reordered)
    return scratch.reordered.toSlice()
}

// Places the samples of one channel inside an unpacked chunk.
#[Swag.Inline]
private func deepRow(samples: [..] const u8, scratch: *const DeepScratch, row, pixelBytes, planeBytes: u64)->[*] const u8
{
    let start = scratch.rowStarts[row]
    let count = scratch.rowStarts[row + 1] - start
    return samples.buffer + start * pixelBytes + count * planeBytes
}

#[Swag.Inline]
private func readDeepValue(source: [*] const u8, type: u32, index: u64)->f32 => readSample(source + index * (type == HalfSamples ? 2 : 4), type)

private func findChannel(channels: [..] const Channel, name: string)->u32
{
    for index in channels.count
    {
        if channels[index].name == name
        {
            return cast(u32, index)
        }
    }

    return NoChannel
}

// Channels that flatten one group: its members, and what orders and hides its samples.
private struct DeepLayout
{
    members:    [4] u32     // Channel of each image component.
    components: u64
    alpha:      u32      // Opacity of the samples, or `NoChannel` when each one hides the next.
    near, far:  u32      // Front and back depths.
    blend:      bool     // The components accumulate behind transparent samples.
}

impl Part
{
    mtd const readDeepChunk(buffer: [..] const u8, level: Level, chunkIndex: u64, index: u32, multipart: bool, seen: *Array!{bool})->DeepChunk fail
        where result from buffer
    {
        var offset     = .chunkOffset(buffer, level.firstChunk + chunkIndex)
        let position   = .tiled ? 16_u64 : 4_u64
        let headerSize = position + 24 + (multipart ? 4 : 0)
        if offset > buffer.count or headerSize > buffer.count - offset
        {
            fail InvalidFormatError{"OpenEXR deep chunk offset points outside the file"}
        }

        if multipart
        {
            if Math.readLittleEndian!{u32}(buffer.buffer + offset) != index
            {
                fail InvalidFormatError{"OpenEXR deep chunk belongs to another part"}
            }

            offset += 4
        }

        let header = buffer.buffer + offset
        var result: DeepChunk
        var slot:   u64
        if .tiled
        {
            let tileX = cast(u64, Math.readLittleEndian!{u32}(header))
            let tileY = cast(u64, Math.readLittleEndian!{u32}(header + 4))
            if tileX >= level.tilesX or
               tileY >= level.tilesY or
               Math.readLittleEndian!{u32}(header + 8) != level.x or
               Math.readLittleEndian!{u32}(header + 12) != level.y
            {
                fail InvalidFormatError{"OpenEXR deep tile lies outside its level"}
            }

            slot         = tileY * level.tilesX + tileX
            result.left  = tileX * .tile.width
            result.top   = tileY * .tile.height
            result.width = Math.min(cast(u64, .tile.width), cast(u64, level.width) - result.left)
            result.rows  = Math.min(cast(u64, .tile.height), cast(u64, level.height) - result.top)
        }
        else
        {
            let linesPerChunk = scanlinesPerChunk(.compression)
            let top = cast(s64, cast #bit(s32, Math.readLittleEndian!{u32}(header))) - .windows.data.yMin
            if top < 0 or top >= .height or cast(u64, top) % linesPerChunk
            {
                fail InvalidFormatError{"OpenEXR deep chunk starts outside its scanline block"}
            }

            result.left  = 0
            result.top   = cast(u64, top)
            slot         = result.top / linesPerChunk
            result.width = cast(u64, .width)
            result.rows  = Math.min(linesPerChunk, cast(u64, .height) - result.top)
        }

        if (deref seen)[slot]
        {
            fail InvalidFormatError{"OpenEXR deep chunk occurs more than once"}
        }

        (deref seen)[slot] = true
        let tableBytes  = Math.readLittleEndian!{u64}(header + position)
        let sampleBytes = Math.readLittleEndian!{u64}(header + position + 8)
        result.expected = Math.readLittleEndian!{u64}(header + position + 16)
        let start     = offset + position + 24
        let remaining = buffer.count - start
        if tableBytes > remaining or sampleBytes > remaining - tableBytes
        {
            fail InvalidFormatError{"OpenEXR deep chunk is truncated"}
        }

        // Tiles at the right and bottom edges may pad their table to the size of a complete tile.
        let storedPixels = .tiled ? cast(u64, .tile.width) * .tile.height : result.width * result.rows
        result.storedCounts = storedPixels * 4
        result.counts       = buffer[start until start + tableBytes]
        result.samples      = buffer[start + tableBytes until start + tableBytes + sampleBytes]
        return result
    }

    // Restores the cumulative counts of a chunk and returns its number of samples.
    mtd const readDeepCounts(chunk: DeepChunk, scratch: *DeepScratch)->u64 fail
        where scratch.planes.zlib keeps chunk
        where ends scratch.ends
        where ends scratch.planes.runs
        where ends scratch.rowStarts
    {
        let pixels = chunk.width * chunk.rows
        var table  = chunk.counts
        if table.count != chunk.storedCounts
        {
            scratch.planes.runs.clear()
            for row in chunk.rows
            {
                scratch.planes.runs.add({row * chunk.width * 4, chunk.width, 4})
            }

            // libOpenEXR's two writers disagree about a compressed table as large as its content: one
            // of them stores the counts instead.
            var outcome: Swag.Error
            catch { table = try unpackDeepBytes(chunk.counts, pixels * 4, .compression, ref scratch.planes) } into outcome
            if table.count != pixels * 4
            {
                try outcome.raise()
            }
        }

        scratch.ends.resize(pixels)
        scratch.rowStarts.resize(chunk.rows + 1)
        var total: u64
        for row in chunk.rows
        {
            scratch.rowStarts[row] = total
            var previous: u32
            for x in chunk.width
            {
                let index = row * chunk.width + x
                let end   = Math.readLittleEndian!{u32}(table.buffer + index * 4)
                if end < previous
                {
                    fail InvalidFormatError{"OpenEXR deep sample counts decrease"}
                }

                scratch.ends[index] = end
                previous = end
            }

            total += previous
        }

        scratch.rowStarts[chunk.rows] = total
        return total
    }

    // Unpacks both the counts and the samples of a chunk.
    mtd const unpackDeepChunk(chunk: DeepChunk, options: DecodeOptions, scratch: *DeepScratch)->[..] const u8 fail
        where result from chunk or scratch
        where scratch.planes.zlib keeps chunk
        where ends scratch.ends
        where ends scratch.planes.runs
        where ends scratch.rowStarts
    {
        let total = try .readDeepCounts(chunk, scratch)
        if chunk.expected / .pixelBytes != total or chunk.expected % .pixelBytes
        {
            fail InvalidFormatError{"OpenEXR deep sample counts disagree with the chunk size"}
        }

        if options.maxDecodedBytes and chunk.expected > options.maxDecodedBytes
        {
            fail UnsupportedFormatError{"OpenEXR deep chunk exceeds the decoded byte limit"}
        }

        if chunk.samples.count == chunk.expected
        {
            return chunk.samples
        }

        scratch.planes.runs.clear()
        var offset: u64
        for row in chunk.rows
        {
            let count = scratch.rowStarts[row + 1] - scratch.rowStarts[row]
            for ref channel in .channels
            {
                let size = channel.pixelType == HalfSamples ? 2_u64 : 4_u64
                scratch.planes.runs.add({offset, count, size})
                offset += count * size
            }
        }

        return try unpackDeepBytes(chunk.samples, chunk.expected, .compression, ref scratch.planes)
    }

    private mtd const listDeepChunks(buffer: [..] const u8, level: Level, index: u32, multipart: bool, region: SampleRegion)->Array!{DeepChunk} fail
    {
        var result: #returntype
        var seen:   Array!{bool}
        let count = .levelChunkCount(level)
        seen.resize(count)
        Memory.clear(seen.storage(), count)
        for chunkIndex in count
        {
            let chunk = try .readDeepChunk(buffer, level, chunkIndex, index, multipart, ref seen)
            if chunk.left < region.right and
               chunk.left + chunk.width > region.left and
               chunk.top < region.bottom and
               chunk.top + chunk.rows > region.top
            {
                result.add(chunk)
            }
        }

        return result
    }

    private mtd const deepLayout(group: ChannelGroup)->DeepLayout
    {
        let channels = .channels.toSlice()
        var result: DeepLayout
        result.components = cast(u64, group.pixelFormat.channels())
        if group.kind == .Color
        {
            result.members = [group.members[RedMember], group.members[GreenMember], group.members[BlueMember], group.members[AlphaMember]]
        }
        else
        {
            result.members = [group.members[LumaMember], group.members[AlphaMember], NoChannel, NoChannel]
        }

        // A layer without its own opacity shares the opacity of the part. Depths, identifiers and other
        // plain channels take the value of the nearest sample.
        let defaultAlpha = findChannel(channels, "A")
        result.alpha = group.members[AlphaMember] != NoChannel ? group.members[AlphaMember] : defaultAlpha
        result.blend = result.alpha != NoChannel and (group.kind == .Color or group.members[AlphaMember] != NoChannel or group.name.count == 0)
        result.near  = findChannel(channels, "Z")
        result.far   = findChannel(channels, "ZBack")
        return result
    }

    // Flattens the samples of each pixel, from the nearest to the farthest, into one color group.
    mtd const decodeDeep(buffer: [..] const u8, group: ChannelGroup, level: Level, index: u32, multipart: bool, options: DecodeOptions, image: *Image) fail
    {
        let region: SampleRegion         = {0, 0, cast(u64, level.width), cast(u64, level.height)}
        let chunks                       = try .listDeepChunks(buffer, level, index, multipart, region)
        let layout                       = .deepLayout(group)
        let work:   [..] const DeepChunk = chunks.toSlice()
        let part                         = me
        let format                       = ref options
        let look                         = ref layout
        try runDeepBatches(work, func|part, work, image, look, format|(first, end: u64) fail
        {
            var scratch: DeepScratch = {}
            for chunkIndex in first until end
            {
                try part.flattenDeepChunk(image, work[chunkIndex], deref look, deref format, ref scratch)
            }
        })
    }

    private mtd const flattenDeepChunk(image: *Image, chunk: DeepChunk, layout: DeepLayout, options: DecodeOptions, scratch: *DeepScratch) fail
    {
        let samples = try .unpackDeepChunk(chunk, options, scratch)
        let half    = image.pixelFormat.bitDepth() == 16
        var offsets: [4] u64
        var types:   [4] u32
        for component in layout.components
        {
            offsets[component] = .planeOffset(layout.members[component])
            types[component]   = .channels[layout.members[component]].pixelType
        }

        for row in chunk.rows
        {
            let alphaRow = layout.alpha == NoChannel ? samples.buffer : deepRow(samples, scratch, row, .pixelBytes, .planeOffset(layout.alpha))
            let nearRow  = layout.near == NoChannel ? samples.buffer : deepRow(samples, scratch, row, .pixelBytes, .planeOffset(layout.near))
            let farRow   = layout.far == NoChannel ? samples.buffer : deepRow(samples, scratch, row, .pixelBytes, .planeOffset(layout.far))
            let y        = cast(u64, image.height) - 1 - chunk.top - row
            let target   = image.pixels.storage() + y * cast(u64, image.rowStride) + chunk.left * cast(u64, image.bytesPerPixel)
            var first: u64
            for x in chunk.width
            {
                let end = cast(u64, scratch.ends[row * chunk.width + x])
                scratch.order.clear()
                for sample in first until end
                {
                    // Files usually store sorted samples, so insertion ends at once.
                    var place = scratch.order.count
                    scratch.order.add(cast(u32, sample))
                    if layout.near == NoChannel
                    {
                        continue
                    }

                    let near = readDeepValue(nearRow, .channels[layout.near].pixelType, sample)
                    let far  = layout.far == NoChannel ? near : readDeepValue(farRow, .channels[layout.far].pixelType, sample)
                    scratch.depths.resize(scratch.order.count * 2)
                    while place and (near < scratch.depths[place * 2 - 2] or (near == scratch.depths[place * 2 - 2] and far < scratch.depths[place * 2 - 1]))
                    {
                        scratch.order[place]          = scratch.order[place - 1]
                        scratch.depths[place * 2]     = scratch.depths[place * 2 - 2]
                        scratch.depths[place * 2 + 1] = scratch.depths[place * 2 - 1]
                        place -= 1
                    }

                    scratch.order[place]          = cast(u32, sample)
                    scratch.depths[place * 2]     = near
                    scratch.depths[place * 2 + 1] = far
                }

                first = end
                var values:  [4] f32
                var opacity: f32
                for sample in scratch.order
                {
                    if opacity >= 1
                    {
                        break
                    }

                    for component in layout.components
                    {
                        values[component] += (1 - opacity) * readDeepValue(deepRow(samples, scratch, row, .pixelBytes, offsets[component]), types[component], sample)
                    }

                    if not layout.blend
                    {
                        break
                    }

                    opacity += (1 - opacity) * readDeepValue(alphaRow, .channels[layout.alpha].pixelType, sample)
                }

                for component in layout.components
                {
                    let slot = x * layout.components + component
                    if half
                    {
                        (cast([*] u16, target))[slot] = floatToHalf(values[component])
                    }
                    else
                    {
                        (cast([*] f32, target))[slot] = values[component]
                    }
                }
            }
        }
    }

    // Bytes that precede a channel in the samples of one pixel.
    private mtd const planeOffset(member: u32)->u64
    {
        var result: u64
        for index in member
        {
            result += .channels[index].pixelType == HalfSamples ? 2 : 4
        }

        return result
    }

    mtd const readDeepSamples(buffer: [..] const u8, index: u32, multipart: bool, level: Level, members: [..] const u32, region: SampleRegion, options: DecodeOptions)->DeepSamples fail
    {
        let chunks = try .listDeepChunks(buffer, level, index, multipart, region)
        let width  = region.right - region.left
        let height = region.bottom - region.top
        var result: #returntype
        result.width  = cast(s32, width)
        result.height = cast(s32, height)
        result.offsets.resize(width * height + 1)

        // Count the samples of every pixel before allocating the channels.
        var scratch: DeepScratch = {}
        for ref chunk in chunks
        {
            discard try .readDeepCounts(deref chunk, ref scratch)
            for row in Math.max(chunk.top, region.top) until Math.min(chunk.top + chunk.rows, region.bottom)
            {
                for x in Math.max(chunk.left, region.left) until Math.min(chunk.left + chunk.width, region.right)
                {
                    let entry = (row - chunk.top) * chunk.width + x - chunk.left
                    let start = x > chunk.left ? scratch.ends[entry - 1] : 0
                    result.offsets[(row - region.top) * width + x - region.left] = scratch.ends[entry] - start
                }
            }
        }

        var total: u64
        for ref offset in result.offsets
        {
            let count = deref offset
            deref offset = total
            total        += count
        }

        var bytes: u64
        for member in members
        {
            bytes += total * (.channels[member].pixelType == HalfSamples ? 2 : 4)
        }

        if options.maxDecodedBytes and bytes > options.maxDecodedBytes
        {
            fail UnsupportedFormatError{"OpenEXR deep samples exceed the decoded byte limit"}
        }

        for member in members
        {
            var samples: Samples
            samples.sampleType = sampleTypeOf(.channels[member].pixelType)
            samples.width      = result.width
            samples.height     = result.height
            samples.bytes.resize(total * (.channels[member].pixelType == HalfSamples ? 2 : 4))
            result.channels.add(#move samples)
        }

        let job:  DeepRead = {members, region, result.offsets.toSlice(), result.channels.toSlice()}
        let work: [..] const DeepChunk = chunks.toSlice()
        let part           = me
        let shared         = ref job
        let format         = ref options
        try runDeepBatches(work, func|part, work, shared, format|(first, end: u64) fail
        {
            var scratch: DeepScratch = {}
            for chunkIndex in first until end
            {
                try part.copyDeepChunk(work[chunkIndex], deref shared, deref format, ref scratch)
            }
        })
        return result
    }

    private mtd const copyDeepChunk(chunk: DeepChunk, job: DeepRead, options: DecodeOptions, scratch: *DeepScratch) fail
    {
        let samples = try .unpackDeepChunk(chunk, options, scratch)
        let width   = job.region.right - job.region.left
        let left    = Math.max(chunk.left, job.region.left)
        let right   = Math.min(chunk.left + chunk.width, job.region.right)
        for row in Math.max(chunk.top, job.region.top) until Math.min(chunk.top + chunk.rows, job.region.bottom)
        {
            let entry = (row - chunk.top) * chunk.width
            let start = cast(u64, left > chunk.left ? scratch.ends[entry + left - chunk.left - 1] : 0)
            let count = scratch.ends[entry + right - chunk.left - 1] - start
            let first = job.offsets[(row - job.region.top) * width + left - job.region.left]
            for member, slot in job.members
            {
                let size  = .channels[member].pixelType == HalfSamples ? 2_u64 : 4_u64
                let input = deepRow(samples, scratch, row - chunk.top, .pixelBytes, .planeOffset(member))
                Memory.copy(job.channels[slot].bytes.storage() + first * size, input + start * size, count * size)
            }
        }
    }
}

// Region and destination of a deep read.
private struct DeepRead
{
    members:  [..] const u32
    region:   SampleRegion
    offsets:  [..] const u64
    channels: [..] Samples
}

// Runs `task` over ranges of chunks, on workers when the packed data is large, and reports the first
// error in file order.
private func runDeepBatches(chunks: [..] const DeepChunk, task: func||(u64, u64) fail) fail
{
    const MaxBatches    = 8_u64
    const ParallelBytes = 128_u64 * 1024
    var packedBytes: u64
    for chunk in chunks
    {
        packedBytes += chunk.samples.count + chunk.counts.count
    }

    let workers = Swag.workerCount()
    if packedBytes < ParallelBytes or workers <= 1 or chunks.count < 2
    {
        try task(0, chunks.count)
        return
    }

    let batches = Math.min(chunks.count, Math.min(cast(u64, workers) * 2, MaxBatches))
    let count   = chunks.count
    let run     = ref task
    var errors: [MaxBatches] Swag.Error
    parallel for |run, count, batches, ref errors| batch in batches
    {
        catch (deref run)(count * batch / batches, count * (batch + 1) / batches) as e
        {
            errors[batch].capture(e)
        }
    }

    for batch in batches
    {
        try errors[batch].raise()
    }
}

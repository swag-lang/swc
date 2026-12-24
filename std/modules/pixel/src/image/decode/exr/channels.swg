//! Reads the stored samples of named OpenEXR channels without converting them to an image.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

// Number format of the samples in one OpenEXR channel.
public enum SampleType
{
    Uint      // 32-bit unsigned integers, typically object or material identifiers.
    Half      // 16-bit floating-point values.
    Float     // 32-bit floating-point values.
}

// Describes one stored channel of an OpenEXR part.
public struct ChannelInfo
{
    public
    {
        name:       String            // Complete name, including any layer and view separated by dots.
        sampleType: SampleType        // Format of the stored samples.
        xSampling, ySampling: u32     // Pixels per sample in each direction; one at full resolution.
    }
}

// Describes one resolution of an OpenEXR part.
public struct LevelInfo
{
    public
    {
        x, y: u32     // Horizontal and vertical level numbers, which differ only in ripmaps.
        width, height: s32     // Size of the level in pixels.
    }
}

// Describes the channels, resolutions and windows of one OpenEXR part.
public struct PartInfo
{
    public
    {
        name:     String                  // Part name; optional in files with a single part.
        deep:     bool                    // Pixels hold any number of samples; see [[Pixel.Exr.ChannelReader.readDeep]].
        windows:  Windows                 // Original data and display windows.
        channels: Array!{ChannelInfo}     // Channels in file order.
        levels:   Array!{LevelInfo}       // Resolutions in file order, starting with the original size.
    }
}

// Owns the samples read from one channel, tightly packed with the top row first.
public struct Samples
{
    public
    {
        sampleType:    SampleType     // Format of the values in `bytes`.
        width, height: s32            // Number of columns and rows, after subsampling.
        bytes:         Array!{u8}     // Samples in native byte order, exactly as stored in the file.
    }
}

public impl Samples
{
    // Borrows the samples of a `Half` channel as binary16 bit patterns; empty for another type.
    mtd const halves()->[..] const u16 => .view!{u16}(.Half)

    // Borrows the samples of a `Float` channel; empty for another type.
    mtd const floats()->[..] const f32 => .view!{f32}(.Float)

    // Borrows the samples of an `Uint` channel; empty for another type.
    mtd const integers()->[..] const u32 => .view!{u32}(.Uint)

    private mtd const view!{T}(type: SampleType)->[..] const T
    {
        if .sampleType != type or .bytes.isEmpty()
        {
            return []
        }

        return Swag.makeSlice(cast([*] const T, .bytes.storage()), .bytes.count / #sizeof(T))
    }
}

// Opens an OpenEXR file and reads the original samples of the channels it names.
//
// [[Pixel.ImageReader]] turns layers into images. This reader leaves every value as it is stored,
// including integer identifiers, and can restrict the work to one region of one resolution.
#[Swag.NoCopy]
public struct ChannelReader
{
    public parts: Array!{PartInfo}     // Parts in file order.

    private
    {
        bytes:     Array!{u8}
        source:    Array!{Part}
        options:   DecodeOptions
        multipart: bool
    }
}

// Half-open bounds inside a level, measured from its top-left pixel.
struct SampleRegion
{
    left, top, right, bottom: u64
}

// Resolved channels and bounds of a read.
private struct SampleRequest
{
    members: Array!{u32}
    region:  SampleRegion
}

public impl ChannelReader
{
    // Indexes an owned copy of an encoded OpenEXR file.
    func decode(bytes: [..] const u8, options: DecodeOptions = {})->ChannelReader fail
    {
        if options.maxInputBytes and bytes.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        var result: #returntype
        result.bytes.add(bytes)
        result.options = options
        let buffer  = result.bytes.toSlice()
        let version = try readVersion(buffer)
        result.multipart = (version & MultipartFlag) != 0
        try readParts(buffer, version, options, ref result.source)
        for ref part in result.source
        {
            var info: PartInfo
            info.name    = part.name
            info.deep    = part.deep
            info.windows = part.windows
            for ref channel in part.channels
            {
                var entry: ChannelInfo
                entry.name       = channel.name
                entry.sampleType = sampleTypeOf(channel.pixelType)
                entry.xSampling  = channel.xSampling
                entry.ySampling  = channel.ySampling
                info.channels.add(#move entry)
            }

            for level in part.levels
            {
                info.levels.add({level.x, level.y, level.width, level.height})
            }

            result.parts.add(#move info)
        }

        return result
    }

    // Loads and indexes an OpenEXR file.
    func load(fileName: string, options: DecodeOptions = {})->ChannelReader fail
    {
        var file = try File.MappedFile.open(fileName)
        let size = try file.size()
        if options.maxInputBytes and size > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        let region = try file.map(0, size)
        return try decode(region.bytes(), options)
    }

    // Reads the named channels of one part, in the requested order.
    //
    // `level` indexes [[Pixel.Exr.PartInfo.levels]]. `region` selects pixels in the coordinates of
    // the data window, whose upper-left corner every level shares; null reads the complete level.
    // Only the blocks that touch the region are decompressed. A subsampled channel returns the
    // samples whose pixel position lies in the region. Unknown channels, parts, levels and regions
    // outside the level report [[Core.Errors.BadParameterError]].
    mtd const read(part: u32, channels: [..] const string, level = 0_u32, region: maybe *const Window = null)->Array!{Samples} fail
    {
        let request = try .prepare(part, channels, level, region, false)
        let source  = ref .source[part]
        return try source.readSamples(.bytes.toSlice(), part, .multipart, source.levels[level], request.members.toSlice(), request.region, .options)
    }

    // Reads every sample of the named channels of one deep part, in the requested order.
    //
    // The parameters and errors follow [[Pixel.Exr.ChannelReader.read]]. The samples keep the order of the
    // file, which is not always sorted by depth. The total size is checked against the decoded byte
    // limit before the channels are allocated.
    mtd const readDeep(part: u32, channels: [..] const string, level = 0_u32, region: maybe *const Window = null)->DeepSamples fail
    {
        let request = try .prepare(part, channels, level, region, true)
        let source  = ref .source[part]
        return try source.readDeepSamples(.bytes.toSlice(), part, .multipart, source.levels[level], request.members.toSlice(), request.region, .options)
    }

    private mtd const prepare(part: u32, channels: [..] const string, level: u32, region: maybe *const Window, deep: bool)->SampleRequest fail
    {
        if part >= .source.count or level >= .source[part].levels.count
        {
            fail BadParameterError{"OpenEXR part or level does not exist"}
        }

        let source = ref .source[part]
        if source.deep != deep
        {
            fail BadParameterError{deep ? "OpenEXR part has no deep samples" : "OpenEXR part holds deep samples"}
        }

        let size = source.levels[level]
        var result: SampleRequest
        result.region = {0, 0, cast(u64, size.width), cast(u64, size.height)}
        if region
        {
            let origin = source.windows.data
            let left   = cast(s64, region.xMin) - origin.xMin
            let top    = cast(s64, region.yMin) - origin.yMin
            let right  = cast(s64, region.xMax) - origin.xMin + 1
            let bottom = cast(s64, region.yMax) - origin.yMin + 1
            if left < 0 or
               top < 0 or
               right <= left or
               bottom <= top or
               right > size.width or
               bottom > size.height
            {
                fail BadParameterError{"OpenEXR region lies outside the level"}
            }

            result.region = {cast(u64, left), cast(u64, top), cast(u64, right), cast(u64, bottom)}
        }

        for name in channels
        {
            var member = NoChannel
            for ref channel, index in source.channels
            {
                if channel.name == name
                {
                    member = cast(u32, index)
                    break
                }
            }

            if member == NoChannel
            {
                fail BadParameterError{"OpenEXR channel does not exist"}
            }

            result.members.add(member)
        }

        return result
    }
}

func sampleTypeOf(pixelType: u32)->SampleType
{
    switch pixelType
    {
    case HalfSamples:  return .Half
    case FloatSamples: return .Float
    default: return .Uint
    }
}

// Destination of one requested channel, with its first sample's position in the complete channel.
private struct SampleTarget
{
    member:    u32
    left, top: u64
    width, height, stride: u64
}

// Chunks to decode and the channels that receive their samples.
private struct SampleWork
{
    chunks:   [..] const ScanlineChunk
    toLinear: [..] const u16
    targets:  [..] const SampleTarget
    outputs:  [..] Samples
}

private func copySamples(source: [..] const u8, planes: [..] const ChunkPlane, xSampling: u64, firstX: u64, target: SampleTarget, bytes: [*] u8)
{
    let plane = planes[target.member]
    let start = firstX / xSampling
    let left  = Math.max(start, target.left)
    let right = Math.min(start + plane.width, target.left + target.width)
    if left >= right
    {
        return
    }

    for row in Math.max(plane.firstRow, target.top) until Math.min(plane.firstRow + plane.rows, target.top + target.height)
    {
        let input  = source.buffer + plane.offset + (row - plane.firstRow) * plane.stride + (left - start) * plane.sampleBytes
        let output = bytes + (row - target.top) * target.stride + (left - target.left) * plane.sampleBytes
        Memory.copy(output, input, (right - left) * plane.sampleBytes)
    }
}

impl Part
{
    mtd const readSamples(buffer: [..] const u8, index: u32, multipart: bool, level: Level, members: [..] const u32, region: SampleRegion, options: DecodeOptions)->Array!{Samples} fail
    {
        var result:  #returntype
        var targets: Array!{SampleTarget}
        var total:   u64
        for member in members
        {
            // Samples sit on the pixels whose position is a multiple of the sampling factor.
            let channel = ref .channels[member]
            let xStep   = cast(u64, channel.xSampling)
            let yStep   = cast(u64, channel.ySampling)
            let left    = (region.left + xStep - 1) / xStep
            let top     = (region.top + yStep - 1) / yStep
            let width   = (region.right + xStep - 1) / xStep - left
            let height  = (region.bottom + yStep - 1) / yStep - top
            let stride  = width * (channel.pixelType == HalfSamples ? 2 : 4)
            total += stride * height
            if options.maxDecodedBytes and total > options.maxDecodedBytes
            {
                fail UnsupportedFormatError{"OpenEXR channels exceed the decoded byte limit"}
            }

            var samples: Samples
            samples.sampleType = sampleTypeOf(channel.pixelType)
            samples.width      = cast(s32, width)
            samples.height     = cast(s32, height)
            samples.bytes.resize(stride * height)
            targets.add({member, left, top, width, height, stride})
            result.add(#move samples)
        }

        if targets.isEmpty()
        {
            return result
        }

        // Keep the chunks that hold a pixel of the region.
        let linesPerChunk = scanlinesPerChunk(.compression)
        var chunks:      Array!{ScanlineChunk}
        var seen:        Array!{bool}
        var packedBytes: u64
        for chunkIndex in .levelChunkCount(level)
        {
            let chunk = try .readChunk(buffer, level, chunkIndex, index, multipart, linesPerChunk, ref seen, options.maxDecodedBytes)
            let left  = cast(u64, chunk.firstX)
            let top   = cast(u64, chunk.relativeY)
            if left < region.right and
               left + cast(u64, chunk.width) > region.left and
               top < region.bottom and
               top + cast(u64, chunk.rows) > region.top
            {
                chunks.add(chunk)
                packedBytes += chunk.pixels.count
            }
        }

        // Chunks cover disjoint samples. Each batch keeps its own scratch and first error, which
        // is reported in file order.
        const MaxBatches = 8_u64
        let toLinear         = .linearTable()
        let parallelRead     = .compression and packedBytes >= .parallelCompressedBytes()
        let batches          = parallelRead ? Math.min(chunks.count, Math.min(cast(u64, Swag.workerCount()) * 2, MaxBatches)) : 1
        let part             = me
        let work: SampleWork = {chunks.toSlice(), toLinear.toSlice(), targets.toSlice(), result.toSlice()}
        if batches <= 1
        {
            try part.copyChunks(work, 0, chunks.count)
            return result
        }

        let shared = ref work
        var errors: [MaxBatches] Swag.Error
        parallel for |part, shared, batches, ref errors| batch in batches
        {
            catch part.copyChunks(deref shared, shared.chunks.count * batch / batches, shared.chunks.count * (batch + 1) / batches) as e
            {
                errors[batch].capture(e)
            }
        }

        for batch in batches
        {
            try errors[batch].raise()
        }

        return result
    }

    private mtd const copyChunks(work: SampleWork, first, end: u64) fail
    {
        var scratch: ScanlineScratch = {}
        for chunk in work.chunks[first until end]
        {
            let pixels = try .unpackChunk(chunk, work.toLinear, ref scratch)
            for target, index in work.targets
            {
                copySamples(pixels, scratch.planes.toSlice(), .channels[target.member].xSampling, cast(u64, chunk.firstX), target, work.outputs[index].bytes.storage())
            }
        }
    }
}
